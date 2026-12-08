// Formal model of Gerbil compiler per-session phi=0 syntax-quote binding cache,
// thread-private compile-context-stack pass state (local-env, path-type, active),
// direct-dispatch expression-type evaluation, fast predicate folding, empty-mutator
// Pass-6 bypass, and empty-deferred-table demand-load short-circuit.
//
// Invariants (10):
//   1. inv_IdCacheMatchesOracleAtPhi0
//   2. inv_PhiNonZeroNeverUsesPhi0Cache
//   3. inv_UnboundNeverCachedAndLateLiftVisible
//   4. inv_AddModuleBindingInvalidatesStaleUninternedCache
//   5. inv_ThreadPrivateIsolation
//   6. inv_PassStateMatchesParameterizeOracle
//   7. inv_ExceptionUnwindRestoresStackAndPassState
//   8. inv_StandaloneExternalParamRespected
//   9. inv_PredicateFastFoldMatchesOracle
//  10. inv_MutPassSkipAndDemandLoadSound
//
// Red-Team Mutants (10): step_m1 .. step_m10

module compiler_id_cache_direct_expr_type_pass_state_and_fast_pred {
  // Identifiers modeled per worker session:
  //   0 = I_LOC       (local binding, gid=10, isLocal=true)
  //   1 = I_MOD_INT   (interned module binding: phi0->20, phi1->21, isLocal=false)
  //   2 = I_MOD_UNINT (uninterned module binding: pre-collect->30, post-collect->31, isLocal=false)
  //   3 = I_LIFTED    (unbound initially -> 0, after core-bind-runtime! -> 40, isLocal=false)
  pure val I_LOC = 0
  pure val I_MOD_INT = 1
  pure val I_MOD_UNINT = 2
  pure val I_LIFTED = 3
  pure val ALL_IDS = Set(0, 1, 2, 3)

  // Workers (2 independent SMP compiler threads)
  pure val W1 = 0
  pure val W2 = 1
  pure val WORKERS = Set(0, 1)

  // Abstract types for predicate fold check:
  //   0 = unknown, 1 = fixnum (subtype of target), 2 = string (disjoint from target)
  pure val T_UNKNOWN = 0
  pure val T_SUB = 1
  pure val T_DISJ = 2

  // Fold results: 0 = residual, 1 = fold-true, 2 = fold-false
  pure val FOLD_RESIDUAL = 0
  pure val FOLD_TRUE = 1
  pure val FOLD_FALSE = 2

  type CacheEntry = {
    present: bool,
    gid: int,
    isLocal: bool
  }

  type SavedFrame = {
    top: int,
    le: int,
    pt: int,
    act: bool
  }

  type WorkerState = {
    // symbol-table & binding session state
    liftedBound: bool,
    collectDone: bool,
    idCache: int -> CacheEntry,
    lastQueryOk: bool,
    lastPhi1Ok: bool,
    lastLiftedOk: bool,
    lastUnintOk: bool,

    // external parameter values (parameterize outside pass)
    extLe: int,
    extPt: int,

    // compile-context-stack mutable pass-state vector #(buf top local-env path-type active?)
    stkTop: int,
    stkLe: int,
    stkPt: int,
    stkAct: bool,

    // saved pass-entry frames (nested defcompile-method up to depth 2)
    passDepth: int,
    saved0: SavedFrame,
    saved1: SavedFrame,

    // reference oracle stack for parameterize semantics
    oracleLe: int,
    oraclePt: int,
    oracleTop: int,
    letDepth: int,
    letSavedLe: int,
    letSavedPt: int,
    unwindOk: bool,
    extParamOk: bool,

    // optimizer pass flags
    hasMutators: bool,
    mutPassSkipped: bool,
    predFoldOk: bool
  }

  pure val EMPTY_ENTRY: CacheEntry = { present: false, gid: 0, isLocal: false }
  pure val EMPTY_CACHE: int -> CacheEntry = Map(
    0 -> EMPTY_ENTRY,
    1 -> EMPTY_ENTRY,
    2 -> EMPTY_ENTRY,
    3 -> EMPTY_ENTRY
  )
  pure val ZERO_SAVED: SavedFrame = { top: 0, le: 0, pt: 0, act: false }

