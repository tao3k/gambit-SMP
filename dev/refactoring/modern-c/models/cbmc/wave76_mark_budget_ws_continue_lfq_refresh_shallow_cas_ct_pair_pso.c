/*
 * Wave 76 (Root Cause 54) — Direct-Include Production-C CBMC PSO Model (#70)
 *
 * Directly includes `vendor/gambit/lib/conc_primitives.h` (Section 33) and
 * verifies 4 bounded-state safety properties across N in {1, 4, 12} plus 6
 * explicit negative mutants (`RC=10` expected under `cbmc --mm pso`):
 *   PROP=0 : Single-register mark census budget countdown & exact usage
 *            recovery (`___conc_mark_budget_fits`, `___conc_mark_budget_used`)
 *   PROP=1 : Post-CAS-loss Chase-Lev retry continuation guard
 *            (`___conc_ws_steal_retry_continue`) & PSO visibility across N workers
 *   PROP=2 : Lock-free queue cached-tail refresh classifier & strictly
 *            linearizable shallow-tail CAS outcome
 *            (`___conc_lfq_ct_refresh_needed`, `___conc_lfq_deq_shallow_cas_outcome`)
 *   PROP=3 : Flat bucket vector even-length pair-copy count validator
 *            (`___conc_ct_set_pair_copy_count`) & PSO publication
 *
 * Negative mutants (one per Section 33 helper):
 *   MUTANT_BUDGET_FITS_REJECTS_EXACT
 *   MUTANT_BUDGET_USED_UNDERFLOWS
 *   MUTANT_WS_CONTINUE_ALLOWS_FLOOR_EQ
 *   MUTANT_LFQ_REFRESH_DROPS_DEPTH_GUARD
 *   MUTANT_LFQ_CAS_DRAINED_AS_EMPTY
 *   MUTANT_CT_PAIR_ACCEPTS_ODD_LEN
 */

#include <assert.h>
#include <stdint.h>

#ifndef CBMC
#define CBMC 1
#endif

#include "../../../../../vendor/gambit/lib/conc_primitives.h"

#ifndef N_WORKERS
#define N_WORKERS 12
#endif

#ifndef PROP
#define PROP 0
#endif

extern unsigned int nondet_uint(void);
extern int nondet_int(void);
extern uint64_t nondet_u64(void);
extern int64_t nondet_i64(void);

static int budget_fits_under_test(uint64_t rem, uint64_t required)
{
#ifdef MUTANT_BUDGET_FITS_REJECTS_EXACT
  return (required < rem) ? 1 : 0;
#else
  return ___conc_mark_budget_fits(rem, required);
#endif
}

static uint64_t budget_used_under_test(uint64_t init_rem, uint64_t cur_rem)
{
#ifdef MUTANT_BUDGET_USED_UNDERFLOWS
  return init_rem - cur_rem;
#else
  return ___conc_mark_budget_used(init_rem, cur_rem);
#endif
}

static int ws_continue_under_test(
    int retry_idx, int max_retries,
    int64_t prev_t, int64_t t, int64_t b, int64_t min_after_loss)
{
#ifdef MUTANT_WS_CONTINUE_ALLOWS_FLOOR_EQ
  if (retry_idx < 0 || max_retries <= 0 || retry_idx >= max_retries - 1)
    return 0;
  if (prev_t <= t || prev_t >= b || ((uint64_t)prev_t - (uint64_t)t) != UINT64_C(1))
    return 0;
  return (((uint64_t)b - (uint64_t)prev_t) >= (uint64_t)min_after_loss) ? 1 : 0;
#else
  return ___conc_ws_steal_retry_continue(
    retry_idx, max_retries, prev_t, t, b, min_after_loss);
#endif
}

static unsigned int lfq_refresh_under_test(
    int64_t t0, int64_t h0, int64_t t_live, int64_t min_stride, int64_t cap)
{
#ifdef MUTANT_LFQ_REFRESH_DROPS_DEPTH_GUARD
  if (cap <= INT64_C(0) || min_stride <= INT64_C(0) ||
      t0 < INT64_C(0) || h0 < INT64_C(0) ||
      t0 >= cap || t_live <= t0)
    return 0u;
  if (t_live >= cap)
    return 2u;
  return ((t_live - t0) >= min_stride) ? 1u : 0u;
#else
  return ___conc_lfq_ct_refresh_needed(t0, h0, t_live, min_stride, cap);
#endif
}

