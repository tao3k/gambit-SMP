// Parameterized Quint formal model (Model 34):
// Red-Team vs Blue-Team verification of B2_EffectMemoEngine over :std/control
// Direct-Style Algebraic Effects & Atomic One-Shot EffectContinuation Scheduler:
//   - N_FIBERS concurrent SMP fibers requesting single-flight child key K_CHILD.
//   - Cache hit uses Koka ICFP '21 tail-resumptive fast path (zero EffectContinuation capture).
//   - Cache miss elects exactly ONE owner (single-flight); peers suspend via OCaml-5 atomic
//     one-shot EffectContinuation (inline atomic fixnum state: 0=NONE, 1=LIVE, 2=CONSUMED)
//     and push onto waiter list under lock/atomic handoff.
//   - On child completion OR Nursery epoch cancellation, every suspended continuation MUST
//     be claimed by atomic CAS (LIVE -> CONSUMED) exactly once: zero double-resume, zero
//     lost wakeups, zero leaked LIVE frames on cancel.
//
// Red-Team negative controls (all 5 must be caught by TLC):
//   1. initBug_NonAtomicContConsume          (wakeup & cancel race without CAS -> double consume/resume)
//   2. initBug_LostWakeupRegisterAfterCheck  (child finishes before peer appends to wait queue -> stranded)
//   3. initBug_CancelLeaksLiveContinuation   (Nursery cancel skips sweeping LIVE waiters -> leaked frame)
//   4. initBug_DuplicateSingleFlightCompute  (racy check-then-set launches 2 owners for K_CHILD)
//   5. initBug_ResumeAfterCancel             (resuming waiter after epoch cancelled violates isolation)

module oneshot_effect_fiber_scheduler {
  const N_FIBERS: int
  pure val FIBERS = 1.to(N_FIBERS)

  // Fiber states: 0=IDLE, 1=CHECKING, 2=OWNER_COMPUTING, 3=SUSPENDED, 4=DONE_OK, 5=CANCELLED
  // EffectContinuation atomic state: 0=NONE, 1=LIVE, 2=CONSUMED
  // Child key state: 0=ABSENT, 1=COMPUTING, 2=DONE, 3=CANCELLED

  type State = {
    fiberState: int -> int,
    contState: int -> int,
    inWaitQueue: int -> bool,
    resumeCount: int -> int,
    childState: int,
    childComputeCount: int,
    epochCancelled: bool,
    cancelDrainDone: bool,

    // Red-Team fault switches
    bugNonAtomicConsume: bool,
    bugLostWakeup: bool,
    bugCancelLeaksLive: bool,
    bugDupSingleFlight: bool,
    bugResumeAfterCancel: bool,

    // Violation flags
    doubleConsumeSeen: bool,
    lostWakeupSeen: bool,
    leakedContSeen: bool,
    dupSingleFlightSeen: bool,
    resumedAfterCancelSeen: bool
  }

  var s: State

  pure def mkState(
    bNonAtomic: bool,
    bLostWake: bool,
    bLeakLive: bool,
    bDupSF: bool,
    bResAfterCancel: bool
  ): State = {
    fiberState: FIBERS.mapBy(_ => 0),
    contState: FIBERS.mapBy(_ => 0),
    inWaitQueue: FIBERS.mapBy(_ => false),
    resumeCount: FIBERS.mapBy(_ => 0),
    childState: 0,
    childComputeCount: 0,
    epochCancelled: false,
    cancelDrainDone: false,
    bugNonAtomicConsume: bNonAtomic,
    bugLostWakeup: bLostWake,
    bugCancelLeaksLive: bLeakLive,
    bugDupSingleFlight: bDupSF,
    bugResumeAfterCancel: bResAfterCancel,
    doubleConsumeSeen: false,
    lostWakeupSeen: false,
    leakedContSeen: false,
    dupSingleFlightSeen: false,
    resumedAfterCancelSeen: false
  }

