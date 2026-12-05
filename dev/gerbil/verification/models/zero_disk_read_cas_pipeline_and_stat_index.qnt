// -*- mode: quint -*-
// Model 75: Zero-Disk-Read End-to-End CAS Pipeline, Cross-Process Nanosecond
//           Stat-Validated Digest Index, Native Marker Scanner, and
//           WitnessTree Package-Level NO-OP / Dirty-Cone Fast-Path
//
// Core safety invariants proven:
//   1. inv_ZeroStaleDigestOnStatCacheHit:
//        Cross-process stat-cache hits NEVER return a stale digest under
//        same-size same-second edits (guarded by nanosecond mtime/ctime +
//        coarse-FS 1.1s racy-git causal margin + inode/dev verification).
//   2. inv_ManifestPropagatedMemoExact:
//        Stage-0 -> Stage-1/2 (`scm-info`) and Stage-1/2 -> Bundle (`sha256` +
//        `linker-info`) manifest-seeded memos always match true on-disk files
//        and are invalidated immediately on any out-of-band edit.
//   3. inv_SimdScannerExactEquivalence:
//        Native C marker scanner (`ffi-cas-scan-markers`) agrees 100% with the
//        exact C-FFI / hermeticity reference oracle (zero false negatives).
//   4. inv_AtomicShardPublishNoTornRead:
//        Stat-cache shard persistence uses atomic `tmp + rename(2)`; readers
//        never observe torn digests (corrupt shards fail-closed to disk hash).
//   5. inv_WitnessTreePkgNoopSoundAndExactDirtyCone:
//        Package-level WitnessTree NO-OP fast-path skips ONLY when all local
//        sources, external dependency roots, and outputs match; any edit
//        invalidates the root and dirty-cone covers all transitive consumers.

module zero_disk_read_cas_pipeline_and_stat_index {
  const MAX_STEPS: int
  const FAULT_MODE: int
  // FAULT_MODE:
  //   0 = positive model (bug-free)
  //   1 = M1_StatCacheIgnoresCoarseRacyGuard
  //   2 = M2_StatCacheIgnoresInodeChange
  //   3 = M3_Stage0SeedSkipsAfterLocalOverwrite
  //   4 = M4_BundleSeedOmitsLinkerInfoMismatch
  //   5 = M5_SimdScannerFalseNegativeFfi
  //   6 = M6_NonAtomicShardTornWrite
  //   7 = M7_WitnessNoopIgnoresExternalDepChange
  //   8 = M8_WitnessDirtyConeOmitsTransitiveConsumer

  // 3-node package dependency chain: 0 (base) <- 1 (mid) <- 2 (top), plus external dep E
  // (reverse edges: 0 -> 1 -> 2, so editing 0 dirties {0, 1, 2}, editing 1 dirties {1, 2})
  pure val MODS: Set[int] = Set(0, 1, 2)

  // File tuple: (contentVer, size, mtimeSec, mtimeNsec, ino, hasFfi, linkerVer)
  type FileState = {
    ver: int,
    sz: int,
    mtSec: int,
    mtNsec: int,
    ino: int,
    hasFfi: bool,
    linkerVer: int
  }

  type StatEntry = {
    present: bool,
    sz: int,
    mtSec: int,
    mtNsec: int,
    ino: int,
    cachedVer: int,
    cachedFfi: bool,
    cachedLinkerVer: int,
    torn: bool
  }

  pure val EMPTY_STAT: StatEntry = {
    present: false, sz: 0, mtSec: 0, mtNsec: 0, ino: 0,
    cachedVer: 0, cachedFfi: false, cachedLinkerVer: 0, torn: false
  }

  // Exact dirty cone for chain 0 <- 1 <- 2 (if u changes, all v >= u are dirty)
  pure def trueDirtyCone(changed: Set[int]): Set[int] =
    MODS.filter(v => changed.exists(u => u <= v))

  pure def witnessHash(m0: int, m1: int, m2: int, extVer: int): int =
    if (FAULT_MODE == 7)
      // Bug M7: omits external dependency root from package WitnessTree!
      m0 * 100 + m1 * 10 + m2
    else
      extVer * 1000 + m0 * 100 + m1 * 10 + m2

