// -*- mode: quint -*-
// Model 71 (M37): Unified Persistent Content-Addressed Library Stage CAS
//
// Models extending `:std/make/cas` (`cas-make-exe-obj-cache-hook`) to Gerbil
// dynamic library `.bundle-obj/*.{c,o}` stages while strictly preserving:
//   1. inv_LazyCasZeroStartupOnSmallLibOnly:
//        Small library-only builds (< MIN_DIRTY_CAS dirty modules) with no
//        pre-existing `cache/cas` NEVER create `cache/cas` (Model 59 parity).
//   2. inv_LeaseHeldAcrossAllDeferredCasOps:
//        Unified `CasLease` remains held across all deferred `compile-executor`
//        CAS lookups and commits, released only after `execute-pending-compile-jobs!`.
//   3. inv_DynStageNamespaceAndOptIsolation:
//        Dynamic-stage keys bind `'dyn-stage-v1`, `phi?` (`-O0` vs `-O2`),
//        `cc-opts`, and `cc-cfg`; they never collide with `exe:` objects or
//        mismatched compiler flags.
//   4. inv_FfiHeaderSoundnessAndNoRaceCommit:
//        C-FFI modules verify on-disk header digests on lookup and refuse
//        commit if depfile is missing or a header raced (`h-mt > o-mtime`).
//   5. inv_WritableClonedStageNeverHardlinksCasBlob:
//        Persistent `.bundle-obj/*.{c,o}` outputs are materialized writable
//        (APFS `clonefile` + chmod 0644 or copy, never read-only hardlink),
//        preventing EACCES on later incremental overwrites and CAS corruption.
//   6. inv_CasHitMaterializesDepfileAndCausalMtimes:
//        Every CAS hit materializes a non-empty valid `stage-d` depfile,
//        refreshes mtimes (`scm <= c <= o`, `hdr <= o`), and writes `stage-opt-sig`
//        before `obj_done`.
//   7. inv_FailedCompileNeverCommitsCas:
//        Failed `gsc`/`cc` compilations never publish to CAS.
//   8. inv_ExeAndBundleBarrierWaitForObjDone:
//        Downstream `link-package-bundle` and `exe:` consume `.bundle-obj`
//        strictly after `obj_done` (never during `"c_hit"` or `"c_compiled"`).

module unified_library_stage_cas {
  const N_MODS: int
  const MIN_DIRTY_CAS: int
  const FAULT_MODE: int

  pure val MODS: Set[int] = 1.to(N_MODS)

  // Key encoding: (ns * 10000) + (m * 1000) + (phi * 100) + (cc * 10) + hdr
  // ns = 1 (dyn-stage-v1), ns = 2 (exe-stage)
  pure def encodeKey(ns: int, m: int, phi: int, cc: int, hdr: int): int =
    ns * 10000 + m * 1000 + phi * 100 + cc * 10 + hdr

  var round: int               // 0 = before build1, 1 = build1, 2 = between builds, 3 = build2, 4 = finished
  var buildPhase: str          // "idle", "running", "draining", "linked", "aborted"
  var dirtyCount: int
  var casExistedBefore: bool
  var casCreated: bool
  var casEnabled: bool
  var leaseActive: bool

  // CAS store holds valid committed keys (pre-seeded with exe-stage keys to test namespace isolation)
  var casKeys: Set[int]
  var ffiHdrVer: int           // 1 or 2 (header version on disk for FFI module m=1)
  var ccVer: int               // 1 or 2 (compile flag / cc-cfg version)
  var hdrRaced: bool           // true if header mutated mid-compile for m=1

  // Per-module state within active build
  var modState: int -> str     // "idle", "pending", "c_hit", "c_compiled", "obj_done", "err"
  var modKeyUsed: int -> int   // exact key materialized/compiled into .bundle-obj
  var modWritable: int -> bool
  var modDepFresh: int -> bool
  var modOptSig: int -> bool
  var modFromCas: int -> bool

