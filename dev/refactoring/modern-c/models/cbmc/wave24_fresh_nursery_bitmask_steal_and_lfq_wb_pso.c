/*
 * Wave 24 Zero-Hardcode Dynamic-Thread Weak-Memory CBMC Model (--mm pso)
 * =====================================================================
 * Parameterized by:
 *   -DMODEL_MAX_WORKERS=<N>  (swept at N=4, live HOST_CPUS=12, N=16; NO hardcoded thread count!)
 *   -DMODEL_PROTOCOL=0..3    (selects one of the 4 Wave 24 protocols)
 *   -DMUTANT_1 .. -DMUTANT_5 (injects weak-memory / contract bugs; all 5 MUST fail with rc=10)
 *
 * Protocols:
 *   0: Fresh-Section Local Nursery Escape Reset + local_still_escaped_ Split
 *      - MUTANT_1: omit clearing wb_young_span_ on fresh-section reset -> silent escape
 *                  bypasses slow WB -> local compaction moves escaped object under peer read!
 *      - MUTANT_2: sweep young_still_objs_ locally despite local_still_escaped_ == 1 ->
 *                  peer holding older-msection still pointer hits use-after-free!
 *   1: Wait-Free runq_nonempty_mask_ (fetch_or RELEASE / fetch_and under lock(proc)) + Steal Yield
 *      - MUTANT_3: drop RELEASE ordering on btq publish / mask fetch_or -> stealer reads uninit payload!
 *      - MUTANT_4: replace atomic fetch_or with non-atomic load-modify-store -> lost bit update!
 *   2: O(1) Empty-Mask P2C Placement + Single-Writer slot15 SEQ_CST Dekker Wakeup
 *      - MUTANT_5: drop SEQ_CST Dekker fence between slot15++ and idle_count load -> lost wakeup!
 *   3: Value-Aware lf-queue Enqueue Write Barrier + Single-Vector 304-Word Publish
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

static inline unsigned int atomic_cas_uint(volatile unsigned int *p, unsigned int expected, unsigned int desired) {
    unsigned int prev;
    __CPROVER_atomic_begin();
    prev = *p;
    if (prev == expected) *p = desired;
    __CPROVER_atomic_end();
    return prev;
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

static inline uint64_t atomic_fetch_and_u64(volatile uint64_t *p, uint64_t mask) {
    uint64_t prev;
    __CPROVER_atomic_begin();
    prev = *p;
    *p = prev & mask;
    __CPROVER_atomic_end();
    return prev;
}

/* ========================================================================= */
/* PROTOCOL 0: Fresh-Section Local Nursery Reset + local_still_escaped_      */
/* ========================================================================= */
#if MODEL_PROTOCOL == 0

static volatile unsigned int p0_local_young_escaped = 1u;
static volatile unsigned int p0_local_still_escaped = 1u;
static volatile unsigned int p0_wb_young_span = 2432u;  /* stale cache from old section */
static volatile unsigned int p0_wb_last_card = 1u;

/* Simulated objects */
static volatile unsigned int p0_old_still_freed = 0u;   /* still obj reachable from old section */
static volatile unsigned int p0_new_obj_addr = 100u;    /* object allocated in fresh section */
static volatile unsigned int p0_new_obj_val = 0u;
static volatile unsigned int p0_new_obj_moved = 0u;
static volatile unsigned int p0_shared_slot = 0u;       /* external young target object */
static volatile unsigned int p0_shared_published = 0u;
static volatile unsigned int p0_local_gc_done = 0u;

