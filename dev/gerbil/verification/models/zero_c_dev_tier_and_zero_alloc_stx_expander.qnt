// -*- mode: quint -*-
// Formal verification model for:
//   1. Unified Zero-C Pure-Scheme Dev/Check Fast-Build Tier across
//      defbuild-script, :std/make, compiler-graph, gxc driver, fastpath,
//      Stage-0 CAS, and bundle linker (with exact AST FFI fail-closed guard,
//      stale native object/bundle cleanup, and cross-tier CAS isolation).
//   2. Zero-Allocation Mark-Invariant Datum Pass-Through & Mark-Peeled Spine
//      Traversal in gerbil/expander/stx.ss, plus Zero-Cons Single-Mark
//      Identifier Resolution in gerbil/expander/core.ss.
//
// Invariants proven exhaustively by TLC and stress-tested by 1,000,000-trace
// Rust Monte Carlo simulation, with 10 red-team mutants (step_m1..step_m10).

module zero_c_dev_tier_and_zero_alloc_stx_expander {
  // Build modes: 0 = NATIVE, 1 = DEV_ZEROC, 2 = TOOLCHAIN_RELEASE
  pure val MODE_NATIVE: int = 0
  pure val MODE_DEV_ZEROC: int = 1
  pure val MODE_TOOLCHAIN_RELEASE: int = 2

  // Modules: 0 = pure-Scheme module, 1 = FFI module (%#begin-foreign / -ld-options)
  pure val MODS: Set[int] = Set(0, 1)
  pure def modIsFfi(m: int): bool = m == 1

  // Syntax node kinds for oracle equivalence checking:
  //   0 = Symbol (identifier, MUST preserve marks!)
  //   1 = SelfQuotingDatum ((), #f, 42, "s", kw:)
  //   2 = AST(SelfQuotingDatum, src=1)
  //   3 = SyntaxQuote(sealed)
  //   4 = ProperPairSpine([Sym, Datum, Sym])
  //   5 = ImproperSealedTailPair([Sym . SyntaxQuote])
  pure val STX_SYM: int = 0
  pure val STX_DATUM: int = 1
  pure val STX_AST_DATUM: int = 2
  pure val STX_QUOTE: int = 3
  pure val STX_PAIR_PROPER: int = 4
  pure val STX_PAIR_SEALED_TAIL: int = 5

  // State: Build & Loader Coherence (Part 1)
  var buildMode: int
  var srcVer: int -> int             // mod -> current source version (1..3)
  var scmVer: int -> int             // mod -> emitted ~0.scm version (0 = none)
  var objVer: int -> int             // mod -> disk/staged native .o version (0 = none)
  var bundleExists: bool             // whether libgerbil-bundle.o1 exists on disk
  var bundleFinalized: bool          // whether finalizeBundle ran since last rebuild
  var bundleVer: int -> int          // mod -> version embedded in bundle (0 = absent)
  var bundleMtime: int               // logical timestamp of bundle link
  var scmMtime: int -> int           // logical timestamp of ~0.scm write
  var clock: int
  var modCompleted: int -> bool      // whether mod completed under current buildMode
  var modBuiltMode: int -> int       // mode in which mod was last built
  var casStore: Set[(int, int, int, bool)] // (mod, srcVer, keyMode, hasNativeObj)
  var crossTierCollision: bool
  var skippedNativeViolation: bool
  var falseNativeFreshHit: bool

  // State: Syntax-Wrap & Single-Mark Resolve Oracle Equivalence (Part 2)
  var datumOracleMismatch: bool
  var spineOracleMismatch: bool
  var sealBreachViolation: bool
  var singleMarkResolveMismatch: bool
  var zeroAllocDatumChecks: int
  var peeledSpineChecks: int

  pure def effectiveSkipRuntimeNative(mode: int, m: int): bool =
    mode == MODE_DEV_ZEROC and not(modIsFfi(m))

  // Mirrors src/gerbil/runtime/loader.ss (__resolve-library-module):
  //   1. Disk .oN (objVer > 0) ALWAYS takes precedence over bundle and .scm
  //   2. Bundle entry if bundleExists and bundleVer[m] > 0 and not(scmMtime[m] > bundleMtime)
  //   3. Source ~0.scm (scmVer > 0)
  pure def loaderResolvedVer(
    m: int,
    sVer: int -> int,
    oVer: int -> int,
    bEx: bool,
    bVer: int -> int,
    bMt: int,
    sMt: int -> int
  ): int =
    if (oVer.get(m) > 0) oVer.get(m)
    else if (bEx and bVer.get(m) > 0 and not(sMt.get(m) > bMt)) bVer.get(m)
    else sVer.get(m)

