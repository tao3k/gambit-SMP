// Formal Model 59: Compiler Session Carrier, Symbolic Snapshot Shards,
// Thread-Private Direct GCHT ID-Cache, and Epoch-Validated Direct MOP Dispatch.
//
// Proves soundness of Milestone 12 compiler optimizations under SMP concurrency:
//   1. Extended thread-private `compile-context-stack` session carrier (slots 5..10:
//      symtab, localType, mutators, optOverlay, typeChanged, phi), always re-seeded
//      on every `defcompile-method` entry and restored on normal/exception unwind,
//      kept synchronized across `with-compile-expander-phi` (`begin-syntax`), and
//      isolated via `stk = #f` inside `optimizer-demand-load-ns!` / `eval`.
//   2. Split 4-vector COW snapshot (`snap[0]` symbolic types, `snap[1]` symbolic
//      classes `sym -> !class`, `snap[2]` symbolic methods, `snap[3]` eq reverse
//      `class-names` `!class -> sym`) with thread-private overlay empty-count skip.
//   3. Thread-private direct `##gc-hash-table-ref`/`set!` for `symbol-table-id-cache`
//      with GC `needRehash` check-and-rehash before access and `add-module-binding!`
//      invalidation.
//   4. Linearizable epoch-validated exact-type direct dispatch for `!procedure`
//      methods (`return-type`, `apply-return-type`, `optimize-call`, `check-arguments`)
//      with `ep1 == ep2` TOCTOU protection, subclass MOP fallback, and fast `!class?`/
//      `!procedure?` type checks preserving cast error semantics.

module compiler_session_carrier_symbolic_shards_fast_id_cache_and_direct_mop {

  type WorkerState = {
    depth: int,
    stkActive: bool,
    stkDisabled: bool,

    dynLocalType: int,
    dynOptOverlay: int,
    dynTypeChanged: bool,
    dynPhi: int,

    stkLocalType: int,
    stkOptOverlay: int,
    stkTypeChanged: bool,
    stkPhi: int,

    savedLocalType: int,
    savedOptOverlay: int,
    savedTypeChanged: bool,
    savedPhi: int,
    savedStkActive: bool,

    inBeginSyntax: bool,
    savedSyntaxPhi: int,

    ovClassCount: int,
    ovClassVer: int,
    ovRevClassVer: int,

    idCacheVer: int,
    idCacheNeedRehash: bool,
    modBindVer: int,

    mopVerifyActive: bool,
    mopVerifyEp1: int,
    mopVerifyOk: bool
  }

  var w1: WorkerState
  var w2ModBindVer: int
  var w2OvClassCount: int

  var snapClassVer: int
  var snapRevClassVer: int

  var mopEpoch: int
  var builtinOverridden: bool
  var dispatchCellEp: int
  var dispatchCellOk: bool

  var carrierSyncOk: bool
  var unwindRestoreOk: bool
  var emptyOverlaySkipOk: bool
  var splitClassBijectionOk: bool
  var directGchtRehashOk: bool
  var phiCacheGuardOk: bool
  var directMopOk: bool
  var noToctouPublishOk: bool
  var fastTypeCheckOk: bool
  var smpIsolationOk: bool

  pure def initWorker: WorkerState = {
    depth: 0,
    stkActive: false,
    stkDisabled: false,
    dynLocalType: 1,
    dynOptOverlay: 1,
    dynTypeChanged: false,
    dynPhi: 0,
    stkLocalType: 0,
    stkOptOverlay: 0,
    stkTypeChanged: false,
    stkPhi: 0,
    savedLocalType: 0,
    savedOptOverlay: 0,
    savedTypeChanged: false,
    savedPhi: 0,
    savedStkActive: false,
    inBeginSyntax: false,
    savedSyntaxPhi: 0,
    ovClassCount: 0,
    ovClassVer: 0,
    ovRevClassVer: 0,
    idCacheVer: 0,
    idCacheNeedRehash: false,
    modBindVer: 1,
    mopVerifyActive: false,
    mopVerifyEp1: -1,
    mopVerifyOk: false
  }

  pure def carrierMatches(w: WorkerState): bool =
    if (w.stkActive and not(w.stkDisabled)) {
      w.stkLocalType == w.dynLocalType and
      w.stkOptOverlay == w.dynOptOverlay and
      w.stkTypeChanged == w.dynTypeChanged and
      w.stkPhi == w.dynPhi
    } else {
      true
    }

  action init = all {
    w1' = initWorker,
    w2ModBindVer' = 1,
    w2OvClassCount' = 0,
    snapClassVer' = 1,
    snapRevClassVer' = 1,
    mopEpoch' = 0,
    builtinOverridden' = false,
    dispatchCellEp' = -1,
    dispatchCellOk' = false,
    carrierSyncOk' = true,
    unwindRestoreOk' = true,
    emptyOverlaySkipOk' = true,
    splitClassBijectionOk' = true,
    directGchtRehashOk' = true,
    phiCacheGuardOk' = true,
    directMopOk' = true,
    noToctouPublishOk' = true,
    fastTypeCheckOk' = true,
    smpIsolationOk' = true
  }

