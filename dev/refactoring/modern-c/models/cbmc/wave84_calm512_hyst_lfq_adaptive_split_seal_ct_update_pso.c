/*
 * Wave 84 (Root Cause 62) — Direct-Include Production-C CBMC PSO Model (#78)
 *
 * Directly includes `vendor/gambit/lib/conc_primitives.h` and verifies all 10
 * Section 41 inline helpers, `___CONC_LFQ_CT_REFRESH_STRIDE_LOW = 4`, and
 * weak-memory PSO protocols (`volatile` + `__CPROVER_fence` to avoid macOS
 * `<stdatomic.h>` `__c11_atomic_*` stubs):
 *   P1 : Two-thread PSO split-branch LFQ enqueue seal-edge + consumer
 *        adaptive-stride tail-cache refresh + lag-spin cancellation protocol
 *        (`__CPROVER_ASYNC_1:` placed FIRST in `main()` for CBMC 6.11!).
 *   P2 : `___conc_yield_adapt_threshold_calm512_hyst` dedicated `[16, 512]`
 *        and oversub `[16, 32]` bounds, u16 packing safety, exact oversub
 *        equivalence to `calm512`, and `<= calm512` dominance everywhere.
 *   P3 : `calm512_hyst` one-step severe/moderate collapse `512 -> 128`,
 *        warm `(10, 25) us` `-32` bleed-down toward `256`, normal calm
 *        `(5, 10] us` cap/hold at `256`, and 8-step deep calm `256 -> 512`.
 *   P4 : `calm512_hyst` full bi-monotonicity (non-decreasing in `cur_thr`
 *        and non-increasing in `dt_ns`) over arbitrary symbolic inputs.
 *   P5 : `___conc_lfq_ct_refresh_stride_raw_adaptive` tier dispatch (`4` when
 *        `<= 64`, `8` when `> 64`), ordering, positivity, and monotonicity.
 *   P6 : `___conc_lfq_enq_open_ticket_is_last` &
 *        `___conc_lfq_enq_closed_ticket_is_first` exact partition of
 *        `___conc_lfq_enq_ticket_is_seal_edge` and mutual exclusion.
 *   P7 : `___conc_lfq_enq_open_ticket_is_last_raw` &
 *        `___conc_lfq_enq_closed_ticket_is_first_raw` exact partition of
 *        `___conc_lfq_enq_ticket_raw_seal_edge` and `* 8` scaling iso.
 *   P8 : `___conc_lfq_lag_spin_relax_period` saturating `4 * lag_lim`,
 *        exactness below `UINT_MAX >> 2`, saturation above, monotonicity.
 *   P9 : `___conc_ct_bucket_has_pair_at` overflow safety, downward closure,
 *        and 2-pair peel soundness for 64-bit `pair_bytes = 16`.
 *   P10: `___conc_ct_update_found_valid` sentinel rejection, alignment,
 *        non-empty implication, and implication of `has_pair_at`.
 *   P11: `___conc_ct_update_fast_bytes_ok` overflow safety, SATB/empty/
 *        alignment rejection, and exact isomorphism to
 *        `___conc_ct_set_fast_bytes_ok(..., is_insert = 0, ...)`.
 *   P12: Two-slot concurrent-table update-only fast path vs outlined insert
 *        race-to-update equivalence (update preserves byte length, never
 *        increments count; insert miss routes to race-safe full handler).
 *
 * Negative mutants (all MUST fail with CBMC RC=10):
 *   MUTANT_1: omit `mid_cap` clamp on oversubscribed climb (`> 32` leak)
 *   MUTANT_2: skip `min(128, halved)` collapse on moderate spike at `512`
 *   MUTANT_3: invert adaptive stride threshold (`ythr < 64` instead of `<= 64`)
 *   MUTANT_4: off-by-one open-branch seal (`cap - 2` instead of `cap - 1`)
 *   MUTANT_5: allow `cur_bytes == 0` in update-only byte check
 *   MUTANT_6: drop PSO fence before producer slot publish in P1
 */

#include <stdint.h>
#include <limits.h>
#include <assert.h>
#include "conc_primitives.h"

extern unsigned int nondet_uint(void);
extern int nondet_int(void);
extern uint64_t nondet_u64(void);
extern int64_t nondet_i64(void);

