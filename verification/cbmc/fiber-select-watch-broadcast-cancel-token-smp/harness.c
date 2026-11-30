/*
 * Stage M42 (Phase C95): CBMC (--mm pso) Concurrent Verification Harness
 *
 * Verifies under weak store-buffer ordering (--mm pso):
 *   S1: `fiber-watch-receiver` Dekker registration vs `fiber-watch-send!`
 *       (-DMUTANT_WATCH_SKIP_DEKKER_FENCE catches lost wakeup),
 *   S2: `fiber-broadcast-receiver` Dekker registration vs `fiber-broadcast-send!`
 *       + cancel-safety when another select arm wins
 *       (-DMUTANT_BCAST_SKIP_WAKE, -DMUTANT_BCAST_CANCEL_UNSAFE),
 *   S3: Zero-channel hierarchical `fiber-cancel-token` parent -> child cascade
 *       waking a parked `fiber-select`
 *       (-DMUTANT_TOK_SKIP_SEL_WAKE).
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

static inline void wake_sel_entry(int *est, int *wakes) {
    if (!cas_seq(est, 0, 3)) {
        if (cas_seq(est, 1, 2)) {
            inc_atomic(wakes);
        }
    }
}

/* ==== S1: fiber-watch-receiver Dekker Select Handshake ==== */
static int w_ver = 0;
static int w_sel_cnt = 0;
static int w_sel_in_list = 0;
static int w_est = 0;   /* 0=REG, 1=PARKED, 2=CLAIMED, 3=EARLY */
static int w_wakes = 0;
static int w_pub_done = 0;
static int w_sel_done = 0;
static int w_sel_aborted = 0;

static void watch_pub_thread(void) {
    w_ver = 1;
#ifndef MUTANT_WATCH_SKIP_DEKKER_FENCE
    fence_seq();
#endif
    int cnt = w_sel_cnt;
    if (cnt > 0) {
        int had = 0;
        __CPROVER_atomic_begin();
        had = w_sel_in_list;
        w_sel_in_list = 0;
        w_sel_cnt = 0;
        __CPROVER_atomic_end();
        if (had) {
            wake_sel_entry(&w_est, &w_wakes);
        }
    }
    fence_rel();
    w_pub_done = 1;
}

static void watch_sel_thread(void) {
    /* Register under sel-lock */
    __CPROVER_atomic_begin();
    w_sel_in_list = 1;
    w_sel_cnt = 1;
    __CPROVER_atomic_end();

    fence_seq();
    /* Dekker readiness probe */
    if (w_ver > 0) {
        w_est = 3;
        w_sel_aborted = 1;
    } else {
        if (!cas_seq(&w_est, 0, 1)) {
            w_sel_aborted = 1;
        }
    }
    fence_rel();
    w_sel_done = 1;
}

static void verify_watch_select_dekker(void) {
    __CPROVER_ASYNC_1: watch_pub_thread();
    watch_sel_thread();

    fence_seq();
    if (w_pub_done == 1 && w_sel_done == 1) {
        /* Select MUST NOT stay parked (est == 1) after publisher updated w_ver */
        assert(w_sel_aborted == 1 || w_est == 2 || w_est == 3);
        assert(w_wakes <= 1);
    }
}

/* ==== S2: fiber-broadcast-receiver Dekker Select + Cancel-Safety ==== */
static int bc_tail = 0;
static int bc_sel_cnt = 0;
static int bc_sel_in_list = 0;
static int bc_est = 0;
static int bc_wakes = 0;
static int bc_pub_done = 0;
static int bc_sel_done = 0;
static int bc_sel_aborted = 0;
static int bc_sub_next = 0;
static int bc_other_won = 0;

static void bc_pub_thread(void) {
    bc_tail = 1;
    fence_seq();
    int cnt = bc_sel_cnt;
    if (cnt > 0) {
        int had = 0;
        __CPROVER_atomic_begin();
        had = bc_sel_in_list;
        bc_sel_in_list = 0;
        bc_sel_cnt = 0;
        __CPROVER_atomic_end();
#ifndef MUTANT_BCAST_SKIP_WAKE
        if (had) {
            wake_sel_entry(&bc_est, &bc_wakes);
        }
#endif
    }
    fence_rel();
    bc_pub_done = 1;
}

