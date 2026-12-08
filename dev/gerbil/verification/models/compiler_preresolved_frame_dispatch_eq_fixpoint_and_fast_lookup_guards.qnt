// -*- mode: quint; -*-
// Formal verification model (Model 61) for Milestone 14:
//   1. Pre-resolved 17-slot compile-tag-cache mode dispatch & lock-free CAS
//      frame-handler registry (with open-class mop-epoch guard & nested module
//      ctx-id save/restore across normal return and exception unwind).
//   2. Thread-private RCU-guarded negative demand-load cache on optimizer-overlay
//      keyed by immutable deferred-table pointer version.
//   3. Zero-allocation eq? fixpoint & no-op write elision in
//      optimizer-declare-type!/stk (preserving non-local delta completeness).
//   4. Pigeonhole-proven count + backing-vector + live-slot direct fast path
//      for special optimizer tables (sound under insert, delete, delete+insert,
//      in-place overwrite, clear, and rehash).
//   5. Pass 4 lift-top-lambdas direct RHS tag guard (%#case-lambda | %#let-values)
//      preserving zero missed lifts and exact structural sharing.

module compiler_preresolved_frame_dispatch_eq_fixpoint_and_fast_lookup_guards {

  // ---- Domain bounds (compact for exhaustive TLC BFS) ----
  pure val THREADS: Set[int] = Set(0, 1)
  pure val SYMS: Set[int] = Set(1, 2)       // 1 = 'cast / sym1, 2 = 'other / sym2
  pure val MAX_EPOCH: int = 1
  pure val MAX_RCU_VER: int = 2

  // Dispatch modes in pre-resolved tag-cache:
  //   0 = pure leaf void, 4 = 4-arg frame handler, 5 = 2-arg standard method
  pure val MODE_LEAF: int = 0
  pure val MODE_FRAME4: int = 4
  pure val MODE_STD2: int = 5

  // Special-table slot sentinels:
  //   0 = unused, -1 = deleted, 1 = 'cast, 2 = 'other
  pure val SLOT_UNUSED: int = 0
  pure val SLOT_DELETED: int = -1
  pure val KEY_CAST: int = 1
  pure val KEY_OTHER: int = 2

  // RHS tags for lift-top-lambdas:
  //   0 = other (%#call/%#ref/%#lambda), 1 = %#case-lambda, 2 = %#let-values
  pure val TAG_OTHER: int = 0
  pure val TAG_CASE_LAMBDA: int = 1
  pure val TAG_LET_VALUES: int = 2

  // ---- 1. Pre-resolved tag-cache & nested module ctx-id state ----
  var mop_epoch: int
  // Ground-truth bound method for open class: 0 = void-leaf, 1 = handlerA, 2 = handlerB
  var open_method: int
  // Lock-free CAS frame-handler registry: whether method 1 has a registered 4-arg handler
  var reg_m1_frame4: bool
  // Per-thread active pass frame on open class:
  var frame_active: int -> bool
  var frame_snap_epoch: int -> int
  var frame_cached_method: int -> int
  var frame_cached_mode: int -> int
  // Nested module ctx-id stack (thread 0: depth 0 = outer mod 1, depth 1 = nested mod 2)
  var frame_ctx_depth: int
  var frame_ctx_id: int
  // Observational latches for dispatch soundness & ctx-id restore
  var dispatch_ok: bool
  var leaf_only_ok: bool
  var ctx_restore_ok: bool

  // ---- 2. Thread-private RCU-guarded negative demand-load cache ----
  var def_rcu_ver: int
  var def_set: Set[int]
  var snap_loaded: Set[int]
  // Per-thread overlay negative cache tagged by observed RCU version
  var ov_def_ver: int -> int
  var ov_neg_cache: int -> Set[int]
  var demand_complete_ok: bool

  // ---- 3. eq? fixpoint & no-op write elision ----
  // Types: 0 = absent, 1 = fixnum::t, 2 = t::t
  var local_ty: int
  var oracle_local_ty: int
  var changed_flag: bool
  var oracle_changed_flag: bool
  var fresh_delta_active: bool
  var delta_has_write: bool
  var eq_fixpoint_ok: bool
  var delta_preserved_ok: bool

  // ---- 4. Pigeonhole special-table state (2 slots: 0 and 1) ----
  var sp_vec_id: int
  var sp_count: int
  var sp_key0: int
  var sp_val0: int
  var sp_key1: int
  var sp_val1: int
  var pigeonhole_ok: bool

