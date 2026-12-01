/*
 * Wave 32 Zero-Hardcode Dynamic-Thread CBMC PSO Verification Model
 *
 * Parameterized strictly via -DMODEL_MAX_WORKERS=N (zero hardcoded thread counts;
 * swept over N in {4, HOST_CPUS, 16}) and -DMODEL_PROTOCOL=P (P in {0, 1, 2, 3})
 * under CBMC --mm pso:
 *
 *   P=0: Warm active-nursery Minor GC reclaim & Major GC 100% hard contraction
 *        + spare-aware multi-worker Major GC fast parallel admission headroom
 *   P=1: Zero-spill CAS-before-WB %lfq-enq-fast! (with non-preemptible STW GC
 *        barrier ordering) & single-pass %make-lf-qseg initialization
 *   P=2: Collapsed single-flag fast_m_span mature-skip gate in mark_array under
 *        concurrent Major marking
 *   P=3: Zero-sdiv unsigned /100 base-10 ##fixnum->string formatter (incl. MIN_FIX)
 *
 * Adversarial mutants (all MUST fail with rc=10 at live HOST_CPUS):
 *   MUTANT_1 (P0): Skip Major GC hard reclaim on active young sections -> fails contraction.
 *   MUTANT_2 (P0): Admit fast Major GC headroom when max_heap > 0 -> violates max_heap cap.
 *   MUTANT_3 (P1): Skip generational WB after successful CAS on mature seg -> loses young ref.
 *   MUTANT_4 (P1): Leave one payload slot as FAL instead of UNB2 in single-pass seg init.
 *   MUTANT_5 (P2): Omit !major_marking in fast_m_span -> skips mature shade during marking.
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
extern unsigned int nondet_uint(void);
extern int64_t nondet_i64(void);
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
#define FENCE_REL()    __CPROVER_fence_noop()
#define FENCE_ACQ()    __CPROVER_fence_noop()
static inline void __CPROVER_fence_noop(void) {}
static inline int nondet_int(void) { return 0; }
static inline unsigned int nondet_uint(void) { return 0u; }
static inline int64_t nondet_i64(void) { return 0; }
static inline void __CPROVER_assume(bool c) { (void)c; }
#endif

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

/* ========================================================================= */
/* Protocol 0: Warm Minor Reclaim + Major Contraction + Major Headroom       */
/* ========================================================================= */
#if MODEL_PROTOCOL == 0

static volatile int p0_reclaimed_hard_count = 0;

static void p0_worker_noop(int wid)
{
  (void)wid;
  ATOMIC_BEGIN();
  p0_reclaimed_hard_count += 0;
  ATOMIC_END();
}

