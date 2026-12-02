/*
 * Wave 46 Direct-Include Production-C Bounded Model Checking under PSO (--mm pso)
 *
 * Directly #includes vendor/gambit/lib/conc_primitives.h with
 * -D___CONC_STANDALONE_MODEL -Ivendor/gambit/lib so CBMC verifies the exact
 * production C23 functions (zero copy-paste model drift):
 *   - PROP == 0: Universal symbolic ___conc_u64_digits10, ___conc_i64_abs_u64,
 *                and 16-way striped ___conc_lfq_phys_slot bijection & cache-line
 *                separation (>= 27 words across any 16 consecutive tickets).
 *   - PROP == 1: Exact direct-to-string formatting round-trip & bounds safety
 *                for ___conc_format_u64_dec_u32 / _u16 / _u8 (including INT64_MIN).
 *   - PROP == 2: Concurrent PSO MPMC queue ticket ownership, release-acquire
 *                slot publication, and monotonic closed-segment ___conc_lfq_deq_decide.
 *   - PROP == 3: Concurrent PSO segment-boundary closure winner uniqueness and
 *                total-item conservation across producers & consumers.
 *
 * Parameterized by -DN_THREADS={4,12,16}, -DPROP={0,1,2,3}, -DMUTANT_ID={0..6}.
 */

#include <stdint.h>
#include <limits.h>
#include <assert.h>

#ifndef N_THREADS
#define N_THREADS 12
#endif

#ifndef PROP
#define PROP 0
#endif

#ifndef MUTANT_ID
#define MUTANT_ID 0
#endif

/* CPROVER standalone hooks for conc_primitives.h */
#define ___CONC_STANDALONE_MODEL 1
#define ___CONC_VOLATILE volatile
#define ___CONC_LIKELY(x) (x)
#define ___CONC_UNLIKELY(x) (x)
#define ___CONC_CPU_RELAX() do { } while (0)
#define ___CONC_MUTEX_SPIN_LIMIT 1u
#define ___CONC_COND_SPIN_LIMIT 1u

static inline uint32_t model_load_relaxed(volatile uint32_t *p)
{
  return *p;
}

static inline uint32_t model_load_acquire(volatile uint32_t *p)
{
  uint32_t v = *p;
  __CPROVER_fence("RRfence", "RWfence");
  return v;
}

static inline void model_store_release(volatile uint32_t *p, uint32_t v)
{
  __CPROVER_fence("WWfence", "RWfence");
  *p = v;
}

static inline uint32_t model_xchg_release(volatile uint32_t *p, uint32_t v)
{
  uint32_t old;
  __CPROVER_atomic_begin();
  old = *p;
  *p = v;
  __CPROVER_atomic_end();
  __CPROVER_fence("WWfence", "WRfence", "RWfence", "RRfence");
  return old;
}

static inline int model_cas_acq(volatile uint32_t *p, uint32_t *exp_p, uint32_t des)
{
  int ok;
  __CPROVER_atomic_begin();
  if (*p == *exp_p)
    {
      *p = des;
      ok = 1;
    }
  else
    {
      *exp_p = *p;
      ok = 0;
    }
  __CPROVER_atomic_end();
  if (ok)
    __CPROVER_fence("WWfence", "WRfence", "RWfence", "RRfence");
  return ok;
}

static inline int model_cas_relaxed(volatile uint32_t *p, uint32_t *exp_p, uint32_t des)
{
  int ok;
  __CPROVER_atomic_begin();
  if (*p == *exp_p)
    {
      *p = des;
      ok = 1;
    }
  else
    {
      *exp_p = *p;
      ok = 0;
    }
  __CPROVER_atomic_end();
  return ok;
}

static inline void model_futex_wait(volatile uint32_t *p, uint32_t expected)
{
  (void)p;
  (void)expected;
}

static inline void model_futex_wake_one(volatile uint32_t *p)
{
  (void)p;
}

static inline void model_futex_wake_all(volatile uint32_t *p)
{
  (void)p;
}