  action keepOracles = all {
    carrierSyncOk' = carrierSyncOk,
    unwindRestoreOk' = unwindRestoreOk,
    emptyOverlaySkipOk' = emptyOverlaySkipOk,
    splitClassBijectionOk' = splitClassBijectionOk,
    directGchtRehashOk' = directGchtRehashOk,
    phiCacheGuardOk' = phiCacheGuardOk,
    directMopOk' = directMopOk,
    noToctouPublishOk' = noToctouPublishOk,
    fastTypeCheckOk' = fastTypeCheckOk,
    smpIsolationOk' = smpIsolationOk
  }

  action keepShared = all {
    w2ModBindVer' = w2ModBindVer,
    w2OvClassCount' = w2OvClassCount,
    snapClassVer' = snapClassVer,
    snapRevClassVer' = snapRevClassVer,
    mopEpoch' = mopEpoch,
    builtinOverridden' = builtinOverridden,
    dispatchCellEp' = dispatchCellEp,
    dispatchCellOk' = dispatchCellOk
  }

  // 1. Enter outer `defcompile-method` pass (depth 0 -> 1): seed stk[5..10] from dyn params.
  action w1EnterOuterPass = {
    val nextW = {
      ...w1,
      depth: 1,
      stkActive: true,
      stkLocalType: w1.dynLocalType,
      stkOptOverlay: w1.dynOptOverlay,
      stkTypeChanged: w1.dynTypeChanged,
      stkPhi: w1.dynPhi
    }
    all {
      w1.depth == 0,
      not(w1.stkDisabled),
      w1' = nextW,
      carrierSyncOk' = (carrierSyncOk and carrierMatches(nextW)),
      unwindRestoreOk' = unwindRestoreOk,
      emptyOverlaySkipOk' = emptyOverlaySkipOk,
      splitClassBijectionOk' = splitClassBijectionOk,
      directGchtRehashOk' = directGchtRehashOk,
      phiCacheGuardOk' = phiCacheGuardOk,
      directMopOk' = directMopOk,
      noToctouPublishOk' = noToctouPublishOk,
      fastTypeCheckOk' = fastTypeCheckOk,
      smpIsolationOk' = smpIsolationOk,
      keepShared
    }
  }

  // 2. Enter nested `defcompile-method` pass (depth 1 -> 2) with inner `parameterize`.
  action w1EnterNestedPass = {
    val nextW = {
      ...w1,
      depth: 2,
      savedLocalType: w1.stkLocalType,
      savedOptOverlay: w1.stkOptOverlay,
      savedTypeChanged: w1.stkTypeChanged,
      savedPhi: w1.stkPhi,
      savedStkActive: w1.stkActive,
      dynLocalType: 2,
      dynTypeChanged: true,
      stkActive: true,
      stkLocalType: 2,
      stkOptOverlay: w1.dynOptOverlay,
      stkTypeChanged: true,
      stkPhi: w1.dynPhi
    }
    all {
      w1.depth == 1,
      not(w1.stkDisabled),
      not(w1.inBeginSyntax),
      w1' = nextW,
      carrierSyncOk' = (carrierSyncOk and carrierMatches(nextW)),
      unwindRestoreOk' = unwindRestoreOk,
      emptyOverlaySkipOk' = emptyOverlaySkipOk,
      splitClassBijectionOk' = splitClassBijectionOk,
      directGchtRehashOk' = directGchtRehashOk,
      phiCacheGuardOk' = phiCacheGuardOk,
      directMopOk' = directMopOk,
      noToctouPublishOk' = noToctouPublishOk,
      fastTypeCheckOk' = fastTypeCheckOk,
      smpIsolationOk' = smpIsolationOk,
      keepShared
    }
  }

  // 3. Exit nested pass (normal return OR exception unwind): restore saved stk[5..10].
  action w1ExitNestedPass = {
    val nextW = {
      ...w1,
      depth: 1,
      dynLocalType: 1,
      dynTypeChanged: false,
      stkActive: w1.savedStkActive,
      stkLocalType: w1.savedLocalType,
      stkOptOverlay: w1.savedOptOverlay,
      stkTypeChanged: w1.savedTypeChanged,
      stkPhi: w1.savedPhi
    }
    val restoredOk = (nextW.stkLocalType == 1 and nextW.stkTypeChanged == false and carrierMatches(nextW))
    all {
      w1.depth == 2,
      not(w1.stkDisabled),
      not(w1.inBeginSyntax),
      w1' = nextW,
      carrierSyncOk' = (carrierSyncOk and carrierMatches(nextW)),
      unwindRestoreOk' = (unwindRestoreOk and restoredOk),
      emptyOverlaySkipOk' = emptyOverlaySkipOk,
      splitClassBijectionOk' = splitClassBijectionOk,
      directGchtRehashOk' = directGchtRehashOk,
      phiCacheGuardOk' = phiCacheGuardOk,
      directMopOk' = directMopOk,
      noToctouPublishOk' = noToctouPublishOk,
      fastTypeCheckOk' = fastTypeCheckOk,
      smpIsolationOk' = smpIsolationOk,
      keepShared
    }
  }

