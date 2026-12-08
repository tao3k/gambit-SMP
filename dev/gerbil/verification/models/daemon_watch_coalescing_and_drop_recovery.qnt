// Parameterized Quint formal model (Model 38):
// Red-Team vs Blue-Team verification of B7_WorkspaceDaemon + B1_SnapshotVFS Watch Mode:
//   - Single-owner workspace flock preventing split-brain dual daemons.
//   - Kernel watch queue (kqueue EVFILT_VNODE / inotify) with event coalescing and
//     explicit queue-overflow (IN_Q_OVERFLOW / EV_EOF / NOTE_REVOKE) full stat rescan.
//   - Epoch Cancellation & Physical Drain: when FS edits bump Epoch E -> E+1 (or client
//     disconnects), Nursery cancels Epoch E and physically drains all child gsc/cc
//     processes BEFORE Epoch E+1 begins publishing artifacts.
//   - Epoch Monotonicity: stale pre-rescan queued watch events NEVER overwrite post-rescan
//     VFS observations.
//
// Red-Team negative controls (all 5 must be caught by TLC):
//   1. initBug_IgnoreWatchQueueOverflow      (serves E+1 from partial queue after overflow -> stale!)
//   2. initBug_OverlapEpochsWithoutDrain     (E+1 publishes while cancelled E child still writes!)
//   3. initBug_NoFlockSplitBrain             (2 daemons concurrently own same workspace)
//   4. initBug_OrphanChildOnClientDisconnect (client cancel drops connection without reaping children)
//   5. initBug_StaleEventOverwritesRescan    (late pre-rescan queued event regresses VFS state)

module daemon_watch_coalescing_and_drop_recovery {
  // Scenarios:
  //   1: Normal debounced edit during active Epoch 1 build -> cancel + drain E1 -> clean E2
  //   2: Kernel watch queue overflow (IN_Q_OVERFLOW) drops edit to file B -> full stat rescan recovers
  //   3: Second daemon startup race on same workspace -> flock rejects second daemon
  //   4: Client Ctrl-C / disconnect during active Epoch 1 build -> Nursery reaps children
  //   5: Late pre-rescan queued watch event arrives after full rescan -> rejected by epoch tag

  type State = {
    scenario: int,
    stepPhase: int,    // 0=init_daemon, 1=e1_running, 2=trigger_event, 3=recover_or_drain, 4=finish

    // Daemon lock ownership
    activeDaemons: int,
    flockHeld: bool,

    // Ground truth FS versions (files A and B)
    fsVerA: int,
    fsVerB: int,

    // VFS snapshot seen by daemon
    vfsVerA: int,
    vfsVerB: int,
    vfsEpoch: int,

    // Watch queue & overflow state
    overflowFlag: bool,
    fullRescanDone: bool,
    staleQueuedEventVerA: int,
    staleQueuedEventEpoch: int,
    hasStaleQueuedEvent: bool,

    // Active build epoch & child process state
    runningEpoch: int,
    e1ChildRunning: bool,
    e2PublishedVerA: int,
    e2PublishedVerB: int,
    clientDisconnected: bool,

    // Red-Team fault switches
    bugIgnoreOverflow: bool,
    bugNoEpochDrain: bool,
    bugNoFlock: bool,
    bugOrphanOnDisconnect: bool,
    bugApplyStaleEvent: bool,

    // Violation flags
    staleAfterOverflowSeen: bool,
    crossEpochRaceSeen: bool,
    splitBrainSeen: bool,
    orphanChildSeen: bool,
    regressedVfsSeen: bool
  }

  var s: State

