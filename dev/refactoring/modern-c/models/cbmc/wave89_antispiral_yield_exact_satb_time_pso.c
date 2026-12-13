/*
 * Wave 89 (Root Cause 67) Direct-Include CBMC PSO Model (#83)
 *
 * Directly includes production `vendor/gambit/lib/conc_primitives.h` (the
 * 7-domain star-DAG umbrella) via `-I vendor/gambit/lib` and verifies under
 * `--mm pso`:
 *   1. Concurrent 2-thread PSO SATB + concurrent marker race using exact
 *      `___conc_satb_movable_needs_log`, `___conc_satb_still_needs_log`, and
 *      `___conc_satb_exact_filter_decision` (zero lost live snapshot objects;
 *      zero false positives for cross-core young nursery objects).
 *   2. Packed-burst anti-spiral OS-hint escalation (`___conc_yield_pack_state`,
 *      `___conc_yield_streak_low`, `___conc_yield_burst_high`,
 *      `___conc_yield_streak_keep_burst`, `___conc_yield_os_hint_period`,
 *      `___conc_yield_os_hint_relax_iters`, `___conc_yield_os_hint_step`),
 *      proving bijectivity, zero overflow corruption, immediate oversubscribed
 *      escalation, and finite bounded escalation (`<= 8` steps).
 *   3. Direct real-time microsecond/nanosecond bounds and strict monotonicity
 *      (`___conc_time_usec_valid`, `___conc_time_nsec_valid`,
 *      `___conc_time_sec_usec_to_f64`, `___conc_time_sec_nsec_to_f64`).
 *
 * Targeted red-team negative mutants (`-DMUTANT=1..7`, every mutant must fail
 * verification with RC=10):
 *   MUTANT=1: Drop oversubscribed immediate escalation (return period 4 when np > host_cpus)
 *   MUTANT=2: Unclamped low-16 streak update corrupts high-16 burst bits
 *   MUTANT=3: Suppress escalation when burst reaches period (infinite spin livelock)
 *   MUTANT=4: Invert SATB movable mark-bit polarity (drop unmarked snapshot object)
 *   MUTANT=5: Ignore unmarked mature still object when sec_found == 0
 *   MUTANT=6: Accept usec == 1000000 in usec_valid (breaks strict lexicographic order)
 *   MUTANT=7: Drop address-only still Bloom filter containment (causes false negative)
 */

#include <stdint.h>
#include <assert.h>
#include "conc_primitives.h"

extern uint32_t nondet_u32(void);
extern uint64_t nondet_u64(void);
extern int64_t nondet_i64(void);
extern int nondet_int(void);

static void pso_release_fence(void)
{
  __CPROVER_fence("WWfence", "RWfence");
}

static void pso_acquire_fence(void)
{
  __CPROVER_fence("RRfence", "RWfence");
}

/* Shared PSO state for concurrent SATB mutator vs concurrent GC marker race */
static volatile uint64_t g_mark_bitmap = 0;
static volatile int g_marked_and_pushed = 0;
static volatile int g_satb_logged = 0;
static volatile uint64_t g_still_flags = 0;
static volatile int g_still_marked_and_pushed = 0;
static volatile int g_still_satb_logged = 0;

static void gc_marker_thread(void)
{
  /* Concurrent marker atomically sets mark bit 5 (release) and pushes object
   * onto mark stack; independently marks mature still object with bit 2. */
  uint64_t prev_m;
  pso_release_fence();
  __CPROVER_atomic_begin();
  prev_m = g_mark_bitmap;
  g_mark_bitmap = prev_m | (UINT64_C(1) << 5u);
  __CPROVER_atomic_end();
  if ((prev_m & (UINT64_C(1) << 5u)) == UINT64_C(0)) {
    pso_release_fence();
    g_marked_and_pushed = 1;
  }

  uint64_t prev_s;
  pso_release_fence();
  __CPROVER_atomic_begin();
  prev_s = g_still_flags;
  g_still_flags = prev_s | UINT64_C(2);
  __CPROVER_atomic_end();
  if ((prev_s & UINT64_C(2)) == UINT64_C(0)) {
    pso_release_fence();
    g_still_marked_and_pushed = 1;
  }
}

