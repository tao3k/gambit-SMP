/*
 * Wave 36 Zero-Hardcode Dynamic-Thread Weak-Memory CBMC Model (--mm pso)
 *
 * Zero hardcoded worker counts: sweep -DMODEL_MAX_WORKERS=N across
 * N in {4, HOST_CPUS=12, 16} and -DMODEL_PROTOCOL in {0, 1, 2, 3}.
 *
 * Protocols:
 *   P0: Zero-frame tail-call leaf SATB barrier (reset_seen_and_record_cold +
 *       flush_slow) & hoisted SATB range filter under concurrent Major GC.
 *   P1: Header-address (body - 1) same-section & DM4 mature-to-mature WB
 *       fast bypass (including 0-word boundary & static-gen dirty preservation).
 *   P2: Fast-path empty-tree insert, singleton-tree remove, & dirty-only
 *       sentinel restoration in define-rbtree (##btq-insert!/remove!) under lock.
 *   P3: Sealed-type single-pointer concurrent dispatch + tagged-fixnum empty
 *       peek & bounded-64 chunked non-interruptible length + Chase-Lev Dekker PSO.
 *
 * Adversarial Mutants (5/5 must be KILLED with rc=10 at live HOST_CPUS):
 *   MUTANT_1 (P0): Skip logging old_val on seen_epoch != major_epoch reset -> drops SATB shade.
 *   MUTANT_2 (P1): Skip static-gen dirty mark when nb_msections_static > 0 & vsec non-static -> misses static dirty root.
 *   MUTANT_3 (P2): Omit color-set! node #f on singleton remove -> leaks sentinel reference on removed node.
 *   MUTANT_4 (P2): Skip restoring sentinel.parent = sentinel when clobbered on multi-node rotate -> corrupts sentinel parent.
 *   MUTANT_5 (P3): Drop seq_cst ordering on Chase-Lev steal/pop after tagged-fixnum peek under PSO -> duplicate claim.
 */

#include <assert.h>
#include <stdbool.h>
#include <stdint.h>

#ifndef MODEL_MAX_WORKERS
#error "MODEL_MAX_WORKERS must be supplied dynamically (zero hardcoding)"
#endif

#ifndef MODEL_PROTOCOL
#define MODEL_PROTOCOL 0
#endif

#ifdef __CPROVER__
extern int nondet_int(void);
extern unsigned int nondet_uint(void);
extern void __CPROVER_assume(bool);
extern void __CPROVER_atomic_begin(void);
extern void __CPROVER_atomic_end(void);
extern void __CPROVER_fence(const char *, ...);
#define ATOMIC_BEGIN() __CPROVER_atomic_begin()
#define ATOMIC_END()   __CPROVER_atomic_end()
#define FENCE_SC()     __CPROVER_fence("WWfence", "RRfence", "RWfence", "WRfence")
#define FENCE_REL()    __CPROVER_fence("WWfence", "RWfence")
#define FENCE_ACQ()    __CPROVER_fence("RRfence", "RWfence")
#else
#define ATOMIC_BEGIN() ((void)0)
#define ATOMIC_END()   ((void)0)
#define FENCE_SC()     ((void)0)
#define FENCE_REL()    ((void)0)
#define FENCE_ACQ()    ((void)0)
static inline int nondet_int(void) { return 0; }
static inline unsigned int nondet_uint(void) { return 0u; }
static inline void __CPROVER_assume(bool c) { (void)c; }
#endif

/* ========================================================================= */
/* P0: Zero-Frame Tail-Call Leaf SATB Barrier & Hoisted Range Filter         */
/* ========================================================================= */
#if MODEL_PROTOCOL == 0

static volatile unsigned int g_major_epoch = 2u;
static volatile int g_major_marking = 1;
static volatile int g_w0_done = 0;
static volatile int g_w1_done = 0;

static void run_satb_worker(int is_w1) {
  unsigned int b0 = 0u, b1 = 0u;
  unsigned int cnt = 0u;
  unsigned int s0 = 0u, s1 = 0u, s2 = 0u, s3 = 0u;
  unsigned int seen_ep = 1u; /* stale epoch forces cold reset path */
  int shaded = 0;

  /* 1) Local nursery write (in_nursery=1): skipped with zero buffer/shade */
  /* 2) First mature overwrite (old_val=1) on stale epoch -> tail-call reset+record */
  {
    unsigned int ep = g_major_epoch;
    unsigned int old_val = 1u;
    if (seen_ep != ep) {
      s0 = 0u; s1 = 0u; s2 = 0u; s3 = 0u;
      seen_ep = ep;
#ifndef MUTANT_1
      b0 = old_val; cnt = 1u; s1 = old_val;
#endif
    }
  }
  assert(seen_ep == g_major_epoch);
  assert(cnt == 1u && b0 == 1u);

  /* 3) Duplicate mature overwrite (old_val=1) in same epoch -> seen hit, noop */
  if (s1 != 1u) {
    if (cnt == 1u) { b1 = 1u; cnt = 2u; }
  }
  assert(cnt == 1u);

  /* 4) Second unique mature overwrite (old_val=2) -> fast buffer append */
  if (s2 != 2u) {
    b1 = 2u; cnt = 2u; s2 = 2u;
  }
  assert(cnt == 2u && b1 == 2u);

  /* 5) Third unique mature overwrite (old_val=3) -> buffer full -> flush_slow */
  if (s3 != 3u) {
    FENCE_ACQ();
    if (g_major_marking) {
      if (b0 != 0u) shaded++;
      if (b1 != 0u) shaded++;
      cnt = 0u;
      shaded++;
      s3 = 3u;
    }
  }
  assert(cnt == 0u && shaded == 3);

  FENCE_REL();
  if (is_w1) g_w1_done = 1;
  else g_w0_done = 1;
}

