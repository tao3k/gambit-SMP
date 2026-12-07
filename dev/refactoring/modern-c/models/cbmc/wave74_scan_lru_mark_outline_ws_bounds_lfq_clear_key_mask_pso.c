/*
 * Wave 74 Direct-Include Production-C CBMC PSO Model (68th CBMC Model)
 *
 * Directly includes `vendor/gambit/lib/conc_primitives.h` (Section 31) and
 * verifies bounded multi-worker PSO properties across N in {1, 4, 12} and
 * PROP in {0, 1, 2, 3}, plus 6 targeted negative mutants (expected RC=10):
 *   - MUTANT_SCAN_LRU_DROPS_M1_PROMOTION
 *   - MUTANT_MARK_RESOLVE_IGNORES_FAST_MINOR
 *   - MUTANT_MARK_RESOLVE_SKIPS_M1_CACHE
 *   - MUTANT_WS_BOUNDS_ALLOWS_THIN_RETRY
 *   - MUTANT_LFQ_SKIPS_HEAP_SLOT_CLEAR
 *   - MUTANT_KEY_REST_MASK_LEAKS_BIT1_FOR_NB1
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
extern int nondet_int(void);

static inline unsigned int call_scan_mru2(
    uint64_t hdr, uint64_t m0, uint64_t m1, uint64_t half_bytes)
{
  unsigned int r = ___conc_scan_mskip_mru2_lookup(hdr, m0, m1, half_bytes);
#ifdef MUTANT_SCAN_LRU_DROPS_M1_PROMOTION
  if (r == 2u)
    return 1u;
#endif
  return r;
}

static inline unsigned int call_mark_resolve(
    int fast_minor, uint64_t hdr, uint64_t m0, uint64_t m1, uint64_t half_bytes)
{
#ifdef MUTANT_MARK_RESOLVE_IGNORES_FAST_MINOR
  (void)fast_minor;
  return ___conc_mark_mskip_resolve_action(1, hdr, m0, m1, half_bytes);
#elif defined(MUTANT_MARK_RESOLVE_SKIPS_M1_CACHE)
  unsigned int r = ___conc_mark_mskip_resolve_action(
    fast_minor, hdr, m0, m1, half_bytes);
  return (r == 2u) ? 3u : r;
#else
  return ___conc_mark_mskip_resolve_action(
    fast_minor, hdr, m0, m1, half_bytes);
#endif
}

static inline unsigned int call_ws_bounds(
    int64_t t, int64_t b, int64_t min_avail)
{
#ifdef MUTANT_WS_BOUNDS_ALLOWS_THIN_RETRY
  if (t < b && min_avail > INT64_C(0) &&
      ((uint64_t)b - (uint64_t)t) == (uint64_t)min_avail)
    return 2u;
#endif
  return ___conc_ws_steal_bounds_state(t, b, min_avail);
}

static inline int call_lfq_slot_clear(int is_mem_allocated)
{
#ifdef MUTANT_LFQ_SKIPS_HEAP_SLOT_CLEAR
  (void)is_mem_allocated;
  return 0;
#else
  return ___conc_lfq_slot_clear_needed(is_mem_allocated);
#endif
}

static inline unsigned int call_key_rest_mask(
    unsigned int seen_mask, int64_t nb_key)
{
#ifdef MUTANT_KEY_REST_MASK_LEAKS_BIT1_FOR_NB1
  if (nb_key == INT64_C(1))
    return (~seen_mask) & 3u;
#endif
  return ___conc_key_rest_default_reload_mask(seen_mask, nb_key);
}

int main(void)
{
#if PROP == 0
  /* Universal specification + 2-way LRU retention across NPROC workers. */
  {
    uint64_t hdr = nondet_u64();
    uint64_t m0 = nondet_u64();
    uint64_t m1 = nondet_u64();
    uint64_t hb = nondet_u64();
    unsigned int r = call_scan_mru2(hdr, m0, m1, hb);
    assert(r <= 2u);
    if (hb == UINT64_C(0))
      assert(r == 0u);
    else if (m0 != UINT64_C(0) && (hdr - m0) < hb)
      assert(r == 1u);
    else if (m1 != UINT64_C(0) && (hdr - m1) < hb)
      assert(r == 2u);
    else
      assert(r == 0u);
  }
  {
    /* Disjoint halves A, B, C of size 512 KiB: start (m0=B, m1=A), hit A,
     * swap-promote on return 2u, then miss on C -> A MUST remain resident! */
    const uint64_t hb = UINT64_C(0x80000);
    const uint64_t baseA = UINT64_C(0x100000);
    const uint64_t baseB = UINT64_C(0x200000);
    const uint64_t baseC = UINT64_C(0x300000);
    int w;
    for (w = 0; w < NPROC; w++) {
      uint64_t offA = nondet_u64() & UINT64_C(0x7fff8);
      uint64_t offC = nondet_u64() & UINT64_C(0x7fff8);
      uint64_t m0 = baseB;
      uint64_t m1 = baseA;
      unsigned int h1 = call_scan_mru2(baseA + offA, m0, m1, hb);
      assert(h1 == 2u);
      if (h1 == 2u) {
        uint64_t tmp = m0;
        m0 = m1;
        m1 = tmp;
      }
      unsigned int h2 = call_scan_mru2(baseC + offC, m0, m1, hb);
      assert(h2 == 0u);
      m1 = m0;
      m0 = baseC;
      /* A must still hit in m1 (no premature eviction of recently-used A). */
      unsigned int h3 = call_scan_mru2(baseA + offA, m0, m1, hb);
      assert(h3 == 2u);
    }
  }

