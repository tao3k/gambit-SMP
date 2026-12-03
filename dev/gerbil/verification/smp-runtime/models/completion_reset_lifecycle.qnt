// SPDX-License-Identifier: Apache-2.0 AND LGPL-2.1-or-later
//
// Parameterized Quint/TLC model of Gerbil SMP Completion 2-phase uninterruptible
// publish (`0 -> 1 -> 2`), `completion-reset!` concurrent-poster safety, and
// monotonic Barrier `barrier-error!` CAS (`0 -> 2`)
// (`src/std/sync/completion.ss`, `src/std/sync/barrier.ss`).
//
// Parameterized by `const N_POSTERS: int`, `const N_WAITERS: int`, and
// `const N_RESETTERS: int` (instantiated by `verify-smp-models.py`).
//
// Proves:
//   - Uninterruptible 2-phase claim/publish (`0 -> 1 -> 2`) never strands
//     `cState == 1` on async interrupt (eliminates 100% CPU livelock).
//   - `completion-reset!` skips clearing `val/exn` when `s == 0` (PENDING) and
//     waits while `s == 1` (CLAIMED), so no concurrent poster's payload is ever
//     overwritten with `#f`.
//   - `barrier-error!` uses monotonic `CAS 0 -> 2`, never overwriting PASSED (`1`)
//     with ERRORED (`2`) (eliminates split-brain).
//   - Dekker wakeup guarantees no parked waiter is stranded after publish.
//   - Weak-fair temporal progress: all posters, waiters, resetters, and barrier
//     operations terminate cleanly with `waiters == 0`.
//
// Negative controls (TLC must falsify `safe`):
//   - `initBug_InterruptibleClaimLivelock`: async interrupt during `cState == 1` strands completion forever.
//   - `initBug_ResetClearsWhenPending`    : `completion-reset!` clears `val` on `s == 0`, racing with concurrent poster.
//   - `initBug_ResetSkipsClaimedWait`     : `completion-reset!` skips waiting for `s == 1`, corrupting active poster.
//   - `initBug_BarrierUncondStoreError`   : `barrier-error!` unconditionally stores `2`, overwriting `1 -> 2`.
//   - `initBug_NoWakeOnPublish`           : poster omits Dekker wakeup, stranding parked waiters.

module completion_reset_lifecycle {
  const N_POSTERS: int
  const N_WAITERS: int
  const N_RESETTERS: int

  type State = {
    // Completion state: 0=PENDING, 1=CLAIMED, 2=POSTED
    cState: int,
    valPresent: bool,
    waiters: int,
    wakeBroadcast: bool,
    // Posters (sum == N_POSTERS)
    pIdle: int,
    pClaimed: int,
    pDone: int,
    // Waiters (sum == N_WAITERS)
    wIdle: int,
    wReg: int,
    wParked: int,
    wDone: int,
    // Resetters (sum == N_RESETTERS)
    rIdle: int,
    rSawZero: int,
    rDone: int,
    // Monotonic barrier state: 0=WAITING, 1=PASSED, 2=ERRORED
    bState: int,
    bErrorAttempted: bool,
    // Fault latches
    claimLivelock: bool,
    corruptPublish: bool,
    barrierSplitBrain: bool,
    strandedWaiter: bool,
    // Fault-injection config
    cfgInterruptibleClaim: bool,
    cfgResetClearsWhenPending: bool,
    cfgResetSkipsClaimedWait: bool,
    cfgBarrierUncondStoreError: bool,
    cfgNoWakeOnPublish: bool,
  }

  var s: State

  pure def mkState(
    interruptibleClaim: bool,
    resetClearsWhenPending: bool,
    resetSkipsClaimedWait: bool,
    barrierUncondStoreError: bool,
    noWakeOnPublish: bool
  ): State = {
    cState: 0,
    valPresent: false,
    waiters: 0,
    wakeBroadcast: false,
    pIdle: N_POSTERS,
    pClaimed: 0,
    pDone: 0,
    wIdle: N_WAITERS,
    wReg: 0,
    wParked: 0,
    wDone: 0,
    rIdle: N_RESETTERS,
    rSawZero: 0,
    rDone: 0,
    bState: 0,
    bErrorAttempted: false,
    claimLivelock: false,
    corruptPublish: false,
    barrierSplitBrain: false,
    strandedWaiter: false,
    cfgInterruptibleClaim: interruptibleClaim,
    cfgResetClearsWhenPending: resetClearsWhenPending,
    cfgResetSkipsClaimedWait: resetSkipsClaimedWait,
    cfgBarrierUncondStoreError: barrierUncondStoreError,
    cfgNoWakeOnPublish: noWakeOnPublish,
  }

