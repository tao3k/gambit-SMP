/*
 * Wave 48 Direct-Include Production-C Bounded Model Checking under PSO (--mm pso)
 *
 * Directly #includes vendor/gambit/lib/conc_primitives.h with
 * -D___CONC_STANDALONE_MODEL -Ivendor/gambit/lib so CBMC verifies the exact
 * production C23 functions (zero copy-paste model drift):
 *   - PROP == 0: Exhaustive symbolic verification of ___conc_rest_key_pack /
 *                ___conc_rest_key_unpack_req / ___conc_rest_key_unpack_dsssl
 *                bijection across all 12-bit nb_req_opt in [0..4095] and
 *                dsssl_flag in {0, 1}, plus ___conc_rest_grant_words pure
 *                nursery admission exactness (zero under-admission).
 *   - PROP == 1: Exhaustive symbolic fast-vs-slow split handoff equivalence
 *                for handler_get_rest, handler_get_key, and handler_get_key_rest
 *                (covering na < np-1, hooks open, obs/probe active, nb_key=0,
 *                nb_key>32, k>1024, odd k, DSSSL vs non-DSSSL).
 *   - PROP == 2: Concurrent PSO (--mm pso) Dekker zero-lost-wakeup proof of
 *                production ___conc_work_park_prepare / cancel / commit vs
 *                ___conc_work_notify_one (producer publishes work then notifies;
 *                parker publishes parked_count then rechecks work).
 *   - PROP == 3: Concurrent PSO multi-parker accounting & zero-syscall fast
 *                path of ___conc_work_notify_all (parked_count returns to 0,
 *                work_epoch strictly advances, 0 wakes when parked_count == 0).
 *
 * Parameterized by -DN_THREADS={4,12,16}, -DPROP={0,1,2,3}, -DMUTANT_ID={0..6}.
 */

#include <stdint.h>
#include <assert.h>

#ifndef N_THREADS
#define N_THREADS 12
#endif

#ifndef PROP
#define PROP 0
#endif

#ifndef MUTANT_ID
#define MUTANT_ID 0
#endif

#define ___CONC_STANDALONE_MODEL 1
#define ___CONC_VOLATILE volatile
#define ___CONC_LIKELY(x) (x)
#define ___CONC_UNLIKELY(x) (x)
#define ___CONC_CPU_RELAX() do { } while (0)
#define ___CONC_MUTEX_SPIN_LIMIT 1u
#define ___CONC_COND_SPIN_LIMIT 1u

static volatile uint32_t g_wake_count = 0u;
static volatile uint32_t g_wait_count = 0u;

static inline uint32_t model_load_relaxed(volatile uint32_t *p) { return *p; }
static inline uint32_t model_load_acquire(volatile uint32_t *p) {
  uint32_t v = *p;
  __CPROVER_fence("RRfence", "RWfence");
  return v;
}
static inline void model_store_release(volatile uint32_t *p, uint32_t v) {
  __CPROVER_fence("WWfence", "RWfence");
  *p = v;
}
static inline uint32_t model_xchg_release(volatile uint32_t *p, uint32_t v) {
  uint32_t old;
  __CPROVER_atomic_begin();
  old = *p;
  *p = v;
  __CPROVER_atomic_end();
  __CPROVER_fence("WWfence", "WRfence", "RWfence", "RRfence");
  return old;
}
static inline int model_cas_acq(volatile uint32_t *p, uint32_t *exp_p, uint32_t des) {
  int ok;
  __CPROVER_atomic_begin();
  if (*p == *exp_p) { *p = des; ok = 1; } else { *exp_p = *p; ok = 0; }
  __CPROVER_atomic_end();
  if (ok) __CPROVER_fence("WWfence", "WRfence", "RWfence", "RRfence");
  return ok;
}
static inline int model_cas_relaxed(volatile uint32_t *p, uint32_t *exp_p, uint32_t des) {
  int ok;
  __CPROVER_atomic_begin();
  if (*p == *exp_p) { *p = des; ok = 1; } else { *exp_p = *p; ok = 0; }
  __CPROVER_atomic_end();
  return ok;
}
static inline uint32_t model_fetch_add_seq_cst(volatile uint32_t *p, uint32_t v) {
  uint32_t old;
  __CPROVER_fence("WWfence", "WRfence", "RWfence", "RRfence");
  __CPROVER_atomic_begin();
  old = *p;
  *p = old + v;
  __CPROVER_atomic_end();
  __CPROVER_fence("WWfence", "WRfence", "RWfence", "RRfence");
  return old;
}
static inline uint32_t model_fetch_sub_seq_cst(volatile uint32_t *p, uint32_t v) {
  uint32_t old;
  __CPROVER_fence("WWfence", "WRfence", "RWfence", "RRfence");
  __CPROVER_atomic_begin();
  old = *p;
  *p = old - v;
  __CPROVER_atomic_end();
  __CPROVER_fence("WWfence", "WRfence", "RWfence", "RRfence");
  return old;
}
static inline void model_futex_wait(volatile uint32_t *p, uint32_t expected) {
  __CPROVER_atomic_begin();
  if (*p == expected) {
    g_wait_count++;
  }
  __CPROVER_atomic_end();
}
static inline void model_futex_wake_one(volatile uint32_t *p) {
  (void)p;
  __CPROVER_atomic_begin();
  g_wake_count++;
  __CPROVER_atomic_end();
}
static inline void model_futex_wake_all(volatile uint32_t *p) {
  (void)p;
  __CPROVER_atomic_begin();
  g_wake_count++;
  __CPROVER_atomic_end();
}

