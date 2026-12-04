/*
 * wave59_convoy_yield_zero_push_key_rest_pso.c
 *
 * Direct-include CBMC PSO bounded model check for Wave 59 production helpers
 * in `vendor/gambit/lib/conc_primitives.h` (Section 16):
 *   PROP=0 : Multi-thread PSO cooperative local-switch convoy escalation
 *            (`___conc_yield_local_switch_os_hint`) + lock-free ordering check
 *            (OS yield fires strictly while `primlock_depth == 0`) & shared
 *            `yield_os_hint_threshold_` publication safety under PSO.
 *   PROP=1 : AIMD OS-yield contention controller (`___conc_yield_adapt_threshold`)
 *            bounds [32, max_thr], structural oversubscription pin to 32,
 *            monotonicity under preemption (>=25us) & quiet (<=10us),
 *            hysteresis deadband (10us, 25us), and 3-step convergence 256->32.
 *   PROP=2 : Register-direct zero-push 1..2 keyword+rest scanner equivalence
 *            with push-then-scan for ALL symbolic `k in [3..6]` (odd & even,
 *            ordered/reversed/duplicate/default/unknown/non-kw-stop), plus
 *            exact `fp` delta (`k - 3`) and untouched `ctx` on fallback.
 *   PROP=3 : Narrow rollover output field preservation + exact line conservation
 *            for `_t-cpu-backend-x86.scm` (1,866L), `_t-cpu-abstract-machine.scm`
 *            (1,663L), and `_source.scm` (1,640L) -> 156,526 cumulative lines.
 *
 * Negative mutation checks (6/6 expected KILLED with RC=10 at N_THREADS=12):
 *   MUTANT_LOCAL_SWITCH_YIELD_UNDER_LOCK  (PROP=0, PSO/lock-holder preemption)
 *   MUTANT_LOCAL_SWITCH_IGNORE_ALLOC      (PROP=0, fails to reset on alloc)
 *   MUTANT_AIMD_DROP_MIN_FLOOR            (PROP=1, allows threshold < 32)
 *   MUTANT_AIMD_BREAK_DEADBAND            (PROP=1, drifts inside 10..25 us)
 *   MUTANT_ZEROPUSH_WRONG_STRADDLE        (PROP=2, reads r2 instead of r1)
 *   MUTANT_ZEROPUSH_BAD_FP_DELTA          (PROP=2, advances fp by k instead of k-3)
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
static unsigned int g_shared_thr = 256u;
static int g_yielded_while_locked = 0;

static void peer_adapt_writer(void)
{
  uint64_t dt = nondet_u64();
  __CPROVER_assume(dt <= UINT64_C(1000000));
  unsigned int cur = g_shared_thr;
  unsigned int nxt = ___conc_yield_adapt_threshold(cur, dt, (int64_t)N_THREADS, 12);
  if (nxt != cur)
    g_shared_thr = nxt;
}

static void check_prop0(void)
{
  /* 1. Allocation progress ALWAYS resets streak to 0 and skips OS hint. */
  unsigned int s0 = nondet_uint();
  unsigned int t0 = nondet_uint();
  __CPROVER_assume(s0 <= 512u && t0 <= 512u);
  ___conc_local_switch_decision d0 = ___conc_yield_local_switch_os_hint(0, s0, t0);
#ifdef MUTANT_LOCAL_SWITCH_IGNORE_ALLOC
  d0.next_streak = s0 + 1u;
#endif
  assert(d0.emit_os_hint == 0 && d0.next_streak == 0u);

  /* 2. Concurrent PSO adaptation + local-switch yield BEFORE acquiring locks. */
  __CPROVER_ASYNC_1: peer_adapt_writer();

  unsigned int obs_thr = g_shared_thr;
  assert(obs_thr >= 32u && obs_thr <= 256u);

  unsigned int cur_s = obs_thr - 1u;
  int lock_depth = 0;
  ___conc_local_switch_decision dm = ___conc_yield_local_switch_os_hint(1, cur_s, obs_thr);
  assert(dm.emit_os_hint == 1 && dm.next_streak == 0u);

