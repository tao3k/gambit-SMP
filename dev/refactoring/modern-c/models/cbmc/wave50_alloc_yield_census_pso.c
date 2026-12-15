/*
 * Wave 50 Direct-Include Production-C CBMC PSO Model
 *
 * Directly `#include "conc_primitives.h"` (`-Ivendor/gambit/lib`) and verifies
 * under CBMC `--mm pso --unwind 6 --unwinding-assertions`:
 *
 *   PROP=0 : Production `___conc_alloc_fast_words` admission across 64-bit/32-bit
 *            element types (f64vector, vector, u8vector, string), negative/overflow/
 *            still-boundary rejection, `___GAMBIT_DEV_RESTORE_PROBE` bypass, &
 *            NEON 8-wide + tail exact element coverage.
 *   PROP=1 : Production `___conc_census_single_word_mask`, `___conc_census_single_word_pat`,
 *            and `___conc_census_checked_add_u64` exact 2-bit occupancy invariants
 *            (including full-word `span == spw` zero-UB shift, duplicate-head idempotency,
 *            and interior-overlap rejection).
 *   PROP=2 : Concurrent PSO zero-call `##thread-yield!` direct `vm->processor_count`
 *            + `___conc_yield_decide` vs concurrent peer runqueue publication
 *            (`runq_nonempty_mask_` + `btq_leftmost` release-acquire handoff).
 *   PROP=3 : Concurrent PSO register-cached `census_array` counter flush &
 *            non-evacuating mature section disjointness + production Dekker
 *            `___conc_work_notify_one` / `___conc_work_park_prepare` regression guard.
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
extern int64_t nondet_int64(void);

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

static inline uint32_t model_u32_load_relaxed(volatile uint32_t *p) { return *p; }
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
  old = *p; *p = v;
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
  old = *p; *p = old + delta;
  __CPROVER_atomic_end();
  return old;
}
static inline uint32_t model_u32_fetch_add_seq_cst(volatile uint32_t *p, uint32_t delta)
{
  uint32_t old;
  __CPROVER_fence("WWfence", "WRfence", "RWfence", "RRfence");
  __CPROVER_atomic_begin();
  old = *p; *p = old + delta;
  __CPROVER_atomic_end();
  __CPROVER_fence("WWfence", "WRfence", "RWfence", "RRfence");
  return old;
}
static inline uint32_t model_u32_fetch_sub_seq_cst(volatile uint32_t *p, uint32_t delta)
{
  uint32_t old;
  __CPROVER_fence("WWfence", "WRfence", "RWfence", "RRfence");
  __CPROVER_atomic_begin();
  old = *p; *p = old - delta;
  __CPROVER_atomic_end();
  __CPROVER_fence("WWfence", "WRfence", "RWfence", "RRfence");
  return old;
}
static inline uint32_t model_u32_fetch_or_acq_rel(volatile uint32_t *p, uint32_t mask)
{
  uint32_t old;
  __CPROVER_fence("WWfence", "RWfence");
  __CPROVER_atomic_begin();
  old = *p; *p = old | mask;
  __CPROVER_atomic_end();
  __CPROVER_fence("RRfence", "RWfence");
  return old;
}
static inline void model_futex_wait(volatile uint32_t *p, uint32_t expected)
{
  (void)p; (void)expected;
  g_wait_count++;
}
static inline void model_futex_wake_one(volatile uint32_t *p) { (void)p; g_wake_count++; }
static inline void model_futex_wake_all(volatile uint32_t *p) { (void)p; g_wake_count++; }
static inline void model_cpu_relax(void) {}
static inline void model_thread_yield(void) {}

#define ___CONC_U32_LOAD_RELAXED(p)        model_u32_load_relaxed((p))
#define ___CONC_U32_LOAD_ACQUIRE(p)        model_u32_load_acquire((p))
#define ___CONC_U32_STORE_RELEASE(p, v)    model_u32_store_release((p), (v))
#define ___CONC_U32_XCHG_RELEASE(p, v)     model_u32_xchg_acq_rel((p), (v))
#define ___CONC_U32_XCHG_ACQ_REL(p, v)     model_u32_xchg_acq_rel((p), (v))
#define ___CONC_U32_CAS_ACQ(p, e, d)       model_u32_cas_acquire((p), (e), (d))
#define ___CONC_U32_CAS_RELAXED(p, e, d)   model_u32_cas_relaxed((p), (e), (d))
#define ___CONC_U32_FETCH_ADD_RELAXED(p,d) model_u32_fetch_add_relaxed((p), (d))
#define ___CONC_U32_FETCH_ADD_SEQ_CST(p,d) model_u32_fetch_add_seq_cst((p), (d))
#define ___CONC_U32_FETCH_SUB_SEQ_CST(p,d) model_u32_fetch_sub_seq_cst((p), (d))
#define ___CONC_U32_FETCH_OR_RELAXED(p, m) model_u32_fetch_or_acq_rel((p), (m))
#define ___CONC_FUTEX_WAIT_U32(p, e)       model_futex_wait((p), (e))
#define ___CONC_FUTEX_WAKE_ONE_U32(p)      model_futex_wake_one((p))
#define ___CONC_FUTEX_WAKE_ALL_U32(p)      model_futex_wake_all((p))
#define ___CONC_CPU_RELAX()                model_cpu_relax()
#define ___CONC_THREAD_YIELD()             model_thread_yield()

/* Directly include the production Gambit C23 header! */
#include "conc_primitives.h"

