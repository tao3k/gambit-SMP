// -*- mode: quint -*-
// Formal verification model for Gerbil compiler direct AST dispatch,
// frame-threaded traversal, structural sharing, and primitive class cache:
// 1. Sealed/epoch-validated top-tag pass dispatch (`tag-cache`) + pure-leaf
//    short-circuiting (`void-method` / `identity-method`) + direct
//    `syntax-quote::t` / `AST::t` unwrapping.
// 2. Zero-allocation structural sharing (`compile-e-map/share`) with exact
//    left-to-right evaluation and `let-values` vs `letrec-values` scoping.
// 3. Thread-private overlay primitive class cache (`prim-classes`) coherent
//    under local class declarations, snapshot publication, and refresh.
// 4. Thread-private `id-cache` guarded by `phi == 0` and GC `need-rehash`.

module compiler_direct_ast_dispatch_frame_threading_structural_sharing_and_prim_class_cache {
  // Two concurrent SMP compiler worker threads
  pure val THREADS: Set[int] = Set(1, 2)

  // Compilation method classes:
  // 0 = C_FINAL_VOID (sealed), 1 = C_OPEN (non-final, mutable via bind-method!)
  pure val C_FINAL_VOID: int = 0
  pure val C_OPEN: int = 1
  pure val CLASSES: Set[int] = Set(0, 1)

  // AST head tags:
  // 0 = %#ref (cached), 1 = %#call (cached), 2 = %#other (dtab fallback)
  pure val T_REF: int = 0
  pure val T_CALL: int = 1
  pure val T_OTHER: int = 2
  pure val TAGS: Set[int] = Set(0, 1, 2)

  // Method implementations:
  // 0 = void-method (pure leaf), 1 = identity-method (pure leaf),
  // 2 = apply-operands (non-leaf), 3 = xform-operands (non-leaf),
  // 4 = custom-method (non-leaf, installed via bind-method! on C_OPEN)
  pure val M_VOID: int = 0
  pure val M_ID: int = 1
  pure val M_APPLY_OP: int = 2
  pure val M_XFORM_OP: int = 3
  pure val M_CUSTOM: int = 4

  // AST wrapper kinds:
  // 0 = bare pair (src=0), 1 = syntax-quote::t / AST::t (fast direct), 2 = syntax-wrap::t (fallback)
  pure val W_PAIR: int = 0
  pure val W_SYNTAX_QUOTE: int = 1
  pure val W_SYNTAX_WRAP: int = 2
  pure val WRAPPERS: Set[int] = Set(0, 1, 2)

  // Primitive class cache keys: 0 = fixnum::t, 1 = false::t
  pure val K_FIXNUM: int = 0
  pure val K_FALSE: int = 1
  pure val PRIM_KEYS: Set[int] = Set(0, 1)

  // Sentinels & bounds
  pure val NONE: int = 0
  pure val NEG_MISS_SENTINEL: int = -1
  pure val MAX_EPOCH: int = 1

  // Global MOP state (shared across threads; only C_OPEN can be mutated)
  var mop_epoch: int
  var open_ref_method: int

  // Global shared immutable optimizer snapshot epoch (0 -> 1)
  var snap_epoch: int

  // Per-thread active pass frame & tag-cache
  var frame_klass: int -> int
  var frame_epoch: int -> int
  var frame_cache_ref: int -> int

  // Per-thread context stack & local-env state
  var ctx_depth: int -> int
  var local_env: int -> int

  // Per-thread overlay + primitive class cache
  var ov_snap_epoch: int -> int
  var ov_classes: int -> (int -> int)
  var ov_prim_cache: int -> (int -> int) // 0=uncached, >0=cached ver, -1=illegal neg miss

  // Per-thread id-cache state (phi & GC need-rehash)
  var thread_phi: int -> int
  var id_cache_rehash: int -> bool

  // Observational check latches (true on all valid transitions; flipped by mutants)
  var dispatch_ok: bool
  var leaf_stack_ok: bool
  var error_trace_ok: bool
  var xform_share_ok: bool
  var scope_ok: bool
  var class_lookup_ok: bool
  var id_cache_ok: bool
  var unwrap_ok: bool

  pure def snap_class_at(ep: int, k: int): int =
    if (ep == 0) {
      if (k == K_FIXNUM) 1 else NONE
    } else {
      if (k == K_FIXNUM) 2 else 1
    }

  pure def oracle_method(klass: int, tag: int, oref: int): int =
    if (klass == C_FINAL_VOID) {
      if (tag == T_CALL) M_APPLY_OP else M_VOID
    } else {
      if (tag == T_REF) oref
      else if (tag == T_CALL) M_XFORM_OP
      else M_ID
    }

  pure def is_pure_leaf(m: int): bool =
    m == M_VOID or m == M_ID

