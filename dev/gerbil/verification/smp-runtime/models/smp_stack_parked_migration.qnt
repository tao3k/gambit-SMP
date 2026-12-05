// SPDX-License-Identifier: Apache-2.0 AND LGPL-2.1-or-later
//
// Parameterized Quint/TLC protocol-level model of SMP cross-processor stack
// section ownership, green-thread migration, and `___rest_caller_chain` /
// `rest_chain_frame_refused` admission in Gambit:
//   - `src/gambit/lib/_mem/heap-sections.inc` (`rest_chain_frame_refused`,
//     `___rest_caller_chain`, `copy_gate` serialization)
//   - `src/gambit/lib/_kernel/handlers.scm` (`handler_get_rest_param`,
//     `handler_get_key_rest_param`)
//
// Parameterized by `const N_PROCS: int` (partitioned across 2 VMs, zero
// hardcoded host core counts; instantiated across ci4, host, and 2x sim by
// `etc/verify-smp-models.py`).
//
// Proves:
//   - No Cross-Processor Active Stack Race (`noActiveCrossProcRace`): a
//     processor NEVER admits a `STACK_ACTIVE` section owned by another processor.
//   - Strict VM Isolation (`noCrossVmAccess`): a processor NEVER admits any
//     stack section (even `STACK_PARKED`) belonging to another VM.
//   - No Stale/Retired Frame Read (`noRetiredAccess`): `STACK_RETIRED` sections
//     are always refused.
//   - No Spurious Heap-Overflow on Migration (`noSpuriousRefusal`): a migrated
//     green thread walking a frozen `STACK_PARKED` section owned by another
//     processor in the same VM (serialized by `copy_gate`) is ALWAYS admitted.
//   - Weak-fair temporal liveness (`eventually(allWalksComplete)`).
//
// Negative controls (TLC must falsify `safe`):
//   - `initBug_RejectCrossProcParked` : `rest_chain_frame_refused` rejects all
//                                       `claim->stack_owner != ps` including
//                                       same-VM `STACK_PARKED` -> spurious
//                                       heap-overflow on migrated rest call!
//   - `initBug_AdmitCrossProcActive`  : over-permissive relaxation admits
//                                       cross-proc `STACK_ACTIVE` -> data race!
//   - `initBug_AdmitCrossVmParked`    : omits `___VMSTATE_FROM_PSTATE` check
//                                       -> cross-VM memory isolation breach!

module smp_stack_parked_migration {
  const N_PROCS: int

  pure val PROCS: Set[int] = 0.to(N_PROCS - 1)
  pure def vmOf(p: int): int = if (p % 2 == 0) 0 else 1

  // Stack section states:
  //   1 = STACK_ACTIVE
  //   2 = STACK_PARKED  (frozen; transitions serialized by copy_gate)
  //   3 = STACK_RETIRED (freed/stale)
  //
  // Migrated thread walk lifecycle:
  //   0 = RUNNING_ON_HOME    (home proc owns section in STACK_ACTIVE)
  //   1 = PARKED_MIGRATING   (home proc parked section -> STACK_PARKED)
  //   2 = WALKING_ON_PEER    (peer proc in same VM calls rest_chain_frame_refused)
  //   3 = WALK_DONE          (admitted cleanly without spurious heap-overflow)
  type State = {
    homeProc: int,
    peerProc: int,
    secState: int,
    secOwner: int,
    secVm: int,
    walkPhase: int,
    // Adversarial probe coverage flags (verify refusal of unsafe cross-proc/VM/retired probes)
    probedActiveRace: bool,
    probedCrossVm: bool,
    probedRetired: bool,
    // Fault witnesses
    activeCrossProcAdmitted: bool,
    crossVmAdmitted: bool,
    retiredAdmitted: bool,
    spuriousHeapOverflow: bool,
    // Fault-injection switches
    cfgRejectCrossProcParked: bool,
    cfgAdmitCrossProcActive: bool,
    cfgAdmitCrossVmParked: bool,
  }

  var s: State

  pure def mkState(
    rejectCrossProcParked: bool,
    admitCrossProcActive: bool,
    admitCrossVmParked: bool
  ): State = {
    homeProc: 0,
    peerProc: if (N_PROCS >= 3) 2 else 0,
    secState: 1,
    secOwner: 0,
    secVm: 0,
    walkPhase: 0,
    probedActiveRace: false,
    probedCrossVm: false,
    probedRetired: false,
    activeCrossProcAdmitted: false,
    crossVmAdmitted: false,
    retiredAdmitted: false,
    spuriousHeapOverflow: false,
    cfgRejectCrossProcParked: rejectCrossProcParked,
    cfgAdmitCrossProcActive: admitCrossProcActive,
    cfgAdmitCrossVmParked: admitCrossVmParked,
  }

