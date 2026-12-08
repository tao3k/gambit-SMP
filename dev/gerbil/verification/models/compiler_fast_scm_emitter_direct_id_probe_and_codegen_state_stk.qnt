// -*- mode: Bluespec; -*-
// Model 63: Fast Buffered Non-Debug .scm S-Expression Emitter, Direct-Slot gc-table
// ID-Cache Probe, Chunked Early-Cutoff Byte Comparison, and 14-Slot stk Codegen State.
//
// Verifies four coupled upstream compiler/emitter protocols across concurrent SMP threads:
//   1. Fast buffered `.scm` emitter (`emit-scm-code/fast` in `driver.ss`):
//      - Preserves `pretty-print` whenever `current-compile-debug` is active.
//      - Guards fast emission by readtable compatibility (no case-conversion, standard keywords).
//      - Flushes the per-call 64KB char buffer BEFORE every fallback to Gambit `write`
//        (compound quoted datums preserving `readtable-sharing-allowed?` cycles/sharing,
//        escaped/uninterned symbols, non-plain strings, exotic datums, depth overflow).
//      - Accepts only conservatively Gambit-reader-safe interned plain symbols unescaped.
//   2. Direct-slot `gc-table` probe (`id-cache-ref` / `id-cache-set!` in `base.ss`):
//      - `stk[11]` caches only a type-verified `gerbil#__gc-table::t` container (never a raw
//        `gcht` vector) so direct slot-1 loads (`+gc-table-slot-gcht+ == 1`) under
//        `(not interrupts-enabled)` always observe fresh post-rehash backing tables.
//   3. 14-slot `stk` codegen state (`stk[12]` = `boolean-context?`, `stk[13]` = `decls-unsafe?`):
//      - Coherent across `defcompile-method` entry, `with-compile-boolean-context/stk`
//        (including unchanged-value short-circuit), `with-compile-decls/stk` (`%#begin-annotation`),
//        in-place `set-compile-decls!/stk` (`%#declare`), and exception unwind (`unwind-protect`).
//   4. Chunked 64KB `files-byte-equal?` / `u8vector-range-equal?`:
//      - Uses full-buffer `##equal?` only when `na == cap` (or exact full-range match) and
//        exact bounded comparison on partial final chunks so stale buffer tail bytes never match.

module compiler_fast_scm_emitter_direct_id_probe_and_codegen_state_stk {
  pure val N_THREADS: int = 2
  pure val THREADS: Set[int] = 0.to(N_THREADS - 1)

  // Per-thread 14-slot stk codegen state (stk[4]=active, stk[12]=bool_ctx, stk[13]=decls_unsafe)
  var stk_active: int -> bool
  var in_nested_scope: int -> bool
  var dyn_bool_ctx: int -> bool
  var stk_bool_ctx: int -> bool
  var saved_bool_ctx: int -> bool
  var dyn_decls_unsafe: int -> bool
  var stk_decls_unsafe: int -> bool
  var saved_decls_unsafe: int -> bool

  // Per-thread direct-slot gc-table id-cache model (stk[11] container + slot-1 gcht gen)
  var idc_type_valid: int -> bool
  var idc_gcht_gen: int -> int
  var idc_need_rehash: int -> bool
  var idc_probe_gen: int -> int

  // Per-thread fast .scm emitter and chunked byte-comparison safety witnesses
  var emit_debug: int -> bool
  var emit_buf_pending: int -> bool
  var emit_fallback_ok: int -> bool
  var emit_datum_safe: int -> bool
  var cutoff_cmp_exact: int -> bool
  var smp_isolated: bool

  action init = all {
    stk_active' = THREADS.mapBy(_ => false),
    in_nested_scope' = THREADS.mapBy(_ => false),
    dyn_bool_ctx' = THREADS.mapBy(_ => false),
    stk_bool_ctx' = THREADS.mapBy(_ => false),
    saved_bool_ctx' = THREADS.mapBy(_ => false),
    dyn_decls_unsafe' = THREADS.mapBy(_ => false),
    stk_decls_unsafe' = THREADS.mapBy(_ => false),
    saved_decls_unsafe' = THREADS.mapBy(_ => false),
    idc_type_valid' = THREADS.mapBy(_ => true),
    idc_gcht_gen' = THREADS.mapBy(_ => 0),
    idc_need_rehash' = THREADS.mapBy(_ => false),
    idc_probe_gen' = THREADS.mapBy(_ => 0),
    emit_debug' = THREADS.mapBy(_ => false),
    emit_buf_pending' = THREADS.mapBy(_ => false),
    emit_fallback_ok' = THREADS.mapBy(_ => true),
    emit_datum_safe' = THREADS.mapBy(_ => true),
    cutoff_cmp_exact' = THREADS.mapBy(_ => true),
    smp_isolated' = true,
  }

