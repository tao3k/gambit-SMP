/*
 * Bounded 8-Thread CBMC (--mm pso) formal verification model for Wave 21
 * native runtime optimizations:
 *
 *   1. Mode 0 (8 concurrent threads T0..T7 under PSO):
 *      Protocol A (T0..T3): Publish-Once Lock-Free macro-thread-mailbox
 *      Acquire/Release Fast Path + Single-Lock Empty-Receive.
 *        - T0: initializes thread (a_init_done = 1), allocates candidate mb=1,
 *          initializes a_mb1_valid = 1, acquires a_thread_lock, double-checks
 *          a_thread_mailbox == 0, RELEASE-publishes a_thread_mailbox = 1,
 *          unlocks, and runs single-lock empty-receive (sets waiter = 1 under
 *          mailbox lock when no-timeout? holds, receives a message).
 *        - T1: concurrent first-time sender racing with T0 on lazy mailbox
 *          initialization (candidate mb=2, acquires a_thread_lock, double-checks
 *          a_thread_mailbox == 0 before publishing), then sends message 1.
 *        - T2 & T3: two steady-state senders executing thread-send fast path:
 *          Acquire-load a_thread_mailbox; when non-zero, skip a_thread_lock
 *          completely, assert a_init_done == 1 && mb_valid == 1, enqueue under
 *          mailbox lock, and signal waiter if set.
 *
 *      Protocol B (T4..T7): Processor-Private Epoch-Keyed SATB Young-Range +
 *      Snapshot-Bounds + Dedup Filter across two consecutive Major GC epochs
 *      (epoch 1 -> Remark/reset -> epoch 2).
 *        - T4 & T5: two mutators running satb_barrier_val on local nursery,
 *          cached young, out-of-bounds cross-core young/permanent, and repeated
 *          mature movable/still overwrites across epochs 1 and 2.
 *        - T6 & T7: Remark 1 (epoch 1 drain + epoch advance 1 -> 2) and
 *          Remark 2 (epoch 2 drain), verifying every overwritten mature object
 *          is shaded in BOTH epochs while young/out-of-bounds objects never
 *          enter satb_buf and within-epoch duplicates hit satb_seen_.
 *
 *   2. Mode 1 (8 concurrent threads T0..T7 under PSO):
 *      Protocol C (T0..T3): Oversubscription-Aware Adaptive Spin + Futex
 *      barrier_sync_noop and SYNC_SEND_MSG / SYNC_GET_MSG SEQ_CST Dekker
 *      waiter handshake across 4 threads.
 *
 *      Protocol D (T4..T7): Chase-Lev Thief CAS Contention Backoff in
 *      %ws-steal-raw! + Progressive Empty-Runqueue Yield Backoff in
 *      ##thread-yield!.
 *        - T4 (owner) pushes 2 tasks (0, 1) onto deque, pops 1 with Dekker
 *          SEQ_CST ordering, and RELEASE-publishes a runnable peer to
 *          d_btq_leftmost.
 *        - T5..T7 (3 concurrent thieves) execute %ws-steal-raw! (T5 with
 *          2 bounded retry attempts modeling CAS-failure backoff; T6/T7 with
 *          concurrent steal attempts); T5 also exercises ##thread-yield!
 *          empty-runqueue streak and peer-publish visibility.
 *
 * Baseline verification:
 *   cbmc --sat-solver cadical --mm pso --bounds-check --signed-overflow-check --unwind 4 \
 *     dev/refactoring/modern-c/models/cbmc/wave21_mailbox_publish_satb_dedup_adaptive_barrier_and_steal_pso.c
 *
 * Mutant falsification (5/5 must FAIL with exit code 10):
 *   -DMUTANT_1  (Protocol A: publish thread_mailbox without RELEASE / acquire -> uninit mailbox read under PSO)
 *   -DMUTANT_2  (Protocol A: ##thread-mailbox-get! skips double-check under thread_lock -> duplicate mailbox / lost msg)
 *   -DMUTANT_3  (Protocol B: satb_seen_ omits major_epoch_ validation -> epoch-2 mature object left white)
 *   -DMUTANT_4  (Protocol C: barrier_sync_noop drops waiter-bit check on wake -> lost futex wakeup under PSO)
 *   -DMUTANT_5  (Protocol D: %ws-steal-raw! / owner pop drops Dekker SEQ_CST fence -> duplicate task claim under PSO)
 */