#elif PROP == 1
  /* Cold mark mature-miss dispatch across NPROC workers with PSO base sync. */
  {
    int fm = nondet_int();
    uint64_t hdr = nondet_u64();
    uint64_t m0 = nondet_u64();
    uint64_t m1 = nondet_u64();
    uint64_t hb = nondet_u64();
    unsigned int act = call_mark_resolve(fm, hdr, m0, m1, hb);
    assert(act <= 3u);
    if (fm == 0 || hb == UINT64_C(0)) {
      assert(act == 0u);
    } else if (m0 != UINT64_C(0) && (hdr - m0) < hb) {
      assert(act == 1u);
    } else if (m1 != UINT64_C(0) && (hdr - m1) < hb) {
      assert(act == 2u);
    } else {
      assert(act == 3u);
    }
  }
  {
    const uint64_t hb = UINT64_C(0x80000);
    uint64_t shared_b0[NPROC];
    uint64_t shared_b1[NPROC];
    int w;
    for (w = 0; w < NPROC; w++) {
      uint64_t b0 = UINT64_C(0x400000) + (uint64_t)w * UINT64_C(0x100000);
      uint64_t b1 = UINT64_C(0x2000000) + (uint64_t)w * UINT64_C(0x100000);
      uint64_t off = nondet_u64() & UINT64_C(0x7fff8);
      int pso_visible = nondet_int();
      shared_b0[w] = b0;
      shared_b1[w] = (pso_visible != 0) ? b1 : UINT64_C(0);
      unsigned int a_disabled = call_mark_resolve(0, b1 + off, shared_b0[w], b1, hb);
      assert(a_disabled == 0u);
      unsigned int a_sec = call_mark_resolve(1, b1 + off, shared_b0[w], shared_b1[w], hb);
      if (pso_visible != 0)
        assert(a_sec == 2u); /* Secondary cache hit skips radix table walk. */
      else
        assert(a_sec == 3u); /* Stale zero falls back cleanly to radix probe. */
    }
  }