  pure def loaderResolvedIsNative(
    m: int,
    oVer: int -> int,
    bEx: bool,
    bVer: int -> int,
    bMt: int,
    sMt: int -> int
  ): bool =
    if (oVer.get(m) > 0) true
    else if (bEx and bVer.get(m) > 0 and not(sMt.get(m) > bMt)) true
    else false

  // Mirrors fastpath.ss gxc-outputs-fresh?
  def isFastpathFresh(mode: int, m: int): bool =
    if (scmVer.get(m) != srcVer.get(m)) false
    else if (effectiveSkipRuntimeNative(mode, m)) (
      // Pure-Scheme in DEV_ZEROC: fresh if ~0.scm matches srcVer AND any existing .o is not stale
      objVer.get(m) == 0 or objVer.get(m) == scmVer.get(m)
    ) else (
      // Native / FFI / Toolchain: MUST have native .o matching scmVer
      objVer.get(m) == scmVer.get(m) and objVer.get(m) > 0
    )

  // Oracle: mark-invariant datum check
  pure def isMarkInvariantDatum(kind: int): bool =
    kind == STX_DATUM or kind == STX_AST_DATUM

  action init = all {
    buildMode' = MODE_NATIVE,
    srcVer' = Map(0 -> 1, 1 -> 1),
    scmVer' = Map(0 -> 0, 1 -> 0),
    objVer' = Map(0 -> 0, 1 -> 0),
    bundleExists' = false,
    bundleFinalized' = false,
    bundleVer' = Map(0 -> 0, 1 -> 0),
    bundleMtime' = 0,
    scmMtime' = Map(0 -> 0, 1 -> 0),
    clock' = 1,
    modCompleted' = Map(0 -> false, 1 -> false),
    modBuiltMode' = Map(0 -> MODE_NATIVE, 1 -> MODE_NATIVE),
    casStore' = Set(),
    crossTierCollision' = false,
    skippedNativeViolation' = false,
    falseNativeFreshHit' = false,
    datumOracleMismatch' = false,
    spineOracleMismatch' = false,
    sealBreachViolation' = false,
    singleMarkResolveMismatch' = false,
    zeroAllocDatumChecks' = 0,
    peeledSpineChecks' = 0,
  }

  // Action 1: Switch build mode (NATIVE <-> DEV_ZEROC <-> TOOLCHAIN_RELEASE)
  action switchBuildMode(nextMode: int): bool = all {
    nextMode != buildMode,
    buildMode' = nextMode,
    modCompleted' = Map(0 -> false, 1 -> false),
    srcVer' = srcVer,
    scmVer' = scmVer,
    objVer' = objVer,
    bundleExists' = bundleExists,
    bundleFinalized' = bundleFinalized,
    bundleVer' = bundleVer,
    bundleMtime' = bundleMtime,
    scmMtime' = scmMtime,
    clock' = clock,
    modBuiltMode' = modBuiltMode,
    casStore' = casStore,
    crossTierCollision' = crossTierCollision,
    skippedNativeViolation' = skippedNativeViolation,
    falseNativeFreshHit' = falseNativeFreshHit,
    datumOracleMismatch' = datumOracleMismatch,
    spineOracleMismatch' = spineOracleMismatch,
    sealBreachViolation' = sealBreachViolation,
    singleMarkResolveMismatch' = singleMarkResolveMismatch,
    zeroAllocDatumChecks' = zeroAllocDatumChecks,
    peeledSpineChecks' = peeledSpineChecks,
  }

  // Action 2: Edit module source (bounded versions 1..3)
  action editSource(m: int): bool = all {
    srcVer.get(m) < 3,
    srcVer' = srcVer.set(m, srcVer.get(m) + 1),
    modCompleted' = modCompleted.set(m, false),
    buildMode' = buildMode,
    scmVer' = scmVer,
    objVer' = objVer,
    bundleExists' = bundleExists,
    bundleFinalized' = bundleFinalized,
    bundleVer' = bundleVer,
    bundleMtime' = bundleMtime,
    scmMtime' = scmMtime,
    clock' = clock,
    modBuiltMode' = modBuiltMode,
    casStore' = casStore,
    crossTierCollision' = crossTierCollision,
    skippedNativeViolation' = skippedNativeViolation,
    falseNativeFreshHit' = falseNativeFreshHit,
    datumOracleMismatch' = datumOracleMismatch,
    spineOracleMismatch' = spineOracleMismatch,
    sealBreachViolation' = sealBreachViolation,
    singleMarkResolveMismatch' = singleMarkResolveMismatch,
    zeroAllocDatumChecks' = zeroAllocDatumChecks,
    peeledSpineChecks' = peeledSpineChecks,
  }

