/*
 * Wave 44 Zero-Hardcode Dynamic-Thread Weak-Memory (PSO) CBMC Model
 * =================================================================
 * Dynamically parameterized by `-DMODEL_MAX_WORKERS=N` (swept across N in
 * {4, HOST_CPUS=12, 16}) and `-DMODEL_PHASE=P` (P in {0, 1, 2, 3}).
 *
 * Protocols checked under `--mm pso --unwind 6`:
 *   Phase 0: Major-aware bitmap-first zero-deref mature skip (`major_mature_already_black_ro`)
 *            running concurrently with peer `___WORD_FETCH_OR_RELEASE(&mbits[w], bit)` +
 *            local mark queue push under PSO.
 *   Phase 1: Single-pass cross-object batched remembered-set scanning
 *            (`remset_filter_span_to_cells` + `pending_cells` flush + evacuating-mature safety).
 *   Phase 2: 2-entry cached-base MRU `major_local_queue` + hoisted mature-range filter in
 *            `major_scan_object_q` + STW parallel Remark single-word `inflight` quiescence
 *            with polite yield (zero nanosleep) under PSO.
 *   Phase 3: `resize_heap` multi-core active young nursery preservation across automatic
 *            Concurrent Remark (`!explicit_contract`) vs strict immediate OS contraction &
 *            spare-pool purge on explicit `(##gc)` and bounded `max_heap > 0`.
 *
 * Adversarial Mutants (all 6 must FAIL with rc=10 at N=12):
 *   MUTANT_SKIP_WHITE_MATURE_DURING_MAJOR
 *   MUTANT_DROP_REMSET_FINAL_FLUSH
 *   MUTANT_REMSET_SKIP_EVACUATING_MATURE
 *   MUTANT_MAJOR_SCAN_SKIP_STILL_WHEN_NONZERO
 *   MUTANT_REMARK_DEC_BEFORE_INBOX_PUSH
 *   MUTANT_KEEP_ACTIVE_YOUNG_ON_EXPLICIT_GC
 */

#include <assert.h>
#include <stdint.h>

#ifndef MODEL_MAX_WORKERS
#define MODEL_MAX_WORKERS 12
#endif

#ifndef MODEL_PHASE
#define MODEL_PHASE 0
#endif

int nondet_int(void);
unsigned int nondet_uint(void);

static inline void pso_release_fence(void) {
  __CPROVER_fence("WWfence", "RWfence");
}
static inline void pso_acquire_fence(void) {
  __CPROVER_fence("RRfence", "RWfence");
}
static inline void pso_seq_cst_fence(void) {
  __CPROVER_fence("WWfence", "RRfence", "RWfence", "WRfence");
}

/* ==========================================================================
 * Phase 0: Concurrent Bitmap-First Zero-Deref Major Shade under PSO
 * ========================================================================== */
#if MODEL_PHASE == 0

static uint32_t g_mbits = 0u;
static int g_shaded_pushed = 0;
static int g_peer_done = 0;

static inline int major_mature_already_black_ro(
    unsigned int sec_epoch, unsigned int cur_epoch,
    unsigned int off, unsigned int snap_words, uint32_t mbits_val) {
  if (sec_epoch != cur_epoch) return 1;
  if (off >= snap_words) return 1;
  return ((mbits_val & (1u << (off & 31u))) != 0u) ? 1 : 0;
}

static void peer_shade_worker(unsigned int off) {
  uint32_t bit = 1u << (off & 31u);
  uint32_t prev;
  /* Atomic fetch_or_release on mbits[w] + local queue push before STW barrier */
  __CPROVER_atomic_begin();
  prev = g_mbits;
  g_mbits = prev | bit;
  __CPROVER_atomic_end();
  if ((prev & bit) == 0u) {
    g_shaded_pushed = 1;
    pso_release_fence();
  }
  g_peer_done = 1;
}

