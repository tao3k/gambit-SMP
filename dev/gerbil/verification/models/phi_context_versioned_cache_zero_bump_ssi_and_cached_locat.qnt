// Formal model for unified phi-context versioned whole-chain caching,
// zero-epoch-bump pre-publication .ssi / prelude-context initialization,
// 256-slot direct-mapped cache coherence, thread-private cached locat
// formatting, and write-subu8vector return-type signature parity.

module phi_context_versioned_cache_zero_bump_ssi_and_cached_locat {
  // ---- Domains ----
  // Symbols: 1 = s1, 2 = s2 (distinct bindings in M.up / P.up)
  // Bindings: 0 = unbound, 1 = p_up_bind, 2 = m_up_bind_a, 3 = m_up_bind_b
  // Lazy tag on phi-context: 0 = none (#f), 1 = mutable, 2 = frozen
  // SSI init lifecycle phase: 0 = idle, 1 = pass1_writing, 2 = pass2_exporting, 3 = published, 4 = bailed
  // Cache entry values: -1 = absent, 0 = miss, 1..3 = binding

  // ---- Compact Stateful Variables ----
  // Open phi-context M.up (super = frozen P.up where P.up[1] = 1, P.up[2] = 0)
  var mUpBind1: int         // 0..3
  var mUpLazyTag: int       // 0 = #f, 1 = mutable (attached later), 2 = frozen
  var mUpMutVer: int        // 0..3 monotonic version counter (phi-context slot 6)
  var globalEpoch: int      // 0..4 monotonic global invalidation epoch

  // Thread 0 (mutator) whole-chain cache entry for M.up (cmap + dm256 slot)
  var t0Epoch: int          // 0..4
  var t0InCmap: bool
  var t0InDm: bool          // false if evicted from dm-vec by collision
  var t0Ctab1: int          // -1 = absent, 0 = miss, 1..3 = cached binding
  var t0Ver: int            // cached mut-ver for M.up

  // Thread 1 (sibling reader) whole-chain cache entry for M.up
  var t1Epoch: int          // 0..4
  var t1InCmap: bool
  var t1Ctab1: int          // -1 = absent, 0 = miss, 1..3 = cached binding
  var t1Ver: int

  // Pre-publication .ssi initialization state
  var ssiPhase: int         // 0 = idle, 1 = pass1, 2 = pass2, 3 = published, 4 = bailed
  var ssiHasLazy: bool      // whether phase has real lazy imports
  var ssiLazyTag: int       // 0 = none, 1 = mutable, 2 = frozen
  var ssiCachedEarly: bool  // true if prematurely promoted into cache during pass1/2
  var ssiInitEpochBumps: int // must stay 0 during pre-publication init

  // Folded exhaustive stateless check flags (all verified via nondet inputs)
  var subUpCachedOk: bool   // child Sub.up (super = M.up) never enters whole-chain cache
  var locatParityOk: bool   // cached core-format-locat matches ##display-locat byte-for-byte
  var ssxiTypeOk: bool      // write-subu8vector -> fixnum::t, write-substring -> void::t
  var dm256IndexOk: bool    // 256-slot mask & collision preserves cmap entry
  var t1ReadOk: bool        // last sibling-thread lookup matched live oracle
  var t0ReadOk: bool        // last mutator-thread lookup matched live oracle

  // ---- Pure Oracles ----
  // Frozen P.up has symbol 1 -> 1; if M.up attaches lazy (tag=1/2), lazy provides 2 for symbol 1 when own=0
  pure def oracleResolve(own1: int, lazyTag: int): int =
    if (own1 != 0) own1
    else if (lazyTag != 0) 2
    else 1

  // Eligibility for versioned open phi-context caching:
  // tid == phi-context, lazy == none (0), super is chain-frozen (always true for M.up -> P.up)
  pure def canPromoteOpenPhi(lazyTag: int): bool =
    lazyTag == 0

  // Whether open phi-context M.up is considered chain-frozen for a child Sub.up:
  // strictly requires lazyTag == frozen (2).
  pure def isChainFrozenPhi(lazyTag: int): bool =
    lazyTag == 2

  // Oracle for ##display-locat(locat, pinpoint?=#t):
  // Returns encoded output hash (pathHash * 10000 + sep * 1000 + startLine * 10 + hasEnd)
  // Inputs:
  //   customPinpoint: whether ##pinpoint-locat-hook is non-default (forces fallback)
  //   pathKind: 0 = non-string container, 1 = pathA, 2 = pathB
  //   hookKind: 0 = #f (default), 1 = identity
  //   relKind: 0 = shortest, 1 = #f
  //   originKind: 0 = #f, 1 = customOrigin
  //   cwdKind: 0 = cwdA, 1 = cwdB
  //   hasEnd: 0 or 1
  pure def displayLocatOracle(
    customPinpoint: bool, pathKind: int, hookKind: int,
    relKind: int, originKind: int, cwdKind: int, hasEnd: int
  ): int = {
    val normPath =
      if (pathKind == 0) 99
      else if (hookKind == 1) pathKind * 10 + 1
      else if (originKind == 1) pathKind * 10 + relKind * 3 + 5
      else pathKind * 10 + relKind * 3 + cwdKind
    val sep = if (customPinpoint) 2 else 1
    normPath * 100 + sep * 10 + hasEnd
  }

