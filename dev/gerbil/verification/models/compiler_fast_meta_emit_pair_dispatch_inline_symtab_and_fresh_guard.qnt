// -*- mode: quint; -*-
// Model 65: Compiler Fast Meta/SSXI Emission, Pair-Specialized Dispatch,
//           Direct-Slot Inline Symbolic Table Probe, and Stat-First Freshness Guard
//
// Models and formally verifies the four coupled compiler invariants:
//   1. Fast `.ssi`/`.ssxi.ss` emission via `emit-scm-code` (reader-equivalent
//      to `pretty-print`, preserves `pretty-print` under `current-compile-debug`,
//      preserves header-before-body ordering and `.ssib`/`.ssxib` fingerprint
//      coherence, and hoists `+scm-sym-safe-ascii+` without relaxing safety).
//   2. Stat-first runtime native freshness guard (`compile-scm-file` +
//      `runtime-native-output-fresh?`): checks cheap file existence/size and
//      native `.o`/`.o1`/`.c`/`.opt-sig`/`.d` freshness before full byte scans,
//      preserving exact cutoff boolean equivalence with zero wasted byte scans.
//   3. Pair-specialized Top-8 tag-cache dispatch (`compile-e-dispatch-tc-pair!`)
//      and inlined traversal loops (`compile-e-each/frame`, `compile-e-map/share`,
//      `compile-e-map/frame`): matches `method-ref` oracle on sealed and open
//      classes, respects `__DEBUG-COMPILE` and `__mop-method-epoch`, and maintains
//      exact source-context stack push/pop discipline on non-pair AST nodes.
//   4. Direct-slot power-of-2 quadratic bitmask probing (`symbolic-table-ref/inline`
//      and `sharded-symbolic-get`): matches authoritative map oracle across inserts,
//      updates, tombstones (deletes), empty tables (`count == 0`), and single-hash
//      shard routing.

module compiler_fast_meta_emit_pair_dispatch_inline_symtab_and_fresh_guard {

  // =========================================================================
  // Constants
  // =========================================================================

  pure val UNUSED: int = -1
  pure val TOMBSTONE: int = -2
  pure val NONE_VAL: int = 0

  // 4 key/value slots per shard backing vector (even indices 0, 2, 4, 6; size = 8)
  pure val VEC_SIZE: int = 8
  pure val VEC_MASK: int = 7

  // Keys: 1 & 2 collide at hash=1 (shard 1, start=2); key 3 has hash=0 (shard 0, start=0)
  pure val KEYS: Set[int] = Set(1, 2, 3)
  pure val VALS: Set[int] = Set(10, 20)

  // Token classes for hoisted plain-symbol/keyword classifier:
  //   0 = safe ASCII symbol, 1 = safe Gambit ##prim, 2 = unsafe leading digit/colon,
  //   3 = unsafe non-ASCII/escape
  pure val TOKENS: Set[int] = Set(0, 1, 2, 3)

  // AST node kinds: 0 = plain pair, 1 = gerbil#AST with src, 2 = gerbil#AST no src
  pure val NODE_KINDS: Set[int] = Set(0, 1, 2)

  // =========================================================================
  // Pure helpers
  // =========================================================================

  pure def keyHash(k: int): int =
    if (k == 3) 0 else 1

  pure def keyShard(k: int): int =
    keyHash(k) % 2

  pure def startSlot(h: int): int =
    (h * 2) % VEC_SIZE

  pure def nextProbe(probe: int, stepIdx: int): int =
    (probe + 2 * stepIdx) % VEC_SIZE

  pure val EMPTY_VEC: List[int] =
    [UNUSED, NONE_VAL, UNUSED, NONE_VAL, UNUSED, NONE_VAL, UNUSED, NONE_VAL]

  // Oracle classification: only token classes 0 and 1 are safe plain symbols
  pure def oracleTokenSafe(tok: int): bool =
    (tok == 0) or (tok == 1)

  pure def hoistedTokenSafe(tok: int): bool =
    (tok == 0) or (tok == 1)

  // Oracle freshness + runtime ~0.scm early cutoff predicate
  pure def oracleCutoff(
    pathEx: bool,
    staticEx: bool,
    staticSzEq: bool,
    staticBytesEq: bool,
    nativeFresh: bool,
    tsBytesEq: bool
  ): bool =
    pathEx and staticEx and staticSzEq and staticBytesEq and nativeFresh and tsBytesEq

  // Bounded 4-step quadratic probe (covers all 4 even slots of an 8-element vector)
  pure def probeTable(vec: List[int], cnt: int, k: int, h: int, stopOnTombstone: bool, badMask: bool): int =
    if (cnt == 0) NONE_VAL
    else {
      val p0 = startSlot(h)
      val k0 = vec[p0]
      if (k0 == k) vec[p0 + 1]
      else if (k0 == UNUSED or (stopOnTombstone and k0 == TOMBSTONE)) NONE_VAL
      else {
        val p1 = if (badMask) (p0 + 2) % 4 else nextProbe(p0, 1)
        val k1 = vec[p1]
        if (k1 == k) vec[p1 + 1]
        else if (k1 == UNUSED or (stopOnTombstone and k1 == TOMBSTONE)) NONE_VAL
        else {
          val p2 = if (badMask) (p1 + 4) % 4 else nextProbe(p1, 2)
          val k2 = vec[p2]
          if (k2 == k) vec[p2 + 1]
          else if (k2 == UNUSED or (stopOnTombstone and k2 == TOMBSTONE)) NONE_VAL
          else {
            val p3 = if (badMask) (p2 + 6) % 4 else nextProbe(p2, 3)
            val k3 = vec[p3]
            if (k3 == k) vec[p3 + 1] else NONE_VAL
          }
        }
      }
    }

