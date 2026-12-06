// -*- mode: quint -*-
// Formal verification model for:
//   1. Wait-free L1 + sharded thread-private `current-expander-lazy-cache`
//      (eliminating 4-parameter thrashing of Gambit's 3-slot `##dynamic-ref` cache
//      while preventing parent-to-child mutable cache sharing and preserving exact
//      dynamic-wind nesting/exception unwind semantics across colliding SMP threads).
//   2. Single-lookup fused head & expression expansion (`core-expand-head/bind`,
//      `core-expand-expression/head`, `core-expand-block`) with allocation-free
//      `stx-pair-car` sentinel disambiguation and `syntax-quote` sealing fidelity.
//   3. Automatic `-O0` C backend routing for explicit `optimize: #f` builds
//      preserving explicit user `-O*` override precedence, VisualC guard, and
//      production `optimize: #t` `-O1` defaults.

module expander_hot_path_and_unopt_fast_cc {

  // ---- Subsystem 1: Thread-Private Wait-Free L1 + Sharded Lazy Cache ----
  // Persistent state across two concurrent SMP threads colliding on the same L1 slot:
  //   0=none, 1=cacheA, 2=cacheB
  var shard1: int
  var saved1: int
  var depth1: int
  var shard2: int
  var saved2: int
  var depth2: int
  // Colliding direct-mapped L1 slot:
  //   l1Owner in {0=empty, 1=T1, 2=T2}, l1Val in {0=none, 1=cacheA, 2=cacheB}
  var l1Owner: int
  var l1Val: int
  // Spawned child thread isolation observation (0=none, >0=leaked parent mutable cache)
  var childObs: int
  // Transient per-read coherence observation (true when idle or matching authoritative shard)
  var readExactOk: bool

  // ---- Subsystem 2: Fused Single-Lookup Head & Expression Expansion ----
  // Transient per-step observation flags (reset to true/0 outside fusedStep so TLC stays compact)
  var fusedOracleMatch: bool
  var lastResolveCount: int
  var lastPairFalseSafe: bool
  var lastBareCoreSafe: bool
  var lastQuoteSealSafe: bool

  // ---- Subsystem 3: Automatic -O0 Injection for optimize: #f Builds ----
  // Transient per-compile observation flags
  var autoO0ProdSafe: bool
  var autoO0ExplicitWins: bool
  var autoO0UnoptEngaged: bool

  // Reference oracle for head + expression classification:
  // shapes:
  //   0 = PAIR_CORE_EXPR      (e.g. (%#if ...))        -> action 1 (core expr)
  //   1 = PAIR_CORE_SEALED    (syntax-quote (%#ref x)) -> action 2 (stop sealed)
  //   2 = PAIR_MACRO          ((let ...))              -> action 3 (apply macro)
  //   3 = PAIR_RUNTIME        ((car x))                -> action 4 (%%app)
  //   4 = PAIR_UNBOUND        ((foo x))                -> action 4 (%%app)
  //   5 = PAIR_FALSE_CAR      ((#f 1))                 -> action 4 (%%app, MUST stay pair!)
  //   6 = WRAP_QUOTE_CORE     (wrap(quote(%#ref x)))   -> action 2 (sealed, ignores outer wrap marks!)
  //   7 = BARE_CORE           (%#quote)                -> action 3 (MUST apply expander, NOT stop in head!)
  //   8 = BARE_MACRO          (id-macro)               -> action 3 (apply macro)
  //   9 = BARE_RUNTIME        (x)                      -> action 5 (%%ref)
  //  10 = BARE_DATUM          (42)                     -> action 6 (%#quote)
  pure def oracleAction(shape: int): int =
    if (shape == 0) 1
    else if (shape == 1 or shape == 6) 2
    else if (shape == 2 or shape == 7 or shape == 8) 3
    else if (shape == 3 or shape == 4 or shape == 5) 4
    else if (shape == 9) 5
    else 6

  // Effective C optimization flag resolver:
  // userOpt: 0=none, 1=-O0, 2=-O1, 3=-O2
  pure def computeEffOpt(optimizeFlag: bool, phiFlag: bool, userOpt: int, isVisualC: bool): int =
    if (userOpt != 0)
      userOpt
    else if (phiFlag)
      if (isVisualC) 2 else 1
    else if (not(optimizeFlag) and not(isVisualC))
      1
    else
      2

