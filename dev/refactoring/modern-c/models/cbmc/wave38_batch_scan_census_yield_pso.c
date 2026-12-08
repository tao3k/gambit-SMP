/*
 * wave38_batch_scan_census_yield_pso.c
 *
 * Parametric CBMC --mm pso concurrency & memory-ordering verification for Wave 38:
 *   PROFILE=0: P1 Complete-chunk word-batched atomic FETCH_OR (ldsetal) claim
 *              racing concurrent chunk-(k+1) boundary-word publish (ldsetl)
 *              AND an adversarial duplicate scanner.
 *   PROFILE=1: P1 Slow-path exact classification (mixed duplicate + ready word,
 *              plus UNPUBLISHED fatal-error detection).
 *   PROFILE=2: P2 Minor-GC census O(1) mature-skip front-cache + radix soundness
 *              and selective-evacuation / major-GC completeness.
 *   PROFILE=3: P3 Chase-Lev multi-thief storm retry (pt - t > 1) racing owner
 *              LIFO pop + bounded progressive idle-yield OS handoff.
 *
 * Adversarial Mutants (-DMUTANT=1..5, must ALL fail with rc=10 under --mm pso):
 *   MUTANT=1: Non-atomic read-modify-write on boundary scan word (loses chunk-(k+1) publish).
 *   MUTANT=2: Skip batch prev-state check (double-scans or misses UNPUBLISHED).
 *   MUTANT=3: Omit !msec->gc_evacuating check in census_array mature skip.
 *   MUTANT=4: Retry Chase-Lev steal on b - pt == 1 with relaxed bottom load (races owner pop).
 *   MUTANT=5: Unbounded spin in thread-yield! (never fires OS yield hint at threshold).
 *
 * Strictly zero pointer arguments to __CPROVER_ASYNC_* threads (all shared state
 * accessed directly via globals) and parametric over -DMODEL_MAX_WORKERS=N.
 */

#include <assert.h>
#include <stdint.h>
#include <stdbool.h>

#ifndef MODEL_MAX_WORKERS
#define MODEL_MAX_WORKERS 12
#endif

#ifndef PROFILE
#define PROFILE 0
#endif

#ifndef MUTANT
#define MUTANT 0
#endif

int nondet_int(void);
unsigned int nondet_uint(void);

#define GC_SCAN_UNPUBLISHED 0u
#define GC_SCAN_READY       1u
#define GC_SCAN_OWNED       2u
#define GC_SCAN_DONE        3u

/* --------------------------------------------------------------------------
 * PROFILE 0: P1 Word-Batched ldsetal + Concurrent Boundary Publish + Duplicate
 * -------------------------------------------------------------------------- */
#if PROFILE == 0

/* Shared 64-bit packed scan-map word spanning boundary of chunk k (slots 0, 1)
 * and chunk k+1 (slot 2). */
static uint64_t g_scan_word = 0u;
static int g_chunk_k_state = 0; /* 0=open, 1=complete, 2=scanning, 3=done */
static int g_scanned_count[3] = {0, 0, 0};
static int g_dup_scans = 0;
static int g_fatal_unpub = 0;
static int g_t1_done = 0;
static int g_t2_done = 0;
static int g_t3_done = 0;

static uint64_t atomic_fetch_or_u64(uint64_t mask) {
#if MUTANT == 1
  /* Non-atomic RMW: loses concurrent chunk-(k+1) publish bit under PSO! */
  uint64_t old = g_scan_word;
  g_scan_word = old | mask;
  return old;
#else
  __CPROVER_atomic_begin();
  uint64_t old = g_scan_word;
  g_scan_word = old | mask;
  __CPROVER_atomic_end();
  __CPROVER_fence("WWfence", "RRfence", "RWfence", "WRfence");
  return old;
#endif
}

static uint64_t atomic_fetch_or_publish_u64(uint64_t mask) {
  __CPROVER_atomic_begin();
  uint64_t old = g_scan_word;
  g_scan_word = old | mask;
  __CPROVER_atomic_end();
  __CPROVER_fence("WWfence", "RWfence");
  return old;
}

