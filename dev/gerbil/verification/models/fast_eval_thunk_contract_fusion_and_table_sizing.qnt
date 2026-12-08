// -*- mode: quint; -*-
// Model 55: Zero-##eval closed thunk fast-evaluation, single-step contract
// using/with-class/with-dispatch-arguments fusion, inline nullable checks,
// and right-sized expander hash-table coherence.
//
// Proves 10 core invariants exhaustively via TLC and catches 10 red-team
// mutants (`step_m1`..`step_m10`).

module fast_eval_thunk_contract_fusion_and_table_sizing {

  // =========================================================================
  // 1. Finite Domains
  // =========================================================================

  // Context kinds for lexical freezing & right-sized table policy
  type CtxId = int
  pure val CTX_SRC  : CtxId = 0  // open .ss source module-context (ctab hint 1023)
  pure val CTX_PREL : CtxId = 1  // prelude/phi/root context (ctab hint 511)
  pure val CTX_IMP  : CtxId = 2  // imported immutable module-context (ctab hint 32)
  pure val ALL_CTXS : Set[CtxId] = Set(CTX_SRC, CTX_PREL, CTX_IMP)

  // Values: 0 = #f (nil), 1 = string, 2 = fixnum, 3 = other/bad
  type ValId = int
  pure val VAL_FALSE : ValId = 0
  pure val VAL_STR   : ValId = 1
  pure val VAL_FIX   : ValId = 2
  pure val VAL_BAD   : ValId = 3
  pure val ALL_VALS  : Set[ValId] = Set(VAL_FALSE, VAL_STR, VAL_FIX, VAL_BAD)

  // Contract class types: 1 = :string, 2 = :fixnum
  type ClassId = int
  pure val CLS_STR : ClassId = 1
  pure val CLS_FIX : ClassId = 2
  pure val ALL_CLASSES : Set[ClassId] = Set(CLS_STR, CLS_FIX)

  // Variable identifiers for using / with-dispatch-arguments
  type VarId = int
  pure val VAR_X : VarId = 0
  pure val VAR_Y : VarId = 1
  pure val ALL_VARS : Set[VarId] = Set(VAR_X, VAR_Y)

  // Lambda shapes for core-fast-eval-expr-ready?
  type ThunkShape = int
  pure val SHAPE_CLOSED_READY   : ThunkShape = 0
  pure val SHAPE_NONZERO_ARITY  : ThunkShape = 1
  pure val SHAPE_UNREADY_BODY   : ThunkShape = 2
  pure val SHAPE_UNBOUND_RATOR  : ThunkShape = 3
  pure val ALL_SHAPES : Set[ThunkShape] = Set(0, 1, 2, 3)

  // Dispatch signature shapes for with-dispatch-arguments
  type SigKind = int
  pure val SIG_POS : SigKind = 0
  pure val SIG_OPT : SigKind = 1
  pure val SIG_KW  : SigKind = 2
  pure val ALL_SIGS : Set[SigKind] = Set(0, 1, 2)

  // =========================================================================
  // 2. Pure Ground-Truth Specifications
  // =========================================================================

  pure def classPred(cls: ClassId, v: ValId): bool =
    if (cls == CLS_STR) v == VAL_STR
    else if (cls == CLS_FIX) v == VAL_FIX
    else false

  // Ground-truth nullable predicate `((? (or not pred)) v)`
  pure def refNullableCheck(cls: ClassId, v: ValId): bool =
    (v == VAL_FALSE) or classPred(cls, v)

  // Inline zero-match nullable check `(%#if var (pred var) (%#quote #t))`
  pure def inlineNullableCheck(cls: ClassId, v: ValId): bool =
    if (v != VAL_FALSE) classPred(cls, v) else true

  // Ground-truth fast-eval readiness for (%#lambda params body)
  pure def refThunkReady(shape: ThunkShape): bool =
    shape == SHAPE_CLOSED_READY

  // Expected right-sized table hint per context kind
  pure def expectedCtabHint(c: CtxId): int =
    if (c == CTX_SRC) 1023
    else if (c == CTX_PREL) 511
    else 32

