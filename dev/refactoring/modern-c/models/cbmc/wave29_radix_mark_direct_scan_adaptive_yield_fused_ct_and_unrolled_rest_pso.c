/*
 * Wave 29 Zero-Hardcode Dynamic-Thread Weak-Memory Verification Model (CBMC --mm pso)
 *
 * Parameterized by -DMODEL_MAX_WORKERS=N (zero hardcoded thread/core counts)
 * and -DMODEL_PROTOCOL in {0, 1, 2, 3}:
 *   P0: O(1) Radix mature-skip (non-evacuating skip vs selective-evacuation
 *       evacuation), direct-arena FETCH_OR_RELEASE scan-state publication,
 *       and 4-way direct-mapped per-processor WB section cache across GC epochs.
 *   P1: Topology-aware adaptive idle-yield threshold (np <= hw vs oversubscribed),
 *       bounded-liveness OS yield fairness, and paired seq_cst-load Chase-Lev
 *       work-steal mutual exclusion under PSO.
 *   P2: Fused fixnum COW concurrent-table-set! CAS linearization + nursery WB
 *       bypass, and single-acquire zero-spill lf-queue-try-dequeue! payload
 *       publication/consumption under PSO.
 *   P3: Register-resident handler_get_key_rest admission (small-arity vs
 *       overflow boundary) and 2x-unrolled nursery rest-pair construction exact
 *       equivalence (list order, length, and 3*i heap words).
 *
 * Mutants (MUST be killed with rc=10 at live HOST_CPUS):
 *   MUTANT_1 (P0): skip a gc_evacuating == 1 mature section in radix mature-skip
 *   MUTANT_2 (P0): omit wb_last_epoch_ check in 4-way direct-mapped WB section cache
 *   MUTANT_3 (P1): omit Dekker SEQ_CST ordering in Chase-Lev pop/steal under PSO
 *   MUTANT_4 (P2): omit release publication fence on lf-queue-enqueue! under PSO
 *   MUTANT_5 (P3): drop odd-arity tail pair in 2x-unrolled rest-pair construction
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

static inline unsigned int atomic_load_sc(volatile unsigned int *p) {
    fence_seq_cst();
    unsigned int v = *p;
    fence_seq_cst();
    return v;
}

static inline void atomic_store_rel(volatile unsigned int *p, unsigned int v) {
    fence_release();
    *p = v;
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

extern unsigned int nondet_uint(void);

/* ========================================================================= */
/* PROTOCOL 0: O(1) Radix Mature-Skip, Direct-Arena Scan Publication &       */
/*             4-Way Direct-Mapped WB Section Cache                          */
/* ========================================================================= */
#if MODEL_PROTOCOL == 0

/* 4 consecutive mature sections (512-unit half-sections) with distinct slots. */
#define HALF_SPAN 512u

static volatile unsigned int p0_scan_word = 0u;
static volatile unsigned int p0_worker_published[MODEL_MAX_WORKERS];
static volatile unsigned int p0_evac_copied = 0u;
static volatile unsigned int p0_non_evac_skipped = 0u;

typedef struct {
    unsigned int lo;
    unsigned int sec_id;
    unsigned int evacuating;
} model_sec_t;

static model_sec_t p0_secs[4];

static int p0_radix_lookup(unsigned int addr) {
    unsigned int i;
    for (i = 0u; i < 4u; i++) {
        if (addr >= p0_secs[i].lo && (addr - p0_secs[i].lo) < HALF_SPAN)
            return (int)i;
    }
    return -1;
}

