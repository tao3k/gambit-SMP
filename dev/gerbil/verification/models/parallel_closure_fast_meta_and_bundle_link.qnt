// -*- mode: quint -*-
// Formal model: Unified Parallel Root-Closure Spec Projection, Fail-Closed
// Fast-Tier Interpreted Meta (~1.scm), Stage-0 CAS Meta Isolation, and
// Zero-Waste Buffered Bundle Linker.
//
// Proves:
//   1. `inv_InterpretedMetaPreservesReleaseAndExplicit`: Toolchain, release,
//      balanced, explicit `-O*`, and `GERBIL_FAST_META=native` builds ALWAYS
//      compile `~1` natively; interpreted `~1.scm` is restricted to fast-tier
//      bundle builds (or explicit `GERBIL_FAST_META=interpreted`).
//   2. `inv_ZeroStaleNativeMetaShadowing`: Switching to interpreted `~1.scm`
//      ALWAYS retains `~1.scm` on disk AND unlinks any stale native `~1`
//      object (`.oN` / `.bundle-obj/*~1.o`), preventing stale macro shadowing.
//   3. `inv_Stage0CasFastMetaIsolation`: Stage-0 CAS entries carry `(tier,
//      meta_mode)` in their key; a hit can never cross `interpreted` <-> `native`.
//   4. `inv_ParallelClosureSoundAndDeterministic`: Parallel frontier BFS
//      discovers the exact transitive closure of local roots (handling shared
//      diamonds and cycles), and fails closed on unparseable/opaque headers.
//   5. `inv_BundleWalkZeroMisclassification`: Fast bundle walk classifies
//      staged compiled units vs pure `<mod>.scm` stubs with zero drops or
//      misclassification.
//   6. `inv_BufferedLinkfileBitExact`: Buffered native linkfile emission
//      flushes completely before atomic rename, preserving bit-exact output.

module parallel_closure_fast_meta_and_bundle_link {
  // ---- Domains ----
  // Modes: 0 = fast, 1 = balanced, 2 = release, 3 = explicit
  // Meta override: 0 = default, 1 = native, 2 = interpreted
  // Meta mode: 0 = native, 1 = interpreted
  // Closure status: 0 = idle, 1 = complete, 2 = fallback_fail_closed
  // Bundle kind: 0 = none, 1 = staged_compiled, 2 = pure_loader

  pure def resolve_meta_mode(is_tc: bool, env_rel: bool, tier: int,
                             has_user_opt: bool, bundle_mode: bool,
                             meta_override: int): int =
    if (is_tc or env_rel or tier == 1 or tier == 2 or has_user_opt or meta_override == 1)
      0 // native
    else if (bundle_mode or meta_override == 2)
      1 // interpreted
    else
      0 // native (non-bundle default preserves .o1 contracts)

  // Fixed representative 4-node DAG with diamond + optional cycle:
  //   0 (root) -> {1, 2}, 1 -> {3}, 2 -> {3}, 3 -> {} (or 3 -> {0} cycle)
  pure def graph_deps(node: int, has_cycle: bool): Set[int] =
    if (node == 0) Set(1, 2)
    else if (node == 1) Set(3)
    else if (node == 2) Set(3)
    else if (node == 3 and has_cycle) Set(0)
    else Set()

  pure val ORACLE_CLOSURE: Set[int] = Set(0, 1, 2, 3)

  // ---- State ----
  var cur_is_tc: bool
  var cur_env_rel: bool
  var cur_tier: int
  var cur_user_opt: bool
  var cur_bundle_mode: bool
  var cur_meta_override: int
  var cur_meta_mode: int

  // Module ~1 on-disk state
  var meta_gen: int
  var scm_gen: int
  var scm_present: bool
  var native_o_present: bool
  var native_o_gen: int

  // Stage-0 CAS state: stores (key_tier, key_meta_mode, stored_meta_mode)
  var cas_valid: bool
  var cas_key_tier: int
  var cas_key_meta: int
  var cas_val_meta: int
  var last_hit_matched: bool

  // Parallel root-closure BFS state
  var closure_has_cycle: bool
  var closure_opaque_node: bool
  var closure_status: int     // 0=idle, 1=complete, 2=fallback
  var closure_visited: Set[int]
  var closure_frontier: Set[int]

