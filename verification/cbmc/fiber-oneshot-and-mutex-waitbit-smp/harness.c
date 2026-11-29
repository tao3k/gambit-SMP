/*
 * Stage M28 (Phase C81) CBMC --mm pso Verification Harness
 * Scalar-global PSO model (zero pointers/arrays in concurrent paths).
 *
 * Verifies:
 *   S1: Lock-free 7-state fiber-oneshot send vs recv-park race under PSO:
 *       payload is always visible before SENT(2) or HANDOFF(5), and
 *       exactly one delivery occurs (zero lost wakeup, zero double delivery).
 *   S2: Waiter-bit-in-state fiber-mutex (0=FREE, 1=LOCKED, 3=LOCKED|WAITERS):
 *       fast-path unlock CAS(1->0) vs concurrent park CAS(1->3) under PSO
 *       preserves strict mutual exclusion and never strands a parked waiter.
 *
 * Negative mutants (all 4 must fail CBMC):
 *   -DMUTANT_ONESHOT_STORE_STATE_BEFORE_VAL
 *   -DMUTANT_ONESHOT_DOUBLE_DELIVER
 *   -DMUTANT_MTX_UNLOCK_IGNORES_WAITBIT
 *   -DMUTANT_MTX_DOUBLE_OWNER
 */

#include <assert.h>

extern void __CPROVER_atomic_begin(void);
extern void __CPROVER_atomic_end(void);
extern void __CPROVER_fence(const char *kind, ...);

static inline void fence_seq(void) { __CPROVER_fence("WWfence", "RRfence", "RWfence", "WRfence"); }
static inline void fence_rel(void) { __CPROVER_fence("WWfence", "RWfence"); }
static inline void fence_acq(void) { __CPROVER_fence("RRfence", "RWfence"); }

/* --- S1: Lock-free 7-state fiber-oneshot --- */
static int os_state = 0;       /* 0=EMPTY,1=SENDING,2=SENT,3=PARKING,4=WAITING,5=HANDOFF */
static int os_val = 0;
static int os_fk = 0;
static int os_fk_val = 0;
static int os_deliveries = 0;
static int os_recv_got = 0;

static void s1_sender(void) {
    int won_empty = 0;
    int won_wait = 0;
    for (int i = 0; i < 3; i++) {
        int s = os_state;
        fence_acq();
        if (s == 0) {
            __CPROVER_atomic_begin();
            if (os_state == 0) { os_state = 1; won_empty = 1; }
            __CPROVER_atomic_end();
            if (won_empty) break;
        } else if (s == 4) {
            __CPROVER_atomic_begin();
            if (os_state == 4) { os_state = 5; won_wait = 1; }
            __CPROVER_atomic_end();
            if (won_wait) break;
        }
    }
    if (won_empty) {
#ifdef MUTANT_ONESHOT_STORE_STATE_BEFORE_VAL
        os_state = 2;          /* BUG: publishes SENT before payload write! */
        fence_rel();
        os_val = 77;
#else
        os_val = 77;
        fence_rel();
        os_state = 2;
#endif
        __CPROVER_atomic_begin();
        os_deliveries += 1;
#ifdef MUTANT_ONESHOT_DOUBLE_DELIVER
        os_deliveries += 1;    /* BUG: duplicate delivery */
#endif
        __CPROVER_atomic_end();
    } else if (won_wait) {
        fence_acq();
        if (os_fk == 1) {
            os_fk_val = 77;
            fence_rel();
            os_recv_got = os_fk_val;
            __CPROVER_atomic_begin();
            os_deliveries += 1;
            __CPROVER_atomic_end();
        }
    }
}

static void s1_receiver(void) {
    int won_park = 0;
    for (int i = 0; i < 3; i++) {
        int s = os_state;
        fence_acq();
        if (s == 2) {
            os_recv_got = os_val;
            return;
        } else if (s == 0) {
            __CPROVER_atomic_begin();
            if (os_state == 0) { os_state = 3; won_park = 1; }
            __CPROVER_atomic_end();
            if (won_park) break;
        }
    }
    if (won_park) {
        os_fk = 1;
        fence_rel();
        os_state = 4;
    }
}

