// Parameterized Quint formal model (Model 42):
// Red-Team vs Blue-Team verification of M8:
//   - Incremental Per-Object (.c/.o) Content-Addressed Executable Cache in driver.ss + B5
//   - Transparent Read-Through & Write-Through Remote CAS Mirror in :std/make/cas
//   - Zero-Config Multi-Package Monorepo Auto-Discovery (`workspace-discover-packages`)
//
// Red-Team negative controls (all 7 must be caught by TLC):
//   1. initBug_ExeObjKeyIgnoresScmChange       (per-object cache ignores .scm content change -> stale .o linked!)
//   2. initBug_ExeObjKeyIgnoresCompilerFlags   (per-object cache ignores cc/link flags -> wrong ABI .o linked!)
//   3. initBug_ExeObjNonAtomicPairPublish      (publishes .o before .c -> gsc -link sees missing/mismatched .c!)
//   4. initBug_ExeObjTempCleanupMutatesCache   (private temp dir cleanup deletes live cache entry -> ENOENT!)
//   5. initBug_ReadThroughSkipRemoteVerify     (read-through pull skips SHA-256 -> poisons local CAS!)
//   6. initBug_WriteThroughManifestBeforeBlobs (write-through push publishes remote manifest before blobs!)
//   7. initBug_AutoDiscoverAcceptsCycle        (workspace auto-discovery skips cycle rejection -> deadlock!)

module exe_object_cas_and_readthrough_mirror {
  const N_WORKERS: int
  pure val WORKERS = 1.to(N_WORKERS)

  // Blob/object versions: 0=ABSENT, 1=V1, 2=V2, 3=TAMPERED
  type State = {
    // Per-object executable cache state (driver.ss + B5)
    scmVer: int,             // 1 or 2
    ccFlags: int,            // 1 or 2
    cacheCVer: int,          // 0=ABSENT, 1=V1, 2=V2
    cacheOVer: int,          // 0=ABSENT, 1=V1, 2=V2
    cacheFlags: int,         // flags stored with cached pair
    privateHasCopy: bool,
    exeLinked: bool,

    // Read-Through & Write-Through Remote CAS Mirror state
    localBlob: int,          // 0=ABSENT, 1=VALID, 3=TAMPERED
    localManifest: bool,
    remoteBlob: int,         // 0=ABSENT, 1=VALID, 3=TAMPERED
    remoteManifest: bool,

    // Auto-discovered multi-package workspace state
    discoveredHasCycle: bool,
    discoveredValidated: bool,
    discoveredAccepted: bool,

    // Red-Team fault switches
    bugObjIgnoresScm: bool,
    bugObjIgnoresFlags: bool,
    bugObjNonAtomicPair: bool,
    bugTempDeletesCache: bool,
    bugReadThroughNoVerify: bool,
    bugWriteThroughManFirst: bool,
    bugDiscoverSkipsCycle: bool,

    // Safety violation latches
    staleExeObjScmSeen: bool,
    staleExeObjFlagsSeen: bool,
    brokenExeObjPairSeen: bool,
    cacheClobberedByTempSeen: bool,
    readThroughPoisonedLocalSeen: bool,
    writeThroughDanglingRemoteSeen: bool,
    cycleAcceptedByDiscoverSeen: bool
  }

  var s: State

  pure def mkState(
    bObjScm: bool,
    bObjFlags: bool,
    bObjPair: bool,
    bTempClobber: bool,
    bRtNoVerify: bool,
    bWtManFirst: bool,
    bDiscCycle: bool
  ): State = {
    scmVer: 1,
    ccFlags: 1,
    // Seed valid V1 cached (.c, .o) pair from prior executable build
    cacheCVer: 1,
    cacheOVer: 1,
    cacheFlags: 1,
    privateHasCopy: false,
    exeLinked: false,
    // Seed remote mirror with valid artifact; local starts empty (cold read-through test)
    localBlob: 0,
    localManifest: false,
    remoteBlob: 1,
    remoteManifest: true,
    discoveredHasCycle: false,
    discoveredValidated: false,
    discoveredAccepted: false,
    bugObjIgnoresScm: bObjScm,
    bugObjIgnoresFlags: bObjFlags,
    bugObjNonAtomicPair: bObjPair,
    bugTempDeletesCache: bTempClobber,
    bugReadThroughNoVerify: bRtNoVerify,
    bugWriteThroughManFirst: bWtManFirst,
    bugDiscoverSkipsCycle: bDiscCycle,
    staleExeObjScmSeen: false,
    staleExeObjFlagsSeen: false,
    brokenExeObjPairSeen: false,
    cacheClobberedByTempSeen: false,
    readThroughPoisonedLocalSeen: false,
    writeThroughDanglingRemoteSeen: false,
    cycleAcceptedByDiscoverSeen: false
  }