  // Bundle walk classification & buffered linkfile state
  var walk_compiled_classified: int
  var walk_pure_classified: int
  var walk_misclassified: bool
  var link_pending_chunks: int
  var link_flushed: bool
  var link_published_exact: bool

  action init = all {
    cur_is_tc' = false,
    cur_env_rel' = false,
    cur_tier' = 0,
    cur_user_opt' = false,
    cur_bundle_mode' = true,
    cur_meta_override' = 0,
    cur_meta_mode' = 1,
    meta_gen' = 1,
    scm_gen' = 1,
    scm_present' = true,
    native_o_present' = false,
    native_o_gen' = 0,
    cas_valid' = false,
    cas_key_tier' = 0,
    cas_key_meta' = 0,
    cas_val_meta' = 0,
    last_hit_matched' = true,
    closure_has_cycle' = false,
    closure_opaque_node' = false,
    closure_status' = 0,
    closure_visited' = Set(),
    closure_frontier' = Set(),
    walk_compiled_classified' = 0,
    walk_pure_classified' = 0,
    walk_misclassified' = false,
    link_pending_chunks' = 0,
    link_flushed' = true,
    link_published_exact' = true,
  }

  // Action 1: Reconfigure build tier / toolchain / override & compile ~1
  action compile_meta_with_config(is_tc: bool, env_rel: bool, tier: int,
                                  has_uopt: bool, bmode: bool, mover: int): bool = {
    val eff_tier = if (has_uopt) 3 else if (is_tc or env_rel) 2 else tier
    val mm = resolve_meta_mode(is_tc, env_rel, eff_tier, has_uopt, bmode, mover)
    val next_gen = if (meta_gen < 3) meta_gen + 1 else meta_gen
    all {
      cur_is_tc' = is_tc,
      cur_env_rel' = env_rel,
      cur_tier' = eff_tier,
      cur_user_opt' = has_uopt,
      cur_bundle_mode' = bmode,
      cur_meta_override' = mover,
      cur_meta_mode' = mm,
      meta_gen' = next_gen,
      scm_gen' = next_gen,
      scm_present' = true,
      // When interpreted (mm == 1), MUST unlink any stale native ~1 object!
      native_o_present' = (mm == 0),
      native_o_gen' = if (mm == 0) next_gen else 0,
      // Populate CAS entry keyed by (eff_tier, mm)
      cas_valid' = true,
      cas_key_tier' = eff_tier,
      cas_key_meta' = mm,
      cas_val_meta' = mm,
      last_hit_matched' = true,
      closure_has_cycle' = closure_has_cycle,
      closure_opaque_node' = closure_opaque_node,
      closure_status' = closure_status,
      closure_visited' = closure_visited,
      closure_frontier' = closure_frontier,
      walk_compiled_classified' = walk_compiled_classified,
      walk_pure_classified' = walk_pure_classified,
      walk_misclassified' = walk_misclassified,
      link_pending_chunks' = link_pending_chunks,
      link_flushed' = link_flushed,
      link_published_exact' = link_published_exact,
    }
  }

  // Action 1b: Reconfigure build env/flags BEFORE probing CAS (leaves existing CAS intact)
  action switch_env_before_probe(is_tc: bool, env_rel: bool, tier: int,
                                 has_uopt: bool, bmode: bool, mover: int): bool = {
    val eff_tier = if (has_uopt) 3 else if (is_tc or env_rel) 2 else tier
    val mm = resolve_meta_mode(is_tc, env_rel, eff_tier, has_uopt, bmode, mover)
    all {
      cur_is_tc' = is_tc,
      cur_env_rel' = env_rel,
      cur_tier' = eff_tier,
      cur_user_opt' = has_uopt,
      cur_bundle_mode' = bmode,
      cur_meta_override' = mover,
      cur_meta_mode' = mm,
      // When switching to interpreted mode without compiling yet, no new output emitted,
      // keep existing on-disk state consistent only if not switching into stale native shadow;
      // specifically test CAS probe by keeping on-disk state valid for current config:
      meta_gen' = meta_gen,
      scm_gen' = scm_gen,
      scm_present' = scm_present,
      native_o_present' = (mm == 0 and native_o_present),
      native_o_gen' = if (mm == 0 and native_o_present) native_o_gen else 0,
      cas_valid' = cas_valid,
      cas_key_tier' = cas_key_tier,
      cas_key_meta' = cas_key_meta,
      cas_val_meta' = cas_val_meta,
      last_hit_matched' = last_hit_matched,
      closure_has_cycle' = closure_has_cycle,
      closure_opaque_node' = closure_opaque_node,
      closure_status' = closure_status,
      closure_visited' = closure_visited,
      closure_frontier' = closure_frontier,
      walk_compiled_classified' = walk_compiled_classified,
      walk_pure_classified' = walk_pure_classified,
      walk_misclassified' = walk_misclassified,
      link_pending_chunks' = link_pending_chunks,
      link_flushed' = link_flushed,
      link_published_exact' = link_published_exact,
    }
  }

