// -*- mode: quint -*-
// Formal verification of Direct Compiled-.ssi Fast Loader + Lock-Free
// Demand-Driven Lazy Import Binding for Gerbil-SMP (`gerbil/expander`).
//
// Proves:
//   1. Exact algebraic equivalence between lock-free lazy import resolution
//      (using immutable per-module per-phi export indices and associative
//      precedence `first-strong-else-last-weak`) and the eager `core-bind-import!`
//      expander oracle across local shadowing, strong-over-weak, later-weak-over-
//      earlier-weak, diamond imports, and multi-phi (`phi: +1`) phase shifts.
//   2. Two-pass deferred export equivalence (when `%#export` precedes
//      `%#define-runtime` / `%#define-syntax` in `.ssi` files).
//   3. Fail-closed fallback on unsupported `.ssi` forms or unbound syntax refs
//      (never publishes partial `module-context`).
//   4. Zero post-publish mutation and zero torn reads by concurrent SMP readers
//      across RCU registry publication and `core-invalidate-module!`.

module compiled_ssi_lazy_import_loader {
  // Symbols: 1 = local+imported (shadow test), 2 = imported by M0 & M1 (precedence test),
  //          3 = phi-shifted import test.
  pure val SYMS: Set[int] = Set(1, 2, 3)
  pure val PHIS: Set[int] = Set(0, 1)

  // Binding record: bval == 0 means unbound.
  type Binding = {
    bval: int,
    weak: bool,
    isImport: bool
  }

  // Export entry from an upstream module.
  type ExportRec = {
    phi: int,
    sym: int,
    bval: int,
    weak: bool
  }

  // Ordered import descriptor: (srcMod, dphi) where srcMod in {0, 1}.
  type ImportDesc = {
    src: int,
    dphi: int
  }

  pure val UNBOUND: Binding = { bval: 0, weak: false, isImport: false }

  pure def mkKey(phi: int, sym: int): int = phi * 10 + sym

  pure val EMPTY_TABLE: int -> Binding =
    Map(
      1 -> UNBOUND, 2 -> UNBOUND, 3 -> UNBOUND,
      11 -> UNBOUND, 12 -> UNBOUND, 13 -> UNBOUND
    )

  // Associative import-precedence combiner matching `core-bind!` (`core.ss`):
  //   - Existing strong binding stays (first strong wins).
  //   - Existing weak binding is replaced by any later import (strong or weak).
  //   - Unbound is replaced by the incoming binding.
  pure def combineImport(prev: Binding, inc: Binding): Binding =
    if (inc.bval == 0) prev
    else if (prev.bval == 0) inc
    else if (not(prev.weak)) prev
    else inc

  // Exact `core-bind!` update when inserting a local non-import binding over
  // an existing binding (local non-import always shadows import bindings).
  pure def applyLocalBind(prev: Binding, localVal: int): Binding =
    if (localVal == 0) prev
    else { bval: localVal, weak: false, isImport: false }

  // Fold an export list of a module into an immutable per-(phi, sym) export index
  // using the associative `combineImport` law.
  pure def buildExportIndex(exps: List[ExportRec]): int -> Binding =
    exps.foldl(EMPTY_TABLE, (acc, e) =>
      val k = mkKey(e.phi, e.sym)
      val inc: Binding = { bval: e.bval, weak: e.weak, isImport: true }
      acc.set(k, combineImport(acc.get(k), inc))
    )

  // Lookup in an upstream module's pre-reduced export index shifted by dphi.
  pure def lookupUpstreamExport(expIdx: int -> Binding, targetPhi: int, dphi: int, sym: int): Binding =
    val srcPhi = targetPhi - dphi
    if (srcPhi.in(PHIS))
      expIdx.get(mkKey(srcPhi, sym))
    else
      UNBOUND

  // Eager oracle: bind all upstream imports in exact order, then bind local defs.
  // (In `.ssi`, local defs shadow imports regardless of order in valid compiled modules.)
  pure def computeEagerOracle(
    m0Exps: List[ExportRec],
    m1Exps: List[ExportRec],
    imports: List[ImportDesc],
    locals: int -> int
  ): int -> Binding =
    val afterImports = imports.foldl(EMPTY_TABLE, (tbl, imp) =>
      val exps = if (imp.src == 0) m0Exps else m1Exps
      exps.foldl(tbl, (t, e) =>
        val tPhi = e.phi + imp.dphi
        if (tPhi.in(PHIS))
          val k = mkKey(tPhi, e.sym)
          val inc: Binding = { bval: e.bval, weak: e.weak, isImport: true }
          t.set(k, combineImport(t.get(k), inc))
        else t
      )
    )
    PHIS.fold(afterImports, (t1, p) =>
      SYMS.fold(t1, (t2, s) =>
        val k = mkKey(p, s)
        val lv = locals.get(k)
        t2.set(k, applyLocalBind(t2.get(k), lv))
      )
    )