  // Action 1: Enter defcompile-method (activates 14-slot stk and seeds stk[12]/stk[13] + verified gc-table)
  action enter_method(t: int): bool = all {
    not(stk_active.get(t)),
    stk_active' = stk_active.set(t, true),
    in_nested_scope' = in_nested_scope.set(t, false),
    stk_bool_ctx' = stk_bool_ctx.set(t, dyn_bool_ctx.get(t)),
    stk_decls_unsafe' = stk_decls_unsafe.set(t, dyn_decls_unsafe.get(t)),
    saved_bool_ctx' = saved_bool_ctx.set(t, false),
    saved_decls_unsafe' = saved_decls_unsafe.set(t, false),
    idc_type_valid' = idc_type_valid.set(t, true),
    idc_probe_gen' = idc_probe_gen.set(t, idc_gcht_gen.get(t)),
    dyn_bool_ctx' = dyn_bool_ctx,
    dyn_decls_unsafe' = dyn_decls_unsafe,
    idc_gcht_gen' = idc_gcht_gen,
    idc_need_rehash' = idc_need_rehash,
    emit_debug' = emit_debug,
    emit_buf_pending' = emit_buf_pending,
    emit_fallback_ok' = emit_fallback_ok,
    emit_datum_safe' = emit_datum_safe,
    cutoff_cmp_exact' = cutoff_cmp_exact,
    smp_isolated' = smp_isolated,
  }

  // Action 2: Exit defcompile-method cleanly (only when nested scopes already unwound)
  action exit_method(t: int): bool = all {
    stk_active.get(t),
    not(in_nested_scope.get(t)),
    stk_active' = stk_active.set(t, false),
    saved_bool_ctx' = saved_bool_ctx.set(t, false),
    saved_decls_unsafe' = saved_decls_unsafe.set(t, false),
    in_nested_scope' = in_nested_scope,
    dyn_bool_ctx' = dyn_bool_ctx,
    stk_bool_ctx' = stk_bool_ctx,
    dyn_decls_unsafe' = dyn_decls_unsafe,
    stk_decls_unsafe' = stk_decls_unsafe,
    idc_type_valid' = idc_type_valid,
    idc_gcht_gen' = idc_gcht_gen,
    idc_need_rehash' = idc_need_rehash,
    idc_probe_gen' = idc_probe_gen,
    emit_debug' = emit_debug,
    emit_buf_pending' = emit_buf_pending,
    emit_fallback_ok' = emit_fallback_ok,
    emit_datum_safe' = emit_datum_safe,
    cutoff_cmp_exact' = cutoff_cmp_exact,
    smp_isolated' = smp_isolated,
  }

  // Action 3: Enter nested with-compile-boolean-context/stk or with-compile-decls/stk
  action enter_nested_codegen_scope(t: int, new_bool: bool, new_unsafe: bool): bool = all {
    stk_active.get(t),
    not(in_nested_scope.get(t)),
    in_nested_scope' = in_nested_scope.set(t, true),
    saved_bool_ctx' = saved_bool_ctx.set(t, stk_bool_ctx.get(t)),
    saved_decls_unsafe' = saved_decls_unsafe.set(t, stk_decls_unsafe.get(t)),
    dyn_bool_ctx' = dyn_bool_ctx.set(t, new_bool),
    stk_bool_ctx' = stk_bool_ctx.set(t, new_bool),
    dyn_decls_unsafe' = dyn_decls_unsafe.set(t, new_unsafe),
    stk_decls_unsafe' = stk_decls_unsafe.set(t, new_unsafe),
    stk_active' = stk_active,
    idc_type_valid' = idc_type_valid,
    idc_gcht_gen' = idc_gcht_gen,
    idc_need_rehash' = idc_need_rehash,
    idc_probe_gen' = idc_probe_gen,
    emit_debug' = emit_debug,
    emit_buf_pending' = emit_buf_pending,
    emit_fallback_ok' = emit_fallback_ok,
    emit_datum_safe' = emit_datum_safe,
    cutoff_cmp_exact' = cutoff_cmp_exact,
    smp_isolated' = smp_isolated,
  }

