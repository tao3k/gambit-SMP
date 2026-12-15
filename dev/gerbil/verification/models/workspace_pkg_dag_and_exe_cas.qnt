// Parameterized Quint formal model (Model 40):
// Red-Team vs Blue-Team verification of M6:
//   - B8_WorkspaceGraph: Multi-Package Parallel DAG & Cross-Package Early Cutoff
//   - B5 Executable CAS: (exe:)/(optimized-exe:)/(static-exe:) content-addressed binaries
//   - B7 Daemon O(1) Warm No-Op Fast-Path: epoch-pinned read-only RPC shortcut
//
// Topology modeled:
//   - Upstream library package A (exports interface `aIfaceVer` + runtime body `aBodyVer`)
//   - Downstream library package B (depends on A's interface `aIfaceVer`; exports `bIfaceVer`)
//   - Sibling independent package C (no deps -> runs in parallel with A under shared global broker!)
//   - Executable target E (depends on A's runtime body `aBodyVer`, exe flags `exeFlags`, ABI `compilerAbi`)
//   - Workspace daemon fast-path cache (`daemonBuiltEpoch`, `watchDirty`)
//
// Red-Team negative controls (all 7 must be caught by TLC):
//   1. initBug_BuildPkgBeforeDepReady          (starts pkg B before upstream pkg A completes!)
//   2. initBug_SkipCycleDetection              (accepts cyclic pkg DAG -> deadlock/livelock!)
//   3. initBug_CrossPkgCutoffIgnoresIfaceChange (pkg B cuts off despite pkg A interface change!)
//   4. initBug_ExeCasIgnoresRuntimeBody        (exe CAS hit ignores A's runtime body change -> stale binary!)
//   5. initBug_ExeCasIgnoresLinkFlags          (exe CAS hit ignores --release/--optimized flags -> wrong binary!)
//   6. initBug_DaemonFastPathIgnoresDirtyWatch (daemon O(1) no-op serves stale epoch despite dirty watch!)
//   7. initBug_PerPkgUnboundedBroker           (parallel pkgs bypass global CPU broker -> activeCpu > CPU_CAP!)

module workspace_pkg_dag_and_exe_cas {
  const N_WORKERS: int
  const CPU_CAP: int
  pure val WORKERS = 1.to(N_WORKERS)

  // Package status: 0=PENDING, 1=BUILDING, 2=BUILT, 3=FAILED
  type State = {
    // Workspace inputs (1=initial, 2=edited)
    aIfaceVer: int,
    aBodyVer: int,
    exeFlags: int,         // 1=default, 2=optimized/release
    compilerAbi: int,      // 1 or 2
    hasCycle: bool,
    cycleChecked: bool,
    cycleRejected: bool,

    // Multi-package parallel DAG execution state
    pkgAState: int,        // 0=PENDING, 1=BUILDING, 2=BUILT, 3=FAILED
    pkgBState: int,        // 0=PENDING, 1=BUILDING, 2=BUILT, 3=FAILED
    pkgCState: int,        // 0=PENDING, 1=BUILDING, 2=BUILT, 3=FAILED
    pkgAPubIface: int,     // published interface digest of A (0 if not built)
    pkgAPubBody: int,      // published runtime digest of A (0 if not built)
    pkgBSeenIface: int,    // interface digest B was built against (seeded = 1 from epoch 1)

    // Global B4 broker CPU accounting across all concurrent packages
    activeCpu: int,

    // Seeded Epoch-1 CAS entry for Executable E
    casExePresent: bool,
    casExeIface: int,
    casExeBody: int,
    casExeFlags: int,
    casExeAbi: int,
    exeBuilt: bool,

    // Warm daemon O(1) No-Op fast-path state
    daemonEpoch: int,       // current VFS epoch (1 or 2)
    daemonBuiltEpoch: int,  // last built clean epoch (seeded = 1)
    watchDirty: bool,       // kernel kqueue/inotify has pending FS edit

    // Red-Team fault switches
    bugBuildBeforeDep: bool,
    bugSkipCycleCheck: bool,
    bugBadPkgCutoff: bool,
    bugExeIgnoresBody: bool,
    bugExeIgnoresFlags: bool,
    bugFastPathIgnoresDirty: bool,
    bugBypassGlobalBroker: bool,

    // Safety violation latches
    depOrderViolation: bool,
    cycleDeadlockSeen: bool,
    stalePkgCutoffSeen: bool,
    staleExeBodyCasHit: bool,
    staleExeFlagsCasHit: bool,
    staleDaemonFastPathSeen: bool,
    brokerOversubSeen: bool,
    failedUpstreamLeakSeen: bool
  }

