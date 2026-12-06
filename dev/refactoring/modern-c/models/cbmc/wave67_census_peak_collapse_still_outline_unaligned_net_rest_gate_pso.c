/*
 * Wave 67 Direct-Include Production-C CBMC PSO Weak-Memory Verification Model
 *
 * Directly includes `vendor/gambit/lib/conc_primitives.h` (Section 24) and
 * verifies:
 *   PROP=0 : Unconditional three-in-one census peak fast-skip
 *            (`___conc_census_fast_peak_init`, `___conc_census_peak_fast_skip`)
 *            equivalence vs separate three-branch peak/large-count updates.
 *   PROP=1 : Outlined still-object action classifier (`___conc_census_still_action`:
 *            skip minor-old/marked, mark-only leaf, mark+enqueue pointer still).
 *   PROP=2 : Strict-C23 unaligned pointer-array byte-offset guard
 *            (`___conc_unaligned_ptr_elem_offset_valid`, zero multiplication
 *            overflow up to UINT64_MAX, exact `memcpy` round-trip at odd offset).
 *   PROP=3 : Fused tail-3 rest-argument entry gate
 *            (`___conc_rest_tail3_fast_eligible` exact iff `mode == 0` and
 *            `i <= 1023 && np <= 1023`) + bounded PSO worker loop.
 *
 * Mutants (all 6 MUST be killed with CBMC RC=10 at N=12):
 *   -DMUTANT_PEAK_INIT_IGNORE_LARGEST
 *   -DMUTANT_PEAK_INIT_IGNORE_LIMIT
 *   -DMUTANT_STILL_ENQUEUE_MINOR_OLD
 *   -DMUTANT_UNALIGNED_OFF_BY_ONE
 *   -DMUTANT_UNALIGNED_ALLOW_ZERO_SIZE
 *   -DMUTANT_TAIL3_ALLOW_TWO
 */

#include <assert.h>
#include <stdint.h>
#include <string.h>

extern void __CPROVER_assume(__CPROVER_bool);
extern void __CPROVER_fence(const char *kind, ...);

#define ___CONC_STANDALONE_MODEL 1
#define ___CONC_VOLATILE volatile
#define ___CONC_LIKELY(x) (x)
#define ___CONC_UNLIKELY(x) (x)
#define ___CONC_CPU_RELAX() ((void)0)
#define ___CONC_MUTEX_SPIN_LIMIT 2u
#define ___CONC_COND_SPIN_LIMIT 2u
#define ___CONC_FUTEX_WAIT_U32(addr, expected) ((void)(addr), (void)(expected))
#define ___CONC_FUTEX_WAKE_ONE_U32(addr) ((void)(addr))
#define ___CONC_FUTEX_WAKE_ALL_U32(addr) ((void)(addr))
#define ___CONC_U32_LOAD_RELAXED(p) (*(p))
#define ___CONC_U32_LOAD_ACQUIRE(p) (*(p))
#define ___CONC_U32_STORE_RELEASE(p, v) (*(p) = (v))
#define ___CONC_U32_XCHG_RELEASE(p, v) (*(p) = (v))
#define ___CONC_U32_CAS_ACQ(p, exp_p, des) ((*(p) == *(exp_p)) ? (*(p) = (des), 1) : (*(exp_p) = *(p), 0))
#define ___CONC_U32_CAS_RELAXED(p, exp_p, des) ___CONC_U32_CAS_ACQ((p), (exp_p), (des))
#define ___CONC_U32_FETCH_ADD_SEQ_CST(p, v) ((*(p) += (v)) - (v))
#define ___CONC_U32_FETCH_SUB_SEQ_CST(p, v) ((*(p) -= (v)) + (v))

#include "conc_primitives.h"

#ifndef NPROC
#define NPROC 12
#endif

#ifndef PROP
#define PROP 0
#endif

extern uint64_t nondet_u64(void);
extern int64_t nondet_i64(void);
extern int nondet_int(void);

static uint64_t model_peak_init(uint64_t sm, uint64_t lr, uint64_t sl)
{
#ifdef MUTANT_PEAK_INIT_IGNORE_LARGEST
  (void)lr;
  return (sm < sl) ? sm : sl;
#elif defined(MUTANT_PEAK_INIT_IGNORE_LIMIT)
  (void)sl;
  return (sm < lr) ? sm : lr;
#else
  return ___conc_census_fast_peak_init(sm, lr, sl);
#endif
}

static unsigned int model_still_action(int is_minor, int is_young, int marked, int has_ptrs)
{
#ifdef MUTANT_STILL_ENQUEUE_MINOR_OLD
  (void)is_minor; (void)is_young;
  if (marked != 0) return 0u;
  return (has_ptrs != 0) ? 2u : 1u;
#else
  return ___conc_census_still_action(is_minor, is_young, marked, has_ptrs);
#endif
}

static int model_unaligned_valid(uint64_t idx, uint64_t esz, uint64_t maxb)
{
#ifdef MUTANT_UNALIGNED_OFF_BY_ONE
  if (esz == UINT64_C(0) || maxb < esz) return 0;
  return (idx <= maxb / esz) ? 1 : 0;
#elif defined(MUTANT_UNALIGNED_ALLOW_ZERO_SIZE)
  if (esz == UINT64_C(0)) return 1;
  if (maxb < esz) return 0;
  return (idx <= (maxb - esz) / esz) ? 1 : 0;
#else
  return ___conc_unaligned_ptr_elem_offset_valid(idx, esz, maxb);
#endif
}

