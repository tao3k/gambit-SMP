/*
 * Stage M46 (Phase C99): CBMC PSO Concurrency Verification Harness
 *
 * Verifies under weak memory (--mm pso) with zero GCC __atomic_* builtins:
 *   1. Generation-safe timed reusable barrier (`fiber-barrier-wait-timeout!`):
 *      - Under-lock purging of timed-out entries (`est == 4`) before checking
 *        `rem == 1`, guaranteeing generation `0 -> 1` advances strictly when
 *        PARTIES live fibers participate.
 *      - Zero double-refund between arriver purge and post-timeout unlink.
 *      - Single-wake exclusivity for timed waiter (`wake_count <= 1`).
 *   2. Cancel-safe native `fiber-notify` in `fiber-select`:
 *      - Wait-free `CAS(1 -> 0)` permit consumption.
 *      - `notify_one` wakes parked select entry by storing permit (`state = 1`).
 *      - Cancelling select (winning another arm) NEVER drops a stored permit.
 *
 * Negative mutants (each must fail with VERIFICATION FAILED, rc=10):
 *   -DMUTANT_BARRIER_DOUBLE_REFUND
 *   -DMUTANT_BARRIER_COUNT_TIMED_OUT_ENTRY
 *   -DMUTANT_NOTIFY_SKIP_SEL_WAKE
 *   -DMUTANT_NOTIFY_DROP_PERMIT_ON_SELECT_CANCEL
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
 * 1. Generation-Safe Timed Reusable Barrier (PARTIES = 2)
 * ========================================================================= */
#define BAR_PARTIES 2

static int bar_lock = 0;
static int bar_rem = BAR_PARTIES;
static int bar_gen = 0;
static int bar_timed_in_q = 0;
static int bar_wait_q = 0;
static int bar_f0_est = 0; /* 0=ARMING, 1=PARKED, 2=WOKEN, 3=EARLY, 4=TIMED_OUT */
static int bar_f0_wakes = 0;
static int bar_f0_outcome = 0; /* 1=FOLLOWER, 2=TIMEOUT */
static int bar_gen0_live_count = 0;
static int bar_timer_done = 0;
static int bar_arriver_done = 0;

static int bar_claim_entry(void) {
    for (int i = 0; i < 3; i++) {
        int s = bar_f0_est;
        fence_acq();
        if (s == 1) {
            if (cas_seq(&bar_f0_est, 1, 2) == 1) return 1;
        } else if (s == 0) {
            if (cas_seq(&bar_f0_est, 0, 3) == 0) return 2;
        } else {
            return 0; /* already timed out (4) */
        }
    }
    return 0;
}

static void bar_timer_thread(void) {
    for (int i = 0; i < 3; i++) {
        int s = bar_f0_est;
        fence_acq();
        if (s == 1) {
            if (cas_seq(&bar_f0_est, 1, 4) == 1) {
                __CPROVER_atomic_begin();
                bar_f0_wakes++;
                bar_f0_outcome = 2;
                __CPROVER_atomic_end();
                break;
            }
        } else if (s == 0) {
            if (cas_seq(&bar_f0_est, 0, 4) == 0) {
                break;
            }
        } else {
            break;
        }
    }
    fence_rel();
    bar_timer_done = 1;
}

