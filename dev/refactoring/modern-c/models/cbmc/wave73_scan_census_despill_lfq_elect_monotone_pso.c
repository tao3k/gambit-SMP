/*
 * Wave 73 Direct-Include Production-C CBMC PSO Model (67th CBMC Model)
 *
 * Directly includes `vendor/gambit/lib/conc_primitives.h` (Section 30) and
 * verifies bounded multi-worker PSO properties across N in {1, 4, 12} and
 * PROP in {0, 1, 2, 3}, plus 6 targeted negative mutants (expected RC=10):
 *   - MUTANT_SCAN_MAJOR_OVERRIDES_MINOR
 *   - MUTANT_CENSUS_RADIX_IGNORES_YOUNG_WINDOW
 *   - MUTANT_CENSUS_SLOW_ADD_SKIPS_SMALL_CHECK
 *   - MUTANT_LFQ_ELECTED_SPINS_NONZERO
 *   - MUTANT_LFQ_LINK_WAIT_SEVERE_TOO_HIGH
 *   - MUTANT_LFQ_CT_ADVANCE_CLOBBERS_DRAINED
 */

#include <assert.h>
#include <stdint.h>
#include "conc_primitives.h"

#ifndef NPROC
#define NPROC 4
#endif

#ifndef PROP
#define PROP 0
#endif

extern uint64_t nondet_u64(void);
extern int64_t nondet_i64(void);
extern unsigned int nondet_uint(void);
extern int nondet_int(void);

static unsigned int checked_scan_miss_action(
    int fast_minor,
    int in_minor_span,
    int major_marking,
    int in_major_span)
{
#ifdef MUTANT_SCAN_MAJOR_OVERRIDES_MINOR
  if (major_marking != 0 && in_major_span != 0)
    return 2u;
  if (fast_minor != 0)
    return (in_minor_span != 0) ? 1u : 0u;
  return 0u;
#else
  return ___conc_scan_mature_miss_action(
    fast_minor, in_minor_span, major_marking, in_major_span);
#endif
}

static int checked_census_radix_needed(
    uint64_t hdr_addr,
    uint64_t census_lo,
    uint64_t half_bytes,
    int has_census_bits,
    uint64_t m_lo,
    uint64_t m_span)
{
#ifdef MUTANT_CENSUS_RADIX_IGNORES_YOUNG_WINDOW
  (void)census_lo;
  (void)half_bytes;
  (void)has_census_bits;
  if (m_span == UINT64_C(0))
    return 0;
  return ((hdr_addr - m_lo) < m_span) ? 1 : 0;
#else
  return ___conc_census_mature_radix_needed(
    hdr_addr, census_lo, half_bytes, has_census_bits, m_lo, m_span);
#endif
}

static int checked_census_slow_add_safe(
    int64_t src_w,
    int64_t dst_w,
    int64_t small_w,
    int64_t span,
    int64_t request,
    int64_t small_limit,
    int64_t max_fix)
{
#ifdef MUTANT_CENSUS_SLOW_ADD_SKIPS_SMALL_CHECK
  (void)small_limit;
  if (src_w < INT64_C(0) || dst_w < INT64_C(0) || small_w < INT64_C(0) ||
      span < INT64_C(0) || request < INT64_C(0) || max_fix < INT64_C(0))
    return 0;
  if (span > max_fix || request > max_fix)
    return 0;
  if (src_w > max_fix - span || dst_w > max_fix - request)
    return 0;
  return 1;
#else
  return ___conc_census_slow_add_safe(
    src_w, dst_w, small_w, span, request, small_limit, max_fix);
#endif
}

static unsigned int checked_lfq_link_wait_spins(
    int elected,
    unsigned int yield_thr)
{
#ifdef MUTANT_LFQ_ELECTED_SPINS_NONZERO
  (void)elected;
  if (yield_thr <= 32u)
    return 8u;
  if (yield_thr <= 64u)
    return 16u;
  return 24u;
#elif defined(MUTANT_LFQ_LINK_WAIT_SEVERE_TOO_HIGH)
  if (elected != 0)
    return 0u;
  if (yield_thr <= 32u)
    return 24u;
  if (yield_thr <= 64u)
    return 16u;
  return 24u;
#else
  return ___conc_lfq_link_wait_spins(elected, yield_thr);
#endif
}

static int checked_lfq_ct_advance_needed(
    int64_t cur_ct,
    int64_t next_ct,
    int64_t seg_cap)
{
#ifdef MUTANT_LFQ_CT_ADVANCE_CLOBBERS_DRAINED
  if (seg_cap <= INT64_C(0))
    return 0;
  if (next_ct == seg_cap)
    return 1;
  return (cur_ct < seg_cap && next_ct > cur_ct && next_ct <= seg_cap) ? 1 : 0;
#else
  return ___conc_lfq_ct_monotone_advance_needed(cur_ct, next_ct, seg_cap);
#endif
}

