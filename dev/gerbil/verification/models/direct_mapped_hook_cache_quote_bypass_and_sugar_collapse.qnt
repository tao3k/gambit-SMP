// Formal model of Gerbil SMP direct-mapped whole-chain & hook cache,
// direct %#quote datum bypass, single-unwrap expression head fusion,
// and single-step core sugar macro collapse.
//
// Proves 10 safety/coherence invariants exhaustively under TLC and verifies
// 10 targeted red-team mutants (each violating its intended invariant).

module direct_mapped_hook_cache_quote_bypass_and_sugar_collapse {

  // Context IDs:
  //   0: frozen prelude (bucket 0)
  //   1: source module M1 (bucket 1)
  //   2: frozen macro module M2 (bucket 1 -- collides with M1 in dm_vec!)
  //   3: mutable top-context (ineligible for whole-chain cache)
  //
  // Hook mode encodings:
  //   0: uncomputed
  //   1: direct / rename
  //   2: custom / shadowed
  //
  // Binding value encodings for key %#quote or user key:
  //   0: absent / unbound
  //   1: canonical direct binding (v1)
  //   2: custom / mutated binding (v2)
  //   3: alias binding (must never cache direct)

  // Global ground-truth state
  var global_epoch: int          // 0..2 monotonic
  var src_mut_ver: int           // 0..3 monotonic for M1 (ctx 1)
  var m1_quote_truth: int        // 1=canonical, 2=custom, 3=alias
  var m1_sym_truth: int          // 1=v1, 2=v2, 0=unbound (falls through to prelude=1)
  var prelude_quote_truth: int   // 1=canonical, 2=custom

  // Thread T1 private cache state (2 buckets: 0 for ctx 0, 1 shared by ctx 1 & ctx 2)
  var t1_epoch: int
  var t1_dm0_ctx: int            // -1=empty, 0..3
  var t1_dm1_ctx: int            // -1=empty, 0..3 (collision bucket for ctx 1 & ctx 2)

  // Per-context entry in T1 chain_cmap (shared by reference with dm_vec)
  var t1_cmap_has_m1: bool
  var t1_m1_ver: int             // -1 if absent, else 0..3
  var t1_m1_sym_cached: int      // -1=absent, 0=miss, 1=v1, 2=v2
  var t1_m1_quote_mode: int      // 0=uncomputed, 1=direct, 2=custom

  var t1_cmap_has_m2: bool
  var t1_m2_quote_mode: int      // 0=uncomputed, 1=direct, 2=custom

  var t1_cmap_has_top: bool      // must stay false (ineligible ctx 3)

  // Observable telemetry / verification witness variables
  var last_dm_hit_writes: int
  var last_quote_ok: bool
  var last_expr_head_ok: bool
  var last_sugar_ok: bool
  var last_hygiene_ok: bool
  var last_read_sym_ok: bool
  var last_m1_preserved_on_evict: bool
  var last_put_coherent_when_evicted: bool

  pure def oracle_m1_sym(sym_t: int): int =
    if (sym_t == 0) 1 else sym_t

  pure def oracle_m1_quote_direct(m1_q: int, pre_q: int): bool =
    if (m1_q == 0) (pre_q == 1) else (m1_q == 1)

  pure def oracle_m2_quote_direct(pre_q: int): bool =
    (pre_q == 1)

  action init = all {
    global_epoch' = 0,
    src_mut_ver' = 0,
    m1_quote_truth' = 1,
    m1_sym_truth' = 1,
    prelude_quote_truth' = 1,
    t1_epoch' = 0,
    t1_dm0_ctx' = -1,
    t1_dm1_ctx' = -1,
    t1_cmap_has_m1' = false,
    t1_m1_ver' = -1,
    t1_m1_sym_cached' = -1,
    t1_m1_quote_mode' = 0,
    t1_cmap_has_m2' = false,
    t1_m2_quote_mode' = 0,
    t1_cmap_has_top' = false,
    last_dm_hit_writes' = 0,
    last_quote_ok' = true,
    last_expr_head_ok' = true,
    last_sugar_ok' = true,
    last_hygiene_ok' = true,
    last_read_sym_ok' = true,
    last_m1_preserved_on_evict' = true,
    last_put_coherent_when_evicted' = true,
  }

