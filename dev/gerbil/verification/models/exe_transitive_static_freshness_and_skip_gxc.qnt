// -*- mode: quint -*-
// Model 62 (M28): Transitive Static Runtime Freshness & Completion Barrier for `exe:` Specs
// Under Library Early-Cutoff + Sound `skip-gxc?` Fast Relink (`src/std/make.ss`).
//
// Fixes a critical soundness bug discovered in `:std/make`:
//   Under early-cutoff, editing a library's runtime body (`m0`) updates `static/<m0>.scm`
//   while preserving `m0.ssi` / `m0.ssxi.ss` timestamps (so intermediate libraries `m1..mK`
//   rightly skip recompilation). Previously, `exe:` specs only waited on direct imports and
//   only checked direct `.ssi`/`.ssxi.ss` timestamps, leaving the executable binary SILENTLY
//   STALE on both direct and transitive library body edits!
//
// Parameterized by `(N_WORKERS, N_DEPTH)`:
//   - Exhaustive TLC: `N_WORKERS=2, N_DEPTH=3` (chain `m0 -> m1 -> m2 -> main -> exe`)
//   - Oversubscribed 1,000,000-trace (1M) 8-shard simulation: `N_WORKERS=12, N_DEPTH=6`.

module exe_transitive_static_freshness_and_skip_gxc {
  const N_WORKERS: int
  const N_DEPTH: int

  pure val LIBS: Set[int] = 0.to(N_DEPTH - 1)
  pure val LAST_LIB: int = N_DEPTH - 1

  type State = {
    // Source state before build (epoch 0 = previous clean build; epoch 1 = edited)
    libBodyVer: int -> int,
    libIfaceVer: int -> int,
    mainBodyVer: int,
    forceBuild: bool,
    fpoMode: bool,
    editsDone: int,
    // Disk artifact timestamps (0 = baseline build, 1 = updated in this build)
    diskSsiTs: int -> int,
    diskStaticTs: int -> int,
    diskMainStaticTs: int,
    diskExeBinTs: int,
    // Per-build memoized static-dep timestamp cache (`-1` = uncached, `0/1` = cached ts)
    staticTsCache: int -> int,
    // Execution state
    buildStarted: bool,
    libDone: int -> bool,
    libDoneCount: int,
    libRebuilt: int -> bool,
    exeFreshnessChecked: bool,
    exeCheckedEarly: bool,
    staleTsCacheRead: bool,
    exeNeedsRelink: bool,
    exeSkipGxc: bool,
    skipGxcIllegal: bool,
    mainGxcCount: int,
    exeRelinkCount: int,
    exeDone: bool,
    // Embedded runtime versions actually linked into the resulting executable binary
    exeEmbeddedLibBody: int -> int,
    exeEmbeddedMainBody: int,
    exeEmbeddedMainIface: int,
    // Red-team fault flags
    bugDirectImportsOnly: bool,
    bugSsiOnlyNotStatic: bool,
    bugRaceBeforeTransitiveDone: bool,
    bugStaleStaticTsCache: bool,
    bugSkipGxcOnMainEdit: bool,
    bugSkipGxcOnDirectIface: bool,
    bugSkipGxcOnFpoOrForce: bool,
    bugSpuriousNoOpRelink: bool
  }

  var st: State

  pure def mkState(
    forceB: bool,
    fpoM: bool,
    bDirectOnly: bool,
    bSsiOnly: bool,
    bRace: bool,
    bStaleCache: bool,
    bSkipMain: bool,
    bSkipIface: bool,
    bSkipFpoForce: bool,
    bNoOpRelink: bool
  ): State = {
    libBodyVer: LIBS.mapBy(_ => 0),
    libIfaceVer: LIBS.mapBy(_ => 0),
    mainBodyVer: 0,
    forceBuild: forceB,
    fpoMode: fpoM,
    editsDone: 0,
    diskSsiTs: LIBS.mapBy(_ => 0),
    diskStaticTs: LIBS.mapBy(_ => 0),
    diskMainStaticTs: 0,
    diskExeBinTs: 0,
    // Pre-warm cache with baseline timestamp 0 to test invalidation on rebuild
    staticTsCache: LIBS.mapBy(_ => 0),
    buildStarted: false,
    libDone: LIBS.mapBy(_ => false),
    libDoneCount: 0,
    libRebuilt: LIBS.mapBy(_ => false),
    exeFreshnessChecked: false,
    exeCheckedEarly: false,
    staleTsCacheRead: false,
    exeNeedsRelink: false,
    exeSkipGxc: false,
    skipGxcIllegal: false,
    mainGxcCount: 0,
    exeRelinkCount: 0,
    exeDone: false,
    exeEmbeddedLibBody: LIBS.mapBy(_ => 0),
    exeEmbeddedMainBody: 0,
    exeEmbeddedMainIface: 0,
    bugDirectImportsOnly: bDirectOnly,
    bugSsiOnlyNotStatic: bSsiOnly,
    bugRaceBeforeTransitiveDone: bRace,
    bugStaleStaticTsCache: bStaleCache,
    bugSkipGxcOnMainEdit: bSkipMain,
    bugSkipGxcOnDirectIface: bSkipIface,
    bugSkipGxcOnFpoOrForce: bSkipFpoForce,
    bugSpuriousNoOpRelink: bNoOpRelink
  }

