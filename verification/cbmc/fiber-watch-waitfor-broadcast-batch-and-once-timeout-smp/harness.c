/*
 * Stage M45 (Phase C98): CBMC PSO Concurrency Verification Harness
 *
 * Verifies under weak memory (--mm pso) with zero GCC __atomic_* builtins:
 *   1. Reactive `fiber-watch-wait-for!`: predicate is strictly evaluated outside
 *      watch mutex (`mtxHeld == 0`), and a closed watch never returns EOF if a
 *      final unseen value satisfies the predicate.
 *   2. Batched `fiber-broadcast-send-batch!` / `recv-batch!`: exact lag clamping
 *      (`consumed + lagged == next`), ring fidelity, and EOF strictly at tail.
 *   3. Timed poison-free `fiber-once-call-timeout!`: 4-state once + 5-state
 *      timed entry exclusivity (at most 1 wake), zero lost wakeups on commit or
 *      rollback, and poison-free re-initialization after timeout/rollback.
 *
 * Negative mutants (each must fail with VERIFICATION FAILED, rc=10):
 *   -DMUTANT_WATCH_HOLD_LOCK_IN_PRED
 *   -DMUTANT_WATCH_EOF_BEFORE_FINAL_SNAP
 *   -DMUTANT_BROADCAST_BATCH_SKIP_LAG_CLAMP
 *   -DMUTANT_ONCE_SKIP_TIMED_WAKE
 */

#include <assert.h>
#include <stdbool.h>
#include <stdint.h>

extern void __CPROVER_atomic_begin(void);
extern void __CPROVER_atomic_end(void);
extern void __CPROVER_fence(const char *kind, ...);
extern void __CPROVER_assume(_Bool);
extern int nondet_int(void);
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

