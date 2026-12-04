// -*- mode: quint -*-
// Model 63 (M29): Sound Compiler-Depfile (-MD -MF) C-FFI Object CAS &
// Stat-Validated `exe:` `zero-thread-clean?` Transitive Fastpath.
//
// Parameterized by `(N_WORKERS, N_HEADERS)`:
//   - Exhaustive TLC: `N_WORKERS=2, N_HEADERS=2`
//   - Oversubscribed 1,000,000-trace (1M) 8-shard simulation: `N_WORKERS=12, N_HEADERS=4`.

module ffi_depfile_cas_and_exe_fastpath {
  const N_WORKERS: int
  const N_HEADERS: int

  pure val WORKERS: Set[int] = 0.to(N_WORKERS - 1)
  pure val HEADERS: Set[int] = 0.to(N_HEADERS - 1)

  type HeaderState = {
    exists: bool,
    ver: int,
    mtime: int,
  }

  type FfiCasEntry = {
    present: bool,
    compiledHdrVers: int -> int,
    keyedHdrVers: int -> int,
    fromDepfile: bool,
  }

  type ExeFpEntry = {
    present: bool,
    savedBinTs: int,
    savedSrcTs: int,
    stableAtSave: bool,
  }

  type State = {
    bugFfiBypassOnStringLit: bool,
    bugFfiIgnoreHdrDigest: bool,
    bugFfiIgnoreDeletedHdr: bool,
    bugFfiCommitNoDepfile: bool,
    bugFfiIgnoreMidCompileRace: bool,
    bugExeFpIgnoreTransStatic: bool,
    bugExeFpIgnoreRaceWindow: bool,
    bugExeFpDisableClean: bool,

    clock: int,

    // Part 1: Pure-Scheme string-literal module & Real C-FFI module
    pureStrLitCompiled: bool,
    pureStrLitCasHit: bool,
    pureStrLitCasMissedAfterWarm: bool,

    hdrs: int -> HeaderState,
    ffiBaseIndexPresent: bool,
    ffiCas: int -> FfiCasEntry,
    ffiCasCount: int,
    ffiLookupCount: int,

    workerPhase: int -> int,
    workerStartHdrVers: int -> (int -> int),
    workerHasDepfile: int -> bool,
    workerObjMtime: int -> int,

    servedStaleFfiObj: bool,
    committedPoisonedFfiObj: bool,

    // Part 2: Stat-validated `exe:` `zero-thread-clean?` fastpath
    mainSrcTs: int,
    transStaticTs: int,
    exeBinTs: int,
    exeFp: ExeFpEntry,
    exeFastpathDone: bool,
    exeFastpathCheckedStableClean: bool,
    exeZeroThreadCleanHit: bool,
    exeSilentStale: bool,
    exeRaceWindowViolation: bool,
  }

  var st: State

  pure val DEFAULT_HDRS: int -> HeaderState =
    HEADERS.mapBy(_ => { exists: true, ver: 1, mtime: 1 })

  pure val DEFAULT_VER_MAP: int -> int =
    HEADERS.mapBy(_ => 1)

  pure val EMPTY_FFI_ENTRY: FfiCasEntry = {
    present: false,
    compiledHdrVers: DEFAULT_VER_MAP,
    keyedHdrVers: DEFAULT_VER_MAP,
    fromDepfile: false,
  }

