// SPDX-License-Identifier: Apache-2.0 AND LGPL-2.1-or-later
//
// Parameterized Quint/TLC model of Gerbil SMP wait-free monotonic CoW
// `caching-file-handler` (`src/std/net/http/server/handlers/file.ss`).
//
// Parameterized by `const N_READERS: int` and `const N_UPDATES: int` (zero
// hardcoded host core counts; instantiated across ci4, host GERBIL_BUILD_CORES,
// and 2x sim by `etc/verify-smp-models.py`).
//
// Proves:
//   - Zero-mutex wait-free cache hits: single acquire load of immutable
//     `%FileCacheEntry(bytes, mtime)` paired with `file-info` mtime check.
//   - Atomic CoW publication (zero split-field `(bytes, ts)` tearing).
//   - Monotonic CAS freshness: a slow reader that read an older file version
//     NEVER blindly overwrites a newer cached entry (eliminating the M15
//     `do-with-lock self.mx` blind-overwrite stale regression bug).
//   - Clean CAS invalidation on file deletion or oversize (`> cache-threshold`).
//   - Weak-fair temporal progress (all readers and disk updates complete).
//
// Negative controls (TLC must falsify `safe`):
//   - `initBug_BlindStoreRegression`    : slow reader blindly overwrites newer cache with stale bytes.
//   - `initBug_SplitFieldTear`          : separate `cache` and `ts` writes produce torn entry.
//   - `initBug_SkipInvalidateOnDelete`  : file delete/oversize fails to invalidate stale cache.
//   - `initBug_ServeWithoutMtimeCheck`  : hit path skips `mtime <= entry.mtime` freshness check.

module cow_file_cache {
  const N_READERS: int
  const N_UPDATES: int

  type State = {
    // Disk state:
    //   diskPresent = true  -> regular file within cache-threshold at version `diskVer` (>= 1)
    //   diskPresent = false -> deleted or > cache-threshold (not cacheable)
    diskPresent: bool,
    diskVer: int,
    updatesLeft: int,
    // Single atomic `%FileCacheEntry` slot (`#f` when not cacheValid):
    cacheValid: bool,
    cacheBytesVer: int,
    cacheMtimeVer: int,
    // Readers (sum == N_READERS):
    rIdle: int,
    rReadingCur: int,       // miss reader currently reading file at `diskVer`
    rReadingStale: int,     // miss reader whose disk read predates a newer `diskVer`
    rInvalidating: int,     // reader that observed deleted/oversize file, about to CAS-invalidate
    rDone: int,
    // Fault witnesses:
    staleRegression: bool,
    tornCacheEntry: bool,
    servedDeletedOrOversize: bool,
    missedFreshUpdate: bool,
    // Fault-injection switches:
    cfgBlindStoreRegression: bool,
    cfgSplitFieldTear: bool,
    cfgSkipInvalidateOnDelete: bool,
    cfgServeWithoutMtimeCheck: bool,
  }

  var s: State

  pure def mkState(
    blindStore: bool,
    splitTear: bool,
    skipInval: bool,
    skipMtime: bool
  ): State = {
    diskPresent: true,
    diskVer: 1,
    updatesLeft: N_UPDATES,
    cacheValid: false,
    cacheBytesVer: 0,
    cacheMtimeVer: 0,
    rIdle: N_READERS,
    rReadingCur: 0,
    rReadingStale: 0,
    rInvalidating: 0,
    rDone: 0,
    staleRegression: false,
    tornCacheEntry: false,
    servedDeletedOrOversize: false,
    missedFreshUpdate: false,
    cfgBlindStoreRegression: blindStore,
    cfgSplitFieldTear: splitTear,
    cfgSkipInvalidateOnDelete: skipInval,
    cfgServeWithoutMtimeCheck: skipMtime,
  }

  action initFixed                      = s' = mkState(false, false, false, false)
  action initBug_BlindStoreRegression   = s' = mkState(true,  false, false, false)
  action initBug_SplitFieldTear         = s' = mkState(false, true,  false, false)
  action initBug_SkipInvalidateOnDelete = s' = mkState(false, false, true,  false)
  action initBug_ServeWithoutMtimeCheck = s' = mkState(false, false, false, true)

  // --- Disk mutation transitions ---

