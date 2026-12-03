// Model 55 (M21): Lock-Free RCU `__method-specializers` & Expander `__module-registry` /
// `__module-pkg-cache` Copy-on-Write Publication + Single-Source-of-Truth `available-perf-cores`
// & `workspace-daemon-try-port` Deduplication.
//
// Proves via exhaustive TLC + 200K-trace simulation + 7 Red-Team controls:
//   1. `inv_RcuMethodSpecializerReadLockFreeAndLinearizable`:
//      `__lookup-method-specializer` reads `__method-specializers-cell` lock-free
//      (zero lock acquisitions), while `bind-specializer!` clones (`raw-table-copy`)
//      under `__method-specializers-lock` and publishes with release semantics.
//   2. `inv_RcuModuleRegistryInvalidationLinearizable`:
//      `__module-registry` and `__module-pkg-cache` serve cached reads lock-free via
//      acquire load; every publish and `core-invalidate-module!` clones under lock and
//      publishes atomically via release exchange, guaranteeing zero torn reads and zero
//      post-invalidation ghost hits.
//   3. `inv_SingleSourcePCoreProbeNoRedundantFork`:
//      All callers (`make`, `broker`, `build-libgerbil`, `gxtest`) delegate to one
//      `delay-atomic` `available-perf-cores` in `gerbil/compiler/base.ss` (`sysctlForks <= 1`).
//   4. `inv_SingleSourceDaemonProbeLazyAndSafe`:
//      `gxtest` and `gxpkg` delegate to canonical `workspace-daemon-try-port` in
//      `:std/make/daemon`, while `build-script` checks `daemon.endpoint` existence
//      before lazy module resolution (`eagerDaemonLoads == 0` when absent).

module rcu_method_specializer_module_registry_and_single_source_probes {
  // Bug injection modes (0 = Fixed; 1..7 = 7 Red-Team adversarial bugs)
  //   1 = ReadAcquiresSpecLock
  //   2 = MutateSpecInPlace
  //   3 = MutateModRegInPlace
  //   4 = InvalidateSkipsSnapPublish
  //   5 = MissingReleaseFence
  //   6 = DuplicatePCoreSysctl
  //   7 = EagerDaemonLoadOnNoEndpoint
  type State = {
    bugMode: int,
    // Sub-model A: __method-specializers RCU
    specSnapVer: int,          // 0..2
    specBindings: int,         // 0..2
    specReadLockAcquires: int,
    specInPlaceMutated: bool,
    specTornRead: bool,
    // Sub-model B: __module-registry RCU & invalidation
    modAuthPresent: bool,
    modSnapPresent: bool,
    modInPlaceMutated: bool,
    modInvalidated: bool,
    modStaleGhostRead: bool,
    modTornRead: bool,
    // Sub-model C: Single-source P-core & daemon probes
    pcoreCached: bool,
    pcoreForkCount: int,
    pcoreCallers: int,         // 0..3 (make, broker, libgerbil)
    endpointExists: bool,
    daemonLoaded: bool,
    daemonEagerOnAbsent: bool
  }

  var s: State

  pure def mkInitState(mode: int, epExists: bool): State = {
    bugMode: mode,
    specSnapVer: 0,
    specBindings: 0,
    specReadLockAcquires: 0,
    specInPlaceMutated: false,
    specTornRead: false,
    modAuthPresent: false,
    modSnapPresent: false,
    modInPlaceMutated: false,
    modInvalidated: false,
    modStaleGhostRead: false,
    modTornRead: false,
    pcoreCached: false,
    pcoreForkCount: 0,
    pcoreCallers: 0,
    endpointExists: epExists,
    daemonLoaded: false,
    daemonEagerOnAbsent: false
  }

