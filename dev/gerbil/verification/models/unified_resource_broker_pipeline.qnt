// Parameterized Quint formal model (Model 36):
// Red-Team vs Blue-Team verification of B4_SMPResourceBroker + B5_MultiPhaseCompilerGraph:
//   - Single global CPU credit budget bounded solely by GERBIL_BUILD_CORES (MAX_CPU)
//     across Scheme expansion, gsc -i, native cc, link, and test tiers.
//   - Capacity Delegation: when a parent Scheme expansion fiber suspends on a child
//     dependency via one-shot EffectContinuation, it RELEASES its CPU credit before
//     waiting, eliminating classic N-core nested-wait thread-pool deadlock.
//   - Physical Drain: external gsc/cc/test child processes RETAIN their CPU credit
//     until physical OS process termination (waitpid), preventing NxN oversubscription.
//   - Multi-Phase Readiness Separation:
//       * phi=0 consumer unblocks as soon as B's A2 (.ssi/.ssxi) finishes (overlaps B's C compile).
//       * phi>=1 macro consumer MUST wait until B's executable ~1 closure (bPhase1Ready) finishes.
//
// Red-Team negative controls (all 5 must be caught by TLC):
//   1. initBug_HoldCreditOnSuspend          (parent keeps CPU credit across child wait -> deadlock!)
//   2. initBug_ReleaseCreditBeforeWaitpid   (native worker frees credit before OS child exits -> NxN oversub)
//   3. initBug_UnblockMacroOnSsiOnly        (phi>=1 consumer runs before ~1.o1 ready -> crash)
//   4. initBug_DoubleReleaseCorruptsBudget  (releasing credit twice allows activeCpu > MAX_CPU)
//   5. initBug_TestTierBypassesBroker       (test worker spawns without broker credit -> exceeds MAX_CPU)

module unified_resource_broker_pipeline {
  const MAX_CPU: int
  const N_PARENTS: int
  pure val PARENTS = 1.to(N_PARENTS)

  // Parent fiber states: 0=IDLE, 1=RUNNING_HOLDING_CPU, 2=SUSPENDED_WAITING_CHILD, 3=DONE
  // Child native job state (gsc/cc for module B): 0=IDLE, 1=A2_EXPAND_RUNNING, 2=SSI_READY_NATIVE_RUNNING, 3=NATIVE_EXITING, 4=ALL_DONE
  // Phase-1 (~1) job state: 0=NOT_NEEDED_OR_IDLE, 1=RUNNING, 2=READY

  type State = {
    activeCpu: int,
    physicalRunning: int,
    parentState: int -> int,
    parentHoldsCpu: int -> bool,
    parentIsMacroUser: int -> bool,

    // Module B multi-phase state
    bStage: int,
    bHoldsCpu: bool,
    bSsiReady: bool,
    bPhase1State: int,
    bPhase1HoldsCpu: bool,
    bPhase1Ready: bool,
    bRuntimeObjReady: bool,

    // Extra test tier job
    testRunning: bool,
    testHoldsCpu: bool,

    // Red-Team fault switches
    bugHoldOnSuspend: bool,
    bugReleaseBeforeExit: bool,
    bugUnblockMacroOnSsi: bool,
    bugDoubleRelease: bool,
    bugTestBypassesBroker: bool,

    // Violation flags
    oversubSeen: bool,
    nestedDeadlockSeen: bool,
    earlyReleaseSeen: bool,
    macroBeforePhase1Seen: bool,
    budgetCorruptSeen: bool
  }

  var s: State

  pure def mkState(
    bHoldSusp: bool,
    bRelBeforeExit: bool,
    bMacroOnSsi: bool,
    bDblRel: bool,
    bTestBypass: bool
  ): State = {
    activeCpu: 0,
    physicalRunning: 0,
    parentState: PARENTS.mapBy(_ => 0),
    parentHoldsCpu: PARENTS.mapBy(_ => false),
    parentIsMacroUser: PARENTS.mapBy(p => (p == 1)),
    bStage: 0,
    bHoldsCpu: false,
    bSsiReady: false,
    bPhase1State: 0,
    bPhase1HoldsCpu: false,
    bPhase1Ready: false,
    bRuntimeObjReady: false,
    testRunning: false,
    testHoldsCpu: false,
    bugHoldOnSuspend: bHoldSusp,
    bugReleaseBeforeExit: bRelBeforeExit,
    bugUnblockMacroOnSsi: bMacroOnSsi,
    bugDoubleRelease: bDblRel,
    bugTestBypassesBroker: bTestBypass,
    oversubSeen: false,
    nestedDeadlockSeen: false,
    earlyReleaseSeen: false,
    macroBeforePhase1Seen: false,
    budgetCorruptSeen: false
  }

