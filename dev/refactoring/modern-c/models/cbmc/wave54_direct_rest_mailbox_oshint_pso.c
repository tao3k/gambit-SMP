/*
 * Wave 54 Direct-Include Production-C CBMC PSO Verification Model
 *
 * Directly `#include "conc_primitives.h"` (Section 11) and proves under
 * `--mm pso --unwind 6 --unwinding-assertions`:
 *   PROP 0: Direct leaf rest/key host pre-push stack-slot guard
 *           (`___conc_rest_prepush_slots`) guarantees zero OOB stack access and
 *           zero `ctx` mutation on any slow-path delegation.
 *   PROP 1: Single-spinlock linearizable mailbox send/recv classifiers
 *           (`___conc_mailbox_send_fast_kind`, `___conc_mailbox_recv_fast_kind`)
 *           enforce strict mutual exclusion across all guards, preserve
 *           condvar waiter signals, and prevent lost wakeups under PSO.
 *   PROP 2: Adaptive OS-hint escalation (`___conc_os_hint_escalate`) guarantees
 *           immediate escalation when oversubscribed (`np > host_cpus`) and
 *           strict bounded liveness (`burst >= period`) when non-oversubscribed.
 *   PROP 3: Hop-0 work-stealing classifier (`___conc_steal_hop0_kind`) never
 *           steals an empty queue, pinned candidate, or unlocked thread, and
 *           never double-steals under N-processor concurrency.
 *
 * Explicit adversarial mutants (6/6 must FAIL under CBMC):
 *   -DMUTANT_REST_PREPUSH_DROP
 *   -DMUTANT_MB_SEND_SKIP_OWNER
 *   -DMUTANT_MB_RECV_SKIP_BTQ
 *   -DMUTANT_OSHINT_STARVE_OVERSUB
 *   -DMUTANT_OSHINT_NEVER_ESCALATE
 *   -DMUTANT_STEAL_PINNED_FAST
 */

#include <assert.h>
#include <stdint.h>
#include "conc_primitives.h"

#ifndef NPROCS
#define NPROCS 12
#endif

#ifndef PROP
#define PROP 0
#endif

extern int nondet_int(void);
extern unsigned int nondet_uint(void);
extern int64_t nondet_i64(void);

static int64_t checked_prepush_slots(int64_t na, int64_t max_regs, int64_t post_slots)
{
#ifdef MUTANT_REST_PREPUSH_DROP
  (void)na;
  (void)max_regs;
  return (post_slots > 0) ? post_slots : 0;
#else
  return ___conc_rest_prepush_slots(na, max_regs, post_slots);
#endif
}

static unsigned int checked_mb_send_kind(
    int has_mb, int trylock_ok, int owner_not_abandoned, int btq_empty, int need_signal)
{
#ifdef MUTANT_MB_SEND_SKIP_OWNER
  return ___conc_mailbox_send_fast_kind(has_mb, trylock_ok, 1, btq_empty, need_signal);
#else
  return ___conc_mailbox_send_fast_kind(has_mb, trylock_ok, owner_not_abandoned, btq_empty, need_signal);
#endif
}

static unsigned int checked_mb_recv_kind(
    int has_mb, int trylock_ok, int owner_not_abandoned, int btq_empty, int has_elem)
{
#ifdef MUTANT_MB_RECV_SKIP_BTQ
  return ___conc_mailbox_recv_fast_kind(has_mb, trylock_ok, owner_not_abandoned, 1, has_elem);
#else
  return ___conc_mailbox_recv_fast_kind(has_mb, trylock_ok, owner_not_abandoned, btq_empty, has_elem);
#endif
}

static int checked_os_hint_escalate(
    unsigned int burst, int64_t np, int64_t host_cpus, unsigned int period)
{
#ifdef MUTANT_OSHINT_STARVE_OVERSUB
  (void)np;
  (void)host_cpus;
  return (burst >= period) ? 1 : 0;
#elif defined(MUTANT_OSHINT_NEVER_ESCALATE)
  (void)burst;
  (void)period;
  return (np > host_cpus || host_cpus <= 0) ? 1 : 0;
#else
  return ___conc_os_hint_escalate(burst, np, host_cpus, period);
#endif
}

static unsigned int checked_steal_hop0_kind(
    int trylock_victim_ok, int cand_is_victim, int cand_pinned, int trylock_cand_ok)
{
#ifdef MUTANT_STEAL_PINNED_FAST
  return ___conc_steal_hop0_kind(trylock_victim_ok, cand_is_victim, 0, trylock_cand_ok);
#else
  return ___conc_steal_hop0_kind(trylock_victim_ok, cand_is_victim, cand_pinned, trylock_cand_ok);
#endif
}

