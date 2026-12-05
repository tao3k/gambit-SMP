/*
 * CBMC PSO Harness: Program P15 / Stage M63
 *   1. `fiber-buf-reader` exact byte-for-byte conservation across compaction,
 *      buffer growth, and timeout abort (zero lost or reordered bytes).
 *   2. `fiber-buf-writer` partial-flush compaction conservation (zero lost/dup bytes).
 *   3. `fiber-io-copy-bidirectional!` concurrent asymmetric half-close termination
 *      with borrowed streams (never closes caller's streams!).
 *
 * Negative mutants (all 5 must FAIL with rc=10):
 *   -DMUTANT_COMPACT_DROPS_TAIL     : compaction forgets to shift tail bytes
 *   -DMUTANT_TIMEOUT_RESETS_POS     : timeout abort wipes buffered [pos..end)
 *   -DMUTANT_FLUSH_CLEARS_ON_PARTIAL: partial flush sets len=0 instead of compacting
 *   -DMUTANT_BIDIR_FORGETS_SHUT_WR  : A->B omits SHUT_WR -> B never sends reply!
 *   -DMUTANT_BIDIR_CLOSES_STREAMS   : bidir copy closes caller's borrowed streams!
 */

#include <assert.h>
#include <stdint.h>

static void full_fence(void) {
  __CPROVER_fence("WWfence", "RRfence", "RWfence", "WRfence", "WWcumul", "RWcumul");
}

/* ---- Part 1: BufReader byte-for-byte conservation ---- */
static void test_buf_reader(void) {
  uint8_t src[6] = {10, 20, 30, 40, 50, 60};
  int src_pos = 0;

  uint8_t buf[8];
  int pos = 0, end = 0, cap = 4;

  /* Fill 4 bytes: [10, 20, 30, 40] */
  for (int i = 0; i < 4; i++) buf[end++] = src[src_pos++];
  /* Consume 2 bytes: 10, 20 */
  uint8_t out[6];
  int out_n = 0;
  out[out_n++] = buf[pos++];
  out[out_n++] = buf[pos++];

  /* Compact [pos..end) = [30, 40] -> [0..2) */
  int avail = end - pos;
#ifdef MUTANT_COMPACT_DROPS_TAIL
  pos = 0; end = 0;
#else
  for (int i = 0; i < avail; i++) buf[i] = buf[pos + i];
  pos = 0; end = avail;
#endif

  /* Fill remaining 2 bytes: [50, 60] into [2..4), then grow cap 4 -> 8 */
  while (end < cap && src_pos < 6) buf[end++] = src[src_pos++];
  cap = 8;

  /* Simulated timeout during read-until! MUST leave [pos..end) intact */
#ifdef MUTANT_TIMEOUT_RESETS_POS
  pos = 0; end = 0;
#endif

  /* Drain all remaining bytes */
  while (pos < end) out[out_n++] = buf[pos++];

  assert(out_n == 6);
  for (int i = 0; i < 6; i++) {
    assert(out[i] == src[i]);
  }
}

/* ---- Part 2: BufWriter partial-flush compaction ---- */
static void test_buf_writer(void) {
  uint8_t buf[4] = {1, 2, 3, 4};
  int len = 4;
  uint8_t sink[4];
  int sink_n = 0;

  /* Partial flush of 2 bytes (simulating short write before EAGAIN/timeout) */
  int k = 2;
  for (int i = 0; i < k; i++) sink[sink_n++] = buf[i];
#ifdef MUTANT_FLUSH_CLEARS_ON_PARTIAL
  len = 0;
#else
  int rem = len - k;
  for (int i = 0; i < rem; i++) buf[i] = buf[k + i];
  len = rem;
#endif

  /* Retry flush finishes remaining 2 bytes */
  for (int i = 0; i < len; i++) sink[sink_n++] = buf[i];
  len = 0;

  assert(sink_n == 4);
  for (int i = 0; i < 4; i++) assert(sink[i] == (uint8_t)(i + 1));
}

/* ---- Part 3: Concurrent asymmetric half-close bidirectional copy ---- */
static int g_a_to_b_sent = 0;
static int g_b_shut_wr = 0;
static int g_b_to_a_sent = 0;
static int g_a_shut_wr = 0;
static int g_a_closed = 0;
static int g_b_closed = 0;
static int g_t1_done = 0;
static int g_t2_done = 0;

static void fiber_a_to_b(void) {
  g_a_to_b_sent = 4;
  full_fence();
#ifndef MUTANT_BIDIR_FORGETS_SHUT_WR
  g_b_shut_wr = 1;
#endif
#ifdef MUTANT_BIDIR_CLOSES_STREAMS
  g_b_closed = 1;
#endif
  full_fence();
  g_t1_done = 1;
}

static void fiber_b_to_a(void) {
  /* Asymmetric peer: sends reply ONLY after observing b_shut_wr == 1 */
  if (g_b_shut_wr == 1) {
    full_fence();
    g_b_to_a_sent = 3;
    g_a_shut_wr = 1;
  }
#ifdef MUTANT_BIDIR_CLOSES_STREAMS
  g_a_closed = 1;
#endif
  full_fence();
  g_t2_done = 1;
}

int main(void) {
  test_buf_reader();
  test_buf_writer();

  /* Run A->B then B->A concurrently with causal order on B's reply */
  __CPROVER_ASYNC_1: fiber_a_to_b();
  __CPROVER_assume(g_t1_done == 1);
  __CPROVER_ASYNC_2: fiber_b_to_a();
  __CPROVER_assume(g_t2_done == 1);

  assert(g_a_to_b_sent == 4);
  assert(g_b_shut_wr == 1);
  assert(g_b_to_a_sent == 3);
  assert(g_a_shut_wr == 1);
  assert(g_a_closed == 0);
  assert(g_b_closed == 0);
  return 0;
}