  action initFixed = {
    nondet forceB = oneOf(Set(false, true))
    nondet fpoM = oneOf(Set(false, true))
    st' = mkState(forceB, fpoM, false, false, false, false, false, false, false, false)
  }

  // ---- Pre-build Source Edits ----

  // Edit runtime body of library `k` ONLY (interface `.ssi` / `.ssxi.ss` unchanged!)
  action editLibBodyOnly(k: int): bool = all {
    not(st.buildStarted),
    st.editsDone < 2,
    st.libBodyVer.get(k) == 0,
    st' = {
      ...st,
      libBodyVer: st.libBodyVer.set(k, 1),
      editsDone: st.editsDone + 1
    }
  }

  // Edit exported interface (macro/struct/inlineable) + body of library `k`
  action editLibInterface(k: int): bool = all {
    not(st.buildStarted),
    st.editsDone < 2,
    st.libIfaceVer.get(k) == 0,
    st' = {
      ...st,
      libBodyVer: st.libBodyVer.set(k, 1),
      libIfaceVer: st.libIfaceVer.set(k, 1),
      editsDone: st.editsDone + 1
    }
  }

  // Edit `main.ss` itself
  action editMainSource: bool = all {
    not(st.buildStarted),
    st.editsDone < 2,
    st.mainBodyVer == 0,
    st' = {
      ...st,
      mainBodyVer: 1,
      editsDone: st.editsDone + 1
    }
  }

  action startBuild: bool = all {
    not(st.buildStarted),
    st' = { ...st, buildStarted: true }
  }

  // ---- Concurrent Library Build Steps (`m[0] -> m[1] -> ... -> m[N_DEPTH-1]`) ----

  // Library `k` can complete in parallel once its direct upstream `k - 1` is done, OR
  // fast-path immediately if `k` and `k - 1`'s `.ssi` didn't change!
  action buildOrFastpathLib(k: int): bool = {
    val upstreamDone = if (k == 0) true else st.libDone.get(k - 1)
    val upstreamSsiNewer = if (k == 0) false else (st.diskSsiTs.get(k - 1) > st.diskSsiTs.get(k))
    val localDirty = (st.libBodyVer.get(k) > st.diskStaticTs.get(k)) or st.forceBuild
    val needsRebuild = localDirty or upstreamSsiNewer
    val ifaceChanged = (st.libIfaceVer.get(k) > st.diskSsiTs.get(k)) or upstreamSsiNewer or st.forceBuild
    val newSsiTs = if (needsRebuild and ifaceChanged) 1 else st.diskSsiTs.get(k)
    val newStaticTs = if (needsRebuild) 1 else st.diskStaticTs.get(k)
    val newCacheVal =
      if (needsRebuild and not(st.bugStaleStaticTsCache)) -1
      else st.staticTsCache.get(k)
    all {
      st.buildStarted,
      not(st.libDone.get(k)),
      // Under early-cutoff, if `k > 0` is locally clean and `k-1` hasn't bumped `.ssi`,
      // `k` may fast-path in parallel (modeling real parallel `make` workers)!
      if (k == 0) true else (upstreamDone or (not(localDirty) and (st.libIfaceVer.get(k - 1) == 0))),
      st' = {
        ...st,
        libDone: st.libDone.set(k, true),
        libDoneCount: st.libDoneCount + 1,
        libRebuilt: st.libRebuilt.set(k, needsRebuild),
        diskSsiTs: st.diskSsiTs.set(k, newSsiTs),
        diskStaticTs: st.diskStaticTs.set(k, newStaticTs),
        staticTsCache: st.staticTsCache.set(k, newCacheVal)
      }
    }
  }

  // ---- `exe:` Coordinator: Transitive Completion Barrier + Static Freshness + Sound `skip-gxc?` ----

  action runExeSpec: bool = {
    // Transitive completion barrier: wait on ALL `N_DEPTH` libs unless buggy direct-only race!
    val allLibsDone = (st.libDoneCount == N_DEPTH)
    val directLibDone = st.libDone.get(LAST_LIB)
    val barrierSatisfied = if (st.bugRaceBeforeTransitiveDone) directLibDone else allLibsDone

    // Observed timestamp per library `k` (respecting cache invalidation & bug modes)
    val obsTs = LIBS.mapBy(k =>
      if (st.bugSsiOnlyNotStatic)
        st.diskSsiTs.get(k)
      else if (st.staticTsCache.get(k) >= 0)
        st.staticTsCache.get(k)
      else
        if (st.diskStaticTs.get(k) > st.diskSsiTs.get(k)) st.diskStaticTs.get(k) else st.diskSsiTs.get(k)
    )

    val anyStaleCache = LIBS.exists(k =>
      (st.staticTsCache.get(k) >= 0) and (st.staticTsCache.get(k) < st.diskStaticTs.get(k))
    )

    val mainLocalDirty = (st.mainBodyVer > st.diskMainStaticTs) or st.forceBuild
    val directIfaceNewer = (st.diskSsiTs.get(LAST_LIB) > st.diskMainStaticTs)
    val anyDepNewer =
      if (st.bugDirectImportsOnly)
        (obsTs.get(LAST_LIB) > st.diskExeBinTs)
      else
        LIBS.exists(k => obsTs.get(k) > st.diskExeBinTs)

    val needsRelink = mainLocalDirty or directIfaceNewer or anyDepNewer or st.bugSpuriousNoOpRelink

    // Sound `skip-gxc?`: true ONLY when `needsRelink` is caused solely by transitive static `.scm`
    // (NOT `mainLocalDirty`, NOT `directIfaceNewer`, NOT `forceBuild`, NOT `fpoMode`)!
    val legalSkipGxc =
      needsRelink and not(mainLocalDirty) and not(directIfaceNewer) and not(st.forceBuild) and not(st.fpoMode)
    val actualSkipGxc =
      if (needsRelink) (
        legalSkipGxc
        or (st.bugSkipGxcOnMainEdit and (st.mainBodyVer > st.diskMainStaticTs))
        or (st.bugSkipGxcOnDirectIface and directIfaceNewer)
        or (st.bugSkipGxcOnFpoOrForce and (st.forceBuild or st.fpoMode))
      ) else false

    val didRunMainGxc = needsRelink and not(actualSkipGxc)
    val newMainStaticTs = if (didRunMainGxc) 1 else st.diskMainStaticTs
    val newExeBinTs = if (needsRelink) 1 else st.diskExeBinTs

    // What runtime versions end up embedded in the binary after this step?
    val newEmbeddedLibs =
      if (needsRelink) LIBS.mapBy(k => if (st.diskStaticTs.get(k) > 0) st.libBodyVer.get(k) else 0)
      else st.exeEmbeddedLibBody
    val newEmbeddedMainBody =
      if (didRunMainGxc) st.mainBodyVer
      else st.exeEmbeddedMainBody
    val newEmbeddedMainIface =
      if (didRunMainGxc) st.libIfaceVer.get(LAST_LIB)
      else st.exeEmbeddedMainIface

    all {
      st.buildStarted,
      not(st.exeDone),
      barrierSatisfied,
      st' = {
        ...st,
        exeFreshnessChecked: true,
        exeCheckedEarly: not(allLibsDone),
        staleTsCacheRead: anyStaleCache,
        exeNeedsRelink: needsRelink,
        exeSkipGxc: actualSkipGxc,
        skipGxcIllegal: actualSkipGxc and not(legalSkipGxc),
        mainGxcCount: if (didRunMainGxc) st.mainGxcCount + 1 else st.mainGxcCount,
        exeRelinkCount: if (needsRelink) st.exeRelinkCount + 1 else st.exeRelinkCount,
        diskMainStaticTs: newMainStaticTs,
        diskExeBinTs: newExeBinTs,
        exeEmbeddedLibBody: newEmbeddedLibs,
        exeEmbeddedMainBody: newEmbeddedMainBody,
        exeEmbeddedMainIface: newEmbeddedMainIface,
        exeDone: true
      }
    }
  }

  action step = any {
    nondet k = LIBS.oneOf()
    editLibBodyOnly(k),
    nondet k = LIBS.oneOf()
    editLibInterface(k),
    editMainSource,
    startBuild,
    nondet k = LIBS.oneOf()
    buildOrFastpathLib(k),
    runExeSpec
  }

  // =================== SAFETY INVARIANTS (8 Core Properties) ===================

  // 1. Early-cutoff preserved: body-only edit of `m[0]` NEVER triggers rebuild of `m[1..N_DEPTH-1]`
  val inv_LibEarlyCutoffPreserved: bool =
    (not(st.forceBuild) and LIBS.forall(k => st.libIfaceVer.get(k) == 0)) implies
      LIBS.forall(k => (st.libBodyVer.get(k) == 0) implies not(st.libRebuilt.get(k)))

  // 2. `exe:` NEVER evaluates freshness before ALL transitive in-buildspec libraries complete
  val inv_ExeWaitsAllTransitiveDepsBeforeFreshness: bool =
    not(st.exeCheckedEarly)

  // 3. ZERO stale executable: after `exeDone`, binary embeds EVERY current library body, main body & direct interface
  val inv_ZeroStaleExecutableAfterBuild: bool =
    st.exeDone implies all {
      LIBS.forall(k => st.exeEmbeddedLibBody.get(k) == st.libBodyVer.get(k)),
      st.exeEmbeddedMainBody == st.mainBodyVer,
      st.exeEmbeddedMainIface == st.libIfaceVer.get(LAST_LIB)
    }

  // 4. Per-build `static-dep-timestamps` cache is ALWAYS invalidated before completion post
  val inv_StaticDepTimestampCacheConsistent: bool =
    not(st.staleTsCacheRead)

  // 5. `skip-gxc?` ONLY enabled when main source, direct `.ssi`, `force`, and `fpo` are all clean
  val inv_SkipGxcOnlyWhenMainCompileInputsFresh: bool =
    not(st.skipGxcIllegal)

  // 6. Clean transitive body-only edit (no interface change anywhere) relinks via fast `skip-gxc?` (`mainGxcCount == 0`)
  val inv_TransitiveBodyEditUsesFastSkipGxc: bool =
    (st.exeDone and st.exeNeedsRelink and not(st.forceBuild) and not(st.fpoMode)
     and st.mainBodyVer == 0 and LIBS.forall(k => st.libIfaceVer.get(k) == 0))
      implies (st.exeSkipGxc and st.mainGxcCount == 0)

  // 7. Zero-edit NO-OP build (not forced) performs ZERO relinks
  val inv_NoOpZeroRelink: bool =
    (st.exeDone and not(st.forceBuild) and st.mainBodyVer == 0
     and LIBS.forall(k => st.libBodyVer.get(k) == 0 and st.libIfaceVer.get(k) == 0))
      implies (st.exeRelinkCount == 0)

  // 8. `exeDone` implies `exeFreshnessChecked`
  val inv_ExeAlwaysCheckedBeforeDone: bool =
    st.exeDone implies st.exeFreshnessChecked

  val safe: bool = all {
    inv_LibEarlyCutoffPreserved,
    inv_ExeWaitsAllTransitiveDepsBeforeFreshness,
    inv_ZeroStaleExecutableAfterBuild,
    inv_StaticDepTimestampCacheConsistent,
    inv_SkipGxcOnlyWhenMainCompileInputsFresh,
    inv_TransitiveBodyEditUsesFastSkipGxc,
    inv_NoOpZeroRelink,
    inv_ExeAlwaysCheckedBeforeDone
  }

  // =================== ADVERSARIAL RED-TEAM CONTROLS (8/8) ===================

  action initBugExeChecksDirectImportsOnly = {
    st' = mkState(false, false, true, false, false, false, false, false, false, false)
  }

  action initBugExeChecksSsiOnlyNotStaticScm = {
    st' = mkState(false, false, false, true, false, false, false, false, false, false)
  }

  action initBugExeRacesBeforeTransitiveDone = {
    st' = mkState(false, false, false, false, true, false, false, false, false, false)
  }

  action initBugStaleStaticDepTsCache = {
    st' = mkState(false, false, false, false, false, true, false, false, false, false)
  }

  action initBugSkipGxcWhenMainEdited = {
    st' = mkState(false, false, false, false, false, false, true, false, false, false)
  }

  action initBugSkipGxcWhenDirectIfaceChanged = {
    st' = mkState(false, false, false, false, false, false, false, true, false, false)
  }

  action initBugSkipGxcUnderFpoOrForce = {
    st' = mkState(true, true, false, false, false, false, false, false, true, false)
  }

  action initBugUnnecessaryNoOpRelink = {
    st' = mkState(false, false, false, false, false, false, false, false, false, true)
  }
}
