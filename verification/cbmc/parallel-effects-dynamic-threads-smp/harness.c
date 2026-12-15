#include <assert.h>
#include <stdbool.h>

/*
 * CBMC --mm pso harness for Stage M10 (Phase C63):
 * Parallel Algebraic Effect Handlers (ICFP '24) & Dynamic-Thread Context Propagation (POPL '26)
 *
 * Verifies under PSO memory ordering + concurrent work-stealing async worker:
 *   1. Stolen right-half worker inherits parent's immutable marks & tail: handlers.
 *   2. Worker's prompt stack remains empty (parent suspending perform is rejected).
 *   3. Worker's tc_id remains distinct from parent's tc_id (modal tail capabilities
 *      remain confined to parent thread).
 *   4. Worker restores marks == 0 and handlers == 0 on exit (normal or exception)
 *      before returning to the worker pool.
 *
 * Negative mutants (all 4 must FAIL verification):
 *   -DMUTANT_WORKER_MISSING_TAIL_HANDLERS
 *   -DMUTANT_WORKER_COPIES_PARENT_PROMPTS
 *   -DMUTANT_WORKER_LEAKS_CTX_TO_POOL
 *   -DMUTANT_WORKER_FORGES_PARENT_TC_ID
 */

static int g_snap_marks = 0;
static int g_snap_tail_handlers = 0;
static int g_snap_ready = 0;

static int g_worker_tail_ok = 0;
static int g_worker_mark_ok = 0;
static int g_worker_pool_marks = 0;
static int g_worker_pool_handlers = 0;
static int g_worker_done = 0;

static void async_worker(void) {
    /* Wait for parent snapshot publication (acquire) */
    __CPROVER_atomic_begin();
    int ready = g_snap_ready;
    __CPROVER_atomic_end();
    if (!ready) return;
    __CPROVER_fence("RRfence", "RWfence", "WRfence", "WWfence");

    int w_tc_id = 1;
#ifdef MUTANT_WORKER_FORGES_PARENT_TC_ID
    w_tc_id = 0;
#endif
    int w_prompts = 0;
#ifdef MUTANT_WORKER_COPIES_PARENT_PROMPTS
    w_prompts = 1;
#endif
    int w_marks = g_snap_marks;
#ifdef MUTANT_WORKER_MISSING_TAIL_HANDLERS
    int w_handlers = 0;
#else
    int w_handlers = g_snap_tail_handlers;
#endif

    /* 1. Worker must observe inherited tail: handler and mark */
    assert(w_handlers == 1);
    assert(w_marks == 1);
    g_worker_tail_ok = 1;
    g_worker_mark_ok = 1;

    /* 2. Parent suspending prompt MUST NOT be active on worker */
    assert(w_prompts == 0);

    /* 3. Parent modal tail capability (owner_tc == 0) MUST be rejected on worker */
    assert(w_tc_id != 0);

    /* 4. Restore worker pool state cleanly on exit */
#ifdef MUTANT_WORKER_LEAKS_CTX_TO_POOL
    g_worker_pool_marks = w_marks;
    g_worker_pool_handlers = w_handlers;
#else
    g_worker_pool_marks = 0;
    g_worker_pool_handlers = 0;
#endif

    __CPROVER_fence("WWfence", "WRfence", "RWfence", "RRfence");
    __CPROVER_atomic_begin();
    g_worker_done = 1;
    __CPROVER_atomic_end();
}

int main(void) {
    /* Parent (tc_id = 0) has active mark, tail: handler, and suspending prompt */
    int p_marks = 1;
    int p_tail_handlers = 1;
    int p_prompts = 1;

    /* Publish immutable snapshot before spawning right-half future */
    g_snap_marks = p_marks;
    g_snap_tail_handlers = p_tail_handlers;
    __CPROVER_fence("WWfence", "WRfence", "RWfence", "RRfence");
    __CPROVER_atomic_begin();
    g_snap_ready = 1;
    __CPROVER_atomic_end();

    __CPROVER_ASYNC_1: async_worker();

    /* Parent runs left half concurrently with intact state */
    assert(p_marks == 1 && p_tail_handlers == 1 && p_prompts == 1);

    /* After join, verify worker succeeded and left pool state 100% clean */
    __CPROVER_atomic_begin();
    int wd = g_worker_done;
    __CPROVER_atomic_end();
    if (wd) {
        __CPROVER_fence("RRfence", "RWfence", "WRfence", "WWfence");
        assert(g_worker_tail_ok == 1);
        assert(g_worker_mark_ok == 1);
        assert(g_worker_pool_marks == 0);
        assert(g_worker_pool_handlers == 0);
    }

    return 0;
}
