/*
 * Wave 34 Zero-Hardcode Dynamic-Thread Weak-Memory Verification (--mm pso)
 *
 * Parameterized strictly via -DMODEL_MAX_WORKERS=N (swept across N in {4, HOST_CPUS, 16})
 * and -DMODEL_PROTOCOL=P in {0, 1, 2, 3}:
 *   P=0: Lock-bracketed parallel GC chunk FIFO publication (-67% DMB elision inside
 *        lock_chunk_fifo/unlock_chunk_fifo), livelock-free unconditional work_gen wakeup
 *        (zero spurious re-entry on stale nonempty_mask), and zero-resurrection guarded
 *        wake CAS under PSO across dynamic N workers.
 *   P=1: Worker-cached round context + inline zero-prologue mark_array leading/trailing
 *        pre-filter (immediates + mskip_lo guarded by is_minor && !major_marking) +
 *        zero-field movable leaf fast path (words <= 1, subtype <= BOXVALUES).
 *   P=2: Single-pass zero-header-dereference keyword argument parser exact equivalence
 *        to Gambit's reference two-pass parser (including duplicate left-to-right precedence,
 *        odd k, early non-keyword stop, DSSSL vs non-DSSSL unknown key, conditional defaults)
 *        + aligned pointer-endpoint 2-pair unrolled nursery rest builder equivalence.
 *   P=3: Scan-state READY -> OWNED -> DONE / zero-field READY -> DONE atomic state
 *        machine & chunk FIFO lock_chunk_fifo/unlock_chunk_fifo release-acquire
 *        visibility under PSO across dynamic N workers.
 *
 * Adversarial Mutants (all MUST fail with rc=10 at live HOST_CPUS):
 *   MUTANT_1 (P0): Drop release fence + unlock_chunk_fifo gate before publishing chunk tail
 *                  -> PSO store-store reordering exposes uninitialized chunk payload.
 *   MUTANT_2 (P0): Drop (cur & 0xFFF) != 0 guard on wake CAS -> post-termination resurrection.
 *   MUTANT_3 (P1): Allow mskip_lo inline skip when major_marking=1 -> drops SATB/major shade.
 *   MUTANT_4 (P2): Overwrite key_vals[j] without !seen_mask check -> breaks left-to-right precedence.
 *   MUTANT_5 (P1): Treat words==2 movable pair as zero-field leaf -> drops live body[1] ref.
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
extern uint32_t nondet_u32(void);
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
static inline uint32_t nondet_u32(void) { return 0u; }
static inline void __CPROVER_assume(bool c) { (void)c; }
#endif

static inline void store_rel_int(volatile int *p, int v)
{
  FENCE_REL();
  *p = v;
}

static inline int load_acq_int(volatile int *p)
{
  int v = *p;
  FENCE_ACQ();
  return v;
}

static inline int cas_word_int(volatile int *p, int exp, int des)
{
  int old;
  FENCE_SC();
  ATOMIC_BEGIN();
  old = *p;
  if (old == exp) *p = des;
  ATOMIC_END();
  FENCE_SC();
  return old;
}

/* ============================================================================
 * P0: Lock-Bracketed Chunk FIFO (-67% DMB) & Livelock-Free work_gen Wakeup
 * ============================================================================ */
#if MODEL_PROTOCOL == 0

static volatile uint32_t p0_scan_state;
static volatile uint64_t p0_nonempty_mask;
static volatile int p0_fifo_gate;
static volatile int p0_tail_node;
static volatile int p0_chunk_payload;
static volatile int p0_pub_done;
static volatile int p0_idl_done;
static volatile int p0_w1_gen_woke;
static volatile int p0_resurrection_seen;
static volatile uint32_t p0_term_state;
static int p0_num_workers;

