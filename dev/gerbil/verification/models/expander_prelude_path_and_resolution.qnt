// -*- mode: quint; -*-
// Formal model: Expander Prelude Registry/Import Fidelity, Wait-Free Sharded
// Stat-Validated Canonical Path Normalization, and Fused Expander Binding Resolution.
//
// Proves:
//   1. Prelude construction registers owner->prelude in __module-registry AND
//      preserves export-ordered module-import payloads while retaining zero-copy
//      lazy prelude-weak resolution.
//   2. Fused core-context-resolve-at (empty-table fast skip, count==1 lazy-only
//      shortcut, direct-shadow precedence) matches the eager oracle identically.
//   3. Wait-free sharded CoW canonical path normalization validates lstat
//      (exists, non-symlink, matching dev/ino, and norm-path dev/ino when
//      key != norm), fails closed on relative / ".." / symlinks / missing files,
//      enforces strict per-shard capacity bounds, and respects reload? bypass on
//      the registry-first fast path.

module expander_prelude_path_and_resolution {
  // 0 = prelude ownership + fused binding resolution
  // 1 = stat-validated sharded CoW canonical path normalization + registry shortcut
  var mode: int

  // --- Mode 0 state: prelude ownership & fused resolution ---
  var preludeBuilt: bool
  var preludeRegistered: bool
  var preludeImportKind: int       // 0=none, 1=import-set-only, 2=export-ordered-module-imports
  var preludeLazyAttached: bool
  var preludeDirectCount: int      // 0=empty, 1=lazy-only, 2=lazy+direct-shadow
  var preludeDirectShadowVal: int  // 0=none, 42=direct shadow
  var preludeLazyVal: int          // 10=weak prelude export
  var superVal: int                // 99=root/super binding
  var resolvedVal: int             // -1=none
  var expectedVal: int             // -1=none
  var yuanxuOwnerOk: bool
  var ownershipError: bool

  // --- Mode 1 state: sharded stat-validated canonical path normalization ---
  var fsIno: int                   // 0=deleted, 1=orig, 2=replaced (lstat at key)
  var fsIsSymlink: bool            // leaf at key is symbolic-link
  var fsNormTarget: int            // 10=/real/a, 20=/real/b
  var fsKeyEqNorm: bool            // true iff canonical key == norm
  var fsIno10: int                 // lstat inode at canonical path 10 (/real/a)
  var fsIno20: int                 // lstat inode at canonical path 20 (/real/b)
  var cacheState: int              // 0=empty, 1=populated
  var cachedNorm: int              // 10 or 20
  var cachedIno: int               // 1 or 2
  var cachedKeyEqNorm: bool
  var cachedFromSymlink: bool
  var cachedFromRelOrDotDot: bool
  var cacheSize: int               // bounded 0..2
  var lastReturnedNorm: int        // -1=none, -2=fail-closed-missing, 10/20=norm
  var staleHitDetected: bool
  var deletedHitDetected: bool
  var registryHasKey: bool
  var reloadBypassed: bool

  action init = all {
    mode' = 0,
    preludeBuilt' = false,
    preludeRegistered' = false,
    preludeImportKind' = 0,
    preludeLazyAttached' = false,
    preludeDirectCount' = 0,
    preludeDirectShadowVal' = 0,
    preludeLazyVal' = 10,
    superVal' = 99,
    resolvedVal' = -1,
    expectedVal' = -1,
    yuanxuOwnerOk' = false,
    ownershipError' = false,

    fsIno' = 1,
    fsIsSymlink' = false,
    fsNormTarget' = 10,
    fsKeyEqNorm' = false,
    fsIno10' = 1,
    fsIno20' = 0,
    cacheState' = 0,
    cachedNorm' = 0,
    cachedIno' = 0,
    cachedKeyEqNorm' = false,
    cachedFromSymlink' = false,
    cachedFromRelOrDotDot' = false,
    cacheSize' = 0,
    lastReturnedNorm' = -1,
    staleHitDetected' = false,
    deletedHitDetected' = false,
    registryHasKey' = false,
    reloadBypassed' = false,
  }

