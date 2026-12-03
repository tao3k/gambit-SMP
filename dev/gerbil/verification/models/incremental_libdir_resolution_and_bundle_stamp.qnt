// Model 50 (M16): Sound libdir-before-srcdir Expander Resolution, Hidden-Import
// Re-Expansion Guard, Verified Bundle Stamp, and Single-VM Tools AOT Ordering.
//
// Proves via exhaustive TLC + 200K-trace simulation + 7 Red-Team controls:
//   1. `inv_CleanModulesAlwaysPreCompleted`: every `m ∉ activeIds` is verified
//      fresh on disk (`ssiVer[m] == srcVer[m]`) and pre-marked completed before
//      `libdir`-before-`srcdir` resolution is enabled.
//   2. `inv_LibdirFirstResolutionSound`: no module EVER compiles against a stale
//      `libdir/<dep>.ssi` under selective `libdir`-first resolution.
//   3. `inv_HiddenMacroImportReexpandSound`: if M3 imports dirty M2 via a hidden
//      macro-generated import (absent from static headers), the post-expansion
//      guard detects `2 ∉ snapCompleted[3]`, invalidates & re-expands M3 after M2
//      completes before compiling M3.
//   4. `inv_LoadPathRestoredOnExit`: `make-build` ALWAYS restores `(load-path)`
//      via `unwind-protect` on both normal and error exits.
//   5. `inv_BundleVerifiedStampSound`: advancing `.bundle-obj/libgerbil-std.o1.link-sig`
//      when `bundle-up-to-date?` is true clears phantom NO-OP triggers WITHOUT
//      touching `libgerbil-std.o1` (never invalidating downstream `libgerbil`/`tools`)
//      and NEVER masks a stale compiled `.o`.
//   6. `inv_SingleVmToolsOrderingSound`: single-VM `build_tools` ALWAYS finishes
//      `tools/build.ss` before checking/building AOT tools.

module incremental_libdir_resolution_and_bundle_stamp {
  val MODS: Set[int] = Set(1, 2, 3)

  // Bug injection modes (0 = Fixed; 1..7 = 7 Red-Team adversarial bugs)
  //   1 = LibdirFirstWithoutActiveWait
  //   2 = SkipHiddenImportGuard
  //   3 = ForgetRestoreLoadPath
  //   4 = TouchBundleDirectly
  //   5 = AdvanceStampWhenStale
  //   6 = AotBeforeToolsBuild
  //   7 = ExcludeDirtyFromActive
  type State = {
    bugMode: int,
    srcVer: int -> int,
    ssiVer: int -> int,
    activeIds: Set[int],
    completed: Set[int],
    expandedWith: int -> int,
    snapCompleted: int -> Set[int],
    compiled: Set[int],
    compiledStale: bool,
    loadPathMutated: bool,
    buildExited: bool,
    compiledObjVer: int,
    bundleObjVer: int,
    scmMtime: int,
    bundleMtime: int,
    stampMtime: int,
    downstreamInvalidated: bool,
    missedBundleRebuild: bool,
    toolsLibBuilt: bool,
    aotRanBeforeTools: bool
  }

  var s: State

  pure def mkInitState(mode: int, m1Dirty: bool): State = {
    bugMode: mode,
    srcVer: Map(1 -> (if (m1Dirty) 1 else 0), 2 -> 1, 3 -> 0),
    ssiVer: Map(1 -> 0, 2 -> 0, 3 -> 0),
    activeIds: if (m1Dirty) Set(1, 2, 3) else Set(2, 3),
    completed: if (m1Dirty) Set() else Set(1),
    expandedWith: Map(1 -> -1, 2 -> -1, 3 -> -1),
    snapCompleted: Map(1 -> Set(), 2 -> Set(), 3 -> Set()),
    compiled: Set(),
    compiledStale: false,
    loadPathMutated: true,
    buildExited: false,
    compiledObjVer: 0,
    bundleObjVer: 0,
    scmMtime: 1,
    bundleMtime: 0,
    stampMtime: 0,
    downstreamInvalidated: false,
    missedBundleRebuild: false,
    toolsLibBuilt: false,
    aotRanBeforeTools: false
  }

