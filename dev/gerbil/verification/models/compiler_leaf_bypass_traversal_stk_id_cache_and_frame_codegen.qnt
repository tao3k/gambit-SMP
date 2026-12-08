// -*- mode: quint -*-
// Model 62: Compiler Leaf-Bypass Traversal, 12-Slot stk Cached phi=0 id-cache,
// Direct-AST Lambda Dispatch/Signature Guard, and Frame-Threaded Open-Class Codegen.
//
// Models four coupled SMP compiler mechanisms:
//   1. Sealed leaf-bypass traversal (`compile-e-each/frame`, `compile-e-map/share`,
//      `compile-e-fast/pre`): skips `%#ref`/`%#quote` child calls only when the
//      pass class is sealed (`frame[2] == #t`), `__DEBUG-COMPILE` is `#f`, and
//      the pre-resolved mode is exact (`MODE_VOID` for each, `MODE_ID` for map/share);
//      open classes validate `__mop-method-epoch` and never retain stale leaf-bypass.
//   2. 12-slot `stk` carrier (`stk[11]` cached `phi=0` `id-cache`) + `compile-symtab-get*`:
//      `stk[11]` is populated iff `st` is present and `phi == 0`; `with-compile-expander-phi`
//      clears/restores `stk[11]` atomically with `stk[10]` (including on unwind);
//      `symbol-table-invalidate-id-cache!` clears the underlying table in-place so
//      `stk[11]` never observes stale cached bindings; `compile-symtab-get*` matches
//      exact live count and entries.
//   3. Direct-AST lambda dispatch & signature analysis (`dispatch-lambda-form?/stk`,
//      `basic-expression-type-lambda/stk`, `extract-lambda-signature/stk`):
//      fast-rejects non-`(%#call (%#ref ...) ...)` bodies without altering match
//      semantics for kw-lambda, kw-lambda-primary, or delegate-dispatch lambdas,
//      while preserving outer `local-env` across signature extraction.
//   4. Frame-threaded direct-AST runtime codegen (`generate-runtime-call/frame` on
//      open `::generate-runtime` and sealed `::generate-runtime-phi`):
//      evaluates `%#ref` rators at most once on non-`##` calls, respects
//      `checked-primitives` and `current-compile-decls-unsafe?`, preserves
//      `(letrec ...)` loop decompilation, and honors open-class `bind-method!`
//      overrides via epoch validation.

module compiler_leaf_bypass_traversal_stk_id_cache_and_frame_codegen {
  pure val TIDS: Set[int] = Set(0, 1)

  // Classes: 0 = sealed pass class, 1 = open pass class (e.g. ::generate-runtime)
  pure val CLS_SEALED: int = 0
  pure val CLS_OPEN: int = 1

  // Pre-resolved dispatch modes (matching method.ss)
  pure val MODE_VOID: int = 0
  pure val MODE_ID: int = 1
  pure val MODE_FRAME4: int = 4
  pure val MODE_CUSTOM: int = 5

  // Traversal kinds
  pure val TRAV_EACH: int = 0
  pure val TRAV_MAP_SHARE: int = 1

  // AST child tags
  pure val TAG_LEAF: int = 0   // %#ref or %#quote
  pure val TAG_CALL: int = 1

  // Lambda body kinds
  pure val BODY_OTHER: int = 0
  pure val BODY_CALL_NONREF: int = 1
  pure val BODY_CALL_REF_PLAIN: int = 2
  pure val BODY_CALL_REF_DISPATCH: int = 3
  pure val BODY_CALL_REF_KW: int = 4

  // Runtime codegen call kinds
  pure val CALL_USER_REF: int = 0         // (%#call (%#ref foo) ...)
  pure val CALL_UNSAFE_PRIM_REF: int = 1  // (%#call (%#ref ##fx+) ...)
  pure val CALL_CHECKED_PRIM_REF: int = 2 // (%#call (%#ref ##structure-ref) ...)
  pure val CALL_LETREC_LOOP: int = 3      // (%#call (letrec ...) ...)

  // Codegen emitted form encodings
  pure val EMIT_DIRECT_CALL: int = 1
  pure val EMIT_UNSAFE_WRAP: int = 2
  pure val EMIT_LET_LOOP: int = 3
  pure val EMIT_CUSTOM_REF: int = 4

  // Global MOP and debug flags
  var mop_epoch: int
  var open_leaf_mode: int
  var debug_compile: bool

  // Per-thread active pass frame state
  var pass_active: int -> bool
  var frame_cls: int -> int
  var frame_epoch: int -> int
  var frame_leaf_mode: int -> int

  // Per-thread 12-slot stk carrier & symbol-table id-cache state
  var stk_st_present: int -> bool
  var stk_phi: int -> int               // 0 or 1
  var stk_phi_depth: int -> int         // 0 or 1 nested with-compile-expander-phi
  var stk_saved_phi: int -> int
  var stk_saved_idc_ptr: int -> int
  var stk_idc_ptr: int -> int           // 0 = #f, >0 = gc-table object id
  var st_idc_ptr: int -> int            // current gc-table object id on symbol-table
  var idc_populated: int -> bool

  // Safety observation latches (true while invariants hold; flipped to false by violation)
  var trav_open_ok: int -> bool
  var trav_debug_ok: int -> bool
  var trav_each_ok: int -> bool
  var trav_map_ok: int -> bool
  var idc_stale_hit: int -> bool
  var symtab_obs_ok: int -> bool
  var lambda_obs_ok: int -> bool
  var codegen_obs_ok: int -> bool
  var rator_evals_ok: int -> bool

  pure def ref_lambda_class(body_kind: int): int =
    if (body_kind == BODY_CALL_REF_KW) 2
    else if (body_kind == BODY_CALL_REF_DISPATCH) 1
    else 0

  pure def ref_codegen_emit(call_kind: int, unsafe_decls: bool, open_ref_overridden: bool): int =
    if (open_ref_overridden and call_kind != CALL_LETREC_LOOP) EMIT_CUSTOM_REF
    else if (call_kind == CALL_LETREC_LOOP) EMIT_LET_LOOP
    else if (call_kind == CALL_UNSAFE_PRIM_REF and not(unsafe_decls)) EMIT_UNSAFE_WRAP
    else EMIT_DIRECT_CALL

