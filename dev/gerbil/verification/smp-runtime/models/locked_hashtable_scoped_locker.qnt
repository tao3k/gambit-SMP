// SPDX-License-Identifier: Apache-2.0 AND LGPL-2.1-or-later
//
// Parameterized Quint/TLC model of Gerbil `locked-hash-table` Scoped Locker
// (`Locker::with-read-lock` / `Locker::with-write-lock` for RWLock/SpinLock)
// and `held`-guarded `dynamic-wind` fallback (`src/gerbil/runtime/hash.ss`,
// `src/std/sync/rwlock.ss`, `src/std/sync/spinlock.ss`).
//
// Parameterized by `const N_READERS: int` and `const N_WRITERS: int`
// (zero hardcoded host core counts; instantiated across ci4, host
// GERBIL_BUILD_CORES, and 2x sim by `etc/verify-smp-models.py`).
//
// Proves:
//   - Reader-writer mutual exclusion: no writer executes concurrently with any
//     reader or another writer (`activeWriters <= 1`, `activeReaders == 0` when
//     `activeWriters == 1`).
//   - Zero torn hash-table reads: readers observe hash-table state only while
//     holding read exclusion (`not(tornHashRead)`).
//   - Zero lock leaks under async `##thread-intr!` during contended acquisition
//     or hash operation unwind (`not(lockLeaked)`, `allDone => activeReaders == 0
//     and activeWriters == 0`).
//   - Zero double-unlocks on unwind (`not(doubleUnlock)`, `activeReaders >= 0`).
//   - Weak-fair completion of all readers and writers (`eventually(allDone)`).
//
// Negative controls (TLC must falsify `safe`):
//   - `initBug_DynamicWindBeforeInterruptLeaksLock`: legacy unscoped `dynamic-wind`
//     acquires RWLock in `before` thunk and is interrupted before frame push -> lock leak!
//   - `initBug_DoubleUnlockOnUnwind`: unwind handler unlocks twice without clearing
//     `held-box` -> negative reader count / double unlock!
//   - `initBug_ReadWithoutLockTornHash`: reader probes hash table without read lock
//     while writer mutates -> torn hash read!
//   - `initBug_WriterNoExclusion`: writer enters critical section while reader active
//     -> mutual exclusion violation!

module locked_hashtable_scoped_locker {
  const N_READERS: int
  const N_WRITERS: int

  type State = {
    // Lock state (RWLock/SpinLock/guarded Locker)
    activeReaders: int,
    activeWriters: int,
    // Reader states (sum == N_READERS)
    rIdle: int,
    rAcquiring: int,        // inside begin-lock / contended wait before frame push
    rHolding: int,          // holding read lock, probing hash table
    rDone: int,
    // Writer states (sum == N_WRITERS)
    wIdle: int,
    wAcquiring: int,        // inside begin-lock / contended wait before frame push
    wHolding: int,          // holding write lock, mutating hash table
    wDone: int,
    // Fault witnesses
    lockLeaked: bool,
    doubleUnlock: bool,
    tornHashRead: bool,
    mutExViolation: bool,
    // Fault-injection switches
    cfgUnscopedDynamicWindLeak: bool,
    cfgDoubleUnlock: bool,
    cfgUnlockedRead: bool,
    cfgWriterNoExcl: bool,
  }

  var s: State

  pure def mkState(
    unscopedLeak: bool,
    dblUnlock: bool,
    unlockedRead: bool,
    writerNoExcl: bool
  ): State = {
    activeReaders: 0,
    activeWriters: 0,
    rIdle: N_READERS,
    rAcquiring: 0,
    rHolding: 0,
    rDone: 0,
    wIdle: N_WRITERS,
    wAcquiring: 0,
    wHolding: 0,
    wDone: 0,
    lockLeaked: false,
    doubleUnlock: false,
    tornHashRead: false,
    mutExViolation: false,
    cfgUnscopedDynamicWindLeak: unscopedLeak,
    cfgDoubleUnlock: dblUnlock,
    cfgUnlockedRead: unlockedRead,
    cfgWriterNoExcl: writerNoExcl,
  }

  action initFixed                                   = s' = mkState(false, false, false, false)
  action initBug_DynamicWindBeforeInterruptLeaksLock = s' = mkState(true,  false, false, false)
  action initBug_DoubleUnlockOnUnwind                = s' = mkState(false, true,  false, false)
  action initBug_ReadWithoutLockTornHash             = s' = mkState(false, false, true,  false)
  action initBug_WriterNoExclusion                   = s' = mkState(false, false, false, true)

