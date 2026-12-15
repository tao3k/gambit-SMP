// fiber_p109_generic_select_barrier_zero_ofd.qnt
//
// Unbounded-state Quint formal model for Program P109:
//   - Generic multi-endpoint select with reusable `pctx` (`#(regs entry deadline tnode io-gens)`)
//     and `gctx` (`val-slot` zero-closure handoff), prefix arm registration & exact rollback,
//     anti-ABA fresh entry per round, and SATB clean teardown.
//   - Cyclic 6-slot timed barrier (`#(est fk 'timeout tnode bar deadline)`) with unbounded
//     generation counter, exact participant conservation (`remaining + active_waiters == parties`),
//     found-guarded no-double-refund timeout callback, and single-wake exclusivity.

module fiber_p109_generic_select_barrier_zero_ofd {

  // === Subsystem A: Generic Multi-Endpoint Select (`pctx` / `gctx`) ===
  // sel_phase: 0=IDLE, 1=REGISTERING, 2=PARKED, 3=WOKEN, 4=ABORTED
  var sel_round: int           // unbounded monotonically increasing round id
  var sel_phase: int
  var sel_n_arms: int
  var sel_reg_cnt: int         // number of arms currently holding `entry` (0..sel_n_arms)
  var sel_entry_state: int     // 0=REGISTERING, 1=PARKED, 2=CLAIMED, 3=EARLY_SIGNAL
  var sel_entry_fk: int        // 0=#f, 1=live fk
  var sel_pctx_entry: int      // 0=#f, 1=live entry in pctx[1]
  var sel_pctx_tnode: int      // 0=#f, 1=live timer in pctx[3]
  var sel_gctx_val: int        // 0=#f, >0=winning payload in gctx[7]
  var sel_wakes: int           // wakes in current round (must be <= 1)
  var sel_stale_round: int     // delayed waker holding an earlier round id
  var sel_bad_wake: bool

  // === Subsystem B: Cyclic 6-Slot Timed Barrier ===
  // bar_est: 0=ARMING, 1=PARKED, 2=WOKEN, 3=EARLY_WOKEN, 4=TIMED_OUT
  var bar_parties: int
  var bar_remaining: int
  var bar_gen: int             // unbounded monotonically increasing barrier generation
  var bar_plain_waiters: int   // waiters in plain wait-q
  var bar_timed_active: bool   // whether tracked timed follower has an active 6-slot entry
  var bar_timed_linked: bool   // whether tracked entry is still linked in timed-q
  var bar_est: int
  var bar_entry_fk: int        // slot 1
  var bar_entry_tnode: int     // slot 3
  var bar_wakes: int           // wakes for tracked entry in current round (must be <= 1)
  var bar_bad_wake: bool

  action init = all {
    sel_round' = 1,
    sel_phase' = 0,
    sel_n_arms' = 4,
    sel_reg_cnt' = 0,
    sel_entry_state' = 0,
    sel_entry_fk' = 0,
    sel_pctx_entry' = 0,
    sel_pctx_tnode' = 0,
    sel_gctx_val' = 0,
    sel_wakes' = 0,
    sel_stale_round' = 0,
    sel_bad_wake' = false,

    bar_parties' = 4,
    bar_remaining' = 4,
    bar_gen' = 0,
    bar_plain_waiters' = 0,
    bar_timed_active' = false,
    bar_timed_linked' = false,
    bar_est' = 0,
    bar_entry_fk' = 0,
    bar_entry_tnode' = 0,
    bar_wakes' = 0,
    bar_bad_wake' = false,
  }

  action keep_sel = all {
    sel_round' = sel_round,
    sel_phase' = sel_phase,
    sel_n_arms' = sel_n_arms,
    sel_reg_cnt' = sel_reg_cnt,
    sel_entry_state' = sel_entry_state,
    sel_entry_fk' = sel_entry_fk,
    sel_pctx_entry' = sel_pctx_entry,
    sel_pctx_tnode' = sel_pctx_tnode,
    sel_gctx_val' = sel_gctx_val,
    sel_wakes' = sel_wakes,
    sel_stale_round' = sel_stale_round,
    sel_bad_wake' = sel_bad_wake,
  }