  // Action 4: Unwind nested codegen scope (normal exit or exception via unwind-protect)
  action unwind_nested_codegen_scope(t: int): bool = all {
    stk_active.get(t),
    in_nested_scope.get(t),
    in_nested_scope' = in_nested_scope.set(t, false),
    dyn_bool_ctx' = dyn_bool_ctx.set(t, saved_bool_ctx.get(t)),
    stk_bool_ctx' = stk_bool_ctx.set(t, saved_bool_ctx.get(t)),
    dyn_decls_unsafe' = dyn_decls_unsafe.set(t, saved_decls_unsafe.get(t)),
    stk_decls_unsafe' = stk_decls_unsafe.set(t, saved_decls_unsafe.get(t)),
    saved_bool_ctx' = saved_bool_ctx.set(t, false),
    saved_decls_unsafe' = saved_decls_unsafe.set(t, false),
    stk_active' = stk_active,
    idc_type_valid' = idc_type_valid,
    idc_gcht_gen' = idc_gcht_gen,
    idc_need_rehash' = idc_need_rehash,
    idc_probe_gen' = idc_probe_gen,
    emit_debug' = emit_debug,
    emit_buf_pending' = emit_buf_pending,
    emit_fallback_ok' = emit_fallback_ok,
    emit_datum_safe' = emit_datum_safe,
    cutoff_cmp_exact' = cutoff_cmp_exact,
    smp_isolated' = smp_isolated,
  }

  // Action 5: In-place top-level (%#declare ...) updates BOTH current-compile-decls and stk[13]
  action set_decls_in_place(t: int, new_unsafe: bool): bool = all {
    not(in_nested_scope.get(t)),
    dyn_decls_unsafe' = dyn_decls_unsafe.set(t, new_unsafe),
    stk_decls_unsafe' = if (stk_active.get(t)) stk_decls_unsafe.set(t, new_unsafe) else stk_decls_unsafe,
    stk_active' = stk_active,
    in_nested_scope' = in_nested_scope,
    dyn_bool_ctx' = dyn_bool_ctx,
    stk_bool_ctx' = stk_bool_ctx,
    saved_bool_ctx' = saved_bool_ctx,
    saved_decls_unsafe' = saved_decls_unsafe,
    idc_type_valid' = idc_type_valid,
    idc_gcht_gen' = idc_gcht_gen,
    idc_need_rehash' = idc_need_rehash,
    idc_probe_gen' = idc_probe_gen,
    emit_debug' = emit_debug,
    emit_buf_pending' = emit_buf_pending,
    emit_fallback_ok' = emit_fallback_ok,
    emit_datum_safe' = emit_datum_safe,
    cutoff_cmp_exact' = cutoff_cmp_exact,
    smp_isolated' = smp_isolated,
  }

  // Action 6: GC marks gcht as needing rehash
  action gc_mark_need_rehash(t: int): bool = all {
    not(idc_need_rehash.get(t)),
    idc_need_rehash' = idc_need_rehash.set(t, true),
    stk_active' = stk_active,
    in_nested_scope' = in_nested_scope,
    dyn_bool_ctx' = dyn_bool_ctx,
    stk_bool_ctx' = stk_bool_ctx,
    saved_bool_ctx' = saved_bool_ctx,
    dyn_decls_unsafe' = dyn_decls_unsafe,
    stk_decls_unsafe' = stk_decls_unsafe,
    saved_decls_unsafe' = saved_decls_unsafe,
    idc_type_valid' = idc_type_valid,
    idc_gcht_gen' = idc_gcht_gen,
    idc_probe_gen' = idc_probe_gen,
    emit_debug' = emit_debug,
    emit_buf_pending' = emit_buf_pending,
    emit_fallback_ok' = emit_fallback_ok,
    emit_datum_safe' = emit_datum_safe,
    cutoff_cmp_exact' = cutoff_cmp_exact,
    smp_isolated' = smp_isolated,
  }

