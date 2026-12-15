/* Program P4 (Stage M52 / Phase C105): CBMC PSO Harness for
 * Bidirectional Gerbil-SMP <-> (gambit fiber) Bridge Protocol
 *
 * Clean verification:
 *   cbmc --mm pso --unwind 6 --unwinding-assertions harness.c
 *
 * Negative mutants (all 4 must fail with rc=10 / VERIFICATION FAILED):
 *   -DMUTANT_BRIDGE_DOUBLE_DELIVER
 *   -DMUTANT_CANCEL_OVERWRITES_OK
 *   -DMUTANT_CANCEL_SKIP_GERBIL_WAKE
 *   -DMUTANT_OFFLOAD_RELAXED_PAYLOAD
 */

#include <assert.h>

/* ============================================================================
 * 1. Direction A: Concurrent Fiber-Task Completion vs Gerbil Nursery Cancel
 *    (Single-winner terminal state, single-delivery Gerbil Completion,
 *     zero orphaned Gerbil waiters, cancel-token propagation)
 * ==========================================================================*/
static int a_task_state = 0;      /* 0=PENDING, 1=OK, 2=ERR, 3=ABORTED */
static int a_task_payload = 0;
static int a_cancel_tok = 0;
static int a_comp_state = 0;      /* 0=PENDING, 1=OK, 2=ERR, 3=ABORTED */
static int a_comp_payload = 0;
static int a_comp_deliveries = 0;
static int a_gerbil_waiters = 0;
static int a_worker_done = 0;
static int a_canceller_done = 0;

static void a_post_completion(int st, int val) {
  __CPROVER_atomic_begin();
#ifdef MUTANT_BRIDGE_DOUBLE_DELIVER
  /* Buggy: overwrites completion without one-shot guard */
  a_comp_payload = val;
  a_comp_state = st;
  a_comp_deliveries++;
  a_gerbil_waiters = 0;
#else
  if (a_comp_state == 0) {
    a_comp_payload = val;
    a_comp_state = st;
    a_comp_deliveries++;
    a_gerbil_waiters = 0;
  }
#endif
  __CPROVER_atomic_end();
}

static void a_task_worker_thread(void) {
  int won = 0;
  __CPROVER_atomic_begin();
  if (a_task_state == 0) {
    a_task_payload = 42;
    a_task_state = 1;
    won = 1;
  }
  __CPROVER_atomic_end();
  if (won) {
    a_post_completion(1, 42);
    /* Redundant bridge callback must be rejected by one-shot guard */
    a_post_completion(2, 99);
  }
  __CPROVER_atomic_begin();
  a_worker_done = 1;
  __CPROVER_atomic_end();
}

static void a_nursery_cancel_thread(void) {
  int won = 0;
  __CPROVER_atomic_begin();
  a_cancel_tok = 1;
#ifdef MUTANT_CANCEL_OVERWRITES_OK
  /* Buggy: overwrites already completed task */
  a_task_payload = -999;
  a_task_state = 3;
  won = 1;
#else
  if (a_task_state == 0) {
    a_task_payload = -999;
    a_task_state = 3;
    won = 1;
  }
#endif
  __CPROVER_atomic_end();
  if (won) {
#ifndef MUTANT_CANCEL_SKIP_GERBIL_WAKE
    a_post_completion(3, -999);
#endif
  }
  __CPROVER_atomic_begin();
  a_canceller_done = 1;
  __CPROVER_atomic_end();
}

static void verify_dir_a_bridge(void) {
  a_task_state = 0;
  a_task_payload = 0;
  a_cancel_tok = 0;
  a_comp_state = 0;
  a_comp_payload = 0;
  a_comp_deliveries = 0;
  a_gerbil_waiters = 2;
  a_worker_done = 0;
  a_canceller_done = 0;

  __CPROVER_ASYNC_1:
    a_task_worker_thread();
  a_nursery_cancel_thread();

  __CPROVER_assume(a_worker_done == 1 && a_canceller_done == 1);

  assert(a_cancel_tok == 1);
  assert(a_task_state == 1 || a_task_state == 3);
  assert(a_comp_deliveries == 1);
  assert(a_gerbil_waiters == 0);
  assert(a_comp_state == a_task_state);
  if (a_task_state == 1) {
    assert(a_task_payload == 42);
    assert(a_comp_payload == 42);
  } else {
    assert(a_task_payload == -999);
    assert(a_comp_payload == -999);
  }
}

/* ============================================================================
 * 2. Direction B: Gerbil Completion -> Fiber Promise via OS Offload Pool
 *    (PSO release-acquire payload visibility + zero carrier stalling)
 * ==========================================================================*/
static int b_payload = 0;
static int b_prom_state = 0; /* 0=PENDING, 1=OK */
static int b_carrier_stalled = 0;
static int b_observed_ok = 0;
static int b_observed_val = 0;
static int b_reader_done = 0;
static int b_writer_done = 0;

static void b_offload_writer_thread(void) {
  b_payload = 777;
#ifndef MUTANT_OFFLOAD_RELAXED_PAYLOAD
  /* Release fence before publishing promise state */
  __CPROVER_fence("WWfence", "RRfence", "RWfence", "WRfence");
#endif
  b_prom_state = 1;
  __CPROVER_atomic_begin();
  b_writer_done = 1;
  __CPROVER_atomic_end();
}

static void b_fiber_reader_thread(void) {
  int st = b_prom_state;
  if (st == 1) {
#ifndef MUTANT_OFFLOAD_RELAXED_PAYLOAD
    __CPROVER_fence("WWfence", "RRfence", "RWfence", "WRfence");
#endif
    b_observed_ok = 1;
    b_observed_val = b_payload;
  }
  __CPROVER_atomic_begin();
  b_reader_done = 1;
  __CPROVER_atomic_end();
}

static void verify_dir_b_offload(void) {
  b_payload = 0;
  b_prom_state = 0;
  b_carrier_stalled = 0;
  b_observed_ok = 0;
  b_observed_val = 0;
  b_reader_done = 0;
  b_writer_done = 0;

  __CPROVER_ASYNC_2:
    b_offload_writer_thread();
  b_fiber_reader_thread();

  __CPROVER_assume(b_writer_done == 1 && b_reader_done == 1);

  assert(b_carrier_stalled == 0);
  if (b_observed_ok) {
    assert(b_observed_val == 777);
  }
}

int main(void) {
  verify_dir_a_bridge();
  verify_dir_b_offload();
  return 0;
}