  action init = { s' = mkState(false, false, false, false, false) }
  action initFixed = init

  action initBug_HoldCreditOnSuspend = { s' = mkState(true, false, false, false, false) }
  action initBug_ReleaseCreditBeforeWaitpid = { s' = mkState(false, true, false, false, false) }
  action initBug_UnblockMacroOnSsiOnly = { s' = mkState(false, false, true, false, false) }
  action initBug_DoubleReleaseCorruptsBudget = { s' = mkState(false, false, false, true, false) }
  action initBug_TestTierBypassesBroker = { s' = mkState(false, false, false, false, true) }

  // Parent acquires 1 CPU credit from B4 and begins expanding (depends on B)
  action parentStart(p: int): bool = all {
    s.parentState.get(p) == 0,
    s.activeCpu < MAX_CPU,
    val nextCpu = s.activeCpu + 1
    val nextPhys = s.physicalRunning + 1
    s' = {
      ...s,
      activeCpu: nextCpu,
      physicalRunning: nextPhys,
      parentState: s.parentState.set(p, 1),
      parentHoldsCpu: s.parentHoldsCpu.set(p, true),
      oversubSeen: s.oversubSeen or (nextCpu > MAX_CPU) or (nextPhys > MAX_CPU)
    }
  }

  // Parent checks B's readiness: either proceeds or suspends (releasing CPU credit!)
  action parentNeedDep(p: int): bool = all {
    s.parentState.get(p) == 1,
    val isMacro = s.parentIsMacroUser.get(p)
    val readyNow =
      if (isMacro) (if (s.bugUnblockMacroOnSsi) s.bSsiReady else s.bPhase1Ready)
      else s.bSsiReady
    if (readyNow) {
      val badMacro = isMacro and not(s.bPhase1Ready)
      // Parent completes and releases its CPU credit (unless bugDoubleRelease releases 2!)
      val rel = if (s.bugDoubleRelease) 2 else 1
      val nextCpu = s.activeCpu - rel
      val nextPhys = s.physicalRunning - 1
      s' = {
        ...s,
        activeCpu: nextCpu,
        physicalRunning: nextPhys,
        parentState: s.parentState.set(p, 3),
        parentHoldsCpu: s.parentHoldsCpu.set(p, false),
        macroBeforePhase1Seen: s.macroBeforePhase1Seen or badMacro,
        budgetCorruptSeen: s.budgetCorruptSeen or (nextCpu < 0)
      }
    } else {
      // Dependency not ready -> one-shot suspend!
      // Clean: release CPU credit BEFORE parking. Bug: keep holding CPU credit!
      val nextCpu = if (s.bugHoldOnSuspend) s.activeCpu else s.activeCpu - 1
      val nextPhys = s.physicalRunning - 1
      val nextHolds = s.parentHoldsCpu.set(p, s.bugHoldOnSuspend)
      val nextPState = s.parentState.set(p, 2)
      // Detect N-way nested starvation deadlock: activeCpu == MAX_CPU, NO child B/Phase1 running,
      // and every credit holder is a suspended parent waiting on B!
      val allSlotsBlockedParents =
        (nextCpu >= MAX_CPU)
          and not(s.bHoldsCpu)
          and not(s.bPhase1HoldsCpu)
          and not(s.testHoldsCpu)
          and PARENTS.forall(q => (nextPState.get(q) == 2) or not(nextHolds.get(q)))
      s' = {
        ...s,
        activeCpu: nextCpu,
        physicalRunning: nextPhys,
        parentState: nextPState,
        parentHoldsCpu: nextHolds,
        nestedDeadlockSeen: s.nestedDeadlockSeen or allSlotsBlockedParents
      }
    }
  }

  // Suspended parent re-acquires CPU credit once its required B readiness is satisfied
  action parentResume(p: int): bool = {
    val isMacro = s.parentIsMacroUser.get(p)
    val readyNow =
      if (isMacro) (if (s.bugUnblockMacroOnSsi) s.bSsiReady else s.bPhase1Ready)
      else s.bSsiReady
    val needAcquire = not(s.parentHoldsCpu.get(p))
    val nextCpu = if (needAcquire) s.activeCpu + 1 else s.activeCpu
    val nextPhys = s.physicalRunning + 1
    all {
      s.parentState.get(p) == 2,
      readyNow,
      (not(needAcquire) or (s.activeCpu < MAX_CPU)),
      s' = {
        ...s,
        activeCpu: nextCpu,
        physicalRunning: nextPhys,
        parentState: s.parentState.set(p, 1),
        parentHoldsCpu: s.parentHoldsCpu.set(p, true),
        oversubSeen: s.oversubSeen or (nextCpu > MAX_CPU) or (nextPhys > MAX_CPU)
      }
    }
  }

  // Module B starts A2_ExpandAndSplit (requires 1 CPU credit)
  action bStartExpand: bool = all {
    s.bStage == 0,
    s.activeCpu < MAX_CPU,
    val nextCpu = s.activeCpu + 1
    val nextPhys = s.physicalRunning + 1
    s' = {
      ...s,
      activeCpu: nextCpu,
      physicalRunning: nextPhys,
      bStage: 1,
      bHoldsCpu: true,
      oversubSeen: s.oversubSeen or (nextCpu > MAX_CPU) or (nextPhys > MAX_CPU)
    }
  }

  // Module B finishes A2 (.ssi/.ssxi ready!) and transitions into native gsc/cc subprocess
  action bFinishSsiStartNative: bool = all {
    s.bStage == 1,
    s' = {
      ...s,
      bStage: 2,
      bSsiReady: true
    }
  }