  action initFixed = { s' = mkState(false, false, false, false, false, false, false) }
  action initBug_ExeObjKeyIgnoresScmChange = { s' = mkState(true, false, false, false, false, false, false) }
  action initBug_ExeObjKeyIgnoresCompilerFlags = { s' = mkState(false, true, false, false, false, false, false) }
  action initBug_ExeObjNonAtomicPairPublish = { s' = mkState(false, false, true, false, false, false, false) }
  action initBug_ExeObjTempCleanupMutatesCache = { s' = mkState(false, false, false, true, false, false, false) }
  action initBug_ReadThroughSkipRemoteVerify = { s' = mkState(false, false, false, false, true, false, false) }
  action initBug_WriteThroughManifestBeforeBlobs = { s' = mkState(false, false, false, false, false, true, false) }
  action initBug_AutoDiscoverAcceptsCycle = { s' = mkState(false, false, false, false, false, false, true) }

  // 1. Mutate inputs (edit .scm, switch flags, tamper remote, introduce cycle)
  action editScmToV2 = all {
    s.scmVer == 1,
    not(s.exeLinked),
    s' = { ...s, scmVer: 2 }
  }

  action switchCcFlags = all {
    s.ccFlags == 1,
    not(s.exeLinked),
    s' = { ...s, ccFlags: 2 }
  }

  action tamperRemoteMirror = all {
    s.remoteBlob == 1,
    not(s.localManifest),
    s' = { ...s, remoteBlob: 3 }
  }

  action clearRemoteForWriteThrough = all {
    s.remoteManifest,
    not(s.localManifest),
    s' = { ...s, remoteBlob: 0, remoteManifest: false, localBlob: 1, localManifest: true }
  }

  action injectDiscoveredCycle = all {
    not(s.discoveredValidated),
    not(s.discoveredHasCycle),
    s' = { ...s, discoveredHasCycle: true }
  }

  // 2. Per-Object (.c, .o) Executable Cache Lookup / Compile / Atomic Pair Commit
  action exeObjLookupOrBuild(w: int): bool = all {
    not(s.exeLinked),
    val pairPresent = (s.cacheCVer != 0) and (s.cacheOVer != 0)
    val scmOk = s.bugObjIgnoresScm or (s.cacheCVer == s.scmVer and s.cacheOVer == s.scmVer)
    val flagsOk = s.bugObjIgnoresFlags or (s.cacheFlags == s.ccFlags)
    if (pairPresent and scmOk and flagsOk) {
      // Cache hit -> copy into private temp dir & link
      val badScm = (s.cacheOVer != s.scmVer)
      val badFlags = (s.cacheFlags != s.ccFlags)
      val brokenPair = (s.cacheCVer != s.cacheOVer)
      s' = {
        ...s,
        privateHasCopy: true,
        exeLinked: true,
        staleExeObjScmSeen: s.staleExeObjScmSeen or badScm,
        staleExeObjFlagsSeen: s.staleExeObjFlagsSeen or badFlags,
        brokenExeObjPairSeen: s.brokenExeObjPairSeen or brokenPair
      }
    } else {
      // Cache miss -> compile .c and .o, then publish pair atomically (.c FIRST, then .o!)
      if (s.bugObjNonAtomicPair) {
        // BUG: publishes new .o while leaving old/missing .c visible!
        s' = {
          ...s,
          cacheOVer: s.scmVer,
          cacheFlags: s.ccFlags,
          privateHasCopy: true,
          exeLinked: true,
          brokenExeObjPairSeen: s.brokenExeObjPairSeen or (s.cacheCVer != s.scmVer)
        }
      } else {
        // SAFE: atomic commit of .c first, then .o, keeping cacheCVer == cacheOVer always!
        s' = {
          ...s,
          cacheCVer: s.scmVer,
          cacheOVer: s.scmVer,
          cacheFlags: s.ccFlags,
          privateHasCopy: true,
          exeLinked: true
        }
      }
    }
  }

  // Cleanup private temp dir after link: MUST NEVER delete or corrupt immutable object cache!
  action cleanupPrivateTempDir = all {
    s.privateHasCopy,
    if (s.bugTempDeletesCache) {
      s' = {
        ...s,
        privateHasCopy: false,
        cacheCVer: 0,
        cacheOVer: 0,
        cacheClobberedByTempSeen: true
      }
    } else {
      s' = { ...s, privateHasCopy: false }
    }
  }

  // 3. Transparent Read-Through CAS Lookup (local miss -> zero-trust pull from remote!)
  action readThroughLookup(w: int): bool = all {
    not(s.localManifest),
    s.remoteManifest,
    if (s.remoteBlob == 3) {
      if (s.bugReadThroughNoVerify) {
        s' = { ...s, localBlob: 3, localManifest: true, readThroughPoisonedLocalSeen: true }
      } else {
        // Zero-trust SHA-256 verification rejects tampered remote blob cleanly!
        s' = s
      }
    } else if (s.remoteBlob == 1) {
      s' = { ...s, localBlob: 1, localManifest: true }
    } else {
      s' = s
    }
  }

  // 4. Transparent Write-Through CAS Publish (local publish -> blobs-before-manifest push to remote!)
  action writeThroughPublish(w: int): bool = all {
    s.localManifest,
    s.localBlob == 1,
    not(s.remoteManifest),
    if (s.bugWriteThroughManFirst) {
      s' = {
        ...s,
        remoteManifest: true,
        writeThroughDanglingRemoteSeen: s.writeThroughDanglingRemoteSeen or (s.remoteBlob != 1)
      }
    } else {
      // SAFE: commits remote blob atomically FIRST, then remote manifest!
      s' = { ...s, remoteBlob: 1, remoteManifest: true }
    }
  }

  // 5. Auto-Discovered Monorepo Workspace Validation
  action validateAutoDiscoveredWorkspace = all {
    not(s.discoveredValidated),
    if (s.discoveredHasCycle) {
      if (s.bugDiscoverSkipsCycle) {
        s' = { ...s, discoveredValidated: true, discoveredAccepted: true, cycleAcceptedByDiscoverSeen: true }
      } else {
        s' = { ...s, discoveredValidated: true, discoveredAccepted: false }
      }
    } else {
      s' = { ...s, discoveredValidated: true, discoveredAccepted: true }
    }
  }

  action step = any {
    editScmToV2,
    switchCcFlags,
    tamperRemoteMirror,
    clearRemoteForWriteThrough,
    injectDiscoveredCycle,
    cleanupPrivateTempDir,
    validateAutoDiscoveredWorkspace,
    nondet w = oneOf(WORKERS)
    any {
      exeObjLookupOrBuild(w),
      readThroughLookup(w),
      writeThroughPublish(w)
    }
  }

  val inv_ExeObjKeyIncludesScmAndFlagsAndAbi =
    not(s.staleExeObjScmSeen) and not(s.staleExeObjFlagsSeen)
  val inv_ExeObjAtomicPairCommit =
    not(s.brokenExeObjPairSeen) and (s.cacheCVer == s.cacheOVer)
  val inv_ExeObjCacheIsolatedFromTempCleanup =
    not(s.cacheClobberedByTempSeen)
  val inv_ReadThroughPullVerifiesBeforeLocalCommit =
    not(s.readThroughPoisonedLocalSeen) and (s.localBlob != 3)
  val inv_WriteThroughPushBlobsBeforeManifest =
    not(s.writeThroughDanglingRemoteSeen)
  val inv_AutoDiscoveredWorkspaceAcyclicAndComplete =
    not(s.cycleAcceptedByDiscoverSeen)

  val safe =
    inv_ExeObjKeyIncludesScmAndFlagsAndAbi and
    inv_ExeObjAtomicPairCommit and
    inv_ExeObjCacheIsolatedFromTempCleanup and
    inv_ReadThroughPullVerifiesBeforeLocalCommit and
    inv_WriteThroughPushBlobsBeforeManifest and
    inv_AutoDiscoveredWorkspaceAcyclicAndComplete
}

module exe_object_cas_and_readthrough_mirror_w2 {
  import exe_object_cas_and_readthrough_mirror(N_WORKERS = 2).*
}

module exe_object_cas_and_readthrough_mirror_w24 {
  import exe_object_cas_and_readthrough_mirror(N_WORKERS = 24).*
}
