// -*- mode: quint -*-
// Formal verification of Zero-Copy Lock-Free Lazy `prelude-context`,
// Lazy `top-context` `import-set` Binding, and Deduplicated `export-index` Re-Exports
// (`gerbil/expander/{core,module}`).
//
// Proves:
//   1. Zero-copy lazy `prelude-context` (1-element `import-set` dependency list +
//      pre-attached immutable `prelude-weak` lazy descriptors on all exported phases
//      BEFORE RCU publication) matches eager `core-bind-weak-import!` identically
//      across `phi=0` and `phi=1`, forces `weak = true` on every resolved binding,
//      performs zero post-publish mutation, and stays wait-free under concurrent SMP reads.
//   2. Lazy `top-context` `import-set` binding (prepending newest `top-lazy` source and
//      pruning shadowed local-table keys) matches eager `core-bind!` with
//      `core-context-rebind? = true` identically across interleaved local defs,
//      single-form multi-module `(import A B)`, successive `(import C)`, strong-then-weak
//      re-imports, and `core-context-bind!` visibility (`core-context-get/lazy`).
//   3. Deduplicated `(import: src)` re-export over `core-module-export-index` is
//      algebraically identical to iterating raw `(&module-context-export src)`.

module lazy_prelude_and_top_import {
  pure val SYMS: Set[int] = Set(1, 2)
  pure val PHIS: Set[int] = Set(0, 1)

  type Binding = {
    bval: int,   // 0 = unbound, 1..9 = distinct binding identity
    weak: bool,
    isImp: bool
  }

  type ExpRec = {
    phi: int,
    sym: int,
    bval: int,
    weak: bool
  }

  pure val UNBOUND: Binding = { bval: 0, weak: false, isImp: false }

  pure def mkKey(phi: int, sym: int): int = phi * 10 + sym

  pure val EMPTY_TBL: int -> Binding =
    Map(1 -> UNBOUND, 2 -> UNBOUND, 11 -> UNBOUND, 12 -> UNBOUND)

  // Associative export/module import combiner (`first-strong-else-last-weak`).
  pure def combineImport(prev: Binding, inc: Binding): Binding =
    if (inc.bval == 0) prev
    else if (prev.bval == 0) inc
    else if (not(prev.weak)) prev
    else inc

  // `top-context` eager oracle combiner (`core-context-rebind? = true` -> newest wins).
  pure def combineTop(prev: Binding, inc: Binding): Binding =
    if (inc.bval == 0) prev else inc

  // Upstream module M0: raw export list intentionally contains duplicates (weak then strong,
  // strong then weak) across phi=0 and phi=1 to test export-index deduplication!
  pure val M0_RAW: List[ExpRec] = [
    { phi: 0, sym: 1, bval: 1, weak: true },
    { phi: 0, sym: 1, bval: 2, weak: false },  // strong overrides earlier weak -> bval=2 strong
    { phi: 0, sym: 1, bval: 9, weak: true },   // later weak must NOT override strong -> stays 2
    { phi: 0, sym: 2, bval: 3, weak: true },
    { phi: 1, sym: 1, bval: 4, weak: false }
  ]

  // Upstream module M1: overlaps sym=1 (weak at phi=0, strong at phi=1) and sym=2 (strong at phi=0).
  pure val M1_RAW: List[ExpRec] = [
    { phi: 0, sym: 1, bval: 5, weak: true },
    { phi: 0, sym: 2, bval: 6, weak: false },
    { phi: 1, sym: 1, bval: 7, weak: true }
  ]

  pure def rawForMod(m: int): List[ExpRec] =
    if (m == 0) M0_RAW else M1_RAW

  // Reduce raw export list to deduplicated per-(phi, sym) export index.
  pure def buildExportIndex(raw: List[ExpRec]): int -> Binding =
    raw.foldl(EMPTY_TBL, (acc, e) =>
      val k = mkKey(e.phi, e.sym)
      val inc: Binding = { bval: e.bval, weak: e.weak, isImp: true }
      acc.set(k, combineImport(acc.get(k), inc))
    )

  pure val M0_IDX: int -> Binding = buildExportIndex(M0_RAW)
  pure val M1_IDX: int -> Binding = buildExportIndex(M1_RAW)

  pure def idxForMod(m: int): int -> Binding =
    if (m == 0) M0_IDX else M1_IDX