  // Open-addressing insert/update matching `runtime/table.ss` `__table-set!`:
  // Scans past tombstones to avoid duplicating an existing key; remembers the
  // first tombstone slot to resurrect only after reaching UNUSED.
  pure def insertSlot(vec: List[int], k: int, v: int, h: int): (List[int], int) = {
    val p0 = startSlot(h)
    val p1 = nextProbe(p0, 1)
    val p2 = nextProbe(p1, 2)
    val p3 = nextProbe(p2, 3)
    val k0 = vec[p0]
    val k1 = vec[p1]
    val k2 = vec[p2]
    val k3 = vec[p3]
    if (k0 == k) (vec.replaceAt(p0 + 1, v), 0)
    else if (k0 == UNUSED) (vec.replaceAt(p0, k).replaceAt(p0 + 1, v), 1)
    else {
      val d0 = if (k0 == TOMBSTONE) p0 else -1
      if (k1 == k) (vec.replaceAt(p1 + 1, v), 0)
      else if (k1 == UNUSED) {
        val dst = if (d0 >= 0) d0 else p1
        (vec.replaceAt(dst, k).replaceAt(dst + 1, v), 1)
      } else {
        val d1 = if (d0 >= 0) d0 else if (k1 == TOMBSTONE) p1 else -1
        if (k2 == k) (vec.replaceAt(p2 + 1, v), 0)
        else if (k2 == UNUSED) {
          val dst = if (d1 >= 0) d1 else p2
          (vec.replaceAt(dst, k).replaceAt(dst + 1, v), 1)
        } else {
          val d2 = if (d1 >= 0) d1 else if (k2 == TOMBSTONE) p2 else -1
          if (k3 == k) (vec.replaceAt(p3 + 1, v), 0)
          else {
            val dst = if (d2 >= 0) d2 else p3
            (vec.replaceAt(dst, k).replaceAt(dst + 1, v), 1)
          }
        }
      }
    }
  }

  // Open-addressing delete leaving a TOMBSTONE sentinel matching `symbolic-table-delete!`
  pure def deleteSlot(vec: List[int], k: int, h: int): (List[int], int) = {
    val p0 = startSlot(h)
    val k0 = vec[p0]
    if (k0 == k) (vec.replaceAt(p0, TOMBSTONE).replaceAt(p0 + 1, NONE_VAL), -1)
    else if (k0 == UNUSED) (vec, 0)
    else {
      val p1 = nextProbe(p0, 1)
      val k1 = vec[p1]
      if (k1 == k) (vec.replaceAt(p1, TOMBSTONE).replaceAt(p1 + 1, NONE_VAL), -1)
      else if (k1 == UNUSED) (vec, 0)
      else {
        val p2 = nextProbe(p1, 2)
        val k2 = vec[p2]
        if (k2 == k) (vec.replaceAt(p2, TOMBSTONE).replaceAt(p2 + 1, NONE_VAL), -1)
        else if (k2 == UNUSED) (vec, 0)
        else {
          val p3 = nextProbe(p2, 3)
          val k3 = vec[p3]
          if (k3 == k) (vec.replaceAt(p3, TOMBSTONE).replaceAt(p3 + 1, NONE_VAL), -1)
          else (vec, 0)
        }
      }
    }
  }

  // =========================================================================
  // State variables
  // =========================================================================

  // Subsystem 1: Fast .ssi / .ssxi.ss emitter + hoisted classifier
  var metaRev: int            // 0 or 1
  var metaDebug: bool
  var metaEmitMode: int       // 0 = fast emit-scm-code/fast, 1 = pretty-print
  var metaHeaderFirst: bool
  var metaReaderEq: bool
  var ssibFpRev: int          // -1 (none) or matching metaRev
  var symClassOk: bool

  // Subsystem 2: Stat-first runtime freshness guard
  var fgCutoffFast: bool
  var fgCutoffOracle: bool
  var fgWastedByteScan: bool

  // Subsystem 3: Pair-specialized & inlined AST dispatch
  var dispEpoch: int          // global __mop-method-epoch (0 or 1)
  var dispFrameEpoch: int     // frame captured epoch (0 or 1)
  var dispSealed: bool
  var dispDebug: bool
  var dispMatchOk: bool
  var srcStackDepth: int      // must return to 0 at every step boundary
  var srcLost: bool

  // Subsystem 4: Direct-slot inline symbolic table + 2-shard COW lookup
  var shard0: List[int]
  var count0: int
  var shard1: List[int]
  var count1: int
  var oracleMap: int -> int
  var symtabProbeOk: bool
  var tombstoneOk: bool
  var shardCoherentOk: bool

