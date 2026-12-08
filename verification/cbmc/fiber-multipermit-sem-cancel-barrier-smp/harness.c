/*
 * Stage M33 (Phase C86) CBMC PSO Memory-Model Verification Harness:
 *   S1: FIFO Multi-Permit `fiber-semaphore` with Banked Permits
 *       - True concurrent PSO race: W0(need=3) parks & banks vs release(1)
 *       - Zero fast-path cutting ahead of parked large waiter + exact permit conservation
 *   S2: Direct Single-Waiter `fiber-cancel-token`
 *       - True concurrent PSO race: single-waiter park vs cancel + late channel close
 *   S3: Leader Zero-Capture `fiber-barrier`
 *       - 2-party concurrent arrival: exact single leader election + generation advance
 *
 * Negative mutants (must fail assertion when enabled):
 *   -DMUTANT_SEM_ALLOW_CUTTER_WITH_WAITBIT
 *   -DMUTANT_SEM_DROP_BANKED_PERMITS
 *   -DMUTANT_TOK_LATE_CH_NOT_CLOSED
 *   -DMUTANT_BAR_TWO_LEADERS
 */

#include <assert.h>
#include <stdint.h>

static inline void fence_acq(void) { __CPROVER_fence("RRfence", "RWfence"); }
static inline void fence_rel(void) { __CPROVER_fence("WWfence", "RWfence"); }
static inline void fence_seq(void) { __CPROVER_fence("WWfence", "RRfence", "RWfence", "WRfence"); }

/* === S1: FIFO Multi-Permit Semaphore (total=4, initially avail=2, held=2) === */
static int s_word = (2 << 1); /* (avail << 1) | has_waiters */
static int s_lock = 0;
static int s_banked = 0;
static int s_w0_parked = 0;
static int s_w0_got = 0;
static int s_held = 2;
static int s1_t1_done = 0;
static int s1_t2_done = 0;

static void s_spin_lock(void) {
  int got = 0;
  __CPROVER_atomic_begin();
  if (s_lock == 0) { s_lock = 1; got = 1; }
  __CPROVER_atomic_end();
  __CPROVER_assume(got == 1);
  fence_acq();
}

static void s_spin_unlock(void) {
  fence_rel();
  __CPROVER_atomic_begin();
  s_lock = 0;
  __CPROVER_atomic_end();
}

static int s1_try_acquire(int count) {
  int won = 0;
  __CPROVER_atomic_begin();
  int w = s_word;
#ifdef MUTANT_SEM_ALLOW_CUTTER_WITH_WAITBIT
  if ((w >> 1) >= count) {
    s_word = w - (count << 1);
    won = 1;
  }
#else
  if ((w & 1) == 0 && (w >> 1) >= count) {
    s_word = w - (count << 1);
    won = 1;
  }
#endif
  __CPROVER_atomic_end();
  if (won) fence_acq();
  return won;
}

static void s1_w0_acquire3(void) {
  if (s1_try_acquire(3)) {
    s_w0_got = 1;
    fence_rel();
    s1_t1_done = 1;
    return;
  }
  s_spin_lock();
  /* Atomically steal all exposed avail from s_word into banked & set bit 0 */
  int cur_avail = 0;
  __CPROVER_atomic_begin();
  cur_avail = s_word >> 1;
  s_word = 1; /* avail=0, has_waiters=1 */
  __CPROVER_atomic_end();
#ifndef MUTANT_SEM_DROP_BANKED_PERMITS
  s_banked += cur_avail;
#endif
  if (s_banked >= 3) {
    s_banked -= 3;
    int leftover = s_banked;
    s_banked = 0;
    __CPROVER_atomic_begin();
    s_word = (leftover << 1);
    __CPROVER_atomic_end();
    s_w0_got = 1;
  } else {
    s_w0_parked = 1;
  }
  s_spin_unlock();
  fence_rel();
  s1_t1_done = 1;
}

static void s1_release1(void) {
  /* Fast release if bit 0 == 0 */
  int fast_ok = 0;
  __CPROVER_atomic_begin();
  if ((s_word & 1) == 0) {
    s_word += (1 << 1);
    fast_ok = 1;
  }
  __CPROVER_atomic_end();
  if (fast_ok) {
    fence_rel();
    s1_t2_done = 1;
    return;
  }
  /* Contended release under lock */
  s_spin_lock();
  int cur_avail = 0;
  __CPROVER_atomic_begin();
  cur_avail = s_word >> 1;
  s_word = 1;
  __CPROVER_atomic_end();
  s_banked += cur_avail + 1;
  if (s_w0_parked && s_banked >= 3) {
    s_w0_parked = 0;
    s_banked -= 3;
    s_w0_got = 1;
  }
  if (!s_w0_parked) {
    int leftover = s_banked;
    s_banked = 0;
    __CPROVER_atomic_begin();
    s_word = (leftover << 1);
    __CPROVER_atomic_end();
  }
  s_spin_unlock();
  fence_rel();
  s1_t2_done = 1;
}

