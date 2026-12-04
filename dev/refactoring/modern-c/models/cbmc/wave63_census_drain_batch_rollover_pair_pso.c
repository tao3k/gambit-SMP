/*
 * Wave 63 Direct-Include Production-C CBMC PSO Weak-Memory Verification Model
 *
 * Directly includes `vendor/gambit/lib/conc_primitives.h` (Section 20) and
 * verifies:
 *   PROP=0 : Overflow-safe census BFS queue lookahead prefetch guard
 *            (`next_idx + lookahead < count` without uint64_t wraparound).
 *   PROP=1 : Exact subtype/size census drain classifier (`0..7` plain,
 *            `8..17` special, `>=18` leaf) and fixed-capacity stack batch
 *            flush bound (`bcnt' + add_words <= 64`, zero buffer overflow).
 *   PROP=2 : End-to-end batched census BFS transitive completeness (tail flush
 *            re-checks `c->next < c->count` so newly enqueued descendants are
 *            never dropped) + mature-skip read-only mark prefetch filter +
 *            concurrent dual-word threshold packing compatibility at floor 16.
 *   PROP=3 : Severe-preemption mutator yield threshold adaptation (`[16, max_thr]`,
 *            `32 -> 16` at `dt >= 250 us`, `16 -> 32` recovery at `dt <= 10 us`,
 *            `[32, 256]` preserved on moderate preemption when `cur >= 32`, and
 *            positive dual-word round-trip).
 *
 * Mutants (all 6 MUST be killed with CBMC RC=10 at N=12):
 *   -DMUTANT_CENSUS_PREFETCH_OFF_BY_ONE
 *   -DMUTANT_CENSUS_DISPATCH_WEAK_AS_PLAIN
 *   -DMUTANT_CENSUS_BATCH_NO_FLUSH_OVERFLOW
 *   -DMUTANT_CENSUS_DRAIN_DROP_TAIL_RECHECK
 *   -DMUTANT_MARK_PREFETCH_MATURE_NOT_SKIPPED
 *   -DMUTANT_YIELD_SEVERE_STUCK_AT_ZERO_OR_32
 */

#include <assert.h>
#include <stdint.h>

extern void __CPROVER_assume(__CPROVER_bool);
extern void __CPROVER_atomic_begin(void);
extern void __CPROVER_atomic_end(void);
extern void __CPROVER_fence(const char *kind, ...);

#define ___CONC_STANDALONE_MODEL 1
#define ___CONC_VOLATILE volatile
#define ___CONC_LIKELY(x) (x)
#define ___CONC_UNLIKELY(x) (x)
#define ___CONC_CPU_RELAX() ((void)0)
#define ___CONC_MUTEX_SPIN_LIMIT 2u
#define ___CONC_COND_SPIN_LIMIT 2u
#define ___CONC_FUTEX_WAIT_U32(addr, expected) ((void)(addr), (void)(expected))
#define ___CONC_FUTEX_WAKE_ONE_U32(addr) ((void)(addr))
#define ___CONC_FUTEX_WAKE_ALL_U32(addr) ((void)(addr))
#define ___CONC_U32_LOAD_RELAXED(p) (*(p))
#define ___CONC_U32_LOAD_ACQUIRE(p) (*(p))
#define ___CONC_U32_STORE_RELEASE(p, v) (*(p) = (v))
#define ___CONC_U32_XCHG_RELEASE(p, v) (*(p) = (v))
#define ___CONC_U32_CAS_ACQ(p, exp_p, des) ((*(p) == *(exp_p)) ? (*(p) = (des), 1) : (*(exp_p) = *(p), 0))
#define ___CONC_U32_CAS_RELAXED(p, exp_p, des) ___CONC_U32_CAS_ACQ((p), (exp_p), (des))
#define ___CONC_U32_FETCH_ADD_SEQ_CST(p, v) ((*(p) += (v)) - (v))
#define ___CONC_U32_FETCH_SUB_SEQ_CST(p, v) ((*(p) -= (v)) + (v))

#include "conc_primitives.h"

#ifndef NPROC
#define NPROC 12
#endif

#ifndef PROP
#define PROP 0
#endif

extern unsigned int nondet_uint(void);
extern uint64_t nondet_u64(void);
extern int nondet_int(void);