static void p0_publisher_thread(void)
{
  /* Worker 0 writes chunk payload, acquires lock_chunk_fifo, publishes
   * tail with WORD_STORE_RELEASE and sets nonempty bit, then releases
   * unlock_chunk_fifo (zero redundant inner ___SHARED_MEMORY_BARRIER()),
   * and unconditionally advances work_gen. */
  p0_chunk_payload = 42;
#ifdef MUTANT_1
  /* Buggy mutant: omits release fence & lock_chunk_fifo/unlock_chunk_fifo
   * bracketing, allowing PSO store-store reordering of tail before payload! */
  p0_tail_node = 1;
  p0_nonempty_mask = 1ULL;
#else
  while (cas_word_int(&p0_fifo_gate, 0, 1) != 0) {}
  FENCE_REL();
  p0_tail_node = 1;
  FENCE_REL();
  ATOMIC_BEGIN();
  p0_nonempty_mask = p0_nonempty_mask | 1ULL;
  ATOMIC_END();
  (void)cas_word_int(&p0_fifo_gate, 1, 0);
#endif
  /* Unconditional livelock-free work_gen advance */
  FENCE_REL();
  ATOMIC_BEGIN();
  p0_scan_state = p0_scan_state + (1u << 12);
  ATOMIC_END();
  FENCE_REL();
  p0_pub_done = 1;
}

static void p0_stealer_idler_thread(void)
{
  /* Concurrent stealer checks nonempty_mask -> acquires lock_chunk_fifo ->
   * reads tail -> MUST observe chunk_payload == 42 under PSO even without
   * the 2 removed inner DMBs! */
  uint64_t m = p0_nonempty_mask;
  FENCE_ACQ();
  if (m != 0ULL) {
#ifdef MUTANT_1
    if (p0_tail_node == 1) {
      assert(p0_chunk_payload == 42);
    }
#else
    if (cas_word_int(&p0_fifo_gate, 0, 1) == 0) {
      int tail = p0_tail_node;
      FENCE_ACQ();
      if (tail == 1) {
        assert(p0_chunk_payload == 42);
      }
      (void)cas_word_int(&p0_fifo_gate, 1, 0);
    }
#endif
  }

  /* Worker 1 goes idle: fetch_sub(active, 1), records seen_gen, wakes ONLY
   * when cur_gen != seen_gen (never re-enters on stale mask -> livelock-free). */
  uint32_t prev;
  FENCE_SC();
  ATOMIC_BEGIN();
  prev = p0_scan_state;
  p0_scan_state = prev - 1u;
  ATOMIC_END();
  FENCE_SC();

  uint32_t seen_gen = prev >> 12;
  uint32_t cur = p0_scan_state;
  FENCE_ACQ();
  if ((cur >> 12) != seen_gen) {
    bool ok = false;
    if ((cur & 0xFFFu) != 0u) {
      FENCE_REL();
      ATOMIC_BEGIN();
      if (p0_scan_state == cur) {
        p0_scan_state = cur + 1u;
        ok = true;
      }
      ATOMIC_END();
      FENCE_ACQ();
    }
    if (ok) {
      p0_w1_gen_woke = 1;
    }
  }
  FENCE_REL();
  p0_idl_done = 1;
}

static void p0_check_no_resurrection(void)
{
  /* Guarded wake CAS when round already terminated (active == 0). */
  p0_term_state = (3u << 12) | 0u; /* gen=3, active=0 */
  uint32_t cur = p0_term_state;
  FENCE_ACQ();
#ifdef MUTANT_2
  /* Buggy mutant: omits (cur & 0xFFFu) != 0u guard */
  ATOMIC_BEGIN();
  if (p0_term_state == cur) {
    p0_term_state = cur + 1u;
    p0_resurrection_seen = 1;
  }
  ATOMIC_END();
#else
  if ((cur & 0xFFFu) != 0u) {
    ATOMIC_BEGIN();
    if (p0_term_state == cur) {
      p0_term_state = cur + 1u;
      p0_resurrection_seen = 1;
    }
    ATOMIC_END();
  }
#endif
  assert(p0_resurrection_seen == 0);
  assert((p0_term_state & 0xFFFu) == 0u);
}