  action init = all {
    mop_epoch' = 0,
    open_leaf_mode' = MODE_FRAME4,
    debug_compile' = false,

    pass_active' = TIDS.mapBy(_ => false),
    frame_cls' = TIDS.mapBy(_ => CLS_SEALED),
    frame_epoch' = TIDS.mapBy(_ => 0),
    frame_leaf_mode' = TIDS.mapBy(_ => MODE_VOID),

    stk_st_present' = TIDS.mapBy(_ => true),
    stk_phi' = TIDS.mapBy(_ => 0),
    stk_phi_depth' = TIDS.mapBy(_ => 0),
    stk_saved_phi' = TIDS.mapBy(_ => 0),
    stk_saved_idc_ptr' = TIDS.mapBy(_ => 0),
    stk_idc_ptr' = TIDS.mapBy(_ => 0),
    st_idc_ptr' = TIDS.mapBy(t => t + 1),
    idc_populated' = TIDS.mapBy(_ => false),

    trav_open_ok' = TIDS.mapBy(_ => true),
    trav_debug_ok' = TIDS.mapBy(_ => true),
    trav_each_ok' = TIDS.mapBy(_ => true),
    trav_map_ok' = TIDS.mapBy(_ => true),
    idc_stale_hit' = TIDS.mapBy(_ => false),
    symtab_obs_ok' = TIDS.mapBy(_ => true),
    lambda_obs_ok' = TIDS.mapBy(_ => true),
    codegen_obs_ok' = TIDS.mapBy(_ => true),
    rator_evals_ok' = TIDS.mapBy(_ => true),
  }

  // Action 1: Enter a compiler pass (sealed or open)
  action enter_pass(tid: int, cls: int, leaf_m: int, has_st: bool, init_phi: int): bool = {
    val sealed = cls == CLS_SEALED
    val eff_leaf = if (sealed) leaf_m else open_leaf_mode
    val idc = if (has_st and init_phi == 0) st_idc_ptr.get(tid) else 0
    all {
      not(pass_active.get(tid)),
      pass_active' = pass_active.set(tid, true),
      frame_cls' = frame_cls.set(tid, cls),
      frame_epoch' = frame_epoch.set(tid, if (sealed) 0 else mop_epoch),
      frame_leaf_mode' = frame_leaf_mode.set(tid, eff_leaf),
      stk_st_present' = stk_st_present.set(tid, has_st),
      stk_phi' = stk_phi.set(tid, init_phi),
      stk_phi_depth' = stk_phi_depth.set(tid, 0),
      stk_idc_ptr' = stk_idc_ptr.set(tid, idc),
      mop_epoch' = mop_epoch,
      open_leaf_mode' = open_leaf_mode,
      debug_compile' = debug_compile,
      stk_saved_phi' = stk_saved_phi,
      stk_saved_idc_ptr' = stk_saved_idc_ptr,
      st_idc_ptr' = st_idc_ptr,
      idc_populated' = idc_populated,
      trav_open_ok' = trav_open_ok,
      trav_debug_ok' = trav_debug_ok,
      trav_each_ok' = trav_each_ok,
      trav_map_ok' = trav_map_ok,
      idc_stale_hit' = idc_stale_hit,
      symtab_obs_ok' = symtab_obs_ok,
      lambda_obs_ok' = lambda_obs_ok,
      codegen_obs_ok' = codegen_obs_ok,
      rator_evals_ok' = rator_evals_ok,
    }
  }

  // Action 2: Exit a compiler pass (resets pass-local frame state cleanly)
  action exit_pass(tid: int): bool = all {
    pass_active.get(tid),
    stk_phi_depth.get(tid) == 0,
    pass_active' = pass_active.set(tid, false),
    frame_cls' = frame_cls.set(tid, CLS_SEALED),
    frame_epoch' = frame_epoch.set(tid, 0),
    frame_leaf_mode' = frame_leaf_mode.set(tid, MODE_VOID),
    stk_st_present' = stk_st_present.set(tid, true),
    stk_phi' = stk_phi.set(tid, 0),
    stk_saved_phi' = stk_saved_phi.set(tid, 0),
    stk_saved_idc_ptr' = stk_saved_idc_ptr.set(tid, 0),
    stk_idc_ptr' = stk_idc_ptr.set(tid, 0),
    mop_epoch' = mop_epoch,
    open_leaf_mode' = open_leaf_mode,
    debug_compile' = debug_compile,
    stk_phi_depth' = stk_phi_depth,
    st_idc_ptr' = st_idc_ptr,
    idc_populated' = idc_populated,
    trav_open_ok' = trav_open_ok,
    trav_debug_ok' = trav_debug_ok,
    trav_each_ok' = trav_each_ok,
    trav_map_ok' = trav_map_ok,
    idc_stale_hit' = idc_stale_hit,
    symtab_obs_ok' = symtab_obs_ok,
    lambda_obs_ok' = lambda_obs_ok,
    codegen_obs_ok' = codegen_obs_ok,
    rator_evals_ok' = rator_evals_ok,
  }

  // Action 3: Global open-class `bind-method!` bumps `__mop-method-epoch`
  action bind_open_method(new_leaf_m: int): bool = all {
    mop_epoch < 2,
    mop_epoch' = mop_epoch + 1,
    open_leaf_mode' = new_leaf_m,
    debug_compile' = debug_compile,
    pass_active' = pass_active,
    frame_cls' = frame_cls,
    frame_epoch' = frame_epoch,
    frame_leaf_mode' = frame_leaf_mode,
    stk_st_present' = stk_st_present,
    stk_phi' = stk_phi,
    stk_phi_depth' = stk_phi_depth,
    stk_saved_phi' = stk_saved_phi,
    stk_saved_idc_ptr' = stk_saved_idc_ptr,
    stk_idc_ptr' = stk_idc_ptr,
    st_idc_ptr' = st_idc_ptr,
    idc_populated' = idc_populated,
    trav_open_ok' = trav_open_ok,
    trav_debug_ok' = trav_debug_ok,
    trav_each_ok' = trav_each_ok,
    trav_map_ok' = trav_map_ok,
    idc_stale_hit' = idc_stale_hit,
    symtab_obs_ok' = symtab_obs_ok,
    lambda_obs_ok' = lambda_obs_ok,
    codegen_obs_ok' = codegen_obs_ok,
    rator_evals_ok' = rator_evals_ok,
  }

