// -*- mode: quint; -*-
// Model 69 (M35): Cross-Package External Precompiled Stage Reuse in `exe:` Linking
// and P-Core-Bounded Admission-Governed `gsc -i` Worker Pool with Watermark GC.
//
// Models two coupled build-pipeline optimizations:
//   1. Cross-Package External Precompiled Stage Reuse (`resolve-exe-shared-stage`):
//      - Same-package modules (`own-libdir`), the entry module (`ctx`), and live
//        `inflight` jobs retain strict Model-66 exact `(cc-sig, link-opts, cc-cfg)`
//        matching.
//      - Precompiled on-disk external library dependencies (`libdir != own-libdir`,
//        non-entry, non-inflight, dynamic `shared-libgerbil?`) reuse their staged
//        `.bundle-obj/<rel>~0.{c,o}` whenever `fresh`, `saved-link == exe-link`,
//        `saved-cc-cfg == exe-cc-cfg`, and `abiFlags(saved-cc) == abiFlags(exe-cc)`,
//        ignoring package-local `-I`/`-O` flags so linking an executable never
//        recompiles 130+ upstream library modules.
//   2. P-Core-Bounded `gsc -i` Worker Pool + Watermark GC:
//      - Removes the artificial `ceil(cores/2)` half-cap in `gsc-worker-pool-cap`,
//        scaling to `max(1, min(cores, pcores, mem_gb))` under the unified admission
//        governor (`active_gsc + active_cc <= cores`).
//      - Runs `(##gc)` only when worker heap exceeds `GC_WATERMARK` (25% of cap)
//        before checking `RECYCLE_LIMIT` (50% of cap), eliminating pointless GC sweeps
//        after tiny modules while preserving strict heap recycling bounds.

module cross_pkg_exe_stage_and_pcore_gsc_pool {
  const N_MODS: int
  const N_CORES: int
  const N_PCORES: int
  const N_MEM_GB: int
  const FAULT_MODE: int

  pure val MODS: Set[int] = 0.to(N_MODS - 1)
  pure val GSC_CAP: int = {
    val c1 = if (N_CORES < N_PCORES) N_CORES else N_PCORES
    val c2 = if (c1 < N_MEM_GB) c1 else N_MEM_GB
    if (c2 < 1) 1 else c2
  }

  // Abstract heap units (cap = 8; GC watermark = 2 (25%); recycle = 4 (50%))
  pure val HEAP_CAP: int = 8
  pure val GC_WATERMARK: int = 2
  pure val RECYCLE_LIMIT: int = 4

  // mod 0 = entry ctx; mod 1 = own-libdir dep; mod >= 2 = external-libdir deps
  pure def isEntry(m: int): bool = m == 0
  pure def isOwnPkg(m: int): bool = m <= 1
  pure def isExtPkg(m: int): bool = m >= 2

  // Stage resolution & exe-link state
  var staticLink: bool
  var exeCcLocal: int          // package-local flags (e.g. -I<repo>, -O2)
  var exeAbiFlag: int          // ABI-affecting flags (0=none, 1=-fsanitize=address)
  var exeLinkOpt: int          // gsc-link-opts (0=release, 1=-debug-source)
  var exeCcCfg: int            // toolchain cc-cfg (0=default)

  // Per-module stage state: "fresh" | "stale-hdr" | "scm-diff" | "inflight"
  var modStageState: int -> str
  // Per-module outcome: "pending" | "reused-exact" | "reused-ext" | "recompiled"
  var modOutcome: int -> str

  // Unified admission + P-core gsc worker pool state
  var activeGsc: int
  var activeCc: int
  var idleGsc: int
  var workerHeap: int
  var workerGarbage: int
  var leakedIdleHeap: bool

  pure def modCcLocal(m: int): int = if (isOwnPkg(m)) 1 else 0
  pure def modAbiFlag(m: int): int = 0
  pure def modLinkOpt(m: int): int = 0
  pure def modCcCfg(m: int): int = 0

