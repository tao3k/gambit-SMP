/*
 * Program P10 / Stage M58 / Phase C111:
 * CBMC PSO Verification Harness for Zero-Syscall Multi-FD Edge-Epoch Dekker
 * `fiber-select` Protocol (2 FDs + independent Waiter B + 2 Concurrent Pollers).
 *
 * Clean build:
 *   cbmc --mm pso --unwind 6 --unwinding-assertions verification/cbmc/fiber-io-select-edge-dekker-smp/harness.c
 *
 * Negative mutants (all 5 MUST fail with rc=10):
 *   -DMUTANT_SKIP_GEN_CHECK         : skip cur_gen != seen_gen check -> lost wakeup
 *   -DMUTANT_RELAXED_DEKKER         : relaxed has_waiter/r_gen under PSO -> lost wakeup
 *   -DMUTANT_ABORT_CLOBBERS_WAITER_B: abort clears has_waiter unconditionally -> Waiter B lost
 *   -DMUTANT_NO_EARLY_SIGNAL_STATE  : poller wakes fk during REGISTERING -> premature/double wake
 *   -DMUTANT_DOUBLE_WAKE_NO_CAS     : simultaneous fd0 & fd1 wakes without CAS -> double wake
 */

#include <assert.h>
#include <stdint.h>

extern void __CPROVER_assume(_Bool);
extern void __CPROVER_assert(_Bool, const char *);
extern void __CPROVER_atomic_begin(void);
extern void __CPROVER_atomic_end(void);
extern void __CPROVER_fence(const char *kind, ...);
extern int nondet_int(void);

static inline void fence_seq(void) {
  __CPROVER_fence("WWfence", "RRfence", "RWfence", "WRfence", "WWcumul", "RWcumul");
}

static inline void fence_acq(void) {
  __CPROVER_fence("RRfence", "RWfence", "RWcumul");
}

static inline void fence_rel(void) {
  __CPROVER_fence("WWfence", "RWfence", "WWcumul");
}

/* Entry states: 0=REGISTERING, 1=PARKED, 2=CLAIMED, 3=EARLY_SIGNAL */
static int entry_state = 0;
static int sel_wakes = 0;
static int sel_aborted = 0;
static int sel_parked_flag = 0;

/* FD 0 (shared with independent Waiter B) */
static int data0 = 0;
static int edge0 = 0;
static int r_gen0 = 0;
static int has_w0 = 0;
static int lock0 = 0;
static int sel_linked0 = 0;
static int waiter_b_linked = 0;
static int waiter_b_woken = 0;

/* FD 1 */
static int data1 = 0;
static int edge1 = 0;
static int r_gen1 = 0;
static int has_w1 = 0;
static int lock1 = 0;
static int sel_linked1 = 0;

static int t_sel_done = 0;
static int t_p0_done = 0;
static int t_p1_done = 0;

static void spin_lock0(void) {
  __CPROVER_atomic_begin();
  __CPROVER_assume(lock0 == 0);
  lock0 = 1;
  __CPROVER_atomic_end();
  fence_acq();
}

static void spin_unlock0(void) {
  fence_rel();
  lock0 = 0;
}

static void spin_lock1(void) {
  __CPROVER_atomic_begin();
  __CPROVER_assume(lock1 == 0);
  lock1 = 1;
  __CPROVER_atomic_end();
  fence_acq();
}

static void spin_unlock1(void) {
  fence_rel();
  lock1 = 0;
}