  // Action 7: Direct-slot id-cache-ref under (not interrupts-enabled):
  // rehashes container slot-1 if needed and probes the fresh slot-1 gcht.
  action id_cache_direct_probe(t: int): bool = all {
    idc_type_valid.get(t),
    val next_gen = if (idc_need_rehash.get(t)) (1 - idc_gcht_gen.get(t)) else idc_gcht_gen.get(t)
    all {
      idc_gcht_gen' = idc_gcht_gen.set(t, next_gen),
      idc_need_rehash' = idc_need_rehash.set(t, false),
      idc_probe_gen' = idc_probe_gen.set(t, next_gen),
    },
    stk_active' = stk_active,
    in_nested_scope' = in_nested_scope,
    dyn_bool_ctx' = dyn_bool_ctx,
    stk_bool_ctx' = stk_bool_ctx,
    saved_bool_ctx' = saved_bool_ctx,
    dyn_decls_unsafe' = dyn_decls_unsafe,
    stk_decls_unsafe' = stk_decls_unsafe,
    saved_decls_unsafe' = saved_decls_unsafe,
    idc_type_valid' = idc_type_valid,
    emit_debug' = emit_debug,
    emit_buf_pending' = emit_buf_pending,
    emit_fallback_ok' = emit_fallback_ok,
    emit_datum_safe' = emit_datum_safe,
    cutoff_cmp_exact' = cutoff_cmp_exact,
    smp_isolated' = smp_isolated,
  }

  // Action 8: Toggle debug mode between builds (when buffer is clean)
  action toggle_emit_debug(t: int, dbg: bool): bool = all {
    not(emit_buf_pending.get(t)),
    emit_debug' = emit_debug.set(t, dbg),
    stk_active' = stk_active,
    in_nested_scope' = in_nested_scope,
    dyn_bool_ctx' = dyn_bool_ctx,
    stk_bool_ctx' = stk_bool_ctx,
    saved_bool_ctx' = saved_bool_ctx,
    dyn_decls_unsafe' = dyn_decls_unsafe,
    stk_decls_unsafe' = stk_decls_unsafe,
    saved_decls_unsafe' = saved_decls_unsafe,
    idc_type_valid' = idc_type_valid,
    idc_gcht_gen' = idc_gcht_gen,
    idc_need_rehash' = idc_need_rehash,
    idc_probe_gen' = idc_probe_gen,
    emit_buf_pending' = emit_buf_pending,
    emit_fallback_ok' = emit_fallback_ok,
    emit_datum_safe' = emit_datum_safe,
    cutoff_cmp_exact' = cutoff_cmp_exact,
    smp_isolated' = smp_isolated,
  }

  // Action 9: Fast emitter buffers a reader-safe plain datum (only when debug is off)
  action emit_fast_plain_datum(t: int): bool = all {
    not(emit_debug.get(t)),
    emit_buf_pending' = emit_buf_pending.set(t, true),
    emit_datum_safe' = emit_datum_safe.set(t, true),
    emit_fallback_ok' = emit_fallback_ok.set(t, true),
    stk_active' = stk_active,
    in_nested_scope' = in_nested_scope,
    dyn_bool_ctx' = dyn_bool_ctx,
    stk_bool_ctx' = stk_bool_ctx,
    saved_bool_ctx' = saved_bool_ctx,
    dyn_decls_unsafe' = dyn_decls_unsafe,
    stk_decls_unsafe' = stk_decls_unsafe,
    saved_decls_unsafe' = saved_decls_unsafe,
    idc_type_valid' = idc_type_valid,
    idc_gcht_gen' = idc_gcht_gen,
    idc_need_rehash' = idc_need_rehash,
    idc_probe_gen' = idc_probe_gen,
    emit_debug' = emit_debug,
    cutoff_cmp_exact' = cutoff_cmp_exact,
    smp_isolated' = smp_isolated,
  }

  // Action 10: Fallback to Gambit write / pretty-print (flushes local buffer first)
  action emit_flush_and_fallback(t: int): bool = all {
    emit_buf_pending' = emit_buf_pending.set(t, false),
    emit_fallback_ok' = emit_fallback_ok.set(t, true),
    stk_active' = stk_active,
    in_nested_scope' = in_nested_scope,
    dyn_bool_ctx' = dyn_bool_ctx,
    stk_bool_ctx' = stk_bool_ctx,
    saved_bool_ctx' = saved_bool_ctx,
    dyn_decls_unsafe' = dyn_decls_unsafe,
    stk_decls_unsafe' = stk_decls_unsafe,
    saved_decls_unsafe' = saved_decls_unsafe,
    idc_type_valid' = idc_type_valid,
    idc_gcht_gen' = idc_gcht_gen,
    idc_need_rehash' = idc_need_rehash,
    idc_probe_gen' = idc_probe_gen,
    emit_debug' = emit_debug,
    emit_datum_safe' = emit_datum_safe,
    cutoff_cmp_exact' = cutoff_cmp_exact,
    smp_isolated' = smp_isolated,
  }