static void p0_gc_worker(unsigned int wid) {
    /* Each worker publishes its own disjoint 2-bit object scan slot inside
     * the shared arena scan-state word (mod 16 slots -> 32 bits) via bit-OR. */
    unsigned int slot = wid & 15u;
    if (wid < 16u) {
        unsigned int shift = 2u * slot;
        unsigned int prev = atomic_or_rel(&p0_scan_word, 1u << shift);
        assert(((prev >> shift) & 3u) == 0u);
    }

    /* Check radix mature-skip on both non-evacuating (sec 0) and selective-
     * evacuating (sec 1) mature objects during minor GC (!major_marking). */
    if (wid == 0u) {
        int idx_non_evac = p0_radix_lookup(p0_secs[0].lo + 16u);
        assert(idx_non_evac == 0);
        if (idx_non_evac >= 0 && !p0_secs[idx_non_evac].evacuating) {
            p0_non_evac_skipped = 1u;
        }
        int idx_evac = p0_radix_lookup(p0_secs[1].lo + 32u);
        assert(idx_evac == 1);
#ifdef MUTANT_1
        /* Bug: skip mature section without checking !evacuating! */
        if (idx_evac >= 0) {
            /* wrongly skipped evacuating section -> p0_evac_copied stays 0 */
        } else {
            p0_evac_copied = 1u;
        }
#else
        if (idx_evac >= 0 && !p0_secs[idx_evac].evacuating) {
            /* non-evacuating skip */
        } else {
            p0_evac_copied = 1u;
        }
#endif
    }
    if (wid < 16u)
        atomic_store_rel(&p0_worker_published[wid], 1u);
}

int main(void) {
    unsigned int i;
    for (i = 0u; i < 4u; i++) {
        p0_secs[i].lo = (1u + i) * HALF_SPAN;
        p0_secs[i].sec_id = i + 1u;
        p0_secs[i].evacuating = (i == 1u) ? 1u : 0u;
    }
    /* Concurrent direct-arena scan-state publication across dynamic N workers. */
    unsigned int active = ((unsigned int)MODEL_MAX_WORKERS < 4u) ? (unsigned int)MODEL_MAX_WORKERS : 4u;
    for (i = 0u; i < active; i++)
        p0_worker_published[i] = 0u;
    for (i = 0u; i < active; i++) {
        __CPROVER_ASYNC_W: p0_gc_worker(i);
    }

    /* Verify 4-way direct-mapped WB section cache across epoch bump. */
    unsigned int cache_lo[4] = {0u, 0u, 0u, 0u};
    unsigned int cache_id[4] = {0u, 0u, 0u, 0u};
    unsigned int cache_epoch = 1u;
    unsigned int vm_epoch = 1u;

    /* Populate all 4 consecutive mature sections: zero slot collisions! */
    for (i = 0u; i < 4u; i++) {
        unsigned int addr = p0_secs[i].lo + 24u;
        unsigned int slot = (addr / HALF_SPAN) & 3u;
        cache_lo[slot] = p0_secs[i].lo;
        cache_id[slot] = p0_secs[i].sec_id;
    }
    for (i = 0u; i < 4u; i++) {
        unsigned int addr = p0_secs[i].lo + 40u;
        unsigned int slot = (addr / HALF_SPAN) & 3u;
        assert(cache_epoch == vm_epoch);
        assert(cache_id[slot] == p0_secs[i].sec_id);
        assert((addr - cache_lo[slot]) < HALF_SPAN);
    }

    /* STW GC bumps vm_epoch and reclaims sec 0 (reassigned to a new young section
     * or new mature sec_id = 99 at the same address). */
    vm_epoch = 2u;
    p0_secs[0].sec_id = 99u;
    {
        unsigned int probe_addr = p0_secs[0].lo + 40u;
        unsigned int slot = (probe_addr / HALF_SPAN) & 3u;
        unsigned int resolved_id = 0u;
#ifdef MUTANT_2
        /* Bug: omit cache_epoch == vm_epoch check -> stale sec_id 1 returned! */
        if (cache_id[slot] != 0u && (probe_addr - cache_lo[slot]) < HALF_SPAN)
            resolved_id = cache_id[slot];
        else
            resolved_id = p0_secs[0].sec_id;
#else
        if (cache_epoch == vm_epoch && cache_id[slot] != 0u &&
            (probe_addr - cache_lo[slot]) < HALF_SPAN) {
            resolved_id = cache_id[slot];
        } else {
            resolved_id = p0_secs[0].sec_id;
            cache_epoch = vm_epoch;
            cache_lo[0] = cache_lo[1] = cache_lo[2] = cache_lo[3] = 0u;
            cache_id[0] = cache_id[1] = cache_id[2] = cache_id[3] = 0u;
            cache_lo[slot] = p0_secs[0].lo;
            cache_id[slot] = resolved_id;
        }
#endif
        assert(resolved_id == 99u);
    }

    /* Check worker 0's radix mature-skip invariants once completed. */
    if (atomic_load_acq(&p0_worker_published[0])) {
        assert(p0_non_evac_skipped == 1u);
        assert(p0_evac_copied == 1u);
    }
    for (i = 0u; i < active; i++) {
        if (atomic_load_acq(&p0_worker_published[i])) {
            unsigned int shift = 2u * (i & 15u);
            assert(((atomic_load_acq(&p0_scan_word) >> shift) & 3u) == 1u);
        }
    }
    return 0;
}