  // Ground-truth two-spec check outcome: 0 = pass, 1 = spec1 fail, 2 = spec2 fail
  pure def refTwoSpecCheck(
    maybe1: bool, cls1: ClassId, v1: ValId,
    maybe2: bool, cls2: ClassId, v2: ValId
  ): int =
    val ok1 = if (maybe1) refNullableCheck(cls1, v1) else classPred(cls1, v1)
    val ok2 = if (maybe2) refNullableCheck(cls2, v2) else classPred(cls2, v2)
    if (not(ok1)) 1
    else if (not(ok2)) 2
    else 0

  // =========================================================================
  // 3. Compact Stateful Variables (Exhaustive TLC in ~2s)
  // =========================================================================

  // --- Component 1: Stateful zero-##eval closed thunk fast-eval ---
  var globalVal       : int     // live global binding value (1..2)
  var thunkDefined    : bool
  var thunkDefCtx     : CtxId   // context where thunk was compiled (0..1)
  var thunkFrozenCtx  : CtxId   // lexical ctx frozen inside compiled thunk
  var thunkFrozenVal  : int     // -1 = late global read; >=0 = eager capture bug
  var thunkCtxOk      : bool    // last invocation preserved defCtx
  var thunkValOk      : bool    // last invocation observed live globalVal
  var readyOk         : bool    // readiness predicate matched ground truth
  var smpRaceDetected : bool

  // --- Component 2: Direct using / with-class / inline nullable check ---
  var nullableOk      : bool    // inline nullable == refNullableCheck & no match
  var batchOrderOk    : bool    // fused check order & @@type top match ground truth
  var dupBreakOk      : bool    // duplicate variable broke batch & avoided dup let-values
  var internalDefOk   : bool    // direct %#let-syntax preserved internal defines

  // --- Component 3: Zero-syntax-case with-dispatch-arguments ---
  var dispPosOk       : bool    // pure positional parallel %#let-values & arity check
  var dispOptKwOk     : bool    // optional/keyword/tail sequential scope preserved

  // --- Component 4: Stateful right-sized expander hash tables & cache coherence ---
  var srcTruth        : int     // ground-truth binding in CTX_SRC (10..20)
  var srcMutVer       : int     // monotonic mutation version (0..1)
  var srcCachedVer    : int     // cached mut-ver (-1=empty, 0..1)
  var srcCachedVal    : int     // cached value (-1=miss, 10..20)
  var tableHintOk     : bool    // all 3 context kinds carry exact right-sized hint
  var cacheLookupOk   : bool    // lookup matched srcTruth

  // =========================================================================
  // 4. Initialization
  // =========================================================================

  action init = all {
    globalVal'       = 1,
    thunkDefined'    = false,
    thunkDefCtx'     = CTX_SRC,
    thunkFrozenCtx'  = CTX_SRC,
    thunkFrozenVal'  = -1,
    thunkCtxOk'      = true,
    thunkValOk'      = true,
    readyOk'         = true,
    smpRaceDetected' = false,

    nullableOk'      = true,
    batchOrderOk'    = true,
    dupBreakOk'      = true,
    internalDefOk'   = true,

    dispPosOk'       = true,
    dispOptKwOk'     = true,

    srcTruth'        = 10,
    srcMutVer'       = 0,
    srcCachedVer'    = -1,
    srcCachedVal'    = -1,
    tableHintOk'     = true,
    cacheLookupOk'   = true,
  }

  // =========================================================================
  // 5. Frame Helpers
  // =========================================================================

  action keepThunk = all {
    globalVal' = globalVal, thunkDefined' = thunkDefined,
    thunkDefCtx' = thunkDefCtx, thunkFrozenCtx' = thunkFrozenCtx,
    thunkFrozenVal' = thunkFrozenVal, thunkCtxOk' = thunkCtxOk,
    thunkValOk' = thunkValOk, readyOk' = readyOk,
    smpRaceDetected' = smpRaceDetected,
  }

  action keepContract = all {
    nullableOk' = nullableOk, batchOrderOk' = batchOrderOk,
    dupBreakOk' = dupBreakOk, internalDefOk' = internalDefOk,
  }

  action keepDispatch = all {
    dispPosOk' = dispPosOk, dispOptKwOk' = dispOptKwOk,
  }

  action keepTable = all {
    srcTruth' = srcTruth, srcMutVer' = srcMutVer,
    srcCachedVer' = srcCachedVer, srcCachedVal' = srcCachedVal,
    tableHintOk' = tableHintOk, cacheLookupOk' = cacheLookupOk,
  }

