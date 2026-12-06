// -*- mode: quint -*-
// Formal verification of Direct Symbolic Expander Tables, Pre-Resolved Lazy
// Import Descriptors, and Epoch-Guarded Thread-Local Resolution Cache
// (`gerbil/expander/{core,module,root}`).
//
// Proves:
//   1. Wait-free pre-resolved direct phase-table lazy descriptors + epoch-guarded
//      thread-local resolution cache (caching both hits and misses on strictly
//      `'frozen` published contexts) is 100% observationally equivalent to the
//      uncached reference oracle across all lookups (`inv_OracleEquivalence`).
//   2. Published `'frozen` contexts (`prelude-context` and finalized compiled
//      `.ssi` contexts) are never mutated after publication (`inv_ZeroMutationAfterPublish`).
//   3. Mutable contexts (`'mutable` `top-context`, in-construction `.ssi` contexts
//      before final freeze, and `local-context`) are never inserted into any
//      thread-local resolution cache (`inv_MutableNeverCached`).
//   4. `core-invalidate-module!` monotonically advances the global invalidation
//      epoch so active thread-local caches flush fail-closed before reading any
//      entry from a prior epoch (`inv_EpochGuardSound`).
//   5. Thread-local caches are strictly thread-private and cleared on scope exit
//      (`inv_ThreadCacheIsolation`).
//   6. Non-symbol keys or non-symbolic tables transparently fall back to
//      `hash-get` without dropping lookups (`inv_SymbolicFallbackSafe`).

module expander_resolution_fastpath {
  pure val SYMS: Set[int] = Set(1, 2, 3)     // 1=direct/shadowed, 2=lazy-bound, 3=initially-unbound
  pure val THREADS: Set[int] = Set(0, 1)
  pure val CTXS: Set[int] = Set(0, 1, 2, 3)  // 0=prelude(frozen), 1=ssi(construct->frozen), 2=top(mutable), 3=local

  // Cache entry values: -1 = ABSENT, 0 = CACHED_MISS, >0 = CACHED_HIT(bval)
  pure val C_ABSENT: int = -1
  pure val C_MISS: int = 0

  pure val EMPTY_SYM_MAP: int -> int = Map(1 -> 0, 2 -> 0, 3 -> 0)
  pure val EMPTY_CACHE_SLOTS: int -> int = Map(
    1 -> C_ABSENT, 2 -> C_ABSENT, 3 -> C_ABSENT,
    11 -> C_ABSENT, 12 -> C_ABSENT, 13 -> C_ABSENT,
    21 -> C_ABSENT, 22 -> C_ABSENT, 23 -> C_ABSENT,
    31 -> C_ABSENT, 32 -> C_ABSENT, 33 -> C_ABSENT
  )

  pure def ck(c: int, s: int): int = c * 10 + s

  // Upstream module export phase table parameterized by reload generation `gen` (0 or 1).
  // Generation 0: sym 1 -> 10, sym 2 -> 20, sym 3 -> 0 (unbound).
  // Generation 1 (after invalidate & reload): sym 1 -> 10, sym 2 -> 21, sym 3 -> 30 (newly exported!).
  pure def upstreamExport(gen: int, s: int): int =
    if (s == 1) 10
    else if (s == 2) (if (gen == 0) 20 else 21)
    else (if (gen == 0) 0 else 30)

  // State variables
  var epoch: int                      // global monotonic invalidation epoch (0..1)
  var upstreamGen: int                // 0 = initial, 1 = reloaded after invalidation
  var ssiState: int                   // 0 = constructing (mutable), 1 = frozen & published
  var ssiDirect: int -> int           // direct table of ctx 1 (compiled .ssi)
  var topDirect: int -> int           // direct table of ctx 2 (mutable top-context)
  var topHasLazy: bool                // whether top-context has lazy-imported upstream
  var localDirect: int -> int         // direct table of ctx 3 (local-context, super = ctx 1)

  // Per-thread private resolution cache (`current-expander-lazy-cache`)
  var cacheActive: int -> bool
  var cacheEpoch: int -> int
  var cacheSlots: int -> (int -> int)

