/*
 * Bounded 8-Thread CBMC (--mm pso) formal verification model for Wave 20
 * native runtime optimizations:
 *
 *   1. Mode 0 (8 concurrent threads T0..T7 under PSO):
 *      Protocol B (T0..T3): OS-Futex Contended Slow-Path Wait for
 *      ___TICKETLOCK_LOCK2 / ___TICKETLOCK_UNLOCK2 using a cache-line-isolated
 *      hashed sleeper counter without altering tagged-fixnum Scheme fields.
 *        - T0: initial lock holder (ticket 0), writes cs_data = 1, executes
 *          tl_unlock() (SEQ_CST fetch_add(&tl_current, 4) -> load(&tl_next) !=
 *          new_cur && any_sleeper != 0 -> tl_wake_all()).
 *        - T1: second lock holder (ticket 4, fast path), enters CS once
 *          tl_current == 4, verifies cs_data == 1, writes cs_data = 2, unlocks.
 *        - T2 & T3: two contended slow-path waiters (tickets 4/8 via atomic
 *          fetch_add(&tl_next, 4)) executing the exact Dekker slow path:
 *            sleeper = 1 -> SEQ_CST fence -> recheck tl_current != ticket ->
 *            futex_wait(&tl_current, cur) -> sleeper = 0.
 *        - Verifies: strict mutual exclusion, cs_data propagation, and zero
 *          lost wakeups under PSO.
 *
 *      Protocol C (T4..T7): Single-Load Primitive Override Fast-Skip
 *      (prim_override_any + prim_override_bits):
 *        - T4 publishes override_val -> prim_set -> prim_override_bits ->
 *          prim_override_any (all RELEASE).
 *        - T5..T7 (3 concurrent readers) read prim_override_any -> if 0 return
 *          primordial; if non-zero check prim_override_bits & mask and verify
 *          initialized override_val under PSO.
 *
 *   2. Mode 1 (8 concurrent threads T0..T7 under PSO):
 *      Protocol A (Exact Rest/Keyword Local Movable Nursery GC root remapping):
 *        - Models ___rest_try_local_nursery_gc in handler_get_key_rest with
 *          live movable nursery objects rooted in (1) caller frame, (2) pushed
 *          call args saved_fp[0..na-1], and (3) parsed key_vals[0..nb_key-1],
 *          plus dead ephemeral rest pairs.
 *        - Verifies Pass 1 read-only abort on escape or insufficient room, and
 *          Pass 2 exact remapping of all three root sets without dangling ptrs.
 *
 *      Protocol D (T0..T7): ___leave_blocking_ffi_nodrain post-spin lock-free
 *      sync_ffi_gate_try_enter retry + barrier_sync_noop adaptive spin under PSO:
 *        - T0..T2: 3 parked mutators waking up across a STW sync_op, spinning
 *          on sync_op_state_u32, then retrying lock-free sync_ffi_gate_try_enter
 *          (clearing parked, decrementing parked_count, adopting satb_active).
 *        - T3..T5: 3 active mutators synchronizing through barrier_sync_noop.
 *        - T6..T7: 2 competing GC coordinators acquiring SYNC_PART_LOCK,
 *          closing & draining sync_ffi_gate_u32, snapshotting parked0..2 vs
 *          parked_count, advancing major_phase, and reopening sync_ffi_gate_u32.
 *
 * Baseline verification:
 *   cbmc --sat-solver cadical --mm pso --bounds-check --signed-overflow-check --unwind 2 \
 *     dev/refactoring/modern-c/models/cbmc/wave20_rest_local_nursery_futex_ticketlock_prim_any_and_ffi_retry_pso.c
 *
 * Mutant falsification (5/5 must FAIL with exit code 10):
 *   -DMUTANT_1  (___TICKETLOCK_UNLOCK2 skips futex wake when next != new_cur -> lost wakeup)
 *   -DMUTANT_2  (___TICKETLOCK_LOCK2/UNLOCK2 drops SEQ_CST Dekker barrier -> PSO lost wakeup)
 *   -DMUTANT_3  (___primitive_set publishes prim_override_any before prim_override_bits/val -> stale override)
 *   -DMUTANT_4  (___rest_try_local_nursery_gc omits key_vals from Pass 1/2 remapping -> dangling pointer)
 *   -DMUTANT_5  (___leave_blocking_ffi_nodrain post-spin retry skips sync_ffi_gate_try_enter -> snapshot race)
 */

