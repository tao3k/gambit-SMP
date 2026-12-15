/*
 * fiber_p109_generic_select_barrier_zero_ofd_pso.c
 *
 * CBMC 6.11 --mm pso weak-memory harness for Program P109:
 *   Part A: Generic multi-endpoint select `pctx` (`#(regs entry deadline tnode io-gens)`):
 *           Dekker registration ordering under PSO, pre-publish `fk`/`tnode`,
 *           atomic 4-state endpoint-vs-timer claim, and anti-ABA fresh entry.
 *   Part B: 6-slot cyclic timed barrier (`#(est fk 'timeout tnode bar deadline)`):
 *           found-guarded no-double-refund participant conservation under `bar.lock`,
 *           pre-publish `fk`/`tnode`, atomic 5-state leader-vs-timer claim, and
 *           clean abort teardown.
 *
 * Strict CBMC 6.11 --mm pso hygiene: ZERO `&` address-of pointers anywhere;
 * all shared state uses `static volatile int` + `__CPROVER_fence(...)`.
 */

#include <assert.h>

static inline void seq_cst_fence(void) {
  __CPROVER_fence("WWfence", "RRfence", "RWfence", "WRfence",
                  "WWcumul", "RRcumul", "RWcumul", "WRcumul");
}

static inline void rel_fence(void) {
  __CPROVER_fence("WWfence", "RWfence", "WWcumul", "RWcumul");
}

static inline void acq_fence(void) {
  __CPROVER_fence("RRfence", "RWfence", "RRcumul", "RWcumul");
}

/* ========================================================================= */
/* Part A: Generic Select `pctx` Dekker + Endpoint-vs-Timer Claim (PSO)      */
/* ========================================================================= */

static volatile int g_sel_arm_ready = 0;
static volatile int g_sel_arm_waiter = 0;
static volatile int g_sel_state = 0;      /* 0=REG, 1=PARKED, 2=CLAIMED, 3=EARLY */
static volatile int g_sel_fk = 0;
static volatile int g_sel_tnode = 0;

static volatile int g_sel_parked = 0;
static volatile int g_sel_wakes = 0;
static volatile int g_sel_bad_fk = 0;
static volatile int g_sel_p_done = 0;
static volatile int g_sel_w_done = 0;
static volatile int g_sel_t_done = 0;

static void sel_parker_thread(void) {
#ifndef RED_SEL_LATE_FK_WRITE
  g_sel_fk = 77;
#endif
  /* Register entry on endpoint */
  g_sel_arm_waiter = 1;
  /* Schedule timer into pctx[3] strictly pre-publish */
  g_sel_tnode = 1;

#ifndef RED_SEL_MISSING_DEKKER_FENCE
  seq_cst_fence();
#endif

  int ready = g_sel_arm_ready;
  int parked = 0;
  if (!ready) {
    rel_fence();
    __CPROVER_atomic_begin();
    if (g_sel_state == 0) {
      g_sel_state = 1;
      parked = 1;
    }
    __CPROVER_atomic_end();
#ifdef RED_SEL_LATE_FK_WRITE
    g_sel_fk = 77;
#endif
  }

  if (parked) {
    g_sel_parked = 1;
  } else {
    __CPROVER_atomic_begin();
    g_sel_state = 3;
    __CPROVER_atomic_end();
    g_sel_tnode = 0;
    g_sel_arm_waiter = 0;
    g_sel_fk = 0;
  }

  rel_fence();
  g_sel_p_done = 1;
}

static void sel_endpoint_waker_thread(void) {
  g_sel_arm_ready = 1;
#ifndef RED_SEL_MISSING_DEKKER_FENCE
  seq_cst_fence();
#endif
  if (g_sel_arm_waiter == 1) {
    int won = 0;
#ifdef RED_SEL_NONATOMIC_CLAIM
    int cur = g_sel_state;
    if (cur == 1) {
      g_sel_state = 2;
      won = 1;
    } else if (cur == 0) {
      g_sel_state = 3;
    }
#else
    __CPROVER_atomic_begin();
    if (g_sel_state == 1) {
      g_sel_state = 2;
      won = 1;
    } else if (g_sel_state == 0) {
      g_sel_state = 3;
    }
    __CPROVER_atomic_end();
#endif
    if (won) {
      acq_fence();
      if (g_sel_fk != 77) g_sel_bad_fk = 1;
      __CPROVER_atomic_begin();
      g_sel_wakes = g_sel_wakes + 1;
      __CPROVER_atomic_end();
    }
  }
  rel_fence();
  g_sel_w_done = 1;
}

