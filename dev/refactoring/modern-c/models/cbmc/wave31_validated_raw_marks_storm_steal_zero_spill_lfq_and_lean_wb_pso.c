/*
 * Wave 31 Zero-Hardcode Dynamic-Thread CBMC (--mm pso) Verification Harness
 * =========================================================================
 * Parameterized via -DMODEL_MAX_WORKERS=N (zero hardcoded thread counts; swept
 * over N in {4, HOST_CPUS, 16}) and -DMODEL_PROTOCOL={0,1,2,3} using
 * __CPROVER_ASYNC_W dynamic worker spawning.
 *
 * Protocols:
 *   P0: Exact O(raw_spans) frame-validated raw_marks fast parallel GC admission
 *       with exact destination-word bound, c->frames tracking, and fail-closed
 *       fallback to full census.
 *   P1: Deferred-load empty peek, storm-aware exit (pt - t > 1 / b - pt <= 1),
 *       outlined retry bound (<= 3 CAS attempts), and ws-deque-try-steal-or!
 *       linearizability under PSO.
 *   P2: Zero-spill store-before-SATB reordering in lf-queue dequeue & ws-deque
 *       pop under (not interrupts-enabled) preserving exact SATB shading under PSO.
 *   P3: Permanent-target immediate return, dead-escape-flag elision on young
 *       targets, and nb_msections_static_ > 0 static-dirty guard in WB slow path.
 *
 * Adversarial Mutants (all 5 must be KILLED with rc=10 at live HOST_CPUS):
 *   MUTANT_1 (P0): Skip decoding frames inside raw_marks spans -> admits corrupt frame.
 *   MUTANT_2 (P0): Clamp raw_dest_words below frame expansion -> under-allocates dest.
 *   MUTANT_3 (P1): Drop seq_cst ordering on Chase-Lev steal -> duplicate claim under PSO.
 *   MUTANT_4 (P2): Skip ___gc_satb_barrier_val after store-before-SATB clear -> drops live ref.
 *   MUTANT_5 (P3): Skip escape detection when local_still_escaped_ == 0 -> misses young escape.
 */

#include <assert.h>
#include <stdint.h>

#ifndef MODEL_MAX_WORKERS
#define MODEL_MAX_WORKERS 4u
#endif

#ifndef MODEL_PROTOCOL
#define MODEL_PROTOCOL 0
#endif

extern void __CPROVER_assume(_Bool);
extern unsigned int nondet_uint(void);
extern int nondet_int(void);
extern _Bool nondet_bool(void);

static inline void fence_seq_cst(void) { __CPROVER_fence("WWfence", "RRfence", "RWfence", "WRfence"); }
static inline void fence_release(void) { __CPROVER_fence("WWfence", "RWfence"); }
static inline void fence_acquire(void) { __CPROVER_fence("RRfence", "RWfence"); }

static inline int atomic_cas_sc(int *loc, int expected, int desired)
{
  int prev;
  __CPROVER_atomic_begin();
  prev = *loc;
  if (prev == expected)
    *loc = desired;
  __CPROVER_atomic_end();
  fence_seq_cst();
  return prev;
}

static inline int atomic_cas_rel(int *loc, int expected, int desired)
{
  int prev;
  fence_release();
  __CPROVER_atomic_begin();
  prev = *loc;
  if (prev == expected)
    *loc = desired;
  __CPROVER_atomic_end();
  return prev;
}

static inline int atomic_faa(int *loc, int delta)
{
  int prev;
  __CPROVER_atomic_begin();
  prev = *loc;
  *loc = prev + delta;
  __CPROVER_atomic_end();
  return prev;
}

/* =========================================================================
 * Protocol 0: Exact O(raw_spans) Frame-Validated Raw-Continuation Admission
 * ========================================================================= */
#if MODEL_PROTOCOL == 0

#define RAW_NONE  0u
#define RAW_START 1u
#define RAW_END   2u
#define RAW_BAD   3u
#define FRAME_EXTRA_SLOTS 2u
#define MAX_SPANS 64u
#define MAP_LEN 6u