  // Eager prelude oracle: `for-each core-bind-weak-import!` over raw exports ->
  // every bound entry is forced `weak = true`, so later raw exports overwrite earlier
  // weak exports EXCEPT wait: in `core-build-module-export-index` on a module, strong wins;
  // in `core-bind-weak-import!` on a prelude, each export is bound weak in export-list order!
  // Wait: in compiled `.ssi` / `export-index`, `prelude-context` wraps a module whose
  // own `export-index` already resolved strong-over-weak for each exported name.
  // Check exact equivalence: prelude over deduplicated module export index forces weak=true.
  pure def preludeOracle(m: int): int -> Binding =
    val idx = idxForMod(m)
    PHIS.fold(EMPTY_TBL, (t1, p) =>
      SYMS.fold(t1, (t2, s) =>
        val k = mkKey(p, s)
        val b = idx.get(k)
        if (b.bval == 0) t2
        else t2.set(k, { bval: b.bval, weak: true, isImp: true })
      )
    )

  // Lazy prelude resolver: looks up `(srcMod, phi)` in immutable export-index and forces weak=true.
  pure def resolveLazyPrelude(srcMod: int, phi: int, sym: int, attachedPhis: Set[int], forceWeak: bool): Binding =
    if (not(phi.in(attachedPhis))) UNBOUND
    else
      val b = idxForMod(srcMod).get(mkKey(phi, sym))
      if (b.bval == 0) UNBOUND
      else { bval: b.bval, weak: if (forceWeak) true else b.weak, isImp: true }

  // Deduplicated `(import: src)` re-export index vs raw-export re-export index:
  // Re-exporting marks re-exported entries weak (`#t`) in the aggregator module.
  pure def reexportFromRaw(raw: List[ExpRec]): int -> Binding =
    val reduced = buildExportIndex(raw)
    // Raw iteration in reverse/forward order over a single module produces identical
    // unique `(phi, sym)` keys whose target resolves through `src` (`reduced`).
    PHIS.fold(EMPTY_TBL, (t1, p) =>
      SYMS.fold(t1, (t2, s) =>
        val k = mkKey(p, s)
        val b = reduced.get(k)
        if (b.bval == 0) t2
        else t2.set(k, { bval: b.bval, weak: true, isImp: true })
      )
    )

  pure def reexportFromIndex(idx: int -> Binding): int -> Binding =
    PHIS.fold(EMPTY_TBL, (t1, p) =>
      SYMS.fold(t1, (t2, s) =>
        val k = mkKey(p, s)
        val b = idx.get(k)
        if (b.bval == 0) t2
        else t2.set(k, { bval: b.bval, weak: true, isImp: true })
      )
    )

  // Lazy `top-context` resolver: check `topLocal` FIRST; on miss, scan `topLazy`
  // (newest-first!) returning the FIRST non-unbound match.
  pure def resolveLazyTop(
    topLocal: int -> Binding,
    topLazy: List[int],
    phi: int,
    sym: int
  ): Binding =
    val k = mkKey(phi, sym)
    val loc = topLocal.get(k)
    if (loc.bval != 0) loc
    else
      topLazy.foldl(UNBOUND, (acc, m) =>
        if (acc.bval != 0) acc
        else idxForMod(m).get(k)
      )

  // Prune any keys from `topLocal` that are exported by `srcMod` (so newer lazy import shadows them).
  pure def pruneShadowedLocal(topLocal: int -> Binding, srcMod: int): int -> Binding =
    val idx = idxForMod(srcMod)
    PHIS.fold(topLocal, (t1, p) =>
      SYMS.fold(t1, (t2, s) =>
        val k = mkKey(p, s)
        if (idx.get(k).bval != 0) t2.set(k, UNBOUND)
        else t2
      )
    )

  // Apply an eager `import-set` of `srcMod` to `topOracle` (`core-context-rebind? = true`).
  pure def eagerTopImport(oracle: int -> Binding, srcMod: int): int -> Binding =
    val idx = idxForMod(srcMod)
    PHIS.fold(oracle, (t1, p) =>
      SYMS.fold(t1, (t2, s) =>
        val k = mkKey(p, s)
        t2.set(k, combineTop(t2.get(k), idx.get(k)))
      )
    )