static int model_q_prefetch(uint64_t next_idx, uint64_t count, uint64_t la)
{
#ifdef MUTANT_CENSUS_PREFETCH_OFF_BY_ONE
  return (count > next_idx && (count - next_idx) >= la) ? 1 : 0;
#else
  return ___conc_census_queue_prefetch_valid(next_idx, count, la);
#endif
}

static unsigned int model_dispatch(unsigned int sub, uint64_t words)
{
#ifdef MUTANT_CENSUS_DISPATCH_WEAK_AS_PLAIN
  if (sub == 13u && words >= 1u && words <= 16u)
    return 1u;
#endif
  return ___conc_census_drain_dispatch(sub, words, 7u, 18u, UINT64_C(16));
}

static int model_flush_needed(unsigned int bcnt, unsigned int add_w, unsigned int cap)
{
#ifdef MUTANT_CENSUS_BATCH_NO_FLUSH_OVERFLOW
  (void)bcnt; (void)add_w; (void)cap;
  return 0;
#else
  return ___conc_census_batch_flush_needed(bcnt, add_w, cap);
#endif
}

static int model_must_continue(uint64_t next_idx, uint64_t count, unsigned int bcnt, int failed)
{
#ifdef MUTANT_CENSUS_DRAIN_DROP_TAIL_RECHECK
  (void)bcnt;
  return (failed == 0 && next_idx < count) ? 1 : 0;
#else
  return ___conc_census_drain_must_continue(next_idx, count, bcnt, failed);
#endif
}

static int model_mark_prefetch_useful(uint64_t pf_hdr, uint64_t mskip_lo, uint64_t half_b)
{
#ifdef MUTANT_MARK_PREFETCH_MATURE_NOT_SKIPPED
  (void)pf_hdr; (void)mskip_lo; (void)half_b;
  return 1;
#else
  return ___conc_mark_prefetch_useful(pf_hdr, mskip_lo, half_b);
#endif
}

static unsigned int model_yield_severe(unsigned int cur, uint64_t dt, int64_t np, int64_t hc)
{
#ifdef MUTANT_YIELD_SEVERE_STUCK_AT_ZERO_OR_32
  if (dt >= UINT64_C(250000) && cur == 16u)
    return 8u;
  return ___conc_yield_adapt_threshold_severe(cur, dt, np, hc);
#else
  return ___conc_yield_adapt_threshold_severe(cur, dt, np, hc);
#endif
}

#if PROP == 0
int main(void)
{
  uint64_t next_idx = nondet_u64();
  uint64_t count = nondet_u64();
  uint64_t la = nondet_u64();
  __CPROVER_assume(la <= UINT64_C(64));

  int ok = model_q_prefetch(next_idx, count, la);
  if (ok) {
    assert(count > next_idx);
    assert(count - next_idx > la);
    /* No uint64_t wraparound and strictly in bounds */
    assert(next_idx + la >= next_idx);
    assert(next_idx + la < count);
  }
  /* Exact boundary must never prefetch out-of-bounds slot */
  if (next_idx <= UINT64_MAX - la) {
    assert(model_q_prefetch(next_idx, next_idx + la, la) == 0);
  }
  /* Empty queue must return 0 */
  assert(model_q_prefetch(next_idx, next_idx, la) == 0);
  (void)NPROC;
  return 0;
}

#elif PROP == 1
int main(void)
{
  unsigned int sub = nondet_uint();
  uint64_t words = nondet_u64();
  __CPROVER_assume(sub <= 31u);
  __CPROVER_assume(words <= UINT64_C(1024));

  unsigned int k = model_dispatch(sub, words);
  assert(k <= 3u);
  if (words == 0u || sub >= 18u)
    assert(k == 0u);
  else if (sub <= 7u && words <= 16u)
    assert(k == 1u);
  else if (sub <= 7u && words > 16u)
    assert(k == 2u);
  else
    assert(k == 3u);

  /* Explicit critical special subtypes must never be batched as plain */
  assert(model_dispatch(13u, 3u) == 3u); /* ___sWEAK */
  assert(model_dispatch(14u, 4u) == 3u); /* ___sPROCEDURE */
  assert(model_dispatch(11u, 2u) == 3u); /* ___sCONTINUATION */
  assert(model_dispatch(10u, 4u) == 3u); /* ___sFRAME */

  /* Batch flush invariant on fixed 64-word stack buffer */
  unsigned int bcnt = nondet_uint();
  unsigned int add_w = nondet_uint();
  __CPROVER_assume(bcnt <= 64u);
  __CPROVER_assume(add_w >= 1u && add_w <= 16u);
  if (model_flush_needed(bcnt, add_w, 64u))
    bcnt = 0u;
  assert(bcnt + add_w <= 64u);
  assert(model_flush_needed(0u, add_w, 64u) == 0);
  (void)NPROC;
  return 0;
}

