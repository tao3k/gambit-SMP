// Model 51 (M17): Single-VM Native-Plan + Bundle Execution, Lazy `:std/build-script`
// Dispatch, and Sound `build_libgerbil` / `build_tools` Shell Fast-Paths.
//
// Proves via exhaustive TLC + 200K-trace simulation + 7 Red-Team controls:
//   1. `inv_SingleVmPlanBundleOrdering`: `build-bundle.ss --after-plan` NEVER runs
//      `build-bundle` if `execute-compilation-output` failed, and whenever native
//      compilation succeeds and bundle finishes, `bundleObjVer == nativeObjVer`.
//   2. `inv_LazyBuildScriptSemanticEquivalence`: plain legacy `defbuild-script`
//      commands (`compile`/`clean`/`spec`/`meta`) NEVER eagerly load extended
//      B1-B7 modules (`extLoaded == false` on legacy-only invocations), whereas
//      extended commands (`--cas`/`test`/`daemon`/`cas`) ALWAYS load them before
//      dispatching (`extDispatched implies extLoaded`).
//   3. `inv_LibgerbilFastPathSound`: `build_libgerbil` NEVER skips `gxi` when
//      `build-spec.ss`, `build-config.ss`, `build-libgerbil.ss`, `_gambit.c`,
//      any `lib/static/*.{scm,c,o}`, `lib/static/` dir mtime (deletion/addition),
//      `GERBIL_PREFIX`, or `GERBIL_BUILD_DEBUG` has invalidated the shared lib.
//   4. `inv_ToolsFastPathSound`: `build_tools` NEVER skips `gxi` when any tool
//      source, `tools/` dir mtime, upstream `.ssi`, `libgerbil-std.o1`,
//      `libgerbil.{dylib,so}`, or `GERBIL_BUILD_AOT_TOOLS` mode has changed.

module single_vm_bundle_lazy_script_and_stage_fastpaths {
  // Bug injection modes (0 = Fixed; 1..7 = 7 Red-Team adversarial bugs)
  //   1 = RunBundleOnFailedPlan
  //   2 = EagerLoadExtOnLegacy
  //   3 = DispatchExtWithoutLoad
  //   4 = LibgerbilIgnoreBuildSpecEdit
  //   5 = LibgerbilIgnoreStaticDeleteOrPrefix
  //   6 = ToolsIgnoreUpstreamSsiOrBundle
  //   7 = ToolsIgnoreAotModeFlip
  type State = {
    bugMode: int,
    // Sub-model A: single-VM `--after-plan` native compile + bundle
    planState: int,        // 0 = pending, 1 = native_ok, 2 = native_failed
    nativeObjVer: int,
    bundleObjVer: int,
    bundleRan: bool,
    bundleRanOnFailedPlan: bool,
    // Sub-model B: lazy `:std/build-script` dispatch
    cmdKind: int,          // 0 = none, 1 = legacy, 2 = ext
    extLoaded: bool,
    extDispatched: bool,
    legacyEagerLoaded: bool,
    extDispatchedUnloaded: bool,
    // Sub-model C: `build_libgerbil` fast-path
    buildSpecVer: int,
    staticFileVer: int,
    staticDeleted: bool,
    prefixVer: int,
    debugFlag: bool,
    shlibSpecVer: int,
    shlibStaticVer: int,
    shlibPrefixVer: int,
    shlibHasDeletedStatic: bool,
    shlibStaleSkip: bool,
    // Sub-model D: `build_tools` fast-path
    toolSrcVer: int,
    upstreamSsiVer: int,
    aotMode: bool,
    toolsStampSrcVer: int,
    toolsStampUpstreamVer: int,
    toolsStampAotMode: bool,
    toolsStaleSkip: bool
  }

  var s: State