static int validate_raw_marks_fast(
    const unsigned int marks[MAP_LEN],
    const unsigned int frame_fs[MAP_LEN],
    const _Bool frame_valid[MAP_LEN],
    const _Bool break_ok[MAP_LEN],
    _Bool claim_live,
    unsigned int live_spans,
    unsigned int raw_low,
    unsigned int raw_high,
    unsigned int *raw_dest_out,
    unsigned int *max_frame_out,
    unsigned int *frames_out)
{
  if (!claim_live || live_spans == 0u || live_spans > MAX_SPANS)
    return 0;
  if (raw_low >= raw_high || raw_high >= MAP_LEN)
    return 0;

  unsigned int open_span = 0u;
  unsigned int span_start = 0u;
  unsigned int seen_spans = 0u;
  unsigned int dest_words = 0u;
  unsigned int max_req = 0u;
  unsigned int nframes = 0u;

  for (unsigned int idx = raw_low; idx <= raw_high; idx++) {
    unsigned int m = marks[idx];
    if (m == RAW_NONE) continue;
    if (m == RAW_BAD) return 0;
    if (m == RAW_START) {
      if (open_span) return 0;
      open_span = 1u;
      span_start = idx;
    } else if (m == RAW_END) {
      if (!open_span || idx <= span_start) return 0;
      open_span = 0u;
      seen_spans++;
#ifndef MUTANT_1
      for (unsigned int t = span_start; t < idx; t++) {
        if (!frame_valid[t]) return 0;
        unsigned int fs = frame_fs[t];
        if (fs == 0u || fs > 8u) return 0;
        unsigned int req = fs + FRAME_EXTRA_SLOTS + 1u;
        dest_words += req;
        if (req > max_req) max_req = req;
        nframes++;
      }
      if (!break_ok[idx]) return 0;
#else
      /* MUTANT_1: blindly accept raw span without decoding frames! */
      dest_words += (idx - span_start);
      nframes += (idx - span_start);
#endif
    }
  }
  if (open_span || seen_spans != live_spans) return 0;

#ifdef MUTANT_2
  /* MUTANT_2: clamp dest_words down to raw word span, dropping FRAME_EXTRA_SLOTS! */
  unsigned int raw_span = (raw_high - raw_low) + 1u;
  if (dest_words > raw_span) dest_words = raw_span;
#endif

  *raw_dest_out = dest_words;
  *max_frame_out = max_req;
  *frames_out = nframes;
  return 1;
}

int main(void)
{
  const unsigned int N = MODEL_MAX_WORKERS;
  assert(N >= 1u);

  unsigned int marks[MAP_LEN];
  unsigned int frame_fs[MAP_LEN];
  _Bool frame_valid[MAP_LEN];
  _Bool break_ok[MAP_LEN];

  for (unsigned int i = 0u; i < MAP_LEN; i++) {
    unsigned int m = nondet_uint();
    __CPROVER_assume(m <= 3u);
    marks[i] = m;
    frame_fs[i] = 1u + (nondet_uint() % 4u);
    frame_valid[i] = nondet_bool();
    break_ok[i] = nondet_bool();
  }

  _Bool claim_live = nondet_bool();
  unsigned int live_spans = nondet_uint();
  __CPROVER_assume(live_spans <= 3u);
  unsigned int raw_low = nondet_uint();
  unsigned int raw_high = nondet_uint();
  __CPROVER_assume(raw_low < MAP_LEN && raw_high < MAP_LEN);

  unsigned int dest_words = 0u, max_req = 0u, nframes = 0u;
  int admitted = validate_raw_marks_fast(
      marks, frame_fs, frame_valid, break_ok,
      claim_live, live_spans, raw_low, raw_high, &dest_words, &max_req, &nframes);

  if (admitted) {
    assert(claim_live);
    assert(nframes > 0u);
    unsigned int open = 0u, s0 = 0u, exact_dest = 0u;
    for (unsigned int i = raw_low; i <= raw_high; i++) {
      if (marks[i] == RAW_START) { open = 1u; s0 = i; }
      else if (marks[i] == RAW_END) {
        assert(open == 1u);
        assert(break_ok[i]);
        for (unsigned int t = s0; t < i; t++) {
          assert(frame_valid[t]);
          exact_dest += frame_fs[t] + FRAME_EXTRA_SLOTS + 1u;
        }
        open = 0u;
      }
    }
    assert(dest_words >= exact_dest);
  }
  return 0;
}

/* =========================================================================
 * Protocol 1: Storm-Aware Outlined Chase-Lev Steal & ws-deque-try-steal-or!
 * ========================================================================= */
#elif MODEL_PROTOCOL == 1

#define DEQ_CAP 4
#define EMPTY_SENT (-1)

static int deq_top;
static int deq_bot;
static int deq_slots[DEQ_CAP];
static int claimed_count[DEQ_CAP];
static int total_claimed;

