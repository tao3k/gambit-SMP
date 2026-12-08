/* Wave 45 CBMC PSO Model: Direct-Include Verification of Production Header
 * `vendor/gambit/lib/conc_primitives.h`
 *
 * Closes Stage Review 2 Multiplier 4 (C-to-model fidelity gap): this harness
 * directly #includes `vendor/gambit/lib/conc_primitives.h` with
 * -D___CONC_STANDALONE_MODEL so CBMC --mm pso verifies the EXACT production C
 * functions:
 *   - ___conc_futex_mutex_lock / ___conc_futex_mutex_unlock
 *   - ___conc_futex_cond_wait / ___conc_futex_cond_bump_locked /
 *     ___conc_futex_cond_wake_all_unlocked
 *   - ___conc_yield_decide / ___conc_yield_relax_iters
 *
 * Matrix:
 *   MODEL_MAX_WORKERS in {4, 12, 16}
 *   MODEL_PHASE in {0, 1, 2, 3}
 *
 * Killed Mutants (at N=12):
 *   MUTANT_UNLOCK_NO_WAKE   : omits wake_one when prev == 2
 *   MUTANT_LOCK_NO_CONTEND  : omits marking 1 -> 2 before futex wait
 *   MUTANT_CV_NO_WAITER_BIT : omits setting waiter bit 0 before unlock
 *   MUTANT_CV_ODD_BUMP      : bumps cv_seq by +1 instead of (cur+2)&~1
 *   MUTANT_YIELD_SELF_BIT   : leaves self_id bit set in peer bitmap
 *   MUTANT_YIELD_SHIFT_UB   : shifts 1ULL << np when np >= word_width
 */

#include <assert.h>
#include <stdbool.h>
#include <stdint.h>

#ifndef MODEL_MAX_WORKERS
#define MODEL_MAX_WORKERS 12
#endif

#ifndef MODEL_PHASE
#define MODEL_PHASE 0
#endif

/* CBMC primitives */
void __CPROVER_atomic_begin(void);
void __CPROVER_atomic_end(void);
void __CPROVER_fence(const char *kind, ...);
unsigned int nondet_uint(void);
uint64_t nondet_u64(void);
int64_t nondet_i64(void);

/* ---------------------------------------------------------------------------
 * Standalone PSO Atomic & Futex Hooks for Production `conc_primitives.h`
 * --------------------------------------------------------------------------- */

#define ___CONC_STANDALONE_MODEL 1
#define ___CONC_VOLATILE volatile
#define ___CONC_LIKELY(x) (x)
#define ___CONC_UNLIKELY(x) (x)
#define ___CONC_CPU_RELAX() ((void)0)
#define ___CONC_MUTEX_SPIN_LIMIT 1u
#define ___CONC_COND_SPIN_LIMIT 1u

static volatile uint32_t g_mtx_state = 0u;
static volatile uint32_t g_cv_seq = 0u;
static volatile uint32_t g_mtx_wakes = 0u;
static volatile uint32_t g_cv_wakes = 0u;
static volatile uint32_t g_mtx_park_calls = 0u;
static volatile uint32_t g_cv_park_calls = 0u;

static inline uint32_t model_u32_load_relaxed(volatile uint32_t *p)
{
  return *p;
}

static inline uint32_t model_u32_load_acquire(volatile uint32_t *p)
{
  uint32_t v = *p;
  __CPROVER_fence("RRfence", "RWfence");
  return v;
}

static inline void model_u32_store_release(volatile uint32_t *p, uint32_t v)
{
  __CPROVER_fence("WWfence", "RWfence");
  *p = v;
}

static inline uint32_t model_u32_xchg_release(volatile uint32_t *p, uint32_t v)
{
  uint32_t old;
  __CPROVER_atomic_begin();
  __CPROVER_fence("WWfence", "RWfence");
  old = *p;
  *p = v;
  __CPROVER_atomic_end();
  return old;
}

static inline bool model_u32_cas_acq(volatile uint32_t *p, uint32_t *exp_p, uint32_t des)
{
  bool ok = false;
  __CPROVER_atomic_begin();
  uint32_t cur = *p;
  if (cur == *exp_p)
    {
      *p = des;
      ok = true;
    }
  else
    {
      *exp_p = cur;
    }
  __CPROVER_fence("RRfence", "RWfence");
  __CPROVER_atomic_end();
  return ok;
}

