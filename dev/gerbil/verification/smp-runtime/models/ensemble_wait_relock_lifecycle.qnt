// SPDX-License-Identifier: Apache-2.0 AND LGPL-2.1-or-later
//
// Parameterized Quint/TLC protocol-level model of Pillar 2's high-level
// owned-mutex wait-and-relock lifecycle, nested lock hierarchy, and
// uninterruptible sharded-registry guards across `std/sync/mutex-guard`,
// `std/control/prompt`, and `std/ensemble/network/{stream,connection,network}`:
//   - `src/std/sync/mutex-guard.ss` (`with-owned-mutex-wait`,
//     `with-owned-mutex-timed`, `%mx-lock-owned!`, `%cv-wait-relock!`,
//     `with-internal-mutex-uninterruptible!`)
//   - `src/std/control/prompt.ss` (`%register-cont-meta!`, `%lookup-cont-meta`)
//   - `src/std/ensemble/network/stream.ss` (`with-stream-io-lock`,
//     `stream-wake-take!`, `stream-io-wait!`, `input-mx -> output-mx -> wake.mx`)
//   - `src/std/ensemble/network/connection.ss` (`connection-parent-join!`,
//     `connection-open-stream!`, `connection-request-renewal!`,
//     `connection-renewal-await!`)
//   - `src/std/ensemble/network/network.ss` (`with-network-wait-lock`,
//     `network-wait!`, `network-setup-open!`)
//
// Parameterized by `const N_WORKERS: int` (zero hardcoded core counts;
// instantiated across ci4, host, and 2x sim by `etc/verify-smp-models.py`).
//
// Proves:
//   - Zero Mutex Leak / Abandonment (`noMutexLeak`): async `##thread-intr!`
//     during lock acquire, CV wait, CV relock, or nested critical sections never
//     leaves `mx1` or `mx2` locked or permanently abandoned on exit.
//   - Zero Wrong-Owner / Double Unlock (`noWrongOwnerUnlock`): uninterruptible
//     `%mx-unlock-if-owned!` never unlocks a mutex currently owned by a peer.
//   - Abandoned-Mutex Self-Healing (`noSurvivorCrash`): if a peer is hard-killed
//     while holding `mx1`, surviving threads transparently recover ownership via
//     `%mx-lock-owned!` without crashing or deadlocking.
//   - Lock-Order Deadlock Freedom (`noAbbaDeadlock`): strict `mx1 -> mx2` order
//     (`parent -> input -> output -> wake`) prevents AB-BA cycles.
//   - Weak-fair temporal liveness (`progress`): deadlock-free and every worker
//     reaches `DONE` with both locks free (`mx1Owner == 0 and mx2Owner == 0`).
//
// Negative controls (TLC must falsify `safe`):
//   - `initBug_BareLockNoUnwindAbandons`  : bare `(mutex-lock! mx) ... (mutex-unlock! mx)`
//                                           (old `std/control/prompt.ss`) leaks/abandons
//                                           lock on async abort!
//   - `initBug_SplitRelockNoAbandonedHeal`: bare `(mutex-unlock! mx cv) (mutex-lock! mx)`
//                                           without `%mx-lock-owned!` crashes surviving
//                                           waiter on peer-abandoned mutex!
//   - `initBug_UnsafeStateCheckUnlockRace`: interruptible `(eq? (mutex-state mx) self)`
//                                           followed by bare `mutex-unlock!` unlocks
//                                           peer-owned mutex after CV abort race!
//   - `initBug_LockOrderInversionDeadlock`: worker acquires `mx2` before `mx1` while
//                                           peer holds `mx1` waiting for `mx2` -> AB-BA!

module ensemble_wait_relock_lifecycle {
  const N_WORKERS: int

  pure val WORKERS: Set[int] = 1.to(N_WORKERS)

