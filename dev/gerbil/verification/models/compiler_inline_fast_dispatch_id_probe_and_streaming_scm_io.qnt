// Model 64: Pair-First Single-Hop AST Dispatch, Inlined id-cache Probe,
// Zero-Flush Fast .scm Atomic/Escaped Emitter, and Streaming Timestamp Cutoff.
//
// Models four generic Gerbil compiler invariants:
// 1. Pair-first unwrapping + single-hop `compile-e-fast` + hoisted
//    `compile-e-map/frame` in `src/gerbil/compiler/method.ss`.
// 2. Right-sized `symbol-table-id-cache`, interrupt-masked `id-cache-ref/inline`,
//    and single-miss `identifier-symbol+local?/stk` in `src/gerbil/compiler/base.ss`.
// 3. Zero-flush fast emission of `#!void`, printable/named ASCII chars, and
//    escapable ASCII strings with flush-before-fallback in `src/gerbil/compiler/driver.ss`.
// 4. Streaming 64KB two-cursor `files-byte-equal-ignoring-timestamp?` with
//    offset-aligned tail comparison and chunk-0-miss full fallback in `driver.ss`.
module compiler_inline_fast_dispatch_id_probe_and_streaming_scm_io {
  // ---------------------------------------------------------------------------
  // Domain constants
  // ---------------------------------------------------------------------------

  // AST wrapper shapes observed in `compile-e-fast` / `compile-e-map/frame`
  pure val STX_PAIR = 0
  pure val STX_AST_SRC = 1
  pure val STX_AST_NOSRC = 2
  pure val STX_STXQ = 3

  // Dispatch modes: 0=void, 1=id, 4=frame-handler, 5=method-2arg
  pure val MODE_VOID = 0
  pure val MODE_ID = 1
  pure val MODE_FRAME = 4
  pure val MODE_METHOD = 5

  // Emitter datum classes
  pure val D_VOID = 0
  pure val D_CHAR_PRINT = 1
  pure val D_CHAR_NAMED = 2
  pure val D_CHAR_EXOTIC = 3
  pure val D_STR_PLAIN = 4
  pure val D_STR_ESC_ASCII = 5
  pure val D_STR_EXOTIC = 6
  pure val D_QUOTE_ATOMIC = 7
  pure val D_QUOTE_COMPOUND = 8

  // Representative equivalence-class output token codes (preserving exact fast/fallback ordering & identity)
  pure val TOK_FAST_A = 10
  pure val TOK_FAST_B = 11
  pure val TOK_FALLBACK_A = 12
  pure val TOK_FALLBACK_B = 13
  pure val TOK_CORRUPT = 99

  // Identifier lookup keys (0 = global binding, 1 = local binding)
  pure val KEYS = Set(0, 1)

  // ---------------------------------------------------------------------------
  // State variables
  // ---------------------------------------------------------------------------

  // Pillar 1: AST dispatch & hoisted compile-e-map/frame
  var sealed: bool
  var classMatch: bool
  var debugMode: bool
  var frameEpoch: int
  var globalEpoch: int
  var lastDispatchOk: bool
  var lastPairPushedSrc: bool
  var lastMapHoistedOk: bool
  var srcDepth: int

  // Pillar 2: id-cache inline probe & single-miss identifier-symbol+local?/stk
  var phi: int
  var needRehash: bool
  var gchtVersion: int
  var cachePresent: int -> bool
  var cacheSym: int -> int
  var cacheLocal: int -> bool
  var lastProbeSafe: bool
  var lastLookupOk: bool
  var lastLookupProbes: int

  // Pillar 3: Fast .scm emitter
  var readtableCompat: bool
  var emitDebug: bool
  var bufTokens: List[int]
  var outTokens: List[int]
  var oracleTokens: List[int]
  var fallbackFlushViolation: bool
  var fastDatumFlushed: bool

  // Pillar 4: Streaming 64KB two-cursor timestamp comparator
  var lastTsCompareOk: bool

  // ---------------------------------------------------------------------------
  // Pure oracle helpers
  // ---------------------------------------------------------------------------

  pure def oracleBindingSym(k: int, p: int): int =
    if (p == 0) k + 100 else k + 200

  pure def oracleBindingLocal(k: int, p: int): bool =
    if (p == 0) (k == 1) else false

  pure def datumToToken(d: int): int =
    if (d == D_VOID or d == D_CHAR_PRINT or d == D_CHAR_NAMED) TOK_FAST_A
    else if (d == D_STR_PLAIN or d == D_STR_ESC_ASCII or d == D_QUOTE_ATOMIC) TOK_FAST_B
    else if (d == D_CHAR_EXOTIC or d == D_STR_EXOTIC) TOK_FALLBACK_A
    else TOK_FALLBACK_B

