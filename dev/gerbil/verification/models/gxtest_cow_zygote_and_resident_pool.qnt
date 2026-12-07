// -*- mode: quint -*-
// Formal Specification for Fail-Closed POSIX Copy-on-Write Test Zygote
// and Auto-Warm Resident Zygote Pool (`:std/os/zygote` + `gxtest`).
//
// Models:
//   1. Single-threaded OS-thread-verified POSIX `fork()` gate (`z_os_thread_count() == 1`);
//   2. Metadata-only (`.ssi` only, zero C-FFI/Metal/actor runtime init) prewarming for
//      FFI/actor/signal/httpd modules, pure runtime prewarming only for safe modules;
//   3. Sub-millisecond `stat()` generation validation before every `fork()`, triggering
//      drain-and-recycle on any library `.ssi`/`.o1` edit (`0` stale executions);
//   4. Single-owner exclusive `flock LOCK_EX` resident daemon lifecycle;
//   5. Deterministic child signaling + `waitpid` drain on client disconnect or Zygote recycle;
//   6. Quarantine retry in a fresh `execve` subprocess on any fatal child signal;
//   7. Strict pass-only receipt publication (never caching failed/signaled/stale verdicts).

module gxtest_cow_zygote_and_resident_pool {
  val SLOTS: Set[int] = Set(1, 2)
  val MAX_GEN: int = 2

  var zygote_alive: bool
  var zygote_lock_owners: int
  var zygote_os_threads: int
  var zygote_tainted: bool
  var zygote_loaded_gen: int
  var ffi_runtime_init: bool
  var disk_gen: int
  var client_connected: bool
  var reap_pending: bool
  var stale_fork_seen: bool
  var spurious_signal_fail: bool

  // Per-slot state:
  //   "idle" | "running" | "exited_ok" | "exited_fail" | "signaled"
  //   | "retrying_exec" | "done_ok" | "done_fail"
  var slot_state: int -> str
  var slot_gen: int -> int
  var slot_fork_threads: int -> int
  var pass_receipt_gen: int -> int

  pure def has_running(st: int -> str): bool =
    SLOTS.exists(s => st.get(s) == "running")

  action init = all {
    zygote_alive' = false,
    zygote_lock_owners' = 0,
    zygote_os_threads' = 1,
    zygote_tainted' = false,
    zygote_loaded_gen' = 0,
    ffi_runtime_init' = false,
    disk_gen' = 1,
    client_connected' = false,
    reap_pending' = false,
    stale_fork_seen' = false,
    spurious_signal_fail' = false,
    slot_state' = SLOTS.mapBy(_ => "idle"),
    slot_gen' = SLOTS.mapBy(_ => 0),
    slot_fork_threads' = SLOTS.mapBy(_ => 1),
    pass_receipt_gen' = SLOTS.mapBy(_ => 0),
  }

  // 1. Start Resident Zygote acquiring exclusive flock LOCK_EX at current disk_gen
  action start_zygote = all {
    not(zygote_alive),
    zygote_lock_owners == 0,
    not(has_running(slot_state)),
    zygote_alive' = true,
    zygote_lock_owners' = 1,
    zygote_os_threads' = 1,
    zygote_tainted' = false,
    zygote_loaded_gen' = disk_gen,
    ffi_runtime_init' = false,
    disk_gen' = disk_gen,
    client_connected' = client_connected,
    reap_pending' = false,
    stale_fork_seen' = stale_fork_seen,
    spurious_signal_fail' = spurious_signal_fail,
    slot_state' = slot_state,
    slot_gen' = slot_gen,
    slot_fork_threads' = slot_fork_threads,
    pass_receipt_gen' = pass_receipt_gen,
  }

  // 2. Client connects to live resident Zygote (no pending reap)
  action client_connect = all {
    zygote_alive,
    not(client_connected),
    not(reap_pending),
    not(has_running(slot_state)),
    zygote_alive' = zygote_alive,
    zygote_lock_owners' = zygote_lock_owners,
    zygote_os_threads' = zygote_os_threads,
    zygote_tainted' = zygote_tainted,
    zygote_loaded_gen' = zygote_loaded_gen,
    ffi_runtime_init' = ffi_runtime_init,
    disk_gen' = disk_gen,
    client_connected' = true,
    reap_pending' = false,
    stale_fork_seen' = stale_fork_seen,
    spurious_signal_fail' = spurious_signal_fail,
    slot_state' = slot_state,
    slot_gen' = slot_gen,
    slot_fork_threads' = slot_fork_threads,
    pass_receipt_gen' = pass_receipt_gen,
  }