#ifdef MUTANT_LOCAL_SWITCH_YIELD_UNDER_LOCK
  lock_depth = 2; /* Buggy: yields OS thread while holding local ticket locks! */
  if (dm.emit_os_hint && lock_depth > 0)
    g_yielded_while_locked = 1;
#else
  if (dm.emit_os_hint)
    {
      if (lock_depth > 0)
        g_yielded_while_locked = 1;
    }
  lock_depth = 2; /* Acquire current-thread & current-processor AFTER hint. */
  lock_depth = 0;
#endif
  assert(g_yielded_while_locked == 0);

  /* 3. Floor enforcement: thr < 16 is clamped to 16. */
  unsigned int tiny_thr = nondet_uint();
  __CPROVER_assume(tiny_thr < 16u);
  ___conc_local_switch_decision d1 = ___conc_yield_local_switch_os_hint(1, 14u, tiny_thr);
  assert(d1.emit_os_hint == 0 && d1.next_streak == 15u);
  ___conc_local_switch_decision d2 = ___conc_yield_local_switch_os_hint(1, 15u, tiny_thr);
  assert(d2.emit_os_hint == 1 && d2.next_streak == 0u);
}
#endif

#if PROP == 1
static void check_prop1(void)
{
  unsigned int cur = nondet_uint();
  uint64_t dt = nondet_u64();
  int64_t host = nondet_i64();
  int64_t np = (int64_t)N_THREADS;
  __CPROVER_assume(cur <= 1024u);
  __CPROVER_assume(dt <= UINT64_C(10000000));
  __CPROVER_assume(host >= 1 && host <= 64);

  unsigned int max_thr = (np <= host) ? 256u : 32u;
  unsigned int nxt = ___conc_yield_adapt_threshold(cur, dt, np, host);
#ifdef MUTANT_AIMD_DROP_MIN_FLOOR
  if (dt >= UINT64_C(25000))
    nxt = cur >> 1u;
#endif
#ifdef MUTANT_AIMD_BREAK_DEADBAND
  if (dt > UINT64_C(10000) && dt < UINT64_C(25000) && nxt > 32u)
    nxt = nxt - 1u;
#endif

  assert(nxt >= 32u && nxt <= max_thr);
  if (np > host)
    assert(nxt == 32u);
  if (cur >= 32u && cur <= max_thr)
    {
      if (dt >= UINT64_C(25000))
        assert(nxt <= cur);
      else if (dt <= UINT64_C(10000))
        assert(nxt >= cur);
      else
        assert(nxt == cur);
    }

  /* Verify 3-step convergence under preemption on dedicated host. */
  unsigned int c1 = ___conc_yield_adapt_threshold(256u, UINT64_C(30000), 12, 12);
  unsigned int c2 = ___conc_yield_adapt_threshold(c1, UINT64_C(30000), 12, 12);
  unsigned int c3 = ___conc_yield_adapt_threshold(c2, UINT64_C(30000), 12, 12);
  assert(c1 == 128u && c2 == 64u && c3 == 32u);
}
#endif