static void wake_select_entry(void) {
#ifdef MUTANT_DOUBLE_WAKE_NO_CAS
  fence_seq();
  int st = entry_state;
  if (st == 1) {
    entry_state = 2;
    fence_seq();
    __CPROVER_atomic_begin();
    sel_wakes = sel_wakes + 1;
    __CPROVER_atomic_end();
  } else if (st == 0) {
    entry_state = 3;
    fence_seq();
  }
#elif defined(MUTANT_NO_EARLY_SIGNAL_STATE)
  int woken = 0;
  __CPROVER_atomic_begin();
  if (entry_state == 0 || entry_state == 1) {
    entry_state = 2;
    woken = 1;
  }
  __CPROVER_atomic_end();
  if (woken) {
    __CPROVER_atomic_begin();
    sel_wakes = sel_wakes + 1;
    __CPROVER_atomic_end();
  }
#else
  int woken = 0;
  __CPROVER_atomic_begin();
  if (entry_state == 0) {
    entry_state = 3;
  } else if (entry_state == 1) {
    entry_state = 2;
    woken = 1;
  }
  __CPROVER_atomic_end();
  fence_seq();
  if (woken) {
    __CPROVER_atomic_begin();
    sel_wakes = sel_wakes + 1;
    __CPROVER_atomic_end();
  }
#endif
}

static void poller_harvest_fd0(void) {
  int got = 0;
  __CPROVER_atomic_begin();
  if (edge0) { edge0 = 0; got = 1; }
  __CPROVER_atomic_end();
  if (!got) return;

  r_gen0 = r_gen0 + 1;
#ifndef MUTANT_RELAXED_DEKKER
  fence_seq();
#endif
  int hw = has_w0;
  if (!hw) return;

  int wake_sel = 0;
  int wake_b = 0;
  spin_lock0();
  if (sel_linked0) {
    sel_linked0 = 0;
    wake_sel = 1;
  }
  if (waiter_b_linked) {
    waiter_b_linked = 0;
    wake_b = 1;
  }
  has_w0 = 0;
  fence_seq();
  spin_unlock0();

  if (wake_sel) wake_select_entry();
  if (wake_b) {
    fence_rel();
    waiter_b_woken = 1;
  }
}

static void poller_harvest_fd1(void) {
  int got = 0;
  __CPROVER_atomic_begin();
  if (edge1) { edge1 = 0; got = 1; }
  __CPROVER_atomic_end();
  if (!got) return;

  r_gen1 = r_gen1 + 1;
#ifndef MUTANT_RELAXED_DEKKER
  fence_seq();
#endif
  int hw = has_w1;
  if (!hw) return;

  int wake_sel = 0;
  spin_lock1();
  if (sel_linked1) {
    sel_linked1 = 0;
    wake_sel = 1;
  }
  has_w1 = 0;
  fence_seq();
  spin_unlock1();

  if (wake_sel) wake_select_entry();
}

static void unregister_fd0(void) {
  spin_lock0();
  sel_linked0 = 0;
#ifdef MUTANT_ABORT_CLOBBERS_WAITER_B
  has_w0 = 0;
#else
  if (!waiter_b_linked) {
    has_w0 = 0;
  }
#endif
  fence_seq();
  spin_unlock0();
}

static void unregister_fd1(void) {
  spin_lock1();
  sel_linked1 = 0;
  has_w1 = 0;
  fence_seq();
  spin_unlock1();
}

static int register_fd0(int seen_gen) {
  spin_lock0();
  has_w0 = 1;
#ifndef MUTANT_RELAXED_DEKKER
  fence_seq();
#endif
  int cur_gen = r_gen0;
#ifndef MUTANT_SKIP_GEN_CHECK
  if (cur_gen != seen_gen) {
#ifdef MUTANT_ABORT_CLOBBERS_WAITER_B
    has_w0 = 0;
#else
    if (!waiter_b_linked) {
      has_w0 = 0;
    }
#endif
    fence_seq();
    spin_unlock0();
    return 0;
  }
#endif
  sel_linked0 = 1;
  spin_unlock0();
  return 1;
}

static int register_fd1(int seen_gen) {
  spin_lock1();
  has_w1 = 1;
#ifndef MUTANT_RELAXED_DEKKER
  fence_seq();
#endif
  int cur_gen = r_gen1;
#ifndef MUTANT_SKIP_GEN_CHECK
  if (cur_gen != seen_gen) {
    has_w1 = 0;
    fence_seq();
    spin_unlock1();
    return 0;
  }
#endif
  sel_linked1 = 1;
  spin_unlock1();
  return 1;
}

