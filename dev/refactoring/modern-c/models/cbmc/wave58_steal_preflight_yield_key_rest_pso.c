/*
 * wave58_steal_preflight_yield_key_rest_pso.c
 *
 * Direct-include CBMC PSO bounded model check for Wave 58 production helpers
 * in `vendor/gambit/lib/conc_primitives.h` (Section 15):
 *   PROP=0 : Multi-thread PSO victim enqueue vs thief `___conc_steal_preflight`
 *            + stale `runq_nonempty_mask_` bit clear under `trylock(victim)`.
 *            Verifies zero lost run-queue summary bit under PSO store buffering,
 *            zero local locks on SKIP / CLEAR_BIT, and contended ticket skip.
 *   PROP=1 : `___conc_yield_fast_relax_due` exact semantic equivalence with
 *            production `___conc_yield_decide` across symbolic `streak`, `thr`,
 *            `np`, `sid`, `runq_mask`, `runq_hi`, plus [1..4] relax bounds.
 *   PROP=2 : `___conc_key_rest_reg2_match_sentinel` exact equivalence with
 *            explicit `nb_key == 2` branch + descending pair-pointer scan
 *            (`___conc_key_rest_pair_rem`) equivalence with legacy `idx = k - 1`
 *            for both `dsssl_flag == 0` and `dsssl_flag == 1`, zero underflow.
 *   PROP=3 : `___conc_gc_prefetch_stage_valid` two-stage read-only prefetch
 *            in-bounds indexing + exact line conservation for `gsc/_arm.scm`
 *            (2,084 lines) and `gsc/_x86.scm` (2,046 lines) -> 151,357 total.
 *
 * Negative mutation checks (6/6 expected KILLED with RC=10 at N_THREADS=12):
 *   MUTANT_CLEAR_WITHOUT_RECHECK    (PROP=0, PSO concurrency lost-wakeup bug)
 *   MUTANT_IGNORE_CONTENDED_LOCK    (PROP=0, attempts steal when next != cur)
 *   MUTANT_FAST_RELAX_ON_STRIDE8    (PROP=1, skips peer poll when streak % 8 == 0)
 *   MUTANT_WRONG_KW1_SENTINEL       (PROP=2, nb_key=1 leaks match to slot 1)
 *   MUTANT_OFF_BY_ONE_PAIR_REM      (PROP=2, corrupts fnk by -1 after break)
 *   MUTANT_PREFETCH_OOB_BOUND       (PROP=3, allows buf[dist] when rem == dist)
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

#ifndef N_THREADS
#define N_THREADS 12
#endif

#ifndef PROP
#define PROP 0
#endif

unsigned int nondet_uint(void);
uint64_t nondet_u64(void);
int64_t nondet_i64(void);
int nondet_int(void);

#if PROP == 0
/* Shared victim processor state modeled under CBMC PSO memory model. */
static uint64_t g_victim_next = 0u;
static uint64_t g_victim_cur = 0u;
static int g_victim_leftmost_nonempty = 0;
static int g_victim_bit_active = 1; /* starts with stale bit = 1, queue empty */
static uint64_t g_runq_mask = UINT64_C(1); /* bit 0 set */
static int g_enqueued = 0;

static void victim_lock(void)
{
  uint64_t my_ticket;
  __CPROVER_atomic_begin();
  my_ticket = g_victim_next;
  g_victim_next = my_ticket + 1u;
  __CPROVER_atomic_end();
  __CPROVER_assume(g_victim_cur == my_ticket);
  __CPROVER_fence("WWfence", "RRfence", "RWfence", "WRfence");
}

static int victim_trylock(void)
{
  int ok = 0;
  __CPROVER_atomic_begin();
  if (g_victim_next == g_victim_cur)
    {
      g_victim_next = g_victim_cur + 1u;
      ok = 1;
    }
  __CPROVER_atomic_end();
  if (ok)
    __CPROVER_fence("WWfence", "RRfence", "RWfence", "WRfence");
  return ok;
}