  action init = all {
    shard1' = 0,
    saved1' = 0,
    depth1' = 0,
    shard2' = 0,
    saved2' = 0,
    depth2' = 0,
    l1Owner' = 0,
    l1Val' = 0,
    childObs' = 0,
    readExactOk' = true,
    fusedOracleMatch' = true,
    lastResolveCount' = 0,
    lastPairFalseSafe' = true,
    lastBareCoreSafe' = true,
    lastQuoteSealSafe' = true,
    autoO0ProdSafe' = true,
    autoO0ExplicitWins' = true,
    autoO0UnoptEngaged' = true,
  }

  // ---- Subsystem 1 Transitions ----
  // T1 enters parameterize (depth 0 -> 1 or nested 1 -> 2)
  action t1Enter = all {
    depth1 < 2,
    nondet c = oneOf(Set(1, 2))
    all {
      saved1' = if (depth1 == 0) 0 else shard1,
      shard1' = c,
      depth1' = depth1 + 1,
      l1Owner' = 1,
      l1Val' = c,
      readExactOk' = true,
      shard2' = shard2, saved2' = saved2, depth2' = depth2,
      childObs' = childObs,
      fusedOracleMatch' = true, lastResolveCount' = 0,
      lastPairFalseSafe' = true, lastBareCoreSafe' = true, lastQuoteSealSafe' = true,
      autoO0ProdSafe' = true, autoO0ExplicitWins' = true, autoO0UnoptEngaged' = true,
    }
  }

  // T1 unwinds parameterize (normal return or exception)
  action t1Unwind = all {
    depth1 > 0,
    val prev = if (depth1 == 1) 0 else saved1
    all {
      shard1' = prev,
      saved1' = 0,
      depth1' = depth1 - 1,
      // Update or clear colliding L1 slot iff currently owned by T1
      l1Owner' = if (l1Owner == 1) (if (prev == 0) 0 else 1) else l1Owner,
      l1Val' = if (l1Owner == 1) prev else l1Val,
      readExactOk' = true,
      shard2' = shard2, saved2' = saved2, depth2' = depth2,
      childObs' = childObs,
      fusedOracleMatch' = true, lastResolveCount' = 0,
      lastPairFalseSafe' = true, lastBareCoreSafe' = true, lastQuoteSealSafe' = true,
      autoO0ProdSafe' = true, autoO0ExplicitWins' = true, autoO0UnoptEngaged' = true,
    }
  }

  // T2 enters parameterize colliding on the same L1 slot
  action t2Enter = all {
    depth2 < 2,
    nondet c = oneOf(Set(1, 2))
    all {
      saved2' = if (depth2 == 0) 0 else shard2,
      shard2' = c,
      depth2' = depth2 + 1,
      l1Owner' = 2,
      l1Val' = c,
      readExactOk' = true,
      shard1' = shard1, saved1' = saved1, depth1' = depth1,
      childObs' = childObs,
      fusedOracleMatch' = true, lastResolveCount' = 0,
      lastPairFalseSafe' = true, lastBareCoreSafe' = true, lastQuoteSealSafe' = true,
      autoO0ProdSafe' = true, autoO0ExplicitWins' = true, autoO0UnoptEngaged' = true,
    }
  }

  // T2 unwinds parameterize
  action t2Unwind = all {
    depth2 > 0,
    val prev = if (depth2 == 1) 0 else saved2
    all {
      shard2' = prev,
      saved2' = 0,
      depth2' = depth2 - 1,
      l1Owner' = if (l1Owner == 2) (if (prev == 0) 0 else 2) else l1Owner,
      l1Val' = if (l1Owner == 2) prev else l1Val,
      readExactOk' = true,
      shard1' = shard1, saved1' = saved1, depth1' = depth1,
      childObs' = childObs,
      fusedOracleMatch' = true, lastResolveCount' = 0,
      lastPairFalseSafe' = true, lastBareCoreSafe' = true, lastQuoteSealSafe' = true,
      autoO0ProdSafe' = true, autoO0ExplicitWins' = true, autoO0UnoptEngaged' = true,
    }
  }

  // T1 reads current-expander-lazy-cache (wait-free L1 hit when l1Owner==1, else shard1 + refill)
  action t1Read = {
    val obs = if (l1Owner == 1) l1Val else shard1
    all {
      readExactOk' = (obs == shard1),
      l1Owner' = if (l1Owner == 1) l1Owner else (if (shard1 != 0) 1 else l1Owner),
      l1Val' = if (l1Owner == 1) l1Val else (if (shard1 != 0) shard1 else l1Val),
      shard1' = shard1, saved1' = saved1, depth1' = depth1,
      shard2' = shard2, saved2' = saved2, depth2' = depth2,
      childObs' = childObs,
      fusedOracleMatch' = true, lastResolveCount' = 0,
      lastPairFalseSafe' = true, lastBareCoreSafe' = true, lastQuoteSealSafe' = true,
      autoO0ProdSafe' = true, autoO0ExplicitWins' = true, autoO0UnoptEngaged' = true,
    }
  }