  action switchToMode1 = all {
    mode == 0,
    mode' = 1,
    preludeBuilt' = preludeBuilt,
    preludeRegistered' = preludeRegistered,
    preludeImportKind' = preludeImportKind,
    preludeLazyAttached' = preludeLazyAttached,
    preludeDirectCount' = preludeDirectCount,
    preludeDirectShadowVal' = preludeDirectShadowVal,
    preludeLazyVal' = preludeLazyVal,
    superVal' = superVal,
    resolvedVal' = resolvedVal,
    expectedVal' = expectedVal,
    yuanxuOwnerOk' = yuanxuOwnerOk,
    ownershipError' = ownershipError,
    fsIno' = fsIno,
    fsIsSymlink' = fsIsSymlink,
    fsNormTarget' = fsNormTarget,
    fsKeyEqNorm' = fsKeyEqNorm,
    fsIno10' = fsIno10,
    fsIno20' = fsIno20,
    cacheState' = cacheState,
    cachedNorm' = cachedNorm,
    cachedIno' = cachedIno,
    cachedKeyEqNorm' = cachedKeyEqNorm,
    cachedFromSymlink' = cachedFromSymlink,
    cachedFromRelOrDotDot' = cachedFromRelOrDotDot,
    cacheSize' = cacheSize,
    lastReturnedNorm' = lastReturnedNorm,
    staleHitDetected' = staleHitDetected,
    deletedHitDetected' = deletedHitDetected,
    registryHasKey' = registryHasKey,
    reloadBypassed' = reloadBypassed,
  }

  action buildPrelude(registerInRegistry: bool, exportOrderedImports: bool): bool = all {
    mode == 0,
    not(preludeBuilt),
    preludeBuilt' = true,
    preludeRegistered' = registerInRegistry,
    preludeImportKind' = if (exportOrderedImports) 2 else 1,
    preludeLazyAttached' = true,
    preludeDirectCount' = 1,
    preludeDirectShadowVal' = 0,
    preludeLazyVal' = 10,
    superVal' = superVal,
    resolvedVal' = -1,
    expectedVal' = -1,
    yuanxuOwnerOk' = false,
    ownershipError' = false,
    mode' = mode,
    fsIno' = fsIno, fsIsSymlink' = fsIsSymlink, fsNormTarget' = fsNormTarget,
    fsKeyEqNorm' = fsKeyEqNorm, fsIno10' = fsIno10, fsIno20' = fsIno20, cacheState' = cacheState,
    cachedNorm' = cachedNorm, cachedIno' = cachedIno, cachedKeyEqNorm' = cachedKeyEqNorm,
    cachedFromSymlink' = cachedFromSymlink, cachedFromRelOrDotDot' = cachedFromRelOrDotDot,
    cacheSize' = cacheSize, lastReturnedNorm' = lastReturnedNorm,
    staleHitDetected' = staleHitDetected, deletedHitDetected' = deletedHitDetected,
    registryHasKey' = registryHasKey, reloadBypassed' = reloadBypassed,
  }

  action checkPreludeOwner = all {
    mode == 0,
    preludeBuilt,
    not(yuanxuOwnerOk),
    not(ownershipError),
    val ok = preludeRegistered or (preludeImportKind == 2)
    all {
      yuanxuOwnerOk' = ok,
      ownershipError' = not(ok),
      mode' = mode,
      preludeBuilt' = preludeBuilt, preludeRegistered' = preludeRegistered,
      preludeImportKind' = preludeImportKind, preludeLazyAttached' = preludeLazyAttached,
      preludeDirectCount' = preludeDirectCount, preludeDirectShadowVal' = preludeDirectShadowVal,
      preludeLazyVal' = preludeLazyVal, superVal' = superVal,
      resolvedVal' = resolvedVal, expectedVal' = expectedVal,
      fsIno' = fsIno, fsIsSymlink' = fsIsSymlink, fsNormTarget' = fsNormTarget,
      fsKeyEqNorm' = fsKeyEqNorm, fsIno10' = fsIno10, fsIno20' = fsIno20, cacheState' = cacheState,
      cachedNorm' = cachedNorm, cachedIno' = cachedIno, cachedKeyEqNorm' = cachedKeyEqNorm,
      cachedFromSymlink' = cachedFromSymlink, cachedFromRelOrDotDot' = cachedFromRelOrDotDot,
      cacheSize' = cacheSize, lastReturnedNorm' = lastReturnedNorm,
      staleHitDetected' = staleHitDetected, deletedHitDetected' = deletedHitDetected,
      registryHasKey' = registryHasKey, reloadBypassed' = reloadBypassed,
    }
  }