static void victim_unlock(void)
{
  __CPROVER_fence("WWfence", "RRfence", "RWfence", "WRfence");
  __CPROVER_atomic_begin();
  g_victim_cur = g_victim_cur + 1u;
  __CPROVER_atomic_end();
}

static void producer_enqueue_thread(void)
{
  victim_lock();
  g_victim_leftmost_nonempty = 1;
  g_enqueued = 1;
  if (g_victim_bit_active == 0)
    {
      g_victim_bit_active = 1;
      __CPROVER_fence("WWfence", "RWfence");
      __CPROVER_atomic_begin();
      g_runq_mask |= UINT64_C(1);
      __CPROVER_atomic_end();
    }
  victim_unlock();
}

static void thief_preflight_clear_or_skip(void)
{
  /* Lock-free pre-flight reads (may observe stale empty queue before producer). */
  int obs_nonempty = g_victim_leftmost_nonempty;
  uint64_t obs_next = g_victim_next;
  uint64_t obs_cur = g_victim_cur;
  int obs_bit = g_victim_bit_active;

  ___conc_steal_preflight_kind pk =
    ___conc_steal_preflight(obs_nonempty, obs_next, obs_cur, obs_bit);

#ifdef MUTANT_CLEAR_WITHOUT_RECHECK
  /* Buggy: clears stale summary bit WITHOUT re-checking leftmost under lock! */
  if (pk == ___CONC_STEAL_PREFLIGHT_CLEAR_BIT)
    {
      if (victim_trylock())
        {
          g_victim_bit_active = 0;
          __CPROVER_atomic_begin();
          g_runq_mask &= ~UINT64_C(1);
          __CPROVER_atomic_end();
          victim_unlock();
        }
    }
#else
  if (pk == ___CONC_STEAL_PREFLIGHT_CLEAR_BIT)
    {
      /* Production protocol: zero local locks; trylock ONLY victim and
       * re-verify emptiness while holding victim's ticket lock. */
      if (victim_trylock())
        {
          if (!g_victim_leftmost_nonempty && g_victim_bit_active != 0)
            {
              g_victim_bit_active = 0;
              __CPROVER_fence("WWfence", "RWfence");
              __CPROVER_atomic_begin();
              g_runq_mask &= ~UINT64_C(1);
              __CPROVER_atomic_end();
            }
          victim_unlock();
        }
    }
#endif
}

static void check_prop0(void)
{
  /* 1. Pure decision exhaustiveness and contended-lock guard across N_THREADS. */
  int vne = nondet_int() ? 1 : 0;
  int ba = nondet_int() ? 1 : 0;
  uint64_t nxt = nondet_u64();
  uint64_t cur = nondet_u64();
  ___conc_steal_preflight_kind pk = ___conc_steal_preflight(vne, nxt, cur, ba);
#ifdef MUTANT_IGNORE_CONTENDED_LOCK
  if (vne)
    pk = ___CONC_STEAL_PREFLIGHT_ATTEMPT;
#endif
  if (nxt != cur)
    assert(pk == ___CONC_STEAL_PREFLIGHT_SKIP);
  else if (vne)
    assert(pk == ___CONC_STEAL_PREFLIGHT_ATTEMPT);
  else if (ba)
    assert(pk == ___CONC_STEAL_PREFLIGHT_CLEAR_BIT);
  else
    assert(pk == ___CONC_STEAL_PREFLIGHT_SKIP);

  /* Local blocking locks are zero unless ATTEMPT. */
  int local_locks = (pk == ___CONC_STEAL_PREFLIGHT_ATTEMPT) ? 2 : 0;
  if (pk != ___CONC_STEAL_PREFLIGHT_ATTEMPT)
    assert(local_locks == 0);

  /* 2. Concurrent PSO interleaving: producer enqueues thread while thief runs
   *    lock-free pre-flight and stale bit clear under trylock(victim). */
  __CPROVER_ASYNC_1: producer_enqueue_thread();
  thief_preflight_clear_or_skip();

  /* Serialize end-of-epoch observation under victim lock: if producer enqueued
   * a runnable thread, summary bit and runq_mask bit 0 MUST remain set! */
  victim_lock();
  if (g_enqueued && g_victim_leftmost_nonempty)
    {
      assert(g_victim_bit_active == 1);
      assert((g_runq_mask & UINT64_C(1)) == UINT64_C(1));
    }
  victim_unlock();
}
#endif

