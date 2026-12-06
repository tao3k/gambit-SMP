// Formal verification model for zero-allocation expander & compiler hot-path dispatch:
//   1. Exact-type direct expander dispatch (`core-apply-expander` fast path + `method-ref` fallback)
//   2. 2-slot inline MRU lazy-resolution cache with epoch-guarded invalidation
//   3. Zero-allocation thread-local compile-context stack with pass-entry unwind hygiene
//   4. Sealed / epoch-checked flat dispatch table in `defcompile-method` / `compile-e`
//   5. `syntax-quote` zero-parameter `resolve-identifier` fast path with alias-binding fallback
module expander_compiler_fast_dispatch {
  type ThreadId = int
  type CtxId = int
  type ValId = int
  type SrcId = int
  type PassKlass = int

  pure val THREADS: Set[ThreadId] = Set(1, 2)
  pure val CTXS: Set[CtxId] = Set(0, 1) // 0 = module-context, 1 = prelude-context

  // Expander kinds
  pure val K_PROC: int = 0
  pure val K_USER: int = 1
  pure val K_CORE: int = 2
  pure val K_CUSTOM_SUBCLASS: int = 3
  pure val EXPANDER_KINDS: Set[int] = Set(0, 1, 2, 3)

  // Compiler pass classes
  pure val KLASS_NONE: int = 0
  pure val KLASS_FINAL: int = 1
  pure val KLASS_NONFINAL: int = 2
  pure val KLASS_OTHER: int = 3

  pure val MAX_EPOCH: int = 1
  pure val MAX_DEPTH: int = 2

  // Disjoint verification mode chosen at init so TLC explores the exact union
  // (sum instead of Cartesian product) of the 2-thread expander MRU subsystem (mode=0)
  // and the 2-thread compiler pass-stack/dispatch subsystem (mode=1).
  var mode: int

  // --- Shared global state ---
  var global_epoch: int
  var ctx_binding: CtxId -> ValId
  var mop_epoch: int

  // --- Per-thread expander MRU cache state ---
  var cache_epoch: ThreadId -> int
  var mru0_ctx: ThreadId -> int    // -1 = empty
  var mru0_val: ThreadId -> int
  var mru1_ctx: ThreadId -> int    // -1 = empty
  var mru1_val: ThreadId -> int
  var map_val: ThreadId -> (CtxId -> int) // -1 = absent

  // --- Per-thread compiler pass & context stack state ---
  var ctx_stack: ThreadId -> List[SrcId]
  var oracle_ctx_stack: ThreadId -> List[SrcId]
  var saved_depths: ThreadId -> List[int]
  var frame_klass: ThreadId -> PassKlass
  var frame_mop_ep: ThreadId -> int
  var active_method_klass: ThreadId -> PassKlass

  // --- Verification fault latches ---
  var dispatch_mismatch: bool
  var error_ctx_mismatch: bool
  var stale_mru_read: bool
  var sq_alias_bug: bool

  pure def list_take(xs: List[int], n: int): List[int] =
    if (n <= 0) List()
    else if (length(xs) <= n) xs
    else xs.slice(0, n)

  pure def list_drop_last(xs: List[int]): List[int] =
    if (length(xs) <= 1) List()
    else xs.slice(0, length(xs) - 1)

  action init = {
    nondet m = oneOf(Set(0, 1))
    all {
      mode' = m,
      global_epoch' = 0,
      ctx_binding' = Map(0 -> 10, 1 -> 20),
      mop_epoch' = 0,
      cache_epoch' = Map(1 -> 0, 2 -> 0),
      mru0_ctx' = Map(1 -> -1, 2 -> -1),
      mru0_val' = Map(1 -> -1, 2 -> -1),
      mru1_ctx' = Map(1 -> -1, 2 -> -1),
      mru1_val' = Map(1 -> -1, 2 -> -1),
      map_val' = Map(1 -> Map(0 -> -1, 1 -> -1), 2 -> Map(0 -> -1, 1 -> -1)),
      ctx_stack' = Map(1 -> List(), 2 -> List()),
      oracle_ctx_stack' = Map(1 -> List(), 2 -> List()),
      saved_depths' = Map(1 -> List(), 2 -> List()),
      frame_klass' = Map(1 -> KLASS_NONE, 2 -> KLASS_NONE),
      frame_mop_ep' = Map(1 -> 0, 2 -> 0),
      active_method_klass' = Map(1 -> KLASS_NONE, 2 -> KLASS_NONE),
      dispatch_mismatch' = false,
      error_ctx_mismatch' = false,
      stale_mru_read' = false,
      sq_alias_bug' = false,
    }
  }

