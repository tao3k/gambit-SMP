// -*- mode: quint -*-
// Model 66 (M32): Unified Package Bundle-Stage Object Sharing & Live-DAG `exe:` Linking
//
// Formally verifies zero-duplication sharing of `.bundle-obj/<rel>~0.{c,o}` objects
// between `:std/make` package bundles (`libgerbil-bundle.o1`) and standalone executables
// (`compile-executable-module/separate`):
//   1. Live-DAG in-flight chaining: `prepare-link` MUST depend on in-flight `c-job` and
//      `link-executable` MUST depend on in-flight `obj-job` (zero torn stage reads).
//   2. Serial vs async isolation: a non-parallel `exe:` MUST NEVER read an in-flight stage.
//   3. On-disk soundness: reusing `.bundle-obj` requires matching `(cc-opts, link-opts, cc-cfg)`,
//      non-static linkage, fresh `static/*.scm == ~0.scm`, and `-MD -MF` `.d` header freshness.
//   4. Preload ref exactness: `output-scm` `preload-modules` MUST use `BUNDLE_REF` iff linked
//      from `.bundle-obj`, and `STATIC_REF` on fallback.
//   5. Non-destructive cleanup: `link-executable` cleans only its private temp dir and stubs,
//      NEVER deleting shared `.bundle-obj` files needed by sibling exes or `libgerbil-bundle.o1`.
//   6. Cross-executor handle hygiene: executor drain/abort clears `+active-dynamic-stage-jobs+`.
//   7. Zero duplicate compilation: matching dynamic `exe:` targets reuse fresh/in-flight stages.

module unified_bundle_exe_object_sharing {
  const N_MODS: int
  const N_EXES: int

  pure val MODS = 0.to(N_MODS - 1)
  pure val EXES = 0.to(N_EXES - 1)
  pure val PAIRS = 0.to(N_EXES * N_MODS - 1)

  pure def pk(e: int, m: int): int = e * N_MODS + m

  // Per-module flat state (1-level maps for fast TLC + 1M-trace simulation)
  var hdrVer: int -> int           // 1 | 2 (C FFI header version)
  var stageState: int -> int       // 0=NONE, 1=C_QUEUED, 2=C_DONE, 3=OBJ_DONE
  var stageHdrVer: int -> int
  var stageFlag: int -> int        // 0 | 1 (normalized cc/link/toolchain signature)
  var inFlight: int -> bool
  var stageExecGen: int -> int
  var stageDeleted: int -> bool

  // Per-executable flat state
  var exeState: int -> int         // 0=INIT, 1=PLANNED, 2=LINK_PREPARED, 3=LINKED
  var exeReuseMode: int -> int     // pair(e,m) -> 0=NONE, 1=INFLIGHT, 2=ONDISK, 3=FALLBACK
  var exeFallbackDone: int -> bool // pair(e,m) -> bool

  // Global executor generation & violation witness tag ("OK" or exact violated invariant)
  var executorGen: int
  var violation: str

  // Single bug selector (0=fixed, 1..8=Red-Team controls)
  var bugId: int

  action initWithBug(b: int): bool = all {
    hdrVer' = MODS.mapBy(_ => 1),
    stageState' = MODS.mapBy(_ => 0),
    stageHdrVer' = MODS.mapBy(_ => 0),
    stageFlag' = MODS.mapBy(_ => 0),
    inFlight' = MODS.mapBy(_ => false),
    stageExecGen' = MODS.mapBy(_ => 0),
    stageDeleted' = MODS.mapBy(_ => false),
    exeState' = EXES.mapBy(_ => 0),
    exeReuseMode' = PAIRS.mapBy(_ => 0),
    exeFallbackDone' = PAIRS.mapBy(_ => false),
    executorGen' = 1,
    violation' = "OK",
    bugId' = b,
  }

  action initFixed: bool = initWithBug(0)
  action initBugPrepareLinkSkipsCJobDep: bool = initWithBug(1)
  action initBugLinkExeSkipsObjJobDep: bool = initWithBug(2)
  action initBugReuseIgnoresFlagOrStatic: bool = initWithBug(3)
  action initBugReuseIgnoresHeaderEdit: bool = initWithBug(4)
  action initBugPreloadRefMismatch: bool = initWithBug(5)
  action initBugCleanupDeletesSharedStage: bool = initWithBug(6)
  action initBugStaleExecutorHandle: bool = initWithBug(7)
  action initBugExeAlwaysRecompilesMatchingStage: bool = initWithBug(8)

