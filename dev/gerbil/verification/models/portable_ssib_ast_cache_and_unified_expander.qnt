// Formal verification model for:
//   1. Portable Content-Fingerprint Binary `.ssib` v2 (`gerbil-ssib-v2`):
//      survives `install.sh` copy / CAS restore / APFS CoW inode changes while
//      failing closed on same-second edits and corrupt snapshots.
//   2. Stat-Validated Bounded AST Cache (`read-syntax-from-file`):
//      respects mtime stability window, custom-readtable bypass, bounded memory,
//      and exact live-source oracle equivalence.
//   3. Unified Frozen-Context Expander MRU + Direct Symbolic-Table Probe:
//      caches strictly immutable `'frozen` contexts (local shadows lazy),
//      excludes mutable contexts, and clears coherently on invalidation epoch bump.
//   4. Fast-Tier Explicit `-O0` `gsc-skip-phi-native?` Isolation:
//      allows interpreted meta `~1.scm` for unoptimized or explicit `-O0` dev
//      builds while strictly failing closed on `-O1`/`-O2`, toolchain, release,
//      or `GERBIL_FAST_META=native`.
module portable_ssib_ast_cache_and_unified_expander {
  // --- Domain Constants ---
  // Keys for unified expander resolution: 1 = local+lazy shadowed key, 2 = lazy-only key
  pure val KEYS = Set(1, 2)
  // AST cache files & bounded capacity
  pure val FILES = Set(1, 2, 3)
  pure val AST_CACHE_CAP = 2
  // Context IDs
  pure val FROZEN_CTX = 1
  pure val MUTABLE_CTX = 2
  // Opt flags: 0 = none, 1 = -O0, 2 = -O1, 3 = -O2
  pure val OPT_NONE = 0
  pure val OPT_O0   = 1
  pure val OPT_O1   = 2
  pure val OPT_O2   = 3

  // --- State Variables ---
  var lane: int               // 0=.ssib v2, 1=AST cache, 2=Unified Expander MRU, 3=Explicit -O0 skip-phi
  // 1. Portable .ssib v2
  var ssi_ver: int            // content version / fingerprint (1..3)
  var ssi_inode: int          // filesystem inode (changes on copy/install/CAS)
  var ssi_mtime: int          // filesystem mtime tick
  var ssib_present: bool
  var ssib_fp: int            // stored content fingerprint
  var ssib_inode: int         // legacy inode (only used by mutant m1)
  var ssib_payload: int       // serialized payload version
  var ssib_corrupt: bool
  var last_ssi_loaded: int    // last version observed by reader (0 = none)
  var last_ssi_expected: int  // oracle live ssi_ver at read time
  var ssib_portable_ok: bool  // false if copy/install caused a spurious miss when valid

  // 2. Stat-validated bounded AST cache
  var clock: int
  var src_ver: int -> int     // file -> live content version
  var src_mtime: int -> int   // file -> last write clock tick
  var ast_cache: int -> { ver: int, mtime: int }
  var ast_cache_ok: bool      // false if stale or custom-rt leak observed
  var ast_fresh_leaked: bool  // false unless an unstable fresh edit entered cache

  // 3. Unified Frozen-Context Expander MRU
  var global_epoch: int
  var frozen_local: int -> int   // key -> binding id (0 = absent)
  var frozen_lazy: int -> int    // key -> binding id (0 = absent)
  var mut_local: int -> int      // key -> binding id (0 = absent)
  var cache_epoch: int
  var mru_ctx: int               // 0 = empty, FROZEN_CTX, or (bug) MUTABLE_CTX
  var mru_entries: int -> int    // key -> cached binding id (-1 = miss, >0 = bind)
  var exp_resolve_ok: bool

  // 4. Fast-tier explicit -O0 phi-native skip decision
  var last_opt_flag: int
  var last_is_tc: bool
  var last_is_rel: bool
  var last_meta_native: bool
  var last_skip_phi: bool

  pure def frozen_oracle(fl: int -> int, lz: int -> int, k: int): int =
    if (fl.get(k) != 0) fl.get(k) else lz.get(k)

  pure def skip_phi_oracle(opt_f: int, tc: bool, rel: bool, mnat: bool): bool =
    (opt_f == OPT_NONE or opt_f == OPT_O0) and not(tc) and not(rel) and not(mnat)

