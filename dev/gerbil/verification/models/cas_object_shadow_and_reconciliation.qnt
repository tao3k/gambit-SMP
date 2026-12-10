// Red-Team vs Blue-Team Exhaustive Quint/TLC Formal Model:
// Gerbil CAS High-Numbered `.oN` Shadowing, Multi-Agent Incremental Reconciliation,
// Atomic Canonical `.o1` Compilation, Snapshot Bundle Hygiene, and `gerbil clean`.
//
// Models real Gambit/Gerbil disk semantics:
//   - Contiguous `.o1 -> .o2 -> .o3` loader precedence over bundle & `.scm`
//   - Gambit `-linker-name` symbol binding (cannot rename `.o2` to `.o1`)
//   - Gap resurrection (`o1=0, o2=old` -> writing `o1=new` resurrects `o2=old`)
//   - Concurrent multi-agent builds (shared CAS + shared libdir), SIGKILL crashes,
//     coarse-FS racy stat windows, macro phase removal (`~1.o1`), bundle/Zero-C modes,
//     and rogue external manual `gxc` creating `.o2`/`.o3`.

module cas_object_shadow_and_reconciliation {
  pure val AGENTS = Set(1, 2)
  pure val SLOTS = Set(1, 2, 3)

  // Mode constants:
  //   0 = CG_O1   (CompilerGraph canonical .o1)
  //   1 = BUNDLE  (std/make libgerbil-bundle.o1, no standalone .oN)
  //   2 = ZEROC   (Zero-C dev-tier ~0.scm only, no standalone .oN or bundle)

  // Agent PC:
  //   0  = IDLE
  //   1  = CAS_HIT_LOCKED_NEED_PREPURGE
  //   2  = CAS_HIT_PREPURGED_NEED_SCM
  //   10 = CAS_HIT_SCM_WRITTEN_NEED_OBJ
  //   3  = CAS_HIT_WRITTEN_NEED_COMMIT
  //   4  = CAS_MISS_NEED_PRECLEAN
  //   5  = CAS_MISS_COMPILE_LOCKED
  //   6  = CAS_MISS_NEED_PUBLISH
  //   7  = CLEANING_LOCKED
  //   11 = FASTPATH_L3_CHECK
  //   8  = DONE
  //   9  = CRASHED

  type State = {
    // Physical disk state of one module in GERBIL_PATH/lib
    objSlots: int -> int,           // slot 1..3 -> version (0=absent, 1=v1, 2=v2)
    linkerMatch: int -> bool,       // slot 1..3 -> ___LNK symbol matches slot N
    objMtime: int -> int,           // slot 1..3 -> logical mtime
    ssiVer: int,                    // 0, 1, 2
    scmVer: int,                    // 0, 1, 2
    scmMtime: int,                  // logical mtime
    phiObjVer: int,                 // ~1.o1 version (v1 has macro phase, v2 removed it!)
    bundleVer: int,                 // libgerbil-bundle.o1 version (0, 1, 2)

    // L1 stat-index cache & rt-cutoff provenance binding
    statCacheVer: int,              // cached digest version for .o1 (0=none)
    statCacheCoarse: bool,          // true if file was overwritten in same coarse second
    o1ProvenanceScmVer: int,        // recorded scm version that produced current .o1 (0=unknown)
    o1ProvenanceObjVer: int,        // recorded .o1 digest version bound to o1ProvenanceScmVer

    // CAS store state (ver 1 has phi; ver 2 has no phi)
    casHasVer: int -> bool,
    casPoisoned: bool,              // true if any .o2+ entered CAS

    // Short-scoped kernel-reclaimed per-module commit flock(2)
    flockOwner: int,                // 0 = free, 1 or 2 = held by agent

    // Per-agent state
    agentPc: int -> int,
    agentTargetVer: int -> int,     // 1 or 2
    agentMode: int -> int,          // 0=CG_O1, 1=BUNDLE, 2=ZEROC
    agentUseCasHit: int -> bool,

    // Logical commit tracking (last completed operation)
    lastCommittedAgent: int,        // 0 = none, 1..2 = agent, -1 = clean, -2 = rogue_gxc
    lastCommittedVer: int,          // 0, 1, 2
    lastCommittedMode: int,         // 0, 1, 2
    clock: int,                     // bounded logical clock
    rogueUsed: bool,                // limit rogue external gxc injections to keep TLC finite
    cleanUsed: bool,                // limit clean actions to keep TLC finite

    // Violation / observation latches
    dlsymFailureSeen: bool,
    l1SkippedStaleSeen: bool,
    l1MtimeSkewSeen: bool,
    rtCutoffStaleSeen: bool,
    cleanResidueSeen: bool,
    tornCommitSeen: bool,
    shadowAfterCommitSeen: bool,
    crashShadowSeen: bool,

    // Red-Team fault injection switches (all false in Blue-Team initFixed)
    bugNoPurgeOnCasRestore: bool,
    bugGapStoppingDelete: bool,
    bugPurgeAfterWriteCrash: bool,
    bugNaiveRenameO2ToO1: bool,
    bugCasPublishNoGate: bool,
    bugL1SkipBypassesL2: bool,
    bugL1TrustsCoarseStat: bool,
    bugRtCutoffKeepsStaleO1: bool,
    bugSnapshotIgnoresObj: bool,
    bugNoFlockConcurrent: bool,
    bugLegacyCleanLeavesO2: bool,
    bugRogueIgnoresFlock: bool,
    bugRtCutoffNoProvenance: bool,
    bugFastpathTrustsShadowObj: bool
  }

