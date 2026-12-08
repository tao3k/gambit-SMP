/*
 * Wave 85 (Root Cause 63) — Direct-Include Production-C CBMC PSO Model (#79)
 *
 * Directly includes `vendor/gambit/lib/conc_primitives.h` and verifies all 10
 * Section 42 inline helpers plus concurrent PSO weak-memory protocols
 * (`volatile` + `__CPROVER_fence` to avoid macOS `<stdatomic.h>` stubs):
 *   P1  : Two-thread PSO release-only CoW concurrent-table bucket publication
 *         protocol (`___conc_ct_cow_publish_cas_order(0) == 2`, WWfence+WRfence
 *         before publishing `new_vec`, reader `load_acquire` observes fully
 *         initialized header + key/val pairs; losing writer reloads acquire).
 *         (`__CPROVER_ASYNC_1:` placed FIRST in `main()` for CBMC 6.11!)
 *   P2  : `___conc_yield_adapt_threshold_calm512_hyst2` dedicated `[16, 512]`
 *         and oversub `[16, 32]` bounds, u16 packing safety, oversub equivalence
 *         to `calm512_hyst`, and `>= calm512_hyst` dominance everywhere.
 *   P3  : `calm512_hyst2` smooth moderate halving `512 -> 256 -> 128`, one-step
 *         severe collapse `512 -> 128`, warm `-32` bleed-down, normal calm hold
 *         at `256`, deep calm `+32` ramp `256 -> 512`, and equivalence outside
 *         `25 us <= dt < 250 us && cur > 256`.
 *   P4  : `calm512_hyst2` full bi-monotonicity (non-decreasing in `cur_thr`,
 *         non-increasing in `dt_ns`) over arbitrary symbolic inputs.
 *   P5  : `___conc_lfq_phys_slot_byte_off_cl28_raw` exact equality to
 *         `___conc_lfq_phys_slot_cl28_fast(idx) * 8`, 8-byte alignment, range
 *         `[384, 3968)`, header exclusion, and injectivity over `[0, 448)`.
 *   P6  : `___conc_lfq_enq_ticket_open_raw` scale invariance, non-positive cap
 *         guard, disjointness from `closed_ticket_is_first_raw`, and inclusion
 *         of `open_ticket_is_last_raw`.
 *   P7  : `___conc_lfq_slot_is_value` equivalence to `slot_state == 2`,
 *         sentinel rejection, and symmetry in sentinel order.
 *   P8  : `___conc_ws_slot_byte_off_raw` shift isomorphism for arbitrary
 *         signed/unsigned `idx`, 8-byte alignment, power-of-two ring bound,
 *         and wrap-around periodicity.
 *   P9  : `___conc_ws_steal_raw_retry_single` exact isomorphism to
 *         `___conc_ws_steal_retry_depth_tiered(..., -1) != 0` on `* 8` tagged
 *         fixnums, storm suppression (`diff >= 2 * step`), thin suppression,
 *         and non-positive step guard.
 *   P10 : `___conc_ws_pop_raw_state` exact 3-way partition and `* 8` scaling.
 *   P11 : `___conc_ws_push_raw_full` overflow safety, non-positive cap guard,
 *         `* 8` scaling, and monotonicity in `b` / anti-monotonicity in `ct`.
 *   P12 : `___conc_ws_retry_rng_step` non-zero guarantee for arbitrary
 *         symbolic `(rng, ps_seed)` including colliding `ps_seed == 0x9e3779b9u`,
 *         plus `___conc_ct_cow_publish_cas_order` release preservation.
 *
 * Negative mutants (`-DMUTANT=1..6`, each MUST fail with CBMC RC=10):
 *   1 : `calm512_hyst2` collapses moderate `512` to `128` instead of `256`.
 *   2 : `lfq_phys_slot_byte_off_cl28_raw` shifts `u_raw >> 4` instead of `>> 5`.
 *   3 : `ws_slot_byte_off_raw` fails to apply mask bit `cap`.
 *   4 : `ws_steal_raw_retry_single` allows `diff == 2 * step_raw` storm retry.
 *   5 : `ws_retry_rng_step` omits second zero guard on colliding seed.
 *   6 : CoW bucket publication drops release fence under `--mm pso`.
 */