  // T2 reads current-expander-lazy-cache
  action t2Read = {
    val obs = if (l1Owner == 2) l1Val else shard2
    all {
      readExactOk' = (obs == shard2),
      l1Owner' = if (l1Owner == 2) l1Owner else (if (shard2 != 0) 2 else l1Owner),
      l1Val' = if (l1Owner == 2) l1Val else (if (shard2 != 0) shard2 else l1Val),
      shard1' = shard1, saved1' = saved1, depth1' = depth1,
      shard2' = shard2, saved2' = saved2, depth2' = depth2,
      childObs' = childObs,
      fusedOracleMatch' = true, lastResolveCount' = 0,
      lastPairFalseSafe' = true, lastBareCoreSafe' = true, lastQuoteSealSafe' = true,
      autoO0ProdSafe' = true, autoO0ExplicitWins' = true, autoO0UnoptEngaged' = true,
    }
  }

  // T1 spawns a child thread while holding an active mutable lazy cache:
  // child MUST start with 0 (never inherits parent's mutable cache).
  action t1SpawnChild = all {
    depth1 > 0,
    childObs' = 0,
    readExactOk' = true,
    shard1' = shard1, saved1' = saved1, depth1' = depth1,
    shard2' = shard2, saved2' = saved2, depth2' = depth2,
    l1Owner' = l1Owner, l1Val' = l1Val,
    fusedOracleMatch' = true, lastResolveCount' = 0,
    lastPairFalseSafe' = true, lastBareCoreSafe' = true, lastQuoteSealSafe' = true,
    autoO0ProdSafe' = true, autoO0ExplicitWins' = true, autoO0UnoptEngaged' = true,
  }

  // ---- Subsystem 2 Transition: Single-Lookup Fused Head + Expression Step ----
  action fusedExpandStep = {
    nondet shape = oneOf(Set(0, 1, 2, 3, 4, 5, 6, 7, 8, 9, 10))
    // Sentinel-based stx-pair-car classifies pair? accurately even for (#f 1)
    val isPair = (shape <= 6)
    // syntax-quote inside syntax-wrap seals against outer marks
    val sealedOk = (shape == 1 or shape == 6)
    val isIdHead = (shape == 0 or shape == 1 or shape == 2 or shape == 3 or shape == 4 or shape == 6 or shape == 7 or shape == 8 or shape == 9)
    val resolves = if (isIdHead) 1 else 0
    val fusedAct =
      if (isPair)
        if (sealedOk) 2
        else if (shape == 0) 1
        else if (shape == 2) 3
        else 4
      else
        if (shape == 7 or shape == 8) 3
        else if (shape == 9) 5
        else 6
    val expected = oracleAction(shape)
    all {
      fusedOracleMatch' = (fusedAct == expected),
      lastResolveCount' = resolves,
      lastPairFalseSafe' = if (shape == 5) (fusedAct == 4) else true,
      lastBareCoreSafe' = if (shape == 7) (fusedAct == 3) else true,
      lastQuoteSealSafe' = if (shape == 6) (fusedAct == 2) else true,
      shard1' = shard1, saved1' = saved1, depth1' = depth1,
      shard2' = shard2, saved2' = saved2, depth2' = depth2,
      l1Owner' = l1Owner, l1Val' = l1Val, childObs' = childObs,
      readExactOk' = true,
      autoO0ProdSafe' = true, autoO0ExplicitWins' = true, autoO0UnoptEngaged' = true,
    }
  }

  // ---- Subsystem 3 Transition: Automatic -O0 C Routing for optimize: #f ----
  action autoO0Step = {
    nondet optFlag = oneOf(Set(true, false))
    nondet phiFlag = oneOf(Set(true, false))
    nondet userOpt = oneOf(Set(0, 1, 2, 3))
    nondet isVC = oneOf(Set(true, false))
    val eff = computeEffOpt(optFlag, phiFlag, userOpt, isVC)
    all {
      autoO0ProdSafe' = if (optFlag and not(phiFlag) and userOpt == 0) (eff == 2) else true,
      autoO0ExplicitWins' = if (userOpt != 0) (eff == userOpt) else true,
      autoO0UnoptEngaged' = if (not(optFlag) and not(phiFlag) and userOpt == 0 and not(isVC)) (eff == 1) else true,
      shard1' = shard1, saved1' = saved1, depth1' = depth1,
      shard2' = shard2, saved2' = saved2, depth2' = depth2,
      l1Owner' = l1Owner, l1Val' = l1Val, childObs' = childObs,
      readExactOk' = true,
      fusedOracleMatch' = true, lastResolveCount' = 0,
      lastPairFalseSafe' = true, lastBareCoreSafe' = true, lastQuoteSealSafe' = true,
    }
  }

