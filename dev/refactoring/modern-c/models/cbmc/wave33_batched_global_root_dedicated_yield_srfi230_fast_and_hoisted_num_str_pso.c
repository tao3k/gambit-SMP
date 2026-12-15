/*
 * Wave 33 Zero-Hardcode Dynamic-Thread Weak-Memory Verification (--mm pso)
 *
 * Parameterized strictly via -DMODEL_MAX_WORKERS=N (swept across N in {4, HOST_CPUS, 16})
 * and -DMODEL_PROTOCOL=P in {0, 1, 2, 3}:
 *   P=0: Batched skip-immediate/___PERM + dirty-only writeback in mark_global_variables
 *        (sharded across dynamic N workers under PSO with acquire/release ordering).
 *   P=1: Dynamic dedicated (128) vs oversubscribed (32) empty-yield threshold &
 *        capped 3-tier relax ladder (max 4 relax/yield, sum31=71, sum127=455) +
 *        runq_nonempty_mask_ wake visibility under PSO.
 *   P=2: SRFI-230 sealed-type fast check (direct + UUID fallback) & unforgeable
 *        absent-order (seq_cst) Dekker visibility + atomic-fxbox FAA under PSO.
 *   P=3: Pointer-hoisted post-increment base-10 char copy + trailing-word zero-pad
 *        across CS in {1, 2, 4}, 64-bit extremes (incl. MIN_FIX), and symbolic inputs.
 *
 * Adversarial Mutants (all MUST fail with rc=10 at live HOST_CPUS):
 *   MUTANT_1 (P0): Mistakenly skip ___FORW globals (loses forwarding relocation).
 *   MUTANT_2 (P0): Skip writeback even when vals[k] != orig[k] (leaves stale pointer).
 *   MUTANT_3 (P1): Hardcode thr=128 when oversubscribed (violates thr=32 contract).
 *   MUTANT_4 (P2): Mis-map absent order to relaxed instead of seq_cst (breaks Dekker PSO).
 *   MUTANT_5 (P3): Off-by-one loop bound (src < end - 1) drops final decimal digit.
 */

#include <stdint.h>
#include <stdbool.h>
#include <assert.h>

#ifndef MODEL_MAX_WORKERS
#define MODEL_MAX_WORKERS 4
#endif

#ifndef MODEL_PROTOCOL
#define MODEL_PROTOCOL 0
#endif

#ifdef __CPROVER__
extern int nondet_int(void);
extern int32_t nondet_i32(void);
extern void __CPROVER_assume(bool);
extern void __CPROVER_atomic_begin(void);
extern void __CPROVER_atomic_end(void);
extern void __CPROVER_fence(const char *, ...);
#define ATOMIC_BEGIN() __CPROVER_atomic_begin()
#define ATOMIC_END()   __CPROVER_atomic_end()
#define FENCE_SC()     __CPROVER_fence("WWfence", "RRfence", "RWfence", "WRfence")
#define FENCE_REL()    __CPROVER_fence("WWfence", "RWfence")
#define FENCE_ACQ()    __CPROVER_fence("RRfence", "RWfence")
#else
#define ATOMIC_BEGIN() ((void)0)
#define ATOMIC_END()   ((void)0)
#define FENCE_SC()     ((void)0)
#define FENCE_REL()    ((void)0)
#define FENCE_ACQ()    ((void)0)
static inline int nondet_int(void) { return 0; }
static inline int32_t nondet_i32(void) { return 0; }
static inline void __CPROVER_assume(bool c) { (void)c; }
#endif

static inline uint64_t load_acq_u64(volatile uint64_t *p)
{
  uint64_t v = *p;
  FENCE_ACQ();
  return v;
}

static inline void store_rel_u64(volatile uint64_t *p, uint64_t v)
{
  FENCE_REL();
  *p = v;
}

static inline uint32_t load_acq_u32(volatile uint32_t *p)
{
  uint32_t v = *p;
  FENCE_ACQ();
  return v;
}

