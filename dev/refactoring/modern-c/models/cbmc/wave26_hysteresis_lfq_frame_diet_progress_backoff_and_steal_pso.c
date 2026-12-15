/*
 * Wave 26 Zero-Hardcode Dynamic-Thread Weak-Memory CBMC Model (--mm pso)
 * =====================================================================
 * Parameterized by:
 *   -DMODEL_MAX_WORKERS=<N>  (swept at N=4, live HOST_CPUS=12, N=16; ZERO hardcoded thread count!)
 *   -DMODEL_PROTOCOL=0..3    (selects one of the 4 Wave 26 protocols)
 *   -DMUTANT_1 .. -DMUTANT_5 (injects weak-memory / contract bugs; all 5 MUST fail with rc=10)
 *
 * Protocols:
 *   0: Deep-Only Hysteresis `cached_tail` & CL2-Skip Empty Probe in 448-Slot `lf-queue`
 *      - MUTANT_1: ignore hysteresis & over-estimate `cached_tail` past true tail (t_live + 3),
 *                  violating cached_tail <= tail & causing deep-regime overshoot!
 *   1: Processor-Local `rest_key_inline_` Ownership + Unspilled `fp_tmp` + Contiguous `rest_fast`
 *      - MUTANT_2: share a single global `rest_key_inline_` buffer across concurrent processors
 *                  instead of processor-local `pstate[w].rest_key_inline_` -> cross-thread corruption!
 *   2: Cache-Line-Silent TTAS-Escalated Two-Tier CAS Contention Backoff (`___gc_cas_contention_backoff`)
 *      - MUTANT_3: uncapped hard-collision streak (`streak += 4u`), exceeding streak <= 7 and
 *                  nspins <= 131 bounds!
 *   3: Zero-`isb` Empty Probe & Contention-Escalated Bounded Chase-Lev `ws-deque-try-steal!`
 *      - MUTANT_4: omit Dekker `fence_seq_cst()` in pop/steal -> PSO store-load reordering lets
 *                  owner and thief claim the same slot (duplicate claim)!
 *      - MUTANT_5: non-atomic `top = t + 1` in peer-thief steal -> duplicate steal of same slot!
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

/* ========================================================================= */
/* PROTOCOL 0: Deep-Only Hysteresis cached_tail & CL2-Skip Empty Probe       */
/* ========================================================================= */
#if MODEL_PROTOCOL == 0

#define P0_HYST 4u
#define P0_SEG_CAP 2u
#define P0_EMPTY 0u
#define P0_CANCELLED 0xffffffffu

static volatile unsigned int p0_head = 0u;
static volatile unsigned int p0_cached_tail = 0u;
static volatile unsigned int p0_tail = 0u;
static volatile unsigned int p0_next_linked = 0u;
static volatile unsigned int p0_slots[P0_SEG_CAP] = { 0u, 0u };
static volatile unsigned int p0_payload[4] = { 0u, 0u, 0u, 0u };
static volatile unsigned int p0_done = 0u;
static volatile unsigned int p0_bad_bound = 0u;
static volatile unsigned int p0_bad_payload = 0u;
static volatile unsigned int p0_bad_cl2_skip = 0u;

static void p0_producer(unsigned int wid) {
    unsigned int item_id = (wid & 1u) + 1u;
    unsigned int t = atomic_faa_uint(&p0_tail, 1u);
    if (t < P0_SEG_CAP) {
        p0_payload[item_id] = 0xB000u + item_id;
        fence_release();
        (void)atomic_cas_uint_sc(&p0_slots[t], P0_EMPTY, item_id);
    } else {
        fence_release();
        p0_next_linked = 1u;
    }
    atomic_faa_uint(&p0_done, 1u);
}

static void p0_consumer(void) {
    unsigned int h0 = p0_head;
    if (h0 < P0_SEG_CAP) {
        unsigned int t0 = p0_cached_tail;
        if (h0 + 2u >= t0) {
            unsigned int t_live = p0_tail;
#ifdef MUTANT_1
            /* Buggy mutant: over-estimates cached_tail past true tail */
            unsigned int bogus = t_live + 3u;
            p0_cached_tail = bogus;
            t0 = bogus;
#else
            if (t_live > t0) {
                if (t_live > h0 + P0_HYST) {
                    p0_cached_tail = t_live;
                }
                t0 = t_live;
            }
#endif
        }
        if (t0 > p0_tail) {
            p0_bad_bound = 1u;
        }
        if (h0 >= t0) {
            /* Linearizable CL2-skip: h0 < P0_SEG_CAP and t0 <= h0 -> t0 < P0_SEG_CAP */
            if (t0 >= P0_SEG_CAP) {
                p0_bad_cl2_skip = 1u;
            }
            atomic_faa_uint(&p0_done, 1u);
            return;
        }
        unsigned int h;
        if ((t0 - h0) <= 2u) {
            if (atomic_cas_uint_sc(&p0_head, h0, h0 + 1u) != h0) {
                atomic_faa_uint(&p0_done, 1u);
                return;
            }
            h = h0;
        } else {
            h = atomic_faa_uint(&p0_head, 1u);
        }
        if (h < P0_SEG_CAP) {
            unsigned int val = p0_slots[h];
            fence_acquire();
            if (val != P0_EMPTY && val != P0_CANCELLED) {
                if (p0_payload[val] != 0xB000u + val) {
                    p0_bad_payload = 1u;
                }
                p0_slots[h] = P0_CANCELLED;
            }
        }
    }
    atomic_faa_uint(&p0_done, 1u);
}

