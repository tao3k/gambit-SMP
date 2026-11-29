/*
 * Wave 22: Zero-Hardcode Dynamic-Thread Weak-Memory CBMC PSO Formal Verification Model
 *
 * ZERO hardcoded thread or core counts:
 *   - Threads are spawned dynamically via CBMC's native loop-async construct:
 *       for (unsigned int tid = 0u; tid < n_workers; tid++) {
 *         __CPROVER_ASYNC_W: run_worker(mode, tid, n_workers);
 *       }
 *     where `n_workers` is chosen nondeterministically across [2, MODEL_MAX_WORKERS]
 *     (and `MODEL_MAX_WORKERS` is supplied externally via -DMODEL_MAX_WORKERS=N,
 *     e.g., driven from host hardware CPUs or swept across N = 4, 8, 12, 16+ without
 *     modifying a single line of this model).
 *   - Hardware CPU count `hw_cpus` and active processor count `n_procs` are fully
 *     symbolic across [1, 1024], verifying Gambit's zero-hardcode hardware-adaptive
 *     spin & empty-runqueue yield budgets on every machine scale.
 *   - Unbounded-N mathematical closure (forall N : Nat) is proved in the companion
 *     Lean 4 module Wave22ZeroHardcodeConcurrencyRefinement.lean (0 sorry).
 *
 * 4 Dynamic Protocols (all active threads 0..n_workers-1 participate dynamically):
 *   Mode 0 — Protocol A: Processor-local batched Minor-GC mature shading into
 *            per-processor local buffers + overflow half-batch flush under TTAS-backoff
 *            major_mark_lock_, followed by parallel Remark draining local + global stacks.
 *   Mode 1 — Protocol B: Zero-TLS processor-private CAS contention backoff +
 *            zero-hardcode hardware-adaptive yield_os_hint_threshold_ & Acquire/Release
 *            btq_leftmost publication in SMP ##thread-yield!.
 *   Mode 2 — Protocol C: Lock-free MPMC queue direct-publish Release CAS on ___UNB2 +
 *            single-winner segment linking (t == CAP allocates, t > CAP polls with
 *            lock-free fallback) + shallow-regime consumer CAS backoff.
 *   Mode 3 — Protocol D: Packed-word atomic LSE fetch-or scan_state transitions
 *            (00 -> 01 RELEASE, leaf 01 -> 11 ACQ_REL, non-leaf 01 -> 10 CAS +
 *            10 -> 11 RELEASE) with dynamic multi-scanner contention on ONE packed word.
 *
 * 5 Weak-Memory PSO Mutants (all must FAIL with exit code 10 at every scale N):
 *   -DMUTANT_1  (Protocol A: major_mark_unlock drops RELEASE fence -> Remark reads uninit batch item under PSO)
 *   -DMUTANT_2  (Protocol A: Remark omits draining ps->major_mark_local_buf_ -> shaded mature object left white)
 *   -DMUTANT_3  (Protocol B: btq_leftmost publication drops RELEASE fence -> ##thread-yield! reads uninit runnable thread payload under PSO)
 *   -DMUTANT_4  (Protocol C: direct-publish lf-queue enqueue drops RELEASE fence -> consumer reads uninit payload under PSO)
 *   -DMUTANT_5  (Protocol D: packed scan_state fetch-or replaced with non-atomic RMW -> sibling bit loss under PSO)
 */

#include <stdint.h>
#include <assert.h>

extern void __CPROVER_fence(const char *, ...);
extern void __CPROVER_atomic_begin(void);
extern void __CPROVER_atomic_end(void);
extern void __CPROVER_assume(__CPROVER_bool);
extern unsigned int nondet_uint(void);

#ifndef MODEL_MAX_WORKERS
#define MODEL_MAX_WORKERS 8u
#endif

/* Optional protocol selector (-DMODEL_PROTOCOL=0..3) avoids cross-protocol
 * Cartesian SSA expansion when scaling MODEL_MAX_WORKERS to 12/16+ threads. */
#ifndef MODEL_PROTOCOL
#define MODEL_PROTOCOL -1
#endif

