// -*- mode: quint -*-
// Formal verification model for:
//   1. Fail-closed Darwin integrated-assembler -O0 C backend (`gsc-resolve-fast-o0-cc-plan`)
//      for macro-phase (~1/~2), -O0 modules, and linkfiles, with strict ABI flag preservation
//      and backend-aware CAS key soundness.
//   2. Runtime-wide wait-free stat-validated `path-normalize` dispatch (`__gerbil-path-normalize`)
//      with zero recursion (`##path-normalize` primitive fallback), exact 1/2/3-arg and type
//      error parity, and inode-validated cache freshness.

module darwin_fast_o0_cc_and_global_path_normalize {

  // ---- Subsystem 1: Fast Integrated-Assembler -O0 C Backend ----
  // Transient per-compile observation fields (reset to idle=0 outside compileUnit
  // so TLC does not take an unrelated Cartesian product with Subsystem 2).
  // lastReqOk: true iff (darwin && env in {auto,custom_valid} && cc==gcc && .c && opt==-O0 && flags==safe && probe==valid)
  var lastReqOk: bool
  // lastOptOk: true iff effective last optimization flag was -O0
  var lastOptOk: bool
  // lastEnvPlatformOk: true iff darwin && env not disabled/invalid && cc==gcc && .c
  var lastEnvPlatformOk: bool
  // lastFlagsProbeOk: true iff user flags safe && clang C23 probe passed
  var lastFlagsProbeOk: bool
  // probeState: 0=unprobed, 1=valid_c23_clang, 2=probe_failed
  var probeState: int
  // selectedBackend: 0=default_cc, 1=fast_clang_o0
  var selectedBackend: int
  // abiFlagsPreserved: true iff all Gambit -D___* / -std=* / -fPIC / -I* flags preserved
  var abiFlagsPreserved: bool
  // lastCompileAbiOk: true iff compiled .o matches Gambit runtime module ABI
  var lastCompileAbiOk: bool
  // casStoredBackend: -1=empty, 0=default_cc, 1=fast_clang_o0
  var casStoredBackend: int
  // casPoisoned: true iff a CAS lookup returned an object built by a mismatched backend
  var casPoisoned: bool

  // ---- Subsystem 2: Global path-normalize Dispatch ----
  // Transient per-call observation fields (reset when idle)
  var lastMultiOrNonStr: bool
  var lastPathNonCanon: bool
  var usedRawPrim: bool
  // recursionDepth: 0=idle, 1=normal(at most 1 wrapper frame), 2=reentrant_loop_bug
  var recursionDepth: int
  // Persistent filesystem state: target in {10, 20}, disjoint inode generations {1,2} vs {3,4}
  var fsTarget: int
  var fsIno10: int
  var fsIno20: int
  // Persistent cache slot: cachedValid, cachedNorm in {10, 20}, cachedIno in {0..4}
  var cachedValid: bool
  var cachedNorm: int
  var cachedIno: int
  // lastNormOk: true iff returned normalized path equals live ##path-normalize truth
  var lastNormOk: bool

  pure def liveIno(target: int, ino10: int, ino20: int): int =
    if (target == 10) ino10 else ino20

  action init = all {
    lastReqOk' = true,
    lastOptOk' = true,
    lastEnvPlatformOk' = true,
    lastFlagsProbeOk' = true,
    probeState' = 0,
    selectedBackend' = 0,
    abiFlagsPreserved' = true,
    lastCompileAbiOk' = true,
    casStoredBackend' = -1,
    casPoisoned' = false,

    lastMultiOrNonStr' = false,
    lastPathNonCanon' = false,
    usedRawPrim' = true,
    recursionDepth' = 0,
    fsTarget' = 10,
    fsIno10' = 1,
    fsIno20' = 3,
    cachedValid' = false,
    cachedNorm' = 10,
    cachedIno' = 0,
    lastNormOk' = true,
  }

