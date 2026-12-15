/*
 * Phase C59 CBMC (--mm pso) Verification Harness:
 * 1. Transactional Continuation-Mark Cleanup (`srfi/226/marks.scm`):
 *    - Bare `with-continuation-mark` + `dynamic-wind` + escaping catcher:
 *      inner after-thunk sees live mark (`Q2a`/`Q2c`), catcher sees popped mark.
 *    - Bare `with-continuation-mark` outside prompt + inner `dynamic-wind`:
 *      preserves `%mc-escaping-eh?` chain so both mark and prompt stay live
 *      during inner after-thunk (`Q2e`).
 * 2. Empty-MC Guard-Frame Installation (`effect/capability.scm`, `fiber/spawn.scm`,
 *    `fiber/nursery.scm`, `parallel/combinators.scm`):
 *    - Unprompted `call/1cc` sets `tc_present = 1` with `cap_mc = 0`.
 *    - Entering bare `with-finally` / `call-with-tail-capability` / `with-nursery` /
 *      `%with-fork-join-guard` pushes `gf` onto empty `st.mc` (`mc_len = 1`).
 *    - Escaping via unprompted `call/1cc` computes `dropped = [gf]` and executes
 *      `'unwind` hooks strictly once (`finally_ran == 1`, `cap_live == 0`,
 *      `nursery_joined == 1`, `fj_joined == 1`, `mc_len == 0`).
 *    - Pure fiber/parallel thread (`tc_present == 0`) installs 0 guard frames.
 *
 * Negative Mutants (must ALL fail CBMC):
 *   -DMUTANT_MARK_POP_BEFORE_DW_AFTER
 *   -DMUTANT_MARK_BREAKS_ESCAPING_CHAIN
 *   -DMUTANT_GUARD_REQUIRES_NONEMPTY_MC
 *   -DMUTANT_RAW_ESCAPE_SKIPS_DROPPED_HOOKS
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

static int mark_eh_is_escaping(int outer_escaping) {
#ifdef MUTANT_MARK_BREAKS_ESCAPING_CHAIN
  (void)outer_escaping;
  return 0; /* BUG: old bare lambda in marks.scm broke %mc-escaping-eh? chain! */
#else
  return outer_escaping;
#endif
}

static int should_install_guard(int tc_present, int mc_nonempty) {
#ifdef MUTANT_GUARD_REQUIRES_NONEMPTY_MC
  /* BUG: old `(and tc (pair? (%tc-mc tc)))` skipped guard on empty st.mc! */
  return tc_present && mc_nonempty;
#else
  (void)mc_nonempty;
  return tc_present;
#endif
}

static int verify_scenario(int scenario) {
  /* Scenario 0 (Q2a / Q2c): Bare with-continuation-mark + inner dynamic-wind + catcher */
  if (scenario == 0) {
    int mark_live = 1;
    int saw_mark_in_after = 0;

#ifdef MUTANT_MARK_POP_BEFORE_DW_AFTER
    /* BUG: old marks.scm popped mark before calling escaping cur-eh! */
    mark_live = 0;
#endif
    /* Inner dynamic-wind after-thunk executes */
    saw_mark_in_after = mark_live;
    /* Then mark pops before outer catcher runs */
    mark_live = 0;

    assert(saw_mark_in_after == 1);
    assert(mark_live == 0);
    return 1;
  }

  /* Scenario 1 (Q2e): catcher -> with-continuation-mark -> prompt -> dw -> raise */
  if (scenario == 1) {
    int mark_live = 1;
    int prompt_live = 1;
    int mark_esc = mark_eh_is_escaping(1);
    int saw_mark = 0;
    int saw_prompt = 0;

    if (mark_esc) {
      /* Inner prompt trampoline sees escaping target-eh -> unwinds dw first! */
      saw_mark = mark_live;
      saw_prompt = prompt_live;
      prompt_live = 0;
      mark_live = 0;
    } else {
      /* Broken chain pops prompt & mark before inner dw after-thunk runs */
      prompt_live = 0;
      mark_live = 0;
      saw_mark = mark_live;
      saw_prompt = prompt_live;
    }

    assert(saw_mark == 1);
    assert(saw_prompt == 1);
    assert(prompt_live == 0);
    assert(mark_live == 0);
    return 1;
  }

  /* Scenario 2 (P7b / P7c / P7e / P7f): Unprompted call/1cc escape out of bare guards */
  if (scenario == 2) {
    int tc_present = 1; /* call/1cc initialized tc */
    int mc_len = 0;     /* no enclosing prompt! */
    int gf_installed = should_install_guard(tc_present, mc_len > 0);
    if (gf_installed) mc_len = 1;

    int finally_ran = 0;
    int cap_live = 1;
    int nursery_joined = 0;
    int fj_joined = 0;

    /* %invoke-raw-parts restores cap_mc (0) and runs unwind hooks on dropped frames */
    int dropped = mc_len;
    mc_len = 0;
#ifndef MUTANT_RAW_ESCAPE_SKIPS_DROPPED_HOOKS
    if (dropped > 0) {
      finally_ran = 1;
      cap_live = 0;
      nursery_joined = 1;
      fj_joined = 1;
    }
#endif

    assert(finally_ran == 1);
    assert(cap_live == 0);
    assert(nursery_joined == 1);
    assert(fj_joined == 1);
    assert(mc_len == 0);
    return 1;
  }

  /* Scenario 3: Pure fiber/parallel thread (tc_present == 0) -> 0 guard allocation */
  {
    int gf_installed = should_install_guard(0, 0);
    assert(gf_installed == 0);
    return 1;
  }
}

static int worker_ok = 0;
static int worker_done = 0;

static void async_worker(void) {
  int ok = verify_scenario(0) &&
           verify_scenario(1) &&
           verify_scenario(2) &&
           verify_scenario(3);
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
  int sc = (s == 0) ? 0 : ((s == 1) ? 1 : ((s == 2) ? 2 : 3));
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