  pure def simdClassifyFfi(hasFfi: bool): bool =
    if (FAULT_MODE == 5) false else hasFfi

  // Check whether a stat-cache entry is safe to trust at wall clock `nowSec`
  pure def statEntryMatches(e: StatEntry, f: FileState, nowSec: int): bool =
    if (not(e.present) or e.torn) false
    else {
      val coarseFs = (f.mtNsec == 0) and (e.mtNsec == 0)
      val racyOk =
        if (FAULT_MODE == 1) true
        else if (coarseFs) (nowSec > f.mtSec)
        else true
      val inoOk = if (FAULT_MODE == 2) true else (e.ino == f.ino)
      (e.sz == f.sz) and
      (e.mtSec == f.mtSec) and
      (e.mtNsec == f.mtNsec) and
      inoOk and
      racyOk
    }

  // State variables
  var stepCount: int
  var nowSec: int
  var coarseMode: bool           // false = APFS/ext4 ns FS; true = 1-sec coarse FS
  var fileState: FileState       // tracked representative file (e.g., .scm / .c / .ss)
  var shardCache: StatEntry      // persisted cross-process stat-cache shard entry
  var stage0Memo: StatEntry      // in-process Stage-0 -> Stage-1/2 seeded scm-info memo
  var bundleMemo: StatEntry      // in-process Stage-1/2 -> Bundle seeded linker-info memo
  var lastServedVer: int
  var lastServedFfi: bool
  var lastServedLinker: int
  var lastShardTornRead: bool

  // Package WitnessTree state
  var modVer: int -> int         // 0..2 -> version (1..2)
  var extDepVer: int             // external package Merkle root version (1..2)
  var builtModVer: int -> int    // last cleanly built version per module
  var builtExtVer: int           // external dep version at last clean build
  var savedWitnessRoot: int
  var lastSkippedNoop: bool
  var lastRebuiltSet: Set[int]

  action init = {
    val f0: FileState = { ver: 1, sz: 100, mtSec: 1, mtNsec: 0, ino: 1, hasFfi: false, linkerVer: 1 }
    val m0 = Map(0 -> 1, 1 -> 1, 2 -> 1)
    all {
      stepCount' = 0,
      nowSec' = 2,
      coarseMode' = true,
      fileState' = f0,
      shardCache' = EMPTY_STAT,
      stage0Memo' = EMPTY_STAT,
      bundleMemo' = EMPTY_STAT,
      lastServedVer' = 1,
      lastServedFfi' = false,
      lastServedLinker' = 1,
      lastShardTornRead' = false,
      modVer' = m0,
      extDepVer' = 1,
      builtModVer' = m0,
      builtExtVer' = 1,
      savedWitnessRoot' = witnessHash(1, 1, 1, 1),
      lastSkippedNoop' = false,
      lastRebuiltSet' = Set(),
    }
  }

  // Action 1: Advance wall-clock second (models settled files on coarse FS)
  action tickClock = all {
    stepCount < MAX_STEPS,
    nowSec < 4,
    stepCount' = stepCount + 1,
    nowSec' = nowSec + 1,
    coarseMode' = coarseMode,
    fileState' = fileState,
    shardCache' = shardCache,
    stage0Memo' = stage0Memo,
    bundleMemo' = bundleMemo,
    lastServedVer' = fileState.ver,
    lastServedFfi' = fileState.hasFfi,
    lastServedLinker' = fileState.linkerVer,
    lastShardTornRead' = false,
    modVer' = modVer,
    extDepVer' = extDepVer,
    builtModVer' = builtModVer,
    builtExtVer' = builtExtVer,
    savedWitnessRoot' = savedWitnessRoot,
    lastSkippedNoop' = false,
    lastRebuiltSet' = lastRebuiltSet,
  }