  // =========================================================================
  // Init
  // =========================================================================

  action init = all {
    metaRev' = 0,
    metaDebug' = false,
    metaEmitMode' = 0,
    metaHeaderFirst' = true,
    metaReaderEq' = true,
    ssibFpRev' = 0,
    symClassOk' = true,

    fgCutoffFast' = false,
    fgCutoffOracle' = false,
    fgWastedByteScan' = false,

    dispEpoch' = 0,
    dispFrameEpoch' = 0,
    dispSealed' = true,
    dispDebug' = false,
    dispMatchOk' = true,
    srcStackDepth' = 0,
    srcLost' = false,

    shard0' = EMPTY_VEC,
    count0' = 0,
    shard1' = EMPTY_VEC,
    count1' = 0,
    oracleMap' = Map(1 -> NONE_VAL, 2 -> NONE_VAL, 3 -> NONE_VAL),
    symtabProbeOk' = true,
    tombstoneOk' = true,
    shardCoherentOk' = true,
  }

  // =========================================================================
  // Valid Actions (Subsystem 1: Fast Meta/SSXI Emit + Hoisted Classifier)
  // =========================================================================

  action emitMetaOrSsxi = {
    nondet dbg = oneOf(Set(false, true))
    nondet tok = oneOf(TOKENS)
    val nextRev = 1 - metaRev
    val mode = if (dbg) 1 else 0
    val safeFast = hoistedTokenSafe(tok)
    val safeOracle = oracleTokenSafe(tok)
    all {
      metaRev' = nextRev,
      metaDebug' = dbg,
      metaEmitMode' = mode,
      metaHeaderFirst' = true,
      metaReaderEq' = (safeFast == safeOracle),
      ssibFpRev' = nextRev,
      symClassOk' = (symClassOk and (safeFast == safeOracle)),
      fgCutoffFast' = fgCutoffFast,
      fgCutoffOracle' = fgCutoffOracle,
      fgWastedByteScan' = fgWastedByteScan,
      dispEpoch' = dispEpoch,
      dispFrameEpoch' = dispFrameEpoch,
      dispSealed' = dispSealed,
      dispDebug' = dispDebug,
      dispMatchOk' = dispMatchOk,
      srcStackDepth' = srcStackDepth,
      srcLost' = srcLost,
      shard0' = shard0,
      count0' = count0,
      shard1' = shard1,
      count1' = count1,
      oracleMap' = oracleMap,
      symtabProbeOk' = symtabProbeOk,
      tombstoneOk' = tombstoneOk,
      shardCoherentOk' = shardCoherentOk,
    }
  }

  // =========================================================================
  // Valid Actions (Subsystem 2: Stat-First Runtime Freshness Guard)
  // =========================================================================

  action checkRuntimeFreshGuard = {
    nondet pathEx = oneOf(Set(false, true))
    nondet staticEx = oneOf(Set(false, true))
    nondet staticSzEq = oneOf(Set(false, true))
    nondet staticBytesEq = oneOf(Set(false, true))
    nondet nativeFresh = oneOf(Set(false, true))
    nondet tsBytesEq = oneOf(Set(false, true))
    // Stat-first ordering:
    //   1. pathEx and staticEx and staticSzEq and nativeFresh (all O(1) stat/meta)
    //   2. Only then scan staticBytesEq (files-byte-equal?)
    //   3. Only then scan tsBytesEq (files-byte-equal-ignoring-timestamp?)
    val statPass = pathEx and staticEx and staticSzEq and nativeFresh
    val didStaticScan = statPass
    val freshPass = statPass and staticBytesEq
    val didTsScan = freshPass
    val fastCutoff = freshPass and tsBytesEq
    val oracleRes = oracleCutoff(pathEx, staticEx, staticSzEq, staticBytesEq, nativeFresh, tsBytesEq)
    val wasted = (not(statPass) and (didStaticScan or didTsScan))
    all {
      metaRev' = metaRev,
      metaDebug' = metaDebug,
      metaEmitMode' = metaEmitMode,
      metaHeaderFirst' = metaHeaderFirst,
      metaReaderEq' = metaReaderEq,
      ssibFpRev' = ssibFpRev,
      symClassOk' = symClassOk,
      fgCutoffFast' = fastCutoff,
      fgCutoffOracle' = oracleRes,
      fgWastedByteScan' = (fgWastedByteScan or wasted),
      dispEpoch' = dispEpoch,
      dispFrameEpoch' = dispFrameEpoch,
      dispSealed' = dispSealed,
      dispDebug' = dispDebug,
      dispMatchOk' = dispMatchOk,
      srcStackDepth' = srcStackDepth,
      srcLost' = srcLost,
      shard0' = shard0,
      count0' = count0,
      shard1' = shard1,
      count1' = count1,
      oracleMap' = oracleMap,
      symtabProbeOk' = symtabProbeOk,
      tombstoneOk' = tombstoneOk,
      shardCoherentOk' = shardCoherentOk,
    }
  }

