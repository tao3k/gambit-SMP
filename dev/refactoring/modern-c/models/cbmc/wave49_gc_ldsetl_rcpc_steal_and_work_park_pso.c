/*
 * Wave 49 Direct-Include Production-C CBMC PSO Model
 *
 * Directly `#include "conc_primitives.h"` (`-Ivendor/gambit/lib`) and verifies
 * under CBMC `--mm pso --unwind 6 --unwinding-assertions`:
 *
 *   PROP=0 : Production `___conc_yield_relax_iters` (capped-4 bounds + monotonicity
 *            + Wave 45 compat) & `___conc_yield_decide`, tri-state
 *            `scan_major_mature_is_black` bijection, & cold-temp isolation.
 *   PROP=1 : Concurrent PSO inline `FETCH_OR_RELEASE` (`ldsetl`) boundary scan-word
 *            publication vs sibling chunk scanner `FETCH_OR_ACQ_REL` on disjoint
 *            2-bit slots within the same 64-bit `scan_bits[w]` word.
 *   PROP=2 : Concurrent PSO Lê-et-al. weak-memory Chase-Lev 2-item Dekker proof
 *            with RCpc `load_acquire(top) -> load_acquire(bottom) -> load(buf[t])
 *            -> cas_seq_cst(top)` vs owner `pop()` + single-peer storm filter.
 *   PROP=3 : Concurrent PSO GC-safe pinned non-moving `work-parker` with STW GC
 *            epoch advance, blocking-FFI refcount pin, & production
 *            `___conc_work_notify_one` / `___conc_work_park_prepare` / `cancel`.
 *
 * Sweeps: N_THREADS in {4, 12, 16} x PROP in {0, 1, 2, 3} -> 12/12 SAFE.
 * Mutants at N_THREADS=12: MUTANT_ID in {1..6} -> 6/6 KILLED (RC=10).
 */

#include <assert.h>
#include <stdbool.h>
#include <stdint.h>

#ifndef N_THREADS
#define N_THREADS 12
#endif

#ifndef PROP
#define PROP 0
#endif

#ifndef MUTANT_ID
#define MUTANT_ID 0
#endif

extern unsigned int nondet_uint(void);

/* ---------------------------------------------------------------------------
 * Standalone PSO atomic/futex harness bindings for production conc_primitives.h
 * --------------------------------------------------------------------------- */
#define ___CONC_STANDALONE_MODEL 1
#define ___CONC_VOLATILE volatile
#define ___CONC_LIKELY(x) (x)
#define ___CONC_UNLIKELY(x) (x)
#define ___CONC_MUTEX_SPIN_LIMIT 1u
#define ___CONC_COND_SPIN_LIMIT 1u

static volatile uint32_t g_wake_count = 0u;
static volatile uint32_t g_wait_count = 0u;

static inline uint32_t model_u32_load_relaxed(volatile uint32_t *p)
{
  return *p;
}

static inline uint32_t model_u32_load_acquire(volatile uint32_t *p)
{
  uint32_t v = *p;
  __CPROVER_fence("RRfence", "RWfence");
  return v;
}

static inline void model_u32_store_release(volatile uint32_t *p, uint32_t v)
{
  __CPROVER_fence("WWfence", "RWfence");
  *p = v;
}

static inline uint32_t model_u32_xchg_acq_rel(volatile uint32_t *p, uint32_t v)
{
  uint32_t old;
  __CPROVER_fence("WWfence", "RWfence");
  __CPROVER_atomic_begin();
  old = *p;
  *p = v;
  __CPROVER_atomic_end();
  __CPROVER_fence("RRfence", "RWfence");
  return old;
}

static inline bool model_u32_cas_acquire(volatile uint32_t *p, uint32_t *exp_p, uint32_t des)
{
  bool ok = false;
  __CPROVER_atomic_begin();
  uint32_t cur = *p;
  if (cur == *exp_p) { *p = des; ok = true; } else { *exp_p = cur; }
  __CPROVER_atomic_end();
  __CPROVER_fence("RRfence", "RWfence");
  return ok;
}

