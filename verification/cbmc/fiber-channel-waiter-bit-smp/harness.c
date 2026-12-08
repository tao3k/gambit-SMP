/*
 * Stage M24 (Phase C77): CBMC --mm pso Bounded Concurrency Proof for
 * Waiter-Bit-in-Cursor Channels (RX_WAIT_BIT in ch.tail, TX_WAIT_BIT in ch.head),
 * Fence-Amortized Batch Ring Commit, Dekker Clear-Bit Safety & Relaxed Spawned Counter.
 *
 * Baseline: 0 failed assertions under PSO weak memory ordering.
 * Negative mutants (4/4 caught):
 *   -DMUTANT_DROP_RX_WAIT_BIT
 *   -DMUTANT_SKIP_CLEAR_DEKKER
 *   -DMUTANT_DROP_BATCH_RELEASE_FENCE
 *   -DMUTANT_SKIP_TX_WAIT_BIT
 */

#include <assert.h>
#include <stdbool.h>

extern void __CPROVER_fence(const char *, const char *, const char *,
                            const char *, const char *, const char *);

static inline void pso_seq_cst_fence(void) {
  __CPROVER_fence("WWfence", "RRfence", "RWfence", "WRfence", "WWcumul", "RRcumul");
}

static inline void pso_release_fence(void) {
  __CPROVER_fence("WWfence", "RWfence", "WWcumul", "", "", "");
}

static inline void pso_acquire_fence(void) {
  __CPROVER_fence("RRfence", "RWfence", "RRcumul", "", "", "");
}

/* Scenario 1: Producer CAS(tail) + fence-amortized batch commit vs Receiver park CAS(tail | 2) */
static int ch_tail = 0;       /* (pos << 2) | (rx_wait << 1) | closed */
static int ch_head = 0;       /* (pos << 1) | tx_wait */
static int ch_buf0 = 0;
static int ch_seq0 = 0;
static int ch_rxf = 0;
static int rx_woken_by_prod = 0;
static int rx_parked_final = 0;
static int rx_saw_val = 0;
static int s1_t1_done = 0;
static int s1_t2_done = 0;

static void s1_producer(void) {
  int raw_t = 0;
  int claimed = 0;
  __CPROVER_atomic_begin();
  raw_t = ch_tail;
  int pos = raw_t >> 2;
  int new_t = ((pos + 1) << 2) | (raw_t & 2);
  ch_tail = new_t;
  claimed = 1;
  __CPROVER_atomic_end();
  if (claimed) {
    ch_buf0 = 42;
#ifndef MUTANT_DROP_BATCH_RELEASE_FENCE
    pso_release_fence();
#endif
    ch_seq0 = 1;
#ifndef MUTANT_DROP_RX_WAIT_BIT
    if (raw_t & 2) {
      pso_seq_cst_fence();
      if (ch_rxf == 1) {
        rx_woken_by_prod = 1;
      }
    }
#endif
  }
  pso_seq_cst_fence();
  s1_t1_done = 1;
}

static void s1_receiver(void) {
  /* Install rxf then CAS(tail) to set rx_wait_bit if tail_pos == head_pos */
  ch_rxf = 1;
  pso_seq_cst_fence();
  int parked = 0;
  __CPROVER_atomic_begin();
  int raw_t = ch_tail;
  if ((raw_t & 1) == 0 && (raw_t >> 2) == (ch_head >> 1)) {
    ch_tail = raw_t | 2;
    parked = 1;
  }
  __CPROVER_atomic_end();
  if (parked) {
    rx_parked_final = 1;
  } else {
    ch_rxf = 0;
    /* Producer already claimed slot 0; wait for seq0 == 1 then read buf0 with acquire fence */
    __CPROVER_assume(ch_seq0 == 1);
    pso_acquire_fence();
    rx_saw_val = ch_buf0;
  }
  pso_seq_cst_fence();
  s1_t2_done = 1;
}

/* Scenario 2: Consumer CAS(head) vs Sender park CAS(head | 1) when ring full (cap=1) */
static int s2_tail = 4;  /* pos=1 */
static int s2_head = 0;  /* pos=0, tx_wait=0 */
static int s2_txf = 0;
static int s2_tx_woken = 0;
static int s2_tx_parked = 0;
static int s2_t1_done = 0;
static int s2_t2_done = 0;

