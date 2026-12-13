/*
 * Wave 86 (Root Cause 64) — Direct-Include Production-C CBMC PSO Model (#80)
 *
 * Directly includes `vendor/gambit/lib/conc_primitives.h` (`-I vendor/gambit/lib`)
 * and verifies all 10 Section 43 inline helpers plus concurrent two-thread
 * PSO weak-memory protocols (`__CPROVER_ASYNC_1:` placed FIRST in `main()`):
 *   P1 : Two-thread PSO STW active-SATB VM counter + GCHT read-barrier gate
 *        (`___conc_satb_vm_delta`, `___conc_gcht_satb_needed`)
 *   P2 : Two-thread PSO lock-free permanent symkey read-cache publication/read
 *        (`___conc_symkey_cache_bucket`, `___conc_symkey_cache_slot`,
 *         `___conc_symkey_cache_hit`)
 *   P3 : Two-thread PSO `##thread-intr!` result + terminal `'returned` release/
 *        acquire publication + bounded adaptive spin-wait & SYNC_OP abort
 *        (`___conc_yield_intr_abort_needed`, `___conc_intr_spin_budget`,
 *         `___conc_intr_spin_continue`)
 *   P4 : O(M + n) census-free fast Major GC adaptive worker sizing & overflow-
 *        safe admission (`___conc_major_fast_target_w`, `___conc_major_fast_admit`)
 *   P5 : Permanent-object (`___PERM`) write-barrier inline-cache admissibility
 *        (`___conc_wb_perm_cache_admissible`)
 *   P6 : Backward compatibility across Sections 1..42
 *
 * Negative mutants (`-DMUTANT=1..6`, each MUST fail with CBMC RC=10):
 *   1 : GCHT read-barrier skips SATB gate during active marking
 *   2 : STW VM phase leave double-decrements active-SATB counter
 *   3 : Fast Major GC admission ignores pool_budget check
 *   4 : Symkey read-cache drops release fence before publishing pointer (PSO!)
 *   5 : Permanent WB cache admits ___PERM before local escape latch
 *   6 : Bounded intr spin-wait drops release fence / ignores SYNC_OP abort (PSO!)
 */

#include <assert.h>
#include <stdint.h>
#include "conc_primitives.h"

#ifndef MUTANT
#define MUTANT 0
#endif

extern int nondet_int(void);
extern unsigned int nondet_uint(void);
extern uint32_t nondet_u32(void);
extern uint64_t nondet_u64(void);
extern int64_t nondet_i64(void);

static void pso_release_fence(void)
{
  __CPROVER_fence("WWfence", "RWfence");
}

static void pso_acquire_fence(void)
{
  __CPROVER_fence("RRfence", "RWfence");
}

/* --- Concurrent PSO shared state (two-thread protocols P1, P2, P3) --- */
/* P1: STW active-SATB VM counter + release barrier */
static volatile int64_t g_satb_active_vms = 0;
static volatile int g_vm_marking[2] = { 0, 0 };
static volatile int g_stw_released = 0;

/* P2: Lock-free permanent symkey read-cache publish/read */
static volatile int g_sym_init_done = 0;
static volatile uint64_t g_sym_hash = 0;
static volatile int g_sym_name_id = 0;
static volatile int g_sym_cache_slot = 0; /* 0 = NULL, 1 = published perm symkey */

/* P3: ##thread-intr! request result + terminal returned release/acquire */
static volatile int g_req_result = 0;
static volatile int g_req_state = 0; /* 0=queued, 1=running, 2=returned */