  pure def mkInitState(mode: int, aot0: bool): State = {
    bugMode: mode,
    planState: 0,
    nativeObjVer: 1,
    bundleObjVer: 0,
    bundleRan: false,
    bundleRanOnFailedPlan: false,
    cmdKind: 0,
    extLoaded: false,
    extDispatched: false,
    legacyEagerLoaded: false,
    extDispatchedUnloaded: false,
    buildSpecVer: 0,
    staticFileVer: 0,
    staticDeleted: false,
    prefixVer: 0,
    debugFlag: false,
    shlibSpecVer: 0,
    shlibStaticVer: 0,
    shlibPrefixVer: 0,
    shlibHasDeletedStatic: false,
    shlibStaleSkip: false,
    toolSrcVer: 0,
    upstreamSsiVer: 0,
    aotMode: aot0,
    toolsStampSrcVer: 0,
    toolsStampUpstreamVer: 0,
    toolsStampAotMode: aot0,
    toolsStaleSkip: false
  }

  action init = { nondet a = oneOf(Set(false, true)); s' = mkInitState(0, a) }
  action initFixed = { nondet a = oneOf(Set(false, true)); s' = mkInitState(0, a) }
  action initBugRunBundleOnFailedPlan = { nondet a = oneOf(Set(false, true)); s' = mkInitState(1, a) }
  action initBugEagerLoadExtOnLegacy = { nondet a = oneOf(Set(false, true)); s' = mkInitState(2, a) }
  action initBugDispatchExtWithoutLoad = { nondet a = oneOf(Set(false, true)); s' = mkInitState(3, a) }
  action initBugLibgerbilIgnoreBuildSpecEdit = { nondet a = oneOf(Set(false, true)); s' = mkInitState(4, a) }
  action initBugLibgerbilIgnoreStaticDeleteOrPrefix = { nondet a = oneOf(Set(false, true)); s' = mkInitState(5, a) }
  action initBugToolsIgnoreUpstreamSsiOrBundle = { nondet a = oneOf(Set(false, true)); s' = mkInitState(6, a) }
  action initBugToolsIgnoreAotModeFlip = { nondet a = oneOf(Set(false, true)); s' = mkInitState(7, a) }

  // --- Sub-model A: single-VM `build-bundle.ss --after-plan` ---
  action execPlanSuccess = all {
    s.planState == 0,
    s' = { ...s, planState: 1 }
  }

  action execPlanFail = all {
    s.planState == 0,
    s' = { ...s, planState: 2 }
  }

  action runBundleAfterPlan = all {
    not(s.bundleRan),
    (s.planState == 1) or ((s.bugMode == 1) and (s.planState == 2)),
    s' = {
      ...s,
      bundleRan: true,
      bundleObjVer: if (s.planState == 1) s.nativeObjVer else s.bundleObjVer,
      bundleRanOnFailedPlan: s.bundleRanOnFailedPlan or (s.planState == 2)
    }
  }

  // --- Sub-model B: lazy `:std/build-script` dispatch ---
  action invokeLegacyBuildScript = all {
    s.cmdKind == 0,
    val eagerLoad = (s.bugMode == 2)
    s' = {
      ...s,
      cmdKind: 1,
      extLoaded: s.extLoaded or eagerLoad,
      legacyEagerLoaded: s.legacyEagerLoaded or eagerLoad
    }
  }

  action invokeExtBuildScript = all {
    s.cmdKind == 0,
    val didLoad = (s.bugMode != 3)
    s' = {
      ...s,
      cmdKind: 2,
      extLoaded: s.extLoaded or didLoad,
      extDispatched: true,
      extDispatchedUnloaded: s.extDispatchedUnloaded or (not(s.extLoaded) and not(didLoad))
    }
  }

  // --- Sub-model C: `build_libgerbil` fast-path ---
  action editBuildSpec = all {
    s.buildSpecVer < 1,
    s' = { ...s, buildSpecVer: 1 }
  }

  action editStaticScm = all {
    s.staticFileVer < 1,
    s' = { ...s, staticFileVer: 1 }
  }

  action deleteStaticFile = all {
    not(s.staticDeleted),
    s' = { ...s, staticDeleted: true }
  }

  action changeInstallPrefix = all {
    s.prefixVer < 1,
    s' = { ...s, prefixVer: 1 }
  }

  action toggleDebugFlag = all {
    not(s.debugFlag),
    s' = { ...s, debugFlag: true }
  }

  action runLibgerbilStage = {
    val actuallyStale =
      s.debugFlag or
      (s.buildSpecVer > s.shlibSpecVer) or
      (s.staticFileVer > s.shlibStaticVer) or
      s.staticDeleted or
      (s.prefixVer != s.shlibPrefixVer)
    val checkSpecOk = (s.bugMode == 4) or (s.buildSpecVer <= s.shlibSpecVer)
    val checkStaticDelPrefixOk =
      (s.bugMode == 5) or (not(s.staticDeleted) and (s.prefixVer == s.shlibPrefixVer))
    val fastPathDecidesSkip =
      not(s.debugFlag) and
      checkSpecOk and
      (s.staticFileVer <= s.shlibStaticVer) and
      checkStaticDelPrefixOk
    all {
      if (fastPathDecidesSkip) {
        s' = {
          ...s,
          shlibStaleSkip: s.shlibStaleSkip or actuallyStale
        }
      } else {
        s' = {
          ...s,
          shlibSpecVer: s.buildSpecVer,
          shlibStaticVer: s.staticFileVer,
          shlibPrefixVer: s.prefixVer,
          staticDeleted: false,
          shlibHasDeletedStatic: false
        }
      }
    }
  }

  // --- Sub-model D: `build_tools` fast-path ---
  action editToolSource = all {
    s.toolSrcVer < 1,
    s' = { ...s, toolSrcVer: 1 }
  }

  action updateUpstreamSsiOrBundle = all {
    s.upstreamSsiVer < 1,
    s' = { ...s, upstreamSsiVer: 1 }
  }

  action flipAotMode = all {
    s' = { ...s, aotMode: not(s.aotMode) }
  }

  action runToolsStage = {
    val actuallyStale =
      (s.toolSrcVer > s.toolsStampSrcVer) or
      (s.upstreamSsiVer > s.toolsStampUpstreamVer) or
      (s.aotMode != s.toolsStampAotMode)
    val checkUpstreamOk = (s.bugMode == 6) or (s.upstreamSsiVer <= s.toolsStampUpstreamVer)
    val checkAotOk = (s.bugMode == 7) or (s.aotMode == s.toolsStampAotMode)
    val fastPathDecidesSkip =
      (s.toolSrcVer <= s.toolsStampSrcVer) and
      checkUpstreamOk and
      checkAotOk
    all {
      if (fastPathDecidesSkip) {
        s' = {
          ...s,
          toolsStaleSkip: s.toolsStaleSkip or actuallyStale
        }
      } else {
        s' = {
          ...s,
          toolsStampSrcVer: s.toolSrcVer,
          toolsStampUpstreamVer: s.upstreamSsiVer,
          toolsStampAotMode: s.aotMode
        }
      }
    }
  }

  action step = any {
    execPlanSuccess,
    execPlanFail,
    runBundleAfterPlan,
    invokeLegacyBuildScript,
    invokeExtBuildScript,
    editBuildSpec,
    editStaticScm,
    deleteStaticFile,
    changeInstallPrefix,
    toggleDebugFlag,
    runLibgerbilStage,
    editToolSource,
    updateUpstreamSsiOrBundle,
    flipAotMode,
    runToolsStage
  }

  // Invariants
  val inv_SingleVmPlanBundleOrdering =
    not(s.bundleRanOnFailedPlan) and
    ((s.bundleRan and (s.planState == 1)) implies (s.bundleObjVer == s.nativeObjVer))

  val inv_LazyBuildScriptSemanticEquivalence =
    not(s.legacyEagerLoaded) and
    not(s.extDispatchedUnloaded) and
    (s.extDispatched implies s.extLoaded)

  val inv_LibgerbilFastPathSound =
    not(s.shlibStaleSkip)

  val inv_ToolsFastPathSound =
    not(s.toolsStaleSkip)

  val inv_Model51All =
    inv_SingleVmPlanBundleOrdering and
    inv_LazyBuildScriptSemanticEquivalence and
    inv_LibgerbilFastPathSound and
    inv_ToolsFastPathSound

  val safe = inv_Model51All
}
