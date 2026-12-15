/*
 * Bounded 8-Thread CBMC (--mm pso) formal verification model for Wave 18
 * native runtime optimizations:
 *
 *   1. Protocol A (8 concurrent threads T0..T7 under PSO):
 *      Adaptive Hybrid CAS/FAA Zero-Overshoot MPMC Queue (%lfq-deq-fast!):
 *        - T0..T3: 4 concurrent producers publishing payloads with PSO release
 *          fence + FAA(tail, 1) + CAS(slot, EMPTY, item) and asserting no
 *          producer CAS ever succeeds on a consumer-abandoned slot.
 *        - T4..T7: 4 concurrent consumers executing relaxed empty pre-check
 *          (h0 >= t0) before touching any slot, then Adaptive Hybrid Claim:
 *          zero-overshoot CAS(head, h0, h0+1) when (t0 - h0) < 2 (shallow)
 *          vs wait-free FAA(head, 1) when (t0 - h0) >= 2 (deep), plus
 *          atomic DELETED cancel sentinel fallback on preempted producer.
 *      Verifies: zero uninitialized payload reads under PSO, zero duplicate
 *      consumptions, zero abandoned-slot producer resurrections, and strict
 *      shallow-regime zero-overshoot (h < t0).
 *
 *   2. Protocol B (8 concurrent threads T0..T7 under PSO):
 *      Fast O(M + n) Parallel Major & Selective-Evac GC Bound Admission +
 *      8-Thread Adaptive-Spin Sense-Reversing OS-Futex Barrier (fast_bar_gen):
 *        - Verifies nondeterministic mature/young/evac/raw_marks/parked section
 *          layouts strictly satisfy actual_copied <= upper_small <= k_upper * cap
 *          so single-threaded census_array can be safely bypassed on Major GC.
 *        - 8 concurrent threads (T0..T7) synchronize across the packed
 *          (arrived | waiter_bit | gen | wake_issued) futex barrier verifying
 *          zero stranded waiters and full cross-thread PSO visibility.
 *
 *   3. Protocol C (8 concurrent threads T0..T7 under PSO):
 *      Cold-Path Slot-Keyed Exponential CAS Contention Backoff + Zero-Spill
 *      COW Bucket Replacement (concurrent-table-set! / ___VECTORCAS):
 *        - T0..T3: 4 concurrent writers copying immutable bucket vectors,
 *          publishing with PSO release CAS, and executing bounded slot-keyed
 *          backoff (1 <= nspins <= 64) on CAS loss.
 *        - T4..T7: 4 concurrent wait-free readers loading bucket pointer with
 *          Acquire ordering and asserting initialized payload consistency.
 *
 * Baseline verification:
 *   cbmc --sat-solver cadical --mm pso --bounds-check --signed-overflow-check --unwind 2 \
 *     dev/refactoring/modern-c/models/cbmc/wave18_hybrid_mpmc_fast_major_gc_backoff_and_barrier_pso.c
 *
 * Mutant falsification (5/5 must FAIL with exit code 10):
 *   -DMUTANT_1  (Hybrid MPMC consumer skips DELETED cancel sentinel on spin timeout -> lost item)
 *   -DMUTANT_2  (Hybrid MPMC producer drops PSO release fence before slot publish -> stale payload)
 *   -DMUTANT_3  (Fast Major GC bound omits mature_words on !is_minor -> reservation overflow)
 *   -DMUTANT_4  (Adaptive-spin futex barrier drops PSO release fence before gen flip -> stale phase)
 *   -DMUTANT_5  (COW bucket set drops PSO release fence before CAS publish -> uninit bucket read)
 */

#include <stdint.h>
#include <stdbool.h>
#include <stddef.h>
#include <assert.h>

extern unsigned int nondet_uint(void);
extern void __CPROVER_assume(bool);
extern void __CPROVER_atomic_begin(void);
extern void __CPROVER_atomic_end(void);
extern void __CPROVER_fence(const char *, ...);

/* =========================================================================
 * Protocol A: 8-Thread Adaptive Hybrid CAS/FAA Zero-Overshoot MPMC Queue
 * ========================================================================= */

#define MPMC_EMPTY   0u
#define MPMC_DELETED 99u
#define MPMC_HYBRID_THRESHOLD 2u

