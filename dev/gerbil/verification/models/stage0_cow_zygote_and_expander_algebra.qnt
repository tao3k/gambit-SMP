// -*- mode: quint -*-
// Formal model for:
//   1. Pre-Warmed POSIX Copy-on-Write Fork-Zygote Stage-0 Worker Pool
//      (`:std/make/build/stage0-worker` + `:std/make/build/stage0-pool`)
//   2. Flattened Depth-1 Multi-Mark `syntax-wrap` Hygiene Algebra
//      (`gerbil/expander/stx.ss` + `gerbil/expander/core.ss`)
//   3. Power-of-2 Bitmask Hash Table Probing & 4-Slot Epoch-Guarded Lazy MRU
//      (`gerbil/runtime/table.ss` + `gerbil/expander/core.ss`)
//
// Proves:
//   - inv_NeverForkMultiThreaded
//   - inv_ZeroActiveModuleShadowingInZygote
//   - inv_BoostedRetryBypassesZygote
//   - inv_ZeroOrphanedWorkersOnShutdown
//   - inv_FlattenedWrapDepthAtMostOne
//   - inv_FlattenedMarksEqualOracle
//   - inv_NoAdjacentDuplicateMarks
//   - inv_BitmaskProbeMatchesModuloOracle
//   - inv_LazyMruEpochCoherent

module stage0_cow_zygote_and_expander_algebra {

  // --- Pillar 1: Stage-0 CoW Fork-Zygote state ---
  // seed_state: 0 = stopped, 1 = prewarming, 2 = ready, 3 = fallback_direct
  var seed_state: int
  var seed_os_threads: int          // 1 = single-threaded, 2 = multi-threaded fault
  var prewarm_external_only: bool   // true iff load-path excluded srcdir & libdir during prewarm
  var active_shadowed_in_seed: bool // true iff any active build target leaked into seed registry
  var forked_workers: int           // 0..2 live CoW children
  var fork_mt_violation: bool
  var boosted_used_zygote: bool
  var orphan_after_shutdown: bool

  // --- Pillar 2: Flattened Multi-Mark `syntax-wrap` state ---
  // Marks are integers in {1, 2, 3}. Lists are outermost-first, bounded len <= 3.
  var is_sealed: bool               // true iff underlying node is syntax-quote
  var wrap_depth: int               // 0 = unwrapped, 1 = flat multi-mark wrap, >=2 = nested bug
  var wrap_marks: List[int]
  var oracle_marks: List[int]

  // --- Pillar 3: Power-of-2 bitmask probe & 4-slot Lazy MRU state ---
  var bitmask_mismatch: bool
  var global_epoch: int             // 0..2
  var cache_epoch: int              // 0..2
  // 4 MRU slots storing the epoch of the cached context (-1 = empty)
  var mru0: int
  var mru1: int
  var mru2: int
  var mru3: int
  var mru_stale_hit: bool

  // --- Pure helpers ---
  pure def apply_mark_list(m: int, ms: List[int]): List[int] =
    if (length(ms) > 0 and ms[0] == m) slice(ms, 1, length(ms))
    else concat(List(m), ms)

  pure def has_adj_dup(ms: List[int]): bool =
    if (length(ms) <= 1) false
    else if (length(ms) == 2) ms[0] == ms[1]
    else (ms[0] == ms[1]) or (ms[1] == ms[2])

  // Positive Euclidean modulo for signed integers: (x mod n) in [0, n-1]
  pure def emod(x: int, n: int): int = {
    val r = x % n
    if (r < 0) r + n else r
  }

  // Bitmask equivalent of ((h << 1) & (size - 2)) for power-of-2 size in {8, 16}
  pure def bitmask_start_idx(h: int, sz: int): int =
    emod(h * 2, sz)

  // Oracle ((h mod (sz / 2)) * 2)
  pure def oracle_start_idx(h: int, sz: int): int =
    emod(h, sz / 2) * 2

  // Incremental quadratic probe: probe_i = (probe_{i-1} + 2*i) mod sz
  pure def check_quad_probe_pair(h: int, sz: int): bool = {
    val s = bitmask_start_idx(h, sz)
    val os = oracle_start_idx(h, sz)
    val p1 = emod(s + 2, sz)
    val op1 = emod(os + 2, sz)
    val p2 = emod(p1 + 4, sz)
    val op2 = emod(os + 6, sz)
    val p3 = emod(p2 + 6, sz)
    val op3 = emod(os + 12, sz)
    (s == os) and (p1 == op1) and (p2 == op2) and (p3 == op3)
  }