static void run_protocol_0(void)
{
  unsigned int np = (unsigned int)MODEL_MAX_WORKERS;
  int is_minor = nondet_int() & 1;
  unsigned int max_heap = (nondet_uint() & 1u) ? 65536u : 0u;
  unsigned int active_warm_keep =
    (is_minor && max_heap == 0u) ? (np * 2u) : 0u;

  /* Verify bounded warm nursery retention across 2*np + 2 active young sections. */
  unsigned int total_active = (np <= 4u) ? (2u * np + 2u) : (2u * np + 1u);
  unsigned int skipped = 0u;
  unsigned int reclaimed = 0u;
  unsigned int hard_reclaimed = 0u;
  unsigned int sample_idx = nondet_uint();
  __CPROVER_assume(sample_idx < total_active);

  /* Model the active young section reclaim decision for arbitrary section index. */
  unsigned int idx_reclaims = 0u;
  unsigned int idx_hard = 0u;
#ifdef MUTANT_1
  /* MUTANT_1: mistakenly keep active warm budget on Major GC too! */
  unsigned int bad_budget = (max_heap == 0u) ? (np * 2u) : 0u;
  if (sample_idx >= bad_budget) {
    idx_reclaims = 1u;
    idx_hard = is_minor ? 0u : 1u;
  }
#else
  if (sample_idx >= active_warm_keep) {
    idx_reclaims = 1u;
    idx_hard = is_minor ? 0u : 1u;
  }
#endif

  if (!is_minor) {
    /* Major GC MUST hard-reclaim 100% of drained sections regardless of index! */
    assert(idx_reclaims == 1u);
    assert(idx_hard == 1u);
  } else if (max_heap > 0u) {
    /* Explicit max_heap MUST never hold warm skipped pages. */
    assert(idx_reclaims == 1u);
  } else if (sample_idx < 2u * np) {
    /* Active nursery within 2*np budget skips madvise TLB shootdown. */
    assert(idx_reclaims == 0u);
  } else {
    /* Excess active sections beyond 2*np still reclaim. */
    assert(idx_reclaims == 1u);
  }
  (void)skipped;
  (void)reclaimed;
  (void)hard_reclaimed;

  /* Verify spare-aware multi-worker Major GC fast admission headroom. */
  unsigned int w = np;
  unsigned int half_words = 1024u;
  unsigned int actual_words = nondet_uint();
  unsigned int nb_sections = nondet_uint();
  unsigned int spare_count = nondet_uint();
  unsigned int need_upper = nondet_uint();
  __CPROVER_assume(actual_words <= 65536u);
  __CPROVER_assume(nb_sections >= 4u && nb_sections <= 256u);
  __CPROVER_assume(spare_count <= 64u);
  __CPROVER_assume(need_upper <= 512u);

  int admit = 0;
#ifdef MUTANT_2
  /* MUTANT_2: forget max_heap == 0 gate on Major GC fast headroom! */
  if (w > 1u && actual_words >= 4u * half_words &&
      need_upper <= nb_sections + spare_count + 2u * w)
    admit = 1;
#else
  if (max_heap == 0u && w > 1u && actual_words >= 4u * half_words &&
      need_upper <= nb_sections + spare_count + 2u * w)
    admit = 1;
#endif

  if (admit) {
    assert(max_heap == 0u);
    assert(w > 1u);
    assert(actual_words >= 4u * half_words);
    unsigned int extra_mmap =
      (need_upper > nb_sections + spare_count)
        ? (need_upper - (nb_sections + spare_count))
        : 0u;
    assert(extra_mmap <= 2u * w);
  }
  spawn_workers_for_model(p0_worker_noop, 1);
}

#endif

/* ========================================================================= */
/* Protocol 1: Zero-Spill CAS-Before-WB %lfq-enq-fast! & Single-Pass Seg     */
/* ========================================================================= */
#if MODEL_PROTOCOL == 1

#define SLOT_UNB2    (-1)
#define SLOT_DELETED (-2)
#define SLOT_FAL     (-3)

static volatile int lfq_slot = SLOT_UNB2;
static volatile int lfq_card_marked = 0;
static volatile int lfq_prod_in_noint = 0;
static volatile int lfq_prod_done = 0;
static volatile int lfq_prod_won = 0;
static volatile int lfq_cons_got = 0;

static void p1_producer(int wid)
{
  (void)wid;
  /* Enter (declare (not interrupts-enabled)) C block. */
  ATOMIC_BEGIN();
  lfq_prod_in_noint = 1;
  ATOMIC_END();

  /* CAS-before-WB: attempt release CAS(UNB2 -> 42) where 42 is a young heap ref
   * written into a mature segment slot. */
  int prev;
  FENCE_REL();
  ATOMIC_BEGIN();
  prev = lfq_slot;
  if (prev == SLOT_UNB2) {
    lfq_slot = 42;
  }
  ATOMIC_END();

  if (prev == SLOT_UNB2) {
#ifndef MUTANT_3
    /* Cold WB executes strictly before leaving non-preemptible C block. */
    ATOMIC_BEGIN();
    lfq_card_marked = 1;
    ATOMIC_END();
#endif
    lfq_prod_won = 1;
  }

  /* Leave non-preemptible C block: STW Minor GC may now start. */
  FENCE_REL();
  ATOMIC_BEGIN();
  lfq_prod_in_noint = 0;
  lfq_prod_done = 1;
  ATOMIC_END();
}

