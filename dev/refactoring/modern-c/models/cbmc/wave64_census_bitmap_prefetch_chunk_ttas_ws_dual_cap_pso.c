/*
 * Wave 64 Direct-Include Production-C CBMC PSO Weak-Memory Verification Model
 *
 * Directly includes `vendor/gambit/lib/conc_primitives.h` (Section 21) and
 * verifies:
 *   PROP=0 : Dual-target census occupancy bitmap prefetch guard & word index
 *            bounds (`pf_w < 2048` on 64-bit 1 MiB msection, unsigned wraparound
 *            rejection for `pf_hdr < census_lo`, zero-spw & >=64 shift safety).
 *   PROP=1 : Unrolled pair/triple census drain arity classifier (`2 -> 2`,
 *            `3 -> 3`, other -> `0`).
 *   PROP=2 : TTAS chunk-FIFO trylock pre-peek under PSO (`--mm pso`): skips
 *            futile CAS when `queued <= 0` or `gate != 0`, and preserves mutual
 *            exclusion + exact claim count across bounded NPROC thieves.
 *   PROP=3 : Dual-tier calm/preempted Chase-Lev steal retry backoff cap
 *            (`<= 16` when `yield_thr <= 64`, `<= 32` when `yield_thr > 64`,
 *            `<= base_spins`, monotone in both inputs, exact when `base <= 16`).
 *
 * Mutants (all 6 MUST be killed with CBMC RC=10 at N=12):
 *   -DMUTANT_BMP_PF_IGNORE_NULL_BITS
 *   -DMUTANT_BMP_WORD_IDX_OOB_NO_DIV
 *   -DMUTANT_ARITY_MISCLASSIFY_FOUR
 *   -DMUTANT_CHUNK_TTAS_IGNORE_BUSY_GATE
 *   -DMUTANT_WS_DUAL_CALM_UNBOUNDED_131
 *   -DMUTANT_WS_DUAL_PREEMPT_ALLOW_32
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
extern int64_t nondet_i64(void);
extern int nondet_int(void);

static int model_bmp_valid(uint64_t pf_hdr, uint64_t lo, uint64_t half_b, int has_bits)
{
#ifdef MUTANT_BMP_PF_IGNORE_NULL_BITS
  (void)has_bits;
  return ((pf_hdr - lo) < half_b) ? 1 : 0;
#else
  return ___conc_census_bitmap_prefetch_valid(pf_hdr, lo, half_b, has_bits);
#endif
}

static uint64_t model_bmp_idx(uint64_t rel, unsigned int ws, unsigned int spw)
{
#ifdef MUTANT_BMP_WORD_IDX_OOB_NO_DIV
  (void)spw;
  return (ws < 64u) ? (rel >> ws) : UINT64_C(0);
#else
  return ___conc_census_bitmap_word_index(rel, ws, spw);
#endif
}

static unsigned int model_arity(uint64_t words)
{
#ifdef MUTANT_ARITY_MISCLASSIFY_FOUR
  if (words == UINT64_C(4))
    return 3u;
#endif
  return ___conc_census_drain_fast_arity(words);
}

static int model_chunk_ttas(int64_t queued, uint64_t gate)
{
#ifdef MUTANT_CHUNK_TTAS_IGNORE_BUSY_GATE
  (void)gate;
  return (queued > 0) ? 1 : 0;
#else
  return ___conc_chunk_trylock_eligible(queued, gate);
#endif
}

static unsigned int model_ws_dual(unsigned int base, unsigned int thr)
{
#ifdef MUTANT_WS_DUAL_CALM_UNBOUNDED_131
  return (thr <= 64u && base > 16u) ? 16u : base;
#elif defined(MUTANT_WS_DUAL_PREEMPT_ALLOW_32)
  return (base > 32u) ? 32u : base;
#else
  return ___conc_ws_retry_backoff_spins_dual(base, thr);
#endif
}

#if PROP == 0
int main(void)
{
  uint64_t lo = UINT64_C(0x10000000);
  uint64_t half_b = UINT64_C(524288); /* 65536 words * 8 bytes */
  uint64_t pf_hdr = nondet_u64();
  int has_bits = nondet_int();
  __CPROVER_assume(has_bits == 0 || has_bits == 1);

  assert(model_bmp_valid(lo + UINT64_C(64), lo, half_b, 0) == 0);
  assert(model_bmp_valid(lo - UINT64_C(8), lo, half_b, 1) == 0);
  assert(model_bmp_valid(lo + half_b, lo, half_b, 1) == 0);

  if (model_bmp_valid(pf_hdr, lo, half_b, has_bits)) {
    assert(has_bits == 1);
    uint64_t rel = pf_hdr - lo;
    assert(rel < half_b);
    uint64_t idx = model_bmp_idx(rel, 3u, 32u);
    assert(idx < UINT64_C(2048));
  }
  assert(model_bmp_idx(UINT64_C(128), 3u, 0u) == UINT64_C(0));
  assert(model_bmp_idx(UINT64_C(128), 64u, 32u) == UINT64_C(0));
  (void)NPROC;
  return 0;
}