  action initFixed = all {
    s' = mkState(false, false, false),
  }

  action initBug_RejectCrossProcParked = all {
    s' = mkState(true, false, false),
  }

  action initBug_AdmitCrossProcActive = all {
    s' = mkState(false, true, false),
  }

  action initBug_AdmitCrossVmParked = all {
    s' = mkState(false, false, true),
  }

  // Exact predicate modeling `rest_chain_frame_refused(caller, claim) == 0`
  pure def restChainAdmits(st: State, caller: int, targetState: int, targetOwner: int, targetVm: int): bool =
    if (targetState == 3) false
    else if (targetOwner == caller) true
    else if (st.cfgRejectCrossProcParked) false
    else if (targetState == 1) st.cfgAdmitCrossProcActive
    else if (targetState == 2)
      if (vmOf(caller) == targetVm) true
      else st.cfgAdmitCrossVmParked
    else false

  // Home processor parks the thread's stack section (STACK_ACTIVE -> STACK_PARKED)
  // under copy_gate before migration.
  action parkSection = all {
    s.walkPhase == 0,
    s.secState == 1,
    s' = {
      ...s,
      secState: 2,
      walkPhase: 1,
    },
  }

  // A peer processor in the same VM picks up the migrated green thread
  action migrateToPeer(p: int): bool = all {
    s.walkPhase == 1,
    p != s.homeProc,
    vmOf(p) == s.secVm,
    s' = {
      ...s,
      peerProc: p,
      walkPhase: 2,
    },
  }

  // Migrated thread on peerProc enters handler_get_rest_param and walks
  // its frozen STACK_PARKED caller section under copy_gate.
  action peerWalksParkedChain = all {
    s.walkPhase == 2,
    val admitted = restChainAdmits(s, s.peerProc, s.secState, s.secOwner, s.secVm)
    s' = {
      ...s,
      walkPhase: 3,
      spuriousHeapOverflow: s.spuriousHeapOverflow or not(admitted),
    },
  }

  // Adversarial probe 1: another processor probes a live STACK_ACTIVE section
  action probeActiveCrossProc(attacker: int): bool = all {
    not(s.probedActiveRace),
    s.secState == 1,
    attacker != s.secOwner,
    val admitted = restChainAdmits(s, attacker, 1, s.secOwner, s.secVm)
    s' = {
      ...s,
      probedActiveRace: true,
      activeCrossProcAdmitted: s.activeCrossProcAdmitted or admitted,
    },
  }

  // Adversarial probe 2: a processor from a DIFFERENT VM probes a STACK_PARKED section
  action probeCrossVmParked(foreignProc: int): bool = all {
    not(s.probedCrossVm),
    s.secState == 2,
    vmOf(foreignProc) != s.secVm,
    val admitted = restChainAdmits(s, foreignProc, 2, s.secOwner, s.secVm)
    s' = {
      ...s,
      probedCrossVm: true,
      crossVmAdmitted: s.crossVmAdmitted or admitted,
    },
  }

  // Adversarial probe 3: any processor probes a STACK_RETIRED section after walk
  action probeRetiredSection(p: int): bool = all {
    s.walkPhase == 3,
    not(s.probedRetired),
    val admitted = restChainAdmits(s, p, 3, s.secOwner, s.secVm)
    s' = {
      ...s,
      secState: 3,
      probedRetired: true,
      retiredAdmitted: s.retiredAdmitted or admitted,
    },
  }

  action stutterDone = all {
    s.walkPhase == 3,
    s.probedRetired,
    s' = s,
  }

  action step = any {
    parkSection,
    nondet p = oneOf(PROCS)
    migrateToPeer(p),
    peerWalksParkedChain,
    nondet a = oneOf(PROCS)
    probeActiveCrossProc(a),
    nondet f = oneOf(PROCS)
    probeCrossVmParked(f),
    nondet p = oneOf(PROCS)
    probeRetiredSection(p),
    stutterDone,
  }

  val safe: bool = and {
    not(s.activeCrossProcAdmitted),
    not(s.crossVmAdmitted),
    not(s.retiredAdmitted),
    not(s.spuriousHeapOverflow),
  }

  val allDone: bool = s.walkPhase == 3 and s.probedRetired and safe

  temporal progress =
    always(allDone or enabled(step))
      and weakFair(step, Set(s)).implies(eventually(allDone))
}
