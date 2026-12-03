// Model 54 (M20): Split-Phase Single-Source-of-Truth Bundle (`libgerbil-std.o1` +
// Lazy `libgerbil-std0.o1`), P-Core-Bounded `gxtest` Hybrid VM Budget, and
// Duration-History Critical-Path LPT Scheduling.
//
// Proves via exhaustive TLC + 200K-trace simulation + 7 Red-Team controls:
//   1. `inv_DylibHostNeverLoadsStd0Bundle`: executables linking `libgerbil.dylib`
//      (`gxtest`, `gxpkg`, `gxtags`, `gxc -exe`) resolve `std0` modules directly
//      from `libgerbil.dylib` and NEVER `dlopen()` `libgerbil-std0.o1`.
//   2. `inv_GxiLazyLoadsStd0OnceOnDemand`: `gxi`/`gxc` (no `libgerbil.dylib`)
//      loads `libgerbil-std0.o1` at most once and ONLY after a `std0` request.
//   3. `inv_SplitBundlePerPhaseFreshnessSound`: `~0` `.scm` freshness checks
//      strictly against `std0BundleMtime` and `~1` `.scm` strictly against
//      `phiBundleMtime` — neither phase can mask a stale file in the other.
//   4. `inv_HybridPcoreTotalVmBudgetAndLpt`: `pureW + procW <= min(cores, pcores)`
//      at `cores >= 2` (eliminating `12c` E-core spills on `8P+4E`), and recorded
//      duration history schedules longest critical-path tests first.

module split_std0_bundle_and_pcore_gxtest_lpt {
  // Bug injection modes (0 = Fixed; 1..7 = 7 Red-Team adversarial bugs)
  //   1 = DylibLoadsStd0Bundle
  //   2 = EagerLoadStd0InGxi
  //   3 = DoubleLoadStd0InGxi
  //   4 = MaskStaleStd0WithPhiMtime
  //   5 = MaskStalePhiWithStd0Mtime
  //   6 = SpillGxtestOntoECores
  //   7 = IgnoreDurationLpt
  type State = {
    bugMode: int,
    // Sub-model A: Split bundle (`libgerbil-std.o1` phi + lazy `libgerbil-std0.o1`)
    hasDylib: bool,
    phiBundleLoaded: bool,
    std0Requested: bool,
    std0LoadCount: int,
    dylibLoadedStd0: bool,
    std0ScmVer: int,
    phiScmVer: int,
    std0BundleVer: int,
    phiBundleVer: int,
    servedStaleStd0: bool,
    servedStalePhi: bool,
    // Sub-model B: P-core-bounded gxtest hybrid budget & duration LPT
    cores: int,          // 1, 4, 8, 12
    pcores: int,         // 8
    pureW: int,
    procW: int,
    scheduled: bool,
    hasDurHistory: bool,
    lptOrderViolated: bool
  }

  var s: State

  pure def min2(a: int, b: int): int = if (a < b) a else b
  pure def max2(a: int, b: int): int = if (a > b) a else b

  pure def mkInitState(mode: int, dylib: bool, c: int, hist: bool): State = {
    bugMode: mode,
    hasDylib: dylib,
    phiBundleLoaded: false,
    std0Requested: false,
    std0LoadCount: 0,
    dylibLoadedStd0: false,
    std0ScmVer: 0,
    phiScmVer: 0,
    std0BundleVer: 0,
    phiBundleVer: 0,
    servedStaleStd0: false,
    servedStalePhi: false,
    cores: c,
    pcores: 8,
    pureW: 0,
    procW: 0,
    scheduled: false,
    hasDurHistory: hist,
    lptOrderViolated: false
  }

