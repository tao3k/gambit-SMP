// SPDX-License-Identifier: Apache-2.0 AND LGPL-2.1-or-later
//
// Parameterized Quint/TLC model of 128B-padded fixed-array BufferCache shards
// and atomic ObjectCache lifecycle (`src/std/io/bio/cache.ss`, `src/std/cache.ss`).
//
// Parameterized by `const N_WORKERS: int` and `const SHARD_CAP: int`
// (zero hardcoded host core counts; instantiated across ci4, host
// GERBIL_BUILD_CORES, and 2x sim by `etc/verify-smp-models.py`).
//
// Proves:
//   - Zero duplicate buffer hand-out: no two callers ever hold the same live
//     `u8vector` concurrently (prevents silent I/O buffer corruption / aliasing).
//   - Exact buffer conservation: `inFlightBufs + top + discardedBufs == totalBufs`.
//   - Prompt GC slot clearing: `slotsLive == top` whenever the shard lock is free
//     (zero retained dead buffer pointers in `slots[top..cap-1]`).
//   - Strict bounds safety: `0 <= top <= SHARD_CAP` under concurrent get, put,
//     cross-shard steal, and `CacheOps-flush!`.
//   - Zero spinlock leak under async `##thread-intr!` and zero STW-GC AB-BA
//     deadlock: locked helpers (`%buffer-shard-*-locked!`, `%object-cache-*-locked!`)
//     are 100% `___POLL`-free, while contended waiters execute `__inline-safepoint!`
//     strictly while unlocked (bound to Layer 1 Rule 3n).
//   - Weak-fair completion (`eventually(allDone)`).
//
// Negative controls (TLC must falsify `safe`):
//   - `initBug_UnlockedPopDuplicateBuf` : pops `slots[top-1]` without holding shard
//                                         lock -> two threads get identical `u8vector`!
//   - `initBug_SkipSlotClearGcLeak`     : forgets `(##vector-set! slots new-top #f)`
//                                         -> stale GC reference (`slotsLive > top`)!
//   - `initBug_FlushRaceTopUnderflow`   : unlocked decrement races with `flush!`
//                                         -> `top < 0` out-of-bounds crash!
//   - `initBug_PollInsideShardLockLeak` : async `##thread-intr!` hits `___POLL` inside
//                                         locked helper -> permanent spinlock leak!

module buffer_shard_cache_lifecycle {
  const N_WORKERS: int
  const SHARD_CAP: int

  type State = {
    // 128B-isolated BufferShard state
    lockHeld: bool,
    lockLeaked: bool,
    top: int,
    slotsLive: int,           // count of non-#f u8vector pointers retained in slots[]
    // Exact buffer accounting across pool + workers + GC
    totalBufs: int,
    inFlightBufs: int,
    discardedBufs: int,
    // STW-GC coordination
    gcRequested: bool,
    gcDone: bool,
    // Worker lifecycle counters (sum == N_WORKERS):
    wIdle: int,
    wTryingPop: int,          // observed lock-free top > 0, acquiring shard lock
    wPoppingLocked: int,      // holds shard lock inside %buffer-shard-try-pop-locked!
    wHoldingBuf: int,         // holds a live u8vector, ready to return via buffer-cache.put!
    wTryingPush: int,         // observed lock-free top < cap, acquiring shard lock
    wPushingLocked: int,      // holds shard lock inside %buffer-shard-push-locked!
    wFlushingLocked: int,     // holds shard lock inside %buffer-shard-flush-locked!
    wBugUnlockedPop: int,     // ONLY reachable under cfgUnlockedPop or cfgFlushUnderflow
    wDone: int,
    // Fault witnesses:
    duplicateBufHandout: bool,
    gcSlotLeak: bool,
    topUnderflow: bool,
    // Fault-injection switches:
    cfgUnlockedPop: bool,
    cfgSkipSlotClear: bool,
    cfgFlushUnderflow: bool,
    cfgPollInsideLock: bool,
  }

  var s: State

  pure def mkState(
    unlockedPop: bool,
    skipSlotClear: bool,
    flushUnderflow: bool,
    pollInsideLock: bool
  ): State = {
    lockHeld: false,
    lockLeaked: false,
    top: 1,
    slotsLive: 1,
    totalBufs: 1,
    inFlightBufs: 0,
    discardedBufs: 0,
    gcRequested: false,
    gcDone: false,
    wIdle: N_WORKERS,
    wTryingPop: 0,
    wPoppingLocked: 0,
    wHoldingBuf: 0,
    wTryingPush: 0,
    wPushingLocked: 0,
    wFlushingLocked: 0,
    wBugUnlockedPop: 0,
    wDone: 0,
    duplicateBufHandout: false,
    gcSlotLeak: false,
    topUnderflow: false,
    cfgUnlockedPop: unlockedPop,
    cfgSkipSlotClear: skipSlotClear,
    cfgFlushUnderflow: flushUnderflow,
    cfgPollInsideLock: pollInsideLock,
  }