  var s: State

  pure def mkState(
    bDepOrder: bool,
    bSkipCycle: bool,
    bBadCutoff: bool,
    bExeBody: bool,
    bExeFlags: bool,
    bFastDirty: bool,
    bBypassBroker: bool
  ): State = {
    aIfaceVer: 1,
    aBodyVer: 1,
    exeFlags: 1,
    compilerAbi: 1,
    hasCycle: false,
    cycleChecked: false,
    cycleRejected: false,
    pkgAState: 0,
    pkgBState: 0,
    pkgCState: 0,
    pkgAPubIface: 0,
    pkgAPubBody: 0,
    pkgBSeenIface: 1,
    activeCpu: 0,
    casExePresent: true,
    casExeIface: 1,
    casExeBody: 1,
    casExeFlags: 1,
    casExeAbi: 1,
    exeBuilt: false,
    daemonEpoch: 1,
    daemonBuiltEpoch: 1,
    watchDirty: false,
    bugBuildBeforeDep: bDepOrder,
    bugSkipCycleCheck: bSkipCycle,
    bugBadPkgCutoff: bBadCutoff,
    bugExeIgnoresBody: bExeBody,
    bugExeIgnoresFlags: bExeFlags,
    bugFastPathIgnoresDirty: bFastDirty,
    bugBypassGlobalBroker: bBypassBroker,
    depOrderViolation: false,
    cycleDeadlockSeen: false,
    stalePkgCutoffSeen: false,
    staleExeBodyCasHit: false,
    staleExeFlagsCasHit: false,
    staleDaemonFastPathSeen: false,
    brokerOversubSeen: false,
    failedUpstreamLeakSeen: false
  }

