// Parameterized Quint formal model (Model 34):
// Red-Team vs Blue-Team verification of B2_EffectMemoEngine over :std/control
// Direct-Style Algebraic Effects, Atomic One-Shot EffectContinuation Scheduler,
// Parallel MemoNeedAll Fan-In Barrier, and Lock-Free Pub-State vs Eviction Safety:
//   - N_FIBERS concurrent SMP fibers requesting single-flight child key K_CHILD
//     (and optional peer child K_CHILD2 for parallel memo-need-all fan-in).
//   - Lock-free zero-capture hit fast path reads atomic pubState (CLEAN) and valuePresent;
//     memo-evict-values! MUST atomically unpublish pubState (EVICTED) BEFORE clearing value.
//   - Cache miss elects exactly ONE owner (single-flight); peers suspend via OCaml-5 atomic
//     one-shot EffectContinuation (0=NONE, 1=LIVE, 2=CONSUMED) under lock.
//   - Parallel MemoFanIn tracks remaining countdown (2 -> 1 -> 0) and exact-once CAS claim:
//     resumes caller ONLY when remaining reaches 0 (never prematurely on partial child finish).
//   - On child completion OR Nursery epoch cancellation, every suspended continuation MUST
//     be claimed by atomic CAS (LIVE -> CONSUMED) exactly once: zero double-resume, zero
//     lost wakeups, zero leaked LIVE frames on cancel.
//
// Red-Team negative controls (all 7 must be caught by TLC):
//   1. initBug_NonAtomicContConsume          (wakeup & cancel race without CAS -> double consume/resume)
//   2. initBug_LostWakeupRegisterAfterCheck  (child finishes before peer appends to wait queue -> stranded)
//   3. initBug_CancelLeaksLiveContinuation   (Nursery cancel skips sweeping LIVE waiters -> leaked frame)
//   4. initBug_DuplicateSingleFlightCompute  (racy check-then-set launches 2 owners for K_CHILD)
//   5. initBug_ResumeAfterCancel             (resuming waiter after epoch cancelled violates isolation)
//   6. initBug_EvictBeforeUnpublish          (clears value before unpublishing pubState -> torn lock-free read)
//   7. initBug_FanInPrematureResume          (resumes MemoFanIn before all fan-out children complete)

module oneshot_effect_fiber_scheduler {
  const N_FIBERS: int
  pure val FIBERS = 1.to(N_FIBERS)

  // Fiber states: 0=IDLE, 1=CHECKING, 2=OWNER_COMPUTING, 3=SUSPENDED, 4=DONE_OK, 5=CANCELLED
  // EffectContinuation atomic state: 0=NONE, 1=LIVE, 2=CONSUMED
  // Child key state: 0=ABSENT, 1=COMPUTING, 2=DONE, 3=CANCELLED
  // Atomic pubState for K_CHILD: 0=ABSENT, 1=COMPUTING, 2=CLEAN, 3=EVICTED
  // Fan-in waiter (dedicated parallel memo-need-all caller over K_CHILD & K_CHILD2):
  //   fanInState: 0=IDLE, 1=WAITING, 2=RESUMED, 3=CANCELLED

  type State = {
    fiberState: int -> int,
    contState: int -> int,
    inWaitQueue: int -> bool,
    resumeCount: int -> int,
    childState: int,
    childComputeCount: int,
    pubState: int,
    valuePresent: bool,
    child2Done: bool,
    fanInState: int,
    fanInContState: int,
    fanInRemaining: int,
    fanInResumeCount: int,
    epochCancelled: bool,
    cancelDrainDone: bool,

    // Red-Team fault switches
    bugNonAtomicConsume: bool,
    bugLostWakeup: bool,
    bugCancelLeaksLive: bool,
    bugDupSingleFlight: bool,
    bugResumeAfterCancel: bool,
    bugEvictBeforeUnpublish: bool,
    bugFanInPrematureResume: bool,

    // Violation flags
    doubleConsumeSeen: bool,
    lostWakeupSeen: bool,
    leakedContSeen: bool,
    dupSingleFlightSeen: bool,
    resumedAfterCancelSeen: bool,
    tornEvictedReadSeen: bool,
    prematureFanInResumeSeen: bool
  }

  var s: State