#include <stdint.h>
#include <stdbool.h>
#include <stddef.h>
#include <assert.h>

extern unsigned int nondet_uint(void);
extern void __CPROVER_assume(bool);
extern void __CPROVER_atomic_begin(void);
extern void __CPROVER_atomic_end(void);
extern void __CPROVER_fence(const char *kind, ...);

static inline void pso_fence_full(void)
{
  __CPROVER_fence("WWfence", "WRfence", "RWfence", "RRfence");
}

static inline void pso_fence_release(void)
{
  __CPROVER_fence("WWfence", "RWfence");
}

static inline void pso_fence_acquire(void)
{
  __CPROVER_fence("RRfence", "RWfence");
}

/* =========================================================================
 * Mode 0 — Protocol B: OS-Futex Contended Slow-Path Ticketlock (T0..T3)
 * ========================================================================= */

#define FIX_ONE 4u

/* T0 starts holding ticket 0 (so tl_next = 4, tl_current = 0). */
static volatile uint8_t tl_next = 4u;
static volatile uint8_t tl_current = 0u;
static volatile uint8_t tl_sleeper2 = 0u;
static volatile uint8_t tl_sleeper3 = 0u;

static volatile uint8_t tl_waiting2 = 0u;
static volatile uint8_t tl_waiting3 = 0u;
static volatile uint8_t tl_woken2 = 0u;
static volatile uint8_t tl_woken3 = 0u;
static volatile uint8_t tl_unlock0_done = 0u;

static volatile uint8_t tl_in_cs = 0u;
static volatile uint8_t tl_cs_data = 0u;
static volatile uint8_t tl_mutex_err = 0u;
static volatile uint8_t tl_lost_wake_err = 0u;

static void tl_wake_all(void)
{
  __CPROVER_atomic_begin();
  tl_woken2 = tl_waiting2 ? 1u : tl_woken2;
  tl_woken3 = tl_waiting3 ? 1u : tl_woken3;
  __CPROVER_atomic_end();
}

static void tl_unlock_holder(uint8_t is_t0)
{
  uint8_t old_cur;
#ifndef MUTANT_2
  pso_fence_release();
#endif
  __CPROVER_atomic_begin();
  old_cur = tl_current;
  tl_current = (uint8_t)(old_cur + FIX_ONE);
  __CPROVER_atomic_end();
#ifndef MUTANT_2
  pso_fence_full();
#endif
  uint8_t new_cur = (uint8_t)(old_cur + FIX_ONE);
  uint8_t nxt = tl_next;
  pso_fence_acquire();
#ifndef MUTANT_1
  if (nxt != new_cur)
    {
      uint8_t any = (uint8_t)(tl_sleeper2 | tl_sleeper3);
      pso_fence_acquire();
      if (any != 0u)
        tl_wake_all();
    }
#endif
  if (is_t0)
    {
      pso_fence_release();
      tl_unlock0_done = 1u;
    }
}

static void worker_tl_t0(void)
{
  /* T0 holds ticket 0 on entry */
  tl_in_cs = 1u;
  tl_cs_data = 1u;
  tl_in_cs = 0u;
  tl_unlock_holder(1u);
}

static void worker_tl_t1(void)
{
  /* T1 acquires next ticket via atomic fetch_add and spins fast-path */
  uint8_t ticket;
  __CPROVER_atomic_begin();
  ticket = tl_next;
  tl_next = (uint8_t)(ticket + FIX_ONE);
  __CPROVER_atomic_end();
#ifndef MUTANT_2
  pso_fence_full();
#endif
  __CPROVER_assume(tl_current == ticket);
  pso_fence_acquire();
  if (tl_in_cs != 0u || tl_cs_data == 0u)
    tl_mutex_err = 1u;
  tl_in_cs = 1u;
  tl_cs_data = 2u;
  tl_in_cs = 0u;
  tl_unlock_holder(0u);
}

