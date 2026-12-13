/*
 * Wave 88 (Root Cause 66) — Direct-Include Production-C CBMC PSO Model (#82)
 *
 * Directly includes `vendor/gambit/lib/conc_primitives.h` (now the lossless
 * umbrella over `vendor/gambit/lib/_conc/` headers) via `-I vendor/gambit/lib` and
 * verifies all 6 new production inline helpers plus two-thread PSO protocols
 * (`__CPROVER_ASYNC_1:` placed FIRST in `main()`):
 *   P1 : Two-thread PSO LFQ slot publication + SATB Initial Mark snapshot
 *        filter (`___conc_satb_addr_in_snapshot`, `___conc_satb_conc_fast_needed`)
 *        proving exact equivalence to `gc_satb_barrier_val_leaf`, zero false
 *        negatives on mature & still snapshots, young & cross-core-young skips,
 *        and release->acquire payload visibility.
 *   P2 : Convoy-resistant bi-monotone AIMD OS-yield controller
 *        (`___conc_yield_adapt_threshold_calm512_hyst3`) + underflow-safe
 *        `___conc_monotonic_elapsed_ns`: dedicated [64, 512], oversub [16, 32]
 *        matching `hyst2`, strict bi-monotonicity in (cur_thr, dt_ns), and
 *        1-step 512->128 / 2-step 128->64 severe collapse.
 *   P3 : Alignment-aware overflow-free nursery flonum allocation budget & fit
 *        (`___conc_f64_fast_alloc_bytes`, `___conc_f64_fast_alloc_fits`) across
 *        32-bit, 64-bit, UINT64_MAX boundary, zero req, and hp >= lim.
 *   P4 : Domain sub-header umbrella backward compatibility across prior sections.
 *
 * Negative mutants (`-DMUTANT=1..6`, each MUST fail with CBMC RC=10):
 *   1 : PSO LFQ producer drops release fence before storing slot (reordering!)
 *   2 : SATB snapshot filter drops major-still range check (false negative!)
 *   3 : SATB snapshot filter drops mature range check (false negative!)
 *   4 : Dedicated-host `hyst3` collapses below floor 64 (convoy regression!)
 *   5 : Oversubscribed `hyst3` exceeds ceiling 32 (oversubscription hazard!)
 *   6 : Flonum fit check uses wrapping `hp + req <= lim` (uint64 overflow!)
 */

#include <assert.h>
#include <stdint.h>
#include "conc_primitives.h"

#ifndef MUTANT
#define MUTANT 0
#endif

extern int nondet_int(void);
extern unsigned int nondet_uint(void);
extern uint64_t nondet_u64(void);
extern int64_t nondet_i64(void);

static void pso_release_fence(void)
{
  __CPROVER_fence("WWfence", "RWfence");
}

static void pso_acquire_fence(void)
{
  __CPROVER_fence("RRfence", "RWfence");
}

#define SENT_EMPTY   UINT64_C(0x11)
#define PAYLOAD_OBJ  UINT64_C(0x40000100)

static volatile int g_msg_payload = 0;
static volatile uint64_t g_lfq_slot = SENT_EMPTY;

static volatile uint64_t g_thr_word = 0;

static void worker_thread(void)
{
  /* P1 Producer: initialize message payload, release-fence, publish slot */
  g_msg_payload = 88088;
#if MUTANT != 1
  pso_release_fence();
#endif
  __CPROVER_atomic_begin();
  if (g_lfq_slot == SENT_EMPTY) {
    g_lfq_slot = PAYLOAD_OBJ;
  }
  __CPROVER_atomic_end();

  /* P2 Peer processor adapts shared yield threshold under severe preemption */
  {
    unsigned int nxt = ___conc_yield_adapt_threshold_calm512_hyst3(
        512u, UINT64_C(300000), INT64_C(12), INT64_C(12));
    uint64_t packed = ___conc_pack_dual_thr(nxt, 128u);
    g_thr_word = packed;
  }
}