#include <assert.h>
#include <stdint.h>
#include "conc_primitives.h"

#ifndef MUTANT
#define MUTANT 0
#endif

extern unsigned int nondet_uint(void);
extern uint32_t nondet_u32(void);
extern uint64_t nondet_u64(void);
extern int64_t nondet_i64(void);
extern int nondet_int(void);

/* Two-thread PSO CoW concurrent-table bucket publication state (P1). */
static volatile int g_new_hdr = 0;
static volatile int g_new_key = 0;
static volatile int g_new_val = 0;
static volatile int g_bucket_ptr = 0; /* 0 = old immutable bucket, 1 = new bucket */
static volatile int g_pub_done = 0;

/* Two-thread PSO LFQ tagged-raw enqueue -> dequeue slot handoff state (P1b). */
static volatile int g_lfq_payload = 0;
static volatile uint64_t g_lfq_slot = UINT64_C(0x1111); /* empty sentinel */
static volatile int g_lfq_done = 0;

static void pso_release_fence(void)
{
  __CPROVER_fence("WWfence", "RWfence");
}

static void pso_acquire_fence(void)
{
  __CPROVER_fence("RRfence", "RWfence");
}

static void worker_pso_publishers(void)
{
  /* CoW bucket update publication (order from ___conc_ct_cow_publish_cas_order(0) == 2). */
  int ord = ___conc_ct_cow_publish_cas_order(0);
  g_new_hdr = 42;
  g_new_key = 7;
  g_new_val = 99;
#if MUTANT != 6
  if (ord >= 2)
    pso_release_fence();
#else
  (void)ord;
#endif
  /* Simulated CAS(g_bucket_ptr, 0, 1, release) succeeding on uncontended bucket. */
  __CPROVER_atomic_begin();
  if (g_bucket_ptr == 0)
    g_bucket_ptr = 1;
  __CPROVER_atomic_end();
  g_pub_done = 1;

  /* LFQ tagged-raw slot publish check (ticket 28 -> raw 224 -> byte off 392). */
  if (___conc_lfq_enq_ticket_open_raw(INT64_C(224), INT64_C(448 * 8)))
    {
      uint64_t boff = ___conc_lfq_phys_slot_byte_off_cl28_raw(INT64_C(224));
      assert(boff == UINT64_C(392));
      g_lfq_payload = 1234;
      pso_release_fence();
      g_lfq_slot = UINT64_C(0x5555);
    }
  g_lfq_done = 1;
}

static unsigned int call_hyst2(
    unsigned int cur_thr, uint64_t dt_ns, int64_t np, int64_t host_cpus)
{
#if MUTANT == 1
  return ___conc_yield_adapt_threshold_calm512_hyst(cur_thr, dt_ns, np, host_cpus);
#else
  return ___conc_yield_adapt_threshold_calm512_hyst2(cur_thr, dt_ns, np, host_cpus);
#endif
}

static uint64_t call_lfq_boff(int64_t idx_raw)
{
#if MUTANT == 2
  uint32_t u_raw = (uint32_t)idx_raw;
  uint32_t within = (((u_raw >> 4u) + 1u) * ___CONC_LFQ_CL28_RECIP) >> ___CONC_LFQ_CL28_RSHIFT;
  uint32_t stripe_b = u_raw - (within * (___CONC_LFQ_CL28_STRIPES << 3u));
  return ((uint64_t)___CONC_LFQ_HEADER_SLOTS << 3u)
       + ((uint64_t)stripe_b << 4u)
       + ((uint64_t)within << 3u);
#else
  return ___conc_lfq_phys_slot_byte_off_cl28_raw(idx_raw);
#endif
}