  action init = {
    nondet ln = oneOf(Set(0, 1, 2, 3))
    all {
    lane' = ln,
    ssi_ver' = 1,
    ssi_inode' = 10,
    ssi_mtime' = 1,
    ssib_present' = true,
    ssib_fp' = 1,
    ssib_inode' = 10,
    ssib_payload' = 1,
    ssib_corrupt' = false,
    last_ssi_loaded' = 0,
    last_ssi_expected' = 0,
    ssib_portable_ok' = true,

    clock' = 2,
    src_ver' = Map(1 -> 1, 2 -> 1, 3 -> 1),
    src_mtime' = Map(1 -> 1, 2 -> 1, 3 -> 1),
    ast_cache' = Map(),
    ast_cache_ok' = true,
    ast_fresh_leaked' = false,

    global_epoch' = 1,
    frozen_local' = Map(1 -> 101, 2 -> 0),
    frozen_lazy' = Map(1 -> 201, 2 -> 202),
    mut_local' = Map(1 -> 301, 2 -> 0),
    cache_epoch' = 1,
    mru_ctx' = 0,
    mru_entries' = Map(),
    exp_resolve_ok' = true,

    last_opt_flag' = OPT_NONE,
    last_is_tc' = false,
    last_is_rel' = false,
    last_meta_native' = false,
    last_skip_phi' = true,
    }
  }

  // --- Pillar 1 Actions: Portable Content-Fingerprint .ssib v2 ---
  action copy_install_or_cas_restore = all {
    ssi_inode < 12,
    ssi_inode' = ssi_inode + 1,
    ssi_mtime' = ssi_mtime + 1,
    ssi_ver' = ssi_ver,
    ssib_present' = ssib_present,
    ssib_fp' = ssib_fp,
    ssib_inode' = ssib_inode,
    ssib_payload' = ssib_payload,
    ssib_corrupt' = ssib_corrupt,
    last_ssi_loaded' = last_ssi_loaded,
    last_ssi_expected' = last_ssi_expected,
    ssib_portable_ok' = ssib_portable_ok,
    clock' = clock, src_ver' = src_ver, src_mtime' = src_mtime,
    ast_cache' = ast_cache, ast_cache_ok' = ast_cache_ok, ast_fresh_leaked' = ast_fresh_leaked,
    global_epoch' = global_epoch, frozen_local' = frozen_local, frozen_lazy' = frozen_lazy,
    mut_local' = mut_local, cache_epoch' = cache_epoch, mru_ctx' = mru_ctx,
    mru_entries' = mru_entries, exp_resolve_ok' = exp_resolve_ok,
    last_opt_flag' = last_opt_flag, last_is_tc' = last_is_tc,
    last_is_rel' = last_is_rel, last_meta_native' = last_meta_native, last_skip_phi' = last_skip_phi,
  }

  action edit_ssi_same_second = all {
    ssi_ver < 3,
    ssi_ver' = ssi_ver + 1,
    // Same inode AND same mtime!
    ssi_inode' = ssi_inode,
    ssi_mtime' = ssi_mtime,
    ssib_present' = ssib_present,
    ssib_fp' = ssib_fp,
    ssib_inode' = ssib_inode,
    ssib_payload' = ssib_payload,
    ssib_corrupt' = ssib_corrupt,
    last_ssi_loaded' = last_ssi_loaded,
    last_ssi_expected' = last_ssi_expected,
    ssib_portable_ok' = ssib_portable_ok,
    clock' = clock, src_ver' = src_ver, src_mtime' = src_mtime,
    ast_cache' = ast_cache, ast_cache_ok' = ast_cache_ok, ast_fresh_leaked' = ast_fresh_leaked,
    global_epoch' = global_epoch, frozen_local' = frozen_local, frozen_lazy' = frozen_lazy,
    mut_local' = mut_local, cache_epoch' = cache_epoch, mru_ctx' = mru_ctx,
    mru_entries' = mru_entries, exp_resolve_ok' = exp_resolve_ok,
    last_opt_flag' = last_opt_flag, last_is_tc' = last_is_tc,
    last_is_rel' = last_is_rel, last_meta_native' = last_meta_native, last_skip_phi' = last_skip_phi,
  }

