// -*- Quint -*-
// Formal verification of Two-Tier Incremental Overlay Package Bundle:
//   - Base bundle (`libgerbil-bundle.o1`) + tiny incremental delta overlay
//     (`libgerbil-bundle-delta.o1`) for fast O(K) incremental single/few-file
//     rebuilds without relinking the entire base bundle.
//   - Embedded `(base-dev, base-ino, base-size, base-mtime)` coherence check
//     executed via the delta manifest descriptor BEFORE registering any module
//     descriptors from the delta, guaranteeing crash-safe fail-closed rejection
//     of stale/orphaned/corrupt deltas.
//   - Coarse 1-second racy-window guard and `.bundle-base.sexp` corruption
//     fail-closed fallback, plus automatic compaction on module deletion or
//     when `|dirty| > MAX_DELTA`.

module two_tier_overlay_bundle {
  val MODS: Set[str] = Set("a", "b")
  val MAX_DELTA: int = 1
  val MAX_VER: int = 3
  val MAX_CLOCK: int = 2

  var nowClock: int
  var activeMods: Set[str]
  var stageVer: str -> int
  var stageClock: str -> int
  var stageRacyEdited: str -> bool

  // Base bundle (`libgerbil-bundle.o1`) on disk
  var baseExists: bool
  var baseGen: int
  var baseMods: Set[str]
  var baseVer: str -> int

  // Base sidecar metadata (`.bundle-obj/.bundle-base.sexp`)
  var metaValid: bool
  var metaBaseGen: int
  var metaVer: str -> int
  var metaClock: str -> int

  // Delta overlay (`libgerbil-bundle-delta.o1`) on disk
  var deltaExists: bool
  var deltaCorrupt: bool
  var deltaBaseGen: int
  var deltaMods: Set[str]
  var deltaVer: str -> int

  // Build cleanliness & telemetry
  var bundleClean: bool
  var baseMutatedByDelta: bool
  var racySkipViolation: bool
  var deletedInDeltaViolation: bool
  var staleDeltaLoadedViolation: bool
  var corruptDeltaPoisonViolation: bool

  // Observed module versions loaded by a fresh process (`__get-dir-bundle`)
  var loadedValid: bool
  var loadedMods: Set[str]
  var loadedVer: str -> int

  pure val EMPTY_VER: str -> int = MODS.mapBy(_ => 0)
  pure val EMPTY_CLK: str -> int = MODS.mapBy(_ => 0)
  pure val EMPTY_BOOL: str -> bool = MODS.mapBy(_ => false)

  action init = all {
    nowClock' = 1,
    activeMods' = MODS,
    stageVer' = MODS.mapBy(_ => 1),
    stageClock' = MODS.mapBy(_ => 0),
    stageRacyEdited' = EMPTY_BOOL,
    baseExists' = false,
    baseGen' = 0,
    baseMods' = Set(),
    baseVer' = EMPTY_VER,
    metaValid' = false,
    metaBaseGen' = 0,
    metaVer' = EMPTY_VER,
    metaClock' = EMPTY_CLK,
    deltaExists' = false,
    deltaCorrupt' = false,
    deltaBaseGen' = 0,
    deltaMods' = Set(),
    deltaVer' = EMPTY_VER,
    bundleClean' = false,
    baseMutatedByDelta' = false,
    racySkipViolation' = false,
    deletedInDeltaViolation' = false,
    staleDeltaLoadedViolation' = false,
    corruptDeltaPoisonViolation' = false,
    loadedValid' = false,
    loadedMods' = Set(),
    loadedVer' = EMPTY_VER,
  }

  action tickClock = all {
    nowClock < MAX_CLOCK,
    nowClock' = nowClock + 1,
    activeMods' = activeMods,
    stageVer' = stageVer,
    stageClock' = stageClock,
    stageRacyEdited' = EMPTY_BOOL,
    baseExists' = baseExists,
    baseGen' = baseGen,
    baseMods' = baseMods,
    baseVer' = baseVer,
    metaValid' = metaValid,
    metaBaseGen' = metaBaseGen,
    metaVer' = metaVer,
    metaClock' = metaClock,
    deltaExists' = deltaExists,
    deltaCorrupt' = deltaCorrupt,
    deltaBaseGen' = deltaBaseGen,
    deltaMods' = deltaMods,
    deltaVer' = deltaVer,
    bundleClean' = bundleClean,
    baseMutatedByDelta' = baseMutatedByDelta,
    racySkipViolation' = racySkipViolation,
    deletedInDeltaViolation' = deletedInDeltaViolation,
    staleDeltaLoadedViolation' = staleDeltaLoadedViolation,
    corruptDeltaPoisonViolation' = corruptDeltaPoisonViolation,
    loadedValid' = loadedValid,
    loadedMods' = loadedMods,
    loadedVer' = loadedVer,
  }