  action initFixed                          = s' = mkState(false, false, false, false, false)
  action initBug_InterruptibleClaimLivelock = s' = mkState(true,  false, false, false, false)
  action initBug_ResetClearsWhenPending     = s' = mkState(false, true,  false, false, false)
  action initBug_ResetSkipsClaimedWait      = s' = mkState(false, false, true,  false, false)
  action initBug_BarrierUncondStoreError    = s' = mkState(false, false, false, true,  false)
  action initBug_NoWakeOnPublish            = s' = mkState(false, false, false, false, true)

  // Poster wins CAS 0 -> 1 and writes payload value.
  action posterClaim = all {
    s.pIdle > 0,
    s.cState == 0,
    s' = {
      ...s,
      cState: 1,
      valPresent: true,
      pIdle: s.pIdle - 1,
      pClaimed: s.pClaimed + 1,
    },
  }

  // Bug-only: async interrupt aborts poster between 0 -> 1 claim and 1 -> 2 publish.
  action posterInterruptWhileClaimed = all {
    s.cfgInterruptibleClaim,
    s.pClaimed > 0,
    s.cState == 1,
    s' = {
      ...s,
      pClaimed: s.pClaimed - 1,
      pDone: s.pDone + 1,
      claimLivelock: true,
    },
  }

  // Winning poster finishes 1 -> 2 release publish and signals parked waiters (Dekker check).
  action posterPublish = all {
    s.pClaimed > 0,
    s.cState == 1,
    s' = {
      ...s,
      cState: 2,
      pClaimed: s.pClaimed - 1,
      pDone: s.pDone + 1,
      wakeBroadcast: if (s.waiters > 0 and not(s.cfgNoWakeOnPublish)) true else s.wakeBroadcast,
      corruptPublish: s.corruptPublish or not(s.valPresent),
    },
  }

  // Poster loses CAS because completion is already POSTED.
  action posterLose = all {
    s.pIdle > 0,
    s.cState == 2,
    s' = { ...s, pIdle: s.pIdle - 1, pDone: s.pDone + 1 },
  }

  // Resetter on terminal state (s == 2): clears payload safely and stores cState = 0.
  action resetterOnTerminal = all {
    s.rIdle > 0,
    s.cState == 2,
    s.wParked == 0,
    s.wReg == 0,
    (s.pIdle > 0 or s.wIdle == 0),
    s' = {
      ...s,
      cState: 0,
      valPresent: false,
      wakeBroadcast: false,
      rIdle: s.rIdle - 1,
      rDone: s.rDone + 1,
    },
  }

  // Fixed resetter on PENDING (s == 0): skips clearing val/exn, avoiding poster race.
  action resetterOnPendingFixed = all {
    s.rIdle > 0,
    s.cState == 0,
    not(s.cfgResetClearsWhenPending),
    s' = { ...s, rIdle: s.rIdle - 1, rDone: s.rDone + 1 },
  }

  // Bug-only: resetter observes s == 0 and enters unlocked/unsynchronized field-clearing phase.
  action resetterOnPendingBugStart = all {
    s.cfgResetClearsWhenPending,
    s.rIdle > 0,
    s.cState == 0,
    s' = { ...s, rIdle: s.rIdle - 1, rSawZero: s.rSawZero + 1 },
  }

  // Bug-only: resetter writes c.val = #f after seeing s == 0, potentially clobbering a concurrent poster!
  action resetterOnPendingBugClear = all {
    s.rSawZero > 0,
    s' = {
      ...s,
      valPresent: false,
      rSawZero: s.rSawZero - 1,
      rDone: s.rDone + 1,
    },
  }

  // Bug-only: resetter skips waiting while cState == 1 and overwrites active poster's fields.
  action resetterBugSkipClaimWait = all {
    s.cfgResetSkipsClaimedWait,
    s.rIdle > 0,
    s.cState == 1,
    s' = {
      ...s,
      cState: 0,
      valPresent: false,
      corruptPublish: true,
      rIdle: s.rIdle - 1,
      rDone: s.rDone + 1,
    },
  }

  // Waiter fast path on POSTED completion.
  action waiterFastDone = all {
    s.wIdle > 0,
    s.cState == 2,
    s' = {
      ...s,
      wIdle: s.wIdle - 1,
      wDone: s.wDone + 1,
      corruptPublish: s.corruptPublish or not(s.valPresent),
    },
  }

  // Waiter registers for slow-path Dekker wait.
  action waiterRegister = all {
    s.wIdle > 0,
    s.cState <= 1,
    s' = { ...s, wIdle: s.wIdle - 1, wReg: s.wReg + 1, waiters: s.waiters + 1 },
  }

  // Waiter performs Dekker re-check before parking on condvar.
  action waiterCheckOrPark = all {
    s.wReg > 0,
    if (s.cState == 2)
      s' = {
        ...s,
        wReg: s.wReg - 1,
        wDone: s.wDone + 1,
        waiters: s.waiters - 1,
        corruptPublish: s.corruptPublish or not(s.valPresent),
      }
    else
      s' = { ...s, wReg: s.wReg - 1, wParked: s.wParked + 1 },
  }

  // Waiter wakes from condvar broadcast.
  action waiterWake = all {
    s.wParked > 0,
    s.cState == 2,
    s.wakeBroadcast,
    s' = {
      ...s,
      wParked: s.wParked - 1,
      wDone: s.wDone + 1,
      waiters: s.waiters - 1,
      corruptPublish: s.corruptPublish or not(s.valPresent),
    },
  }

  // Bug-only witness: parked waiter stranded because publish omitted Dekker broadcast.
  action waiterStrandedWitness = all {
    s.cfgNoWakeOnPublish,
    s.wParked > 0,
    s.cState == 2,
    not(s.wakeBroadcast),
    s' = { ...s, strandedWaiter: true },
  }

  // Barrier reaches count == limit -> monotonic 0 -> 1 (PASSED).
  action barrierPass = all {
    s.bState == 0,
    s' = { ...s, bState: 1 },
  }

  // `barrier-error!`: fixed uses CAS 0 -> 2 (no-op if already 1); buggy unconditionally stores 2.
  action barrierError = all {
    not(s.bErrorAttempted),
    if (s.bState == 0)
      s' = { ...s, bState: 2, bErrorAttempted: true }
    else if (s.cfgBarrierUncondStoreError)
      s' = { ...s, bState: 2, bErrorAttempted: true, barrierSplitBrain: true }
    else
      s' = { ...s, bErrorAttempted: true },
  }

  val allDone = all {
    s.pDone == N_POSTERS,
    s.wDone == N_WAITERS,
    s.rDone == N_RESETTERS,
    s.waiters == 0,
    s.bState >= 1,
    s.bErrorAttempted,
  }

  action step = any {
    posterClaim,
    posterInterruptWhileClaimed,
    posterPublish,
    posterLose,
    resetterOnTerminal,
    resetterOnPendingFixed,
    resetterOnPendingBugStart,
    resetterOnPendingBugClear,
    resetterBugSkipClaimWait,
    waiterFastDone,
    waiterRegister,
    waiterCheckOrPark,
    waiterWake,
    waiterStrandedWitness,
    barrierPass,
    barrierError,
    all { allDone, s' = s },
  }

  val noClaimLivelock = not(s.claimLivelock)
  val noCorruptPublish = not(s.corruptPublish)
  val noBarrierSplitBrain = not(s.barrierSplitBrain)
  val noStrandedWaiter = not(s.strandedWaiter)
  val waiterAccountingExact = s.waiters == s.wReg + s.wParked
  val conservation = all {
    s.pIdle + s.pClaimed + s.pDone == N_POSTERS,
    s.wIdle + s.wReg + s.wParked + s.wDone == N_WAITERS,
    s.rIdle + s.rSawZero + s.rDone == N_RESETTERS,
    s.cState >= 0, s.cState <= 2,
    s.bState >= 0, s.bState <= 2,
  }

  val safe = all {
    noClaimLivelock,
    noCorruptPublish,
    noBarrierSplitBrain,
    noStrandedWaiter,
    waiterAccountingExact,
    conservation,
  }

  temporal progress =
    always(allDone or enabled(step)) and
    weakFair(step, Set(s)).implies(
      eventually(allDone)
    )
}
