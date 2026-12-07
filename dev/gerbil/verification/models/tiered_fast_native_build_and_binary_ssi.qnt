// -*- mode: quint -*-
// Formal model for Tiered Dynamic C Backend, Gambit Codegen De-Bloat,
// Proportional Work-Conserving Elastic Stage-0 Scheduling, and Fail-Closed
// Binary `.ssib` Module Interface Snapshots.
//
// Proves:
//   1. Explicit user `-O*` flags are never overridden on runtime (~0) units.
//   2. Gerbil toolchain (`GERBIL_BUILD_PREFIX`), `GERBIL_BUILD_OPTIMIZED=1`,
//      and explicit `GERBIL_BUILD_CC_TIER=release` never downgrade runtime (~0)
//      compilation away from full release `gcc-o1`.
//   3. Fast `clang-o0` routing strictly fails closed when the probe fails or
//      the effective opt-level is not `-O0`.
//   4. Syntax phases (`phi? = #t`, `~1`) always use fast `-O0` + `no-inl-prim`
//      when no explicit `-O*` is forced.
//   5. `optimize: #t` runtime (`~0`) modules never strip `inline-primitives`
//      (`codegen_mode != "no-inl-prim"`).
//   6. Dynamic-stage CAS keys strictly separate `(tier, cc_backend, codegen_mode)`
//      so toggling `GERBIL_BUILD_CC_TIER`, `GERBIL_BUILD_OPTIMIZED`, or
//      `GERBIL_FAST_CC` never produces cross-tier CAS collisions.
//   7. Proportional elastic Stage-0 scheduling `clamp(TOTAL - pending, FE, S0)`
//      is both work-conserving (never starves Stage-0 when cores are free) and
//      reserves `TOTAL - FE` slots under heavy native backlog.
//   8. Binary `.ssib` snapshots validate `(inode, size, mtime)` and fail closed
//      to text `.ssi` on any corruption or same-second atomic rename.

module tiered_fast_native_build_and_binary_ssi {
  pure val TOTAL_CAP = 6
  pure val S0_CAP    = 4
  pure val FE_CAP    = 2
  pure val MAX_VER   = 3

  var mode: str                // "tier_cas" | "stage0" | "ssib"

  // ── Part 1: Tiered C Backend, Codegen Mode & CAS Isolation ──
  var cas_populated: bool
  var cas_tier: str
  var cas_cc: str
  var cas_codegen: str

  var last_compile_valid: bool
  var last_is_phi: bool
  var last_is_toolchain: bool
  var last_compile_opt: bool
  var last_user_opt: str       // "none" | "o0" | "o2"
  var last_env_opt: bool
  var last_env_tier: str       // "auto" | "fast" | "balanced" | "release"
  var last_fast_cc_avail: bool

  var last_tier: str           // "fast" | "balanced" | "release" | "explicit"
  var last_cc: str             // "clang-o0" | "gcc-o0" | "gcc-og" | "gcc-o1"
  var last_codegen: str        // "no-inl-prim" | "inl0" | "full"
  var last_cas_hit: bool
  var last_hit_tier: str
  var last_hit_cc: str
  var last_hit_codegen: str

  // ── Part 2: Proportional Work-Conserving Elastic Stage-0 ──
  var stage0_busy: int
  var native_pending: int
  var last_s0_limit: int
  var last_s0_pending_seen: int

  // ── Part 3: Fail-Closed Binary `.ssib` Snapshot ──
  var ssi_ver: int
  var ssi_inode: int
  var ssi_size: int
  var ssi_mtime: int

  var ssib_present: bool
  var ssib_corrupt: bool
  var ssib_ver: int
  var ssib_inode: int
  var ssib_size: int
  var ssib_mtime: int

  var last_loaded_ver: int
  var last_load_expected_ver: int
  var last_load_source: str    // "none" | "ssib" | "text"
  var last_load_saw_corrupt: bool

  pure def max2(a: int, b: int): int = if (a >= b) a else b
  pure def min2(a: int, b: int): int = if (a <= b) a else b

  pure def resolve_tier(is_phi: bool, is_tc: bool, uopt: str, eopt: bool, etier: str): str =
    if (is_phi) (
      if (uopt != "none") "explicit" else "fast"
    ) else if (uopt != "none") (
      "explicit"
    ) else if (is_tc or eopt or etier == "release") (
      "release"
    ) else if (etier == "balanced") (
      "balanced"
    ) else (
      "fast"
    )