  pure def exactSigMatch(m: int, eCc: int, eAbi: int, eLnk: int, eCfg: int): bool =
    modCcLocal(m) == eCc and modAbiFlag(m) == eAbi and modLinkOpt(m) == eLnk and modCcCfg(m) == eCfg

  pure def extAbiMatch(m: int, eAbi: int, eLnk: int, eCfg: int): bool = {
    val abiOk = if (FAULT_MODE == 3) true else (modAbiFlag(m) == eAbi)
    val lnkOk = if (FAULT_MODE == 4) true else (modLinkOpt(m) == eLnk)
    val cfgOk = modCcCfg(m) == eCfg
    abiOk and lnkOk and cfgOk
  }

  action init = all {
    staticLink' = false,
    exeCcLocal' = 1,
    exeAbiFlag' = 0,
    exeLinkOpt' = 0,
    exeCcCfg' = 0,
    modStageState' = MODS.mapBy(_ => "fresh"),
    modOutcome' = MODS.mapBy(_ => "pending"),
    activeGsc' = 0,
    activeCc' = 0,
    idleGsc' = 0,
    workerHeap' = 1,
    workerGarbage' = 0,
    leakedIdleHeap' = false,
  }

  // Non-deterministic build configuration perturbations (before resolving modules)
  action configureExe = {
    nondet newStatic = oneOf(Set(false, true))
    nondet newLocal = oneOf(Set(0, 1))
    nondet newAbi = oneOf(Set(0, 1))
    nondet newLink = oneOf(Set(0, 1))
    all {
      MODS.forall(m => modOutcome.get(m) == "pending"),
      staticLink' = newStatic,
      exeCcLocal' = newLocal,
      exeAbiFlag' = newAbi,
      exeLinkOpt' = newLink,
      exeCcCfg' = exeCcCfg,
      modStageState' = modStageState,
      modOutcome' = modOutcome,
      activeGsc' = activeGsc, activeCc' = activeCc, idleGsc' = idleGsc,
      workerHeap' = workerHeap, workerGarbage' = workerGarbage, leakedIdleHeap' = leakedIdleHeap,
    }
  }

  action mutateStageState = {
    nondet m = oneOf(MODS)
    nondet st = oneOf(Set("fresh", "stale-hdr", "scm-diff", "inflight"))
    all {
      modOutcome.get(m) == "pending",
      modStageState' = modStageState.set(m, st),
      staticLink' = staticLink, exeCcLocal' = exeCcLocal, exeAbiFlag' = exeAbiFlag,
      exeLinkOpt' = exeLinkOpt, exeCcCfg' = exeCcCfg,
      modOutcome' = modOutcome,
      activeGsc' = activeGsc, activeCc' = activeCc, idleGsc' = idleGsc,
      workerHeap' = workerHeap, workerGarbage' = workerGarbage, leakedIdleHeap' = leakedIdleHeap,
    }
  }

  // Resolve a pending module through `resolve-exe-shared-stage`
  action resolveModuleStage = {
    nondet m = oneOf(MODS)
    val st = modStageState.get(m)
    val allowShared = if (FAULT_MODE == 6) true else not(staticLink)
    val isInflight = st == "inflight"
    val freshOk =
      if (FAULT_MODE == 5) true
      else (st == "fresh" or isInflight)
    val exactOk = exactSigMatch(m, exeCcLocal, exeAbiFlag, exeLinkOpt, exeCcCfg)
    val extCandidate =
      if (FAULT_MODE == 1) (not(isEntry(m)) and not(isInflight))
      else if (FAULT_MODE == 2) (not(isInflight))
      else (isExtPkg(m) and not(isEntry(m)) and not(isInflight))
    val extOk = extCandidate and extAbiMatch(m, exeAbiFlag, exeLinkOpt, exeCcCfg)
    val outcome =
      if (not(allowShared) or not(freshOk)) "recompiled"
      else if (exactOk) "reused-exact"
      else if (extOk) "reused-ext"
      else "recompiled"
    all {
      modOutcome.get(m) == "pending",
      modOutcome' = modOutcome.set(m, outcome),
      staticLink' = staticLink, exeCcLocal' = exeCcLocal, exeAbiFlag' = exeAbiFlag,
      exeLinkOpt' = exeLinkOpt, exeCcCfg' = exeCcCfg,
      modStageState' = modStageState,
      activeGsc' = activeGsc, activeCc' = activeCc, idleGsc' = idleGsc,
      workerHeap' = workerHeap, workerGarbage' = workerGarbage, leakedIdleHeap' = leakedIdleHeap,
    }
  }

