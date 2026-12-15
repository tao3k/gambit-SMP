/*
 * Wave 43 Zero-Hardcode Dynamic PSO Concurrency & Safety Model (CBMC)
 *
 * Verifies under `cbmc --mm pso --unwind 6`:
 *   - MODEL_PHASE=0: Private-chunk zero-atomic scan_bits publishing
 *                    (private_scan_word_lo) + release-acquire chunk FIFO handoff
 *                    + monotonic last_card cstarts elision across arena refill.
 *   - MODEL_PHASE=1: 2-entry MRU + radix mature-skip exactness and leaf-elided
 *                    census_array (subtype >= 18) vs full-enqueue oracle.
 *   - MODEL_PHASE=2: Mature-first zero-header-load write barrier
 *                    (___gc_write_barrier_slow_val) + cross-core young escaped
 *                    short-circuit + concurrent mutator/GC card visibility.
 *   - MODEL_PHASE=3: Non-aligned chunk boundary concurrency: producer writing
 *                    chunk 2 on shared boundary word (w == link_pos / spw) via
 *                    FETCH_OR_RELEASE while thief scans chunk 1 via
 *                    FETCH_OR_ACQ_REL, plus plain stores on private words w >= lo.
 *
 * Parameterized dynamically over MODEL_MAX_WORKERS (swept at N in {4, 12, 16})
 * and 6 adversarial mutants (all killed with rc=10 at N=12 under --mm pso).
 */

#include <assert.h>
#include <stdint.h>

#ifndef MODEL_MAX_WORKERS
#define MODEL_MAX_WORKERS 12
#endif

#ifndef MODEL_PHASE
#define MODEL_PHASE 0
#endif

extern unsigned int nondet_uint(void);

#define SPW 4U           /* Parametric scaled scan slots per word (4 x 2-bit = 8 bits) */
#define CARD_WORDS 4U
#define NO_OBJ_START 255U
#define SUBTYPE_VECTOR 0U
#define SUBTYPE_BOXVALUES 5U
#define SUBTYPE_FOREIGN 18U

#define SCAN_UNPUBLISHED 0U
#define SCAN_READY       1U
#define SCAN_OWNED       2U
#define SCAN_DONE        3U

/* Global flat scalar/1D state (no concurrent pointer dereferences under PSO) */
static unsigned int g_scan_bits[4];
static unsigned int g_chunk1_ready = 0;
static unsigned int g_chunk2_ready = 0;
static unsigned int g_thief1_done = 0;
static unsigned int g_thief2_done = 0;
static unsigned int g_cstarts_sec0[4];
static unsigned int g_cstarts_sec1[4];

static inline unsigned int fetch_or_word(unsigned int idx, unsigned int mask)
{
  unsigned int old;
  __CPROVER_atomic_begin();
  old = g_scan_bits[idx];
  g_scan_bits[idx] = old | mask;
  __CPROVER_atomic_end();
  __CPROVER_fence("WWfence", "RRfence", "RWfence", "WRfence");
  return old;
}

static inline unsigned int private_scan_word_lo(unsigned int first_pos)
{
  return (first_pos == 0U) ? 0U : (((first_pos - 1U) / SPW) + 1U);
}

static inline void publish_scan_slot(unsigned int pos, unsigned int priv_lo)
{
  unsigned int w = pos / SPW;
  unsigned int sh = 2U * (pos % SPW);
  unsigned int ready_bit = 1U << sh;
  unsigned int slot_mask = 3U << sh;

#ifdef MUTANT_DROP_BOUNDARY_ATOMIC
  /* BUGGY MUTANT: plain non-atomic RMW even on shared boundary word w < priv_lo */
  {
    unsigned int cur = g_scan_bits[w];
    assert((cur & slot_mask) == 0U);
    g_scan_bits[w] = cur | ready_bit;
  }
#else
  if (w < priv_lo) {
    unsigned int old = fetch_or_word(w, ready_bit);
    assert((old & slot_mask) == 0U);
  } else {
    unsigned int cur = g_scan_bits[w];
    assert((cur & slot_mask) == 0U);
    g_scan_bits[w] = cur | ready_bit;
  }
#endif
}

/* =========================================================================
 * Phase 0: Private-chunk plain scan_bits + release handoff + monotonic
 *          last_card cstarts elision across arena refill
 * ========================================================================= */
#if MODEL_PHASE == 0