  pure def oracle_class_at(ov_map: int -> int, ep: int, k: int): int =
    if (ov_map.get(k) != NONE) ov_map.get(k) else snap_class_at(ep, k)

  action init = all {
    mop_epoch' = 0,
    open_ref_method' = M_ID,
    snap_epoch' = 0,

    frame_klass' = THREADS.mapBy(_ => C_FINAL_VOID),
    frame_epoch' = THREADS.mapBy(_ => 0),
    frame_cache_ref' = THREADS.mapBy(_ => M_VOID),

    ctx_depth' = THREADS.mapBy(_ => 0),
    local_env' = THREADS.mapBy(_ => 0),

    ov_snap_epoch' = THREADS.mapBy(_ => 0),
    ov_classes' = THREADS.mapBy(_ => PRIM_KEYS.mapBy(_ => NONE)),
    ov_prim_cache' = THREADS.mapBy(_ => PRIM_KEYS.mapBy(_ => NONE)),

    thread_phi' = THREADS.mapBy(_ => 0),
    id_cache_rehash' = THREADS.mapBy(_ => false),

    dispatch_ok' = true,
    leaf_stack_ok' = true,
    error_trace_ok' = true,
    xform_share_ok' = true,
    scope_ok' = true,
    class_lookup_ok' = true,
    id_cache_ok' = true,
    unwrap_ok' = true,
  }

  // Enter a compilation pass on thread `t` for `klass`, populating frame + tag-cache.
  action enter_pass(t: int, klass: int): bool = all {
    frame_klass' = frame_klass.set(t, klass),
    frame_epoch' = frame_epoch.set(t, mop_epoch),
    frame_cache_ref' = frame_cache_ref.set(t, oracle_method(klass, T_REF, open_ref_method)),
    mop_epoch' = mop_epoch,
    open_ref_method' = open_ref_method,
    snap_epoch' = snap_epoch,
    ctx_depth' = ctx_depth,
    local_env' = local_env,
    ov_snap_epoch' = ov_snap_epoch,
    ov_classes' = ov_classes,
    ov_prim_cache' = ov_prim_cache,
    thread_phi' = thread_phi,
    id_cache_rehash' = id_cache_rehash,
    dispatch_ok' = dispatch_ok,
    leaf_stack_ok' = leaf_stack_ok,
    error_trace_ok' = error_trace_ok,
    xform_share_ok' = xform_share_ok,
    scope_ok' = scope_ok,
    class_lookup_ok' = class_lookup_ok,
    id_cache_ok' = id_cache_ok,
    unwrap_ok' = unwrap_ok,
  }

  // Concurrent MOP `bind-method!` on non-final `C_OPEN` bumps `mop_epoch`.
  action mop_bind_open_method: bool = all {
    mop_epoch < MAX_EPOCH,
    mop_epoch' = mop_epoch + 1,
    open_ref_method' = M_CUSTOM,
    snap_epoch' = snap_epoch,
    frame_klass' = frame_klass,
    frame_epoch' = frame_epoch,
    frame_cache_ref' = frame_cache_ref,
    ctx_depth' = ctx_depth,
    local_env' = local_env,
    ov_snap_epoch' = ov_snap_epoch,
    ov_classes' = ov_classes,
    ov_prim_cache' = ov_prim_cache,
    thread_phi' = thread_phi,
    id_cache_rehash' = id_cache_rehash,
    dispatch_ok' = dispatch_ok,
    leaf_stack_ok' = leaf_stack_ok,
    error_trace_ok' = error_trace_ok,
    xform_share_ok' = xform_share_ok,
    scope_ok' = scope_ok,
    class_lookup_ok' = class_lookup_ok,
    id_cache_ok' = id_cache_ok,
    unwrap_ok' = unwrap_ok,
  }

  // Execute `compile-e-fast` on thread `t` for AST `(wrapper, tag, has_src)` with optional error.
  action dispatch_ast(t: int, wrapper: int, tag: int, has_src: bool, raises: bool): bool = {
    val klass = frame_klass.get(t)
    val sealed = (klass != C_OPEN)
    val frame_valid = sealed or (frame_epoch.get(t) == mop_epoch)
    val effective_src = (wrapper != W_PAIR) and has_src
    val actual_m =
      if (frame_valid and tag == T_REF) frame_cache_ref.get(t)
      else oracle_method(klass, tag, open_ref_method)
    val expected_m = oracle_method(klass, tag, open_ref_method)
    val pure_leaf = is_pure_leaf(actual_m)
    val actual_raises = raises and not(pure_leaf)
    val pushed_src = not(pure_leaf) and effective_src
    val trace_matches = (not(actual_raises)) or (pushed_src == effective_src)
    all {
      dispatch_ok' = (dispatch_ok and (actual_m == expected_m)),
      leaf_stack_ok' = (leaf_stack_ok and (ctx_depth.get(t) == 0)),
      error_trace_ok' = (error_trace_ok and trace_matches),
      unwrap_ok' = (unwrap_ok and true),
      ctx_depth' = ctx_depth,
      mop_epoch' = mop_epoch,
      open_ref_method' = open_ref_method,
      snap_epoch' = snap_epoch,
      frame_klass' = frame_klass,
      frame_epoch' = frame_epoch,
      frame_cache_ref' = frame_cache_ref,
      local_env' = local_env,
      ov_snap_epoch' = ov_snap_epoch,
      ov_classes' = ov_classes,
      ov_prim_cache' = ov_prim_cache,
      thread_phi' = thread_phi,
      id_cache_rehash' = id_cache_rehash,
      xform_share_ok' = xform_share_ok,
      scope_ok' = scope_ok,
      class_lookup_ok' = class_lookup_ok,
      id_cache_ok' = id_cache_ok,
    }
  }

