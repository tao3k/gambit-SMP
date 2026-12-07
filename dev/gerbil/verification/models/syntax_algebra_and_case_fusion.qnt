// Model 51: Syntax-Wrapper Algebra, Single-Hop AST Peel, Fused syntax-case
// Pair/Splice Dispatch, Fast %%app-dotted, and Core-Quote-Form Equivalence.
//
// Models:
// 1. Direct descriptor dispatch + single-hop plain AST::t peel inside
//    syntax-wrap::t for stx-pair-e, stx-pair-car, stx-pair-cdr, stx-unwrap,
//    core-resolve-identifier/env, and mark-peeled spine loops.
// 2. Fused syntax-case / core-syntax-case pair patterns ((_ . _), (_ . tl),
//    (hd . _), (hd . tl)) using stx-pair-e and sentinel +stx-not-pair+.
// 3. Mark-peeled syntax-split-splice* with recursive tail continuation
//    (preserving nested AST spines, syntax-quote sealing, and mark cancellation)
//    plus direct identity (var ...) binding when hd is a single variable.
// 4. Single-pass %%app-dotted fast path (proper-list check + non-dotted id).
// 5. core-quote-form shared context and depth-0/1 zero-reverse marks.

module syntax_algebra_and_case_fusion {
  // ---- Domain Constants ----
  pure val M1: int = 1
  pure val M2: int = 2

  pure val SRC_NONE: int = 0
  pure val SRC_OUTER: int = 1
  pure val SRC_INNER: int = 2

  // Node kinds for flattened syntax terms (no recursion needed in Quint pure defs)
  // Payloads:
  //   PAYLOAD_PAIR_SYM_SYM = 1  -> (symA . symB)
  //   PAYLOAD_PAIR_FALSE   = 2  -> (#f . #f)
  //   PAYLOAD_SYM          = 3  -> symA
  //   PAYLOAD_DATUM        = 4  -> 42 (mark-invariant datum)
  //   PAYLOAD_NIL          = 5  -> ()
  pure val PAYLOAD_PAIR_SYM_SYM: int = 1
  pure val PAYLOAD_PAIR_FALSE: int = 2
  pure val PAYLOAD_SYM: int = 3
  pure val PAYLOAD_DATUM: int = 4
  pure val PAYLOAD_NIL: int = 5

  // Outer wrapper shapes:
  //   SHAPE_RAW          = 1  -> payload directly
  //   SHAPE_AST          = 2  -> AST(payload, SRC_INNER)
  //   SHAPE_WRAP_RAW     = 3  -> SyntaxWrap(payload, SRC_OUTER, wm)
  //   SHAPE_WRAP_AST     = 4  -> SyntaxWrap(AST(payload, SRC_INNER), SRC_OUTER, wm)
  //   SHAPE_WRAP_QUOTE   = 5  -> SyntaxWrap(SyntaxQuote(payload, SRC_INNER, ctx=1, qm=[M1]), SRC_OUTER, wm)
  //   SHAPE_QUOTE        = 6  -> SyntaxQuote(payload, SRC_INNER, ctx=1, qm=[M1])
  //   SHAPE_IDWRAP       = 7  -> IdWrap(symA, SRC_INNER, [M1])
  pure val SHAPE_RAW: int = 1
  pure val SHAPE_AST: int = 2
  pure val SHAPE_WRAP_RAW: int = 3
  pure val SHAPE_WRAP_AST: int = 4
  pure val SHAPE_WRAP_QUOTE: int = 5
  pure val SHAPE_QUOTE: int = 6
  pure val SHAPE_IDWRAP: int = 7

  // Sentinel & special return encodings
  pure val SENTINEL_NOT_PAIR: int = -999
  pure val VAL_FALSE: int = 0
  pure val VAL_SYMA: int = 10
  pure val VAL_SYMB: int = 20