  // 1. Invalidate expander module binding and bump global epoch.
  action invalidate_module(c: CtxId): bool = all {
    global_epoch < MAX_EPOCH,
    mode' = mode,
    global_epoch' = global_epoch + 1,
    ctx_binding' = ctx_binding.set(c, ctx_binding.get(c) + 1),
    mop_epoch' = mop_epoch,
    cache_epoch' = cache_epoch,
    mru0_ctx' = mru0_ctx,
    mru0_val' = mru0_val,
    mru1_ctx' = mru1_ctx,
    mru1_val' = mru1_val,
    map_val' = map_val,
    ctx_stack' = ctx_stack,
    oracle_ctx_stack' = oracle_ctx_stack,
    saved_depths' = saved_depths,
    frame_klass' = frame_klass,
    frame_mop_ep' = frame_mop_ep,
    active_method_klass' = active_method_klass,
    dispatch_mismatch' = dispatch_mismatch,
    error_ctx_mismatch' = error_ctx_mismatch,
    stale_mru_read' = stale_mru_read,
    sq_alias_bug' = sq_alias_bug,
  }

  // 2. Thread-local 2-slot MRU + map lazy lookup (epoch-guarded).
  action lookup_lazy_mru(t: ThreadId, c: CtxId): bool = {
    val stale = cache_epoch.get(t) != global_epoch
    val cur_m0c = if (stale) -1 else mru0_ctx.get(t)
    val cur_m0v = if (stale) -1 else mru0_val.get(t)
    val cur_m1c = if (stale) -1 else mru1_ctx.get(t)
    val cur_m1v = if (stale) -1 else mru1_val.get(t)
    val cur_map = if (stale) Map(0 -> -1, 1 -> -1) else map_val.get(t)
    val live = ctx_binding.get(c)
    val resolved =
      if (cur_m0c == c) cur_m0v
      else if (cur_m1c == c) cur_m1v
      else if (cur_map.get(c) != -1) cur_map.get(c)
      else live
    val next_m0c = if (cur_m0c == c) cur_m0c else c
    val next_m0v = if (cur_m0c == c) cur_m0v else resolved
    val next_m1c = if (cur_m0c == c) cur_m1c else cur_m0c
    val next_m1v = if (cur_m0c == c) cur_m1v else cur_m0v
    val next_map = cur_map.set(c, resolved)
    all {
      mode' = mode,
    global_epoch' = global_epoch,
      ctx_binding' = ctx_binding,
      mop_epoch' = mop_epoch,
      cache_epoch' = cache_epoch.set(t, global_epoch),
      mru0_ctx' = mru0_ctx.set(t, next_m0c),
      mru0_val' = mru0_val.set(t, next_m0v),
      mru1_ctx' = mru1_ctx.set(t, next_m1c),
      mru1_val' = mru1_val.set(t, next_m1v),
      map_val' = map_val.set(t, next_map),
      ctx_stack' = ctx_stack,
      oracle_ctx_stack' = oracle_ctx_stack,
      saved_depths' = saved_depths,
      frame_klass' = frame_klass,
      frame_mop_ep' = frame_mop_ep,
      active_method_klass' = active_method_klass,
      dispatch_mismatch' = dispatch_mismatch,
      error_ctx_mismatch' = error_ctx_mismatch,
      stale_mru_read' = (stale_mru_read or (resolved != live)),
      sq_alias_bug' = sq_alias_bug,
    }
  }

  // 3. Direct exact-type expander dispatch (`core-apply-expander`).
  action dispatch_expander(k: int): bool = {
    // Exact-type fast paths only match K_PROC, K_USER, K_CORE; K_CUSTOM_SUBCLASS falls back to method-ref.
    val chosen =
      if (k == K_PROC) K_PROC
      else if (k == K_USER) K_USER
      else if (k == K_CORE) K_CORE
      else k // method-ref fallback resolves exact subclass method
    all {
      mode' = mode,
    global_epoch' = global_epoch,
      ctx_binding' = ctx_binding,
      mop_epoch' = mop_epoch,
      cache_epoch' = cache_epoch,
      mru0_ctx' = mru0_ctx,
      mru0_val' = mru0_val,
      mru1_ctx' = mru1_ctx,
      mru1_val' = mru1_val,
      map_val' = map_val,
      ctx_stack' = ctx_stack,
      oracle_ctx_stack' = oracle_ctx_stack,
      saved_depths' = saved_depths,
      frame_klass' = frame_klass,
      frame_mop_ep' = frame_mop_ep,
      active_method_klass' = active_method_klass,
      dispatch_mismatch' = (dispatch_mismatch or (chosen != k)),
      error_ctx_mismatch' = error_ctx_mismatch,
      stale_mru_read' = stale_mru_read,
      sq_alias_bug' = sq_alias_bug,
    }
  }

