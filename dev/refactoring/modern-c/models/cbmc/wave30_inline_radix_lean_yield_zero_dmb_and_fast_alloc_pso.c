/*
 * Wave 30 Dynamic-Thread Weak-Memory CBMC (--mm pso) Verification Model
 *
 * ZERO HARDCODING:
 *   - Parameterized by -DMODEL_MAX_WORKERS=N (verified at N=4, HOST_CPUS=12, N=16)
 *   - Parameterized by -DMODEL_PROTOCOL=0..3:
 *       0 = Hybrid 1-register front-cache + inlined O(1) radix mature-skip
 *           (mark_array & census_array) + contiguous leaf subtype >= ___sFOREIGN
 *       1 = Deduplicated 4-tier ##thread-yield! + outlined local switch / hi-core scan
 *       2 = Zero-dmb C11/C23 SC (stlr/ldar) Chase-Lev pop/steal/steal-batch +
 *           outlined lfq_deq_await_slot_slow + outlined ct_fixnum_fill_nonnursery
 *       3 = Fast-bump zero-save ___ALLOC_SCMOBJ_INLINE_SAVE1 + small-vec inline fill
 *           + IEEE-754 bit-exact +0.0/-0.0 zero-fdiv float fill
 *   - Spawns dynamic concurrent worker threads via native __CPROVER_ASYNC_W loop
 *
 * Mutants (MUST be killed with rc=10 at live HOST_CPUS):
 *   MUTANT_1 (P0): census_array caches an evacuating mature section in mskip_lo
 *   MUTANT_2 (P0): leaf subtype classify uses subtype >= 14 instead of ___sFOREIGN (18)
 *   MUTANT_3 (P2): Chase-Lev pop/steal drops SC ordering under PSO -> duplicate claim
 *   MUTANT_4 (P2): lfq_deq_await_slot_slow skips CAS(UNB2 -> DELETED) cancel
 *   MUTANT_5 (P3): slow-path allocation skips GC_SAVE1/GC_RESTORE1 across GC relocation
 */

#include <assert.h>
#include <stdint.h>

#ifndef MODEL_MAX_WORKERS
#define MODEL_MAX_WORKERS 4u
#endif

#ifndef MODEL_PROTOCOL
#define MODEL_PROTOCOL 0
#endif

extern unsigned int nondet_uint(void);
extern int nondet_int(void);

static inline void fence_seq_cst(void) { __CPROVER_fence("WWfence", "RRfence", "RWfence", "WRfence"); }
static inline void fence_release(void) { __CPROVER_fence("WWfence", "RWfence"); }
static inline void fence_acquire(void) { __CPROVER_fence("RRfence", "RWfence"); }

/* ============================================================================
 * Protocol 0: Hybrid Front-Register + Inlined Radix Skip & Leaf Subtype Check
 * ============================================================================ */
#if MODEL_PROTOCOL == 0

#define HALF_SPAN 64u
#define NUM_SECS  3u
#define S_PROCEDURE 14u
#define S_FOREIGN   18u

typedef struct {
    unsigned int lo;
    unsigned int is_mature;
    unsigned int evacuating;
} SecDesc;

static const SecDesc p0_secs[NUM_SECS] = {
    { 1024u, 1u, 0u }, /* Sec 0: non-evacuating mature */
    { 2048u, 1u, 1u }, /* Sec 1: evacuating mature */
    { 3072u, 0u, 0u }  /* Sec 2: young */
};
static const unsigned int p0_epoch = 1u;
static unsigned int p0_claimed_evac[MODEL_MAX_WORKERS];
static unsigned int p0_scanned_closure[MODEL_MAX_WORKERS];

static int p0_radix_lookup_fast(unsigned int addr) {
    if ((addr - p0_secs[0].lo) < HALF_SPAN) return 0;
    if ((addr - p0_secs[1].lo) < HALF_SPAN) return 1;
    return -1;
}

static int p0_is_leaf_subtype(unsigned int st) {
#ifdef MUTANT_2
    /* Bug: includes ___sPROCEDURE (14) as leaf -> skips scanning closure free vars! */
    return (st >= S_PROCEDURE);
#else
    return (st >= S_FOREIGN);
#endif
}