  // Lock-free lazy resolver: check `localTable` FIRST; on miss, fold immutable
  // upstream `exportIndex`es in exact import order with `combineImport`.
  pure def resolveLazy(
    localTable: int -> Binding,
    lazyEntries: List[ImportDesc],
    m0Idx: int -> Binding,
    m1Idx: int -> Binding,
    phi: int,
    sym: int
  ): Binding =
    val k = mkKey(phi, sym)
    val loc = localTable.get(k)
    if (loc.bval != 0)
      loc
    else
      lazyEntries.foldl(UNBOUND, (best, imp) =>
        val idx = if (imp.src == 0) m0Idx else m1Idx
        val cand = lookupUpstreamExport(idx, phi, imp.dphi, sym)
        combineImport(best, cand)
      )

  // Compute expected exported bindings of M2 for export spec list `m2ExportSyms`
  // (at phi=0) from a binding table or resolver.
  pure def computeOracleExports(oracle: int -> Binding): int -> Binding =
    Map(
      1 -> oracle.get(mkKey(0, 1)),
      2 -> oracle.get(mkKey(0, 2)),
      3 -> oracle.get(mkKey(0, 3))
    )

  // Mutable state variables
  var m0WeakSym2: bool
  var m1WeakSym2: bool
  var impOrderReversed: bool
  var imp1PhaseShift: bool
  var hasLocalShadowSym1: bool
  var hasUnsupportedForm: bool
  var unboundSyntaxRef: bool

  // Fast-loader lifecycle for M2:
  //   "init" -> "pass1" -> "pass2" -> "published"
  //   or "init" -> "pass1" -> "fallback_done" -> "published"
  //   or "published" -> "invalidated" -> "init" (reloaded)
  var phase: str
  var version: int
  var published: bool
  var loadedViaFallback: bool
  var exportIndexReady: bool
  var mutatedAfterPublish: bool
  var partialPublished: bool

  // M2's internal structures
  var m2LocalTable: int -> Binding
  var m2LazyEntries: List[ImportDesc]
  var m2Exports: int -> Binding

  // Published RCU snapshot state
  var regHasM2: bool
  var regVersion: int
  var regExportIndexReady: bool
  var regLocalTable: int -> Binding
  var regLazyEntries: List[ImportDesc]
  var regExports: int -> Binding

  // Concurrent SMP reader observations
  var readerSnapVer: int
  var readerSawTorn: bool
  var readerObservedMismatch: bool

  // Derived upstream export lists & indices for the chosen scenario
  val curM0Exps: List[ExportRec] = [
    { phi: 0, sym: 1, bval: 1, weak: false },
    { phi: 0, sym: 2, bval: 2, weak: m0WeakSym2 },
    { phi: 0, sym: 3, bval: 3, weak: false }
  ]

  val curM1Exps: List[ExportRec] = [
    { phi: 0, sym: 2, bval: 4, weak: m1WeakSym2 },
    { phi: 0, sym: 3, bval: 3, weak: false }
  ]

  val curImports: List[ImportDesc] =
    val d1 = if (imp1PhaseShift) 1 else 0
    if (impOrderReversed)
      [{ src: 1, dphi: d1 }, { src: 0, dphi: 0 }]
    else
      [{ src: 0, dphi: 0 }, { src: 1, dphi: d1 }]

  val curLocals: int -> int =
    Map(
      1 -> (if (hasLocalShadowSym1) 5 else 0),
      2 -> 0,
      3 -> 0,
      11 -> 0,
      12 -> 0,
      13 -> 0
    )

  val curOracle: int -> Binding =
    computeEagerOracle(curM0Exps, curM1Exps, curImports, curLocals)

  val curM0Idx: int -> Binding = buildExportIndex(curM0Exps)
  val curM1Idx: int -> Binding = buildExportIndex(curM1Exps)