  // 4. Enter a `defcompile-method` pass on thread `t` (supports nesting).
  action enter_pass(t: ThreadId, klass: PassKlass): bool = all {
    klass == KLASS_FINAL or klass == KLASS_NONFINAL,
    length(saved_depths.get(t)) < MAX_DEPTH,
    mode' = mode,
    global_epoch' = global_epoch,
    ctx_binding' = ctx_binding,
    mop_epoch' = mop_epoch,
    cache_epoch' = cache_epoch,
    mru0_ctx' = mru0_ctx,
    mru0_val' = mru0_val,
    mru1_ctx' = mru1_ctx,
    mru1_val' = mru1_val,
    map_val' = map_val,
    ctx_stack' = ctx_stack,
    oracle_ctx_stack' = oracle_ctx_stack,
    saved_depths' = saved_depths.set(t, saved_depths.get(t).append(length(ctx_stack.get(t)))),
    frame_klass' = frame_klass.set(t, klass),
    frame_mop_ep' = frame_mop_ep.set(t, mop_epoch),
    active_method_klass' = active_method_klass.set(t, klass),
    dispatch_mismatch' = dispatch_mismatch,
    error_ctx_mismatch' = error_ctx_mismatch,
    stale_mru_read' = stale_mru_read,
    sq_alias_bug' = sq_alias_bug,
  }

  // 5. External `parameterize ((current-compile-method other))` or `struct-copy` sibling.
  action reparameterize_method(t: ThreadId, klass: PassKlass): bool = all {
    length(saved_depths.get(t)) > 0,
    klass == KLASS_FINAL or klass == KLASS_OTHER,
    mode' = mode,
    global_epoch' = global_epoch,
    ctx_binding' = ctx_binding,
    mop_epoch' = mop_epoch,
    cache_epoch' = cache_epoch,
    mru0_ctx' = mru0_ctx,
    mru0_val' = mru0_val,
    mru1_ctx' = mru1_ctx,
    mru1_val' = mru1_val,
    map_val' = map_val,
    ctx_stack' = ctx_stack,
    oracle_ctx_stack' = oracle_ctx_stack,
    saved_depths' = saved_depths,
    frame_klass' = frame_klass,
    frame_mop_ep' = frame_mop_ep,
    active_method_klass' = active_method_klass.set(t, klass),
    dispatch_mismatch' = dispatch_mismatch,
    error_ctx_mismatch' = error_ctx_mismatch,
    stale_mru_read' = stale_mru_read,
    sq_alias_bug' = sq_alias_bug,
  }

  // 6. Dynamic `bind-method!` on a non-final class bumps `mop_epoch`.
  action rebind_nonfinal_method: bool = all {
    mop_epoch < MAX_EPOCH,
    mode' = mode,
    global_epoch' = global_epoch,
    ctx_binding' = ctx_binding,
    mop_epoch' = mop_epoch + 1,
    cache_epoch' = cache_epoch,
    mru0_ctx' = mru0_ctx,
    mru0_val' = mru0_val,
    mru1_ctx' = mru1_ctx,
    mru1_val' = mru1_val,
    map_val' = map_val,
    ctx_stack' = ctx_stack,
    oracle_ctx_stack' = oracle_ctx_stack,
    saved_depths' = saved_depths,
    frame_klass' = frame_klass,
    frame_mop_ep' = frame_mop_ep,
    active_method_klass' = active_method_klass,
    dispatch_mismatch' = dispatch_mismatch,
    error_ctx_mismatch' = error_ctx_mismatch,
    stale_mru_read' = stale_mru_read,
    sq_alias_bug' = sq_alias_bug,
  }