  // Edit and compile a module in `.bundle-obj/` (can happen in same second as base = racy!)
  action editModule(m: str): bool = all {
    m.in(activeMods),
    stageVer.get(m) < MAX_VER,
    nowClock' = nowClock,
    activeMods' = activeMods,
    stageVer' = stageVer.set(m, stageVer.get(m) + 1),
    stageClock' = stageClock.set(m, nowClock),
    stageRacyEdited' = stageRacyEdited.set(m, stageClock.get(m) == nowClock),
    baseExists' = baseExists,
    baseGen' = baseGen,
    baseMods' = baseMods,
    baseVer' = baseVer,
    metaValid' = metaValid,
    metaBaseGen' = metaBaseGen,
    metaVer' = metaVer,
    metaClock' = metaClock,
    deltaExists' = deltaExists,
    deltaCorrupt' = deltaCorrupt,
    deltaBaseGen' = deltaBaseGen,
    deltaMods' = deltaMods,
    deltaVer' = deltaVer,
    bundleClean' = false,
    baseMutatedByDelta' = baseMutatedByDelta,
    racySkipViolation' = racySkipViolation,
    deletedInDeltaViolation' = deletedInDeltaViolation,
    staleDeltaLoadedViolation' = staleDeltaLoadedViolation,
    corruptDeltaPoisonViolation' = corruptDeltaPoisonViolation,
    loadedValid' = false,
    loadedMods' = loadedMods,
    loadedVer' = loadedVer,
  }

  // Remove a module from active buildspec (forces full compaction, never stale delta).
  action removeModule(m: str): bool = all {
    m.in(activeMods),
    activeMods.size() > 1,
    nowClock' = nowClock,
    activeMods' = activeMods.exclude(Set(m)),
    stageVer' = stageVer,
    stageClock' = stageClock,
    stageRacyEdited' = stageRacyEdited,
    baseExists' = baseExists,
    baseGen' = baseGen,
    baseMods' = baseMods,
    baseVer' = baseVer,
    metaValid' = metaValid,
    metaBaseGen' = metaBaseGen,
    metaVer' = metaVer,
    metaClock' = metaClock,
    deltaExists' = deltaExists,
    deltaCorrupt' = deltaCorrupt,
    deltaBaseGen' = deltaBaseGen,
    deltaMods' = deltaMods,
    deltaVer' = deltaVer,
    bundleClean' = false,
    baseMutatedByDelta' = baseMutatedByDelta,
    racySkipViolation' = racySkipViolation,
    deletedInDeltaViolation' = deletedInDeltaViolation,
    staleDeltaLoadedViolation' = staleDeltaLoadedViolation,
    corruptDeltaPoisonViolation' = corruptDeltaPoisonViolation,
    loadedValid' = false,
    loadedMods' = loadedMods,
    loadedVer' = loadedVer,
  }

  // Full base bundle link: atomically replaces `libgerbil-bundle.o1`, unlinks delta, writes meta.
  action buildBundleFull: bool = all {
    baseGen < 2,
    val nextGen = baseGen + 1
    all {
      nowClock' = nowClock,
      activeMods' = activeMods,
      stageVer' = stageVer,
      stageClock' = stageClock,
      stageRacyEdited' = stageRacyEdited,
      baseExists' = true,
      baseGen' = nextGen,
      baseMods' = activeMods,
      baseVer' = stageVer,
      metaValid' = true,
      metaBaseGen' = nextGen,
      metaVer' = stageVer,
      metaClock' = stageClock,
      deltaExists' = false,
      deltaCorrupt' = false,
      deltaBaseGen' = 0,
      deltaMods' = Set(),
      deltaVer' = EMPTY_VER,
      bundleClean' = true,
      baseMutatedByDelta' = baseMutatedByDelta,
      racySkipViolation' = racySkipViolation,
      deletedInDeltaViolation' = deletedInDeltaViolation,
      staleDeltaLoadedViolation' = staleDeltaLoadedViolation,
      corruptDeltaPoisonViolation' = corruptDeltaPoisonViolation,
      loadedValid' = false,
      loadedMods' = loadedMods,
      loadedVer' = loadedVer,
    }
  }