static unsigned int model_period(int64_t np, int64_t host_cpus, unsigned int thr)
{
#if defined(MUTANT) && (MUTANT == 1)
  (void)np; (void)host_cpus;
  return (thr <= 64u) ? 8u : 4u;
#else
  return ___conc_yield_os_hint_period(np, host_cpus, thr);
#endif
}

static uint32_t model_keep_burst(unsigned int next_streak, uint32_t old_packed)
{
#if defined(MUTANT) && (MUTANT == 2)
  return (old_packed & UINT32_C(0xffff0000)) + (uint32_t)next_streak;
#else
  return ___conc_yield_streak_keep_burst(next_streak, old_packed);
#endif
}

static ___conc_os_hint_step model_os_hint_step(
    uint32_t packed, int64_t np, int64_t host_cpus, unsigned int thr)
{
#if defined(MUTANT) && (MUTANT == 3)
  ___conc_os_hint_step st = ___conc_yield_os_hint_step(packed, np, host_cpus, thr);
  st.call_os_yield = 0;
  return st;
#elif defined(MUTANT) && (MUTANT == 1)
  ___conc_os_hint_step st;
  unsigned int cur_b = ___conc_yield_burst_high(packed);
  unsigned int next_b = (cur_b < 0xffffu) ? (cur_b + 1u) : 0xffffu;
  unsigned int period = model_period(np, host_cpus, thr);
  if (next_b >= period) {
    st.call_os_yield = 1;
    st.relax_iters = 0u;
    st.next_packed = UINT32_C(0);
  } else {
    st.call_os_yield = 0;
    st.relax_iters = ___conc_yield_os_hint_relax_iters(next_b);
    st.next_packed = ___conc_yield_pack_state(0u, next_b);
  }
  return st;
#else
  return ___conc_yield_os_hint_step(packed, np, host_cpus, thr);
#endif
}

static int model_satb_movable_needs_log(
    int sec_found, int sec_static, uint64_t off_w, uint64_t snap_w,
    uint64_t sec_ep, uint64_t vm_ep, uint64_t mw, unsigned int bit)
{
#if defined(MUTANT) && (MUTANT == 4)
  if (sec_found == 0 || sec_static != 0 || off_w >= snap_w || sec_ep != vm_ep)
    return 0;
  return ((mw & (UINT64_C(1) << bit)) != UINT64_C(0)) ? 1 : 0;
#else
  return ___conc_satb_movable_needs_log(
      sec_found, sec_static, off_w, snap_w, sec_ep, vm_ep, mw, bit);
#endif
}

static int model_satb_exact_decision(int sec_found, int mov_log, int still_log)
{
#if defined(MUTANT) && (MUTANT == 5)
  (void)still_log;
  return (sec_found != 0 && mov_log != 0) ? 1 : 0;
#else
  return ___conc_satb_exact_filter_decision(sec_found, mov_log, still_log);
#endif
}

static int model_usec_valid(int64_t u)
{
#if defined(MUTANT) && (MUTANT == 6)
  return (u >= INT64_C(0) && u <= INT64_C(1000000)) ? 1 : 0;
#else
  return ___conc_time_usec_valid(u);
#endif
}