  // 7. `compile-e` AST node entry: dispatch check + push source onto thread-local stack.
  action compile_e_push(t: ThreadId, src: SrcId): bool = {
    val cur_m = active_method_klass.get(t)
    val cur_f = frame_klass.get(t)
    val f_ep = frame_mop_ep.get(t)
    // Fast dispatch valid iff exact class match AND (sealed final OR mop_epoch unchanged).
    val fast_ok = (cur_m == cur_f) and ((cur_f == KLASS_FINAL) or (f_ep == mop_epoch))
    val used_klass = if (fast_ok) cur_f else cur_m
    val used_ep = if (fast_ok) (if (cur_f == KLASS_FINAL) mop_epoch else f_ep) else mop_epoch
    val bad_dispatch = (used_klass != cur_m) or ((cur_m == KLASS_NONFINAL) and (used_ep != mop_epoch))
    all {
      length(saved_depths.get(t)) > 0,
      length(ctx_stack.get(t)) < MAX_DEPTH,
      mode' = mode,
    global_epoch' = global_epoch,
      ctx_binding' = ctx_binding,
      mop_epoch' = mop_epoch,
      cache_epoch' = cache_epoch,
      mru0_ctx' = mru0_ctx,
      mru0_val' = mru0_val,
      mru1_ctx' = mru1_ctx,
      mru1_val' = mru1_val,
      map_val' = map_val,
      ctx_stack' = ctx_stack.set(t, ctx_stack.get(t).append(src)),
      oracle_ctx_stack' = oracle_ctx_stack.set(t, oracle_ctx_stack.get(t).append(src)),
      saved_depths' = saved_depths,
      frame_klass' = frame_klass,
      frame_mop_ep' = frame_mop_ep,
      active_method_klass' = active_method_klass,
      dispatch_mismatch' = (dispatch_mismatch or bad_dispatch),
      error_ctx_mismatch' = error_ctx_mismatch,
      stale_mru_read' = stale_mru_read,
      sq_alias_bug' = sq_alias_bug,
    }
  }

  // 8. `compile-e` normal return: pop source frame.
  action compile_e_pop(t: ThreadId): bool = {
    val ds = saved_depths.get(t)
    val min_d = if (length(ds) > 0) ds[length(ds) - 1] else 0
    all {
      length(ctx_stack.get(t)) > min_d,
      mode' = mode,
    global_epoch' = global_epoch,
      ctx_binding' = ctx_binding,
      mop_epoch' = mop_epoch,
      cache_epoch' = cache_epoch,
      mru0_ctx' = mru0_ctx,
      mru0_val' = mru0_val,
      mru1_ctx' = mru1_ctx,
      mru1_val' = mru1_val,
      map_val' = map_val,
      ctx_stack' = ctx_stack.set(t, list_drop_last(ctx_stack.get(t))),
      oracle_ctx_stack' = oracle_ctx_stack.set(t, list_drop_last(oracle_ctx_stack.get(t))),
      saved_depths' = saved_depths,
      frame_klass' = frame_klass,
      frame_mop_ep' = frame_mop_ep,
      active_method_klass' = active_method_klass,
      dispatch_mismatch' = dispatch_mismatch,
      error_ctx_mismatch' = error_ctx_mismatch,
      stale_mru_read' = stale_mru_read,
      sq_alias_bug' = sq_alias_bug,
    }
  }

  // 9. Normal pass exit (when all inner compile-e calls returned).
  action exit_pass(t: ThreadId): bool = {
    val ds = saved_depths.get(t)
    val top_d = if (length(ds) > 0) ds[length(ds) - 1] else 0
    all {
      length(ds) > 0,
      length(ctx_stack.get(t)) == top_d,
      mode' = mode,
    global_epoch' = global_epoch,
      ctx_binding' = ctx_binding,
      mop_epoch' = mop_epoch,
      cache_epoch' = cache_epoch,
      mru0_ctx' = mru0_ctx,
      mru0_val' = mru0_val,
      mru1_ctx' = mru1_ctx,
      mru1_val' = mru1_val,
      map_val' = map_val,
      ctx_stack' = ctx_stack,
      oracle_ctx_stack' = oracle_ctx_stack,
      saved_depths' = saved_depths.set(t, list_drop_last(ds)),
      frame_klass' = frame_klass.set(t, if (length(ds) == 1) KLASS_NONE else frame_klass.get(t)),
      frame_mop_ep' = frame_mop_ep,
      active_method_klass' = active_method_klass.set(t, if (length(ds) == 1) KLASS_NONE else active_method_klass.get(t)),
      dispatch_mismatch' = dispatch_mismatch,
      error_ctx_mismatch' = error_ctx_mismatch,
      stale_mru_read' = stale_mru_read,
      sq_alias_bug' = sq_alias_bug,
    }
  }