  action corrupt_ssib = all {
    ssib_present,
    not(ssib_corrupt),
    ssib_corrupt' = true,
    ssi_ver' = ssi_ver, ssi_inode' = ssi_inode, ssi_mtime' = ssi_mtime,
    ssib_present' = ssib_present, ssib_fp' = ssib_fp, ssib_inode' = ssib_inode,
    ssib_payload' = ssib_payload, last_ssi_loaded' = last_ssi_loaded,
    last_ssi_expected' = last_ssi_expected, ssib_portable_ok' = ssib_portable_ok,
    clock' = clock, src_ver' = src_ver, src_mtime' = src_mtime,
    ast_cache' = ast_cache, ast_cache_ok' = ast_cache_ok, ast_fresh_leaked' = ast_fresh_leaked,
    global_epoch' = global_epoch, frozen_local' = frozen_local, frozen_lazy' = frozen_lazy,
    mut_local' = mut_local, cache_epoch' = cache_epoch, mru_ctx' = mru_ctx,
    mru_entries' = mru_entries, exp_resolve_ok' = exp_resolve_ok,
    last_opt_flag' = last_opt_flag, last_is_tc' = last_is_tc,
    last_is_rel' = last_is_rel, last_meta_native' = last_meta_native, last_skip_phi' = last_skip_phi,
  }

  action reemit_ssib = all {
    ssib_present' = true,
    ssib_fp' = ssi_ver,
    ssib_inode' = ssi_inode,
    ssib_payload' = ssi_ver,
    ssib_corrupt' = false,
    ssi_ver' = ssi_ver, ssi_inode' = ssi_inode, ssi_mtime' = ssi_mtime,
    last_ssi_loaded' = last_ssi_loaded, last_ssi_expected' = last_ssi_expected,
    ssib_portable_ok' = ssib_portable_ok,
    clock' = clock, src_ver' = src_ver, src_mtime' = src_mtime,
    ast_cache' = ast_cache, ast_cache_ok' = ast_cache_ok, ast_fresh_leaked' = ast_fresh_leaked,
    global_epoch' = global_epoch, frozen_local' = frozen_local, frozen_lazy' = frozen_lazy,
    mut_local' = mut_local, cache_epoch' = cache_epoch, mru_ctx' = mru_ctx,
    mru_entries' = mru_entries, exp_resolve_ok' = exp_resolve_ok,
    last_opt_flag' = last_opt_flag, last_is_tc' = last_is_tc,
    last_is_rel' = last_is_rel, last_meta_native' = last_meta_native, last_skip_phi' = last_skip_phi,
  }

  action load_compiled_ssi(use_inode_check: bool, ignore_fp_mismatch: bool): bool = {
    val valid_fp = ssib_present and not(ssib_corrupt) and (if (ignore_fp_mismatch) true else ssib_fp == ssi_ver)
    val hit = if (use_inode_check) (valid_fp and ssib_inode == ssi_inode) else valid_fp
    val loaded = if (hit) ssib_payload else ssi_ver
    val should_have_hit = ssib_present and not(ssib_corrupt) and ssib_fp == ssi_ver
    all {
      last_ssi_loaded' = loaded,
      last_ssi_expected' = ssi_ver,
      ssib_portable_ok' = (ssib_portable_ok and (not(should_have_hit) or hit)),
      ssi_ver' = ssi_ver, ssi_inode' = ssi_inode, ssi_mtime' = ssi_mtime,
      ssib_present' = ssib_present, ssib_fp' = ssib_fp, ssib_inode' = ssib_inode,
      ssib_payload' = ssib_payload, ssib_corrupt' = ssib_corrupt,
      clock' = clock, src_ver' = src_ver, src_mtime' = src_mtime,
      ast_cache' = ast_cache, ast_cache_ok' = ast_cache_ok, ast_fresh_leaked' = ast_fresh_leaked,
      global_epoch' = global_epoch, frozen_local' = frozen_local, frozen_lazy' = frozen_lazy,
      mut_local' = mut_local, cache_epoch' = cache_epoch, mru_ctx' = mru_ctx,
      mru_entries' = mru_entries, exp_resolve_ok' = exp_resolve_ok,
      last_opt_flag' = last_opt_flag, last_is_tc' = last_is_tc,
      last_is_rel' = last_is_rel, last_meta_native' = last_meta_native, last_skip_phi' = last_skip_phi,
    }
  }