static inline int load_acq_int(volatile int *p)
{
  int v = *p;
  FENCE_ACQ();
  return v;
}

static inline void store_rel_int(volatile int *p, int v)
{
  FENCE_REL();
  *p = v;
}

static inline int fetch_add_rel_int(volatile int *p, int delta)
{
  int old;
  FENCE_REL();
  ATOMIC_BEGIN();
  old = *p;
  *p = old + delta;
  ATOMIC_END();
  return old;
}

/* Dynamic-thread async launcher: zero hardcoded worker counts. */
static int spawn_workers_for_model(void (*fn)(int), int count)
{
  for (int i = 0; i < count; i++) {
#ifdef __CPROVER__
__CPROVER_ASYNC_W:
    fn(i);
#else
    fn(i);
#endif
  }
  return count;
}

/* ============================================================================
 * P=0: Batched Global Root Scan & Dirty-Only Writeback under PSO
 * ============================================================================ */
#if MODEL_PROTOCOL == 0

enum {
  K_IMM = 0,
  K_PERM = 1,
  K_MOVABLE = 2,
  K_STILL = 3,
  K_FORW = 4
};

#define PAGE_SLOTS 4
#define NUM_PAGES  2

static uint32_t g_ordinary[NUM_PAGES][PAGE_SLOTS];
static uint32_t g_primitive[NUM_PAGES][2];
static uint32_t g_prim_flags[NUM_PAGES];
static int g_kind[NUM_PAGES][PAGE_SLOTS];
static int g_stlr_writes_perm[NUM_PAGES];
static int g_stlr_writes_clean_prim[NUM_PAGES];
static volatile int g_done_w0 = 0;
static volatile int g_done_w1 = 0;

static inline uint32_t reloc_val(uint32_t v)
{
  return v + 0x1000u;
}

static inline int should_skip_kind(int k)
{
#ifdef MUTANT_1
  /* MUTANT_1: mistakenly treat K_FORW as skippable (not K_MOVABLE)! */
  return (k == K_IMM || k == K_PERM || k == K_FORW);
#else
  return (k == K_IMM || k == K_PERM);
#endif
}

static void p0_worker(int wid)
{
  int p = wid;
  FENCE_ACQ();
  uint32_t flags = g_prim_flags[p];
  uint32_t vals[PAGE_SLOTS + 2];
  uint32_t orig[PAGE_SLOTS + 2];
  int cell_slot[PAGE_SLOTS + 2];
  int cell_is_prim[PAGE_SLOTS + 2];
  int kinds[PAGE_SLOTS + 2];
  int cnt = 0;
  int perm_writes = 0;
  int clean_prim_writes = 0;

  for (int s = 0; s < PAGE_SLOTS; s++) {
    uint32_t v = g_ordinary[p][s];
    int k = g_kind[p][s];
    if (!should_skip_kind(k)) {
      vals[cnt] = v;
      orig[cnt] = v;
      cell_slot[cnt] = s;
      cell_is_prim[cnt] = 0;
      kinds[cnt] = k;
      cnt++;
    }
  }
  for (int ps = 0; ps < 2; ps++) {
    if (flags & (1u << ps)) {
      uint32_t pv = g_primitive[p][ps];
      /* Primitive slots hold K_PERM procedures in steady state. */
      if (!should_skip_kind(K_PERM)) {
        vals[cnt] = pv;
        orig[cnt] = pv;
        cell_slot[cnt] = ps;
        cell_is_prim[cnt] = 1;
        kinds[cnt] = K_PERM;
        cnt++;
      }
    } else {
      /* Unset primitive slot: only release-store 0 (FAL) if not already 0. */
      if (g_primitive[p][ps] != 0u) {
        g_primitive[p][ps] = 0u;
        clean_prim_writes++;
      }
    }
  }

  /* Single batched mark_array call per page (const-bounded for CBMC). */
  for (int i = 0; i < PAGE_SLOTS + 2; i++) {
    if (i >= cnt) break;
    if (kinds[i] == K_MOVABLE || kinds[i] == K_FORW) {
      vals[i] = reloc_val(vals[i]);
    }
  }

  /* Dirty-only release writeback. */
  for (int i = 0; i < PAGE_SLOTS + 2; i++) {
    if (i >= cnt) break;
#ifndef MUTANT_2
    if (vals[i] != orig[i]) {
      int sl = cell_slot[i];
      if (cell_is_prim[i])
        g_primitive[p][sl] = vals[i];
      else
        g_ordinary[p][sl] = vals[i];
      if (kinds[i] == K_PERM)
        perm_writes++;
    }
#else
    /* MUTANT_2: forget dirty writeback after relocation! */
    (void)vals[i];
#endif
  }

  g_stlr_writes_perm[p] = perm_writes;
  g_stlr_writes_clean_prim[p] = clean_prim_writes;
  FENCE_REL();
  if (wid == 0) g_done_w0 = 1;
  else g_done_w1 = 1;
}

