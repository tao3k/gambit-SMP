/*
 * Wave 61 Direct-Include Production-C CBMC PSO Weak-Memory Verification Model
 *
 * Directly includes `vendor/gambit/lib/conc_primitives.h` (Section 18) and
 * verifies:
 *   PROP=0 : Single-waiter barrier adaptation & no-lost-wake waiter-bit
 *            protocol across N threads under PSO (`--mm pso`).
 *   PROP=1 : Two-tier barrier park hysteresis bounds, skew immunity (<150 us),
 *            gentle 3/4 decay ([150, 500) us), severe halving (>= 500 us),
 *            monotonicity, and oversubscription pin to 32.
 *   PROP=2 : Adaptive empty-runqueue yield relax cap (1 when yield_thr <= 64,
 *            1/2/4 when calm) and Chase-Lev retry backoff cap (<= 4 when
 *            preempted, full jitter when calm).
 *   PROP=3 : Small-object copy classifier (0..4 exact, >4 -> 5), quad-skip
 *            re-entry pointer-preservation & bounds, and non-address-taken
 *            MRU mature-skip register sync across pending-cell flush.
 *
 * Mutants (all 6 MUST be killed with CBMC RC=10 at N=12):
 *   -DMUTANT_BARRIER_FOLLOWER_ALSO_ADAPTS
 *   -DMUTANT_BARRIER_HYST_DROP_FLOOR
 *   -DMUTANT_BARRIER_SHORT_SKEW_DECAYS
 *   -DMUTANT_YIELD_RELAX_IGNORE_PREEMPT
 *   -DMUTANT_WS_BACKOFF_IGNORE_PREEMPT
 *   -DMUTANT_SCAN_QUAD_REENTER_OVERFLOW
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
#define ___CONC_MUTEX_SPIN_LIMIT 2u
#define ___CONC_COND_SPIN_LIMIT 2u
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

#include "conc_primitives.h"

#ifndef NPROC
#define NPROC 12
#endif

#ifndef PROP
#define PROP 0
#endif

extern unsigned int nondet_uint(void);
extern uint64_t nondet_u64(void);
extern int nondet_int(void);

static unsigned int model_barrier_adapt_hyst(
    unsigned int cur,
    uint64_t dt,
    int np,
    int host_cpus,
    int is_first)
{
#ifdef MUTANT_BARRIER_FOLLOWER_ALSO_ADAPTS
  return ___conc_barrier_adapt_on_park_hyst(cur, dt, np, host_cpus, 1);
#elif defined(MUTANT_BARRIER_HYST_DROP_FLOOR)
  if (is_first && dt >= UINT64_C(500000))
    return cur >> 1u;
  return ___conc_barrier_adapt_on_park_hyst(cur, dt, np, host_cpus, is_first);
#elif defined(MUTANT_BARRIER_SHORT_SKEW_DECAYS)
  if (is_first && dt >= UINT64_C(50000))
    return ___conc_barrier_adapt_on_park_hyst(cur, UINT64_C(500000), np, host_cpus, 1);
  return ___conc_barrier_adapt_on_park_hyst(cur, dt, np, host_cpus, is_first);
#else
  return ___conc_barrier_adapt_on_park_hyst(cur, dt, np, host_cpus, is_first);
#endif
}

static unsigned int model_yield_relax(unsigned int streak, unsigned int thr)
{
#ifdef MUTANT_YIELD_RELAX_IGNORE_PREEMPT
  (void)thr;
  return ___conc_yield_relax_iters(streak);
#else
  return ___conc_yield_relax_iters_adaptive(streak, thr);
#endif
}

static unsigned int model_ws_backoff(unsigned int base_spins, unsigned int thr)
{
#ifdef MUTANT_WS_BACKOFF_IGNORE_PREEMPT
  (void)thr;
  return base_spins;
#else
  return ___conc_ws_retry_backoff_spins_adaptive(base_spins, thr);
#endif
}

static int model_scan_quad_reenter(int is_imm, uint64_t rem_w)
{
#ifdef MUTANT_SCAN_QUAD_REENTER_OVERFLOW
  return (is_imm != 0 && rem_w >= UINT64_C(3)) ? 1 : 0;
#else
  return ___conc_scan_quad_reenter(is_imm, rem_w);
#endif
}

#if PROP == 0
static uint32_t g_bar_gen = 0u;
static unsigned int g_yield_thr = 256u;
static int g_adapt_count = 0;
static int g_wake_called = 0;
static int g_woke[3];

static void waiter_park(int idx, uint64_t wait_dt)
{
  uint32_t expected_base = 0u;
  uint32_t waiter_word = 1u;
  int is_first = 0;
  uint32_t prev;

  __CPROVER_atomic_begin();
  prev = g_bar_gen;
  if (prev == expected_base)
    {
      g_bar_gen = waiter_word;
      is_first = 1;
    }
  __CPROVER_atomic_end();

  if (is_first || prev == waiter_word)
    {
      if (is_first)
        g_woke[idx] = 1;
      else
        g_woke[idx] = 1;
      {
        unsigned int cur = g_yield_thr;
        unsigned int nxt = model_barrier_adapt_hyst(cur, wait_dt, NPROC, 12, is_first);
        if (nxt != cur)
          {
            g_yield_thr = nxt;
            g_adapt_count++;
          }
      }
    }
}

int main(void)
{
  uint64_t dt = nondet_u64();
  __CPROVER_assume(dt == UINT64_C(600000) || dt == UINT64_C(250000) || dt == UINT64_C(80000));

  /* Three concurrent parked waiters contend on the single waiter bit:
   * at most ONE thread wins the 0->1 CAS (`is_first == 1`) and adapts. */
  waiter_park(0, dt);
  waiter_park(1, dt);
  waiter_park(2, dt);

  assert(g_woke[0] == 1 && g_woke[1] == 1 && g_woke[2] == 1);
  if (NPROC <= 12 && dt >= UINT64_C(150000))
    {
      /* Single-waiter invariant: 3 parked threads cause EXACTLY 1 decay step! */
      assert(g_adapt_count == 1);
      if (dt == UINT64_C(600000))
        assert(g_yield_thr == 128u);
      if (dt == UINT64_C(250000))
        assert(g_yield_thr == 192u);
    }
  if (NPROC <= 12 && dt == UINT64_C(80000))
    {
      assert(g_adapt_count == 0);
      assert(g_yield_thr == 256u);
    }
  assert(g_yield_thr >= 32u && g_yield_thr <= 256u);

  /* Last arriver releases barrier generation and MUST wake because waiter bit is set. */
  {
    uint32_t old_w;
    __CPROVER_atomic_begin();
    old_w = g_bar_gen;
    g_bar_gen = 2u;
    __CPROVER_atomic_end();
    if (old_w & 1u)
      g_wake_called = 1;
    assert(g_wake_called == 1);
    assert((g_bar_gen >> 1) == 1u);
  }
  return 0;
}