  action init = {
    nondet w0 = oneOf(Set(false, true))
    nondet w1 = oneOf(Set(false, true))
    nondet rev = oneOf(Set(false, true))
    nondet shift = oneOf(Set(false, true))
    nondet shadow = oneOf(Set(false, true))
    nondet unsup = oneOf(Set(false, true))
    nondet unb = oneOf(Set(false, true))
    all {
      // Exclude invalid compiled-ssi strong-strong distinct-id conflict
      // (already rejected by gxc when compiling `.ss` -> `.ssi`).
      (w0 or w1),
      m0WeakSym2' = w0,
      m1WeakSym2' = w1,
      impOrderReversed' = rev,
      imp1PhaseShift' = shift,
      hasLocalShadowSym1' = shadow,
      hasUnsupportedForm' = unsup,
      unboundSyntaxRef' = unb,
      phase' = "init",
      version' = 1,
      published' = false,
      loadedViaFallback' = false,
      exportIndexReady' = false,
      mutatedAfterPublish' = false,
      partialPublished' = false,
      m2LocalTable' = EMPTY_TABLE,
      m2LazyEntries' = [],
      m2Exports' = Map(1 -> UNBOUND, 2 -> UNBOUND, 3 -> UNBOUND),
      regHasM2' = false,
      regVersion' = 0,
      regExportIndexReady' = false,
      regLocalTable' = EMPTY_TABLE,
      regLazyEntries' = [],
      regExports' = Map(1 -> UNBOUND, 2 -> UNBOUND, 3 -> UNBOUND),
      readerSnapVer' = 0,
      readerSawTorn' = false,
      readerObservedMismatch' = false
    }
  }

  // Fast loader Pass 1: parse closed forms, bind locals, attach ordered lazy imports,
  // defer `%#export` to Pass 2. Fail closed if unsupported form or unbound syntax ref.
  action actFastPass1 = all {
    phase == "init",
    if (hasUnsupportedForm or unboundSyntaxRef) {
      // Fail closed: discard partial state, hand off to standard eager expander.
      all {
        phase' = "fallback_pending",
        m2LocalTable' = EMPTY_TABLE,
        m2LazyEntries' = [],
        exportIndexReady' = false,
        loadedViaFallback' = false,
        published' = published,
        m2Exports' = m2Exports,
        regHasM2' = regHasM2,
        regVersion' = regVersion,
        regExportIndexReady' = regExportIndexReady,
        regLocalTable' = regLocalTable,
        regLazyEntries' = regLazyEntries,
        regExports' = regExports
      }
    } else {
      val locs = curLocals
      val newLocal = PHIS.fold(EMPTY_TABLE, (t1, p) =>
        SYMS.fold(t1, (t2, s) =>
          val k = mkKey(p, s)
          t2.set(k, applyLocalBind(UNBOUND, locs.get(k)))
        )
      )
      all {
        phase' = "pass1_done",
        m2LocalTable' = newLocal,
        m2LazyEntries' = curImports,
        exportIndexReady' = false,
        loadedViaFallback' = false,
        published' = published,
        m2Exports' = m2Exports,
        regHasM2' = regHasM2,
        regVersion' = regVersion,
        regExportIndexReady' = regExportIndexReady,
        regLocalTable' = regLocalTable,
        regLazyEntries' = regLazyEntries,
        regExports' = regExports
      }
    },
    m0WeakSym2' = m0WeakSym2,
    m1WeakSym2' = m1WeakSym2,
    impOrderReversed' = impOrderReversed,
    imp1PhaseShift' = imp1PhaseShift,
    hasLocalShadowSym1' = hasLocalShadowSym1,
    hasUnsupportedForm' = hasUnsupportedForm,
    unboundSyntaxRef' = unboundSyntaxRef,
    version' = version,
    mutatedAfterPublish' = mutatedAfterPublish,
    partialPublished' = partialPublished,
    readerSnapVer' = readerSnapVer,
    readerSawTorn' = readerSawTorn,
    readerObservedMismatch' = readerObservedMismatch
  }

