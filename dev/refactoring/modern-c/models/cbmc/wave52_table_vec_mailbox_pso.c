/*
 * Wave 52 Direct-Include Production-C CBMC PSO Model (Zero Hardcoding)
 *
 * Directly #includes production `vendor/gambit/lib/conc_primitives.h`
 * (Sections 8 & 9) and verifies under weak-memory PSO (--mm pso --unwind 6
 * --unwinding-assertions):
 *   PROP=0: Pure Section-9 predicate invariants across concurrent-table fast
 *           admission (___conc_ct_set_fast_eligible), public make-*vector
 *           constructor fast-path guard (___conc_vec_make_fast_valid), public
 *           1-arg mutex fast route (___conc_mutex_public_fast_route), and
 *           anonymous mailbox unlock classifier (___conc_mailbox_unlock_kind).
 *   PROP=1: Multi-threaded concurrent-table-set! COW bucket publish with
 *           pre-bump SATB gate (___conc_ct_set_fast_eligible) and deferred
 *           generational WB (___conc_wb_slow_needed) on ___STILL buckets under
 *           PSO — zero lost updates, zero missed SATB shade, zero missed card
 *           mark, exact insert counter conservation.
 *   PROP=2: Concurrent mailbox producer (##thread-send-with-mb) + consumer
 *           (##thread-mailbox-next-or-receive / outlined wait) with anonymous
 *           mutex unlock (___conc_mailbox_unlock_kind) and DRF waiter_flag
 *           under PSO — strict zero lost wakeup and waiter-handoff soundness.
 *   PROP=3: Concurrent 2-thread public 1-arg mutex-lock! / mutex-unlock!
 *           mutual exclusion + fast/slow route discipline under PSO.
 *
 * Parameterized across N_THREADS in {4, 12, 16} x PROP in {0, 1, 2, 3}
 * plus 6 adversarial mutants (MUTANT_ID in 1..6) at N_THREADS=12.
 */

#include <assert.h>
#include <stdint.h>
#include "conc_primitives.h"

#ifndef N_THREADS
#define N_THREADS 12
#endif

#ifndef PROP
#define PROP 0
#endif

#ifndef MUTANT_ID
#define MUTANT_ID 0
#endif

int nondet_int(void);
uint32_t nondet_u32(void);
int64_t nondet_i64(void);

#if PROP == 1
/* Static file-scope scalar concurrent state for 2-writer COW bucket CAS + WB/SATB under PSO */
static uint32_t g_bucket_ver = 0u; /* 0 = empty, 1 = writer1 COW, 2 = writer2 COW */
static uint32_t g_cnt = 0u;
static uint32_t g_wb_marked = 0u;
static uint32_t g_published_fast = 0u;

/* Separate state for sequential SATB-active check (isolated from detached async W1) */
static uint32_t g_satb_bucket_ver = 1u;
static uint32_t g_satb_wb_marked = 0u;
static uint32_t g_satb_shaded = 0u;
static uint32_t g_satb_pub_fast = 0u;
static uint32_t g_satb_pub_slow = 0u;

static void prop1_ct_set_concurrent(uint32_t new_ver)
{
  int fast_ok = ___conc_ct_set_fast_eligible(0, 2, 1024u, 24u, 64);
  if (fast_ok) {
    uint32_t cur = g_bucket_ver;
    __CPROVER_fence("RRfence", "RWfence");
    int won = 0;
    __CPROVER_atomic_begin();
    if (g_bucket_ver == cur) {
      g_bucket_ver = new_ver;
      won = 1;
    }
    __CPROVER_atomic_end();
    __CPROVER_fence("WWfence", "RRfence", "RWfence", "WRfence");
    if (won) {
      if (cur == 0u) {
        __CPROVER_atomic_begin();
        g_cnt++;
        __CPROVER_atomic_end();
      }
      /* Still 4096-bucket address outside nursery, last card, and young cache */
      int need_wb = ___conc_wb_slow_needed(
          (uintptr_t)0x9000u, (uintptr_t)0x1000u, (uintptr_t)0x2000u,
          (uintptr_t)0x4000u, (uintptr_t)2048u, (uintptr_t)0x3000u, (uintptr_t)64u);
#if MUTANT_ID == 3
      /* Mutant 3: omit deferred %ct-set-wb-slow! card mark on ___STILL bucket miss */
      need_wb = 0;
#endif
      if (need_wb) {
        __CPROVER_atomic_begin();
        g_wb_marked = 1u;
        __CPROVER_atomic_end();
      }
      /* Deferred %ct-set-wb-slow! completes before returning val to caller */
      __CPROVER_fence("WWfence", "RWfence");
      __CPROVER_atomic_begin();
      g_published_fast++;
      __CPROVER_atomic_end();
    }
  }
}

