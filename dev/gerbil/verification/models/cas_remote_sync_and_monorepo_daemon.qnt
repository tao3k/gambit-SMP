// Parameterized Quint formal model (Model 41):
// Red-Team vs Blue-Team verification of M7:
//   - Zero-Trust Shared/Remote Binary Cache Sync (cas-push-manifest! / cas-pull-manifest!)
//   - Parallel compile-exe Synchronous Drain before CAS Publication
//   - Multi-Package Monorepo Daemon (B7_WorkspaceDaemon over B8_WorkspaceGraph multi-root watch)
//
// Red-Team negative controls (all 7 must be caught by TLC):
//   1. initBug_RemotePushManifestBeforeBlobs  (publishes remote manifest before blobs -> dangling remote ref!)
//   2. initBug_RemotePullSkipDigestVerify     (accepts tampered remote blob without SHA-256 check -> local corruption!)
//   3. initBug_RemotePullPublishBeforeBlobs   (publishes local manifest before pulled blobs commit -> broken local CAS!)
//   4. initBug_MonorepoWatchMissesSecondRoot  (watcher only watches pkgA, misses edit in pkgB -> stale fast-path hit!)
//   5. initBug_PublishExeBeforeParallelDrain  (publishes exe CAS before execute-pending-compile-jobs! finishes -> partial CAS!)
//   6. initBug_MonorepoDaemonNoFlock          (second monorepo daemon starts without exclusive flock -> split-brain!)
//   7. initBug_RemoteEvictBreaksLocalLease    (local pull skips copying blob under lease, references remote directly -> ENOENT!)

module cas_remote_sync_and_monorepo_daemon {
  const N_WORKERS: int
  pure val WORKERS = 1.to(N_WORKERS)

  // Blob state: 0=ABSENT, 1=VALID, 2=TAMPERED
  type State = {
    // Local CAS vs Remote Shared Mirror CAS
    localBlob: int,          // 0=ABSENT, 1=VALID, 2=TAMPERED
    localManifest: bool,
    localPulledCopy: bool,   // true if local holds its own independent copy (not remote symlink)
    remoteBlob: int,         // 0=ABSENT, 1=VALID, 2=TAMPERED
    remoteManifest: bool,
    remoteEvicted: bool,

    // Parallel compile-exe DAG state
    exeJobsPending: int,     // 0=DONE/NONE, 1=OBJ_RUNNING, 2=LINK_PENDING
    exeBinaryReady: bool,
    exePublishedCas: bool,

    // Monorepo multi-root Daemon state (watches pkgA AND pkgB under ONE flock)
    daemonOwners: int,       // active flock owners (must stay <= 1)
    pkgAEdited: bool,
    pkgBEdited: bool,
    monorepoEpoch: int,      // 1 or 2
    fastBuiltEpoch: int,     // seeded = 1

    // Red-Team fault switches
    bugPushManifestFirst: bool,
    bugPullSkipVerify: bool,
    bugPullManifestFirst: bool,
    bugMissPkgBWatch: bool,
    bugPublishBeforeDrain: bool,
    bugNoFlock: bool,
    bugRefRemoteDirectly: bool,

    // Violation latches
    danglingRemoteManifestSeen: bool,
    corruptedLocalCasSeen: bool,
    danglingLocalManifestSeen: bool,
    staleMonorepoFastHitSeen: bool,
    partialExePublishSeen: bool,
    splitBrainMonorepoSeen: bool,
    remoteEvictBrokeLocalSeen: bool
  }

  var s: State

  pure def mkState(
    bPushManFirst: bool,
    bPullNoVerify: bool,
    bPullManFirst: bool,
    bMissPkgB: bool,
    bPubEarly: bool,
    bNoFlock: bool,
    bRefRemote: bool
  ): State = {
    localBlob: 1,            // local starts with a valid built artifact ready to push (or can reset for pull)
    localManifest: true,
    localPulledCopy: true,
    remoteBlob: 0,
    remoteManifest: false,
    remoteEvicted: false,
    exeJobsPending: 2,       // parallel compile-exe DAG submitted, not yet drained
    exeBinaryReady: false,
    exePublishedCas: false,
    daemonOwners: 1,
    pkgAEdited: false,
    pkgBEdited: false,
    monorepoEpoch: 1,
    fastBuiltEpoch: 1,
    bugPushManifestFirst: bPushManFirst,
    bugPullSkipVerify: bPullNoVerify,
    bugPullManifestFirst: bPullManFirst,
    bugMissPkgBWatch: bMissPkgB,
    bugPublishBeforeDrain: bPubEarly,
    bugNoFlock: bNoFlock,
    bugRefRemoteDirectly: bRefRemote,
    danglingRemoteManifestSeen: false,
    corruptedLocalCasSeen: false,
    danglingLocalManifestSeen: false,
    staleMonorepoFastHitSeen: false,
    partialExePublishSeen: false,
    splitBrainMonorepoSeen: false,
    remoteEvictBrokeLocalSeen: false
  }