  pure def effective_is_o0(is_phi: bool, copt: bool, uopt: str, tier: str): bool =
    if (uopt == "o0") true
    else if (uopt == "o2") false
    else if (tier == "fast") true
    else if (not(copt) and not(is_phi) and tier != "balanced" and tier != "release") true
    else false

  pure def resolve_cc(is_phi: bool, copt: bool, uopt: str, tier: str, fast_ok: bool): str =
    if (effective_is_o0(is_phi, copt, uopt, tier)) (
      if (fast_ok) "clang-o0" else "gcc-o0"
    ) else if (tier == "balanced") (
      "gcc-og"
    ) else (
      "gcc-o1"
    )

  pure def resolve_codegen(is_phi: bool, is_tc: bool, copt: bool, uopt: str, eopt: bool, etier: str): str =
    if (is_phi) (
      if (uopt == "o2") "full" else "no-inl-prim"
    ) else if (is_tc or eopt or etier == "release" or uopt == "o2") (
      "full"
    ) else if (not(copt)) (
      "no-inl-prim"
    ) else (
      "inl0"
    )

  pure def elastic_limit(p: int): int =
    max2(FE_CAP, min2(S0_CAP, TOTAL_CAP - p))

  action init = {
    nondet m = oneOf(Set("tier_cas", "stage0", "ssib"))
    all {
    mode' = m,
    cas_populated' = false,
    cas_tier' = "release",
    cas_cc' = "gcc-o1",
    cas_codegen' = "full",

    last_compile_valid' = false,
    last_is_phi' = false,
    last_is_toolchain' = false,
    last_compile_opt' = true,
    last_user_opt' = "none",
    last_env_opt' = false,
    last_env_tier' = "auto",
    last_fast_cc_avail' = true,
    last_tier' = "release",
    last_cc' = "gcc-o1",
    last_codegen' = "full",
    last_cas_hit' = false,
    last_hit_tier' = "release",
    last_hit_cc' = "gcc-o1",
    last_hit_codegen' = "full",

    stage0_busy' = 0,
    native_pending' = 0,
    last_s0_limit' = S0_CAP,
    last_s0_pending_seen' = 0,

    ssi_ver' = 1,
    ssi_inode' = 1,
    ssi_size' = 1,
    ssi_mtime' = 1,

    ssib_present' = false,
    ssib_corrupt' = false,
    ssib_ver' = 0,
    ssib_inode' = 0,
    ssib_size' = 0,
    ssib_mtime' = 0,

    last_loaded_ver' = 0,
    last_load_expected_ver' = 0,
    last_load_source' = "none",
    last_load_saw_corrupt' = false,
  }
  }

  action keep_cas_and_compile = all {
    cas_populated' = cas_populated,
    cas_tier' = cas_tier,
    cas_cc' = cas_cc,
    cas_codegen' = cas_codegen,
    last_compile_valid' = last_compile_valid,
    last_is_phi' = last_is_phi,
    last_is_toolchain' = last_is_toolchain,
    last_compile_opt' = last_compile_opt,
    last_user_opt' = last_user_opt,
    last_env_opt' = last_env_opt,
    last_env_tier' = last_env_tier,
    last_fast_cc_avail' = last_fast_cc_avail,
    last_tier' = last_tier,
    last_cc' = last_cc,
    last_codegen' = last_codegen,
    last_cas_hit' = last_cas_hit,
    last_hit_tier' = last_hit_tier,
    last_hit_cc' = last_hit_cc,
    last_hit_codegen' = last_hit_codegen,
  }

  action keep_stage0 = all {
    stage0_busy' = stage0_busy,
    native_pending' = native_pending,
    last_s0_limit' = last_s0_limit,
    last_s0_pending_seen' = last_s0_pending_seen,
  }

  action keep_ssib = all {
    ssi_ver' = ssi_ver,
    ssi_inode' = ssi_inode,
    ssi_size' = ssi_size,
    ssi_mtime' = ssi_mtime,
    ssib_present' = ssib_present,
    ssib_corrupt' = ssib_corrupt,
    ssib_ver' = ssib_ver,
    ssib_inode' = ssib_inode,
    ssib_size' = ssib_size,
    ssib_mtime' = ssib_mtime,
    last_loaded_ver' = last_loaded_ver,
    last_load_expected_ver' = last_load_expected_ver,
    last_load_source' = last_load_source,
    last_load_saw_corrupt' = last_load_saw_corrupt,
  }