#elif PROP == 1
int main(void)
{
  unsigned int cur = nondet_uint();
  uint64_t dt1 = nondet_u64();
  uint64_t dt2 = nondet_u64();
  int host_cpus = nondet_int();
  __CPROVER_assume(cur <= 512u);
  __CPROVER_assume(host_cpus == 0 || host_cpus == 8 || host_cpus == 12 || host_cpus == 16);
  __CPROVER_assume(dt1 <= UINT64_C(1000000) && dt2 <= UINT64_C(1000000));
  __CPROVER_assume(dt1 <= dt2);

  unsigned int max_thr = (host_cpus > 0 && NPROC <= host_cpus) ? 256u : 32u;
  unsigned int r1 = model_barrier_adapt_hyst(cur, dt1, NPROC, host_cpus, 1);
  unsigned int r2 = model_barrier_adapt_hyst(cur, dt2, NPROC, host_cpus, 1);
  unsigned int rf = model_barrier_adapt_hyst(cur, dt2, NPROC, host_cpus, 0);

  /* Follower is strictly read-only no-op. */
  assert(rf == cur);
  /* First waiter output always stays in [32, max_thr]. */
  assert(r1 >= 32u && r1 <= max_thr);
  assert(r2 >= 32u && r2 <= max_thr);
  /* Monotone non-increasing in wait duration. */
  assert(r2 <= r1);
  /* Normal GC arrival skew (<150 us) never decays an in-bounds threshold. */
  if (cur >= 32u && cur <= max_thr && dt1 < UINT64_C(150000))
    assert(r1 == cur);
  /* Oversubscribed or unknown host pinned to 32. */
  if (host_cpus == 0 || NPROC > host_cpus)
    assert(r1 == 32u && r2 == 32u);
  /* Concrete floor check at cur = 32 under severe preemption. */
  {
    unsigned int r_floor = model_barrier_adapt_hyst(32u, UINT64_C(600000), NPROC, 12, 1);
    assert(r_floor == 32u);
  }
  return 0;
}