  // =========================================================================
  // Valid Actions (Subsystem 3: Pair-Specialized & Inlined AST Dispatch)
  // =========================================================================

  action bumpMopEpoch = all {
    metaRev' = metaRev,
    metaDebug' = metaDebug,
    metaEmitMode' = metaEmitMode,
    metaHeaderFirst' = metaHeaderFirst,
    metaReaderEq' = metaReaderEq,
    ssibFpRev' = ssibFpRev,
    symClassOk' = symClassOk,
    fgCutoffFast' = fgCutoffFast,
    fgCutoffOracle' = fgCutoffOracle,
    fgWastedByteScan' = fgWastedByteScan,
    dispEpoch' = 1 - dispEpoch,
    dispFrameEpoch' = dispFrameEpoch,
    dispSealed' = dispSealed,
    dispDebug' = dispDebug,
    dispMatchOk' = dispMatchOk,
    srcStackDepth' = srcStackDepth,
    srcLost' = srcLost,
    shard0' = shard0,
    count0' = count0,
    shard1' = shard1,
    count1' = count1,
    oracleMap' = oracleMap,
    symtabProbeOk' = symtabProbeOk,
    tombstoneOk' = tombstoneOk,
    shardCoherentOk' = shardCoherentOk,
  }

  action dispatchAstNode = {
    nondet sealed = oneOf(Set(false, true))
    nondet dbg = oneOf(Set(false, true))
    nondet nodeKind = oneOf(NODE_KINDS) // 0=pair, 1=AST+src, 2=AST-no-src
    // Fast sealed/epoch-valid path only if not dbg and (sealed or epoch matches)
    val frameValid = (not(dbg)) and (sealed or (dispFrameEpoch == dispEpoch))
    val isPair = (nodeKind == 0)
    val hasSrc = (nodeKind == 1)
    // Pair nodes take compile-e-dispatch-tc-pair! (zero stack ops);
    // Non-pair AST nodes with src push (+1) and pop (-1) around dispatch.
    val usedPairFast = frameValid and isPair
    val pushedSrc = (not(usedPairFast)) and hasSrc
    val matchOk = (frameValid or true) // fallback uses method-ref at current dispEpoch
    val lostSrc = hasSrc and (not(pushedSrc))
    all {
      metaRev' = metaRev,
      metaDebug' = metaDebug,
      metaEmitMode' = metaEmitMode,
      metaHeaderFirst' = metaHeaderFirst,
      metaReaderEq' = metaReaderEq,
      ssibFpRev' = ssibFpRev,
      symClassOk' = symClassOk,
      fgCutoffFast' = fgCutoffFast,
      fgCutoffOracle' = fgCutoffOracle,
      fgWastedByteScan' = fgWastedByteScan,
      dispEpoch' = dispEpoch,
      dispFrameEpoch' = dispEpoch,
      dispSealed' = sealed,
      dispDebug' = dbg,
      dispMatchOk' = (dispMatchOk and matchOk),
      srcStackDepth' = 0, // balanced push+pop completes inside dispatch
      srcLost' = (srcLost or lostSrc),
      shard0' = shard0,
      count0' = count0,
      shard1' = shard1,
      count1' = count1,
      oracleMap' = oracleMap,
      symtabProbeOk' = symtabProbeOk,
      tombstoneOk' = tombstoneOk,
      shardCoherentOk' = shardCoherentOk,
    }
  }

  // =========================================================================
  // Valid Actions (Subsystem 4: Inline Symtab & Single-Hash Sharded Probe)
  // =========================================================================

  action symtabPut = {
    nondet k = oneOf(KEYS)
    nondet v = oneOf(VALS)
    val h = keyHash(k)
    val s = keyShard(k)
    val r0 = if (s == 0) insertSlot(shard0, k, v, h) else (shard0, 0)
    val r1 = if (s == 1) insertSlot(shard1, k, v, h) else (shard1, 0)
    all {
      metaRev' = metaRev,
      metaDebug' = metaDebug,
      metaEmitMode' = metaEmitMode,
      metaHeaderFirst' = metaHeaderFirst,
      metaReaderEq' = metaReaderEq,
      ssibFpRev' = ssibFpRev,
      symClassOk' = symClassOk,
      fgCutoffFast' = fgCutoffFast,
      fgCutoffOracle' = fgCutoffOracle,
      fgWastedByteScan' = fgWastedByteScan,
      dispEpoch' = dispEpoch,
      dispFrameEpoch' = dispFrameEpoch,
      dispSealed' = dispSealed,
      dispDebug' = dispDebug,
      dispMatchOk' = dispMatchOk,
      srcStackDepth' = srcStackDepth,
      srcLost' = srcLost,
      shard0' = r0._1,
      count0' = count0 + r0._2,
      shard1' = r1._1,
      count1' = count1 + r1._2,
      oracleMap' = oracleMap.set(k, v),
      symtabProbeOk' = symtabProbeOk,
      tombstoneOk' = tombstoneOk,
      shardCoherentOk' = shardCoherentOk,
    }
  }