  // Violation / hazard latches (proving invariants fail under Red-Team faults)
  var casOpWithoutLease: bool
  var casBlobCorrupted: bool
  var stageEacces: bool
  var badCasCommit: bool
  var prematureConsume: bool

  pure def isFfi(m: int): bool = m == 1
  pure def modPhi(m: int): int = if (m == 2) 1 else 0
  pure def modHdr(m: int, h: int): int = if (isFfi(m)) h else 0
  pure def expectedDynKey(m: int, cc: int, h: int): int =
    encodeKey(1, m, modPhi(m), cc, modHdr(m, h))

  action init: bool = all {
    round' = 0,
    buildPhase' = "idle",
    dirtyCount' = 0,
    casExistedBefore' = false,
    casCreated' = false,
    casEnabled' = false,
    leaseActive' = false,
    // Pre-seed exe-namespace key for m=1..N_MODS so Fault 3 can falsely hit it
    casKeys' = MODS.map(m => encodeKey(2, m, modPhi(m), 1, modHdr(m, 1))),
    ffiHdrVer' = 1,
    ccVer' = 1,
    hdrRaced' = false,
    modState' = MODS.mapBy(_ => "idle"),
    modKeyUsed' = MODS.mapBy(_ => 0),
    modWritable' = MODS.mapBy(_ => true),
    modDepFresh' = MODS.mapBy(_ => false),
    modOptSig' = MODS.mapBy(_ => false),
    modFromCas' = MODS.mapBy(_ => false),
    casOpWithoutLease' = false,
    casBlobCorrupted' = false,
    stageEacces' = false,
    badCasCommit' = false,
    prematureConsume' = false,
  }

  // Start Build 1 or Build 2 with nondeterministic dirtyCount (1..N_MODS)
  action startBuild: bool = all {
    (round == 0 or round == 2),
    buildPhase == "idle",
    nondet dc = 1.to(N_MODS).oneOf()
    nondet preExist = Set(false, true).oneOf()
    val existed = if (round == 0) preExist else casCreated
    val shouldEnable =
      if (FAULT_MODE == 1) true
      else (dc >= MIN_DIRTY_CAS)
    val nextRound = if (round == 0) 1 else 3
    all {
      round' = nextRound,
      buildPhase' = "running",
      dirtyCount' = dc,
      casExistedBefore' = existed,
      casEnabled' = shouldEnable,
      casCreated' = (existed or shouldEnable),
      leaseActive' = shouldEnable,
      hdrRaced' = false,
      modState' = MODS.mapBy(m => if (m <= dc) "pending" else "idle"),
      modKeyUsed' = MODS.mapBy(_ => 0),
      modWritable' = modWritable,
      modDepFresh' = MODS.mapBy(_ => false),
      modOptSig' = MODS.mapBy(_ => false),
      modFromCas' = MODS.mapBy(_ => false),
      casKeys' = casKeys,
      ffiHdrVer' = ffiHdrVer,
      ccVer' = ccVer,
      casOpWithoutLease' = casOpWithoutLease,
      casBlobCorrupted' = casBlobCorrupted,
      stageEacces' = stageEacces,
      badCasCommit' = badCasCommit,
      prematureConsume' = prematureConsume,
    }
  }

  // Stage-0 finishes and enters native compile-executor drain
  action enterDrain: bool = {
    // Fault 2: prematurely releases CasLease BEFORE compile-executor drains
    val nextLease = if (FAULT_MODE == 2) false else leaseActive
    all {
      buildPhase == "running",
      buildPhase' = "draining",
      leaseActive' = nextLease,
      round' = round,
      dirtyCount' = dirtyCount,
      casExistedBefore' = casExistedBefore,
      casCreated' = casCreated,
      casEnabled' = casEnabled,
      casKeys' = casKeys,
      ffiHdrVer' = ffiHdrVer,
      ccVer' = ccVer,
      hdrRaced' = hdrRaced,
      modState' = modState,
      modKeyUsed' = modKeyUsed,
      modWritable' = modWritable,
      modDepFresh' = modDepFresh,
      modOptSig' = modOptSig,
      modFromCas' = modFromCas,
      casOpWithoutLease' = casOpWithoutLease,
      casBlobCorrupted' = casBlobCorrupted,
      stageEacces' = stageEacces,
      badCasCommit' = badCasCommit,
      prematureConsume' = prematureConsume,
    }
  }