  // Fast loader Pass 2: resolve deferred `%#export` specs using localTable + lazyEntries
  // and finalize immutable exportIndex BEFORE publishing.
  action actFastPass2 = all {
    phase == "pass1_done",
    val exps = Map(
      1 -> resolveLazy(m2LocalTable, m2LazyEntries, curM0Idx, curM1Idx, 0, 1),
      2 -> resolveLazy(m2LocalTable, m2LazyEntries, curM0Idx, curM1Idx, 0, 2),
      3 -> resolveLazy(m2LocalTable, m2LazyEntries, curM0Idx, curM1Idx, 0, 3)
    )
    all {
      phase' = "ready_to_publish",
      m2Exports' = exps,
      exportIndexReady' = true,
      m0WeakSym2' = m0WeakSym2,
      m1WeakSym2' = m1WeakSym2,
      impOrderReversed' = impOrderReversed,
      imp1PhaseShift' = imp1PhaseShift,
      hasLocalShadowSym1' = hasLocalShadowSym1,
      hasUnsupportedForm' = hasUnsupportedForm,
      unboundSyntaxRef' = unboundSyntaxRef,
      version' = version,
      published' = published,
      loadedViaFallback' = loadedViaFallback,
      mutatedAfterPublish' = mutatedAfterPublish,
      partialPublished' = partialPublished,
      m2LocalTable' = m2LocalTable,
      m2LazyEntries' = m2LazyEntries,
      regHasM2' = regHasM2,
      regVersion' = regVersion,
      regExportIndexReady' = regExportIndexReady,
      regLocalTable' = regLocalTable,
      regLazyEntries' = regLazyEntries,
      regExports' = regExports,
      readerSnapVer' = readerSnapVer,
      readerSawTorn' = readerSawTorn,
      readerObservedMismatch' = readerObservedMismatch
    }
  }

  // Standard eager fallback path when fast loader fails closed.
  action actFallbackExpand = all {
    phase == "fallback_pending",
    val oracle = curOracle
    all {
      phase' = "ready_to_publish",
      loadedViaFallback' = true,
      m2LocalTable' = oracle,
      m2LazyEntries' = [],
      m2Exports' = computeOracleExports(oracle),
      exportIndexReady' = true,
      m0WeakSym2' = m0WeakSym2,
      m1WeakSym2' = m1WeakSym2,
      impOrderReversed' = impOrderReversed,
      imp1PhaseShift' = imp1PhaseShift,
      hasLocalShadowSym1' = hasLocalShadowSym1,
      hasUnsupportedForm' = hasUnsupportedForm,
      unboundSyntaxRef' = unboundSyntaxRef,
      version' = version,
      published' = published,
      mutatedAfterPublish' = mutatedAfterPublish,
      partialPublished' = partialPublished,
      regHasM2' = regHasM2,
      regVersion' = regVersion,
      regExportIndexReady' = regExportIndexReady,
      regLocalTable' = regLocalTable,
      regLazyEntries' = regLazyEntries,
      regExports' = regExports,
      readerSnapVer' = readerSnapVer,
      readerSawTorn' = readerSawTorn,
      readerObservedMismatch' = readerObservedMismatch
    }
  }

  // Atomic RCU publication into `__module-registry` AFTER Pass 2 & exportIndex complete.
  action actPublish = all {
    phase == "ready_to_publish",
    exportIndexReady,
    phase' = "published",
    published' = true,
    regHasM2' = true,
    regVersion' = version,
    regExportIndexReady' = exportIndexReady,
    regLocalTable' = m2LocalTable,
    regLazyEntries' = m2LazyEntries,
    regExports' = m2Exports,
    m0WeakSym2' = m0WeakSym2,
    m1WeakSym2' = m1WeakSym2,
    impOrderReversed' = impOrderReversed,
    imp1PhaseShift' = imp1PhaseShift,
    hasLocalShadowSym1' = hasLocalShadowSym1,
    hasUnsupportedForm' = hasUnsupportedForm,
    unboundSyntaxRef' = unboundSyntaxRef,
    version' = version,
    loadedViaFallback' = loadedViaFallback,
    exportIndexReady' = exportIndexReady,
    mutatedAfterPublish' = mutatedAfterPublish,
    partialPublished' = partialPublished,
    m2LocalTable' = m2LocalTable,
    m2LazyEntries' = m2LazyEntries,
    m2Exports' = m2Exports,
    readerSnapVer' = readerSnapVer,
    readerSawTorn' = readerSawTorn,
    readerObservedMismatch' = readerObservedMismatch
  }

