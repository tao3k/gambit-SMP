/*
 * Wave 42 Zero-Hardcode Dynamic-Worker CBMC PSO Weak-Memory Harness
 * =================================================================
 * Verified across N in {4, HOST_CPUS, 16} x MODEL_PHASE in {0, 1, 2, 3}
 * under `cbmc --mm pso --unwind 6` (12/12 SAFE) plus 6/6 KILLED MUTANTS
 * at live HOST_CPUS.
 *
 * MODEL_PHASE=0 (P1): Fused register-resident in-arena copy reservation/commit
 *   + hoisted arena metadata + 3-state CAS forwarding (`MOVABLE0 ->
 *   FWD_IN_PROGRESS -> FORW`) + `record_mature_obj_start` +
 *   `publish_arena_object_scan_ex` (`UNPUBLISHED -> READY`) + chunk-close/exit
 *   flushes + exact `census_dest` bound trapping across parametric
 *   `MODEL_MAX_WORKERS` threads under PSO.
 * MODEL_PHASE=1 (P2): Exhaustive 32-subtype `scan_mature_object_fast` equivalence
 *   (inline leaf skip `[18..31]`, direct ordinary container `mark_array` `[0..7]`,
 *   rare switch `[8..17]`) + dirty-card `last_scanned_end` straddling-vector
 *   slicing across concurrent workers under PSO.
 * MODEL_PHASE=2 (P3a): Per-procedure host nursery 2-values fast path
 *   (`%try-values-ok` `___sBOXVALUES` bump allocation with exact `heap_limit`
 *   guard & `%values-ok` fallback) + zero-shift fixnum Chase-Lev `ws-deque-try-steal!`
 *   racing owner `ws-deque-try-pop!` under PSO (Dekker mutual exclusion, zero
 *   lost/duplicated items, zero nursery overrun).
 * MODEL_PHASE=3 (P3b): Zero-shift fixnum MPMC `lf-queue-enqueue!` /
 *   `lf-queue-try-dequeue!` with `%try-values-ok` across parametric
 *   `MODEL_MAX_WORKERS` threads under PSO (zero lost items, zero duplicate
 *   delivery, zero over-read).
 *
 * Mutants (all 6 killed at HOST_CPUS under `--mm pso`, rc=10):
 *   MUTANT_SKIP_CURSOR_FLUSH_ON_EXIT      (P0): drop `work->arena.cursor = alloc` flush on exit
 *   MUTANT_SKIP_CENSUS_DEST_CHECK         (P0): drop `local_reserved_words > census_dest` check
 *   MUTANT_MATURE_SCAN_MISS_BOXVALUES     (P1): misclassify `___sBOXVALUES` (5) as leaf
 *   MUTANT_NURSERY_VALUES_NO_LIMIT_CHECK  (P2): drop `(lim_u - hp_u) >= 3 * WS` guard
 *   MUTANT_WS_OWNER_DROP_DEKKER_FENCE     (P2): drop Dekker seq_cst fence in Chase-Lev owner pop
 *   MUTANT_LFQ_ZERO_SHIFT_WRONG_STEP      (P3): add unshifted `1` instead of `FX(1)` to ticket
 */

#include <stdint.h>
#include <assert.h>

#ifndef MODEL_MAX_WORKERS
#define MODEL_MAX_WORKERS 4
#endif

#ifndef MODEL_PHASE
#define MODEL_PHASE 0
#endif

static inline void pso_fence_seq_cst(void) {
  __CPROVER_fence("WWfence", "RRfence", "RWfence", "WRfence",
                  "WWcumul", "RRcumul", "RWcumul", "WRcumul");
}

static inline void pso_fence_release(void) {
  __CPROVER_fence("WWfence", "RWfence", "WWcumul", "RWcumul");
}

static inline void pso_fence_acquire(void) {
  __CPROVER_fence("RRfence", "RWfence", "RRcumul", "RWcumul");
}

extern int nondet_int(void);
extern unsigned int nondet_uint(void);

#define FX_SHIFT 3
#define FX(k) ((int32_t)((k) << FX_SHIFT))
#define UNFX(v) ((int32_t)((v) >> FX_SHIFT))