static uint8_t q_slot0 = MPMC_EMPTY, q_slot1 = MPMC_EMPTY, q_slot2 = MPMC_EMPTY, q_slot3 = MPMC_EMPTY;
static uint8_t q_data0 = 0u, q_data1 = 0u, q_data2 = 0u, q_data3 = 0u;
static uint8_t q_seen0 = 0u, q_seen1 = 0u, q_seen2 = 0u, q_seen3 = 0u;
static uint8_t q_abandoned0 = 0u, q_abandoned1 = 0u, q_abandoned2 = 0u, q_abandoned3 = 0u;
static uint8_t q_tail = 0u;
static uint8_t q_head = 0u;

#define DEFINE_HYBRID_PROD(IDX, VAL, PAYLOAD) \
static void hybrid_prod_##IDX(void) { \
  __CPROVER_atomic_begin(); \
  q_tail = (uint8_t)(q_tail + 1u); \
  __CPROVER_atomic_end(); \
  q_data##IDX = (PAYLOAD); \
  if (MPMC_REL_ENQ) __CPROVER_fence("WWfence", "RWfence"); \
  bool won = false; \
  __CPROVER_atomic_begin(); \
  if (q_slot##IDX == MPMC_EMPTY) { \
    q_slot##IDX = (VAL); \
    won = true; \
  } \
  __CPROVER_atomic_end(); \
  if (won) { \
    assert(q_abandoned##IDX == 0u); \
  } \
}