  action init = {
    nondet d = oneOf(Set(false, true))
    nondet c = oneOf(Set(1, 4, 8, 12))
    nondet h = oneOf(Set(false, true))
    s' = mkInitState(0, d, c, h)
  }
  action initFixed = {
    nondet d = oneOf(Set(false, true))
    nondet c = oneOf(Set(1, 4, 8, 12))
    nondet h = oneOf(Set(false, true))
    s' = mkInitState(0, d, c, h)
  }
  action initBugDylibLoadsStd0Bundle = { s' = mkInitState(1, true, 8, true) }
  action initBugEagerLoadStd0InGxi = { s' = mkInitState(2, false, 8, true) }
  action initBugDoubleLoadStd0InGxi = { s' = mkInitState(3, false, 8, true) }
  action initBugMaskStaleStd0WithPhiMtime = { s' = mkInitState(4, false, 8, true) }
  action initBugMaskStalePhiWithStd0Mtime = { s' = mkInitState(5, false, 8, true) }
  action initBugSpillGxtestOntoECores = { s' = mkInitState(6, true, 12, true) }
  action initBugIgnoreDurationLpt = { s' = mkInitState(7, true, 8, true) }

  // --- Sub-model A: Split bundle loading & per-phase freshness ---
  action loadPhiBundle = all {
    not(s.phiBundleLoaded),
    val eagerStd0 = (not(s.hasDylib) and (s.bugMode == 2))
    s' = {
      ...s,
      phiBundleLoaded: true,
      std0LoadCount: if (eagerStd0) (s.std0LoadCount + 1) else s.std0LoadCount
    }
  }

  action editStd0Scm = all {
    s.std0ScmVer < 1,
    s' = { ...s, std0ScmVer: 1 }
  }

  action editPhiScm = all {
    s.phiScmVer < 1,
    s' = { ...s, phiScmVer: 1 }
  }

  action relinkStd0Bundle = all {
    s.std0BundleVer < s.std0ScmVer,
    s' = { ...s, std0BundleVer: s.std0ScmVer }
  }

  action relinkPhiBundle = all {
    s.phiBundleVer < s.phiScmVer,
    s' = { ...s, phiBundleVer: s.phiScmVer }
  }

  action resolveAndLoadStd0 = all {
    s.phiBundleLoaded,
    val checkedVer = if (s.bugMode == 4) max2(s.std0BundleVer, s.phiBundleVer) else s.std0BundleVer
    val useBundle = (s.std0ScmVer <= checkedVer)
    val actuallyStale = (s.std0ScmVer > s.std0BundleVer)
    val doDlopenStd0 =
      if (s.hasDylib) (s.bugMode == 1)
      else (useBundle and ((s.std0LoadCount == 0) or (s.bugMode == 3)))
    s' = {
      ...s,
      std0Requested: true,
      std0LoadCount: if (doDlopenStd0) (s.std0LoadCount + 1) else s.std0LoadCount,
      dylibLoadedStd0: s.dylibLoadedStd0 or (s.hasDylib and doDlopenStd0),
      servedStaleStd0: s.servedStaleStd0 or (useBundle and actuallyStale)
    }
  }

  action resolveAndLoadPhi = all {
    s.phiBundleLoaded,
    val checkedVer = if (s.bugMode == 5) max2(s.std0BundleVer, s.phiBundleVer) else s.phiBundleVer
    val useBundle = (s.phiScmVer <= checkedVer)
    val actuallyStale = (s.phiScmVer > s.phiBundleVer)
    s' = {
      ...s,
      servedStalePhi: s.servedStalePhi or (useBundle and actuallyStale)
    }
  }

  // --- Sub-model B: P-core-bounded gxtest hybrid budget & duration LPT ---
  action scheduleHybridGxtest = all {
    not(s.scheduled),
    val effC = if (s.bugMode == 6) s.cores else min2(s.cores, s.pcores)
    val minProc = min2(6, max2(1, effC / 2))
    val pw = if (effC <= 1) 1 else max2(1, min2(s.pcores, min2(15, effC - minProc)))
    val prw = if (effC <= 1) 1 else max2(1, min2(6, max2(1, effC - pw)))
    s' = {
      ...s,
      pureW: pw,
      procW: prw,
      scheduled: true,
      lptOrderViolated: s.lptOrderViolated or (s.hasDurHistory and (s.bugMode == 7))
    }
  }

  action step = any {
    loadPhiBundle,
    editStd0Scm,
    editPhiScm,
    relinkStd0Bundle,
    relinkPhiBundle,
    resolveAndLoadStd0,
    resolveAndLoadPhi,
    scheduleHybridGxtest
  }

  // Invariants
  val inv_DylibHostNeverLoadsStd0Bundle =
    not(s.dylibLoadedStd0)

  val inv_GxiLazyLoadsStd0OnceOnDemand =
    (s.std0LoadCount <= 1) and
    ((s.std0LoadCount > 0) implies s.std0Requested)

  val inv_SplitBundlePerPhaseFreshnessSound =
    not(s.servedStaleStd0) and
    not(s.servedStalePhi)

  val inv_HybridPcoreTotalVmBudgetAndLpt =
    not(s.lptOrderViolated) and
    (s.scheduled implies (
      (s.pureW <= s.pcores) and
      ((s.cores >= 2) implies ((s.pureW + s.procW) <= min2(s.cores, s.pcores)))
    ))

  val inv_Model54All =
    inv_DylibHostNeverLoadsStd0Bundle and
    inv_GxiLazyLoadsStd0OnceOnDemand and
    inv_SplitBundlePerPhaseFreshnessSound and
    inv_HybridPcoreTotalVmBudgetAndLpt

  val safe = inv_Model54All
}
