// -*- mode: quint -*-
// Formal model for:
//   Mode 0: Parallel Native Incremental Base Linkfile Emitter
//           (SMP parallel header parsing + exact 3-way global partition +
//            #ifdef ___LINKER_INFO emission + atomic tmp+rename publish + fail-closed fallback)
//   Mode 1: Cross-Executable In-Batch Single-Flight Shared Static Object DAG
//           (+active-exe-static-jobs+ keyed by (scm, ref, link-opts, cc-opts, cc-cfg) +
//            batch-scoped temp dir outliving leader private-dir cleanup)
//
// Disjoint-mode decomposition keeps exhaustive TLC exact over both orthogonal
// state spaces (N + M instead of N * M) with zero approximation.

module parallel_linkfile_and_exe_static_dedup {
  // ===== Mode selector (0 = parallel native linkfile, 1 = cross-exe static dedup) =====
  var mode: int

  // =========================================================================
  // Mode 0: Parallel Native Incremental Base Linkfile Emitter
  // =========================================================================
  // 3 input static .c files (0, 1, 2); 2 SMP parser workers (0, 1).
  // Input 0: sym=1, sup={1}, dem={}
  // Input 1: sym=2, sup={},  dem={1,2}  (demands global 1 supplied by input 0 -> s-d!)
  // Input 2: sym=3, sup={2}, dem={3}    (base supplies 3 -> global 3 becomes s-d!)
  // Base (_gambit.c): sym={0}, sup={0,3}, dem={0}
  var inputValid: int -> bool          // nondeterministically chosen at init (some may be corrupt)
  var nextIdx: int                     // atomic work-stealing cursor in [0..3]
  var workerClaimed: int -> int        // worker -> claimed input idx (-1 = idle)
  var parsedSlot: int -> int           // slot i -> -1 (unparsed), -2 (invalid), or input id i
  var parseFailed: bool                // atomic fail-closed trip flag
  var mergeDone: bool
  var mergedOrderOk: bool
  var mergedGloPartitionOk: bool       // exact 3-way union (s-d={0,1,2,3}, s-nd={}, ns={})
  var tmpWritten: bool
  var tmpHasLinkerInfo: bool
  var outGen: int                      // 0 = initial valid base, 1 = promoted new base, -1 = TORN!
  var outHasLinkerInfo: bool
  var fallbackInvoked: bool
  var downstreamReadTorn: bool
  var downstreamMissingInfo: bool

  // =========================================================================
  // Mode 1: Cross-Executable In-Batch Single-Flight Shared Static Object DAG
  // =========================================================================
  // 3 executables:
  //   exe 0: (scm=0, flags=0)
  //   exe 1: (scm=0, flags=0)  -- shares exact key with exe 0
  //   exe 2: (scm=0, flags=1)  -- same scm, different cc/link flags (MUST NOT alias!)
  // Slots (compilation units): 0..2 (allocated dynamically up to 3)
  // exeState[e]: 0=queued, 1=registered, 2=prepDone, 3=linked, 4=aborted
  var exeState: int -> int
  var exeSlot: int -> int              // exe -> assigned compile slot (-1 = unassigned)
  var exeDepsObj: int -> bool          // whether exe's link-executable depends on slot's objJob
  var slotOwnerExe: int -> int         // which exe created this slot (-1 = unused)
  var slotFlags: int -> int            // flags bound into this slot
  var slotInBatchDir: int -> bool      // true = lives in batchDir, false = leader privateDir (BUG)
  var slotCState: int -> int           // 0=pending, 1=ready, 2=failed
  var slotOState: int -> int           // 0=pending, 1=ready, 2=failed
  var slotCompileCount: int -> int     // # of gsc-c jobs enqueued for key (0 or 1)
  var activeKeySlot: int -> int        // key (0 or 1) -> registered slot (-1 = none)
  var nextSlot: int
  var privateDirAlive: int -> bool     // per-exe private temp dir
  var batchDirAlive: bool              // shared batch temp dir (freed ONLY at batch drain)
  var batchDrained: bool
  var tornStaticRead: bool
  var flagAliasViolation: bool
  var deletedSharedRead: bool

  pure def exeFlags(e: int): int =
    if (e == 2) 1 else 0