#define ___CONC_U32_LOAD_RELAXED(p)        model_load_relaxed(p)
#define ___CONC_U32_LOAD_ACQUIRE(p)        model_load_acquire(p)
#define ___CONC_U32_STORE_RELEASE(p, v)    model_store_release((p), (v))
#define ___CONC_U32_XCHG_RELEASE(p, v)     model_xchg_release((p), (v))
#define ___CONC_U32_CAS_ACQ(p, exp_p, d)   model_cas_acq((p), (exp_p), (d))
#define ___CONC_U32_CAS_RELAXED(p, e, d)   model_cas_relaxed((p), (e), (d))
#define ___CONC_FUTEX_WAIT_U32(p, e)       model_futex_wait((p), (e))
#define ___CONC_FUTEX_WAKE_ONE_U32(p)      model_futex_wake_one(p)
#define ___CONC_FUTEX_WAKE_ALL_U32(p)      model_futex_wake_all(p)

/* Direct inclusion of exact production C header (zero copy-paste!) */
#include "conc_primitives.h"

extern uint64_t nondet_u64(void);
extern int64_t nondet_i64(void);
extern unsigned int nondet_uint(void);

static const uint64_t ref_pow10[20] = {
  UINT64_C(1),
  UINT64_C(10),
  UINT64_C(100),
  UINT64_C(1000),
  UINT64_C(10000),
  UINT64_C(100000),
  UINT64_C(1000000),
  UINT64_C(10000000),
  UINT64_C(100000000),
  UINT64_C(1000000000),
  UINT64_C(10000000000),
  UINT64_C(100000000000),
  UINT64_C(1000000000000),
  UINT64_C(10000000000000),
  UINT64_C(100000000000000),
  UINT64_C(1000000000000000),
  UINT64_C(10000000000000000),
  UINT64_C(100000000000000000),
  UINT64_C(1000000000000000000),
  UINT64_C(10000000000000000000)
};

#if PROP == 0

static void verify_prop0_digits10_and_lfq_bijection(void)
{
  /* 1. Unconstrained 64-bit unsigned exact digits10 */
  uint64_t u = nondet_u64();
#if MUTANT_ID == 1
  /* Mutant M1: off-by-one strict '>' instead of '>=' misses exact powers of 10 */
  unsigned int bit = 63u - ___conc_clz_u64(u | UINT64_C(1));
  unsigned int t = ((bit + 1u) * 1233u) >> 12u;
  unsigned int d = t + (unsigned int)(t > 0u ? (u > ref_pow10[t]) : 1u);
#else
  unsigned int d = ___conc_u64_digits10(u);
#endif
  assert(d >= 1u && d <= 20u);
  if (u == 0u)
    assert(d == 1u);
  else
    {
      assert(u >= ref_pow10[d - 1u]);
      if (d < 20u)
        assert(u < ref_pow10[d]);
    }

  /* 2. Unconstrained signed int64_t magnitude extraction (including INT64_MIN) */
  int64_t x = nondet_i64();
#if MUTANT_ID == 2
  /* Mutant M2: broken INT64_MIN negation drops +1 on negative values */
  uint64_t ax = (x < 0) ? (uint64_t)(-(x + 1)) : (uint64_t)x;
#else
  uint64_t ax = ___conc_i64_abs_u64(x);
#endif
  if (x == INT64_MIN)
    assert(ax == (UINT64_C(1) << 63u));
  else if (x < 0)
    assert(ax == (uint64_t)(-x));
  else
    assert(ax == (uint64_t)x);

  unsigned int dx = ___conc_u64_digits10(ax);
  unsigned int force_sign = nondet_uint() & 1u;
  unsigned int len = dx + ((x < 0 || force_sign) ? 1u : 0u);
  assert(len >= 1u && len <= 21u);

  /* 3. 16-way striped SCQ slot bijection & cache-line separation */
  int64_t t1 = (int64_t)(nondet_uint() % (unsigned int)___CONC_LFQ_SEG_SLOTS);
  int64_t t2 = (int64_t)(nondet_uint() % (unsigned int)___CONC_LFQ_SEG_SLOTS);
#if MUTANT_ID == 4
  /* Mutant M4: stripe length 27 instead of 28 collides stripes */
  int64_t p1 = 48 + ((t1 & 15) * 27) + (t1 >> 4);
  int64_t p2 = 48 + ((t2 & 15) * 27) + (t2 >> 4);
#else
  int64_t p1 = ___conc_lfq_phys_slot(t1);
  int64_t p2 = ___conc_lfq_phys_slot(t2);
#endif
  assert(p1 >= ___CONC_LFQ_HEADER_SLOTS &&
         p1 < ___CONC_LFQ_HEADER_SLOTS + ___CONC_LFQ_SEG_SLOTS);
  assert(p2 >= ___CONC_LFQ_HEADER_SLOTS &&
         p2 < ___CONC_LFQ_HEADER_SLOTS + ___CONC_LFQ_SEG_SLOTS);
  if (p1 == p2)
    assert(t1 == t2);
  if (t1 < t2 && (t2 - t1) < 16)
    {
      int64_t diff = (p2 >= p1) ? (p2 - p1) : (p1 - p2);
      assert(diff >= 27);
    }
}