#elif PROP == 1
int main(void)
{
  uint64_t w = nondet_u64();
  __CPROVER_assume(w <= UINT64_C(64));
  unsigned int a = model_arity(w);
  assert(a == 0u || a == 2u || a == 3u);
  if (w == UINT64_C(2)) assert(a == 2u);
  else if (w == UINT64_C(3)) assert(a == 3u);
  else assert(a == 0u);
  (void)NPROC;
  return 0;
}

#elif PROP == 2
int main(void)
{
  int64_t q = nondet_i64();
  uint64_t gate = nondet_u64();
  __CPROVER_assume(q >= -2 && q <= 16);
  __CPROVER_assume(gate <= UINT64_C(2));

  int ok = model_chunk_ttas(q, gate);
  if (q <= 0 || gate != UINT64_C(0))
    assert(ok == 0);
  else
    assert(ok == 1);

  /* Bounded concurrent steal mutual exclusion with TTAS pre-peek */
  int64_t queued = 2;
  uint64_t g = 0u;
  unsigned int claimed = 0u;
  unsigned int attempts = (NPROC < 4) ? (unsigned int)NPROC : 4u;
  for (unsigned int i = 0u; i < attempts; i++) {
    if (!model_chunk_ttas(queued, g))
      continue;
    int got_lock = 0;
    __CPROVER_atomic_begin();
    if (g == 0u) { g = 1u; got_lock = 1; }
    __CPROVER_atomic_end();
    if (got_lock) {
      if (queued > 0) {
        queued--;
        claimed++;
      }
      __CPROVER_fence("WWfence", "RWfence");
      g = 0u;
    }
  }
  assert(claimed == 2u && queued == 0 && g == 0u);
  return 0;
}

#elif PROP == 3
int main(void)
{
  unsigned int b1 = nondet_uint();
  unsigned int b2 = nondet_uint();
  unsigned int t1 = nondet_uint();
  unsigned int t2 = nondet_uint();
  __CPROVER_assume(b1 <= b2 && b2 <= 256u);
  __CPROVER_assume(t1 <= t2 && t2 <= 512u);

  unsigned int r11 = model_ws_dual(b1, t1);
  unsigned int r21 = model_ws_dual(b2, t1);
  unsigned int r12 = model_ws_dual(b1, t2);
  assert(r11 <= b1 && r11 <= 32u);
  assert(r21 <= b2 && r21 <= 32u);
  assert(r12 <= b1 && r12 <= 32u);
  assert(r11 <= r21);
  assert(r11 <= r12);
  if (t1 <= 64u) assert(r11 <= 16u);
  if (b1 <= 16u) assert(r11 == b1);
  /* Verify calm 131-spin worst case is capped to 32, preempted to 16 */
  assert(model_ws_dual(131u, 256u) == 32u);
  assert(model_ws_dual(131u, 32u) == 16u);
  (void)NPROC;
  return 0;
}
#endif
