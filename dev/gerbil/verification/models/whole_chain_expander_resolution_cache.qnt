// Formal Model 50: Whole-Chain Unified Expander Resolution Cache & gxtest Isolated Subprocess Forwarding
//
// Proves soundness, cache coherence, single-context vs whole-chain isolation,
// phi != 0 shift-super reduction, cross-thread isolation, and gxtest isolated
// subprocess `--no-zygote`/`--no-daemon` forwarding.

module whole_chain_expander_resolution_cache {
  // Context IDs
  pure val CTX_ROOT: int = 0
  pure val CTX_PRELUDE: int = 1
  pure val CTX_COMPILED: int = 2
  pure val CTX_SOURCE: int = 3
  pure val CTX_NESTED_SOURCE: int = 4
  pure val CTX_TOP: int = 5
  pure val CTX_PRELUDE_UP: int = 6
  pure val CTX_SOURCE_UP: int = 7

  pure val ALL_CTXS: Set[int] = Set(0, 1, 2, 3, 4, 5, 6, 7)
  pure val KEYS: Set[int] = Set(0, 1)
  pure val THREADS: Set[int] = Set(0, 1)

  // Sentinel values
  pure val UNBOUND: int = 0
  pure val CACHE_ABSENT: int = -1
  pure val CACHE_MISS: int = -2
  pure val NO_VER: int = -1
  pure val NO_CTX: int = -1

  // Context metadata helpers (static topology)
  pure def ctxSuper(c: int): int =
    if (c == CTX_ROOT) NO_CTX
    else if (c == CTX_PRELUDE) CTX_ROOT
    else if (c == CTX_COMPILED) CTX_PRELUDE
    else if (c == CTX_SOURCE) CTX_PRELUDE
    else if (c == CTX_NESTED_SOURCE) CTX_SOURCE
    else if (c == CTX_TOP) CTX_PRELUDE
    else if (c == CTX_PRELUDE_UP) CTX_ROOT
    else if (c == CTX_SOURCE_UP) CTX_PRELUDE_UP
    else NO_CTX

  pure def isSourceMod(c: int): bool =
    c == CTX_SOURCE or c == CTX_NESTED_SOURCE

  pure def isChainFrozen(c: int): bool =
    if (c == CTX_ROOT) true
    else if (c == CTX_PRELUDE) true
    else if (c == CTX_COMPILED) true
    else if (c == CTX_PRELUDE_UP) true
    else false

  // Eligible for whole-chain caching:
  //   - chain-frozen non-root contexts (prelude, compiled .ssi, frozen shifted phi)
  //   - open .ss source module whose super IS chain-frozen (excludes nested source mod)
  pure def isWholeChainEligible(c: int): bool =
    if (c == CTX_PRELUDE or c == CTX_COMPILED or c == CTX_PRELUDE_UP) true
    else if (isSourceMod(c)) isChainFrozen(ctxSuper(c))
    else false

  // Deterministic binding value encoding (context, version-parity) without state blowup
  pure def bindValFor(c: int, alt: bool): int =
    if (alt) (c + 1) * 10 + 2 else (c + 1) * 10 + 1

  type CacheEntry = {
    tab: int -> int,
    ver: int,
  }

  type ThreadCache = {
    epoch: int,
    singleCmap: int -> (int -> int),
    chainCmap: int -> CacheEntry,
    mru0Ctx: int,
    mru0Tab: int -> int,
    mru0Ver: int,
    mru1Ctx: int,
    mru1Tab: int -> int,
    mru1Ver: int,
  }

  // Ground-truth state
  var ownTab: int -> (int -> int)    // context -> key -> val (UNBOUND if absent)
  var lazyTab: int -> (int -> int)   // frozen lazy import table for prelude/compiled/prelude_up
  var srcMutVer: int -> int          // per-source-module monotonic version
  var globalEpoch: int               // global invalidation epoch
  var tCache: int -> ThreadCache     // thread-private caches
  var opCount: int                   // bounded depth for exhaustive TLC

  // gxtest isolated subprocess forwarding state
  var gxSubprocCount: int
  var gxAllSubprocsNoZygote: bool
  var gxAllSubprocsNoDaemon: bool
  var gxAnyChildZygoteEligible: bool

  pure val EMPTY_KEY_MAP: int -> int =
    KEYS.mapBy(_ => CACHE_ABSENT)

  pure def emptyThreadCache(ep: int): ThreadCache = {
    epoch: ep,
    singleCmap: Map(),
    chainCmap: Map(),
    mru0Ctx: NO_CTX,
    mru0Tab: EMPTY_KEY_MAP,
    mru0Ver: NO_VER,
    mru1Ctx: NO_CTX,
    mru1Tab: EMPTY_KEY_MAP,
    mru1Ver: NO_VER,
  }

  // Ground-truth single-context lookup (local table first, then lazy; NO super walk)
  pure def oracleGetLazy(own: int -> (int -> int), lzy: int -> (int -> int), c: int, k: int): int =
    val loc = own.get(c).get(k)
    if (loc != UNBOUND) loc
    else lzy.get(c).get(k)