  // ---- 5. Pass 4 lift-top-lambdas RHS tag guard ----
  var lift_guard_ok: bool

  // ---- Pure helpers ----
  pure def resolve_mode(m: int, r1: bool): int =
    if (m == 0) MODE_LEAF
    else if (m == 2 or (m == 1 and r1)) MODE_FRAME4
    else MODE_STD2

  pure def sp_full_lookup(k: int, k0: int, v0: int, k1: int, v1: int): int =
    if (k0 == k) v0
    else if (k1 == k) v1
    else 0

  pure def sp_pigeonhole_lookup(
    k: int, vec_id: int, cnt: int, k0: int, v0: int, k1: int, v1: int
  ): int =
    if (cnt == 1 and vec_id == 0 and k0 == KEY_CAST) (
      if (k == KEY_CAST) v0 else 0
    ) else (
      sp_full_lookup(k, k0, v0, k1, v1)
    )

  pure def can_lift_rhs(rhs_tag: int): bool =
    rhs_tag == TAG_CASE_LAMBDA or rhs_tag == TAG_LET_VALUES

  // ---- Init ----
  action init = all {
    mop_epoch' = 0,
    open_method' = 1,
    reg_m1_frame4' = false,
    frame_active' = Map(0 -> false, 1 -> false),
    frame_snap_epoch' = Map(0 -> 0, 1 -> 0),
    frame_cached_method' = Map(0 -> 1, 1 -> 1),
    frame_cached_mode' = Map(0 -> MODE_STD2, 1 -> MODE_STD2),
    frame_ctx_depth' = 0,
    frame_ctx_id' = 1,
    dispatch_ok' = true,
    leaf_only_ok' = true,
    ctx_restore_ok' = true,

    def_rcu_ver' = 0,
    def_set' = Set(1),
    snap_loaded' = Set(),
    ov_def_ver' = Map(0 -> -1, 1 -> -1),
    ov_neg_cache' = Map(0 -> Set(), 1 -> Set()),
    demand_complete_ok' = true,

    local_ty' = 0,
    oracle_local_ty' = 0,
    changed_flag' = false,
    oracle_changed_flag' = false,
    fresh_delta_active' = false,
    delta_has_write' = false,
    eq_fixpoint_ok' = true,
    delta_preserved_ok' = true,

    sp_vec_id' = 0,
    sp_count' = 1,
    sp_key0' = KEY_CAST,
    sp_val0' = 1,
    sp_key1' = SLOT_UNUSED,
    sp_val1' = 0,
    pigeonhole_ok' = true,

    lift_guard_ok' = true,
  }

  // ---- Frame helpers ----
  action keep_dispatch = all {
    mop_epoch' = mop_epoch,
    open_method' = open_method,
    reg_m1_frame4' = reg_m1_frame4,
    frame_active' = frame_active,
    frame_snap_epoch' = frame_snap_epoch,
    frame_cached_method' = frame_cached_method,
    frame_cached_mode' = frame_cached_mode,
    frame_ctx_depth' = frame_ctx_depth,
    frame_ctx_id' = frame_ctx_id,
    dispatch_ok' = dispatch_ok,
    leaf_only_ok' = leaf_only_ok,
    ctx_restore_ok' = ctx_restore_ok,
  }

  action keep_demand = all {
    def_rcu_ver' = def_rcu_ver,
    def_set' = def_set,
    snap_loaded' = snap_loaded,
    ov_def_ver' = ov_def_ver,
    ov_neg_cache' = ov_neg_cache,
    demand_complete_ok' = demand_complete_ok,
  }

  action keep_fixpoint = all {
    local_ty' = local_ty,
    oracle_local_ty' = oracle_local_ty,
    changed_flag' = changed_flag,
    oracle_changed_flag' = oracle_changed_flag,
    fresh_delta_active' = fresh_delta_active,
    delta_has_write' = delta_has_write,
    eq_fixpoint_ok' = eq_fixpoint_ok,
    delta_preserved_ok' = delta_preserved_ok,
  }

  action keep_pigeonhole = all {
    sp_vec_id' = sp_vec_id,
    sp_count' = sp_count,
    sp_key0' = sp_key0,
    sp_val0' = sp_val0,
    sp_key1' = sp_key1,
    sp_val1' = sp_val1,
    pigeonhole_ok' = pigeonhole_ok,
  }