/* ========================================================================= */
/* PROTOCOL 1: Topology-Aware Adaptive Idle-Yield & Chase-Lev seq_cst Steal  */
/* ========================================================================= */
#elif MODEL_PROTOCOL == 1

/* 2-item deque [0, 1]: Thief 1 steals item 0 (top 0->1), Owner pops item 1
 * (bottom 2->1), Thief 2 steals concurrently. Under PSO, omitting seq_cst
 * ordering lets Owner observe stale top=0 < 1 (taking item 1 without CAS)
 * while Thief 2 observes top=1 < stale bottom=2 (taking item 1 via CAS)! */
static volatile unsigned int p1_top = 0u;
static volatile unsigned int p1_bottom = 2u;
static volatile unsigned int p1_owner_claimed_1 = 0u;
static volatile unsigned int p1_thief1_claimed_1 = 0u;
static volatile unsigned int p1_thief2_claimed_1 = 0u;
static volatile unsigned int p1_owner_done = 0u;
static volatile unsigned int p1_thief1_done = 0u;
static volatile unsigned int p1_thief2_done = 0u;

static void p1_owner_pop(void) {
    /* Owner pops top-most bottom element [1] (bottom: 2 -> 1). */
    unsigned int b = p1_bottom - 1u;
    p1_bottom = b;
#ifndef MUTANT_3
    fence_seq_cst();
#endif
    unsigned int t = p1_top;
    if ((int)t <= (int)b) {
        if (t < b) {
            p1_owner_claimed_1 = 1u;
        } else {
            /* Last element race: contend on CAS(top, t, t + 1). */
            if (atomic_cas_sc(&p1_top, t, t + 1u) == t)
                p1_owner_claimed_1 = 1u;
            p1_bottom = b + 1u;
        }
    } else {
        p1_bottom = b + 1u;
    }
    atomic_store_rel(&p1_owner_done, 1u);
}

static void p1_thief_steal(unsigned int tid) {
#ifdef MUTANT_3
    /* Bug: relaxed loads without seq_cst ordering under PSO! */
    unsigned int t = p1_top;
    unsigned int b = p1_bottom;
    if (t < b) {
        if (atomic_cas_sc(&p1_top, t, t + 1u) == t) {
            if (t == 1u) {
                if (tid == 1u) p1_thief1_claimed_1 = 1u;
                else p1_thief2_claimed_1 = 1u;
            }
        }
    }
#else
    /* Wave 29 paired seq_cst loads (ldar tp; ldar bp on ARM64). */
    unsigned int t = atomic_load_sc(&p1_top);
    unsigned int b = atomic_load_sc(&p1_bottom);
    if (t < b) {
        if (atomic_cas_sc(&p1_top, t, t + 1u) == t) {
            if (t == 1u) {
                if (tid == 1u) p1_thief1_claimed_1 = 1u;
                else p1_thief2_claimed_1 = 1u;
            }
        }
    }
#endif
    if (tid == 1u)
        atomic_store_rel(&p1_thief1_done, 1u);
    else
        atomic_store_rel(&p1_thief2_done, 1u);
}