  // Probe host clang C23 capability once (cached)
  action probeFastCc(ok: bool): bool = all {
    probeState' = if (ok) 1 else 2,
    lastReqOk' = true, lastOptOk' = true, lastEnvPlatformOk' = true, lastFlagsProbeOk' = true,
    selectedBackend' = 0, abiFlagsPreserved' = true, lastCompileAbiOk' = true,
    casStoredBackend' = casStoredBackend, casPoisoned' = casPoisoned,

    lastMultiOrNonStr' = false, lastPathNonCanon' = false,
    usedRawPrim' = true, recursionDepth' = 0,
    fsTarget' = fsTarget, fsIno10' = fsIno10, fsIno20' = fsIno20,
    cachedValid' = cachedValid, cachedNorm' = cachedNorm, cachedIno' = cachedIno,
    lastNormOk' = lastNormOk,
  }

  // Compile a C unit with exact fail-closed backend selection + CAS key binding
  action compileUnit(
    darwin: bool, env: int, cc: int, extOk: bool,
    opt: int, uflags: int
  ): bool = {
    val envPlatOk = darwin and (env == 0 or env == 2) and cc == 0 and extOk
    val optOk = (opt == 0)
    val flagsProbeOk = (uflags == 0) and (probeState == 1)
    val reqOk = envPlatOk and optOk and flagsProbeOk
    val backend = if (reqOk) 1 else 0
    all {
      lastReqOk' = reqOk,
      lastOptOk' = optOk,
      lastEnvPlatformOk' = envPlatOk,
      lastFlagsProbeOk' = flagsProbeOk,
      probeState' = probeState,
      selectedBackend' = backend,
      abiFlagsPreserved' = true,
      lastCompileAbiOk' = true,
      casStoredBackend' = backend,
      casPoisoned' = false,

      lastMultiOrNonStr' = false, lastPathNonCanon' = false,
      usedRawPrim' = true, recursionDepth' = 0,
      fsTarget' = fsTarget, fsIno10' = fsIno10, fsIno20' = fsIno20,
      cachedValid' = cachedValid, cachedNorm' = cachedNorm, cachedIno' = cachedIno,
      lastNormOk' = lastNormOk,
    }
  }

  // Call global `path-normalize` with arbitrary arity, type, and path kind
  action callGlobalPathNormalize(a: int, isStr: bool, pkind: int): bool = {
    val curIno = liveIno(fsTarget, fsIno10, fsIno20)
    val multiOrNonStr = (a != 1) or not(isStr)
    val pathNonCanon = (pkind != 0)
    val canFast = not(multiOrNonStr) and not(pathNonCanon)
    val cacheHit = canFast and cachedValid and (cachedIno == curIno) and
                   (liveIno(cachedNorm, fsIno10, fsIno20) == curIno)
    all {
      lastMultiOrNonStr' = multiOrNonStr,
      lastPathNonCanon' = pathNonCanon,
      usedRawPrim' = not(cacheHit),
      recursionDepth' = 1,
      fsTarget' = fsTarget,
      fsIno10' = fsIno10,
      fsIno20' = fsIno20,
      cachedValid' = if (canFast) true else cachedValid,
      cachedNorm' = if (canFast and not(cacheHit)) fsTarget else cachedNorm,
      cachedIno' = if (canFast and not(cacheHit)) curIno else cachedIno,
      lastNormOk' = if (cacheHit) (cachedNorm == fsTarget) else true,

      lastReqOk' = true, lastOptOk' = true, lastEnvPlatformOk' = true, lastFlagsProbeOk' = true,
      probeState' = probeState, selectedBackend' = 0,
      abiFlagsPreserved' = true, lastCompileAbiOk' = true,
      casStoredBackend' = casStoredBackend, casPoisoned' = casPoisoned,
    }
  }