  action keep_bar = all {
    bar_parties' = bar_parties,
    bar_remaining' = bar_remaining,
    bar_gen' = bar_gen,
    bar_plain_waiters' = bar_plain_waiters,
    bar_timed_active' = bar_timed_active,
    bar_timed_linked' = bar_timed_linked,
    bar_est' = bar_est,
    bar_entry_fk' = bar_entry_fk,
    bar_entry_tnode' = bar_entry_tnode,
    bar_wakes' = bar_wakes,
    bar_bad_wake' = bar_bad_wake,
  }

  // --- Subsystem A Actions ---

  // Start registering a fresh entry in pctx[1] with pre-published fk
  action sel_start_reg = all {
    sel_phase == 0,
    sel_phase' = 1,
    sel_reg_cnt' = 0,
    sel_entry_state' = 0,
    sel_entry_fk' = 1,
    sel_pctx_entry' = 1,
    sel_pctx_tnode' = 0,
    sel_gctx_val' = 0,
    sel_wakes' = 0,
    sel_round' = sel_round,
    sel_n_arms' = sel_n_arms,
    sel_stale_round' = sel_stale_round,
    sel_bad_wake' = sel_bad_wake,
    keep_bar,
  }

  // Register one more arm (0 -> 1 -> ... -> sel_n_arms)
  action sel_reg_one_arm = all {
    sel_phase == 1,
    sel_reg_cnt < sel_n_arms,
    sel_reg_cnt' = sel_reg_cnt + 1,
    sel_round' = sel_round,
    sel_phase' = sel_phase,
    sel_n_arms' = sel_n_arms,
    sel_entry_state' = sel_entry_state,
    sel_entry_fk' = sel_entry_fk,
    sel_pctx_entry' = sel_pctx_entry,
    sel_pctx_tnode' = sel_pctx_tnode,
    sel_gctx_val' = sel_gctx_val,
    sel_wakes' = sel_wakes,
    sel_stale_round' = sel_stale_round,
    sel_bad_wake' = sel_bad_wake,
    keep_bar,
  }

  // Early I/O epoch abort during prefix registration: unregister strictly prefix `sel_reg_cnt`
  action sel_abort_prefix = all {
    sel_phase == 1,
    sel_phase' = 4,
    sel_reg_cnt' = 0,
    sel_entry_state' = 3,
    sel_entry_fk' = 0,
    sel_pctx_entry' = 0,
    sel_pctx_tnode' = 0,
    sel_stale_round' = sel_round,
    sel_round' = sel_round,
    sel_n_arms' = sel_n_arms,
    sel_gctx_val' = sel_gctx_val,
    sel_wakes' = sel_wakes,
    sel_bad_wake' = sel_bad_wake,
    keep_bar,
  }

  // All arms registered: schedule timer into pctx[3] pre-publish and CAS(0 -> 1)
  action sel_commit_park = all {
    sel_phase == 1,
    sel_reg_cnt == sel_n_arms,
    sel_entry_state == 0,
    sel_phase' = 2,
    sel_pctx_tnode' = 1,
    sel_entry_state' = 1,
    sel_round' = sel_round,
    sel_n_arms' = sel_n_arms,
    sel_reg_cnt' = sel_reg_cnt,
    sel_entry_fk' = sel_entry_fk,
    sel_pctx_entry' = sel_pctx_entry,
    sel_gctx_val' = sel_gctx_val,
    sel_wakes' = sel_wakes,
    sel_stale_round' = sel_stale_round,
    sel_bad_wake' = sel_bad_wake,
    keep_bar,
  }

  // Concurrent endpoint or timer claims entry (1->2 wakes fk once, 0->3 early signal)
  action sel_waker_or_timer = all {
    (sel_phase == 1 or sel_phase == 2),
    sel_reg_cnt > 0,
    sel_entry_state' = if (sel_entry_state == 1) 2
                       else if (sel_entry_state == 0) 3
                       else sel_entry_state,
    sel_phase' = if (sel_entry_state == 1) 3 else sel_phase,
    sel_wakes' = if (sel_entry_state == 1) (sel_wakes + 1) else sel_wakes,
    sel_bad_wake' = (sel_bad_wake or (sel_entry_state == 1 and sel_entry_fk == 0)),
    sel_stale_round' = sel_round,
    sel_round' = sel_round,
    sel_n_arms' = sel_n_arms,
    sel_reg_cnt' = sel_reg_cnt,
    sel_entry_fk' = sel_entry_fk,
    sel_pctx_entry' = sel_pctx_entry,
    sel_pctx_tnode' = sel_pctx_tnode,
    sel_gctx_val' = sel_gctx_val,
    keep_bar,
  }