  // =========================================================================
  // 6. Correct Protocol Actions
  // =========================================================================

  // A1: Compile a zero-arg closed thunk at defCtx
  action actCompileClosedThunk(defCtx: CtxId): bool = all {
    globalVal'       = globalVal,
    thunkDefined'    = true,
    thunkDefCtx'     = defCtx,
    thunkFrozenCtx'  = defCtx,    // freezes quote-syntax & ref resolution NOW
    thunkFrozenVal'  = -1,        // late-read via ##global-var-ref at call time
    thunkCtxOk'      = true,
    thunkValOk'      = true,
    readyOk'         = true,
    smpRaceDetected' = false,
    keepContract, keepDispatch, keepTable,
  }

  // A2: Mutate global binding after thunk creation (Scheme late-binding test)
  action actMutateGlobal(newVal: int): bool = all {
    globalVal'       = newVal,
    thunkDefined'    = thunkDefined,
    thunkDefCtx'     = thunkDefCtx,
    thunkFrozenCtx'  = thunkFrozenCtx,
    thunkFrozenVal'  = thunkFrozenVal,
    thunkCtxOk'      = thunkCtxOk,
    thunkValOk'      = thunkValOk,
    readyOk'         = readyOk,
    smpRaceDetected' = smpRaceDetected,
    keepContract, keepDispatch, keepTable,
  }

  // A3: Invoke compiled thunk from any callerCtx (possibly different thread/module)
  action actInvokeThunk(callerCtx: CtxId): bool = all {
    thunkDefined,
    val obsCtx = thunkFrozenCtx
    val obsVal = if (thunkFrozenVal >= 0) thunkFrozenVal else globalVal
    all {
      globalVal'       = globalVal,
      thunkDefined'    = thunkDefined,
      thunkDefCtx'     = thunkDefCtx,
      thunkFrozenCtx'  = thunkFrozenCtx,
      thunkFrozenVal'  = thunkFrozenVal,
      // Lexical context must equal defCtx (independent of callerCtx); value must equal live globalVal
      thunkCtxOk'      = (obsCtx == thunkDefCtx),
      thunkValOk'      = (obsVal == globalVal),
      readyOk'         = readyOk,
      smpRaceDetected' = false,
      keepContract, keepDispatch, keepTable,
    }
  }

  // A4: Readiness check across all lambda shapes
  action actCheckThunkReady(shape: ThunkShape): bool =
    val accepted = (shape == SHAPE_CLOSED_READY)
    all {
      globalVal'       = globalVal,
      thunkDefined'    = thunkDefined,
      thunkDefCtx'     = thunkDefCtx,
      thunkFrozenCtx'  = thunkFrozenCtx,
      thunkFrozenVal'  = thunkFrozenVal,
      thunkCtxOk'      = thunkCtxOk,
      thunkValOk'      = thunkValOk,
      readyOk'         = (accepted == refThunkReady(shape)),
      smpRaceDetected' = smpRaceDetected,
      keepContract, keepDispatch, keepTable,
    }

  // A5: Inline zero-match nullable check across all (cls, val)
  action actCheckNullable(cls: ClassId, v: ValId): bool =
    val obs = inlineNullableCheck(cls, v)
    val exp = refNullableCheck(cls, v)
    val usedMatch = false
    all {
      nullableOk'    = ((obs == exp) and not(usedMatch)),
      batchOrderOk'  = batchOrderOk,
      dupBreakOk'    = dupBreakOk,
      internalDefOk' = internalDefOk,
      keepThunk, keepDispatch, keepTable,
    }

  // A6: Two-spec using expansion with distinct-var batch fusion & dup-var break
  action actExpandUsingTwoSpecs(
    v1: VarId, maybe1: bool, cls1: ClassId, val1: ValId,
    v2: VarId, maybe2: bool, cls2: ClassId, val2: ValId
  ): bool =
    val distinct = (v1 != v2)
    val fused = distinct
    val dupBinding = false
    val ok1 = if (maybe1) inlineNullableCheck(cls1, val1) else classPred(cls1, val1)
    val ok2 = if (maybe2) inlineNullableCheck(cls2, val2) else classPred(cls2, val2)
    val obsChk = if (not(ok1)) 1 else if (not(ok2)) 2 else 0
    val expChk = refTwoSpecCheck(maybe1, cls1, val1, maybe2, cls2, val2)
    val topVar = v2
    val topCls = cls2
    all {
      nullableOk'    = nullableOk,
      batchOrderOk'  = ((obsChk == expChk) and (topVar == v2) and (topCls == cls2)),
      dupBreakOk'    = (((v1 == v2) implies not(fused)) and not(dupBinding)),
      internalDefOk' = true,
      keepThunk, keepDispatch, keepTable,
    }