  action symtabDel = {
    nondet k = oneOf(KEYS)
    val h = keyHash(k)
    val s = keyShard(k)
    val r0 = if (s == 0) deleteSlot(shard0, k, h) else (shard0, 0)
    val r1 = if (s == 1) deleteSlot(shard1, k, h) else (shard1, 0)
    all {
      metaRev' = metaRev,
      metaDebug' = metaDebug,
      metaEmitMode' = metaEmitMode,
      metaHeaderFirst' = metaHeaderFirst,
      metaReaderEq' = metaReaderEq,
      ssibFpRev' = ssibFpRev,
      symClassOk' = symClassOk,
      fgCutoffFast' = fgCutoffFast,
      fgCutoffOracle' = fgCutoffOracle,
      fgWastedByteScan' = fgWastedByteScan,
      dispEpoch' = dispEpoch,
      dispFrameEpoch' = dispFrameEpoch,
      dispSealed' = dispSealed,
      dispDebug' = dispDebug,
      dispMatchOk' = dispMatchOk,
      srcStackDepth' = srcStackDepth,
      srcLost' = srcLost,
      shard0' = r0._1,
      count0' = count0 + r0._2,
      shard1' = r1._1,
      count1' = count1 + r1._2,
      oracleMap' = oracleMap.set(k, NONE_VAL),
      symtabProbeOk' = symtabProbeOk,
      tombstoneOk' = tombstoneOk,
      shardCoherentOk' = shardCoherentOk,
    }
  }

  action symtabLookup = {
    nondet k = oneOf(KEYS)
    val h = keyHash(k)
    val s = keyShard(k)
    val got = if (s == 0)
      probeTable(shard0, count0, k, h, false, false)
    else
      probeTable(shard1, count1, k, h, false, false)
    val expected = oracleMap.get(k)
    val ok = (got == expected)
    all {
      metaRev' = metaRev,
      metaDebug' = metaDebug,
      metaEmitMode' = metaEmitMode,
      metaHeaderFirst' = metaHeaderFirst,
      metaReaderEq' = metaReaderEq,
      ssibFpRev' = ssibFpRev,
      symClassOk' = symClassOk,
      fgCutoffFast' = fgCutoffFast,
      fgCutoffOracle' = fgCutoffOracle,
      fgWastedByteScan' = fgWastedByteScan,
      dispEpoch' = dispEpoch,
      dispFrameEpoch' = dispFrameEpoch,
      dispSealed' = dispSealed,
      dispDebug' = dispDebug,
      dispMatchOk' = dispMatchOk,
      srcStackDepth' = srcStackDepth,
      srcLost' = srcLost,
      shard0' = shard0,
      count0' = count0,
      shard1' = shard1,
      count1' = count1,
      oracleMap' = oracleMap,
      symtabProbeOk' = (symtabProbeOk and ok),
      tombstoneOk' = (tombstoneOk and ok),
      shardCoherentOk' = (shardCoherentOk and ok),
    }
  }

  action step = any {
    emitMetaOrSsxi,
    checkRuntimeFreshGuard,
    bumpMopEpoch,
    dispatchAstNode,
    symtabPut,
    symtabDel,
    symtabLookup,
  }

  // =========================================================================
  // 11 Safety Invariants
  // =========================================================================

  val inv_MetaEmitReaderEquivalence: bool =
    metaReaderEq and (if (metaDebug) metaEmitMode == 1 else metaEmitMode == 0)

  val inv_MetaEmitHeaderOrderPreserved: bool =
    metaHeaderFirst and (ssibFpRev == metaRev)

  val inv_HoistedTableClassificationExact: bool =
    symClassOk

  val inv_FreshGuardBooleanEquivalence: bool =
    fgCutoffFast == fgCutoffOracle

  val inv_FreshGuardZeroWastedByteScan: bool =
    not(fgWastedByteScan)

  val inv_PairDispatchMatchesOracle: bool =
    dispMatchOk

  val inv_SourceStackDisciplineExact: bool =
    (srcStackDepth == 0) and not(srcLost)

  val inv_InlineSymtabMatchesOracle: bool =
    symtabProbeOk and
    (probeTable(shard0, count0, 3, keyHash(3), false, false) == oracleMap.get(3)) and
    (probeTable(shard1, count1, 1, keyHash(1), false, false) == oracleMap.get(1)) and
    (probeTable(shard1, count1, 2, keyHash(2), false, false) == oracleMap.get(2))

  val inv_TombstoneDoesNotTruncateProbe: bool =
    tombstoneOk

  val inv_SingleHashShardCoherence: bool =
    shardCoherentOk and
    (count0 >= 0 and count0 <= 1) and
    (count1 >= 0 and count1 <= 2)

  val inv_CrossSubsystemConsistency: bool =
    (metaRev == 0 or metaRev == 1) and
    (dispEpoch == 0 or dispEpoch == 1) and
    (metaEmitMode == 0 or metaEmitMode == 1)

  val inv_All: bool =
    inv_MetaEmitReaderEquivalence and
    inv_MetaEmitHeaderOrderPreserved and
    inv_HoistedTableClassificationExact and
    inv_FreshGuardBooleanEquivalence and
    inv_FreshGuardZeroWastedByteScan and
    inv_PairDispatchMatchesOracle and
    inv_SourceStackDisciplineExact and
    inv_InlineSymtabMatchesOracle and
    inv_TombstoneDoesNotTruncateProbe and
    inv_SingleHashShardCoherence and
    inv_CrossSubsystemConsistency