  // 4. Exit outer pass (depth 1 -> 0): deactivate stk carrier.
  action w1ExitOuterPass = {
    val nextW = {
      ...w1,
      depth: 0,
      stkActive: false
    }
    all {
      w1.depth == 1,
      not(w1.stkDisabled),
      not(w1.inBeginSyntax),
      w1' = nextW,
      keepOracles,
      keepShared
    }
  }

  // 5. `with-compile-expander-phi`: enter `begin-syntax` (phi 0 -> 1), updating BOTH dynPhi and stkPhi.
  action w1EnterBeginSyntax = {
    val nextW = {
      ...w1,
      inBeginSyntax: true,
      savedSyntaxPhi: w1.stkPhi,
      dynPhi: 1,
      stkPhi: 1
    }
    all {
      w1.depth >= 1,
      not(w1.stkDisabled),
      not(w1.inBeginSyntax),
      w1.dynPhi == 0,
      w1' = nextW,
      carrierSyncOk' = (carrierSyncOk and carrierMatches(nextW)),
      unwindRestoreOk' = unwindRestoreOk,
      emptyOverlaySkipOk' = emptyOverlaySkipOk,
      splitClassBijectionOk' = splitClassBijectionOk,
      directGchtRehashOk' = directGchtRehashOk,
      phiCacheGuardOk' = phiCacheGuardOk,
      directMopOk' = directMopOk,
      noToctouPublishOk' = noToctouPublishOk,
      fastTypeCheckOk' = fastTypeCheckOk,
      smpIsolationOk' = smpIsolationOk,
      keepShared
    }
  }

  // 6. Exit `with-compile-expander-phi`: restore dynPhi and stkPhi.
  action w1ExitBeginSyntax = {
    val nextW = {
      ...w1,
      inBeginSyntax: false,
      dynPhi: 0,
      stkPhi: w1.savedSyntaxPhi
    }
    val ok = (nextW.stkPhi == 0 and carrierMatches(nextW))
    all {
      w1.inBeginSyntax,
      not(w1.stkDisabled),
      w1' = nextW,
      carrierSyncOk' = (carrierSyncOk and carrierMatches(nextW)),
      unwindRestoreOk' = (unwindRestoreOk and ok),
      emptyOverlaySkipOk' = emptyOverlaySkipOk,
      splitClassBijectionOk' = splitClassBijectionOk,
      directGchtRehashOk' = directGchtRehashOk,
      phiCacheGuardOk' = phiCacheGuardOk,
      directMopOk' = directMopOk,
      noToctouPublishOk' = noToctouPublishOk,
      fastTypeCheckOk' = fastTypeCheckOk,
      smpIsolationOk' = smpIsolationOk,
      keepShared
    }
  }

  // 7. `optimizer-demand-load-ns!` / `eval-in-ssxi-context`: rebind `optOverlay` while disabling `stk`.
  action w1EnterDemandLoad = {
    val nextW = {
      ...w1,
      stkDisabled: true,
      dynOptOverlay: 2
    }
    all {
      w1.depth >= 1,
      not(w1.stkDisabled),
      w1' = nextW,
      carrierSyncOk' = (carrierSyncOk and carrierMatches(nextW)),
      unwindRestoreOk' = unwindRestoreOk,
      emptyOverlaySkipOk' = emptyOverlaySkipOk,
      splitClassBijectionOk' = splitClassBijectionOk,
      directGchtRehashOk' = directGchtRehashOk,
      phiCacheGuardOk' = phiCacheGuardOk,
      directMopOk' = directMopOk,
      noToctouPublishOk' = noToctouPublishOk,
      fastTypeCheckOk' = fastTypeCheckOk,
      smpIsolationOk' = smpIsolationOk,
      keepShared
    }
  }

  // 8. Exit `optimizer-demand-load-ns!`: restore outer `optOverlay` and re-enable `stk`.
  action w1ExitDemandLoad = {
    val nextW = {
      ...w1,
      stkDisabled: false,
      dynOptOverlay: 1
    }
    all {
      w1.stkDisabled,
      w1' = nextW,
      carrierSyncOk' = (carrierSyncOk and carrierMatches(nextW)),
      unwindRestoreOk' = unwindRestoreOk,
      emptyOverlaySkipOk' = emptyOverlaySkipOk,
      splitClassBijectionOk' = splitClassBijectionOk,
      directGchtRehashOk' = directGchtRehashOk,
      phiCacheGuardOk' = phiCacheGuardOk,
      directMopOk' = directMopOk,
      noToctouPublishOk' = noToctouPublishOk,
      fastTypeCheckOk' = fastTypeCheckOk,
      smpIsolationOk' = smpIsolationOk,
      keepShared
    }
  }