  // Stale waker from earlier round arrives: anti-ABA round isolation makes it a no-op
  action sel_stale_waker_noop = all {
    sel_stale_round > 0,
    sel_stale_round < sel_round,
    keep_sel,
    keep_bar,
  }

  // Woken/aborted fiber cancels timer, unregisters all arms, clears SATB refs, polls into gctx[7] and clears gctx[7]
  action sel_finish_round = all {
    (sel_phase == 3 or sel_phase == 4),
    sel_round' = sel_round + 1,
    sel_phase' = 0,
    sel_reg_cnt' = 0,
    sel_entry_state' = 0,
    sel_entry_fk' = 0,
    sel_pctx_entry' = 0,
    sel_pctx_tnode' = 0,
    sel_gctx_val' = 0,
    sel_wakes' = 0,
    sel_n_arms' = sel_n_arms,
    sel_stale_round' = sel_stale_round,
    sel_bad_wake' = sel_bad_wake,
    keep_bar,
  }

  // --- Subsystem B Actions (Cyclic 6-Slot Timed Barrier) ---

  // Plain follower arrives when remaining > 1
  action bar_plain_arrive = all {
    bar_remaining > 1,
    bar_remaining' = bar_remaining - 1,
    bar_plain_waiters' = bar_plain_waiters + 1,
    bar_parties' = bar_parties,
    bar_gen' = bar_gen,
    bar_timed_active' = bar_timed_active,
    bar_timed_linked' = bar_timed_linked,
    bar_est' = bar_est,
    bar_entry_fk' = bar_entry_fk,
    bar_entry_tnode' = bar_entry_tnode,
    bar_wakes' = bar_wakes,
    bar_bad_wake' = bar_bad_wake,
    keep_sel,
  }

  // Tracked timed follower links 6-slot entry with pre-publish fk & tnode when remaining > 1
  action bar_timed_arrive = all {
    not(bar_timed_active),
    bar_remaining > 1,
    bar_remaining' = bar_remaining - 1,
    bar_timed_active' = true,
    bar_timed_linked' = true,
    bar_est' = 0,
    bar_entry_fk' = 1,
    bar_entry_tnode' = 1,
    bar_wakes' = 0,
    bar_parties' = bar_parties,
    bar_gen' = bar_gen,
    bar_plain_waiters' = bar_plain_waiters,
    bar_bad_wake' = bar_bad_wake,
    keep_sel,
  }

  // Tracked timed follower commits CAS(est: 0 -> 1)
  action bar_timed_commit_park = all {
    bar_timed_active,
    bar_est == 0,
    bar_est' = 1,
    bar_parties' = bar_parties,
    bar_remaining' = bar_remaining,
    bar_gen' = bar_gen,
    bar_plain_waiters' = bar_plain_waiters,
    bar_timed_active' = bar_timed_active,
    bar_timed_linked' = bar_timed_linked,
    bar_entry_fk' = bar_entry_fk,
    bar_entry_tnode' = bar_entry_tnode,
    bar_wakes' = bar_wakes,
    bar_bad_wake' = bar_bad_wake,
    keep_sel,
  }

  // Leader arrives when remaining == 1: bumps gen, resets remaining=parties, drains wait-q & timed-q
  action bar_leader_complete = all {
    bar_remaining == 1,
    bar_remaining' = bar_parties,
    bar_gen' = bar_gen + 1,
    bar_plain_waiters' = 0,
    bar_timed_linked' = false,
    bar_est' = if (bar_timed_linked and bar_est == 1) 2
               else if (bar_timed_linked and bar_est == 0) 3
               else bar_est,
    bar_wakes' = if (bar_timed_linked and bar_est == 1) (bar_wakes + 1) else bar_wakes,
    bar_bad_wake' = (bar_bad_wake or (bar_timed_linked and bar_est == 1 and bar_entry_fk == 0)),
    bar_parties' = bar_parties,
    bar_timed_active' = bar_timed_active,
    bar_entry_fk' = bar_entry_fk,
    bar_entry_tnode' = bar_entry_tnode,
    keep_sel,
  }

