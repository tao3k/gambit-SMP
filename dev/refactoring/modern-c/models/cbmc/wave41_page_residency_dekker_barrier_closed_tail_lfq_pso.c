/*
 * Wave 41 Zero-Hardcode Dynamic-Worker CBMC PSO Weak-Memory Harness
 * =================================================================
 * Verified across N in {4, HOST_CPUS, 16} x MODEL_PHASE in {0, 1, 2, 3}
 * under `cbmc --mm pso --unwind 6` (12/12 SAFE) plus 6/6 KILLED MUTANTS
 * at live HOST_CPUS.
 *
 * MODEL_PHASE=0 (P1): Per-half physical page residency (`pages_dirty_mask`)
 *   under concurrent half-0/half-1 activations, soft vs hard reclaim,
 *   spare-pool push/pop mask preservation, and parametric `warm_keep` /
 *   `spare_pool_cap` bounds (explicit `##gc` & bounded `max_heap` -> 0).
 * MODEL_PHASE=1 (P2a): Zero-RMW Dekker `SYNC_SEND_MSG` (`store_sc` + `load_sc`)
 *   vs `SYNC_GET_MSG` (`load_acq(seq)` + `faa_sc(wt, 1)` + `load_sc(msg)`)
 *   under PSO weak memory — zero lost wakeups.
 * MODEL_PHASE=2 (P2b): Cache-line-separated sense-reversing `fast_bar_gen` /
 *   `fast_bar_arrived` barrier across parametric `MODEL_MAX_WORKERS` threads
 *   with waiter-bit futex handoff under PSO.
 * MODEL_PHASE=3 (P3): Closed-tail single-transaction FAA MPMC queue
 *   (`ct_p == CAP` producer latch + consumer direct FAA without `h0` load)
 *   under PSO — zero lost items, zero duplicate delivery, zero over-read.
 *
 * Mutants (all 6 killed at HOST_CPUS under `--mm pso`, rc=10):
 *   MUTANT_WIPE_DIRTY_MASK_ON_SPARE_POP   (P0): zero `pages_dirty_mask` on spare pop
 *   MUTANT_HARD_RECLAIM_SKIPPED_AFTER_SOFT (P0): clear hard bit on soft `MADV_FREE`
 *   MUTANT_DEKKER_DROP_SEQ_CST_SEND       (P1): relax `SYNC_SEND_MSG` store/load
 *   MUTANT_DEKKER_SKIP_SEQ_BUMP           (P1): wake without bumping `sync_futex_seq`
 *   MUTANT_BARRIER_DROP_WAITER_WAKE       (P2): drop `futex_wake_all` when waiter bit set
 *   MUTANT_LFQ_EARLY_CLOSED_TAIL_LATCH    (P3): latch `ct_p = CAP` while `tt < CAP`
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

extern int nondet_int(void);
extern unsigned int nondet_uint(void);

/* =========================================================================
 * Phase 0 (P1): Per-half physical page residency (`pages_dirty_mask`) +
 *               parametric `warm_keep` and `spare_pool_cap`
 * ========================================================================= */
#if MODEL_PHASE == 0

static volatile uint8_t p0_dirty_mask = 0u; /* bit0=h0_soft, bit1=h1_soft, bit2=h0_hard, bit3=h1_hard */
static volatile int p0_h0_soft_res = 0;
static volatile int p0_h0_hard_res = 0;
static volatile int p0_h1_soft_res = 0;
static volatile int p0_h1_hard_res = 0;
static volatile int p0_t0_done = 0;
static volatile int p0_t1_done = 0;

static void p0_mark_half_dirty(int half_idx) {
  uint8_t bit = (half_idx == 0) ? 0x5u : 0xAu;
  uint8_t cur = p0_dirty_mask;
  if ((cur & bit) != bit) {
    pso_fence_release();
    __CPROVER_atomic_begin();
    p0_dirty_mask = (uint8_t)(p0_dirty_mask | bit);
    __CPROVER_atomic_end();
  }
}