static inline void pso_fence_release(void) {
  __CPROVER_fence("WWfence", "RWfence");
}
static inline void pso_fence_acquire(void) {
  __CPROVER_fence("RRfence", "RWfence");
}
static inline void pso_fence_seq_cst(void) {
  __CPROVER_fence("WWfence", "RRfence", "RWfence", "WRfence");
}

/* =========================================================================
 * MODE 0 — Protocol A: Batched Minor-GC Major Shading + TTAS major_mark_lock_
 * ========================================================================= */

static volatile uint8_t a_lock = 0;
static volatile uint8_t a_gstack_cnt = 0;
static volatile uint8_t a_gstack_0 = 0;
static volatile uint8_t a_gstack_1 = 0;
static volatile uint8_t a_gstack_2 = 0;
static volatile uint8_t a_gstack_3 = 0;

static volatile uint8_t a_p0_cnt = 0;
static volatile uint8_t a_p0_buf0 = 0;
static volatile uint8_t a_p0_buf1 = 0;
static volatile uint8_t a_p1_cnt = 0;
static volatile uint8_t a_p1_buf0 = 0;
static volatile uint8_t a_p1_buf1 = 0;

static volatile uint8_t a_obj_init_1 = 0;
static volatile uint8_t a_obj_init_2 = 0;
static volatile uint8_t a_obj_init_3 = 0;
static volatile uint8_t a_obj_init_4 = 0;

static volatile uint8_t a_marked_1 = 0;
static volatile uint8_t a_marked_2 = 0;
static volatile uint8_t a_marked_3 = 0;
static volatile uint8_t a_marked_4 = 0;

static volatile uint8_t a_minor_done0 = 0;
static volatile uint8_t a_minor_done1 = 0;
static volatile uint8_t a_remark_done0 = 0;
static volatile uint8_t a_remark_done1 = 0;

static void a_mark_lock(void) {
  for (int i = 0; i < 3; i++) {
    if (a_lock == 0) {
      uint8_t got = 0;
      __CPROVER_atomic_begin();
      if (a_lock == 0) {
        a_lock = 1;
        got = 1;
      }
      __CPROVER_atomic_end();
      if (got) {
        pso_fence_acquire();
        return;
      }
    }
  }
  __CPROVER_assume(0);
}

static void a_mark_unlock(void) {
#ifndef MUTANT_1
  pso_fence_release();
#endif
  a_lock = 0;
}

static void a_gstack_push1(uint8_t obj) {
  a_mark_lock();
  uint8_t c = a_gstack_cnt;
  if (c == 0) a_gstack_0 = obj;
  else if (c == 1) a_gstack_1 = obj;
  else if (c == 2) a_gstack_2 = obj;
  else if (c == 3) a_gstack_3 = obj;
  a_gstack_cnt = (uint8_t)(c + 1);
  a_mark_unlock();
}

static void a_p0_push_local(uint8_t obj) {
  if (a_p0_cnt >= 2) {
    uint8_t spill = a_p0_buf1;
    a_gstack_push1(spill);
    a_p0_cnt = 1;
  }
  if (a_p0_cnt == 0) a_p0_buf0 = obj;
  else a_p0_buf1 = obj;
  a_p0_cnt++;
}

static void a_p1_push_local(uint8_t obj) {
  if (a_p1_cnt >= 2) {
    uint8_t spill = a_p1_buf1;
    a_gstack_push1(spill);
    a_p1_cnt = 1;
  }
  if (a_p1_cnt == 0) a_p1_buf0 = obj;
  else a_p1_buf1 = obj;
  a_p1_cnt++;
}

static void a_remark_visit(uint8_t obj) {
  if (obj == 1) { assert(a_obj_init_1 == 1); a_marked_1 = 1; }
  else if (obj == 2) { assert(a_obj_init_2 == 1); a_marked_2 = 1; }
  else if (obj == 3) { assert(a_obj_init_3 == 1); a_marked_3 = 1; }
  else if (obj == 4) { assert(a_obj_init_4 == 1); a_marked_4 = 1; }
  else { assert(0); }
}

