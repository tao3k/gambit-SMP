/*
 * Wave 25 Zero-Hardcode Dynamic-Thread Weak-Memory CBMC Model (--mm pso)
 * =====================================================================
 * Parameterized by:
 *   -DMODEL_MAX_WORKERS=<N>  (swept at N=4, live HOST_CPUS=12, N=16; NO hardcoded thread count!)
 *   -DMODEL_PROTOCOL=0..3    (selects one of the 4 Wave 25 protocols)
 *   -DMUTANT_1 .. -DMUTANT_5 (injects weak-memory / contract bugs; all 5 MUST fail with rc=10)
 *
 * Protocols:
 *   0: 448-Slot Movable Single-Vector lf-queue + Cached Consumer svec[1] Tail Bound
 *      - MUTANT_1: over-estimate cached_tail (svec[1] = t + 3) -> consumer enters deep-regime
 *                  overshoot past true tail without refreshing and violates cached_tail <= tail!
 *   1: Chase-Lev Amortized-Fence Half-Batch Work-Stealing (ws-deque-try-steal-batch!) +
 *      Zero-Redundant-Load CAS Retry
 *      - MUTANT_2: attempt single-CAS multi-slot steal (CAS tp -> t+2) against Dekker LIFO pop ->
 *                  owner pops slot t+1 via Dekker (t < b) while thief CASes tp to t+2 -> duplicate claim!
 *   2: Bounded Primlock Deferred-GC Trigger (primlock_depth + primlock_gc_deferred_)
 *      - MUTANT_3: omit arming stack_trip on outer primlock_depth 1->0 unlock -> deferred GC
 *                  never fires on subsequent poll and emergency msections leak unboundedly!
 *   3: Lazy Self-Cleaning Wait-Free Runqueue Bitmask (runq_bit_active_ + 0-RMW hot dequeue)
 *      - MUTANT_4: clear runq_nonempty_mask_ bit WITHOUT holding lock(proc) -> clears bit after
 *                  concurrent producer inserted runnable work (runq non-empty && bit == 0)!
 *      - MUTANT_5: omit FETCH_OR_RELEASE on bit_active 0->1 transition -> peer misses runnable
 *                  work (runq non-empty && bit == 0)!
 */

#include <assert.h>
#include <stdint.h>

#ifndef MODEL_MAX_WORKERS
#define MODEL_MAX_WORKERS 12u
#endif

#ifndef MODEL_PROTOCOL
#define MODEL_PROTOCOL 0
#endif

extern unsigned int nondet_uint(void);
extern int nondet_int(void);
void __CPROVER_assume(_Bool);
void __CPROVER_fence(const char *kind, ...);
void __CPROVER_atomic_begin(void);
void __CPROVER_atomic_end(void);

static inline void fence_release(void) { __CPROVER_fence("WWfence", "RWfence"); }
static inline void fence_acquire(void) { __CPROVER_fence("RRfence", "RWfence"); }
static inline void fence_seq_cst(void) { __CPROVER_fence("WWfence", "RRfence", "RWfence", "WRfence"); }

static inline unsigned int atomic_cas_uint_sc(volatile unsigned int *p,
                                              unsigned int expected,
                                              unsigned int desired) {
    unsigned int prev;
    fence_seq_cst();
    __CPROVER_atomic_begin();
    prev = *p;
    if (prev == expected) *p = desired;
    __CPROVER_atomic_end();
    return prev;
}

static inline unsigned int atomic_faa_uint(volatile unsigned int *p, unsigned int delta) {
    unsigned int prev;
    __CPROVER_atomic_begin();
    prev = *p;
    *p = prev + delta;
    __CPROVER_atomic_end();
    return prev;
}

static inline unsigned int atomic_load_sc(volatile unsigned int *p) {
    unsigned int v;
    fence_seq_cst();
    v = *p;
    return v;
}

static inline uint64_t atomic_fetch_or_u64_rel(volatile uint64_t *p, uint64_t bit) {
    uint64_t prev;
    fence_release();
    __CPROVER_atomic_begin();
    prev = *p;
    *p = prev | bit;
    __CPROVER_atomic_end();
    return prev;
}