  pure def mkInit(
    bStrLit: bool,
    bIgnDig: bool,
    bIgnDel: bool,
    bNoDep: bool,
    bMidRace: bool,
    bExeTrans: bool,
    bExeWin: bool,
    bExeDis: bool
  ): State = {
    bugFfiBypassOnStringLit: bStrLit,
    bugFfiIgnoreHdrDigest: bIgnDig,
    bugFfiIgnoreDeletedHdr: bIgnDel,
    bugFfiCommitNoDepfile: bNoDep,
    bugFfiIgnoreMidCompileRace: bMidRace,
    bugExeFpIgnoreTransStatic: bExeTrans,
    bugExeFpIgnoreRaceWindow: bExeWin,
    bugExeFpDisableClean: bExeDis,

    clock: 2,

    pureStrLitCompiled: false,
    pureStrLitCasHit: false,
    pureStrLitCasMissedAfterWarm: false,

    hdrs: DEFAULT_HDRS,
    ffiBaseIndexPresent: false,
    ffiCas: 0.to(1).mapBy(_ => EMPTY_FFI_ENTRY),
    ffiCasCount: 0,
    ffiLookupCount: 0,

    workerPhase: WORKERS.mapBy(_ => 0),
    workerStartHdrVers: WORKERS.mapBy(_ => DEFAULT_VER_MAP),
    workerHasDepfile: WORKERS.mapBy(_ => true),
    workerObjMtime: WORKERS.mapBy(_ => 0),

    servedStaleFfiObj: false,
    committedPoisonedFfiObj: false,

    mainSrcTs: 1,
    transStaticTs: 1,
    exeBinTs: 2,
    exeFp: { present: false, savedBinTs: 0, savedSrcTs: 0, stableAtSave: false },
    exeFastpathDone: false,
    exeFastpathCheckedStableClean: false,
    exeZeroThreadCleanHit: false,
    exeSilentStale: false,
    exeRaceWindowViolation: false,
  }

  action initFixed = {
    st' = mkInit(false, false, false, false, false, false, false, false)
  }

  // ---- Part 1 Actions: Pure-Scheme String Literal Module ----

  action stepPureStrLitBuild = all {
    not(st.pureStrLitCompiled),
    st' = { ...st, pureStrLitCompiled: true },
  }

  action stepPureStrLitLookup = all {
    st.pureStrLitCompiled,
    not(st.pureStrLitCasHit),
    not(st.pureStrLitCasMissedAfterWarm),
    if (st.bugFfiBypassOnStringLit) {
      st' = { ...st, pureStrLitCasMissedAfterWarm: true }
    } else {
      st' = { ...st, pureStrLitCasHit: true }
    }
  }

  // ---- Part 1 Actions: C-FFI Header Evolution & Depfile-Bound CAS ----

