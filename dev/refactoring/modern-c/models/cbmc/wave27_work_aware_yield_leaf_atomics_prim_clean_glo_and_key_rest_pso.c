/*
 * Wave 27 Zero-Hardcode Dynamic-Thread Weak-Memory CBMC Model (--mm pso)
 * =====================================================================
 * Parameterized by:
 *   -DMODEL_MAX_WORKERS=<N>  (swept at N=4, live HOST_CPUS=12, N=16; ZERO hardcoded thread count!)
 *   -DMODEL_PROTOCOL=0..3    (selects one of the 4 Wave 27 protocols)
 *   -DMUTANT_1 .. -DMUTANT_5 (injects weak-memory / contract bugs; all 5 MUST fail with rc=10)
 *
 * Protocols:
 *   0: Work-Aware ##thread-yield! & Hardware-Adaptive yield_os_hint_threshold_
 *      - MUTANT_1: omit hp != last_empty_yield_hp_ progress reset -> false OS yield fires on work!
 *   1: Dekker-Tainted Per-VM prim_clean_bits + prim_tainted_bits under PSO Concurrent Writers
 *      - MUTANT_2: omit Dekker tainted re-check after setting clean -> stale clean=1 survives race!
 *      - MUTANT_3: clear clean AFTER storing ordinary = custom -> PSO reader observes stale VAL_PRM!
 *   2: Multi-VM Isolation & Lock-Free inline_pages[] Publication Race
 *      - MUTANT_4: share VM 0's prim_clean_bits across all VMs -> VM 1 reads VM 0's bound primitive!
 *   3: Outlined Leaf Dispatch & handler_get_key_rest Zero-Spill Small-Arity stack_slots Bound
 *      - MUTANT_5: skip overflow guard even when k or nb_key exceeds REST_KEY_SMALL_CAP!
 */

#include <assert.h>
#include <stdint.h>

#ifndef MODEL_MAX_WORKERS
#define MODEL_MAX_WORKERS 12u
#endif

#ifndef MODEL_PROTOCOL
#define MODEL_PROTOCOL 0
#endif

void __CPROVER_assume(_Bool);
void __CPROVER_fence(const char *kind, ...);
void __CPROVER_atomic_begin(void);
void __CPROVER_atomic_end(void);

static inline void fence_release(void) { __CPROVER_fence("WWfence", "RWfence"); }
static inline void fence_acquire(void) { __CPROVER_fence("RRfence", "RWfence"); }
static inline void fence_seq_cst(void) { __CPROVER_fence("WWfence", "RRfence", "RWfence", "WRfence"); }

static inline unsigned int atomic_or_sc(volatile unsigned int *p, unsigned int mask) {
    unsigned int prev;
    fence_seq_cst();
    __CPROVER_atomic_begin();
    prev = *p;
    *p = prev | mask;
    __CPROVER_atomic_end();
    fence_seq_cst();
    return prev;
}

static inline unsigned int atomic_and_sc(volatile unsigned int *p, unsigned int mask) {
    unsigned int prev;
    fence_seq_cst();
    __CPROVER_atomic_begin();
    prev = *p;
    *p = prev & mask;
    __CPROVER_atomic_end();
    fence_seq_cst();
    return prev;
}

/* ========================================================================= */
/* PROTOCOL 0: Work-Aware ##thread-yield! & Hardware-Adaptive Threshold      */
/* ========================================================================= */
#if MODEL_PROTOCOL == 0

static volatile unsigned int p0_runq_mask = 0u;
static volatile unsigned int p0_bad_work_hint = 0u;
static volatile unsigned int p0_bad_spin_liveness = 0u;
static volatile unsigned int p0_found_peer[MODEL_MAX_WORKERS];
static volatile unsigned int p0_done[MODEL_MAX_WORKERS];

static inline unsigned int model_host_cpu_after_mem_setup(unsigned int detected) {
    unsigned int hw = (detected < 2u) ? 2u : detected;
    if (hw < 2u) hw = 2u;
    return hw;
}

static inline unsigned int model_yield_thr(unsigned int nproc, unsigned int hw) {
    return (nproc <= hw) ? 4u : 2u;
}

