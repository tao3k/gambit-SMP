// -*- mode: quint; -*-
// Model 70 (M36): Parallel `link-package-bundle` / `exe:` DAG Overlap and
// `-O0` Link-Table (`<bin>__exe_.c`) Compilation with Preserved ABI Flags.
//
// Models two coupled tail-latency eliminations:
//   1. Parallel `build-directory-bundle!` Sub-DAG in `compile-executor`:
//      - Submitted AFTER `coord-nursery` exits and Stage-0 pool shuts down,
//        depending ONLY on `(active-dynamic-stage-obj-jobs pkg-bundle-dir)`
//        so it starts the instant all library `.bundle-obj/*.o` finish and
//        overlaps 100% concurrently with `exe:` linking (`prepare-executable-link`
//        + `compile-obj(exe_.c)` + `link-executable`).
//      - Calls `(build-directory-bundle! pkg-bundle-dir #f)` so it NEVER shuts
//        down the shared `gsc -i` worker pool while `exe:` jobs are still active;
//        pool teardown happens strictly after `execute-pending-compile-jobs!` drains.
//      - Falls back cleanly after executor drain for serial builds (`parallelize == 1`)
//        or clean-module stale-bundle relinks, without ever double-linking.
//   2. `-O0` Compilation for Gambit Auto-Generated Link-Table (`<bin>__exe_.c`):
//      - Appends `"-O0"` strictly for `output_-c` (`link-table? = #t`), preserving
//        all ABI flags and keeping user module objects at their configured `-O` level.

module parallel_bundle_exe_dag_and_o0_link_table {
  const N_LIBS: int
  const FAULT_MODE: int

  pure val LIBS: Set[int] = 0.to(N_LIBS - 1)

  // Build configuration
  var parallelMode: bool
  var hasExe: bool
  var userOptLevel: int          // 2 = -O2
  var exeAbiFlag: int            // 0 = default, 1 = -fsanitize=address

  // Library obj-job states: "pending" | "running" | "done" | "failed"
  var libState: int -> str
  var libOptUsed: int -> int     // optimization level actually used for user lib/fallback objs

  // Exe pipeline states: "idle" | "gsc" | "prep-link" | "link-table-cc" | "ld" | "done" | "aborted"
  var exeState: str
  var linkTableOptUsed: int      // -1 = unset, 0 = -O0, 2 = -O2
  var linkTableAbiUsed: int      // -1 = unset, else ABI flag used

  // Package bundle states: "pending" | "running-gsc" | "linking" | "published" | "skipped"
  var bundleState: str
  var bundleLinkCount: int
  var executorDrained: bool
  var gscPoolClosed: bool
  var gscClosedWhileActive: bool
  var outputCollision: bool
  var bundleStartedEarly: bool

  pure def allLibsDone(ls: int -> str): bool =
    LIBS.forall(i => ls.get(i) == "done")

  pure def anyLibFailed(ls: int -> str): bool =
    LIBS.exists(i => ls.get(i) == "failed")

  pure def allLibsFinished(ls: int -> str): bool =
    LIBS.forall(i => ls.get(i) == "done" or ls.get(i) == "failed")

  action init = all {
    parallelMode' = true,
    hasExe' = true,
    userOptLevel' = 2,
    exeAbiFlag' = 0,
    libState' = LIBS.mapBy(_ => "pending"),
    libOptUsed' = LIBS.mapBy(_ => -1),
    exeState' = "idle",
    linkTableOptUsed' = -1,
    linkTableAbiUsed' = -1,
    bundleState' = "pending",
    bundleLinkCount' = 0,
    executorDrained' = false,
    gscPoolClosed' = false,
    gscClosedWhileActive' = false,
    outputCollision' = false,
    bundleStartedEarly' = false,
  }

  // Non-deterministic build mode selection before jobs begin
  action configureBuild = {
    nondet par = oneOf(Set(true, false))
    nondet withExe = oneOf(Set(true, false))
    nondet abi = oneOf(Set(0, 1))
    all {
      LIBS.forall(i => libState.get(i) == "pending"),
      exeState == "idle",
      bundleState == "pending",
      not(executorDrained),
      parallelMode' = par,
      hasExe' = withExe,
      exeAbiFlag' = abi,
      userOptLevel' = userOptLevel,
      libState' = libState, libOptUsed' = libOptUsed,
      exeState' = exeState, linkTableOptUsed' = linkTableOptUsed, linkTableAbiUsed' = linkTableAbiUsed,
      bundleState' = bundleState, bundleLinkCount' = bundleLinkCount,
      executorDrained' = executorDrained, gscPoolClosed' = gscPoolClosed,
      gscClosedWhileActive' = gscClosedWhileActive, outputCollision' = outputCollision,
      bundleStartedEarly' = bundleStartedEarly,
    }
  }