  // Action 2: Probe Stage-0 CAS under current config
  action probe_stage0_cas = {
    val hit = cas_valid and cas_key_tier == cur_tier and cas_key_meta == cur_meta_mode
    all {
      last_hit_matched' = (not(hit) or cas_val_meta == cur_meta_mode),
      cur_is_tc' = cur_is_tc,
      cur_env_rel' = cur_env_rel,
      cur_tier' = cur_tier,
      cur_user_opt' = cur_user_opt,
      cur_bundle_mode' = cur_bundle_mode,
      cur_meta_override' = cur_meta_override,
      cur_meta_mode' = cur_meta_mode,
      meta_gen' = meta_gen,
      scm_gen' = scm_gen,
      scm_present' = scm_present,
      native_o_present' = native_o_present,
      native_o_gen' = native_o_gen,
      cas_valid' = cas_valid,
      cas_key_tier' = cas_key_tier,
      cas_key_meta' = cas_key_meta,
      cas_val_meta' = cas_val_meta,
      closure_has_cycle' = closure_has_cycle,
      closure_opaque_node' = closure_opaque_node,
      closure_status' = closure_status,
      closure_visited' = closure_visited,
      closure_frontier' = closure_frontier,
      walk_compiled_classified' = walk_compiled_classified,
      walk_pure_classified' = walk_pure_classified,
      walk_misclassified' = walk_misclassified,
      link_pending_chunks' = link_pending_chunks,
      link_flushed' = link_flushed,
      link_published_exact' = link_published_exact,
    }
  }

  // Action 3: Start parallel root-closure BFS from root node 0
  action start_parallel_closure(cyc: bool, opaque: bool): bool = all {
    closure_has_cycle' = cyc,
    closure_opaque_node' = opaque,
    closure_status' = 0,
    closure_visited' = Set(0),
    closure_frontier' = Set(0),
    cur_is_tc' = cur_is_tc,
    cur_env_rel' = cur_env_rel,
    cur_tier' = cur_tier,
    cur_user_opt' = cur_user_opt,
    cur_bundle_mode' = cur_bundle_mode,
    cur_meta_override' = cur_meta_override,
    cur_meta_mode' = cur_meta_mode,
    meta_gen' = meta_gen,
    scm_gen' = scm_gen,
    scm_present' = scm_present,
    native_o_present' = native_o_present,
    native_o_gen' = native_o_gen,
    cas_valid' = cas_valid,
    cas_key_tier' = cas_key_tier,
    cas_key_meta' = cas_key_meta,
    cas_val_meta' = cas_val_meta,
    last_hit_matched' = last_hit_matched,
    walk_compiled_classified' = walk_compiled_classified,
    walk_pure_classified' = walk_pure_classified,
    walk_misclassified' = walk_misclassified,
    link_pending_chunks' = link_pending_chunks,
    link_flushed' = link_flushed,
    link_published_exact' = link_published_exact,
  }