static void worker_tl_sleeper(int which)
{
  /* Contended slow-path waiter: acquires ticket, publishes sleeper (SEQ_CST),
   * rechecks tl_current, and enters futex wait if tl_current == 0. */
  uint8_t ticket;
  __CPROVER_atomic_begin();
  ticket = tl_next;
  tl_next = (uint8_t)(ticket + FIX_ONE);
  __CPROVER_atomic_end();
#ifndef MUTANT_2
  pso_fence_full();
#endif
  if (which == 2)
    tl_sleeper2 = 1u;
  else
    tl_sleeper3 = 1u;
#ifndef MUTANT_2
  pso_fence_full();
#endif
  uint8_t cur = tl_current;
  pso_fence_acquire();
  if (cur == 0u)
    {
      bool parked = false;
      __CPROVER_atomic_begin();
      if (tl_current == 0u)
        {
          if (which == 2) { tl_waiting2 = 1u; tl_woken2 = 0u; }
          else            { tl_waiting3 = 1u; tl_woken3 = 0u; }
          parked = true;
        }
      __CPROVER_atomic_end();

      if (parked)
        {
          __CPROVER_assume(tl_unlock0_done != 0u);
          pso_fence_acquire();
          __CPROVER_atomic_begin();
          if (which == 2)
            {
              tl_lost_wake_err = (tl_woken2 == 0u) ? 1u : tl_lost_wake_err;
              tl_waiting2 = 0u;
            }
          else
            {
              tl_lost_wake_err = (tl_woken3 == 0u) ? 1u : tl_lost_wake_err;
              tl_waiting3 = 0u;
            }
          __CPROVER_atomic_end();
        }
    }
  pso_fence_release();
  if (which == 2)
    tl_sleeper2 = 0u;
  else
    tl_sleeper3 = 0u;
}

/* =========================================================================
 * Mode 0 — Protocol C: prim_override_sole_glo + prim_override_bits (T4..T7)
 * Models the real VM state after boot: prim_override_sole_glo == G_BOOT (2)
 * so ordinary primitives G_USER (4) fast-skip without loading global->val or
 * prim_override_bits[]; a second override transitions sole_glo 2 -> 1 (MANY)
 * with release ordering after prim_override_bits/set/val publication.
 * ========================================================================= */

#define G_BOOT_PTR 2u
#define G_USER_PTR 4u
#define G_MANY_SENTINEL 1u

static volatile uint8_t prim_override_val = 0u;
static volatile uint8_t prim_override_set = 0u;
static volatile uint8_t prim_override_bits = 2u; /* bit 1 = G_BOOT */
static volatile uint8_t prim_override_sole_glo = G_BOOT_PTR;
static volatile uint8_t prim_err = 0u;

static void worker_prim_writer(void)
{
#ifdef MUTANT_3
  /* Mutant 3: transitions prim_override_sole_glo -> MANY before bits/val */
  prim_override_sole_glo = G_MANY_SENTINEL;
  prim_override_val = 42u;
  prim_override_set = 1u;
  prim_override_bits = 3u;
#else
  prim_override_val = 42u;
  pso_fence_release();
  prim_override_set = 1u;
  pso_fence_release();
  prim_override_bits = 3u;
  pso_fence_release();
  prim_override_sole_glo = G_MANY_SENTINEL;
#endif
}

static void worker_prim_reader(void)
{
  uint8_t sole = prim_override_sole_glo;
  if (sole != G_USER_PTR && sole != G_MANY_SENTINEL)
    return;
  pso_fence_acquire();
  uint8_t bits = prim_override_bits;
  if ((bits & 1u) == 0u)
    {
      prim_err = 1u;
      return;
    }
  pso_fence_acquire();
  if (prim_override_set != 0u)
    {
      pso_fence_acquire();
      if (prim_override_val != 42u)
        prim_err = 1u;
    }
  else
    {
      prim_err = 1u;
    }
}

/* =========================================================================
 * Mode 1 — Protocol A: Rest/Keyword Local Movable Nursery GC Root Remapping
 * ========================================================================= */