  // Library obj-job lifecycle
  action startLibObj = {
    nondet i = oneOf(LIBS)
    val optUsed = if (FAULT_MODE == 5) 0 else userOptLevel
    all {
      not(executorDrained),
      libState.get(i) == "pending",
      libState' = libState.set(i, "running"),
      libOptUsed' = libOptUsed.set(i, optUsed),
      parallelMode' = parallelMode, hasExe' = hasExe, userOptLevel' = userOptLevel, exeAbiFlag' = exeAbiFlag,
      exeState' = exeState, linkTableOptUsed' = linkTableOptUsed, linkTableAbiUsed' = linkTableAbiUsed,
      bundleState' = bundleState, bundleLinkCount' = bundleLinkCount,
      executorDrained' = executorDrained, gscPoolClosed' = gscPoolClosed,
      gscClosedWhileActive' = gscClosedWhileActive, outputCollision' = outputCollision,
      bundleStartedEarly' = bundleStartedEarly,
    }
  }

  action finishLibObj = {
    nondet i = oneOf(LIBS)
    nondet ok = oneOf(Set(true, false))
    all {
      libState.get(i) == "running",
      libState' = libState.set(i, if (ok) "done" else "failed"),
      parallelMode' = parallelMode, hasExe' = hasExe, userOptLevel' = userOptLevel, exeAbiFlag' = exeAbiFlag,
      libOptUsed' = libOptUsed,
      exeState' = exeState, linkTableOptUsed' = linkTableOptUsed, linkTableAbiUsed' = linkTableAbiUsed,
      bundleState' = bundleState, bundleLinkCount' = bundleLinkCount,
      executorDrained' = executorDrained, gscPoolClosed' = gscPoolClosed,
      gscClosedWhileActive' = gscClosedWhileActive, outputCollision' = outputCollision,
      bundleStartedEarly' = bundleStartedEarly,
    }
  }

  // Exe fallback gsc + prepare-link + link-table (-O0) + ld
  action startExeGsc = all {
    hasExe,
    not(executorDrained),
    not(gscPoolClosed),
    exeState == "idle",
    exeState' = "gsc",
    parallelMode' = parallelMode, hasExe' = hasExe, userOptLevel' = userOptLevel, exeAbiFlag' = exeAbiFlag,
    libState' = libState, libOptUsed' = libOptUsed,
    linkTableOptUsed' = linkTableOptUsed, linkTableAbiUsed' = linkTableAbiUsed,
    bundleState' = bundleState, bundleLinkCount' = bundleLinkCount,
    executorDrained' = executorDrained, gscPoolClosed' = gscPoolClosed,
    gscClosedWhileActive' = gscClosedWhileActive, outputCollision' = outputCollision,
    bundleStartedEarly' = bundleStartedEarly,
  }

  action exePrepLink = all {
    exeState == "gsc",
    allLibsDone(libState),
    exeState' = "prep-link",
    parallelMode' = parallelMode, hasExe' = hasExe, userOptLevel' = userOptLevel, exeAbiFlag' = exeAbiFlag,
    libState' = libState, libOptUsed' = libOptUsed,
    linkTableOptUsed' = linkTableOptUsed, linkTableAbiUsed' = linkTableAbiUsed,
    bundleState' = bundleState, bundleLinkCount' = bundleLinkCount,
    executorDrained' = executorDrained, gscPoolClosed' = gscPoolClosed,
    gscClosedWhileActive' = gscClosedWhileActive, outputCollision' = outputCollision,
    bundleStartedEarly' = bundleStartedEarly,
  }

  action exeCompileLinkTable = {
    val opt = if (FAULT_MODE == 7) userOptLevel else 0
    val abi = if (FAULT_MODE == 6) (1 - exeAbiFlag) else exeAbiFlag
    all {
      exeState == "prep-link",
      exeState' = "link-table-cc",
      linkTableOptUsed' = opt,
      linkTableAbiUsed' = abi,
      parallelMode' = parallelMode, hasExe' = hasExe, userOptLevel' = userOptLevel, exeAbiFlag' = exeAbiFlag,
      libState' = libState, libOptUsed' = libOptUsed,
      bundleState' = bundleState, bundleLinkCount' = bundleLinkCount,
      executorDrained' = executorDrained, gscPoolClosed' = gscPoolClosed,
      gscClosedWhileActive' = gscClosedWhileActive, outputCollision' = outputCollision,
      bundleStartedEarly' = bundleStartedEarly,
    }
  }

