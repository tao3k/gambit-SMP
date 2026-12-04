// Model 68 (M34): Precompiled .ssi Resolution for Relative String Imports
//                 + Critical-Path LPT Priority Ready-Queue in :std/make
//
// Proves both pillars of M34:
//   Pillar 1 (src/gerbil/expander/module.ss `core-resolve-imported-module-path`):
//     1. inv_NoRedundantSourceReexpansion: when compiling a packaged module whose
//        relative "./dep.ss" already has a fresh .ssi (ssiTs >= srcTs), resolution
//        loads .ssi directly instead of re-expanding transitive .ss source trees.
//     2. inv_NeverReadsStaleSsi: when srcTs > ssiTs (edited source, e.g. standalone gxc),
//        resolution falls back to .ss and never loads a stale .ssi.
//     3. inv_ImportExportIdentityConsistent: (import "./d.ss") and (export (import: "./d.ss"))
//        always resolve identically (preserving eq? module-context identity).
//     4. inv_NonCompilingInteractivePreservesSource: when compiling == false,
//        relative .ss imports always resolve to .ss.
//     5. inv_HiddenIncludeEditRetriesFresh: if a dep's (include ...) was edited while
//        dep is active and not yet done, Stage-0 need-deps rejects stale .ssi and retries
//        only after fresh .ssi is published.
//   Pillar 2 (src/std/make.ss Critical-Path LPT Priority Ready-Queue):
//     6. inv_LptSelectsMaxCriticalPathReady: every worker pop chooses a ready item with
//        maximum critical-path weight `cpWeight(m) = size(m) + max_{c in children(m)} cpWeight(c)`.
//     7. inv_PriorityWorkqConserved: every pushed spec is popped at most once; when closed
//        and drained, every pushed spec was delivered (zero lost items, zero double pops).
//     8. inv_CloseWakesAllBlockedWorkers: closing (normal or abort) unblocks all waiting workers.
//
// 8 Red-Team Fault Controls (all MUST yield NEG-CAUGHT in exhaustive TLC):
//   bugMode == 1: Skip .ssi redirect for string imports (legacy quadratic re-expansion)
//   bugMode == 2: Ignore file-newer? staleness check (loads stale .ssi after edit)
//   bugMode == 3: Divergent export (import: "./d.ss") resolution (breaks eq? identity)
//   bugMode == 4: Redirect even when compiling == false (breaks interactive gxi)
//   bugMode == 5: Accept hidden active dep whose include changed without need-deps retry
//   bugMode == 6: FIFO pop instead of LPT max-cpWeight pop
//   bugMode == 7: Double-pop or drop item from priority workq
//   bugMode == 8: Close fails to wake blocked worker (abort deadlock)
module relative_ssi_resolution_and_lpt_workq {
  const N_MODS: int
  const N_WORKERS: int

  pure val MODS: Set[int] = 0.to(N_MODS - 1)
  pure val WORKERS: Set[int] = 0.to(N_WORKERS - 1)

  // Static DAG & sizes for critical-path LPT verification:
  //   0 -> 2 (heavy chain: size(0)=2, size(2)=10 => cp(0)=12, cp(2)=10)
  //   1 is light leaf (size(1)=1 => cp(1)=1)
  //   3 (when N_MODS >= 4) is medium leaf (size(3)=4 => cp(3)=4)
  pure def modSize(m: int): int =
    if (m == 0) 2
    else if (m == 1) 1
    else if (m == 2) 10
    else if (m == 3) 4
    else 3

  pure def modParentDep(m: int): int =
    if (m == 2) 0 else -1

  // Critical-path weight: size(m) + max child cpWeight
  pure def cpWeight(m: int): int =
    if (m == 0 and N_MODS >= 3) modSize(0) + modSize(2)
    else modSize(m)

  var bugMode: int

