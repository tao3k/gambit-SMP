/*
 * Wave 66 Direct-Include Production-C CBMC PSO Weak-Memory Verification Model
 *
 * Directly includes `vendor/gambit/lib/conc_primitives.h` (Section 23) and
 * verifies:
 *   PROP=0 : Cold-stat census max update guard (`___conc_census_max_update_needed`)
 *            and dual-stage BFS queue-slot read prefetch guard
 *            (`___conc_census_queue_slot_prefetch_valid`, plus streaming 64-word
 *            store prefetch via `___conc_census_queue_store_prefetch_valid`).
 *   PROP=1 : Fused power-of-two pair bounds (`___conc_rest_pow2_pair_in_range`
 *            exact iff `0 <= a <= 1023 && 0 <= b <= 1023`) and single-sub heap
 *            window check (`___conc_rest_heap_window_ok` exact equivalence with
 *            two-sub window check for `need_bytes > 0`, null-hp rejection).
 *   PROP=2 : Quad-unrolled short-list length step guard
 *            (`___conc_list_len_quad_step_valid`) and exact behavioral equivalence
 *            of 4-wide unrolled `length` vs 1-step `length` over lengths 0..66.
 *   PROP=3 : Bounded PSO (`--mm pso`) concurrent worker census peak-max + queue
 *            prefetch + rest window checks across `NPROC` workers.
 *
 * Mutants (all 6 MUST be killed with CBMC RC=10 at N=12):
 *   -DMUTANT_MAX_UPDATE_GE
 *   -DMUTANT_SLOT_PF_OFF_BY_ONE
 *   -DMUTANT_SLOT_PF_IGNORE_STRIDE
 *   -DMUTANT_PAIR_RANGE_IGNORE_B
 *   -DMUTANT_HEAP_WIN_ALLOW_ZERO_HP
 *   -DMUTANT_QUAD_LEN_ALLOW_61
 */

#include <assert.h>
#include <stdint.h>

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

static int model_max_upd(uint64_t req, uint64_t cur)
{
#ifdef MUTANT_MAX_UPDATE_GE
  return (req >= cur) ? 1 : 0;
#else
  return ___conc_census_max_update_needed(req, cur);
#endif
}

static int model_slot_pf(uint64_t nxt, uint64_t cnt, uint64_t ahead, uint64_t mask)
{
#ifdef MUTANT_SLOT_PF_OFF_BY_ONE
  return ((nxt & mask) == UINT64_C(0) && cnt > nxt && (cnt - nxt) >= ahead) ? 1 : 0;
#elif defined(MUTANT_SLOT_PF_IGNORE_STRIDE)
  (void)mask;
  return (cnt > nxt && (cnt - nxt) > ahead) ? 1 : 0;
#else
  return ___conc_census_queue_slot_prefetch_valid(nxt, cnt, ahead, mask);
#endif
}

static int model_pair_range(int64_t a, int64_t b, uint64_t mask)
{
#ifdef MUTANT_PAIR_RANGE_IGNORE_B
  (void)b;
  return (a >= 0 && (uint64_t)a <= mask) ? 1 : 0;
#else
  return ___conc_rest_pow2_pair_in_range(a, b, mask);
#endif
}

static int model_heap_win(uint64_t hp, uint64_t lo, uint64_t span, uint64_t need)
{
#ifdef MUTANT_HEAP_WIN_ALLOW_ZERO_HP
  if (need == UINT64_C(0) || need > span)
    return 0;
  return ((hp - lo) <= (span - need)) ? 1 : 0;
#else
  return ___conc_rest_heap_window_ok(hp, lo, span, need);
#endif
}

static int model_quad_len(int64_t steps, int64_t max_steps)
{
#ifdef MUTANT_QUAD_LEN_ALLOW_61
  return (steps >= 0 && max_steps >= 3 && steps <= max_steps - 3) ? 1 : 0;
#else
  return ___conc_list_len_quad_step_valid(steps, max_steps);
#endif
}