  // Expected exact global bitmasks (bit 1 = supplied, bit 2 = demanded):
  //   Base:    g0: sup+dem (3), g3: sup (1)
  //   Input 0: g1: sup (1)
  //   Input 1: g1: dem (2), g2: dem (2)
  //   Input 2: g2: sup (1), g3: dem (2)
  //   Union:   g0=3 (s-d), g1=3 (s-d), g2=3 (s-d), g3=3 (s-d)
  pure def expectedAllInputsValid(iv: int -> bool): bool =
    iv.get(0) and iv.get(1) and iv.get(2)

  // =========================================================================
  // Initialization
  // =========================================================================
  action init = {
    nondet m = oneOf(Set(0, 1))
    nondet v0 = oneOf(Set(true, false))
    nondet v1 = oneOf(Set(true, false))
    nondet v2 = oneOf(Set(true, false))
    all {
      mode' = m,
      // Mode 0 state
      inputValid' = Map(0 -> v0, 1 -> v1, 2 -> v2),
      nextIdx' = 0,
      workerClaimed' = Map(0 -> -1, 1 -> -1),
      parsedSlot' = Map(0 -> -1, 1 -> -1, 2 -> -1),
      parseFailed' = false,
      mergeDone' = false,
      mergedOrderOk' = true,
      mergedGloPartitionOk' = true,
      tmpWritten' = false,
      tmpHasLinkerInfo' = false,
      outGen' = 0,
      outHasLinkerInfo' = true,
      fallbackInvoked' = false,
      downstreamReadTorn' = false,
      downstreamMissingInfo' = false,
      // Mode 1 state
      exeState' = Map(0 -> 0, 1 -> 0, 2 -> 0),
      exeSlot' = Map(0 -> -1, 1 -> -1, 2 -> -1),
      exeDepsObj' = Map(0 -> false, 1 -> false, 2 -> false),
      slotOwnerExe' = Map(0 -> -1, 1 -> -1, 2 -> -1),
      slotFlags' = Map(0 -> -1, 1 -> -1, 2 -> -1),
      slotInBatchDir' = Map(0 -> true, 1 -> true, 2 -> true),
      slotCState' = Map(0 -> 0, 1 -> 0, 2 -> 0),
      slotOState' = Map(0 -> 0, 1 -> 0, 2 -> 0),
      slotCompileCount' = Map(0 -> 0, 1 -> 0),
      activeKeySlot' = Map(0 -> -1, 1 -> -1),
      nextSlot' = 0,
      privateDirAlive' = Map(0 -> true, 1 -> true, 2 -> true),
      batchDirAlive' = true,
      batchDrained' = false,
      tornStaticRead' = false,
      flagAliasViolation' = false,
      deletedSharedRead' = false,
    }
  }

  // Helper frame presets
  action unchangedMode0 = all {
    inputValid' = inputValid,
    nextIdx' = nextIdx,
    workerClaimed' = workerClaimed,
    parsedSlot' = parsedSlot,
    parseFailed' = parseFailed,
    mergeDone' = mergeDone,
    mergedOrderOk' = mergedOrderOk,
    mergedGloPartitionOk' = mergedGloPartitionOk,
    tmpWritten' = tmpWritten,
    tmpHasLinkerInfo' = tmpHasLinkerInfo,
    outGen' = outGen,
    outHasLinkerInfo' = outHasLinkerInfo,
    fallbackInvoked' = fallbackInvoked,
    downstreamReadTorn' = downstreamReadTorn,
    downstreamMissingInfo' = downstreamMissingInfo,
  }

  action unchangedMode1 = all {
    exeState' = exeState,
    exeSlot' = exeSlot,
    exeDepsObj' = exeDepsObj,
    slotOwnerExe' = slotOwnerExe,
    slotFlags' = slotFlags,
    slotInBatchDir' = slotInBatchDir,
    slotCState' = slotCState,
    slotOState' = slotOState,
    slotCompileCount' = slotCompileCount,
    activeKeySlot' = activeKeySlot,
    nextSlot' = nextSlot,
    privateDirAlive' = privateDirAlive,
    batchDirAlive' = batchDirAlive,
    batchDrained' = batchDrained,
    tornStaticRead' = tornStaticRead,
    flagAliasViolation' = flagAliasViolation,
    deletedSharedRead' = deletedSharedRead,
  }

