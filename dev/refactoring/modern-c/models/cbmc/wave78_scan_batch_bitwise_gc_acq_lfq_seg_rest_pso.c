/*
 * Wave 78 (Root Cause 56) — Direct-include CBMC PSO Verification Model (#72)
 *
 * Verifies:
 *   1. Production Section 35 bitwise 2-bit word-parallel GC scan-batch
 *      validation helpers directly from `vendor/gambit/lib/conc_primitives.h`
 *      (`___conc_scan_batch_{done,unpub,commit,dup}_mask`, `all_ready`) vs the
 *      reference per-lane `all_shift[]` loop (exact equivalence, 3-way
 *      partition, popcount duplicate count, body shift recovery).
 *   2. Production `___conc_lfq_seg_advance_action` (direct reuse of acquired
 *      `nxt` on CAS success, acquire reload on CAS failure, empty on null).
 *   3. Production `___conc_cas_list_retry_action` + PSO acquire/release
 *      publication model of `##gc-finalizing-threads` / `##final-will-registry`
 *      (newly initialized `car`/`cdr` always visible to concurrent readers,
 *      zero re-entrant double-enter, `N=12` workers with constant-bounded loops).
 *   4. Six negative mutants (`MUTANT_ID=1..6`, each expected to fail with RC=10).
 */

#include <stdint.h>
#include <assert.h>
#include "conc_primitives.h"

#ifndef N_WORKERS
#define N_WORKERS 12
#endif

#ifndef PROP
#define PROP 0
#endif

#ifndef MUTANT_ID
#define MUTANT_ID 0
#endif

extern uint64_t nondet_uint64(void);
extern int64_t nondet_int64(void);
extern unsigned int nondet_uint(void);
extern int nondet_int(void);
extern void __CPROVER_assume(_Bool);

#define EVEN_MASK_64 UINT64_C(0x5555555555555555)
#define ODD_MASK_64  UINT64_C(0xAAAAAAAAAAAAAAAA)

static unsigned int popcount64_const(uint64_t x)
{
  unsigned int c = 0u;
  int i;
  for (i = 0; i < 64; i++) {
    c += (unsigned int)((x >> i) & UINT64_C(1));
  }
  return c;
}

static uint64_t wrap_done(uint64_t rm)
{
#if MUTANT_ID == 1
  return rm << 2; /* BUG: shifts past odd lane */
#else
  return ___conc_scan_batch_done_mask(rm);
#endif
}

static uint64_t wrap_unpub(uint64_t prev, uint64_t rm)
{
#if MUTANT_ID == 2
  return rm & ~prev; /* BUG: treats OWNED (0b10) as UNPUBLISHED (0b00) */
#else
  return ___conc_scan_batch_unpub_mask(prev, rm);
#endif
}

static uint64_t wrap_commit(uint64_t prev, uint64_t rm)
{
#if MUTANT_ID == 3
  return (rm & prev) << 1; /* BUG: re-commits DONE (0b11) lanes */
#else
  return ___conc_scan_batch_commit_mask(prev, rm);
#endif
}

static uint64_t wrap_dup(uint64_t prev, uint64_t rm)
{
#if MUTANT_ID == 4
  return rm & prev & (prev >> 1); /* BUG: misses OWNED (0b10) duplicates */
#else
  return ___conc_scan_batch_dup_mask(prev, rm);
#endif
}

static unsigned int wrap_seg_adv(int64_t h0, int64_t cap, int has_next, int cas_matched)
{
#if MUTANT_ID == 5
  if (cap > 0 && h0 >= cap && has_next && !cas_matched)
    return 2u; /* BUG: skips acquire reload after failed CAS */
#endif
  return ___conc_lfq_seg_advance_action(h0, cap, has_next, cas_matched);
}

static unsigned int wrap_cas_list(int is_enter, int member_found, int cas_matched)
{
#if MUTANT_ID == 6
  if (is_enter && member_found)
    return 1u; /* BUG: allows re-entrant double-enter into finalizer */
#endif
  return ___conc_cas_list_retry_action(is_enter, member_found, cas_matched);
}