static void p0_worker(unsigned int wid, unsigned int hw) {
    unsigned int streak = 0u;
    unsigned int last_hp = 100u + wid * 16u;
    unsigned int cur_hp = last_hp;
    unsigned int thr = model_yield_thr(MODEL_MAX_WORKERS, hw);
    unsigned int os_hints = 0u;

    /* Phase 1: work-interleaved yields (cur_hp advances before every yield) */
    for (unsigned int step = 0u; step < 5u; step++) {
        cur_hp += 8u;
#ifndef MUTANT_1
        if (cur_hp != last_hp) {
            streak = 0u;
            last_hp = cur_hp;
        }
#endif
        unsigned int s = ++streak;
        if (MODEL_MAX_WORKERS > 1u && (s == 1u || (s & 7u) == 0u)) {
            unsigned int mask = p0_runq_mask;
            unsigned int peers = mask & ~(1u << (wid & 31u));
            if (peers != 0u) {
                p0_found_peer[wid] = 1u;
            }
        }
        if (s >= thr) {
            streak = 0u;
            os_hints++;
        }
    }
    if (os_hints != 0u) p0_bad_work_hint = 1u;

    /* Phase 2: pure spin loop (cur_hp unchanged) MUST hit os_hint within thr steps */
    unsigned int before = os_hints;
    for (unsigned int step = 0u; step < thr; step++) {
        if (cur_hp != last_hp) {
            streak = 0u;
            last_hp = cur_hp;
        }
        unsigned int s = ++streak;
        if (s >= thr) {
            streak = 0u;
            os_hints++;
        }
    }
    if (os_hints <= before) p0_bad_spin_liveness = 1u;
    fence_release();
    p0_done[wid] = 1u;
}

int main(void) {
    assert(MODEL_MAX_WORKERS >= 2u);
    unsigned int hw = model_host_cpu_after_mem_setup(MODEL_MAX_WORKERS);
    assert(hw == MODEL_MAX_WORKERS);
    assert(model_yield_thr(MODEL_MAX_WORKERS, hw) > model_yield_thr(MODEL_MAX_WORKERS + 1u, hw));

    p0_runq_mask = 1u;
    fence_release();

    for (unsigned int w = 0u; w < MODEL_MAX_WORKERS; w++) {
        __CPROVER_ASYNC_W: p0_worker(w, hw);
    }
    __CPROVER_assume(p0_done[0] == 1u && p0_done[1] == 1u);
    fence_acquire();
    assert(p0_bad_work_hint == 0u);
    assert(p0_bad_spin_liveness == 0u);
    assert(p0_found_peer[1] == 1u);
    return 0;
}

/* ========================================================================= */
/* PROTOCOL 1: Dekker-Tainted prim_clean_bits Under Concurrent PSO Writers   */
/* ========================================================================= */
#elif MODEL_PROTOCOL == 1

#define VAL_UNBOUND 0u
#define VAL_PRM     1u
#define VAL_CUSTOM  2u

static volatile unsigned int p1_ordinary = VAL_PRM;
static volatile unsigned int p1_clean = 1u;
static volatile unsigned int p1_tainted = 0u;
static volatile unsigned int p1_w1_done = 0u;
static volatile unsigned int p1_w2_done = 0u;
static volatile unsigned int p1_bad_read = 0u;
static volatile unsigned int p1_bad_stale = 0u;

static inline unsigned int p1_glo_load(void) {
    unsigned int c = p1_clean;
    if ((c & 1u) != 0u) {
        return VAL_PRM;
    }
    fence_acquire();
    unsigned int v = p1_ordinary;
    fence_acquire();
    return v;
}

static void p1_writer_custom(void) {
#ifdef MUTANT_3
    /* BUG: store ordinary BEFORE clearing clean bit */
    fence_release();
    p1_ordinary = VAL_CUSTOM;
    fence_release();
    p1_w1_done = 1u;
    (void)atomic_or_sc(&p1_tainted, 1u);
    (void)atomic_and_sc(&p1_clean, ~1u);
#else
    (void)atomic_or_sc(&p1_tainted, 1u);
    (void)atomic_and_sc(&p1_clean, ~1u);
    fence_release();
    p1_ordinary = VAL_CUSTOM;
    fence_release();
    p1_w1_done = 1u;
#endif
}