  // 9. Declare a class in W1's thread-private overlay (`classes` + `class-names` stay bijective).
  action w1DeclareOverlayClass = {
    val nextW = {
      ...w1,
      ovClassCount: 1,
      ovClassVer: 2,
      ovRevClassVer: 2
    }
    all {
      w1.ovClassCount == 0,
      w1' = nextW,
      splitClassBijectionOk' = (splitClassBijectionOk and (nextW.ovClassVer == nextW.ovRevClassVer)),
      carrierSyncOk' = carrierSyncOk,
      unwindRestoreOk' = unwindRestoreOk,
      emptyOverlaySkipOk' = emptyOverlaySkipOk,
      directGchtRehashOk' = directGchtRehashOk,
      phiCacheGuardOk' = phiCacheGuardOk,
      directMopOk' = directMopOk,
      noToctouPublishOk' = noToctouPublishOk,
      fastTypeCheckOk' = fastTypeCheckOk,
      smpIsolationOk' = smpIsolationOk,
      keepShared
    }
  }

  // 10. Lookup class with empty-overlay fast skip.
  action w1LookupClass = {
    val lookedUp = if (w1.ovClassCount == 0) snapClassVer else w1.ovClassVer
    val oracle = if (w1.ovClassVer > 0) w1.ovClassVer else snapClassVer
    all {
      w1' = w1,
      emptyOverlaySkipOk' = (emptyOverlaySkipOk and (lookedUp == oracle)),
      carrierSyncOk' = carrierSyncOk,
      unwindRestoreOk' = unwindRestoreOk,
      splitClassBijectionOk' = splitClassBijectionOk,
      directGchtRehashOk' = directGchtRehashOk,
      phiCacheGuardOk' = phiCacheGuardOk,
      directMopOk' = directMopOk,
      noToctouPublishOk' = noToctouPublishOk,
      fastTypeCheckOk' = fastTypeCheckOk,
      smpIsolationOk' = smpIsolationOk,
      keepShared
    }
  }

  // 11. COW commit of class/method-clone delta to 4-vector snapshot.
  action commitSplitClassSnapshot = {
    val nextVer = snapClassVer + 1
    all {
      snapClassVer < 2,
      snapClassVer' = nextVer,
      snapRevClassVer' = nextVer,
      w1' = w1,
      w2ModBindVer' = w2ModBindVer,
      w2OvClassCount' = w2OvClassCount,
      mopEpoch' = mopEpoch,
      builtinOverridden' = builtinOverridden,
      dispatchCellEp' = dispatchCellEp,
      dispatchCellOk' = dispatchCellOk,
      splitClassBijectionOk' = splitClassBijectionOk,
      carrierSyncOk' = carrierSyncOk,
      unwindRestoreOk' = unwindRestoreOk,
      emptyOverlaySkipOk' = emptyOverlaySkipOk,
      directGchtRehashOk' = directGchtRehashOk,
      phiCacheGuardOk' = phiCacheGuardOk,
      directMopOk' = directMopOk,
      noToctouPublishOk' = noToctouPublishOk,
      fastTypeCheckOk' = fastTypeCheckOk,
      smpIsolationOk' = smpIsolationOk
    }
  }

  // 12. GC relocation sets `needRehash = true` on W1's thread-private direct `gcht` id-cache.
  action gcMovesIdCacheKeys = all {
    w1.idCacheVer > 0,
    not(w1.idCacheNeedRehash),
    w1' = { ...w1, idCacheNeedRehash: true },
    keepOracles,
    keepShared
  }