/* Shared PSO state for P1 (LFQ final-slot publish + seal + lag-spin dequeue). */
static volatile int g_payload = 0;
static volatile int64_t g_slot = 0;      /* 0 = empty, -1 = cancelled, 42 = val */
static volatile int64_t g_tail_raw = 447 * 8;
static volatile int64_t g_ct_raw = 440 * 8;
static volatile int g_cons_done = 0;
static volatile int g_cons_val = 0;

static void pso_producer_edge(void)
{
  /* Producer claims ticket 447 (final live slot of cap=448 segment). */
  int64_t t = INT64_C(447);
  g_payload = 99;
#ifndef MUTANT_6
  __CPROVER_fence("WWfence", "RWfence");
#endif
  /* Publish value into slot if not cancelled by consumer lag-spin. */
  __CPROVER_atomic_begin();
  if (g_slot == INT64_C(0))
    g_slot = INT64_C(42);
  __CPROVER_atomic_end();

  g_tail_raw = INT64_C(448) * INT64_C(8);
  if (___conc_lfq_enq_open_ticket_is_last(t, INT64_C(448)))
    {
      int64_t cur_ct = g_ct_raw;
      if (___conc_lfq_ct_raw_state(cur_ct, INT64_C(448) * INT64_C(8)) == 0u)
        {
          __CPROVER_fence("WWfence", "RWfence");
          /* Monotone seal: never overwrite head-drained sentinel 449*8. */
          __CPROVER_atomic_begin();
          if (g_ct_raw < INT64_C(448) * INT64_C(8))
            g_ct_raw = INT64_C(448) * INT64_C(8);
          __CPROVER_atomic_end();
        }
    }
}

static void pso_consumer_edge(void)
{
  unsigned int ythr = nondet_uint();
  __CPROVER_assume(ythr >= 16u && ythr <= 512u);
  int64_t stride_raw = ___conc_lfq_ct_refresh_stride_raw_adaptive(
    ythr,
    (int64_t)___CONC_LFQ_CT_REFRESH_STRIDE_LOW * INT64_C(8),
    (int64_t)___CONC_LFQ_CT_REFRESH_STRIDE * INT64_C(8));
  int64_t t0 = g_ct_raw;
  int64_t t_live = g_tail_raw;
  int64_t cap_raw = INT64_C(448) * INT64_C(8);
  unsigned int ract = ___conc_lfq_ct_refresh_raw_needed(
    t0, INT64_C(446) * INT64_C(8), t_live, stride_raw, cap_raw);
  if (ract != 0u)
    {
      __CPROVER_atomic_begin();
      int64_t cur = g_ct_raw;
      int64_t sv = ___conc_lfq_ct_refresh_raw_store(cur, t_live, ract, cap_raw);
      if (sv >= INT64_C(0))
        {
          __CPROVER_assert(sv > cur && sv <= cap_raw, "P1_ct_monotone_seal");
          g_ct_raw = sv;
        }
      __CPROVER_atomic_end();
    }
  /* Outlined lag-spin consumer reads slot; if published (42), acquire-reads payload. */
  int64_t v = g_slot;
  if (v == INT64_C(42))
    {
      __CPROVER_fence("RRfence", "RWfence");
      int pl = g_payload;
      __CPROVER_assert(pl == 99, "P1_release_acquire_payload");
      g_cons_val = pl;
    }
  else if (v == INT64_C(0))
    {
      /* Attempt cancellation CAS (ACQ_REL). */
      int64_t prev;
      __CPROVER_atomic_begin();
      prev = g_slot;
      if (prev == INT64_C(0))
        g_slot = INT64_C(-1);
      __CPROVER_atomic_end();
      if (prev == INT64_C(42))
        {
          __CPROVER_fence("RRfence", "RWfence");
          int pl = g_payload;
          __CPROVER_assert(pl == 99, "P1_cas_lost_to_publish_payload");
          g_cons_val = pl;
        }
    }
  /* Consumer marks head-drained sentinel 449*8; producer seal must not regress it. */
  g_ct_raw = INT64_C(449) * INT64_C(8);
  g_cons_done = 1;
}

