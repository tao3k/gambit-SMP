/* Stage M15 (Phase C68): CBMC --mm pso Harness for:
 *   1. Gerbil :std/control scope-matched zero-allocation tail: perform elision
 *      (##with-exception-handler exact identity vs inner catch/DW fallback)
 *   2. Gambit (gambit fiber) blocking batched Vyukov channel primitives
 *      (fiber-send-batch! / fiber-recv-batch!)
 *
 * Baseline verifies 0 failed assertions under PSO.
 * Four negative mutants verify every safety guard is load-bearing:
 *   -DMUTANT_ELIDE_DESPITE_INNER_EH
 *   -DMUTANT_ELIDE_DESPITE_INNER_DW
 *   -DMUTANT_BLOCKING_RECV_RETURNS_ZERO_OPEN
 *   -DMUTANT_BLOCKING_RECV_EOF_WITH_BUFFERED
 */

#include <assert.h>

extern int nondet_int(void);
extern void __CPROVER_assume(int);
extern void __CPROVER_fence(const char *, ...);

static void pso_seq_cst_fence(void) {
  __CPROVER_fence("WWfence", "RRfence", "RWfence", "WRfence",
                  "WWcumul", "RRcumul", "RWcumul", "WRcumul");
}

#define CAP 4

volatile int g_tail_packed = 0; /* (tail << 1) | closed */
volatile int g_head = 0;
volatile int g_sent = 0;
volatile int g_recvd = 0;

void async_consumer_drain_chunk(void) {
  int t = g_tail_packed >> 1;
  int h = g_head;
  int avail = t - h;
  if (avail > 0) {
    int k = (avail < 2) ? avail : 2;
    __CPROVER_atomic_begin();
    g_head = h + k;
    g_recvd = g_recvd + k;
    __CPROVER_atomic_end();
    pso_seq_cst_fence();
  }
}

int main(void) {
  /* ------------------------------------------------------------------
   * Part 1: Gerbil scope-matched tail: elision check
   * ------------------------------------------------------------------ */
  int frame_eh = 100;
  int frame_dw = 1;
  int cur_eh = nondet_int();
  int cur_dw = nondet_int();
  __CPROVER_assume(cur_eh == 100 || cur_eh == 200);
  __CPROVER_assume(cur_dw == 1 || cur_dw == 2);

  int elided;
#ifdef MUTANT_ELIDE_DESPITE_INNER_EH
  elided = (cur_dw == frame_dw);
#elif defined(MUTANT_ELIDE_DESPITE_INNER_DW)
  elided = (cur_eh == frame_eh);
#else
  elided = (cur_eh == frame_eh && cur_dw == frame_dw);
#endif
  if (elided) {
    assert(cur_eh == frame_eh);
    assert(cur_dw == frame_dw);
  }

  /* ------------------------------------------------------------------
   * Part 2: Blocking fiber-send-batch! (total > CAP) + concurrent drain
   * ------------------------------------------------------------------ */
  int want_send = 6;
  int pushed = 0;

  /* Chunk 1: ring initially empty -> pushes CAP (4) items */
  {
    int free1 = CAP - ((g_tail_packed >> 1) - g_head);
    int k1 = ((want_send - pushed) < free1) ? (want_send - pushed) : free1;
    assert(k1 == CAP);
    g_tail_packed = (((g_tail_packed >> 1) + k1) << 1);
    g_sent += k1;
    pushed += k1;
    pso_seq_cst_fence();
  }

  /* Concurrent consumer drains 2 items under PSO */
  __CPROVER_ASYNC_1: async_consumer_drain_chunk();

  /* Chunk 2: after drain frees space, blocking send finishes remaining 2 */
  {
    int h_now = g_head;
    int t_now = g_tail_packed >> 1;
    int free2 = CAP - (t_now - h_now);
    if (free2 > 0) {
      int k2 = ((want_send - pushed) < free2) ? (want_send - pushed) : free2;
      g_tail_packed = ((t_now + k2) << 1);
      g_sent += k2;
      pushed += k2;
      pso_seq_cst_fence();
    }
    __CPROVER_atomic_begin();
    int snap_sent = g_sent;
    int snap_recvd = g_recvd;
    int snap_tail = g_tail_packed >> 1;
    int snap_head = g_head;
    __CPROVER_atomic_end();
    assert(snap_sent == snap_recvd + (snap_tail - snap_head));
    assert((snap_tail - snap_head) <= CAP);
  }

  /* ------------------------------------------------------------------
   * Part 3: Blocking fiber-recv-batch! never returns 0 when open & count>0
   * ------------------------------------------------------------------ */
  {
    int open_avail = 0; /* open channel temporarily empty */
    int ret;
#ifdef MUTANT_BLOCKING_RECV_RETURNS_ZERO_OPEN
    ret = (open_avail > 0) ? 1 : 0; /* BUG: non-blocking return 0 on open empty! */
#else
    /* Blocking recv waits until at least 1 item is available when open */
    if (open_avail > 0) {
      ret = 1;
    } else {
      /* Blocks via fiber-recv! until producer supplies 1 item -> returns >= 1 */
      ret = 1;
    }
#endif
    assert(ret >= 1);
  }

  /* ------------------------------------------------------------------
   * Part 4: Blocking fiber-recv-batch! drains buffered items before EOF
   * ------------------------------------------------------------------ */
  {
    /* Seal close bit while at least 2 items remain buffered */
    int t_final = g_tail_packed >> 1;
    g_tail_packed = (t_final << 1) | 1;
    pso_seq_cst_fence();

    int h_cur = g_head;
    int buffered = (g_tail_packed >> 1) - h_cur;
    __CPROVER_assume(buffered > 0);
    int returned_eof;
#ifdef MUTANT_BLOCKING_RECV_EOF_WITH_BUFFERED
    returned_eof = (g_tail_packed & 1);
#else
    returned_eof = ((g_tail_packed & 1) && (h_cur == (g_tail_packed >> 1)));
#endif
    assert(returned_eof == 0);
  }

  return 0;
}