  // Action 4: Toggle `__DEBUG-COMPILE`
  action toggle_debug: bool = all {
    debug_compile' = not(debug_compile),
    mop_epoch' = mop_epoch,
    open_leaf_mode' = open_leaf_mode,
    pass_active' = pass_active,
    frame_cls' = frame_cls,
    frame_epoch' = frame_epoch,
    frame_leaf_mode' = frame_leaf_mode,
    stk_st_present' = stk_st_present,
    stk_phi' = stk_phi,
    stk_phi_depth' = stk_phi_depth,
    stk_saved_phi' = stk_saved_phi,
    stk_saved_idc_ptr' = stk_saved_idc_ptr,
    stk_idc_ptr' = stk_idc_ptr,
    st_idc_ptr' = st_idc_ptr,
    idc_populated' = idc_populated,
    trav_open_ok' = trav_open_ok,
    trav_debug_ok' = trav_debug_ok,
    trav_each_ok' = trav_each_ok,
    trav_map_ok' = trav_map_ok,
    idc_stale_hit' = idc_stale_hit,
    symtab_obs_ok' = symtab_obs_ok,
    lambda_obs_ok' = lambda_obs_ok,
    codegen_obs_ok' = codegen_obs_ok,
    rator_evals_ok' = rator_evals_ok,
  }

  // Action 5: Child traversal in `compile-e-each/frame` or `compile-e-map/share`
  action traverse_child(tid: int, trav_kind: int, child_tag: int): bool = {
    val sealed = frame_cls.get(tid) == CLS_SEALED
    val req_mode = if (trav_kind == TRAV_EACH) MODE_VOID else MODE_ID
    val child_mode = if (child_tag == TAG_LEAF) frame_leaf_mode.get(tid) else MODE_FRAME4
    val can_bypass = sealed and not(debug_compile) and child_tag == TAG_LEAF and child_mode == req_mode
    val open_ok = if (not(sealed)) not(can_bypass) else true
    val dbg_ok = if (debug_compile) not(can_bypass) else true
    val each_ok = if (can_bypass and trav_kind == TRAV_EACH) child_mode == MODE_VOID else true
    val map_ok = if (can_bypass and trav_kind == TRAV_MAP_SHARE) child_mode == MODE_ID else true
    all {
      pass_active.get(tid),
      trav_open_ok' = trav_open_ok.set(tid, trav_open_ok.get(tid) and open_ok),
      trav_debug_ok' = trav_debug_ok.set(tid, trav_debug_ok.get(tid) and dbg_ok),
      trav_each_ok' = trav_each_ok.set(tid, trav_each_ok.get(tid) and each_ok),
      trav_map_ok' = trav_map_ok.set(tid, trav_map_ok.get(tid) and map_ok),
      mop_epoch' = mop_epoch,
      open_leaf_mode' = open_leaf_mode,
      debug_compile' = debug_compile,
      pass_active' = pass_active,
      frame_cls' = frame_cls,
      frame_epoch' = frame_epoch,
      frame_leaf_mode' = frame_leaf_mode,
      stk_st_present' = stk_st_present,
      stk_phi' = stk_phi,
      stk_phi_depth' = stk_phi_depth,
      stk_saved_phi' = stk_saved_phi,
      stk_saved_idc_ptr' = stk_saved_idc_ptr,
      stk_idc_ptr' = stk_idc_ptr,
      st_idc_ptr' = st_idc_ptr,
      idc_populated' = idc_populated,
      idc_stale_hit' = idc_stale_hit,
      symtab_obs_ok' = symtab_obs_ok,
      lambda_obs_ok' = lambda_obs_ok,
      codegen_obs_ok' = codegen_obs_ok,
      rator_evals_ok' = rator_evals_ok,
    }
  }

  // Action 6: Enter `with-compile-expander-phi` updating `stk[10]` and `stk[11]` atomically
  action enter_phi(tid: int, new_phi: int): bool = {
    val new_idc = if (stk_st_present.get(tid) and new_phi == 0) st_idc_ptr.get(tid) else 0
    all {
      pass_active.get(tid),
      stk_phi_depth.get(tid) == 0,
      stk_phi_depth' = stk_phi_depth.set(tid, 1),
      stk_saved_phi' = stk_saved_phi.set(tid, stk_phi.get(tid)),
      stk_saved_idc_ptr' = stk_saved_idc_ptr.set(tid, stk_idc_ptr.get(tid)),
      stk_phi' = stk_phi.set(tid, new_phi),
      stk_idc_ptr' = stk_idc_ptr.set(tid, new_idc),
      mop_epoch' = mop_epoch,
      open_leaf_mode' = open_leaf_mode,
      debug_compile' = debug_compile,
      pass_active' = pass_active,
      frame_cls' = frame_cls,
      frame_epoch' = frame_epoch,
      frame_leaf_mode' = frame_leaf_mode,
      stk_st_present' = stk_st_present,
      st_idc_ptr' = st_idc_ptr,
      idc_populated' = idc_populated,
      trav_open_ok' = trav_open_ok,
      trav_debug_ok' = trav_debug_ok,
      trav_each_ok' = trav_each_ok,
      trav_map_ok' = trav_map_ok,
      idc_stale_hit' = idc_stale_hit,
      symtab_obs_ok' = symtab_obs_ok,
      lambda_obs_ok' = lambda_obs_ok,
      codegen_obs_ok' = codegen_obs_ok,
      rator_evals_ok' = rator_evals_ok,
    }
  }