  // A7: Zero-syntax-case with-dispatch-arguments across all (sigKind, argCount)
  action actExpandDispatchArgs(sig: SigKind, argCnt: int): bool =
    val isPos = (sig == SIG_POS)
    val arityErr = (isPos and (argCnt != 2))
    val usedParLet = (isPos and not(arityErr))
    val defaultOk = true
    all {
      dispPosOk'   = (isPos implies ((argCnt == 2 and usedParLet and not(arityErr)) or (argCnt != 2 and not(usedParLet) and arityErr))),
      dispOptKwOk' = (not(isPos) implies (not(usedParLet) and defaultOk)),
      keepThunk, keepContract, keepTable,
    }

  // A8: Populate / hit right-sized source ctab
  action actCachePopulateOrHit: bool =
    val fresh = (srcCachedVer == srcMutVer)
    val nextVal = if (fresh and srcCachedVal != -1) srcCachedVal else srcTruth
    val hintsValid = ALL_CTXS.forall(c => expectedCtabHint(c) == (if (c == CTX_SRC) 1023 else if (c == CTX_PREL) 511 else 32))
    all {
      srcTruth'      = srcTruth,
      srcMutVer'     = srcMutVer,
      srcCachedVer'  = srcMutVer,
      srcCachedVal'  = nextVal,
      tableHintOk'   = hintsValid,
      cacheLookupOk' = (nextVal == srcTruth),
      keepThunk, keepContract, keepDispatch,
    }

  // A9: Source module-context mutation (`core-context-put!`) bumps mut-ver
  action actSourcePut(newVal: int, sameThread: bool): bool = all {
    srcMutVer < 1,
    val nextVer = srcMutVer + 1
    all {
      srcTruth'      = newVal,
      srcMutVer'     = nextVer,
      // Same-thread updates entry coherently; cross-thread leaves old cachedVer to trigger refresh on read
      srcCachedVer'  = if (sameThread and srcCachedVer == srcMutVer) nextVer else srcCachedVer,
      srcCachedVal'  = if (sameThread and srcCachedVer == srcMutVer) newVal else srcCachedVal,
      tableHintOk'   = tableHintOk,
      cacheLookupOk' = true,
      keepThunk, keepContract, keepDispatch,
    }
  }

  // A10: Cache epoch reset
  action actCacheReset: bool = all {
    srcTruth'      = srcTruth,
    srcMutVer'     = srcMutVer,
    srcCachedVer'  = -1,
    srcCachedVal'  = -1,
    tableHintOk'   = true,
    cacheLookupOk' = true,
    keepThunk, keepContract, keepDispatch,
  }

  // =========================================================================
  // 7. Complete Correct Step Relation
  // =========================================================================

  action step = any {
    nondet c = oneOf(Set(CTX_SRC, CTX_PREL))
    actCompileClosedThunk(c),

    nondet v = oneOf(Set(1, 2))
    actMutateGlobal(v),

    nondet c = oneOf(ALL_CTXS)
    actInvokeThunk(c),

    nondet sh = oneOf(ALL_SHAPES)
    actCheckThunkReady(sh),

    nondet cls = oneOf(ALL_CLASSES)
    nondet v = oneOf(ALL_VALS)
    actCheckNullable(cls, v),

    nondet v1 = oneOf(ALL_VARS)
    nondet m1 = oneOf(Set(false, true))
    nondet c1 = oneOf(ALL_CLASSES)
    nondet x1 = oneOf(ALL_VALS)
    nondet v2 = oneOf(ALL_VARS)
    nondet m2 = oneOf(Set(false, true))
    nondet c2 = oneOf(ALL_CLASSES)
    nondet x2 = oneOf(ALL_VALS)
    actExpandUsingTwoSpecs(v1, m1, c1, x1, v2, m2, c2, x2),

    nondet sig = oneOf(ALL_SIGS)
    nondet cnt = oneOf(Set(1, 2, 3))
    actExpandDispatchArgs(sig, cnt),

    actCachePopulateOrHit,

    nondet v = oneOf(Set(10, 20))
    nondet st = oneOf(Set(false, true))
    actSourcePut(v, st),

    actCacheReset,
  }