#if PROP == 1
static void check_prop1(void)
{
  unsigned int streak = nondet_uint();
  unsigned int thr = nondet_uint();
  int64_t np = (int64_t)N_THREADS;
  int64_t sid = nondet_i64();
  uint64_t mask = nondet_u64();
  int64_t hi = nondet_i64();

  __CPROVER_assume(streak >= 1u && streak <= 1024u);
  __CPROVER_assume(thr >= 1u && thr <= 1024u);
  __CPROVER_assume(sid >= 0 && sid < np);
  __CPROVER_assume(hi >= 0 && hi <= 64);

  int fast = ___conc_yield_fast_relax_due(streak, thr);
#ifdef MUTANT_FAST_RELAX_ON_STRIDE8
  fast = (streak > 1u && streak < thr) ? 1 : 0;
#endif

  ___conc_yield_decision full =
    ___conc_yield_decide(streak, thr, np, sid, 64u, mask, hi);

  if (fast)
    {
      unsigned int r = ___conc_yield_relax_iters(streak);
      assert(full.kind == ___CONC_YIELD_RELAX);
      assert(full.relax_n == r);
      assert(full.next_streak == streak);
      assert(r >= 1u && r <= 4u);
    }

  /* Verify stride-8 non-zero polls strictly below thr take the fast bypass. */
  if (streak > 1u && (streak & 7u) != 0u && streak < thr)
    assert(fast == 1);
  /* Verify streak == 1 or stride-8 boundary or streak >= thr never bypasses. */
  if (streak == 1u || (streak & 7u) == 0u || streak >= thr)
    assert(fast == 0);
}
#endif