  action initFixed = { s' = mkState(false, false, false, false, false, false, false) }
  action initBug_BuildPkgBeforeDepReady = { s' = mkState(true, false, false, false, false, false, false) }
  action initBug_SkipCycleDetection = { s' = mkState(false, true, false, false, false, false, false) }
  action initBug_CrossPkgCutoffIgnoresIfaceChange = { s' = mkState(false, false, true, false, false, false, false) }
  action initBug_ExeCasIgnoresRuntimeBody = { s' = mkState(false, false, false, true, false, false, false) }
  action initBug_ExeCasIgnoresLinkFlags = { s' = mkState(false, false, false, false, true, false, false) }
  action initBug_DaemonFastPathIgnoresDirtyWatch = { s' = mkState(false, false, false, false, false, true, false) }
  action initBug_PerPkgUnboundedBroker = { s' = mkState(false, false, false, false, false, false, true) }

  // 1. Mutate workspace inputs before build starts (simulating developer edit / flag switch / cycle config)
  action editAInterface = all {
    s.pkgAState == 0,
    s.aIfaceVer == 1,
    s' = { ...s, aIfaceVer: 2, aBodyVer: 2, watchDirty: true }
  }

  action editABodyOnly = all {
    s.pkgAState == 0,
    s.aBodyVer == 1,
    s' = { ...s, aBodyVer: 2, watchDirty: true }
  }

  action switchExeFlags = all {
    s.pkgAState == 0,
    s.exeFlags == 1,
    s' = { ...s, exeFlags: 2 }
  }

  action introducePkgCycle = all {
    not(s.cycleChecked),
    not(s.hasCycle),
    s.pkgAState == 0,
    s.pkgBState == 0,
    s.pkgCState == 0,
    s' = { ...s, hasCycle: true }
  }

  // 2. Deterministic cycle verification before scheduling DAG
  action verifyWorkspaceAcyclic = all {
    not(s.cycleChecked),
    if (s.hasCycle) {
      if (s.bugSkipCycleCheck) {
        s' = { ...s, cycleChecked: true, cycleRejected: false, cycleDeadlockSeen: true }
      } else {
        s' = { ...s, cycleChecked: true, cycleRejected: true }
      }
    } else {
      s' = { ...s, cycleChecked: true, cycleRejected: false }
    }
  }

  // 3. Parallel Package A and Sibling Package C acquire credit from SINGLE GLOBAL B4 Broker!
  action startPkgA(w: int): bool = all {
    s.cycleChecked,
    not(s.cycleRejected),
    s.pkgAState == 0,
    (s.activeCpu < CPU_CAP) or s.bugBypassGlobalBroker,
    val nextCpu = s.activeCpu + 1
    s' = {
      ...s,
      pkgAState: 1,
      activeCpu: nextCpu,
      brokerOversubSeen: s.brokerOversubSeen or (nextCpu > CPU_CAP)
    }
  }

  action startPkgC(w: int): bool = all {
    s.cycleChecked,
    not(s.cycleRejected),
    s.pkgCState == 0,
    (s.activeCpu < CPU_CAP) or s.bugBypassGlobalBroker,
    val nextCpu = s.activeCpu + 1
    s' = {
      ...s,
      pkgCState: 1,
      activeCpu: nextCpu,
      brokerOversubSeen: s.brokerOversubSeen or (nextCpu > CPU_CAP)
    }
  }

  action finishPkgASuccess = all {
    s.pkgAState == 1,
    s' = {
      ...s,
      pkgAState: 2,
      pkgAPubIface: s.aIfaceVer,
      pkgAPubBody: s.aBodyVer,
      activeCpu: if (s.activeCpu > 0) s.activeCpu - 1 else 0
    }
  }

  action finishPkgAFail = all {
    s.pkgAState == 1,
    s' = {
      ...s,
      pkgAState: 3,
      activeCpu: if (s.activeCpu > 0) s.activeCpu - 1 else 0
    }
  }

  action finishPkgCSuccess = all {
    s.pkgCState == 1,
    s' = {
      ...s,
      pkgCState: 2,
      activeCpu: if (s.activeCpu > 0) s.activeCpu - 1 else 0
    }
  }

  // 4. Downstream Package B (depends on A): Early Cutoff vs Rebuild!
  action evaluatePkgB(w: int): bool = all {
    s.cycleChecked,
    not(s.cycleRejected),
    s.pkgBState == 0,
    (s.pkgAState == 2) or s.bugBuildBeforeDep,
    val premature = (s.pkgAState != 2)
    val upstreamFailed = (s.pkgAState == 3)
    // Early Cutoff check: if A's published interface digest matches B's cached seen digest, B cuts off!
    val ifaceMatches = (s.pkgAPubIface == s.pkgBSeenIface)
    val takeCutoff = ifaceMatches or s.bugBadPkgCutoff
    if (takeCutoff) {
      val badCut = (s.aIfaceVer != s.pkgBSeenIface)
      s' = {
        ...s,
        pkgBState: 2,
        depOrderViolation: s.depOrderViolation or premature,
        failedUpstreamLeakSeen: s.failedUpstreamLeakSeen or upstreamFailed,
        stalePkgCutoffSeen: s.stalePkgCutoffSeen or badCut
      }
    } else {
      all {
        (s.activeCpu < CPU_CAP) or s.bugBypassGlobalBroker,
        val nextCpu = s.activeCpu + 1
        s' = {
          ...s,
          pkgBState: 1,
          activeCpu: nextCpu,
          depOrderViolation: s.depOrderViolation or premature,
          failedUpstreamLeakSeen: s.failedUpstreamLeakSeen or upstreamFailed,
          brokerOversubSeen: s.brokerOversubSeen or (nextCpu > CPU_CAP)
        }
      }
    }
  }

  action finishPkgBSuccess = all {
    s.pkgBState == 1,
    s' = {
      ...s,
      pkgBState: 2,
      pkgBSeenIface: s.pkgAPubIface,
      activeCpu: if (s.activeCpu > 0) s.activeCpu - 1 else 0
    }
  }