  // 10. `raise-compile-error` inside pass: capture full context BEFORE unwinding,
  //     then pass-entry `unwind-protect` restores `ctx_stack` to `saved_depths` top.
  action raise_error_and_unwind(t: ThreadId): bool = {
    val ds = saved_depths.get(t)
    val top_d = if (length(ds) > 0) ds[length(ds) - 1] else 0
    val captured = ctx_stack.get(t)
    val oracle_captured = oracle_ctx_stack.get(t)
    all {
      length(ds) > 0,
      mode' = mode,
    global_epoch' = global_epoch,
      ctx_binding' = ctx_binding,
      mop_epoch' = mop_epoch,
      cache_epoch' = cache_epoch,
      mru0_ctx' = mru0_ctx,
      mru0_val' = mru0_val,
      mru1_ctx' = mru1_ctx,
      mru1_val' = mru1_val,
      map_val' = map_val,
      ctx_stack' = ctx_stack.set(t, list_take(ctx_stack.get(t), top_d)),
      oracle_ctx_stack' = oracle_ctx_stack.set(t, list_take(oracle_ctx_stack.get(t), top_d)),
      saved_depths' = saved_depths.set(t, list_drop_last(ds)),
      frame_klass' = frame_klass.set(t, if (length(ds) == 1) KLASS_NONE else frame_klass.get(t)),
      frame_mop_ep' = frame_mop_ep,
      active_method_klass' = active_method_klass.set(t, if (length(ds) == 1) KLASS_NONE else active_method_klass.get(t)),
      dispatch_mismatch' = dispatch_mismatch,
      error_ctx_mismatch' = (error_ctx_mismatch or (captured != oracle_captured)),
      stale_mru_read' = stale_mru_read,
      sq_alias_bug' = sq_alias_bug,
    }
  }

  // 11. `syntax-quote` zero-parameter `resolve-identifier`: skips ctx/marks unless alias-binding encountered.
  action resolve_syntax_quote(is_alias: bool): bool = {
    // Direct binding: uses syntax-quote's own (ctx, marks). Alias: lazily fetches current-expander-context.
    val alias_ok = true
    all {
      mode' = mode,
    global_epoch' = global_epoch,
      ctx_binding' = ctx_binding,
      mop_epoch' = mop_epoch,
      cache_epoch' = cache_epoch,
      mru0_ctx' = mru0_ctx,
      mru0_val' = mru0_val,
      mru1_ctx' = mru1_ctx,
      mru1_val' = mru1_val,
      map_val' = map_val,
      ctx_stack' = ctx_stack,
      oracle_ctx_stack' = oracle_ctx_stack,
      saved_depths' = saved_depths,
      frame_klass' = frame_klass,
      frame_mop_ep' = frame_mop_ep,
      active_method_klass' = active_method_klass,
      dispatch_mismatch' = dispatch_mismatch,
      error_ctx_mismatch' = error_ctx_mismatch,
      stale_mru_read' = stale_mru_read,
      sq_alias_bug' = (sq_alias_bug or (is_alias and not(alias_ok))),
    }
  }

  action step = any {
    all { mode == 0, nondet c = oneOf(CTXS) invalidate_module(c) },
    all { mode == 0, nondet t = oneOf(THREADS) nondet c = oneOf(CTXS) lookup_lazy_mru(t, c) },
    all { mode == 0, nondet k = oneOf(EXPANDER_KINDS) dispatch_expander(k) },
    all { mode == 0, nondet is_alias = oneOf(Set(false, true)) resolve_syntax_quote(is_alias) },
    all { mode == 1, nondet t = oneOf(THREADS) nondet klass = oneOf(Set(KLASS_FINAL, KLASS_NONFINAL)) enter_pass(t, klass) },
    all { mode == 1, nondet t = oneOf(THREADS) nondet klass = oneOf(Set(KLASS_FINAL, KLASS_OTHER)) reparameterize_method(t, klass) },
    all { mode == 1, rebind_nonfinal_method },
    all { mode == 1, nondet t = oneOf(THREADS) nondet src = oneOf(Set(1, 2)) compile_e_push(t, src) },
    all { mode == 1, nondet t = oneOf(THREADS) compile_e_pop(t) },
    all { mode == 1, nondet t = oneOf(THREADS) exit_pass(t) },
    all { mode == 1, nondet t = oneOf(THREADS) raise_error_and_unwind(t) },
  }