static void bar_arriver_thread(void) {
    int wake_f0 = 0;
    spin_lock(&bar_lock);
    /* Purge dead timed entries under lock before checking rem == 1 */
    if (bar_timed_in_q) {
#ifdef MUTANT_BARRIER_COUNT_TIMED_OUT_ENTRY
        /* Buggy mutant: blindly completes without checking if timed entry is live! */
        int rem = bar_rem;
        if (rem == 1) {
            bar_rem = BAR_PARTIES;
            bar_gen++;
            bar_timed_in_q = 0;
            int c = bar_claim_entry();
            if (c == 1) wake_f0 = 1;
            bar_gen0_live_count = 1 + ((c == 1 || c == 2) ? 1 : 0);
        }
#else
        int s = bar_f0_est;
        fence_acq();
        if (s == 4) {
            bar_timed_in_q = 0;
            bar_rem++;
        }
        int rem = bar_rem;
        if (rem == 1) {
            /* Must claim live timed entry INSIDE bar_lock before deciding completion! */
            int c = 0;
            if (bar_timed_in_q) {
                c = bar_claim_entry();
                if (c == 0) {
                    /* Timer raced and won est->4 right now: purge & refund! */
                    bar_timed_in_q = 0;
                    bar_rem++;
                    rem = bar_rem;
                }
            }
            if (rem == 1) {
                bar_rem = BAR_PARTIES;
                bar_gen++;
                bar_timed_in_q = 0;
                if (c == 1) wake_f0 = 1;
                bar_gen0_live_count = 1 + ((c == 1 || c == 2) ? 1 : 0);
            } else {
                bar_rem = rem - 1;
                bar_wait_q++;
            }
        } else {
            bar_rem = rem - 1;
            bar_wait_q++;
        }
#endif
    } else {
        int rem = bar_rem;
        if (rem == 1) {
            bar_rem = BAR_PARTIES;
            bar_gen++;
            bar_gen0_live_count = 1 + bar_wait_q;
            bar_wait_q = 0;
        } else {
            bar_rem = rem - 1;
            bar_wait_q++;
        }
    }
    spin_unlock(&bar_lock);
    if (wake_f0) {
        __CPROVER_atomic_begin();
        bar_f0_wakes++;
        bar_f0_outcome = 1;
        __CPROVER_atomic_end();
    }
    fence_rel();
    bar_arriver_done = 1;
}

static void verify_barrier_timeout(void) {
    bar_lock = 0;
    bar_rem = BAR_PARTIES;
    bar_gen = 0;
    bar_timed_in_q = 0;
    bar_wait_q = 0;
    bar_f0_est = 0;
    bar_f0_wakes = 0;
    bar_f0_outcome = 0;
    bar_gen0_live_count = 0;
    bar_timer_done = 0;
    bar_arriver_done = 0;

    /* F0 arrives with timeout on 2-party barrier -> rem: 2 -> 1, links timed entry */
    spin_lock(&bar_lock);
    bar_rem = 1;
    bar_timed_in_q = 1;
    spin_unlock(&bar_lock);

__CPROVER_ASYNC_1:
    bar_timer_thread();

__CPROVER_ASYNC_2:
    bar_arriver_thread();

    int prev = cas_seq(&bar_f0_est, 0, 1);
    if (prev == 0) {
        __CPROVER_assume(bar_timer_done == 1 && bar_arriver_done == 1);
        fence_acq();
        assert(bar_f0_wakes == 1);
    } else {
        __CPROVER_assume(bar_timer_done == 1 && bar_arriver_done == 1);
        fence_acq();
        assert(bar_f0_wakes == 0);
        bar_f0_outcome = (prev == 3) ? 1 : 2;
    }

    /* Post-timeout cleanup if F0 timed out */
    if (bar_f0_outcome == 2) {
        spin_lock(&bar_lock);
#ifdef MUTANT_BARRIER_DOUBLE_REFUND
        bar_rem++;
        bar_timed_in_q = 0;
#else
        if (bar_timed_in_q) {
            bar_timed_in_q = 0;
            bar_rem++;
        }
#endif
        spin_unlock(&bar_lock);
    }

    /* Conservation & exact participant count assertions */
    assert(bar_f0_wakes <= 1);
    assert(bar_rem >= 1 && bar_rem <= BAR_PARTIES);
    assert(bar_rem + bar_wait_q + bar_timed_in_q == BAR_PARTIES);
    if (bar_gen == 1) {
        assert(bar_gen0_live_count == BAR_PARTIES);
        assert(bar_f0_outcome == 1);
    } else {
        assert(bar_f0_outcome == 2);
        assert(bar_timed_in_q == 0);
        assert(bar_rem == 1 && bar_wait_q == 1);
    }
}