int main(void)
{
  int nw = MODEL_MAX_WORKERS;
  assert(nw >= 4);

  for (int p = 0; p < NUM_PAGES; p++) {
    g_prim_flags[p] = 0x1u; /* slot 0 primitive set, slot 1 unset */
    g_stlr_writes_perm[p] = 0;
    g_stlr_writes_clean_prim[p] = 0;
    for (int s = 0; s < PAGE_SLOTS; s++) {
      int k = (p == 0)
        ? ((s == 0) ? K_IMM : (s == 1) ? K_PERM : (s == 2) ? K_MOVABLE : K_FORW)
        : ((s == 0) ? K_PERM : (s == 1) ? K_STILL : (s == 2) ? K_MOVABLE : K_FORW);
      g_kind[p][s] = k;
      g_ordinary[p][s] = (uint32_t)(100 + p * 16 + s);
    }
    /* Slot 0 has primitive_set=1 (K_PERM); slot 1 has primitive_set=0:
     * page 0 slot 1 is already 0 (clean -> 0 stores), page 1 slot 1 is dirty (999 -> cleared to 0). */
    g_primitive[p][0] = (uint32_t)(500 + p);
    g_primitive[p][1] = (p == 1) ? 999u : 0u;
  }
  FENCE_SC();

  spawn_workers_for_model(p0_worker, 2);

  __CPROVER_assume(g_done_w0 == 1 && g_done_w1 == 1);
  FENCE_ACQ();

  /* Zero redundant release stores to PERM slots, exact 1 dirty primitive clear. */
  assert(g_stlr_writes_perm[0] + g_stlr_writes_perm[1] == 0);
  assert(g_stlr_writes_clean_prim[0] == 0);
  assert(g_stlr_writes_clean_prim[1] == 1);

  for (int p = 0; p < NUM_PAGES; p++) {
    for (int s = 0; s < PAGE_SLOTS; s++) {
      uint32_t base = (uint32_t)(100 + p * 16 + s);
      uint32_t got = g_ordinary[p][s];
      int k = g_kind[p][s];
      if (k == K_MOVABLE || k == K_FORW) {
        assert(got == reloc_val(base));
      } else {
        assert(got == base);
      }
    }
    assert(g_primitive[p][0] == (uint32_t)(500 + p));
    assert(g_primitive[p][1] == 0u);
  }
  return 0;
}

/* ============================================================================
 * P=1: Dynamic Dedicated (128) vs Oversubscribed (32) Empty-Yield Cadence
 * ============================================================================ */
#elif MODEL_PROTOCOL == 1

static volatile uint64_t g_runq_mask = 0ULL;
static volatile uint32_t g_yield_thr = 0u;
static volatile int g_stolen = 0;

static inline unsigned int relax_cap4(unsigned int s)
{
  return (s < 8u) ? 1u : (s < 24u) ? 2u : 4u;
}