  // Module B's native gsc/cc finishes or (buggy) releases credit before waitpid!
  action bNativeStep: bool = all {
    s.bStage == 2,
    if (s.bugReleaseBeforeExit) {
      // Bug: releases CPU credit while OS subprocess is still physically running!
      s' = {
        ...s,
        activeCpu: s.activeCpu - 1,
        bStage: 3,
        bHoldsCpu: false,
        earlyReleaseSeen: true
      }
    } else {
      // Clean: child physically terminates (waitpid) FIRST, then releases CPU credit
      s' = {
        ...s,
        activeCpu: s.activeCpu - 1,
        physicalRunning: s.physicalRunning - 1,
        bStage: 4,
        bHoldsCpu: false,
        bRuntimeObjReady: true
      }
    }
  }

  // Buggy late OS exit after premature credit release
  action bLatePhysicalExit: bool = all {
    s.bStage == 3,
    s' = {
      ...s,
      physicalRunning: s.physicalRunning - 1,
      bStage: 4,
      bRuntimeObjReady: true
    }
  }

  // Lazy A3/A5/A6 ~1 macro-phase compilation for B (triggered only after bSsiReady!)
  action bPhase1Start: bool = all {
    s.bSsiReady,
    s.bPhase1State == 0,
    s.activeCpu < MAX_CPU,
    val nextCpu = s.activeCpu + 1
    val nextPhys = s.physicalRunning + 1
    s' = {
      ...s,
      activeCpu: nextCpu,
      physicalRunning: nextPhys,
      bPhase1State: 1,
      bPhase1HoldsCpu: true,
      oversubSeen: s.oversubSeen or (nextCpu > MAX_CPU) or (nextPhys > MAX_CPU)
    }
  }

  action bPhase1Finish: bool = all {
    s.bPhase1State == 1,
    s' = {
      ...s,
      activeCpu: s.activeCpu - 1,
      physicalRunning: s.physicalRunning - 1,
      bPhase1State: 2,
      bPhase1HoldsCpu: false,
      bPhase1Ready: true
    }
  }

  // Test tier job competes for same global B4 credit budget
  action testTierStart: bool = all {
    not(s.testRunning),
    (s.activeCpu < MAX_CPU or s.bugTestBypassesBroker),
    val nextCpu = if (s.bugTestBypassesBroker) s.activeCpu else s.activeCpu + 1
    val nextPhys = s.physicalRunning + 1
    s' = {
      ...s,
      activeCpu: nextCpu,
      physicalRunning: nextPhys,
      testRunning: true,
      testHoldsCpu: not(s.bugTestBypassesBroker),
      oversubSeen: s.oversubSeen or (nextCpu > MAX_CPU) or (nextPhys > MAX_CPU)
    }
  }

  action testTierFinish: bool = all {
    s.testRunning,
    s' = {
      ...s,
      activeCpu: if (s.testHoldsCpu) s.activeCpu - 1 else s.activeCpu,
      physicalRunning: s.physicalRunning - 1,
      testRunning: false,
      testHoldsCpu: false
    }
  }

  action stutter: bool = all {
    s' = s
  }

  action step = any {
    nondet p = PARENTS.oneOf()
    any {
      parentStart(p),
      parentNeedDep(p),
      parentResume(p),
    },
    bStartExpand,
    bFinishSsiStartNative,
    bNativeStep,
    bLatePhysicalExit,
    bPhase1Start,
    bPhase1Finish,
    testTierStart,
    testTierFinish,
    stutter
  }

  // === Formal Safety Invariants ===
  val inv_CpuAndPhysicalBounded: bool = all {
    not(s.oversubSeen),
    s.activeCpu <= MAX_CPU,
    s.physicalRunning <= MAX_CPU
  }
  val inv_NoNestedDeadlock: bool = not(s.nestedDeadlockSeen)
  val inv_PhysicalDrainBeforeRelease: bool = not(s.earlyReleaseSeen)
  val inv_MacroRequiresPhase1Closure: bool = not(s.macroBeforePhase1Seen)
  val inv_BudgetAccountingSound: bool = all {
    not(s.budgetCorruptSeen),
    s.activeCpu >= 0,
    s.physicalRunning >= 0
  }

  val safe: bool = all {
    inv_CpuAndPhysicalBounded,
    inv_NoNestedDeadlock,
    inv_PhysicalDrainBeforeRelease,
    inv_MacroRequiresPhase1Closure,
    inv_BudgetAccountingSound
  }
}