static void selector_thread(void) {
  /* Snapshot seen_gen BEFORE non-blocking read probe */
  int sg0 = r_gen0;
  fence_acq();
  int d0 = data0;
  if (d0) {
    sel_aborted = 1;
    fence_seq();
    t_sel_done = 1;
    return;
  }
  int sg1 = r_gen1;
  fence_acq();
  int d1 = data1;
  if (d1) {
    sel_aborted = 1;
    fence_seq();
    t_sel_done = 1;
    return;
  }

  /* Zero-syscall Dekker registration on fd0, then fd1 */
  if (!register_fd0(sg0)) {
    __CPROVER_atomic_begin();
    entry_state = 3;
    __CPROVER_atomic_end();
    sel_aborted = 1;
    fence_seq();
    t_sel_done = 1;
    return;
  }
  if (!register_fd1(sg1)) {
    __CPROVER_atomic_begin();
    entry_state = 3;
    __CPROVER_atomic_end();
    unregister_fd0();
    sel_aborted = 1;
    fence_seq();
    t_sel_done = 1;
    return;
  }

  /* Commit REGISTERING (0) -> PARKED (1) */
  int committed = 0;
  __CPROVER_atomic_begin();
  if (entry_state == 0) {
    entry_state = 1;
    committed = 1;
  }
  __CPROVER_atomic_end();
  fence_seq();

  if (committed) {
    sel_parked_flag = 1;
  } else {
    __CPROVER_assert(sel_wakes == 0, "Selector woken prematurely during REGISTERING!");
    unregister_fd0();
    unregister_fd1();
    sel_aborted = 1;
  }
  fence_seq();
  t_sel_done = 1;
}

static void poller0_thread(void) {
  data0 = 1;
  fence_seq();
  edge0 = 1;
  fence_seq();
  poller_harvest_fd0();
  fence_seq();
  t_p0_done = 1;
}

static void poller1_thread(void) {
  data1 = 1;
  fence_seq();
  edge1 = 1;
  fence_seq();
  poller_harvest_fd1();
  fence_seq();
  t_p1_done = 1;
}

int main(void) {
  int use_waiter_b = nondet_int() & 1;
  int fire0 = nondet_int() & 1;
  int fire1 = nondet_int() & 1;
  __CPROVER_assume(fire0 || fire1);

  if (use_waiter_b) {
    waiter_b_linked = 1;
    has_w0 = 1;
    fence_seq();
  }

__CPROVER_ASYNC_1:
  selector_thread();
__CPROVER_ASYNC_2:
  if (fire0) poller0_thread(); else { fence_seq(); t_p0_done = 1; }
__CPROVER_ASYNC_3:
  if (fire1) poller1_thread(); else { fence_seq(); t_p1_done = 1; }

  __CPROVER_assume(t_sel_done == 1);
  __CPROVER_assume(t_p0_done == 1);
  __CPROVER_assume(t_p1_done == 1);
  fence_seq();

  /* Property 1: At most one wake (zero double-wake!) */
  __CPROVER_assert(sel_wakes <= 1, "Double wake on simultaneous dual-FD edge!");
  /* Property 2: Never woken if Selector aborted without committing PARKED */
  if (sel_aborted) {
    __CPROVER_assert(sel_wakes == 0, "Selector woken after abort!");
  }
  /* Property 3: Zero lost wakeup for Selector (at least one FD fired!) */
  if (sel_parked_flag) {
    __CPROVER_assert(sel_wakes == 1, "Lost wakeup on parked multi-FD selector!");
  }
  /* Property 4: Zero lost wakeup for independent Waiter B when fd0 fired */
  if (use_waiter_b && fire0) {
    __CPROVER_assert(waiter_b_woken == 1, "Waiter B lost wakeup after Selector abort!");
  }
  return 0;
}
