// SPDX-License-Identifier: Apache-2.0 AND LGPL-2.1-or-later
//
// Parameterized Quint/TLC model of Gerbil SMP wait-free atomic-bucket
// `InternedReprCache` (`src/std/serde/interned.ss`).
//
// Parameterized by `const N_WORKERS: int` and `const CAP: int` (zero hardcoded
// host core counts; instantiated across ci4, host GERBIL_BUILD_CORES, and 2x sim
// by `verify-smp-models.py`).
//
// Proves:
//   - Wait-free symbol lookup: acquire load of `cache.root` (`%SymBucketTable`)
//     followed by acquire load of `buckets[idx]` (`%SymNode`) and traversal of
//     immutable `%SymNode` chains — ZERO SpinLock/Mutex on cache hits.
//   - Release/acquire atomic slot fill on `interned-symbolic-repr` (`format`,
//     `format/quote`, `format/string`) via `struct-atomic-ref` / `struct-atomic-cas!`
//     (eliminating ARM64 weak-memory torn u8vector reads).
//   - Owned-mutex (`with-owned-mutex-wait`) cold-path insert, 2x geometric CoW
//     rehash (populated BEFORE release-publishing `new-tab`), and safe `flush!`
//     (publishes a brand-new empty `%SymBucketTable` without ever mutating old
//     buckets or chains still walked by concurrent wait-free readers).
//   - Weak-fair temporal progress (all workers and flushes complete cleanly).
//
// Negative controls (TLC must falsify `safe`):
//   - `initBug_PlainSlotStore`        : plain non-atomic `(set! repr.slot bytes)` tears on ARM64.
//   - `initBug_MutateBucketInPlace`   : resize mutates old bucket vector/nodes while readers walk it.
//   - `initBug_ResizeDropEntry`       : 2x rehash drops an existing entry from old table.
//   - `initBug_FlushCorruptsReader`   : `flush!` clears `root` in-place while wait-free readers walk it.
//   - `initBug_PublishTableBeforeFill`: resize publishes `new-tab` to `root` before copying old entries.

module cow_interned_cache {
  const N_WORKERS: int
  const CAP: int

  type State = {
    // Current published CoW table (`InternedReprCache.root`):
    tableCap: int,
    tableCount: int,
    tableFilled: bool,
    // Owned mutex protecting cold-path insert / 2x resize / flush!:
    mutexHeld: bool,
    // Whether at least one `interned-symbolic-repr` slot has been published:
    //   0 = empty, 1 = atomic release-published, 2 = plain non-atomic store (ARM64 tear risk)
    slotPubMode: int,
    // Bounded concurrent `CacheOps::flush!` operations:
    flushesLeft: int,
    // Workers (sum == N_WORKERS):
    wIdle: int,
    wWalkingCur: int,    // wait-free readers walking current `root` snapshot
    wWalkingOld: int,    // wait-free readers still walking pre-resize / pre-flush snapshot
    wFillingSlot: int,   // hit workers filling an empty `repr` slot (`format`/`quote`/`string`)
    wMissCompute: int,   // miss workers encoding bytes outside lock
    wResizing: int,      // writer holding `mx` constructing new 2x CoW table (0 or 1)
    wDone: int,
    // Fault witnesses:
    tornSlotRead: bool,
    corruptReaderChain: bool,
    lostEntryOnResize: bool,
    publishedUnfilledTable: bool,
    // Fault-injection switches:
    cfgPlainSlotStore: bool,
    cfgMutateBucketInPlace: bool,
    cfgResizeDropEntry: bool,
    cfgFlushCorruptsReader: bool,
    cfgPublishTableBeforeFill: bool,
  }

  var s: State

  pure def mkState(
    plainSlot: bool,
    mutateOld: bool,
    dropEntry: bool,
    flushCorrupt: bool,
    pubEarly: bool
  ): State = {
    tableCap: CAP,
    tableCount: 0,
    tableFilled: true,
    mutexHeld: false,
    slotPubMode: 0,
    flushesLeft: 1,
    wIdle: N_WORKERS,
    wWalkingCur: 0,
    wWalkingOld: 0,
    wFillingSlot: 0,
    wMissCompute: 0,
    wResizing: 0,
    wDone: 0,
    tornSlotRead: false,
    corruptReaderChain: false,
    lostEntryOnResize: false,
    publishedUnfilledTable: false,
    cfgPlainSlotStore: plainSlot,
    cfgMutateBucketInPlace: mutateOld,
    cfgResizeDropEntry: dropEntry,
    cfgFlushCorruptsReader: flushCorrupt,
    cfgPublishTableBeforeFill: pubEarly,
  }