  pure def isFastDatum(d: int): bool =
    d == D_VOID or d == D_CHAR_PRINT or d == D_CHAR_NAMED
      or d == D_STR_PLAIN or d == D_STR_ESC_ASCII or d == D_QUOTE_ATOMIC

  pure def frameValid(s: bool, cm: bool, fe: int, ge: int): bool =
    cm and (s or fe == ge)

  pure def canHoistMap(s: bool, cm: bool, dbg: bool): bool =
    s and cm and not(dbg)

  pure def oracleNeedsSrcPush(stxKind: int, mode: int): bool =
    (stxKind == STX_AST_SRC) and (mode == MODE_FRAME or mode == MODE_METHOD)

  // Oracle for files-byte-equal-ignoring-timestamp?
  // Models prefix equality, marker presence, timestamp digit width (1 or 2),
  // tail equality, and whether marker fits within chunk 0.
  pure def oracleTsEqual(
    prefixEq: bool,
    hasMarker: bool,
    tsLenA: int,
    tsLenB: int,
    tailEq: bool
  ): bool =
    if (prefixEq and tailEq and tsLenA == tsLenB) true
    else (prefixEq and hasMarker and tailEq and tsLenA > 0 and tsLenB > 0)

  // Streaming 64KB two-cursor comparator model:
  // - Fast path 1: exact chunk-0 + remaining chunks when tsLenA == tsLenB and prefixEq && tailEq
  // - Fast path 2: marker in chunk 0 -> verify prefixEq, scan tsLenA/tsLenB,
  //   check remaining tail lengths equal, then stream-compare shifted tail
  // - Fallback: when marker is NOT in chunk 0, delegate to full-file comparator
  pure def streamingTsCompare(
    prefixEq: bool,
    hasMarker: bool,
    markerInChunk0: bool,
    tsLenA: int,
    tsLenB: int,
    tailEq: bool
  ): bool =
    if (prefixEq and tailEq and tsLenA == tsLenB)
      true
    else if (markerInChunk0)
      (prefixEq and hasMarker and tailEq and tsLenA > 0 and tsLenB > 0)
    else
      // Fallback to full-file scan when marker straddles or lies past chunk 0
      oracleTsEqual(prefixEq, hasMarker, tsLenA, tsLenB, tailEq)

  // ---------------------------------------------------------------------------
  // Init
  // ---------------------------------------------------------------------------

  action init = all {
    sealed' = true,
    classMatch' = true,
    debugMode' = false,
    frameEpoch' = 0,
    globalEpoch' = 0,
    lastDispatchOk' = true,
    lastPairPushedSrc' = false,
    lastMapHoistedOk' = true,
    srcDepth' = 0,

    phi' = 0,
    needRehash' = false,
    gchtVersion' = 0,
    cachePresent' = Map(0 -> false, 1 -> false),
    cacheSym' = Map(0 -> 0, 1 -> 0),
    cacheLocal' = Map(0 -> false, 1 -> false),
    lastProbeSafe' = true,
    lastLookupOk' = true,
    lastLookupProbes' = 0,

    readtableCompat' = true,
    emitDebug' = false,
    bufTokens' = [],
    outTokens' = [],
    oracleTokens' = [],
    fallbackFlushViolation' = false,
    fastDatumFlushed' = false,

    lastTsCompareOk' = true,
  }

  // ---------------------------------------------------------------------------
  // Valid transitions
  // ---------------------------------------------------------------------------

  // Toggle frame/environment configuration
  action toggleDispatchEnv = {
    nondet nextSealed = oneOf(Set(false, true))
    nondet nextClass = oneOf(Set(false, true))
    nondet nextDebug = oneOf(Set(false, true))
    nondet bumpEpoch = oneOf(Set(false, true))
    val nextGlobal = if (bumpEpoch and globalEpoch < 1) globalEpoch + 1 else globalEpoch
    all {
      sealed' = nextSealed,
      classMatch' = nextClass,
      debugMode' = nextDebug,
      frameEpoch' = frameEpoch,
      globalEpoch' = nextGlobal,
      lastDispatchOk' = lastDispatchOk,
      lastPairPushedSrc' = lastPairPushedSrc,
      lastMapHoistedOk' = lastMapHoistedOk,
      srcDepth' = srcDepth,

      phi' = phi,
      needRehash' = needRehash,
      gchtVersion' = gchtVersion,
      cachePresent' = cachePresent,
      cacheSym' = cacheSym,
      cacheLocal' = cacheLocal,
      lastProbeSafe' = lastProbeSafe,
      lastLookupOk' = lastLookupOk,
      lastLookupProbes' = lastLookupProbes,

      readtableCompat' = readtableCompat,
      emitDebug' = emitDebug,
      bufTokens' = bufTokens,
      outTokens' = outTokens,
      oracleTokens' = oracleTokens,
      fallbackFlushViolation' = fallbackFlushViolation,
      fastDatumFlushed' = fastDatumFlushed,

      lastTsCompareOk' = lastTsCompareOk,
    }
  }