  // ── Compile & CAS lookup/commit ──
  action compile_unit = {
    nondet is_phi = oneOf(Set(false, true))
    nondet is_tc = oneOf(Set(false, true))
    nondet copt = oneOf(Set(false, true))
    nondet uopt = oneOf(Set("none", "o0", "o2"))
    nondet eopt = oneOf(Set(false, true))
    nondet etier = oneOf(Set("auto", "fast", "balanced", "release"))
    nondet fast_ok = oneOf(Set(false, true))
    val tier = resolve_tier(is_phi, is_tc, uopt, eopt, etier)
    val cc = resolve_cc(is_phi, copt, uopt, tier, fast_ok)
    val cg = resolve_codegen(is_phi, is_tc, copt, uopt, eopt, etier)
    val hit = cas_populated and cas_tier == tier and cas_cc == cc and cas_codegen == cg
    all {
      mode == "tier_cas",
      mode' = mode,
      cas_populated' = true,
      cas_tier' = if (hit) cas_tier else tier,
      cas_cc' = if (hit) cas_cc else cc,
      cas_codegen' = if (hit) cas_codegen else cg,

      last_compile_valid' = true,
      last_is_phi' = is_phi,
      last_is_toolchain' = is_tc,
      last_compile_opt' = copt,
      last_user_opt' = uopt,
      last_env_opt' = eopt,
      last_env_tier' = etier,
      last_fast_cc_avail' = fast_ok,
      last_tier' = tier,
      last_cc' = cc,
      last_codegen' = cg,
      last_cas_hit' = hit,
      last_hit_tier' = if (hit) cas_tier else tier,
      last_hit_cc' = if (hit) cas_cc else cc,
      last_hit_codegen' = if (hit) cas_codegen else cg,
      keep_stage0,
      keep_ssib,
    }
  }

  // ── Stage-0 Elastic Scheduler Actions ──
  action s0_acquire = {
    val lim = elastic_limit(native_pending)
    all {
      mode == "stage0",
      mode' = mode,
      stage0_busy < lim,
      stage0_busy' = stage0_busy + 1,
      native_pending' = native_pending,
      last_s0_limit' = lim,
      last_s0_pending_seen' = native_pending,
      keep_cas_and_compile,
      keep_ssib,
    }
  }

  action s0_release_and_enqueue_native = all {
    mode == "stage0",
    mode' = mode,
    stage0_busy > 0,
    stage0_busy' = stage0_busy - 1,
    native_pending' = min2(TOTAL_CAP, native_pending + 1),
    last_s0_limit' = elastic_limit(min2(TOTAL_CAP, native_pending + 1)),
    last_s0_pending_seen' = min2(TOTAL_CAP, native_pending + 1),
    keep_cas_and_compile,
    keep_ssib,
  }

  action native_complete = all {
    mode == "stage0",
    mode' = mode,
    native_pending > 0,
    stage0_busy' = stage0_busy,
    native_pending' = native_pending - 1,
    last_s0_limit' = elastic_limit(native_pending - 1),
    last_s0_pending_seen' = native_pending - 1,
    keep_cas_and_compile,
    keep_ssib,
  }

  // ── Binary `.ssib` Lifecycle Actions ──
  action emit_ssi_atomic = {
    nondet next_sz = oneOf(Set(1, 2))
    nondet bump_mtime = oneOf(Set(false, true))
    all {
      mode == "ssib",
      mode' = mode,
      ssi_ver < MAX_VER,
      ssi_ver' = ssi_ver + 1,
      ssi_inode' = ssi_inode + 1, // POSIX atomic tmp + rename allocates new inode
      ssi_size' = next_sz,
      ssi_mtime' = if (bump_mtime and ssi_mtime < 2) ssi_mtime + 1 else ssi_mtime,
      ssib_present' = ssib_present,
      ssib_corrupt' = ssib_corrupt,
      ssib_ver' = ssib_ver,
      ssib_inode' = ssib_inode,
      ssib_size' = ssib_size,
      ssib_mtime' = ssib_mtime,
      last_loaded_ver' = last_loaded_ver,
      last_load_expected_ver' = last_load_expected_ver,
      last_load_source' = last_load_source,
      last_load_saw_corrupt' = last_load_saw_corrupt,
      keep_cas_and_compile,
      keep_stage0,
    }
  }

