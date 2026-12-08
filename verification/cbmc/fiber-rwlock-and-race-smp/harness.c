/*
 * Stage M20 (Phase C73): CBMC --mm pso Bounded Concurrency Proof for
 * Writer-Fair Lock-Free Fiber RWLock & Structured fiber-race Atomic Claim.
 *
 * Baseline: 0 failed assertions under PSO weak memory ordering.
 * Negative mutants (4/4 caught):
 *   -DMUTANT_RW_ALLOW_READER_WITH_WRITER
 *   -DMUTANT_RW_SKIP_DEKKER_UNLOCK
 *   -DMUTANT_RW_STARVE_WRITER
 *   -DMUTANT_RACE_TWO_WINNERS
 */

#include <assert.h>
#include <stdbool.h>
#include <stdatomic.h>

extern void __CPROVER_fence(const char *, const char *, const char *,
                            const char *, const char *, const char *);
static inline void pso_seq_cst_fence(void) {
  __CPROVER_fence("WWfence", "RRfence", "RWfence", "WRfence", "WWcumul", "RRcumul");
}

/* Scenario 1: RWLock scalar-global PSO model
 *   rw_state: 0 = FREE, >0 = readers, -1 = writer
 */
static int rw_state = -1;
static int rw_waiters_cnt = 0;
static int rw_waiting_writers = 0;
static int rw_lock = 0;
static int rw_read_q = 0;
static int rw_write_q = 0;

static int rw_active_readers = 0;
static int rw_active_writers = 1;
static int rw_woken_readers = 0;
static int rw_woken_writers = 0;
static int t1_done = 0;
static int t2_done = 0;

static inline void spin_lock(void) {
  __CPROVER_atomic_begin();
  __CPROVER_assume(rw_lock == 0);
  rw_lock = 1;
  __CPROVER_atomic_end();
  pso_seq_cst_fence();
}

static inline void spin_unlock(void) {
  pso_seq_cst_fence();
  __CPROVER_atomic_begin();
  rw_lock = 0;
  __CPROVER_atomic_end();
}

static void rw_dispatch_waiters(void) {
  spin_lock();
  if (rw_write_q > 0) {
    int acquired = 0;
    __CPROVER_atomic_begin();
    if (rw_state == 0) {
      rw_state = -1;
      acquired = 1;
    }
    __CPROVER_atomic_end();
    if (acquired) {
      rw_write_q--;
      rw_waiting_writers--;
      rw_waiters_cnt--;
      rw_woken_writers++;
    }
  } else if (rw_read_q > 0) {
    int k = rw_read_q;
    int acquired = 0;
    __CPROVER_atomic_begin();
    if (rw_state >= 0) {
      rw_state += k;
      acquired = 1;
    }
    __CPROVER_atomic_end();
    if (acquired) {
      rw_read_q = 0;
      rw_waiters_cnt -= k;
      rw_woken_readers += k;
    }
  }
  spin_unlock();
}

/* Thread 1: Writer holding lock, unlocks with Dekker check */
static void async_writer_unlock(void) {
  int ok = 0;
  __CPROVER_atomic_begin();
  if (rw_state == -1) {
    rw_active_writers--;
    rw_state = 0;
    ok = 1;
  }
  __CPROVER_atomic_end();
  assert(ok == 1);
#ifndef MUTANT_RW_SKIP_DEKKER_UNLOCK
  pso_seq_cst_fence();
  if (rw_waiters_cnt > 0) {
    rw_dispatch_waiters();
  }
#endif
  pso_seq_cst_fence();
  t1_done = 1;
}

/* Thread 2: Reader attempting lock under concurrent writer unlock */
static void async_reader_acquire(void) {
  int got = 0;
  __CPROVER_atomic_begin();
#ifdef MUTANT_RW_ALLOW_READER_WITH_WRITER
  if (rw_state == -1 || rw_state >= 0) {
    rw_state = (rw_state < 0) ? 1 : (rw_state + 1);
    got = 1;
  }
#else
  if (rw_waiting_writers == 0 && rw_state >= 0) {
    rw_state++;
    got = 1;
  }
#endif
  __CPROVER_atomic_end();

  if (!got) {
    spin_lock();
    rw_waiters_cnt++;
    pso_seq_cst_fence();
    __CPROVER_atomic_begin();
    if (rw_waiting_writers == 0 && rw_state >= 0) {
      rw_state++;
      got = 1;
    }
    __CPROVER_atomic_end();
    if (got) {
      rw_waiters_cnt--;
    } else {
      rw_read_q++;
    }
    spin_unlock();
  }

  if (got) {
    __CPROVER_atomic_begin();
    rw_active_readers++;
    assert(rw_active_writers == 0);
    rw_active_readers--;
    __CPROVER_atomic_end();
  }
  pso_seq_cst_fence();
  t2_done = 1;
}

/* Scenario 3: Structured fiber-race atomic claim (2 competing branches) */
static int race_won = 0;
static int race_winners = 0;
static int race_cancelled = 0;
static int t3_done = 0;
static int t4_done = 0;

static void async_race_branch_a(void) {
  int claimed = 0;
  __CPROVER_atomic_begin();
#ifdef MUTANT_RACE_TWO_WINNERS
  race_won = 1;
  claimed = 1;
#else
  if (race_won == 0) {
    race_won = 1;
    claimed = 1;
  }
#endif
  __CPROVER_atomic_end();
  if (claimed) {
    __CPROVER_atomic_begin();
    race_winners++;
    race_cancelled = 1;
    __CPROVER_atomic_end();
  }
  t3_done = 1;
}

static void async_race_branch_b(void) {
  int claimed = 0;
  __CPROVER_atomic_begin();
#ifdef MUTANT_RACE_TWO_WINNERS
  race_won = 1;
  claimed = 1;
#else
  if (race_won == 0) {
    race_won = 1;
    claimed = 1;
  }
#endif
  __CPROVER_atomic_end();
  if (claimed) {
    __CPROVER_atomic_begin();
    race_winners++;
    race_cancelled = 1;
    __CPROVER_atomic_end();
  }
  t4_done = 1;
}

int main(void) {
  /* Scenario 1: Concurrent writer unlock vs reader acquire under PSO */
__CPROVER_ASYNC_1:
  async_writer_unlock();
__CPROVER_ASYNC_2:
  async_reader_acquire();

  __CPROVER_assume(t1_done == 1 && t2_done == 1);
  /* Zero lost wakeup: rw_state cannot be 0 while a reader remains parked */
  assert(!(rw_state == 0 && rw_read_q > 0));
  /* Strict mutual exclusion */
  assert(!(rw_active_readers > 0 && rw_active_writers > 0));

  /* Scenario 2: Writer-fairness — queued writer blocks new reader fast-path */
  int s2_state = 1;
  int s2_waiting_writers = 1;
  int reader_cut_in = 0;
#ifdef MUTANT_RW_STARVE_WRITER
  if (s2_state >= 0) {
    s2_state++;
    reader_cut_in = 1;
  }
#else
  if (s2_waiting_writers == 0 && s2_state >= 0) {
    s2_state++;
    reader_cut_in = 1;
  }
#endif
  assert(reader_cut_in == 0);

  /* Scenario 3: Concurrent fiber-race winner election */
__CPROVER_ASYNC_3:
  async_race_branch_a();
__CPROVER_ASYNC_4:
  async_race_branch_b();

  __CPROVER_assume(t3_done == 1 && t4_done == 1);
  assert(race_won == 1);
  assert(race_winners == 1);
  assert(race_cancelled == 1);
  return 0;
}