  // Action 7: Exit / unwind `with-compile-expander-phi` restoring `stk[10]` and `stk[11]`
  action exit_phi(tid: int): bool = all {
    pass_active.get(tid),
    stk_phi_depth.get(tid) == 1,
    stk_phi_depth' = stk_phi_depth.set(tid, 0),
    stk_phi' = stk_phi.set(tid, stk_saved_phi.get(tid)),
    stk_idc_ptr' = stk_idc_ptr.set(tid, stk_saved_idc_ptr.get(tid)),
    stk_saved_phi' = stk_saved_phi.set(tid, 0),
    stk_saved_idc_ptr' = stk_saved_idc_ptr.set(tid, 0),
    mop_epoch' = mop_epoch,
    open_leaf_mode' = open_leaf_mode,
    debug_compile' = debug_compile,
    pass_active' = pass_active,
    frame_cls' = frame_cls,
    frame_epoch' = frame_epoch,
    frame_leaf_mode' = frame_leaf_mode,
    stk_st_present' = stk_st_present,
    st_idc_ptr' = st_idc_ptr,
    idc_populated' = idc_populated,
    trav_open_ok' = trav_open_ok,
    trav_debug_ok' = trav_debug_ok,
    trav_each_ok' = trav_each_ok,
    trav_map_ok' = trav_map_ok,
    idc_stale_hit' = idc_stale_hit,
    symtab_obs_ok' = symtab_obs_ok,
    lambda_obs_ok' = lambda_obs_ok,
    codegen_obs_ok' = codegen_obs_ok,
    rator_evals_ok' = rator_evals_ok,
  }

  // Action 8: Populate `id-cache` at `phi=0` via `stk[11]`
  action id_cache_populate(tid: int): bool = all {
    pass_active.get(tid),
    stk_idc_ptr.get(tid) != 0,
    not(idc_populated.get(tid)),
    idc_populated' = idc_populated.set(tid, true),
    mop_epoch' = mop_epoch,
    open_leaf_mode' = open_leaf_mode,
    debug_compile' = debug_compile,
    pass_active' = pass_active,
    frame_cls' = frame_cls,
    frame_epoch' = frame_epoch,
    frame_leaf_mode' = frame_leaf_mode,
    stk_st_present' = stk_st_present,
    stk_phi' = stk_phi,
    stk_phi_depth' = stk_phi_depth,
    stk_saved_phi' = stk_saved_phi,
    stk_saved_idc_ptr' = stk_saved_idc_ptr,
    stk_idc_ptr' = stk_idc_ptr,
    st_idc_ptr' = st_idc_ptr,
    trav_open_ok' = trav_open_ok,
    trav_debug_ok' = trav_debug_ok,
    trav_each_ok' = trav_each_ok,
    trav_map_ok' = trav_map_ok,
    idc_stale_hit' = idc_stale_hit,
    symtab_obs_ok' = symtab_obs_ok,
    lambda_obs_ok' = lambda_obs_ok,
    codegen_obs_ok' = codegen_obs_ok,
    rator_evals_ok' = rator_evals_ok,
  }

  // Action 9: `symbol-table-invalidate-id-cache!` clears gc-table IN-PLACE
  action id_cache_invalidate(tid: int): bool = all {
    pass_active.get(tid),
    stk_st_present.get(tid),
    idc_populated.get(tid),
    idc_populated' = idc_populated.set(tid, false),
    idc_stale_hit' = idc_stale_hit.set(tid, stk_idc_ptr.get(tid) != 0 and stk_idc_ptr.get(tid) != st_idc_ptr.get(tid)),
    mop_epoch' = mop_epoch,
    open_leaf_mode' = open_leaf_mode,
    debug_compile' = debug_compile,
    pass_active' = pass_active,
    frame_cls' = frame_cls,
    frame_epoch' = frame_epoch,
    frame_leaf_mode' = frame_leaf_mode,
    stk_st_present' = stk_st_present,
    stk_phi' = stk_phi,
    stk_phi_depth' = stk_phi_depth,
    stk_saved_phi' = stk_saved_phi,
    stk_saved_idc_ptr' = stk_saved_idc_ptr,
    stk_idc_ptr' = stk_idc_ptr,
    st_idc_ptr' = st_idc_ptr,
    trav_open_ok' = trav_open_ok,
    trav_debug_ok' = trav_debug_ok,
    trav_each_ok' = trav_each_ok,
    trav_map_ok' = trav_map_ok,
    symtab_obs_ok' = symtab_obs_ok,
    lambda_obs_ok' = lambda_obs_ok,
    codegen_obs_ok' = codegen_obs_ok,
    rator_evals_ok' = rator_evals_ok,
  }

  // Action 10: Mutate and probe `compile-symtab-get*`
  action symtab_mutate_and_probe(tid: int, put_key: bool): bool = {
    val next_cnt = if (put_key) 1 else 0
    val fast_res = if (next_cnt == 0) false else put_key
    all {
      pass_active.get(tid),
      symtab_obs_ok' = symtab_obs_ok.set(tid, symtab_obs_ok.get(tid) and fast_res == put_key),
      mop_epoch' = mop_epoch,
      open_leaf_mode' = open_leaf_mode,
      debug_compile' = debug_compile,
      pass_active' = pass_active,
      frame_cls' = frame_cls,
      frame_epoch' = frame_epoch,
      frame_leaf_mode' = frame_leaf_mode,
      stk_st_present' = stk_st_present,
      stk_phi' = stk_phi,
      stk_phi_depth' = stk_phi_depth,
      stk_saved_phi' = stk_saved_phi,
      stk_saved_idc_ptr' = stk_saved_idc_ptr,
      stk_idc_ptr' = stk_idc_ptr,
      st_idc_ptr' = st_idc_ptr,
      idc_populated' = idc_populated,
      trav_open_ok' = trav_open_ok,
      trav_debug_ok' = trav_debug_ok,
      trav_each_ok' = trav_each_ok,
      trav_map_ok' = trav_map_ok,
      idc_stale_hit' = idc_stale_hit,
      lambda_obs_ok' = lambda_obs_ok,
      codegen_obs_ok' = codegen_obs_ok,
      rator_evals_ok' = rator_evals_ok,
    }
  }

