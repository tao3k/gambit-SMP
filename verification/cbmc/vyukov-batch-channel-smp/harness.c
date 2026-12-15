/*
 * Stage M14 (Phase C67): CBMC --mm pso Verification Harness
 * Lock-Free Batched Vyukov Bounded Ring Channel (fiber-try-send-batch! / fiber-try-recv-batch!).
 *
 * Negative mutants:
 *   -DMUTANT_BATCH_EXCEEDS_CAP
 *   -DMUTANT_BATCH_IGNORES_CLOSE_BIT
 *   -DMUTANT_BATCH_POP_SKIPS_TX_DEKKER
 *   -DMUTANT_BATCH_EOF_BEFORE_INFLIGHT_DRAIN
 */

#include <assert.h>
#include <stdbool.h>

extern int nondet_int(void);

#define CAP 4

/* Scalar globals for fast PSO model checking */
static volatile int g_tail_packed = 0; /* (pos << 1) | closed_bit */
static volatile int g_head = 0;
static volatile int g_committed = 0;
static volatile int g_inflight = 0;
static volatile int g_tx_fast = 0;
static volatile int g_sender_parked = 0;
static volatile int g_sender_done = 0;
static volatile int g_recv_woke = 0;
static volatile int g_recv_done = 0;

static void fence_seq_cst(void) {
  __CPROVER_fence("WWfence", "RRfence", "RWfence", "WRfence",
                  "WWcumul", "RRcumul", "RWcumul", "WRcumul");
}

static void async_park_sender(void) {
  /* Sender sees full ring (tail - head == CAP), publishes tx_fast = 1 with Dekker recheck */
  g_tx_fast = 1;
  fence_seq_cst();
  int used = (g_tail_packed >> 1) - g_head;
  if (used >= CAP) {
    g_sender_parked = 1;
  } else {
    g_tx_fast = 0;
    g_sender_parked = 0;
  }
  fence_seq_cst();
  g_sender_done = 1;
}

int main(void) {
  /* Part 1: Batch reservation cap bound & distinct slots */
  int req = 6;
#ifdef MUTANT_BATCH_EXCEEDS_CAP
  int k = req;
#else
  int k = (req <= CAP) ? req : CAP;
#endif
  assert(k <= CAP);
  /* Verify slot 0 and slot k-1 never alias when k <= CAP */
  assert((0 % CAP) != ((k - 1) % CAP));

  /* Push k=4 items to fill ring */
  g_tail_packed = (4 << 1);
  g_committed = 4;
  g_head = 0;
  fence_seq_cst();

  /* Part 2: Concurrent batch pop vs park-send Dekker */
  __CPROVER_ASYNC_1: async_park_sender();

  /* Batch pop of 2 items advances head 0 -> 2 and checks tx_fast with seq_cst */
  g_head = 2;
  g_committed = 2;
#ifndef MUTANT_BATCH_POP_SKIPS_TX_DEKKER
  fence_seq_cst();
  if (g_tx_fast != 0) {
    g_recv_woke = 1;
  }
#endif
  fence_seq_cst();
  g_recv_done = 1;

  if (g_sender_done == 1 && g_recv_done == 1) {
    assert(!(g_sender_parked == 1 && g_recv_woke == 0));
  }

  /* Part 3: Atomic close-bit rejection & pre-close in-flight drain before EOF */
  int raw_t = (3 << 1) | 1; /* closed, final_tail = 3, head = 2 -> 1 item still in flight */
  int cur_head = 2;
  int closed_bit = raw_t & 1;
#ifdef MUTANT_BATCH_IGNORES_CLOSE_BIT
  int post_close_push_allowed = 1;
#else
  int post_close_push_allowed = (closed_bit == 0) ? 1 : 0;
#endif
  assert(post_close_push_allowed == 0);

  int final_tail = raw_t >> 1;
#ifdef MUTANT_BATCH_EOF_BEFORE_INFLIGHT_DRAIN
  int eof_now = (closed_bit != 0) ? 1 : 0;
#else
  int eof_now = (closed_bit != 0 && cur_head >= final_tail) ? 1 : 0;
#endif
  assert(eof_now == 0); /* MUST drain pre-close item before returning EOF! */
  return 0;
}