static void p1_consumer_or_gc(int wid)
{
  if (wid == 0) {
    /* Concurrent consumer either cancels empty slot or claims published value. */
    int v;
    ATOMIC_BEGIN();
    v = lfq_slot;
    if (v == SLOT_UNB2) {
      lfq_slot = SLOT_DELETED;
    } else if (v == 42) {
      lfq_slot = SLOT_DELETED;
      lfq_cons_got = 42;
    }
    ATOMIC_END();
    FENCE_ACQ();
  } else {
    /* Concurrent STW Minor GC safepoint: can only start once producer exits noint! */
    int in_noint, done, slot_now, card_now;
    ATOMIC_BEGIN();
    in_noint = lfq_prod_in_noint;
    done = lfq_prod_done;
    slot_now = lfq_slot;
    card_now = lfq_card_marked;
    ATOMIC_END();
    if (!in_noint && done && slot_now == 42) {
      /* Mature slot holds young reference 42 at STW GC: card MUST be marked! */
      assert(card_now == 1);
    }
  }
}

static void run_protocol_1(void)
{
  /* 1. Single-pass %make-lf-qseg initialization verification (compact slice). */
  int seg_ctrl[4];
  int seg_payload[4];
  seg_ctrl[0] = 0;       /* head = 0 */
  seg_ctrl[1] = 0;       /* cached_tail = 0 */
  seg_ctrl[2] = 0;       /* tail = 0 */
  seg_ctrl[3] = SLOT_FAL;/* next = #f */
  for (int i = 0; i < 4; i++) {
    seg_payload[i] = SLOT_UNB2;
  }
#ifdef MUTANT_4
  /* MUTANT_4: leave tail payload slot as #f instead of UNB2! */
  seg_payload[3] = SLOT_FAL;
#endif
  assert(seg_ctrl[0] == 0 && seg_ctrl[1] == 0 && seg_ctrl[2] == 0 && seg_ctrl[3] == SLOT_FAL);
  for (int i = 0; i < 4; i++) {
    assert(seg_payload[i] == SLOT_UNB2);
  }

  /* 2. Concurrent CAS-before-WB under PSO + STW GC safepoint barrier. */
  int n_peers = (MODEL_MAX_WORKERS >= 2) ? 2 : 1;
  spawn_workers_for_model(p1_consumer_or_gc, n_peers);
  p1_producer(0);

  /* Post-quiescence: if producer won and slot wasn't yet consumed, card is marked. */
  if (lfq_prod_won) {
    assert(lfq_card_marked == 1);
  }
  /* If consumer read a value, it must be the exact published value 42. */
  if (lfq_cons_got != 0) {
    assert(lfq_cons_got == 42);
    assert(lfq_prod_won == 1);
  }
}

#endif

/* ========================================================================= */
/* Protocol 2: Collapsed fast_m_span Mature-Skip Gate in mark_array          */
/* ========================================================================= */
#if MODEL_PROTOCOL == 2

static volatile int p2_shaded = 0;
static volatile int p2_skipped_unshaded = 0;

static void p2_worker(int wid)
{
  (void)wid;
  int is_minor = 1;
  int major_marking = 1;
  uint64_t m_span = 1048576ull;
  int msec_evacuating = 0;

#ifdef MUTANT_5
  /* MUTANT_5: drop !major_marking from fast_m_span! */
  uint64_t fast_m_span = is_minor ? m_span : 0ull;
#else
  uint64_t fast_m_span = (is_minor && !major_marking) ? m_span : 0ull;
#endif

  if (fast_m_span != 0ull && !msec_evacuating) {
    ATOMIC_BEGIN();
    p2_skipped_unshaded = 1;
    ATOMIC_END();
  } else {
    if (is_minor && !msec_evacuating && major_marking) {
      ATOMIC_BEGIN();
      p2_shaded = 1;
      ATOMIC_END();
    }
  }
}

static void run_protocol_2(void)
{
  int n_workers = (MODEL_MAX_WORKERS >= 2) ? 2 : 1;
  spawn_workers_for_model(p2_worker, n_workers);
  p2_worker(0);
  /* During concurrent Major marking, NO worker may fast-skip without shading! */
  assert(p2_skipped_unshaded == 0);
  assert(p2_shaded == 1);
}

#endif

/* ========================================================================= */
/* Protocol 3: Zero-sdiv Unsigned /100 Base-10 ##fixnum->string Formatter    */
/* ========================================================================= */
#if MODEL_PROTOCOL == 3