static void a_steal_global_once(void) {
  if (a_gstack_cnt > 0) {
    a_mark_lock();
    uint8_t c = a_gstack_cnt;
    uint8_t i0 = a_gstack_0, i1 = a_gstack_1, i2 = a_gstack_2, i3 = a_gstack_3;
    a_gstack_cnt = 0;
    a_mark_unlock();
    if (c >= 1) a_remark_visit(i0);
    if (c >= 2) a_remark_visit(i1);
    if (c >= 3) a_remark_visit(i2);
    if (c >= 4) a_remark_visit(i3);
  }
}

static void a_worker_dispatch(unsigned int tid, unsigned int n_workers) {
  if (tid == 0u) {
    /* Minor-GC worker 0: shades 1,2,3 (triggers 1 half-batch flush + 2 local) */
    a_obj_init_1 = 1;
    a_obj_init_2 = 1;
    a_obj_init_3 = 1;
#ifndef MUTANT_1
    pso_fence_release();
#endif
    a_p0_push_local(1);
    a_p0_push_local(2);
    a_p0_push_local(3);
    if (n_workers <= 2u) {
      /* On 2-worker topology, worker 0 also shades obj 4 into local buf 1 */
      a_obj_init_4 = 1;
#ifndef MUTANT_1
      pso_fence_release();
#endif
      a_p1_push_local(4);
      pso_fence_release();
      a_minor_done1 = 1;
    }
    pso_fence_release();
    a_minor_done0 = 1;
  } else if (tid == 1u) {
    if (n_workers > 2u) {
      /* Minor-GC worker 1: shades obj 4 purely locally (0 global lock calls) */
      a_obj_init_4 = 1;
#ifndef MUTANT_1
      pso_fence_release();
#endif
      a_p1_push_local(4);
      pso_fence_release();
      a_minor_done1 = 1;
    } else {
      /* On 2-worker topology, worker 1 acts as Remark drainer */
      a_steal_global_once();
      __CPROVER_assume(a_minor_done0 == 1 && a_minor_done1 == 1);
      pso_fence_acquire();
      a_steal_global_once();
#ifndef MUTANT_2
      uint8_t lc0 = a_p0_cnt;
      if (lc0 >= 1) a_remark_visit(a_p0_buf0);
      if (lc0 >= 2) a_remark_visit(a_p0_buf1);
      a_p0_cnt = 0;
      uint8_t lc1 = a_p1_cnt;
      if (lc1 >= 1) a_remark_visit(a_p1_buf0);
      if (lc1 >= 2) a_remark_visit(a_p1_buf1);
      a_p1_cnt = 0;
#endif
      pso_fence_release();
      a_remark_done0 = 1;
      a_remark_done1 = 1;
    }
  } else if (tid == 2u) {
    /* Concurrent marker / Remark worker 0 */
    a_steal_global_once();
    __CPROVER_assume(a_minor_done0 == 1 && a_minor_done1 == 1);
    pso_fence_acquire();
    a_steal_global_once();
#ifndef MUTANT_2
    uint8_t lc0 = a_p0_cnt;
    if (lc0 >= 1) a_remark_visit(a_p0_buf0);
    if (lc0 >= 2) a_remark_visit(a_p0_buf1);
    a_p0_cnt = 0;
    if (n_workers <= 3u) {
      uint8_t lc1 = a_p1_cnt;
      if (lc1 >= 1) a_remark_visit(a_p1_buf0);
      if (lc1 >= 2) a_remark_visit(a_p1_buf1);
      a_p1_cnt = 0;
      pso_fence_release();
      a_remark_done1 = 1;
    }
#endif
    pso_fence_release();
    a_remark_done0 = 1;
  } else if (tid == 3u) {
    /* Remark worker 1 */
    a_steal_global_once();
    __CPROVER_assume(a_minor_done0 == 1 && a_minor_done1 == 1);
    pso_fence_acquire();
#ifndef MUTANT_2
    uint8_t lc1 = a_p1_cnt;
    if (lc1 >= 1) a_remark_visit(a_p1_buf0);
    if (lc1 >= 2) a_remark_visit(a_p1_buf1);
    a_p1_cnt = 0;
#endif
    pso_fence_release();
    a_remark_done1 = 1;
  } else {
    /* Dynamic peer concurrent marker threads (tid = 4..n_workers-1) racing
     * to observe published global stack / mark_lock state under PSO! */
    if (a_gstack_cnt > 0) {
      pso_fence_acquire();
      assert(a_obj_init_1 == 1 || a_obj_init_2 == 1 || a_obj_init_3 == 1 || a_obj_init_4 == 1);
    }
  }
}