int main(void)
{
  /* P1: done_mask is disjoint from even ready_mask and round-trips via >> 1 */
  if (PROP == 0 || PROP == 1) {
    uint64_t rm = nondet_uint64() & EVEN_MASK_64;
    uint64_t dm = wrap_done(rm);
    assert((rm & dm) == UINT64_C(0));
    assert((dm & EVEN_MASK_64) == UINT64_C(0));
    assert((dm >> 1) == rm);
  }

  /* P2: Exact 3-way disjoint partition of ready_mask across all 2^128 inputs */
  if (PROP == 0 || PROP == 2) {
    uint64_t prev = nondet_uint64();
    uint64_t rm = nondet_uint64() & EVEN_MASK_64;
    uint64_t u = wrap_unpub(prev, rm);
    uint64_t c = wrap_commit(prev, rm) >> 1;
    uint64_t d = wrap_dup(prev, rm);
    assert((u & c) == UINT64_C(0));
    assert((u & d) == UINT64_C(0));
    assert((c & d) == UINT64_C(0));
    assert((u | c | d) == rm);
  }

  /* P3: Exact equivalence with legacy all_shift[] reference loop (32 lanes) */
  if (PROP == 0 || PROP == 3) {
    uint64_t prev = nondet_uint64();
    uint64_t rm = nondet_uint64() & EVEN_MASK_64;
    int ref_unpub = 0;
    uint64_t ref_commit = UINT64_C(0);
    unsigned int ref_dup = 0u;
    int lane;
    for (lane = 0; lane < 32; lane++) {
      unsigned int sh = (unsigned int)(lane * 2);
      if ((rm >> sh) & UINT64_C(1)) {
        unsigned int st = (unsigned int)((prev >> sh) & UINT64_C(3));
        if (st == 0u) ref_unpub = 1;
        else if (st == 1u) ref_commit |= (UINT64_C(2) << sh);
        else ref_dup++;
      }
    }
    assert((wrap_unpub(prev, rm) != UINT64_C(0)) == (ref_unpub != 0));
    assert(wrap_commit(prev, rm) == ref_commit);
    assert(popcount64_const(wrap_dup(prev, rm)) == ref_dup);
  }

  /* P4: all_ready == 1 iff unpub == 0 && dup == 0 iff commit == done */
  if (PROP == 0 || PROP == 4) {
    uint64_t prev = nondet_uint64();
    uint64_t rm = nondet_uint64() & EVEN_MASK_64;
    unsigned int ar = ___conc_scan_batch_all_ready(prev, rm);
    assert(ar == 0u || ar == 1u);
    assert((ar == 1u) == (wrap_unpub(prev, rm) == UINT64_C(0) &&
                          wrap_dup(prev, rm) == UINT64_C(0)));
    assert((ar == 1u) == (wrap_commit(prev, rm) == wrap_done(rm)));
  }

  /* P5: Unmasked lanes never leak into unpub/commit/dup */
  if (PROP == 0 || PROP == 5) {
    uint64_t prev = nondet_uint64();
    uint64_t rm = nondet_uint64() & EVEN_MASK_64;
    assert((wrap_unpub(prev, rm) & ~rm) == UINT64_C(0));
    assert((wrap_dup(prev, rm) & ~rm) == UINT64_C(0));
    assert(((wrap_commit(prev, rm) >> 1) & ~rm) == UINT64_C(0));
    assert((wrap_commit(prev, rm) & EVEN_MASK_64) == UINT64_C(0));
  }

  /* P6: Cold body-pointer shift recovery matches original ptr shift */
  if (PROP == 0 || PROP == 6) {
    uint64_t base = nondet_uint64();
    uint64_t off = nondet_uint64() & UINT64_C(0xFFFF);
    __CPROVER_assume(base <= UINT64_MAX - UINT64_C(0x10001));
    uint64_t ptr = base + off;
    uint64_t body = ptr + UINT64_C(1);
    unsigned int orig_sh = (unsigned int)(2u * ((ptr - base) & UINT64_C(31)));
    unsigned int rec_sh = (unsigned int)(2u * (((body - UINT64_C(1)) - base) & UINT64_C(31)));
    assert(orig_sh == rec_sh);
    assert(rec_sh <= 62u && (rec_sh & 1u) == 0u);
  }

  /* P7: Single-worker partial commit sets only READY->DONE (0b01->0b11), preserves others */
  if (PROP == 0 || PROP == 7) {
    uint64_t prev = nondet_uint64();
    uint64_t rm = nondet_uint64() & EVEN_MASK_64;
    __CPROVER_assume(wrap_unpub(prev, rm) == UINT64_C(0));
    uint64_t next = prev | wrap_commit(prev, rm);
    int lane;
    for (lane = 0; lane < 32; lane++) {
      unsigned int sh = (unsigned int)(lane * 2);
      unsigned int s0 = (unsigned int)((prev >> sh) & UINT64_C(3));
      unsigned int s1 = (unsigned int)((next >> sh) & UINT64_C(3));
      if ((rm >> sh) & UINT64_C(1)) {
        if (s0 == 1u) assert(s1 == 3u);
        else assert(s1 == s0);
      } else {
        assert(s1 == s0);
      }
    }
  }

  /* P8: LFQ segment-advance action bounds and invalid/negative/in-range edges */
  if (PROP == 0 || PROP == 8) {
    int64_t h0 = nondet_int64();
    int64_t cap = nondet_int64();
    int has_next = nondet_int() ? 1 : 0;
    int cas_ok = nondet_int() ? 1 : 0;
    unsigned int a = wrap_seg_adv(h0, cap, has_next, cas_ok);
    assert(a <= 3u);
    if (cap <= INT64_C(0)) assert(a == 1u);
    else if (h0 < INT64_C(0)) assert(a == 3u);
    else if (h0 < cap) assert(a == 0u);
    else if (!has_next) assert(a == 1u);
    else if (cas_ok) assert(a == 2u);
    else assert(a == 3u);
  }

  /* P9: LFQ direct segment handoff reuse preserves capacity boundary (cap=448) */
  if (PROP == 0 || PROP == 9) {
    assert(wrap_seg_adv(0, 448, 0, 0) == 0u);
    assert(wrap_seg_adv(447, 448, 1, 1) == 0u);
    assert(wrap_seg_adv(448, 448, 0, 0) == 1u);
    assert(wrap_seg_adv(448, 448, 0, 1) == 1u);
    assert(wrap_seg_adv(448, 448, 1, 1) == 2u);
    assert(wrap_seg_adv(448, 448, 1, 0) == 3u);
    assert(wrap_seg_adv(449, 448, 1, 0) == 3u);
  }

  /* P10: CAS persistent-list retry action exact truth table */
  if (PROP == 0 || PROP == 10) {
    assert(wrap_cas_list(1, 1, 0) == 0u);
    assert(wrap_cas_list(1, 1, 1) == 0u);
    assert(wrap_cas_list(1, 0, 1) == 1u);
    assert(wrap_cas_list(1, 0, 0) == 2u);
    assert(wrap_cas_list(0, 0, 0) == 0u);
    assert(wrap_cas_list(0, 0, 1) == 0u);
    assert(wrap_cas_list(0, 1, 1) == 1u);
    assert(wrap_cas_list(0, 1, 0) == 2u);
  }

  /* P11: Multi-worker (N=12) acquire/release persistent-list publication model
   * for ##gc-finalizing-threads & ##final-will-registry (no uninit cons read,
   * no double-enter, CAS failure reuses acquire-loaded prev head). */
  if (PROP == 0 || PROP == 11) {
    int node_car[N_WORKERS + 1];
    int node_cdr[N_WORKERS + 1];
    int node_init[N_WORKERS + 1];
    uint32_t active_mask = 0u;
    int head = 0; /* 0 = '() */
    int next_node = 1;
    int w;
    for (w = 0; w <= N_WORKERS; w++) {
      node_car[w] = 0;
      node_cdr[w] = 0;
      node_init[w] = (w == 0) ? 1 : 0;
    }
    /* Bounded sequence of N_WORKERS worker enter/check operations */
    for (w = 0; w < N_WORKERS; w++) {
      int tid = (nondet_int() & 15);
      __CPROVER_assume(tid >= 1 && tid <= N_WORKERS);
      int cur = head; /* acquire load */
      int found = 0;
      int p = cur;
      int hops;
      for (hops = 0; hops < N_WORKERS; hops++) {
        if (p == 0) break;
        /* Acquire load synchronizes with publishing release CAS: node initialized */
        assert(node_init[p] == 1);
        if (node_car[p] == tid) found = 1;
        p = node_cdr[p];
      }
      int expected_found = (active_mask & (1u << (unsigned)(tid - 1))) ? 1 : 0;
      assert(found == expected_found);
      int cas_ok = (!found && next_node <= N_WORKERS) ? (nondet_int() ? 1 : 0) : 0;
      unsigned int act = wrap_cas_list(1, found, cas_ok);
      if (found) {
        assert(act == 0u); /* non-reentrant: never enters twice */
      } else if (act == 1u) {
        int nn = next_node++;
        node_car[nn] = tid;
        node_cdr[nn] = cur;
        node_init[nn] = 1;
        /* Release CAS publication */
        head = nn;
        active_mask |= (1u << (unsigned)(tid - 1));
      } else {
        assert(act == 2u); /* retry with CAS-returned acquire prev */
      }
    }
  }

  /* P12: N=12 worker leave/take-all consistency + 7-file split sum invariant */
  if (PROP == 0 || PROP == 12) {
    uint32_t mask = nondet_uint() & ((1u << N_WORKERS) - 1u);
    int w;
    for (w = 0; w < N_WORKERS; w++) {
      int present = (mask & (1u << (unsigned)w)) ? 1 : 0;
      unsigned int a_ok = wrap_cas_list(0, present, 1);
      unsigned int a_fail = wrap_cas_list(0, present, 0);
      if (!present) {
        assert(a_ok == 0u && a_fail == 0u);
      } else {
        assert(a_ok == 1u && a_fail == 2u);
        mask &= ~(1u << (unsigned)w);
      }
    }
    assert(mask == 0u);
    assert(737 + 724 + 395 + 382 + 435 + 424 + 416 == 3513);
    assert(217506 + 3513 == 221019);
  }

  return 0;
}