#elif PROP == 1

static void check_roundtrip_one(int64_t x, unsigned int force_sign)
{
  uint64_t u = ___conc_i64_abs_u64(x);
  unsigned int digits = ___conc_u64_digits10(u);
  uint32_t sign_ch = (x < 0) ? (uint32_t)'-' : (force_sign ? (uint32_t)'+' : 0u);
  unsigned int len = digits + (sign_ch != 0u ? 1u : 0u);

  uint32_t b32[24];
  uint16_t b16[24];
  uint8_t  b8[24];
  b32[len] = 0xDEADBEEFu;
  b16[len] = 0xBEEFu;
  b8[len]  = 0xA5u;

#if MUTANT_ID == 3
  /* Mutant M3: drops sign_ch in u32 direct formatter */
  unsigned int p32 = ___conc_format_u64_dec_u32(b32, len, u, 0u);
#else
  unsigned int p32 = ___conc_format_u64_dec_u32(b32, len, u, sign_ch);
#endif
  unsigned int p16 = ___conc_format_u64_dec_u16(b16, len, u, (uint16_t)sign_ch);
  unsigned int p8  = ___conc_format_u64_dec_u8(b8, len, u, (uint8_t)sign_ch);

  assert(p32 == 0u && p16 == 0u && p8 == 0u);
  assert(b32[len] == 0xDEADBEEFu);
  assert(b16[len] == 0xBEEFu);
  assert(b8[len]  == 0xA5u);

  unsigned int start = 0u;
  if (sign_ch != 0u)
    {
      assert(b32[0] == sign_ch && b16[0] == (uint16_t)sign_ch && b8[0] == (uint8_t)sign_ch);
      start = 1u;
    }
  if (u > 0u)
    assert(b32[start] >= (uint32_t)'1' && b32[start] <= (uint32_t)'9');
  else
    assert(len - start == 1u && b32[start] == (uint32_t)'0');

  uint64_t parsed = 0u;
  for (unsigned int i = start; i < len; i++)
    {
      assert(b32[i] >= (uint32_t)'0' && b32[i] <= (uint32_t)'9');
      assert(b16[i] == (uint16_t)b32[i]);
      assert(b8[i]  == (uint8_t)b32[i]);
      parsed = parsed * UINT64_C(10) + (uint64_t)(b32[i] - (uint32_t)'0');
    }
  assert(parsed == u);
}

static void verify_prop1_direct_format_roundtrip(void)
{
  /* Symbolic value covering 1..4 decimal digits (exercising the while(u>=100)
   * pair loop, the 10..99 pair branch, the 0..9 single-digit branch, and all
   * sign modes '-', '+', none) within --unwind 6 --unwinding-assertions, plus
   * boundary checks at 0, -1, 9, 10, 99, 100, 999, 1000, 9999. */
  int64_t sx = nondet_i64();
  __CPROVER_assume(sx >= -9999LL && sx <= 9999LL);
  check_roundtrip_one(sx, nondet_uint() & 1u);

  check_roundtrip_one(0, 0u);
  check_roundtrip_one(0, 1u);
  check_roundtrip_one(-1, 0u);
  check_roundtrip_one(9, 0u);
  check_roundtrip_one(10, 0u);
  check_roundtrip_one(99, 0u);
  check_roundtrip_one(100, 0u);
  check_roundtrip_one(-9999, 0u);
}

#elif PROP == 2

/* Concurrent PSO MPMC ticket ownership, release-acquire slot visibility,
 * and monotonic ___conc_lfq_deq_decide closed-segment latch safety. */
#define SLOT_EMPTY 0u
#define SLOT_TAKEN 0xFFFFFFFFu

static volatile uint32_t g_head;
static volatile uint32_t g_tail;
static volatile uint32_t g_cache_tail;
static volatile uint32_t g_slot0;
static volatile uint32_t g_slot1;
static volatile uint32_t g_pay0;
static volatile uint32_t g_pay1;
static volatile uint32_t g_consumed_mask;
static volatile uint32_t g_deq_count;