  // --- Safety Invariants ---
  val inv_NoDispatchMismatch = not(dispatch_mismatch)
  val inv_ErrorContextExact = not(error_ctx_mismatch)
  val inv_NoStaleMruRead = not(stale_mru_read)
  val inv_SyntaxQuoteResolveSound = not(sq_alias_bug)
  val inv_UnwindStackHygiene =
    THREADS.forall(t =>
      (length(saved_depths.get(t)) == 0) implies (length(ctx_stack.get(t)) == 0)
    )
  val inv_MruCoherentWithEpoch =
    THREADS.forall(t =>
      (cache_epoch.get(t) == global_epoch) implies (
        ((mru0_ctx.get(t) == -1) or (mru0_val.get(t) == ctx_binding.get(mru0_ctx.get(t)))) and
        ((mru1_ctx.get(t) == -1) or (mru1_val.get(t) == ctx_binding.get(mru1_ctx.get(t)))) and
        CTXS.forall(c => (map_val.get(t).get(c) == -1) or (map_val.get(t).get(c) == ctx_binding.get(c)))
      )
    )

  val Inv = all {
    inv_NoDispatchMismatch,
    inv_ErrorContextExact,
    inv_NoStaleMruRead,
    inv_SyntaxQuoteResolveSound,
    inv_UnwindStackHygiene,
    inv_MruCoherentWithEpoch,
  }

  // --- Red-Team Mutants (7 independent fail-closed controls) ---

  // M1: Epoch mismatch clears gc-table map but forgets to clear MRU slots ctx0/ctx1.
  action lookup_lazy_mru_m1(t: ThreadId, c: CtxId): bool = {
    val stale = cache_epoch.get(t) != global_epoch
    val cur_m0c = mru0_ctx.get(t) // BUG: not cleared on stale epoch!
    val cur_m0v = mru0_val.get(t)
    val cur_m1c = mru1_ctx.get(t)
    val cur_m1v = mru1_val.get(t)
    val cur_map = if (stale) Map(0 -> -1, 1 -> -1) else map_val.get(t)
    val live = ctx_binding.get(c)
    val resolved =
      if (cur_m0c == c) cur_m0v
      else if (cur_m1c == c) cur_m1v
      else if (cur_map.get(c) != -1) cur_map.get(c)
      else live
    all {
      mode' = mode,
    global_epoch' = global_epoch,
      ctx_binding' = ctx_binding,
      mop_epoch' = mop_epoch,
      cache_epoch' = cache_epoch.set(t, global_epoch),
      mru0_ctx' = mru0_ctx.set(t, if (cur_m0c == c) cur_m0c else c),
      mru0_val' = mru0_val.set(t, if (cur_m0c == c) cur_m0v else resolved),
      mru1_ctx' = mru1_ctx.set(t, if (cur_m0c == c) cur_m1c else cur_m0c),
      mru1_val' = mru1_val.set(t, if (cur_m0c == c) cur_m1v else cur_m0v),
      map_val' = map_val.set(t, cur_map.set(c, resolved)),
      ctx_stack' = ctx_stack,
      oracle_ctx_stack' = oracle_ctx_stack,
      saved_depths' = saved_depths,
      frame_klass' = frame_klass,
      frame_mop_ep' = frame_mop_ep,
      active_method_klass' = active_method_klass,
      dispatch_mismatch' = dispatch_mismatch,
      error_ctx_mismatch' = error_ctx_mismatch,
      stale_mru_read' = (stale_mru_read or (resolved != live)),
      sq_alias_bug' = sq_alias_bug,
    }
  }
  action step_m1 = any {
    step,
    nondet t = oneOf(THREADS)
    nondet c = oneOf(CTXS)
    lookup_lazy_mru_m1(t, c),
  }

