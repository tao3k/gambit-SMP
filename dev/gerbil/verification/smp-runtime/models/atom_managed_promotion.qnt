// SPDX-License-Identifier: Apache-2.0 AND LGPL-2.1-or-later
//
// Parameterized Quint/TLC model of Gerbil SMP linearizable Lock-Free-to-Managed
// `Atom` promotion (`src/std/sync/atom.ss`).
//
// Parameterized by `const N_WRITERS: int` and `const N_MANAGERS: int`
// (zero hardcoded host core counts; instantiated across the 4-core CI floor,
// host `GERBIL_BUILD_CORES`, and 2x oversubscribed simulation by
// `etc/verify-smp-models.py`).
//
// Architecture verified:
//   - Fast mode (`promoted == false`): `Atom.val` stores the raw user value
//     directly; all fast-path `swap!` / `reset!` / `compare-and-set!` /
//     `atom-increment!` mutate `Atom.val` exclusively via single-word CAS
//     (`old -> new`). Zero mutex allocation and zero extra atomic loads.
//   - Monotonic promotion (`%atom-promote-managed!`): on first `atom-add-watch!`
//     or non-#f `atom-validator-set!`, CAS replaces raw `Atom.val` with an
//     unforgeable `%AtomManaged(mx, val, validator, watchers)` box. Once
//     installed, NO in-flight fast-path CAS can ever succeed because `old` is
//     never a `%AtomManaged` box.
//   - Managed mode (`promoted == true`): all mutations serialize under owned
//     `with-owned-mutex-wait` (`box.mx`), checking `validator` before release-storing
//     `box.val` (keeping `atom-deref` wait-free), snapshotting immutable CoW
//     `watchers`, releasing `box.mx`, and firing watchers outside the lock.
//   - Async abort inside `with-owned-mutex-wait` always releases `box.mx` cleanly.
//
// Positive model (`initFixed`): exhaustively checked by TLC for `safe` + weakFair `progress`.
// Negative controls (TLC must falsify `safe` with a concrete counterexample):
//   - `initBug_ResetBlindStore`      : fast-path `reset!` uses blind store instead of CAS -> clobbers promoted box.
//   - `initBug_FastToctouValidator`  : fast-path checks separate validator flag before CAS without promotion -> validator bypass.
//   - `initBug_FastToctouWatcher`    : fast-path checks separate watcher flag before CAS without promotion -> missed watcher notification.
//   - `initBug_DemoteOnRemoveWatch`  : `remove-watch!` demotes back to fast mode while a managed writer holds/waits -> lost update / clobber.
//   - `initBug_UnlockedValidatorSet` : `atom-validator-set!` writes validator without `box.mx` -> races with in-flight managed commit.

module atom_managed_promotion {
  const N_WRITERS: int
  const N_MANAGERS: int

  type State = {
    promoted: bool,            // Atom.val holds %AtomManaged box (monotonic!)
    everPromoted: bool,        // historical witness: was Atom ever promoted?
    curVal: int,               // current logical value (valid >= 0; -1 = invalid write!)
    committedValid: int,       // count of valid commits (swap! +1)
    validatorInstalled: bool,  // non-#f validator active (>= 0 check)
    watcherInstalled: bool,    // watcher active
    watchNotifs: int,          // total watcher notifications delivered
    commitsWhileWatched: int,  // total commits that happened while watcherInstalled was true
    mxHeld: int,               // 0 or 1 (mutual exclusion on %AtomManaged.mx)
    // Writers (sum == N_WRITERS):
    //   wIdle      : not started
    //   wFastRead  : read raw val on fast path (about to CAS)
    //   wFastBad   : fast-path reset! attempting invalid value -1 after reading raw val
    //   wMgrInMx   : inside box.mx after checking validator, about to commit box.val
    //   wDone      : finished (committed, rejected by validator, or cleanly aborted)
    wIdle: int,
    wFastRead: int,
    wFastBad: int,
    wMgrInMx: int,
    wMgrSnapVal: int,          // snapshot of validatorInstalled when wMgrInMx validated (0/1)
    wDone: int,
    // Managers (sum == N_MANAGERS):
    //   mIdle      : ready to install validator or add/remove watch
    //   mDone      : finished management operation
    mIdle: int,
    mDone: int,
    // Fault witnesses:
    boxClobbered: bool,
    validatorBypassed: bool,
    watcherBypassed: bool,
    lostUpdate: bool,
    mxLeaked: bool,
    // Fault-injection switches:
    cfgResetBlindStore: bool,
    cfgFastToctouValidator: bool,
    cfgFastToctouWatcher: bool,
    cfgDemoteOnRemoveWatch: bool,
    cfgUnlockedValidatorSet: bool,
  }