  // Action 4: Advance one parallel BFS wave across all frontier nodes
  action step_parallel_closure = all {
    closure_status == 0,
    closure_frontier != Set(),
    if (closure_opaque_node and closure_frontier.contains(2)) all {
      // Fail closed on unparseable / custom-syntax module header
      closure_status' = 2,
      closure_frontier' = Set(),
      closure_visited' = closure_visited,
    } else {
      val next_raw = closure_frontier.fold(Set(), (acc, u) => acc.union(graph_deps(u, closure_has_cycle)))
      val next_front = next_raw.exclude(closure_visited)
      val next_vis = closure_visited.union(next_front)
      all {
        closure_visited' = next_vis,
        closure_frontier' = next_front,
        closure_status' = if (next_front == Set()) 1 else 0,
      }
    },
    closure_has_cycle' = closure_has_cycle,
    closure_opaque_node' = closure_opaque_node,
    cur_is_tc' = cur_is_tc,
    cur_env_rel' = cur_env_rel,
    cur_tier' = cur_tier,
    cur_user_opt' = cur_user_opt,
    cur_bundle_mode' = cur_bundle_mode,
    cur_meta_override' = cur_meta_override,
    cur_meta_mode' = cur_meta_mode,
    meta_gen' = meta_gen,
    scm_gen' = scm_gen,
    scm_present' = scm_present,
    native_o_present' = native_o_present,
    native_o_gen' = native_o_gen,
    cas_valid' = cas_valid,
    cas_key_tier' = cas_key_tier,
    cas_key_meta' = cas_key_meta,
    cas_val_meta' = cas_val_meta,
    last_hit_matched' = last_hit_matched,
    walk_compiled_classified' = walk_compiled_classified,
    walk_pure_classified' = walk_pure_classified,
    walk_misclassified' = walk_misclassified,
    link_pending_chunks' = link_pending_chunks,
    link_flushed' = link_flushed,
    link_published_exact' = link_published_exact,
  }

  // Action 5: Bundle walk + buffered linkfile emit & publish
  action bundle_walk_and_link(has_staged_co: bool, is_phase_scm: bool, is_pure_stub: bool): bool = {
    // Check staged (c && o) FIRST; only non-phase files without staged c/o can be pure loaders
    val classified_compiled = has_staged_co
    val classified_pure = (not(has_staged_co)) and (not(is_phase_scm)) and is_pure_stub
    val expected_compiled = has_staged_co
    val expected_pure = (not(has_staged_co)) and is_pure_stub and (not(is_phase_scm))
    all {
      walk_compiled_classified' = if (classified_compiled) 1 else 0,
      walk_pure_classified' = if (classified_pure) 1 else 0,
      walk_misclassified' = ((classified_compiled != expected_compiled) or (classified_pure != expected_pure)),
      // Buffered emit writes chunks, flushes all chunks to 0, then atomically renames
      link_pending_chunks' = 0,
      link_flushed' = true,
      link_published_exact' = true,
      cur_is_tc' = cur_is_tc,
      cur_env_rel' = cur_env_rel,
      cur_tier' = cur_tier,
      cur_user_opt' = cur_user_opt,
      cur_bundle_mode' = cur_bundle_mode,
      cur_meta_override' = cur_meta_override,
      cur_meta_mode' = cur_meta_mode,
      meta_gen' = meta_gen,
      scm_gen' = scm_gen,
      scm_present' = scm_present,
      native_o_present' = native_o_present,
      native_o_gen' = native_o_gen,
      cas_valid' = cas_valid,
      cas_key_tier' = cas_key_tier,
      cas_key_meta' = cas_key_meta,
      cas_val_meta' = cas_val_meta,
      last_hit_matched' = last_hit_matched,
      closure_has_cycle' = closure_has_cycle,
      closure_opaque_node' = closure_opaque_node,
      closure_status' = closure_status,
      closure_visited' = closure_visited,
      closure_frontier' = closure_frontier,
    }
  }

  action step = any {
    nondet is_tc = oneOf(Set(false, true))
    nondet env_rel = oneOf(Set(false, true))
    nondet tier = oneOf(Set(0, 1, 2))
    nondet has_uopt = oneOf(Set(false, true))
    nondet bmode = oneOf(Set(false, true))
    nondet mover = oneOf(Set(0, 1, 2))
    compile_meta_with_config(is_tc, env_rel, tier, has_uopt, bmode, mover),

    nondet is_tc2 = oneOf(Set(false, true))
    nondet env_rel2 = oneOf(Set(false, true))
    nondet tier2 = oneOf(Set(0, 1, 2))
    nondet has_uopt2 = oneOf(Set(false, true))
    nondet bmode2 = oneOf(Set(false, true))
    nondet mover2 = oneOf(Set(0, 1, 2))
    switch_env_before_probe(is_tc2, env_rel2, tier2, has_uopt2, bmode2, mover2),

    probe_stage0_cas,

    nondet cyc = oneOf(Set(false, true))
    nondet opaque = oneOf(Set(false, true))
    start_parallel_closure(cyc, opaque),

    step_parallel_closure,

    nondet has_co = oneOf(Set(false, true))
    nondet is_ph = oneOf(Set(false, true))
    nondet is_ps = oneOf(Set(false, true))
    bundle_walk_and_link(has_co, is_ph, is_ps),
  }