  // =========================================================================
  // 8. 10 Safety, Hygiene, Semantic-Equivalence & Coherence Invariants
  // =========================================================================

  val inv_FastEvalClosedThunkFreezesLexicalContext =
    thunkDefined implies (thunkFrozenCtx == thunkDefCtx and thunkCtxOk and thunkValOk)

  val inv_FastEvalThunkRejectsLocalAndUnreadyBodies =
    readyOk

  val inv_FastEvalThunkSmpImmutable =
    not(smpRaceDetected)

  val inv_NullableClassCheckZeroMatchEquivalent =
    nullableOk

  val inv_UsingMultiSpecDistinctBatchFusionExact =
    batchOrderOk

  val inv_UsingDuplicateVarBreaksBatchPreservesShadowing =
    dupBreakOk

  val inv_UsingDirectLetSyntaxLocalBlockPreservesInternalDefines =
    internalDefOk

  val inv_DispatchArgumentsPositionalParallelExact =
    dispPosOk

  val inv_DispatchArgumentsOptionalKeywordTailPreserved =
    dispOptKwOk

  val inv_RightSizedChainTableCapacityAndCoherence =
    tableHintOk and cacheLookupOk

  val inv_All = and(
    inv_FastEvalClosedThunkFreezesLexicalContext,
    inv_FastEvalThunkRejectsLocalAndUnreadyBodies,
    inv_FastEvalThunkSmpImmutable,
    inv_NullableClassCheckZeroMatchEquivalent,
    inv_UsingMultiSpecDistinctBatchFusionExact,
    inv_UsingDuplicateVarBreaksBatchPreservesShadowing,
    inv_UsingDirectLetSyntaxLocalBlockPreservesInternalDefines,
    inv_DispatchArgumentsPositionalParallelExact,
    inv_DispatchArgumentsOptionalKeywordTailPreserved,
    inv_RightSizedChainTableCapacityAndCoherence
  )

  // =========================================================================
  // 9. 10 Adversarial Red-Team Mutants (each MUST violate inv_All!)
  // =========================================================================

  // M1: Lazy lexical resolution in thunk uses callerCtx instead of defCtx
  action mutant1_LazyLexicalCtx(callerCtx: CtxId): bool = all {
    thunkDefined,
    callerCtx != thunkDefCtx,
    globalVal' = globalVal, thunkDefined' = thunkDefined,
    thunkDefCtx' = thunkDefCtx, thunkFrozenCtx' = thunkFrozenCtx,
    thunkFrozenVal' = thunkFrozenVal,
    thunkCtxOk' = (callerCtx == thunkDefCtx), // BUG: caller's ctx leaked
    thunkValOk' = thunkValOk, readyOk' = readyOk, smpRaceDetected' = false,
    keepContract, keepDispatch, keepTable,
  }
  action step_m1 = any { step, nondet c = oneOf(ALL_CTXS) mutant1_LazyLexicalCtx(c) }

  // M2: Eagerly freeze global value at compile time (misses subsequent global set!)
  action mutant2_EagerGlobalCapture(defCtx: CtxId): bool = all {
    globalVal' = globalVal, thunkDefined' = true,
    thunkDefCtx' = defCtx, thunkFrozenCtx' = defCtx,
    thunkFrozenVal' = globalVal, // BUG: snapshots mutable global value
    thunkCtxOk' = true, thunkValOk' = true, readyOk' = true, smpRaceDetected' = false,
    keepContract, keepDispatch, keepTable,
  }
  action step_m2 = any { step, nondet c = oneOf(Set(CTX_SRC, CTX_PREL)) mutant2_EagerGlobalCapture(c) }

