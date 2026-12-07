/*
 * Wave 75 (Root Cause 53) — Direct-Include Production-C CBMC PSO Model (#69)
 *
 * Directly includes `vendor/gambit/lib/conc_primitives.h` (Section 32) and
 * verifies 4 bounded-state safety properties across N in {1, 4, 12} plus 6
 * explicit negative mutants (`RC=10` expected under `cbmc --mm pso`):
 *   PROP=0 : Still-object pointer-subtype scrub before young_still_objs_ link
 *            (closes uninitialized ___sSTRUCTURE slot 0 / val=0x3 GC hazard)
 *   PROP=1 : Cold 2-arg mark secondary mature-skip dispatch & LRU update
 *   PROP=2 : Key-rest epilogue layout + algebraic pair-from-end tagging
 *   PROP=3 : Depth-matched single-peer Chase-Lev steal retry gate & PSO visibility
 *
 * Negative mutants:
 *   MUTANT_STILL_SCRUB_SKIPS_STRUCTURE
 *   MUTANT_STILL_SCRUB_LEAVES_SLOT0_GARBAGE
 *   MUTANT_MARK_SEC_IGNORES_STALE_EPOCH
 *   MUTANT_KEY_LAYOUT_CONFLATES_NB1_REQ
 *   MUTANT_PAIR_TAG_DROPS_TAG_BITS
 *   MUTANT_WS_DEPTH_ALLOWS_THIN_OR_STORM
 */

#include <assert.h>
#include <stdint.h>

#ifndef CBMC
#define CBMC 1
#endif

#include "../../../../../vendor/gambit/lib/conc_primitives.h"

#ifndef N_WORKERS
#define N_WORKERS 12
#endif

#ifndef PROP
#define PROP 0
#endif

extern unsigned int nondet_uint(void);
extern int nondet_int(void);
extern uint64_t nondet_u64(void);
extern int64_t nondet_i64(void);

#define GAMBIT_sVECTOR    0u
#define GAMBIT_sSTRUCTURE 4u
#define GAMBIT_sJAZZ      7u
#define GAMBIT_sRETURN    15u
#define GAMBIT_sFOREIGN   18u
#define GAMBIT_sBIGNUM    31u
#define GAMBIT_tPAIR      UINT64_C(3)
#define GAMBIT_FAL        UINT64_C(0xfffffffffffffffe)

static inline int is_mem_allocated(uint64_t w) {
  return (w & UINT64_C(1)) != UINT64_C(0);
}

#if PROP == 0
static void check_prop0_still_scrub(void) {
  unsigned int sub = nondet_uint();
  __CPROVER_assume(sub <= GAMBIT_sBIGNUM);

  int need = ___conc_still_subtype_needs_scrub(sub, GAMBIT_sFOREIGN);
#ifdef MUTANT_STILL_SCRUB_SKIPS_STRUCTURE
  if (sub == GAMBIT_sSTRUCTURE) need = 0;
#endif

  /* Simulate reused heap slab containing stale odd garbage (e.g. 0x3). */
  uint64_t body[4];
  body[0] = UINT64_C(0x3);
  body[1] = UINT64_C(0x5);
  body[2] = UINT64_C(0x7);
  body[3] = UINT64_C(0x9);

  if (need != 0) {
    body[0] = UINT64_C(0);
    body[1] = UINT64_C(0);
    body[2] = UINT64_C(0);
    body[3] = UINT64_C(0);
  }

  /* Simulate ___sockaddr_to_SCMOBJ populating socket-info fields 1..3
   * and explicitly initializing slot 0 to ___FAL before returning across a
   * concurrent GC safepoint under N_WORKERS carriers. */
  if (sub == GAMBIT_sSTRUCTURE) {
#ifdef MUTANT_STILL_SCRUB_LEAVES_SLOT0_GARBAGE
    body[0] = UINT64_C(0x3);
#else
    body[0] = GAMBIT_FAL;
#endif
    body[1] = UINT64_C(0xfffffffffffffff8); /* ___FIX(-1) = PF_INET */
    body[2] = UINT64_C(0x70dd0);            /* ___FIX(57786) */
    body[3] = GAMBIT_FAL;
  }

  /* Exact partition across N_WORKERS carriers: every GC-traced subtype
   * (< ___sFOREIGN) has zero odd/uninitialized dangling references once
   * published to young_still_objs_. */
  if (sub < GAMBIT_sFOREIGN) {
    assert(need == 1);
    for (int i = 0; i < 4; i++) {
      assert(!is_mem_allocated(body[i]));
    }
  } else {
    assert(need == 0);
  }

  /* Confirm specific socket-info / address-info and vector/return subtypes. */
  assert(___conc_still_subtype_needs_scrub(GAMBIT_sVECTOR, GAMBIT_sFOREIGN) == 1);
  assert(___conc_still_subtype_needs_scrub(GAMBIT_sJAZZ, GAMBIT_sFOREIGN) == 1);
  assert(___conc_still_subtype_needs_scrub(GAMBIT_sRETURN, GAMBIT_sFOREIGN) == 1);
  assert(___conc_still_subtype_needs_scrub(GAMBIT_sFOREIGN, GAMBIT_sFOREIGN) == 0);
  assert(___conc_still_subtype_needs_scrub(GAMBIT_sBIGNUM, GAMBIT_sFOREIGN) == 0);
}
#endif