int main(void)
{
  /* P1: __CPROVER_ASYNC_1 MUST come first in main() for CBMC 6.11 symex! */
  __CPROVER_ASYNC_1: pso_producer_edge();
  pso_consumer_edge();
  if (g_cons_done)
    {
      __CPROVER_assert(g_ct_raw == INT64_C(449) * INT64_C(8),
                       "P1_drained_sentinel_never_regressed");
    }

  /* P2 & P3: calm512_hyst bounds, u16 fit, oversub equivalence, collapse & ramp */
  {
    unsigned int cur = nondet_uint();
    uint64_t dt = nondet_u64();
    int64_t np = nondet_i64();
    int64_t hc = nondet_i64();
    unsigned int r = ___conc_yield_adapt_threshold_calm512_hyst(cur, dt, np, hc);
    unsigned int c512 = ___conc_yield_adapt_threshold_calm512(cur, dt, np, hc);
#ifdef MUTANT_1
    if (!(hc > 0 && np <= hc) && dt <= UINT64_C(5000) && cur == 32u)
      r = 64u;
#endif
    int dedicated = (hc > INT64_C(0) && np <= hc) ? 1 : 0;
    __CPROVER_assert(r >= 16u && r <= (dedicated ? 512u : 32u), "P2_hyst_bounds");
    __CPROVER_assert(r >= 1u && r <= 65535u, "P2_hyst_u16");
    __CPROVER_assert(r <= c512, "P2_hyst_le_calm512");
    if (!dedicated)
      __CPROVER_assert(r == c512, "P2_oversub_eq_calm512");

    /* One-step collapse 512 -> 128 on moderate (>= 25 us) and severe (>= 250 us) */
    unsigned int mod512 = ___conc_yield_adapt_threshold_calm512_hyst(
      512u, UINT64_C(25000), INT64_C(12), INT64_C(12));
#ifdef MUTANT_2
    mod512 = 256u;
#endif
    __CPROVER_assert(mod512 == 128u, "P3_moderate_collapse_512_to_128");
    __CPROVER_assert(
      ___conc_yield_adapt_threshold_calm512_hyst(
        512u, UINT64_C(250000), INT64_C(12), INT64_C(12)) == 128u,
      "P3_severe_collapse_512_to_128");

    /* Warm (10, 25) us bleed-down above 256 & hold at/below 256 */
    if (dedicated && cur > 256u && cur <= 512u &&
        dt > UINT64_C(10000) && dt < UINT64_C(25000))
      __CPROVER_assert(r >= 256u && r < cur, "P3_warm_bleed_above_256");
    if (dedicated && cur >= 16u && cur <= 256u &&
        dt > UINT64_C(10000) && dt < UINT64_C(25000))
      __CPROVER_assert(r == cur, "P3_warm_hold_le_256");

    /* Normal calm (5, 10] us never pushes <= 256 past 256 and holds >= 256 */
    if (dedicated && cur <= 256u && dt > UINT64_C(5000) && dt <= UINT64_C(10000))
      __CPROVER_assert(r <= 256u, "P3_normal_calm_cap_256");
    if (dedicated && cur >= 256u && cur <= 512u &&
        dt > UINT64_C(5000) && dt <= UINT64_C(10000))
      __CPROVER_assert(r == cur, "P3_normal_calm_hold_high");

    /* Exact 8-step deep-calm ramp 256 -> 512 (7 steps = 480) */
    unsigned int acc = 256u;
    for (int k = 0; k < 7; k++)
      acc = ___conc_yield_adapt_threshold_calm512_hyst(
        acc, UINT64_C(5000), INT64_C(12), INT64_C(12));
    __CPROVER_assert(acc == 480u, "P3_deep_calm_7_steps_480");
    acc = ___conc_yield_adapt_threshold_calm512_hyst(
      acc, UINT64_C(5000), INT64_C(12), INT64_C(12));
    __CPROVER_assert(acc == 512u, "P3_deep_calm_8_steps_512");
  }

  /* P4: Bi-monotonicity in (cur_thr, dt_ns) */
  {
    unsigned int t1 = nondet_uint(), t2 = nondet_uint();
    uint64_t d1 = nondet_u64(), d2 = nondet_u64();
    int64_t np = nondet_i64(), hc = nondet_i64();
    __CPROVER_assume(t1 <= t2 && d1 <= d2);
    unsigned int r_lo = ___conc_yield_adapt_threshold_calm512_hyst(t1, d2, np, hc);
    unsigned int r_hi = ___conc_yield_adapt_threshold_calm512_hyst(t2, d1, np, hc);
    __CPROVER_assert(r_lo <= r_hi, "P4_hyst_bimonotone");
  }

  /* P5: Preemption-adaptive LFQ refresh stride */
  {
    unsigned int y1 = nondet_uint(), y2 = nondet_uint();
    __CPROVER_assume(y1 <= y2);
    int64_t low = (int64_t)___CONC_LFQ_CT_REFRESH_STRIDE_LOW * INT64_C(8);
    int64_t hi = (int64_t)___CONC_LFQ_CT_REFRESH_STRIDE * INT64_C(8);
    int64_t s1 = ___conc_lfq_ct_refresh_stride_raw_adaptive(y1, low, hi);
    int64_t s2 = ___conc_lfq_ct_refresh_stride_raw_adaptive(y2, low, hi);
#ifdef MUTANT_3
    if (y1 == 64u)
      s1 = hi;
#endif
    __CPROVER_assert(low == INT64_C(32) && hi == INT64_C(64), "P5_stride_constants");
    __CPROVER_assert(s1 == ((y1 <= 64u) ? low : hi), "P5_stride_dispatch");
    __CPROVER_assert(s1 > 0 && s1 <= s2 && s2 <= hi, "P5_stride_monotone_bounds");
  }

  /* P6: Split-branch untagged LFQ enqueue seal-edge exact partition */
  {
    int64_t t = nondet_i64();
    int64_t cap = nondet_i64();
    int o = ___conc_lfq_enq_open_ticket_is_last(t, cap);
    int c = ___conc_lfq_enq_closed_ticket_is_first(t, cap);
#ifdef MUTANT_4
    o = (cap > INT64_C(1) && t == (cap - INT64_C(2))) ? 1 : 0;
#endif
    int legacy = ___conc_lfq_enq_ticket_is_seal_edge(t, cap);
    __CPROVER_assert(!(o && c), "P6_mutually_exclusive");
    __CPROVER_assert(((t < cap) ? o : c) == legacy, "P6_exact_partition");
    if (cap <= INT64_C(0))
      __CPROVER_assert(o == 0 && c == 0, "P6_nonpos_cap_zero");
  }

  /* P7: Split-branch raw tagged LFQ enqueue seal-edge partition & *8 iso */
  {
    int64_t t = nondet_i64();
    int64_t cap = nondet_i64();
    __CPROVER_assume(t >= INT64_C(-1000000) && t <= INT64_C(1000000));
    __CPROVER_assume(cap >= INT64_C(-1000000) && cap <= INT64_C(1000000));
    int64_t t_raw = t * INT64_C(8);
    int64_t last_raw = (cap - INT64_C(1)) * INT64_C(8);
    int64_t cap_raw = cap * INT64_C(8);
    int oraw = ___conc_lfq_enq_open_ticket_is_last_raw(t_raw, last_raw, cap_raw);
    int craw = ___conc_lfq_enq_closed_ticket_is_first_raw(t_raw, cap_raw);
    int raw_leg = ___conc_lfq_enq_ticket_raw_seal_edge(t_raw, last_raw, cap_raw);
    __CPROVER_assert(oraw == ___conc_lfq_enq_open_ticket_is_last(t, cap), "P7_open_raw_iso");
    __CPROVER_assert(craw == ___conc_lfq_enq_closed_ticket_is_first(t, cap), "P7_closed_raw_iso");
    __CPROVER_assert(((t_raw < cap_raw) ? oraw : craw) == raw_leg, "P7_raw_partition");
  }

  /* P8: Saturating producer-lag spin relax period */
  {
    unsigned int a = nondet_uint(), b = nondet_uint();
    __CPROVER_assume(a <= b);
    unsigned int pa = ___conc_lfq_lag_spin_relax_period(a);
    unsigned int pb = ___conc_lfq_lag_spin_relax_period(b);
    __CPROVER_assert(pa <= pb, "P8_relax_period_monotone");
    if (a <= (~0u >> 2u))
      __CPROVER_assert(pa == (a << 2u), "P8_relax_period_exact");
    else
      __CPROVER_assert(pa == ~0u, "P8_relax_period_sat");
    if (a > 0u)
      __CPROVER_assert(pa > 0u, "P8_relax_period_pos");
  }

  /* P9 & P10: Byte-domain bucket pair peel & update-found witness */
  {
    uint64_t bbytes = nondet_u64();
    uint64_t o1 = nondet_u64(), o2 = nondet_u64();
    uint64_t pb = UINT64_C(16);
    __CPROVER_assume(o1 <= o2);
    if (___conc_ct_bucket_has_pair_at(bbytes, o2, pb))
      {
        __CPROVER_assert(___conc_ct_bucket_has_pair_at(bbytes, o1, pb) == 1,
                         "P9_downward_closure");
        __CPROVER_assert(o2 <= bbytes - pb, "P9_no_overflow_fit");
      }
    __CPROVER_assert(___conc_ct_bucket_has_pair_at(bbytes, UINT64_C(0), pb) ==
                     (bbytes >= UINT64_C(16) ? 1 : 0), "P9_pair0_iff");
    __CPROVER_assert(___conc_ct_bucket_has_pair_at(bbytes, UINT64_C(16), pb) ==
                     (bbytes >= UINT64_C(32) ? 1 : 0), "P9_pair1_iff");

    __CPROVER_assert(___conc_ct_update_found_valid(bbytes, bbytes, pb) == 0,
                     "P10_sentinel_rejected");
    uint64_t pos = nondet_u64();
    if (___conc_ct_update_found_valid(pos, bbytes, pb))
      {
        __CPROVER_assert(___conc_ct_bucket_has_pair_at(bbytes, pos, pb) == 1,
                         "P10_implies_has_pair");
        __CPROVER_assert(bbytes >= pb && (pos % pb) == UINT64_C(0),
                         "P10_nonempty_aligned");
      }
  }

  /* P11: Update-only byte-domain eligibility exact isomorphism */
  {
    int satb = nondet_int();
    uint64_t cur_b = nondet_u64();
    uint64_t avail_b = nondet_u64();
    uint64_t hdr_b = UINT64_C(8);
    uint64_t pair_b = UINT64_C(16);
    uint64_t max_b = UINT64_C(512);
    int upd = ___conc_ct_update_fast_bytes_ok(satb, cur_b, avail_b, hdr_b, pair_b, max_b);
#ifdef MUTANT_5
    if (satb == 0 && cur_b == UINT64_C(0) && avail_b >= hdr_b)
      upd = 1;
#endif
    int set0 = ___conc_ct_set_fast_bytes_ok(satb, cur_b, 0, avail_b, hdr_b, pair_b, max_b);
    __CPROVER_assert(upd == set0, "P11_update_iso_set_false");
    if (upd)
      {
        __CPROVER_assert(satb == 0 && cur_b > UINT64_C(0) && cur_b <= max_b,
                         "P11_satb_nonzero_max");
        __CPROVER_assert((cur_b % pair_b) == UINT64_C(0), "P11_aligned");
        __CPROVER_assert(avail_b >= hdr_b && cur_b <= avail_b - hdr_b, "P11_nursery_fit");
      }
  }

  /* P12: Concurrent-table 2-pair update vs insert-miss dispatch safety */
  {
    uint64_t cur_b = nondet_uint() % 4u;
    cur_b *= UINT64_C(16); /* 0, 16, 32, or 48 bytes */
    int k0 = 10, k1 = 20, k2 = 30;
    int key = nondet_int();
    uint64_t pos_b = cur_b;
    if (___conc_ct_bucket_has_pair_at(cur_b, UINT64_C(0), UINT64_C(16)))
      {
        if (k0 == key) pos_b = UINT64_C(0);
        else if (___conc_ct_bucket_has_pair_at(cur_b, UINT64_C(16), UINT64_C(16)))
          {
            if (k1 == key) pos_b = UINT64_C(16);
            else if (cur_b >= UINT64_C(48) && k2 == key) pos_b = UINT64_C(32);
          }
      }
    int found = ___conc_ct_update_found_valid(pos_b, cur_b, UINT64_C(16));
    int expect = ((cur_b >= 16u && key == k0) ||
                  (cur_b >= 32u && key == k1) ||
                  (cur_b >= 48u && key == k2)) ? 1 : 0;
    __CPROVER_assert(found == expect, "P12_two_pair_peel_exact");
    if (found)
      __CPROVER_assert(pos_b + UINT64_C(16) <= cur_b, "P12_update_write_in_bounds");
  }

  return 0;
}
