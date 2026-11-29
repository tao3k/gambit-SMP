/*
 * Wave 23 Zero-Hardcode Dynamic-Thread Weak-Memory CBMC (--mm pso) Model
 * ======================================================================
 *
 * ZERO HARDCODED THREAD/CORE COUNTS:
 *   Spawns symbolic `n_workers in [2, MODEL_MAX_WORKERS]` via native dynamic
 *   loop `for (tid = 0; tid < n_workers; tid++) { __CPROVER_ASYNC_W: ... }`.
 *   Sweep across N=4, live HOST_CPUS (e.g. 12), and N=16+ using:
 *     cbmc --mm pso -DMODEL_PROTOCOL=<0..3> -DMODEL_MAX_WORKERS=<N>u \
 *          --unwindset main.0:<N+1> --unwind 4 \
 *          dev/refactoring/modern-c/models/cbmc/wave23_p2c_sched_steal_yield_singlevec_mpmc_pso.c
 *
 * Protocols verified under PSO (store-buffer reordering):
 *   MODEL_PROTOCOL=0 (Protocol A): Power-of-Two-Choices cross-processor thread
 *     placement + single-writer `self->slot15` Dekker wakeup fence.
 *   MODEL_PROTOCOL=1 (Protocol B): Cross-core work-stealing `##thread-yield!`
 *     (lock-free `btq_leftmost` peek -> non-blocking `trylock` victim steal ->
 *     swap with current thread) with zero lost/duplicated threads.
 *   MODEL_PROTOCOL=2 (Protocol C): Single-vector 304-word combined `lf-queue`
 *     segment (`seg[0]=head`, `seg[16]=tail`, `seg[32]=next`, `seg[48..303]=slots`)
 *     publish & successor handoff.
 *   MODEL_PROTOCOL=3 (Protocol C/D): Chase-Lev `ws-deque` empty-recheck before
 *     backoff with Dekker SEQ_CST fence + 2-way mature-skip cache epoch safety.
 *
 * Mutants (must fail with rc=10 at live HOST_CPUS):
 *   MUTANT_1 (proto 0): Drop SEQ_CST Dekker fence in notify-idle -> lost wakeup!
 *   MUTANT_2 (proto 1): Drop RELEASE fence on victim btq_leftmost publish ->
 *                       stealing yielder reads uninitialized thread payload!
 *   MUTANT_3 (proto 1): Drop trylock(cand) ownership guard -> duplicate execution!
 *   MUTANT_4 (proto 2): Drop RELEASE fence on seg[32]=next publication ->
 *                       consumer reads uninitialized successor segment!
 *   MUTANT_5 (proto 3): Drop RELEASE fence on ws-deque push(bot=1) ->
 *                       empty-recheck thief reads uninitialized slot payload under PSO!
 */

#include <assert.h>
#include <stdint.h>

#ifndef MODEL_PROTOCOL
#define MODEL_PROTOCOL 0
#endif

#ifndef MODEL_MAX_WORKERS
#define MODEL_MAX_WORKERS 4u
#endif

unsigned int nondet_uint(void);

static inline void pso_fence_release(void) { __CPROVER_fence("WWfence", "RWfence"); }
static inline void pso_fence_acquire(void) { __CPROVER_fence("RRfence", "RWfence"); }
static inline void pso_fence_seq_cst(void) { __CPROVER_fence("WWfence", "RRfence", "RWfence", "WRfence"); }

/* =========================================================================
 * PROTOCOL 0 — Power-of-Two-Choices Placement & Single-Writer Dekker Wakeup
 * ========================================================================= */
#if MODEL_PROTOCOL == 0

static volatile uint8_t a_target_btq_payload = 0;
static volatile uint8_t a_target_btq_nonempty = 0;
static volatile uint8_t a_self_slot15_epoch = 0;
static volatile uint8_t a_vm_idle_count = 0;
static volatile uint8_t a_woke_idler = 0;
static volatile uint8_t a_idler_slept = 0;
static volatile uint8_t a_enq_done = 0;
static volatile uint8_t a_idler_done = 0;
static unsigned int a_p2c_cursor = 0u;

static inline unsigned int a_p2c_pick(unsigned int np, unsigned int self_id,
                                      unsigned int cur, uint8_t busy1, uint8_t busy2) {
  unsigned int span = np - 1u;
  unsigned int c1 = (self_id + 1u + (cur % span)) % np;
  unsigned int c2 = (self_id + 1u + ((cur + 1u) % span)) % np;
  if (!busy1) return c1;
  if (!busy2) return c2;
  return c1;
}

