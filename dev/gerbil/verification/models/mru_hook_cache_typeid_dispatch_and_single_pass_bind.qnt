// Formal verification model (Model 53):
//   1. Coherent Whole-Chain MRU Direct-Hook Mode Cache (`%%ref` / `%%app`)
//      with local-context Bloom bypass, mark-subst guard, alias non-caching,
//      source-mutation invalidation, and epoch-reset coherence.
//   2. Exact `##type-id` symbol dispatch vs exact descriptor equality
//      (preserving subclass non-aliasing and non-structure rejection).
//   3. Zero-throwaway-allocation single-pass `core-quote-syntax/env` and
//      `core-identifier-key/env` (preserving mark cancellation and `syntax-quote` sealing).
//   4. Single-pass syntax unwrapping and fused bind+quote for `let-values`,
//      `letrec-values`, and `lambda` (preserving evaluation/binding order,
//      improper rest binders, `#f` ignored binders, and malformed rejection).

module mru_hook_cache_typeid_dispatch_and_single_pass_bind {

  // =========================================================================
  // 1. State Variables (Compact, Bounded, Orthogonal for Exhaustive TLC BFS)
  // =========================================================================

  // Global epoch and source-module version
  var global_epoch: int        // 0..2
  var src_mut_ver: int         // 0..3

  // Source module bindings for '%%ref and '%%app
  // Values: "dotted" | "rename" | "custom" | "alias" | "none"
  var src_ref_bind: str
  var src_app_bind: str
  // Alias target binding (if src_ref_bind == "alias")
  var alias_target_bind: str   // "dotted" | "custom"

  // Thread-private MRU slot 0 state (for source module)
  var mru_epoch: int           // 0..2
  var mru_ver: int             // 0..3
  // Cached hook modes: "uncomputed" | "dotted" | "rename" | "custom"
  var mru_ref_mode: str
  var mru_app_mode: str

  // Last observed violation flags (set when an action or mutant violates a property)
  var hook_oracle_mismatch: bool
  var local_shadow_bypassed: bool
  var mark_subst_bypassed: bool
  var alias_cached_direct: bool
  var hook_invalidation_missed: bool
  var epoch_reset_missed: bool
  var typeid_mismatch: bool
  var quote_key_mismatch: bool
  var single_pass_order_mismatch: bool
  var cache_writeback_stale: bool

  // =========================================================================
  // 2. Pure Oracles
  // =========================================================================

  // Exact direct-hook mode of a non-alias binding
  pure def direct_mode_of(bind: str): str =
    if (bind == "dotted") "dotted"
    else if (bind == "rename") "rename"
    else "custom"

  // Ground-truth oracle for resolving direct-hook mode in (kind, phi, local_shadow,
  // snap_fresh, mark_has_subst, mark_phi_nonzero, bind, alias_target).
  // Returns "dotted" | "rename" | "fallback".
  pure def oracle_hook_mode(
    phi_zero: bool,
    local_shadow: bool,
    mark_has_subst: bool,
    mark_phi_nonzero: bool,
    bind: str,
    alias_tgt: str
  ): str =
    if (not(phi_zero)) "fallback"
    else if (mark_has_subst or mark_phi_nonzero) "fallback"
    else if (local_shadow) "fallback"
    else if (bind == "dotted") "dotted"
    else if (bind == "rename") "rename"
    else if (bind == "alias") (if (alias_tgt == "dotted") "dotted" else "fallback")
    else "fallback"

  // Exact descriptor oracle vs `##type-id` exact dispatch oracle
  // `obj_kind`: "non_struct" | "ast" | "ast_sub" | "wrap" | "id_wrap" | "quote" | "local_ctx" | "other_struct"
  pure def oracle_type_class(obj_kind: str): str =
    if (obj_kind == "ast") "ast"
    else if (obj_kind == "wrap") "wrap"
    else if (obj_kind == "id_wrap") "id_wrap"
    else if (obj_kind == "quote") "quote"
    else if (obj_kind == "local_ctx") "local_ctx"
    else "other"