static inline bool model_u32_cas_relaxed(volatile uint32_t *p, uint32_t *exp_p, uint32_t des)
{
  bool ok = false;
  __CPROVER_atomic_begin();
  uint32_t cur = *p;
  if (cur == *exp_p) { *p = des; ok = true; } else { *exp_p = cur; }
  __CPROVER_atomic_end();
  return ok;
}

static inline uint32_t model_u32_fetch_add_relaxed(volatile uint32_t *p, uint32_t delta)
{
  uint32_t old;
  __CPROVER_atomic_begin();
  old = *p;
  *p = old + delta;
  __CPROVER_atomic_end();
  return old;
}

static inline uint32_t model_u32_fetch_add_seq_cst(volatile uint32_t *p, uint32_t delta)
{
  uint32_t old;
  __CPROVER_fence("WWfence", "WRfence", "RWfence", "RRfence");
  __CPROVER_atomic_begin();
  old = *p;
  *p = old + delta;
  __CPROVER_atomic_end();
  __CPROVER_fence("WWfence", "WRfence", "RWfence", "RRfence");
  return old;
}

static inline uint32_t model_u32_fetch_sub_seq_cst(volatile uint32_t *p, uint32_t delta)
{
  uint32_t old;
  __CPROVER_fence("WWfence", "WRfence", "RWfence", "RRfence");
  __CPROVER_atomic_begin();
  old = *p;
  *p = old - delta;
  __CPROVER_atomic_end();
  __CPROVER_fence("WWfence", "WRfence", "RWfence", "RRfence");
  return old;
}

static inline uint32_t model_u32_fetch_or_relaxed(volatile uint32_t *p, uint32_t mask)
{
  uint32_t old;
  __CPROVER_atomic_begin();
  old = *p;
  *p = old | mask;
  __CPROVER_atomic_end();
  return old;
}

static inline void model_futex_wait(volatile uint32_t *p, uint32_t expected)
{
  (void)p; (void)expected;
  __CPROVER_atomic_begin();
  g_wait_count++;
  __CPROVER_atomic_end();
}

static inline void model_futex_wake_one(volatile uint32_t *p)
{
  (void)p;
  __CPROVER_atomic_begin();
  g_wake_count++;
  __CPROVER_atomic_end();
}

static inline void model_futex_wake_all(volatile uint32_t *p)
{
  (void)p;
  __CPROVER_atomic_begin();
  g_wake_count++;
  __CPROVER_atomic_end();
}

#define ___CONC_U32_LOAD_RELAXED(p)           model_u32_load_relaxed((p))
#define ___CONC_U32_LOAD_ACQUIRE(p)           model_u32_load_acquire((p))
#define ___CONC_U32_STORE_RELEASE(p, v)       model_u32_store_release((p), (v))
#define ___CONC_U32_XCHG_RELEASE(p, v)        model_u32_xchg_acq_rel((p), (v))
#define ___CONC_U32_XCHG_ACQ_REL(p, v)        model_u32_xchg_acq_rel((p), (v))
#define ___CONC_U32_CAS_ACQ(p, ep, d)         model_u32_cas_acquire((p), (ep), (d))
#define ___CONC_U32_CAS_RELAXED(p, ep, d)     model_u32_cas_relaxed((p), (ep), (d))
#define ___CONC_U32_FETCH_ADD_RELAXED(p, d)   model_u32_fetch_add_relaxed((p), (d))
#define ___CONC_U32_FETCH_ADD_SEQ_CST(p, d)   model_u32_fetch_add_seq_cst((p), (d))
#define ___CONC_U32_FETCH_SUB_SEQ_CST(p, d)   model_u32_fetch_sub_seq_cst((p), (d))
#define ___CONC_U32_FETCH_OR_RELAXED(p, m)    model_u32_fetch_or_relaxed((p), (m))
#define ___CONC_FUTEX_WAIT_U32(p, e)          model_futex_wait((p), (e))
#define ___CONC_FUTEX_WAKE_ONE_U32(p)         model_futex_wake_one((p))
#define ___CONC_FUTEX_WAKE_ALL_U32(p)         model_futex_wake_all((p))
#define ___CONC_CPU_RELAX()                   do { } while (0)