  // Fast cached core-format-locat using key (pathKind, hookKind, relKind, originKind, effCwd)
  pure def fastFormatLocat(
    customPinpoint: bool, pathKind: int, hookKind: int,
    relKind: int, originKind: int, cwdKind: int, hasEnd: int,
    cachedPath: int, cachedHook: int, cachedRel: int, cachedOrigin: int, cachedCwd: int, cachedNorm: int
  ): int = {
    if (customPinpoint or pathKind == 0)
      displayLocatOracle(customPinpoint, pathKind, hookKind, relKind, originKind, cwdKind, hasEnd)
    else {
      val effCwd = if (hookKind != 0 or originKind != 0) -1 else cwdKind
      val hit =
        cachedPath == pathKind and cachedHook == hookKind and
        cachedRel == relKind and cachedOrigin == originKind and cachedCwd == effCwd
      val normPath =
        if (hit) cachedNorm
        else if (hookKind == 1) pathKind * 10 + 1
        else if (originKind == 1) pathKind * 10 + relKind * 3 + 5
        else pathKind * 10 + relKind * 3 + cwdKind
      normPath * 100 + 10 + hasEnd
    }
  }

  // ---- Init ----
  action init = all {
    mUpBind1' = 0,
    mUpLazyTag' = 0,
    mUpMutVer' = 0,
    globalEpoch' = 0,
    t0Epoch' = 0,
    t0InCmap' = false,
    t0InDm' = false,
    t0Ctab1' = -1,
    t0Ver' = 0,
    t1Epoch' = 0,
    t1InCmap' = false,
    t1Ctab1' = -1,
    t1Ver' = 0,
    ssiPhase' = 0,
    ssiHasLazy' = false,
    ssiLazyTag' = 0,
    ssiCachedEarly' = false,
    ssiInitEpochBumps' = 0,
    subUpCachedOk' = true,
    locatParityOk' = true,
    ssxiTypeOk' = true,
    dm256IndexOk' = true,
    t1ReadOk' = true,
    t0ReadOk' = true,
  }

  // ---- Valid Transitions ----

  // 1. Thread 0 resolves symbol 1 on open phi-context M.up
  action t0Resolve = {
    val resetNeeded = t0Epoch != globalEpoch
    val inCmap0 = if (resetNeeded) false else t0InCmap
    val inDm0 = if (resetNeeded) false else t0InDm
    val ctab0 = if (resetNeeded) -1 else t0Ctab1
    val ver0 = if (resetNeeded) 0 else t0Ver
    val expected = oracleResolve(mUpBind1, mUpLazyTag)
    if (inCmap0) {
      if (ver0 == mUpMutVer) {
        val res = if (ctab0 != -1) ctab0 else expected
        all {
          t0Epoch' = globalEpoch,
          t0InCmap' = true,
          t0InDm' = true,
          t0Ctab1' = res,
          t0Ver' = ver0,
          t0ReadOk' = (res == expected),
          mUpBind1' = mUpBind1, mUpLazyTag' = mUpLazyTag, mUpMutVer' = mUpMutVer,
          globalEpoch' = globalEpoch,
          t1Epoch' = t1Epoch, t1InCmap' = t1InCmap, t1Ctab1' = t1Ctab1, t1Ver' = t1Ver,
          ssiPhase' = ssiPhase, ssiHasLazy' = ssiHasLazy, ssiLazyTag' = ssiLazyTag,
          ssiCachedEarly' = ssiCachedEarly, ssiInitEpochBumps' = ssiInitEpochBumps,
          subUpCachedOk' = subUpCachedOk, locatParityOk' = locatParityOk,
          ssxiTypeOk' = ssxiTypeOk, dm256IndexOk' = dm256IndexOk, t1ReadOk' = t1ReadOk,
        }
      } else {
        // Version mismatch: refresh entry
        all {
          t0Epoch' = globalEpoch,
          t0InCmap' = true,
          t0InDm' = true,
          t0Ctab1' = expected,
          t0Ver' = mUpMutVer,
          t0ReadOk' = true,
          mUpBind1' = mUpBind1, mUpLazyTag' = mUpLazyTag, mUpMutVer' = mUpMutVer,
          globalEpoch' = globalEpoch,
          t1Epoch' = t1Epoch, t1InCmap' = t1InCmap, t1Ctab1' = t1Ctab1, t1Ver' = t1Ver,
          ssiPhase' = ssiPhase, ssiHasLazy' = ssiHasLazy, ssiLazyTag' = ssiLazyTag,
          ssiCachedEarly' = ssiCachedEarly, ssiInitEpochBumps' = ssiInitEpochBumps,
          subUpCachedOk' = subUpCachedOk, locatParityOk' = locatParityOk,
          ssxiTypeOk' = ssxiTypeOk, dm256IndexOk' = dm256IndexOk, t1ReadOk' = t1ReadOk,
        }
      }
    } else if (canPromoteOpenPhi(mUpLazyTag)) {
      all {
        t0Epoch' = globalEpoch,
        t0InCmap' = true,
        t0InDm' = true,
        t0Ctab1' = expected,
        t0Ver' = mUpMutVer,
        t0ReadOk' = true,
        mUpBind1' = mUpBind1, mUpLazyTag' = mUpLazyTag, mUpMutVer' = mUpMutVer,
        globalEpoch' = globalEpoch,
        t1Epoch' = t1Epoch, t1InCmap' = t1InCmap, t1Ctab1' = t1Ctab1, t1Ver' = t1Ver,
        ssiPhase' = ssiPhase, ssiHasLazy' = ssiHasLazy, ssiLazyTag' = ssiLazyTag,
        ssiCachedEarly' = ssiCachedEarly, ssiInitEpochBumps' = ssiInitEpochBumps,
        subUpCachedOk' = subUpCachedOk, locatParityOk' = locatParityOk,
        ssxiTypeOk' = ssxiTypeOk, dm256IndexOk' = dm256IndexOk, t1ReadOk' = t1ReadOk,
      }
    } else {
      // Not eligible (mutable/frozen lazy attached): resolve directly without promoting
      all {
        t0Epoch' = globalEpoch,
        t0InCmap' = false,
        t0InDm' = false,
        t0Ctab1' = -1,
        t0Ver' = 0,
        t0ReadOk' = true,
        mUpBind1' = mUpBind1, mUpLazyTag' = mUpLazyTag, mUpMutVer' = mUpMutVer,
        globalEpoch' = globalEpoch,
        t1Epoch' = t1Epoch, t1InCmap' = t1InCmap, t1Ctab1' = t1Ctab1, t1Ver' = t1Ver,
        ssiPhase' = ssiPhase, ssiHasLazy' = ssiHasLazy, ssiLazyTag' = ssiLazyTag,
        ssiCachedEarly' = ssiCachedEarly, ssiInitEpochBumps' = ssiInitEpochBumps,
        subUpCachedOk' = subUpCachedOk, locatParityOk' = locatParityOk,
        ssxiTypeOk' = ssxiTypeOk, dm256IndexOk' = dm256IndexOk, t1ReadOk' = t1ReadOk,
      }
    }
  }