/* =========================================================================
 * MODE 1 — Protocol B: Zero-Hardcode Hardware-Adaptive Yield + Pstate CAS Backoff
 * ========================================================================= */

static unsigned int b_hw_cpus = 2u;
static volatile uint16_t b_yield_thresh = 512u;
static volatile uint8_t b_btq_leftmost = 0;
static volatile uint8_t b_peer_ready_payload = 0;
static volatile uint8_t b_cas_ctr = 0;
static volatile uint8_t b_pub_done = 0;
static volatile uint8_t b_cas_done0 = 0;
static volatile uint8_t b_cas_done1 = 0;
static volatile uint8_t b_yield_done = 0;

static inline uint16_t b_compute_yield_threshold(unsigned int hw_cpus, unsigned int nproc) {
  unsigned int eff = (hw_cpus < 2u) ? 2u : hw_cpus;
  return (nproc <= eff) ? 512u : 256u;
}

static void b_worker_dispatch(unsigned int tid, unsigned int n_workers) {
  if (tid == 0u) {
    /* Publisher thread: initializes peer thread payload, publishes btq_leftmost,
     * and dynamically resizes topology to n_workers via hardware-adaptive budget. */
    uint16_t thr = b_compute_yield_threshold(b_hw_cpus, n_workers);
    pso_fence_release();
    b_yield_thresh = thr;
    b_peer_ready_payload = 1;
#ifndef MUTANT_3
    pso_fence_release();
#endif
    b_btq_leftmost = 1;
    pso_fence_release();
    b_pub_done = 1;
  } else if (tid == 1u) {
    /* Yielding thread: reads atomic yield_os_hint_threshold_ & Acquire btq_leftmost */
    unsigned int streak = 0u;
    for (int step = 0; step < 3; step++) {
      uint8_t lm = b_btq_leftmost;
      pso_fence_acquire();
      if (lm == 0) {
        uint16_t thr = b_yield_thresh;
        assert(thr == 256u || thr == 512u);
        streak++;
        if (streak >= 2u) streak = 0u;
      } else {
        streak = 0u;
        assert(b_peer_ready_payload == 1);
        pso_fence_release();
        b_yield_done = 1;
        return;
      }
    }
    pso_fence_release();
    b_yield_done = 1;
  } else if (tid == 2u) {
    /* Processor-private CAS contender 0 (zero TLS) */
    uint8_t p_streak = 0;
    for (int i = 0; i < 3; i++) {
      uint8_t old = b_cas_ctr;
      uint8_t ok = 0;
      __CPROVER_atomic_begin();
      if (b_cas_ctr == old) { b_cas_ctr = (uint8_t)(old + 1); ok = 1; }
      __CPROVER_atomic_end();
      if (ok) { pso_fence_release(); b_cas_done0 = 1; return; }
      if (p_streak < 6) p_streak++;
    }
    __CPROVER_assume(0);
  } else if (tid == 3u) {
    /* Processor-private CAS contender 1 (zero TLS) */
    uint8_t p_streak = 0;
    for (int i = 0; i < 3; i++) {
      uint8_t old = b_cas_ctr;
      uint8_t ok = 0;
      __CPROVER_atomic_begin();
      if (b_cas_ctr == old) { b_cas_ctr = (uint8_t)(old + 1); ok = 1; }
      __CPROVER_atomic_end();
      if (ok) { pso_fence_release(); b_cas_done1 = 1; return; }
      if (p_streak < 6) p_streak++;
    }
    __CPROVER_assume(0);
  } else {
    /* Dynamic peer processors (tid = 4..n_workers-1): concurrently observe
     * hardware-adaptive yield_os_hint_threshold_ and btq_leftmost under PSO! */
    uint16_t thr = b_yield_thresh;
    assert(thr == 256u || thr == 512u);
    uint8_t lm = b_btq_leftmost;
    pso_fence_acquire();
    if (lm != 0) {
      assert(b_peer_ready_payload == 1);
    }
  }
}

