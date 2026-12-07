/*
 * Wave 77 (Root Cause 55) — Direct-Include Production-C CBMC PSO Model (#71)
 *
 * Directly includes `vendor/gambit/lib/conc_primitives.h` (Section 34) and
 * verifies 4 bounded-state safety properties across N in {1, 4, 12} plus 6
 * explicit negative mutants (`RC=10` expected under `cbmc --mm pso`):
 *   PROP=0 : Saturating initial mark census headroom & conservation with
 *            `___conc_mark_budget_used`, plus 2-entry MRU census shift guard
 *            (`___conc_mark_budget_init`, `___conc_mark_census_mru_shift_needed`)
 *   PROP=1 : Tightened three-tier mask-first uniform Chase-Lev backoff shift
 *            & spin bounds (`___conc_ws_steal_retry_backoff_shift_tight`,
 *            `___conc_ws_steal_retry_spins_tight`) across N workers
 *   PROP=2 : Overflow-safe tiered Chase-Lev steal-CAS loss classifier
 *            (`___conc_ws_steal_retry_depth_tiered`) & agreement with
 *            `___conc_ws_steal_retry_depth_ok` across int64_t extremes
 *   PROP=3 : Unified strictly monotone lock-free queue cached-tail refresh
 *            store resolver (`___conc_lfq_ct_refresh_store_val`) composed with
 *            `___conc_lfq_ct_refresh_needed` (stride=4, cap=448) under PSO
 *
 * Negative mutants (one per Section 34 helper):
 *   MUTANT_BUDGET_INIT_UNDERFLOWS
 *   MUTANT_MRU_SHIFT_ALLOWS_ZERO
 *   MUTANT_WS_SHIFT_TIGHT_EXCEEDS_5
 *   MUTANT_WS_SPINS_TIGHT_CLAMPS_PILEUP
 *   MUTANT_WS_DEPTH_TIERED_ALLOWS_STORM3
 *   MUTANT_LFQ_STORE_OVERWRITES_SEALED
 */

#include <assert.h>
#include <limits.h>
#include <stdint.h>

#ifndef N_WORKERS
#define N_WORKERS 4
#endif

#ifndef PROP
#define PROP 0
#endif

#include "conc_primitives.h"

extern uint64_t nondet_uint64(void);
extern int64_t nondet_int64(void);
extern unsigned int nondet_uint(void);
extern int nondet_int(void);
extern void __CPROVER_assume(_Bool);

static inline uint64_t call_budget_init(uint64_t dest, uint64_t reserved)
{
#ifdef MUTANT_BUDGET_INIT_UNDERFLOWS
  return dest - reserved;
#else
  return ___conc_mark_budget_init(dest, reserved);
#endif
}

static inline int call_mru_shift(uint64_t cur_lo, uint64_t new_lo)
{
#ifdef MUTANT_MRU_SHIFT_ALLOWS_ZERO
  return (new_lo != cur_lo) ? 1 : 0;
#else
  return ___conc_mark_census_mru_shift_needed(cur_lo, new_lo);
#endif
}

static inline unsigned int call_shift_tight(unsigned int y)
{
#ifdef MUTANT_WS_SHIFT_TIGHT_EXCEEDS_5
  return (y <= 32u) ? 3u : ((y <= 64u) ? 4u : 6u);
#else
  return ___conc_ws_steal_retry_backoff_shift_tight(y);
#endif
}

static inline unsigned int call_spins_tight(unsigned int streak, unsigned int rng, unsigned int y)
{
#ifdef MUTANT_WS_SPINS_TIGHT_CLAMPS_PILEUP
  unsigned int raw = 2u + (rng & 63u);
  unsigned int lim = (y <= 32u) ? 9u : ((y <= 64u) ? 17u : 33u);
  return (raw > lim) ? lim : raw;
#else
  return ___conc_ws_steal_retry_spins_tight(streak, rng, y);
#endif
}

static inline unsigned int call_depth_tiered(
    int64_t prev_t, int64_t t, int64_t b, int64_t ms, int64_t md)
{
#ifdef MUTANT_WS_DEPTH_TIERED_ALLOWS_STORM3
  if (prev_t > t && prev_t < b && ((uint64_t)prev_t - (uint64_t)t) == UINT64_C(3) &&
      md >= INT64_C(0) && ((uint64_t)b - (uint64_t)prev_t) > (uint64_t)md)
    return 2u;
#endif
  return ___conc_ws_steal_retry_depth_tiered(prev_t, t, b, ms, md);
}

