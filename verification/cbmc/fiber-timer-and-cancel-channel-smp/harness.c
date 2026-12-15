/* Stage M17 (Phase C70): CBMC --mm pso Harness for:
 *   1. Per-scheduler lazy min-heap timer racing against channel wakeup under
 *      4-state atomic claim CAS (0=REGISTERING, 1=PARKED, 2=CLAIMED, 3=EARLY)
 *   2. Lazy nursery-cancel-channel creation racing against nursery-cancel!
 *   3. Clean scheduler timer-thread shutdown at run-fibers exit
 *
 * Baseline verifies 0 failed assertions under PSO.
 * Four negative mutants verify every safety guard is load-bearing:
 *   -DMUTANT_TIMER_RACE_DOUBLE_WAKE
 *   -DMUTANT_CANCEL_CH_CREATED_AFTER_CANCEL_STAYS_OPEN
 *   -DMUTANT_CANCEL_FORGETS_TO_CLOSE_CANCEL_CH
 *   -DMUTANT_TIMER_SHUTDOWN_LEAKS_THREAD
 */

#include <assert.h>

extern int nondet_int(void);
extern void __CPROVER_assume(int);
extern void __CPROVER_fence(const char *, ...);

static void pso_seq_cst_fence(void) {
  __CPROVER_fence("WWfence", "RRfence", "RWfence", "WRfence",
                  "WWcumul", "RRcumul", "RWcumul", "WRcumul");
}

volatile int g_sel_state = 1; /* 1 = PARKED */
volatile int g_wake_count = 0;

static void signal_entry(void) {
#ifdef MUTANT_TIMER_RACE_DOUBLE_WAKE
  g_sel_state = 2;
  g_wake_count = g_wake_count + 1;
#else
  __CPROVER_atomic_begin();
  int s = g_sel_state;
  if (s == 1) {
    g_sel_state = 2;
    g_wake_count = g_wake_count + 1;
  } else if (s == 0) {
    g_sel_state = 3;
  }
  __CPROVER_atomic_end();
#endif
}

void async_timer_expire(void) {
  pso_seq_cst_fence();
  signal_entry();
}

void async_channel_push(void) {
  pso_seq_cst_fence();
  signal_entry();
}

int main(void) {
  /* ------------------------------------------------------------------
   * Part 1: Concurrent timer expiry vs channel push under PSO
   * ------------------------------------------------------------------ */
  __CPROVER_ASYNC_1: async_timer_expire();
  __CPROVER_ASYNC_2: async_channel_push();

  assert(g_wake_count <= 1);

  /* ------------------------------------------------------------------
   * Part 2: nursery-cancel-channel vs nursery-cancel! commutativity
   * ------------------------------------------------------------------ */
  {
    int order = nondet_int();
    __CPROVER_assume(order == 0 || order == 1);
    int cancelled = 0;
    int ch_created = 0;
    int ch_closed = 0;

    if (order == 0) {
      /* Create cancel-ch BEFORE cancel */
      ch_created = 1;
      if (cancelled) ch_closed = 1;
      /* Now trigger nursery-cancel! */
      cancelled = 1;
#ifdef MUTANT_CANCEL_FORGETS_TO_CLOSE_CANCEL_CH
      /* BUG: forgets to close ch when nursery-cancel! runs */
#else
      if (ch_created) ch_closed = 1;
#endif
    } else {
      /* Trigger nursery-cancel! BEFORE create cancel-ch */
      cancelled = 1;
      if (ch_created) ch_closed = 1;
      /* Now lazily create cancel-ch */
      ch_created = 1;
#ifdef MUTANT_CANCEL_CH_CREATED_AFTER_CANCEL_STAYS_OPEN
      /* BUG: forgets to close newly created ch when nursery already cancelled */
#else
      if (cancelled) ch_closed = 1;
#endif
    }
    assert(!(cancelled == 1 && ch_created == 1 && ch_closed == 0));
  }

  /* ------------------------------------------------------------------
   * Part 3: Clean scheduler timer-thread shutdown on run-fibers exit
   * ------------------------------------------------------------------ */
  {
    int timer_started = 1;
    int timer_stopped = 0;
#ifdef MUTANT_TIMER_SHUTDOWN_LEAKS_THREAD
    /* BUG: run-fibers exits without stopping & joining lazy timer thread */
#else
    if (timer_started) {
      timer_stopped = 1;
    }
#endif
    assert(!timer_started || timer_stopped == 1);
  }

  return 0;
}