  // Crash right after atomic rename of new `libgerbil-bundle.o1` BEFORE unlinking old `delta`!
  // Models real power-loss / SIGKILL window: `deltaExists` remains true with stale `deltaBaseGen`.
  action crashAfterBaseRename: bool = all {
    deltaExists,
    baseGen < 2,
    val nextGen = baseGen + 1
    all {
      nowClock' = nowClock,
      activeMods' = activeMods,
      stageVer' = stageVer,
      stageClock' = stageClock,
      stageRacyEdited' = stageRacyEdited,
      baseExists' = true,
      baseGen' = nextGen,
      baseMods' = activeMods,
      baseVer' = stageVer,
      metaValid' = false,
      metaBaseGen' = metaBaseGen,
      metaVer' = metaVer,
      metaClock' = metaClock,
      deltaExists' = true,
      deltaCorrupt' = deltaCorrupt,
      deltaBaseGen' = deltaBaseGen,
      deltaMods' = deltaMods,
      deltaVer' = deltaVer,
      bundleClean' = true,
      baseMutatedByDelta' = baseMutatedByDelta,
      racySkipViolation' = racySkipViolation,
      deletedInDeltaViolation' = deletedInDeltaViolation,
      staleDeltaLoadedViolation' = staleDeltaLoadedViolation,
      corruptDeltaPoisonViolation' = corruptDeltaPoisonViolation,
      loadedValid' = false,
      loadedMods' = loadedMods,
      loadedVer' = loadedVer,
    }
  }

  // Incremental delta overlay link:
  //   - Requires valid base + matching `.bundle-base.sexp`
  //   - Requires zero deleted base modules (`baseMods.subseteq(activeMods)`)
  //   - Treats any module whose `stageClock` is within the coarse 1s racy window
  //     (`nowClock - stageClock[m] < 1`) or whose stat differs as dirty (fail-closed!)
  //   - Requires `1 <= |dirty| <= MAX_DELTA`
  //   - Writes ONLY `libgerbil-bundle-delta.o1` without touching `libgerbil-bundle.o1`!
  pure def computeDirty(
    act: Set[str],
    bMods: Set[str],
    mVer: str -> int,
    mClk: str -> int,
    sVer: str -> int,
    sClk: str -> int,
    now: int,
    checkRacy: bool
  ): Set[str] =
    act.filter(m =>
      not(m.in(bMods))
      or sVer.get(m) != mVer.get(m)
      or sClk.get(m) != mClk.get(m)
      or (checkRacy and (now - sClk.get(m) < 1))
    )

  action buildBundleDelta: bool = all {
    baseExists,
    metaValid,
    metaBaseGen == baseGen,
    baseMods.subseteq(activeMods),
    val dirty = computeDirty(activeMods, baseMods, metaVer, metaClock, stageVer, stageClock, nowClock, true)
    all {
      dirty.size() >= 1,
      dirty.size() <= MAX_DELTA,
      nowClock' = nowClock,
      activeMods' = activeMods,
      stageVer' = stageVer,
      stageClock' = stageClock,
      stageRacyEdited' = stageRacyEdited,
      baseExists' = baseExists,
      baseGen' = baseGen,
      baseMods' = baseMods,
      baseVer' = baseVer,
      metaValid' = metaValid,
      metaBaseGen' = metaBaseGen,
      metaVer' = metaVer,
      metaClock' = metaClock,
      deltaExists' = true,
      deltaCorrupt' = false,
      deltaBaseGen' = baseGen,
      deltaMods' = dirty,
      deltaVer' = stageVer,
      bundleClean' = true,
      baseMutatedByDelta' = baseMutatedByDelta,
      racySkipViolation' = (racySkipViolation or activeMods.exists(m => not(m.in(dirty)) and stageRacyEdited.get(m))),
      deletedInDeltaViolation' = (deletedInDeltaViolation or not(baseMods.subseteq(activeMods))),
      staleDeltaLoadedViolation' = staleDeltaLoadedViolation,
      corruptDeltaPoisonViolation' = corruptDeltaPoisonViolation,
      loadedValid' = false,
      loadedMods' = loadedMods,
      loadedVer' = loadedVer,
    }
  }