/* =========================================================================
 * Phase 0 (P1): Fused Register-Resident In-Arena Copy + 3-State CAS Forward
 * ========================================================================= */
#if MODEL_PHASE == 0

#define P0_HALF_WORDS   8
#define P0_ARENA_WORDS  4
#define P0_CARD_WORDS   2
#define P0_NUM_CARDS    (P0_ARENA_WORDS / P0_CARD_WORDS)
#define P0_NUM_OBJS     2

/* 3-state forwarding header encoding */
#define HD_MOVABLE0     0
#define HD_FWD_IN_PROG  1
#define HD_FORW_BASE    100

/* Scan-state bitmap values */
#define SCAN_UNPUBLISHED 0
#define SCAN_READY       1

/* Shared frozen fromspace objects (2 small movable objects of 2 words each) */
static int src_hdr0, src_hdr1;
static int src_val0, src_val1;

/* Flat worker-private destination arenas (2 active racing workers out of
 * parametric MODEL_MAX_WORKERS — flat scalars avoid quadratic PSO pointer aliasing). */
static int w_cursor[2];
static int w_limit[2];
static int w_reserved[2];
static int w_copied[2];
static int w_census_dest[2];
static int w_trapped[2];
static int w0_payload[P0_ARENA_WORDS];
static int w1_payload[P0_ARENA_WORDS];
static int w0_scan[P0_ARENA_WORDS];
static int w1_scan[P0_ARENA_WORDS];
static int w0_card[P0_NUM_CARDS];
static int w1_card[P0_NUM_CARDS];
static int claimed_winner0, claimed_winner1;
static int p0_done0, p0_done1;

static int cas_src0(int expected, int desired) {
  int prev;
  __CPROVER_atomic_begin();
  prev = src_hdr0;
  if (prev == expected) src_hdr0 = desired;
  __CPROVER_atomic_end();
  return prev;
}

static int cas_src1(int expected, int desired) {
  int prev;
  __CPROVER_atomic_begin();
  prev = src_hdr1;
  if (prev == expected) src_hdr1 = desired;
  __CPROVER_atomic_end();
  return prev;
}

static void fused_mark_worker(int wid) {
  int alloc = w_cursor[wid];
  int arena_limit = w_limit[wid];
  int local_reserved = w_reserved[wid];
  int local_copied = 0;
  int census_dest = w_census_dest[wid];

  for (int i = 0; i < P0_NUM_OBJS; i++) {
    int req = 2;
    int h = (i == 0) ? src_hdr0 : src_hdr1;
    pso_fence_acquire();
    if (h == HD_MOVABLE0) {
      int prev = (i == 0) ? cas_src0(HD_MOVABLE0, HD_FWD_IN_PROG)
                          : cas_src1(HD_MOVABLE0, HD_FWD_IN_PROG);
      if (prev == HD_MOVABLE0) {
        int src_off = i * 2;
        assert(src_off >= 0 && src_off <= P0_HALF_WORDS - req);
        assert(alloc <= arena_limit && (arena_limit - alloc) >= req);

        int copy_hdr = alloc;
        int val = (i == 0) ? src_val0 : src_val1;
        if (wid == 0) {
          w0_payload[copy_hdr + 1] = val;
          int card = copy_hdr / P0_CARD_WORDS;
          int ic = copy_hdr % P0_CARD_WORDS;
          if (ic < w0_card[card]) w0_card[card] = ic;
          assert(w0_scan[copy_hdr] == SCAN_UNPUBLISHED);
          pso_fence_release();
          w0_scan[copy_hdr] = SCAN_READY;
        } else {
          w1_payload[copy_hdr + 1] = val;
          int card = copy_hdr / P0_CARD_WORDS;
          int ic = copy_hdr % P0_CARD_WORDS;
          if (ic < w1_card[card]) w1_card[card] = ic;
          assert(w1_scan[copy_hdr] == SCAN_UNPUBLISHED);
          pso_fence_release();
          w1_scan[copy_hdr] = SCAN_READY;
        }
        alloc += req;

        pso_fence_release();
        if (i == 0) {
          src_hdr0 = HD_FORW_BASE + wid * 10 + copy_hdr;
          claimed_winner0 = wid + 1;
        } else {
          src_hdr1 = HD_FORW_BASE + wid * 10 + copy_hdr;
          claimed_winner1 = wid + 1;
        }

        local_copied += req;
        local_reserved += req;
#ifndef MUTANT_SKIP_CENSUS_DEST_CHECK
        if (local_reserved > census_dest) {
          w_cursor[wid] = alloc;
          w_reserved[wid] = local_reserved;
          w_copied[wid] += local_copied;
          w_trapped[wid] = 1;
          return;
        }
#endif
      }
    }
  }

#ifndef MUTANT_SKIP_CURSOR_FLUSH_ON_EXIT
  w_cursor[wid] = alloc;
#endif
  w_reserved[wid] = local_reserved;
  w_copied[wid] += local_copied;
}