  // c-job: CAS lookup HIT for pending module m
  action cJobCasHit(m: int): bool = {
    val wantKey = expectedDynKey(m, ccVer, ffiHdrVer)
    val bugNsKey = encodeKey(2, m, modPhi(m), 1, modHdr(m, 1))
    val bugStaleHdrKey = encodeKey(1, m, modPhi(m), ccVer, 1)
    val matchedKey =
      if (casKeys.contains(wantKey)) wantKey
      else if (FAULT_MODE == 3 and casKeys.contains(bugNsKey)) bugNsKey
      else if (FAULT_MODE == 4 and isFfi(m) and casKeys.contains(bugStaleHdrKey)) bugStaleHdrKey
      else 0
    all {
      (buildPhase == "running" or buildPhase == "draining"),
      casEnabled,
      modState.get(m) == "pending",
      matchedKey != 0,
      modState' = modState.set(m, "c_hit"),
      modKeyUsed' = modKeyUsed.set(m, matchedKey),
      modWritable' = modWritable.set(m, FAULT_MODE != 5),
      modDepFresh' = modDepFresh.set(m, FAULT_MODE != 6),
      modFromCas' = modFromCas.set(m, true),
      casOpWithoutLease' = (casOpWithoutLease or not(leaseActive)),
      round' = round,
      buildPhase' = buildPhase,
      dirtyCount' = dirtyCount,
      casExistedBefore' = casExistedBefore,
      casCreated' = casCreated,
      casEnabled' = casEnabled,
      leaseActive' = leaseActive,
      casKeys' = casKeys,
      ffiHdrVer' = ffiHdrVer,
      ccVer' = ccVer,
      hdrRaced' = hdrRaced,
      modOptSig' = modOptSig,
      casBlobCorrupted' = casBlobCorrupted,
      stageEacces' = stageEacces,
      badCasCommit' = badCasCommit,
      prematureConsume' = prematureConsume,
    }
  }

  // c-job: CAS miss (or CAS disabled) -> run gsc -c
  action cJobCompileC(m: int): bool = {
    val wantKey = expectedDynKey(m, ccVer, ffiHdrVer)
    val roHazard = not(modWritable.get(m))
    all {
      (buildPhase == "running" or buildPhase == "draining"),
      modState.get(m) == "pending",
      (not(casEnabled) or not(casKeys.contains(wantKey))),
      modState' = modState.set(m, "c_compiled"),
      modKeyUsed' = modKeyUsed.set(m, wantKey),
      modWritable' = modWritable.set(m, true),
      modFromCas' = modFromCas.set(m, false),
      casOpWithoutLease' = (casOpWithoutLease or (casEnabled and not(leaseActive))),
      stageEacces' = (stageEacces or roHazard),
      casBlobCorrupted' = (casBlobCorrupted or roHazard),
      round' = round,
      buildPhase' = buildPhase,
      dirtyCount' = dirtyCount,
      casExistedBefore' = casExistedBefore,
      casCreated' = casCreated,
      casEnabled' = casEnabled,
      leaseActive' = leaseActive,
      casKeys' = casKeys,
      ffiHdrVer' = ffiHdrVer,
      ccVer' = ccVer,
      hdrRaced' = hdrRaced,
      modDepFresh' = modDepFresh,
      modOptSig' = modOptSig,
      badCasCommit' = badCasCommit,
      prematureConsume' = prematureConsume,
    }
  }