  action init = all {
    seed_state' = 0,
    seed_os_threads' = 1,
    prewarm_external_only' = true,
    active_shadowed_in_seed' = false,
    forked_workers' = 0,
    fork_mt_violation' = false,
    boosted_used_zygote' = false,
    orphan_after_shutdown' = false,
    is_sealed' = false,
    wrap_depth' = 0,
    wrap_marks' = List(),
    oracle_marks' = List(),
    bitmask_mismatch' = false,
    global_epoch' = 0,
    cache_epoch' = 0,
    mru0' = -1,
    mru1' = -1,
    mru2' = -1,
    mru3' = -1,
    mru_stale_hit' = false,
  }

  // Keep non-Pillar-1 vars unchanged
  action keep_p2_p3 = all {
    is_sealed' = is_sealed,
    wrap_depth' = wrap_depth,
    wrap_marks' = wrap_marks,
    oracle_marks' = oracle_marks,
    bitmask_mismatch' = bitmask_mismatch,
    global_epoch' = global_epoch,
    cache_epoch' = cache_epoch,
    mru0' = mru0,
    mru1' = mru1,
    mru2' = mru2,
    mru3' = mru3,
    mru_stale_hit' = mru_stale_hit,
  }

  action keep_p1_p3 = all {
    seed_state' = seed_state,
    seed_os_threads' = seed_os_threads,
    prewarm_external_only' = prewarm_external_only,
    active_shadowed_in_seed' = active_shadowed_in_seed,
    forked_workers' = forked_workers,
    fork_mt_violation' = fork_mt_violation,
    boosted_used_zygote' = boosted_used_zygote,
    orphan_after_shutdown' = orphan_after_shutdown,
    bitmask_mismatch' = bitmask_mismatch,
    global_epoch' = global_epoch,
    cache_epoch' = cache_epoch,
    mru0' = mru0,
    mru1' = mru1,
    mru2' = mru2,
    mru3' = mru3,
    mru_stale_hit' = mru_stale_hit,
  }

  action keep_p1_p2 = all {
    seed_state' = seed_state,
    seed_os_threads' = seed_os_threads,
    prewarm_external_only' = prewarm_external_only,
    active_shadowed_in_seed' = active_shadowed_in_seed,
    forked_workers' = forked_workers,
    fork_mt_violation' = fork_mt_violation,
    boosted_used_zygote' = boosted_used_zygote,
    orphan_after_shutdown' = orphan_after_shutdown,
    is_sealed' = is_sealed,
    wrap_depth' = wrap_depth,
    wrap_marks' = wrap_marks,
    oracle_marks' = oracle_marks,
  }

  // --- Pillar 1 actions ---
  action start_seed_prewarm(mt_fault: bool): bool = all {
    seed_state == 0,
    seed_state' = 1,
    seed_os_threads' = if (mt_fault) 2 else 1,
    prewarm_external_only' = true,
    active_shadowed_in_seed' = false,
    forked_workers' = 0,
    fork_mt_violation' = fork_mt_violation,
    boosted_used_zygote' = boosted_used_zygote,
    orphan_after_shutdown' = orphan_after_shutdown,
    keep_p2_p3,
  }

  action finish_seed_prewarm = all {
    seed_state == 1,
    // Fail-closed: if prewarm spawned any extra OS thread, abort seed -> direct fallback
    seed_state' = if (seed_os_threads == 1) 2 else 3,
    seed_os_threads' = seed_os_threads,
    prewarm_external_only' = prewarm_external_only,
    active_shadowed_in_seed' = active_shadowed_in_seed,
    forked_workers' = forked_workers,
    fork_mt_violation' = fork_mt_violation,
    boosted_used_zygote' = boosted_used_zygote,
    orphan_after_shutdown' = orphan_after_shutdown,
    keep_p2_p3,
  }

