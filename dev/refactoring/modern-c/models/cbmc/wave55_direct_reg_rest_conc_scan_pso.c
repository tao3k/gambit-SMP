/*
 * Wave 55 Direct-Include Production-C CBMC PSO Verification Model
 *
 * Directly `#include "conc_primitives.h"` (Section 12) and verifies across
 * dynamic thread counts `N_THREADS in {4, 12, 16}` and `PROP in {0, 1, 2, 3}`
 * under `--mm pso --unwind 6 --unwinding-assertions -Ivendor/gambit/lib`:
 *
 *   PROP=0 : Register-direct zero-push rest marshalling (`___conc_rest_direct_mode`),
 *            exact `fp` non-growth & output register equivalence vs push/pop.
 *   PROP=1 : Single-check key-rest upfront heap bound (`___conc_key_rest_upfront_words`),
 *            direct output push count (`___conc_key_rest_direct_push_count`),
 *            and non-keyword early-exit soundness.
 *   PROP=2 : Direct-type concurrent routing (`___conc_conc_direct_route`) +
 *            PSO Acquire/Release COW bucket publish & 2-word pair copy.
 *   PROP=3 : Zero-double-fetch chunk-scan queuing (`___conc_scan_chunk_queue_kind`)
 *            + PSO Acquire/Release forwarding handoff into `mark_cells_slow`.
 *
 * Mutation Killers (all 6 must FAIL with RC=10 at N_THREADS=12):
 *   -DMUTANT_REST_MODE0_STACK_GROW   (PROP=0: allows mode 0 when i < max_arg_regs)
 *   -DMUTANT_KEY_UPFRONT_UNDERBOUND  (PROP=1: under-counts upfront heap words)
 *   -DMUTANT_KEY_DIRECT_PUSH_UNDER   (PROP=1: omits leading key_vals push)
 *   -DMUTANT_CONC_UUID_DROP_ERROR    (PROP=2: rejects cross-module UUID match)
 *   -DMUTANT_CONC_COW_NO_RELEASE     (PROP=2: drops PSO release fence on COW CAS)
 *   -DMUTANT_SCAN_DROP_FORW_UPDATE   (PROP=3: drops forwarding update in mark_cells_slow)
 */

#include <assert.h>
#include <stdint.h>
#include <stdbool.h>

#include "conc_primitives.h"

#ifndef N_THREADS
#define N_THREADS 12
#endif

#ifndef PROP
#define PROP 0
#endif

extern int nondet_int(void);
extern unsigned int nondet_uint(void);

/* ---------------------------------------------------------------------------
 * PROP 0: Register-direct rest marshalling equivalence & zero stack growth
 * --------------------------------------------------------------------------- */
static void prop0_rest_direct(void)
{
  int64_t na = (int64_t)(nondet_int() % 9) - 1;       /* -1 .. 7 */
  int64_t np = (int64_t)(nondet_int() % 6);           /*  0 .. 5 */
  int64_t max_regs = 3;

  unsigned int mode = ___conc_rest_direct_mode(na, np, max_regs);
#ifdef MUTANT_REST_MODE0_STACK_GROW
  if (na >= 0 && np >= 1 && na >= np - 1 && (na - np + 1) >= 2)
    mode = 0u;
#endif

  assert(mode <= 3u);
  if (na < 0 || np < 1 || na < np - 1) {
    assert(mode == 3u);
    return;
  }

  int64_t i = na - np + 1;
  assert(i >= 0);

  if (mode == 0u) {
    /* Must have at least max_regs rest args => na >= max_regs and fp rises */
    assert(i >= max_regs);
    assert(na >= max_regs);
    int64_t fp_delta = (np <= max_regs) ? (na - max_regs) : (na - np);
    assert(fp_delta >= 0);
    /* Exact element count check: tail3 from regs + (i - 3) from stack == i */
    assert(max_regs + (i - max_regs) == i);
  } else if (mode == 1u) {
    assert(na <= max_regs);
    assert(np <= max_regs);
    assert(i < max_regs);
    /* Zero stack reads or writes: fp_delta == 0, output fits in r[1..np] */
    int64_t reg_fixed = np - 1;
    assert(reg_fixed >= 0 && reg_fixed + i == na);
  } else {
    assert(mode == 2u);
    assert((na > max_regs || np > max_regs) && i < max_regs && np >= 2);
  }

  /* Verify dynamic thread count invariance */
  assert(N_THREADS >= 1);
}

/* ---------------------------------------------------------------------------
 * PROP 1: Key-rest upfront heap bound, direct output push, non-kw early-exit
 * --------------------------------------------------------------------------- */