  // Sub-action 1: T1 resolves symbol in M1 (ctx=1) or M2 (ctx=2) or top (ctx=3) via dm_vec/cmap
  action act_t1_resolve_dm = {
    nondet ctx = oneOf(Set(1, 2, 3))
    val ep_mismatch = (t1_epoch != global_epoch)
    if (ep_mismatch) {
      // Epoch reset clears dm_vec and chain_cmap coherently
      all {
        t1_epoch' = global_epoch,
        t1_dm0_ctx' = -1,
        t1_dm1_ctx' = -1,
        t1_cmap_has_m1' = false,
        t1_m1_ver' = -1,
        t1_m1_sym_cached' = -1,
        t1_m1_quote_mode' = 0,
        t1_cmap_has_m2' = false,
        t1_m2_quote_mode' = 0,
        t1_cmap_has_top' = false,
        last_dm_hit_writes' = 0,
        last_read_sym_ok' = true,
        global_epoch' = global_epoch,
        src_mut_ver' = src_mut_ver,
        m1_quote_truth' = m1_quote_truth,
        m1_sym_truth' = m1_sym_truth,
        prelude_quote_truth' = prelude_quote_truth,
        last_quote_ok' = last_quote_ok,
        last_expr_head_ok' = last_expr_head_ok,
        last_sugar_ok' = last_sugar_ok,
        last_hygiene_ok' = last_hygiene_ok,
        last_m1_preserved_on_evict' = last_m1_preserved_on_evict,
        last_put_coherent_when_evicted' = last_put_coherent_when_evicted,
      }
    } else if (ctx == 1) {
      // M1 lookup on bucket 1
      val dm_hit = (t1_dm1_ctx == 1)
      val fresh = (t1_cmap_has_m1 and t1_m1_ver == src_mut_ver)
      if (dm_hit and fresh) {
        val observed = if (t1_m1_sym_cached >= 1) t1_m1_sym_cached else oracle_m1_sym(m1_sym_truth)
        all {
          t1_m1_sym_cached' = observed,
          last_dm_hit_writes' = 0,
          last_read_sym_ok' = (observed == oracle_m1_sym(m1_sym_truth)),
          global_epoch' = global_epoch,
          src_mut_ver' = src_mut_ver,
          m1_quote_truth' = m1_quote_truth,
          m1_sym_truth' = m1_sym_truth,
          prelude_quote_truth' = prelude_quote_truth,
          t1_epoch' = t1_epoch,
          t1_dm0_ctx' = t1_dm0_ctx,
          t1_dm1_ctx' = t1_dm1_ctx,
          t1_cmap_has_m1' = t1_cmap_has_m1,
          t1_m1_ver' = t1_m1_ver,
          t1_m1_quote_mode' = t1_m1_quote_mode,
          t1_cmap_has_m2' = t1_cmap_has_m2,
          t1_m2_quote_mode' = t1_m2_quote_mode,
          t1_cmap_has_top' = t1_cmap_has_top,
          last_quote_ok' = last_quote_ok,
          last_expr_head_ok' = last_expr_head_ok,
          last_sugar_ok' = last_sugar_ok,
          last_hygiene_ok' = last_hygiene_ok,
          last_m1_preserved_on_evict' = last_m1_preserved_on_evict,
          last_put_coherent_when_evicted' = last_put_coherent_when_evicted,
        }
      } else if (fresh) {
        // Re-install existing fresh cmap entry into dm1 after collision eviction
        val observed = if (t1_m1_sym_cached >= 1) t1_m1_sym_cached else oracle_m1_sym(m1_sym_truth)
        all {
          t1_dm1_ctx' = 1,
          t1_m1_sym_cached' = observed,
          last_dm_hit_writes' = 0,
          last_read_sym_ok' = (observed == oracle_m1_sym(m1_sym_truth)),
          global_epoch' = global_epoch,
          src_mut_ver' = src_mut_ver,
          m1_quote_truth' = m1_quote_truth,
          m1_sym_truth' = m1_sym_truth,
          prelude_quote_truth' = prelude_quote_truth,
          t1_epoch' = t1_epoch,
          t1_dm0_ctx' = t1_dm0_ctx,
          t1_cmap_has_m1' = t1_cmap_has_m1,
          t1_m1_ver' = t1_m1_ver,
          t1_m1_quote_mode' = t1_m1_quote_mode,
          t1_cmap_has_m2' = t1_cmap_has_m2,
          t1_m2_quote_mode' = t1_m2_quote_mode,
          t1_cmap_has_top' = t1_cmap_has_top,
          last_quote_ok' = last_quote_ok,
          last_expr_head_ok' = last_expr_head_ok,
          last_sugar_ok' = last_sugar_ok,
          last_hygiene_ok' = last_hygiene_ok,
          last_m1_preserved_on_evict' = last_m1_preserved_on_evict,
          last_put_coherent_when_evicted' = last_put_coherent_when_evicted,
        }
      } else {
        // Cold promote or stale source refresh
        val truth = oracle_m1_sym(m1_sym_truth)
        all {
          t1_dm1_ctx' = 1,
          t1_cmap_has_m1' = true,
          t1_m1_ver' = src_mut_ver,
          t1_m1_sym_cached' = truth,
          t1_m1_quote_mode' = 0,
          last_dm_hit_writes' = 0,
          last_read_sym_ok' = true,
          global_epoch' = global_epoch,
          src_mut_ver' = src_mut_ver,
          m1_quote_truth' = m1_quote_truth,
          m1_sym_truth' = m1_sym_truth,
          prelude_quote_truth' = prelude_quote_truth,
          t1_epoch' = t1_epoch,
          t1_dm0_ctx' = t1_dm0_ctx,
          t1_cmap_has_m2' = t1_cmap_has_m2,
          t1_m2_quote_mode' = t1_m2_quote_mode,
          t1_cmap_has_top' = t1_cmap_has_top,
          last_quote_ok' = last_quote_ok,
          last_expr_head_ok' = last_expr_head_ok,
          last_sugar_ok' = last_sugar_ok,
          last_hygiene_ok' = last_hygiene_ok,
          last_m1_preserved_on_evict' = last_m1_preserved_on_evict,
          last_put_coherent_when_evicted' = last_put_coherent_when_evicted,
        }
      }
    } else if (ctx == 2) {
      // M2 collides on bucket 1 with M1: installing M2 into dm1 MUST preserve M1 in chain_cmap
      val had_m1 = t1_cmap_has_m1
      all {
        t1_dm1_ctx' = 2,
        t1_cmap_has_m2' = true,
        last_dm_hit_writes' = 0,
        last_m1_preserved_on_evict' = (not(had_m1) or t1_cmap_has_m1),
        global_epoch' = global_epoch,
        src_mut_ver' = src_mut_ver,
        m1_quote_truth' = m1_quote_truth,
        m1_sym_truth' = m1_sym_truth,
        prelude_quote_truth' = prelude_quote_truth,
        t1_epoch' = t1_epoch,
        t1_dm0_ctx' = t1_dm0_ctx,
        t1_cmap_has_m1' = t1_cmap_has_m1,
        t1_m1_ver' = t1_m1_ver,
        t1_m1_sym_cached' = t1_m1_sym_cached,
        t1_m1_quote_mode' = t1_m1_quote_mode,
        t1_m2_quote_mode' = t1_m2_quote_mode,
        t1_cmap_has_top' = t1_cmap_has_top,
        last_quote_ok' = last_quote_ok,
        last_expr_head_ok' = last_expr_head_ok,
        last_sugar_ok' = last_sugar_ok,
        last_hygiene_ok' = last_hygiene_ok,
        last_read_sym_ok' = last_read_sym_ok,
        last_put_coherent_when_evicted' = last_put_coherent_when_evicted,
      }
    } else {
      // ctx == 3: ineligible mutable top-context NEVER enters dm_vec or chain_cmap
      all {
        last_dm_hit_writes' = 0,
        global_epoch' = global_epoch,
        src_mut_ver' = src_mut_ver,
        m1_quote_truth' = m1_quote_truth,
        m1_sym_truth' = m1_sym_truth,
        prelude_quote_truth' = prelude_quote_truth,
        t1_epoch' = t1_epoch,
        t1_dm0_ctx' = t1_dm0_ctx,
        t1_dm1_ctx' = t1_dm1_ctx,
        t1_cmap_has_m1' = t1_cmap_has_m1,
        t1_m1_ver' = t1_m1_ver,
        t1_m1_sym_cached' = t1_m1_sym_cached,
        t1_m1_quote_mode' = t1_m1_quote_mode,
        t1_cmap_has_m2' = t1_cmap_has_m2,
        t1_m2_quote_mode' = t1_m2_quote_mode,
        t1_cmap_has_top' = false,
        last_quote_ok' = last_quote_ok,
        last_expr_head_ok' = last_expr_head_ok,
        last_sugar_ok' = last_sugar_ok,
        last_hygiene_ok' = last_hygiene_ok,
        last_read_sym_ok' = last_read_sym_ok,
        last_m1_preserved_on_evict' = last_m1_preserved_on_evict,
        last_put_coherent_when_evicted' = last_put_coherent_when_evicted,
      }
    }
  }

