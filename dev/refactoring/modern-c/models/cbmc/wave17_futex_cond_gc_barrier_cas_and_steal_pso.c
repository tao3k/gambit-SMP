/*
 * Bounded 8-Thread CBMC (--mm pso) formal verification model for Wave 17
 * native runtime optimizations:
 *
 *   1. Protocol A (8 concurrent threads T0..T7 under PSO):
 *      128-byte isolated 3-state OS-futex mutex (sync_part_lock_u32) paired with
 *      generation+waiter-bit OS-futex condvar (sync_part_cv_seq_u32) for
 *      blocking-FFI park/unpark (___enter_blocking_ffi / ___leave_blocking_ffi /
 *      sync_op_leave), plus decoupled sync_bar_lock_u32 for active-subset
 *      barrier_sync_op_ex:
 *        - T0: GC sync_op_leave publishing GC phase payload, transitioning
 *          RUNNING -> IDLE, bumping cv_seq under lock, and calling wake_all
 *          after unlock iff waiter bit 0 was set.
 *        - T1, T2: blocking-FFI unparkers (___leave_blocking_ffi) waiting on
 *          cv_seq while state != IDLE and verifying zero lost wakeups & PSO
 *          happens-before visibility of GC phase payload.
 *        - T3, T4: blocking-FFI parkers (___enter_blocking_ffi) racing on
 *          sync_part_lock_u32.
 *        - T5, T6, T7: active GC workers exercising decoupled sync_bar_lock_u32
 *          concurrently with sync_part_lock_u32.
 *   2. Protocol B (8 concurrent threads T0..T7 under PSO):
 *      Minor GC Barrier Fusion (fusing 4 redundant internal barriers:
 *      ___root_round_begin before B1, plan_copy_round + setup_stack_heap_vmstate
 *      before B2, and source_drained + collector=0 before fused post-restore B3).
 *      Verifies all 8 participants observe round_state==CLOSING, decision==1,
 *      setup_done==1, and all 8 source_drained[0..7]==1 before source retirement.
 *   3. Protocol C (8 concurrent threads T0..T7 under PSO):
 *      Zero-ISB single-attempt Chase-Lev work-stealing deque (%ws-steal-raw!)
 *      with 1 owner (T0) + 3 concurrent thieves (T1..T3), PLUS 4 concurrent
 *      threads (T4..T7) exercising universal Acquire-TTAS ___VECTORCAS on a
 *      shared immediate slot.
 *
 * Baseline verification:
 *   cbmc --sat-solver cadical --mm pso --bounds-check --signed-overflow-check --unwind 2 \
 *     dev/refactoring/modern-c/models/cbmc/wave17_futex_cond_gc_barrier_cas_and_steal_pso.c
 *
 * Mutant falsification (5/5 must FAIL with exit code 10):
 *   -DMUTANT_1  (futex cond_wait drops bit-0 waiter flag -> lost wakeup on broadcast)
 *   -DMUTANT_2  (sync_op_leave drops PSO release fence before IDLE/cv_seq -> stale GC phase)
 *   -DMUTANT_3  (Minor GC skips fused post-restore barrier -> premature source retirement)
 *   -DMUTANT_4  (%ws-pop-raw! drops Dekker seq_cst WR fence between bot & top -> duplicate pop+steal)
 *   -DMUTANT_5  (Acquire-TTAS ___VECTORCAS drops release ordering on store -> stale payload)
 */

#include <stdint.h>
#include <stdbool.h>
#include <stddef.h>
#include <assert.h>

extern unsigned int nondet_uint(void);
extern void __CPROVER_assume(bool);
extern void __CPROVER_atomic_begin(void);
extern void __CPROVER_atomic_end(void);
extern void __CPROVER_fence(const char *, ...);

/* =========================================================================
 * Protocol A: 8-Thread OS-Futex Condvar (sync_part_lock + sync_part_cv_seq)
 *             and Decoupled Active-Subset Barrier Lock (sync_bar_lock)
 * ========================================================================= */

/* Packed 16-bit coherent lock+condvar state for sync_part:
 *   [0]     lock held (0=unlocked, 1=locked)
 *   [1]     sync_op_state (0=IDLE, 1=RUNNING)
 *   [2]     cv waiter flag (bit 0 of cv_seq)
 *   [5:3]   cv generation (bits 3:1 of cv_seq)
 *   [7:6]   ghost parked cv waiter count (0..3)
 *   [9:8]   ghost wake_all issued count (0..3)
 *   [11:10] sync_parked_count (0..3)
 */
#define SP_LOCK      (1u << 0)
#define SP_RUNNING   (1u << 1)
#define SP_CV_WAIT   (1u << 2)
#define SP_GEN_SHIFT 3u
#define SP_GEN_MASK  0x7u
#define SP_PK_SHIFT  6u
#define SP_WK_SHIFT  8u
#define SP_PC_SHIFT  10u
#define SP_2B_MASK   0x3u

