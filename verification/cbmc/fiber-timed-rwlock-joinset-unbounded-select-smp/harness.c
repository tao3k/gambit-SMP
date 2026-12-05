/*
 * Stage M39 (Phase C92) — CBMC (--mm pso) Concurrent Verification Harness
 *
 * Verifies:
 *   S1: Timed writer-fair wait-bit RWLock (R1 unlock racing W1 timeout + unlink
 *       reader-cascade for queued R2; mutual exclusion + zero stranded reader).
 *   S2: Timed fiber-join-set (push-result skipping dead timed-out A to wake live B).
 *   S3: Unbounded channel fiber-select 4-state Dekker wakeup (zero lost wakeup).
 *
 * Negative mutants:
 *   -DMUTANT_RW_HANDOFF_TO_TIMED_OUT_WRITER
 *   -DMUTANT_RW_CLEAR_WAITBIT_WITH_LIVE_READER
 *   -DMUTANT_FJS_SKIP_DEAD_DROPS_WAKE_FOR_B
 *   -DMUTANT_UCH_SEL_SKIP_DEKKER_WAKE
 */

#include <assert.h>
#include <stdbool.h>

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
static inline void inc_atomic(int *p) {
    __CPROVER_atomic_begin();
    *p = *p + 1;
    __CPROVER_atomic_end();
}

/* ==== S1: Timed Writer-Fair Wait-Bit RWLock ==== */
/* state = (readers << 2) | (has_wait << 1) | writer */
static int rw_state = 6;      /* 1 reader + has_wait */
static int rw_q_w1 = 1;
static int rw_q_r2 = 1;
static int rw_w1_est = 1;     /* 1=PARKED, 2=WOKEN, 4=TIMED_OUT */
static int rw_w1_wakes = 0;
static int rw_r2_woken = 0;
static int rw_tmr_done = 0;
static int rw_unl_done = 0;

static void rw_w1_timer_unlink_thread(void) {
    if (cas_seq(&rw_w1_est, 1, 4)) {
        inc_atomic(&rw_w1_wakes);
        __CPROVER_atomic_begin();
        fence_seq();
        rw_q_w1 = 0;
        int s = rw_state;
        int has_r2 = rw_q_r2;
#ifdef MUTANT_RW_CLEAR_WAITBIT_WITH_LIVE_READER
        /* BUG: clears wait-bit without waking R2 -> R1 unlock takes fast path, stranding R2! */
        rw_state = s & ~2;
#else
        if ((s & 1) == 0 && has_r2) {
            /* Cascade wake queued reader R2 immediately */
            rw_q_r2 = 0;
            rw_r2_woken = 1;
            rw_state = (s & ~2) + 4;
        } else if (!has_r2) {
            rw_state = s & ~2;
        }
#endif
        fence_seq();
        __CPROVER_atomic_end();
    }
    fence_rel();
    rw_tmr_done = 1;
}

static void rw_r1_unlock_thread(void) {
    __CPROVER_atomic_begin();
    fence_seq();
    int s = rw_state;
    int has_w1 = rw_q_w1;
    int has_r2 = rw_q_r2;
    if ((s & 2) == 0 || s >= 8) {
        /* Fast path: either wait-bit clear or >1 active readers */
        rw_state = s - 4;
    } else {
        /* Last reader (s == 6) with has_wait == 1 */
        int handed = 0;
        if (has_w1) {
            rw_q_w1 = 0;
#ifdef MUTANT_RW_HANDOFF_TO_TIMED_OUT_WRITER
            rw_w1_est = 2;
            rw_w1_wakes = rw_w1_wakes + 1;
            rw_state = has_r2 ? 3 : 1;
            handed = 1;
#else
            if (rw_w1_est == 1) {
                rw_w1_est = 2;
                rw_w1_wakes = rw_w1_wakes + 1;
                rw_state = has_r2 ? 3 : 1;
                handed = 1;
            }
#endif
        }
        if (!handed && has_r2) {
            rw_q_r2 = 0;
            rw_r2_woken = 1;
            rw_state = 4;
            handed = 1;
        }
        if (!handed) {
            rw_state = 0;
        }
    }
    fence_seq();
    __CPROVER_atomic_end();
    fence_rel();
    rw_unl_done = 1;
}

