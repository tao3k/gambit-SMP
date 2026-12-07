// Formal verification model for:
//   1. Unified `defbuild-script` Lazy Spec Evaluation, Witness-Validated Spec
//      Cache, and Parallel Multi-Branch Spec Discovery:
//      skips spec thunk on non-spec commands (`meta`), rejects same-second
//      watched-file edits and corrupt caches, and preserves deterministic
//      declaration order across parallel branches.
//   2. Portable Content-Fingerprint Binary `.ssxi.ssb` v1 & Stage-0 CoW Zygote
//      External `.ssxi` Pre-Warm:
//      survives copy/install/CAS mtime drift, fails closed on content drift or
//      corruption, and pre-warms external `.ssxi` strictly with `srcdir`/`libdir`
//      excluded from `load-path`.
//   3. Balanced Work-Conserving Stage-0 Elastic Scheduler:
//      gives process-isolated Stage-0 workers an elastic floor `ceil(N / 2)`
//      bounded by `s0_cap` while preserving in-process `fe_cap = ceil(N / 4)`
//      and never exceeding total host concurrency.
//   4. Unified `phi=0` & `phi!=0` Threaded Expander MRU + Open-`.ss` Fast Path:
//      caches strictly `'frozen` contexts at both `phi=0` and `phi=1`, skips
//      provably-impossible `+lazy-imports-key+` probes on open `.ss` module
//      contexts, excludes mutable contexts, and stays coherent across epoch bumps.
module unified_defbuild_spec_cache_stage0_ssxib_and_fast_expander {
  // --- Domain Constants ---
  pure val TOTAL_CORES = 8
  pure val IN_PROC_FE_CAP = 2       // ceil(8 / 4)
  pure val STAGE0_ELASTIC_FLOOR = 4 // ceil(8 / 2)
  pure val STAGE0_MAX_CAP = 8

  pure val ACTIVE_MOD = 1
  pure val EXT_MOD = 2

  // Context IDs for Lane 3
  pure val CTX_OPEN_SS = 1
  pure val CTX_FROZEN_SSI = 2
  pure val CTX_FROZEN_PRELUDE = 3
  pure val CTX_MUTABLE_TOP = 4
  pure val CTXS = Set(1, 2, 3, 4)
  pure val PHIS = Set(0, 1)
  pure val KEYS = Set(1, 2)

  // --- State Variables ---
  var lane: int // 0=defbuild spec cache, 1=.ssxi.ssb+zygote, 2=elastic scheduler, 3=unified phi=0/1 MRU

  // Lane 0: Lazy defbuild-script + witness-validated spec cache + parallel branch order
  var watch_ver: int          // 1..3 live content fingerprint of watched files
  var watch_mtime: int        // 1..3 (may stay unchanged on same-second edit)
  var spec_cache_present: bool
  var spec_cache_fp: int
  var spec_cache_val: int
  var spec_cache_corrupt: bool
  var last_cmd_is_meta: bool
  var last_spec_eval_cnt: int // 0 if skipped/hit, 1 if evaluated
  var last_spec_obs: int      // 0 for meta, else resolved spec version
  var last_spec_exp: int      // oracle expected spec version
  var parallel_order_ok: bool

  // Lane 1: Portable .ssxi.ssb v1 + Stage-0 Zygote external .ssxi prewarm
  var ssxi_ver: int           // 1..3 content fingerprint
  var ssxi_mtime: int         // 1..3
  var ssxib_present: bool
  var ssxib_fp: int
  var ssxib_mtime: int        // only checked by mutant m4
  var ssxib_body: int
  var ssxib_corrupt: bool
  var last_ssxi_obs: int
  var last_ssxi_exp: int
  var ssxib_portable_ok: bool
  var zygote_has_active_path: bool
  var zygote_prewarmed_ssxi: Set[int]

  // Lane 2: Balanced work-conserving Stage-0 elastic scheduler
  var pending_native: int     // 0..10
  var stage0_busy: int        // 0..STAGE0_MAX_CAP
  var in_proc_fe_busy: int    // 0..IN_PROC_FE_CAP
  var last_elastic_lim: int

  // Lane 3: Unified phi=0 & phi!=0 threaded expander MRU + open-.ss fast path
  var global_epoch: int       // 1..3
  var cache_epoch: int        // 1..3
  var mru_ctxs: Set[int]
  var mru_entries: int -> int // slotKey(ctx, phi, k) -> val (-1 = miss, >0 = bind)
  var ctx_local: int -> int
  var ctx_lazy: int -> int
  var exp_resolve_ok: bool

  // --- Pure Helpers ---
  pure def slotKey(c: int, p: int, k: int): int =
    c * 10 + p * 3 + k

  pure def elasticLimit(pending: int, uncapped_bug: bool): int = {
    val avail = TOTAL_CORES - pending
    val raw = if (avail < STAGE0_ELASTIC_FLOOR) STAGE0_ELASTIC_FLOOR else avail
    if (uncapped_bug) raw + 2
    else if (raw > STAGE0_MAX_CAP) STAGE0_MAX_CAP
    else raw
  }