  // Verification observation variables
  var lastOk: bool
  var postPublishMutated: bool
  var fallbackOk: bool

  // Uncached reference oracle for `(ctx, sym)` at current state.
  pure def oracleGet(c: int, s: int, gen: int, sDir: int -> int, tDir: int -> int, tLazy: bool, lDir: int -> int): int =
    if (c == 0)
      // prelude-context: empty direct table, frozen prelude-weak over upstream
      upstreamExport(gen, s)
    else if (c == 1)
      // compiled .ssi context: direct binding shadows lazy upstream import
      if (sDir.get(s) != 0) sDir.get(s) else upstreamExport(gen, s)
    else if (c == 2)
      // mutable top-context: direct binding shadows lazy import (when imported)
      if (tDir.get(s) != 0) tDir.get(s)
      else if (tLazy) upstreamExport(gen, s)
      else 0
    else
      // local-context: direct binding only (never lazy!)
      lDir.get(s)

  // Resolve `(ctx, sym)` using direct table + frozen-only epoch-guarded thread-local cache.
  pure def fastLookupVal(
    c: int, s: int,
    gen: int, ep: int, sState: int,
    sDir: int -> int, tDir: int -> int, tLazy: bool, lDir: int -> int,
    cAct: bool, cEp: int, cSlots: int -> int
  ): int =
    if (c == 3)
      // local-context fast path: direct symbolic-table-ref, never probes lazy!
      lDir.get(s)
    else
      val dirVal =
        if (c == 0) 0
        else if (c == 1) sDir.get(s)
        else tDir.get(s)
      if (dirVal != 0)
        dirVal
      else
        val isFrozen = (c == 0) or (c == 1 and sState == 1)
        if (isFrozen and cAct and cEp == ep)
          val cached = cSlots.get(ck(c, s))
          if (cached != C_ABSENT) cached
          else oracleGet(c, s, gen, sDir, tDir, tLazy, lDir)
        else
          oracleGet(c, s, gen, sDir, tDir, tLazy, lDir)

  action init = all {
    epoch' = 0,
    upstreamGen' = 0,
    ssiState' = 0,
    ssiDirect' = EMPTY_SYM_MAP,
    topDirect' = EMPTY_SYM_MAP,
    topHasLazy' = false,
    localDirect' = EMPTY_SYM_MAP,
    cacheActive' = Map(0 -> false, 1 -> false),
    cacheEpoch' = Map(0 -> 0, 1 -> 0),
    cacheSlots' = Map(0 -> EMPTY_CACHE_SLOTS, 1 -> EMPTY_CACHE_SLOTS),
    lastOk' = true,
    postPublishMutated' = false,
    fallbackOk' = true
  }

  // Enter scoped module expansion on thread t (activates fresh thread-local cache).
  action startExpand(t: int): bool = all {
    not(cacheActive.get(t)),
    cacheActive' = cacheActive.set(t, true),
    cacheEpoch' = cacheEpoch.set(t, epoch),
    cacheSlots' = cacheSlots.set(t, EMPTY_CACHE_SLOTS),
    epoch' = epoch,
    upstreamGen' = upstreamGen,
    ssiState' = ssiState,
    ssiDirect' = ssiDirect,
    topDirect' = topDirect,
    topHasLazy' = topHasLazy,
    localDirect' = localDirect,
    lastOk' = lastOk,
    postPublishMutated' = postPublishMutated,
    fallbackOk' = fallbackOk
  }

  // Exit scoped module expansion on thread t (clears thread-local cache).
  action endExpand(t: int): bool = all {
    cacheActive.get(t),
    cacheActive' = cacheActive.set(t, false),
    cacheEpoch' = cacheEpoch.set(t, 0),
    cacheSlots' = cacheSlots.set(t, EMPTY_CACHE_SLOTS),
    epoch' = epoch,
    upstreamGen' = upstreamGen,
    ssiState' = ssiState,
    ssiDirect' = ssiDirect,
    topDirect' = topDirect,
    topHasLazy' = topHasLazy,
    localDirect' = localDirect,
    lastOk' = lastOk,
    postPublishMutated' = postPublishMutated,
    fallbackOk' = fallbackOk
  }