#include <stdint.h>
#include <stdbool.h>
#include <assert.h>

extern unsigned int nondet_uint(void);
extern void __CPROVER_assume(bool);
extern void __CPROVER_atomic_begin(void);
extern void __CPROVER_atomic_end(void);
extern void __CPROVER_fence(const char *kind, ...);

static inline void pso_fence_full(void)
{
  __CPROVER_fence("WWfence", "WRfence", "RWfence", "RRfence");
}

static inline void pso_fence_release(void)
{
  __CPROVER_fence("WWfence", "RWfence");
}

static inline void pso_fence_acquire(void)
{
  __CPROVER_fence("RRfence", "RWfence");
}

/* =========================================================================
 * Mode 0 — Protocol A (T0..T3): Publish-once thread->mailbox + single-lock
 * ========================================================================= */

static volatile uint8_t a_init_done = 0u;
static volatile uint8_t a_thread_lock = 0u;
static volatile uint8_t a_thread_mailbox = 0u; /* 0 = #f, 1 = mb1, 2 = mb2 */

static volatile uint8_t a_mb1_valid = 0u;
static volatile uint8_t a_mb2_valid = 0u;
static volatile uint8_t a_mb_mutex = 0u;
static volatile uint8_t a_mb1_count = 0u;
static volatile uint8_t a_mb2_count = 0u;
static volatile uint8_t a_mb_waiter = 0u;
static volatile uint8_t a_mb_wakeups = 0u;
static volatile uint8_t a_pub_count = 0u;

static volatile uint8_t a_t0_mb = 0u;
static volatile uint8_t a_t0_recv = 0u;
static volatile uint8_t a_t0_done = 0u;
static volatile uint8_t a_t1_sent = 0u;
static volatile uint8_t a_t2_sent = 0u;
static volatile uint8_t a_t3_sent = 0u;
static volatile uint8_t a_t1_done = 0u;
static volatile uint8_t a_t2_done = 0u;
static volatile uint8_t a_t3_done = 0u;

static void a_lock_thread(void)
{
  uint8_t ok = 0u;
  __CPROVER_atomic_begin();
  if (a_thread_lock == 0u) { a_thread_lock = 1u; ok = 1u; }
  __CPROVER_atomic_end();
  __CPROVER_assume(ok == 1u);
  pso_fence_acquire();
}

static void a_unlock_thread(void)
{
  pso_fence_release();
  __CPROVER_atomic_begin();
  a_thread_lock = 0u;
  __CPROVER_atomic_end();
}

static void a_lock_mb(void)
{
  uint8_t ok = 0u;
  __CPROVER_atomic_begin();
  if (a_mb_mutex == 0u) { a_mb_mutex = 1u; ok = 1u; }
  __CPROVER_atomic_end();
  __CPROVER_assume(ok == 1u);
  pso_fence_acquire();
}

static void a_unlock_mb(void)
{
  pso_fence_release();
  __CPROVER_atomic_begin();
  a_mb_mutex = 0u;
  __CPROVER_atomic_end();
}