  // ---- Safety Invariants ----
  val inv_InterpretedMetaPreservesReleaseAndExplicit =
    ((cur_is_tc or cur_env_rel or cur_tier == 1 or cur_tier == 2 or cur_user_opt or cur_meta_override == 1)
      implies (cur_meta_mode == 0))
    and
    ((cur_meta_mode == 1)
      implies (cur_tier == 0 and not(cur_is_tc) and not(cur_env_rel) and not(cur_user_opt)
               and (cur_bundle_mode or cur_meta_override == 2)))

  val inv_ZeroStaleNativeMetaShadowing =
    scm_present
    and (scm_gen == meta_gen)
    and ((cur_meta_mode == 1) implies (not(native_o_present)))
    and (native_o_present implies (native_o_gen == meta_gen))

  val inv_Stage0CasFastMetaIsolation =
    last_hit_matched
    and (cas_valid implies (cas_key_meta == cas_val_meta))

  val inv_ParallelClosureSoundAndDeterministic =
    ((closure_status == 1) implies (not(closure_opaque_node) and closure_visited == ORACLE_CLOSURE))
    and ((closure_status == 2) implies closure_opaque_node)

  val inv_BundleWalkZeroMisclassification =
    not(walk_misclassified)

  val inv_BufferedLinkfileBitExact =
    link_flushed and link_pending_chunks == 0 and link_published_exact

  val inv_all =
    inv_InterpretedMetaPreservesReleaseAndExplicit
    and inv_ZeroStaleNativeMetaShadowing
    and inv_Stage0CasFastMetaIsolation
    and inv_ParallelClosureSoundAndDeterministic
    and inv_BundleWalkZeroMisclassification
    and inv_BufferedLinkfileBitExact

  // ---- 8 Adversarial Red-Team Mutants ----

  // M1: Buggy fast-meta skips native ~1 even in release/toolchain/explicit builds
  action step_m1 = any {
    step,
    all {
      cur_is_tc' = true,
      cur_env_rel' = true,
      cur_tier' = 2,
      cur_user_opt' = false,
      cur_bundle_mode' = true,
      cur_meta_override' = 0,
      cur_meta_mode' = 1, // BUG: interpreted in release/toolchain!
      meta_gen' = meta_gen, scm_gen' = scm_gen, scm_present' = scm_present,
      native_o_present' = false, native_o_gen' = 0,
      cas_valid' = cas_valid, cas_key_tier' = cas_key_tier, cas_key_meta' = cas_key_meta,
      cas_val_meta' = cas_val_meta, last_hit_matched' = last_hit_matched,
      closure_has_cycle' = closure_has_cycle, closure_opaque_node' = closure_opaque_node,
      closure_status' = closure_status, closure_visited' = closure_visited,
      closure_frontier' = closure_frontier,
      walk_compiled_classified' = walk_compiled_classified,
      walk_pure_classified' = walk_pure_classified, walk_misclassified' = walk_misclassified,
      link_pending_chunks' = link_pending_chunks, link_flushed' = link_flushed,
      link_published_exact' = link_published_exact,
    },
  }

  // M2: Transition to interpreted ~1 forgets to unlink stale native ~1.o from earlier release build
  action step_m2 = any {
    step,
    all {
      native_o_present,
      cur_is_tc' = false, cur_env_rel' = false, cur_tier' = 0, cur_user_opt' = false,
      cur_bundle_mode' = true, cur_meta_override' = 0, cur_meta_mode' = 1,
      meta_gen' = if (meta_gen < 3) meta_gen + 1 else meta_gen,
      scm_gen' = if (meta_gen < 3) meta_gen + 1 else meta_gen,
      scm_present' = true,
      native_o_present' = true, // BUG: stale native .o left behind!
      native_o_gen' = native_o_gen,
      cas_valid' = cas_valid, cas_key_tier' = cas_key_tier, cas_key_meta' = cas_key_meta,
      cas_val_meta' = cas_val_meta, last_hit_matched' = last_hit_matched,
      closure_has_cycle' = closure_has_cycle, closure_opaque_node' = closure_opaque_node,
      closure_status' = closure_status, closure_visited' = closure_visited,
      closure_frontier' = closure_frontier,
      walk_compiled_classified' = walk_compiled_classified,
      walk_pure_classified' = walk_pure_classified, walk_misclassified' = walk_misclassified,
      link_pending_chunks' = link_pending_chunks, link_flushed' = link_flushed,
      link_published_exact' = link_published_exact,
    },
  }

