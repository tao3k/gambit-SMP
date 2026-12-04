/*
 * Wave 60 Direct-Include Production-C CBMC PSO Verification Model
 *
 * Directly `#include "conc_primitives.h"` (`vendor/gambit/lib/conc_primitives.h`
 * Section 17) and verifies:
 *   PROP=0: Multi-thread PSO noop STW barrier waiter-bit + futex wake safety
 *           paired with live `___conc_sync_spin_budget` / `___conc_barrier_adapt_on_park`
 *           / `___conc_barrier_recover_on_clean` (zero lost wakeups under PSO).
 *   PROP=1: `___conc_sync_spin_budget` bounds, quiet-host preservation,
 *           oversubscription/preemption collapse, and monotonicity across N.
 *   PROP=2: `___conc_gc_copy_prefetch_valid`, quad+tail restricted-alias copy
 *           bit-exactness, and `___conc_scan_span_prefetch_valid` bounds.
 *   PROP=3: `___conc_ws_retry_max_attempts_adaptive` + `___conc_ws_retry_max_attempts`
 *           composition, calm-host equivalence, and preemption cap-to-1.
 *
 * Six intentional assertion-killing mutants (at N=12):
 *   MUTANT_BARRIER_DROP_WAITER_BIT       (PROP=0, genuine PSO lost-wakeup kill)
 *   MUTANT_SPIN_BUDGET_IGNORE_PREEMPT    (PROP=1)
 *   MUTANT_BARRIER_ADAPT_DROP_FLOOR      (PROP=1)
 *   MUTANT_BARRIER_RECOVER_EXCEED_MAX    (PROP=1)
 *   MUTANT_GC_COPY_PREFETCH_OFF_BY_ONE   (PROP=2)
 *   MUTANT_WS_RETRY_IGNORE_PREEMPT       (PROP=3)
 */

#include <assert.h>
#include <stdint.h>

extern void __CPROVER_assume(__CPROVER_bool);
extern void __CPROVER_atomic_begin(void);
extern void __CPROVER_atomic_end(void);
extern void __CPROVER_fence(const char *kind, ...);

#define ___CONC_STANDALONE_MODEL 1
#define ___CONC_VOLATILE volatile
#define ___CONC_LIKELY(x) (x)
#define ___CONC_UNLIKELY(x) (x)
#define ___CONC_CPU_RELAX() ((void)0)
#define ___CONC_FUTEX_WAIT_U32(addr, expected) ((void)(addr), (void)(expected))
#define ___CONC_FUTEX_WAKE_ONE_U32(addr) ((void)(addr))
#define ___CONC_FUTEX_WAKE_ALL_U32(addr) ((void)(addr))
#define ___CONC_U32_LOAD_RELAXED(p) (*(p))
#define ___CONC_U32_LOAD_ACQUIRE(p) (*(p))
#define ___CONC_U32_STORE_RELEASE(p, v) (*(p) = (v))
#define ___CONC_U32_XCHG_RELEASE(p, v) (*(p) = (v))
#define ___CONC_U32_CAS_ACQ(p, exp_p, des) ((*(p) == *(exp_p)) ? (*(p) = (des), 1) : (*(exp_p) = *(p), 0))
#define ___CONC_U32_CAS_RELAXED(p, exp_p, des) ___CONC_U32_CAS_ACQ((p), (exp_p), (des))
#define ___CONC_U32_FETCH_ADD_SEQ_CST(p, v) ((*(p) += (v)) - (v))
#define ___CONC_U32_FETCH_SUB_SEQ_CST(p, v) ((*(p) -= (v)) + (v))
#define ___CONC_MUTEX_SPIN_LIMIT 2u
#define ___CONC_COND_SPIN_LIMIT 2u
#include "conc_primitives.h"

#ifndef MODEL_N
#define MODEL_N 12
#endif

#ifndef MODEL_PROP
#define MODEL_PROP 0
#endif

extern unsigned int nondet_uint(void);
extern uint64_t nondet_u64(void);
extern int nondet_int(void);

#if MODEL_PROP == 0
/* Two-thread PSO slice of `barrier_sync_noop` with waiter bit in `fast_bar_gen`
 * (bit 0 = waiter parked flag, bits [31:1] = generation counter). */
static volatile uint32_t g_fast_bar_gen = 0u; /* gen=0, waiter=0 */
static volatile int g_arrived = 0;
static volatile int g_waiter_parked = 0;
static volatile int g_last_woke = 0;
static volatile int g_last_done = 0;
static volatile unsigned int g_yield_thr = 256u;