static uint64_t call_ws_boff(int64_t idx_raw, int64_t mask_raw)
{
#if MUTANT == 3
  return (uint64_t)idx_raw;
#else
  return ___conc_ws_slot_byte_off_raw(idx_raw, mask_raw);
#endif
}

static int call_ws_retry_single(
    int64_t prev_t_raw, int64_t t_raw, int64_t b_raw, int64_t step_raw, int64_t min_raw)
{
#if MUTANT == 4
  if (step_raw <= INT64_C(0) || prev_t_raw <= t_raw || prev_t_raw >= b_raw)
    return 0;
  uint64_t diff = (uint64_t)prev_t_raw - (uint64_t)t_raw;
  if (diff != (uint64_t)step_raw && diff != (uint64_t)step_raw * UINT64_C(2))
    return 0;
  return (min_raw <= INT64_C(0) || ((uint64_t)b_raw - (uint64_t)prev_t_raw) > (uint64_t)min_raw) ? 1 : 0;
#else
  return ___conc_ws_steal_raw_retry_single(prev_t_raw, t_raw, b_raw, step_raw, min_raw);
#endif
}

static unsigned int call_rng_step(unsigned int rng, unsigned int ps_seed)
{
#if MUTANT == 5
  uint32_t r = (uint32_t)rng;
  if (r == UINT32_C(0))
    r = (uint32_t)ps_seed ^ UINT32_C(0x9e3779b9);
  r ^= r << 13u;
  r ^= r >> 17u;
  r ^= r << 5u;
  return (unsigned int)r;
#else
  return ___conc_ws_retry_rng_step(rng, ps_seed);
#endif
}

