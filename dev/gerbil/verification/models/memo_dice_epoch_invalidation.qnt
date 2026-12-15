// Parameterized Quint formal model (Model 33):
// Red-Team vs Blue-Team verification of B1_SnapshotVFS + B2_EffectMemoEngine
// Verifying Traces, Early Cutoff, Negative ENOENT Lookups, 1s Mtime Race-Window Guard,
// Fail-Closed Impure Macro Provenance, and Dynamic Cycle Detection.
//
// Red-Team negative controls (all 5 must be caught by TLC):
//   1. initBug_SkipNegativeLookup            (creating previously ENOENT shadowed file missed)
//   2. initBug_TrustMtimeWithinRaceWindow    (same-second same-size edit missed by stat DB)
//   3. initBug_GhostUnrecordedMacroDep       (macro reads external file bypassing VfsObserve)
//   4. initBug_CacheImpureMacroAction        (impure action served from stale cache in epoch 2)
//   5. initBug_SkipDynamicCycleCheck         (A -> B -> A dynamic import/macro cycle hangs)

module memo_dice_epoch_invalidation {
  // Scenarios for Epoch 2 mutation:
  //   1: Body-only edit to dep (depIface unchanged, depBody v1->v2) -> MUST early cutoff K_MAIN!
  //   2: New shadowed file created (F_SHADOW: ENOENT -> present v1) -> MUST recompute K_MAIN!
  //   3: Same-second same-size edit to F_SRC inside 1s mtime race window -> MUST re-hash & recompute!
  //   4: Macro reads external schema file F_EXT (v1 -> v2) -> MUST recompute K_MAIN!
  //   5: Impure macro action (external world tick v1 -> v2, tracked files unchanged) -> MUST recompute!
  //   6: Dynamic import/macro cycle (K_CYC_A <-> K_CYC_B) -> MUST detect cycle and fail cleanly!

  type State = {
    scenario: int,
    epoch: int,       // 1 = initial build, 2 = after mutation
    phase: int,       // 0=e1_build, 1=mutate_fs, 2=e2_verify, 3=done

    // Ground truth VFS state
    srcVer: int,
    srcSize: int,
    srcMtime: int,
    clockNow: int,
    shadowExists: bool,
    shadowVer: int,
    depIfaceVer: int,
    depBodyVer: int,
    extFileVer: int,
    impureWorldVer: int,
    isImpure: bool,
    hasCycle: bool,

    // B1 stat digest-db cached entry for F_SRC
    dbSrcSize: int,
    dbSrcMtime: int,
    dbSrcVer: int,
    dbSrcValid: bool,

    // B2 Verifying Trace recorded during Epoch 1 for K_MAIN
    trSrcVer: int,
    trShadowExists: bool,
    trShadowRecorded: bool,
    trDepIfaceVer: int,
    trExtVer: int,
    trExtRecorded: bool,

    // K_MAIN Memo node state & output version
    mainOutVer: int,
    mainVerifiedEpoch: int,
    mainRecomputedInE2: bool,
    mainCutoffInE2: bool,
    cycleDetected: bool,
    cycleHung: bool,

    // Red-Team fault switches
    bugSkipNegativeLookup: bool,
    bugTrustRaceWindow: bool,
    bugGhostMacroDep: bool,
    bugCacheImpure: bool,
    bugSkipCycleCheck: bool,

    // Violation flags
    staleOutputSeen: bool,
    missedCutoffSeen: bool,
    cycleHangSeen: bool
  }

  var s: State

  pure def trueMainVer(st: State): int =
    st.srcVer * 1000
      + (if (st.shadowExists) st.shadowVer * 100 else 0)
      + st.depIfaceVer * 10
      + st.extFileVer
      + (if (st.isImpure) st.impureWorldVer * 10000 else 0)

  pure def mkState(
    scen: int,
    bSkipNeg: bool,
    bTrustRace: bool,
    bGhostExt: bool,
    bCacheImp: bool,
    bSkipCyc: bool
  ): State = {
    scenario: scen,
    epoch: 1,
    phase: 0,
    srcVer: 1,
    srcSize: 100,
    srcMtime: 50,
    clockNow: 50,
    shadowExists: false,
    shadowVer: 0,
    depIfaceVer: 1,
    depBodyVer: 1,
    extFileVer: 1,
    impureWorldVer: 1,
    isImpure: (scen == 5),
    hasCycle: (scen == 6),
    dbSrcSize: 0,
    dbSrcMtime: 0,
    dbSrcVer: 0,
    dbSrcValid: false,
    trSrcVer: 0,
    trShadowExists: false,
    trShadowRecorded: false,
    trDepIfaceVer: 0,
    trExtVer: 0,
    trExtRecorded: false,
    mainOutVer: 0,
    mainVerifiedEpoch: 0,
    mainRecomputedInE2: false,
    mainCutoffInE2: false,
    cycleDetected: false,
    cycleHung: false,
    bugSkipNegativeLookup: bSkipNeg,
    bugTrustRaceWindow: bTrustRace,
    bugGhostMacroDep: bGhostExt,
    bugCacheImpure: bCacheImp,
    bugSkipCycleCheck: bSkipCyc,
    staleOutputSeen: false,
    missedCutoffSeen: false,
    cycleHangSeen: false
  }

  action init = {
    nondet sc = Set(1, 2, 3, 4, 5, 6).oneOf()
    s' = mkState(sc, false, false, false, false, false)
  }
  action initFixed = init