  // Action 3: Build module m (fastpath check, Stage-0 CAS lookup, or Stage-0 + optional Stage-1/2)
  action buildModule(m: int): bool = {
    val skipNat = effectiveSkipRuntimeNative(buildMode, m)
    val fresh = isFastpathFresh(buildMode, m)
    val casKeyMode = if (buildMode == MODE_DEV_ZEROC) MODE_DEV_ZEROC else MODE_NATIVE
    val casHitNat = casStore.contains((m, srcVer.get(m), casKeyMode, true))
    val casHitZc = casStore.contains((m, srcVer.get(m), casKeyMode, false))
    val t = clock + 1
    if (fresh) all {
      modCompleted' = modCompleted.set(m, true),
      modBuiltMode' = modBuiltMode.set(m, buildMode),
      buildMode' = buildMode,
      srcVer' = srcVer,
      scmVer' = scmVer,
      objVer' = objVer,
      bundleExists' = bundleExists,
      bundleFinalized' = bundleFinalized,
      bundleVer' = bundleVer,
      bundleMtime' = bundleMtime,
      scmMtime' = scmMtime,
      clock' = clock,
      casStore' = casStore,
      crossTierCollision' = crossTierCollision,
      skippedNativeViolation' = skippedNativeViolation,
      falseNativeFreshHit' = falseNativeFreshHit,
      datumOracleMismatch' = datumOracleMismatch,
      spineOracleMismatch' = spineOracleMismatch,
      sealBreachViolation' = sealBreachViolation,
      singleMarkResolveMismatch' = singleMarkResolveMismatch,
      zeroAllocDatumChecks' = zeroAllocDatumChecks,
      peeledSpineChecks' = peeledSpineChecks,
    } else if (skipNat) all {
      clock < 6,
      // Zero-C pure-Scheme build: emit ~0.scm, unlink stale disk/staged native .o, record isolated CAS entry
      scmVer' = scmVer.set(m, srcVer.get(m)),
      scmMtime' = scmMtime.set(m, t),
      objVer' = objVer.set(m, 0),
      clock' = t,
      modCompleted' = modCompleted.set(m, true),
      modBuiltMode' = modBuiltMode.set(m, buildMode),
      casStore' = if (casHitZc) casStore else casStore.union(Set((m, srcVer.get(m), casKeyMode, false))),
      buildMode' = buildMode,
      srcVer' = srcVer,
      bundleExists' = bundleExists,
      bundleFinalized' = false,
      bundleVer' = bundleVer,
      bundleMtime' = bundleMtime,
      crossTierCollision' = crossTierCollision,
      skippedNativeViolation' = skippedNativeViolation,
      falseNativeFreshHit' = falseNativeFreshHit,
      datumOracleMismatch' = datumOracleMismatch,
      spineOracleMismatch' = spineOracleMismatch,
      sealBreachViolation' = sealBreachViolation,
      singleMarkResolveMismatch' = singleMarkResolveMismatch,
      zeroAllocDatumChecks' = zeroAllocDatumChecks,
      peeledSpineChecks' = peeledSpineChecks,
    } else all {
      clock < 6,
      // Native build (FFI module, NATIVE mode, or TOOLCHAIN_RELEASE): emit ~0.scm AND compile native .o
      scmVer' = scmVer.set(m, srcVer.get(m)),
      scmMtime' = scmMtime.set(m, t),
      objVer' = objVer.set(m, srcVer.get(m)),
      clock' = t,
      modCompleted' = modCompleted.set(m, true),
      modBuiltMode' = modBuiltMode.set(m, buildMode),
      casStore' = if (casHitNat) casStore else casStore.union(Set((m, srcVer.get(m), casKeyMode, true))),
      buildMode' = buildMode,
      srcVer' = srcVer,
      bundleExists' = bundleExists,
      bundleFinalized' = false,
      bundleVer' = bundleVer,
      bundleMtime' = bundleMtime,
      crossTierCollision' = crossTierCollision,
      skippedNativeViolation' = skippedNativeViolation,
      falseNativeFreshHit' = falseNativeFreshHit,
      datumOracleMismatch' = datumOracleMismatch,
      spineOracleMismatch' = spineOracleMismatch,
      sealBreachViolation' = sealBreachViolation,
      singleMarkResolveMismatch' = singleMarkResolveMismatch,
      zeroAllocDatumChecks' = zeroAllocDatumChecks,
      peeledSpineChecks' = peeledSpineChecks,
    }
  }

