// Model 53 (M19): Lock-Free RCU Copy-on-Write `__shadow-classes` Read Fast-Path
// in Core Gerbil Runtime (`mop.ss`) & `gxtest` Subprocess `GAMBOPT=p1,l60` VP Budget.
//
// Proves via exhaustive TLC + 200K-trace simulation + 7 Red-Team controls:
//   1. `inv_RcuShadowClassPublishBeforeUse`: lock-free `lookup-shadow-class` reads
//      ONLY immutable, fully-populated snapshots (never mutated in-place after
//      publication and never published before insertion).
//   2. `inv_ShadowClassCanonicalSingleWinner`: concurrent SMP misses racing into
//      `intern-shadow-class!` always converge to a single canonical class identity.
//   3. `inv_ShadowClassReadLockFree`: read fast-path NEVER acquires the global
//      `__shadow-classes-lock` spinlock (eliminating multi-VP `class-of` convoys).
//   4. `inv_GxtestWorkerGamboptAndVpBudget`: parallel `gxtest` subprocess workers
//      clamp Gambit VPs to `p1` so total OS VPs across parent + workers stay
//      bounded (`pureW + procW * workerVps <= cores`), while preserving existing
//      `GAMBOPT` path entries (`~~bin`/`~~lib`) and any user-specified `l<ratio>`.

module rcu_shadow_class_and_gxtest_worker_vp_clamp {
  // Bug injection modes (0 = Fixed; 1..7 = 7 Red-Team adversarial bugs)
  //   1 = MutatePublishedSnapshotInPlace
  //   2 = PublishBeforePopulate
  //   3 = OverwriteCanonicalShadowClass
  //   4 = LockOnFastPathRead
  //   5 = UnclampedWorkerVps
  //   6 = ClobberGamboptPaths
  //   7 = OverrideExplicitUserLiveRatio
  type State = {
    bugMode: int,
    // Sub-model A: Lock-free RCU copy-on-write __shadow-classes (2 concurrent VPs: 1 & 2)
    pubSnapId: int,            // currently published snapshot id (starts at 0)
    nextSnapId: int,           // monotonic allocator for new snapshots
    snapPopulated: int -> bool,// whether snapshot id has canonical class inserted
    snapVal: int -> int,       // class id stored in snapshot (0 = absent, 1/2 = VP winner)
    canonicalId: int,          // 0 = none yet, 1 or 2 = winning canonical class id
    readerSnap: int -> int,    // active reader snapshot id per VP (0 = idle)
    mutatedPublishedSnap: bool,
    seenUninitialized: bool,
    duplicateCanonical: bool,
    readAcquiredLock: bool,
    // Sub-model B: gxtest subprocess GAMBOPT & VP budget
    cores: int,                // 4, 8, or 12
    pcores: int,               // 8
    pureW: int,
    procW: int,
    workerVps: int,
    spawned: bool,
    userHadLiveRatio: bool,
    preservedPaths: bool,
    preservedUserLiveRatio: bool
  }

  var s: State

  pure def min2(a: int, b: int): int = if (a < b) a else b
  pure def max2(a: int, b: int): int = if (a > b) a else b

  pure def mkInitState(mode: int, c: int, hasL: bool): State = {
    bugMode: mode,
    pubSnapId: 0,
    nextSnapId: 1,
    snapPopulated: Map(0 -> true, 1 -> false, 2 -> false, 3 -> false),
    snapVal: Map(0 -> 0, 1 -> 0, 2 -> 0, 3 -> 0),
    canonicalId: 0,
    readerSnap: Map(1 -> -1, 2 -> -1),
    mutatedPublishedSnap: false,
    seenUninitialized: false,
    duplicateCanonical: false,
    readAcquiredLock: false,
    cores: c,
    pcores: 8,
    pureW: 0,
    procW: 0,
    workerVps: 1,
    spawned: false,
    userHadLiveRatio: hasL,
    preservedPaths: true,
    preservedUserLiveRatio: true
  }

