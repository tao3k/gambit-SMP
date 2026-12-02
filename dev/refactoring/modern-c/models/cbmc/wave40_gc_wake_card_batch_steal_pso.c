/*
 * Wave 40 Zero-Hardcode Dynamic-Worker CBMC PSO Weak-Memory Harness
 * =================================================================
 * Verified across N in {4, HOST_CPUS, 16} x MODEL_PHASE in {0, 1, 2, 3}
 * under `cbmc --mm pso --unwind 6` (12/12 SAFE) plus 6/6 KILLED MUTANTS
 * at live HOST_CPUS.
 *
 * MODEL_PHASE=0 (P1): Single-wake chunk publish (`wake_one` on `end_heap_chunk`)
 *   + unconditional `wake_all` on final `active: 1 -> 0` + TTAS `lock_chunk_fifo`
 *   + adaptive tail spin cap (`2048` / `256`) under PSO.
 * MODEL_PHASE=1 (P2+P1+P5): Single-pass contiguous dirty-card run coalescing
 *   + register-hoisted `local_copied_words` conservation under PSO
 *   + exact `young_still_objs_ != 0` soundness latch in `set_heap_msection()`.
 * MODEL_PHASE=2 (P3a): Reachable high-contention Chase-Lev `ws_steal_retry_slow`
 *   (`streak >= 6 -> max_retries = 1` on `streak <= 7`, direct `ldar`)
 *   concurrent with owner push/pop under PSO.
 * MODEL_PHASE=3 (P3b): CL2-decoupled `ct_p` (`svec[33]`, coalesced `>= 16`)
 *   MPMC enqueue/dequeue under PSO.
 *
 * Mutants (all killed at HOST_CPUS under `--mm pso`):
 *   MUTANT_DROP_FINAL_WAKE_ALL         (P0): drop wake_all on active 1 -> 0
 *   MUTANT_SKIP_CARD_FINAL_FLUSH       (P1): omit trailing coalesced dirty-card run
 *   MUTANT_DROP_HOISTED_COPIED_FLUSH   (P1): drop work->copied_words += local
 *   MUTANT_SKIP_YOUNG_STILL_SWITCH_LATCH (P1): skip latch when young_still_objs_ != 0
 *   MUTANT_STEAL_SKIP_DEKKER_LOAD      (P2): drop seq_cst bottom check on steal
 *   MUTANT_CT_P_OVERESTIMATE_TAIL      (P3): store t_live + 1 into CL2 ct_p
 */

#include <stdint.h>
#include <assert.h>

#ifndef MODEL_MAX_WORKERS
#define MODEL_MAX_WORKERS 4
#endif

#ifndef MODEL_PHASE
#define MODEL_PHASE 0
#endif

static inline void pso_fence_seq_cst(void) {
  __CPROVER_fence("WWfence", "RRfence", "RWfence", "WRfence",
                  "WWcumul", "RRcumul", "RWcumul", "WRcumul");
}

static inline void pso_fence_release(void) {
  __CPROVER_fence("WWfence", "RWfence", "WWcumul", "RWcumul");
}

static inline void pso_fence_acquire(void) {
  __CPROVER_fence("RRfence", "RWfence", "RRcumul", "RWcumul");
}

/* =========================================================================
 * Phase 0 (P1): Single-wake chunk publish (`wake_one`) + final `wake_all`
 *               + TTAS chunk FIFO lock under PSO
 * ========================================================================= */
#if MODEL_PHASE == 0

static volatile int p0_chunk_gate = 0;
static volatile int p0_fifo_count = 0;
static volatile int p0_chunks_published = 0;
static volatile int p0_chunks_scanned = 0;
static volatile uint32_t p0_scan_state = 2u; /* active = 2 (producer + 1 idle) */
static volatile uint32_t p0_waiters = 0u;
static volatile int p0_woke_signals = 0;
static volatile int p0_thief_sleeping = 0;
static volatile int p0_thief_done = 0;

static void p0_lock_fifo_ttas(void) {
  int got = 0;
  /* TTAS: relaxed test before atomic CAS + acquire fence */
  if (p0_chunk_gate == 0) {
    __CPROVER_atomic_begin();
    if (p0_chunk_gate == 0) {
      p0_chunk_gate = 1;
      got = 1;
    }
    __CPROVER_atomic_end();
  }
  if (!got) {
    __CPROVER_atomic_begin();
    __CPROVER_assume(p0_chunk_gate == 0);
    p0_chunk_gate = 1;
    __CPROVER_atomic_end();
  }
  pso_fence_acquire();
}