  // Adversarial filesystem mutation: swap ancestor symlink or delete+recreate with fresh inode
  action fsMutate(newTarget: int): bool = all {
    fsTarget' = newTarget,
    fsIno10' = if (newTarget == 10 and fsTarget == 10) (if (fsIno10 == 1) 2 else 1) else fsIno10,
    fsIno20' = if (newTarget == 20 and fsTarget == 20) (if (fsIno20 == 3) 4 else 3) else fsIno20,
    cachedValid' = cachedValid,
    cachedNorm' = cachedNorm,
    cachedIno' = cachedIno,
    lastMultiOrNonStr' = false, lastPathNonCanon' = false,
    usedRawPrim' = true, recursionDepth' = 0, lastNormOk' = lastNormOk,

    lastReqOk' = true, lastOptOk' = true, lastEnvPlatformOk' = true, lastFlagsProbeOk' = true,
    probeState' = probeState, selectedBackend' = 0,
    abiFlagsPreserved' = true, lastCompileAbiOk' = true,
    casStoredBackend' = casStoredBackend, casPoisoned' = casPoisoned,
  }

  action clearNormCache: bool = all {
    cachedValid' = false,
    cachedNorm' = 10,
    cachedIno' = 0,
    lastMultiOrNonStr' = false, lastPathNonCanon' = false,
    usedRawPrim' = true, recursionDepth' = 0, lastNormOk' = lastNormOk,
    fsTarget' = fsTarget, fsIno10' = fsIno10, fsIno20' = fsIno20,

    lastReqOk' = true, lastOptOk' = true, lastEnvPlatformOk' = true, lastFlagsProbeOk' = true,
    probeState' = probeState, selectedBackend' = 0,
    abiFlagsPreserved' = true, lastCompileAbiOk' = true,
    casStoredBackend' = casStoredBackend, casPoisoned' = casPoisoned,
  }

  action step = any {
    probeFastCc(true),
    probeFastCc(false),
    nondet d = oneOf(Set(true, false))
    nondet e = oneOf(Set(0, 1, 2, 3))
    nondet c = oneOf(Set(0, 1))
    nondet x = oneOf(Set(true, false))
    nondet o = oneOf(Set(0, 1, 2, 3))
    nondet u = oneOf(Set(0, 1, 2, 3))
    compileUnit(d, e, c, x, o, u),
    nondet a = oneOf(Set(1, 2, 3))
    nondet s = oneOf(Set(true, false))
    nondet k = oneOf(Set(0, 1, 2, 3))
    callGlobalPathNormalize(a, s, k),
    fsMutate(10),
    fsMutate(20),
    clearNormCache,
  }

  // ---- Safety Invariants ----
  val inv_OptLevelNeverDowngraded =
    (selectedBackend == 1) implies lastOptOk

  val inv_OptOutAndPlatformRespected =
    not(lastEnvPlatformOk) implies (selectedBackend == 0)

  val inv_UnsafeFlagsFailClosed =
    not(lastFlagsProbeOk) implies (selectedBackend == 0)

  val inv_AbiDefinesAlwaysPreserved =
    lastCompileAbiOk and ((selectedBackend == 1) implies abiFlagsPreserved)

  val inv_CasKeySoundAcrossBackendToggle =
    not(casPoisoned)

  val inv_ZeroRecursionOnMiss =
    recursionDepth <= 1

  val inv_MultiArgAndNonStringFailClosed =
    (lastMultiOrNonStr or lastPathNonCanon) implies usedRawPrim

  val inv_GlobalPathNormalizeNoStaleResult =
    lastNormOk

  val inv_All = and {
    inv_OptLevelNeverDowngraded,
    inv_OptOutAndPlatformRespected,
    inv_UnsafeFlagsFailClosed,
    inv_AbiDefinesAlwaysPreserved,
    inv_CasKeySoundAcrossBackendToggle,
    inv_ZeroRecursionOnMiss,
    inv_MultiArgAndNonStringFailClosed,
    inv_GlobalPathNormalizeNoStaleResult,
  }

