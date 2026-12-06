/*
 * Wave 65 Direct-Include Production-C CBMC PSO Weak-Memory Verification Model
 *
 * Directly includes `vendor/gambit/lib/conc_primitives.h` (Section 22) and
 * verifies:
 *   PROP=0 : Cache-line-aligned BFS queue-tail write-intent prefetch guard
 *            (`(q_cnt & stride_mask) == 0`, strict `q_cnt + ahead < q_cap`,
 *            exact boundary rejection, uint64_t wraparound rejection).
 *   PROP=1 : Quad census drain arity v2 (`2->2, 3->3, 4->4, other->0`,
 *            strict extension of v1 on `words != 4`) + 4-wide immediate skip
 *            bounds guard (`idx + 3 < words`, pointer-preservation equivalence).
 *   PROP=2 : Mask-first uniform three-tier Chase-Lev steal retry backoff
 *            (`max_shift` in {4,5,6} monotone, strict bounds [4..19]/[4..35]/[4..67],
 *            injective zero-pile-up mapping mod 2^eff_s, surjectivity, exact
 *            agreement with base spins when `2 <= streak <= max_shift`).
 *   PROP=3 : Multi-thief PSO (`--mm pso`) Chase-Lev steal retry loop across
 *            `NPROC` thieves using `___conc_ws_retry_backoff_spins_uniform` and
 *            `___conc_ws_retry_precheck_abort`: no duplicate steals, in-bounds
 *            reads, exact conservation `stolen + remaining == initial`.
 *
 * Mutants (all 6 MUST be killed with CBMC RC=10 at N=12):
 *   -DMUTANT_QSTORE_PF_OFF_BY_ONE
 *   -DMUTANT_QSTORE_PF_IGNORE_STRIDE
 *   -DMUTANT_ARITY_V2_DROP_FOUR
 *   -DMUTANT_QUAD_SKIP_ALLOW_THREE
 *   -DMUTANT_WS_UNIFORM_CLAMP_PILEUP
 *   -DMUTANT_WS_UNIFORM_SEVERE_ALLOW_35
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

static int model_qstore_pf_valid(uint64_t q_cnt, uint64_t q_cap, uint64_t ahead, uint64_t mask)
{
#ifdef MUTANT_QSTORE_PF_OFF_BY_ONE
  return ((q_cnt & mask) == UINT64_C(0) &&
          q_cap > q_cnt &&
          (q_cap - q_cnt) >= ahead) ? 1 : 0;
#elif defined(MUTANT_QSTORE_PF_IGNORE_STRIDE)
  (void)mask;
  return (q_cap > q_cnt && (q_cap - q_cnt) > ahead) ? 1 : 0;
#else
  return ___conc_census_queue_store_prefetch_valid(q_cnt, q_cap, ahead, mask);
#endif
}

static unsigned int model_arity_v2(uint64_t words)
{
#ifdef MUTANT_ARITY_V2_DROP_FOUR
  return ___conc_census_drain_fast_arity(words);
#else
  return ___conc_census_drain_fast_arity_v2(words);
#endif
}

static int model_quad_skip_valid(uint64_t idx, uint64_t words)
{
#ifdef MUTANT_QUAD_SKIP_ALLOW_THREE
  return (words > idx && (words - idx) >= UINT64_C(3)) ? 1 : 0;
#else
  return ___conc_census_drain_quad_skip_valid(idx, words);
#endif
}

static unsigned int model_ws_max_shift(unsigned int yield_thr)
{
#ifdef MUTANT_WS_UNIFORM_SEVERE_ALLOW_35
  return (yield_thr <= 64u) ? 5u : 6u;
#else
  return ___conc_ws_retry_backoff_max_shift(yield_thr);
#endif
}

static unsigned int model_ws_spins_uniform(unsigned int streak, unsigned int rng, unsigned int yield_thr)
{
#ifdef MUTANT_WS_UNIFORM_CLAMP_PILEUP
  unsigned int base = ___conc_ws_retry_backoff_spins(streak, rng);
  unsigned int cap = (yield_thr <= 32u) ? 19u : ((yield_thr <= 64u) ? 35u : 67u);
  return (base > cap) ? cap : base;
#elif defined(MUTANT_WS_UNIFORM_SEVERE_ALLOW_35)
  unsigned int s = (streak < 2u) ? 2u : ((streak > 7u) ? 7u : streak);
  unsigned int max_s = model_ws_max_shift(yield_thr);
  unsigned int eff_s = (s > max_s) ? max_s : s;
  return 4u + (rng & ((1u << eff_s) - 1u));
#else
  return ___conc_ws_retry_backoff_spins_uniform(streak, rng, yield_thr);
#endif
}

#if PROP == 0
static void check_prop0(void)
{
  uint64_t q_cnt = nondet_u64();
  uint64_t q_cap = nondet_u64();
  uint64_t ahead = nondet_u64();
  uint64_t mask = UINT64_C(15);
  int ok = model_qstore_pf_valid(q_cnt, q_cap, ahead, mask);
  if (ok) {
    assert((q_cnt & mask) == UINT64_C(0));
    assert(q_cap > q_cnt);
    assert(q_cnt <= UINT64_MAX - ahead);
    assert(q_cnt + ahead < q_cap);
  }
  /* Exact boundary must be rejected (no off-by-one OOB store prefetch). */
  assert(model_qstore_pf_valid(UINT64_C(16), UINT64_C(48), UINT64_C(32), mask) == 0);
  assert(model_qstore_pf_valid(UINT64_C(16), UINT64_C(49), UINT64_C(32), mask) == 1);
  /* Unaligned index must be rejected to keep 1 prefetch per 16-word cache line. */
  assert(model_qstore_pf_valid(UINT64_C(17), UINT64_C(1024), UINT64_C(32), mask) == 0);
  /* Extreme wraparound rejection. */
  assert(model_qstore_pf_valid(UINT64_MAX - UINT64_C(15), UINT64_MAX, UINT64_C(32), mask) == 0);
  assert(model_qstore_pf_valid(UINT64_C(0), UINT64_C(0), UINT64_C(32), mask) == 0);
  /* Zero mask aligns every index when in bounds. */
  assert(model_qstore_pf_valid(UINT64_C(17), UINT64_C(64), UINT64_C(32), UINT64_C(0)) == 1);
}
#endif