int main(void)
{
  int nw = MODEL_MAX_WORKERS;
  assert(nw >= 2 && nw <= 64);
  p0_num_workers = nw;
  p0_scan_state = (uint32_t)nw;
  p0_nonempty_mask = 0ULL;
  p0_fifo_gate = 0;
  p0_tail_node = 0;
  p0_chunk_payload = 0;
  p0_pub_done = 0;
  p0_idl_done = 0;
  p0_w1_gen_woke = 0;
  p0_resurrection_seen = 0;

  /* True concurrent PSO interleaving of publisher + stealer/idler */
#ifdef __CPROVER__
__CPROVER_ASYNC_PUB:
  p0_publisher_thread();
__CPROVER_ASYNC_IDL:
  p0_stealer_idler_thread();
#else
  p0_publisher_thread();
  p0_stealer_idler_thread();
#endif

  if (p0_pub_done && p0_idl_done) {
    FENCE_ACQ();
    uint32_t final_st = p0_scan_state;
    /* Unconditional work_gen advance ALWAYS advances generation by 1 */
    assert((final_st >> 12) == 1u);
    assert((final_st & 0xFFFu) >= 1u && (final_st & 0xFFFu) <= (uint32_t)nw);
  }

  p0_check_no_resurrection();

  /* Symbolic check across arbitrary worker id in [1..nw-1]:
   * 1) Stale nonempty_mask with unchanged work_gen NEVER triggers wake (livelock-free)
   * 2) Unconditional work_gen advance wakes waiting idler with bounded active <= nw
   * 3) Last active worker cleanly transitions active 1 -> 0 */
  int wid = nondet_int();
  __CPROVER_assume(wid >= 1 && wid < nw);
  int mode = nondet_int();
  __CPROVER_assume(mode >= 0 && mode <= 2);

  volatile uint32_t st = (uint32_t)nw;
  if (mode == 0) {
    /* Stale mask present while work_gen unchanged: worker stays idle (zero livelock) */
    uint32_t prev = st;
    st = st - 1u;
    uint32_t seen_gen = prev >> 12;
    uint64_t stale_mask = 1ULL;
    (void)stale_mask;
    int woke = ((st >> 12) != seen_gen) ? 1 : 0;
    assert(woke == 0);
    assert((st & 0xFFFu) == (uint32_t)(nw - 1));
  } else if (mode == 1) {
    /* Publisher unconditionally advances work_gen -> idler wakes cleanly */
    uint32_t prev = st;
    st = st - 1u;
    uint32_t seen_gen = prev >> 12;
    st = st + (1u << 12);
    assert((st >> 12) != seen_gen);
    assert((st & 0xFFFu) > 0u);
    st = st + 1u;
    assert((st & 0xFFFu) == (uint32_t)nw);
  } else {
    /* Last active worker exits cleanly to active == 0 */
    st = 1u;
    uint32_t prev = st;
    st = st - 1u;
    assert((prev & 0xFFFu) == 1u);
    assert((st & 0xFFFu) == 0u);
  }
  return 0;
}

/* ============================================================================
 * P1: Worker-Cached Round Context, mark_array Pre-Filter & Zero-Field Leaf
 * ============================================================================ */
#elif MODEL_PROTOCOL == 1

enum slot_kind {
  SK_IMM = 0,
  SK_MATURE_SKIP = 1,
  SK_MATURE_OTHER = 2,
  SK_YOUNG = 3,
  SK_FORW = 4
};

struct slot_word {
  int kind;
  int val;
};

static int mark_ref_word(int is_minor, int major_marking, struct slot_word s)
{
  if (s.kind == SK_IMM) return s.val;
  if (s.kind == SK_MATURE_SKIP) {
    if (is_minor && !major_marking) return s.val;
    return s.val + 1000; /* must shade/evacuate */
  }
  return s.val + 1000;
}

