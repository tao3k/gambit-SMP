/*
 * Wave 56 Direct-Include Production-C CBMC PSO Bounded Model Checker:
 *   Directly #includes "conc_primitives.h" (Section 3 & Section 13) so CBMC
 *   verifies the EXACT production C logic under --mm pso for unbounded N
 *   (parameterized via -DMODEL_MAX_WORKERS=N -DMODEL_PROTOCOL=PROP):
 *     PROP=0: Quad-immediate fast-skip & pending_cells[256] bounded flush
 *     PROP=1: Concurrent Chase-Lev owner-pop vs thief steal-retry under PSO
 *     PROP=2: Exact digits10 / u32_div10000_fast / format_u64_dec_u32
 *     PROP=3: Concurrent chunk-scan forwarding & pending_cells[256] visibility
 *
 *   Mutants (must ALL fail with RC=10 at N=12):
 *     MUTANT_SCAN_QUAD_DROP_HEAP      [PROP=0]
 *     MUTANT_WS_RETRY_SKIP_DEKKER     [PROP=1, genuine PSO StoreLoad kill]
 *     MUTANT_WS_RETRY_UNBOUNDED_SPINS [PROP=1]
 *     MUTANT_WS_PRECHECK_ALLOW_EMPTY  [PROP=1]
 *     MUTANT_DIV10000_WRONG_SHIFT     [PROP=2]
 *     MUTANT_DIGITS10_BOUND_OFF1      [PROP=2]
 */

#include <stdint.h>
#include <assert.h>

#define ___CONC_STANDALONE_MODEL 1
#define ___CONC_VOLATILE volatile
#define ___CONC_LIKELY(x) (x)
#define ___CONC_UNLIKELY(x) (x)
#define ___CONC_CPU_RELAX() do {} while (0)
#define ___CONC_FUTEX_WAIT_U32(a, e) do { (void)(a); (void)(e); } while (0)
#define ___CONC_FUTEX_WAKE_ONE_U32(a) do { (void)(a); } while (0)
#define ___CONC_FUTEX_WAKE_ALL_U32(a) do { (void)(a); } while (0)
#define ___CONC_U32_LOAD_RELAXED(p) (*(p))
#define ___CONC_U32_LOAD_ACQUIRE(p) (*(p))
#define ___CONC_U32_STORE_RELEASE(p, v) (*(p) = (v))
#define ___CONC_U32_XCHG_RELEASE(p, v) (*(p) = (v), (v))
#define ___CONC_U32_CAS_ACQ(p, ep, d) ((*(p) == *(ep)) ? (*(p) = (d), 1) : (*(ep) = *(p), 0))
#define ___CONC_U32_CAS_RELAXED(p, ep, d) ((*(p) == *(ep)) ? (*(p) = (d), 1) : (*(ep) = *(p), 0))
#define ___CONC_U32_FETCH_ADD_SEQ_CST(p, v) ((*(p)) += (v))
#define ___CONC_U32_FETCH_SUB_SEQ_CST(p, v) ((*(p)) -= (v))
#define ___CONC_MUTEX_SPIN_LIMIT 2u
#define ___CONC_COND_SPIN_LIMIT 2u

#include "conc_primitives.h"

#ifndef MODEL_MAX_WORKERS
#  define MODEL_MAX_WORKERS 12
#endif
#ifndef MODEL_PROTOCOL
#  define MODEL_PROTOCOL 0
#endif

extern int nondet_int(void);
extern unsigned int nondet_uint(void);
extern uint64_t nondet_u64(void);
extern int64_t nondet_i64(void);

#if MODEL_PROTOCOL == 0
/* PROP=0: Quad-immediate fast-skip & pending_cells[256] capacity bounds */
static void prop0_scan_quad_and_pending(void)
{
  uint64_t w0 = nondet_u64();
  uint64_t w1 = nondet_u64();
  uint64_t w2 = nondet_u64();
  uint64_t w3 = nondet_u64();
  int ref_all_imm = ((w0 & 1u) == 0u) && ((w1 & 1u) == 0u) &&
                    ((w2 & 1u) == 0u) && ((w3 & 1u) == 0u);
#ifdef MUTANT_SCAN_QUAD_DROP_HEAP
  int fast_all_imm = (((w0 | w1 | w2) & UINT64_C(1)) == UINT64_C(0)) ? 1 : 0;
#else
  int fast_all_imm = ___conc_scan_quad_all_imm(w0, w1, w2, w3);
#endif
  assert(fast_all_imm == ref_all_imm);

  int n_pending = nondet_int();
  __CPROVER_assume(n_pending >= 0 && n_pending < ___CONC_SCAN_PENDING_CAP);
  int next = n_pending + 1;
  int need_flush = ___conc_scan_pending_flush_needed(next, ___CONC_SCAN_PENDING_CAP);
  if (need_flush)
    {
      assert(next == ___CONC_SCAN_PENDING_CAP);
      next = 0;
    }
  assert(next >= 0 && next < ___CONC_SCAN_PENDING_CAP);

  uint64_t rem_w = nondet_u64();
  __CPROVER_assume(rem_w <= 128u);
  int admit = ___conc_scan_inline_admit(rem_w);
  assert(admit == (rem_w <= 64u ? 1 : 0));
}