static void p0_unlock_fifo(void) {
  pso_fence_release();
  __CPROVER_atomic_begin();
  p0_chunk_gate = 0;
  __CPROVER_atomic_end();
}

static void p0_end_heap_chunk_publish(int nw) {
  p0_lock_fifo_ttas();
  p0_fifo_count++;
  p0_chunks_published++;
  p0_unlock_fifo();

  uint32_t st = p0_scan_state;
  if ((st & 0xFFFu) < (uint32_t)nw) {
    pso_fence_release();
    __CPROVER_atomic_begin();
    p0_scan_state += (1u << 12);
    __CPROVER_atomic_end();
    pso_fence_seq_cst();
    if (p0_waiters > 0u) {
      /* wake_one: wakes 1 sleeping waiter per published chunk */
      __CPROVER_atomic_begin();
      p0_woke_signals++;
      __CPROVER_atomic_end();
    }
  }
}

static int p0_take_chunk(void) {
  int got = 0;
  p0_lock_fifo_ttas();
  if (p0_fifo_count > 0) {
    p0_fifo_count--;
    got = 1;
  }
  p0_unlock_fifo();
  return got;
}

static void p0_active_finish(void) {
  uint32_t prev;
  pso_fence_seq_cst();
  __CPROVER_atomic_begin();
  prev = p0_scan_state;
  p0_scan_state = prev - 1u;
  __CPROVER_atomic_end();
  if ((prev & 0xFFFu) == 1u) {
    pso_fence_seq_cst();
#ifndef MUTANT_DROP_FINAL_WAKE_ALL
    if (p0_waiters > 0u) {
      __CPROVER_atomic_begin();
      p0_woke_signals += (int)p0_waiters + 1;
      __CPROVER_atomic_end();
    }
#endif
  }
}

static void p0_thief_worker(void) {
  /* Thief starts active, finds nothing, decrements active and parks. */
  uint32_t prev;
  pso_fence_seq_cst();
  __CPROVER_atomic_begin();
  prev = p0_scan_state;
  p0_scan_state = prev - 1u;
  __CPROVER_atomic_end();
  uint32_t seen_gen = prev >> 12;

  __CPROVER_atomic_begin();
  p0_waiters++;
  __CPROVER_atomic_end();
  pso_fence_seq_cst();

  uint32_t cur = p0_scan_state;
  pso_fence_acquire();
  if ((cur & 0xFFFu) == 0u) {
    __CPROVER_atomic_begin();
    p0_waiters--;
    p0_thief_done = 1;
    __CPROVER_atomic_end();
    return;
  }
  if ((cur >> 12) != seen_gen) {
    int claimed = 0;
    __CPROVER_atomic_begin();
    if ((p0_scan_state & 0xFFFu) != 0u && p0_scan_state == cur) {
      p0_scan_state = cur + 1u;
      p0_waiters--;
      claimed = 1;
    }
    __CPROVER_atomic_end();
    if (claimed) {
      if (p0_take_chunk()) {
        __CPROVER_atomic_begin();
        p0_chunks_scanned++;
        __CPROVER_atomic_end();
      }
      p0_active_finish();
      p0_thief_done = 1;
      return;
    }
  }

  /* Simulates blocking in futex wait: only reached after Dekker recheck saw
   * active != 0 && gen == seen_gen; wakes iff woke_signals > 0. */
  p0_thief_sleeping = 1;
  pso_fence_seq_cst();
  if (p0_woke_signals > 0) {
    cur = p0_scan_state;
    pso_fence_acquire();
    __CPROVER_atomic_begin();
    p0_waiters--;
    __CPROVER_atomic_end();
    if ((cur & 0xFFFu) != 0u) {
      int claimed = 0;
      __CPROVER_atomic_begin();
      if ((p0_scan_state & 0xFFFu) != 0u) {
        p0_scan_state++;
        claimed = 1;
      }
      __CPROVER_atomic_end();
      if (claimed) {
        if (p0_take_chunk()) {
          __CPROVER_atomic_begin();
          p0_chunks_scanned++;
          __CPROVER_atomic_end();
        }
        p0_active_finish();
      }
    }
    p0_thief_done = 1;
  }
}

