// Model 57: Frozen-Origin Phi-Context, Nested Source Submodule Classification,
// Direct-Mapped Negative Eligibility Sentinel, and Direct Identifier-Wrap Mark Folding
//
// Models the Milestone 10 expander optimizations and their concurrency/coherence
// invariants across 2 threads (`T0`, `T1`), a colliding direct-mapped cache bucket
// (maximally adversarial for positive-vs-negative collisions), compiled `.ssi`
// Pass 1/2 -> Pass 3 lifecycle, nested source submodules, and `identifier-wrap`
// mark-folding algebra:
//
//   1. Frozen-origin `phi-context` (`mut-ver = -1`) propagated at `core-context-shift-up/down`
//      from `prelude-context`, compiled non-source `module-context`, and frozen-origin `phi-context`:
//      allows `P_up` (`lazy = #f`) and finalized `.ssi` `C_up` (`lazy = #f` or `'frozen`) to
//      satisfy `core-context-chain-frozen?`, while any `core-context-put!` on a `mut-ver = -1`
//      `phi-context` bumps the global invalidation epoch.
//   2. Nested source submodule `core-source-path?` classification: `(Sub "/.../a.ss")` and
//      interactive symbol paths classify `src-mod? = #t` (`mut-ver >= 0`, zero global epoch bump
//      on `core-context-put!`, never frozen-origin on `Sub.up`).
//   3. Direct-mapped negative eligibility sentinel `#(ctx #f #f 'custom 'custom 'custom)` in
//      `dm-vec` for permanently non-eligible contexts (never installed when `'mutable` appears
//      anywhere in the chain, never evicts a positive `dm-vec` entry, never enters `chain-cmap`,
//      cleared on epoch reset).
//   4. Direct `identifier-wrap` mark folding in `stx-apply-mark` and `stx-wrap-outer-list`
//      (handling empty `inner = []`, multi-mark composition, and adjacent cancellation) matching
//      the `stx-unwrap` oracle with zero nested `syntax-wrap`.

module frozen_origin_phi_context_negative_dm_sentinel_and_idwrap_fold {

  // Context identifiers:
  //   0 = R     (root-context, immutable)
  //   1 = P_up  (phi-context shifted from empty prelude P, mutVer=-1, lazy=none, super=R)
  //   2 = C_up  (phi-context shifted from compiled .ssi C, mutVer=-1, lazy: mutable -> none|frozen, super=P_up)
  //   3 = S     (open .ss source module-context, srcMod=true, mutVer>=0, super=R)
  //   4 = Sub   (nested source submodule in S, path='(Sub "a.ss"), srcMod=true, mutVer>=0, super=S)
  //   5 = T     (plain mutable top-context, permanently non-eligible, super=R)
  val CTX_R: int = 0
  val CTX_P_UP: int = 1
  val CTX_C_UP: int = 2
  val CTX_S: int = 3
  val CTX_SUB: int = 4
  val CTX_T: int = 5

  val ALL_CTXS: Set[int] = Set(0, 1, 2, 3, 4, 5)
  val CACHED_CTXS: Set[int] = Set(1, 2, 3)
  val THREADS: Set[int] = Set(0, 1)

  // Lazy descriptor state
  val LAZY_NONE: int = 0
  val LAZY_MUTABLE: int = 1
  val LAZY_FROZEN: int = 2

  // Binding values (0 = unbound, 1..2 = distinct bindings)
  val VAL_UNBOUND: int = 0
  val VAL_A: int = 1
  val VAL_B: int = 2

  // Cache entry kinds in dmSlot / cmap
  val ENTRY_EMPTY: int = 0
  val ENTRY_POS_FROZEN: int = 1
  val ENTRY_POS_VERSIONED: int = 2
  val ENTRY_NEG_SENTINEL: int = 3

  // Hook modes
  val HOOK_UNCOMPUTED: int = 0
  val HOOK_DIRECT: int = 1
  val HOOK_FALLBACK: int = 2

  // Mark algebra values
  val M1: int = 1
  val M2: int = 2

  type DmEntry = {
    kind: int,
    ctx: int,
    valCached: int, // -1 = absent, 0..2 = binding/unbound
    ver: int,       // -1 for frozen / neg sentinel, >=0 for versioned
    hookMode: int
  }

  type ThreadCache = {
    epoch: int,
    cmap: int -> DmEntry,
    dmSlot: DmEntry // single shared colliding bucket across all contexts
  }

  pure val EMPTY_ENTRY: DmEntry = {
    kind: ENTRY_EMPTY,
    ctx: -1,
    valCached: -1,
    ver: -1,
    hookMode: HOOK_UNCOMPUTED
  }