  // 5. Executable E CAS lookup / build (MUST include transitive runtime body + link flags + ABI!)
  action buildExeE(w: int): bool = all {
    s.cycleChecked,
    not(s.cycleRejected),
    s.pkgAState == 2,
    not(s.exeBuilt),
    val ifaceOk = (s.casExeIface == s.pkgAPubIface)
    val bodyOk  = s.bugExeIgnoresBody or (s.casExeBody == s.pkgAPubBody)
    val flagsOk = s.bugExeIgnoresFlags or (s.casExeFlags == s.exeFlags)
    val abiOk   = (s.casExeAbi == s.compilerAbi)
    val casHit  = s.casExePresent and ifaceOk and bodyOk and flagsOk and abiOk
    if (casHit) {
      val badBody = (s.casExeBody != s.aBodyVer)
      val badFlags = (s.casExeFlags != s.exeFlags)
      s' = {
        ...s,
        exeBuilt: true,
        staleExeBodyCasHit: s.staleExeBodyCasHit or badBody,
        staleExeFlagsCasHit: s.staleExeFlagsCasHit or badFlags
      }
    } else {
      // CAS miss -> compile & link executable under global broker, publish complete binary to CAS!
      s' = {
        ...s,
        exeBuilt: true,
        casExePresent: true,
        casExeIface: s.pkgAPubIface,
        casExeBody: s.pkgAPubBody,
        casExeFlags: s.exeFlags,
        casExeAbi: s.compilerAbi
      }
    }
  }

  // 6. Warm Daemon O(1) No-Op RPC Fast-Path:
  //    MUST poll watchDirty FIRST! If watchDirty is true, epoch advances and fast-path MUST NOT hit.
  action daemonRpcFastNoop = all {
    if (s.bugFastPathIgnoresDirty) {
      // BUG: checks daemonEpoch == daemonBuiltEpoch WITHOUT polling watchDirty!
      val hit = (s.daemonEpoch == s.daemonBuiltEpoch)
      s' = {
        ...s,
        staleDaemonFastPathSeen: s.staleDaemonFastPathSeen or (hit and s.watchDirty)
      }
    } else {
      // SAFE: polls watch first; if dirty, bumps epoch -> invalidates fast-path!
      if (s.watchDirty) {
        s' = { ...s, daemonEpoch: s.daemonEpoch + 1, watchDirty: false }
      } else {
        s' = s
      }
    }
  }

  action step = any {
    editAInterface,
    editABodyOnly,
    switchExeFlags,
    introducePkgCycle,
    verifyWorkspaceAcyclic,
    nondet w = oneOf(WORKERS)
    any {
      startPkgA(w),
      startPkgC(w),
      evaluatePkgB(w),
      buildExeE(w)
    },
    finishPkgASuccess,
    finishPkgAFail,
    finishPkgCSuccess,
    finishPkgBSuccess,
    daemonRpcFastNoop
  }

  val inv_PkgDepsCompletedBeforeBuild = not(s.depOrderViolation)
  val inv_CycleDetectedNoDeadlock = not(s.cycleDeadlockSeen)
  val inv_CrossPkgEarlyCutoffSound = not(s.stalePkgCutoffSeen)
  val inv_ExeCasKeyIncludesTransitiveRuntimeAndFlags =
    not(s.staleExeBodyCasHit) and not(s.staleExeFlagsCasHit)
  val inv_DaemonFastPathSoundAfterEdit = not(s.staleDaemonFastPathSeen)
  val inv_GlobalBrokerBudgetRespectedAcrossPkgs =
    not(s.brokerOversubSeen) and (s.activeCpu >= 0) and (s.activeCpu <= CPU_CAP)
  val inv_FailedPkgBlocksDependentsNoPartialPublish = not(s.failedUpstreamLeakSeen)

  val safe =
    inv_PkgDepsCompletedBeforeBuild and
    inv_CycleDetectedNoDeadlock and
    inv_CrossPkgEarlyCutoffSound and
    inv_ExeCasKeyIncludesTransitiveRuntimeAndFlags and
    inv_DaemonFastPathSoundAfterEdit and
    inv_GlobalBrokerBudgetRespectedAcrossPkgs and
    inv_FailedPkgBlocksDependentsNoPartialPublish
}

module workspace_pkg_dag_and_exe_cas_w2 {
  import workspace_pkg_dag_and_exe_cas(N_WORKERS = 2, CPU_CAP = 1).*
}

module workspace_pkg_dag_and_exe_cas_w24 {
  import workspace_pkg_dag_and_exe_cas(N_WORKERS = 24, CPU_CAP = 12).*
}