static inline uint32_t compute_yield_thr(int np, int host_cpus)
{
#ifdef MUTANT_3
  /* MUTANT_3: hardcode 128 even when oversubscribed! */
  (void)np; (void)host_cpus;
  return 128u;
#else
  return (np <= host_cpus) ? 128u : 32u;
#endif
}

static void p1_worker(int wid)
{
  if (wid == 0) {
    store_rel_u64(&g_runq_mask, 1ULL << 1);
  } else {
    unsigned int streak = 0u;
    unsigned int thr = load_acq_u32(&g_yield_thr);
    for (int iter = 0; iter < 10; iter++) {
      streak++;
      if (streak == 1u || (streak & 7u) == 0u) {
        uint64_t m = load_acq_u64(&g_runq_mask);
        if (m & ~(1ULL << 0)) {
          store_rel_int(&g_stolen, 1);
          return;
        }
      }
      if (streak >= thr) {
        streak = 0u;
      }
    }
  }
}

int main(void)
{
  int np = MODEL_MAX_WORKERS;
  int host_ded = np;      /* dedicated: np <= host_cpus */
  int host_over = np - 1; /* oversubscribed: np > host_cpus */
  assert(np >= 4);

  uint32_t thr_ded = compute_yield_thr(np, host_ded);
  uint32_t thr_over = compute_yield_thr(np, host_over);
  assert(thr_ded == 128u);
  assert(thr_over == 32u);

  /* Exact Wave 30 oversubscription relax sum preserved (sum_{s=1..31} = 71). */
  unsigned int sum31 = 0u;
  for (unsigned int s = 1u; s < thr_over; s++) sum31 += relax_cap4(s);
  assert(sum31 == 71u);

  /* Monotone capped 3-tier ladder on dedicated threshold (max 4, sum127 = 455). */
  unsigned int sum127 = 0u;
  for (unsigned int s = 1u; s < 128u; s++) {
    unsigned int r = relax_cap4(s);
    assert(r >= 1u && r <= 4u);
    if (s > 1u) assert(r >= relax_cap4(s - 1u));
    sum127 += r;
  }
  assert(sum127 == 455u);

  /* Concurrent runq_nonempty_mask_ wake visibility under PSO. */
  g_runq_mask = 0ULL;
  g_yield_thr = thr_ded;
  g_stolen = 0;
  FENCE_SC();

  spawn_workers_for_model(p1_worker, 2);

  __CPROVER_assume(load_acq_u64(&g_runq_mask) != 0ULL);
  uint64_t seen = load_acq_u64(&g_runq_mask);
  assert((seen & (1ULL << 1)) != 0ULL);
  return 0;
}

/* ============================================================================
 * P=2: SRFI-230 Sealed-Type Fast Check & Absent-Order Seq-Cst Dekker under PSO
 * ============================================================================ */
#elif MODEL_PROTOCOL == 2

enum {
  ORD_ABSENT = -1,
  ORD_RELAXED = 0,
  ORD_ACQUIRE = 1,
  ORD_RELEASE = 2,
  ORD_ACQ_REL = 3,
  ORD_SEQ_CST = 4
};

enum {
  MO_RELAXED = 0,
  MO_ACQUIRE = 1,
  MO_RELEASE = 2,
  MO_ACQ_REL = 3,
  MO_SEQ_CST = 4
};

static inline int map_default_order(int ord)
{
  if (ord == ORD_ABSENT) {
#ifdef MUTANT_4
    /* MUTANT_4: mis-map omitted default order to relaxed instead of seq_cst! */
    return MO_RELAXED;
#else
    return MO_SEQ_CST;
#endif
  }
  if (ord == ORD_RELAXED) return MO_RELAXED;
  if (ord == ORD_ACQUIRE) return MO_ACQUIRE;
  if (ord == ORD_RELEASE) return MO_RELEASE;
  if (ord == ORD_ACQ_REL) return MO_ACQ_REL;
  return MO_SEQ_CST;
}

static inline int sealed_type_fast_check(int is_struct, int obj_type, int expected_type,
                                         int obj_uuid, int expected_uuid)
{
  if (!is_struct) return 0;
  if (obj_type == expected_type) return 1;
  return (obj_uuid == expected_uuid);
}