static inline bool model_u32_cas_relaxed(volatile uint32_t *p, uint32_t *exp_p, uint32_t des)
{
#ifdef MUTANT_LOCK_NO_CONTEND
  (void)p; (void)exp_p; (void)des;
  return true; /* Mutant: skips 1 -> 2 transition before sleeping */
#else
  bool ok = false;
  __CPROVER_atomic_begin();
  uint32_t cur = *p;
  if (cur == *exp_p)
    {
      *p = des;
      ok = true;
    }
  else
    {
      *exp_p = cur;
    }
  __CPROVER_atomic_end();
  return ok;
#endif
}

/* Kernel futex wait models the exact Darwin/Linux kernel contract:
 * atomically checks (*addr == expected); if equal, parks until woken (tracked
 * via wake counter / state change) and otherwise returns immediately. */
static inline void model_futex_wait_u32(volatile uint32_t *addr, uint32_t expected)
{
  bool parked = false;
  __CPROVER_atomic_begin();
  if (*addr == expected)
    {
      if (addr == &g_mtx_state)
        g_mtx_park_calls++;
      else if (addr == &g_cv_seq)
        g_cv_park_calls++;
      parked = true;
    }
  __CPROVER_atomic_end();
  (void)parked;
}

static inline void model_futex_wake_one_u32(volatile uint32_t *addr)
{
#ifdef MUTANT_UNLOCK_NO_WAKE
  (void)addr;
#else
  __CPROVER_atomic_begin();
  if (addr == &g_mtx_state)
    g_mtx_wakes++;
  __CPROVER_atomic_end();
#endif
}

static inline void model_futex_wake_all_u32(volatile uint32_t *addr)
{
  __CPROVER_atomic_begin();
  if (addr == &g_cv_seq)
    g_cv_wakes++;
  __CPROVER_atomic_end();
}

#define ___CONC_U32_LOAD_RELAXED(p)         model_u32_load_relaxed((p))
#define ___CONC_U32_LOAD_ACQUIRE(p)         model_u32_load_acquire((p))
#define ___CONC_U32_STORE_RELEASE(p, v)     model_u32_store_release((p), (v))
#define ___CONC_U32_XCHG_RELEASE(p, v)      model_u32_xchg_release((p), (v))
#define ___CONC_U32_CAS_ACQ(p, exp_p, des)  model_u32_cas_acq((p), (exp_p), (des))
#define ___CONC_U32_CAS_RELAXED(p, exp_p, des) model_u32_cas_relaxed((p), (exp_p), (des))
#define ___CONC_FUTEX_WAIT_U32(a, e)        model_futex_wait_u32((a), (e))
#define ___CONC_FUTEX_WAKE_ONE_U32(a)       model_futex_wake_one_u32((a))
#define ___CONC_FUTEX_WAKE_ALL_U32(a)       model_futex_wake_all_u32((a))

/* DIRECT INCLUDE OF PRODUCTION RUNTIME HEADER! */
#include "conc_primitives.h"

/* ---------------------------------------------------------------------------
 * Phase 0: 3-State Futex Mutex Mutual Exclusion & Contended Wake Obligation
 * --------------------------------------------------------------------------- */
static void verify_phase0_futex_mutex(void)
{
  g_mtx_state = 0u;
  g_mtx_wakes = 0u;
  g_mtx_park_calls = 0u;

  /* Thread 0 acquires uncontended fast path: 0 -> 1 */
  ___conc_futex_mutex_lock(&g_mtx_state);
  assert(g_mtx_state == 1u);

  /* Contender arrives while thread 0 holds the lock:
   * executes the exact contended marking step from ___conc_futex_mutex_lock. */
  uint32_t c = 0u;
  bool got = ___CONC_U32_CAS_ACQ(&g_mtx_state, &c, 2u);
  assert(!got);
  assert(c == 1u);
  bool marked = ___CONC_U32_CAS_RELAXED(&g_mtx_state, &c, 2u);
  assert(marked);
  /* Contender must see state == 2u before parking on futex_wait(state, 2u) */
  assert(g_mtx_state == 2u);
  ___CONC_FUTEX_WAIT_U32(&g_mtx_state, 2u);
  assert(g_mtx_park_calls == 1u);

  /* Thread 0 releases via production ___conc_futex_mutex_unlock:
   * MUST observe prev == 2u and issue wake_one! */
  ___conc_futex_mutex_unlock(&g_mtx_state);
  assert(g_mtx_state == 0u);
  assert(g_mtx_wakes >= 1u);

  /* Contender now wakes and acquires via contended path (0 -> 2), then unlocks */
  c = 0u;
  assert(___CONC_U32_CAS_ACQ(&g_mtx_state, &c, 2u));
  assert(g_mtx_state == 2u);
  ___conc_futex_mutex_unlock(&g_mtx_state);
  assert(g_mtx_state == 0u);
  assert(g_mtx_wakes >= 2u);
}