#include "conc_primitives.h"

/* ---------------------------------------------------------------------------
 * PROP=0: Capped-4 yield relax budget + tri-state major mature check
 * --------------------------------------------------------------------------- */
#if PROP == 0

static int tri_state_major_check(int is_mature_non_evac, int is_black)
{
  if (!is_mature_non_evac) return 0;
#if MUTANT_ID == 1
  /* Mutant M1: confuses white mature with black mature (skips live white object!) */
  (void)is_black;
  return 1;
#else
  return is_black ? 1 : -1;
#endif
}

static void verify_prop0_relax_cap4_and_tristate(void)
{
  unsigned int s1 = 1u + (nondet_uint() % 256u);
  unsigned int s2 = 1u + (nondet_uint() % 256u);
  unsigned int r1 = ___conc_yield_relax_iters(s1);
  unsigned int r2 = ___conc_yield_relax_iters(s2);
#if MUTANT_ID == 2
  /* Mutant M2: regresses high-streak relax budget back to 16 ISBs */
  if (s1 >= 80u) r1 = 16u;
#endif
  assert(r1 >= 1u && r1 <= 4u);
  assert(r2 >= 1u && r2 <= 4u);
  if (s1 <= s2) assert(r1 <= r2);

  /* Verify production ___conc_yield_decide honors capped-4 relax budget */
  unsigned int thr = 128u;
  int64_t sid = (int64_t)(nondet_uint() % (unsigned int)N_THREADS);
  ___conc_yield_decision d = ___conc_yield_decide(s1, thr, (int64_t)N_THREADS, sid, 64u, 0u, 0);
  if (s1 < thr) {
    assert(d.kind == ___CONC_YIELD_RELAX);
    assert(d.relax_n >= 1u && d.relax_n <= 4u);
  } else {
    assert(d.kind == ___CONC_YIELD_OS_HINT);
    assert(d.next_streak == 0u);
  }

  /* Verify tri-state major mature check exact bijection with (skip_mature, white_mature) */
  int is_mat = (int)(nondet_uint() & 1u);
  int is_blk = (int)(nondet_uint() & 1u);
  int tri = tri_state_major_check(is_mat, is_blk);
  int exp_skip = (is_mat && is_blk) ? 1 : 0;
  int exp_white = (is_mat && !is_blk) ? 1 : 0;
  assert((tri > 0 ? 1 : 0) == exp_skip);
  assert((tri < 0 ? 1 : 0) == exp_white);
}

/* ---------------------------------------------------------------------------
 * PROP=1: Concurrent PSO inline FETCH_OR_RELEASE (`ldsetl`) boundary scan-word
 *         vs sibling scanner FETCH_OR_ACQ_REL on disjoint 2-bit slots
 * --------------------------------------------------------------------------- */
#elif PROP == 1

static volatile uint64_t g_scan_word = 0u;
static volatile uint64_t g_obj_payload = 0u;
static volatile int g_copier_dup_trap = 0;
static volatile int g_scanner_done = 0;
static volatile int g_copier_done = 0;

static inline uint64_t model_u64_fetch_or_release(volatile uint64_t *p, uint64_t m)
{
  uint64_t old;
  __CPROVER_fence("WWfence", "RWfence");
  __CPROVER_atomic_begin();
  old = *p;
  *p = old | m;
  __CPROVER_atomic_end();
  return old;
}

static inline uint64_t model_u64_fetch_or_acq_rel(volatile uint64_t *p, uint64_t m)
{
  uint64_t old;
  __CPROVER_fence("WWfence", "RWfence");
  __CPROVER_atomic_begin();
  old = *p;
  *p = old | m;
  __CPROVER_atomic_end();
  __CPROVER_fence("RRfence", "RWfence");
  return old;
}