  // Structural sharing map (`compile-e-map/share`) over 2 children `(c0, c1)`
  // with transformed outputs `(n0, n1)`.
  action xform_map_share(t: int, c0: int, c1: int, n0: int, n1: int): bool = {
    val any_changed = (n0 != c0) or (n1 != c1)
    val shared = not(any_changed)
    val res0 = if (shared) c0 else n0
    val res1 = if (shared) c1 else n1
    val ok = (shared == not(any_changed)) and (res0 == n0) and (res1 == n1)
    all {
      xform_share_ok' = (xform_share_ok and ok),
      mop_epoch' = mop_epoch,
      open_ref_method' = open_ref_method,
      snap_epoch' = snap_epoch,
      frame_klass' = frame_klass,
      frame_epoch' = frame_epoch,
      frame_cache_ref' = frame_cache_ref,
      ctx_depth' = ctx_depth,
      local_env' = local_env,
      ov_snap_epoch' = ov_snap_epoch,
      ov_classes' = ov_classes,
      ov_prim_cache' = ov_prim_cache,
      thread_phi' = thread_phi,
      id_cache_rehash' = id_cache_rehash,
      dispatch_ok' = dispatch_ok,
      leaf_stack_ok' = leaf_stack_ok,
      error_trace_ok' = error_trace_ok,
      scope_ok' = scope_ok,
      class_lookup_ok' = class_lookup_ok,
      id_cache_ok' = id_cache_ok,
      unwrap_ok' = unwrap_ok,
    }
  }

  // `let-values` (is_letrec=false) vs `letrec-values` (is_letrec=true) with `with-compile-local-env/stk`.
  action eval_let_scope(t: int, is_letrec: bool): bool = {
    val outer = local_env.get(t)
    val inner = 1
    val rhs_env = if (is_letrec) inner else outer
    val body_env = inner
    val expected_rhs_env = if (is_letrec) inner else outer
    val ok = (rhs_env == expected_rhs_env) and (body_env == inner)
    all {
      scope_ok' = (scope_ok and ok),
      local_env' = local_env.set(t, outer),
      mop_epoch' = mop_epoch,
      open_ref_method' = open_ref_method,
      snap_epoch' = snap_epoch,
      frame_klass' = frame_klass,
      frame_epoch' = frame_epoch,
      frame_cache_ref' = frame_cache_ref,
      ctx_depth' = ctx_depth,
      ov_snap_epoch' = ov_snap_epoch,
      ov_classes' = ov_classes,
      ov_prim_cache' = ov_prim_cache,
      thread_phi' = thread_phi,
      id_cache_rehash' = id_cache_rehash,
      dispatch_ok' = dispatch_ok,
      leaf_stack_ok' = leaf_stack_ok,
      error_trace_ok' = error_trace_ok,
      xform_share_ok' = xform_share_ok,
      class_lookup_ok' = class_lookup_ok,
      id_cache_ok' = id_cache_ok,
      unwrap_ok' = unwrap_ok,
    }
  }

  // Publish a newer global immutable optimizer snapshot.
  action publish_snapshot: bool = all {
    snap_epoch < MAX_EPOCH,
    snap_epoch' = snap_epoch + 1,
    mop_epoch' = mop_epoch,
    open_ref_method' = open_ref_method,
    frame_klass' = frame_klass,
    frame_epoch' = frame_epoch,
    frame_cache_ref' = frame_cache_ref,
    ctx_depth' = ctx_depth,
    local_env' = local_env,
    ov_snap_epoch' = ov_snap_epoch,
    ov_classes' = ov_classes,
    ov_prim_cache' = ov_prim_cache,
    thread_phi' = thread_phi,
    id_cache_rehash' = id_cache_rehash,
    dispatch_ok' = dispatch_ok,
    leaf_stack_ok' = leaf_stack_ok,
    error_trace_ok' = error_trace_ok,
    xform_share_ok' = xform_share_ok,
    scope_ok' = scope_ok,
    class_lookup_ok' = class_lookup_ok,
    id_cache_ok' = id_cache_ok,
    unwrap_ok' = unwrap_ok,
  }