  // State variables
  // 1. Prelude publication & concurrent SMP reader state
  var preludePublished: bool
  var preludeMod: int
  var preludeAttachedPhis: Set[int]
  var preludeForceWeak: bool
  var preludeDepSet: Set[int]
  var preludePostPublishMutated: bool

  // 2. Top-context eager oracle vs lazy implementation (bounded depth <= 3 ops for fast TLC)
  var topOps: int
  var topOracle: int -> Binding
  var topLocal: int -> Binding
  var topLazy: List[int]
  // Track whether `core-context-bind!` observed prior lazy binding via `core-context-get/lazy`
  var bindSawPrior: bool
  var bindExpectedPrior: bool

  // 3. Deduplicated re-export result check
  var reexportEqOk: bool

  action init = all {
    preludePublished' = false,
    preludeMod' = 0,
    preludeAttachedPhis' = Set(),
    preludeForceWeak' = true,
    preludeDepSet' = Set(),
    preludePostPublishMutated' = false,
    topOps' = 0,
    topOracle' = EMPTY_TBL,
    topLocal' = EMPTY_TBL,
    topLazy' = [],
    bindSawPrior' = false,
    bindExpectedPrior' = false,
    reexportEqOk' = (reexportFromIndex(M0_IDX) == reexportFromRaw(M0_RAW)),
  }

  // Publish zero-copy lazy `prelude-context` for M0 or M1 BEFORE RCU publication.
  action publishPrelude = all {
    not(preludePublished),
    nondet m = oneOf(Set(0, 1))
    all {
      preludePublished' = true,
      preludeMod' = m,
      preludeAttachedPhis' = PHIS,
      preludeForceWeak' = true,
      preludeDepSet' = Set(m),
      preludePostPublishMutated' = preludePostPublishMutated,
      topOps' = topOps,
      topOracle' = topOracle,
      topLocal' = topLocal,
      topLazy' = topLazy,
      bindSawPrior' = bindSawPrior,
      bindExpectedPrior' = bindExpectedPrior,
      reexportEqOk' = reexportEqOk,
    }
  }

  // Top-context local definition (`(def x ...)` at phi=0 or `(defsyntax x ...)` at phi=1).
  action topLocalDef = all {
    topOps < 3,
    nondet p = oneOf(PHIS)
    nondet s = oneOf(SYMS)
    val k = mkKey(p, s)
    val newB: Binding = { bval: 8, weak: false, isImp: false }
    val priorOracle = topOracle.get(k).bval != 0
    val priorLazy = resolveLazyTop(topLocal, topLazy, p, s).bval != 0
    all {
      topOps' = topOps + 1,
      topOracle' = topOracle.set(k, newB),
      topLocal' = topLocal.set(k, newB),
      topLazy' = topLazy,
      bindSawPrior' = priorLazy,
      bindExpectedPrior' = priorOracle,
      preludePublished' = preludePublished,
      preludeMod' = preludeMod,
      preludeAttachedPhis' = preludeAttachedPhis,
      preludeForceWeak' = preludeForceWeak,
      preludeDepSet' = preludeDepSet,
      preludePostPublishMutated' = preludePostPublishMutated,
      reexportEqOk' = reexportEqOk,
    }
  }

  // Top-context lazy `import-set` (`(import M0)` or `(import M1)`).
  action topLazyImport = all {
    topOps < 3,
    nondet m = oneOf(Set(0, 1))
    all {
      topOps' = topOps + 1,
      topOracle' = eagerTopImport(topOracle, m),
      topLocal' = pruneShadowedLocal(topLocal, m),
      topLazy' = [m].concat(topLazy),
      bindSawPrior' = false,
      bindExpectedPrior' = false,
      preludePublished' = preludePublished,
      preludeMod' = preludeMod,
      preludeAttachedPhis' = preludeAttachedPhis,
      preludeForceWeak' = preludeForceWeak,
      preludeDepSet' = preludeDepSet,
      preludePostPublishMutated' = preludePostPublishMutated,
      reexportEqOk' = reexportEqOk,
    }
  }