static inline int cas_seq(int *addr, int expected, int desired) {
    int old;
    fence_seq_cst();
    __CPROVER_atomic_begin();
    old = *addr;
    if (old == expected) {
        *addr = desired;
    }
    __CPROVER_atomic_end();
    fence_seq_cst();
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
 * 1. Reactive Watch Predicate Await (`fiber-watch-wait-for!`)
 * ========================================================================= */
static int w_mtx = 0;
static int w_state = 0; /* (ver << 1) | closed */
static int w_snap_ver = 0;
static int w_snap_val = 0;
static int w_prod_done = 0;

static void watch_producer_thread(void) {
    /* Publish final matching value (val = 2, ver = 1) as atomic immutable pair, then close */
    spin_lock(&w_mtx);
    __CPROVER_atomic_begin();
    w_snap_ver = 1;
    w_snap_val = 2;
    __CPROVER_atomic_end();
    fence_rel();
    w_state = (1 << 1) | 0;
    fence_seq_cst();
    spin_unlock(&w_mtx);

    spin_lock(&w_mtx);
    w_state = (1 << 1) | 1;
    fence_seq_cst();
    spin_unlock(&w_mtx);
    w_prod_done = 1;
}

static int watch_eval_pred(int val, int holds_mtx) {
    assert(holds_mtx == 0);
    return (val >= 2);
}

static void verify_watch_waitfor(void) {
    w_mtx = 0;
    w_state = 0;
    w_snap_ver = 0;
    w_snap_val = 0;
    w_prod_done = 0;

    int rx_seen = 0;
    int rx_val = 0;
    int outcome = 0; /* 1=MATCH, 2=EOF */

__CPROVER_ASYNC_1:
    watch_producer_thread();

    /* Consumer wait-for loop (bounded 2 steps) */
    for (int step = 0; step < 2 && outcome == 0; step++) {
        int sv, sval;
        __CPROVER_atomic_begin();
        sv = w_snap_ver;
        sval = w_snap_val;
        __CPROVER_atomic_end();
        fence_acq();

        if (sv > rx_seen) {
            rx_seen = sv;
            rx_val = sval;
        }
#ifdef MUTANT_WATCH_HOLD_LOCK_IN_PRED
        spin_lock(&w_mtx);
        if (watch_eval_pred(rx_val, w_mtx)) {
            spin_unlock(&w_mtx);
            outcome = 1;
            break;
        }
        spin_unlock(&w_mtx);
#else
        if (watch_eval_pred(rx_val, 0)) {
            outcome = 1;
            break;
        }
#endif
        int st = w_state;
        fence_acq();
        if (st & 1) {
#ifdef MUTANT_WATCH_EOF_BEFORE_FINAL_SNAP
            outcome = 2;
            break;
#else
            __CPROVER_atomic_begin();
            sv = w_snap_ver;
            sval = w_snap_val;
            __CPROVER_atomic_end();
            fence_acq();
            if (sv > rx_seen) {
                rx_seen = sv;
                rx_val = sval;
            }
            outcome = watch_eval_pred(rx_val, 0) ? 1 : 2;
            break;
#endif
        }
    }

    /* If we returned EOF, watch MUST be closed AND latest value cannot satisfy pred */
    if (outcome == 2) {
        int st_end = w_state;
        fence_acq();
        assert((st_end & 1) == 1);
        assert(w_snap_val < 2);
    }
    if (outcome == 1) {
        assert(rx_val >= 2);
    }
}

/* =========================================================================
 * 2. Batched Bounded Broadcast Pub/Sub (`CAP = 2`, `RING_CAP = 2`, `MASK = 1`)
 * ========================================================================= */
#define BC_CAP 2
#define BC_MASK 1

static void verify_broadcast_batch(void) {
    int buf[2] = {0, 0};
    int tail = 0;
    int closed = 0;
    int sub_next = 0;
    int sub_lagged = 0;
    int sub_consumed = 0;

    /* Batch send 3 items: 100, 101, 102 (overwrites slot 0 with 102) */
    int send_k = 3;
    for (int i = 0; i < send_k; i++) {
        buf[(tail + i) & BC_MASK] = 100 + i;
    }
    tail += send_k;
    closed = 1;

    /* Batch receive up to 2 items */
    int oldest = (tail > BC_CAP) ? (tail - BC_CAP) : 0;
    int nxt = sub_next;
#ifndef MUTANT_BROADCAST_BATCH_SKIP_LAG_CLAMP
    if (nxt < oldest) {
        sub_lagged += (oldest - nxt);
        nxt = oldest;
        sub_next = nxt;
    }
#endif
    int avail = tail - nxt;
    int take = (avail < 2) ? avail : 2;
    int out[2] = {0, 0};
    for (int i = 0; i < take; i++) {
        out[i] = buf[(nxt + i) & BC_MASK];
    }
    sub_next = nxt + take;
    sub_consumed += take;

    /* Exact lag & element fidelity assertions */
    assert(take == 2);
    assert(sub_lagged == 1);
    assert(out[0] == 101);
    assert(out[1] == 102);
    assert(sub_consumed + sub_lagged == sub_next);
    assert(sub_next == tail);
    assert(closed == 1);
}

/* =========================================================================
 * 3. Timed Poison-Free Waiter-Bit Once (`fiber-once-call-timeout!`)
 * ========================================================================= */
/* once_state: 0=UNINIT, 1=RUNNING, 2=DONE, 3=RUNNING_WAITERS */
/* entry_state: 0=ARMING, 1=PARKED, 2=WOKEN, 3=EARLY_WOKEN, 4=TIMED_OUT */
static int once_state = 1;
static int once_val = 0;
static int once_lock = 0;
static int once_has_tw = 0;
static int tw_est = 0;
static int tw_woken_count = 0;
static int tw_woken_val = 0; /* 1=retry(finish), 2=timeout */
static int init_finished = 0;
static int timer_finished = 0;
static int timer_enabled = 0;

static int timed_entry_claim(void) {
    for (int i = 0; i < 3; i++) {
        int s = tw_est;
        fence_acq();
        if (s == 1) {
            if (cas_seq(&tw_est, 1, 2) == 1) {
                return 1; /* woken from parked */
            }
        } else if (s == 0) {
            if (cas_seq(&tw_est, 0, 3) == 0) {
                return 2; /* early wake */
            }
        } else {
            return 0;
        }
    }
    return 0;
}

static void timed_entry_timeout(void) {
    for (int i = 0; i < 3; i++) {
        int s = tw_est;
        fence_acq();
        if (s == 1) {
            if (cas_seq(&tw_est, 1, 4) == 1) {
                __CPROVER_atomic_begin();
                tw_woken_count++;
                tw_woken_val = 2;
                __CPROVER_atomic_end();
                return;
            }
        } else if (s == 0) {
            if (cas_seq(&tw_est, 0, 4) == 0) {
                return;
            }
        } else {
            return;
        }
    }
}

static void once_initializer_thread(int do_rollback) {
    if (!do_rollback) {
        once_val = 42;
        fence_rel();
        if (cas_seq(&once_state, 1, 2) != 1) {
            spin_lock(&once_lock);
            once_state = 2;
            fence_seq_cst();
            int had_tw = once_has_tw;
            once_has_tw = 0;
            spin_unlock(&once_lock);
#ifndef MUTANT_ONCE_SKIP_TIMED_WAKE
            if (had_tw) {
                int c = timed_entry_claim();
                if (c == 1) {
                    __CPROVER_atomic_begin();
                    tw_woken_count++;
                    tw_woken_val = 1;
                    __CPROVER_atomic_end();
                }
            }
#endif
        }
    } else {
        if (cas_seq(&once_state, 1, 0) != 1) {
            spin_lock(&once_lock);
            once_state = 0;
            fence_seq_cst();
            int had_tw = once_has_tw;
            once_has_tw = 0;
            spin_unlock(&once_lock);
#ifndef MUTANT_ONCE_SKIP_TIMED_WAKE
            if (had_tw) {
                int c = timed_entry_claim();
                if (c == 1) {
                    __CPROVER_atomic_begin();
                    tw_woken_count++;
                    tw_woken_val = 1;
                    __CPROVER_atomic_end();
                }
            }
#endif
        }
    }
    fence_rel();
    init_finished = 1;
}

static void once_timer_thread(void) {
    if (timer_enabled) {
        timed_entry_timeout();
    }
    fence_rel();
    timer_finished = 1;
}

static void verify_once_timeout(void) {
    once_state = 1;
    once_val = 0;
    once_lock = 0;
    once_has_tw = 0;
    tw_est = 0;
    tw_woken_count = 0;
    tw_woken_val = 0;
    init_finished = 0;
    timer_finished = 0;
    timer_enabled = nondet_bool() ? 1 : 0;
    int do_rollback = nondet_bool() ? 1 : 0;

    /* Timed waiter attempts to park under once_lock */
    int parked = 0;
    int waiter_outcome = 0; /* 1=retry, 2=timeout */

__CPROVER_ASYNC_2:
    once_initializer_thread(do_rollback);

    spin_lock(&once_lock);
    int s = once_state;
    fence_acq();
    if (s == 1) {
        if (cas_seq(&once_state, 1, 3) == 1) {
            once_has_tw = 1;
            parked = 1;
        }
    } else if (s == 3) {
        once_has_tw = 1;
        parked = 1;
    }
    spin_unlock(&once_lock);

    if (parked) {
__CPROVER_ASYNC_3:
        once_timer_thread();

        int prev = cas_seq(&tw_est, 0, 1);
        if (prev == 0) {
            /* Waiter parked: MUST be woken exactly once once initializer & timer settle */
            __CPROVER_assume(init_finished == 1 && timer_finished == 1);
            fence_acq();
            assert(tw_woken_count == 1);
            waiter_outcome = tw_woken_val;
        } else {
            /* Early wake (3) or early timeout (4): parked wake count must be 0 */
            __CPROVER_assume(init_finished == 1 && timer_finished == 1);
            fence_acq();
            assert(tw_woken_count == 0);
            waiter_outcome = (prev == 3) ? 1 : 2;
        }
    } else {
        waiter_outcome = 1;
    }

    __CPROVER_assume(init_finished == 1);
    fence_acq();
    /* Single-wake exclusivity */
    assert(tw_woken_count <= 1);
    /* Poison-free final state */
    if (!do_rollback) {
        assert(once_state == 2);
        assert(once_val == 42);
    } else {
        assert(once_state == 0);
    }
    assert(waiter_outcome == 1 || waiter_outcome == 2);
}

int main(void) {
    verify_watch_waitfor();
    verify_broadcast_batch();
    verify_once_timeout();
    return 0;
}
