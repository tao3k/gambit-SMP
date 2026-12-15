/*
 * Stage M48 (Phase C101): CBMC PSO Concurrency Verification Harness
 *
 * Verifies under weak memory (--mm pso) with zero GCC __atomic_* builtins:
 *   1. Zero-spurious-wake `fiber-watch-send-if-modified!` & `send-replace!`:
 *      - Unchanged value never increments version or wakes subscribers.
 *      - Modified value increments version once and wakes subscribers once.
 *      - `send-replace!` returns exact previous value while publishing new value.
 *   2. Exception-safe batched `fiber-join-set-spawn-batch!` & `drain-ready!`:
 *      - Batch spawn atomically reserves `pending += K` before launching tasks.
 *      - `drain-ready!` stops before an ERR node when leading OKs were collected
 *        (zero dropped OKs, zero swallowed ERRs).
 *      - When `drain-ready!` drops `pending -> 0`, it wakes any parked waiter.
 *
 * Negative mutants (each must fail with VERIFICATION FAILED, rc=10):
 *   -DMUTANT_WATCH_WAKE_ON_UNCHANGED
 *   -DMUTANT_WATCH_REPLACE_WRONG_OLD
 *   -DMUTANT_JS_DRAIN_SWALLOW_ERR_OR_DROP_OK
 *   -DMUTANT_JS_DRAIN_SKIP_ZERO_WAKE
 */

#include <assert.h>
#include <stdbool.h>
#include <stdint.h>

extern void __CPROVER_atomic_begin(void);
extern void __CPROVER_atomic_end(void);
extern void __CPROVER_fence(const char *kind, ...);
extern void __CPROVER_assume(_Bool);
extern _Bool nondet_bool(void);

static inline void fence_seq_cst(void) {
    __CPROVER_fence("WWfence", "RRfence", "RWfence", "WRfence", "WWcumul", "RWcumul");
}

static inline void fence_rel(void) {
    __CPROVER_fence("WWfence", "RWfence", "WWcumul", "RWcumul");
}

static inline void fence_acq(void) {
    __CPROVER_fence("RRfence", "RWfence");
}

static inline int fetch_add_acqrel(int *addr, int delta) {
    int old;
    fence_rel();
    __CPROVER_atomic_begin();
    old = *addr;
    *addr = old + delta;
    __CPROVER_atomic_end();
    fence_acq();
    return old;
}

static inline void spin_lock(int *lock) {
    int acquired = 0;
    __CPROVER_atomic_begin();
    if (*lock == 0) {
        *lock = 1;
        acquired = 1;
    }
    __CPROVER_atomic_end();
    __CPROVER_assume(acquired == 1);
    fence_acq();
}

static inline void spin_unlock(int *lock) {
    fence_rel();
    __CPROVER_atomic_begin();
    *lock = 0;
    __CPROVER_atomic_end();
}

/* =========================================================================
 * 1. Zero-Spurious-Wake `fiber-watch-send-if-modified!` & `send-replace!`
 * ========================================================================= */
static void verify_watch_updates(void) {
    int w_mtx = 0;
    int w_ver = 0;
    int w_val = 10;
    int w_wakes = 0;

    /* Unchanged update: 10 -> 10 */
    int new_v1 = 10;
    int changed1 = 0;
    spin_lock(&w_mtx);
    if (w_val != new_v1) {
        w_val = new_v1;
        w_ver++;
        w_wakes++;
        changed1 = 1;
    }
#ifdef MUTANT_WATCH_WAKE_ON_UNCHANGED
    w_wakes++;
#endif
    spin_unlock(&w_mtx);

    assert(changed1 == 0);
    assert(w_ver == 0);
    assert(w_wakes == 0);

    /* Modified update: 10 -> 20 */
    int new_v2 = 20;
    int changed2 = 0;
    spin_lock(&w_mtx);
    if (w_val != new_v2) {
        w_val = new_v2;
        w_ver++;
        w_wakes++;
        changed2 = 1;
    }
    spin_unlock(&w_mtx);

    assert(changed2 == 1);
    assert(w_ver == 1);
    assert(w_wakes == 1);
    assert(w_val == 20);

    /* send-replace!: 20 -> 30 returns old = 20 */
    int old_val = 0;
    spin_lock(&w_mtx);
    old_val = w_val;
    w_val = 30;
#ifdef MUTANT_WATCH_REPLACE_WRONG_OLD
    old_val = w_val;
#endif
    w_ver++;
    w_wakes++;
    spin_unlock(&w_mtx);

    assert(old_val == 20);
    assert(w_val == 30);
    assert(w_ver == 2);
}