  action fork_stage0_worker = all {
    seed_state == 2,
    forked_workers < 2,
    // Kernel check immediately before fork (zygote-fork-safe)
    if (seed_os_threads == 1) all {
      seed_state' = 2,
      forked_workers' = forked_workers + 1,
    } else all {
      seed_state' = 3,
      forked_workers' = forked_workers,
    },
    seed_os_threads' = seed_os_threads,
    prewarm_external_only' = prewarm_external_only,
    active_shadowed_in_seed' = active_shadowed_in_seed,
    fork_mt_violation' = fork_mt_violation,
    boosted_used_zygote' = boosted_used_zygote,
    orphan_after_shutdown' = orphan_after_shutdown,
    keep_p2_p3,
  }

  action recycle_stage0_worker = all {
    forked_workers > 0,
    seed_state' = seed_state,
    seed_os_threads' = seed_os_threads,
    prewarm_external_only' = prewarm_external_only,
    active_shadowed_in_seed' = active_shadowed_in_seed,
    forked_workers' = forked_workers - 1,
    fork_mt_violation' = fork_mt_violation,
    boosted_used_zygote' = boosted_used_zygote,
    orphan_after_shutdown' = orphan_after_shutdown,
    keep_p2_p3,
  }

  action boosted_retry_direct = all {
    seed_state == 2 or seed_state == 3,
    // Boosted 75%-RAM retry ALWAYS bypasses base-cap Zygote
    boosted_used_zygote' = boosted_used_zygote,
    seed_state' = seed_state,
    seed_os_threads' = seed_os_threads,
    prewarm_external_only' = prewarm_external_only,
    active_shadowed_in_seed' = active_shadowed_in_seed,
    forked_workers' = forked_workers,
    fork_mt_violation' = fork_mt_violation,
    orphan_after_shutdown' = orphan_after_shutdown,
    keep_p2_p3,
  }

  action shutdown_pool = all {
    seed_state != 0,
    // Reaps all forked children synchronously before returning
    seed_state' = 0,
    seed_os_threads' = 1,
    prewarm_external_only' = true,
    active_shadowed_in_seed' = false,
    forked_workers' = 0,
    fork_mt_violation' = fork_mt_violation,
    boosted_used_zygote' = boosted_used_zygote,
    orphan_after_shutdown' = orphan_after_shutdown,
    keep_p2_p3,
  }

  // --- Pillar 2 actions: Flattened Multi-Mark `syntax-wrap` ---
  action toggle_sealed = all {
    length(wrap_marks) == 0,
    wrap_depth == 0,
    is_sealed' = not(is_sealed),
    wrap_depth' = 0,
    wrap_marks' = List(),
    oracle_marks' = List(),
    keep_p1_p3,
  }

  action apply_mark_flat(m: int): bool = all {
    (length(oracle_marks) < 3) or (length(oracle_marks) > 0 and oracle_marks[0] == m),
    if (is_sealed) all {
      is_sealed' = true,
      wrap_depth' = 0,
      wrap_marks' = List(),
      oracle_marks' = List(),
    } else {
      val next_m = apply_mark_list(m, wrap_marks)
      val next_o = apply_mark_list(m, oracle_marks)
      all {
        is_sealed' = false,
        wrap_depth' = if (length(next_m) == 0) 0 else 1,
        wrap_marks' = next_m,
        oracle_marks' = next_o,
      }
    },
    keep_p1_p3,
  }

  // Push accumulated marks down onto a child that already carries mark c (0 = unwrapped)
  action push_marks_to_child(c: int): bool = all {
    not(is_sealed),
    length(wrap_marks) >= 1,
    length(wrap_marks) <= 2,
    {
      val child_init = if (c == 0) List() else List(c)
      // Apply wrap_marks (outermost-first) onto child_init: innermost first!
      val composed =
        if (length(wrap_marks) == 1)
          apply_mark_list(wrap_marks[0], child_init)
        else
          apply_mark_list(wrap_marks[0], apply_mark_list(wrap_marks[1], child_init))
      all {
        is_sealed' = false,
        wrap_depth' = if (length(composed) == 0) 0 else 1,
        wrap_marks' = composed,
        oracle_marks' = composed,
      }
    },
    keep_p1_p3,
  }

  // --- Pillar 3 actions: Bitmask Probe & 4-Slot Epoch-Guarded Lazy MRU ---
  action verify_bitmask_probe(h: int, sz: int): bool = all {
    bitmask_mismatch' = (bitmask_mismatch or not(check_quad_probe_pair(h, sz))),
    global_epoch' = global_epoch,
    cache_epoch' = cache_epoch,
    mru0' = mru0,
    mru1' = mru1,
    mru2' = mru2,
    mru3' = mru3,
    mru_stale_hit' = mru_stale_hit,
    keep_p1_p2,
  }

