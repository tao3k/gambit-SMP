/*
 * Program P11 / Stage M59 / Phase C112:
 * CBMC PSO Verification Harness for:
 *   1. Unified zero-cons `r_sel_fast` + `r_fast` single-source `%io-slot-has-waiters?`
 *      waiter-bit preservation under concurrent abort/unregister vs C poller harvest.
 *   2. Parallel batch wakeup (`fiber_parker_wake_n_ptr`) clamping & zero-lost-wakeup
 *      Dekker protocol when multiple carriers sleep on OS parker vs IO driver.
 *
 * Clean run:
 *   cbmc --mm pso --unwind 6 --unwinding-assertions verification/cbmc/fiber-io-batch-wake-and-selfast-smp/harness.c
 *
 * Negative mutants (all 5 MUST fail with rc=10):
 *   -DMUTANT_ABORT_FORGETS_RSEL_FAST   : direct reader abort ignores r_sel_fast -> select lost wakeup!
 *   -DMUTANT_UNREG_FORGETS_RFAST       : select unreg ignores r_fast -> direct reader lost wakeup!
 *   -DMUTANT_CLOSE_SKIPS_RSEL_FAST     : close drains r_fast but forgets r_sel_fast -> orphaned select!
 *   -DMUTANT_WAKE_N_NO_SEQ_INC         : wake_n wakes without incrementing seq -> lost parker wakeup!
 *   -DMUTANT_WAKE_N_SKIPS_IO_DRIVER    : wake_n when waiters==0 skips io_sleeping wake -> IO driver hangs!
 */

#include <assert.h>
#include <stdint.h>

extern void __CPROVER_assume(_Bool);
extern void __CPROVER_assert(_Bool, const char *);
extern void __CPROVER_atomic_begin(void);
extern void __CPROVER_atomic_end(void);
extern void __CPROVER_fence(const char *kind, ...);
extern int nondet_int(void);

static inline void fence_seq(void) {
  __CPROVER_fence("WWfence", "RRfence", "RWfence", "WRfence", "WWcumul", "RWcumul");
}

static inline void fence_acq(void) {
  __CPROVER_fence("RRfence", "RWfence", "RWcumul");
}

static inline void fence_rel(void) {
  __CPROVER_fence("WWfence", "RWfence", "WWcumul");
}

/* Part A: FD slot with r_fast + zero-cons r_sel_fast + C slab has_w */
static int fd_lock = 0;
static int r_fast = 0;
static int r_sel_fast = 0;
static int has_w = 0;
static int r_gen = 0;
static int edge = 0;
static int fd_closed = 0;
static int r_fast_woken = 0;
static int r_sel_fast_woken = 0;

static void lock_fd(void) {
  __CPROVER_atomic_begin();
  __CPROVER_assume(fd_lock == 0);
  fd_lock = 1;
  __CPROVER_atomic_end();
  fence_acq();
}

static void unlock_fd(void) {
  fence_rel();
  fd_lock = 0;
}

static int slot_has_waiters(void) {
  return (r_fast != 0) || (r_sel_fast != 0);
}

static void poller_harvest(void) {
  int got = 0;
  __CPROVER_atomic_begin();
  if (edge) { edge = 0; got = 1; }
  __CPROVER_atomic_end();
  if (!got) return;

  r_gen = r_gen + 1;
  fence_seq();
  int hw = has_w;
  if (!hw) return;

  int w_rf = 0, w_rsf = 0;
  lock_fd();
  if (r_fast) { r_fast = 0; w_rf = 1; }
  if (r_sel_fast) { r_sel_fast = 0; w_rsf = 1; }
  has_w = 0;
  fence_seq();
  unlock_fd();

  if (w_rf) r_fast_woken = 1;
  if (w_rsf) r_sel_fast_woken = 1;
}

static void direct_reader_abort(void) {
  lock_fd();
  r_fast = 0;
#ifdef MUTANT_ABORT_FORGETS_RSEL_FAST
  has_w = 0;
#else
  if (!slot_has_waiters()) has_w = 0;
#endif
  fence_seq();
  unlock_fd();
}

static void select_unreg(void) {
  lock_fd();
  r_sel_fast = 0;
#ifdef MUTANT_UNREG_FORGETS_RFAST
  has_w = 0;
#else
  if (!slot_has_waiters()) has_w = 0;
#endif
  fence_seq();
  unlock_fd();
}

static void close_fd_drain(void) {
  int w_rf = 0, w_rsf = 0;
  lock_fd();
  fd_closed = 1;
  if (r_fast) { r_fast = 0; w_rf = 1; }
#ifndef MUTANT_CLOSE_SKIPS_RSEL_FAST
  if (r_sel_fast) { r_sel_fast = 0; w_rsf = 1; }
#endif
  has_w = 0;
  fence_seq();
  unlock_fd();
  if (w_rf) r_fast_woken = 1;
  if (w_rsf) r_sel_fast_woken = 1;
}