static void worker_pso_publishers(void)
{
  /* P1: Coordinator enters marking on VM0 before releasing STW barrier */
  {
    int prev = g_vm_marking[0];
    int delta = ___conc_satb_vm_delta(prev, 1);
    g_vm_marking[0] = 1;
    if (delta != 0)
      {
        __CPROVER_atomic_begin();
        g_satb_active_vms += delta;
        __CPROVER_atomic_end();
      }
    pso_release_fence();
    g_stw_released = 1;
  }

  /* P2: Interner initializes permanent symkey fields BEFORE release-publishing bucket head */
  {
    unsigned int b = ___conc_symkey_table_bucket(0);
    unsigned int idx = ___conc_symkey_chain_bucket_index(UINT64_C(42), 16u);
    assert(b == 0u && idx == 11u);
    assert(___conc_symkey_seq_readable(UINT64_C(0)) == 1);
    assert(___conc_symkey_seq_readable(UINT64_C(1)) == 0);
    g_sym_hash = UINT64_C(42);
    g_sym_name_id = 77;
    g_sym_init_done = 1;
#if MUTANT != 4
    pso_release_fence();
#endif
    g_sym_cache_slot = 1;
  }

  /* P3: Target commits request result BEFORE release-storing terminal 'returned */
  {
    g_req_state = 1;
    g_req_result = 12345;
#if MUTANT != 6
    pso_release_fence();
#endif
    g_req_state = 2;
  }
}

