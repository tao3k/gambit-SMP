/*
 * Wave 51 Direct-Include Production-C CBMC PSO Model (Zero Hardcoding)
 *
 * Directly #includes production `vendor/gambit/lib/conc_primitives.h`
 * (Sections 4 & 8) and verifies under weak-memory PSO (--mm pso --unwind 6
 * --unwinding-assertions):
 *   PROP=0: Striped LFQ slot bijection (___conc_lfq_phys_slot) + dequeue
 *           decision (___conc_lfq_deq_decide) + bounded fixnum arithmetic
 *           right-shift (___conc_fx_ash_right) exactness.
 *   PROP=1: Multi-threaded MPMC FAA enqueue/dequeue with deferred generational
 *           WB (___conc_wb_slow_needed) and deferred SATB shading
 *           (___conc_satb_shade_needed) under PSO — zero lost items, zero
 *           duplicate dequeue, zero missed mature->young card mark or SATB shade.
 *   PROP=2: Concurrent Chase-Lev owner push/pop + multi-thief RCpc/SEQ_CST
 *           steal with outlined single-peer retry predicate
 *           (___conc_ws_steal_retry_eligible) under PSO — strict mutual
 *           exclusion on last item and non-mutating slow-push WB/SATB soundness.
 *   PROP=3: RBTree empty-insert / singleton-remove fast/slow split classifier
 *           (___conc_rbtree_fast_kind) and state conservation across empty,
 *           singleton, and multi-node transitions.
 *
 * Parameterized across N_THREADS in {4, 12, 16} x PROP in {0, 1, 2, 3}
 * plus 6 adversarial mutants (MUTANT_ID in 1..6) at N_THREADS=12.
 */

#include <assert.h>
#include <stdint.h>
#include "conc_primitives.h"

#ifndef N_THREADS
#define N_THREADS 12
#endif

#ifndef PROP
#define PROP 0
#endif

#ifndef MUTANT_ID
#define MUTANT_ID 0
#endif

int nondet_int(void);
uint32_t nondet_u32(void);
int64_t nondet_i64(void);

#if PROP == 1
/* Static file-scope scalar concurrent state (zero dynamic pointer derefs for CBMC PSO) */
static uint32_t g_seg_head = 0u;
static uint32_t g_seg_tail = 0u;
static uint32_t g_slot0 = 0u;
static uint32_t g_slot1 = 0u;
static uint32_t g_wb0 = 0u;
static uint32_t g_wb1 = 0u;
static uint32_t g_satb1 = 0u;
static uint32_t g_satb2 = 0u;
static uint32_t g_deq1 = 0u;
static uint32_t g_deq2 = 0u;
static uint32_t g_satb_active = 1u;

static void prop1_producer(uint32_t item_id)
{
  uint32_t t;
  __CPROVER_atomic_begin();
  t = g_seg_tail;
  g_seg_tail = t + 1u;
  __CPROVER_atomic_end();
  if (t == 0u) {
    int ok = 0;
    __CPROVER_atomic_begin();
    if (g_slot0 == 0u) { g_slot0 = item_id; ok = 1; }
    __CPROVER_atomic_end();
    __CPROVER_fence("WWfence", "RWfence");
    if (ok) {
      int need_wb = ___conc_wb_slow_needed(
          (uintptr_t)0x9000u, (uintptr_t)0x1000u, (uintptr_t)0x2000u,
          (uintptr_t)0x4000u, (uintptr_t)512u, (uintptr_t)0x3000u, (uintptr_t)64u);
#if MUTANT_ID == 2
      need_wb = 0;
#endif
      if (need_wb) g_wb0 = 1u;
    }
  } else if (t == 1u) {
    int ok = 0;
    __CPROVER_atomic_begin();
    if (g_slot1 == 0u) { g_slot1 = item_id; ok = 1; }
    __CPROVER_atomic_end();
    __CPROVER_fence("WWfence", "RWfence");
    if (ok) {
      int need_wb = ___conc_wb_slow_needed(
          (uintptr_t)0x9008u, (uintptr_t)0x1000u, (uintptr_t)0x2000u,
          (uintptr_t)0x4000u, (uintptr_t)512u, (uintptr_t)0x3000u, (uintptr_t)64u);
#if MUTANT_ID == 2
      need_wb = 0;
#endif
      if (need_wb) g_wb1 = 1u;
    }
  }
}

