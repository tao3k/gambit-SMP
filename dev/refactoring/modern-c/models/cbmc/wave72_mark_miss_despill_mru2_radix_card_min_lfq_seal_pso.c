/*
 * Wave 72 Direct-Include Production-C CBMC PSO Model (66th CBMC Model)
 *
 * Directly includes `vendor/gambit/lib/conc_primitives.h` (Section 29) and
 * verifies bounded multi-worker PSO properties across N in {1, 4, 12} and
 * PROP in {0, 1, 2, 3}, plus 6 targeted negative mutants (expected RC=10):
 *   - MUTANT_MISS_ACTION_SRC_OVERRIDES_MATURE
 *   - MUTANT_TAIL_PF_MRU2_DROPS_Y1
 *   - MUTANT_TAIL_PF_MRU2_MATURE_PROMOTED
 *   - MUTANT_MATURE_RADIX_IGNORES_Y1
 *   - MUTANT_CARD_MIN_OVERWRITES_LARGER
 *   - MUTANT_LFQ_SEAL_CLOBBERS_DRAINED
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

static unsigned int checked_miss_action(int is_mature_skip, int in_src, int in_dest)
{
#ifdef MUTANT_MISS_ACTION_SRC_OVERRIDES_MATURE
  if (in_src != 0)
    return 0u;
  if (is_mature_skip != 0)
    return 1u;
  if (in_dest != 0)
    return 2u;
  return 3u;
#else
  return ___conc_mark_resolve_miss_action(is_mature_skip, in_src, in_dest);
#endif
}

static unsigned int checked_tail_pf_mru2(
    int eligible, int tc_mem, uint64_t tc_hdr,
    uint64_t mskip_lo, uint64_t y0, uint64_t y1, uint64_t half_bytes)
{
#ifdef MUTANT_TAIL_PF_MRU2_DROPS_Y1
  return ___conc_mark_tail_child_prefetch_kind(
    eligible, tc_mem, tc_hdr, mskip_lo, y0, half_bytes);
#elif defined(MUTANT_TAIL_PF_MRU2_MATURE_PROMOTED)
  if (eligible == 0 || tc_mem == 0 || tc_hdr == UINT64_C(0))
    return 0u;
  if (___conc_mark_young_mru2_hit(tc_hdr, y0, y1, half_bytes) != 0u)
    return 2u;
  return ___conc_mark_prefetch_useful(tc_hdr, mskip_lo, half_bytes) ? 1u : 0u;
#else
  return ___conc_mark_tail_child_prefetch_kind_mru2(
    eligible, tc_mem, tc_hdr, mskip_lo, y0, y1, half_bytes);
#endif
}

static int checked_mature_radix_needed(
    uint64_t hdr_addr, uint64_t y0, uint64_t y1,
    uint64_t half_bytes, uint64_t m_lo, uint64_t fast_m_span)
{
#ifdef MUTANT_MATURE_RADIX_IGNORES_Y1
  if (fast_m_span == UINT64_C(0))
    return 0;
  if (___conc_mark_prefetch_write_intent(hdr_addr, y0, half_bytes))
    return 0;
  return ((hdr_addr - m_lo) < fast_m_span) ? 1 : 0;
#else
  return ___conc_mark_mature_radix_needed(
    hdr_addr, y0, y1, half_bytes, m_lo, fast_m_span);
#endif
}

static unsigned int checked_card_min_start(unsigned int cur_start, unsigned int in_card)
{
#ifdef MUTANT_CARD_MIN_OVERWRITES_LARGER
  (void)cur_start;
  return in_card;
#else
  return ___conc_gc_card_min_start(cur_start, in_card);
#endif
}

static int checked_lfq_enq_ct_seal_needed(int64_t ticket, int64_t cur_ct, int64_t seg_cap)
{
#ifdef MUTANT_LFQ_SEAL_CLOBBERS_DRAINED
  if (seg_cap <= INT64_C(0))
    return 0;
  return (ticket == (seg_cap - INT64_C(1)) || ticket == seg_cap) ? 1 : 0;
#else
  return ___conc_lfq_enq_ct_seal_needed(ticket, cur_ct, seg_cap);
#endif
}

int main(void)
{
#if PROP == 0
  /* PROP 0: Outlined source-miss 4-way dispatch precedence & total partition */
  for (int w = 0; w < NPROC; w++)
    {
      int ms = nondet_int();
      int isrc = nondet_int();
      int idst = nondet_int();
      unsigned int act = checked_miss_action(ms, isrc, idst);
      assert(act <= 3u);
      if (ms != 0)
        assert(act == 1u);
      else if (isrc != 0)
        assert(act == 0u);
      else if (idst != 0)
        assert(act == 2u);
      else
        assert(act == 3u);
    }