static void verify_timed_rwlock(void) {
    __CPROVER_ASYNC_1: rw_w1_timer_unlink_thread();
    __CPROVER_ASYNC_2: rw_r1_unlock_thread();

    __CPROVER_assume(rw_tmr_done == 1 && rw_unl_done == 1);
    fence_acq();

    /* Never double-wake W1 */
    assert(rw_w1_wakes <= 1);
    /* RW mutual exclusion: never both writer active and readers > 0 */
    assert(!((rw_state & 1) != 0 && (rw_state >> 2) > 0));
    /* If W1 timed out, writer bit must be 0 and R2 MUST have been woken! */
    if (rw_w1_est == 4) {
        assert((rw_state & 1) == 0);
        assert(rw_r2_woken == 1);
    }
}

/* ==== S2: Timed Join-Set Skip-Dead Wakeup ==== */
static int js_q_a = 1;
static int js_q_b = 1;
static int js_a_est = 1;
static int js_a_wakes = 0;
static int js_b_woken = 0;
static int js_tmr_done = 0;
static int js_push_done = 0;

static void js_a_timer_thread(void) {
    if (cas_seq(&js_a_est, 1, 4)) {
        inc_atomic(&js_a_wakes);
    }
    fence_rel();
    js_tmr_done = 1;
}

static void js_push_thread(void) {
    __CPROVER_atomic_begin();
    fence_seq();
    int has_a = js_q_a;
    int has_b = js_q_b;
    int woken_any = 0;
    if (has_a) {
        js_q_a = 0;
        if (js_a_est == 1) {
            js_a_est = 2;
            js_a_wakes = js_a_wakes + 1;
            woken_any = 1;
        }
#ifdef MUTANT_FJS_SKIP_DEAD_DROPS_WAKE_FOR_B
        /* BUG: stops after popping dead timed-out A without waking B! */
        woken_any = 1;
#endif
    }
    if (!woken_any && has_b) {
        js_q_b = 0;
        js_b_woken = 1;
    }
    fence_seq();
    __CPROVER_atomic_end();
    fence_rel();
    js_push_done = 1;
}

static void verify_timed_join_set(void) {
    __CPROVER_ASYNC_3: js_a_timer_thread();
    __CPROVER_ASYNC_4: js_push_thread();

    __CPROVER_assume(js_tmr_done == 1 && js_push_done == 1);
    fence_acq();

    assert(js_a_wakes <= 1);
    if (js_a_est == 4) {
        assert(js_b_woken == 1);
    }
}

/* ==== S3: Unbounded Channel Select 4-State Dekker ==== */
static int uch_q = 0;
static int uch_rx_wait = 0;
static int sel_st = 0; /* 0=REG, 1=PARKED, 2=CLAIMED, 3=EARLY */
static int sel_wakes = 0;
static int prod_done = 0;
static int sel_done = 0;

static void uch_prod_thread(void) {
    uch_q = 1;
    fence_seq();
#ifndef MUTANT_UCH_SEL_SKIP_DEKKER_WAKE
    if (uch_rx_wait == 1) {
        if (!cas_seq(&sel_st, 0, 3)) {
            if (cas_seq(&sel_st, 1, 2)) {
                inc_atomic(&sel_wakes);
            }
        }
    }
#endif
    fence_rel();
    prod_done = 1;
}

static void uch_sel_thread(void) {
    uch_rx_wait = 1;
    fence_seq();
    if (uch_q == 1) {
        sel_st = 3;
    } else {
        cas_seq(&sel_st, 0, 1);
    }
    fence_rel();
    sel_done = 1;
}

static void verify_uch_select_dekker(void) {
    __CPROVER_ASYNC_5: uch_prod_thread();
    __CPROVER_ASYNC_6: uch_sel_thread();

    __CPROVER_assume(prod_done == 1 && sel_done == 1);
    fence_acq();

    assert(sel_wakes <= 1);
    /* Dekker no-lost-wakeup: cannot stay PARKED (1) after item enqueued! */
    assert(sel_st != 1);
}

int main(void) {
    fence_seq();
    verify_timed_rwlock();
    verify_timed_join_set();
    verify_uch_select_dekker();
    return 0;
}