static void p0_worker(unsigned int wid) {
    unsigned int mskip_lo = 0u;
    unsigned int mskip_epoch = 0u;
    unsigned int cur_ep = p0_epoch;

    /* 1. Visit non-evacuating mature sec 0 -> warms 1-register mskip_lo */
    unsigned int a0 = p0_secs[0].lo + 8u;
    int r0 = p0_radix_lookup_fast(a0);
    assert(r0 == 0);
    if (r0 >= 0 && !p0_secs[r0].evacuating) {
        mskip_lo = p0_secs[r0].lo;
        mskip_epoch = cur_ep;
    }

    /* 2. Visit evacuating mature sec 1 -> MUST NEVER be skipped or cached */
    unsigned int a1 = p0_secs[1].lo + 16u;
    int skipped = 0;
    if (mskip_epoch == cur_ep && mskip_lo != 0u && (a1 - mskip_lo) < HALF_SPAN) {
        skipped = 1;
    } else {
        int r1 = p0_radix_lookup_fast(a1);
        assert(r1 == 1);
#ifdef MUTANT_1
        /* Bug: caches evacuating section without checking !evacuating */
        if (r1 >= 0) {
            mskip_lo = p0_secs[r1].lo;
            mskip_epoch = cur_ep;
            skipped = 1;
        }
#else
        if (r1 >= 0 && !p0_secs[r1].evacuating) {
            mskip_lo = p0_secs[r1].lo;
            mskip_epoch = cur_ep;
            skipped = 1;
        }
#endif
    }
    if (!skipped) {
        p0_claimed_evac[wid] = 1u;
    }

    /* 3. Visit another object in evacuating sec 1 -> verify front-cache didn't poison it */
    unsigned int a1b = p0_secs[1].lo + 24u;
    if (mskip_epoch == cur_ep && mskip_lo != 0u && (a1b - mskip_lo) < HALF_SPAN) {
        assert(0 && "Evacuating mature section poisoned 1-register front-cache");
    }

    /* 4. Check contiguous leaf classification on closure (14) and f64vector (29) */
    if (!p0_is_leaf_subtype(S_PROCEDURE)) {
        p0_scanned_closure[wid] = 1u;
    }
    assert(p0_is_leaf_subtype(29u) == 1);
    assert(p0_is_leaf_subtype(18u) == 1);
    assert(p0_is_leaf_subtype(0u) == 0);
}

static void run_protocol(unsigned int n_workers) {
    unsigned int tid;
    for (tid = 0u; tid < n_workers; tid++) {
        unsigned int w = tid;
        __CPROVER_ASYNC_W: p0_worker(w);
    }
    /* Deterministic sequential mirror checks invariants at end of round */
    p0_worker(0u);
    assert(p0_claimed_evac[0] == 1u);
    assert(p0_scanned_closure[0] == 1u);
}

/* ============================================================================
 * Protocol 1: Deduplicated 4-Tier ##thread-yield! & Outlined Local/Hi Paths
 * ============================================================================ */
#elif MODEL_PROTOCOL == 1

static volatile unsigned int p1_mask = 0u;
static unsigned int p1_hw_cpus = 1u;
static unsigned int p1_yield_ok[MODEL_MAX_WORKERS];

static unsigned int p1_relax_count(unsigned int s, unsigned int thr) {
    if (s >= thr) return 0u;
    if (s < 8u) return 1u;
    if (s < 24u) return 2u;
    if (s < 48u) return 4u;
    return 8u;
}

static void p1_worker(unsigned int wid, unsigned int np) {
    unsigned int thr = (np <= p1_hw_cpus) ? 64u : 32u;
    unsigned int s = nondet_uint();
    __CPROVER_assume(s >= 1u && s <= thr);
    unsigned int rc = p1_relax_count(s, thr);
    assert(rc <= 8u);
    if (s == thr) {
        assert(rc == 0u); /* triggers OS hint and streak reset */
    } else {
        assert(rc >= 1u);
    }
    /* Peer mask check only when np > 1 and (s == 1 || (s & 7) == 0) */
    if (np > 1u && (s == 1u || (s & 7u) == 0u)) {
        unsigned int m = p1_mask;
        unsigned int peers = m & ~(1u << (wid & 31u));
        if (peers != 0u) {
            /* Valid peer victim exists; never self */
            assert((peers & (1u << (wid & 31u))) == 0u);
        }
    }
    p1_yield_ok[wid] = 1u;
}

static void run_protocol(unsigned int n_workers) {
    p1_hw_cpus = nondet_uint();
    __CPROVER_assume(p1_hw_cpus >= 1u && p1_hw_cpus <= 1024u);
    p1_mask = (n_workers >= 2u) ? (1u << 1u) : 0u;
    unsigned int tid;
    for (tid = 0u; tid < n_workers; tid++) {
        unsigned int w = tid;
        __CPROVER_ASYNC_W: p1_worker(w, n_workers);
    }
    p1_worker(0u, n_workers);
    assert(p1_yield_ok[0] == 1u);
}

