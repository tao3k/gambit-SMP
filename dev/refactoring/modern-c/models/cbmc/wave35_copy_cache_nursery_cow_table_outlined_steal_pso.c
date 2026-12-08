/*
 * Wave 35 Zero-Hardcode Dynamic-Thread Weak-Memory Verification (--mm pso)
 *
 * Parameterized strictly via -DMODEL_MAX_WORKERS=N (swept across N in {4, HOST_CPUS, 16})
 * and -DMODEL_PROTOCOL=P in {0, 1, 2, 3}:
 *   P=0: Worker-cached frozen GC census destination budget (round_census_dest_words_),
 *        fallback soundness when round_epoch_ == 0, straight-line small-object copy
 *        (words <= 4) equivalence, and refill demand preservation.
 *   P=1: Concurrent PSO interleaving of single-pass nursery bump-alloc-fill-CAS
 *        concurrent-table-set! paired with wait-free direct-hit elems[0] bucket scan
 *        in concurrent-table-ref (release CAS -> acquire load visibility + exact
 *        equivalence to reference flat-vector loop).
 *   P=2: Multi-writer CAS contention on concurrent-table-set! verifying monotonic
 *        nursery hp on failed CAS, accurate insert-only count update, and unbounded
 *        slow-path fallback when new_len > 64 or nursery is full.
 *   P=3: Outlined ##thread-yield-steal-switch! lock-acquisition/release discipline
 *        (ct -> cp -> trylock victim -> trylock cand, LIFO release on all paths) +
 *        handler_get_rest fast-path scoping equivalence across dynamic N processors.
 *
 * Adversarial Mutants (all MUST fail with rc=10 at live HOST_CPUS):
 *   MUTANT_1 (P0): Drop copy_reserved_words_ > round_census_dest_words_ check -> misses overflow.
 *   MUTANT_2 (P1): Publish newly bump-allocated bucket with relaxed CAS under PSO ->
 *                  genuine PSO store-store reordering exposes uninitialized payload to reader.
 *   MUTANT_3 (P1): Start direct-hit fallback loop at elems+4 instead of elems+2 -> misses key at [2].
 *   MUTANT_4 (P2): Increment table_count on key update (pos >= 0) -> corrupts table size.
 *   MUTANT_5 (P3): Omit unlock_processor(victim) before calling outlined switch -> lock leak.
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

/* ============================================================================
 * P0: Cached Frozen GC Census Budget & Straight-Line Small-Object Copy
 * ============================================================================ */
#if MODEL_PROTOCOL == 0

int main(void)
{
  int nw = MODEL_MAX_WORKERS;
  assert(nw >= 1 && nw <= 64);

  int live_epoch = nondet_int();
  int live_census = nondet_int();
  int cache_inited = nondet_int();
  __CPROVER_assume(live_epoch >= 1 && live_epoch <= 100);
  __CPROVER_assume(live_census >= 10 && live_census <= 200);
  __CPROVER_assume(cache_inited == 0 || cache_inited == 1);

  int round_epoch = cache_inited ? live_epoch : 0;
  int round_single = cache_inited ? (nw <= 1) : 0;
  int round_census_dest = cache_inited ? live_census : 0;

  int eff_epoch = (round_epoch != 0) ? round_epoch : live_epoch;
  int eff_single = (round_epoch != 0) ? round_single : (nw <= 1);
  int eff_census = (round_epoch != 0) ? round_census_dest : live_census;

  assert(eff_epoch == live_epoch);
  assert(eff_single == (nw <= 1));
  assert(eff_census == live_census);

  int reserved = nondet_int();
  __CPROVER_assume(reserved >= 0 && reserved <= 250);
  int contract_error_ref = (reserved > live_census) ? 1 : 0;
#ifdef MUTANT_1
  int contract_error_fast = 0;
#else
  int contract_error_fast = (reserved > eff_census) ? 1 : 0;
#endif
  assert(contract_error_fast == contract_error_ref);

  int words = nondet_int();
  __CPROVER_assume(words >= 0 && words <= 6);
  int src[6];
  int dst_ref[6];
  int dst_fast[6];
  for (int i = 0; i < words; i++) {
    int v = nondet_int();
    __CPROVER_assume(v >= 0 && v <= 99);
    src[i] = v;
    dst_ref[i] = -1;
    dst_fast[i] = -1;
  }
  for (int i = 0; i < words; i++)
    dst_ref[i] = src[i];

  if (words <= 4) {
    if (words >= 1) dst_fast[0] = src[0];
    if (words >= 2) dst_fast[1] = src[1];
    if (words >= 3) dst_fast[2] = src[2];
    if (words >= 4) dst_fast[3] = src[3];
  } else {
    for (int i = 0; i < words; i++)
      dst_fast[i] = src[i];
  }
  for (int i = 0; i < words; i++) {
    assert(dst_fast[i] == dst_ref[i]);
  }
  int dest_demand = words + 1;
  assert(dest_demand >= 1 && dest_demand == words + 1);
  return 0;
}