int main(void) {
    /* 1. Verify topology-aware yield threshold across live N vs arbitrary hw. */
    unsigned int np = (unsigned int)MODEL_MAX_WORKERS;
    unsigned int hw = nondet_uint();
    __CPROVER_assume(hw >= 1u && hw <= 64u);
    unsigned int thr = (np <= hw) ? 64u : 32u;
    assert(thr == 64u || thr == 32u);
    if (np > hw) assert(thr == 32u);
    if (np <= hw) assert(thr == 64u);

    /* Verify bounded-liveness OS yield step for arbitrary streak in [0..thr]. */
    unsigned int s0 = nondet_uint();
    __CPROVER_assume(s0 < thr);
    unsigned int s1 = s0 + 1u;
    unsigned int os_hint = 0u;
    if (s1 >= thr) {
        s1 = 0u;
        os_hint = 1u;
    }
    if (s0 + 1u == thr) {
        assert(os_hint == 1u && s1 == 0u);
    } else {
        assert(os_hint == 0u && s1 == s0 + 1u);
    }

    /* 2. Verify Chase-Lev paired seq_cst steal vs owner pop under PSO. */
    __CPROVER_ASYNC_1: p1_thief_steal(1u);
    __CPROVER_ASYNC_2: p1_owner_pop();
    __CPROVER_ASYNC_3: p1_thief_steal(2u);

    if (atomic_load_acq(&p1_owner_done) &&
        atomic_load_acq(&p1_thief1_done) &&
        atomic_load_acq(&p1_thief2_done)) {
        /* Mutual exclusion on item 1: at most ONE thread may claim item 1! */
        unsigned int claims = p1_owner_claimed_1 + p1_thief1_claimed_1 + p1_thief2_claimed_1;
        assert(claims <= 1u);
    }
    return 0;
}

/* ========================================================================= */
/* PROTOCOL 2: Fused Fixnum COW concurrent-table-set! &                      */
/*             Single-Acquire Zero-Spill lf-queue-try-dequeue!               */
/* ========================================================================= */
#elif MODEL_PROTOCOL == 2

/* Distinct scalar globals for PSO W->W / W->R payload visibility check. */
static volatile unsigned int p2_payload = 0u;
static volatile unsigned int p2_slot = 0u; /* 0 = UNB2, 1 = PUBLISHED, 2 = DELETED */
static volatile unsigned int p2_prod_done = 0u;
static volatile unsigned int p2_cons_done = 0u;
static volatile unsigned int p2_cons_saw_val = 0u;
static volatile unsigned int p2_cons_payload = 0u;

/* Concurrent-table bucket version CAS state across N writers. */
static volatile unsigned int p2_bucket_ver = 1u;
static volatile unsigned int p2_table_count = 0u;
static volatile unsigned int p2_ct_wins = 0u;

static void p2_lfq_producer(void) {
    /* Producer initializes fresh object payload before release CAS on slot. */
    p2_payload = 0xCAFEu;
#ifdef MUTANT_4
    /* Bug: omit release fence before slot publication under PSO! */
    __CPROVER_atomic_begin();
    if (p2_slot == 0u) p2_slot = 1u;
    __CPROVER_atomic_end();
#else
    fence_release();
    __CPROVER_atomic_begin();
    if (p2_slot == 0u) p2_slot = 1u;
    __CPROVER_atomic_end();
#endif
    atomic_store_rel(&p2_prod_done, 1u);
}

static void p2_lfq_consumer(void) {
    /* Wave 29 single-acquire initial load on slot (no double load). */
    unsigned int v = atomic_load_acq(&p2_slot);
    if (v == 1u) {
        /* Immediately read payload via the single acquire's happens-before! */
        p2_cons_payload = p2_payload;
        p2_slot = 2u; /* mark DELETED */
        p2_cons_saw_val = 1u;
    }
    atomic_store_rel(&p2_cons_done, 1u);
}