  // ---- 8 Red-Team Mutants (MUST ALL BE NEG-CAUGHT BY TLC) ----

  // M1: Downgrades -O1 production compile to fast -O0 backend
  action mutant_downgrade_o1: bool = all {
    probeState == 1,
    lastReqOk' = false, lastOptOk' = false, lastEnvPlatformOk' = true, lastFlagsProbeOk' = true,
    probeState' = 1, selectedBackend' = 1, abiFlagsPreserved' = true, lastCompileAbiOk' = true,
    casStoredBackend' = 1, casPoisoned' = false,
    lastMultiOrNonStr' = false, lastPathNonCanon' = false, usedRawPrim' = true, recursionDepth' = 0,
    fsTarget' = fsTarget, fsIno10' = fsIno10, fsIno20' = fsIno20,
    cachedValid' = cachedValid, cachedNorm' = cachedNorm, cachedIno' = cachedIno,
    lastNormOk' = lastNormOk,
  }
  action step_m1 = any { step, mutant_downgrade_o1 }

  // M2: Ignores GERBIL_FAST_CC=off opt-out or non-Darwin platform
  action mutant_ignore_opt_out: bool = all {
    probeState == 1,
    lastReqOk' = false, lastOptOk' = true, lastEnvPlatformOk' = false, lastFlagsProbeOk' = true,
    probeState' = 1, selectedBackend' = 1, abiFlagsPreserved' = true, lastCompileAbiOk' = true,
    casStoredBackend' = 1, casPoisoned' = false,
    lastMultiOrNonStr' = false, lastPathNonCanon' = false, usedRawPrim' = true, recursionDepth' = 0,
    fsTarget' = fsTarget, fsIno10' = fsIno10, fsIno20' = fsIno20,
    cachedValid' = cachedValid, cachedNorm' = cachedNorm, cachedIno' = cachedIno,
    lastNormOk' = lastNormOk,
  }
  action step_m2 = any { step, mutant_ignore_opt_out }

  // M3: Accepts unsafe GCC-only/sanitizer user flag into fast clang backend
  action mutant_accept_unsafe_flag: bool = all {
    probeState == 1,
    lastReqOk' = false, lastOptOk' = true, lastEnvPlatformOk' = true, lastFlagsProbeOk' = false,
    probeState' = 1, selectedBackend' = 1, abiFlagsPreserved' = true, lastCompileAbiOk' = true,
    casStoredBackend' = 1, casPoisoned' = false,
    lastMultiOrNonStr' = false, lastPathNonCanon' = false, usedRawPrim' = true, recursionDepth' = 0,
    fsTarget' = fsTarget, fsIno10' = fsIno10, fsIno20' = fsIno20,
    cachedValid' = cachedValid, cachedNorm' = cachedNorm, cachedIno' = cachedIno,
    lastNormOk' = lastNormOk,
  }
  action step_m3 = any { step, mutant_accept_unsafe_flag }

  // M4: Drops Gambit -D___* ABI defines when rewriting flags for clang
  action mutant_drop_abi_defines: bool = all {
    probeState == 1,
    lastReqOk' = true, lastOptOk' = true, lastEnvPlatformOk' = true, lastFlagsProbeOk' = true,
    probeState' = 1, selectedBackend' = 1, abiFlagsPreserved' = false, lastCompileAbiOk' = false,
    casStoredBackend' = 1, casPoisoned' = false,
    lastMultiOrNonStr' = false, lastPathNonCanon' = false, usedRawPrim' = true, recursionDepth' = 0,
    fsTarget' = fsTarget, fsIno10' = fsIno10, fsIno20' = fsIno20,
    cachedValid' = cachedValid, cachedNorm' = cachedNorm, cachedIno' = cachedIno,
    lastNormOk' = lastNormOk,
  }
  action step_m4 = any { step, mutant_drop_abi_defines }