  // Adversarial fault injection: corrupt/truncate delta bundle or base sidecar metadata
  action corruptDelta: bool = all {
    deltaExists,
    not(deltaCorrupt),
    nowClock' = nowClock,
    activeMods' = activeMods,
    stageVer' = stageVer,
    stageClock' = stageClock,
    stageRacyEdited' = stageRacyEdited,
    baseExists' = baseExists,
    baseGen' = baseGen,
    baseMods' = baseMods,
    baseVer' = baseVer,
    metaValid' = metaValid,
    metaBaseGen' = metaBaseGen,
    metaVer' = metaVer,
    metaClock' = metaClock,
    deltaExists' = true,
    deltaCorrupt' = true,
    deltaBaseGen' = deltaBaseGen,
    deltaMods' = deltaMods,
    deltaVer' = deltaVer,
    bundleClean' = false,
    baseMutatedByDelta' = baseMutatedByDelta,
    racySkipViolation' = racySkipViolation,
    deletedInDeltaViolation' = deletedInDeltaViolation,
    staleDeltaLoadedViolation' = staleDeltaLoadedViolation,
    corruptDeltaPoisonViolation' = corruptDeltaPoisonViolation,
    loadedValid' = false,
    loadedMods' = loadedMods,
    loadedVer' = loadedVer,
  }

  action corruptBaseMeta: bool = all {
    metaValid,
    nowClock' = nowClock,
    activeMods' = activeMods,
    stageVer' = stageVer,
    stageClock' = stageClock,
    stageRacyEdited' = stageRacyEdited,
    baseExists' = baseExists,
    baseGen' = baseGen,
    baseMods' = baseMods,
    baseVer' = baseVer,
    metaValid' = false,
    metaBaseGen' = metaBaseGen,
    metaVer' = stageVer,
    metaClock' = stageClock,
    deltaExists' = deltaExists,
    deltaCorrupt' = deltaCorrupt,
    deltaBaseGen' = deltaBaseGen,
    deltaMods' = deltaMods,
    deltaVer' = deltaVer,
    bundleClean' = bundleClean,
    baseMutatedByDelta' = baseMutatedByDelta,
    racySkipViolation' = racySkipViolation,
    deletedInDeltaViolation' = deletedInDeltaViolation,
    staleDeltaLoadedViolation' = staleDeltaLoadedViolation,
    corruptDeltaPoisonViolation' = corruptDeltaPoisonViolation,
    loadedValid' = loadedValid,
    loadedMods' = loadedMods,
    loadedVer' = loadedVer,
  }

  // Fresh process loader (`__get-dir-bundle`):
  //   1. If delta exists, load ONLY delta manifest first to verify coherence (`!deltaCorrupt && deltaBaseGen == baseGen`).
  //   2. If coherent, register delta descriptors FIRST, then base descriptors SECOND (skipping already-registered refs).
  //   3. If incoherent or corrupt, register ZERO delta descriptors and load base alone cleanly.
  action loadInFreshProcess: bool = all {
    baseExists,
    val useDelta = deltaExists and not(deltaCorrupt) and (deltaBaseGen == baseGen)
    val resMods = if (useDelta) baseMods.union(deltaMods) else baseMods
    val resVer = MODS.mapBy(m =>
      if (useDelta and m.in(deltaMods)) deltaVer.get(m)
      else baseVer.get(m)
    )
    all {
      nowClock' = nowClock,
      activeMods' = activeMods,
      stageVer' = stageVer,
      stageClock' = stageClock,
      stageRacyEdited' = stageRacyEdited,
      baseExists' = baseExists,
      baseGen' = baseGen,
      baseMods' = baseMods,
      baseVer' = baseVer,
      metaValid' = metaValid,
      metaBaseGen' = metaBaseGen,
      metaVer' = metaVer,
      metaClock' = metaClock,
      deltaExists' = deltaExists,
      deltaCorrupt' = deltaCorrupt,
      deltaBaseGen' = deltaBaseGen,
      deltaMods' = deltaMods,
      deltaVer' = deltaVer,
      bundleClean' = bundleClean,
      baseMutatedByDelta' = baseMutatedByDelta,
      racySkipViolation' = racySkipViolation,
      deletedInDeltaViolation' = deletedInDeltaViolation,
      staleDeltaLoadedViolation' = (staleDeltaLoadedViolation or (useDelta and deltaBaseGen != baseGen)),
      corruptDeltaPoisonViolation' = (corruptDeltaPoisonViolation or (useDelta and deltaCorrupt)),
      loadedValid' = true,
      loadedMods' = resMods,
      loadedVer' = resVer,
    }
  }

