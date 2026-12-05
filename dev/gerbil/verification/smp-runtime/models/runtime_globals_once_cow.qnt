// SPDX-License-Identifier: Apache-2.0 AND LGPL-2.1-or-later
//
// Parameterized Quint/TLC model of Gerbil Runtime Atomic Globals, DCLP Once-Init,
// and CoW `__core` Table Publication (`src/gerbil/runtime/{init,eval,thread,control,loader,system}.ss`).
//
// Parameterized by `const N_THREADS: int` (zero hardcoded cores; instantiated across
// ci4, host GERBIL_BUILD_CORES, and 2x oversubscribed simulation).
//
// Proves:
//   - Atomic DCLP once-init (`gerbil-runtime-init!` / `gerbil-load-expander!`):
//     executes body at most once on success, retries cleanly after transient error,
//     never publishes `initPubFlag` before init completes, and never deadlocks peers.
//   - Wait-free CoW `__core` symbolic-table resolution (`__core-resolve` vs `__core-bind-syntax!`):
//     readers never observe torn in-place table mutations.
//   - Single-snapshot atomic hook reads (`unhandled-actor-exception-hook`, `__bundle-file-matches?`,
//     `__continuation-barrier-hook`): eliminates check-then-call TOCTOU crashes when another
//     thread clears the hook concurrently.
//   - Weak-fair temporal progress (zero deadlock / livelock).
//
// Negative controls (TLC must falsify `safe`):
//   - `initBug_UnprotectedDoubleInit` : unlocked flag check lets two threads run init concurrently.
//   - `initBug_PublishBeforeInitDone` : publishes flag before init body completes -> premature read.
//   - `initBug_InPlaceCoreMutate`     : mutates `__core` in place without CoW clone -> torn read.
//   - `initBug_TornHookToctou`        : double-read check-then-call on hook -> calls #f.

module runtime_globals_once_cow {
  const N_THREADS: int

  type State = {
    // DCLP once-init state (`__init-mx` + `__expander-loaded-cell`):
    initMxHeld: bool,
    initBodyRunning: int,     // threads currently executing init body (must be <= 1)
    initDone: bool,           // init side effects actually complete
    initPubFlag: bool,        // release-published atomic cell == 1
    initExecSuccess: int,     // count of completed init executions (must be <= 1)
    transientFailUsed: bool,  // bounded to 1 transient failure for finite TLC progress
    // CoW `__core` state (`__core-lock` + `__core-cell`):
    coreLockHeld: bool,
    coreMutatingInPlace: bool,
    coreVersion: int,
    coreWritesDone: int,
    // Atomic hook cell (`unhandled-actor-exception-hook-cell` / `__bundle-file-matches?-cell`):
    hookInstalled: bool,
    hookClearedOnce: bool,
    // Thread phases (sum == N_THREADS):
    tIdle: int,
    tCheckedHook: int,        // checked hook non-#f; only reachable in buggy double-read TOCTOU
    tInInitBody: int,
    tReadingCore: int,
    tWritingCore: int,
    tDone: int,
    // Fault witnesses:
    prematureInitObserved: bool,
    tornCoreRead: bool,
    tornHookToctou: bool,
    // Fault-injection switches:
    cfgUnprotectedDoubleInit: bool,
    cfgPublishBeforeInitDone: bool,
    cfgInPlaceCoreMutate: bool,
    cfgTornHookToctou: bool,
  }

  var s: State

  pure def mkState(
    doubleInit: bool,
    earlyPub: bool,
    inPlaceCore: bool,
    hookToctou: bool
  ): State = {
    initMxHeld: false,
    initBodyRunning: 0,
    initDone: false,
    initPubFlag: false,
    initExecSuccess: 0,
    transientFailUsed: false,
    coreLockHeld: false,
    coreMutatingInPlace: false,
    coreVersion: 0,
    coreWritesDone: 0,
    hookInstalled: true,
    hookClearedOnce: false,
    tIdle: N_THREADS,
    tCheckedHook: 0,
    tInInitBody: 0,
    tReadingCore: 0,
    tWritingCore: 0,
    tDone: 0,
    prematureInitObserved: false,
    tornCoreRead: false,
    tornHookToctou: false,
    cfgUnprotectedDoubleInit: doubleInit,
    cfgPublishBeforeInitDone: earlyPub,
    cfgInPlaceCoreMutate: inPlaceCore,
    cfgTornHookToctou: hookToctou,
  }

  action initFixed                     = s' = mkState(false, false, false, false)
  action initBug_UnprotectedDoubleInit = s' = mkState(true,  false, false, false)
  action initBug_PublishBeforeInitDone = s' = mkState(false, true,  false, false)
  action initBug_InPlaceCoreMutate     = s' = mkState(false, false, true,  false)
  action initBug_TornHookToctou        = s' = mkState(false, false, false, true)

  // --- DCLP once-init transitions ---