int main(void)
{
  /* CRITICAL: Spawn async marker FIRST in main() under CBMC --mm pso! */
  __CPROVER_ASYNC_1: gc_marker_thread();

  /* --- 1. Concurrent PSO SATB + Marker Soundness (Movable & Still) --- */
  {
    uint64_t mw = g_mark_bitmap;
    int mov_log = model_satb_movable_needs_log(
        1, 0, UINT64_C(5), UINT64_C(100), UINT64_C(7), UINT64_C(7), mw, 5u);
    int dec_m = model_satb_exact_decision(1, mov_log, 0);
    if (dec_m) {
      pso_release_fence();
      g_satb_logged = 1;
    }

    uint64_t sf = g_still_flags;
    int st_log = ___conc_satb_still_needs_log(1, sf, UINT64_C(1), UINT64_C(2));
    int dec_s = model_satb_exact_decision(0, 0, st_log);
    if (dec_s) {
      pso_release_fence();
      g_still_satb_logged = 1;
    }

    /* Cross-core young nursery object (sec_found=0, still_found=0): MUST reject */
    int dec_young = model_satb_exact_decision(
        0,
        model_satb_movable_needs_log(0, 0, UINT64_C(5), UINT64_C(100), UINT64_C(7), UINT64_C(7), UINT64_C(0), 5u),
        ___conc_satb_still_needs_log(0, UINT64_C(0), UINT64_C(1), UINT64_C(2)));
    assert(dec_young == 0);

    /* Post-snapshot allocate-black movable object (off >= snap): MUST reject */
    int dec_black = model_satb_exact_decision(
        1,
        model_satb_movable_needs_log(1, 0, UINT64_C(100), UINT64_C(100), UINT64_C(7), UINT64_C(7), UINT64_C(0), 5u),
        1);
    assert(dec_black == 0);

    /* Static-gen mature section: MUST reject */
    int dec_static = model_satb_exact_decision(
        1,
        model_satb_movable_needs_log(1, 1, UINT64_C(5), UINT64_C(100), UINT64_C(7), UINT64_C(7), UINT64_C(0), 5u),
        1);
    assert(dec_static == 0);

    /* Unmarked snapshot-live movable object (mw == 0): MUST log */
    int dec_live_m = model_satb_exact_decision(
        1,
        model_satb_movable_needs_log(1, 0, UINT64_C(5), UINT64_C(100), UINT64_C(7), UINT64_C(7), UINT64_C(0), 5u),
        0);
    assert(dec_live_m == 1);

    /* Unmarked snapshot-live mature still object (sf == 0): MUST log */
    int dec_live_s = model_satb_exact_decision(
        0,
        0,
        ___conc_satb_still_needs_log(1, UINT64_C(0), UINT64_C(1), UINT64_C(2)));
    assert(dec_live_s == 1);

    /* If we skipped SATB logging on the concurrent race, the mark bit MUST
     * already have been flipped to 1 by the concurrent marker! */
    if (!dec_m) {
      uint64_t obs_m = g_mark_bitmap;
      pso_acquire_fence();
      assert((obs_m & (UINT64_C(1) << 5u)) != UINT64_C(0));
    }
    if (!dec_s) {
      uint64_t obs_s = g_still_flags;
      pso_acquire_fence();
      assert((obs_s & UINT64_C(2)) != UINT64_C(0));
    }
  }

  /* --- 2. Packed Empty-Yield State & Anti-Spiral OS-Hint Escalation --- */
  {
    unsigned int s = nondet_u32();
    unsigned int b = nondet_u32();
    __CPROVER_assume(s <= 0xffffu && b <= 0xffffu);
    uint32_t pk = ___conc_yield_pack_state(s, b);
    assert(___conc_yield_streak_low(pk) == s);
    assert(___conc_yield_burst_high(pk) == b);

    /* Unbounded streak overflow must NEVER corrupt high-16 burst counter */
    unsigned int big_s = nondet_u32();
    __CPROVER_assume(big_s >= 0x10000u && big_s <= 0x20000u);
    uint32_t kept = model_keep_burst(big_s, pk);
    assert(___conc_yield_burst_high(kept) == b);
    assert(___conc_yield_streak_low(kept) == 0xffffu);

    /* Oversubscribed VM MUST escalate immediately on step 1 (period == 1) */
    int64_t np_over = nondet_i64();
    int64_t hc_over = nondet_i64();
    unsigned int thr_any = nondet_u32();
    __CPROVER_assume(np_over >= 1 && np_over <= 128);
    __CPROVER_assume(hc_over >= 0 && hc_over <= 128);
    __CPROVER_assume(hc_over == 0 || np_over > hc_over);
    assert(model_period(np_over, hc_over, thr_any) == 1u);
    ___conc_os_hint_step st_ov = model_os_hint_step(pk, np_over, hc_over, thr_any);
    assert(st_ov.call_os_yield == 1);
    assert(st_ov.relax_iters == 0u);
    assert(st_ov.next_packed == UINT32_C(0));

    /* Dedicated VM (np <= host_cpus): bounded escalation in <= period <= 8 steps */
    int64_t np_ded = nondet_i64();
    int64_t hc_ded = nondet_i64();
    unsigned int thr_ded = nondet_u32();
    __CPROVER_assume(hc_ded >= 1 && hc_ded <= 64);
    __CPROVER_assume(np_ded >= 1 && np_ded <= hc_ded);
    __CPROVER_assume(thr_ded <= 512u);
    unsigned int per = model_period(np_ded, hc_ded, thr_ded);
    assert(per == 4u || per == 8u);

    uint32_t cur_pk = ___conc_yield_pack_state(0u, 0u);
    int escalated = 0;
    for (unsigned int step = 0u; step < 8u; step++) {
      ___conc_os_hint_step st = model_os_hint_step(cur_pk, np_ded, hc_ded, thr_ded);
      if (st.call_os_yield) {
        assert(st.next_packed == UINT32_C(0));
        assert(st.relax_iters == 0u);
        assert(step + 1u == per);
        escalated = 1;
        break;
      } else {
        assert(st.relax_iters >= 8u && st.relax_iters <= 32u);
        assert(___conc_yield_streak_low(st.next_packed) == 0u);
        assert(___conc_yield_burst_high(st.next_packed) == step + 1u);
        cur_pk = st.next_packed;
      }
    }
    assert(escalated == 1);
  }

  /* --- 3. Real-Time Microsecond / Nanosecond Bounds & Monotonicity --- */
  {
    int64_t s1 = nondet_i64();
    int64_t u1 = nondet_i64();
    int64_t s2 = nondet_i64();
    int64_t u2 = nondet_i64();
    __CPROVER_assume(s1 >= 0 && s1 <= 4095);
    __CPROVER_assume(s2 >= 0 && s2 <= 4095);
    __CPROVER_assume(model_usec_valid(u1) && model_usec_valid(u2));
    assert(u1 >= 0 && u1 < 1000000);
    assert(u2 >= 0 && u2 < 1000000);
    if (s1 < s2 || (s1 == s2 && u1 < u2)) {
      int64_t m1 = s1 * INT64_C(1000000) + u1;
      int64_t m2 = s2 * INT64_C(1000000) + u2;
      assert(m1 < m2);
    }
    assert(___conc_time_nsec_valid(u1 * INT64_C(1000)) == 1);
    assert(___conc_time_nsec_valid(INT64_C(1000000000)) == 0);
    assert(___conc_time_nsec_valid(INT64_C(-1)) == 0);

    /* Direct exercise of IEEE-754 double conversion helpers (exact binary half) */
    double d_u = ___conc_time_sec_usec_to_f64(INT64_C(100), INT64_C(500000));
    double d_n = ___conc_time_sec_nsec_to_f64(INT64_C(100), INT64_C(500000000));
    assert(d_u == 100.5);
    assert(d_n == 100.5);
  }

  /* --- 4. Address-Only 4096-Bit Blocked Mature-Still Bloom Filter --- */
  {
    uint64_t bloom[___CONC_STILL_BLOOM_WORDS] = {0};

    uint64_t a1 = nondet_u64();
    uint64_t a2 = nondet_u64();
    uint64_t h1 = ___conc_still_bloom_hash(a1);
    uint64_t h2 = ___conc_still_bloom_hash(a2);
    unsigned int w1 = ___conc_still_bloom_word_idx(h1);
    unsigned int w2 = ___conc_still_bloom_word_idx(h2);
    uint64_t m1 = ___conc_still_bloom_mask(h1);
    uint64_t m2 = ___conc_still_bloom_mask(h2);

    assert(w1 < ___CONC_STILL_BLOOM_WORDS);
    assert(w2 < ___CONC_STILL_BLOOM_WORDS);
    assert(m1 != UINT64_C(0));
    assert(m2 != UINT64_C(0));
    /* Empty Bloom filter rejects every pointer (zero false positives on empty set) */
    assert(___conc_still_bloom_may_contain(bloom[w1], m1) == 0);

    /* STW Initial-Mark inserts both still bases before publishing MARKING */
    bloom[w1] |= m1;
    bloom[w2] |= m2;

#if defined(MUTANT) && (MUTANT == 7)
    int hit1 = ___conc_still_bloom_may_contain(bloom[w1] ^ m1, m1);
#else
    int hit1 = ___conc_still_bloom_may_contain(bloom[w1], m1);
#endif
    int hit2 = ___conc_still_bloom_may_contain(bloom[w2], m2);
    /* Zero false negatives: every inserted mature still base MUST pass! */
    assert(hit1 == 1);
    assert(hit2 == 1);
  }

  return 0;
}