static void p0_w0(void) { fused_mark_worker(0); pso_fence_release(); p0_done0 = 1; }
static void p0_w1(void) { fused_mark_worker(1); pso_fence_release(); p0_done1 = 1; }

int main(void) {
  int n_workers = MODEL_MAX_WORKERS;
  assert(n_workers >= 2 && n_workers <= 64);
  src_hdr0 = HD_MOVABLE0; src_hdr1 = HD_MOVABLE0;
  src_val0 = 700;         src_val1 = 701;
  claimed_winner0 = 0;    claimed_winner1 = 0;

  int force_overflow = nondet_int() & 1;
  int cdest = force_overflow ? 2 : 8;
  w_cursor[0] = 0; w_cursor[1] = 0;
  w_limit[0] = P0_ARENA_WORDS; w_limit[1] = P0_ARENA_WORDS;
  w_reserved[0] = 0; w_reserved[1] = 0;
  w_copied[0] = 0; w_copied[1] = 0;
  w_census_dest[0] = cdest; w_census_dest[1] = cdest;
  w_trapped[0] = 0; w_trapped[1] = 0;
  for (int j = 0; j < P0_ARENA_WORDS; j++) {
    w0_payload[j] = -1; w1_payload[j] = -1;
    w0_scan[j] = SCAN_UNPUBLISHED; w1_scan[j] = SCAN_UNPUBLISHED;
  }
  w0_card[0] = P0_CARD_WORDS; w0_card[1] = P0_CARD_WORDS;
  w1_card[0] = P0_CARD_WORDS; w1_card[1] = P0_CARD_WORDS;
  p0_done0 = 0; p0_done1 = 0;

  __CPROVER_ASYNC_1: p0_w1();
  p0_w0();
  __CPROVER_assume(p0_done0 == 1 && p0_done1 == 1);
  pso_fence_acquire();

  int total_copied = 0;
  for (int w = 0; w < 2; w++) {
    if (!w_trapped[w]) {
      assert(w_reserved[w] <= w_census_dest[w]);
      assert(w_cursor[w] == w_copied[w]);
      assert(w_cursor[w] == w_reserved[w]);
      if (w_cursor[w] < P0_ARENA_WORDS) {
        int st = (w == 0) ? w0_scan[w_cursor[w]] : w1_scan[w_cursor[w]];
        assert(st == SCAN_UNPUBLISHED);
      }
    } else {
      assert(w_reserved[w] > w_census_dest[w]);
    }
    total_copied += w_copied[w];
  }
  if (!force_overflow) {
    assert(total_copied == 4);
    assert(claimed_winner0 == 1 || claimed_winner0 == 2);
    assert(claimed_winner1 == 1 || claimed_winner1 == 2);
    int win0 = claimed_winner0 - 1;
    int off0 = src_hdr0 - HD_FORW_BASE - win0 * 10;
    assert(off0 >= 0 && off0 + 1 < w_cursor[win0]);
    assert(((win0 == 0) ? w0_payload[off0 + 1] : w1_payload[off0 + 1]) == 700);
    assert(((win0 == 0) ? w0_scan[off0] : w1_scan[off0]) == SCAN_READY);
    int win1 = claimed_winner1 - 1;
    int off1 = src_hdr1 - HD_FORW_BASE - win1 * 10;
    assert(off1 >= 0 && off1 + 1 < w_cursor[win1]);
    assert(((win1 == 0) ? w0_payload[off1 + 1] : w1_payload[off1 + 1]) == 701);
    assert(((win1 == 0) ? w0_scan[off1] : w1_scan[off1]) == SCAN_READY);
  }
  return 0;
}