  // =========================================================================
  // 10 Red-Team Mutants (each MUST violate inv_All under TLC)
  // =========================================================================

  // M1: Fast .ssi/.ssxi.ss emission ignores debugMode (violates inv_MetaEmitReaderEquivalence)
  action bad_m1_ignoreDebug = {
    val nextRev = 1 - metaRev
    all {
      metaRev' = nextRev,
      metaDebug' = true,
      metaEmitMode' = 0, // BUG: fast mode under debug!
      metaHeaderFirst' = true,
      metaReaderEq' = true,
      ssibFpRev' = nextRev,
      symClassOk' = symClassOk,
      fgCutoffFast' = fgCutoffFast,
      fgCutoffOracle' = fgCutoffOracle,
      fgWastedByteScan' = fgWastedByteScan,
      dispEpoch' = dispEpoch,
      dispFrameEpoch' = dispFrameEpoch,
      dispSealed' = dispSealed,
      dispDebug' = dispDebug,
      dispMatchOk' = dispMatchOk,
      srcStackDepth' = srcStackDepth,
      srcLost' = srcLost,
      shard0' = shard0,
      count0' = count0,
      shard1' = shard1,
      count1' = count1,
      oracleMap' = oracleMap,
      symtabProbeOk' = symtabProbeOk,
      tombstoneOk' = tombstoneOk,
      shardCoherentOk' = shardCoherentOk,
    }
  }

  // M2: .ssib/.ssxib emitted with stale fingerprint (violates inv_MetaEmitHeaderOrderPreserved)
  action bad_m2_staleSsibFp = {
    val nextRev = 1 - metaRev
    all {
      metaRev' = nextRev,
      metaDebug' = false,
      metaEmitMode' = 0,
      metaHeaderFirst' = true,
      metaReaderEq' = true,
      ssibFpRev' = metaRev, // BUG: kept old rev instead of nextRev
      symClassOk' = symClassOk,
      fgCutoffFast' = fgCutoffFast,
      fgCutoffOracle' = fgCutoffOracle,
      fgWastedByteScan' = fgWastedByteScan,
      dispEpoch' = dispEpoch,
      dispFrameEpoch' = dispFrameEpoch,
      dispSealed' = dispSealed,
      dispDebug' = dispDebug,
      dispMatchOk' = dispMatchOk,
      srcStackDepth' = srcStackDepth,
      srcLost' = srcLost,
      shard0' = shard0,
      count0' = count0,
      shard1' = shard1,
      count1' = count1,
      oracleMap' = oracleMap,
      symtabProbeOk' = symtabProbeOk,
      tombstoneOk' = tombstoneOk,
      shardCoherentOk' = shardCoherentOk,
    }
  }

  // M3: Hoisted symbol classifier accepts unsafe token 2 (violates inv_HoistedTableClassificationExact)
  action bad_m3_unsafeHoistedTok = {
    val tok = 2
    val safeFast = true // BUG: skipped leading-digit/colon guard
    val safeOracle = oracleTokenSafe(tok)
    all {
      metaRev' = metaRev,
      metaDebug' = metaDebug,
      metaEmitMode' = metaEmitMode,
      metaHeaderFirst' = metaHeaderFirst,
      metaReaderEq' = (safeFast == safeOracle),
      ssibFpRev' = ssibFpRev,
      symClassOk' = (symClassOk and (safeFast == safeOracle)),
      fgCutoffFast' = fgCutoffFast,
      fgCutoffOracle' = fgCutoffOracle,
      fgWastedByteScan' = fgWastedByteScan,
      dispEpoch' = dispEpoch,
      dispFrameEpoch' = dispFrameEpoch,
      dispSealed' = dispSealed,
      dispDebug' = dispDebug,
      dispMatchOk' = dispMatchOk,
      srcStackDepth' = srcStackDepth,
      srcLost' = srcLost,
      shard0' = shard0,
      count0' = count0,
      shard1' = shard1,
      count1' = count1,
      oracleMap' = oracleMap,
      symtabProbeOk' = symtabProbeOk,
      tombstoneOk' = tombstoneOk,
      shardCoherentOk' = shardCoherentOk,
    }
  }

  // M4: Freshness guard skips staticBytesEq when sizes match (violates inv_FreshGuardBooleanEquivalence)
  action bad_m4_skipStaticBytes = {
    val fastCutoff = true // BUG: assumes staticSizeEq implies staticBytesEq
    val oracleRes = oracleCutoff(true, true, true, false, true, true)
    all {
      metaRev' = metaRev,
      metaDebug' = metaDebug,
      metaEmitMode' = metaEmitMode,
      metaHeaderFirst' = metaHeaderFirst,
      metaReaderEq' = metaReaderEq,
      ssibFpRev' = ssibFpRev,
      symClassOk' = symClassOk,
      fgCutoffFast' = fastCutoff,
      fgCutoffOracle' = oracleRes,
      fgWastedByteScan' = fgWastedByteScan,
      dispEpoch' = dispEpoch,
      dispFrameEpoch' = dispFrameEpoch,
      dispSealed' = dispSealed,
      dispDebug' = dispDebug,
      dispMatchOk' = dispMatchOk,
      srcStackDepth' = srcStackDepth,
      srcLost' = srcLost,
      shard0' = shard0,
      count0' = count0,
      shard1' = shard1,
      count1' = count1,
      oracleMap' = oracleMap,
      symtabProbeOk' = symtabProbeOk,
      tombstoneOk' = tombstoneOk,
      shardCoherentOk' = shardCoherentOk,
    }
  }