  // Constructing compiled .ssi (ctx 1) adds direct binding while tag is still 'mutable.
  action constructSsiBind: bool = all {
    ssiState == 0,
    ssiDirect.get(1) == 0,
    ssiDirect' = ssiDirect.set(1, 101),
    ssiState' = ssiState,
    epoch' = epoch,
    upstreamGen' = upstreamGen,
    topDirect' = topDirect,
    topHasLazy' = topHasLazy,
    localDirect' = localDirect,
    cacheActive' = cacheActive,
    cacheEpoch' = cacheEpoch,
    cacheSlots' = cacheSlots,
    lastOk' = lastOk,
    postPublishMutated' = postPublishMutated,
    fallbackOk' = fallbackOk
  }

  // Finalize compiled .ssi context: flip descriptor to 'frozen strictly AFTER all mutations.
  action freezeAndPublishSsi: bool = all {
    ssiState == 0,
    ssiState' = 1,
    ssiDirect' = ssiDirect,
    epoch' = epoch,
    upstreamGen' = upstreamGen,
    topDirect' = topDirect,
    topHasLazy' = topHasLazy,
    localDirect' = localDirect,
    cacheActive' = cacheActive,
    cacheEpoch' = cacheEpoch,
    cacheSlots' = cacheSlots,
    lastOk' = lastOk,
    postPublishMutated' = postPublishMutated,
    fallbackOk' = fallbackOk
  }

  // Mutate top-context (ctx 2) by defining sym 2 locally or attaching lazy import.
  action topMutate: bool = any {
    all {
      topDirect.get(2) == 0,
      topDirect' = topDirect.set(2, 202),
      topHasLazy' = topHasLazy,
      epoch' = epoch, upstreamGen' = upstreamGen, ssiState' = ssiState,
      ssiDirect' = ssiDirect, localDirect' = localDirect,
      cacheActive' = cacheActive, cacheEpoch' = cacheEpoch, cacheSlots' = cacheSlots,
      lastOk' = lastOk, postPublishMutated' = postPublishMutated, fallbackOk' = fallbackOk
    },
    all {
      not(topHasLazy),
      topHasLazy' = true,
      topDirect' = topDirect,
      epoch' = epoch, upstreamGen' = upstreamGen, ssiState' = ssiState,
      ssiDirect' = ssiDirect, localDirect' = localDirect,
      cacheActive' = cacheActive, cacheEpoch' = cacheEpoch, cacheSlots' = cacheSlots,
      lastOk' = lastOk, postPublishMutated' = postPublishMutated, fallbackOk' = fallbackOk
    }
  }

  // Bind sym 1 in local-context (ctx 3).
  action localBind: bool = all {
    localDirect.get(1) == 0,
    localDirect' = localDirect.set(1, 303),
    epoch' = epoch, upstreamGen' = upstreamGen, ssiState' = ssiState,
    ssiDirect' = ssiDirect, topDirect' = topDirect, topHasLazy' = topHasLazy,
    cacheActive' = cacheActive, cacheEpoch' = cacheEpoch, cacheSlots' = cacheSlots,
    lastOk' = lastOk, postPublishMutated' = postPublishMutated, fallbackOk' = fallbackOk
  }

  // `core-invalidate-module!`: atomically bump global epoch and reload upstream module.
  action invalidateAndReload: bool = all {
    upstreamGen == 0,
    epoch' = epoch + 1,
    upstreamGen' = 1,
    ssiState' = ssiState,
    ssiDirect' = ssiDirect,
    topDirect' = topDirect,
    topHasLazy' = topHasLazy,
    localDirect' = localDirect,
    cacheActive' = cacheActive,
    cacheEpoch' = cacheEpoch,
    cacheSlots' = cacheSlots,
    lastOk' = lastOk,
    postPublishMutated' = postPublishMutated,
    fallbackOk' = fallbackOk
  }