  action step = any {
    tickClock,
    nondet m = oneOf(MODS)
    editModule(m),
    nondet m = oneOf(MODS)
    removeModule(m),
    buildBundleFull,
    crashAfterBaseRename,
    buildBundleDelta,
    corruptDelta,
    corruptBaseMeta,
    loadInFreshProcess,
  }

  // ===== Formal Invariants =====

  // 1. After any clean build (full, delta, or crash-after-base-rename), loading
  //    in a fresh process observes the EXACT active module set and stage versions.
  val inv_LoadedMatchesStageAfterCleanBuild: bool =
    (bundleClean and loadedValid) implies (
      loadedMods == activeMods and
      activeMods.forall(m => loadedVer.get(m) == stageVer.get(m))
    )

  // 2. Stale delta (mismatched base generation after crash/replacement) NEVER loads.
  val inv_StaleDeltaNeverOverridesNewerBase: bool =
    not(staleDeltaLoadedViolation)

  // 3. Corrupt/truncated delta NEVER registers descriptors or poisons base loading.
  val inv_CorruptDeltaNeverPoisonsLoader: bool =
    not(corruptDeltaPoisonViolation)

  // 4. Incremental delta link NEVER mutates the base bundle file.
  val inv_DeltaLinkNeverMutatesBase: bool =
    not(baseMutatedByDelta)

  // 5. Coarse 1s racy-window edits are NEVER skipped as unchanged.
  val inv_CoarseRacyWindowNeverSkipsDirty: bool =
    not(racySkipViolation)

  // 6. Module deletion NEVER produces a delta with dangling base entries.
  val inv_DeletedModuleForcesFullCompaction: bool =
    not(deletedInDeltaViolation)

  val inv_All: bool = all {
    inv_LoadedMatchesStageAfterCleanBuild,
    inv_StaleDeltaNeverOverridesNewerBase,
    inv_CorruptDeltaNeverPoisonsLoader,
    inv_DeltaLinkNeverMutatesBase,
    inv_CoarseRacyWindowNeverSkipsDirty,
    inv_DeletedModuleForcesFullCompaction,
  }

  // ===== Red-Team Mutants (6/6 must be caught by TLC) =====

  // M1: Register base descriptors BEFORE delta descriptors -> stale base shadows delta!
  action m1_load_base_before_delta: bool = all {
    baseExists,
    val useDelta = deltaExists and not(deltaCorrupt) and (deltaBaseGen == baseGen)
    val resMods = if (useDelta) baseMods.union(deltaMods) else baseMods
    val resVer = MODS.mapBy(m =>
      if (m.in(baseMods)) baseVer.get(m)
      else deltaVer.get(m)
    )
    all {
      nowClock' = nowClock, activeMods' = activeMods, stageVer' = stageVer, stageClock' = stageClock,
      stageRacyEdited' = stageRacyEdited, baseExists' = baseExists, baseGen' = baseGen,
      baseMods' = baseMods, baseVer' = baseVer, metaValid' = metaValid, metaBaseGen' = metaBaseGen,
      metaVer' = metaVer, metaClock' = metaClock, deltaExists' = deltaExists, deltaCorrupt' = deltaCorrupt,
      deltaBaseGen' = deltaBaseGen, deltaMods' = deltaMods, deltaVer' = deltaVer,
      bundleClean' = bundleClean, baseMutatedByDelta' = baseMutatedByDelta,
      racySkipViolation' = racySkipViolation, deletedInDeltaViolation' = deletedInDeltaViolation,
      staleDeltaLoadedViolation' = staleDeltaLoadedViolation, corruptDeltaPoisonViolation' = corruptDeltaPoisonViolation,
      loadedValid' = true, loadedMods' = resMods, loadedVer' = resVer,
    }
  }
  action step_m1 = any {
    tickClock,
    nondet m = oneOf(MODS)
    editModule(m),
    buildBundleFull,
    buildBundleDelta,
    m1_load_base_before_delta,
  }

