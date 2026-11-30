/* Program P5 (Stage M53 / Phase C106): CBMC PSO Harness for:
 *   1. Lock-Free Blocking-Offload Pool Dekker Wakeup & Shutdown Drain
 *   2. Select Unregister Wait-Bit Clearing Soundness
 *
 * Clean verification:
 *   cbmc --mm pso --unwind 6 --unwinding-assertions harness.c
 *
 * Negative mutants (all 4 must fail with rc=10 / VERIFICATION FAILED):
 *   -DMUTANT_BP_SKIP_DEKKER_RECHECK
 *   -DMUTANT_BP_SKIP_FENCE_ON_ENQUEUE
 *   -DMUTANT_BP_SHUTDOWN_DROPS_QUEUED
 *   -DMUTANT_SEL_CLEAR_WAITBIT_WHILE_NONEMPTY
 */

#include <assert.h>

extern void __CPROVER_fence(const char *kind, ...);
static inline void fence_seq(void) {
  __CPROVER_fence("WWfence", "RRfence", "RWfence", "WRfence", "WWcumul", "RWcumul");
}

/* ============================================================================
 * 1. Lock-Free Blocking Pool Dekker Wakeup Race (PSO)
 *    Producer: enqueue(job) -> fence -> if (idle > 0) signal()
 *    Worker:   idle++ -> fence -> recheck(queue) -> if (empty) park()
 * ==========================================================================*/
static int bp_job_present = 0;
static int bp_idle = 0;
static int bp_signaled = 0;
static int bp_worker_parked = 0;
static int bp_job_taken = 0;
static int bp_prod_done = 0;
static int bp_work_done = 0;

static void bp_producer_thread(void) {
  bp_job_present = 1;
#ifndef MUTANT_BP_SKIP_FENCE_ON_ENQUEUE
  __CPROVER_fence("WWfence", "RRfence", "RWfence", "WRfence", "WWcumul", "RWcumul");
#endif
  if (bp_idle > 0) {
    __CPROVER_atomic_begin();
    bp_signaled = 1;
    __CPROVER_atomic_end();
  }
  fence_seq();
  __CPROVER_atomic_begin();
  bp_prod_done = 1;
  __CPROVER_atomic_end();
}

static void bp_worker_thread(void) {
  bp_idle = 1;
  fence_seq();
#ifdef MUTANT_BP_SKIP_DEKKER_RECHECK
  /* Buggy: skips Dekker recheck of lock-free queue after publishing idle=1 */
  bp_worker_parked = 1;
#else
  if (bp_job_present == 1) {
    bp_idle = 0;
    bp_job_taken = 1;
  } else {
    bp_worker_parked = 1;
  }
#endif
  fence_seq();
  __CPROVER_atomic_begin();
  bp_work_done = 1;
  __CPROVER_atomic_end();
}

static void verify_bp_dekker_wakeup(void) {
  bp_job_present = 0;
  bp_idle = 0;
  bp_signaled = 0;
  bp_worker_parked = 0;
  bp_job_taken = 0;
  bp_prod_done = 0;
  bp_work_done = 0;
  fence_seq();

  __CPROVER_ASYNC_1:
    bp_producer_thread();
  bp_worker_thread();

  __CPROVER_assume(bp_prod_done == 1 && bp_work_done == 1);
  fence_seq();

  /* Zero lost wakeups: either worker took job directly OR producer signaled! */
  assert(bp_job_taken == 1 || bp_signaled == 1);
}

/* ============================================================================
 * 2. Shutdown Drains All Queued Jobs Before Worker Exit
 * ==========================================================================*/
static void verify_bp_shutdown_drain(void) {
  int q = 2;
  int completed = 0;
  int closed = 1;

  for (int i = 0; i < 4; i++) {
#ifdef MUTANT_BP_SHUTDOWN_DROPS_QUEUED
    /* Buggy: checks closed BEFORE draining lock-free queue */
    if (closed) break;
#endif
    if (q > 0) {
      q--;
      completed++;
    } else if (closed) {
      break;
    }
  }
  assert(q == 0);
  assert(completed == 2);
}

/* ============================================================================
 * 3. Select Unregister Wait-Bit Clearing Soundness
 * ==========================================================================*/
static void verify_select_waitbit_clear(void) {
  int direct_waiters = 1;
  int sel_waiters = 1;
  int wait_bit = 1;

  /* Unregister select waiter while direct waiter still parked */
  sel_waiters--;
#ifdef MUTANT_SEL_CLEAR_WAITBIT_WHILE_NONEMPTY
  /* Buggy: clears wait_bit without checking direct_waiters == 0 */
  if (sel_waiters == 0) {
    wait_bit = 0;
  }
#else
  if (direct_waiters == 0 && sel_waiters == 0) {
    wait_bit = 0;
  }
#endif
  /* Direct waiter is still parked -> wait_bit MUST stay 1! */
  assert(wait_bit == 1);

  /* Now direct waiter wakes -> both queues empty -> wait_bit MUST clear to 0! */
  direct_waiters--;
  if (direct_waiters == 0 && sel_waiters == 0) {
    wait_bit = 0;
  }
  assert(wait_bit == 0);
}

int main(void) {
  verify_bp_dekker_wakeup();
  verify_bp_shutdown_drain();
  verify_select_waitbit_clear();
  return 0;
}