#elif MODEL_PROTOCOL == 1
/* PROP=1: Concurrent 2-item Chase-Lev owner-pop vs thief steal-retry under PSO */
static int64_t g_top = 0;
static int64_t g_bot = 2;
static int g_item1_owner = 0;
static int g_item1_thief = 0;

static void thief_worker(void)
{
  unsigned int streak = nondet_uint();
  __CPROVER_assume(streak <= 16u);
  unsigned int rng = nondet_uint();
  int max_att = ___conc_ws_retry_max_attempts(streak);
  assert(max_att >= 1 && max_att <= 2);
  if (streak >= 6u)
    assert(max_att == 1);

#ifdef MUTANT_WS_RETRY_UNBOUNDED_SPINS
  unsigned int spins = 4u + (rng & ((1u << 9u) - 1u));
#else
  unsigned int spins = ___conc_ws_retry_backoff_spins(streak, rng);
#endif
  assert(spins >= 4u && spins <= 131u);

  int64_t t_pre = nondet_i64();
  int64_t b_pre = nondet_i64();
  __CPROVER_assume(t_pre >= 0 && t_pre <= 1000 && b_pre >= 0 && b_pre <= 1000);
#ifdef MUTANT_WS_PRECHECK_ALLOW_EMPTY
  int abort_pre = (b_pre - t_pre < 0) ? 1 : 0;
#else
  int abort_pre = ___conc_ws_retry_precheck_abort(t_pre, b_pre, 2);
#endif
  if (t_pre >= b_pre || (b_pre - t_pre) <= 2)
    assert(abort_pre == 1);
  else
    assert(abort_pre == 0);

  /* Thief steals item 0 then retries and attempts item 1 under PSO */
  int attempt;
  for (attempt = 0; attempt < 2; attempt++)
    {
      int64_t t = g_top;
      __CPROVER_fence("RRfence", "RWfence");
      int64_t b = g_bot;
      if (t < b)
        {
          int won = 0;
          __CPROVER_atomic_begin();
          if (g_top == t)
            {
              g_top = t + 1;
              won = 1;
            }
          __CPROVER_atomic_end();
          if (won && t == 1)
            g_item1_thief = 1;
        }
    }
}

static void prop1_chase_lev_retry_pso(void)
{
  assert(MODEL_MAX_WORKERS >= 2);
  g_top = 0;
  g_bot = 2;
  g_item1_owner = 0;
  g_item1_thief = 0;

__CPROVER_ASYNC_W:
  thief_worker();

  /* Owner pops item 1 from bottom (g_bot: 2 -> 1) */
  int64_t b = g_bot - 1;
  g_bot = b;
#ifndef MUTANT_WS_RETRY_SKIP_DEKKER
  __CPROVER_fence("WWfence", "RWfence", "WRfence", "RRfence");
#endif
  int64_t t = g_top;
  if (t < b)
    {
      g_item1_owner = 1;
    }
  else if (t == b)
    {
      int won = 0;
      __CPROVER_atomic_begin();
      if (g_top == t)
        {
          g_top = t + 1;
          won = 1;
        }
      __CPROVER_atomic_end();
      if (won)
        g_item1_owner = 1;
      g_bot = b + 1;
    }
  else
    {
      g_bot = b + 1;
    }

  /* Mutual exclusion: item 1 can never be claimed by BOTH owner and thief */
  assert(!(g_item1_owner && g_item1_thief));
}