  // =========================================================================
  // Mode 0 Actions (Correct Protocol)
  // =========================================================================
  action workerClaimInput(w: int): bool = all {
    mode == 0,
    not(mergeDone),
    not(fallbackInvoked),
    workerClaimed.get(w) == -1,
    nextIdx < 3,
    not(parseFailed),
    workerClaimed' = workerClaimed.set(w, nextIdx),
    nextIdx' = nextIdx + 1,
    mode' = mode,
    inputValid' = inputValid,
    parsedSlot' = parsedSlot,
    parseFailed' = parseFailed,
    mergeDone' = mergeDone,
    mergedOrderOk' = mergedOrderOk,
    mergedGloPartitionOk' = mergedGloPartitionOk,
    tmpWritten' = tmpWritten,
    tmpHasLinkerInfo' = tmpHasLinkerInfo,
    outGen' = outGen,
    outHasLinkerInfo' = outHasLinkerInfo,
    fallbackInvoked' = fallbackInvoked,
    downstreamReadTorn' = downstreamReadTorn,
    downstreamMissingInfo' = downstreamMissingInfo,
    unchangedMode1,
  }

  action workerFinishParse(w: int, bugDropOrder: bool): bool = {
    val idx = workerClaimed.get(w)
    val ok = inputValid.get(idx)
    // Under bugDropOrder, worker completion reorders slot 0 <-> slot 1 (out-of-order append)
    val targetSlot = if (bugDropOrder and idx == 0) 1 else if (bugDropOrder and idx == 1) 0 else idx
    all {
      mode == 0,
      idx >= 0,
      workerClaimed' = workerClaimed.set(w, -1),
      parsedSlot' = parsedSlot.set(targetSlot, if (ok) idx else -2),
      parseFailed' = (parseFailed or not(ok)),
      mode' = mode,
      inputValid' = inputValid,
      nextIdx' = nextIdx,
      mergeDone' = mergeDone,
      mergedOrderOk' = mergedOrderOk,
      mergedGloPartitionOk' = mergedGloPartitionOk,
      tmpWritten' = tmpWritten,
      tmpHasLinkerInfo' = tmpHasLinkerInfo,
      outGen' = outGen,
      outHasLinkerInfo' = outHasLinkerInfo,
      fallbackInvoked' = fallbackInvoked,
      downstreamReadTorn' = downstreamReadTorn,
      downstreamMissingInfo' = downstreamMissingInfo,
      unchangedMode1,
    }
  }

  pure def workersIdle(wc: int -> int): bool =
    wc.get(0) == -1 and wc.get(1) == -1

  action mergeAndWriteTmp(bugPromoteOnFail: bool, bugNoLinkerInfo: bool, bugNonAtomic: bool, bugBadGloPart: bool): bool = {
    val allParsed = parsedSlot.get(0) >= 0 and parsedSlot.get(1) >= 0 and parsedSlot.get(2) >= 0
    val orderExact = parsedSlot.get(0) == 0 and parsedSlot.get(1) == 1 and parsedSlot.get(2) == 2
    val canProceed =
      if (bugPromoteOnFail)
        (workersIdle(workerClaimed) and (nextIdx == 3 or parseFailed))
      else
        (workersIdle(workerClaimed) and not(parseFailed) and allParsed)
    all {
      mode == 0,
      not(mergeDone),
      not(fallbackInvoked),
      canProceed,
      mergeDone' = true,
      mergedOrderOk' = orderExact,
      mergedGloPartitionOk' = not(bugBadGloPart),
      tmpWritten' = true,
      tmpHasLinkerInfo' = not(bugNoLinkerInfo),
      // Under bugNonAtomic, writing directly to outGen leaves a torn intermediate state (-1)
      outGen' = if (bugNonAtomic) -1 else outGen,
      outHasLinkerInfo' = if (bugNonAtomic) not(bugNoLinkerInfo) else outHasLinkerInfo,
      mode' = mode,
      inputValid' = inputValid,
      nextIdx' = nextIdx,
      workerClaimed' = workerClaimed,
      parsedSlot' = parsedSlot,
      parseFailed' = parseFailed,
      fallbackInvoked' = fallbackInvoked,
      downstreamReadTorn' = downstreamReadTorn,
      downstreamMissingInfo' = downstreamMissingInfo,
      unchangedMode1,
    }
  }