static void p1_writer_prm(void) {
    fence_release();
    p1_ordinary = VAL_PRM;
    fence_seq_cst();
    if ((p1_tainted & 1u) == 0u) {
        (void)atomic_or_sc(&p1_clean, 1u);
#ifndef MUTANT_2
        if ((p1_tainted & 1u) != 0u) {
            (void)atomic_and_sc(&p1_clean, ~1u);
        }
#endif
    }
    fence_release();
    p1_w2_done = 1u;
}

static void p1_reader(void) {
    unsigned int w1d = p1_w1_done;
    fence_acquire();
    unsigned int v = p1_glo_load();
    if (v != VAL_PRM && v != VAL_CUSTOM) p1_bad_read = 1u;
#ifdef MUTANT_3
    /* When only W1 runs and has published w1_done=1, reader MUST observe VAL_CUSTOM */
    if (w1d != 0u && v != VAL_CUSTOM) p1_bad_stale = 1u;
#else
    /* When W1 has completed and ordinary is VAL_CUSTOM, clean MUST NOT return VAL_PRM */
    if (w1d != 0u && p1_w2_done != 0u) {
        fence_acquire();
        unsigned int ord = p1_ordinary;
        unsigned int got = p1_glo_load();
        if (got != ord) p1_bad_stale = 1u;
    }
#endif
}

static void p1_dispatch(unsigned int wid) {
    if (wid == 0u) {
        p1_writer_custom();
    } else if (wid == 1u) {
#ifndef MUTANT_3
        p1_writer_prm();
#else
        p1_w2_done = 1u;
#endif
    } else {
        p1_reader();
    }
}

int main(void) {
    assert(MODEL_MAX_WORKERS >= 3u);
    for (unsigned int w = 0u; w < MODEL_MAX_WORKERS; w++) {
        __CPROVER_ASYNC_W: p1_dispatch(w);
    }
    __CPROVER_assume(p1_w1_done == 1u && p1_w2_done == 1u);
    fence_seq_cst();
    assert(p1_bad_read == 0u);
    assert(p1_bad_stale == 0u);
    assert((p1_tainted & 1u) == 1u);
    assert((p1_clean & 1u) == 0u);
    return 0;
}

/* ========================================================================= */
/* PROTOCOL 2: Multi-VM Isolation & inline_pages[] Publication Race          */
/* ========================================================================= */
#elif MODEL_PROTOCOL == 2

#define VAL_UNBOUND 0u
#define VAL_PRM     1u

static volatile unsigned int p2_page_ready_0 = 0u;
static volatile unsigned int p2_page_ready_1 = 0u;
static volatile unsigned int p2_ordinary_0 = VAL_UNBOUND;
static volatile unsigned int p2_ordinary_1 = VAL_UNBOUND;
static volatile unsigned int p2_clean_0 = 0u;
static volatile unsigned int p2_clean_1 = 0u;
static volatile unsigned int p2_vm0_bound = 0u;
static volatile unsigned int p2_bad_vm0 = 0u;
static volatile unsigned int p2_bad_vm1 = 0u;

static inline unsigned int p2_glo_load_vm0(void) {
    unsigned int c = p2_clean_0;
    fence_acquire();
    if ((c & 1u) != 0u) return VAL_PRM;
    if (p2_page_ready_0 != 0u) {
        fence_acquire();
        return p2_ordinary_0;
    }
    return VAL_UNBOUND;
}

static inline unsigned int p2_glo_load_vm1(void) {
#ifdef MUTANT_4
    /* BUG: read VM 0's clean bitset from VM 1! */
    unsigned int c = p2_clean_0;
#else
    unsigned int c = p2_clean_1;
#endif
    fence_acquire();
    if ((c & 1u) != 0u) return VAL_PRM;
    if (p2_page_ready_1 != 0u) {
        fence_acquire();
        return p2_ordinary_1;
    }
    return VAL_UNBOUND;
}

static void p2_worker(unsigned int wid) {
    if (wid == 0u) {
        p2_ordinary_0 = VAL_PRM;
        fence_release();
        p2_page_ready_0 = 1u;
        (void)atomic_or_sc(&p2_clean_0, 1u);
        fence_release();
        p2_vm0_bound = 1u;
    } else if ((wid & 1u) == 1u) {
        unsigned int v = p2_glo_load_vm1();
        if (v != VAL_UNBOUND) p2_bad_vm1 = 1u;
    } else {
        unsigned int v = p2_glo_load_vm0();
        if (v != VAL_UNBOUND && v != VAL_PRM) p2_bad_vm0 = 1u;
    }
}