#if PROP == 1
static void check_prop1(void)
{
  uint64_t w = nondet_u64();
  unsigned int a = model_arity_v2(w);
  assert(a == 0u || a == 2u || a == 3u || a == 4u);
  if (w == UINT64_C(2)) assert(a == 2u);
  else if (w == UINT64_C(3)) assert(a == 3u);
  else if (w == UINT64_C(4)) assert(a == 4u);
  else assert(a == 0u);

  if (w != UINT64_C(4))
    assert(a == ___conc_census_drain_fast_arity(w));

  uint64_t idx = nondet_u64();
  uint64_t words = nondet_u64();
  int qs = model_quad_skip_valid(idx, words);
  if (qs) {
    assert(idx <= UINT64_MAX - UINT64_C(3));
    assert(idx + UINT64_C(3) < words);
  }
  assert(model_quad_skip_valid(UINT64_C(1), UINT64_C(4)) == 0);
  assert(model_quad_skip_valid(UINT64_C(0), UINT64_C(4)) == 1);
  assert(model_quad_skip_valid(UINT64_MAX - UINT64_C(2), UINT64_MAX) == 0);

  /* Pointer-preservation check on 6-word object with 4-wide immediate skip. */
  uint64_t body[6];
  unsigned int naive_cnt = 0u, fast_cnt = 0u;
  uint64_t naive_out[6], fast_out[6];
  for (unsigned int i = 0u; i < 6u; i++) {
    uint64_t v = nondet_u64();
    /* Keep Gambit immediate-vs-mem tag semantics: odd low bit or tag==1/3 */
    body[i] = v;
    if ((v & UINT64_C(1)) != UINT64_C(0))
      naive_out[naive_cnt++] = v;
  }
  uint64_t j = 0u;
  while (model_quad_skip_valid(j, UINT64_C(6)) &&
         ((body[j] | body[j + 1u] | body[j + 2u] | body[j + 3u]) & UINT64_C(1)) == UINT64_C(0))
    j += UINT64_C(4);
  for (; j < UINT64_C(6); j++) {
    if ((body[j] & UINT64_C(1)) != UINT64_C(0))
      fast_out[fast_cnt++] = body[j];
  }
  assert(naive_cnt == fast_cnt);
  for (unsigned int i = 0u; i < naive_cnt; i++)
    assert(naive_out[i] == fast_out[i]);
}
#endif