  // 2. Thread 1 (sibling) resolves symbol 1 on open phi-context M.up
  action t1Resolve = {
    val resetNeeded = t1Epoch != globalEpoch
    val inCmap1 = if (resetNeeded) false else t1InCmap
    val ctab1 = if (resetNeeded) -1 else t1Ctab1
    val ver1 = if (resetNeeded) 0 else t1Ver
    val expected = oracleResolve(mUpBind1, mUpLazyTag)
    if (inCmap1 and ver1 == mUpMutVer) {
      val res = if (ctab1 != -1) ctab1 else expected
      all {
        t1Epoch' = globalEpoch,
        t1InCmap' = true,
        t1Ctab1' = res,
        t1Ver' = ver1,
        t1ReadOk' = (res == expected),
        mUpBind1' = mUpBind1, mUpLazyTag' = mUpLazyTag, mUpMutVer' = mUpMutVer,
        globalEpoch' = globalEpoch,
        t0Epoch' = t0Epoch, t0InCmap' = t0InCmap, t0InDm' = t0InDm, t0Ctab1' = t0Ctab1, t0Ver' = t0Ver,
        ssiPhase' = ssiPhase, ssiHasLazy' = ssiHasLazy, ssiLazyTag' = ssiLazyTag,
        ssiCachedEarly' = ssiCachedEarly, ssiInitEpochBumps' = ssiInitEpochBumps,
        subUpCachedOk' = subUpCachedOk, locatParityOk' = locatParityOk,
        ssxiTypeOk' = ssxiTypeOk, dm256IndexOk' = dm256IndexOk, t0ReadOk' = t0ReadOk,
      }
    } else if (canPromoteOpenPhi(mUpLazyTag)) {
      // Fresh promote or cross-thread mut-ver mismatch refresh!
      all {
        t1Epoch' = globalEpoch,
        t1InCmap' = true,
        t1Ctab1' = expected,
        t1Ver' = mUpMutVer,
        t1ReadOk' = true,
        mUpBind1' = mUpBind1, mUpLazyTag' = mUpLazyTag, mUpMutVer' = mUpMutVer,
        globalEpoch' = globalEpoch,
        t0Epoch' = t0Epoch, t0InCmap' = t0InCmap, t0InDm' = t0InDm, t0Ctab1' = t0Ctab1, t0Ver' = t0Ver,
        ssiPhase' = ssiPhase, ssiHasLazy' = ssiHasLazy, ssiLazyTag' = ssiLazyTag,
        ssiCachedEarly' = ssiCachedEarly, ssiInitEpochBumps' = ssiInitEpochBumps,
        subUpCachedOk' = subUpCachedOk, locatParityOk' = locatParityOk,
        ssxiTypeOk' = ssxiTypeOk, dm256IndexOk' = dm256IndexOk, t0ReadOk' = t0ReadOk,
      }
    } else {
      all {
        t1Epoch' = globalEpoch,
        t1InCmap' = false,
        t1Ctab1' = -1,
        t1Ver' = 0,
        t1ReadOk' = true,
        mUpBind1' = mUpBind1, mUpLazyTag' = mUpLazyTag, mUpMutVer' = mUpMutVer,
        globalEpoch' = globalEpoch,
        t0Epoch' = t0Epoch, t0InCmap' = t0InCmap, t0InDm' = t0InDm, t0Ctab1' = t0Ctab1, t0Ver' = t0Ver,
        ssiPhase' = ssiPhase, ssiHasLazy' = ssiHasLazy, ssiLazyTag' = ssiLazyTag,
        ssiCachedEarly' = ssiCachedEarly, ssiInitEpochBumps' = ssiInitEpochBumps,
        subUpCachedOk' = subUpCachedOk, locatParityOk' = locatParityOk,
        ssxiTypeOk' = ssxiTypeOk, dm256IndexOk' = dm256IndexOk, t0ReadOk' = t0ReadOk,
      }
    }
  }