static void s2_consumer(void) {
  int raw_h = 0;
  __CPROVER_atomic_begin();
  raw_h = s2_head;
  int pos = raw_h >> 1;
  s2_head = ((pos + 1) << 1) | (raw_h & 1);
  __CPROVER_atomic_end();
#ifndef MUTANT_SKIP_TX_WAIT_BIT
  if (raw_h & 1) {
    pso_seq_cst_fence();
    if (s2_txf == 1) {
      s2_tx_woken = 1;
    }
  }
#endif
  pso_seq_cst_fence();
  s2_t1_done = 1;
}

static void s2_sender(void) {
  s2_txf = 1;
  pso_seq_cst_fence();
  int parked = 0;
  __CPROVER_atomic_begin();
  int raw_h = s2_head;
  if (((s2_tail >> 2) - (raw_h >> 1)) >= 1) {
    s2_head = raw_h | 1;
    parked = 1;
  }
  __CPROVER_atomic_end();
  if (parked) {
    s2_tx_parked = 1;
  } else {
    s2_txf = 0;
  }
  pso_seq_cst_fence();
  s2_t2_done = 1;
}

/* Scenario 3: Waker clearing rx_wait_bit Dekker re-check vs Receiver reusing rx_wait_bit==1 */
static int s3_tail = 2; /* pos=0, rx_wait=1 */
static int s3_rxf = 0;
static int s3_waker_woke = 0;
static int s3_rx_reset_bit = 0;
static int s3_t1_done = 0;
static int s3_t2_done = 0;

static void s3_waker_clear(void) {
  __CPROVER_atomic_begin();
  s3_tail = s3_tail & (~2);
  __CPROVER_atomic_end();
  pso_seq_cst_fence();
#ifndef MUTANT_SKIP_CLEAR_DEKKER
  if (s3_rxf == 1) {
    s3_waker_woke = 1;
  }
#endif
  pso_seq_cst_fence();
  s3_t1_done = 1;
}

static void s3_receiver_park(void) {
  s3_rxf = 1;
  pso_seq_cst_fence();
  __CPROVER_atomic_begin();
  if ((s3_tail & 2) == 0) {
    s3_tail = s3_tail | 2;
    s3_rx_reset_bit = 1;
  }
  __CPROVER_atomic_end();
  pso_seq_cst_fence();
  s3_t2_done = 1;
}

/* Scenario 4: Relaxed spawned++ ordered before dq.tail release vs thief completed++ release */
static int s4_spawned0 = 0;
static int s4_dq_tail = 0;
static int s4_completed1 = 0;
static int s4_t1_done = 0;
static int s4_t2_done = 0;

static void s4_spawner(void) {
  s4_spawned0 = 1; /* relaxed store! */
  pso_release_fence();
  s4_dq_tail = 1;  /* dq.tail release */
  pso_seq_cst_fence();
  s4_t1_done = 1;
}

static void s4_thief(void) {
  __CPROVER_assume(s4_dq_tail == 1);
  pso_acquire_fence();
  pso_release_fence();
  s4_completed1 = 1;
  pso_seq_cst_fence();
  s4_t2_done = 1;
}

int main(void) {
  /* Scenario 1 */
__CPROVER_ASYNC_1:
  s1_producer();
__CPROVER_ASYNC_2:
  s1_receiver();
  __CPROVER_assume(s1_t1_done == 1 && s1_t2_done == 1);
  /* Either receiver aborted park and read exact payload 42, OR producer woke receiver! */
  assert((rx_parked_final == 0 && rx_saw_val == 42) ||
         (rx_parked_final == 1 && rx_woken_by_prod == 1));

  /* Scenario 2 */
__CPROVER_ASYNC_3:
  s2_consumer();
__CPROVER_ASYNC_4:
  s2_sender();
  __CPROVER_assume(s2_t1_done == 1 && s2_t2_done == 1);
  assert(s2_tx_parked == 0 || s2_tx_woken == 1);

  /* Scenario 3 */
__CPROVER_ASYNC_5:
  s3_waker_clear();
__CPROVER_ASYNC_6:
  s3_receiver_park();
  __CPROVER_assume(s3_t1_done == 1 && s3_t2_done == 1);
  /* Never stranded: either waker observed rxf and woke it, OR receiver re-set rx_wait_bit! */
  assert(s3_waker_woke == 1 || (s3_rx_reset_bit == 1 && (s3_tail & 2) != 0));

  /* Scenario 4 */
__CPROVER_ASYNC_7:
  s4_spawner();
__CPROVER_ASYNC_8:
  s4_thief();
  __CPROVER_assume(s4_t1_done == 1 && s4_t2_done == 1);
  /* If quiescence sees completed1 == 1, spawned0 == 1 MUST already be visible */
  if (s4_completed1 == 1) {
    pso_seq_cst_fence();
    assert(s4_spawned0 == 1);
  }
  return 0;
}