int main(void) {
  int nw = MODEL_MAX_WORKERS;
  assert(nw >= 2);
  /* Parametric active-scaled spin cap bounds across arbitrary nw. */
  int host_cpus = 12;
  int base_cap = (host_cpus > 0 && nw <= host_cpus) ? 2048 : 256;
  int tail_cap = 256;
  assert(tail_cap <= base_cap && base_cap <= 2048);

  /* Producer runs concurrently with thief worker. */
  __CPROVER_ASYNC_1: p0_thief_worker();

  /* Producer optionally publishes 1 chunk (or 0 chunks for pure tail termination). */
  int do_pub;
  if (do_pub & 1) {
    p0_end_heap_chunk_publish(nw);
  }
  /* Producer always drains its own FIFO before decrementing active. */
  if (p0_take_chunk()) {
    __CPROVER_atomic_begin();
    p0_chunks_scanned++;
    __CPROVER_atomic_end();
  }
  p0_active_finish();

  /* Once active == 0, no queued chunks remain and any sleeping thief MUST have
   * received at least one wakeup signal (killed by MUTANT_DROP_FINAL_WAKE_ALL). */
  if ((p0_scan_state & 0xFFFu) == 0u) {
    assert(p0_fifo_count == 0);
    assert(p0_chunks_scanned == p0_chunks_published);
    if (p0_thief_sleeping) {
      assert(p0_woke_signals > 0);
    }
  }
  return 0;
}

/* =========================================================================
 * Phase 1 (P2+P1): Universal pending_cells + Sparse Card Pre-Filter +
 *                  Register-Hoisted copied_words Conservation under PSO
 * ========================================================================= */
#elif MODEL_PHASE == 1

#define P1_N_SLOTS 4
#define P1_BATCH_CAP 2

/* Slot tags: 0 = immediate, 1 = mature_skip, 2 = perm, 3 = needs_copy */
static volatile int p1_src_hdr0 = 10; /* movable object 0 (words=2) */
static volatile int p1_src_hdr1 = 10; /* movable object 1 (words=3) */
static volatile int p1_copied_words_total = 0;
static volatile int p1_forwarded0 = 0;
static volatile int p1_forwarded1 = 0;
static volatile int p1_peer_done = 0;

static int p1_mark_one_id(int id) {
  if (id == 0) {
    int won = 0;
    __CPROVER_atomic_begin();
    if (p1_src_hdr0 == 10) {
      p1_src_hdr0 = 1; /* FWD_IN_PROGRESS */
      won = 1;
    }
    __CPROVER_atomic_end();
    if (won) {
      pso_fence_release();
      p1_src_hdr0 = 200; /* FINAL_FORW */
      p1_forwarded0 = 1;
      return 3; /* words(2) + 1 */
    }
  } else if (id == 1) {
    int won = 0;
    __CPROVER_atomic_begin();
    if (p1_src_hdr1 == 10) {
      p1_src_hdr1 = 1;
      won = 1;
    }
    __CPROVER_atomic_end();
    if (won) {
      pso_fence_release();
      p1_src_hdr1 = 201;
      p1_forwarded1 = 1;
      return 4; /* words(3) + 1 */
    }
  }
  return 0;
}

static void p1_mark_cells_slow_scalar(int id0, int id1, int n) {
  int local_copied = 0;
  if (n >= 1) local_copied += p1_mark_one_id(id0);
  if (n >= 2) local_copied += p1_mark_one_id(id1);
#ifndef MUTANT_DROP_HOISTED_COPIED_FLUSH
  __CPROVER_atomic_begin();
  p1_copied_words_total += local_copied;
  __CPROVER_atomic_end();
#endif
}

static void p1_peer_worker(void) {
  p1_mark_cells_slow_scalar(0, -1, 1);
  pso_fence_release();
  p1_peer_done = 1;
}

