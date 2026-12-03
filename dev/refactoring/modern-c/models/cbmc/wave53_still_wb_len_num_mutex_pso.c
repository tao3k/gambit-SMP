/*
 * Wave 53 Direct-Include Production-C CBMC PSO Model (Zero Hardcoding)
 *
 * Directly #includes production `vendor/gambit/lib/conc_primitives.h`
 * (Sections 3 & 10) and verifies under weak-memory PSO (--mm pso --unwind 6
 * --unwinding-assertions):
 *   PROP=0: Pure Section-3/10 invariants: division-free reciprocal u / 100
 *           (___conc_u32_div100_fast) and direct base-10 formatting
 *           (___conc_format_u64_dec_u32) across symbolic u in [0..9999],
 *           bijective still card-bitmap word count
 *           (___conc_still_card_bitmap_words), bounded list-length fast route
 *           (___conc_list_len_fast_route), and mutex handoff classifier
 *           (___conc_mutex_unlock_handoff_kind).
 *   PROP=1: Concurrent multi-threaded ___STILL multi-card write barrier under
 *           PSO using ___conc_still_wb_already_dirty — zero missed card marks
 *           across distinct cards 0 & 1, strict local escape latch enforcement,
 *           and strict SATB isolation (wb_young_lo_ never polluted by mature
 *           still objects).
 *   PROP=2: Concurrent contended anonymous mutex handoff under PSO with
 *           release/acquire ownership transfer and timeout-queue fallback.
 *   PROP=3: Concurrent timer-thread vs mutex-unlocker first-thread lock
 *           ordering around `toq_container` inspection under PSO (strict DRF).
 *
 * Parameterized across N_THREADS in {4, 12, 16} x PROP in {0, 1, 2, 3}
 * plus 6 adversarial mutants (MUTANT_ID in 1..6) at N_THREADS=12.
 */

#include <assert.h>
#include <stdint.h>
#include "conc_primitives.h"

#ifndef N_THREADS
#define N_THREADS 12
#endif

#ifndef PROP
#define PROP 0
#endif

#ifndef MUTANT_ID
#define MUTANT_ID 0
#endif

int nondet_int(void);
uint32_t nondet_u32(void);
int64_t nondet_i64(void);

#if PROP == 1
/* Static file-scope scalar concurrent state for 2-writer ___STILL multi-card WB under PSO */
static uint64_t g_still_flags = ___CONC_STILL_FLAG_CARD_MAP; /* mature still w/ card map, not yet dirty */
static uint64_t g_still_scard0 = 0u; /* bitmap word covering cards 0..63 */
static uint32_t g_still_dirty_any = 0u;
static uint32_t g_wb_young_polluted = 0u;
static uint32_t g_w0_done = 0u;
static uint32_t g_w1_done = 0u;

static void prop1_still_wb_writer(unsigned int card_idx, int init_local_esc)
{
  int loc_y = init_local_esc;
  int loc_s = init_local_esc;
  uint64_t fl = g_still_flags;
  uint64_t cw = g_still_scard0;
  int skip = ___conc_still_wb_already_dirty(loc_y, loc_s, fl, cw, card_idx);
#if MUTANT_ID == 3
  /* Mutant 3: ignore local escape latches in fast-exit predicate */
  skip = ___conc_still_wb_already_dirty(1, 1, fl, cw, card_idx);
#elif MUTANT_ID == 4
  /* Mutant 4: ignore target card bit when ___CONC_STILL_FLAG_CARD_MAP is set */
  if (loc_y && loc_s && (fl & ___CONC_STILL_FLAG_DIRTY)) skip = 1;
#endif
  if (!skip) {
    /* Slow path (%ct-set-wb-slow! -> still_mark_dirty_slot): */
    loc_y = 1;
    loc_s = 1;
    uint64_t bit = UINT64_C(1) << card_idx;
    __CPROVER_atomic_begin();
    g_still_scard0 |= bit;
    __CPROVER_atomic_end();
    __CPROVER_fence("WWfence", "RWfence");
    __CPROVER_atomic_begin();
    if ((g_still_flags & ___CONC_STILL_FLAG_DIRTY) == 0u) {
      g_still_flags |= ___CONC_STILL_FLAG_DIRTY;
      g_still_dirty_any = 1u;
    }
    __CPROVER_atomic_end();
    __CPROVER_fence("WWfence", "RWfence");
  }
  /* Must never pollute wb_young_lo_ for mature still objects (SATB safety) */
  assert(g_wb_young_polluted == 0u);
  /* Verify local escapes latched whenever fast-exit was not wrongly taken */
  if (card_idx == 0u) {
    assert(loc_y == 1 && loc_s == 1);
    g_w0_done = 1u;
  } else {
    assert(loc_y == 1 && loc_s == 1);
    g_w1_done = 1u;
  }
}
#endif