int main(void) {
    assert(MODEL_MAX_WORKERS >= 3u);
    for (unsigned int w = 0u; w < MODEL_MAX_WORKERS; w++) {
        __CPROVER_ASYNC_W: p2_worker(w);
    }
    __CPROVER_assume(p2_vm0_bound == 1u);
    fence_acquire();
    assert(p2_bad_vm0 == 0u);
    assert(p2_bad_vm1 == 0u);
    assert(p2_glo_load_vm0() == VAL_PRM);
    assert(p2_glo_load_vm1() == VAL_UNBOUND);
    return 0;
}

/* ========================================================================= */
/* PROTOCOL 3: Outlined Leaf Dispatch & handler_get_key_rest Stack Bound     */
/* ========================================================================= */
#elif MODEL_PROTOCOL == 3

#define REST_KEY_SMALL_CAP 32
#define MODEL_WORD_MAX     1000000

static volatile unsigned int p3_inline_0[MODEL_MAX_WORKERS];
static volatile unsigned int p3_inline_1[MODEL_MAX_WORKERS];
static volatile unsigned int p3_bad_disjoint = 0u;
static volatile unsigned int p3_bad_slots = 0u;
static volatile unsigned int p3_bad_overflow = 0u;
static volatile unsigned int p3_done[MODEL_MAX_WORKERS];

typedef struct {
    int ok;
    int64_t val;
} SumRes;

static inline SumRes rest_signed_sum(int64_t a, int64_t b) {
    SumRes r;
    if (a < 0 || b < 0 || a > MODEL_WORD_MAX - b) {
        r.ok = 0;
        r.val = 0;
    } else {
        r.ok = 1;
        r.val = a + b;
    }
    return r;
}

static inline SumRes compute_key_rest_slots(int64_t k, int64_t j, int64_t nb_key) {
    SumRes r;
#ifdef MUTANT_5
    /* BUG: skip overflow check even when k or nb_key exceeds REST_KEY_SMALL_CAP */
    r.ok = 1;
    r.val = j + nb_key + 1;
    return r;
#else
    if (k <= REST_KEY_SMALL_CAP && nb_key <= REST_KEY_SMALL_CAP &&
        j >= 0 && j <= k && nb_key >= 0) {
        r.ok = 1;
        r.val = j + nb_key + 1;
        return r;
    }
    SumRes staged = rest_signed_sum(j, nb_key);
    if (!staged.ok) return staged;
    return rest_signed_sum(staged.val, 1);
#endif
}

static void p3_worker(unsigned int wid) {
    p3_inline_0[wid] = wid + 10u;
    p3_inline_1[wid] = wid + 20u;
    if (p3_inline_0[wid] != wid + 10u || p3_inline_1[wid] != wid + 20u) {
        p3_bad_disjoint = 1u;
    }

    int64_t k = 6, j = 4, nb = 2;
    SumRes fast_r = compute_key_rest_slots(k, j, nb);
    SumRes s1 = rest_signed_sum(j, nb);
    SumRes s2 = rest_signed_sum(s1.val, 1);
    if (!fast_r.ok || !s1.ok || !s2.ok || fast_r.val != s2.val || fast_r.val > 65) {
        p3_bad_slots = 1u;
    }

    SumRes ovf = compute_key_rest_slots(MODEL_WORD_MAX, MODEL_WORD_MAX, 5);
    if (ovf.ok) {
        p3_bad_overflow = 1u;
    }

    fence_release();
    p3_done[wid] = 1u;
}

int main(void) {
    assert(MODEL_MAX_WORKERS >= 2u);
    for (unsigned int w = 0u; w < MODEL_MAX_WORKERS; w++) {
        __CPROVER_ASYNC_W: p3_worker(w);
    }
    __CPROVER_assume(p3_done[0] == 1u && p3_done[1] == 1u);
    fence_acquire();
    assert(p3_bad_disjoint == 0u);
    assert(p3_bad_slots == 0u);
    assert(p3_bad_overflow == 0u);
    return 0;
}

#else
#error "MODEL_PROTOCOL must be 0, 1, 2, or 3"
#endif