  pure def typeid_dispatch(obj_kind: str, buggy_sub_conflate: bool): str =
    if (obj_kind == "non_struct") "other"
    else if (obj_kind == "ast") "ast"
    else if (obj_kind == "ast_sub") (if (buggy_sub_conflate) "ast" else "other")
    else if (obj_kind == "wrap") "wrap"
    else if (obj_kind == "id_wrap") "id_wrap"
    else if (obj_kind == "quote") "quote"
    else if (obj_kind == "local_ctx") "local_ctx"
    else "other"

  // Ground-truth oracle for `core-quote-syntax/env` and `core-identifier-key/env`
  // `stx_kind`: "sym" | "ast_sym" | "wrap_m1" | "wrap_cancel_m1" | "id_wrap_m1" | "quote_sealed"
  // `env_mark`: "none" | "m1" | "m2"
  pure def oracle_quote_marks(stx_kind: str, env_mark: str): str =
    if (stx_kind == "quote_sealed") "sealed"
    else if (stx_kind == "sym" or stx_kind == "ast_sym") env_mark
    else if (stx_kind == "wrap_m1") (
      if (env_mark == "none") "m1"
      else if (env_mark == "m1") "none"  // mark cancellation!
      else "m1_m2"
    )
    else if (stx_kind == "wrap_cancel_m1") env_mark
    else if (stx_kind == "id_wrap_m1") (
      if (env_mark == "none") "m1"
      else if (env_mark == "m1") "none"
      else "m1_m2"
    )
    else "err"

  // Ground-truth oracle for single-pass let-values / letrec-values / lambda
  // `form`: "let_values" | "letrec_values" | "lambda"
  // `shape`: "empty" | "single" | "multi" | "improper_rest" | "ignored_false" | "malformed"
  pure def oracle_bind_outcome(form: str, shape: str): str =
    if (shape == "malformed") "syntax_error"
    else if (form == "let_values") "rhs_outer_then_bind_new_then_body"
    else if (form == "letrec_values") "bind_new_then_rhs_new_then_body"
    else "bind_new_then_body"

  // =========================================================================
  // 3. Init
  // =========================================================================

  action init = all {
    global_epoch' = 0,
    src_mut_ver' = 0,
    src_ref_bind' = "dotted",
    src_app_bind' = "dotted",
    alias_target_bind' = "dotted",
    mru_epoch' = 0,
    mru_ver' = 0,
    mru_ref_mode' = "uncomputed",
    mru_app_mode' = "uncomputed",
    hook_oracle_mismatch' = false,
    local_shadow_bypassed' = false,
    mark_subst_bypassed' = false,
    alias_cached_direct' = false,
    hook_invalidation_missed' = false,
    epoch_reset_missed' = false,
    typeid_mismatch' = false,
    quote_key_mismatch' = false,
    single_pass_order_mismatch' = false,
    cache_writeback_stale' = false,
  }

  // =========================================================================
  // 4. Correct Sub-Actions
  // =========================================================================