  // Lock-free wait-free SMP reader resolves any (phi, sym) from RCU snapshot
  // with ZERO mutation to M2's tables.
  action actSmpReaderResolve = all {
    regHasM2,
    nondet p = oneOf(PHIS)
    nondet s = oneOf(SYMS)
    val observed = resolveLazy(regLocalTable, regLazyEntries, curM0Idx, curM1Idx, p, s)
    val expected = curOracle.get(mkKey(p, s))
    all {
      readerSnapVer' = regVersion,
      readerSawTorn' = (readerSawTorn or not(regExportIndexReady)),
      readerObservedMismatch' = (readerObservedMismatch or (observed != expected)),
      m0WeakSym2' = m0WeakSym2,
      m1WeakSym2' = m1WeakSym2,
      impOrderReversed' = impOrderReversed,
      imp1PhaseShift' = imp1PhaseShift,
      hasLocalShadowSym1' = hasLocalShadowSym1,
      hasUnsupportedForm' = hasUnsupportedForm,
      unboundSyntaxRef' = unboundSyntaxRef,
      phase' = phase,
      version' = version,
      published' = published,
      loadedViaFallback' = loadedViaFallback,
      exportIndexReady' = exportIndexReady,
      mutatedAfterPublish' = mutatedAfterPublish,
      partialPublished' = partialPublished,
      m2LocalTable' = m2LocalTable,
      m2LazyEntries' = m2LazyEntries,
      m2Exports' = m2Exports,
      regHasM2' = regHasM2,
      regVersion' = regVersion,
      regExportIndexReady' = regExportIndexReady,
      regLocalTable' = regLocalTable,
      regLazyEntries' = regLazyEntries,
      regExports' = regExports
    }
  }

  // `core-invalidate-module!`: atomically removes M2 from RCU snapshot and
  // allows clean reload at version + 1 (bounded to 2 for finite TLC).
  action actInvalidateAndReload = all {
    phase == "published",
    version < 2,
    phase' = "init",
    version' = version + 1,
    published' = false,
    loadedViaFallback' = false,
    exportIndexReady' = false,
    m2LocalTable' = EMPTY_TABLE,
    m2LazyEntries' = [],
    m2Exports' = Map(1 -> UNBOUND, 2 -> UNBOUND, 3 -> UNBOUND),
    regHasM2' = false,
    regVersion' = regVersion,
    regExportIndexReady' = false,
    regLocalTable' = EMPTY_TABLE,
    regLazyEntries' = [],
    regExports' = Map(1 -> UNBOUND, 2 -> UNBOUND, 3 -> UNBOUND),
    m0WeakSym2' = m0WeakSym2,
    m1WeakSym2' = m1WeakSym2,
    impOrderReversed' = impOrderReversed,
    imp1PhaseShift' = imp1PhaseShift,
    hasLocalShadowSym1' = hasLocalShadowSym1,
    hasUnsupportedForm' = hasUnsupportedForm,
    unboundSyntaxRef' = unboundSyntaxRef,
    mutatedAfterPublish' = mutatedAfterPublish,
    partialPublished' = partialPublished,
    readerSnapVer' = readerSnapVer,
    readerSawTorn' = readerSawTorn,
    readerObservedMismatch' = readerObservedMismatch
  }

  action actStutter = all {
    m0WeakSym2' = m0WeakSym2,
    m1WeakSym2' = m1WeakSym2,
    impOrderReversed' = impOrderReversed,
    imp1PhaseShift' = imp1PhaseShift,
    hasLocalShadowSym1' = hasLocalShadowSym1,
    hasUnsupportedForm' = hasUnsupportedForm,
    unboundSyntaxRef' = unboundSyntaxRef,
    phase' = phase,
    version' = version,
    published' = published,
    loadedViaFallback' = loadedViaFallback,
    exportIndexReady' = exportIndexReady,
    mutatedAfterPublish' = mutatedAfterPublish,
    partialPublished' = partialPublished,
    m2LocalTable' = m2LocalTable,
    m2LazyEntries' = m2LazyEntries,
    m2Exports' = m2Exports,
    regHasM2' = regHasM2,
    regVersion' = regVersion,
    regExportIndexReady' = regExportIndexReady,
    regLocalTable' = regLocalTable,
    regLazyEntries' = regLazyEntries,
    regExports' = regExports,
    readerSnapVer' = readerSnapVer,
    readerSawTorn' = readerSawTorn,
    readerObservedMismatch' = readerObservedMismatch
  }