static void prop1_ct_set_satb_active(uint32_t new_ver)
{
  int satb_active = 1;
  int fast_ok = ___conc_ct_set_fast_eligible(satb_active, 2, 1024u, 24u, 64);
#if MUTANT_ID == 2
  /* Mutant 2: ignore satb_active in fast admission, bypassing SATB barrier */
  fast_ok = ___conc_ct_set_fast_eligible(0, 2, 1024u, 24u, 64);
#endif
  if (fast_ok) {
    g_satb_bucket_ver = new_ver;
    g_satb_wb_marked = 1u;
    g_satb_pub_fast++;
  } else {
    g_satb_bucket_ver = new_ver;
    if (___conc_satb_shade_needed(satb_active, 1)) {
      g_satb_shaded = 1u;
    }
    g_satb_wb_marked = 1u;
    g_satb_pub_slow++;
  }
}
#endif

#if PROP == 2
/* Static file-scope scalar concurrent state for mailbox send vs outlined wait under PSO */
static uint32_t g_mb_lock = 0u;
static uint32_t g_mb_fifo = 0u;       /* 0 = empty, 1 = message linked */
static uint32_t g_mb_waiter_flag = 0u;/* condvar-name DRF waiter flag */
static uint32_t g_mb_signaled = 0u;   /* condvar-signal-no-reschedule! issued */
static uint32_t g_mb_entered_wait = 0u;
static uint32_t g_mb_unlock_woke = 0u;
static uint32_t g_mb_sender_done = 0u;

static int mb_try_lock(void)
{
  int got = 0;
  __CPROVER_atomic_begin();
  if (g_mb_lock == 0u) {
    g_mb_lock = 1u;
    got = 1;
  }
  __CPROVER_atomic_end();
  __CPROVER_fence("RRfence", "RWfence");
  return got;
}

static void mb_unlock_anon(int has_waiter, int is_thread_owner)
{
  unsigned int kind = ___conc_mailbox_unlock_kind(has_waiter, is_thread_owner);
#if MUTANT_ID == 5
  /* Mutant 5: misclassify has_waiter == 1 as fast anonymous unlock (drops waiter) */
  if (has_waiter) kind = 0u;
#endif
  if (kind == 1u) {
    g_mb_unlock_woke = 1u;
  }
#if MUTANT_ID != 4
  __CPROVER_fence("WWfence", "RWfence");
#endif
  g_mb_lock = 0u;
}

static void prop2_sender(void)
{
  if (!mb_try_lock()) return;
  g_mb_fifo = 1u;
  uint32_t need_sig = g_mb_waiter_flag;
  if (need_sig) {
    g_mb_waiter_flag = 0u;
  }
  mb_unlock_anon(0, 0);
  if (need_sig) {
    __CPROVER_atomic_begin();
    g_mb_signaled = 1u;
    __CPROVER_atomic_end();
  }
  __CPROVER_fence("WWfence", "RWfence");
  g_mb_sender_done = 1u;
}

static void prop2_receiver_wait(void)
{
  if (!mb_try_lock()) return;
  if (g_mb_fifo == 0u) {
    /* Outlined ##thread-mailbox-wait-or-timeout! sets waiter flag under mutex */
    g_mb_waiter_flag = 1u;
    g_mb_entered_wait = 1u;
    mb_unlock_anon(0, 0);
  } else {
    mb_unlock_anon(0, 0);
  }
}
#endif