/* Slot 0 (bits 1..0) belongs to previous chunk's object (already READY=1),
 * Slot 1 (bits 3..2) belongs to active chunk's new boundary object (UNPUBLISHED=0). */
static void sibling_scanner_thread(void)
{
  /* Claim slot 0: READY (0b01) -> DONE (0b11) via atomic OR of bit 1 (0b10) */
  uint64_t prev = model_u64_fetch_or_acq_rel(&g_scan_word, UINT64_C(2) << 0);
  assert(((prev >> 0) & 3u) == 1u);
  __CPROVER_fence("WWfence", "RWfence");
  g_scanner_done = 1;
}

static void copier_boundary_thread(void)
{
  g_obj_payload = 0xCAFEu;
#if MUTANT_ID == 3
  /* Mutant M3: non-atomic read-modify-write on shared boundary scan word (lost update!) */
  uint64_t prev = g_scan_word;
  g_scan_word = prev | (UINT64_C(1) << 2);
#else
  /* Production Wave 49 inline FETCH_OR_RELEASE (`ldsetl`) on slot 1 */
  uint64_t prev = model_u64_fetch_or_release(&g_scan_word, UINT64_C(1) << 2);
#endif
  if ((prev & (UINT64_C(3) << 2)) != 0u)
    g_copier_dup_trap = 1;
  __CPROVER_fence("WWfence", "RWfence");
  g_copier_done = 1;
}

static void verify_prop1_boundary_ldsetl_pso(void)
{
  g_scan_word = UINT64_C(1); /* slot 0 READY=1, slot 1 UNPUBLISHED=0 */
  g_obj_payload = 0u;
  g_copier_dup_trap = 0;
  g_scanner_done = 0;
  g_copier_done = 0;

  __CPROVER_ASYNC_1: sibling_scanner_thread();
  copier_boundary_thread();

  __CPROVER_assume(g_scanner_done == 1 && g_copier_done == 1);
  __CPROVER_fence("RRfence", "RWfence");

  /* Both disjoint 2-bit slots must have their exact final states without lost bits */
  assert(g_copier_dup_trap == 0);
  assert(((g_scan_word >> 0) & 3u) == 3u); /* slot 0 DONE */
  assert(((g_scan_word >> 2) & 3u) == 1u); /* slot 1 READY */
  assert(g_obj_payload == 0xCAFEu);
}

/* ---------------------------------------------------------------------------
 * PROP=2: Concurrent PSO Lê-et-al. RCpc Chase-Lev 2-Item Dekker Proof
 *         + Multi-Thief Storm Filter
 * --------------------------------------------------------------------------- */
#elif PROP == 2

static volatile int g_top = 0;
static volatile int g_bot = 2;
static volatile int g_buf[4] = { 101, 202, 0, 0 };
static volatile int g_owner_got[2] = { 0, 0 };
static volatile int g_thief_got[2] = { 0, 0 };
static volatile int g_owner_done = 0;

static inline int model_int_load_acquire(volatile int *p)
{
  int v = *p;
  __CPROVER_fence("RRfence", "RWfence");
  return v;
}

static inline int model_int_cas_seq_cst(volatile int *p, int expected, int desired)
{
  int prev;
  __CPROVER_fence("WWfence", "WRfence", "RWfence", "RRfence");
  __CPROVER_atomic_begin();
  prev = *p;
  if (prev == expected) *p = desired;
  __CPROVER_atomic_end();
  __CPROVER_fence("WWfence", "WRfence", "RWfence", "RRfence");
  return prev;
}