  action initFixed                      = s' = mkState(false, false, false, false, false)
  action initBug_PlainSlotStore         = s' = mkState(true,  false, false, false, false)
  action initBug_MutateBucketInPlace    = s' = mkState(false, true,  false, false, false)
  action initBug_ResizeDropEntry        = s' = mkState(false, false, true,  false, false)
  action initBug_FlushCorruptsReader    = s' = mkState(false, false, false, true,  false)
  action initBug_PublishTableBeforeFill = s' = mkState(false, false, false, false, true)

  // --- Wait-free reader transitions ---

  // Worker begins wait-free lookup by acquire-loading `cache.root`.
  action workerStartLookup = all {
    s.wIdle > 0,
    s' = {
      ...s,
      wIdle: s.wIdle - 1,
      wWalkingCur: s.wWalkingCur + 1,
      publishedUnfilledTable: s.publishedUnfilledTable or not(s.tableFilled),
    },
  }

  // Wait-free hit on current snapshot with populated slot (`struct-atomic-ref ... acquire`).
  action readerCurHitPopulated = all {
    s.wWalkingCur > 0,
    s.tableCount > 0,
    s.slotPubMode > 0,
    s' = {
      ...s,
      wWalkingCur: s.wWalkingCur - 1,
      wDone: s.wDone + 1,
      tornSlotRead: s.tornSlotRead or (s.slotPubMode == 2),
    },
  }

  // Wait-free hit on current snapshot, but desired slot (e.g. `format/quote`) is still `#f`.
  action readerCurHitNeedSlot = all {
    s.wWalkingCur > 0,
    s.tableCount > 0,
    s' = {
      ...s,
      wWalkingCur: s.wWalkingCur - 1,
      wFillingSlot: s.wFillingSlot + 1,
    },
  }

  // Wait-free miss on current snapshot -> compute serialized bytes outside lock.
  action readerCurMiss = all {
    s.wWalkingCur > 0,
    s' = {
      ...s,
      wWalkingCur: s.wWalkingCur - 1,
      wMissCompute: s.wMissCompute + 1,
    },
  }

  // Wait-free reader finishes walking a pre-resize / pre-flush snapshot (`old-tab`).
  // Because old `%SymBucketTable` and `%SymNode` chains are immutable, completion is always safe.
  action readerOldFinishHit = all {
    s.wWalkingOld > 0,
    s' = {
      ...s,
      wWalkingOld: s.wWalkingOld - 1,
      wDone: s.wDone + 1,
      tornSlotRead: s.tornSlotRead or (s.slotPubMode == 2),
    },
  }

  action readerOldFinishMiss = all {
    s.wWalkingOld > 0,
    s' = {
      ...s,
      wWalkingOld: s.wWalkingOld - 1,
      wMissCompute: s.wMissCompute + 1,
    },
  }

  // Worker fills a missing slot on an existing `interned-symbolic-repr`:
  //   - Fixed: `struct-atomic-cas! interned-symbolic-repr repr slot #f bytes acquire-release` -> mode 1.
  //   - Bug `cfgPlainSlotStore`: plain `(set! repr.slot bytes)` without release barrier -> mode 2.
  action workerFillSlot = all {
    s.wFillingSlot > 0,
    s' = {
      ...s,
      wFillingSlot: s.wFillingSlot - 1,
      wDone: s.wDone + 1,
      slotPubMode: if (s.cfgPlainSlotStore) 2 else if (s.slotPubMode == 2) 2 else 1,
    },
  }

  // --- Owned-mutex cold-path insert, 2x geometric resize & flush! ---

  // Miss worker acquires `cache.mx` and inserts a brand-new immutable `%SymNode`
  // into `buckets[idx]` via release `__atomic-slot-exchange!` (no resize needed: count < cap).
  action writerInsertNoResize = all {
    s.wMissCompute > 0,
    not(s.mutexHeld),
    s.tableCount < s.tableCap,
    s' = {
      ...s,
      wMissCompute: s.wMissCompute - 1,
      wDone: s.wDone + 1,
      tableCount: s.tableCount + 1,
      slotPubMode: if (s.cfgPlainSlotStore) 2 else if (s.slotPubMode == 2) 2 else 1,
    },
  }

  // Miss worker acquires `cache.mx` when `tableCount >= tableCap` -> starts 2x CoW resize.
  //   - Bug `cfgPublishTableBeforeFill`: publishes `new-tab` with `tableFilled = false` early!
  //   - Bug `cfgMutateBucketInPlace`: mutates old buckets while `wWalkingCur > 0`!
  action writerStartResize = all {
    s.wMissCompute > 0,
    not(s.mutexHeld),
    s.tableCount >= s.tableCap,
    s' = {
      ...s,
      mutexHeld: true,
      wMissCompute: s.wMissCompute - 1,
      wResizing: s.wResizing + 1,
      tableFilled: if (s.cfgPublishTableBeforeFill) false else s.tableFilled,
      corruptReaderChain:
        s.corruptReaderChain or (s.cfgMutateBucketInPlace and s.wWalkingCur > 0),
    },
  }

  // Writer completes 2x CoW rehash into fresh `new-buckets`, release-publishes `new-tab`
  // on `cache.root`, and releases `cache.mx`. Existing `wWalkingCur` readers become
  // `wWalkingOld` readers safely finishing on the untouched old snapshot.
  action writerFinishResize = all {
    s.wResizing > 0,
    s.mutexHeld,
    val newCap = s.tableCap * 2
    val nextCount = if (s.cfgResizeDropEntry and s.tableCount > 0) s.tableCount else s.tableCount + 1
    s' = {
      ...s,
      mutexHeld: false,
      wResizing: s.wResizing - 1,
      wDone: s.wDone + 1,
      wWalkingCur: 0,
      wWalkingOld: s.wWalkingOld + s.wWalkingCur,
      tableCap: newCap,
      tableCount: nextCount,
      tableFilled: true,
      slotPubMode: if (s.cfgPlainSlotStore) 2 else if (s.slotPubMode == 2) 2 else 1,
      lostEntryOnResize:
        s.lostEntryOnResize or (s.cfgResizeDropEntry and s.tableCount > 0),
    },
  }

  // Concurrent `CacheOps::flush!` under `cache.mx`:
  //   - Fixed: allocates a fresh empty `%SymBucketTable` and release-publishes it to `cache.root`;
  //     in-flight readers (`wWalkingCur -> wWalkingOld`) continue safely on the old immutable table.
  //   - Bug `cfgFlushCorruptsReader`: mutates/clears the existing table in-place while readers walk it.
  action flushCache = all {
    s.flushesLeft > 0,
    not(s.mutexHeld),
    s' = {
      ...s,
      flushesLeft: s.flushesLeft - 1,
      tableCap: CAP,
      tableCount: 0,
      tableFilled: true,
      wWalkingCur: 0,
      wWalkingOld: s.wWalkingOld + s.wWalkingCur,
      corruptReaderChain:
        s.corruptReaderChain or (s.cfgFlushCorruptsReader and s.wWalkingCur > 0),
    },
  }

  val allDone = all {
    s.wDone == N_WORKERS,
    s.flushesLeft == 0,
    not(s.mutexHeld),
  }

  action step = any {
    workerStartLookup,
    readerCurHitPopulated,
    readerCurHitNeedSlot,
    readerCurMiss,
    readerOldFinishHit,
    readerOldFinishMiss,
    workerFillSlot,
    writerInsertNoResize,
    writerStartResize,
    writerFinishResize,
    flushCache,
    all { allDone, s' = s },
  }

  val accountingExact =
    s.wIdle + s.wWalkingCur + s.wWalkingOld + s.wFillingSlot +
      s.wMissCompute + s.wResizing + s.wDone == N_WORKERS

  val resizeMutexConsistent =
    s.wResizing <= 1 and (s.wResizing == 1 implies s.mutexHeld)

  val loadFactorBounded =
    s.tableCount >= 0 and s.tableCount <= s.tableCap

  val safe = all {
    accountingExact,
    resizeMutexConsistent,
    loadFactorBounded,
    s.tableFilled,
    not(s.tornSlotRead),
    not(s.corruptReaderChain),
    not(s.lostEntryOnResize),
    not(s.publishedUnfilledTable),
  }

  temporal progress =
    always(allDone or enabled(step)) and
    weakFair(step, Set(s)).implies(
      eventually(allDone)
    )
}