static uint8_t a_publish_mailbox(uint8_t cand)
{
  /* Fast path: lock-free Acquire peek */
  uint8_t mb = a_thread_mailbox;
#ifndef MUTANT_1
  pso_fence_acquire();
#endif
  if (mb != 0u)
    return mb;

  /* Allocate and initialize candidate outside thread_lock */
  if (cand == 1u)
    a_mb1_valid = 1u;
  else
    a_mb2_valid = 1u;

  a_lock_thread();
#ifdef MUTANT_2
  /* MUTANT_2: skips double-check under thread_lock -> overwrites mailbox! */
  pso_fence_release();
  a_thread_mailbox = cand;
  a_pub_count = (uint8_t)(a_pub_count + 1u);
  mb = cand;
#else
  mb = a_thread_mailbox;
  if (mb == 0u)
    {
#ifndef MUTANT_1
      pso_fence_release();
#endif
      a_thread_mailbox = cand;
      a_pub_count = (uint8_t)(a_pub_count + 1u);
      mb = cand;
    }
#endif
  a_unlock_thread();
  return mb;
}

static void a_send_msg(uint8_t mb)
{
  assert(mb == 1u || mb == 2u);
  assert(a_init_done == 1u);
  if (mb == 1u)
    assert(a_mb1_valid == 1u);
  else
    assert(a_mb2_valid == 1u);

  a_lock_mb();
  if (mb == 1u)
    a_mb1_count = (uint8_t)(a_mb1_count + 1u);
  else
    a_mb2_count = (uint8_t)(a_mb2_count + 1u);
  uint8_t need_sig = a_mb_waiter;
  if (need_sig) a_mb_waiter = 0u;
  a_unlock_mb();

  if (need_sig)
    {
      pso_fence_release();
      __CPROVER_atomic_begin();
      a_mb_wakeups = (uint8_t)(a_mb_wakeups + 1u);
      __CPROVER_atomic_end();
    }
}

static void proto_a_t0(void)
{
  pso_fence_release();
  a_init_done = 1u;

  uint8_t mb = a_publish_mailbox(1u);
  a_t0_mb = mb;

  /* Single-lock empty-receive when no-timeout? holds */
  a_lock_mb();
  uint8_t cnt = (mb == 1u) ? a_mb1_count : a_mb2_count;
  if (cnt == 0u)
    {
      a_mb_waiter = 1u;
      a_unlock_mb();
      uint8_t c2 = (mb == 1u) ? a_mb1_count : a_mb2_count;
      pso_fence_acquire();
      __CPROVER_assume(c2 > 0u);
      a_lock_mb();
      cnt = (mb == 1u) ? a_mb1_count : a_mb2_count;
    }
  if (cnt > 0u)
    {
      if (mb == 1u) a_mb1_count = (uint8_t)(a_mb1_count - 1u);
      else a_mb2_count = (uint8_t)(a_mb2_count - 1u);
      a_t0_recv = 1u;
    }
  a_unlock_mb();
  pso_fence_release();
  a_t0_done = 1u;
}

static void proto_a_t1(void)
{
  /* Racing first-time sender: competes on ##thread-mailbox-get!(2) */
  uint8_t inited = a_init_done;
  pso_fence_acquire();
  __CPROVER_assume(inited == 1u);
  uint8_t mb = a_publish_mailbox(2u);
  a_send_msg(mb);
  a_t1_sent = 1u;
  pso_fence_release();
  a_t1_done = 1u;
}

static void proto_a_t2(void)
{
  /* Steady-state fast-path thread-send: zero thread_lock when mailbox != 0 */
  uint8_t mb = a_thread_mailbox;
#ifndef MUTANT_1
  pso_fence_acquire();
#endif
  if (mb != 0u)
    {
      a_send_msg(mb);
      a_t2_sent = 1u;
    }
  pso_fence_release();
  a_t2_done = 1u;
}

static void proto_a_t3(void)
{
  /* Second steady-state fast-path thread-send */
  uint8_t mb = a_thread_mailbox;
#ifndef MUTANT_1
  pso_fence_acquire();
#endif
  if (mb != 0u)
    {
      a_send_msg(mb);
      a_t3_sent = 1u;
    }
  pso_fence_release();
  a_t3_done = 1u;
}

/* =========================================================================
 * Mode 0 — Protocol B (T4..T7): Epoch-keyed SATB young + bounds + dedup
 * ========================================================================= */