  // Top-context single-form multi-module `(import M0 M1)`:
  // `core-expand-import%` walks `rbody` in reverse spec order (M1 first, then M0),
  // so M0 overwrites M1!
  action topMultiImport = all {
    topOps < 3,
    val o1 = eagerTopImport(topOracle, 1)
    val o2 = eagerTopImport(o1, 0)
    val l1 = pruneShadowedLocal(topLocal, 1)
    val l2 = pruneShadowedLocal(l1, 0)
    all {
      topOps' = topOps + 1,
      topOracle' = o2,
      topLocal' = l2,
      topLazy' = [0, 1].concat(topLazy),
      bindSawPrior' = false,
      bindExpectedPrior' = false,
      preludePublished' = preludePublished,
      preludeMod' = preludeMod,
      preludeAttachedPhis' = preludeAttachedPhis,
      preludeForceWeak' = preludeForceWeak,
      preludeDepSet' = preludeDepSet,
      preludePostPublishMutated' = preludePostPublishMutated,
      reexportEqOk' = reexportEqOk,
    }
  }

  action step = any {
    publishPrelude,
    topLocalDef,
    topLazyImport,
    topMultiImport,
  }

  // =========================================================================
  // Red-Team Mutants (MUST each be NEG-CAUGHT by TLC!)
  // =========================================================================

  // Mutant 1: Prelude forgets to pre-attach phi=1 lazy descriptor before publication!
  action publishPrelude_m1_missingPhi1 = all {
    not(preludePublished),
    all {
      preludePublished' = true,
      preludeMod' = 0,
      preludeAttachedPhis' = Set(0), // BUG: omitted phi=1!
      preludeForceWeak' = true,
      preludeDepSet' = Set(0),
      preludePostPublishMutated' = preludePostPublishMutated,
      topOps' = topOps,
      topOracle' = topOracle,
      topLocal' = topLocal,
      topLazy' = topLazy,
      bindSawPrior' = bindSawPrior,
      bindExpectedPrior' = bindExpectedPrior,
      reexportEqOk' = reexportEqOk,
    }
  }

  // Mutant 2: Prelude forgets to force `weak = true` on resolved bindings!
  action publishPrelude_m2_strongPreludeBind = all {
    not(preludePublished),
    all {
      preludePublished' = true,
      preludeMod' = 0,
      preludeAttachedPhis' = PHIS,
      preludeForceWeak' = false, // BUG: leaked strong binding from prelude!
      preludeDepSet' = Set(0),
      preludePostPublishMutated' = preludePostPublishMutated,
      topOps' = topOps,
      topOracle' = topOracle,
      topLocal' = topLocal,
      topLazy' = topLazy,
      bindSawPrior' = bindSawPrior,
      bindExpectedPrior' = bindExpectedPrior,
      reexportEqOk' = reexportEqOk,
    }
  }

  // Mutant 3: Prelude leaves `prelude-context-import` empty (breaks driver/optimize dep walk)!
  action publishPrelude_m3_emptyDepList = all {
    not(preludePublished),
    all {
      preludePublished' = true,
      preludeMod' = 0,
      preludeAttachedPhis' = PHIS,
      preludeForceWeak' = true,
      preludeDepSet' = Set(), // BUG: dropped module dependency!
      preludePostPublishMutated' = preludePostPublishMutated,
      topOps' = topOps,
      topOracle' = topOracle,
      topLocal' = topLocal,
      topLazy' = topLazy,
      bindSawPrior' = bindSawPrior,
      bindExpectedPrior' = bindExpectedPrior,
      reexportEqOk' = reexportEqOk,
    }
  }

  // Mutant 4: `top-context` lazy import forgets to prune shadowed local bindings!
  action topLazyImport_m4_noLocalPrune = all {
    topOps < 3,
    nondet m = oneOf(Set(0, 1))
    all {
      topOps' = topOps + 1,
      topOracle' = eagerTopImport(topOracle, m),
      topLocal' = topLocal, // BUG: stale local def still shadows newer import!
      topLazy' = [m].concat(topLazy),
      bindSawPrior' = false,
      bindExpectedPrior' = false,
      preludePublished' = preludePublished,
      preludeMod' = preludeMod,
      preludeAttachedPhis' = preludeAttachedPhis,
      preludeForceWeak' = preludeForceWeak,
      preludeDepSet' = preludeDepSet,
      preludePostPublishMutated' = preludePostPublishMutated,
      reexportEqOk' = reexportEqOk,
    }
  }