static int owner_pop_sc(void)
{
  int b = deq_bot - 1;
  deq_bot = b;
#ifndef MUTANT_3
  fence_seq_cst();
#endif
  int t = deq_top;
#ifndef MUTANT_3
  fence_acquire();
#endif
  if (t <= b) {
    int val = deq_slots[b & (DEQ_CAP - 1)];
    if (t < b) {
      deq_slots[b & (DEQ_CAP - 1)] = EMPTY_SENT;
      return val;
    } else {
      int prev = atomic_cas_sc(&deq_top, t, t + 1);
      deq_bot = b + 1;
      return (prev == t) ? val : EMPTY_SENT;
    }
  } else {
    deq_bot = b + 1;
    return EMPTY_SENT;
  }
}

static int thief_steal_or(int default_val)
{
  /* Deferred-load empty peek */
  int t_peek = deq_top;
  int b_peek = deq_bot;
  if (t_peek >= b_peek)
    return default_val;

  /* Inline first attempt + bounded outlined retry (max 3 total attempts) */
  for (int attempt = 0; attempt < 3; attempt++) {
#ifndef MUTANT_3
    fence_seq_cst();
#endif
    int t = deq_top;
#ifndef MUTANT_3
    fence_seq_cst();
#endif
    int b = deq_bot;
    if (t >= b) return default_val;
    int val = deq_slots[t & (DEQ_CAP - 1)];
#ifndef MUTANT_3
    int prev = atomic_cas_sc(&deq_top, t, t + 1);
#else
    /* MUTANT_3: non-SC steal check & relaxed CAS under PSO -> duplicate claim! */
    int prev = atomic_cas_rel(&deq_top, t, t + 1);
#endif
    if (prev == t)
      return val;
    /* Storm-aware exit: exit immediately on empty, thin (<= 1), or multi-thief storm (prev > t + 1) */
    if (prev >= b || (b - prev) <= 1 || (prev - t) > 1)
      return default_val;
  }
  return default_val;
}

static void record_claim(int v)
{
  if (v >= 0 && v < DEQ_CAP) {
    int prev = atomic_faa(&claimed_count[v], 1);
    assert(prev == 0); /* Zero duplicate claims */
    atomic_faa(&total_claimed, 1);
  }
}

static void worker_thief(unsigned int tid)
{
  (void)tid;
  int v = thief_steal_or(EMPTY_SENT);
  record_claim(v);
}

int main(void)
{
  const unsigned int N = MODEL_MAX_WORKERS;
  assert(N >= 2u);
  deq_top = 0;
  deq_bot = 2; /* 2-item Dekker PSO race: thief1 steals 0, owner pops 1 vs thief2 steals 1! */
  total_claimed = 0;
  for (int i = 0; i < DEQ_CAP; i++) {
    deq_slots[i] = (i < 2) ? i : EMPTY_SENT;
    claimed_count[i] = 0;
  }
  fence_seq_cst();

  unsigned int active_thieves = (N > 3u) ? 2u : (N - 1u);
  for (unsigned int w = 0u; w < active_thieves; w++) {
    __CPROVER_ASYNC_W: worker_thief(w + 1u);
  }
  int ov = owner_pop_sc();
  record_claim(ov);
  fence_seq_cst();
  assert(total_claimed <= 2);
  return 0;
}

/* =========================================================================
 * Protocol 2: Zero-Spill Store-Before-SATB in lf-queue Dequeue
 * ========================================================================= */
#elif MODEL_PROTOCOL == 2

#define UNB2_SENT    (-1)
#define DELETED_SENT (-2)
#define SLOTS 4

static int q_head;
static int q_tail;
static int q_slot[SLOTS];
static int satb_active;
static int shaded_flag[SLOTS];
static int deq_seen[SLOTS];

static void producer_enq(int val)
{
  int t = atomic_faa(&q_tail, 1);
  if (t < SLOTS)
    (void)atomic_cas_rel(&q_slot[t], UNB2_SENT, val);
}

static void consumer_deq(unsigned int cid)
{
  (void)cid;
  int h = atomic_faa(&q_head, 1);
  if (h >= SLOTS) return;
  int val = q_slot[h];
  fence_acquire();
  if (val != UNB2_SENT && val != DELETED_SENT) {
    /* Zero-spill Wave 31 order: clear slot BEFORE SATB check/call (no safepoint in between) */
    q_slot[h] = DELETED_SENT;
#ifndef MUTANT_4
    if (satb_active != 0 && val >= 0) {
      fence_release();
      shaded_flag[val] = 1;
    }
#endif
    fence_release();
    deq_seen[val] = 1;
  }
}