  // Action 2: Persist stat-cache shard entry (atomic tmp+rename; racy guard on coarse FS)
  action persistStatShard = {
    val f = fileState
    val coarseRacy = (f.mtNsec == 0) and (nowSec <= f.mtSec)
    val shouldWrite = (FAULT_MODE == 1) or not(coarseRacy)
    val scannedFfi = simdClassifyFfi(f.hasFfi)
    val nextEntry: StatEntry =
      if (not(shouldWrite)) shardCache
      else {
        present: true,
        sz: f.sz,
        mtSec: f.mtSec,
        mtNsec: f.mtNsec,
        ino: f.ino,
        cachedVer: f.ver,
        cachedFfi: scannedFfi,
        cachedLinkerVer: f.linkerVer,
        torn: (FAULT_MODE == 6)
      }
    all {
      stepCount < MAX_STEPS,
      stepCount' = stepCount + 1,
      nowSec' = nowSec,
      coarseMode' = coarseMode,
      fileState' = fileState,
      shardCache' = nextEntry,
      stage0Memo' = stage0Memo,
      bundleMemo' = bundleMemo,
      lastServedVer' = f.ver,
      lastServedFfi' = scannedFfi,
      lastServedLinker' = f.linkerVer,
      lastShardTornRead' = false,
      modVer' = modVer,
      extDepVer' = extDepVer,
      builtModVer' = builtModVer,
      builtExtVer' = builtExtVer,
      savedWitnessRoot' = savedWitnessRoot,
      lastSkippedNoop' = false,
      lastRebuiltSet' = lastRebuiltSet,
    }
  }

  // Action 3: Cross-process reader looks up digest from stat-cache shard (or falls back to disk)
  action lookupStatShard = {
    val f = fileState
    val hit = statEntryMatches(shardCache, f, nowSec)
    val observedTorn = (FAULT_MODE == 6) and shardCache.present and shardCache.torn
    val servedVer = if (hit) shardCache.cachedVer else f.ver
    val servedFfi = if (hit) shardCache.cachedFfi else simdClassifyFfi(f.hasFfi)
    val servedLnk = if (hit) shardCache.cachedLinkerVer else f.linkerVer
    all {
      stepCount < MAX_STEPS,
      stepCount' = stepCount + 1,
      nowSec' = nowSec,
      coarseMode' = coarseMode,
      fileState' = fileState,
      shardCache' = shardCache,
      stage0Memo' = stage0Memo,
      bundleMemo' = bundleMemo,
      lastServedVer' = servedVer,
      lastServedFfi' = servedFfi,
      lastServedLinker' = servedLnk,
      lastShardTornRead' = observedTorn,
      modVer' = modVer,
      extDepVer' = extDepVer,
      builtModVer' = builtModVer,
      builtExtVer' = builtExtVer,
      savedWitnessRoot' = savedWitnessRoot,
      lastSkippedNoop' = false,
      lastRebuiltSet' = lastRebuiltSet,
    }
  }

  // Action 4: Adversarial edit of on-disk file:
  //   - same-second, same-size in-place edit on coarse FS (racy-git!)
  //   - OR atomic rename swap with new inode & same mtime/size
  //   - OR C-FFI form injected into file
  action mutateFile(mode: int): bool = {
    // mode 0: same-second same-size in-place edit on coarse FS (mtSec = nowSec, mtNsec = 0)
    // mode 1: atomic rename swap (new ino, same sz, same mtSec/mtNsec)
    // mode 2: C-FFI form added + linkerVer bumped (fresh ns timestamp)
    val f = fileState
    val nextVer = if (f.ver == 1) 2 else 1
    val nf: FileState =
      if (mode == 0)
        { ver: nextVer, sz: f.sz, mtSec: nowSec, mtNsec: 0, ino: f.ino, hasFfi: f.hasFfi, linkerVer: f.linkerVer }
      else if (mode == 1)
        { ver: nextVer, sz: f.sz, mtSec: f.mtSec, mtNsec: f.mtNsec, ino: f.ino + 1, hasFfi: f.hasFfi, linkerVer: f.linkerVer }
      else
        { ver: nextVer, sz: f.sz + 1, mtSec: nowSec, mtNsec: f.mtNsec + 1, ino: f.ino + 1, hasFfi: true, linkerVer: f.linkerVer + 1 }
    // On out-of-band edit, in-process Stage-0 memo must invalidate unless FAULT_MODE == 3
    val nextS0Memo =
      if (FAULT_MODE == 3)
        // Bug M3: keeps old cachedVer pinned to the NEW stat tuple (forgets invalidation)!
        if (stage0Memo.present)
          { present: true, sz: nf.sz, mtSec: nf.mtSec, mtNsec: nf.mtNsec, ino: nf.ino,
            cachedVer: stage0Memo.cachedVer, cachedFfi: stage0Memo.cachedFfi,
            cachedLinkerVer: stage0Memo.cachedLinkerVer, torn: false }
        else EMPTY_STAT
      else EMPTY_STAT
    all {
      stepCount < MAX_STEPS,
      stepCount' = stepCount + 1,
      nowSec' = nowSec,
      coarseMode' = (mode == 0),
      fileState' = nf,
      shardCache' = shardCache,
      stage0Memo' = nextS0Memo,
      bundleMemo' = EMPTY_STAT,
      lastServedVer' = nf.ver,
      lastServedFfi' = simdClassifyFfi(nf.hasFfi),
      lastServedLinker' = nf.linkerVer,
      lastShardTornRead' = false,
      modVer' = modVer,
      extDepVer' = extDepVer,
      builtModVer' = builtModVer,
      builtExtVer' = builtExtVer,
      savedWitnessRoot' = savedWitnessRoot,
      lastSkippedNoop' = false,
      lastRebuiltSet' = lastRebuiltSet,
    }
  }

