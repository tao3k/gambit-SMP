// SPDX-License-Identifier: Apache-2.0 AND LGPL-2.1-or-later
//
// Parameterized Quint/TLC model of Gerbil SMP Zero-RMW Workgroup Parker (`src/std/sync/wg.ss`).
//
// Parameterized by `const N_WORKERS: int` and `const N_TASKS: int` (zero hardcoded cores;
// instantiated across ci4, host GERBIL_BUILD_CORES, and 2x oversubscribed simulation).
//
// Proves:
//   - Zero-RMW steady-state spin safety: workers spinning locally when `sleepers == 0` never
//     write `state[16]`, yet Dekker SeqCst park re-check guarantees zero lost wakeups.
//   - Single-word packed park-state (`spinning`, `sleepers`, `wakingBit`) exact accounting
//     serialized under `wg.mx` during park entry and wakeup signaling.
//   - Cascade wakeup when the last registered spinning worker dequeues with remaining work.
//   - Async worker abort (`thread-terminate!`) wakeup relay (`%wg-spin-leave-and-relay!`) AND
//     `%wg-abort-clear-sleeper!` clearing `SLEEP_UNIT` + `%WG-WAKING-BIT` on abort during `%cv-wait!`.
//   - `wg-wait!` close + broadcast + final queue drain ensures every enqueued task completes.
//   - Weak-fair temporal progress (zero deadlock / livelock).
//
// Negative controls (TLC must falsify `safe`):
//   - `initBug_AbortNoRelay`               : aborted last spinner clears bit without relaying wake.
//   - `initBug_SkipSleepDekkerCheck`       : worker parks without SeqCst queue re-check.
//   - `initBug_CloseNoBroadcast`           : `wg-wait!` sets closed without broadcasting sleepers.
//   - `initBug_SuppressWakeWithoutSpinner` : producer suppresses wakeup even when active == 0.
//   - `initBug_AbortInWaitLeaksWakingBit`  : async abort during %cv-wait! leaks %WG-WAKING-BIT -> strands sleepers.

module wg_zero_rmw_parker {
  const N_WORKERS: int
  const N_TASKS: int

  type State = {
    closed: bool,          // state[0] == 1
    tasksLeft: int,        // producer tasks not yet enqueued
    qLen: int,             // tasks currently in LFQueue
    tasksDone: int,        // completed tasks
    // Worker states (sum == N_WORKERS):
    wLocalSpin: int,       // spinning/polling with spin-box == #f (0 RMW on state[16])
    wRegSpin: int,         // spinning with spin-box == #t (counted in spinning bits)
    wParking: int,         // holds wg.mx inside %wg-park-step!, SLEEP_UNIT incremented, pre-Dekker check (0 or 1)
    wSleeping: int,        // parked on cv (counted in sleepers)
    wWoken: int,           // signaled on cv, waking into non-interruptible %wg-wake-to-spinning-record!
    wDone: int,            // exited cleanly on close or async abort
    aborted: int,          // bounded to <= N_WORKERS - 1 so >= 1 survivor finishes all tasks
    // Packed state[16] fields:
    wakingBit: bool,       // %WG-WAKING-BIT latch
    cvSignals: int,        // pending %cv-signal! tokens
    // Fault witnesses:
    strandedWork: bool,
    strandedOnClose: bool,
    // Fault-injection switches:
    cfgAbortNoRelay: bool,
    cfgSkipSleepDekker: bool,
    cfgCloseNoBroadcast: bool,
    cfgSuppressWakeNoSpinner: bool,
    cfgAbortInWaitLeaksWaking: bool,
  }

  var s: State

  pure def mkState(
    abortNoRelay: bool,
    skipDekker: bool,
    closeNoBcast: bool,
    suppressNoSpin: bool,
    abortLeakWaking: bool
  ): State = {
    closed: false,
    tasksLeft: N_TASKS,
    qLen: 0,
    tasksDone: 0,
    wLocalSpin: N_WORKERS,
    wRegSpin: 0,
    wParking: 0,
    wSleeping: 0,
    wWoken: 0,
    wDone: 0,
    aborted: 0,
    wakingBit: false,
    cvSignals: 0,
    strandedWork: false,
    strandedOnClose: false,
    cfgAbortNoRelay: abortNoRelay,
    cfgSkipSleepDekker: skipDekker,
    cfgCloseNoBroadcast: closeNoBcast,
    cfgSuppressWakeNoSpinner: suppressNoSpin,
    cfgAbortInWaitLeaksWaking: abortLeakWaking,
  }