  // Acquire a `gsc -i` worker under unified admission + P-core pool cap
  action acquireGscWorker = {
    val capLimit = if (FAULT_MODE == 7) (GSC_CAP + 1) else GSC_CAP
    val reuseIdle = idleGsc > 0
    all {
      activeGsc + activeCc < N_CORES,
      if (reuseIdle) true else (activeGsc + idleGsc < capLimit),
      activeGsc' = activeGsc + 1,
      idleGsc' = if (reuseIdle) (idleGsc - 1) else idleGsc,
      activeCc' = activeCc,
      staticLink' = staticLink, exeCcLocal' = exeCcLocal, exeAbiFlag' = exeAbiFlag,
      exeLinkOpt' = exeLinkOpt, exeCcCfg' = exeCcCfg,
      modStageState' = modStageState, modOutcome' = modOutcome,
      workerHeap' = workerHeap, workerGarbage' = workerGarbage, leakedIdleHeap' = leakedIdleHeap,
    }
  }

  // Finish a `gsc -i` job: allocate live+garbage, watermark-GC if > 25%, recycle if > 50%
  action releaseGscWorker = {
    nondet addLive = oneOf(Set(0, 2, 4))
    nondet addGarb = oneOf(Set(0, 2))
    val preLive = if (workerHeap + addLive > HEAP_CAP) HEAP_CAP else (workerHeap + addLive)
    val preTotal = if (preLive + workerGarbage + addGarb > HEAP_CAP) HEAP_CAP else (preLive + workerGarbage + addGarb)
    val ranGc = preTotal > GC_WATERMARK
    val postHeap = if (ranGc) preLive else preTotal
    val doRecycle =
      if (FAULT_MODE == 8) false
      else (postHeap > RECYCLE_LIMIT)
    all {
      activeGsc > 0,
      activeGsc' = activeGsc - 1,
      idleGsc' = if (doRecycle) idleGsc else (idleGsc + 1),
      workerHeap' = if (doRecycle) 1 else postHeap,
      workerGarbage' = if (doRecycle or ranGc) 0 else (preTotal - preLive),
      leakedIdleHeap' = (leakedIdleHeap or (not(doRecycle) and postHeap > RECYCLE_LIMIT)),
      activeCc' = activeCc,
      staticLink' = staticLink, exeCcLocal' = exeCcLocal, exeAbiFlag' = exeAbiFlag,
      exeLinkOpt' = exeLinkOpt, exeCcCfg' = exeCcCfg,
      modStageState' = modStageState, modOutcome' = modOutcome,
    }
  }

  action acquireCcWorker = all {
    activeGsc + activeCc < N_CORES,
    activeCc' = activeCc + 1,
    activeGsc' = activeGsc, idleGsc' = idleGsc,
    staticLink' = staticLink, exeCcLocal' = exeCcLocal, exeAbiFlag' = exeAbiFlag,
    exeLinkOpt' = exeLinkOpt, exeCcCfg' = exeCcCfg,
    modStageState' = modStageState, modOutcome' = modOutcome,
    workerHeap' = workerHeap, workerGarbage' = workerGarbage, leakedIdleHeap' = leakedIdleHeap,
  }