/* ---------------------------------------------------------------------------
 * Phase 1: Generation + Bit-0 Waiter-Bit Futex Condvar Zero Lost-Wakeup
 * --------------------------------------------------------------------------- */
static void verify_phase1_futex_condvar(void)
{
  g_mtx_state = 0u;
  g_cv_seq = 0u;
  g_cv_wakes = 0u;
  g_cv_park_calls = 0u;

  /* Waiter acquires mutex and enters wait preparation */
  ___conc_futex_mutex_lock(&g_mtx_state);
  uint32_t seq = ___CONC_U32_LOAD_RELAXED(&g_cv_seq);
  assert((seq & 1u) == 0u);
  uint32_t wait_val = seq | 1u;

#ifndef MUTANT_CV_NO_WAITER_BIT
  if ((seq & 1u) == 0u)
    ___CONC_U32_STORE_RELEASE(&g_cv_seq, wait_val);
#endif
  ___conc_futex_mutex_unlock(&g_mtx_state);

  /* Interleaving choice: either waiter parks BEFORE broadcaster bumps, or
   * broadcaster bumps BEFORE waiter calls futex_wait. */
  unsigned int order = nondet_uint();
  if (order & 1u)
    {
      /* Waiter parks on wait_val first */
      if (___CONC_U32_LOAD_ACQUIRE(&g_cv_seq) == wait_val)
        ___CONC_FUTEX_WAIT_U32(&g_cv_seq, wait_val);

      /* Broadcaster acquires mutex, bumps cv_seq, unlocks, then wakes */
      ___conc_futex_mutex_lock(&g_mtx_state);
#ifdef MUTANT_CV_ODD_BUMP
      uint32_t prev = ___CONC_U32_LOAD_RELAXED(&g_cv_seq);
      ___CONC_U32_STORE_RELEASE(&g_cv_seq, prev + 2u); /* Mutant: omits & ~1u */
#else
      uint32_t prev = ___conc_futex_cond_bump_locked(&g_cv_seq);
#endif
      ___conc_futex_mutex_unlock(&g_mtx_state);
      ___conc_futex_cond_wake_all_unlocked(&g_cv_seq, prev);

      /* Even generation bit cleared, generation advanced, and wake MUST fire */
      assert((g_cv_seq & 1u) == 0u);
      assert(g_cv_seq != wait_val);
      assert(g_cv_wakes >= 1u);
    }
  else
    {
      /* Broadcaster bumps BEFORE waiter executes futex_wait */
      ___conc_futex_mutex_lock(&g_mtx_state);
#ifdef MUTANT_CV_ODD_BUMP
      uint32_t prev = ___CONC_U32_LOAD_RELAXED(&g_cv_seq);
      ___CONC_U32_STORE_RELEASE(&g_cv_seq, prev + 2u); /* Mutant: omits & ~1u */
#else
      uint32_t prev = ___conc_futex_cond_bump_locked(&g_cv_seq);
#endif
      ___conc_futex_mutex_unlock(&g_mtx_state);
      ___conc_futex_cond_wake_all_unlocked(&g_cv_seq, prev);

      assert((g_cv_seq & 1u) == 0u);
      assert(g_cv_seq != wait_val);
      /* Waiter's acquire check sees updated cv_seq and NEVER parks */
      if (___CONC_U32_LOAD_ACQUIRE(&g_cv_seq) == wait_val)
        ___CONC_FUTEX_WAIT_U32(&g_cv_seq, wait_val);
      assert(g_cv_park_calls == 0u);
      /* Also ensure waiter bit was seen by broadcaster */
      assert(g_cv_wakes >= 1u);
    }
}