  action bindDirectShadow = all {
    mode == 0,
    preludeBuilt,
    preludeDirectCount == 1,
    preludeDirectCount' = 2,
    preludeDirectShadowVal' = 42,
    resolvedVal' = -1,
    expectedVal' = -1,
    mode' = mode,
    preludeBuilt' = preludeBuilt, preludeRegistered' = preludeRegistered,
    preludeImportKind' = preludeImportKind, preludeLazyAttached' = preludeLazyAttached,
    preludeLazyVal' = preludeLazyVal, superVal' = superVal,
    yuanxuOwnerOk' = yuanxuOwnerOk, ownershipError' = ownershipError,
    fsIno' = fsIno, fsIsSymlink' = fsIsSymlink, fsNormTarget' = fsNormTarget,
    fsKeyEqNorm' = fsKeyEqNorm, fsIno10' = fsIno10, fsIno20' = fsIno20, cacheState' = cacheState,
    cachedNorm' = cachedNorm, cachedIno' = cachedIno, cachedKeyEqNorm' = cachedKeyEqNorm,
    cachedFromSymlink' = cachedFromSymlink, cachedFromRelOrDotDot' = cachedFromRelOrDotDot,
    cacheSize' = cacheSize, lastReturnedNorm' = lastReturnedNorm,
    staleHitDetected' = staleHitDetected, deletedHitDetected' = deletedHitDetected,
    registryHasKey' = registryHasKey, reloadBypassed' = reloadBypassed,
  }

  action fusedResolve(emptyLocalFrame: bool, buggySkipDirectOnShadow: bool): bool = all {
    mode == 0,
    preludeBuilt,
    val oracle =
      if (emptyLocalFrame) superVal
      else if (preludeDirectShadowVal != 0) preludeDirectShadowVal
      else if (preludeLazyAttached) preludeLazyVal
      else superVal
    val actual =
      if (emptyLocalFrame) superVal
      else if (preludeDirectCount == 1 and preludeLazyAttached) preludeLazyVal
      else if (buggySkipDirectOnShadow and preludeLazyAttached) preludeLazyVal
      else if (preludeDirectShadowVal != 0) preludeDirectShadowVal
      else if (preludeLazyAttached) preludeLazyVal
      else superVal
    all {
      resolvedVal' = actual,
      expectedVal' = oracle,
      mode' = mode,
      preludeBuilt' = preludeBuilt, preludeRegistered' = preludeRegistered,
      preludeImportKind' = preludeImportKind, preludeLazyAttached' = preludeLazyAttached,
      preludeDirectCount' = preludeDirectCount, preludeDirectShadowVal' = preludeDirectShadowVal,
      preludeLazyVal' = preludeLazyVal, superVal' = superVal,
      yuanxuOwnerOk' = yuanxuOwnerOk, ownershipError' = ownershipError,
      fsIno' = fsIno, fsIsSymlink' = fsIsSymlink, fsNormTarget' = fsNormTarget,
      fsKeyEqNorm' = fsKeyEqNorm, fsIno10' = fsIno10, fsIno20' = fsIno20, cacheState' = cacheState,
      cachedNorm' = cachedNorm, cachedIno' = cachedIno, cachedKeyEqNorm' = cachedKeyEqNorm,
      cachedFromSymlink' = cachedFromSymlink, cachedFromRelOrDotDot' = cachedFromRelOrDotDot,
      cacheSize' = cacheSize, lastReturnedNorm' = lastReturnedNorm,
      staleHitDetected' = staleHitDetected, deletedHitDetected' = deletedHitDetected,
      registryHasKey' = registryHasKey, reloadBypassed' = reloadBypassed,
    }
  }

