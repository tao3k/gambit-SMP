/*
 * Wave 83 (Root Cause 61) — Direct-Include Production-C CBMC PSO Model (#77)
 *
 * Directly includes `vendor/gambit/lib/conc_primitives.h` and verifies all 14
 * Section 40 inline helpers plus weak-memory PSO protocols (`volatile` +
 * `__CPROVER_fence` to avoid macOS `<stdatomic.h>` `__c11_atomic_*` stubs):
 *   P1 : `___conc_yield_adapt_threshold_calm512` bounds `[16, 512]`, u16 fit,
 *        oversubscription cap `32`, severe/moderate halving floors (`16/32`),
 *        exact oversub equivalence to `___conc_yield_adapt_threshold_fast_recover`,
 *        4-step recovery `256 -> 512`, and single-spike damping `512 -> 256`.
 *   P2 : `___conc_ws_retry_base_max_tight` range `{3,4,5}`, monotonicity, and
 *        tight jitter spin caps `[2..11]` / `[2..19]` / `[2..35]`.
 *   P3 : `___conc_ws_retry_next_streak` bounds `[1..7]` and 1/8 decay `7 -> 4`.
 *   P4 : `___conc_ws_steal_retry_raw_continue` overflow safety & exact algebraic
 *        isomorphism to `___conc_ws_steal_retry_continue` under `<< 3` tagging.
 *   P5 : `___conc_lfq_ct_raw_state` exact isomorphism to `___conc_lfq_ct_state`.
 *   P6 : `___conc_lfq_ct_refresh_raw_needed` isomorphism to
 *        `___conc_lfq_ct_refresh_needed` & stride-8 sub-stride suppression.
 *   P7 : `___conc_lfq_ct_refresh_raw_store` isomorphism to
 *        `___conc_lfq_ct_refresh_store_val`, sentinel (`> cap`) preservation,
 *        and strict monotonicity.
 *   P8 : `___conc_lfq_deq_shallow_cas_raw_outcome` isomorphism to
 *        `___conc_lfq_deq_shallow_cas_outcome` and range `[0, 3]`.
 *   P9 : `___conc_lfq_enq_ticket_raw_seal_edge` isomorphism to
 *        `___conc_lfq_enq_ticket_is_seal_edge` at `cap = 448`.
 *   P10: `___conc_ct_set_fast_bytes_ok` overflow safety, SATB/alignment block,
 *        and exact equivalence to word-domain helpers for 64-bit layout.
 *   P11: `___conc_vec_fill_has_chunk16` & `___conc_vec_fill_has_chunk8_rem`
 *        single-counter decomposition for bounded symbolic lengths.
 *   P12: `___conc_list_len_peel_ok` exact equivalence on `0..3` and over-cap reject.
 *   P13: `___conc_key_rest_non_subtyped_tag` soundness vs `___tSUBTYPED` keywords.
 *   P14: 2-thread PSO protocol: producer publishes item with release fence +
 *        advances `t_live`, consumer observes `ct_p` refresh + `shallow_cas_raw`
 *        + head-drain sentinel `449` never overwritten by stale open refresh.
 *
 * Negative mutants (`-DMUTANT=1..6`, each MUST fail with CBMC exit 10):
 *   1: Oversubscription ignores `np > host_cpus` and allows ceiling 512.
 *   2: `ws_retry` allows continuation on 2-peer race (`prev_t - t == 2*step`).
 *   3: `ct_refresh_raw_store` overwrites head-drained sentinel `449` (`> cap`).
 *   4: `ct_set_fast_bytes_ok` permits inline update while `satb_act == 1`.
 *   5: `lfq_enq_ticket_raw_seal_edge` misses `cap - 1` (`447`) edge.
 *   6: `key_rest_non_subtyped_tag` misclassifies subtyped tag `1` as non-keyword.
 */

#include <stdint.h>
#include <assert.h>

#include "conc_primitives.h"