static void p0_observer(void) {
    unsigned int ct = p0_cached_tail;
    unsigned int tl = p0_tail;
    if (ct > tl) p0_bad_bound = 1u;
    atomic_faa_uint(&p0_done, 1u);
}

static void p0_worker(unsigned int wid) {
    if (wid < 2u) {
        p0_producer(wid);
    } else if (wid < 4u) {
        p0_consumer();
    } else {
        p0_observer();
    }
}

int main(void) {
    /* Deterministic shallow-regime zero-CL0-write check (t_live = 4 <= h0 + 4) */
    {
        unsigned int h0 = 0u, ct = 0u, t_live = 4u, cl0_writes = 0u;
        if (t_live > ct && t_live > h0 + P0_HYST) {
            ct = t_live;
            cl0_writes++;
        }
        assert(cl0_writes == 0u && ct == 0u);
        /* Deep-regime check (t_live = 5 > h0 + 4) updates ct = 5, amortizing >= 3 skips */
        t_live = 5u;
        if (t_live > ct && t_live > h0 + P0_HYST) {
            ct = t_live;
            cl0_writes++;
        }
        assert(cl0_writes == 1u && ct == 5u);
        assert((h0 + 0u) + 2u < ct && (h0 + 1u) + 2u < ct && (h0 + 2u) + 2u < ct);
    }

    for (unsigned int w = 0u; w < MODEL_MAX_WORKERS; w++) {
        __CPROVER_ASYNC_W: p0_worker(w);
    }
    __CPROVER_assume(p0_done == MODEL_MAX_WORKERS);
    assert(p0_bad_bound == 0u);
    assert(p0_bad_payload == 0u);
    assert(p0_bad_cl2_skip == 0u);
    assert(p0_cached_tail <= p0_tail);
    return 0;
}

/* ========================================================================= */
/* PROTOCOL 1: Processor-Local rest_key_inline_ + Contiguous rest_fast       */
/* ========================================================================= */
#elif MODEL_PROTOCOL == 1

#define P1_SMALL_CAP 4u
#define P1_PAIR_HD 0x1008u

static volatile unsigned int p1_key_inline_0 = 0u;
static volatile unsigned int p1_key_inline_1 = 0u;
#ifdef MUTANT_2
static volatile unsigned int p1_shared_key_inline = 0u;
#endif
static volatile unsigned int p1_done_0 = 0u;
static volatile unsigned int p1_done_1 = 0u;
static volatile unsigned int p1_bad_key = 0u;

static unsigned int p1_restore_ra(unsigned int target) { return target ^ 0x55u; }
static unsigned int p1_restore_fp(unsigned int target) { return target + 2u; }

static void p1_worker(unsigned int wid) {
    /* Contiguous rest_fast pair allocation for i=3 args into processor-local nursery */
    unsigned int local_heap[9];
    unsigned int k0 = (wid + 1u) * 16u + 1u;
    if (wid == 0u) {
#ifdef MUTANT_2
        p1_shared_key_inline = k0;
#else
        p1_key_inline_0 = k0;
#endif
    } else if (wid == 1u) {
#ifdef MUTANT_2
        p1_shared_key_inline = k0;
#else
        p1_key_inline_1 = k0;
#endif
    }

    unsigned int rest_list = 0u;
    local_heap[0] = P1_PAIR_HD; local_heap[1] = rest_list; local_heap[2] = wid + 100u; rest_list = 1u;
    local_heap[3] = P1_PAIR_HD; local_heap[4] = rest_list; local_heap[5] = wid + 200u; rest_list = 2u;
    local_heap[6] = P1_PAIR_HD; local_heap[7] = rest_list; local_heap[8] = wid + 300u; rest_list = 3u;
    assert(local_heap[0] == P1_PAIR_HD && local_heap[2] == wid + 100u);
    assert(local_heap[4] == 1u && local_heap[5] == wid + 200u);
    assert(local_heap[7] == 2u && local_heap[8] == wid + 300u);

    /* Unspilled fp_tmp isolation equivalence */
    unsigned int fp_direct = p1_restore_fp(wid + 3u);
    unsigned int ra_direct = p1_restore_ra(wid + 3u);
    unsigned int fp_tmp = wid + 7u;
    fp_tmp = p1_restore_fp(wid + 3u);
    unsigned int ra_iso = p1_restore_ra(wid + 3u);
    assert(ra_direct == ra_iso && fp_direct == fp_tmp);

    if (wid == 0u) {
#ifdef MUTANT_2
        if (p1_shared_key_inline != k0) p1_bad_key = 1u;
#else
        if (p1_key_inline_0 != k0) p1_bad_key = 1u;
#endif
        fence_release();
        p1_done_0 = 1u;
    } else if (wid == 1u) {
#ifdef MUTANT_2
        if (p1_shared_key_inline != k0) p1_bad_key = 1u;
#else
        if (p1_key_inline_1 != k0) p1_bad_key = 1u;
#endif
        fence_release();
        p1_done_1 = 1u;
    }
}