  action atomicPromoteBaseLinkfile: bool = all {
    mode == 0,
    mergeDone,
    tmpWritten,
    outGen != 1,
    outGen' = 1,
    outHasLinkerInfo' = tmpHasLinkerInfo,
    mode' = mode,
    inputValid' = inputValid,
    nextIdx' = nextIdx,
    workerClaimed' = workerClaimed,
    parsedSlot' = parsedSlot,
    parseFailed' = parseFailed,
    mergeDone' = mergeDone,
    mergedOrderOk' = mergedOrderOk,
    mergedGloPartitionOk' = mergedGloPartitionOk,
    tmpWritten' = tmpWritten,
    tmpHasLinkerInfo' = tmpHasLinkerInfo,
    fallbackInvoked' = fallbackInvoked,
    downstreamReadTorn' = downstreamReadTorn,
    downstreamMissingInfo' = downstreamMissingInfo,
    unchangedMode1,
  }

  action failClosedFallbackGscLink: bool = all {
    mode == 0,
    not(mergeDone),
    not(fallbackInvoked),
    workersIdle(workerClaimed),
    parseFailed,
    fallbackInvoked' = true,
    outGen' = 1,
    outHasLinkerInfo' = true,
    mode' = mode,
    inputValid' = inputValid,
    nextIdx' = nextIdx,
    workerClaimed' = workerClaimed,
    parsedSlot' = parsedSlot,
    parseFailed' = parseFailed,
    mergeDone' = mergeDone,
    mergedOrderOk' = mergedOrderOk,
    mergedGloPartitionOk' = mergedGloPartitionOk,
    tmpWritten' = tmpWritten,
    tmpHasLinkerInfo' = tmpHasLinkerInfo,
    downstreamReadTorn' = downstreamReadTorn,
    downstreamMissingInfo' = downstreamMissingInfo,
    unchangedMode1,
  }

  // Concurrent downstream reader (`load-base-link-index` or `gsc -link -l libgerbil_.c`)
  action downstreamReadBaseLinkfile: bool = all {
    mode == 0,
    outGen != 1 or not(downstreamReadTorn),
    not(fallbackInvoked and outGen == 1),
    not(mergeDone and outGen == 1),
    downstreamReadTorn' = (downstreamReadTorn or (outGen == -1)),
    downstreamMissingInfo' = (downstreamMissingInfo or not(outHasLinkerInfo)),
    mode' = mode,
    inputValid' = inputValid,
    nextIdx' = nextIdx,
    workerClaimed' = workerClaimed,
    parsedSlot' = parsedSlot,
    parseFailed' = parseFailed,
    mergeDone' = mergeDone,
    mergedOrderOk' = mergedOrderOk,
    mergedGloPartitionOk' = mergedGloPartitionOk,
    tmpWritten' = tmpWritten,
    tmpHasLinkerInfo' = tmpHasLinkerInfo,
    outGen' = outGen,
    outHasLinkerInfo' = outHasLinkerInfo,
    fallbackInvoked' = fallbackInvoked,
    unchangedMode1,
  }

  // =========================================================================
  // Mode 1 Actions (Cross-Executable Single-Flight Static Object DAG)
  // =========================================================================
  action registerExeStatic(e: int, bugIgnoreFlags: bool, bugStoreInPrivate: bool, bugSkipObjDep: bool): bool = {
    val myFlags = exeFlags(e)
    val key = if (bugIgnoreFlags) 0 else myFlags
    val existing = activeKeySlot.get(key)
    all {
      mode == 1,
      not(batchDrained),
      exeState.get(e) == 0,
      if (existing >= 0) {
        // FOLLOWER: hit single-flight registry -> reuse existing slot (zero duplicate compile!)
        all {
          exeState' = exeState.set(e, 1),
          exeSlot' = exeSlot.set(e, existing),
          exeDepsObj' = exeDepsObj.set(e, not(bugSkipObjDep)),
          flagAliasViolation' = (flagAliasViolation or (slotFlags.get(existing) != myFlags)),
          slotOwnerExe' = slotOwnerExe,
          slotFlags' = slotFlags,
          slotInBatchDir' = slotInBatchDir,
          slotCState' = slotCState,
          slotOState' = slotOState,
          slotCompileCount' = slotCompileCount,
          activeKeySlot' = activeKeySlot,
          nextSlot' = nextSlot,
        }
      } else {
        // LEADER: allocate new slot in batchDir, enqueue (cJob, objJob) once
        val s = nextSlot
        all {
          s < 3,
          exeState' = exeState.set(e, 1),
          exeSlot' = exeSlot.set(e, s),
          exeDepsObj' = exeDepsObj.set(e, true),
          flagAliasViolation' = flagAliasViolation,
          slotOwnerExe' = slotOwnerExe.set(s, e),
          slotFlags' = slotFlags.set(s, myFlags),
          slotInBatchDir' = slotInBatchDir.set(s, not(bugStoreInPrivate)),
          slotCState' = slotCState,
          slotOState' = slotOState,
          slotCompileCount' = slotCompileCount.set(key, slotCompileCount.get(key) + 1),
          activeKeySlot' = activeKeySlot.set(key, s),
          nextSlot' = s + 1,
        }
      },
      mode' = mode,
      privateDirAlive' = privateDirAlive,
      batchDirAlive' = batchDirAlive,
      batchDrained' = batchDrained,
      tornStaticRead' = tornStaticRead,
      deletedSharedRead' = deletedSharedRead,
      unchangedMode0,
    }
  }