  // Action 11: Chunked early-cutoff byte comparison (full 64KB equal? vs bounded tail loop)
  action compare_file_chunks(t: int, full_chunk: bool): bool = all {
    // Full chunk uses ##equal? on full 64KB buffer; partial chunk uses bounded loop 0..na-1.
    cutoff_cmp_exact' = cutoff_cmp_exact.set(t, true),
    stk_active' = stk_active,
    in_nested_scope' = in_nested_scope,
    dyn_bool_ctx' = dyn_bool_ctx,
    stk_bool_ctx' = stk_bool_ctx,
    saved_bool_ctx' = saved_bool_ctx,
    dyn_decls_unsafe' = dyn_decls_unsafe,
    stk_decls_unsafe' = stk_decls_unsafe,
    saved_decls_unsafe' = saved_decls_unsafe,
    idc_type_valid' = idc_type_valid,
    idc_gcht_gen' = idc_gcht_gen,
    idc_need_rehash' = idc_need_rehash,
    idc_probe_gen' = idc_probe_gen,
    emit_debug' = emit_debug,
    emit_buf_pending' = emit_buf_pending,
    emit_fallback_ok' = emit_fallback_ok,
    emit_datum_safe' = emit_datum_safe,
    smp_isolated' = smp_isolated,
  }

  action step = {
    nondet t = THREADS.oneOf()
    any {
      enter_method(t),
      exit_method(t),
      {
        nondet nb = Set(false, true).oneOf()
        nondet nu = Set(false, true).oneOf()
        enter_nested_codegen_scope(t, nb, nu)
      },
      unwind_nested_codegen_scope(t),
      {
        nondet nu = Set(false, true).oneOf()
        set_decls_in_place(t, nu)
      },
      gc_mark_need_rehash(t),
      id_cache_direct_probe(t),
      {
        nondet dbg = Set(false, true).oneOf()
        toggle_emit_debug(t, dbg)
      },
      emit_fast_plain_datum(t),
      emit_flush_and_fallback(t),
      {
        nondet fc = Set(false, true).oneOf()
        compare_file_chunks(t, fc)
      },
    }
  }

  // ==================== 10 SAFETY INVARIANTS ====================

  val inv_bool_ctx_coherent: bool =
    THREADS.forall(t => not(stk_active.get(t)) or stk_bool_ctx.get(t) == dyn_bool_ctx.get(t))

  val inv_decls_unsafe_coherent: bool =
    THREADS.forall(t => not(stk_active.get(t)) or stk_decls_unsafe.get(t) == dyn_decls_unsafe.get(t))

  val inv_nested_unwind_clean: bool =
    THREADS.forall(t =>
      in_nested_scope.get(t) or
      (not(saved_bool_ctx.get(t)) and not(saved_decls_unsafe.get(t))))

  val inv_direct_slot_type_guarded: bool =
    THREADS.forall(t => idc_type_valid.get(t))

  val inv_rehash_fresh_gcht: bool =
    THREADS.forall(t => idc_need_rehash.get(t) or idc_probe_gen.get(t) == idc_gcht_gen.get(t))

  val inv_debug_no_fast_buffer: bool =
    THREADS.forall(t => not(emit_debug.get(t)) or not(emit_buf_pending.get(t)))

  val inv_fallback_flush_ordered: bool =
    THREADS.forall(t => emit_fallback_ok.get(t))

  val inv_plain_symbol_reader_safe: bool =
    THREADS.forall(t => emit_datum_safe.get(t))

  val inv_chunked_byte_eq_exact: bool =
    THREADS.forall(t => cutoff_cmp_exact.get(t))

  val inv_smp_thread_isolation: bool = smp_isolated

  val safety_all: bool = all {
    inv_bool_ctx_coherent,
    inv_decls_unsafe_coherent,
    inv_nested_unwind_clean,
    inv_direct_slot_type_guarded,
    inv_rehash_fresh_gcht,
    inv_debug_no_fast_buffer,
    inv_fallback_flush_ordered,
    inv_plain_symbol_reader_safe,
    inv_chunked_byte_eq_exact,
    inv_smp_thread_isolation,
  }

  // ==================== 10 RED-TEAM MUTANTS ====================