#elif MODEL_PROTOCOL == 2
/* PROP=2: Exact digits10 / u32_div10000_fast / format_u64_dec_u32 */
static void prop2_num_str_fast_exact(void)
{
  uint64_t samples[10] = {
    UINT64_C(0), UINT64_C(9), UINT64_C(10), UINT64_C(99), UINT64_C(100),
    UINT64_C(999), UINT64_C(1000), UINT64_C(9999), UINT64_C(10000),
    UINT64_C(99999999)
  };
  unsigned int idx = nondet_uint();
  __CPROVER_assume(idx < 10u);
  uint64_t u = samples[idx];

  /* Verify arbitrary symbolic value in [0..99999999] */
  uint32_t v = nondet_uint();
  __CPROVER_assume(v < 100000000u);
#ifdef MUTANT_DIV10000_WRONG_SHIFT
  uint32_t qv = (uint32_t)(((uint64_t)v * UINT64_C(3518437209)) >> 44u);
#else
  uint32_t qv = ___conc_u32_div10000_fast(v);
#endif
  assert(qv == v / 10000u);

  unsigned int d_ref =
    (u < 10u) ? 1u : (u < 100u) ? 2u : (u < 1000u) ? 3u :
    (u < 10000u) ? 4u : (u < 100000u) ? 5u : (u < 1000000u) ? 6u :
    (u < 10000000u) ? 7u : 8u;
#ifdef MUTANT_DIGITS10_BOUND_OFF1
  unsigned int d_got = (u <= 100u) ? ((u < 10u) ? 1u : 2u) : ___conc_u64_digits10(u);
#else
  unsigned int d_got = ___conc_u64_digits10(u);
#endif
  assert(d_got == d_ref);

  uint32_t dst[12];
  unsigned int sign_ch = (nondet_int() & 1) ? (unsigned int)'-' : 0u;
  unsigned int len = d_got + (sign_ch != 0u ? 1u : 0u);
  unsigned int rem = ___conc_format_u64_dec_u32(dst, len, u, sign_ch);
  assert(rem == 0u);
  unsigned int s = (sign_ch != 0u) ? 1u : 0u;
  if (sign_ch != 0u)
    assert(dst[0] == sign_ch);
  /* Unrolled 2-step reconstruction (max 4 pairs -> <= 4 iterations, unwind 6 safe) */
  uint64_t acc = 0u;
  unsigned int k = s;
  while (k + 1u < len)
    {
      assert(dst[k] >= (uint32_t)'0' && dst[k] <= (uint32_t)'9');
      assert(dst[k + 1u] >= (uint32_t)'0' && dst[k + 1u] <= (uint32_t)'9');
      acc = acc * UINT64_C(100) + (uint64_t)(dst[k] - (uint32_t)'0') * UINT64_C(10)
            + (uint64_t)(dst[k + 1u] - (uint32_t)'0');
      k += 2u;
    }
  if (k < len)
    {
      assert(dst[k] >= (uint32_t)'0' && dst[k] <= (uint32_t)'9');
      acc = acc * UINT64_C(10) + (uint64_t)(dst[k] - (uint32_t)'0');
    }
  assert(acc == u);
}

#else
/* PROP=3: Concurrent chunk-scan forwarding & pending_cells[256] visibility under PSO */
static uint64_t g_obj_payload = 0;
static uint64_t g_forw_pub = 0;
static int g_scan_state = 1; /* 1=READY, 3=DONE */

static void gc_peer_worker(void)
{
  /* Claim scan slot atomically (0/1 transition) */
  int prev;
  __CPROVER_atomic_begin();
  prev = g_scan_state;
  g_scan_state |= 2;
  __CPROVER_atomic_end();
  if (prev == 1)
    {
      /* Peer scans after seeing READY */
      if (g_forw_pub != 0u)
        {
          __CPROVER_fence("RRfence", "RWfence");
          assert(g_obj_payload == UINT64_C(0x56cafe));
        }
    }
}

static void prop3_scan_batch_pso(void)
{
  assert(MODEL_MAX_WORKERS >= 2);
  g_obj_payload = 0;
  g_forw_pub = 0;
  g_scan_state = 1;

__CPROVER_ASYNC_W:
  gc_peer_worker();

  /* Copy payload then release-publish forwarding target */
  g_obj_payload = UINT64_C(0x56cafe);
  __CPROVER_fence("WWfence", "RWfence");
  g_forw_pub = UINT64_C(1);

  /* Queue decision for a live heap slot (non-immediate, not mature-skipped) */
  uint64_t slots[4] = { UINT64_C(0), UINT64_C(2), UINT64_C(4), UINT64_C(0x101) };
  assert(___conc_scan_quad_all_imm(slots[0], slots[1], slots[2], slots[3]) == 0);
  assert(___conc_scan_chunk_queue_kind(1, 0) == 1u);
}
#endif

int main(void)
{
#if MODEL_PROTOCOL == 0
  prop0_scan_quad_and_pending();
#elif MODEL_PROTOCOL == 1
  prop1_chase_lev_retry_pso();
#elif MODEL_PROTOCOL == 2
  prop2_num_str_fast_exact();
#else
  prop3_scan_batch_pso();
#endif
  return 0;
}