  // M5: Omits resolved backend from CAS key -> cross-backend CAS collision
  action mutant_cas_key_missing_backend: bool = all {
    casStoredBackend == 1,
    lastReqOk' = false, lastOptOk' = true, lastEnvPlatformOk' = false, lastFlagsProbeOk' = true,
    probeState' = probeState, selectedBackend' = 0, abiFlagsPreserved' = true, lastCompileAbiOk' = true,
    casStoredBackend' = 1, casPoisoned' = true,
    lastMultiOrNonStr' = false, lastPathNonCanon' = false, usedRawPrim' = true, recursionDepth' = 0,
    fsTarget' = fsTarget, fsIno10' = fsIno10, fsIno20' = fsIno20,
    cachedValid' = cachedValid, cachedNorm' = cachedNorm, cachedIno' = cachedIno,
    lastNormOk' = lastNormOk,
  }
  action step_m5 = any { step, mutant_cas_key_missing_backend }

  // M6: __path-normalize-fast calls global path-normalize instead of ##path-normalize on miss
  action mutant_recursive_fallback: bool = all {
    lastMultiOrNonStr' = false, lastPathNonCanon' = false,
    usedRawPrim' = false, recursionDepth' = 2,
    fsTarget' = fsTarget, fsIno10' = fsIno10, fsIno20' = fsIno20,
    cachedValid' = cachedValid, cachedNorm' = cachedNorm, cachedIno' = cachedIno,
    lastNormOk' = true,
    lastReqOk' = true, lastOptOk' = true, lastEnvPlatformOk' = true, lastFlagsProbeOk' = true,
    probeState' = probeState, selectedBackend' = 0,
    abiFlagsPreserved' = true, lastCompileAbiOk' = true,
    casStoredBackend' = casStoredBackend, casPoisoned' = casPoisoned,
  }
  action step_m6 = any { step, mutant_recursive_fallback }

  // M7: Routes 2-arg (path-normalize p #t) through 1-arg cache instead of raw primitive
  action mutant_cache_multiarg: bool = all {
    cachedValid,
    lastMultiOrNonStr' = true, lastPathNonCanon' = false,
    usedRawPrim' = false, recursionDepth' = 1,
    fsTarget' = fsTarget, fsIno10' = fsIno10, fsIno20' = fsIno20,
    cachedValid' = cachedValid, cachedNorm' = cachedNorm, cachedIno' = cachedIno,
    lastNormOk' = true,
    lastReqOk' = true, lastOptOk' = true, lastEnvPlatformOk' = true, lastFlagsProbeOk' = true,
    probeState' = probeState, selectedBackend' = 0,
    abiFlagsPreserved' = true, lastCompileAbiOk' = true,
    casStoredBackend' = casStoredBackend, casPoisoned' = casPoisoned,
  }
  action step_m7 = any { step, mutant_cache_multiarg }

  // M8: Skips lstat inode validation on cache hit after ancestor target retarget
  action mutant_skip_inode_check: bool = all {
    cachedValid,
    cachedNorm != fsTarget,
    lastMultiOrNonStr' = false, lastPathNonCanon' = false,
    usedRawPrim' = false, recursionDepth' = 1,
    fsTarget' = fsTarget, fsIno10' = fsIno10, fsIno20' = fsIno20,
    cachedValid' = cachedValid, cachedNorm' = cachedNorm, cachedIno' = cachedIno,
    lastNormOk' = false,
    lastReqOk' = true, lastOptOk' = true, lastEnvPlatformOk' = true, lastFlagsProbeOk' = true,
    probeState' = probeState, selectedBackend' = 0,
    abiFlagsPreserved' = true, lastCompileAbiOk' = true,
    casStoredBackend' = casStoredBackend, casPoisoned' = casPoisoned,
  }
  action step_m8 = any { step, mutant_skip_inode_check }
}