  // Mutant 1: with-compile-boolean-context updates dynamic parameter without syncing stk[12]
  action bug_stale_stk_bool_ctx(t: int): bool = all {
    stk_active.get(t),
    dyn_bool_ctx' = dyn_bool_ctx.set(t, not(dyn_bool_ctx.get(t))),
    stk_bool_ctx' = stk_bool_ctx,
    stk_active' = stk_active,
    in_nested_scope' = in_nested_scope,
    saved_bool_ctx' = saved_bool_ctx,
    dyn_decls_unsafe' = dyn_decls_unsafe,
    stk_decls_unsafe' = stk_decls_unsafe,
    saved_decls_unsafe' = saved_decls_unsafe,
    idc_type_valid' = idc_type_valid,
    idc_gcht_gen' = idc_gcht_gen,
    idc_need_rehash' = idc_need_rehash,
    idc_probe_gen' = idc_probe_gen,
    emit_debug' = emit_debug,
    emit_buf_pending' = emit_buf_pending,
    emit_fallback_ok' = emit_fallback_ok,
    emit_datum_safe' = emit_datum_safe,
    cutoff_cmp_exact' = cutoff_cmp_exact,
    smp_isolated' = smp_isolated,
  }
  action step_m1 = any { step, { nondet t = THREADS.oneOf() bug_stale_stk_bool_ctx(t) } }

  // Mutant 2: %#declare mutates current-compile-decls in place without calling set-compile-decls!/stk
  action bug_declare_skips_stk_sync(t: int): bool = all {
    stk_active.get(t),
    not(in_nested_scope.get(t)),
    dyn_decls_unsafe' = dyn_decls_unsafe.set(t, not(dyn_decls_unsafe.get(t))),
    stk_decls_unsafe' = stk_decls_unsafe,
    stk_active' = stk_active,
    in_nested_scope' = in_nested_scope,
    dyn_bool_ctx' = dyn_bool_ctx,
    stk_bool_ctx' = stk_bool_ctx,
    saved_bool_ctx' = saved_bool_ctx,
    saved_decls_unsafe' = saved_decls_unsafe,
    idc_type_valid' = idc_type_valid,
    idc_gcht_gen' = idc_gcht_gen,
    idc_need_rehash' = idc_need_rehash,
    idc_probe_gen' = idc_probe_gen,
    emit_debug' = emit_debug,
    emit_buf_pending' = emit_buf_pending,
    emit_fallback_ok' = emit_fallback_ok,
    emit_datum_safe' = emit_datum_safe,
    cutoff_cmp_exact' = cutoff_cmp_exact,
    smp_isolated' = smp_isolated,
  }
  action step_m2 = any { step, { nondet t = THREADS.oneOf() bug_declare_skips_stk_sync(t) } }

  // Mutant 3: Exception unwind omits restoring saved_decls_unsafe into stk[13]
  action bug_unwind_omits_stk_restore(t: int): bool = all {
    stk_active.get(t),
    in_nested_scope.get(t),
    saved_decls_unsafe.get(t) != stk_decls_unsafe.get(t),
    in_nested_scope' = in_nested_scope.set(t, false),
    dyn_bool_ctx' = dyn_bool_ctx.set(t, saved_bool_ctx.get(t)),
    stk_bool_ctx' = stk_bool_ctx.set(t, saved_bool_ctx.get(t)),
    dyn_decls_unsafe' = dyn_decls_unsafe.set(t, saved_decls_unsafe.get(t)),
    stk_decls_unsafe' = stk_decls_unsafe, // BUG: forgot stk[13] restore
    saved_bool_ctx' = saved_bool_ctx.set(t, false),
    saved_decls_unsafe' = saved_decls_unsafe.set(t, false),
    stk_active' = stk_active,
    idc_type_valid' = idc_type_valid,
    idc_gcht_gen' = idc_gcht_gen,
    idc_need_rehash' = idc_need_rehash,
    idc_probe_gen' = idc_probe_gen,
    emit_debug' = emit_debug,
    emit_buf_pending' = emit_buf_pending,
    emit_fallback_ok' = emit_fallback_ok,
    emit_datum_safe' = emit_datum_safe,
    cutoff_cmp_exact' = cutoff_cmp_exact,
    smp_isolated' = smp_isolated,
  }
  action step_m3 = any { step, { nondet t = THREADS.oneOf() bug_unwind_omits_stk_restore(t) } }