  action emit_ssib_atomic = all {
    mode == "ssib",
    mode' = mode,
    ssi_ver' = ssi_ver,
    ssi_inode' = ssi_inode,
    ssi_size' = ssi_size,
    ssi_mtime' = ssi_mtime,
    ssib_present' = true,
    ssib_corrupt' = false,
    ssib_ver' = ssi_ver,
    ssib_inode' = ssi_inode,
    ssib_size' = ssi_size,
    ssib_mtime' = ssi_mtime,
    last_loaded_ver' = last_loaded_ver,
    last_load_expected_ver' = last_load_expected_ver,
    last_load_source' = last_load_source,
    last_load_saw_corrupt' = last_load_saw_corrupt,
    keep_cas_and_compile,
    keep_stage0,
  }

  action corrupt_ssib = all {
    mode == "ssib",
    mode' = mode,
    ssib_present,
    not(ssib_corrupt),
    ssi_ver' = ssi_ver,
    ssi_inode' = ssi_inode,
    ssi_size' = ssi_size,
    ssi_mtime' = ssi_mtime,
    ssib_present' = true,
    ssib_corrupt' = true,
    ssib_ver' = ssib_ver,
    ssib_inode' = ssib_inode,
    ssib_size' = ssib_size,
    ssib_mtime' = ssib_mtime,
    last_loaded_ver' = last_loaded_ver,
    last_load_expected_ver' = last_load_expected_ver,
    last_load_source' = last_load_source,
    last_load_saw_corrupt' = last_load_saw_corrupt,
    keep_cas_and_compile,
    keep_stage0,
  }

  action load_ssi = {
    val hit = ssib_present and not(ssib_corrupt)
              and ssib_inode == ssi_inode
              and ssib_size == ssi_size
              and ssib_mtime == ssi_mtime
    all {
      mode == "ssib",
      mode' = mode,
      ssi_ver' = ssi_ver,
      ssi_inode' = ssi_inode,
      ssi_size' = ssi_size,
      ssi_mtime' = ssi_mtime,
      ssib_present' = ssib_present,
      ssib_corrupt' = ssib_corrupt,
      ssib_ver' = ssib_ver,
      ssib_inode' = ssib_inode,
      ssib_size' = ssib_size,
      ssib_mtime' = ssib_mtime,
      last_loaded_ver' = if (hit) ssib_ver else ssi_ver,
      last_load_expected_ver' = ssi_ver,
      last_load_source' = if (hit) "ssib" else "text",
      last_load_saw_corrupt' = ssib_corrupt,
      keep_cas_and_compile,
      keep_stage0,
    }
  }

  action step = any {
    compile_unit,
    s0_acquire,
    s0_release_and_enqueue_native,
    native_complete,
    emit_ssi_atomic,
    emit_ssib_atomic,
    corrupt_ssib,
    load_ssi,
  }

  // ── Safety Invariants ──
  val inv_ExplicitUserOptNeverOverridden =
    (last_compile_valid and not(last_is_phi) and last_user_opt != "none")
      implies (last_tier == "explicit" and (last_user_opt != "o2" or last_cc == "gcc-o1"))

  val inv_ToolchainAndOptimizedNeverDowngraded =
    (last_compile_valid and not(last_is_phi) and last_user_opt == "none"
     and (last_is_toolchain or last_env_opt or last_env_tier == "release"))
      implies (last_tier == "release" and last_cc == "gcc-o1" and last_codegen == "full")

  val inv_FastClangFailClosed =
    (last_compile_valid and last_cc == "clang-o0")
      implies (last_fast_cc_avail and effective_is_o0(last_is_phi, last_compile_opt, last_user_opt, last_tier))

  val inv_PhiNeverUsesReleaseGcc =
    (last_compile_valid and last_is_phi and last_user_opt == "none")
      implies (last_tier == "fast" and last_codegen == "no-inl-prim")

  val inv_OptTierPreservesInlinePrimitives =
    (last_compile_valid and not(last_is_phi) and last_compile_opt)
      implies (last_codegen != "no-inl-prim")

  val inv_CasKeySeparatesTiersAndBackends =
    (last_compile_valid and last_cas_hit)
      implies (last_hit_tier == last_tier and last_hit_cc == last_cc and last_hit_codegen == last_codegen)

  val inv_Stage0BoundsAndProgress =
    stage0_busy >= 0 and stage0_busy <= S0_CAP
    and native_pending >= 0 and native_pending <= TOTAL_CAP
    and last_s0_limit >= FE_CAP and last_s0_limit <= S0_CAP