  // Sub-action A: Coherent MRU hook-mode lookup & lazy population
  action step_hook_lookup(
    ignore_local_shadow: bool,
    ignore_mark_subst: bool,
    cache_alias_direct: bool,
    skip_snap_ver_guard: bool
  ): bool = {
    nondet is_ref = oneOf(Set(true, false))
    nondet phi_zero = oneOf(Set(true, false))
    nondet local_shadow = oneOf(Set(true, false))
    nondet snap_fresh = oneOf(Set(true, false))
    nondet mark_has_subst = oneOf(Set(true, false))
    nondet mark_phi_nonzero = oneOf(Set(true, false))
    nondet concurrent_mut = oneOf(Set(true, false))

    val raw_bind = if (is_ref) src_ref_bind else src_app_bind
    // Epoch prepare
    val ep_stale = mru_epoch != global_epoch
    val eff_mru_ver = if (ep_stale) src_mut_ver else mru_ver
    val ver_stale = eff_mru_ver != src_mut_ver
    val cur_ref = if (ep_stale or ver_stale) "uncomputed" else mru_ref_mode
    val cur_app = if (ep_stale or ver_stale) "uncomputed" else mru_app_mode
    val cur_mode = if (is_ref) cur_ref else cur_app

    // Guard checks before consulting MRU hook mode
    val bloom_bypass_ok =
      if (ignore_local_shadow) true
      else (not(local_shadow) and snap_fresh)
    val marks_ok =
      if (ignore_mark_subst) not(mark_phi_nonzero)
      else (not(mark_has_subst) and not(mark_phi_nonzero))

    val can_use_mru = phi_zero and bloom_bypass_ok and marks_ok

    // If MRU mode is uncomputed, compute from raw_bind
    val computed_mode =
      if (raw_bind == "alias") (
        if (cache_alias_direct and alias_target_bind == "dotted") "dotted"
        else "custom"
      ) else direct_mode_of(raw_bind)

    // Snapshot version guard during concurrent mutation on writeback (strictly monotonic version)
    val did_concurrent_mut = concurrent_mut and (src_mut_ver < 3)
    val next_src_ver = if (did_concurrent_mut) src_mut_ver + 1 else src_mut_ver
    val next_raw_bind = if (did_concurrent_mut) "custom" else raw_bind
    val writeback_allowed =
      if (skip_snap_ver_guard) true
      else (next_src_ver == src_mut_ver)

    val stored_mode =
      if (can_use_mru and cur_mode == "uncomputed" and writeback_allowed) computed_mode
      else cur_mode

    val returned_mode =
      if (not(can_use_mru)) "fallback"
      else if (cur_mode == "dotted" or cur_mode == "rename") cur_mode
      else if (cur_mode == "custom") "fallback"
      else if (computed_mode == "dotted" or computed_mode == "rename") computed_mode
      else "fallback"

    // Ground-truth oracle (evaluated at the call's pre-mutation state)
    val expected = oracle_hook_mode(
      phi_zero, local_shadow, mark_has_subst, mark_phi_nonzero, raw_bind, alias_target_bind
    )

    // Wait: fallback is always conservative (sound), whereas returning a direct mode
    // that disagrees with oracle is a soundness bug!
    val bad_oracle =
      (returned_mode == "dotted" or returned_mode == "rename") and (returned_mode != expected)
    val bad_local =
      local_shadow and (returned_mode == "dotted" or returned_mode == "rename")
    val bad_mark =
      (mark_has_subst or mark_phi_nonzero) and (returned_mode == "dotted" or returned_mode == "rename")
    val bad_alias =
      (raw_bind == "alias") and (stored_mode == "dotted" or stored_mode == "rename")
    val bad_writeback =
      did_concurrent_mut and can_use_mru and cur_mode == "uncomputed" and writeback_allowed and (stored_mode != "uncomputed")

    all {
      global_epoch' = global_epoch,
      src_mut_ver' = next_src_ver,
      src_ref_bind' = if (is_ref) next_raw_bind else src_ref_bind,
      src_app_bind' = if (not(is_ref)) next_raw_bind else src_app_bind,
      alias_target_bind' = alias_target_bind,
      mru_epoch' = global_epoch,
      mru_ver' = if (ep_stale or ver_stale) src_mut_ver else mru_ver,
      mru_ref_mode' = if (is_ref) stored_mode else cur_ref,
      mru_app_mode' = if (not(is_ref)) stored_mode else cur_app,
      hook_oracle_mismatch' = (hook_oracle_mismatch or bad_oracle),
      local_shadow_bypassed' = (local_shadow_bypassed or bad_local),
      mark_subst_bypassed' = (mark_subst_bypassed or bad_mark),
      alias_cached_direct' = (alias_cached_direct or bad_alias),
      hook_invalidation_missed' = hook_invalidation_missed,
      epoch_reset_missed' = epoch_reset_missed,
      typeid_mismatch' = typeid_mismatch,
      quote_key_mismatch' = quote_key_mismatch,
      single_pass_order_mismatch' = single_pass_order_mismatch,
      cache_writeback_stale' = (cache_writeback_stale or bad_writeback),
    }
  }

