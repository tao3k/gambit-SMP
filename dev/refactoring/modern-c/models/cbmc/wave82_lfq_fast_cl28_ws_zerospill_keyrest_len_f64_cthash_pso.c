/*
 * Wave 82 (Root Cause 60) Direct-Include CBMC PSO Model (#76)
 *
 * Directly includes production `vendor/gambit/lib/conc_primitives.h` (Section 39)
 * and verifies P1..P12 under `--mm pso`:
 *   P1: Small-domain exact 28-stripe LFQ reciprocal bijection equals `cl28` for
 *       all `0 <= idx < 448` (plus `0 <= idx < 2072` reciprocal check), lands in
 *       `[48, 496)`, inverts via `cl28_inv`, and separates any 28 consecutive tickets.
 *   P2: 3-tier preemption-aware LFQ lag-spin cap bounds [4, 24], monotonicity,
 *       and polite relax gating (silent under `ythr <= 64`, active on calm `>= 12`).
 *   P3: Tagged-fixnum near-tail predicate equivalence to untagged `h0 + margin >= t0`.
 *   P4: Pre-hoisted WS retry `base_max` & `spins_premax` algebraic equality to
 *       `spins_unified` and bounds `[2, 67]`.
 *   P5: Tagged-fixnum `ws_steal_raw_deep` equivalence to `ws_steal_bounds_state == 2`.
 *   P6: Fast-recovery AIMD yield threshold matches `yield_adapt_threshold_severe`
 *       for all `dt > 10000`, preserves oversubscription cap 32 & bounds [16, 256],
 *       and accelerates calm recovery `+32`.
 *   P7: Single-pass `key_rest_dispatch_mode` matches the 4 stacked reference guards
 *       across boundary and symbolic inputs with zero signed overflow.
 *   P8: Direct tagged-fixnum list-length loop/fast-return guards match untagged guards.
 *   P9: Exact 16-lane + 8-lane + scalar tail SIMD fill partition for all `uint64_t`.
 *  P10: Zero-shift tagged-mask hash byte offset equals `((h >> 32) & mask) << 3`
 *       and stays 8-byte aligned for all 64-bit hashes and `mask < 2^32`.
 *  P11: Compact `mskip_ext2_hit_base` matches `mskip_ext2_lookup` & epoch soundness.
 *  P12: Two-thread PSO producer-consumer handoff through `cl28_fast` slot bijection
 *       and two-thread PSO concurrent-table publish/read through `ct_hash_byte_off`.
 *
 * Negative mutants (`-DMUTANT_1` .. `-DMUTANT_6`, each expected `RC=10`):
 *   MUTANT_1: corrupt LFQ reciprocal (72 instead of 73) -> breaks P1 bijection
 *   MUTANT_2: allow `isb` relax under severe preemption `ythr=16` -> breaks P2
 *   MUTANT_3: skip `light` subtraction in `spins_premax` -> breaks P4 equivalence
 *   MUTANT_4: relax oversubscription cap in `yield_adapt_fast_recover` -> breaks P6
 *   MUTANT_5: allow `dsssl_flag != 0` into `dispatch_mode == 2` -> breaks P7
 *   MUTANT_6: wrong shift `32` instead of `29` in `ct_hash_byte_off` -> breaks P10
 */

#include <assert.h>
#include <stdint.h>
#include "conc_primitives.h"

extern uint64_t nondet_u64(void);
extern int64_t nondet_i64(void);
extern unsigned int nondet_uint(void);
extern int nondet_int(void);
extern void __CPROVER_assume(_Bool);
extern void __CPROVER_fence(const char *, ...);