  pure def mkState(
    bNonAtomic: bool,
    bLostWake: bool,
    bLeakLive: bool,
    bDupSF: bool,
    bResAfterCancel: bool,
    bEvictOrder: bool,
    bFanInPremature: bool
  ): State = {
    fiberState: FIBERS.mapBy(_ => 0),
    contState: FIBERS.mapBy(_ => 0),
    inWaitQueue: FIBERS.mapBy(_ => false),
    resumeCount: FIBERS.mapBy(_ => 0),
    childState: 0,
    childComputeCount: 0,
    pubState: 0,
    valuePresent: false,
    child2Done: false,
    fanInState: 0,
    fanInContState: 0,
    fanInRemaining: 0,
    fanInResumeCount: 0,
    epochCancelled: false,
    cancelDrainDone: false,
    bugNonAtomicConsume: bNonAtomic,
    bugLostWakeup: bLostWake,
    bugCancelLeaksLive: bLeakLive,
    bugDupSingleFlight: bDupSF,
    bugResumeAfterCancel: bResAfterCancel,
    bugEvictBeforeUnpublish: bEvictOrder,
    bugFanInPrematureResume: bFanInPremature,
    doubleConsumeSeen: false,
    lostWakeupSeen: false,
    leakedContSeen: false,
    dupSingleFlightSeen: false,
    resumedAfterCancelSeen: false,
    tornEvictedReadSeen: false,
    prematureFanInResumeSeen: false
  }

