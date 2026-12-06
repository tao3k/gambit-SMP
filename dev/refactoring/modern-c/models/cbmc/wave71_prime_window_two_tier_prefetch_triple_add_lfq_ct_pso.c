/*
 * Wave 71 Direct-Include Production-C CBMC PSO Model (65th CBMC Model)
 *
 * Directly includes `vendor/gambit/lib/conc_primitives.h` (Section 28) and
 * verifies bounded multi-worker PSO properties across N in {1, 4, 12} and
 * PROP in {0, 1, 2, 3}, plus 6 targeted negative mutants (expected RC=10):
 *   - MUTANT_PRIME_WINDOW_IGNORES_MIN_N
 *   - MUTANT_ARENA_PF_ALLOW_EQ_LIMIT
 *   - MUTANT_SCAN_BITS_PF_OFF_ALLOW_EQ_TOTAL
 *   - MUTANT_SCAN_BITS_PF_OFF_DROP_STRIDE
 *   - MUTANT_TRIPLE_ADD_IGNORES_SMALL_W
 *   - MUTANT_LFQ_UNCLAMPED_TAIL_DRIFTS_DRAINED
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

static int64_t checked_prime_window(int64_t n, int64_t min_n, int64_t cap)
{
#ifdef MUTANT_PRIME_WINDOW_IGNORES_MIN_N
  return ___conc_mark_cells_prime_count(n, cap);
#else
  return ___conc_mark_cells_prime_window(n, min_n, cap);
#endif
}

static uint64_t checked_arena_pf_offset(
    uint64_t prev_a, uint64_t next_a, uint64_t lim_a,
    uint64_t near_b, uint64_t far_b, unsigned int sh)
{
#ifdef MUTANT_ARENA_PF_ALLOW_EQ_LIMIT
  uint64_t rem;
  if (next_a <= prev_a || sh >= 63u)
    return UINT64_C(0);
  if ((prev_a >> sh) == (next_a >> sh))
    return UINT64_C(0);
  if (next_a >= lim_a)
    return UINT64_C(0);
  rem = lim_a - next_a;
  if (far_b > near_b && rem >= far_b)
    return far_b;
  if (near_b > UINT64_C(0) && rem >= near_b)
    return near_b;
  return UINT64_C(0);
#else
  return ___conc_gc_arena_store_prefetch_offset(prev_a, next_a, lim_a, near_b, far_b, sh);
#endif
}

static uint64_t checked_scan_bits_pf_offset(
    uint64_t w, uint64_t total, uint64_t near_l, uint64_t far_l, uint64_t mask)
{
#ifdef MUTANT_SCAN_BITS_PF_OFF_ALLOW_EQ_TOTAL
  uint64_t rem;
  if ((w & mask) != UINT64_C(0) || w >= total)
    return UINT64_C(0);
  rem = total - w;
  if (far_l > near_l && rem >= far_l)
    return far_l;
  if (near_l > UINT64_C(0) && rem >= near_l)
    return near_l;
  return UINT64_C(0);
#elif defined(MUTANT_SCAN_BITS_PF_OFF_DROP_STRIDE)
  uint64_t rem;
  if (w >= total)
    return UINT64_C(0);
  rem = total - w;
  if (far_l > near_l && rem > far_l)
    return far_l;
  if (near_l > UINT64_C(0) && rem > near_l)
    return near_l;
  return UINT64_C(0);
#else
  return ___conc_scan_bits_prefetch_offset(w, total, near_l, far_l, mask);
#endif
}

static int checked_triple_add_safe(
    int64_t src_w, int64_t dst_w, int64_t small_w, int64_t add_w, int64_t max_fix)
{
#ifdef MUTANT_TRIPLE_ADD_IGNORES_SMALL_W
  int64_t hi;
  if (add_w < 0 || max_fix < 0 || src_w < 0 || dst_w < 0 || small_w < 0 || add_w > max_fix)
    return 0;
  hi = (src_w >= dst_w) ? src_w : dst_w;
  return (hi <= (max_fix - add_w)) ? 1 : 0;
#else
  return ___conc_census_triple_add_safe(src_w, dst_w, small_w, add_w, max_fix);
#endif
}

static int64_t checked_lfq_clamp_tail(int64_t t_now, int64_t cap)
{
#ifdef MUTANT_LFQ_UNCLAMPED_TAIL_DRIFTS_DRAINED
  (void)cap;
  return t_now;
#else
  return (t_now >= cap) ? cap : t_now;
#endif
}

int main(void)
{
  /* PROP 0: Gated mark_cells_slow cold-start priming window bounds & gating */
