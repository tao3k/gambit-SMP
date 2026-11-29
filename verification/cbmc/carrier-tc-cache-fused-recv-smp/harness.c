/*
 * Stage M12 (Phase C65): CBMC --mm pso Verification Harness
 * Carrier-Local %tc-state Single-Slot Recycling & Fused fiber-recv! Dekker Wakeup.
 *
 * Negative mutants:
 *   -DMUTANT_CACHE_TC_WITHOUT_WIPING_FIELDS
 *   -DMUTANT_CACHE_TC_ON_FIBER_YIELD
 *   -DMUTANT_FUSED_RECV_SKIPS_TX_FAST_CHECK
 *   -DMUTANT_FUSED_RECV_NO_DEKKER_FENCE
 */

#include <assert.h>
#include <stdbool.h>

extern int nondet_int(void);

/* Scalar globals for fast PSO model checking of fused recv vs park-send Dekker */
static volatile int g_ring_free = 0;   /* 0 = full, 1 = slot freed by fused recv */
static volatile int g_tx_fast   = 0;   /* 0 = empty, 1 = sender parked in tx-fast */
static volatile int g_sender_parked = 0;
static volatile int g_sender_done   = 0;
static volatile int g_recv_woke     = 0;
static volatile int g_recv_done     = 0;

static void fence_seq_cst(void) {
  __CPROVER_fence("WWfence", "RRfence", "RWfence", "WRfence",
                  "WWcumul", "RRcumul", "RWcumul", "WRcumul");
}

static void async_park_sender(void) {
  /* Publish tx-fast = 1 with seq_cst Dekker re-check of g_ring_free */
  g_tx_fast = 1;
  fence_seq_cst();
  if (g_ring_free == 0) {
    g_sender_parked = 1;
  } else {
    /* Race: cancel park */
    g_tx_fast = 0;
    g_sender_parked = 0;
  }
  fence_seq_cst();
  g_sender_done = 1;
}

int main(void) {
  /* Part 1: Carrier-local %tc-state recycling invariants */
  int yielded_tc_id = 0;
  int cache_tc_id = 0;
  int cache_marks = 0;
  int cache_handlers = 0;

  /* Fiber 1 runs with tc_id=1, marks=7, handlers=3, then exits cleanly */
  int f1_tc = 1;
  int f1_marks = 7;
  int f1_handlers = 3;
  int f1_mc_len = 0;

  if (f1_mc_len == 0 && cache_tc_id == 0) {
    cache_tc_id = f1_tc;
#ifdef MUTANT_CACHE_TC_WITHOUT_WIPING_FIELDS
    cache_marks = f1_marks;
    cache_handlers = f1_handlers;
#else
    cache_marks = 0;
    cache_handlers = 0;
#endif
  }

  /* Fiber 2 reuses cached tc_id=1: MUST observe wiped fields (0, 0) before installing its own pctx */
  assert(cache_tc_id == 1);
  assert(cache_marks == 0);
  assert(cache_handlers == 0);
  int f2_tc = cache_tc_id;
  cache_tc_id = 0;

  /* Fiber 2 yields: moves f2_tc to yielded_tc_id; MUST NOT populate cache_tc_id */
  yielded_tc_id = f2_tc;
#ifdef MUTANT_CACHE_TC_ON_FIBER_YIELD
  cache_tc_id = f2_tc;
#endif
  /* Fiber 3 starts while Fiber 2 is yielded: MUST NOT alias yielded_tc_id */
  int f3_tc = (cache_tc_id > 0) ? cache_tc_id : 2;
  assert(f3_tc != yielded_tc_id);

  /* Part 2: Fused single-C-block fiber-recv! vs concurrent park-send Dekker */
  __CPROVER_ASYNC_1: async_park_sender();

  /* Fused fiber-recv!: free ring slot, Dekker seq_cst fence, check tx-fast in same block */
  g_ring_free = 1;
#ifndef MUTANT_FUSED_RECV_NO_DEKKER_FENCE
  fence_seq_cst();
#endif
#ifdef MUTANT_FUSED_RECV_SKIPS_TX_FAST_CHECK
  int saw_tx = 0;
#else
  int saw_tx = g_tx_fast;
#endif
  if (saw_tx != 0) {
    g_recv_woke = 1;
  }
  fence_seq_cst();
  g_recv_done = 1;

  if (g_sender_done == 1 && g_recv_done == 1) {
    /* Dekker no-lost-wakeup invariant: if sender stayed parked, fused recv MUST have woken it */
    assert(!(g_sender_parked == 1 && g_recv_woke == 0));
  }
  return 0;
}