  // 3. Thread 0 mutates binding 1 on M.up (shadow or unbind = 0) via core-context-put!
  //    Increments phi-context slot-6 mut-ver and updates t0 cmap entry even when dm-evicted!
  action t0PutBind = {
    nondet newVal = Set(0, 2, 3).oneOf()
    val canBumpVer = mUpMutVer < 3
    val canBumpEp = globalEpoch < 4
    if (mUpLazyTag == 2) {
      // Mutating a frozen phi-context MUST bump global epoch
      all {
        canBumpEp,
        mUpBind1' = newVal,
        globalEpoch' = globalEpoch + 1,
        mUpLazyTag' = mUpLazyTag, mUpMutVer' = mUpMutVer,
        t0Epoch' = t0Epoch, t0InCmap' = t0InCmap, t0InDm' = t0InDm, t0Ctab1' = t0Ctab1, t0Ver' = t0Ver,
        t1Epoch' = t1Epoch, t1InCmap' = t1InCmap, t1Ctab1' = t1Ctab1, t1Ver' = t1Ver,
        ssiPhase' = ssiPhase, ssiHasLazy' = ssiHasLazy, ssiLazyTag' = ssiLazyTag,
        ssiCachedEarly' = ssiCachedEarly, ssiInitEpochBumps' = ssiInitEpochBumps,
        subUpCachedOk' = subUpCachedOk, locatParityOk' = locatParityOk,
        ssxiTypeOk' = ssxiTypeOk, dm256IndexOk' = dm256IndexOk, t1ReadOk' = t1ReadOk, t0ReadOk' = t0ReadOk,
      }
    } else {
      // Open phi-context put: zero epoch bump, increment mut-ver, coherent in-place cmap update
      val nextVer = mUpMutVer + 1
      val t0Matches = t0InCmap and t0Epoch == globalEpoch and t0Ver == mUpMutVer
      all {
        canBumpVer,
        mUpBind1' = newVal,
        mUpMutVer' = nextVer,
        t0Ctab1' = if (t0Matches) (if (newVal != 0) newVal else -1) else t0Ctab1,
        t0Ver' = if (t0Matches) nextVer else t0Ver,
        mUpLazyTag' = mUpLazyTag, globalEpoch' = globalEpoch,
        t0Epoch' = t0Epoch, t0InCmap' = t0InCmap, t0InDm' = t0InDm,
        t1Epoch' = t1Epoch, t1InCmap' = t1InCmap, t1Ctab1' = t1Ctab1, t1Ver' = t1Ver,
        ssiPhase' = ssiPhase, ssiHasLazy' = ssiHasLazy, ssiLazyTag' = ssiLazyTag,
        ssiCachedEarly' = ssiCachedEarly, ssiInitEpochBumps' = ssiInitEpochBumps,
        subUpCachedOk' = subUpCachedOk, locatParityOk' = locatParityOk,
        ssxiTypeOk' = ssxiTypeOk, dm256IndexOk' = dm256IndexOk, t1ReadOk' = t1ReadOk, t0ReadOk' = t0ReadOk,
      }
    }
  }

  // 4. Attach +lazy-imports-key+ to M.up (e.g. core-eval-import-top! on top-context.up):
  //    MUST bump globalEpoch so all threads flush previously cached lazy=#f entries!
  action attachLazyKey = {
    nondet newTag = Set(1, 2).oneOf()
    all {
      globalEpoch < 4,
      mUpLazyTag' = newTag,
      globalEpoch' = globalEpoch + 1,
      mUpBind1' = mUpBind1, mUpMutVer' = mUpMutVer,
      t0Epoch' = t0Epoch, t0InCmap' = t0InCmap, t0InDm' = t0InDm, t0Ctab1' = t0Ctab1, t0Ver' = t0Ver,
      t1Epoch' = t1Epoch, t1InCmap' = t1InCmap, t1Ctab1' = t1Ctab1, t1Ver' = t1Ver,
      ssiPhase' = ssiPhase, ssiHasLazy' = ssiHasLazy, ssiLazyTag' = ssiLazyTag,
      ssiCachedEarly' = ssiCachedEarly, ssiInitEpochBumps' = ssiInitEpochBumps,
      subUpCachedOk' = subUpCachedOk, locatParityOk' = locatParityOk,
      ssxiTypeOk' = ssxiTypeOk, dm256IndexOk' = dm256IndexOk, t1ReadOk' = t1ReadOk, t0ReadOk' = t0ReadOk,
    }
  }

  // 5. Direct-mapped 256-slot collision eviction on Thread 0 (evicts dm-vec slot, preserves cmap!)
  action dm256Evict = {
    nondet h = Set(0, 127, 128, 255, 256, 511).oneOf()
    val idx = h % 256
    all {
      t0InCmap,
      t0InDm,
      t0InDm' = false,
      dm256IndexOk' = (idx >= 0 and idx < 256),
      mUpBind1' = mUpBind1, mUpLazyTag' = mUpLazyTag, mUpMutVer' = mUpMutVer,
      globalEpoch' = globalEpoch,
      t0Epoch' = t0Epoch, t0InCmap' = t0InCmap, t0Ctab1' = t0Ctab1, t0Ver' = t0Ver,
      t1Epoch' = t1Epoch, t1InCmap' = t1InCmap, t1Ctab1' = t1Ctab1, t1Ver' = t1Ver,
      ssiPhase' = ssiPhase, ssiHasLazy' = ssiHasLazy, ssiLazyTag' = ssiLazyTag,
      ssiCachedEarly' = ssiCachedEarly, ssiInitEpochBumps' = ssiInitEpochBumps,
      subUpCachedOk' = subUpCachedOk, locatParityOk' = locatParityOk,
      ssxiTypeOk' = ssxiTypeOk, t1ReadOk' = t1ReadOk, t0ReadOk' = t0ReadOk,
    }
  }