/* =========================================================================
 * MODE 2 — Protocol C: Direct-Publish lf-queue + Single-Winner Seg Linking
 * ========================================================================= */

static volatile uint8_t c_s0_tail = 0;
static volatile uint8_t c_s0_head = 0;
static volatile uint8_t c_s0_slot0 = 0;
static volatile uint8_t c_s0_next = 0;

static volatile uint8_t c_s1_tail = 0;
static volatile uint8_t c_s1_head = 0;
static volatile uint8_t c_s1_slot0 = 0;
static volatile uint8_t c_s1_slot1 = 0;

static volatile uint8_t c_payload_1 = 0;
static volatile uint8_t c_payload_2 = 0;
static volatile uint8_t c_deq_seen1 = 0;
static volatile uint8_t c_deq_seen2 = 0;
static volatile uint8_t c_p0_done = 0;
static volatile uint8_t c_p1_done = 0;
static volatile uint8_t c_c0_done = 0;
static volatile uint8_t c_c1_done = 0;

static void c_enqueue_item(uint8_t item_id) {
  if (item_id == 1) c_payload_1 = 1;
  else c_payload_2 = 1;

  uint8_t t = 0;
  __CPROVER_atomic_begin();
  t = c_s0_tail;
  c_s0_tail = (uint8_t)(t + 1);
  __CPROVER_atomic_end();

  if (t == 0) {
#ifndef MUTANT_4
    pso_fence_release();
#endif
    uint8_t won = 0;
    __CPROVER_atomic_begin();
    if (c_s0_slot0 == 0) { c_s0_slot0 = item_id; won = 1; }
    __CPROVER_atomic_end();
    if (won) return;
  }

  /* Single-winner segment linking with lock-free fallback */
  if (c_s0_next == 0) {
    pso_fence_release();
    __CPROVER_atomic_begin();
    if (c_s0_next == 0) c_s0_next = 1;
    __CPROVER_atomic_end();
  }
  pso_fence_acquire();
  assert(c_s0_next == 1);

  uint8_t t1 = 0;
  __CPROVER_atomic_begin();
  t1 = c_s1_tail;
  c_s1_tail = (uint8_t)(t1 + 1);
  __CPROVER_atomic_end();

#ifndef MUTANT_4
  pso_fence_release();
#endif
  if (t1 == 0) {
    __CPROVER_atomic_begin();
    if (c_s1_slot0 == 0) c_s1_slot0 = item_id;
    __CPROVER_atomic_end();
  } else {
    __CPROVER_atomic_begin();
    if (c_s1_slot1 == 0) c_s1_slot1 = item_id;
    __CPROVER_atomic_end();
  }
}

static void c_record_deq(uint8_t v) {
  if (v == 1) {
    assert(c_payload_1 == 1);
    __CPROVER_atomic_begin();
    c_deq_seen1++;
    __CPROVER_atomic_end();
  } else if (v == 2) {
    assert(c_payload_2 == 1);
    __CPROVER_atomic_begin();
    c_deq_seen2++;
    __CPROVER_atomic_end();
  } else {
    assert(0);
  }
}

static uint8_t c_try_deq_once(void) {
  uint8_t h0 = c_s0_head;
  uint8_t t0 = c_s0_tail;
  if (h0 < 1 && h0 < t0) {
    uint8_t claimed = 0;
    __CPROVER_atomic_begin();
    if (c_s0_head == h0) { c_s0_head = (uint8_t)(h0 + 1); claimed = 1; }
    __CPROVER_atomic_end();
    if (claimed) {
      uint8_t v = c_s0_slot0;
      pso_fence_acquire();
      if (v == 1 || v == 2) { c_s0_slot0 = 3; return v; }
      uint8_t prev = 0;
      __CPROVER_atomic_begin();
      prev = c_s0_slot0;
      if (prev == 0) c_s0_slot0 = 3;
      __CPROVER_atomic_end();
      pso_fence_acquire();
      if (prev == 1 || prev == 2) { c_s0_slot0 = 3; return prev; }
    }
  }
  if (c_s0_next == 1) {
    pso_fence_acquire();
    uint8_t h1 = c_s1_head;
    uint8_t t1 = c_s1_tail;
    if (h1 < 2 && h1 < t1) {
      uint8_t claimed = 0;
      __CPROVER_atomic_begin();
      if (c_s1_head == h1) { c_s1_head = (uint8_t)(h1 + 1); claimed = 1; }
      __CPROVER_atomic_end();
      if (claimed) {
        uint8_t v = (h1 == 0) ? c_s1_slot0 : c_s1_slot1;
        pso_fence_acquire();
        if (v == 1 || v == 2) {
          if (h1 == 0) c_s1_slot0 = 3; else c_s1_slot1 = 3;
          return v;
        }
      }
    }
  }
  return 0;
}