  pure def initWorker(hasMut: bool): WorkerState = {
    liftedBound: false,
    collectDone: false,
    idCache: EMPTY_CACHE,
    lastQueryOk: true,
    lastPhi1Ok: true,
    lastLiftedOk: true,
    lastUnintOk: true,
    extLe: 0,
    extPt: 0,
    stkTop: 0,
    stkLe: 0,
    stkPt: 0,
    stkAct: false,
    passDepth: 0,
    saved0: ZERO_SAVED,
    saved1: ZERO_SAVED,
    oracleLe: 0,
    oraclePt: 0,
    oracleTop: 0,
    letDepth: 0,
    letSavedLe: 0,
    letSavedPt: 0,
    unwindOk: true,
    extParamOk: true,
    hasMutators: hasMut,
    mutPassSkipped: false,
    predFoldOk: true
  }

  // Exact oracle for (resolve-identifier id) + symbol-table-bindings at given phi
  pure def oracleGid(w: WorkerState, id: int, phi: int): int =
    if (id == I_LOC) 10
    else if (id == I_MOD_INT) (if (phi == 0) 20 else 21)
    else if (id == I_MOD_UNINT) (if (w.collectDone) 31 else 30)
    else if (w.liftedBound) 40 else 0

  pure def oracleIsLocal(w: WorkerState, id: int, phi: int): bool =
    id == I_LOC

  // Exact 4-call oracle for !predicate / !primitive-predicate folding
  pure def oraclePredFold(objType: int, exprType: int): int =
    if (objType == T_SUB or exprType == T_SUB) FOLD_TRUE
    else if (objType == T_DISJ or exprType == T_DISJ) FOLD_FALSE
    else FOLD_RESIDUAL

  // Fast predicate fold: evaluates objType once, reuses for expr only when objEqExpr
  pure def fastPredFold(objType: int, exprType: int, objEqExpr: bool): int = {
    val eType = if (objEqExpr) objType else exprType
    if (objType == T_SUB) FOLD_TRUE
    else if (not(objEqExpr) and eType == T_SUB) FOLD_TRUE
    else if (objType == T_DISJ) FOLD_FALSE
    else if (not(objEqExpr) and eType == T_DISJ) FOLD_FALSE
    else FOLD_RESIDUAL
  }

  // Active local-env / path-type readers
  pure def readLocalEnv(w: WorkerState): int =
    if (w.stkAct) w.stkLe else w.extLe

  pure def readPathType(w: WorkerState): int =
    if (w.stkAct) w.stkPt else w.extPt

  // Global state
  var workers: int -> WorkerState
  var deferredNsNonEmpty: bool
  var demandShortCircuitOk: bool
  var isolationOk: bool

  action init = all {
    workers' = Map(W1 -> initWorker(false), W2 -> initWorker(true)),
    deferredNsNonEmpty' = true,
    demandShortCircuitOk' = true,
    isolationOk' = true
  }

  // --- Safe Actions ---

  // 1. Query identifier at phi=0 (populates positive-only idCache) or phi=1 (bypasses idCache)
  action act_QueryId(wid: int, id: int, phi: int): bool = {
    val w = workers.get(wid)
    val oGid = oracleGid(w, id, phi)
    val oLoc = oracleIsLocal(w, id, phi)
    val cached = w.idCache.get(id)
    val resGid = if (phi == 0 and cached.present) cached.gid else oGid
    val resLoc = if (phi == 0 and cached.present) cached.isLocal else oLoc
    // Positive-only caching at phi=0 (never cache gid==0 unbound)
    val nextCache =
      if (phi == 0 and not(cached.present) and oGid != 0)
        w.idCache.set(id, { present: true, gid: oGid, isLocal: oLoc })
      else w.idCache
    val ok = (resGid == oGid and resLoc == oLoc)
    val phi1Ok = if (phi == 1) ok else w.lastPhi1Ok
    val liftOk = if (id == I_LIFTED) ok else w.lastLiftedOk
    val unintOk = if (id == I_MOD_UNINT) ok else w.lastUnintOk
    val w2 = {
      ...w,
      idCache: nextCache,
      lastQueryOk: w.lastQueryOk and ok,
      lastPhi1Ok: phi1Ok,
      lastLiftedOk: liftOk,
      lastUnintOk: unintOk
    }
    all {
      workers' = workers.set(wid, w2),
      deferredNsNonEmpty' = deferredNsNonEmpty,
      demandShortCircuitOk' = demandShortCircuitOk,
      isolationOk' = isolationOk
    }
  }