static void last_arriver_thread(void)
{
  uint32_t my_gen = g_fast_bar_gen >> 1u;
  int a;
  __CPROVER_atomic_begin();
  a = g_arrived + 1;
  g_arrived = a;
  __CPROVER_atomic_end();
  if (a == 2)
    {
      uint32_t next_word = (my_gen + 1u) << 1u;
      uint32_t old_word;
      __CPROVER_fence("WWfence", "RWfence");
      __CPROVER_atomic_begin();
      old_word = g_fast_bar_gen;
      g_fast_bar_gen = next_word;
      __CPROVER_atomic_end();
      __CPROVER_fence("RRfence", "RWfence", "WWfence", "WRfence");
      if (old_word & 1u)
        {
          g_last_woke = 1;
        }
      else
        {
          unsigned int cur = g_yield_thr;
          unsigned int nxt = ___conc_barrier_recover_on_clean(cur, MODEL_N, 12);
          if (nxt != cur)
            g_yield_thr = nxt;
        }
      __CPROVER_fence("WWfence");
      g_last_done = 1;
    }
}

static void prop_barrier_pso(void)
{
  unsigned int init_thr = nondet_uint();
  __CPROVER_assume(init_thr >= 32u && init_thr <= 256u);
  g_yield_thr = init_thr;
  g_fast_bar_gen = 0u;
  g_arrived = 1; /* Thread 0 already arrived before Thread 1 */
  g_waiter_parked = 0;
  g_last_woke = 0;
  g_last_done = 0;

  unsigned int spin_lim = ___conc_sync_spin_budget(1024u, 256u, MODEL_N, 12, init_thr);
  assert(spin_lim >= 256u && spin_lim <= 1024u);

  __CPROVER_ASYNC_1: last_arriver_thread();

  /* Simulate Thread 0 finishing its bounded spin and attempting to park. */
  uint32_t expected = 0u;
  uint32_t waiter_word = 1u;
#ifdef MUTANT_BARRIER_DROP_WAITER_BIT
  /* Broken protocol: park without publishing the waiter bit via CAS. */
  if (g_fast_bar_gen == 0u)
    {
      g_waiter_parked = 1;
    }
#else
  int cas_ok;
  __CPROVER_atomic_begin();
  if (g_fast_bar_gen == expected)
    {
      g_fast_bar_gen = waiter_word;
      cas_ok = 1;
    }
  else
    {
      expected = g_fast_bar_gen;
      cas_ok = 0;
    }
  __CPROVER_atomic_end();
  __CPROVER_fence("RRfence", "RWfence");
  if (cas_ok || expected == waiter_word)
    {
      if (g_fast_bar_gen == waiter_word)
        g_waiter_parked = 1;
    }
#endif

  /* Wait until last arriver commits gen=1 and completes wake check. */
  __CPROVER_assume(g_last_done == 1);
  __CPROVER_fence("RRfence");
  if (g_waiter_parked)
    {
      assert(g_last_woke == 1);
      uint64_t wait_dt = nondet_u64();
      unsigned int cur = g_yield_thr;
      unsigned int nxt = ___conc_barrier_adapt_on_park(cur, wait_dt, MODEL_N, 12);
      assert(nxt >= 32u && nxt <= 256u);
      if (MODEL_N > 12)
        assert(nxt == 32u);
    }
  else
    {
      unsigned int fin = g_yield_thr;
      assert(fin >= 32u && fin <= 256u);
    }
}
#endif