static inline int64_t call_lfq_store_val(
    int64_t cur_ct, int64_t t_live, unsigned int ract, int64_t cap)
{
#ifdef MUTANT_LFQ_STORE_OVERWRITES_SEALED
  if (cap > INT64_C(0) && ract == 2u && cur_ct == cap + 1)
    return cap;
#endif
  return ___conc_lfq_ct_refresh_store_val(cur_ct, t_live, ract, cap);
}

#if PROP == 0
static void prop_budget_init_and_mru(void)
{
  uint64_t dest = nondet_uint64();
  uint64_t res = nondet_uint64();
  uint64_t init = call_budget_init(dest, res);

  if (dest <= res) {
    assert(init == UINT64_C(0));
  } else {
    assert(init == dest - res);
    assert(init <= dest);
    uint64_t step = nondet_uint64();
    __CPROVER_assume(step <= init);
    uint64_t cur = init - step;
    uint64_t used = ___conc_mark_budget_used(init, cur);
    assert(used == step);
    assert(res + used + cur == dest);
  }

  /* Multi-worker bounded copy-window conservation */
  uint64_t w_dest = 128u * (uint64_t)N_WORKERS;
  uint64_t w_res = nondet_uint64();
  __CPROVER_assume(w_res <= w_dest);
  uint64_t rem = call_budget_init(w_dest, w_res);
  uint64_t init0 = rem;
  uint64_t acc = 0u;
  int i;
  for (i = 0; i < 4; i++) {
    uint64_t req = nondet_uint64();
    __CPROVER_assume(req <= 32u);
    if (___conc_mark_budget_fits(rem, req)) {
      rem -= req;
      acc += req;
    }
  }
  assert(___conc_mark_budget_used(init0, rem) == acc);
  assert(w_res + acc + rem == w_dest);

  /* 2-entry MRU shift guard */
  uint64_t cur_lo = nondet_uint64();
  uint64_t new_lo = nondet_uint64();
  int sh = call_mru_shift(cur_lo, new_lo);
  assert(sh == 0 || sh == 1);
  if (new_lo == UINT64_C(0))
    assert(sh == 0);
  if (new_lo == cur_lo)
    assert(sh == 0);
  if (new_lo != UINT64_C(0) && new_lo != cur_lo) {
    uint64_t prev_lo = cur_lo;
    uint64_t next_lo = new_lo;
    assert(sh == 1);
    assert(next_lo != prev_lo);
    assert(next_lo != UINT64_C(0));
  }
}
#endif

#if PROP == 1
static void prop_ws_tight_backoff(void)
{
  unsigned int y1 = nondet_uint();
  unsigned int y2 = nondet_uint();
  unsigned int s1 = call_shift_tight(y1);
  unsigned int s2 = call_shift_tight(y2);
  assert(s1 >= 3u && s1 <= 5u);
  assert(s2 >= 3u && s2 <= 5u);
  assert(s1 + 1u == ___conc_ws_retry_backoff_max_shift(y1));
  if (y1 <= y2)
    assert(s1 <= s2);

  unsigned int streak = nondet_uint();
  unsigned int rng = nondet_uint();
  unsigned int sp = call_spins_tight(streak, rng, y1);
  assert(sp >= 2u && sp <= 33u);
  if (y1 <= 32u)
    assert(sp <= 9u);
  else if (y1 <= 64u)
    assert(sp <= 17u);

  /* Exact mask-first periodicity (no clamping pile-up at tier ceiling):
   * shifting rng by 1 << eff_s wraps back to the identical spin count. */
  unsigned int cs = (streak < 2u) ? 2u : ((streak > 7u) ? 7u : streak);
  unsigned int eff_s = (cs > s1) ? s1 : cs;
  unsigned int period = 1u << eff_s;
  unsigned int k = nondet_uint();
  __CPROVER_assume(k < period);
  assert(call_spins_tight(streak, k, y1) == 2u + k);
  assert(call_spins_tight(streak, k + period, y1) == 2u + k);

  /* Bounded N-worker PSO view: published yield_thr yields valid tier spins */
  unsigned int shared_y = y1;
  __CPROVER_fence("WWfence", "RRfence", "RWfence", "WRfence");
  unsigned int sp_w = call_spins_tight((unsigned int)(N_WORKERS & 7), rng ^ (unsigned int)N_WORKERS, shared_y);
  assert(sp_w >= 2u && sp_w <= 33u);
}
#endif

