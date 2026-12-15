/*
 * Stage M34 (Phase C87) — CBMC (--mm pso) Concurrent Verification Harness
 *
 * Verifies:
 *   S1: Dekker lock-free timed fiber-oneshot-recv-timeout! racing with
 *       concurrent send! and timer expiration (no lost timeout, no double wake,
 *       clean EMPTY(0) revert on timeout).
 *   S2: Lock-free %timer-cancel! CAS(0->1) vs %timer-loop fire + %th-compact!
 *       in-place compaction (at-most-once fire, zero live timer dropped).
 *   S3: Wait-free fiber-promise-try-await release/acquire payload visibility.
 *
 * Negative mutants:
 *   -DMUTANT_ONESHOT_SKIP_DEKKER_RECHECK
 *   -DMUTANT_ONESHOT_TIMEOUT_NO_CAS4
 *   -DMUTANT_TIMER_COMPACT_DROPS_LIVE
 *   -DMUTANT_PROMISE_PUBLISH_BEFORE_VAL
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
    if (*p == expected) {
        *p = desired;
        ok = 1;
    }
    fence_seq();
    __CPROVER_atomic_end();
    return ok;
}
static inline void inc_atomic(int *p) {
    __CPROVER_atomic_begin();
    *p = *p + 1;
    __CPROVER_atomic_end();
}

/* ==== S1: Dekker Lock-Free Timed fiber-oneshot-recv-timeout! ==== */
/* States: 0=EMPTY, 1=SENDING, 2=SENT, 3=PARKING, 4=WAITING,
           5=HANDOFF_VAL, 8=UNPARKING */
static int os_st;
static int os_fk;
static int os_val;
static int tstate;          /* 0=ARMED, 1=FIRED */
static int wake_cnt;
static int parker_res;      /* 0=NONE, 1=VAL, 2=TIMEOUT */
static int parker_done;
static int sender_done;
static int timer_done;

static void oneshot_unpark_timeout(int expected_fk) {
    int s = os_st;
    fence_acq();
    if (s == 4) {
#ifdef MUTANT_ONESHOT_TIMEOUT_NO_CAS4
        /* BUG: wakes fk without claiming CAS(4 -> 8) */
        if (os_fk == expected_fk) {
            inc_atomic(&wake_cnt);
            parker_res = 2;
            fence_rel();
            parker_done = 1;
        }
        return;
#else
        if (cas_seq(&os_st, 4, 8)) {
            if (os_fk == expected_fk) {
                os_fk = 0;
                fence_rel();
                os_st = 0;
                inc_atomic(&wake_cnt);
                parker_res = 2;
                fence_rel();
                parker_done = 1;
            } else {
                fence_rel();
                os_st = 4;
            }
            return;
        }
#endif
    }
}

static void oneshot_timer_thread(void) {
    /* Dekker step 1: publish tstate = 1 (seq_cst) before checking os_st */
    tstate = 1;
    fence_seq();
    int s = os_st;
    if (s == 3) {
        fence_seq();
        s = os_st;
    }
    if (s == 4) {
        oneshot_unpark_timeout(77);
    }
    fence_rel();
    timer_done = 1;
}

static void oneshot_sender_thread(void) {
    int s = os_st;
    fence_acq();
    if (s == 0) {
        if (cas_seq(&os_st, 0, 1)) {
            os_val = 42;
            fence_rel();
            os_st = 2;
        }
    } else if (s == 4) {
        if (cas_seq(&os_st, 4, 5)) {
            os_fk = 0;
            os_val = 42;
            inc_atomic(&wake_cnt);
            parker_res = 1;
            fence_rel();
            parker_done = 1;
        }
    }
    fence_rel();
    sender_done = 1;
}

static void oneshot_parker_thread(void) {
    if (cas_seq(&os_st, 0, 3)) {
        os_fk = 77;
        /* Dekker step 1: publish os_st = 4 (seq_cst) */
        fence_seq();
        os_st = 4;
        fence_seq();
#ifndef MUTANT_ONESHOT_SKIP_DEKKER_RECHECK
        /* Dekker step 2: re-check tstate (seq_cst) */
        if (tstate != 0) {
            oneshot_unpark_timeout(77);
        }
#endif
    } else {
        int s2 = os_st;
        fence_acq();
        if (s2 == 2) {
            assert(os_val == 42);
            parker_res = 1;
            fence_rel();
            parker_done = 1;
        }
    }
}