  // File on disk is modified in place (`diskVer` advances monotonically);
  // any in-flight `rReadingCur` readers now hold stale pre-update reads.
  action diskModifyFile = all {
    s.updatesLeft > 0,
    s' = {
      ...s,
      diskPresent: true,
      diskVer: s.diskVer + 1,
      updatesLeft: s.updatesLeft - 1,
      rReadingCur: 0,
      rReadingStale: s.rReadingStale + s.rReadingCur,
    },
  }

  // File on disk is deleted or grows above `cache-threshold`.
  action diskDeleteOrOversize = all {
    s.updatesLeft > 0,
    s.diskPresent,
    s' = {
      ...s,
      diskPresent: false,
      updatesLeft: s.updatesLeft - 1,
      rReadingCur: 0,
      rReadingStale: s.rReadingStale + s.rReadingCur,
    },
  }

  // --- Reader transitions (`caching-file-handler`) ---

  // Wait-free cache hit: stat sees present file with `diskVer <= cacheMtimeVer`.
  // Bug `cfgServeWithoutMtimeCheck`: serves cached entry even when `diskVer > cacheMtimeVer`.
  action readerCacheHit = all {
    s.rIdle > 0,
    s.cacheValid,
    s.diskPresent,
    if (s.cfgServeWithoutMtimeCheck) true else (s.diskVer <= s.cacheMtimeVer),
    s' = {
      ...s,
      rIdle: s.rIdle - 1,
      rDone: s.rDone + 1,
      missedFreshUpdate: s.missedFreshUpdate or (s.diskVer > s.cacheMtimeVer),
      tornCacheEntry: s.tornCacheEntry or (s.cacheBytesVer != s.cacheMtimeVer),
    },
  }

  // Reader stats a cache miss on a present file and starts lock-free disk read at `diskVer`.
  action readerStartMissRead = all {
    s.rIdle > 0,
    s.diskPresent,
    not(s.cacheValid) or s.diskVer > s.cacheMtimeVer,
    s' = {
      ...s,
      rIdle: s.rIdle - 1,
      rReadingCur: s.rReadingCur + 1,
    },
  }

  // Reader stats deleted or oversize file -> transitions to invalidate cache (or stream / 404).
  action readerObserveAbsentOrOversize = all {
    s.rIdle > 0,
    not(s.diskPresent),
    if (s.cfgSkipInvalidateOnDelete)
      s' = {
        ...s,
        rIdle: s.rIdle - 1,
        rDone: s.rDone + 1,
        servedDeletedOrOversize: s.servedDeletedOrOversize or s.cacheValid,
      }
    else
      s' = {
        ...s,
        rIdle: s.rIdle - 1,
        rInvalidating: s.rInvalidating + 1,
      },
  }

  // Reader that observed absent/oversize file atomically invalidates `entry -> #f` via CAS.
  action readerFinishInvalidate = all {
    s.rInvalidating > 0,
    s' = {
      ...s,
      rInvalidating: s.rInvalidating - 1,
      rDone: s.rDone + 1,
      cacheValid: false,
      cacheBytesVer: 0,
      cacheMtimeVer: 0,
    },
  }

  // Up-to-date reader finishes disk read and atomically publishes immutable `%FileCacheEntry`
  // via monotonic CAS (only installing if not cacheValid or `diskVer > cacheMtimeVer`).
  // Bug `cfgSplitFieldTear`: separate writes to `cache` and `ts` can tear when another update raced.
  action readerCommitCurrentRead = all {
    s.rReadingCur > 0,
    if (s.cfgSplitFieldTear and s.cacheValid and s.cacheMtimeVer < s.diskVer)
      s' = {
        ...s,
        rReadingCur: s.rReadingCur - 1,
        rDone: s.rDone + 1,
        cacheValid: true,
        cacheBytesVer: s.diskVer,
        // `cacheMtimeVer` lagged behind due to split non-atomic field store!
        tornCacheEntry: true,
      }
    else if (not(s.diskPresent))
      // File disappeared while reading; do not re-populate stale cache.
      s' = {
        ...s,
        rReadingCur: s.rReadingCur - 1,
        rDone: s.rDone + 1,
      }
    else if (not(s.cacheValid) or s.diskVer > s.cacheMtimeVer)
      s' = {
        ...s,
        rReadingCur: s.rReadingCur - 1,
        rDone: s.rDone + 1,
        cacheValid: true,
        cacheBytesVer: s.diskVer,
        cacheMtimeVer: s.diskVer,
      }
    else
      s' = {
        ...s,
        rReadingCur: s.rReadingCur - 1,
        rDone: s.rDone + 1,
      },
  }

  // Stale reader finishes slow disk read (read pre-update bytes):
  //   - Fixed monotonic CAS checks `cur.mtime >= snapMtime` (or `not(diskPresent)`), so
  //     if cache already holds a newer version it does NOT overwrite `entry`!
  //   - Bug `cfgBlindStoreRegression`: blindly overwrites newer cache with stale snapshot!
  action readerCommitStaleRead = all {
    s.rReadingStale > 0,
    if (s.cfgBlindStoreRegression and s.cacheValid)
      s' = {
        ...s,
        rReadingStale: s.rReadingStale - 1,
        rDone: s.rDone + 1,
        cacheBytesVer: if (s.cacheMtimeVer > 1) s.cacheMtimeVer - 1 else 1,
        cacheMtimeVer: if (s.cacheMtimeVer > 1) s.cacheMtimeVer - 1 else 1,
        staleRegression: true,
      }
    else if (s.cfgBlindStoreRegression and not(s.diskPresent))
      s' = {
        ...s,
        rReadingStale: s.rReadingStale - 1,
        rDone: s.rDone + 1,
        cacheValid: true,
        cacheBytesVer: 1,
        cacheMtimeVer: 1,
        servedDeletedOrOversize: true,
      }
    else
      // Monotonic CAS refuses to regress a newer cache entry or repopulate absent file.
      s' = {
        ...s,
        rReadingStale: s.rReadingStale - 1,
        rDone: s.rDone + 1,
      },
  }

  val allDone = s.rDone == N_READERS and s.updatesLeft == 0

  action step = any {
    diskModifyFile,
    diskDeleteOrOversize,
    readerCacheHit,
    readerStartMissRead,
    readerObserveAbsentOrOversize,
    readerFinishInvalidate,
    readerCommitCurrentRead,
    readerCommitStaleRead,
    all { allDone, s' = s },
  }

  val accountingExact =
    s.rIdle + s.rReadingCur + s.rReadingStale + s.rInvalidating + s.rDone == N_READERS

  val cacheCoherent =
    s.cacheValid implies (
      s.cacheBytesVer == s.cacheMtimeVer and
      s.cacheMtimeVer >= 1 and
      s.cacheMtimeVer <= s.diskVer
    )

  val safe = all {
    accountingExact,
    cacheCoherent,
    not(s.staleRegression),
    not(s.tornCacheEntry),
    not(s.servedDeletedOrOversize),
    not(s.missedFreshUpdate),
  }

  temporal progress =
    always(allDone or enabled(step)) and
    weakFair(step, Set(s)).implies(
      eventually(allDone)
    )
}