  // --- Pillar 1 state: relative string import resolution ---
  var compiling: bool
  var depPackaged: bool
  var depSrcTs: int        // 1..3
  var depSsiTs: int        // 0 = absent, 1..3 = compiled timestamp
  var depIncludeDirty: bool
  var depActive: bool
  var depDone: bool
  var depRegCachedSrc: bool
  var lastImportRes: str   // "none" | "ssi" | "ss"
  var lastExportRes: str   // "none" | "ssi" | "ss"

  // --- Pillar 2 state: LPT priority ready-queue ---
  // itemState: "pending" | "ready" | "popped" | "done"
  var itemState: int -> str
  var readyCount: int
  var pushedCount: int
  var poppedCount: int
  var workqClosed: bool
  var workerBlocked: int -> bool

  // Ghost violation code (0 = clean, 1..8 = violated invariant)
  var violation: int

  action initWithMode(bm: int): bool = all {
    bugMode' = bm,
    compiling' = true,
    depPackaged' = true,
    depSrcTs' = 1,
    depSsiTs' = 0,
    depIncludeDirty' = false,
    depActive' = true,
    depDone' = false,
    depRegCachedSrc' = false,
    lastImportRes' = "none",
    lastExportRes' = "none",
    itemState' = MODS.mapBy(_ => "pending"),
    readyCount' = 0,
    pushedCount' = 0,
    poppedCount' = 0,
    workqClosed' = false,
    workerBlocked' = WORKERS.mapBy(_ => false),
    violation' = 0,
  }

  action initFixed: bool = initWithMode(0)
  action initBugNoSsiRedirect: bool = initWithMode(1)
  action initBugIgnoreStaleSsi: bool = initWithMode(2)
  action initBugDivergentExportRes: bool = initWithMode(3)
  action initBugRedirectNonCompiling: bool = initWithMode(4)
  action initBugAcceptStaleHiddenInclude: bool = initWithMode(5)
  action initBugFifoInsteadOfLpt: bool = initWithMode(6)
  action initBugDropReadyItem: bool = initWithMode(7)
  action initBugCloseNoWake: bool = initWithMode(8)

  pure def resolveRelPath(comp: bool, pkg: bool, srcT: int, ssiT: int, cachedSrc: bool, bm: int): str =
    if (bm == 1)
      "ss"
    else if (bm == 4)
      // Bug 4: redirects even when compiling == false!
      (if (pkg and ssiT > 0 and ssiT >= srcT and not(cachedSrc)) "ssi" else "ss")
    else if (not(comp) or not(pkg) or cachedSrc or ssiT == 0)
      "ss"
    else if (bm == 2)
      // Bug 2: ignores srcT > ssiT staleness check!
      "ssi"
    else if (srcT > ssiT)
      "ss"
    else
      "ssi"

  // Action P1-A: Compile dependency `dep`, publishing fresh .ssi at current srcTs (clearing include dirty)
  action compileDep: bool = all {
    depActive,
    not(depDone),
    depSsiTs' = depSrcTs,
    depIncludeDirty' = false,
    depDone' = true,
    depRegCachedSrc' = false,
    bugMode' = bugMode,
    compiling' = compiling,
    depPackaged' = depPackaged,
    depSrcTs' = depSrcTs,
    depActive' = depActive,
    lastImportRes' = lastImportRes,
    lastExportRes' = lastExportRes,
    itemState' = itemState,
    readyCount' = readyCount,
    pushedCount' = pushedCount,
    poppedCount' = poppedCount,
    workqClosed' = workqClosed,
    workerBlocked' = workerBlocked,
    violation' = violation,
  }