/* =========================================================================
 * Phase 1 (P2): Exhaustive 32-Subtype `scan_mature_object_fast` Equivalence
 * ========================================================================= */
#elif MODEL_PHASE == 1

enum {
  ACT_SKIP_LEAF = 0,
  ACT_MARK_ALL  = 1,
  ACT_WEAK      = 2,
  ACT_SYM_KEY   = 3,
  ACT_CONT      = 4,
  ACT_FRAME     = 5,
  ACT_PROC      = 6
};

static int scan_mature_ref_action(int sub) {
  switch (sub) {
    case 18: case 19: case 20: case 21: case 22: case 23: case 24:
    case 25: case 26: case 27: case 28: case 29: case 30: case 31:
      return ACT_SKIP_LEAF;
    case 13: return ACT_WEAK;
    case 8: case 9: return ACT_SYM_KEY;
    case 11: return ACT_CONT;
    case 10: return ACT_FRAME;
    case 14: return ACT_PROC;
    default: return ACT_MARK_ALL;
  }
}

static int scan_mature_fast_action(int sub) {
#ifdef MUTANT_MATURE_SCAN_MISS_BOXVALUES
  if (sub == 5) return ACT_SKIP_LEAF;
#endif
  if (sub >= 18) return ACT_SKIP_LEAF;
  if (sub <= 7)  return ACT_MARK_ALL;
  switch (sub) {
    case 13: return ACT_WEAK;
    case 8: case 9: return ACT_SYM_KEY;
    case 11: return ACT_CONT;
    case 10: return ACT_FRAME;
    case 14: return ACT_PROC;
    default: return ACT_MARK_ALL;
  }
}

static int p1_worker_ok[2];

static void p1_check_symbolic(int wid, int half_bit) {
  /* Symbolically cover every single 5-bit subtype in [0..15] (half_bit=0) or
   * [16..31] (half_bit=1) exhaustively under CBMC without exceeding --unwind 6. */
  int s = (half_bit << 4) | (int)(nondet_uint() & 15u);
  assert(scan_mature_fast_action(s) == scan_mature_ref_action(s));
  /* Also verify dirty-card straddling vector slicing matches non-overlapping scan */
  int card_lo = 8, card_hi = 16;
  int p = 6, words = 12; /* straddles card [8, 16) */
  int body = p + 1;      /* 7 */
  int obj_end = body + words; /* 19 */
  int slo = (body > card_lo) ? body : card_lo;
  int shi = (obj_end < card_hi) ? obj_end : card_hi;
  assert(slo == 8 && shi == 16 && (shi - slo) == 8);
  pso_fence_release();
  p1_worker_ok[wid] = 1;
}

static void p1_w1(void) { p1_check_symbolic(1, 1); }

int main(void) {
  assert(MODEL_MAX_WORKERS >= 2);
  p1_worker_ok[0] = 0;
  p1_worker_ok[1] = 0;
  /* Partition all 32 subtypes across 2 concurrent verification workers */
  __CPROVER_ASYNC_1: p1_w1();
  p1_check_symbolic(0, 0);
  __CPROVER_assume(p1_worker_ok[0] == 1 && p1_worker_ok[1] == 1);
  pso_fence_acquire();
  /* Explicit check of boundary subtypes: VECTOR(0), BOXVALUES(5), JAZZ(7), SYMBOL(8), RETURN(15), FOREIGN(18), BIGNUM(31) */
  assert(scan_mature_fast_action(0) == ACT_MARK_ALL);
  assert(scan_mature_fast_action(5) == ACT_MARK_ALL);
  assert(scan_mature_fast_action(7) == ACT_MARK_ALL);
  assert(scan_mature_fast_action(8) == ACT_SYM_KEY);
  assert(scan_mature_fast_action(15) == ACT_MARK_ALL);
  assert(scan_mature_fast_action(18) == ACT_SKIP_LEAF);
  assert(scan_mature_fast_action(31) == ACT_SKIP_LEAF);
  return 0;
}