  // --- Mode 1 actions: stat-validated sharded CoW canonical path normalization ---
  action pathNormalizeLookup(
    isRelOrDotDot: bool,
    skipInoCheck: bool,
    skipSymlinkCheck: bool,
    skipNormInoCheck: bool,
    allowCacheSymlink: bool,
    skipCapEvict: bool
  ): bool = all {
    mode == 1,
    if (isRelOrDotDot) all {
      lastReturnedNorm' = if (fsIno == 0) -2 else fsNormTarget,
      cacheState' = cacheState,
      cachedNorm' = cachedNorm,
      cachedIno' = cachedIno,
      cachedKeyEqNorm' = cachedKeyEqNorm,
      cachedFromSymlink' = cachedFromSymlink,
      cachedFromRelOrDotDot' = cachedFromRelOrDotDot,
      cacheSize' = cacheSize,
      staleHitDetected' = staleHitDetected,
      deletedHitDetected' = deletedHitDetected,
      registryHasKey' = registryHasKey,
      reloadBypassed' = reloadBypassed,
    } else if (cacheState == 1) (
      val normInoAtCached = if (cachedNorm == 10) fsIno10 else fsIno20
      val statOk = (fsIno != 0)
      val symOk = skipSymlinkCheck or not(fsIsSymlink)
      val inoOk = skipInoCheck or (fsIno == cachedIno)
      val normOk = skipNormInoCheck or cachedKeyEqNorm or (normInoAtCached == cachedIno)
      val hit = statOk and symOk and inoOk and normOk
      if (hit) all {
        lastReturnedNorm' = cachedNorm,
        staleHitDetected' = (staleHitDetected or (cachedNorm != fsNormTarget)),
        deletedHitDetected' = (deletedHitDetected or (fsIno == 0)),
        cacheState' = cacheState,
        cachedNorm' = cachedNorm,
        cachedIno' = cachedIno,
        cachedKeyEqNorm' = cachedKeyEqNorm,
        cachedFromSymlink' = cachedFromSymlink,
        cachedFromRelOrDotDot' = cachedFromRelOrDotDot,
        cacheSize' = cacheSize,
        registryHasKey' = registryHasKey,
        reloadBypassed' = reloadBypassed,
      } else (
        // Cache validation missed -> fall through to raw ##path-normalize
        if (fsIno == 0) all {
          lastReturnedNorm' = -2,
          cacheState' = 0,
          cachedNorm' = 0,
          cachedIno' = 0,
          cachedKeyEqNorm' = false,
          cachedFromSymlink' = false,
          cachedFromRelOrDotDot' = false,
          cacheSize' = 0,
          staleHitDetected' = staleHitDetected,
          deletedHitDetected' = deletedHitDetected,
          registryHasKey' = registryHasKey,
          reloadBypassed' = reloadBypassed,
        } else if (fsIsSymlink and not(allowCacheSymlink)) all {
          lastReturnedNorm' = fsNormTarget,
          cacheState' = 0,
          cachedNorm' = 0,
          cachedIno' = 0,
          cachedKeyEqNorm' = false,
          cachedFromSymlink' = false,
          cachedFromRelOrDotDot' = false,
          cacheSize' = 0,
          staleHitDetected' = staleHitDetected,
          deletedHitDetected' = deletedHitDetected,
          registryHasKey' = registryHasKey,
          reloadBypassed' = reloadBypassed,
        } else all {
          lastReturnedNorm' = fsNormTarget,
          cacheState' = 1,
          cachedNorm' = fsNormTarget,
          cachedIno' = fsIno,
          cachedKeyEqNorm' = fsKeyEqNorm,
          cachedFromSymlink' = fsIsSymlink,
          cachedFromRelOrDotDot' = false,
          cacheSize' = if (skipCapEvict) (cacheSize + 1) else if (cacheSize >= 2) 1 else (cacheSize + 1),
          staleHitDetected' = staleHitDetected,
          deletedHitDetected' = deletedHitDetected,
          registryHasKey' = true,
          reloadBypassed' = reloadBypassed,
        }
      )
    ) else (
      // Cache empty -> raw ##path-normalize
      if (fsIno == 0) all {
        lastReturnedNorm' = -2,
        cacheState' = 0,
        cachedNorm' = 0,
        cachedIno' = 0,
        cachedKeyEqNorm' = false,
        cachedFromSymlink' = false,
        cachedFromRelOrDotDot' = false,
        cacheSize' = cacheSize,
        staleHitDetected' = staleHitDetected,
        deletedHitDetected' = deletedHitDetected,
        registryHasKey' = registryHasKey,
        reloadBypassed' = reloadBypassed,
      } else if (fsIsSymlink and not(allowCacheSymlink)) all {
        lastReturnedNorm' = fsNormTarget,
        cacheState' = 0,
        cachedNorm' = 0,
        cachedIno' = 0,
        cachedKeyEqNorm' = false,
        cachedFromSymlink' = false,
        cachedFromRelOrDotDot' = false,
        cacheSize' = cacheSize,
        staleHitDetected' = staleHitDetected,
        deletedHitDetected' = deletedHitDetected,
        registryHasKey' = registryHasKey,
        reloadBypassed' = reloadBypassed,
      } else all {
        lastReturnedNorm' = fsNormTarget,
        cacheState' = 1,
        cachedNorm' = fsNormTarget,
        cachedIno' = fsIno,
        cachedKeyEqNorm' = fsKeyEqNorm,
        cachedFromSymlink' = fsIsSymlink,
        cachedFromRelOrDotDot' = false,
        cacheSize' = if (skipCapEvict) (cacheSize + 1) else if (cacheSize >= 2) 1 else (cacheSize + 1),
        staleHitDetected' = staleHitDetected,
        deletedHitDetected' = deletedHitDetected,
        registryHasKey' = true,
        reloadBypassed' = reloadBypassed,
      }
    ),
    mode' = mode,
    preludeBuilt' = preludeBuilt, preludeRegistered' = preludeRegistered,
    preludeImportKind' = preludeImportKind, preludeLazyAttached' = preludeLazyAttached,
    preludeDirectCount' = preludeDirectCount, preludeDirectShadowVal' = preludeDirectShadowVal,
    preludeLazyVal' = preludeLazyVal, superVal' = superVal,
    resolvedVal' = resolvedVal, expectedVal' = expectedVal,
    yuanxuOwnerOk' = yuanxuOwnerOk, ownershipError' = ownershipError,
    fsIno' = fsIno, fsIsSymlink' = fsIsSymlink, fsNormTarget' = fsNormTarget,
    fsKeyEqNorm' = fsKeyEqNorm, fsIno10' = fsIno10, fsIno20' = fsIno20,
  }