#define B_MATURE_LO    200u
#define B_MATURE_SPAN  20u
#define B_STILL_LO     300u
#define B_STILL_SPAN   10u

#define B_OBJ_M0       200u
#define B_OBJ_M1       204u
#define B_OBJ_S0       300u
#define B_OBJ_Y_EXT    404u

#define B_SEEN_CAP     2u
#define B_SATB_CAP     2u

static volatile uint8_t b_major_epoch = 1u;

static uint16_t b_m0_buf0 = 0u, b_m0_buf1 = 0u;
static uint8_t  b_m0_cnt = 0u;
static uint16_t b_m0_seen0 = 0u, b_m0_seen1 = 0u;
static uint8_t  b_m0_seen_ep = 0u;

static uint16_t b_m1_buf0 = 0u, b_m1_buf1 = 0u;
static uint8_t  b_m1_cnt = 0u;
static uint16_t b_m1_seen0 = 0u, b_m1_seen1 = 0u;
static uint8_t  b_m1_seen_ep = 0u;

static volatile uint8_t b_ep1_m0 = 0u, b_ep1_m1 = 0u, b_ep1_s0 = 0u;
static volatile uint8_t b_ep2_m0 = 0u, b_ep2_m1 = 0u, b_ep2_s0 = 0u;

static volatile uint8_t b_t4_ep1_done = 0u;
static volatile uint8_t b_t5_ep1_done = 0u;
static volatile uint8_t b_ep2_ready = 0u;
static volatile uint8_t b_t4_ep2_done = 0u;
static volatile uint8_t b_t5_ep2_done = 0u;

static void b_shade(uint8_t ep_idx, uint16_t addr)
{
  if (addr == B_OBJ_M0)
    {
      pso_fence_release();
      if (ep_idx == 1u) b_ep1_m0 = 1u; else b_ep2_m0 = 1u;
    }
  else if (addr == B_OBJ_M1)
    {
      pso_fence_release();
      if (ep_idx == 1u) b_ep1_m1 = 1u; else b_ep2_m1 = 1u;
    }
  else if (addr == B_OBJ_S0)
    {
      pso_fence_release();
      if (ep_idx == 1u) b_ep1_s0 = 1u; else b_ep2_s0 = 1u;
    }
  else
    {
      assert(0);
    }
}

static void b_satb_m0(uint16_t old_val)
{
  if (old_val == 0u) return;
  if ((uint16_t)(old_val - 100u) < 20u) return; /* local nursery */
  if ((uint16_t)(old_val - 140u) < 10u) return; /* cached wb_young */
  if (((uint16_t)(old_val - B_MATURE_LO) >= B_MATURE_SPAN) &&
      ((uint16_t)(old_val - B_STILL_LO) >= B_STILL_SPAN))
    return; /* out of snapshot bounding boxes */

  uint8_t ep = b_major_epoch;
  pso_fence_acquire();
  uint8_t sidx = (uint8_t)((old_val >> 2) & 1u);
#ifndef MUTANT_3
  if (b_m0_seen_ep != ep)
    {
      b_m0_seen0 = 0u;
      b_m0_seen1 = 0u;
      b_m0_seen_ep = ep;
    }
  else if ((sidx == 0u ? b_m0_seen0 : b_m0_seen1) == old_val)
    {
      return;
    }
#else
  if ((sidx == 0u ? b_m0_seen0 : b_m0_seen1) == old_val)
    return;
#endif

  assert(b_m0_cnt < B_SATB_CAP);
  if (b_m0_cnt == 0u) b_m0_buf0 = old_val; else b_m0_buf1 = old_val;
  b_m0_cnt = (uint8_t)(b_m0_cnt + 1u);
  if (sidx == 0u) b_m0_seen0 = old_val; else b_m0_seen1 = old_val;
}