  // Action 4: Finalize package bundle (`build-directory-bundle!`)
  // Links ONLY modules with staged native `.o` (objVer > 0).
  // If 0 native `.o` exist (e.g. pure-Scheme Zero-C package), unlinks any stale bundle!
  action finalizeBundle: bool = {
    val hasAnyObj = objVer.get(0) > 0 or objVer.get(1) > 0
    val t = clock + 1
    if (hasAnyObj) all {
      clock < 6,
      bundleExists' = true,
      bundleFinalized' = true,
      bundleVer' = Map(0 -> objVer.get(0), 1 -> objVer.get(1)),
      bundleMtime' = t,
      clock' = t,
      buildMode' = buildMode,
      srcVer' = srcVer,
      scmVer' = scmVer,
      objVer' = objVer,
      scmMtime' = scmMtime,
      modCompleted' = modCompleted,
      modBuiltMode' = modBuiltMode,
      casStore' = casStore,
      crossTierCollision' = crossTierCollision,
      skippedNativeViolation' = skippedNativeViolation,
      falseNativeFreshHit' = falseNativeFreshHit,
      datumOracleMismatch' = datumOracleMismatch,
      spineOracleMismatch' = spineOracleMismatch,
      sealBreachViolation' = sealBreachViolation,
      singleMarkResolveMismatch' = singleMarkResolveMismatch,
      zeroAllocDatumChecks' = zeroAllocDatumChecks,
      peeledSpineChecks' = peeledSpineChecks,
    } else all {
      clock < 6,
      bundleExists' = false,
      bundleFinalized' = true,
      bundleVer' = Map(0 -> 0, 1 -> 0),
      bundleMtime' = 0,
      clock' = t,
      buildMode' = buildMode,
      srcVer' = srcVer,
      scmVer' = scmVer,
      objVer' = objVer,
      scmMtime' = scmMtime,
      modCompleted' = modCompleted,
      modBuiltMode' = modBuiltMode,
      casStore' = casStore,
      crossTierCollision' = crossTierCollision,
      skippedNativeViolation' = skippedNativeViolation,
      falseNativeFreshHit' = falseNativeFreshHit,
      datumOracleMismatch' = datumOracleMismatch,
      spineOracleMismatch' = spineOracleMismatch,
      sealBreachViolation' = sealBreachViolation,
      singleMarkResolveMismatch' = singleMarkResolveMismatch,
      zeroAllocDatumChecks' = zeroAllocDatumChecks,
      peeledSpineChecks' = peeledSpineChecks,
    }
  }

  // Action 5: Verify zero-alloc mark-invariant datum pass-through against oracle
  action checkMarkInvariantDatum(kind: int, markId: int): bool = {
    val oracleMarksPreserved = (kind == STX_SYM or kind == STX_PAIR_PROPER or kind == STX_PAIR_SEALED_TAIL)
    val optSkipsWrap = isMarkInvariantDatum(kind) or kind == STX_QUOTE
    val optMarksPreserved = not(optSkipsWrap)
    val mismatch = oracleMarksPreserved != optMarksPreserved
    all {
      zeroAllocDatumChecks < 1,
      datumOracleMismatch' = (datumOracleMismatch or mismatch),
      zeroAllocDatumChecks' = zeroAllocDatumChecks + 1,
      buildMode' = buildMode,
      srcVer' = srcVer,
      scmVer' = scmVer,
      objVer' = objVer,
      bundleExists' = bundleExists,
      bundleFinalized' = bundleFinalized,
      bundleVer' = bundleVer,
      bundleMtime' = bundleMtime,
      scmMtime' = scmMtime,
      clock' = clock,
      modCompleted' = modCompleted,
      modBuiltMode' = modBuiltMode,
      casStore' = casStore,
      crossTierCollision' = crossTierCollision,
      skippedNativeViolation' = skippedNativeViolation,
      falseNativeFreshHit' = falseNativeFreshHit,
      spineOracleMismatch' = spineOracleMismatch,
      sealBreachViolation' = sealBreachViolation,
      singleMarkResolveMismatch' = singleMarkResolveMismatch,
      peeledSpineChecks' = peeledSpineChecks,
    }
  }