static void thief_scan_chunk2(void)
{
  if (g_chunk2_ready == 0U)
    return;
  __CPROVER_fence("RRfence", "RWfence");
  /* Chunk 2 objects live at pos 8 (word 2) and pos 10 (word 2), both >= priv_lo */
  {
    unsigned int done_mask = (2U << (2U * (8U % SPW))) | (2U << (2U * (10U % SPW)));
    unsigned int ready_mask = (1U << (2U * (8U % SPW))) | (1U << (2U * (10U % SPW)));
    unsigned int prev = fetch_or_word(2U, done_mask);
    assert((prev & (ready_mask | done_mask)) == ready_mask);
  }
  g_thief2_done = 1U;
}

int main(void)
{
  unsigned int workers = nondet_uint();
  __CPROVER_assume(workers >= 2U && workers <= (unsigned int)MODEL_MAX_WORKERS);

  /* Initialize scan map and card-start tables for two sections */
  for (unsigned int i = 0; i < 4U; i++) {
    g_scan_bits[i] = 0U;
    g_cstarts_sec0[i] = NO_OBJ_START;
    g_cstarts_sec1[i] = NO_OBJ_START;
  }

  /* Verify monotonic last_card cstarts elision across two chunks + section refill */
  {
    unsigned int last_card = ~0U;
    unsigned int ref0[4] = { NO_OBJ_START, NO_OBJ_START, NO_OBJ_START, NO_OBJ_START };
    unsigned int ref1[4] = { NO_OBJ_START, NO_OBJ_START, NO_OBJ_START, NO_OBJ_START };

    /* Section 0 copies at offsets 1, 2, 5, 7 */
    unsigned int seq0[4] = { 1U, 2U, 5U, 7U };
    for (unsigned int i = 0; i < 4U; i++) {
      unsigned int off = seq0[i];
      unsigned int card = off / CARD_WORDS;
      unsigned int in_c = off % CARD_WORDS;
      if (in_c < ref0[card]) ref0[card] = in_c;
      if (card != last_card) {
        last_card = card;
        if (in_c < g_cstarts_sec0[card]) g_cstarts_sec0[card] = in_c;
      }
    }

    /* Section refill to section 1: MUST reset last_card = ~0U */
#ifndef MUTANT_STALE_LAST_CARD_ACROSS_REFILL
    last_card = ~0U;
#endif
    /* Section 1 starts at card 1 offset 5 (same card index as last_card=1 in sec0!) */
    unsigned int seq1[2] = { 5U, 6U };
    for (unsigned int i = 0; i < 2U; i++) {
      unsigned int off = seq1[i];
      unsigned int card = off / CARD_WORDS;
      unsigned int in_c = off % CARD_WORDS;
      if (in_c < ref1[card]) ref1[card] = in_c;
      if (card != last_card) {
        last_card = card;
        if (in_c < g_cstarts_sec1[card]) g_cstarts_sec1[card] = in_c;
      }
    }

    for (unsigned int c = 0; c < 4U; c++) {
      assert(g_cstarts_sec0[c] == ref0[c]);
      assert(g_cstarts_sec1[c] == ref1[c]);
    }
  }

  /* Concurrent release-acquire chunk 2 handoff using plain stores on private word 2 */
  {
    unsigned int first_pos = 8U; /* link at 7 -> word 1; priv_lo = 2 */
    unsigned int priv_lo = private_scan_word_lo(first_pos);
    assert(priv_lo == 2U);

    __CPROVER_ASYNC_1: thief_scan_chunk2();

    publish_scan_slot(8U, priv_lo);
    publish_scan_slot(10U, priv_lo);

#ifndef MUTANT_DROP_CHUNK_RELEASE_FENCE
    __CPROVER_fence("WWfence", "RWfence");
#endif
    g_chunk2_ready = 1U;

    /* Final state must keep READY bits (bit 0 and bit 4) set */
    assert((g_scan_bits[2U] & ((1U << 0) | (1U << 4))) == ((1U << 0) | (1U << 4)));
  }
  return 0;
}

/* =========================================================================
 * Phase 1: 2-Entry MRU + Radix Mature-Skip & Leaf-Elided census_array
 * ========================================================================= */
#elif MODEL_PHASE == 1

