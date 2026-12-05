// SPDX-License-Identifier: Apache-2.0 AND LGPL-2.1-or-later
//
// Parameterized Quint/TLC model of Gerbil SMP LogRotate lifecycle serialization,
// crash self-clear unwind-protect, and identity-compressor safety
// (`src/std/log/rotate.ss`).
//
// Parameterized by `const N_LOGGERS: int` and `const N_CONTROLLERS: int`
// (instantiated by `verify-smp-models.py`).
//
// Proves:
//   - At most one background rotation thread is ever alive (`bgAlive <= 1`).
//   - `stop!` holds `self.mx` across `!STOP!` signaling and `thread-join!`,
//     preventing concurrent `start!` from launching an overlapping rotation worker.
//   - `{__background}` `unwind-protect` always clears `thread-box` on normal exit
//     or exception crash, so `boxSet <=> (bgAlive > 0)` is an inductive invariant.
//   - Identity compressor (`compressed-file == next-file`) never deletes the
//     active rotated log file.
//   - Weak-fair temporal progress: all loggers and controllers finish cleanly
//     with zero leaked background threads (`bgAlive == 0` and `not(boxSet)`).
//
// Negative controls (TLC must falsify `safe`):
//   - `initBug_UnlockedStopStart`       : `stop!` releases `self.mx` before `thread-join!`.
//   - `initBug_NoSelfClearOnCrash`      : crashed background worker leaves stale `thread-box`.
//   - `initBug_IdentityCompressorDelete`: unconditionally deletes rotated file when compressor returns same path.
//   - `initBug_SkipJoinOnStop`          : `stop!` clears box and returns without `thread-join!`.
//   - `initBug_ClearBoxBeforeStop`      : `stop!` clears `thread-box` unlocked before sending `!STOP!`.

module log_rotate_lifecycle {
  const N_LOGGERS: int
  const N_CONTROLLERS: int

  type State = {
    mxHeld: bool,
    boxSet: bool,
    bgAlive: int,
    bgStopping: int,
    bgCrashed: bool,
    // Controllers (sum == N_CONTROLLERS)
    ctrlIdle: int,
    ctrlSentStop: int,
    ctrlDone: int,
    // Loggers (sum == N_LOGGERS)
    logIdle: int,
    logDone: int,
    // Fault latches
    deletedActiveFile: bool,
    // Fault-injection config
    cfgUnlockedStopStart: bool,
    cfgNoSelfClearOnCrash: bool,
    cfgIdentityCompressorDelete: bool,
    cfgSkipJoinOnStop: bool,
    cfgClearBoxBeforeStop: bool,
  }

  var s: State

  pure def mkState(
    unlockedStopStart: bool,
    noSelfClearOnCrash: bool,
    identityCompressorDelete: bool,
    skipJoinOnStop: bool,
    clearBoxBeforeStop: bool
  ): State = {
    mxHeld: false,
    boxSet: false,
    bgAlive: 0,
    bgStopping: 0,
    bgCrashed: false,
    ctrlIdle: N_CONTROLLERS,
    ctrlSentStop: 0,
    ctrlDone: 0,
    logIdle: N_LOGGERS,
    logDone: 0,
    deletedActiveFile: false,
    cfgUnlockedStopStart: unlockedStopStart,
    cfgNoSelfClearOnCrash: noSelfClearOnCrash,
    cfgIdentityCompressorDelete: identityCompressorDelete,
    cfgSkipJoinOnStop: skipJoinOnStop,
    cfgClearBoxBeforeStop: clearBoxBeforeStop,
  }

  action initFixed                        = s' = mkState(false, false, false, false, false)
  action initBug_UnlockedStopStart        = s' = mkState(true,  false, false, false, false)
  action initBug_NoSelfClearOnCrash       = s' = mkState(false, true,  false, false, false)
  action initBug_IdentityCompressorDelete = s' = mkState(false, false, true,  false, false)
  action initBug_SkipJoinOnStop           = s' = mkState(false, false, false, true,  false)
  action initBug_ClearBoxBeforeStop       = s' = mkState(false, false, false, false, true)