static void atomic_inc_scanned(int idx) {
  __CPROVER_atomic_begin();
  g_scanned_count[idx]++;
  __CPROVER_atomic_end();
}

static void atomic_inc_dup(void) {
  __CPROVER_atomic_begin();
  g_dup_scans++;
  __CPROVER_atomic_end();
}

/* Chunk k scanner (slots 0 and 1 batched into ONE ldsetal) */
static void worker_scan_chunk_k(void) {
  /* Acquire chunk k (1 -> 2) */
  int acquired = 0;
  __CPROVER_atomic_begin();
  if (g_chunk_k_state == 1) {
    g_chunk_k_state = 2;
    acquired = 1;
  }
  __CPROVER_atomic_end();
  __CPROVER_fence("RRfence", "RWfence");
  if (acquired) {
    uint64_t ready_mask = (1ULL << 0) | (1ULL << 2);
    uint64_t done_mask  = (2ULL << 0) | (2ULL << 2);
    uint64_t prev = atomic_fetch_or_u64(done_mask);
#if MUTANT == 2
    /* Mutant: ignore prev and blindly scan both slots -> races duplicate scanner! */
    atomic_inc_scanned(0);
    atomic_inc_scanned(1);
#else
    if ((prev & (ready_mask | done_mask)) == ready_mask) {
      atomic_inc_scanned(0);
      atomic_inc_scanned(1);
    } else {
      unsigned int st0 = (unsigned int)((prev >> 0) & 3u);
      unsigned int st1 = (unsigned int)((prev >> 2) & 3u);
      if (st0 == GC_SCAN_UNPUBLISHED) g_fatal_unpub = 1;
      else if (st0 == GC_SCAN_READY) atomic_inc_scanned(0);
      else atomic_inc_dup();

      if (st1 == GC_SCAN_UNPUBLISHED) g_fatal_unpub = 1;
      else if (st1 == GC_SCAN_READY) atomic_inc_scanned(1);
      else atomic_inc_dup();
    }
#endif
    __CPROVER_atomic_begin();
    g_chunk_k_state = 3;
    __CPROVER_atomic_end();
  }
  __CPROVER_atomic_begin();
  g_t1_done = 1;
  __CPROVER_atomic_end();
}

/* Owner concurrently publishing object 2 in chunk k+1 sharing g_scan_word! */
static void owner_publish_chunk_k1(void) {
  uint64_t prev = atomic_fetch_or_publish_u64((uint64_t)GC_SCAN_READY << 4);
  assert(((prev >> 4) & 3u) == GC_SCAN_UNPUBLISHED);
  __CPROVER_atomic_begin();
  g_t2_done = 1;
  __CPROVER_atomic_end();
}

/* Adversarial duplicate scanner racing single-object ldsetal on slot 0 */
static void adversarial_dup_scanner(void) {
  uint64_t prev = atomic_fetch_or_u64((uint64_t)2u << 0);
  unsigned int st0 = (unsigned int)((prev >> 0) & 3u);
  if (st0 == GC_SCAN_UNPUBLISHED) {
    g_fatal_unpub = 1;
  } else if (st0 == GC_SCAN_READY) {
    atomic_inc_scanned(0);
  } else {
    atomic_inc_dup();
  }
  __CPROVER_atomic_begin();
  g_t3_done = 1;
  __CPROVER_atomic_end();
}