  // Action 5: Stage-0 CAS Hit materializes file & seeds Stage-1/2 `scm-info-memo`,
  //           and Stage-1/2 CAS Hit seeds Bundle `linker-info-memo`
  action casMaterializeAndSeed = {
    val f = fileState
    val scannedFfi = simdClassifyFfi(f.hasFfi)
    val s0Entry: StatEntry = {
      present: true, sz: f.sz, mtSec: f.mtSec, mtNsec: f.mtNsec, ino: f.ino,
      cachedVer: f.ver, cachedFfi: scannedFfi, cachedLinkerVer: f.linkerVer, torn: false
    }
    val bEntry: StatEntry = {
      present: true, sz: f.sz, mtSec: f.mtSec, mtNsec: f.mtNsec, ino: f.ino,
      cachedVer: f.ver, cachedFfi: scannedFfi,
      cachedLinkerVer: if (FAULT_MODE == 4) (f.linkerVer + 99) else f.linkerVer,
      torn: false
    }
    all {
      stepCount < MAX_STEPS,
      stepCount' = stepCount + 1,
      nowSec' = nowSec,
      coarseMode' = coarseMode,
      fileState' = f,
      shardCache' = shardCache,
      stage0Memo' = s0Entry,
      bundleMemo' = bEntry,
      lastServedVer' = s0Entry.cachedVer,
      lastServedFfi' = s0Entry.cachedFfi,
      lastServedLinker' = bEntry.cachedLinkerVer,
      lastShardTornRead' = false,
      modVer' = modVer,
      extDepVer' = extDepVer,
      builtModVer' = builtModVer,
      builtExtVer' = builtExtVer,
      savedWitnessRoot' = savedWitnessRoot,
      lastSkippedNoop' = false,
      lastRebuiltSet' = lastRebuiltSet,
    }
  }

  // Action 6: Consume Stage-0 / Bundle seeded memo
  action consumeSeededMemos = {
    val f = fileState
    val s0Hit = statEntryMatches(stage0Memo, f, nowSec)
    val bHit  = statEntryMatches(bundleMemo, f, nowSec)
    all {
      stepCount < MAX_STEPS,
      stepCount' = stepCount + 1,
      nowSec' = nowSec,
      coarseMode' = coarseMode,
      fileState' = f,
      shardCache' = shardCache,
      stage0Memo' = stage0Memo,
      bundleMemo' = bundleMemo,
      lastServedVer' = if (s0Hit) stage0Memo.cachedVer else f.ver,
      lastServedFfi' = if (s0Hit) stage0Memo.cachedFfi else simdClassifyFfi(f.hasFfi),
      lastServedLinker' = if (bHit) bundleMemo.cachedLinkerVer else f.linkerVer,
      lastShardTornRead' = false,
      modVer' = modVer,
      extDepVer' = extDepVer,
      builtModVer' = builtModVer,
      builtExtVer' = builtExtVer,
      savedWitnessRoot' = savedWitnessRoot,
      lastSkippedNoop' = false,
      lastRebuiltSet' = lastRebuiltSet,
    }
  }