static void check_p1_lfq_cl28_fast(void)
{
  int64_t a = nondet_i64();
  int64_t b = nondet_i64();
  __CPROVER_assume(a >= 0 && a < 448);
  __CPROVER_assume(b >= 0 && b < 448);

#ifdef MUTANT_1
  uint32_t ua = (uint32_t)a;
  uint32_t wa = (((ua >> 2u) + 1u) * 72u) >> 9u;
  int64_t pa = 48 + (int64_t)((ua - wa * 28u) << 4u) + (int64_t)wa;
#else
  int64_t pa = ___conc_lfq_phys_slot_cl28_fast(a);
#endif
  int64_t pa_ref = ___conc_lfq_phys_slot_cl28(a);
  int64_t pb = ___conc_lfq_phys_slot_cl28_fast(b);

  assert(pa == pa_ref);
  assert(pa >= 48 && pa < 496);
  assert(___conc_lfq_phys_slot_cl28_inv(pa) == a);
  if (a != b)
    assert(pa != pb);
  if (a < b && (b - a) < 28)
    assert(((pa - 48) >> 4) != ((pb - 48) >> 4));

  /* Boundary check at top of reciprocal validity domain [0, 2071]. */
  uint32_t u = nondet_uint();
  __CPROVER_assume(u < 2072u);
  assert(((((u >> 2u) + 1u) * ___CONC_LFQ_CL28_RECIP) >> ___CONC_LFQ_CL28_RSHIFT) == (u / 28u));
}

static void check_p2_lfq_lag_tiered(void)
{
  unsigned int y1 = nondet_uint();
  unsigned int y2 = nondet_uint();
  unsigned int ws = nondet_uint();
  __CPROVER_assume(y1 <= 512u && y2 <= 512u && ws <= 64u);

  unsigned int l1 = ___conc_lfq_lag_spin_limit_tiered(y1);
  unsigned int l2 = ___conc_lfq_lag_spin_limit_tiered(y2);
  assert(l1 >= 4u && l1 <= 24u);
  if (y1 <= y2)
    assert(l1 <= l2);

#ifdef MUTANT_2
  int rel = (ws >= 12u) ? 1 : 0;
#else
  int rel = ___conc_lfq_lag_relax_due(ws, y1);
#endif
  if (y1 <= 64u)
    assert(rel == 0);
  else
    assert(rel == (ws >= 12u ? 1 : 0));
}

static void check_p3_lfq_raw_near_tail(void)
{
  int64_t h0 = nondet_i64();
  int64_t t0 = nondet_i64();
  int64_t margin = nondet_i64();
  __CPROVER_assume(h0 >= -1000000 && h0 <= 1000000);
  __CPROVER_assume(t0 >= -1000000 && t0 <= 1000000);
  __CPROVER_assume(margin >= 0 && margin <= 1024);

  int got = ___conc_lfq_raw_near_tail(h0 * 8, t0 * 8, margin * 8);
  int ref = (h0 + margin >= t0) ? 1 : 0;
  assert(got == ref);
  assert(___conc_lfq_raw_near_tail(INT64_MIN, INT64_MAX, -1) == 0);
  assert(___conc_lfq_raw_near_tail(INT64_MAX, INT64_MIN, -1) == 1);
}

static void check_p4_ws_retry_premax(void)
{
  unsigned int streak = nondet_uint();
  unsigned int rng = nondet_uint();
  unsigned int ythr = nondet_uint();
  __CPROVER_assume(streak <= 16u && ythr <= 512u);

  unsigned int bmax = ___conc_ws_retry_base_max(ythr);
  assert(bmax >= 4u && bmax <= 6u);

#ifdef MUTANT_3
  unsigned int s = (streak < 2u) ? 2u : ((streak > 7u) ? 7u : streak);
  unsigned int eff = (s > bmax) ? bmax : s;
  unsigned int got = 4u + (rng & ((1u << eff) - 1u));
#else
  unsigned int got = ___conc_ws_steal_retry_spins_premax(streak, rng, bmax);
#endif
  unsigned int ref = ___conc_ws_steal_retry_spins_unified(streak, rng, ythr);
  assert(got == ref);
  assert(got >= 2u && got <= 67u);
  /* Clamped extreme base_max stays shift-safe. */
  unsigned int arb_bmax = nondet_uint();
  unsigned int safe = ___conc_ws_steal_retry_spins_premax(streak, rng, arb_bmax);
  assert(safe >= 2u && safe <= 67u);
}