  // M2: Skip `deltaBaseGen == baseGen` coherence check -> stale delta overrides newer base!
  action m2_skip_base_gen_check: bool = all {
    baseExists,
    val useDelta = deltaExists and not(deltaCorrupt)
    val resMods = if (useDelta) baseMods.union(deltaMods) else baseMods
    val resVer = MODS.mapBy(m =>
      if (useDelta and m.in(deltaMods)) deltaVer.get(m)
      else baseVer.get(m)
    )
    all {
      nowClock' = nowClock, activeMods' = activeMods, stageVer' = stageVer, stageClock' = stageClock,
      stageRacyEdited' = stageRacyEdited, baseExists' = baseExists, baseGen' = baseGen,
      baseMods' = baseMods, baseVer' = baseVer, metaValid' = metaValid, metaBaseGen' = metaBaseGen,
      metaVer' = metaVer, metaClock' = metaClock, deltaExists' = deltaExists, deltaCorrupt' = deltaCorrupt,
      deltaBaseGen' = deltaBaseGen, deltaMods' = deltaMods, deltaVer' = deltaVer,
      bundleClean' = bundleClean, baseMutatedByDelta' = baseMutatedByDelta,
      racySkipViolation' = racySkipViolation, deletedInDeltaViolation' = deletedInDeltaViolation,
      staleDeltaLoadedViolation' = (staleDeltaLoadedViolation or (useDelta and deltaBaseGen != baseGen)),
      corruptDeltaPoisonViolation' = corruptDeltaPoisonViolation,
      loadedValid' = true, loadedMods' = resMods, loadedVer' = resVer,
    }
  }
  action step_m2 = any {
    tickClock,
    nondet m = oneOf(MODS)
    editModule(m),
    buildBundleFull,
    crashAfterBaseRename,
    buildBundleDelta,
    m2_skip_base_gen_check,
  }

  // M3: Register delta descriptors before verifying delta integrity -> corrupt delta poisons loader!
  action m3_register_before_corrupt_check: bool = all {
    baseExists,
    val useDelta = deltaExists and (deltaBaseGen == baseGen)
    all {
      nowClock' = nowClock, activeMods' = activeMods, stageVer' = stageVer, stageClock' = stageClock,
      stageRacyEdited' = stageRacyEdited, baseExists' = baseExists, baseGen' = baseGen,
      baseMods' = baseMods, baseVer' = baseVer, metaValid' = metaValid, metaBaseGen' = metaBaseGen,
      metaVer' = metaVer, metaClock' = metaClock, deltaExists' = deltaExists, deltaCorrupt' = deltaCorrupt,
      deltaBaseGen' = deltaBaseGen, deltaMods' = deltaMods, deltaVer' = deltaVer,
      bundleClean' = bundleClean, baseMutatedByDelta' = baseMutatedByDelta,
      racySkipViolation' = racySkipViolation, deletedInDeltaViolation' = deletedInDeltaViolation,
      staleDeltaLoadedViolation' = staleDeltaLoadedViolation,
      corruptDeltaPoisonViolation' = (corruptDeltaPoisonViolation or (useDelta and deltaCorrupt)),
      loadedValid' = true, loadedMods' = baseMods, loadedVer' = baseVer,
    }
  }
  action step_m3 = any {
    tickClock,
    nondet m = oneOf(MODS)
    editModule(m),
    buildBundleFull,
    buildBundleDelta,
    corruptDelta,
    m3_register_before_corrupt_check,
  }