  pure val EMPTY_CMAP: int -> DmEntry =
    CACHED_CTXS.mapBy(_ => EMPTY_ENTRY)

  // State variables
  var globalEpoch: int
  var ctxBind: int -> int
  var cupLazy: int              // LAZY_MUTABLE -> LAZY_NONE | LAZY_FROZEN (Pass 3)
  var ctxMutVer: int -> int     // -1 for P_up, C_up; >=0 for S, Sub
  var subSrcMod: bool
  var caches: int -> ThreadCache

  // Observation & audit flags
  var lastResolveOk: bool
  var lastHookOk: bool
  var ssiPass3Done: bool
  var negEvictedPos: bool
  var negEnteredCmap: bool
  var ssiCachedEarly: bool
  var ssiNegCachedEarly: bool
  var subBumpedEpoch: bool
  var frozenPhiPutSkippedEpoch: bool
  var idWrapFoldOk: bool
  var idWrapNestedWrap: bool

  // Non-recursive oracle resolution walking live tables
  pure def oracleResolve(ctx: int, binds: int -> int): int =
    val bR = binds.get(CTX_R)
    val bPup = if (binds.get(CTX_P_UP) != VAL_UNBOUND) binds.get(CTX_P_UP) else bR
    val bS = if (binds.get(CTX_S) != VAL_UNBOUND) binds.get(CTX_S) else bR
    if (ctx == CTX_R) bR
    else if (ctx == CTX_P_UP) bPup
    else if (ctx == CTX_C_UP)
      if (binds.get(CTX_C_UP) != VAL_UNBOUND) binds.get(CTX_C_UP) else bPup
    else if (ctx == CTX_S) bS
    else if (ctx == CTX_SUB)
      if (binds.get(CTX_SUB) != VAL_UNBOUND) binds.get(CTX_SUB) else bS
    else // CTX_T
      if (binds.get(CTX_T) != VAL_UNBOUND) binds.get(CTX_T) else bR

  // Chain status: 0 = 'open, 1 = 'mutable, 2 = 'frozen
  val STATUS_OPEN: int = 0
  val STATUS_MUTABLE: int = 1
  val STATUS_FROZEN: int = 2

  pure def chainStatus(ctx: int, clazy: int, mutVers: int -> int): int =
    val stPup = if (mutVers.get(CTX_P_UP) == -1) STATUS_FROZEN else STATUS_OPEN
    if (ctx == CTX_R) STATUS_FROZEN
    else if (ctx == CTX_P_UP) stPup
    else if (ctx == CTX_C_UP)
      if (mutVers.get(CTX_C_UP) == -1)
        if (clazy == LAZY_MUTABLE) STATUS_MUTABLE else stPup
      else if (clazy == LAZY_FROZEN) stPup
      else if (clazy == LAZY_MUTABLE) STATUS_MUTABLE
      else STATUS_OPEN
    else STATUS_OPEN

  pure def isFrozenCand(ctx: int, clazy: int, mutVers: int -> int): bool =
    (ctx == CTX_P_UP or ctx == CTX_C_UP) and
    chainStatus(ctx, clazy, mutVers) == STATUS_FROZEN

  pure def isVersionedCand(ctx: int): bool =
    ctx == CTX_S

  pure def hasMutableInChain(ctx: int, clazy: int): bool =
    ctx == CTX_C_UP and clazy == LAZY_MUTABLE

  // Identifier-wrap mark-folding algebra
  pure def applyMarkList(m: int, ms: List[int]): List[int] =
    if (ms.length() > 0 and ms[0] == m) ms.slice(1, ms.length())
    else [m].concat(ms)

  pure def applyMarksOuterAcc(outer: List[int], acc: List[int]): List[int] =
    outer.foldl(acc, (a, m) => applyMarkList(m, a))

  pure def oracleFoldIdWrap(outer: List[int], inner: List[int]): List[int] =
    applyMarksOuterAcc(outer, []).foldl(inner, (acc, m) => applyMarkList(m, acc))

  pure def directFoldIdWrap(outer: List[int], inner: List[int]): List[int] =
    if (outer.length() == 0) inner
    else if (outer.length() == 1) applyMarkList(outer[0], inner)
    else applyMarkList(outer[0], applyMarkList(outer[1], inner))

  pure def buggyFoldIdWrapEmptyInner(outer: List[int], inner: List[int]): List[int] =
    val badInit = if (inner.length() > 0) inner else [0]
    if (outer.length() == 0) badInit
    else if (outer.length() == 1) applyMarkList(outer[0], badInit)
    else applyMarkList(outer[0], applyMarkList(outer[1], badInit))