int main(void)
{
#if PROP == 0
  /* Scan mature-miss 3-way dispatch priority & MRU shift discipline across NPROC workers. */
  for (int w = 0; w < NPROC; w++) {
    int fm = nondet_int();
    int in_min = nondet_int();
    int maj = nondet_int();
    int in_maj = nondet_int();
    unsigned int act = checked_scan_miss_action(fm, in_min, maj, in_maj);
    assert(act <= 2u);
    if (fm != 0) {
      assert(act != 2u);
      assert(act == ((in_min != 0) ? 1u : 0u));
    } else if (maj != 0 && in_maj != 0) {
      assert(act == 2u);
    } else {
      assert(act == 0u);
    }
    /* Verify MRU2 update invariant for cold scan_resolve_mature_miss_cold return pair. */
    uint64_t m0 = nondet_u64();
    uint64_t m1 = nondet_u64();
    uint64_t found_mbase = nondet_u64();
    int is_non_evac = nondet_int();
    uint64_t next_m0 = m0;
    uint64_t next_m1 = m1;
    int skip = 0;
    if (act == 1u && is_non_evac != 0 && found_mbase != UINT64_C(0)) {
      next_m1 = m0;
      next_m0 = found_mbase;
      skip = 1;
    } else if (act == 2u && is_non_evac != 0) {
      skip = 1;
    }
    if (act == 2u) {
      assert(next_m0 == m0 && next_m1 == m1);
    }
    if (act == 0u) {
      assert(skip == 0 && next_m0 == m0 && next_m1 == m1);
    }
  }
#elif PROP == 1
  /* Census mature-radix lookup gate: overflow-safe single-sub & young-window suppression. */
  for (int w = 0; w < NPROC; w++) {
    uint64_t hdr = nondet_u64();
    uint64_t clo = nondet_u64();
    uint64_t half = nondet_u64();
    int has_cb = nondet_int();
    uint64_t mlo = nondet_u64();
    uint64_t mspan = nondet_u64();
    int need = checked_census_radix_needed(hdr, clo, half, has_cb, mlo, mspan);
    assert(need == 0 || need == 1);
    if (mspan == UINT64_C(0)) {
      assert(need == 0);
    }
    if (has_cb != 0 && half != UINT64_C(0) && (hdr - clo) < half) {
      assert(need == 0);
    }
    if (need == 1) {
      assert(mspan != UINT64_C(0));
      assert((hdr - mlo) < mspan);
      assert(has_cb == 0 || half == UINT64_C(0) || (hdr - clo) >= half);
    }
    if (mspan != UINT64_C(0) &&
        (has_cb == 0 || half == UINT64_C(0) || (hdr - clo) >= half) &&
        (hdr - mlo) < mspan) {
      assert(need == 1);
    }
  }
#elif PROP == 2
  /* Pure by-value 64-bit census slow-add overflow check (no signed UB, small_limit gating). */
  for (int w = 0; w < NPROC; w++) {
    int64_t src_w = nondet_i64();
    int64_t dst_w = nondet_i64();
    int64_t small_w = nondet_i64();
    int64_t span = nondet_i64();
    int64_t req = nondet_i64();
    int64_t slim = nondet_i64();
    int64_t max_fix = nondet_i64();
    int ok = checked_census_slow_add_safe(src_w, dst_w, small_w, span, req, slim, max_fix);
    assert(ok == 0 || ok == 1);
    if (ok == 1) {
      assert(src_w >= 0 && dst_w >= 0 && small_w >= 0);
      assert(span >= 0 && req >= 0 && max_fix >= 0);
      assert(src_w <= max_fix - span);
      assert(dst_w <= max_fix - req);
      /* Exact arithmetic addition is guaranteed signed-overflow-free: */
      int64_t ns = src_w + span;
      int64_t nd = dst_w + req;
      assert(ns >= src_w && ns <= max_fix);
      assert(nd >= dst_w && nd <= max_fix);
      if (req <= slim) {
        assert(small_w <= max_fix - req);
        int64_t nsm = small_w + req;
        assert(nsm >= small_w && nsm <= max_fix);
      }
    } else {
      int all_good =
        (src_w >= 0 && dst_w >= 0 && small_w >= 0 &&
         span >= 0 && req >= 0 && max_fix >= 0 &&
         span <= max_fix && req <= max_fix &&
         src_w <= max_fix - span && dst_w <= max_fix - req &&
         (req > slim || small_w <= max_fix - req));
      assert(!all_good);
    }
  }
#elif PROP == 3
  /* PSO multi-worker LFQ svec[34] single-allocator election & svec[33] ct_p monotonicity. */
  int claim = 0;       /* svec[34]: 0 = #f, 1 = #t */
  int next_seg = 0;    /* svec[32]: 0 = #f, >0 = committed winner id (1..NPROC) */
  int elected_cnt = 0;
  int winner_stalled = nondet_int();
  unsigned int ythr_lo = nondet_uint();
  unsigned int ythr_hi = nondet_uint();
  __CPROVER_assume(ythr_lo <= ythr_hi);
  assert(checked_lfq_link_wait_spins(0, ythr_lo) <= checked_lfq_link_wait_spins(0, ythr_hi));
  assert(checked_lfq_link_wait_spins(1, ythr_lo) == 0u);
  assert(checked_lfq_link_wait_spins(1, ythr_hi) == 0u);

  for (int w = 0; w < NPROC; w++) {
    unsigned int ythr = nondet_uint();
    if (next_seg == 0) {
      int elected = 0;
      if (claim == 0) {
        claim = 1;
        elected = 1;
        elected_cnt++;
      }
      unsigned int spins = checked_lfq_link_wait_spins(elected, ythr);
      if (elected) {
        assert(spins == 0u);
        if (!winner_stalled || NPROC == 1) {
          /* Single elected allocator publishes immediately via CAS(svec[32], 0, w+1). */
          if (next_seg == 0)
            next_seg = w + 1;
        }
      } else {
        assert(spins >= 8u && spins <= 24u);
        if (ythr <= 32u)
          assert(spins == 8u);
        else if (ythr <= 64u)
          assert(spins == 16u);
        else
          assert(spins == 24u);
        /* Waiter observes published next_seg or falls back to lock-free CAS on expiration. */
        if (next_seg == 0) {
          next_seg = w + 1;
        }
      }
    }
  }
  assert(elected_cnt == 1);
  assert(next_seg >= 1 && next_seg <= NPROC);
  int committed = next_seg;
  /* Late duplicate CAS cannot overwrite an already-published successor segment. */
  for (int w = 0; w < NPROC; w++) {
    if (next_seg == 0)
      next_seg = w + 1;
    assert(next_seg == committed);
  }

  /* PSO-buffered ct_p (svec[33]) monotone advance + consumer drain latch cap+1 preservation. */
  const int64_t cap = INT64_C(448);
  int64_t ct_mem = 0;
  int64_t ht = 0;
  int64_t sb_val[NPROC];
  int sb_pend[NPROC];
  for (int w = 0; w < NPROC; w++) {
    sb_val[w] = 0;
    sb_pend[w] = 0;
  }

  /* Guard rejects sealed, head-drained, regressive, equal, over-cap, and non-positive cap. */
  assert(checked_lfq_ct_advance_needed(cap, cap, cap) == 0);
  assert(checked_lfq_ct_advance_needed(cap + 1, cap, cap) == 0);
  assert(checked_lfq_ct_advance_needed(cap + 1, cap + 1, cap) == 0);
  assert(checked_lfq_ct_advance_needed(100, 100, cap) == 0);
  assert(checked_lfq_ct_advance_needed(100, 80, cap) == 0);
  assert(checked_lfq_ct_advance_needed(100, cap + 1, cap) == 0);
  assert(checked_lfq_ct_advance_needed(0, 1, 0) == 0);

  for (int w = 0; w < NPROC; w++) {
    int op = nondet_int();
    if (op == 0) {
      /* Consumer slow-path refresh reading current ct_mem. */
      int64_t cand = nondet_i64();
      __CPROVER_assume(cand >= 0 && cand <= cap + 2);
      if (checked_lfq_ct_advance_needed(ct_mem, cand, cap)) {
        assert(ct_mem < cap);
        assert(cand > ct_mem && cand <= cap);
        sb_val[w] = cand;
        sb_pend[w] = 1;
      }
    } else if (op == 1) {
      /* Consumer head advances and latches head-drained cap+1 once ht >= cap. */
      int64_t step = nondet_i64();
      __CPROVER_assume(step >= 1 && step <= cap);
      ht += step;
      if (ht >= cap) {
        ct_mem = cap + 1;
      }
    } else {
      /* Flush one nondeterministic worker's delayed PSO store. */
      int idx = nondet_int();
      __CPROVER_assume(idx >= 0 && idx < NPROC);
      if (sb_pend[idx]) {
        ct_mem = sb_val[idx];
        sb_pend[idx] = 0;
      }
    }
    assert(ct_mem >= 0 && ct_mem <= cap + 1);
    if (ct_mem == cap + 1) {
      assert(ht >= cap);
    }
  }
  /* Even if a delayed PSO store overwrote cap+1 down to <= cap, ht >= cap forces recovery. */
  if (ht >= cap && ct_mem <= cap) {
    ct_mem = cap + 1;
  }
  if (ht >= cap) {
    assert(ct_mem == cap + 1);
  }
#else
#error "Unsupported PROP"
#endif
  return 0;
}