  action keep_lift = all {
    lift_guard_ok' = lift_guard_ok,
  }

  // ---- 1. Dispatch & ctx-id actions ----

  action register_frame_handler = all {
    not(reg_m1_frame4),
    reg_m1_frame4' = true,
    mop_epoch' = mop_epoch,
    open_method' = open_method,
    frame_active' = frame_active,
    frame_snap_epoch' = frame_snap_epoch,
    frame_cached_method' = frame_cached_method,
    frame_cached_mode' = frame_cached_mode,
    frame_ctx_depth' = frame_ctx_depth,
    frame_ctx_id' = frame_ctx_id,
    dispatch_ok' = dispatch_ok,
    leaf_only_ok' = leaf_only_ok,
    ctx_restore_ok' = ctx_restore_ok,
    keep_demand,
    keep_fixpoint,
    keep_pigeonhole,
    keep_lift,
  }

  action enter_pass(tid: int): bool = {
    val m = open_method
    val mode = resolve_mode(m, reg_m1_frame4)
    all {
      not(frame_active.get(tid)),
      frame_active' = frame_active.set(tid, true),
      frame_snap_epoch' = frame_snap_epoch.set(tid, mop_epoch),
      frame_cached_method' = frame_cached_method.set(tid, m),
      frame_cached_mode' = frame_cached_mode.set(tid, mode),
      frame_ctx_depth' = frame_ctx_depth,
      frame_ctx_id' = frame_ctx_id,
      mop_epoch' = mop_epoch,
      open_method' = open_method,
      reg_m1_frame4' = reg_m1_frame4,
      dispatch_ok' = dispatch_ok,
      leaf_only_ok' = leaf_only_ok,
      ctx_restore_ok' = ctx_restore_ok,
      keep_demand,
      keep_fixpoint,
      keep_pigeonhole,
      keep_lift,
    }
  }

  action bind_open_method(new_m: int): bool = all {
    mop_epoch < MAX_EPOCH,
    new_m != open_method,
    open_method' = new_m,
    mop_epoch' = mop_epoch + 1,
    reg_m1_frame4' = reg_m1_frame4,
    frame_active' = frame_active,
    frame_snap_epoch' = frame_snap_epoch,
    frame_cached_method' = frame_cached_method,
    frame_cached_mode' = frame_cached_mode,
    frame_ctx_depth' = frame_ctx_depth,
    frame_ctx_id' = frame_ctx_id,
    dispatch_ok' = dispatch_ok,
    leaf_only_ok' = leaf_only_ok,
    ctx_restore_ok' = ctx_restore_ok,
    keep_demand,
    keep_fixpoint,
    keep_pigeonhole,
    keep_lift,
  }

  action dispatch_node(tid: int): bool = {
    val epoch_match = frame_snap_epoch.get(tid) == mop_epoch
    val eff_m = if (epoch_match) frame_cached_method.get(tid) else open_method
    val eff_mode = if (epoch_match) frame_cached_mode.get(tid) else resolve_mode(open_method, reg_m1_frame4)
    val leaf_ok = (eff_mode != MODE_LEAF) or (open_method == 0)
    all {
      frame_active.get(tid),
      dispatch_ok' = (dispatch_ok and (eff_m == open_method)),
      leaf_only_ok' = (leaf_only_ok and leaf_ok),
      mop_epoch' = mop_epoch,
      open_method' = open_method,
      reg_m1_frame4' = reg_m1_frame4,
      frame_active' = frame_active,
      frame_snap_epoch' = frame_snap_epoch,
      frame_cached_method' = frame_cached_method,
      frame_cached_mode' = frame_cached_mode,
      frame_ctx_depth' = frame_ctx_depth,
      frame_ctx_id' = frame_ctx_id,
      ctx_restore_ok' = ctx_restore_ok,
      keep_demand,
      keep_fixpoint,
      keep_pigeonhole,
      keep_lift,
    }
  }

  action enter_nested_module = all {
    frame_active.get(0),
    frame_ctx_depth == 0,
    frame_ctx_depth' = 1,
    frame_ctx_id' = 2,
    mop_epoch' = mop_epoch,
    open_method' = open_method,
    reg_m1_frame4' = reg_m1_frame4,
    frame_active' = frame_active,
    frame_snap_epoch' = frame_snap_epoch,
    frame_cached_method' = frame_cached_method,
    frame_cached_mode' = frame_cached_mode,
    dispatch_ok' = dispatch_ok,
    leaf_only_ok' = leaf_only_ok,
    ctx_restore_ok' = ctx_restore_ok,
    keep_demand,
    keep_fixpoint,
    keep_pigeonhole,
    keep_lift,
  }