#define SP_GET_GEN(w) (((w) >> SP_GEN_SHIFT) & SP_GEN_MASK)
#define SP_GET_PK(w)  (((w) >> SP_PK_SHIFT) & SP_2B_MASK)
#define SP_GET_WK(w)  (((w) >> SP_WK_SHIFT) & SP_2B_MASK)
#define SP_GET_PC(w)  (((w) >> SP_PC_SHIFT) & SP_2B_MASK)

/* Initially: GC is RUNNING, 2 FFI threads (T1, T2) are parked (sync_parked_count=2). */
static uint16_t sp_word = (uint16_t)(SP_RUNNING | (2u << SP_PC_SHIFT));
static uint8_t gc_satb_phase = 0u;
static uint8_t gc_epoch = 0u;

/* Decoupled sync_bar_lock_u32 + non-atomic sync_bar_arrived payload */
static uint8_t sb_lock = 0u;
static uint8_t sb_owner = 0u;
static uint8_t sb_arrived = 0u;

static inline void sp_lock_acquire(void) {
  __CPROVER_assume((sp_word & SP_LOCK) == 0u);
  __CPROVER_atomic_begin();
  __CPROVER_assume((sp_word & SP_LOCK) == 0u);
  sp_word = (uint16_t)(sp_word | SP_LOCK);
  __CPROVER_atomic_end();
  __CPROVER_fence("RRfence", "RWfence");
}

static inline void sp_lock_release(bool with_rel) {
  if (with_rel) __CPROVER_fence("WWfence", "RWfence");
  __CPROVER_atomic_begin();
  sp_word = (uint16_t)(sp_word & ~SP_LOCK);
  __CPROVER_atomic_end();
}

static void proto_a_t0_sync_op_leave(void) {
  /* Publish GC SATB phase & epoch before releasing RUNNING -> IDLE. */
  gc_satb_phase = 1u;
  gc_epoch = 42u;
#ifndef MUTANT_2
  __CPROVER_fence("WWfence", "RWfence");
#endif
  sp_lock_acquire();
  bool had_waiter = false;
  __CPROVER_atomic_begin();
  uint16_t w = sp_word;
  had_waiter = (w & SP_CV_WAIT) != 0u;
  uint16_t next_gen = (uint16_t)((SP_GET_GEN(w) + 1u) & SP_GEN_MASK);
  uint16_t nw = (uint16_t)((w & ~(SP_RUNNING | SP_CV_WAIT | (SP_GEN_MASK << SP_GEN_SHIFT))) |
                           (next_gen << SP_GEN_SHIFT));
  if (had_waiter && SP_GET_WK(nw) < 3u) {
    nw = (uint16_t)(nw + (1u << SP_WK_SHIFT));
  }
  /* If we skip wake_all (had_waiter==false), no cv waiter may be parked! */
  if (!had_waiter) {
    assert(SP_GET_PK(nw) == 0u);
  }
  sp_word = nw;
  __CPROVER_atomic_end();
#ifdef MUTANT_2
  sp_lock_release(false);
#else
  sp_lock_release(true);
#endif
}

static void proto_a_leave_ffi(void) {
  sp_lock_acquire();
  bool need_wait = false;
  uint16_t my_gen = 0u;
  __CPROVER_atomic_begin();
  uint16_t w = sp_word;
  if (w & SP_RUNNING) {
    need_wait = true;
    my_gen = SP_GET_GEN(w);
#ifndef MUTANT_1
    w = (uint16_t)(w | SP_CV_WAIT);
#endif
    w = (uint16_t)(w + (1u << SP_PK_SHIFT));
    sp_word = (uint16_t)(w & ~SP_LOCK); /* unlock & enter futex wait */
  }
  __CPROVER_atomic_end();

  if (need_wait) {
    /* Wait until generation advances (futex woken). */
    __CPROVER_assume(SP_GET_GEN(sp_word) != my_gen);
    __CPROVER_atomic_begin();
    __CPROVER_assume((sp_word & SP_LOCK) == 0u);
    uint16_t w2 = sp_word;
    if (SP_GET_PK(w2) > 0u) w2 = (uint16_t)(w2 - (1u << SP_PK_SHIFT));
    sp_word = (uint16_t)(w2 | SP_LOCK);
    __CPROVER_atomic_end();
    __CPROVER_fence("RRfence", "RWfence");
  }

  /* Now state MUST be IDLE and GC phase payload MUST be visible under PSO! */
  assert((sp_word & SP_RUNNING) == 0u);
  assert(gc_satb_phase == 1u);
  assert(gc_epoch == 42u);
  __CPROVER_atomic_begin();
  if (SP_GET_PC(sp_word) > 0u) sp_word = (uint16_t)(sp_word - (1u << SP_PC_SHIFT));
  __CPROVER_atomic_end();
  sp_lock_release(true);
}