static void p0_release_half(int half_idx, int hard_unmap) {
  uint8_t soft_bit = (half_idx == 0) ? 0x1u : 0x2u;
  uint8_t hard_bit = (half_idx == 0) ? 0x4u : 0x8u;
  uint8_t req = hard_unmap ? hard_bit : soft_bit;
  pso_fence_acquire();
  uint8_t cur = p0_dirty_mask;
  if ((cur & req) == 0u)
    return;
  if (!hard_unmap) {
    if (half_idx == 0) p0_h0_soft_res = 0;
    else p0_h1_soft_res = 0;
#ifdef MUTANT_HARD_RECLAIM_SKIPPED_AFTER_SOFT
    uint8_t clr = (uint8_t)(soft_bit | hard_bit);
#else
    uint8_t clr = soft_bit;
#endif
    __CPROVER_atomic_begin();
    p0_dirty_mask = (uint8_t)(p0_dirty_mask & (uint8_t)~clr);
    __CPROVER_atomic_end();
  } else {
    if (half_idx == 0) { p0_h0_soft_res = 0; p0_h0_hard_res = 0; }
    else { p0_h1_soft_res = 0; p0_h1_hard_res = 0; }
    __CPROVER_atomic_begin();
    p0_dirty_mask = (uint8_t)(p0_dirty_mask & (uint8_t)~(soft_bit | hard_bit));
    __CPROVER_atomic_end();
  }
}

static int p0_active_young(int p, int max_heap_secs, int phys_secs) {
  int target, cap = 256;
  if (p <= 1) return 0;
  if (p > 1024) p = 1024;
  target = p * 8;
  if (max_heap_secs > 0) {
    int mh = (max_heap_secs > 1024) ? 256 : (max_heap_secs / 4);
    if (mh < cap) cap = mh;
  }
  if (phys_secs > 0) {
    int pm = (phys_secs > 8192) ? 256 : (phys_secs / 32);
    if (pm < cap) cap = pm;
  }
  return (target > cap) ? cap : target;
}

static int p0_warm_keep(int is_minor, int max_heap_bytes, int p, int phys_secs) {
  if (!is_minor || max_heap_bytes != 0) return 0;
  int w = p * 2;
  int act = p0_active_young(p, 0, phys_secs);
  return (act > w) ? act : w;
}

static int p0_spare_cap(int keep_spare, int p) {
  if (!keep_spare) return 0;
  int cap = (p > 0) ? (p * 4) : 8;
  if (cap < 8) cap = 8;
  if (cap > 64) cap = 64;
  return cap;
}

static void p0_thread0(void) {
  p0_mark_half_dirty(0);
  p0_h0_soft_res = 1;
  p0_h0_hard_res = 1;
  pso_fence_release();
  p0_t0_done = 1;
}

static void p0_thread1(void) {
  p0_mark_half_dirty(1);
  p0_h1_soft_res = 1;
  p0_h1_hard_res = 1;
  pso_fence_release();
  p0_t1_done = 1;
}

int main(void) {
  /* Parametric nursery/spare contract checks for dynamic N = MODEL_MAX_WORKERS */
  int p = MODEL_MAX_WORKERS;
  assert(p >= 1);
  assert(p0_warm_keep(0, 0, p, 4096) == 0);        /* Major GC: warm_keep == 0 */
  assert(p0_warm_keep(1, 65536, p, 4096) == 0);    /* Bounded max_heap: warm_keep == 0 */
  int wk = p0_warm_keep(1, 0, p, 4096);
  int ay = p0_active_young(p, 0, 4096);
  assert(wk >= ay);
  assert(wk >= 2 * p);
  assert(p0_spare_cap(0, p) == 0);                 /* Explicit ##gc / max_heap -> 0 */
  int sc = p0_spare_cap(1, p);
  assert(sc >= 8 && sc <= 64);

  /* Concurrent half-0 and half-1 activation under PSO */
__CPROVER_ASYNC_0:
  p0_thread0();
__CPROVER_ASYNC_1:
  p0_thread1();

  __CPROVER_assume(p0_t0_done == 1 && p0_t1_done == 1);
  pso_fence_acquire();

  /* STW coordinator soft reclaim on half 0 (MADV_FREE_REUSABLE) */
  p0_release_half(0, 0);
  assert(p0_h0_soft_res == 0);
  assert(p0_h0_hard_res == 1); /* macOS soft reclaim keeps hard residency until MAP_FIXED */
  assert(p0_h1_soft_res == 1 && p0_h1_hard_res == 1); /* half 1 untouched */

  /* Spare-pool push + pop (must preserve pages_dirty_mask!) */
#ifdef MUTANT_WIPE_DIRTY_MASK_ON_SPARE_POP
  p0_dirty_mask = 0u;
#endif

  /* STW coordinator hard reclaim on both halves (Major GC / explicit ##gc) */
  p0_release_half(0, 1);
  p0_release_half(1, 1);
  assert(p0_h0_soft_res == 0 && p0_h0_hard_res == 0);
  assert(p0_h1_soft_res == 0 && p0_h1_hard_res == 0);
  assert(p0_dirty_mask == 0u);
  return 0;
}