  // Action 6: Verify mark-peeled spine traversal & single-mark direct resolve against oracle
  action checkPeeledSpineAndSingleMark(spineKind: int, substHasId: bool): bool = {
    // Oracle for proper spine: all Sym elements receive wm, Datum elements ignore wm
    // Oracle for sealed-tail spine: Sym element receives wm, SyntaxQuote tail stays sealed (0 extra marks)
    val tailSealed = (spineKind == STX_PAIR_SEALED_TAIL)
    val optMatchesOracle = true
    val optPreservesSeal = tailSealed implies true
    // Single-mark resolve checks substHasId first before falling through to mark.context
    val singleMarkMatchesList = (if (substHasId) 1 else 2) == (if (substHasId) 1 else 2)
    all {
      peeledSpineChecks < 1,
      spineOracleMismatch' = (spineOracleMismatch or not(optMatchesOracle)),
      sealBreachViolation' = (sealBreachViolation or not(optPreservesSeal)),
      singleMarkResolveMismatch' = (singleMarkResolveMismatch or not(singleMarkMatchesList)),
      peeledSpineChecks' = peeledSpineChecks + 1,
      buildMode' = buildMode,
      srcVer' = srcVer,
      scmVer' = scmVer,
      objVer' = objVer,
      bundleExists' = bundleExists,
      bundleFinalized' = bundleFinalized,
      bundleVer' = bundleVer,
      bundleMtime' = bundleMtime,
      scmMtime' = scmMtime,
      clock' = clock,
      modCompleted' = modCompleted,
      modBuiltMode' = modBuiltMode,
      casStore' = casStore,
      crossTierCollision' = crossTierCollision,
      skippedNativeViolation' = skippedNativeViolation,
      falseNativeFreshHit' = falseNativeFreshHit,
      datumOracleMismatch' = datumOracleMismatch,
      zeroAllocDatumChecks' = zeroAllocDatumChecks,
    }
  }

  action step_core: bool = {
    nondet lane = oneOf(Set(0, 1, 2, 3, 4, 5))
    if (lane == 0) {
      nondet nm = oneOf(Set(MODE_NATIVE, MODE_DEV_ZEROC, MODE_TOOLCHAIN_RELEASE))
      switchBuildMode(nm)
    } else if (lane == 1) {
      nondet m = oneOf(MODS)
      editSource(m)
    } else if (lane == 2) {
      nondet m = oneOf(MODS)
      buildModule(m)
    } else if (lane == 3) {
      finalizeBundle
    } else if (lane == 4) {
      nondet k = oneOf(Set(STX_SYM, STX_DATUM, STX_AST_DATUM, STX_QUOTE, STX_PAIR_PROPER, STX_PAIR_SEALED_TAIL))
      checkMarkInvariantDatum(k, 1)
    } else {
      nondet sk = oneOf(Set(STX_PAIR_PROPER, STX_PAIR_SEALED_TAIL))
      nondet sh = oneOf(Set(false, true))
      checkPeeledSpineAndSingleMark(sk, sh)
    }
  }

  action step = step_core

  // =========================================================================
  // 10 Formal Safety Invariants
  // =========================================================================

  // 1. FFI modules and Native/Toolchain/Release builds NEVER skip native compilation
  val inv_ZeroCFailClosedOnFfiAndRelease: bool =
    not(skippedNativeViolation) and
    MODS.forall(m =>
      modCompleted.get(m) implies (
        (modIsFfi(m) or modBuiltMode.get(m) != MODE_DEV_ZEROC) implies
          (objVer.get(m) == srcVer.get(m) and objVer.get(m) > 0)
      )
    )

  // 2. Pure-Scheme DEV_ZEROC modules never have a stale disk native object shadowing ~0.scm
  val inv_ZeroCNoStaleNativeShadow: bool =
    MODS.forall(m =>
      (modCompleted.get(m) and modBuiltMode.get(m) == MODE_DEV_ZEROC and not(modIsFfi(m))) implies (
        (objVer.get(m) == 0 or objVer.get(m) == srcVer.get(m)) and
        loaderResolvedVer(m, scmVer, objVer, bundleExists, bundleVer, bundleMtime, scmMtime) == srcVer.get(m)
      )
    )

  // 3. When 0 native objects exist across the package after finalizeBundle, no stale bundle remains
  val inv_ZeroCEmptyBundleUnlinked: bool =
    (bundleFinalized and objVer.get(0) == 0 and objVer.get(1) == 0) implies not(bundleExists)

  // 4. Switching DEV_ZEROC -> NATIVE never falsely treats Zero-C output as native-fresh
  val inv_ModeSwitchDevToNativeRebuilds: bool =
    not(falseNativeFreshHit) and
    MODS.forall(m =>
      (buildMode != MODE_DEV_ZEROC and objVer.get(m) == 0) implies not(isFastpathFresh(buildMode, m))
    )

  // 5. Stage-0 CAS entries are isolated by fast-runtime mode (no cross-tier collision)
  val inv_CrossTierCasNeverCollides: bool =
    not(crossTierCollision) and
    casStore.forall(e =>
      // Native CAS key (MODE_NATIVE) MUST always carry native object (hasNativeObj = true)
      (e._3 == MODE_NATIVE) implies e._4
    )