/* =========================================================================
 * 2. Cancel-Safe Native `fiber-notify` in `fiber-select`
 * ========================================================================= */
/* not_state: 0=EMPTY, 1=NOTIFIED, 2=WAITING */
static int not_state = 0;
static int not_lock = 0;
static int not_sel_reg = 0;
static int not_sel_est = 0; /* 0=REG, 1=PARKED, 2=WOKEN, 3=EARLY */
static int not_sel_wakes = 0;
static int not_prod_done = 0;

static void notify_producer_thread(void) {
    /* Fast path CAS(0->1) else lock path */
    int s = not_state;
    fence_acq();
    if (s == 0 && cas_seq(&not_state, 0, 1) == 0) {
        fence_rel();
        not_prod_done = 1;
        return;
    }
    if (s == 1) {
        fence_rel();
        not_prod_done = 1;
        return;
    }
    spin_lock(&not_lock);
    int had_sel = not_sel_reg;
    not_sel_reg = 0;
    not_state = 1; /* Store permit for cancel-safety! */
    fence_seq_cst();
    spin_unlock(&not_lock);

#ifndef MUTANT_NOTIFY_SKIP_SEL_WAKE
    if (had_sel) {
        for (int i = 0; i < 3; i++) {
            int es = not_sel_est;
            fence_acq();
            if (es == 1) {
                if (cas_seq(&not_sel_est, 1, 2) == 1) {
                    __CPROVER_atomic_begin();
                    not_sel_wakes++;
                    __CPROVER_atomic_end();
                    break;
                }
            } else if (es == 0) {
                if (cas_seq(&not_sel_est, 0, 3) == 0) {
                    break;
                }
            } else {
                break;
            }
        }
    }
#endif
    fence_rel();
    not_prod_done = 1;
}

static void verify_notify_select(void) {
    not_state = 0;
    not_lock = 0;
    not_sel_reg = 0;
    not_sel_est = 0;
    not_sel_wakes = 0;
    not_prod_done = 0;

    int cancel_other_arm = nondet_bool() ? 1 : 0;

__CPROVER_ASYNC_3:
    notify_producer_thread();

    /* Select registers on notify */
    int registered = 0;
    spin_lock(&not_lock);
    int s = not_state;
    fence_acq();
    if (s == 0) {
        if (cas_seq(&not_state, 0, 2) == 0) {
            not_sel_reg = 1;
            registered = 1;
        }
    } else if (s == 2) {
        not_sel_reg = 1;
        registered = 1;
    }
    spin_unlock(&not_lock);

    int consumed = 0;
    if (registered) {
        /* Dekker re-check state == 1 before parking */
        int s2 = not_state;
        fence_acq();
        if (s2 != 1) {
            int prev = cas_seq(&not_sel_est, 0, 1);
            if (prev == 0) {
                __CPROVER_assume(not_prod_done == 1);
                fence_acq();
                assert(not_sel_wakes == 1);
            }
        }
        /* Unregister select entry */
        spin_lock(&not_lock);
        not_sel_reg = 0;
#ifdef MUTANT_NOTIFY_DROP_PERMIT_ON_SELECT_CANCEL
        not_state = 0;
#else
        if (not_state == 2) {
            not_state = 0;
        }
#endif
        spin_unlock(&not_lock);
    }

    __CPROVER_assume(not_prod_done == 1);
    fence_acq();

    if (!cancel_other_arm) {
        /* Select picks notify arm -> consumes stored permit */
        assert(cas_seq(&not_state, 1, 0) == 1);
        consumed = 1;
        assert(not_state == 0);
    } else {
        /* Select picked another arm -> permit MUST STILL BE PRESERVED for next waiter! */
        assert(not_state == 1);
        assert(cas_seq(&not_state, 1, 0) == 1);
        consumed = 1;
    }
    assert(consumed == 1);
    assert(not_sel_wakes <= 1);
}

int main(void) {
    verify_barrier_timeout();
    verify_notify_select();
    return 0;
}