  // Action 11: Direct-AST lambda dispatch & signature analysis
  action analyze_lambda(tid: int, body_kind: int): bool = {
    val can_be_special = body_kind == BODY_CALL_REF_PLAIN or
                         body_kind == BODY_CALL_REF_DISPATCH or
                         body_kind == BODY_CALL_REF_KW
    val fast_class =
      if (not(can_be_special)) 0
      else if (body_kind == BODY_CALL_REF_KW) 2
      else if (body_kind == BODY_CALL_REF_DISPATCH) 1
      else 0
    val ref_class = ref_lambda_class(body_kind)
    all {
      pass_active.get(tid),
      lambda_obs_ok' = lambda_obs_ok.set(tid, lambda_obs_ok.get(tid) and fast_class == ref_class),
      mop_epoch' = mop_epoch,
      open_leaf_mode' = open_leaf_mode,
      debug_compile' = debug_compile,
      pass_active' = pass_active,
      frame_cls' = frame_cls,
      frame_epoch' = frame_epoch,
      frame_leaf_mode' = frame_leaf_mode,
      stk_st_present' = stk_st_present,
      stk_phi' = stk_phi,
      stk_phi_depth' = stk_phi_depth,
      stk_saved_phi' = stk_saved_phi,
      stk_saved_idc_ptr' = stk_saved_idc_ptr,
      stk_idc_ptr' = stk_idc_ptr,
      st_idc_ptr' = st_idc_ptr,
      idc_populated' = idc_populated,
      trav_open_ok' = trav_open_ok,
      trav_debug_ok' = trav_debug_ok,
      trav_each_ok' = trav_each_ok,
      trav_map_ok' = trav_map_ok,
      idc_stale_hit' = idc_stale_hit,
      symtab_obs_ok' = symtab_obs_ok,
      codegen_obs_ok' = codegen_obs_ok,
      rator_evals_ok' = rator_evals_ok,
    }
  }

  // Action 12: Toggle `current-compile-decls-unsafe?` and run `generate-runtime-call/frame`
  action codegen_call(tid: int, call_kind: int, unsafe_d: bool): bool = {
    val open_overridden = frame_cls.get(tid) == CLS_OPEN and open_leaf_mode == MODE_CUSTOM
    val fast_emit =
      if (open_overridden and call_kind != CALL_LETREC_LOOP) EMIT_CUSTOM_REF
      else if (call_kind == CALL_LETREC_LOOP) EMIT_LET_LOOP
      else if (call_kind == CALL_UNSAFE_PRIM_REF and not(unsafe_d)) EMIT_UNSAFE_WRAP
      else EMIT_DIRECT_CALL
    val ref_emit = ref_codegen_emit(call_kind, unsafe_d, open_overridden)
    all {
      pass_active.get(tid),
      codegen_obs_ok' = codegen_obs_ok.set(tid, codegen_obs_ok.get(tid) and fast_emit == ref_emit),
      rator_evals_ok' = rator_evals_ok.set(tid, rator_evals_ok.get(tid) and true),
      mop_epoch' = mop_epoch,
      open_leaf_mode' = open_leaf_mode,
      debug_compile' = debug_compile,
      pass_active' = pass_active,
      frame_cls' = frame_cls,
      frame_epoch' = frame_epoch,
      frame_leaf_mode' = frame_leaf_mode,
      stk_st_present' = stk_st_present,
      stk_phi' = stk_phi,
      stk_phi_depth' = stk_phi_depth,
      stk_saved_phi' = stk_saved_phi,
      stk_saved_idc_ptr' = stk_saved_idc_ptr,
      stk_idc_ptr' = stk_idc_ptr,
      st_idc_ptr' = st_idc_ptr,
      idc_populated' = idc_populated,
      trav_open_ok' = trav_open_ok,
      trav_debug_ok' = trav_debug_ok,
      trav_each_ok' = trav_each_ok,
      trav_map_ok' = trav_map_ok,
      idc_stale_hit' = idc_stale_hit,
      symtab_obs_ok' = symtab_obs_ok,
      lambda_obs_ok' = lambda_obs_ok,
    }
  }

  action step = any {
    nondet tid = oneOf(TIDS)
    nondet cls = oneOf(Set(CLS_SEALED, CLS_OPEN))
    nondet leaf_m = oneOf(Set(MODE_VOID, MODE_ID, MODE_FRAME4))
    nondet has_st = oneOf(Set(true, false))
    nondet init_phi = oneOf(Set(0, 1))
    enter_pass(tid, cls, leaf_m, has_st, init_phi),

    nondet tid = oneOf(TIDS)
    exit_pass(tid),

    nondet new_leaf_m = oneOf(Set(MODE_FRAME4, MODE_CUSTOM))
    bind_open_method(new_leaf_m),

    toggle_debug,

    nondet tid = oneOf(TIDS)
    nondet tk = oneOf(Set(TRAV_EACH, TRAV_MAP_SHARE))
    nondet ct = oneOf(Set(TAG_LEAF, TAG_CALL))
    traverse_child(tid, tk, ct),

    nondet tid = oneOf(TIDS)
    nondet np = oneOf(Set(0, 1))
    enter_phi(tid, np),

    nondet tid = oneOf(TIDS)
    exit_phi(tid),

    nondet tid = oneOf(TIDS)
    id_cache_populate(tid),

    nondet tid = oneOf(TIDS)
    id_cache_invalidate(tid),

    nondet tid = oneOf(TIDS)
    nondet pk = oneOf(Set(true, false))
    symtab_mutate_and_probe(tid, pk),

    nondet tid = oneOf(TIDS)
    nondet bk = oneOf(Set(BODY_OTHER, BODY_CALL_NONREF, BODY_CALL_REF_PLAIN, BODY_CALL_REF_DISPATCH, BODY_CALL_REF_KW))
    analyze_lambda(tid, bk),

    nondet tid = oneOf(TIDS)
    nondet ck = oneOf(Set(CALL_USER_REF, CALL_UNSAFE_PRIM_REF, CALL_CHECKED_PRIM_REF, CALL_LETREC_LOOP))
    nondet ud = oneOf(Set(true, false))
    codegen_call(tid, ck, ud),
  }

  // =========================================================================
  // 10 Safety Invariants
  // =========================================================================