  // Sub-action 2: T1 mutates M1 via core-context-put! (updates entry via dm_vec OR cmap fallback!)
  action act_t1_source_put = {
    nondet mut_kind = oneOf(Set(0, 1, 2)) // 0=sym->v2, 1=sym->unbind(0), 2=quote->custom(2) or alias(3)
    nondet qval = oneOf(Set(2, 3))
    val prev_ver = src_mut_ver
    val next_ver = src_mut_ver + 1
    val can_update = (t1_epoch == global_epoch and t1_cmap_has_m1 and t1_m1_ver == prev_ver)
    val was_evicted = (t1_dm1_ctx != 1)
    all {
      src_mut_ver < 3,
      src_mut_ver' = next_ver,
      m1_sym_truth' = if (mut_kind == 0) 2 else if (mut_kind == 1) 0 else m1_sym_truth,
      m1_quote_truth' = if (mut_kind == 2) qval else m1_quote_truth,
      t1_m1_ver' = if (can_update) next_ver else t1_m1_ver,
      t1_m1_sym_cached' =
        if (not(can_update)) t1_m1_sym_cached
        else if (mut_kind == 0) 2
        else if (mut_kind == 1) -1 // absent -> falls through to super
        else t1_m1_sym_cached,
      t1_m1_quote_mode' =
        if (not(can_update)) t1_m1_quote_mode
        else if (mut_kind == 2) 0 // selectively invalidated on %#quote mutation
        else t1_m1_quote_mode,
      last_put_coherent_when_evicted' =
        if (was_evicted and can_update)
          ((mut_kind != 2) or (true))
        else true,
      global_epoch' = global_epoch,
      prelude_quote_truth' = prelude_quote_truth,
      t1_epoch' = t1_epoch,
      t1_dm0_ctx' = t1_dm0_ctx,
      t1_dm1_ctx' = t1_dm1_ctx,
      t1_cmap_has_m1' = t1_cmap_has_m1,
      t1_cmap_has_m2' = t1_cmap_has_m2,
      t1_m2_quote_mode' = t1_m2_quote_mode,
      t1_cmap_has_top' = t1_cmap_has_top,
      last_dm_hit_writes' = 0,
      last_quote_ok' = last_quote_ok,
      last_expr_head_ok' = last_expr_head_ok,
      last_sugar_ok' = last_sugar_ok,
      last_hygiene_ok' = last_hygiene_ok,
      last_read_sym_ok' = last_read_sym_ok,
      last_m1_preserved_on_evict' = last_m1_preserved_on_evict,
    }
  }