  // Mid-compile FFI header race (header edited while m=1 is between c_compiled and obj_done)
  action ffiHeaderRace: bool = all {
    (buildPhase == "running" or buildPhase == "draining"),
    modState.get(1) == "c_compiled",
    ffiHdrVer == 1,
    ffiHdrVer' = 2,
    hdrRaced' = true,
    round' = round,
    buildPhase' = buildPhase,
    dirtyCount' = dirtyCount,
    casExistedBefore' = casExistedBefore,
    casCreated' = casCreated,
    casEnabled' = casEnabled,
    leaseActive' = leaseActive,
    casKeys' = casKeys,
    ccVer' = ccVer,
    modState' = modState,
    modKeyUsed' = modKeyUsed,
    modWritable' = modWritable,
    modDepFresh' = modDepFresh,
    modOptSig' = modOptSig,
    modFromCas' = modFromCas,
    casOpWithoutLease' = casOpWithoutLease,
    casBlobCorrupted' = casBlobCorrupted,
    stageEacces' = stageEacces,
    badCasCommit' = badCasCommit,
    prematureConsume' = prematureConsume,
  }

  // obj-job completes after CAS hit (skips gcc, writes stage-opt-sig & stage-ldd)
  action objJobFinishHit(m: int): bool = all {
    (buildPhase == "running" or buildPhase == "draining"),
    modState.get(m) == "c_hit",
    modState' = modState.set(m, "obj_done"),
    modOptSig' = modOptSig.set(m, true),
    round' = round,
    buildPhase' = buildPhase,
    dirtyCount' = dirtyCount,
    casExistedBefore' = casExistedBefore,
    casCreated' = casCreated,
    casEnabled' = casEnabled,
    leaseActive' = leaseActive,
    casKeys' = casKeys,
    ffiHdrVer' = ffiHdrVer,
    ccVer' = ccVer,
    hdrRaced' = hdrRaced,
    modKeyUsed' = modKeyUsed,
    modWritable' = modWritable,
    modDepFresh' = modDepFresh,
    modFromCas' = modFromCas,
    casOpWithoutLease' = casOpWithoutLease,
    casBlobCorrupted' = casBlobCorrupted,
    stageEacces' = stageEacces,
    badCasCommit' = badCasCommit,
    prematureConsume' = prematureConsume,
  }

  // obj-job compiles with gcc and commits to CAS (when enabled and no FFI header race)
  action objJobCompileAndCommit(m: int): bool = {
    val raced = (isFfi(m) and hdrRaced)
    val shouldCommit = casEnabled and (not(raced) or FAULT_MODE == 4)
    val commitKey = modKeyUsed.get(m)
    val badRaceCommit = shouldCommit and raced
    all {
      (buildPhase == "running" or buildPhase == "draining"),
      modState.get(m) == "c_compiled",
      modState' = modState.set(m, "obj_done"),
      modDepFresh' = modDepFresh.set(m, true),
      modOptSig' = modOptSig.set(m, true),
      casKeys' = if (shouldCommit) casKeys.union(Set(commitKey)) else casKeys,
      casOpWithoutLease' = (casOpWithoutLease or (shouldCommit and not(leaseActive))),
      badCasCommit' = (badCasCommit or badRaceCommit),
      round' = round,
      buildPhase' = buildPhase,
      dirtyCount' = dirtyCount,
      casExistedBefore' = casExistedBefore,
      casCreated' = casCreated,
      casEnabled' = casEnabled,
      leaseActive' = leaseActive,
      ffiHdrVer' = ffiHdrVer,
      ccVer' = ccVer,
      hdrRaced' = hdrRaced,
      modKeyUsed' = modKeyUsed,
      modWritable' = modWritable,
      modFromCas' = modFromCas,
      casBlobCorrupted' = casBlobCorrupted,
      stageEacces' = stageEacces,
      prematureConsume' = prematureConsume,
    }
  }