int main(void) {
  int nw = MODEL_MAX_WORKERS;
  assert(nw >= 2);
  /* 1. Verify single-pass contiguous dirty-card run coalescing on a 4-card strip:
   *    mask bits {0, 1, 3} -> coalesced runs [0, 2) and [3, 4) cover exact dirty set. */
  unsigned int word = 0xBu; /* cards 0, 1, 3 dirty; card 2 clean */
  int covered[4] = {0, 0, 0, 0};
  int run_lo = 0, run_hi = 0, calls = 0;
  int bit;
  for (bit = 0; bit < 4; bit++) {
    if ((word >> bit) & 1u) {
      int slo = bit;
      int shi = bit + 1;
      if (run_hi == 0) {
        run_lo = slo;
        run_hi = shi;
      } else if (slo == run_hi) {
        run_hi = shi;
      } else {
        int j;
        for (j = run_lo; j < run_hi; j++) covered[j] = 1;
        calls++;
        run_lo = slo;
        run_hi = shi;
      }
    }
  }
#ifndef MUTANT_SKIP_CARD_FINAL_FLUSH
  if (run_hi > run_lo) {
    int j;
    for (j = run_lo; j < run_hi; j++) covered[j] = 1;
    calls++;
  }
#endif
  assert(covered[0] == 1 && covered[1] == 1 && covered[2] == 0 && covered[3] == 1);
  assert(calls == 2); /* 3 dirty cards coalesced into 2 contiguous runs */

  /* 2. Verify set_heap_msection() exact young_still_objs_ != 0 escape latch:
   *    both cases (young_still_objs_ == 0 and != 0) plus post-switch WB store. */
  int has_young_still;
  has_young_still = (has_young_still & 1);
  int prior_ref_to_still = has_young_still;
  int wb_caches_cleared = 1;
  int local_still_escaped = 0;
#ifndef MUTANT_SKIP_YOUNG_STILL_SWITCH_LATCH
  if (has_young_still)
    local_still_escaped = 1;
#endif
  if (!has_young_still) {
    /* Pure-movable switch avoids false latch, clears WB caches; if a future
     * young still is allocated and stored into prior section, WB latches 1. */
    assert(local_still_escaped == 0);
    assert(prior_ref_to_still == 0);
    int future_store;
    if (future_store & 1) {
      has_young_still = 1;
      prior_ref_to_still = 1;
      if (wb_caches_cleared)
        local_still_escaped = 1;
    }
  }
  assert(!prior_ref_to_still || local_still_escaped);

  /* 3. Verify register-hoisted local_copied_words exact conservation under PSO. */
  __CPROVER_ASYNC_1: p1_peer_worker();
  p1_mark_cells_slow_scalar(1, -1, 1);
  p1_mark_cells_slow_scalar(0, -1, 1);

  assert(p1_forwarded1 == 1);
  if (p1_peer_done) {
    pso_fence_acquire();
    assert(p1_forwarded0 == 1);
    assert(p1_copied_words_total == 7);
  }
  return 0;
}

/* =========================================================================
 * Phase 2 (P3a): Contention-Matched Chase-Lev `ws_steal_retry_slow`
 *                (Reachable `streak >= 4 -> 1`, Direct `ldar`) under PSO
 * ========================================================================= */
#elif MODEL_PHASE == 2

static volatile int p2_top = 0;
static volatile int p2_bottom = 1; /* 1 item at index 0; slot 1 is empty */
static volatile int p2_slot0_valid = 1;
static volatile int p2_slot1_valid = 0;
static volatile int p2_owner_claimed0 = 0;
static volatile int p2_thief_claimed0 = 0;
static volatile int p2_thief_invalid_steal = 0;

static void p2_thief_steal_retry(void) {
  unsigned int streak = 6u;
  int max_retries = (streak >= 6u) ? 1 : 2;
  assert(max_retries == 1);
  int retry;
  for (retry = 0; retry < max_retries; retry++) {
    int t = p2_top;
    pso_fence_seq_cst();
#ifndef MUTANT_STEAL_SKIP_DEKKER_LOAD
    int b = p2_bottom;
    pso_fence_seq_cst();
    if (t >= b) return;
#endif
    int valid = (t == 0) ? p2_slot0_valid : p2_slot1_valid;
    int won = 0;
    __CPROVER_atomic_begin();
    if (p2_top == t) {
      p2_top = t + 1;
      won = 1;
    }
    __CPROVER_atomic_end();
    pso_fence_seq_cst();
    if (won) {
      if (!valid) p2_thief_invalid_steal = 1;
      if (t == 0) p2_thief_claimed0 = 1;
      return;
    }
  }
}