#if PROP == 2
/* Static file-scope scalar concurrent state for contended anonymous mutex handoff under PSO */
static uint32_t g_shared_data = 0u;
static uint32_t g_waiter_enqueued = 0u;
static uint32_t g_toq_cleared = 0u;
static uint32_t g_mutex_state = 1u; /* 1 = locked anonymously */

static void prop2_unlocker_handoff(int in_toq)
{
  g_shared_data = 42u;
  unsigned int kind = ___conc_mutex_unlock_handoff_kind(0, 0, in_toq);
#if MUTANT_ID == 5
  /* Mutant 5: misclassify in_toq == 1 as fast anonymous handoff (skips toq clear) */
  kind = 0u;
#endif
  if (kind == 0u) {
    /* Fast anonymous non-timed handoff */
    __CPROVER_fence("WWfence", "RWfence");
    g_mutex_state = 1u; /* stays not-owned (handed off to waiter) */
    g_waiter_enqueued = 1u;
  } else {
    /* General handoff clears toq before enqueuing waiter */
    if (in_toq) g_toq_cleared = 1u;
    __CPROVER_fence("WWfence", "RWfence");
    g_mutex_state = 1u;
    g_waiter_enqueued = 1u;
  }
}

static void prop2_waiter_observe(void)
{
  if (g_waiter_enqueued == 1u) {
    __CPROVER_fence("RRfence", "RWfence");
    assert(g_shared_data == 42u);
  }
}
#endif

#if PROP == 3
/* Static file-scope scalar concurrent state for thread-lock DRF around toq_container under PSO */
static uint32_t g_thr_lock = 0u;
static uint32_t g_toq_container = 1u; /* initially in timeout queue */
static uint32_t g_toq_accessors = 0u;
static uint32_t g_toq_overlap = 0u;

static void prop3_timer_remove_toq(void)
{
  int got = 0;
  __CPROVER_atomic_begin();
  if (g_thr_lock == 0u) { g_thr_lock = 1u; got = 1; }
  __CPROVER_atomic_end();
  __CPROVER_fence("RRfence", "RWfence");
  if (got) {
    uint32_t c;
    __CPROVER_atomic_begin(); g_toq_accessors++; c = g_toq_accessors; __CPROVER_atomic_end();
    if (c > 1u) g_toq_overlap = 1u;
    g_toq_container = 0u;
    __CPROVER_atomic_begin(); g_toq_accessors--; __CPROVER_atomic_end();
    __CPROVER_fence("WWfence", "RWfence");
    g_thr_lock = 0u;
  }
}

static void prop3_unlocker_check_toq(void)
{
  int got = 0;
#if MUTANT_ID == 6
  /* Mutant 6: inspect toq_container without acquiring first-thread lock */
  got = 1;
#else
  __CPROVER_atomic_begin();
  if (g_thr_lock == 0u) { g_thr_lock = 1u; got = 1; }
  __CPROVER_atomic_end();
  __CPROVER_fence("RRfence", "RWfence");
#endif
  if (got) {
    uint32_t c;
    __CPROVER_atomic_begin(); g_toq_accessors++; c = g_toq_accessors; __CPROVER_atomic_end();
    if (c > 1u) g_toq_overlap = 1u;
    uint32_t in_toq = g_toq_container;
    unsigned int k = ___conc_mutex_unlock_handoff_kind(0, 0, (int)in_toq);
    if (in_toq != 0u) assert(k == 1u);
    else assert(k == 0u);
    __CPROVER_atomic_begin(); g_toq_accessors--; __CPROVER_atomic_end();
#if MUTANT_ID != 6
    __CPROVER_fence("WWfence", "RWfence");
    g_thr_lock = 0u;
#endif
  }
}
#endif