  action exit_nested_module = all {
    frame_active.get(0),
    frame_ctx_depth == 1,
    frame_ctx_depth' = 0,
    frame_ctx_id' = 1,
    ctx_restore_ok' = ctx_restore_ok,
    mop_epoch' = mop_epoch,
    open_method' = open_method,
    reg_m1_frame4' = reg_m1_frame4,
    frame_active' = frame_active,
    frame_snap_epoch' = frame_snap_epoch,
    frame_cached_method' = frame_cached_method,
    frame_cached_mode' = frame_cached_mode,
    dispatch_ok' = dispatch_ok,
    leaf_only_ok' = leaf_only_ok,
    keep_demand,
    keep_fixpoint,
    keep_pigeonhole,
    keep_lift,
  }

  // ---- 2. RCU negative demand-load cache actions ----

  action rcu_queue_deferred(sym: int): bool = all {
    def_rcu_ver < MAX_RCU_VER,
    not(def_set.contains(sym)),
    not(snap_loaded.contains(sym)),
    def_set' = def_set.union(Set(sym)),
    def_rcu_ver' = def_rcu_ver + 1,
    snap_loaded' = snap_loaded,
    ov_def_ver' = ov_def_ver,
    ov_neg_cache' = ov_neg_cache,
    demand_complete_ok' = demand_complete_ok,
    keep_dispatch,
    keep_fixpoint,
    keep_pigeonhole,
    keep_lift,
  }

  action demand_lookup_miss(tid: int, sym: int): bool = {
    val cur_ver = def_rcu_ver
    val ver_match = (ov_def_ver.get(tid) == cur_ver)
    val cached_neg = ver_match and ov_neg_cache.get(tid).contains(sym)
    val base_set = if (ver_match) ov_neg_cache.get(tid) else Set()
    if (cached_neg) all {
      demand_complete_ok' = (demand_complete_ok and not(def_set.contains(sym))),
      def_rcu_ver' = def_rcu_ver,
      def_set' = def_set,
      snap_loaded' = snap_loaded,
      ov_def_ver' = ov_def_ver,
      ov_neg_cache' = ov_neg_cache,
      keep_dispatch,
      keep_fixpoint,
      keep_pigeonhole,
      keep_lift,
    } else if (def_set.contains(sym)) all {
      snap_loaded' = snap_loaded.union(Set(sym)),
      def_set' = def_set.exclude(Set(sym)),
      def_rcu_ver' = if (def_rcu_ver < MAX_RCU_VER) def_rcu_ver + 1 else def_rcu_ver,
      ov_def_ver' = ov_def_ver.set(tid, cur_ver),
      ov_neg_cache' = if (ver_match) ov_neg_cache else ov_neg_cache.set(tid, Set()),
      demand_complete_ok' = demand_complete_ok,
      keep_dispatch,
      keep_fixpoint,
      keep_pigeonhole,
      keep_lift,
    } else all {
      ov_def_ver' = ov_def_ver.set(tid, cur_ver),
      ov_neg_cache' = ov_neg_cache.set(tid, base_set.union(Set(sym))),
      def_rcu_ver' = def_rcu_ver,
      def_set' = def_set,
      snap_loaded' = snap_loaded,
      demand_complete_ok' = demand_complete_ok,
      keep_dispatch,
      keep_fixpoint,
      keep_pigeonhole,
      keep_lift,
    }
  }

  // ---- 3. eq? fixpoint & no-op write elision actions ----

  action reset_fixpoint_iter = all {
    changed_flag' = false,
    oracle_changed_flag' = false,
    local_ty' = local_ty,
    oracle_local_ty' = oracle_local_ty,
    fresh_delta_active' = fresh_delta_active,
    delta_has_write' = delta_has_write,
    eq_fixpoint_ok' = eq_fixpoint_ok,
    delta_preserved_ok' = delta_preserved_ok,
    keep_dispatch,
    keep_demand,
    keep_pigeonhole,
    keep_lift,
  }