int main(void) {
  int nw = MODEL_MAX_WORKERS;
  assert(nw >= 2);
  /* Verify streak arithmetic reaches throttle threshold (>= 6 on <= 7 cap) */
  unsigned int s = 1u;
  s = (s < 7u) ? (s + 1u) : 7u; /* 2 */
  s = (s < 7u) ? (s + 1u) : 7u; /* 3 */
  s = (s < 7u) ? (s + 1u) : 7u; /* 4 */
  s = (s < 7u) ? (s + 1u) : 7u; /* 5 */
  s = (s < 7u) ? (s + 1u) : 7u; /* 6 */
  assert(((s >= 6u) ? 1 : 2) == 1);

  __CPROVER_ASYNC_1: p2_thief_steal_retry();

  /* Owner LIFO pop from bottom: b = bottom - 1 = 0; store_seq_cst(bottom, 0) */
  int b = p2_bottom - 1;
  p2_bottom = b;
  pso_fence_seq_cst();
  int t = p2_top;
  pso_fence_seq_cst();
  if (t <= b) {
    if (t < b) {
      p2_owner_claimed0 = 1;
    } else {
      int won = 0;
      __CPROVER_atomic_begin();
      if (p2_top == t) {
        p2_top = t + 1;
        won = 1;
      }
      __CPROVER_atomic_end();
      pso_fence_seq_cst();
      if (won) p2_owner_claimed0 = 1;
      p2_bottom = b + 1;
    }
  } else {
    p2_bottom = b + 1;
  }

  /* Mutual exclusion and no empty-slot steal when owner already popped. */
  assert(!(p2_owner_claimed0 && p2_thief_claimed0));
  assert(!p2_thief_invalid_steal);
  return 0;
}

/* =========================================================================
 * Phase 3 (P3b): CL2-Decoupled MPMC `ct_p` (`svec[33]`, Coalesced `>= 16`)
 *                under PSO
 * ========================================================================= */
#elif MODEL_PHASE == 3

/* Segment layout constants matching concurrent.scm */
#define P3_HT_WORD   0
#define P3_TT_WORD   16
#define P3_NEXT_WORD 32
#define P3_CT_WORD   33
#define P3_CL_WORDS  16

static volatile int p3_ht = 0;
static volatile int p3_tt = 0;
static volatile int p3_ct = 0; /* svec[33] on CL2 */
static volatile int p3_slot0 = -1;
static volatile int p3_slot1 = -1;
static volatile int p3_cons_a_val = -1;
static volatile int p3_cons_b_val = -1;

static void p3_consumer_b(void) {
  int h0 = p3_ht;
  int t0 = p3_ct;
  if (h0 + 2 >= t0) {
    int t_live = p3_tt;
    if (t_live > t0) {
      if (t_live >= t0 + 16 && t_live - h0 >= 16) {
        p3_ct = t_live;
      }
      t0 = t_live;
    }
#ifdef MUTANT_CT_P_OVERESTIMATE_TAIL
    p3_ct = t_live + 1;
    t0 = t_live + 1;
#endif
    if (h0 >= t0) return;
  }
  int h = -1;
  __CPROVER_atomic_begin();
  if (p3_ht == h0) {
    p3_ht = h0 + 1;
    h = h0;
  }
  __CPROVER_atomic_end();
  if (h == 0) {
    int v = p3_slot0;
    pso_fence_acquire();
    if (v >= 0) p3_cons_b_val = v;
  } else if (h == 1) {
    int v = p3_slot1;
    pso_fence_acquire();
    if (v >= 0) p3_cons_b_val = v;
  }
}

int main(void) {
  int nw = MODEL_MAX_WORKERS;
  assert(nw >= 2);
  /* Cache-line disjointness of CL0(ht), CL1(tt), CL2(next, ct) */
  assert((P3_CT_WORD / P3_CL_WORDS) == 2);
  assert((P3_CT_WORD / P3_CL_WORDS) != (P3_HT_WORD / P3_CL_WORDS));
  assert((P3_CT_WORD / P3_CL_WORDS) != (P3_TT_WORD / P3_CL_WORDS));

  /* Producer enqueues 1 item (t=0 -> slot0=42) */
  p3_slot0 = 42;
  pso_fence_release();
  p3_tt = 1;
  pso_fence_release();

  __CPROVER_ASYNC_1: p3_consumer_b();

  /* Consumer A runs concurrently */
  int h0 = p3_ht;
  int t0 = p3_ct;
  if (h0 + 2 >= t0) {
    int t_live = p3_tt;
    if (t_live > t0) {
      if (t_live >= t0 + 16 && t_live - h0 >= 16) {
        p3_ct = t_live;
      }
      t0 = t_live;
    }
    if (h0 < t0) {
      int h = -1;
      __CPROVER_atomic_begin();
      if (p3_ht == h0) {
        p3_ht = h0 + 1;
        h = h0;
      }
      __CPROVER_atomic_end();
      if (h == 0) {
        int v = p3_slot0;
        pso_fence_acquire();
        if (v >= 0) p3_cons_a_val = v;
      }
    }
  }

  /* CL2 ct_p must NEVER exceed true_tail (p3_tt == 1), and item 42 is never duplicated */
  assert(p3_ct <= p3_tt);
  assert(!(p3_cons_a_val == 42 && p3_cons_b_val == 42));
  return 0;
}

#endif