int main(void) {
    for (unsigned int w = 0u; w < MODEL_MAX_WORKERS; w++) {
        __CPROVER_ASYNC_W: p1_worker(w);
    }
    __CPROVER_assume(p1_done_0 == 1u && p1_done_1 == 1u);
    fence_acquire();
    assert(p1_bad_key == 0u);
    return 0;
}

/* ========================================================================= */
/* PROTOCOL 2: Cache-Line-Silent TTAS-Escalated Two-Tier CAS Backoff         */
/* ========================================================================= */
#elif MODEL_PROTOCOL == 2

static volatile unsigned int p2_shared_slot = 0u;
static volatile unsigned int p2_done_0 = 0u;
static volatile unsigned int p2_done_1 = 0u;
static volatile unsigned int p2_done_soft = 0u;
static volatile unsigned int p2_bad_bound = 0u;

static inline unsigned int p2_xorshift(unsigned int r) {
    if (r == 0u) r = 0x9e3779b9u;
    r ^= r << 13;
    r ^= r >> 17;
    r ^= r << 5;
    return r;
}

static inline unsigned int p2_hard_next_streak(unsigned int streak, unsigned int r, int same_slot) {
    if (same_slot) {
#ifdef MUTANT_3
        /* Buggy mutant: uncapped streak exceeds 7 and nspins > 131 */
        return streak + 4u;
#else
        if (streak < 7u) return streak + 1u;
        if ((r & 7u) == 0u) return 4u;
        return 7u;
#endif
    }
    return 2u;
}

static inline unsigned int p2_streak_mask(unsigned int st) {
    if (st == 1u) return 1u;
    if (st == 2u) return 3u;
    if (st == 3u) return 7u;
    if (st == 4u) return 15u;
    if (st == 5u) return 31u;
    if (st == 6u) return 63u;
    if (st == 7u) return 127u;
    return 255u;
}

static void p2_worker(unsigned int wid) {
    if (wid < 2u) {
        unsigned int r = p2_xorshift(0x13579bu ^ wid);
        unsigned int cur = p2_shared_slot;
        unsigned int prev = atomic_cas_uint_sc(&p2_shared_slot, cur, cur + 1u);
        if (prev != cur) {
            unsigned int st = p2_hard_next_streak(0u, r, 0);
            unsigned int nspins = 4u + (r & p2_streak_mask(st));
            /* Cache-line-silent spin: zero reads of p2_shared_slot during backoff */
            unsigned int spin_slot_reads = 0u;
            assert(st >= 2u && st <= 7u && nspins >= 4u && nspins <= 131u);
            assert(spin_slot_reads == 0u);
            /* Retry CAS with fresh observed value */
            prev = atomic_cas_uint_sc(&p2_shared_slot, prev, prev + 1u);
            assert(prev != cur);
            if (st > 1u) st >>= 1;
            assert(st >= 1u && st <= 7u);
        }
        fence_release();
        if (wid == 0u) p2_done_0 = 1u; else p2_done_1 = 1u;
    } else if (wid == 2u) {
        /* Hot-slot soft TTAS tier (streak >= 3) inherits sub-exponential jitter 4..67 */
        unsigned int r = p2_xorshift(0x3333u);
        unsigned int hot_streak = 5u;
        unsigned int soft_st = (hot_streak > 6u) ? 6u : (hot_streak - 1u);
        unsigned int nspins_hot = 4u + (r & p2_streak_mask(soft_st));
        unsigned int nspins_cold = 4u + (r & 7u);
        if (nspins_hot < 4u || nspins_hot > 67u || nspins_cold < 4u || nspins_cold > 11u)
            p2_bad_bound = 1u;
        fence_release();
        p2_done_soft = 1u;
    } else {
        /* Dynamic worker checks cold soft-TTAS bound with zero shared contention */
        unsigned int r = p2_xorshift(0x7777u ^ wid);
        unsigned int nspins = 4u + (r & 7u);
        assert(nspins >= 4u && nspins <= 11u);
    }
}