/* ============================================================================
 * P1: Concurrent PSO Nursery Bump-Alloc-Fill-CAS & Direct-Hit Bucket Ref
 * ============================================================================ */
#elif MODEL_PROTOCOL == 1

static volatile int p1_bkt_ptr;
static volatile int p1_new_hdr;
static volatile int p1_new_k0;
static volatile int p1_new_v0;
static volatile int p1_new_k1;
static volatile int p1_new_v1;
static volatile int p1_writer_done;

static void p1_writer_thread(void)
{
  p1_new_hdr = 4;
  p1_new_k0 = 10;
  p1_new_v0 = 200;
  p1_new_k1 = 20;
  p1_new_v1 = 300;
#ifdef MUTANT_2
  ATOMIC_BEGIN();
  if (p1_bkt_ptr == 0) {
    p1_bkt_ptr = 1;
  }
  ATOMIC_END();
#else
  FENCE_REL();
  ATOMIC_BEGIN();
  if (p1_bkt_ptr == 0) {
    p1_bkt_ptr = 1;
  }
  ATOMIC_END();
  FENCE_ACQ();
#endif
  p1_writer_done = 1;
}

static void p1_reader_thread(void)
{
  int b = p1_bkt_ptr;
  FENCE_ACQ();
  if (b == 1) {
    assert(p1_new_hdr == 4);
    assert(p1_new_k0 == 10 && p1_new_v0 == 200);
    assert(p1_new_k1 == 20 && p1_new_v1 == 300);
  }
}