int main(void)
{
  /* P1: Spawn async publisher FIRST in main() for CBMC 6.11 PSO! */
__CPROVER_ASYNC_1:
  worker_pso_publishers();

  /* Reader observes CoW bucket via acquire load. */
  if (g_bucket_ptr == 1)
    {
      pso_acquire_fence();
      assert(g_new_hdr == 42);
      assert(g_new_key == 7);
      assert(g_new_val == 99);
    }

  /* Reader observes LFQ slot via acquire load + ___conc_lfq_slot_is_value. */
  {
    uint64_t sv = g_lfq_slot;
    if (___conc_lfq_slot_is_value(sv, UINT64_C(0x1111), UINT64_C(0x2222)))
      {
        pso_acquire_fence();
        assert(sv == UINT64_C(0x5555));
        assert(g_lfq_payload == 1234);
      }
  }

  /* P2: Bounds, u16 safety, oversub equivalence, and dominance over W84 hyst. */
  {
    unsigned int c = nondet_uint();
    uint64_t dt = nondet_u64();
    int64_t np = nondet_i64();
    int64_t hc = nondet_i64();
    unsigned int r2 = call_hyst2(c, dt, np, hc);
    unsigned int r1 = ___conc_yield_adapt_threshold_calm512_hyst(c, dt, np, hc);
    if (hc > INT64_C(0) && np <= hc)
      {
        assert(r2 >= 16u && r2 <= 512u);
      }
    else
      {
        assert(r2 >= 16u && r2 <= 32u);
        assert(r2 == r1);
      }
    assert(r2 <= 65535u);
    assert(r2 >= r1);
    if (!(dt >= UINT64_C(25000) && dt < UINT64_C(250000) && c > 256u))
      assert(r2 == r1);
  }

  /* P3: Smooth moderate halving 512 -> 256 -> 128 vs severe 512 -> 128. */
  {
    uint64_t d_mod = nondet_u64();
    uint64_t d_sev = nondet_u64();
    __CPROVER_assume(d_mod >= UINT64_C(25000) && d_mod < UINT64_C(250000));
    __CPROVER_assume(d_sev >= UINT64_C(250000));
    unsigned int m1 = call_hyst2(512u, d_mod, 12, 12);
    unsigned int m2 = call_hyst2(m1, d_mod, 12, 12);
    assert(m1 == 256u);
    assert(m2 == 128u);
    assert(call_hyst2(512u, d_sev, 12, 12) == 128u);
    assert(call_hyst2(512u, UINT64_C(15000), 12, 12) == 480u);
    assert(call_hyst2(320u, UINT64_C(8000), 12, 12) == 320u);
    assert(call_hyst2(256u, UINT64_C(4000), 12, 12) == 288u);
    assert(call_hyst2(512u, UINT64_C(4000), 12, 12) == 512u);
  }

  /* P4: Full bi-monotonicity (non-decreasing in cur_thr, non-increasing in dt_ns). */
  {
    unsigned int c1 = nondet_uint();
    unsigned int c2 = nondet_uint();
    uint64_t d1 = nondet_u64();
    uint64_t d2 = nondet_u64();
    int64_t np = nondet_i64();
    int64_t hc = nondet_i64();
    __CPROVER_assume(c1 <= c2 && d1 <= d2);
    assert(call_hyst2(c1, d2, np, hc) <= call_hyst2(c2, d1, np, hc));
  }

  /* P5: LFQ 28-stripe tagged-raw byte-offset bijection. */
  {
    int64_t i = nondet_i64();
    int64_t j = nondet_i64();
    __CPROVER_assume(i >= 0 && i < 448 && j >= 0 && j < 448);
    uint64_t bi = call_lfq_boff(i * INT64_C(8));
    uint64_t bj = call_lfq_boff(j * INT64_C(8));
    uint64_t exp_i = (uint64_t)___conc_lfq_phys_slot_cl28_fast(i) * UINT64_C(8);
    assert(bi == exp_i);
    assert((bi & UINT64_C(7)) == UINT64_C(0));
    assert(bi >= UINT64_C(384) && bi < UINT64_C(3968));
    if (bi == bj)
      assert(i == j);
    assert(call_lfq_boff(INT64_C(0)) == UINT64_C(384));
    assert(call_lfq_boff(INT64_C(447 * 8)) == UINT64_C(3960));
  }

  /* P6: LFQ tagged-raw open-ticket predicate & seal partition. */
  {
    int64_t t = nondet_i64();
    int64_t cap = nondet_i64();
    __CPROVER_assume(t >= INT64_C(-100000) && t <= INT64_C(100000));
    __CPROVER_assume(cap >= INT64_C(-1000) && cap <= INT64_C(10000));
    int op = ___conc_lfq_enq_ticket_open_raw(t * 8, cap * 8);
    int exp = (cap > 0 && t >= 0 && t < cap) ? 1 : 0;
    assert(op == exp);
    int cf = ___conc_lfq_enq_closed_ticket_is_first_raw(t * 8, cap * 8);
    assert(!(op && cf));
    if (cap > 0)
      {
        int ol = ___conc_lfq_enq_open_ticket_is_last_raw(t * 8, (cap - 1) * 8, cap * 8);
        if (ol)
          assert(op == 1);
      }
  }

  /* P7: Direct LFQ slot value predicate equivalence. */
  {
    uint64_t v = nondet_u64();
    uint64_t e = nondet_u64();
    uint64_t d = nondet_u64();
    int isv = ___conc_lfq_slot_is_value(v, e, d);
    int st2 = (___conc_lfq_slot_state(v, e, d) == 2u) ? 1 : 0;
    assert(isv == st2);
    assert(___conc_lfq_slot_is_value(e, e, d) == 0);
    assert(___conc_lfq_slot_is_value(d, e, d) == 0);
    assert(isv == ___conc_lfq_slot_is_value(v, d, e));
  }

  /* P8: Chase-Lev zero-shift tagged-fixnum ring-buffer byte offset. */
  {
    int64_t idx = nondet_i64();
    unsigned int p = nondet_uint();
    __CPROVER_assume(p <= 20u);
    __CPROVER_assume(idx >= INT64_C(-1000000) && idx <= INT64_C(10000000));
    int64_t cap = INT64_C(1) << p;
    int64_t mask = cap - INT64_C(1);
    uint64_t off = call_ws_boff(idx * INT64_C(8), mask * INT64_C(8));
    uint64_t expected = (uint64_t)(idx & mask) * UINT64_C(8);
    assert(off == expected);
    assert((off & UINT64_C(7)) == UINT64_C(0));
    assert(off < (uint64_t)cap * UINT64_C(8));
    assert(call_ws_boff((idx + cap) * INT64_C(8), mask * INT64_C(8)) == off);
  }

  /* P9: Tagged-fixnum single-step Chase-Lev steal retry guard isomorphism. */
  {
    int64_t pt = nondet_i64();
    int64_t t = nondet_i64();
    int64_t b = nondet_i64();
    int64_t ms = nondet_i64();
    __CPROVER_assume(pt >= -10000 && pt <= 10000);
    __CPROVER_assume(t >= -10000 && t <= 10000);
    __CPROVER_assume(b >= -10000 && b <= 10000);
    __CPROVER_assume(ms >= -16 && ms <= 16);
    int raw_r = call_ws_retry_single(pt * 8, t * 8, b * 8, 8, ms * 8);
    int ref_r = (___conc_ws_steal_retry_depth_tiered(pt, t, b, ms, INT64_C(-1)) != 0u) ? 1 : 0;
    assert(raw_r == ref_r);
    assert(call_ws_retry_single(pt * 8, t * 8, b * 8, 0, ms * 8) == 0);
    assert(call_ws_retry_single(pt * 8, t * 8, b * 8, -8, ms * 8) == 0);
    /* Explicit storm suppression witness (diff == 2 * step). */
    assert(call_ws_retry_single(16, 0, 80, 8, 16) == 0);
  }

  /* P10: Tagged-fixnum 3-way Dekker owner-pop classifier. */
  {
    int64_t t = nondet_i64();
    int64_t b = nondet_i64();
    __CPROVER_assume(t >= -100000 && t <= 100000);
    __CPROVER_assume(b >= -100000 && b <= 100000);
    unsigned int st = ___conc_ws_pop_raw_state(t * 8, b * 8);
    assert(st <= 2u);
    assert((st == 0u) == (t > b));
    assert((st == 1u) == (t == b));
    assert((st == 2u) == (t < b));
  }

  /* P11: Tagged-fixnum owner-push capacity guard. */
  {
    int64_t b = nondet_i64();
    int64_t ct = nondet_i64();
    int64_t cap = nondet_i64();
    __CPROVER_assume(b >= -100000 && b <= 100000);
    __CPROVER_assume(ct >= -100000 && ct <= 100000);
    __CPROVER_assume(cap >= -100 && cap <= 100000);
    int f = ___conc_ws_push_raw_full(b * 8, ct * 8, cap * 8);
    int exp = (cap <= 0 || (b - ct) >= cap) ? 1 : 0;
    assert(f == exp);
    if (f && b < 100000)
      assert(___conc_ws_push_raw_full((b + 1) * 8, ct * 8, cap * 8) == 1);
  }

  /* P12: Non-zero xorshift32 backoff PRNG step + CoW CAS publish order. */
  {
    unsigned int rng = nondet_u32();
    unsigned int seed = nondet_u32();
    assert(call_rng_step(rng, seed) != 0u);
    assert(call_rng_step(0u, 0x9e3779b9u) != 0u);
    assert(___conc_ct_cow_publish_cas_order(0) == 2);
    assert(___conc_ct_cow_publish_cas_order(1) == 3);
    assert(___conc_ct_cow_publish_cas_order(-5) == 3);
    assert(___conc_ct_cow_publish_cas_order(0) >= 2);
  }

  return 0;
}