  pure def noAdjDups(ms: List[int]): bool =
    if (ms.length() <= 1) true
    else if (ms.length() == 2) ms[0] != ms[1]
    else if (ms.length() == 3) ms[0] != ms[1] and ms[1] != ms[2]
    else ms[0] != ms[1] and ms[1] != ms[2] and ms[2] != ms[3]

  pure def prepareCache(tc: ThreadCache, liveEp: int): ThreadCache =
    if (tc.epoch == liveEp) tc
    else { epoch: liveEp, cmap: EMPTY_CMAP, dmSlot: EMPTY_ENTRY }

  action init = all {
    globalEpoch' = 0,
    ctxBind' = ALL_CTXS.mapBy(c =>
      if (c == CTX_R) VAL_A
      else if (c == CTX_P_UP) VAL_B
      else VAL_UNBOUND
    ),
    cupLazy' = LAZY_MUTABLE,
    ctxMutVer' = ALL_CTXS.mapBy(c =>
      if (c == CTX_P_UP or c == CTX_C_UP) -1
      else 0
    ),
    subSrcMod' = true,
    caches' = THREADS.mapBy(_ => { epoch: 0, cmap: EMPTY_CMAP, dmSlot: EMPTY_ENTRY }),
    lastResolveOk' = true,
    lastHookOk' = true,
    ssiPass3Done' = false,
    negEvictedPos' = false,
    negEnteredCmap' = false,
    ssiCachedEarly' = false,
    ssiNegCachedEarly' = false,
    subBumpedEpoch' = false,
    frozenPhiPutSkippedEpoch' = false,
    idWrapFoldOk' = true,
    idWrapNestedWrap' = false
  }

  // Action 1: SSI Pass 3 finalizes C_up (mutable -> none or frozen) with ZERO epoch bump
  action ssiPass3Finalize(newLazy: int): bool = all {
    not(ssiPass3Done),
    cupLazy' = newLazy,
    ssiPass3Done' = true,
    globalEpoch' = globalEpoch,
    ctxBind' = ctxBind,
    ctxMutVer' = ctxMutVer,
    subSrcMod' = subSrcMod,
    caches' = caches,
    lastResolveOk' = lastResolveOk,
    lastHookOk' = lastHookOk,
    negEvictedPos' = negEvictedPos,
    negEnteredCmap' = negEnteredCmap,
    ssiCachedEarly' = ssiCachedEarly,
    ssiNegCachedEarly' = ssiNegCachedEarly,
    subBumpedEpoch' = subBumpedEpoch,
    frozenPhiPutSkippedEpoch' = frozenPhiPutSkippedEpoch,
    idWrapFoldOk' = idWrapFoldOk,
    idWrapNestedWrap' = idWrapNestedWrap
  }

  // Action 2: SSI Pass 1/2 init-put on unpublished C_up (zero epoch bump)
  action ssiInitPut(v: int): bool = all {
    not(ssiPass3Done),
    ctxBind.get(CTX_C_UP) == VAL_UNBOUND,
    ctxBind' = ctxBind.set(CTX_C_UP, v),
    globalEpoch' = globalEpoch,
    cupLazy' = cupLazy,
    ctxMutVer' = ctxMutVer,
    subSrcMod' = subSrcMod,
    caches' = caches,
    lastResolveOk' = lastResolveOk,
    lastHookOk' = lastHookOk,
    ssiPass3Done' = ssiPass3Done,
    negEvictedPos' = negEvictedPos,
    negEnteredCmap' = negEnteredCmap,
    ssiCachedEarly' = ssiCachedEarly,
    ssiNegCachedEarly' = ssiNegCachedEarly,
    subBumpedEpoch' = subBumpedEpoch,
    frozenPhiPutSkippedEpoch' = frozenPhiPutSkippedEpoch,
    idWrapFoldOk' = idWrapFoldOk,
    idWrapNestedWrap' = idWrapNestedWrap
  }

  // Action 3: Thread `tid` resolves symbol in `ctx` using M10 whole-chain + negative sentinel
  action threadResolve(tid: int, ctx: int, allowNegOnMutable: bool, negOverwritesPos: bool, negEntersCmap: bool): bool = all {
    val tc0 = prepareCache(caches.get(tid), globalEpoch)
    val dmOld = tc0.dmSlot
    val oracle = oracleResolve(ctx, ctxBind)
    val dmHit = dmOld.kind != ENTRY_EMPTY and dmOld.ctx == ctx
    val entryFromDmOrCmap =
      if (dmHit)
        if (dmOld.kind == ENTRY_POS_VERSIONED and dmOld.ver != ctxMutVer.get(ctx))
          { kind: ENTRY_POS_VERSIONED, ctx: ctx, valCached: oracle, ver: ctxMutVer.get(ctx), hookMode: HOOK_UNCOMPUTED }
        else dmOld
      else if (CACHED_CTXS.contains(ctx))
        val prev = tc0.cmap.get(ctx)
        if (prev.kind != ENTRY_EMPTY)
          if (prev.kind == ENTRY_POS_VERSIONED and prev.ver != ctxMutVer.get(ctx))
            { kind: ENTRY_POS_VERSIONED, ctx: ctx, valCached: oracle, ver: ctxMutVer.get(ctx), hookMode: HOOK_UNCOMPUTED }
          else prev
        else EMPTY_ENTRY
      else EMPTY_ENTRY
    val resAndCache =
      if (entryFromDmOrCmap.kind == ENTRY_POS_FROZEN or entryFromDmOrCmap.kind == ENTRY_POS_VERSIONED)
        val effVal = if (entryFromDmOrCmap.valCached != -1) entryFromDmOrCmap.valCached else oracle
        val updEntry = { ...entryFromDmOrCmap, valCached: effVal }
        val tc1 = {
          epoch: tc0.epoch,
          cmap: tc0.cmap.set(ctx, updEntry),
          dmSlot: updEntry
        }
        { res: effVal, tc: tc1, evPos: false, negCmap: false, earlyPos: false, earlyNeg: false }
      else if (entryFromDmOrCmap.kind == ENTRY_NEG_SENTINEL)
        // Negative sentinel hit: bypass dm-find-entry and chain-status, live direct probe!
        { res: oracle, tc: tc0, evPos: false, negCmap: false, earlyPos: false, earlyNeg: false }
      else
        if (isFrozenCand(ctx, cupLazy, ctxMutVer))
          val ne = { kind: ENTRY_POS_FROZEN, ctx: ctx, valCached: oracle, ver: -1, hookMode: HOOK_UNCOMPUTED }
          val tc1 = { epoch: tc0.epoch, cmap: tc0.cmap.set(ctx, ne), dmSlot: ne }
          val early = ctx == CTX_C_UP and cupLazy == LAZY_MUTABLE
          { res: oracle, tc: tc1, evPos: false, negCmap: false, earlyPos: early, earlyNeg: false }
        else if (isVersionedCand(ctx))
          val ne = { kind: ENTRY_POS_VERSIONED, ctx: ctx, valCached: oracle, ver: ctxMutVer.get(ctx), hookMode: HOOK_UNCOMPUTED }
          val tc1 = { epoch: tc0.epoch, cmap: tc0.cmap.set(ctx, ne), dmSlot: ne }
          { res: oracle, tc: tc1, evPos: false, negCmap: false, earlyPos: false, earlyNeg: false }
        else
          val mutChain = hasMutableInChain(ctx, cupLazy)
          val canInstallNeg = allowNegOnMutable or not(mutChain)
          val slotHasPos = dmOld.kind == ENTRY_POS_FROZEN or dmOld.kind == ENTRY_POS_VERSIONED
          val willWriteDm = canInstallNeg and (negOverwritesPos or not(slotHasPos))
          val negE = { kind: ENTRY_NEG_SENTINEL, ctx: ctx, valCached: -1, ver: -1, hookMode: HOOK_FALLBACK }
          val nextDm = if (willWriteDm) negE else tc0.dmSlot
          val tc1 = { epoch: tc0.epoch, cmap: tc0.cmap, dmSlot: nextDm }
          val didEvPos = willWriteDm and slotHasPos
          val didEarlyNeg = willWriteDm and mutChain
          { res: oracle, tc: tc1, evPos: didEvPos, negCmap: (canInstallNeg and negEntersCmap), earlyPos: false, earlyNeg: didEarlyNeg }
    all {
      caches' = caches.set(tid, resAndCache.tc),
      lastResolveOk' = (lastResolveOk and (resAndCache.res == oracle)),
      lastHookOk' = (lastHookOk and
        (if (resAndCache.tc.dmSlot.ctx == ctx and resAndCache.tc.dmSlot.kind == ENTRY_NEG_SENTINEL)
          resAndCache.tc.dmSlot.hookMode == HOOK_FALLBACK
         else true)),
      negEvictedPos' = (negEvictedPos or resAndCache.evPos),
      negEnteredCmap' = (negEnteredCmap or resAndCache.negCmap),
      ssiCachedEarly' = (ssiCachedEarly or resAndCache.earlyPos),
      ssiNegCachedEarly' = (ssiNegCachedEarly or resAndCache.earlyNeg),
      globalEpoch' = globalEpoch,
      ctxBind' = ctxBind,
      cupLazy' = cupLazy,
      ctxMutVer' = ctxMutVer,
      subSrcMod' = subSrcMod,
      ssiPass3Done' = ssiPass3Done,
      subBumpedEpoch' = subBumpedEpoch,
      frozenPhiPutSkippedEpoch' = frozenPhiPutSkippedEpoch,
      idWrapFoldOk' = idWrapFoldOk,
      idWrapNestedWrap' = idWrapNestedWrap
    }
  }

  // Action 4: core-context-put! on open source module S, nested Sub, or T
  action putOpenOrSub(tid: int, targetCtx: int, v: int, buggySubBump: bool): bool = all {
    targetCtx == CTX_S or targetCtx == CTX_SUB or targetCtx == CTX_T,
    ctxBind.get(targetCtx) == VAL_UNBOUND,
    val prevVer = ctxMutVer.get(targetCtx)
    val nextVer = prevVer + 1
    val doBump = (targetCtx == CTX_SUB and (not(subSrcMod) or buggySubBump))
    val nextEp = if (doBump) globalEpoch + 1 else globalEpoch
    val tc0 = caches.get(tid)
    val dmE = tc0.dmSlot
    val updDm =
      if (dmE.ctx == targetCtx and dmE.kind == ENTRY_POS_VERSIONED and dmE.ver == prevVer)
        { ...dmE, valCached: v, ver: nextVer, hookMode: HOOK_UNCOMPUTED }
      else tc0.dmSlot
    val updCmap =
      if (CACHED_CTXS.contains(targetCtx))
        val cmE = tc0.cmap.get(targetCtx)
        if (cmE.ctx == targetCtx and cmE.kind == ENTRY_POS_VERSIONED and cmE.ver == prevVer)
          tc0.cmap.set(targetCtx, { ...cmE, valCached: v, ver: nextVer, hookMode: HOOK_UNCOMPUTED })
        else tc0.cmap
      else tc0.cmap
    all {
      ctxBind' = ctxBind.set(targetCtx, v),
      ctxMutVer' = if (targetCtx == CTX_T) ctxMutVer else ctxMutVer.set(targetCtx, nextVer),
      globalEpoch' = nextEp,
      caches' = caches.set(tid, { epoch: tc0.epoch, cmap: updCmap, dmSlot: updDm }),
      subBumpedEpoch' = (subBumpedEpoch or (targetCtx == CTX_SUB and doBump)),
      cupLazy' = cupLazy,
      subSrcMod' = subSrcMod,
      lastResolveOk' = lastResolveOk,
      lastHookOk' = lastHookOk,
      ssiPass3Done' = ssiPass3Done,
      negEvictedPos' = negEvictedPos,
      negEnteredCmap' = negEnteredCmap,
      ssiCachedEarly' = ssiCachedEarly,
      ssiNegCachedEarly' = ssiNegCachedEarly,
      frozenPhiPutSkippedEpoch' = frozenPhiPutSkippedEpoch,
      idWrapFoldOk' = idWrapFoldOk,
      idWrapNestedWrap' = idWrapNestedWrap
    }
  }

  // Action 5: core-context-put! on frozen-origin phi-context (P_up or finalized C_up, mutVer == -1)
  action putFrozenOriginPhi(targetCtx: int, v: int, skipEpochBump: bool): bool = all {
    globalEpoch < 1,
    targetCtx == CTX_P_UP or (targetCtx == CTX_C_UP and ssiPass3Done),
    ctxBind.get(targetCtx) != v,
    val nextEp = if (skipEpochBump) globalEpoch else globalEpoch + 1
    all {
      ctxBind' = ctxBind.set(targetCtx, v),
      globalEpoch' = nextEp,
      frozenPhiPutSkippedEpoch' = (frozenPhiPutSkippedEpoch or skipEpochBump),
      cupLazy' = cupLazy,
      ctxMutVer' = ctxMutVer,
      subSrcMod' = subSrcMod,
      caches' = caches,
      lastResolveOk' = lastResolveOk,
      lastHookOk' = lastHookOk,
      ssiPass3Done' = ssiPass3Done,
      negEvictedPos' = negEvictedPos,
      negEnteredCmap' = negEnteredCmap,
      ssiCachedEarly' = ssiCachedEarly,
      ssiNegCachedEarly' = ssiNegCachedEarly,
      subBumpedEpoch' = subBumpedEpoch,
      idWrapFoldOk' = idWrapFoldOk,
      idWrapNestedWrap' = idWrapNestedWrap
    }
  }

  // Action 6: Direct identifier-wrap folding check across empty/single/multi marks & cancellation
  action checkIdWrapFold(outer: List[int], inner: List[int], useBuggyEmpty: bool, wrapInSyntaxWrap: bool): bool = all {
    val expected = oracleFoldIdWrap(outer, inner)
    val actual = if (useBuggyEmpty) buggyFoldIdWrapEmptyInner(outer, inner) else directFoldIdWrap(outer, inner)
    all {
      idWrapFoldOk' = (idWrapFoldOk and (actual == expected) and noAdjDups(actual)),
      idWrapNestedWrap' = (idWrapNestedWrap or wrapInSyntaxWrap),
      globalEpoch' = globalEpoch,
      ctxBind' = ctxBind,
      cupLazy' = cupLazy,
      ctxMutVer' = ctxMutVer,
      subSrcMod' = subSrcMod,
      caches' = caches,
      lastResolveOk' = lastResolveOk,
      lastHookOk' = lastHookOk,
      ssiPass3Done' = ssiPass3Done,
      negEvictedPos' = negEvictedPos,
      negEnteredCmap' = negEnteredCmap,
      ssiCachedEarly' = ssiCachedEarly,
      ssiNegCachedEarly' = ssiNegCachedEarly,
      subBumpedEpoch' = subBumpedEpoch,
      frozenPhiPutSkippedEpoch' = frozenPhiPutSkippedEpoch
    }
  }

  // Honest step
  action step = any {
    nondet nl = oneOf(Set(LAZY_NONE, LAZY_FROZEN))
    ssiPass3Finalize(nl),

    ssiInitPut(VAL_A),

    nondet tid = oneOf(THREADS)
    nondet ctx = oneOf(Set(CTX_P_UP, CTX_C_UP, CTX_S, CTX_SUB, CTX_T))
    threadResolve(tid, ctx, false, false, false),

    nondet tid = oneOf(THREADS)
    nondet ctx = oneOf(Set(CTX_S, CTX_SUB, CTX_T))
    putOpenOrSub(tid, ctx, VAL_A, false),

    nondet ctx = oneOf(Set(CTX_P_UP, CTX_C_UP))
    putFrozenOriginPhi(ctx, VAL_A, false),

    nondet outer = oneOf(Set([M1], [M2], [M1, M2], [M2, M1]))
    nondet inner = oneOf(Set([], [M1], [M2], [M2, M1]))
    checkIdWrapFold(outer, inner, false, false)
  }

  // ==================== 10 FORMAL INVARIANTS ====================

  // 1. Frozen-origin phi-contexts (P_up, C_up) hold mutVer == -1; open/sub contexts hold mutVer >= 0.
  val inv_FrozenOriginPhiShiftsMarkedNegOne: bool =
    ctxMutVer.get(CTX_P_UP) == -1 and
    ctxMutVer.get(CTX_C_UP) == -1 and
    ctxMutVer.get(CTX_S) >= 0 and
    ctxMutVer.get(CTX_SUB) >= 0

  // 2. While C_up is in SSI Pass 1/2 ('mutable), neither positive nor negative cache entries enter for it.
  val inv_SsiMutableGuardBlocksChainFrozenAndNegSentinel: bool =
    not(ssiCachedEarly) and not(ssiNegCachedEarly) and
    THREADS.forall(tid =>
      val tc = caches.get(tid)
      (cupLazy == LAZY_MUTABLE implies tc.cmap.get(CTX_C_UP).kind == ENTRY_EMPTY) and
      not(tc.dmSlot.ctx == CTX_C_UP and cupLazy == LAZY_MUTABLE and tc.dmSlot.kind != ENTRY_EMPTY)
    )

  // 3. All resolutions (frozen-origin P_up/C_up, versioned S, negative-sentinel Sub/T) match live oracle.
  val inv_FrozenOriginPhiResolvesEqualOracle: bool =
    lastResolveOk and
    THREADS.forall(tid =>
      val tc = caches.get(tid)
      tc.epoch == globalEpoch implies
        CACHED_CTXS.forall(c =>
          val e = tc.cmap.get(c)
          (e.kind == ENTRY_POS_FROZEN and e.valCached != -1) implies
            e.valCached == oracleResolve(c, ctxBind)
        )
    )

  // 4. Mutating a frozen-origin phi-context ALWAYS bumps globalEpoch.
  val inv_FrozenOriginPhiPutBumpsGlobalEpoch: bool =
    not(frozenPhiPutSkippedEpoch)

  // 5. Nested source submodule Sub classifies srcMod=true and never bumps globalEpoch on core-context-put!.
  val inv_NestedSourceSubmoduleNeverBumpsGlobalEpoch: bool =
    subSrcMod and not(subBumpedEpoch)

  // 6. Negative sentinels NEVER evict a positive dmSlot entry and NEVER enter cmap.
  val inv_NegSentinelNeverEvictsRealDmEntry: bool =
    not(negEvictedPos) and not(negEnteredCmap) and
    THREADS.forall(tid =>
      CACHED_CTXS.forall(c => caches.get(tid).cmap.get(c).kind != ENTRY_NEG_SENTINEL)
    )

  // 7. Negative sentinel hits always return hookMode == HOOK_FALLBACK and live oracle binding.
  val inv_NegSentinelAlwaysMatchesOracle: bool =
    lastHookOk and
    THREADS.forall(tid => {
      val tc = caches.get(tid)
      val e = tc.dmSlot
      e.kind == ENTRY_NEG_SENTINEL implies
        (e.hookMode == HOOK_FALLBACK and e.ver == -1 and e.valCached == -1)
    })

  // 8. Epoch coherency: any thread at live globalEpoch has coherent positive & negative dmSlot.
  val inv_EpochResetClearsPositiveAndNegSentinels: bool =
    THREADS.forall(tid => {
      val tc = caches.get(tid)
      tc.epoch <= globalEpoch and
      (tc.epoch == globalEpoch implies
        ((tc.dmSlot.kind == ENTRY_POS_FROZEN and tc.dmSlot.valCached != -1) implies
          tc.dmSlot.valCached == oracleResolve(tc.dmSlot.ctx, ctxBind)))
    })

  // 9. Direct identifier-wrap folding matches oracle with no adjacent duplicate marks and zero nested syntax-wrap.
  val inv_IdWrapSingleAndMultiMarkFoldExactOracle: bool =
    idWrapFoldOk and not(idWrapNestedWrap)

  // 10. Once SSI Pass 3 completes (without epoch bump), C_up is never stuck in a negative sentinel.
  val inv_SsiPass3FinalizedFrozenPhiPromotesWithoutEpochBump: bool =
    ssiPass3Done implies
      THREADS.forall(tid => {
        val tc = caches.get(tid)
        val e = tc.dmSlot
        not(e.ctx == CTX_C_UP and e.kind == ENTRY_NEG_SENTINEL)
      })

  val inv_All: bool =
    inv_FrozenOriginPhiShiftsMarkedNegOne and
    inv_SsiMutableGuardBlocksChainFrozenAndNegSentinel and
    inv_FrozenOriginPhiResolvesEqualOracle and
    inv_FrozenOriginPhiPutBumpsGlobalEpoch and
    inv_NestedSourceSubmoduleNeverBumpsGlobalEpoch and
    inv_NegSentinelNeverEvictsRealDmEntry and
    inv_NegSentinelAlwaysMatchesOracle and
    inv_EpochResetClearsPositiveAndNegSentinels and
    inv_IdWrapSingleAndMultiMarkFoldExactOracle and
    inv_SsiPass3FinalizedFrozenPhiPromotesWithoutEpochBump

  // ==================== 10 RED-TEAM MUTANTS ====================

  // Mutant 1: Frozen-origin phi-context put skips globalEpoch bump (stale frozen cache!)
  action step_m1 = any {
    step,
    nondet ctx = oneOf(Set(CTX_P_UP, CTX_C_UP))
    putFrozenOriginPhi(ctx, VAL_A, true)
  }

  // Mutant 2: Negative sentinel installed during SSI Pass 1/2 ('mutable chain)
  action step_m2 = any {
    step,
    nondet tid = oneOf(THREADS)
    threadResolve(tid, CTX_C_UP, true, false, false)
  }

  // Mutant 3: Negative sentinel overwrites an occupied positive dmSlot entry
  action step_m3 = any {
    step,
    nondet tid = oneOf(THREADS)
    nondet ctx = oneOf(Set(CTX_SUB, CTX_T))
    threadResolve(tid, ctx, false, true, false)
  }

  // Mutant 4: Negative sentinel leaks into chain-cmap
  action step_m4 = any {
    step,
    nondet tid = oneOf(THREADS)
    nondet ctx = oneOf(Set(CTX_SUB, CTX_T))
    threadResolve(tid, ctx, false, false, true)
  }

  // Mutant 5: Nested source submodule Sub misclassified (bumps globalEpoch on put)
  action step_m5 = any {
    step,
    nondet tid = oneOf(THREADS)
    putOpenOrSub(tid, CTX_SUB, VAL_A, true)
  }

  // Mutant 6: Buggy compose-outer-marks fails on empty inner identifier-wrap marks []
  action step_m6 = any {
    step,
    checkIdWrapFold([M1, M2], [], true, false)
  }

  // Mutant 7: Identifier-wrap folding wraps in a nested syntax-wrap
  action step_m7 = any {
    step,
    checkIdWrapFold([M1], [M2], false, true)
  }

  // Mutant 8: Open Sub mistakenly stamped with mutVer = -1 (frozen-origin corruption)
  action step_m8 = any {
    step,
    all {
      ctxMutVer' = ctxMutVer.set(CTX_SUB, -1),
      globalEpoch' = globalEpoch,
      ctxBind' = ctxBind,
      cupLazy' = cupLazy,
      subSrcMod' = subSrcMod,
      caches' = caches,
      lastResolveOk' = lastResolveOk,
      lastHookOk' = lastHookOk,
      ssiPass3Done' = ssiPass3Done,
      negEvictedPos' = negEvictedPos,
      negEnteredCmap' = negEnteredCmap,
      ssiCachedEarly' = ssiCachedEarly,
      ssiNegCachedEarly' = ssiNegCachedEarly,
      subBumpedEpoch' = subBumpedEpoch,
      frozenPhiPutSkippedEpoch' = frozenPhiPutSkippedEpoch,
      idWrapFoldOk' = idWrapFoldOk,
      idWrapNestedWrap' = idWrapNestedWrap
    }
  }

  // Mutant 9: SSI Pass 1/2 prematurely promotes C_up into frozen cmap before Pass 3
  action step_m9 = any {
    step,
    all {
      not(ssiPass3Done),
      val tc0 = prepareCache(caches.get(0), globalEpoch)
      val badE = { kind: ENTRY_POS_FROZEN, ctx: CTX_C_UP, valCached: VAL_A, ver: -1, hookMode: HOOK_UNCOMPUTED }
      all {
        caches' = caches.set(0, { epoch: tc0.epoch, cmap: tc0.cmap.set(CTX_C_UP, badE), dmSlot: tc0.dmSlot }),
        ssiCachedEarly' = true,
        globalEpoch' = globalEpoch,
        ctxBind' = ctxBind,
        cupLazy' = cupLazy,
        ctxMutVer' = ctxMutVer,
        subSrcMod' = subSrcMod,
        lastResolveOk' = lastResolveOk,
        lastHookOk' = lastHookOk,
        ssiPass3Done' = ssiPass3Done,
        negEvictedPos' = negEvictedPos,
        negEnteredCmap' = negEnteredCmap,
        ssiNegCachedEarly' = ssiNegCachedEarly,
        subBumpedEpoch' = subBumpedEpoch,
        frozenPhiPutSkippedEpoch' = frozenPhiPutSkippedEpoch,
        idWrapFoldOk' = idWrapFoldOk,
        idWrapNestedWrap' = idWrapNestedWrap
      }
    }
  }

  // Mutant 10: Negative sentinel installs hookMode == HOOK_DIRECT instead of HOOK_FALLBACK
  action step_m10 = any {
    step,
    all {
      val tc0 = prepareCache(caches.get(0), globalEpoch)
      val badNeg = { kind: ENTRY_NEG_SENTINEL, ctx: CTX_T, valCached: -1, ver: -1, hookMode: HOOK_DIRECT }
      all {
        caches' = caches.set(0, { epoch: tc0.epoch, cmap: tc0.cmap, dmSlot: badNeg }),
        globalEpoch' = globalEpoch,
        ctxBind' = ctxBind,
        cupLazy' = cupLazy,
        ctxMutVer' = ctxMutVer,
        subSrcMod' = subSrcMod,
        lastResolveOk' = lastResolveOk,
        lastHookOk' = lastHookOk,
        ssiPass3Done' = ssiPass3Done,
        negEvictedPos' = negEvictedPos,
        negEnteredCmap' = negEnteredCmap,
        ssiCachedEarly' = ssiCachedEarly,
        ssiNegCachedEarly' = ssiNegCachedEarly,
        subBumpedEpoch' = subBumpedEpoch,
        frozenPhiPutSkippedEpoch' = frozenPhiPutSkippedEpoch,
        idWrapFoldOk' = idWrapFoldOk,
        idWrapNestedWrap' = idWrapNestedWrap
      }
    }
  }
}