  action exeLinkDone = all {
    exeState == "link-table-cc",
    exeState' = "done",
    parallelMode' = parallelMode, hasExe' = hasExe, userOptLevel' = userOptLevel, exeAbiFlag' = exeAbiFlag,
    libState' = libState, libOptUsed' = libOptUsed,
    linkTableOptUsed' = linkTableOptUsed, linkTableAbiUsed' = linkTableAbiUsed,
    bundleState' = bundleState, bundleLinkCount' = bundleLinkCount,
    executorDrained' = executorDrained, gscPoolClosed' = gscPoolClosed,
    gscClosedWhileActive' = gscClosedWhileActive, outputCollision' = outputCollision,
    bundleStartedEarly' = bundleStartedEarly,
  }

  action exeAbortOnLibFail = all {
    hasExe,
    anyLibFailed(libState),
    exeState != "done" and exeState != "aborted",
    exeState' = "aborted",
    parallelMode' = parallelMode, hasExe' = hasExe, userOptLevel' = userOptLevel, exeAbiFlag' = exeAbiFlag,
    libState' = libState, libOptUsed' = libOptUsed,
    linkTableOptUsed' = linkTableOptUsed, linkTableAbiUsed' = linkTableAbiUsed,
    bundleState' = bundleState, bundleLinkCount' = bundleLinkCount,
    executorDrained' = executorDrained, gscPoolClosed' = gscPoolClosed,
    gscClosedWhileActive' = gscClosedWhileActive, outputCollision' = outputCollision,
    bundleStartedEarly' = bundleStartedEarly,
  }

  // Parallel `link-package-bundle` DAG job overlapping `exe:`!
  action startParallelBundle = {
    val depsOk =
      if (FAULT_MODE == 1) true
      else if (FAULT_MODE == 2) allLibsFinished(libState)
      else allLibsDone(libState)
    val early = not(allLibsDone(libState))
    val collide = (FAULT_MODE == 4) and (exeState == "gsc" or exeState == "prep-link" or exeState == "link-table-cc")
    all {
      parallelMode,
      not(executorDrained),
      not(gscPoolClosed),
      bundleState == "pending",
      depsOk,
      bundleState' = "running-gsc",
      bundleStartedEarly' = (bundleStartedEarly or early),
      outputCollision' = (outputCollision or collide),
      parallelMode' = parallelMode, hasExe' = hasExe, userOptLevel' = userOptLevel, exeAbiFlag' = exeAbiFlag,
      libState' = libState, libOptUsed' = libOptUsed,
      exeState' = exeState, linkTableOptUsed' = linkTableOptUsed, linkTableAbiUsed' = linkTableAbiUsed,
      bundleLinkCount' = bundleLinkCount,
      executorDrained' = executorDrained, gscPoolClosed' = gscPoolClosed,
      gscClosedWhileActive' = gscClosedWhileActive,
    }
  }

  action finishParallelBundle = {
    val prematureClose = FAULT_MODE == 3
    val closeHit = prematureClose and (exeState == "gsc")
    all {
      bundleState == "running-gsc",
      bundleState' = "published",
      bundleLinkCount' = bundleLinkCount + 1,
      gscPoolClosed' = (gscPoolClosed or prematureClose),
      gscClosedWhileActive' = (gscClosedWhileActive or closeHit),
      parallelMode' = parallelMode, hasExe' = hasExe, userOptLevel' = userOptLevel, exeAbiFlag' = exeAbiFlag,
      libState' = libState, libOptUsed' = libOptUsed,
      exeState' = exeState, linkTableOptUsed' = linkTableOptUsed, linkTableAbiUsed' = linkTableAbiUsed,
      executorDrained' = executorDrained, outputCollision' = outputCollision,
      bundleStartedEarly' = bundleStartedEarly,
    }
  }

  // Drain `execute-pending-compile-jobs!` and run fallback bundle link if serial (and not yet linked)
  action drainExecutorAndFallback = {
    val libsOk = allLibsDone(libState)
    val libsAllDoneOrFail = allLibsFinished(libState)
    val exeFinished = (not(hasExe)) or exeState == "done" or exeState == "aborted"
    val dagBundleDone =
      if (parallelMode and libsOk) (bundleState == "published")
      else (bundleState == "pending" or bundleState == "published")
    val doFallback =
      if (FAULT_MODE == 8) (if (parallelMode) libsOk else false)
      else (libsOk and bundleState != "published")
    all {
      not(executorDrained),
      libsAllDoneOrFail,
      exeFinished,
      dagBundleDone,
      executorDrained' = true,
      bundleState' = if (doFallback) "published" else (if (libsOk) bundleState else "skipped"),
      bundleLinkCount' = if (doFallback) (bundleLinkCount + 1) else bundleLinkCount,
      gscPoolClosed' = true,
      gscClosedWhileActive' = gscClosedWhileActive,
      parallelMode' = parallelMode, hasExe' = hasExe, userOptLevel' = userOptLevel, exeAbiFlag' = exeAbiFlag,
      libState' = libState, libOptUsed' = libOptUsed,
      exeState' = exeState, linkTableOptUsed' = linkTableOptUsed, linkTableAbiUsed' = linkTableAbiUsed,
      outputCollision' = outputCollision, bundleStartedEarly' = bundleStartedEarly,
    }
  }