  action initBug_SkipNegativeLookup = { s' = mkState(2, true, false, false, false, false) }
  action initBug_TrustMtimeWithinRaceWindow = { s' = mkState(3, false, true, false, false, false) }
  action initBug_GhostUnrecordedMacroDep = { s' = mkState(4, false, false, true, false, false) }
  action initBug_CacheImpureMacroAction = { s' = mkState(5, false, false, false, true, false) }
  action initBug_SkipDynamicCycleCheck = { s' = mkState(6, false, false, false, false, true) }

  // Epoch 1: Initial build computes K_MAIN and records Verifying Trace + VFS stat DB
  action buildEpoch1: bool = all {
    s.phase == 0,
    if (s.hasCycle) {
      val detected = not(s.bugSkipCycleCheck)
      s' = {
        ...s,
        phase: 3,
        cycleDetected: detected,
        cycleHung: not(detected),
        cycleHangSeen: s.cycleHangSeen or not(detected)
      }
    } else {
      // Stat DB only persists entry if outside race window (or if buggy, persists unconditionally)
      val safeToTrustMtime = (s.clockNow - s.srcMtime) >= 2
      val persistDb = if (s.bugTrustRaceWindow) true else safeToTrustMtime
      s' = {
        ...s,
        phase: 1,
        dbSrcSize: if (persistDb) s.srcSize else s.dbSrcSize,
        dbSrcMtime: if (persistDb) s.srcMtime else s.dbSrcMtime,
        dbSrcVer: if (persistDb) s.srcVer else s.dbSrcVer,
        dbSrcValid: persistDb,
        trSrcVer: s.srcVer,
        trShadowExists: s.shadowExists,
        trShadowRecorded: not(s.bugSkipNegativeLookup),
        trDepIfaceVer: s.depIfaceVer,
        trExtVer: s.extFileVer,
        trExtRecorded: not(s.bugGhostMacroDep),
        mainOutVer: trueMainVer(s),
        mainVerifiedEpoch: 1
      }
    }
  }

  // Between Epoch 1 and Epoch 2: Apply scenario-specific FS/world edit
  action mutateBetweenEpochs: bool = all {
    s.phase == 1,
    val nextDepBody = if (s.scenario == 1) 2 else s.depBodyVer
    val nextShadowEx = if (s.scenario == 2) true else s.shadowExists
    val nextShadowVer = if (s.scenario == 2) 1 else s.shadowVer
    // Scenario 3: same-size, same-second edit inside 1s mtime race window!
    val nextSrcVer = if (s.scenario == 3) 2 else s.srcVer
    val nextClock = if (s.scenario == 3) s.srcMtime else s.clockNow + 10
    val nextExtVer = if (s.scenario == 4) 2 else s.extFileVer
    val nextWorldVer = if (s.scenario == 5) 2 else s.impureWorldVer
    s' = {
      ...s,
      epoch: 2,
      phase: 2,
      depBodyVer: nextDepBody,
      shadowExists: nextShadowEx,
      shadowVer: nextShadowVer,
      srcVer: nextSrcVer,
      clockNow: nextClock,
      extFileVer: nextExtVer,
      impureWorldVer: nextWorldVer
    }
  }

  // Epoch 2: B2 Verifying Trace check & Early Cutoff / Recompute
  action verifyEpoch2: bool = all {
    s.phase == 2,
    // B1 VFS observation of F_SRC (respecting 1s mtime race window unless bugTrustRaceWindow)
    val withinRace = (s.clockNow - s.srcMtime) < 2
    val statHit =
      s.dbSrcValid
        and (s.dbSrcSize == s.srcSize)
        and (s.dbSrcMtime == s.srcMtime)
        and (if (s.bugTrustRaceWindow) true else not(withinRace))
    val observedSrcVer = if (statHit) s.dbSrcVer else s.srcVer

    // B2 checks Verifying Trace entries
    val srcChanged = (observedSrcVer != s.trSrcVer)
    val shadowChanged = s.trShadowRecorded and (s.shadowExists != s.trShadowExists)
    val depIfaceChanged = (s.depIfaceVer != s.trDepIfaceVer)
    val extChanged = s.trExtRecorded and (s.extFileVer != s.trExtVer)
    val mustRecomputeImpure = s.isImpure and not(s.bugCacheImpure)

    val needsRecompute =
      srcChanged or shadowChanged or depIfaceChanged or extChanged or mustRecomputeImpure

    val newOutVer = if (needsRecompute) trueMainVer(s) else s.mainOutVer
    val expectedOutVer = trueMainVer(s)
    val stale = (newOutVer != expectedOutVer)
    val missedCutoff = (s.scenario == 1) and needsRecompute

    s' = {
      ...s,
      phase: 3,
      mainOutVer: newOutVer,
      mainVerifiedEpoch: 2,
      mainRecomputedInE2: needsRecompute,
      mainCutoffInE2: not(needsRecompute),
      staleOutputSeen: s.staleOutputSeen or stale,
      missedCutoffSeen: s.missedCutoffSeen or missedCutoff
    }
  }

  action stutter: bool = all {
    s.phase == 3,
    s' = s
  }

  action step = any {
    buildEpoch1,
    mutateBetweenEpochs,
    verifyEpoch2,
    stutter
  }

  // === Formal Safety Invariants ===
  val inv_VerifyingTraceSound: bool = not(s.staleOutputSeen)
  val inv_EarlyCutoffOnBodyOnlyEdit: bool = not(s.missedCutoffSeen)
  val inv_DynamicCycleDetected: bool = not(s.cycleHangSeen)

  val safe: bool = all {
    inv_VerifyingTraceSound,
    inv_EarlyCutoffOnBodyOnlyEdit,
    inv_DynamicCycleDetected
  }
}