  // Fast-path acquire-load sees published init flag == 1.
  action initFastPathObserve = all {
    s.tIdle > 0,
    s.initPubFlag,
    s' = {
      ...s,
      tIdle: s.tIdle - 1,
      tDone: s.tDone + 1,
      prematureInitObserved: s.prematureInitObserved or not(s.initDone),
    },
  }

  // Thread enters slow-path init (serialized under __init-mx unless cfgUnprotectedDoubleInit).
  action initEnterBody = all {
    s.tIdle > 0,
    not(s.initPubFlag),
    s.cfgUnprotectedDoubleInit or not(s.initMxHeld),
    s' = {
      ...s,
      tIdle: s.tIdle - 1,
      tInInitBody: s.tInInitBody + 1,
      initMxHeld: if (s.cfgUnprotectedDoubleInit) s.initMxHeld else true,
      initBodyRunning: s.initBodyRunning + 1,
      initPubFlag: if (s.cfgPublishBeforeInitDone) true else s.initPubFlag,
    },
  }

  // Transient exception during init: releases __init-mx WITHOUT setting initPubFlag so peers retry.
  action initTransientFail = all {
    s.tInInitBody > 0,
    not(s.transientFailUsed),
    not(s.initDone),
    s' = {
      ...s,
      tInInitBody: s.tInInitBody - 1,
      tIdle: s.tIdle + 1,
      initBodyRunning: s.initBodyRunning - 1,
      initMxHeld: false,
      transientFailUsed: true,
    },
  }

  // Init completes cleanly and release-publishes initPubFlag = true before releasing __init-mx.
  action initComplete = all {
    s.tInInitBody > 0,
    s' = {
      ...s,
      tInInitBody: s.tInInitBody - 1,
      tDone: s.tDone + 1,
      initBodyRunning: s.initBodyRunning - 1,
      initMxHeld: false,
      initDone: true,
      initPubFlag: true,
      initExecSuccess: s.initExecSuccess + 1,
    },
  }

  // --- CoW `__core` symbolic table transitions ---

  // Writer acquires `__core-lock` to bind syntax (CoW clone vs buggy in-place mutation).
  action coreBindStart = all {
    s.tIdle > 0,
    s.coreWritesDone < 2,
    not(s.coreLockHeld),
    s' = {
      ...s,
      tIdle: s.tIdle - 1,
      tWritingCore: s.tWritingCore + 1,
      coreLockHeld: true,
      coreMutatingInPlace: s.cfgInPlaceCoreMutate,
    },
  }

  // Writer release-publishes new immutable table snapshot and releases `__core-lock`.
  action coreBindFinish = all {
    s.tWritingCore > 0,
    s' = {
      ...s,
      tWritingCore: s.tWritingCore - 1,
      tDone: s.tDone + 1,
      coreLockHeld: false,
      coreMutatingInPlace: false,
      coreVersion: s.coreVersion + 1,
      coreWritesDone: s.coreWritesDone + 1,
    },
  }

  // Wait-free reader (`__core-resolve`) loads published immutable table without holding lock.
  action coreResolveStart = all {
    s.tIdle > 0,
    s' = {
      ...s,
      tIdle: s.tIdle - 1,
      tReadingCore: s.tReadingCore + 1,
      tornCoreRead: s.tornCoreRead or s.coreMutatingInPlace,
    },
  }

  action coreResolveFinish = all {
    s.tReadingCore > 0,
    s' = {
      ...s,
      tReadingCore: s.tReadingCore - 1,
      tDone: s.tDone + 1,
    },
  }

  // --- Atomic hook snapshot vs TOCTOU transitions ---

  // Fixed single atomic snapshot: acquires cell once -> check and invoke use identical local value.
  action hookAtomicSnapshotCall = all {
    s.tIdle > 0,
    not(s.cfgTornHookToctou),
    s' = {
      ...s,
      tIdle: s.tIdle - 1,
      tDone: s.tDone + 1,
    },
  }

  // Buggy double-read step 1: observes hook non-#f in first global read.
  action hookBugCheckFirst = all {
    s.tIdle > 0,
    s.cfgTornHookToctou,
    s.hookInstalled,
    s' = {
      ...s,
      tIdle: s.tIdle - 1,
      tCheckedHook: s.tCheckedHook + 1,
    },
  }

  // Concurrent hook clear (`unhandled-actor-exception-hook-set! #f`).
  action hookClear = all {
    s.hookInstalled,
    not(s.hookClearedOnce),
    s' = {
      ...s,
      hookInstalled: false,
      hookClearedOnce: true,
    },
  }

  // Buggy double-read step 2: re-reads global hook after concurrent clear -> calls #f!
  action hookBugInvokeSecond = all {
    s.tCheckedHook > 0,
    s' = {
      ...s,
      tCheckedHook: s.tCheckedHook - 1,
      tDone: s.tDone + 1,
      tornHookToctou: s.tornHookToctou or not(s.hookInstalled),
    },
  }

  val allDone = s.tDone == N_THREADS

  action step = any {
    initFastPathObserve,
    initEnterBody,
    initTransientFail,
    initComplete,
    coreBindStart,
    coreBindFinish,
    coreResolveStart,
    coreResolveFinish,
    hookAtomicSnapshotCall,
    hookBugCheckFirst,
    hookClear,
    hookBugInvokeSecond,
    all { allDone, s' = s },
  }

  val onceInitSafe = all {
    s.initBodyRunning <= 1,
    s.initExecSuccess <= 1,
    s.initPubFlag implies s.initDone,
    not(s.prematureInitObserved),
  }

  val cowAndHookSafe = all {
    not(s.tornCoreRead),
    not(s.tornHookToctou),
  }

  val accountingExact =
    s.tIdle + s.tCheckedHook + s.tInInitBody + s.tReadingCore + s.tWritingCore + s.tDone == N_THREADS

  val safe = all {
    onceInitSafe,
    cowAndHookSafe,
    accountingExact,
  }

  temporal progress =
    always(allDone or enabled(step)) and
    weakFair(step, Set(s)).implies(
      eventually(allDone and not(s.initMxHeld) and not(s.coreLockHeld))
    )
}