  // --- Pillar 2 Actions: Stat-Validated Bounded AST Cache ---
  action tick_clock = all {
    clock < 4,
    clock' = clock + 1,
    ssi_ver' = ssi_ver, ssi_inode' = ssi_inode, ssi_mtime' = ssi_mtime,
    ssib_present' = ssib_present, ssib_fp' = ssib_fp, ssib_inode' = ssib_inode,
    ssib_payload' = ssib_payload, ssib_corrupt' = ssib_corrupt,
    last_ssi_loaded' = last_ssi_loaded, last_ssi_expected' = last_ssi_expected,
    ssib_portable_ok' = ssib_portable_ok,
    src_ver' = src_ver, src_mtime' = src_mtime,
    ast_cache' = ast_cache, ast_cache_ok' = ast_cache_ok, ast_fresh_leaked' = ast_fresh_leaked,
    global_epoch' = global_epoch, frozen_local' = frozen_local, frozen_lazy' = frozen_lazy,
    mut_local' = mut_local, cache_epoch' = cache_epoch, mru_ctx' = mru_ctx,
    mru_entries' = mru_entries, exp_resolve_ok' = exp_resolve_ok,
    last_opt_flag' = last_opt_flag, last_is_tc' = last_is_tc,
    last_is_rel' = last_is_rel, last_meta_native' = last_meta_native, last_skip_phi' = last_skip_phi,
  }

  action edit_source_file(f: int): bool = all {
    src_ver.get(f) < 3,
    src_ver' = src_ver.set(f, src_ver.get(f) + 1),
    src_mtime' = src_mtime.set(f, clock),
    clock' = clock,
    ssi_ver' = ssi_ver, ssi_inode' = ssi_inode, ssi_mtime' = ssi_mtime,
    ssib_present' = ssib_present, ssib_fp' = ssib_fp, ssib_inode' = ssib_inode,
    ssib_payload' = ssib_payload, ssib_corrupt' = ssib_corrupt,
    last_ssi_loaded' = last_ssi_loaded, last_ssi_expected' = last_ssi_expected,
    ssib_portable_ok' = ssib_portable_ok,
    ast_cache' = ast_cache, ast_cache_ok' = ast_cache_ok, ast_fresh_leaked' = ast_fresh_leaked,
    global_epoch' = global_epoch, frozen_local' = frozen_local, frozen_lazy' = frozen_lazy,
    mut_local' = mut_local, cache_epoch' = cache_epoch, mru_ctx' = mru_ctx,
    mru_entries' = mru_entries, exp_resolve_ok' = exp_resolve_ok,
    last_opt_flag' = last_opt_flag, last_is_tc' = last_is_tc,
    last_is_rel' = last_is_rel, last_meta_native' = last_meta_native, last_skip_phi' = last_skip_phi,
  }

  action read_syntax_file(f: int, custom_rt: bool, allow_unstable: bool,
                          ignore_custom_rt: bool, skip_evict: bool): bool = {
    val live_mt = src_mtime.get(f)
    val live_v = src_ver.get(f)
    val stable = live_mt < clock
    val use_cache = (not(custom_rt) or ignore_custom_rt) and (stable or allow_unstable)
    val has_entry = ast_cache.keys().contains(f)
    val hit = use_cache and has_entry and ast_cache.get(f).mtime == live_mt
    val obs_ver = if (hit) ast_cache.get(f).ver else live_v
    // If custom readtable gets a default-rt cached result, that's a readtable violation.
    val rt_leaked = custom_rt and hit
    val base_cache = if (not(skip_evict) and not(has_entry) and ast_cache.keys().size() >= AST_CACHE_CAP)
                       Map()
                     else ast_cache
    val next_cache = if (use_cache and not(hit))
                       base_cache.put(f, { ver: live_v, mtime: live_mt })
                     else ast_cache
    all {
      ast_cache' = next_cache,
      ast_cache_ok' = (ast_cache_ok and (obs_ver == live_v) and not(rt_leaked)),
      ast_fresh_leaked' = (ast_fresh_leaked or (use_cache and not(stable))),
      clock' = clock, src_ver' = src_ver, src_mtime' = src_mtime,
      ssi_ver' = ssi_ver, ssi_inode' = ssi_inode, ssi_mtime' = ssi_mtime,
      ssib_present' = ssib_present, ssib_fp' = ssib_fp, ssib_inode' = ssib_inode,
      ssib_payload' = ssib_payload, ssib_corrupt' = ssib_corrupt,
      last_ssi_loaded' = last_ssi_loaded, last_ssi_expected' = last_ssi_expected,
      ssib_portable_ok' = ssib_portable_ok,
      global_epoch' = global_epoch, frozen_local' = frozen_local, frozen_lazy' = frozen_lazy,
      mut_local' = mut_local, cache_epoch' = cache_epoch, mru_ctx' = mru_ctx,
      mru_entries' = mru_entries, exp_resolve_ok' = exp_resolve_ok,
      last_opt_flag' = last_opt_flag, last_is_tc' = last_is_tc,
      last_is_rel' = last_is_rel, last_meta_native' = last_meta_native, last_skip_phi' = last_skip_phi,
    }
  }

