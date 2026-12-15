/*
 * Stage M40 (Phase C93) — CBMC (--mm pso) Concurrent Verification Harness
 *
 * Verifies:
 *   S1: 9-state cancel-safe fiber-oneshot in fiber-select (SELECT_WAITING=9):
 *       concurrent send! vs select park & unregister (cancel-safety + clean
 *       rollback 9->0 + Dekker no-lost-wakeup).
 *   S2: Direct single-channel fiber-send-timeout! racing channel close!:
 *       immediate wakeup + closed-channel error (zero spin, zero lost wakeup).
 *
 * Negative mutants:
 *   -DMUTANT_OS_SEL_SEND_DROPS_PAYLOAD
 *   -DMUTANT_OS_SEL_UNREG_LEAVES_STATE_9
 *   -DMUTANT_OS_SEL_SKIP_WAKE
 *   -DMUTANT_SEND_TO_CLOSE_NO_WAKE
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
static inline void inc_atomic(int *p) {
    __CPROVER_atomic_begin();
    *p = *p + 1;
    __CPROVER_atomic_end();
}

/* ==== S1: 9-State Cancel-Safe Oneshot Select ==== */
/* os_st: 0=EMPTY, 2=SENT, 9=SELECT_WAITING */
static int os_st = 0;
static int os_val = 0;
static int os_sent = 0;
static int sel_st = 0; /* 0=REG, 1=PARKED, 2=CLAIMED, 3=EARLY */
static int sel_wakes = 0;
static int os_prod_done = 0;
static int os_sel_done = 0;
static int do_send = 0;

static void os_prod_thread(void) {
    if (do_send) {
        if (cas_seq(&os_st, 0, 2)) {
            os_val = 99;
            os_sent = 1;
        } else if (cas_seq(&os_st, 9, 2)) {
#ifndef MUTANT_OS_SEL_SEND_DROPS_PAYLOAD
            os_val = 99;
#endif
            os_sent = 1;
            fence_seq();
#ifndef MUTANT_OS_SEL_SKIP_WAKE
            if (!cas_seq(&sel_st, 0, 3)) {
                if (cas_seq(&sel_st, 1, 2)) {
                    inc_atomic(&sel_wakes);
                }
            }
#endif
        }
    }
    fence_rel();
    os_prod_done = 1;
}

static void os_sel_thread(void) {
    /* Register 0 -> 9 */
    int regged = cas_seq(&os_st, 0, 9);
    fence_seq();
    if (os_st == 2) {
        sel_st = 3;
    } else if (regged) {
        cas_seq(&sel_st, 0, 1);
    }
    /* If no producer ran, simulate another select arm winning -> unregister 9 -> 0 */
    if (!do_send) {
        if (cas_seq(&sel_st, 1, 2)) {
            inc_atomic(&sel_wakes);
        }
#ifndef MUTANT_OS_SEL_UNREG_LEAVES_STATE_9
        cas_seq(&os_st, 9, 0);
#endif
    }
    fence_rel();
    os_sel_done = 1;
}

static void verify_oneshot_select(void) {
    do_send = nondet_int();
    __CPROVER_assume(do_send == 0 || do_send == 1);
    fence_seq();

    __CPROVER_ASYNC_1: os_prod_thread();
    __CPROVER_ASYNC_2: os_sel_thread();

    __CPROVER_assume(os_prod_done == 1 && os_sel_done == 1);
    fence_acq();

    assert(sel_wakes <= 1);
    if (do_send) {
        assert(os_sent == 1);
        assert(os_st == 2 && os_val == 99);
        assert(sel_st != 1);
    } else {
        /* Unregistered without send -> MUST restore EMPTY (0) for subsequent reuse! */
        assert(os_st == 0);
    }
}

/* ==== S2: Direct fiber-send-timeout! vs channel close! ==== */
static int ch_closed = 0;
static int ch_sw_reg = 0;
static int sw_st = 0; /* 0=REG, 1=PARKED, 2=CLAIMED, 3=EARLY */
static int sw_wakes = 0;
static int sw_done = 0;
static int cls_done = 0;

static void ch_close_thread(void) {
    ch_closed = 1;
    fence_seq();
#ifndef MUTANT_SEND_TO_CLOSE_NO_WAKE
    if (ch_sw_reg == 1) {
        if (!cas_seq(&sw_st, 0, 3)) {
            if (cas_seq(&sw_st, 1, 2)) {
                inc_atomic(&sw_wakes);
            }
        }
    }
#endif
    fence_rel();
    cls_done = 1;
}

static void send_to_thread(void) {
    ch_sw_reg = 1;
    fence_seq();
    if (ch_closed == 1) {
        sw_st = 3;
    } else {
        cas_seq(&sw_st, 0, 1);
    }
    fence_rel();
    sw_done = 1;
}

static void verify_send_timeout_close(void) {
    __CPROVER_ASYNC_3: ch_close_thread();
    __CPROVER_ASYNC_4: send_to_thread();

    __CPROVER_assume(sw_done == 1 && cls_done == 1);
    fence_acq();

    assert(sw_wakes <= 1);
    assert(ch_closed == 1);
    /* Waiter MUST NOT stay parked (1) after channel closed! */
    assert(sw_st != 1);
}

int main(void) {
    fence_seq();
    verify_oneshot_select();
    verify_send_timeout_close();
    return 0;
}