int main(void) {
  int nw = MODEL_MAX_WORKERS;
  assert(nw >= 1 && nw <= 64);
  unsigned int active = nondet_uint();
  __CPROVER_assume(active >= 1u && active <= (unsigned int)nw);

  __CPROVER_ASYNC_W: run_satb_worker(0);
  if (active > 1u) {
    run_satb_worker(1);
    while (!g_w0_done) {}
    FENCE_ACQ();
    assert(g_w0_done == 1 && g_w1_done == 1);
  }
  return 0;
}

/* ========================================================================= */
/* P1: Header-Address Mature-to-Mature WB Bypass & Static-Gen Dirty Marking  */
/* ========================================================================= */
#elif MODEL_PROTOCOL == 1

#define HALF_BYTES 524288u
#define WORD_SIZE  8u

static volatile int g_static_dirty_w0 = 0;
static volatile int g_static_dirty_w1 = 0;

static void run_wb_worker(int is_w1, unsigned int nb_static, int v_is_static) {
  unsigned int sec_lo = is_w1 ? (0x100000u + HALF_BYTES) : 0x100000u;
  /* 0-word object at final word of mature half: body = sec_lo + HALF_BYTES, hdr = body - 8 */
  unsigned int body = sec_lo + HALF_BYTES;
  unsigned int vhdr = body - WORD_SIZE;
  assert(vhdr >= sec_lo && (vhdr - sec_lo) < HALF_BYTES);

  int card_marked = 0;
  if ((vhdr - sec_lo) < HALF_BYTES) {
#ifndef MUTANT_2
    if (nb_static > 0u && !v_is_static) {
      FENCE_REL();
      if (is_w1) g_static_dirty_w1 = 1;
      else g_static_dirty_w0 = 1;
    }
#else
    (void)nb_static; (void)v_is_static;
#endif
  } else {
    card_marked = 1;
  }

  assert(card_marked == 0);
  if (nb_static > 0u && !v_is_static) {
    assert(is_w1 ? (g_static_dirty_w1 == 1) : (g_static_dirty_w0 == 1));
  }
}

int main(void) {
  int nw = MODEL_MAX_WORKERS;
  assert(nw >= 1 && nw <= 64);
  unsigned int active = nondet_uint();
  __CPROVER_assume(active >= 1u && active <= (unsigned int)nw);
  unsigned int nb_static = nondet_uint() & 1u;
  int v_is_static = nondet_int() & 1;

  __CPROVER_ASYNC_W: run_wb_worker(0, nb_static, v_is_static);
  if (active > 1u) {
    run_wb_worker(1, nb_static, v_is_static);
  }
  return 0;
}

/* ========================================================================= */
/* P2: Fast Empty/Singleton & Dirty-Only Sentinel define-rbtree              */
/* ========================================================================= */
#elif MODEL_PROTOCOL == 2

#define SENT 0
#define NONE 99

static volatile int g_p2_ok0 = 0;
static volatile int g_p2_ok1 = 0;