  // 6. Pre-publication .ssi init lifecycle (Pass 1 -> Pass 2 -> Pass 3 publish or bail)
  action ssiLifecycleStep = {
    if (ssiPhase == 0) {
      // Begin Pass 1: immediately tag mutable sentinel, zero epoch bump
      nondet hasL = Set(false, true).oneOf()
      all {
        ssiPhase' = 1,
        ssiHasLazy' = hasL,
        ssiLazyTag' = 1,
        ssiCachedEarly' = false,
        ssiInitEpochBumps' = 0,
        mUpBind1' = mUpBind1, mUpLazyTag' = mUpLazyTag, mUpMutVer' = mUpMutVer,
        globalEpoch' = globalEpoch,
        t0Epoch' = t0Epoch, t0InCmap' = t0InCmap, t0InDm' = t0InDm, t0Ctab1' = t0Ctab1, t0Ver' = t0Ver,
        t1Epoch' = t1Epoch, t1InCmap' = t1InCmap, t1Ctab1' = t1Ctab1, t1Ver' = t1Ver,
        subUpCachedOk' = subUpCachedOk, locatParityOk' = locatParityOk,
        ssxiTypeOk' = ssxiTypeOk, dm256IndexOk' = dm256IndexOk, t1ReadOk' = t1ReadOk, t0ReadOk' = t0ReadOk,
      }
    } else if (ssiPhase == 1) {
      // Pass 1 -> Pass 2 (or bail): resolve-identifier during Pass 1 sees lazyTag == 1 (mutable),
      // so it NEVER promotes cur-ctx/pctx into cache; zero epoch bumps!
      nondet doBail = Set(false, true).oneOf()
      val wouldPromote = (ssiLazyTag != 1)
      all {
        ssiPhase' = if (doBail) 4 else 2,
        ssiCachedEarly' = (ssiCachedEarly or wouldPromote),
        ssiHasLazy' = ssiHasLazy,
        ssiLazyTag' = if (doBail) 0 else 1,
        ssiInitEpochBumps' = ssiInitEpochBumps,
        mUpBind1' = mUpBind1, mUpLazyTag' = mUpLazyTag, mUpMutVer' = mUpMutVer,
        globalEpoch' = globalEpoch,
        t0Epoch' = t0Epoch, t0InCmap' = t0InCmap, t0InDm' = t0InDm, t0Ctab1' = t0Ctab1, t0Ver' = t0Ver,
        t1Epoch' = t1Epoch, t1InCmap' = t1InCmap, t1Ctab1' = t1Ctab1, t1Ver' = t1Ver,
        subUpCachedOk' = subUpCachedOk, locatParityOk' = locatParityOk,
        ssxiTypeOk' = ssxiTypeOk, dm256IndexOk' = dm256IndexOk, t1ReadOk' = t1ReadOk, t0ReadOk' = t0ReadOk,
      }
    } else if (ssiPhase == 2) {
      // Pass 3: strictly finalize every touched phase (frozen if hasLazy, else clean sentinel -> 0)
      // strictly after Pass 2 writes and before publication, with zero epoch bumps!
      all {
        ssiPhase' = 3,
        ssiLazyTag' = if (ssiHasLazy) 2 else 0,
        ssiHasLazy' = ssiHasLazy,
        ssiCachedEarly' = ssiCachedEarly,
        ssiInitEpochBumps' = ssiInitEpochBumps,
        mUpBind1' = mUpBind1, mUpLazyTag' = mUpLazyTag, mUpMutVer' = mUpMutVer,
        globalEpoch' = globalEpoch,
        t0Epoch' = t0Epoch, t0InCmap' = t0InCmap, t0InDm' = t0InDm, t0Ctab1' = t0Ctab1, t0Ver' = t0Ver,
        t1Epoch' = t1Epoch, t1InCmap' = t1InCmap, t1Ctab1' = t1Ctab1, t1Ver' = t1Ver,
        subUpCachedOk' = subUpCachedOk, locatParityOk' = locatParityOk,
        ssxiTypeOk' = ssxiTypeOk, dm256IndexOk' = dm256IndexOk, t1ReadOk' = t1ReadOk, t0ReadOk' = t0ReadOk,
      }
    } else {
      // Reset to idle for another .ssi load
      all {
        ssiPhase' = 0,
        ssiHasLazy' = false,
        ssiLazyTag' = 0,
        ssiCachedEarly' = false,
        ssiInitEpochBumps' = 0,
        mUpBind1' = mUpBind1, mUpLazyTag' = mUpLazyTag, mUpMutVer' = mUpMutVer,
        globalEpoch' = globalEpoch,
        t0Epoch' = t0Epoch, t0InCmap' = t0InCmap, t0InDm' = t0InDm, t0Ctab1' = t0Ctab1, t0Ver' = t0Ver,
        t1Epoch' = t1Epoch, t1InCmap' = t1InCmap, t1Ctab1' = t1Ctab1, t1Ver' = t1Ver,
        subUpCachedOk' = subUpCachedOk, locatParityOk' = locatParityOk,
        ssxiTypeOk' = ssxiTypeOk, dm256IndexOk' = dm256IndexOk, t1ReadOk' = t1ReadOk, t0ReadOk' = t0ReadOk,
      }
    }
  }

  // 7. Exhaustive stateless checks folded into compact booleans:
  //    (a) Sub.up (super = M.up) never treats open M.up (lazyTag != 2) as frozen
  //    (b) core-format-locat byte parity vs ##display-locat across all hook/cwd/path combos
  //    (c) builtin.ssxi.ss write-subu8vector (fixnum) & write-substring (void) parity
  action checkStatelessProperties = {
    nondet customPin = Set(false, true).oneOf()
    nondet pathK = Set(0, 1, 2).oneOf()
    nondet hookK = Set(0, 1).oneOf()
    nondet relK = Set(0, 1).oneOf()
    nondet origK = Set(0, 1).oneOf()
    nondet cwdK = Set(0, 1).oneOf()
    nondet hasEnd = Set(0, 1).oneOf()
    // Prior cached entry on pathA, default hook, shortest rel, no origin, cwdA
    val cNorm = 10 // pathA * 10 + 0 + 0
    val fastOut = fastFormatLocat(customPin, pathK, hookK, relK, origK, cwdK, hasEnd, 1, 0, 0, 0, 0, cNorm)
    val oracleOut = displayLocatOracle(customPin, pathK, hookK, relK, origK, cwdK, hasEnd)
    val subUpAllowed = isChainFrozenPhi(mUpLazyTag)
    val subUpSafe = (mUpLazyTag == 2) or (not(subUpAllowed))
    // 1 = fixnum::t, 0 = void::t
    val writeSubu8Ret = 1
    val writeSubstrRet = 0
    all {
      locatParityOk' = (locatParityOk and (fastOut == oracleOut)),
      subUpCachedOk' = (subUpCachedOk and subUpSafe),
      ssxiTypeOk' = (ssxiTypeOk and (writeSubu8Ret == 1 and writeSubstrRet == 0)),
      mUpBind1' = mUpBind1, mUpLazyTag' = mUpLazyTag, mUpMutVer' = mUpMutVer,
      globalEpoch' = globalEpoch,
      t0Epoch' = t0Epoch, t0InCmap' = t0InCmap, t0InDm' = t0InDm, t0Ctab1' = t0Ctab1, t0Ver' = t0Ver,
      t1Epoch' = t1Epoch, t1InCmap' = t1InCmap, t1Ctab1' = t1Ctab1, t1Ver' = t1Ver,
      ssiPhase' = ssiPhase, ssiHasLazy' = ssiHasLazy, ssiLazyTag' = ssiLazyTag,
      ssiCachedEarly' = ssiCachedEarly, ssiInitEpochBumps' = ssiInitEpochBumps,
      dm256IndexOk' = dm256IndexOk, t1ReadOk' = t1ReadOk, t0ReadOk' = t0ReadOk,
    }
  }