int main(void)
{
  /* Spawn concurrent PSO publisher thread FIRST (required by CBMC 6.11). */
  __CPROVER_ASYNC_1: worker_pso_publishers();

  /* --- P1: Mutator acquires STW barrier and checks GCHT SATB gate --- */
  {
    int rel = g_stw_released;
    if (rel != 0)
      {
        pso_acquire_fence();
        int64_t cnt = g_satb_active_vms;
#if MUTANT == 1
        int gate = 0;
#else
        int gate = ___conc_gcht_satb_needed(1, cnt);
#endif
        assert(cnt >= 1);
        assert(gate == 1);
      }
  }

  /* --- P2: Concurrent lock-free reader probes permanent symkey cache --- */
  {
    int slot_val = g_sym_cache_slot;
    if (slot_val != 0)
      {
        pso_acquire_fence();
        int ok = g_sym_init_done;
        uint64_t h = g_sym_hash;
        int nid = g_sym_name_id;
        assert(ok == 1);
        assert(___conc_symkey_cache_hit(1, h == UINT64_C(42), nid == 77) == 1);
        assert(___conc_symkey_cache_hit(1, h == UINT64_C(42), nid == 99) == 0);
      }
    assert(___conc_symkey_cache_hit(0, 1, 1) == 0);
  }

  /* --- P3: Caller bounded spin-wait observes terminal returned + exact result --- */
  {
    int st = g_req_state;
    if (st == 2)
      {
        pso_acquire_fence();
        int r = g_req_result;
        assert(r == 12345);
      }
  }

  /* --- P1b: Exact multi-VM STW SATB delta telescoping & teardown --- */
  {
    int64_t cnt = 0;
    int vm0 = 0, vm1 = 0;
    assert(___conc_satb_vm_delta(0, 0) == 0);
    assert(___conc_satb_vm_delta(0, 1) == 1);
    assert(___conc_satb_vm_delta(1, 0) == -1);
    assert(___conc_satb_vm_delta(1, 1) == 0);
    assert(___conc_gcht_satb_needed(0, 0) == 0);
    assert(___conc_gcht_satb_needed(0, 2) == 0);
    assert(___conc_gcht_satb_needed(1, 0) == 0);

    cnt += ___conc_satb_vm_delta(vm0, 1); vm0 = 1;
    assert(cnt == 1 && ___conc_gcht_satb_needed(1, cnt) == 1);
    cnt += ___conc_satb_vm_delta(vm1, 1); vm1 = 1;
    assert(cnt == 2 && ___conc_gcht_satb_needed(1, cnt) == 1);
#if MUTANT == 2
    cnt += -2; vm0 = 0;
#else
    cnt += ___conc_satb_vm_delta(vm0, 0); vm0 = 0;
#endif
    assert(cnt == 1 && ___conc_gcht_satb_needed(1, cnt) == 1);
    /* Idempotent double-leave on VM0 does not underflow */
    cnt += ___conc_satb_vm_delta(vm0, 0); vm0 = 0;
    assert(cnt == 1);
    cnt += ___conc_satb_vm_delta(vm1, 0); vm1 = 0;
    assert(cnt == 0 && ___conc_gcht_satb_needed(1, cnt) == 0);
  }

  /* --- P4: O(M + n) census-free fast Major GC worker sizing & admission --- */
  {
    int w = nondet_int();
    int min_req = nondet_int();
    uint64_t upper = nondet_u64();
    uint64_t still = nondet_u64();
    uint64_t half_cap = nondet_u64();
    __CPROVER_assume(w >= 1 && w <= 64);
    __CPROVER_assume(min_req >= 1 && min_req <= w);
    __CPROVER_assume(half_cap >= 1 && half_cap <= 65536);
    __CPROVER_assume(upper <= UINT64_C(10000000));
    __CPROVER_assume(still <= UINT64_C(10000000));

    int tw = ___conc_major_fast_target_w(w, upper, still, half_cap, min_req);
    assert(tw >= 1 && tw <= w && tw >= min_req);
    assert(___conc_major_fast_target_w(8, 0, 0, 32768, 1) == 1);
    assert(___conc_major_fast_target_w(8, 16000, 0, 32768, 1) == 1);
    assert(___conc_major_fast_target_w(8, 262144, 0, 32768, 1) == 8);
    assert(___conc_major_fast_target_w(1, 262144, 0, 32768, 1) == 1);

    int n = nondet_int();
    int want_yh = nondet_int();
    int k_upper = nondet_int();
    int budget = nondet_int();
    int fast_ok = nondet_int() & 1;
    int max_stack_ok = nondet_int() & 1;
    __CPROVER_assume(n >= 0 && n <= 128);
    __CPROVER_assume(want_yh >= 0 && want_yh <= 128);
    __CPROVER_assume(k_upper >= -1 && k_upper <= 1024);
    __CPROVER_assume(budget >= -1 && budget <= 1024);

#if MUTANT == 3
    int admit = (fast_ok && max_stack_ok && n >= 1 && k_upper >= 0) ? 1 : 0;
#else
    int admit = ___conc_major_fast_admit(n, want_yh, k_upper, budget, fast_ok, max_stack_ok);
#endif
    if (admit)
      {
        assert(fast_ok == 1 && max_stack_ok == 1);
        assert(n >= 1 && want_yh >= 0 && k_upper >= 0);
        assert(n + want_yh + k_upper <= budget);
      }
    else
      {
        assert(!fast_ok || !max_stack_ok || n < 1 || want_yh < 0 ||
               k_upper < 0 || budget < 0 || n + want_yh + k_upper > budget);
      }
  }

  /* --- P5: Permanent WB cache gate + Symkey slot bounds --- */
  {
    int is_perm = nondet_int() & 1;
    int ye = nondet_int() & 1;
    int se = nondet_int() & 1;
#if MUTANT == 5
    int adm = is_perm;
#else
    int adm = ___conc_wb_perm_cache_admissible(is_perm, ye, se);
#endif
    if (adm)
      assert(is_perm == 1 && ye == 1 && se == 1);
    assert(___conc_wb_perm_cache_admissible(0, 1, 1) == 0);
    assert(___conc_wb_perm_cache_admissible(1, 1, 1) == 1);

    uint64_t h = nondet_u64();
    unsigned int nb = nondet_uint();
    __CPROVER_assume(nb >= 1u && nb <= 4096u);
    assert(___conc_symkey_table_bucket(0) == 0u);
    assert(___conc_symkey_table_bucket(1) == 1u);
    unsigned int bidx = ___conc_symkey_chain_bucket_index(h, nb);
    assert(bidx >= 1u && bidx <= nb);
    assert(___conc_symkey_chain_bucket_index(h, 0u) == 0u);
    assert(___conc_symkey_lf_step_allowed(0u, ___CONC_SYMKEY_LF_MAX_STEPS) == 1);
    assert(___conc_symkey_lf_step_allowed(___CONC_SYMKEY_LF_MAX_STEPS, ___CONC_SYMKEY_LF_MAX_STEPS) == 0);
  }

  /* --- P3b: Yield interrupt abort + bounded adaptive spin-wait --- */
  {
    assert(___conc_yield_intr_abort_needed(0u) == 0);
    uint64_t intr = nondet_u64();
    __CPROVER_assume(intr != UINT64_C(0));
    assert(___conc_yield_intr_abort_needed(intr) == 1);

    assert(___conc_intr_spin_budget(1, 1, 1) == 0u);
    assert(___conc_intr_spin_budget(8, 0, 1) == 0u);
    assert(___conc_intr_spin_budget(8, 1, 0) == 0u);
    assert(___conc_intr_spin_budget(8, 1, 1) == ___CONC_INTR_SPIN_MAX);

    unsigned int budget = ___conc_intr_spin_budget(8, 1, 1);
    unsigned int step;
    for (step = 0u; step < 40u; step++)
      {
        uint64_t sync_intr = (step == 3u) ? UINT64_C(1) : UINT64_C(0);
#if MUTANT == 6
        int cont = (step < budget) ? 1 : 0;
#else
        int cont = ___conc_intr_spin_continue(step, budget, 0, sync_intr);
#endif
        if (!cont)
          break;
      }
    assert(step == 3u);
    assert(___conc_intr_spin_continue(budget, budget, 0, 0u) == 0);
    assert(___conc_intr_spin_continue(0u, budget, 1, 0u) == 0);
  }

  /* --- P6: Backward-compatibility spot checks across Sections 1..42 --- */
  {
    assert(___conc_yield_adapt_threshold_calm512_hyst2(512u, 0u, 8, 12) == 512u);
    assert(___conc_yield_adapt_threshold_calm512_hyst2(512u, 100000u, 8, 12) == 256u);
    assert(___conc_yield_adapt_threshold_calm512_hyst2(512u, 300000u, 8, 12) == 128u);
    assert(___conc_yield_relax_iters_dual(1u, 512u) == 1u);
    assert(___conc_yield_fast_relax_due(2u, 512u) == 1);
    assert(___conc_yield_fast_relax_due(512u, 512u) == 0);
    assert(___conc_lfq_phys_slot_byte_off_cl28_raw(INT64_C(0)) == UINT64_C(384));
    assert(___conc_lfq_enq_ticket_open_raw(INT64_C(0), INT64_C(64)) == 1);
    assert(___conc_lfq_slot_is_value(UINT64_C(5), UINT64_C(1), UINT64_C(2)) == 1);
    assert(___conc_ws_slot_byte_off_raw(INT64_C(16), INT64_C(56)) == UINT64_C(16));
    assert(___conc_ws_pop_raw_state(INT64_C(8), INT64_C(8)) == 1u);
    assert(___conc_ws_push_raw_full(INT64_C(64), INT64_C(0), INT64_C(64)) == 1);
    assert(___conc_ws_retry_rng_step(0u, 0x9e3779b9u) != 0u);
    assert(___conc_ct_cow_publish_cas_order(0) == 2);
    assert(___conc_ct_cow_publish_cas_order(1) == 3);
    assert(___conc_still_card_word0_all_dirty(UINT64_C(1), 64u, 6u, 64u) == 1);
    assert(___conc_ws_steal_raw_retry_single(INT64_C(16), INT64_C(0), INT64_C(80), INT64_C(8), INT64_C(16)) == 0);
    assert(___conc_satb_vm_delta(0, 1) == 1);
    assert(___conc_gcht_satb_needed(1, 1) == 1);
    assert(___conc_major_fast_admit(8, 8, 10, 32, 1, 1) == 1);
  }

  return 0;
}