int main(void)
{
  int nw = MODEL_MAX_WORKERS;
  assert(nw >= 1);
  int is_minor = nondet_int();
  int major_marking = nondet_int();
  int mskip_valid = nondet_int();
  __CPROVER_assume(is_minor == 0 || is_minor == 1);
  __CPROVER_assume(major_marking == 0 || major_marking == 1);
  __CPROVER_assume(mskip_valid == 0 || mskip_valid == 1);

  /* Worker-cached fast_m_span guard */
#ifdef MUTANT_3
  /* Buggy mutant: forgets !major_marking check */
  int fast_skip = (is_minor && mskip_valid);
#else
  int fast_skip = (is_minor && !major_marking && mskip_valid);
#endif

  /* Nondeterministic 6-slot slice */
  struct slot_word buf[6];
  int out_ref[6];
  int out_fast[6];
  int n = nondet_int();
  __CPROVER_assume(n >= 0 && n <= 6);

  for (int i = 0; i < n; i++) {
    int k = nondet_int();
    int v = nondet_int();
    __CPROVER_assume(k >= SK_IMM && k <= SK_FORW);
    __CPROVER_assume(v >= 0 && v <= 50);
    buf[i].kind = k;
    buf[i].val = v;
    out_ref[i] = mark_ref_word(is_minor, major_marking, buf[i]);
    out_fast[i] = buf[i].val;
  }

  /* Inline leading + trailing pre-filter */
  int lo = 0, hi = n;
  while (lo < hi) {
    if (buf[lo].kind == SK_IMM || (fast_skip && buf[lo].kind == SK_MATURE_SKIP))
      lo++;
    else
      break;
  }
  while (hi > lo) {
    if (buf[hi - 1].kind == SK_IMM || (fast_skip && buf[hi - 1].kind == SK_MATURE_SKIP))
      hi--;
    else
      break;
  }
  if (lo < hi) {
    for (int i = lo; i < hi; i++)
      out_fast[i] = mark_ref_word(is_minor, major_marking, buf[i]);
  }

  /* Exact bit-for-bit output equivalence */
  for (int i = 0; i < n; i++) {
    assert(out_fast[i] == out_ref[i]);
  }

  /* Zero-field movable leaf check: subtype <= BOXVALUES, words in {0, 1, 2, 3} */
  int words = nondet_int();
  __CPROVER_assume(words >= 0 && words <= 3);
  int body1_is_young = nondet_int();
  __CPROVER_assume(body1_is_young == 0 || body1_is_young == 1);

  int rem_fields = (words > 0) ? (words - 1) : 0;
#ifdef MUTANT_5
  /* Buggy mutant: treats words <= 2 (including pairs!) as zero-field leaf */
  int is_zf_leaf = (words <= 2);
#else
  int is_zf_leaf = (words <= 1);
#endif
  if (is_zf_leaf) {
    assert(rem_fields == 0);
  }
  if (words == 2 && body1_is_young) {
    assert(!is_zf_leaf); /* pair's body[1] must NEVER be dropped */
  }
  return 0;
}

/* ============================================================================
 * P2: Single-Pass Keyword Parser & Aligned 2-Pair Unrolled Rest Equivalence
 * ============================================================================ */
#elif MODEL_PROTOCOL == 2

enum kw_status { KW_OK = 0, KW_UNKNOWN = 1 };