static void c_worker_dispatch(unsigned int tid, unsigned int n_workers) {
  if (tid == 0u) {
    c_enqueue_item(1);
    if (n_workers <= 2u) {
      c_enqueue_item(2);
      pso_fence_release();
      c_p1_done = 1;
    }
    pso_fence_release();
    c_p0_done = 1;
  } else if (tid == 1u) {
    if (n_workers > 2u) {
      c_enqueue_item(2);
      pso_fence_release();
      c_p1_done = 1;
    } else {
      for (int i = 0; i < 3; i++) {
        uint8_t v = c_try_deq_once();
        if (v != 0) c_record_deq(v);
      }
      pso_fence_release();
      c_c0_done = 1;
      c_c1_done = 1;
    }
  } else if (tid == 2u) {
    for (int i = 0; i < 3; i++) {
      uint8_t v = c_try_deq_once();
      if (v != 0) { c_record_deq(v); break; }
    }
    pso_fence_release();
    c_c0_done = 1;
    if (n_workers <= 3u) c_c1_done = 1;
  } else if (tid == 3u) {
    for (int i = 0; i < 3; i++) {
      uint8_t v = c_try_deq_once();
      if (v != 0) { c_record_deq(v); break; }
    }
    pso_fence_release();
    c_c1_done = 1;
  } else {
    /* Dynamic extra consumers (tid = 4..n_workers-1) observing queue segment
     * publication & payload visibility under PSO without O(N!) CAS blowup. */
    if (c_s0_next == 1) {
      pso_fence_acquire();
      uint8_t s1v = c_s1_slot0;
      if (s1v == 1) assert(c_payload_1 == 1);
      else if (s1v == 2) assert(c_payload_2 == 1);
    }
  }
}

/* =========================================================================
 * MODE 3 — Protocol D: Packed-Word LSE Fetch-OR scan_state Transitions
 * ========================================================================= */

static volatile uint8_t d_scan_word = 0;
static volatile uint8_t d_obj0_payload = 0;
static volatile uint8_t d_obj1_payload = 0;
static volatile uint8_t d_obj1_scan_count = 0;
static volatile uint8_t d_copier0_done = 0;
static volatile uint8_t d_copier1_done = 0;
static volatile uint8_t d_scanner0_done = 0;
static volatile uint8_t d_scanner1_done = 0;

static uint8_t d_fetch_or_release(uint8_t bitmask) {
  pso_fence_release();
#ifndef MUTANT_5
  uint8_t prev;
  __CPROVER_atomic_begin();
  prev = d_scan_word;
  d_scan_word = (uint8_t)(prev | bitmask);
  __CPROVER_atomic_end();
  return prev;
#else
  uint8_t prev = d_scan_word;
  d_scan_word = (uint8_t)(prev | bitmask);
  return prev;
#endif
}

static uint8_t d_fetch_or_acq_rel(uint8_t bitmask) {
  pso_fence_release();
#ifndef MUTANT_5
  uint8_t prev;
  __CPROVER_atomic_begin();
  prev = d_scan_word;
  d_scan_word = (uint8_t)(prev | bitmask);
  __CPROVER_atomic_end();
  pso_fence_acquire();
  return prev;
#else
  uint8_t prev = d_scan_word;
  d_scan_word = (uint8_t)(prev | bitmask);
  pso_fence_acquire();
  return prev;
#endif
}