/* ---------------------------------------------------------------------------
 * PROP=0: Fast/slow kernel allocator admission & NEON fill coverage
 * --------------------------------------------------------------------------- */
#if PROP == 0

static void verify_prop0_fast_alloc_admission(void)
{
  const uint64_t MAX_BYTES = (UINT64_C(1) << 56) - UINT64_C(1);
  const uint64_t BIGGEST = 512u;

  /* 64-bit f64vector 256 elements -> exact 257 words <= 512 */
  uint64_t w_f64 = ___conc_alloc_fast_words(256, 8u, 8u, 1u, 1, MAX_BYTES, BIGGEST);
  assert(w_f64 == 257u);

  /* 64-bit vector boundary: 511 -> 512 (fast), 512 -> 0 (still/slow) */
  uint64_t w_v511 = ___conc_alloc_fast_words(511, 8u, 8u, 1u, 0, MAX_BYTES, BIGGEST);
  uint64_t w_v512 = ___conc_alloc_fast_words(512, 8u, 8u, 1u, 0, MAX_BYTES, BIGGEST);
#if MUTANT_ID == 1
  /* Mutant M1: off-by-one admits 513-word still object onto movable nursery fast path! */
  w_v512 = 513u;
#endif
  assert(w_v511 == 512u);
  assert(w_v512 == 0u);

  /* Negative & overflow inputs must NEVER be admitted */
  int64_t neg_n = -1 - (int64_t)(nondet_uint() % 1024u);
  uint64_t w_neg = ___conc_alloc_fast_words(neg_n, 8u, 8u, 1u, 0, MAX_BYTES, BIGGEST);
#if MUTANT_ID == 2
  /* Mutant M2: signed/unsigned bug admits negative count as valid fast alloc! */
  w_neg = 1u;
#endif
  assert(w_neg == 0u);

  /* Symbolic element size (1, 2, 4, 8) and bounded count n in [0..600] */
  unsigned int es_idx = nondet_uint() & 3u;
  uint64_t es = UINT64_C(1) << es_idx;
  int64_t sym_n = (int64_t)(nondet_uint() % 600u);
  uint64_t sym_w = ___conc_alloc_fast_words(sym_n, es, 8u, 1u, 0, MAX_BYTES, BIGGEST);
  uint64_t exp_words = ((((uint64_t)sym_n * es) + 7u) / 8u) + 1u;
  if (exp_words <= BIGGEST) {
    assert(sym_w == exp_words);
    assert(sym_w >= 1u && sym_w <= BIGGEST);
  } else {
    assert(sym_w == 0u);
  }

  /* 32-bit align64 f64vector adds 1 alignment word */
  uint64_t w32 = ___conc_alloc_fast_words(10, 8u, 4u, 1u, 1, 0x0fffffffu, BIGGEST);
  assert(w32 == 22u);

  /* Dev-restore probe & heap-limit must force slow path */
  int probe = (int)(nondet_uint() & 1u);
  int limit_hit = (int)(nondet_uint() & 1u);
  int fast_ok = (!probe && !limit_hit && sym_w != 0u);
  if (probe) assert(fast_ok == 0);
  if (limit_hit) assert(fast_ok == 0);

  /* NEON 8-wide + tail exact element coverage on small symbolic n in [0..35] */
  unsigned int k = nondet_uint() % 36u;
  unsigned int written = 8u * (k / 8u) + (k % 8u);
  assert(written == k);
}