  action releaseCcWorker = all {
    activeCc > 0,
    activeCc' = activeCc - 1,
    activeGsc' = activeGsc, idleGsc' = idleGsc,
    staticLink' = staticLink, exeCcLocal' = exeCcLocal, exeAbiFlag' = exeAbiFlag,
    exeLinkOpt' = exeLinkOpt, exeCcCfg' = exeCcCfg,
    modStageState' = modStageState, modOutcome' = modOutcome,
    workerHeap' = workerHeap, workerGarbage' = workerGarbage, leakedIdleHeap' = leakedIdleHeap,
  }

  action step = any {
    configureExe,
    mutateStageState,
    resolveModuleStage,
    acquireGscWorker,
    releaseGscWorker,
    acquireCcWorker,
    releaseCcWorker,
  }

  // ==================== SAFETY INVARIANTS ====================

  // 1. Entry module `ctx` NEVER uses external-package flag relaxation.
  val inv_EntryModuleNeverUsesExternalRelaxation: bool =
    MODS.forall(m => isEntry(m) implies modOutcome.get(m) != "reused-ext")

  // 2. Same-package modules (`own-libdir`) NEVER reuse without exact `(cc, abi, link, cfg)` match.
  val inv_SamePkgAlwaysRequiresExactCcSig: bool =
    MODS.forall(m =>
      (isOwnPkg(m) and (modOutcome.get(m) == "reused-exact" or modOutcome.get(m) == "reused-ext"))
        implies exactSigMatch(m, exeCcLocal, exeAbiFlag, exeLinkOpt, exeCcCfg)
    )

  // 3. Reuse strictly rejects ABI flag, gsc-link-opts, cc-cfg, or static-link mismatches.
  val inv_ExternalPkgRejectsAbiOrLinkOrCfgMismatch: bool =
    MODS.forall(m =>
      (modOutcome.get(m) == "reused-ext" or modOutcome.get(m) == "reused-exact") implies (
        not(staticLink) and
        modAbiFlag(m) == exeAbiFlag and
        modLinkOpt(m) == exeLinkOpt and
        modCcCfg(m) == exeCcCfg
      )
    )

  // 4. External-package reuse strictly rejects stale headers, scm != runtime-scm, or inflight stages.
  val inv_ExternalPkgRejectsStaleHeaderOrMismatchedScm: bool =
    MODS.forall(m =>
      (modOutcome.get(m) == "reused-ext" implies modStageState.get(m) == "fresh") and
      (modOutcome.get(m) == "reused-exact" implies (
        modStageState.get(m) == "fresh" or modStageState.get(m) == "inflight"
      ))
    )

  // 5. External-package modules differing ONLY on package-local cc-opts reuse precompiled stage cleanly.
  val inv_ExternalPkgReusesValidPrecompiledStage: bool =
    MODS.forall(m =>
      (isExtPkg(m) and modOutcome.get(m) == "recompiled") implies (
        staticLink or
        modStageState.get(m) != "fresh" or
        modAbiFlag(m) != exeAbiFlag or
        modLinkOpt(m) != exeLinkOpt or
        modCcCfg(m) != exeCcCfg
      )
    )

  // 6. P-core & RAM bounded gsc worker pool cap (`live_gsc <= max(1, min(N_CORES, N_PCORES, N_MEM_GB))`).
  val inv_GscPoolBoundedByPCoresAndRam: bool =
    activeGsc + idleGsc <= GSC_CAP and activeGsc >= 0 and idleGsc >= 0

  // 7. Unified admission conserves total host concurrency (`active_gsc + active_cc <= N_CORES`).
  val inv_UnifiedAdmissionTotalConcurrencyConserved: bool =
    activeGsc + activeCc <= N_CORES and activeCc >= 0