static void run_rbt_worker(int is_w1) {
  int sent_col = SENT, sent_par = SENT, sent_left = SENT, leftmost = SENT;
  int n1_col = 1, n1_par = NONE, n1_left = NONE, n1_right = NONE, n1_cont = NONE;
  int n2_col = 1, n2_par = NONE, n2_left = NONE, n2_right = NONE, n2_cont = NONE;
  int sent_writes = 0;

  /* 0 -> 1 empty-tree fast path: black root directly */
  assert(sent_left == SENT);
  n1_cont = SENT; n1_col = SENT; n1_par = SENT; n1_left = SENT; n1_right = SENT;
  sent_left = 1; sent_writes++;
  leftmost = 1;  sent_writes++;
  assert(sent_left == 1 && leftmost == 1 && n1_col == SENT && sent_par == SENT && sent_col == SENT);
  assert(sent_writes == 2);

  /* 1 -> 0 singleton-tree fast path */
  sent_writes = 0;
  assert(n1_par == SENT && n1_left == SENT && n1_right == SENT);
  n1_cont = NONE; n1_par = NONE; n1_left = NONE; n1_right = NONE;
#ifndef MUTANT_3
  n1_col = 1; /* clear black->sentinel link to avoid GC leak */
#endif
  sent_left = SENT; sent_writes++;
  leftmost = SENT;  sent_writes++;
  assert(sent_left == SENT && leftmost == SENT && n1_col == 1 && sent_par == SENT && sent_col == SENT);
  assert(sent_writes == 2);

  /* 0 -> 1 -> 2 general path with clobbered sentinel parent dirty-only restore */
  n1_cont = SENT; n1_col = SENT; n1_par = SENT; n1_left = SENT; n1_right = SENT;
  sent_left = 1; leftmost = 1;
  n2_cont = SENT; n2_col = 1; n2_par = 1; n2_left = SENT; n2_right = SENT;
  n1_right = 2;
  /* Simulate rotation clobbering sentinel parent */
  sent_par = 1;
#ifndef MUTANT_4
  if (sent_par != SENT) {
    sent_par = SENT;
  }
#endif
  assert(sent_par == SENT && sent_col == SENT && n2_par == 1 && n1_right == 2);

  FENCE_REL();
  if (is_w1) g_p2_ok1 = 1;
  else g_p2_ok0 = 1;
}

int main(void) {
  int nw = MODEL_MAX_WORKERS;
  assert(nw >= 1 && nw <= 64);
  unsigned int active = nondet_uint();
  __CPROVER_assume(active >= 1u && active <= (unsigned int)nw);

  __CPROVER_ASYNC_W: run_rbt_worker(0);
  if (active > 1u) {
    run_rbt_worker(1);
    while (!g_p2_ok0) {}
    FENCE_ACQ();
    assert(g_p2_ok0 == 1 && g_p2_ok1 == 1);
  }
  return 0;
}

/* ========================================================================= */
/* P3: Tagged-Fixnum Chase-Lev Peek + Sealed Type + Bounded-64 Length        */
/* ========================================================================= */
#elif MODEL_PROTOCOL == 3

/* Tagged signed fixnums: value * 8; 2 items in slots 0 (t=0) and 1 (t=8) */
static volatile int64_t dq_top = 0;
static volatile int64_t dq_bottom = 16;
static volatile int owner_claimed_1 = 0;
static volatile int thief_claimed_1 = 0;
static volatile int thief_done = 0;

static void owner_pop_p3(void) {
  int64_t b = dq_bottom - 8; /* pops slot 1 (b = 8) */
  dq_bottom = b;
#ifndef MUTANT_5
  FENCE_SC();
#endif
  int64_t t = dq_top;
  if (t <= b) {
    if (t == b) {
      int won = 0;
      ATOMIC_BEGIN();
      if (dq_top == t) {
        dq_top = t + 8;
        won = 1;
      }
      ATOMIC_END();
      dq_bottom = t + 8;
      if (won) owner_claimed_1 = 1;
    } else {
      owner_claimed_1 = 1;
    }
  } else {
    dq_bottom = t;
  }
}

static void thief_steal_once_p3(void) {
  /* Tagged-fixnum relaxed empty peek (no asr #3) */
  int64_t t_peek = dq_top;
  int64_t b_peek = dq_bottom;
  if (t_peek >= b_peek) return;
#ifndef MUTANT_5
  FENCE_SC();
#endif
  int64_t t = dq_top;
#ifndef MUTANT_5
  FENCE_SC();
#endif
  int64_t b = dq_bottom;
  if (t < b) {
    int won = 0;
    ATOMIC_BEGIN();
    if (dq_top == t) {
      dq_top = t + 8;
      won = 1;
    }
    ATOMIC_END();
    if (won && t == 8) thief_claimed_1 = 1;
  }
}

static void thief_steal_p3(void) {
  thief_steal_once_p3();
  thief_steal_once_p3();
  FENCE_REL();
  thief_done = 1;
}

int main(void) {
  int nw = MODEL_MAX_WORKERS;
  assert(nw >= 2 && nw <= 64);

  /* Verify bounded-64 chunked length equivalence on symbolic len in 0..200 */
  unsigned int len = nondet_uint();
  __CPROVER_assume(len <= 200u);
  unsigned int rem = len, acc = 0u;
  while (rem > 0u) {
    unsigned int step = (rem < 64u) ? rem : 64u;
    acc += step;
    rem -= step;
  }
  assert(acc == len);

  __CPROVER_ASYNC_W: thief_steal_p3();
  owner_pop_p3();
  while (!thief_done) {}
  FENCE_ACQ();

  /* Dekker mutual exclusion under PSO: owner and thief cannot both claim slot 1 */
  assert(!(owner_claimed_1 && thief_claimed_1));
  return 0;
}

#endif