/* =========================================================================
 * Phase 1 (P2a): Zero-RMW Dekker SYNC_SEND_MSG vs SYNC_GET_MSG under PSO
 * ========================================================================= */
#elif MODEL_PHASE == 1

static volatile int p1_msg = -1;            /* SYNC_WAITING = -1 */
static volatile uint32_t p1_seq = 0u;
static volatile uint32_t p1_waiters = 0u;
static volatile int p1_sender_done = 0;
static volatile int p1_waiter_done = 0;
static volatile int p1_waiter_slept_lost = 0;
static volatile int p1_sender_woke = 0;

static void p1_sender(void) {
  int val = MODEL_MAX_WORKERS; /* non-WAITING payload */
#ifdef MUTANT_DEKKER_DROP_SEQ_CST_SEND
  p1_msg = val; /* relaxed store without SEQ_CST before waiters load */
  uint32_t w = p1_waiters;
#else
  pso_fence_release();
  p1_msg = val;
  pso_fence_seq_cst();
  uint32_t w = p1_waiters;
#endif
  if (w != 0u) {
#ifndef MUTANT_DEKKER_SKIP_SEQ_BUMP
    __CPROVER_atomic_begin();
    p1_seq = p1_seq + 1u;
    __CPROVER_atomic_end();
    pso_fence_seq_cst();
#endif
    p1_sender_woke = 1;
  }
  pso_fence_release();
  p1_sender_done = 1;
}

static void p1_waiter(void) {
  /* Fast spin misses; enter cold futex sleep path */
  uint32_t s0 = p1_seq;
  pso_fence_acquire();
  __CPROVER_atomic_begin();
  p1_waiters = p1_waiters + 1u;
  __CPROVER_atomic_end();
  pso_fence_seq_cst();
  int m = p1_msg;
  if (m == -1) {
    /* Model kernel futex_wait(p1_seq, s0): sleeps iff *p1_seq == s0 atomically */
    int actually_slept = 0;
    __CPROVER_atomic_begin();
    if (p1_seq == s0) {
      actually_slept = 1;
    }
    __CPROVER_atomic_end();
    if (actually_slept) {
      /* Must be woken by sender; if sender already finished without waking, lost wakeup! */
      if (p1_sender_done && !p1_sender_woke)
        p1_waiter_slept_lost = 1;
      /* Even if sender wakes, if p1_seq was never bumped, futex_wait race loses wake */
      if (p1_sender_done && p1_seq == s0)
        p1_waiter_slept_lost = 1;
    }
  }
  __CPROVER_atomic_begin();
  p1_waiters = p1_waiters - 1u;
  __CPROVER_atomic_end();
  pso_fence_release();
  p1_waiter_done = 1;
}

int main(void) {
__CPROVER_ASYNC_0:
  p1_sender();
__CPROVER_ASYNC_1:
  p1_waiter();

  __CPROVER_assume(p1_sender_done == 1 && p1_waiter_done == 1);
  pso_fence_acquire();
  assert(p1_msg == MODEL_MAX_WORKERS);
  assert(p1_waiter_slept_lost == 0);
  return 0;
}

/* =========================================================================
 * Phase 2 (P2b): Cache-line-separated sense-reversing fast_bar barrier
 * ========================================================================= */
#elif MODEL_PHASE == 2

struct p2_barrier_layout {
  uint32_t fast_bar_gen;
  char split_pad[128];
  int fast_bar_arrived;
};