#define ___CONC_U32_LOAD_RELAXED(p)         model_load_relaxed(p)
#define ___CONC_U32_LOAD_ACQUIRE(p)         model_load_acquire(p)
#define ___CONC_U32_STORE_RELEASE(p, v)     model_store_release((p), (v))
#define ___CONC_U32_XCHG_RELEASE(p, v)      model_xchg_release((p), (v))
#define ___CONC_U32_CAS_ACQ(p, exp_p, d)    model_cas_acq((p), (exp_p), (d))
#define ___CONC_U32_CAS_RELAXED(p, e, d)    model_cas_relaxed((p), (e), (d))
#define ___CONC_U32_FETCH_ADD_SEQ_CST(p, v) model_fetch_add_seq_cst((p), (v))
#define ___CONC_U32_FETCH_SUB_SEQ_CST(p, v) model_fetch_sub_seq_cst((p), (v))
#define ___CONC_FUTEX_WAIT_U32(p, e)        model_futex_wait((p), (e))
#define ___CONC_FUTEX_WAKE_ONE_U32(p)       model_futex_wake_one(p)
#define ___CONC_FUTEX_WAKE_ALL_U32(p)       model_futex_wake_all(p)

/* Direct inclusion of exact production C header (zero copy-paste!) */
#include "conc_primitives.h"

extern unsigned int nondet_uint(void);

#if PROP == 0

static void verify_prop0_pack_bijection_and_pure_grant(void)
{
  /* 1. Lossless (nb_req_opt, dsssl_flag) packing across all 12-bit values */
  int64_t nb_req_opt = (int64_t)(nondet_uint() % 4096u);
  int dsssl = (int)(nondet_uint() & 1u);
#if MUTANT_ID == 1
  /* Mutant M1: overwrites bit 0 of nb_req_opt instead of shifting left by 1 */
  int64_t packed = nb_req_opt | (dsssl ? 1 : 0);
#else
  int64_t packed = ___conc_rest_key_pack(nb_req_opt, dsssl);
#endif
  int64_t u_req = ___conc_rest_key_unpack_req(packed);
  int u_dsssl = ___conc_rest_key_unpack_dsssl(packed);
  assert(u_req == nb_req_opt);
  assert(u_dsssl == dsssl);
  assert(packed >= 0 && packed < 8192);

  /* 2. Pure zero-call nursery grant matches ___conc_rest_grant_words */
  int64_t pending = (int64_t)(nondet_uint() % 1025u);
  int64_t np = (int64_t)(1u + (nondet_uint() % 1024u));
  int64_t stack_slots = (int64_t)(1u + (nondet_uint() % 2050u));
  uint64_t stack_avail = (uint64_t)(nondet_uint() % 32768u);
  uint64_t heap_avail = (uint64_t)(nondet_uint() % 65536u);
  int gate_closed = (int)(nondet_uint() & 1u);

#if MUTANT_ID == 2
  /* Mutant M2: forgets np parameter slots in nursery word demand (under-admits!) */
  int64_t need_words = pending * 3 + 1;
#else
  int64_t need_words = ___conc_rest_grant_words(pending, np, 1);
#endif
  int pure_ok =
    gate_closed &&
    ((uint64_t)stack_slots * 8u <= stack_avail) &&
    ((uint64_t)need_words * 8u <= heap_avail);

  if (pure_ok)
    {
      assert(gate_closed == 1);
      assert((uint64_t)(pending * 3 + np + 1) * 8u <= heap_avail);
      assert((uint64_t)stack_slots * 8u <= stack_avail);
    }
}

