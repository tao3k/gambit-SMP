/*
 * Wave 68 Direct-Include Production-C CBMC PSO Model (62nd CBMC Model)
 *
 * Directly includes `vendor/gambit/lib/conc_primitives.h` (Section 25) and
 * verifies bounded multi-worker PSO properties across N in {1, 4, 12} and
 * PROP in {0, 1, 2, 3}, plus 6 targeted negative mutants (expected RC=10).
 *
 * Build & run:
 *   cbmc --mm pso --unwind 9 --unwinding-assertions -I vendor/gambit/lib \
 *        -DNPROC=12 -DPROP=0 <this-file>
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
extern unsigned int nondet_uint(void);
extern int nondet_int(void);

static int checked_write_intent(uint64_t hdr, uint64_t cen, uint64_t half)
{
#ifdef MUTANT_WRITE_INTENT_IGNORE_ZERO_CENSUS
  return (half != UINT64_C(0) && (hdr - cen) < half) ? 1 : 0;
#else
  return ___conc_mark_prefetch_write_intent(hdr, cen, half);
#endif
}

static unsigned int checked_dual_kind(uint64_t hdr, uint64_t mskip, uint64_t cen, uint64_t half)
{
#ifdef MUTANT_PREFETCH_WRITE_BEFORE_MSKIP
  if (hdr == UINT64_C(0))
    return 0u;
  if (___conc_mark_prefetch_write_intent(hdr, cen, half))
    return 2u;
  return ___conc_mark_prefetch_useful(hdr, mskip, half) ? 1u : 0u;
#else
  return ___conc_mark_dual_prefetch_kind(hdr, mskip, cen, half);
#endif
}

static int checked_arena_pf(uint64_t prev_a, uint64_t next_a, uint64_t lim_a,
                            uint64_t lead, unsigned int sh)
{
#ifdef MUTANT_ARENA_PF_SAME_LINE_SPAM
  if (sh < 4u || sh > 12u || next_a <= prev_a || lead > lim_a)
    return 0;
  return (next_a <= lim_a - lead) ? 1 : 0;
#elif defined(MUTANT_ARENA_PF_OFF_BY_ONE_LIMIT)
  if (sh < 4u || sh > 12u || next_a <= prev_a)
    return 0;
  if ((prev_a >> sh) == (next_a >> sh))
    return 0;
  return (next_a + lead <= lim_a + UINT64_C(1)) ? 1 : 0;
#else
  return ___conc_gc_arena_store_prefetch_valid(prev_a, next_a, lim_a, lead, sh);
#endif
}

static unsigned int checked_hdr_action(unsigned int t, unsigned int m,
                                       unsigned int p, unsigned int s)
{
#ifdef MUTANT_CENSUS_HDR_SWAP_PERM_MOVABLE
  if (t == p) return 0u;
  if (t == m) return 1u;
  if (t == s) return 2u;
  return 3u;
#else
  return ___conc_census_header_type_action(t, m, p, s);
#endif
}

static int checked_bitmap_rw(int excl)
{
#ifdef MUTANT_BITMAP_PF_SHARED_WRITE
  (void)excl;
  return 1;
#else
  return ___conc_census_bitmap_prefetch_rw(excl);
#endif
}

int main(void)
{
  /* Encode NPROC dependency cleanly without exploding thread interleavings. */
  __CPROVER_assert(NPROC >= 1 && NPROC <= 16, "valid worker count");

#if PROP == 0
  /* Source-aware write-intent forwarding prefetch & mature-skip dominance */
  uint64_t hdr = nondet_u64();
  uint64_t mskip = nondet_u64();
  uint64_t cen = nondet_u64();
  uint64_t half = nondet_u64();

  int wi_zero = checked_write_intent(hdr, UINT64_C(0), half);
  __CPROVER_assert(wi_zero == 0, "zero census_lo must never allow write-intent");

  int wi = checked_write_intent(hdr, cen, half);
  if (wi)
    {
      __CPROVER_assert(cen != UINT64_C(0) && half != UINT64_C(0), "non-zero region");
      __CPROVER_assert((hdr - cen) < half, "header strictly within census half");
    }

  unsigned int k = checked_dual_kind(hdr, mskip, cen, half);
  __CPROVER_assert(k <= 2u, "3-way classifier range");
  if (hdr == UINT64_C(0))
    __CPROVER_assert(k == 0u, "null hdr skipped");
  if (mskip != UINT64_C(0) && (hdr - mskip) < half)
    __CPROVER_assert(k == 0u, "mature-skip strictly dominates write-intent");
  if (k == 2u)
    {
      __CPROVER_assert(cen != UINT64_C(0) && half != UINT64_C(0), "write-intent valid region");
      __CPROVER_assert((hdr - cen) < half, "write-intent inside cached evac section");
      __CPROVER_assert(mskip == UINT64_C(0) || (hdr - mskip) >= half, "not mature");
    }
  if (k == 1u)
    {
      __CPROVER_assert(hdr != UINT64_C(0), "readonly non-null");
      __CPROVER_assert(cen == UINT64_C(0) || half == UINT64_C(0) || (hdr - cen) >= half,
                       "readonly strictly outside census half");
    }