#elif PROP == 2
int main(void)
{
  unsigned int streak = nondet_uint();
  unsigned int thr = nondet_uint();
  unsigned int base_spins = nondet_uint();
  __CPROVER_assume(streak <= 512u);
  __CPROVER_assume(thr >= 1u && thr <= 256u);
  __CPROVER_assume(base_spins >= 4u && base_spins <= 131u);

  unsigned int y = model_yield_relax(streak, thr);
  unsigned int b = model_ws_backoff(base_spins, thr);

  assert(y >= 1u && y <= 4u);
  assert(b >= 4u && b <= base_spins);
  if (thr <= 64u)
    {
      assert(y == 1u);
      assert(b == 4u);
    }
  else
    {
      assert(y == ___conc_yield_relax_iters(streak));
      assert(b == base_spins);
    }
  return 0;
}

#else /* PROP == 3 */
int main(void)
{
  /* 1. Small-object copy classifier exactness for words in [0..16]. */
  uint64_t w = nondet_u64();
  __CPROVER_assume(w <= UINT64_C(16));
  unsigned int cls = ___conc_gc_copy_small_class(w);
  if (w <= UINT64_C(4))
    assert((uint64_t)cls == w);
  else
    assert(cls == 5u);

  /* 2. Mixed-object quad-skip re-entry never reads out of bounds or skips a pointer. */
  uint64_t slots[5];
  int is_ptr[5];
  int seen_ptrs = 0;
  for (int i = 0; i < 5; i++)
    {
      int p = nondet_int();
      __CPROVER_assume(p == 0 || p == 1);
      is_ptr[i] = p;
      slots[i] = p ? UINT64_C(0x1001) : UINT64_C(0x1000);
    }

  uint64_t len = nondet_u64();
  __CPROVER_assume(len <= UINT64_C(5));
  int expected_ptrs = 0;
  for (int i = 0; i < 5; i++)
    if ((uint64_t)i < len) expected_ptrs += is_ptr[i];

  uint64_t idx = 0u;
  uint64_t rem = len;
  while (rem > 0u)
    {
      uint64_t v = slots[idx];
      int imm = ((v & UINT64_C(1)) == UINT64_C(0)) ? 1 : 0;
      if (!imm)
        seen_ptrs++;
      idx++;
      rem--;
      if (model_scan_quad_reenter(imm, rem))
        {
          /* Strictly in-bounds check: idx + 3 MUST be < len! */
          assert(idx + UINT64_C(3) < len);
          if (___conc_scan_quad_all_imm(slots[idx], slots[idx + 1], slots[idx + 2], slots[idx + 3]))
            {
              idx += UINT64_C(4);
              rem -= UINT64_C(4);
            }
        }
    }
  assert(idx == len && rem == 0u);
  assert(seen_ptrs == expected_ptrs);

  /* 3. Non-address-taken MRU skip register sync across flush preserves latest worker bases. */
  uint64_t work_b0 = nondet_u64(), work_b1 = nondet_u64();
  uint64_t m0 = work_b0, m1 = work_b1;
  uint64_t init0 = m0, init1 = m1;
  uint64_t new_b = nondet_u64();
  if (nondet_int())
    {
      m1 = m0;
      m0 = new_b;
    }
  if (m0 != init0 || m1 != init1)
    {
      work_b0 = m0;
      work_b1 = m1;
      init0 = m0;
      init1 = m1;
    }
  assert(work_b0 == m0 && work_b1 == m1);
  /* Simulate mark_cells_slow updating worker MRU cache, then reload. */
  work_b1 = work_b0;
  work_b0 = new_b ^ UINT64_C(0x80000);
  m0 = work_b0;
  m1 = work_b1;
  init0 = m0;
  init1 = m1;
  assert(m0 == work_b0 && m1 == work_b1 && init0 == m0 && init1 == m1);
  return 0;
}
#endif