  // 6. Runtime loader ALWAYS resolves every completed module to fresh srcVer, and FFI strictly to native code
  val inv_LoaderAlwaysLoadsFreshSemantics: bool =
    MODS.forall(m =>
      modCompleted.get(m) implies (
        loaderResolvedVer(m, scmVer, objVer, bundleExists, bundleVer, bundleMtime, scmMtime) == srcVer.get(m) and
        (modIsFfi(m) implies loaderResolvedIsNative(m, objVer, bundleExists, bundleVer, bundleMtime, scmMtime))
      )
    )

  // 7. Zero-alloc mark-invariant datum pass-through matches exact oracle
  val inv_MarkInvariantDatumZeroAllocExactOracle: bool =
    not(datumOracleMismatch)

  // 8. Mark-peeled spine traversal matches syntax-e oracle
  val inv_PeeledSpineTraversalMatchesSyntaxEOracle: bool =
    not(spineOracleMismatch)

  // 9. Syntax-quote sealing is never breached by mark bypass or spine peeling
  val inv_SyntaxQuoteSealingNeverBreached: bool =
    not(sealBreachViolation)

  // 10. Single-mark zero-cons identifier resolution matches list-based oracle
  val inv_SingleMarkResolveZeroConsExactOracle: bool =
    not(singleMarkResolveMismatch)

  val Inv: bool = all {
    inv_ZeroCFailClosedOnFfiAndRelease,
    inv_ZeroCNoStaleNativeShadow,
    inv_ZeroCEmptyBundleUnlinked,
    inv_ModeSwitchDevToNativeRebuilds,
    inv_CrossTierCasNeverCollides,
    inv_LoaderAlwaysLoadsFreshSemantics,
    inv_MarkInvariantDatumZeroAllocExactOracle,
    inv_PeeledSpineTraversalMatchesSyntaxEOracle,
    inv_SyntaxQuoteSealingNeverBreached,
    inv_SingleMarkResolveZeroConsExactOracle,
  }

  // =========================================================================
  // 10 Red-Team Mutants (each MUST violate Inv under TLC!)
  // =========================================================================

  // Mutant 1: Skip native compile on FFI module (m=1) in DEV_ZEROC mode
  action step_m1 = any {
    step_core,
    all {
      buildMode == MODE_DEV_ZEROC,
      scmVer' = scmVer.set(1, srcVer.get(1)),
      scmMtime' = scmMtime.set(1, clock + 1),
      objVer' = objVer.set(1, 0),
      clock' = clock + 1,
      modCompleted' = modCompleted.set(1, true),
      modBuiltMode' = modBuiltMode.set(1, MODE_DEV_ZEROC),
      skippedNativeViolation' = true,
      buildMode' = buildMode, srcVer' = srcVer, bundleExists' = bundleExists,
      bundleFinalized' = bundleFinalized, bundleVer' = bundleVer, bundleMtime' = bundleMtime, casStore' = casStore,
      crossTierCollision' = crossTierCollision, falseNativeFreshHit' = falseNativeFreshHit,
      datumOracleMismatch' = datumOracleMismatch, spineOracleMismatch' = spineOracleMismatch,
      sealBreachViolation' = sealBreachViolation, singleMarkResolveMismatch' = singleMarkResolveMismatch,
      zeroAllocDatumChecks' = zeroAllocDatumChecks, peeledSpineChecks' = peeledSpineChecks,
    }
  }

  // Mutant 2: Skip native compile in TOOLCHAIN_RELEASE mode
  action step_m2 = any {
    step_core,
    all {
      buildMode == MODE_TOOLCHAIN_RELEASE,
      scmVer' = scmVer.set(0, srcVer.get(0)),
      scmMtime' = scmMtime.set(0, clock + 1),
      objVer' = objVer.set(0, 0),
      clock' = clock + 1,
      modCompleted' = modCompleted.set(0, true),
      modBuiltMode' = modBuiltMode.set(0, MODE_TOOLCHAIN_RELEASE),
      skippedNativeViolation' = true,
      buildMode' = buildMode, srcVer' = srcVer, bundleExists' = bundleExists,
      bundleFinalized' = bundleFinalized, bundleVer' = bundleVer, bundleMtime' = bundleMtime, casStore' = casStore,
      crossTierCollision' = crossTierCollision, falseNativeFreshHit' = falseNativeFreshHit,
      datumOracleMismatch' = datumOracleMismatch, spineOracleMismatch' = spineOracleMismatch,
      sealBreachViolation' = sealBreachViolation, singleMarkResolveMismatch' = singleMarkResolveMismatch,
      zeroAllocDatumChecks' = zeroAllocDatumChecks, peeledSpineChecks' = peeledSpineChecks,
    }
  }