  // obj-job fails compilation (e.g. broken C-FFI code): must NEVER commit to CAS
  action objJobFail(m: int): bool = {
    val commitOnErr = (casEnabled and FAULT_MODE == 7)
    all {
      (buildPhase == "running" or buildPhase == "draining"),
      modState.get(m) == "c_compiled",
      modState' = modState.set(m, "err"),
      buildPhase' = "aborted",
      leaseActive' = false,
      casKeys' = if (commitOnErr) casKeys.union(Set(modKeyUsed.get(m))) else casKeys,
      badCasCommit' = (badCasCommit or commitOnErr),
      round' = round,
      dirtyCount' = dirtyCount,
      casExistedBefore' = casExistedBefore,
      casCreated' = casCreated,
      casEnabled' = casEnabled,
      ffiHdrVer' = ffiHdrVer,
      ccVer' = ccVer,
      hdrRaced' = hdrRaced,
      modKeyUsed' = modKeyUsed,
      modWritable' = modWritable,
      modDepFresh' = modDepFresh,
      modOptSig' = modOptSig,
      modFromCas' = modFromCas,
      casOpWithoutLease' = casOpWithoutLease,
      casBlobCorrupted' = casBlobCorrupted,
      stageEacces' = stageEacces,
      prematureConsume' = prematureConsume,
    }
  }

  // Downstream link-package-bundle / exe: consumes all dirty modules' .bundle-obj
  action linkBundleAndExe: bool = {
    val allObjDone = MODS.forall(m => m > dirtyCount or modState.get(m) == "obj_done")
    val anyMidStage = MODS.exists(m => m <= dirtyCount and (modState.get(m) == "c_hit" or modState.get(m) == "c_compiled"))
    all {
      buildPhase == "draining",
      (allObjDone or (FAULT_MODE == 8 and anyMidStage)),
      buildPhase' = "linked",
      prematureConsume' = (prematureConsume or not(allObjDone)),
      round' = round,
      dirtyCount' = dirtyCount,
      casExistedBefore' = casExistedBefore,
      casCreated' = casCreated,
      casEnabled' = casEnabled,
      leaseActive' = leaseActive,
      casKeys' = casKeys,
      ffiHdrVer' = ffiHdrVer,
      ccVer' = ccVer,
      hdrRaced' = hdrRaced,
      modState' = modState,
      modKeyUsed' = modKeyUsed,
      modWritable' = modWritable,
      modDepFresh' = modDepFresh,
      modOptSig' = modOptSig,
      modFromCas' = modFromCas,
      casOpWithoutLease' = casOpWithoutLease,
      casBlobCorrupted' = casBlobCorrupted,
      stageEacces' = stageEacces,
      badCasCommit' = badCasCommit,
    }
  }

  // End build, release CasLease cleanly, and prepare for clean rebuild / edit
  action finishBuild: bool = all {
    buildPhase == "linked",
    nondet nextCc = Set(ccVer, 2).oneOf()
    nondet nextHdr = Set(ffiHdrVer, 2).oneOf()
    all {
      round' = if (round == 1) 2 else 4,
      buildPhase' = "idle",
      leaseActive' = false,
      ccVer' = nextCc,
      ffiHdrVer' = nextHdr,
      dirtyCount' = dirtyCount,
      casExistedBefore' = casExistedBefore,
      casCreated' = casCreated,
      casEnabled' = casEnabled,
      casKeys' = casKeys,
      hdrRaced' = false,
      modState' = MODS.mapBy(_ => "idle"),
      modKeyUsed' = MODS.mapBy(_ => 0),
      modWritable' = modWritable,
      modDepFresh' = MODS.mapBy(_ => false),
      modOptSig' = MODS.mapBy(_ => false),
      modFromCas' = MODS.mapBy(_ => false),
      casOpWithoutLease' = casOpWithoutLease,
      casBlobCorrupted' = casBlobCorrupted,
      stageEacces' = stageEacces,
      badCasCommit' = badCasCommit,
      prematureConsume' = prematureConsume,
    }
  }