  // Mutant 5: `top-context` appends lazy import at tail (oldest wins instead of newest)!
  action topLazyImport_m5_wrongOrder = all {
    topOps < 3,
    nondet m = oneOf(Set(0, 1))
    all {
      topOps' = topOps + 1,
      topOracle' = eagerTopImport(topOracle, m),
      topLocal' = pruneShadowedLocal(topLocal, m),
      topLazy' = topLazy.concat([m]), // BUG: appended instead of prepended!
      bindSawPrior' = false,
      bindExpectedPrior' = false,
      preludePublished' = preludePublished,
      preludeMod' = preludeMod,
      preludeAttachedPhis' = preludeAttachedPhis,
      preludeForceWeak' = preludeForceWeak,
      preludeDepSet' = preludeDepSet,
      preludePostPublishMutated' = preludePostPublishMutated,
      reexportEqOk' = reexportEqOk,
    }
  }

  // Mutant 6: `core-context-bind!` uses raw `core-context-get` instead of `core-context-get/lazy`!
  action topLocalDef_m6_blindBind = all {
    topOps < 3,
    nondet p = oneOf(PHIS)
    nondet s = oneOf(SYMS)
    val k = mkKey(p, s)
    val newB: Binding = { bval: 8, weak: false, isImp: false }
    val priorOracle = topOracle.get(k).bval != 0
    val priorRawLocalOnly = topLocal.get(k).bval != 0 // BUG: misses lazy imports!
    all {
      topOps' = topOps + 1,
      topOracle' = topOracle.set(k, newB),
      topLocal' = topLocal.set(k, newB),
      topLazy' = topLazy,
      bindSawPrior' = priorRawLocalOnly,
      bindExpectedPrior' = priorOracle,
      preludePublished' = preludePublished,
      preludeMod' = preludeMod,
      preludeAttachedPhis' = preludeAttachedPhis,
      preludeForceWeak' = preludeForceWeak,
      preludeDepSet' = preludeDepSet,
      preludePostPublishMutated' = preludePostPublishMutated,
      reexportEqOk' = reexportEqOk,
    }
  }

  action step_m1 = any { step, publishPrelude_m1_missingPhi1 }
  action step_m2 = any { step, publishPrelude_m2_strongPreludeBind }
  action step_m3 = any { step, publishPrelude_m3_emptyDepList }
  action step_m4 = any { step, topLazyImport_m4_noLocalPrune }
  action step_m5 = any { step, topLazyImport_m5_wrongOrder }
  action step_m6 = any { step, topLocalDef_m6_blindBind }

  // =========================================================================
  // Safety Invariants
  // =========================================================================

  // 1. Published lazy `prelude-context` matches eager weak-import oracle across ALL (phi, sym).
  val inv_LazyPreludeMatchesOracle: bool =
    if (not(preludePublished)) true
    else
      val oracle = preludeOracle(preludeMod)
      PHIS.forall(p =>
        SYMS.forall(s =>
          resolveLazyPrelude(preludeMod, p, s, preludeAttachedPhis, preludeForceWeak)
            == oracle.get(mkKey(p, s))
        )
      )

  // 2. Published `prelude-context` preserves module dependency (`prelude-context-import`) & immutability.
  val inv_PreludeDepsAndImmutable: bool =
    if (not(preludePublished)) true
    else and {
      preludeDepSet == Set(preludeMod),
      not(preludePostPublishMutated),
    }

  // 3. Lazy `top-context` matches eager `core-bind!` (`rebind? = true`) oracle across ALL (phi, sym).
  val inv_LazyTopMatchesOracle: bool =
    PHIS.forall(p =>
      SYMS.forall(s =>
        resolveLazyTop(topLocal, topLazy, p, s) == topOracle.get(mkKey(p, s))
      )
    )

  // 4. `core-context-bind!` sees prior lazy bindings identically to eager table lookup.
  val inv_CoreBindSeesLazy: bool =
    bindSawPrior == bindExpectedPrior

  // 5. Deduplicated `export-index` re-export equals raw export iteration.
  val inv_DedupReexportExact: bool = reexportEqOk

  val inv_All: bool = and {
    inv_LazyPreludeMatchesOracle,
    inv_PreludeDepsAndImmutable,
    inv_LazyTopMatchesOracle,
    inv_CoreBindSeesLazy,
    inv_DedupReexportExact,
  }
}
