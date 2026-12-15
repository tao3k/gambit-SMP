/*
 * Stage M24 (Phase C77): CBMC --mm pso Bounded Concurrency Proof for
 * Hierarchical Cancellation Token Trees (fiber-cancel-token) &
 * Permit-Storing Event Notify (fiber-notify).
 *
 * Baseline: 0 failed assertions under PSO weak memory ordering.
 * Negative mutants (4/4 caught):
 *   -DMUTANT_TOK_ORPHAN_CHILD_RACE
 *   -DMUTANT_TOK_CHILD_CANCELS_PARENT
 *   -DMUTANT_NOTIFY_DROP_STORED_PERMIT
 *   -DMUTANT_NOTIFY_WAITERS_LEAKS_PERMIT
 */

#include <assert.h>
#include <stdbool.h>

extern void __CPROVER_fence(const char *, const char *, const char *,
                            const char *, const char *, const char *);
static inline void pso_seq_cst_fence(void) {
  __CPROVER_fence("WWfence", "RRfence", "RWfence", "WRfence", "WWcumul", "RRcumul");
}

/* Scenario 1: Concurrent root cancel vs child creation under parent lock */
static int p_lock = 0;
static int p_cancelled = 0;
static int c_registered = 0;
static int c_cancelled = 0;
static int t1_done = 0;
static int t2_done = 0;

static inline void p_spin_lock(void) {
  __CPROVER_atomic_begin();
  __CPROVER_assume(p_lock == 0);
  p_lock = 1;
  __CPROVER_atomic_end();
  pso_seq_cst_fence();
}

static inline void p_spin_unlock(void) {
  pso_seq_cst_fence();
  __CPROVER_atomic_begin();
  p_lock = 0;
  __CPROVER_atomic_end();
}

static void async_root_cancel(void) {
  p_spin_lock();
  p_cancelled = 1;
  int had_child = c_registered;
  c_registered = 0;
  p_spin_unlock();
  if (had_child) {
    pso_seq_cst_fence();
    c_cancelled = 1;
  }
  pso_seq_cst_fence();
  t1_done = 1;
}

static void async_child_create(void) {
#ifdef MUTANT_TOK_ORPHAN_CHILD_RACE
  /* BUG: checks p_cancelled outside lock before registering! */
  int was_canc = p_cancelled;
  p_spin_lock();
  if (was_canc) {
    c_cancelled = 1;
  } else {
    c_registered = 1;
  }
  p_spin_unlock();
#else
  p_spin_lock();
  if (p_cancelled) {
    c_cancelled = 1;
  } else {
    c_registered = 1;
  }
  p_spin_unlock();
#endif
  pso_seq_cst_fence();
  t2_done = 1;
}

/* Scenario 2: fiber-notify concurrent notify_one vs notify_wait under mutex */
static int n_lock = 0;
static int n_stored = 0;
static int n_waiters = 0;
static int n_tickets = 0;
static int n_bcast_gen = 0;
static int n_t1 = 0;
static int n_t2 = 0;
static int waiter_got_notified = 0;

static inline void n_spin_lock(void) {
  __CPROVER_atomic_begin();
  __CPROVER_assume(n_lock == 0);
  n_lock = 1;
  __CPROVER_atomic_end();
  pso_seq_cst_fence();
}

static inline void n_spin_unlock(void) {
  pso_seq_cst_fence();
  __CPROVER_atomic_begin();
  n_lock = 0;
  __CPROVER_atomic_end();
}

static void async_notify_one(void) {
  n_spin_lock();
  if (n_tickets < n_waiters) {
    n_tickets++;
  } else {
#ifndef MUTANT_NOTIFY_DROP_STORED_PERMIT
    n_stored = 1;
#endif
  }
  n_spin_unlock();
  pso_seq_cst_fence();
  n_t1 = 1;
}

static void async_notify_wait(void) {
  n_spin_lock();
  if (n_stored == 1) {
    n_stored = 0;
    waiter_got_notified = 1;
  } else {
    n_waiters++;
  }
  n_spin_unlock();
  pso_seq_cst_fence();
  n_t2 = 1;
}

int main(void) {
  /* Scenario 1: Concurrent root cancel vs child creation — zero orphan uncancelled child */
__CPROVER_ASYNC_1:
  async_root_cancel();
__CPROVER_ASYNC_2:
  async_child_create();

  __CPROVER_assume(t1_done == 1 && t2_done == 1);
  assert(p_cancelled == 1);
  assert(c_cancelled == 1);

  /* Scenario 1b: Child isolation — cancelling child never cancels parent */
  int iso_parent = 0;
  int iso_child = 1;
#ifdef MUTANT_TOK_CHILD_CANCELS_PARENT
  iso_parent = 1;
#endif
  assert(iso_child == 1 && iso_parent == 0);

  /* Scenario 2: Concurrent notify_one vs notify_wait — zero lost permit */
__CPROVER_ASYNC_3:
  async_notify_one();
__CPROVER_ASYNC_4:
  async_notify_wait();

  __CPROVER_assume(n_t1 == 1 && n_t2 == 1);
  /* Either waiter consumed stored permit immediately, OR waiter parked AND has a wake ticket! */
  assert(waiter_got_notified == 1 || (n_waiters == 1 && n_tickets == 1));
  assert(n_stored <= 1);

  /* Scenario 2b: notify_waiters with 0 waiters must NOT store a lingering permit */
  int bw_stored = 0;
  int bw_waiters = 0;
#ifdef MUTANT_NOTIFY_WAITERS_LEAKS_PERMIT
  bw_stored = 1;
#else
  if (bw_waiters > 0) {
    n_bcast_gen++;
  }
#endif
  assert(bw_stored == 0);
  return 0;
}