int main(void) {
  assert(MODEL_MAX_WORKERS >= 1);
  /* Owner published slots 0 and 1 before sealing chunk k (0 -> 1) */
  g_scan_word = ((uint64_t)GC_SCAN_READY << 0) | ((uint64_t)GC_SCAN_READY << 2);
  __CPROVER_fence("WWfence", "RWfence");
  g_chunk_k_state = 1;
  __CPROVER_fence("WWfence", "RWfence");

__CPROVER_ASYNC_1:
  worker_scan_chunk_k();
__CPROVER_ASYNC_2:
  owner_publish_chunk_k1();
__CPROVER_ASYNC_3:
  adversarial_dup_scanner();

  __CPROVER_assume(g_t1_done && g_t2_done && g_t3_done);

  /* Every chunk-k object scanned EXACTLY ONCE despite concurrent duplicate race! */
  assert(g_fatal_unpub == 0);
  assert(g_scanned_count[0] == 1);
  assert(g_scanned_count[1] == 1);
  assert(g_dup_scans == 1);
  /* Chunk-k slots reached DONE and chunk-(k+1) slot 2 stayed READY! */
  assert(((g_scan_word >> 0) & 3u) == GC_SCAN_DONE);
  assert(((g_scan_word >> 2) & 3u) == GC_SCAN_DONE);
  assert(((g_scan_word >> 4) & 3u) == GC_SCAN_READY);
  return 0;
}

/* --------------------------------------------------------------------------
 * PROFILE 1: P1 Slow-Path Classification (Partial Duplicate & UNPUBLISHED)
 * -------------------------------------------------------------------------- */
#elif PROFILE == 1

static uint64_t g_word1 = 0u;

int main(void) {
  assert(MODEL_MAX_WORKERS >= 1);
  int case_sel = nondet_int();
  __CPROVER_assume(case_sel == 0 || case_sel == 1);

  uint64_t ready_mask = (1ULL << 0) | (1ULL << 2);
  uint64_t done_mask  = (2ULL << 0) | (2ULL << 2);

  if (case_sel == 0) {
    /* Case 0: slot 0 already DONE, slot 1 READY */
    g_word1 = ((uint64_t)GC_SCAN_DONE << 0) | ((uint64_t)GC_SCAN_READY << 2);
    uint64_t prev = g_word1;
    g_word1 |= done_mask;
    int fast = ((prev & (ready_mask | done_mask)) == ready_mask);
    assert(fast == 0);
    int sc0 = 0, sc1 = 0, dup = 0, fatal = 0;
    unsigned int st0 = (unsigned int)((prev >> 0) & 3u);
    unsigned int st1 = (unsigned int)((prev >> 2) & 3u);
    if (st0 == GC_SCAN_UNPUBLISHED) fatal = 1;
    else if (st0 == GC_SCAN_READY) sc0++;
    else dup++;
    if (st1 == GC_SCAN_UNPUBLISHED) fatal = 1;
    else if (st1 == GC_SCAN_READY) sc1++;
    else dup++;
    assert(fatal == 0 && sc0 == 0 && sc1 == 1 && dup == 1);
    assert(((g_word1 >> 0) & 3u) == GC_SCAN_DONE);
    assert(((g_word1 >> 2) & 3u) == GC_SCAN_DONE);
  } else {
    /* Case 1: slot 0 READY, slot 1 UNPUBLISHED -> MUST detect fatal! */
    g_word1 = ((uint64_t)GC_SCAN_READY << 0) | ((uint64_t)GC_SCAN_UNPUBLISHED << 2);
    uint64_t prev = g_word1;
    g_word1 |= done_mask;
    int fast = ((prev & (ready_mask | done_mask)) == ready_mask);
    assert(fast == 0);
    int fatal = 0;
    if (((prev >> 0) & 3u) == GC_SCAN_UNPUBLISHED ||
        ((prev >> 2) & 3u) == GC_SCAN_UNPUBLISHED)
      fatal = 1;
    assert(fatal == 1);
  }
  return 0;
}

/* --------------------------------------------------------------------------
 * PROFILE 2: P2 Minor-GC Census O(1) Mature-Skip Soundness & Completeness
 * -------------------------------------------------------------------------- */
#elif PROFILE == 2

typedef struct {
  uint64_t base;
  uint64_t active_offset;
  uint64_t gc_src_offset;
  int is_mature;
  int is_evacuating;
} ModelSection;