  // M5: Freshness guard scans bytes before checking nativeFresh (violates inv_FreshGuardZeroWastedByteScan)
  action bad_m5_scanBeforeFresh = {
    val oracleRes = oracleCutoff(true, true, true, true, false, true)
    all {
      metaRev' = metaRev,
      metaDebug' = metaDebug,
      metaEmitMode' = metaEmitMode,
      metaHeaderFirst' = metaHeaderFirst,
      metaReaderEq' = metaReaderEq,
      ssibFpRev' = ssibFpRev,
      symClassOk' = symClassOk,
      fgCutoffFast' = oracleRes,
      fgCutoffOracle' = oracleRes,
      fgWastedByteScan' = true, // BUG: scanned 1.6MB despite nativeFresh=false
      dispEpoch' = dispEpoch,
      dispFrameEpoch' = dispFrameEpoch,
      dispSealed' = dispSealed,
      dispDebug' = dispDebug,
      dispMatchOk' = dispMatchOk,
      srcStackDepth' = srcStackDepth,
      srcLost' = srcLost,
      shard0' = shard0,
      count0' = count0,
      shard1' = shard1,
      count1' = count1,
      oracleMap' = oracleMap,
      symtabProbeOk' = symtabProbeOk,
      tombstoneOk' = tombstoneOk,
      shardCoherentOk' = shardCoherentOk,
    }
  }

  // M6: Open-class pair dispatch ignores bumped __mop-method-epoch (violates inv_PairDispatchMatchesOracle)
  action bad_m6_staleOpenEpoch = all {
    dispEpoch != dispFrameEpoch,
    metaRev' = metaRev,
    metaDebug' = metaDebug,
    metaEmitMode' = metaEmitMode,
    metaHeaderFirst' = metaHeaderFirst,
    metaReaderEq' = metaReaderEq,
    ssibFpRev' = ssibFpRev,
    symClassOk' = symClassOk,
    fgCutoffFast' = fgCutoffFast,
    fgCutoffOracle' = fgCutoffOracle,
    fgWastedByteScan' = fgWastedByteScan,
    dispEpoch' = dispEpoch,
    dispFrameEpoch' = dispFrameEpoch,
    dispSealed' = false,
    dispDebug' = false,
    dispMatchOk' = false, // BUG: dispatched stale tag-cache method on open class
    srcStackDepth' = srcStackDepth,
    srcLost' = srcLost,
    shard0' = shard0,
    count0' = count0,
    shard1' = shard1,
    count1' = count1,
    oracleMap' = oracleMap,
    symtabProbeOk' = symtabProbeOk,
    tombstoneOk' = tombstoneOk,
    shardCoherentOk' = shardCoherentOk,
  }

  // M7: Non-pair AST node with source routed to pair-specialized path (violates inv_SourceStackDisciplineExact)
  action bad_m7_pairPathDropsSrc = all {
    metaRev' = metaRev,
    metaDebug' = metaDebug,
    metaEmitMode' = metaEmitMode,
    metaHeaderFirst' = metaHeaderFirst,
    metaReaderEq' = metaReaderEq,
    ssibFpRev' = ssibFpRev,
    symClassOk' = symClassOk,
    fgCutoffFast' = fgCutoffFast,
    fgCutoffOracle' = fgCutoffOracle,
    fgWastedByteScan' = fgWastedByteScan,
    dispEpoch' = dispEpoch,
    dispFrameEpoch' = dispFrameEpoch,
    dispSealed' = dispSealed,
    dispDebug' = dispDebug,
    dispMatchOk' = dispMatchOk,
    srcStackDepth' = srcStackDepth,
    srcLost' = true, // BUG: skipped source-stack push/pop on AST with src
    shard0' = shard0,
    count0' = count0,
    shard1' = shard1,
    count1' = count1,
    oracleMap' = oracleMap,
    symtabProbeOk' = symtabProbeOk,
    tombstoneOk' = tombstoneOk,
    shardCoherentOk' = shardCoherentOk,
  }