  // Spine tail kinds for syntax-split-splice testing:
  //   TAIL_NIL         = 1  -> (a b)
  //   TAIL_IMPROPER    = 2  -> (a b . c)
  //   TAIL_NESTED_AST  = 3  -> (a . AST((b c), SRC_INNER))
  //   TAIL_QUOTE_PAIR  = 4  -> (a . SyntaxQuote((b c), sealed))
  //   TAIL_CANCEL_WRAP = 5  -> (a . SyntaxWrap((b c), wm)) [cancels outer wm]
  pure val TAIL_NIL: int = 1
  pure val TAIL_IMPROPER: int = 2
  pure val TAIL_NESTED_AST: int = 3
  pure val TAIL_QUOTE_PAIR: int = 4
  pure val TAIL_CANCEL_WRAP: int = 5

  // Cons pattern kinds:
  //   PAT_ANY_ANY = 1 -> (_ . _)
  //   PAT_ANY_TL  = 2 -> (_ . tl)
  //   PAT_HD_ANY  = 3 -> (hd . _)
  //   PAT_HD_TL   = 4 -> (hd . tl)
  pure val PAT_ANY_ANY: int = 1
  pure val PAT_ANY_TL: int = 2
  pure val PAT_HD_ANY: int = 3
  pure val PAT_HD_TL: int = 4

  // ---- Pure Helpers ----
  pure def applyMark(m: int, ms: List[int]): List[int] =
    if (length(ms) > 0 and head(ms) == m) tail(ms)
    else concat([m], ms)

  // Canonical outermost-first mark list from code:
  //   wmCode = 1 -> [M1]
  //   wmCode = 2 -> [M1, M2]
  pure def wmList(wmCode: int): List[int] =
    if (wmCode == 1) [M1] else [M1, M2]

  // Reverse a list of length 0..2 (bounded, non-recursive)
  pure def revMarks(ms: List[int]): List[int] =
    if (length(ms) <= 1) ms
    else [ms[1], ms[0]]

  // Apply outer canonical marks (outermost-first) onto inner mark list (innermost-first)
  // Note: apply-marks-outer pushes head first, then tail, reversing canonical non-cancelling marks.
  pure def applyMarksOuter(wm: List[int], acc: List[int]): List[int] =
    if (length(wm) == 0) acc
    else if (length(wm) == 1) applyMark(wm[0], acc)
    else applyMark(wm[1], applyMark(wm[0], acc))

  pure def isPairPayload(p: int): bool =
    p == PAYLOAD_PAIR_SYM_SYM or p == PAYLOAD_PAIR_FALSE

  pure def carVal(p: int): int =
    if (p == PAYLOAD_PAIR_SYM_SYM) VAL_SYMA
    else if (p == PAYLOAD_PAIR_FALSE) VAL_FALSE
    else SENTINEL_NOT_PAIR

  pure def cdrVal(p: int): int =
    if (p == PAYLOAD_PAIR_SYM_SYM) VAL_SYMB
    else if (p == PAYLOAD_PAIR_FALSE) VAL_FALSE
    else SENTINEL_NOT_PAIR

  // ---- 1. Oracle vs Fast stx-pair-e / stx-pair-car / stx-pair-cdr ----
  pure def oracleIsPair(shape: int, payload: int): bool =
    if (shape == SHAPE_IDWRAP) false
    else isPairPayload(payload)

  // Effective outer marks pushed onto car/cdr by syntax-e:
  // Sealed syntax-quote blocks outer marks!
  pure def oraclePairMarks(shape: int, wmCode: int): List[int] =
    if (shape == SHAPE_WRAP_RAW or shape == SHAPE_WRAP_AST)
      revMarks(applyMarksOuter(wmList(wmCode), []))
    else []

  // Returns { ok, carV, cdrV, marks }
  pure def oracleStxPairE(shape: int, payload: int, wmCode: int): { ok: bool, carV: int, cdrV: int, marks: List[int] } =
    if (oracleIsPair(shape, payload))
      { ok: true, carV: carVal(payload), cdrV: cdrVal(payload), marks: oraclePairMarks(shape, wmCode) }
    else
      { ok: false, carV: SENTINEL_NOT_PAIR, cdrV: SENTINEL_NOT_PAIR, marks: [] }