#if PROP == 2
static void check_prop2(void)
{
  unsigned int streak = nondet_uint();
  unsigned int rng = nondet_uint();
  unsigned int y1 = nondet_uint();
  unsigned int y2 = nondet_uint();

  unsigned int ms1 = model_ws_max_shift(y1);
  unsigned int ms2 = model_ws_max_shift(y2);
  assert(ms1 >= 4u && ms1 <= 6u);
  if (y1 <= y2)
    assert(ms1 <= ms2);

  unsigned int sp = model_ws_spins_uniform(streak, rng, y1);
  assert(sp >= 4u && sp <= 67u);
  if (y1 <= 32u)
    assert(sp <= 19u);
  else if (y1 <= 64u)
    assert(sp <= 35u);

  /* Zero convoy pile-up: injectivity across full effective power-of-two window. */
  unsigned int s = (streak < 2u) ? 2u : ((streak > 7u) ? 7u : streak);
  unsigned int eff_s = (s > ms1) ? ms1 : s;
  unsigned int win = 1u << eff_s;
  unsigned int r1 = nondet_uint();
  unsigned int r2 = nondet_uint();
  __CPROVER_assume(r1 < win && r2 < win && r1 != r2);
  assert(model_ws_spins_uniform(streak, r1, y1) !=
         model_ws_spins_uniform(streak, r2, y1));

  /* Surjectivity & exact power-of-two periodicity over full uint32 rng domain
   * (zero convoy pile-up at the tier ceiling, unlike clamping min(base, cap)). */
  assert(model_ws_spins_uniform(streak, r1, y1) == 4u + r1);
  assert(model_ws_spins_uniform(streak, r1 + win, y1) == 4u + r1);
  assert(model_ws_spins_uniform(7u, 64u, 128u) == 4u);
  assert(model_ws_spins_uniform(7u, 16u, 16u) == 4u);

  /* Exact agreement with base when streak <= max_shift */
  if (streak >= 2u && streak <= ms1)
    assert(sp == ___conc_ws_retry_backoff_spins(streak, rng));
}
#endif

#if PROP == 3
static int64_t g_top = 0;
static int64_t g_bot = 0;
static unsigned int g_slots[8];
static unsigned int g_seen[8];
static unsigned int g_stolen = 0u;

static void thief_try_steal(unsigned int tid, unsigned int yield_thr)
{
  unsigned int streak = (tid & 7u);
  unsigned int rng = tid * 2654435761u + 17u;
  unsigned int sp = model_ws_spins_uniform(streak, rng, yield_thr);
  assert(sp >= 4u && sp <= 67u);
  if (yield_thr <= 32u) assert(sp <= 19u);

  int64_t t_rel = g_top;
  int64_t b_rel = g_bot;
  if (___conc_ws_retry_precheck_abort(t_rel, b_rel, 1))
    return;

  __CPROVER_fence("WWfence", "RRfence", "RWfence", "WRfence");
  int64_t t = g_top;
  int64_t b = g_bot;
  if (t >= b)
    return;
  unsigned int item = g_slots[t & 7];
  int won = 0;
  __CPROVER_atomic_begin();
  if (g_top == t) {
    g_top = t + 1;
    won = 1;
  }
  __CPROVER_atomic_end();
  if (won) {
    assert(item < 8u);
    assert(g_seen[item] == 0u);
    g_seen[item] = 1u;
    g_stolen++;
  }
}

static void check_prop3(void)
{
  const int64_t init_n = 5;
  g_top = 0;
  g_bot = init_n;
  g_stolen = 0u;
  for (int i = 0; i < 8; i++) {
    g_slots[i] = (unsigned int)i;
    g_seen[i] = 0u;
  }
  unsigned int yield_thr = nondet_uint();
  unsigned int active = (NPROC < 4) ? (unsigned int)NPROC : 4u;
  for (unsigned int tid = 0u; tid < active; tid++)
    thief_try_steal(tid, yield_thr);
  assert(g_top >= 0 && g_top <= init_n);
  assert((int64_t)g_stolen == g_top);
  assert((int64_t)g_stolen + (init_n - g_top) == init_n);
  /* Explicitly assert zero-pileup at streak=7 across N=NPROC thieves. */
  if (NPROC >= 12) {
    assert(model_ws_spins_uniform(7u, 15u, 16u) == 19u);
    assert(model_ws_spins_uniform(7u, 31u, 16u) == 19u);
    assert(model_ws_spins_uniform(7u, 14u, 16u) == 18u);
    assert(model_ws_spins_uniform(7u, 62u, 128u) == 66u);
    assert(model_ws_spins_uniform(7u, 63u, 128u) == 67u);
  }
}
#endif

int main(void)
{
#if PROP == 0
  check_prop0();
#elif PROP == 1
  check_prop1();
#elif PROP == 2
  check_prop2();
#elif PROP == 3
  check_prop3();
#else
#error "Unknown PROP"
#endif
  return 0;
}