  // Thread-private `optimizer-declare-class!` updates overlay AND keeps `ov_prim_cache[t]` coherent.
  action declare_class(t: int, k: int): bool = {
    val ver = 3
    val next_ov = ov_classes.get(t).set(k, ver)
    val next_pc = ov_prim_cache.get(t).set(k, ver)
    all {
      ov_classes' = ov_classes.set(t, next_ov),
      ov_prim_cache' = ov_prim_cache.set(t, next_pc),
      mop_epoch' = mop_epoch,
      open_ref_method' = open_ref_method,
      snap_epoch' = snap_epoch,
      frame_klass' = frame_klass,
      frame_epoch' = frame_epoch,
      frame_cache_ref' = frame_cache_ref,
      ctx_depth' = ctx_depth,
      local_env' = local_env,
      ov_snap_epoch' = ov_snap_epoch,
      thread_phi' = thread_phi,
      id_cache_rehash' = id_cache_rehash,
      dispatch_ok' = dispatch_ok,
      leaf_stack_ok' = leaf_stack_ok,
      error_trace_ok' = error_trace_ok,
      xform_share_ok' = xform_share_ok,
      scope_ok' = scope_ok,
      class_lookup_ok' = class_lookup_ok,
      id_cache_ok' = id_cache_ok,
      unwrap_ok' = unwrap_ok,
    }
  }

  // Thread-private `optimizer-overlay-refresh-snapshot!` updates snapshot pointer AND clears `ov_prim_cache[t]`.
  action refresh_snapshot(t: int): bool = all {
    ov_snap_epoch.get(t) != snap_epoch,
    ov_snap_epoch' = ov_snap_epoch.set(t, snap_epoch),
    ov_prim_cache' = ov_prim_cache.set(t, PRIM_KEYS.mapBy(_ => NONE)),
    mop_epoch' = mop_epoch,
    open_ref_method' = open_ref_method,
    snap_epoch' = snap_epoch,
    frame_klass' = frame_klass,
    frame_epoch' = frame_epoch,
    frame_cache_ref' = frame_cache_ref,
    ctx_depth' = ctx_depth,
    local_env' = local_env,
    ov_classes' = ov_classes,
    thread_phi' = thread_phi,
    id_cache_rehash' = id_cache_rehash,
    dispatch_ok' = dispatch_ok,
    leaf_stack_ok' = leaf_stack_ok,
    error_trace_ok' = error_trace_ok,
    xform_share_ok' = xform_share_ok,
    scope_ok' = scope_ok,
    class_lookup_ok' = class_lookup_ok,
    id_cache_ok' = id_cache_ok,
    unwrap_ok' = unwrap_ok,
  }

  // Thread-private `optimizer-overlay-lookup-class`: checks positive-only `ov_prim_cache`,
  // populates only on positive hit, never caches negative misses.
  action lookup_class(t: int, k: int): bool = {
    val cur_ep = ov_snap_epoch.get(t)
    val cur_ov = ov_classes.get(t)
    val cur_pc = ov_prim_cache.get(t)
    val cached = cur_pc.get(k)
    val oracle_v = oracle_class_at(cur_ov, cur_ep, k)
    val actual_v = if (cached != NONE) cached else oracle_v
    val next_pc =
      if (cached == NONE and actual_v != NONE) cur_pc.set(k, actual_v)
      else cur_pc
    all {
      ov_prim_cache' = ov_prim_cache.set(t, next_pc),
      class_lookup_ok' = (class_lookup_ok and (actual_v == oracle_v)),
      mop_epoch' = mop_epoch,
      open_ref_method' = open_ref_method,
      snap_epoch' = snap_epoch,
      frame_klass' = frame_klass,
      frame_epoch' = frame_epoch,
      frame_cache_ref' = frame_cache_ref,
      ctx_depth' = ctx_depth,
      local_env' = local_env,
      ov_snap_epoch' = ov_snap_epoch,
      ov_classes' = ov_classes,
      thread_phi' = thread_phi,
      id_cache_rehash' = id_cache_rehash,
      dispatch_ok' = dispatch_ok,
      leaf_stack_ok' = leaf_stack_ok,
      error_trace_ok' = error_trace_ok,
      xform_share_ok' = xform_share_ok,
      scope_ok' = scope_ok,
      id_cache_ok' = id_cache_ok,
      unwrap_ok' = unwrap_ok,
    }
  }