  // Fast stx-pair-e with 1-hop AST peel + direct descriptor dispatch + canonical wm preservation
  pure def fastStxPairE(shape: int, payload: int, wmCode: int, bugBreakQuoteSeal: bool): { ok: bool, carV: int, cdrV: int, marks: List[int] } =
    if (shape == SHAPE_IDWRAP)
      { ok: false, carV: SENTINEL_NOT_PAIR, cdrV: SENTINEL_NOT_PAIR, marks: [] }
    else if (shape == SHAPE_WRAP_RAW or shape == SHAPE_WRAP_AST)
      if (isPairPayload(payload))
        // Canonical wm is already outermost-first: zero apply-marks-outer / reverse needed!
        { ok: true, carV: carVal(payload), cdrV: cdrVal(payload), marks: wmList(wmCode) }
      else
        { ok: false, carV: SENTINEL_NOT_PAIR, cdrV: SENTINEL_NOT_PAIR, marks: [] }
    else if (shape == SHAPE_WRAP_QUOTE)
      if (isPairPayload(payload))
        {
          ok: true,
          carV: carVal(payload),
          cdrV: cdrVal(payload),
          marks: if (bugBreakQuoteSeal) wmList(wmCode) else []
        }
      else
        { ok: false, carV: SENTINEL_NOT_PAIR, cdrV: SENTINEL_NOT_PAIR, marks: [] }
    else
      if (isPairPayload(payload))
        { ok: true, carV: carVal(payload), cdrV: cdrVal(payload), marks: [] }
      else
        { ok: false, carV: SENTINEL_NOT_PAIR, cdrV: SENTINEL_NOT_PAIR, marks: [] }

  // Fast stx-pair-car / stx-pair-cdr with sentinel
  pure def fastStxPairCar(shape: int, payload: int, wmCode: int, bugFalseSentinel: bool): { present: bool, valOut: int, marks: List[int] } = {
    val res = fastStxPairE(shape, payload, wmCode, false)
    val raw = if (res.ok) res.carV else (if (bugFalseSentinel) VAL_FALSE else SENTINEL_NOT_PAIR)
    val present = if (bugFalseSentinel) (raw != VAL_FALSE) else (raw != SENTINEL_NOT_PAIR)
    { present: present, valOut: raw, marks: if (present) res.marks else [] }
  }

  pure def fastStxPairCdr(shape: int, payload: int, wmCode: int): { present: bool, valOut: int, marks: List[int] } = {
    val res = fastStxPairE(shape, payload, wmCode, false)
    val raw = if (res.ok) res.cdrV else SENTINEL_NOT_PAIR
    { present: raw != SENTINEL_NOT_PAIR, valOut: raw, marks: if (res.ok) res.marks else [] }
  }

  // ---- 2. Oracle vs Fast stx-unwrap (source preservation under 1-hop AST peel) ----
  pure def oracleUnwrapSym(shape: int, wmCode: int): { src: int, marks: List[int] } =
    if (shape == SHAPE_WRAP_AST)
      // stx-unwrap-loop enters wrap (src=SRC_OUTER), then AST (overwrites src=SRC_INNER!)
      { src: SRC_INNER, marks: revMarks(applyMarksOuter(wmList(wmCode), [])) }
    else if (shape == SHAPE_WRAP_RAW)
      { src: SRC_OUTER, marks: revMarks(applyMarksOuter(wmList(wmCode), [])) }
    else if (shape == SHAPE_AST)
      { src: SRC_INNER, marks: [] }
    else
      { src: SRC_NONE, marks: [] }

  pure def fastUnwrapSym(shape: int, wmCode: int, bugUseOuterSrc: bool): { src: int, marks: List[int] } =
    if (shape == SHAPE_WRAP_AST)
      { src: if (bugUseOuterSrc) SRC_OUTER else SRC_INNER, marks: wmList(wmCode) }
    else if (shape == SHAPE_WRAP_RAW)
      { src: SRC_OUTER, marks: wmList(wmCode) }
    else if (shape == SHAPE_AST)
      { src: SRC_INNER, marks: [] }
    else
      { src: SRC_NONE, marks: [] }

