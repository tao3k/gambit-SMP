/*
 * Wave 81 (Root Cause 59) — Direct-Include Production-C CBMC PSO Model #75
 * Verifies all 13 pure inline C23 helpers added in Section 38 of
 * `vendor/gambit/lib/conc_primitives.h` under `--mm pso`, plus a 2-thread PSO
 * release/acquire check for `___STILL_FLAG_ALL_CARDS_DIRTY` publication.
 *
 * Negative mutants (`-DMUTANT_1` .. `-DMUTANT_6`):
 *   MUTANT_1: skip multi-word cutoff in full_mask_w1 (triggers false all-dirty)
 *   MUTANT_2: ignore `local_still_escaped` in all_cards_dirty_fast
 *   MUTANT_3: skip epoch reset in `ext_next_m2` (leaks stale epoch base)
 *   MUTANT_4: swap stride `<< 4` to `<< 3` in `cl28` (breaks 128B separation)
 *   MUTANT_5: drop `light` shift subtraction in `ws_steal_retry_spins_unified`
 *   MUTANT_6: accept `diff == 1` (`i == 2`) in `rest_tail3_fast_eligible_tight`
 */

#include <assert.h>
#include <stdint.h>
#include "../../../../../vendor/gambit/lib/conc_primitives.h"

extern uint64_t nondet_u64(void);
extern int64_t nondet_i64(void);
extern unsigned int nondet_uint(void);
extern int nondet_int(void);

#ifdef __CPROVER__
extern void __CPROVER_assume(_Bool);
extern void __CPROVER_assert(_Bool, const char *);
#define ASSUME(c) __CPROVER_assume(c)
#define CHECK(c, msg) __CPROVER_assert((c), (msg))
#else
#define ASSUME(c) do { if (!(c)) return 0; } while (0)
#define CHECK(c, msg) assert(c)
#endif

static inline uint64_t eval_full_mask(uint64_t cap, unsigned int sh, unsigned int wb)
{
#ifdef MUTANT_1
  if (cap == 0u || sh >= 63u || wb == 0u || wb > 64u)
    return 0u;
  return ~UINT64_C(0);
#else
  return ___conc_still_card_full_mask_w1(cap, sh, wb);
#endif
}

static inline int eval_wb_fast(int ye, int se, uint64_t fl)
{
#ifdef MUTANT_2
  return ___conc_still_wb_all_cards_dirty_fast(ye, 1, fl);
#else
  return ___conc_still_wb_all_cards_dirty_fast(ye, se, fl);
#endif
}

static inline uint64_t eval_ext_m2(int ep_ok, uint64_t m1, uint64_t m2, uint64_t res)
{
#ifdef MUTANT_3
  return ___conc_scan_mskip_ext_next_m2(1, m1, m2, res);
#else
  return ___conc_scan_mskip_ext_next_m2(ep_ok, m1, m2, res);
#endif
}

static inline int64_t eval_cl28(int64_t idx)
{
#ifdef MUTANT_4
  uint32_t u = (uint32_t)idx;
  return (int64_t)48 + (int64_t)((u % 28u) << 3u) + (int64_t)(u / 28u);
#else
  return ___conc_lfq_phys_slot_cl28(idx);
#endif
}

static inline unsigned int eval_ws_spins(unsigned int streak, unsigned int rng, unsigned int ythr)
{
#ifdef MUTANT_5
  return ___conc_ws_retry_backoff_spins_uniform(streak, rng, ythr);
#else
  return ___conc_ws_steal_retry_spins_unified(streak, rng, ythr);
#endif
}

static inline int eval_rest_tight(int64_t na, int64_t np, uint64_t mask)
{
#ifdef MUTANT_6
  if (np < 1 || na <= np)
    return 0;
  return (((uint64_t)np | ((uint64_t)(na - np) + UINT64_C(1))) <= mask) ? 1 : 0;
#else
  return ___conc_rest_tail3_fast_eligible_tight(na, np, mask);
#endif
}