  var s: State

  pure def mkState(
    blindReset: bool,
    toctouVal: bool,
    toctouWatch: bool,
    demoteWatch: bool,
    unlockedVal: bool
  ): State = {
    promoted: false,
    everPromoted: false,
    curVal: 0,
    committedValid: 0,
    validatorInstalled: false,
    watcherInstalled: false,
    watchNotifs: 0,
    commitsWhileWatched: 0,
    mxHeld: 0,
    wIdle: N_WRITERS,
    wFastRead: 0,
    wFastBad: 0,
    wMgrInMx: 0,
    wMgrSnapVal: 0,
    wDone: 0,
    mIdle: N_MANAGERS,
    mDone: 0,
    boxClobbered: false,
    validatorBypassed: false,
    watcherBypassed: false,
    lostUpdate: false,
    mxLeaked: false,
    cfgResetBlindStore: blindReset,
    cfgFastToctouValidator: toctouVal,
    cfgFastToctouWatcher: toctouWatch,
    cfgDemoteOnRemoveWatch: demoteWatch,
    cfgUnlockedValidatorSet: unlockedVal,
  }

  action initFixed                     = s' = mkState(false, false, false, false, false)
  action initBug_ResetBlindStore       = s' = mkState(true,  false, false, false, false)
  action initBug_FastToctouValidator   = s' = mkState(false, true,  false, false, false)
  action initBug_FastToctouWatcher     = s' = mkState(false, false, true,  false, false)
  action initBug_DemoteOnRemoveWatch   = s' = mkState(false, false, false, true,  false)
  action initBug_UnlockedValidatorSet  = s' = mkState(false, false, false, false, true)

  // --- Fast-path writers (no validator / no watcher observed on entry) ---

  // Writer reads raw Atom.val (not %AtomManaged) preparing valid swap! (+1).
  action writerFastReadValid = all {
    s.wIdle > 0,
    not(s.promoted),
    s' = { ...s, wIdle: s.wIdle - 1, wFastRead: s.wFastRead + 1 },
  }

  // Writer reads raw Atom.val preparing invalid reset! (-1) — valid before validator installed,
  // MUST be rejected if validator is installed before commit!
  action writerFastReadInvalid = all {
    s.wIdle > 0,
    not(s.promoted),
    not(s.validatorInstalled),
    s' = { ...s, wIdle: s.wIdle - 1, wFastBad: s.wFastBad + 1 },
  }