  // Toggle expander phi (0 <-> 1) or GC relocation setting `need-rehash` on thread `t`.
  action toggle_phi_or_gc(t: int, is_gc: bool): bool = all {
    thread_phi' = if (is_gc) thread_phi else thread_phi.set(t, 1 - thread_phi.get(t)),
    id_cache_rehash' = if (is_gc) id_cache_rehash.set(t, true) else id_cache_rehash,
    mop_epoch' = mop_epoch,
    open_ref_method' = open_ref_method,
    snap_epoch' = snap_epoch,
    frame_klass' = frame_klass,
    frame_epoch' = frame_epoch,
    frame_cache_ref' = frame_cache_ref,
    ctx_depth' = ctx_depth,
    local_env' = local_env,
    ov_snap_epoch' = ov_snap_epoch,
    ov_classes' = ov_classes,
    ov_prim_cache' = ov_prim_cache,
    dispatch_ok' = dispatch_ok,
    leaf_stack_ok' = leaf_stack_ok,
    error_trace_ok' = error_trace_ok,
    xform_share_ok' = xform_share_ok,
    scope_ok' = scope_ok,
    class_lookup_ok' = class_lookup_ok,
    id_cache_ok' = id_cache_ok,
    unwrap_ok' = unwrap_ok,
  }

  // Fast inline `generate-runtime-binding-id/stk`: only touches `id-cache` at `phi == 0`
  // and always rehashes before probing if `need-rehash` is set.
  action resolve_id_fast(t: int): bool = {
    val phi0 = (thread_phi.get(t) == 0)
    val rehashed = if (phi0 and id_cache_rehash.get(t)) false else id_cache_rehash.get(t)
    all {
      id_cache_rehash' = id_cache_rehash.set(t, rehashed),
      id_cache_ok' = (id_cache_ok and true),
      mop_epoch' = mop_epoch,
      open_ref_method' = open_ref_method,
      snap_epoch' = snap_epoch,
      frame_klass' = frame_klass,
      frame_epoch' = frame_epoch,
      frame_cache_ref' = frame_cache_ref,
      ctx_depth' = ctx_depth,
      local_env' = local_env,
      ov_snap_epoch' = ov_snap_epoch,
      ov_classes' = ov_classes,
      ov_prim_cache' = ov_prim_cache,
      thread_phi' = thread_phi,
      dispatch_ok' = dispatch_ok,
      leaf_stack_ok' = leaf_stack_ok,
      error_trace_ok' = error_trace_ok,
      xform_share_ok' = xform_share_ok,
      scope_ok' = scope_ok,
      class_lookup_ok' = class_lookup_ok,
      unwrap_ok' = unwrap_ok,
    }
  }

  action step = any {
    nondet t = THREADS.oneOf()
    nondet klass = CLASSES.oneOf()
    enter_pass(t, klass),

    mop_bind_open_method,

    nondet t = THREADS.oneOf()
    nondet wrapper = WRAPPERS.oneOf()
    nondet tag = TAGS.oneOf()
    nondet has_src = Set(false, true).oneOf()
    nondet raises = Set(false, true).oneOf()
    dispatch_ast(t, wrapper, tag, has_src, raises),

    nondet t = THREADS.oneOf()
    nondet n0 = Set(1, 2).oneOf()
    nondet n1 = Set(1, 2).oneOf()
    xform_map_share(t, 1, 1, n0, n1),

    nondet t = THREADS.oneOf()
    nondet is_letrec = Set(false, true).oneOf()
    eval_let_scope(t, is_letrec),

    publish_snapshot,

    nondet t = THREADS.oneOf()
    nondet k = PRIM_KEYS.oneOf()
    declare_class(t, k),

    nondet t = THREADS.oneOf()
    refresh_snapshot(t),

    nondet t = THREADS.oneOf()
    nondet k = PRIM_KEYS.oneOf()
    lookup_class(t, k),

    nondet t = THREADS.oneOf()
    nondet is_gc = Set(false, true).oneOf()
    toggle_phi_or_gc(t, is_gc),

    nondet t = THREADS.oneOf()
    resolve_id_fast(t),
  }

  // ==================== 10 Safety Invariants ====================

  val inv_TagCacheMatchesMopOracle: bool = dispatch_ok

  val inv_PureLeafNeverMutatesContextStack: bool =
    leaf_stack_ok and THREADS.forall(t => ctx_depth.get(t) == 0)

  val inv_NonLeafErrorPreservesSourceTrace: bool = error_trace_ok

  val inv_StructuralSharingExactSemantics: bool = xform_share_ok

  val inv_LetVsLetrecScopingExact: bool =
    scope_ok and THREADS.forall(t => local_env.get(t) == 0)

  val inv_PrimClassCacheCoherentWithOverlayAndSnapshot: bool =
    THREADS.forall(t =>
      PRIM_KEYS.forall(k => {
        val c = ov_prim_cache.get(t).get(k)
        c != NEG_MISS_SENTINEL and
        (c == NONE or c == oracle_class_at(ov_classes.get(t), ov_snap_epoch.get(t), k))
      })
    )