  // Sub-action B: Source-module mutation (`core-context-put!` on '%%ref, '%%app, or other)
  action step_source_put(forget_hook_reset: bool): bool = all {
    src_mut_ver < 3,
    {
      nondet key_kind = oneOf(Set("ref", "app", "other"))
      nondet new_bind = oneOf(Set("dotted", "rename", "custom", "alias", "none"))
      val prev_ver = src_mut_ver
      val next_ver = src_mut_ver + 1
      val mru_consecutive = (mru_epoch == global_epoch) and (mru_ver == prev_ver)

      val next_ref_mode =
        if (not(mru_consecutive)) mru_ref_mode
        else if (key_kind == "ref") (if (forget_hook_reset) mru_ref_mode else "uncomputed")
        else mru_ref_mode

      val next_app_mode =
        if (not(mru_consecutive)) mru_app_mode
        else if (key_kind == "app") (if (forget_hook_reset) mru_app_mode else "uncomputed")
        else mru_app_mode

      val missed_inv =
        mru_consecutive and (
          (key_kind == "ref" and next_ref_mode != "uncomputed") or
          (key_kind == "app" and next_app_mode != "uncomputed")
        )

      all {
        global_epoch' = global_epoch,
        src_mut_ver' = next_ver,
        src_ref_bind' = if (key_kind == "ref") new_bind else src_ref_bind,
        src_app_bind' = if (key_kind == "app") new_bind else src_app_bind,
        alias_target_bind' = if (key_kind == "other") (if (alias_target_bind == "dotted") "custom" else "dotted") else alias_target_bind,
        mru_epoch' = mru_epoch,
        mru_ver' = if (mru_consecutive) next_ver else mru_ver,
        mru_ref_mode' = next_ref_mode,
        mru_app_mode' = next_app_mode,
        hook_oracle_mismatch' = hook_oracle_mismatch,
        local_shadow_bypassed' = local_shadow_bypassed,
        mark_subst_bypassed' = mark_subst_bypassed,
        alias_cached_direct' = alias_cached_direct,
        hook_invalidation_missed' = (hook_invalidation_missed or missed_inv),
        epoch_reset_missed' = epoch_reset_missed,
        typeid_mismatch' = typeid_mismatch,
        quote_key_mismatch' = quote_key_mismatch,
        single_pass_order_mismatch' = single_pass_order_mismatch,
        cache_writeback_stale' = cache_writeback_stale,
      }
    }
  }

  // Sub-action C: Out-of-band / cross-thread `mut-ver` refresh
  action step_mru_refresh(forget_refresh_reset: bool): bool = {
    val ver_mismatch = (mru_ver != src_mut_ver)
    val next_ref = if (ver_mismatch and not(forget_refresh_reset)) "uncomputed" else mru_ref_mode
    val next_app = if (ver_mismatch and not(forget_refresh_reset)) "uncomputed" else mru_app_mode
    val missed_refresh =
      ver_mismatch and (next_ref != "uncomputed" or next_app != "uncomputed")
    all {
      global_epoch' = global_epoch,
      src_mut_ver' = src_mut_ver,
      src_ref_bind' = src_ref_bind,
      src_app_bind' = src_app_bind,
      alias_target_bind' = alias_target_bind,
      mru_epoch' = mru_epoch,
      mru_ver' = src_mut_ver,
      mru_ref_mode' = next_ref,
      mru_app_mode' = next_app,
      hook_oracle_mismatch' = hook_oracle_mismatch,
      local_shadow_bypassed' = local_shadow_bypassed,
      mark_subst_bypassed' = mark_subst_bypassed,
      alias_cached_direct' = alias_cached_direct,
      hook_invalidation_missed' = (hook_invalidation_missed or missed_refresh),
      epoch_reset_missed' = epoch_reset_missed,
      typeid_mismatch' = typeid_mismatch,
      quote_key_mismatch' = quote_key_mismatch,
      single_pass_order_mismatch' = single_pass_order_mismatch,
      cache_writeback_stale' = (cache_writeback_stale or missed_refresh),
    }
  }