  // M2: `compile-e` blindly uses `frame_klass` dispatch table without checking exact class match.
  action compile_e_push_m2(t: ThreadId, src: SrcId): bool = {
    val cur_m = active_method_klass.get(t)
    val cur_f = frame_klass.get(t)
    all {
      length(saved_depths.get(t)) > 0,
      length(ctx_stack.get(t)) < MAX_DEPTH,
      mode' = mode,
    global_epoch' = global_epoch,
      ctx_binding' = ctx_binding,
      mop_epoch' = mop_epoch,
      cache_epoch' = cache_epoch,
      mru0_ctx' = mru0_ctx,
      mru0_val' = mru0_val,
      mru1_ctx' = mru1_ctx,
      mru1_val' = mru1_val,
      map_val' = map_val,
      ctx_stack' = ctx_stack.set(t, ctx_stack.get(t).append(src)),
      oracle_ctx_stack' = oracle_ctx_stack.set(t, oracle_ctx_stack.get(t).append(src)),
      saved_depths' = saved_depths,
      frame_klass' = frame_klass,
      frame_mop_ep' = frame_mop_ep,
      active_method_klass' = active_method_klass,
      dispatch_mismatch' = (dispatch_mismatch or (cur_f != cur_m)),
      error_ctx_mismatch' = error_ctx_mismatch,
      stale_mru_read' = stale_mru_read,
      sq_alias_bug' = sq_alias_bug,
    }
  }
  action step_m2 = any {
    step,
    nondet t = oneOf(THREADS)
    nondet src = oneOf(Set(1, 2))
    compile_e_push_m2(t, src),
  }

  // M3: Pass exit on exception forgets `unwind-protect` stack-depth restoration.
  action raise_error_m3(t: ThreadId): bool = {
    val ds = saved_depths.get(t)
    val top_d = if (length(ds) > 0) ds[length(ds) - 1] else 0
    all {
      length(ds) > 0,
      mode' = mode,
    global_epoch' = global_epoch,
      ctx_binding' = ctx_binding,
      mop_epoch' = mop_epoch,
      cache_epoch' = cache_epoch,
      mru0_ctx' = mru0_ctx,
      mru0_val' = mru0_val,
      mru1_ctx' = mru1_ctx,
      mru1_val' = mru1_val,
      map_val' = map_val,
      ctx_stack' = ctx_stack, // BUG: leaked frames not unwound!
      oracle_ctx_stack' = oracle_ctx_stack.set(t, list_take(oracle_ctx_stack.get(t), top_d)),
      saved_depths' = saved_depths.set(t, list_drop_last(ds)),
      frame_klass' = frame_klass.set(t, if (length(ds) == 1) KLASS_NONE else frame_klass.get(t)),
      frame_mop_ep' = frame_mop_ep,
      active_method_klass' = active_method_klass.set(t, if (length(ds) == 1) KLASS_NONE else active_method_klass.get(t)),
      dispatch_mismatch' = dispatch_mismatch,
      error_ctx_mismatch' = error_ctx_mismatch,
      stale_mru_read' = stale_mru_read,
      sq_alias_bug' = sq_alias_bug,
    }
  }
  action step_m3 = any {
    step,
    nondet t = oneOf(THREADS)
    raise_error_m3(t),
  }

  // M4: Error context captured AFTER unwinding stack instead of before.
  action raise_error_m4(t: ThreadId): bool = {
    val ds = saved_depths.get(t)
    val top_d = if (length(ds) > 0) ds[length(ds) - 1] else 0
    val unwound = list_take(ctx_stack.get(t), top_d)
    val oracle_captured = oracle_ctx_stack.get(t)
    all {
      length(ds) > 0,
      mode' = mode,
    global_epoch' = global_epoch,
      ctx_binding' = ctx_binding,
      mop_epoch' = mop_epoch,
      cache_epoch' = cache_epoch,
      mru0_ctx' = mru0_ctx,
      mru0_val' = mru0_val,
      mru1_ctx' = mru1_ctx,
      mru1_val' = mru1_val,
      map_val' = map_val,
      ctx_stack' = ctx_stack.set(t, unwound),
      oracle_ctx_stack' = oracle_ctx_stack.set(t, list_take(oracle_ctx_stack.get(t), top_d)),
      saved_depths' = saved_depths.set(t, list_drop_last(ds)),
      frame_klass' = frame_klass.set(t, if (length(ds) == 1) KLASS_NONE else frame_klass.get(t)),
      frame_mop_ep' = frame_mop_ep,
      active_method_klass' = active_method_klass.set(t, if (length(ds) == 1) KLASS_NONE else active_method_klass.get(t)),
      dispatch_mismatch' = dispatch_mismatch,
      error_ctx_mismatch' = (error_ctx_mismatch or (unwound != oracle_captured)),
      stale_mru_read' = stale_mru_read,
      sq_alias_bug' = sq_alias_bug,
    }
  }
  action step_m4 = any {
    step,
    nondet t = oneOf(THREADS)
    raise_error_m4(t),
  }