  // 8. Watermark-GC + recycle invariant: no idle gsc worker ever retains heap > RECYCLE_LIMIT.
  val inv_GscWorkerHeapNeverLeaksAboveRecycleLimit: bool =
    not(leakedIdleHeap)

  val safetyInv: bool =
    inv_EntryModuleNeverUsesExternalRelaxation and
    inv_SamePkgAlwaysRequiresExactCcSig and
    inv_ExternalPkgRejectsAbiOrLinkOrCfgMismatch and
    inv_ExternalPkgRejectsStaleHeaderOrMismatchedScm and
    inv_ExternalPkgReusesValidPrecompiledStage and
    inv_GscPoolBoundedByPCoresAndRam and
    inv_UnifiedAdmissionTotalConcurrencyConserved and
    inv_GscWorkerHeapNeverLeaksAboveRecycleLimit
}

module cross_pkg_exe_stage_and_pcore_gsc_pool_ok {
  import cross_pkg_exe_stage_and_pcore_gsc_pool(
    N_MODS = 3, N_CORES = 3, N_PCORES = 2, N_MEM_GB = 4, FAULT_MODE = 0
  ).*
}

module cross_pkg_exe_stage_and_pcore_gsc_pool_sim {
  import cross_pkg_exe_stage_and_pcore_gsc_pool(
    N_MODS = 6, N_CORES = 12, N_PCORES = 8, N_MEM_GB = 32, FAULT_MODE = 0
  ).*
}

module cross_pkg_exe_stage_and_pcore_gsc_pool_fault1 {
  import cross_pkg_exe_stage_and_pcore_gsc_pool(
    N_MODS = 3, N_CORES = 3, N_PCORES = 2, N_MEM_GB = 4, FAULT_MODE = 1
  ).*
}
module cross_pkg_exe_stage_and_pcore_gsc_pool_fault2 {
  import cross_pkg_exe_stage_and_pcore_gsc_pool(
    N_MODS = 3, N_CORES = 3, N_PCORES = 2, N_MEM_GB = 4, FAULT_MODE = 2
  ).*
}
module cross_pkg_exe_stage_and_pcore_gsc_pool_fault3 {
  import cross_pkg_exe_stage_and_pcore_gsc_pool(
    N_MODS = 3, N_CORES = 3, N_PCORES = 2, N_MEM_GB = 4, FAULT_MODE = 3
  ).*
}
module cross_pkg_exe_stage_and_pcore_gsc_pool_fault4 {
  import cross_pkg_exe_stage_and_pcore_gsc_pool(
    N_MODS = 3, N_CORES = 3, N_PCORES = 2, N_MEM_GB = 4, FAULT_MODE = 4
  ).*
}
module cross_pkg_exe_stage_and_pcore_gsc_pool_fault5 {
  import cross_pkg_exe_stage_and_pcore_gsc_pool(
    N_MODS = 3, N_CORES = 3, N_PCORES = 2, N_MEM_GB = 4, FAULT_MODE = 5
  ).*
}
module cross_pkg_exe_stage_and_pcore_gsc_pool_fault6 {
  import cross_pkg_exe_stage_and_pcore_gsc_pool(
    N_MODS = 3, N_CORES = 3, N_PCORES = 2, N_MEM_GB = 4, FAULT_MODE = 6
  ).*
}
module cross_pkg_exe_stage_and_pcore_gsc_pool_fault7 {
  import cross_pkg_exe_stage_and_pcore_gsc_pool(
    N_MODS = 3, N_CORES = 3, N_PCORES = 2, N_MEM_GB = 4, FAULT_MODE = 7
  ).*
}
module cross_pkg_exe_stage_and_pcore_gsc_pool_fault8 {
  import cross_pkg_exe_stage_and_pcore_gsc_pool(
    N_MODS = 3, N_CORES = 3, N_PCORES = 2, N_MEM_GB = 4, FAULT_MODE = 8
  ).*
}