  // ---- 3. Oracle vs Fast Mark-Peeled syntax-split-splice* ----
  // Elements are represented by (elemId * 10 + markFlag), where markFlag = 1 iff outer wm applies.
  // Outer list wrapped in SyntaxWrap(AST(...), wm) with rlen in {0, 1}.
  pure def oracleSplitElems(tailKind: int): { elems: List[int], tailRem: int } =
    if (tailKind == TAIL_NIL)
      // (1 2) under wm -> [11, 21], tail = NIL(0)
      { elems: [11, 21], tailRem: 0 }
    else if (tailKind == TAIL_IMPROPER)
      // (1 2 . 9) under wm -> [11, 21], tail = 91
      { elems: [11, 21], tailRem: 91 }
    else if (tailKind == TAIL_NESTED_AST)
      // (1 . AST((2 3))) under wm -> [11, 21, 31], tail = 0
      { elems: [11, 21, 31], tailRem: 0 }
    else if (tailKind == TAIL_QUOTE_PAIR)
      // (1 . SyntaxQuote((2 3))) under wm -> 1 gets wm, 2 and 3 are sealed (markFlag=0)!
      { elems: [11, 20, 30], tailRem: 0 }
    else
      // TAIL_CANCEL_WRAP: (1 . SyntaxWrap((2 3), wm)) under wm -> wm cancels on 2, 3!
      { elems: [11, 20, 30], tailRem: 0 }

  pure def applyRlen(elems: List[int], tailRem: int, rlen: int): { headList: List[int], tailList: List[int] } =
    if (rlen == 0)
      { headList: elems, tailList: [tailRem] }
    else if (length(elems) == 2)
      { headList: [elems[0]], tailList: [elems[1], tailRem] }
    else
      { headList: [elems[0], elems[1]], tailList: [elems[2], tailRem] }

  pure def oracleSplitSplice(tailKind: int, rlen: int): { headList: List[int], tailList: List[int] } = {
    val raw = oracleSplitElems(tailKind)
    applyRlen(raw.elems, raw.tailRem, rlen)
  }

  pure def revElems(xs: List[int]): List[int] =
    if (length(xs) <= 1) xs
    else if (length(xs) == 2) [xs[1], xs[0]]
    else [xs[2], xs[1], xs[0]]

  pure def fastSplitSplice(
    tailKind: int,
    rlen: int,
    bugStopOnNestedAst: bool,
    bugForgetCancel: bool,
    bugSkipReverse: bool
  ): { headList: List[int], tailList: List[int] } = {
    val elems =
      if (tailKind == TAIL_NIL) [11, 21]
      else if (tailKind == TAIL_IMPROPER) [11, 21]
      else if (tailKind == TAIL_NESTED_AST)
        if (bugStopOnNestedAst) [11] else [11, 21, 31]
      else if (tailKind == TAIL_QUOTE_PAIR) [11, 20, 30]
      else
        if (bugForgetCancel) [11, 21, 31] else [11, 20, 30]
    val tailRem =
      if (tailKind == TAIL_IMPROPER) 91
      else if (tailKind == TAIL_NESTED_AST and bugStopOnNestedAst) 22
      else 0
    val split = applyRlen(elems, tailRem, rlen)
    {
      headList: if (bugSkipReverse) revElems(split.headList) else split.headList,
      tailList: split.tailList
    }
  }

  // ---- 4. Fused syntax-case Cons Matching ----
  pure def oracleMatchCons(pat: int, shape: int, payload: int, wmCode: int): { matched: bool, hdBind: int, tlBind: int } = {
    val e = oracleStxPairE(shape, payload, wmCode)
    if (not(e.ok)) { matched: false, hdBind: -1, tlBind: -1 }
    else if (pat == PAT_ANY_ANY) { matched: true, hdBind: -1, tlBind: -1 }
    else if (pat == PAT_ANY_TL)  { matched: true, hdBind: -1, tlBind: e.cdrV }
    else if (pat == PAT_HD_ANY)  { matched: true, hdBind: e.carV, tlBind: -1 }
    else                         { matched: true, hdBind: e.carV, tlBind: e.cdrV }
  }