  // Timer callback %bar-timeout-entry!: unlinks & refunds remaining += 1 strictly iff still linked!
  action bar_timeout_callback = all {
    bar_timed_active,
    bar_entry_tnode == 1,
    bar_remaining' = if (bar_timed_linked) (bar_remaining + 1) else bar_remaining,
    bar_timed_linked' = false,
    bar_est' = if (bar_timed_linked and (bar_est == 0 or bar_est == 1)) 4 else bar_est,
    bar_wakes' = if (bar_timed_linked and bar_est == 1) (bar_wakes + 1) else bar_wakes,
    bar_bad_wake' = (bar_bad_wake or (bar_timed_linked and bar_est == 1 and bar_entry_fk == 0)),
    bar_parties' = bar_parties,
    bar_gen' = bar_gen,
    bar_plain_waiters' = bar_plain_waiters,
    bar_timed_active' = bar_timed_active,
    bar_entry_fk' = bar_entry_fk,
    bar_entry_tnode' = bar_entry_tnode,
    keep_sel,
  }

  // Tracked timed follower finishes (woken or aborted): cancels tnode, clears fk & tnode
  action bar_timed_finish = all {
    bar_timed_active,
    (bar_est == 2 or bar_est == 3 or bar_est == 4),
    bar_timed_active' = false,
    bar_est' = 0,
    bar_entry_fk' = 0,
    bar_entry_tnode' = 0,
    bar_wakes' = 0,
    bar_parties' = bar_parties,
    bar_remaining' = bar_remaining,
    bar_gen' = bar_gen,
    bar_plain_waiters' = bar_plain_waiters,
    bar_timed_linked' = bar_timed_linked,
    bar_bad_wake' = bar_bad_wake,
    keep_sel,
  }

  action step = any {
    sel_start_reg,
    sel_reg_one_arm,
    sel_abort_prefix,
    sel_commit_park,
    sel_waker_or_timer,
    sel_stale_waker_noop,
    sel_finish_round,
    bar_plain_arrive,
    bar_timed_arrive,
    bar_timed_commit_park,
    bar_leader_complete,
    bar_timeout_callback,
    bar_timed_finish,
  }

  // --- Invariants ---
  val inv_sel_safety =
    not(sel_bad_wake) and
    sel_wakes <= 1 and
    sel_reg_cnt >= 0 and sel_reg_cnt <= sel_n_arms and
    ((sel_phase == 2) implies (sel_entry_fk == 1 and sel_pctx_entry == 1 and sel_pctx_tnode == 1)) and
    ((sel_phase == 0) implies (sel_entry_fk == 0 and sel_pctx_entry == 0 and sel_pctx_tnode == 0 and sel_reg_cnt == 0 and sel_gctx_val == 0))

  val bar_active_linked = bar_plain_waiters + (if (bar_timed_linked) 1 else 0)

  val inv_bar_conservation =
    bar_remaining >= 1 and
    bar_remaining <= bar_parties and
    bar_remaining + bar_active_linked == bar_parties and
    bar_gen >= 0

  val inv_bar_timed_safety =
    not(bar_bad_wake) and
    bar_wakes <= 1 and
    ((bar_timed_active and bar_est == 1) implies (bar_entry_fk == 1 and bar_entry_tnode == 1)) and
    (not(bar_timed_active) implies (bar_entry_fk == 0 and bar_entry_tnode == 0 and not(bar_timed_linked)))

  val inv = inv_sel_safety and inv_bar_conservation and inv_bar_timed_safety

  // --- 4 Blue Tests + 4 Red Bug-Injection Tests (8/8) ---

  run blue1_sel_park_wake_anti_aba_test =
    init
      .then(sel_start_reg)
      .then(sel_reg_one_arm)
      .then(sel_reg_one_arm)
      .then(sel_reg_one_arm)
      .then(sel_reg_one_arm)
      .then(sel_commit_park)
      .then(sel_waker_or_timer)
      .then(sel_finish_round)
      .then(sel_start_reg)
      .then(sel_stale_waker_noop)
      .then(all { assert(inv and sel_round == 2), keep_sel, keep_bar })

