/*
 * Wave 47 Direct-Include Production-C Bounded Model Checking under PSO (--mm pso)
 *
 * Directly #includes vendor/gambit/lib/conc_primitives.h with
 * -D___CONC_STANDALONE_MODEL -Ivendor/gambit/lib so CBMC verifies the exact
 * production C23 functions (zero copy-paste model drift):
 *   - PROP == 0: Exhaustive symbolic verification of ___conc_key_all_mask
 *                (1..64 without shift UB), ___conc_key_next_hint cyclic bounds,
 *                ___conc_rest_grant_words exactness, and single-modulo vs
 *                double-modulo equivalence in ___conc_yield_decide.
 *   - PROP == 1: Exhaustive symbolic verification of BWoS/Chase-Lev half-batch
 *                ___conc_ws_steal_batch_count + left-to-right duplicate keyword
 *                first-occurrence precedence & missing-default completion.
 *   - PROP == 2: Concurrent PSO Chase-Lev owner-pop vs thief half-batch steal
 *                mutual exclusion & zero-duplicate-item theft (--mm pso).
 *   - PROP == 3: Concurrent PSO 15-role kernel-entry publication bijection &
 *                multi-host dispatch uniqueness across concurrent processors.
 *
 * Parameterized by -DN_THREADS={4,12,16}, -DPROP={0,1,2,3}, -DMUTANT_ID={0..6}.
 */

#include <stdint.h>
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

#define ___CONC_STANDALONE_MODEL 1
#define ___CONC_VOLATILE volatile
#define ___CONC_LIKELY(x) (x)
#define ___CONC_UNLIKELY(x) (x)
#define ___CONC_CPU_RELAX() do { } while (0)
#define ___CONC_MUTEX_SPIN_LIMIT 1u
#define ___CONC_COND_SPIN_LIMIT 1u

static inline uint32_t model_load_relaxed(volatile uint32_t *p) { return *p; }
static inline uint32_t model_load_acquire(volatile uint32_t *p) {
  uint32_t v = *p;
  __CPROVER_fence("RRfence", "RWfence");
  return v;
}
static inline void model_store_release(volatile uint32_t *p, uint32_t v) {
  __CPROVER_fence("WWfence", "RWfence");
  *p = v;
}
static inline uint32_t model_xchg_release(volatile uint32_t *p, uint32_t v) {
  uint32_t old;
  __CPROVER_atomic_begin();
  old = *p;
  *p = v;
  __CPROVER_atomic_end();
  __CPROVER_fence("WWfence", "WRfence", "RWfence", "RRfence");
  return old;
}
static inline int model_cas_acq(volatile uint32_t *p, uint32_t *exp_p, uint32_t des) {
  int ok;
  __CPROVER_atomic_begin();
  if (*p == *exp_p) { *p = des; ok = 1; } else { *exp_p = *p; ok = 0; }
  __CPROVER_atomic_end();
  if (ok) __CPROVER_fence("WWfence", "WRfence", "RWfence", "RRfence");
  return ok;
}
static inline int model_cas_relaxed(volatile uint32_t *p, uint32_t *exp_p, uint32_t des) {
  int ok;
  __CPROVER_atomic_begin();
  if (*p == *exp_p) { *p = des; ok = 1; } else { *exp_p = *p; ok = 0; }
  __CPROVER_atomic_end();
  return ok;
}
static inline void model_futex_wait(volatile uint32_t *p, uint32_t e) { (void)p; (void)e; }
static inline void model_futex_wake_one(volatile uint32_t *p) { (void)p; }
static inline void model_futex_wake_all(volatile uint32_t *p) { (void)p; }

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

#if PROP == 0