  // --- Pillar 3 Actions: Unified Frozen-Context Expander MRU ---
  action define_in_mutable(k: int): bool = all {
    mut_local.get(k) < 305,
    mut_local' = mut_local.set(k, if (mut_local.get(k) == 0) 302 else mut_local.get(k) + 1),
    global_epoch' = global_epoch, frozen_local' = frozen_local, frozen_lazy' = frozen_lazy,
    cache_epoch' = cache_epoch, mru_ctx' = mru_ctx, mru_entries' = mru_entries,
    exp_resolve_ok' = exp_resolve_ok,
    clock' = clock, src_ver' = src_ver, src_mtime' = src_mtime,
    ast_cache' = ast_cache, ast_cache_ok' = ast_cache_ok, ast_fresh_leaked' = ast_fresh_leaked,
    ssi_ver' = ssi_ver, ssi_inode' = ssi_inode, ssi_mtime' = ssi_mtime,
    ssib_present' = ssib_present, ssib_fp' = ssib_fp, ssib_inode' = ssib_inode,
    ssib_payload' = ssib_payload, ssib_corrupt' = ssib_corrupt,
    last_ssi_loaded' = last_ssi_loaded, last_ssi_expected' = last_ssi_expected,
    ssib_portable_ok' = ssib_portable_ok,
    last_opt_flag' = last_opt_flag, last_is_tc' = last_is_tc,
    last_is_rel' = last_is_rel, last_meta_native' = last_meta_native, last_skip_phi' = last_skip_phi,
  }

  action invalidate_and_reload_frozen = all {
    global_epoch < 3,
    global_epoch' = global_epoch + 1,
    frozen_local' = Map(1 -> frozen_local.get(1) + 10, 2 -> 0),
    frozen_lazy' = Map(1 -> frozen_lazy.get(1) + 10, 2 -> frozen_lazy.get(2) + 10),
    mut_local' = mut_local,
    cache_epoch' = cache_epoch, mru_ctx' = mru_ctx, mru_entries' = mru_entries,
    exp_resolve_ok' = exp_resolve_ok,
    clock' = clock, src_ver' = src_ver, src_mtime' = src_mtime,
    ast_cache' = ast_cache, ast_cache_ok' = ast_cache_ok, ast_fresh_leaked' = ast_fresh_leaked,
    ssi_ver' = ssi_ver, ssi_inode' = ssi_inode, ssi_mtime' = ssi_mtime,
    ssib_present' = ssib_present, ssib_fp' = ssib_fp, ssib_inode' = ssib_inode,
    ssib_payload' = ssib_payload, ssib_corrupt' = ssib_corrupt,
    last_ssi_loaded' = last_ssi_loaded, last_ssi_expected' = last_ssi_expected,
    ssib_portable_ok' = ssib_portable_ok,
    last_opt_flag' = last_opt_flag, last_is_tc' = last_is_tc,
    last_is_rel' = last_is_rel, last_meta_native' = last_meta_native, last_skip_phi' = last_skip_phi,
  }