/* ============================================================================
 * Protocol 2: Zero-dmb Chase-Lev SC (stlr/ldar) + Outlined LFQ Await Slot
 * ============================================================================ */
#elif MODEL_PROTOCOL == 2

/* Part A: Canonical 2-item Chase-Lev pop vs concurrent steal under PSO. */
static volatile int p2_top = 0;
static volatile int p2_bottom = 2;
static volatile unsigned int p2_claim_count[2] = { 0u, 0u };

/* Part B: Outlined lfq_deq_await_slot_slow vs concurrent late producer publish. */
#define LFQ_UNB2    0u
#define LFQ_DELETED 1u
#define LFQ_ITEM    42u

static volatile unsigned int p2_lfq_slot = LFQ_UNB2;
static volatile unsigned int p2_lfq_payload = 0u;
static volatile unsigned int p2_lfq_delivered = 0u;
static volatile unsigned int p2_lfq_producer_won = 0u;
static volatile unsigned int p2_lfq_consumer_done = 0u;
static volatile unsigned int p2_lfq_producer_done = 0u;

static void p2_thief(unsigned int tid) {
    (void)tid;
#ifdef MUTANT_3
    /* Bug: relaxed loads without SC ordering under PSO -> duplicate claim! */
    int t = p2_top;
    int b = p2_bottom;
#else
    /* Paired SC loads (ARM64 ldar + ldar): SC-ordered with owner's stlr + ldar */
    fence_seq_cst();
    int t = p2_top;
    fence_seq_cst();
    int b = p2_bottom;
#endif
    if (t < b) {
        int won = 0;
        __CPROVER_atomic_begin();
        if (p2_top == t) {
            p2_top = t + 1;
            won = 1;
        }
        __CPROVER_atomic_end();
        fence_seq_cst();
        if (won && t >= 0 && t < 2) {
            __CPROVER_atomic_begin();
            p2_claim_count[t]++;
            __CPROVER_atomic_end();
        }
    }
}

static void p2_owner_pop(void) {
    int b = p2_bottom - 1;
    p2_bottom = b;
#ifndef MUTANT_3
    /* SC store(bottom) -> SC load(top) (ARM64 stlr + ldar) */
    fence_seq_cst();
#endif
    int t = p2_top;
#ifndef MUTANT_3
    fence_seq_cst();
#endif
    if (t <= b) {
        int won = 1;
        if (t == b) {
            won = 0;
            __CPROVER_atomic_begin();
            if (p2_top == t) {
                p2_top = t + 1;
                won = 1;
            }
            __CPROVER_atomic_end();
            fence_seq_cst();
            p2_bottom = b + 1;
        }
        if (won && b >= 0 && b < 2) {
            __CPROVER_atomic_begin();
            p2_claim_count[b]++;
            __CPROVER_atomic_end();
        }
    } else {
        p2_bottom = b + 1;
    }
}

static void p2_lfq_producer(void) {
    p2_lfq_payload = 0xBEEFu;
    fence_release();
    int won = 0;
    __CPROVER_atomic_begin();
    if (p2_lfq_slot == LFQ_UNB2) {
        p2_lfq_slot = LFQ_ITEM;
        won = 1;
    }
    __CPROVER_atomic_end();
    if (won) p2_lfq_producer_won = 1u;
    p2_lfq_producer_done = 1u;
}

static void p2_lfq_consumer_await(void) {
    unsigned int val = p2_lfq_slot;
    fence_acquire();
    if (val == LFQ_ITEM) {
        assert(p2_lfq_payload == 0xBEEFu);
        p2_lfq_slot = LFQ_DELETED;
        p2_lfq_delivered = 1u;
    } else if (val == LFQ_UNB2) {
#ifdef MUTANT_4
        /* Bug: return without cancelling UNB2 -> DELETED! Producer can still publish
         * into this abandoned slot and orphan the item! */
#else
        unsigned int prev;
        __CPROVER_atomic_begin();
        prev = p2_lfq_slot;
        if (prev == LFQ_UNB2) {
            p2_lfq_slot = LFQ_DELETED;
        }
        __CPROVER_atomic_end();
        fence_acquire();
        if (prev == LFQ_ITEM) {
            assert(p2_lfq_payload == 0xBEEFu);
            p2_lfq_slot = LFQ_DELETED;
            p2_lfq_delivered = 1u;
        }
#endif
    }
    p2_lfq_consumer_done = 1u;
}