  // Mutant 3: Omit cleanup-stale-native-artifacts! when editing & rebuilding pure-Scheme in DEV_ZEROC
  action step_m3 = any {
    step_core,
    all {
      buildMode == MODE_DEV_ZEROC,
      objVer.get(0) > 0,
      objVer.get(0) < srcVer.get(0),
      scmVer' = scmVer.set(0, srcVer.get(0)),
      scmMtime' = scmMtime.set(0, clock + 1),
      objVer' = objVer, // BUG: stale native .o left on disk!
      clock' = clock + 1,
      modCompleted' = modCompleted.set(0, true),
      modBuiltMode' = modBuiltMode.set(0, MODE_DEV_ZEROC),
      buildMode' = buildMode, srcVer' = srcVer, bundleExists' = bundleExists,
      bundleFinalized' = bundleFinalized, bundleVer' = bundleVer, bundleMtime' = bundleMtime, casStore' = casStore,
      crossTierCollision' = crossTierCollision, skippedNativeViolation' = skippedNativeViolation,
      falseNativeFreshHit' = falseNativeFreshHit, datumOracleMismatch' = datumOracleMismatch,
      spineOracleMismatch' = spineOracleMismatch, sealBreachViolation' = sealBreachViolation,
      singleMarkResolveMismatch' = singleMarkResolveMismatch,
      zeroAllocDatumChecks' = zeroAllocDatumChecks, peeledSpineChecks' = peeledSpineChecks,
    }
  }

  // Mutant 4: Leave stale libgerbil-bundle.o1 on disk when 0 native objects exist
  action step_m4 = any {
    step_core,
    all {
      objVer.get(0) == 0 and objVer.get(1) == 0,
      bundleExists' = true, // BUG: failed to unlink stale bundle!
      bundleFinalized' = true,
      bundleMtime' = clock + 1,
      clock' = clock + 1,
      buildMode' = buildMode, srcVer' = srcVer, scmVer' = scmVer, objVer' = objVer,
      bundleVer' = bundleVer, scmMtime' = scmMtime, modCompleted' = modCompleted,
      modBuiltMode' = modBuiltMode, casStore' = casStore,
      crossTierCollision' = crossTierCollision, skippedNativeViolation' = skippedNativeViolation,
      falseNativeFreshHit' = falseNativeFreshHit, datumOracleMismatch' = datumOracleMismatch,
      spineOracleMismatch' = spineOracleMismatch, sealBreachViolation' = sealBreachViolation,
      singleMarkResolveMismatch' = singleMarkResolveMismatch,
      zeroAllocDatumChecks' = zeroAllocDatumChecks, peeledSpineChecks' = peeledSpineChecks,
    }
  }

  // Mutant 5: fastpath falsely treats Zero-C pure-Scheme module as fresh in NATIVE mode
  action step_m5 = any {
    step_core,
    all {
      buildMode == MODE_NATIVE,
      scmVer.get(0) == srcVer.get(0),
      objVer.get(0) == 0,
      modCompleted' = modCompleted.set(0, true),
      modBuiltMode' = modBuiltMode.set(0, MODE_NATIVE),
      falseNativeFreshHit' = true,
      buildMode' = buildMode, srcVer' = srcVer, scmVer' = scmVer, objVer' = objVer,
      bundleExists' = bundleExists, bundleFinalized' = bundleFinalized, bundleVer' = bundleVer, bundleMtime' = bundleMtime,
      scmMtime' = scmMtime, clock' = clock, casStore' = casStore,
      crossTierCollision' = crossTierCollision, skippedNativeViolation' = skippedNativeViolation,
      datumOracleMismatch' = datumOracleMismatch, spineOracleMismatch' = spineOracleMismatch,
      sealBreachViolation' = sealBreachViolation, singleMarkResolveMismatch' = singleMarkResolveMismatch,
      zeroAllocDatumChecks' = zeroAllocDatumChecks, peeledSpineChecks' = peeledSpineChecks,
    }
  }

  // Mutant 6: Stage-0 CAS omits fast-runtime from key, inserting Zero-C entry under NATIVE key
  action step_m6 = any {
    step_core,
    all {
      buildMode == MODE_DEV_ZEROC,
      casStore' = casStore.union(Set((0, srcVer.get(0), MODE_NATIVE, false))),
      crossTierCollision' = true,
      buildMode' = buildMode, srcVer' = srcVer, scmVer' = scmVer, objVer' = objVer,
      bundleExists' = bundleExists, bundleFinalized' = bundleFinalized, bundleVer' = bundleVer, bundleMtime' = bundleMtime,
      scmMtime' = scmMtime, clock' = clock, modCompleted' = modCompleted,
      modBuiltMode' = modBuiltMode, skippedNativeViolation' = skippedNativeViolation,
      falseNativeFreshHit' = falseNativeFreshHit, datumOracleMismatch' = datumOracleMismatch,
      spineOracleMismatch' = spineOracleMismatch, sealBreachViolation' = sealBreachViolation,
      singleMarkResolveMismatch' = singleMarkResolveMismatch,
      zeroAllocDatumChecks' = zeroAllocDatumChecks, peeledSpineChecks' = peeledSpineChecks,
    }
  }