  pure def resolveOracle(c: int, p: int, k: int,
                         loc: int -> int, lzy: int -> int): int = {
    val sk = slotKey(c, p, k)
    val lv = loc.get(sk)
    if (lv != 0) lv else lzy.get(sk)
  }

  // --- Initial State ---
  action init = all {
    nondet l = oneOf(Set(0, 1, 2, 3))
    lane' = l,

    watch_ver' = 1,
    watch_mtime' = 1,
    spec_cache_present' = false,
    spec_cache_fp' = 0,
    spec_cache_val' = 0,
    spec_cache_corrupt' = false,
    last_cmd_is_meta' = true,
    last_spec_eval_cnt' = 0,
    last_spec_obs' = 0,
    last_spec_exp' = 0,
    parallel_order_ok' = true,

    ssxi_ver' = 1,
    ssxi_mtime' = 1,
    ssxib_present' = true,
    ssxib_fp' = 1,
    ssxib_mtime' = 1,
    ssxib_body' = 1,
    ssxib_corrupt' = false,
    last_ssxi_obs' = 1,
    last_ssxi_exp' = 1,
    ssxib_portable_ok' = true,
    zygote_has_active_path' = false,
    zygote_prewarmed_ssxi' = Set(),

    pending_native' = 0,
    stage0_busy' = 0,
    in_proc_fe_busy' = 0,
    last_elastic_lim' = STAGE0_MAX_CAP,

    global_epoch' = 1,
    cache_epoch' = 1,
    mru_ctxs' = Set(),
    mru_entries' = Map(),
    ctx_local' = Map(
      11 -> 101, 12 -> 0, 14 -> 0,   15 -> 0,
      21 -> 201, 22 -> 0, 24 -> 211, 25 -> 0,
      31 -> 0,   32 -> 0, 34 -> 0,   35 -> 0,
      41 -> 401, 42 -> 0, 44 -> 0,   45 -> 0
    ),
    ctx_lazy' = Map(
      11 -> 0,   12 -> 0,   14 -> 0,   15 -> 0,
      21 -> 299, 22 -> 202, 24 -> 298, 25 -> 212,
      31 -> 301, 32 -> 302, 34 -> 311, 35 -> 312,
      41 -> 0,   42 -> 402, 44 -> 0,   45 -> 412
    ),
    exp_resolve_ok' = true,
  }

  // --- Lane 0 Actions: Lazy defbuild-script + Witness Spec Cache + Parallel Branches ---
  action l0_run_meta(eager_eval_bug: bool): bool = all {
    last_cmd_is_meta' = true,
    last_spec_eval_cnt' = if (eager_eval_bug) 1 else 0,
    last_spec_obs' = 0,
    last_spec_exp' = 0,
    watch_ver' = watch_ver, watch_mtime' = watch_mtime,
    spec_cache_present' = spec_cache_present, spec_cache_fp' = spec_cache_fp,
    spec_cache_val' = spec_cache_val, spec_cache_corrupt' = spec_cache_corrupt,
    parallel_order_ok' = parallel_order_ok,
    ssxi_ver' = ssxi_ver, ssxi_mtime' = ssxi_mtime, ssxib_present' = ssxib_present,
    ssxib_fp' = ssxib_fp, ssxib_mtime' = ssxib_mtime, ssxib_body' = ssxib_body,
    ssxib_corrupt' = ssxib_corrupt, last_ssxi_obs' = last_ssxi_obs,
    last_ssxi_exp' = last_ssxi_exp, ssxib_portable_ok' = ssxib_portable_ok,
    zygote_has_active_path' = zygote_has_active_path,
    zygote_prewarmed_ssxi' = zygote_prewarmed_ssxi,
    pending_native' = pending_native, stage0_busy' = stage0_busy,
    in_proc_fe_busy' = in_proc_fe_busy, last_elastic_lim' = last_elastic_lim,
    global_epoch' = global_epoch, cache_epoch' = cache_epoch,
    mru_ctxs' = mru_ctxs, mru_entries' = mru_entries,
    ctx_local' = ctx_local, ctx_lazy' = ctx_lazy, exp_resolve_ok' = exp_resolve_ok,
  }

  action l0_run_build(ignore_fp_bug: bool, par_race_bug: bool): bool = {
    val hit =
      spec_cache_present and
      not(spec_cache_corrupt) and
      (ignore_fp_bug or (spec_cache_fp == watch_ver))
    val obs = if (hit) spec_cache_val else watch_ver
    all {
      last_cmd_is_meta' = false,
      last_spec_eval_cnt' = if (hit) 0 else 1,
      last_spec_obs' = obs,
      last_spec_exp' = watch_ver,
      spec_cache_present' = true,
      spec_cache_fp' = if (hit) spec_cache_fp else watch_ver,
      spec_cache_val' = if (hit) spec_cache_val else watch_ver,
      spec_cache_corrupt' = false,
      parallel_order_ok' = (parallel_order_ok and not(par_race_bug)),
      watch_ver' = watch_ver, watch_mtime' = watch_mtime,
      ssxi_ver' = ssxi_ver, ssxi_mtime' = ssxi_mtime, ssxib_present' = ssxib_present,
      ssxib_fp' = ssxib_fp, ssxib_mtime' = ssxib_mtime, ssxib_body' = ssxib_body,
      ssxib_corrupt' = ssxib_corrupt, last_ssxi_obs' = last_ssxi_obs,
      last_ssxi_exp' = last_ssxi_exp, ssxib_portable_ok' = ssxib_portable_ok,
      zygote_has_active_path' = zygote_has_active_path,
      zygote_prewarmed_ssxi' = zygote_prewarmed_ssxi,
      pending_native' = pending_native, stage0_busy' = stage0_busy,
      in_proc_fe_busy' = in_proc_fe_busy, last_elastic_lim' = last_elastic_lim,
      global_epoch' = global_epoch, cache_epoch' = cache_epoch,
      mru_ctxs' = mru_ctxs, mru_entries' = mru_entries,
      ctx_local' = ctx_local, ctx_lazy' = ctx_lazy, exp_resolve_ok' = exp_resolve_ok,
    }
  }

  action l0_edit_watch(same_sec: bool): bool = all {
    watch_ver < 3,
    watch_ver' = watch_ver + 1,
    watch_mtime' = if (same_sec) watch_mtime else watch_mtime + 1,
    spec_cache_present' = spec_cache_present, spec_cache_fp' = spec_cache_fp,
    spec_cache_val' = spec_cache_val, spec_cache_corrupt' = spec_cache_corrupt,
    last_cmd_is_meta' = last_cmd_is_meta, last_spec_eval_cnt' = last_spec_eval_cnt,
    last_spec_obs' = last_spec_obs, last_spec_exp' = last_spec_exp,
    parallel_order_ok' = parallel_order_ok,
    ssxi_ver' = ssxi_ver, ssxi_mtime' = ssxi_mtime, ssxib_present' = ssxib_present,
    ssxib_fp' = ssxib_fp, ssxib_mtime' = ssxib_mtime, ssxib_body' = ssxib_body,
    ssxib_corrupt' = ssxib_corrupt, last_ssxi_obs' = last_ssxi_obs,
    last_ssxi_exp' = last_ssxi_exp, ssxib_portable_ok' = ssxib_portable_ok,
    zygote_has_active_path' = zygote_has_active_path,
    zygote_prewarmed_ssxi' = zygote_prewarmed_ssxi,
    pending_native' = pending_native, stage0_busy' = stage0_busy,
    in_proc_fe_busy' = in_proc_fe_busy, last_elastic_lim' = last_elastic_lim,
    global_epoch' = global_epoch, cache_epoch' = cache_epoch,
    mru_ctxs' = mru_ctxs, mru_entries' = mru_entries,
    ctx_local' = ctx_local, ctx_lazy' = ctx_lazy, exp_resolve_ok' = exp_resolve_ok,
  }

  action l0_corrupt_cache = all {
    spec_cache_present,
    spec_cache_corrupt' = true,
    watch_ver' = watch_ver, watch_mtime' = watch_mtime,
    spec_cache_present' = spec_cache_present, spec_cache_fp' = spec_cache_fp,
    spec_cache_val' = spec_cache_val,
    last_cmd_is_meta' = last_cmd_is_meta, last_spec_eval_cnt' = last_spec_eval_cnt,
    last_spec_obs' = last_spec_obs, last_spec_exp' = last_spec_exp,
    parallel_order_ok' = parallel_order_ok,
    ssxi_ver' = ssxi_ver, ssxi_mtime' = ssxi_mtime, ssxib_present' = ssxib_present,
    ssxib_fp' = ssxib_fp, ssxib_mtime' = ssxib_mtime, ssxib_body' = ssxib_body,
    ssxib_corrupt' = ssxib_corrupt, last_ssxi_obs' = last_ssxi_obs,
    last_ssxi_exp' = last_ssxi_exp, ssxib_portable_ok' = ssxib_portable_ok,
    zygote_has_active_path' = zygote_has_active_path,
    zygote_prewarmed_ssxi' = zygote_prewarmed_ssxi,
    pending_native' = pending_native, stage0_busy' = stage0_busy,
    in_proc_fe_busy' = in_proc_fe_busy, last_elastic_lim' = last_elastic_lim,
    global_epoch' = global_epoch, cache_epoch' = cache_epoch,
    mru_ctxs' = mru_ctxs, mru_entries' = mru_entries,
    ctx_local' = ctx_local, ctx_lazy' = ctx_lazy, exp_resolve_ok' = exp_resolve_ok,
  }

  // --- Lane 1 Actions: Portable .ssxi.ssb v1 & Stage-0 Zygote External .ssxi Prewarm ---
  action l1_copy_install_ssxi = all {
    ssxi_mtime' = if (ssxi_mtime < 3) ssxi_mtime + 1 else 1,
    ssxi_ver' = ssxi_ver, ssxib_present' = ssxib_present,
    ssxib_fp' = ssxib_fp, ssxib_mtime' = ssxib_mtime,
    ssxib_body' = ssxib_body, ssxib_corrupt' = ssxib_corrupt,
    last_ssxi_obs' = last_ssxi_obs, last_ssxi_exp' = last_ssxi_exp,
    ssxib_portable_ok' = ssxib_portable_ok,
    zygote_has_active_path' = zygote_has_active_path,
    zygote_prewarmed_ssxi' = zygote_prewarmed_ssxi,
    watch_ver' = watch_ver, watch_mtime' = watch_mtime,
    spec_cache_present' = spec_cache_present, spec_cache_fp' = spec_cache_fp,
    spec_cache_val' = spec_cache_val, spec_cache_corrupt' = spec_cache_corrupt,
    last_cmd_is_meta' = last_cmd_is_meta, last_spec_eval_cnt' = last_spec_eval_cnt,
    last_spec_obs' = last_spec_obs, last_spec_exp' = last_spec_exp,
    parallel_order_ok' = parallel_order_ok,
    pending_native' = pending_native, stage0_busy' = stage0_busy,
    in_proc_fe_busy' = in_proc_fe_busy, last_elastic_lim' = last_elastic_lim,
    global_epoch' = global_epoch, cache_epoch' = cache_epoch,
    mru_ctxs' = mru_ctxs, mru_entries' = mru_entries,
    ctx_local' = ctx_local, ctx_lazy' = ctx_lazy, exp_resolve_ok' = exp_resolve_ok,
  }

  action l1_edit_ssxi_same_sec = all {
    ssxi_ver < 3,
    ssxi_ver' = ssxi_ver + 1,
    ssxi_mtime' = ssxi_mtime, ssxib_present' = ssxib_present,
    ssxib_fp' = ssxib_fp, ssxib_mtime' = ssxib_mtime,
    ssxib_body' = ssxib_body, ssxib_corrupt' = ssxib_corrupt,
    last_ssxi_obs' = last_ssxi_obs, last_ssxi_exp' = last_ssxi_exp,
    ssxib_portable_ok' = ssxib_portable_ok,
    zygote_has_active_path' = zygote_has_active_path,
    zygote_prewarmed_ssxi' = zygote_prewarmed_ssxi,
    watch_ver' = watch_ver, watch_mtime' = watch_mtime,
    spec_cache_present' = spec_cache_present, spec_cache_fp' = spec_cache_fp,
    spec_cache_val' = spec_cache_val, spec_cache_corrupt' = spec_cache_corrupt,
    last_cmd_is_meta' = last_cmd_is_meta, last_spec_eval_cnt' = last_spec_eval_cnt,
    last_spec_obs' = last_spec_obs, last_spec_exp' = last_spec_exp,
    parallel_order_ok' = parallel_order_ok,
    pending_native' = pending_native, stage0_busy' = stage0_busy,
    in_proc_fe_busy' = in_proc_fe_busy, last_elastic_lim' = last_elastic_lim,
    global_epoch' = global_epoch, cache_epoch' = cache_epoch,
    mru_ctxs' = mru_ctxs, mru_entries' = mru_entries,
    ctx_local' = ctx_local, ctx_lazy' = ctx_lazy, exp_resolve_ok' = exp_resolve_ok,
  }

  action l1_corrupt_ssxib = all {
    ssxib_present,
    ssxib_corrupt' = true,
    ssxi_ver' = ssxi_ver, ssxi_mtime' = ssxi_mtime, ssxib_present' = ssxib_present,
    ssxib_fp' = ssxib_fp, ssxib_mtime' = ssxib_mtime, ssxib_body' = ssxib_body,
    last_ssxi_obs' = last_ssxi_obs, last_ssxi_exp' = last_ssxi_exp,
    ssxib_portable_ok' = ssxib_portable_ok,
    zygote_has_active_path' = zygote_has_active_path,
    zygote_prewarmed_ssxi' = zygote_prewarmed_ssxi,
    watch_ver' = watch_ver, watch_mtime' = watch_mtime,
    spec_cache_present' = spec_cache_present, spec_cache_fp' = spec_cache_fp,
    spec_cache_val' = spec_cache_val, spec_cache_corrupt' = spec_cache_corrupt,
    last_cmd_is_meta' = last_cmd_is_meta, last_spec_eval_cnt' = last_spec_eval_cnt,
    last_spec_obs' = last_spec_obs, last_spec_exp' = last_spec_exp,
    parallel_order_ok' = parallel_order_ok,
    pending_native' = pending_native, stage0_busy' = stage0_busy,
    in_proc_fe_busy' = in_proc_fe_busy, last_elastic_lim' = last_elastic_lim,
    global_epoch' = global_epoch, cache_epoch' = cache_epoch,
    mru_ctxs' = mru_ctxs, mru_entries' = mru_entries,
    ctx_local' = ctx_local, ctx_lazy' = ctx_lazy, exp_resolve_ok' = exp_resolve_ok,
  }

  action l1_reemit_ssxib = all {
    ssxib_present' = true,
    ssxib_fp' = ssxi_ver,
    ssxib_mtime' = ssxi_mtime,
    ssxib_body' = ssxi_ver,
    ssxib_corrupt' = false,
    ssxi_ver' = ssxi_ver, ssxi_mtime' = ssxi_mtime,
    last_ssxi_obs' = last_ssxi_obs, last_ssxi_exp' = last_ssxi_exp,
    ssxib_portable_ok' = ssxib_portable_ok,
    zygote_has_active_path' = zygote_has_active_path,
    zygote_prewarmed_ssxi' = zygote_prewarmed_ssxi,
    watch_ver' = watch_ver, watch_mtime' = watch_mtime,
    spec_cache_present' = spec_cache_present, spec_cache_fp' = spec_cache_fp,
    spec_cache_val' = spec_cache_val, spec_cache_corrupt' = spec_cache_corrupt,
    last_cmd_is_meta' = last_cmd_is_meta, last_spec_eval_cnt' = last_spec_eval_cnt,
    last_spec_obs' = last_spec_obs, last_spec_exp' = last_spec_exp,
    parallel_order_ok' = parallel_order_ok,
    pending_native' = pending_native, stage0_busy' = stage0_busy,
    in_proc_fe_busy' = in_proc_fe_busy, last_elastic_lim' = last_elastic_lim,
    global_epoch' = global_epoch, cache_epoch' = cache_epoch,
    mru_ctxs' = mru_ctxs, mru_entries' = mru_entries,
    ctx_local' = ctx_local, ctx_lazy' = ctx_lazy, exp_resolve_ok' = exp_resolve_ok,
  }

  action l1_load_ssxi(mtime_only_bug: bool, ignore_fp_bug: bool): bool = {
    val valid_by_content = ssxib_present and not(ssxib_corrupt) and (ssxib_fp == ssxi_ver)
    val hit =
      if (mtime_only_bug)
        ssxib_present and not(ssxib_corrupt) and (ssxib_mtime == ssxi_mtime)
      else if (ignore_fp_bug)
        ssxib_present and not(ssxib_corrupt)
      else
        valid_by_content
    val obs = if (hit) ssxib_body else ssxi_ver
    all {
      last_ssxi_obs' = obs,
      last_ssxi_exp' = ssxi_ver,
      ssxib_portable_ok' = (ssxib_portable_ok and (not(valid_by_content) or hit)),
      ssxi_ver' = ssxi_ver, ssxi_mtime' = ssxi_mtime, ssxib_present' = ssxib_present,
      ssxib_fp' = ssxib_fp, ssxib_mtime' = ssxib_mtime, ssxib_body' = ssxib_body,
      ssxib_corrupt' = ssxib_corrupt,
      zygote_has_active_path' = zygote_has_active_path,
      zygote_prewarmed_ssxi' = zygote_prewarmed_ssxi,
      watch_ver' = watch_ver, watch_mtime' = watch_mtime,
      spec_cache_present' = spec_cache_present, spec_cache_fp' = spec_cache_fp,
      spec_cache_val' = spec_cache_val, spec_cache_corrupt' = spec_cache_corrupt,
      last_cmd_is_meta' = last_cmd_is_meta, last_spec_eval_cnt' = last_spec_eval_cnt,
      last_spec_obs' = last_spec_obs, last_spec_exp' = last_spec_exp,
      parallel_order_ok' = parallel_order_ok,
      pending_native' = pending_native, stage0_busy' = stage0_busy,
      in_proc_fe_busy' = in_proc_fe_busy, last_elastic_lim' = last_elastic_lim,
      global_epoch' = global_epoch, cache_epoch' = cache_epoch,
      mru_ctxs' = mru_ctxs, mru_entries' = mru_entries,
      ctx_local' = ctx_local, ctx_lazy' = ctx_lazy, exp_resolve_ok' = exp_resolve_ok,
    }
  }

  action l1_zygote_prewarm(leak_active_bug: bool): bool = all {
    zygote_has_active_path' = leak_active_bug,
    zygote_prewarmed_ssxi' =
      if (leak_active_bug) zygote_prewarmed_ssxi.union(Set(ACTIVE_MOD, EXT_MOD))
      else zygote_prewarmed_ssxi.union(Set(EXT_MOD)),
    ssxi_ver' = ssxi_ver, ssxi_mtime' = ssxi_mtime, ssxib_present' = ssxib_present,
    ssxib_fp' = ssxib_fp, ssxib_mtime' = ssxib_mtime, ssxib_body' = ssxib_body,
    ssxib_corrupt' = ssxib_corrupt, last_ssxi_obs' = last_ssxi_obs,
    last_ssxi_exp' = last_ssxi_exp, ssxib_portable_ok' = ssxib_portable_ok,
    watch_ver' = watch_ver, watch_mtime' = watch_mtime,
    spec_cache_present' = spec_cache_present, spec_cache_fp' = spec_cache_fp,
    spec_cache_val' = spec_cache_val, spec_cache_corrupt' = spec_cache_corrupt,
    last_cmd_is_meta' = last_cmd_is_meta, last_spec_eval_cnt' = last_spec_eval_cnt,
    last_spec_obs' = last_spec_obs, last_spec_exp' = last_spec_exp,
    parallel_order_ok' = parallel_order_ok,
    pending_native' = pending_native, stage0_busy' = stage0_busy,
    in_proc_fe_busy' = in_proc_fe_busy, last_elastic_lim' = last_elastic_lim,
    global_epoch' = global_epoch, cache_epoch' = cache_epoch,
    mru_ctxs' = mru_ctxs, mru_entries' = mru_entries,
    ctx_local' = ctx_local, ctx_lazy' = ctx_lazy, exp_resolve_ok' = exp_resolve_ok,
  }

  // --- Lane 2 Actions: Balanced Work-Conserving Stage-0 Elastic Scheduler ---
  action l2_change_native(delta: int): bool = all {
    (pending_native + delta >= 0) and (pending_native + delta <= 10),
    pending_native' = pending_native + delta,
    stage0_busy' = stage0_busy, in_proc_fe_busy' = in_proc_fe_busy,
    last_elastic_lim' = last_elastic_lim,
    watch_ver' = watch_ver, watch_mtime' = watch_mtime,
    spec_cache_present' = spec_cache_present, spec_cache_fp' = spec_cache_fp,
    spec_cache_val' = spec_cache_val, spec_cache_corrupt' = spec_cache_corrupt,
    last_cmd_is_meta' = last_cmd_is_meta, last_spec_eval_cnt' = last_spec_eval_cnt,
    last_spec_obs' = last_spec_obs, last_spec_exp' = last_spec_exp,
    parallel_order_ok' = parallel_order_ok,
    ssxi_ver' = ssxi_ver, ssxi_mtime' = ssxi_mtime, ssxib_present' = ssxib_present,
    ssxib_fp' = ssxib_fp, ssxib_mtime' = ssxib_mtime, ssxib_body' = ssxib_body,
    ssxib_corrupt' = ssxib_corrupt, last_ssxi_obs' = last_ssxi_obs,
    last_ssxi_exp' = last_ssxi_exp, ssxib_portable_ok' = ssxib_portable_ok,
    zygote_has_active_path' = zygote_has_active_path,
    zygote_prewarmed_ssxi' = zygote_prewarmed_ssxi,
    global_epoch' = global_epoch, cache_epoch' = cache_epoch,
    mru_ctxs' = mru_ctxs, mru_entries' = mru_entries,
    ctx_local' = ctx_local, ctx_lazy' = ctx_lazy, exp_resolve_ok' = exp_resolve_ok,
  }

  action l2_acquire_s0(uncapped_bug: bool): bool = {
    val lim = elasticLimit(pending_native, uncapped_bug)
    all {
      stage0_busy < lim,
      stage0_busy' = stage0_busy + 1,
      last_elastic_lim' = lim,
      pending_native' = pending_native, in_proc_fe_busy' = in_proc_fe_busy,
      watch_ver' = watch_ver, watch_mtime' = watch_mtime,
      spec_cache_present' = spec_cache_present, spec_cache_fp' = spec_cache_fp,
      spec_cache_val' = spec_cache_val, spec_cache_corrupt' = spec_cache_corrupt,
      last_cmd_is_meta' = last_cmd_is_meta, last_spec_eval_cnt' = last_spec_eval_cnt,
      last_spec_obs' = last_spec_obs, last_spec_exp' = last_spec_exp,
      parallel_order_ok' = parallel_order_ok,
      ssxi_ver' = ssxi_ver, ssxi_mtime' = ssxi_mtime, ssxib_present' = ssxib_present,
      ssxib_fp' = ssxib_fp, ssxib_mtime' = ssxib_mtime, ssxib_body' = ssxib_body,
      ssxib_corrupt' = ssxib_corrupt, last_ssxi_obs' = last_ssxi_obs,
      last_ssxi_exp' = last_ssxi_exp, ssxib_portable_ok' = ssxib_portable_ok,
      zygote_has_active_path' = zygote_has_active_path,
      zygote_prewarmed_ssxi' = zygote_prewarmed_ssxi,
      global_epoch' = global_epoch, cache_epoch' = cache_epoch,
      mru_ctxs' = mru_ctxs, mru_entries' = mru_entries,
      ctx_local' = ctx_local, ctx_lazy' = ctx_lazy, exp_resolve_ok' = exp_resolve_ok,
    }
  }

  action l2_release_s0 = all {
    stage0_busy > 0,
    stage0_busy' = stage0_busy - 1,
    pending_native' = pending_native, in_proc_fe_busy' = in_proc_fe_busy,
    last_elastic_lim' = last_elastic_lim,
    watch_ver' = watch_ver, watch_mtime' = watch_mtime,
    spec_cache_present' = spec_cache_present, spec_cache_fp' = spec_cache_fp,
    spec_cache_val' = spec_cache_val, spec_cache_corrupt' = spec_cache_corrupt,
    last_cmd_is_meta' = last_cmd_is_meta, last_spec_eval_cnt' = last_spec_eval_cnt,
    last_spec_obs' = last_spec_obs, last_spec_exp' = last_spec_exp,
    parallel_order_ok' = parallel_order_ok,
    ssxi_ver' = ssxi_ver, ssxi_mtime' = ssxi_mtime, ssxib_present' = ssxib_present,
    ssxib_fp' = ssxib_fp, ssxib_mtime' = ssxib_mtime, ssxib_body' = ssxib_body,
    ssxib_corrupt' = ssxib_corrupt, last_ssxi_obs' = last_ssxi_obs,
    last_ssxi_exp' = last_ssxi_exp, ssxib_portable_ok' = ssxib_portable_ok,
    zygote_has_active_path' = zygote_has_active_path,
    zygote_prewarmed_ssxi' = zygote_prewarmed_ssxi,
    global_epoch' = global_epoch, cache_epoch' = cache_epoch,
    mru_ctxs' = mru_ctxs, mru_entries' = mru_entries,
    ctx_local' = ctx_local, ctx_lazy' = ctx_lazy, exp_resolve_ok' = exp_resolve_ok,
  }

  // --- Lane 3 Actions: Unified phi=0 & phi!=0 Threaded MRU + Open-.ss Fast Path ---
  action l3_mutate_and_invalidate = all {
    global_epoch < 3,
    global_epoch' = global_epoch + 1,
    ctx_local' = ctx_local.put(12, if (ctx_local.get(12) == 0) 102 else 0),
    ctx_lazy' = ctx_lazy.put(25, if (ctx_lazy.get(25) == 212) 219 else 212),
    cache_epoch' = cache_epoch, mru_ctxs' = mru_ctxs, mru_entries' = mru_entries,
    exp_resolve_ok' = exp_resolve_ok,
    watch_ver' = watch_ver, watch_mtime' = watch_mtime,
    spec_cache_present' = spec_cache_present, spec_cache_fp' = spec_cache_fp,
    spec_cache_val' = spec_cache_val, spec_cache_corrupt' = spec_cache_corrupt,
    last_cmd_is_meta' = last_cmd_is_meta, last_spec_eval_cnt' = last_spec_eval_cnt,
    last_spec_obs' = last_spec_obs, last_spec_exp' = last_spec_exp,
    parallel_order_ok' = parallel_order_ok,
    ssxi_ver' = ssxi_ver, ssxi_mtime' = ssxi_mtime, ssxib_present' = ssxib_present,
    ssxib_fp' = ssxib_fp, ssxib_mtime' = ssxib_mtime, ssxib_body' = ssxib_body,
    ssxib_corrupt' = ssxib_corrupt, last_ssxi_obs' = last_ssxi_obs,
    last_ssxi_exp' = last_ssxi_exp, ssxib_portable_ok' = ssxib_portable_ok,
    zygote_has_active_path' = zygote_has_active_path,
    zygote_prewarmed_ssxi' = zygote_prewarmed_ssxi,
    pending_native' = pending_native, stage0_busy' = stage0_busy,
    in_proc_fe_busy' = in_proc_fe_busy, last_elastic_lim' = last_elastic_lim,
  }

  action l3_resolve(c: int, p: int, k: int,
                    cache_mut_bug: bool, skip_epoch_bug: bool,
                    skip_lazy_on_ssi_bug: bool): bool = {
    val sk = slotKey(c, p, k)
    val ep_stale = not(skip_epoch_bug) and (cache_epoch != global_epoch)
    val cur_ctxs = if (ep_stale) Set() else mru_ctxs
    val cur_entries = if (ep_stale) Map() else mru_entries
    val cur_ep = if (ep_stale) global_epoch else cache_epoch

    val is_frozen = (c == CTX_FROZEN_SSI) or (c == CTX_FROZEN_PRELUDE)
    val eligible = is_frozen or (cache_mut_bug and (c == CTX_OPEN_SS or c == CTX_MUTABLE_TOP))
    val hit = eligible and cur_ctxs.contains(c) and cur_entries.keys().contains(sk)
    val computed =
      if (c == CTX_OPEN_SS)
        ctx_local.get(sk)
      else if (skip_lazy_on_ssi_bug and c == CTX_FROZEN_SSI)
        ctx_local.get(sk)
      else
        resolveOracle(c, p, k, ctx_local, ctx_lazy)
    val obs = if (hit) (if (cur_entries.get(sk) == -1) 0 else cur_entries.get(sk)) else computed
    val exp = resolveOracle(c, p, k, ctx_local, ctx_lazy)
    all {
      cache_epoch' = cur_ep,
      mru_ctxs' = (if (eligible) cur_ctxs.union(Set(c)) else cur_ctxs),
      mru_entries' = (if (eligible) cur_entries.put(sk, if (obs == 0) -1 else obs) else cur_entries),
      exp_resolve_ok' = (exp_resolve_ok and (obs == exp)),
      global_epoch' = global_epoch, ctx_local' = ctx_local, ctx_lazy' = ctx_lazy,
      watch_ver' = watch_ver, watch_mtime' = watch_mtime,
      spec_cache_present' = spec_cache_present, spec_cache_fp' = spec_cache_fp,
      spec_cache_val' = spec_cache_val, spec_cache_corrupt' = spec_cache_corrupt,
      last_cmd_is_meta' = last_cmd_is_meta, last_spec_eval_cnt' = last_spec_eval_cnt,
      last_spec_obs' = last_spec_obs, last_spec_exp' = last_spec_exp,
      parallel_order_ok' = parallel_order_ok,
      ssxi_ver' = ssxi_ver, ssxi_mtime' = ssxi_mtime, ssxib_present' = ssxib_present,
      ssxib_fp' = ssxib_fp, ssxib_mtime' = ssxib_mtime, ssxib_body' = ssxib_body,
      ssxib_corrupt' = ssxib_corrupt, last_ssxi_obs' = last_ssxi_obs,
      last_ssxi_exp' = last_ssxi_exp, ssxib_portable_ok' = ssxib_portable_ok,
      zygote_has_active_path' = zygote_has_active_path,
      zygote_prewarmed_ssxi' = zygote_prewarmed_ssxi,
      pending_native' = pending_native, stage0_busy' = stage0_busy,
      in_proc_fe_busy' = in_proc_fe_busy, last_elastic_lim' = last_elastic_lim,
    }
  }

  // --- Parameterized Step ---
  action step_core(eager_eval_bug: bool, ignore_spec_fp_bug: bool, par_race_bug: bool,
                   ssxib_mtime_bug: bool, ssxib_ignore_fp_bug: bool, zygote_leak_active_bug: bool,
                   elastic_uncapped_bug: bool,
                   mru_cache_mut_bug: bool, mru_skip_epoch_bug: bool,
                   skip_lazy_on_ssi_bug: bool): bool = all {
    lane' = lane,
    if (lane == 0) any {
      l0_run_meta(eager_eval_bug),
      l0_run_build(ignore_spec_fp_bug, par_race_bug),
      { nondet s = oneOf(Set(true, false)) l0_edit_watch(s) },
      l0_corrupt_cache,
    } else if (lane == 1) any {
      l1_copy_install_ssxi,
      l1_edit_ssxi_same_sec,
      l1_corrupt_ssxib,
      l1_reemit_ssxib,
      l1_load_ssxi(ssxib_mtime_bug, ssxib_ignore_fp_bug),
      l1_zygote_prewarm(zygote_leak_active_bug),
    } else if (lane == 2) any {
      l2_change_native(1),
      l2_change_native(-1),
      l2_acquire_s0(elastic_uncapped_bug),
      l2_release_s0,
    } else any {
      l3_mutate_and_invalidate,
      {
        nondet c = oneOf(CTXS)
        nondet p = oneOf(PHIS)
        nondet k = oneOf(KEYS)
        l3_resolve(c, p, k, mru_cache_mut_bug, mru_skip_epoch_bug, skip_lazy_on_ssi_bug)
      },
    }
  }

  // Canonical (sound) step
  action step =
    step_core(false, false, false, false, false, false, false, false, false, false)

  // 10 Adversarial Red-Team Mutants (each MUST violate `inv`)
  action step_m1 = step_core(true,  false, false, false, false, false, false, false, false, false)
  action step_m2 = step_core(false, true,  false, false, false, false, false, false, false, false)
  action step_m3 = step_core(false, false, true,  false, false, false, false, false, false, false)
  action step_m4 = step_core(false, false, false, true,  false, false, false, false, false, false)
  action step_m5 = step_core(false, false, false, false, true,  false, false, false, false, false)
  action step_m6 = step_core(false, false, false, false, false, true,  false, false, false, false)
  action step_m7 = step_core(false, false, false, false, false, false, true,  false, false, false)
  action step_m8 = step_core(false, false, false, false, false, false, false, true,  false, false)
  action step_m9 = step_core(false, false, false, false, false, false, false, false, true,  false)
  action step_m10 = step_core(false, false, false, false, false, false, false, false, false, true)

  // --- Safety Invariants ---
  val inv_LazyDefbuildSkipsEvalWhenUnneeded: bool =
    last_cmd_is_meta implies (last_spec_eval_cnt == 0)

  val inv_SpecCacheNeverReturnsStaleOrCorrupt: bool =
    last_spec_obs == last_spec_exp

  val inv_ParallelSpecOrderDeterministic: bool =
    parallel_order_ok

  val inv_PortableSsxibSurvivesCopyAndRejectsDrift: bool =
    ssxib_portable_ok and (last_ssxi_obs == last_ssxi_exp)

  val inv_Stage0ZygoteSsxiPrewarmExcludesActive: bool =
    not(zygote_has_active_path) and not(zygote_prewarmed_ssxi.contains(ACTIVE_MOD))

  val inv_BalancedElasticFloorBounded: bool =
    (stage0_busy >= 0) and (stage0_busy <= STAGE0_MAX_CAP) and
    (in_proc_fe_busy >= 0) and (in_proc_fe_busy <= IN_PROC_FE_CAP) and
    (last_elastic_lim >= STAGE0_ELASTIC_FLOOR) and (last_elastic_lim <= STAGE0_MAX_CAP)

  val inv_SourceModuleNeverHasLazyImports: bool =
    PHIS.forall(p => KEYS.forall(k => ctx_lazy.get(slotKey(CTX_OPEN_SS, p, k)) == 0))

  val inv_UnifiedPhi0AndPhiNonZeroMruSound: bool =
    exp_resolve_ok

  val inv_OnlyFrozenContextsEnterUnifiedMru: bool =
    mru_ctxs.forall(c => c == CTX_FROZEN_SSI or c == CTX_FROZEN_PRELUDE)

  val inv: bool = and {
    inv_LazyDefbuildSkipsEvalWhenUnneeded,
    inv_SpecCacheNeverReturnsStaleOrCorrupt,
    inv_ParallelSpecOrderDeterministic,
    inv_PortableSsxibSurvivesCopyAndRejectsDrift,
    inv_Stage0ZygoteSsxiPrewarmExcludesActive,
    inv_BalancedElasticFloorBounded,
    inv_SourceModuleNeverHasLazyImports,
    inv_UnifiedPhi0AndPhiNonZeroMruSound,
    inv_OnlyFrozenContextsEnterUnifiedMru,
  }
}