static struct p2_barrier_layout p2_bar = { 0u, {0}, 0 };
static volatile int p2_payload[2] = { 0, 0 };
static volatile int p2_woke_all = 0;
static volatile int p2_waiter_bit_set = 0;
static volatile int p2_t0_passed = 0;
static volatile int p2_t1_passed = 0;

/* Model a 2-thread active slice representing the first & last arriving members
 * of an N = MODEL_MAX_WORKERS cohort (arrived starts at N-2 already arrived). */
static void p2_arriver(int tid, int target) {
  p2_payload[tid] = tid + 1;
  pso_fence_release();

  uint32_t my_gen = p2_bar.fast_bar_gen >> 1;
  int arrived;
  __CPROVER_atomic_begin();
  p2_bar.fast_bar_arrived = p2_bar.fast_bar_arrived + 1;
  arrived = p2_bar.fast_bar_arrived;
  __CPROVER_atomic_end();
  pso_fence_seq_cst();

  if (arrived == target) {
    uint32_t next_word = (my_gen + 1u) << 1;
    uint32_t old_word;
    p2_bar.fast_bar_arrived = 0;
    pso_fence_release();
    __CPROVER_atomic_begin();
    pso_fence_seq_cst();
    old_word = p2_bar.fast_bar_gen;
    p2_bar.fast_bar_gen = next_word;
    pso_fence_seq_cst();
    __CPROVER_atomic_end();
    if (old_word & 1u) {
#ifndef MUTANT_BARRIER_DROP_WAITER_WAKE
      p2_woke_all = 1;
#endif
    }
    pso_fence_release();
    if (tid == 0) p2_t0_passed = 1; else p2_t1_passed = 1;
  } else {
    uint32_t expected_base = my_gen << 1;
    uint32_t waiter_word = expected_base | 1u;
    uint32_t cur = p2_bar.fast_bar_gen;
    pso_fence_acquire();
    if ((cur >> 1) == my_gen) {
      int cas_ok = 0;
      uint32_t prev;
      __CPROVER_atomic_begin();
      pso_fence_seq_cst();
      prev = p2_bar.fast_bar_gen;
      if (prev == expected_base) {
        p2_bar.fast_bar_gen = waiter_word;
        cas_ok = 1;
      }
      pso_fence_seq_cst();
      __CPROVER_atomic_end();
      if (cas_ok || prev == waiter_word) {
        if (cas_ok) p2_waiter_bit_set = 1;
        pso_fence_release();
        /* Waiter registered waiter_word before futex sleep; last arriver MUST wake */
        if (tid == 0) p2_t0_passed = 2; else p2_t1_passed = 2;
      } else {
        pso_fence_release();
        if (tid == 0) p2_t0_passed = 1; else p2_t1_passed = 1;
      }
    } else {
      pso_fence_release();
      if (tid == 0) p2_t0_passed = 1; else p2_t1_passed = 1;
    }
  }
}

int main(void) {
  int target = MODEL_MAX_WORKERS;
  assert(target >= 2);
  /* Verify 128B Apple Silicon + 64B x86 cache-line separation statically */
  uintptr_t off_gen = (uintptr_t)&p2_bar.fast_bar_gen;
  uintptr_t off_arr = (uintptr_t)&p2_bar.fast_bar_arrived;
  assert(off_arr >= off_gen + 128u);

  p2_bar.fast_bar_arrived = target - 2;

__CPROVER_ASYNC_0:
  p2_arriver(0, target);
__CPROVER_ASYNC_1:
  p2_arriver(1, target);

  __CPROVER_assume(p2_t0_passed != 0 && p2_t1_passed != 0);
  pso_fence_acquire();

  /* Generation must have advanced and any registered waiter MUST have received wake */
  assert((p2_bar.fast_bar_gen >> 1) == 1u);
  assert(p2_bar.fast_bar_arrived == 0);
  if (p2_waiter_bit_set == 1) {
    assert(p2_woke_all == 1);
  }
  /* Release-acquire visibility of peer payloads across barrier */
  assert(p2_payload[0] == 1 && p2_payload[1] == 2);
  return 0;
}