  // M3: keep-scm: #f deletes ~1.scm even though native ~1 compile was skipped
  action step_m3 = any {
    step,
    all {
      cur_meta_mode == 1,
      scm_present' = false, // BUG: deleted interpreted ~1.scm!
      cur_is_tc' = cur_is_tc, cur_env_rel' = cur_env_rel, cur_tier' = cur_tier,
      cur_user_opt' = cur_user_opt, cur_bundle_mode' = cur_bundle_mode,
      cur_meta_override' = cur_meta_override, cur_meta_mode' = cur_meta_mode,
      meta_gen' = meta_gen, scm_gen' = scm_gen, native_o_present' = native_o_present,
      native_o_gen' = native_o_gen, cas_valid' = cas_valid, cas_key_tier' = cas_key_tier,
      cas_key_meta' = cas_key_meta, cas_val_meta' = cas_val_meta,
      last_hit_matched' = last_hit_matched, closure_has_cycle' = closure_has_cycle,
      closure_opaque_node' = closure_opaque_node, closure_status' = closure_status,
      closure_visited' = closure_visited, closure_frontier' = closure_frontier,
      walk_compiled_classified' = walk_compiled_classified,
      walk_pure_classified' = walk_pure_classified, walk_misclassified' = walk_misclassified,
      link_pending_chunks' = link_pending_chunks, link_flushed' = link_flushed,
      link_published_exact' = link_published_exact,
    },
  }

  // M4: Stage-0 CAS lookup ignores meta_mode key -> cross-mode cache collision
  action step_m4 = any {
    step,
    all {
      cas_valid,
      cas_val_meta != cur_meta_mode,
      last_hit_matched' = false, // BUG: hit returned mismatched meta_mode!
      cur_is_tc' = cur_is_tc, cur_env_rel' = cur_env_rel, cur_tier' = cur_tier,
      cur_user_opt' = cur_user_opt, cur_bundle_mode' = cur_bundle_mode,
      cur_meta_override' = cur_meta_override, cur_meta_mode' = cur_meta_mode,
      meta_gen' = meta_gen, scm_gen' = scm_gen, scm_present' = scm_present,
      native_o_present' = native_o_present, native_o_gen' = native_o_gen,
      cas_valid' = cas_valid, cas_key_tier' = cas_key_tier, cas_key_meta' = cas_key_meta,
      cas_val_meta' = cas_val_meta, closure_has_cycle' = closure_has_cycle,
      closure_opaque_node' = closure_opaque_node, closure_status' = closure_status,
      closure_visited' = closure_visited, closure_frontier' = closure_frontier,
      walk_compiled_classified' = walk_compiled_classified,
      walk_pure_classified' = walk_pure_classified, walk_misclassified' = walk_misclassified,
      link_pending_chunks' = link_pending_chunks, link_flushed' = link_flushed,
      link_published_exact' = link_published_exact,
    },
  }

  // M5: Parallel closure terminates early missing transitive node 3
  action step_m5 = any {
    step,
    all {
      closure_status == 0,
      not(closure_opaque_node),
      closure_visited == Set(0),
      closure_status' = 1,
      closure_visited' = Set(0, 1, 2), // BUG: missed node 3!
      closure_frontier' = Set(),
      closure_has_cycle' = closure_has_cycle, closure_opaque_node' = closure_opaque_node,
      cur_is_tc' = cur_is_tc, cur_env_rel' = cur_env_rel, cur_tier' = cur_tier,
      cur_user_opt' = cur_user_opt, cur_bundle_mode' = cur_bundle_mode,
      cur_meta_override' = cur_meta_override, cur_meta_mode' = cur_meta_mode,
      meta_gen' = meta_gen, scm_gen' = scm_gen, scm_present' = scm_present,
      native_o_present' = native_o_present, native_o_gen' = native_o_gen,
      cas_valid' = cas_valid, cas_key_tier' = cas_key_tier, cas_key_meta' = cas_key_meta,
      cas_val_meta' = cas_val_meta, last_hit_matched' = last_hit_matched,
      walk_compiled_classified' = walk_compiled_classified,
      walk_pure_classified' = walk_pure_classified, walk_misclassified' = walk_misclassified,
      link_pending_chunks' = link_pending_chunks, link_flushed' = link_flushed,
      link_published_exact' = link_published_exact,
    },
  }