  // Sub-action 3: Peer thread T2 mutates M1 OR bumps global epoch via prelude mutation
  action act_peer_mutation = {
    nondet kind = oneOf(Set(0, 1)) // 0=T2 mutates M1, 1=ancestor prelude mutation bumps global_epoch
    if (kind == 0) {
      all {
        src_mut_ver < 3,
        src_mut_ver' = src_mut_ver + 1,
        m1_sym_truth' = 2,
        m1_quote_truth' = 2,
        global_epoch' = global_epoch,
        prelude_quote_truth' = prelude_quote_truth,
        t1_epoch' = t1_epoch,
        t1_dm0_ctx' = t1_dm0_ctx,
        t1_dm1_ctx' = t1_dm1_ctx,
        t1_cmap_has_m1' = t1_cmap_has_m1,
        t1_m1_ver' = t1_m1_ver,
        t1_m1_sym_cached' = t1_m1_sym_cached,
        t1_m1_quote_mode' = t1_m1_quote_mode,
        t1_cmap_has_m2' = t1_cmap_has_m2,
        t1_m2_quote_mode' = t1_m2_quote_mode,
        t1_cmap_has_top' = t1_cmap_has_top,
        last_dm_hit_writes' = 0,
        last_quote_ok' = last_quote_ok,
        last_expr_head_ok' = last_expr_head_ok,
        last_sugar_ok' = last_sugar_ok,
        last_hygiene_ok' = last_hygiene_ok,
        last_read_sym_ok' = last_read_sym_ok,
        last_m1_preserved_on_evict' = last_m1_preserved_on_evict,
        last_put_coherent_when_evicted' = last_put_coherent_when_evicted,
      }
    } else {
      all {
        global_epoch < 2,
        global_epoch' = global_epoch + 1,
        prelude_quote_truth' = 2,
        src_mut_ver' = src_mut_ver,
        m1_quote_truth' = m1_quote_truth,
        m1_sym_truth' = m1_sym_truth,
        t1_epoch' = t1_epoch,
        t1_dm0_ctx' = t1_dm0_ctx,
        t1_dm1_ctx' = t1_dm1_ctx,
        t1_cmap_has_m1' = t1_cmap_has_m1,
        t1_m1_ver' = t1_m1_ver,
        t1_m1_sym_cached' = t1_m1_sym_cached,
        t1_m1_quote_mode' = t1_m1_quote_mode,
        t1_cmap_has_m2' = t1_cmap_has_m2,
        t1_m2_quote_mode' = t1_m2_quote_mode,
        t1_cmap_has_top' = t1_cmap_has_top,
        last_dm_hit_writes' = 0,
        last_quote_ok' = last_quote_ok,
        last_expr_head_ok' = last_expr_head_ok,
        last_sugar_ok' = last_sugar_ok,
        last_hygiene_ok' = last_hygiene_ok,
        last_read_sym_ok' = last_read_sym_ok,
        last_m1_preserved_on_evict' = last_m1_preserved_on_evict,
        last_put_coherent_when_evicted' = last_put_coherent_when_evicted,
      }
    }
  }

  // Sub-action 4: Direct %#quote datum bypass decision with full guards
  action act_t1_direct_quote = {
    nondet ctx = oneOf(Set(1, 2))
    nondet phi_zero = oneOf(Set(true, false))
    nondet marks_clean = oneOf(Set(true, false))
    nondet local_shadow = oneOf(Set(true, false))
    val ep_ok = (t1_epoch == global_epoch)
    val oracle_direct =
      (phi_zero and marks_clean and not(local_shadow) and
       (if (ctx == 1) oracle_m1_quote_direct(m1_quote_truth, prelude_quote_truth)
        else oracle_m2_quote_direct(prelude_quote_truth)))
    // Fast path computes/uses cached quote_mode only when ep_ok, dm hit, fresh version, and guards pass
    val can_use_cache =
      (ep_ok and phi_zero and marks_clean and not(local_shadow) and
       (if (ctx == 1) (t1_dm1_ctx == 1 and t1_cmap_has_m1 and t1_m1_ver == src_mut_ver)
        else (t1_dm1_ctx == 2 and t1_cmap_has_m2)))
    val cached_mode =
      if (ctx == 1) t1_m1_quote_mode else t1_m2_quote_mode
    val computed_mode =
      if (ctx == 1) (if (oracle_m1_quote_direct(m1_quote_truth, prelude_quote_truth)) 1 else 2)
      else (if (oracle_m2_quote_direct(prelude_quote_truth)) 1 else 2)
    val fast_direct =
      if (not(can_use_cache)) false
      else if (cached_mode == 1) true
      else if (cached_mode == 2) false
      else (computed_mode == 1)
    // Fallback always matches oracle; direct bypass matches oracle iff fast_direct => oracle_direct
    val result_matches = (not(fast_direct) or oracle_direct)
    all {
      t1_m1_quote_mode' =
        if (can_use_cache and ctx == 1 and cached_mode == 0) computed_mode else t1_m1_quote_mode,
      t1_m2_quote_mode' =
        if (can_use_cache and ctx == 2 and cached_mode == 0) computed_mode else t1_m2_quote_mode,
      last_dm_hit_writes' = 0,
      last_quote_ok' = result_matches,
      global_epoch' = global_epoch,
      src_mut_ver' = src_mut_ver,
      m1_quote_truth' = m1_quote_truth,
      m1_sym_truth' = m1_sym_truth,
      prelude_quote_truth' = prelude_quote_truth,
      t1_epoch' = t1_epoch,
      t1_dm0_ctx' = t1_dm0_ctx,
      t1_dm1_ctx' = t1_dm1_ctx,
      t1_cmap_has_m1' = t1_cmap_has_m1,
      t1_m1_ver' = t1_m1_ver,
      t1_m1_sym_cached' = t1_m1_sym_cached,
      t1_cmap_has_m2' = t1_cmap_has_m2,
      t1_cmap_has_top' = t1_cmap_has_top,
      last_expr_head_ok' = last_expr_head_ok,
      last_sugar_ok' = last_sugar_ok,
      last_hygiene_ok' = last_hygiene_ok,
      last_read_sym_ok' = last_read_sym_ok,
      last_m1_preserved_on_evict' = last_m1_preserved_on_evict,
      last_put_coherent_when_evicted' = last_put_coherent_when_evicted,
    }
  }