#elif PROP == 2
  /* Wrap-free Chase-Lev steal bounds classifier + NPROC unique-ticket CAS. */
  {
    int64_t t = nondet_i64();
    int64_t b = nondet_i64();
    int64_t min_avail = nondet_i64();
    unsigned int st = call_ws_bounds(t, b, min_avail);
    assert(st <= 2u);
    if (t >= b) {
      assert(st == 0u);
    } else if (min_avail <= INT64_C(0)) {
      assert(st == 2u);
    } else {
      uint64_t dist = (uint64_t)b - (uint64_t)t;
      if (dist <= (uint64_t)min_avail)
        assert(st == 1u);
      else
        assert(st == 2u);
    }
  }
  {
    /* Extreme signed boundaries: no signed overflow UB. */
    assert(call_ws_bounds(INT64_MIN, INT64_MAX, INT64_MAX) == 2u);
    assert(call_ws_bounds(INT64_MIN, INT64_MIN + 2, 2) == 1u);
    assert(call_ws_bounds(INT64_MIN, INT64_MIN + 3, 2) == 2u);
    assert(call_ws_bounds(INT64_MAX, INT64_MIN, 0) == 0u);
    assert(call_ws_bounds(10, 12, 2) == 1u);
    assert(call_ws_bounds(10, 13, 2) == 2u);
    assert(call_ws_bounds(10, 11, 0) == 2u);
  }
  {
    /* Bounded NPROC thief CAS race with single-pass bounds guard. */
    int64_t tp = 0;
    int64_t bp = 4;
    int claimed[4] = {0, 0, 0, 0};
    int w;
    for (w = 0; w < NPROC; w++) {
      int64_t t_obs = tp;
      int64_t b_obs = nondet_int() ? bp : (tp + 2); /* PSO-stale b <= bp */
      if (b_obs > bp) b_obs = bp;
      int is_retry = nondet_int() & 1;
      unsigned int st = call_ws_bounds(t_obs, b_obs, is_retry ? 2 : 0);
      if (st == 2u && tp == t_obs) {
        assert(t_obs >= 0 && t_obs < bp);
        claimed[t_obs]++;
        assert(claimed[t_obs] == 1);
        tp = t_obs + 1;
      }
    }
    assert(tp <= bp);
  }

#elif PROP == 3
  /* Single-use LFQ slot-clear gate + open-mode monotone ct_p + key-rest mask. */
  {
    int is_mem = nondet_int();
    int clr = call_lfq_slot_clear(is_mem);
    if (is_mem != 0)
      assert(clr == 1);
    else
      assert(clr == 0);
  }
  {
    /* Open-mode ct_p across NPROC consumers under PSO-delayed overwrite:
     * guarded by ___conc_lfq_ct_monotone_advance_needed, ct_p never regresses
     * from 448 (sealed) or 449 (head-drained). */
    const int64_t cap = INT64_C(448);
    int64_t ct = 0;
    int w;
    int sealed_seen = 0;
    for (w = 0; w < NPROC; w++) {
      int ev = nondet_uint() % 3u;
      if (ev == 0) {
        int64_t cand = (int64_t)(nondet_uint() % 448u);
        int64_t cur = ct;
        if (___conc_lfq_ct_monotone_advance_needed(cur, cand, cap)) {
          assert(cur < cap && cand > cur && cand <= cap);
          ct = cand;
        }
      } else if (ev == 1) {
        if (ct < cap)
          ct = cap;
        sealed_seen = 1;
      } else {
        ct = cap + 1;
        sealed_seen = 1;
      }
      if (sealed_seen)
        assert(ct >= cap);
      assert(ct >= 0 && ct <= cap + 1);
    }
    /* Single-use segment retention: every consumed heap object is cleared. */
    for (w = 0; w < NPROC; w++) {
      int heap_obj = nondet_int() & 1;
      int retained = heap_obj;
      if (call_lfq_slot_clear(heap_obj))
        retained = 0;
      assert(retained == 0);
    }
  }
  {
    unsigned int seen = nondet_uint();
    int64_t nb_key = nondet_i64();
    unsigned int mask = call_key_rest_mask(seen, nb_key);
    assert(mask <= 3u);
    if (nb_key <= INT64_C(0)) {
      assert(mask == 0u);
    } else if (nb_key == INT64_C(1)) {
      assert((mask & 2u) == 0u);
      assert((mask & 1u) == (((seen & 1u) == 0u) ? 1u : 0u));
    } else {
      assert((mask & 1u) == (((seen & 1u) == 0u) ? 1u : 0u));
      assert((mask & 2u) == (((seen & 2u) == 0u) ? 2u : 0u));
    }
    /* Fast hot-path zero-reload invariant: */
    assert(call_key_rest_mask(1u, 1) == 0u);
    assert(call_key_rest_mask(3u, 2) == 0u);
    assert(call_key_rest_mask(0u, 1) == 1u);
    assert(call_key_rest_mask(1u, 2) == 2u);
    assert(call_key_rest_mask(2u, 2) == 1u);
    assert(call_key_rest_mask(0u, 2) == 3u);
  }
#endif
  return 0;
}