  val inv_Stage0WorkConservingAndNativeReserved =
    (last_s0_pending_seen >= TOTAL_CAP - FE_CAP implies last_s0_limit == FE_CAP)
    and (last_s0_pending_seen < TOTAL_CAP - FE_CAP
         implies last_s0_limit + last_s0_pending_seen >= min2(TOTAL_CAP, S0_CAP + last_s0_pending_seen))

  val inv_SsibNeverReturnsStaleVersion =
    (last_load_source != "none") implies (last_loaded_ver == last_load_expected_ver)

  val inv_CorruptSsibFallsBackToText =
    (last_load_source != "none" and last_load_saw_corrupt)
      implies (last_load_source == "text")

  val Inv = all {
    inv_ExplicitUserOptNeverOverridden,
    inv_ToolchainAndOptimizedNeverDowngraded,
    inv_FastClangFailClosed,
    inv_PhiNeverUsesReleaseGcc,
    inv_OptTierPreservesInlinePrimitives,
    inv_CasKeySeparatesTiersAndBackends,
    inv_Stage0BoundsAndProgress,
    inv_Stage0WorkConservingAndNativeReserved,
    inv_SsibNeverReturnsStaleVersion,
    inv_CorruptSsibFallsBackToText,
  }

  // ── Red-Team Mutants (8 distinct failure modes) ──
  // M1: Overrides explicit user `-O2` with fast `-O0`
  action bug_m1_override_user_o2 = all {
    mode == "tier_cas",
    mode' = mode,
    cas_populated' = true,
    cas_tier' = "fast",
    cas_cc' = "clang-o0",
    cas_codegen' = "inl0",
    last_compile_valid' = true,
    last_is_phi' = false,
    last_is_toolchain' = false,
    last_compile_opt' = true,
    last_user_opt' = "o2",
    last_env_opt' = false,
    last_env_tier' = "auto",
    last_fast_cc_avail' = true,
    last_tier' = "fast",
    last_cc' = "clang-o0",
    last_codegen' = "inl0",
    last_cas_hit' = false,
    last_hit_tier' = "fast",
    last_hit_cc' = "clang-o0",
    last_hit_codegen' = "inl0",
    keep_stage0,
    keep_ssib,
  }

  // M2: Downgrades GERBIL_BUILD_PREFIX toolchain build to fast tier
  action bug_m2_downgrade_toolchain = all {
    mode == "tier_cas",
    mode' = mode,
    cas_populated' = true,
    cas_tier' = "fast",
    cas_cc' = "clang-o0",
    cas_codegen' = "inl0",
    last_compile_valid' = true,
    last_is_phi' = false,
    last_is_toolchain' = true,
    last_compile_opt' = true,
    last_user_opt' = "none",
    last_env_opt' = false,
    last_env_tier' = "auto",
    last_fast_cc_avail' = true,
    last_tier' = "fast",
    last_cc' = "clang-o0",
    last_codegen' = "inl0",
    last_cas_hit' = false,
    last_hit_tier' = "fast",
    last_hit_cc' = "clang-o0",
    last_hit_codegen' = "inl0",
    keep_stage0,
    keep_ssib,
  }

  // M3: Routes to clang-o0 even when probe failed (fast_cc_avail == false)
  action bug_m3_clang_without_probe = all {
    mode == "tier_cas",
    mode' = mode,
    cas_populated' = true,
    cas_tier' = "fast",
    cas_cc' = "clang-o0",
    cas_codegen' = "inl0",
    last_compile_valid' = true,
    last_is_phi' = false,
    last_is_toolchain' = false,
    last_compile_opt' = true,
    last_user_opt' = "none",
    last_env_opt' = false,
    last_env_tier' = "auto",
    last_fast_cc_avail' = false,
    last_tier' = "fast",
    last_cc' = "clang-o0",
    last_codegen' = "inl0",
    last_cas_hit' = false,
    last_hit_tier' = "fast",
    last_hit_cc' = "clang-o0",
    last_hit_codegen' = "inl0",
    keep_stage0,
    keep_ssib,
  }

  // M4: Cross-tier CAS hit (fast object served for release request)
  action bug_m4_cross_tier_cas_hit = all {
    mode == "tier_cas",
    mode' = mode,
    cas_populated,
    cas_tier == "fast",
    cas_populated' = true,
    cas_tier' = cas_tier,
    cas_cc' = cas_cc,
    cas_codegen' = cas_codegen,
    last_compile_valid' = true,
    last_is_phi' = false,
    last_is_toolchain' = false,
    last_compile_opt' = true,
    last_user_opt' = "none",
    last_env_opt' = true,
    last_env_tier' = "release",
    last_fast_cc_avail' = true,
    last_tier' = "release",
    last_cc' = "gcc-o1",
    last_codegen' = "full",
    last_cas_hit' = true,
    last_hit_tier' = cas_tier,
    last_hit_cc' = cas_cc,
    last_hit_codegen' = cas_codegen,
    keep_stage0,
    keep_ssib,
  }