  // 3. Pre-warm pure module in Zygote; if an unexpected background OS thread appears,
  //    immediately taint Zygote so no future fork can ever occur!
  action prewarm_pure_unexpected_thread = all {
    zygote_alive,
    not(zygote_tainted),
    zygote_os_threads == 1,
    zygote_alive' = zygote_alive,
    zygote_lock_owners' = zygote_lock_owners,
    zygote_os_threads' = 2,
    zygote_tainted' = true,
    zygote_loaded_gen' = zygote_loaded_gen,
    ffi_runtime_init' = ffi_runtime_init,
    disk_gen' = disk_gen,
    client_connected' = client_connected,
    reap_pending' = reap_pending,
    stale_fork_seen' = stale_fork_seen,
    spurious_signal_fail' = spurious_signal_fail,
    slot_state' = slot_state,
    slot_gen' = slot_gen,
    slot_fork_threads' = slot_fork_threads,
    pass_receipt_gen' = pass_receipt_gen,
  }

  // 4. Pre-warm FFI/actor/signal/httpd module metadata-only (.ssi only, zero runtime init)
  action prewarm_ffi_metadata_only = all {
    zygote_alive,
    not(zygote_tainted),
    zygote_os_threads == 1,
    zygote_alive' = zygote_alive,
    zygote_lock_owners' = zygote_lock_owners,
    zygote_os_threads' = zygote_os_threads,
    zygote_tainted' = zygote_tainted,
    zygote_loaded_gen' = zygote_loaded_gen,
    ffi_runtime_init' = false,
    disk_gen' = disk_gen,
    client_connected' = client_connected,
    reap_pending' = reap_pending,
    stale_fork_seen' = stale_fork_seen,
    spurious_signal_fail' = spurious_signal_fail,
    slot_state' = slot_state,
    slot_gen' = slot_gen,
    slot_fork_threads' = slot_fork_threads,
    pass_receipt_gen' = pass_receipt_gen,
  }

  // 5. Developer edits library / rebuilds .ssi or .o1 on disk (advances disk_gen)
  action edit_library_on_disk = all {
    disk_gen < MAX_GEN,
    zygote_alive' = zygote_alive,
    zygote_lock_owners' = zygote_lock_owners,
    zygote_os_threads' = zygote_os_threads,
    zygote_tainted' = zygote_tainted,
    zygote_loaded_gen' = zygote_loaded_gen,
    ffi_runtime_init' = ffi_runtime_init,
    disk_gen' = disk_gen + 1,
    client_connected' = client_connected,
    reap_pending' = reap_pending,
    stale_fork_seen' = stale_fork_seen,
    spurious_signal_fail' = spurious_signal_fail,
    slot_state' = slot_state,
    slot_gen' = slot_gen,
    slot_fork_threads' = slot_fork_threads,
    pass_receipt_gen' = pass_receipt_gen,
  }

  // 6. Safe stat-validated, single-threaded Copy-on-Write fork for slot s
  action fork_test(s: int): bool = all {
    zygote_alive,
    client_connected,
    not(reap_pending),
    not(zygote_tainted),
    zygote_os_threads == 1,
    zygote_loaded_gen == disk_gen,
    slot_state.get(s) == "idle",
    zygote_alive' = zygote_alive,
    zygote_lock_owners' = zygote_lock_owners,
    zygote_os_threads' = zygote_os_threads,
    zygote_tainted' = zygote_tainted,
    zygote_loaded_gen' = zygote_loaded_gen,
    ffi_runtime_init' = ffi_runtime_init,
    disk_gen' = disk_gen,
    client_connected' = client_connected,
    reap_pending' = reap_pending,
    stale_fork_seen' = stale_fork_seen,
    spurious_signal_fail' = spurious_signal_fail,
    slot_state' = slot_state.set(s, "running"),
    slot_gen' = slot_gen.set(s, zygote_loaded_gen),
    slot_fork_threads' = slot_fork_threads.set(s, zygote_os_threads),
    pass_receipt_gen' = pass_receipt_gen,
  }

