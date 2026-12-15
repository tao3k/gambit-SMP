/*
 * Stage M22 (Phase C75): CBMC --mm pso Bounded Concurrency Proof for
 * Poison-Free fiber-once & Lock-Free Countdown fiber-latch.
 *
 * Baseline: 0 failed assertions under PSO weak memory ordering.
 * Negative mutants (4/4 caught):
 *   -DMUTANT_ONCE_TWO_INITIALIZERS
 *   -DMUTANT_ONCE_POISON_ON_ERROR
 *   -DMUTANT_ONCE_SKIP_DEKKER_PARK
 *   -DMUTANT_LATCH_DOUBLE_CLOSE
 */

#include <assert.h>
#include <stdbool.h>

extern void __CPROVER_fence(const char *, const char *, const char *,
                            const char *, const char *, const char *);
static inline void pso_seq_cst_fence(void) {
  __CPROVER_fence("WWfence", "RRfence", "RWfence", "WRfence", "WWcumul", "RRcumul");
}

/* Scenario 1: fiber-once competing callers + Dekker waiter + poison-free rollback */
static int once_state = 0;   /* 0=UNINIT, 1=RUNNING, 2=DONE */
static int once_val = 0;
static int once_lock = 0;
static int once_waiters = 0;
static int once_inits = 0;
static int o_t1 = 0;
static int o_t2 = 0;

static inline void once_spin_lock(void) {
  __CPROVER_atomic_begin();
  __CPROVER_assume(once_lock == 0);
  once_lock = 1;
  __CPROVER_atomic_end();
  pso_seq_cst_fence();
}

static inline void once_spin_unlock(void) {
  pso_seq_cst_fence();
  __CPROVER_atomic_begin();
  once_lock = 0;
  __CPROVER_atomic_end();
}

static void once_call(int fail_first) {
  int won = 0;
  __CPROVER_atomic_begin();
#ifdef MUTANT_ONCE_TWO_INITIALIZERS
  once_state = 1;
  won = 1;
#else
  if (once_state == 0) {
    once_state = 1;
    won = 1;
  }
#endif
  __CPROVER_atomic_end();

  if (won) {
    __CPROVER_atomic_begin();
    once_inits++;
    __CPROVER_atomic_end();

    if (fail_first) {
#ifndef MUTANT_ONCE_POISON_ON_ERROR
      pso_seq_cst_fence();
      once_state = 0;
      pso_seq_cst_fence();
      once_spin_lock();
      once_waiters = 0;
      once_spin_unlock();
#endif
    } else {
      once_val = 42;
      pso_seq_cst_fence();
      once_state = 2;
      pso_seq_cst_fence();
      once_spin_lock();
      once_waiters = 0;
      once_spin_unlock();
    }
  } else {
    /* Waiter parks under lock after Dekker seq_cst recheck of state == 1 */
    once_spin_lock();
    pso_seq_cst_fence();
#ifdef MUTANT_ONCE_SKIP_DEKKER_PARK
    once_waiters++;
#else
    if (once_state == 1) {
      once_waiters++;
    }
#endif
    once_spin_unlock();
  }
}

static void async_once_t1(void) {
  once_call(0);
  pso_seq_cst_fence();
  o_t1 = 1;
}

static void async_once_t2(void) {
  once_call(0);
  pso_seq_cst_fence();
  o_t2 = 1;
}

/* Scenario 2: Countdown fiber-latch (count=2, two concurrent count-downs) */
static int latch_count = 2;
static int latch_closes = 0;
static int l_t1 = 0;
static int l_t2 = 0;

static void latch_count_down(void) {
  int crossed_zero = 0;
  __CPROVER_atomic_begin();
#ifdef MUTANT_LATCH_DOUBLE_CLOSE
  if (latch_count > 0) {
    latch_count--;
  }
  if (latch_count == 0) {
    crossed_zero = 1;
  }
#else
  if (latch_count > 0) {
    latch_count--;
    if (latch_count == 0) {
      crossed_zero = 1;
    }
  }
#endif
  __CPROVER_atomic_end();
  if (crossed_zero) {
    __CPROVER_atomic_begin();
    latch_closes++;
    __CPROVER_atomic_end();
  }
}

static void async_latch_t1(void) {
  latch_count_down();
  pso_seq_cst_fence();
  l_t1 = 1;
}

static void async_latch_t2(void) {
  latch_count_down();
  pso_seq_cst_fence();
  l_t2 = 1;
}

int main(void) {
  /* Scenario 1a: Concurrent once_call — strictly 1 initializer, 0 stranded waiters */
__CPROVER_ASYNC_1:
  async_once_t1();
__CPROVER_ASYNC_2:
  async_once_t2();

  __CPROVER_assume(o_t1 == 1 && o_t2 == 1);
  assert(once_inits == 1);
  assert(once_state == 2);
  assert(once_val == 42);
  assert(once_waiters == 0);

  /* Scenario 1b: Poison-free rollback on initializer error */
  once_state = 0;
  once_val = 0;
  once_waiters = 0;
  once_inits = 0;
  once_call(1);
  assert(once_state == 0);
  once_call(0);
  assert(once_state == 2);
  assert(once_val == 42);

  /* Scenario 2: Concurrent countdown latch — unique zero crossing & extra count-down safe */
__CPROVER_ASYNC_3:
  async_latch_t1();
__CPROVER_ASYNC_4:
  async_latch_t2();

  __CPROVER_assume(l_t1 == 1 && l_t2 == 1);
  latch_count_down(); /* extra count-down after 0 must be idempotent */
  assert(latch_count == 0);
  assert(latch_closes == 1);
  return 0;
}