  action step = any {
    actFastPass1,
    actFastPass2,
    actFallbackExpand,
    actPublish,
    actSmpReaderResolve,
    actInvalidateAndReload,
    actStutter
  }

  // =========================================================================
  // 7 FORMAL SAFETY & EQUIVALENCE INVARIANTS
  // =========================================================================

  // 1. Lock-free lazy resolution matches the eager `core-bind-import!` oracle
  //    for ALL (phi, sym) once published.
  val inv_LazyResolutionMatchesEagerOracle: bool =
    (not(regHasM2)) or (
      PHIS.forall(p =>
        SYMS.forall(s =>
          resolveLazy(regLocalTable, regLazyEntries, curM0Idx, curM1Idx, p, s)
            == curOracle.get(mkKey(p, s))
        )
      ) and not(readerObservedMismatch)
    )

  // 2. Two-pass deferred exports and pre-reduced export indices match the eager oracle.
  val inv_ExportIndexAssociativeEquivalence: bool =
    (not(regHasM2)) or (regExports == computeOracleExports(curOracle))

  // 3. Unsupported forms or unbound syntax refs NEVER publish via fast path.
  val inv_FailClosedOnUnsupportedOrUnbound: bool =
    (not(partialPublished)) and (
      (not(regHasM2)) or
      (not(hasUnsupportedForm or unboundSyntaxRef)) or
      loadedViaFallback
    )

  // 4. Published module contexts are strictly immutable (zero post-publish mutation).
  val inv_ZeroMutationAfterPublish: bool = not(mutatedAfterPublish)

  // 5. SMP readers never observe torn / unfinalized module state.
  val inv_ZeroTornReadBySmpReaders: bool =
    (not(readerSawTorn)) and ((not(regHasM2)) or regExportIndexReady)

  // 6. Phase-shift isolation: phi=+1 import binds at phi=1 only, never leaks to phi=0.
  val inv_PhiShiftIsolation: bool =
    (not(regHasM2)) or (
      if (imp1PhaseShift)
        (resolveLazy(regLocalTable, regLazyEntries, curM0Idx, curM1Idx, 1, 2).bval == 4)
        and (resolveLazy(regLocalTable, regLazyEntries, curM0Idx, curM1Idx, 0, 2).bval == 2)
      else
        (resolveLazy(regLocalTable, regLazyEntries, curM0Idx, curM1Idx, 1, 2).bval == 0)
    )

  // 7. Invalidation linearizability: reader snapshot version never exceeds published version.
  val inv_InvalidationLinearizable: bool =
    (readerSnapVer <= version) and ((not(regHasM2)) or (regVersion == version))

  val inv_All: bool =
    inv_LazyResolutionMatchesEagerOracle and
    inv_ExportIndexAssociativeEquivalence and
    inv_FailClosedOnUnsupportedOrUnbound and
    inv_ZeroMutationAfterPublish and
    inv_ZeroTornReadBySmpReaders and
    inv_PhiShiftIsolation and
    inv_InvalidationLinearizable

  // =========================================================================
  // 6 RED-TEAM MUTANTS (EACH MUST BE NEG-CAUGHT BY TLC)
  // =========================================================================

  // M1: Buggy combiner keeps FIRST weak import instead of LAST weak import.
  pure def buggyCombineFirstWeak(prev: Binding, inc: Binding): Binding =
    if (inc.bval == 0) prev
    else if (prev.bval == 0) inc
    else if (not(prev.weak)) prev
    else if (not(inc.weak)) inc
    else prev

  action actM1BuggyFirstWeak = all {
    regHasM2,
    val observed = regLazyEntries.foldl(UNBOUND, (best, imp) =>
      val idx = if (imp.src == 0) curM0Idx else curM1Idx
      val cand = lookupUpstreamExport(idx, 0, imp.dphi, 2)
      buggyCombineFirstWeak(best, cand)
    )
    val expected = curOracle.get(mkKey(0, 2))
    all {
      readerObservedMismatch' = (readerObservedMismatch or (observed != expected)),
      m0WeakSym2' = m0WeakSym2, m1WeakSym2' = m1WeakSym2,
      impOrderReversed' = impOrderReversed, imp1PhaseShift' = imp1PhaseShift,
      hasLocalShadowSym1' = hasLocalShadowSym1, hasUnsupportedForm' = hasUnsupportedForm,
      unboundSyntaxRef' = unboundSyntaxRef, phase' = phase, version' = version,
      published' = published, loadedViaFallback' = loadedViaFallback,
      exportIndexReady' = exportIndexReady, mutatedAfterPublish' = mutatedAfterPublish,
      partialPublished' = partialPublished, m2LocalTable' = m2LocalTable,
      m2LazyEntries' = m2LazyEntries, m2Exports' = m2Exports,
      regHasM2' = regHasM2, regVersion' = regVersion,
      regExportIndexReady' = regExportIndexReady, regLocalTable' = regLocalTable,
      regLazyEntries' = regLazyEntries, regExports' = regExports,
      readerSnapVer' = readerSnapVer, readerSawTorn' = readerSawTorn
    }
  }