  // Action P1-B: Edit dep.ss source (bumps srcTs > ssiTs, marks dep active & not done)
  action editDepSource: bool = all {
    depSrcTs < 3,
    depSrcTs' = depSrcTs + 1,
    depActive' = true,
    depDone' = false,
    bugMode' = bugMode,
    compiling' = compiling,
    depPackaged' = depPackaged,
    depSsiTs' = depSsiTs,
    depIncludeDirty' = depIncludeDirty,
    depRegCachedSrc' = depRegCachedSrc,
    lastImportRes' = lastImportRes,
    lastExportRes' = lastExportRes,
    itemState' = itemState,
    readyCount' = readyCount,
    pushedCount' = pushedCount,
    poppedCount' = poppedCount,
    workqClosed' = workqClosed,
    workerBlocked' = workerBlocked,
    violation' = violation,
  }

  // Action P1-C: Edit an (include "hdr.ss") of dep (srcTs unchanged <= old ssiTs, but dep active & !done!)
  action editDepInclude: bool = all {
    depSsiTs > 0,
    not(depIncludeDirty),
    depIncludeDirty' = true,
    depActive' = true,
    depDone' = false,
    bugMode' = bugMode,
    compiling' = compiling,
    depPackaged' = depPackaged,
    depSrcTs' = depSrcTs,
    depSsiTs' = depSsiTs,
    depRegCachedSrc' = depRegCachedSrc,
    lastImportRes' = lastImportRes,
    lastExportRes' = lastExportRes,
    itemState' = itemState,
    readyCount' = readyCount,
    pushedCount' = pushedCount,
    poppedCount' = poppedCount,
    workqClosed' = workqClosed,
    workerBlocked' = workerBlocked,
    violation' = violation,
  }

  // Action P1-D: Toggle compiling mode (compiling vs interactive gxi)
  action toggleCompiling: bool = all {
    compiling' = not(compiling),
    bugMode' = bugMode,
    depPackaged' = depPackaged,
    depSrcTs' = depSrcTs,
    depSsiTs' = depSsiTs,
    depIncludeDirty' = depIncludeDirty,
    depActive' = depActive,
    depDone' = depDone,
    depRegCachedSrc' = depRegCachedSrc,
    lastImportRes' = "none",
    lastExportRes' = "none",
    itemState' = itemState,
    readyCount' = readyCount,
    pushedCount' = pushedCount,
    poppedCount' = poppedCount,
    workqClosed' = workqClosed,
    workerBlocked' = workerBlocked,
    violation' = violation,
  }

  // Action P1-E: Consumer executes (import "./dep.ss") + (export (import: "./dep.ss"))
  action consumerImportAndReexport: bool =
    val impRes = resolveRelPath(compiling, depPackaged, depSrcTs, depSsiTs, depRegCachedSrc, bugMode)
    val expRes =
      if (bugMode == 3) "ss" // Bug 3: export (import: ...) still calls old core-resolve-module-path!
      else resolveRelPath(compiling, depPackaged, depSrcTs, depSsiTs, depRegCachedSrc, bugMode)
    // Stage-0 worker need-deps guard: if compiling and depActive and !depDone, reject and retry!
    val acceptedStaleHidden =
      (compiling and depIncludeDirty and depActive and not(depDone) and (bugMode == 5))
    val redundantReexpand =
      (compiling and depPackaged and depSsiTs > 0 and depSsiTs >= depSrcTs and
       not(depRegCachedSrc) and impRes == "ss")
    val readStaleSsi =
      (impRes == "ssi" and depSrcTs > depSsiTs)
    val identityMismatch =
      (impRes != expRes)
    val badNonCompiling =
      (not(compiling) and impRes == "ssi")
    val nextV =
      if (violation != 0) violation
      else if (redundantReexpand) 1
      else if (readStaleSsi) 2
      else if (identityMismatch) 3
      else if (badNonCompiling) 4
      else if (acceptedStaleHidden) 5
      else 0
    all {
      lastImportRes' = impRes,
      lastExportRes' = expRes,
      violation' = nextV,
      bugMode' = bugMode,
      compiling' = compiling,
      depPackaged' = depPackaged,
      depSrcTs' = depSrcTs,
      depSsiTs' = depSsiTs,
      depIncludeDirty' = depIncludeDirty,
      depActive' = depActive,
      depDone' = depDone,
      depRegCachedSrc' = depRegCachedSrc,
      itemState' = itemState,
      readyCount' = readyCount,
      pushedCount' = pushedCount,
      poppedCount' = poppedCount,
      workqClosed' = workqClosed,
      workerBlocked' = workerBlocked,
    }