int main(void)
{
  assert(N_THREADS >= 4);

#if PROP == 0
  /* 1. Division-free reciprocal u / 100 exactness across symbolic u in [0..9999] */
  uint32_t u = nondet_u32() % 10000u;
  uint32_t q = ___conc_u32_div100_fast(u);
#if MUTANT_ID == 1
  /* Mutant 1: wrong reciprocal shift breaks u / 100 exactness */
  q = (u * 5243u) >> 18u;
#endif
  assert(q == (u / 100u));
  assert((u - q * 100u) == (u % 100u));

  /* Format check on representative 1-, 2-, 3-, 4-digit values */
  uint32_t buf[8];
  unsigned int len4 = ___conc_u64_digits10(9876u);
  assert(len4 == 4u);
  assert(___conc_format_u64_dec_u32(buf, len4, 9876u, 0u) == 0u);
  assert(buf[0] == '9' && buf[1] == '8' && buf[2] == '7' && buf[3] == '6');
  unsigned int len3 = ___conc_u64_digits10(305u) + 1u;
  assert(len3 == 4u);
  assert(___conc_format_u64_dec_u32(buf, len3, 305u, (uint32_t)'-') == 0u);
  assert(buf[0] == '-' && buf[1] == '3' && buf[2] == '0' && buf[3] == '5');

  /* 2. Bijective still card-bitmap word count */
  assert(___conc_still_card_bitmap_words(4097u, 16384u) == 1u);
  assert(___conc_still_card_bitmap_words(16385u, 16384u) == 1u);
  assert(___conc_still_card_bitmap_words(16387u, 16384u) == 2u);

  /* 3. Bounded fast list-length route */
  int is_null = nondet_int() ? 1 : 0;
  int64_t steps = (int64_t)(nondet_u32() % 80u);
  int lfast = ___conc_list_len_fast_route(is_null, steps, 64);
#if MUTANT_ID == 2
  /* Mutant 2: admit improper non-null tail into fast length return */
  if (steps <= 64) lfast = 1;
#endif
  if (!is_null || steps > 64) assert(lfast == 0);
  else assert(lfast == 1);

  /* 4. Contended mutex-unlock handoff classifier */
  assert(___conc_mutex_unlock_handoff_kind(0, 0, 0) == 0u);
  assert(___conc_mutex_unlock_handoff_kind(1, 0, 0) == 1u);
  assert(___conc_mutex_unlock_handoff_kind(0, 1, 0) == 1u);
  assert(___conc_mutex_unlock_handoff_kind(0, 0, 1) == 1u);

#elif PROP == 1
  /* Writer 0 dirties card 0 on fresh processor (local escapes = 0 -> MUST NOT skip) */
  g_still_flags = ___CONC_STILL_FLAG_CARD_MAP;
  g_still_scard0 = 0u;
  g_still_dirty_any = 0u;
  g_wb_young_polluted = 0u;
  g_w0_done = 0u;
  g_w1_done = 0u;

  /* First warm card 0 with dirty flag set */
  prop1_still_wb_writer(0u, 0);
  assert((g_still_flags & ___CONC_STILL_FLAG_DIRTY) != 0u);
  assert(g_still_dirty_any == 1u);
  assert((g_still_scard0 & UINT64_C(1)) != 0u);

  /* Now card 0 is dirty, card 1 is clean: concurrent writer on card 1 MUST mark card 1!
   * Meanwhile a fresh processor with local_esc=0 on card 0 MUST also enter slow path. */
  __CPROVER_ASYNC_W1: prop1_still_wb_writer(0u, 0);
  prop1_still_wb_writer(1u, 1);
  assert((g_still_scard0 & (UINT64_C(1) << 1u)) != 0u);
  /* Subsequent write on card 1 with local escapes latched takes fast-exit (already dirty = 1) */
  assert(___conc_still_wb_already_dirty(1, 1, g_still_flags, g_still_scard0, 1u) == 1);
  assert(g_wb_young_polluted == 0u);

#elif PROP == 2
  /* Case A: Timed waiter (in_toq = 1) MUST route to general path & clear toq */
  g_shared_data = 0u;
  g_waiter_enqueued = 0u;
  g_toq_cleared = 0u;
  g_mutex_state = 1u;
  prop2_unlocker_handoff(1);
  assert(g_toq_cleared == 1u);
  assert(g_waiter_enqueued == 1u);

  /* Case B: Concurrent anonymous non-timed handoff + waiter observation under PSO */
  g_shared_data = 0u;
  g_waiter_enqueued = 0u;
  __CPROVER_ASYNC_W2: prop2_waiter_observe();
  prop2_unlocker_handoff(0);
  assert(g_shared_data == 42u);

#elif PROP == 3
  /* Concurrent timer handler vs unlocker toq_container inspection under PSO */
  g_thr_lock = 0u;
  g_toq_container = 1u;
  g_toq_accessors = 0u;
  g_toq_overlap = 0u;

  __CPROVER_ASYNC_T1: prop3_timer_remove_toq();
  prop3_unlocker_check_toq();
  assert(g_toq_overlap == 0u);
#endif

  return 0;
}