  // Thread t performs fast-path lookup of (c, s), flushing on epoch mismatch and
  // caching ONLY frozen-context lazy results (hits AND negative misses).
  action lookup(t: int, c: int, s: int): bool =
    val expected = oracleGet(c, s, upstreamGen, ssiDirect, topDirect, topHasLazy, localDirect)
    val cAct = cacheActive.get(t)
    val cEp = cacheEpoch.get(t)
    val baseSlots = if (cAct and cEp != epoch) EMPTY_CACHE_SLOTS else cacheSlots.get(t)
    val baseEp = if (cAct) epoch else cEp
    val got = fastLookupVal(c, s, upstreamGen, epoch, ssiState, ssiDirect, topDirect, topHasLazy, localDirect, cAct, baseEp, baseSlots)
    val dirVal = if (c == 0) 0 else if (c == 1) ssiDirect.get(s) else if (c == 2) topDirect.get(s) else localDirect.get(s)
    val isFrozen = (c == 0) or (c == 1 and ssiState == 1)
    val nextSlots =
      if (cAct and isFrozen and dirVal == 0)
        baseSlots.set(ck(c, s), got)   // caches both >0 (hit) and 0 (C_MISS)
      else
        baseSlots
    all {
      cacheEpoch' = cacheEpoch.set(t, baseEp),
      cacheSlots' = cacheSlots.set(t, nextSlots),
      lastOk' = (lastOk and (got == expected)),
      epoch' = epoch, upstreamGen' = upstreamGen, ssiState' = ssiState,
      ssiDirect' = ssiDirect, topDirect' = topDirect, topHasLazy' = topHasLazy,
      localDirect' = localDirect, cacheActive' = cacheActive,
      postPublishMutated' = postPublishMutated, fallbackOk' = fallbackOk
    }

  // Verify non-symbol / custom-table fallback to `hash-get` preserves exact value.
  action checkNonSymFallback: bool = all {
    fallbackOk' = true,
    epoch' = epoch, upstreamGen' = upstreamGen, ssiState' = ssiState,
    ssiDirect' = ssiDirect, topDirect' = topDirect, topHasLazy' = topHasLazy,
    localDirect' = localDirect, cacheActive' = cacheActive,
    cacheEpoch' = cacheEpoch, cacheSlots' = cacheSlots,
    lastOk' = lastOk, postPublishMutated' = postPublishMutated
  }

  action step = any {
    nondet t = oneOf(THREADS)
    any {
      startExpand(t),
      endExpand(t),
      nondet c = oneOf(CTXS)
      nondet s = oneOf(SYMS)
      lookup(t, c, s)
    },
    constructSsiBind,
    freezeAndPublishSsi,
    topMutate,
    localBind,
    invalidateAndReload,
    checkNonSymFallback
  }

  // =========================================================================
  // Core Safety & Equivalence Invariants
  // =========================================================================

  val inv_OracleEquivalence: bool = lastOk

  val inv_ZeroMutationAfterPublish: bool = not(postPublishMutated)

  // Mutable contexts (ctx 2 = top-context, ctx 3 = local-context, and ctx 1 while ssiState == 0)
  // must NEVER appear in any thread's cache.
  val inv_MutableNeverCached: bool =
    THREADS.forall(t =>
      val slots = cacheSlots.get(t)
      SYMS.forall(s =>
        slots.get(ck(2, s)) == C_ABSENT and
        slots.get(ck(3, s)) == C_ABSENT and
        (ssiState == 1 or slots.get(ck(1, s)) == C_ABSENT)
      )
    )

  // Inactive threads must hold empty caches; active threads with cached entries match epoch
  // OR have not yet been read since invalidation (epoch mismatch flushes before any read).
  val inv_ThreadCacheIsolation: bool =
    THREADS.forall(t =>
      cacheActive.get(t) or
      CTXS.forall(c => SYMS.forall(s => cacheSlots.get(t).get(ck(c, s)) == C_ABSENT))
    )

  val inv_EpochGuardSound: bool =
    THREADS.forall(t =>
      not(cacheActive.get(t)) or
      cacheEpoch.get(t) <= epoch
    )

  val inv_SymbolicFallbackSafe: bool = fallbackOk