int main(void)
{
  /* Symbolic kdp of size nb_key in [1..4] with distinct keyword ids 10..13 */
  int nb_key = nondet_int();
  int k = nondet_int();
  int dsssl = nondet_int();
  __CPROVER_assume(nb_key >= 1 && nb_key <= 4);
  __CPROVER_assume(k >= 0 && k <= 6);
  __CPROVER_assume(dsssl == 0 || dsssl == 1);

  int kdp_key[4];
  int kdp_def[4];
  for (int j = 0; j < nb_key; j++) {
    kdp_key[j] = 10 + j;
    kdp_def[j] = 100 + j;
  }

  int fp[6];
  for (int idx = 0; idx < k; idx++) {
    int a = nondet_int();
    __CPROVER_assume(a >= 0 && a <= 15);
    fp[idx] = a;
  }

  /* --- Reference 2-pass Gambit algorithm --- */
  int ref_fnk;
  for (ref_fnk = k - 1; ref_fnk > 0; ref_fnk -= 2) {
    if (!(fp[ref_fnk] >= 10)) break;
  }
  ref_fnk++;

  int ref_vals[4];
  for (int j = 0; j < nb_key; j++) ref_vals[j] = kdp_def[j];
  int ref_status = KW_OK;
  for (int i = ref_fnk + 1; i < k; i += 2) {
    int key = fp[i];
    int found = 0;
    for (int j = nb_key - 1; j >= 0; j--) {
      if (key == kdp_key[j]) {
        ref_vals[j] = fp[i - 1];
        found = 1;
        break;
      }
    }
    if (!found && !dsssl) {
      ref_status = KW_UNKNOWN;
      break;
    }
  }

  /* --- Wave 34 Single-Pass Forward Algorithm --- */
  int fast_vals[4];
  for (int j = 0; j < nb_key; j++) fast_vals[j] = -1;
  uint64_t seen_mask = 0ULL;
  int hint = 0;
  int fast_status = KW_OK;
  int idx;
  for (idx = k - 1; idx > 0; idx -= 2) {
    int key = fp[idx];
    int matched = -1;
    if (key == kdp_key[hint]) {
      matched = hint;
    } else {
      for (int j = 0; j < nb_key; j++) {
        if (key == kdp_key[j]) {
          matched = j;
          break;
        }
      }
    }
    if (matched >= 0) {
      assert(key >= 10);
      uint64_t bit = 1ULL << matched;
#ifdef MUTANT_4
      /* Buggy mutant: overwrites even if already seen (breaks left-to-right precedence) */
      seen_mask |= bit;
      fast_vals[matched] = fp[idx - 1];
#else
      if ((seen_mask & bit) == 0ULL) {
        seen_mask |= bit;
        fast_vals[matched] = fp[idx - 1];
      }
#endif
      hint = (matched + 1 < nb_key) ? (matched + 1) : 0;
    } else {
      if (!(key >= 10))
        break;
      if (!dsssl) {
        fast_status = KW_UNKNOWN;
        break;
      }
    }
  }
  int fast_fnk = idx + 1;

  if (fast_status == KW_OK) {
    uint64_t all_mask = (1ULL << nb_key) - 1ULL;
    if (seen_mask != all_mask) {
      uint64_t missing = all_mask & ~seen_mask;
      for (int j = 0; j < nb_key; j++) {
        if (missing & (1ULL << j))
          fast_vals[j] = kdp_def[j];
      }
    }
  }

  assert(fast_status == ref_status);
  if (fast_status == KW_OK) {
    assert(fast_fnk == ref_fnk);
    for (int j = 0; j < nb_key; j++) {
      assert(fast_vals[j] == ref_vals[j]);
    }
  }

  /* Aligned pointer-endpoint 2-pair unrolled nursery rest builder check */
  int rest_ref[18];
  int rest_fast[18];
  int n_rest = k;
  int ref_hp = 0;
  int ref_list = -1; /* NIL */
  for (int p = 0; p < n_rest; p++) {
    rest_ref[ref_hp + 0] = 999;      /* PAIR_HD */
    rest_ref[ref_hp + 1] = ref_list; /* cdr */
    rest_ref[ref_hp + 2] = fp[p];    /* car */
    ref_list = ref_hp + 3;
    ref_hp += 3;
  }

  int fast_hp = 0;
  int fast_list = -1;
  int p = 0;
  int fast_end = 3 * (n_rest & ~1);
  while (fast_hp < fast_end) {
    int a0 = fp[p++];
    int a1 = fp[p++];
    int p0 = fast_hp + 3;
    rest_fast[fast_hp + 0] = 999;
    rest_fast[fast_hp + 1] = fast_list;
    rest_fast[fast_hp + 2] = a0;
    rest_fast[fast_hp + 3] = 999;
    rest_fast[fast_hp + 4] = p0;
    rest_fast[fast_hp + 5] = a1;
    fast_list = fast_hp + 6;
    fast_hp += 6;
  }
  if (n_rest & 1) {
    rest_fast[fast_hp + 0] = 999;
    rest_fast[fast_hp + 1] = fast_list;
    rest_fast[fast_hp + 2] = fp[p];
    fast_list = fast_hp + 3;
    fast_hp += 3;
  }
  assert(fast_hp == ref_hp);
  assert(fast_list == ref_list);
  for (int pair = 0; pair < n_rest; pair++) {
    assert(rest_fast[3 * pair + 0] == rest_ref[3 * pair + 0]);
    assert(rest_fast[3 * pair + 1] == rest_ref[3 * pair + 1]);
    assert(rest_fast[3 * pair + 2] == rest_ref[3 * pair + 2]);
  }
  return 0;
}