static void b_satb_m1(uint16_t old_val)
{
  if (old_val == 0u) return;
  if ((uint16_t)(old_val - 120u) < 20u) return;
  if ((uint16_t)(old_val - 140u) < 10u) return;
  if (((uint16_t)(old_val - B_MATURE_LO) >= B_MATURE_SPAN) &&
      ((uint16_t)(old_val - B_STILL_LO) >= B_STILL_SPAN))
    return;

  uint8_t ep = b_major_epoch;
  pso_fence_acquire();
  uint8_t sidx = (uint8_t)((old_val >> 2) & 1u);
#ifndef MUTANT_3
  if (b_m1_seen_ep != ep)
    {
      b_m1_seen0 = 0u;
      b_m1_seen1 = 0u;
      b_m1_seen_ep = ep;
    }
  else if ((sidx == 0u ? b_m1_seen0 : b_m1_seen1) == old_val)
    {
      return;
    }
#else
  if ((sidx == 0u ? b_m1_seen0 : b_m1_seen1) == old_val)
    return;
#endif

  assert(b_m1_cnt < B_SATB_CAP);
  if (b_m1_cnt == 0u) b_m1_buf0 = old_val; else b_m1_buf1 = old_val;
  b_m1_cnt = (uint8_t)(b_m1_cnt + 1u);
  if (sidx == 0u) b_m1_seen0 = old_val; else b_m1_seen1 = old_val;
}

static void proto_b_t4(void)
{
  b_satb_m0(104u);        /* local nursery -> skip */
  b_satb_m0(144u);        /* wb_young -> skip */
  b_satb_m0(B_OBJ_Y_EXT); /* out of bounds -> skip */
  b_satb_m0(B_OBJ_M0);    /* mature M0 -> log once */
  b_satb_m0(B_OBJ_M0);    /* duplicate M0 -> dedup */
  b_satb_m0(B_OBJ_S0);    /* mature still S0 -> log once */
  assert(b_m0_cnt == 2u);
  pso_fence_release();
  b_t4_ep1_done = 1u;

  uint8_t rdy = b_ep2_ready;
  pso_fence_acquire();
  __CPROVER_assume(rdy == 1u);

  b_satb_m0(B_OBJ_M0);
  pso_fence_release();
  b_t4_ep2_done = 1u;
}

static void proto_b_t5(void)
{
  b_satb_m1(128u);
  b_satb_m1(B_OBJ_M1);
  b_satb_m1(B_OBJ_M1);
  assert(b_m1_cnt == 1u);
  pso_fence_release();
  b_t5_ep1_done = 1u;

  uint8_t rdy = b_ep2_ready;
  pso_fence_acquire();
  __CPROVER_assume(rdy == 1u);

  b_satb_m1(B_OBJ_M1);
  b_satb_m1(B_OBJ_S0);
  pso_fence_release();
  b_t5_ep2_done = 1u;
}

static void proto_b_t6(void)
{
  uint8_t d4 = b_t4_ep1_done;
  uint8_t d5 = b_t5_ep1_done;
  pso_fence_acquire();
  __CPROVER_assume(d4 == 1u && d5 == 1u);

  if (b_m0_cnt >= 1u) b_shade(1u, b_m0_buf0);
  if (b_m0_cnt >= 2u) b_shade(1u, b_m0_buf1);
  b_m0_cnt = 0u;
  if (b_m1_cnt >= 1u) b_shade(1u, b_m1_buf0);
  if (b_m1_cnt >= 2u) b_shade(1u, b_m1_buf1);
  b_m1_cnt = 0u;

  pso_fence_acquire();
  assert(b_ep1_m0 == 1u && b_ep1_m1 == 1u && b_ep1_s0 == 1u);

  b_major_epoch = 2u;
  pso_fence_release();
  b_ep2_ready = 1u;
}