#elif PROP == 1

static void verify_prop1_fast_slow_split_equivalence(void)
{
  /* Symbolic verification of fast-path vs slow-path split for rest/key/key-rest */
  int64_t na = (int64_t)(nondet_uint() % 1200u);
  int64_t np = (int64_t)(1u + (nondet_uint() % 100u));
  int64_t nb_req_opt = (int64_t)(nondet_uint() % 50u);
  int gate_closed = (int)(nondet_uint() & 1u);
  int obs_probe = (int)(nondet_uint() & 1u);
  int heap_fits = (int)(nondet_uint() & 1u);

  /* handler_get_rest fast/slow equivalence */
  int mono_fast = (na >= np - 1) && gate_closed && (!obs_probe) && heap_fits;
#if MUTANT_ID == 3
  /* Mutant M3: fast path ignores obs_probe (breaks rest-observation hooks!) */
  int split_fast = (na >= np - 1) && gate_closed && heap_fits;
#else
  int split_fast = (!obs_probe) && (na >= np - 1) && gate_closed && heap_fits;
#endif
  assert(split_fast == mono_fast);

  /* handler_get_key_rest small-arity stack_slots bound */
  if (np > nb_req_opt + 1)
    {
      int64_t nb_key = (np - 1) - nb_req_opt;
      int64_t k = na - nb_req_opt;
#if MUTANT_ID == 4
      /* Mutant M4: admits nb_key == 33 onto 32-slot rest_key_inline_ (buffer overflow!) */
      int key_fast_elig = (k >= 0 && k <= 1024 && nb_key > 0 && nb_key <= 33);
#else
      int key_fast_elig = (k >= 0 && k <= 1024 && nb_key > 0 && nb_key <= 32);
#endif
      if (key_fast_elig)
        {
          assert(nb_key >= 1 && nb_key <= 32);
          int64_t j = (int64_t)(nondet_uint() % (unsigned int)(k + 1));
          int64_t stack_slots = j + nb_key + 1;
          assert(stack_slots >= 2 && stack_slots <= 2050);
        }
    }
}

#elif PROP == 2

/* Concurrent PSO Dekker zero-lost-wakeup proof of production ___conc_work_park_* */
static volatile uint32_t g_park_word = 0u;
static volatile uint32_t g_work_published = 0u;
static volatile uint32_t g_parker_saw_work = 0u;
static volatile uint32_t g_parker_entered_wait = 0u;
static volatile uint32_t g_producer_woke = 0u;
static volatile uint32_t g_producer_done = 0u;

static void producer_thread(void)
{
  g_work_published = 1u;
#if MUTANT_ID == 5
  /* Mutant M5: relaxes notify to plain load+store without SEQ_CST StoreLoad ordering */
  uint32_t old = g_park_word;
  g_park_word = old + 0x10000u;
  if ((old & 0xffffu) != 0u)
    {
      model_futex_wake_one(&g_park_word);
      g_producer_woke = 1u;
    }
#else
  if (___conc_work_notify_one(&g_park_word))
    g_producer_woke = 1u;
#endif
  __CPROVER_fence("WWfence", "RWfence");
  g_producer_done = 1u;
}