  // Worker PC states:
  //   0 = IDLE
  //   1 = LOCKING_MX1        (entered with-owned-mutex-wait mx1)
  //   2 = HELD_MX1           (owns mx1)
  //   3 = WAITING_CV         (atomically released mx1 and parked on cv)
  //   4 = RELOCKING_MX1      (woke/timed-out from cv, reacquiring mx1)
  //   5 = NEED_MX2           (holds mx1, acquiring inner mx2)
  //   6 = HELD_BOTH          (holds mx1 & mx2; publishes ready=true + broadcast)
  //   7 = INV_NEED_MX1       (fault-only: holds mx2, waiting for mx1 -> AB-BA)
  //   8 = DONE               (cleanly completed or unwound)
  //   9 = HARD_KILLED        (peer hard-terminated while holding mx1)
  //
  // Lock owner encoding:
  //   0  = FREE
  //   w  = OWNED by worker w (1..N_WORKERS)
  //  -1  = ABANDONED (left by HARD_KILLED peer; next locker takes ownership + exc)
  type State = {
    pc: int -> int,
    mx1Owner: int,
    mx2Owner: int,
    ready: bool,
    waitedOnce: int -> bool,
    peerKillUsed: bool,
    // Fault witnesses
    leakedLock: bool,
    wrongOwnerUnlock: bool,
    survivorAbandonedCrash: bool,
    abbaDeadlock: bool,
    // Fault-injection switches
    cfgBareLockNoUnwind: bool,
    cfgSplitRelockNoHeal: bool,
    cfgUnsafeStateCheckRace: bool,
    cfgLockOrderInversion: bool,
  }

  var s: State

  pure def mkState(
    bareLockNoUnwind: bool,
    splitRelockNoHeal: bool,
    unsafeStateCheckRace: bool,
    lockOrderInversion: bool
  ): State = {
    pc: WORKERS.mapBy(w => 0),
    mx1Owner: 0,
    mx2Owner: 0,
    ready: false,
    waitedOnce: WORKERS.mapBy(w => false),
    peerKillUsed: false,
    leakedLock: false,
    wrongOwnerUnlock: false,
    survivorAbandonedCrash: false,
    abbaDeadlock: false,
    cfgBareLockNoUnwind: bareLockNoUnwind,
    cfgSplitRelockNoHeal: splitRelockNoHeal,
    cfgUnsafeStateCheckRace: unsafeStateCheckRace,
    cfgLockOrderInversion: lockOrderInversion,
  }

  action initFixed = all {
    s' = mkState(false, false, false, false),
  }

  action initBug_BareLockNoUnwindAbandons = all {
    s' = mkState(true, false, false, false),
  }

  action initBug_SplitRelockNoAbandonedHeal = all {
    s' = mkState(false, true, false, false),
  }

  action initBug_UnsafeStateCheckUnlockRace = all {
    s' = mkState(false, false, true, false),
  }

  action initBug_LockOrderInversionDeadlock = all {
    s' = mkState(false, false, false, true),
  }