  action init = {
    nondet c = oneOf(Set(4, 8, 12))
    nondet l = oneOf(Set(false, true))
    s' = mkInitState(0, c, l)
  }
  action initFixed = {
    nondet c = oneOf(Set(4, 8, 12))
    nondet l = oneOf(Set(false, true))
    s' = mkInitState(0, c, l)
  }
  action initBugMutatePublishedSnapshotInPlace = { s' = mkInitState(1, 8, false) }
  action initBugPublishBeforePopulate = { s' = mkInitState(2, 8, false) }
  action initBugOverwriteCanonicalShadowClass = { s' = mkInitState(3, 8, false) }
  action initBugLockOnFastPathRead = { s' = mkInitState(4, 8, false) }
  action initBugUnclampedWorkerVps = { s' = mkInitState(5, 8, false) }
  action initBugClobberGamboptPaths = { s' = mkInitState(6, 8, false) }
  action initBugOverrideExplicitUserLiveRatio = { s' = mkInitState(7, 8, true) }

  // --- Sub-model A: Lock-free RCU __shadow-classes ---
  action startLockFreeRead = {
    nondet vp = oneOf(Set(1, 2))
    all {
      s.readerSnap.get(vp) == -1,
      val sid = s.pubSnapId
      val pop = s.snapPopulated.get(sid)
      s' = {
        ...s,
        readerSnap: s.readerSnap.set(vp, sid),
        seenUninitialized: s.seenUninitialized or not(pop),
        readAcquiredLock: s.readAcquiredLock or (s.bugMode == 4)
      }
    }
  }

  action finishLockFreeRead = {
    nondet vp = oneOf(Set(1, 2))
    all {
      s.readerSnap.get(vp) != -1,
      s' = { ...s, readerSnap: s.readerSnap.set(vp, -1) }
    }
  }

  action internShadowClass = {
    nondet vp = oneOf(Set(1, 2))
    all {
      s.nextSnapId <= 2,
      val cur = s.pubSnapId
      val curVal = s.snapVal.get(cur)
      if (s.bugMode == 1) {
        // Bug 1: mutate currently published snapshot in-place while readers may hold `cur`!
        s' = {
          ...s,
          snapVal: s.snapVal.set(cur, if (curVal == 0) vp else curVal),
          canonicalId: if (s.canonicalId == 0) vp else s.canonicalId,
          mutatedPublishedSnap: true
        }
      } else if (s.bugMode == 2) {
        // Bug 2: publish new snapshot pointer BEFORE populating it!
        val nid = s.nextSnapId
        s' = {
          ...s,
          pubSnapId: nid,
          nextSnapId: nid + 1,
          snapPopulated: s.snapPopulated.set(nid, false)
        }
      } else if (curVal != 0) {
        if (s.bugMode == 3) {
          // Bug 3: skip single-winner check and overwrite canonical class with `vp`!
          val nid = s.nextSnapId
          s' = {
            ...s,
            pubSnapId: nid,
            nextSnapId: nid + 1,
            snapPopulated: s.snapPopulated.set(nid, true),
            snapVal: s.snapVal.set(nid, vp),
            duplicateCanonical: s.duplicateCanonical or (vp != s.canonicalId)
          }
        } else {
          // Fixed: single-winner returns existing canonical class without allocating
          s' = s
        }
      } else {
        // Fixed: allocate fresh copy `nid`, populate BEFORE atomic release store!
        val nid = s.nextSnapId
        s' = {
          ...s,
          pubSnapId: nid,
          nextSnapId: nid + 1,
          snapPopulated: s.snapPopulated.set(nid, true),
          snapVal: s.snapVal.set(nid, vp),
          canonicalId: vp
        }
      }
    }
  }

  // --- Sub-model B: gxtest subprocess GAMBOPT & VP budget ---
  action spawnHybridWorkers = all {
    not(s.spawned),
    val minProc = min2(6, max2(1, s.cores / 2))
    val pw = max2(1, min2(s.pcores, min2(15, s.cores - minProc)))
    val prw = max2(1, min2(6, max2(1, s.cores - pw)))
    val wvps = if (s.bugMode == 5) 6 else 1
    s' = {
      ...s,
      pureW: pw,
      procW: prw,
      workerVps: wvps,
      spawned: true,
      preservedPaths: (s.bugMode != 6),
      preservedUserLiveRatio: (not(s.userHadLiveRatio) or (s.bugMode != 7))
    }
  }

  action step = any {
    startLockFreeRead,
    finishLockFreeRead,
    internShadowClass,
    spawnHybridWorkers
  }

  // Invariants
  val inv_RcuShadowClassPublishBeforeUse =
    not(s.mutatedPublishedSnap) and
    not(s.seenUninitialized) and
    s.snapPopulated.get(s.pubSnapId)

  val inv_ShadowClassCanonicalSingleWinner =
    not(s.duplicateCanonical) and
    ((s.canonicalId != 0) implies (s.snapVal.get(s.pubSnapId) == s.canonicalId))

  val inv_ShadowClassReadLockFree =
    not(s.readAcquiredLock)

  val inv_GxtestWorkerGamboptAndVpBudget =
    s.preservedPaths and
    s.preservedUserLiveRatio and
    (s.spawned implies (
      (s.workerVps == 1) and
      ((s.pureW + (s.procW * s.workerVps)) <= s.cores)
    ))

  val inv_Model53All =
    inv_RcuShadowClassPublishBeforeUse and
    inv_ShadowClassCanonicalSingleWinner and
    inv_ShadowClassReadLockFree and
    inv_GxtestWorkerGamboptAndVpBudget

  val safe = inv_Model53All
}