  pure def mkState(
    scen: int,
    bIgnOv: bool,
    bNoDrain: bool,
    bNoFlock: bool,
    bOrphan: bool,
    bStaleEv: bool
  ): State = {
    scenario: scen,
    stepPhase: 0,
    activeDaemons: 0,
    flockHeld: false,
    fsVerA: 1,
    fsVerB: 1,
    vfsVerA: 1,
    vfsVerB: 1,
    vfsEpoch: 1,
    overflowFlag: false,
    fullRescanDone: false,
    staleQueuedEventVerA: 1,
    staleQueuedEventEpoch: 1,
    hasStaleQueuedEvent: false,
    runningEpoch: 0,
    e1ChildRunning: false,
    e2PublishedVerA: 0,
    e2PublishedVerB: 0,
    clientDisconnected: false,
    bugIgnoreOverflow: bIgnOv,
    bugNoEpochDrain: bNoDrain,
    bugNoFlock: bNoFlock,
    bugOrphanOnDisconnect: bOrphan,
    bugApplyStaleEvent: bStaleEv,
    staleAfterOverflowSeen: false,
    crossEpochRaceSeen: false,
    splitBrainSeen: false,
    orphanChildSeen: false,
    regressedVfsSeen: false
  }

  action init = {
    nondet sc = Set(1, 2, 3, 4, 5).oneOf()
    s' = mkState(sc, false, false, false, false, false)
  }
  action initFixed = init