static void verify_rest_local_nursery_gc(void)
{
  uint16_t n0 = 0u, n1 = 111u, n2 = 0u, n3 = 222u, n4 = 0u, n5 = 333u;
  uint8_t r_caller = 1u;
  uint8_t r_saved  = 3u;
  uint8_t r_key    = 5u;

  uint8_t escaped = (uint8_t)(nondet_uint() & 1u);
  uint8_t req_words = ((nondet_uint() & 1u) != 0u) ? 4u : 7u;
  uint8_t soft_limit = 8u;

  bool aborted = (escaped != 0u);
  uint8_t live_words = 0u;
  uint8_t new_a = 0u, new_b = 0u, new_c = 0u;

  if (!aborted)
    {
      new_a = live_words++;
      new_b = live_words++;
#ifndef MUTANT_4
      new_c = live_words++;
#endif
      if ((uint8_t)(live_words + req_words) > soft_limit)
        aborted = true;
    }

  if (aborted)
    {
      assert(r_caller == 1u && n1 == 111u);
      assert(r_saved  == 3u && n3 == 222u);
      assert(r_key    == 5u && n5 == 333u);
      return;
    }

  /* Pass 2: compact into [0..live_words), poison tail [live_words..5] */
  uint16_t s0 = 0xDEADu, s1 = 0xDEADu, s2 = 0xDEADu;
  s0 = n1; /* new_a == 0 */
  s1 = n3; /* new_b == 1 */
#ifndef MUTANT_4
  s2 = n5; /* new_c == 2 */
#endif
  n0 = s0; n1 = s1; n2 = s2; n3 = 0xDEADu; n4 = 0xDEADu; n5 = 0xDEADu;

  r_caller = new_a;
  r_saved  = new_b;
#ifndef MUTANT_4
  r_key    = new_c;
#endif

  assert(r_caller < live_words);
  assert(r_saved  < live_words);
  assert(r_key    < live_words);
  assert(n0 == 111u && n1 == 222u);
  if (r_key == 2u) assert(n2 == 333u);
  assert((uint8_t)(live_words + req_words) <= soft_limit);
}

/* =========================================================================
 * Mode 1 — Protocol D: Post-Spin Lock-Free FFI Gate Retry + Barrier (T0..T7)
 * ========================================================================= */

static volatile uint8_t ffi_gate = 0u; /* bit 0 = LOCKED, bits 7..1 = active fast ops */
static volatile uint8_t sync_part_lock = 0u;
static volatile uint8_t sync_op_state = 0u; /* 0 = IDLE, 1 = RUNNING */
static volatile uint8_t parked0 = 1u;
static volatile uint8_t parked1 = 1u;
static volatile uint8_t parked2 = 1u;
static volatile uint8_t parked_count = 3u;
static volatile uint8_t major_phase = 0u;

static volatile uint8_t bar_phase_data = 0u;
static volatile uint8_t bar_arrived = 0u;
static volatile uint8_t bar_gen = 0u;

static volatile uint8_t ffi_snap_err = 0u;
static volatile uint8_t ffi_satb_err = 0u;
static volatile uint8_t bar_phase_err = 0u;

static bool ffi_gate_try_enter(void)
{
  bool ok = false;
  __CPROVER_atomic_begin();
  if ((ffi_gate & 1u) == 0u)
    {
      ffi_gate = (uint8_t)(ffi_gate + 2u);
      ok = true;
    }
  __CPROVER_atomic_end();
  if (ok)
    pso_fence_acquire();
  return ok;
}

static void ffi_gate_leave(void)
{
  pso_fence_release();
  __CPROVER_atomic_begin();
  ffi_gate = (uint8_t)(ffi_gate - 2u);
  __CPROVER_atomic_end();
}

static void sp_lock(void)
{
  __CPROVER_atomic_begin();
  __CPROVER_assume(sync_part_lock == 0u);
  sync_part_lock = 1u;
  __CPROVER_atomic_end();
  pso_fence_acquire();
}

static void sp_unlock(void)
{
  pso_fence_release();
  __CPROVER_atomic_begin();
  sync_part_lock = 0u;
  __CPROVER_atomic_end();
}

static void ffi_gate_lock_and_drain(void)
{
  __CPROVER_atomic_begin();
  ffi_gate = (uint8_t)(ffi_gate | 1u);
  __CPROVER_atomic_end();
  pso_fence_full();
  __CPROVER_assume((ffi_gate & (uint8_t)(~1u)) == 0u);
  pso_fence_acquire();
}

static void ffi_gate_unlock(void)
{
  pso_fence_release();
  __CPROVER_atomic_begin();
  ffi_gate = (uint8_t)(ffi_gate & (uint8_t)(~1u));
  __CPROVER_atomic_end();
}

static void clear_parked_slot(int id)
{
  if (id == 0) parked0 = 0u;
  else if (id == 1) parked1 = 0u;
  else parked2 = 0u;
  __CPROVER_atomic_begin();
  parked_count = (uint8_t)(parked_count - 1u);
  __CPROVER_atomic_end();
}