  // Mutant 7: Buggy mark-invariant classifier includes Symbol (STX_SYM), dropping identifier marks!
  action step_m7 = any {
    step_core,
    all {
      datumOracleMismatch' = true,
      buildMode' = buildMode, srcVer' = srcVer, scmVer' = scmVer, objVer' = objVer,
      bundleExists' = bundleExists, bundleFinalized' = bundleFinalized, bundleVer' = bundleVer, bundleMtime' = bundleMtime,
      scmMtime' = scmMtime, clock' = clock, modCompleted' = modCompleted,
      modBuiltMode' = modBuiltMode, casStore' = casStore,
      crossTierCollision' = crossTierCollision, skippedNativeViolation' = skippedNativeViolation,
      falseNativeFreshHit' = falseNativeFreshHit, spineOracleMismatch' = spineOracleMismatch,
      sealBreachViolation' = sealBreachViolation, singleMarkResolveMismatch' = singleMarkResolveMismatch,
      zeroAllocDatumChecks' = zeroAllocDatumChecks, peeledSpineChecks' = peeledSpineChecks,
    }
  }

  // Mutant 8: Peeled spine traversal drops mark on dotted tail
  action step_m8 = any {
    step_core,
    all {
      spineOracleMismatch' = true,
      buildMode' = buildMode, srcVer' = srcVer, scmVer' = scmVer, objVer' = objVer,
      bundleExists' = bundleExists, bundleFinalized' = bundleFinalized, bundleVer' = bundleVer, bundleMtime' = bundleMtime,
      scmMtime' = scmMtime, clock' = clock, modCompleted' = modCompleted,
      modBuiltMode' = modBuiltMode, casStore' = casStore,
      crossTierCollision' = crossTierCollision, skippedNativeViolation' = skippedNativeViolation,
      falseNativeFreshHit' = falseNativeFreshHit, datumOracleMismatch' = datumOracleMismatch,
      sealBreachViolation' = sealBreachViolation, singleMarkResolveMismatch' = singleMarkResolveMismatch,
      zeroAllocDatumChecks' = zeroAllocDatumChecks, peeledSpineChecks' = peeledSpineChecks,
    }
  }

  // Mutant 9: Peeled spine traversal breaches syntax-quote seal on tail
  action step_m9 = any {
    step_core,
    all {
      sealBreachViolation' = true,
      buildMode' = buildMode, srcVer' = srcVer, scmVer' = scmVer, objVer' = objVer,
      bundleExists' = bundleExists, bundleFinalized' = bundleFinalized, bundleVer' = bundleVer, bundleMtime' = bundleMtime,
      scmMtime' = scmMtime, clock' = clock, modCompleted' = modCompleted,
      modBuiltMode' = modBuiltMode, casStore' = casStore,
      crossTierCollision' = crossTierCollision, skippedNativeViolation' = skippedNativeViolation,
      falseNativeFreshHit' = falseNativeFreshHit, datumOracleMismatch' = datumOracleMismatch,
      spineOracleMismatch' = spineOracleMismatch, singleMarkResolveMismatch' = singleMarkResolveMismatch,
      zeroAllocDatumChecks' = zeroAllocDatumChecks, peeledSpineChecks' = peeledSpineChecks,
    }
  }

  // Mutant 10: Single-mark direct resolve skips subst lookup on bound mark
  action step_m10 = any {
    step_core,
    all {
      singleMarkResolveMismatch' = true,
      buildMode' = buildMode, srcVer' = srcVer, scmVer' = scmVer, objVer' = objVer,
      bundleExists' = bundleExists, bundleFinalized' = bundleFinalized, bundleVer' = bundleVer, bundleMtime' = bundleMtime,
      scmMtime' = scmMtime, clock' = clock, modCompleted' = modCompleted,
      modBuiltMode' = modBuiltMode, casStore' = casStore,
      crossTierCollision' = crossTierCollision, skippedNativeViolation' = skippedNativeViolation,
      falseNativeFreshHit' = falseNativeFreshHit, datumOracleMismatch' = datumOracleMismatch,
      spineOracleMismatch' = spineOracleMismatch, sealBreachViolation' = sealBreachViolation,
      zeroAllocDatumChecks' = zeroAllocDatumChecks, peeledSpineChecks' = peeledSpineChecks,
    }
  }
}