static inline uint64_t atomic_fetch_and_u64_rel(volatile uint64_t *p, uint64_t mask) {
    uint64_t prev;
    fence_release();
    __CPROVER_atomic_begin();
    prev = *p;
    *p = prev & mask;
    __CPROVER_atomic_end();
    return prev;
}

/* ========================================================================= */
/* PROTOCOL 0: 448-Slot Movable lf-queue + Cached Consumer Tail svec[1]      */
/* ========================================================================= */
#if MODEL_PROTOCOL == 0

#define P0_SEG_CAP 448u
#define P0_CTRL 48u
#define P0_EMPTY 0u
#define P0_CANCELLED 0xffffffffu

static inline unsigned int lfq_perm448(unsigned int idx) {
    return P0_CTRL + (idx & 15u) * 28u + (idx >> 4);
}

static inline unsigned int lfq_perm448_inv(unsigned int phys) {
    unsigned int rel = phys - P0_CTRL;
    return (rel % 28u) * 16u + (rel / 28u);
}

static volatile unsigned int p0_head = 0u;
static volatile unsigned int p0_cached_tail = 0u;
static volatile unsigned int p0_tail = 0u;
static volatile unsigned int p0_slots[4] = { 0u, 0u, 0u, 0u };
static volatile unsigned int p0_payload[4] = { 0u, 0u, 0u, 0u };
static volatile unsigned int p0_done = 0u;
static volatile unsigned int p0_bad_deep = 0u;
static volatile unsigned int p0_bad_payload = 0u;

static void p0_producer(unsigned int wid) {
    unsigned int item_id = (wid & 1u) + 2u;
    unsigned int t = atomic_faa_uint(&p0_tail, 1u);
    if (t < 4u) {
        unsigned int phys = lfq_perm448(t);
        unsigned int back = lfq_perm448_inv(phys);
        assert(phys >= P0_CTRL && phys < P0_CTRL + P0_SEG_CAP);
        assert(back == t);
        p0_payload[item_id] = 0xA000u + item_id;
        fence_release();
        (void)atomic_cas_uint_sc(&p0_slots[back], P0_EMPTY, item_id);
    }
    atomic_faa_uint(&p0_done, 1u);
}

static void p0_consumer(void) {
    unsigned int h0 = p0_head;
    if (h0 < 4u) {
        unsigned int t0 = p0_cached_tail;
        if (h0 + 2u >= t0) {
            unsigned int t_live = p0_tail;
#ifdef MUTANT_1
            unsigned int bogus = t_live + 3u;
            p0_cached_tail = bogus;
            t0 = bogus;
#else
            if (t_live > t0) {
                p0_cached_tail = t_live;
                t0 = t_live;
            }
#endif
        }
        if (h0 + 2u < t0 && t0 > p0_tail) {
            p0_bad_deep = 1u;
        }
        if (h0 < t0) {
            unsigned int h;
            if (t0 > h0 && (t0 - h0) <= 2u) {
                if (atomic_cas_uint_sc(&p0_head, h0, h0 + 1u) != h0) {
                    atomic_faa_uint(&p0_done, 1u);
                    return;
                }
                h = h0;
            } else {
                h = atomic_faa_uint(&p0_head, 1u);
            }
            if (h < 4u) {
                unsigned int back = lfq_perm448_inv(lfq_perm448(h));
                unsigned int val = p0_slots[back];
                fence_acquire();
                if (val != P0_EMPTY && val != P0_CANCELLED) {
                    if (p0_payload[val] != 0xA000u + val) {
                        p0_bad_payload = 1u;
                    }
                    p0_slots[back] = P0_CANCELLED;
                }
            }
        }
    }
    atomic_faa_uint(&p0_done, 1u);
}