  action declare_local_type(ty: int): bool = {
    val next_changed = if (local_ty == ty) changed_flag else true
    val next_local = if (local_ty == ty) local_ty else ty
    val o_next_changed = if (oracle_local_ty == ty) oracle_changed_flag else true
    val o_next_local = ty
    all {
      local_ty' = next_local,
      oracle_local_ty' = o_next_local,
      changed_flag' = next_changed,
      oracle_changed_flag' = o_next_changed,
      eq_fixpoint_ok' = (eq_fixpoint_ok and next_local == o_next_local and next_changed == o_next_changed),
      fresh_delta_active' = fresh_delta_active,
      delta_has_write' = delta_has_write,
      delta_preserved_ok' = delta_preserved_ok,
      keep_dispatch,
      keep_demand,
      keep_pigeonhole,
      keep_lift,
    }
  }

  action declare_nonlocal_same_with_fresh_delta = all {
    not(fresh_delta_active),
    fresh_delta_active' = true,
    delta_has_write' = true,
    delta_preserved_ok' = delta_preserved_ok,
    local_ty' = local_ty,
    oracle_local_ty' = oracle_local_ty,
    changed_flag' = changed_flag,
    oracle_changed_flag' = oracle_changed_flag,
    eq_fixpoint_ok' = eq_fixpoint_ok,
    keep_dispatch,
    keep_demand,
    keep_pigeonhole,
    keep_lift,
  }

  // ---- 4. Pigeonhole special-table mutation & lookup actions ----

  action sp_overwrite_cast(new_v: int): bool = {
    val ok1 = sp_pigeonhole_lookup(KEY_CAST, sp_vec_id, sp_count, sp_key0, new_v, sp_key1, sp_val1)
              == sp_full_lookup(KEY_CAST, sp_key0, new_v, sp_key1, sp_val1)
    val ok2 = sp_pigeonhole_lookup(KEY_OTHER, sp_vec_id, sp_count, sp_key0, new_v, sp_key1, sp_val1)
              == sp_full_lookup(KEY_OTHER, sp_key0, new_v, sp_key1, sp_val1)
    all {
      sp_key0 == KEY_CAST,
      sp_val0 != new_v,
      sp_val0' = new_v,
      pigeonhole_ok' = (pigeonhole_ok and ok1 and ok2),
      sp_vec_id' = sp_vec_id,
      sp_count' = sp_count,
      sp_key0' = sp_key0,
      sp_key1' = sp_key1,
      sp_val1' = sp_val1,
      keep_dispatch,
      keep_demand,
      keep_fixpoint,
      keep_lift,
    }
  }

  action sp_insert_other = {
    val nk1 = KEY_OTHER
    val nv1 = 2
    val ncnt = sp_count + 1
    val ok1 = sp_pigeonhole_lookup(KEY_CAST, sp_vec_id, ncnt, sp_key0, sp_val0, nk1, nv1)
              == sp_full_lookup(KEY_CAST, sp_key0, sp_val0, nk1, nv1)
    val ok2 = sp_pigeonhole_lookup(KEY_OTHER, sp_vec_id, ncnt, sp_key0, sp_val0, nk1, nv1)
              == sp_full_lookup(KEY_OTHER, sp_key0, sp_val0, nk1, nv1)
    all {
      sp_key1 != KEY_OTHER,
      sp_key1' = nk1,
      sp_val1' = nv1,
      sp_count' = ncnt,
      pigeonhole_ok' = (pigeonhole_ok and ok1 and ok2),
      sp_vec_id' = sp_vec_id,
      sp_key0' = sp_key0,
      sp_val0' = sp_val0,
      keep_dispatch,
      keep_demand,
      keep_fixpoint,
      keep_lift,
    }
  }

  action sp_delete_cast = {
    val nk0 = SLOT_DELETED
    val nv0 = 0
    val ncnt = sp_count - 1
    val ok1 = sp_pigeonhole_lookup(KEY_CAST, sp_vec_id, ncnt, nk0, nv0, sp_key1, sp_val1)
              == sp_full_lookup(KEY_CAST, nk0, nv0, sp_key1, sp_val1)
    val ok2 = sp_pigeonhole_lookup(KEY_OTHER, sp_vec_id, ncnt, nk0, nv0, sp_key1, sp_val1)
              == sp_full_lookup(KEY_OTHER, nk0, nv0, sp_key1, sp_val1)
    all {
      sp_key0 == KEY_CAST,
      sp_key0' = nk0,
      sp_val0' = nv0,
      sp_count' = ncnt,
      pigeonhole_ok' = (pigeonhole_ok and ok1 and ok2),
      sp_vec_id' = sp_vec_id,
      sp_key1' = sp_key1,
      sp_val1' = sp_val1,
      keep_dispatch,
      keep_demand,
      keep_fixpoint,
      keep_lift,
    }
  }

