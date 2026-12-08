/*
 * Stage M21 (Phase C74): CBMC --mm pso Bounded Concurrency Proof for
 * Fiber Condition Variable (5-State Unlock-Before-Park + Timeout) &
 * Lock-Free One-Shot Fiber Promise CAS Delivery.
 *
 * Baseline: 0 failed assertions under PSO weak memory ordering.
 * Negative mutants (4/4 caught):
 *   -DMUTANT_CV_UNLOCK_BEFORE_ENQUEUE
 *   -DMUTANT_CV_DOUBLE_WAKE_SIGNAL_TIMEOUT
 *   -DMUTANT_PROM_OVERWRITE_SECOND_DELIVER
 *   -DMUTANT_PROM_CLOSE_BEFORE_PUBLISH
 */

#include <assert.h>
#include <stdbool.h>

extern void __CPROVER_fence(const char *, const char *, const char *,
                            const char *, const char *, const char *);
static inline void pso_seq_cst_fence(void) {
  __CPROVER_fence("WWfence", "RRfence", "RWfence", "WRfence", "WWcumul", "RRcumul");
}

/* Scenario 1: Condvar unlock-before-park vs concurrent signaler */
static int cv_mtx = 1;       /* Waiter initially holds mutex */
static int cv_pred = 0;      /* Predicate initially false */
static int cv_enqueued = 0;  /* Entry enqueued on cv */
static int cv_state = 0;     /* 0=REG, 1=PARKED, 2=CLAIMED, 3=EARLY_SIG, 4=EARLY_TO */
static int cv_wakes = 0;
static int cv_waiter_done = 0;
static int cv_sig_done = 0;

static void async_cv_waiter(void) {
#ifdef MUTANT_CV_UNLOCK_BEFORE_ENQUEUE
  /* BUG: unlocks mutex BEFORE enqueueing entry on cv! */
  pso_seq_cst_fence();
  cv_mtx = 0;
  pso_seq_cst_fence();
  cv_enqueued = 1;
#else
  /* CORRECT: enqueue entry (state=0) BEFORE unlocking mutex */
  cv_enqueued = 1;
  pso_seq_cst_fence();
  cv_mtx = 0;
#endif
  pso_seq_cst_fence();

  /* Transition 0 -> 1 (PARKED); if 3 (EARLY_SIG), abort park cleanly */
  int parked = 0;
  __CPROVER_atomic_begin();
  if (cv_state == 0) {
    cv_state = 1;
    parked = 1;
  }
  __CPROVER_atomic_end();
  (void)parked;
  pso_seq_cst_fence();
  cv_waiter_done = 1;
}

static void async_cv_signaler(void) {
  /* Acquire mutex, set predicate, signal if waiter enqueued */
  __CPROVER_atomic_begin();
  __CPROVER_assume(cv_mtx == 0);
  cv_mtx = 1;
  __CPROVER_atomic_end();
  pso_seq_cst_fence();

  cv_pred = 1;
  pso_seq_cst_fence();

  if (cv_enqueued) {
    __CPROVER_atomic_begin();
    if (cv_state == 1) {
      cv_state = 2;
      cv_wakes++;
    } else if (cv_state == 0) {
      cv_state = 3;
    }
    __CPROVER_atomic_end();
  }

  pso_seq_cst_fence();
  cv_mtx = 0;
  pso_seq_cst_fence();
  cv_sig_done = 1;
}

/* Scenario 2: Signal vs Timeout race on already-PARKED condvar waiter */
static int r_state = 1; /* PARKED */
static int r_wakes = 0;
static int r_t1 = 0;
static int r_t2 = 0;

static void async_race_signal(void) {
  __CPROVER_atomic_begin();
#ifdef MUTANT_CV_DOUBLE_WAKE_SIGNAL_TIMEOUT
  r_state = 2;
  r_wakes++;
#else
  if (r_state == 1) {
    r_state = 2;
    r_wakes++;
  }
#endif
  __CPROVER_atomic_end();
  pso_seq_cst_fence();
  r_t1 = 1;
}

static void async_race_timeout(void) {
  __CPROVER_atomic_begin();
#ifdef MUTANT_CV_DOUBLE_WAKE_SIGNAL_TIMEOUT
  r_state = 2;
  r_wakes++;
#else
  if (r_state == 1) {
    r_state = 2;
    r_wakes++;
  }
#endif
  __CPROVER_atomic_end();
  pso_seq_cst_fence();
  r_t2 = 1;
}

/* Scenario 3: One-shot promise concurrent deliver vs deliver + reader */
static int p_state = 0; /* 0=PENDING, 1=WRITING, 2=OK */
static int p_val = 0;
static int p_writes = 0;
static int p_closed = 0;
static int p_t1 = 0;
static int p_t2 = 0;

static void deliver_impl(int v) {
  int won = 0;
  __CPROVER_atomic_begin();
#ifdef MUTANT_PROM_OVERWRITE_SECOND_DELIVER
  p_state = 1;
  won = 1;
#else
  if (p_state == 0) {
    p_state = 1;
    won = 1;
  }
#endif
  __CPROVER_atomic_end();

  if (won) {
#ifdef MUTANT_PROM_CLOSE_BEFORE_PUBLISH
    p_closed = 1;
    pso_seq_cst_fence();
    p_val = v;
    p_writes++;
    p_state = 2;
#else
    p_val = v;
    p_writes++;
    pso_seq_cst_fence();
    p_state = 2;
    pso_seq_cst_fence();
    p_closed = 1;
#endif
  }
}

static void async_prom_p1(void) {
  deliver_impl(11);
  pso_seq_cst_fence();
  p_t1 = 1;
}

static void async_prom_p2(void) {
  deliver_impl(22);
  pso_seq_cst_fence();
  p_t2 = 1;
}

static void async_prom_reader(void) {
  if (p_closed) {
    pso_seq_cst_fence();
    assert(p_state == 2);
    assert(p_val == 11 || p_val == 22);
  }
}

int main(void) {
  /* Scenario 1: Zero lost signal between condvar enqueue+unlock and signaler */
__CPROVER_ASYNC_1:
  async_cv_waiter();
__CPROVER_ASYNC_2:
  async_cv_signaler();

  __CPROVER_assume(cv_waiter_done == 1 && cv_sig_done == 1);
  /* Waiter CANNOT remain stuck PARKED (state==1) once signaler set pred=1! */
  assert(cv_state != 1);
  assert(cv_wakes <= 1);

  /* Scenario 2: Signal vs Timeout race wakes parked waiter strictly once */
__CPROVER_ASYNC_3:
  async_race_signal();
__CPROVER_ASYNC_4:
  async_race_timeout();

  __CPROVER_assume(r_t1 == 1 && r_t2 == 1);
  assert(r_state == 2);
  assert(r_wakes == 1);

  /* Scenario 3: One-shot promise single write & publish-before-close */
__CPROVER_ASYNC_5:
  async_prom_p1();
__CPROVER_ASYNC_6:
  async_prom_p2();
__CPROVER_ASYNC_7:
  async_prom_reader();

  __CPROVER_assume(p_t1 == 1 && p_t2 == 1);
  assert(p_writes == 1);
  assert(p_state == 2);
  assert(p_closed == 1);
  return 0;
}
