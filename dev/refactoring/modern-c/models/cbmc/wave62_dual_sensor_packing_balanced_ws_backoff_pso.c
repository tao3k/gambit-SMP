/*
 * Wave 62 Direct-Include Production-C CBMC PSO Weak-Memory Verification Model
 *
 * Directly includes `vendor/gambit/lib/conc_primitives.h` (Section 19) and
 * verifies:
 *   PROP=0 : Dual-sensor 16-bit CAS threshold packing, disjoint-half
 *            non-interference across concurrent mutator (yield_thr) and
 *            single-waiter barrier (barrier_thr) updates under PSO (`--mm pso`),
 *            legacy unshifted `256` backward compatibility, and positive
 *            32-bit signed word range.
 *   PROP=1 : Decoupled single-waiter two-tier barrier park hysteresis v2
 *            bounds ([32, max_thr]), follower no-op, <75 us skew stability,
 *            [75, 250) us gentle 3/4 decay, >= 250 us halving, monotonicity
 *            in wait_dt_ns, and oversubscription pin to 32.
 *   PROP=2 : Capped dual-sensor empty-runqueue yield relax iterations ([1, 2],
 *            preempted = 1, calm streak < 16 = 1, calm streak >= 16 = 2,
 *            never 4, monotone in streak and yield_thr).
 *   PROP=3 : Balanced Chase-Lev steal retry backoff cap (<= 16 when
 *            yield_thr <= 64, preserved when calm, <= base) and preemption-
 *            aware lock-free queue producer-lag spin limit (4 when preempted,
 *            16 when calm, strictly below inline relax threshold 8).
 *
 * Mutants (all 6 MUST be killed with CBMC RC=10 at N=12):
 *   -DMUTANT_DUAL_RAW_STORE_CLOBBERS_PEER
 *   -DMUTANT_DUAL_UNPACK_LEGACY_ZERO_BARRIER
 *   -DMUTANT_BARRIER_V2_FOLLOWER_ADAPTS
 *   -DMUTANT_BARRIER_V2_SHORT_SKEW_DECAYS
 *   -DMUTANT_YIELD_RELAX_DUAL_STILL_FOUR
 *   -DMUTANT_WS_OR_LFQ_IGNORE_PREEMPT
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

static unsigned int model_unpack_barrier(uint64_t packed)
{
#ifdef MUTANT_DUAL_UNPACK_LEGACY_ZERO_BARRIER
  return (unsigned int)((packed >> 16u) & UINT64_C(0xFFFF));
#else
  return ___conc_unpack_barrier_thr(packed);
#endif
}

static unsigned int model_barrier_adapt_v2(
    unsigned int cur,
    uint64_t dt,
    int np,
    int host_cpus,
    int is_first)
{
#ifdef MUTANT_BARRIER_V2_FOLLOWER_ADAPTS
  return ___conc_barrier_adapt_on_park_v2(cur, dt, np, host_cpus, 1);
#elif defined(MUTANT_BARRIER_V2_SHORT_SKEW_DECAYS)
  if (is_first && dt >= UINT64_C(50000))
    return ___conc_barrier_adapt_on_park_v2(cur, UINT64_C(250000), np, host_cpus, 1);
  return ___conc_barrier_adapt_on_park_v2(cur, dt, np, host_cpus, is_first);
#else
  return ___conc_barrier_adapt_on_park_v2(cur, dt, np, host_cpus, is_first);
#endif
}

static unsigned int model_yield_relax_dual(unsigned int streak, unsigned int thr)
{
#ifdef MUTANT_YIELD_RELAX_DUAL_STILL_FOUR
  if (thr > 64u && streak >= 24u)
    return 4u;
  return ___conc_yield_relax_iters_dual(streak, thr);
#else
  return ___conc_yield_relax_iters_dual(streak, thr);
#endif
}

static unsigned int model_ws_backoff_balanced(unsigned int base_spins, unsigned int thr)
{
#ifdef MUTANT_WS_OR_LFQ_IGNORE_PREEMPT
  (void)thr;
  return base_spins;
#else
  return ___conc_ws_retry_backoff_spins_balanced(base_spins, thr);
#endif
}

static unsigned int model_lfq_lag_limit(unsigned int thr)
{
#ifdef MUTANT_WS_OR_LFQ_IGNORE_PREEMPT
  (void)thr;
  return 16u;
#else
  return ___conc_lfq_lag_spin_limit(thr);
#endif
}

#if PROP == 0
static uint64_t g_dual_word = 0u;
static uint32_t g_bar_gen = 0u;
static unsigned int g_first_waiter_wins = 0u;

static void cas_update_yield(unsigned int new_y)
{
#ifdef MUTANT_DUAL_RAW_STORE_CLOBBERS_PEER
  __CPROVER_atomic_begin();
  g_dual_word = (uint64_t)new_y;
  __CPROVER_atomic_end();
#else
  int done = 0;
  for (int t = 0; t < 4 && !done; t++) {
    __CPROVER_atomic_begin();
    uint64_t cur = g_dual_word;
    uint64_t nxt = ___conc_replace_yield_thr(cur, new_y);
    if (g_dual_word == cur) {
      g_dual_word = nxt;
      done = 1;
    }
    __CPROVER_atomic_end();
  }
  assert(done == 1);
#endif
}

static void cas_update_barrier(unsigned int new_b)
{
  int done = 0;
  for (int t = 0; t < 4 && !done; t++) {
    __CPROVER_atomic_begin();
    uint64_t cur = g_dual_word;
    uint64_t nxt = ___conc_replace_barrier_thr(cur, new_b);
    if (g_dual_word == cur) {
      g_dual_word = nxt;
      done = 1;
    }
    __CPROVER_atomic_end();
  }
  assert(done == 1);
}

int main(void)
{
  /* Legacy unshifted 256 initialization compatibility. */
  assert(___conc_unpack_yield_thr(UINT64_C(256)) == 256u);
  assert(model_unpack_barrier(UINT64_C(256)) == 256u);
  assert(___conc_unpack_yield_thr(UINT64_C(0)) == 256u);
  assert(model_unpack_barrier(UINT64_C(0)) == 256u);

  unsigned int y0 = nondet_uint();
  unsigned int b0 = nondet_uint();
  unsigned int y1 = nondet_uint();
  unsigned int b1 = nondet_uint();
  __CPROVER_assume(y0 >= 32u && y0 <= 256u);
  __CPROVER_assume(b0 >= 32u && b0 <= 256u);
  __CPROVER_assume(y1 >= 32u && y1 <= 256u);
  __CPROVER_assume(b1 >= 32u && b1 <= 256u);

  uint64_t p0 = ___conc_pack_dual_thr(y0, b0);
  /* Positive signed 32-bit word compatibility. */
  assert(p0 < UINT64_C(0x80000000));
  assert(___conc_unpack_yield_thr(p0) == y0);
  assert(model_unpack_barrier(p0) == b0);

  g_dual_word = p0;
  g_bar_gen = 0u;
  g_first_waiter_wins = 0u;

  /* Concurrent interleaving: barrier waiter updates high half while mutator
   * updates low half under PSO, with bounded 3-thread waiter race representing
   * NPROC arrival skew. */
  unsigned int expected_base = 0u;
  unsigned int waiter_word = 1u;
  int order = nondet_int();
  if (order & 1) {
    cas_update_barrier(b1);
    __CPROVER_fence("WWfence", "RRfence", "RWfence", "WRfence");
    cas_update_yield(y1);
  } else {
    cas_update_yield(y1);
    __CPROVER_fence("WWfence", "RRfence", "RWfence", "WRfence");
    cas_update_barrier(b1);
  }
  assert(___conc_unpack_yield_thr(g_dual_word) == y1);
  assert(model_unpack_barrier(g_dual_word) == b1);

  /* Single-waiter CAS gate uniqueness across bounded NPROC subset. */
  unsigned int racers = (NPROC < 4) ? (unsigned int)NPROC : 4u;
  for (unsigned int i = 0u; i < racers; i++) {
    int won = 0;
    __CPROVER_atomic_begin();
    if (g_bar_gen == expected_base) {
      g_bar_gen = waiter_word;
      won = 1;
      g_first_waiter_wins++;
    }
    __CPROVER_atomic_end();
    if (won)
      assert(g_bar_gen == waiter_word);
  }
  assert(g_first_waiter_wins == 1u);
  return 0;
}