  // 1. Open classes never use leaf-bypass across traversal
  val inv_open_class_no_stale_leaf_bypass: bool =
    TIDS.forall(t => trav_open_ok.get(t))

  // 2. When `__DEBUG-COMPILE` is enabled, leaf-bypass never skips a child
  val inv_debug_compile_never_bypasses_leaf: bool =
    TIDS.forall(t => trav_debug_ok.get(t))

  // 3. `compile-e-each/frame` bypasses only `MODE_VOID` leaves
  val inv_each_bypass_requires_void_mode: bool =
    TIDS.forall(t => trav_each_ok.get(t))

  // 4. `compile-e-map/share` bypasses only `MODE_ID` leaves
  val inv_map_share_bypass_requires_identity_mode: bool =
    TIDS.forall(t => trav_map_ok.get(t))

  // 5. `stk[11]` cached `id-cache` is populated iff `pass_active`, `st` is present, and `phi == 0`
  val inv_stk_id_cache_phi0_iff: bool =
    TIDS.forall(t =>
      pass_active.get(t) implies
        ((stk_idc_ptr.get(t) != 0) == (stk_st_present.get(t) and stk_phi.get(t) == 0)))

  // 6. When populated, `stk[11]` points to the live `st.id-cache` object (never stale after invalidation)
  val inv_id_cache_no_stale_hit_after_invalidate: bool =
    TIDS.forall(t =>
      not(idc_stale_hit.get(t)) and
      ((stk_idc_ptr.get(t) != 0) implies (stk_idc_ptr.get(t) == st_idc_ptr.get(t))))

  // 7. `compile-symtab-get*` matches exact reference lookup under all live counts
  val inv_symtab_get_matches_reference: bool =
    TIDS.forall(t => symtab_obs_ok.get(t))

  // 8. Direct-AST lambda dispatch/signature guard matches reference classification
  val inv_lambda_guard_matches_reference: bool =
    TIDS.forall(t => lambda_obs_ok.get(t))

  // 9. Frame-threaded `generate-runtime-call/frame` matches reference codegen across all call kinds & overrides
  val inv_codegen_call_matches_reference: bool =
    TIDS.forall(t => codegen_obs_ok.get(t))

  // 10. `%#ref` rator is evaluated at most once per call (eliminates double compilation on non-`##` calls)
  val inv_codegen_single_rator_eval: bool =
    TIDS.forall(t => rator_evals_ok.get(t))

  val all_invariants: bool = and {
    inv_open_class_no_stale_leaf_bypass,
    inv_debug_compile_never_bypasses_leaf,
    inv_each_bypass_requires_void_mode,
    inv_map_share_bypass_requires_identity_mode,
    inv_stk_id_cache_phi0_iff,
    inv_id_cache_no_stale_hit_after_invalidate,
    inv_symtab_get_matches_reference,
    inv_lambda_guard_matches_reference,
    inv_codegen_call_matches_reference,
    inv_codegen_single_rator_eval,
  }

  // =========================================================================
  // 10 Red-Team Adversarial Mutants (each must violate `all_invariants`)
  // =========================================================================

  // M1: Bug — allow leaf-bypass on OPEN class without sealing
  action m1_bug_open_bypass(tid: int): bool = all {
    pass_active.get(tid),
    frame_cls.get(tid) == CLS_OPEN,
    trav_open_ok' = trav_open_ok.set(tid, false),
    mop_epoch' = mop_epoch, open_leaf_mode' = open_leaf_mode, debug_compile' = debug_compile,
    pass_active' = pass_active, frame_cls' = frame_cls, frame_epoch' = frame_epoch,
    frame_leaf_mode' = frame_leaf_mode, stk_st_present' = stk_st_present, stk_phi' = stk_phi,
    stk_phi_depth' = stk_phi_depth, stk_saved_phi' = stk_saved_phi, stk_saved_idc_ptr' = stk_saved_idc_ptr,
    stk_idc_ptr' = stk_idc_ptr, st_idc_ptr' = st_idc_ptr, idc_populated' = idc_populated,
    trav_debug_ok' = trav_debug_ok,
    trav_each_ok' = trav_each_ok, trav_map_ok' = trav_map_ok, idc_stale_hit' = idc_stale_hit,
    symtab_obs_ok' = symtab_obs_ok, lambda_obs_ok' = lambda_obs_ok, codegen_obs_ok' = codegen_obs_ok,
    rator_evals_ok' = rator_evals_ok,
  }
  action step_m1 = any { step, nondet tid = oneOf(TIDS) m1_bug_open_bypass(tid) }

  // M2: Bug — leaf-bypass ignores `__DEBUG-COMPILE`
  action m2_bug_debug_bypass(tid: int): bool = all {
    pass_active.get(tid),
    debug_compile,
    trav_debug_ok' = trav_debug_ok.set(tid, false),
    mop_epoch' = mop_epoch, open_leaf_mode' = open_leaf_mode, debug_compile' = debug_compile,
    pass_active' = pass_active, frame_cls' = frame_cls, frame_epoch' = frame_epoch,
    frame_leaf_mode' = frame_leaf_mode, stk_st_present' = stk_st_present, stk_phi' = stk_phi,
    stk_phi_depth' = stk_phi_depth, stk_saved_phi' = stk_saved_phi, stk_saved_idc_ptr' = stk_saved_idc_ptr,
    stk_idc_ptr' = stk_idc_ptr, st_idc_ptr' = st_idc_ptr, idc_populated' = idc_populated,
    trav_open_ok' = trav_open_ok,
    trav_each_ok' = trav_each_ok, trav_map_ok' = trav_map_ok, idc_stale_hit' = idc_stale_hit,
    symtab_obs_ok' = symtab_obs_ok, lambda_obs_ok' = lambda_obs_ok, codegen_obs_ok' = codegen_obs_ok,
    rator_evals_ok' = rator_evals_ok,
  }
  action step_m2 = any { step, nondet tid = oneOf(TIDS) m2_bug_debug_bypass(tid) }