static void proto_b_t7(void)
{
  uint8_t d4 = b_t4_ep2_done;
  uint8_t d5 = b_t5_ep2_done;
  pso_fence_acquire();
  __CPROVER_assume(d4 == 1u && d5 == 1u);

  if (b_m0_cnt >= 1u) b_shade(2u, b_m0_buf0);
  if (b_m0_cnt >= 2u) b_shade(2u, b_m0_buf1);
  b_m0_cnt = 0u;
  if (b_m1_cnt >= 1u) b_shade(2u, b_m1_buf0);
  if (b_m1_cnt >= 2u) b_shade(2u, b_m1_buf1);
  b_m1_cnt = 0u;

  pso_fence_acquire();
  assert(b_ep2_m0 == 1u && b_ep2_m1 == 1u && b_ep2_s0 == 1u);
}

/* =========================================================================
 * Mode 1 — Protocol C (T0..T3): Adaptive barrier_sync_noop + SYNC_SEND/GET
 * ========================================================================= */

static volatile uint8_t c_bar_gen = 0u;
static volatile uint8_t c_bar_arrived = 0u;
static volatile uint8_t c_bar_any_parked = 0u;
static volatile uint8_t c_bar_wakes = 0u;
static volatile uint8_t c_bar_arriver_done = 0u;
static volatile uint8_t c_pre0 = 0u, c_pre1 = 0u, c_pre2 = 0u, c_pre3 = 0u;

static volatile uint8_t c_sync_msg = 0u;
static volatile uint8_t c_sync_seq = 0u;
static volatile uint8_t c_sync_waiters = 0u;
static volatile uint8_t c_sync_t0_slept = 0u;
static volatile uint8_t c_sync_wakes = 0u;
static volatile uint8_t c_sync_t1_done = 0u;

static void c_barrier_noop(uint8_t target)
{
  uint8_t my_gen = (uint8_t)(c_bar_gen >> 1);
  pso_fence_release();
  uint8_t arrived;
  __CPROVER_atomic_begin();
  c_bar_arrived = (uint8_t)(c_bar_arrived + 1u);
  arrived = c_bar_arrived;
  __CPROVER_atomic_end();
  pso_fence_acquire();

  if (arrived == target)
    {
      uint8_t next_word = (uint8_t)((my_gen + 1u) << 1);
      c_bar_arrived = 0u;
      pso_fence_release();
      uint8_t old_word;
      __CPROVER_atomic_begin();
      old_word = c_bar_gen;
      c_bar_gen = next_word;
      __CPROVER_atomic_end();
      pso_fence_acquire();
#ifndef MUTANT_4
      if (old_word & 1u)
        {
          pso_fence_release();
          __CPROVER_atomic_begin();
          c_bar_wakes = (uint8_t)(c_bar_wakes + 1u);
          __CPROVER_atomic_end();
        }
#else
      (void)old_word;
#endif
      pso_fence_release();
      c_bar_arriver_done = 1u;
    }
  else
    {
      uint8_t expected_base = (uint8_t)(my_gen << 1);
      uint8_t waiter_word = (uint8_t)(expected_base | 1u);
      uint8_t cur = c_bar_gen;
      pso_fence_acquire();
      if ((cur >> 1) == my_gen)
        {
          uint8_t parked = 0u;
          pso_fence_release();
          __CPROVER_atomic_begin();
          if (c_bar_gen == expected_base)
            {
              c_bar_gen = waiter_word;
              parked = 1u;
            }
          else if (c_bar_gen == waiter_word)
            {
              parked = 1u;
            }
          __CPROVER_atomic_end();
          pso_fence_acquire();
          if (parked)
            {
              c_bar_any_parked = 1u;
              uint8_t ad = c_bar_arriver_done;
              pso_fence_acquire();
              __CPROVER_assume(ad == 1u);
              assert(c_bar_wakes > 0u);
            }
        }
      uint8_t g3 = c_bar_gen;
      pso_fence_acquire();
      __CPROVER_assume((g3 >> 1) != my_gen);
    }
}