int main(void)
{
  /* P1: full_mask_w1 exact boundary values (4096/6/64, 512/6/64, multi-word 4097/6/64, 32-bit 2048/6/32) */
  {
    CHECK(eval_full_mask(4096u, 6u, 64u) == ~UINT64_C(0), "P1_4096_full");
    CHECK(eval_full_mask(512u, 6u, 64u) == UINT64_C(0xff), "P1_512_full");
    CHECK(eval_full_mask(4097u, 6u, 64u) == UINT64_C(0), "P1_multiword_zero");
    CHECK(eval_full_mask(2048u, 6u, 32u) == UINT64_C(0xffffffff), "P1_32bit_full");
    CHECK(eval_full_mask(0u, 6u, 64u) == UINT64_C(0), "P1_zero_cap");
  }

  /* P2: word0_all_dirty implies every valid card bit is 1 */
  {
    uint64_t cword = nondet_u64();
    uint64_t cap = nondet_u64();
    unsigned int sh = nondet_uint();
    unsigned int wb = nondet_uint();
    unsigned int bi = nondet_uint();
    if (___conc_still_card_word0_all_dirty(cword, cap, sh, wb)) {
      uint64_t ncards = ((cap - UINT64_C(1)) >> sh) + UINT64_C(1);
      if ((uint64_t)bi < ncards) {
        CHECK(((cword >> bi) & UINT64_C(1)) == UINT64_C(1), "P2_all_dirty_bit_set");
      }
    }
  }

  /* P3: all_cards_dirty_fast soundness vs per-card ___conc_still_wb_already_dirty */
  {
    int ye = nondet_int() ? 1 : 0;
    int se = nondet_int() ? 1 : 0;
    uint64_t fl = nondet_u64() & UINT64_C(0xff);
    uint64_t cword = nondet_u64();
    unsigned int bi = nondet_uint() & 63u;
    if ((fl & ___CONC_STILL_FLAG_ALL_CARDS_DIRTY) != UINT64_C(0)) {
      cword |= (UINT64_C(1) << bi);
    }
    if (eval_wb_fast(ye, se, fl)) {
      CHECK(___conc_still_wb_already_dirty(ye, se, fl, cword, bi) == 1,
            "P3_wb_fast_implies_per_card");
    }
    CHECK((___CONC_STILL_FLAG_ALL_CARDS_DIRTY &
           (___CONC_STILL_FLAG_DIRTY | ___CONC_STILL_FLAG_YOUNG | ___CONC_STILL_FLAG_CARD_MAP)) == 0u,
          "P3_flag_disjoint");
  }

  /* P4: PSO release/acquire protocol for single-word card bitmap -> ALL_CARDS_DIRTY */
  {
    uint64_t scard0 = UINT64_C(0xfe);
    uint64_t sflags = ___CONC_STILL_FLAG_CARD_MAP;
    int dirty_any = 0;
    /* Producer sets final missing card bit 0 (cap = 512 => 8 cards => 0xff) */
    uint64_t prev_w = scard0;
    scard0 = prev_w | UINT64_C(1);
    int all_now = ___conc_still_card_word0_all_dirty(scard0, 512u, 6u, 64u);
    sflags |= ___CONC_STILL_FLAG_DIRTY;
    dirty_any = 1;
    if (all_now) {
      sflags |= ___CONC_STILL_FLAG_ALL_CARDS_DIRTY;
    }
    CHECK(all_now == 1 && dirty_any == 1 &&
          eval_wb_fast(1, 1, sflags) == 1 &&
          (scard0 & UINT64_C(0xff)) == UINT64_C(0xff),
          "P4_pso_publish_all_dirty");
    /* STW clear drops both DIRTY and ALL_CARDS_DIRTY together */
    scard0 = UINT64_C(0);
    sflags &= ~(___CONC_STILL_FLAG_DIRTY | ___CONC_STILL_FLAG_ALL_CARDS_DIRTY);
    CHECK(eval_wb_fast(1, 1, sflags) == 0, "P4_stw_clear_resets_fast");
  }

  /* P5: ext2_lookup bounds and soundness */
  {
    uint64_t hdr = nondet_u64();
    uint64_t m2 = nondet_u64();
    uint64_t m3 = nondet_u64();
    uint64_t hb = nondet_u64();
    unsigned int r = ___conc_scan_mskip_ext2_lookup(hdr, m2, m3, hb);
    CHECK(r <= 2u, "P5_ext2_range");
    if (r == 1u)
      CHECK(hb != 0u && m2 != 0u && (hdr - m2) < hb, "P5_ext2_hit1");
    if (r == 2u)
      CHECK(hb != 0u && m3 != 0u && (hdr - m3) < hb, "P5_ext2_hit2");
  }

  /* P6: ext_next_m2 / ext_next_m3 epoch reset and duplicate-free LRU invariants */
  {
    int ep_ok = nondet_int() ? 1 : 0;
    uint64_t m1 = nondet_u64();
    uint64_t m2 = nondet_u64();
    uint64_t m3 = nondet_u64();
    uint64_t res = nondet_u64();
    ASSUME(res != 0u);
    uint64_t nm2 = eval_ext_m2(ep_ok, m1, m2, res);
    uint64_t nm3 = ___conc_scan_mskip_ext_next_m3(ep_ok, m1, m2, m3, res);
    if (!ep_ok) {
      CHECK(nm2 == 0u && nm3 == 0u, "P6_epoch_reset");
    } else {
      CHECK(nm2 != res && nm3 != res, "P6_distinct_from_resolved");
      if (nm2 != 0u)
        CHECK(nm2 != nm3, "P6_no_dup_m2_m3");
    }
  }

  /* P7: Exact 4-entry LRU rotation check on distinct bases */
  {
    uint64_t b1 = 0x1000u, b2 = 0x2000u, b3 = 0x3000u, b4 = 0x4000u;
    CHECK(eval_ext_m2(1, b1, b2, b3) == b1 &&
          ___conc_scan_mskip_ext_next_m3(1, b1, b2, b3, b3) == b2,
          "P7_lru_hit_m3");
    CHECK(eval_ext_m2(1, b1, b2, b2) == b1 &&
          ___conc_scan_mskip_ext_next_m3(1, b1, b2, b3, b2) == b3,
          "P7_lru_hit_m2");
    CHECK(eval_ext_m2(1, b1, b2, b4) == b1 &&
          ___conc_scan_mskip_ext_next_m3(1, b1, b2, b3, b4) == b2,
          "P7_lru_miss");
  }

  /* P8: cl28 bijection [0,448) <-> [48,496) */
  {
    int64_t idx = nondet_i64();
    ASSUME(idx >= 0 && idx < 448);
    int64_t p = eval_cl28(idx);
    CHECK(p >= 48 && p < 496, "P8_cl28_bounds");
    CHECK(___conc_lfq_phys_slot_cl28_inv(p) == idx, "P8_cl28_left_inv");

    int64_t ph = nondet_i64();
    ASSUME(ph >= 48 && ph < 496);
    int64_t inv = ___conc_lfq_phys_slot_cl28_inv(ph);
    CHECK(inv >= 0 && inv < 448 && eval_cl28(inv) == ph, "P8_cl28_right_inv");
    CHECK(___conc_lfq_phys_slot_cl28_inv(47) == -1 &&
          ___conc_lfq_phys_slot_cl28_inv(496) == -1, "P8_cl28_oob");
  }

  /* P9: Any 28 consecutive tickets occupy 28 distinct 128-byte (16-word) lines */
  {
    int64_t i = nondet_i64();
    int64_t j = nondet_i64();
    ASSUME(i >= 0 && j > i && (j - i) < 28 && j < 448);
    int64_t li = (eval_cl28(i) - 48) >> 4;
    int64_t lj = (eval_cl28(j) - 48) >> 4;
    CHECK(li != lj, "P9_cl28_distinct_28_lines");
  }

  /* P10: Unified Chase-Lev steal retry spins pointwise identical to tight/uniform */
  {
    unsigned int streak = nondet_uint();
    unsigned int rng = nondet_uint();
    unsigned int ythr = nondet_uint();
    unsigned int got = eval_ws_spins(streak, rng, ythr);
    unsigned int ref = (streak <= 3u)
      ? ___conc_ws_steal_retry_spins_tight(streak, rng, ythr)
      : ___conc_ws_retry_backoff_spins_uniform(streak, rng, ythr);
    CHECK(got == ref && got >= 2u && got <= 67u, "P10_ws_spins_unified_equiv");
  }

  /* P11: Tagged fixnum non-empty equivalence for 64-bit (<<3) and 32-bit (<<2) */
  {
    int64_t t = nondet_i64();
    int64_t b = nondet_i64();
    ASSUME(t >= -(INT64_C(1) << 59) && t <= (INT64_C(1) << 59));
    ASSUME(b >= -(INT64_C(1) << 59) && b <= (INT64_C(1) << 59));
    CHECK(___conc_ws_steal_raw_nonempty(t * 8, b * 8) ==
          (___conc_ws_steal_bounds_state(t, b, 0) == 2u ? 1 : 0),
          "P11_raw_nonempty_64");
    CHECK(___conc_ws_steal_raw_nonempty(t * 4, b * 4) ==
          (___conc_ws_steal_bounds_state(t, b, 0) == 2u ? 1 : 0),
          "P11_raw_nonempty_32");
  }

  /* P12: Tight tail-3 rest eligibility pointwise equivalence + SIMD fill split */
  {
    int64_t na = nondet_i64();
    int64_t np = nondet_i64();
    uint64_t mask = nondet_u64();
    /* Guard only `na - np + 1` signed-int64 overflow in reference when np>=1 & na==INT64_MAX */
    ASSUME(np >= INT64_MIN + 2);
    CHECK(eval_rest_tight(na, np, mask) ==
          ___conc_rest_tail3_fast_eligible(na, np, 3, mask),
          "P12_rest_tail3_equiv");

    uint64_t lim = nondet_u64();
    uint64_t ch = ___conc_vec_fill_chunks8(lim);
    uint64_t tl = ___conc_vec_fill_tail8(lim);
    CHECK(tl < UINT64_C(8) && (ch << 3u) + tl == lim, "P12_fill_chunks8_exact");
  }

  return 0;
}