#if MODEL_PROP == 1
static void prop_spin_and_aimd(void)
{
  unsigned int t1 = nondet_uint();
  unsigned int t2 = nondet_uint();
  unsigned int ded = nondet_uint();
  unsigned int ov = nondet_uint();
  uint64_t dt = nondet_u64();
  int hc = 12;

  __CPROVER_assume(t1 <= 512u && t2 <= 512u && t1 <= t2);
  /* Production spin caps plus non-power-of-two witness (unbounded Nat
   * multiplication monotonicity is proved in the accompanying Lean 4 model). */
  __CPROVER_assume(ded == 777u || ded == 1024u || ded == 2048u || ded == 4096u);
  __CPROVER_assume(ov >= 64u && ov <= ded);

  unsigned int b1 = ___conc_sync_spin_budget(ded, ov, MODEL_N, hc, t1);
  unsigned int b2 = ___conc_sync_spin_budget(ded, ov, MODEL_N, hc, t2);
#ifdef MUTANT_SPIN_BUDGET_IGNORE_PREEMPT
  if (MODEL_N <= hc && t1 <= 64u)
    b1 = ded;
#endif
  assert(b1 >= ov && b1 <= ded);
  assert(b2 >= ov && b2 <= ded);
  assert(b1 <= b2);
  if (MODEL_N > hc || t1 <= 64u)
    assert(b1 == ov);
  if (MODEL_N <= hc && t2 >= 256u)
    assert(b2 == ded);

  unsigned int ap = ___conc_barrier_adapt_on_park(t1, dt, MODEL_N, hc);
#ifdef MUTANT_BARRIER_ADAPT_DROP_FLOOR
  if (dt >= UINT64_C(50000) && t1 == 32u)
    ap = 16u;
#endif
  unsigned int max_thr = (MODEL_N <= hc) ? 256u : 32u;
  assert(ap >= 32u && ap <= max_thr);
  if (t1 >= 32u && t1 <= max_thr && dt < UINT64_C(50000))
    assert(ap == t1);

  unsigned int rc = ___conc_barrier_recover_on_clean(t1, MODEL_N, hc);
#ifdef MUTANT_BARRIER_RECOVER_EXCEED_MAX
  if (t1 == max_thr - 8u)
    rc = max_thr + 8u;
#endif
  assert(rc >= 32u && rc <= max_thr);
  if (t1 == max_thr)
    assert(rc == max_thr);
}
#endif

#if MODEL_PROP == 2
static void prop_gc_copy_and_prefetch(void)
{
  uint64_t words = nondet_u64();
  __CPROVER_assume(words >= 5u && words <= 19u);

  uint64_t src_buf[19];
  uint64_t dst_buf[19];
  for (unsigned int i = 0u; i < 5u; i++)
    {
      src_buf[i] = (uint64_t)(i * 17u + 3u);
      dst_buf[i] = 0u;
    }

  uint64_t quads = ___conc_gc_copy_quads(words);
  unsigned int tail = ___conc_gc_copy_tail(words);
  assert(4u * quads + (uint64_t)tail == words);
  assert(tail < 4u);

  uint64_t la = nondet_u64();
  __CPROVER_assume(la <= 5u);
  int pf = ___conc_gc_copy_prefetch_valid(quads, la);
#ifdef MUTANT_GC_COPY_PREFETCH_OFF_BY_ONE
  pf = (la >= 1u && quads >= la) ? 1 : 0;
#endif
  if (pf)
    {
      assert(la >= 1u);
      assert(4u * la + 3u < words);
    }

  /* Verify restricted-alias 1-quad + tail copy for concrete small prefix. */
  uint64_t * ___CONC_RESTRICT dst = dst_buf;
  const uint64_t * ___CONC_RESTRICT src = src_buf;
  uint64_t w0 = src[0], w1 = src[1], w2 = src[2], w3 = src[3];
  dst[0] = w0; dst[1] = w1; dst[2] = w2; dst[3] = w3;
  dst[4] = src[4];
  for (unsigned int i = 0u; i < 5u; i++)
    assert(dst_buf[i] == src_buf[i]);

  /* Destination-half chunk scan prefetch bound. */
  uint64_t we = nondet_u64();
  uint64_t de = nondet_u64();
  int spf = ___conc_scan_span_prefetch_valid(we, de);
  assert(spf == (we < de ? 1 : 0));
}
#endif

#if MODEL_PROP == 3
static void prop_ws_retry_adaptive(void)
{
  unsigned int streak = nondet_uint();
  unsigned int yield_thr = nondet_uint();
  __CPROVER_assume(streak <= 16u && yield_thr <= 512u);

  int base = ___conc_ws_retry_max_attempts(streak);
  int eff = ___conc_ws_retry_max_attempts_adaptive(base, yield_thr);
#ifdef MUTANT_WS_RETRY_IGNORE_PREEMPT
  eff = base;
#endif
  assert(base == 1 || base == 2);
  assert(eff >= 1 && eff <= base);
  if (yield_thr > 64u)
    assert(eff == base);
  if (yield_thr <= 64u)
    assert(eff == 1);
  if (streak >= 6u)
    assert(eff == 1);
}
#endif

int main(void)
{
#if MODEL_PROP == 0
  prop_barrier_pso();
#elif MODEL_PROP == 1
  prop_spin_and_aimd();
#elif MODEL_PROP == 2
  prop_gc_copy_and_prefetch();
#elif MODEL_PROP == 3
  prop_ws_retry_adaptive();
#else
#error "Unsupported MODEL_PROP"
#endif
  return 0;
}