  // M2: Buggy resolver checks lazy imports BEFORE localTable (breaks local shadowing).
  action actM2BuggyImportsShadowLocal = all {
    regHasM2,
    val fromLazy = regLazyEntries.foldl(UNBOUND, (best, imp) =>
      val idx = if (imp.src == 0) curM0Idx else curM1Idx
      val cand = lookupUpstreamExport(idx, 0, imp.dphi, 1)
      combineImport(best, cand)
    )
    val observed = if (fromLazy.bval != 0) fromLazy else regLocalTable.get(mkKey(0, 1))
    val expected = curOracle.get(mkKey(0, 1))
    all {
      readerObservedMismatch' = (readerObservedMismatch or (observed != expected)),
      m0WeakSym2' = m0WeakSym2, m1WeakSym2' = m1WeakSym2,
      impOrderReversed' = impOrderReversed, imp1PhaseShift' = imp1PhaseShift,
      hasLocalShadowSym1' = hasLocalShadowSym1, hasUnsupportedForm' = hasUnsupportedForm,
      unboundSyntaxRef' = unboundSyntaxRef, phase' = phase, version' = version,
      published' = published, loadedViaFallback' = loadedViaFallback,
      exportIndexReady' = exportIndexReady, mutatedAfterPublish' = mutatedAfterPublish,
      partialPublished' = partialPublished, m2LocalTable' = m2LocalTable,
      m2LazyEntries' = m2LazyEntries, m2Exports' = m2Exports,
      regHasM2' = regHasM2, regVersion' = regVersion,
      regExportIndexReady' = regExportIndexReady, regLocalTable' = regLocalTable,
      regLazyEntries' = regLazyEntries, regExports' = regExports,
      readerSnapVer' = readerSnapVer, readerSawTorn' = readerSawTorn
    }
  }

  // M3: Buggy single-pass loader evaluates `%#export` BEFORE local `%#define-runtime`.
  action actM3BuggyEagerExportBeforeDef = all {
    phase == "pass1_done",
    val expsBeforeLocals = Map(
      1 -> resolveLazy(EMPTY_TABLE, m2LazyEntries, curM0Idx, curM1Idx, 0, 1),
      2 -> resolveLazy(EMPTY_TABLE, m2LazyEntries, curM0Idx, curM1Idx, 0, 2),
      3 -> resolveLazy(EMPTY_TABLE, m2LazyEntries, curM0Idx, curM1Idx, 0, 3)
    )
    all {
      phase' = "ready_to_publish",
      m2Exports' = expsBeforeLocals,
      exportIndexReady' = true,
      m0WeakSym2' = m0WeakSym2, m1WeakSym2' = m1WeakSym2,
      impOrderReversed' = impOrderReversed, imp1PhaseShift' = imp1PhaseShift,
      hasLocalShadowSym1' = hasLocalShadowSym1, hasUnsupportedForm' = hasUnsupportedForm,
      unboundSyntaxRef' = unboundSyntaxRef, version' = version,
      published' = published, loadedViaFallback' = loadedViaFallback,
      mutatedAfterPublish' = mutatedAfterPublish, partialPublished' = partialPublished,
      m2LocalTable' = m2LocalTable, m2LazyEntries' = m2LazyEntries,
      regHasM2' = regHasM2, regVersion' = regVersion,
      regExportIndexReady' = regExportIndexReady, regLocalTable' = regLocalTable,
      regLazyEntries' = regLazyEntries, regExports' = regExports,
      readerSnapVer' = readerSnapVer, readerSawTorn' = readerSawTorn,
      readerObservedMismatch' = readerObservedMismatch
    }
  }