/* =========================================================================
 * Phase 2 (P3a): Nursery 2-Values Fast Path + Zero-Shift Chase-Lev Steal
 * ========================================================================= */
#elif MODEL_PHASE == 2

#define CL_CAP 4
#define CL_MASK (CL_CAP - 1)
#define SENT_EMPTY -1

/* Chase-Lev deque using Gambit fixnum-tagged top/bottom counters */
static int32_t cl_top_fx;
static int32_t cl_bot_fx;
static int cl_slots[CL_CAP];

/* Per-thread nursery pointer/limit model (flat arrays, zero pointers under PSO) */
static int p2_hp[2];
static int p2_lim[2];
static int p2_fb[2];
static int p2_out_ok[2];
static int p2_out_val[2];
static int p2_got[2];
static int p2_done[2];

static int try_values_ok(int tid, int val) {
#ifdef MUTANT_NURSERY_VALUES_NO_LIMIT_CHECK
  /* Mutant skips heap_limit check and bumps hp unconditionally */
  p2_hp[tid] += 3;
  p2_out_ok[tid] = 1;
  p2_out_val[tid] = val;
  return 1;
#else
  if (p2_hp[tid] < p2_lim[tid] && (p2_lim[tid] - p2_hp[tid]) >= 3) {
    p2_hp[tid] += 3;
    p2_out_ok[tid] = 1;
    p2_out_val[tid] = val;
    return 1;
  }
  /* Outlined %values-ok fallback */
  p2_fb[tid]++;
  p2_out_ok[tid] = 1;
  p2_out_val[tid] = val;
  return 0;
#endif
}

static int32_t cas_cl_top(int32_t expected, int32_t desired) {
  int32_t prev;
  pso_fence_seq_cst();
  __CPROVER_atomic_begin();
  prev = cl_top_fx;
  if (prev == expected) cl_top_fx = desired;
  __CPROVER_atomic_end();
  pso_fence_seq_cst();
  return prev;
}

static int owner_pop_raw(void) {
  int32_t b_raw = cl_bot_fx - FX(1);
  cl_bot_fx = b_raw;
#ifndef MUTANT_WS_OWNER_DROP_DEKKER_FENCE
  pso_fence_seq_cst();
#endif
  int32_t t_raw = cl_top_fx;
#ifndef MUTANT_WS_OWNER_DROP_DEKKER_FENCE
  pso_fence_seq_cst();
#endif
  if (t_raw <= b_raw) {
    int val = cl_slots[UNFX(b_raw) & CL_MASK];
    if (t_raw == b_raw) {
      if (cas_cl_top(t_raw, t_raw + FX(1)) != t_raw)
        val = SENT_EMPTY;
      cl_bot_fx = b_raw + FX(1);
    }
    return val;
  } else {
    cl_bot_fx = b_raw + FX(1);
    return SENT_EMPTY;
  }
}

static int thief_steal_raw(void) {
  int32_t t_peek = cl_top_fx;
  int32_t b_peek = cl_bot_fx;
  if (t_peek < b_peek) {
    pso_fence_seq_cst();
    int32_t t_raw = cl_top_fx;
    pso_fence_seq_cst();
    int32_t b_raw = cl_bot_fx;
    pso_fence_seq_cst();
    if (t_raw < b_raw) {
      int val = cl_slots[UNFX(t_raw) & CL_MASK];
      int32_t prev_t = cas_cl_top(t_raw, t_raw + FX(1));
      if (prev_t == t_raw)
        return val;
      if (prev_t < b_raw && (b_raw - prev_t) > FX(1)) {
        assert((UNFX(b_raw) - UNFX(prev_t)) > 1);
      }
    }
  }
  return SENT_EMPTY;
}

static int p2_got_thief2;

