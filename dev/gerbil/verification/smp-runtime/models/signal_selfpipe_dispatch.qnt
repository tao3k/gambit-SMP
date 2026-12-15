// SPDX-License-Identifier: Apache-2.0 AND LGPL-2.1-or-later
//
// Parameterized Quint/TLC model of Gerbil SMP POSIX signal self-pipe coalescing,
// atomic pending counters, and concurrent handler install/remove dispatch
// (`src/std/os/signal-handler.ss`).
//
// Parameterized by `const N_SIGNALS: int` (zero hardcoded host core counts;
// instantiated across ci4, host GERBIL_BUILD_CORES, and 2x sim by
// `etc/verify-smp-models.py`).
//
// Models the exact Linux self-pipe protocol:
//   - Async signal handler (`ffi_signal_dispatch`):
//       1. Atomic increment of `ffi_signal_pending[signo]` (`memory_order_seq_cst`)
//       2. Atomic exchange `ffi_signal_wake_outstanding`: 0 -> 1 (`memory_order_seq_cst`)
//       3. If exchange returned 0, write 1 wake byte to self-pipe (`write(fd, &msg, 1)`).
//   - Scheme dispatcher (`signal-handler-wait`):
//       1. `device-read` drains queued wake bytes from self-pipe; if EAGAIN, parks in
//          `device-wait-input!`.
//       2. `ffi-begin-pending-signal-scan!` resets `ffi_signal_wake_outstanding = 0`
//          (`memory_order_seq_cst`) STRICTLY AFTER draining pipe and STRICTLY BEFORE
//          scanning `ffi_signal_pending`.
//       3. `dispatch-loop` atomically decrements `ffi_signal_pending[signo]` via CAS
//          and dispatches under `mx`-checked handler lookup until all pending counts are 0.
//   - Concurrent `signal-handler-remove!` restores disposition and clears stale
//     `ffi_signal_pending[signo] = 0` under `mx` before allowing re-installation.
//
// Proves:
//   - Zero lost-wakeup deadlock: whenever any pending signal remains and no wake
//     byte is in-flight/buffered, the dispatcher is guaranteed to scan it.
//   - Bounded self-pipe coalescing: at most 2 wake bytes can ever exist across
//     in-flight + buffered states (1 previously drained/in-flight + 1 newly armed).
//   - Zero lost signal increments & zero stale post-removal deliveries.
//   - Weak-fair progress (`eventually(allDone)`).
//
// Negative controls (TLC must falsify `safe`):
//   - `initBug_ClearWakeAfterScan`        : resets `wake_outstanding = 0` AFTER scan
//                                           -> concurrent signal sees wake=1, writes no
//                                           byte -> permanent lost-wakeup deadlock!
//   - `initBug_ClearWakeBeforeDrain`      : resets `wake_outstanding = 0` BEFORE draining
//                                           pipe -> breaks coalescing / unbounded pipe flood!
//   - `initBug_NonAtomicPendingDec`       : non-atomic pending decrement drops a concurrent
//                                           signal increment -> lost signal!
//   - `initBug_RemoveWithoutClearPending` : remove omits `ffi-clear-pending-signal!`
//                                           -> re-added handler receives stale pre-removal signal!

module signal_selfpipe_dispatch {
  const N_SIGNALS: int

  type State = {
    toDeliver: int,
    pending: int,
    stalePending: int,
    wakeOutstanding: bool,
    inFlightWrites: int,
    pipeBytes: int,
    // Dispatcher phase: "wait" | "drained" | "scanning" | "postScanNeedClear"
    dispPhase: str,
    // Signal-handler registration phase: "active" | "removed" | "reinstalled"
    regPhase: str,
    // Non-atomic decrement load snapshot (only used when cfgNonAtomicDec)
    nonAtomicReadSnap: int,
    inNonAtomicDec: bool,
    // Accounting & fault witnesses
    delivered: int,
    clearedOnRemove: int,
    staleDelivered: int,
    lostSignal: bool,
    lostWakeDeadlock: bool,
    pipeFlood: bool,
    // Fault-injection switches
    cfgClearWakeAfterScan: bool,
    cfgClearWakeBeforeDrain: bool,
    cfgNonAtomicDec: bool,
    cfgRemoveNoClearPending: bool,
  }

  var s: State

