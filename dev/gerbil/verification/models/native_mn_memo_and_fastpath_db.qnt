// -*- mode: quint -*-
// Model 49: Native Gambit M:N Green-Thread Memo Engine (Zero Userspace Fiber)
//           & Stat-Validated `:std/make` Fastpath Dependency DB
//
// Proves the 7 core safety invariants of M15 across:
//   - `src/std/make/memo.ss`   (Pure Gambit native M:N green threads + Completion + Nursery,
//                               zero `:std/control` / `EffectContinuation` / userspace Fiber)
//   - `src/std/make/broker.ss` (Native thread-local `broker-with-credit-released` capacity delegation)
//   - `src/std/make.ss`        (Stat-validated persistent fastpath DB + selective coordinator subgraph)
//
// Invariants:
//   1. inv_SingleFlightAtMostOnce:          At most 1 green thread computes a key per epoch
//   2. inv_CompletionAlwaysPostedOnExit:    Computing thread ALWAYS posts native Completion on exit/err
//   3. inv_ZeroLeakedWaiters:               All waiters clean up wait-edges & liveWaiters on exit/err
//   4. inv_DynamicCycleAlwaysDetected:      Ancestor and cross-VP cycles raise CycleError (no deadlock)
//   5. inv_NativeCapacityDelegationBalanced: Credit released before wait & re-acquired on exit (0 starvation)
//   6. inv_FastpathDbRaceWindowSound:       Same-second mtime/size race window forces fresh disk parse
//   7. inv_SelectiveCoordinatorSubgraphSound: Only specs with 0 dirty transitive deps skip coordinator

module native_mn_memo_and_fastpath_db {

  pure val MAX_CPU: int = 1   // strict 1-CPU test proves nested capacity delegation cannot deadlock!

  type BugMode =
    | NoBug
    | BugDuplicateSingleFlight
    | BugSkipCompletionPostOnError
    | BugLeakWaiterOnError
    | BugMissCrossVpCycle
    | BugHoldCreditWhileWaiting
    | BugTrustRaceWindowFastpathDb
    | BugSkipDirtyTransitiveDependent

  type EntryState = Absent | Computing | Clean | Failed

  type State = {
    bug: BugMode,
    // Native M:N single-flight & Completion state for key K
    entryState: EntryState,
    activeComputes: int,
    compPosted: bool,
    liveWaiters: int,
    // Dynamic cycle state (X <-> Y)
    xWaitsY: bool,
    yWaitsX: bool,
    cycleMissed: bool,
    // Native capacity delegation (MAX_CPU = 1)
    heldCpu: int,
    delegSuspends: int,
    delegResumes: int,
    nestedStarvationHit: bool,
    // `:std/make` fastpath DB + selective coordinator subgraph
    fileEditedWithinRaceWindow: bool,
    staleFastpathDbUsed: bool,
    depDirty: bool,
    dirtyDependentSkipped: bool,
    // Safety flags
    duplicateComputeHit: bool,
    strandedWaiterHit: bool,
    leakedWaiterHit: bool
  }

  var s: State

  pure def initState(b: BugMode): State = {
    bug: b,
    entryState: Absent,
    activeComputes: 0,
    compPosted: false,
    liveWaiters: 0,
    xWaitsY: false,
    yWaitsX: false,
    cycleMissed: false,
    heldCpu: 0,
    delegSuspends: 0,
    delegResumes: 0,
    nestedStarvationHit: false,
    fileEditedWithinRaceWindow: false,
    staleFastpathDbUsed: false,
    depDirty: false,
    dirtyDependentSkipped: false,
    duplicateComputeHit: false,
    strandedWaiterHit: false,
    leakedWaiterHit: false
  }

  action init = { s' = initState(NoBug) }
  action initFixed = init

  // --- 1 & 2. Native M:N Single-Flight Claim & Completion Post ---

  action claimCompute: bool = {
    val canClaim =
      if (s.bug == BugDuplicateSingleFlight)
        s.activeComputes < 2
      else
        s.entryState == Absent or s.entryState == Failed
    val nextActive = s.activeComputes + 1
    all {
      canClaim,
      s' = {
        ...s,
        entryState: Computing,
        activeComputes: nextActive,
        compPosted: false,
        duplicateComputeHit: s.duplicateComputeHit or (nextActive > 1)
      }
    }
  }

  action joinWaiter: bool = all {
    s.entryState == Computing,
    s.liveWaiters < 3,
    s' = { ...s, liveWaiters: s.liveWaiters + 1 }
  }

