// -*- mode: quint -*-
// Model 48: Self-Hosting Gerbil Incremental Build Pipeline, P-Core Topology Alignment
//           & Atomic Batch Install
//
// Proves the 7 core safety invariants of M14 across:
//   - `src/std/build.ss`              (Compiled-make freshness under Model 32 `.ssi` mtime cutoff)
//   - `src/build.sh`                  (Empty native plan / bundle skip & `gxexec` freshness)
//   - `src/build/build-libgerbil.ss`  (Cached topological order fast-path + P-core VP cap)
//   - `src/std/make.ss`               (P-core VP cap + memoized `shell-config` / `pkg-config`)
//   - `src/tools/build-aot.ss`        (Per-tool incremental AOT freshness + atomic rename staging)
//   - `install.sh`                    (Code-signature-safe unlink + single-pass batch source install)
//
// Invariants:
//   1. inv_CompiledMakeFreshSound:           fast-path compiled make never uses stale bundle/make.scm
//                                            and never permanently breaks on `.ssi` cutoff preservation
//   2. inv_EmptyNativePlanSkipsExtraVMsSafely: skipping --compile-native / build-bundle only when
//                                            plan is empty AND bundle is strictly up-to-date
//   3. inv_LibgerbilCachedOrderValid:        cached order fast-path never skips dirty `.scm` or spec changes
//   4. inv_AotToolIncrementalFreshnessSound: skipping AOT tool rebuild only when binary + sig are strictly fresh
//                                            against tool/env/libgerbil/bundle; stale tool replaces atomically
//   5. inv_SelfBuildVpsWithinPCores:         self-build Gambit VPs scale monotonically UP <= P_CORES (never shrink)
//   6. inv_GxexecFreshnessSound:             gxexec skip only when binary exists and is newer than gxexec.c
//   7. inv_AtomicInstallPreservesCodeSig:    installed binary/DSO is always unlinked before overwrite

module self_hosting_incremental_build_pipeline {

  pure val MAX_CPU: int = 4     // models 12 host cores (3P + 1E -> scaled 8P + 4E)
  pure val P_CORES: int = 3     // models 8 P-cores (strictly < MAX_CPU)
  pure val INIT_VPS: int = 2    // models Gambit default boot VPs (6 <= 8 P-cores)

  type BugMode =
    | NoBug
    | BugSsiCutoffStaleTrap
    | BugSkipCompileWithNonEmptyPlan
    | BugReuseStaleLibgerbilOrder
    | BugSkipStaleAotTool
    | BugSelfBuildUsesECoresOrShrinks
    | BugSkipStaleGxexec
    | BugInstallOverwritesInPlace

  type State = {
    bug: BugMode,
    // Timestamps / epochs (0 = absent, >=1 = generation)
    coreSsiGen: int,
    makeSrcGen: int,
    makeSsiGen: int,          // may lag behind coreSsiGen under Model 32 `.ssi` cutoff!
    makeScmGen: int,          // advances on every make rebuild
    bundleGen: int,
    libgerbilGen: int,
    specSigGen: int,
    cachedOrderSigGen: int,
    aotToolSrcGen: int,
    aotToolBinGen: int,
    gxexecSrcGen: int,
    gxexecBinGen: int,
    // Runtime VP state
    vps: int,
    // Safety violation flags
    compiledMakeTrapHit: bool,
    staleCompiledMakeUsed: bool,
    skippedDirtyNativePlan: bool,
    staleLibgerbilSkipped: bool,
    staleAotToolSkipped: bool,
    vpPolicyViolated: bool,
    staleGxexecSkipped: bool,
    inPlaceOverwriteHit: bool
  }

  var s: State

  pure def initState(b: BugMode): State = {
    bug: b,
    coreSsiGen: 1,
    makeSrcGen: 1,
    makeSsiGen: 1,
    makeScmGen: 1,
    bundleGen: 1,
    libgerbilGen: 1,
    specSigGen: 1,
    cachedOrderSigGen: 1,
    aotToolSrcGen: 1,
    aotToolBinGen: 1,
    gxexecSrcGen: 1,
    gxexecBinGen: 1,
    vps: INIT_VPS,
    compiledMakeTrapHit: false,
    staleCompiledMakeUsed: false,
    skippedDirtyNativePlan: false,
    staleLibgerbilSkipped: false,
    staleAotToolSkipped: false,
    vpPolicyViolated: false,
    staleGxexecSkipped: false,
    inPlaceOverwriteHit: false
  }