#elif PROP == 2
int main(void)
{
  /* 3-node chain: 0 -> 1 -> 2 (all plain 1-word objects) visited via batched BFS.
   * Queue starts with {0}; popping 0 buffers 1 in `batch` and empties queue!
   * Tail flush enqueues 1, loop MUST re-enter to pop 1, buffer 2, flush 2, pop 2. */
  int visited[3] = {1, 0, 0};
  int scanned[3] = {0, 0, 0};
  int child[3] = {1, 2, -1};
  int queue[4];
  uint64_t q_next = 0u, q_count = 1u;
  queue[0] = 0;
  int batch[4];
  unsigned int bcnt = 0u;
  int failed = 0;

  for (int step = 0; step < 6; step++) {
    if (!model_must_continue(q_next, q_count, bcnt, failed))
      break;
    if (q_next < q_count) {
      int node = queue[q_next++];
      scanned[node] = 1;
      int ch = child[node];
      if (ch >= 0)
        batch[bcnt++] = ch;
    } else if (bcnt > 0u) {
      for (unsigned int i = 0u; i < bcnt; i++) {
        int ch = batch[i];
        if (!visited[ch]) {
          visited[ch] = 1;
          queue[q_count++] = ch;
        }
      }
      bcnt = 0u;
    }
  }
  assert(visited[0] && visited[1] && visited[2]);
  assert(scanned[0] && scanned[1] && scanned[2]);
  assert(model_must_continue(q_next, q_count, bcnt, 1) == 0);

  /* Mature-skip prefetch filter */
  uint64_t base = UINT64_C(0x10000000);
  uint64_t half_b = UINT64_C(0x80000);
  uint64_t off = nondet_u64();
  __CPROVER_assume(off < UINT64_C(0x100000));
  int u = model_mark_prefetch_useful(base + off, base, half_b);
  if (off < half_b)
    assert(u == 0);
  else
    assert(u == 1);
  assert(model_mark_prefetch_useful(base + off, UINT64_C(0), half_b) == 1);
  (void)NPROC;
  return 0;
}

#elif PROP == 3
int main(void)
{
  unsigned int cur = nondet_uint();
  uint64_t dt = nondet_u64();
  int host_cpus = nondet_int();
  __CPROVER_assume(cur <= 512u);
  __CPROVER_assume(host_cpus >= 0 && host_cpus <= 64);

  unsigned int max_thr = (host_cpus > 0 && NPROC <= host_cpus) ? 256u : 32u;
  unsigned int r = model_yield_severe(cur, dt, (int64_t)NPROC, (int64_t)host_cpus);
  assert(r >= 16u && r <= max_thr);

  /* Dual-word packing round-trip preserves both floor 16 and peer barrier_thr */
  uint64_t p = ___conc_pack_dual_thr(r, 192u);
  assert(p < UINT64_C(0x80000000));
  assert(___conc_unpack_yield_thr(p) == r);
  assert(___conc_unpack_barrier_thr(p) == 192u);

  if (dt >= UINT64_C(250000)) {
    assert(model_yield_severe(32u, dt, (int64_t)NPROC, (int64_t)host_cpus) == 16u);
    assert(model_yield_severe(16u, dt, (int64_t)NPROC, (int64_t)host_cpus) == 16u);
  }
  if (dt >= UINT64_C(25000) && dt < UINT64_C(250000)) {
    assert(model_yield_severe(32u, dt, (int64_t)NPROC, (int64_t)host_cpus) == 32u);
    assert(model_yield_severe(16u, dt, (int64_t)NPROC, (int64_t)host_cpus) == 16u);
  }
  if (dt <= UINT64_C(10000)) {
    assert(model_yield_severe(16u, dt, (int64_t)NPROC, (int64_t)host_cpus) == 32u);
  }
  return 0;
}
#endif