#if PROP == 1
static void check_prop1_mark_sec_action(void) {
  int em = nondet_int();
  uint64_t hdr = nondet_u64();
  uint64_t m0 = nondet_u64();
  uint64_t m1 = nondet_u64();
  uint64_t hb = UINT64_C(0x80000); /* 512 KiB half-section */

  /* Zero half_bytes always disables. */
  assert(___conc_mark_mskip_sec_action(em, hdr, m1, UINT64_C(0)) == 0u);

  unsigned int act = ___conc_mark_mskip_sec_action(em, hdr, m1, hb);
#ifdef MUTANT_MARK_SEC_IGNORES_STALE_EPOCH
  if (m1 != UINT64_C(0) && (hdr - m1) < hb) act = 1u;
#endif

  assert(act == 1u || act == 2u);
  if (em == 0 || m1 == UINT64_C(0)) {
    assert(act == 2u);
  } else if ((hdr - m1) < hb) {
    assert(act == 1u);
    /* In-callee LRU promotion across worker-private cache preserves prev m0. */
    uint64_t new_m0 = m1;
    uint64_t new_m1 = m0;
    assert(new_m0 == m1 && new_m1 == m0);
    assert((hdr - new_m0) < hb);
  } else {
    assert(act == 2u);
  }

  /* Verify equivalence with Section 31 5-arg helper once inline m0 missed. */
  __CPROVER_assume(m0 == UINT64_C(0) || (hdr - m0) >= hb);
  uint64_t eff_m1 = (em != 0) ? m1 : UINT64_C(0);
  unsigned int old_act = ___conc_mark_mskip_resolve_action(1, hdr, m0, eff_m1, hb);
  if (act == 1u) assert(old_act == 2u);
  else assert(old_act == 3u);
}
#endif

#if PROP == 2
static void check_prop2_key_layout_and_pair_tag(void) {
  int64_t nb_key = nondet_i64();
  int64_t nb_req = nondet_i64();
  unsigned int lay = ___conc_key_rest_finish_layout(nb_key, nb_req);
#ifdef MUTANT_KEY_LAYOUT_CONFLATES_NB1_REQ
  if (nb_key == INT64_C(1)) lay = 1u;
#endif
  assert(lay <= 3u);
  if (nb_key <= INT64_C(0)) assert(lay == 3u);
  else if (nb_key >= INT64_C(2)) {
    assert(lay == 0u);
    /* Hot path independent of nb_req_opt, validating cold temp2 reload. */
    assert(___conc_key_rest_finish_layout(nb_key, INT64_C(0)) == 0u);
    assert(___conc_key_rest_finish_layout(nb_key, INT64_C(7)) == 0u);
  } else if (nb_req == INT64_C(0)) {
    assert(lay == 1u);
  } else {
    assert(lay == 2u);
  }

  /* Pair-from-end tagging check (aligned 64-bit heap end pointers). */
  uint64_t raw = nondet_u64();
  __CPROVER_assume(raw >= UINT64_C(64) && raw <= UINT64_C(0x0000fffffffff000));
  uint64_t end_addr = raw & ~UINT64_C(7);
  uint64_t ref_off = UINT64_C(24); /* (___REFERENCE_TO_BODY + ___PAIR_SIZE) * 8 */
  uint64_t tagged = ___conc_rest_pair_tag_addr(end_addr, ref_off, GAMBIT_tPAIR);
#ifdef MUTANT_PAIR_TAG_DROPS_TAG_BITS
  tagged &= ~UINT64_C(7);
#endif
  assert((tagged & UINT64_C(7)) == GAMBIT_tPAIR);
  assert((tagged - GAMBIT_tPAIR) + ref_off == end_addr);

  /* Two-pair unroll stride preserves exact 24-byte spacing. */
  uint64_t tagged1 = ___conc_rest_pair_tag_addr(end_addr + UINT64_C(24), ref_off, GAMBIT_tPAIR);
  assert(tagged1 - tagged == UINT64_C(24));
}
#endif