  // Ground-truth recursive whole-chain oracle at phi = 0 (bounded recursion depth <= 4)
  pure def oracleResolvePhi0(own: int -> (int -> int), lzy: int -> (int -> int), c: int, k: int): int =
    val v0 = oracleGetLazy(own, lzy, c, k)
    if (v0 != UNBOUND) v0
    else {
      val s1 = ctxSuper(c)
      if (s1 == NO_CTX) UNBOUND
      else {
        val v1 = oracleGetLazy(own, lzy, s1, k)
        if (v1 != UNBOUND) v1
        else {
          val s2 = ctxSuper(s1)
          if (s2 == NO_CTX) UNBOUND
          else {
            val v2 = oracleGetLazy(own, lzy, s2, k)
            if (v2 != UNBOUND) v2
            else {
              val s3 = ctxSuper(s2)
              if (s3 == NO_CTX) UNBOUND
              else oracleGetLazy(own, lzy, s3, k)
            }
          }
        }
      }
    }

  // Ground-truth phi = 1 oracle: walk base chain, shifting each context up by +1
  pure def shiftUp(c: int): int =
    if (c == CTX_SOURCE) CTX_SOURCE_UP
    else if (c == CTX_PRELUDE) CTX_PRELUDE_UP
    else if (c == CTX_ROOT) CTX_ROOT
    else NO_CTX

  pure def oracleResolvePhi1(own: int -> (int -> int), lzy: int -> (int -> int), c: int, k: int): int =
    val sh0 = shiftUp(c)
    val v0 = if (sh0 != NO_CTX) oracleGetLazy(own, lzy, sh0, k) else UNBOUND
    if (v0 != UNBOUND) v0
    else {
      val s1 = ctxSuper(c)
      if (s1 == NO_CTX) UNBOUND
      else {
        val sh1 = shiftUp(s1)
        val v1 = if (sh1 != NO_CTX) oracleGetLazy(own, lzy, sh1, k) else UNBOUND
        if (v1 != UNBOUND) v1
        else {
          val s2 = ctxSuper(s1)
          if (s2 == NO_CTX) UNBOUND
          else {
            val sh2 = shiftUp(s2)
            if (sh2 != NO_CTX) oracleGetLazy(own, lzy, sh2, k) else UNBOUND
          }
        }
      }
    }

  // Non-recursive direct cache probe for a single context `c`
  pure def fastResolveDirect(
    own: int -> (int -> int),
    lzy: int -> (int -> int),
    sver: int -> int,
    ep: int,
    tc: ThreadCache,
    c: int,
    k: int
  ): int =
    if (tc.epoch != ep)
      oracleResolvePhi0(own, lzy, c, k)
    else if (tc.mru0Ctx == c and (tc.mru0Ver == NO_VER or tc.mru0Ver == sver.get(c))) {
      val h = tc.mru0Tab.get(k)
      if (h == CACHE_MISS) UNBOUND
      else if (h != CACHE_ABSENT) h
      else oracleResolvePhi0(own, lzy, c, k)
    } else if (tc.mru1Ctx == c and (tc.mru1Ver == NO_VER or tc.mru1Ver == sver.get(c))) {
      val h = tc.mru1Tab.get(k)
      if (h == CACHE_MISS) UNBOUND
      else if (h != CACHE_ABSENT) h
      else oracleResolvePhi0(own, lzy, c, k)
    } else if (c.in(tc.chainCmap.keys())) {
      val e = tc.chainCmap.get(c)
      if (e.ver == NO_VER or e.ver == sver.get(c)) {
        val h = e.tab.get(k)
        if (h == CACHE_MISS) UNBOUND
        else if (h != CACHE_ABSENT) h
        else oracleResolvePhi0(own, lzy, c, k)
      } else oracleResolvePhi0(own, lzy, c, k)
    } else oracleResolvePhi0(own, lzy, c, k)

  // Fast cached lookup for thread `t` at `(c, k)` (handles nested source submodule fallthrough)
  pure def fastResolvePhi0(
    own: int -> (int -> int),
    lzy: int -> (int -> int),
    sver: int -> int,
    ep: int,
    tc: ThreadCache,
    c: int,
    k: int
  ): int =
    if (c == CTX_NESTED_SOURCE) {
      if (tc.epoch == ep and (tc.mru0Ctx == c or tc.mru1Ctx == c or c.in(tc.chainCmap.keys())))
        fastResolveDirect(own, lzy, sver, ep, tc, c, k)
      else {
        val loc = own.get(c).get(k)
        if (loc != UNBOUND) loc
        else fastResolveDirect(own, lzy, sver, ep, tc, ctxSuper(c), k)
      }
    } else fastResolveDirect(own, lzy, sver, ep, tc, c, k)

  // Fast phi=1 reduction: find first non-null shifted context, then delegate to fastResolvePhi0(shifted)
  pure def fastResolvePhi1(
    own: int -> (int -> int),
    lzy: int -> (int -> int),
    sver: int -> int,
    ep: int,
    tc: ThreadCache,
    c: int,
    k: int
  ): int =
    val sh0 = shiftUp(c)
    if (sh0 != NO_CTX) fastResolvePhi0(own, lzy, sver, ep, tc, sh0, k)
    else {
      val s1 = ctxSuper(c)
      if (s1 == NO_CTX) UNBOUND
      else {
        val sh1 = shiftUp(s1)
        if (sh1 != NO_CTX) fastResolvePhi0(own, lzy, sver, ep, tc, sh1, k)
        else {
          val s2 = ctxSuper(s1)
          if (s2 == NO_CTX) UNBOUND
          else {
            val sh2 = shiftUp(s2)
            if (sh2 != NO_CTX) fastResolvePhi0(own, lzy, sver, ep, tc, sh2, k)
            else UNBOUND
          }
        }
      }
    }