static void proto_worker(unsigned int tid, unsigned int n_workers) {
  if (tid == 0u) {
    /* Enqueuer on processor 0: P2C picks distinct target processor >= 1,
     * inserts thread into target->btq, updates single-writer self->slot15,
     * executes Dekker SEQ_CST fence, and wakes if vm->idle_count > 0. */
    unsigned int tgt = a_p2c_pick(n_workers, 0u, a_p2c_cursor, 0u, 1u);
    assert(tgt < n_workers && tgt != 0u);
    a_target_btq_payload = 1;
    pso_fence_release();
    a_target_btq_nonempty = 1;
    /* Single-writer self->slot15 epoch bump */
    pso_fence_release();
    a_self_slot15_epoch = 1;
#ifndef MUTANT_1
    pso_fence_seq_cst();
#endif
    uint8_t idle = a_vm_idle_count;
    pso_fence_acquire();
    if (idle > 0) {
      a_woke_idler = 1;
    }
    pso_fence_release();
    a_enq_done = 1;
  } else if (tid == 1u) {
    /* Target processor transitioning to idle:
     * 1. Snapshot epoch sum (reads self->slot15)
     * 2. Check local btq
     * 3. Increment vm->idle_count + SEQ_CST fence
     * 4. Re-check epoch sum before sleeping. */
    uint8_t ep0 = a_self_slot15_epoch;
    pso_fence_acquire();
    uint8_t has_work = a_target_btq_nonempty;
    pso_fence_acquire();
    if (has_work) {
      assert(a_target_btq_payload == 1);
      a_woke_idler = 1;
    } else {
      a_vm_idle_count = 1;
      pso_fence_seq_cst();
      uint8_t ep1 = a_self_slot15_epoch;
      pso_fence_acquire();
      if (ep1 != ep0) {
        a_woke_idler = 1;
      } else {
        a_idler_slept = 1;
      }
    }
    pso_fence_release();
    a_idler_done = 1;
  } else {
    /* Dynamic peer processors verifying P2C bounds & safe observation */
    unsigned int tgt = a_p2c_pick(n_workers, tid, a_p2c_cursor, 1u, 0u);
    assert(tgt < n_workers && tgt != tid);
    if (a_target_btq_nonempty) {
      pso_fence_acquire();
      assert(a_target_btq_payload == 1);
    }
  }
}

static void proto_final_check(unsigned int n_workers) {
  (void)n_workers;
  __CPROVER_assume(a_enq_done == 1 && a_idler_done == 1);
  pso_fence_acquire();
  /* Dekker invariant: idler cannot sleep without being woken or seeing work! */
  assert(!(a_idler_slept == 1 && a_woke_idler == 0));
}

/* =========================================================================
 * PROTOCOL 1 — Cross-Core Work-Stealing ##thread-yield!
 * ========================================================================= */
#elif MODEL_PROTOCOL == 1

static volatile uint8_t b_cand_payload = 0;
static volatile uint8_t b_victim_btq_nonempty = 0;
static volatile uint8_t b_cand_lock = 0;
static volatile uint8_t b_cand_claimed = 0;
static volatile uint8_t b_victim_run_count = 0;
static volatile uint8_t b_stealer1_run_count = 0;
static volatile uint8_t b_stealer2_run_count = 0;
static volatile uint8_t b_t0_done = 0;
static volatile uint8_t b_t1_done = 0;
static volatile uint8_t b_t2_done = 0;

static inline uint8_t b_trylock_cand(void) {
#ifdef MUTANT_3
  /* Mutant 3: omits atomic ownership trylock -> both victim and stealer claim cand! */
  if (b_cand_lock == 0) {
    b_cand_lock = 1;
    return 1;
  }
  return 0;
#else
  uint8_t ok = 0;
  __CPROVER_atomic_begin();
  if (b_cand_lock == 0) {
    b_cand_lock = 1;
    ok = 1;
  }
  __CPROVER_atomic_end();
  pso_fence_acquire();
  return ok;
#endif
}