  action init = { s' = mkState(false, false, false, false, false) }
  action initFixed = init

  action initBug_NonAtomicContConsume = { s' = mkState(true, false, false, false, false) }
  action initBug_LostWakeupRegisterAfterCheck = { s' = mkState(false, true, false, false, false) }
  action initBug_CancelLeaksLiveContinuation = { s' = mkState(false, false, true, false, false) }
  action initBug_DuplicateSingleFlightCompute = { s' = mkState(false, false, false, true, false) }
  action initBug_ResumeAfterCancel = { s' = mkState(false, false, false, false, true) }

  // Fiber begins MemoNeed(K_CHILD)
  action fiberRequest(f: int): bool = all {
    s.fiberState.get(f) == 0,
    not(s.epochCancelled),
    if (s.childState == 2) {
      // Koka ICFP '21 Tail-Resumptive Fast Path: zero continuation allocation!
      s' = {
        ...s,
        fiberState: s.fiberState.set(f, 4)
      }
    } else if (s.childState == 0) {
      if (s.bugDupSingleFlight) {
        // Bug: check-then-act splits into CHECKING without claiming single-flight lock
        s' = {
          ...s,
          fiberState: s.fiberState.set(f, 1)
        }
      } else {
        // Atomic single-flight claim: become sole owner
        s' = {
          ...s,
          fiberState: s.fiberState.set(f, 2),
          childState: 1,
          childComputeCount: s.childComputeCount + 1
        }
      }
    } else if (s.childState == 1) {
      if (s.bugLostWakeup) {
        // Bug: observed COMPUTING outside mutex, enters CHECKING to register later
        s' = {
          ...s,
          fiberState: s.fiberState.set(f, 1)
        }
      } else {
        // Atomic capture of one-shot EffectContinuation (LIVE) + enqueue waiter under lock
        s' = {
          ...s,
          fiberState: s.fiberState.set(f, 3),
          contState: s.contState.set(f, 1),
          inWaitQueue: s.inWaitQueue.set(f, true)
        }
      }
    } else {
      // childState == 3 (CANCELLED)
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
        childComputeCount: newCount,
        dupSingleFlightSeen: s.dupSingleFlightSeen or (newCount > 1)
      }
    } else {
      // bugLostWakeup: registers into wait queue AFTER child may already have finished!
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

  // Single-flight owner finishes computing K_CHILD
  action ownerComplete(f: int): bool = all {
    s.fiberState.get(f) == 2,
    s.childState == 1,
    s' = {
      ...s,
      fiberState: s.fiberState.set(f, if (s.epochCancelled) 5 else 4),
      childState: if (s.epochCancelled) 3 else 2
    }
  }

  // Wake one suspended waiter via atomic CAS (LIVE -> CONSUMED)
  action wakeWaiter(f: int): bool = all {
    s.childState == 2,
    s.inWaitQueue.get(f),
    // Unless bugResumeAfterCancel, never resume a waiter once epochCancelled is set
    (not(s.epochCancelled) or s.bugResumeAfterCancel),
    // Unless bugNonAtomicConsume, require contState == 1 (LIVE) for atomic CAS
    (s.contState.get(f) == 1 or s.bugNonAtomicConsume),
    val alreadyConsumed = (s.contState.get(f) != 1)
    val newRes = s.resumeCount.get(f) + 1
    val badDouble = alreadyConsumed or (newRes > 1)
    val badAfterCancel = s.epochCancelled
    s' = {
      ...s,
      fiberState: s.fiberState.set(f, 4),
      contState: s.contState.set(f, 2),
      // Under bugNonAtomicConsume, leave queue entry raceable or allow second consumer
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

  // Nursery cancel sweeps one suspended waiter via atomic CAS (LIVE -> CONSUMED)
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

  // Nursery finishes cancellation drain once no active owners remain
  action finishCancelDrain: bool = all {
    s.epochCancelled,
    not(s.cancelDrainDone),
    FIBERS.forall(f => s.fiberState.get(f) != 2),
    // Wait until all queued waiters are swept unless bugCancelLeaksLive skips sweep
    (s.bugCancelLeaksLive or FIBERS.forall(f => not(s.inWaitQueue.get(f)))),
    val anyLiveLeft = FIBERS.exists(f => s.contState.get(f) == 1)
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
    triggerCancel,
    finishCancelDrain,
    stutter
  }

  // === Formal Safety Invariants ===
  val inv_ExactOnceConsume: bool = all {
    not(s.doubleConsumeSeen),
    FIBERS.forall(f => s.resumeCount.get(f) <= 1)
  }
  val inv_SingleFlightUniqueOwner: bool = all {
    not(s.dupSingleFlightSeen),
    s.childComputeCount <= 1
  }
  val inv_NoLostWakeup: bool = not(s.lostWakeupSeen)
  val inv_CancelDrainsAllLive: bool = not(s.leakedContSeen)
  val inv_NoResumeAfterCancel: bool = not(s.resumedAfterCancelSeen)

  val safe: bool = all {
    inv_ExactOnceConsume,
    inv_SingleFlightUniqueOwner,
    inv_NoLostWakeup,
    inv_CancelDrainsAllLive,
    inv_NoResumeAfterCancel
  }
}