  run blue2_sel_early_prefix_abort_test =
    init
      .then(sel_start_reg)
      .then(sel_reg_one_arm)
      .then(sel_reg_one_arm)
      .then(sel_abort_prefix)
      .then(sel_finish_round)
      .then(all { assert(inv and sel_reg_cnt == 0 and sel_pctx_entry == 0), keep_sel, keep_bar })

  run blue3_bar_timed_timeout_refund_then_complete_test =
    init
      .then(bar_plain_arrive)
      .then(bar_timed_arrive)
      .then(bar_timed_commit_park)
      .then(bar_timeout_callback)
      .then(bar_timed_finish)
      .then(bar_plain_arrive)
      .then(bar_plain_arrive)
      .then(bar_leader_complete)
      .then(all { assert(inv and bar_gen == 1 and bar_remaining == 4), keep_sel, keep_bar })

  run blue4_bar_leader_beats_late_timer_no_double_refund_test =
    init
      .then(bar_plain_arrive)
      .then(bar_plain_arrive)
      .then(bar_timed_arrive)
      .then(bar_timed_commit_park)
      .then(bar_leader_complete)
      .then(bar_timeout_callback)
      .then(bar_timed_finish)
      .then(all { assert(inv and bar_gen == 1 and bar_remaining == 4 and bar_wakes == 0), keep_sel, keep_bar })

  // Red 1: Prefix abort over-unregisters -> negative sel_reg_cnt breaks inv_sel_safety
  run red1_sel_underflow_fails_test =
    init
      .then(all {
        sel_reg_cnt' = -1,
        sel_round' = sel_round, sel_phase' = 0, sel_n_arms' = sel_n_arms,
        sel_entry_state' = 0, sel_entry_fk' = 0, sel_pctx_entry' = 0, sel_pctx_tnode' = 0,
        sel_gctx_val' = 0, sel_wakes' = 0, sel_stale_round' = 0, sel_bad_wake' = false,
        keep_bar,
      })
      .then(all { assert(not(inv_sel_safety)), keep_sel, keep_bar })

  // Red 2: Zombie pctx_entry left on idle breaks inv_sel_safety
  run red2_sel_zombie_pctx_fails_test =
    init
      .then(all {
        sel_pctx_entry' = 1,
        sel_round' = sel_round, sel_phase' = 0, sel_n_arms' = sel_n_arms,
        sel_reg_cnt' = 0, sel_entry_state' = 0, sel_entry_fk' = 0, sel_pctx_tnode' = 0,
        sel_gctx_val' = 0, sel_wakes' = 0, sel_stale_round' = 0, sel_bad_wake' = false,
        keep_bar,
      })
      .then(all { assert(not(inv_sel_safety)), keep_sel, keep_bar })

  // Red 3: Blind barrier refund after leader completion breaks inv_bar_conservation
  run red3_bar_double_refund_fails_test =
    init
      .then(all {
        bar_remaining' = 5,
        bar_parties' = bar_parties, bar_gen' = 1, bar_plain_waiters' = 0,
        bar_timed_active' = false, bar_timed_linked' = false, bar_est' = 0,
        bar_entry_fk' = 0, bar_entry_tnode' = 0, bar_wakes' = 0, bar_bad_wake' = false,
        keep_sel,
      })
      .then(all { assert(not(inv_bar_conservation)), keep_sel, keep_bar })

  // Red 4: Double wake (leader + timer) breaks inv_bar_timed_safety
  run red4_bar_double_wake_fails_test =
    init
      .then(all {
        bar_wakes' = 2,
        bar_parties' = bar_parties, bar_remaining' = bar_remaining, bar_gen' = bar_gen,
        bar_plain_waiters' = 0, bar_timed_active' = true, bar_timed_linked' = false,
        bar_est' = 2, bar_entry_fk' = 1, bar_entry_tnode' = 1, bar_bad_wake' = false,
        keep_sel,
      })
      .then(all { assert(not(inv_bar_timed_safety)), keep_sel, keep_bar })
}