  pure def fastMatchCons(pat: int, shape: int, payload: int, wmCode: int, bugSkipSentinelCheck: bool): { matched: bool, hdBind: int, tlBind: int } =
    if (pat == PAT_ANY_ANY)
      if (oracleIsPair(shape, payload)) { matched: true, hdBind: -1, tlBind: -1 }
      else { matched: false, hdBind: -1, tlBind: -1 }
    else if (pat == PAT_ANY_TL) {
      val c = fastStxPairCdr(shape, payload, wmCode)
      if (bugSkipSentinelCheck or c.present) { matched: true, hdBind: -1, tlBind: c.valOut }
      else { matched: false, hdBind: -1, tlBind: -1 }
    } else if (pat == PAT_HD_ANY) {
      val c = fastStxPairCar(shape, payload, wmCode, false)
      if (c.present) { matched: true, hdBind: c.valOut, tlBind: -1 }
      else { matched: false, hdBind: -1, tlBind: -1 }
    } else {
      val e = fastStxPairE(shape, payload, wmCode, false)
      if (e.ok) { matched: true, hdBind: e.carV, tlBind: e.cdrV }
      else { matched: false, hdBind: -1, tlBind: -1 }
    }

  // ---- 5. Single-Mark AST Peel Resolution ----
  // hasSubst: whether mark has a substitution entry for sym in ctx
  // Oracle checks mark.subst first (returns 101 if found), else falls back to mark.ctx (returns 202).
  pure def oracleResolveSingleMark(hasSubst: bool): int =
    if (hasSubst) 101 else 202

  pure def fastResolveSingleMark(hasSubst: bool, bugSkipSubst: bool): int =
    if (not(bugSkipSubst) and hasSubst) 101 else 202

  // ---- 6. Single-Pass %%app-dotted Fast Path ----
  // Returns 1 = direct (%%app . tail), 2 = dotted expansion, 0 = reject improper list
  pure def oracleAppDotted(isDotted: bool, isProperList: bool): int =
    if (not(isProperList)) 0
    else if (isDotted) 2
    else 1

  pure def fastAppDotted(isDotted: bool, isProperList: bool, bugSkipProperCheck: bool): int =
    if (not(isDotted) and (bugSkipProperCheck or isProperList)) 1
    else oracleAppDotted(isDotted, isProperList)

  // ---- 7. core-quote-form Equivalence ----
  // marksDepth in {0, 1, 2}: marks = [], [M1], [M1, M2]
  pure def depthMarks(d: int): List[int] =
    if (d == 0) [] else if (d == 1) [M1] else [M1, M2]

  pure def oracleQuoteFormMarks(d: int): List[int] =
    revMarks(depthMarks(d))

  pure def fastQuoteFormMarks(d: int, bugSkipReverseDepth2: bool): List[int] = {
    val ms = depthMarks(d)
    if (length(ms) <= 1) ms
    else if (bugSkipReverseDepth2) ms
    else revMarks(ms)
  }

  // ---- State Machine ----
  // Factor independent operation families as orthogonal transitions (`any { ... }`)
  // so TLC exhaustively verifies every single input combination across multi-step
  // interleavings with zero queue remaining, while retaining 10 sticky fault flags
  // for 10/10 red-team mutant isolation.
  var lastOp: int
  var lastArg: int

  // Sticky fault flags for red-team mutant isolation
  var faultPairE: bool
  var faultAstPeel: bool
  var faultUnwrapSrc: bool
  var faultSentinel: bool
  var faultSplitSplice: bool
  var faultVarSpliceOrder: bool
  var faultConsMatch: bool
  var faultResolveAst: bool
  var faultAppDotted: bool
  var faultQuoteForm: bool

  action init: bool = all {
    lastOp' = 0,
    lastArg' = 0,
    faultPairE' = false,
    faultAstPeel' = false,
    faultUnwrapSrc' = false,
    faultSentinel' = false,
    faultSplitSplice' = false,
    faultVarSpliceOrder' = false,
    faultConsMatch' = false,
    faultResolveAst' = false,
    faultAppDotted' = false,
    faultQuoteForm' = false,
  }