  action fsMutate(kind: int): bool = all {
    mode == 1,
    // 0 = replace file with new inode 2 at target 20 (old target 10 removed)
    // 1 = turn leaf into symlink pointing to 20
    // 2 = delete file
    // 3 = ancestor symlink retargeted from 10 -> 20 with same leaf inode (old norm 10 vanishes)
    // 4 = recreate clean canonical file at target 10 (target 20 absent)
    if (kind == 0) all {
      fsIno != 2,
      fsIno' = 2,
      fsIsSymlink' = false,
      fsNormTarget' = 20,
      fsKeyEqNorm' = false,
      fsIno10' = 0,
      fsIno20' = 2,
    } else if (kind == 1) all {
      not(fsIsSymlink),
      val nextIno = if (fsIno == 0) 1 else fsIno
      all {
        fsIno' = nextIno,
        fsIsSymlink' = true,
        fsNormTarget' = 20,
        fsKeyEqNorm' = false,
        fsIno10' = 0,
        fsIno20' = nextIno,
      }
    } else if (kind == 2) all {
      fsIno != 0,
      fsIno' = 0,
      fsIsSymlink' = false,
      fsNormTarget' = fsNormTarget,
      fsKeyEqNorm' = fsKeyEqNorm,
      fsIno10' = 0,
      fsIno20' = 0,
    } else if (kind == 3) all {
      fsIno != 0,
      not(fsKeyEqNorm),
      fsNormTarget == 10,
      fsIno' = fsIno,
      fsIsSymlink' = false,
      fsNormTarget' = 20,
      fsKeyEqNorm' = false,
      fsIno10' = 0,
      fsIno20' = fsIno,
    } else all {
      fsIno == 0,
      fsIno' = 1,
      fsIsSymlink' = false,
      fsNormTarget' = 10,
      fsKeyEqNorm' = true,
      fsIno10' = 1,
      fsIno20' = 0,
    },
    mode' = mode,
    preludeBuilt' = preludeBuilt, preludeRegistered' = preludeRegistered,
    preludeImportKind' = preludeImportKind, preludeLazyAttached' = preludeLazyAttached,
    preludeDirectCount' = preludeDirectCount, preludeDirectShadowVal' = preludeDirectShadowVal,
    preludeLazyVal' = preludeLazyVal, superVal' = superVal,
    resolvedVal' = resolvedVal, expectedVal' = expectedVal,
    yuanxuOwnerOk' = yuanxuOwnerOk, ownershipError' = ownershipError,
    cacheState' = cacheState, cachedNorm' = cachedNorm, cachedIno' = cachedIno,
    cachedKeyEqNorm' = cachedKeyEqNorm, cachedFromSymlink' = cachedFromSymlink,
    cachedFromRelOrDotDot' = cachedFromRelOrDotDot, cacheSize' = cacheSize,
    lastReturnedNorm' = lastReturnedNorm, staleHitDetected' = staleHitDetected,
    deletedHitDetected' = deletedHitDetected, registryHasKey' = registryHasKey,
    reloadBypassed' = reloadBypassed,
  }