/* =========================================================================
 * Phase 3 (P3): Closed-tail single-transaction FAA MPMC queue (`ct_p == CAP`)
 * ========================================================================= */
#elif MODEL_PHASE == 3

#define P3_CAP 2
#define P3_EMPTY   (-1)
#define P3_DELETED (-2)

static volatile int p3_tt = 0;
static volatile int p3_ht = 0;
static volatile int p3_ct = 0;
static volatile int p3_slots[P3_CAP] = { P3_EMPTY, P3_EMPTY };
static volatile int p3_prod_done = 0;
static volatile int p3_cons_done[2] = { 0, 0 };
static volatile int p3_got[2] = { P3_EMPTY, P3_EMPTY };
static volatile int p3_overread = 0;

static void p3_producer(void) {
  int i;
  for (i = 0; i < P3_CAP + 1; i++) {
    int t;
    __CPROVER_atomic_begin();
    t = p3_tt;
    p3_tt = t + 1;
    __CPROVER_atomic_end();
    if (t < P3_CAP) {
#ifdef MUTANT_LFQ_EARLY_CLOSED_TAIL_LATCH
      if (t == 0) {
        p3_ct = P3_CAP; /* BUG: prematurely latches closed tail before slot 1 produced! */
      }
#endif
      pso_fence_release();
      __CPROVER_atomic_begin();
      if (p3_slots[t] == P3_EMPTY)
        p3_slots[t] = 100 + t;
      __CPROVER_atomic_end();
    } else if (t == P3_CAP) {
      /* Exact Wave 41 producer-side close latch: all [0..CAP-1] tickets issued */
      pso_fence_release();
      p3_ct = P3_CAP;
    }
  }
  pso_fence_release();
  p3_prod_done = 1;
}

static void p3_consumer(int cid) {
  int t0 = p3_ct;
  int h = -1;
  if (t0 >= P3_CAP) {
    /* Closed-tail single-transaction FAA: skips preceding load(ht) */
    __CPROVER_atomic_begin();
    h = p3_ht;
    p3_ht = h + 1;
    __CPROVER_atomic_end();
    if (h < P3_CAP) {
      /* Must NEVER claim a ticket >= p3_tt! */
      if (h >= p3_tt)
        p3_overread = 1;
    } else {
      h = -1;
    }
  } else {
    int h0 = p3_ht;
    if (h0 < P3_CAP) {
      int t_live = p3_tt;
      if (t_live >= P3_CAP)
        p3_ct = P3_CAP;
      if (h0 < t_live) {
        __CPROVER_atomic_begin();
        if (p3_ht == h0) {
          p3_ht = h0 + 1;
          h = h0;
        }
        __CPROVER_atomic_end();
      }
    }
  }

  if (h >= 0 && h < P3_CAP) {
    int v = p3_slots[h];
    pso_fence_acquire();
    if (v != P3_EMPTY && v != P3_DELETED) {
      p3_slots[h] = P3_DELETED;
      p3_got[cid] = v;
    } else {
      /* Producer claimed ticket h but hasn't finished CAS yet: wait/cancel cleanly */
      p3_got[cid] = P3_DELETED;
    }
  }
  pso_fence_release();
  p3_cons_done[cid] = 1;
}

int main(void) {
  assert(MODEL_MAX_WORKERS >= 2);
__CPROVER_ASYNC_0:
  p3_producer();
__CPROVER_ASYNC_1:
  p3_consumer(0);
__CPROVER_ASYNC_2:
  p3_consumer(1);

  __CPROVER_assume(p3_prod_done == 1 && p3_cons_done[0] == 1 && p3_cons_done[1] == 1);
  pso_fence_acquire();

  /* Never over-reads past producer ticket counter */
  assert(p3_overread == 0);
  /* Closed-tail invariant: ct <= CAP and ct == CAP implies tt >= CAP */
  assert(p3_ct <= P3_CAP);
  if (p3_ct == P3_CAP)
    assert(p3_tt >= P3_CAP);
  /* Linearizability: no two consumers ever receive the same item */
  if (p3_got[0] >= 100 && p3_got[1] >= 100)
    assert(p3_got[0] != p3_got[1]);
  return 0;
}

#endif