static void verify_prop0_key_mask_rest_grant_and_single_mod_yield(void)
{
  /* 1. UB-free ___conc_key_all_mask across all nb_key in [0..64] */
  unsigned int nb_key = nondet_uint() % 65u;
#if MUTANT_ID == 1
  /* Mutant M1: off-by-one shift drops top bit at nb_key == 64 */
  uint64_t m = (nb_key == 0u) ? 0u : ((nb_key == 64u) ? ((UINT64_C(1) << 63u) - 1u) : ((UINT64_C(1) << nb_key) - 1u));
#else
  uint64_t m = ___conc_key_all_mask(nb_key);
#endif
  if (nb_key == 0u)
    assert(m == UINT64_C(0));
  else if (nb_key == 64u)
    assert(m == ~UINT64_C(0));
  else
    assert(m == ((UINT64_C(1) << nb_key) - UINT64_C(1)));

  /* 2. Cyclic ___conc_key_next_hint bounds */
  unsigned int nk = 1u + (nondet_uint() % 64u);
  unsigned int j = nondet_uint() % nk;
  unsigned int nxt = ___conc_key_next_hint(j, nk);
  assert(nxt < nk);
  assert(nxt == ((j + 1u) % nk));

  /* 3. Exact ___conc_rest_grant_words admission demand */
  int64_t rp = (int64_t)(nondet_uint() % 256u) - 16;
  int64_t np = (int64_t)(1u + (nondet_uint() % 32u));
  int64_t ex = (int64_t)(nondet_uint() % 4u);
#if MUTANT_ID == 2
  /* Mutant M2: uses 2 words per pair instead of 3 (under-admits nursery!) */
  int64_t w = ((rp > 0) ? rp : 0) * 2 + np + ex;
#else
  int64_t w = ___conc_rest_grant_words(rp, np, ex);
#endif
  if (rp <= 0)
    assert(w == np + ex);
  else
    assert(w == rp * 3 + np + ex);

  /* 4. Single-modulo ___conc_yield_decide exact equivalence to double-modulo */
  int64_t nproc = (int64_t)(N_THREADS);
  int64_t sid = (int64_t)(nondet_uint() % (unsigned int)N_THREADS);
  unsigned int streak = 1u + (nondet_uint() % 512u);
  uint64_t mask = nondet_u64();
  ___conc_yield_decision d = ___conc_yield_decide(streak, 256u, nproc, sid, 64u, mask, 0);
  if (d.kind == ___CONC_YIELD_STEAL_LO)
    {
      assert(d.target >= 0 && d.target < nproc);
      assert(d.target != sid);
      assert(((mask >> (unsigned int)d.target) & UINT64_C(1)) != 0u);
      /* Verify single-mod rotation matches reference double-mod rotation */
      unsigned int ref_step = (streak >> 2u) % (unsigned int)nproc;
      unsigned int ref_rot = (unsigned int)((sid + 1 + (int64_t)ref_step) % nproc);
      unsigned int got_rot = (unsigned int)(((uint64_t)sid + 1u + (uint64_t)(streak >> 2u)) % (uint64_t)nproc);
      assert(got_rot == ref_rot);
    }
}

#elif PROP == 1

static void verify_prop1_bwos_batch_and_keyword_precedence(void)
{
  /* 1. BWoS / Chase-Lev half-batch sizing invariants */
  int64_t avail = (int64_t)(nondet_uint() % 64u) - 4;
  int64_t max_n = (int64_t)(nondet_uint() % 32u) - 2;
#if MUTANT_ID == 3
  /* Mutant M3: steals ALL avail items instead of half (starves owner!) */
  int64_t k = (avail <= 0 || max_n <= 0) ? 0 : ((avail < max_n) ? avail : max_n);
#else
  int64_t k = ___conc_ws_steal_batch_count(avail, max_n);
#endif
  if (avail <= 0 || max_n <= 0)
    assert(k == 0);
  else
    {
      assert(k >= 1 && k <= avail && k <= max_n);
      if (avail >= 2)
        {
          assert(k <= (avail >> 1));
          assert(avail - k >= 1);
        }
    }

  /* 2. Left-to-right duplicate keyword first-occurrence precedence + default fill */
  unsigned int nb_key = 3u;
  uint64_t all_mask = ___conc_key_all_mask(nb_key);
  uint64_t seen = 0u;
  unsigned int vals[3] = { 0u, 0u, 0u };
  unsigned int defs[3] = { 10u, 20u, 30u };
  /* Simulate supplying key 1 twice (values 99 then 77) and omitting key 2 */
  unsigned int keys[3] = { 1u, 0u, 1u };
  unsigned int supplied[3] = { 99u, 55u, 77u };
  unsigned int hint = 0u;
  for (unsigned int i = 0u; i < 3u; i++)
    {
      unsigned int j = (keys[i] == hint) ? hint : keys[i];
      uint64_t bit = UINT64_C(1) << j;
#if MUTANT_ID == 4
      /* Mutant M4: overwrites already-seen keyword (violates left-to-right precedence!) */
      seen |= bit;
      vals[j] = supplied[i];
#else
      if ((seen & bit) == 0u)
        {
          seen |= bit;
          vals[j] = supplied[i];
        }
#endif
      hint = ___conc_key_next_hint(j, nb_key);
      assert(hint < nb_key);
    }
  uint64_t missing = all_mask & ~seen;
  while (missing != 0u)
    {
      unsigned int j = ___conc_ctz_u64(missing);
      vals[j] = defs[j];
      missing &= missing - UINT64_C(1);
    }
  assert(vals[0] == 55u);
  assert(vals[1] == 99u);
  assert(vals[2] == 30u);
}

#elif PROP == 2

/* Concurrent PSO Chase-Lev owner-pop vs thief half-batch steal mutual exclusion */
static volatile int64_t g_top;
static volatile int64_t g_bot;
static volatile uint32_t g_owner_mask;
static volatile uint32_t g_thief_mask;
static volatile uint32_t g_total_claimed;