static void proto_worker(unsigned int tid, unsigned int n_workers) {
    (void)n_workers;
    if (tid == 0u) {
        /* 1. Switch to brand-new empty heap msection: reset local_young_escaped_ = 0,
         *    preserve local_still_escaped_ = 1, clear WB bypass caches. */
        p0_local_still_escaped = 1u;
        p0_local_young_escaped = 0u;
        p0_wb_last_card = 0u;
#ifndef MUTANT_1
        p0_wb_young_span = 0u;
#endif
        /* 2. Allocate object in fresh section and write it into external young object */
        p0_new_obj_val = 777u;
        /* Inline ___GC_WRITE_BARRIER check on external target */
        if (p0_wb_last_card == 0u && p0_wb_young_span == 0u) {
            /* Slow write barrier runs and marks local_young_escaped_ = 1 */
            p0_local_young_escaped = 1u;
            p0_wb_young_span = 2432u;
        }
        fence_release();
        p0_shared_slot = p0_new_obj_addr;
        p0_shared_published = 1u;

        /* 3. Now simulate a second fresh-section reset with NO escape, then local GC */
        if (nondet_int()) {
            /* Direct local GC attempt right after the write above */
            if (p0_local_young_escaped == 0u) {
                /* Local compaction moves objects inside current section! */
                p0_new_obj_moved = 1u;
                p0_new_obj_val = 0xDEADu;
#ifdef MUTANT_2
                /* Bug: sweep young_still_objs_ despite local_still_escaped_ == 1 */
                p0_old_still_freed = 1u;
#else
                if (p0_local_still_escaped == 0u) {
                    p0_old_still_freed = 1u;
                }
#endif
            }
        } else {
            /* Second fresh section with zero escapes: movable compaction runs,
             * must NOT free old_still because local_still_escaped_ == 1! */
            p0_local_still_escaped = 1u;
            p0_local_young_escaped = 0u;
            p0_wb_last_card = 0u;
            p0_wb_young_span = 0u;
            if (p0_local_young_escaped == 0u) {
#ifdef MUTANT_2
                p0_old_still_freed = 1u;
#else
                if (p0_local_still_escaped == 0u) {
                    p0_old_still_freed = 1u;
                }
#endif
            }
        }
        p0_local_gc_done = 1u;
    } else if (tid == 1u) {
        /* Concurrent peer reading old-msection still object and newly published slot */
        assert(p0_old_still_freed == 0u);
        if (p0_shared_published == 1u) {
            fence_acquire();
            if (p0_shared_slot == 100u) {
                assert(p0_new_obj_moved == 0u);
                assert(p0_new_obj_val == 777u);
            }
        }
    } else {
        /* Additional dynamic observer threads */
        assert(p0_old_still_freed == 0u);
        if (p0_shared_published == 1u) {
            fence_acquire();
            if (p0_shared_slot == 100u) {
                assert(p0_new_obj_val == 777u);
            }
        }
    }
}

/* ========================================================================= */
/* PROTOCOL 1: Wait-Free runq_nonempty_mask_ + Steal-Yield Publish           */
/* ========================================================================= */
#elif MODEL_PROTOCOL == 1

static volatile uint64_t p1_runq_mask = 0ULL;
static volatile unsigned int p1_payload_0 = 0u;
static volatile unsigned int p1_btq_0 = 0u;
static volatile unsigned int p1_cand_claimed = 0u;
static volatile unsigned int p1_run_count = 0u;
static volatile unsigned int p1_t0_done = 0u;
static volatile unsigned int p1_t1_done = 0u;

static void proto_worker(unsigned int tid, unsigned int n_workers) {
    (void)n_workers;
    if (tid == 0u) {
        /* Processor 0 inserts thread into its btq and marks bit 0 in runq_nonempty_mask_ */
        p1_payload_0 = 42u;
#ifdef MUTANT_3
        /* Bug: drop RELEASE before btq publish and mask update under PSO */
        p1_btq_0 = 1u;
        p1_runq_mask = p1_runq_mask | 1ULL;
#elif defined(MUTANT_4)
        /* Bug: non-atomic load-modify-store loses concurrent bit 1 update */
        fence_release();
        p1_btq_0 = 1u;
        {
            uint64_t tmp = p1_runq_mask;
            p1_runq_mask = tmp | 1ULL;
        }
#else
        fence_release();
        p1_btq_0 = 1u;
        atomic_fetch_or_u64_rel(&p1_runq_mask, 1ULL);
#endif
        p1_t0_done = 1u;
    } else if (tid == 1u) {
        /* Processor 1 independently marks its own bit 1 in runq_nonempty_mask_ */
#ifdef MUTANT_4
        {
            uint64_t tmp = p1_runq_mask;
            p1_runq_mask = tmp | 2ULL;
        }
#else
        atomic_fetch_or_u64_rel(&p1_runq_mask, 2ULL);
#endif
        p1_t1_done = 1u;
    } else if (tid == 2u) {
        /* Stealing yielder checks peer mask in O(1), claims cand via atomic trylock */
        uint64_t m = p1_runq_mask;
        if ((m & 1ULL) != 0ULL) {
            fence_acquire();
            if (p1_btq_0 == 1u) {
                if (atomic_cas_uint(&p1_cand_claimed, 0u, 1u) == 0u) {
                    assert(p1_payload_0 == 42u);
                    p1_run_count = p1_run_count + 1u;
                }
            }
        }
    } else {
        /* Dynamic peer observers verify bit persistence & zero duplicate execution */
        if (p1_t0_done == 1u && p1_t1_done == 1u) {
            fence_acquire();
            assert((p1_runq_mask & 3ULL) == 3ULL);
        }
        assert(p1_run_count <= 1u);
    }
}