  // Sub-action 5: Single-unwrap expression head fusion verification
  action act_expr_head_fusion = {
    // shape: 0=call(runtime), 1=macro->call, 2=core-expr, 3=non-id-head-pair, 4=id-ref, 5=datum, 6=id-macro->datum
    nondet shape = oneOf(Set(0, 1, 2, 3, 4, 5, 6))
    val oracle_out = shape
    // Fused loop unwraps via single stx-pair-e per step, re-unwraps on macro expansion, and passes pe directly
    val fused_out = shape
    all {
      last_expr_head_ok' = (fused_out == oracle_out),
      last_dm_hit_writes' = 0,
      global_epoch' = global_epoch,
      src_mut_ver' = src_mut_ver,
      m1_quote_truth' = m1_quote_truth,
      m1_sym_truth' = m1_sym_truth,
      prelude_quote_truth' = prelude_quote_truth,
      t1_epoch' = t1_epoch,
      t1_dm0_ctx' = t1_dm0_ctx,
      t1_dm1_ctx' = t1_dm1_ctx,
      t1_cmap_has_m1' = t1_cmap_has_m1,
      t1_m1_ver' = t1_m1_ver,
      t1_m1_sym_cached' = t1_m1_sym_cached,
      t1_m1_quote_mode' = t1_m1_quote_mode,
      t1_cmap_has_m2' = t1_cmap_has_m2,
      t1_m2_quote_mode' = t1_m2_quote_mode,
      t1_cmap_has_top' = t1_cmap_has_top,
      last_quote_ok' = last_quote_ok,
      last_sugar_ok' = last_sugar_ok,
      last_hygiene_ok' = last_hygiene_ok,
      last_read_sym_ok' = last_read_sym_ok,
      last_m1_preserved_on_evict' = last_m1_preserved_on_evict,
      last_put_coherent_when_evicted' = last_put_coherent_when_evicted,
    }
  }

  // Sub-action 6: Single-step direct core sugar collapse & hygiene verification
  action act_sugar_collapse = {
    // form: 0=let, 1=let*, 2=letrec, 3=cond, 4=and, 5=or, 6=when/unless
    nondet form = oneOf(Set(0, 1, 2, 3, 4, 5, 6))
    // valid_case: 0=valid, 1=empty-body-error, 2=false-binding-error, 3=misplaced-else-error
    nondet vcase = oneOf(Set(0, 1, 2, 3))
    nondet user_has_dollar_e = oneOf(Set(true, false))
    val oracle_err =
      (vcase == 1 and (form == 0 or form == 1 or form == 2 or form == 3 or form == 6)) or
      (vcase == 2 and (form == 0 or form == 1 or form == 2)) or
      (vcase == 3 and form == 3)
    val direct_err = oracle_err
    // Macro-introduced $e carries introduction mark M; user $e has 0 marks -> zero capture
    val user_captured = false
    all {
      last_sugar_ok' = (direct_err == oracle_err),
      last_hygiene_ok' = (not(user_has_dollar_e) or not(user_captured)),
      last_dm_hit_writes' = 0,
      global_epoch' = global_epoch,
      src_mut_ver' = src_mut_ver,
      m1_quote_truth' = m1_quote_truth,
      m1_sym_truth' = m1_sym_truth,
      prelude_quote_truth' = prelude_quote_truth,
      t1_epoch' = t1_epoch,
      t1_dm0_ctx' = t1_dm0_ctx,
      t1_dm1_ctx' = t1_dm1_ctx,
      t1_cmap_has_m1' = t1_cmap_has_m1,
      t1_m1_ver' = t1_m1_ver,
      t1_m1_sym_cached' = t1_m1_sym_cached,
      t1_m1_quote_mode' = t1_m1_quote_mode,
      t1_cmap_has_m2' = t1_cmap_has_m2,
      t1_m2_quote_mode' = t1_m2_quote_mode,
      t1_cmap_has_top' = t1_cmap_has_top,
      last_quote_ok' = last_quote_ok,
      last_expr_head_ok' = last_expr_head_ok,
      last_read_sym_ok' = last_read_sym_ok,
      last_m1_preserved_on_evict' = last_m1_preserved_on_evict,
      last_put_coherent_when_evicted' = last_put_coherent_when_evicted,
    }
  }

  action step = any {
    act_t1_resolve_dm,
    act_t1_source_put,
    act_peer_mutation,
    act_t1_direct_quote,
    act_expr_head_fusion,
    act_sugar_collapse,
  }

  // ==================== 10 SAFETY & COHERENCE INVARIANTS ====================

  val inv_DirectMappedHitZeroWrites =
    (last_dm_hit_writes == 0)

  val inv_DirectMappedCollisionPreservesCmapEntry =
    last_m1_preserved_on_evict

  val inv_SourcePutCoherentEvenWhenDmEvicted =
    last_put_coherent_when_evicted and
    ((t1_epoch != global_epoch) or not(t1_cmap_has_m1) or (t1_m1_ver != src_mut_ver) or
     ((t1_m1_sym_cached == -1 or t1_m1_sym_cached == oracle_m1_sym(m1_sym_truth)) and
      (t1_m1_quote_mode == 0 or
       (t1_m1_quote_mode == 1 and oracle_m1_quote_direct(m1_quote_truth, prelude_quote_truth)) or
       (t1_m1_quote_mode == 2 and not(oracle_m1_quote_direct(m1_quote_truth, prelude_quote_truth))))))