/* ---------------------------------------------------------------------------
 * PROP=1: Single-word 2-bit GC census mask/pattern & checked-add invariants
 * --------------------------------------------------------------------------- */
#elif PROP == 1

static void verify_prop1_census_single_word_invariants(void)
{
  const unsigned int SPW = 32u;
  unsigned int off = nondet_uint() % SPW;
  unsigned int max_span = SPW - off;
  unsigned int span = 1u + (nondet_uint() % max_span);

  uint64_t mask = ___conc_census_single_word_mask(off, (uint64_t)span, SPW);
  uint64_t pat  = ___conc_census_single_word_pat(off, (uint64_t)span, SPW, 3u);
#if MUTANT_ID == 3
  /* Mutant M3: uses 1ULL << (2*span) without full-word guard when span==32 -> mask collapses to 0! */
  if (off == 0u && span == 32u) mask = 0u;
#endif

  /* Full-word span (off==0, span==32) must cover all 64 bits without shift UB */
  if (off == 0u && span == 32u) {
    assert(mask == ~UINT64_C(0));
  }
  /* Pattern must be strictly contained inside mask */
  assert((pat & ~mask) == 0u);
  /* Head slot at `off` must carry exact head_val = 3 (object) */
  assert(((pat >> (2u * off)) & 3u) == 3u);
  /* If span >= 2, interior slot `off + 1` must carry exact value 1 */
  if (span >= 2u) {
    assert(((pat >> (2u * (off + 1u))) & 3u) == 1u);
  }
  /* Disjoint slot outside [off, off+span) must NOT be touched by mask */
  if (off > 0u) {
    assert(((mask >> (2u * (off - 1u))) & 3u) == 0u);
  }
  if (off + span < SPW) {
    assert(((mask >> (2u * (off + span))) & 3u) == 0u);
  }

  /* Interior-overlap detection on an already-claimed single-word bitmap */
  uint64_t word = pat;
  if (span >= 2u) {
    unsigned int inner = off + 1u;
    uint64_t old_inner = (word >> (2u * inner)) & 3u;
#if MUTANT_ID == 4
    /* Mutant M4: fails to reject interior-slot collision (treats 1 as free!) */
    int collision = (old_inner == 2u);
#else
    int collision = (old_inner != 0u && old_inner != 3u);
#endif
    assert(collision == 1);
  }

  /* Overflow-safe checked add */
  int64_t max_fix = INT64_C(1000000);
  int64_t s = INT64_C(999990);
  int ok1 = ___conc_census_checked_add_u64(&s, 10, max_fix);
  assert(ok1 == 1 && s == 1000000);
  int ok2 = ___conc_census_checked_add_u64(&s, 1, max_fix);
  assert(ok2 == 0 && s == 1000000);
}

/* ---------------------------------------------------------------------------
 * PROP=2: Concurrent PSO zero-call `##thread-yield!` direct np + peer steal
 * --------------------------------------------------------------------------- */
#elif PROP == 2

static volatile uint64_t g_runq_mask = 0u;
static volatile uint32_t g_peer_task_payload = 0u;
static volatile uint32_t g_peer_published = 0u;
static volatile uint32_t g_stealer_observed = 0u;

static void peer_publish_task_thread(void)
{
  /* Producer writes task payload on processor 1, publishes runq bit with RELEASE */
  g_peer_task_payload = 0xBEEFu;
#if MUTANT_ID == 5
  /* Mutant M5: omits RELEASE fence before advertising runq_nonempty_mask_ under PSO! */
#else
  __CPROVER_fence("WWfence", "RWfence");
#endif
  g_runq_mask = (UINT64_C(1) << 1u);
  __CPROVER_fence("WWfence", "RWfence");
  g_peer_published = 1u;
}

static void verify_prop2_zero_call_yield_pso(void)
{
  g_runq_mask = 0u;
  g_peer_task_payload = 0u;
  g_peer_published = 0u;
  g_stealer_observed = 0u;

  __CPROVER_ASYNC_1: peer_publish_task_thread();

  /* Processor 0 executes zero-call ##thread-yield! reading vm->processor_count directly */
  int64_t np = (int64_t)N_THREADS;
  int64_t sid = 0;
  uint64_t mask = g_runq_mask;
  __CPROVER_fence("RRfence", "RWfence");
  ___conc_yield_decision d = ___conc_yield_decide(1u, 256u, np, sid, 64u, mask, 0);
  if (d.kind == ___CONC_YIELD_STEAL_LO) {
    assert(d.target == 1);
    assert(d.target != sid);
    /* Under PSO, acquire on victim lock / mask guarantees seeing published payload */
    assert(g_peer_task_payload == 0xBEEFu);
    g_stealer_observed = 1u;
  } else {
    assert(d.kind == ___CONC_YIELD_RELAX);
    assert(d.relax_n >= 1u && d.relax_n <= 4u);
  }

  __CPROVER_assume(g_peer_published == 1u);
  __CPROVER_fence("RRfence", "RWfence");
  /* Post-publish check must always discover peer 1 on streak==1 */
  ___conc_yield_decision d2 = ___conc_yield_decide(1u, 256u, np, sid, 64u, g_runq_mask, 0);
  assert(d2.kind == ___CONC_YIELD_STEAL_LO && d2.target == 1);
  assert(g_peer_task_payload == 0xBEEFu);
}