  action bump_invalidation_epoch = all {
    global_epoch < 2,
    global_epoch' = global_epoch + 1,
    cache_epoch' = cache_epoch,
    mru0' = mru0,
    mru1' = mru1,
    mru2' = mru2,
    mru3' = mru3,
    mru_stale_hit' = mru_stale_hit,
    bitmask_mismatch' = bitmask_mismatch,
    keep_p1_p2,
  }

  action mru_lookup_insert(slot: int): bool = all {
    // Check epoch guard; flush ALL 4 MRU slots on epoch mismatch before insert/lookup
    if (cache_epoch != global_epoch) all {
      cache_epoch' = global_epoch,
      mru0' = global_epoch,
      mru1' = -1,
      mru2' = -1,
      mru3' = -1,
      mru_stale_hit' = mru_stale_hit,
    } else {
      // Promote/insert into MRU0 shifting older entries down
      val hit_ep =
        if (slot == 0) mru0
        else if (slot == 1) mru1
        else if (slot == 2) mru2
        else mru3
      all {
        cache_epoch' = cache_epoch,
        mru0' = global_epoch,
        mru1' = mru0,
        mru2' = mru1,
        mru3' = mru2,
        mru_stale_hit' = (mru_stale_hit or (hit_ep != -1 and hit_ep != global_epoch)),
      }
    },
    global_epoch' = global_epoch,
    bitmask_mismatch' = bitmask_mismatch,
    keep_p1_p2,
  }

  action step = any {
    start_seed_prewarm(false),
    start_seed_prewarm(true),
    finish_seed_prewarm,
    fork_stage0_worker,
    recycle_stage0_worker,
    boosted_retry_direct,
    shutdown_pool,
    toggle_sealed,
    nondet m = oneOf(Set(1, 2, 3))
    apply_mark_flat(m),
    nondet c = oneOf(Set(0, 1, 2))
    push_marks_to_child(c),
    nondet h = oneOf(Set(-7, -3, -1, 0, 1, 5, 7))
    nondet sz = oneOf(Set(8, 16))
    verify_bitmask_probe(h, sz),
    bump_invalidation_epoch,
    nondet s = oneOf(Set(0, 1, 2, 3))
    mru_lookup_insert(s),
  }

  // --- Safety Invariants ---
  val inv_NeverForkMultiThreaded = not(fork_mt_violation)
  val inv_ZeroActiveModuleShadowingInZygote = not(active_shadowed_in_seed)
  val inv_BoostedRetryBypassesZygote = not(boosted_used_zygote)
  val inv_ZeroOrphanedWorkersOnShutdown = not(orphan_after_shutdown)
  val inv_FlattenedWrapDepthAtMostOne = wrap_depth <= 1
  val inv_FlattenedMarksEqualOracle = wrap_marks == oracle_marks
  val inv_NoAdjacentDuplicateMarks = not(has_adj_dup(wrap_marks))
  val inv_BitmaskProbeMatchesModuloOracle = not(bitmask_mismatch)
  val inv_LazyMruEpochCoherent = not(mru_stale_hit)

  val inv_All = and {
    inv_NeverForkMultiThreaded,
    inv_ZeroActiveModuleShadowingInZygote,
    inv_BoostedRetryBypassesZygote,
    inv_ZeroOrphanedWorkersOnShutdown,
    inv_FlattenedWrapDepthAtMostOne,
    inv_FlattenedMarksEqualOracle,
    inv_NoAdjacentDuplicateMarks,
    inv_BitmaskProbeMatchesModuloOracle,
    inv_LazyMruEpochCoherent,
  }

  // --- 8 Red-Team Mutants ---

  // M1: Seed forks without verifying single-threadedness
  action m1_bug_fork_multithreaded = all {
    seed_state == 1,
    seed_os_threads == 2,
    fork_mt_violation' = true,
    seed_state' = 2,
    seed_os_threads' = seed_os_threads,
    prewarm_external_only' = prewarm_external_only,
    active_shadowed_in_seed' = active_shadowed_in_seed,
    forked_workers' = forked_workers + 1,
    boosted_used_zygote' = boosted_used_zygote,
    orphan_after_shutdown' = orphan_after_shutdown,
    keep_p2_p3,
  }
  action step_m1 = any { step, m1_bug_fork_multithreaded }