#define HALF_BYTES 4096ULL

static int unopt_skip(int is_minor, const ModelSection *s) {
  return (is_minor && s->is_mature && !s->is_evacuating);
}

static int fast_skip(int is_minor, uint64_t m_lo, uint64_t m_span,
                     uint64_t *mskip_lo, uint64_t census_lo,
                     uint64_t hdr, const ModelSection *radix_sec) {
  if (is_minor && m_span != 0) {
    if (*mskip_lo != 0 && hdr - *mskip_lo < HALF_BYTES)
      return 1;
    if (hdr - census_lo >= HALF_BYTES && hdr - m_lo < m_span) {
#if MUTANT == 3
      /* Mutant: forgets !radix_sec->is_evacuating check -> drops live evacuating obj! */
      if (radix_sec != 0) {
        *mskip_lo = radix_sec->base + radix_sec->active_offset;
        return 1;
      }
#else
      if (radix_sec != 0 && !radix_sec->is_evacuating) {
        *mskip_lo = radix_sec->base + radix_sec->active_offset;
        return 1;
      }
#endif
    }
  }
  return 0;
}

int main(void) {
  assert(MODEL_MAX_WORKERS >= 1);
  ModelSection secs[3] = {
    { 0x10000ULL, 0ULL, 0ULL, 1, 0 }, /* mature non-evacuating */
    { 0x20000ULL, 4096ULL, 4096ULL, 1, 1 }, /* mature evacuating */
    { 0x30000ULL, 0ULL, 0ULL, 0, 0 }  /* young */
  };
  int is_minor = nondet_int();
  __CPROVER_assume(is_minor == 0 || is_minor == 1);
  uint64_t m_lo = 0x10000ULL;
  uint64_t m_span = 0x20000ULL;
  uint64_t mskip_lo = 0ULL;
  uint64_t census_lo = secs[2].base;

  /* Verify 2 consecutive lookups (testing front-cache hit on 2nd lookup) */
  for (int step = 0; step < 2; step++) {
    int idx = nondet_int();
    __CPROVER_assume(idx >= 0 && idx < 3);
    uint64_t off = nondet_uint();
    __CPROVER_assume(off < HALF_BYTES);
    uint64_t hdr = secs[idx].base + secs[idx].active_offset + off;
    const ModelSection *radix_res = secs[idx].is_mature ? &secs[idx] : 0;

    int got = fast_skip(is_minor, m_lo, m_span, &mskip_lo, census_lo, hdr, radix_res);
    int expected = unopt_skip(is_minor, &secs[idx]);
    assert(got == expected);
  }
  return 0;
}

/* --------------------------------------------------------------------------
 * PROFILE 3: P3 Chase-Lev Multi-Thief Retry + Bounded Progressive Yield
 * -------------------------------------------------------------------------- */
#elif PROFILE == 3

#define DQ_CAP 4
#define DQ_MASK 3

static int g_slots[DQ_CAP];
static int g_top = 0;
static int g_bottom = 0;
static int g_claimed[3] = {0, 0, 0};
static int g_owner_done = 0;
static int g_thief1_done = 0;
static int g_thief2_done = 0;

static void record_claim(int item) {
  assert(item >= 0 && item < 3);
  __CPROVER_atomic_begin();
  g_claimed[item]++;
  __CPROVER_atomic_end();
}

static int owner_try_pop(void) {
  int b = g_bottom - 1;
  g_bottom = b;
#if MUTANT != 4
  __CPROVER_fence("WWfence", "RRfence", "RWfence", "WRfence");
#endif
  int t = g_top;
  if (t <= b) {
    int val = g_slots[b & DQ_MASK];
    if (t == b) {
      int won = 0;
      __CPROVER_atomic_begin();
      if (g_top == t) { g_top = t + 1; won = 1; }
      __CPROVER_atomic_end();
      __CPROVER_fence("WWfence", "RRfence", "RWfence", "WRfence");
      g_bottom = b + 1;
      return won ? val : -1;
    }
    return val;
  } else {
    g_bottom = b + 1;
    return -1;
  }
}