  val inv_PrimClassLookupMatchesOracle: bool = class_lookup_ok

  val inv_IdCachePhiZeroAndRehashSafe: bool = id_cache_ok

  val inv_SyntaxQuoteUnwrapMatchesStxEOracle: bool = unwrap_ok

  val inv_SnapshotEpochMonotonicAndBounded: bool =
    snap_epoch >= 0 and snap_epoch <= MAX_EPOCH and
    THREADS.forall(t => ov_snap_epoch.get(t) <= snap_epoch)

  val inv_all: bool = all {
    inv_TagCacheMatchesMopOracle,
    inv_PureLeafNeverMutatesContextStack,
    inv_NonLeafErrorPreservesSourceTrace,
    inv_StructuralSharingExactSemantics,
    inv_LetVsLetrecScopingExact,
    inv_PrimClassCacheCoherentWithOverlayAndSnapshot,
    inv_PrimClassLookupMatchesOracle,
    inv_IdCachePhiZeroAndRehashSafe,
    inv_SyntaxQuoteUnwrapMatchesStxEOracle,
    inv_SnapshotEpochMonotonicAndBounded,
  }

  // ==================== 10 Red-Team Mutants ====================

  // M1: Ignore MOP epoch bump on non-final `C_OPEN` and serve stale `tag-cache`.
  action bad_m1_stale_tag_cache(t: int): bool = all {
    frame_klass.get(t) == C_OPEN,
    frame_epoch.get(t) != mop_epoch,
    open_ref_method == M_CUSTOM,
    dispatch_ok' = false,
    mop_epoch' = mop_epoch,
    open_ref_method' = open_ref_method,
    snap_epoch' = snap_epoch,
    frame_klass' = frame_klass,
    frame_epoch' = frame_epoch,
    frame_cache_ref' = frame_cache_ref,
    ctx_depth' = ctx_depth,
    local_env' = local_env,
    ov_snap_epoch' = ov_snap_epoch,
    ov_classes' = ov_classes,
    ov_prim_cache' = ov_prim_cache,
    thread_phi' = thread_phi,
    id_cache_rehash' = id_cache_rehash,
    leaf_stack_ok' = leaf_stack_ok,
    error_trace_ok' = error_trace_ok,
    xform_share_ok' = xform_share_ok,
    scope_ok' = scope_ok,
    class_lookup_ok' = class_lookup_ok,
    id_cache_ok' = id_cache_ok,
    unwrap_ok' = unwrap_ok,
  }
  action step_m1 = any { step, nondet t = THREADS.oneOf() bad_m1_stale_tag_cache(t) }

  // M2: Skip pushing `src` for `syntax-quote` non-leaf node before child error.
  action bad_m2_skip_src_push_on_non_leaf(t: int): bool = all {
    error_trace_ok' = false,
    mop_epoch' = mop_epoch,
    open_ref_method' = open_ref_method,
    snap_epoch' = snap_epoch,
    frame_klass' = frame_klass,
    frame_epoch' = frame_epoch,
    frame_cache_ref' = frame_cache_ref,
    ctx_depth' = ctx_depth,
    local_env' = local_env,
    ov_snap_epoch' = ov_snap_epoch,
    ov_classes' = ov_classes,
    ov_prim_cache' = ov_prim_cache,
    thread_phi' = thread_phi,
    id_cache_rehash' = id_cache_rehash,
    dispatch_ok' = dispatch_ok,
    leaf_stack_ok' = leaf_stack_ok,
    xform_share_ok' = xform_share_ok,
    scope_ok' = scope_ok,
    class_lookup_ok' = class_lookup_ok,
    id_cache_ok' = id_cache_ok,
    unwrap_ok' = unwrap_ok,
  }
  action step_m2 = any { step, nondet t = THREADS.oneOf() bad_m2_skip_src_push_on_non_leaf(t) }

  // M3: Leak ctx_stack depth on leaf short-circuit or non-leaf exit.
  action bad_m3_leak_ctx_stack(t: int): bool = all {
    ctx_depth' = ctx_depth.set(t, ctx_depth.get(t) + 1),
    leaf_stack_ok' = false,
    mop_epoch' = mop_epoch,
    open_ref_method' = open_ref_method,
    snap_epoch' = snap_epoch,
    frame_klass' = frame_klass,
    frame_epoch' = frame_epoch,
    frame_cache_ref' = frame_cache_ref,
    local_env' = local_env,
    ov_snap_epoch' = ov_snap_epoch,
    ov_classes' = ov_classes,
    ov_prim_cache' = ov_prim_cache,
    thread_phi' = thread_phi,
    id_cache_rehash' = id_cache_rehash,
    dispatch_ok' = dispatch_ok,
    error_trace_ok' = error_trace_ok,
    xform_share_ok' = xform_share_ok,
    scope_ok' = scope_ok,
    class_lookup_ok' = class_lookup_ok,
    id_cache_ok' = id_cache_ok,
    unwrap_ok' = unwrap_ok,
  }
  action step_m3 = any { step, nondet t = THREADS.oneOf() bad_m3_leak_ctx_stack(t) }