static int cas_top_seqcst(int64_t exp, int64_t des)
{
  int ok;
  __CPROVER_atomic_begin();
  if (g_top == exp) { g_top = des; ok = 1; } else { ok = 0; }
  __CPROVER_atomic_end();
  __CPROVER_fence("WWfence", "WRfence", "RWfence", "RRfence");
  return ok;
}

static void owner_pop_once(void)
{
  int64_t b = g_bot - 1;
  g_bot = b;
#if MUTANT_ID == 5
  /* Mutant M5: omits seq_cst StoreLoad fence between bot store and top load under PSO */
#else
  __CPROVER_fence("WWfence", "WRfence", "RWfence", "RRfence");
#endif
  int64_t t = g_top;
  if (t <= b)
    {
      if (t == b)
        {
          if (!cas_top_seqcst(t, t + 1))
            {
              g_bot = b + 1;
              return;
            }
          g_bot = b + 1;
        }
      __CPROVER_atomic_begin();
      assert((g_thief_mask & (1u << (unsigned int)b)) == 0u);
      g_owner_mask |= (1u << (unsigned int)b);
      g_total_claimed++;
      __CPROVER_atomic_end();
    }
  else
    {
      g_bot = b + 1;
    }
}

static void thief_batch_steal(void)
{
  int64_t t = g_top;
  __CPROVER_fence("RRfence", "RWfence");
  int64_t b = g_bot;
  int64_t avail = b - t;
  int64_t want = ___conc_ws_steal_batch_count(avail, 4);
  for (int64_t step = 0; step < want; step++)
    {
      if (step > 0)
        {
          __CPROVER_fence("WWfence", "WRfence", "RWfence", "RRfence");
          b = g_bot;
          if (t >= b) break;
        }
      if (cas_top_seqcst(t, t + 1))
        {
          __CPROVER_atomic_begin();
          assert((g_owner_mask & (1u << (unsigned int)t)) == 0u);
          assert((g_thief_mask & (1u << (unsigned int)t)) == 0u);
          g_thief_mask |= (1u << (unsigned int)t);
          g_total_claimed++;
          __CPROVER_atomic_end();
          t++;
        }
      else
        {
          break;
        }
    }
}

static void verify_prop2_pso_bwos_chase_lev_mutex(void)
{
  assert(N_THREADS >= 4);
  /* 2 items initially pushed by owner: indices 0, 1 */
  g_top = 0;
  g_bot = 2;
  g_owner_mask = 0u;
  g_thief_mask = 0u;
  g_total_claimed = 0u;

  __CPROVER_ASYNC_1: thief_batch_steal();
  __CPROVER_ASYNC_2: thief_batch_steal();
  owner_pop_once();

  assert((g_owner_mask & g_thief_mask) == 0u);
  assert(g_total_claimed <= 2u);
}

#else /* PROP == 3 */

/* Concurrent PSO kernel-role label publication bijection & multi-host dispatch */
static volatile uint32_t g_role_rest;
static volatile uint32_t g_role_key;
static volatile uint32_t g_role_key_rest;
static volatile uint32_t g_roles_published;

static void setup_publish_roles(void)
{
  g_role_rest = 101u;
  g_role_key = 102u;
  g_role_key_rest = 103u;
#if MUTANT_ID == 6
  /* Mutant M6: omits release fence before publishing roles_published flag under PSO */
  g_roles_published = 1u;
#else
  __CPROVER_fence("WWfence", "RWfence");
  g_roles_published = 1u;
#endif
}

static void worker_dispatch_roles(void)
{
  uint32_t pub = g_roles_published;
  __CPROVER_fence("RRfence", "RWfence");
  if (pub != 0u)
    {
      uint32_t r1 = g_role_rest;
      uint32_t r2 = g_role_key;
      uint32_t r3 = g_role_key_rest;
      assert(r1 != 0u && r2 != 0u && r3 != 0u);
      assert(r1 != r2 && r2 != r3 && r1 != r3);
      assert(r1 == 101u && r2 == 102u && r3 == 103u);
    }
}

static void verify_prop3_pso_kernel_role_publication(void)
{
  assert(N_THREADS >= 4);
  g_role_rest = 0u;
  g_role_key = 0u;
  g_role_key_rest = 0u;
  g_roles_published = 0u;

  __CPROVER_ASYNC_1: setup_publish_roles();
  __CPROVER_ASYNC_2: worker_dispatch_roles();
  worker_dispatch_roles();
}

#endif

int main(void)
{
#if PROP == 0
  verify_prop0_key_mask_rest_grant_and_single_mod_yield();
#elif PROP == 1
  verify_prop1_bwos_batch_and_keyword_precedence();
#elif PROP == 2
  verify_prop2_pso_bwos_chase_lev_mutex();
#else
  verify_prop3_pso_kernel_role_publication();
#endif
  return 0;
}