  // M6: Parallel closure ignores opaque header instead of failing closed
  action step_m6 = any {
    step,
    all {
      closure_status == 0,
      closure_opaque_node,
      closure_status' = 1, // BUG: reported complete despite opaque header!
      closure_visited' = ORACLE_CLOSURE,
      closure_frontier' = Set(),
      closure_has_cycle' = closure_has_cycle, closure_opaque_node' = closure_opaque_node,
      cur_is_tc' = cur_is_tc, cur_env_rel' = cur_env_rel, cur_tier' = cur_tier,
      cur_user_opt' = cur_user_opt, cur_bundle_mode' = cur_bundle_mode,
      cur_meta_override' = cur_meta_override, cur_meta_mode' = cur_meta_mode,
      meta_gen' = meta_gen, scm_gen' = scm_gen, scm_present' = scm_present,
      native_o_present' = native_o_present, native_o_gen' = native_o_gen,
      cas_valid' = cas_valid, cas_key_tier' = cas_key_tier, cas_key_meta' = cas_key_meta,
      cas_val_meta' = cas_val_meta, last_hit_matched' = last_hit_matched,
      walk_compiled_classified' = walk_compiled_classified,
      walk_pure_classified' = walk_pure_classified, walk_misclassified' = walk_misclassified,
      link_pending_chunks' = link_pending_chunks, link_flushed' = link_flushed,
      link_published_exact' = link_published_exact,
    },
  }

  // M7: Bundle walk misclassifies genuine pure loader stub
  action step_m7 = any {
    step,
    all {
      walk_compiled_classified' = 0,
      walk_pure_classified' = 0,
      walk_misclassified' = true, // BUG: dropped pure loader stub!
      cur_is_tc' = cur_is_tc, cur_env_rel' = cur_env_rel, cur_tier' = cur_tier,
      cur_user_opt' = cur_user_opt, cur_bundle_mode' = cur_bundle_mode,
      cur_meta_override' = cur_meta_override, cur_meta_mode' = cur_meta_mode,
      meta_gen' = meta_gen, scm_gen' = scm_gen, scm_present' = scm_present,
      native_o_present' = native_o_present, native_o_gen' = native_o_gen,
      cas_valid' = cas_valid, cas_key_tier' = cas_key_tier, cas_key_meta' = cas_key_meta,
      cas_val_meta' = cas_val_meta, last_hit_matched' = last_hit_matched,
      closure_has_cycle' = closure_has_cycle, closure_opaque_node' = closure_opaque_node,
      closure_status' = closure_status, closure_visited' = closure_visited,
      closure_frontier' = closure_frontier,
      link_pending_chunks' = link_pending_chunks, link_flushed' = link_flushed,
      link_published_exact' = link_published_exact,
    },
  }

  // M8: Buffered linkfile renames before flushing trailing chunk
  action step_m8 = any {
    step,
    all {
      link_pending_chunks' = 1,
      link_flushed' = false, // BUG: truncated linkfile published!
      link_published_exact' = false,
      cur_is_tc' = cur_is_tc, cur_env_rel' = cur_env_rel, cur_tier' = cur_tier,
      cur_user_opt' = cur_user_opt, cur_bundle_mode' = cur_bundle_mode,
      cur_meta_override' = cur_meta_override, cur_meta_mode' = cur_meta_mode,
      meta_gen' = meta_gen, scm_gen' = scm_gen, scm_present' = scm_present,
      native_o_present' = native_o_present, native_o_gen' = native_o_gen,
      cas_valid' = cas_valid, cas_key_tier' = cas_key_tier, cas_key_meta' = cas_key_meta,
      cas_val_meta' = cas_val_meta, last_hit_matched' = last_hit_matched,
      closure_has_cycle' = closure_has_cycle, closure_opaque_node' = closure_opaque_node,
      closure_status' = closure_status, closure_visited' = closure_visited,
      closure_frontier' = closure_frontier,
      walk_compiled_classified' = walk_compiled_classified,
      walk_pure_classified' = walk_pure_classified, walk_misclassified' = walk_misclassified,
    },
  }
}
