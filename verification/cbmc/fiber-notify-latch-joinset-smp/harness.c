/*
 * Stage M30 (Phase C83) CBMC PSO Memory-Model Verification Harness:
 *   S1: Lock-Free Single-Word 3-State `fiber-notify` (0=EMPTY, 1=NOTIFIED, 2=WAITING)
 *       - True concurrent PSO waiter park vs notify_one + timeout vs notify_one CAS
 *   S2: Lazy `done-ch` + Direct Single-Waiter `fiber-latch`
 *       - True concurrent PSO countdown vs single-waiter park + late channel close
 *   S3: Structured Dynamic `fiber-join-set`
 *       - Spawn + async completion push + abort-all! zero-orphan drain
 *
 * Negative mutants (must fail assertion when enabled):
 *   -DMUTANT_NOTIFY_FAST_OVERWRITES_WAITING
 *   -DMUTANT_NOTIFY_TIMEOUT_DROPS_PERMIT
 *   -DMUTANT_LATCH_LATE_CH_NOT_CLOSED
 *   -DMUTANT_JOINSET_ABORT_SKIPS_ACTIVE
 */

#include <assert.h>
#include <stdint.h>

static inline void fence_acq(void) { __CPROVER_fence("RRfence", "RWfence"); }
static inline void fence_rel(void) { __CPROVER_fence("WWfence", "RWfence"); }
static inline void fence_seq(void) { __CPROVER_fence("WWfence", "RRfence", "RWfence", "WRfence"); }

/* === S1: 3-state lock-free fiber-notify === */
static int n_state = 0;      /* 0=EMPTY, 1=NOTIFIED, 2=WAITING */
static int n_lock = 0;
static int n_q_present = 0;  /* 1 waiter node in queue */
static int n_ent_state = 0;  /* 0=WAITING, 1=SIGNALLED, 2=TIMED_OUT */
static int n_woken_sig = 0;
static int n_woken_to = 0;

static void n_spin_lock(void) {
  int got = 0;
  __CPROVER_atomic_begin();
  if (n_lock == 0) { n_lock = 1; got = 1; }
  __CPROVER_atomic_end();
  __CPROVER_assume(got == 1);
  fence_acq();
}

static void n_spin_unlock(void) {
  fence_rel();
  __CPROVER_atomic_begin();
  n_lock = 0;
  __CPROVER_atomic_end();
}

static void s1_waiter_park(void) {
  int won = 0;
  __CPROVER_atomic_begin();
  if (n_state == 1) { n_state = 0; won = 1; }
  __CPROVER_atomic_end();
  if (won) {
    fence_acq();
    n_woken_sig = 1;
    return;
  }
  n_spin_lock();
  int consumed = 0;
  __CPROVER_atomic_begin();
  if (n_state == 1) {
    n_state = 0;
    consumed = 1;
  } else if (n_state == 0) {
    n_state = 2;
  }
  __CPROVER_atomic_end();
  if (consumed) {
    n_spin_unlock();
    n_woken_sig = 1;
    return;
  }
  n_ent_state = 0;
  n_q_present = 1;
  n_spin_unlock();
}

static void s1_notify_one(void) {
#ifdef MUTANT_NOTIFY_FAST_OVERWRITES_WAITING
  __CPROVER_atomic_begin();
  n_state = 1;
  __CPROVER_atomic_end();
  return;
#endif
  int fast_done = 0;
  __CPROVER_atomic_begin();
  if (n_state == 1) {
    fast_done = 1;
  } else if (n_state == 0) {
    n_state = 1;
    fast_done = 1;
  }
  __CPROVER_atomic_end();
  if (fast_done) {
    fence_rel();
    return;
  }
  n_spin_lock();
  int woke = 0;
  if (n_q_present) {
    n_q_present = 0;
    int claim = 0;
    __CPROVER_atomic_begin();
    if (n_ent_state == 0) { n_ent_state = 1; claim = 1; }
    __CPROVER_atomic_end();
    if (claim) {
      woke = 1;
      __CPROVER_atomic_begin();
      n_state = 0;
      __CPROVER_atomic_end();
    } else {
#ifndef MUTANT_NOTIFY_TIMEOUT_DROPS_PERMIT
      __CPROVER_atomic_begin();
      n_state = 1;
      __CPROVER_atomic_end();
#else
      __CPROVER_atomic_begin();
      n_state = 0;
      __CPROVER_atomic_end();
#endif
    }
  } else {
    __CPROVER_atomic_begin();
    n_state = 1;
    __CPROVER_atomic_end();
  }
  n_spin_unlock();
  if (woke) {
    fence_rel();
    n_woken_sig = 1;
  }
}

static void s1_timeout_fire(void) {
  int claim = 0;
  __CPROVER_atomic_begin();
  if (n_ent_state == 0) { n_ent_state = 2; claim = 1; }
  __CPROVER_atomic_end();
  if (claim) {
    n_spin_lock();
    if (n_q_present) {
      n_q_present = 0;
      __CPROVER_atomic_begin();
      if (n_state == 2) n_state = 0;
      __CPROVER_atomic_end();
    }
    n_spin_unlock();
    fence_rel();
    n_woken_to = 1;
  }
}

/* === S2: Lazy done-ch + single-waiter fiber-latch === */
static int l_count = 1;
static int l_lock = 0;
static int l_waiter_fk = 0;
static int l_done_ch = 0;
static int l_ch_closed = 0;
static int l_w1_woken = 0;

static void l_spin_lock(void) {
  int got = 0;
  __CPROVER_atomic_begin();
  if (l_lock == 0) { l_lock = 1; got = 1; }
  __CPROVER_atomic_end();
  __CPROVER_assume(got == 1);
  fence_acq();
}