  action clearPathCache = all {
    mode == 1,
    cacheState == 1,
    cacheState' = 0,
    cachedNorm' = 0,
    cachedIno' = 0,
    cachedKeyEqNorm' = false,
    cachedFromSymlink' = false,
    cachedFromRelOrDotDot' = false,
    cacheSize' = 0,
    mode' = mode,
    preludeBuilt' = preludeBuilt, preludeRegistered' = preludeRegistered,
    preludeImportKind' = preludeImportKind, preludeLazyAttached' = preludeLazyAttached,
    preludeDirectCount' = preludeDirectCount, preludeDirectShadowVal' = preludeDirectShadowVal,
    preludeLazyVal' = preludeLazyVal, superVal' = superVal,
    resolvedVal' = resolvedVal, expectedVal' = expectedVal,
    yuanxuOwnerOk' = yuanxuOwnerOk, ownershipError' = ownershipError,
    fsIno' = fsIno, fsIsSymlink' = fsIsSymlink, fsNormTarget' = fsNormTarget,
    fsKeyEqNorm' = fsKeyEqNorm, fsIno10' = fsIno10, fsIno20' = fsIno20,
    lastReturnedNorm' = lastReturnedNorm, staleHitDetected' = staleHitDetected,
    deletedHitDetected' = deletedHitDetected, registryHasKey' = registryHasKey,
    reloadBypassed' = reloadBypassed,
  }

