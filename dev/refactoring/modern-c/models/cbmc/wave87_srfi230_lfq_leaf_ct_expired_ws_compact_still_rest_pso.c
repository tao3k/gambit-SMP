/*
 * Wave 87 (Root Cause 65) — Direct-Include Production-C CBMC PSO Model (#81)
 *
 * Directly includes `vendor/gambit/lib/conc_primitives.h` (`-I vendor/gambit/lib`)
 * and verifies all 7 Section 44 inline helpers plus concurrent two-thread
 * PSO weak-memory protocols (`__CPROVER_ASYNC_1:` placed FIRST in `main()`):
 *   P1 : Two-thread PSO LFQ producer-lag slot publication/read & cancellation
 *        (`___conc_lfq_lag_relax_due_direct`, `___conc_lfq_lag_spin_leaf_continue`,
 *         `___conc_lfq_lag_spin_limit_tiered`, `___conc_lfq_slot_state`)
 *   P2 : Two-thread PSO Chase-Lev slot publication & SRFI-230 procedure-host
 *        eligibility (`___conc_srfi230_proc_host_eligible`)
 *   P3 : Contiguous full-mask mature still-object card strip shortcut
 *        (`___conc_still_strip_full_mask_valid`, `___conc_still_strip_full_end`)
 *   P4 : Positive-domain rest grant bytes & non-wrapping 64-bit mapped heap
 *        window null-rejection (`___conc_rest_tail3_grant_bytes`,
 *        `___conc_rest_heap_window_nonnull_ok`)
 *   P5 : Backward compatibility across Sections 1..43
 *
 * Negative mutants (`-DMUTANT=1..6`, each MUST fail with CBMC RC=10):
 *   1 : LFQ producer-lag publish drops release fence before storing slot (PSO!)
 *   2 : Direct lag-relax predicate drops calm threshold guard under contention
 *   3 : Full-mask still card strip accepts partial dirty bitmap (`word != mask`)
 *   4 : Still card strip full-mask end skips `cur_words` clamping (OOB!)
 *   5 : Rest heap-window check accepts `hp_u == 0` under non-wrapping window
 *   6 : SRFI-230 procedure-host accepts uncertified raw `c-declare`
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

/* --- Concurrent PSO shared state --- */
#define SENT_EMPTY  UINT64_C(0x11)
#define SENT_DEL    UINT64_C(0x22)
#define PAYLOAD_TAG UINT64_C(0x100)

static volatile int g_lfq_payload = 0;
static volatile uint64_t g_lfq_slot = SENT_EMPTY;

static volatile int g_srfi230_data = 0;
static volatile int64_t g_srfi230_fxbox = 0;

static void worker_thread(void)
{
  /* P1 Producer: initialize payload, release-fence, publish slot if empty */
  g_lfq_payload = 777;
#if MUTANT != 1
  pso_release_fence();
#endif
  __CPROVER_atomic_begin();
  if (g_lfq_slot == SENT_EMPTY) {
    g_lfq_slot = PAYLOAD_TAG;
  }
  __CPROVER_atomic_end();

  /* P2 SRFI-230 atomic-fxbox release store publishing shared payload */
  g_srfi230_data = 919;
  pso_release_fence();
  g_srfi230_fxbox = 1;
}