  action stepEditHeader(h: int): bool = all {
    st.hdrs.get(h).exists,
    st.hdrs.get(h).ver < 2,
    st.clock < 4,
    val newClock = st.clock + 1
    val cur = st.hdrs.get(h)
    st' = {
      ...st,
      clock: newClock,
      hdrs: st.hdrs.set(h, { exists: true, ver: cur.ver + 1, mtime: newClock }),
    }
  }

  action stepDeleteHeader(h: int): bool = all {
    st.hdrs.get(h).exists,
    st.ffiBaseIndexPresent,
    st.clock < 4,
    val newClock = st.clock + 1
    val cur = st.hdrs.get(h)
    st' = {
      ...st,
      clock: newClock,
      hdrs: st.hdrs.set(h, { ...cur, exists: false, mtime: newClock }),
    }
  }

  action stepWorkerStartCompile(w: int, useDepfile: bool): bool = all {
    st.workerPhase.get(w) == 0,
    HEADERS.forall(h => st.hdrs.get(h).exists),
    val snap = HEADERS.mapBy(h => st.hdrs.get(h).ver)
    st' = {
      ...st,
      workerPhase: st.workerPhase.set(w, 1),
      workerStartHdrVers: st.workerStartHdrVers.set(w, snap),
      workerHasDepfile: st.workerHasDepfile.set(w, useDepfile),
      workerObjMtime: st.workerObjMtime.set(w, st.clock),
    }
  }

  action stepWorkerCommitFfi(w: int): bool = all {
    st.workerPhase.get(w) == 1,
    st.ffiCasCount < 2,
    val hasDep = st.workerHasDepfile.get(w)
    val startVers = st.workerStartHdrVers.get(w)
    val objMt = st.workerObjMtime.get(w)
    val allExistNow = HEADERS.forall(h => st.hdrs.get(h).exists)
    val curVers = HEADERS.mapBy(h => st.hdrs.get(h).ver)
    val noMidCompileRace = HEADERS.forall(h => st.hdrs.get(h).mtime <= objMt)
    val canCommit =
      allExistNow and
      (if (st.bugFfiCommitNoDepfile) true else hasDep) and
      (if (st.bugFfiIgnoreMidCompileRace) true else noMidCompileRace)
    if (canCommit) {
      val slot = st.ffiCasCount
      val entry: FfiCasEntry = {
        present: true,
        compiledHdrVers: startVers,
        keyedHdrVers: curVers,
        fromDepfile: hasDep,
      }
      val poisoned = not(hasDep) or HEADERS.exists(h => startVers.get(h) != curVers.get(h))
      st' = {
        ...st,
        workerPhase: st.workerPhase.set(w, 2),
        ffiBaseIndexPresent: true,
        ffiCas: st.ffiCas.set(slot, entry),
        ffiCasCount: slot + 1,
        committedPoisonedFfiObj: st.committedPoisonedFfiObj or poisoned,
      }
    } else {
      st' = {
        ...st,
        workerPhase: st.workerPhase.set(w, 2),
      }
    }
  }

  action stepLookupFfiCas = all {
    st.ffiBaseIndexPresent,
    st.ffiCasCount > 0,
    st.ffiLookupCount < 3,
    val allExist = HEADERS.forall(h => st.hdrs.get(h).exists)
    val curVers = HEADERS.mapBy(h => st.hdrs.get(h).ver)
    val canHit =
      (if (st.bugFfiIgnoreDeletedHdr) true else allExist) and
      0.to(1).exists(slot =>
        val e = st.ffiCas.get(slot)
        e.present and
        (if (st.bugFfiIgnoreHdrDigest) true
         else HEADERS.forall(h => e.keyedHdrVers.get(h) == curVers.get(h)))
      )
    val hitIsStale =
      canHit and (
        not(allExist) or
        not(0.to(1).exists(slot =>
          val e = st.ffiCas.get(slot)
          e.present and
          HEADERS.forall(h => e.compiledHdrVers.get(h) == curVers.get(h))
        ))
      )
    st' = {
      ...st,
      ffiLookupCount: st.ffiLookupCount + 1,
      servedStaleFfiObj: st.servedStaleFfiObj or hitIsStale,
    }
  }

  // ---- Part 2 Actions: Stat-Validated `exe:` `zero-thread-clean?` Fastpath ----

  action stepTickClock = all {
    st.clock < 4,
    st' = { ...st, clock: st.clock + 1 },
  }

  action stepSaveExeFp = all {
    not(st.exeFp.present),
    val stable = (st.clock - st.exeBinTs >= 1) and (st.clock - st.mainSrcTs >= 1)
    val allowSave = if (st.bugExeFpIgnoreRaceWindow) true else stable
    all {
      allowSave,
      st' = {
        ...st,
        exeFp: {
          present: true,
          savedBinTs: st.exeBinTs,
          savedSrcTs: st.mainSrcTs,
          stableAtSave: stable,
        },
      }
    }
  }

  action stepTransitiveStaticEdit = all {
    st.exeFp.present,
    st.transStaticTs <= st.exeBinTs,
    st.clock < 4,
    val newClock = st.clock + 1
    st' = {
      ...st,
      clock: newClock,
      transStaticTs: newClock,
    }
  }

  action stepExeFastpathInspect = all {
    st.exeFp.present,
    not(st.exeFastpathDone),
    val statsMatch = (st.exeFp.savedBinTs == st.exeBinTs) and (st.exeFp.savedSrcTs == st.mainSrcTs)
    val stableNow = (st.clock - st.exeBinTs >= 1) and (st.clock - st.mainSrcTs >= 1)
    val transFresh = st.transStaticTs <= st.exeBinTs
    val srcFresh = st.mainSrcTs <= st.exeBinTs
    val windowOk = if (st.bugExeFpIgnoreRaceWindow) true else (stableNow and st.exeFp.stableAtSave)
    val transCheck = if (st.bugExeFpIgnoreTransStatic) true else transFresh
    val cleanClaim =
      if (st.bugExeFpDisableClean) false
      else (statsMatch and windowOk and srcFresh and transCheck)
    val trulyFresh = srcFresh and transFresh
    val trulyStableClean = statsMatch and stableNow and st.exeFp.stableAtSave and trulyFresh
    st' = {
      ...st,
      exeFastpathDone: true,
      exeFastpathCheckedStableClean: st.exeFastpathCheckedStableClean or trulyStableClean,
      exeZeroThreadCleanHit: st.exeZeroThreadCleanHit or (trulyStableClean and cleanClaim),
      exeSilentStale: st.exeSilentStale or (cleanClaim and not(trulyFresh)),
      exeRaceWindowViolation: st.exeRaceWindowViolation or (cleanClaim and not(stableNow and st.exeFp.stableAtSave)),
    }
  }

  action step = any {
    stepPureStrLitBuild,
    stepPureStrLitLookup,
    nondet h = oneOf(HEADERS)
    stepEditHeader(h),
    nondet h = oneOf(HEADERS)
    stepDeleteHeader(h),
    nondet w = oneOf(WORKERS)
    nondet useDep = oneOf(Set(true, false))
    stepWorkerStartCompile(w, useDep),
    nondet w = oneOf(WORKERS)
    stepWorkerCommitFfi(w),
    stepLookupFfiCas,
    stepTickClock,
    stepSaveExeFp,
    stepTransitiveStaticEdit,
    stepExeFastpathInspect,
  }

  // ---- Safety & Efficiency Invariants ----

  val inv_PureSchemeStringLiteralHitsDirectCas: bool =
    not(st.pureStrLitCasMissedAfterWarm)

  val inv_NoStaleFfiObjAfterHeaderEdit: bool =
    not(st.servedStaleFfiObj)

  val inv_FfiCommitRequiresValidDepfileAndNoRace: bool =
    not(st.committedPoisonedFfiObj)

  val inv_ExeFastpathNoSilentStale: bool =
    not(st.exeSilentStale)

  val inv_ExeFastpathRespectsRaceWindow: bool =
    not(st.exeRaceWindowViolation)

  val inv_CleanExeReachesZeroThreadClean: bool =
    not(st.exeFastpathCheckedStableClean) or st.exeZeroThreadCleanHit

  val safe: bool = all {
    inv_PureSchemeStringLiteralHitsDirectCas,
    inv_NoStaleFfiObjAfterHeaderEdit,
    inv_FfiCommitRequiresValidDepfileAndNoRace,
    inv_ExeFastpathNoSilentStale,
    inv_ExeFastpathRespectsRaceWindow,
    inv_CleanExeReachesZeroThreadClean,
  }

  // =================== ADVERSARIAL RED-TEAM CONTROLS (8/8) ===================

  action initBugFfiBypassOnStringLit = {
    st' = mkInit(true, false, false, false, false, false, false, false)
  }

  action initBugFfiIgnoreHdrDigest = {
    st' = mkInit(false, true, false, false, false, false, false, false)
  }

  action initBugFfiIgnoreDeletedHdr = {
    st' = mkInit(false, false, true, false, false, false, false, false)
  }

  action initBugFfiCommitNoDepfile = {
    st' = mkInit(false, false, false, true, false, false, false, false)
  }

  action initBugFfiIgnoreMidCompileRace = {
    st' = mkInit(false, false, false, false, true, false, false, false)
  }

  action initBugExeFpIgnoreTransStatic = {
    st' = mkInit(false, false, false, false, false, true, false, false)
  }

  action initBugExeFpIgnoreRaceWindow = {
    st' = mkInit(false, false, false, false, false, false, true, false)
  }

  action initBugExeFpDisableClean = {
    st' = mkInit(false, false, false, false, false, false, false, true)
  }
}