  // 7. Forked child exits normally (ok or test failure) or dies from fatal signal
  action child_finish(s: int, outcome: str): bool = all {
    slot_state.get(s) == "running",
    Set("exited_ok", "exited_fail", "signaled").contains(outcome),
    zygote_alive' = zygote_alive,
    zygote_lock_owners' = zygote_lock_owners,
    zygote_os_threads' = zygote_os_threads,
    zygote_tainted' = zygote_tainted,
    zygote_loaded_gen' = zygote_loaded_gen,
    ffi_runtime_init' = ffi_runtime_init,
    disk_gen' = disk_gen,
    client_connected' = client_connected,
    reap_pending' = reap_pending,
    stale_fork_seen' = stale_fork_seen,
    spurious_signal_fail' = spurious_signal_fail,
    slot_state' = slot_state.set(s, outcome),
    slot_gen' = slot_gen,
    slot_fork_threads' = slot_fork_threads,
    pass_receipt_gen' = pass_receipt_gen,
  }

  // 8. Client commits normal exit result (pass receipt ONLY on exited_ok matching current disk_gen)
  action commit_normal_verdict(s: int): bool = all {
    Set("exited_ok", "exited_fail").contains(slot_state.get(s)),
    zygote_alive' = zygote_alive,
    zygote_lock_owners' = zygote_lock_owners,
    zygote_os_threads' = zygote_os_threads,
    zygote_tainted' = zygote_tainted,
    zygote_loaded_gen' = zygote_loaded_gen,
    ffi_runtime_init' = ffi_runtime_init,
    disk_gen' = disk_gen,
    client_connected' = client_connected,
    reap_pending' = reap_pending,
    stale_fork_seen' = stale_fork_seen,
    spurious_signal_fail' = spurious_signal_fail,
    slot_state' = slot_state.set(s, if (slot_state.get(s) == "exited_ok") "done_ok" else "done_fail"),
    slot_gen' = slot_gen,
    slot_fork_threads' = slot_fork_threads,
    pass_receipt_gen' =
      if (slot_state.get(s) == "exited_ok" and slot_gen.get(s) == disk_gen)
        pass_receipt_gen.set(s, slot_gen.get(s))
      else
        pass_receipt_gen,
  }

  // 9. Signaled Zygote child enters mandatory fresh-execve quarantine retry
  action quarantine_retry_signaled(s: int): bool = all {
    slot_state.get(s) == "signaled",
    zygote_alive' = zygote_alive,
    zygote_lock_owners' = zygote_lock_owners,
    zygote_os_threads' = zygote_os_threads,
    zygote_tainted' = zygote_tainted,
    zygote_loaded_gen' = zygote_loaded_gen,
    ffi_runtime_init' = ffi_runtime_init,
    disk_gen' = disk_gen,
    client_connected' = client_connected,
    reap_pending' = reap_pending,
    stale_fork_seen' = stale_fork_seen,
    spurious_signal_fail' = spurious_signal_fail,
    slot_state' = slot_state.set(s, "retrying_exec"),
    slot_gen' = slot_gen.set(s, disk_gen),
    slot_fork_threads' = slot_fork_threads,
    pass_receipt_gen' = pass_receipt_gen,
  }

  // 10. Quarantine fresh-execve retry finishes (pass or real fail)
  action finish_quarantine_retry(s: int, passed: bool): bool = all {
    slot_state.get(s) == "retrying_exec",
    zygote_alive' = zygote_alive,
    zygote_lock_owners' = zygote_lock_owners,
    zygote_os_threads' = zygote_os_threads,
    zygote_tainted' = zygote_tainted,
    zygote_loaded_gen' = zygote_loaded_gen,
    ffi_runtime_init' = ffi_runtime_init,
    disk_gen' = disk_gen,
    client_connected' = client_connected,
    reap_pending' = reap_pending,
    stale_fork_seen' = stale_fork_seen,
    spurious_signal_fail' = spurious_signal_fail,
    slot_state' = slot_state.set(s, if (passed) "done_ok" else "done_fail"),
    slot_gen' = slot_gen,
    slot_fork_threads' = slot_fork_threads,
    pass_receipt_gen' =
      if (passed and slot_gen.get(s) == disk_gen)
        pass_receipt_gen.set(s, slot_gen.get(s))
      else
        pass_receipt_gen,
  }

