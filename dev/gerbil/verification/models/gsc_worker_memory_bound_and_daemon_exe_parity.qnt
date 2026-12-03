// Model 57 (M23): Unified gsc -i Worker Native GAMBOPT Heap Ceiling,
// Post-GC Live-Heap High-Watermark Self-Recycle, and Full-Workspace
// B7_WorkspaceDaemon Executable Build Parity.
//
// Proves:
//   1. Single-source canonical `worker-heap-cap-kb` / `worker-gambopt` in
//      `gerbil/compiler/base.ss` bounds every `gsc -i` worker process via
//      native Gambit `GAMBOPT` (`512 MB <= cap <= 2048 MB`, reserving 25%
//      host headroom) while strictly preserving explicit user heap caps.
//   2. Any persistent `gsc -i` worker whose post-GC live+nonmovable heap
//      exceeds its 50% high-watermark (or whose job count reaches max-jobs)
//      is immediately closed and reaped — NEVER returned to `+gsc-worker-pool+`.
//   3. `B7_WorkspaceDaemon` builds BOTH modules and `exe-specs` atomically
//      within the same epoch, caches clean NO-OP results only when both
//      modules and executables match the current source version, and
//      invalidates the O(1) fast-path cache immediately on any source edit.
module gsc_worker_memory_bound_and_daemon_exe_parity {

  pure val POOL_CAP: int = 2
  pure val MAX_JOBS: int = 2
  pure val HOST_MEM_MB: int = 4096
  pure val USER_CAP_MB: int = 1024
  pure val MAX_VER: int = 2

  pure def derivedCapMb(hostMb: int, slots: int): int = {
    val s = if (slots < 1) 1 else slots
    val share = (hostMb * 3) / (s * 4)
    if (share < 512) 512 else if (share > 2048) 2048 else share
  }

  pure def watermarkMb(capMb: int): int = capMb / 2

  type State = {
    // Bug injection flags (false in initFixed, exactly one true per red-team control)
    bugUnboundedGsc: bool,
    bugClobberUserCap: bool,
    bugPoolBloatedWorker: bool,
    bugPoolMaxJobsWorker: bool,
    bugExceedPoolCap: bool,
    bugDaemonDropsExes: bool,
    bugStaleExeFastCache: bool,

    // Persistent gsc -i worker pool state
    liveWorkers: int,
    pooledWorkers: int,
    workerCapMb: int,
    workerUserOverride: bool,
    workerConfigured: bool,
    pooledBloated: bool,
    pooledOverMaxJobs: bool,
    recycledCount: int,

    // B7_WorkspaceDaemon module + exe build & O(1) fast-path state
    daemonHasExes: bool,
    sourceVer: int,
    daemonEpoch: int,
    builtModVer: int,
    builtExeVer: int,
    fastCacheEpoch: int,
    fastCacheExeVer: int,
    lastAttachBypassed: bool
  }

  var s: State

  pure def baseState: State = {
    bugUnboundedGsc: false,
    bugClobberUserCap: false,
    bugPoolBloatedWorker: false,
    bugPoolMaxJobsWorker: false,
    bugExceedPoolCap: false,
    bugDaemonDropsExes: false,
    bugStaleExeFastCache: false,

    liveWorkers: 0,
    pooledWorkers: 0,
    workerCapMb: 0,
    workerUserOverride: false,
    workerConfigured: false,
    pooledBloated: false,
    pooledOverMaxJobs: false,
    recycledCount: 0,

    daemonHasExes: true,
    sourceVer: 0,
    daemonEpoch: 1,
    builtModVer: -1,
    builtExeVer: -1,
    fastCacheEpoch: -1,
    fastCacheExeVer: -1,
    lastAttachBypassed: false
  }