  pure def mkState(
    clearAfterScan: bool,
    clearBeforeDrain: bool,
    nonAtomicDec: bool,
    removeNoClear: bool
  ): State = {
    toDeliver: N_SIGNALS,
    pending: 0,
    stalePending: 0,
    wakeOutstanding: false,
    inFlightWrites: 0,
    pipeBytes: 0,
    dispPhase: "wait",
    regPhase: "active",
    nonAtomicReadSnap: 0,
    inNonAtomicDec: false,
    delivered: 0,
    clearedOnRemove: 0,
    staleDelivered: 0,
    lostSignal: false,
    lostWakeDeadlock: false,
    pipeFlood: false,
    cfgClearWakeAfterScan: clearAfterScan,
    cfgClearWakeBeforeDrain: clearBeforeDrain,
    cfgNonAtomicDec: nonAtomicDec,
    cfgRemoveNoClearPending: removeNoClear,
  }

  action initFixed                         = s' = mkState(false, false, false, false)
  action initBug_ClearWakeAfterScan        = s' = mkState(true,  false, false, false)
  action initBug_ClearWakeBeforeDrain      = s' = mkState(false, true,  false, false)
  action initBug_NonAtomicPendingDec       = s' = mkState(false, false, true,  false)
  action initBug_RemoveWithoutClearPending = s' = mkState(false, false, false, true)