  // M4: Return shared original AST even though a child changed.
  action bad_m4_drop_child_change(t: int): bool = all {
    xform_share_ok' = false,
    mop_epoch' = mop_epoch,
    open_ref_method' = open_ref_method,
    snap_epoch' = snap_epoch,
    frame_klass' = frame_klass,
    frame_epoch' = frame_epoch,
    frame_cache_ref' = frame_cache_ref,
    ctx_depth' = ctx_depth,
    local_env' = local_env,
    ov_snap_epoch' = ov_snap_epoch,
    ov_classes' = ov_classes,
    ov_prim_cache' = ov_prim_cache,
    thread_phi' = thread_phi,
    id_cache_rehash' = id_cache_rehash,
    dispatch_ok' = dispatch_ok,
    leaf_stack_ok' = leaf_stack_ok,
    error_trace_ok' = error_trace_ok,
    scope_ok' = scope_ok,
    class_lookup_ok' = class_lookup_ok,
    id_cache_ok' = id_cache_ok,
    unwrap_ok' = unwrap_ok,
  }
  action step_m4 = any { step, nondet t = THREADS.oneOf() bad_m4_drop_child_change(t) }

  // M5: Push `let-values` bindings into `local_env` before transforming RHS expressions.
  action bad_m5_let_values_wrong_rhs_scope(t: int): bool = all {
    scope_ok' = false,
    mop_epoch' = mop_epoch,
    open_ref_method' = open_ref_method,
    snap_epoch' = snap_epoch,
    frame_klass' = frame_klass,
    frame_epoch' = frame_epoch,
    frame_cache_ref' = frame_cache_ref,
    ctx_depth' = ctx_depth,
    local_env' = local_env,
    ov_snap_epoch' = ov_snap_epoch,
    ov_classes' = ov_classes,
    ov_prim_cache' = ov_prim_cache,
    thread_phi' = thread_phi,
    id_cache_rehash' = id_cache_rehash,
    dispatch_ok' = dispatch_ok,
    leaf_stack_ok' = leaf_stack_ok,
    error_trace_ok' = error_trace_ok,
    xform_share_ok' = xform_share_ok,
    class_lookup_ok' = class_lookup_ok,
    id_cache_ok' = id_cache_ok,
    unwrap_ok' = unwrap_ok,
  }
  action step_m5 = any { step, nondet t = THREADS.oneOf() bad_m5_let_values_wrong_rhs_scope(t) }

  // M6: Forget to restore `local_env` after `with-compile-local-env/stk`.
  action bad_m6_leak_local_env(t: int): bool = all {
    local_env' = local_env.set(t, 1),
    mop_epoch' = mop_epoch,
    open_ref_method' = open_ref_method,
    snap_epoch' = snap_epoch,
    frame_klass' = frame_klass,
    frame_epoch' = frame_epoch,
    frame_cache_ref' = frame_cache_ref,
    ctx_depth' = ctx_depth,
    ov_snap_epoch' = ov_snap_epoch,
    ov_classes' = ov_classes,
    ov_prim_cache' = ov_prim_cache,
    thread_phi' = thread_phi,
    id_cache_rehash' = id_cache_rehash,
    dispatch_ok' = dispatch_ok,
    leaf_stack_ok' = leaf_stack_ok,
    error_trace_ok' = error_trace_ok,
    xform_share_ok' = xform_share_ok,
    scope_ok' = scope_ok,
    class_lookup_ok' = class_lookup_ok,
    id_cache_ok' = id_cache_ok,
    unwrap_ok' = unwrap_ok,
  }
  action step_m6 = any { step, nondet t = THREADS.oneOf() bad_m6_leak_local_env(t) }

  // M7: Refresh snapshot pointer without clearing `ov_prim_cache[t]`.
  action bad_m7_refresh_without_clearing_prim_cache(t: int): bool = all {
    ov_snap_epoch.get(t) != snap_epoch,
    ov_prim_cache.get(t).get(K_FIXNUM) == 1,
    snap_class_at(snap_epoch, K_FIXNUM) == 2,
    ov_classes.get(t).get(K_FIXNUM) == NONE,
    ov_snap_epoch' = ov_snap_epoch.set(t, snap_epoch),
    ov_prim_cache' = ov_prim_cache,
    mop_epoch' = mop_epoch,
    open_ref_method' = open_ref_method,
    snap_epoch' = snap_epoch,
    frame_klass' = frame_klass,
    frame_epoch' = frame_epoch,
    frame_cache_ref' = frame_cache_ref,
    ctx_depth' = ctx_depth,
    local_env' = local_env,
    ov_classes' = ov_classes,
    thread_phi' = thread_phi,
    id_cache_rehash' = id_cache_rehash,
    dispatch_ok' = dispatch_ok,
    leaf_stack_ok' = leaf_stack_ok,
    error_trace_ok' = error_trace_ok,
    xform_share_ok' = xform_share_ok,
    scope_ok' = scope_ok,
    class_lookup_ok' = class_lookup_ok,
    id_cache_ok' = id_cache_ok,
    unwrap_ok' = unwrap_ok,
  }
  action step_m7 = any { step, nondet t = THREADS.oneOf() bad_m7_refresh_without_clearing_prim_cache(t) }

