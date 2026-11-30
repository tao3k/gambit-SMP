/*
 * Stage M47 (Phase C100): CBMC PSO Concurrency Verification Harness
 *
 * Verifies under weak memory (--mm pso) with zero GCC __atomic_* builtins:
 *   1. Deterministic biased select (`(biased:)`): always picks the lowest ready
 *      arm index in declaration order (0 before 1 before 2).
 *   2. Concurrent `fiber-join-all-timeout` & hedged `fiber-race-timeout`:
 *      - `join-all-timeout` delivers OK strictly when `rem` drops 1->0.
 *      - `race-timeout` delivers ERR strictly when ALL branches fail, surviving
 *        partial errors when a sibling succeeds.
 *   3. Concurrent `fiber-pool-submit-batch!` vs `fiber-pool-close!`:
 *      - Single pending admission under `pool.lock` guarantees `qch` is NEVER
 *        closed while an admitted batch is still pushing jobs.
 *
 * Negative mutants (each must fail with VERIFICATION FAILED, rc=10):
 *   -DMUTANT_BIASED_SELECT_ROTATES
 *   -DMUTANT_RACE_FAIL_ON_FIRST_ERROR
 *   -DMUTANT_JOIN_ALL_EARLY_DELIVER
 *   -DMUTANT_POOL_CLOSE_SKIP_PENDING_WAIT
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
 * 1. Deterministic Biased Select Priority
 * ========================================================================= */
static void verify_biased_select(void) {
    int ready[3];
    ready[0] = nondet_bool() ? 1 : 0;
    ready[1] = nondet_bool() ? 1 : 0;
    ready[2] = nondet_bool() ? 1 : 0;
    __CPROVER_assume(ready[0] || ready[1] || ready[2]);

    int start = 0;
#ifdef MUTANT_BIASED_SELECT_ROTATES
    start = 1; /* Bug: rotates away from arm 0 in biased mode! */
#endif
    int winner = -1;
    for (int step = 0; step < 3; step++) {
        int idx = (start + step) % 3;
        if (ready[idx]) {
            winner = idx;
            break;
        }
    }
    assert(winner >= 0 && winner < 3);
    assert(ready[winner] == 1);
    for (int j = 0; j < winner; j++) {
        assert(ready[j] == 0);
    }
}

/* =========================================================================
 * 2. Concurrent `fiber-join-all-timeout` & Hedged `fiber-race-timeout`
 * ========================================================================= */
static int ja_rem = 2;
static int ja_prom = 0; /* 0=PENDING, 2=OK, 3=ERR */
static int ja_res[2] = {0, 0};
static int ja_b0_done = 0;
static int ja_b1_done = 0;

static void ja_branch(int idx, int val) {
    ja_res[idx] = val;
    fence_rel();
    int old = fetch_add_acqrel(&ja_rem, -1);
#ifdef MUTANT_JOIN_ALL_EARLY_DELIVER
    if (old >= 1) {
        cas_seq(&ja_prom, 0, 2);
    }
#else
    if (old == 1) {
        cas_seq(&ja_prom, 0, 2);
    }
#endif
    if (idx == 0) ja_b0_done = 1;
    else ja_b1_done = 1;
}

static void verify_join_all_timeout(void) {
    ja_rem = 2;
    ja_prom = 0;
    ja_res[0] = 0;
    ja_res[1] = 0;
    ja_b0_done = 0;
    ja_b1_done = 0;

__CPROVER_ASYNC_1:
    ja_branch(0, 11);

__CPROVER_ASYNC_2:
    ja_branch(1, 22);

    /* If promise is already OK, BOTH results MUST be published! */
    int st = ja_prom;
    fence_acq();
    if (st == 2) {
        assert(ja_res[0] == 11);
        assert(ja_res[1] == 22);
    }
    __CPROVER_assume(ja_b0_done == 1 && ja_b1_done == 1);
    fence_acq();
    assert(ja_prom == 2);
    assert(ja_res[0] == 11 && ja_res[1] == 22);
}

