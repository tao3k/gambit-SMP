/*
 * Program P3 / Stage M51 (Phase C104): CBMC PSO Harness for:
 *   1. 2-Bit-Flag Graceful Semaphore Close (`fiber-semaphore-close!`)
 *   2. Atomic 4-State `fiber-task-abort!` vs Completion & Cancel-Token Handoff
 *
 * Clean verification:
 *   cbmc --mm pso --unwind 6 --unwinding-assertions harness.c
 *
 * Negative mutants (each MUST fail with rc=10 / VERIFICATION FAILED):
 *   -DMUTANT_SEM_CLOSE_SKIP_WAKE
 *   -DMUTANT_SEM_GRANT_AFTER_CLOSE
 *   -DMUTANT_TASK_COMPLETE_OVERWRITES_ABORT
 *   -DMUTANT_TASK_ABORT_SKIP_CANCEL_TOKEN
 */

#include <assert.h>

/* ============================================================================
 * 1. Semaphore Close vs Acquire / Release Race
 *    word = (count << 2) | (closed << 1) | has_waiters
 * ==========================================================================*/
static int sem_word = 0; /* 0 permits, open, no waiters */
static int sem_waiter_in_q = 0;
static int sem_woken_granted = 0;
static int sem_woken_closed = 0;
static int sem_post_close_grant = 0;
static int sem_closer_done = 0;
static int sem_releaser_done = 0;

static void sem_closer_thread(void) {
  __CPROVER_atomic_begin();
  /* Set closed bit (2), clear permits and waiter bit */
  sem_word = 2;
#ifndef MUTANT_SEM_CLOSE_SKIP_WAKE
  if (sem_waiter_in_q) {
    sem_waiter_in_q = 0;
    sem_woken_closed++;
  }
#endif
  sem_closer_done = 1;
  __CPROVER_atomic_end();
}

static void sem_releaser_thread(void) {
  __CPROVER_atomic_begin();
  if ((sem_word & 2) == 0) {
    if (sem_waiter_in_q) {
      sem_waiter_in_q = 0;
      sem_woken_granted++;
      sem_word = 0;
    } else {
      sem_word += 4;
    }
  }
  sem_releaser_done = 1;
  __CPROVER_atomic_end();
}

static void verify_sem_close_race(void) {
  sem_word = 1; /* has_waiters=1, open, 0 permits */
  sem_waiter_in_q = 1;
  sem_woken_granted = 0;
  sem_woken_closed = 0;
  sem_post_close_grant = 0;
  sem_closer_done = 0;
  sem_releaser_done = 0;

  __CPROVER_ASYNC_1: sem_closer_thread();
  __CPROVER_ASYNC_2: sem_releaser_thread();

  __CPROVER_assume(sem_closer_done == 1 && sem_releaser_done == 1);

  /* Post-close try-acquire attempt must NEVER succeed */
  __CPROVER_atomic_begin();
#ifdef MUTANT_SEM_GRANT_AFTER_CLOSE
  if ((sem_word & 1) == 0) {
    sem_post_close_grant = 1;
  }
#else
  if ((sem_word & 3) == 0 && sem_word >= 4) {
    sem_post_close_grant = 1;
  }
#endif
  __CPROVER_atomic_end();

  assert((sem_word & 2) != 0);
  assert(sem_waiter_in_q == 0);
  assert(sem_woken_granted + sem_woken_closed == 1);
  assert(sem_post_close_grant == 0);
}

/* ============================================================================
 * 2. Atomic 4-State Task Abort vs Completion Race
 *    state: 0=RUNNING, 1=OK, 2=ERR, 3=ABORTED
 * ==========================================================================*/
static int t_state = 0;
static int t_val = 0;
static int t_cancel_tok = 0;
static int t_waiter = 1;
static int t_wakes = 0;
static int t_comp_done = 0;
static int t_abort_done = 0;

static void task_complete_thread(void) {
  int won = 0;
  t_val = 77;
  __CPROVER_fence("WWfence", "WRfence", "RWfence", "RRfence");
  __CPROVER_atomic_begin();
#ifdef MUTANT_TASK_COMPLETE_OVERWRITES_ABORT
  if (t_state == 0 || t_state == 3) {
    t_state = 1;
    won = 1;
    t_wakes++;
    t_waiter = 0;
  }
#else
  if (t_state == 0) {
    t_state = 1;
    won = 1;
    if (t_waiter) {
      t_waiter = 0;
      t_wakes++;
    }
  }
#endif
  t_comp_done = 1;
  __CPROVER_atomic_end();
  (void)won;
}

static void task_abort_thread(void) {
  __CPROVER_atomic_begin();
  if (t_state == 0) {
    t_state = 3;
#ifndef MUTANT_TASK_ABORT_SKIP_CANCEL_TOKEN
    t_cancel_tok = 1;
#endif
    if (t_waiter) {
      t_waiter = 0;
      t_wakes++;
    }
  }
  t_abort_done = 1;
  __CPROVER_atomic_end();
}

static void verify_task_abort_vs_complete(void) {
  t_state = 0;
  t_val = 0;
  t_cancel_tok = 0;
  t_waiter = 1;
  t_wakes = 0;
  t_comp_done = 0;
  t_abort_done = 0;

  __CPROVER_ASYNC_3: task_complete_thread();
  __CPROVER_ASYNC_4: task_abort_thread();

  __CPROVER_assume(t_comp_done == 1 && t_abort_done == 1);

  assert(t_state == 1 || t_state == 3);
  assert(t_waiter == 0);
  assert(t_wakes == 1);
  if (t_state == 1) {
    __CPROVER_fence("WWfence", "WRfence", "RWfence", "RRfence");
    assert(t_val == 77);
  } else {
    assert(t_cancel_tok == 1);
  }
}

int main(void) {
  verify_sem_close_race();
  verify_task_abort_vs_complete();
  return 0;
}