  action initBug_IgnoreWatchQueueOverflow = { s' = mkState(2, true, false, false, false, false) }
  action initBug_OverlapEpochsWithoutDrain = { s' = mkState(1, false, true, false, false, false) }
  action initBug_NoFlockSplitBrain = { s' = mkState(3, false, false, true, false, false) }
  action initBug_OrphanChildOnClientDisconnect = { s' = mkState(4, false, false, false, true, false) }
  action initBug_StaleEventOverwritesRescan = { s' = mkState(5, false, false, false, false, true) }

  // Phase 0: Primary daemon acquires workspace flock and starts Epoch 1 build
  action startPrimaryDaemon: bool = all {
    s.stepPhase == 0,
    s' = {
      ...s,
      stepPhase: 1,
      activeDaemons: 1,
      flockHeld: true,
      runningEpoch: 1,
      e1ChildRunning: true
    }
  }

  // Phase 1: Trigger scenario-specific watch/daemon/client event
  action triggerScenarioEvent: bool = all {
    s.stepPhase == 1,
    if (s.scenario == 1) {
      // File A edited while E1 child is running -> triggers E1 cancel & E2 start
      s' = {
        ...s,
        stepPhase: 2,
        fsVerA: 2
      }
    } else if (s.scenario == 2) {
      // Burst edits to A and B cause kernel IN_Q_OVERFLOW (only A event delivered, B dropped!)
      s' = {
        ...s,
        stepPhase: 2,
        fsVerA: 2,
        fsVerB: 2,
        vfsVerA: 2,
        overflowFlag: true,
        e1ChildRunning: false
      }
    } else if (s.scenario == 3) {
      // Second daemon tries to start on same workspace
      val secondAdmitted = s.bugNoFlock or not(s.flockHeld)
      val nextDaemons = if (secondAdmitted) s.activeDaemons + 1 else s.activeDaemons
      s' = {
        ...s,
        stepPhase: 4,
        activeDaemons: nextDaemons,
        e1ChildRunning: false,
        splitBrainSeen: s.splitBrainSeen or (nextDaemons > 1)
      }
    } else if (s.scenario == 4) {
      // Client disconnects / Ctrl-C mid-build
      s' = {
        ...s,
        stepPhase: 2,
        clientDisconnected: true
      }
    } else {
      // Scenario 5: Overflow + queued stale E1 event for A=1 alongside FS edit A=2
      s' = {
        ...s,
        stepPhase: 2,
        fsVerA: 2,
        overflowFlag: true,
        hasStaleQueuedEvent: true,
        staleQueuedEventVerA: 1,
        staleQueuedEventEpoch: 1,
        e1ChildRunning: false
      }
    }
  }

  // Phase 2: Cancel/drain or overflow rescan
  action handleCancelOrRescan: bool = all {
    s.stepPhase == 2,
    if (s.scenario == 1) {
      // Clean: Nursery cancels & drains e1ChildRunning BEFORE advancing to E2
      // Bug: skips drain, leaves e1ChildRunning == true while starting E2!
      val drained = not(s.bugNoEpochDrain)
      s' = {
        ...s,
        stepPhase: 3,
        e1ChildRunning: not(drained),
        vfsVerA: s.fsVerA,
        vfsEpoch: 2
      }
    } else if (s.scenario == 2 or s.scenario == 5) {
      if (s.overflowFlag and not(s.bugIgnoreOverflow)) {
        // Atomic full stat rescan refreshes both A and B and advances epoch to 2
        s' = {
          ...s,
          stepPhase: 3,
          vfsVerA: s.fsVerA,
          vfsVerB: s.fsVerB,
          vfsEpoch: 2,
          overflowFlag: false,
          fullRescanDone: true
        }
      } else {
        // Bug: ignores overflowFlag and moves on with dropped B event!
        s' = {
          ...s,
          stepPhase: 3,
          vfsEpoch: 2
        }
      }
    } else {
      // Scenario 4: client disconnect -> Nursery MUST reap e1ChildRunning
      val reaped = not(s.bugOrphanOnDisconnect)
      s' = {
        ...s,
        stepPhase: 4,
        e1ChildRunning: not(reaped),
        orphanChildSeen: s.orphanChildSeen or not(reaped)
      }
    }
  }

  // Phase 3: Publish E2 (or handle late stale queued event in Scenario 5)
  action finishEpoch2: bool = all {
    s.stepPhase == 3,
    if (s.scenario == 5 and s.hasStaleQueuedEvent) {
      // Late queued event carries epoch=1 < vfsEpoch=2
      val acceptStale = s.bugApplyStaleEvent or (s.staleQueuedEventEpoch >= s.vfsEpoch)
      val nextVfsA = if (acceptStale) s.staleQueuedEventVerA else s.vfsVerA
      val regressed = (nextVfsA < s.fsVerA)
      s' = {
        ...s,
        stepPhase: 4,
        vfsVerA: nextVfsA,
        hasStaleQueuedEvent: false,
        regressedVfsSeen: s.regressedVfsSeen or regressed
      }
    } else {
      val raceWithE1 = s.e1ChildRunning
      val staleResult = (s.vfsVerA != s.fsVerA) or (s.vfsVerB != s.fsVerB)
      s' = {
        ...s,
        stepPhase: 4,
        runningEpoch: 2,
        e2PublishedVerA: s.vfsVerA,
        e2PublishedVerB: s.vfsVerB,
        crossEpochRaceSeen: s.crossEpochRaceSeen or raceWithE1,
        staleAfterOverflowSeen: s.staleAfterOverflowSeen or staleResult
      }
    }
  }

  action stutter: bool = all {
    s.stepPhase == 4,
    s' = s
  }

  action step = any {
    startPrimaryDaemon,
    triggerScenarioEvent,
    handleCancelOrRescan,
    finishEpoch2,
    stutter
  }

  // === Formal Safety Invariants ===
  val inv_SingleDaemonOwnerLock: bool = all {
    not(s.splitBrainSeen),
    s.activeDaemons <= 1
  }
  val inv_OverflowTriggersFullRescan: bool = not(s.staleAfterOverflowSeen)
  val inv_OldEpochDrainedBeforeNewPublish: bool = not(s.crossEpochRaceSeen)
  val inv_ClientDisconnectReapsChildren: bool = not(s.orphanChildSeen)
  val inv_EpochMonotonicNoStaleEventRegression: bool = not(s.regressedVfsSeen)

  val safe: bool = all {
    inv_SingleDaemonOwnerLock,
    inv_OverflowTriggersFullRescan,
    inv_OldEpochDrainedBeforeNewPublish,
    inv_ClientDisconnectReapsChildren,
    inv_EpochMonotonicNoStaleEventRegression
  }
}