  action init = { s' = initState(NoBug) }
  action initFixed = init

  // --- 1. Core `stage1` updates driver.ssi (cutoff keeps make.ssi old after make rebuild) ---

  action editCoreAndRebuildMakeWithCutoff: bool = all {
    s.coreSsiGen < 4,
    // Core advances, make.scm & bundle rebuild to match coreSsiGen+1,
    // while make.ssi stays at old gen (Model 32 interface cutoff!)
    s' = {
      ...s,
      coreSsiGen: s.coreSsiGen + 1,
      makeScmGen: s.coreSsiGen + 1,
      bundleGen: s.coreSsiGen + 1
    }
  }

  action editMakeSrc: bool = all {
    s.makeSrcGen < 4,
    s' = { ...s, makeSrcGen: s.makeSrcGen + 1 }
  }

  action checkCompiledMakeFastpath: bool = {
    val trueFresh = (s.bundleGen >= s.coreSsiGen) and (s.makeScmGen >= s.coreSsiGen) and
                    (s.makeScmGen >= s.makeSrcGen) and (s.bundleGen >= s.makeSrcGen)
    val buggyCheck = (s.makeSsiGen >= s.coreSsiGen) and (s.makeSsiGen >= s.makeSrcGen) and
                     (s.bundleGen >= s.makeSsiGen)
    val decision = if (s.bug == BugSsiCutoffStaleTrap) buggyCheck else trueFresh
    all {
      s' = {
        ...s,
        // Trap: trueFresh is true (bundle + make.scm are completely fresh) yet buggy check rejects it!
        compiledMakeTrapHit: s.compiledMakeTrapHit or (trueFresh and not(decision)),
        staleCompiledMakeUsed: s.staleCompiledMakeUsed or (not(trueFresh) and decision)
      }
    }
  }

  // --- 2. `build_stdlib` empty plan / bundle skip ---

  action runBuildStdlib(planEmpty: bool): bool = {
    val bundleFresh = (s.bundleGen >= s.coreSsiGen) and (s.bundleGen >= s.makeScmGen) and (s.bundleGen >= s.makeSrcGen)
    val skipCompile = if (s.bug == BugSkipCompileWithNonEmptyPlan) true else planEmpty
    val skipBundle  = if (s.bug == BugSkipCompileWithNonEmptyPlan) true else (planEmpty and bundleFresh)
    val badSkip     = (skipCompile and not(planEmpty)) or (skipBundle and not(planEmpty and bundleFresh))
    val nextGen     = if (s.coreSsiGen >= s.makeSrcGen) s.coreSsiGen else s.makeSrcGen
    all {
      s' = {
        ...s,
        makeScmGen: if (not(skipCompile)) nextGen else s.makeScmGen,
        bundleGen:  if (not(skipBundle)) nextGen else s.bundleGen,
        skippedDirtyNativePlan: s.skippedDirtyNativePlan or badSkip
      }
    }
  }

  // --- 3. `build-libgerbil.ss` cached topological order fast-path ---

  action editSpecOrStdlibScm: bool = all {
    s.specSigGen < 4,
    s' = { ...s, specSigGen: s.specSigGen + 1 }
  }

  action runBuildLibgerbil: bool = {
    val orderValid = (s.cachedOrderSigGen == s.specSigGen)
    val shlibFresh = orderValid and (s.libgerbilGen >= s.specSigGen) and (s.libgerbilGen >= s.bundleGen)
    val takeFastSkip = if (s.bug == BugReuseStaleLibgerbilOrder) true else shlibFresh
    val targetGen = if (s.specSigGen >= s.bundleGen) s.specSigGen else s.bundleGen
    all {
      s' = {
        ...s,
        cachedOrderSigGen: if (not(takeFastSkip)) s.specSigGen else s.cachedOrderSigGen,
        libgerbilGen:      if (not(takeFastSkip)) targetGen else s.libgerbilGen,
        staleLibgerbilSkipped: s.staleLibgerbilSkipped or (takeFastSkip and not(shlibFresh))
      }
    }
  }

  // --- 4. `build-aot.ss` per-tool incremental freshness & atomic rename ---

  action editAotToolSrc: bool = all {
    s.aotToolSrcGen < 4,
    s' = { ...s, aotToolSrcGen: s.aotToolSrcGen + 1 }
  }

  action runBuildAotTool: bool = {
    val maxDep = if (s.aotToolSrcGen >= s.libgerbilGen)
                   (if (s.aotToolSrcGen >= s.bundleGen) s.aotToolSrcGen else s.bundleGen)
                 else
                   (if (s.libgerbilGen >= s.bundleGen) s.libgerbilGen else s.bundleGen)
    val toolFresh = (s.aotToolBinGen >= maxDep)
    val skipTool  = if (s.bug == BugSkipStaleAotTool) true else toolFresh
    all {
      s' = {
        ...s,
        aotToolBinGen: if (not(skipTool)) maxDep else s.aotToolBinGen,
        staleAotToolSkipped: s.staleAotToolSkipped or (skipTool and not(toolFresh))
      }
    }
  }

  // --- 5. Self-build P-core VP monotonic-up scaling (`make.ss` & `build-libgerbil.ss`) ---

  action ensureSelfBuildVps(requestedCores: int): bool = {
    val safeTarget = if (requestedCores <= P_CORES) requestedCores else P_CORES
    val nextVps =
      if (s.bug == BugSelfBuildUsesECoresOrShrinks)
        requestedCores  // either exceeds P_CORES (4 > 3) or shrinks below INIT_VPS (1 < 2)!
      else
        if (safeTarget > s.vps) safeTarget else s.vps
    val badVp = (nextVps > P_CORES) or (nextVps < s.vps)
    all {
      s' = { ...s, vps: nextVps, vpPolicyViolated: s.vpPolicyViolated or badVp }
    }
  }

  // --- 6. `gxexec` C binary freshness ---

  action editGxexecSrc: bool = all {
    s.gxexecSrcGen < 4,
    s' = { ...s, gxexecSrcGen: s.gxexecSrcGen + 1 }
  }

  action runBuildGxexec: bool = {
    val gxFresh = (s.gxexecBinGen >= s.gxexecSrcGen)
    val skipGx  = if (s.bug == BugSkipStaleGxexec) true else gxFresh
    all {
      s' = {
        ...s,
        gxexecBinGen: if (not(skipGx)) s.gxexecSrcGen else s.gxexecBinGen,
        staleGxexecSkipped: s.staleGxexecSkipped or (skipGx and not(gxFresh))
      }
    }
  }

  // --- 7. `install.sh` code-signature-safe unlink + batch install ---

  action runInstall: bool = {
    val unlinkedFirst = if (s.bug == BugInstallOverwritesInPlace) false else true
    all {
      s' = { ...s, inPlaceOverwriteHit: s.inPlaceOverwriteHit or not(unlinkedFirst) }
    }
  }

  action step = any {
    editCoreAndRebuildMakeWithCutoff,
    editMakeSrc,
    checkCompiledMakeFastpath,
    runBuildStdlib(true),
    runBuildStdlib(false),
    editSpecOrStdlibScm,
    runBuildLibgerbil,
    editAotToolSrc,
    runBuildAotTool,
    ensureSelfBuildVps(1),
    ensureSelfBuildVps(2),
    ensureSelfBuildVps(3),
    ensureSelfBuildVps(4),
    editGxexecSrc,
    runBuildGxexec,
    runInstall
  }

  // --- 7 Safety Invariants ---

  val inv_CompiledMakeFreshSound = not(s.compiledMakeTrapHit) and not(s.staleCompiledMakeUsed)
  val inv_EmptyNativePlanSkipsExtraVMsSafely = not(s.skippedDirtyNativePlan)
  val inv_LibgerbilCachedOrderValid = not(s.staleLibgerbilSkipped)
  val inv_AotToolIncrementalFreshnessSound = not(s.staleAotToolSkipped)
  val inv_SelfBuildVpsWithinPCores = (s.vps <= P_CORES) and not(s.vpPolicyViolated)
  val inv_GxexecFreshnessSound = not(s.staleGxexecSkipped)
  val inv_AtomicInstallPreservesCodeSig = not(s.inPlaceOverwriteHit)

  val inv_All = and {
    inv_CompiledMakeFreshSound,
    inv_EmptyNativePlanSkipsExtraVMsSafely,
    inv_LibgerbilCachedOrderValid,
    inv_AotToolIncrementalFreshnessSound,
    inv_SelfBuildVpsWithinPCores,
    inv_GxexecFreshnessSound,
    inv_AtomicInstallPreservesCodeSig
  }

  val safe: bool = inv_All

  // --- 7 Red-Team Bug Injections ---

  action initBugSsiCutoffStaleTrap       = { s' = initState(BugSsiCutoffStaleTrap) }
  action initBugSkipCompileWithNonEmpty  = { s' = initState(BugSkipCompileWithNonEmptyPlan) }
  action initBugReuseStaleLibgerbilOrder = { s' = initState(BugReuseStaleLibgerbilOrder) }
  action initBugSkipStaleAotTool         = { s' = initState(BugSkipStaleAotTool) }
  action initBugSelfBuildECoresOrShrink  = { s' = initState(BugSelfBuildUsesECoresOrShrinks) }
  action initBugSkipStaleGxexec          = { s' = initState(BugSkipStaleGxexec) }
  action initBugInstallOverwritesInPlace = { s' = initState(BugInstallOverwritesInPlace) }
}
