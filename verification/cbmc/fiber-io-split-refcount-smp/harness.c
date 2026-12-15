/*
 * CBMC PSO Harness: Program P14 / Stage M62
 *   Zero-dup Refcounted Full-Duplex Stream Split (`fiber-tcp-split` / `fiber-unix-split`)
 *   verifying under weak PSO memory ordering:
 *     1. Single-winner per-half CAS (`rd_closed`, `wr_closed`: 0 -> 1)
 *     2. Stripe-locked `shutdown(SHUT_RD / SHUT_WR)` strictly BEFORE `fetch_sub(refs, 1)`
 *     3. Last surviving half (`prev == 1`) performs single-winner `fd_closed` CAS & OS close
 *     4. Duplicate half close cannot prematurely drop sibling half's refcount
 *
 * Negative mutants (all 5 must FAIL with rc=10):
 *   -DMUTANT_DEC_REF_BEFORE_SHUTDOWN : drops ref before unlocked shutdown -> ABA hit on S2!
 *   -DMUTANT_CLOSE_WITHOUT_REFCOUNT  : writer close immediately closes FD while reader is open!
 *   -DMUTANT_NO_HALF_CAS             : double writer close drops ref twice -> kills live reader!
 *   -DMUTANT_LAST_HALF_FORGETS_CLOSE : last half leaks OS FD!
 *   -DMUTANT_DOUBLE_OS_CLOSE         : omits fd_closed CAS -> closes OS FD twice!
 */

#include <assert.h>

static void full_fence(void) {
  __CPROVER_fence("WWfence", "RRfence", "RWfence", "WRfence", "WWcumul", "RWcumul");
}

static int cas_seq(int *addr, int expected, int desired) {
  int prev;
  full_fence();
  __CPROVER_atomic_begin();
  prev = *addr;
  if (prev == expected) *addr = desired;
  __CPROVER_atomic_end();
  full_fence();
  return prev;
}

static int fetch_sub_seq(int *addr, int delta) {
  int prev;
  full_fence();
  __CPROVER_atomic_begin();
  prev = *addr;
  *addr = prev - delta;
  __CPROVER_atomic_end();
  full_fence();
  return prev;
}

static void spin_lock(int *lk) {
  while (1) {
    int prev;
    __CPROVER_atomic_begin();
    prev = *lk;
    if (prev == 0) *lk = 1;
    __CPROVER_atomic_end();
    if (prev == 0) {
      full_fence();
      return;
    }
    __CPROVER_assume(0);
  }
}

static void spin_unlock(int *lk) {
  full_fence();
  __CPROVER_atomic_begin();
  *lk = 0;
  __CPROVER_atomic_end();
}

static int g_stripe_lock = 0;
static int g_refs = 2;
static int g_rd_closed = 0;
static int g_wr_closed = 0;
static int g_fd_closed = 0;
static int g_os_fd_owner = 1;  /* 1 = stream S1, 2 = recycled S2 */
static int g_os_close_cnt = 0;
static int g_os_shut_mask = 0;
static int g_stale_aba_hit = 0;
static int g_done_a = 0;
static int g_done_b = 0;

static void close_os_fd_once(void) {
#ifdef MUTANT_DOUBLE_OS_CLOSE
  spin_lock(&g_stripe_lock);
  g_os_close_cnt++;
  g_os_fd_owner = 2;
  g_os_shut_mask = 0;
  spin_unlock(&g_stripe_lock);
#else
  if (cas_seq(&g_fd_closed, 0, 1) == 0) {
    spin_lock(&g_stripe_lock);
    g_os_close_cnt++;
    g_os_fd_owner = 2;
    g_os_shut_mask = 0;
    spin_unlock(&g_stripe_lock);
  }
#endif
}

static void do_shutdown_locked(int how) {
  spin_lock(&g_stripe_lock);
  if (g_fd_closed == 0) {
    if (g_os_fd_owner != 1) g_stale_aba_hit = 1;
    g_os_shut_mask |= how;
  }
  spin_unlock(&g_stripe_lock);
}

static void close_half(int *half_closed, int how) {
#ifdef MUTANT_NO_HALF_CAS
  *half_closed = 1;
#else
  if (cas_seq(half_closed, 0, 1) != 0) {
    return;
  }
#endif

#ifdef MUTANT_CLOSE_WITHOUT_REFCOUNT
  close_os_fd_once();
  return;
#endif

#ifdef MUTANT_DEC_REF_BEFORE_SHUTDOWN
  int prev = fetch_sub_seq(&g_refs, 1);
  /* BUG: unlocked shutdown AFTER dropping refcount -> races sibling's OS close + recycle! */
  if (g_os_fd_owner != 1) g_stale_aba_hit = 1;
  g_os_shut_mask |= how;
  if (prev == 1) {
    close_os_fd_once();
  }
#else
  do_shutdown_locked(how);
  int prev = fetch_sub_seq(&g_refs, 1);
#ifndef MUTANT_LAST_HALF_FORGETS_CLOSE
  if (prev == 1) {
    close_os_fd_once();
  }
#endif
#endif
}

static void reset_state(void) {
  g_stripe_lock = 0;
  g_refs = 2;
  g_rd_closed = 0;
  g_wr_closed = 0;
  g_fd_closed = 0;
  g_os_fd_owner = 1;
  g_os_close_cnt = 0;
  g_os_shut_mask = 0;
  g_stale_aba_hit = 0;
  g_done_a = 0;
  g_done_b = 0;
}

int main(void) {
  /* Scenario 1: Writer closes twice while reader stays open -> reader MUST stay alive! */
  reset_state();
  close_half(&g_wr_closed, 2);
  close_half(&g_wr_closed, 2); /* duplicate close */
  assert(g_fd_closed == 0);
  assert(g_os_fd_owner == 1);
  assert(g_os_close_cnt == 0);
  assert(g_os_shut_mask == 2);
  assert(g_refs == 1);
  /* Now reader closes -> OS fd closed exactly once */
  close_half(&g_rd_closed, 1);
  assert(g_refs == 0);
  assert(g_os_close_cnt == 1);
  assert(g_os_fd_owner == 2);
  assert(g_stale_aba_hit == 0);

  /* Scenario 2: Concurrent reader close vs writer close under PSO! */
  reset_state();
  __CPROVER_ASYNC_1: {
    close_half(&g_rd_closed, 1);
#ifdef MUTANT_DOUBLE_OS_CLOSE
    close_os_fd_once();
#endif
    full_fence();
    g_done_a = 1;
  }
  __CPROVER_ASYNC_2: {
    close_half(&g_wr_closed, 2);
    full_fence();
    g_done_b = 1;
  }
  __CPROVER_assume(g_done_a == 1 && g_done_b == 1);

  assert(g_stale_aba_hit == 0);
  assert(g_refs == 0);
  assert(g_os_close_cnt == 1);
  assert(g_os_fd_owner == 2);
  assert(g_os_shut_mask == 0);

  return 0;
}