int main(void)
{
  /* Launch worker thread FIRST so CBMC explores full PSO interleavings */
  __CPROVER_ASYNC_1: worker_thread();

  /* =====================================================================
   * P1: Two-thread PSO LFQ dequeue + SATB Initial Mark snapshot filter
   * ===================================================================== */
  {
    uint64_t slot = g_lfq_slot;
    if (slot == PAYLOAD_OBJ) {
      pso_acquire_fence();
      assert(g_msg_payload == 88088);
    }

    uint64_t young_lo = UINT64_C(0x10000000);
    uint64_t young_hi = UINT64_C(0x10100000);
    uint64_t wb_lo    = UINT64_C(0x20000000);
    uint64_t wb_span  = UINT64_C(0x00100000);
    uint64_t mat_lo   = UINT64_C(0x30000000);
    uint64_t mat_span = UINT64_C(0x01000000);
    uint64_t st_lo    = UINT64_C(0x40000000);
    uint64_t st_span  = UINT64_C(0x01000000);

    uint64_t hdr_a   = nondet_u64();
    uint64_t body_a  = hdr_a + UINT64_C(8);
    uint64_t still_a = hdr_a;
    int satb_act     = nondet_int() ? 1 : 0;
    int mem_alloc    = nondet_int() ? 1 : 0;
    int64_t mat_cnt  = nondet_int() ? INT64_C(4) : INT64_C(0);
    uint64_t st_cnt  = nondet_int() ? UINT64_C(2) : UINT64_C(0);

    /* Restrict to valid non-wrapping addresses */
    __CPROVER_assume(hdr_a >= UINT64_C(0x1000) && hdr_a <= UINT64_C(0x80000000));

    int fast = ___conc_satb_conc_fast_needed(
        satb_act, mem_alloc,
        hdr_a, body_a, still_a,
        young_lo, young_hi, wb_lo, wb_span,
        mat_cnt, mat_lo, mat_span,
        st_cnt, st_lo, st_span);

#if MUTANT == 2
    /* Mutant drops major-still range check */
    int check_val = ___conc_satb_conc_fast_needed(
        satb_act, mem_alloc,
        hdr_a, body_a, still_a,
        young_lo, young_hi, wb_lo, wb_span,
        mat_cnt, mat_lo, mat_span,
        UINT64_C(0), st_lo, st_span);
#elif MUTANT == 3
    /* Mutant drops mature range check */
    int check_val = ___conc_satb_conc_fast_needed(
        satb_act, mem_alloc,
        hdr_a, body_a, still_a,
        young_lo, young_hi, wb_lo, wb_span,
        INT64_C(0), mat_lo, mat_span,
        st_cnt, st_lo, st_span);
#else
    int check_val = fast;
#endif

    /* Reference legacy gc_satb_barrier_val_leaf predicate */
    int ref_in_young = ((hdr_a - young_lo) < (young_hi - young_lo)) ||
                       ((body_a - wb_lo) < wb_span);
    int ref_in_mat = (mat_cnt > 0) && ((hdr_a - mat_lo) < mat_span);
    int ref_in_st  = (st_cnt > 0 && st_span != 0) && ((still_a - st_lo) < st_span);
    int ref = (satb_act && mem_alloc && !ref_in_young && (ref_in_mat || ref_in_st)) ? 1 : 0;

    assert(check_val == ref);

    /* Cross-core young object (0x50000000) MUST be filtered out even when SATB is active */
    assert(___conc_satb_conc_fast_needed(
        1, 1,
        UINT64_C(0x50000000), UINT64_C(0x50000008), UINT64_C(0x50000000),
        young_lo, young_hi, wb_lo, wb_span,
        INT64_C(4), mat_lo, mat_span,
        UINT64_C(2), st_lo, st_span) == 0);
  }

  /* =====================================================================
   * P2: Convoy-resistant bi-monotone AIMD `hyst3` & `monotonic_elapsed_ns`
   * ===================================================================== */
  {
    /* Verify peer-updated threshold word if observed */
    uint64_t tw = g_thr_word;
    if (tw != UINT64_C(0)) {
      unsigned int unpacked = ___conc_unpack_yield_thr(tw);
      assert(unpacked == 128u);
    }

    /* Monotonic elapsed time: zero underflow on clock skew, exact when t1 >= t0 */
    uint64_t t0 = nondet_u64();
    uint64_t t1 = nondet_u64();
    uint64_t dt = ___conc_monotonic_elapsed_ns(t0, t1);
    if (t1 < t0) {
      assert(dt == UINT64_C(0));
    } else {
      assert(dt == (t1 - t0));
    }

    /* Dedicated host (np <= host_cpus): bounds [64, 512] + strict bi-monotonicity */
    unsigned int c1 = nondet_uint();
    unsigned int c2 = nondet_uint();
    uint64_t d1 = nondet_u64();
    uint64_t d2 = nondet_u64();
    __CPROVER_assume(c1 <= 1024u && c2 <= 1024u && c1 <= c2);
    __CPROVER_assume(d1 <= d2);

    unsigned int r_c1_d2 = ___conc_yield_adapt_threshold_calm512_hyst3(
        c1, d2, INT64_C(12), INT64_C(12));
    unsigned int r_c2_d1 = ___conc_yield_adapt_threshold_calm512_hyst3(
        c2, d1, INT64_C(12), INT64_C(12));

#if MUTANT == 4
    /* Mutant drops dedicated severe floor from 64 to 16 */
    if (d2 >= UINT64_C(250000) && c1 <= 64u)
      r_c1_d2 = 16u;
#endif

    assert(r_c1_d2 >= 64u && r_c1_d2 <= 512u);
    assert(r_c2_d1 >= 64u && r_c2_d1 <= 512u);
    assert(r_c1_d2 <= r_c2_d1);

    /* Key step points */
    assert(___conc_yield_adapt_threshold_calm512_hyst3(512u, UINT64_C(250000), INT64_C(12), INT64_C(12)) == 128u);
    assert(___conc_yield_adapt_threshold_calm512_hyst3(128u, UINT64_C(250000), INT64_C(12), INT64_C(12)) == 64u);
    assert(___conc_yield_adapt_threshold_calm512_hyst3(512u, UINT64_C(50000),  INT64_C(12), INT64_C(12)) == 256u);

    /* Oversubscribed host (np > host_cpus): exact bounds [16, 32] & identical to hyst2 */
    unsigned int ov3 = ___conc_yield_adapt_threshold_calm512_hyst3(
        c1, d1, INT64_C(16), INT64_C(12));
    unsigned int ov2 = ___conc_yield_adapt_threshold_calm512_hyst2(
        c1, d1, INT64_C(16), INT64_C(12));
#if MUTANT == 5
    /* Mutant leaks dedicated ceiling 64 onto oversubscribed host */
    ov3 = 64u;
#endif
    assert(ov3 >= 16u && ov3 <= 32u);
    assert(ov3 == ov2);
  }

  /* =====================================================================
   * P3: Alignment-aware overflow-free nursery flonum fast allocation
   * ===================================================================== */
  {
    assert(___conc_f64_fast_alloc_bytes(UINT64_C(1), UINT64_C(8)) == UINT64_C(16));
    assert(___conc_f64_fast_alloc_bytes(UINT64_C(2), UINT64_C(4)) == UINT64_C(16));
    assert(___conc_f64_fast_alloc_bytes(UINT64_C(0), UINT64_C(8)) == UINT64_C(0));
    assert(___conc_f64_fast_alloc_bytes(UINT64_C(1), UINT64_C(0)) == UINT64_C(0));
    assert(___conc_f64_fast_alloc_bytes(UINT64_MAX, UINT64_C(8)) == UINT64_C(0));

    uint64_t hp  = nondet_u64();
    uint64_t lim = nondet_u64();
    uint64_t req = nondet_u64();

    int fits = ___conc_f64_fast_alloc_fits(hp, lim, req);
#if MUTANT == 6
    /* Mutant uses naive wrapping addition */
    fits = (req != UINT64_C(0) && (hp + req) <= lim) ? 1 : 0;
#endif
    if (req == UINT64_C(0) || hp >= lim) {
      assert(fits == 0);
    } else {
      assert(fits == (((lim - hp) >= req) ? 1 : 0));
    }

    /* Explicit uint64 wrap-around boundary probe */
    uint64_t wrap_hp = UINT64_MAX - UINT64_C(8);
    uint64_t wrap_lim = UINT64_MAX;
    uint64_t wrap_req = UINT64_C(16);
#if MUTANT == 6
    assert(((wrap_hp + wrap_req) <= wrap_lim) == 0);
#else
    assert(___conc_f64_fast_alloc_fits(wrap_hp, wrap_lim, wrap_req) == 0);
#endif
  }

  /* =====================================================================
   * P4: Umbrella backward compatibility across split domain sub-headers
   * ===================================================================== */
  {
    assert(___conc_srfi230_proc_host_eligible(1, 1, 1, 1) == 1);
    assert(___conc_lfq_lag_relax_due_direct(12u, 128u) == 1);
    assert(___conc_still_strip_full_mask_valid(UINT64_C(0xFF), UINT64_C(0xFF), UINT64_C(0), UINT64_C(1024)) == 1);
    assert(___conc_rest_heap_window_nonnull_ok(UINT64_C(0), UINT64_C(0x10000), UINT64_C(0x4000), UINT64_C(64)) == 0);
  }

  return 0;
}