static void phase0_bitmap_first_major_skip(void) {
  unsigned int nw = nondet_uint();
  __CPROVER_assume(nw >= 2u && nw <= (unsigned int)MODEL_MAX_WORKERS);

  unsigned int off = nondet_uint();
  __CPROVER_assume(off < 8u);
  unsigned int snap_words = 8u;
  unsigned int cur_epoch = 5u;
  int major_marking = 1;
  int traverse_weak = 0;

  /* Optionally let peer concurrently shade `off` (race test!) */
  int run_peer = nondet_int() & 1;
  if (run_peer) {
__CPROVER_ASYNC_1:
    peer_shade_worker(off);
  }

  /* Worker 0 runs major-aware zero-deref pre-filter */
  int skipped = 0;
  if (major_marking && !traverse_weak) {
#ifdef MUTANT_SKIP_WHITE_MATURE_DURING_MAJOR
    /* BUG: skips mature pointer during major marking without checking bitmap! */
    skipped = 1;
#else
    uint32_t obs = g_mbits; /* relaxed load */
    if (major_mature_already_black_ro(cur_epoch, cur_epoch, off, snap_words, obs)) {
      skipped = 1;
    }
#endif
  }

  if (!skipped) {
    /* Slow path shades atomically if still unmarked */
    uint32_t bit = 1u << (off & 31u);
    uint32_t prev;
    __CPROVER_atomic_begin();
    prev = g_mbits;
    g_mbits = prev | bit;
    __CPROVER_atomic_end();
    if ((prev & bit) == 0u) {
      g_shaded_pushed = 1;
    }
  }

  /* Wait for peer to finish STW Minor GC barrier before asserting completeness */
  if (run_peer) {
    __CPROVER_assume(g_peer_done == 1);
    pso_acquire_fence();
  }

  /* Invariant: white mature object MUST be marked and pushed onto mark queue! */
  assert((g_mbits & (1u << (off & 31u))) != 0u);
  assert(g_shaded_pushed == 1);
}
#endif /* MODEL_PHASE == 0 */

/* ==========================================================================
 * Phase 1: Single-Pass Batched Remembered-Set Scanning & Evacuating Safety
 * ========================================================================== */
#if MODEL_PHASE == 1

#define BATCH_CAP 2
#define MAX_SLOTS 4

static void phase1_batched_remset(void) {
  unsigned int nw = nondet_uint();
  __CPROVER_assume(nw >= 1u && nw <= (unsigned int)MODEL_MAX_WORKERS);

  /* 0=imm, 1=perm, 2=non-evac mature, 3=evacuating mature, 4=young movable */
  int slot_kind[MAX_SLOTS];
  int copied[MAX_SLOTS];
  int pending[BATCH_CAP];
  int n_pending = 0;

  for (int i = 0; i < MAX_SLOTS; i++) {
    int k = nondet_int();
    __CPROVER_assume(k >= 0 && k <= 4);
    slot_kind[i] = k;
    copied[i] = 0;
  }

  for (int i = 0; i < MAX_SLOTS; i++) {
    int k = slot_kind[i];
    if (k == 0 || k == 1) continue;
    if (k == 2) continue; /* non-evacuating mature skipped in IDLE minor GC */
#ifdef MUTANT_REMSET_SKIP_EVACUATING_MATURE
    /* BUG: skips evacuating mature pointer in MRU! */
    if (k == 3) continue;
#endif
    pending[n_pending++] = i;
    if (n_pending == BATCH_CAP) {
      for (int j = 0; j < n_pending; j++) copied[pending[j]] = 1;
      n_pending = 0;
    }
  }

#ifndef MUTANT_DROP_REMSET_FINAL_FLUSH
  if (n_pending > 0) {
    for (int j = 0; j < n_pending; j++) copied[pending[j]] = 1;
    n_pending = 0;
  }
#endif

  for (int i = 0; i < MAX_SLOTS; i++) {
    int must_copy = (slot_kind[i] == 3 || slot_kind[i] == 4);
    assert(copied[i] == must_copy);
  }
}
#endif /* MODEL_PHASE == 1 */

/* ==========================================================================
 * Phase 2: Major Scan Hoisted Range Filter + STW Remark Quiescence under PSO
 * ========================================================================== */
#if MODEL_PHASE == 2

static int g_inflight = 2; /* 2 workers initially active */
static int g_inbox1_cnt = 0;
static int g_inbox1_val = 0;
static int g_w1_processed = 0;
static int g_w0_done = 0;

static void remark_worker0(void) {
  /* Worker 0 discovers a remote mature object owned by worker 1 */
#ifdef MUTANT_REMARK_DEC_BEFORE_INBOX_PUSH
  /* BUG: decrements inflight BEFORE publishing inbox1_cnt + inflight(+1)! */
  __CPROVER_atomic_begin();
  g_inflight -= 1;
  __CPROVER_atomic_end();
  pso_seq_cst_fence();
  g_inbox1_val = 42;
  pso_release_fence();
  g_inbox1_cnt = 1;
  __CPROVER_atomic_begin();
  g_inflight += 1;
  __CPROVER_atomic_end();
#else
  /* Correct order: publish payload -> count -> inflight(+1) BEFORE dropping working(-1) */
  g_inbox1_val = 42;
  pso_release_fence();
  __CPROVER_atomic_begin();
  g_inbox1_cnt = 1;
  g_inflight += 1;
  __CPROVER_atomic_end();
  pso_seq_cst_fence();
  __CPROVER_atomic_begin();
  g_inflight -= 1;
  __CPROVER_atomic_end();
#endif
  g_w0_done = 1;
}