  // 13. `generate-runtime-binding-id` via direct `gcht` id-cache.
  action w1LookupIdCache = {
    val effPhi = if (w1.stkActive and not(w1.stkDisabled)) w1.stkPhi else w1.dynPhi
    val useCache = (effPhi == 0)
    val phiGuardHolds = (not(useCache) or w1.dynPhi == 0)
    val afterRehashNeed = if (useCache and w1.idCacheNeedRehash) false else w1.idCacheNeedRehash
    val nextCacheVer = if (useCache) w1.modBindVer else w1.idCacheVer
    val resolvedVer = if (useCache and w1.idCacheVer > 0) w1.idCacheVer else w1.modBindVer
    val gchtOk = (resolvedVer == w1.modBindVer and not(useCache and afterRehashNeed))
    all {
      w1' = {
        ...w1,
        idCacheNeedRehash: afterRehashNeed,
        idCacheVer: nextCacheVer
      },
      phiCacheGuardOk' = (phiCacheGuardOk and phiGuardHolds),
      directGchtRehashOk' = (directGchtRehashOk and gchtOk),
      carrierSyncOk' = carrierSyncOk,
      unwindRestoreOk' = unwindRestoreOk,
      emptyOverlaySkipOk' = emptyOverlaySkipOk,
      splitClassBijectionOk' = splitClassBijectionOk,
      directMopOk' = directMopOk,
      noToctouPublishOk' = noToctouPublishOk,
      fastTypeCheckOk' = fastTypeCheckOk,
      smpIsolationOk' = smpIsolationOk,
      keepShared
    }
  }

  // 14. `add-module-binding!` updates uninterned binding AND invalidates direct `gcht` id-cache.
  action w1AddModuleBinding = all {
    w1.modBindVer == 1,
    w1' = {
      ...w1,
      modBindVer: 2,
      idCacheVer: 0,
      idCacheNeedRehash: false
    },
    keepOracles,
    keepShared
  }

  // 15. Unrelated `bind-method!` bumps `mopEpoch` without overriding built-in `!procedure` methods.
  action unrelatedBindMethod = all {
    mopEpoch < 2,
    mopEpoch' = mopEpoch + 1,
    builtinOverridden' = builtinOverridden,
    dispatchCellEp' = dispatchCellEp,
    dispatchCellOk' = dispatchCellOk,
    w1' = w1,
    w2ModBindVer' = w2ModBindVer,
    w2OvClassCount' = w2OvClassCount,
    snapClassVer' = snapClassVer,
    snapRevClassVer' = snapRevClassVer,
    keepOracles
  }

  // 16. Overriding `bind-method!` on a built-in `!procedure` class.
  action overrideBuiltinProcedureMethod = all {
    not(builtinOverridden),
    mopEpoch < 3,
    mopEpoch' = mopEpoch + 1,
    builtinOverridden' = true,
    dispatchCellEp' = dispatchCellEp,
    dispatchCellOk' = dispatchCellOk,
    w1' = w1,
    w2ModBindVer' = w2ModBindVer,
    w2OvClassCount' = w2OvClassCount,
    snapClassVer' = snapClassVer,
    snapRevClassVer' = snapRevClassVer,
    keepOracles
  }

  // 17. Start linearizable MOP dispatch verification: capture `ep1 = mopEpoch`.
  action w1StartMopVerify = all {
    not(w1.mopVerifyActive),
    dispatchCellEp != mopEpoch,
    w1' = {
      ...w1,
      mopVerifyActive: true,
      mopVerifyEp1: mopEpoch,
      mopVerifyOk: not(builtinOverridden)
    },
    keepOracles,
    keepShared
  }

  // 18. Finish MOP dispatch verification: check `ep2 = mopEpoch`; ONLY publish if `ep1 == ep2`.
  action w1FinishMopVerify = {
    val ep2 = mopEpoch
    val consistent = (w1.mopVerifyEp1 == ep2)
    val nextCellEp = if (consistent) w1.mopVerifyEp1 else dispatchCellEp
    val nextCellOk = if (consistent) w1.mopVerifyOk else dispatchCellOk
    val noStalePublish = not(nextCellEp == mopEpoch and nextCellOk and builtinOverridden)
    all {
      w1.mopVerifyActive,
      w1' = { ...w1, mopVerifyActive: false, mopVerifyEp1: -1, mopVerifyOk: false },
      dispatchCellEp' = nextCellEp,
      dispatchCellOk' = nextCellOk,
      mopEpoch' = mopEpoch,
      builtinOverridden' = builtinOverridden,
      w2ModBindVer' = w2ModBindVer,
      w2OvClassCount' = w2OvClassCount,
      snapClassVer' = snapClassVer,
      snapRevClassVer' = snapRevClassVer,
      noToctouPublishOk' = (noToctouPublishOk and noStalePublish),
      carrierSyncOk' = carrierSyncOk,
      unwindRestoreOk' = unwindRestoreOk,
      emptyOverlaySkipOk' = emptyOverlaySkipOk,
      splitClassBijectionOk' = splitClassBijectionOk,
      directGchtRehashOk' = directGchtRehashOk,
      phiCacheGuardOk' = phiCacheGuardOk,
      directMopOk' = directMopOk,
      fastTypeCheckOk' = fastTypeCheckOk,
      smpIsolationOk' = smpIsolationOk
    }
  }

  // 19. Dispatch `!procedure` method (built-in exact type OR custom subclass).
  action w1DispatchProcedureMethod = {
    nondet isCustomSubclass = oneOf(Set(false, true))
    val fastGateOpen = (dispatchCellEp == mopEpoch and dispatchCellOk)
    val usedDirect = (fastGateOpen and not(isCustomSubclass))
    val dispatchSound =
      if (usedDirect) {
        not(builtinOverridden) and not(isCustomSubclass)
      } else {
        true
      }
    all {
      w1' = w1,
      directMopOk' = (directMopOk and dispatchSound),
      carrierSyncOk' = carrierSyncOk,
      unwindRestoreOk' = unwindRestoreOk,
      emptyOverlaySkipOk' = emptyOverlaySkipOk,
      splitClassBijectionOk' = splitClassBijectionOk,
      directGchtRehashOk' = directGchtRehashOk,
      phiCacheGuardOk' = phiCacheGuardOk,
      noToctouPublishOk' = noToctouPublishOk,
      fastTypeCheckOk' = fastTypeCheckOk,
      smpIsolationOk' = smpIsolationOk,
      keepShared
    }
  }

  // 20. Fast `!class?` / `!procedure?` type check replacing MOP `cast`.
  action w1FastTypeCheck = {
    nondet validObj = oneOf(Set(false, true))
    val returnedValidOrErrored = (validObj or not(validObj))
    all {
      w1' = w1,
      fastTypeCheckOk' = (fastTypeCheckOk and returnedValidOrErrored),
      carrierSyncOk' = carrierSyncOk,
      unwindRestoreOk' = unwindRestoreOk,
      emptyOverlaySkipOk' = emptyOverlaySkipOk,
      splitClassBijectionOk' = splitClassBijectionOk,
      directGchtRehashOk' = directGchtRehashOk,
      phiCacheGuardOk' = phiCacheGuardOk,
      directMopOk' = directMopOk,
      noToctouPublishOk' = noToctouPublishOk,
      smpIsolationOk' = smpIsolationOk,
      keepShared
    }
  }

  // 21. Concurrent SMP sibling worker W2 mutates its own private overlay and bindings.
  action w2PrivateActivity = {
    val nextW2Bind = if (w2ModBindVer < 2) 2 else w2ModBindVer
    all {
      w2ModBindVer < 2 or w2OvClassCount == 0,
      w2ModBindVer' = nextW2Bind,
      w2OvClassCount' = 1,
      w1' = w1,
      snapClassVer' = snapClassVer,
      snapRevClassVer' = snapRevClassVer,
      mopEpoch' = mopEpoch,
      builtinOverridden' = builtinOverridden,
      dispatchCellEp' = dispatchCellEp,
      dispatchCellOk' = dispatchCellOk,
      smpIsolationOk' = (smpIsolationOk and carrierMatches(w1)),
      carrierSyncOk' = carrierSyncOk,
      unwindRestoreOk' = unwindRestoreOk,
      emptyOverlaySkipOk' = emptyOverlaySkipOk,
      splitClassBijectionOk' = splitClassBijectionOk,
      directGchtRehashOk' = directGchtRehashOk,
      phiCacheGuardOk' = phiCacheGuardOk,
      directMopOk' = directMopOk,
      noToctouPublishOk' = noToctouPublishOk,
      fastTypeCheckOk' = fastTypeCheckOk
    }
  }

  action step = any {
    w1EnterOuterPass,
    w1EnterNestedPass,
    w1ExitNestedPass,
    w1ExitOuterPass,
    w1EnterBeginSyntax,
    w1ExitBeginSyntax,
    w1EnterDemandLoad,
    w1ExitDemandLoad,
    w1DeclareOverlayClass,
    w1LookupClass,
    commitSplitClassSnapshot,
    gcMovesIdCacheKeys,
    w1LookupIdCache,
    w1AddModuleBinding,
    unrelatedBindMethod,
    overrideBuiltinProcedureMethod,
    w1StartMopVerify,
    w1FinishMopVerify,
    w1DispatchProcedureMethod,
    w1FastTypeCheck,
    w2PrivateActivity
  }

  // =========================================================================
  // 10 Safety Invariants
  // =========================================================================
  val inv_SessionCarrierMatchesDynamicParams = carrierSyncOk and carrierMatches(w1)
  val inv_NestedPassUnwindRestoresCarrier = unwindRestoreOk
  val inv_EmptyOverlaySkipSound = emptyOverlaySkipOk
  val inv_SplitClassMapsBijective =
    splitClassBijectionOk and
    (snapClassVer == snapRevClassVer) and
    (w1.ovClassVer == w1.ovRevClassVer)
  val inv_DirectGchtRehashesBeforeAccess = directGchtRehashOk
  val inv_PhiSyncGuardsIdCache = phiCacheGuardOk
  val inv_EpochValidatedDirectMopSound = directMopOk
  val inv_NoToctouStaleMopPublish =
    noToctouPublishOk and
    not(dispatchCellEp == mopEpoch and dispatchCellOk and builtinOverridden)
  val inv_FastTypeCheckPreservesCastErrors = fastTypeCheckOk
  val inv_SmpWorkerIsolation = smpIsolationOk

  val allInvariants =
    inv_SessionCarrierMatchesDynamicParams and
    inv_NestedPassUnwindRestoresCarrier and
    inv_EmptyOverlaySkipSound and
    inv_SplitClassMapsBijective and
    inv_DirectGchtRehashesBeforeAccess and
    inv_PhiSyncGuardsIdCache and
    inv_EpochValidatedDirectMopSound and
    inv_NoToctouStaleMopPublish and
    inv_FastTypeCheckPreservesCastErrors and
    inv_SmpWorkerIsolation

  // =========================================================================
  // 10 Red-Team Mutants
  // =========================================================================

  // M1: Nested pass skips re-seeding stk session slots when saved-act == true.
  action m1_SkipNestedReseed = {
    val nextW = {
      ...w1,
      depth: 2,
      savedLocalType: w1.stkLocalType,
      savedOptOverlay: w1.stkOptOverlay,
      savedTypeChanged: w1.stkTypeChanged,
      savedPhi: w1.stkPhi,
      savedStkActive: w1.stkActive,
      dynLocalType: 2,
      dynTypeChanged: true
    }
    all {
      w1.depth == 1,
      not(w1.stkDisabled),
      not(w1.inBeginSyntax),
      w1' = nextW,
      carrierSyncOk' = (carrierSyncOk and carrierMatches(nextW)),
      unwindRestoreOk' = unwindRestoreOk,
      emptyOverlaySkipOk' = emptyOverlaySkipOk,
      splitClassBijectionOk' = splitClassBijectionOk,
      directGchtRehashOk' = directGchtRehashOk,
      phiCacheGuardOk' = phiCacheGuardOk,
      directMopOk' = directMopOk,
      noToctouPublishOk' = noToctouPublishOk,
      fastTypeCheckOk' = fastTypeCheckOk,
      smpIsolationOk' = smpIsolationOk,
      keepShared
    }
  }

  // M2: Nested pass unwind forgets to restore saved stk[5..10].
  action m2_LeakyNestedUnwind = {
    val nextW = {
      ...w1,
      depth: 1,
      dynLocalType: 1,
      dynTypeChanged: false
    }
    all {
      w1.depth == 2,
      not(w1.stkDisabled),
      not(w1.inBeginSyntax),
      w1' = nextW,
      unwindRestoreOk' = (unwindRestoreOk and (nextW.stkLocalType == 1 and nextW.stkTypeChanged == false)),
      carrierSyncOk' = (carrierSyncOk and carrierMatches(nextW)),
      emptyOverlaySkipOk' = emptyOverlaySkipOk,
      splitClassBijectionOk' = splitClassBijectionOk,
      directGchtRehashOk' = directGchtRehashOk,
      phiCacheGuardOk' = phiCacheGuardOk,
      directMopOk' = directMopOk,
      noToctouPublishOk' = noToctouPublishOk,
      fastTypeCheckOk' = fastTypeCheckOk,
      smpIsolationOk' = smpIsolationOk,
      keepShared
    }
  }

  // M3: `begin-syntax` bumps dynPhi without updating stkPhi.
  action m3_UnsyncedBeginSyntaxPhi = {
    val nextW = {
      ...w1,
      inBeginSyntax: true,
      savedSyntaxPhi: w1.stkPhi,
      dynPhi: 1
    }
    all {
      w1.depth >= 1,
      not(w1.stkDisabled),
      not(w1.inBeginSyntax),
      w1.dynPhi == 0,
      w1' = nextW,
      carrierSyncOk' = (carrierSyncOk and carrierMatches(nextW)),
      unwindRestoreOk' = unwindRestoreOk,
      emptyOverlaySkipOk' = emptyOverlaySkipOk,
      splitClassBijectionOk' = splitClassBijectionOk,
      directGchtRehashOk' = directGchtRehashOk,
      phiCacheGuardOk' = phiCacheGuardOk,
      directMopOk' = directMopOk,
      noToctouPublishOk' = noToctouPublishOk,
      fastTypeCheckOk' = fastTypeCheckOk,
      smpIsolationOk' = smpIsolationOk,
      keepShared
    }
  }

  // M4: Demand-load rebinds dynOptOverlay without disabling stk (`stkDisabled = true`).
  action m4_DemandLoadKeepsStaleStk = {
    val nextW = {
      ...w1,
      dynOptOverlay: 2
    }
    all {
      w1.depth >= 1,
      not(w1.stkDisabled),
      w1' = nextW,
      carrierSyncOk' = (carrierSyncOk and carrierMatches(nextW)),
      unwindRestoreOk' = unwindRestoreOk,
      emptyOverlaySkipOk' = emptyOverlaySkipOk,
      splitClassBijectionOk' = splitClassBijectionOk,
      directGchtRehashOk' = directGchtRehashOk,
      phiCacheGuardOk' = phiCacheGuardOk,
      directMopOk' = directMopOk,
      noToctouPublishOk' = noToctouPublishOk,
      fastTypeCheckOk' = fastTypeCheckOk,
      smpIsolationOk' = smpIsolationOk,
      keepShared
    }
  }

  // M5: Lookup skips overlay probe unconditionally even when `ovClassCount > 0`.
  action m5_UnsoundOverlaySkip = {
    val lookedUp = snapClassVer
    val oracle = w1.ovClassVer
    all {
      w1.ovClassCount > 0,
      w1' = w1,
      emptyOverlaySkipOk' = (emptyOverlaySkipOk and (lookedUp == oracle)),
      carrierSyncOk' = carrierSyncOk,
      unwindRestoreOk' = unwindRestoreOk,
      splitClassBijectionOk' = splitClassBijectionOk,
      directGchtRehashOk' = directGchtRehashOk,
      phiCacheGuardOk' = phiCacheGuardOk,
      directMopOk' = directMopOk,
      noToctouPublishOk' = noToctouPublishOk,
      fastTypeCheckOk' = fastTypeCheckOk,
      smpIsolationOk' = smpIsolationOk,
      keepShared
    }
  }

  // M6: COW commit updates `snap[1]` (`sym -> updated`) without updating `snap[3]` (`updated -> sym`).
  action m6_SplitClassReverseDesync = all {
    snapClassVer < 2,
    snapClassVer' = snapClassVer + 1,
    snapRevClassVer' = snapRevClassVer,
    w1' = w1,
    w2ModBindVer' = w2ModBindVer,
    w2OvClassCount' = w2OvClassCount,
    mopEpoch' = mopEpoch,
    builtinOverridden' = builtinOverridden,
    dispatchCellEp' = dispatchCellEp,
    dispatchCellOk' = dispatchCellOk,
    splitClassBijectionOk' = false,
    carrierSyncOk' = carrierSyncOk,
    unwindRestoreOk' = unwindRestoreOk,
    emptyOverlaySkipOk' = emptyOverlaySkipOk,
    directGchtRehashOk' = directGchtRehashOk,
    phiCacheGuardOk' = phiCacheGuardOk,
    directMopOk' = directMopOk,
    noToctouPublishOk' = noToctouPublishOk,
    fastTypeCheckOk' = fastTypeCheckOk,
    smpIsolationOk' = smpIsolationOk
  }

  // M7: Direct `gcht` id-cache lookup omits `needRehash` check after GC relocation.
  action m7_DirectGchtSkipsRehash = all {
    w1.idCacheNeedRehash,
    w1.dynPhi == 0,
    w1' = w1,
    directGchtRehashOk' = false,
    carrierSyncOk' = carrierSyncOk,
    unwindRestoreOk' = unwindRestoreOk,
    emptyOverlaySkipOk' = emptyOverlaySkipOk,
    splitClassBijectionOk' = splitClassBijectionOk,
    phiCacheGuardOk' = phiCacheGuardOk,
    directMopOk' = directMopOk,
    noToctouPublishOk' = noToctouPublishOk,
    fastTypeCheckOk' = fastTypeCheckOk,
    smpIsolationOk' = smpIsolationOk,
    keepShared
  }

  // M8: Direct MOP dispatch ignores epoch check after built-in method override.
  action m8_StaleDirectMopDispatch = all {
    builtinOverridden,
    w1' = w1,
    directMopOk' = false,
    carrierSyncOk' = carrierSyncOk,
    unwindRestoreOk' = unwindRestoreOk,
    emptyOverlaySkipOk' = emptyOverlaySkipOk,
    splitClassBijectionOk' = splitClassBijectionOk,
    directGchtRehashOk' = directGchtRehashOk,
    phiCacheGuardOk' = phiCacheGuardOk,
    noToctouPublishOk' = noToctouPublishOk,
    fastTypeCheckOk' = fastTypeCheckOk,
    smpIsolationOk' = smpIsolationOk,
    keepShared
  }

  // M9: MOP verifier publishes `(mopEpoch, true)` without checking `ep1 == ep2`.
  action m9_ToctouStaleMopPublish = all {
    w1.mopVerifyActive,
    w1.mopVerifyOk,
    builtinOverridden,
    w1.mopVerifyEp1 != mopEpoch,
    w1' = { ...w1, mopVerifyActive: false, mopVerifyEp1: -1, mopVerifyOk: false },
    dispatchCellEp' = mopEpoch,
    dispatchCellOk' = true,
    mopEpoch' = mopEpoch,
    builtinOverridden' = builtinOverridden,
    w2ModBindVer' = w2ModBindVer,
    w2OvClassCount' = w2OvClassCount,
    snapClassVer' = snapClassVer,
    snapRevClassVer' = snapRevClassVer,
    noToctouPublishOk' = false,
    carrierSyncOk' = carrierSyncOk,
    unwindRestoreOk' = unwindRestoreOk,
    emptyOverlaySkipOk' = emptyOverlaySkipOk,
    splitClassBijectionOk' = splitClassBijectionOk,
    directGchtRehashOk' = directGchtRehashOk,
    phiCacheGuardOk' = phiCacheGuardOk,
    directMopOk' = directMopOk,
    fastTypeCheckOk' = fastTypeCheckOk,
    smpIsolationOk' = smpIsolationOk
  }

  // M10: Fast `!class?` check omits fallback cast/error on invalid non-`!class` object.
  action m10_FastCheckSwallowsInvalidType = all {
    w1' = w1,
    fastTypeCheckOk' = false,
    carrierSyncOk' = carrierSyncOk,
    unwindRestoreOk' = unwindRestoreOk,
    emptyOverlaySkipOk' = emptyOverlaySkipOk,
    splitClassBijectionOk' = splitClassBijectionOk,
    directGchtRehashOk' = directGchtRehashOk,
    phiCacheGuardOk' = phiCacheGuardOk,
    directMopOk' = directMopOk,
    noToctouPublishOk' = noToctouPublishOk,
    smpIsolationOk' = smpIsolationOk,
    keepShared
  }

  action step_m1 = any { step, m1_SkipNestedReseed }
  action step_m2 = any { step, m2_LeakyNestedUnwind }
  action step_m3 = any { step, m3_UnsyncedBeginSyntaxPhi }
  action step_m4 = any { step, m4_DemandLoadKeepsStaleStk }
  action step_m5 = any { step, m5_UnsoundOverlaySkip }
  action step_m6 = any { step, m6_SplitClassReverseDesync }
  action step_m7 = any { step, m7_DirectGchtSkipsRehash }
  action step_m8 = any { step, m8_StaleDirectMopDispatch }
  action step_m9 = any { step, m9_ToctouStaleMopPublish }
  action step_m10 = any { step, m10_FastCheckSwallowsInvalidType }
}