static void proto_c_worker(uint8_t tid)
{
  if (tid == 0u) c_pre0 = 10u;
  else if (tid == 1u) c_pre1 = 11u;
  else if (tid == 2u) c_pre2 = 12u;
  else c_pre3 = 13u;

  if (tid == 1u)
    {
      pso_fence_release();
      c_sync_msg = 42u;
      pso_fence_full();
      __CPROVER_atomic_begin();
      c_sync_seq = (uint8_t)(c_sync_seq + 1u);
      __CPROVER_atomic_end();
      pso_fence_full();
      uint8_t w = c_sync_waiters;
      pso_fence_acquire();
      if (w != 0u)
        {
          pso_fence_release();
          __CPROVER_atomic_begin();
          c_sync_wakes = (uint8_t)(c_sync_wakes + 1u);
          __CPROVER_atomic_end();
        }
      pso_fence_release();
      c_sync_t1_done = 1u;
    }
  else if (tid == 0u)
    {
      uint8_t m0 = c_sync_msg;
      pso_fence_acquire();
      if (m0 == 0u)
        {
          uint8_t seq = c_sync_seq;
          pso_fence_acquire();
          pso_fence_full();
          __CPROVER_atomic_begin();
          c_sync_waiters = (uint8_t)(c_sync_waiters + 1u);
          __CPROVER_atomic_end();
          pso_fence_full();
          uint8_t m1 = c_sync_msg;
          pso_fence_acquire();
          if (m1 == 0u)
            {
              uint8_t seq2 = c_sync_seq;
              pso_fence_acquire();
              if (seq2 == seq)
                {
                  c_sync_t0_slept = 1u;
                  uint8_t t1d = c_sync_t1_done;
                  pso_fence_acquire();
                  __CPROVER_assume(t1d == 1u);
                  assert(c_sync_wakes > 0u);
                }
            }
          __CPROVER_atomic_begin();
          c_sync_waiters = (uint8_t)(c_sync_waiters - 1u);
          __CPROVER_atomic_end();
        }
      uint8_t mf = c_sync_msg;
      pso_fence_acquire();
      assert(mf == 42u);
    }

  c_barrier_noop(4u);

  assert(c_pre0 == 10u);
  assert(c_pre1 == 11u);
  assert(c_pre2 == 12u);
  assert(c_pre3 == 13u);
}

/* =========================================================================
 * Mode 1 — Protocol D (T4..T7): Chase-Lev %ws-steal-raw! + ##thread-yield!
 * ========================================================================= */

static volatile int8_t d_slot0 = -1, d_slot1 = -1;
static volatile int8_t d_top = 0;
static volatile int8_t d_bottom = 0;
static volatile uint8_t d_claim0 = 0u, d_claim1 = 0u;

static volatile uint8_t d_btq_leftmost = 0u;
static volatile uint8_t d_peer_payload = 0u;

static void d_claim_task(int8_t task_id)
{
  assert(task_id == 0 || task_id == 1);
  uint8_t prev = 0u;
  __CPROVER_atomic_begin();
  if (task_id == 0) { prev = d_claim0; d_claim0 = (uint8_t)(d_claim0 + 1u); }
  else { prev = d_claim1; d_claim1 = (uint8_t)(d_claim1 + 1u); }
  __CPROVER_atomic_end();
  assert(prev == 0u);
}

static bool d_cas_top(int8_t expected, int8_t desired)
{
  bool ok = false;
  pso_fence_full();
  __CPROVER_atomic_begin();
  if (d_top == expected)
    {
      d_top = desired;
      ok = true;
    }
  __CPROVER_atomic_end();
  pso_fence_full();
  return ok;
}

static void d_ws_push(int8_t task_id)
{
  int8_t b = d_bottom;
  if ((b & 1) == 0) d_slot0 = task_id; else d_slot1 = task_id;
  pso_fence_release();
  d_bottom = (int8_t)(b + 1);
}