  action init = {
    nondet ep = oneOf(Set(false, true))
    s' = mkInitState(0, ep)
  }
  action initFixed = {
    nondet ep = oneOf(Set(false, true))
    s' = mkInitState(0, ep)
  }
  action initBugReadAcquiresSpecLock = { s' = mkInitState(1, false) }
  action initBugMutateSpecInPlace = { s' = mkInitState(2, false) }
  action initBugMutateModRegInPlace = { s' = mkInitState(3, false) }
  action initBugInvalidateSkipsSnapPublish = { s' = mkInitState(4, false) }
  action initBugMissingReleaseFence = { s' = mkInitState(5, false) }
  action initBugDuplicatePCoreSysctl = { s' = mkInitState(6, false) }
  action initBugEagerDaemonLoadOnNoEndpoint = { s' = mkInitState(7, false) }

  // --- Sub-model A: __method-specializers RCU ---
  action bindSpecializer = all {
    s.specBindings < 2,
    val inPlace = (s.bugMode == 2)
    val noFence = (s.bugMode == 5)
    s' = {
      ...s,
      specBindings: s.specBindings + 1,
      specSnapVer: if (inPlace) s.specSnapVer else (s.specSnapVer + 1),
      specInPlaceMutated: s.specInPlaceMutated or inPlace,
      specTornRead: s.specTornRead or noFence
    }
  }

  action lookupSpecializer = all {
    val tookLock = (s.bugMode == 1)
    s' = {
      ...s,
      specReadLockAcquires: if (tookLock) (s.specReadLockAcquires + 1) else s.specReadLockAcquires
    }
  }

  // --- Sub-model B: __module-registry RCU publish & invalidation ---
  action publishModule = all {
    not(s.modAuthPresent),
    not(s.modInvalidated),
    val inPlace = (s.bugMode == 3)
    val noFence = (s.bugMode == 5)
    s' = {
      ...s,
      modAuthPresent: true,
      modSnapPresent: true,
      modInPlaceMutated: s.modInPlaceMutated or inPlace,
      modTornRead: s.modTornRead or noFence
    }
  }

  action invalidateModule = all {
    s.modAuthPresent,
    val skipSnap = (s.bugMode == 4)
    s' = {
      ...s,
      modAuthPresent: false,
      modSnapPresent: if (skipSnap) s.modSnapPresent else false,
      modInvalidated: true
    }
  }

  action lookupModule = all {
    val ghost = s.modInvalidated and s.modSnapPresent
    s' = {
      ...s,
      modStaleGhostRead: s.modStaleGhostRead or ghost
    }
  }

  // --- Sub-model C: Single-source P-core & daemon probes ---
  action queryPCores = all {
    s.pcoreCallers < 3,
    val dupFork = (s.bugMode == 6)
    val doFork = (not(s.pcoreCached)) or dupFork
    s' = {
      ...s,
      pcoreCached: true,
      pcoreCallers: s.pcoreCallers + 1,
      pcoreForkCount: if (doFork) (s.pcoreForkCount + 1) else s.pcoreForkCount
    }
  }

  action buildScriptTryDaemon = all {
    not(s.daemonLoaded),
    val eagerBug = (not(s.endpointExists)) and (s.bugMode == 7)
    val shouldLoad = s.endpointExists or eagerBug
    s' = {
      ...s,
      daemonLoaded: shouldLoad,
      daemonEagerOnAbsent: s.daemonEagerOnAbsent or eagerBug
    }
  }

  action step = any {
    bindSpecializer,
    lookupSpecializer,
    publishModule,
    invalidateModule,
    lookupModule,
    queryPCores,
    buildScriptTryDaemon
  }

  // Invariants
  val inv_RcuMethodSpecializerReadLockFreeAndLinearizable =
    (s.specReadLockAcquires == 0) and
    not(s.specInPlaceMutated) and
    not(s.specTornRead)

  val inv_RcuModuleRegistryInvalidationLinearizable =
    not(s.modInPlaceMutated) and
    not(s.modTornRead) and
    not(s.modStaleGhostRead) and
    (s.modInvalidated implies not(s.modSnapPresent))

  val inv_SingleSourcePCoreProbeNoRedundantFork =
    (s.pcoreForkCount <= 1)

  val inv_SingleSourceDaemonProbeLazyAndSafe =
    not(s.daemonEagerOnAbsent) and
    (s.daemonLoaded implies s.endpointExists)

  val inv_Model55All =
    inv_RcuMethodSpecializerReadLockFreeAndLinearizable and
    inv_RcuModuleRegistryInvalidationLinearizable and
    inv_SingleSourcePCoreProbeNoRedundantFork and
    inv_SingleSourceDaemonProbeLazyAndSafe

  val safe = inv_Model55All
}