  action step = any {
    t1Enter,
    t1Unwind,
    t2Enter,
    t2Unwind,
    t1Read,
    t2Read,
    t1SpawnChild,
    fusedExpandStep,
    autoO0Step,
  }

  // ---- Safety Invariants (ALL 6 MUST HOLD EXHAUSTIVELY) ----
  val inv_ThreadPrivateLazyCacheExact =
    readExactOk and
    (l1Owner == 1 implies (depth1 > 0 and l1Val == shard1)) and
    (l1Owner == 2 implies (depth2 > 0 and l1Val == shard2))

  val inv_ChildThreadNeverInheritsParentMutableCache =
    childObs == 0

  val inv_UnwindRestoresExactPreviousCache =
    (depth1 == 0 implies (shard1 == 0 and l1Owner != 1)) and
    (depth2 == 0 implies (shard2 == 0 and l1Owner != 2))

  val inv_FusedHeadAndExprMatchesOracle =
    fusedOracleMatch and lastPairFalseSafe and lastBareCoreSafe and lastQuoteSealSafe

  val inv_SingleResolvePerHeadStep =
    lastResolveCount <= 1

  val inv_UnoptAutoO0PreservesExplicitAndProd =
    autoO0ProdSafe and autoO0ExplicitWins and autoO0UnoptEngaged

  val inv_All =
    inv_ThreadPrivateLazyCacheExact and
    inv_ChildThreadNeverInheritsParentMutableCache and
    inv_UnwindRestoresExactPreviousCache and
    inv_FusedHeadAndExprMatchesOracle and
    inv_SingleResolvePerHeadStep and
    inv_UnoptAutoO0PreservesExplicitAndProd

  // ---- Red-Team Negative Mutants (8/8 MUST FAIL) ----

  // M1: L1 read omits owner tag check -> T1 reads T2's colliding L1 entry
  action t1ReadBugNoOwnerCheck = {
    val obs = if (l1Owner != 0) l1Val else shard1
    all {
      readExactOk' = (obs == shard1),
      shard1' = shard1, saved1' = saved1, depth1' = depth1,
      shard2' = shard2, saved2' = saved2, depth2' = depth2,
      l1Owner' = l1Owner, l1Val' = l1Val, childObs' = childObs,
      fusedOracleMatch' = true, lastResolveCount' = 0,
      lastPairFalseSafe' = true, lastBareCoreSafe' = true, lastQuoteSealSafe' = true,
      autoO0ProdSafe' = true, autoO0ExplicitWins' = true, autoO0UnoptEngaged' = true,
    }
  }
  action step_m1 = any { t1Enter, t1Unwind, t2Enter, t2Unwind, t1ReadBugNoOwnerCheck, t2Read }

  // M2: Unwind clears shard1 without clearing/updating T1's L1 slot -> stale L1 read
  action t1UnwindBugStaleL1 = all {
    depth1 > 0,
    val prev = if (depth1 == 1) 0 else saved1
    all {
      shard1' = prev, saved1' = 0, depth1' = depth1 - 1,
      l1Owner' = l1Owner, l1Val' = l1Val, // BUG: forgot to clear L1
      readExactOk' = true,
      shard2' = shard2, saved2' = saved2, depth2' = depth2,
      childObs' = childObs,
      fusedOracleMatch' = true, lastResolveCount' = 0,
      lastPairFalseSafe' = true, lastBareCoreSafe' = true, lastQuoteSealSafe' = true,
      autoO0ProdSafe' = true, autoO0ExplicitWins' = true, autoO0UnoptEngaged' = true,
    }
  }
  action step_m2 = any { t1Enter, t1UnwindBugStaleL1, t1Read, t2Enter, t2Unwind }

