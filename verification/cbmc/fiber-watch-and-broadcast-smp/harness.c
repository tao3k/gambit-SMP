/*
 * Stage M23 (Phase C76): CBMC --mm pso Bounded Concurrency Proof for
 * Reactive State Watch (fiber-watch) & Bounded Pub/Sub Broadcast (fiber-broadcast).
 *
 * Baseline: 0 failed assertions under PSO weak memory ordering.
 * Negative mutants (4/4 caught):
 *   -DMUTANT_WATCH_EOF_BEFORE_UNSEEN
 *   -DMUTANT_WATCH_SEND_AFTER_CLOSE
 *   -DMUTANT_BC_SKIP_LAG_CLAMP
 *   -DMUTANT_BC_EOF_WITH_UNREAD
 */

#include <assert.h>
#include <stdbool.h>

extern void __CPROVER_fence(const char *, const char *, const char *,
                            const char *, const char *, const char *);
static inline void pso_seq_cst_fence(void) {
  __CPROVER_fence("WWfence", "RRfence", "RWfence", "WRfence", "WWcumul", "RRcumul");
}

/* Scenario 1: fiber-watch producer send+close vs subscriber changed! */
static int w_lock = 0;
static int w_ver = 0;
static int w_val = 10;
static int w_closed = 0;
static int w_t1 = 0;
static int w_t2 = 0;
static int w_sub_seen_val = 0;
static int w_sub_saw_update = 0;
static int w_sub_saw_eof = 0;

static inline void w_spin_lock(void) {
  __CPROVER_atomic_begin();
  __CPROVER_assume(w_lock == 0);
  w_lock = 1;
  __CPROVER_atomic_end();
  pso_seq_cst_fence();
}

static inline void w_spin_unlock(void) {
  pso_seq_cst_fence();
  __CPROVER_atomic_begin();
  w_lock = 0;
  __CPROVER_atomic_end();
}

static void async_watch_producer(void) {
  w_spin_lock();
  if (!w_closed) {
    w_val = 99;
    w_ver++;
  }
  w_closed = 1;
#ifdef MUTANT_WATCH_SEND_AFTER_CLOSE
  w_ver++;
  w_val = 123;
#endif
  w_spin_unlock();
  pso_seq_cst_fence();
  w_t1 = 1;
}

static void async_watch_subscriber(void) {
  int seen = 0;
  for (int it = 0; it < 2; it++) {
    w_spin_lock();
#ifdef MUTANT_WATCH_EOF_BEFORE_UNSEEN
    if (w_closed) {
      w_sub_saw_eof = 1;
      w_spin_unlock();
      break;
    } else if (w_ver > seen) {
      seen = w_ver;
      w_sub_seen_val = w_val;
      w_sub_saw_update = 1;
    }
#else
    if (w_ver > seen) {
      seen = w_ver;
      w_sub_seen_val = w_val;
      w_sub_saw_update = 1;
    } else if (w_closed) {
      w_sub_saw_eof = 1;
      w_spin_unlock();
      break;
    }
#endif
    w_spin_unlock();
  }
  pso_seq_cst_fence();
  w_t2 = 1;
}

/* Scenario 2: Bounded broadcast ring (cap = 2, scalar globals), 4 sends + close */
#define BC_CAP 2
static int bc_slot0 = 0;
static int bc_slot1 = 0;
static int bc_tail = 0;
static int bc_closed = 0;
static int sub_next = 0;
static int sub_lagged = 0;
static int sub_out = 0;

static void bc_push(int v) {
  if ((bc_tail % BC_CAP) == 0) {
    bc_slot0 = v;
  } else {
    bc_slot1 = v;
  }
  bc_tail++;
}

static int bc_recv_step(void) {
  int oldest = (bc_tail > BC_CAP) ? (bc_tail - BC_CAP) : 0;
#ifndef MUTANT_BC_SKIP_LAG_CLAMP
  if (sub_next < oldest) {
    sub_lagged += (oldest - sub_next);
    sub_next = oldest;
  }
#endif
#ifdef MUTANT_BC_EOF_WITH_UNREAD
  if (bc_closed) {
    return 0; /* BUG: EOF before draining retained items */
  }
#endif
  if (sub_next < bc_tail) {
    assert(sub_next >= oldest);
    sub_out = ((sub_next % BC_CAP) == 0) ? bc_slot0 : bc_slot1;
    sub_next++;
    return 1;
  }
  if (bc_closed) {
    return 0; /* EOF */
  }
  return -1; /* empty */
}

int main(void) {
  /* Scenario 1: Concurrent watch send+close vs subscriber */
__CPROVER_ASYNC_1:
  async_watch_producer();
__CPROVER_ASYNC_2:
  async_watch_subscriber();

  __CPROVER_assume(w_t1 == 1 && w_t2 == 1);
  assert(w_ver == 1);
  assert(w_val == 99);
  if (w_sub_saw_eof) {
    assert(w_sub_saw_update == 1);
    assert(w_sub_seen_val == 99);
  }

  /* Scenario 2: Bounded broadcast ring lag clamping & pre-close drain */
  bc_push(100);
  bc_push(101);
  bc_push(102);
  bc_push(103);
  bc_closed = 1;

  int r1 = bc_recv_step();
  int v1 = sub_out;
  int r2 = bc_recv_step();
  int v2 = sub_out;
  int r3 = bc_recv_step();

  assert(r1 == 1 && v1 == 102);
  assert(r2 == 1 && v2 == 103);
  assert(r3 == 0);
  assert(sub_lagged == 2);
  assert(sub_next == 4);
  return 0;
}