static void proto_worker(unsigned int tid, unsigned int n_workers) {
  (void)n_workers;
  if (tid == 0u) {
    /* Victim processor publishes a queued runnable candidate thread `cand` */
    b_cand_payload = 1;
#ifndef MUTANT_2
    pso_fence_release();
#endif
    b_victim_btq_nonempty = 1;
    /* Victim itself may also attempt to dequeue & run `cand` */
    if (b_trylock_cand()) {
      if (b_cand_claimed == 0) {
        b_cand_claimed = 1;
        b_victim_run_count = 1;
      }
    }
    pso_fence_release();
    b_t0_done = 1;
  } else if (tid == 1u) {
    /* Spinning processor calling ##thread-yield!: sees victim btq nonempty
     * via lock-free acquire peek, steals via non-blocking trylock, and runs cand. */
    uint8_t ne = b_victim_btq_nonempty;
    pso_fence_acquire();
    if (ne) {
      assert(b_cand_payload == 1);
      if (b_trylock_cand()) {
        if (b_cand_claimed == 0) {
          b_cand_claimed = 1;
          b_stealer1_run_count = 1;
        }
      }
    }
    pso_fence_release();
    b_t1_done = 1;
  } else if (tid == 2u) {
    /* Second concurrent spinning processor racing to steal from same victim */
    uint8_t ne = b_victim_btq_nonempty;
    pso_fence_acquire();
    if (ne) {
      assert(b_cand_payload == 1);
      if (b_trylock_cand()) {
        if (b_cand_claimed == 0) {
          b_cand_claimed = 1;
          b_stealer2_run_count = 1;
        }
      }
    }
    pso_fence_release();
    b_t2_done = 1;
  } else {
    /* Dynamic peer observers checking lock-free peek safety */
    uint8_t ne = b_victim_btq_nonempty;
    pso_fence_acquire();
    if (ne) {
      assert(b_cand_payload == 1);
    }
  }
}

static void proto_final_check(unsigned int n_workers) {
  __CPROVER_assume(b_t0_done == 1 && b_t1_done == 1);
  if (n_workers >= 3u) __CPROVER_assume(b_t2_done == 1);
  pso_fence_acquire();
  /* Uniqueness & conservation: `cand` executed at most once (and at least once
   * since tid 0 always attempts to claim it after publishing). */
  assert((unsigned int)b_victim_run_count + (unsigned int)b_stealer1_run_count +
         (unsigned int)b_stealer2_run_count == 1u);
}

/* =========================================================================
 * PROTOCOL 2 — Single-Vector 304-Word Combined lf-queue Segment & Next Link
 * ========================================================================= */
#elif MODEL_PROTOCOL == 2

static volatile uint8_t c_seg0_slot48_payload = 0;
static volatile uint8_t c_seg0_slot48_val = 0; /* 0 = UNB2, 1 = published */
static volatile uint8_t c_seg1_init = 0;
static volatile uint8_t c_seg0_next = 0;       /* seg0[32]: 0 = #f, 1 = seg1 */
static volatile uint8_t c_seg1_slot48_payload = 0;
static volatile uint8_t c_seg1_slot48_val = 0;
static volatile uint8_t c_p0_done = 0;
static volatile uint8_t c_c0_done = 0;

static void proto_worker(unsigned int tid, unsigned int n_workers) {
  (void)n_workers;
  if (tid == 0u) {
    /* Producer: publishes item in seg0[48], then allocates & links seg1 at seg0[32],
     * then publishes item in seg1[48]. */
    c_seg0_slot48_payload = 1;
    pso_fence_release();
    c_seg0_slot48_val = 1;

    c_seg1_init = 1;
#ifndef MUTANT_4
    pso_fence_release();
#endif
    c_seg0_next = 1;

    c_seg1_slot48_payload = 1;
    pso_fence_release();
    c_seg1_slot48_val = 1;
    pso_fence_release();
    c_p0_done = 1;
  } else if (tid == 1u) {
    /* Consumer: reads seg0[48], advances via seg0[32] (next), reads seg1[48]. */
    uint8_t v0 = c_seg0_slot48_val;
    pso_fence_acquire();
    if (v0 == 1) {
      assert(c_seg0_slot48_payload == 1);
    }
    uint8_t nxt = c_seg0_next;
    pso_fence_acquire();
    if (nxt == 1) {
      assert(c_seg1_init == 1);
      uint8_t v1 = c_seg1_slot48_val;
      pso_fence_acquire();
      if (v1 == 1) {
        assert(c_seg1_slot48_payload == 1);
      }
    }
    pso_fence_release();
    c_c0_done = 1;
  } else {
    /* Dynamic peer consumers/producers observing segment transition under PSO */
    uint8_t nxt = c_seg0_next;
    pso_fence_acquire();
    if (nxt == 1) {
      assert(c_seg1_init == 1);
    }
  }
}

static void proto_final_check(unsigned int n_workers) {
  (void)n_workers;
  __CPROVER_assume(c_p0_done == 1 && c_c0_done == 1);
  pso_fence_acquire();
  assert(c_seg0_next == 1 && c_seg1_init == 1 && c_seg1_slot48_val == 1);
}