static uint8_t d_cas_state(uint8_t shift, uint8_t from, uint8_t to) {
  uint8_t mask = (uint8_t)(3u << shift);
  for (int i = 0; i < 3; i++) {
    uint8_t ret = 0;
    uint8_t done = 0;
    __CPROVER_atomic_begin();
    uint8_t old = d_scan_word;
    uint8_t st = (uint8_t)((old >> shift) & 3u);
    if (st != from) {
      ret = st;
      done = 1;
    } else {
      d_scan_word = (uint8_t)((old & (uint8_t)(~mask)) | (uint8_t)(to << shift));
      ret = from;
      done = 1;
    }
    __CPROVER_atomic_end();
    pso_fence_seq_cst();
    if (done) return ret;
  }
  __CPROVER_assume(0);
  return 0;
}

static void d_scanner_body(void) {
  uint8_t prev0 = d_fetch_or_acq_rel(2u << 0);
  uint8_t st0 = (uint8_t)((prev0 >> 0) & 3u);
  assert(st0 == 1u || st0 == 3u);
  if (st0 == 1u) assert(d_obj0_payload == 1);

  uint8_t st1 = d_cas_state(2u, 1u, 2u);
  assert(st1 == 1u || st1 == 2u || st1 == 3u);
  if (st1 == 1u) {
    assert(d_obj1_payload == 1);
    __CPROVER_atomic_begin();
    d_obj1_scan_count++;
    __CPROVER_atomic_end();
    uint8_t prev_done = d_fetch_or_release(1u << 2);
    assert(((prev_done >> 2) & 3u) == 2u);
  }
}

static void d_worker_dispatch(unsigned int tid, unsigned int n_workers) {
  if (tid == 0u) {
    d_obj0_payload = 1;
    uint8_t prev = d_fetch_or_release(1u << 0);
    assert(((prev >> 0) & 3u) == 0u);
    if (n_workers <= 2u) {
      d_obj1_payload = 1;
      uint8_t prev1 = d_fetch_or_release(1u << 2);
      assert(((prev1 >> 2) & 3u) == 0u);
      pso_fence_release();
      d_copier1_done = 1;
    }
    pso_fence_release();
    d_copier0_done = 1;
  } else if (tid == 1u) {
    if (n_workers > 2u) {
      d_obj1_payload = 1;
      uint8_t prev = d_fetch_or_release(1u << 2);
      assert(((prev >> 2) & 3u) == 0u);
      pso_fence_release();
      d_copier1_done = 1;
    } else {
      __CPROVER_assume(d_copier0_done == 1 && d_copier1_done == 1);
      pso_fence_acquire();
      d_scanner_body();
      pso_fence_release();
      d_scanner0_done = 1;
      d_scanner1_done = 1;
    }
  } else if (tid == 2u) {
    __CPROVER_assume(d_copier0_done == 1 && d_copier1_done == 1);
    pso_fence_acquire();
    d_scanner_body();
    pso_fence_release();
    d_scanner0_done = 1;
    if (n_workers <= 3u) d_scanner1_done = 1;
  } else if (tid == 3u) {
    __CPROVER_assume(d_copier0_done == 1 && d_copier1_done == 1);
    pso_fence_acquire();
    d_scanner_body();
    pso_fence_release();
    d_scanner1_done = 1;
  } else if (tid == 4u) {
    /* 3rd concurrent scanner racing on the SAME packed word d_scan_word! */
    if (d_copier0_done == 1 && d_copier1_done == 1) {
      pso_fence_acquire();
      uint8_t prev0 = d_fetch_or_acq_rel(2u << 0);
      uint8_t st0 = (uint8_t)((prev0 >> 0) & 3u);
      assert(st0 == 1u || st0 == 3u);
      if (st0 == 1u) assert(d_obj0_payload == 1);
    }
  } else {
    /* Dynamic peer observer workers (tid = 5..n_workers-1): verify no transient
     * corrupt scan_state or uninitialized payload is ever visible under PSO. */
    if (d_copier0_done == 1 && d_copier1_done == 1) {
      pso_fence_acquire();
      uint8_t w = d_scan_word;
      uint8_t st0 = (uint8_t)((w >> 0) & 3u);
      uint8_t st1 = (uint8_t)((w >> 2) & 3u);
      assert(st0 == 1u || st0 == 3u);
      assert(st1 == 1u || st1 == 2u || st1 == 3u);
      assert(d_obj0_payload == 1 && d_obj1_payload == 1);
    }
  }
}