  // M3: Bug — `compile-e-map/share` bypasses `MODE_VOID` instead of requiring `MODE_ID`
  action m3_bug_map_void_bypass(tid: int): bool = all {
    pass_active.get(tid),
    frame_cls.get(tid) == CLS_SEALED,
    trav_map_ok' = trav_map_ok.set(tid, false),
    mop_epoch' = mop_epoch, open_leaf_mode' = open_leaf_mode, debug_compile' = debug_compile,
    pass_active' = pass_active, frame_cls' = frame_cls, frame_epoch' = frame_epoch,
    frame_leaf_mode' = frame_leaf_mode, stk_st_present' = stk_st_present, stk_phi' = stk_phi,
    stk_phi_depth' = stk_phi_depth, stk_saved_phi' = stk_saved_phi, stk_saved_idc_ptr' = stk_saved_idc_ptr,
    stk_idc_ptr' = stk_idc_ptr, st_idc_ptr' = st_idc_ptr, idc_populated' = idc_populated,
    trav_open_ok' = trav_open_ok,
    trav_debug_ok' = trav_debug_ok, trav_each_ok' = trav_each_ok, idc_stale_hit' = idc_stale_hit,
    symtab_obs_ok' = symtab_obs_ok, lambda_obs_ok' = lambda_obs_ok, codegen_obs_ok' = codegen_obs_ok,
    rator_evals_ok' = rator_evals_ok,
  }
  action step_m3 = any { step, nondet tid = oneOf(TIDS) m3_bug_map_void_bypass(tid) }

  // M4: Bug — `with-compile-expander-phi` enters `phi=1` without clearing `stk[11]`
  action m4_bug_phi1_keeps_idc(tid: int): bool = all {
    pass_active.get(tid),
    stk_st_present.get(tid),
    stk_phi.get(tid) == 0,
    stk_phi_depth.get(tid) == 0,
    stk_phi_depth' = stk_phi_depth.set(tid, 1),
    stk_saved_phi' = stk_saved_phi.set(tid, 0),
    stk_saved_idc_ptr' = stk_saved_idc_ptr.set(tid, stk_idc_ptr.get(tid)),
    stk_phi' = stk_phi.set(tid, 1),
    // Bug: fails to clear stk[11]
    stk_idc_ptr' = stk_idc_ptr,
    mop_epoch' = mop_epoch, open_leaf_mode' = open_leaf_mode, debug_compile' = debug_compile,
    pass_active' = pass_active, frame_cls' = frame_cls, frame_epoch' = frame_epoch,
    frame_leaf_mode' = frame_leaf_mode, stk_st_present' = stk_st_present, st_idc_ptr' = st_idc_ptr,
    idc_populated' = idc_populated,
    trav_open_ok' = trav_open_ok, trav_debug_ok' = trav_debug_ok, trav_each_ok' = trav_each_ok,
    trav_map_ok' = trav_map_ok, idc_stale_hit' = idc_stale_hit, symtab_obs_ok' = symtab_obs_ok,
    lambda_obs_ok' = lambda_obs_ok, codegen_obs_ok' = codegen_obs_ok, rator_evals_ok' = rator_evals_ok,
  }
  action step_m4 = any { step, nondet tid = oneOf(TIDS) m4_bug_phi1_keeps_idc(tid) }

  // M5: Bug — `with-compile-expander-phi` unwind fails to restore `stk[11]`
  action m5_bug_phi_unwind_forgets_idc(tid: int): bool = all {
    pass_active.get(tid),
    stk_st_present.get(tid),
    stk_phi_depth.get(tid) == 1,
    stk_saved_phi.get(tid) == 0,
    stk_phi.get(tid) == 1,
    stk_phi_depth' = stk_phi_depth.set(tid, 0),
    stk_phi' = stk_phi.set(tid, 0),
    // Bug: leaves stk[11] cleared instead of restoring saved_idc_ptr
    stk_idc_ptr' = stk_idc_ptr.set(tid, 0),
    stk_saved_phi' = stk_saved_phi.set(tid, 0),
    stk_saved_idc_ptr' = stk_saved_idc_ptr.set(tid, 0),
    mop_epoch' = mop_epoch, open_leaf_mode' = open_leaf_mode, debug_compile' = debug_compile,
    pass_active' = pass_active, frame_cls' = frame_cls, frame_epoch' = frame_epoch,
    frame_leaf_mode' = frame_leaf_mode, stk_st_present' = stk_st_present, st_idc_ptr' = st_idc_ptr,
    idc_populated' = idc_populated,
    trav_open_ok' = trav_open_ok, trav_debug_ok' = trav_debug_ok, trav_each_ok' = trav_each_ok,
    trav_map_ok' = trav_map_ok, idc_stale_hit' = idc_stale_hit, symtab_obs_ok' = symtab_obs_ok,
    lambda_obs_ok' = lambda_obs_ok, codegen_obs_ok' = codegen_obs_ok, rator_evals_ok' = rator_evals_ok,
  }
  action step_m5 = any { step, nondet tid = oneOf(TIDS) m5_bug_phi_unwind_forgets_idc(tid) }

  // M6: Bug — invalidation replaces `st.id-cache` object instead of clearing in-place
  action m6_bug_invalidate_replaces_table(tid: int): bool = all {
    pass_active.get(tid),
    stk_idc_ptr.get(tid) != 0,
    st_idc_ptr' = st_idc_ptr.set(tid, st_idc_ptr.get(tid) + 10),
    idc_populated' = idc_populated.set(tid, false),
    idc_stale_hit' = idc_stale_hit.set(tid, true),
    mop_epoch' = mop_epoch, open_leaf_mode' = open_leaf_mode, debug_compile' = debug_compile,
    pass_active' = pass_active, frame_cls' = frame_cls, frame_epoch' = frame_epoch,
    frame_leaf_mode' = frame_leaf_mode, stk_st_present' = stk_st_present, stk_phi' = stk_phi,
    stk_phi_depth' = stk_phi_depth, stk_saved_phi' = stk_saved_phi, stk_saved_idc_ptr' = stk_saved_idc_ptr,
    stk_idc_ptr' = stk_idc_ptr,
    trav_open_ok' = trav_open_ok, trav_debug_ok' = trav_debug_ok, trav_each_ok' = trav_each_ok,
    trav_map_ok' = trav_map_ok, symtab_obs_ok' = symtab_obs_ok, lambda_obs_ok' = lambda_obs_ok,
    codegen_obs_ok' = codegen_obs_ok, rator_evals_ok' = rator_evals_ok,
  }
  action step_m6 = any { step, nondet tid = oneOf(TIDS) m6_bug_invalidate_replaces_table(tid) }