  // 11. Client disconnects -> immediately marks reap_pending if any children are running
  action client_disconnect = all {
    client_connected,
    zygote_alive' = zygote_alive,
    zygote_lock_owners' = zygote_lock_owners,
    zygote_os_threads' = zygote_os_threads,
    zygote_tainted' = zygote_tainted,
    zygote_loaded_gen' = zygote_loaded_gen,
    ffi_runtime_init' = ffi_runtime_init,
    disk_gen' = disk_gen,
    client_connected' = false,
    reap_pending' = has_running(slot_state),
    stale_fork_seen' = stale_fork_seen,
    spurious_signal_fail' = spurious_signal_fail,
    slot_state' = slot_state,
    slot_gen' = slot_gen,
    slot_fork_threads' = slot_fork_threads,
    pass_receipt_gen' = pass_receipt_gen,
  }

  // 12. Reap running child after disconnect/cancel (kill + waitpid)
  action reap_running_child(s: int): bool = all {
    reap_pending,
    slot_state.get(s) == "running",
    val next_st = slot_state.set(s, "idle")
    all {
      zygote_alive' = zygote_alive,
      zygote_lock_owners' = zygote_lock_owners,
      zygote_os_threads' = zygote_os_threads,
      zygote_tainted' = zygote_tainted,
      zygote_loaded_gen' = zygote_loaded_gen,
      ffi_runtime_init' = ffi_runtime_init,
      disk_gen' = disk_gen,
      client_connected' = client_connected,
      reap_pending' = has_running(next_st),
      stale_fork_seen' = stale_fork_seen,
      spurious_signal_fail' = spurious_signal_fail,
      slot_state' = next_st,
      slot_gen' = slot_gen,
      slot_fork_threads' = slot_fork_threads,
      pass_receipt_gen' = pass_receipt_gen,
    }
  }

  // 13. Recycle / shut down Zygote (ONLY after all running children have been physically reaped!)
  action recycle_zygote = all {
    zygote_alive,
    not(has_running(slot_state)),
    not(reap_pending),
    zygote_alive' = false,
    zygote_lock_owners' = 0,
    zygote_os_threads' = 1,
    zygote_tainted' = false,
    zygote_loaded_gen' = 0,
    ffi_runtime_init' = false,
    disk_gen' = disk_gen,
    client_connected' = false,
    reap_pending' = false,
    stale_fork_seen' = stale_fork_seen,
    spurious_signal_fail' = spurious_signal_fail,
    slot_state' = SLOTS.mapBy(_ => "idle"),
    slot_gen' = SLOTS.mapBy(_ => 0),
    slot_fork_threads' = SLOTS.mapBy(_ => 1),
    pass_receipt_gen' = SLOTS.mapBy(_ => 0),
  }

  action step = any {
    start_zygote,
    client_connect,
    prewarm_pure_unexpected_thread,
    prewarm_ffi_metadata_only,
    edit_library_on_disk,
    nondet s = oneOf(SLOTS)
    fork_test(s),
    nondet s = oneOf(SLOTS)
    nondet out = oneOf(Set("exited_ok", "exited_fail", "signaled"))
    child_finish(s, out),
    nondet s = oneOf(SLOTS)
    commit_normal_verdict(s),
    nondet s = oneOf(SLOTS)
    quarantine_retry_signaled(s),
    nondet s = oneOf(SLOTS)
    nondet passed = oneOf(Set(true, false))
    finish_quarantine_retry(s, passed),
    client_disconnect,
    nondet s = oneOf(SLOTS)
    reap_running_child(s),
    recycle_zygote,
  }

  // =========================================================================
  // 8 Safety Invariants
  // =========================================================================

  val inv_NeverForkMultiThreaded: bool =
    SLOTS.forall(s => slot_fork_threads.get(s) == 1)

  val inv_PureMetadataOnlyForFFIModules: bool =
    not(ffi_runtime_init)

  val inv_StatValidatedZeroStaleCode: bool =
    not(stale_fork_seen)

  val inv_SingleOwnerZygoteLock: bool =
    zygote_lock_owners >= 0
      and zygote_lock_owners <= 1
      and (zygote_lock_owners == 1) == zygote_alive

  val inv_ZeroOrphanChildrenOnDisconnectOrRecycle: bool =
    not(zygote_alive) implies not(has_running(slot_state))

  val inv_SignalCrashQuarantineRetryNoFalseFailure: bool =
    not(spurious_signal_fail)

  val inv_NeverCacheFailedOrStaleVerdict: bool =
    SLOTS.forall(s =>
      (pass_receipt_gen.get(s) > 0) implies
        (slot_state.get(s) == "done_ok" and pass_receipt_gen.get(s) <= disk_gen))