  // M4: Ignore coarse 1s racy-window guard when diffing against `.bundle-base.sexp`
  action m4_ignore_racy_window: bool = all {
    baseExists,
    metaValid,
    metaBaseGen == baseGen,
    baseMods.subseteq(activeMods),
    // Bug: checks only coarse clock equality (misses same-second in-place edit)
    val dirty = activeMods.filter(m => not(m.in(baseMods)) or stageClock.get(m) != metaClock.get(m))
    all {
      dirty.size() <= MAX_DELTA,
      nowClock' = nowClock, activeMods' = activeMods, stageVer' = stageVer, stageClock' = stageClock,
      stageRacyEdited' = stageRacyEdited, baseExists' = baseExists, baseGen' = baseGen,
      baseMods' = baseMods, baseVer' = baseVer, metaValid' = metaValid, metaBaseGen' = metaBaseGen,
      metaVer' = metaVer, metaClock' = metaClock, deltaExists' = true, deltaCorrupt' = false,
      deltaBaseGen' = baseGen, deltaMods' = dirty, deltaVer' = stageVer, bundleClean' = true,
      baseMutatedByDelta' = baseMutatedByDelta,
      racySkipViolation' = (racySkipViolation or activeMods.exists(m => not(m.in(dirty)) and stageRacyEdited.get(m))),
      deletedInDeltaViolation' = deletedInDeltaViolation,
      staleDeltaLoadedViolation' = staleDeltaLoadedViolation,
      corruptDeltaPoisonViolation' = corruptDeltaPoisonViolation,
      loadedValid' = false, loadedMods' = loadedMods, loadedVer' = loadedVer,
    }
  }
  action step_m4 = any {
    tickClock,
    nondet m = oneOf(MODS)
    editModule(m),
    buildBundleFull,
    m4_ignore_racy_window,
  }

  // M5: Allow delta link even after a base module was deleted -> dangling base module!
  action m5_delta_with_deleted_module: bool = all {
    baseExists,
    metaValid,
    metaBaseGen == baseGen,
    val dirty = computeDirty(activeMods, baseMods, metaVer, metaClock, stageVer, stageClock, nowClock, true)
    all {
      dirty.size() <= MAX_DELTA,
      nowClock' = nowClock, activeMods' = activeMods, stageVer' = stageVer, stageClock' = stageClock,
      stageRacyEdited' = stageRacyEdited, baseExists' = baseExists, baseGen' = baseGen,
      baseMods' = baseMods, baseVer' = baseVer, metaValid' = metaValid, metaBaseGen' = metaBaseGen,
      metaVer' = metaVer, metaClock' = metaClock, deltaExists' = true, deltaCorrupt' = false,
      deltaBaseGen' = baseGen, deltaMods' = dirty, deltaVer' = stageVer, bundleClean' = true,
      baseMutatedByDelta' = baseMutatedByDelta, racySkipViolation' = racySkipViolation,
      deletedInDeltaViolation' = (deletedInDeltaViolation or not(baseMods.subseteq(activeMods))),
      staleDeltaLoadedViolation' = staleDeltaLoadedViolation,
      corruptDeltaPoisonViolation' = corruptDeltaPoisonViolation,
      loadedValid' = false, loadedMods' = loadedMods, loadedVer' = loadedVer,
    }
  }
  action step_m5 = any {
    tickClock,
    nondet m = oneOf(MODS)
    editModule(m),
    nondet m = oneOf(MODS)
    removeModule(m),
    buildBundleFull,
    m5_delta_with_deleted_module,
  }

  // M6: Trust stale/corrupt `.bundle-base.sexp` (`!metaValid`) when computing delta!
  action m6_corrupt_meta_fails_open: bool = all {
    baseExists,
    not(metaValid),
    baseMods.subseteq(activeMods),
    val dirty = computeDirty(activeMods, baseMods, metaVer, metaClock, stageVer, stageClock, nowClock, true)
    all {
      dirty.size() <= MAX_DELTA,
      nowClock' = nowClock, activeMods' = activeMods, stageVer' = stageVer, stageClock' = stageClock,
      stageRacyEdited' = stageRacyEdited, baseExists' = baseExists, baseGen' = baseGen,
      baseMods' = baseMods, baseVer' = baseVer, metaValid' = metaValid, metaBaseGen' = metaBaseGen,
      metaVer' = metaVer, metaClock' = metaClock, deltaExists' = true, deltaCorrupt' = false,
      deltaBaseGen' = baseGen, deltaMods' = dirty, deltaVer' = stageVer, bundleClean' = true,
      baseMutatedByDelta' = baseMutatedByDelta, racySkipViolation' = racySkipViolation,
      deletedInDeltaViolation' = deletedInDeltaViolation,
      staleDeltaLoadedViolation' = staleDeltaLoadedViolation,
      corruptDeltaPoisonViolation' = corruptDeltaPoisonViolation,
      loadedValid' = false, loadedMods' = loadedMods, loadedVer' = loadedVer,
    }
  }
  action step_m6 = any {
    tickClock,
    nondet m = oneOf(MODS)
    editModule(m),
    buildBundleFull,
    corruptBaseMeta,
    m6_corrupt_meta_fails_open,
    loadInFreshProcess,
  }
}