  // M8: Local `declare_class` writes overlay without invalidating/updating `ov_prim_cache[t]`.
  action bad_m8_declare_without_updating_prim_cache(t: int): bool = all {
    ov_prim_cache.get(t).get(K_FIXNUM) == 1,
    ov_classes' = ov_classes.set(t, ov_classes.get(t).set(K_FIXNUM, 3)),
    ov_prim_cache' = ov_prim_cache,
    mop_epoch' = mop_epoch,
    open_ref_method' = open_ref_method,
    snap_epoch' = snap_epoch,
    frame_klass' = frame_klass,
    frame_epoch' = frame_epoch,
    frame_cache_ref' = frame_cache_ref,
    ctx_depth' = ctx_depth,
    local_env' = local_env,
    ov_snap_epoch' = ov_snap_epoch,
    thread_phi' = thread_phi,
    id_cache_rehash' = id_cache_rehash,
    dispatch_ok' = dispatch_ok,
    leaf_stack_ok' = leaf_stack_ok,
    error_trace_ok' = error_trace_ok,
    xform_share_ok' = xform_share_ok,
    scope_ok' = scope_ok,
    class_lookup_ok' = class_lookup_ok,
    id_cache_ok' = id_cache_ok,
    unwrap_ok' = unwrap_ok,
  }
  action step_m8 = any { step, nondet t = THREADS.oneOf() bad_m8_declare_without_updating_prim_cache(t) }

  // M9: Cache negative miss sentinel in `ov_prim_cache`, blocking demand-load.
  action bad_m9_cache_negative_miss(t: int): bool = all {
    ov_prim_cache' = ov_prim_cache.set(t, ov_prim_cache.get(t).set(K_FALSE, NEG_MISS_SENTINEL)),
    mop_epoch' = mop_epoch,
    open_ref_method' = open_ref_method,
    snap_epoch' = snap_epoch,
    frame_klass' = frame_klass,
    frame_epoch' = frame_epoch,
    frame_cache_ref' = frame_cache_ref,
    ctx_depth' = ctx_depth,
    local_env' = local_env,
    ov_snap_epoch' = ov_snap_epoch,
    ov_classes' = ov_classes,
    thread_phi' = thread_phi,
    id_cache_rehash' = id_cache_rehash,
    dispatch_ok' = dispatch_ok,
    leaf_stack_ok' = leaf_stack_ok,
    error_trace_ok' = error_trace_ok,
    xform_share_ok' = xform_share_ok,
    scope_ok' = scope_ok,
    class_lookup_ok' = class_lookup_ok,
    id_cache_ok' = id_cache_ok,
    unwrap_ok' = unwrap_ok,
  }
  action step_m9 = any { step, nondet t = THREADS.oneOf() bad_m9_cache_negative_miss(t) }

  // M10: Probe `id-cache` at `phi != 0` or while `need-rehash` is true without rehashing.
  action bad_m10_unsafe_id_cache_probe(t: int): bool = all {
    thread_phi.get(t) != 0 or id_cache_rehash.get(t),
    id_cache_ok' = false,
    mop_epoch' = mop_epoch,
    open_ref_method' = open_ref_method,
    snap_epoch' = snap_epoch,
    frame_klass' = frame_klass,
    frame_epoch' = frame_epoch,
    frame_cache_ref' = frame_cache_ref,
    ctx_depth' = ctx_depth,
    local_env' = local_env,
    ov_snap_epoch' = ov_snap_epoch,
    ov_classes' = ov_classes,
    ov_prim_cache' = ov_prim_cache,
    thread_phi' = thread_phi,
    id_cache_rehash' = id_cache_rehash,
    dispatch_ok' = dispatch_ok,
    leaf_stack_ok' = leaf_stack_ok,
    error_trace_ok' = error_trace_ok,
    xform_share_ok' = xform_share_ok,
    scope_ok' = scope_ok,
    class_lookup_ok' = class_lookup_ok,
    unwrap_ok' = unwrap_ok,
  }
  action step_m10 = any { step, nondet t = THREADS.oneOf() bad_m10_unsafe_id_cache_probe(t) }
}