static void bc_sel_thread(void) {
    int other_wins = nondet_int();
    __CPROVER_assume(other_wins == 0 || other_wins == 1);

    if (other_wins) {
        /* Other arm won during fast poll: broadcast cursor MUST NOT advance */
#ifdef MUTANT_BCAST_CANCEL_UNSAFE
        bc_sub_next = 1;
#endif
        bc_other_won = 1;
        bc_sel_aborted = 1;
        fence_rel();
        bc_sel_done = 1;
        return;
    }

    __CPROVER_atomic_begin();
    bc_sel_in_list = 1;
    bc_sel_cnt = 1;
    __CPROVER_atomic_end();

    fence_seq();
    if (bc_tail > bc_sub_next) {
        bc_est = 3;
        bc_sel_aborted = 1;
    } else {
        if (!cas_seq(&bc_est, 0, 1)) {
            bc_sel_aborted = 1;
        }
    }
    fence_rel();
    bc_sel_done = 1;
}

static void verify_broadcast_select_dekker(void) {
    __CPROVER_ASYNC_1: bc_pub_thread();
    bc_sel_thread();

    fence_seq();
    if (bc_pub_done == 1 && bc_sel_done == 1) {
        assert(bc_sel_aborted == 1 || bc_est == 2 || bc_est == 3);
        assert(bc_wakes <= 1);
        if (bc_other_won == 1) {
            /* Cancel-safety: winning another arm never consumes broadcast cursor */
            assert(bc_sub_next == 0);
        }
    }
}

/* ==== S3: Zero-Channel Hierarchical fiber-cancel-token Select Cascade ==== */
static int tok_parent_canc = 0;
static int tok_child_canc = 0;
static int tok_child_attached = 1;
static int tok_sel_in_list = 0;
static int tok_est = 0;
static int tok_wakes = 0;
static int tok_canc_done = 0;
static int tok_sel_done = 0;
static int tok_sel_aborted = 0;

static void tok_parent_cancel_thread(void) {
    int cascade = 0;
    __CPROVER_atomic_begin();
    if (tok_parent_canc == 0) {
        tok_parent_canc = 1;
        cascade = tok_child_attached;
        tok_child_attached = 0;
    }
    __CPROVER_atomic_end();

    if (cascade) {
        int had_sel = 0;
        __CPROVER_atomic_begin();
        if (tok_child_canc == 0) {
            tok_child_canc = 1;
            had_sel = tok_sel_in_list;
            tok_sel_in_list = 0;
        }
        __CPROVER_atomic_end();
#ifndef MUTANT_TOK_SKIP_SEL_WAKE
        if (had_sel) {
            wake_sel_entry(&tok_est, &tok_wakes);
        }
#endif
    }
    fence_rel();
    tok_canc_done = 1;
}

static void tok_sel_thread(void) {
    __CPROVER_atomic_begin();
    tok_sel_in_list = 1;
    __CPROVER_atomic_end();

    fence_seq();
    if (tok_child_canc != 0) {
        tok_est = 3;
        tok_sel_aborted = 1;
    } else {
        if (!cas_seq(&tok_est, 0, 1)) {
            tok_sel_aborted = 1;
        }
    }
    fence_rel();
    tok_sel_done = 1;
}

static void verify_cancel_token_parent_cascade_select(void) {
    __CPROVER_ASYNC_1: tok_parent_cancel_thread();
    tok_sel_thread();

    fence_seq();
    if (tok_canc_done == 1 && tok_sel_done == 1) {
        assert(tok_child_canc == 1);
        assert(tok_sel_aborted == 1 || tok_est == 2 || tok_est == 3);
        assert(tok_wakes <= 1);
    }
}

int main(void) {
    fence_seq();
    int mode = nondet_int();
    __CPROVER_assume(mode >= 0 && mode <= 2);
    if (mode == 0) {
        verify_watch_select_dekker();
    } else if (mode == 1) {
        verify_broadcast_select_dekker();
    } else {
        verify_cancel_token_parent_cascade_select();
    }
    return 0;
}