  action stepPairOps(bugBreakQuoteSeal: bool, bugFalseSentinel: bool): bool = {
    nondet shape = oneOf(Set(SHAPE_RAW, SHAPE_AST, SHAPE_WRAP_RAW, SHAPE_WRAP_AST, SHAPE_WRAP_QUOTE, SHAPE_QUOTE, SHAPE_IDWRAP))
    nondet payload = oneOf(Set(PAYLOAD_PAIR_SYM_SYM, PAYLOAD_PAIR_FALSE, PAYLOAD_SYM, PAYLOAD_DATUM, PAYLOAD_NIL))
    nondet wmCode = oneOf(Set(1, 2))
    val oPair = oracleStxPairE(shape, payload, wmCode)
    val fPair = fastStxPairE(shape, payload, wmCode, bugBreakQuoteSeal)
    val oCarPresent = oPair.ok
    val fCar = fastStxPairCar(shape, payload, wmCode, bugFalseSentinel)
    all {
      lastOp' = 1,
      lastArg' = shape * 100 + payload * 10 + wmCode,
      faultPairE' = (faultPairE or (oPair != fPair)),
      faultAstPeel' = (faultAstPeel or ((shape == SHAPE_WRAP_AST or shape == SHAPE_WRAP_QUOTE) and (oPair.marks != fPair.marks))),
      faultUnwrapSrc' = faultUnwrapSrc,
      faultSentinel' = (faultSentinel or (fCar.present != oCarPresent) or (oCarPresent and fCar.valOut != oPair.carV)),
      faultSplitSplice' = faultSplitSplice,
      faultVarSpliceOrder' = faultVarSpliceOrder,
      faultConsMatch' = faultConsMatch,
      faultResolveAst' = faultResolveAst,
      faultAppDotted' = faultAppDotted,
      faultQuoteForm' = faultQuoteForm,
    }
  }

  action stepUnwrapOp(bugUseOuterSrc: bool): bool = {
    nondet shape = oneOf(Set(SHAPE_RAW, SHAPE_AST, SHAPE_WRAP_RAW, SHAPE_WRAP_AST))
    nondet wmCode = oneOf(Set(1, 2))
    val oUnwrap = oracleUnwrapSym(shape, wmCode)
    val fUnwrap = fastUnwrapSym(shape, wmCode, bugUseOuterSrc)
    all {
      lastOp' = 2,
      lastArg' = shape * 10 + wmCode,
      faultPairE' = faultPairE,
      faultAstPeel' = faultAstPeel,
      faultUnwrapSrc' = (faultUnwrapSrc or (oUnwrap != fUnwrap)),
      faultSentinel' = faultSentinel,
      faultSplitSplice' = faultSplitSplice,
      faultVarSpliceOrder' = faultVarSpliceOrder,
      faultConsMatch' = faultConsMatch,
      faultResolveAst' = faultResolveAst,
      faultAppDotted' = faultAppDotted,
      faultQuoteForm' = faultQuoteForm,
    }
  }

  action stepSplitSpliceOp(bugStopOnNestedAst: bool, bugForgetCancel: bool, bugSkipReverse: bool): bool = {
    nondet tailKind = oneOf(Set(TAIL_NIL, TAIL_IMPROPER, TAIL_NESTED_AST, TAIL_QUOTE_PAIR, TAIL_CANCEL_WRAP))
    nondet rlen = oneOf(Set(0, 1))
    val oSplice = oracleSplitSplice(tailKind, rlen)
    val fSplice = fastSplitSplice(tailKind, rlen, bugStopOnNestedAst, bugForgetCancel, bugSkipReverse)
    all {
      lastOp' = 3,
      lastArg' = tailKind * 10 + rlen,
      faultPairE' = faultPairE,
      faultAstPeel' = faultAstPeel,
      faultUnwrapSrc' = faultUnwrapSrc,
      faultSentinel' = faultSentinel,
      faultSplitSplice' = (faultSplitSplice or (oSplice.tailList != fSplice.tailList) or (oSplice.headList != fSplice.headList)),
      faultVarSpliceOrder' = (faultVarSpliceOrder or (oSplice.headList != fSplice.headList)),
      faultConsMatch' = faultConsMatch,
      faultResolveAst' = faultResolveAst,
      faultAppDotted' = faultAppDotted,
      faultQuoteForm' = faultQuoteForm,
    }
  }