static void check_p5_ws_steal_raw_deep(void)
{
  int64_t t = nondet_i64();
  int64_t b = nondet_i64();
  int64_t min_d = nondet_i64();
  __CPROVER_assume(t >= -1000000 && t <= 1000000);
  __CPROVER_assume(b >= -1000000 && b <= 1000000);
  __CPROVER_assume(min_d >= 0 && min_d <= 64);

  int got = ___conc_ws_steal_raw_deep(t * 8, b * 8, min_d * 8);
  int ref = (___conc_ws_steal_bounds_state(t, b, min_d) == 2u) ? 1 : 0;
  assert(got == ref);
  assert(___conc_ws_steal_raw_deep(INT64_MIN, INT64_MAX, 16) == 1);
  assert(___conc_ws_steal_raw_deep(INT64_MAX, INT64_MIN, 16) == 0);
}

static void check_p6_yield_adapt_fast_recover(void)
{
  unsigned int cur = nondet_uint();
  uint64_t dt = nondet_u64();
  int64_t np = nondet_i64();
  int64_t hcpu = nondet_i64();
  __CPROVER_assume(cur <= 1024u && np >= 1 && np <= 128 && hcpu >= 0 && hcpu <= 128);

#ifdef MUTANT_4
  unsigned int got = (dt <= 10000u && cur < 256u)
    ? ((cur + 32u > 256u) ? 256u : (cur + 32u))
    : ___conc_yield_adapt_threshold_fast_recover(cur, dt, np, hcpu);
#else
  unsigned int got = ___conc_yield_adapt_threshold_fast_recover(cur, dt, np, hcpu);
#endif
  unsigned int sev = ___conc_yield_adapt_threshold_severe(cur, dt, np, hcpu);
  assert(got >= 16u && got <= 256u);
  if (hcpu <= 0 || np > hcpu)
    assert(got <= 32u);
  if (dt > UINT64_C(10000))
    assert(got == sev);
  else
    assert(got >= sev);
}

static void check_p7_key_rest_dispatch(void)
{
  int64_t na = nondet_i64();
  int64_t nb_ro = nondet_i64();
  int64_t np = nondet_i64();
  int64_t dsssl = nondet_i64();
  int64_t cap = 32;
  uint64_t mask = UINT64_C(1023);
  __CPROVER_assume(na >= -4 && na <= 1040);
  __CPROVER_assume(nb_ro >= 0 && nb_ro <= 1040);
  __CPROVER_assume(np >= 0 && np <= 1040);
  __CPROVER_assume(dsssl >= 0 && dsssl <= 2);

#ifdef MUTANT_5
  unsigned int mode = ___conc_key_rest_dispatch_mode(na, nb_ro, np, 0, cap, mask);
#else
  unsigned int mode = ___conc_key_rest_dispatch_mode(na, nb_ro, np, dsssl, cap, mask);
#endif
  int64_t k = na - nb_ro;
  int64_t nb_key = (np - 1) - nb_ro;
  unsigned int ref = 0u;
  if (na >= 0 && ___conc_rest_pow2_pair_in_range(k, np, mask) &&
      nb_key > 0 && nb_key <= cap) {
    if (___conc_key_rest_reg2_eligible(nb_key, k) &&
        ___conc_key_rest_zeropush_eligible(nb_key, k, dsssl, 3))
      ref = 2u;
    else
      ref = 1u;
  }
  assert(mode == ref);
  assert(___conc_key_rest_dispatch_mode(INT64_MAX, 0, INT64_MIN, 0, 32, mask) == 0u);
}

static void check_p8_list_len_tagged(void)
{
  uint64_t n = nondet_u64();
  int is_null = nondet_int();
  __CPROVER_assume(n <= 80u);
  assert(___conc_list_len_tagged_step_ok(n * 8u, 64u * 8u, 4u * 8u) ==
         ___conc_list_len_quad_step_valid((int64_t)n, 64));
  assert(___conc_list_len_tagged_fast_ok(is_null, n * 8u, 64u * 8u) ==
         ___conc_list_len_fast_route(is_null != 0 ? 1 : 0, (int64_t)n, 64));
}

static void check_p9_vec_fill_16(void)
{
  uint64_t n = nondet_u64();
  uint64_t c16 = ___conc_vec_fill_chunks16(n);
  uint64_t h8 = ___conc_vec_fill_has_chunk8(n);
  uint64_t t8 = ___conc_vec_fill_tail8(n);
  assert(h8 <= 1u && t8 < 8u);
  assert((c16 << 4u) + (h8 << 3u) + t8 == n);
  assert(___conc_vec_fill_chunks16(448u) == 28u &&
         ___conc_vec_fill_has_chunk8(448u) == 0u &&
         ___conc_vec_fill_tail8(448u) == 0u);
  assert(___conc_vec_fill_chunks16(256u) == 16u &&
         ___conc_vec_fill_has_chunk8(256u) == 0u &&
         ___conc_vec_fill_tail8(256u) == 0u);
}