#if PROP == 2
static void prop_ws_depth_tiered(void)
{
  int64_t t = nondet_int64();
  int64_t prev_t = nondet_int64();
  int64_t b = nondet_int64();
  int64_t ms = nondet_int64();
  int64_t md = nondet_int64();

  unsigned int r = call_depth_tiered(prev_t, t, b, ms, md);
  assert(r <= 2u);

  if (prev_t <= t || prev_t >= b) {
    assert(r == 0u);
  } else {
    uint64_t diff = (uint64_t)prev_t - (uint64_t)t;
    uint64_t rem = (uint64_t)b - (uint64_t)prev_t;
    if (diff == UINT64_C(1)) {
      int ok = ___conc_ws_steal_retry_depth_ok(prev_t, t, b, ms);
      assert((r == 1u) == (ok == 1));
    } else if (diff == UINT64_C(2)) {
      if (md >= INT64_C(0) && rem > (uint64_t)md)
        assert(r == 2u);
      else
        assert(r == 0u);
    } else {
      assert(r == 0u);
    }
  }

  /* Production parameters (ms=2, md=6) including signed boundary extremes */
  assert(call_depth_tiered(INT64_MIN + 1, INT64_MIN, INT64_MAX, 2, 6) == 1u);
  assert(call_depth_tiered(INT64_MIN + 2, INT64_MIN, INT64_MAX, 2, 6) == 2u);
  assert(call_depth_tiered(INT64_MIN + 3, INT64_MIN, INT64_MAX, 2, 6) == 0u);
  assert(call_depth_tiered(12, 10, 18, 2, 6) == 0u); /* rem == 6 <= 6 */
  assert(call_depth_tiered(12, 10, 19, 2, 6) == 2u); /* rem == 7 > 6 */
  assert(call_depth_tiered(10 + (int64_t)N_WORKERS, 10, 1000, 2, 6) ==
         ((N_WORKERS == 1) ? 1u : 0u));
}
#endif

#if PROP == 3
static void prop_lfq_ct_store_val(void)
{
  const int64_t CAP = 448;
  const int64_t STRIDE = 4;

  /* General domain check */
  int64_t cur_ct = nondet_int64();
  int64_t t_live = nondet_int64();
  int64_t cap = nondet_int64();
  unsigned int ract = nondet_uint();
  int64_t sv = call_lfq_store_val(cur_ct, t_live, ract, cap);
  if (sv >= INT64_C(0)) {
    assert(cap > INT64_C(0));
    assert(cur_ct >= INT64_C(0));
    assert(cur_ct < sv);
    assert(sv <= cap);
    assert(ract == 1u || ract == 2u);
  }
  if (cap <= INT64_C(0) || cur_ct < INT64_C(0) || cur_ct >= cap || ract == 0u || ract > 2u) {
    assert(sv == INT64_C(-1));
  }

  /* Explicit sealed (448) and head-drained (449) preservation */
  assert(call_lfq_store_val(CAP, 500, 2u, CAP) == INT64_C(-1));
  assert(call_lfq_store_val(CAP + 1, 500, 2u, CAP) == INT64_C(-1));
  assert(call_lfq_store_val(CAP + 1, 440, 1u, CAP) == INT64_C(-1));

  /* Multi-step PSO cached-tail monotonic evolution at stride=4, cap=448 */
  int64_t ct_shared = 0;
  int64_t tt_shared = 0;
  int step;
  for (step = 0; step < 4; step++) {
    int64_t add = nondet_int64();
    __CPROVER_assume(add >= 0 && add <= 200);
    tt_shared += add;
    __CPROVER_fence("WWfence", "RRfence", "RWfence", "WRfence");

    int64_t t0 = ct_shared;
    int64_t h0 = nondet_int64();
    __CPROVER_assume(h0 >= 0 && h0 <= CAP);
    int64_t tl = tt_shared;
    unsigned int act = ___conc_lfq_ct_refresh_needed(t0, h0, tl, STRIDE, CAP);
    if (act != 0u) {
      int64_t prev_ct = ct_shared;
      int64_t nv = call_lfq_store_val(prev_ct, tl, act, CAP);
      if (nv >= INT64_C(0)) {
        assert(nv > prev_ct);
        assert(nv <= CAP);
        ct_shared = nv;
      }
    }
    assert(ct_shared >= t0);
    assert(ct_shared <= CAP + 1);
  }
  /* Once head-drained (449), no subsequent refresh ever regresses ct_shared */
  ct_shared = CAP + 1;
  assert(call_lfq_store_val(ct_shared, tt_shared + 10 + N_WORKERS, 2u, CAP) == INT64_C(-1));
  assert(call_lfq_store_val(ct_shared, 400, 1u, CAP) == INT64_C(-1));
}
#endif

int main(void)
{
#if PROP == 0
  prop_budget_init_and_mru();
#elif PROP == 1
  prop_ws_tight_backoff();
#elif PROP == 2
  prop_ws_depth_tiered();
#elif PROP == 3
  prop_lfq_ct_store_val();
#else
#error "Unsupported PROP"
#endif
  return 0;
}