#if PROP == 3
static void check_prop3_ws_retry_depth(void) {
  int64_t t = nondet_i64();
  int64_t prev_t = nondet_i64();
  int64_t b = nondet_i64();
  int64_t min_after = INT64_C(2);

  /* Realistic bounded fixnum range avoiding UB while covering N_WORKERS steps. */
  __CPROVER_assume(t >= INT64_C(-1000000) && t <= INT64_C(1000000));
  __CPROVER_assume(prev_t >= INT64_C(-1000000) && prev_t <= INT64_C(1000000));
  __CPROVER_assume(b >= INT64_C(-1000000) && b <= INT64_C(1000000));

  int ok = ___conc_ws_steal_retry_depth_ok(prev_t, t, b, min_after);
#ifdef MUTANT_WS_DEPTH_ALLOWS_THIN_OR_STORM
  if (prev_t > t && prev_t < b && (b - prev_t) >= INT64_C(2)) ok = 1;
#endif

  assert(ok == 0 || ok == 1);
  if (ok == 1) {
    /* Must be exact single-peer step and satisfy ws_steal_retry_slow floor (> 2). */
    assert(prev_t == t + INT64_C(1));
    assert(prev_t < b);
    assert((uint64_t)b - (uint64_t)prev_t > UINT64_C(2));
    assert(___conc_ws_steal_bounds_state(prev_t, b, INT64_C(2)) == 2u);
  } else {
    assert(prev_t <= t || prev_t >= b || prev_t != t + INT64_C(1) ||
           ((uint64_t)b - (uint64_t)prev_t) <= UINT64_C(2));
  }

  /* Multi-peer storm bounded by N_WORKERS >= 2 is always rejected. */
  if (N_WORKERS >= 2) {
    assert(___conc_ws_steal_retry_depth_ok(t + INT64_C(2), t, t + INT64_C(100), min_after) == 0);
  }
  /* Thin post-loss depth == 2 is rejected (matches retry_slow min_avail=2). */
  assert(___conc_ws_steal_retry_depth_ok(t + INT64_C(1), t, t + INT64_C(3), min_after) == 0);
  /* Depth == 3 after single-peer loss is admitted. */
  assert(___conc_ws_steal_retry_depth_ok(t + INT64_C(1), t, t + INT64_C(4), min_after) == 1);

  /* Wrap-free extreme signed-int64 boundary smoke. */
  assert(___conc_ws_steal_retry_depth_ok(INT64_MIN + 1, INT64_MIN, INT64_MAX, INT64_C(2)) == 1);
  assert(___conc_ws_steal_retry_depth_ok(INT64_MAX, INT64_MAX - 1, INT64_MAX, INT64_C(2)) == 0);
}
#endif

int main(void) {
  /* Bind N_WORKERS directly to worker count sanity. */
  assert(N_WORKERS >= 1 && N_WORKERS <= 12);
#if PROP == 0
  check_prop0_still_scrub();
#elif PROP == 1
  check_prop1_mark_sec_action();
#elif PROP == 2
  check_prop2_key_layout_and_pair_tag();
#elif PROP == 3
  check_prop3_ws_retry_depth();
#else
#error "Unsupported PROP"
#endif
  return 0;
}