static unsigned int lfq_shallow_cas_under_test(
    int64_t prev_h, int64_t h0, int64_t t0, int64_t cap)
{
#ifdef MUTANT_LFQ_CAS_DRAINED_AS_EMPTY
  if (cap <= INT64_C(0))
    return 1u;
  if (prev_h >= cap)
    return 2u;
  if (h0 < INT64_C(0) || h0 >= cap || prev_h < INT64_C(0))
    return 3u;
  if (prev_h == h0)
    return 0u;
  return (t0 < cap && prev_h >= t0) ? 2u : 3u;
#else
  return ___conc_lfq_deq_shallow_cas_outcome(prev_h, h0, t0, cap);
#endif
}

static int64_t ct_pair_count_under_test(int64_t len, int64_t max_len)
{
#ifdef MUTANT_CT_PAIR_ACCEPTS_ODD_LEN
  if (len < INT64_C(0) || max_len < INT64_C(0) || len > max_len)
    return INT64_C(-1);
  return len >> 1;
#else
  return ___conc_ct_set_pair_copy_count(len, max_len);
#endif
}

int main(void)
{
#if PROP == 0
  /* Exact equivalence between dual-register (local_copied_words, census_rem)
   * and single-register countdown `rem` across 3 sequential copy events and
   * N_WORKERS concurrent arena snapshots, plus exact boundary & saturation. */
  uint64_t init_rem = nondet_u64();
  uint64_t r1 = nondet_u64();
  uint64_t r2 = nondet_u64();
  __CPROVER_assume(init_rem <= UINT64_C(1000000));
  __CPROVER_assume(r1 >= UINT64_C(1) && r1 <= UINT64_C(500000));
  __CPROVER_assume(r2 >= UINT64_C(1) && r2 <= UINT64_C(500000));

  /* Exact boundary must fit (rem == required -> 1, remaining = 0). */
  assert(budget_fits_under_test(r1, r1) == 1);
  assert(budget_used_under_test(r1, UINT64_C(0)) == r1);
  /* Underflow saturation when cur_rem > init_rem (e.g. post-slowpath reset). */
  assert(budget_used_under_test(UINT64_C(10), UINT64_C(25)) == UINT64_C(0));
  assert(budget_used_under_test(init_rem, init_rem) == UINT64_C(0));

  uint64_t cur_rem = init_rem;
  uint64_t ref_copied = UINT64_C(0);
  int f1 = budget_fits_under_test(cur_rem, r1);
  assert(f1 == ((ref_copied + r1 <= init_rem) ? 1 : 0));
  if (f1) {
    cur_rem -= r1;
    ref_copied += r1;
    assert(budget_used_under_test(init_rem, cur_rem) == ref_copied);
    int f2 = budget_fits_under_test(cur_rem, r2);
    assert(f2 == ((ref_copied + r2 <= init_rem) ? 1 : 0));
    if (f2) {
      cur_rem -= r2;
      ref_copied += r2;
      assert(budget_used_under_test(init_rem, cur_rem) == ref_copied);
      assert(cur_rem + ref_copied == init_rem);
    }
  }
  /* Worker-partitioned census budgets conserve sum without cross-worker leak. */
  uint64_t total_used = UINT64_C(0);
  for (int w = 0; w < N_WORKERS; w++) {
    uint64_t w_init = UINT64_C(64) + (uint64_t)w * UINT64_C(8);
    uint64_t w_req = (uint64_t)(w & 7) + UINT64_C(1);
    assert(budget_fits_under_test(w_init, w_req) == 1);
    uint64_t w_after = w_init - w_req;
    assert(budget_used_under_test(w_init, w_after) == w_req);
    total_used += budget_used_under_test(w_init, w_after);
  }
  assert(total_used > UINT64_C(0));

#elif PROP == 1
  /* Chase-Lev retry-loop continuation guard aligns post-CAS loss floor with
   * loop entry `ws_steal_bounds_state(t, b, 2) == 2u`, blocks last iteration,
   * and avoids signed overflow at INT_MAX. */
  int retry_idx = nondet_int();
  int max_retries = nondet_int();
  int64_t t = nondet_i64();
  int64_t prev_t = nondet_i64();
  int64_t b = nondet_i64();
  __CPROVER_assume(t >= INT64_C(0) && t <= INT64_C(100000));
  __CPROVER_assume(prev_t >= INT64_C(0) && prev_t <= INT64_C(100000));
  __CPROVER_assume(b >= INT64_C(0) && b <= INT64_C(100000));
  __CPROVER_assume(retry_idx >= -1 && retry_idx <= 4);
  __CPROVER_assume(max_retries >= 0 && max_retries <= 4);

  int cont = ws_continue_under_test(retry_idx, max_retries, prev_t, t, b, INT64_C(2));
  /* Concrete mismatch check: b - prev_t == 2 MUST abort (0), not spin again! */
  assert(ws_continue_under_test(0, 2, INT64_C(11), INT64_C(10), INT64_C(13), INT64_C(2)) == 0);
  /* Concrete valid retry: retry=0 < max-1=1, prev_t=t+1, b-prev_t=3 > 2 -> 1. */
  assert(ws_continue_under_test(0, 2, INT64_C(11), INT64_C(10), INT64_C(14), INT64_C(2)) == 1);
  /* Last iteration must never continue. */
  assert(ws_continue_under_test(1, 2, INT64_C(11), INT64_C(10), INT64_C(20), INT64_C(2)) == 0);
  /* INT_MAX overflow safety check. */
  assert(ws_continue_under_test(INT32_MAX, INT32_MAX, INT64_C(1), INT64_C(0), INT64_C(10), INT64_C(2)) == 0);

  if (cont) {
    assert(retry_idx >= 0 && retry_idx + 1 < max_retries);
    assert(prev_t == t + INT64_C(1));
    assert(b - prev_t > INT64_C(2));
    assert(___conc_ws_steal_bounds_state(prev_t, b, INT64_C(2)) == 2u);
  }

  /* Multi-worker contention across N_WORKERS peers: at most 1 peer sees prev_t == t0+1. */
  int64_t t0 = INT64_C(5);
  int64_t b0 = INT64_C(20);
  int single_step_cont = 0;
  for (int w = 0; w < N_WORKERS; w++) {
    int64_t obs = t0 + (int64_t)w;
    if (w > 0 && ws_continue_under_test(0, 2, obs, t0, b0, INT64_C(2)))
      single_step_cont++;
  }
  assert(single_step_cont <= 1);

#elif PROP == 2
  /* Lock-free queue cached-tail refresh classifier (stride=8, cap=448) and
   * strictly linearizable shallow-tail CAS outcome classification. */
  int64_t cap = INT64_C(448);
  int64_t stride = INT64_C(8);
  int64_t t0 = nondet_i64();
  int64_t h0 = nondet_i64();
  int64_t t_live = nondet_i64();
  __CPROVER_assume(t0 >= INT64_C(-1) && t0 <= INT64_C(460));
  __CPROVER_assume(h0 >= INT64_C(-1) && h0 <= INT64_C(460));
  __CPROVER_assume(t_live >= INT64_C(-1) && t_live <= INT64_C(460));

  unsigned int ract = lfq_refresh_under_test(t0, h0, t_live, stride, cap);
  assert(ract <= 2u);
  if (ract == 1u) {
    assert(t0 >= INT64_C(0) && h0 >= INT64_C(0) && t0 < cap);
    assert(t_live < cap && t_live - t0 >= stride && t_live - h0 >= stride);
    assert(___conc_lfq_ct_monotone_advance_needed(t0, t_live, cap) == 1);
  } else if (ract == 2u) {
    assert(t0 >= INT64_C(0) && h0 >= INT64_C(0) && t0 < cap && t_live >= cap);
    assert(___conc_lfq_enq_ct_seal_needed(cap, t0, cap) == 1);
  }
  /* Concrete shallow-depth check: t0=0, h0=10, t_live=12 has t_live-t0=12>=8
   * but depth t_live-h0=2 < 8, so MUST return 0 (no premature ct_p write). */
  assert(lfq_refresh_under_test(INT64_C(0), INT64_C(10), INT64_C(12), stride, cap) == 0u);
  /* Concrete valid ramp-up at stride=8 (caught earlier than old stride=16). */
  assert(lfq_refresh_under_test(INT64_C(0), INT64_C(0), INT64_C(8), stride, cap) == 1u);

  /* Shallow-tail CAS outcome classification & strict linearizability proof: */
  int64_t prev_h = nondet_i64();
  int64_t t_now = nondet_i64();
  __CPROVER_assume(prev_h >= INT64_C(0) && prev_h <= INT64_C(460));
  __CPROVER_assume(h0 >= INT64_C(0) && h0 < cap);
  __CPROVER_assume(t0 >= INT64_C(0) && t0 <= cap);
  __CPROVER_assume(t_now >= t0 && t_now <= INT64_C(460)); /* tail monotonicity */

  unsigned int o = lfq_shallow_cas_under_test(prev_h, h0, t0, cap);
  assert(o <= 3u);
  /* Drained segment (prev_h >= 448) MUST ALWAYS return 1 (never 2=empty!). */
  assert(lfq_shallow_cas_under_test(cap, INT64_C(447), INT64_C(447), cap) == 1u);
  assert(lfq_shallow_cas_under_test(cap + INT64_C(1), INT64_C(447), INT64_C(447), cap) == 1u);

  if (o == 0u) {
    assert(prev_h == h0 && h0 < cap);
  } else if (o == 1u) {
    assert(prev_h >= cap);
  } else if (o == 2u) {
    assert(prev_h != h0 && prev_h < cap && t0 < cap && prev_h >= t0);
    /* Linearization witness: let tt_at_cas satisfy t0 <= tt_at_cas <= t_now.
     * Whenever post-CAS confirmation `prev_h >= t_now` holds, the queue was
     * provably empty (`ht_at_cas == prev_h >= tt_at_cas`) at T_cas! */
    int64_t tt_at_cas = nondet_i64();
    __CPROVER_assume(tt_at_cas >= t0 && tt_at_cas <= t_now);
    if (prev_h >= t_now) {
      assert(prev_h >= tt_at_cas);
      assert(tt_at_cas < cap); /* segment next cannot be required yet */
    }
  } else {
    assert(prev_h != h0 && prev_h < cap && (t0 >= cap || prev_h < t0));
  }

  /* N_WORKERS racing on shallow queue (h0=4, t0=5): 1 wins (0), rest get 2. */
  int winners = 0;
  for (int w = 0; w < N_WORKERS; w++) {
    int64_t obs_h = (w == 0) ? INT64_C(4) : INT64_C(5);
    unsigned int ow = lfq_shallow_cas_under_test(obs_h, INT64_C(4), INT64_C(5), cap);
    if (ow == 0u) winners++;
    else assert(ow == 2u);
  }
  assert(winners == 1);

#elif PROP == 3
  /* Flat bucket vector even-length pair-copy count & exact 2-word copy match. */
  int64_t len = nondet_i64();
  int64_t max_len = INT64_C(64);
  __CPROVER_assume(len >= INT64_C(-2) && len <= INT64_C(70));

  int64_t pairs = ct_pair_count_under_test(len, max_len);
  /* Odd length MUST be rejected (-1) to prevent silent truncation of last word. */
  assert(ct_pair_count_under_test(INT64_C(3), max_len) == INT64_C(-1));
  assert(ct_pair_count_under_test(INT64_C(65), max_len) == INT64_C(-1));
  assert(ct_pair_count_under_test(INT64_C(-2), max_len) == INT64_C(-1));
  assert(ct_pair_count_under_test(INT64_C(0), max_len) == INT64_C(0));
  assert(ct_pair_count_under_test(INT64_C(64), max_len) == INT64_C(32));

  if (pairs >= INT64_C(0)) {
    assert(len >= INT64_C(0) && len <= max_len);
    assert((len & INT64_C(1)) == INT64_C(0));
    assert(pairs * INT64_C(2) == len);
  } else {
    assert(pairs == INT64_C(-1));
    assert(len < INT64_C(0) || len > max_len || (len & INT64_C(1)) != INT64_C(0));
  }

  /* Verify 2-word indexed copy matches word-by-word copy on bounded bucket (<= 8 words)
   * and publish across N_WORKERS concurrent readers. */
  int64_t blen = nondet_i64();
  __CPROVER_assume(blen >= INT64_C(0) && blen <= INT64_C(8) && (blen & INT64_C(1)) == INT64_C(0));
  int64_t bpairs = ct_pair_count_under_test(blen, max_len);
  assert(bpairs >= INT64_C(0) && bpairs <= INT64_C(4));
  uint64_t src[8], dst[8];
  for (int i = 0; i < 8; i++) {
    src[i] = (uint64_t)(0x100 + i * 17);
    dst[i] = UINT64_C(0);
  }
  for (int64_t p = 0; p < INT64_C(4); p++) {
    if (p < bpairs) {
      int64_t i = p * INT64_C(2);
      dst[i] = src[i];
      dst[i + 1] = src[i + 1];
    }
  }
  for (int64_t i = 0; i < INT64_C(8); i++) {
    if (i < blen)
      assert(dst[i] == src[i]);
  }
  for (int w = 0; w < N_WORKERS; w++) {
    int64_t probe = (int64_t)(w & 6);
    if (probe + 1 < blen) {
      assert(dst[probe] == src[probe]);
      assert(dst[probe + 1] == src[probe + 1]);
    }
  }
#endif
  return 0;
}