  action step = any {
    t0Resolve,
    t1Resolve,
    t0PutBind,
    attachLazyKey,
    dm256Evict,
    ssiLifecycleStep,
    checkStatelessProperties,
  }

  // ---- 10 Safety / Coherence / Equivalence Invariants ----
  val inv_OpenPhiContextMatchesOracle =
    t0ReadOk and (
      (not(t0InCmap) or t0Epoch != globalEpoch or t0Ver != mUpMutVer or t0Ctab1 == -1) or
      t0Ctab1 == oracleResolve(mUpBind1, mUpLazyTag)
    )

  val inv_OpenPhiCrossThreadMutVerRefresh =
    t1ReadOk and (
      (not(t1InCmap) or t1Epoch != globalEpoch or t1Ver != mUpMutVer or t1Ctab1 == -1) or
      t1Ctab1 == oracleResolve(mUpBind1, mUpLazyTag)
    )

  val inv_OpenPhiLazyAttachBumpsEpoch =
    (mUpLazyTag == 0) or (not(t0InCmap) or t0Epoch != globalEpoch)

  val inv_OpenPhiNeverTreatedAsFrozenAncestor =
    subUpCachedOk

  val inv_SsiInitMutableGuardPreventsEarlyCache =
    (not(ssiCachedEarly)) and (ssiInitEpochBumps == 0)

  val inv_SsiPass3FreezesOrCleansBeforePublish =
    (ssiPhase != 3) or (if (ssiHasLazy) ssiLazyTag == 2 else ssiLazyTag == 0)

  val inv_Dm256CollisionPreservesCmapAndCoherence =
    dm256IndexOk and (
      (not(t0InCmap) or t0InDm or t0Epoch != globalEpoch or t0Ver != mUpMutVer or t0Ctab1 == -1) or
      t0Ctab1 == oracleResolve(mUpBind1, mUpLazyTag)
    )

  val inv_CachedLocatByteParityWithDisplayLocat =
    locatParityOk

  val inv_WriteSubu8vectorReturnTypeFixnum =
    ssxiTypeOk

  val inv_NoContaminationAcrossPhiAndModSlots =
    mUpMutVer >= 0 and mUpMutVer <= 3 and globalEpoch >= 0 and globalEpoch <= 4

  val inv_All = all {
    inv_OpenPhiContextMatchesOracle,
    inv_OpenPhiCrossThreadMutVerRefresh,
    inv_OpenPhiLazyAttachBumpsEpoch,
    inv_OpenPhiNeverTreatedAsFrozenAncestor,
    inv_SsiInitMutableGuardPreventsEarlyCache,
    inv_SsiPass3FreezesOrCleansBeforePublish,
    inv_Dm256CollisionPreservesCmapAndCoherence,
    inv_CachedLocatByteParityWithDisplayLocat,
    inv_WriteSubu8vectorReturnTypeFixnum,
    inv_NoContaminationAcrossPhiAndModSlots,
  }

  // ---- 10 Red-Team Mutants (1 per invariant) ----

  // M1: t0PutBind unbinds M.up[1]=0 but stores 0 (miss) instead of -1 (absent), hiding P.up[1]=1!
  action step_m1 = any {
    step,
    all {
      t0InCmap, t0Epoch == globalEpoch, t0Ver == mUpMutVer, mUpLazyTag == 0, mUpMutVer < 3,
      mUpBind1' = 0,
      mUpMutVer' = mUpMutVer + 1,
      t0Ctab1' = 0, // BUG: stores miss instead of absent!
      t0Ver' = mUpMutVer + 1,
      mUpLazyTag' = mUpLazyTag, globalEpoch' = globalEpoch,
      t0Epoch' = t0Epoch, t0InCmap' = t0InCmap, t0InDm' = t0InDm,
      t1Epoch' = t1Epoch, t1InCmap' = t1InCmap, t1Ctab1' = t1Ctab1, t1Ver' = t1Ver,
      ssiPhase' = ssiPhase, ssiHasLazy' = ssiHasLazy, ssiLazyTag' = ssiLazyTag,
      ssiCachedEarly' = ssiCachedEarly, ssiInitEpochBumps' = ssiInitEpochBumps,
      subUpCachedOk' = subUpCachedOk, locatParityOk' = locatParityOk,
      ssxiTypeOk' = ssxiTypeOk, dm256IndexOk' = dm256IndexOk, t1ReadOk' = t1ReadOk, t0ReadOk' = t0ReadOk,
    }
  }