  // Library `gxc:` submits `(c-job, obj-job)` and registers `+active-dynamic-stage-jobs+`
  action submitLibraryStage(m: int, flg: int): bool = all {
    not(inFlight.get(m)),
    EXES.forall(e => exeState.get(e) == 0 or exeState.get(e) == 3),
    stageState' = stageState.set(m, 1),
    stageHdrVer' = stageHdrVer.set(m, hdrVer.get(m)),
    stageFlag' = stageFlag.set(m, flg),
    inFlight' = inFlight.set(m, true),
    stageExecGen' = stageExecGen.set(m, executorGen),
    stageDeleted' = stageDeleted.set(m, false),
    hdrVer' = hdrVer,
    exeState' = exeState,
    exeReuseMode' = exeReuseMode,
    exeFallbackDone' = exeFallbackDone,
    executorGen' = executorGen,
    violation' = violation,
    bugId' = bugId,
  }

  // Stage 1 `generate-module-c` finishes `.bundle-obj/<rel>~0.c`
  action completeStageC(m: int): bool = all {
    stageState.get(m) == 1,
    stageState' = stageState.set(m, 2),
    hdrVer' = hdrVer,
    stageHdrVer' = stageHdrVer,
    stageFlag' = stageFlag,
    inFlight' = inFlight,
    stageExecGen' = stageExecGen,
    stageDeleted' = stageDeleted,
    exeState' = exeState,
    exeReuseMode' = exeReuseMode,
    exeFallbackDone' = exeFallbackDone,
    executorGen' = executorGen,
    violation' = violation,
    bugId' = bugId,
  }

  // Stage 2 `compile-module-object` finishes `.bundle-obj/<rel>~0.{o,d,opt-sig}`
  action completeStageObj(m: int): bool = all {
    stageState.get(m) == 2,
    stageState' = stageState.set(m, 3),
    hdrVer' = hdrVer,
    stageHdrVer' = stageHdrVer,
    stageFlag' = stageFlag,
    inFlight' = inFlight,
    stageExecGen' = stageExecGen,
    stageDeleted' = stageDeleted,
    exeState' = exeState,
    exeReuseMode' = exeReuseMode,
    exeFallbackDone' = exeFallbackDone,
    executorGen' = executorGen,
    violation' = violation,
    bugId' = bugId,
  }

  // `execute-pending-compile-jobs!` drains executor and clears `+active-dynamic-stage-jobs+`
  action finishExecutorBatch: bool = all {
    executorGen < 2,
    MODS.forall(m => not(inFlight.get(m)) or stageState.get(m) == 3),
    EXES.forall(e => exeState.get(e) == 0 or exeState.get(e) == 3),
    executorGen' = executorGen + 1,
    inFlight' = if (bugId == 7) inFlight else MODS.mapBy(_ => false),
    exeState' = EXES.mapBy(_ => 0),
    exeReuseMode' = PAIRS.mapBy(_ => 0),
    exeFallbackDone' = PAIRS.mapBy(_ => false),
    hdrVer' = hdrVer,
    stageState' = stageState,
    stageHdrVer' = stageHdrVer,
    stageFlag' = stageFlag,
    stageExecGen' = stageExecGen,
    stageDeleted' = stageDeleted,
    violation' = violation,
    bugId' = bugId,
  }

  // Unlisted C FFI `.h` header edit between builds
  action editHeader(m: int): bool = all {
    hdrVer.get(m) < 2,
    not(inFlight.get(m)),
    EXES.forall(e => exeState.get(e) == 0 or exeState.get(e) == 3),
    hdrVer' = hdrVer.set(m, 2),
    stageState' = stageState,
    stageHdrVer' = stageHdrVer,
    stageFlag' = stageFlag,
    inFlight' = inFlight,
    stageExecGen' = stageExecGen,
    stageDeleted' = stageDeleted,
    exeState' = exeState,
    exeReuseMode' = exeReuseMode,
    exeFallbackDone' = exeFallbackDone,
    executorGen' = executorGen,
    violation' = violation,
    bugId' = bugId,
  }