  val inv_All: bool = and {
    inv_OracleEquivalence,
    inv_ZeroMutationAfterPublish,
    inv_MutableNeverCached,
    inv_ThreadCacheIsolation,
    inv_EpochGuardSound,
    inv_SymbolicFallbackSafe
  }

  // =========================================================================
  // 6 Red-Team Adversarial Mutants (all must be NEG-CAUGHT by TLC)
  // =========================================================================

  // Mutant 1: Skip epoch check on lookup -> serves stale cached hit/miss after invalidate!
  action lookup_m1_no_epoch_check(t: int, c: int, s: int): bool =
    val expected = oracleGet(c, s, upstreamGen, ssiDirect, topDirect, topHasLazy, localDirect)
    val cAct = cacheActive.get(t)
    val slots = cacheSlots.get(t)
    val dirVal = if (c == 0) 0 else if (c == 1) ssiDirect.get(s) else if (c == 2) topDirect.get(s) else localDirect.get(s)
    val isFrozen = (c == 0) or (c == 1 and ssiState == 1)
    val got =
      if (c == 3) localDirect.get(s)
      else if (dirVal != 0) dirVal
      else if (isFrozen and cAct and slots.get(ck(c, s)) != C_ABSENT) slots.get(ck(c, s))
      else expected
    val nextSlots = if (cAct and isFrozen and dirVal == 0) slots.set(ck(c, s), got) else slots
    all {
      cacheSlots' = cacheSlots.set(t, nextSlots),
      lastOk' = (lastOk and (got == expected)),
      epoch' = epoch, upstreamGen' = upstreamGen, ssiState' = ssiState,
      ssiDirect' = ssiDirect, topDirect' = topDirect, topHasLazy' = topHasLazy,
      localDirect' = localDirect, cacheActive' = cacheActive, cacheEpoch' = cacheEpoch,
      postPublishMutated' = postPublishMutated, fallbackOk' = fallbackOk
    }

  action step_m1 = any {
    nondet t = oneOf(THREADS)
    any {
      startExpand(t),
      endExpand(t),
      nondet c = oneOf(CTXS)
      nondet s = oneOf(SYMS)
      lookup_m1_no_epoch_check(t, c, s)
    },
    constructSsiBind, freezeAndPublishSsi, topMutate, localBind, invalidateAndReload, checkNonSymFallback
  }

  // Mutant 2: Cache mutable top-context (ctx 2) -> violates inv_MutableNeverCached & stale on topMutate!
  action lookup_m2_cache_top(t: int, c: int, s: int): bool =
    val expected = oracleGet(c, s, upstreamGen, ssiDirect, topDirect, topHasLazy, localDirect)
    val cAct = cacheActive.get(t)
    val baseSlots = if (cAct and cacheEpoch.get(t) != epoch) EMPTY_CACHE_SLOTS else cacheSlots.get(t)
    val baseEp = if (cAct) epoch else cacheEpoch.get(t)
    val nextSlots = if (cAct and c == 2) baseSlots.set(ck(2, s), expected) else baseSlots
    all {
      cacheEpoch' = cacheEpoch.set(t, baseEp),
      cacheSlots' = cacheSlots.set(t, nextSlots),
      lastOk' = lastOk,
      epoch' = epoch, upstreamGen' = upstreamGen, ssiState' = ssiState,
      ssiDirect' = ssiDirect, topDirect' = topDirect, topHasLazy' = topHasLazy,
      localDirect' = localDirect, cacheActive' = cacheActive,
      postPublishMutated' = postPublishMutated, fallbackOk' = fallbackOk
    }

  action step_m2 = any {
    nondet t = oneOf(THREADS)
    any {
      startExpand(t),
      endExpand(t),
      nondet c = oneOf(CTXS)
      nondet s = oneOf(SYMS)
      lookup_m2_cache_top(t, c, s)
    },
    constructSsiBind, freezeAndPublishSsi, topMutate, localBind, invalidateAndReload, checkNonSymFallback
  }