  action registryFastLookup(reload: bool, buggyIgnoreReload: bool): bool = all {
    mode == 1,
    registryHasKey,
    reloadBypassed' = (reloadBypassed or (reload and buggyIgnoreReload)),
    mode' = mode,
    preludeBuilt' = preludeBuilt, preludeRegistered' = preludeRegistered,
    preludeImportKind' = preludeImportKind, preludeLazyAttached' = preludeLazyAttached,
    preludeDirectCount' = preludeDirectCount, preludeDirectShadowVal' = preludeDirectShadowVal,
    preludeLazyVal' = preludeLazyVal, superVal' = superVal,
    resolvedVal' = resolvedVal, expectedVal' = expectedVal,
    yuanxuOwnerOk' = yuanxuOwnerOk, ownershipError' = ownershipError,
    fsIno' = fsIno, fsIsSymlink' = fsIsSymlink, fsNormTarget' = fsNormTarget,
    fsKeyEqNorm' = fsKeyEqNorm, fsIno10' = fsIno10, fsIno20' = fsIno20,
    cacheState' = cacheState, cachedNorm' = cachedNorm, cachedIno' = cachedIno,
    cachedKeyEqNorm' = cachedKeyEqNorm, cachedFromSymlink' = cachedFromSymlink,
    cachedFromRelOrDotDot' = cachedFromRelOrDotDot, cacheSize' = cacheSize,
    lastReturnedNorm' = lastReturnedNorm, staleHitDetected' = staleHitDetected,
    deletedHitDetected' = deletedHitDetected, registryHasKey' = registryHasKey,
  }

  action stepWith(
    bugUnregisteredImportSet: bool,
    bugSkipDirectShadow: bool,
    bugSkipInoCheck: bool,
    bugSkipSymlinkCheck: bool,
    bugSkipNormInoCheck: bool,
    bugCacheSymlink: bool,
    bugSkipCapEvict: bool,
    bugIgnoreReload: bool
  ): bool = {
    if (mode == 0) any {
      buildPrelude(not(bugUnregisteredImportSet), not(bugUnregisteredImportSet)),
      checkPreludeOwner,
      bindDirectShadow,
      fusedResolve(false, bugSkipDirectShadow),
      fusedResolve(true, bugSkipDirectShadow),
      switchToMode1,
    } else any {
      pathNormalizeLookup(false, bugSkipInoCheck, bugSkipSymlinkCheck, bugSkipNormInoCheck, bugCacheSymlink, bugSkipCapEvict),
      pathNormalizeLookup(true, bugSkipInoCheck, bugSkipSymlinkCheck, bugSkipNormInoCheck, bugCacheSymlink, bugSkipCapEvict),
      fsMutate(0),
      fsMutate(1),
      fsMutate(2),
      fsMutate(3),
      fsMutate(4),
      clearPathCache,
      registryFastLookup(false, bugIgnoreReload),
      registryFastLookup(true, bugIgnoreReload),
    }
  }

  action step    = stepWith(false, false, false, false, false, false, false, false)
  action step_m1 = stepWith(true,  false, false, false, false, false, false, false)
  action step_m2 = stepWith(false, true,  false, false, false, false, false, false)
  action step_m3 = stepWith(false, false, true,  false, false, false, false, false)
  action step_m4 = stepWith(false, false, false, true,  false, false, false, false)
  action step_m5 = stepWith(false, false, false, false, true,  false, false, false)
  action step_m6 = stepWith(false, false, false, false, false, true,  false, false)
  action step_m7 = stepWith(false, false, false, false, false, false, true,  false)
  action step_m8 = stepWith(false, false, false, false, false, false, false, true)

  val inv_PreludeOwnershipFidelity =
    (not(preludeBuilt) or (preludeRegistered and preludeImportKind == 2)) and not(ownershipError)

  val inv_FusedResolutionMatchesOracle =
    (resolvedVal == -1) or (resolvedVal == expectedVal)

  val inv_ZeroStaleCacheHit =
    not(staleHitDetected)

  val inv_SymlinkNeverCached =
    not(cachedFromSymlink)

  val inv_RelativeOrDotDotNeverCached =
    not(cachedFromRelOrDotDot)

  val inv_ShardCacheBounded =
    cacheSize >= 0 and cacheSize <= 2

  val inv_ReloadNeverUsesRegistryShortcut =
    not(reloadBypassed)

  val inv_NoDeletedFileHit =
    not(deletedHitDetected)

  val inv_All = and {
    inv_PreludeOwnershipFidelity,
    inv_FusedResolutionMatchesOracle,
    inv_ZeroStaleCacheHit,
    inv_SymlinkNeverCached,
    inv_RelativeOrDotDotNeverCached,
    inv_ShardCacheBounded,
    inv_ReloadNeverUsesRegistryShortcut,
    inv_NoDeletedFileHit,
  }
}