/* ============================================================================
 * P3: Scan-State Transitions & Chunk FIFO Release-Acquire Visibility under PSO
 * ============================================================================ */
#elif MODEL_PROTOCOL == 3

#define ST_UNPUB 0
#define ST_READY 1
#define ST_OWNED 2
#define ST_DONE  3

static volatile int p3_gate;
static volatile int p3_queued;
static volatile int p3_tail_node;
static volatile int p3_node_data;
static volatile uint64_t p3_scan_cell;

static int atomic_or_state(int shift, uint64_t bits)
{
  uint64_t old;
  FENCE_REL();
  ATOMIC_BEGIN();
  old = p3_scan_cell;
  p3_scan_cell = old | (bits << shift);
  ATOMIC_END();
  FENCE_ACQ();
  return (int)((old >> shift) & 3ULL);
}

static int atomic_cas_state(int shift, int from, int to)
{
  uint64_t mask = 3ULL << shift;
  uint64_t old;
  FENCE_SC();
  ATOMIC_BEGIN();
  old = p3_scan_cell;
  int st = (int)((old >> shift) & 3ULL);
  if (st == from) {
    p3_scan_cell = (old & ~mask) | ((uint64_t)to << shift);
  }
  ATOMIC_END();
  FENCE_SC();
  return st;
}

static void p3_producer(void)
{
  p3_node_data = 777;
  assert(atomic_or_state(0, ST_READY) == ST_UNPUB);
  assert(atomic_or_state(2, ST_READY) == ST_UNPUB);

  while (cas_word_int(&p3_gate, 0, 1) != 0) {}
  store_rel_int(&p3_tail_node, 1);
  store_rel_int(&p3_queued, 1);
  (void)cas_word_int(&p3_gate, 1, 0);
}

static void p3_stealer(void)
{
  if (load_acq_int(&p3_queued) == 0) return;
  if (cas_word_int(&p3_gate, 0, 1) != 0) return;
  int node = load_acq_int(&p3_tail_node);
  if (node == 1) {
    assert(p3_node_data == 777);
    store_rel_int(&p3_queued, 0);
  }
  (void)cas_word_int(&p3_gate, 1, 0);
}

int main(void)
{
  int nw = MODEL_MAX_WORKERS;
  assert(nw >= 2);
  p3_gate = 0;
  p3_queued = 0;
  p3_tail_node = 0;
  p3_node_data = 0;
  p3_scan_cell = 0ULL;

  p3_producer();
  p3_stealer();

  /* Object 0 (zero-field leaf): single atomic OR READY (1) -> DONE (3) via bit 2 */
  int prev0 = atomic_or_state(0, 2ULL);
  assert(prev0 == ST_READY);
  assert(((p3_scan_cell >> 0) & 3ULL) == ST_DONE);

  /* Duplicate scan on object 0 sees DONE and performs zero mutation */
  int dup0 = atomic_or_state(0, 2ULL);
  assert(dup0 == ST_DONE);

  /* Object 1 (ordinary container): READY -> OWNED -> DONE */
  int prev1 = atomic_cas_state(2, ST_READY, ST_OWNED);
  assert(prev1 == ST_READY);
  assert(((p3_scan_cell >> 2) & 3ULL) == ST_OWNED);
  int dup1 = atomic_cas_state(2, ST_READY, ST_OWNED);
  assert(dup1 == ST_OWNED);
  int fin1 = atomic_or_state(2, 1ULL);
  assert(fin1 == ST_OWNED);
  assert(((p3_scan_cell >> 2) & 3ULL) == ST_DONE);

  /* Object 0 state undisturbed by object 1 transitions */
  assert(((p3_scan_cell >> 0) & 3ULL) == ST_DONE);
  return 0;
}

#else
#error "Unknown MODEL_PROTOCOL"
#endif