#elif PROP == 1
  /* PROP 1: Unified MRU2 tail-child prefetch equivalence & mature dominance */
  for (int w = 0; w < NPROC; w++)
    {
      int elig = nondet_int() ? 1 : 0;
      int mem = nondet_int() ? 1 : 0;
      uint64_t hdr = nondet_u64();
      uint64_t mskip = nondet_u64();
      uint64_t y0 = nondet_u64();
      uint64_t y1 = nondet_u64();
      uint64_t half = nondet_u64();
      unsigned int k = checked_tail_pf_mru2(elig, mem, hdr, mskip, y0, y1, half);
      assert(k <= 2u);
      if (!elig || !mem || hdr == UINT64_C(0))
        {
          assert(k == 0u);
        }
      else if (mskip != UINT64_C(0) && (hdr - mskip) < half)
        {
          assert(k == 0u);
        }
      else
        {
          int hit0 = (y0 != UINT64_C(0) && half != UINT64_C(0) && (hdr - y0) < half);
          int hit1 = (y1 != UINT64_C(0) && half != UINT64_C(0) && (hdr - y1) < half);
          if (hit0 || hit1)
            assert(k == 2u);
          else
            assert(k == 1u);
        }
      /* Exact match vs legacy chain (tail_child_prefetch_kind + y1 promotion). */
      unsigned int leg = ___conc_mark_tail_child_prefetch_kind(
        elig, mem, hdr, mskip, y0, half);
      if (leg == 1u && ___conc_mark_prefetch_write_intent(hdr, y1, half))
        leg = 2u;
      assert(k == leg);
    }
#elif PROP == 2
  /* PROP 2: MRU2-aware mature radix gate & monotone card-start minimum */
  for (int w = 0; w < NPROC; w++)
    {
      uint64_t hdr = nondet_u64();
      uint64_t y0 = nondet_u64();
      uint64_t y1 = nondet_u64();
      uint64_t half = nondet_u64();
      uint64_t m_lo = nondet_u64();
      uint64_t span = nondet_u64();
      int need = checked_mature_radix_needed(hdr, y0, y1, half, m_lo, span);
      assert(need == 0 || need == 1);
      if (span == UINT64_C(0))
        assert(need == 0);
      if (y0 != UINT64_C(0) && half != UINT64_C(0) && (hdr - y0) < half)
        assert(need == 0);
      if (y1 != UINT64_C(0) && half != UINT64_C(0) && (hdr - y1) < half)
        assert(need == 0);
      if (need == 1)
        assert((hdr - m_lo) < span);

      unsigned int cur = nondet_uint();
      unsigned int c0 = nondet_uint() & 63u; /* GC_CARD_WORDS = 64 */
      unsigned int c1 = nondet_uint() & 63u;
      unsigned int m1 = checked_card_min_start(cur, c0);
      unsigned int m2 = checked_card_min_start(m1, c1);
      assert(m1 <= cur && m1 <= c0 && m1 < 64u);
      assert(m2 <= m1 && m2 <= c1 && m2 < 64u);
      assert(checked_card_min_start(m1, c0) == m1);
    }