  action initFixed = { s' = mkState(false, false, false, false, false, false, false) }
  action initBug_RemotePushManifestBeforeBlobs = { s' = mkState(true, false, false, false, false, false, false) }
  action initBug_RemotePullSkipDigestVerify = { s' = mkState(false, true, false, false, false, false, false) }
  action initBug_RemotePullPublishBeforeBlobs = { s' = mkState(false, false, true, false, false, false, false) }
  action initBug_MonorepoWatchMissesSecondRoot = { s' = mkState(false, false, false, true, false, false, false) }
  action initBug_PublishExeBeforeParallelDrain = { s' = mkState(false, false, false, false, true, false, false) }
  action initBug_MonorepoDaemonNoFlock = { s' = mkState(false, false, false, false, false, true, false) }
  action initBug_RemoteEvictBreaksLocalLease = { s' = mkState(false, false, false, false, false, false, true) }

  // 1. Remote Push: MUST write blobs atomically BEFORE publishing remote manifest!
  action pushBlobToRemote(w: int): bool = all {
    s.localBlob == 1,
    s.remoteBlob == 0,
    s' = { ...s, remoteBlob: 1, remoteEvicted: false }
  }

  action pushManifestToRemote(w: int): bool = all {
    s.localManifest,
    not(s.remoteManifest),
    (s.remoteBlob == 1) or s.bugPushManifestFirst,
    val dangling = (s.remoteBlob != 1)
    s' = {
      ...s,
      remoteManifest: true,
      danglingRemoteManifestSeen: s.danglingRemoteManifestSeen or dangling
    }
  }

  // 2. Adversary tampers with remote blob OR remote GC evicts remote blob;
  //    or fresh cold developer machine clears local CAS to pull from remote!
  action tamperRemoteBlob = all {
    s.remoteBlob == 1,
    s' = { ...s, remoteBlob: 2 }
  }

  action clearLocalForColdPull = all {
    s.remoteManifest,
    s.localManifest,
    s' = { ...s, localBlob: 0, localManifest: false, localPulledCopy: false }
  }

  // 3. Zero-Trust Remote Pull: MUST verify SHA-256 of every blob BEFORE committing locally,
  //    commit local blob copy FIRST, and publish local manifest LAST!
  action pullFromRemote(w: int): bool = all {
    s.remoteManifest,
    not(s.localManifest),
    if (s.bugPullManifestFirst) {
      // BUG: writes local manifest before local blob exists!
      s' = {
        ...s,
        localManifest: true,
        danglingLocalManifestSeen: s.danglingLocalManifestSeen or (s.localBlob != 1)
      }
    } else if (s.remoteBlob == 2) {
      // Tampered remote blob!
      if (s.bugPullSkipVerify) {
        s' = { ...s, localBlob: 2, localManifest: true, localPulledCopy: true, corruptedLocalCasSeen: true }
      } else {
        // Zero-trust SHA-256 mismatch -> reject cleanly, local CAS untouched!
        s' = s
      }
    } else if (s.remoteBlob == 1) {
      if (s.bugRefRemoteDirectly) {
        // BUG: references remote directly without materializing local copy!
        s' = { ...s, localBlob: 1, localManifest: true, localPulledCopy: false }
      } else {
        // SAFE: verified SHA-256 -> atomic local blob copy -> atomic local manifest!
        s' = { ...s, localBlob: 1, localManifest: true, localPulledCopy: true }
      }
    } else {
      s' = s
    }
  }

  action remoteGcEvict = all {
    s.remoteBlob != 0,
    not(s.remoteEvicted),
    val brokeLocal = s.localManifest and not(s.localPulledCopy)
    s' = {
      ...s,
      remoteBlob: 0,
      remoteManifest: false,
      remoteEvicted: true,
      remoteEvictBrokeLocalSeen: s.remoteEvictBrokeLocalSeen or brokeLocal
    }
  }

  // 4. Parallel compile-exe DAG drain -> CAS publish
  action drainParallelExeJobs = all {
    s.exeJobsPending > 0,
    val nextPend = s.exeJobsPending - 1
    s' = {
      ...s,
      exeJobsPending: nextPend,
      exeBinaryReady: (nextPend == 0)
    }
  }

  action publishExeToCas(w: int): bool = all {
    not(s.exePublishedCas),
    s.exeBinaryReady or s.bugPublishBeforeDrain,
    val partial = not(s.exeBinaryReady)
    s' = {
      ...s,
      exePublishedCas: true,
      partialExePublishSeen: s.partialExePublishSeen or partial
    }
  }

  // 5. Monorepo Multi-Root Daemon (watches BOTH pkgA and pkgB under ONE exclusive flock)
  action editPkgB = all {
    not(s.pkgBEdited),
    s.monorepoEpoch < 3,
    s' = { ...s, pkgBEdited: true }
  }

  action monorepoDaemonFastRpc = all {
    if (s.bugMissPkgBWatch) {
      // BUG: watcher only watches pkgA, misses pkgB edit -> hits stale fast-path!
      val hit = (s.monorepoEpoch == s.fastBuiltEpoch)
      s' = {
        ...s,
        staleMonorepoFastHitSeen: s.staleMonorepoFastHitSeen or (hit and s.pkgBEdited)
      }
    } else {
      // SAFE: multi-root kqueue/inotify polls BOTH pkgA and pkgB -> bumps epoch!
      if (s.pkgAEdited or s.pkgBEdited) {
        s' = { ...s, monorepoEpoch: s.monorepoEpoch + 1, pkgAEdited: false, pkgBEdited: false }
      } else {
        s' = s
      }
    }
  }

  action startSecondMonorepoDaemon(w: int): bool = all {
    s.daemonOwners == 1,
    if (s.bugNoFlock) {
      s' = { ...s, daemonOwners: 2, splitBrainMonorepoSeen: true }
    } else {
      // Exclusive flock LOCK_EX rejects second daemon cleanly!
      s' = s
    }
  }

  action step = any {
    tamperRemoteBlob,
    clearLocalForColdPull,
    remoteGcEvict,
    drainParallelExeJobs,
    editPkgB,
    monorepoDaemonFastRpc,
    nondet w = oneOf(WORKERS)
    any {
      pushBlobToRemote(w),
      pushManifestToRemote(w),
      pullFromRemote(w),
      publishExeToCas(w),
      startSecondMonorepoDaemon(w)
    }
  }

  val inv_RemotePushBlobsBeforeManifest = not(s.danglingRemoteManifestSeen)
  val inv_RemotePullVerifiesEveryBlobDigest = not(s.corruptedLocalCasSeen) and (s.localBlob != 2)
  val inv_RemotePullAtomicManifestLast = not(s.danglingLocalManifestSeen)
  val inv_MonorepoWatchTracksAllPkgRoots = not(s.staleMonorepoFastHitSeen)
  val inv_ParallelExeDrainBeforeCasPublish = not(s.partialExePublishSeen)
  val inv_MonorepoDaemonSingleOwnerFlock = not(s.splitBrainMonorepoSeen) and (s.daemonOwners <= 1)
  val inv_RemoteGcRespectsLocalMaterialization = not(s.remoteEvictBrokeLocalSeen)

  val safe =
    inv_RemotePushBlobsBeforeManifest and
    inv_RemotePullVerifiesEveryBlobDigest and
    inv_RemotePullAtomicManifestLast and
    inv_MonorepoWatchTracksAllPkgRoots and
    inv_ParallelExeDrainBeforeCasPublish and
    inv_MonorepoDaemonSingleOwnerFlock and
    inv_RemoteGcRespectsLocalMaterialization
}

module cas_remote_sync_and_monorepo_daemon_w2 {
  import cas_remote_sync_and_monorepo_daemon(N_WORKERS = 2).*
}

module cas_remote_sync_and_monorepo_daemon_w24 {
  import cas_remote_sync_and_monorepo_daemon(N_WORKERS = 24).*
}