  action initFixed                       = s' = mkState(false, false, false, false)
  action initBug_UnlockedPopDuplicateBuf = s' = mkState(true,  false, false, false)
  action initBug_SkipSlotClearGcLeak     = s' = mkState(false, true,  false, false)
  action initBug_FlushRaceTopUnderflow   = s' = mkState(false, false, true,  false)
  action initBug_PollInsideShardLockLeak = s' = mkState(false, false, false, true)

  // Worker calls `buffer-cache.get`: lock-free acquire check on `top`.
  action workerStartGet = all {
    s.wIdle > 0,
    if (s.top == 0)
      // Empty fast path (or sibling steal miss): allocates fresh u8vector without touching lock.
      s' = {
        ...s,
        wIdle: s.wIdle - 1,
        wHoldingBuf: s.wHoldingBuf + 1,
        totalBufs: s.totalBufs + 1,
        inFlightBufs: s.inFlightBufs + 1,
      }
    else if (s.cfgUnlockedPop or s.cfgFlushUnderflow)
      // Bug: enters pop path WITHOUT acquiring shard lock!
      s' = { ...s, wIdle: s.wIdle - 1, wBugUnlockedPop: s.wBugUnlockedPop + 1 }
    else
      s' = { ...s, wIdle: s.wIdle - 1, wTryingPop: s.wTryingPop + 1 },
  }

  // Worker acquires shard lock for pop (`%buffer-shard-try-pop-locked!`).
  // Yielding at `__inline-safepoint!` while unlocked allows STW-GC to complete safely.
  action workerAcquireForPop = all {
    s.wTryingPop > 0,
    not(s.lockHeld),
    not(s.gcRequested),
    s' = {
      ...s,
      wTryingPop: s.wTryingPop - 1,
      wPoppingLocked: s.wPoppingLocked + 1,
      lockHeld: true,
    },
  }

  // Locked pop completes (zero ___POLL, zero allocation inside lock):
  // re-checks `top > 0`, clears `slots[new-top] = #f`, stores `new-top` release, unlocks.
  action workerCompletePopLocked = all {
    s.wPoppingLocked > 0,
    if (s.top > 0)
      val nextTop = s.top - 1
      val nextLive = if (s.cfgSkipSlotClear) s.slotsLive else s.slotsLive - 1
      s' = {
        ...s,
        wPoppingLocked: s.wPoppingLocked - 1,
        wHoldingBuf: s.wHoldingBuf + 1,
        lockHeld: false,
        top: nextTop,
        slotsLive: nextLive,
        inFlightBufs: s.inFlightBufs + 1,
        gcSlotLeak: s.gcSlotLeak or (nextLive != nextTop),
      }
    else
      // Shard drained concurrently (by peer or flush!): unlock & allocate fresh u8vector outside lock.
      s' = {
        ...s,
        wPoppingLocked: s.wPoppingLocked - 1,
        wHoldingBuf: s.wHoldingBuf + 1,
        lockHeld: false,
        totalBufs: s.totalBufs + 1,
        inFlightBufs: s.inFlightBufs + 1,
      },
  }

  // Buggy unlocked pop: two unlocked poppers read the same slot, OR pop races with flush -> top < 0!
  action workerBugCompleteUnlockedPop = all {
    s.wBugUnlockedPop > 0,
    val dup = s.cfgUnlockedPop and (s.wBugUnlockedPop >= 2)
    val underflow = s.top == 0
    s' = {
      ...s,
      wBugUnlockedPop: s.wBugUnlockedPop - 1,
      wHoldingBuf: s.wHoldingBuf + 1,
      top: s.top - 1,
      slotsLive: if (s.slotsLive > 0) s.slotsLive - 1 else 0,
      inFlightBufs: s.inFlightBufs + 1,
      duplicateBufHandout: s.duplicateBufHandout or dup,
      topUnderflow: s.topUnderflow or underflow,
    },
  }

  // Worker calls `buffer-cache.put!`: lock-free acquire check `top < cap`.
  action workerStartPut = all {
    s.wHoldingBuf > 0,
    if (s.top >= SHARD_CAP)
      // Full fast path: drop buffer for GC without taking lock.
      s' = {
        ...s,
        wHoldingBuf: s.wHoldingBuf - 1,
        wDone: s.wDone + 1,
        inFlightBufs: s.inFlightBufs - 1,
        discardedBufs: s.discardedBufs + 1,
      }
    else
      s' = { ...s, wHoldingBuf: s.wHoldingBuf - 1, wTryingPush: s.wTryingPush + 1 },
  }

  // Worker acquires shard lock for push (`%buffer-shard-push-locked!`).
  action workerAcquireForPush = all {
    s.wTryingPush > 0,
    not(s.lockHeld),
    not(s.gcRequested),
    s' = {
      ...s,
      wTryingPush: s.wTryingPush - 1,
      wPushingLocked: s.wPushingLocked + 1,
      lockHeld: true,
    },
  }

  // Locked push completes: re-checks `top < cap`, stores slot + release `top + 1`, unlocks.
  action workerCompletePushLocked = all {
    s.wPushingLocked > 0,
    if (s.top < SHARD_CAP)
      s' = {
        ...s,
        wPushingLocked: s.wPushingLocked - 1,
        wDone: s.wDone + 1,
        lockHeld: false,
        top: s.top + 1,
        slotsLive: s.slotsLive + 1,
        inFlightBufs: s.inFlightBufs - 1,
      }
    else
      // Raced full: discard cleanly outside pool.
      s' = {
        ...s,
        wPushingLocked: s.wPushingLocked - 1,
        wDone: s.wDone + 1,
        lockHeld: false,
        inFlightBufs: s.inFlightBufs - 1,
        discardedBufs: s.discardedBufs + 1,
      },
  }

  // Concurrent `CacheOps-flush!` acquires shard lock and clears all slots atomically.
  action workerAcquireForFlush = all {
    s.wIdle > 0,
    s.top > 0,
    not(s.lockHeld),
    not(s.gcRequested),
    s' = {
      ...s,
      wIdle: s.wIdle - 1,
      wFlushingLocked: s.wFlushingLocked + 1,
      lockHeld: true,
    },
  }

  action workerCompleteFlushLocked = all {
    s.wFlushingLocked > 0,
    s' = {
      ...s,
      wFlushingLocked: s.wFlushingLocked - 1,
      wDone: s.wDone + 1,
      lockHeld: false,
      discardedBufs: s.discardedBufs + s.top,
      top: 0,
      slotsLive: 0,
    },
  }

  // Async `##thread-intr!` during unlocked spin/try phase (clean abort, zero lock leak!).
  action workerAsyncAbortUnlocked = all {
    (s.wTryingPop > 0) or (s.wTryingPush > 0),
    if (s.wTryingPop > 0)
      s' = { ...s, wTryingPop: s.wTryingPop - 1, wDone: s.wDone + 1 }
    else
      s' = {
        ...s,
        wTryingPush: s.wTryingPush - 1,
        wDone: s.wDone + 1,
        inFlightBufs: s.inFlightBufs - 1,
        discardedBufs: s.discardedBufs + 1,
      },
  }

  // Buggy async `##thread-intr!` firing at a `___POLL` inside a locked helper
  // (ONLY reachable under cfgPollInsideLock): permanently leaks the shard spinlock!
  action workerBugPollInsideLockLeak = all {
    s.cfgPollInsideLock,
    s.wPushingLocked > 0,
    s' = {
      ...s,
      wPushingLocked: s.wPushingLocked - 1,
      wDone: s.wDone + 1,
      inFlightBufs: s.inFlightBufs - 1,
      discardedBufs: s.discardedBufs + 1,
      lockHeld: true,
      lockLeaked: true,
    },
  }

  // STW-GC sync request & completion (succeeds once no thread is inside a non-interruptible locked helper).
  action stwGcRequest = all {
    not(s.gcRequested),
    not(s.gcDone),
    s.wDone < N_WORKERS,
    s' = { ...s, gcRequested: true },
  }

  action stwGcComplete = all {
    s.gcRequested,
    not(s.lockHeld),
    s' = { ...s, gcRequested: false, gcDone: true },
  }

  val allDone = (
    s.wDone == N_WORKERS
    and not(s.lockHeld)
    and not(s.gcRequested)
  )

  action stutter = all {
    allDone,
    s' = s,
  }

  action step = any {
    workerStartGet,
    workerAcquireForPop,
    workerCompletePopLocked,
    workerBugCompleteUnlockedPop,
    workerStartPut,
    workerAcquireForPush,
    workerCompletePushLocked,
    workerAcquireForFlush,
    workerCompleteFlushLocked,
    workerAsyncAbortUnlocked,
    workerBugPollInsideLockLeak,
    stwGcRequest,
    stwGcComplete,
    stutter,
  }

  val safe = and {
    not(s.duplicateBufHandout),
    not(s.gcSlotLeak),
    not(s.topUnderflow),
    not(s.lockLeaked),
    // Strict bounds & prompt GC slot release
    s.top >= 0,
    s.top <= SHARD_CAP,
    s.slotsLive == s.top,
    // Exact buffer conservation (zero silent leaks or duplicated live buffers)
    (s.inFlightBufs + s.top + s.discardedBufs) == s.totalBufs,
    s.inFlightBufs == (s.wHoldingBuf + s.wTryingPush + s.wPushingLocked),
    // Mutual exclusion of shard lock
    (s.wPoppingLocked + s.wPushingLocked + s.wFlushingLocked) <= 1,
    s.lockHeld == ((s.wPoppingLocked + s.wPushingLocked + s.wFlushingLocked) == 1),
    // Exact worker conservation
    (s.wIdle + s.wTryingPop + s.wPoppingLocked + s.wHoldingBuf + s.wTryingPush + s.wPushingLocked + s.wFlushingLocked + s.wBugUnlockedPop + s.wDone) == N_WORKERS,
  }

  temporal progress =
    always(allDone or enabled(step))
      and weakFair(step, Set(s)).implies(eventually(allDone))
}