  val inv_HermeticSessionDrainBeforeRecycle: bool =
    (not(client_connected) and not(reap_pending)) implies not(has_running(slot_state))

  val inv_All: bool = all {
    inv_NeverForkMultiThreaded,
    inv_PureMetadataOnlyForFFIModules,
    inv_StatValidatedZeroStaleCode,
    inv_SingleOwnerZygoteLock,
    inv_ZeroOrphanChildrenOnDisconnectOrRecycle,
    inv_SignalCrashQuarantineRetryNoFalseFailure,
    inv_NeverCacheFailedOrStaleVerdict,
    inv_HermeticSessionDrainBeforeRecycle,
  }

  // =========================================================================
  // 8 Red-Team Adversarial Mutants (MUST ALL BE CAUGHT BY TLC!)
  // =========================================================================

  // M1: Fork even when OS thread count > 1 (multi-thread fork UB)
  action m1_fork_multithreaded = all {
    zygote_alive,
    client_connected,
    zygote_os_threads == 2,
    slot_state.get(1) == "idle",
    zygote_alive' = zygote_alive,
    zygote_lock_owners' = zygote_lock_owners,
    zygote_os_threads' = zygote_os_threads,
    zygote_tainted' = zygote_tainted,
    zygote_loaded_gen' = zygote_loaded_gen,
    ffi_runtime_init' = ffi_runtime_init,
    disk_gen' = disk_gen,
    client_connected' = client_connected,
    reap_pending' = reap_pending,
    stale_fork_seen' = stale_fork_seen,
    spurious_signal_fail' = spurious_signal_fail,
    slot_state' = slot_state.set(1, "running"),
    slot_gen' = slot_gen.set(1, zygote_loaded_gen),
    slot_fork_threads' = slot_fork_threads.set(1, zygote_os_threads),
    pass_receipt_gen' = pass_receipt_gen,
  }

  // M2: Run runtime init on FFI/Metal/actor module in Zygote before fork
  action m2_ffi_runtime_init = all {
    zygote_alive,
    not(ffi_runtime_init),
    zygote_alive' = zygote_alive,
    zygote_lock_owners' = zygote_lock_owners,
    zygote_os_threads' = zygote_os_threads,
    zygote_tainted' = zygote_tainted,
    zygote_loaded_gen' = zygote_loaded_gen,
    ffi_runtime_init' = true,
    disk_gen' = disk_gen,
    client_connected' = client_connected,
    reap_pending' = reap_pending,
    stale_fork_seen' = stale_fork_seen,
    spurious_signal_fail' = spurious_signal_fail,
    slot_state' = slot_state,
    slot_gen' = slot_gen,
    slot_fork_threads' = slot_fork_threads,
    pass_receipt_gen' = pass_receipt_gen,
  }

  // M3: Fork without stat-validating watched files after disk_gen advanced
  action m3_fork_stale_code = all {
    zygote_alive,
    client_connected,
    zygote_loaded_gen < disk_gen,
    slot_state.get(1) == "idle",
    zygote_alive' = zygote_alive,
    zygote_lock_owners' = zygote_lock_owners,
    zygote_os_threads' = zygote_os_threads,
    zygote_tainted' = zygote_tainted,
    zygote_loaded_gen' = zygote_loaded_gen,
    ffi_runtime_init' = ffi_runtime_init,
    disk_gen' = disk_gen,
    client_connected' = client_connected,
    reap_pending' = reap_pending,
    stale_fork_seen' = true,
    spurious_signal_fail' = spurious_signal_fail,
    slot_state' = slot_state.set(1, "running"),
    slot_gen' = slot_gen.set(1, zygote_loaded_gen),
    slot_fork_threads' = slot_fork_threads.set(1, 1),
    pass_receipt_gen' = pass_receipt_gen,
  }

  // M4: Split-brain second resident Zygote without flock LOCK_EX
  action m4_split_brain_zygote = all {
    zygote_alive,
    zygote_lock_owners == 1,
    zygote_alive' = true,
    zygote_lock_owners' = 2,
    zygote_os_threads' = zygote_os_threads,
    zygote_tainted' = zygote_tainted,
    zygote_loaded_gen' = zygote_loaded_gen,
    ffi_runtime_init' = ffi_runtime_init,
    disk_gen' = disk_gen,
    client_connected' = client_connected,
    reap_pending' = reap_pending,
    stale_fork_seen' = stale_fork_seen,
    spurious_signal_fail' = spurious_signal_fail,
    slot_state' = slot_state,
    slot_gen' = slot_gen,
    slot_fork_threads' = slot_fork_threads,
    pass_receipt_gen' = pass_receipt_gen,
  }

