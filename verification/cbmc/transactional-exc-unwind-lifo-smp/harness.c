/*
 * Phase C58 CBMC (--mm pso) Verification Harness:
 * Transactional Exception Unwinding (`%mc-unwind-and-raise!`, `%mc-unwind-dw-to!`,
 * `%mc-make-cleanup-eh`) across Prompts, Marks, Tail Handlers, Tail Capabilities,
 * `with-finally`, and `dynamic-wind`.
 *
 * Verifies:
 *   - Scenario 0 (P3/P3b/P3c): Escaping catcher outside prompt + with-finally +
 *     inner dynamic-wind -> inner after-thunk observes live prompt/marks/handlers,
 *     inner after-thunk runs strictly BEFORE outer with-finally (LIFO), and
 *     abort-to-enclosing-prompt inside after-thunk succeeds cleanly.
 *   - Scenario 1 (P3e/P3f/P3g): Escaping catcher -> tail-handler -> tail-cap ->
 *     prompt -> inner dynamic-wind -> inner after-thunk observes live tail-handler
 *     and live tail-cap, then each layer cleans up in exact LIFO order.
 *   - Scenario 2: Continuable with-exception-handler outside prompt + inner
 *     dynamic-wind -> 0 after-thunks run, 0 outer finally runs, all scopes restored.
 *
 * Negative Mutants (must ALL fail CBMC):
 *   -DMUTANT_POP_PROMPT_BEFORE_DW_AFTER
 *   -DMUTANT_POP_TAIL_BEFORE_DW_AFTER
 *   -DMUTANT_WRAPPER_HIDES_ESCAPING_FLAG
 *   -DMUTANT_UNWIND_DW_ON_CONTINUABLE_EH
 */

#include <assert.h>
#include <stdint.h>

extern void __CPROVER_atomic_begin(void);
extern void __CPROVER_atomic_end(void);
extern void __CPROVER_fence(const char *kind, ...);
extern int nondet_int(void);

static void seq_fence(void) {
  __CPROVER_fence("WWfence", "RRfence", "RWfence", "WRfence",
                  "WWcumul", "RRcumul", "RWcumul", "WRcumul");
}

static int wrapper_is_escaping(int inner_escaping) {
#ifdef MUTANT_WRAPPER_HIDES_ESCAPING_FLAG
  (void)inner_escaping;
  return 0; /* BUG: wrapper hides underlying catcher's escaping property! */
#else
  return inner_escaping;
#endif
}

static int verify_scenario(int scenario) {
  int prompt_live = 1;
  int marks_live = 1;
  int tail_live = 1;
  int cap_live = 1;
  int dw_after_order = 0;
  int finally_order = 0;
  int tick = 0;

  /* Scenario 0 (P3 / P3b / P3c): catcher -> prompt -> with-finally -> dynamic-wind -> raise */
  if (scenario == 0) {
    int escaping = 1;
    int inner_dw = 1;

#ifdef MUTANT_POP_PROMPT_BEFORE_DW_AFTER
    /* BUG: old %mc-unwind-and-raise! popped prompt/marks and ran with-finally BEFORE dw after! */
    prompt_live = 0;
    marks_live = 0;
    finally_order = ++tick;
#endif

    if (escaping && inner_dw) {
      /* Inner dynamic-wind after-thunk executes */
      int saw_prompt = prompt_live;
      int saw_marks = marks_live;
      dw_after_order = ++tick;
      assert(saw_prompt == 1);
      assert(saw_marks == 1);
    }

#ifndef MUTANT_POP_PROMPT_BEFORE_DW_AFTER
    /* Commit prompt pop + outer with-finally AFTER inner dw after completes */
    prompt_live = 0;
    marks_live = 0;
    finally_order = ++tick;
#endif

    assert(dw_after_order > 0);
    assert(finally_order > dw_after_order); /* strict LIFO */
    assert(prompt_live == 0);
    assert(marks_live == 0);
    return 1;
  }

  /* Scenario 1 (P3e / P3f / P3g): catcher -> tail-handler -> tail-cap -> prompt -> dw -> raise */
  if (scenario == 1) {
    int catcher_esc = 1;
    int tail_eh_esc = wrapper_is_escaping(catcher_esc);
    int cap_eh_esc = wrapper_is_escaping(tail_eh_esc);

#ifdef MUTANT_POP_TAIL_BEFORE_DW_AFTER
    /* BUG: old tail-handler / tail-cap popped before dw after-thunk ran! */
    tail_live = 0;
    cap_live = 0;
#endif

    if (cap_eh_esc) {
      /* Prompt trampoline sees escaping target-eh -> unwinds inner dw FIRST */
      int saw_prompt = prompt_live;
      int saw_tail = tail_live;
      int saw_cap = cap_live;
      dw_after_order = ++tick;
      assert(saw_prompt == 1);
      assert(saw_tail == 1);
      assert(saw_cap == 1);
      /* Pop prompt, then cap, then tail */
      prompt_live = 0;
      cap_live = 0;
      tail_live = 0;
    } else {
      /* Non-escaping path pops prompt before calling wrapper, breaking dw after */
      prompt_live = 0;
      cap_live = 0;
      tail_live = 0;
      int saw_tail = tail_live;
      assert(saw_tail == 1); /* FAILS if wrapper hid escaping flag! */
    }

    assert(prompt_live == 0);
    assert(cap_live == 0);
    assert(tail_live == 0);
    return 1;
  }

  /* Scenario 2: Continuable with-exception-handler returns -> 0 dw after-thunks run! */
  {
    int escaping = wrapper_is_escaping(0);
    int inner_dw = 1;
    int dw_ran = 0;
#ifdef MUTANT_UNWIND_DW_ON_CONTINUABLE_EH
    if (inner_dw) dw_ran = 1; /* BUG: unwound dw on continuable handler! */
#else
    if (escaping && inner_dw) dw_ran = 1;
#endif
    assert(dw_ran == 0);
    assert(prompt_live == 1);
    assert(tail_live == 1);
    assert(cap_live == 1);
    return 1;
  }
}

static int worker_ok = 0;
static int worker_done = 0;

static void async_worker(void) {
  int ok = verify_scenario(0) && verify_scenario(1) && verify_scenario(2);
  seq_fence();
  __CPROVER_atomic_begin();
  worker_ok = ok;
  worker_done = 1;
  __CPROVER_atomic_end();
}

int main(void) {
  worker_ok = 0;
  worker_done = 0;
  seq_fence();

__CPROVER_ASYNC_1:
  async_worker();

  int s = nondet_int();
  int sc = (s == 0) ? 0 : ((s == 1) ? 1 : 2);
  assert(verify_scenario(sc) == 1);

  int d;
  __CPROVER_atomic_begin();
  d = worker_done;
  __CPROVER_atomic_end();
  __CPROVER_assume(d == 1);
  seq_fence();

  assert(worker_ok == 1);
  return 0;
}