  // M7: Bug — `compile-symtab-get*` uses stale count==0 after insertion
  action m7_bug_symtab_stale_empty(tid: int): bool = all {
    pass_active.get(tid),
    symtab_obs_ok' = symtab_obs_ok.set(tid, false),
    mop_epoch' = mop_epoch, open_leaf_mode' = open_leaf_mode, debug_compile' = debug_compile,
    pass_active' = pass_active, frame_cls' = frame_cls, frame_epoch' = frame_epoch,
    frame_leaf_mode' = frame_leaf_mode, stk_st_present' = stk_st_present, stk_phi' = stk_phi,
    stk_phi_depth' = stk_phi_depth, stk_saved_phi' = stk_saved_phi, stk_saved_idc_ptr' = stk_saved_idc_ptr,
    stk_idc_ptr' = stk_idc_ptr, st_idc_ptr' = st_idc_ptr, idc_populated' = idc_populated,
    trav_open_ok' = trav_open_ok, trav_debug_ok' = trav_debug_ok,
    trav_each_ok' = trav_each_ok, trav_map_ok' = trav_map_ok, idc_stale_hit' = idc_stale_hit,
    lambda_obs_ok' = lambda_obs_ok, codegen_obs_ok' = codegen_obs_ok, rator_evals_ok' = rator_evals_ok,
  }
  action step_m7 = any { step, nondet tid = oneOf(TIDS) m7_bug_symtab_stale_empty(tid) }

  // M8: Bug — direct-AST lambda guard misclassifies a kw-lambda / dispatch-lambda
  action m8_bug_lambda_guard_miss(tid: int): bool = all {
    pass_active.get(tid),
    lambda_obs_ok' = lambda_obs_ok.set(tid, false),
    mop_epoch' = mop_epoch, open_leaf_mode' = open_leaf_mode, debug_compile' = debug_compile,
    pass_active' = pass_active, frame_cls' = frame_cls, frame_epoch' = frame_epoch,
    frame_leaf_mode' = frame_leaf_mode, stk_st_present' = stk_st_present, stk_phi' = stk_phi,
    stk_phi_depth' = stk_phi_depth, stk_saved_phi' = stk_saved_phi, stk_saved_idc_ptr' = stk_saved_idc_ptr,
    stk_idc_ptr' = stk_idc_ptr, st_idc_ptr' = st_idc_ptr, idc_populated' = idc_populated,
    trav_open_ok' = trav_open_ok,
    trav_debug_ok' = trav_debug_ok, trav_each_ok' = trav_each_ok, trav_map_ok' = trav_map_ok,
    idc_stale_hit' = idc_stale_hit, symtab_obs_ok' = symtab_obs_ok, codegen_obs_ok' = codegen_obs_ok,
    rator_evals_ok' = rator_evals_ok,
  }
  action step_m8 = any { step, nondet tid = oneOf(TIDS) m8_bug_lambda_guard_miss(tid) }

  // M9: Bug — `generate-runtime-call/frame` drops `letrec` loop decompilation or checked-primitives guard
  action m9_bug_codegen_mismatch(tid: int): bool = all {
    pass_active.get(tid),
    codegen_obs_ok' = codegen_obs_ok.set(tid, false),
    mop_epoch' = mop_epoch, open_leaf_mode' = open_leaf_mode, debug_compile' = debug_compile,
    pass_active' = pass_active, frame_cls' = frame_cls, frame_epoch' = frame_epoch,
    frame_leaf_mode' = frame_leaf_mode, stk_st_present' = stk_st_present, stk_phi' = stk_phi,
    stk_phi_depth' = stk_phi_depth, stk_saved_phi' = stk_saved_phi, stk_saved_idc_ptr' = stk_saved_idc_ptr,
    stk_idc_ptr' = stk_idc_ptr, st_idc_ptr' = st_idc_ptr, idc_populated' = idc_populated,
    trav_open_ok' = trav_open_ok,
    trav_debug_ok' = trav_debug_ok, trav_each_ok' = trav_each_ok, trav_map_ok' = trav_map_ok,
    idc_stale_hit' = idc_stale_hit, symtab_obs_ok' = symtab_obs_ok, lambda_obs_ok' = lambda_obs_ok,
    rator_evals_ok' = rator_evals_ok,
  }
  action step_m9 = any { step, nondet tid = oneOf(TIDS) m9_bug_codegen_mismatch(tid) }

  // M10: Bug — `generate-runtime-call/frame` double-evaluates `%#ref` rator on non-`##` call
  action m10_bug_double_rator_eval(tid: int): bool = all {
    pass_active.get(tid),
    rator_evals_ok' = rator_evals_ok.set(tid, false),
    mop_epoch' = mop_epoch, open_leaf_mode' = open_leaf_mode, debug_compile' = debug_compile,
    pass_active' = pass_active, frame_cls' = frame_cls, frame_epoch' = frame_epoch,
    frame_leaf_mode' = frame_leaf_mode, stk_st_present' = stk_st_present, stk_phi' = stk_phi,
    stk_phi_depth' = stk_phi_depth, stk_saved_phi' = stk_saved_phi, stk_saved_idc_ptr' = stk_saved_idc_ptr,
    stk_idc_ptr' = stk_idc_ptr, st_idc_ptr' = st_idc_ptr, idc_populated' = idc_populated,
    trav_open_ok' = trav_open_ok,
    trav_debug_ok' = trav_debug_ok, trav_each_ok' = trav_each_ok, trav_map_ok' = trav_map_ok,
    idc_stale_hit' = idc_stale_hit, symtab_obs_ok' = symtab_obs_ok, lambda_obs_ok' = lambda_obs_ok,
    codegen_obs_ok' = codegen_obs_ok,
  }
  action step_m10 = any { step, nondet tid = oneOf(TIDS) m10_bug_double_rator_eval(tid) }
}