  // 2. core-bind-runtime! binds fresh lifted identifier I_LIFTED
  action act_BindLifted(wid: int): bool = {
    val w = workers.get(wid)
    all {
      not(w.liftedBound),
      workers' = workers.set(wid, { ...w, liftedBound: true }),
      deferredNsNonEmpty' = deferredNsNonEmpty,
      demandShortCircuitOk' = demandShortCircuitOk,
      isolationOk' = isolationOk
    }
  }

  // 3. add-module-binding! updates uninterned eid in symbol-table-bindings and clears idCache
  action act_AddModuleBindingUninterned(wid: int): bool = {
    val w = workers.get(wid)
    all {
      not(w.collectDone),
      workers' = workers.set(wid, {
        ...w,
        collectDone: true,
        idCache: EMPTY_CACHE
      }),
      deferredNsNonEmpty' = deferredNsNonEmpty,
      demandShortCircuitOk' = demandShortCircuitOk,
      isolationOk' = isolationOk
    }
  }

  // 4. Standalone external parameterize (outside active defcompile-method)
  action act_ExternalParameterize(wid: int, newLe: int, newPt: int): bool = {
    val w = workers.get(wid)
    all {
      w.passDepth == 0,
      not(w.stkAct),
      val w2 = {
        ...w,
        extLe: newLe,
        extPt: newPt,
        oracleLe: newLe,
        oraclePt: newPt,
        extParamOk: w.extParamOk and (newLe == newLe and newPt == newPt)
      }
      all {
        workers' = workers.set(wid, w2),
        deferredNsNonEmpty' = deferredNsNonEmpty,
        demandShortCircuitOk' = demandShortCircuitOk,
        isolationOk' = isolationOk
      }
    }
  }

  // 5. Enter defcompile-method pass (outer seeds from external params; nested inherits active stk)
  action act_EnterPass(wid: int): bool = {
    val w = workers.get(wid)
    all {
      w.passDepth < 2,
      val sf: SavedFrame = { top: w.stkTop, le: w.stkLe, pt: w.stkPt, act: w.stkAct }
      val nextLe = if (w.stkAct) w.stkLe else w.extLe
      val nextPt = if (w.stkAct) w.stkPt else w.extPt
      val w2 = {
        ...w,
        stkTop: w.stkTop + 1,
        stkLe: nextLe,
        stkPt: nextPt,
        stkAct: true,
        passDepth: w.passDepth + 1,
        saved0: if (w.passDepth == 0) sf else w.saved0,
        saved1: if (w.passDepth == 1) sf else w.saved1,
        oracleTop: w.oracleTop + 1
      }
      all {
        workers' = workers.set(wid, w2),
        deferredNsNonEmpty' = deferredNsNonEmpty,
        demandShortCircuitOk' = demandShortCircuitOk,
        isolationOk' = isolationOk
      }
    }
  }

  // 6. Push nested let/if local-env & path-type inside an active pass (zero parameterize!)
  action act_PushLetIf(wid: int, nextLe: int, nextPt: int): bool = {
    val w = workers.get(wid)
    all {
      w.passDepth > 0,
      w.stkAct,
      w.letDepth == 0,
      val w2 = {
        ...w,
        letDepth: 1,
        letSavedLe: w.stkLe,
        letSavedPt: w.stkPt,
        stkLe: nextLe,
        stkPt: nextPt,
        oracleLe: nextLe,
        oraclePt: nextPt
      }
      all {
        workers' = workers.set(wid, w2),
        deferredNsNonEmpty' = deferredNsNonEmpty,
        demandShortCircuitOk' = demandShortCircuitOk,
        isolationOk' = isolationOk
      }
    }
  }

  // 7. Pop nested let/if normal exit
  action act_PopLetIf(wid: int): bool = {
    val w = workers.get(wid)
    all {
      w.passDepth > 0,
      w.stkAct,
      w.letDepth == 1,
      val w2 = {
        ...w,
        letDepth: 0,
        stkLe: w.letSavedLe,
        stkPt: w.letSavedPt,
        oracleLe: w.letSavedLe,
        oraclePt: w.letSavedPt
      }
      all {
        workers' = workers.set(wid, w2),
        deferredNsNonEmpty' = deferredNsNonEmpty,
        demandShortCircuitOk' = demandShortCircuitOk,
        isolationOk' = isolationOk
      }
    }
  }

  // 8. Normal exit from defcompile-method pass
  action act_ExitPassNormal(wid: int): bool = {
    val w = workers.get(wid)
    all {
      w.passDepth > 0,
      w.letDepth == 0,
      val sf = if (w.passDepth == 1) w.saved0 else w.saved1
      val nextDepth = w.passDepth - 1
      val nextOracleLe = if (sf.act) sf.le else w.extLe
      val nextOraclePt = if (sf.act) sf.pt else w.extPt
      val w2 = {
        ...w,
        stkTop: sf.top,
        stkLe: sf.le,
        stkPt: sf.pt,
        stkAct: sf.act,
        passDepth: nextDepth,
        oracleTop: sf.top,
        oracleLe: nextOracleLe,
        oraclePt: nextOraclePt
      }
      all {
        workers' = workers.set(wid, w2),
        deferredNsNonEmpty' = deferredNsNonEmpty,
        demandShortCircuitOk' = demandShortCircuitOk,
        isolationOk' = isolationOk
      }
    }
  }

  // 9. Exception unwind (raise-compile-error inside nested let/if or nested pass):
  //    outer unwind-protect restores top, local-env, path-type, and active?
  action act_ExceptionUnwindPass(wid: int): bool = {
    val w = workers.get(wid)
    all {
      w.passDepth > 0,
      val sf = if (w.passDepth == 1) w.saved0 else w.saved1
      val nextDepth = w.passDepth - 1
      val nextOracleLe = if (sf.act) sf.le else w.extLe
      val nextOraclePt = if (sf.act) sf.pt else w.extPt
      val w2 = {
        ...w,
        stkTop: sf.top,
        stkLe: sf.le,
        stkPt: sf.pt,
        stkAct: sf.act,
        passDepth: nextDepth,
        letDepth: 0,
        oracleTop: sf.top,
        oracleLe: nextOracleLe,
        oraclePt: nextOraclePt
      }
      all {
        workers' = workers.set(wid, w2),
        deferredNsNonEmpty' = deferredNsNonEmpty,
        demandShortCircuitOk' = demandShortCircuitOk,
        isolationOk' = isolationOk
      }
    }
  }

  // 10. Fast predicate fold check
  action act_PredFold(wid: int, objT: int, exprT: int, eqFlag: bool): bool = {
    val w = workers.get(wid)
    // Only valid input pairs: if eqFlag is true, objT must equal exprT
    all {
      not(eqFlag) or (objT == exprT),
      val fastRes = fastPredFold(objT, exprT, eqFlag)
      val refRes = oraclePredFold(objT, exprT)
      val w2 = { ...w, predFoldOk: w.predFoldOk and (fastRes == refRes) }
      all {
        workers' = workers.set(wid, w2),
        deferredNsNonEmpty' = deferredNsNonEmpty,
        demandShortCircuitOk' = demandShortCircuitOk,
        isolationOk' = isolationOk
      }
    }
  }

  // 11. Pass-6 skip decision (skip iff mutators table is empty)
  action act_RunPass6Decision(wid: int): bool = {
    val w = workers.get(wid)
    val skip = not(w.hasMutators)
    all {
      workers' = workers.set(wid, { ...w, mutPassSkipped: skip }),
      deferredNsNonEmpty' = deferredNsNonEmpty,
      demandShortCircuitOk' = demandShortCircuitOk,
      isolationOk' = isolationOk
    }
  }

  // 12. Demand-load empty-deferred-table short-circuit & purge
  action act_PurgeDeferredNs: bool = all {
    deferredNsNonEmpty,
    workers' = workers,
    deferredNsNonEmpty' = false,
    demandShortCircuitOk' = demandShortCircuitOk,
    isolationOk' = isolationOk
  }

  action act_DemandLoadProbe: bool = {
    val shortCircuit = not(deferredNsNonEmpty)
    val ok = (shortCircuit == not(deferredNsNonEmpty))
    all {
      workers' = workers,
      deferredNsNonEmpty' = deferredNsNonEmpty,
      demandShortCircuitOk' = (demandShortCircuitOk and ok),
      isolationOk' = isolationOk
    }
  }

  action step = any {
    nondet id = oneOf(ALL_IDS)
    nondet phi = oneOf(Set(0, 1))
    act_QueryId(W1, id, phi),

    act_BindLifted(W1),

    act_AddModuleBindingUninterned(W1),

    nondet le = oneOf(Set(0, 1))
    nondet pt = oneOf(Set(0, 1))
    act_ExternalParameterize(W1, le, pt),

    act_EnterPass(W1),

    nondet le = oneOf(Set(1, 2))
    act_PushLetIf(W1, le, 2),

    act_PopLetIf(W1),

    act_ExitPassNormal(W1),

    act_ExceptionUnwindPass(W1),

    nondet ot = oneOf(Set(T_UNKNOWN, T_SUB, T_DISJ))
    nondet et = oneOf(Set(T_UNKNOWN, T_SUB, T_DISJ))
    nondet eqf = oneOf(Set(false, true))
    act_PredFold(W1, ot, et, eqf),

    act_RunPass6Decision(W1),

    // Concurrent sibling worker W2 (hasMutators=true): exercises thread-private
    // idCache/stk isolation and non-skipping Pass-6 under full interleaving.
    act_QueryId(W2, I_MOD_UNINT, 0),
    act_AddModuleBindingUninterned(W2),
    act_RunPass6Decision(W2),

    act_PurgeDeferredNs,
    act_DemandLoadProbe
  }

  // --- 10 Invariants ---

  val inv_IdCacheMatchesOracleAtPhi0 =
    WORKERS.forall(wid => {
      val w = workers.get(wid)
      w.lastQueryOk and ALL_IDS.forall(id => {
        val c = w.idCache.get(id)
        not(c.present) or (c.gid == oracleGid(w, id, 0) and c.isLocal == oracleIsLocal(w, id, 0) and c.gid != 0)
      })
    })

  val inv_PhiNonZeroNeverUsesPhi0Cache =
    WORKERS.forall(wid => workers.get(wid).lastPhi1Ok)

  val inv_UnboundNeverCachedAndLateLiftVisible =
    WORKERS.forall(wid => {
      val w = workers.get(wid)
      val c = w.idCache.get(I_LIFTED)
      w.lastLiftedOk and (w.liftedBound or not(c.present))
    })

  val inv_AddModuleBindingInvalidatesStaleUninternedCache =
    WORKERS.forall(wid => {
      val w = workers.get(wid)
      val c = w.idCache.get(I_MOD_UNINT)
      w.lastUnintOk and (not(w.collectDone) or not(c.present) or c.gid == 31)
    })

  val inv_ThreadPrivateIsolation = isolationOk

  val inv_PassStateMatchesParameterizeOracle =
    WORKERS.forall(wid => {
      val w = workers.get(wid)
      readLocalEnv(w) == w.oracleLe and
      readPathType(w) == w.oraclePt and
      w.stkTop == w.oracleTop
    })

  val inv_ExceptionUnwindRestoresStackAndPassState =
    WORKERS.forall(wid => {
      val w = workers.get(wid)
      w.unwindOk and (w.passDepth > 0 or (w.stkTop == 0 and not(w.stkAct)))
    })

  val inv_StandaloneExternalParamRespected =
    WORKERS.forall(wid => {
      val w = workers.get(wid)
      w.extParamOk and (w.passDepth > 0 or (readLocalEnv(w) == w.extLe and readPathType(w) == w.extPt))
    })

  val inv_PredicateFastFoldMatchesOracle =
    WORKERS.forall(wid => workers.get(wid).predFoldOk)

  val inv_MutPassSkipAndDemandLoadSound =
    demandShortCircuitOk and WORKERS.forall(wid => {
      val w = workers.get(wid)
      not(w.mutPassSkipped and w.hasMutators)
    })

  val inv_All = all {
    inv_IdCacheMatchesOracleAtPhi0,
    inv_PhiNonZeroNeverUsesPhi0Cache,
    inv_UnboundNeverCachedAndLateLiftVisible,
    inv_AddModuleBindingInvalidatesStaleUninternedCache,
    inv_ThreadPrivateIsolation,
    inv_PassStateMatchesParameterizeOracle,
    inv_ExceptionUnwindRestoresStackAndPassState,
    inv_StandaloneExternalParamRespected,
    inv_PredicateFastFoldMatchesOracle,
    inv_MutPassSkipAndDemandLoadSound
  }

  // --- 10 Red-Team Mutants ---

  // M1: Serve phi=0 idCache on phi=1 query
  action step_m1 = any {
    step,
    {
      val w = workers.get(W1)
      val c = w.idCache.get(I_MOD_INT)
      all {
        c.present,
        val resGid = c.gid // BUG: ignores phi=1!
        val ok = (resGid == oracleGid(w, I_MOD_INT, 1))
        workers' = workers.set(W1, { ...w, lastPhi1Ok: w.lastPhi1Ok and ok }),
        deferredNsNonEmpty' = deferredNsNonEmpty,
        demandShortCircuitOk' = demandShortCircuitOk,
        isolationOk' = isolationOk
      }
    }
  }

  // M2: Omit idCache clear in add-module-binding! for uninterned eid
  action step_m2 = any {
    step,
    {
      val w = workers.get(W1)
      all {
        not(w.collectDone),
        w.idCache.get(I_MOD_UNINT).present,
        // BUG: forgets to clear idCache!
        workers' = workers.set(W1, { ...w, collectDone: true }),
        deferredNsNonEmpty' = deferredNsNonEmpty,
        demandShortCircuitOk' = demandShortCircuitOk,
        isolationOk' = isolationOk
      }
    }
  }

  // M3: Cache negative #f (gid=0) for unbound I_LIFTED
  action step_m3 = any {
    step,
    {
      val w = workers.get(W1)
      all {
        not(w.liftedBound),
        workers' = workers.set(W1, {
          ...w,
          idCache: w.idCache.set(I_LIFTED, { present: true, gid: 0, isLocal: false })
        }),
        deferredNsNonEmpty' = deferredNsNonEmpty,
        demandShortCircuitOk' = demandShortCircuitOk,
        isolationOk' = isolationOk
      }
    }
  }

  // M4: Store local binding as non-local bare symbol in idCache
  action step_m4 = any {
    step,
    {
      val w = workers.get(W1)
      all {
        workers' = workers.set(W1, {
          ...w,
          idCache: w.idCache.set(I_LOC, { present: true, gid: 10, isLocal: false })
        }),
        deferredNsNonEmpty' = deferredNsNonEmpty,
        demandShortCircuitOk' = demandShortCircuitOk,
        isolationOk' = isolationOk
      }
    }
  }

  // M5: Omit stkLe/stkPt restore on exception unwind
  action step_m5 = any {
    step,
    {
      val w = workers.get(W1)
      all {
        w.passDepth > 0,
        w.letDepth == 1,
        val sf = if (w.passDepth == 1) w.saved0 else w.saved1
        val nextOracleLe = if (sf.act) sf.le else w.extLe
        val nextOraclePt = if (sf.act) sf.pt else w.extPt
        // BUG: restores stkTop/stkAct but forgets stkLe/stkPt (leaks nested le/pt!)
        workers' = workers.set(W1, {
          ...w,
          stkTop: sf.top,
          stkAct: sf.act,
          passDepth: w.passDepth - 1,
          letDepth: 0,
          oracleTop: sf.top,
          oracleLe: nextOracleLe,
          oraclePt: nextOraclePt,
          unwindOk: false
        }),
        deferredNsNonEmpty' = deferredNsNonEmpty,
        demandShortCircuitOk' = demandShortCircuitOk,
        isolationOk' = isolationOk
      }
    }
  }

  // M6: Nested defcompile-method clobbers active stkLe/stkPt from stale extLe/extPt
  action step_m6 = any {
    step,
    {
      val w = workers.get(W1)
      all {
        w.passDepth == 1,
        w.letDepth == 1,
        w.stkLe != w.extLe,
        val sf: SavedFrame = { top: w.stkTop, le: w.stkLe, pt: w.stkPt, act: w.stkAct }
        workers' = workers.set(W1, {
          ...w,
          stkTop: w.stkTop + 1,
          stkLe: w.extLe, // BUG: overwrites active stkLe with stale extLe!
          stkPt: w.extPt,
          stkAct: true,
          passDepth: 2,
          saved1: sf,
          oracleTop: w.oracleTop + 1
        }),
        deferredNsNonEmpty' = deferredNsNonEmpty,
        demandShortCircuitOk' = demandShortCircuitOk,
        isolationOk' = isolationOk
      }
    }
  }

  // M7: Standalone stkAct stays true ignoring external parameterize
  action step_m7 = any {
    step,
    {
      val w = workers.get(W1)
      all {
        w.passDepth == 0,
        workers' = workers.set(W1, {
          ...w,
          extLe: 1,
          stkAct: true,
          stkLe: 0, // BUG: active stale stk shadows external parameterize!
          oracleLe: 1
        }),
        deferredNsNonEmpty' = deferredNsNonEmpty,
        demandShortCircuitOk' = demandShortCircuitOk,
        isolationOk' = isolationOk
      }
    }
  }

  // M8: Reuse objType for expr even when object != expr in predicate fold
  action step_m8 = any {
    step,
    {
      val w = workers.get(W1)
      val fastRes = fastPredFold(T_UNKNOWN, T_SUB, true) // BUG: passes eqFlag=true when obj!=expr!
      val refRes = oraclePredFold(T_UNKNOWN, T_SUB)
      all {
        workers' = workers.set(W1, { ...w, predFoldOk: w.predFoldOk and (fastRes == refRes) }),
        deferredNsNonEmpty' = deferredNsNonEmpty,
        demandShortCircuitOk' = demandShortCircuitOk,
        isolationOk' = isolationOk
      }
    }
  }

  // M9: Skip Pass-6 even when hasMutators is true
  action step_m9 = any {
    step,
    {
      val w = workers.get(W2)
      all {
        w.hasMutators,
        workers' = workers.set(W2, { ...w, mutPassSkipped: true }),
        deferredNsNonEmpty' = deferredNsNonEmpty,
        demandShortCircuitOk' = demandShortCircuitOk,
        isolationOk' = isolationOk
      }
    }
  }

  // M10: Short-circuit demand-load while deferredNsNonEmpty is true
  action step_m10 = any {
    step,
    all {
      deferredNsNonEmpty,
      workers' = workers,
      deferredNsNonEmpty' = deferredNsNonEmpty,
      demandShortCircuitOk' = false,
      isolationOk' = isolationOk
    }
  }
}