  action resolve_context(ctx: int, k: int,
                         cache_mutable_bug: bool, lazy_before_local_bug: bool,
                         skip_epoch_check_bug: bool): bool = {
    val ep_stale = not(skip_epoch_check_bug) and (cache_epoch != global_epoch)
    val cur_mru_ctx = if (ep_stale) 0 else mru_ctx
    val cur_mru_entries = if (ep_stale) Map() else mru_entries
    val cur_cache_ep = if (ep_stale) global_epoch else cache_epoch

    val eligible = (ctx == FROZEN_CTX) or (ctx == MUTABLE_CTX and cache_mutable_bug)
    val mru_hit = eligible and (cur_mru_ctx == ctx) and cur_mru_entries.keys().contains(k)
    val computed =
      if (ctx == FROZEN_CTX)
        if (lazy_before_local_bug)
          (if (frozen_lazy.get(k) != 0) frozen_lazy.get(k) else frozen_local.get(k))
        else
          frozen_oracle(frozen_local, frozen_lazy, k)
      else
        mut_local.get(k)
    val obs = if (mru_hit) (if (cur_mru_entries.get(k) == -1) 0 else cur_mru_entries.get(k)) else computed
    val expected = if (ctx == FROZEN_CTX) frozen_oracle(frozen_local, frozen_lazy, k) else mut_local.get(k)
    val next_mru_ctx = if (eligible) ctx else cur_mru_ctx
    val next_mru_entries =
      if (eligible)
        (if (cur_mru_ctx == ctx) cur_mru_entries else Map()).put(k, if (obs == 0) -1 else obs)
      else cur_mru_entries
    all {
      cache_epoch' = cur_cache_ep,
      mru_ctx' = next_mru_ctx,
      mru_entries' = next_mru_entries,
      exp_resolve_ok' = (exp_resolve_ok and (obs == expected)),
      global_epoch' = global_epoch, frozen_local' = frozen_local,
      frozen_lazy' = frozen_lazy, mut_local' = mut_local,
      clock' = clock, src_ver' = src_ver, src_mtime' = src_mtime,
      ast_cache' = ast_cache, ast_cache_ok' = ast_cache_ok, ast_fresh_leaked' = ast_fresh_leaked,
      ssi_ver' = ssi_ver, ssi_inode' = ssi_inode, ssi_mtime' = ssi_mtime,
      ssib_present' = ssib_present, ssib_fp' = ssib_fp, ssib_inode' = ssib_inode,
      ssib_payload' = ssib_payload, ssib_corrupt' = ssib_corrupt,
      last_ssi_loaded' = last_ssi_loaded, last_ssi_expected' = last_ssi_expected,
      ssib_portable_ok' = ssib_portable_ok,
      last_opt_flag' = last_opt_flag, last_is_tc' = last_is_tc,
      last_is_rel' = last_is_rel, last_meta_native' = last_meta_native, last_skip_phi' = last_skip_phi,
    }
  }

  // --- Pillar 4 Action: Fast-Tier Explicit -O0 phi-native skip ---
  action eval_skip_phi(opt_f: int, tc: bool, rel: bool, mnat: bool, allow_o1_bug: bool): bool = {
    val dec =
      (opt_f == OPT_NONE or opt_f == OPT_O0 or (allow_o1_bug and opt_f == OPT_O1))
      and not(tc) and not(rel) and not(mnat)
    all {
      last_opt_flag' = opt_f,
      last_is_tc' = tc,
      last_is_rel' = rel,
      last_meta_native' = mnat,
      last_skip_phi' = dec,
      global_epoch' = global_epoch, frozen_local' = frozen_local, frozen_lazy' = frozen_lazy,
      mut_local' = mut_local, cache_epoch' = cache_epoch, mru_ctx' = mru_ctx,
      mru_entries' = mru_entries, exp_resolve_ok' = exp_resolve_ok,
      clock' = clock, src_ver' = src_ver, src_mtime' = src_mtime,
      ast_cache' = ast_cache, ast_cache_ok' = ast_cache_ok, ast_fresh_leaked' = ast_fresh_leaked,
      ssi_ver' = ssi_ver, ssi_inode' = ssi_inode, ssi_mtime' = ssi_mtime,
      ssib_present' = ssib_present, ssib_fp' = ssib_fp, ssib_inode' = ssib_inode,
      ssib_payload' = ssib_payload, ssib_corrupt' = ssib_corrupt,
      last_ssi_loaded' = last_ssi_loaded, last_ssi_expected' = last_ssi_expected,
      ssib_portable_ok' = ssib_portable_ok,
    }
  }