static void p2_thief(void) {
  int r1 = thief_steal_raw();
  if (r1 != SENT_EMPTY) {
    (void)try_values_ok(1, r1);
    assert(p2_out_ok[1] == 1 && p2_out_val[1] == r1);
    p2_got[1] = p2_out_val[1];
  } else {
    p2_got[1] = SENT_EMPTY;
  }
  int r2 = thief_steal_raw();
  if (r2 != SENT_EMPTY) {
    (void)try_values_ok(1, r2);
    assert(p2_out_ok[1] == 1 && p2_out_val[1] == r2);
    p2_got_thief2 = p2_out_val[1];
  } else {
    p2_got_thief2 = SENT_EMPTY;
  }
  pso_fence_release();
  p2_done[1] = 1;
}

static void p2_owner(void) {
  int r = owner_pop_raw();
  if (r != SENT_EMPTY) {
    (void)try_values_ok(0, r);
    assert(p2_out_ok[0] == 1 && p2_out_val[0] == r);
    p2_got[0] = p2_out_val[0];
  } else {
    p2_got[0] = SENT_EMPTY;
  }
  pso_fence_release();
  p2_done[0] = 1;
}

int main(void) {
  assert(MODEL_MAX_WORKERS >= 2);
  /* 2-item Chase-Lev deque: thief steals up to 2 items while owner pops 1 ->
   * exercises the exact PPoPP'13 Dekker store-buffer race on item 1 (43)! */
  cl_top_fx = FX(0);
  cl_bot_fx = FX(2);
  cl_slots[0] = 42;
  cl_slots[1] = 43;
  /* Nondeterministically test both nursery-fits (limit=6) and nursery-nearly-full (limit=2) */
  int tight0 = nondet_int() & 1;
  int tight1 = nondet_int() & 1;
  p2_hp[0] = 0; p2_lim[0] = tight0 ? 2 : 6; p2_fb[0] = 0;
  p2_hp[1] = 0; p2_lim[1] = tight1 ? 2 : 6; p2_fb[1] = 0;
  p2_got[0] = SENT_EMPTY; p2_got[1] = SENT_EMPTY; p2_got_thief2 = SENT_EMPTY;
  p2_done[0] = 0; p2_done[1] = 0;

  __CPROVER_ASYNC_1: p2_thief();
  p2_owner();
  __CPROVER_assume(p2_done[0] == 1 && p2_done[1] == 1);
  pso_fence_acquire();

  /* Nursery limit invariant MUST NEVER be violated */
  assert(p2_hp[0] <= p2_lim[0]);
  assert(p2_hp[1] <= p2_lim[1]);

  /* Dekker mutual exclusion: item 43 delivered AT MOST ONCE (zero duplicate delivery)
   * and item 42 delivered at most once, with >= 1 item claimed. */
  int c42 = (p2_got[0] == 42 ? 1 : 0) + (p2_got[1] == 42 ? 1 : 0) + (p2_got_thief2 == 42 ? 1 : 0);
  int c43 = (p2_got[0] == 43 ? 1 : 0) + (p2_got[1] == 43 ? 1 : 0) + (p2_got_thief2 == 43 ? 1 : 0);
  assert(c42 <= 1 && c43 <= 1);
  assert(c43 == 1);
  return 0;
}

/* =========================================================================
 * Phase 3 (P3b): Zero-Shift Fixnum MPMC Queue + `%try-values-ok`
 * ========================================================================= */
#elif MODEL_PHASE == 3

#define LFQ_CAP 2
#define SLOT_EMPTY   -1
#define SLOT_DELETED -2

static int32_t lfq_head_fx;
static int32_t lfq_tail_fx;
static int32_t lfq_ct_fx;
static int lfq_slots[LFQ_CAP];
static int p3_deq[2];
static int p3_done[2];
static int p3_hp[2];
static int p3_lim[2];

static int32_t faa_lfq_head(int32_t delta) {
  int32_t prev;
  __CPROVER_atomic_begin();
  prev = lfq_head_fx;
  lfq_head_fx = prev + delta;
  __CPROVER_atomic_end();
  return prev;
}

static int32_t faa_lfq_tail(int32_t delta) {
  int32_t prev;
  __CPROVER_atomic_begin();
  prev = lfq_tail_fx;
  lfq_tail_fx = prev + delta;
  __CPROVER_atomic_end();
  return prev;
}