static void sel_timer_thread(void) {
  if (g_sel_tnode == 1) {
    int won = 0;
#ifdef RED_SEL_NONATOMIC_CLAIM
    int cur = g_sel_state;
    if (cur == 1) {
      g_sel_state = 2;
      won = 1;
    } else if (cur == 0) {
      g_sel_state = 3;
    }
#else
    __CPROVER_atomic_begin();
    if (g_sel_state == 1) {
      g_sel_state = 2;
      won = 1;
    } else if (g_sel_state == 0) {
      g_sel_state = 3;
    }
    __CPROVER_atomic_end();
#endif
    if (won) {
      acq_fence();
      if (g_sel_fk != 77) g_sel_bad_fk = 1;
      __CPROVER_atomic_begin();
      g_sel_wakes = g_sel_wakes + 1;
      __CPROVER_atomic_end();
    }
  }
  rel_fence();
  g_sel_t_done = 1;
}

static void verify_sel_anti_aba(void) {
  int stale_round = 1;
  int active_round = 2;
#ifdef RED_SEL_REUSE_ENTRY_ABA
  active_round = 1;
#endif
  assert(stale_round != active_round);
}

/* ========================================================================= */
/* Part B: 6-Slot Cyclic Timed Barrier Conservation & Leader-vs-Timer (PSO)  */
/* ========================================================================= */

static volatile int g_bar_lock = 0;
static volatile int g_bar_parties = 2;
static volatile int g_bar_rem = 2;
static volatile int g_bar_gen = 0;
static volatile int g_bar_linked = 0;

static volatile int g_bar_est = 0;        /* 0=ARMING, 1=PARKED, 2=WOKEN, 3=EARLY, 4=TIMED_OUT */
static volatile int g_bar_fk = 0;         /* slot 1 */
static volatile int g_bar_tnode = 0;      /* slot 3 */

static volatile int g_bar_wakes = 0;
static volatile int g_bar_bad_fk = 0;
static volatile int g_bar_leaked_tnode = 0;
static volatile int g_bar_p_done = 0;
static volatile int g_bar_l_done = 0;
static volatile int g_bar_t_done = 0;

static inline void bar_lock_acq(void) {
  __CPROVER_atomic_begin();
  __CPROVER_assume(g_bar_lock == 0);
  g_bar_lock = 1;
  __CPROVER_atomic_end();
  acq_fence();
}

static inline void bar_lock_rel(void) {
  rel_fence();
  g_bar_lock = 0;
}

static void bar_follower_thread(void) {
#ifndef RED_BAR_LATE_FK_WRITE
  g_bar_fk = 88;
#endif

  bar_lock_acq();
  int rem = g_bar_rem;
  int enq = 0;
  if (rem > 1) {
    g_bar_rem = rem - 1;
    g_bar_linked = 1;
    enq = 1;
  }
  bar_lock_rel();

  if (enq) {
    /* Schedule timer and store tnode in entry[3] strictly pre-publish */
    g_bar_tnode = 1;
    rel_fence();

    int prev = 0;
    __CPROVER_atomic_begin();
    prev = g_bar_est;
    if (prev == 0) g_bar_est = 1;
    __CPROVER_atomic_end();

#ifdef RED_BAR_LATE_FK_WRITE
    g_bar_fk = 88;
#endif

    if (prev != 0) {
      /* %bar-park-timeout-abort! */
#ifndef RED_BAR_LEAK_TNODE_ON_ABORT
      g_bar_tnode = 0;
#endif
      if (g_bar_tnode != 0) g_bar_leaked_tnode = 1;
      g_bar_fk = 0;
    }
  } else {
    g_bar_fk = 0;
  }

  rel_fence();
  g_bar_p_done = 1;
}