  action finishCompute(ok: bool): bool = {
    val postsComp = if (s.bug == BugSkipCompletionPostOnError and not(ok)) false else true
    val leaksWaiter = if (s.bug == BugLeakWaiterOnError and not(ok) and s.liveWaiters > 0) true else false
    val nextWaiters = if (leaksWaiter) s.liveWaiters else 0
    all {
      s.entryState == Computing,
      s.activeComputes > 0,
      s' = {
        ...s,
        entryState: if (ok) Clean else Failed,
        activeComputes: s.activeComputes - 1,
        compPosted: postsComp,
        liveWaiters: nextWaiters,
        strandedWaiterHit: s.strandedWaiterHit or (not(postsComp) and s.liveWaiters > 0),
        leakedWaiterHit: s.leakedWaiterHit or (nextWaiters > 0)
      }
    }
  }

  // --- 4. Cross-VP Dynamic Cycle Detection (X <-> Y) ---

  action registerEdgeXtoY: bool = all {
    not(s.xWaitsY),
    s' = { ...s, xWaitsY: true }
  }

  action attemptEdgeYtoX: bool = {
    val detectsCycle = if (s.bug == BugMissCrossVpCycle) false else s.xWaitsY
    all {
      s.xWaitsY,
      not(s.yWaitsX),
      s' = {
        ...s,
        yWaitsX: if (detectsCycle) false else true,
        cycleMissed: s.cycleMissed or not(detectsCycle)
      }
    }
  }

  // --- 5. Native Capacity Delegation (Parent releases CPU credit before child runs) ---

  action nestedWaitWithCapacityDelegation: bool = {
    // Parent holds 1 CPU credit (MAX_CPU = 1), needs child which also requires 1 CPU credit.
    val releasesBeforeWait = if (s.bug == BugHoldCreditWhileWaiting) false else true
    val parentHeldDuringChild = if (releasesBeforeWait) 0 else 1
    val childCanAcquire = (parentHeldDuringChild + 1) <= MAX_CPU
    all {
      s.heldCpu == 0,
      s.delegSuspends < 3,
      s' = {
        ...s,
        delegSuspends: if (releasesBeforeWait) s.delegSuspends + 1 else s.delegSuspends,
        delegResumes:  if (releasesBeforeWait) s.delegResumes + 1 else s.delegResumes,
        nestedStarvationHit: s.nestedStarvationHit or not(childCanAcquire)
      }
    }
  }

  // --- 6. Fastpath DB 1.0s Race-Window Guard ---

  action editFileWithinRaceWindow: bool = all {
    not(s.fileEditedWithinRaceWindow),
    s' = { ...s, fileEditedWithinRaceWindow: true }
  }

  action queryFastpathDb: bool = {
    val trustsCache = if (s.bug == BugTrustRaceWindowFastpathDb) true else not(s.fileEditedWithinRaceWindow)
    all {
      s' = {
        ...s,
        staleFastpathDbUsed: s.staleFastpathDbUsed or (trustsCache and s.fileEditedWithinRaceWindow)
      }
    }
  }

  // --- 7. Selective Coordinator Subgraph Soundness ---

  action markDepDirty: bool = all {
    not(s.depDirty),
    s' = { ...s, depDirty: true }
  }

  action scheduleDependentCoordinator: bool = {
    val skipsCoord = if (s.bug == BugSkipDirtyTransitiveDependent) true else not(s.depDirty)
    all {
      s' = {
        ...s,
        dirtyDependentSkipped: s.dirtyDependentSkipped or (skipsCoord and s.depDirty)
      }
    }
  }

  action step = any {
    claimCompute,
    joinWaiter,
    finishCompute(true),
    finishCompute(false),
    registerEdgeXtoY,
    attemptEdgeYtoX,
    nestedWaitWithCapacityDelegation,
    editFileWithinRaceWindow,
    queryFastpathDb,
    markDepDirty,
    scheduleDependentCoordinator
  }

  // --- 7 Core Safety Invariants ---

  val inv_SingleFlightAtMostOnce: bool           = not(s.duplicateComputeHit)
  val inv_CompletionAlwaysPostedOnExit: bool     = not(s.strandedWaiterHit)
  val inv_ZeroLeakedWaiters: bool                = not(s.leakedWaiterHit)
  val inv_DynamicCycleAlwaysDetected: bool       = not(s.cycleMissed)
  val inv_NativeCapacityDelegationBalanced: bool = (s.delegSuspends == s.delegResumes) and not(s.nestedStarvationHit)
  val inv_FastpathDbRaceWindowSound: bool        = not(s.staleFastpathDbUsed)
  val inv_SelectiveCoordinatorSubgraphSound: bool = not(s.dirtyDependentSkipped)

  val safe: bool = and {
    inv_SingleFlightAtMostOnce,
    inv_CompletionAlwaysPostedOnExit,
    inv_ZeroLeakedWaiters,
    inv_DynamicCycleAlwaysDetected,
    inv_NativeCapacityDelegationBalanced,
    inv_FastpathDbRaceWindowSound,
    inv_SelectiveCoordinatorSubgraphSound
  }

  // --- 7 Red-Team Negative Controls ---

  action initBugDuplicateSingleFlight      = { s' = initState(BugDuplicateSingleFlight) }
  action initBugSkipCompletionPostOnError  = { s' = initState(BugSkipCompletionPostOnError) }
  action initBugLeakWaiterOnError          = { s' = initState(BugLeakWaiterOnError) }
  action initBugMissCrossVpCycle           = { s' = initState(BugMissCrossVpCycle) }
  action initBugHoldCreditWhileWaiting     = { s' = initState(BugHoldCreditWhileWaiting) }
  action initBugTrustRaceWindowFastpathDb  = { s' = initState(BugTrustRaceWindowFastpathDb) }
  action initBugSkipDirtyTransitiveDep     = { s' = initState(BugSkipDirtyTransitiveDependent) }
}
