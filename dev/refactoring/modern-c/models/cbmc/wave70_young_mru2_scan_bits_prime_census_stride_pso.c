/*
 * Wave 70 Direct-Include Production-C CBMC PSO Model (64th CBMC Model)
 *
 * Directly includes `vendor/gambit/lib/conc_primitives.h` (Section 27) and
 * verifies bounded multi-worker PSO properties across N in {1, 4, 12} and
 * PROP in {0, 1, 2, 3}, plus 6 targeted negative mutants (expected RC=10):
 *   - MUTANT_MRU2_IGNORE_SECONDARY
 *   - MUTANT_MRU2_WRITE_OVERRIDES_MATURE
 *   - MUTANT_SCAN_BITS_PF_ALLOW_EQ_TOTAL
 *   - MUTANT_SCAN_BITS_PF_DROP_STRIDE
 *   - MUTANT_PRIME_COUNT_EXCEEDS_N
 *   - MUTANT_CENSUS_STRIDE_OVERFLOW_OR_OOB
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

static unsigned int checked_mru2_hit(uint64_t hdr, uint64_t y0, uint64_t y1, uint64_t half)
{
#ifdef MUTANT_MRU2_IGNORE_SECONDARY
  return ___conc_mark_prefetch_write_intent(hdr, y0, half) ? 1u : 0u;
#else
  return ___conc_mark_young_mru2_hit(hdr, y0, y1, half);
#endif
}

static unsigned int checked_dual_pf_mru2(uint64_t hdr, uint64_t mskip,
                                         uint64_t y0, uint64_t y1, uint64_t half)
{
#ifdef MUTANT_MRU2_WRITE_OVERRIDES_MATURE
  if (hdr == UINT64_C(0))
    return 0u;
  if (___conc_mark_young_mru2_hit(hdr, y0, y1, half) != 0u)
    return 2u;
  return ___conc_mark_prefetch_useful(hdr, mskip, half) ? 1u : 0u;
#else
  return ___conc_mark_dual_prefetch_kind_mru2(hdr, mskip, y0, y1, half);
#endif
}

static int checked_scan_bits_pf(uint64_t w, uint64_t total, uint64_t look, uint64_t mask)
{
#ifdef MUTANT_SCAN_BITS_PF_ALLOW_EQ_TOTAL
  if ((w & mask) != UINT64_C(0))
    return 0;
  if (look == UINT64_C(0) || w >= total)
    return 0;
  return ((total - w) >= look) ? 1 : 0;
#elif defined(MUTANT_SCAN_BITS_PF_DROP_STRIDE)
  if (look == UINT64_C(0) || w >= total)
    return 0;
  return ((total - w) > look) ? 1 : 0;
#else
  return ___conc_scan_bits_prefetch_valid(w, total, look, mask);
#endif
}

static int64_t checked_prime_count(int64_t n, int64_t cap)
{
#ifdef MUTANT_PRIME_COUNT_EXCEEDS_N
  if (n <= INT64_C(0) || cap <= INT64_C(0))
    return INT64_C(0);
  return cap;
#else
  return ___conc_mark_cells_prime_count(n, cap);
#endif
}

static uint64_t checked_census_stride(uint64_t count, uint64_t cap,
                                      uint64_t near_d, uint64_t far_d, uint64_t mask)
{
#ifdef MUTANT_CENSUS_STRIDE_OVERFLOW_OR_OOB
  if ((count & mask) != UINT64_C(0) || count >= cap)
    return UINT64_C(0);
  if (far_d > near_d && (cap - count) >= far_d)
    return far_d;
  if (near_d > UINT64_C(0) && (cap - count) > near_d)
    return near_d;
  return UINT64_C(0);
#else
  return ___conc_census_queue_store_stride(count, cap, near_d, far_d, mask);
#endif
}

int main(void)
{
  /* Simulated multi-worker disjoint ownership slots under PSO. */
  uint64_t worker_id = (uint64_t)(nondet_uint() % (unsigned int)NPROC);
  assert(worker_id < (uint64_t)NPROC);