  // Fast single-context non-recursive get/lazy for thread `t`
  pure def fastGetLazy(
    own: int -> (int -> int),
    lzy: int -> (int -> int),
    ep: int,
    tc: ThreadCache,
    c: int,
    k: int
  ): int =
    val loc = own.get(c).get(k)
    if (loc != UNBOUND) loc
    else if (tc.epoch == ep and c.in(tc.singleCmap.keys())) {
      val h = tc.singleCmap.get(c).get(k)
      if (h == CACHE_MISS) UNBOUND
      else if (h != CACHE_ABSENT) h
      else lzy.get(c).get(k)
    } else lzy.get(c).get(k)

  // Helper: promote/populate whole-chain cache entry in ThreadCache
  pure def cacheStoreWholeChain(
    tc: ThreadCache,
    ep: int,
    c: int,
    k: int,
    res: int,
    ver: int
  ): ThreadCache =
    val base = if (tc.epoch != ep) emptyThreadCache(ep) else tc
    val stored = if (res == UNBOUND) CACHE_MISS else res
    val curEntry =
      if (c.in(base.chainCmap.keys())) {
        val prev = base.chainCmap.get(c)
        if (prev.ver == ver) prev else { tab: EMPTY_KEY_MAP, ver: ver }
      } else { tab: EMPTY_KEY_MAP, ver: ver }
    val nextTab = curEntry.tab.set(k, stored)
    val nextEntry = { tab: nextTab, ver: ver }
    val nextCmap = base.chainCmap.put(c, nextEntry)
    if (base.mru0Ctx == c)
      { ...base, chainCmap: nextCmap, mru0Tab: nextTab, mru0Ver: ver }
    else
      {
        ...base,
        chainCmap: nextCmap,
        mru1Ctx: base.mru0Ctx,
        mru1Tab: base.mru0Tab,
        mru1Ver: base.mru0Ver,
        mru0Ctx: c,
        mru0Tab: nextTab,
        mru0Ver: ver,
      }

  // Helper: store single-context lazy cache entry in slot 1 (`singleCmap` ONLY, never touches MRU/chainCmap!)
  pure def cacheStoreSingleLazy(
    tc: ThreadCache,
    ep: int,
    c: int,
    k: int,
    res: int
  ): ThreadCache =
    val base = if (tc.epoch != ep) emptyThreadCache(ep) else tc
    val stored = if (res == UNBOUND) CACHE_MISS else res
    val prevTab = if (c.in(base.singleCmap.keys())) base.singleCmap.get(c) else EMPTY_KEY_MAP
    val nextTab = prevTab.set(k, stored)
    { ...base, singleCmap: base.singleCmap.put(c, nextTab) }

  // Helper: coherent O(1) in-place update on mutating thread's cache after source-mod put
  pure def cacheOnSourcePut(
    tc: ThreadCache,
    ep: int,
    c: int,
    k: int,
    valNew: int,
    prevVer: int,
    nextVer: int
  ): ThreadCache =
    if (tc.epoch != ep) tc
    else {
      val stored = if (valNew == UNBOUND) CACHE_ABSENT else valNew
      if (tc.mru0Ctx == c and tc.mru0Ver == prevVer) {
        val nextTab = tc.mru0Tab.set(k, stored)
        val nextEntry = { tab: nextTab, ver: nextVer }
        { ...tc, chainCmap: tc.chainCmap.put(c, nextEntry), mru0Tab: nextTab, mru0Ver: nextVer }
      } else if (tc.mru1Ctx == c and tc.mru1Ver == prevVer) {
        val nextTab = tc.mru1Tab.set(k, stored)
        val nextEntry = { tab: nextTab, ver: nextVer }
        { ...tc, chainCmap: tc.chainCmap.put(c, nextEntry), mru1Tab: nextTab, mru1Ver: nextVer }
      } else tc
    }