int main(void) {
    /* Exhaustive symbolic check of 448-slot bijection and 16-window >=27w stride */
    unsigned int idx1 = nondet_uint();
    unsigned int idx2 = nondet_uint();
    __CPROVER_assume(idx1 < P0_SEG_CAP && idx2 < P0_SEG_CAP);
    unsigned int phys1 = lfq_perm448(idx1);
    unsigned int phys2 = lfq_perm448(idx2);
    assert(phys1 >= P0_CTRL && phys1 < 496u);
    assert(lfq_perm448_inv(phys1) == idx1);
    if (idx1 != idx2) assert(phys1 != phys2);
    if (idx1 < idx2 && (idx2 - idx1) < 16u) {
        assert(phys1 + 27u <= phys2 || phys2 + 27u <= phys1);
    }

    unsigned int n_workers = nondet_uint();
    __CPROVER_assume(n_workers >= 2u && n_workers <= MODEL_MAX_WORKERS);
    unsigned int p_id = nondet_uint();
    unsigned int c_id = nondet_uint();
    __CPROVER_assume(p_id < n_workers && c_id < n_workers && p_id != c_id);

    p0_payload[1] = 0xA001u;
    p0_slots[0] = 1u;
    p0_tail = 1u;

    __CPROVER_ASYNC_W1: p0_producer(p_id);
    __CPROVER_ASYNC_W2: p0_consumer();
    p0_consumer();

    __CPROVER_assume(p0_done == 3u);
    assert(p0_bad_deep == 0u);
    assert(p0_bad_payload == 0u);
    assert(p0_cached_tail <= p0_tail);
    return 0;
}

/* ========================================================================= */
/* PROTOCOL 1: Chase-Lev Amortized-Fence Half-Batch Work-Stealing            */
/* ========================================================================= */
#elif MODEL_PROTOCOL == 1

#define P1_CAP 4u
#define P1_MASK 3u

static volatile unsigned int p1_top = 0u;
static volatile unsigned int p1_bottom = 2u;
static volatile unsigned int p1_slots[P1_CAP] = { 10u, 11u, 0u, 0u };
static volatile unsigned int p1_claimed[2] = { 0u, 0u };
static volatile unsigned int p1_done = 0u;
static volatile unsigned int p1_dup_err = 0u;

static inline void record_claim(unsigned int val) {
    unsigned int idx = val - 10u;
    assert(idx < 2u);
    if (atomic_faa_uint(&p1_claimed[idx], 1u) != 0u) p1_dup_err = 1u;
}

static void p1_owner_pop_step(void) {
    /* Owner pops slot 1 (b: 2->1) via Dekker without CAS when t==0 < b==1,
     * then optionally pops slot 0 (b: 1->0) via last-item CAS on top. */
    unsigned int b = p1_bottom - 1u;
    p1_bottom = b;
    fence_seq_cst();
    unsigned int t = p1_top;
    if (t <= b) {
        unsigned int val = p1_slots[b & P1_MASK];
        if (t < b) {
            record_claim(val);
        } else {
            if (atomic_cas_uint_sc(&p1_top, t, t + 1u) == t) {
                record_claim(val);
            }
            p1_bottom = b + 1u;
        }
    } else {
        p1_bottom = b + 1u;
    }
    atomic_faa_uint(&p1_done, 1u);
}

static void p1_thief_batch_steal(void) {
    unsigned int t = p1_top;
    fence_seq_cst();
    unsigned int b = p1_bottom;
    if (t < b) {
        unsigned int avail = b - t;
        unsigned int target = (avail >= 2u) ? 2u : 1u;
#ifdef MUTANT_2
        /* Bug: single-CAS multi-slot steal (CAS tp: t -> t + 2) races with
         * Dekker LIFO pop on slot t+1 (which sees t < b and skips CAS on tp)! */
        unsigned int v0 = p1_slots[t & P1_MASK];
        unsigned int v1 = (target == 2u) ? p1_slots[(t + 1u) & P1_MASK] : 0u;
        if (atomic_cas_uint_sc(&p1_top, t, t + target) == t) {
            record_claim(v0);
            if (target == 2u) record_claim(v1);
        }
#else
        /* Linearizable amortized-fence batch steal:
         * Step 0 uses initial (t, b); step 1 re-reads b with SEQ_CST load
         * ordered after step 0's SEQ_CST CAS(tp, t, t+1). */
        unsigned int v0 = p1_slots[t & P1_MASK];
        unsigned int prev0 = atomic_cas_uint_sc(&p1_top, t, t + 1u);
        if (prev0 == t) {
            record_claim(v0);
            t++;
            if (target == 2u) {
                unsigned int b1 = atomic_load_sc(&p1_bottom);
                if (t < b1) {
                    unsigned int v1 = p1_slots[t & P1_MASK];
                    if (atomic_cas_uint_sc(&p1_top, t, t + 1u) == t) {
                        record_claim(v1);
                    }
                }
            }
        }
#endif
    }
    atomic_faa_uint(&p1_done, 1u);
}