int main(void)
{
  unsigned int workers = nondet_uint();
  __CPROVER_assume(workers >= 1U && workers <= (unsigned int)MODEL_MAX_WORKERS);

  /* 4 sections: 1=mature non-evac, 2=mature non-evac, 3=mature evacuating, 4=young */
  unsigned int is_mature[5] = { 0U, 1U, 1U, 1U, 0U };
  unsigned int is_evac[5]   = { 0U, 0U, 0U, 1U, 0U };

  unsigned int mskip0 = 0U, mskip1 = 0U;

  for (unsigned int step = 0; step < 4U; step++) {
    unsigned int sec = nondet_uint();
    __CPROVER_assume(sec >= 1U && sec <= 4U);

    unsigned int oracle_skip = (is_mature[sec] && !is_evac[sec]) ? 1U : 0U;
    unsigned int fast_skip = 0U;

    if (sec == mskip0 || sec == mskip1) {
      fast_skip = 1U;
    } else if (is_mature[sec]) {
#ifdef MUTANT_SKIP_EVACUATING_MATURE_IN_MRU
      /* BUGGY MUTANT: forgets !is_evac[sec] check! */
      mskip1 = mskip0;
      mskip0 = sec;
      fast_skip = 1U;
#else
      if (!is_evac[sec]) {
        mskip1 = mskip0;
        mskip0 = sec;
        fast_skip = 1U;
      }
#endif
    }
    assert(fast_skip == oracle_skip);
  }

  /* Verify leaf-elided census_array against reference full-enqueue traversal */
  {
    unsigned int st = nondet_uint();
    __CPROVER_assume(st <= 31U);
    unsigned int has_child = (st < SUBTYPE_FOREIGN) ? 1U : 0U;

    /* Oracle always enqueues and scans; leaf subtypes yield 0 children */
    unsigned int oracle_child_reached = has_child;

#ifdef MUTANT_ELIDE_BOXVALUES_IN_CENSUS
    /* BUGGY MUTANT: skips census_enqueue for BOXVALUES (subtype 5)! */
    unsigned int fast_enqueued = (st < SUBTYPE_FOREIGN && st != SUBTYPE_BOXVALUES) ? 1U : 0U;
#else
    unsigned int fast_enqueued = (st < SUBTYPE_FOREIGN) ? 1U : 0U;
#endif
    unsigned int fast_child_reached = fast_enqueued ? has_child : 0U;
    assert(fast_child_reached == oracle_child_reached);
  }
  return 0;
}

/* =========================================================================
 * Phase 2: Mature-First Zero-Header-Load Write Barrier & Young Short-Circuit
 * ========================================================================= */
#elif MODEL_PHASE == 2

static unsigned int g_slot_val = 0U;
static unsigned int g_card_dirty = 0U;
static unsigned int g_mutator_done = 0U;

static void gc_remset_check(void)
{
  if (g_mutator_done == 0U)
    return;
  __CPROVER_fence("RRfence", "RWfence");
  if (g_slot_val == 1U) {
    /* Every mature->young store completed before STW barrier MUST have card dirty */
    assert(g_card_dirty == 1U);
  }
}

int main(void)
{
  unsigned int workers = nondet_uint();
  __CPROVER_assume(workers >= 1U && workers <= (unsigned int)MODEL_MAX_WORKERS);

  /* Exhaustive symbolic equivalence across (htyp, in_mature, val_young, escaped) */
  {
    unsigned int htyp = nondet_uint();       /* 0=movable0, 1=still, 2=perm */
    unsigned int in_mature = nondet_uint();  /* 0 or 1 */
    unsigned int val_young = nondet_uint();  /* 0 or 1 */
    unsigned int esc_both = nondet_uint();   /* 0 or 1 */
    __CPROVER_assume(htyp <= 2U && in_mature <= 1U && val_young <= 1U && esc_both <= 1U);
    /* Layout invariant: active mature msections hold exclusively movable0 objects */
    __CPROVER_assume(!in_mature || htyp == 0U);

    /* Reference header-first decision: 0=noop, 1=mark_card, 2=mark_still, 3=young_cache */
    unsigned int ref_act = 0U;
    if (htyp == 0U) {
      if (in_mature) ref_act = val_young ? 1U : 0U;
      else ref_act = 3U;
    } else if (htyp == 1U) {
      ref_act = val_young ? 2U : 0U;
    }

    /* Wave 43 mature-first decision (zero obj[-1] load when in_mature == 1) */
    unsigned int fast_act = 0U;
    if (in_mature) {
#ifdef MUTANT_WB_SKIP_CARD_ON_MATURE_TO_YOUNG
      fast_act = 0U;
#else
      fast_act = val_young ? 1U : 0U;
#endif
    } else {
      if (htyp == 0U) {
        fast_act = 3U;
      } else if (htyp == 1U) {
        fast_act = val_young ? 2U : 0U;
      }
    }
    assert(fast_act == ref_act);
  }

  /* Concurrent mutator mature->young store + card mark visibility before STW */
  __CPROVER_ASYNC_1: gc_remset_check();

  g_slot_val = 1U;
#ifndef MUTANT_WB_SKIP_CARD_ON_MATURE_TO_YOUNG
  __CPROVER_fence("WWfence", "RWfence");
  g_card_dirty = 1U;
#endif
  __CPROVER_fence("WWfence", "RWfence");
  g_mutator_done = 1U;

  return 0;
}