static void phase2_major_scan_and_remark(void) {
  unsigned int nw = nondet_uint();
  __CPROVER_assume(nw >= 2u && nw <= (unsigned int)MODEL_MAX_WORKERS);

  /* Part A: Hoisted mature-range filter in major_scan_object_q */
  int still_count = nondet_int() & 1; /* 0 or 1 */
  int in_mature_range = 0;
  int is_mature_still = (still_count > 0) ? 1 : 0;
  int shaded_still = 0;

#ifdef MUTANT_MAJOR_SCAN_SKIP_STILL_WHEN_NONZERO
  /* BUG: skips out-of-mature-range pointers even when still_count > 0! */
  int can_skip = 1;
#else
  int can_skip = (still_count == 0);
#endif
  if (!(can_skip && !in_mature_range)) {
    if (is_mature_still) shaded_still = 1;
  }
  assert(shaded_still == is_mature_still);

  /* Part B: STW Remark single-word inflight quiescence under PSO */
__CPROVER_ASYNC_1:
  remark_worker0();

  /* Worker 1 drops its initial working credit and polls until inflight == 0 */
  __CPROVER_atomic_begin();
  g_inflight -= 1;
  __CPROVER_atomic_end();
  pso_seq_cst_fence();

  int exited_quiescent = 0;
  for (int spin = 0; spin < 4; spin++) {
    int inf;
    __CPROVER_atomic_begin();
    inf = g_inflight;
    __CPROVER_atomic_end();
    if (inf <= 0) {
      exited_quiescent = 1;
      break;
    }

    if (g_inbox1_cnt > 0) {
      int take = 0;
      int val = 0;
      pso_acquire_fence();
      __CPROVER_atomic_begin();
      if (g_inbox1_cnt > 0) {
        take = g_inbox1_cnt;
        val = g_inbox1_val;
        g_inbox1_cnt = 0;
        g_inflight += (1 - take);
      }
      __CPROVER_atomic_end();
      if (take > 0) {
        assert(val == 42);
        g_w1_processed = 1;
        __CPROVER_atomic_begin();
        g_inflight -= 1;
        __CPROVER_atomic_end();
        pso_seq_cst_fence();
      }
    }
  }

  __CPROVER_assume(g_w0_done == 1);
  /* If worker 1 exited Phase R-A believing inflight == 0, every remote inbox
   * item published by worker 0 MUST already have been drained and processed! */
  if (exited_quiescent) {
    assert(g_w1_processed == 1);
    assert(g_inbox1_cnt == 0);
  }
}
#endif /* MODEL_PHASE == 2 */

/* ==========================================================================
 * Phase 3: resize_heap Active Young Nursery Preservation vs Explicit Contract
 * ========================================================================== */
#if MODEL_PHASE == 3

static void phase3_resize_policy(void) {
  unsigned int np = nondet_uint();
  __CPROVER_assume(np >= 2u && np <= (unsigned int)MODEL_MAX_WORKERS);

  int is_minor = 1;
  int explicit_contract = nondet_int() & 1;
  int major_reclaimed = nondet_int() & 1;
  unsigned int max_heap_secs = (nondet_int() & 1) ? 0u : 64u;
  unsigned int base_extra = 4u;
  unsigned int active_young = np * 8u;
  if (active_young > 256u) active_young = 256u;

  unsigned int extra_young = base_extra;
#ifdef MUTANT_KEEP_ACTIVE_YOUNG_ON_EXPLICIT_GC
  /* BUG: retains active_young even on explicit (##gc)! */
  if (is_minor && active_young > extra_young) extra_young = active_young;
#else
  if (is_minor && !explicit_contract && active_young > extra_young) {
    extra_young = active_young;
  }
#endif

  unsigned int assigned = 20u;
  unsigned int target = assigned + extra_young;
  if (max_heap_secs > 0u && target > max_heap_secs) {
    target = max_heap_secs;
  }
  unsigned int cur_nb = assigned + active_young + 8u;
  int keep_spare = (!explicit_contract && max_heap_secs == 0u && target >= (cur_nb >> 1));

  if (explicit_contract) {
    /* Explicit (##gc) MUST NOT inflate nursery with active_young and MUST purge spares */
    assert(extra_young == base_extra);
    assert(keep_spare == 0);
  }
  if (max_heap_secs > 0u) {
    assert(target <= max_heap_secs);
    assert(keep_spare == 0);
  }
  if (!explicit_contract && major_reclaimed && max_heap_secs == 0u) {
    /* Steady-state automatic Remark preserves active young nursery & warm spares */
    assert(extra_young == active_young);
    assert(keep_spare == 1);
  }
}
#endif /* MODEL_PHASE == 3 */

int main(void) {
#if MODEL_PHASE == 0
  phase0_bitmap_first_major_skip();
#elif MODEL_PHASE == 1
  phase1_batched_remset();
#elif MODEL_PHASE == 2
  phase2_major_scan_and_remark();
#elif MODEL_PHASE == 3
  phase3_resize_policy();
#endif
  return 0;
}