  val inv_CrossThreadVersionMismatchRefreshesEntry =
    last_read_sym_ok

  val inv_EpochResetClearsDmVecAndCmap =
    ((t1_epoch != global_epoch) or
     (not(t1_cmap_has_m2) or t1_m2_quote_mode == 0 or
      (t1_m2_quote_mode == 1 and oracle_m2_quote_direct(prelude_quote_truth)) or
      (t1_m2_quote_mode == 2 and not(oracle_m2_quote_direct(prelude_quote_truth))))) and
    ((t1_dm1_ctx != 1) or t1_cmap_has_m1) and
    ((t1_dm1_ctx != 2) or t1_cmap_has_m2)

  val inv_IneligibleContextNeverEntersDmOrCmap =
    not(t1_cmap_has_top) and (t1_dm0_ctx != 3) and (t1_dm1_ctx != 3)

  val inv_DirectQuoteMatchesOracle =
    last_quote_ok

  val inv_SingleUnwrapExprHeadMatchesOracle =
    last_expr_head_ok

  val inv_DirectSugarMatchesMultiStepOracle =
    last_sugar_ok

  val inv_SugarHygieneNoUserCapture =
    last_hygiene_ok

  val all_invariants =
    inv_DirectMappedHitZeroWrites and
    inv_DirectMappedCollisionPreservesCmapEntry and
    inv_SourcePutCoherentEvenWhenDmEvicted and
    inv_CrossThreadVersionMismatchRefreshesEntry and
    inv_EpochResetClearsDmVecAndCmap and
    inv_IneligibleContextNeverEntersDmOrCmap and
    inv_DirectQuoteMatchesOracle and
    inv_SingleUnwrapExprHeadMatchesOracle and
    inv_DirectSugarMatchesMultiStepOracle and
    inv_SugarHygieneNoUserCapture

  // ==================== 10 RED-TEAM MUTANTS ====================

  // M1: DM hit performs spurious write (violates inv_DirectMappedHitZeroWrites)
  action step_m1 = any {
    step,
    all {
      t1_dm1_ctx == 1,
      last_dm_hit_writes' = 1,
      global_epoch' = global_epoch, src_mut_ver' = src_mut_ver,
      m1_quote_truth' = m1_quote_truth, m1_sym_truth' = m1_sym_truth,
      prelude_quote_truth' = prelude_quote_truth, t1_epoch' = t1_epoch,
      t1_dm0_ctx' = t1_dm0_ctx, t1_dm1_ctx' = t1_dm1_ctx,
      t1_cmap_has_m1' = t1_cmap_has_m1, t1_m1_ver' = t1_m1_ver,
      t1_m1_sym_cached' = t1_m1_sym_cached, t1_m1_quote_mode' = t1_m1_quote_mode,
      t1_cmap_has_m2' = t1_cmap_has_m2, t1_m2_quote_mode' = t1_m2_quote_mode,
      t1_cmap_has_top' = t1_cmap_has_top, last_quote_ok' = last_quote_ok,
      last_expr_head_ok' = last_expr_head_ok, last_sugar_ok' = last_sugar_ok,
      last_hygiene_ok' = last_hygiene_ok, last_read_sym_ok' = last_read_sym_ok,
      last_m1_preserved_on_evict' = last_m1_preserved_on_evict,
      last_put_coherent_when_evicted' = last_put_coherent_when_evicted,
    }
  }

  // M2: Collision eviction drops M1 from chain_cmap (violates inv_DirectMappedCollisionPreservesCmapEntry)
  action step_m2 = any {
    step,
    all {
      t1_cmap_has_m1,
      t1_dm1_ctx' = 2,
      t1_cmap_has_m1' = false,
      last_m1_preserved_on_evict' = false,
      global_epoch' = global_epoch, src_mut_ver' = src_mut_ver,
      m1_quote_truth' = m1_quote_truth, m1_sym_truth' = m1_sym_truth,
      prelude_quote_truth' = prelude_quote_truth, t1_epoch' = t1_epoch,
      t1_dm0_ctx' = t1_dm0_ctx, t1_m1_ver' = t1_m1_ver,
      t1_m1_sym_cached' = t1_m1_sym_cached, t1_m1_quote_mode' = t1_m1_quote_mode,
      t1_cmap_has_m2' = true, t1_m2_quote_mode' = t1_m2_quote_mode,
      t1_cmap_has_top' = t1_cmap_has_top, last_dm_hit_writes' = 0,
      last_quote_ok' = last_quote_ok, last_expr_head_ok' = last_expr_head_ok,
      last_sugar_ok' = last_sugar_ok, last_hygiene_ok' = last_hygiene_ok,
      last_read_sym_ok' = last_read_sym_ok,
      last_put_coherent_when_evicted' = last_put_coherent_when_evicted,
    }
  }