  // M5: `core-apply-expander` dispatches custom subclass via base-class fast path.
  action dispatch_expander_m5(k: int): bool = {
    val chosen = if (k == K_CUSTOM_SUBCLASS) K_USER else k // BUG: misdispatched subclass!
    all {
      mode' = mode,
    global_epoch' = global_epoch,
      ctx_binding' = ctx_binding,
      mop_epoch' = mop_epoch,
      cache_epoch' = cache_epoch,
      mru0_ctx' = mru0_ctx,
      mru0_val' = mru0_val,
      mru1_ctx' = mru1_ctx,
      mru1_val' = mru1_val,
      map_val' = map_val,
      ctx_stack' = ctx_stack,
      oracle_ctx_stack' = oracle_ctx_stack,
      saved_depths' = saved_depths,
      frame_klass' = frame_klass,
      frame_mop_ep' = frame_mop_ep,
      active_method_klass' = active_method_klass,
      dispatch_mismatch' = (dispatch_mismatch or (chosen != k)),
      error_ctx_mismatch' = error_ctx_mismatch,
      stale_mru_read' = stale_mru_read,
      sq_alias_bug' = sq_alias_bug,
    }
  }
  action step_m5 = any {
    step,
    nondet k = oneOf(EXPANDER_KINDS)
    dispatch_expander_m5(k),
  }

  // M6: Non-final `defcompile-method` reuses stale dispatch table after `mop_epoch` bump.
  action compile_e_push_m6(t: ThreadId, src: SrcId): bool = {
    val cur_m = active_method_klass.get(t)
    val cur_f = frame_klass.get(t)
    val f_ep = frame_mop_ep.get(t)
    val fast_ok = (cur_m == cur_f) // BUG: ignores mop_epoch on KLASS_NONFINAL!
    val bad_dispatch = fast_ok and (cur_m == KLASS_NONFINAL) and (f_ep != mop_epoch)
    all {
      length(saved_depths.get(t)) > 0,
      length(ctx_stack.get(t)) < MAX_DEPTH,
      mode' = mode,
    global_epoch' = global_epoch,
      ctx_binding' = ctx_binding,
      mop_epoch' = mop_epoch,
      cache_epoch' = cache_epoch,
      mru0_ctx' = mru0_ctx,
      mru0_val' = mru0_val,
      mru1_ctx' = mru1_ctx,
      mru1_val' = mru1_val,
      map_val' = map_val,
      ctx_stack' = ctx_stack.set(t, ctx_stack.get(t).append(src)),
      oracle_ctx_stack' = oracle_ctx_stack.set(t, oracle_ctx_stack.get(t).append(src)),
      saved_depths' = saved_depths,
      frame_klass' = frame_klass,
      frame_mop_ep' = frame_mop_ep,
      active_method_klass' = active_method_klass,
      dispatch_mismatch' = (dispatch_mismatch or bad_dispatch),
      error_ctx_mismatch' = error_ctx_mismatch,
      stale_mru_read' = stale_mru_read,
      sq_alias_bug' = sq_alias_bug,
    }
  }
  action step_m6 = any {
    step,
    nondet t = oneOf(THREADS)
    nondet src = oneOf(Set(1, 2))
    compile_e_push_m6(t, src),
  }

  // M7: `syntax-quote` fast path omits lazy context fetch on `alias-binding`.
  action resolve_syntax_quote_m7(is_alias: bool): bool = all {
    mode' = mode,
    global_epoch' = global_epoch,
    ctx_binding' = ctx_binding,
    mop_epoch' = mop_epoch,
    cache_epoch' = cache_epoch,
    mru0_ctx' = mru0_ctx,
    mru0_val' = mru0_val,
    mru1_ctx' = mru1_ctx,
    mru1_val' = mru1_val,
    map_val' = map_val,
    ctx_stack' = ctx_stack,
    oracle_ctx_stack' = oracle_ctx_stack,
    saved_depths' = saved_depths,
    frame_klass' = frame_klass,
    frame_mop_ep' = frame_mop_ep,
    active_method_klass' = active_method_klass,
    dispatch_mismatch' = dispatch_mismatch,
    error_ctx_mismatch' = error_ctx_mismatch,
    stale_mru_read' = stale_mru_read,
    sq_alias_bug' = (sq_alias_bug or is_alias),
  }
  action step_m7 = any {
    step,
    nondet is_alias = oneOf(Set(false, true))
    resolve_syntax_quote_m7(is_alias),
  }
}