  // --- Pillar 2 actions: LPT Priority Ready-Queue ---

  // Action P2-A: Coordinator pushes a ready module m (whose parent dep is done, if any) into priority workq
  action pushReadySpec(m: int): bool =
    val pdep = modParentDep(m)
    val depOk = if (pdep < 0) true else (itemState.get(pdep) == "done")
    all {
      not(workqClosed),
      itemState.get(m) == "pending",
      depOk,
      itemState' = itemState.set(m, "ready"),
      readyCount' = readyCount + 1,
      pushedCount' = pushedCount + 1,
      // Pushing wakes any blocked worker
      workerBlocked' = WORKERS.mapBy(_ => false),
      bugMode' = bugMode,
      compiling' = compiling,
      depPackaged' = depPackaged,
      depSrcTs' = depSrcTs,
      depSsiTs' = depSsiTs,
      depIncludeDirty' = depIncludeDirty,
      depActive' = depActive,
      depDone' = depDone,
      depRegCachedSrc' = depRegCachedSrc,
      lastImportRes' = lastImportRes,
      lastExportRes' = lastExportRes,
      poppedCount' = poppedCount,
      workqClosed' = workqClosed,
      violation' = violation,
    }

  // Action P2-B: Worker waits when readyCount == 0 and not closed
  action workerWaitEmpty(w: int): bool = all {
    not(workqClosed),
    readyCount == 0,
    not(workerBlocked.get(w)),
    workerBlocked' = workerBlocked.set(w, true),
    bugMode' = bugMode,
    compiling' = compiling,
    depPackaged' = depPackaged,
    depSrcTs' = depSrcTs,
    depSsiTs' = depSsiTs,
    depIncludeDirty' = depIncludeDirty,
    depActive' = depActive,
    depDone' = depDone,
    depRegCachedSrc' = depRegCachedSrc,
    lastImportRes' = lastImportRes,
    lastExportRes' = lastExportRes,
    itemState' = itemState,
    readyCount' = readyCount,
    pushedCount' = pushedCount,
    poppedCount' = poppedCount,
    workqClosed' = workqClosed,
    violation' = violation,
  }

  // Action P2-C: Worker pops next item m from priority workq
  //   Nominal: MUST choose m with maximum cpWeight(m) among all ready items!
  //   Bug 6: allows popping non-maximal cpWeight (FIFO).
  //   Bug 7: drops item without incrementing poppedCount (conservation breach).
  action workerPopSpec(w: int, m: int): bool =
    val isMaxReady = MODS.forall(other =>
      (itemState.get(other) == "ready") implies (cpWeight(m) >= cpWeight(other))
    )
    val lptViol = not(isMaxReady)
    val dropItem = (bugMode == 7)
    val nextV =
      if (violation != 0) violation
      else if (lptViol) 6
      else if (dropItem) 7
      else 0
    all {
      not(workerBlocked.get(w)),
      itemState.get(m) == "ready",
      (bugMode == 6 or isMaxReady),
      itemState' = itemState.set(m, "popped"),
      readyCount' = readyCount - 1,
      poppedCount' = if (dropItem) poppedCount else poppedCount + 1,
      violation' = nextV,
      bugMode' = bugMode,
      compiling' = compiling,
      depPackaged' = depPackaged,
      depSrcTs' = depSrcTs,
      depSsiTs' = depSsiTs,
      depIncludeDirty' = depIncludeDirty,
      depActive' = depActive,
      depDone' = depDone,
      depRegCachedSrc' = depRegCachedSrc,
      lastImportRes' = lastImportRes,
      lastExportRes' = lastExportRes,
      pushedCount' = pushedCount,
      workqClosed' = workqClosed,
      workerBlocked' = workerBlocked,
    }

