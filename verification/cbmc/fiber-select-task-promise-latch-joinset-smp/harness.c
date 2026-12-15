/*
 * Stage M43 (Phase C96): CBMC (--mm pso) Concurrent Verification Harness
 *
 * Verifies under weak store-buffer ordering (--mm pso):
 *   S1: Zero-channel `fiber-task` / `fiber-promise` completion vs `fiber-select`
 *       (-DMUTANT_TP_SKIP_SEL_WAKE catches lost wakeup),
 *   S2: Zero-channel `fiber-latch` atomic countdown 1->0 vs `fiber-select`
 *       (-DMUTANT_LATCH_SKIP_SEL_WAKE catches lost wakeup),
 *   S3: `fiber-join-set` push-result & pending==0 EOF vs `fiber-select` + cancel-safety
 *       (-DMUTANT_JS_SKIP_PUSH_WAKE, -DMUTANT_JS_CANCEL_UNSAFE).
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
static inline void wake_sel_entry(int *est, int *wakes) {
    if (!cas_seq(est, 0, 3)) {
        if (cas_seq(est, 1, 2)) {
            inc_atomic(wakes);
        }
    }
}

/* ==== S1: Zero-Channel fiber-task / fiber-promise Select ==== */
static int tp_state = 0; /* 0=PENDING, 1=OK, 2=ERR */
static int tp_val = 0;
static int tp_sel_in = 0;
static int tp_est = 0;
static int tp_wakes = 0;
static int tp_comp_done = 0;
static int tp_sel_done = 0;
static int tp_sel_aborted = 0;

static void tp_complete_thread(void) {
    tp_val = 77;
    fence_seq();
    tp_state = 1;
    fence_seq();
    int had = 0;
    __CPROVER_atomic_begin();
    had = tp_sel_in;
    tp_sel_in = 0;
    __CPROVER_atomic_end();
#ifndef MUTANT_TP_SKIP_SEL_WAKE
    if (had) wake_sel_entry(&tp_est, &tp_wakes);
#endif
    fence_rel();
    tp_comp_done = 1;
}

static void tp_sel_thread(void) {
    __CPROVER_atomic_begin();
    tp_sel_in = 1;
    __CPROVER_atomic_end();
    fence_seq();
    if (tp_state > 0) {
        tp_est = 3;
        tp_sel_aborted = 1;
    } else if (!cas_seq(&tp_est, 0, 1)) {
        tp_sel_aborted = 1;
    }
    fence_rel();
    tp_sel_done = 1;
}

static void verify_task_promise_select(void) {
    __CPROVER_ASYNC_1: tp_complete_thread();
    tp_sel_thread();
    fence_seq();
    if (tp_comp_done == 1 && tp_sel_done == 1) {
        assert(tp_sel_aborted == 1 || tp_est == 2 || tp_est == 3);
        assert(tp_wakes <= 1);
        assert(tp_val == 77);
    }
}

/* ==== S2: Zero-Channel fiber-latch Countdown Select ==== */
static int l_cnt = 1;
static int l_sel_in = 0;
static int l_est = 0;
static int l_wakes = 0;
static int l_cd_done = 0;
static int l_sel_done = 0;
static int l_sel_aborted = 0;

static void latch_countdown_thread(void) {
    if (cas_seq(&l_cnt, 1, 0)) {
        int had = 0;
        __CPROVER_atomic_begin();
        had = l_sel_in;
        l_sel_in = 0;
        __CPROVER_atomic_end();
#ifndef MUTANT_LATCH_SKIP_SEL_WAKE
        if (had) wake_sel_entry(&l_est, &l_wakes);
#endif
    }
    fence_rel();
    l_cd_done = 1;
}

static void latch_sel_thread(void) {
    __CPROVER_atomic_begin();
    l_sel_in = 1;
    __CPROVER_atomic_end();
    fence_seq();
    if (l_cnt == 0) {
        l_est = 3;
        l_sel_aborted = 1;
    } else if (!cas_seq(&l_est, 0, 1)) {
        l_sel_aborted = 1;
    }
    fence_rel();
    l_sel_done = 1;
}

static void verify_latch_countdown_select(void) {
    __CPROVER_ASYNC_1: latch_countdown_thread();
    latch_sel_thread();
    fence_seq();
    if (l_cd_done == 1 && l_sel_done == 1) {
        assert(l_cnt == 0);
        assert(l_sel_aborted == 1 || l_est == 2 || l_est == 3);
        assert(l_wakes <= 1);
    }
}

/* ==== S3: fiber-join-set Push-Result & Cancel-Safety Select ==== */
static int js_pending = 1;
static int js_done = 0;
static int js_sel_in = 0;
static int js_est = 0;
static int js_wakes = 0;
static int js_push_done = 0;
static int js_sel_done = 0;
static int js_sel_aborted = 0;
static int js_other_won = 0;

static void js_push_thread(void) {
    int had = 0;
    __CPROVER_atomic_begin();
    js_done = js_done + 1;
    had = js_sel_in;
    if (had) js_sel_in = 0;
    __CPROVER_atomic_end();
#ifndef MUTANT_JS_SKIP_PUSH_WAKE
    if (had) wake_sel_entry(&js_est, &js_wakes);
#endif
    fence_rel();
    js_push_done = 1;
}

static void js_sel_thread(void) {
    int other_wins = nondet_int();
    __CPROVER_assume(other_wins == 0 || other_wins == 1);
    if (other_wins) {
#ifdef MUTANT_JS_CANCEL_UNSAFE
        __CPROVER_atomic_begin();
        js_pending = js_pending - 1;
        __CPROVER_atomic_end();
#endif
        js_other_won = 1;
        js_sel_aborted = 1;
        fence_rel();
        js_sel_done = 1;
        return;
    }

    __CPROVER_atomic_begin();
    js_sel_in = 1;
    __CPROVER_atomic_end();
    fence_seq();
    int ready = 0;
    __CPROVER_atomic_begin();
    ready = (js_done > 0 || js_pending == 0);
    __CPROVER_atomic_end();
    if (ready) {
        js_est = 3;
        js_sel_aborted = 1;
    } else if (!cas_seq(&js_est, 0, 1)) {
        js_sel_aborted = 1;
    }
    fence_rel();
    js_sel_done = 1;
}

static void verify_joinset_push_and_eof_select(void) {
    __CPROVER_ASYNC_1: js_push_thread();
    js_sel_thread();
    fence_seq();
    if (js_push_done == 1 && js_sel_done == 1) {
        assert(js_sel_aborted == 1 || js_est == 2 || js_est == 3);
        assert(js_wakes <= 1);
        if (js_other_won == 1) {
            /* Cancel-safety: winning another arm never drops join-set result */
            assert(js_pending == 1 && js_done == 1);
        }
    }
}

int main(void) {
    fence_seq();
    int mode = nondet_int();
    __CPROVER_assume(mode >= 0 && mode <= 2);
    if (mode == 0) {
        verify_task_promise_select();
    } else if (mode == 1) {
        verify_latch_countdown_select();
    } else {
        verify_joinset_push_and_eof_select();
    }
    return 0;
}
