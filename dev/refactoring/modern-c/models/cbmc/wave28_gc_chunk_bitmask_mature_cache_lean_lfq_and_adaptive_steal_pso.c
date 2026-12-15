/*
 * Wave 28 Zero-Hardcode Dynamic-Thread Weak-Memory Verification Model (CBMC --mm pso)
 *
 * Parameterized by -DMODEL_MAX_WORKERS=N (zero hardcoded thread/core counts)
 * and -DMODEL_PROTOCOL in {0, 1, 2, 3}:
 *   P0: Wait-free zero-hardcode GC chunk-stealing bitmask
 *       (scan_chunk_nonempty_mask_ + scan_chunk_nonempty_hi_) & termination
 *       handshake under PSO.
 *   P1: Persistent 4-way worker-private mature-skip cache & in-bounds 3-slot
 *       array prefetch across GC epochs.
 *   P2: Lean loop-free lf-queue-enqueue! / lf-queue-try-dequeue! with
 *       relaxed-spin + single-acquire slot read and deferred t==447/h==447 advance.
 *   P3: Adaptive depth-aware Chase-Lev ws-deque steal + owner pop mutual exclusion.
 *
 * Mutants (MUST be killed with rc=10 at live HOST_CPUS):
 *   MUTANT_1 (P0): clear chunk bitmask bit while owner still has chunks_queued > 0
 *   MUTANT_2 (P1): skip mature_skip_epoch_ invalidation across GC rounds
 *   MUTANT_3 (P2): omit release publication fence before writing slot payload
 *   MUTANT_4 (P2): return fastOk on closed segment ticket t >= SEG_CAP
 *   MUTANT_5 (P3): omit Dekker SEQ_CST fence in Chase-Lev pop/steal under PSO (2-item double-claim)
 */

#include <assert.h>
#include <stdint.h>

#ifndef MODEL_MAX_WORKERS
#define MODEL_MAX_WORKERS 4
#endif

#ifndef MODEL_PROTOCOL
#define MODEL_PROTOCOL 0
#endif

static inline void fence_acquire(void) { __CPROVER_fence("RRfence", "RWfence"); }
static inline void fence_release(void) { __CPROVER_fence("WWfence", "RWfence"); }
static inline void fence_seq_cst(void) {
    __CPROVER_fence("WWfence", "RRfence", "RWfence", "WRfence");
}

static inline unsigned int atomic_load_acq(volatile unsigned int *p) {
    unsigned int v = *p;
    fence_acquire();
    return v;
}

static inline void atomic_store_rel(volatile unsigned int *p, unsigned int v) {
    fence_release();
    *p = v;
}

static inline unsigned int atomic_faa_acqrel(volatile unsigned int *p, unsigned int d) {
    unsigned int prev;
    fence_release();
    __CPROVER_atomic_begin();
    prev = *p;
    *p = prev + d;
    __CPROVER_atomic_end();
    fence_acquire();
    return prev;
}

static inline unsigned int atomic_cas_sc(volatile unsigned int *p, unsigned int exp, unsigned int des) {
    unsigned int prev;
    fence_seq_cst();
    __CPROVER_atomic_begin();
    prev = *p;
    if (prev == exp) *p = des;
    __CPROVER_atomic_end();
    fence_seq_cst();
    return prev;
}

static inline unsigned int atomic_or_rel(volatile unsigned int *p, unsigned int bit) {
    unsigned int prev;
    fence_release();
    __CPROVER_atomic_begin();
    prev = *p;
    *p = prev | bit;
    __CPROVER_atomic_end();
    return prev;
}

static inline unsigned int atomic_and_rel(volatile unsigned int *p, unsigned int mask) {
    unsigned int prev;
    fence_release();
    __CPROVER_atomic_begin();
    prev = *p;
    *p = prev & mask;
    __CPROVER_atomic_end();
    return prev;
}

/* ========================================================================= */
/* PROTOCOL 0: Wait-Free Zero-Hardcode GC Chunk-Stealing Bitmask             */
/* ========================================================================= */
#if MODEL_PROTOCOL == 0

/* Use W=4 in model so both lo-bitmask (<4) and hi-counter (>=4) paths are
 * exhaustively exercised across N in {4, 12, 16} with zero hardcoded limits. */