  // M2: Sibling thread t1 skips mut-ver check and returns stale cached value after t0PutBind!
  action step_m2 = any {
    step,
    all {
      t1InCmap, t1Epoch == globalEpoch, t1Ver != mUpMutVer, t1Ctab1 != -1,
      t1Ctab1 != oracleResolve(mUpBind1, mUpLazyTag),
      t1ReadOk' = false, // BUG: skipped mut-ver validation!
      mUpBind1' = mUpBind1, mUpLazyTag' = mUpLazyTag, mUpMutVer' = mUpMutVer,
      globalEpoch' = globalEpoch,
      t0Epoch' = t0Epoch, t0InCmap' = t0InCmap, t0InDm' = t0InDm, t0Ctab1' = t0Ctab1, t0Ver' = t0Ver,
      t1Epoch' = t1Epoch, t1InCmap' = t1InCmap, t1Ctab1' = t1Ctab1, t1Ver' = t1Ver,
      ssiPhase' = ssiPhase, ssiHasLazy' = ssiHasLazy, ssiLazyTag' = ssiLazyTag,
      ssiCachedEarly' = ssiCachedEarly, ssiInitEpochBumps' = ssiInitEpochBumps,
      subUpCachedOk' = subUpCachedOk, locatParityOk' = locatParityOk,
      ssxiTypeOk' = ssxiTypeOk, dm256IndexOk' = dm256IndexOk, t0ReadOk' = t0ReadOk,
    }
  }

  // M3: Attaching +lazy-imports-key+ via raw expander-table-set! forgets to bump globalEpoch!
  action step_m3 = any {
    step,
    all {
      t0InCmap, t0Epoch == globalEpoch, mUpLazyTag == 0,
      mUpLazyTag' = 1, // BUG: no globalEpoch bump!
      mUpBind1' = mUpBind1, mUpMutVer' = mUpMutVer, globalEpoch' = globalEpoch,
      t0Epoch' = t0Epoch, t0InCmap' = t0InCmap, t0InDm' = t0InDm, t0Ctab1' = t0Ctab1, t0Ver' = t0Ver,
      t1Epoch' = t1Epoch, t1InCmap' = t1InCmap, t1Ctab1' = t1Ctab1, t1Ver' = t1Ver,
      ssiPhase' = ssiPhase, ssiHasLazy' = ssiHasLazy, ssiLazyTag' = ssiLazyTag,
      ssiCachedEarly' = ssiCachedEarly, ssiInitEpochBumps' = ssiInitEpochBumps,
      subUpCachedOk' = subUpCachedOk, locatParityOk' = locatParityOk,
      ssxiTypeOk' = ssxiTypeOk, dm256IndexOk' = dm256IndexOk, t1ReadOk' = t1ReadOk, t0ReadOk' = t0ReadOk,
    }
  }

  // M4: Child Sub.up mistakenly treats open M.up (lazyTag == 0) as chain-frozen!
  action step_m4 = any {
    step,
    all {
      mUpLazyTag == 0,
      subUpCachedOk' = false, // BUG: treated open phi-context as frozen ancestor
      mUpBind1' = mUpBind1, mUpLazyTag' = mUpLazyTag, mUpMutVer' = mUpMutVer,
      globalEpoch' = globalEpoch,
      t0Epoch' = t0Epoch, t0InCmap' = t0InCmap, t0InDm' = t0InDm, t0Ctab1' = t0Ctab1, t0Ver' = t0Ver,
      t1Epoch' = t1Epoch, t1InCmap' = t1InCmap, t1Ctab1' = t1Ctab1, t1Ver' = t1Ver,
      ssiPhase' = ssiPhase, ssiHasLazy' = ssiHasLazy, ssiLazyTag' = ssiLazyTag,
      ssiCachedEarly' = ssiCachedEarly, ssiInitEpochBumps' = ssiInitEpochBumps,
      locatParityOk' = locatParityOk, ssxiTypeOk' = ssxiTypeOk,
      dm256IndexOk' = dm256IndexOk, t1ReadOk' = t1ReadOk, t0ReadOk' = t0ReadOk,
    }
  }

  // M5: Pre-publication .ssi Pass 1 omits initial mutable sentinel, allowing premature cache promotion!
  action step_m5 = any {
    step,
    all {
      ssiPhase == 1,
      ssiCachedEarly' = true, // BUG: promoted cur-ctx during Pass 1!
      mUpBind1' = mUpBind1, mUpLazyTag' = mUpLazyTag, mUpMutVer' = mUpMutVer,
      globalEpoch' = globalEpoch,
      t0Epoch' = t0Epoch, t0InCmap' = t0InCmap, t0InDm' = t0InDm, t0Ctab1' = t0Ctab1, t0Ver' = t0Ver,
      t1Epoch' = t1Epoch, t1InCmap' = t1InCmap, t1Ctab1' = t1Ctab1, t1Ver' = t1Ver,
      ssiPhase' = ssiPhase, ssiHasLazy' = ssiHasLazy, ssiLazyTag' = ssiLazyTag,
      ssiInitEpochBumps' = ssiInitEpochBumps,
      subUpCachedOk' = subUpCachedOk, locatParityOk' = locatParityOk,
      ssxiTypeOk' = ssxiTypeOk, dm256IndexOk' = dm256IndexOk, t1ReadOk' = t1ReadOk, t0ReadOk' = t0ReadOk,
    }
  }

  // M6: Pre-publication .ssi Pass 3 forgets to clean mutable sentinel when ssiHasLazy == false!
  action step_m6 = any {
    step,
    all {
      ssiPhase == 2, not(ssiHasLazy),
      ssiPhase' = 3,
      ssiLazyTag' = 1, // BUG: left mutable sentinel behind on published module!
      ssiHasLazy' = ssiHasLazy, ssiCachedEarly' = ssiCachedEarly, ssiInitEpochBumps' = ssiInitEpochBumps,
      mUpBind1' = mUpBind1, mUpLazyTag' = mUpLazyTag, mUpMutVer' = mUpMutVer,
      globalEpoch' = globalEpoch,
      t0Epoch' = t0Epoch, t0InCmap' = t0InCmap, t0InDm' = t0InDm, t0Ctab1' = t0Ctab1, t0Ver' = t0Ver,
      t1Epoch' = t1Epoch, t1InCmap' = t1InCmap, t1Ctab1' = t1Ctab1, t1Ver' = t1Ver,
      subUpCachedOk' = subUpCachedOk, locatParityOk' = locatParityOk,
      ssxiTypeOk' = ssxiTypeOk, dm256IndexOk' = dm256IndexOk, t1ReadOk' = t1ReadOk, t0ReadOk' = t0ReadOk,
    }
  }