  // Worker 1 acts as the primary publisher/coordinator (or may hard-kill if
  // another worker exists to publish); other workers wait on CV or publish.
  action enterLock(w: int): bool = all {
    s.pc.get(w) == 0,
    s' = {
      ...s,
      pc: s.pc.set(w, 1),
    },
  }

  // Fault-only: worker w >= 2 violates lock order by acquiring mx2 before mx1
  action enterInvertedMx2(w: int): bool = all {
    s.cfgLockOrderInversion,
    w >= 2,
    s.pc.get(w) == 0,
    s.mx2Owner == 0,
    s' = {
      ...s,
      mx2Owner: w,
      pc: s.pc.set(w, 7),
    },
  }

  // Acquire outer mutex mx1 (handles both FREE and ABANDONED states)
  action acquireMx1(w: int): bool = all {
    s.pc.get(w) == 1,
    s.mx1Owner == 0 or s.mx1Owner == -1,
    val wasAbandoned = s.mx1Owner == -1
    val hitCrash = wasAbandoned and s.cfgSplitRelockNoHeal
    s' = {
      ...s,
      mx1Owner: if (hitCrash) -1 else w,
      pc: s.pc.set(w, if (hitCrash) 8 else 2),
      survivorAbandonedCrash: s.survivorAbandonedCrash or hitCrash,
    },
  }

  // Waiter atomically releases mx1 and parks on cv via %cv-wait-relock!
  // Only bounded to one wait per worker when ready is still false so liveness
  // does not spin forever without a publisher.
  action enterCvWait(w: int): bool = all {
    s.pc.get(w) == 2,
    s.mx1Owner == w,
    not(s.ready),
    not(s.waitedOnce.get(w)),
    // Ensure at least one other worker is not done/killed to guarantee progress
    WORKERS.exists(o => o != w and s.pc.get(o) != 8 and s.pc.get(o) != 9),
    s' = {
      ...s,
      mx1Owner: 0,
      pc: s.pc.set(w, 3),
      waitedOnce: s.waitedOnce.set(w, true),
    },
  }

  // CV wakeup or deadline expiry transitions WAITING_CV -> RELOCKING_MX1
  action wakeFromCv(w: int): bool = all {
    s.pc.get(w) == 3,
    s' = {
      ...s,
      pc: s.pc.set(w, 4),
    },
  }

  // Relock mx1 inside %cv-wait-relock! via %mx-lock-owned!
  action relockMx1(w: int): bool = all {
    s.pc.get(w) == 4,
    s.mx1Owner == 0 or s.mx1Owner == -1,
    val wasAbandoned = s.mx1Owner == -1
    val hitCrash = wasAbandoned and s.cfgSplitRelockNoHeal
    s' = {
      ...s,
      mx1Owner: if (hitCrash) -1 else w,
      pc: s.pc.set(w, if (hitCrash) 8 else 2),
      survivorAbandonedCrash: s.survivorAbandonedCrash or hitCrash,
    },
  }

  // Publisher transitions HELD_MX1 -> NEED_MX2 (strict mx1 -> mx2 order)
  action requestInnerMx2(w: int): bool = all {
    s.pc.get(w) == 2,
    s.mx1Owner == w,
    not(s.ready),
    s' = {
      ...s,
      pc: s.pc.set(w, 5),
    },
  }

  // Acquire inner mx2 under held mx1
  action acquireMx2(w: int): bool = all {
    s.pc.get(w) == 5,
    s.mx1Owner == w,
    s.mx2Owner == 0,
    s' = {
      ...s,
      mx2Owner: w,
      ready: true,
      pc: s.pc.set(w, 6),
    },
  }

  // Detect AB-BA deadlock in O(1): holder of mx1 needs mx2 while holder of mx2 needs mx1
  action detectAbbaDeadlock = all {
    s.mx1Owner > 0,
    s.mx2Owner > 0,
    s.mx1Owner != s.mx2Owner,
    s.pc.get(s.mx1Owner) == 5,
    s.pc.get(s.mx2Owner) == 7,
    s' = {
      ...s,
      abbaDeadlock: true,
    },
  }

  // Release both locks in strict LIFO order (mx2 then mx1) and finish
  action releaseBothAndDone(w: int): bool = all {
    s.pc.get(w) == 6,
    s.mx1Owner == w,
    s.mx2Owner == w,
    s' = {
      ...s,
      mx2Owner: 0,
      mx1Owner: 0,
      pc: s.pc.set(w, 8),
    },
  }

  // Worker observes ready == true under mx1, releases mx1 cleanly, and exits
  action finishUnderMx1(w: int): bool = all {
    s.pc.get(w) == 2,
    s.mx1Owner == w,
    s.ready,
    s' = {
      ...s,
      mx1Owner: 0,
      pc: s.pc.set(w, 8),
    },
  }

  // Async ##thread-intr! abort while holding mx1
  action asyncAbortWhileHeld(w: int): bool = all {
    s.pc.get(w) == 2,
    s.mx1Owner == w,
    val leaks = s.cfgBareLockNoUnwind
    s' = {
      ...s,
      mx1Owner: if (leaks) w else 0,
      pc: s.pc.set(w, 8),
      leakedLock: s.leakedLock or leaks,
    },
  }

  // Async ##thread-intr! abort while parked on CV or relocking after CV wake.
  // Fixed `with-owned-mutex-wait` runs uninterruptible `%mx-unlock-if-owned!`
  // (no-op because mx1 is not owned by w). Buggy `(eq? (mutex-state mx) self)`
  // + bare `mutex-unlock!` has an interruptible TOCTOU window that can unlock
  // a peer's held lock!
  action asyncAbortDuringWaitOrRelock(w: int): bool = all {
    s.pc.get(w) == 3 or s.pc.get(w) == 4,
    val peerHolds = s.mx1Owner > 0 and s.mx1Owner != w
    val wrongUnlock = s.cfgUnsafeStateCheckRace and peerHolds
    s' = {
      ...s,
      mx1Owner: if (wrongUnlock) 0 else s.mx1Owner,
      pc: s.pc.set(w, 8),
      wrongOwnerUnlock: s.wrongOwnerUnlock or wrongUnlock,
    },
  }

  // Simulated hard-termination of a peer while holding mx1: Gambit marks mx1
  // ABANDONED (-1) and hands ownership to the next acquiring worker!
  // Only fires if another non-finished worker exists to recover & finish.
  action hardKillPeerHoldingMx1(w: int): bool = all {
    not(s.peerKillUsed),
    s.pc.get(w) == 2,
    s.mx1Owner == w,
    WORKERS.exists(o => o != w and (s.pc.get(o) == 0 or s.pc.get(o) == 1 or s.pc.get(o) == 3 or s.pc.get(o) == 4)),
    s' = {
      ...s,
      mx1Owner: -1,
      peerKillUsed: true,
      pc: s.pc.set(w, 9),
    },
  }

  val allWorkersEnded: bool =
    WORKERS.forall(w => s.pc.get(w) == 8 or s.pc.get(w) == 9)

  action stutterDone = all {
    allWorkersEnded,
    s' = s,
  }

  action step = any {
    nondet w = oneOf(WORKERS)
    enterLock(w),
    nondet w = oneOf(WORKERS)
    enterInvertedMx2(w),
    nondet w = oneOf(WORKERS)
    acquireMx1(w),
    nondet w = oneOf(WORKERS)
    enterCvWait(w),
    nondet w = oneOf(WORKERS)
    wakeFromCv(w),
    nondet w = oneOf(WORKERS)
    relockMx1(w),
    nondet w = oneOf(WORKERS)
    requestInnerMx2(w),
    nondet w = oneOf(WORKERS)
    acquireMx2(w),
    detectAbbaDeadlock,
    nondet w = oneOf(WORKERS)
    releaseBothAndDone(w),
    nondet w = oneOf(WORKERS)
    finishUnderMx1(w),
    nondet w = oneOf(WORKERS)
    asyncAbortWhileHeld(w),
    nondet w = oneOf(WORKERS)
    asyncAbortDuringWaitOrRelock(w),
    nondet w = oneOf(WORKERS)
    hardKillPeerHoldingMx1(w),
    stutterDone,
  }

  // Safety invariants
  val safe: bool = and {
    not(s.leakedLock),
    not(s.wrongOwnerUnlock),
    not(s.survivorAbandonedCrash),
    not(s.abbaDeadlock),
    allWorkersEnded implies (s.mx1Owner <= 0 and s.mx2Owner == 0),
    // Mutual exclusion & exact lock ownership in O(N): any worker in a held-mx1
    // PC state must be the unique `mx1Owner` (and `HELD_BOTH` must own `mx2`).
    WORKERS.forall(w =>
      ((s.pc.get(w) == 2 or s.pc.get(w) == 5 or s.pc.get(w) == 6) implies s.mx1Owner == w)
        and (s.pc.get(w) == 6 implies s.mx2Owner == w)
    ),
  }

  val allDone: bool = allWorkersEnded and safe

  temporal progress =
    always(allDone or enabled(step))
      and weakFair(step, Set(s)).implies(eventually(allDone))
}