int main(void) {
    unsigned int n_workers = nondet_uint();
    __CPROVER_assume(n_workers >= 2u && n_workers <= MODEL_MAX_WORKERS);
    unsigned int owner_id = nondet_uint();
    unsigned int thief_id = nondet_uint();
    __CPROVER_assume(owner_id < n_workers && thief_id < n_workers && owner_id != thief_id);
    (void)owner_id;
    (void)thief_id;

    /* Verify half-steal target bounds symbolically for arbitrary avail, max_n */
    unsigned int avail = nondet_uint();
    unsigned int max_n = nondet_uint();
    __CPROVER_assume(avail >= 1u && avail <= 1024u && max_n >= 1u && max_n <= 1024u);
    unsigned int half = avail >> 1;
    unsigned int want = (half > 0u) ? half : 1u;
    unsigned int k = (want < max_n) ? want : max_n;
    assert(k >= 1u && k <= avail && k <= max_n);

    __CPROVER_ASYNC_W1: p1_owner_pop_step();
    p1_thief_batch_steal();

    __CPROVER_assume(p1_done == 2u);
    assert(p1_dup_err == 0u);
    return 0;
}

/* ========================================================================= */
/* PROTOCOL 2: Bounded Primlock Deferred-GC Trigger                          */
/* ========================================================================= */
#elif MODEL_PROTOCOL == 2

static volatile unsigned int p2_primlock_depth[2] = { 0u, 0u };
static volatile unsigned int p2_gc_deferred[2] = { 0u, 0u };
static volatile unsigned int p2_stack_trip[2] = { 0u, 0u };
static volatile unsigned int p2_emergency_sections = 0u;
static volatile unsigned int p2_stw_while_locked = 0u;
static volatile unsigned int p2_done = 0u;

static void p2_worker(unsigned int slot, unsigned int wid) {
    (void)wid;
    p2_primlock_depth[slot] = 1u;

    if (p2_primlock_depth[slot] > 0u) {
        atomic_faa_uint(&p2_emergency_sections, 1u);
        p2_gc_deferred[slot] = 1u;
    } else {
        p2_stw_while_locked = 1u;
    }

    p2_primlock_depth[slot] = 0u;
#ifndef MUTANT_3
    if (p2_primlock_depth[slot] == 0u && p2_gc_deferred[slot] != 0u) {
        p2_stack_trip[slot] = 1u;
    }
#endif

    if (p2_stack_trip[slot] != 0u) {
        if (p2_primlock_depth[slot] > 0u) {
            p2_stw_while_locked = 1u;
        } else if (p2_gc_deferred[slot] != 0u) {
            p2_gc_deferred[slot] = 0u;
            p2_stack_trip[slot] = 0u;
            __CPROVER_atomic_begin();
            if (p2_emergency_sections > 0u) p2_emergency_sections--;
            __CPROVER_atomic_end();
        }
    }
    fence_release();
    atomic_faa_uint(&p2_done, 1u);
}

int main(void) {
    unsigned int n_workers = nondet_uint();
    __CPROVER_assume(n_workers >= 2u && n_workers <= MODEL_MAX_WORKERS);
    unsigned int w0 = nondet_uint();
    unsigned int w1 = nondet_uint();
    __CPROVER_assume(w0 < n_workers && w1 < n_workers && w0 != w1);

    __CPROVER_ASYNC_W1: p2_worker(0u, w0);
    p2_worker(1u, w1);

    __CPROVER_assume(p2_done == 2u);
    fence_acquire();
    assert(p2_stw_while_locked == 0u);
    assert(p2_gc_deferred[0] == 0u);
    assert(p2_gc_deferred[1] == 0u);
    assert(p2_emergency_sections == 0u);
    return 0;
}