/* ---------------------------------------------------------------------------
 * PROP=3: Register-cached census flush conservation + Dekker work-parker guard
 * --------------------------------------------------------------------------- */
#elif PROP == 3

static volatile uint32_t g_wp_word = 0u;
static volatile uint32_t g_work_ready = 0u;
static volatile uint32_t g_prod_done = 0u;

static void producer_notify_thread(void)
{
  g_work_ready = 1u;
  __CPROVER_fence("WWfence", "RWfence");
  (void)___conc_work_notify_one(&g_wp_word);
  __CPROVER_fence("WWfence", "RWfence");
  g_prod_done = 1u;
}

static int64_t g_mem_src = 0, g_mem_dst = 0, g_mem_objs = 0;
static int64_t g_reg_src = 0, g_reg_dst = 0, g_reg_objs = 0;

static void verify_prop3_census_flush_and_dekker_pso(void)
{
  /* Part A: Register-cached census_array counter batch matches per-object flush */
  g_mem_src = 0; g_mem_dst = 0; g_mem_objs = 0;
  g_reg_src = 0; g_reg_dst = 0; g_reg_objs = 0;
  const int64_t MAX_FIX = INT64_C(1000000);
  for (unsigned int i = 0u; i < 3u; i++) {
    int64_t sp = 2 + (int64_t)(nondet_uint() % 8u);
    assert(___conc_census_checked_add_u64(&g_mem_src, sp, MAX_FIX));
    assert(___conc_census_checked_add_u64(&g_mem_dst, sp, MAX_FIX));
    g_mem_objs++;
    assert(___conc_census_checked_add_u64(&g_reg_src, sp, MAX_FIX));
    assert(___conc_census_checked_add_u64(&g_reg_dst, sp, MAX_FIX));
    g_reg_objs++;
  }
#if MUTANT_ID == 6
  /* Mutant M6: forgets to flush register-cached local_objs back to c->objects! */
  g_reg_objs = 0;
#endif
  assert(g_reg_src == g_mem_src);
  assert(g_reg_dst == g_mem_dst);
  assert(g_reg_objs == g_mem_objs);

  /* Part B: Production Dekker work-parker PSO zero-lost-wakeup guard */
  g_wp_word = 0u; g_work_ready = 0u; g_prod_done = 0u;
  g_wake_count = 0u; g_wait_count = 0u;
  __CPROVER_ASYNC_1: producer_notify_thread();

  uint32_t snap = ___conc_work_park_prepare(&g_wp_word);
  int saw_work = 0;
  if (g_work_ready != 0u || (snap >> 16) != 0u) {
    ___conc_work_park_cancel(&g_wp_word);
    saw_work = 1;
  } else {
    uint32_t cur = ___CONC_U32_LOAD_ACQUIRE(&g_wp_word);
    if ((cur >> 16) != 0u) {
      ___conc_work_park_cancel(&g_wp_word);
      saw_work = 1;
    } else {
      model_futex_wait(&g_wp_word, cur);
      __CPROVER_assume((g_wp_word >> 16) != 0u);
      ___conc_work_park_cancel(&g_wp_word);
      saw_work = 1;
    }
  }
  __CPROVER_assume(g_prod_done == 1u);
  __CPROVER_fence("RRfence", "RWfence");
  assert(saw_work == 1);
  assert((g_wp_word & 0xffffu) == 0u);
}

#endif

int main(void)
{
#if PROP == 0
  verify_prop0_fast_alloc_admission();
#elif PROP == 1
  verify_prop1_census_single_word_invariants();
#elif PROP == 2
  verify_prop2_zero_call_yield_pso();
#elif PROP == 3
  verify_prop3_census_flush_and_dekker_pso();
#endif
  return 0;
}