#if PROP == 0
  {
    int w;
    for (w = 0; w < NPROC; w++) {
      int64_t n = nondet_i64();
      int64_t min_n = nondet_i64();
      int64_t cap = nondet_i64();
      int64_t p = checked_prime_window(n, min_n, cap);
      assert(p >= 0);
      if (n <= 0 || min_n <= 0 || cap <= 0 || n < min_n) {
        assert(p == 0);
      } else {
        assert(p <= n);
        assert(p <= cap);
        assert(p == ((n < cap) ? n : cap));
      }
    }
    assert(checked_prime_window(7, 8, 4) == 0);
    assert(checked_prime_window(8, 8, 4) == 4);
    assert(checked_prime_window(256, 8, 4) == 4);
  }

  /* PROP 1: Two-tier destination arena store prefetch offset (no OOB/wrap) */
#elif PROP == 1
  {
    int w;
    for (w = 0; w < NPROC; w++) {
      uint64_t prev_a = nondet_u64();
      uint64_t next_a = nondet_u64();
      uint64_t lim_a = nondet_u64();
      uint64_t near_b = nondet_u64();
      uint64_t far_b = nondet_u64();
      unsigned int sh = nondet_uint();
      uint64_t off = checked_arena_pf_offset(prev_a, next_a, lim_a, near_b, far_b, sh);
      if (off != UINT64_C(0)) {
        assert(next_a > prev_a);
        assert(sh < 63u);
        assert((prev_a >> sh) != (next_a >> sh));
        assert(next_a < lim_a);
        assert((lim_a - next_a) > off);
        assert(off == far_b || off == near_b);
        if (far_b > near_b && (lim_a - next_a) > far_b)
          assert(off == far_b);
      } else {
        if (next_a > prev_a && sh < 63u &&
            (prev_a >> sh) != (next_a >> sh) && next_a < lim_a) {
          uint64_t rem = lim_a - next_a;
          assert(!(far_b > near_b && rem > far_b));
          assert(!(near_b > 0 && rem > near_b));
        }
      }
    }
    /* Exact boundary at Apple M2 Pro 128B line (shift=7), near=256, far=512 */
    assert(checked_arena_pf_offset(0x1070, 0x1080, 0x1281, 256, 512, 7u) == 512);
    assert(checked_arena_pf_offset(0x1070, 0x1080, 0x1280, 256, 512, 7u) == 256);
    assert(checked_arena_pf_offset(0x1070, 0x1080, 0x1180, 256, 512, 7u) == 0);
  }

  /* PROP 2: Two-tier scan_bits write-intent prefetch offset (stride & no OOB) */
#elif PROP == 2
  {
    int w;
    for (w = 0; w < NPROC; w++) {
      uint64_t idx = nondet_u64();
      uint64_t total = nondet_u64();
      uint64_t near_l = nondet_u64();
      uint64_t far_l = nondet_u64();
      uint64_t mask = nondet_u64();
      uint64_t off = checked_scan_bits_pf_offset(idx, total, near_l, far_l, mask);
      if (off != UINT64_C(0)) {
        assert((idx & mask) == UINT64_C(0));
        assert(idx < total);
        assert((total - idx) > off);
        assert(off == far_l || off == near_l);
      } else if ((idx & mask) == UINT64_C(0) && idx < total) {
        uint64_t rem = total - idx;
        assert(!(far_l > near_l && rem > far_l));
        assert(!(near_l > 0 && rem > near_l));
      }
    }
    assert(checked_scan_bits_pf_offset(0, 1024, 16, 32, 15) == 32);
    assert(checked_scan_bits_pf_offset(1, 1024, 16, 32, 15) == 0);
    assert(checked_scan_bits_pf_offset(992, 1024, 16, 32, 15) == 16);
    assert(checked_scan_bits_pf_offset(1008, 1024, 16, 32, 15) == 0);
  }

  /* PROP 3: Fused census triple-add exactness + 3-state LFQ ct_p PSO protocol */
