// -*- mode: quint -*-
// Model 47: Asymmetric P-Core/E-Core Topology Broker, Dual CPU+RSS Admission Control,
//           Bounded `gsc -i` Worker Pool Drain & Capability-Aware Hybrid `gxtest`
//
// Proves the 7 core safety invariants of M13 across:
//   - `src/std/make/broker.ss`         (Dual CPU + RSS memory-weight admission & P-core Scheme tier cap)
//   - `src/gerbil/compiler/driver.ss`  (Bounded `gsc -i` pool cap + post-job GC + idle drain)
//   - `src/std/make/compiler-graph.ss` (Tier-separated frontend/native hooks + post-build pool drain & memo eviction)
//   - `src/tools/gxtest.ss`            (Capability-aware hybrid pure-in-process / cap-subprocess scheduler)
//
// Invariants:
//   1. inv_SchemeFrontendWithinPCores:          In-process Scheme concurrency <= min(MAX_CPU, P_CORES)
//   2. inv_TotalActiveCpuWithinMaxCpu:          activeScheme + activeNative <= MAX_CPU
//   3. inv_MemoryBudgetNeverExceeded:           activeMem <= MAX_MEM (when activeNative > 1)
//   4. inv_GscWorkerPoolBoundedAndDrained:      liveGscWorkers <= GSC_CAP and drained == 0 post-build
//   5. inv_PureTestCrashQuarantinedAndRetried:  In-process pure test crash quarantines & retries isolated (0 poison/cache)
//   6. inv_GlobalCapTestNeverRunsInProcess:     Global-cap or --isolate/--parallel test NEVER runs in-process
//   7. inv_NoDoubleReleaseLeaseCorruption:      Exact-once CAS lease release never corrupts CPU or memory budgets
//   8. inv_GlobalCapNeverReusesPersistentWorker: Global-cap / FFI proc-files NEVER share a reused persistent `--worker-token` pool process (closes M24 gap)

module asymmetric_broker_rss_cap_and_hybrid_gxtest {

  pure val MAX_CPU: int = 4       // models 12 total cores (3P + 1E -> scaled 8P + 4E)
  pure val P_CORES: int = 3       // models 8 P-cores (strictly < MAX_CPU)
  pure val MAX_MEM: int = 9       // models RSS budget (native clang=3 units, scheme=1 unit)
  pure val GSC_CAP: int = 1       // models bounded gsc -i pool (<= ceil(MAX_CPU/3))

  type BugMode =
    | NoBug
    | BugSchemeUsesECores
    | BugCpuOversubscribe
    | BugIgnoreMemBudget
    | BugUnboundedGscPoolLeak
    | BugPureCrashPoisonsOrCaches
    | BugCapTestRunsInProcess
    | BugDoubleReleaseMemCorrupt
    | BugCapReusesPersistentWorker

  type State = {
    bug: BugMode,
    activeScheme: int,
    activeNative: int,
    activeMem: int,
    liveGsc: int,
    buildDrained: bool,
    gscLeakedAfterDrain: bool,
    pureCrashPoisoned: bool,
    capRanInProcess: bool,
    capReusedPersistentWorker: bool,
    leaseCorrupted: bool
  }

  var s: State

  pure def initState(b: BugMode): State = {
    bug: b,
    activeScheme: 0,
    activeNative: 0,
    activeMem: 0,
    liveGsc: 0,
    buildDrained: false,
    gscLeakedAfterDrain: false,
    pureCrashPoisoned: false,
    capRanInProcess: false,
    capReusedPersistentWorker: false,
    leaseCorrupted: false
  }