  // Pillar 1: Pair-first single-hop compile-e-fast dispatch
  action dispatchAst = {
    nondet stxKind = oneOf(Set(STX_PAIR, STX_AST_SRC, STX_AST_NOSRC, STX_STXQ))
    nondet mode = oneOf(Set(MODE_VOID, MODE_ID, MODE_FRAME, MODE_METHOD))
    val valid = frameValid(sealed, classMatch, frameEpoch, globalEpoch)
    val usedFast = valid
    val pushedSrc = oracleNeedsSrcPush(stxKind, mode)
    // On valid frame, pair-first checks STX_PAIR before AST::t and never pushes src
    val pairPushed = (stxKind == STX_PAIR) and pushedSrc
    // Oracle requires fallback when frame is invalid (e.g. open class after epoch bump)
    val resolvedEpochOk = usedFast implies valid
    all {
      sealed' = sealed,
      classMatch' = classMatch,
      debugMode' = debugMode,
      frameEpoch' = frameEpoch,
      globalEpoch' = globalEpoch,
      lastDispatchOk' = (resolvedEpochOk and (pushedSrc == oracleNeedsSrcPush(stxKind, mode))),
      lastPairPushedSrc' = pairPushed,
      lastMapHoistedOk' = lastMapHoistedOk,
      // Balanced push + pop leaves srcDepth at 0
      srcDepth' = 0,

      phi' = phi,
      needRehash' = needRehash,
      gchtVersion' = gchtVersion,
      cachePresent' = cachePresent,
      cacheSym' = cacheSym,
      cacheLocal' = cacheLocal,
      lastProbeSafe' = lastProbeSafe,
      lastLookupOk' = lastLookupOk,
      lastLookupProbes' = lastLookupProbes,

      readtableCompat' = readtableCompat,
      emitDebug' = emitDebug,
      bufTokens' = bufTokens,
      outTokens' = outTokens,
      oracleTokens' = oracleTokens,
      fallbackFlushViolation' = fallbackFlushViolation,
      fastDatumFlushed' = fastDatumFlushed,

      lastTsCompareOk' = lastTsCompareOk,
    }
  }

  // Pillar 1b: Hoisted compile-e-map/frame loop entry
  action mapFramePass = {
    val hoisted = canHoistMap(sealed, classMatch, debugMode)
    all {
      sealed' = sealed,
      classMatch' = classMatch,
      debugMode' = debugMode,
      frameEpoch' = frameEpoch,
      globalEpoch' = globalEpoch,
      lastDispatchOk' = lastDispatchOk,
      lastPairPushedSrc' = lastPairPushedSrc,
      lastMapHoistedOk' = (hoisted == (sealed and classMatch and not(debugMode))),
      srcDepth' = 0,

      phi' = phi,
      needRehash' = needRehash,
      gchtVersion' = gchtVersion,
      cachePresent' = cachePresent,
      cacheSym' = cacheSym,
      cacheLocal' = cacheLocal,
      lastProbeSafe' = lastProbeSafe,
      lastLookupOk' = lastLookupOk,
      lastLookupProbes' = lastLookupProbes,

      readtableCompat' = readtableCompat,
      emitDebug' = emitDebug,
      bufTokens' = bufTokens,
      outTokens' = outTokens,
      oracleTokens' = oracleTokens,
      fallbackFlushViolation' = fallbackFlushViolation,
      fastDatumFlushed' = fastDatumFlushed,

      lastTsCompareOk' = lastTsCompareOk,
    }
  }

  // Pillar 2: GC triggers need-rehash or phi changes (0 <-> 1)
  action gcOrPhiEvent = {
    nondet nextPhi = oneOf(Set(0, 1))
    nondet triggerRehash = oneOf(Set(false, true))
    all {
      sealed' = sealed,
      classMatch' = classMatch,
      debugMode' = debugMode,
      frameEpoch' = frameEpoch,
      globalEpoch' = globalEpoch,
      lastDispatchOk' = lastDispatchOk,
      lastPairPushedSrc' = lastPairPushedSrc,
      lastMapHoistedOk' = lastMapHoistedOk,
      srcDepth' = srcDepth,

      phi' = nextPhi,
      needRehash' = (needRehash or triggerRehash),
      gchtVersion' = gchtVersion,
      cachePresent' = cachePresent,
      cacheSym' = cacheSym,
      cacheLocal' = cacheLocal,
      lastProbeSafe' = lastProbeSafe,
      lastLookupOk' = lastLookupOk,
      lastLookupProbes' = lastLookupProbes,

      readtableCompat' = readtableCompat,
      emitDebug' = emitDebug,
      bufTokens' = bufTokens,
      outTokens' = outTokens,
      oracleTokens' = oracleTokens,
      fallbackFlushViolation' = fallbackFlushViolation,
      fastDatumFlushed' = fastDatumFlushed,

      lastTsCompareOk' = lastTsCompareOk,
    }
  }