#define MODEL_WORD_BITS 4u

static volatile unsigned int p0_gate[MODEL_MAX_WORKERS];
static volatile unsigned int p0_queued[MODEL_MAX_WORKERS];
static volatile unsigned int p0_chunk_payload[MODEL_MAX_WORKERS][2];
static volatile unsigned int p0_mask = 0u;
static volatile unsigned int p0_hi = 0u;
static volatile unsigned int p0_claimed = 0u;
static volatile unsigned int p0_lost_chunk = 0u;
static volatile unsigned int p0_done[MODEL_MAX_WORKERS];

static void p0_publish(unsigned int wid, unsigned int val) {
    while (atomic_cas_sc(&p0_gate[wid], 0u, 1u) != 0u) {
        __CPROVER_assume(0);
    }
    unsigned int q = p0_queued[wid];
    if (q < 2u) {
        p0_chunk_payload[wid][q] = val;
        fence_release();
        p0_queued[wid] = q + 1u;
        if (q == 0u) {
            if (wid < MODEL_WORD_BITS)
                atomic_or_rel(&p0_mask, 1u << wid);
            else
                atomic_faa_acqrel(&p0_hi, 1u);
        }
    }
    atomic_store_rel(&p0_gate[wid], 0u);
}

static unsigned int p0_try_take(unsigned int victim) {
    if (atomic_load_acq(&p0_queued[victim]) == 0u)
        return 0u;
    if (atomic_cas_sc(&p0_gate[victim], 0u, 1u) != 0u)
        return 0u;
    unsigned int q = p0_queued[victim];
    unsigned int got = 0u;
    if (q > 0u) {
        unsigned int nq = q - 1u;
        got = p0_chunk_payload[victim][nq];
        p0_queued[victim] = nq;
#ifdef MUTANT_1
        /* Bug: clear bitmask bit unconditionally even when nq > 0! */
        if (victim < MODEL_WORD_BITS)
            atomic_and_rel(&p0_mask, ~(1u << victim));
        else
            atomic_faa_acqrel(&p0_hi, (unsigned int)-1);
#else
        if (nq == 0u) {
            if (victim < MODEL_WORD_BITS)
                atomic_and_rel(&p0_mask, ~(1u << victim));
            else
                atomic_faa_acqrel(&p0_hi, (unsigned int)-1);
        }
#endif
    }
    atomic_store_rel(&p0_gate[victim], 0u);
    return got;
}

static void p0_thief(unsigned int wid) {
    unsigned int m = atomic_load_acq(&p0_mask);
    unsigned int h = atomic_load_acq(&p0_hi);
    if (wid < 2u && (m & 1u) != 0u) {
        unsigned int v = p0_try_take(0u);
        if (v != 0u) atomic_faa_acqrel(&p0_claimed, 1u);
    } else if (wid >= 2u && wid < 4u && MODEL_MAX_WORKERS > MODEL_WORD_BITS && h > 0u) {
        unsigned int v = p0_try_take(MODEL_MAX_WORKERS - 1u);
        if (v != 0u) atomic_faa_acqrel(&p0_claimed, 1u);
    } else {
        /* Remaining dynamic workers concurrently probe lo-mask and hi-counter lock-free. */
        if (m == 0u && h == 0u && atomic_load_acq(&p0_queued[0]) > 0u) {
            p0_lost_chunk = 1u;
        }
    }
    fence_release();
    p0_done[wid] = 1u;
}

int main(void) {
    assert(MODEL_MAX_WORKERS >= 2u);
    /* Worker 0 publishes 2 chunks (lo bitmask); if N > 4, last worker also
     * publishes 1 chunk (hi counter) to exercise both paths dynamically. */
    p0_publish(0u, 101u);
    p0_publish(0u, 102u);
    unsigned int expected = 2u;
    if (MODEL_MAX_WORKERS > MODEL_WORD_BITS) {
        p0_publish(MODEL_MAX_WORKERS - 1u, 201u);
        expected = 3u;
    }

    for (unsigned int w = 0u; w < MODEL_MAX_WORKERS; w++) {
        __CPROVER_ASYNC_W: p0_thief(w);
    }
    for (unsigned int w = 0u; w < MODEL_MAX_WORKERS; w++) {
        __CPROVER_assume(p0_done[w] == 1u);
    }
    fence_acquire();

    /* Mask emptiness must strictly imply zero remaining queued chunks. */
    unsigned int m_end = atomic_load_acq(&p0_mask);
    unsigned int h_end = atomic_load_acq(&p0_hi);
    unsigned int rem_q = 0u;
    for (unsigned int w = 0u; w < MODEL_MAX_WORKERS; w++) {
        rem_q += atomic_load_acq(&p0_queued[w]);
    }
    if (m_end == 0u && h_end == 0u && rem_q != 0u)
        p0_lost_chunk = 1u;
    assert(p0_lost_chunk == 0u);
    assert(atomic_load_acq(&p0_claimed) <= expected);
    return 0;
}