  // Controller calls `start!` under `self.mx`: spawns background worker if `thread-box[0]` is #f.
  action ctrlStart = all {
    s.ctrlIdle > 0,
    not(s.mxHeld),
    if (s.boxSet)
      s' = { ...s, ctrlIdle: s.ctrlIdle - 1, ctrlDone: s.ctrlDone + 1 }
    else
      s' = {
        ...s,
        boxSet: true,
        bgAlive: s.bgAlive + 1,
        ctrlIdle: s.ctrlIdle - 1,
        ctrlDone: s.ctrlDone + 1,
      },
  }

  // Controller calls `stop!` when `thread-box[0]` is set.
  action ctrlStopBegin = all {
    s.ctrlIdle > 0,
    not(s.mxHeld),
    s.boxSet,
    s.bgAlive > s.bgStopping,
    if (s.cfgSkipJoinOnStop)
      // Bug: sends !STOP!, clears thread-box, and returns immediately without joining.
      s' = {
        ...s,
        boxSet: false,
        bgStopping: s.bgStopping + 1,
        ctrlIdle: s.ctrlIdle - 1,
        ctrlDone: s.ctrlDone + 1,
      }
    else if (s.cfgUnlockedStopStart or s.cfgClearBoxBeforeStop)
      // Bug: clears thread-box and drops mutex before `thread-join!` completes.
      s' = {
        ...s,
        mxHeld: false,
        boxSet: false,
        bgStopping: s.bgStopping + 1,
        ctrlIdle: s.ctrlIdle - 1,
        ctrlSentStop: s.ctrlSentStop + 1,
      }
    else
      // Fixed: holds `self.mx` across `!STOP!` and `thread-join!`.
      s' = {
        ...s,
        mxHeld: true,
        bgStopping: s.bgStopping + 1,
        ctrlIdle: s.ctrlIdle - 1,
        ctrlSentStop: s.ctrlSentStop + 1,
      },
  }

  // Controller calls `stop!` when no background worker is registered.
  action ctrlStopNoop = all {
    s.ctrlIdle > 0,
    not(s.mxHeld),
    not(s.boxSet),
    s' = { ...s, ctrlIdle: s.ctrlIdle - 1, ctrlDone: s.ctrlDone + 1 },
  }

  // Background worker receives `!STOP!`, finishes draining, and self-clears `thread-box` in `unwind-protect`.
  action bgExitOnStop = all {
    s.bgAlive > 0,
    s.bgStopping > 0,
    s' = {
      ...s,
      bgAlive: s.bgAlive - 1,
      bgStopping: s.bgStopping - 1,
      boxSet: if (s.bgAlive == 1) false else s.boxSet,
    },
  }

  // Background worker encounters an unhandled I/O error and exits via `unwind-protect`.
  action bgCrashExit = all {
    s.bgAlive > 0,
    s.bgStopping == 0,
    not(s.bgCrashed),
    s' = {
      ...s,
      bgAlive: s.bgAlive - 1,
      bgCrashed: true,
      boxSet: if (s.cfgNoSelfClearOnCrash) s.boxSet else (if (s.bgAlive == 1) false else s.boxSet),
    },
  }

  // `stop!` completes `thread-join!` once the stopped worker has exited and releases `self.mx`.
  action ctrlStopFinishJoin = all {
    s.ctrlSentStop > 0,
    s.bgAlive == 0,
    s' = {
      ...s,
      mxHeld: false,
      boxSet: false,
      ctrlSentStop: s.ctrlSentStop - 1,
      ctrlDone: s.ctrlDone + 1,
    },
  }

  // Logger writes a record; if rotation fires with an identity compressor,
  // fixed code checks `(not (equal? compressed-file next-file))` before `delete-file`.
  action loggerEmitAndRotate = all {
    s.logIdle > 0,
    s' = {
      ...s,
      logIdle: s.logIdle - 1,
      logDone: s.logDone + 1,
      deletedActiveFile: s.deletedActiveFile or (s.bgAlive > 0 and s.cfgIdentityCompressorDelete),
    },
  }

  // Final orderly daemon shutdown after all controllers and loggers finish.
  action finalShutdown = all {
    s.ctrlIdle == 0,
    s.ctrlSentStop == 0,
    s.logIdle == 0,
    not(s.mxHeld),
    s.bgAlive > s.bgStopping,
    s' = { ...s, bgStopping: s.bgStopping + 1 },
  }

  val allDone = all {
    s.ctrlDone == N_CONTROLLERS,
    s.logDone == N_LOGGERS,
    s.bgAlive == 0,
    not(s.mxHeld),
  }

  action step = any {
    ctrlStart,
    ctrlStopBegin,
    ctrlStopNoop,
    bgExitOnStop,
    bgCrashExit,
    ctrlStopFinishJoin,
    loggerEmitAndRotate,
    finalShutdown,
    all { allDone, s' = s },
  }

  val atMostOneBgThread = s.bgAlive <= 1
  val boxMatchesLiveness = s.boxSet == (s.bgAlive > 0)
  val noIdentityFileDelete = not(s.deletedActiveFile)
  val conservation = all {
    s.ctrlIdle + s.ctrlSentStop + s.ctrlDone == N_CONTROLLERS,
    s.logIdle + s.logDone == N_LOGGERS,
    s.bgAlive >= 0,
    s.bgStopping >= 0,
    s.bgStopping <= s.bgAlive,
  }

  val safe = all {
    atMostOneBgThread,
    boxMatchesLiveness,
    noIdentityFileDelete,
    conservation,
  }

  temporal progress =
    always(allDone or enabled(step)) and
    weakFair(step, Set(s)).implies(
      eventually(allDone and not(s.boxSet))
    )
}