static int model_tail3(int64_t na, int64_t np, int64_t mar, uint64_t mask)
{
#ifdef MUTANT_TAIL3_ALLOW_TWO
  int64_t i;
  if (na < 0 || np < 1 || mar < 1 || na < np - 1) return 0;
  i = na - np + 1;
  if (i < mar - 1) return 0;
  return (((uint64_t)i | (uint64_t)np) <= mask) ? 1 : 0;
#else
  return ___conc_rest_tail3_fast_eligible(na, np, mar, mask);
#endif
}

#if PROP == 0
static void check_prop0(void)
{
  uint64_t sm = nondet_u64();
  uint64_t lr = nondet_u64();
  uint64_t sl = nondet_u64();
  uint64_t req = nondet_u64();

  uint64_t fp = model_peak_init(sm, lr, sl);
  assert(fp <= sm && fp <= lr && fp <= sl);

  /* Exact state-transition equivalence vs 3-branch reference update. */
  uint64_t ref_sm = sm, ref_lr = lr, ref_lc = 0u;
  if (req > ref_lr) ref_lr = req;
  if (req > sl) ref_lc++;
  else if (req > ref_sm) ref_sm = req;

  uint64_t fast_sm = sm, fast_lr = lr, fast_lc = 0u;
  if (!___conc_census_peak_fast_skip(req, fp)) {
    if (req > fast_lr) fast_lr = req;
    if (req > sl) fast_lc++;
    else if (req > fast_sm) fast_sm = req;
  }
  assert(fast_sm == ref_sm);
  assert(fast_lr == ref_lr);
  assert(fast_lc == ref_lc);
}
#endif

#if PROP == 1
static void check_prop1(void)
{
  int im = nondet_int();
  int iy = nondet_int();
  int mk = nondet_int();
  int hp = nondet_int();
  unsigned int a = model_still_action(im, iy, mk, hp);
  assert(a <= 2u);
  if (mk != 0) assert(a == 0u);
  if (im != 0 && iy == 0) assert(a == 0u);
  if ((im == 0 || iy != 0) && mk == 0) {
    assert(a == (hp != 0 ? 2u : 1u));
  }
}
#endif

#if PROP == 2
static void check_prop2(void)
{
  uint64_t idx = nondet_u64();
  uint64_t esz = nondet_u64();
  uint64_t maxb = nondet_u64();
  __CPROVER_assume(esz == 0u || esz == 1u || esz == 2u || esz == 4u ||
                   esz == 8u || esz == 16u || esz == 24u);
  int ok = model_unaligned_valid(idx, esz, maxb);
  assert(model_unaligned_valid(0u, 0u, 64u) == 0);
  assert(model_unaligned_valid(1u, 8u, 15u) == 0);
  assert(model_unaligned_valid(1u, 8u, 16u) == 1);
  assert(model_unaligned_valid(2u, 8u, 16u) == 0);
  if (ok) {
    assert(esz > UINT64_C(0));
    assert(maxb >= esz);
    assert(idx <= UINT64_MAX / esz);
    assert(idx * esz <= maxb - esz);
  }

  /* Strict-C23 misaligned memcpy round-trip at byte offset +2 (like Darwin hostent). */
  unsigned char raw[24];
  uint64_t expect = nondet_u64();
  uint64_t got = 0u;
  memcpy(raw + 2, &expect, sizeof(expect));
  assert(model_unaligned_valid(0u, sizeof(expect), 16u) == 1);
  memcpy(&got, raw + 2, sizeof(got));
  assert(got == expect);
}
#endif

#if PROP == 3
static void check_prop3(void)
{
  int64_t na = nondet_i64();
  int64_t np = nondet_i64();
  int ok = model_tail3(na, np, 3, UINT64_C(1023));
  unsigned int mode = ___conc_rest_direct_mode(na, np, 3);
  int ref = (mode == 0u &&
             ___conc_rest_pow2_pair_in_range(na - np + 1, np, UINT64_C(1023))) ? 1 : 0;
  assert(ok == ref);

  /* Bounded PSO sanity across NPROC iterations. */
  uint64_t sm = 0u, lr = 0u;
  uint64_t fp = model_peak_init(sm, lr, UINT64_C(65536));
  unsigned int active = (NPROC < 5) ? (unsigned int)NPROC : 5u;
  for (unsigned int w = 0u; w < active; w++) {
    uint64_t r = (uint64_t)(w + 2u);
    if (!___conc_census_peak_fast_skip(r, fp)) {
      if (r > lr) lr = r;
      if (r > sm) sm = r;
      fp = model_peak_init(sm, lr, UINT64_C(65536));
    }
    __CPROVER_fence("WWfence", "RRfence", "RWfence", "WRfence");
    assert(fp == sm && sm <= lr);
  }
}
#endif

int main(void)
{
#if PROP == 0
  check_prop0();
#elif PROP == 1
  check_prop1();
#elif PROP == 2
  check_prop2();
#elif PROP == 3
  check_prop3();
#else
#error "Unknown PROP"
#endif
  return 0;
}