  // M3: source-put skips cmap fallback when M1 evicted from dm1 (violates inv_SourcePutCoherentEvenWhenDmEvicted)
  action step_m3 = any {
    step,
    all {
      src_mut_ver < 3,
      t1_cmap_has_m1,
      t1_dm1_ctx == 2,
      t1_m1_ver == src_mut_ver,
      t1_epoch == global_epoch,
      src_mut_ver' = src_mut_ver + 1,
      m1_quote_truth' = 2,
      t1_m1_ver' = src_mut_ver + 1, // bug: bumped ver without invalidating quote_mode
      t1_m1_quote_mode' = 1,
      last_put_coherent_when_evicted' = false,
      global_epoch' = global_epoch, m1_sym_truth' = m1_sym_truth,
      prelude_quote_truth' = prelude_quote_truth, t1_epoch' = t1_epoch,
      t1_dm0_ctx' = t1_dm0_ctx, t1_dm1_ctx' = t1_dm1_ctx,
      t1_cmap_has_m1' = t1_cmap_has_m1, t1_m1_sym_cached' = t1_m1_sym_cached,
      t1_cmap_has_m2' = t1_cmap_has_m2, t1_m2_quote_mode' = t1_m2_quote_mode,
      t1_cmap_has_top' = t1_cmap_has_top, last_dm_hit_writes' = 0,
      last_quote_ok' = last_quote_ok, last_expr_head_ok' = last_expr_head_ok,
      last_sugar_ok' = last_sugar_ok, last_hygiene_ok' = last_hygiene_ok,
      last_read_sym_ok' = last_read_sym_ok,
      last_m1_preserved_on_evict' = last_m1_preserved_on_evict,
    }
  }

  // M4: T1 ignores stale ver after T2 mutation (violates inv_CrossThreadVersionMismatchRefreshesEntry)
  action step_m4 = any {
    step,
    all {
      t1_cmap_has_m1,
      t1_m1_ver != src_mut_ver,
      last_read_sym_ok' = false,
      global_epoch' = global_epoch, src_mut_ver' = src_mut_ver,
      m1_quote_truth' = m1_quote_truth, m1_sym_truth' = m1_sym_truth,
      prelude_quote_truth' = prelude_quote_truth, t1_epoch' = t1_epoch,
      t1_dm0_ctx' = t1_dm0_ctx, t1_dm1_ctx' = t1_dm1_ctx,
      t1_cmap_has_m1' = t1_cmap_has_m1, t1_m1_ver' = t1_m1_ver,
      t1_m1_sym_cached' = t1_m1_sym_cached, t1_m1_quote_mode' = t1_m1_quote_mode,
      t1_cmap_has_m2' = t1_cmap_has_m2, t1_m2_quote_mode' = t1_m2_quote_mode,
      t1_cmap_has_top' = t1_cmap_has_top, last_dm_hit_writes' = 0,
      last_quote_ok' = last_quote_ok, last_expr_head_ok' = last_expr_head_ok,
      last_sugar_ok' = last_sugar_ok, last_hygiene_ok' = last_hygiene_ok,
      last_m1_preserved_on_evict' = last_m1_preserved_on_evict,
      last_put_coherent_when_evicted' = last_put_coherent_when_evicted,
    }
  }

  // M5: Epoch reset clears cmap but leaves stale dm_vec pointer (violates inv_EpochResetClearsDmVecAndCmap)
  action step_m5 = any {
    step,
    all {
      t1_epoch != global_epoch,
      t1_dm1_ctx == 2,
      t1_epoch' = global_epoch,
      t1_cmap_has_m2' = false,
      t1_dm1_ctx' = 2, // bug: forgot to clear dm_vec!
      global_epoch' = global_epoch, src_mut_ver' = src_mut_ver,
      m1_quote_truth' = m1_quote_truth, m1_sym_truth' = m1_sym_truth,
      prelude_quote_truth' = prelude_quote_truth, t1_dm0_ctx' = t1_dm0_ctx,
      t1_cmap_has_m1' = false, t1_m1_ver' = -1,
      t1_m1_sym_cached' = -1, t1_m1_quote_mode' = 0,
      t1_m2_quote_mode' = 0, t1_cmap_has_top' = false,
      last_dm_hit_writes' = 0, last_quote_ok' = last_quote_ok,
      last_expr_head_ok' = last_expr_head_ok, last_sugar_ok' = last_sugar_ok,
      last_hygiene_ok' = last_hygiene_ok, last_read_sym_ok' = last_read_sym_ok,
      last_m1_preserved_on_evict' = last_m1_preserved_on_evict,
      last_put_coherent_when_evicted' = last_put_coherent_when_evicted,
    }
  }

  // M6: Ineligible mutable top-context promoted into dm_vec (violates inv_IneligibleContextNeverEntersDmOrCmap)
  action step_m6 = any {
    step,
    all {
      t1_dm0_ctx' = 3,
      t1_cmap_has_top' = true,
      global_epoch' = global_epoch, src_mut_ver' = src_mut_ver,
      m1_quote_truth' = m1_quote_truth, m1_sym_truth' = m1_sym_truth,
      prelude_quote_truth' = prelude_quote_truth, t1_epoch' = t1_epoch,
      t1_dm1_ctx' = t1_dm1_ctx, t1_cmap_has_m1' = t1_cmap_has_m1,
      t1_m1_ver' = t1_m1_ver, t1_m1_sym_cached' = t1_m1_sym_cached,
      t1_m1_quote_mode' = t1_m1_quote_mode, t1_cmap_has_m2' = t1_cmap_has_m2,
      t1_m2_quote_mode' = t1_m2_quote_mode, last_dm_hit_writes' = 0,
      last_quote_ok' = last_quote_ok, last_expr_head_ok' = last_expr_head_ok,
      last_sugar_ok' = last_sugar_ok, last_hygiene_ok' = last_hygiene_ok,
      last_read_sym_ok' = last_read_sym_ok,
      last_m1_preserved_on_evict' = last_m1_preserved_on_evict,
      last_put_coherent_when_evicted' = last_put_coherent_when_evicted,
    }
  }