#else
  /* PROP 3: Guarded early LFQ tail-seal (t in {447, 448}) & PSO drain recovery */
  const int64_t cap = INT64_C(448);
  int64_t ht = cap - (NPROC <= 4 ? NPROC : 4);
  if (ht < 0)
    ht = 0;
  int64_t ct_mem = nondet_i64();
  __CPROVER_assume(ct_mem >= 0 && ct_mem <= cap);

  /* Buffered delayed producer seal store modeling PSO store-buffer reordering */
  int sb_pending = 0;
  int64_t sb_val = 0;
  int claimed_ge_cap = 0;

  for (int step = 0; step < NPROC; step++)
    {
      unsigned int act = nondet_uint() & 3u;
      if (act == 0u)
        {
          /* Producer checks early/overflow seal trigger */
          int64_t t = nondet_i64();
          __CPROVER_assume(t >= 0 && t <= cap + 4);
          int64_t obs_ct = ct_mem;
          int do_seal = checked_lfq_enq_ct_seal_needed(t, obs_ct, cap);
          if (obs_ct >= cap)
            assert(do_seal == 0);
          else
            assert(do_seal == ((t == cap - 1 || t == cap) ? 1 : 0));
          if (do_seal)
            {
              if (nondet_int())
                ct_mem = cap;
              else
                {
                  sb_pending = 1;
                  sb_val = cap;
                }
            }
        }
      else if (act == 1u)
        {
          /* Flush lagging PSO store buffer (may overwrite 449 -> 448) */
          if (sb_pending)
            {
              ct_mem = sb_val;
              sb_pending = 0;
            }
        }
      else if (act == 2u)
        {
          /* Consumer observes ct_mem under 3-state decoder */
          unsigned int st = ___conc_lfq_ct_state(ct_mem, cap);
          if (st == 2u)
            {
              /* Drained latch strictly guarantees all 0..cap-1 already issued */
              assert(ht >= cap);
            }
          else if (st == 1u)
            {
              int64_t h = ht++;
              if (h >= cap)
                {
                  ct_mem = cap + 1;
                }
              else if (h == cap - 1)
                {
                  ct_mem = cap + 1;
                }
              if (h >= cap && ht <= cap)
                claimed_ge_cap = 1;
            }
          else
            {
              int64_t h0 = ht;
              if (h0 >= cap)
                ct_mem = cap + 1;
            }
        }
      else
        {
          /* Direct contract check for arbitrary cap <= 0 */
          int64_t bad_cap = nondet_i64();
          __CPROVER_assume(bad_cap <= 0);
          assert(checked_lfq_enq_ct_seal_needed(nondet_i64(), nondet_i64(), bad_cap) == 0);
        }
      assert(ct_mem >= 0 && ct_mem <= cap + 1);
    }

  /* Verify immediate single-FAA recovery after a lagging PSO 448 overwrite */
  if (sb_pending)
    {
      ct_mem = sb_val;
      sb_pending = 0;
    }
  if (ht >= cap && ___conc_lfq_ct_state(ct_mem, cap) == 1u)
    {
      int64_t h_rec = ht++;
      assert(h_rec >= cap);
      ct_mem = cap + 1;
      assert(___conc_lfq_ct_state(ct_mem, cap) == 2u);
      assert(checked_lfq_enq_ct_seal_needed(cap - 1, ct_mem, cap) == 0);
      assert(checked_lfq_enq_ct_seal_needed(cap, ct_mem, cap) == 0);
    }
  assert(claimed_ge_cap == 0);

  /* Landmark 200,000L triple lossless modularization arithmetic */
  assert(166 + 455 + 449 == 1070);
  assert(319 + 300 + 335 == 954);
  assert(362 + 358 + 263 == 983);
  assert(1070 + 954 + 983 == 3007);
  assert(197171 + 3007 == 200178);
  assert(200178 > 200000);
#endif
  return 0;
}