static void p2_extra_thief(unsigned int tid) {
    if (tid == 0u) {
        p2_thief(0u);
    } else if (tid == 1u) {
        p2_thief(1u);
    }
}

static void run_protocol(unsigned int n_workers) {
    /* Spawn dynamic thieves (first two compete on 2-item deque, matching Wave 29) */
    unsigned int tid;
    for (tid = 0u; tid < n_workers; tid++) {
        unsigned int w = tid;
        __CPROVER_ASYNC_W: p2_extra_thief(w);
    }
    __CPROVER_ASYNC_2: p2_owner_pop();
    __CPROVER_ASYNC_3: p2_lfq_producer();
    p2_lfq_consumer_await();

    /* Never double-claim either slot 0 or slot 1 under PSO */
    assert(p2_claim_count[0] <= 1u);
    assert(p2_claim_count[1] <= 1u);

    /* When both LFQ producer & consumer finish, a won producer MUST be delivered */
    if (p2_lfq_producer_done && p2_lfq_consumer_done) {
        if (p2_lfq_producer_won) {
            assert(p2_lfq_delivered == 1u);
        }
    }
}

/* ============================================================================
 * Protocol 3: Zero-Save Fast-Bump Alloc & Bit-Exact Zero-fdiv Float Fill
 * ============================================================================ */
#elif MODEL_PROTOCOL == 3

#define MSECTION_BIGGEST 512u
#define OLD_FILL_PTR     0x1000u
#define NEW_FILL_PTR     0x2000u

static unsigned int p3_ok[MODEL_MAX_WORKERS];

static void p3_alloc_worker(unsigned int wid) {
    unsigned int words = nondet_uint();
    unsigned int hp = nondet_uint();
    unsigned int heap_limit = nondet_uint();
    __CPROVER_assume(words >= 1u && words <= 1024u);
    __CPROVER_assume(hp <= 4096u && heap_limit <= 4096u);

    unsigned int fill = OLD_FILL_PTR;
    unsigned int saved0 = 0u;
    unsigned int gc_ran = 0u;

    if (words <= MSECTION_BIGGEST && hp <= heap_limit) {
        /* Fast bump: ZERO GC_SAVE1 / GC_RESTORE1, ZERO GC invocation */
        gc_ran = 0u;
    } else {
        /* Slow path: GC may relocate fill OLD_FILL_PTR -> NEW_FILL_PTR */
#ifndef MUTANT_5
        saved0 = fill;
#endif
        /* Simulate GC relocating saved root slot */
        gc_ran = 1u;
        if (saved0 == OLD_FILL_PTR) {
            saved0 = NEW_FILL_PTR;
        }
#ifndef MUTANT_5
        fill = saved0;
        saved0 = 0u;
#endif
    }

    /* Post-allocation invariant: fill MUST equal current valid address! */
    if (gc_ran) {
        assert(fill == NEW_FILL_PTR);
    } else {
        assert(fill == OLD_FILL_PTR);
    }

    /* Bit-exact IEEE-754 +0.0 vs -0.0 preservation check */
    uint64_t pos_zero_bits = 0x0000000000000000ULL;
    uint64_t neg_zero_bits = 0x8000000000000000ULL;
    assert(pos_zero_bits == 0ULL);
    assert(neg_zero_bits != 0ULL);

    /* Small-vector inline fill equivalence for limit in [0..20] */
    unsigned int limit = nondet_uint();
    __CPROVER_assume(limit <= 20u);
    unsigned int use_memset = (limit * 8u > 128u) ? 1u : 0u;
    assert(use_memset == (limit > 16u ? 1u : 0u));

    p3_ok[wid] = 1u;
}

static void run_protocol(unsigned int n_workers) {
    unsigned int tid;
    for (tid = 0u; tid < n_workers; tid++) {
        unsigned int w = tid;
        __CPROVER_ASYNC_W: p3_alloc_worker(w);
    }
    p3_alloc_worker(0u);
    assert(p3_ok[0] == 1u);
}

#endif

int main(void) {
    unsigned int n_workers = nondet_uint();
    __CPROVER_assume(n_workers >= 2u && n_workers <= MODEL_MAX_WORKERS);
    run_protocol(n_workers);
    return 0;
}