static void proto_a_enter_ffi_try(void) {
  bool won = false;
  __CPROVER_atomic_begin();
  uint16_t w = sp_word;
  if ((w & (SP_LOCK | SP_RUNNING)) == 0u) {
    sp_word = (uint16_t)((w | SP_LOCK) + (1u << SP_PC_SHIFT));
    won = true;
  }
  __CPROVER_atomic_end();
  if (won) {
    __CPROVER_fence("RRfence", "RWfence");
    assert(gc_satb_phase == 1u);
    sp_lock_release(true);
  }
}

static void proto_a_decoupled_sync_bar(uint8_t tid) {
  bool won = false;
  __CPROVER_atomic_begin();
  if (sb_lock == 0u) {
    sb_lock = 1u;
    won = true;
  }
  __CPROVER_atomic_end();
  if (won) {
    __CPROVER_fence("RRfence", "RWfence");
    assert(sb_owner == 0u);
    sb_owner = tid;
    sb_arrived++;
    assert(sb_owner == tid);
    sb_owner = 0u;
    __CPROVER_fence("WWfence", "RWfence");
    sb_lock = 0u;
  }
}

/* =========================================================================
 * Protocol B: 8-Thread Minor GC Barrier Fusion under PSO
 * ========================================================================= */

static uint8_t gc_round_state = 0u; /* 0=IDLE, 1=CLOSING */
static uint8_t gc_decision = 0u;
static uint8_t gc_setup_done = 0u;
static uint8_t gc_drained[8] = {0, 0, 0, 0, 0, 0, 0, 0};

static uint8_t b1_mask = 0u, b1_go = 0u;
static uint8_t b2_mask = 0u, b2_go = 0u;
static uint8_t b3_mask = 0u, b3_go = 0u;

static inline void barrier_arrive_and_wait(uint8_t tid, uint8_t *mask, uint8_t *go) {
  __CPROVER_fence("WWfence", "RWfence");
  __CPROVER_atomic_begin();
  *mask = (uint8_t)(*mask | (1u << tid));
  if (*mask == 0xFFu) *go = 1u;
  __CPROVER_atomic_end();
  __CPROVER_assume(*go == 1u);
  __CPROVER_fence("RRfence", "RWfence");
}

static void proto_b_gc_worker(uint8_t tid) {
  /* Fused Phase 1: coordinator runs ___root_round_begin BEFORE Barrier 1. */
  if (tid == 0u) {
    gc_round_state = 1u;
  }
  barrier_arrive_and_wait(tid, &b1_mask, &b1_go);
  assert(gc_round_state == 1u);

  /* Fused Phase 2: coordinator runs plan_copy_round + setup_stack_heap_vmstate BEFORE Barrier 2. */
  if (tid == 0u) {
    gc_decision = 1u;
    gc_setup_done = 1u;
  }
  barrier_arrive_and_wait(tid, &b2_mask, &b2_go);
  assert(gc_decision == 1u);
  assert(gc_setup_done == 1u);

  /* Mark + restore + mark source_drained BEFORE fused post-restore Barrier 3. */
  gc_drained[tid] = 1u;

#ifndef MUTANT_3
  barrier_arrive_and_wait(tid, &b3_mask, &b3_go);
#endif

  /* Coordinator retires source claims and finalizes GC sections. */
  if (tid == 0u) {
    assert(gc_drained[0] == 1u);
    assert(gc_drained[1] == 1u);
    assert(gc_drained[2] == 1u);
    assert(gc_drained[3] == 1u);
    assert(gc_drained[4] == 1u);
    assert(gc_drained[5] == 1u);
    assert(gc_drained[6] == 1u);
    assert(gc_drained[7] == 1u);
  }
}

/* =========================================================================
 * Protocol C: 8-Thread Single-Attempt Zero-ISB Chase-Lev (T0..T3) +
 *             Universal Acquire-TTAS ___VECTORCAS (T4..T7) under PSO
 * ========================================================================= */

static int8_t ws_top = 0;
static int8_t ws_bot = 0;
static uint8_t ws_slots[2] = {0u, 0u};
static uint8_t ws_taken0 = 0u, ws_taken1 = 0u;

static uint8_t cas_payload = 0u;
static uint8_t cas_slot = 0u;