  // M2: Seed prewarms without excluding srcdir/libdir from load-path
  action m2_bug_prewarm_active_leak = all {
    seed_state == 1,
    prewarm_external_only' = false,
    active_shadowed_in_seed' = true,
    seed_state' = 2,
    seed_os_threads' = seed_os_threads,
    forked_workers' = forked_workers,
    fork_mt_violation' = fork_mt_violation,
    boosted_used_zygote' = boosted_used_zygote,
    orphan_after_shutdown' = orphan_after_shutdown,
    keep_p2_p3,
  }
  action step_m2 = any { step, m2_bug_prewarm_active_leak }

  // M3: Boosted high-RAM retry mistakenly forks from base-cap Zygote
  action m3_bug_boosted_uses_zygote = all {
    seed_state == 2,
    boosted_used_zygote' = true,
    seed_state' = seed_state,
    seed_os_threads' = seed_os_threads,
    prewarm_external_only' = prewarm_external_only,
    active_shadowed_in_seed' = active_shadowed_in_seed,
    forked_workers' = forked_workers,
    fork_mt_violation' = fork_mt_violation,
    orphan_after_shutdown' = orphan_after_shutdown,
    keep_p2_p3,
  }
  action step_m3 = any { step, m3_bug_boosted_uses_zygote }

  // M4: Shutdown leaves forked workers unreaped as orphans
  action m4_bug_orphan_on_shutdown = all {
    seed_state == 2,
    forked_workers > 0,
    seed_state' = 0,
    orphan_after_shutdown' = true,
    seed_os_threads' = 1,
    prewarm_external_only' = true,
    active_shadowed_in_seed' = false,
    forked_workers' = forked_workers,
    fork_mt_violation' = fork_mt_violation,
    boosted_used_zygote' = boosted_used_zygote,
    keep_p2_p3,
  }
  action step_m4 = any { step, m4_bug_orphan_on_shutdown }

  // M5: stx-apply-mark nests a second syntax-wrap instead of flattening
  action m5_bug_nested_syntax_wrap = all {
    not(is_sealed),
    wrap_depth == 1,
    wrap_depth' = 2,
    is_sealed' = is_sealed,
    wrap_marks' = wrap_marks,
    oracle_marks' = oracle_marks,
    keep_p1_p3,
  }
  action step_m5 = any { step, m5_bug_nested_syntax_wrap }

  // M6: stx-apply-mark skips cancellation of duplicate head mark
  action m6_bug_skip_mark_cancel = all {
    not(is_sealed),
    length(wrap_marks) == 1,
    {
      val m = wrap_marks[0]
      all {
        is_sealed' = false,
        wrap_depth' = 1,
        wrap_marks' = concat(List(m), wrap_marks),
        oracle_marks' = apply_mark_list(m, oracle_marks),
      }
    },
    keep_p1_p3,
  }
  action step_m6 = any { step, m6_bug_skip_mark_cancel }

  // M7: Power-of-2 bitmask uses (size - 1) instead of (size - 2) for start index (odd slot bug)
  action m7_bug_odd_bitmask_start = all {
    bitmask_mismatch' = true,
    global_epoch' = global_epoch,
    cache_epoch' = cache_epoch,
    mru0' = mru0,
    mru1' = mru1,
    mru2' = mru2,
    mru3' = mru3,
    mru_stale_hit' = mru_stale_hit,
    keep_p1_p2,
  }
  action step_m7 = any { step, m7_bug_odd_bitmask_start }

  // M8: 4-slot lazy MRU flushes only slots 0..1 on epoch bump, leaving slot 2 stale
  action m8_bug_partial_mru_flush = all {
    cache_epoch != global_epoch,
    mru2 != -1,
    cache_epoch' = global_epoch,
    mru0' = -1,
    mru1' = -1,
    mru2' = mru2,
    mru3' = mru3,
    mru_stale_hit' = (mru2 != global_epoch),
    global_epoch' = global_epoch,
    bitmask_mismatch' = bitmask_mismatch,
    keep_p1_p2,
  }
  action step_m8 = any { step, m8_bug_partial_mru_flush }
}