  action stepConsMatchOp(bugSkipSentinelCheck: bool): bool = {
    nondet pat = oneOf(Set(PAT_ANY_ANY, PAT_ANY_TL, PAT_HD_ANY, PAT_HD_TL))
    nondet shape = oneOf(Set(SHAPE_RAW, SHAPE_AST, SHAPE_WRAP_RAW, SHAPE_WRAP_AST, SHAPE_WRAP_QUOTE, SHAPE_QUOTE, SHAPE_IDWRAP))
    nondet payload = oneOf(Set(PAYLOAD_PAIR_SYM_SYM, PAYLOAD_PAIR_FALSE, PAYLOAD_SYM, PAYLOAD_NIL))
    nondet wmCode = oneOf(Set(1, 2))
    val oCons = oracleMatchCons(pat, shape, payload, wmCode)
    val fCons = fastMatchCons(pat, shape, payload, wmCode, bugSkipSentinelCheck)
    all {
      lastOp' = 4,
      lastArg' = pat * 1000 + shape * 100 + payload * 10 + wmCode,
      faultPairE' = faultPairE,
      faultAstPeel' = faultAstPeel,
      faultUnwrapSrc' = faultUnwrapSrc,
      faultSentinel' = faultSentinel,
      faultSplitSplice' = faultSplitSplice,
      faultVarSpliceOrder' = faultVarSpliceOrder,
      faultConsMatch' = (faultConsMatch or (oCons != fCons)),
      faultResolveAst' = faultResolveAst,
      faultAppDotted' = faultAppDotted,
      faultQuoteForm' = faultQuoteForm,
    }
  }

  action stepResolveOp(bugSkipSubst: bool): bool = {
    nondet hasSubst = oneOf(Set(false, true))
    val oRes = oracleResolveSingleMark(hasSubst)
    val fRes = fastResolveSingleMark(hasSubst, bugSkipSubst)
    all {
      lastOp' = 5,
      lastArg' = if (hasSubst) 1 else 0,
      faultPairE' = faultPairE,
      faultAstPeel' = faultAstPeel,
      faultUnwrapSrc' = faultUnwrapSrc,
      faultSentinel' = faultSentinel,
      faultSplitSplice' = faultSplitSplice,
      faultVarSpliceOrder' = faultVarSpliceOrder,
      faultConsMatch' = faultConsMatch,
      faultResolveAst' = (faultResolveAst or (oRes != fRes)),
      faultAppDotted' = faultAppDotted,
      faultQuoteForm' = faultQuoteForm,
    }
  }

  action stepAppDottedOp(bugSkipProperCheck: bool): bool = {
    nondet isDotted = oneOf(Set(false, true))
    nondet isProper = oneOf(Set(false, true))
    val oApp = oracleAppDotted(isDotted, isProper)
    val fApp = fastAppDotted(isDotted, isProper, bugSkipProperCheck)
    all {
      lastOp' = 6,
      lastArg' = (if (isDotted) 2 else 0) + (if (isProper) 1 else 0),
      faultPairE' = faultPairE,
      faultAstPeel' = faultAstPeel,
      faultUnwrapSrc' = faultUnwrapSrc,
      faultSentinel' = faultSentinel,
      faultSplitSplice' = faultSplitSplice,
      faultVarSpliceOrder' = faultVarSpliceOrder,
      faultConsMatch' = faultConsMatch,
      faultResolveAst' = faultResolveAst,
      faultAppDotted' = (faultAppDotted or (oApp != fApp)),
      faultQuoteForm' = faultQuoteForm,
    }
  }

  action stepQuoteFormOp(bugSkipReverseDepth2: bool): bool = {
    nondet marksDepth = oneOf(Set(0, 1, 2))
    val oQf = oracleQuoteFormMarks(marksDepth)
    val fQf = fastQuoteFormMarks(marksDepth, bugSkipReverseDepth2)
    all {
      lastOp' = 7,
      lastArg' = marksDepth,
      faultPairE' = faultPairE,
      faultAstPeel' = faultAstPeel,
      faultUnwrapSrc' = faultUnwrapSrc,
      faultSentinel' = faultSentinel,
      faultSplitSplice' = faultSplitSplice,
      faultVarSpliceOrder' = faultVarSpliceOrder,
      faultConsMatch' = faultConsMatch,
      faultResolveAst' = faultResolveAst,
      faultAppDotted' = faultAppDotted,
      faultQuoteForm' = (faultQuoteForm or (oQf != fQf)),
    }
  }