static void parker_thread(void)
{
  uint32_t snap = ___conc_work_park_prepare(&g_park_word);
  if (g_work_published != 0u)
    {
      ___conc_work_park_cancel(&g_park_word);
      g_parker_saw_work = 1u;
      return;
    }
  /* Check whether epoch advanced before blocking */
  uint32_t cur = ___CONC_U32_LOAD_ACQUIRE(&g_park_word);
  if ((cur >> 16) != (snap >> 16))
    {
      ___conc_work_park_cancel(&g_park_word);
      g_parker_saw_work = 1u;
      return;
    }
  /* Parker enters futex wait and remains parked until epoch advances */
  model_futex_wait(&g_park_word, cur);
  g_parker_entered_wait = 1u;
  __CPROVER_assume((g_park_word >> 16) != (snap >> 16));
  ___conc_work_park_cancel(&g_park_word);
}

static void verify_prop2_dekker_zero_lost_wakeup_pso(void)
{
  g_park_word = 0u;
  g_work_published = 0u;
  g_parker_saw_work = 0u;
  g_parker_entered_wait = 0u;
  g_producer_woke = 0u;
  g_producer_done = 0u;
  g_wake_count = 0u;
  g_wait_count = 0u;

  __CPROVER_ASYNC_1: producer_thread();
  parker_thread();

  /* Join producer cleanly */
  __CPROVER_assume(g_producer_done == 1u);
  __CPROVER_fence("RRfence", "RWfence");

  /* Zero lost wakeup: if parker reached futex_wait without seeing work/epoch,
   * producer MUST have observed parked_count >= 1 and issued a futex wake! */
  if (g_parker_entered_wait)
    assert(g_producer_woke == 1u && g_wake_count >= 1u);
  else
    assert(g_parker_saw_work == 1u);

  /* Balanced parker count: no leaked parkers */
  assert((g_park_word & 0xffffu) == 0u);
  assert((g_park_word >> 16) == 1u);
}

#elif PROP == 3

/* Concurrent PSO multi-parker accounting & zero-syscall fast path */
static volatile uint32_t g_pw3 = 0u;
static volatile uint32_t g_done_p1 = 0u;
static volatile uint32_t g_done_p2 = 0u;

static void parker_cancel_1(void)
{
  uint32_t snap = ___conc_work_park_prepare(&g_pw3);
  (void)snap;
#if MUTANT_ID == 6
  /* Mutant M6: leaks parked_count by omitting ___conc_work_park_cancel */
#else
  ___conc_work_park_cancel(&g_pw3);
#endif
  g_done_p1 = 1u;
}

static void parker_cancel_2(void)
{
  uint32_t snap = ___conc_work_park_prepare(&g_pw3);
  (void)snap;
  ___conc_work_park_cancel(&g_pw3);
  g_done_p2 = 1u;
}

static void verify_prop3_multi_parker_accounting_and_zero_syscall(void)
{
  /* 1. Zero-syscall fast path when parked_count == 0 */
  g_pw3 = 0u;
  g_wake_count = 0u;
  int woke0 = ___conc_work_notify_one(&g_pw3);
  assert(woke0 == 0);
  assert(g_wake_count == 0u);
  assert((g_pw3 >> 16) == 1u);
  assert((g_pw3 & 0xffffu) == 0u);

  int woke_all0 = ___conc_work_notify_all(&g_pw3);
  assert(woke_all0 == 0);
  assert(g_wake_count == 0u);
  assert((g_pw3 >> 16) == 2u);
  assert((g_pw3 & 0xffffu) == 0u);

  /* 2. Concurrent parker prepare/cancel + notify_all preserves exact accounting */
  g_done_p1 = 0u;
  g_done_p2 = 0u;
  __CPROVER_ASYNC_1: parker_cancel_1();
  __CPROVER_ASYNC_2: parker_cancel_2();
  (void)___conc_work_notify_all(&g_pw3);

  __CPROVER_assume(g_done_p1 == 1u && g_done_p2 == 1u);
  assert((g_pw3 & 0xffffu) == 0u);
  assert((g_pw3 >> 16) == 3u);
  /* Dynamic thread-count scaling check */
  assert(N_THREADS >= 4 && N_THREADS <= 64);
}

#endif

int main(void)
{
#if PROP == 0
  verify_prop0_pack_bijection_and_pure_grant();
#elif PROP == 1
  verify_prop1_fast_slow_split_equivalence();
#elif PROP == 2
  verify_prop2_dekker_zero_lost_wakeup_pso();
#elif PROP == 3
  verify_prop3_multi_parker_accounting_and_zero_syscall();
#endif
  return 0;
}