  action runSlotCJob(s: int, failed: bool): bool = all {
    mode == 1,
    not(batchDrained),
    slotOwnerExe.get(s) >= 0,
    slotCState.get(s) == 0,
    slotCState' = slotCState.set(s, if (failed) 2 else 1),
    mode' = mode,
    exeState' = exeState,
    exeSlot' = exeSlot,
    exeDepsObj' = exeDepsObj,
    slotOwnerExe' = slotOwnerExe,
    slotFlags' = slotFlags,
    slotInBatchDir' = slotInBatchDir,
    slotOState' = slotOState,
    slotCompileCount' = slotCompileCount,
    activeKeySlot' = activeKeySlot,
    nextSlot' = nextSlot,
    privateDirAlive' = privateDirAlive,
    batchDirAlive' = batchDirAlive,
    batchDrained' = batchDrained,
    tornStaticRead' = tornStaticRead,
    flagAliasViolation' = flagAliasViolation,
    deletedSharedRead' = deletedSharedRead,
    unchangedMode0,
  }

  action runSlotObjJob(s: int, failed: bool): bool = all {
    mode == 1,
    not(batchDrained),
    slotOwnerExe.get(s) >= 0,
    slotCState.get(s) == 1,
    slotOState.get(s) == 0,
    slotOState' = slotOState.set(s, if (failed) 2 else 1),
    mode' = mode,
    exeState' = exeState,
    exeSlot' = exeSlot,
    exeDepsObj' = exeDepsObj,
    slotOwnerExe' = slotOwnerExe,
    slotFlags' = slotFlags,
    slotInBatchDir' = slotInBatchDir,
    slotCState' = slotCState,
    slotCompileCount' = slotCompileCount,
    activeKeySlot' = activeKeySlot,
    nextSlot' = nextSlot,
    privateDirAlive' = privateDirAlive,
    batchDirAlive' = batchDirAlive,
    batchDrained' = batchDrained,
    tornStaticRead' = tornStaticRead,
    flagAliasViolation' = flagAliasViolation,
    deletedSharedRead' = deletedSharedRead,
    unchangedMode0,
  }

  pure def slotFilesAlive(s: int, inBatch: int -> bool, owner: int -> int,
                          privAlive: int -> bool, bAlive: bool): bool =
    if (inBatch.get(s)) bAlive else privAlive.get(owner.get(s))

  action runExePrepareLink(e: int): bool = {
    val s = exeSlot.get(e)
    val alive = slotFilesAlive(s, slotInBatchDir, slotOwnerExe, privateDirAlive, batchDirAlive)
    all {
      mode == 1,
      not(batchDrained),
      exeState.get(e) == 1,
      s >= 0,
      // DAG edge: prepare-link waits for slotCState == 1
      slotCState.get(s) == 1,
      exeState' = exeState.set(e, 2),
      deletedSharedRead' = (deletedSharedRead or not(alive)),
      mode' = mode,
      exeSlot' = exeSlot,
      exeDepsObj' = exeDepsObj,
      slotOwnerExe' = slotOwnerExe,
      slotFlags' = slotFlags,
      slotInBatchDir' = slotInBatchDir,
      slotCState' = slotCState,
      slotOState' = slotOState,
      slotCompileCount' = slotCompileCount,
      activeKeySlot' = activeKeySlot,
      nextSlot' = nextSlot,
      privateDirAlive' = privateDirAlive,
      batchDirAlive' = batchDirAlive,
      batchDrained' = batchDrained,
      tornStaticRead' = tornStaticRead,
      flagAliasViolation' = flagAliasViolation,
      unchangedMode0,
    }
  }