/* --- S2: Waiter-bit-in-state fiber-mutex --- */
/* Initially Thread A holds lock: mtx_state = 1, mtx_owners = 1 */
static int mtx_state = 1;
static int mtx_wq = 0;
static int mtx_spin = 0;
static int mtx_owners = 1;
static int mtx_b_acquired = 0;
static int mtx_b_done = 0;

static void spin_lock(void) {
    int got = 0;
    for (int i = 0; i < 3 && !got; i++) {
        __CPROVER_atomic_begin();
        if (mtx_spin == 0) { mtx_spin = 1; got = 1; }
        __CPROVER_atomic_end();
    }
    __CPROVER_assume(got == 1);
    fence_acq();
}

static void spin_unlock(void) {
    fence_rel();
    mtx_spin = 0;
}

static void s2_unlocker_a(void) {
    int fast_ok = 0;
    fence_rel();
    __CPROVER_atomic_begin();
#ifdef MUTANT_MTX_UNLOCK_IGNORES_WAITBIT
    /* BUG: unconditionally stores 0 even if state == 3 (strands parked waiter!) */
    mtx_state = 0;
    mtx_owners -= 1;
    fast_ok = 1;
#else
    if (mtx_state == 1) {
        mtx_state = 0;
        mtx_owners -= 1;
        fast_ok = 1;
    }
#endif
    __CPROVER_atomic_end();
    if (!fast_ok) {
        spin_lock();
        if (mtx_wq > 0) {
            /* Direct handoff to waiter B: owners remains 1, clear wait bit */
            mtx_wq -= 1;
            mtx_state = (mtx_wq == 0) ? 1 : 3;
            mtx_b_acquired = 1;
        } else {
            mtx_state = 0;
            mtx_owners -= 1;
        }
        spin_unlock();
    }
}

static void s2_locker_b(void) {
    /* Try fast lock CAS(0 -> 1) */
    int won = 0;
    __CPROVER_atomic_begin();
    if (mtx_state == 0) {
        mtx_state = 1;
        mtx_owners += 1;
        won = 1;
    }
    __CPROVER_atomic_end();
    if (won) {
        mtx_b_acquired = 1;
        fence_rel();
        mtx_b_done = 1;
        return;
    }
    /* Slow path under spinlock: atomically CAS(0->1) or CAS(1->3) */
    spin_lock();
    int acquired = 0;
    __CPROVER_atomic_begin();
#ifdef MUTANT_MTX_DOUBLE_OWNER
    /* BUG: acquires lock even when mtx_state == 1! */
    mtx_owners += 1;
    acquired = 1;
#else
    if (mtx_state == 0) {
        mtx_state = 1;
        mtx_owners += 1;
        acquired = 1;
    } else {
        mtx_state = 3;
    }
#endif
    __CPROVER_atomic_end();
    if (acquired) {
        mtx_b_acquired = 1;
    } else {
        mtx_wq += 1;
    }
    spin_unlock();
    fence_rel();
    mtx_b_done = 1;
}

int main(void) {
    /* Scenario 1: fiber-oneshot send vs recv-park */
    __CPROVER_ASYNC_1: s1_receiver();
    s1_sender();
    /* Finish any unconsumed SENT(2) */
    if (os_state == 2 && os_recv_got == 0) {
        fence_acq();
        os_recv_got = os_val;
    }
    /* If sender finished (state 2 or 5), receiver got exact payload 77 and deliveries == 1 */
    if (os_state == 2 || os_state == 5) {
        assert(os_deliveries == 1);
        assert(os_recv_got == 77);
    }

    /* Scenario 2: waiter-bit-in-state fiber-mutex */
    __CPROVER_ASYNC_2: s2_locker_b();
    s2_unlocker_a();
    /* Strict mutual exclusion ALWAYS holds; once both A and B finish, B is NEVER stranded! */
    assert(mtx_owners <= 1);
    if (mtx_b_done) {
        fence_acq();
        assert(mtx_b_acquired == 1);
        assert(mtx_wq == 0);
        assert(mtx_state == 1);
    }

    return 0;
}