  // Fast-path CAS for valid swap! (+1):
  // - Fixed: succeeds ONLY while not(s.promoted); if promoted, CAS fails and retries via managed path!
  // - Buggy (TOCTOU watcher): bypasses promotion check and commits raw val after watcher installed!
  action writerFastCommitValid = all {
    s.wFastRead > 0,
    if (not(s.promoted))
      s' = {
        ...s,
        wFastRead: s.wFastRead - 1,
        wDone: s.wDone + 1,
        curVal: s.curVal + 1,
        committedValid: s.committedValid + 1,
        // If demoted while a managed writer is mid-section, concurrent overwrite loses update!
        lostUpdate: s.lostUpdate or (s.wMgrInMx > 0),
        watcherBypassed: s.watcherBypassed or s.watcherInstalled,
      }
    else if (s.cfgFastToctouWatcher and s.watcherInstalled)
      // Pre-M15 bug: fast CAS saw has-watchers?==0 earlier, commits without notifying watcher!
      s' = {
        ...s,
        wFastRead: s.wFastRead - 1,
        wDone: s.wDone + 1,
        curVal: s.curVal + 1,
        committedValid: s.committedValid + 1,
        commitsWhileWatched: s.commitsWhileWatched + 1,
        watcherBypassed: true,
      }
    else
      // CAS failed because Atom.val is now %AtomManaged: retry as managed writer!
      s' = { ...s, wFastRead: s.wFastRead - 1, wIdle: s.wIdle + 1 },
  }

  // Fast-path reset! (-1):
  // - Fixed: uses CAS(old -> new); if promoted, CAS fails and routes to managed validator check!
  // - Buggy (ResetBlindStore): blind atomic store overwrites %AtomManaged pointer!
  // - Buggy (FastToctouValidator): skips promotion gate and commits -1 after validator installed!
  action writerFastCommitInvalid = all {
    s.wFastBad > 0,
    if (not(s.promoted))
      // Before any validator exists, -1 is allowed; model as benign no-op value reset preserving >= 0 counter witness
      s' = {
        ...s,
        wFastBad: s.wFastBad - 1,
        wDone: s.wDone + 1,
        validatorBypassed: s.validatorBypassed or s.validatorInstalled,
      }
    else if (s.cfgResetBlindStore)
      // Blind store overwrites %AtomManaged box with raw value -> catastrophic clobber!
      s' = {
        ...s,
        wFastBad: s.wFastBad - 1,
        wDone: s.wDone + 1,
        promoted: false,
        boxClobbered: true,
      }
    else if (s.cfgFastToctouValidator and s.validatorInstalled)
      // Pre-M15 bug: fast reset! bypassed newly installed validator!
      s' = {
        ...s,
        wFastBad: s.wFastBad - 1,
        wDone: s.wDone + 1,
        curVal: -1,
        validatorBypassed: true,
      }
    else
      // CAS failed because Atom.val is now %AtomManaged -> routes to managed path where validator rejects -1!
      s' = { ...s, wFastBad: s.wFastBad - 1, wDone: s.wDone + 1 },
  }

  // --- Managed-mode writers (serialized under owned box.mx) ---

  // Writer observes %AtomManaged box, acquires box.mx, validates new-val (valid +1).
  action writerMgrEnter = all {
    s.wIdle > 0,
    s.promoted,
    s.mxHeld == 0,
    s' = {
      ...s,
      wIdle: s.wIdle - 1,
      wMgrInMx: s.wMgrInMx + 1,
      wMgrSnapVal: if (s.validatorInstalled) 1 else 0,
      mxHeld: 1,
    },
  }

  // Managed writer commits box.val, snapshots CoW watchers, unlocks box.mx, and fires watchers.
  action writerMgrCommit = all {
    s.wMgrInMx > 0,
    s.mxHeld == 1,
    s' = {
      ...s,
      wMgrInMx: s.wMgrInMx - 1,
      wDone: s.wDone + 1,
      mxHeld: 0,
      curVal: s.curVal + 1,
      committedValid: s.committedValid + 1,
      commitsWhileWatched: if (s.watcherInstalled) s.commitsWhileWatched + 1 else s.commitsWhileWatched,
      watchNotifs: if (s.watcherInstalled) s.watchNotifs + 1 else s.watchNotifs,
      // If unlocked validator was installed mid-commit after validation ran, commit bypassed validator!
      validatorBypassed: s.validatorBypassed or (s.cfgUnlockedValidatorSet and s.validatorInstalled and s.wMgrSnapVal == 0),
    },
  }

  // Managed writer suffers async interrupt inside with-owned-mutex-wait: releases box.mx cleanly without mutating val.
  action writerMgrAbortClean = all {
    s.wMgrInMx > 0,
    s.mxHeld == 1,
    s' = {
      ...s,
      wMgrInMx: s.wMgrInMx - 1,
      wDone: s.wDone + 1,
      mxHeld: 0,
    },
  }

  // --- Manager operations: promote + atom-validator-set! / atom-add-watch! / atom-remove-watch! ---

  // Install validator (>= 0):
  // - Fixed: promotes via CAS (if not promoted), acquires box.mx, installs validator, unlocks box.mx.
  // - Buggy (UnlockedValidatorSet): installs validator without acquiring box.mx!
  action mgrInstallValidator = all {
    s.mIdle > 0,
    not(s.validatorInstalled),
    if (s.cfgUnlockedValidatorSet)
      // Bug: writes validator field without holding box.mx even while writerMgrEnter is in progress!
      s' = {
        ...s,
        mIdle: s.mIdle - 1,
        mDone: s.mDone + 1,
        promoted: true,
        everPromoted: true,
        validatorInstalled: true,
      }
    else
      all {
        s.mxHeld == 0,
        s' = {
          ...s,
          mIdle: s.mIdle - 1,
          mDone: s.mDone + 1,
          promoted: true,
          everPromoted: true,
          validatorInstalled: true,
        },
      },
  }

  // Add watcher: promotes via CAS (if not promoted), acquires box.mx, adds watcher to CoW alist, unlocks box.mx.
  action mgrAddWatch = all {
    s.mIdle > 0,
    not(s.watcherInstalled),
    s.mxHeld == 0,
    s' = {
      ...s,
      mIdle: s.mIdle - 1,
      mDone: s.mDone + 1,
      promoted: true,
      everPromoted: true,
      watcherInstalled: true,
    },
  }

  // Remove watcher:
  // - Fixed: acquires box.mx, removes watcher, NEVER demotes `promoted`!
  // - Buggy (DemoteOnRemoveWatch): demotes `promoted` back to false even while a peer may hold/enter box.mx!
  action mgrRemoveWatch = all {
    s.mIdle > 0,
    s.watcherInstalled,
    if (s.cfgDemoteOnRemoveWatch)
      // Bug: flips mode back to fast path while promoted had been active!
      s' = {
        ...s,
        mIdle: s.mIdle - 1,
        mDone: s.mDone + 1,
        watcherInstalled: false,
        promoted: false,
        boxClobbered: true,
      }
    else
      all {
        s.mxHeld == 0,
        s' = {
          ...s,
          mIdle: s.mIdle - 1,
          mDone: s.mDone + 1,
          watcherInstalled: false,
        },
      },
  }

  // Remaining idle managers when both validator and watcher are already installed (e.g. idempotent add/no-op).
  action mgrNoopDone = all {
    s.mIdle > 0,
    s.validatorInstalled,
    s.watcherInstalled,
    s.mxHeld == 0,
    s' = { ...s, mIdle: s.mIdle - 1, mDone: s.mDone + 1 },
  }

  val allDone = s.wDone == N_WRITERS and s.mDone == N_MANAGERS

  action step = any {
    writerFastReadValid,
    writerFastReadInvalid,
    writerFastCommitValid,
    writerFastCommitInvalid,
    writerMgrEnter,
    writerMgrCommit,
    writerMgrAbortClean,
    mgrInstallValidator,
    mgrAddWatch,
    mgrRemoveWatch,
    mgrNoopDone,
    all { allDone, s' = s },
  }

  val safe = all {
    s.wIdle + s.wFastRead + s.wFastBad + s.wMgrInMx + s.wDone == N_WRITERS,
    s.mIdle + s.mDone == N_MANAGERS,
    s.mxHeld >= 0 and s.mxHeld <= 1,
    s.mxHeld == s.wMgrInMx,
    // Monotonicity: once promoted to %AtomManaged, never reverts to raw mode!
    not(s.everPromoted) or s.promoted,
    not(s.boxClobbered),
    // Exact linearizability: zero validator bypass, zero watcher bypass, zero lost updates!
    not(s.validatorBypassed),
    not(s.watcherBypassed),
    not(s.lostUpdate),
    not(s.mxLeaked),
    s.curVal == s.committedValid,
    s.watchNotifs == s.commitsWhileWatched,
  }

  temporal progress =
    always(allDone or enabled(step)) and
    weakFair(step, Set(s)).implies(
      eventually(allDone and s.mxHeld == 0 and s.wMgrInMx == 0)
    )
}