  action initFixed                          = s' = mkState(false, false, false, false, false)
  action initBug_AbortNoRelay               = s' = mkState(true,  false, false, false, false)
  action initBug_SkipSleepDekkerCheck       = s' = mkState(false, true,  false, false, false)
  action initBug_CloseNoBroadcast           = s' = mkState(false, false, true,  false, false)
  action initBug_SuppressWakeWithoutSpinner = s' = mkState(false, false, false, true,  false)
  action initBug_AbortInWaitLeaksWakingBit  = s' = mkState(false, false, false, false, true)

  pure def sleepers(st: State): int = st.wParking + st.wSleeping + st.wWoken

  // Producer enqueues a task (`wg-add!`) + SeqCst fence + `wg-wake-one!`.
  // Note: `wg-wake-one!` acquires `wg.mx` before setting `%WG-WAKING-BIT`, so it
  // only sets `wakingBit` when `wParking == 0` and an actual sleeper is in `%cv-wait!`.
  action producerAdd = all {
    not(s.closed),
    s.tasksLeft > 0,
    val newQ = s.qLen + 1
    val canWake = (s.wParking == 0 and s.wSleeping > 0 and s.wRegSpin == 0 and not(s.wakingBit))
    if (s.cfgSuppressWakeNoSpinner and canWake and s.wLocalSpin == 0 and s.wWoken == 0 and s.cvSignals == 0)
      s' = {
        ...s,
        tasksLeft: s.tasksLeft - 1,
        qLen: newQ,
        strandedWork: true,
      }
    else if (canWake)
      s' = {
        ...s,
        tasksLeft: s.tasksLeft - 1,
        qLen: newQ,
        wakingBit: true,
        cvSignals: if (s.cvSignals < s.wSleeping) s.cvSignals + 1 else s.cvSignals,
      }
    else
      s' = {
        ...s,
        tasksLeft: s.tasksLeft - 1,
        qLen: newQ,
      },
  }

  // Producer finishes adding tasks and calls `wg-wait!` (`closed = 1` + `%cv-broadcast!` under `wg.mx`).
  action producerClose = all {
    not(s.closed),
    s.tasksLeft == 0,
    s.wParking == 0,
    if (s.cfgCloseNoBroadcast)
      s' = {
        ...s,
        closed: true,
        strandedOnClose: (s.wSleeping > 0 and s.cvSignals == 0),
      }
    else
      s' = {
        ...s,
        closed: true,
        cvSignals: s.wSleeping,
      },
  }

  // Zero-RMW local-spinning worker registers into `spinning` ONLY when sleepers > 0.
  action workerRegisterSpin = all {
    s.wLocalSpin > 0,
    sleepers(s) > 0,
    s' = {
      ...s,
      wLocalSpin: s.wLocalSpin - 1,
      wRegSpin: s.wRegSpin + 1,
    },
  }

  // Local-spinning worker (spin-box == #f) dequeues and executes a task with 0 RMW on state[16].
  action workerLocalDequeue = all {
    s.wLocalSpin > 0,
    s.qLen > 0,
    s' = {
      ...s,
      qLen: s.qLen - 1,
      tasksDone: s.tasksDone + 1,
    },
  }

  // Registered-spinning worker (spin-box == #t) dequeues a task, leaves spinning, and cascades wakeup if last.
  action workerRegDequeue = all {
    s.wRegSpin > 0,
    s.qLen > 0,
    val remQ = s.qLen - 1
    val cascade = (s.wRegSpin == 1 and s.wParking == 0 and s.wSleeping > 0 and remQ > 0 and not(s.wakingBit))
    s' = {
      ...s,
      qLen: remQ,
      tasksDone: s.tasksDone + 1,
      wRegSpin: s.wRegSpin - 1,
      wLocalSpin: s.wLocalSpin + 1,
      wakingBit: if (cascade) true else s.wakingBit,
      cvSignals: if (cascade and s.cvSignals < s.wSleeping) s.cvSignals + 1 else s.cvSignals,
    },
  }

  // Local-spinning worker exhausts spin budget and acquires `wg.mx` to enter `%wg-park-step!`.
  action workerLocalEnterPark = all {
    s.wLocalSpin > 0,
    s.wParking == 0,
    s.qLen == 0,
    not(s.closed),
    s' = {
      ...s,
      wLocalSpin: s.wLocalSpin - 1,
      wParking: 1,
    },
  }

  // Registered-spinning worker exhausts spin budget: leaves spinning and acquires `wg.mx` for `%wg-park-step!`.
  action workerRegEnterPark = all {
    s.wRegSpin > 0,
    s.wParking == 0,
    s.qLen == 0,
    not(s.closed),
    s' = {
      ...s,
      wRegSpin: s.wRegSpin - 1,
      wParking: 1,
    },
  }

  // `%wg-park-step!` Dekker check under `wg.mx`: dequeues if work arrived, exits if closed, else sleeps on cv.
  action workerParkStep = all {
    s.wParking == 1,
    if (s.cfgSkipSleepDekker and s.qLen > 0)
      val stuck = (s.wLocalSpin == 0 and s.wRegSpin == 0 and s.wWoken == 0 and s.cvSignals == 0)
      s' = {
        ...s,
        wParking: 0,
        wSleeping: s.wSleeping + 1,
        strandedWork: s.strandedWork or stuck,
      }
    else if (s.qLen > 0)
      val remQ = s.qLen - 1
      val cascade = (remQ > 0 and s.wSleeping > 0 and s.wRegSpin == 0 and not(s.wakingBit))
      s' = {
        ...s,
        wParking: 0,
        wLocalSpin: s.wLocalSpin + 1,
        qLen: remQ,
        tasksDone: s.tasksDone + 1,
        wakingBit: if (cascade) true else s.wakingBit,
        cvSignals: if (cascade and s.cvSignals < s.wSleeping) s.cvSignals + 1 else s.cvSignals,
      }
    else if (s.closed)
      s' = {
        ...s,
        wParking: 0,
        wDone: s.wDone + 1,
      }
    else
      s' = {
        ...s,
        wParking: 0,
        wSleeping: s.wSleeping + 1,
      },
  }

  // Deliver a pending cv signal/broadcast to a sleeping worker.
  action workerDeliverWake = all {
    s.wSleeping > 0,
    s.cvSignals > 0,
    s' = {
      ...s,
      wSleeping: s.wSleeping - 1,
      wWoken: s.wWoken + 1,
      cvSignals: s.cvSignals - 1,
    },
  }

  // Woken worker runs non-interruptible `%wg-wake-to-spinning-record!` inside `%wg-park-step!`.
  action workerWakeToSpinning = all {
    s.wWoken > 0,
    s' = {
      ...s,
      wWoken: s.wWoken - 1,
      wRegSpin: s.wRegSpin + 1,
      wakingBit: false,
    },
  }

  // Async abort (`thread-terminate!`) of a woken/sleeping worker inside `%cv-wait!`:
  // Fixed (`%wg-abort-clear-sleeper!` + unwind relay): clears SLEEP_UNIT & wakingBit and relays if work remains.
  // Bug (`cfgAbortInWaitLeaksWaking`): leaves wakingBit=true stuck forever -> strands remaining sleepers!
  action workerWokenAbort = all {
    s.wWoken > 0,
    s.aborted < N_WORKERS - 1,
    if (s.cfgAbortInWaitLeaksWaking and s.wakingBit and s.wSleeping > 0)
      s' = {
        ...s,
        wWoken: s.wWoken - 1,
        wDone: s.wDone + 1,
        aborted: s.aborted + 1,
        // wakingBit remains stuck TRUE!
        strandedWork: (s.qLen > 0 and s.wLocalSpin == 0 and s.wRegSpin == 0 and s.wParking == 0 and s.wWoken == 1 and s.cvSignals == 0),
      }
    else
      val relay = (s.wParking == 0 and s.wSleeping > 0 and s.qLen > 0 and s.wRegSpin == 0)
      s' = {
        ...s,
        wWoken: s.wWoken - 1,
        wDone: s.wDone + 1,
        aborted: s.aborted + 1,
        wakingBit: if (relay) true else false,
        cvSignals: if (relay and s.cvSignals < s.wSleeping) s.cvSignals + 1 else s.cvSignals,
      },
  }

  // Async abort (`thread-terminate!`) of a registered-spinning worker:
  // runs `%wg-spin-leave-and-relay!` in `unwind-protect` cleanup!
  action workerRegAbort = all {
    s.wRegSpin > 0,
    s.aborted < N_WORKERS - 1,
    val isLastSpinner = (s.wRegSpin == 1)
    val needRelay = (isLastSpinner and s.wParking == 0 and s.wSleeping > 0 and s.qLen > 0 and not(s.wakingBit))
    if (s.cfgAbortNoRelay and needRelay)
      val stuck = (s.wLocalSpin == 0 and s.wWoken == 0 and s.cvSignals == 0)
      s' = {
        ...s,
        wRegSpin: s.wRegSpin - 1,
        wDone: s.wDone + 1,
        aborted: s.aborted + 1,
        strandedWork: s.strandedWork or stuck,
      }
    else
      s' = {
        ...s,
        wRegSpin: s.wRegSpin - 1,
        wDone: s.wDone + 1,
        aborted: s.aborted + 1,
        wakingBit: if (needRelay) true else s.wakingBit,
        cvSignals: if (needRelay and s.cvSignals < s.wSleeping) s.cvSignals + 1 else s.cvSignals,
      },
  }

  // Worker observes closed == true and empty queue -> exits cleanly.
  action workerExitOnClose = all {
    s.closed,
    s.qLen == 0,
    s.wLocalSpin > 0 or s.wRegSpin > 0,
    if (s.wRegSpin > 0)
      s' = { ...s, wRegSpin: s.wRegSpin - 1, wDone: s.wDone + 1 }
    else
      s' = { ...s, wLocalSpin: s.wLocalSpin - 1, wDone: s.wDone + 1 },
  }

  val allDone = s.closed and s.tasksLeft == 0 and s.qLen == 0 and s.wDone == N_WORKERS

  action step = any {
    producerAdd,
    producerClose,
    workerRegisterSpin,
    workerLocalDequeue,
    workerRegDequeue,
    workerLocalEnterPark,
    workerRegEnterPark,
    workerParkStep,
    workerDeliverWake,
    workerWakeToSpinning,
    workerWokenAbort,
    workerRegAbort,
    workerExitOnClose,
    all { allDone, s' = s },
  }

  val accountingExact = all {
    s.wLocalSpin + s.wRegSpin + s.wParking + s.wSleeping + s.wWoken + s.wDone == N_WORKERS,
    s.tasksLeft + s.qLen + s.tasksDone == N_TASKS,
    s.aborted <= N_WORKERS - 1,
  }

  val noLostWakeup = all {
    not(s.strandedWork),
    not(s.strandedOnClose),
    (s.qLen > 0 and s.wLocalSpin == 0 and s.wRegSpin == 0 and s.wParking == 0 and s.wWoken == 0 and s.wSleeping > 0)
      implies (s.cvSignals > 0),
    (s.closed and s.wSleeping > 0 and s.wParking == 0 and s.wLocalSpin == 0 and s.wRegSpin == 0 and s.wWoken == 0)
      implies (s.cvSignals > 0),
  }

  val safe = all {
    accountingExact,
    noLostWakeup,
  }

  temporal progress =
    always(allDone or enabled(step)) and
    weakFair(step, Set(s)).implies(
      eventually(allDone and s.tasksDone == N_TASKS and s.wSleeping == 0 and s.wRegSpin == 0)
    )
}