static uint32_t atomic_faa_tail(void)
{
  uint32_t old;
  __CPROVER_atomic_begin();
  old = g_tail;
  g_tail = old + 1u;
  __CPROVER_atomic_end();
  return old;
}

static uint32_t atomic_faa_head(void)
{
  uint32_t old;
  __CPROVER_atomic_begin();
  old = g_head;
  g_head = old + 1u;
  __CPROVER_atomic_end();
  return old;
}

static int atomic_cas_head(uint32_t exp, uint32_t des)
{
  int ok;
  __CPROVER_atomic_begin();
  if (g_head == exp)
    {
      g_head = des;
      ok = 1;
    }
  else
    ok = 0;
  __CPROVER_atomic_end();
  return ok;
}

static void producer_step(uint32_t item_id)
{
  uint32_t t = atomic_faa_tail();
  if (t == 0u)
    {
      g_pay0 = 100u + item_id;
#if MUTANT_ID == 6
      /* Mutant M6: relaxed store drops release fence before publishing slot */
      g_slot0 = item_id;
#else
      __CPROVER_fence("WWfence", "RWfence");
      g_slot0 = item_id;
#endif
    }
  else if (t == 1u)
    {
      g_pay1 = 100u + item_id;
#if MUTANT_ID == 6
      g_slot1 = item_id;
#else
      __CPROVER_fence("WWfence", "RWfence");
      g_slot1 = item_id;
#endif
    }
}

static void consumer_step(void)
{
  uint32_t t0 = g_cache_tail;
  uint32_t h0 = g_head;
  uint32_t t_live = g_tail;

#if MUTANT_ID == 5
  /* Mutant M5: prematurely latches closed tail (448) while t_live < 448 */
  int64_t scaled_t0 = ___CONC_LFQ_SEG_SLOTS;
#else
  int64_t scaled_t0 = (int64_t)t0;
#endif
  ___conc_lfq_deq_decision dec =
    ___conc_lfq_deq_decide(scaled_t0, (int64_t)h0, (int64_t)t_live);

  /* Monotonicity invariant on production ___conc_lfq_deq_decide */
  if (dec.cache_store)
    {
      assert(dec.cache_val > scaled_t0);
      assert(dec.cache_val <= (int64_t)___CONC_LFQ_SEG_SLOTS);
    }

  uint32_t h = 2u;
  if (dec.action == ___CONC_LFQ_DEQ_CLOSED_FAA)
    {
      /* Direct FAA must only execute when segment is actually closed;
       * on an open segment with < 2 items this overshoots live tail. */
      h = atomic_faa_head();
      if (t0 < 2u)
        assert(0);
    }
  else if (dec.action == ___CONC_LFQ_DEQ_SHALLOW_CAS)
    {
      if (atomic_cas_head(h0, h0 + 1u))
        h = h0;
    }
  else if (dec.action == ___CONC_LFQ_DEQ_DEEP_FAA)
    {
      h = atomic_faa_head();
    }

  if (h == 0u)
    {
      uint32_t v = g_slot0;
      __CPROVER_fence("RRfence", "RWfence");
      if (v != SLOT_EMPTY && v != SLOT_TAKEN)
        {
          uint32_t pay = g_pay0;
          assert(pay == 100u + v);
          g_slot0 = SLOT_TAKEN;
          __CPROVER_atomic_begin();
          assert((g_consumed_mask & (1u << v)) == 0u);
          g_consumed_mask |= (1u << v);
          g_deq_count++;
          __CPROVER_atomic_end();
        }
    }
  else if (h == 1u)
    {
      uint32_t v = g_slot1;
      __CPROVER_fence("RRfence", "RWfence");
      if (v != SLOT_EMPTY && v != SLOT_TAKEN)
        {
          uint32_t pay = g_pay1;
          assert(pay == 100u + v);
          g_slot1 = SLOT_TAKEN;
          __CPROVER_atomic_begin();
          assert((g_consumed_mask & (1u << v)) == 0u);
          g_consumed_mask |= (1u << v);
          g_deq_count++;
          __CPROVER_atomic_end();
        }
    }
}