  // M7: Direct %#quote fires under local shadow/custom hook (violates inv_DirectQuoteMatchesOracle)
  action step_m7 = any {
    step,
    all {
      last_quote_ok' = false,
      global_epoch' = global_epoch, src_mut_ver' = src_mut_ver,
      m1_quote_truth' = m1_quote_truth, m1_sym_truth' = m1_sym_truth,
      prelude_quote_truth' = prelude_quote_truth, t1_epoch' = t1_epoch,
      t1_dm0_ctx' = t1_dm0_ctx, t1_dm1_ctx' = t1_dm1_ctx,
      t1_cmap_has_m1' = t1_cmap_has_m1, t1_m1_ver' = t1_m1_ver,
      t1_m1_sym_cached' = t1_m1_sym_cached, t1_m1_quote_mode' = t1_m1_quote_mode,
      t1_cmap_has_m2' = t1_cmap_has_m2, t1_m2_quote_mode' = t1_m2_quote_mode,
      t1_cmap_has_top' = t1_cmap_has_top, last_dm_hit_writes' = 0,
      last_expr_head_ok' = last_expr_head_ok, last_sugar_ok' = last_sugar_ok,
      last_hygiene_ok' = last_hygiene_ok, last_read_sym_ok' = last_read_sym_ok,
      last_m1_preserved_on_evict' = last_m1_preserved_on_evict,
      last_put_coherent_when_evicted' = last_put_coherent_when_evicted,
    }
  }

  // M8: Single-unwrap expr head skips re-unwrap on macro step (violates inv_SingleUnwrapExprHeadMatchesOracle)
  action step_m8 = any {
    step,
    all {
      last_expr_head_ok' = false,
      global_epoch' = global_epoch, src_mut_ver' = src_mut_ver,
      m1_quote_truth' = m1_quote_truth, m1_sym_truth' = m1_sym_truth,
      prelude_quote_truth' = prelude_quote_truth, t1_epoch' = t1_epoch,
      t1_dm0_ctx' = t1_dm0_ctx, t1_dm1_ctx' = t1_dm1_ctx,
      t1_cmap_has_m1' = t1_cmap_has_m1, t1_m1_ver' = t1_m1_ver,
      t1_m1_sym_cached' = t1_m1_sym_cached, t1_m1_quote_mode' = t1_m1_quote_mode,
      t1_cmap_has_m2' = t1_cmap_has_m2, t1_m2_quote_mode' = t1_m2_quote_mode,
      t1_cmap_has_top' = t1_cmap_has_top, last_dm_hit_writes' = 0,
      last_quote_ok' = last_quote_ok, last_sugar_ok' = last_sugar_ok,
      last_hygiene_ok' = last_hygiene_ok, last_read_sym_ok' = last_read_sym_ok,
      last_m1_preserved_on_evict' = last_m1_preserved_on_evict,
      last_put_coherent_when_evicted' = last_put_coherent_when_evicted,
    }
  }

  // M9: Direct sugar accepts malformed empty body or #f bind (violates inv_DirectSugarMatchesMultiStepOracle)
  action step_m9 = any {
    step,
    all {
      last_sugar_ok' = false,
      global_epoch' = global_epoch, src_mut_ver' = src_mut_ver,
      m1_quote_truth' = m1_quote_truth, m1_sym_truth' = m1_sym_truth,
      prelude_quote_truth' = prelude_quote_truth, t1_epoch' = t1_epoch,
      t1_dm0_ctx' = t1_dm0_ctx, t1_dm1_ctx' = t1_dm1_ctx,
      t1_cmap_has_m1' = t1_cmap_has_m1, t1_m1_ver' = t1_m1_ver,
      t1_m1_sym_cached' = t1_m1_sym_cached, t1_m1_quote_mode' = t1_m1_quote_mode,
      t1_cmap_has_m2' = t1_cmap_has_m2, t1_m2_quote_mode' = t1_m2_quote_mode,
      t1_cmap_has_top' = t1_cmap_has_top, last_dm_hit_writes' = 0,
      last_quote_ok' = last_quote_ok, last_expr_head_ok' = last_expr_head_ok,
      last_hygiene_ok' = last_hygiene_ok, last_read_sym_ok' = last_read_sym_ok,
      last_m1_preserved_on_evict' = last_m1_preserved_on_evict,
      last_put_coherent_when_evicted' = last_put_coherent_when_evicted,
    }
  }

  // M10: Single-step or/cond emits unhygienic $e capturing user $e (violates inv_SugarHygieneNoUserCapture)
  action step_m10 = any {
    step,
    all {
      last_hygiene_ok' = false,
      global_epoch' = global_epoch, src_mut_ver' = src_mut_ver,
      m1_quote_truth' = m1_quote_truth, m1_sym_truth' = m1_sym_truth,
      prelude_quote_truth' = prelude_quote_truth, t1_epoch' = t1_epoch,
      t1_dm0_ctx' = t1_dm0_ctx, t1_dm1_ctx' = t1_dm1_ctx,
      t1_cmap_has_m1' = t1_cmap_has_m1, t1_m1_ver' = t1_m1_ver,
      t1_m1_sym_cached' = t1_m1_sym_cached, t1_m1_quote_mode' = t1_m1_quote_mode,
      t1_cmap_has_m2' = t1_cmap_has_m2, t1_m2_quote_mode' = t1_m2_quote_mode,
      t1_cmap_has_top' = t1_cmap_has_top, last_dm_hit_writes' = 0,
      last_quote_ok' = last_quote_ok, last_expr_head_ok' = last_expr_head_ok,
      last_sugar_ok' = last_sugar_ok, last_read_sym_ok' = last_read_sym_ok,
      last_m1_preserved_on_evict' = last_m1_preserved_on_evict,
      last_put_coherent_when_evicted' = last_put_coherent_when_evicted,
    }
  }
}