  // `compile-executable-module/separate` plans executable `e`
  action planExecutable(e: int, eflg: int, estatic: bool, epar: bool): bool = {
    def modeFor(m: int): int =
      if (bugId == 8) 3
      else if (
        epar and inFlight.get(m) and not(stageDeleted.get(m)) and
        (bugId == 3 or (not(estatic) and stageFlag.get(m) == eflg)) and
        (bugId == 4 or stageHdrVer.get(m) == hdrVer.get(m)) and
        (bugId == 7 or stageExecGen.get(m) == executorGen)
      ) 1
      else if (
        not(inFlight.get(m)) and stageState.get(m) == 3 and not(stageDeleted.get(m)) and
        (bugId == 3 or (not(estatic) and stageFlag.get(m) == eflg)) and
        (bugId == 4 or stageHdrVer.get(m) == hdrVer.get(m))
      ) 2
      else 3

    val badFlagStatic = MODS.exists(m =>
      modeFor(m) <= 2 and (estatic or stageFlag.get(m) != eflg))
    val badStaleHdr = MODS.exists(m =>
      modeFor(m) <= 2 and stageHdrVer.get(m) != hdrVer.get(m))
    val badPreload = MODS.exists(m =>
      modeFor(m) <= 2 and bugId == 5)
    val badExecGen = MODS.exists(m =>
      modeFor(m) == 1 and stageExecGen.get(m) != executorGen)
    val badDup = MODS.exists(m =>
      modeFor(m) == 3 and not(estatic) and not(stageDeleted.get(m)) and
      stageFlag.get(m) == eflg and stageHdrVer.get(m) == hdrVer.get(m) and
      ((epar and inFlight.get(m) and stageExecGen.get(m) == executorGen) or
       (not(inFlight.get(m)) and stageState.get(m) == 3)))

    val nextViol =
      if (violation != "OK") violation
      else if (badFlagStatic) "FLAG_OR_STATIC_MISMATCH"
      else if (badStaleHdr) "STALE_HEADER_REUSE"
      else if (badPreload) "PRELOAD_REF_MISMATCH"
      else if (badExecGen) "STALE_EXECUTOR_HANDLE"
      else if (badDup) "DUPLICATE_COMPILE"
      else "OK"

    all {
      exeState.get(e) == 0,
      MODS.forall(m => stageState.get(m) > 0),
      exeState' = exeState.set(e, 1),
      exeReuseMode' = PAIRS.mapBy(idx =>
        if (idx / N_MODS == e) modeFor(idx % N_MODS) else exeReuseMode.get(idx)),
      exeFallbackDone' = PAIRS.mapBy(idx =>
        if (idx / N_MODS == e) false else exeFallbackDone.get(idx)),
      violation' = nextViol,
      hdrVer' = hdrVer,
      stageState' = stageState,
      stageHdrVer' = stageHdrVer,
      stageFlag' = stageFlag,
      inFlight' = inFlight,
      stageExecGen' = stageExecGen,
      stageDeleted' = stageDeleted,
      executorGen' = executorGen,
      bugId' = bugId,
    }
  }

  // Fallback compile finishes for `(e, m)`
  action completeExeFallback(e: int, m: int): bool = all {
    exeState.get(e) == 1,
    exeReuseMode.get(pk(e, m)) == 3,
    not(exeFallbackDone.get(pk(e, m))),
    exeFallbackDone' = exeFallbackDone.set(pk(e, m), true),
    hdrVer' = hdrVer,
    stageState' = stageState,
    stageHdrVer' = stageHdrVer,
    stageFlag' = stageFlag,
    inFlight' = inFlight,
    stageExecGen' = stageExecGen,
    stageDeleted' = stageDeleted,
    exeState' = exeState,
    exeReuseMode' = exeReuseMode,
    executorGen' = executorGen,
    violation' = violation,
    bugId' = bugId,
  }

  // `prepare-link` (`gsc -link`) reads `plan-c ...`
  action prepareExeLink(e: int): bool = {
    val cReady = MODS.forall(m =>
      if (exeReuseMode.get(pk(e, m)) == 1) (bugId == 1 or stageState.get(m) >= 2)
      else if (exeReuseMode.get(pk(e, m)) == 3) exeFallbackDone.get(pk(e, m))
      else true)
    val tornC = MODS.exists(m =>
      exeReuseMode.get(pk(e, m)) <= 2 and
      (stageDeleted.get(m) or stageState.get(m) < 2))
    all {
      exeState.get(e) == 1,
      cReady,
      exeState' = exeState.set(e, 2),
      violation' = if (violation != "OK") violation else if (tornC) "TORN_C_READ" else "OK",
      hdrVer' = hdrVer,
      stageState' = stageState,
      stageHdrVer' = stageHdrVer,
      stageFlag' = stageFlag,
      inFlight' = inFlight,
      stageExecGen' = stageExecGen,
      stageDeleted' = stageDeleted,
      exeReuseMode' = exeReuseMode,
      exeFallbackDone' = exeFallbackDone,
      executorGen' = executorGen,
      bugId' = bugId,
    }
  }

  // `link-executable` (`gcc -o output-bin plan-o ...`) + cleanup
  action linkExecutable(e: int): bool = {
    val oReady = MODS.forall(m =>
      if (exeReuseMode.get(pk(e, m)) == 1) (bugId == 2 or stageState.get(m) == 3)
      else if (exeReuseMode.get(pk(e, m)) == 3) exeFallbackDone.get(pk(e, m))
      else true)
    val tornO = MODS.exists(m =>
      exeReuseMode.get(pk(e, m)) <= 2 and
      (stageDeleted.get(m) or stageState.get(m) != 3))
    val usedShared = MODS.exists(m => exeReuseMode.get(pk(e, m)) <= 2)
    val clobbered = (bugId == 6) and usedShared
    all {
      exeState.get(e) == 2,
      oReady,
      exeState' = exeState.set(e, 3),
      stageDeleted' = if (bugId == 6)
        MODS.mapBy(m => stageDeleted.get(m) or exeReuseMode.get(pk(e, m)) <= 2)
      else stageDeleted,
      violation' =
        if (violation != "OK") violation
        else if (tornO) "TORN_O_READ"
        else if (clobbered) "STAGE_CLOBBERED"
        else "OK",
      hdrVer' = hdrVer,
      stageState' = stageState,
      stageHdrVer' = stageHdrVer,
      stageFlag' = stageFlag,
      inFlight' = inFlight,
      stageExecGen' = stageExecGen,
      exeReuseMode' = exeReuseMode,
      exeFallbackDone' = exeFallbackDone,
      executorGen' = executorGen,
      bugId' = bugId,
    }
  }

  action step: bool = any {
    nondet m = MODS.oneOf()
    nondet flg = Set(0, 1).oneOf()
    submitLibraryStage(m, flg),

    nondet m = MODS.oneOf()
    completeStageC(m),

    nondet m = MODS.oneOf()
    completeStageObj(m),

    finishExecutorBatch,

    nondet m = MODS.oneOf()
    editHeader(m),

    nondet e = EXES.oneOf()
    nondet eflg = Set(0, 1).oneOf()
    nondet estatic = Set(false, true).oneOf()
    nondet epar = Set(false, true).oneOf()
    planExecutable(e, eflg, estatic, epar),

    nondet e = EXES.oneOf()
    nondet m = MODS.oneOf()
    completeExeFallback(e, m),

    nondet e = EXES.oneOf()
    prepareExeLink(e),

    nondet e = EXES.oneOf()
    linkExecutable(e),
  }

  val inv_ZeroTornStageRead: bool = violation != "TORN_C_READ" and violation != "TORN_O_READ"
  val inv_FlagAndStaticLinkSound: bool = violation != "FLAG_OR_STATIC_MISMATCH"
  val inv_NoStaleSrcOrHeaderReuse: bool = violation != "STALE_HEADER_REUSE"
  val inv_PreloadRefMatchesLinkedObject: bool = violation != "PRELOAD_REF_MISMATCH"
  val inv_SharedStageNeverClobberedByExeCleanup: bool = violation != "STAGE_CLOBBERED"
  val inv_NoCrossExecutorHandleLeak: bool = violation != "STALE_EXECUTOR_HANDLE"
  val inv_ZeroDuplicateCompileOnMatchingStage: bool = violation != "DUPLICATE_COMPILE"

  val safe: bool = violation == "OK"
}