#if PROP == 0
  /* PROP 0: Two-entry young MRU hit classification + strict mature-skip dominance. */
  {
    const uint64_t half = UINT64_C(524288); /* 65536 words * 8B */
    uint64_t y0 = UINT64_C(0x10000000) + worker_id * (half * UINT64_C(2));
    uint64_t y1 = UINT64_C(0x40000000) + worker_id * (half * UINT64_C(2));
    uint64_t mskip = UINT64_C(0x70000000);
    uint64_t off = nondet_u64() % half;

    /* Primary hit returns 1 and promotes to write-intent (2). */
    assert(checked_mru2_hit(y0 + off, y0, y1, half) == 1u);
    assert(checked_dual_pf_mru2(y0 + off, mskip, y0, y1, half) == 2u);

    /* Secondary hit returns 2 and promotes to write-intent (2). */
    assert(checked_mru2_hit(y1 + off, y0, y1, half) == 2u);
    assert(checked_dual_pf_mru2(y1 + off, mskip, y0, y1, half) == 2u);

    /* Mature-skip strictly dominates even if aliased with y0 or y1. */
    assert(checked_dual_pf_mru2(y0 + off, y0, y0, y1, half) == 0u);
    assert(checked_dual_pf_mru2(y1 + off, y1, y0, y1, half) == 0u);
    assert(checked_dual_pf_mru2(mskip + off, mskip, y0, y1, half) == 0u);

    /* Null header and zero half-size are safe. */
    assert(checked_dual_pf_mru2(UINT64_C(0), mskip, y0, y1, half) == 0u);
    assert(checked_mru2_hit(y0 + off, y0, y1, UINT64_C(0)) == 0u);

    /* Arbitrary nondet header stays in {0, 1, 2} and obeys read-only outside y0/y1. */
    uint64_t rhdr = nondet_u64();
    uint64_t rmsk = nondet_u64();
    uint64_t ry0 = nondet_u64();
    uint64_t ry1 = nondet_u64();
    uint64_t rhalf = nondet_u64();
    unsigned int k = checked_dual_pf_mru2(rhdr, rmsk, ry0, ry1, rhalf);
    assert(k <= 2u);
    if (rhdr == UINT64_C(0))
      assert(k == 0u);
    if (rmsk != UINT64_C(0) && (rhdr - rmsk) < rhalf)
      assert(k == 0u);
  }
#elif PROP == 1
  /* PROP 1: Destination scan-bitmap write-intent prefetch bounds & alignment. */
  {
    uint64_t w = nondet_u64();
    uint64_t total = nondet_u64();
    uint64_t look = nondet_u64();
    uint64_t mask = UINT64_C(15);
    int ok = checked_scan_bits_pf(w, total, look, mask);
    assert(ok == 0 || ok == 1);
    if (ok)
      {
        assert((w & mask) == UINT64_C(0));
        assert(look > UINT64_C(0));
        assert(w < total);
        assert((total - w) > look);
        /* No 64-bit wraparound and strictly in-bounds. */
        assert(w + look > w);
        assert(w + look < total);
      }
    /* Boundary: exact w + 16 == 2048 must be rejected; w=16 accepted; w=17 rejected. */
    assert(checked_scan_bits_pf(UINT64_C(2032), UINT64_C(2048), UINT64_C(16), mask) == 0);
    assert(checked_scan_bits_pf(UINT64_C(16), UINT64_C(2048), UINT64_C(16), mask) == 1);
    assert(checked_scan_bits_pf(UINT64_C(17), UINT64_C(2048), UINT64_C(16), mask) == 0);
  }
#elif PROP == 2
  /* PROP 2: Bounded cold-start prime count + safe bounded array read under PSO. */
  {
    int64_t n = nondet_i64();
    int64_t cap = nondet_i64();
    int64_t p = checked_prime_count(n, cap);
    if (n <= INT64_C(0) || cap <= INT64_C(0))
      assert(p == INT64_C(0));
    else
      {
        assert(p >= INT64_C(0));
        assert(p <= n);
        assert(p <= cap);
      }
    /* Concrete bounded batch priming loop (0..8 slots, cap=4). */
    uint64_t cells[8];
    int64_t bn = (int64_t)(nondet_uint() % 9u);
    int64_t i;
    for (i = 0; i < bn; i++)
      cells[i] = UINT64_C(0x20000000) + worker_id * UINT64_C(64) + (uint64_t)i * UINT64_C(8);
    int64_t bp = checked_prime_count(bn, INT64_C(4));
    assert(bp >= 0 && bp <= bn && bp <= 4);
    for (i = 0; i < bp; i++)
      {
        assert(i < bn);
        assert(cells[i] != UINT64_C(0));
      }
  }
#else
  /* PROP 3: Two-tier streaming store prefetch stride bounds & priority. */
  {
    uint64_t count = nondet_u64();
    uint64_t cap = nondet_u64();
    uint64_t near_d = UINT64_C(64);
    uint64_t far_d = UINT64_C(128);
    uint64_t mask = UINT64_C(15);
    uint64_t s = checked_census_stride(count, cap, near_d, far_d, mask);
    assert(s == UINT64_C(0) || s == near_d || s == far_d);
    if (s != UINT64_C(0))
      {
        assert((count & mask) == UINT64_C(0));
        assert(count < cap);
        assert((cap - count) > s);
        assert(count + s > count);
        assert(count + s < cap);
      }
    /* Exact priority and boundary checks (near=64, far=128). */
    assert(checked_census_stride(UINT64_C(0), UINT64_C(129), near_d, far_d, mask) == far_d);
    assert(checked_census_stride(UINT64_C(0), UINT64_C(128), near_d, far_d, mask) == near_d);
    assert(checked_census_stride(UINT64_C(0), UINT64_C(65), near_d, far_d, mask) == near_d);
    assert(checked_census_stride(UINT64_C(0), UINT64_C(64), near_d, far_d, mask) == UINT64_C(0));
    assert(checked_census_stride(UINT64_C(1), UINT64_C(1024), near_d, far_d, mask) == UINT64_C(0));
    /* High-address wraparound safety near UINT64_MAX. */
    assert(checked_census_stride(UINT64_MAX - UINT64_C(15), UINT64_MAX, near_d, far_d, mask) == UINT64_C(0));
  }
#endif

  return 0;
}