/* === S2: Direct Single-Waiter fiber-cancel-token === */
static int t_cancelled = 0;
static int t_lock = 0;
static int t_waiter_fk = 0;
static int t_done_ch = 0;
static int t_ch_closed = 0;
static int t_w0_done = 0;
static int s2_t1_done = 0;
static int s2_t2_done = 0;

static void t_spin_lock(void) {
  int got = 0;
  __CPROVER_atomic_begin();
  if (t_lock == 0) { t_lock = 1; got = 1; }
  __CPROVER_atomic_end();
  __CPROVER_assume(got == 1);
  fence_acq();
}

static void t_spin_unlock(void) {
  fence_rel();
  __CPROVER_atomic_begin();
  t_lock = 0;
  __CPROVER_atomic_end();
}

static void s2_wait0(void) {
  t_spin_lock();
  if (t_cancelled) {
    t_spin_unlock();
    t_w0_done = 1;
  } else {
    t_waiter_fk = 1;
    t_spin_unlock();
  }
  fence_rel();
  s2_t1_done = 1;
}

static void s2_cancel(void) {
  t_spin_lock();
  t_cancelled = 1;
  int wfk = t_waiter_fk;
  t_waiter_fk = 0;
  int ch = t_done_ch;
  t_spin_unlock();
  if (wfk) t_w0_done = 1;
  if (ch) t_ch_closed = 1;
  fence_rel();
  s2_t2_done = 1;
}

static void s2_late_channel(void) {
  t_spin_lock();
  if (!t_done_ch) t_done_ch = 1;
  int canc = t_cancelled;
  t_spin_unlock();
#ifndef MUTANT_TOK_LATE_CH_NOT_CLOSED
  if (canc) t_ch_closed = 1;
#endif
}

/* === S3: 2-Party Leader Fast-Path Barrier === */
static int b_lock = 0;
static int b_rem = 2;
static int b_gen = 0;
static int b_leaders = 0;
static int s3_t1_done = 0;
static int s3_t2_done = 0;

static void b_spin_lock(void) {
  int got = 0;
  __CPROVER_atomic_begin();
  if (b_lock == 0) { b_lock = 1; got = 1; }
  __CPROVER_atomic_end();
  __CPROVER_assume(got == 1);
  fence_acq();
}

static void b_spin_unlock(void) {
  fence_rel();
  __CPROVER_atomic_begin();
  b_lock = 0;
  __CPROVER_atomic_end();
}

static void s3_barrier_arrive(int *done_flag) {
  b_spin_lock();
  if (b_rem == 1) {
    b_rem = 2;
    b_gen += 1;
    b_leaders += 1;
#ifdef MUTANT_BAR_TWO_LEADERS
    b_leaders += 1;
#endif
  } else {
    b_rem -= 1;
  }
  b_spin_unlock();
  fence_rel();
  *done_flag = 1;
}

static void s3_p1(void) { s3_barrier_arrive(&s3_t1_done); }
static void s3_p2(void) { s3_barrier_arrive(&s3_t2_done); }

int main(void) {
  /* S1a: Verify fast-path cutter blocked when wait-bit is set */
  s_word = (2 << 1) | 1; /* even if a non-zero avail appeared with bit 0 set */
  int cut = s1_try_acquire(1);
  assert(cut == 0);

  /* S1b: Concurrent W0(need=3) vs release(1) from avail=2 => W0 MUST get 3 permits, 0 left! */
  s_word = (2 << 1); s_lock = 0; s_banked = 0; s_w0_parked = 0; s_w0_got = 0;
  __CPROVER_ASYNC_1: s1_w0_acquire3();
  __CPROVER_ASYNC_2: s1_release1();
  __CPROVER_assume(s1_t1_done == 1 && s1_t2_done == 1);
  fence_acq();
  assert(s_w0_got == 1);
  assert(s_w0_parked == 0);
  assert(s_word == 0);
  assert(s_banked == 0);

  /* S2: Concurrent direct single-waiter cancel-token park vs cancel + late channel */
  __CPROVER_ASYNC_3: s2_wait0();
  __CPROVER_ASYNC_4: s2_cancel();
  __CPROVER_assume(s2_t1_done == 1 && s2_t2_done == 1);
  fence_acq();
  s2_late_channel();
  assert(t_cancelled == 1);
  assert(t_w0_done == 1);
  assert(t_waiter_fk == 0);
  assert(t_done_ch == 1);
  assert(t_ch_closed == 1);

  /* S3: Concurrent 2-party barrier arrival => exact 1 leader, gen == 1, rem == 2 */
  __CPROVER_ASYNC_5: s3_p1();
  __CPROVER_ASYNC_6: s3_p2();
  __CPROVER_assume(s3_t1_done == 1 && s3_t2_done == 1);
  fence_acq();
  assert(b_gen == 1);
  assert(b_leaders == 1);
  assert(b_rem == 2);

  return 0;
}