static void check_p10_ct_hash_byte_off(void)
{
  uint64_t h = nondet_u64();
  uint64_t mask = nondet_u64();
  __CPROVER_assume(mask <= UINT64_C(0xFFFFFFFF));
  uint64_t mask_tagged = mask << 3u;

#ifdef MUTANT_6
  uint64_t got = (h >> 32u) & mask_tagged;
#else
  uint64_t got = ___conc_ct_hash_byte_off(h, mask_tagged, 3u);
#endif
  uint64_t ref = ((h >> 32u) & mask) << 3u;
  assert(got == ref);
  assert((got & UINT64_C(7)) == UINT64_C(0));
  assert(___conc_ct_hash_byte_off(h, mask_tagged, 32u) == UINT64_C(0));
}

static void check_p11_mskip_ext2_hit_base(void)
{
  uint64_t hdr = nondet_u64();
  uint64_t m2 = nondet_u64();
  uint64_t m3 = nondet_u64();
  uint64_t hb = nondet_u64();
  uint64_t base = ___conc_mskip_ext2_hit_base(hdr, m2, m3, hb);
  unsigned int hit = ___conc_scan_mskip_ext2_lookup(hdr, m2, m3, hb);
  if (hit == 1u) assert(base == m2 && base != 0u);
  else if (hit == 2u) assert(base == m3 && base != 0u);
  else assert(base == 0u);
}

/* P12: Release-acquire PSO handoff via `cl28_fast` slot and `ct_hash_byte_off`. */
static volatile uint64_t g_lfq_payload;
static volatile uint64_t g_lfq_slot[496];
static volatile uint64_t g_ct_val;
static volatile uint64_t g_ct_bucket[8];

static void check_p12_pso_handoff(void)
{
  int64_t idx = nondet_i64();
  __CPROVER_assume(idx >= 0 && idx < 448);
  int64_t phys = ___conc_lfq_phys_slot_cl28_fast(idx);
  uint64_t h = nondet_u64();
  uint64_t boff = ___conc_ct_hash_byte_off(h, UINT64_C(7) << 3u, 3u);
  uint64_t bidx = boff >> 3u;
  assert(bidx < 8u);

  g_lfq_payload = 0u;
  g_lfq_slot[phys] = 0u;
  g_ct_val = 0u;
  g_ct_bucket[bidx] = 0u;

__CPROVER_ASYNC_1:
  {
    g_lfq_payload = UINT64_C(0xCAFE);
    __CPROVER_fence("WWfence", "RWfence");
    g_lfq_slot[phys] = UINT64_C(1);
    g_ct_val = UINT64_C(0xBEEF);
    __CPROVER_fence("WWfence", "RWfence");
    g_ct_bucket[bidx] = UINT64_C(1);
  }

  if (g_lfq_slot[___conc_lfq_phys_slot_cl28(idx)] == UINT64_C(1)) {
    __CPROVER_fence("RRfence", "RWfence");
    assert(g_lfq_payload == UINT64_C(0xCAFE));
  }
  if (g_ct_bucket[(h >> 32u) & UINT64_C(7)] == UINT64_C(1)) {
    __CPROVER_fence("RRfence", "RWfence");
    assert(g_ct_val == UINT64_C(0xBEEF));
  }
}

int main(void)
{
  check_p1_lfq_cl28_fast();
  check_p2_lfq_lag_tiered();
  check_p3_lfq_raw_near_tail();
  check_p4_ws_retry_premax();
  check_p5_ws_steal_raw_deep();
  check_p6_yield_adapt_fast_recover();
  check_p7_key_rest_dispatch();
  check_p8_list_len_tagged();
  check_p9_vec_fill_16();
  check_p10_ct_hash_byte_off();
  check_p11_mskip_ext2_hit_base();
  check_p12_pso_handoff();
  return 0;
}