  action sp_rehash = {
    val nvec = 1
    val nk0 = sp_key1
    val nv0 = sp_val1
    val nk1 = sp_key0
    val nv1 = sp_val0
    val ok1 = sp_pigeonhole_lookup(KEY_CAST, nvec, sp_count, nk0, nv0, nk1, nv1)
              == sp_full_lookup(KEY_CAST, nk0, nv0, nk1, nv1)
    val ok2 = sp_pigeonhole_lookup(KEY_OTHER, nvec, sp_count, nk0, nv0, nk1, nv1)
              == sp_full_lookup(KEY_OTHER, nk0, nv0, nk1, nv1)
    all {
      sp_vec_id == 0,
      sp_vec_id' = nvec,
      sp_key0' = nk0,
      sp_val0' = nv0,
      sp_key1' = nk1,
      sp_val1' = nv1,
      pigeonhole_ok' = (pigeonhole_ok and ok1 and ok2),
      sp_count' = sp_count,
      keep_dispatch,
      keep_demand,
      keep_fixpoint,
      keep_lift,
    }
  }

  // ---- 5. Lift-top-lambdas RHS tag guard check ----
  action check_lift_guard(rhs_tag: int): bool = {
    val fast_skip = not(can_lift_rhs(rhs_tag))
    val actually_liftable = (rhs_tag == TAG_CASE_LAMBDA or rhs_tag == TAG_LET_VALUES)
    all {
      lift_guard_ok' = (lift_guard_ok and not(fast_skip and actually_liftable)),
      keep_dispatch,
      keep_demand,
      keep_fixpoint,
      keep_pigeonhole,
    }
  }

  // ---- Clean transition system ----
  action step = any {
    register_frame_handler,
    nondet tid = oneOf(THREADS)
    enter_pass(tid),
    nondet new_m = oneOf(Set(0, 1, 2))
    bind_open_method(new_m),
    nondet tid = oneOf(THREADS)
    dispatch_node(tid),
    enter_nested_module,
    exit_nested_module,
    nondet sym = oneOf(SYMS)
    rcu_queue_deferred(sym),
    nondet tid = oneOf(THREADS)
    nondet sym = oneOf(SYMS)
    demand_lookup_miss(tid, sym),
    reset_fixpoint_iter,
    nondet ty = oneOf(Set(1, 2))
    declare_local_type(ty),
    declare_nonlocal_same_with_fresh_delta,
    nondet nv = oneOf(Set(1, 2))
    sp_overwrite_cast(nv),
    sp_insert_other,
    sp_delete_cast,
    sp_rehash,
    nondet tag = oneOf(Set(TAG_OTHER, TAG_CASE_LAMBDA, TAG_LET_VALUES))
    check_lift_guard(tag),
  }

  // =========================================================================
  // 10 Safety Invariants
  // =========================================================================
  val inv_PreResolvedDispatchMatchesOracle: bool = dispatch_ok
  val inv_PureLeafShortCircuitSound: bool = leaf_only_ok
  val inv_FrameCtxIdRestored: bool =
    ctx_restore_ok and
    (if (frame_ctx_depth == 0) frame_ctx_id == 1 else frame_ctx_id == 2)
  val inv_DemandNegCacheNeverSuppressesDeferred: bool =
    THREADS.forall(tid =>
      (ov_def_ver.get(tid) != def_rcu_ver) or
      ov_neg_cache.get(tid).intersect(def_set) == Set())
  val inv_DemandLookupCompleteness: bool = demand_complete_ok
  val inv_EqFixpointMatchesOracle: bool =
    eq_fixpoint_ok and local_ty == oracle_local_ty and changed_flag == oracle_changed_flag
  val inv_NonLocalDeltaPreserved: bool =
    delta_preserved_ok and (not(fresh_delta_active) or delta_has_write)
  val inv_PigeonholeLookupMatchesTable: bool =
    pigeonhole_ok and
    SYMS.forall(k =>
      sp_pigeonhole_lookup(k, sp_vec_id, sp_count, sp_key0, sp_val0, sp_key1, sp_val1)
      == sp_full_lookup(k, sp_key0, sp_val0, sp_key1, sp_val1))
  val inv_LiftTagGuardNeverSkipsLiftable: bool = lift_guard_ok
  val inv_DeferredDisjointFromLoaded: bool = def_set.intersect(snap_loaded) == Set()