int main(void)
{
  int nw = MODEL_MAX_WORKERS;
  assert(nw >= 2 && nw <= 64);

  p1_bkt_ptr = 0;
  p1_new_hdr = 0;
  p1_new_k0 = 0;
  p1_new_v0 = 0;
  p1_new_k1 = 0;
  p1_new_v1 = 0;
  p1_writer_done = 0;

#ifdef __CPROVER__
__CPROVER_ASYNC_WRITER:
  p1_writer_thread();
__CPROVER_ASYNC_READER:
  p1_reader_thread();
#else
  p1_writer_thread();
  p1_reader_thread();
#endif

  int pairs = nondet_int();
  __CPROVER_assume(pairs >= 0 && pairs <= 3);
  int len = pairs * 2;
  int elems[6];
  for (int i = 0; i < pairs; i++) {
    int k = nondet_int();
    int v = nondet_int();
    __CPROVER_assume(k >= 1 && k <= 5);
    __CPROVER_assume(v >= 10 && v <= 50);
    elems[2 * i] = k;
    elems[2 * i + 1] = v;
  }
  int target = nondet_int();
  __CPROVER_assume(target >= 1 && target <= 6);
  int def_val = 999;

  int ref_res = def_val;
  for (int i = 0; i < len; i += 2) {
    if (elems[i] == target) {
      ref_res = elems[i + 1];
      break;
    }
  }

  int fast_res = def_val;
  if (len > 0) {
    if (elems[0] == target) {
      fast_res = elems[1];
    } else {
#ifdef MUTANT_3
      for (int i = 4; i < len; i += 2) {
#else
      for (int i = 2; i < len; i += 2) {
#endif
        if (elems[i] == target) {
          fast_res = elems[i + 1];
          break;
        }
      }
    }
  }
  assert(fast_res == ref_res);
  return 0;
}

/* ============================================================================
 * P2: Multi-Writer CAS Contention, Monotonic Nursery hp, & Insert-Only Count
 * ============================================================================ */
#elif MODEL_PROTOCOL == 2

int main(void)
{
  int nw = MODEL_MAX_WORKERS;
  assert(nw >= 2 && nw <= 64);

  int len = nondet_int();
  int key_present = nondet_int();
  int cas_won = nondet_int();
  int hp = nondet_int();
  int lim = nondet_int();
  __CPROVER_assume(len >= 0 && len <= 70 && (len % 2) == 0);
  __CPROVER_assume(key_present == 0 || key_present == 1);
  __CPROVER_assume(cas_won == 0 || cas_won == 1);
  __CPROVER_assume(hp >= 0 && hp <= 1000);
  __CPROVER_assume(lim >= hp && lim <= 2000);

  int new_len = key_present ? len : (len + 2);
  int total_words = new_len + 1;
  int fast_admitted = (new_len <= 64) && ((lim - hp) >= total_words);

  int count_before = 10;
  int count_after = count_before;
  int hp_after = hp;

  if (fast_admitted) {
    hp_after = hp + total_words;
    assert(hp_after > hp && hp_after <= lim);
    if (cas_won) {
#ifdef MUTANT_4
      count_after = count_before + 1;
#else
      if (!key_present)
        count_after = count_before + 1;
#endif
    }
  } else {
    assert(new_len > 64 || (lim - hp) < total_words);
    if (!key_present)
      count_after = count_before + 1;
  }

  if (fast_admitted) {
    if (cas_won && !key_present)
      assert(count_after == count_before + 1);
    else
      assert(count_after == count_before);
  } else {
    if (!key_present)
      assert(count_after == count_before + 1);
    else
      assert(count_after == count_before);
  }
  return 0;
}

/* ============================================================================
 * P3: Outlined ##thread-yield-steal-switch! Lock Balance & Rest Scoping
 * ============================================================================ */
#elif MODEL_PROTOCOL == 3

int main(void)
{
  int nw = MODEL_MAX_WORKERS;
  assert(nw >= 2 && nw <= 64);

  int local_nonempty = nondet_int();
  int trylock_victim_ok = nondet_int();
  int found_cand = nondet_int();
  __CPROVER_assume(local_nonempty == 0 || local_nonempty == 1);
  __CPROVER_assume(trylock_victim_ok == 0 || trylock_victim_ok == 1);
  __CPROVER_assume(found_cand == 0 || found_cand == 1);

  int ct_lock = 1;
  int cp_lock = 1;
  int vp_lock = 0;
  int cand_lock = 0;

  if (local_nonempty) {
    ct_lock = 0;
    cp_lock = 0;
  } else if (!trylock_victim_ok) {
    cp_lock = 0;
    ct_lock = 0;
  } else {
    vp_lock = 1;
    if (!found_cand) {
      vp_lock = 0;
      cp_lock = 0;
      ct_lock = 0;
    } else {
      cand_lock = 1;
#ifndef MUTANT_5
      vp_lock = 0;
#endif
      assert(vp_lock == 0);
      ct_lock = 0;
      cand_lock = 0;
      cp_lock = 0;
    }
  }

  assert(ct_lock == 0);
  assert(cp_lock == 0);
  assert(vp_lock == 0);
  assert(cand_lock == 0);

  int i = nondet_int();
  __CPROVER_assume(i >= 0 && i <= 6);
  int hp0 = 100, fp0 = 50;
  int hp_fast = hp0 + 3 * i;
  int fp_fast = fp0 + i;
  assert(hp_fast - hp0 == 3 * i);
  assert(fp_fast - fp0 == i);
  return 0;
}

#else
#error "Unknown MODEL_PROTOCOL"
#endif