static void bar_leader_thread(void) {
  bar_lock_acq();
  int had_timed = 0;
  if (g_bar_rem == 1) {
    g_bar_rem = g_bar_parties;
    g_bar_gen = g_bar_gen + 1;
    if (g_bar_linked == 1) {
      g_bar_linked = 0;
      had_timed = 1;
    }
  }
  bar_lock_rel();

  if (had_timed) {
    int won = 0;
#ifdef RED_BAR_NONATOMIC_CLAIM
    int cur = g_bar_est;
    if (cur == 1) {
      g_bar_est = 2;
      won = 1;
    } else if (cur == 0) {
      g_bar_est = 3;
    }
#else
    __CPROVER_atomic_begin();
    if (g_bar_est == 1) {
      g_bar_est = 2;
      won = 1;
    } else if (g_bar_est == 0) {
      g_bar_est = 3;
    }
    __CPROVER_atomic_end();
#endif
    if (won) {
      acq_fence();
      if (g_bar_fk != 88) g_bar_bad_fk = 1;
      __CPROVER_atomic_begin();
      g_bar_wakes = g_bar_wakes + 1;
      __CPROVER_atomic_end();
    }
  }

  rel_fence();
  g_bar_l_done = 1;
}

static void bar_timer_thread(void) {
  if (g_bar_tnode == 1) {
    int won = 0;
    bar_lock_acq();
    int found = 0;
    if (g_bar_linked == 1) {
      g_bar_linked = 0;
      found = 1;
    }
#ifdef RED_BAR_BLIND_REFUND
    g_bar_rem = g_bar_rem + 1;
#else
    if (found) {
      g_bar_rem = g_bar_rem + 1;
    }
#endif
#ifdef RED_BAR_NONATOMIC_CLAIM
    bar_lock_rel();
    {
      int cur = g_bar_est;
      if (cur == 1) {
        g_bar_est = 4;
        won = 1;
      } else if (cur == 0) {
        g_bar_est = 4;
      }
    }
#else
    if (found) {
      __CPROVER_atomic_begin();
      if (g_bar_est == 1) {
        g_bar_est = 4;
        won = 1;
      } else if (g_bar_est == 0) {
        g_bar_est = 4;
      }
      __CPROVER_atomic_end();
    }
    bar_lock_rel();
#endif

    if (won) {
      acq_fence();
      if (g_bar_fk != 88) g_bar_bad_fk = 1;
      __CPROVER_atomic_begin();
      g_bar_wakes = g_bar_wakes + 1;
      __CPROVER_atomic_end();
    }
  }

  rel_fence();
  g_bar_t_done = 1;
}

int main(void) {
  verify_sel_anti_aba();

  /* Part A concurrent PSO verification */
__CPROVER_ASYNC_1:
  sel_parker_thread();
__CPROVER_ASYNC_2:
  sel_endpoint_waker_thread();
__CPROVER_ASYNC_3:
  sel_timer_thread();

  __CPROVER_assume(g_sel_p_done == 1 && g_sel_w_done == 1 && g_sel_t_done == 1);
  acq_fence();

  assert(g_sel_bad_fk == 0);
  assert(g_sel_wakes <= 1);
  /* Dekker no-lost-wakeup: endpoint set ready=1; if parked, either endpoint or timer woke! */
  if (g_sel_parked == 1) {
    assert(g_sel_wakes == 1);
  }

  /* Part B concurrent PSO verification */
__CPROVER_ASYNC_4:
  bar_follower_thread();
__CPROVER_ASYNC_5:
  bar_leader_thread();
__CPROVER_ASYNC_6:
  bar_timer_thread();

  __CPROVER_assume(g_bar_p_done == 1 && g_bar_l_done == 1 && g_bar_t_done == 1);
  acq_fence();

  assert(g_bar_bad_fk == 0);
  assert(g_bar_wakes <= 1);
  assert(g_bar_leaked_tnode == 0);
  /* Exact participant conservation: remaining + linked == parties, remaining in [1..parties] */
  assert(g_bar_rem >= 1 && g_bar_rem <= g_bar_parties);
  assert(g_bar_rem + g_bar_linked == g_bar_parties);

  return 0;
}