  var s: State

  // Exact Gambit/Gerbil runtime loader resolution (loader.ss:786-829 + eval-environments-and-load.scm:142-160)
  pure def resolvedSlot(slots: int -> int): int =
    if (slots.get(1) != 0) {
      if (slots.get(2) != 0) {
        if (slots.get(3) != 0) 3 else 2
      } else 1
    } else 0

  pure def resolvedRuntimeVer(st: State): int = {
    val sl = resolvedSlot(st.objSlots)
    if (sl != 0) st.objSlots.get(sl)
    else if (st.bundleVer != 0) st.bundleVer
    else st.scmVer
  }

  pure def resolvedLinkerOk(st: State): bool = {
    val sl = resolvedSlot(st.objSlots)
    if (sl != 0) st.linkerMatch.get(sl) else true
  }

  // Exact directory-scan purge vs buggy gap-stopping delete
  pure def purgeSlots(slots: int -> int, bugGap: bool, keepO1: bool): int -> int =
    if (bugGap) {
      // Buggy n=1,2,3 loop: stops at first missing slot!
      if (keepO1) {
        // Starts at n=2; stops if slot 2 is empty (misses slot 3!)
        if (slots.get(2) != 0) slots.set(2, 0).set(3, 0) else slots
      } else {
        // Starts at n=1; if slot 1 is 0, stops immediately (misses slot 2 & 3!)
        if (slots.get(1) == 0) slots
        else if (slots.get(2) == 0) slots.set(1, 0)
        else slots.set(1, 0).set(2, 0).set(3, 0)
      }
    } else {
      // Directory-scan purge: removes ALL matching .o<digits> regardless of gaps
      if (keepO1) slots.set(2, 0).set(3, 0)
      else slots.set(1, 0).set(2, 0).set(3, 0)
    }

  pure def hasHigherObj(slots: int -> int): bool =
    slots.get(2) != 0 or slots.get(3) != 0

  pure def hasAnyObj(slots: int -> int): bool =
    slots.get(1) != 0 or slots.get(2) != 0 or slots.get(3) != 0

  pure def verHasPhi(v: int): bool = (v == 1)

  pure def mkState(
    initO1: int,
    initO2: int,
    initO3: int,
    initPhi: int,
    initBundle: int,
    bNoPurge: bool,
    bGapDel: bool,
    bPurgeAfter: bool,
    bRenameO2: bool,
    bPubNoGate: bool,
    bL1NoL2: bool,
    bL1Coarse: bool,
    bRtCutoff: bool,
    bSnapObj: bool,
    bNoFlock: bool,
    bLegClean: bool,
    bRogueNoFlock: bool,
    bRtNoProv: bool,
    bFastShadow: bool
  ): State = {
    objSlots: Map(1 -> initO1, 2 -> initO2, 3 -> initO3),
    linkerMatch: Map(1 -> true, 2 -> true, 3 -> true),
    objMtime: Map(1 -> (if (initO1 != 0) 1 else 0),
                  2 -> (if (initO2 != 0) 1 else 0),
                  3 -> (if (initO3 != 0) 1 else 0)),
    ssiVer: if (initO1 != 0 or initO2 != 0 or initBundle != 0) 1 else 0,
    scmVer: if (initO1 != 0 or initO2 != 0 or initBundle != 0) 1 else 0,
    scmMtime: if (initO1 != 0 or initO2 != 0 or initBundle != 0) 1 else 0,
    phiObjVer: initPhi,
    bundleVer: initBundle,
    statCacheVer: initO1,
    statCacheCoarse: false,
    o1ProvenanceScmVer: if (initO1 != 0 and initO2 == 0 and initO1 == (if (initO1 != 0 or initO2 != 0 or initBundle != 0) 1 else 0)) initO1 else 0,
    o1ProvenanceObjVer: if (initO1 != 0 and initO2 == 0 and initO1 == (if (initO1 != 0 or initO2 != 0 or initBundle != 0) 1 else 0)) initO1 else 0,
    casHasVer: Map(1 -> true, 2 -> true),
    casPoisoned: false,
    flockOwner: 0,
    agentPc: Map(1 -> 0, 2 -> 0),
    agentTargetVer: Map(1 -> 2, 2 -> 1),
    agentMode: Map(1 -> 0, 2 -> 0),
    agentUseCasHit: Map(1 -> true, 2 -> true),
    lastCommittedAgent: 0,
    lastCommittedVer: 0,
    lastCommittedMode: 0,
    clock: 2,
    rogueUsed: false,
    cleanUsed: false,
    dlsymFailureSeen: false,
    l1SkippedStaleSeen: false,
    l1MtimeSkewSeen: false,
    rtCutoffStaleSeen: false,
    cleanResidueSeen: false,
    tornCommitSeen: false,
    shadowAfterCommitSeen: false,
    crashShadowSeen: false,
    bugNoPurgeOnCasRestore: bNoPurge,
    bugGapStoppingDelete: bGapDel,
    bugPurgeAfterWriteCrash: bPurgeAfter,
    bugNaiveRenameO2ToO1: bRenameO2,
    bugCasPublishNoGate: bPubNoGate,
    bugL1SkipBypassesL2: bL1NoL2,
    bugL1TrustsCoarseStat: bL1Coarse,
    bugRtCutoffKeepsStaleO1: bRtCutoff,
    bugSnapshotIgnoresObj: bSnapObj,
    bugNoFlockConcurrent: bNoFlock,
    bugLegacyCleanLeavesO2: bLegClean,
    bugRogueIgnoresFlock: bRogueNoFlock,
    bugRtCutoffNoProvenance: bRtNoProv,
    bugFastpathTrustsShadowObj: bFastShadow
  }