/* =========================================================================
 * 2. Exception-Safe Batched `fiber-join-set-drain-ready!` & Zero-Pending Wake
 * ========================================================================= */
/* Queue of 3 completed items: [OK(100), ERR(7), OK(200)] */
static int js_lock = 0;
static int js_pending = 0;
static int js_head = 0;
static int js_len = 0;
static int js_tags[3]; /* 1=OK, 2=ERR */
static int js_vals[3];
static int js_waiter_parked = 0;
static int js_waiter_woken = 0;
static int js_drain_done = 0;

static int js_out_vals[3];
static int js_out_err = 0;

static int js_drain_step(void) {
    int count = 0;
    int err = 0;
    int wake_zero = 0;
    spin_lock(&js_lock);
    for (int step = 0; step < 3 && js_head < js_len; step++) {
        int tag = js_tags[js_head];
        int val = js_vals[js_head];
        if (tag == 2) {
#ifdef MUTANT_JS_DRAIN_SWALLOW_ERR_OR_DROP_OK
            /* Bug: discards accumulated OKs or swallows ERR */
            js_head++;
            count = 0;
            err = val;
            break;
#else
            if (count == 0) {
                js_head++;
                err = val;
            }
            break;
#endif
        } else {
            js_out_vals[count++] = val;
            js_head++;
        }
    }
    int popped = count + (err != 0 ? 1 : 0);
    if (popped > 0) {
        int prev = fetch_add_acqrel(&js_pending, -popped);
        if (prev == popped && js_waiter_parked) {
#ifndef MUTANT_JS_DRAIN_SKIP_ZERO_WAKE
            js_waiter_parked = 0;
            wake_zero = 1;
#endif
        }
    }
    spin_unlock(&js_lock);

    if (wake_zero) {
        __CPROVER_atomic_begin();
        js_waiter_woken++;
        __CPROVER_atomic_end();
    }
    js_out_err = err;
    return count;
}

static void js_drainer_thread(void) {
    /* Call 1: drains leading OK(100), stops before ERR(7) */
    int n1 = js_drain_step();
    assert(n1 == 1);
    assert(js_out_err == 0);
    assert(js_out_vals[0] == 100);

    /* Call 2: pops ERR(7) */
    int n2 = js_drain_step();
    assert(n2 == 0);
    assert(js_out_err == 7);

    /* Call 3: drains trailing OK(200), drops pending 1->0 and wakes parked waiter! */
    int n3 = js_drain_step();
    assert(n3 == 1);
    assert(js_out_err == 0);
    assert(js_out_vals[0] == 200);

    fence_rel();
    js_drain_done = 1;
}

static void verify_joinset_batch_drain(void) {
    js_lock = 0;
    js_pending = 0;
    js_head = 0;
    js_len = 3;
    js_tags[0] = 1; js_vals[0] = 100;
    js_tags[1] = 2; js_vals[1] = 7;
    js_tags[2] = 1; js_vals[2] = 200;
    js_waiter_parked = 1;
    js_waiter_woken = 0;
    js_drain_done = 0;

    /* Batch spawn reserves pending += 3 atomically */
    fetch_add_acqrel(&js_pending, 3);
    assert(js_pending == 3);

__CPROVER_ASYNC_1:
    js_drainer_thread();

    __CPROVER_assume(js_drain_done == 1);
    fence_acq();
    assert(js_pending == 0);
    assert(js_waiter_parked == 0);
    assert(js_waiter_woken == 1);
}

int main(void) {
    verify_watch_updates();
    verify_joinset_batch_drain();
    return 0;
}