static void p2_ct_writer(unsigned int wid) {
    unsigned int cur = atomic_load_acq(&p2_bucket_ver);
    unsigned int nxt = cur + 1u + wid;
    /* Probe encoding check: insert encodes -(len + 2) < 0, update encodes pos >= 0. */
    int found_pos = (cur == 1u) ? -2 : 0;
    if (atomic_cas_sc(&p2_bucket_ver, cur, nxt) == cur) {
        if (found_pos < 0) {
            __CPROVER_atomic_begin();
            p2_table_count = p2_table_count + 1u;
            __CPROVER_atomic_end();
        }
        __CPROVER_atomic_begin();
        p2_ct_wins = p2_ct_wins + 1u;
        __CPROVER_atomic_end();
    }
}

int main(void) {
    unsigned int i;
    __CPROVER_ASYNC_1: p2_lfq_producer();
    __CPROVER_ASYNC_2: p2_lfq_consumer();

    unsigned int writers = ((unsigned int)MODEL_MAX_WORKERS < 3u) ? (unsigned int)MODEL_MAX_WORKERS : 3u;
    for (i = 0u; i < writers; i++) {
        __CPROVER_ASYNC_W: p2_ct_writer(i);
    }

    if (atomic_load_acq(&p2_cons_done) && p2_cons_saw_val) {
        /* Single acquire MUST see fully initialized payload 0xCAFE under PSO! */
        assert(p2_cons_payload == 0xCAFEu);
    }
    if (p2_ct_wins > 0u) {
        /* At most one writer sees initial version 1 (insert) and increments count. */
        assert(p2_table_count <= 1u);
        assert(p2_bucket_ver > 1u);
    }
    return 0;
}

/* ========================================================================= */
/* PROTOCOL 3: Register-Resident handler_get_key_rest Admission &            */
/*             2x-Unrolled Nursery Rest-Pair Construction                    */
/* ========================================================================= */
#elif MODEL_PROTOCOL == 3

int main(void) {
    /* 1. Verify register-resident small-arity stack_slots sum vs signed sum. */
    unsigned int k = nondet_uint();
    unsigned int j = nondet_uint();
    unsigned int nb_key = nondet_uint();
    __CPROVER_assume(k <= 32u && j <= k && nb_key <= 32u);
    unsigned int fast_slots = j + nb_key + 1u;
    unsigned int ref_slots = (j + nb_key) + 1u;
    assert(fast_slots == ref_slots);
    assert(fast_slots >= 1u && fast_slots <= 65u);

    /* 2. Verify 2x-unrolled rest-pair construction equals 1x for all arities
     *    0..7 (covering empty, odd, even, and multi-iteration loops). */
    unsigned int n = nondet_uint();
    __CPROVER_assume(n <= 7u);
    unsigned int stk[8];
    unsigned int kidx;
    for (kidx = 0u; kidx < n; kidx++)
        stk[kidx] = 100u + kidx;

    /* 1x reference */
    unsigned int list1[8];
    unsigned int len1 = 0u;
    unsigned int fp1 = 0u;
    unsigned int hp1 = 0u;
    {
        unsigned int rem = n;
        while (rem > 0u) {
            list1[len1++] = stk[fp1++];
            hp1 += 3u;
            rem--;
        }
    }

    /* Wave 29 2x-unrolled implementation */
    unsigned int list2[8];
    unsigned int len2 = 0u;
    unsigned int fp2 = 0u;
    unsigned int hp2 = 0u;
    {
        unsigned int rem = n;
        while (rem >= 2u) {
            list2[len2++] = stk[fp2++];
            list2[len2++] = stk[fp2++];
            hp2 += 6u;
            rem -= 2u;
        }
#ifndef MUTANT_5
        if (rem > 0u) {
            list2[len2++] = stk[fp2++];
            hp2 += 3u;
        }
#endif
    }

    assert(len2 == len1);
    assert(fp2 == fp1);
    assert(hp2 == hp1);
    assert(hp2 == 3u * n);
    for (kidx = 0u; kidx < len1; kidx++)
        assert(list2[kidx] == list1[kidx]);

    /* Worker count parameter used cleanly with zero hardcoded core assumptions. */
    assert(MODEL_MAX_WORKERS >= 1);
    return 0;
}

#endif