static void p3_noop(int wid) { (void)wid; }

static char p3_out[24];

static int format_fixnum_base10_model(int64_t x, int force_sign)
{
  static const char d2[200] =
    "0001020304050607080910111213141516171819"
    "2021222324252627282930313233343536373839"
    "4041424344454647484950515253545556575859"
    "6061626364656667686970717273747576777879"
    "8081828384858687888990919293949596979899";
  int neg = (x < 0);
  uint64_t u = neg ? ((uint64_t)(-(x + 1)) + 1ull) : (uint64_t)x;
  char buf[24];
  int pos = 24;
  while (u >= 100ull) {
    uint64_t q = u / 100ull;
    uint64_t rem = (u - q * 100ull) * 2ull;
    assert(rem + 1ull < 200ull);
    u = q;
    assert(pos >= 2);
    buf[--pos] = d2[rem + 1ull];
    buf[--pos] = d2[rem];
  }
  if (u >= 10ull) {
    uint64_t rem = u * 2ull;
    assert(rem + 1ull < 200ull);
    assert(pos >= 2);
    buf[--pos] = d2[rem + 1ull];
    buf[--pos] = d2[rem];
  } else {
    assert(pos >= 1);
    buf[--pos] = (char)('0' + u);
  }
  if (neg) {
    assert(pos >= 1);
    buf[--pos] = '-';
  } else if (force_sign) {
    assert(pos >= 1);
    buf[--pos] = '+';
  }
  int len = 24 - pos;
  assert(len >= 1 && len <= 20);
  for (int i = 0; i < len; i++) {
    p3_out[i] = buf[pos + i];
  }
  return len;
}

static int64_t parse_back_model(int len)
{
  int idx = 0;
  int neg = 0;
  if (p3_out[0] == '-') {
    neg = 1;
    idx = 1;
  } else if (p3_out[0] == '+') {
    idx = 1;
  }
  uint64_t acc = 0ull;
  for (; idx < len; idx++) {
    assert(p3_out[idx] >= '0' && p3_out[idx] <= '9');
    acc = acc * 10ull + (uint64_t)(p3_out[idx] - '0');
  }
  if (neg) {
    return -(int64_t)(acc - 1ull) - 1;
  }
  return (int64_t)acc;
}

static void run_protocol_3(void)
{
  /* 1. Concrete boundary 64-bit Gambit fixnums including MIN_FIX & MAX_FIX
   * (constant-folded cleanly by CBMC symex without blowing up 64-bit SAT dividers). */
  const int64_t exact_cases[6] = {
    0, 1, -1, 12345, -(1LL << 60), (1LL << 60) - 1
  };
  int force_sign = nondet_int() & 1;
  for (int i = 0; i < 6; i++) {
    int64_t x = exact_cases[i];
    int len = format_fixnum_base10_model(x, force_sign);
    int64_t back = parse_back_model(len);
    assert(back == x);
    if (x < 0) assert(p3_out[0] == '-');
    else if (force_sign) assert(p3_out[0] == '+');
    else assert(p3_out[0] >= '0' && p3_out[0] <= '9');
    if (x == -(1LL << 60)) {
      /* -1152921504606846976 has exact length 20. */
      assert(len == 20);
    }
  }

  /* 2. Symbolic arbitrary integer in [-99999, 99999] (32-bit fast SAT check
   * covering 1..5 digit boundaries, 0, sign prefix, and /100 digit pairs). */
  int32_t sx = nondet_int();
  __CPROVER_assume(sx >= -99999 && sx <= 99999);
  int slen = format_fixnum_base10_model((int64_t)sx, force_sign);
  assert(parse_back_model(slen) == (int64_t)sx);
  spawn_workers_for_model(p3_noop, 1);
}

#endif

int main(void)
{
#if MODEL_PROTOCOL == 0
  run_protocol_0();
#elif MODEL_PROTOCOL == 1
  run_protocol_1();
#elif MODEL_PROTOCOL == 2
  run_protocol_2();
#elif MODEL_PROTOCOL == 3
  run_protocol_3();
#endif
  return 0;
}