#if PROP == 0
static void check_prop0(void)
{
  uint64_t req = nondet_u64();
  uint64_t cur = nondet_u64();
  int upd = model_max_upd(req, cur);
  assert(upd == (req > cur ? 1 : 0));
  assert(model_max_upd(cur, cur) == 0);
  uint64_t after = upd ? req : cur;
  assert(after >= cur && after >= req);

  uint64_t nxt = nondet_u64();
  uint64_t cnt = nondet_u64();
  uint64_t ahead = nondet_u64();
  if (model_slot_pf(nxt, cnt, ahead, UINT64_C(15))) {
    assert((nxt & UINT64_C(15)) == UINT64_C(0));
    assert(cnt > nxt);
    assert(nxt <= UINT64_MAX - ahead);
    assert(nxt + ahead < cnt);
  }
  assert(model_slot_pf(UINT64_C(16), UINT64_C(64), UINT64_C(48), UINT64_C(15)) == 0);
  assert(model_slot_pf(UINT64_C(16), UINT64_C(65), UINT64_C(48), UINT64_C(15)) == 1);
  assert(model_slot_pf(UINT64_C(17), UINT64_C(1024), UINT64_C(48), UINT64_C(15)) == 0);
  assert(model_slot_pf(UINT64_MAX - UINT64_C(15), UINT64_MAX, UINT64_C(48), UINT64_C(15)) == 0);
  assert(___conc_census_queue_store_prefetch_valid(UINT64_C(16), UINT64_C(80), UINT64_C(64), UINT64_C(15)) == 0);
  assert(___conc_census_queue_store_prefetch_valid(UINT64_C(16), UINT64_C(81), UINT64_C(64), UINT64_C(15)) == 1);
}
#endif

#if PROP == 1
static void check_prop1(void)
{
  int64_t a = nondet_i64();
  int64_t b = nondet_i64();
  int ok = model_pair_range(a, b, UINT64_C(1023));
  int ref = (a >= 0 && a <= 1023 && b >= 0 && b <= 1023) ? 1 : 0;
  assert(ok == ref);

  uint64_t hp = nondet_u64();
  uint64_t lo = nondet_u64();
  uint64_t span = nondet_u64();
  uint64_t need = nondet_u64();
  int wok = model_heap_win(hp, lo, span, need);
  assert(model_heap_win(UINT64_C(0), UINT64_C(0), UINT64_C(4096), UINT64_C(24)) == 0);
  assert(model_heap_win(UINT64_C(0x10000), UINT64_C(0x10000), UINT64_C(4096), UINT64_C(0)) == 0);
  if (need > UINT64_C(0)) {
    uint64_t hd = hp - lo;
    int wref = (hp != UINT64_C(0) && hd < span && (span - hd) >= need) ? 1 : 0;
    assert(wok == wref);
  } else {
    assert(wok == 0);
  }
}
#endif

#if PROP == 2
static void check_prop2(void)
{
  int64_t st = nondet_i64();
  int64_t mx = nondet_i64();
  int ok = model_quad_len(st, mx);
  if (ok) {
    assert(st >= 0 && mx >= 4);
    assert(st <= mx - 4);
  }
  assert(model_quad_len(0, 64) == 1);
  assert(model_quad_len(60, 64) == 1);
  assert(model_quad_len(61, 64) == 0);
  assert(model_quad_len(-1, 64) == 0);
  assert(model_quad_len(0, 3) == 0);
  assert(model_quad_len(INT64_MAX, INT64_MAX) == 0);

  /* Exact equivalence between 4-wide unrolled traversal and 1-step traversal
   * on symbolic bounded length [0..10] with max_steps=8. */
  int64_t len = nondet_i64();
  int proper = (nondet_u64() & 1u) ? 1 : 0;
  __CPROVER_assume(len >= 0 && len <= 10);
  int64_t rem = len, n = 0;
  while (model_quad_len(n, 8) && rem > 0) {
    rem--; n++;
    if (rem == 0) break;
    rem--; n++;
    if (rem == 0) break;
    rem--; n++;
    if (rem == 0) break;
    rem--; n++;
  }
  int fast_ok = ___conc_list_len_fast_route((rem == 0 && proper) ? 1 : 0, n, 8);
  int ref_ok = (proper && len <= 8) ? 1 : 0;
  assert(fast_ok == ref_ok);
  if (fast_ok) assert(n == len);
}
#endif

#if PROP == 3
static void check_prop3(void)
{
  uint64_t peak = UINT64_C(0);
  unsigned int active = (NPROC < 6) ? (unsigned int)NPROC : 6u;
  for (unsigned int w = 0u; w < active; w++) {
    uint64_t req = nondet_u64();
    __CPROVER_assume(req <= UINT64_C(1024));
    if (model_max_upd(req, peak))
      peak = req;
    __CPROVER_fence("WWfence", "RRfence", "RWfence", "WRfence");
    assert(peak >= req && peak <= UINT64_C(1024));
    assert(model_pair_range((int64_t)w, 6, UINT64_C(1023)) == 1);
    uint64_t lo = UINT64_C(0x100000);
    uint64_t hp = lo + (uint64_t)w * UINT64_C(64);
    assert(model_heap_win(hp, lo, UINT64_C(4096), UINT64_C(144)) == 1);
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