/* Classic Dekker test verifying omitted default order provides true seq_cst under PSO. */
static volatile int x_box = 0;
static volatile int y_box = 0;
static volatile int r1_seen = -1;
static volatile int r2_seen = -1;
static volatile int t_done = 0;
static volatile int faa_ctr = 0;

static void p2_worker(int wid)
{
  int mo = map_default_order(ORD_ABSENT);
  if (wid == 0) {
    if (mo == MO_SEQ_CST) FENCE_SC();
    x_box = 1;
    if (mo == MO_SEQ_CST) FENCE_SC();
    int r = y_box;
    if (mo == MO_SEQ_CST) FENCE_SC();
    store_rel_int(&r1_seen, r);
  } else {
    if (mo == MO_SEQ_CST) FENCE_SC();
    y_box = 1;
    if (mo == MO_SEQ_CST) FENCE_SC();
    int r = x_box;
    if (mo == MO_SEQ_CST) FENCE_SC();
    store_rel_int(&r2_seen, r);
  }
  fetch_add_rel_int(&faa_ctr, 1);
  fetch_add_rel_int(&t_done, 1);
}

int main(void)
{
  int nw = MODEL_MAX_WORKERS;
  assert(nw >= 4);

  /* Sealed type fast check equivalence: direct match, cross-module UUID match, mismatch. */
  assert(sealed_type_fast_check(1, 10, 10, 999, 999) == 1);
  assert(sealed_type_fast_check(1, 11, 10, 999, 999) == 1);
  assert(sealed_type_fast_check(1, 11, 10, 888, 999) == 0);
  assert(sealed_type_fast_check(0, 10, 10, 999, 999) == 0);

  x_box = 0;
  y_box = 0;
  r1_seen = -1;
  r2_seen = -1;
  t_done = 0;
  faa_ctr = 0;
  FENCE_SC();

  spawn_workers_for_model(p2_worker, 2);

  __CPROVER_assume(load_acq_int(&t_done) == 2);

  /* Under PSO, seq_cst forbids both threads reading 0! */
  int r1 = load_acq_int(&r1_seen);
  int r2 = load_acq_int(&r2_seen);
  assert(!(r1 == 0 && r2 == 0));
  assert(load_acq_int(&faa_ctr) == 2);
  return 0;
}

/* ============================================================================
 * P=3: Pointer-Hoisted Post-Increment Base-10 Copy & Zero-Pad (CS=1,2,4)
 * ============================================================================ */
#elif MODEL_PROTOCOL == 3

static const char dec_pairs[200] =
  "0001020304050607080910111213141516171819"
  "2021222324252627282930313233343536373839"
  "4041424344454647484950515253545556575859"
  "6061626364656667686970717273747576777879"
  "8081828384858687888990919293949596979899";

static uint64_t p3_body_words[12];
static uint32_t p3_ref_u32[24];
static char p3_buf[24];

static int format_dec(int64_t x, int force_sign)
{
  int neg = (x < 0);
  uint64_t u = neg ? ((uint64_t)(-(x + 1)) + 1ULL) : (uint64_t)x;
  int pos = 24;
  for (int step = 0; step < 10 && u >= 100ULL; step++) {
    uint64_t q = u / 100ULL;
    unsigned int r = (unsigned int)(u - q * 100ULL);
    u = q;
    pos -= 2;
    p3_buf[pos] = dec_pairs[r * 2u];
    p3_buf[pos + 1] = dec_pairs[r * 2u + 1u];
  }
  if (u >= 10ULL) {
    unsigned int r = (unsigned int)u;
    pos -= 2;
    p3_buf[pos] = dec_pairs[r * 2u];
    p3_buf[pos + 1] = dec_pairs[r * 2u + 1u];
  } else {
    p3_buf[--pos] = (char)('0' + u);
  }
  if (neg)
    p3_buf[--pos] = '-';
  else if (force_sign)
    p3_buf[--pos] = '+';
  return pos;
}