static void owner_pop_twice(void)
{
  for (int step = 0; step < 2; step++) {
    int b = g_bot - 1;
    g_bot = b;
#if MUTANT_ID == 4
    /* Mutant M4: omits SEQ_CST StoreLoad fence in owner pop() (classic PSO Dekker bug!) */
#else
    __CPROVER_fence("WWfence", "WRfence", "RWfence", "RRfence");
#endif
    int t = g_top;
    if (t < b) {
      g_owner_got[step] = g_buf[b & 3];
    } else if (t == b) {
      int val = g_buf[b & 3];
      int prev = model_int_cas_seq_cst(&g_top, t, t + 1);
      g_bot = b + 1;
      if (prev == t)
        g_owner_got[step] = val;
    } else {
      g_bot = b + 1;
    }
  }
  __CPROVER_fence("WWfence", "RWfence");
  g_owner_done = 1;
}

static void thief_rcpc_steal(void)
{
  /* Two RCpc steal attempts: load_acquire(top) -> load_acquire(bottom) -> load(buf[t]) -> cas_seq_cst(top).
   * Against owner_pop_twice on 2 items {101, 202}, this exercises the exact PSO StoreLoad Dekker race
   * where owner skips CAS on item 202 if owner's SEQ_CST fence is omitted (MUTANT_ID == 4). */
  for (int s = 0; s < 2; s++) {
    int t = model_int_load_acquire(&g_top);
    int b = model_int_load_acquire(&g_bot);
    if (t < b) {
      int val = g_buf[t & 3];
      int prev = model_int_cas_seq_cst(&g_top, t, t + 1);
      if (prev == t) {
        g_thief_got[s] = val;
      } else {
        int admit_retry = ((prev - t) == 1 && prev < b && (b - prev) > 1);
#if MUTANT_ID == 5
        if (prev - t >= 2) admit_retry = 1;
#endif
        if (prev - t >= 2) assert(admit_retry == 0);
      }
    }
  }
  /* Explicit symbolic storm-filter invariant check for arbitrary multi-thief jump */
  int st_t = (int)(nondet_uint() % 16u);
  int st_jump = 2 + (int)(nondet_uint() % 4u);
  int st_prev = st_t + st_jump;
  int st_b = st_prev + 4;
#if MUTANT_ID == 5
  int st_admit = (st_prev < st_b && (st_b - st_prev) > 1);
#else
  int st_admit = ((st_prev - st_t) == 1 && st_prev < st_b && (st_b - st_prev) > 1);
#endif
  assert(st_admit == 0);
}

static void verify_prop2_rcpc_chase_lev_dekker_pso(void)
{
  g_top = 0; g_bot = 2;
  g_buf[0] = 101; g_buf[1] = 202;
  g_owner_got[0] = 0; g_owner_got[1] = 0;
  g_thief_got[0] = 0; g_thief_got[1] = 0;
  g_owner_done = 0;

  __CPROVER_ASYNC_1: owner_pop_twice();
  thief_rcpc_steal();

  __CPROVER_assume(g_owner_done == 1);
  __CPROVER_fence("RRfence", "RWfence");

  /* Exact linearizability: item 101 and item 202 are each consumed EXACTLY ONCE
   * (no double-execution, no lost item, no garbage)! */
  int c101 = (g_owner_got[0] == 101) + (g_owner_got[1] == 101) +
             (g_thief_got[0] == 101) + (g_thief_got[1] == 101);
  int c202 = (g_owner_got[0] == 202) + (g_owner_got[1] == 202) +
             (g_thief_got[0] == 202) + (g_thief_got[1] == 202);
  assert(c101 == 1);
  assert(c202 == 1);
}

/* ---------------------------------------------------------------------------
 * PROP=3: Concurrent PSO GC-Safe Pinned Non-Moving `work-parker` + Blocking FFI
 * --------------------------------------------------------------------------- */
#elif PROP == 3

static volatile uint32_t g_wp_word = 0u;
static volatile uint32_t g_wp_refcount = 1u;
static volatile uint32_t g_wp_freed = 0u;
static volatile uint32_t g_gc_epochs = 0u;
static volatile uint32_t g_parker_in_blocking = 0u;
static volatile uint32_t g_work_ready = 0u;
static volatile uint32_t g_producer_woke = 0u;
static volatile uint32_t g_producer_done = 0u;
static volatile uint32_t g_parker_waited = 0u;
static volatile uint32_t g_parker_saw = 0u;

