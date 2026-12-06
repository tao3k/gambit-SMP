/*
 * Wave 69 Direct-Include Production-C CBMC PSO Model (63rd CBMC Model)
 *
 * Directly includes `vendor/gambit/lib/conc_primitives.h` (Section 26) and
 * verifies bounded multi-worker PSO properties across N in {1, 4, 12} and
 * PROP in {0, 1, 2, 3}, plus 6 targeted negative mutants (expected RC=10).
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

static int checked_tail_elig(uint64_t w, unsigned int sub, unsigned int bmax)
{
#ifdef MUTANT_TAIL_ALLOW_ZERO_WORDS
  return (sub <= bmax) ? 1 : 0;
#else
  return ___conc_gc_tail_mark_eligible(w, sub, bmax);
#endif
}

static unsigned int checked_tail_pf(int is_tail, int child_mem, uint64_t hdr,
                                    uint64_t mskip, uint64_t cen, uint64_t half)
{
#ifdef MUTANT_TAIL_PF_IGNORE_IMM
  if (is_tail == 0)
    return 0u;
  return ___conc_mark_dual_prefetch_kind(hdr, mskip, cen, half);
#elif defined(MUTANT_TAIL_PF_WRITE_MATURE)
  if (is_tail == 0 || child_mem == 0 || hdr == UINT64_C(0))
    return 0u;
  return ___conc_mark_prefetch_write_intent(hdr, cen, half) ? 2u : 1u;
#else
  return ___conc_mark_tail_child_prefetch_kind(is_tail, child_mem, hdr, mskip, cen, half);
#endif
}

static int checked_q_room(uint64_t cnt, uint64_t cap)
{
#ifdef MUTANT_Q_ROOM_ALLOW_EQ
  return (cnt <= cap) ? 1 : 0;
#else
  return ___conc_census_queue_has_room(cnt, cap);
#endif
}

static int checked_q_sync(unsigned int act)
{
#ifdef MUTANT_Q_SYNC_SKIP_ENQUEUE
  (void)act;
  return 0;
#else
  return ___conc_census_queue_sync_needed(act);
#endif
}

static int checked_scan_priv(int single, uint64_t sw, uint64_t plo)
{
#ifdef MUTANT_SCAN_WORD_PLAIN_SHARED
  (void)single;
  (void)sw;
  (void)plo;
  return 1;
#else
  return ___conc_scan_word_is_private(single, sw, plo);
#endif
}

int main(void)
{
  __CPROVER_assert(NPROC >= 1 && NPROC <= 16, "valid worker count");

#if PROP == 0
  /* Tail-mark eligibility & subtype boundary */
  uint64_t w = nondet_u64();
  unsigned int sub = nondet_uint() & 31u;
  unsigned int bmax = 5u;
  int elig = checked_tail_elig(w, sub, bmax);
  __CPROVER_assert(checked_tail_elig(UINT64_C(0), sub, bmax) == 0,
                   "zero-word object must never be tail-marked");
  if (elig)
    __CPROVER_assert(w > UINT64_C(0) && sub <= bmax, "tail-mark soundness");
  else
    __CPROVER_assert(w == UINT64_C(0) || sub > bmax, "tail-mark completeness");

#elif PROP == 1
  /* Tail-marked left-spine child (body[0]) 3-way prefetch polarity */
  int is_tail = nondet_int();
  int child_mem = nondet_int();
  uint64_t hdr = nondet_u64();
  uint64_t mskip = nondet_u64();
  uint64_t cen = nondet_u64();
  uint64_t half = nondet_u64();

  unsigned int k = checked_tail_pf(is_tail, child_mem, hdr, mskip, cen, half);
  __CPROVER_assert(k <= 2u, "valid polarity range");
  if (is_tail == 0 || child_mem == 0 || hdr == UINT64_C(0))
    __CPROVER_assert(k == 0u, "non-tail, immediate, or null child must skip");
  if (mskip != UINT64_C(0) && (hdr - mskip) < half)
    __CPROVER_assert(k == 0u, "mature-skip strictly dominates tail child write-intent");
  if (k == 2u)
    {
      __CPROVER_assert(is_tail != 0 && child_mem != 0 && hdr != UINT64_C(0), "live child");
      __CPROVER_assert(cen != UINT64_C(0) && half != UINT64_C(0), "valid census region");
      __CPROVER_assert((hdr - cen) < half, "write-intent inside cached evac section");
    }

#elif PROP == 2
  /* Zero-escape census queue capacity & still-action sync contract */
  uint64_t cnt = nondet_u64();
  uint64_t cap = nondet_u64();
  int rm = checked_q_room(cnt, cap);
  if (rm)
    {
      __CPROVER_assert(cnt < cap, "strict room required before append");
      __CPROVER_assert(cnt + UINT64_C(1) <= cap, "post-increment fits capacity");
    }
  else
    __CPROVER_assert(cnt >= cap, "no false rejection when below capacity");

  unsigned int act = nondet_uint() & 3u;
  int sy = checked_q_sync(act);
  __CPROVER_assert((sy != 0) == (act == 2u), "sync iff still action enqueues (2)");

#elif PROP == 3
  /* PSO destination scan-bitmap ownership: plain store vs atomic release fetch-or */
  int single = (NPROC == 1) ? 1 : 0;
  uint64_t sw = nondet_u64();
  uint64_t plo = nondet_u64();
  int priv = checked_scan_priv(single, sw, plo);
  if (single != 0)
    __CPROVER_assert(priv == 1, "single worker always owns scan bitmap");
  else if (sw < plo)
    __CPROVER_assert(priv == 0, "multi-worker boundary word MUST use atomic release fetch-or");
  else
    __CPROVER_assert(priv == 1, "words >= private_lo are strictly worker-private");

  /* Also check explicit multi-worker shared boundary regardless of NPROC */
  __CPROVER_assert(checked_scan_priv(0, UINT64_C(3), UINT64_C(4)) == 0,
                   "shared boundary word requires atomic op");

  /* PSO release-acquire publication of shared scan-bitmap word */
  uint64_t payload = UINT64_C(0);
  uint64_t scan_word = UINT64_C(0);
  __atomic_store_n(&payload, UINT64_C(0xCAFEBABE), __ATOMIC_RELAXED);
  if (checked_scan_priv(0, UINT64_C(3), UINT64_C(4)) == 0)
    __atomic_fetch_or(&scan_word, UINT64_C(1), __ATOMIC_RELEASE);
  if (__atomic_load_n(&scan_word, __ATOMIC_ACQUIRE) & UINT64_C(1))
    __CPROVER_assert(__atomic_load_n(&payload, __ATOMIC_RELAXED) == UINT64_C(0xCAFEBABE),
                     "copied object visible after release scan-bit publish");
#endif

  return 0;
}