  action initFixed = all { s' = baseState }
  action init = all { s' = baseState }

  // 7 Adversarial Red-Team Initializers (each activates 1 bug class)
  action initBugUnboundedGscWorker = all { s' = { ...baseState, bugUnboundedGsc: true } }
  action initBugClobberUserGscCap = all { s' = { ...baseState, bugClobberUserCap: true } }
  action initBugPoolBloatedGscWorker = all { s' = { ...baseState, bugPoolBloatedWorker: true } }
  action initBugPoolMaxJobsGscWorker = all { s' = { ...baseState, bugPoolMaxJobsWorker: true } }
  action initBugExceedGscPoolCap = all { s' = { ...baseState, bugExceedPoolCap: true } }
  action initBugDaemonDropsExes = all { s' = { ...baseState, bugDaemonDropsExes: true } }
  action initBugStaleExeFastCache = all { s' = { ...baseState, bugStaleExeFastCache: true } }

  // Action 1: Spawn a persistent gsc -i worker with canonical worker-heap-cap-kb or user cap.
  action spawnGscWorker = all {
    (s.liveWorkers < POOL_CAP) or (s.bugExceedPoolCap and s.liveWorkers == POOL_CAP),
    nondet hasUser = Set(false, true).oneOf()
    val derived = derivedCapMb(HOST_MEM_MB, POOL_CAP)
    val effCap =
      if (s.bugUnboundedGsc) 0
      else if (hasUser and s.bugClobberUserCap) 512
      else if (hasUser) USER_CAP_MB
      else derived
    s' = {
      ...s,
      liveWorkers: s.liveWorkers + 1,
      workerCapMb: effCap,
      workerUserOverride: hasUser,
      workerConfigured: true
    }
  }

  // Action 2: Complete a compile-file-to-target job on a checked-out gsc -i worker.
  // Post-GC live+nonmovable heap is checked against 50% watermark; jobs checked against MAX_JOBS.
  action completeGscJob = all {
    s.liveWorkers > s.pooledWorkers,
    s.workerConfigured,
    nondet bloated = Set(false, true).oneOf()
    nondet hitMaxJobs = Set(false, true).oneOf()
    val wm = watermarkMb(if (s.workerCapMb > 0) s.workerCapMb else 512)
    val postGcMb = if (bloated) wm + 128 else 96
    val overWm = postGcMb > wm
    val shouldRecycle =
      (overWm and not(s.bugPoolBloatedWorker)) or
      (hitMaxJobs and not(s.bugPoolMaxJobsWorker))
    if (shouldRecycle) all {
      s' = {
        ...s,
        liveWorkers: s.liveWorkers - 1,
        recycledCount: if (overWm and s.recycledCount < 2) s.recycledCount + 1 else s.recycledCount
      }
    } else all {
      s' = {
        ...s,
        pooledWorkers: s.pooledWorkers + 1,
        pooledBloated: s.pooledBloated or overWm,
        pooledOverMaxJobs: s.pooledOverMaxJobs or hitMaxJobs
      }
    }
  }

  // Action 3: Checkout an idle pooled gsc -i worker for reuse.
  action checkoutPooledWorker = all {
    s.pooledWorkers > 0,
    s' = {
      ...s,
      pooledWorkers: s.pooledWorkers - 1
    }
  }

  // Action 4: Edit a workspace source file -> advances epoch & invalidates O(1) fast cache.
  action editSource = all {
    s.sourceVer < MAX_VER,
    s' = {
      ...s,
      sourceVer: s.sourceVer + 1,
      daemonEpoch: s.daemonEpoch + 1,
      fastCacheEpoch: if (s.bugStaleExeFastCache) s.fastCacheEpoch else -1,
      fastCacheExeVer: if (s.bugStaleExeFastCache) s.fastCacheExeVer else -1,
      lastAttachBypassed: false
    }
  }

  // Action 5: B7_WorkspaceDaemon builds modules + exe-specs atomically for current epoch.
  action daemonBuildFull = all {
    val nextExeVer =
      if (not(s.daemonHasExes)) s.builtExeVer
      else if (s.bugDaemonDropsExes) s.builtExeVer
      else s.sourceVer
    s' = {
      ...s,
      builtModVer: s.sourceVer,
      builtExeVer: nextExeVer,
      fastCacheEpoch: s.daemonEpoch,
      fastCacheExeVer: nextExeVer,
      lastAttachBypassed: false
    }
  }

  // Action 6: CLI override (--no-daemon / custom flags) bypasses daemon without corrupting cache.
  action cliOverrideBypass = all {
    s' = { ...s, lastAttachBypassed: true }
  }

  action step = any {
    spawnGscWorker,
    completeGscJob,
    checkoutPooledWorker,
    editSource,
    daemonBuildFull,
    cliOverrideBypass
  }

  // ---- Safety Invariants ----

  val inv_SingleSourceGscHeapCapBounded =
    (not(s.workerConfigured) or s.workerUserOverride) or
    (s.workerCapMb == derivedCapMb(HOST_MEM_MB, POOL_CAP) and
     s.workerCapMb >= 512 and
     s.workerCapMb <= 2048)

  val inv_UserExplicitCapPreserved =
    (not(s.workerConfigured) or not(s.workerUserOverride)) or
    (s.workerCapMb == USER_CAP_MB)

  val inv_BloatedGscWorkerNeverPooled =
    not(s.pooledBloated) and
    not(s.pooledOverMaxJobs) and
    (s.pooledWorkers <= s.liveWorkers)

  val inv_PoolCapStrictlyRespected =
    (s.liveWorkers >= 0) and (s.liveWorkers <= POOL_CAP)

  val inv_DaemonExeBuildConsistentWithMods =
    (not(s.daemonHasExes) or (s.fastCacheEpoch < 0)) or
    (s.builtExeVer == s.builtModVer and
     s.builtExeVer == s.sourceVer and
     s.fastCacheExeVer == s.sourceVer)

  val inv_EditInvalidatesDaemonExeFastCache =
    (s.builtExeVer == s.sourceVer) or (s.fastCacheEpoch == -1)

  val inv_Model57All =
    inv_SingleSourceGscHeapCapBounded and
    inv_UserExplicitCapPreserved and
    inv_BloatedGscWorkerNeverPooled and
    inv_PoolCapStrictlyRespected and
    inv_DaemonExeBuildConsistentWithMods and
    inv_EditInvalidatesDaemonExeFastCache

  val safe = inv_Model57All
}