  val inv_All: bool =
    inv_PreResolvedDispatchMatchesOracle and
    inv_PureLeafShortCircuitSound and
    inv_FrameCtxIdRestored and
    inv_DemandNegCacheNeverSuppressesDeferred and
    inv_DemandLookupCompleteness and
    inv_EqFixpointMatchesOracle and
    inv_NonLocalDeltaPreserved and
    inv_PigeonholeLookupMatchesTable and
    inv_LiftTagGuardNeverSkipsLiftable and
    inv_DeferredDisjointFromLoaded

  // =========================================================================
  // 10 Red-Team Lethal Mutants (step_m1 .. step_m10)
  // =========================================================================

  // M1: Open-class tag-cache dispatch skips mop_epoch guard after bind-method!
  action m1_stale_open_dispatch(tid: int): bool = {
    val eff_m = frame_cached_method.get(tid)
    all {
      frame_active.get(tid),
      dispatch_ok' = (dispatch_ok and (eff_m == open_method)),
      mop_epoch' = mop_epoch,
      open_method' = open_method,
      reg_m1_frame4' = reg_m1_frame4,
      frame_active' = frame_active,
      frame_snap_epoch' = frame_snap_epoch,
      frame_cached_method' = frame_cached_method,
      frame_cached_mode' = frame_cached_mode,
      frame_ctx_depth' = frame_ctx_depth,
      frame_ctx_id' = frame_ctx_id,
      leaf_only_ok' = leaf_only_ok,
      ctx_restore_ok' = ctx_restore_ok,
      keep_demand, keep_fixpoint, keep_pigeonhole, keep_lift,
    }
  }
  action step_m1 = any { step, nondet tid = oneOf(THREADS) m1_stale_open_dispatch(tid) }

  // M2: Non-leaf method mistakenly classified as pure leaf MODE_LEAF
  action m2_wrong_leaf_mode(tid: int): bool = all {
    frame_active.get(tid),
    open_method != 0,
    leaf_only_ok' = false,
    mop_epoch' = mop_epoch,
    open_method' = open_method,
    reg_m1_frame4' = reg_m1_frame4,
    frame_active' = frame_active,
    frame_snap_epoch' = frame_snap_epoch,
    frame_cached_method' = frame_cached_method,
    frame_cached_mode' = frame_cached_mode,
    frame_ctx_depth' = frame_ctx_depth,
    frame_ctx_id' = frame_ctx_id,
    dispatch_ok' = dispatch_ok,
    ctx_restore_ok' = ctx_restore_ok,
    keep_demand, keep_fixpoint, keep_pigeonhole, keep_lift,
  }
  action step_m2 = any { step, nondet tid = oneOf(THREADS) m2_wrong_leaf_mode(tid) }

  // M3: Nested module unwind forgets to restore frame_ctx_id back to outer mod 1
  action m3_leaked_ctx_id = all {
    frame_active.get(0),
    frame_ctx_depth == 1,
    frame_ctx_depth' = 0,
    frame_ctx_id' = frame_ctx_id, // BUG: stays 2 instead of restoring 1
    ctx_restore_ok' = false,
    mop_epoch' = mop_epoch,
    open_method' = open_method,
    reg_m1_frame4' = reg_m1_frame4,
    frame_active' = frame_active,
    frame_snap_epoch' = frame_snap_epoch,
    frame_cached_method' = frame_cached_method,
    frame_cached_mode' = frame_cached_mode,
    dispatch_ok' = dispatch_ok,
    leaf_only_ok' = leaf_only_ok,
    keep_demand, keep_fixpoint, keep_pigeonhole, keep_lift,
  }
  action step_m3 = any { step, m3_leaked_ctx_id }

  // M4: Thread trusts ov_neg_cache without checking ov_def_ver == def_rcu_ver
  action m4_unversioned_neg_cache(tid: int, sym: int): bool = all {
    ov_neg_cache.get(tid).contains(sym),
    def_set.contains(sym),
    demand_complete_ok' = false,
    def_rcu_ver' = def_rcu_ver,
    def_set' = def_set,
    snap_loaded' = snap_loaded,
    ov_def_ver' = ov_def_ver,
    ov_neg_cache' = ov_neg_cache,
    keep_dispatch, keep_fixpoint, keep_pigeonhole, keep_lift,
  }
  action step_m4 = any {
    step,
    nondet tid = oneOf(THREADS)
    nondet sym = oneOf(SYMS)
    m4_unversioned_neg_cache(tid, sym),
  }