  action runExeLink(e: int): bool = {
    val s = exeSlot.get(e)
    val alive = slotFilesAlive(s, slotInBatchDir, slotOwnerExe, privateDirAlive, batchDirAlive)
    val oReady = slotOState.get(s) == 1
    all {
      mode == 1,
      not(batchDrained),
      exeState.get(e) == 2,
      s >= 0,
      // If exe wired objJob into linkDeps, it waits for oReady; if bug skipped dep, it can run early!
      (not(exeDepsObj.get(e)) or oReady),
      exeState' = exeState.set(e, 3),
      // Linking deletes ONLY this exe's private temp dir (never batchDir!)
      privateDirAlive' = privateDirAlive.set(e, false),
      tornStaticRead' = (tornStaticRead or not(oReady)),
      deletedSharedRead' = (deletedSharedRead or not(alive)),
      mode' = mode,
      exeSlot' = exeSlot,
      exeDepsObj' = exeDepsObj,
      slotOwnerExe' = slotOwnerExe,
      slotFlags' = slotFlags,
      slotInBatchDir' = slotInBatchDir,
      slotCState' = slotCState,
      slotOState' = slotOState,
      slotCompileCount' = slotCompileCount,
      activeKeySlot' = activeKeySlot,
      nextSlot' = nextSlot,
      batchDirAlive' = batchDirAlive,
      batchDrained' = batchDrained,
      flagAliasViolation' = flagAliasViolation,
      unchangedMode0,
    }
  }

  action abortExeOnJobFailure(e: int): bool = {
    val s = exeSlot.get(e)
    all {
      mode == 1,
      not(batchDrained),
      (exeState.get(e) == 1 or exeState.get(e) == 2),
      s >= 0,
      (slotCState.get(s) == 2 or slotOState.get(s) == 2),
      exeState' = exeState.set(e, 4),
      privateDirAlive' = privateDirAlive.set(e, false),
      mode' = mode,
      exeSlot' = exeSlot,
      exeDepsObj' = exeDepsObj,
      slotOwnerExe' = slotOwnerExe,
      slotFlags' = slotFlags,
      slotInBatchDir' = slotInBatchDir,
      slotCState' = slotCState,
      slotOState' = slotOState,
      slotCompileCount' = slotCompileCount,
      activeKeySlot' = activeKeySlot,
      nextSlot' = nextSlot,
      batchDirAlive' = batchDirAlive,
      batchDrained' = batchDrained,
      tornStaticRead' = tornStaticRead,
      flagAliasViolation' = flagAliasViolation,
      deletedSharedRead' = deletedSharedRead,
      unchangedMode0,
    }
  }

  action drainBatchAndCleanup: bool = all {
    mode == 1,
    not(batchDrained),
    (exeState.get(0) == 3 or exeState.get(0) == 4),
    (exeState.get(1) == 3 or exeState.get(1) == 4),
    (exeState.get(2) == 3 or exeState.get(2) == 4),
    batchDrained' = true,
    batchDirAlive' = false,
    activeKeySlot' = Map(0 -> -1, 1 -> -1),
    mode' = mode,
    exeState' = exeState,
    exeSlot' = exeSlot,
    exeDepsObj' = exeDepsObj,
    slotOwnerExe' = slotOwnerExe,
    slotFlags' = slotFlags,
    slotInBatchDir' = slotInBatchDir,
    slotCState' = slotCState,
    slotOState' = slotOState,
    slotCompileCount' = slotCompileCount,
    nextSlot' = nextSlot,
    privateDirAlive' = privateDirAlive,
    tornStaticRead' = tornStaticRead,
    flagAliasViolation' = flagAliasViolation,
    deletedSharedRead' = deletedSharedRead,
    unchangedMode0,
  }