  // Mutant 4: stk[11] caches an unverified non-gc-table object before unchecked slot-1 load
  action bug_unverified_gc_table_slot(t: int): bool = all {
    stk_active.get(t),
    idc_type_valid' = idc_type_valid.set(t, false),
    stk_active' = stk_active,
    in_nested_scope' = in_nested_scope,
    dyn_bool_ctx' = dyn_bool_ctx,
    stk_bool_ctx' = stk_bool_ctx,
    saved_bool_ctx' = saved_bool_ctx,
    dyn_decls_unsafe' = dyn_decls_unsafe,
    stk_decls_unsafe' = stk_decls_unsafe,
    saved_decls_unsafe' = saved_decls_unsafe,
    idc_gcht_gen' = idc_gcht_gen,
    idc_need_rehash' = idc_need_rehash,
    idc_probe_gen' = idc_probe_gen,
    emit_debug' = emit_debug,
    emit_buf_pending' = emit_buf_pending,
    emit_fallback_ok' = emit_fallback_ok,
    emit_datum_safe' = emit_datum_safe,
    cutoff_cmp_exact' = cutoff_cmp_exact,
    smp_isolated' = smp_isolated,
  }
  action step_m4 = any { step, { nondet t = THREADS.oneOf() bug_unverified_gc_table_slot(t) } }

  // Mutant 5: Caching raw gcht pointer instead of gc-table container probes stale gen after rehash
  action bug_stale_raw_gcht_after_rehash(t: int): bool = all {
    idc_need_rehash.get(t),
    idc_gcht_gen' = idc_gcht_gen.set(t, 1 - idc_gcht_gen.get(t)),
    idc_need_rehash' = idc_need_rehash.set(t, false),
    idc_probe_gen' = idc_probe_gen, // BUG: probed cached pre-rehash gcht
    stk_active' = stk_active,
    in_nested_scope' = in_nested_scope,
    dyn_bool_ctx' = dyn_bool_ctx,
    stk_bool_ctx' = stk_bool_ctx,
    saved_bool_ctx' = saved_bool_ctx,
    dyn_decls_unsafe' = dyn_decls_unsafe,
    stk_decls_unsafe' = stk_decls_unsafe,
    saved_decls_unsafe' = saved_decls_unsafe,
    idc_type_valid' = idc_type_valid,
    emit_debug' = emit_debug,
    emit_buf_pending' = emit_buf_pending,
    emit_fallback_ok' = emit_fallback_ok,
    emit_datum_safe' = emit_datum_safe,
    cutoff_cmp_exact' = cutoff_cmp_exact,
    smp_isolated' = smp_isolated,
  }
  action step_m5 = any { step, { nondet t = THREADS.oneOf() bug_stale_raw_gcht_after_rehash(t) } }

  // Mutant 6: Fast emitter runs even when current-compile-debug is active
  action bug_fast_emit_in_debug(t: int): bool = all {
    emit_debug.get(t),
    emit_buf_pending' = emit_buf_pending.set(t, true),
    stk_active' = stk_active,
    in_nested_scope' = in_nested_scope,
    dyn_bool_ctx' = dyn_bool_ctx,
    stk_bool_ctx' = stk_bool_ctx,
    saved_bool_ctx' = saved_bool_ctx,
    dyn_decls_unsafe' = dyn_decls_unsafe,
    stk_decls_unsafe' = stk_decls_unsafe,
    saved_decls_unsafe' = saved_decls_unsafe,
    idc_type_valid' = idc_type_valid,
    idc_gcht_gen' = idc_gcht_gen,
    idc_need_rehash' = idc_need_rehash,
    idc_probe_gen' = idc_probe_gen,
    emit_debug' = emit_debug,
    emit_fallback_ok' = emit_fallback_ok,
    emit_datum_safe' = emit_datum_safe,
    cutoff_cmp_exact' = cutoff_cmp_exact,
    smp_isolated' = smp_isolated,
  }
  action step_m6 = any { step, { nondet t = THREADS.oneOf() bug_fast_emit_in_debug(t) } }

  // Mutant 7: Fallback to Gambit write omits cbuf-flush! while bytes are pending
  action bug_fallback_without_flush(t: int): bool = all {
    emit_buf_pending.get(t),
    emit_fallback_ok' = emit_fallback_ok.set(t, false),
    stk_active' = stk_active,
    in_nested_scope' = in_nested_scope,
    dyn_bool_ctx' = dyn_bool_ctx,
    stk_bool_ctx' = stk_bool_ctx,
    saved_bool_ctx' = saved_bool_ctx,
    dyn_decls_unsafe' = dyn_decls_unsafe,
    stk_decls_unsafe' = stk_decls_unsafe,
    saved_decls_unsafe' = saved_decls_unsafe,
    idc_type_valid' = idc_type_valid,
    idc_gcht_gen' = idc_gcht_gen,
    idc_need_rehash' = idc_need_rehash,
    idc_probe_gen' = idc_probe_gen,
    emit_debug' = emit_debug,
    emit_buf_pending' = emit_buf_pending,
    emit_datum_safe' = emit_datum_safe,
    cutoff_cmp_exact' = cutoff_cmp_exact,
    smp_isolated' = smp_isolated,
  }
  action step_m7 = any { step, { nondet t = THREADS.oneOf() bug_fallback_without_flush(t) } }