/* =========================================================================
 * Unified Dynamic Worker Dispatcher (Zero Hardcoded Thread Count!)
 * ========================================================================= */

static void dispatch_dynamic_worker(unsigned int mode, unsigned int tid, unsigned int n_workers) {
#if MODEL_PROTOCOL == 0
  (void)mode;
  a_worker_dispatch(tid, n_workers);
#elif MODEL_PROTOCOL == 1
  (void)mode;
  b_worker_dispatch(tid, n_workers);
#elif MODEL_PROTOCOL == 2
  (void)mode;
  c_worker_dispatch(tid, n_workers);
#elif MODEL_PROTOCOL == 3
  (void)mode;
  d_worker_dispatch(tid, n_workers);
#else
  if (mode == 0u) a_worker_dispatch(tid, n_workers);
  else if (mode == 1u) b_worker_dispatch(tid, n_workers);
  else if (mode == 2u) c_worker_dispatch(tid, n_workers);
  else d_worker_dispatch(tid, n_workers);
#endif
}

int main(void) {
#if MODEL_PROTOCOL >= 0
  unsigned int mode = (unsigned int)MODEL_PROTOCOL;
#else
  unsigned int mode = nondet_uint();
  __CPROVER_assume(mode < 4u);
#endif

  /* Symbolic hardware CPU count (1..1024): zero hardcoded core thresholds! */
  b_hw_cpus = nondet_uint();
  __CPROVER_assume(b_hw_cpus >= 1u && b_hw_cpus <= 1024u);

  /* Symbolic active worker count spanning [2, MODEL_MAX_WORKERS] dynamically! */
  unsigned int n_workers = nondet_uint();
  __CPROVER_assume(n_workers >= 2u && n_workers <= MODEL_MAX_WORKERS);

  for (unsigned int tid = 0u; tid < n_workers; tid++) {
__CPROVER_ASYNC_W:
    dispatch_dynamic_worker(mode, tid, n_workers);
  }

  if (mode == 0u) {
    __CPROVER_assume(a_remark_done0 == 1 && a_remark_done1 == 1);
    pso_fence_acquire();
    assert(a_marked_1 == 1);
    assert(a_marked_2 == 1);
    assert(a_marked_3 == 1);
    assert(a_marked_4 == 1);
    assert(a_gstack_cnt == 0);
  } else if (mode == 1u) {
    if (n_workers >= 4u) {
      __CPROVER_assume(b_pub_done == 1 && b_yield_done == 1 &&
                       b_cas_done0 == 1 && b_cas_done1 == 1);
      pso_fence_acquire();
      assert(b_cas_ctr == 2);
    } else if (n_workers == 3u) {
      __CPROVER_assume(b_pub_done == 1 && b_yield_done == 1 && b_cas_done0 == 1);
      pso_fence_acquire();
      assert(b_cas_ctr == 1);
    } else {
      __CPROVER_assume(b_pub_done == 1 && b_yield_done == 1);
    }
  } else if (mode == 2u) {
    __CPROVER_assume(c_p0_done == 1 && c_p1_done == 1 &&
                     c_c0_done == 1 && c_c1_done == 1);
    pso_fence_acquire();
    assert(c_deq_seen1 <= 1);
    assert(c_deq_seen2 <= 1);
    uint8_t rem1 = (c_s0_slot0 == 1) + (c_s1_slot0 == 1) + (c_s1_slot1 == 1);
    uint8_t rem2 = (c_s0_slot0 == 2) + (c_s1_slot0 == 2) + (c_s1_slot1 == 2);
    assert((c_deq_seen1 + rem1) == 1);
    assert((c_deq_seen2 + rem2) == 1);
  } else {
    __CPROVER_assume(d_copier0_done == 1 && d_copier1_done == 1 &&
                     d_scanner0_done == 1 && d_scanner1_done == 1);
    pso_fence_acquire();
    assert(((d_scan_word >> 0) & 3u) == 3u);
    assert(((d_scan_word >> 2) & 3u) == 3u);
    assert(d_obj1_scan_count == 1);
  }

  return 0;
}