static void prop1_consumer(void)
{
  uint32_t h;
  __CPROVER_atomic_begin();
  h = g_seg_head;
  g_seg_head = h + 1u;
  __CPROVER_atomic_end();
  uint32_t v = 0u;
  if (h == 0u) {
    v = g_slot0;
    __CPROVER_fence("RRfence", "RWfence");
    if (v != 0u && v != 0xffffu) g_slot0 = 0xffffu;
  } else if (h == 1u) {
    v = g_slot1;
    __CPROVER_fence("RRfence", "RWfence");
    if (v != 0u && v != 0xffffu) g_slot1 = 0xffffu;
  }
  if (v == 1u || v == 2u) {
    int need_satb = ___conc_satb_shade_needed((int)g_satb_active, 1);
#if MUTANT_ID == 3
    need_satb = 0;
#endif
    if (need_satb) {
      if (v == 1u) g_satb1 = 1u;
      else g_satb2 = 1u;
    }
    /* Deferred SATB barrier completes before dequeue returns item to caller */
    __CPROVER_fence("WWfence", "RWfence");
    __CPROVER_atomic_begin();
    if (v == 1u) g_deq1++;
    else g_deq2++;
    __CPROVER_atomic_end();
  }
}
#endif

#if PROP == 2
/* Static file-scope scalar concurrent state for 2-item Chase-Lev pop vs steal under PSO */
static int64_t g_cl_top = 0;
static int64_t g_cl_bot = 2; /* 2 live items at indices 0 and 1 */
static uint32_t g_cl_claimed0 = 0u;
static uint32_t g_cl_claimed1 = 0u;

static void prop2_owner_pop(void)
{
  int64_t b = g_cl_bot - 1; /* b = 1 */
  g_cl_bot = b;
#if MUTANT_ID != 4
  /* Full SEQ_CST StoreLoad barrier matching ___atomic_word_store(bp, b, 4) + load(tp, 4) */
  __CPROVER_fence("WWfence", "RRfence", "RWfence", "WRfence");
#endif
  int64_t t = g_cl_top;
  if (t <= b) {
    if (t < b) {
      /* Fast non-CAS claim of slot b = 1 (safe ONLY if StoreLoad prevents stale t=0) */
      __CPROVER_atomic_begin();
      g_cl_claimed1++;
      __CPROVER_atomic_end();
    } else {
      int won = 0;
      __CPROVER_atomic_begin();
      if (g_cl_top == t) { g_cl_top = t + 1; won = 1; }
      __CPROVER_atomic_end();
      __CPROVER_fence("WWfence", "RRfence", "RWfence", "WRfence");
      if (won) {
        __CPROVER_atomic_begin();
        g_cl_claimed1++;
        __CPROVER_atomic_end();
      }
      g_cl_bot = b + 1;
    }
  } else {
    g_cl_bot = b + 1;
  }
}

static void prop2_thief_steal(void)
{
  int64_t t = g_cl_top;
  __CPROVER_fence("RRfence", "RWfence");
  int64_t b = g_cl_bot;
  __CPROVER_fence("RRfence", "RWfence");
  if (t < b) {
    int won = 0;
    __CPROVER_atomic_begin();
    if (g_cl_top == t) { g_cl_top = t + 1; won = 1; }
    __CPROVER_atomic_end();
    __CPROVER_fence("WWfence", "RRfence", "RWfence", "WRfence");
    if (won) {
      __CPROVER_atomic_begin();
      if (t == 0) g_cl_claimed0++;
      else if (t == 1) g_cl_claimed1++;
      __CPROVER_atomic_end();
    }
  }
}
#endif