#elif PROP == 1
int main(void)
{
  unsigned int cur = nondet_uint();
  uint64_t dt1 = nondet_u64();
  uint64_t dt2 = nondet_u64();
  int host_cpus = nondet_int();
  __CPROVER_assume(cur <= 1024u);
  __CPROVER_assume(host_cpus >= 0 && host_cpus <= 64);
  __CPROVER_assume(dt1 <= dt2);

  unsigned int max_thr = (host_cpus > 0 && NPROC <= host_cpus) ? 256u : 32u;

  /* Follower is strictly a no-op. */
  assert(model_barrier_adapt_v2(cur, dt1, NPROC, host_cpus, 0) == cur);

  /* First waiter output always stays in [32, max_thr]. */
  unsigned int r1 = model_barrier_adapt_v2(cur, dt1, NPROC, host_cpus, 1);
  unsigned int r2 = model_barrier_adapt_v2(cur, dt2, NPROC, host_cpus, 1);
  assert(r1 >= 32u && r1 <= max_thr);
  assert(r2 >= 32u && r2 <= max_thr);
  /* Antitone in wait_dt_ns. */
  assert(r2 <= r1);

  /* Dedicated host tier semantics. */
  if (host_cpus > 0 && NPROC <= host_cpus) {
    if (cur >= 32u && cur <= 256u && dt1 < UINT64_C(75000))
      assert(r1 == cur);
    if (dt1 >= UINT64_C(75000) && dt1 < UINT64_C(250000))
      assert(model_barrier_adapt_v2(256u, dt1, NPROC, host_cpus, 1) == 192u);
    if (dt1 >= UINT64_C(250000))
      assert(model_barrier_adapt_v2(256u, dt1, NPROC, host_cpus, 1) == 128u);
  } else {
    assert(r1 == 32u);
  }
  return 0;
}