  // --- Parameterized Step ---
  action step_core(use_inode_check: bool, ignore_fp_mismatch: bool,
                   allow_unstable: bool, ignore_custom_rt: bool, skip_evict: bool,
                   cache_mutable_bug: bool, lazy_before_local_bug: bool,
                   skip_epoch_check_bug: bool, allow_o1_bug: bool): bool = all {
    lane' = lane,
    any {
      all { lane == 0, copy_install_or_cas_restore },
      all { lane == 0, edit_ssi_same_second },
      all { lane == 0, corrupt_ssib },
      all { lane == 0, reemit_ssib },
      all { lane == 0, load_compiled_ssi(use_inode_check, ignore_fp_mismatch) },
      all { lane == 1, tick_clock },
      all { lane == 1, nondet f = oneOf(FILES) edit_source_file(f) },
      all {
        lane == 1,
        nondet f = oneOf(FILES)
        nondet crt = oneOf(Set(false, true))
        read_syntax_file(f, crt, allow_unstable, ignore_custom_rt, skip_evict)
      },
      all { lane == 2, nondet k = oneOf(KEYS) define_in_mutable(k) },
      all { lane == 2, invalidate_and_reload_frozen },
      all {
        lane == 2,
        nondet ctx = oneOf(Set(FROZEN_CTX, MUTABLE_CTX))
        nondet k = oneOf(KEYS)
        resolve_context(ctx, k, cache_mutable_bug, lazy_before_local_bug, skip_epoch_check_bug)
      },
      all {
        lane == 3,
        nondet oflg = oneOf(Set(OPT_NONE, OPT_O0, OPT_O1, OPT_O2))
        nondet tc = oneOf(Set(false, true))
        nondet rel = oneOf(Set(false, true))
        nondet mnat = oneOf(Set(false, true))
        eval_skip_phi(oflg, tc, rel, mnat, allow_o1_bug)
      },
    }
  }

  // Correct step
  action step = step_core(false, false, false, false, false, false, false, false, false)

  // 8 Red-Team Mutants (each must be NEG-CAUGHT by TLC)
  action step_m1 = step_core(true,  false, false, false, false, false, false, false, false) // inode check breaks portability
  action step_m2 = step_core(false, true,  false, false, false, false, false, false, false) // ignores fp mismatch on same-second edit
  action step_m3 = step_core(false, false, true,  false, false, false, false, false, false) // caches unstable fresh source edit
  action step_m4 = step_core(false, false, false, true,  false, false, false, false, false) // leaks default AST cache to custom readtable
  action step_m5 = step_core(false, false, false, false, true,  false, false, false, false) // unbounded AST cache growth
  action step_m6 = step_core(false, false, false, false, false, true,  false, false, false) // caches MUTABLE_CTX in unified MRU
  action step_m7 = step_core(false, false, false, false, false, false, true,  false, false) // lazy shadows local in FROZEN_CTX
  action step_m8 = step_core(false, false, false, false, false, false, false, true,  false) // skips epoch check after invalidation
  action step_m9 = step_core(false, false, false, false, false, false, false, false, true)  // allows -O1 in skip-phi-native

  // --- Safety Invariants ---
  val inv_PortableSsibSurvivesCopyInstall = ssib_portable_ok
  val inv_SsibNeverReturnsStaleOrCorrupt = (last_ssi_loaded == last_ssi_expected)
  val inv_AstCacheFreshEditNeverStale = not(ast_fresh_leaked)
  val inv_AstCacheMatchesOracleAndCustomRtBypass = ast_cache_ok
  val inv_AstCacheBoundedCapacity = ast_cache.keys().size() <= AST_CACHE_CAP
  val inv_OnlyFrozenContextsEnterUnifiedMru = (mru_ctx != MUTABLE_CTX)
  val inv_UnifiedExpanderResolutionSound = exp_resolve_ok
  val inv_ExplicitO0SkipsPhiOnlyInNonRelease =
    (last_skip_phi == skip_phi_oracle(last_opt_flag, last_is_tc, last_is_rel, last_meta_native))

  val inv = and {
    inv_PortableSsibSurvivesCopyInstall,
    inv_SsibNeverReturnsStaleOrCorrupt,
    inv_AstCacheFreshEditNeverStale,
    inv_AstCacheMatchesOracleAndCustomRtBypass,
    inv_AstCacheBoundedCapacity,
    inv_OnlyFrozenContextsEnterUnifiedMru,
    inv_UnifiedExpanderResolutionSound,
    inv_ExplicitO0SkipsPhiOnlyInNonRelease,
  }
}