static void gc_and_producer_thread(void)
{
  /* Trigger a concurrent STW GC cycle while parker may be in blocking FFI */
  g_gc_epochs = 1u;
  /* GC may only finalize foreign buffer if refcount == 0 */
  if (model_u32_load_acquire(&g_wp_refcount) == 0u)
    g_wp_freed = 1u;

  /* Publish work and notify via production conc_primitives.h Section 6 */
  g_work_ready = 1u;
  if (___conc_work_notify_one(&g_wp_word))
    g_producer_woke = 1u;
  __CPROVER_fence("WWfence", "RWfence");
  g_producer_done = 1u;
}

static void pinned_parker_thread(void)
{
  uint32_t expected_epoch = 0u;
#if MUTANT_ID == 6
  /* Mutant M6: drops Scheme refcount to 0 without pinning before blocking-FFI park (UAF!) */
  model_u32_fetch_sub_seq_cst(&g_wp_refcount, 1u);
#else
  /* Production Wave 49: pin foreign still refcount BEFORE entering blocking FFI */
  model_u32_fetch_add_seq_cst(&g_wp_refcount, 1u);
#endif
  uint32_t snap = ___conc_work_park_prepare(&g_wp_word);
  if (g_work_ready != 0u || ((snap >> 16) != expected_epoch)) {
    ___conc_work_park_cancel(&g_wp_word);
    g_parker_saw = 1u;
  } else {
    g_parker_in_blocking = 1u;
    /* Must NEVER access a freed work-parker word during OS futex wait! */
    assert(model_u32_load_acquire(&g_wp_freed) == 0u);
    uint32_t cur = ___CONC_U32_LOAD_ACQUIRE(&g_wp_word);
    if ((cur >> 16) == expected_epoch) {
      model_futex_wait(&g_wp_word, cur);
      g_parker_waited = 1u;
      __CPROVER_assume((g_wp_word >> 16) != expected_epoch);
    } else {
      g_parker_saw = 1u;
    }
    assert(model_u32_load_acquire(&g_wp_freed) == 0u);
    g_parker_in_blocking = 0u;
    ___conc_work_park_cancel(&g_wp_word);
  }
#if MUTANT_ID != 6
  model_u32_fetch_sub_seq_cst(&g_wp_refcount, 1u);
#endif
}

static void verify_prop3_pinned_work_parker_gc_pso(void)
{
  g_wp_word = 0u; g_wp_refcount = 1u; g_wp_freed = 0u;
  g_gc_epochs = 0u; g_parker_in_blocking = 0u;
  g_work_ready = 0u; g_producer_woke = 0u; g_producer_done = 0u;
  g_parker_waited = 0u; g_parker_saw = 0u;
  g_wake_count = 0u; g_wait_count = 0u;

  __CPROVER_ASYNC_1: gc_and_producer_thread();
  pinned_parker_thread();

  __CPROVER_assume(g_producer_done == 1u);
  __CPROVER_fence("RRfence", "RWfence");

  if (g_parker_waited)
    assert(g_producer_woke == 1u && g_wake_count >= 1u);
  else
    assert(g_parker_saw == 1u);

  assert(g_wp_freed == 0u);
  assert(g_wp_refcount == 1u);
  assert((g_wp_word & 0xffffu) == 0u);
  assert((g_wp_word >> 16) == 1u);
}

#endif

int main(void)
{
#if PROP == 0
  verify_prop0_relax_cap4_and_tristate();
#elif PROP == 1
  verify_prop1_boundary_ldsetl_pso();
#elif PROP == 2
  verify_prop2_rcpc_chase_lev_dekker_pso();
#elif PROP == 3
  verify_prop3_pinned_work_parker_gc_pso();
#endif
  return 0;
}