  action step = any {
    configureBuild,
    startLibObj,
    finishLibObj,
    startExeGsc,
    exePrepLink,
    exeCompileLinkTable,
    exeLinkDone,
    exeAbortOnLibFail,
    startParallelBundle,
    finishParallelBundle,
    drainExecutorAndFallback,
  }

  // ==================== SAFETY INVARIANTS ====================

  // 1. Parallel bundle job NEVER starts before all library obj-jobs finish.
  val inv_BundleStartsOnlyAfterAllLibObjsDone: bool =
    not(bundleStartedEarly)

  // 2. Bundle NEVER publishes when any library obj-job failed.
  val inv_BundleNeverPublishesOnLibFailure: bool =
    anyLibFailed(libState) implies bundleState != "published"

  // 3. Shared gsc worker pool NEVER shuts down while exe gsc job is active.
  val inv_BundleNeverShutsDownActiveGscPool: bool =
    not(gscClosedWhileActive)

  // 4. Parallel exe link & bundle link have 100% disjoint temporary & final outputs.
  val inv_ExeAndBundleOverlapSafely: bool =
    not(outputCollision)

  // 5. User module objects ALWAYS compile at configured userOptLevel (never downgraded to -O0).
  val inv_UserModulesKeepConfiguredOptLevel: bool =
    LIBS.forall(i => libOptUsed.get(i) == -1 or libOptUsed.get(i) == userOptLevel)

  // 6. Auto-generated link-table (<bin>__exe_.c) ALWAYS uses -O0 AND preserves exact exeAbiFlag.
  val inv_LinkTableUsesO0WithoutDroppingAbiFlags: bool =
    (linkTableOptUsed == -1 or linkTableOptUsed == 0) and
    (linkTableAbiUsed == -1 or linkTableAbiUsed == exeAbiFlag)

  // 7. After clean executor drain (all libs ok), bundle is published EXACTLY ONCE (both parallel & serial).
  val inv_FallbackBundleCoversSerialOrStaleNoCompile: bool =
    (executorDrained and allLibsDone(libState)) implies (bundleState == "published" and bundleLinkCount == 1)

  val safetyInv: bool =
    inv_BundleStartsOnlyAfterAllLibObjsDone and
    inv_BundleNeverPublishesOnLibFailure and
    inv_BundleNeverShutsDownActiveGscPool and
    inv_ExeAndBundleOverlapSafely and
    inv_UserModulesKeepConfiguredOptLevel and
    inv_LinkTableUsesO0WithoutDroppingAbiFlags and
    inv_FallbackBundleCoversSerialOrStaleNoCompile
}

module parallel_bundle_exe_dag_and_o0_link_table_ok {
  import parallel_bundle_exe_dag_and_o0_link_table(N_LIBS = 3, FAULT_MODE = 0).*
}
module parallel_bundle_exe_dag_and_o0_link_table_sim {
  import parallel_bundle_exe_dag_and_o0_link_table(N_LIBS = 6, FAULT_MODE = 0).*
}
module parallel_bundle_exe_dag_and_o0_link_table_fault1 {
  import parallel_bundle_exe_dag_and_o0_link_table(N_LIBS = 3, FAULT_MODE = 1).*
}
module parallel_bundle_exe_dag_and_o0_link_table_fault2 {
  import parallel_bundle_exe_dag_and_o0_link_table(N_LIBS = 3, FAULT_MODE = 2).*
}
module parallel_bundle_exe_dag_and_o0_link_table_fault3 {
  import parallel_bundle_exe_dag_and_o0_link_table(N_LIBS = 3, FAULT_MODE = 3).*
}
module parallel_bundle_exe_dag_and_o0_link_table_fault4 {
  import parallel_bundle_exe_dag_and_o0_link_table(N_LIBS = 3, FAULT_MODE = 4).*
}
module parallel_bundle_exe_dag_and_o0_link_table_fault5 {
  import parallel_bundle_exe_dag_and_o0_link_table(N_LIBS = 3, FAULT_MODE = 5).*
}
module parallel_bundle_exe_dag_and_o0_link_table_fault6 {
  import parallel_bundle_exe_dag_and_o0_link_table(N_LIBS = 3, FAULT_MODE = 6).*
}
module parallel_bundle_exe_dag_and_o0_link_table_fault7 {
  import parallel_bundle_exe_dag_and_o0_link_table(N_LIBS = 3, FAULT_MODE = 7).*
}
module parallel_bundle_exe_dag_and_o0_link_table_fault8 {
  import parallel_bundle_exe_dag_and_o0_link_table(N_LIBS = 3, FAULT_MODE = 8).*
}