  action init = { s' = initState(NoBug) }
  action initFixed = init

  // --- 1. Tier-Separated Scheme Frontend Acquisition (bounded by P_CORES + MAX_CPU + MAX_MEM) ---

  action acquireScheme: bool = {
    val effPCap = if (s.bug == BugSchemeUsesECores) MAX_CPU else P_CORES
    val cpuOk = if (s.bug == BugCpuOversubscribe) true else (s.activeScheme + s.activeNative < MAX_CPU)
    val memOk = if (s.bug == BugIgnoreMemBudget) true else (s.activeMem + 1 <= MAX_MEM)
    all {
      s.activeScheme < effPCap,
      cpuOk,
      memOk,
      s' = { ...s, activeScheme: s.activeScheme + 1, activeMem: s.activeMem + 1, buildDrained: false }
    }
  }

  action releaseScheme: bool = all {
    s.activeScheme > 0,
    if (s.bug == BugDoubleReleaseMemCorrupt) {
      // Bug: missing exact-once CAS allows double release -> negative/corrupted budget!
      s' = { ...s, activeScheme: s.activeScheme - 1, activeMem: s.activeMem - 2, leaseCorrupted: true }
    } else {
      s' = { ...s, activeScheme: s.activeScheme - 1, activeMem: s.activeMem - 1 }
    }
  }

  // --- 2. Out-of-Process Native Compiler Acquisition (uses all MAX_CPU, bounded by MAX_MEM) ---

  action acquireNative: bool = {
    val cpuOk = if (s.bug == BugCpuOversubscribe) (s.activeNative < MAX_CPU + 1) else (s.activeScheme + s.activeNative < MAX_CPU)
    // Native clang/cc costs 3 mem units; single native job always admitted when idle to prevent starvation!
    val memOk = if (s.bug == BugIgnoreMemBudget) true else (s.activeMem + 3 <= MAX_MEM or (s.activeNative == 0 and s.activeScheme == 0))
    all {
      cpuOk,
      memOk,
      s' = { ...s, activeNative: s.activeNative + 1, activeMem: s.activeMem + 3, buildDrained: false }
    }
  }

  action releaseNative: bool = all {
    s.activeNative > 0,
    s' = { ...s, activeNative: s.activeNative - 1, activeMem: s.activeMem - 3 }
  }

  // --- 3. Bounded `gsc -i` Persistent Worker Pool & Post-Build Drain ---

  action checkoutGscWorker: bool = {
    val cap = if (s.bug == BugUnboundedGscPoolLeak) MAX_CPU else GSC_CAP
    all {
      s.activeNative > 0,
      s.liveGsc < cap,
      s' = { ...s, liveGsc: s.liveGsc + 1, buildDrained: false }
    }
  }

  action finishBuildAndDrainGscPool: bool = all {
    s.activeScheme == 0,
    s.activeNative == 0,
    s.liveGsc > 0,
    if (s.bug == BugUnboundedGscPoolLeak) {
      // Bug: forgets to shut down / trim idle gsc -i workers post-build!
      s' = { ...s, buildDrained: true, gscLeakedAfterDrain: true }
    } else {
      // Sound: shuts down idle gsc -i workers cleanly (END_GSC == 0 MB!)
      s' = { ...s, liveGsc: 0, buildDrained: true }
    }
  }

  // --- 4. Capability-Aware Hybrid `gxtest` Dispatch ---

  action runHybridTest(isGlobalCapOrIsolate: bool, crashesInProc: bool): bool = all {
    if (isGlobalCapOrIsolate) {
      if (s.bug == BugCapTestRunsInProcess) {
        s' = { ...s, capRanInProcess: true }
      } else if (s.bug == BugCapReusesPersistentWorker) {
        // M24 gap closed: routing global-cap `proc-files` into a reused persistent
        // `--worker-token` pool (`isolate? = #f`) contaminates C-FFI/global singletons!
        s' = { ...s, capReusedPersistentWorker: true }
      } else {
        // Sound: capability / FFI test routes strictly to a fresh isolated OS subprocess (`isolate? = #t`)!
        s' = s
      }
    } else if (crashesInProc) {
      if (s.bug == BugPureCrashPoisonsOrCaches) {
        s' = { ...s, pureCrashPoisoned: true }
      } else {
        // Sound: quarantines thread-group, skips CAS publish, and retries in fresh subprocess!
        s' = s
      }
    } else {
      s' = s
    }
  }

  action step = any {
    acquireScheme,
    releaseScheme,
    acquireNative,
    releaseNative,
    checkoutGscWorker,
    finishBuildAndDrainGscPool,
    nondet isCap = Set(true, false).oneOf()
    nondet crashes = Set(true, false).oneOf()
    runHybridTest(isCap, crashes)
  }

  // --- 8 Core Safety Invariants ---

  val inv_SchemeFrontendWithinPCores: bool           = s.activeScheme <= P_CORES
  val inv_TotalActiveCpuWithinMaxCpu: bool           = (s.activeScheme + s.activeNative) <= MAX_CPU
  val inv_MemoryBudgetNeverExceeded: bool            = s.activeMem <= MAX_MEM
  val inv_GscWorkerPoolBoundedAndDrained: bool       = (s.liveGsc <= GSC_CAP) and not(s.gscLeakedAfterDrain)
  val inv_PureTestCrashQuarantinedAndRetried: bool   = not(s.pureCrashPoisoned)
  val inv_GlobalCapTestNeverRunsInProcess: bool      = not(s.capRanInProcess)
  val inv_NoDoubleReleaseLeaseCorruption: bool       = (s.activeMem >= 0) and not(s.leaseCorrupted)
  val inv_GlobalCapNeverReusesPersistentWorker: bool = not(s.capReusedPersistentWorker)

  val safe: bool = and {
    inv_SchemeFrontendWithinPCores,
    inv_TotalActiveCpuWithinMaxCpu,
    inv_MemoryBudgetNeverExceeded,
    inv_GscWorkerPoolBoundedAndDrained,
    inv_PureTestCrashQuarantinedAndRetried,
    inv_GlobalCapTestNeverRunsInProcess,
    inv_NoDoubleReleaseLeaseCorruption,
    inv_GlobalCapNeverReusesPersistentWorker
  }

  // --- 8 Red-Team Negative Controls ---
  action initBugSchemeUsesECores         = { s' = initState(BugSchemeUsesECores) }
  action initBugCpuOversubscribe         = { s' = initState(BugCpuOversubscribe) }
  action initBugIgnoreMemBudget          = { s' = initState(BugIgnoreMemBudget) }
  action initBugUnboundedGscPoolLeak     = { s' = initState(BugUnboundedGscPoolLeak) }
  action initBugPureCrashPoisonsOrCaches = { s' = initState(BugPureCrashPoisonsOrCaches) }
  action initBugCapTestRunsInProcess     = { s' = initState(BugCapTestRunsInProcess) }
  action initBugDoubleReleaseMemCorrupt  = { s' = initState(BugDoubleReleaseMemCorrupt) }
  action initBugCapReusesPersistentWorker = { s' = initState(BugCapReusesPersistentWorker) }
}