  // Sub-action D: Global epoch bump & thread-cache reset
  action step_epoch_bump_and_reset(forget_epoch_reset: bool): bool = all {
    global_epoch < 2,
    {
      val next_ep = global_epoch + 1
      val next_ref = if (forget_epoch_reset) mru_ref_mode else "uncomputed"
      val next_app = if (forget_epoch_reset) mru_app_mode else "uncomputed"
      val missed_ep = (next_ref != "uncomputed" or next_app != "uncomputed")
      all {
        global_epoch' = next_ep,
        src_mut_ver' = src_mut_ver,
        src_ref_bind' = src_ref_bind,
        src_app_bind' = src_app_bind,
        alias_target_bind' = alias_target_bind,
        mru_epoch' = next_ep,
        mru_ver' = src_mut_ver,
        mru_ref_mode' = next_ref,
        mru_app_mode' = next_app,
        hook_oracle_mismatch' = hook_oracle_mismatch,
        local_shadow_bypassed' = local_shadow_bypassed,
        mark_subst_bypassed' = mark_subst_bypassed,
        alias_cached_direct' = alias_cached_direct,
        hook_invalidation_missed' = hook_invalidation_missed,
        epoch_reset_missed' = (epoch_reset_missed or missed_ep),
        typeid_mismatch' = typeid_mismatch,
        quote_key_mismatch' = quote_key_mismatch,
        single_pass_order_mismatch' = single_pass_order_mismatch,
        cache_writeback_stale' = cache_writeback_stale,
      }
    }
  }

  // Sub-action E: Exact `##type-id` dispatch & zero-alloc quote/key equivalence
  action step_typeid_and_quote_check(
    buggy_sub_conflate: bool,
    buggy_quote_unsealed: bool
  ): bool = {
    nondet obj_kind = oneOf(Set("non_struct", "ast", "ast_sub", "wrap", "id_wrap", "quote", "local_ctx", "other_struct"))
    nondet stx_kind = oneOf(Set("sym", "ast_sym", "wrap_m1", "wrap_cancel_m1", "id_wrap_m1", "quote_sealed"))
    nondet env_mark = oneOf(Set("none", "m1", "m2"))

    val tid_res = typeid_dispatch(obj_kind, buggy_sub_conflate)
    val tid_exp = oracle_type_class(obj_kind)
    val bad_tid = tid_res != tid_exp

    val q_exp = oracle_quote_marks(stx_kind, env_mark)
    val q_res =
      if (buggy_quote_unsealed and stx_kind == "quote_sealed") env_mark
      else q_exp
    val bad_q = q_res != q_exp

    all {
      global_epoch' = global_epoch,
      src_mut_ver' = src_mut_ver,
      src_ref_bind' = src_ref_bind,
      src_app_bind' = src_app_bind,
      alias_target_bind' = alias_target_bind,
      mru_epoch' = mru_epoch,
      mru_ver' = mru_ver,
      mru_ref_mode' = mru_ref_mode,
      mru_app_mode' = mru_app_mode,
      hook_oracle_mismatch' = hook_oracle_mismatch,
      local_shadow_bypassed' = local_shadow_bypassed,
      mark_subst_bypassed' = mark_subst_bypassed,
      alias_cached_direct' = alias_cached_direct,
      hook_invalidation_missed' = hook_invalidation_missed,
      epoch_reset_missed' = epoch_reset_missed,
      typeid_mismatch' = (typeid_mismatch or bad_tid),
      quote_key_mismatch' = (quote_key_mismatch or bad_q),
      single_pass_order_mismatch' = single_pass_order_mismatch,
      cache_writeback_stale' = cache_writeback_stale,
    }
  }

  // Sub-action F: Single-pass `let-values` / `letrec-values` / `lambda` order equivalence
  action step_single_pass_bind_check(buggy_let_bind_before_rhs: bool): bool = {
    nondet form = oneOf(Set("let_values", "letrec_values", "lambda"))
    nondet shape = oneOf(Set("empty", "single", "multi", "improper_rest", "ignored_false", "malformed"))
    val exp = oracle_bind_outcome(form, shape)
    val got =
      if (shape == "malformed") "syntax_error"
      else if (form == "let_values" and buggy_let_bind_before_rhs and shape != "empty")
        "bind_new_then_rhs_new_then_body"
      else exp
    val bad_order = got != exp

    all {
      global_epoch' = global_epoch,
      src_mut_ver' = src_mut_ver,
      src_ref_bind' = src_ref_bind,
      src_app_bind' = src_app_bind,
      alias_target_bind' = alias_target_bind,
      mru_epoch' = mru_epoch,
      mru_ver' = mru_ver,
      mru_ref_mode' = mru_ref_mode,
      mru_app_mode' = mru_app_mode,
      hook_oracle_mismatch' = hook_oracle_mismatch,
      local_shadow_bypassed' = local_shadow_bypassed,
      mark_subst_bypassed' = mark_subst_bypassed,
      alias_cached_direct' = alias_cached_direct,
      hook_invalidation_missed' = hook_invalidation_missed,
      epoch_reset_missed' = epoch_reset_missed,
      typeid_mismatch' = typeid_mismatch,
      quote_key_mismatch' = quote_key_mismatch,
      single_pass_order_mismatch' = (single_pass_order_mismatch or bad_order),
      cache_writeback_stale' = cache_writeback_stale,
    }
  }