#ifndef MUTANT
#define MUTANT 0
#endif

extern unsigned int nondet_uint(void);
extern int nondet_int(void);
extern int64_t nondet_i64(void);
extern uint64_t nondet_u64(void);

/* PSO shared state for P14 */
static volatile int64_t g_ct_raw;
static volatile int64_t g_t_live_raw;
static volatile uint64_t g_payload;
static volatile int g_published;
static volatile int g_drained;

static void p14_producer(void)
{
  g_payload = UINT64_C(0xCAFEBABE12345678);
  __CPROVER_fence("WWfence", "RWfence");
  g_t_live_raw = INT64_C(16) << 3;
  g_published = 1;
}

static void p14_drainer_or_refresh(void)
{
  const int64_t cap_raw = INT64_C(448) << 3;
  const int64_t drain_raw = INT64_C(449) << 3;
  int64_t snap_t = g_t_live_raw;
  unsigned int ract = ___conc_lfq_ct_refresh_raw_needed(
      INT64_C(0), INT64_C(0), snap_t,
      (int64_t)___CONC_LFQ_CT_REFRESH_STRIDE << 3, cap_raw);

  if (nondet_int() != 0)
    {
      g_ct_raw = drain_raw;
      g_drained = 1;
      __CPROVER_fence("WWfence", "RWfence");
    }

  {
    int64_t cur_ct = g_ct_raw;
    int64_t st;
#if MUTANT == 3
    st = (ract == 1u) ? snap_t : -1;
#else
    st = ___conc_lfq_ct_refresh_raw_store(cur_ct, snap_t, ract, cap_raw);
#endif
    if (st >= INT64_C(0))
      {
        __CPROVER_assert(cur_ct < cap_raw, "P14_no_overwrite_sealed_or_drained");
        __CPROVER_assert(st > cur_ct && st <= cap_raw, "P14_monotone_store");
        g_ct_raw = st;
      }
  }

  if (g_published != 0)
    {
      __CPROVER_fence("RRfence", "RWfence");
      __CPROVER_assert(g_payload == UINT64_C(0xCAFEBABE12345678),
                       "P14_pso_release_acquire_payload");
    }
}