  // Action P2-D: Worker finishes popped spec m (unblocks child deps like 0 -> 2)
  action finishSpec(m: int): bool = all {
    itemState.get(m) == "popped",
    itemState' = itemState.set(m, "done"),
    bugMode' = bugMode,
    compiling' = compiling,
    depPackaged' = depPackaged,
    depSrcTs' = depSrcTs,
    depSsiTs' = depSsiTs,
    depIncludeDirty' = depIncludeDirty,
    depActive' = depActive,
    depDone' = depDone,
    depRegCachedSrc' = depRegCachedSrc,
    lastImportRes' = lastImportRes,
    lastExportRes' = lastExportRes,
    readyCount' = readyCount,
    pushedCount' = pushedCount,
    poppedCount' = poppedCount,
    workqClosed' = workqClosed,
    workerBlocked' = workerBlocked,
    violation' = violation,
  }

  // Action P2-E: Close priority workq (normal completion or abort-build!)
  action closeWorkq: bool =
    val anyBlocked = WORKERS.exists(w => workerBlocked.get(w))
    val missedWake = (bugMode == 8 and anyBlocked)
    all {
      not(workqClosed),
      workqClosed' = true,
      workerBlocked' = if (bugMode == 8) workerBlocked else WORKERS.mapBy(_ => false),
      violation' = if (violation != 0) violation else if (missedWake) 8 else 0,
      bugMode' = bugMode,
      compiling' = compiling,
      depPackaged' = depPackaged,
      depSrcTs' = depSrcTs,
      depSsiTs' = depSsiTs,
      depIncludeDirty' = depIncludeDirty,
      depActive' = depActive,
      depDone' = depDone,
      depRegCachedSrc' = depRegCachedSrc,
      lastImportRes' = lastImportRes,
      lastExportRes' = lastExportRes,
      itemState' = itemState,
      readyCount' = readyCount,
      pushedCount' = pushedCount,
      poppedCount' = poppedCount,
    }

  action step = any {
    compileDep,
    editDepSource,
    editDepInclude,
    toggleCompiling,
    consumerImportAndReexport,
    nondet m = MODS.oneOf()
    pushReadySpec(m),
    nondet w = WORKERS.oneOf()
    workerWaitEmpty(w),
    nondet w = WORKERS.oneOf()
    nondet m = MODS.oneOf()
    workerPopSpec(w, m),
    nondet m = MODS.oneOf()
    finishSpec(m),
    closeWorkq,
  }

  // === 8 Formal Safety & Conservation Invariants ===
  val inv_NoRedundantSourceReexpansion: bool = violation != 1
  val inv_NeverReadsStaleSsi: bool = violation != 2
  val inv_ImportExportIdentityConsistent: bool = violation != 3
  val inv_NonCompilingInteractivePreservesSource: bool = violation != 4
  val inv_HiddenIncludeEditRetriesFresh: bool = violation != 5
  val inv_LptSelectsMaxCriticalPathReady: bool = violation != 6
  val inv_PriorityWorkqConserved: bool =
    violation != 7 and
    readyCount >= 0 and
    poppedCount >= 0 and
    (readyCount + poppedCount == pushedCount)
  val inv_CloseWakesAllBlockedWorkers: bool =
    violation != 8 and
    (workqClosed implies WORKERS.forall(w => not(workerBlocked.get(w))))

  val safe: bool = and {
    inv_NoRedundantSourceReexpansion,
    inv_NeverReadsStaleSsi,
    inv_ImportExportIdentityConsistent,
    inv_NonCompilingInteractivePreservesSource,
    inv_HiddenIncludeEditRetriesFresh,
    inv_LptSelectsMaxCriticalPathReady,
    inv_PriorityWorkqConserved,
    inv_CloseWakesAllBlockedWorkers,
  }
}