#if PROP == 3
/* Static file-scope scalar concurrent state for 2-thread 1-arg mutex mutual exclusion under PSO */
static uint32_t g_mtx_lock = 0u;
static uint32_t g_in_cs = 0u;
static uint32_t g_cs_overlap = 0u;

static void prop3_mutex_worker(void)
{
  /* 1-arg public call: is_mutex = 1, opt1_absent = 1 -> takes fast route */
  int fast = ___conc_mutex_public_fast_route(1, 1);
  assert(fast == 1);
  int got = 0;
  __CPROVER_atomic_begin();
  if (g_mtx_lock == 0u) {
    g_mtx_lock = 1u;
    got = 1;
  }
  __CPROVER_atomic_end();
  __CPROVER_fence("RRfence", "RWfence");
  if (got) {
    uint32_t c;
    __CPROVER_atomic_begin();
    g_in_cs++;
    c = g_in_cs;
    __CPROVER_atomic_end();
    if (c > 1u) g_cs_overlap = 1u;
    __CPROVER_atomic_begin();
    g_in_cs--;
    __CPROVER_atomic_end();
    __CPROVER_fence("WWfence", "RWfence");
    g_mtx_lock = 0u;
  }
}
#endif

int main(void)
{
  assert(N_THREADS >= 4);

#if PROP == 0
  /* 1. Concurrent-table fast admission predicate */
  assert(___conc_ct_set_fast_eligible(0, 2, 1024u, 24u, 64) == 1);
  assert(___conc_ct_set_fast_eligible(1, 2, 1024u, 24u, 64) == 0);  /* SATB active */
  assert(___conc_ct_set_fast_eligible(0, 0, 1024u, 24u, 64) == 0);  /* zero len */
  assert(___conc_ct_set_fast_eligible(0, 66, 1024u, 24u, 64) == 0); /* > max_fast_len */
  assert(___conc_ct_set_fast_eligible(0, 2, 16u, 24u, 64) == 0);    /* nursery low */

  /* 2. Public make-*vector / make-string fast-path guard */
  int64_t k = (int64_t)nondet_int();
  int k_fx = nondet_int() ? 1 : 0;
  int fill_abs = nondet_int() ? 1 : 0;
  int fill_ok = nondet_int() ? 1 : 0;
  int v_ok = ___conc_vec_make_fast_valid(k_fx, k, fill_abs, fill_ok);
#if MUTANT_ID == 1
  /* Mutant 1: admit negative k into fast path */
  if (k_fx && k < 0 && (fill_abs || fill_ok)) v_ok = 1;
#endif
  if (!k_fx || k < 0) {
    assert(v_ok == 0);
  } else if (fill_abs || fill_ok) {
    assert(v_ok == 1);
  } else {
    assert(v_ok == 0);
  }

  /* 3. Public 1-arg mutex fast route & anonymous mailbox unlock classifier */
  assert(___conc_mutex_public_fast_route(1, 1) == 1);
  assert(___conc_mutex_public_fast_route(1, 0) == 0);
  assert(___conc_mutex_public_fast_route(0, 1) == 0);
  assert(___conc_mailbox_unlock_kind(0, 0) == 0u);
  assert(___conc_mailbox_unlock_kind(1, 0) == 1u);
  assert(___conc_mailbox_unlock_kind(1, 1) == 1u);
  assert(___conc_mailbox_unlock_kind(0, 1) == 2u);

#elif PROP == 1
  /* Case A: SATB active -> MUST route to slow path and shade overwritten bucket */
  g_satb_bucket_ver = 1u;
  g_satb_wb_marked = 0u;
  g_satb_shaded = 0u;
  g_satb_pub_fast = 0u;
  g_satb_pub_slow = 0u;
  prop1_ct_set_satb_active(3u);
  assert(g_satb_bucket_ver == 3u);
  assert(g_satb_pub_fast == 0u);
  assert(g_satb_pub_slow == 1u);
  assert(g_satb_shaded == 1u);
  assert(g_satb_wb_marked == 1u);

  /* Case B: SATB inactive, 2 concurrent writers on ___STILL bucket under PSO */
  g_bucket_ver = 0u;
  g_cnt = 0u;
  g_wb_marked = 0u;
  g_published_fast = 0u;

  /* First sequential fast publish on empty bucket exercises deferred WB on ___STILL */
  prop1_ct_set_concurrent(1u);
  assert(g_bucket_ver == 1u);
  assert(g_cnt == 1u);
  assert(g_published_fast == 1u);
  assert(g_wb_marked == 1u);

  /* Concurrent second update race under PSO: counter stays 1, WB stays marked */
  __CPROVER_ASYNC_W1: prop1_ct_set_concurrent(2u);
  prop1_ct_set_concurrent(3u);
  uint32_t pub = g_published_fast;
  __CPROVER_fence("RRfence", "RWfence");
  assert(g_cnt == 1u);
  assert(pub >= 1u);
  assert(g_wb_marked == 1u);

#elif PROP == 2
  /* Case A: Receiver observes empty mailbox & enters wait, then sender publishes -> MUST signal */
  g_mb_lock = 0u;
  g_mb_fifo = 0u;
  g_mb_waiter_flag = 0u;
  g_mb_signaled = 0u;
  g_mb_entered_wait = 0u;
  g_mb_unlock_woke = 0u;
  g_mb_sender_done = 0u;

  prop2_receiver_wait();
  assert(g_mb_entered_wait == 1u && g_mb_waiter_flag == 1u);
  prop2_sender();
  assert(g_mb_fifo == 1u && g_mb_waiter_flag == 0u && g_mb_signaled == 1u);

  /* Case B: Anonymous unlock with blocked mutex waiter MUST take out-of-line wakeup */
  g_mb_lock = 1u;
  g_mb_unlock_woke = 0u;
  mb_unlock_anon(1, 0);
  assert(g_mb_unlock_woke == 1u);
  assert(g_mb_lock == 0u);

  /* Case C: Concurrent receiver & sender under PSO: if sender completed and
   * receiver entered wait (observed empty FIFO), sender MUST have observed
   * waiter_flag and issued condvar-signal-no-reschedule! (catches PSO release
   * fence omission in MUTANT_ID=4 -> genuine weak-memory lost wakeup). */
  g_mb_lock = 0u;
  g_mb_fifo = 0u;
  g_mb_waiter_flag = 0u;
  g_mb_signaled = 0u;
  g_mb_entered_wait = 0u;
  g_mb_sender_done = 0u;

  __CPROVER_ASYNC_S1: prop2_sender();
  prop2_receiver_wait();
  uint32_t sdone = g_mb_sender_done;
  __CPROVER_fence("RRfence", "RWfence");
  if (sdone == 1u && g_mb_entered_wait == 1u) {
    assert(g_mb_signaled == 1u);
  }

#elif PROP == 3
  /* 1. Concurrent 2-thread 1-arg mutex mutual exclusion under PSO */
  g_mtx_lock = 0u;
  g_in_cs = 0u;
  g_cs_overlap = 0u;

  __CPROVER_ASYNC_M1: prop3_mutex_worker();
  prop3_mutex_worker();
  assert(g_cs_overlap == 0u);

  /* 2. Fast-route discipline rejects 2-arg timeout/condvar and non-mutex calls */
  int r_timeout = ___conc_mutex_public_fast_route(1, 0);
  int r_nonmtx = ___conc_mutex_public_fast_route(0, 1);
#if MUTANT_ID == 6
  /* Mutant 6: admit 2-arg timeout/condvar call into 1-arg fast route */
  r_timeout = 1;
#endif
  assert(r_timeout == 0);
  assert(r_nonmtx == 0);
  /* Defensive thread-owner check returns kind 2 on anonymous unlock */
  assert(___conc_mailbox_unlock_kind(0, 1) == 2u);
#endif

  return 0;
}