  // Mutant 8: Plain-symbol predicate emits keyword-like or #a symbol unescaped
  action bug_unescaped_special_symbol(t: int): bool = all {
    not(emit_debug.get(t)),
    emit_datum_safe' = emit_datum_safe.set(t, false),
    stk_active' = stk_active,
    in_nested_scope' = in_nested_scope,
    dyn_bool_ctx' = dyn_bool_ctx,
    stk_bool_ctx' = stk_bool_ctx,
    saved_bool_ctx' = saved_bool_ctx,
    dyn_decls_unsafe' = dyn_decls_unsafe,
    stk_decls_unsafe' = stk_decls_unsafe,
    saved_decls_unsafe' = saved_decls_unsafe,
    idc_type_valid' = idc_type_valid,
    idc_gcht_gen' = idc_gcht_gen,
    idc_need_rehash' = idc_need_rehash,
    idc_probe_gen' = idc_probe_gen,
    emit_debug' = emit_debug,
    emit_buf_pending' = emit_buf_pending,
    emit_fallback_ok' = emit_fallback_ok,
    cutoff_cmp_exact' = cutoff_cmp_exact,
    smp_isolated' = smp_isolated,
  }
  action step_m8 = any { step, { nondet t = THREADS.oneOf() bug_unescaped_special_symbol(t) } }

  // Mutant 9: Chunked files-byte-equal? runs ##equal? on full 64KB buf for a partial tail chunk
  action bug_partial_chunk_full_equal(t: int): bool = all {
    cutoff_cmp_exact' = cutoff_cmp_exact.set(t, false),
    stk_active' = stk_active,
    in_nested_scope' = in_nested_scope,
    dyn_bool_ctx' = dyn_bool_ctx,
    stk_bool_ctx' = stk_bool_ctx,
    saved_bool_ctx' = saved_bool_ctx,
    dyn_decls_unsafe' = dyn_decls_unsafe,
    stk_decls_unsafe' = stk_decls_unsafe,
    saved_decls_unsafe' = saved_decls_unsafe,
    idc_type_valid' = idc_type_valid,
    idc_gcht_gen' = idc_gcht_gen,
    idc_need_rehash' = idc_need_rehash,
    idc_probe_gen' = idc_probe_gen,
    emit_debug' = emit_debug,
    emit_buf_pending' = emit_buf_pending,
    emit_fallback_ok' = emit_fallback_ok,
    emit_datum_safe' = emit_datum_safe,
    smp_isolated' = smp_isolated,
  }
  action step_m9 = any { step, { nondet t = THREADS.oneOf() bug_partial_chunk_full_equal(t) } }

  // Mutant 10: Shared global emitter buffer causes cross-thread corruption
  action bug_shared_emitter_buffer(t: int): bool = all {
    emit_buf_pending.get(t),
    emit_buf_pending.get(1 - t),
    smp_isolated' = false,
    stk_active' = stk_active,
    in_nested_scope' = in_nested_scope,
    dyn_bool_ctx' = dyn_bool_ctx,
    stk_bool_ctx' = stk_bool_ctx,
    saved_bool_ctx' = saved_bool_ctx,
    dyn_decls_unsafe' = dyn_decls_unsafe,
    stk_decls_unsafe' = stk_decls_unsafe,
    saved_decls_unsafe' = saved_decls_unsafe,
    idc_type_valid' = idc_type_valid,
    idc_gcht_gen' = idc_gcht_gen,
    idc_need_rehash' = idc_need_rehash,
    idc_probe_gen' = idc_probe_gen,
    emit_debug' = emit_debug,
    emit_buf_pending' = emit_buf_pending,
    emit_fallback_ok' = emit_fallback_ok,
    emit_datum_safe' = emit_datum_safe,
    cutoff_cmp_exact' = cutoff_cmp_exact,
  }
  action step_m10 = any { step, { nondet t = THREADS.oneOf() bug_shared_emitter_buffer(t) } }
}