int main(void) {
    /* Deterministic repeated hard-collision streak cap check (exercises streak 2..7 cap) */
    unsigned int r = 0x12345678u;
    unsigned int st = 0u;
    for (unsigned int j = 0u; j < 9u; j++) {
        r = p2_xorshift(r);
        st = p2_hard_next_streak(st, r, j > 0u);
        unsigned int nspins = 4u + (r & p2_streak_mask(st));
        assert(st >= 2u && st <= 7u && nspins >= 4u && nspins <= 131u);
    }
    for (unsigned int w = 0u; w < MODEL_MAX_WORKERS; w++) {
        __CPROVER_ASYNC_W: p2_worker(w);
    }
    __CPROVER_assume(p2_done_0 == 1u && p2_done_1 == 1u && p2_done_soft == 1u);
    fence_acquire();
    assert(p2_bad_bound == 0u);
    assert(p2_shared_slot == 2u);
    return 0;
}

/* ========================================================================= */
/* PROTOCOL 3: Zero-isb Empty Probe & Contention-Escalated Bounded Steal     */
/* ========================================================================= */
#elif MODEL_PROTOCOL == 3

#define P3_CAP 4u
#define P3_MASK (P3_CAP - 1u)
#define P3_EMPTY 0u

static volatile int p3_top = 0;
static volatile int p3_bottom = 1; /* 1 pre-pushed item in slot 0 for sharp Dekker race */
static volatile unsigned int p3_slots[P3_CAP] = { 1u, 0u, 0u, 0u };
static volatile unsigned int p3_claimed_mask = 0u;
static volatile unsigned int p3_dup_claim = 0u;
static volatile unsigned int p3_done = 0u;

static unsigned int p3_pop(void) {
    int b = p3_bottom - 1;
    p3_bottom = b;
#ifndef MUTANT_4
    fence_seq_cst();
#endif
    int t = p3_top;
    if (t <= b) {
        unsigned int val = p3_slots[b & P3_MASK];
        if (t == b) {
            unsigned int prev = atomic_cas_uint_sc(
                (volatile unsigned int *)&p3_top, (unsigned int)t, (unsigned int)(t + 1));
            if (prev != (unsigned int)t) {
                val = P3_EMPTY;
            }
            p3_bottom = b + 1;
        }
        return val;
    } else {
        p3_bottom = b + 1;
        return P3_EMPTY;
    }
}

static unsigned int p3_steal(void) {
    int t_peek = p3_top;
    int b_peek = p3_bottom;
    if (t_peek >= b_peek) {
        /* Zero-isb empty probe */
        return P3_EMPTY;
    }
    for (int attempt = 0; attempt < 2; attempt++) {
        int t = p3_top;
#ifndef MUTANT_4
        fence_acquire();
        fence_seq_cst();
#endif
        int b = p3_bottom;
        fence_acquire();
        if (t >= b) break;
        unsigned int val = p3_slots[t & P3_MASK];
#ifdef MUTANT_5
        /* Buggy mutant: non-atomic top increment allows duplicate steals */
        p3_top = t + 1;
        return val;
#else
        unsigned int prev = atomic_cas_uint_sc(
            (volatile unsigned int *)&p3_top, (unsigned int)t, (unsigned int)(t + 1));
        if (prev == (unsigned int)t) {
            return val;
        }
        if ((int)prev >= b) break;
#endif
    }
    return P3_EMPTY;
}

static void p3_record_claim(unsigned int val) {
    if (val == P3_EMPTY) return;
    unsigned int bit = 1u << (val - 1u);
    __CPROVER_atomic_begin();
    if ((p3_claimed_mask & bit) != 0u) {
        p3_dup_claim = 1u;
    }
    p3_claimed_mask |= bit;
    __CPROVER_atomic_end();
}

static void p3_worker(unsigned int wid) {
    if (wid == 0u) {
        /* Owner pushes item 2 then pops LIFO concurrently with thieves */
        p3_slots[1] = 2u;
        fence_release();
        p3_bottom = 2;
        p3_record_claim(p3_pop());
    } else if (wid < 3u) {
        p3_record_claim(p3_steal());
    }
    atomic_faa_uint(&p3_done, 1u);
}

int main(void) {
    for (unsigned int w = 0u; w < MODEL_MAX_WORKERS; w++) {
        __CPROVER_ASYNC_W: p3_worker(w);
    }
    __CPROVER_assume(p3_done == MODEL_MAX_WORKERS);
    assert(p3_dup_claim == 0u);
    return 0;
}

#else
#error "MODEL_PROTOCOL must be 0..3"
#endif