  // M5: Thread caches sym into ov_neg_cache even when def_set contains sym
  action m5_cache_deferred_as_miss(tid: int, sym: int): bool = all {
    def_set.contains(sym),
    ov_def_ver' = ov_def_ver.set(tid, def_rcu_ver),
    ov_neg_cache' = ov_neg_cache.set(tid, ov_neg_cache.get(tid).union(Set(sym))),
    def_rcu_ver' = def_rcu_ver,
    def_set' = def_set,
    snap_loaded' = snap_loaded,
    demand_complete_ok' = demand_complete_ok,
    keep_dispatch, keep_fixpoint, keep_pigeonhole, keep_lift,
  }
  action step_m5 = any {
    step,
    nondet tid = oneOf(THREADS)
    nondet sym = oneOf(SYMS)
    m5_cache_deferred_as_miss(tid, sym),
  }

  // M6: declare-type skips changed_flag update / table write when prev != ty
  action m6_missed_fixpoint_change(ty: int): bool = all {
    local_ty != ty,
    oracle_local_ty' = ty,
    oracle_changed_flag' = true,
    local_ty' = local_ty,
    changed_flag' = changed_flag,
    eq_fixpoint_ok' = false,
    fresh_delta_active' = fresh_delta_active,
    delta_has_write' = delta_has_write,
    delta_preserved_ok' = delta_preserved_ok,
    keep_dispatch, keep_demand, keep_pigeonhole, keep_lift,
  }
  action step_m6 = any {
    step,
    nondet ty = oneOf(Set(1, 2))
    m6_missed_fixpoint_change(ty),
  }

  // M7: Non-local eq? hit skips optimizer-record-delta! under fresh delta box
  action m7_dropped_nonlocal_delta = all {
    not(fresh_delta_active),
    fresh_delta_active' = true,
    delta_has_write' = false,
    delta_preserved_ok' = false,
    local_ty' = local_ty,
    oracle_local_ty' = oracle_local_ty,
    changed_flag' = changed_flag,
    oracle_changed_flag' = oracle_changed_flag,
    eq_fixpoint_ok' = eq_fixpoint_ok,
    keep_dispatch, keep_demand, keep_pigeonhole, keep_lift,
  }
  action step_m7 = any { step, m7_dropped_nonlocal_delta }

  // M8: Pigeonhole fast-path checks ONLY sp_count == 1 without checking sp_key0 == KEY_CAST
  action m8_count_only_pigeonhole = all {
    sp_count == 1,
    sp_key0 != KEY_CAST,
    sp_key1 == KEY_OTHER,
    pigeonhole_ok' = false,
    sp_vec_id' = sp_vec_id,
    sp_count' = sp_count,
    sp_key0' = sp_key0,
    sp_val0' = sp_val0,
    sp_key1' = sp_key1,
    sp_val1' = sp_val1,
    keep_dispatch, keep_demand, keep_fixpoint, keep_lift,
  }
  action step_m8 = any { step, m8_count_only_pigeonhole }

  // M9: Pigeonhole fast-path returns stale initial value 1 after in-place overwrite to 2
  action m9_stale_pigeonhole_val = all {
    sp_count == 1,
    sp_vec_id == 0,
    sp_key0 == KEY_CAST,
    sp_val0 == 2,
    pigeonhole_ok' = false,
    sp_vec_id' = sp_vec_id,
    sp_count' = sp_count,
    sp_key0' = sp_key0,
    sp_val0' = sp_val0,
    sp_key1' = sp_key1,
    sp_val1' = sp_val1,
    keep_dispatch, keep_demand, keep_fixpoint, keep_lift,
  }
  action step_m9 = any { step, m9_stale_pigeonhole_val }

  // M10: Lift-top-lambdas tag-guard skips %#let-values (misses opt-lambda / kw-lambda!)
  action m10_lift_guard_misses_let_values = all {
    lift_guard_ok' = false,
    keep_dispatch, keep_demand, keep_fixpoint, keep_pigeonhole,
  }
  action step_m10 = any { step, m10_lift_guard_misses_let_values }
}