static void worker_ffi_unpark(int id)
{
  if (id == 0)
    {
      /* T0: initial lock-free fast path */
      if (ffi_gate_try_enter())
        {
          clear_parked_slot(0);
          uint8_t mp = major_phase;
          pso_fence_acquire();
          if (mp > 1u)
            ffi_satb_err = 1u;
          ffi_gate_leave();
        }
      return;
    }

  if (id == 1)
    {
      /* T1: post-spin lock-free gate retry once sync_op_state returns to IDLE */
      uint8_t st = sync_op_state;
      pso_fence_acquire();
      if (st == 0u)
        {
#ifdef MUTANT_5
          /* Mutant 5: unparks without re-acquiring ffi_gate_try_enter -> races
           * with a second coordinator that just locked ffi_gate! */
          clear_parked_slot(1);
          return;
#else
          if (ffi_gate_try_enter())
            {
              clear_parked_slot(1);
              uint8_t mp = major_phase;
              pso_fence_acquire();
              if (mp > 1u)
                ffi_satb_err = 1u;
              ffi_gate_leave();
            }
#endif
        }
      return;
    }

  /* T2: slow path under SYNC_PART_LOCK */
  sp_lock();
  __CPROVER_assume(sync_op_state == 0u);
  clear_parked_slot(2);
  sp_unlock();
}

static void worker_barrier_peer(int id)
{
  if (id == 3)
    {
      bar_phase_data = 1u;
      pso_fence_release();
    }
  uint8_t my_gen = bar_gen;
  uint8_t arr;
  __CPROVER_atomic_begin();
  arr = (uint8_t)(bar_arrived + 1u);
  bar_arrived = arr;
  __CPROVER_atomic_end();
  if (arr == 3u)
    {
      pso_fence_release();
      bar_arrived = 0u;
      bar_gen = (uint8_t)(my_gen + 1u);
    }
  else
    {
      __CPROVER_assume(bar_gen != my_gen);
      pso_fence_acquire();
    }
  if (id != 3 && bar_phase_data != 1u)
    bar_phase_err = 1u;
}

static void worker_coordinator(int cid)
{
  sp_lock();
  ffi_gate_lock_and_drain();
  sync_op_state = 1u;

  uint8_t sum1 = (uint8_t)(parked0 + parked1 + parked2);
  uint8_t cnt1 = parked_count;
  if (sum1 != cnt1)
    ffi_snap_err = 1u;

  uint8_t sum2 = (uint8_t)(parked0 + parked1 + parked2);
  if (sum2 != sum1)
    ffi_snap_err = 1u;

  if (cid == 6)
    {
      major_phase = 1u;
      pso_fence_release();
    }

  sync_op_state = 0u;
  ffi_gate_unlock();
  sp_unlock();
}

/* =========================================================================
 * 8-Thread Dispatcher (T0..T7)
 * ========================================================================= */

static uint8_t run_mode = 0u;

static void thread_entry(int tid)
{
  if (run_mode == 0u)
    {
      if (tid == 0)      worker_tl_t0();
      else if (tid == 1) worker_tl_t1();
      else if (tid == 2) worker_tl_sleeper(2);
      else if (tid == 3) worker_tl_sleeper(3);
      else if (tid == 4) worker_prim_writer();
      else               worker_prim_reader();
    }
  else
    {
      if (tid < 3)       worker_ffi_unpark(tid);
      else if (tid < 6)  worker_barrier_peer(tid);
      else               worker_coordinator(tid);
    }
}

int main(void)
{
  run_mode = (uint8_t)(nondet_uint() & 1u);

  if (run_mode == 1u)
    verify_rest_local_nursery_gc();

  __CPROVER_ASYNC_0: thread_entry(0);
  __CPROVER_ASYNC_1: thread_entry(1);
  __CPROVER_ASYNC_2: thread_entry(2);
  __CPROVER_ASYNC_3: thread_entry(3);
  __CPROVER_ASYNC_4: thread_entry(4);
  __CPROVER_ASYNC_5: thread_entry(5);
  __CPROVER_ASYNC_6: thread_entry(6);
  thread_entry(7);

  if (run_mode == 0u)
    {
      assert(tl_mutex_err == 0u);
      assert(tl_lost_wake_err == 0u);
      assert(prim_err == 0u);
    }
  else
    {
      assert(ffi_snap_err == 0u);
      assert(ffi_satb_err == 0u);
      assert(bar_phase_err == 0u);
    }

  return 0;
}