  action stutter: bool = all {
    (round == 4 or buildPhase == "aborted"),
    round' = round,
    buildPhase' = buildPhase,
    dirtyCount' = dirtyCount,
    casExistedBefore' = casExistedBefore,
    casCreated' = casCreated,
    casEnabled' = casEnabled,
    leaseActive' = leaseActive,
    casKeys' = casKeys,
    ffiHdrVer' = ffiHdrVer,
    ccVer' = ccVer,
    hdrRaced' = hdrRaced,
    modState' = modState,
    modKeyUsed' = modKeyUsed,
    modWritable' = modWritable,
    modDepFresh' = modDepFresh,
    modOptSig' = modOptSig,
    modFromCas' = modFromCas,
    casOpWithoutLease' = casOpWithoutLease,
    casBlobCorrupted' = casBlobCorrupted,
    stageEacces' = stageEacces,
    badCasCommit' = badCasCommit,
    prematureConsume' = prematureConsume,
  }

  action step: bool = any {
    startBuild,
    enterDrain,
    nondet m = MODS.oneOf()
    any {
      cJobCasHit(m),
      cJobCompileC(m),
      objJobFinishHit(m),
      objJobCompileAndCommit(m),
      objJobFail(m),
    },
    ffiHeaderRace,
    linkBundleAndExe,
    finishBuild,
    stutter,
  }

  // ===== 8 Safety Invariants =====

  // 1. Small lib-only build (< MIN_DIRTY_CAS) never loads or creates CAS
  val inv_LazyCasZeroStartupOnSmallLibOnly: bool =
    (round == 0 or dirtyCount >= MIN_DIRTY_CAS) or (not(casEnabled) and (casExistedBefore or not(casCreated)))

  // 2. Every CAS lookup and commit runs strictly under an active CasLease
  val inv_LeaseHeldAcrossAllDeferredCasOps: bool =
    not(casOpWithoutLease)

  // 3. Dynamic-stage CAS hits match exact ('dyn-stage-v1, phi, ccVer, hdrVer)
  val inv_DynStageNamespaceAndOptIsolation: bool =
    MODS.forall(m =>
      not(modFromCas.get(m)) or
      (modState.get(m) != "c_hit" and modState.get(m) != "obj_done") or
      modKeyUsed.get(m) == expectedDynKey(m, ccVer, ffiHdrVer))

  // 4. FFI header soundness & no mid-compile header race commits
  val inv_FfiHeaderSoundnessAndNoRaceCommit: bool =
    not(badCasCommit) and
    (not(modFromCas.get(1)) or
     (modState.get(1) != "c_hit" and modState.get(1) != "obj_done") or
     modKeyUsed.get(1) == expectedDynKey(1, ccVer, ffiHdrVer))

  // 5. Writable cloned stages never hardlink immutable CAS blobs or cause EACCES
  val inv_WritableClonedStageNeverHardlinksCasBlob: bool =
    not(casBlobCorrupted) and
    not(stageEacces) and
    MODS.forall(m => modState.get(m) != "obj_done" or modWritable.get(m))

  // 6. CAS hit materializes valid non-empty depfile, causal mtimes, and stage-opt-sig
  val inv_CasHitMaterializesDepfileAndCausalMtimes: bool =
    MODS.forall(m =>
      modState.get(m) != "obj_done" or
      (modDepFresh.get(m) and modOptSig.get(m)))

  // 7. Failed compile never commits to CAS
  val inv_FailedCompileNeverCommitsCas: bool =
    not(badCasCommit)

  // 8. Downstream bundle/exe link waits strictly for obj_done
  val inv_ExeAndBundleBarrierWaitForObjDone: bool =
    not(prematureConsume)

  val safetyInv: bool = all {
    inv_LazyCasZeroStartupOnSmallLibOnly,
    inv_LeaseHeldAcrossAllDeferredCasOps,
    inv_DynStageNamespaceAndOptIsolation,
    inv_FfiHeaderSoundnessAndNoRaceCommit,
    inv_WritableClonedStageNeverHardlinksCasBlob,
    inv_CasHitMaterializesDepfileAndCausalMtimes,
    inv_FailedCompileNeverCommitsCas,
    inv_ExeAndBundleBarrierWaitForObjDone,
  }
}