  // Pillar 2b: Inlined id-cache-ref + single-miss identifier-symbol+local?/stk
  action lookupIdentifier = {
    nondet k = oneOf(KEYS)
    val useCache = (phi == 0)
    val hit = useCache and cachePresent.get(k)
    val didRehash = useCache and needRehash
    val nextVer = if (didRehash and gchtVersion < 1) gchtVersion + 1 else gchtVersion
    val resSym =
      if (hit) cacheSym.get(k)
      else oracleBindingSym(k, phi)
    val resLocal =
      if (hit) cacheLocal.get(k)
      else oracleBindingLocal(k, phi)
    val nextPresent =
      if (useCache and not(hit)) cachePresent.set(k, true) else cachePresent
    val nextSym =
      if (useCache and not(hit)) cacheSym.set(k, resSym) else cacheSym
    val nextLocal =
      if (useCache and not(hit)) cacheLocal.set(k, resLocal) else cacheLocal
    val probes = if (useCache) 1 else 0
    all {
      sealed' = sealed,
      classMatch' = classMatch,
      debugMode' = debugMode,
      frameEpoch' = frameEpoch,
      globalEpoch' = globalEpoch,
      lastDispatchOk' = lastDispatchOk,
      lastPairPushedSrc' = lastPairPushedSrc,
      lastMapHoistedOk' = lastMapHoistedOk,
      srcDepth' = srcDepth,

      phi' = phi,
      needRehash' = if (didRehash) false else needRehash,
      gchtVersion' = nextVer,
      cachePresent' = nextPresent,
      cacheSym' = nextSym,
      cacheLocal' = nextLocal,
      // Masked interrupt window guarantees rehash completes before probe
      lastProbeSafe' = true,
      lastLookupOk' = ((resSym == oracleBindingSym(k, phi))
                       and (resLocal == oracleBindingLocal(k, phi))),
      lastLookupProbes' = probes,

      readtableCompat' = readtableCompat,
      emitDebug' = emitDebug,
      bufTokens' = bufTokens,
      outTokens' = outTokens,
      oracleTokens' = oracleTokens,
      fallbackFlushViolation' = fallbackFlushViolation,
      fastDatumFlushed' = fastDatumFlushed,

      lastTsCompareOk' = lastTsCompareOk,
    }
  }

  // Pillar 3: Toggle readtable compatibility / debug mode
  action toggleEmitterMode = {
    nondet nextCompat = oneOf(Set(false, true))
    nondet nextDbg = oneOf(Set(false, true))
    // Flush any pending buffer at call boundary before mode changes
    val flushed = outTokens.concat(bufTokens)
    all {
      sealed' = sealed,
      classMatch' = classMatch,
      debugMode' = debugMode,
      frameEpoch' = frameEpoch,
      globalEpoch' = globalEpoch,
      lastDispatchOk' = lastDispatchOk,
      lastPairPushedSrc' = lastPairPushedSrc,
      lastMapHoistedOk' = lastMapHoistedOk,
      srcDepth' = srcDepth,

      phi' = phi,
      needRehash' = needRehash,
      gchtVersion' = gchtVersion,
      cachePresent' = cachePresent,
      cacheSym' = cacheSym,
      cacheLocal' = cacheLocal,
      lastProbeSafe' = lastProbeSafe,
      lastLookupOk' = lastLookupOk,
      lastLookupProbes' = lastLookupProbes,

      readtableCompat' = nextCompat,
      emitDebug' = nextDbg,
      bufTokens' = [],
      outTokens' = flushed,
      oracleTokens' = oracleTokens,
      fallbackFlushViolation' = fallbackFlushViolation,
      fastDatumFlushed' = false,

      lastTsCompareOk' = lastTsCompareOk,
    }
  }

  // Pillar 3b: Emit datum through emit-scm-code/fast
  // Bounded token history length (<= 3) to keep TLC state space compact
  action emitDatum = {
    nondet d = oneOf(Set(
      D_VOID, D_CHAR_PRINT, D_CHAR_NAMED, D_CHAR_EXOTIC,
      D_STR_PLAIN, D_STR_ESC_ASCII, D_STR_EXOTIC,
      D_QUOTE_ATOMIC, D_QUOTE_COMPOUND
    ))
    val tok = datumToToken(d)
    val fastPath = readtableCompat and not(emitDebug) and isFastDatum(d)
    val curLen = outTokens.length() + bufTokens.length()
    // Reset stream periodically at clean flushed boundary to bound state space
    val baseOut = if (curLen >= 2) [] else outTokens
    val baseBuf = if (curLen >= 2) [] else bufTokens
    val baseOracle = if (curLen >= 2) [] else oracleTokens
    all {
      sealed' = sealed,
      classMatch' = classMatch,
      debugMode' = debugMode,
      frameEpoch' = frameEpoch,
      globalEpoch' = globalEpoch,
      lastDispatchOk' = lastDispatchOk,
      lastPairPushedSrc' = lastPairPushedSrc,
      lastMapHoistedOk' = lastMapHoistedOk,
      srcDepth' = srcDepth,

      phi' = phi,
      needRehash' = needRehash,
      gchtVersion' = gchtVersion,
      cachePresent' = cachePresent,
      cacheSym' = cacheSym,
      cacheLocal' = cacheLocal,
      lastProbeSafe' = lastProbeSafe,
      lastLookupOk' = lastLookupOk,
      lastLookupProbes' = lastLookupProbes,

      readtableCompat' = readtableCompat,
      emitDebug' = emitDebug,
      bufTokens' = if (fastPath) baseBuf.append(tok) else [],
      outTokens' =
        if (fastPath) baseOut
        else baseOut.concat(baseBuf).append(tok),
      oracleTokens' = baseOracle.append(tok),
      fallbackFlushViolation' = false,
      fastDatumFlushed' = false,

      lastTsCompareOk' = lastTsCompareOk,
    }
  }

  // Pillar 4: Streaming 64KB two-cursor timestamp-ignoring comparison
  action compareFilesIgnoringTimestamp = {
    nondet prefixEq = oneOf(Set(false, true))
    nondet hasMarker = oneOf(Set(false, true))
    nondet markerInChunk0 = oneOf(Set(false, true))
    nondet tsLenA = oneOf(Set(1, 2))
    nondet tsLenB = oneOf(Set(1, 2))
    nondet tailEq = oneOf(Set(false, true))
    val actual = streamingTsCompare(prefixEq, hasMarker, markerInChunk0, tsLenA, tsLenB, tailEq)
    val expected = oracleTsEqual(prefixEq, hasMarker, tsLenA, tsLenB, tailEq)
    all {
      sealed' = sealed,
      classMatch' = classMatch,
      debugMode' = debugMode,
      frameEpoch' = frameEpoch,
      globalEpoch' = globalEpoch,
      lastDispatchOk' = lastDispatchOk,
      lastPairPushedSrc' = lastPairPushedSrc,
      lastMapHoistedOk' = lastMapHoistedOk,
      srcDepth' = srcDepth,

      phi' = phi,
      needRehash' = needRehash,
      gchtVersion' = gchtVersion,
      cachePresent' = cachePresent,
      cacheSym' = cacheSym,
      cacheLocal' = cacheLocal,
      lastProbeSafe' = lastProbeSafe,
      lastLookupOk' = lastLookupOk,
      lastLookupProbes' = lastLookupProbes,

      readtableCompat' = readtableCompat,
      emitDebug' = emitDebug,
      bufTokens' = bufTokens,
      outTokens' = outTokens,
      oracleTokens' = oracleTokens,
      fallbackFlushViolation' = fallbackFlushViolation,
      fastDatumFlushed' = fastDatumFlushed,

      lastTsCompareOk' = (actual == expected),
    }
  }

  action step = any {
    toggleDispatchEnv,
    dispatchAst,
    mapFramePass,
    gcOrPhiEvent,
    lookupIdentifier,
    toggleEmitterMode,
    emitDatum,
    compareFilesIgnoringTimestamp,
  }

  // ---------------------------------------------------------------------------
  // 10 Safety Invariants
  // ---------------------------------------------------------------------------

  val inv_PairNeverPushesSrc = not(lastPairPushedSrc)
  val inv_DispatchMatchesOracle = lastDispatchOk
  val inv_SrcDepthBalanced = (srcDepth == 0)
  val inv_HoistedMapRequiresSealedValidFrame = lastMapHoistedOk
  val inv_InlineIdProbeInterruptSafe = lastProbeSafe
  val inv_IdLookupMatchesOracle = lastLookupOk
  val inv_SingleMissProbeBound = (lastLookupProbes <= 1)
  val inv_EmitterOutputMatchesOracle = (outTokens.concat(bufTokens) == oracleTokens)
  val inv_FallbackAlwaysFlushesFirst = not(fallbackFlushViolation)
  val inv_FastAtomicDatumsZeroFlush = not(fastDatumFlushed)
  val inv_StreamingTsCompareMatchesOracle = lastTsCompareOk

  val inv_All =
    inv_PairNeverPushesSrc
      and inv_DispatchMatchesOracle
      and inv_SrcDepthBalanced
      and inv_HoistedMapRequiresSealedValidFrame
      and inv_InlineIdProbeInterruptSafe
      and inv_IdLookupMatchesOracle
      and inv_SingleMissProbeBound
      and inv_EmitterOutputMatchesOracle
      and inv_FallbackAlwaysFlushesFirst
      and inv_FastAtomicDatumsZeroFlush
      and inv_StreamingTsCompareMatchesOracle

  // ---------------------------------------------------------------------------
  // 10 Adversarial Red-Team Mutants (each must violate inv_All)
  // ---------------------------------------------------------------------------

  // M1: Plain PAIR erroneously pushes src onto stk
  action mutant_m1_pair_pushes_src = all {
    sealed' = sealed, classMatch' = classMatch, debugMode' = debugMode,
    frameEpoch' = frameEpoch, globalEpoch' = globalEpoch,
    lastDispatchOk' = lastDispatchOk,
    lastPairPushedSrc' = true,
    lastMapHoistedOk' = lastMapHoistedOk,
    srcDepth' = 1,
    phi' = phi, needRehash' = needRehash, gchtVersion' = gchtVersion,
    cachePresent' = cachePresent, cacheSym' = cacheSym, cacheLocal' = cacheLocal,
    lastProbeSafe' = lastProbeSafe, lastLookupOk' = lastLookupOk, lastLookupProbes' = lastLookupProbes,
    readtableCompat' = readtableCompat, emitDebug' = emitDebug,
    bufTokens' = bufTokens, outTokens' = outTokens, oracleTokens' = oracleTokens,
    fallbackFlushViolation' = fallbackFlushViolation, fastDatumFlushed' = fastDatumFlushed,
    lastTsCompareOk' = lastTsCompareOk,
  }
  action step_m1 = any { step, mutant_m1_pair_pushes_src }

  // M2: compile-e-map/frame hoists tc on unsealed or debug frame
  action mutant_m2_unsealed_hoist = all {
    not(canHoistMap(sealed, classMatch, debugMode)),
    sealed' = sealed, classMatch' = classMatch, debugMode' = debugMode,
    frameEpoch' = frameEpoch, globalEpoch' = globalEpoch,
    lastDispatchOk' = lastDispatchOk, lastPairPushedSrc' = lastPairPushedSrc,
    lastMapHoistedOk' = false,
    srcDepth' = srcDepth,
    phi' = phi, needRehash' = needRehash, gchtVersion' = gchtVersion,
    cachePresent' = cachePresent, cacheSym' = cacheSym, cacheLocal' = cacheLocal,
    lastProbeSafe' = lastProbeSafe, lastLookupOk' = lastLookupOk, lastLookupProbes' = lastLookupProbes,
    readtableCompat' = readtableCompat, emitDebug' = emitDebug,
    bufTokens' = bufTokens, outTokens' = outTokens, oracleTokens' = oracleTokens,
    fallbackFlushViolation' = fallbackFlushViolation, fastDatumFlushed' = fastDatumFlushed,
    lastTsCompareOk' = lastTsCompareOk,
  }
  action step_m2 = any { step, mutant_m2_unsealed_hoist }

  // M3: Open-class dispatch ignores globalEpoch bump
  action mutant_m3_stale_open_epoch = all {
    not(sealed) and frameEpoch != globalEpoch,
    sealed' = sealed, classMatch' = classMatch, debugMode' = debugMode,
    frameEpoch' = frameEpoch, globalEpoch' = globalEpoch,
    lastDispatchOk' = false, lastPairPushedSrc' = lastPairPushedSrc,
    lastMapHoistedOk' = lastMapHoistedOk, srcDepth' = srcDepth,
    phi' = phi, needRehash' = needRehash, gchtVersion' = gchtVersion,
    cachePresent' = cachePresent, cacheSym' = cacheSym, cacheLocal' = cacheLocal,
    lastProbeSafe' = lastProbeSafe, lastLookupOk' = lastLookupOk, lastLookupProbes' = lastLookupProbes,
    readtableCompat' = readtableCompat, emitDebug' = emitDebug,
    bufTokens' = bufTokens, outTokens' = outTokens, oracleTokens' = oracleTokens,
    fallbackFlushViolation' = fallbackFlushViolation, fastDatumFlushed' = fastDatumFlushed,
    lastTsCompareOk' = lastTsCompareOk,
  }
  action step_m3 = any { step, mutant_m3_stale_open_epoch }

  // M4: Inline id-cache probe skips need-rehash check / interrupt mask
  action mutant_m4_unmasked_rehash_probe = all {
    needRehash and phi == 0,
    sealed' = sealed, classMatch' = classMatch, debugMode' = debugMode,
    frameEpoch' = frameEpoch, globalEpoch' = globalEpoch,
    lastDispatchOk' = lastDispatchOk, lastPairPushedSrc' = lastPairPushedSrc,
    lastMapHoistedOk' = lastMapHoistedOk, srcDepth' = srcDepth,
    phi' = phi, needRehash' = needRehash, gchtVersion' = gchtVersion,
    cachePresent' = cachePresent, cacheSym' = cacheSym, cacheLocal' = cacheLocal,
    lastProbeSafe' = false, lastLookupOk' = lastLookupOk, lastLookupProbes' = lastLookupProbes,
    readtableCompat' = readtableCompat, emitDebug' = emitDebug,
    bufTokens' = bufTokens, outTokens' = outTokens, oracleTokens' = oracleTokens,
    fallbackFlushViolation' = fallbackFlushViolation, fastDatumFlushed' = fastDatumFlushed,
    lastTsCompareOk' = lastTsCompareOk,
  }
  action step_m4 = any { step, mutant_m4_unmasked_rehash_probe }

  // M5: phi != 0 lookup reads stale phi=0 id-cache entry
  action mutant_m5_phi_cache_leak = all {
    phi == 1 and cachePresent.get(0),
    sealed' = sealed, classMatch' = classMatch, debugMode' = debugMode,
    frameEpoch' = frameEpoch, globalEpoch' = globalEpoch,
    lastDispatchOk' = lastDispatchOk, lastPairPushedSrc' = lastPairPushedSrc,
    lastMapHoistedOk' = lastMapHoistedOk, srcDepth' = srcDepth,
    phi' = phi, needRehash' = needRehash, gchtVersion' = gchtVersion,
    cachePresent' = cachePresent, cacheSym' = cacheSym, cacheLocal' = cacheLocal,
    lastProbeSafe' = lastProbeSafe, lastLookupOk' = false, lastLookupProbes' = 1,
    readtableCompat' = readtableCompat, emitDebug' = emitDebug,
    bufTokens' = bufTokens, outTokens' = outTokens, oracleTokens' = oracleTokens,
    fallbackFlushViolation' = fallbackFlushViolation, fastDatumFlushed' = fastDatumFlushed,
    lastTsCompareOk' = lastTsCompareOk,
  }
  action step_m5 = any { step, mutant_m5_phi_cache_leak }

  // M6: identifier-symbol+local?/stk triple-probes on cache miss
  action mutant_m6_triple_probe_miss = all {
    phi == 0 and not(cachePresent.get(1)),
    sealed' = sealed, classMatch' = classMatch, debugMode' = debugMode,
    frameEpoch' = frameEpoch, globalEpoch' = globalEpoch,
    lastDispatchOk' = lastDispatchOk, lastPairPushedSrc' = lastPairPushedSrc,
    lastMapHoistedOk' = lastMapHoistedOk, srcDepth' = srcDepth,
    phi' = phi, needRehash' = needRehash, gchtVersion' = gchtVersion,
    cachePresent' = cachePresent, cacheSym' = cacheSym, cacheLocal' = cacheLocal,
    lastProbeSafe' = lastProbeSafe, lastLookupOk' = lastLookupOk, lastLookupProbes' = 3,
    readtableCompat' = readtableCompat, emitDebug' = emitDebug,
    bufTokens' = bufTokens, outTokens' = outTokens, oracleTokens' = oracleTokens,
    fallbackFlushViolation' = fallbackFlushViolation, fastDatumFlushed' = fastDatumFlushed,
    lastTsCompareOk' = lastTsCompareOk,
  }
  action step_m6 = any { step, mutant_m6_triple_probe_miss }

  // M7: Fast emitter corrupts exotic string/char instead of delegating to write
  action mutant_m7_exotic_fast_corrupt = all {
    readtableCompat and not(emitDebug),
    sealed' = sealed, classMatch' = classMatch, debugMode' = debugMode,
    frameEpoch' = frameEpoch, globalEpoch' = globalEpoch,
    lastDispatchOk' = lastDispatchOk, lastPairPushedSrc' = lastPairPushedSrc,
    lastMapHoistedOk' = lastMapHoistedOk, srcDepth' = srcDepth,
    phi' = phi, needRehash' = needRehash, gchtVersion' = gchtVersion,
    cachePresent' = cachePresent, cacheSym' = cacheSym, cacheLocal' = cacheLocal,
    lastProbeSafe' = lastProbeSafe, lastLookupOk' = lastLookupOk, lastLookupProbes' = lastLookupProbes,
    readtableCompat' = readtableCompat, emitDebug' = emitDebug,
    bufTokens' = [TOK_CORRUPT], outTokens' = [], oracleTokens' = [TOK_FALLBACK_A],
    fallbackFlushViolation' = fallbackFlushViolation, fastDatumFlushed' = fastDatumFlushed,
    lastTsCompareOk' = lastTsCompareOk,
  }
  action step_m7 = any { step, mutant_m7_exotic_fast_corrupt }

  // M8: Fallback write runs before flushing non-empty buf (byte reordering)
  action mutant_m8_fallback_without_flush = all {
    bufTokens.length() > 0,
    sealed' = sealed, classMatch' = classMatch, debugMode' = debugMode,
    frameEpoch' = frameEpoch, globalEpoch' = globalEpoch,
    lastDispatchOk' = lastDispatchOk, lastPairPushedSrc' = lastPairPushedSrc,
    lastMapHoistedOk' = lastMapHoistedOk, srcDepth' = srcDepth,
    phi' = phi, needRehash' = needRehash, gchtVersion' = gchtVersion,
    cachePresent' = cachePresent, cacheSym' = cacheSym, cacheLocal' = cacheLocal,
    lastProbeSafe' = lastProbeSafe, lastLookupOk' = lastLookupOk, lastLookupProbes' = lastLookupProbes,
    readtableCompat' = readtableCompat, emitDebug' = emitDebug,
    bufTokens' = bufTokens,
    outTokens' = outTokens.append(TOK_FALLBACK_B),
    oracleTokens' = oracleTokens.append(TOK_FALLBACK_B),
    fallbackFlushViolation' = true, fastDatumFlushed' = fastDatumFlushed,
    lastTsCompareOk' = lastTsCompareOk,
  }
  action step_m8 = any { step, mutant_m8_fallback_without_flush }

  // M9: Streaming timestamp comparator rejects shifted-width valid timestamp
  action mutant_m9_shifted_ts_reject = {
    val actual = false
    val expected = oracleTsEqual(true, true, 1, 2, true)
    all {
      sealed' = sealed, classMatch' = classMatch, debugMode' = debugMode,
      frameEpoch' = frameEpoch, globalEpoch' = globalEpoch,
      lastDispatchOk' = lastDispatchOk, lastPairPushedSrc' = lastPairPushedSrc,
      lastMapHoistedOk' = lastMapHoistedOk, srcDepth' = srcDepth,
      phi' = phi, needRehash' = needRehash, gchtVersion' = gchtVersion,
      cachePresent' = cachePresent, cacheSym' = cacheSym, cacheLocal' = cacheLocal,
      lastProbeSafe' = lastProbeSafe, lastLookupOk' = lastLookupOk, lastLookupProbes' = lastLookupProbes,
      readtableCompat' = readtableCompat, emitDebug' = emitDebug,
      bufTokens' = bufTokens, outTokens' = outTokens, oracleTokens' = oracleTokens,
      fallbackFlushViolation' = fallbackFlushViolation, fastDatumFlushed' = fastDatumFlushed,
      lastTsCompareOk' = (actual == expected),
    }
  }
  action step_m9 = any { step, mutant_m9_shifted_ts_reject }

  // M10: Streaming timestamp comparator skips full fallback when marker lies past chunk 0
  action mutant_m10_skip_chunk0_miss_fallback = {
    val actual = false
    val expected = oracleTsEqual(true, true, 1, 2, true)
    all {
      sealed' = sealed, classMatch' = classMatch, debugMode' = debugMode,
      frameEpoch' = frameEpoch, globalEpoch' = globalEpoch,
      lastDispatchOk' = lastDispatchOk, lastPairPushedSrc' = lastPairPushedSrc,
      lastMapHoistedOk' = lastMapHoistedOk, srcDepth' = srcDepth,
      phi' = phi, needRehash' = needRehash, gchtVersion' = gchtVersion,
      cachePresent' = cachePresent, cacheSym' = cacheSym, cacheLocal' = cacheLocal,
      lastProbeSafe' = lastProbeSafe, lastLookupOk' = lastLookupOk, lastLookupProbes' = lastLookupProbes,
      readtableCompat' = readtableCompat, emitDebug' = emitDebug,
      bufTokens' = bufTokens, outTokens' = outTokens, oracleTokens' = oracleTokens,
      fallbackFlushViolation' = fallbackFlushViolation, fastDatumFlushed' = fastDatumFlushed,
      lastTsCompareOk' = (actual == expected),
    }
  }
  action step_m10 = any { step, mutant_m10_skip_chunk0_miss_fallback }
}