/* Part B: Parallel batch wakeup (`wake_n`) vs parked carrier / sleeping IO driver */
static int p_seq = 0;
static int p_waiters = 0;
static int io_sleeping = 0;
static int io_pipe_woken = 0;
static int work_ready = 0;
static int peer_entered_wait = 0;
static int peer_saved_seq = 0;
static int t_peer_done = 0;
static int t_waker_done = 0;

static void wake_n(int n) {
  if (n <= 0) return;
  fence_seq();
  int w = p_waiters;
  if (w > 0) {
#ifndef MUTANT_WAKE_N_NO_SEQ_INC
    __CPROVER_atomic_begin();
    p_seq = p_seq + 1;
    __CPROVER_atomic_end();
    fence_seq();
#endif
  } else {
#ifndef MUTANT_WAKE_N_SKIPS_IO_DRIVER
    int woke_io = 0;
    __CPROVER_atomic_begin();
    if (io_sleeping == 1) {
      io_sleeping = 2;
      woke_io = 1;
    }
    __CPROVER_atomic_end();
    fence_seq();
    if (woke_io) io_pipe_woken = 1;
#endif
  }
}

static void peer_park_thread(int as_io_driver) {
  if (!as_io_driver) {
    /* OS parker Dekker wait */
    int my_seq = p_seq;
    fence_acq();
    __CPROVER_atomic_begin();
    p_waiters = p_waiters + 1;
    __CPROVER_atomic_end();
    fence_seq();
    if (work_ready == 0) {
      /* Enters __ulock_wait(seq == my_seq) */
      peer_saved_seq = my_seq;
      peer_entered_wait = 1;
    } else {
      __CPROVER_atomic_begin();
      p_waiters = p_waiters - 1;
      __CPROVER_atomic_end();
    }
  } else {
    /* Single-lease IO driver Dekker wait */
    io_sleeping = 1;
    fence_seq();
    if (work_ready == 0) {
      /* Enters blocking kevent() */
      peer_entered_wait = 1;
    } else {
      io_sleeping = 0;
    }
  }
  fence_seq();
  t_peer_done = 1;
}

static void waker_thread(void) {
  work_ready = 1;
  fence_seq();
  wake_n(2);
  fence_seq();
  t_waker_done = 1;
}

int main(void) {
  int scenario = nondet_int();
  __CPROVER_assume(scenario >= 0 && scenario <= 4);

  if (scenario == 0) {
    /* Both r_fast and r_sel_fast parked; direct reader aborts, then edge arrives -> r_sel_fast MUST wake! */
    r_fast = 1; r_sel_fast = 1; has_w = 1;
    direct_reader_abort();
    edge = 1;
    poller_harvest();
    __CPROVER_assert(r_sel_fast_woken == 1, "r_sel_fast lost wakeup after r_fast abort!");
  } else if (scenario == 1) {
    /* Both r_fast and r_sel_fast parked; select unregisters, then edge arrives -> r_fast MUST wake! */
    r_fast = 1; r_sel_fast = 1; has_w = 1;
    select_unreg();
    edge = 1;
    poller_harvest();
    __CPROVER_assert(r_fast_woken == 1, "r_fast lost wakeup after r_sel_fast unregister!");
  } else if (scenario == 2) {
    /* Both r_fast and r_sel_fast parked; close_fd -> BOTH MUST be drained & woken! */
    r_fast = 1; r_sel_fast = 1; has_w = 1;
    close_fd_drain();
    __CPROVER_assert(r_fast_woken == 1 && r_sel_fast_woken == 1, "close_fd left orphaned r_sel_fast!");
    __CPROVER_assert(r_fast == 0 && r_sel_fast == 0 && has_w == 0, "close_fd did not clear slot!");
  } else {
    /* Concurrent Dekker wake_n vs parked OS carrier (scenario 3) or sleeping IO driver (scenario 4) */
    int as_io = (scenario == 4);
__CPROVER_ASYNC_1:
    peer_park_thread(as_io);
__CPROVER_ASYNC_2:
    waker_thread();

    __CPROVER_assume(t_peer_done == 1);
    __CPROVER_assume(t_waker_done == 1);
    fence_seq();
    if (peer_entered_wait) {
      if (!as_io) {
        __CPROVER_assert(p_seq != peer_saved_seq, "Lost wakeup in wake_n vs parked OS carrier!");
      } else {
        __CPROVER_assert(io_pipe_woken == 1, "Lost wakeup in wake_n vs sleeping IO driver!");
      }
    }
  }
  return 0;
}