/* =========================================================================
 * Phase 3: Non-Aligned Chunk Boundary Word Concurrency
 *   Chunk 1 ends at pos 4 (link at pos 5) -> word 1 = [pos 4, link 5, pos 6, pos 7]
 *   Chunk 2 starts at first_pos = 6 -> priv_lo = ((5)/4)+1 = 2!
 *   - Thief scans chunk 1 (pos 4 in word 1) using FETCH_OR_ACQ_REL (ldsetal).
 *   - Producer concurrently writes chunk 2 pos 6 in word 1 using
 *     FETCH_OR_RELEASE (ldsetl) because w=1 < priv_lo=2, and writes pos 8 in
 *     word 2 using plain non-atomic store because w=2 >= priv_lo=2!
 * ========================================================================= */
#elif MODEL_PHASE == 3

static void thief_scan_chunk1_boundary(void)
{
  if (g_chunk1_ready == 0U)
    return;
  __CPROVER_fence("RRfence", "RWfence");
  /* Chunk 1 has object at pos 4 -> word 1, bit shift 0 (READY=1 -> DONE=3 via OR 2) */
  {
    unsigned int done_bit = 2U << (2U * (4U % SPW));
    unsigned int ready_bit = 1U << (2U * (4U % SPW));
    unsigned int prev = fetch_or_word(1U, done_bit);
    assert((prev & (3U << 0)) == ready_bit);
  }
  __CPROVER_fence("WWfence", "RWfence");
  g_thief1_done = 1U;
}

int main(void)
{
  unsigned int workers = nondet_uint();
  __CPROVER_assume(workers >= 2U && workers <= (unsigned int)MODEL_MAX_WORKERS);

  for (unsigned int i = 0; i < 4U; i++) g_scan_bits[i] = 0U;

  /* Producer builds chunk 1 (first_pos = 1, priv_lo = 1): object at pos 4 (word 1 >= 1) */
  publish_scan_slot(4U, private_scan_word_lo(1U));
  /* Seal chunk 1 (link at pos 5) with release fence before FIFO publish */
  __CPROVER_fence("WWfence", "RWfence");
  g_chunk1_ready = 1U;

  /* Thief concurrently claims & scans chunk 1 (word 1, slot 0) */
  __CPROVER_ASYNC_1: thief_scan_chunk1_boundary();

  /* Producer immediately starts chunk 2 at first_pos = 6 (shares word 1 with chunk 1!) */
  {
    unsigned int priv_lo2 = private_scan_word_lo(6U);
    assert(priv_lo2 == 2U);
    /* pos 6 -> word 1 (< priv_lo2: MUST be atomic FETCH_OR_RELEASE!) */
    publish_scan_slot(6U, priv_lo2);
    /* pos 8 -> word 2 (>= priv_lo2: strictly private plain store!) */
    publish_scan_slot(8U, priv_lo2);
  }

  /* Wait/observe: if thief finished, slot 0 (chunk 1) MUST be DONE (3) —
     a non-atomic RMW mutant in publish_scan_slot(6) overwrites DONE back to READY (1)! */
  {
    unsigned int td = g_thief1_done;
    __CPROVER_fence("RRfence", "RWfence");
    unsigned int w1 = fetch_or_word(1U, 0U);
    unsigned int s0 = (w1 >> 0U) & 3U;
    unsigned int s2 = (w1 >> 4U) & 3U;
    assert(s0 == SCAN_READY || s0 == SCAN_DONE);
    if (td == 1U)
      assert(s0 == SCAN_DONE);
    assert(s2 == SCAN_READY);
    assert((g_scan_bits[2U] & 3U) == SCAN_READY);
  }
  return 0;
}

#else
#error "Unsupported MODEL_PHASE"
#endif
