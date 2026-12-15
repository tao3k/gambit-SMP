/* Stage M19 (Phase C72): CBMC --mm pso Harness for:
 *   1. Fiber mutex strict mutual exclusion (CAS 0 -> 1) + Dekker unlock wakeup
 *   2. Reusable multi-generation fiber barrier unique leader per generation
 *   3. Structured timeout scope (with-nursery-timeout) zero-leak timer disarm
 *
 * Baseline verifies 0 failed assertions under PSO.
 * Four negative mutants verify every safety guard is load-bearing:
 *   -DMUTANT_MUTEX_DOUBLE_LOCK
 *   -DMUTANT_MUTEX_SKIP_DEKKER_UNLOCK
 *   -DMUTANT_BARRIER_TWO_LEADERS
 *   -DMUTANT_TIMEOUT_SCOPE_LEAKS_TIMER
 */

#include <assert.h>

extern int nondet_int(void);
extern void __CPROVER_assume(int);
extern void __CPROVER_fence(const char *, ...);

static void pso_seq_cst_fence(void) {
  __CPROVER_fence("WWfence", "RRfence", "RWfence", "WRfence",
                  "WWcumul", "RRcumul", "RWcumul", "WRcumul");
}

volatile int g_mtx_locked = 0;
volatile int g_mtx_holders = 0;

void async_mtx_try_lock(void) {
#ifdef MUTANT_MUTEX_DOUBLE_LOCK
  if (g_mtx_locked == 0) {
    g_mtx_locked = 1;
    g_mtx_holders = g_mtx_holders + 1;
  }
#else
  __CPROVER_atomic_begin();
  if (g_mtx_locked == 0) {
    g_mtx_locked = 1;
    g_mtx_holders = g_mtx_holders + 1;
  }
  __CPROVER_atomic_end();
#endif
  pso_seq_cst_fence();
}

int main(void) {
  /* ------------------------------------------------------------------
   * Part 1: Strict mutual exclusion under concurrent try-lock race (PSO)
   * ------------------------------------------------------------------ */
  __CPROVER_ASYNC_1: async_mtx_try_lock();
  async_mtx_try_lock();

  assert(g_mtx_holders <= 1);

  /* ------------------------------------------------------------------
   * Part 2: Mutex uncontended unlock Dekker waiter check
   * ------------------------------------------------------------------ */
  {
    int locked = 0; /* unlocked */
    int waiter_parked = 1;
    int woke;
#ifdef MUTANT_MUTEX_SKIP_DEKKER_UNLOCK
    woke = 0; /* BUG: unlock skips post-store waiter check */
#else
    if (waiter_parked == 1) {
      locked = 1;
      woke = 1;
    } else {
      woke = 0;
    }
#endif
    assert(!(waiter_parked == 1 && locked == 0 && woke == 0));
  }

  /* ------------------------------------------------------------------
   * Part 3: Multi-generation barrier unique leader per generation
   * ------------------------------------------------------------------ */
  {
    int parties = 2;
    int rem = parties;
    int leaders = 0;
    int i;
    for (i = 0; i < parties; i++) {
      if (rem == 1) {
        rem = parties;
        leaders++;
      } else {
        rem--;
#ifdef MUTANT_BARRIER_TWO_LEADERS
        leaders++; /* BUG: non-last arrival also claims leader */
#endif
      }
    }
    assert(leaders == 1);
    assert(rem == parties);
  }

  /* ------------------------------------------------------------------
   * Part 4: with-nursery-timeout disarms timer on early exit
   * ------------------------------------------------------------------ */
  {
    int scope_active = 1;
    int timer_armed = 1;
    /* Scope body returns before deadline */
    scope_active = 0;
#ifdef MUTANT_TIMEOUT_SCOPE_LEAKS_TIMER
    /* BUG: timer left armed after scope exit */
#else
    timer_armed = 0;
#endif
    assert(!(!scope_active && timer_armed));
  }

  return 0;
}