  // M5: Shut down Zygote while forked children are still running (orphan leak)
  action m5_recycle_with_orphans = all {
    zygote_alive,
    has_running(slot_state),
    zygote_alive' = false,
    zygote_lock_owners' = 0,
    zygote_os_threads' = 1,
    zygote_tainted' = false,
    zygote_loaded_gen' = 0,
    ffi_runtime_init' = false,
    disk_gen' = disk_gen,
    client_connected' = false,
    reap_pending' = false,
    stale_fork_seen' = stale_fork_seen,
    spurious_signal_fail' = spurious_signal_fail,
    slot_state' = slot_state,
    slot_gen' = slot_gen,
    slot_fork_threads' = slot_fork_threads,
    pass_receipt_gen' = pass_receipt_gen,
  }

  // M6: Report signaled child directly as failed without fresh execve quarantine retry
  action m6_skip_signal_quarantine = all {
    slot_state.get(1) == "signaled",
    zygote_alive' = zygote_alive,
    zygote_lock_owners' = zygote_lock_owners,
    zygote_os_threads' = zygote_os_threads,
    zygote_tainted' = zygote_tainted,
    zygote_loaded_gen' = zygote_loaded_gen,
    ffi_runtime_init' = ffi_runtime_init,
    disk_gen' = disk_gen,
    client_connected' = client_connected,
    reap_pending' = reap_pending,
    stale_fork_seen' = stale_fork_seen,
    spurious_signal_fail' = true,
    slot_state' = slot_state.set(1, "done_fail"),
    slot_gen' = slot_gen,
    slot_fork_threads' = slot_fork_threads,
    pass_receipt_gen' = pass_receipt_gen,
  }

  // M7: Publish pass receipt on a failed test
  action m7_cache_failed_receipt = all {
    slot_state.get(1) == "exited_fail",
    zygote_alive' = zygote_alive,
    zygote_lock_owners' = zygote_lock_owners,
    zygote_os_threads' = zygote_os_threads,
    zygote_tainted' = zygote_tainted,
    zygote_loaded_gen' = zygote_loaded_gen,
    ffi_runtime_init' = ffi_runtime_init,
    disk_gen' = disk_gen,
    client_connected' = client_connected,
    reap_pending' = reap_pending,
    stale_fork_seen' = stale_fork_seen,
    spurious_signal_fail' = spurious_signal_fail,
    slot_state' = slot_state.set(1, "done_fail"),
    slot_gen' = slot_gen,
    slot_fork_threads' = slot_fork_threads,
    pass_receipt_gen' = pass_receipt_gen.set(1, disk_gen),
  }

  // M8: Disconnect client without marking reap_pending while child still running
  action m8_disconnect_without_reap = all {
    client_connected,
    has_running(slot_state),
    zygote_alive' = zygote_alive,
    zygote_lock_owners' = zygote_lock_owners,
    zygote_os_threads' = zygote_os_threads,
    zygote_tainted' = zygote_tainted,
    zygote_loaded_gen' = zygote_loaded_gen,
    ffi_runtime_init' = ffi_runtime_init,
    disk_gen' = disk_gen,
    client_connected' = false,
    reap_pending' = false,
    stale_fork_seen' = stale_fork_seen,
    spurious_signal_fail' = spurious_signal_fail,
    slot_state' = slot_state,
    slot_gen' = slot_gen,
    slot_fork_threads' = slot_fork_threads,
    pass_receipt_gen' = pass_receipt_gen,
  }

  action step_m1 = any { step, m1_fork_multithreaded }
  action step_m2 = any { step, m2_ffi_runtime_init }
  action step_m3 = any { step, m3_fork_stale_code }
  action step_m4 = any { step, m4_split_brain_zygote }
  action step_m5 = any { step, m5_recycle_with_orphans }
  action step_m6 = any { step, m6_skip_signal_quarantine }
  action step_m7 = any { step, m7_cache_failed_receipt }
  action step_m8 = any { step, m8_disconnect_without_reap }
}