  // M4: Buggy loader publishes partial context instead of failing closed on unsupported form.
  action actM4BuggyPublishOnUnsupported = all {
    phase == "init",
    (hasUnsupportedForm or unboundSyntaxRef),
    phase' = "published",
    published' = true,
    partialPublished' = true,
    regHasM2' = true,
    regVersion' = version,
    regExportIndexReady' = true,
    m0WeakSym2' = m0WeakSym2, m1WeakSym2' = m1WeakSym2,
    impOrderReversed' = impOrderReversed, imp1PhaseShift' = imp1PhaseShift,
    hasLocalShadowSym1' = hasLocalShadowSym1, hasUnsupportedForm' = hasUnsupportedForm,
    unboundSyntaxRef' = unboundSyntaxRef, version' = version,
    loadedViaFallback' = false, exportIndexReady' = true,
    mutatedAfterPublish' = mutatedAfterPublish, m2LocalTable' = m2LocalTable,
    m2LazyEntries' = m2LazyEntries, m2Exports' = m2Exports,
    regLocalTable' = m2LocalTable, regLazyEntries' = m2LazyEntries,
    regExports' = m2Exports, readerSnapVer' = readerSnapVer,
    readerSawTorn' = readerSawTorn, readerObservedMismatch' = readerObservedMismatch
  }

  // M5: Buggy SMP reader mutates published `localTable` on cache miss (data race).
  action actM5BuggySmpCacheMutation = all {
    regHasM2,
    mutatedAfterPublish' = true,
    m0WeakSym2' = m0WeakSym2, m1WeakSym2' = m1WeakSym2,
    impOrderReversed' = impOrderReversed, imp1PhaseShift' = imp1PhaseShift,
    hasLocalShadowSym1' = hasLocalShadowSym1, hasUnsupportedForm' = hasUnsupportedForm,
    unboundSyntaxRef' = unboundSyntaxRef, phase' = phase, version' = version,
    published' = published, loadedViaFallback' = loadedViaFallback,
    exportIndexReady' = exportIndexReady, partialPublished' = partialPublished,
    m2LocalTable' = m2LocalTable, m2LazyEntries' = m2LazyEntries,
    m2Exports' = m2Exports, regHasM2' = regHasM2, regVersion' = regVersion,
    regExportIndexReady' = regExportIndexReady, regLocalTable' = regLocalTable,
    regLazyEntries' = regLazyEntries, regExports' = regExports,
    readerSnapVer' = readerSnapVer, readerSawTorn' = readerSawTorn,
    readerObservedMismatch' = readerObservedMismatch
  }

  // M6: Buggy loader publishes M2 BEFORE Pass 2 / exportIndex is ready (torn read).
  action actM6BuggyPublishBeforeExportIndex = all {
    phase == "pass1_done",
    phase' = "published",
    published' = true,
    regHasM2' = true,
    regVersion' = version,
    regExportIndexReady' = false,
    regLocalTable' = m2LocalTable,
    regLazyEntries' = m2LazyEntries,
    regExports' = m2Exports,
    m0WeakSym2' = m0WeakSym2, m1WeakSym2' = m1WeakSym2,
    impOrderReversed' = impOrderReversed, imp1PhaseShift' = imp1PhaseShift,
    hasLocalShadowSym1' = hasLocalShadowSym1, hasUnsupportedForm' = hasUnsupportedForm,
    unboundSyntaxRef' = unboundSyntaxRef, version' = version,
    loadedViaFallback' = loadedViaFallback, exportIndexReady' = exportIndexReady,
    mutatedAfterPublish' = mutatedAfterPublish, partialPublished' = partialPublished,
    m2LocalTable' = m2LocalTable, m2LazyEntries' = m2LazyEntries,
    m2Exports' = m2Exports, readerSnapVer' = readerSnapVer,
    readerSawTorn' = readerSawTorn, readerObservedMismatch' = readerObservedMismatch
  }

  action step_m1 = any { step, actM1BuggyFirstWeak }
  action step_m2 = any { step, actM2BuggyImportsShadowLocal }
  action step_m3 = any { step, actM3BuggyEagerExportBeforeDef }
  action step_m4 = any { step, actM4BuggyPublishOnUnsupported }
  action step_m5 = any { step, actM5BuggySmpCacheMutation }
  action step_m6 = any { step, actM6BuggyPublishBeforeExportIndex }
}