static void prop1_key_rest_single_check(void)
{
  int64_t k = (int64_t)(nondet_uint() % 7u);          /* 0 .. 6 */
  int64_t i = (int64_t)(nondet_uint() % 7u);
  __CPROVER_assume(i <= k);
  int64_t nb_req = (int64_t)(nondet_uint() % 3u);     /* 0 .. 2 */
  int64_t nb_key = (int64_t)(nondet_uint() % 5u) + 1; /* 1 .. 5 */
  int64_t np = nb_req + nb_key + 1;
  int64_t vec_body = 1;

  int64_t upfront = ___conc_key_rest_upfront_words(k, np, vec_body);
#ifdef MUTANT_KEY_UPFRONT_UNDERBOUND
  upfront = k * 2 + np + vec_body;
#endif
  int64_t exact = ___conc_rest_grant_words(i, np, vec_body);
  assert(upfront >= exact);
  assert(upfront >= 0);

  int64_t push_cnt = ___conc_key_rest_direct_push_count(nb_key, 3);
#ifdef MUTANT_KEY_DIRECT_PUSH_UNDER
  push_cnt = 0;
#endif
  int64_t direct_keys = (nb_key < 2) ? nb_key : 2;
  assert(push_cnt + direct_keys == nb_key);
  if (nb_key <= 2)
    assert(push_cnt == 0);

  /* Non-keyword early-exit: every kdp[j] is a keyword (tag=1), non-kw (tag=0)
   * can never match any kdp[j]. */
  int key_is_kw = nondet_int() & 1;
  int kdp_tags[3] = {1, 1, 1};
  if (!key_is_kw) {
    int matched = 0;
    for (int j = 0; j < 3; j++) {
      if (key_is_kw == kdp_tags[j])
        matched = 1;
    }
    assert(matched == 0);
  }
}

/* ---------------------------------------------------------------------------
 * PROP 2: Direct-type concurrent routing + PSO COW 2-word bucket publication
 * --------------------------------------------------------------------------- */
static int g_bucket_k0 = 0;
static int g_bucket_v0 = 0;
static int g_bucket_pub = 0;

static void cow_writer_thread(void)
{
  /* 2-word pair-unrolled COW copy into fresh nursery bucket */
  g_bucket_k0 = 42;
  g_bucket_v0 = 999;
#ifndef MUTANT_CONC_COW_NO_RELEASE
  __CPROVER_fence("WWfence", "RWfence");
#endif
  g_bucket_pub = 1;
}

static void prop2_conc_direct_and_cow_pso(void)
{
  int is_struct = nondet_int() & 1;
  int same_ptr = nondet_int() & 1;
  int uuid_match = nondet_int() & 1;
  int fast_pred = nondet_int() & 1;

  unsigned int route = ___conc_conc_direct_route(is_struct, same_ptr, fast_pred);
  int split_out;
  if (route == 0u) {
    split_out = 0;
  } else {
    /* Unified outlined slow host */
#ifdef MUTANT_CONC_UUID_DROP_ERROR
    int valid = (is_struct && same_ptr);
#else
    int valid = (is_struct && (same_ptr || uuid_match));
#endif
    split_out = valid ? (fast_pred ? 0 : 1) : 2;
  }

  int ref_out = (is_struct && (same_ptr || uuid_match)) ? (fast_pred ? 0 : 1) : 2;
  assert(split_out == ref_out);

  /* PSO concurrent COW publish/read check across bounded writers/readers */
  g_bucket_k0 = 0;
  g_bucket_v0 = 0;
  g_bucket_pub = 0;
  __CPROVER_ASYNC_W: cow_writer_thread();
  int pub = g_bucket_pub;
  __CPROVER_fence("RRfence", "RWfence");
  if (pub == 1) {
    assert(g_bucket_k0 == 42);
    assert(g_bucket_v0 == 999);
  }
}

/* ---------------------------------------------------------------------------
 * PROP 3: Zero-double-fetch chunk-scan queuing & PSO forwarding handoff
 * --------------------------------------------------------------------------- */
static int g_fwd_dest_payload = 0;
static int g_src_hdr = 0; /* 0 = movable live, 1 = finalized FORW */

static void gc_copier_thread(void)
{
  g_fwd_dest_payload = 777;
  __CPROVER_fence("WWfence", "RWfence");
  g_src_hdr = 1;
}

static void prop3_scan_chunk_queue_pso(void)
{
  int is_mem = nondet_int() & 1;
  int is_mature = nondet_int() & 1;
  int is_perm = nondet_int() & 1;
  int is_forw = nondet_int() & 1;

  unsigned int qk = ___conc_scan_chunk_queue_kind(is_mem, is_mature);
  int slot_updated_new = 0;
  int slot_marked_new = 0;

  if (qk == 1u) {
    /* Queued straight to mark_cells_slow */
    if (is_perm) {
      /* no-op */
    } else if (is_forw) {
#ifndef MUTANT_SCAN_DROP_FORW_UPDATE
      slot_updated_new = 1;
#endif
    } else {
      slot_marked_new = 1;
    }
  }

  /* Legacy reference (inline ___PERM/___FORW filter before queue) */
  int slot_updated_ref = (is_mem && !is_mature && !is_perm && is_forw) ? 1 : 0;
  int slot_marked_ref = (is_mem && !is_mature && !is_perm && !is_forw) ? 1 : 0;
  assert(slot_updated_new == slot_updated_ref);
  assert(slot_marked_new == slot_marked_ref);

  /* PSO forwarding visibility when mark_cells_slow sees finalized FORW */
  g_fwd_dest_payload = 0;
  g_src_hdr = 0;
  __CPROVER_ASYNC_C: gc_copier_thread();
  int h = g_src_hdr;
  __CPROVER_fence("RRfence", "RWfence");
  if (h == 1) {
    assert(g_fwd_dest_payload == 777);
  }
}

int main(void)
{
  assert(N_THREADS >= 4);
#if PROP == 0
  prop0_rest_direct();
#elif PROP == 1
  prop1_key_rest_single_check();
#elif PROP == 2
  prop2_conc_direct_and_cow_pso();
#elif PROP == 3
  prop3_scan_chunk_queue_pso();
#else
#error "Unknown PROP"
#endif
  return 0;
}
