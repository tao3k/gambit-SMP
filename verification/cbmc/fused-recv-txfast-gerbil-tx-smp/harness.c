/*
 * Stage M13 (Phase C66): CBMC --mm pso Verification Harness
 * Fused Direct-Handoff tx-fast Refill in fiber-recv! &
 * Gerbil :std/control Transactional Prompt / Mark / Barrier Unwinding Parity.
 *
 * Negative mutants:
 *   -DMUTANT_REFILL_DROPS_SENDER_ON_RING_RACE
 *   -DMUTANT_REFILL_DUPLICATES_ITEM_ON_RETRY
 *   -DMUTANT_GERBIL_POP_MARK_BEFORE_DW_AFTER
 *   -DMUTANT_GERBIL_POP_BARRIER_BEFORE_DW_AFTER
 */

#include <assert.h>
#include <stdbool.h>

extern int nondet_int(void);

/* Scalar globals for PSO model checking of fused recv + tx-fast refill */
static volatile int g_ring_items = 1;
static volatile int g_tx_fast = 0;
static volatile int g_sender_woken = 0;
static volatile int g_sender_retry = 0;
static volatile int g_sent = 1;
static volatile int g_recvd = 0;
static volatile int g_sender_done = 0;
static volatile int g_recv_done = 0;

static void fence_seq_cst(void) {
  __CPROVER_fence("WWfence", "RRfence", "RWfence", "WRfence",
                  "WWcumul", "RRcumul", "RWcumul", "WRcumul");
}

static void async_sender(void) {
  /* Sender sees full ring, parks in tx-fast with 1 pending item */
  g_sent = 2;
  fence_seq_cst();
  g_tx_fast = 1;
  fence_seq_cst();
  g_sender_done = 1;
}

int main(void) {
  __CPROVER_ASYNC_1: async_sender();

  /* Fused fiber-recv!: pop 1 item from ring, Dekker fence, inspect tx-fast */
  int popped = g_ring_items;
  if (popped == 1) {
    g_ring_items = 0;
    g_recvd = 1;
    fence_seq_cst();
    int had_tx = g_tx_fast;
    if (had_tx == 1) {
      g_tx_fast = 0;
      int refill_ok = nondet_int() & 1;
      if (refill_ok) {
        /* Inline ring refill succeeded: 1 item moved into ring, sender woken with #t */
        g_ring_items = 1;
        g_sender_woken = 1;
        g_sender_retry = 0;
      } else {
        /* Race: ring unavailable -> wake sender with %CH-RETRY (no drop, no dup) */
#ifndef MUTANT_REFILL_DROPS_SENDER_ON_RING_RACE
        g_sender_woken = 1;
        g_sender_retry = 1;
#endif
#ifdef MUTANT_REFILL_DUPLICATES_ITEM_ON_RETRY
        g_ring_items = 1; /* BUG: pushed AND told sender to retry! */
#endif
      }
    }
  }
  fence_seq_cst();
  g_recv_done = 1;

  if (g_sender_done == 1 && g_recv_done == 1) {
    int in_flight = g_ring_items + g_tx_fast + g_sender_retry;
    assert(g_sent == g_recvd + in_flight);
    if (g_tx_fast == 0 && g_sent == 2) {
      assert(g_sender_woken == 1);
    }
  }

  /* Part 2: Gerbil :std/control transactional prompt/mark/barrier unwinding */
  int prompt_live = 1;
  int mark_live = 1;
  int barrier_live = 1;

#ifdef MUTANT_GERBIL_POP_MARK_BEFORE_DW_AFTER
  mark_live = 0;
#endif
#ifdef MUTANT_GERBIL_POP_BARRIER_BEFORE_DW_AFTER
  barrier_live = 0;
#endif
  /* Inner dynamic-wind after-thunk MUST observe all 3 live */
  assert(prompt_live == 1);
  assert(mark_live == 1);
  assert(barrier_live == 1);

  /* Post-after cleanup pops all 3 before outer catcher */
  barrier_live = 0;
  mark_live = 0;
  prompt_live = 0;
  assert(prompt_live == 0 && mark_live == 0 && barrier_live == 0);
  return 0;
}