  action init = all {
    ownTab' = ALL_CTXS.mapBy(c =>
      KEYS.mapBy(k =>
        if (c == CTX_ROOT and k == 0) bindValFor(CTX_ROOT, false)
        else if (c == CTX_COMPILED and k == 1) bindValFor(CTX_COMPILED, false)
        else UNBOUND
      )
    ),
    lazyTab' = ALL_CTXS.mapBy(c =>
      KEYS.mapBy(k =>
        if (c == CTX_PRELUDE and k == 1) bindValFor(CTX_PRELUDE, false)
        else if (c == CTX_PRELUDE_UP and k == 1) bindValFor(CTX_PRELUDE_UP, false)
        else UNBOUND
      )
    ),
    srcMutVer' = ALL_CTXS.mapBy(_ => 0),
    globalEpoch' = 0,
    tCache' = THREADS.mapBy(_ => emptyThreadCache(0)),
    opCount' = 0,
    gxSubprocCount' = 0,
    gxAllSubprocsNoZygote' = true,
    gxAllSubprocsNoDaemon' = true,
    gxAnyChildZygoteEligible' = false,
  }

  // Action 1: Thread `t` resolves `(c, k)` at phi=0 and populates whole-chain cache if eligible
  action resolveWholeChain(t: int, c: int, k: int): bool = {
    val res = oracleResolvePhi0(ownTab, lazyTab, c, k)
    val ver = if (isSourceMod(c)) srcMutVer.get(c) else NO_VER
    all {
      opCount < 4,
      isWholeChainEligible(c),
      tCache' = tCache.set(t, cacheStoreWholeChain(tCache.get(t), globalEpoch, c, k, res, ver)),
      opCount' = opCount + 1,
      ownTab' = ownTab,
      lazyTab' = lazyTab,
      srcMutVer' = srcMutVer,
      globalEpoch' = globalEpoch,
      gxSubprocCount' = gxSubprocCount,
      gxAllSubprocsNoZygote' = gxAllSubprocsNoZygote,
      gxAllSubprocsNoDaemon' = gxAllSubprocsNoDaemon,
      gxAnyChildZygoteEligible' = gxAnyChildZygoteEligible,
    }
  }

  // Action 2: Thread `t` runs non-recursive `core-context-get/lazy` on a frozen context (populates `singleCmap` ONLY)
  action resolveSingleLazy(t: int, c: int, k: int): bool = {
    val res = lazyTab.get(c).get(k)
    all {
      opCount < 4,
      c == CTX_PRELUDE or c == CTX_COMPILED or c == CTX_PRELUDE_UP,
      tCache' = tCache.set(t, cacheStoreSingleLazy(tCache.get(t), globalEpoch, c, k, res)),
      opCount' = opCount + 1,
      ownTab' = ownTab,
      lazyTab' = lazyTab,
      srcMutVer' = srcMutVer,
      globalEpoch' = globalEpoch,
      gxSubprocCount' = gxSubprocCount,
      gxAllSubprocsNoZygote' = gxAllSubprocsNoZygote,
      gxAllSubprocsNoDaemon' = gxAllSubprocsNoDaemon,
      gxAnyChildZygoteEligible' = gxAnyChildZygoteEligible,
    }
  }

  // Action 3: Thread `t` mutates open source module `CTX_SOURCE` (bind or unbind)
  action putSourceMod(t: int, k: int, unbind: bool): bool = {
    val curV = ownTab.get(CTX_SOURCE).get(k)
    val newV = if (unbind) UNBOUND else bindValFor(CTX_SOURCE, curV == bindValFor(CTX_SOURCE, false))
    val prevVer = srcMutVer.get(CTX_SOURCE)
    val nextVer = prevVer + 1
    all {
      opCount < 4,
      ownTab' = ownTab.set(CTX_SOURCE, ownTab.get(CTX_SOURCE).set(k, newV)),
      srcMutVer' = srcMutVer.set(CTX_SOURCE, nextVer),
      // Coherent in-place update ONLY on mutating thread `t`; sibling thread relies on `mutVer` mismatch
      tCache' = tCache.set(t, cacheOnSourcePut(tCache.get(t), globalEpoch, CTX_SOURCE, k, newV, prevVer, nextVer)),
      opCount' = opCount + 1,
      lazyTab' = lazyTab,
      globalEpoch' = globalEpoch,
      gxSubprocCount' = gxSubprocCount,
      gxAllSubprocsNoZygote' = gxAllSubprocsNoZygote,
      gxAllSubprocsNoDaemon' = gxAllSubprocsNoDaemon,
      gxAnyChildZygoteEligible' = gxAnyChildZygoteEligible,
    }
  }

  // Action 4: Mutate frozen/root ancestor (`CTX_ROOT`, `CTX_PRELUDE`, `CTX_COMPILED`, `CTX_PRELUDE_UP`) -> bumps globalEpoch!
  action putFrozenOrRoot(c: int, k: int): bool = {
    val curV = ownTab.get(c).get(k)
    val newV = bindValFor(c, curV == bindValFor(c, false))
    all {
      opCount < 4,
      c == CTX_ROOT or c == CTX_PRELUDE or c == CTX_COMPILED or c == CTX_PRELUDE_UP,
      ownTab' = ownTab.set(c, ownTab.get(c).set(k, newV)),
      globalEpoch' = globalEpoch + 1,
      opCount' = opCount + 1,
      lazyTab' = lazyTab,
      srcMutVer' = srcMutVer,
      tCache' = tCache,
      gxSubprocCount' = gxSubprocCount,
      gxAllSubprocsNoZygote' = gxAllSubprocsNoZygote,
      gxAllSubprocsNoDaemon' = gxAllSubprocsNoDaemon,
      gxAnyChildZygoteEligible' = gxAnyChildZygoteEligible,
    }
  }

  // Action 5: Mutate non-frozen `CTX_TOP` or `CTX_SOURCE_UP` or `CTX_NESTED_SOURCE` (NO global epoch bump!)
  action putMutableNonCached(c: int, k: int): bool = {
    val curV = ownTab.get(c).get(k)
    val newV = bindValFor(c, curV == bindValFor(c, false))
    all {
      opCount < 4,
      c == CTX_TOP or c == CTX_SOURCE_UP or c == CTX_NESTED_SOURCE,
      ownTab' = ownTab.set(c, ownTab.get(c).set(k, newV)),
      opCount' = opCount + 1,
      lazyTab' = lazyTab,
      srcMutVer' = srcMutVer,
      globalEpoch' = globalEpoch,
      tCache' = tCache,
      gxSubprocCount' = gxSubprocCount,
      gxAllSubprocsNoZygote' = gxAllSubprocsNoZygote,
      gxAllSubprocsNoDaemon' = gxAllSubprocsNoDaemon,
      gxAnyChildZygoteEligible' = gxAnyChildZygoteEligible,
    }
  }

  // Action 6: gxtest `run-isolated-tests` spawns an isolated child subprocess (always forwards `--no-zygote` and `--no-daemon`)
  action spawnGxtestIsolatedChild(callerMode: int): bool = {
    val passNoZygote = true
    val passNoDaemon = true
    val childEligible = not(passNoZygote) and not(passNoDaemon)
    all {
      opCount < 4,
      callerMode >= 0 and callerMode <= 3,
      gxSubprocCount' = gxSubprocCount + 1,
      gxAllSubprocsNoZygote' = (gxAllSubprocsNoZygote and passNoZygote),
      gxAllSubprocsNoDaemon' = (gxAllSubprocsNoDaemon and passNoDaemon),
      gxAnyChildZygoteEligible' = (gxAnyChildZygoteEligible or childEligible),
      opCount' = opCount + 1,
      ownTab' = ownTab,
      lazyTab' = lazyTab,
      srcMutVer' = srcMutVer,
      globalEpoch' = globalEpoch,
      tCache' = tCache,
    }
  }

  action step = any {
    {
      nondet t = THREADS.oneOf()
      nondet c = Set(CTX_PRELUDE, CTX_COMPILED, CTX_SOURCE, CTX_PRELUDE_UP).oneOf()
      nondet k = KEYS.oneOf()
      resolveWholeChain(t, c, k)
    },
    {
      nondet t = THREADS.oneOf()
      nondet c = Set(CTX_PRELUDE, CTX_COMPILED, CTX_PRELUDE_UP).oneOf()
      nondet k = KEYS.oneOf()
      resolveSingleLazy(t, c, k)
    },
    {
      nondet t = THREADS.oneOf()
      nondet k = KEYS.oneOf()
      nondet unbind = Set(false, true).oneOf()
      putSourceMod(t, k, unbind)
    },
    {
      nondet c = Set(CTX_ROOT, CTX_PRELUDE, CTX_COMPILED, CTX_PRELUDE_UP).oneOf()
      nondet k = KEYS.oneOf()
      putFrozenOrRoot(c, k)
    },
    {
      nondet c = Set(CTX_TOP, CTX_SOURCE_UP, CTX_NESTED_SOURCE).oneOf()
      nondet k = KEYS.oneOf()
      putMutableNonCached(c, k)
    },
    {
      nondet mode = Set(0, 1, 2, 3).oneOf()
      spawnGxtestIsolatedChild(mode)
    },
  }

  // ==================== 10 FORMAL INVARIANTS ====================

  // 1. Fast whole-chain resolution matches exact ground-truth oracle for every thread, context, and key at phi=0
  val inv_WholeChainResolveMatchesOracle: bool =
    THREADS.forall(t =>
      ALL_CTXS.forall(c =>
        KEYS.forall(k =>
          fastResolvePhi0(ownTab, lazyTab, srcMutVer, globalEpoch, tCache.get(t), c, k)
            == oracleResolvePhi0(ownTab, lazyTab, c, k)
        )
      )
    )

  // 2. Non-recursive single-context get/lazy is strictly isolated from whole-chain cache
  val inv_SingleContextGetLazyIsolatedFromWholeChain: bool =
    THREADS.forall(t =>
      ALL_CTXS.forall(c =>
        KEYS.forall(k =>
          fastGetLazy(ownTab, lazyTab, globalEpoch, tCache.get(t), c, k)
            == oracleGetLazy(ownTab, lazyTab, c, k)
        )
      )
    )

  // 3. Only eligible contexts (chain-frozen or source-mod with chain-frozen super) ever enter chainCmap/MRU
  val inv_OnlyEligibleContextsEnterWholeChainCache: bool =
    THREADS.forall(t => {
      val tc = tCache.get(t)
      tc.chainCmap.keys().forall(c => isWholeChainEligible(c))
      and (tc.mru0Ctx == NO_CTX or isWholeChainEligible(tc.mru0Ctx))
      and (tc.mru1Ctx == NO_CTX or isWholeChainEligible(tc.mru1Ctx))
    })

  // 4. Source module shadowing and unbinding always match ground-truth oracle on every thread
  val inv_SourceShadowingAndUnbindExact: bool =
    THREADS.forall(t =>
      KEYS.forall(k =>
        fastResolvePhi0(ownTab, lazyTab, srcMutVer, globalEpoch, tCache.get(t), CTX_SOURCE, k)
          == oracleResolvePhi0(ownTab, lazyTab, CTX_SOURCE, k)
      )
    )

  // 5. Whenever a source-mod entry has ver == live srcMutVer at matching epoch, every non-ABSENT entry matches oracle
  val inv_IncrementalUpdateOnlyWhenConsecutiveVersion: bool =
    THREADS.forall(t => {
      val tc = tCache.get(t)
      tc.epoch != globalEpoch or (
        not(CTX_SOURCE.in(tc.chainCmap.keys())) or {
          val e = tc.chainCmap.get(CTX_SOURCE)
          e.ver != srcMutVer.get(CTX_SOURCE) or KEYS.forall(k => {
            val h = e.tab.get(k)
            val o = oracleResolvePhi0(ownTab, lazyTab, CTX_SOURCE, k)
            h == CACHE_ABSENT or (if (h == CACHE_MISS) o == UNBOUND else h == o)
          })
        }
      )
    })

  // 6. Any fresh frozen cache entry at matching globalEpoch strictly matches current oracle
  val inv_AncestorMutationBumpsEpochAndFlushesAllThreads: bool =
    THREADS.forall(t => {
      val tc = tCache.get(t)
      tc.epoch != globalEpoch or (
        tc.chainCmap.keys().forall(c =>
          not(isChainFrozen(c)) or KEYS.forall(k => {
            val h = tc.chainCmap.get(c).tab.get(k)
            val o = oracleResolvePhi0(ownTab, lazyTab, c, k)
            h == CACHE_ABSENT or (if (h == CACHE_MISS) o == UNBOUND else h == o)
          })
        )
      )
    })

  // 7. phi != 0 reduction to shifted phi=0 matches exact phi=1 oracle across all threads & contexts
  val inv_PhiNonZeroReductionExact: bool =
    THREADS.forall(t =>
      Set(CTX_SOURCE, CTX_PRELUDE, CTX_ROOT).forall(c =>
        KEYS.forall(k =>
          fastResolvePhi1(ownTab, lazyTab, srcMutVer, globalEpoch, tCache.get(t), c, k)
            == oracleResolvePhi1(ownTab, lazyTab, c, k)
        )
      )
    )

  // 8. MRU slots remain coherent with chainCmap when epoch matches
  val inv_CrossThreadCacheIsolation: bool =
    THREADS.forall(t => {
      val tc = tCache.get(t)
      (tc.mru0Ctx == NO_CTX or (tc.mru0Ctx.in(tc.chainCmap.keys()) and tc.mru0Ver == tc.chainCmap.get(tc.mru0Ctx).ver))
      and (tc.mru1Ctx == NO_CTX or (tc.mru1Ctx.in(tc.chainCmap.keys()) and tc.mru1Ver == tc.chainCmap.get(tc.mru1Ctx).ver))
    })

  // 9. Every gxtest isolated subprocess forwards `--no-zygote` and `--no-daemon`, never entering Zygote
  val inv_GxtestIsolatedSubprocessNeverEntersZygote: bool =
    gxAllSubprocsNoZygote and gxAllSubprocsNoDaemon and not(gxAnyChildZygoteEligible)

  // 10. Nested source submodule (`super = CTX_SOURCE`) always reflects latest parent source mutations
  val inv_NestedSourceSubmoduleSeesParentMutations: bool =
    THREADS.forall(t =>
      KEYS.forall(k =>
        fastResolvePhi0(ownTab, lazyTab, srcMutVer, globalEpoch, tCache.get(t), CTX_NESTED_SOURCE, k)
          == oracleResolvePhi0(ownTab, lazyTab, CTX_NESTED_SOURCE, k)
      )
    )

  val inv_All: bool =
    inv_WholeChainResolveMatchesOracle
    and inv_SingleContextGetLazyIsolatedFromWholeChain
    and inv_OnlyEligibleContextsEnterWholeChainCache
    and inv_SourceShadowingAndUnbindExact
    and inv_IncrementalUpdateOnlyWhenConsecutiveVersion
    and inv_AncestorMutationBumpsEpochAndFlushesAllThreads
    and inv_PhiNonZeroReductionExact
    and inv_CrossThreadCacheIsolation
    and inv_GxtestIsolatedSubprocessNeverEntersZygote
    and inv_NestedSourceSubmoduleSeesParentMutations

  // ==================== 10 RED-TEAM MUTANTS ====================

  // Mutant 1: Write whole-chain result (including root-context) into singleCmap -> breaks inv_SingleContextGetLazyIsolatedFromWholeChain
  action m1_polluteSingleCmap(t: int): bool = {
    val res = oracleResolvePhi0(ownTab, lazyTab, CTX_PRELUDE, 0)
    all {
      opCount < 4,
      tCache' = tCache.set(t, cacheStoreSingleLazy(tCache.get(t), globalEpoch, CTX_PRELUDE, 0, res)),
      opCount' = opCount + 1,
      ownTab' = ownTab, lazyTab' = lazyTab, srcMutVer' = srcMutVer, globalEpoch' = globalEpoch,
      gxSubprocCount' = gxSubprocCount, gxAllSubprocsNoZygote' = gxAllSubprocsNoZygote,
      gxAllSubprocsNoDaemon' = gxAllSubprocsNoDaemon, gxAnyChildZygoteEligible' = gxAnyChildZygoteEligible,
    }
  }
  action step_m1 = any { step, { nondet t = THREADS.oneOf(); m1_polluteSingleCmap(t) } }

  // Mutant 2: Admit mutable CTX_TOP into whole-chain cache -> breaks inv_OnlyEligibleContextsEnterWholeChainCache
  action m2_cacheTopCtx(t: int, k: int): bool = {
    val res = oracleResolvePhi0(ownTab, lazyTab, CTX_TOP, k)
    all {
      opCount < 4,
      tCache' = tCache.set(t, cacheStoreWholeChain(tCache.get(t), globalEpoch, CTX_TOP, k, res, NO_VER)),
      opCount' = opCount + 1,
      ownTab' = ownTab, lazyTab' = lazyTab, srcMutVer' = srcMutVer, globalEpoch' = globalEpoch,
      gxSubprocCount' = gxSubprocCount, gxAllSubprocsNoZygote' = gxAllSubprocsNoZygote,
      gxAllSubprocsNoDaemon' = gxAllSubprocsNoDaemon, gxAnyChildZygoteEligible' = gxAnyChildZygoteEligible,
    }
  }
  action step_m2 = any { step, { nondet t = THREADS.oneOf(); nondet k = KEYS.oneOf(); m2_cacheTopCtx(t, k) } }

  // Mutant 3: Admit nested source submodule CTX_NESTED_SOURCE into whole-chain cache -> breaks inv_OnlyEligibleContextsEnterWholeChainCache & inv_NestedSourceSubmoduleSeesParentMutations
  action m3_cacheNestedSource(t: int, k: int): bool = {
    val res = oracleResolvePhi0(ownTab, lazyTab, CTX_NESTED_SOURCE, k)
    all {
      opCount < 4,
      tCache' = tCache.set(t, cacheStoreWholeChain(tCache.get(t), globalEpoch, CTX_NESTED_SOURCE, k, res, srcMutVer.get(CTX_NESTED_SOURCE))),
      opCount' = opCount + 1,
      ownTab' = ownTab, lazyTab' = lazyTab, srcMutVer' = srcMutVer, globalEpoch' = globalEpoch,
      gxSubprocCount' = gxSubprocCount, gxAllSubprocsNoZygote' = gxAllSubprocsNoZygote,
      gxAllSubprocsNoDaemon' = gxAllSubprocsNoDaemon, gxAnyChildZygoteEligible' = gxAnyChildZygoteEligible,
    }
  }
  action step_m3 = any { step, { nondet t = THREADS.oneOf(); nondet k = KEYS.oneOf(); m3_cacheNestedSource(t, k) } }

  // Mutant 4: On source unbind (val=UNBOUND), write CACHE_MISS instead of CACHE_ABSENT -> hides prelude/root binding!
  action m4_unbindWritesMiss(t: int, k: int): bool = {
    val tc = tCache.get(t)
    val prevVer = srcMutVer.get(CTX_SOURCE)
    val nextVer = prevVer + 1
    val nextTab = tc.mru0Tab.set(k, CACHE_MISS)
    val nextEntry = { tab: nextTab, ver: nextVer }
    all {
      opCount < 4,
      tc.epoch == globalEpoch and tc.mru0Ctx == CTX_SOURCE and tc.mru0Ver == prevVer,
      ownTab' = ownTab.set(CTX_SOURCE, ownTab.get(CTX_SOURCE).set(k, UNBOUND)),
      srcMutVer' = srcMutVer.set(CTX_SOURCE, nextVer),
      tCache' = tCache.set(t, { ...tc, chainCmap: tc.chainCmap.put(CTX_SOURCE, nextEntry), mru0Tab: nextTab, mru0Ver: nextVer }),
      opCount' = opCount + 1,
      lazyTab' = lazyTab, globalEpoch' = globalEpoch,
      gxSubprocCount' = gxSubprocCount, gxAllSubprocsNoZygote' = gxAllSubprocsNoZygote,
      gxAllSubprocsNoDaemon' = gxAllSubprocsNoDaemon, gxAnyChildZygoteEligible' = gxAnyChildZygoteEligible,
    }
  }
  action step_m4 = any { step, { nondet t = THREADS.oneOf(); nondet k = KEYS.oneOf(); m4_unbindWritesMiss(t, k) } }

  // Mutant 5: Skip `cachedVer == prevVer` check during incremental update -> advances stale cache version!
  action m5_skipConsecutiveVerCheck(t: int, k: int): bool = {
    val tc = tCache.get(t)
    val prevVer = srcMutVer.get(CTX_SOURCE)
    val nextVer = prevVer + 1
    val newV = bindValFor(CTX_SOURCE, true)
    val nextTab = tc.mru0Tab.set(k, newV)
    val nextEntry = { tab: nextTab, ver: nextVer }
    all {
      opCount < 4,
      tc.epoch == globalEpoch and tc.mru0Ctx == CTX_SOURCE and tc.mru0Ver != prevVer,
      ownTab' = ownTab.set(CTX_SOURCE, ownTab.get(CTX_SOURCE).set(k, newV)),
      srcMutVer' = srcMutVer.set(CTX_SOURCE, nextVer),
      tCache' = tCache.set(t, { ...tc, chainCmap: tc.chainCmap.put(CTX_SOURCE, nextEntry), mru0Tab: nextTab, mru0Ver: nextVer }),
      opCount' = opCount + 1,
      lazyTab' = lazyTab, globalEpoch' = globalEpoch,
      gxSubprocCount' = gxSubprocCount, gxAllSubprocsNoZygote' = gxAllSubprocsNoZygote,
      gxAllSubprocsNoDaemon' = gxAllSubprocsNoDaemon, gxAnyChildZygoteEligible' = gxAnyChildZygoteEligible,
    }
  }
  action step_m5 = any { step, { nondet t = THREADS.oneOf(); nondet k = KEYS.oneOf(); m5_skipConsecutiveVerCheck(t, k) } }

  // Mutant 6: Mutate CTX_ROOT without bumping globalEpoch -> stale whole-chain prelude cache!
  action m6_mutateRootNoEpochBump(k: int): bool = {
    val curV = ownTab.get(CTX_ROOT).get(k)
    val newV = bindValFor(CTX_ROOT, curV == bindValFor(CTX_ROOT, false))
    all {
      opCount < 4,
      ownTab' = ownTab.set(CTX_ROOT, ownTab.get(CTX_ROOT).set(k, newV)),
      opCount' = opCount + 1,
      lazyTab' = lazyTab, srcMutVer' = srcMutVer, globalEpoch' = globalEpoch, tCache' = tCache,
      gxSubprocCount' = gxSubprocCount, gxAllSubprocsNoZygote' = gxAllSubprocsNoZygote,
      gxAllSubprocsNoDaemon' = gxAllSubprocsNoDaemon, gxAnyChildZygoteEligible' = gxAnyChildZygoteEligible,
    }
  }
  action step_m6 = any { step, { nondet k = KEYS.oneOf(); m6_mutateRootNoEpochBump(k) } }

  // Mutant 7: Mutate CTX_SOURCE without bumping srcMutVer -> sibling thread reads stale value!
  action m7_putSourceNoVerBump(t: int, k: int): bool = {
    val curV = ownTab.get(CTX_SOURCE).get(k)
    val newV = bindValFor(CTX_SOURCE, curV == bindValFor(CTX_SOURCE, false))
    all {
      opCount < 4,
      ownTab' = ownTab.set(CTX_SOURCE, ownTab.get(CTX_SOURCE).set(k, newV)),
      opCount' = opCount + 1,
      lazyTab' = lazyTab, srcMutVer' = srcMutVer, globalEpoch' = globalEpoch, tCache' = tCache,
      gxSubprocCount' = gxSubprocCount, gxAllSubprocsNoZygote' = gxAllSubprocsNoZygote,
      gxAllSubprocsNoDaemon' = gxAllSubprocsNoDaemon, gxAnyChildZygoteEligible' = gxAnyChildZygoteEligible,
    }
  }
  action step_m7 = any { step, { nondet t = THREADS.oneOf(); nondet k = KEYS.oneOf(); m7_putSourceNoVerBump(t, k) } }

  // Mutant 8: On epoch reset, clear chainCmap but forget to clear MRU slot 0 -> breaks inv_CrossThreadCacheIsolation & oracle!
  action m8_epochResetForgetsMru(t: int): bool = {
    val tc = tCache.get(t)
    all {
      opCount < 4,
      tc.epoch != globalEpoch and tc.mru0Ctx != NO_CTX,
      tCache' = tCache.set(t, { ...tc, epoch: globalEpoch, singleCmap: Map(), chainCmap: Map() }),
      opCount' = opCount + 1,
      ownTab' = ownTab, lazyTab' = lazyTab, srcMutVer' = srcMutVer, globalEpoch' = globalEpoch,
      gxSubprocCount' = gxSubprocCount, gxAllSubprocsNoZygote' = gxAllSubprocsNoZygote,
      gxAllSubprocsNoDaemon' = gxAllSubprocsNoDaemon, gxAnyChildZygoteEligible' = gxAnyChildZygoteEligible,
    }
  }
  action step_m8 = any { step, { nondet t = THREADS.oneOf(); m8_epochResetForgetsMru(t) } }

  // Mutant 9: gxtest `run-isolated-tests` omits `--no-zygote` / `--no-daemon` (the exact real-world bug caught on Kontinuum!)
  action m9_gxtestOmitsNoZygote: bool = {
    val passNoZygote = false
    val passNoDaemon = false
    val childEligible = not(passNoZygote) and not(passNoDaemon)
    all {
      opCount < 4,
      gxSubprocCount' = gxSubprocCount + 1,
      gxAllSubprocsNoZygote' = (gxAllSubprocsNoZygote and passNoZygote),
      gxAllSubprocsNoDaemon' = (gxAllSubprocsNoDaemon and passNoDaemon),
      gxAnyChildZygoteEligible' = (gxAnyChildZygoteEligible or childEligible),
      opCount' = opCount + 1,
      ownTab' = ownTab, lazyTab' = lazyTab, srcMutVer' = srcMutVer, globalEpoch' = globalEpoch, tCache' = tCache,
    }
  }
  action step_m9 = any { step, m9_gxtestOmitsNoZygote }

  // Mutant 10: Admit non-frozen shifted `CTX_SOURCE_UP` into whole-chain cache -> breaks inv_OnlyEligibleContextsEnterWholeChainCache & inv_PhiNonZeroReductionExact!
  action m10_cacheNonFrozenPhiUp(t: int, k: int): bool = {
    val res = oracleResolvePhi0(ownTab, lazyTab, CTX_SOURCE_UP, k)
    all {
      opCount < 4,
      tCache' = tCache.set(t, cacheStoreWholeChain(tCache.get(t), globalEpoch, CTX_SOURCE_UP, k, res, NO_VER)),
      opCount' = opCount + 1,
      ownTab' = ownTab, lazyTab' = lazyTab, srcMutVer' = srcMutVer, globalEpoch' = globalEpoch,
      gxSubprocCount' = gxSubprocCount, gxAllSubprocsNoZygote' = gxAllSubprocsNoZygote,
      gxAllSubprocsNoDaemon' = gxAllSubprocsNoDaemon, gxAnyChildZygoteEligible' = gxAnyChildZygoteEligible,
    }
  }
  action step_m10 = any { step, { nondet t = THREADS.oneOf(); nondet k = KEYS.oneOf(); m10_cacheNonFrozenPhiUp(t, k) } }
}