static void verify_oneshot_timeout_dekker(void) {
    os_st = 0;
    os_fk = 0;
    os_val = 0;
    tstate = 0;
    wake_cnt = 0;
    parker_res = 0;
    parker_done = 0;
    sender_done = 0;
    timer_done = 0;

    int run_sender = nondet_int();
    __CPROVER_assume(run_sender == 0 || run_sender == 1);

    __CPROVER_ASYNC_1: oneshot_timer_thread();
    if (run_sender) {
        __CPROVER_ASYNC_2: oneshot_sender_thread();
    } else {
        sender_done = 1;
    }
    oneshot_parker_thread();

    __CPROVER_assume(timer_done == 1 && sender_done == 1);
    fence_acq();

    /* Never double-woken */
    assert(wake_cnt <= 1);
    /* Dekker liveness: without sender, parker MUST wake with TIMEOUT & clean os_st == 0 */
    if (!run_sender) {
        assert(parker_done == 1);
        assert(parker_res == 2);
        assert(os_st == 0);
    }
    if (parker_res == 1) {
        assert(os_val == 42);
    }
}

/* ==== S2: Timer Lock-Free Cancel CAS(0->1) + In-Place Compaction ==== */
static int tn_st[3];
static int tn_fired[3];
static int tw_fire_done;
static int tw_cancel_done;

static void timer_cancel0(void) {
    cas_seq(&tn_st[0], 0, 1);
    fence_rel();
    tw_cancel_done = 1;
}

static void timer_fire0(void) {
    if (cas_seq(&tn_st[0], 0, 1)) {
        inc_atomic(&tn_fired[0]);
    }
    fence_rel();
    tw_fire_done = 1;
}

static void verify_timer_cancel_and_compact(void) {
    tn_st[0] = 0;
    tn_st[1] = 1; /* already cancelled */
    tn_st[2] = 0; /* live */
    tn_fired[0] = 0;
    tn_fired[1] = 0;
    tn_fired[2] = 0;
    tw_fire_done = 0;
    tw_cancel_done = 0;

    __CPROVER_ASYNC_3: timer_cancel0();
    __CPROVER_ASYNC_4: timer_fire0();

    __CPROVER_assume(tw_cancel_done == 1 && tw_fire_done == 1);
    fence_acq();

    /* At most one fire */
    assert(tn_fired[0] <= 1);

    /* Simulate in-place compaction under tw.mtx */
    int kept[3];
    int k = 0;
    for (int i = 0; i < 3; i++) {
        int s = tn_st[i];
#ifdef MUTANT_TIMER_COMPACT_DROPS_LIVE
        if (s == 0 && i != 2) kept[k++] = i;
#else
        if (s == 0) kept[k++] = i;
#endif
    }
    assert(k == 1);
    assert(kept[0] == 2);
}

/* ==== S3: Wait-Free fiber-promise-try-await Release/Acquire Visibility ==== */
static int prom_st;
static int prom_val;
static int prom_done;

static void prom_producer(void) {
#ifdef MUTANT_PROMISE_PUBLISH_BEFORE_VAL
    prom_st = 2;
    prom_val = 99;
#else
    prom_val = 99;
    fence_rel();
    prom_st = 2;
#endif
    fence_rel();
    prom_done = 1;
}

static void verify_promise_try_await(void) {
    prom_st = 0;
    prom_val = 0;
    prom_done = 0;

    __CPROVER_ASYNC_5: prom_producer();

    int s = prom_st;
    fence_acq();
    if (s == 2) {
        assert(prom_val == 99);
    }
    __CPROVER_assume(prom_done == 1);
}

int main(void) {
    verify_oneshot_timeout_dekker();
    verify_timer_cancel_and_compact();
    verify_promise_try_await();
    return 0;
}