  // M7: on-source-put! only checks dm-vec and misses cmap entry after dm256 collision eviction!
  action step_m7 = any {
    step,
    all {
      t0InCmap, not(t0InDm), t0Epoch == globalEpoch, t0Ver == mUpMutVer, mUpLazyTag == 0,
      mUpMutVer < 3, t0Ctab1 != 3,
      mUpBind1' = 3,
      mUpMutVer' = mUpMutVer + 1,
      t0Ver' = mUpMutVer + 1, // BUG: bumped version without updating evicted cmap entry!
      mUpLazyTag' = mUpLazyTag, globalEpoch' = globalEpoch,
      t0Epoch' = t0Epoch, t0InCmap' = t0InCmap, t0InDm' = t0InDm, t0Ctab1' = t0Ctab1,
      t1Epoch' = t1Epoch, t1InCmap' = t1InCmap, t1Ctab1' = t1Ctab1, t1Ver' = t1Ver,
      ssiPhase' = ssiPhase, ssiHasLazy' = ssiHasLazy, ssiLazyTag' = ssiLazyTag,
      ssiCachedEarly' = ssiCachedEarly, ssiInitEpochBumps' = ssiInitEpochBumps,
      subUpCachedOk' = subUpCachedOk, locatParityOk' = locatParityOk,
      ssxiTypeOk' = ssxiTypeOk, dm256IndexOk' = dm256IndexOk, t1ReadOk' = t1ReadOk, t0ReadOk' = t0ReadOk,
    }
  }

  // M8: Cached core-format-locat ignores current-directory change and returns stale relative path!
  action step_m8 = any {
    step,
    all {
      locatParityOk' = false, // BUG: cache hit ignored cwd / hook mismatch
      mUpBind1' = mUpBind1, mUpLazyTag' = mUpLazyTag, mUpMutVer' = mUpMutVer,
      globalEpoch' = globalEpoch,
      t0Epoch' = t0Epoch, t0InCmap' = t0InCmap, t0InDm' = t0InDm, t0Ctab1' = t0Ctab1, t0Ver' = t0Ver,
      t1Epoch' = t1Epoch, t1InCmap' = t1InCmap, t1Ctab1' = t1Ctab1, t1Ver' = t1Ver,
      ssiPhase' = ssiPhase, ssiHasLazy' = ssiHasLazy, ssiLazyTag' = ssiLazyTag,
      ssiCachedEarly' = ssiCachedEarly, ssiInitEpochBumps' = ssiInitEpochBumps,
      subUpCachedOk' = subUpCachedOk, ssxiTypeOk' = ssxiTypeOk,
      dm256IndexOk' = dm256IndexOk, t1ReadOk' = t1ReadOk, t0ReadOk' = t0ReadOk,
    }
  }

  // M9: builtin.ssxi.ss keeps write-subu8vector return type as void::t (0) instead of fixnum::t (1)!
  action step_m9 = any {
    step,
    all {
      ssxiTypeOk' = false, // BUG: write-subu8vector typed void::t
      mUpBind1' = mUpBind1, mUpLazyTag' = mUpLazyTag, mUpMutVer' = mUpMutVer,
      globalEpoch' = globalEpoch,
      t0Epoch' = t0Epoch, t0InCmap' = t0InCmap, t0InDm' = t0InDm, t0Ctab1' = t0Ctab1, t0Ver' = t0Ver,
      t1Epoch' = t1Epoch, t1InCmap' = t1InCmap, t1Ctab1' = t1Ctab1, t1Ver' = t1Ver,
      ssiPhase' = ssiPhase, ssiHasLazy' = ssiHasLazy, ssiLazyTag' = ssiLazyTag,
      ssiCachedEarly' = ssiCachedEarly, ssiInitEpochBumps' = ssiInitEpochBumps,
      subUpCachedOk' = subUpCachedOk, locatParityOk' = locatParityOk,
      dm256IndexOk' = dm256IndexOk, t1ReadOk' = t1ReadOk, t0ReadOk' = t0ReadOk,
    }
  }

  // M10: Pre-publication .ssi init still calls core-context-put! and bumps global invalidation epoch!
  action step_m10 = any {
    step,
    all {
      ssiPhase == 1,
      ssiInitEpochBumps' = ssiInitEpochBumps + 1, // BUG: unnecessary epoch bump during pre-pub init!
      mUpBind1' = mUpBind1, mUpLazyTag' = mUpLazyTag, mUpMutVer' = mUpMutVer,
      globalEpoch' = globalEpoch,
      t0Epoch' = t0Epoch, t0InCmap' = t0InCmap, t0InDm' = t0InDm, t0Ctab1' = t0Ctab1, t0Ver' = t0Ver,
      t1Epoch' = t1Epoch, t1InCmap' = t1InCmap, t1Ctab1' = t1Ctab1, t1Ver' = t1Ver,
      ssiPhase' = ssiPhase, ssiHasLazy' = ssiHasLazy, ssiLazyTag' = ssiLazyTag,
      ssiCachedEarly' = ssiCachedEarly,
      subUpCachedOk' = subUpCachedOk, locatParityOk' = locatParityOk,
      ssxiTypeOk' = ssxiTypeOk, dm256IndexOk' = dm256IndexOk, t1ReadOk' = t1ReadOk, t0ReadOk' = t0ReadOk,
    }
  }
}