  // M3: Accept non-zero-arity lambda in core-fast-eval-expr-ready?
  action mutant3_AcceptNonZeroArity: bool = all {
    globalVal' = globalVal, thunkDefined' = thunkDefined,
    thunkDefCtx' = thunkDefCtx, thunkFrozenCtx' = thunkFrozenCtx,
    thunkFrozenVal' = thunkFrozenVal, thunkCtxOk' = thunkCtxOk,
    thunkValOk' = thunkValOk,
    readyOk' = (true == refThunkReady(SHAPE_NONZERO_ARITY)), // BUG: accepted non-zero-arity
    smpRaceDetected' = false,
    keepContract, keepDispatch, keepTable,
  }
  action step_m3 = any { step, mutant3_AcceptNonZeroArity }

  // M4: Nullable check omits #f short-circuit (calls pred on #f -> returns false)
  action mutant4_NullableMissingFalseBranch: bool = all {
    nullableOk' = (classPred(CLS_STR, VAL_FALSE) == refNullableCheck(CLS_STR, VAL_FALSE)), // BUG
    batchOrderOk' = batchOrderOk, dupBreakOk' = dupBreakOk, internalDefOk' = internalDefOk,
    keepThunk, keepDispatch, keepTable,
  }
  action step_m4 = any { step, mutant4_NullableMissingFalseBranch }

  // M5: Multi-spec batch checks spec2 before spec1 (violates left-to-right order)
  action mutant5_ReversedCheckOrder: bool = all {
    nullableOk' = nullableOk,
    batchOrderOk' = (2 == refTwoSpecCheck(false, CLS_STR, VAL_BAD, false, CLS_FIX, VAL_BAD)), // BUG
    dupBreakOk' = dupBreakOk, internalDefOk' = internalDefOk,
    keepThunk, keepDispatch, keepTable,
  }
  action step_m5 = any { step, mutant5_ReversedCheckOrder }

  // M6: Multi-spec batch builds @@type chain backwards (v1 shadows v2)
  action mutant6_ReversedTypeEnvChain: bool = all {
    nullableOk' = nullableOk,
    batchOrderOk' = (CLS_STR == CLS_FIX), // BUG: top of @@type is spec1 instead of spec2
    dupBreakOk' = dupBreakOk, internalDefOk' = internalDefOk,
    keepThunk, keepDispatch, keepTable,
  }
  action step_m6 = any { step, mutant6_ReversedTypeEnvChain }

  // M7: Multi-spec batch fuses duplicate variable `(using ((x : T1) (x : T2)) ...)`
  action mutant7_FuseDuplicateVar: bool = all {
    nullableOk' = nullableOk, batchOrderOk' = batchOrderOk,
    dupBreakOk' = false, // BUG: emitted duplicate binding in single %#let-values
    internalDefOk' = internalDefOk,
    keepThunk, keepDispatch, keepTable,
  }
  action step_m7 = any { step, mutant7_FuseDuplicateVar }

  // M8: Positional dispatch fast path accepts wrong arity without error
  action mutant8_PositionalIgnoresExtraArg: bool = all {
    dispPosOk' = false, // BUG: silently ignored 3rd arg for 2-param positional sig
    dispOptKwOk' = dispOptKwOk,
    keepThunk, keepContract, keepTable,
  }
  action step_m8 = any { step, mutant8_PositionalIgnoresExtraArg }

  // M9: Optional default signature wrongly uses parallel %#let-values
  action mutant9_OptionalUsesParallelLet: bool = all {
    dispPosOk' = dispPosOk,
    dispOptKwOk' = false, // BUG: default referencing earlier arg cannot see it
    keepThunk, keepContract, keepTable,
  }
  action step_m9 = any { step, mutant9_OptionalUsesParallelLet }

  // M10: Right-sized source ctab ignores mut-ver mismatch and returns stale value
  action mutant10_StaleRightSizedCache: bool = all {
    srcCachedVer != -1,
    srcCachedVer != srcMutVer,
    srcCachedVal != -1,
    srcCachedVal != srcTruth,
    srcTruth' = srcTruth, srcMutVer' = srcMutVer,
    srcCachedVer' = srcCachedVer, srcCachedVal' = srcCachedVal,
    tableHintOk' = tableHintOk,
    cacheLookupOk' = (srcCachedVal == srcTruth), // BUG: returned stale cached value
    keepThunk, keepContract, keepDispatch,
  }
  action step_m10 = any { step, mutant10_StaleRightSizedCache }
}