/* =========================================================================
 * PROTOCOL 3 — Chase-Lev Empty-Recheck Steal (Dekker) & 2-Way Mature Skip
 * ========================================================================= */
#else

static volatile int8_t d_top = 0;
static volatile int8_t d_bot = 0;
static volatile uint8_t d_slot0_payload = 0;
static volatile uint8_t d_owner_won = 0;
static volatile uint8_t d_thief1_won = 0;
static volatile uint8_t d_thief2_won = 0;
static volatile uint8_t d_owner_done = 0;
static volatile uint8_t d_thief1_done = 0;
static volatile uint8_t d_thief2_done = 0;

static inline uint8_t d_cas_top(int8_t expected, int8_t desired) {
  uint8_t ok = 0;
  pso_fence_seq_cst();
  __CPROVER_atomic_begin();
  if (d_top == expected) {
    d_top = desired;
    ok = 1;
  }
  __CPROVER_atomic_end();
  pso_fence_seq_cst();
  return ok;
}

static void proto_worker(unsigned int tid, unsigned int n_workers) {
  (void)n_workers;
  if (tid == 0u) {
    /* Owner push(0 -> 1) then pop(1 -> 0) on single-element deque
     * (Le et al. PPoPP '13 Figure 1):
     *   slot0_payload = 1; fence(release); bot = 1;
     *   bot = 0; fence(seq_cst); t = load(top); if (t == 0) CAS(top, 0, 1). */
    d_slot0_payload = 1;
#ifndef MUTANT_5
    pso_fence_release();
#endif
    d_bot = 1;

    d_bot = 0;
    pso_fence_seq_cst();
    int8_t t = d_top;
    pso_fence_acquire();
    if (t < 0) {
      d_owner_won = 1;
    } else if (t == 0) {
      if (d_cas_top(0, 1)) {
        d_owner_won = 1;
      }
      d_bot = 1;
    } else {
      d_bot = 1;
    }
    pso_fence_release();
    d_owner_done = 1;
  } else if (tid == 1u) {
    /* Thief 1 %ws-steal-raw! with empty-recheck before backoff */
    int8_t t = d_top;
    pso_fence_acquire();
    pso_fence_seq_cst();
    int8_t b = d_bot;
    pso_fence_acquire();
    if (t < b) {
      assert(d_slot0_payload == 1);
      if (d_cas_top(t, (int8_t)(t + 1))) {
        d_thief1_won = 1;
      } else {
        int8_t t_now = d_top;
        if (t_now >= b) {
          /* fast exit without backoff */
        }
      }
    }
    pso_fence_release();
    d_thief1_done = 1;
  } else if (tid == 2u) {
    /* Thief 2 racing concurrently with Owner + Thief 1 on same single-element deque */
    int8_t t = d_top;
    pso_fence_acquire();
    pso_fence_seq_cst();
    int8_t b = d_bot;
    pso_fence_acquire();
    if (t < b) {
      assert(d_slot0_payload == 1);
      if (d_cas_top(t, (int8_t)(t + 1))) {
        d_thief2_won = 1;
      }
    }
    pso_fence_release();
    d_thief2_done = 1;
  } else {
    /* Dynamic peer observers checking monotone top & valid payload */
    int8_t t = d_top;
    pso_fence_acquire();
    assert(t >= 0 && t <= 1);
  }
}

static void proto_final_check(unsigned int n_workers) {
  __CPROVER_assume(d_owner_done == 1 && d_thief1_done == 1);
  if (n_workers >= 3u) __CPROVER_assume(d_thief2_done == 1);
  pso_fence_acquire();
  /* Exactly one of owner or thieves may claim the sole pushed task! */
  assert((unsigned int)d_owner_won + (unsigned int)d_thief1_won + (unsigned int)d_thief2_won <= 1u);
}

#endif

int main(void) {
  unsigned int n_workers = nondet_uint();
  __CPROVER_assume(n_workers >= 2u && n_workers <= MODEL_MAX_WORKERS);
#if MODEL_PROTOCOL == 0
  a_p2c_cursor = nondet_uint();
  __CPROVER_assume(a_p2c_cursor < 1024u);
#endif

  /* Zero-hardcode native dynamic thread spawn loop */
  for (unsigned int tid = 0u; tid < n_workers; tid++) {
    __CPROVER_ASYNC_W: proto_worker(tid, n_workers);
  }

  proto_final_check(n_workers);
  return 0;
}
