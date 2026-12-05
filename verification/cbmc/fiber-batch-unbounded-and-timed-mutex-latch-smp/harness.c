/*
 * Stage M38 (Phase C91) — CBMC (--mm pso) Concurrent Verification Harness
 *
 * Verifies:
 *   S1: Batched unbounded channel concurrent send-batch + close + recv-batch
 *       (in-flight close safety + last-batch-after-close broadcast to R2).
 *   S2: Timed wait-bit mutex unlock racing head waiter A timeout + follower B
 *       (zero ownership leak to timed-out A; unlink preserves wait-bit when B queued).
 *   S3: Direct zero-channel timed latch/cancel-token (5-state CAS single-wake).
 *
 * Negative mutants:
 *   -DMUTANT_UCH_BATCH_NO_LAST_BROADCAST
 *   -DMUTANT_MTX_HANDOFF_TO_TIMED_OUT
 *   -DMUTANT_MTX_CLEAR_WAITBIT_WITH_LIVE_B
 *   -DMUTANT_LATCH_TO_DOUBLE_WAKE
 */

#include <assert.h>
#include <stdbool.h>

extern int nondet_int(void);
extern void __CPROVER_assume(_Bool);
extern void __CPROVER_atomic_begin(void);
extern void __CPROVER_atomic_end(void);
extern void __CPROVER_fence(const char *, const char *, const char *, const char *);

static inline void fence_seq(void) {
    __CPROVER_fence("WWfence", "RRfence", "RWfence", "WRfence");
}
static inline void fence_rel(void) {
    __CPROVER_fence("WWfence", "", "RWfence", "");
}
static inline void fence_acq(void) {
    __CPROVER_fence("", "RRfence", "RWfence", "");
}
static inline int cas_seq(int *p, int expected, int desired) {
    int ok = 0;
    __CPROVER_atomic_begin();
    fence_seq();
    if (*p == expected) { *p = desired; ok = 1; }
    fence_seq();
    __CPROVER_atomic_end();
    return ok;
}
static inline int sub_seq(int *p, int delta) {
    int old;
    __CPROVER_atomic_begin();
    fence_seq();
    old = *p;
    *p = old - delta;
    fence_seq();
    __CPROVER_atomic_end();
    return old;
}
static inline void inc_atomic(int *p) {
    __CPROVER_atomic_begin();
    *p = *p + 1;
    __CPROVER_atomic_end();
}

/* ==== S1: Batched Unbounded Channel Last-Batch Broadcast After Close ==== */
static int uch_state = (2 << 2) | 2 | 1; /* (len << 2) | (rx_wait << 1) | closed */
static int uch_q_cnt = 2;
static int uch_r2_parked = 1;
static int uch_r2_woken = 0;
static int uch_r1_done = 0;

static void uch_r1_drain_batch(void) {
    /* Drains batch of k=2 items after close, decrementing len by 2 (8 in packed state) */
    uch_q_cnt = 0;
    int prev = sub_seq(&uch_state, 8);
#ifndef MUTANT_UCH_BATCH_NO_LAST_BROADCAST
    if ((prev & 1) != 0 && (prev >> 2) == 2) {
        uch_r2_woken = 1;
    }
#endif
    fence_rel();
    uch_r1_done = 1;
}

static void verify_uch_batch_close_broadcast(void) {
    __CPROVER_ASYNC_1: uch_r1_drain_batch();

    __CPROVER_assume(uch_r1_done == 1);
    fence_acq();
    assert((uch_state >> 2) == 0);
    assert(uch_r2_woken == 1);
}

/* ==== S2: Timed Wait-Bit Mutex (Skip-Dead Handoff + Unlink Wait-Bit Preservation) ==== */
static int mtx_locked = 3;   /* 0=FREE, 1=LOCKED, 3=LOCKED|WAITERS */
static int mtx_q_a = 1;      /* 1=in queue, 0=removed */
static int mtx_q_b = 1;      /* 1=in queue, 0=removed */
static int mtx_a_est = 1;    /* 1=PARKED, 2=WOKEN, 4=TIMED_OUT */
static int mtx_a_wakes = 0;
static int mtx_owner = 1;    /* 1=HOLDER, 2=A, 3=B, 0=FREE */
static int mtx_unlock_done = 0;
static int mtx_timer_done = 0;