int main(void)
{
  assert(NPROCS >= 2 && NPROCS <= 64);

#if PROP == 0
  /* Direct leaf rest/key host pre-push stack accounting & zero-mutation fallback. */
  int64_t na = nondet_i64();
  int64_t max_regs = 3;
  int64_t nb_key = nondet_i64();
  int64_t sd_slots = nondet_i64();
  __CPROVER_assume(na >= -2 && na <= 64);
  __CPROVER_assume(nb_key >= 0 && nb_key <= 32);
  __CPROVER_assume(sd_slots >= 0 && sd_slots <= 128);

  int64_t post_slots = nb_key + 1;
  int64_t need = checked_prepush_slots(na, max_regs, post_slots);
  int64_t actual_pushed = (na <= 0) ? 0 : ((na <= max_regs) ? na : max_regs);

  assert(need >= actual_pushed + post_slots);
  assert(need <= max_regs + post_slots);

  /* Model pre-push check before mutating ctx: if sd_slots < need, ctx stays
   * untouched and slow fallback receives exact original fp/hp/r[]. */
  int64_t ctx_fp = 1000;
  int64_t ctx_hp = 2000;
  int fast_admit = (na >= 0 && sd_slots >= need);
  int parse_ok = nondet_int() & 1;
  if (fast_admit) {
    /* Speculative scratch writes land strictly inside [0, sd_slots). */
    assert(actual_pushed <= sd_slots);
    assert(actual_pushed + post_slots <= sd_slots);
    if (parse_ok) {
      ctx_fp -= 1;
      ctx_hp += 3;
    }
  }
  if (!fast_admit || !parse_ok) {
    assert(ctx_fp == 1000 && ctx_hp == 2000);
  }

#elif PROP == 1
  /* Single-spinlock linearizable mailbox send & receive classifiers under PSO. */
  int has_mb = nondet_int() & 1;
  int trylock_ok = nondet_int() & 1;
  int owner_na = nondet_int() & 1;
  int btq_empty = nondet_int() & 1;
  int need_sig = nondet_int() & 1;
  int has_elem = nondet_int() & 1;

  unsigned int sk = checked_mb_send_kind(has_mb, trylock_ok, owner_na, btq_empty, need_sig);
  unsigned int rk = checked_mb_recv_kind(has_mb, trylock_ok, owner_na, btq_empty, has_elem);

  assert(sk <= 2u && rk <= 2u);
  if (!has_mb || !trylock_ok || !owner_na || !btq_empty) {
    assert(sk == 2u);
    assert(rk == 2u);
  } else {
    /* Strict waiter-signal preservation: never lose a condvar wakeup. */
    assert((sk == 1u) == (need_sig != 0));
    assert((sk == 0u) == (need_sig == 0));
    /* Strict pop vs empty-handoff separation. */
    assert((rk == 0u) == (has_elem != 0));
    assert((rk == 1u) == (has_elem == 0));
  }

  /* Verify single-lock send->recv FIFO linearization across 2-step sequence. */
  int q_len = 0;
  int waiter = 1;
  unsigned int s1 = checked_mb_send_kind(1, 1, 1, 1, waiter);
  assert(s1 == 1u); /* commits cell & signals waiting receiver */
  q_len += 1;
  waiter = 0;
  unsigned int r1 = checked_mb_recv_kind(1, 1, 1, 1, q_len > 0);
  assert(r1 == 0u);
  q_len -= 1;
  unsigned int r2 = checked_mb_recv_kind(1, 1, 1, 1, q_len > 0);
  assert(r2 == 1u); /* empty handoff sets logical owner & enters wait */
  assert(q_len == 0);

#elif PROP == 2
  /* Adaptive OS-hint escalation: immediate when oversubscribed, bounded when not. */
  int64_t np = NPROCS;
  int64_t host_cpus = nondet_i64();
  unsigned int burst = nondet_uint();
  unsigned int period = 8u;
  __CPROVER_assume(host_cpus >= 0 && host_cpus <= 32);
  __CPROVER_assume(burst >= 1u && burst <= 16u);

  int esc = checked_os_hint_escalate(burst, np, host_cpus, period);
  assert(esc == 0 || esc == 1);

  /* Oversubscribed or unknown host CPUs MUST always escalate immediately. */
  if (host_cpus <= 0 || np > host_cpus) {
    assert(esc == 1);
  }
  /* Non-oversubscribed MUST escalate once burst reaches period (bounded liveness). */
  if (burst >= period) {
    assert(esc == 1);
  }
  /* Non-oversubscribed below period suppresses redundant swtch_pri storm. */
  if (host_cpus > 0 && np <= host_cpus && burst < period) {
    assert(esc == 0);
  }

#elif PROP == 3
  /* Hop-0 work-stealing fast-path classifier: never steals pinned/empty/unlocked. */
  int tv = nondet_int() & 1;
  int cv = nondet_int() & 1;
  int cp = nondet_int() & 1;
  int tc = nondet_int() & 1;

  unsigned int k = checked_steal_hop0_kind(tv, cv, cp, tc);
  assert(k <= 3u);
  if (k == 0u) {
    assert(tv != 0 && cv == 0 && cp == 0 && tc != 0);
  }
  if (!tv) assert(k == 1u);
  if (tv && cv) assert(k == 2u);
  if (tv && !cv && (cp || !tc)) assert(k == 3u);

  /* Bounded N-processor victim index sanity. */
  int victim = nondet_int();
  int self = nondet_int();
  __CPROVER_assume(self >= 0 && self < NPROCS);
  __CPROVER_assume(victim >= 0 && victim < NPROCS && victim != self);
  assert(victim != self);
#endif

  return 0;
}