#elif PROP == 3
  {
    int w;
    /* (a) Single-branch census triple-add equivalence with 3 independent checked adds */
    for (w = 0; w < NPROC; w++) {
      int64_t s = nondet_i64();
      int64_t d = nondet_i64();
      int64_t sm = nondet_i64();
      int64_t add_w = nondet_i64();
      int64_t mf = nondet_i64();
      int fast = checked_triple_add_safe(s, d, sm, add_w, mf);
      int64_t s_ref = s, d_ref = d, sm_ref = sm;
      int ref = 0;
      if (s >= 0 && d >= 0 && sm >= 0 && add_w >= 0 && mf >= 0) {
        ref = ___conc_census_checked_add_u64(&s_ref, add_w, mf) &&
              ___conc_census_checked_add_u64(&d_ref, add_w, mf) &&
              ___conc_census_checked_add_u64(&sm_ref, add_w, mf);
      }
      assert(fast == ref);
    }

    /* (b) Bounded PSO protocol for 3-state svec[33] (ct_p) with NPROC workers:
     *     - Producer FAA(tt) & lagging release store 448 when t == 448.
     *     - Consumer open refresh clamps t_now to <= 448 (never produces state 2!).
     *     - Consumer drained-latch writes 449 ONLY when post-FAA ht >= 448.
     *     - Even if producer's buffered store 448 flushes AFTER consumer wrote 449,
     *       ct_p reverts to state 1 (tail-sealed), next consumer FAA observes
     *       ht >= 448, re-latches 449, and ZERO tickets < 448 are skipped. */
    {
      int64_t ht = 445;
      int64_t tt = 446;
      int64_t ct = 440;
      int prod_buf_448_pending = 0;
      int step;
      for (step = 0; step < NPROC; step++) {
        unsigned int act = nondet_uint() % 4u;
        if (act == 0u) {
          /* Producer advances tt; buffers ct=448 when t==448 (PSO store buffer) */
          int64_t t = tt++;
          if (t == 448)
            prod_buf_448_pending = 1;
        } else if (act == 1u) {
          /* Delayed PSO flush of producer's ct=448 store */
          if (prod_buf_448_pending) {
            ct = 448;
            prod_buf_448_pending = 0;
          }
        } else if (act == 2u) {
          /* Consumer open-mode / slow-path tail refresh (must clamp to 448!) */
          if (___conc_lfq_ct_state(ct, 448) == 0u) {
            int64_t clamped = checked_lfq_clamp_tail(tt, 448);
            if (clamped > ct)
              ct = clamped;
            assert(___conc_lfq_ct_state(ct, 448) != 2u);
          }
        } else {
          /* Consumer dequeue step */
          unsigned int st = ___conc_lfq_ct_state(ct, 448);
          if (st == 2u) {
            /* Head-drained invariant: ALL 448 tickets 0..447 already issued! */
            assert(ht >= 448);
          } else if (st == 1u) {
            int64_t h = ht++;
            if (h >= 448 || h == 447)
              ct = 449;
          } else {
            if (ht < tt && ht < 448) {
              int64_t h = ht++;
              if (h == 447)
                ct = 449;
            }
          }
        }
        /* Global safety invariant after every PSO transition */
        if (___conc_lfq_ct_state(ct, 448) == 2u)
          assert(ht >= 448);
        assert(___conc_lfq_ct_state(ct, 448) <= 2u);
      }
      /* Concrete check that unclamped t_now=455 triggers mutant failure */
      assert(___conc_lfq_ct_state(checked_lfq_clamp_tail(455, 448), 448) == 1u);
    }
  }
#endif
  return 0;
}