static void proto_c_ws_owner(void) {
  /* Push item 0 (val 10) and item 1 (val 20) with release store to ws_bot. */
  ws_slots[0] = 10u;
  __CPROVER_fence("WWfence", "RWfence");
  ws_bot = 1;

  ws_slots[1] = 20u;
  __CPROVER_fence("WWfence", "RWfence");
  ws_bot = 2;

  /* Owner LIFO pop of slot 1 (Dekker protocol). */
  int8_t b = ws_bot - 1;
  ws_bot = b;
#ifndef MUTANT_4
  __CPROVER_fence("WWfence", "RWfence", "RRfence", "WRfence");
#endif
  int8_t t = ws_top;
  if (t <= b) {
    uint8_t val = ws_slots[b & 1];
    bool ok = true;
    if (t == b) {
      __CPROVER_atomic_begin();
      if (ws_top == t) {
        ws_top = (int8_t)(t + 1);
      } else {
        ok = false;
      }
      __CPROVER_atomic_end();
      ws_bot = (int8_t)(b + 1);
    }
    if (ok) {
      assert(val == (uint8_t)((b == 0) ? 10u : 20u));
      if (b == 0) { ws_taken0++; assert(ws_taken0 == 1u); }
      else { ws_taken1++; assert(ws_taken1 == 1u); }
    }
  } else {
    ws_bot = (int8_t)(b + 1);
  }
}

static void proto_c_ws_thief(void) {
  /* Single-attempt zero-ISB %ws-steal-raw! */
  int8_t t_peek = ws_top;
  int8_t b_peek = ws_bot;
  if (t_peek < b_peek) {
    int8_t t = ws_top;
    __CPROVER_fence("WWfence", "RWfence", "RRfence", "WRfence");
    int8_t b = ws_bot;
    if (t < b) {
      uint8_t val = ws_slots[t & 1];
      bool won = false;
      __CPROVER_atomic_begin();
      if (ws_top == t) {
        ws_top = (int8_t)(t + 1);
        won = true;
      }
      __CPROVER_atomic_end();
      if (won) {
        assert(val == (uint8_t)((t == 0) ? 10u : 20u));
        if (t == 0) { ws_taken0++; assert(ws_taken0 == 1u); }
        else { ws_taken1++; assert(ws_taken1 == 1u); }
      }
    }
  }
}

static void proto_c_cas_publisher(void) {
  cas_payload = 77u;
#ifndef MUTANT_5
  __CPROVER_fence("WWfence", "RWfence");
#endif
  /* Acquire-TTAS ___VECTORCAS(slot, 0 -> 1) */
  uint8_t cur = cas_slot;
  __CPROVER_fence("RRfence", "RWfence");
  if (cur == 0u) {
    __CPROVER_atomic_begin();
    if (cas_slot == 0u) cas_slot = 1u;
    __CPROVER_atomic_end();
  }
}

static void proto_c_cas_contender(void) {
  /* Universal Acquire-TTAS ___VECTORCAS(slot, 0 -> 2): mismatch observes payload! */
  uint8_t cur = cas_slot;
  __CPROVER_fence("RRfence", "RWfence");
  if (cur != 0u) {
    if (cur == 1u) assert(cas_payload == 77u);
    return;
  }
  uint8_t prev;
  __CPROVER_atomic_begin();
  prev = cas_slot;
  if (prev == 0u) cas_slot = 2u;
  __CPROVER_atomic_end();
  __CPROVER_fence("RRfence", "RWfence");
  if (prev == 1u) assert(cas_payload == 77u);
}

static void thread_entry(unsigned int tid, unsigned int mode) {
  if (mode == 0u) {
    if (tid == 0u) proto_a_t0_sync_op_leave();
    else if (tid == 1u || tid == 2u) proto_a_leave_ffi();
    else if (tid == 3u || tid == 4u) proto_a_enter_ffi_try();
    else proto_a_decoupled_sync_bar((uint8_t)tid);
  } else if (mode == 1u) {
    proto_b_gc_worker((uint8_t)tid);
  } else {
    if (tid == 0u) proto_c_ws_owner();
    else if (tid <= 3u) proto_c_ws_thief();
    else if (tid == 4u) proto_c_cas_publisher();
    else proto_c_cas_contender();
  }
}

int main(void) {
  unsigned int mode = nondet_uint();
  __CPROVER_assume(mode < 3u);
  __CPROVER_ASYNC_0: thread_entry(0u, mode);
  __CPROVER_ASYNC_1: thread_entry(1u, mode);
  __CPROVER_ASYNC_2: thread_entry(2u, mode);
  __CPROVER_ASYNC_3: thread_entry(3u, mode);
  __CPROVER_ASYNC_4: thread_entry(4u, mode);
  __CPROVER_ASYNC_5: thread_entry(5u, mode);
  __CPROVER_ASYNC_6: thread_entry(6u, mode);
  thread_entry(7u, mode);
  return 0;
}