  // Action 7: Edit a package module `u` or external dependency root, then run WitnessTree build
  action editModule(u: int): bool = {
    val nv = if (modVer.get(u) == 1) 2 else 1
    all {
      stepCount < MAX_STEPS,
      stepCount' = stepCount + 1,
      nowSec' = nowSec,
      coarseMode' = coarseMode,
      fileState' = fileState,
      shardCache' = shardCache,
      stage0Memo' = stage0Memo,
      bundleMemo' = bundleMemo,
      lastServedVer' = fileState.ver,
      lastServedFfi' = simdClassifyFfi(fileState.hasFfi),
      lastServedLinker' = fileState.linkerVer,
      lastShardTornRead' = false,
      modVer' = modVer.set(u, nv),
      extDepVer' = extDepVer,
      builtModVer' = builtModVer,
      builtExtVer' = builtExtVer,
      savedWitnessRoot' = savedWitnessRoot,
      lastSkippedNoop' = false,
      lastRebuiltSet' = Set(),
    }
  }

  action editExternalDep = {
    val ne = if (extDepVer == 1) 2 else 1
    all {
      stepCount < MAX_STEPS,
      stepCount' = stepCount + 1,
      nowSec' = nowSec,
      coarseMode' = coarseMode,
      fileState' = fileState,
      shardCache' = shardCache,
      stage0Memo' = stage0Memo,
      bundleMemo' = bundleMemo,
      lastServedVer' = fileState.ver,
      lastServedFfi' = simdClassifyFfi(fileState.hasFfi),
      lastServedLinker' = fileState.linkerVer,
      lastShardTornRead' = false,
      modVer' = modVer,
      extDepVer' = ne,
      builtModVer' = builtModVer,
      builtExtVer' = builtExtVer,
      savedWitnessRoot' = savedWitnessRoot,
      lastSkippedNoop' = false,
      lastRebuiltSet' = Set(),
    }
  }

  // Action 8: Run WitnessTree package NO-OP check / incremental dirty-cone build
  action runWitnessBuild = {
    val curRoot = witnessHash(modVer.get(0), modVer.get(1), modVer.get(2), extDepVer)
    val noopHit = (curRoot == savedWitnessRoot)
    val diffMods = MODS.filter(u => modVer.get(u) != builtModVer.get(u))
    val cone =
      if (extDepVer != builtExtVer) MODS
      else if (FAULT_MODE == 8) diffMods // Bug M8: skips reverse dirty-cone propagation!
      else trueDirtyCone(diffMods)
    val nextBuilt =
      if (noopHit) builtModVer
      else MODS.mapBy(u => if (cone.contains(u)) modVer.get(u) else builtModVer.get(u))
    val nextBuiltExt = if (noopHit) builtExtVer else extDepVer
    all {
      stepCount < MAX_STEPS,
      stepCount' = stepCount + 1,
      nowSec' = nowSec,
      coarseMode' = coarseMode,
      fileState' = fileState,
      shardCache' = shardCache,
      stage0Memo' = stage0Memo,
      bundleMemo' = bundleMemo,
      lastServedVer' = fileState.ver,
      lastServedFfi' = simdClassifyFfi(fileState.hasFfi),
      lastServedLinker' = fileState.linkerVer,
      lastShardTornRead' = false,
      modVer' = modVer,
      extDepVer' = extDepVer,
      builtModVer' = nextBuilt,
      builtExtVer' = nextBuiltExt,
      savedWitnessRoot' = if (noopHit) savedWitnessRoot else curRoot,
      lastSkippedNoop' = noopHit,
      lastRebuiltSet' = if (noopHit) Set() else cone,
    }
  }