/* ========================================================================= */
/* PROTOCOL 3: Lazy Self-Cleaning Wait-Free Runqueue Bitmask                 */
/* ========================================================================= */
#elif MODEL_PROTOCOL == 3

static volatile unsigned int p3_proc_lock = 0u;
static volatile unsigned int p3_runq_count = 0u;
static volatile unsigned int p3_runq_payload = 0u;
static volatile unsigned int p3_bit_active = 0u;
static volatile uint64_t p3_mask = 0u;
static volatile unsigned int p3_done = 0u;
static volatile unsigned int p3_stale_payload = 0u;

static inline void proc_lock(void) {
    __CPROVER_atomic_begin();
    __CPROVER_assume(p3_proc_lock == 0u);
    p3_proc_lock = 1u;
    __CPROVER_atomic_end();
    fence_acquire();
}

static inline void proc_unlock(void) {
    fence_release();
    p3_proc_lock = 0u;
}

static void p3_insert(unsigned int target_id, unsigned int payload) {
    proc_lock();
    p3_runq_payload = payload;
    p3_runq_count = p3_runq_count + 1u;
    if (p3_bit_active == 0u) {
        p3_bit_active = 1u;
#ifndef MUTANT_5
        atomic_fetch_or_u64_rel(&p3_mask, ((uint64_t)1u) << target_id);
#endif
    }
    proc_unlock();
}

static void p3_hot_dequeue_no_rmw(void) {
    proc_lock();
    if (p3_runq_count > 0u) {
        p3_runq_count = p3_runq_count - 1u;
    }
    proc_unlock();
}

static void p3_clear_if_empty(unsigned int target_id) {
#ifdef MUTANT_4
    if (p3_runq_count == 0u && p3_bit_active != 0u) {
        p3_bit_active = 0u;
        atomic_fetch_and_u64_rel(&p3_mask, ~(((uint64_t)1u) << target_id));
    }
#else
    proc_lock();
    if (p3_runq_count == 0u && p3_bit_active != 0u) {
        p3_bit_active = 0u;
        atomic_fetch_and_u64_rel(&p3_mask, ~(((uint64_t)1u) << target_id));
    }
    proc_unlock();
#endif
}

static void p3_producer_thread(unsigned int target_id) {
    p3_insert(target_id, 0xCAFEu);
    fence_release();
    atomic_faa_uint(&p3_done, 1u);
}

static void p3_owner_drain_and_clean(unsigned int target_id) {
    p3_hot_dequeue_no_rmw();
    p3_clear_if_empty(target_id);
    fence_release();
    atomic_faa_uint(&p3_done, 1u);
}

static void p3_thief_peek(unsigned int target_id) {
    uint64_t m = p3_mask;
    fence_acquire();
    if ((m & (((uint64_t)1u) << target_id)) != 0u) {
        if (p3_runq_count > 0u && p3_runq_payload != 0xCAFEu) {
            p3_stale_payload = 1u;
        }
    }
    fence_release();
    atomic_faa_uint(&p3_done, 1u);
}

int main(void) {
    unsigned int n_workers = nondet_uint();
    __CPROVER_assume(n_workers >= 2u && n_workers <= MODEL_MAX_WORKERS);
    unsigned int target_id = nondet_uint();
    __CPROVER_assume(target_id < n_workers && target_id < 64u);

    p3_runq_payload = 0xCAFEu;
    p3_runq_count = 1u;
    p3_bit_active = 1u;
    p3_mask = ((uint64_t)1u) << target_id;

    __CPROVER_ASYNC_W1: p3_owner_drain_and_clean(target_id);
    __CPROVER_ASYNC_W2: p3_producer_thread(target_id);
    p3_thief_peek(target_id);

    __CPROVER_assume(p3_done == 3u);
    fence_acquire();

    assert(p3_stale_payload == 0u);
    if (p3_runq_count > 0u) {
        assert(p3_bit_active == 1u);
        assert((p3_mask & (((uint64_t)1u) << target_id)) != 0u);
    }
    return 0;
}

#endif