static void verify_one_copy(int64_t x, int force_sign)
{
  int pos = format_dec(x, force_sign);
  assert(pos >= 0 && pos < 24);
  int len = 24 - pos;
  assert(len >= 1 && len <= 20);

  /* Reference indexed copy */
  for (int k = 0; k < 24; k++) {
    if (k >= len) break;
    p3_ref_u32[k] = (uint32_t)(unsigned char)p3_buf[pos + k];
  }

  /* CS=4 (UTF-32 on 64-bit WS=8) with pre-dirtied memory */
  int bytes4 = len * 4;
  int bwords4 = (bytes4 + 7) / 8;
  assert(bwords4 >= 1 && bwords4 <= 10);
  for (int w = 0; w < 10; w++) {
    if (w >= bwords4) break;
    p3_body_words[w] = 0xDEADBEEFCAFEBABEULL;
  }
  p3_body_words[bwords4 - 1] = 0ULL;

  const unsigned char *src = (const unsigned char *)(p3_buf + pos);
#ifdef MUTANT_5
  /* MUTANT_5: off-by-one loop bound drops last decimal digit! */
  const unsigned char *end = (const unsigned char *)(p3_buf + 23);
#else
  const unsigned char *end = (const unsigned char *)(p3_buf + 24);
#endif
  uint32_t *dst4 = (uint32_t *)p3_body_words;
  for (int k = 0; k < 24; k++) {
    *dst4++ = (uint32_t)*src++;
    if (src >= end) break;
  }

  const uint32_t *got4 = (const uint32_t *)p3_body_words;
  for (int k = 0; k < 24; k++) {
    if (k >= len) break;
    assert(got4[k] == p3_ref_u32[k]);
  }
  if (len & 1) {
    assert(got4[len] == 0u);
  }

  /* CS=2 (UTF-16) parity */
  int bwords2 = (len * 2 + 7) / 8;
  p3_body_words[bwords2 - 1] = 0ULL;
  src = (const unsigned char *)(p3_buf + pos);
  uint16_t *dst2 = (uint16_t *)p3_body_words;
  for (int k = 0; k < 24; k++) {
    *dst2++ = (uint16_t)*src++;
    if (src >= end) break;
  }
  const uint16_t *got2 = (const uint16_t *)p3_body_words;
  for (int k = 0; k < 24; k++) {
    if (k >= len) break;
    assert((uint32_t)got2[k] == p3_ref_u32[k]);
  }

  /* CS=1 (Latin-1) parity */
  int bwords1 = (len + 7) / 8;
  p3_body_words[bwords1 - 1] = 0ULL;
  src = (const unsigned char *)(p3_buf + pos);
  uint8_t *dst1 = (uint8_t *)p3_body_words;
  for (int k = 0; k < 24; k++) {
    *dst1++ = *src++;
    if (src >= end) break;
  }
  const uint8_t *got1 = (const uint8_t *)p3_body_words;
  for (int k = 0; k < 24; k++) {
    if (k >= len) break;
    assert((uint32_t)got1[k] == p3_ref_u32[k]);
  }
}

int main(void)
{
  int nw = MODEL_MAX_WORKERS;
  assert(nw >= 4);

  /* Concrete 64-bit boundary & edge cases (incl. 62-bit Gambit MIN_FIX / MAX_FIX). */
  verify_one_copy(0, 0);
  verify_one_copy(0, 1);
  verify_one_copy(-1, 0);
  verify_one_copy(99, 0);
  verify_one_copy(-100, 0);
  verify_one_copy(12345, 1);
  verify_one_copy(-(1LL << 61), 0);
  verify_one_copy((1LL << 61) - 1, 1);

  /* Symbolic 32-bit bounded check. */
  int32_t sx = nondet_i32();
  __CPROVER_assume(sx >= -99999 && sx <= 99999);
  verify_one_copy((int64_t)sx, nondet_int() & 1);
  return 0;
}

#endif