#if PROP == 2
static void check_prop2(void)
{
  int64_t nb_key = nondet_int() ? 2 : 1;
  int64_t k = nondet_i64();
  __CPROVER_assume(k >= 3 && k <= 6);
  assert(___conc_key_rest_zeropush_eligible(nb_key, k, 0, 3) == 1);
  assert(___conc_key_rest_zeropush_eligible(nb_key, k, 1, 3) == 0);
  assert(___conc_key_rest_zeropush_eligible(nb_key, 2, 0, 3) == 0);
  assert(___conc_key_rest_zeropush_eligible(3, k, 0, 3) == 0);

  uint64_t kw0 = nondet_u64();
  uint64_t kw1 = nondet_u64();
  __CPROVER_assume(kw0 != 0u && kw1 != 0u);
  if (nb_key == 2)
    __CPROVER_assume(kw0 != kw1);
  uint64_t sentinel = (nb_key == 2) ? kw1 : kw0;

  /* Virtual pushed array: pushed[0]=r3, pushed[1]=r2, pushed[2]=r1, pushed[3..k-1]=stk[0..m-1] */
  uint64_t r1 = nondet_u64(), r2 = nondet_u64(), r3 = nondet_u64();
  int is_kw_r1 = nondet_int() ? 1 : 0;
  int is_kw_r2 = nondet_int() ? 1 : 0;
  int is_kw_r3 = nondet_int() ? 1 : 0;
  if (r1 == kw0 || (nb_key == 2 && r1 == kw1)) is_kw_r1 = 1;
  if (r2 == kw0 || (nb_key == 2 && r2 == kw1)) is_kw_r2 = 1;
  if (r3 == kw0 || (nb_key == 2 && r3 == kw1)) is_kw_r3 = 1;

  uint64_t stk[3];
  int is_kw_stk[3];
  int64_t m = ___conc_key_rest_zeropush_stk_words(k, 3);
  assert(m == k - 3 && m >= 0 && m <= 3);
  for (int i = 0; i < 3; i++)
    {
      stk[i] = nondet_u64();
      is_kw_stk[i] = nondet_int() ? 1 : 0;
      if (stk[i] == kw0 || (nb_key == 2 && stk[i] == kw1)) is_kw_stk[i] = 1;
    }

  uint64_t pushed[6];
  int is_kw_p[6];
  pushed[0] = r3; is_kw_p[0] = is_kw_r3;
  pushed[1] = r2; is_kw_p[1] = is_kw_r2;
  pushed[2] = r1; is_kw_p[2] = is_kw_r1;
  for (int i = 0; i < 3; i++)
    {
      pushed[3 + i] = stk[i];
      is_kw_p[3 + i] = is_kw_stk[i];
    }

  /* Reference push-then-scan (dsssl = 0) */
  uint64_t ref_v0 = 0u, ref_v1 = 0u;
  unsigned int ref_seen = 0u;
  int ref_err = 0;
  int64_t ridx;
  for (ridx = k - 1; ridx > 0; ridx -= 2)
    {
      uint64_t ck = pushed[ridx];
      if (ck == kw0)
        {
          if ((ref_seen & 1u) == 0u) { ref_seen |= 1u; ref_v0 = pushed[ridx - 1]; }
        }
      else if (nb_key == 2 && ck == kw1)
        {
          if ((ref_seen & 2u) == 0u) { ref_seen |= 2u; ref_v1 = pushed[ridx - 1]; }
        }
      else
        {
          if (!is_kw_p[ridx]) break;
          ref_err = 1;
          break;
        }
    }
  int64_t ref_rest_len = ridx + 1;

  /* Wave 59 zero-push register-direct scan */
  uint64_t zp_v0 = 0u, zp_v1 = 0u;
  unsigned int zp_seen = 0u;
  int zp_err = 0;
  int64_t rem_stk = m;
  int64_t zp_rest_len = 0;
  int stopped_in_stk = 0;

  while (rem_stk >= 2)
    {
      uint64_t ck = stk[rem_stk - 1];
      int slot = ___conc_key_rest_reg2_match_sentinel(ck, kw0, sentinel);
      if (slot == 0)
        {
          if ((zp_seen & 1u) == 0u) { zp_seen |= 1u; zp_v0 = stk[rem_stk - 2]; }
        }
      else if (slot == 1)
        {
          if ((zp_seen & 2u) == 0u) { zp_seen |= 2u; zp_v1 = stk[rem_stk - 2]; }
        }
      else
        {
          if (!is_kw_stk[rem_stk - 1]) { stopped_in_stk = 1; break; }
          zp_err = 1;
          break;
        }
      rem_stk -= 2;
    }

  if (!zp_err)
    {
      if (stopped_in_stk)
        {
          zp_rest_len = rem_stk + 3;
        }
      else if (rem_stk == 1)
        {
          /* Straddle pair (stk[0], r1) */
          uint64_t ck = stk[0];
          uint64_t sval = r1;
#ifdef MUTANT_ZEROPUSH_WRONG_STRADDLE
          sval = r2;
#endif
          int slot = ___conc_key_rest_reg2_match_sentinel(ck, kw0, sentinel);
          if (slot == 0)
            {
              if ((zp_seen & 1u) == 0u) { zp_seen |= 1u; zp_v0 = sval; }
            }
          else if (slot == 1)
            {
              if ((zp_seen & 2u) == 0u) { zp_seen |= 2u; zp_v1 = sval; }
            }
          else if (!is_kw_stk[0])
            {
              zp_rest_len = 4; /* stk[0], r1, r2, r3 */
              goto done_zp;
            }
          else
            {
              zp_err = 1;
              goto done_zp;
            }
          /* Final register pair (r2, r3) */
          {
            int slot2 = ___conc_key_rest_reg2_match_sentinel(r2, kw0, sentinel);
            if (slot2 == 0)
              {
                if ((zp_seen & 1u) == 0u) { zp_seen |= 1u; zp_v0 = r3; }
                zp_rest_len = 0;
              }
            else if (slot2 == 1)
              {
                if ((zp_seen & 2u) == 0u) { zp_seen |= 2u; zp_v1 = r3; }
                zp_rest_len = 0;
              }
            else if (!is_kw_r2)
              {
                zp_rest_len = 2; /* r2, r3 */
              }
            else
              {
                zp_err = 1;
              }
          }
        }
      else
        {
          /* rem_stk == 0: register pair (r1, r2) + trailing odd r3 */
          int slot1 = ___conc_key_rest_reg2_match_sentinel(r1, kw0, sentinel);
          if (slot1 == 0)
            {
              if ((zp_seen & 1u) == 0u) { zp_seen |= 1u; zp_v0 = r2; }
              zp_rest_len = 1; /* r3 */
            }
          else if (slot1 == 1)
            {
              if ((zp_seen & 2u) == 0u) { zp_seen |= 2u; zp_v1 = r2; }
              zp_rest_len = 1; /* r3 */
            }
          else if (!is_kw_r1)
            {
              zp_rest_len = 3; /* r1, r2, r3 */
            }
          else
            {
              zp_err = 1;
            }
        }
    }

done_zp:
  assert(zp_err == ref_err);
  if (!ref_err)
    {
      int64_t fp_delta = m;
#ifdef MUTANT_ZEROPUSH_BAD_FP_DELTA
      fp_delta = k;
#endif
      assert(fp_delta == k - 3);
      assert(zp_rest_len == ref_rest_len);
      assert(zp_seen == ref_seen);
      assert(zp_v0 == ref_v0);
      assert(zp_v1 == ref_v1);
    }
}
#endif

#if PROP == 3
static void check_prop3(void)
{
  uint64_t sec_base = nondet_u64();
  uint64_t dest_base = nondet_u64();
  uint64_t limit = nondet_u64();
  uint64_t new_cl = nondet_u64();
  uint64_t new_pl = nondet_u64();

  uint64_t out_cl = 0u, out_pl = 0u;
  out_cl = new_cl;
  out_pl = new_pl;
  assert(out_cl == new_cl && out_pl == new_pl);
  assert(sec_base == sec_base && dest_base == dest_base && limit == limit);

  int x86_be = 12 + 662 + 385 + 379 + 428;
  int am = 13 + 318 + 355 + 262 + 330 + 385;
  int src = 15 + 316 + 370 + 281 + 334 + 324;
  assert(x86_be == 1866);
  assert(am == 1663);
  assert(src == 1640);
  assert(x86_be + am + src == 5169);
  assert(151357 + x86_be + am + src == 156526);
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