  action checkStep(
    bugBreakQuoteSeal: bool,
    bugUseOuterSrc: bool,
    bugFalseSentinel: bool,
    bugStopOnNestedAst: bool,
    bugForgetCancel: bool,
    bugSkipReverse: bool,
    bugSkipSentinelCheck: bool,
    bugSkipSubst: bool,
    bugSkipProperCheck: bool,
    bugSkipReverseDepth2: bool
  ): bool = any {
    stepPairOps(bugBreakQuoteSeal, bugFalseSentinel),
    stepUnwrapOp(bugUseOuterSrc),
    stepSplitSpliceOp(bugStopOnNestedAst, bugForgetCancel, bugSkipReverse),
    stepConsMatchOp(bugSkipSentinelCheck),
    stepResolveOp(bugSkipSubst),
    stepAppDottedOp(bugSkipProperCheck),
    stepQuoteFormOp(bugSkipReverseDepth2),
  }

  // ---- Production Step (all bugs disabled) ----
  action step: bool =
    checkStep(false, false, false, false, false, false, false, false, false, false)

  // ---- 10 Red-Team Mutant Steps ----
  action step_m1: bool = checkStep(true,  false, false, false, false, false, false, false, false, false)
  action step_m2: bool = checkStep(false, true,  false, false, false, false, false, false, false, false)
  action step_m3: bool = checkStep(false, false, true,  false, false, false, false, false, false, false)
  action step_m4: bool = checkStep(false, false, false, true,  false, false, false, false, false, false)
  action step_m5: bool = checkStep(false, false, false, false, true,  false, false, false, false, false)
  action step_m6: bool = checkStep(false, false, false, false, false, true,  false, false, false, false)
  action step_m7: bool = checkStep(false, false, false, false, false, false, true,  false, false, false)
  action step_m8: bool = checkStep(false, false, false, false, false, false, false, true,  false, false)
  action step_m9: bool = checkStep(false, false, false, false, false, false, false, false, true,  false)
  action step_m10: bool = checkStep(false, false, false, false, false, false, false, false, false, true)

  // ---- 10 Formal Invariants ----
  val inv_FusedStxPairEMatchesOracle: bool = not(faultPairE)
  val inv_SingleHopAstPeelPreservesMarksAndSealing: bool = not(faultAstPeel)
  val inv_UnwrapAstPeelPreservesInnerSource: bool = not(faultUnwrapSrc)
  val inv_SentinelDistinguishesFalseCarCdr: bool = not(faultSentinel)
  val inv_MarkPeeledSplitSpliceMatchesOracle: bool = not(faultSplitSplice)
  val inv_DirectVarSpliceMatchesLoopOracle: bool = not(faultVarSpliceOrder)
  val inv_FusedSyntaxCasePatternEquivalence: bool = not(faultConsMatch)
  val inv_SingleMarkAstResolveEquivalence: bool = not(faultResolveAst)
  val inv_FastAppDottedHygieneAndImproperReject: bool = not(faultAppDotted)
  val inv_CoreQuoteFormMatchesDoubleQuoteSyntax: bool = not(faultQuoteForm)

  val allInvariants: bool = all {
    inv_FusedStxPairEMatchesOracle,
    inv_SingleHopAstPeelPreservesMarksAndSealing,
    inv_UnwrapAstPeelPreservesInnerSource,
    inv_SentinelDistinguishesFalseCarCdr,
    inv_MarkPeeledSplitSpliceMatchesOracle,
    inv_DirectVarSpliceMatchesLoopOracle,
    inv_FusedSyntaxCasePatternEquivalence,
    inv_SingleMarkAstResolveEquivalence,
    inv_FastAppDottedHygieneAndImproperReject,
    inv_CoreQuoteFormMatchesDoubleQuoteSyntax,
  }
}