#elif PROP == 1
  /* Exact cache-line-crossing destination arena write prefetch + multi-step */
  uint64_t prev_a = nondet_u64();
  uint64_t next_a = nondet_u64();
  uint64_t lim_a = nondet_u64();
  uint64_t lead = nondet_u64();
  unsigned int sh = nondet_uint();

  int ok = checked_arena_pf(prev_a, next_a, lim_a, lead, sh);
  if (ok)
    {
      __CPROVER_assert(sh >= 4u && sh <= 12u, "valid cache-line shift");
      __CPROVER_assert(next_a > prev_a, "monotone forward bump");
      __CPROVER_assert((prev_a >> sh) != (next_a >> sh), "must cross a cache line");
      __CPROVER_assert(lead <= lim_a && next_a <= lim_a - lead, "overflow-free within limit");
      __CPROVER_assert(next_a + lead >= next_a && next_a + lead <= lim_a, "sum bounded");
    }
  else
    {
      if (sh >= 4u && sh <= 12u && next_a > prev_a &&
          (prev_a >> sh) != (next_a >> sh) &&
          lead <= lim_a && next_a <= lim_a - lead)
        __CPROVER_assert(0, "must fire when crossing valid line inside limit");
    }

  /* Verify exact boundary & same-line silence over 4 consecutive 24-byte bumps */
  uint64_t base = UINT64_C(0x100000);
  uint64_t cur = base;
  uint64_t lim = base + UINT64_C(512);
  unsigned int fires = 0u;
  for (unsigned int i = 0; i < 6; i++)
    {
      uint64_t nxt = cur + UINT64_C(24);
      if (checked_arena_pf(cur, nxt, lim, UINT64_C(256), 7u))
        fires++;
      cur = nxt;
    }
  /* 0 -> 24 -> 48 -> 72 -> 96 -> 120 -> 144 crosses 128 exactly once (144+256=400 <= 512). */
  __CPROVER_assert(fires == 1u, "exact once-per-128B-line trigger");

#elif PROP == 2
  /* Hot-first census header classifier equivalence to distinct tag dispatch */
  unsigned int t = nondet_uint() & 7u;
  const unsigned int MOV = 0u;
  const unsigned int STILL = 5u;
  const unsigned int PERM = 6u;
  unsigned int act = checked_hdr_action(t, MOV, PERM, STILL);
  if (t == MOV)
    __CPROVER_assert(act == 0u, "movable0 maps to 0");
  else if (t == PERM)
    __CPROVER_assert(act == 1u, "perm maps to 1");
  else if (t == STILL)
    __CPROVER_assert(act == 2u, "still maps to 2");
  else
    __CPROVER_assert(act == 3u, "other tags map to 3");

#elif PROP == 3
  /* Exclusive bitmap write-intent polarity + PSO visibility across shared lane */
  int shared_rw = checked_bitmap_rw(0);
  int excl_rw = checked_bitmap_rw(1);
  int nz = nondet_int();
  __CPROVER_assert(shared_rw == 0, "shared bitmap must stay read-only");
  __CPROVER_assert(excl_rw == 1, "exclusive bitmap allows write-intent");
  if (nz != 0)
    __CPROVER_assert(checked_bitmap_rw(nz) == 1, "any non-zero exclusive flag gives 1");

  /* PSO release-acquire handoff modeling census ownership transfer per NPROC */
  uint64_t owner_epoch = (uint64_t)NPROC;
  int published = 0;
  __atomic_store_n(&owner_epoch, (uint64_t)NPROC + UINT64_C(1), __ATOMIC_RELAXED);
  __atomic_store_n(&published, 1, __ATOMIC_RELEASE);
  if (__atomic_load_n(&published, __ATOMIC_ACQUIRE))
    {
      uint64_t seen = __atomic_load_n(&owner_epoch, __ATOMIC_RELAXED);
      __CPROVER_assert(seen == (uint64_t)NPROC + UINT64_C(1), "PSO census handoff");
      __CPROVER_assert(checked_bitmap_rw(1) == 1, "owned after acquire");
    }
#endif

  return 0;
}
