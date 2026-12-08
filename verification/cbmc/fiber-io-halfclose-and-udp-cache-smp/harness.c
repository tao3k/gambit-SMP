/*
 * CBMC PSO Harness: Program P13 / Stage M61
 *   1. Stripe-locked stream half-close (`shutdown`) vs single-winner CAS `close`
 *      and immediate OS FD recycle (ABA immunity + half-duplex waiter semantics).
 *   2. Lock-free single-pointer immutable UDP peer address cache (zero-tear
 *      release/acquire publication under PSO weak memory ordering).
 *
 * Negative mutants (all must FAIL with rc=10):
 *   -DMUTANT_SHUTDOWN_WITHOUT_LOCK  : shutdown skips stripe lock -> races close+recycle
 *   -DMUTANT_SHUTDOWN_IGNORES_CLOSED: shutdown ignores closed flag -> touches recycled S2
 *   -DMUTANT_CLOSE_BEFORE_LOCK      : close(fd) runs before stripe lock barrier
 *   -DMUTANT_SHUTDOWN_CLOSES_FD     : half-close sets closed=1 (destroys read half)
 *   -DMUTANT_CACHE_TORN_TWO_FIELDS  : updates ip and host as two separate fields (PSO tear!)
 */

#include <assert.h>
#include <stdint.h>

static void full_fence(void) {
  __CPROVER_fence("WWfence", "RRfence", "RWfence", "WRfence", "WWcumul", "RWcumul");
}

static int cas_seq(int *addr, int expected, int desired) {
  int prev;
  full_fence();
  __CPROVER_atomic_begin();
  prev = *addr;
  if (prev == expected) {
    *addr = desired;
  }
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

/* ---- Part 1: Stream half-close vs close + FD recycle ---- */
static int g_stripe_lock = 0;
static int g_s1_closed = 0;
static int g_os_fd_owner = 1;     /* 1 = S1, 2 = recycled S2 */
static int g_os_fd_shut_mask = 0; /* 0 = none, 1 = RD, 2 = WR, 3 = BOTH */
static int g_read_waiter = 1;
static int g_write_waiter = 1;
static int g_stale_shut_hit = 0;
static int g_shut_done = 0;
static int g_close_done = 0;

static void stream_s1_close(void) {
  if (cas_seq(&g_s1_closed, 0, 1) == 0) {
#ifdef MUTANT_CLOSE_BEFORE_LOCK
    /* BUG: closes & recycles OS fd BEFORE stripe lock barrier! */
    g_os_fd_owner = 2;
    g_os_fd_shut_mask = 0;
#endif
    spin_lock(&g_stripe_lock);
    g_read_waiter = 0;
    g_write_waiter = 0;
    spin_unlock(&g_stripe_lock);
#ifndef MUTANT_CLOSE_BEFORE_LOCK
    /* Safe: OS close + immediate recycle to S2 happens strictly AFTER stripe lock! */
    full_fence();
    __CPROVER_atomic_begin();
    g_os_fd_owner = 2;
    g_os_fd_shut_mask = 0;
    __CPROVER_atomic_end();
#endif
  }
  full_fence();
  g_close_done = 1;
}

static void stream_s1_shutdown(int how) {
#ifndef MUTANT_SHUTDOWN_WITHOUT_LOCK
  spin_lock(&g_stripe_lock);
#endif
  int closed_now;
#ifdef MUTANT_SHUTDOWN_IGNORES_CLOSED
  closed_now = 0;
#else
  full_fence();
  closed_now = g_s1_closed;
#endif
  if (closed_now == 0) {
    if (g_os_fd_owner != 1) {
      g_stale_shut_hit = 1;
    }
    g_os_fd_shut_mask |= how;
    if (how & 1) g_read_waiter = 0;
    if (how & 2) g_write_waiter = 0;
#ifdef MUTANT_SHUTDOWN_CLOSES_FD
    g_s1_closed = 1;
#endif
  }
#ifndef MUTANT_SHUTDOWN_WITHOUT_LOCK
  spin_unlock(&g_stripe_lock);
#endif
  full_fence();
  g_shut_done = 1;
}

/* ---- Part 2: Lock-free single-pointer immutable UDP peer cache ---- */
typedef struct {
  int ip;
  int host_tag;
} peer_entry_t;

static peer_entry_t g_pool[3]; /* 0 unused, 1..2 immutable entries */
static int g_cache_ptr = 0;
static int g_two_ip = 0;
static int g_two_host = 0;
static int g_cache_tear = 0;

static void udp_publish(int slot_idx, int ip) {
#ifdef MUTANT_CACHE_TORN_TWO_FIELDS
  /* BUG: separate stores without immutable pointer publication -> torn under PSO! */
  g_two_ip = ip;
  g_two_host = ip;
#else
  g_pool[slot_idx].ip = ip;
  g_pool[slot_idx].host_tag = ip;
  /* Release fence before single-pointer publish */
  full_fence();
  g_cache_ptr = slot_idx;
#endif
}

static void udp_lookup(void) {
#ifdef MUTANT_CACHE_TORN_TWO_FIELDS
  int ip = g_two_ip;
  int h = g_two_host;
  if (ip != 0 && h != 0 && ip != h) {
    g_cache_tear = 1;
  }
#else
  int p = g_cache_ptr;
  full_fence();
  if (p != 0) {
    if (g_pool[p].ip != g_pool[p].host_tag) {
      g_cache_tear = 1;
    }
  }
#endif
}

static void test_halfclose_solo(void) {
  /* Reset for deterministic half-close check */
  g_stripe_lock = 0;
  g_s1_closed = 0;
  g_os_fd_owner = 1;
  g_os_fd_shut_mask = 0;
  g_read_waiter = 1;
  g_write_waiter = 1;
  g_stale_shut_hit = 0;

  stream_s1_shutdown(2); /* SHUT_WR */
  assert(g_s1_closed == 0);
  assert(g_read_waiter == 1);
  assert(g_write_waiter == 0);
  assert(g_os_fd_shut_mask == 2);
}

int main(void) {
  /* 1. Solo half-close WRITE preserves open state and read waiter */
  test_halfclose_solo();

  /* 2. Concurrent shutdown(BOTH) vs close() + immediate OS FD recycle to S2 */
  g_stripe_lock = 0;
  g_s1_closed = 0;
  g_os_fd_owner = 1;
  g_os_fd_shut_mask = 0;
  g_read_waiter = 1;
  g_write_waiter = 1;
  g_stale_shut_hit = 0;
  g_shut_done = 0;
  g_close_done = 0;

  __CPROVER_ASYNC_1: stream_s1_close();
  __CPROVER_ASYNC_2: stream_s1_shutdown(3);
  __CPROVER_assume(g_close_done == 1 && g_shut_done == 1);

  assert(g_stale_shut_hit == 0);
  assert(g_os_fd_owner == 2);
  assert(g_os_fd_shut_mask == 0);
  assert(g_read_waiter == 0 && g_write_waiter == 0);

  /* 3. Concurrent UDP peer cache publish & lookup under PSO */
  g_cache_ptr = 0;
  g_two_ip = 1;
  g_two_host = 1;
  g_cache_tear = 0;

  __CPROVER_ASYNC_3: udp_publish(1, 2);
  __CPROVER_ASYNC_4: udp_lookup();
  assert(g_cache_tear == 0);

  return 0;
}