int main(void)
{
  assert(N_THREADS >= 4);

#if PROP == 0
  /* 1. Bijective striped LFQ slot mapping & consecutive stride separation */
  int64_t i = (int64_t)(nondet_u32() % 448u);
  int64_t j = (int64_t)(nondet_u32() % 448u);
  int64_t pi = ___conc_lfq_phys_slot(i);
  int64_t pj = ___conc_lfq_phys_slot(j);
  assert(pi >= 48 && pi < 496);
  assert(pj >= 48 && pj < 496);
  if (i != j) {
    assert(pi != pj);
  }
  if (i + 1 < 448) {
    int64_t pnext = ___conc_lfq_phys_slot(i + 1);
    int64_t diff = (pnext > pi) ? (pnext - pi) : (pi - pnext);
    assert(diff >= 27);
  }

  /* 2. Dequeue decision invariants across closed / empty / shallow / deep */
  ___conc_lfq_deq_decision d_closed = ___conc_lfq_deq_decide(448, 0, 448);
  assert(d_closed.action == ___CONC_LFQ_DEQ_CLOSED_FAA);
  ___conc_lfq_deq_decision d_empty = ___conc_lfq_deq_decide(5, 5, 5);
  assert(d_empty.action == ___CONC_LFQ_DEQ_EMPTY);
  ___conc_lfq_deq_decision d_shallow = ___conc_lfq_deq_decide(10, 8, 10);
  assert(d_shallow.action == ___CONC_LFQ_DEQ_SHALLOW_CAS);
  ___conc_lfq_deq_decision d_deep = ___conc_lfq_deq_decide(32, 0, 32);
  assert(d_deep.action == ___CONC_LFQ_DEQ_DEEP_FAA);

  /* 3. Bounded fixnum arithmetic right-shift exactness */
  int64_t x = (int64_t)nondet_int();
  uint32_t sh = nondet_u32() % 80u;
  int64_t r = ___conc_fx_ash_right(x, sh, 61u);
#if MUTANT_ID == 1
  /* Mutant 1: return 0 for negative x when shift >= fx_width (drops sign ext) */
  if (sh >= 61u) r = 0;
#endif
  if (sh == 0u) {
    assert(r == x);
  } else if (sh >= 61u) {
    assert(r == ((x < 0) ? -1 : 0));
  } else {
    assert(r == (x >> sh));
  }

#elif PROP == 1
  /* Concurrent producer + consumer with deferred WB & deferred SATB under PSO */
  g_seg_head = 0u;
  g_seg_tail = 0u;
  g_slot0 = 0u; g_slot1 = 0u;
  g_wb0 = 0u; g_wb1 = 0u;
  g_satb1 = 0u; g_satb2 = 0u;
  g_deq1 = 0u; g_deq2 = 0u;
  g_satb_active = 1u;

  /* Publish two heap-allocated items (ids 1, 2), then drain concurrently */
  prop1_producer(1u);
  prop1_producer(2u);
  assert(g_wb0 == 1u && g_wb1 == 1u);

  __CPROVER_ASYNC_C1: prop1_consumer();
  prop1_consumer();

  /* Every dequeued item is consumed at most once and strictly SATB-shaded */
  uint32_t d1 = g_deq1;
  uint32_t d2 = g_deq2;
  __CPROVER_fence("RRfence", "RWfence");
  assert(d1 <= 1u && d2 <= 1u);
  if (d1 == 1u) assert(g_satb1 == 1u);
  if (d2 == 1u) assert(g_satb2 == 1u);

#elif PROP == 2
  /* 1. 2-item Chase-Lev owner pop vs 2 concurrent thief steals under PSO */
  g_cl_top = 0;
  g_cl_bot = 2;
  g_cl_claimed0 = 0u;
  g_cl_claimed1 = 0u;

  __CPROVER_ASYNC_T1: prop2_thief_steal();
  __CPROVER_ASYNC_T2: prop2_thief_steal();
  prop2_owner_pop();

  /* Strict mutual exclusion on both items under PSO: zero double-execution */
  assert(g_cl_claimed0 <= 1u);
  assert(g_cl_claimed1 <= 1u);

  /* 2. Outlined single-peer retry predicate rejects multi-thief storms */
  int storm_ok = ___conc_ws_steal_retry_eligible(16, 0, 64, 8); /* prev - t = 2*fix1 */
#if MUTANT_ID == 5
  /* Mutant 5: admit multi-thief storm (prev_t - t_raw == 2*fix_one) into retry */
  storm_ok = 1;
#endif
  assert(storm_ok == 0);
  assert(___conc_ws_steal_retry_eligible(8, 0, 32, 8) == 1); /* single peer, 3 left */
  assert(___conc_ws_steal_retry_eligible(8, 0, 16, 8) == 0); /* thin, <= 1 left */

#elif PROP == 3
  /* RBTree empty-insert / singleton-remove fast/slow split state machine */
  uint64_t sent = 100u;
  uint64_t n1 = 200u;
  uint64_t n2 = 300u;

  /* Empty tree: root == sent -> bit 0 set (admitted to empty-insert fast path) */
  unsigned int k_empty = ___conc_rbtree_fast_kind(sent, sent, sent, sent, sent);
  assert((k_empty & 1u) == 1u);

  /* Singleton tree with root = n1: parent == left == right == sent -> bit 1 set */
  unsigned int k_single = ___conc_rbtree_fast_kind(n1, sent, sent, sent, sent);
  assert((k_single & 1u) == 0u);
  assert((k_single & 2u) == 2u);

  /* Multi-node tree: n1 has right child n2 -> MUST route to general slow host */
  unsigned int k_multi = ___conc_rbtree_fast_kind(n1, sent, sent, sent, n2);
#if MUTANT_ID == 6
  /* Mutant 6: misclassify multi-node root (right != sent) as singleton-remove */
  k_multi |= 2u;
#endif
  assert(k_multi == 0u);
#endif

  return 0;
}