#define HANDLE_HYBRID_CONSUME(IDX, VAL, PAYLOAD) do { \
  uint8_t val = q_slot##IDX; \
  __CPROVER_fence("RRfence", "RWfence"); \
  if (val == MPMC_EMPTY) { \
    if (MPMC_CANCEL_SENTINEL) { \
      __CPROVER_atomic_begin(); \
      if (q_slot##IDX == MPMC_EMPTY) { \
        q_slot##IDX = MPMC_DELETED; \
        q_abandoned##IDX = 1u; \
      } else { \
        val = q_slot##IDX; \
      } \
      __CPROVER_atomic_end(); \
    } else { \
      q_abandoned##IDX = 1u; \
      return; \
    } \
  } \
  if (val != MPMC_EMPTY && val != MPMC_DELETED) { \
    assert(val == (VAL)); \
    assert(q_data##IDX == (PAYLOAD)); \
    q_slot##IDX = MPMC_DELETED; \
    q_seen##IDX = (uint8_t)(q_seen##IDX + 1u); \
    assert(q_seen##IDX == 1u); \
  } \
} while (0)

#ifdef MUTANT_1
#define MPMC_CANCEL_SENTINEL false
#else
#define MPMC_CANCEL_SENTINEL true
#endif

#ifdef MUTANT_2
#define MPMC_REL_ENQ false
#else
#define MPMC_REL_ENQ true
#endif

DEFINE_HYBRID_PROD(0, 1u, 100u)
DEFINE_HYBRID_PROD(1, 2u, 101u)
DEFINE_HYBRID_PROD(2, 3u, 102u)
DEFINE_HYBRID_PROD(3, 4u, 103u)

static void proto_a_consumer(void)
{
  uint8_t h0 = q_head;
  if (h0 >= 4u)
    return;
  uint8_t t0 = q_tail;
  /* Zero-slot-touch relaxed empty pre-check. */
  if (h0 >= t0)
    return;

  uint8_t h = 4u;
  if ((uint8_t)(t0 - h0) < MPMC_HYBRID_THRESHOLD)
    {
      /* Shallow regime: zero-overshoot CAS(head, h0, h0 + 1). */
      bool ok = false;
      __CPROVER_atomic_begin();
      if (q_head == h0)
        {
          q_head = (uint8_t)(h0 + 1u);
          ok = true;
        }
      __CPROVER_atomic_end();
      if (!ok)
        return;
      h = h0;
      assert(h < t0);
    }
  else
    {
      /* Deep regime: wait-free FAA(head, 1). */
      __CPROVER_atomic_begin();
      h = q_head;
      if (h < 4u)
        q_head = (uint8_t)(h + 1u);
      __CPROVER_atomic_end();
      if (h >= 4u)
        return;
    }

  if (h == 0u) HANDLE_HYBRID_CONSUME(0, 1u, 100u);
  else if (h == 1u) HANDLE_HYBRID_CONSUME(1, 2u, 101u);
  else if (h == 2u) HANDLE_HYBRID_CONSUME(2, 3u, 102u);
  else if (h == 3u) HANDLE_HYBRID_CONSUME(3, 4u, 103u);
}

/* =========================================================================
 * Protocol B: Fast O(M + n) Major GC Bound + 8-Thread Adaptive Futex Barrier
 * ========================================================================= */

/* Packed 8-bit barrier word:
 *   [3:0] arrived count (0..7)
 *   [4]   waiter bit set (bit 0 of fast_bar_gen)
 *   [5]   generation flipped (0 -> 1)
 *   [6]   futex wake_all issued
 */
#define BAR_ARR_MASK 0x0Fu
#define BAR_WAIT_BIT (1u << 4)
#define BAR_GEN_BIT  (1u << 5)
#define BAR_WAKE_BIT (1u << 6)

static uint8_t b_word = 0u;
static uint8_t b_p0 = 0u, b_p1 = 0u, b_p2 = 0u, b_p3 = 0u;
static uint8_t b_p4 = 0u, b_p5 = 0u, b_p6 = 0u, b_p7 = 0u;

static void proto_b_arriver(uint8_t tid)
{
  if (tid == 0u) b_p0 = 1u;
  else if (tid == 1u) b_p1 = 2u;
  else if (tid == 2u) b_p2 = 3u;
  else if (tid == 3u) b_p3 = 4u;
  else if (tid == 4u) b_p4 = 5u;
  else if (tid == 5u) b_p5 = 6u;
  else if (tid == 6u) b_p6 = 7u;

#ifndef MUTANT_4
  __CPROVER_fence("WWfence", "RWfence");
#endif

  bool slept = false;
  __CPROVER_atomic_begin();
  uint8_t w = b_word;
  uint8_t arr = (uint8_t)((w & BAR_ARR_MASK) + 1u);
  w = (uint8_t)((w & ~BAR_ARR_MASK) | arr);
  if ((w & BAR_GEN_BIT) == 0u)
    {
      w = (uint8_t)(w | BAR_WAIT_BIT);
      slept = true;
    }
  b_word = w;
  __CPROVER_atomic_end();

  __CPROVER_assume((b_word & BAR_GEN_BIT) != 0u);
  __CPROVER_fence("RRfence", "RWfence");
  if (slept)
    assert((b_word & BAR_WAKE_BIT) != 0u);
  assert(b_p7 == 8u);
}

static void proto_b_closer(void)
{
  b_p7 = 8u;
#ifndef MUTANT_4
  __CPROVER_fence("WWfence", "RWfence");
#endif
  __CPROVER_assume((b_word & BAR_ARR_MASK) == 7u);
  __CPROVER_atomic_begin();
  uint8_t w = b_word;
  uint8_t wake = (w & BAR_WAIT_BIT) ? BAR_WAKE_BIT : 0u;
  b_word = (uint8_t)((w & ~BAR_WAIT_BIT) | BAR_GEN_BIT | wake);
  __CPROVER_atomic_end();

  __CPROVER_fence("RRfence", "RWfence");
  assert(b_p0 == 1u && b_p1 == 2u && b_p2 == 3u && b_p3 == 4u &&
         b_p4 == 5u && b_p5 == 6u && b_p6 == 7u);
}

static void proto_b_fast_major_bound_check(void)
{
  unsigned int half_words = 64u;
  unsigned int cap = 64u;
  unsigned int mat0 = nondet_uint();
  unsigned int mat1 = nondet_uint();
  unsigned int yng0 = nondet_uint();
  unsigned int yng1 = nondet_uint();
  unsigned int stk0 = nondet_uint();
  unsigned int stk1 = nondet_uint();
  unsigned int raw0 = nondet_uint();
  __CPROVER_assume(mat0 <= half_words && mat1 <= half_words);
  __CPROVER_assume(yng0 <= half_words && yng1 <= half_words);
  __CPROVER_assume(stk0 <= 16u && stk1 <= 16u);
  __CPROVER_assume(raw0 <= 16u && (yng0 + raw0) <= half_words);
  __CPROVER_assume(mat0 >= 8u);

  unsigned int live_mat = nondet_uint();
  unsigned int live_yng = nondet_uint();
  __CPROVER_assume(live_mat <= mat0 + mat1);
  __CPROVER_assume(live_yng <= yng0 + yng1 + raw0);
  unsigned int actual_copied = live_mat + live_yng + stk0 + stk1;

#ifndef MUTANT_3
  unsigned int upper_small = mat0 + mat1 + (yng0 + raw0) + yng1 + 2u * (stk0 + stk1);
#else
  unsigned int upper_small = (yng0 + raw0) + yng1 + 2u * (stk0 + stk1);
#endif
  unsigned int k_upper = (upper_small + 63u) >> 6;
  assert(actual_copied <= upper_small);
  assert(actual_copied <= k_upper * cap);
}

/* =========================================================================
 * Protocol C: 8-Thread Zero-Spill COW Bucket Update + Slot-Keyed CAS Backoff
 * ========================================================================= */

#define COW_SLOTS 5u
static uint8_t cow_val[COW_SLOTS];
static uint8_t cow_key[COW_SLOTS];
static uint8_t cow_bucket_ptr = 0u;

static uint8_t cow_backoff_nspins(uint8_t streak, uint8_t r, bool hard_collision)
{
  if (hard_collision)
    return (uint8_t)(1u + (r & ((1u << streak) - 1u)));
  return (uint8_t)(1u + (r & 3u));
}

static void proto_c_writer(uint8_t wid)
{
  uint8_t my_slot = (uint8_t)(wid + 1u);
  uint8_t streak = 0u;
  uint8_t cur = cow_bucket_ptr;
  __CPROVER_fence("RRfence", "RWfence");
  uint8_t old_v = cow_val[cur];
  cow_key[my_slot] = 42u;
  cow_val[my_slot] = (uint8_t)(old_v + 1u);
#ifndef MUTANT_5
  __CPROVER_fence("WWfence", "RWfence");
#endif
  uint8_t prev;
  __CPROVER_atomic_begin();
  prev = cow_bucket_ptr;
  if (prev == cur)
    cow_bucket_ptr = my_slot;
  __CPROVER_atomic_end();
  if (prev == cur)
    return;
  if (streak < 6u)
    streak = (uint8_t)(streak + 1u);
  uint8_t nspins = cow_backoff_nspins(streak, (uint8_t)(wid * 13u), true);
  assert(nspins >= 1u && nspins <= 64u);
}

static void proto_c_reader(void)
{
  uint8_t idx = cow_bucket_ptr;
  __CPROVER_fence("RRfence", "RWfence");
  assert(idx < COW_SLOTS);
  assert(cow_key[idx] == 42u);
  assert(cow_val[idx] >= 1u && cow_val[idx] <= 5u);
}

/* =========================================================================
 * 8-Thread Dispatcher (T0..T7 with value-passed mode)
 * ========================================================================= */

static void thread_entry(uint8_t tid, uint8_t mode)
{
  if (mode == 0u)
    {
      if (tid == 0u) hybrid_prod_0();
      else if (tid == 1u) hybrid_prod_1();
      else if (tid == 2u) hybrid_prod_2();
      else if (tid == 3u) hybrid_prod_3();
      else proto_a_consumer();
    }
  else if (mode == 1u)
    {
      if (tid < 7u)
        proto_b_arriver(tid);
      else
        proto_b_closer();
    }
  else
    {
      if (tid < 4u)
        proto_c_writer(tid);
      else
        proto_c_reader();
    }
}

int main(void)
{
  uint8_t mode = (uint8_t)(nondet_uint() % 3u);

  if (mode == 1u)
    proto_b_fast_major_bound_check();
  if (mode == 2u)
    {
      cow_key[0] = 42u;
      cow_val[0] = 1u;
    }

  __CPROVER_ASYNC_0: thread_entry(0u, mode);
  __CPROVER_ASYNC_1: thread_entry(1u, mode);
  __CPROVER_ASYNC_2: thread_entry(2u, mode);
  __CPROVER_ASYNC_3: thread_entry(3u, mode);
  __CPROVER_ASYNC_4: thread_entry(4u, mode);
  __CPROVER_ASYNC_5: thread_entry(5u, mode);
  __CPROVER_ASYNC_6: thread_entry(6u, mode);
  __CPROVER_ASYNC_7: thread_entry(7u, mode);

  return 0;
}