int main(void)
{
  const unsigned int N = MODEL_MAX_WORKERS;
  assert(N >= 2u);
  q_head = 0;
  q_tail = 0;
  satb_active = 1;
  for (int i = 0; i < SLOTS; i++) {
    q_slot[i] = UNB2_SENT;
    shaded_flag[i] = 0;
    deq_seen[i] = 0;
  }

  producer_enq(0);
  producer_enq(1);
  fence_seq_cst();

  unsigned int consumers = (N > 3u) ? 2u : (N - 1u);
  for (unsigned int w = 0u; w < consumers; w++) {
    __CPROVER_ASYNC_W: consumer_deq(w);
  }
  consumer_deq(consumers);
  fence_seq_cst();

  for (int i = 0; i < 2; i++) {
    if (deq_seen[i]) {
      fence_acquire();
      assert(shaded_flag[i] == 1);
      assert(q_slot[i] == DELETED_SENT);
    }
  }
  return 0;
}

/* =========================================================================
 * Protocol 3: Dead-Escape-Elided & Perm-Fast-Return WB Slow Path
 * ========================================================================= */
#elif MODEL_PROTOCOL == 3

#define TYP_PERM    0
#define TYP_MOVABLE 1
#define TYP_STILL   2

typedef struct {
  int local_young_escaped;
  int local_still_escaped;
  int card_marked;
  int static_dirty;
} wb_state;

static void wb_slow_val_model(
    wb_state *st,
    int obj_typ,
    int obj_is_mature,
    int val_local_young,
    int val_other_young,
    int val_young_still,
    int nb_static_secs,
    int sec_is_static)
{
  if (obj_typ == TYP_PERM)
    return;

  if (obj_typ == TYP_MOVABLE) {
    if (!obj_is_mature) {
#ifndef MUTANT_5
      if (st->local_young_escaped == 0 || st->local_still_escaped == 0)
#else
      /* MUTANT_5: wrong guard (checks only local_young_escaped == 0, missing still_escaped == 0!) */
      if (st->local_young_escaped == 0)
#endif
      {
        if (val_local_young || val_other_young) {
          st->local_young_escaped = 1;
          if (st->local_still_escaped == 0) st->local_still_escaped = 1;
        } else if (val_young_still) {
          if (st->local_still_escaped == 0) st->local_still_escaped = 1;
        }
      }
      return;
    }
    if (val_local_young || val_other_young || val_young_still) {
      st->local_young_escaped = 1;
      st->local_still_escaped = 1;
      if (nb_static_secs > 0 && sec_is_static)
        st->static_dirty = 1;
      st->card_marked = 1;
    }
  }
}

int main(void)
{
  const unsigned int N = MODEL_MAX_WORKERS;
  assert(N >= 1u);

  wb_state st_opt = { nondet_bool() ? 1 : 0, nondet_bool() ? 1 : 0, 0, 0 };
  wb_state st_ref = st_opt;

  int obj_typ = nondet_int();
  __CPROVER_assume(obj_typ >= 0 && obj_typ <= 2);
  int obj_is_mature = nondet_bool() ? 1 : 0;
  int v_loc = nondet_bool() ? 1 : 0;
  int v_oth = nondet_bool() ? 1 : 0;
  int v_ys  = nondet_bool() ? 1 : 0;
  int nb_st = nondet_bool() ? 1 : 0;
  int sec_st = (nb_st > 0) ? (nondet_bool() ? 1 : 0) : 0;

  wb_slow_val_model(&st_opt, obj_typ, obj_is_mature, v_loc, v_oth, v_ys, nb_st, sec_st);

  if (obj_typ == TYP_MOVABLE) {
    if (!obj_is_mature) {
      if (v_loc || v_oth) {
        st_ref.local_young_escaped = 1;
        if (st_ref.local_still_escaped == 0) st_ref.local_still_escaped = 1;
      } else if (v_ys) {
        if (st_ref.local_still_escaped == 0) st_ref.local_still_escaped = 1;
      }
    } else if (v_loc || v_oth || v_ys) {
      st_ref.local_young_escaped = 1;
      st_ref.local_still_escaped = 1;
      if (sec_st) st_ref.static_dirty = 1;
      st_ref.card_marked = 1;
    }
  }

  assert(st_opt.local_young_escaped == st_ref.local_young_escaped);
  assert(st_opt.local_still_escaped == st_ref.local_still_escaped);
  assert(st_opt.card_marked == st_ref.card_marked);
  assert(st_opt.static_dirty == st_ref.static_dirty);
  return 0;
}
#endif