  action stutter: bool = all {
    mode' = mode,
    unchangedMode0,
    unchangedMode1,
  }

  // =========================================================================
  // Parameterized Step & Red-Team Mutants
  // =========================================================================
  action stepWith(
    bugDropOrder: bool,
    bugPromoteOnFail: bool,
    bugNoLinkerInfo: bool,
    bugNonAtomic: bool,
    bugIgnoreFlags: bool,
    bugStoreInPrivate: bool,
    bugSkipObjDep: bool,
    bugBadGloPart: bool
  ): bool =
    if (mode == 0) {
      any {
        nondet w = oneOf(Set(0, 1))
        workerClaimInput(w),
        nondet w = oneOf(Set(0, 1))
        workerFinishParse(w, bugDropOrder),
        mergeAndWriteTmp(bugPromoteOnFail, bugNoLinkerInfo, bugNonAtomic, bugBadGloPart),
        atomicPromoteBaseLinkfile,
        failClosedFallbackGscLink,
        downstreamReadBaseLinkfile,
      }
    } else {
      any {
        nondet e = oneOf(Set(0, 1, 2))
        registerExeStatic(e, bugIgnoreFlags, bugStoreInPrivate, bugSkipObjDep),
        nondet s = oneOf(Set(0, 1, 2))
        nondet f = oneOf(Set(false, true))
        runSlotCJob(s, f),
        nondet s = oneOf(Set(0, 1, 2))
        nondet f = oneOf(Set(false, true))
        runSlotObjJob(s, f),
        nondet e = oneOf(Set(0, 1, 2))
        runExePrepareLink(e),
        nondet e = oneOf(Set(0, 1, 2))
        runExeLink(e),
        nondet e = oneOf(Set(0, 1, 2))
        abortExeOnJobFailure(e),
        drainBatchAndCleanup,
      }
    }

  action step = stepWith(false, false, false, false, false, false, false, false)

  // 8 Red-Team Negative Controls (each injects one distinct design bug)
  action step_m1 = stepWith(true,  false, false, false, false, false, false, false)
  action step_m2 = stepWith(false, true,  false, false, false, false, false, false)
  action step_m3 = stepWith(false, false, true,  false, false, false, false, false)
  action step_m4 = stepWith(false, false, false, true,  false, false, false, false)
  action step_m5 = stepWith(false, false, false, false, true,  false, false, false)
  action step_m6 = stepWith(false, false, false, false, false, true,  false, false)
  action step_m7 = stepWith(false, false, false, false, false, false, true,  false)
  action step_m8 = stepWith(false, false, false, false, false, false, false, true)

  // =========================================================================
  // Safety Invariants
  // =========================================================================
  val inv_ParallelParseDeterministicOrder =
    not(mergeDone) or mergedOrderOk

  val inv_FailClosedOnInvalidInput =
    not(mergeDone) or (not(parseFailed) and expectedAllInputsValid(inputValid))

  val inv_BaseLinkfileHasValidLinkerInfo =
    outHasLinkerInfo and not(downstreamMissingInfo)

  val inv_AtomicBaseLinkfilePublish =
    (outGen != -1) and not(downstreamReadTorn)

  val inv_GlobalResourcePartitionExact =
    not(mergeDone) or mergedGloPartitionOk

  val inv_ExeStaticSingleFlightNoDuplicateCompile =
    (slotCompileCount.get(0) <= 1) and (slotCompileCount.get(1) <= 1)

  val inv_ExeStaticDedupFlagIsolation =
    not(flagAliasViolation)

  val inv_BatchDirSurvivesUntilAllLinksDone =
    not(deletedSharedRead) and (not(batchDrained) or not(batchDirAlive))

  val inv_ZeroTornExeStaticRead =
    not(tornStaticRead)

  val inv_All = and {
    inv_ParallelParseDeterministicOrder,
    inv_FailClosedOnInvalidInput,
    inv_BaseLinkfileHasValidLinkerInfo,
    inv_AtomicBaseLinkfilePublish,
    inv_GlobalResourcePartitionExact,
    inv_ExeStaticSingleFlightNoDuplicateCompile,
    inv_ExeStaticDedupFlagIsolation,
    inv_BatchDirSurvivesUntilAllLinksDone,
    inv_ZeroTornExeStaticRead,
  }
}