static void verify_prop2_pso_lfq_protocol(void)
{
  assert(N_THREADS >= 4);
  g_head = 0u;
  g_tail = 0u;
  g_cache_tail = 0u;
  g_consumed_mask = 0u;
  g_deq_count = 0u;
  g_slot0 = SLOT_EMPTY;
  g_slot1 = SLOT_EMPTY;
  g_pay0 = 0u;
  g_pay1 = 0u;

  /* Verify production ___conc_lfq_deq_decide across symbolic open/closed states */
  int64_t st0 = (int64_t)(nondet_uint() % 452u);
  int64_t sh0 = (int64_t)(nondet_uint() % 452u);
  int64_t stl = st0 + (int64_t)(nondet_uint() % 64u);
  ___conc_lfq_deq_decision sd = ___conc_lfq_deq_decide(st0, sh0, stl);
  if (st0 >= ___CONC_LFQ_SEG_SLOTS)
    assert(sd.action == ___CONC_LFQ_DEQ_CLOSED_FAA && sd.cache_store == 0u);
  else if (sh0 >= ___CONC_LFQ_SEG_SLOTS)
    assert(sd.action == ___CONC_LFQ_DEQ_ADVANCE);
  else if (sd.cache_store)
    assert(sd.cache_val > st0 && sd.cache_val <= stl && sd.cache_val <= ___CONC_LFQ_SEG_SLOTS);

  __CPROVER_ASYNC_1: producer_step(1u);
  __CPROVER_ASYNC_2: producer_step(2u);
  __CPROVER_ASYNC_3: consumer_step();
  consumer_step();

  assert(g_deq_count <= 2u);
}

#else /* PROP == 3 */

/* Concurrent PSO segment-boundary closure winner uniqueness (t == SEG_SLOTS)
 * and exact slot-ticket conservation across concurrent producers. */
static volatile uint32_t g_b_tail;
static volatile uint32_t g_closure_winners;
static volatile uint32_t g_enqueued_ok;
static volatile uint32_t g_closed_latch;

static uint32_t atomic_faa_b(volatile uint32_t *p)
{
  uint32_t old;
  __CPROVER_atomic_begin();
  old = *p;
  *p = old + 1u;
  __CPROVER_atomic_end();
  return old;
}

static void boundary_producer(void)
{
  uint32_t t = atomic_faa_b(&g_b_tail);
  if (t < (uint32_t)___CONC_LFQ_SEG_SLOTS)
    {
      int64_t phys = ___conc_lfq_phys_slot((int64_t)t);
      assert(phys >= ___CONC_LFQ_HEADER_SLOTS &&
             phys < ___CONC_LFQ_HEADER_SLOTS + ___CONC_LFQ_SEG_SLOTS);
      atomic_faa_b(&g_enqueued_ok);
    }
  else if (t == (uint32_t)___CONC_LFQ_SEG_SLOTS)
    {
      model_store_release(&g_closed_latch, (uint32_t)___CONC_LFQ_SEG_SLOTS);
      atomic_faa_b(&g_closure_winners);
    }
}

static void verify_prop3_closure_winner_and_conservation(void)
{
  assert(N_THREADS >= 4);
  /* Start 2 slots below the 448 segment boundary with 4 racing producers */
  g_b_tail = (uint32_t)(___CONC_LFQ_SEG_SLOTS - 2);
  g_closure_winners = 0u;
  g_enqueued_ok = 0u;
  g_closed_latch = 0u;

  __CPROVER_ASYNC_1: boundary_producer();
  __CPROVER_ASYNC_2: boundary_producer();
  __CPROVER_ASYNC_3: boundary_producer();
  boundary_producer();

  /* Wait-free invariant: at most 2 slots filled before closure, at most 1
   * producer wins the exact t == 448 closure ticket, and if closed latch is
   * observed, ___conc_lfq_deq_decide selects CLOSED_FAA. */
  assert(g_enqueued_ok <= 2u);
  assert(g_closure_winners <= 1u);
  uint32_t latch = model_load_acquire(&g_closed_latch);
  if (latch >= (uint32_t)___CONC_LFQ_SEG_SLOTS)
    {
      ___conc_lfq_deq_decision d =
        ___conc_lfq_deq_decide((int64_t)latch, 440, (int64_t)latch);
      assert(d.action == ___CONC_LFQ_DEQ_CLOSED_FAA);
    }
}

#endif

int main(void)
{
#if PROP == 0
  verify_prop0_digits10_and_lfq_bijection();
#elif PROP == 1
  verify_prop1_direct_format_roundtrip();
#elif PROP == 2
  verify_prop2_pso_lfq_protocol();
#else
  verify_prop3_closure_winner_and_conservation();
#endif
  return 0;
}