static int rc_errs = 0;
static int rc_prom = 0; /* 0=PENDING, 2=OK, 3=ERR */
static int rc_val = 0;
static int rc_b0_done = 0;
static int rc_b1_done = 0;

static void rc_branch_err(void) {
    int prev = fetch_add_acqrel(&rc_errs, 1);
#ifdef MUTANT_RACE_FAIL_ON_FIRST_ERROR
    cas_seq(&rc_prom, 0, 3);
#else
    if (prev + 1 == 2) {
        cas_seq(&rc_prom, 0, 3);
    }
#endif
    rc_b0_done = 1;
}

static void rc_branch_ok(void) {
    rc_val = 99;
    fence_rel();
    cas_seq(&rc_prom, 0, 2);
    rc_b1_done = 1;
}

static void verify_race_timeout_hedged(void) {
    rc_errs = 0;
    rc_prom = 0;
    rc_val = 0;
    rc_b0_done = 0;
    rc_b1_done = 0;

__CPROVER_ASYNC_3:
    rc_branch_err();

__CPROVER_ASYNC_4:
    rc_branch_ok();

    __CPROVER_assume(rc_b0_done == 1 && rc_b1_done == 1);
    fence_acq();
    /* One branch failed and one succeeded -> hedged race MUST succeed with 99! */
    assert(rc_prom == 2);
    assert(rc_val == 99);
}

/* =========================================================================
 * 3. Concurrent `fiber-pool-submit-batch!` vs `fiber-pool-close!`
 * ========================================================================= */
static int pool_lock = 0;
static int pool_closed = 0;
static int pool_pending = 0;
static int pool_qch_closed = 0;
static int pool_send_violation = 0;
static int pool_sub_done = 0;
static int pool_cls_done = 0;

static void pool_submit_batch_thread(void) {
    int open = 0;
    spin_lock(&pool_lock);
    if (pool_closed == 0) {
        fetch_add_acqrel(&pool_pending, 1);
        open = 1;
    }
    spin_unlock(&pool_lock);

    if (open) {
        /* Batch enqueue onto qch: qch MUST NOT be closed yet! */
        int qc = pool_qch_closed;
        fence_acq();
        if (qc != 0) {
            pool_send_violation = 1;
        }
        fetch_add_acqrel(&pool_pending, -1);
    }
    fence_rel();
    pool_sub_done = 1;
}

static void pool_close_thread(void) {
    int do_close = 0;
    spin_lock(&pool_lock);
    if (pool_closed == 0) {
        pool_closed = 1;
        fence_seq_cst();
        do_close = 1;
    }
    spin_unlock(&pool_lock);

    if (do_close) {
#ifndef MUTANT_POOL_CLOSE_SKIP_PENDING_WAIT
        __CPROVER_assume(pool_pending == 0);
        fence_acq();
#endif
        pool_qch_closed = 1;
        fence_seq_cst();
    }
    fence_rel();
    pool_cls_done = 1;
}

static void verify_pool_batch_close(void) {
    pool_lock = 0;
    pool_closed = 0;
    pool_pending = 0;
    pool_qch_closed = 0;
    pool_send_violation = 0;
    pool_sub_done = 0;
    pool_cls_done = 0;

__CPROVER_ASYNC_5:
    pool_submit_batch_thread();

__CPROVER_ASYNC_6:
    pool_close_thread();

    __CPROVER_assume(pool_sub_done == 1 && pool_cls_done == 1);
    fence_acq();
    assert(pool_send_violation == 0);
    assert(pool_qch_closed == 1);
    assert(pool_pending == 0);
}

int main(void) {
    verify_biased_select();
    verify_join_all_timeout();
    verify_race_timeout_hedged();
    verify_pool_batch_close();
    return 0;
}
