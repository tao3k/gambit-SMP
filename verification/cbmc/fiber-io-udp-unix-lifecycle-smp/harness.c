/*
 * Program P12 / Stage M60 / Phase C113:
 * CBMC PSO Verification Harness for Async UDP & Unix Domain Socket Lifecycle:
 *   1. Single-winner CAS close + path-unlink ABA immunity (delayed 2nd closer
 *      NEVER unlinks a rebound Unix listener at the same path!).
 *   2. Close-drain of parked waiters + closed-atom guard in select registration.
 *   3. UDP zero-length datagram returns valid 0-byte packet, NEVER EOF.
 *
 * Clean run:
 *   cbmc --mm pso --unwind 6 --unwinding-assertions verification/cbmc/fiber-io-udp-unix-lifecycle-smp/harness.c
 *
 * Negative mutants (all 5 MUST fail with rc=10):
 *   -DMUTANT_UNLINK_WITHOUT_CAS       : both closers unlink path -> unlinks rebound Listener 2!
 *   -DMUTANT_CLOSE_SKIPS_WAITER_DRAIN : close does not wake parked waiter -> orphaned waiter!
 *   -DMUTANT_REG_IGNORES_CLOSED_ATOM  : select register ignores closed_atom -> arms closed/recycled FD!
 *   -DMUTANT_UDP_ZERO_AS_EOF          : 0-byte UDP datagram treated as EOF -> semantic corruption!
 *   -DMUTANT_DOUBLE_CLOSE_FD          : both closers close(fd) -> double-close / recycled FD close!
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

/* Unix Listener 1 & rebound Listener 2 */
static int u1_closed = 0;
static int u1_fd_closes = 0;
static int u1_lock = 0;
static int u1_waiter_parked = 1;
static int u1_waiter_woken = 0;
static int u1_reg_after_close_armed = 0;
static int path_owner = 1; /* 0=unlinked, 1=u1, 2=u2 */
static int u2_bound = 0;

static int t_c1_done = 0;
static int t_c2_done = 0;
static int t_reg_done = 0;

static void lock_u1(void) {
  __CPROVER_atomic_begin();
  __CPROVER_assume(u1_lock == 0);
  u1_lock = 1;
  __CPROVER_atomic_end();
  fence_acq();
}

static void unlock_u1(void) {
  fence_rel();
  u1_lock = 0;
}

static void unix_close_u1(int may_rebind_after) {
  int won = 0;
#if defined(MUTANT_UNLINK_WITHOUT_CAS) || defined(MUTANT_DOUBLE_CLOSE_FD)
  u1_closed = 1;
  fence_seq();
  won = 1;
#else
  __CPROVER_atomic_begin();
  if (u1_closed == 0) {
    u1_closed = 1;
    won = 1;
  }
  __CPROVER_atomic_end();
  fence_seq();
#endif

  if (won) {
    int wake = 0;
    lock_u1();
#ifndef MUTANT_CLOSE_SKIPS_WAITER_DRAIN
    if (u1_waiter_parked) {
      u1_waiter_parked = 0;
      wake = 1;
    }
#endif
    __CPROVER_atomic_begin();
    u1_fd_closes = u1_fd_closes + 1;
    __CPROVER_atomic_end();
    unlock_u1();
    if (wake) {
      fence_rel();
      u1_waiter_woken = 1;
    }
    /* Unlink bound filesystem path */
    path_owner = 0;
    fence_seq();
    if (may_rebind_after) {
      /* Listener 2 immediately rebinds the same path after winner unlinks! */
      __CPROVER_atomic_begin();
      if (path_owner == 0 && !u2_bound) {
        path_owner = 2;
        u2_bound = 1;
      }
      __CPROVER_atomic_end();
      fence_seq();
    }
  }
}

static void closer1_thread(void) {
  unix_close_u1(1);
  fence_seq();
  t_c1_done = 1;
}

static void closer2_thread(void) {
  unix_close_u1(0);
  fence_seq();
  t_c2_done = 1;
}

static void late_select_register_thread(void) {
  /* Waits until u1_closed == 1, then attempts %io-sel-register! under stripe_lock */
  __CPROVER_assume(u1_closed == 1);
  fence_acq();
  lock_u1();
#ifdef MUTANT_REG_IGNORES_CLOSED_ATOM
  u1_reg_after_close_armed = 1;
#else
  if (u1_closed == 0) {
    u1_reg_after_close_armed = 1;
  }
#endif
  unlock_u1();
  fence_seq();
  t_reg_done = 1;
}

/* UDP 0-byte datagram classification (0=EAGAIN, 1=DATA_PACKET, 2=EOF) */
static int udp_classify_recv(int n, int is_closed) {
  if (is_closed) return 2; /* EOF */
#ifdef MUTANT_UDP_ZERO_AS_EOF
  if (n > 0) return 1;
  if (n == 0) return 2; /* BUG: treats 0-byte UDP datagram as EOF! */
#else
  if (n >= 0) return 1; /* 0-byte datagram is valid DATA_PACKET! */
#endif
  return 0; /* EAGAIN */
}

int main(void) {
  /* Check UDP zero-byte datagram vs closed EOF semantics */
  __CPROVER_assert(udp_classify_recv(0, 0) == 1, "0-byte UDP datagram wrongly classified as EOF!");
  __CPROVER_assert(udp_classify_recv(0, 1) == 2, "Closed UDP socket did not return EOF!");
  __CPROVER_assert(udp_classify_recv(-1, 0) == 0, "EAGAIN UDP recv did not return retry!");

  /* Concurrent double close + immediate path rebind + late select register */
__CPROVER_ASYNC_1:
  closer1_thread();
__CPROVER_ASYNC_2:
  closer2_thread();
__CPROVER_ASYNC_3:
  late_select_register_thread();

  __CPROVER_assume(t_c1_done == 1);
  __CPROVER_assume(t_c2_done == 1);
  __CPROVER_assume(t_reg_done == 1);
  fence_seq();

  /* Property 1: OS close(fd) invoked AT MOST ONCE (zero double-close!) */
  __CPROVER_assert(u1_fd_closes == 1, "Double close(fd) on Unix listener!");
  /* Property 2: Parked waiter drained & woken (zero orphans!) */
  __CPROVER_assert(u1_waiter_parked == 0 && u1_waiter_woken == 1, "Waiter orphaned on Unix listener close!");
  /* Property 3: Rebound Listener 2's socket file NEVER unlinked by losing closer! */
  if (u2_bound) {
    __CPROVER_assert(path_owner == 2, "Delayed closer unlinked rebound Listener 2 path (ABA)!");
  }
  /* Property 4: Late select register after close NEVER arms closed/recycled FD! */
  __CPROVER_assert(u1_reg_after_close_armed == 0, "Select registered on already-closed FD!");
  return 0;
}