static int8_t d_ws_pop(void)
{
  int8_t b = (int8_t)(d_bottom - 1);
  d_bottom = b;
#ifndef MUTANT_5
  pso_fence_full();
#endif
  int8_t t = d_top;
  if (t <= b)
    {
      int8_t val = ((b & 1) == 0) ? d_slot0 : d_slot1;
      pso_fence_acquire();
      if (t == b)
        {
          bool won = d_cas_top(t, (int8_t)(t + 1));
          d_bottom = (int8_t)(b + 1);
          if (!won)
            return -1;
        }
      return val;
    }
  d_bottom = (int8_t)(b + 1);
  return -1;
}

static int8_t d_ws_steal(int max_attempts)
{
  int8_t t_peek = d_top;
  int8_t b_peek = d_bottom;
  if (t_peek < b_peek)
    {
      for (int attempt = 0; attempt < max_attempts; attempt++)
        {
          int8_t t = d_top;
          pso_fence_acquire();
#ifndef MUTANT_5
          pso_fence_full();
#endif
          int8_t b = d_bottom;
          pso_fence_acquire();
          if (t >= b)
            break;
          int8_t val = ((t & 1) == 0) ? d_slot0 : d_slot1;
          if (d_cas_top(t, (int8_t)(t + 1)))
            return val;
        }
    }
  return -1;
}

static void proto_d_owner(void)
{
  d_ws_push(0);
  d_ws_push(1);
  int8_t v = d_ws_pop();
  if (v >= 0)
    d_claim_task(v);

  d_peer_payload = 77u;
  pso_fence_release();
  d_btq_leftmost = 1u;
}

static void proto_d_thief(uint8_t tid)
{
  int8_t v = d_ws_steal((tid == 5u) ? 2 : 1);
  if (v >= 0)
    d_claim_task(v);

  if (tid == 5u)
    {
      uint8_t lm = d_btq_leftmost;
      pso_fence_acquire();
      if (lm != 0u)
        assert(d_peer_payload == 77u);
    }
}

/* =========================================================================
 * Top-level 8-thread CBMC entry (2 modes selected nondeterministically)
 * ========================================================================= */

static void run_mode0(void)
{
  __CPROVER_ASYNC_0: proto_a_t0();
  __CPROVER_ASYNC_1: proto_a_t1();
  __CPROVER_ASYNC_2: proto_a_t2();
  __CPROVER_ASYNC_3: proto_a_t3();
  __CPROVER_ASYNC_4: proto_b_t4();
  __CPROVER_ASYNC_5: proto_b_t5();
  __CPROVER_ASYNC_6: proto_b_t6();
  proto_b_t7();

  uint8_t d0 = a_t0_done;
  uint8_t d1 = a_t1_done;
  uint8_t d2 = a_t2_done;
  uint8_t d3 = a_t3_done;
  uint8_t mb = a_t0_mb;
  pso_fence_acquire();
  __CPROVER_assume(d0 == 1u && d1 == 1u && d2 == 1u && d3 == 1u && mb != 0u);

  assert(a_pub_count == 1u);
  uint8_t expected = (uint8_t)(a_t1_sent + a_t2_sent + a_t3_sent);
  uint8_t rem = (mb == 1u) ? a_mb1_count : a_mb2_count;
  assert((uint8_t)(a_t0_recv + rem) == expected);
}

static void run_mode1(void)
{
  __CPROVER_ASYNC_10: proto_c_worker(0u);
  __CPROVER_ASYNC_11: proto_c_worker(1u);
  __CPROVER_ASYNC_12: proto_c_worker(2u);
  __CPROVER_ASYNC_13: proto_c_worker(3u);
  __CPROVER_ASYNC_14: proto_d_owner();
  __CPROVER_ASYNC_15: proto_d_thief(5u);
  __CPROVER_ASYNC_16: proto_d_thief(6u);
  proto_d_thief(7u);
}

int main(void)
{
  unsigned int mode = nondet_uint();
  __CPROVER_assume(mode == 0u || mode == 1u);

  if (mode == 0u)
    run_mode0();
  else
    run_mode1();

  return 0;
}