  action init = { nondet d = oneOf(Set(true, false)); s' = mkInitState(0, d) }
  action initFixed = { nondet d = oneOf(Set(true, false)); s' = mkInitState(0, d) }
  action initBugLibdirFirstWithoutActiveWait = { nondet d = oneOf(Set(true, false)); s' = mkInitState(1, d) }
  action initBugSkipHiddenImportGuard = { nondet d = oneOf(Set(true, false)); s' = mkInitState(2, d) }
  action initBugForgetRestoreLoadPath = { nondet d = oneOf(Set(true, false)); s' = mkInitState(3, d) }
  action initBugTouchBundleDirectly = { nondet d = oneOf(Set(true, false)); s' = mkInitState(4, d) }
  action initBugAdvanceStampWhenStale = { nondet d = oneOf(Set(true, false)); s' = mkInitState(5, d) }
  action initBugAotBeforeToolsBuild = { nondet d = oneOf(Set(true, false)); s' = mkInitState(6, d) }
  action initBugExcludeDirtyFromActive = { nondet d = oneOf(Set(true, false)); s' = mkInitState(7, d) }

  // 1. Compile M1 (leaf) when active
  action compileM1 = all {
    not(s.buildExited),
    1.in(s.activeIds),
    not(1.in(s.compiled)),
    s' = {
      ...s,
      ssiVer: s.ssiVer.set(1, s.srcVer.get(1)),
      completed: s.completed.union(Set(1)),
      compiled: s.compiled.union(Set(1))
    }
  }

  // 2. Expand & compile M2 (static dep M1): waits for 1 ∈ completed unless bugMode==1
  action expandAndCompileM2 = all {
    not(s.buildExited),
    2.in(s.activeIds),
    not(2.in(s.compiled)),
    (s.bugMode == 1) or 1.in(s.completed),
    val seenM1 = s.ssiVer.get(1)
    s' = {
      ...s,
      expandedWith: s.expandedWith.set(2, seenM1),
      compiledStale: s.compiledStale or (seenM1 != s.srcVer.get(1)),
      ssiVer: s.ssiVer.set(2, s.srcVer.get(2)),
      completed: s.completed.union(Set(2)),
      compiled: s.compiled.union(Set(2))
    }
  }

  // 3a. M3 expands early before M2 finishes (hidden macro-generated import M3 -> M2)
  action expandM3HiddenEarly = all {
    not(s.buildExited),
    3.in(s.activeIds),
    s.expandedWith.get(3) == -1,
    not(3.in(s.compiled)),
    s' = {
      ...s,
      snapCompleted: s.snapCompleted.set(3, s.completed),
      expandedWith: s.expandedWith.set(3, s.ssiVer.get(2))
    }
  }

  // 3b. M3 post-expansion wait + hidden-import re-expand guard (skipped if bugMode==2)
  action finalizeM3WithGuard = all {
    not(s.buildExited),
    3.in(s.activeIds),
    s.expandedWith.get(3) != -1,
    not(3.in(s.compiled)),
    2.in(s.completed),
    val finalSeenM2 =
      if (s.bugMode == 2 or 2.in(s.snapCompleted.get(3))) s.expandedWith.get(3)
      else s.ssiVer.get(2)
    s' = {
      ...s,
      expandedWith: s.expandedWith.set(3, finalSeenM2),
      compiledStale: s.compiledStale or (finalSeenM2 != s.srcVer.get(2)),
      ssiVer: s.ssiVer.set(3, s.srcVer.get(3)),
      completed: s.completed.union(Set(3)),
      compiled: s.compiled.union(Set(3))
    }
  }

  // 4. Exit make-build (normal or error): unwind-protect restores load-path (skipped if bugMode==3)
  action exitBuild = all {
    not(s.buildExited),
    s' = {
      ...s,
      buildExited: true,
      loadPathMutated: (s.bugMode == 3)
    }
  }

  // 5. Real code edit produces new compiled .o (compiledObjVer = 1)
  action compileNewObject = all {
    s.compiledObjVer == 0,
    s' = { ...s, compiledObjVer: 1, scmMtime: 1 }
  }

  // 6a. build-bundle.ss verifies bundle-up-to-date? and advances stampMtime ONLY
  //     (bugMode==4 touches bundleMtime directly; bugMode==5 advances stamp when stale)
  action verifyBundleUpToDate = all {
    (s.bugMode == 5) or (s.bundleObjVer == s.compiledObjVer),
    s.stampMtime < s.scmMtime,
    s' = {
      ...s,
      stampMtime: s.scmMtime,
      bundleMtime: if (s.bugMode == 4) s.scmMtime else s.bundleMtime,
      downstreamInvalidated: s.downstreamInvalidated or (s.bugMode == 4),
      missedBundleRebuild: s.missedBundleRebuild or (s.bundleObjVer != s.compiledObjVer)
    }
  }

  // 6b. build-bundle.ss relinks when bundleObjVer != compiledObjVer
  action relinkBundle = all {
    s.bundleObjVer != s.compiledObjVer,
    s' = {
      ...s,
      bundleObjVer: s.compiledObjVer,
      bundleMtime: s.scmMtime,
      stampMtime: s.scmMtime
    }
  }

  // 7a. Single-VM build_tools runs tools/build.ss
  action runToolsBuildInVm = all {
    not(s.toolsLibBuilt),
    s' = { ...s, toolsLibBuilt: true }
  }

  // 7b. Single-VM build_tools runs build-aot.ss (after tools/build.ss unless bugMode==6)
  action runAotCheckInSameVm = all {
    (s.bugMode == 6) or s.toolsLibBuilt,
    s' = {
      ...s,
      aotRanBeforeTools: s.aotRanBeforeTools or not(s.toolsLibBuilt)
    }
  }

  // 8. RT7-only bug transition: prematurely drop dirty M1 from activeIds into completed
  action bugDropDirtyM1FromActive = all {
    s.bugMode == 7,
    1.in(s.activeIds),
    s.ssiVer.get(1) != s.srcVer.get(1),
    s' = {
      ...s,
      activeIds: s.activeIds.exclude(Set(1)),
      completed: s.completed.union(Set(1))
    }
  }