  // Reader starts acquiring read lock (installs held-box exception handler first).
  action readerStartAcquire = all {
    s.rIdle > 0,
    s' = {
      ...s,
      rIdle: s.rIdle - 1,
      rAcquiring: s.rAcquiring + 1,
    },
  }

  // Reader completes read-lock acquisition (blocked if a writer holds write lock).
  action readerAcquireOk = all {
    s.rAcquiring > 0,
    s.activeWriters == 0,
    s' = {
      ...s,
      rAcquiring: s.rAcquiring - 1,
      rHolding: s.rHolding + 1,
      activeReaders: s.activeReaders + 1,
    },
  }

  // Async `##thread-intr!` fires during reader acquisition:
  // - Fixed scoped/held-box path: handler checks `held-box` and releases if acquired,
  //   leaving zero leaked reader count.
  // - Bug (`cfgUnscopedDynamicWindLeak`): legacy `dynamic-wind` `before` thunk acquired
  //   the RWLock and was interrupted before pushing the wind frame -> `activeReaders`
  //   stays permanently incremented (`lockLeaked = true`)!
  action readerAbortDuringAcquire = all {
    s.rAcquiring > 0,
    if (s.cfgUnscopedDynamicWindLeak and s.activeWriters == 0)
      s' = {
        ...s,
        rAcquiring: s.rAcquiring - 1,
        rDone: s.rDone + 1,
        activeReaders: s.activeReaders + 1,
        lockLeaked: true,
      }
    else
      s' = {
        ...s,
        rAcquiring: s.rAcquiring - 1,
        rDone: s.rDone + 1,
      },
  }

  // Reader finishes hash-table read normally or via exception unwind (releasing exactly once).
  action readerRelease = all {
    s.rHolding > 0,
    if (s.cfgDoubleUnlock)
      s' = {
        ...s,
        rHolding: s.rHolding - 1,
        rDone: s.rDone + 1,
        activeReaders: s.activeReaders - 2,
        doubleUnlock: true,
      }
    else
      s' = {
        ...s,
        rHolding: s.rHolding - 1,
        rDone: s.rDone + 1,
        activeReaders: s.activeReaders - 1,
      },
  }

  // Buggy unlocked read (ONLY under cfgUnlockedRead): probes hash table without lock.
  action readerBugUnlockedRead = all {
    s.cfgUnlockedRead,
    s.rIdle > 0,
    val torn = s.activeWriters > 0
    s' = {
      ...s,
      rIdle: s.rIdle - 1,
      rDone: s.rDone + 1,
      tornHashRead: s.tornHashRead or torn,
    },
  }

  // Writer starts acquiring write lock.
  action writerStartAcquire = all {
    s.wIdle > 0,
    s' = {
      ...s,
      wIdle: s.wIdle - 1,
      wAcquiring: s.wAcquiring + 1,
    },
  }

  // Writer acquires exclusive write lock.
  action writerAcquireOk = all {
    s.wAcquiring > 0,
    s.activeWriters == 0,
    (s.cfgWriterNoExcl or s.activeReaders == 0),
    val badExcl = s.activeReaders > 0
    s' = {
      ...s,
      wAcquiring: s.wAcquiring - 1,
      wHolding: s.wHolding + 1,
      activeWriters: s.activeWriters + 1,
      mutExViolation: s.mutExViolation or badExcl,
    },
  }

  // Async `##thread-intr!` during writer acquisition.
  action writerAbortDuringAcquire = all {
    s.wAcquiring > 0,
    if (s.cfgUnscopedDynamicWindLeak and s.activeWriters == 0 and s.activeReaders == 0)
      s' = {
        ...s,
        wAcquiring: s.wAcquiring - 1,
        wDone: s.wDone + 1,
        activeWriters: s.activeWriters + 1,
        lockLeaked: true,
      }
    else
      s' = {
        ...s,
        wAcquiring: s.wAcquiring - 1,
        wDone: s.wDone + 1,
      },
  }

  // Writer finishes hash-table mutation normally or via unwind (releasing exactly once).
  action writerRelease = all {
    s.wHolding > 0,
    if (s.cfgDoubleUnlock)
      s' = {
        ...s,
        wHolding: s.wHolding - 1,
        wDone: s.wDone + 1,
        activeWriters: s.activeWriters - 2,
        doubleUnlock: true,
      }
    else
      s' = {
        ...s,
        wHolding: s.wHolding - 1,
        wDone: s.wDone + 1,
        activeWriters: s.activeWriters - 1,
      },
  }

  val allDone = (
    s.rDone == N_READERS
    and s.wDone == N_WRITERS
    and s.activeReaders == 0
    and s.activeWriters == 0
  )

  action stutter = all {
    allDone,
    s' = s,
  }

  action step = any {
    readerStartAcquire,
    readerAcquireOk,
    readerAbortDuringAcquire,
    readerRelease,
    readerBugUnlockedRead,
    writerStartAcquire,
    writerAcquireOk,
    writerAbortDuringAcquire,
    writerRelease,
    stutter,
  }

  val safe = and {
    not(s.lockLeaked),
    not(s.doubleUnlock),
    not(s.tornHashRead),
    not(s.mutExViolation),
    s.activeReaders >= 0,
    s.activeWriters >= 0,
    s.activeWriters <= 1,
    not(s.activeWriters > 0 and s.activeReaders > 0),
    s.activeReaders == s.rHolding,
    s.activeWriters == s.wHolding,
    (s.rIdle + s.rAcquiring + s.rHolding + s.rDone) == N_READERS,
    (s.wIdle + s.wAcquiring + s.wHolding + s.wDone) == N_WRITERS,
  }

  temporal progress =
    always(allDone or enabled(step))
      and weakFair(step, Set(s)).implies(eventually(allDone))
}