  // Positive Blue-Team Init: starts from EVERY nasty realistic initial disk state!
  // Includes: (o1=1,o2=1) normal dirty, (o1=0,o2=1) gap-orphaned .o2, (o1=2,o2=1) already shadowed,
  // plus stale macro ~1.o1 and stale bundle!
  action initFixed = {
    nondet initCase = oneOf(Set(0, 1, 2, 3, 4))
    if (initCase == 0)
      s' = mkState(1, 1, 0, 1, 0, false, false, false, false, false, false, false, false, false, false, false, false, false, false)
    else if (initCase == 1)
      // Gap-orphaned .o2 (no .o1!)
      s' = mkState(0, 1, 0, 1, 0, false, false, false, false, false, false, false, false, false, false, false, false, false, false)
    else if (initCase == 2)
      // Already shadowed: .o1=2 matches new CAS digest, .o2=1 is stale!
      s' = mkState(2, 1, 0, 1, 1, false, false, false, false, false, false, false, false, false, false, false, false, false, false)
    else if (initCase == 3)
      // Bundle=2 fresh, scm=2, ssi=2, BUT stale standalone .o1=1/.o2=1 shadows bundle!
      s' = {
        ...mkState(1, 1, 0, 0, 2, false, false, false, false, false, false, false, false, false, false, false, false, false, false),
        ssiVer: 2,
        scmVer: 2
      }
    else
      // Clean directory
      s' = mkState(0, 0, 0, 0, 0, false, false, false, false, false, false, false, false, false, false, false, false, false, false)
  }

  // 14 Red-Team Negative Controls (ALL 14 MUST fail in TLC with a counterexample!)
  action initBug_NoPurgeOnCasRestore = {
    s' = mkState(1, 1, 0, 1, 0, true, false, false, false, false, false, false, false, false, false, false, false, false, false)
  }
  action initBug_GapStoppingDelete = {
    s' = mkState(0, 1, 0, 1, 0, false, true, false, false, false, false, false, false, false, false, false, false, false, false)
  }
  action initBug_PurgeAfterWriteCrash = {
    s' = mkState(1, 1, 0, 1, 0, false, false, true, false, false, false, false, false, false, false, false, false, false, false)
  }
  action initBug_NaiveRenameO2ToO1 = {
    s' = mkState(1, 1, 0, 1, 0, false, false, false, true, false, false, false, false, false, false, false, false, false, false)
  }
  action initBug_CasPublishWithoutGate = {
    // External unsynchronized tool drops .o2 before publish while publish gate is disabled
    s' = mkState(1, 1, 0, 1, 0, false, false, false, false, true, false, false, false, false, false, false, true, false, false)
  }
  action initBug_L1SkipBypassesL2Purge = {
    s' = mkState(2, 1, 0, 0, 0, false, false, false, false, false, true, false, false, false, false, false, false, false, false)
  }
  action initBug_L1TrustsCoarseRacyStat = {
    s' = mkState(1, 0, 0, 0, 0, false, false, false, false, false, false, true, false, false, false, false, false, false, false)
  }
  action initBug_RtCutoffReusesStaleO1WithO2 = {
    s' = mkState(1, 2, 0, 0, 0, false, false, false, false, false, false, false, true, false, false, false, false, false, false)
  }
  action initBug_SnapshotIgnoresStandaloneObj = {
    s' = mkState(1, 1, 0, 0, 1, false, false, false, false, false, false, false, false, true, false, false, false, false, false)
  }
  action initBug_ConcurrentNoFlockTornModule = {
    s' = mkState(0, 0, 0, 0, 0, false, false, false, false, false, false, false, false, false, true, false, false, false, false)
  }
  action initBug_LegacyCleanLeavesO2 = {
    s' = mkState(1, 1, 0, 1, 1, false, false, false, false, false, false, false, false, false, false, true, false, false, false)
  }
  action initBug_ManualGxcIgnoresFlock = {
    s' = mkState(1, 1, 0, 1, 0, false, false, false, false, false, false, false, false, false, false, false, true, false, false)
  }
  action initBug_RtCutoffIgnoresProvenance = {
    s' = mkState(1, 0, 0, 0, 0, false, false, false, false, false, false, false, false, false, false, false, false, true, false)
  }
  action initBug_FastpathTrustsShadowObj = {
    s' = {
      ...mkState(1, 1, 0, 0, 2, false, false, false, false, false, false, false, false, false, false, false, false, false, true),
      ssiVer: 2,
      scmVer: 2
    }
  }

  // --- Action 1: Agent starts a build (chooses target version, mode, CAS hit / miss / L3 fastpath) ---
  action startAgent(a: int): bool = all {
    s.agentPc.get(a) == 0,
    nondet ver = oneOf(Set(1, 2))
    nondet mode = oneOf(Set(0, 1, 2)) // 0=CG_O1, 1=BUNDLE, 2=ZEROC
    nondet kind = oneOf(Set(0, 1, 2)) // 0=CAS_HIT, 1=CAS_MISS, 2=FASTPATH_NOOP_CHECK
    // Only CG_O1 uses CAS miss compile; BUNDLE can take FASTPATH_NOOP_CHECK
    val effKind =
      if (kind == 1 and mode != 0) 0
      else if (kind == 2 and mode != 1) 0
      else kind
    if (effKind == 0) {
      // Acquire per-module commit flock (unless bugNoFlockConcurrent disables it)
      all {
        s.bugNoFlockConcurrent or s.flockOwner == 0,
        s' = {
          ...s,
          flockOwner: if (s.bugNoFlockConcurrent) s.flockOwner else a,
          agentPc: s.agentPc.set(a, 1),
          agentTargetVer: s.agentTargetVer.set(a, ver),
          agentMode: s.agentMode.set(a, mode),
          agentUseCasHit: s.agentUseCasHit.set(a, true)
        }
      }
    } else if (effKind == 1) {
      // CAS miss compile path
      s' = {
        ...s,
        agentPc: s.agentPc.set(a, 4),
        agentTargetVer: s.agentTargetVer.set(a, ver),
        agentMode: s.agentMode.set(a, 0),
        agentUseCasHit: s.agentUseCasHit.set(a, false)
      }
    } else {
      // std/make L3 Fastpath incremental check (BUNDLE mode, target ver == bundleVer == scmVer == ssiVer)
      all {
        s.bundleVer == ver,
        s.scmVer == ver,
        s.ssiVer == ver,
        s.bugNoFlockConcurrent or s.flockOwner == 0,
        s' = {
          ...s,
          flockOwner: if (s.bugNoFlockConcurrent) s.flockOwner else a,
          agentPc: s.agentPc.set(a, 11),
          agentTargetVer: s.agentTargetVer.set(a, ver),
          agentMode: s.agentMode.set(a, 1),
          agentUseCasHit: s.agentUseCasHit.set(a, false)
        }
      }
    }
  }

  // --- Action 2: CAS Hit Step M2 (L2 Pre-Purge BEFORE writing, fail-closed!) ---
  action casHitPrePurge(a: int): bool = all {
    s.agentPc.get(a) == 1,
    val ver = s.agentTargetVer.get(a)
    val mode = s.agentMode.get(a)
    // L1 check: does on-disk .o1 already match targetVer?
    val l1HitTrusted =
      (mode == 0) and
      (s.statCacheVer == ver) and
      (if (s.bugL1TrustsCoarseStat) true else not(s.statCacheCoarse)) and
      s.linkerMatch.get(1)
    if (s.bugL1SkipBypassesL2 and l1HitTrusted and s.objSlots.get(1) == ver) {
      // Red-Team Bug: L1 hit short-circuits BEFORE L2 shadow purge!
      s' = {
        ...s,
        agentPc: s.agentPc.set(a, 3)
      }
    } else if (s.bugNoPurgeOnCasRestore or s.bugPurgeAfterWriteCrash) {
      // Red-Team Bug: skip pre-purge (either never purge, or defer purge until AFTER write)
      s' = {
        ...s,
        agentPc: s.agentPc.set(a, 2)
      }
    } else if (mode == 1 and s.bugSnapshotIgnoresObj) {
      // Red-Team Bug: Snapshot restore ignores standalone .oN
      s' = {
        ...s,
        agentPc: s.agentPc.set(a, 2)
      }
    } else {
      // Blue-Team Rule R1: L2 pre-purge strictly BEFORE writing!
      // Realistic (no God-view!): decide keepO1 via L1 stat-index gated by cas-stat-sig-trustable?
      // (or explicit SHA-256 verification when coarse/untrustable).
      // If disk is tainted (ANY .o2+ exists), NEVER trust .o1 for L1 skip — purge ALL .o1/.o2/.o3!
      val l1MatchesTarget =
        if (s.bugL1TrustsCoarseStat)
          // Bug: trusts stale statCacheVer even in coarse racy window without re-hashing!
          (s.statCacheVer == ver) and (s.objSlots.get(1) != 0)
        else if (not(s.statCacheCoarse))
          // Trustable nanosecond 7-tuple stat-index -> O(1) exact digest match
          (s.statCacheVer == ver) and (s.objSlots.get(1) == ver)
        else
          // Coarse racy window -> fail-closed: cannot trust stat-index, re-materialize!
          false
      val keepO1 =
        (mode == 0) and
        not(hasHigherObj(s.objSlots)) and
        l1MatchesTarget and
        (s.scmVer == ver) and
        s.linkerMatch.get(1)
      val nextSlots = purgeSlots(s.objSlots, s.bugGapStoppingDelete, keepO1)
      val nextPhi = if (verHasPhi(ver)) s.phiObjVer else 0
      val nextBundle = if (mode == 2) 0 else s.bundleVer
      s' = {
        ...s,
        objSlots: nextSlots,
        phiObjVer: nextPhi,
        bundleVer: nextBundle,
        agentPc: s.agentPc.set(a, 2)
      }
    }
  }

  // --- Action 3a: CAS Hit Step M3a (Write ~0.scm FIRST — causal order, crashable before .o1!) ---
  action casHitWriteScm(a: int): bool = all {
    s.agentPc.get(a) == 2,
    val ver = s.agentTargetVer.get(a)
    val t = s.clock
    s' = {
      ...s,
      scmVer: ver,
      scmMtime: t,
      agentPc: s.agentPc.set(a, 10)
    }
  }

  // --- Action 3b: CAS Hit Step M3b (L1 Calibration + Atomic Materialize .o1 / bundle) ---
  action casHitMaterialize(a: int): bool = all {
    s.agentPc.get(a) == 10,
    val ver = s.agentTargetVer.get(a)
    val mode = s.agentMode.get(a)
    val t = s.clock
    val l1Skip =
      (mode == 0) and
      (s.statCacheVer == ver) and
      (if (s.bugL1TrustsCoarseStat) true else not(s.statCacheCoarse)) and
      (s.objSlots.get(1) != 0) and
      s.linkerMatch.get(1)
    val l1BadSkip = l1Skip and (s.objSlots.get(1) != ver)
    val nextSlots =
      if (mode == 0) {
        if (l1Skip) s.objSlots else s.objSlots.set(1, ver)
      } else s.objSlots
    val nextLinker =
      if (mode == 0 and not(l1Skip)) s.linkerMatch.set(1, true) else s.linkerMatch
    val nextObjMt =
      if (mode == 0) s.objMtime.set(1, t) else s.objMtime
    val nextBundle =
      if (mode == 1) ver
      else if (mode == 2) 0
      else s.bundleVer
    val nextPhi = if (verHasPhi(ver)) ver else 0
    val nextStatVer =
      if (mode == 0) ver else 0
    s' = {
      ...s,
      objSlots: nextSlots,
      linkerMatch: nextLinker,
      objMtime: nextObjMt,
      phiObjVer: nextPhi,
      bundleVer: nextBundle,
      statCacheVer: nextStatVer,
      statCacheCoarse: false,
      o1ProvenanceScmVer: if (mode == 0) ver else 0,
      o1ProvenanceObjVer: if (mode == 0) ver else 0,
      clock: if (t < 6) t + 1 else t,
      l1SkippedStaleSeen: s.l1SkippedStaleSeen or l1BadSkip,
      l1MtimeSkewSeen: s.l1MtimeSkewSeen or (mode == 0 and nextObjMt.get(1) < s.scmMtime),
      agentPc: s.agentPc.set(a, 3)
    }
  }

  // --- Action 3c: std/make L3 Fastpath Incremental Calibration (BUNDLE mode NO-OP check) ---
  action fastpathL3Check(a: int): bool = all {
    s.agentPc.get(a) == 11,
    val ver = s.agentTargetVer.get(a)
    if (s.bugFastpathTrustsShadowObj) {
      // Red-Team Bug: fastpath sees stale disk .oN with fresh mtime and declares NO-OP!
      val stAfter = {
        ...s,
        flockOwner: if (s.flockOwner == a) 0 else s.flockOwner,
        agentPc: s.agentPc.set(a, 8),
        lastCommittedAgent: a,
        lastCommittedVer: ver,
        lastCommittedMode: 1
      }
      val rtVer = resolvedRuntimeVer(stAfter)
      s' = {
        ...stAfter,
        shadowAfterCommitSeen: s.shadowAfterCommitSeen or (rtVer != ver)
      }
    } else {
      // Blue-Team L3 Calibration: bundle + .bundle-obj are fresh, purge ANY redundant
      // standalone .o<digits> in-place so NO-OP stays 0-compile AND unshadowed!
      val nextSlots = purgeSlots(s.objSlots, s.bugGapStoppingDelete, false)
      val nextPhi = if (verHasPhi(ver)) s.phiObjVer else 0
      val stAfter = {
        ...s,
        objSlots: nextSlots,
        phiObjVer: nextPhi,
        flockOwner: if (s.flockOwner == a) 0 else s.flockOwner,
        agentPc: s.agentPc.set(a, 8),
        lastCommittedAgent: a,
        lastCommittedVer: ver,
        lastCommittedMode: 1
      }
      val rtVer = resolvedRuntimeVer(stAfter)
      s' = {
        ...stAfter,
        shadowAfterCommitSeen: s.shadowAfterCommitSeen or (rtVer != ver)
      }
    }
  }

  // --- Action 4: CAS Hit Step M4 (Commit .ssi LAST + Post-Verify Purge + Release flock) ---
  action casHitCommit(a: int): bool = all {
    s.agentPc.get(a) == 3,
    val ver = s.agentTargetVer.get(a)
    val mode = s.agentMode.get(a)
    // Post-verify calibration (also defends against unsynchronized rogue gxc racing mid-write!)
    val postSlots =
      if (s.bugNoPurgeOnCasRestore or s.bugL1SkipBypassesL2) s.objSlots
      else if (mode == 1 and s.bugSnapshotIgnoresObj) s.objSlots
      else if (mode == 0) purgeSlots(s.objSlots, s.bugGapStoppingDelete, true)
      else purgeSlots(s.objSlots, s.bugGapStoppingDelete, false)
    val postSsi = ver
    val stAfter = {
      ...s,
      objSlots: postSlots,
      ssiVer: postSsi,
      flockOwner: if (s.flockOwner == a) 0 else s.flockOwner,
      agentPc: s.agentPc.set(a, 8),
      lastCommittedAgent: a,
      lastCommittedVer: ver,
      lastCommittedMode: mode
    }
    val rtVer = resolvedRuntimeVer(stAfter)
    val badShadow = (rtVer != ver) or (not(verHasPhi(ver)) and stAfter.phiObjVer != 0)
    val badDlsym = not(resolvedLinkerOk(stAfter))
    val badTorn = (stAfter.ssiVer != rtVer)
    s' = {
      ...stAfter,
      shadowAfterCommitSeen: s.shadowAfterCommitSeen or badShadow,
      dlsymFailureSeen: s.dlsymFailureSeen or badDlsym,
      tornCommitSeen: s.tornCommitSeen or badTorn
    }
  }

  // --- Action 5: CAS Miss Step C1 (Pre-Compile Calibration) ---
  action casMissPreClean(a: int): bool = all {
    s.agentPc.get(a) == 4,
    s.bugNoFlockConcurrent or s.flockOwner == 0,
    val dirtyMultiObj = hasHigherObj(s.objSlots)
    // Blue-Team: if ANY .o2+ exists, purge ALL .o1/.o2/.o3 so stale .o1 can NEVER trick rt-cutoff?!
    // If clean (no .o2+), preserve .o1 so rt-cutoff? stays 100% incremental!
    val nextSlots =
      if (s.bugRtCutoffKeepsStaleO1 or s.bugNaiveRenameO2ToO1) {
        // Red-Team Bug: keeps .o1 (either for broken rt-cutoff? or naive .o2 -> .o1 rename!)
        purgeSlots(s.objSlots, false, true)
      } else if (dirtyMultiObj) {
        purgeSlots(s.objSlots, s.bugGapStoppingDelete, false)
      } else {
        s.objSlots
      }
    s' = {
      ...s,
      objSlots: nextSlots,
      flockOwner: if (s.bugNoFlockConcurrent) s.flockOwner else a,
      agentPc: s.agentPc.set(a, 5)
    }
  }

  // --- Action 6: CAS Miss Step C2 (Canonical .o1 Compile or rt-cutoff? Reuse) ---
  action casMissCompile(a: int): bool = all {
    s.agentPc.get(a) == 5,
    val ver = s.agentTargetVer.get(a)
    val t = s.clock
    // rt-cutoff? triggers ONLY when:
    //   1) scmVer == targetVer and .o1 exists with no .o2+
    //   2) Blue-Team Refinement #3: provenance binding `(o1ProvenanceScmVer == ver)` AND
    //      verified on-disk `.o1` digest matches `o1ProvenanceObjVer` (via trustable stat-index
    //      or re-hash), unless bugRtCutoffNoProvenance or bugRtCutoffKeepsStaleO1 disables it!
    val provOk =
      s.bugRtCutoffNoProvenance or
      s.bugRtCutoffKeepsStaleO1 or
      (s.o1ProvenanceScmVer == ver and
       s.o1ProvenanceObjVer == s.objSlots.get(1) and
       not(s.statCacheCoarse))
    val rtCutoff =
      (s.scmVer == ver) and (s.objSlots.get(1) != 0) and not(hasHigherObj(s.objSlots)) and provOk
    val badCutoff = rtCutoff and (s.objSlots.get(1) != ver)
    if (s.bugNaiveRenameO2ToO1 and s.objSlots.get(1) != 0) {
      // Red-Team Bug: compiles via next-gambit-object-file (.o2 with ___LNK_..._o2)
      // and naively renames .o2 -> .o1, causing Gambit dlsym failure!
      s' = {
        ...s,
        objSlots: s.objSlots.set(1, ver).set(2, 0),
        linkerMatch: s.linkerMatch.set(1, false),
        scmVer: ver,
        scmMtime: t,
        objMtime: s.objMtime.set(1, t),
        ssiVer: ver,
        phiObjVer: if (verHasPhi(ver)) ver else 0,
        agentPc: s.agentPc.set(a, 6)
      }
    } else if (rtCutoff) {
      // Reused .o1 via rt-cutoff?
      s' = {
        ...s,
        ssiVer: ver,
        phiObjVer: if (verHasPhi(ver)) ver else 0,
        rtCutoffStaleSeen: s.rtCutoffStaleSeen or badCutoff,
        agentPc: s.agentPc.set(a, 6)
      }
    } else {
      // Canonical .o1 atomic tmp -> rename with matching -linker-name!
      s' = {
        ...s,
        objSlots: s.objSlots.set(1, ver),
        linkerMatch: s.linkerMatch.set(1, true),
        objMtime: s.objMtime.set(1, t),
        scmVer: ver,
        scmMtime: t,
        ssiVer: ver,
        phiObjVer: if (verHasPhi(ver)) ver else 0,
        statCacheVer: ver,
        statCacheCoarse: false,
        o1ProvenanceScmVer: ver,
        o1ProvenanceObjVer: ver,
        clock: if (t < 6) t + 1 else t,
        agentPc: s.agentPc.set(a, 6)
      }
    }
  }

  // --- Action 7: CAS Miss Step C3 (CAS Publish Gate + Release flock) ---
  action casMissPublish(a: int): bool = all {
    s.agentPc.get(a) == 6,
    val ver = s.agentTargetVer.get(a)
    val dirty = hasHigherObj(s.objSlots) or not(s.linkerMatch.get(1))
    val poisoned = s.bugCasPublishNoGate and hasHigherObj(s.objSlots)
    // Blue-Team Gate: if dirty .o2+ appeared (e.g., rogue gxc raced!), REFUSE CAS publish
    // and purge the rogue .o2+ before releasing flock!
    val finalSlots =
      if (not(s.bugCasPublishNoGate) and hasHigherObj(s.objSlots))
        purgeSlots(s.objSlots, s.bugGapStoppingDelete, true)
      else s.objSlots
    val stAfter = {
      ...s,
      objSlots: finalSlots,
      casPoisoned: s.casPoisoned or poisoned,
      casHasVer: if (not(dirty) or s.bugCasPublishNoGate) s.casHasVer.set(ver, true) else s.casHasVer,
      flockOwner: if (s.flockOwner == a) 0 else s.flockOwner,
      agentPc: s.agentPc.set(a, 8),
      lastCommittedAgent: a,
      lastCommittedVer: ver,
      lastCommittedMode: 0
    }
    val rtVer = resolvedRuntimeVer(stAfter)
    s' = {
      ...stAfter,
      dlsymFailureSeen: s.dlsymFailureSeen or not(resolvedLinkerOk(stAfter)),
      shadowAfterCommitSeen: s.shadowAfterCommitSeen or (rtVer != ver)
    }
  }

  // --- Action 8: SIGKILL Crash of any active agent (OS kernel reclaims flock!) ---
  action crashAgent(a: int): bool = all {
    (s.agentPc.get(a) >= 1 and s.agentPc.get(a) <= 7) or s.agentPc.get(a) == 10 or s.agentPc.get(a) == 11,
    val ver = s.agentTargetVer.get(a)
    val mode = s.agentMode.get(a)
    // Check if crash left new .o1 (or new bundle) shadowed by an older higher .oN!
    val crashedAfterWrite = (s.agentPc.get(a) == 3)
    val shadowedOnCrash =
      crashedAfterWrite and (
        (mode == 0 and s.objSlots.get(1) == ver and hasHigherObj(s.objSlots) and resolvedRuntimeVer(s) != ver) or
        (mode == 1 and s.bundleVer == ver and hasAnyObj(s.objSlots) and resolvedRuntimeVer(s) != ver)
      )
    s' = {
      ...s,
      // OS kernel immediately closes FDs and releases flock(2) on SIGKILL!
      flockOwner: if (s.flockOwner == a) 0 else s.flockOwner,
      agentPc: s.agentPc.set(a, 9),
      crashShadowSeen: s.crashShadowSeen or shadowedOnCrash
    }
  }

  // --- Action 9: Adversarial Environment (Rogue external manual gxc OR coarse-FS overwrite) ---
  action externalAdversary: bool = all {
    not(s.rogueUsed),
    nondet kind = oneOf(Set(0, 1))
    if (kind == 0) {
      // Manual `gxc` writes next .oN (version 1) under per-module flock
      // (unless bugRogueIgnoresFlock disables flock on gsc-compile-standalone-dyn!)
      all {
        s.bugRogueIgnoresFlock or s.flockOwner == 0,
        val nextSlots =
          if (s.objSlots.get(1) == 0) s.objSlots.set(1, 1)
          else if (s.objSlots.get(2) == 0) s.objSlots.set(2, 1)
          else s.objSlots.set(3, 1)
        s' = {
          ...s,
          objSlots: nextSlots,
          rogueUsed: true,
          lastCommittedAgent: -2
        }
      }
    } else {
      // Coarse-FS same-second overwrite of .o1 with different content (racy-git window!):
      // stat-index still holds old statCacheVer, while disk .o1 silently changed to opposite ver!
      all {
        s.objSlots.get(1) != 0,
        s.flockOwner == 0,
        val flipped = if (s.objSlots.get(1) == 1) 2 else 1
        s' = {
          ...s,
          objSlots: s.objSlots.set(1, flipped),
          statCacheCoarse: true,
          rogueUsed: true,
          lastCommittedAgent: -2
        }
      }
    }
  }

  // --- Action 10: Unique Extreme Escape Hatch: `gerbil clean` ---
  action startClean(a: int): bool = all {
    s.agentPc.get(a) == 0,
    not(s.cleanUsed),
    s.bugNoFlockConcurrent or s.flockOwner == 0,
    s' = {
      ...s,
      flockOwner: if (s.bugNoFlockConcurrent) s.flockOwner else a,
      agentPc: s.agentPc.set(a, 7),
      cleanUsed: true
    }
  }

  action finishClean(a: int): bool = all {
    s.agentPc.get(a) == 7,
    val nextSlots =
      if (s.bugLegacyCleanLeavesO2) s.objSlots // Current bug: gxc-outputs misses ~0.o1/.o2!
      else purgeSlots(s.objSlots, s.bugGapStoppingDelete, false)
    val nextPhi = if (s.bugLegacyCleanLeavesO2) s.phiObjVer else 0
    val residue = hasAnyObj(nextSlots) or nextPhi != 0
    s' = {
      ...s,
      objSlots: nextSlots,
      ssiVer: 0,
      scmVer: 0,
      phiObjVer: nextPhi,
      bundleVer: 0,
      statCacheVer: 0,
      statCacheCoarse: false,
      o1ProvenanceScmVer: 0,
      o1ProvenanceObjVer: 0,
      flockOwner: if (s.flockOwner == a) 0 else s.flockOwner,
      agentPc: s.agentPc.set(a, 8),
      lastCommittedAgent: -1,
      lastCommittedVer: 0,
      cleanResidueSeen: s.cleanResidueSeen or residue
    }
  }

  // Stutter once all agents finished/crashed
  action stutter: bool = all {
    AGENTS.forall(a => s.agentPc.get(a) == 8 or s.agentPc.get(a) == 9),
    s' = s
  }

  action step = any {
    nondet a = oneOf(AGENTS)
    any {
      startAgent(a),
      casHitPrePurge(a),
      casHitWriteScm(a),
      casHitMaterialize(a),
      casHitCommit(a),
      casMissPreClean(a),
      casMissCompile(a),
      casMissPublish(a),
      fastpathL3Check(a),
      startClean(a),
      finishClean(a),
      crashAgent(a)
    },
    externalAdversary,
    stutter
  }

  // =========================================================================
  // Formal Safety Invariants (Checked Exhaustively Across ALL States by TLC)
  // =========================================================================

  val inv_NoShadowAfterCommit: bool = not(s.shadowAfterCommitSeen)
  val inv_NoDlsymLinkerMismatch: bool = not(s.dlsymFailureSeen)
  val inv_NoCasPollution: bool = not(s.casPoisoned)
  val inv_NoTornModule: bool = not(s.tornCommitSeen)
  val inv_NoCrashHigherObjShadow: bool = not(s.crashShadowSeen)
  val inv_L1CalibrationSound: bool = not(s.l1SkippedStaleSeen) and not(s.l1MtimeSkewSeen)
  val inv_RtCutoffSound: bool = not(s.rtCutoffStaleSeen)
  val inv_CleanLeavesZeroResidue: bool = not(s.cleanResidueSeen)
  val inv_FlockReclaimedOnCrash: bool =
    AGENTS.forall(a => s.agentPc.get(a) == 9 implies s.flockOwner != a)

  val safe: bool = all {
    inv_NoShadowAfterCommit,
    inv_NoDlsymLinkerMismatch,
    inv_NoCasPollution,
    inv_NoTornModule,
    inv_NoCrashHigherObjShadow,
    inv_L1CalibrationSound,
    inv_RtCutoffSound,
    inv_CleanLeavesZeroResidue,
    inv_FlockReclaimedOnCrash
  }

  val allDone: bool =
    AGENTS.forall(a => s.agentPc.get(a) == 8 or s.agentPc.get(a) == 9)

  // Liveness / Deadlock-Freedom: no reachable state deadlocks before allDone,
  // and under weak fairness every agent eventually reaches DONE (8) or CRASHED (9)
  // with flockOwner == 0 (OS kernel reclaims flock on crash; zero permanent lock leak!).
  temporal progress =
    always(allDone or enabled(step)) and
    weakFair(step, Set(s)).implies(
      eventually(allDone and s.flockOwner == 0)
    )
}