  action step = any {
    compileM1,
    expandAndCompileM2,
    expandM3HiddenEarly,
    finalizeM3WithGuard,
    exitBuild,
    compileNewObject,
    verifyBundleUpToDate,
    relinkBundle,
    runToolsBuildInVm,
    runAotCheckInSameVm,
    bugDropDirtyM1FromActive,
  }

  val inv_CleanModulesAlwaysPreCompleted: bool =
    MODS.forall(m =>
      not(m.in(s.activeIds)) implies (m.in(s.completed) and s.ssiVer.get(m) == s.srcVer.get(m)))

  val inv_LibdirFirstResolutionSound: bool =
    not(s.compiledStale)

  val inv_HiddenMacroImportReexpandSound: bool =
    3.in(s.compiled) implies (s.expandedWith.get(3) == s.srcVer.get(2))

  val inv_LoadPathRestoredOnExit: bool =
    s.buildExited implies not(s.loadPathMutated)

  val inv_BundleVerifiedStampSound: bool =
    and {
      not(s.downstreamInvalidated),
      not(s.missedBundleRebuild),
      (s.stampMtime >= s.scmMtime and s.compiledObjVer == 0) implies (s.bundleMtime == 0),
    }

  val inv_SingleVmToolsOrderingSound: bool =
    not(s.aotRanBeforeTools)

  val safe: bool = and {
    inv_CleanModulesAlwaysPreCompleted,
    inv_LibdirFirstResolutionSound,
    inv_HiddenMacroImportReexpandSound,
    inv_LoadPathRestoredOnExit,
    inv_BundleVerifiedStampSound,
    inv_SingleVmToolsOrderingSound,
  }
}