  action init = { s' = mkState(false, false, false, false, false, false, false) }
  action initFixed = init

  action initBug_NonAtomicContConsume = { s' = mkState(true, false, false, false, false, false, false) }
  action initBug_LostWakeupRegisterAfterCheck = { s' = mkState(false, true, false, false, false, false, false) }
  action initBug_CancelLeaksLiveContinuation = { s' = mkState(false, false, true, false, false, false, false) }
  action initBug_DuplicateSingleFlightCompute = { s' = mkState(false, false, false, true, false, false, false) }
  action initBug_ResumeAfterCancel = { s' = mkState(false, false, false, false, true, false, false) }
  action initBug_EvictBeforeUnpublish = { s' = mkState(false, false, false, false, false, true, false) }
  action initBug_FanInPrematureResume = { s' = mkState(false, false, false, false, false, false, true) }

  // Fiber begins MemoNeed(K_CHILD)
  action fiberRequest(f: int): bool = all {
    s.fiberState.get(f) == 0,
    not(s.epochCancelled),
    if (s.pubState == 2) {
      // Lock-free zero-capture fast path: read valuePresent after seeing pubState == CLEAN
      val torn = not(s.valuePresent)
      s' = {
        ...s,
        fiberState: s.fiberState.set(f, 4),
        tornEvictedReadSeen: s.tornEvictedReadSeen or torn
      }
    } else if (s.childState == 0) {
      if (s.bugDupSingleFlight) {
        s' = {
          ...s,
          fiberState: s.fiberState.set(f, 1)
        }
      } else {
        s' = {
          ...s,
          fiberState: s.fiberState.set(f, 2),
          childState: 1,
          pubState: 1,
          childComputeCount: s.childComputeCount + 1
        }
      }
    } else if (s.childState == 1) {
      if (s.bugLostWakeup) {
        s' = {
          ...s,
          fiberState: s.fiberState.set(f, 1)
        }
      } else {
        s' = {
          ...s,
          fiberState: s.fiberState.set(f, 3),
          contState: s.contState.set(f, 1),
          inWaitQueue: s.inWaitQueue.set(f, true)
        }
      }
    } else if (s.childState == 2 and s.pubState == 3) {
      // Evicted entry transparently re-materializes via locked slow path
      s' = {
        ...s,
        fiberState: s.fiberState.set(f, 4)
      }
    } else {
      s' = {
        ...s,
        fiberState: s.fiberState.set(f, 5)
      }
    }
  }

  // Racy second step for Red-Team bugs (DupSingleFlight or LostWakeup)
  action fiberRacyCommit(f: int): bool = all {
    s.fiberState.get(f) == 1,
    if (s.bugDupSingleFlight) {
      val newCount = s.childComputeCount + 1
      s' = {
        ...s,
        fiberState: s.fiberState.set(f, 2),
        childState: 1,
        pubState: 1,
        childComputeCount: newCount,
        dupSingleFlightSeen: s.dupSingleFlightSeen or (newCount > 1)
      }
    } else {
      val stranded = (s.childState == 2)
      s' = {
        ...s,
        fiberState: s.fiberState.set(f, 3),
        contState: s.contState.set(f, 1),
        inWaitQueue: s.inWaitQueue.set(f, true),
        lostWakeupSeen: s.lostWakeupSeen or stranded
      }
    }
  }

  // Single-flight owner finishes computing K_CHILD (writes value BEFORE publishing CLEAN)
  action ownerComplete(f: int): bool = all {
    s.fiberState.get(f) == 2,
    s.childState == 1,
    s' = {
      ...s,
      fiberState: s.fiberState.set(f, if (s.epochCancelled) 5 else 4),
      childState: if (s.epochCancelled) 3 else 2,
      valuePresent: if (s.epochCancelled) false else true,
      pubState: if (s.epochCancelled) 0 else 2
    }
  }

  // Shallow Value Eviction (memo-evict-values!):
  // Correct protocol: unpublish pubState -> EVICTED BEFORE clearing valuePresent.
  // Red-Team bug (bugEvictBeforeUnpublish): clears valuePresent while pubState is still CLEAN!
  action evictShallowValue: bool = all {
    s.childState == 2,
    s.pubState == 2,
    s.valuePresent,
    if (s.bugEvictBeforeUnpublish) {
      s' = {
        ...s,
        valuePresent: false
      }
    } else {
      s' = {
        ...s,
        pubState: 3,
        valuePresent: false
      }
    }
  }

  // Parallel MemoNeedAll caller registers a 2-way fan-in barrier over (K_CHILD, K_CHILD2)
  action fanInSuspend: bool = all {
    s.fanInState == 0,
    not(s.epochCancelled),
    s.childState == 1,
    not(s.child2Done),
    s' = {
      ...s,
      fanInState: 1,
      fanInContState: 1,
      fanInRemaining: 2
    }
  }

  // Parallel K_CHILD2 completes and decrements fan-in remaining (2 -> 1)
  action fanInChild2Done: bool = all {
    s.fanInState == 1,
    not(s.child2Done),
    not(s.epochCancelled),
    val nextRem = s.fanInRemaining - 1
    val shouldResume = (nextRem == 0) or s.bugFanInPrematureResume
    val premature = shouldResume and (nextRem > 0)
    s' = {
      ...s,
      child2Done: true,
      fanInRemaining: nextRem,
      fanInState: if (shouldResume) 2 else 1,
      fanInContState: if (shouldResume) 2 else s.fanInContState,
      fanInResumeCount: if (shouldResume) (s.fanInResumeCount + 1) else s.fanInResumeCount,
      prematureFanInResumeSeen: s.prematureFanInResumeSeen or premature
    }
  }

  // K_CHILD completes and notifies fan-in waiter; resumes ONLY when remaining hits 0
  action fanInChild1Done: bool = all {
    s.fanInState == 1,
    s.childState == 2,
    not(s.epochCancelled),
    s.fanInContState == 1,
    val nextRem = s.fanInRemaining - 1
    val shouldResume = (nextRem == 0) or s.bugFanInPrematureResume
    val premature = shouldResume and (nextRem > 0)
    s' = {
      ...s,
      fanInRemaining: nextRem,
      fanInState: if (shouldResume) 2 else 1,
      fanInContState: if (shouldResume) 2 else s.fanInContState,
      fanInResumeCount: if (shouldResume) (s.fanInResumeCount + 1) else s.fanInResumeCount,
      prematureFanInResumeSeen: s.prematureFanInResumeSeen or premature
    }
  }

  // Wake one suspended single-waiter via atomic CAS (LIVE -> CONSUMED)
  action wakeWaiter(f: int): bool = all {
    s.childState == 2,
    s.inWaitQueue.get(f),
    (not(s.epochCancelled) or s.bugResumeAfterCancel),
    (s.contState.get(f) == 1 or s.bugNonAtomicConsume),
    val alreadyConsumed = (s.contState.get(f) != 1)
    val newRes = s.resumeCount.get(f) + 1
    val badDouble = alreadyConsumed or (newRes > 1)
    val badAfterCancel = s.epochCancelled
    s' = {
      ...s,
      fiberState: s.fiberState.set(f, 4),
      contState: s.contState.set(f, 2),
      inWaitQueue: if (s.bugNonAtomicConsume) s.inWaitQueue else s.inWaitQueue.set(f, false),
      resumeCount: s.resumeCount.set(f, newRes),
      doubleConsumeSeen: s.doubleConsumeSeen or badDouble,
      resumedAfterCancelSeen: s.resumedAfterCancelSeen or badAfterCancel
    }
  }

  // Nursery triggers epoch cancellation
  action triggerCancel: bool = all {
    not(s.epochCancelled),
    s' = {
      ...s,
      epochCancelled: true
    }
  }

  // Nursery cancel sweeps one suspended single-waiter via atomic CAS (LIVE -> CONSUMED)
  action cancelSweepWaiter(f: int): bool = all {
    s.epochCancelled,
    not(s.bugCancelLeaksLive),
    s.inWaitQueue.get(f),
    (s.contState.get(f) == 1 or s.bugNonAtomicConsume),
    val alreadyConsumed = (s.contState.get(f) != 1)
    s' = {
      ...s,
      fiberState: s.fiberState.set(f, 5),
      contState: s.contState.set(f, 2),
      inWaitQueue: s.inWaitQueue.set(f, false),
      doubleConsumeSeen: s.doubleConsumeSeen or alreadyConsumed
    }
  }

  // Nursery cancel sweeps suspended MemoFanIn waiter via exact-once CAS
  action cancelSweepFanIn: bool = all {
    s.epochCancelled,
    not(s.bugCancelLeaksLive),
    s.fanInState == 1,
    s.fanInContState == 1,
    s' = {
      ...s,
      fanInState: 3,
      fanInContState: 2
    }
  }

  // Nursery finishes cancellation drain once no active owners remain
  action finishCancelDrain: bool = all {
    s.epochCancelled,
    not(s.cancelDrainDone),
    FIBERS.forall(f => s.fiberState.get(f) != 2),
    (s.bugCancelLeaksLive or (FIBERS.forall(f => not(s.inWaitQueue.get(f))) and s.fanInContState != 1)),
    val anyLiveLeft = FIBERS.exists(f => s.contState.get(f) == 1) or (s.fanInContState == 1)
    s' = {
      ...s,
      cancelDrainDone: true,
      childState: if (s.childState == 1) 3 else s.childState,
      leakedContSeen: s.leakedContSeen or anyLiveLeft
    }
  }

  action stutter: bool = all {
    s' = s
  }

  action step = any {
    nondet f = FIBERS.oneOf()
    any {
      fiberRequest(f),
      fiberRacyCommit(f),
      ownerComplete(f),
      wakeWaiter(f),
      cancelSweepWaiter(f),
    },
    evictShallowValue,
    fanInSuspend,
    fanInChild2Done,
    fanInChild1Done,
    cancelSweepFanIn,
    triggerCancel,
    finishCancelDrain,
    stutter
  }

  // === Formal Safety Invariants ===
  val inv_ExactOnceConsume: bool = all {
    not(s.doubleConsumeSeen),
    FIBERS.forall(f => s.resumeCount.get(f) <= 1),
    s.fanInResumeCount <= 1
  }
  val inv_SingleFlightUniqueOwner: bool = all {
    not(s.dupSingleFlightSeen),
    s.childComputeCount <= 1
  }
  val inv_NoLostWakeup: bool = not(s.lostWakeupSeen)
  val inv_CancelDrainsAllLive: bool = not(s.leakedContSeen)
  val inv_NoResumeAfterCancel: bool = not(s.resumedAfterCancelSeen)
  val inv_NoTornEvictedRead: bool = not(s.tornEvictedReadSeen)
  val inv_NoPrematureFanInResume: bool = not(s.prematureFanInResumeSeen)

  val safe: bool = all {
    inv_ExactOnceConsume,
    inv_SingleFlightUniqueOwner,
    inv_NoLostWakeup,
    inv_CancelDrainsAllLive,
    inv_NoResumeAfterCancel,
    inv_NoTornEvictedRead,
    inv_NoPrematureFanInResume
  }
}