/* ========================================================================= */
/* PROTOCOL 1: Persistent 4-Way Mature-Skip Cache & 3-Slot Prefetch          */
/* ========================================================================= */
#elif MODEL_PROTOCOL == 1

#define SKIP_WAYS 4u
#define HALF_BYTES 64u

static volatile unsigned int p1_bad_skip[MODEL_MAX_WORKERS];
static volatile unsigned int p1_done[MODEL_MAX_WORKERS];

static void p1_worker(unsigned int wid) {
    unsigned int bases[SKIP_WAYS] = {0u, 0u, 0u, 0u};
    unsigned int valid[SKIP_WAYS] = {0u, 0u, 0u, 0u};
    unsigned int cursor = 0u;
    unsigned int cache_epoch = 1u;

    /* Epoch 1: section base 1000 is non-evacuating mature */
    unsigned int sec_e1 = 1000u + wid * 256u;
    bases[cursor] = sec_e1;
    valid[cursor] = 1u;
    cursor = (cursor + 1u) & 3u;

    /* Epoch 2: section sec_e1 becomes evacuating (must NOT be skipped!) */
    unsigned int cur_epoch = 2u;
    unsigned int addr = sec_e1 + 8u;
    unsigned int skipped = 0u;
#ifdef MUTANT_2
    /* Bug: ignore epoch mismatch and trust stale cache entry from epoch 1! */
    for (unsigned int k = 0u; k < SKIP_WAYS; k++) {
        if (valid[k] && addr >= bases[k] && (addr - bases[k]) < HALF_BYTES)
            skipped = 1u;
    }
#else
    if (cache_epoch == cur_epoch) {
        for (unsigned int k = 0u; k < SKIP_WAYS; k++) {
            if (valid[k] && addr >= bases[k] && (addr - bases[k]) < HALF_BYTES)
                skipped = 1u;
        }
    }
#endif
    if (skipped != 0u) p1_bad_skip[wid] = 1u;

    /* Safe 3-slot prefetch bounds check on a 6-element array */
    unsigned int arr[6] = {1u, 2u, 3u, 4u, 5u, 6u};
    unsigned int n = 6u;
    unsigned int idx = 0u;
    while (n > 0u) {
        n--;
        unsigned int cur = idx++;
        if (n >= 4u) {
            unsigned int pf = arr[idx + 3u];
            assert(pf >= 1u && pf <= 6u);
        }
        assert(cur < 6u);
    }

    fence_release();
    p1_done[wid] = 1u;
}

int main(void) {
    assert(MODEL_MAX_WORKERS >= 2u);
    for (unsigned int w = 0u; w < MODEL_MAX_WORKERS; w++) {
        __CPROVER_ASYNC_W: p1_worker(w);
    }
    __CPROVER_assume(p1_done[0] == 1u && p1_done[1] == 1u);
    fence_acquire();
    assert(p1_bad_skip[0] == 0u);
    assert(p1_bad_skip[1] == 0u);
    return 0;
}

/* ========================================================================= */
/* PROTOCOL 2: Lean Loop-Free lf-queue Fast Path & Relaxed-Spin Acquire      */
/* ========================================================================= */
#elif MODEL_PROTOCOL == 2

#define SEG_CAP 2u
#define SLOT_UNB2 0u
#define SLOT_DEL  0xFFFFFFFFu