static int thief_try_steal(void) {
  for (int attempt = 0; attempt < 3; attempt++) {
    int t = g_top;
#if MUTANT == 4
    /* Mutant: omits SEQ_CST fence between load(top) and load(bottom) and
     * retries even when b - pt == 1 -> races owner pop on last element! */
    int b = g_bottom;
    if (t >= b) return -1;
    int val = g_slots[t & DQ_MASK];
    int prev;
    __CPROVER_atomic_begin();
    prev = g_top;
    if (prev == t) g_top = t + 1;
    __CPROVER_atomic_end();
    if (prev == t) return val;
#else
    __CPROVER_fence("RRfence", "RWfence", "WRfence", "WWfence");
    int b = g_bottom;
    __CPROVER_fence("RRfence");
    if (t >= b) return -1;
    int val = g_slots[t & DQ_MASK];
    int prev;
    __CPROVER_atomic_begin();
    prev = g_top;
    if (prev == t) g_top = t + 1;
    __CPROVER_atomic_end();
    __CPROVER_fence("WWfence", "RRfence", "RWfence", "WRfence");
    if (prev == t) return val;
    /* P3 multi-thief storm retry: retry on pt - t >= 1 whenever b - prev > 1 */
    if (prev >= b || (b - prev) <= 1) return -1;
#endif
  }
  return -1;
}

static void thread_owner(void) {
  int v = owner_try_pop();
  if (v >= 0) record_claim(v);
  __CPROVER_atomic_begin();
  g_owner_done = 1;
  __CPROVER_atomic_end();
}

static void thread_thief1(void) {
  int v = thief_try_steal();
  if (v >= 0) record_claim(v);
  __CPROVER_atomic_begin();
  g_thief1_done = 1;
  __CPROVER_atomic_end();
}

static void thread_thief2(void) {
  int v = thief_try_steal();
  if (v >= 0) record_claim(v);
  __CPROVER_atomic_begin();
  g_thief2_done = 1;
  __CPROVER_atomic_end();
}

/* Verify P3 progressive idle-yield OS handoff invariant parametrically */
static void verify_progressive_yield(void) {
  int np = nondet_int();
  int host_cpus = MODEL_MAX_WORKERS;
  __CPROVER_assume(np >= 1 && np <= MODEL_MAX_WORKERS * 2);
  unsigned int thr = (np <= host_cpus) ? 256u : 32u;
  unsigned int streak = thr - 1u;
  unsigned int s = ++streak;
  int os_yielded = 0;
#if MUTANT == 5
  /* Mutant: unbounded userspace spin, never hands off to OS */
  (void)s;
  (void)thr;
#else
  if (s >= thr) {
    streak = 0u;
    os_yielded = 1;
  }
#endif
  assert(os_yielded == 1);
  assert(streak == 0u);
}

int main(void) {
  assert(MODEL_MAX_WORKERS >= 1);
  verify_progressive_yield();

  /* Push 2 items (0, 1) so owner + 2 thieves contend heavily */
  g_slots[0] = 0;
  g_slots[1] = 1;
  g_top = 0;
  g_bottom = 2;
  __CPROVER_fence("WWfence", "RWfence");

__CPROVER_ASYNC_1:
  thread_owner();
__CPROVER_ASYNC_2:
  thread_thief1();
__CPROVER_ASYNC_3:
  thread_thief2();

  __CPROVER_assume(g_owner_done && g_thief1_done && g_thief2_done);

  /* Strict mutual exclusion: no item ever claimed twice! */
  assert(g_claimed[0] <= 1);
  assert(g_claimed[1] <= 1);
  /* Every claimed item + remaining items equals total pushed (2): zero lost items! */
  int remaining = (g_bottom > g_top) ? (g_bottom - g_top) : 0;
  assert(g_claimed[0] + g_claimed[1] + remaining == 2);
  return 0;
}

#endif