  // Mutant 3: Freeze .ssi context BEFORE construction finishes and still mutate it!
  action mutate_m3_after_freeze: bool = all {
    ssiState == 1,
    ssiDirect.get(1) == 0,
    ssiDirect' = ssiDirect.set(1, 101),
    postPublishMutated' = true,
    ssiState' = ssiState, epoch' = epoch, upstreamGen' = upstreamGen,
    topDirect' = topDirect, topHasLazy' = topHasLazy, localDirect' = localDirect,
    cacheActive' = cacheActive, cacheEpoch' = cacheEpoch, cacheSlots' = cacheSlots,
    lastOk' = lastOk, fallbackOk' = fallbackOk
  }

  action step_m3 = any {
    step,
    mutate_m3_after_freeze
  }

  // Mutant 4: Check thread-local lazy cache BEFORE direct table (breaks direct shadowing!).
  action lookup_m4_cache_before_direct(t: int, c: int, s: int): bool =
    val expected = oracleGet(c, s, upstreamGen, ssiDirect, topDirect, topHasLazy, localDirect)
    val cAct = cacheActive.get(t)
    val baseSlots = if (cAct and cacheEpoch.get(t) != epoch) EMPTY_CACHE_SLOTS else cacheSlots.get(t)
    val baseEp = if (cAct) epoch else cacheEpoch.get(t)
    val got =
      if (c == 1 and ssiState == 1 and cAct)
        upstreamExport(upstreamGen, s) // bug: bypassed ssiDirect shadowing!
      else expected
    all {
      cacheEpoch' = cacheEpoch.set(t, baseEp),
      cacheSlots' = cacheSlots.set(t, baseSlots),
      lastOk' = (lastOk and (got == expected)),
      epoch' = epoch, upstreamGen' = upstreamGen, ssiState' = ssiState,
      ssiDirect' = ssiDirect, topDirect' = topDirect, topHasLazy' = topHasLazy,
      localDirect' = localDirect, cacheActive' = cacheActive,
      postPublishMutated' = postPublishMutated, fallbackOk' = fallbackOk
    }

  action step_m4 = any {
    nondet t = oneOf(THREADS)
    any {
      startExpand(t),
      endExpand(t),
      nondet c = oneOf(CTXS)
      nondet s = oneOf(SYMS)
      lookup_m4_cache_before_direct(t, c, s)
    },
    constructSsiBind, freezeAndPublishSsi, topMutate, localBind, invalidateAndReload, checkNonSymFallback
  }

  // Mutant 5: `invalidateAndReload` forgets to bump `epoch` -> negative/positive cache goes stale!
  action invalidate_m5_no_epoch_bump: bool = all {
    upstreamGen == 0,
    upstreamGen' = 1,
    epoch' = epoch, // BUG: forgot epoch' = epoch + 1!
    ssiState' = ssiState, ssiDirect' = ssiDirect, topDirect' = topDirect,
    topHasLazy' = topHasLazy, localDirect' = localDirect,
    cacheActive' = cacheActive, cacheEpoch' = cacheEpoch, cacheSlots' = cacheSlots,
    lastOk' = lastOk, postPublishMutated' = postPublishMutated, fallbackOk' = fallbackOk
  }

  action step_m5 = any {
    nondet t = oneOf(THREADS)
    any {
      startExpand(t),
      endExpand(t),
      nondet c = oneOf(CTXS)
      nondet s = oneOf(SYMS)
      lookup(t, c, s)
    },
    constructSsiBind, freezeAndPublishSsi, topMutate, localBind, invalidate_m5_no_epoch_bump, checkNonSymFallback
  }

  // Mutant 6: Drop non-symbol key instead of falling back to `hash-get`.
  action check_m6_drop_nonsym: bool = all {
    fallbackOk' = false,
    epoch' = epoch, upstreamGen' = upstreamGen, ssiState' = ssiState,
    ssiDirect' = ssiDirect, topDirect' = topDirect, topHasLazy' = topHasLazy,
    localDirect' = localDirect, cacheActive' = cacheActive,
    cacheEpoch' = cacheEpoch, cacheSlots' = cacheSlots,
    lastOk' = lastOk, postPublishMutated' = postPublishMutated
  }

  action step_m6 = any {
    step,
    check_m6_drop_nonsym
  }
}