  action step = any {
    tickClock,
    persistStatShard,
    lookupStatShard,
    nondet m = Set(0, 1, 2).oneOf()
    mutateFile(m),
    casMaterializeAndSeed,
    consumeSeededMemos,
    nondet u = MODS.oneOf()
    editModule(u),
    editExternalDep,
    runWitnessBuild,
  }

  // -------------------------------------------------------------------------
  // 5 Formal Safety Invariants
  // -------------------------------------------------------------------------

  // 1. Stat-cache NEVER returns stale content digest on hit
  val inv_ZeroStaleDigestOnStatCacheHit: bool =
    lastServedVer == fileState.ver

  // 2. Manifest-propagated Stage-0 -> Stage-1/2 -> Bundle memos are exact
  val inv_ManifestPropagatedMemoExact: bool =
    lastServedLinker == fileState.linkerVer

  // 3. Native C SIMD marker scanner agrees 100% with exact reference oracle
  val inv_SimdScannerExactEquivalence: bool =
    lastServedFfi == fileState.hasFfi

  // 4. Atomic tmp+rename shard writes never expose torn reads
  val inv_AtomicShardPublishNoTornRead: bool =
    not(lastShardTornRead)

  // 5. WitnessTree NO-OP is sound (only skips when clean) & dirty-cone covers all affected modules
  val inv_WitnessTreePkgNoopSoundAndExactDirtyCone: bool = {
    val noopSound =
      lastSkippedNoop implies (modVer == builtModVer and extDepVer == builtExtVer)
    val coneSound =
      (lastRebuiltSet != Set()) implies (
        // After a rebuild, every module in the true dirty cone of any changed input is up-to-date
        MODS.forall(u =>
          (modVer.get(u) == builtModVer.get(u)) and
          // Every consumer of a rebuilt module was ALSO rebuilt!
          MODS.forall(v => (lastRebuiltSet.contains(u) and u <= v) implies lastRebuiltSet.contains(v))
        )
      )
    noopSound and coneSound
  }

  val inv_All: bool =
    inv_ZeroStaleDigestOnStatCacheHit and
    inv_ManifestPropagatedMemoExact and
    inv_SimdScannerExactEquivalence and
    inv_AtomicShardPublishNoTornRead and
    inv_WitnessTreePkgNoopSoundAndExactDirtyCone
}

module zero_disk_read_cas_pipeline_and_stat_index_pos {
  import zero_disk_read_cas_pipeline_and_stat_index(MAX_STEPS = 4, FAULT_MODE = 0).*
}

module zero_disk_read_cas_pipeline_and_stat_index_sim {
  import zero_disk_read_cas_pipeline_and_stat_index(MAX_STEPS = 40, FAULT_MODE = 0).*
}

module M1_StatCacheIgnoresCoarseRacyGuard {
  import zero_disk_read_cas_pipeline_and_stat_index(MAX_STEPS = 4, FAULT_MODE = 1).*
}

module M2_StatCacheIgnoresInodeChange {
  import zero_disk_read_cas_pipeline_and_stat_index(MAX_STEPS = 4, FAULT_MODE = 2).*
}

module M3_Stage0SeedSkipsAfterLocalOverwrite {
  import zero_disk_read_cas_pipeline_and_stat_index(MAX_STEPS = 4, FAULT_MODE = 3).*
}

module M4_BundleSeedOmitsLinkerInfoMismatch {
  import zero_disk_read_cas_pipeline_and_stat_index(MAX_STEPS = 4, FAULT_MODE = 4).*
}

module M5_SimdScannerFalseNegativeFfi {
  import zero_disk_read_cas_pipeline_and_stat_index(MAX_STEPS = 4, FAULT_MODE = 5).*
}

module M6_NonAtomicShardTornWrite {
  import zero_disk_read_cas_pipeline_and_stat_index(MAX_STEPS = 4, FAULT_MODE = 6).*
}

module M7_WitnessNoopIgnoresExternalDepChange {
  import zero_disk_read_cas_pipeline_and_stat_index(MAX_STEPS = 4, FAULT_MODE = 7).*
}

module M8_WitnessDirtyConeOmitsTransitiveConsumer {
  import zero_disk_read_cas_pipeline_and_stat_index(MAX_STEPS = 4, FAULT_MODE = 8).*
}