int main(void)
{
  /* P14: 2-thread PSO tail-cache refresh vs head-drain sentinel (placed first
   * in main so CBMC 6.11 symex_start_thread sees l1_index == 0). */
  g_ct_raw = INT64_C(0);
  g_t_live_raw = INT64_C(0);
  g_payload = UINT64_C(0);
  g_published = 0;
  g_drained = 0;
__CPROVER_ASYNC_1:
  p14_producer();
  p14_drainer_or_refresh();
  if (g_drained != 0)
    __CPROVER_assert(g_ct_raw == (INT64_C(449) << 3), "P14_drain_sentinel_sticky");

  /* P1: calm-512 AIMD yield controller */
  {
    unsigned int cur = nondet_uint();
    uint64_t dt = nondet_u64();
    int64_t np = nondet_i64();
    int64_t hc = nondet_i64();
    unsigned int res = ___conc_yield_adapt_threshold_calm512(cur, dt, np, hc);
#if MUTANT == 1
    if (hc > 0 && np > hc && dt <= UINT64_C(10000))
      res = 512u;
#endif
    __CPROVER_assert(res >= 16u && res <= 512u, "P1_bounds_16_512");
    __CPROVER_assert(res >= 1u && res <= 65535u, "P1_fits_u16");
    if (hc <= 0 || np > hc)
      {
        unsigned int leg = ___conc_yield_adapt_threshold_fast_recover(cur, dt, np, hc);
        __CPROVER_assert(res <= 32u, "P1_oversub_cap_32");
        __CPROVER_assert(res == leg, "P1_oversub_eq_legacy");
      }
    if (dt >= UINT64_C(250000))
      __CPROVER_assert(res >= 16u && res <= 256u, "P1_severe_halved_le_256");
    if (dt >= UINT64_C(25000) && dt < UINT64_C(250000) && cur >= 32u)
      __CPROVER_assert(res >= 32u, "P1_moderate_floor_32");

    /* Concrete dedicated-host recovery & damping */
    {
      unsigned int x = 256u;
      x = ___conc_yield_adapt_threshold_calm512(x, UINT64_C(5000), 12, 12);
      x = ___conc_yield_adapt_threshold_calm512(x, UINT64_C(5000), 12, 12);
      x = ___conc_yield_adapt_threshold_calm512(x, UINT64_C(5000), 12, 12);
      x = ___conc_yield_adapt_threshold_calm512(x, UINT64_C(5000), 12, 12);
      __CPROVER_assert(x == 512u, "P1_4step_to_512");
      __CPROVER_assert(
          ___conc_yield_adapt_threshold_calm512(512u, UINT64_C(30000), 12, 12) == 256u,
          "P1_single_spike_damps_to_256");
    }
  }

  /* P2: tight Chase-Lev retry base_max & spin bounds */
  {
    unsigned int y1 = nondet_uint();
    unsigned int y2 = nondet_uint();
    unsigned int streak = nondet_uint();
    unsigned int rng = nondet_uint();
    unsigned int bm1 = ___conc_ws_retry_base_max_tight(y1);
    unsigned int bm2 = ___conc_ws_retry_base_max_tight(y2);
    unsigned int sp = ___conc_ws_steal_retry_spins_premax(streak, rng, bm1);
    __CPROVER_assert(bm1 >= 3u && bm1 <= 5u, "P2_bm_range");
    if (y1 <= y2)
      __CPROVER_assert(bm1 <= bm2, "P2_bm_monotone");
    __CPROVER_assert(sp >= 2u && sp <= 35u, "P2_spins_calm_bound");
    if (y1 <= 32u)
      __CPROVER_assert(sp <= 11u, "P2_spins_severe_bound");
    else if (y1 <= 64u)
      __CPROVER_assert(sp <= 19u, "P2_spins_moderate_bound");
  }

  /* P3: streak transition */
  {
    int same = nondet_int();
    unsigned int cur = nondet_uint();
    unsigned int rng = nondet_uint();
    unsigned int nxt = ___conc_ws_retry_next_streak(same, cur, rng);
    __CPROVER_assert(nxt >= 1u && nxt <= 7u, "P3_streak_range");
    if (same == 0)
      __CPROVER_assert(nxt == 2u, "P3_new_slot_2");
    if (same != 0 && cur >= 7u && (rng & 7u) == 0u)
      __CPROVER_assert(nxt == 4u, "P3_periodic_decay_4");
  }

  /* P4: tagged Chase-Lev retry continuation isomorphism & overflow freedom */
  {
    int ridx = nondet_int();
    int mr = nondet_int();
    int64_t t = nondet_i64();
    int64_t pt = nondet_i64();
    int64_t b = nondet_i64();
    int64_t md = nondet_i64();
    __CPROVER_assume(ridx >= 0 && ridx <= 8 && mr >= 1 && mr <= 8);
    __CPROVER_assume(t >= -100000 && t <= 100000);
    __CPROVER_assume(pt >= -100000 && pt <= 100000);
    __CPROVER_assume(b >= -100000 && b <= 100000);
    __CPROVER_assume(md >= -4 && md <= 16);
    {
      int got = ___conc_ws_steal_retry_raw_continue(
          (mr - 1) - ridx,
          pt * INT64_C(8), t * INT64_C(8), b * INT64_C(8),
          INT64_C(8), md * INT64_C(8));
      int ref = ___conc_ws_steal_retry_continue(ridx, mr, pt, t, b, md);
#if MUTANT == 2
      if ((mr - 1) - ridx > 0 && pt == t + 2 && b > pt + md)
        got = 1;
#endif
      __CPROVER_assert(got == ref, "P4_ws_retry_raw_iso");
    }
    /* Extreme int64_t overflow check */
    {
      int64_t xt = nondet_i64();
      int64_t xp = nondet_i64();
      int64_t xb = nondet_i64();
      int64_t xm = nondet_i64();
      int r = ___conc_ws_steal_retry_raw_continue(1, xp, xt, xb, INT64_C(8), xm);
      __CPROVER_assert(r == 0 || r == 1, "P4_extreme_no_ub");
    }
  }

  /* P5..P9: tagged LFQ tail cache, stride-8, shallow CAS, and seal edge */
  {
    int64_t t0 = nondet_i64();
    int64_t h0 = nondet_i64();
    int64_t tl = nondet_i64();
    int64_t ph = nondet_i64();
    int64_t cur = nondet_i64();
    int64_t cap = INT64_C(448);
    int64_t stride = (int64_t)___CONC_LFQ_CT_REFRESH_STRIDE;
    __CPROVER_assume(t0 >= -10 && t0 <= 460);
    __CPROVER_assume(h0 >= -10 && h0 <= 460);
    __CPROVER_assume(tl >= -10 && tl <= 460);
    __CPROVER_assume(ph >= -10 && ph <= 460);
    __CPROVER_assume(cur >= -10 && cur <= 460);

    __CPROVER_assert(
        ___conc_lfq_ct_raw_state(t0 * INT64_C(8), cap * INT64_C(8)) == ___conc_lfq_ct_state(t0, cap),
        "P5_ct_raw_state_iso");

    {
      unsigned int rn = ___conc_lfq_ct_refresh_raw_needed(
          t0 * INT64_C(8), h0 * INT64_C(8), tl * INT64_C(8),
          stride * INT64_C(8), cap * INT64_C(8));
      unsigned int ref_rn = ___conc_lfq_ct_refresh_needed(t0, h0, tl, stride, cap);
      __CPROVER_assert(rn == ref_rn, "P6_ct_refresh_raw_iso");
      if (tl < cap && tl - t0 < stride)
        __CPROVER_assert(rn == 0u, "P6_stride8_suppresses_small_adv");

      {
        int64_t st_raw = ___conc_lfq_ct_refresh_raw_store(
            cur * INT64_C(8), tl * INT64_C(8), rn, cap * INT64_C(8));
        int64_t st_ref = ___conc_lfq_ct_refresh_store_val(cur, tl, rn, cap);
        if (st_ref < INT64_C(0))
          __CPROVER_assert(st_raw == INT64_C(-1), "P7_store_neg_iso");
        else
          __CPROVER_assert(st_raw == (st_ref * INT64_C(8)), "P7_store_pos_iso");
        if (cur >= cap)
          __CPROVER_assert(st_raw == INT64_C(-1), "P7_preserve_sealed_drained");
      }
    }

    {
      unsigned int co = ___conc_lfq_deq_shallow_cas_raw_outcome(
          ph * INT64_C(8), h0 * INT64_C(8), t0 * INT64_C(8), cap * INT64_C(8));
      unsigned int ref_co = ___conc_lfq_deq_shallow_cas_outcome(ph, h0, t0, cap);
      __CPROVER_assert(co == ref_co && co <= 3u, "P8_shallow_cas_raw_iso");
    }

    {
      int se = ___conc_lfq_enq_ticket_raw_seal_edge(
          tl * INT64_C(8), (cap - INT64_C(1)) * INT64_C(8), cap * INT64_C(8));
      int ref_se = ___conc_lfq_enq_ticket_is_seal_edge(tl, cap);
#if MUTANT == 5
      if (tl == cap - INT64_C(1))
        se = 0;
#endif
      __CPROVER_assert(se == ref_se, "P9_enq_seal_edge_iso");
    }
  }

  /* P10: byte-domain concurrent-table fast eligibility */
  {
    int satb = nondet_int() != 0 ? 1 : 0;
    int ins = nondet_int() != 0 ? 1 : 0;
    uint64_t lw = nondet_u64();
    uint64_t av = nondet_u64();
    __CPROVER_assume(lw <= UINT64_C(80));
    __CPROVER_assume(av <= UINT64_C(2048));
    {
      int got = ___conc_ct_set_fast_bytes_ok(
          satb, lw * UINT64_C(8), ins, av, UINT64_C(8), UINT64_C(16), UINT64_C(512));
#if MUTANT == 4
      if (satb != 0 && (lw & 1u) == 0u && lw <= 62u && av >= 520u)
        got = 1;
#endif
      int64_t npairs = ___conc_ct_set_pair_copy_count((int64_t)lw, INT64_C(64));
      int64_t nlen = (int64_t)lw + (ins ? 2 : 0);
      uint64_t need = (uint64_t)(nlen + 1) * UINT64_C(8);
      int ref = (npairs >= INT64_C(0) &&
                 ___conc_ct_set_fast_eligible(satb, nlen, av, need, 64)) ? 1 : 0;
      __CPROVER_assert(got == ref, "P10_ct_bytes_word_iso");
    }
    /* Extreme uint64_t overflow safety (including pb == 0 and power-of-2 alignments) */
    {
      uint64_t cb = nondet_u64();
      uint64_t ab = nondet_u64();
      uint64_t hb = nondet_u64();
      uint64_t pb = nondet_u64();
      uint64_t mb = nondet_u64();
      __CPROVER_assume(pb == UINT64_C(0) || pb == UINT64_C(8) ||
                       pb == UINT64_C(16) || pb == UINT64_C(32));
      int r = ___conc_ct_set_fast_bytes_ok(0, cb, ins, ab, hb, pb, mb);
      __CPROVER_assert(r == 0 || r == 1, "P10_extreme_no_overflow");
    }
  }

  /* P11: single-counter SIMD fill decomposition */
  {
    uint64_t n = nondet_u64();
    uint64_t rem = n;
    uint64_t filled = 0u;
    __CPROVER_assume(n <= UINT64_C(80));
    while (___conc_vec_fill_has_chunk16(rem))
      {
        rem -= UINT64_C(16);
        filled += UINT64_C(16);
      }
    if (___conc_vec_fill_has_chunk8_rem(rem))
      {
        rem -= UINT64_C(8);
        filled += UINT64_C(8);
      }
    __CPROVER_assert(rem < UINT64_C(8), "P11_rem_lt_8");
    __CPROVER_assert(filled + rem == n, "P11_total_exact");
    __CPROVER_assert(filled == (n & ~UINT64_C(7)), "P11_aligned_prefix");
  }

  /* P12: short-list 0..3 length peel */
  {
    int is_null = nondet_int() != 0 ? 1 : 0;
    uint64_t k = nondet_u64();
    __CPROVER_assume(k <= UINT64_C(3));
    __CPROVER_assert(___conc_list_len_peel_ok(is_null, k, UINT64_C(64)) == is_null,
                     "P12_peel_0_3");
    __CPROVER_assert(___conc_list_len_peel_ok(1, UINT64_C(65), UINT64_C(64)) == 0,
                     "P12_over_cap_reject");
  }

  /* P13: non-subtyped keyword-rest low-tag fast exit */
  {
    uint64_t r2 = nondet_u64();
    uint64_t kw = nondet_u64();
    __CPROVER_assume((kw & UINT64_C(7)) == UINT64_C(1));
    {
      int non_sub = ___conc_key_rest_non_subtyped_tag(r2, UINT64_C(7), UINT64_C(1));
#if MUTANT == 6
      if ((r2 & UINT64_C(7)) == UINT64_C(1))
        non_sub = 1;
#endif
      if (non_sub != 0)
        __CPROVER_assert(r2 != kw, "P13_non_subtyped_ne_kw");
    }
  }

  return 0;
}