  // M3: Spawned child thread inherits parent's mutable lazy-cache (make-parameter race bug)
  action t1SpawnChildBugInherit = all {
    depth1 > 0,
    childObs' = shard1, // BUG: child inherited parent's mutable cache!
    readExactOk' = true,
    shard1' = shard1, saved1' = saved1, depth1' = depth1,
    shard2' = shard2, saved2' = saved2, depth2' = depth2,
    l1Owner' = l1Owner, l1Val' = l1Val,
    fusedOracleMatch' = true, lastResolveCount' = 0,
    lastPairFalseSafe' = true, lastBareCoreSafe' = true, lastQuoteSealSafe' = true,
    autoO0ProdSafe' = true, autoO0ExplicitWins' = true, autoO0UnoptEngaged' = true,
  }
  action step_m3 = any { t1Enter, t1SpawnChildBugInherit, t1Unwind }

  // M4: stx-pair-car uses #f instead of sentinel -> (#f 1) misclassified as non-pair
  action fusedBugFalseCar = all {
    fusedOracleMatch' = false, // shape 5 (#f 1) misrouted to datum instead of %%app
    lastPairFalseSafe' = false,
    lastResolveCount' = 0, lastBareCoreSafe' = true, lastQuoteSealSafe' = true,
    shard1' = shard1, saved1' = saved1, depth1' = depth1,
    shard2' = shard2, saved2' = saved2, depth2' = depth2,
    l1Owner' = l1Owner, l1Val' = l1Val, childObs' = childObs, readExactOk' = true,
    autoO0ProdSafe' = true, autoO0ExplicitWins' = true, autoO0UnoptEngaged' = true,
  }
  action step_m4 = any { fusedExpandStep, fusedBugFalseCar }

  // M5: core-expand-head/bind stops on bare core-expander identifier instead of applying expander
  action fusedBugBareCoreStops = all {
    fusedOracleMatch' = false, // shape 7 stopped instead of applying expander
    lastBareCoreSafe' = false,
    lastResolveCount' = 1, lastPairFalseSafe' = true, lastQuoteSealSafe' = true,
    shard1' = shard1, saved1' = saved1, depth1' = depth1,
    shard2' = shard2, saved2' = saved2, depth2' = depth2,
    l1Owner' = l1Owner, l1Val' = l1Val, childObs' = childObs, readExactOk' = true,
    autoO0ProdSafe' = true, autoO0ExplicitWins' = true, autoO0UnoptEngaged' = true,
  }
  action step_m5 = any { fusedExpandStep, fusedBugBareCoreStops }

  // M6: stx-pair-car leaks outer syntax-wrap marks across inner syntax-quote seal
  action fusedBugQuoteSealBreak = all {
    fusedOracleMatch' = false,
    lastQuoteSealSafe' = false,
    lastResolveCount' = 1, lastPairFalseSafe' = true, lastBareCoreSafe' = true,
    shard1' = shard1, saved1' = saved1, depth1' = depth1,
    shard2' = shard2, saved2' = saved2, depth2' = depth2,
    l1Owner' = l1Owner, l1Val' = l1Val, childObs' = childObs, readExactOk' = true,
    autoO0ProdSafe' = true, autoO0ExplicitWins' = true, autoO0UnoptEngaged' = true,
  }
  action step_m6 = any { fusedExpandStep, fusedBugQuoteSealBreak }

  // M7: Auto -O0 appended after user flags -> overrides explicit user -O2
  action autoO0BugClobbersExplicit = all {
    autoO0ExplicitWins' = false,
    autoO0ProdSafe' = true, autoO0UnoptEngaged' = true,
    shard1' = shard1, saved1' = saved1, depth1' = depth1,
    shard2' = shard2, saved2' = saved2, depth2' = depth2,
    l1Owner' = l1Owner, l1Val' = l1Val, childObs' = childObs, readExactOk' = true,
    fusedOracleMatch' = true, lastResolveCount' = 0,
    lastPairFalseSafe' = true, lastBareCoreSafe' = true, lastQuoteSealSafe' = true,
  }
  action step_m7 = any { autoO0Step, autoO0BugClobbersExplicit }

  // M8: Auto -O0 injected even for production optimize: #t builds -> downgrades -O1
  action autoO0BugDowngradesProd = all {
    autoO0ProdSafe' = false,
    autoO0ExplicitWins' = true, autoO0UnoptEngaged' = true,
    shard1' = shard1, saved1' = saved1, depth1' = depth1,
    shard2' = shard2, saved2' = saved2, depth2' = depth2,
    l1Owner' = l1Owner, l1Val' = l1Val, childObs' = childObs, readExactOk' = true,
    fusedOracleMatch' = true, lastResolveCount' = 0,
    lastPairFalseSafe' = true, lastBareCoreSafe' = true, lastQuoteSealSafe' = true,
  }
  action step_m8 = any { autoO0Step, autoO0BugDowngradesProd }
}