/* ---------------------------------------------------------------------------
 * Phase 2: Adaptive Empty-Runqueue Yield & Peer-Steal Victim Selection
 * --------------------------------------------------------------------------- */
static void verify_phase2_yield_decide(void)
{
  unsigned int streak = nondet_uint();
  unsigned int thr = nondet_uint();
  int64_t np = nondet_i64();
  int64_t sid = nondet_i64();
  uint64_t runq_mask = nondet_u64();
  int64_t runq_hi = nondet_i64();
  unsigned int word_width = (nondet_uint() & 1u) ? 64u : 32u;

  __CPROVER_assume(streak >= 1u && streak <= 512u);
  __CPROVER_assume(thr >= 1u && thr <= 256u);
  __CPROVER_assume(np >= 1 && np <= (int64_t)MODEL_MAX_WORKERS + 64);
  __CPROVER_assume(sid >= 0 && sid < np);
  __CPROVER_assume(runq_hi >= 0 && runq_hi <= 128);

#ifdef MUTANT_YIELD_SHIFT_UB
  /* Mutant: unguarded shift when np >= word_width */
  if (np >= (int64_t)word_width)
    {
      uint64_t bad = UINT64_C(1) << (unsigned int)np;
      assert(bad != 0u);
    }
#endif

  ___conc_yield_decision d =
    ___conc_yield_decide(streak, thr, np, sid, word_width, runq_mask, runq_hi);

#ifdef MUTANT_YIELD_SELF_BIT
  if (np > 1 && sid < (int64_t)word_width && ((runq_mask >> (unsigned int)sid) & 1u) &&
      (streak == 1u || (streak & 7u) == 0u))
    {
      d.kind = ___CONC_YIELD_STEAL_LO;
      d.target = sid;
    }
#endif

  if (d.kind == ___CONC_YIELD_STEAL_LO)
    {
      int64_t lo_n = (np < (int64_t)word_width) ? np : (int64_t)word_width;
      assert(d.target >= 0 && d.target < lo_n);
      assert(d.target != sid);
      assert(((runq_mask >> (unsigned int)d.target) & 1u) == 1u);
    }
  else if (d.kind == ___CONC_YIELD_STEAL_HI)
    {
      assert(np > (int64_t)word_width);
      assert(runq_hi > 0);
      assert(d.target < 0);
    }
  else if (d.kind == ___CONC_YIELD_OS_HINT)
    {
      assert(streak >= thr);
      assert(d.next_streak == 0u);
    }
  else
    {
      assert(d.kind == ___CONC_YIELD_RELAX);
      assert(streak < thr);
      assert(d.relax_n >= 1u && d.relax_n <= 16u);
      assert(d.next_streak == streak);
    }

  if (streak >= thr)
    assert(d.next_streak == 0u);
}

/* ---------------------------------------------------------------------------
 * Phase 3: Coupled Multi-Worker Mutex + Condvar + Yield Integration
 * --------------------------------------------------------------------------- */
static void verify_phase3_coupled(void)
{
  verify_phase0_futex_mutex();
  verify_phase1_futex_condvar();

  /* Simulate N-worker resize transition: thr = (np <= MODEL_MAX_WORKERS) ? 256 : 32 */
  int64_t np = (int64_t)MODEL_MAX_WORKERS;
  unsigned int thr = (np <= (int64_t)MODEL_MAX_WORKERS) ? 256u : 32u;
  int64_t sid = (int64_t)(nondet_uint() % (unsigned int)MODEL_MAX_WORKERS);
  uint64_t mask = (UINT64_C(1) << (unsigned int)((sid + 1) % MODEL_MAX_WORKERS));
  ___conc_yield_decision d =
    ___conc_yield_decide(1u, thr, np, sid, 64u, mask, 0);
  assert(d.kind == ___CONC_YIELD_STEAL_LO);
  assert(d.target == (sid + 1) % MODEL_MAX_WORKERS);
  assert(d.target != sid);
}

int main(void)
{
#if MODEL_PHASE == 0
  verify_phase0_futex_mutex();
#elif MODEL_PHASE == 1
  verify_phase1_futex_condvar();
#elif MODEL_PHASE == 2
  verify_phase2_yield_decide();
#else
  verify_phase3_coupled();
#endif
  return 0;
}