  // Async POSIX signal arrives on any VP (`ffi_signal_dispatch`):
  // atomically marks pending and exchanges wake_outstanding 0 -> 1.
  action signalArrive = all {
    s.toDeliver > 0,
    s.regPhase != "removed",
    val wonWake = not(s.wakeOutstanding)
    val nextInFlight = if (wonWake) s.inFlightWrites + 1 else s.inFlightWrites
    val flood = (s.pipeBytes + nextInFlight) > 2
    s' = {
      ...s,
      toDeliver: s.toDeliver - 1,
      pending: s.pending + 1,
      wakeOutstanding: true,
      inFlightWrites: nextInFlight,
      pipeFlood: s.pipeFlood or flood,
    },
  }

  // An in-flight `write(fd, &message, 1)` inside `ffi_signal_dispatch` commits to pipe.
  action completePipeWrite = all {
    s.inFlightWrites > 0,
    s' = {
      ...s,
      inFlightWrites: s.inFlightWrites - 1,
      pipeBytes: s.pipeBytes + 1,
    },
  }

  // Buggy path (`cfgClearWakeBeforeDrain`): dispatcher clears wakeOutstanding BEFORE
  // draining the pipe, allowing additional wake bytes to accumulate unboundedly.
  action dispBugClearBeforeDrain = all {
    s.cfgClearWakeBeforeDrain,
    s.dispPhase == "wait",
    s.pipeBytes > 0,
    s.wakeOutstanding,
    s' = { ...s, wakeOutstanding: false },
  }

  // Dispatcher wakes from `device-wait-input!` and drains queued bytes (`device-read`).
  action dispDrainPipe = all {
    s.dispPhase == "wait",
    s.pipeBytes > 0,
    if (s.cfgClearWakeAfterScan)
      // Buggy ordering: enters scan WITHOUT clearing wakeOutstanding first!
      s' = { ...s, pipeBytes: 0, dispPhase: "scanning" }
    else
      s' = { ...s, pipeBytes: 0, dispPhase: "drained" },
  }

  // Fixed ordering: `ffi-begin-pending-signal-scan!` resets `wake_outstanding = 0`
  // strictly AFTER draining pipe and strictly BEFORE scanning `ffi_signal_pending`.
  action dispBeginScan = all {
    s.dispPhase == "drained",
    s' = { ...s, wakeOutstanding: false, dispPhase: "scanning" },
  }

  // Atomic CAS decrement in `ffi_next_pending_signal` + handler dispatch.
  action dispConsumeSignal = all {
    s.dispPhase == "scanning",
    not(s.inNonAtomicDec),
    s.pending > 0,
    if (s.cfgNonAtomicDec)
      // Buggy non-atomic load: snapshots pending before decrementing in a separate step.
      s' = { ...s, inNonAtomicDec: true, nonAtomicReadSnap: s.pending }
    else
      val consumeStale = s.stalePending > 0
      s' = {
        ...s,
        pending: s.pending - 1,
        stalePending: if (consumeStale) s.stalePending - 1 else s.stalePending,
        delivered: s.delivered + 1,
        staleDelivered: if (consumeStale) s.staleDelivered + 1 else s.staleDelivered,
      },
  }

  // Second half of buggy non-atomic decrement: blindly writes `snap - 1`, overwriting
  // any concurrent `signalArrive` increments that occurred after the load!
  action dispCompleteBugNonAtomicDec = all {
    s.inNonAtomicDec,
    val lost = s.pending > s.nonAtomicReadSnap
    s' = {
      ...s,
      inNonAtomicDec: false,
      pending: s.nonAtomicReadSnap - 1,
      delivered: s.delivered + 1,
      lostSignal: s.lostSignal or lost,
    },
  }

  // `ffi_next_pending_signal` returns 0 (or in buggy `cfgClearWakeAfterScan`, finishes
  // scanning its cursor before a concurrent signal arrives and then clears wake flag).
  action dispFinishScan = all {
    s.dispPhase == "scanning",
    not(s.inNonAtomicDec),
    if (s.cfgClearWakeAfterScan)
      all {
        s.pending == 0,
        s' = { ...s, dispPhase: "postScanNeedClear" },
      }
    else
      all {
        s.pending == 0,
        s' = { ...s, dispPhase: "wait" },
      },
  }

  // Buggy path (`cfgClearWakeAfterScan`): clears `wakeOutstanding` AFTER scan already
  // observed 0; if a signal arrived in between (saw wakeOutstanding==true, wrote 0 bytes),
  // dispatcher now returns to "wait" with pending > 0 and pipeBytes == 0 -> DEADLOCK!
  action dispBugClearAfterScan = all {
    s.dispPhase == "postScanNeedClear",
    val deadlocked = (s.pending > 0 and s.pipeBytes == 0 and s.inFlightWrites == 0)
    s' = {
      ...s,
      wakeOutstanding: false,
      dispPhase: "wait",
      lostWakeDeadlock: s.lostWakeDeadlock or deadlocked,
    },
  }

  // Concurrent `signal-handler-remove!` under `mx`:
  // Fixed calls `ffi-clear-pending-signal!` (clearing pending -> 0).
  // Bug (`cfgRemoveNoClearPending`) leaves pending non-zero, turning those pending
  // signals into stale events if a new handler is later installed.
  action removeHandler = all {
    s.regPhase == "active",
    s.dispPhase == "wait",
    if (s.cfgRemoveNoClearPending)
      all {
        s.pending > 0,
        s' = { ...s, regPhase: "removed", stalePending: s.pending },
      }
    else
      s' = {
        ...s,
        regPhase: "removed",
        clearedOnRemove: s.clearedOnRemove + s.pending,
        pending: 0,
      },
  }

  // Re-install a new handler (`signal-handler-add!`) after removal.
  action reinstallHandler = all {
    s.regPhase == "removed",
    s' = { ...s, regPhase: "reinstalled" },
  }

  // Detect quiescence deadlock directly in any "wait" state with stranded pending signals.
  action detectStrandedWait = all {
    s.dispPhase == "wait",
    s.pending > 0,
    s.pipeBytes == 0,
    s.inFlightWrites == 0,
    not(s.lostWakeDeadlock),
    s' = { ...s, lostWakeDeadlock: true },
  }

  val allDone = (
    s.toDeliver == 0
    and s.pending == 0
    and s.inFlightWrites == 0
    and s.pipeBytes == 0
    and s.dispPhase == "wait"
    and not(s.inNonAtomicDec)
    and s.regPhase != "removed"
  )

  action stutter = all {
    allDone,
    s' = s,
  }

  action step = any {
    signalArrive,
    completePipeWrite,
    dispBugClearBeforeDrain,
    dispDrainPipe,
    dispBeginScan,
    dispConsumeSignal,
    dispCompleteBugNonAtomicDec,
    dispFinishScan,
    dispBugClearAfterScan,
    removeHandler,
    reinstallHandler,
    detectStrandedWait,
    stutter,
  }

  val safe = and {
    not(s.lostWakeDeadlock),
    not(s.pipeFlood),
    not(s.lostSignal),
    s.staleDelivered == 0,
    s.pending >= 0,
    s.pipeBytes >= 0,
    s.inFlightWrites >= 0,
    // Exact signal conservation: every fired signal is either pending, delivered, or explicitly cleared on remove
    (N_SIGNALS - s.toDeliver) == (s.pending + s.delivered + s.clearedOnRemove),
  }

  temporal progress =
    always(allDone or enabled(step))
      and weakFair(step, Set(s)).implies(eventually(allDone))
}