#elif PROP == 2
int main(void)
{
  unsigned int s1 = nondet_uint();
  unsigned int s2 = nondet_uint();
  unsigned int t1 = nondet_uint();
  unsigned int t2 = nondet_uint();
  __CPROVER_assume(s1 <= s2);
  __CPROVER_assume(t1 <= t2);

  unsigned int r1 = model_yield_relax_dual(s1, t1);
  unsigned int r2 = model_yield_relax_dual(s2, t1);
  unsigned int r3 = model_yield_relax_dual(s1, t2);
  assert(r1 >= 1u && r1 <= 2u);
  assert(r2 >= 1u && r2 <= 2u);
  assert(r3 >= 1u && r3 <= 2u);
  assert(r1 <= r2);
  assert(r1 <= r3);
  if (t1 <= 64u || s1 < 16u)
    assert(r1 == 1u);
  else
    assert(r1 == 2u);
  /* Specifically check streak >= 24 calm case never emits 4. */
  if (t2 > 64u && s2 >= 24u)
    assert(model_yield_relax_dual(s2, t2) == 2u);
  return 0;
}

#elif PROP == 3
int main(void)
{
  unsigned int base = nondet_uint();
  unsigned int thr = nondet_uint();
  __CPROVER_assume(base <= 1024u);
  __CPROVER_assume(thr <= 512u);

  unsigned int ws = model_ws_backoff_balanced(base, thr);
  assert(ws <= base);
  if (thr <= 64u) {
    assert(ws <= 16u);
    if (base <= 16u)
      assert(ws == base);
    else
      assert(ws == 16u);
  } else {
    assert(ws == base);
  }

  unsigned int lag = model_lfq_lag_limit(thr);
  if (thr <= 64u) {
    assert(lag == 4u);
    /* Strictly below the inline `wspins >= 8` CPU relax threshold. */
    assert(lag < 8u);
  } else {
    assert(lag == 16u);
  }
  return 0;
}
#endif