  // M5: Strips inline-primitives on optimize: #t runtime ~0 module
  action bug_m5_strip_inl_prim_on_opt_runtime = all {
    mode == "tier_cas",
    mode' = mode,
    cas_populated' = true,
    cas_tier' = "fast",
    cas_cc' = "clang-o0",
    cas_codegen' = "no-inl-prim",
    last_compile_valid' = true,
    last_is_phi' = false,
    last_is_toolchain' = false,
    last_compile_opt' = true,
    last_user_opt' = "none",
    last_env_opt' = false,
    last_env_tier' = "fast",
    last_fast_cc_avail' = true,
    last_tier' = "fast",
    last_cc' = "clang-o0",
    last_codegen' = "no-inl-prim",
    last_cas_hit' = false,
    last_hit_tier' = "fast",
    last_hit_cc' = "clang-o0",
    last_hit_codegen' = "no-inl-prim",
    keep_stage0,
    keep_ssib,
  }

  // M6: Legacy binary cliff throttle (pending == 1 collapses Stage-0 to FE_CAP)
  action bug_m6_binary_cliff_throttle = all {
    mode == "stage0",
    mode' = mode,
    native_pending == 1,
    stage0_busy < FE_CAP,
    stage0_busy' = stage0_busy + 1,
    native_pending' = 1,
    last_s0_limit' = FE_CAP,
    last_s0_pending_seen' = 1,
    keep_cas_and_compile,
    keep_ssib,
  }

  // M7: `.ssib` validates only (size, mtime) without inode on same-second rename
  action bug_m7_ssib_misses_same_second_rename = all {
    mode == "ssib",
    mode' = mode,
    ssib_present,
    not(ssib_corrupt),
    ssib_inode != ssi_inode,
    ssib_size == ssi_size,
    ssib_mtime == ssi_mtime,
    ssi_ver' = ssi_ver,
    ssi_inode' = ssi_inode,
    ssi_size' = ssi_size,
    ssi_mtime' = ssi_mtime,
    ssib_present' = ssib_present,
    ssib_corrupt' = ssib_corrupt,
    ssib_ver' = ssib_ver,
    ssib_inode' = ssib_inode,
    ssib_size' = ssib_size,
    ssib_mtime' = ssib_mtime,
    last_loaded_ver' = ssib_ver,
    last_load_expected_ver' = ssi_ver,
    last_load_source' = "ssib",
    last_load_saw_corrupt' = false,
    keep_cas_and_compile,
    keep_stage0,
  }

  // M8: Corrupt `.ssib` does not fall back to text
  action bug_m8_corrupt_ssib_no_fallback = all {
    mode == "ssib",
    mode' = mode,
    ssib_present,
    ssib_corrupt,
    ssi_ver' = ssi_ver,
    ssi_inode' = ssi_inode,
    ssi_size' = ssi_size,
    ssi_mtime' = ssi_mtime,
    ssib_present' = ssib_present,
    ssib_corrupt' = ssib_corrupt,
    ssib_ver' = ssib_ver,
    ssib_inode' = ssib_inode,
    ssib_size' = ssib_size,
    ssib_mtime' = ssib_mtime,
    last_loaded_ver' = ssib_ver,
    last_load_expected_ver' = ssi_ver,
    last_load_source' = "ssib",
    last_load_saw_corrupt' = true,
    keep_cas_and_compile,
    keep_stage0,
  }

  action step_m1 = any { step, bug_m1_override_user_o2 }
  action step_m2 = any { step, bug_m2_downgrade_toolchain }
  action step_m3 = any { step, bug_m3_clang_without_probe }
  action step_m4 = any { step, bug_m4_cross_tier_cas_hit }
  action step_m5 = any { step, bug_m5_strip_inl_prim_on_opt_runtime }
  action step_m6 = any { step, bug_m6_binary_cliff_throttle }
  action step_m7 = any { step, bug_m7_ssib_misses_same_second_rename }
  action step_m8 = any { step, bug_m8_corrupt_ssib_no_fallback }
}