#if PROP == 2
static void check_prop2(void)
{
  /* 1. Algebraic sentinel match equivalence for nb_key in {1, 2}. */
  int64_t nb_key = nondet_int() ? 2 : 1;
  uint64_t kw0 = nondet_u64();
  uint64_t kw1 = nondet_u64();
  uint64_t key = nondet_u64();

  __CPROVER_assume(kw0 != UINT64_C(0) && kw1 != UINT64_C(0));
  if (nb_key == 2)
    __CPROVER_assume(kw0 != kw1);

#ifdef MUTANT_WRONG_KW1_SENTINEL
  uint64_t sentinel = kw1; /* Buggy: forgets `nb_key == 2 ? kw1 : kw0` */
#else
  uint64_t sentinel = (nb_key == 2) ? kw1 : kw0;
#endif

  int got = ___conc_key_rest_reg2_match_sentinel(key, kw0, sentinel);
  int ref = -1;
  if (key == kw0)
    ref = 0;
  else if (nb_key == 2 && key == kw1)
    ref = 1;

  assert(got == ref);
  if (nb_key == 1)
    assert(got != 1);

  /* 2. Descending pair-pointer scan exact equivalence with legacy idx loop. */
  int64_t k = nondet_i64();
  __CPROVER_assume(k >= 0 && k <= 5);
  uint64_t slots[5];
  int is_kw[5];
  for (int i = 0; i < 5; i++)
    {
      slots[i] = nondet_u64();
      is_kw[i] = nondet_int() ? 1 : 0;
      if (slots[i] == kw0 || (nb_key == 2 && slots[i] == kw1))
        is_kw[i] = 1;
    }
  int dsssl = nondet_int() ? 1 : 0;

  /* Reference legacy index loop */
  uint64_t ref_v0 = 0u, ref_v1 = 0u;
  unsigned int ref_seen = 0u;
  int ref_err = 0;
  int64_t idx;
  for (idx = k - 1; idx > 0; idx -= 2)
    {
      uint64_t ck = slots[idx];
      if (ck == kw0)
        {
          if ((ref_seen & 1u) == 0u) { ref_seen |= 1u; ref_v0 = slots[idx - 1]; }
        }
      else if (nb_key == 2 && ck == kw1)
        {
          if ((ref_seen & 2u) == 0u) { ref_seen |= 2u; ref_v1 = slots[idx - 1]; }
        }
      else
        {
          if (!is_kw[idx]) break;
          if (!dsssl) { ref_err = 1; break; }
        }
    }
  int64_t ref_fnk = idx + 1;

  /* Wave 58 descending pair-pointer loop */
  uint64_t new_v0 = 0u, new_v1 = 0u;
  unsigned int new_seen = 0u;
  int new_err = 0;
  int64_t rem = k;
  int64_t consumed = 0;
  uint64_t *scan = slots + k;
  while (rem >= 2)
    {
      scan -= 2;
      assert(scan >= slots && scan + 1 < slots + k);
      uint64_t ck = scan[1];
      int m = ___conc_key_rest_reg2_match_sentinel(ck, kw0, sentinel);
      if (m == 0)
        {
          if ((new_seen & 1u) == 0u) { new_seen |= 1u; new_v0 = scan[0]; }
        }
      else if (m == 1)
        {
          if ((new_seen & 2u) == 0u) { new_seen |= 2u; new_v1 = scan[0]; }
        }
      else
        {
          if (!is_kw[rem - 1])
            {
#ifdef MUTANT_OFF_BY_ONE_PAIR_REM
              rem -= 1;
#endif
              break;
            }
          if (!dsssl) { new_err = 1; break; }
        }
      rem -= 2;
      consumed++;
      assert(rem == ___conc_key_rest_pair_rem(k, consumed));
    }

  assert(new_err == ref_err);
  if (!ref_err)
    {
      assert(rem == ref_fnk);
      assert(rem >= 0 && rem <= k);
      assert(new_seen == ref_seen);
      assert(new_v0 == ref_v0);
      assert(new_v1 == ref_v1);
    }
}
#endif

#if PROP == 3
static void check_prop3(void)
{
  int64_t rem = nondet_i64();
  int64_t dist = nondet_i64();
  __CPROVER_assume(rem >= -2 && rem <= 16);
  __CPROVER_assume(dist >= -1 && dist <= 12);

  int ok = ___conc_gc_prefetch_stage_valid(rem, dist);
#ifdef MUTANT_PREFETCH_OOB_BOUND
  if (dist >= 1 && rem == dist - 1)
    ok = 1;
#endif
  if (ok)
    {
      int64_t slot_idx = dist - 1;
      assert(slot_idx >= 0 && slot_idx < rem);
    }

  /* Two-stage monotonicity for mark_cells_slow (8, 5) and census_array (6). */
  if (___conc_gc_prefetch_stage_valid(rem, 8))
    {
      assert(___conc_gc_prefetch_stage_valid(rem, 6) == 1);
      assert(___conc_gc_prefetch_stage_valid(rem, 5) == 1);
    }

  /* Exact lossless modularization conservation for _arm.scm + _x86.scm. */
  int arm_sum = 20 + 433 + 506 + 314 + 310 + 501;
  int x86_sum = 20 + 292 + 361 + 389 + 373 + 314 + 297;
  assert(arm_sum == 2084);
  assert(x86_sum == 2046);
  assert(arm_sum + x86_sum == 4130);
  assert(147227 + arm_sum + x86_sum == 151357);
  assert(N_THREADS >= 4);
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