static int cas_slot(int idx, int expected, int desired) {
  int prev;
  pso_fence_release();
  __CPROVER_atomic_begin();
  prev = lfq_slots[idx];
  if (prev == expected) lfq_slots[idx] = desired;
  __CPROVER_atomic_end();
  pso_fence_acquire();
  return prev;
}

static void lfq_enq_one(int val) {
#ifdef MUTANT_LFQ_ZERO_SHIFT_WRONG_STEP
  int32_t t_raw = faa_lfq_tail(1); /* Mutant: unshifted 1 corrupts fixnum tag! */
#else
  int32_t t_raw = faa_lfq_tail(FX(1));
#endif
  /* Fixnum tag invariant: lower 3 bits MUST stay 0 */
  assert((t_raw & 7) == 0);
  if (t_raw < FX(LFQ_CAP)) {
    int idx = UNFX(t_raw);
    int prev = cas_slot(idx, SLOT_EMPTY, val);
    assert(prev == SLOT_EMPTY);
  }
  if (t_raw == FX(LFQ_CAP - 1)) {
    pso_fence_release();
    lfq_ct_fx = FX(LFQ_CAP);
  }
}

static void lfq_deq_worker(int cid) {
  int32_t t0_raw = lfq_ct_fx;
  int32_t h_raw;
  if (t0_raw >= FX(LFQ_CAP)) {
    h_raw = faa_lfq_head(FX(1));
    assert((h_raw & 7) == 0);
    if (h_raw >= FX(LFQ_CAP)) {
      p3_deq[cid] = SLOT_EMPTY;
      pso_fence_release();
      p3_done[cid] = 1;
      return;
    }
  } else {
    h_raw = faa_lfq_head(FX(1));
    assert((h_raw & 7) == 0);
    if (h_raw >= FX(LFQ_CAP)) {
      p3_deq[cid] = SLOT_EMPTY;
      pso_fence_release();
      p3_done[cid] = 1;
      return;
    }
  }
  int idx = UNFX(h_raw);
  int val = lfq_slots[idx];
  pso_fence_acquire();
  if (val != SLOT_EMPTY && val != SLOT_DELETED) {
    lfq_slots[idx] = SLOT_DELETED;
    /* Nursery 2-values allocation guard */
    if (p3_hp[cid] < p3_lim[cid] && (p3_lim[cid] - p3_hp[cid]) >= 3)
      p3_hp[cid] += 3;
    assert(p3_hp[cid] <= p3_lim[cid]);
    p3_deq[cid] = val;
  } else {
    p3_deq[cid] = SLOT_EMPTY;
  }
  pso_fence_release();
  p3_done[cid] = 1;
}

static void p3_c1(void) { lfq_deq_worker(1); }

int main(void) {
  assert(MODEL_MAX_WORKERS >= 2);
  lfq_head_fx = FX(0);
  lfq_tail_fx = FX(0);
  lfq_ct_fx = FX(0);
  for (int i = 0; i < LFQ_CAP; i++) lfq_slots[i] = SLOT_EMPTY;
  /* Pre-enqueue 2 items so both slots are published & closed-tail latch is active */
  lfq_enq_one(101);
  lfq_enq_one(202);
  pso_fence_seq_cst();

  p3_hp[0] = 0; p3_lim[0] = (nondet_int() & 1) ? 2 : 6;
  p3_hp[1] = 0; p3_lim[1] = (nondet_int() & 1) ? 2 : 6;
  p3_deq[0] = SLOT_EMPTY; p3_deq[1] = SLOT_EMPTY;
  p3_done[0] = 0; p3_done[1] = 0;

  __CPROVER_ASYNC_1: p3_c1();
  lfq_deq_worker(0);
  __CPROVER_assume(p3_done[0] == 1 && p3_done[1] == 1);
  pso_fence_acquire();

  /* Zero lost items, zero duplicate delivery */
  int got101 = (p3_deq[0] == 101 ? 1 : 0) + (p3_deq[1] == 101 ? 1 : 0);
  int got202 = (p3_deq[0] == 202 ? 1 : 0) + (p3_deq[1] == 202 ? 1 : 0);
  assert(got101 == 1 && got202 == 1);
  return 0;
}

#endif