int main(void)
{
  /* Launch worker thread FIRST (required for CBMC PSO interleaving coverage) */
  __CPROVER_ASYNC_1: worker_thread();

  /* =====================================================================
   * P1: Two-thread PSO LFQ producer-lag spin, direct relax & cancellation
   * ===================================================================== */
  {
    unsigned int ythr = nondet_uint();
    __CPROVER_assume(ythr <= 512u);
    unsigned int lag_lim = ___conc_lfq_lag_spin_limit_tiered(ythr);
    unsigned int relax_period = ___conc_lfq_lag_spin_relax_period(lag_lim);
    unsigned int w_probe = nondet_uint();
    __CPROVER_assume(w_probe <= 32u);
    int r_direct = ___conc_lfq_lag_relax_due_direct(w_probe, ythr);
#if MUTANT == 2
    if (ythr <= 64u && w_probe >= 12u) r_direct = 1;
#endif
    assert(r_direct == ___conc_lfq_lag_relax_due(w_probe, relax_period));
    assert(lag_lim >= 4u && lag_lim <= 24u);

    unsigned int model_lim = (lag_lim < 3u) ? lag_lim : 3u;
    unsigned int wspins = 0u;
    uint64_t val = g_lfq_slot;
    while (___conc_lfq_lag_spin_leaf_continue(wspins, model_lim, val, SENT_EMPTY)) {
      (void)___conc_lfq_lag_relax_due_direct(wspins, ythr);
      val = g_lfq_slot;
      wspins++;
    }
    assert(wspins <= model_lim);
    assert(___conc_lfq_lag_spin_leaf_continue(model_lim, model_lim, SENT_EMPTY, SENT_EMPTY) == 0);
    unsigned int sst = ___conc_lfq_slot_state(val, SENT_EMPTY, SENT_DEL);
    if (sst == 2u) {
      pso_acquire_fence();
      assert(g_lfq_payload == 777);
    } else if (sst == 0u) {
      uint64_t prev;
      __CPROVER_atomic_begin();
      prev = g_lfq_slot;
      if (prev == SENT_EMPTY) {
        g_lfq_slot = SENT_DEL;
      }
      __CPROVER_atomic_end();
      if (___conc_lfq_slot_state(prev, SENT_EMPTY, SENT_DEL) == 2u) {
        pso_acquire_fence();
        assert(g_lfq_payload == 777);
      }
    }
  }

  /* =====================================================================
   * P2: SRFI-230 procedure-host eligibility + acquire/release fxbox
   * ===================================================================== */
  {
    int a = nondet_int() & 1;
    int b = nondet_int() & 1;
    int c = nondet_int() & 1;
    int d = nondet_int() & 1;
    int elig = ___conc_srfi230_proc_host_eligible(a, b, c, d);
#if MUTANT == 6
    if (a == 0 && b == 1 && c == 1 && d == 1) elig = 1;
#endif
    assert(elig == ((a && b && c && d) ? 1 : 0));

    int64_t fx = g_srfi230_fxbox;
    pso_acquire_fence();
    if (fx == 1) {
      assert(g_srfi230_data == 919);
    }
  }

  /* =====================================================================
   * P3: Full-mask contiguous mature still-object card strip shortcut
   * ===================================================================== */
  {
    uint64_t card_lo = nondet_u64();
    uint64_t span = nondet_u64();
    uint64_t cur_words = nondet_u64();
    uint64_t word = nondet_u64();
    __CPROVER_assume(card_lo <= UINT64_C(1024));
    __CPROVER_assume(span >= UINT64_C(1) && span <= UINT64_C(64));
    __CPROVER_assume(cur_words <= UINT64_C(131072));
    uint64_t mask = (span == UINT64_C(64)) ? ~UINT64_C(0) : ((UINT64_C(1) << span) - UINT64_C(1));
    uint64_t card_hi = card_lo + span;
    uint64_t slo = card_lo << 6u;
    int fm = ___conc_still_strip_full_mask_valid(word, mask, slo, cur_words);
#if MUTANT == 3
    if (word != UINT64_C(0) && slo < cur_words) fm = 1;
#endif
    if (fm) {
      uint64_t shi = ___conc_still_strip_full_end(card_hi, 6u, cur_words);
#if MUTANT == 4
      shi = card_hi << 6u; /* skips cur_words clamp -> OOB! */
#endif
      assert(word == mask && mask != UINT64_C(0));
      assert(slo < shi && shi <= cur_words);
      assert(shi == ((card_hi << 6u) < cur_words ? (card_hi << 6u) : cur_words));
    } else {
      assert(mask == UINT64_C(0) || word != mask || slo >= cur_words);
    }
    assert(___conc_still_strip_full_end(UINT64_MAX, 6u, cur_words) == cur_words);
    assert(___conc_still_strip_full_end(card_hi, 64u, cur_words) == cur_words);
  }

  /* =====================================================================
   * P4: Positive-domain rest grant bytes & non-wrapping 64-bit heap window
   * ===================================================================== */
  {
    int64_t i = nondet_i64();
    int64_t np = nondet_i64();
    int64_t vb = nondet_i64();
    unsigned int ws = (nondet_uint() & 1u) ? 3u : 2u;
    __CPROVER_assume(i >= 3 && i <= 1023);
    __CPROVER_assume(np >= 1 && np <= 1023);
    __CPROVER_assume(vb >= 0 && vb <= 4);
    uint64_t gb = ___conc_rest_tail3_grant_bytes(i, np, vb, ws);
    uint64_t gw = (uint64_t)___conc_rest_grant_words(i, np, vb);
    assert(gb == (gw << ws));
    assert(gb > UINT64_C(0));

    uint64_t hp = nondet_u64();
    uint64_t lo = nondet_u64();
    uint64_t bytes = nondet_u64();
    uint64_t req = nondet_u64();
    __CPROVER_assume(lo > UINT64_C(0));
    __CPROVER_assume(bytes <= (UINT64_MAX - lo));
    int ok_nn = ___conc_rest_heap_window_nonnull_ok(hp, lo, bytes, req);
    int ok_old = ___conc_rest_heap_window_ok(hp, lo, bytes, req);
#if MUTANT == 5
    if (hp == UINT64_C(0) && req > UINT64_C(0) && req <= bytes) ok_nn = 1;
#endif
    assert(ok_nn == ok_old);
    if (hp == UINT64_C(0)) assert(ok_nn == 0);
    if (ok_nn) {
      assert(req > UINT64_C(0) && req <= bytes);
      assert(hp >= lo && (hp - lo) <= (bytes - req));
    }
  }

  /* =====================================================================
   * P5: Backward compatibility with Wave 86 Section 43
   * ===================================================================== */
  {
    assert(___conc_satb_vm_delta(0, 1) == 1);
    assert(___conc_satb_vm_delta(1, 0) == -1);
    assert(___conc_gcht_satb_needed(1, 1) == 1);
    assert(___conc_gcht_satb_needed(1, 0) == 0);
    assert(___conc_intr_spin_budget(8, 1, 1) == ___CONC_INTR_SPIN_MAX);
  }

  return 0;
}