/* ========================================================================= */
/* PROTOCOL 2: O(1) Empty-Mask P2C Placement + Single-Writer slot15 Dekker   */
/* ========================================================================= */
#elif MODEL_PROTOCOL == 2

static volatile uint64_t p2_runq_mask = 1ULL; /* proc 0 non-empty; peers empty */
static volatile unsigned int p2_slot15_p0 = 0u;
static volatile unsigned int p2_idle_count = 0u;
static volatile unsigned int p2_woke = 0u;
static volatile unsigned int p2_slept = 0u;
static volatile unsigned int p2_done0 = 0u;
static volatile unsigned int p2_done1 = 0u;

static void proto_worker(unsigned int tid, unsigned int n_workers) {
    if (tid == 0u) {
        /* Spawner picks empty peer via ~p2_runq_mask, sets peer bit, bumps single-writer slot15 */
        unsigned int target = (n_workers > 1u) ? 1u : 0u;
        atomic_fetch_or_u64_rel(&p2_runq_mask, (1ULL << target));
        p2_slot15_p0 = 1u;
#ifndef MUTANT_5
        fence_seq_cst();
#endif
        if (p2_idle_count > 0u) {
            p2_woke = 1u;
        }
        fence_release();
        p2_done0 = 1u;
    } else if (tid == 1u) {
        /* Idle processor announces idle_count = 1, SEQ_CST Dekker fence, rechecks slot15 */
        p2_idle_count = 1u;
        fence_seq_cst();
        if (p2_slot15_p0 == 0u) {
            p2_slept = 1u;
        } else {
            p2_woke = 1u;
        }
        fence_release();
        p2_done1 = 1u;
    } else {
        /* Dynamic observers verify Dekker no-lost-wakeup once both finish */
        if (p2_done0 == 1u && p2_done1 == 1u) {
            fence_acquire();
            assert(!(p2_slept == 1u && p2_woke == 0u));
        }
    }
}

/* ========================================================================= */
/* PROTOCOL 3: Value-Aware lf-queue Enqueue WB + Single-Vector 304w Publish  */
/* ========================================================================= */
#else

static volatile unsigned int p3_card_marked = 0u;
static volatile unsigned int p3_local_escaped = 0u;
static volatile unsigned int p3_payload = 0u;
static volatile unsigned int p3_slot = 0u; /* 0 = UNB2, 1 = young ptr, 2 = mature ptr */
static volatile unsigned int p3_tail = 0u;
static volatile unsigned int p3_consumed = 0u;

static void proto_worker(unsigned int tid, unsigned int n_workers) {
    (void)n_workers;
    if (tid == 0u) {
        /* Producer enqueues young object into mature single-vector segment */
        p3_payload = 999u;
        /* Value-aware WB: target=mature, val=young -> MUST mark card & set escaped */
        p3_local_escaped = 1u;
        p3_card_marked = 1u;
        fence_release();
        if (atomic_cas_uint(&p3_slot, 0u, 1u) == 0u) {
            p3_tail = 1u;
        }
    } else if (tid == 1u) {
        /* Consumer dequeues published slot */
        if (p3_slot == 1u) {
            fence_acquire();
            assert(p3_payload == 999u);
            assert(p3_card_marked == 1u);
            assert(p3_local_escaped == 1u);
            if (atomic_cas_uint(&p3_consumed, 0u, 1u) == 0u) {
                /* claimed once */
            }
        }
    } else {
        /* Dynamic observers verify single consumption and card integrity */
        if (p3_slot == 1u) {
            fence_acquire();
            assert(p3_card_marked == 1u);
        }
        assert(p3_consumed <= 1u);
    }
}

#endif

int main(void) {
    unsigned int n_workers = nondet_uint();
    __CPROVER_assume(n_workers >= 2u && n_workers <= MODEL_MAX_WORKERS);

    for (unsigned int tid = 0u; tid < n_workers; tid++) {
    __CPROVER_ASYNC_W:
        proto_worker(tid, n_workers);
    }

#if MODEL_PROTOCOL == 1
    if (p1_t0_done == 1u && p1_t1_done == 1u) {
        fence_acquire();
        assert((p1_runq_mask & 3ULL) == 3ULL);
    }
    assert(p1_run_count <= 1u);
#elif MODEL_PROTOCOL == 2
    if (p2_done0 == 1u && p2_done1 == 1u) {
        fence_acquire();
        assert(!(p2_slept == 1u && p2_woke == 0u));
    }
#endif
    return 0;
}