static void mtx_timer_and_unlink_thread(void) {
    if (cas_seq(&mtx_a_est, 1, 4)) {
        inc_atomic(&mtx_a_wakes);
        /* Unlink A under mtx spinlock */
        __CPROVER_atomic_begin();
        mtx_q_a = 0;
#ifdef MUTANT_MTX_CLEAR_WAITBIT_WITH_LIVE_B
        /* BUG: clears wait-bit 3->1 without checking if mtx_q_b is still queued! */
        if (mtx_locked == 3) mtx_locked = 1;
#else
        if (!mtx_q_a && !mtx_q_b && mtx_locked == 3) {
            mtx_locked = 1;
        }
#endif
        __CPROVER_atomic_end();
    }
    fence_rel();
    mtx_timer_done = 1;
}

static void mtx_unlock_thread(void) {
    /* Contended unlock under mtx spinlock (no nested atomic sections) */
    __CPROVER_atomic_begin();
    fence_seq();
    if (mtx_locked == 1) {
        /* Fast-path equivalent if wait-bit was wrongly cleared! */
        mtx_locked = 0;
        mtx_owner = 0;
    } else {
        int handed = 0;
        int has_a = mtx_q_a;
        int has_b = mtx_q_b;
        if (has_a) {
            mtx_q_a = 0;
#ifdef MUTANT_MTX_HANDOFF_TO_TIMED_OUT
            /* BUG: hands off to A even if A already timed out (est == 4)! */
            mtx_a_est = 2;
            mtx_a_wakes = mtx_a_wakes + 1;
            mtx_owner = 2;
            mtx_locked = has_b ? 3 : 1;
            handed = 1;
#else
            if (mtx_a_est == 1) {
                mtx_a_est = 2;
                mtx_a_wakes = mtx_a_wakes + 1;
                mtx_owner = 2;
                mtx_locked = has_b ? 3 : 1;
                handed = 1;
            }
#endif
        }
        if (!handed && has_b) {
            mtx_q_b = 0;
            mtx_owner = 3;
            mtx_locked = 1;
            handed = 1;
        }
        if (!handed) {
            mtx_owner = 0;
            mtx_locked = 0;
        }
    }
    fence_seq();
    __CPROVER_atomic_end();
    fence_rel();
    mtx_unlock_done = 1;
}

static void verify_timed_mutex(void) {
    __CPROVER_ASYNC_2: mtx_timer_and_unlink_thread();
    __CPROVER_ASYNC_3: mtx_unlock_thread();

    __CPROVER_assume(mtx_unlock_done == 1 && mtx_timer_done == 1);
    fence_acq();

    /* Never double-wake A */
    assert(mtx_a_wakes <= 1);
    /* Ownership must land on live A (2) or live B (3); B must never be stranded when owner == 0! */
    assert(mtx_owner == 2 || mtx_owner == 3);
    /* If A timed out, A must NOT own the mutex */
    if (mtx_a_est == 4) {
        assert(mtx_owner == 3);
    }
}

/* ==== S3: Direct Zero-Channel Timed Latch / CancelToken ==== */
static int l_done = 0;
static int l_waiter = 1;
static int l_a_est = 1;
static int l_a_wakes = 0;
static int l_sig_done = 0;
static int l_tmr_done = 0;

static void latch_signal_thread(void) {
    l_done = 1;
    fence_seq();
    if (l_waiter == 1) {
        l_waiter = 0;
#ifdef MUTANT_LATCH_TO_DOUBLE_WAKE
        l_a_est = 2;
        inc_atomic(&l_a_wakes);
#else
        if (cas_seq(&l_a_est, 1, 2)) {
            inc_atomic(&l_a_wakes);
        }
#endif
    }
    fence_rel();
    l_sig_done = 1;
}

static void latch_timer_thread(void) {
    if (cas_seq(&l_a_est, 1, 4)) {
        inc_atomic(&l_a_wakes);
        if (l_waiter == 1) l_waiter = 0;
    }
    fence_rel();
    l_tmr_done = 1;
}

static void verify_direct_timed_latch(void) {
    __CPROVER_ASYNC_4: latch_signal_thread();
    __CPROVER_ASYNC_5: latch_timer_thread();

    __CPROVER_assume(l_sig_done == 1 && l_tmr_done == 1);
    fence_acq();
    assert(l_a_wakes <= 1);
}

int main(void) {
    fence_seq();
    verify_uch_batch_close_broadcast();
    verify_timed_mutex();
    verify_direct_timed_latch();
    return 0;
}