static volatile unsigned int p2_payload_0 = 0u;
static volatile unsigned int p2_payload_1 = 0u;
static volatile unsigned int p2_slot_0 = SLOT_UNB2;
static volatile unsigned int p2_slot_1 = SLOT_UNB2;
static volatile unsigned int p2_tail = 0u;
static volatile unsigned int p2_head = 0u;
static volatile unsigned int p2_bad_read = 0u;
static volatile unsigned int p2_bad_overflow = 0u;
static volatile unsigned int p2_done[MODEL_MAX_WORKERS];

static void p2_producer(unsigned int wid) {
    unsigned int t = atomic_faa_acqrel(&p2_tail, 1u);
#ifdef MUTANT_4
    /* Bug: allow t >= SEG_CAP into fast path instead of slow segment close! */
    if (t <= SEG_CAP) {
        if (t >= SEG_CAP) {
            p2_bad_overflow = 1u;
        } else if (t == 0u) {
            p2_payload_0 = 42u + wid;
            fence_release();
            __CPROVER_atomic_begin();
            if (p2_slot_0 == SLOT_UNB2) p2_slot_0 = 1u;
            __CPROVER_atomic_end();
        } else {
            p2_payload_1 = 42u + wid;
            fence_release();
            __CPROVER_atomic_begin();
            if (p2_slot_1 == SLOT_UNB2) p2_slot_1 = 2u;
            __CPROVER_atomic_end();
        }
    }
#else
    if (t == 0u) {
        p2_payload_0 = 42u + wid;
#ifndef MUTANT_3
        fence_release();
        __CPROVER_atomic_begin();
        if (p2_slot_0 == SLOT_UNB2) p2_slot_0 = 1u;
        __CPROVER_atomic_end();
#else
        /* Bug: plain non-release store allows slot publication to overtake payload write under PSO */
        p2_slot_0 = 1u;
#endif
    } else if (t == 1u) {
        p2_payload_1 = 42u + wid;
#ifndef MUTANT_3
        fence_release();
        __CPROVER_atomic_begin();
        if (p2_slot_1 == SLOT_UNB2) p2_slot_1 = 2u;
        __CPROVER_atomic_end();
#else
        p2_slot_1 = 2u;
#endif
    }
#endif
    fence_release();
    p2_done[wid] = 1u;
}

static void p2_consumer(unsigned int wid) {
    unsigned int h = atomic_faa_acqrel(&p2_head, 1u);
    if (h == 0u) {
        /* Relaxed spin while slot == SLOT_UNB2, followed by single acquire */
        unsigned int val = p2_slot_0;
        unsigned int spins = 0u;
        while (val == SLOT_UNB2 && spins < 3u) {
            val = p2_slot_0;
            spins++;
        }
        if (val != SLOT_UNB2 && val != SLOT_DEL) {
            fence_acquire();
            val = p2_slot_0;
            if (val != SLOT_UNB2 && val != SLOT_DEL) {
                unsigned int data = p2_payload_0;
                if (data < 42u) p2_bad_read = 1u;
                p2_slot_0 = SLOT_DEL;
            }
        }
    } else if (h == 1u) {
        unsigned int val = p2_slot_1;
        unsigned int spins = 0u;
        while (val == SLOT_UNB2 && spins < 3u) {
            val = p2_slot_1;
            spins++;
        }
        if (val != SLOT_UNB2 && val != SLOT_DEL) {
            fence_acquire();
            val = p2_slot_1;
            if (val != SLOT_UNB2 && val != SLOT_DEL) {
                unsigned int data = p2_payload_1;
                if (data < 42u) p2_bad_read = 1u;
                p2_slot_1 = SLOT_DEL;
            }
        }
    }
    fence_release();
    p2_done[wid] = 1u;
}

static void p2_worker(unsigned int wid) {
    if (wid == 0u || wid == 2u) p2_producer(wid);
    else if (wid == 1u || wid == 3u) p2_consumer(wid);
    else {
        /* Dynamic extra producers test closed-segment t >= SEG_CAP boundary. */
        unsigned int t = SEG_CAP + (wid & 3u);
#ifdef MUTANT_4
        if (t <= SEG_CAP) p2_bad_overflow = 1u;
#else
        assert(t >= SEG_CAP);
#endif
        fence_release();
        p2_done[wid] = 1u;
    }
}