  // =========================================================================
  // 5. Nominal Step (All Protections Enabled)
  // =========================================================================

  action step = any {
    step_hook_lookup(false, false, false, false),
    step_source_put(false),
    step_mru_refresh(false),
    step_epoch_bump_and_reset(false),
    step_typeid_and_quote_check(false, false),
    step_single_pass_bind_check(false),
  }

  // =========================================================================
  // 6. 10 Red-Team Mutants (`step_m1` .. `step_m10`)
  // =========================================================================

  // M1: Ignore local-context Bloom/shadow check on hook lookup
  action step_m1 = any {
    step_hook_lookup(true, false, false, false),
    step_source_put(false),
  }

  // M2: Ignore non-empty mark.subst on enclosing macro marks
  action step_m2 = any {
    step_hook_lookup(false, true, false, false),
    step_source_put(false),
  }

  // M3: Chase alias-binding and cache direct mode in MRU slot
  action step_m3 = any {
    step_hook_lookup(false, false, true, false),
    step_source_put(false),
  }

  // M4: Source-put on '%%ref/'%%app forgets to invalidate cached hook mode
  action step_m4 = any {
    step_hook_lookup(false, false, false, false),
    step_source_put(true),
  }

  // M5: Epoch bump cache-reset forgets to reset hook modes
  action step_m5 = any {
    step_hook_lookup(false, false, false, false),
    step_epoch_bump_and_reset(true),
  }

  // M6: Out-of-band mut-ver refresh forgets to reset hook modes
  action step_m6 = any {
    step_hook_lookup(false, false, false, false),
    step_source_put(false),
    step_mru_refresh(true),
  }

  // M7: Type-id dispatch conflates subclass with exact base descriptor
  action step_m7 = step_typeid_and_quote_check(true, false)

  // M8: Zero-alloc quote skips syntax-quote sealing
  action step_m8 = step_typeid_and_quote_check(false, true)

  // M9: Single-pass let-values binds LHS before expanding RHS
  action step_m9 = step_single_pass_bind_check(true)

  // M10: Hook mode writeback omits snap-ver check under concurrent source mutation
  action step_m10 = any {
    step_hook_lookup(false, false, false, true),
    step_source_put(false),
  }

  // =========================================================================
  // 7. 10 Formal Invariants
  // =========================================================================

  val inv_MruHookModeMatchesOracle = not(hook_oracle_mismatch)
  val inv_LocalShadowNeverBypassed = not(local_shadow_bypassed)
  val inv_MarksSubstSafety = not(mark_subst_bypassed)
  val inv_AliasBindingNeverCachedDirect = not(alias_cached_direct)
  val inv_HookMutationInvalidatesMode = not(hook_invalidation_missed)
  val inv_EpochResetClearsHookModes = not(epoch_reset_missed)
  val inv_TypeIdExactDispatchMatchesDescriptor = not(typeid_mismatch)
  val inv_ZeroAllocQuoteAndKeyMatchesUnwrap = not(quote_key_mismatch)
  val inv_SinglePassLetAndLambdaOrderExact = not(single_pass_order_mismatch)
  val inv_CacheSlotAbiAndThreadIsolation = not(cache_writeback_stale)

  val inv_all = and {
    inv_MruHookModeMatchesOracle,
    inv_LocalShadowNeverBypassed,
    inv_MarksSubstSafety,
    inv_AliasBindingNeverCachedDirect,
    inv_HookMutationInvalidatesMode,
    inv_EpochResetClearsHookModes,
    inv_TypeIdExactDispatchMatchesDescriptor,
    inv_ZeroAllocQuoteAndKeyMatchesUnwrap,
    inv_SinglePassLetAndLambdaOrderExact,
    inv_CacheSlotAbiAndThreadIsolation,
  }
}
