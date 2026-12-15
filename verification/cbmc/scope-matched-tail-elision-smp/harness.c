/*
 * Stage M11 (Phase C64): CBMC --mm pso Verification Harness
 * Scope-Matched Zero-Allocation Tail-Perform Elision & Fiber-Native Parallel Context Entry.
 *
 * Negative mutants:
 *   -DMUTANT_ELIDE_WITHOUT_EH_CHECK
 *   -DMUTANT_ELIDE_WITHOUT_DW_CHECK
 *   -DMUTANT_FIBER_NATIVE_SKIPS_TC_CLEAR_ON_ABORT
 *   -DMUTANT_ELIDED_PERFORM_SKIPS_HANDLER_RESTORE_ON_RETURN
 */

#include <assert.h>
#include <stdbool.h>

extern int nondet_int(void);

/* Scalar globals for fast PSO model checking */
static volatile int g_pub_ready = 0;
static volatile int g_pctx_handlers = 0;
static volatile int g_worker_done = 0;
static volatile int g_worker_leaked = 0;

static void fence_release(void) {
  __CPROVER_fence("WWfence", "RWfence", "WWcumul", "RWcumul");
}

static void fence_acquire(void) {
  __CPROVER_fence("RRfence", "RWfence", "RRcumul", "RWcumul");
}

static int can_elide(int cur_eh, int cur_dw, int frame_eh, int frame_dw, int pctx_eh, int pctx_dw) {
#ifdef MUTANT_ELIDE_WITHOUT_EH_CHECK
  return (frame_eh > 0 && cur_dw == frame_dw) || (pctx_eh > 0 && cur_dw == pctx_dw);
#elif defined(MUTANT_ELIDE_WITHOUT_DW_CHECK)
  return (frame_eh > 0 && cur_eh == frame_eh) || (pctx_eh > 0 && cur_eh == pctx_eh);
#else
  return (frame_eh > 0 && cur_eh == frame_eh && cur_dw == frame_dw) ||
         (pctx_eh > 0 && cur_eh == pctx_eh && cur_dw == pctx_dw);
#endif
}

static void async_worker(void) {
  int ready = g_pub_ready;
  fence_acquire();
  if (ready == 0) {
    return;
  }
  int inherited = g_pctx_handlers;
  int carrier_err_eh = 50;
  int carrier_dw = 0;

  /* Fiber-native pctx entry: 0 macro-dynamic-bind allocations */
  int tc_live = 1;
  int tc_handlers = inherited; /* 3 = e0 | e1 */
  int tc_pctx_eh = carrier_err_eh;
  int tc_pctx_dw = carrier_dw;

  int cur_eh = carrier_err_eh;
  int cur_dw = carrier_dw;
  int outer_h = 1;

  /* Perform inherited tail handler inside fiber: elided (0 alloc) */
  int elided = can_elide(cur_eh, cur_dw, 0, -1, tc_pctx_eh, tc_pctx_dw);
  assert(elided == 1);
  int saved_h = tc_handlers;
  tc_handlers = outer_h;

  int abort_fiber = nondet_int() & 1;
  if (!abort_fiber) {
    /* Normal return restores saved_h */
#ifndef MUTANT_ELIDED_PERFORM_SKIPS_HANDLER_RESTORE_ON_RETURN
    tc_handlers = saved_h;
#endif
    assert(tc_handlers == 3);
    /* Carrier normal exit clears tc */
    tc_live = 0;
    tc_handlers = 0;
    tc_pctx_eh = 0;
  } else {
    /* Uncaught abort unwinds directly to carrier_err_eh and clears tc */
#ifndef MUTANT_FIBER_NATIVE_SKIPS_TC_CLEAR_ON_ABORT
    tc_live = 0;
    tc_handlers = 0;
    tc_pctx_eh = 0;
#endif
  }

  if (tc_live != 0 || tc_handlers != 0 || tc_pctx_eh != 0) {
    g_worker_leaked = 1;
  }
  fence_release();
  g_worker_done = 1;
}

int main(void) {
  /* Publish immutable parallel ctx snapshot with release ordering */
  g_pctx_handlers = 3;
  fence_release();
  g_pub_ready = 1;

  __CPROVER_ASYNC_1: async_worker();

  /* Parent thread checks all 3 tail-perform scenarios:
   * 1) Direct scope match -> elided, 0 alloc, restores handlers on normal return.
   * 2) Intervening catcher -> NOT elided, catcher observes full handlers (3).
   * 3) Intervening dynamic-wind -> NOT elided, after-thunk observes full handlers (3).
   */
  int frame_eh = 20;
  int frame_dw = 0;
  int handlers = 3;
  int outer_h = 1;

  /* Case 1: Direct scope match */
  {
    int cur_eh = 20, cur_dw = 0;
    int elide = can_elide(cur_eh, cur_dw, frame_eh, frame_dw, 0, -1);
    assert(elide == 1);
    int st_h = outer_h;
#ifndef MUTANT_ELIDED_PERFORM_SKIPS_HANDLER_RESTORE_ON_RETURN
    st_h = handlers;
#endif
    assert(st_h == 3);
  }

  /* Case 2: Intervening catcher changes cur_eh -> 30 */
  {
    int cur_eh = 30, cur_dw = 0;
    int elide = can_elide(cur_eh, cur_dw, frame_eh, frame_dw, 0, -1);
    int observed_by_catcher = elide ? outer_h : handlers;
    assert(elide == 0);
    assert(observed_by_catcher == 3);
  }

  /* Case 3: Intervening dynamic-wind changes cur_dw -> 1 */
  {
    int cur_eh = 20, cur_dw = 1;
    int elide = can_elide(cur_eh, cur_dw, frame_eh, frame_dw, 0, -1);
    int observed_by_after = elide ? outer_h : handlers;
    assert(elide == 0);
    assert(observed_by_after == 3);
  }

  /* Verify concurrent worker never leaked carrier tc */
  int done = g_worker_done;
  fence_acquire();
  if (done == 1) {
    assert(g_worker_leaked == 0);
  }
  return 0;
}