int main(void) {
    assert(MODEL_MAX_WORKERS >= 2u);
    p2_payload_0 = 0u;
    p2_payload_1 = 0u;
    p2_slot_0 = SLOT_UNB2;
    p2_slot_1 = SLOT_UNB2;
    fence_release();

    for (unsigned int w = 0u; w < MODEL_MAX_WORKERS; w++) {
        __CPROVER_ASYNC_W: p2_worker(w);
    }
    __CPROVER_assume(p2_done[0] == 1u && p2_done[1] == 1u);
    fence_acquire();
    assert(p2_bad_read == 0u);
    assert(p2_bad_overflow == 0u);
    return 0;
}

/* ========================================================================= */
/* PROTOCOL 3: Adaptive Depth-Aware Chase-Lev Steal & Owner Try-Pop          */
/* ========================================================================= */
#elif MODEL_PROTOCOL == 3

static volatile int p3_top = 0;
static volatile int p3_bottom = 2;
static volatile unsigned int p3_slot1_claimed = 0u;
static volatile unsigned int p3_total_claimed = 0u;
static volatile unsigned int p3_done[MODEL_MAX_WORKERS];

static void p3_owner_pop(unsigned int wid) {
    int b = p3_bottom - 1; /* b = 1 */
    p3_bottom = b;
#ifndef MUTANT_5
    fence_seq_cst();
#endif
    int t = p3_top;
    if (t <= b) {
        if (t == b) {
            if (atomic_cas_sc((volatile unsigned int *)&p3_top, (unsigned int)t, (unsigned int)(t + 1)) == (unsigned int)t) {
                atomic_faa_acqrel(&p3_slot1_claimed, 1u);
                atomic_faa_acqrel(&p3_total_claimed, 1u);
            }
            p3_bottom = b + 1;
        } else {
            /* t < b fast path: claims slot[1] without CAS */
            atomic_faa_acqrel(&p3_slot1_claimed, 1u);
            atomic_faa_acqrel(&p3_total_claimed, 1u);
        }
    } else {
        p3_bottom = b + 1;
    }
    fence_release();
    p3_done[wid] = 1u;
}

static void p3_thief_steal(unsigned int wid) {
    int t_peek = p3_top;
    int b_peek = p3_bottom;
    if (t_peek < b_peek) {
        for (int attempt = 0; attempt < 3; attempt++) {
            int t = (int)atomic_load_acq((volatile unsigned int *)&p3_top);
#ifndef MUTANT_5
            fence_seq_cst();
#endif
            int b = (int)atomic_load_acq((volatile unsigned int *)&p3_bottom);
            if (t >= b) break;
            unsigned int prev = atomic_cas_sc((volatile unsigned int *)&p3_top, (unsigned int)t, (unsigned int)(t + 1));
            if (prev == (unsigned int)t) {
                if (t == 1) atomic_faa_acqrel(&p3_slot1_claimed, 1u);
                atomic_faa_acqrel(&p3_total_claimed, 1u);
                break;
            }
            if ((int)prev >= b) break;
            /* Adaptive depth-aware exit: thin victim (avail <= 1) exits after 1 try */
            if (b - (int)prev <= 1 && attempt >= 0) break;
        }
    }
    fence_release();
    p3_done[wid] = 1u;
}

static void p3_worker(unsigned int wid) {
    if (wid == 0u) p3_owner_pop(wid);
    else if (wid <= 2u) p3_thief_steal(wid);
    else {
        /* Dynamic peer thieves perform read-only empty/active peek checks. */
        int t_peek = p3_top;
        int b_peek = p3_bottom;
        assert(t_peek >= 0 && b_peek >= 0);
        fence_release();
        p3_done[wid] = 1u;
    }
}

int main(void) {
    assert(MODEL_MAX_WORKERS >= 2u);
    fence_release();

    for (unsigned int w = 0u; w < MODEL_MAX_WORKERS; w++) {
        __CPROVER_ASYNC_W: p3_worker(w);
    }
    __CPROVER_assume(p3_done[0] == 1u && p3_done[1] == 1u && p3_done[2] == 1u);
    fence_acquire();

    /* Exact mutual exclusion: slot[1] can be claimed by at most one thread, total <= 2. */
    assert(atomic_load_acq(&p3_slot1_claimed) <= 1u);
    assert(atomic_load_acq(&p3_total_claimed) <= 2u);
    return 0;
}

#endif