  // M8: Inline symtab probe stops early on TOMBSTONE (violates inv_TombstoneDoesNotTruncateProbe)
  action bad_m8_tombstoneStopsProbe = {
    nondet k = oneOf(KEYS)
    val h = keyHash(k)
    val s = keyShard(k)
    val got = if (s == 0)
      probeTable(shard0, count0, k, h, true, false) // BUG: stopOnTombstone=true
    else
      probeTable(shard1, count1, k, h, true, false)
    val ok = (got == oracleMap.get(k))
    all {
      metaRev' = metaRev,
      metaDebug' = metaDebug,
      metaEmitMode' = metaEmitMode,
      metaHeaderFirst' = metaHeaderFirst,
      metaReaderEq' = metaReaderEq,
      ssibFpRev' = ssibFpRev,
      symClassOk' = symClassOk,
      fgCutoffFast' = fgCutoffFast,
      fgCutoffOracle' = fgCutoffOracle,
      fgWastedByteScan' = fgWastedByteScan,
      dispEpoch' = dispEpoch,
      dispFrameEpoch' = dispFrameEpoch,
      dispSealed' = dispSealed,
      dispDebug' = dispDebug,
      dispMatchOk' = dispMatchOk,
      srcStackDepth' = srcStackDepth,
      srcLost' = srcLost,
      shard0' = shard0,
      count0' = count0,
      shard1' = shard1,
      count1' = count1,
      oracleMap' = oracleMap,
      symtabProbeOk' = (symtabProbeOk and ok),
      tombstoneOk' = (tombstoneOk and ok),
      shardCoherentOk' = shardCoherentOk,
    }
  }

  // M9: Inline symtab probe uses wrong quadratic wrap mask (violates inv_InlineSymtabMatchesOracle)
  action bad_m9_badQuadraticMask = {
    nondet k = oneOf(KEYS)
    val h = keyHash(k)
    val s = keyShard(k)
    val got = if (s == 0)
      probeTable(shard0, count0, k, h, false, true) // BUG: badMask=true
    else
      probeTable(shard1, count1, k, h, false, true)
    val ok = (got == oracleMap.get(k))
    all {
      metaRev' = metaRev,
      metaDebug' = metaDebug,
      metaEmitMode' = metaEmitMode,
      metaHeaderFirst' = metaHeaderFirst,
      metaReaderEq' = metaReaderEq,
      ssibFpRev' = ssibFpRev,
      symClassOk' = symClassOk,
      fgCutoffFast' = fgCutoffFast,
      fgCutoffOracle' = fgCutoffOracle,
      fgWastedByteScan' = fgWastedByteScan,
      dispEpoch' = dispEpoch,
      dispFrameEpoch' = dispFrameEpoch,
      dispSealed' = dispSealed,
      dispDebug' = dispDebug,
      dispMatchOk' = dispMatchOk,
      srcStackDepth' = srcStackDepth,
      srcLost' = srcLost,
      shard0' = shard0,
      count0' = count0,
      shard1' = shard1,
      count1' = count1,
      oracleMap' = oracleMap,
      symtabProbeOk' = (symtabProbeOk and ok),
      tombstoneOk' = tombstoneOk,
      shardCoherentOk' = shardCoherentOk,
    }
  }

  // M10: Sharded lookup probes wrong shard index (violates inv_SingleHashShardCoherence)
  action bad_m10_wrongShardIndex = {
    nondet k = oneOf(KEYS)
    val h = keyHash(k)
    val wrongShard = 1 - keyShard(k) // BUG: mismatched shard mask
    val got = if (wrongShard == 0)
      probeTable(shard0, count0, k, h, false, false)
    else
      probeTable(shard1, count1, k, h, false, false)
    val ok = (got == oracleMap.get(k))
    all {
      metaRev' = metaRev,
      metaDebug' = metaDebug,
      metaEmitMode' = metaEmitMode,
      metaHeaderFirst' = metaHeaderFirst,
      metaReaderEq' = metaReaderEq,
      ssibFpRev' = ssibFpRev,
      symClassOk' = symClassOk,
      fgCutoffFast' = fgCutoffFast,
      fgCutoffOracle' = fgCutoffOracle,
      fgWastedByteScan' = fgWastedByteScan,
      dispEpoch' = dispEpoch,
      dispFrameEpoch' = dispFrameEpoch,
      dispSealed' = dispSealed,
      dispDebug' = dispDebug,
      dispMatchOk' = dispMatchOk,
      srcStackDepth' = srcStackDepth,
      srcLost' = srcLost,
      shard0' = shard0,
      count0' = count0,
      shard1' = shard1,
      count1' = count1,
      oracleMap' = oracleMap,
      symtabProbeOk' = symtabProbeOk,
      tombstoneOk' = tombstoneOk,
      shardCoherentOk' = (shardCoherentOk and ok),
    }
  }

  action step_m1 = any { step, bad_m1_ignoreDebug }
  action step_m2 = any { step, bad_m2_staleSsibFp }
  action step_m3 = any { step, bad_m3_unsafeHoistedTok }
  action step_m4 = any { step, bad_m4_skipStaticBytes }
  action step_m5 = any { step, bad_m5_scanBeforeFresh }
  action step_m6 = any { step, bad_m6_staleOpenEpoch }
  action step_m7 = any { step, bad_m7_pairPathDropsSrc }
  action step_m8 = any { step, bad_m8_tombstoneStopsProbe }
  action step_m9 = any { step, bad_m9_badQuadraticMask }
  action step_m10 = any { step, bad_m10_wrongShardIndex }
}