static void l_spin_unlock(void) {
  fence_rel();
  __CPROVER_atomic_begin();
  l_lock = 0;
  __CPROVER_atomic_end();
}

static void s2_countdown(void) {
  int crossed = 0;
  __CPROVER_atomic_begin();
  if (l_count > 0) {
    l_count -= 1;
    if (l_count == 0) crossed = 1;
  }
  __CPROVER_atomic_end();
  fence_seq();
  if (crossed) {
    l_spin_lock();
    int wfk = l_waiter_fk;
    l_waiter_fk = 0;
    int ch = l_done_ch;
    l_spin_unlock();
    if (wfk) l_w1_woken = 1;
    if (ch) l_ch_closed = 1;
  }
}

static void s2_waiter1_park(void) {
  l_spin_lock();
  if (l_count == 0) {
    l_spin_unlock();
    l_w1_woken = 1;
    return;
  }
  l_waiter_fk = 1;
  l_spin_unlock();
}

static void s2_late_channel_materialize(void) {
  l_spin_lock();
  if (!l_done_ch) l_done_ch = 1;
  int done = (l_count == 0);
  l_spin_unlock();
#ifndef MUTANT_LATCH_LATE_CH_NOT_CLOSED
  if (done) l_ch_closed = 1;
#endif
}

/* === S3: Structured fiber-join-set === */
static int js_lock = 0;
static int js_pending = 2;
static int js_active = 2;
static int js_done_q = 0;
static int js_joined = 0;
static int js_cancelled = 0;

static void js_spin_lock(void) {
  int got = 0;
  __CPROVER_atomic_begin();
  if (js_lock == 0) { js_lock = 1; got = 1; }
  __CPROVER_atomic_end();
  __CPROVER_assume(got == 1);
  fence_acq();
}

static void js_spin_unlock(void) {
  fence_rel();
  __CPROVER_atomic_begin();
  js_lock = 0;
  __CPROVER_atomic_end();
}

static void s3_task_finish(void) {
  js_spin_lock();
  js_active -= 1;
  js_done_q += 1;
  js_spin_unlock();
}

static void s3_abort_drain_one(void) {
  js_spin_lock();
  if (js_done_q > 0) {
    js_done_q -= 1;
    js_pending -= 1;
    js_joined += 1;
  }
  js_spin_unlock();
}

/* === Concurrent PSO thread wrappers === */
static int pso_s1_t1_done = 0;
static int pso_s1_t2_done = 0;

static void pso_s1_thread_waiter(void) {
  s1_waiter_park();
  fence_rel();
  pso_s1_t1_done = 1;
}

static void pso_s1_thread_notifier(void) {
  s1_notify_one();
  fence_rel();
  pso_s1_t2_done = 1;
}

static int pso_s2_t1_done = 0;
static int pso_s2_t2_done = 0;

static void pso_s2_thread_waiter(void) {
  s2_waiter1_park();
  fence_rel();
  pso_s2_t1_done = 1;
}

static void pso_s2_thread_countdown(void) {
  s2_countdown();
  fence_rel();
  pso_s2_t2_done = 1;
}

static int pso_s1b_t1_done = 0;
static int pso_s1b_t2_done = 0;

static void pso_s1b_thread_timeout(void) {
  s1_timeout_fire();
  fence_rel();
  pso_s1b_t1_done = 1;
}

static void pso_s1b_thread_notifier(void) {
  s1_notify_one();
  fence_rel();
  pso_s1b_t2_done = 1;
}

int main(void) {
  /* --- S1a: True concurrent PSO race between waiter park and notify_one --- */
  __CPROVER_ASYNC_1: pso_s1_thread_waiter();
  __CPROVER_ASYNC_2: pso_s1_thread_notifier();
  __CPROVER_assume(pso_s1_t1_done == 1 && pso_s1_t2_done == 1);
  fence_acq();
  assert(n_woken_sig == 1);
  assert(n_state == 0);
  assert(n_q_present == 0);

  /* --- S1b: True concurrent PSO race between timeout_fire and notify_one --- */
  n_state = 0; n_lock = 0; n_q_present = 0; n_ent_state = 0; n_woken_sig = 0; n_woken_to = 0;
  s1_waiter_park();
  __CPROVER_ASYNC_5: pso_s1b_thread_timeout();
  __CPROVER_ASYNC_6: pso_s1b_thread_notifier();
  __CPROVER_assume(pso_s1b_t1_done == 1 && pso_s1b_t2_done == 1);
  fence_acq();
  assert((n_woken_sig + n_woken_to) == 1);
  if (n_woken_to == 1) {
    assert(n_state == 1);
  } else {
    assert(n_state == 0);
  }

  /* --- S2: True concurrent PSO race between latch countdown & single-waiter park + late channel --- */
  __CPROVER_ASYNC_3: pso_s2_thread_waiter();
  __CPROVER_ASYNC_4: pso_s2_thread_countdown();
  __CPROVER_assume(pso_s2_t1_done == 1 && pso_s2_t2_done == 1);
  fence_acq();
  s2_late_channel_materialize();
  assert(l_count == 0);
  assert(l_w1_woken == 1);
  assert(l_done_ch == 1);
  assert(l_ch_closed == 1);
  assert(l_waiter_fk == 0);

  /* --- S3: Structured fiber-join-set abort-all! zero-orphan drain --- */
  js_cancelled = 1;
  s3_task_finish();
  s3_abort_drain_one();
#ifndef MUTANT_JOINSET_ABORT_SKIPS_ACTIVE
  s3_task_finish();
  s3_abort_drain_one();
#endif
  assert(js_pending == 0);
  assert(js_active == 0);
  assert(js_done_q == 0);
  assert(js_joined == 2);

  return 0;
}
