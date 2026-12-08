/*
 * Bounded 8-Thread CBMC (--mm pso) formal verification model for Wave 19
 * native runtime optimizations:
 *
 *   1. Protocol A (mode 0, 8 concurrent threads T0..T7 under PSO):
 *      Lock-Free Idle-Path Blocking-FFI Park/Unpark Fast Path (sync_ffi_gate_u32):
 *        - T0..T1: 2 concurrent mutators entering blocking FFI lock-free via
 *          packed sync_ffi_gate_u32 (bit 0 = LOCKED, bits 7..1 = active fast ops),
 *          writing parked[id] = 1 and atomic parked_count += 1.
 *        - T2..T3: 2 concurrent parked mutators leaving blocking FFI lock-free
 *          via sync_ffi_gate_u32, clearing parked[id] = 0, atomic parked_count -= 1,
 *          and adopting satb_active = major_phase on unpark.
 *        - T4..T5: 2 concurrent slow-path mutators entering/leaving under SYNC_PART_LOCK
 *          with atomic parked[id] and atomic parked_count updates (verifying lock-free
 *          fast path + locked slow path coexistence without drift).
 *        - T6..T7: 2 concurrent GC/sync-op coordinators competing on SYNC_PART_LOCK,
 *          setting bit 0 on sync_ffi_gate_u32, draining in-flight fast transitions
 *          ((g & ~1u) == 0u) before snapshotting parked[0..5] vs parked_count,
 *          advancing major_phase to MARKING, then reopening sync_ffi_gate_u32.
 *      Verifies: zero parked[0..5] vs parked_count drift during snapshot, zero
 *      concurrent fast-path overlap with STW snapshot, and zero stale satb_active
 *      on unparked mutator return under PSO.
 *
 *   2. Protocol B (mode 0 setup, exact generational write-barrier safety):
 *      Cross-Processor Young-Object Write-Barrier Filter (wb_young_lo_ / wb_young_span_):
 *        - Models cross-processor stores into a peer young object across 2 epochs
 *          separated by STW promotion (young -> mature). Caches the exact young
 *          object body [wb_young_lo_, wb_young_lo_ + wb_young_span_) strictly
 *          when target_age == YOUNG && local_young_escaped == 1, and clears
 *          wb_young_span_ = 0 at STW GC.
 *        - Verifies: SATB shading is never bypassed, local_young_escaped == 1
 *          holds on every peer-young store of a local nursery pointer, and promoted
 *          mature objects always mark cards after STW reset.
 *
 *   3. Protocol C (mode 1, 8 concurrent threads T0..T7 under PSO):
 *      Single-Object 128-Byte-Padded SRFI-230 Atomic Box + Bounded 2-Attempt
 *      Chase-Lev Peer-Thief CAS Retry:
 *        - T0: owner pushing 2 items to Chase-Lev deque and publishing payload into
 *          embedded-slot padded atomic-box with PSO release ordering.
 *        - T1..T3: 3 peer thieves executing zero-barrier relaxed empty peek +
 *          bounded 2-attempt peer-thief CAS retry on top.
 *        - T4..T7: 4 concurrent atomic-box readers verifying initialized payload
 *          consistency and zero duplicate steals under PSO.
 *
 * Baseline verification:
 *   cbmc --sat-solver cadical --mm pso --bounds-check --signed-overflow-check --unwind 2 \
 *     dev/refactoring/modern-c/models/cbmc/wave19_padded_srfi230_young_wb_lockfree_ffi_and_steal_pso.c
 *
 * Mutant falsification (5/5 must FAIL with exit code 10):
 *   -DMUTANT_1  (sync_op_enter skips draining in-flight sync_ffi_gate_u32 fast transitions -> inconsistent snapshot)
 *   -DMUTANT_2  (___leave_blocking_ffi fast path drops satb_active adoption on unpark -> missed SATB marking)
 *   -DMUTANT_3  (STW GC fails to clear wb_young_span_ on promotion -> missed mature->young card mark)
 *   -DMUTANT_4  (wb_young_lo_/wb_young_span_ cached while local_young_escaped_ == 0 -> unrecorded local nursery escape)
 *   -DMUTANT_5  (Padded atomic-box / Chase-Lev push drops PSO release fence -> uninitialized payload read)
 */

#include <stdint.h>
#include <stdbool.h>
#include <stddef.h>
#include <assert.h>

extern unsigned int nondet_uint(void);
extern void __CPROVER_assume(bool);
extern void __CPROVER_atomic_begin(void);
extern void __CPROVER_atomic_end(void);
extern void __CPROVER_fence(const char *, ...);

/* =========================================================================
 * Protocol A: 8-Thread Lock-Free Idle-Path Blocking-FFI Park/Unpark Gate
 * ========================================================================= */

#ifdef MUTANT_1
#define FFI_DRAIN_FAST_GATE 0
#else
#define FFI_DRAIN_FAST_GATE 1
#endif

#ifdef MUTANT_2
#define FFI_ADOPT_SATB_ON_UNPARK 0
#else
#define FFI_ADOPT_SATB_ON_UNPARK 1
#endif

static uint8_t ffi_gate = 0u;      /* bit 0 = LOCKED, bits 7..1 = active fast ops */
static uint8_t part_lock = 0u;
static uint8_t coord_ran = 0u;
static uint8_t major_phase = 0u;   /* 0 = IDLE, 1 = MARKING */
static uint8_t parked[6] = { 0u, 0u, 1u, 1u, 0u, 1u };
static uint8_t parked_count = 3u;

static void ffi_enter_fast(uint8_t id) {
  bool fast_ok = false;
  __CPROVER_atomic_begin();
  if ((ffi_gate & 1u) == 0u) {
    ffi_gate = (uint8_t)(ffi_gate + 2u);
    fast_ok = true;
  }
  __CPROVER_atomic_end();
  if (!fast_ok) return;

  parked[id] = 1u;
  __CPROVER_atomic_begin();
  parked_count = (uint8_t)(parked_count + 1u);
  __CPROVER_atomic_end();
  __CPROVER_fence("WWfence", "RWfence");
  __CPROVER_atomic_begin();
  ffi_gate = (uint8_t)(ffi_gate - 2u);
  __CPROVER_atomic_end();
}

static void ffi_leave_fast(uint8_t id) {
  bool fast_ok = false;
  uint8_t local_satb = 0u;
  __CPROVER_atomic_begin();
  if ((ffi_gate & 1u) == 0u) {
    ffi_gate = (uint8_t)(ffi_gate + 2u);
    fast_ok = true;
  }
  __CPROVER_atomic_end();
  if (!fast_ok) return;

  __CPROVER_fence("RRfence", "RWfence");
  parked[id] = 0u;
  __CPROVER_atomic_begin();
  parked_count = (uint8_t)(parked_count - 1u);
  __CPROVER_atomic_end();
  if (FFI_ADOPT_SATB_ON_UNPARK) {
    __CPROVER_fence("RRfence", "RWfence");
    local_satb = major_phase;
  }
  /* While holding the fast ticket (ffi_gate >= 2), no coordinator can finish
   * draining and advance major_phase 0 -> 1; thus if major_phase is already
   * MARKING (1), local_satb MUST have adopted 1. */
  assert(major_phase == 0u || local_satb == 1u);
  __CPROVER_fence("WWfence", "RWfence");
  __CPROVER_atomic_begin();
  ffi_gate = (uint8_t)(ffi_gate - 2u);
  __CPROVER_atomic_end();
}

static void ffi_slow_enter(uint8_t id) {
  bool locked = false;
  __CPROVER_atomic_begin();
  if (part_lock == 0u) {
    part_lock = 1u;
    locked = true;
  }
  __CPROVER_atomic_end();
  if (!locked) return;

  parked[id] = 1u;
  __CPROVER_atomic_begin();
  parked_count = (uint8_t)(parked_count + 1u);
  __CPROVER_atomic_end();
  __CPROVER_fence("WWfence", "RWfence");
  __CPROVER_atomic_begin();
  part_lock = 0u;
  __CPROVER_atomic_end();
}

static void ffi_slow_leave(uint8_t id) {
  bool locked = false;
  uint8_t local_satb = 0u;
  __CPROVER_atomic_begin();
  if (part_lock == 0u) {
    part_lock = 1u;
    locked = true;
  }
  __CPROVER_atomic_end();
  if (!locked) return;

  __CPROVER_fence("RRfence", "RWfence");
  parked[id] = 0u;
  __CPROVER_atomic_begin();
  parked_count = (uint8_t)(parked_count - 1u);
  __CPROVER_atomic_end();
  if (FFI_ADOPT_SATB_ON_UNPARK) {
    __CPROVER_fence("RRfence", "RWfence");
    local_satb = major_phase;
  }
  assert(major_phase == 0u || local_satb == 1u);
  __CPROVER_fence("WWfence", "RWfence");
  __CPROVER_atomic_begin();
  part_lock = 0u;
  __CPROVER_atomic_end();
}

static void ffi_coord(void) {
  bool locked = false;
  __CPROVER_atomic_begin();
  if (part_lock == 0u && coord_ran == 0u) {
    part_lock = 1u;
    coord_ran = 1u;
    ffi_gate = (uint8_t)(ffi_gate | 1u);
    locked = true;
  }
  __CPROVER_atomic_end();
  if (!locked) return;

  /* Drain any in-flight lock-free fast-path transitions before snapshot */
  if (FFI_DRAIN_FAST_GATE) {
    __CPROVER_assume((ffi_gate & (uint8_t)~1u) == 0u);
    __CPROVER_fence("RRfence", "RWfence");
  }

  /* Snapshot parked[0..5] & parked_count; must be exact & disjoint from fast ops */
  uint8_t snap_sum = (uint8_t)(parked[0] + parked[1] + parked[2] +
                               parked[3] + parked[4] + parked[5]);
  uint8_t snap_c = parked_count;
  uint8_t snap_active = (uint8_t)(ffi_gate & (uint8_t)~1u);
  assert(snap_active == 0u);
  assert(snap_c == snap_sum);

  /* Simulate STW GC activating Concurrent SATB Major GC */
  major_phase = 1u;
  __CPROVER_fence("WWfence", "RWfence");

  /* Reopen lock-free fast gate and release SYNC_PART_LOCK */
  __CPROVER_atomic_begin();
  ffi_gate = (uint8_t)(ffi_gate & (uint8_t)~1u);
  part_lock = 0u;
  __CPROVER_atomic_end();
}

/* =========================================================================
 * Protocol B: Cross-Processor Young-Object Write-Barrier Filter
 * ========================================================================= */

#ifdef MUTANT_3
#define WB_CLEAR_YOUNG_CACHE_ON_STW 0
#else
#define WB_CLEAR_YOUNG_CACHE_ON_STW 1
#endif

#ifdef MUTANT_4
#define WB_REQUIRE_ESCAPED_FOR_CACHE 0
#else
#define WB_REQUIRE_ESCAPED_FOR_CACHE 1
#endif

static void check_young_wb_filter_protocol(void) {
  uint8_t sec_age = 0u; /* 0 = YOUNG, 1 = MATURE (promoted at STW) */
  uint8_t card_marked = 0u;
  uint8_t satb_shaded = 0u;
  uint8_t wb_satb_active = 1u;
  uint8_t wb_young_cached = 0u;
  uint8_t local_young_escaped = 0u;
  uint8_t peer_holds_local_young = 0u;
  uint8_t missed_card_on_mature = 0u;

  /* Epoch 1: Store #1 — write a mature or local pointer into peer young object */
  bool store1_val_is_local = (nondet_uint() & 1u) != 0u;
  if (wb_satb_active) {
    satb_shaded = 1u;
  }
  if (!wb_young_cached) {
    if (store1_val_is_local) {
      local_young_escaped = 1u;
      peer_holds_local_young = 1u;
    }
    if (sec_age == 0u) {
      if (!WB_REQUIRE_ESCAPED_FOR_CACHE || local_young_escaped != 0u) {
        wb_young_cached = 1u;
      }
    } else {
      card_marked = 1u;
    }
  }

  /* Epoch 1: Store #2 — write a local-nursery young pointer into the same peer young object */
  if (wb_satb_active) {
    satb_shaded = 1u;
  }
  peer_holds_local_young = 1u;
  if (!wb_young_cached) {
    local_young_escaped = 1u;
  }
  /* Invariant 1: whenever peer_holds_local_young == 1, local_young_escaped MUST be 1 */
  assert(!peer_holds_local_young || local_young_escaped == 1u);

  /* STW Minor GC promotes object from YOUNG (0) to MATURE (1) */
  sec_age = 1u;
  card_marked = 0u;
  if (WB_CLEAR_YOUNG_CACHE_ON_STW) {
    wb_young_cached = 0u;
  }

  /* Epoch 2: Store #3 — write a new young pointer into the now-MATURE object */
  if (!wb_young_cached) {
    if (sec_age == 1u) {
      card_marked = 1u;
    }
  } else {
    if (sec_age == 1u) {
      missed_card_on_mature = 1u;
    }
  }

  /* Invariant 2: mature->young write after STW MUST mark card */
  assert(card_marked == 1u && missed_card_on_mature == 0u);
  /* Invariant 3: SATB shading is never bypassed */
  assert(satb_shaded == 1u);
}

/* =========================================================================
 * Protocol C: 8-Thread Embedded-Slot Padded Atomic-Box + Chase-Lev 2-Attempt Steal
 * ========================================================================= */

#ifdef MUTANT_5
#define ATOMIC_BOX_REL_FENCE 0
#else
#define ATOMIC_BOX_REL_FENCE 1
#endif

static uint8_t cl_buf0 = 0u, cl_buf1 = 0u;
static uint8_t cl_payload0 = 0u, cl_payload1 = 0u;
static uint8_t cl_stolen0 = 0u, cl_stolen1 = 0u;
static uint8_t cl_top = 0u;
static uint8_t cl_bot = 0u;

static uint8_t abox_payload = 0u;
static uint8_t abox_slot = 0u; /* embedded structure field[0] */

static void proto_c_owner(void) {
  cl_payload0 = 41u;
  cl_buf0 = 1u;
  if (ATOMIC_BOX_REL_FENCE) __CPROVER_fence("WWfence", "RWfence");
  cl_bot = 1u;

  cl_payload1 = 42u;
  cl_buf1 = 2u;
  if (ATOMIC_BOX_REL_FENCE) __CPROVER_fence("WWfence", "RWfence");
  cl_bot = 2u;

  abox_payload = 77u;
  if (ATOMIC_BOX_REL_FENCE) __CPROVER_fence("WWfence", "RWfence");
  abox_slot = 1u;
}

static void proto_c_thief(void) {
  /* Attempt 1 */
  uint8_t t = cl_top;
  uint8_t b = cl_bot;
  if (t < b && t < 2u) {
    __CPROVER_fence("RRfence", "RWfence");
    uint8_t item = (t == 0u) ? cl_buf0 : cl_buf1;
    uint8_t pay  = (t == 0u) ? cl_payload0 : cl_payload1;
    bool won = false;
    __CPROVER_atomic_begin();
    if (cl_top == t) {
      cl_top = (uint8_t)(t + 1u);
      won = true;
      if (t == 0u) { cl_stolen0++; assert(cl_stolen0 <= 1u); }
      else         { cl_stolen1++; assert(cl_stolen1 <= 1u); }
    }
    __CPROVER_atomic_end();
    if (won) {
      assert(item != 0u && pay != 0u);
      return;
    }
    /* Bounded Attempt 2 on peer-thief CAS loss */
    t = cl_top;
    b = cl_bot;
    if (t < b && t < 2u) {
      __CPROVER_fence("RRfence", "RWfence");
      item = (t == 0u) ? cl_buf0 : cl_buf1;
      pay  = (t == 0u) ? cl_payload0 : cl_payload1;
      won = false;
      __CPROVER_atomic_begin();
      if (cl_top == t) {
        cl_top = (uint8_t)(t + 1u);
        won = true;
        if (t == 0u) { cl_stolen0++; assert(cl_stolen0 <= 1u); }
        else         { cl_stolen1++; assert(cl_stolen1 <= 1u); }
      }
      __CPROVER_atomic_end();
      if (won) {
        assert(item != 0u && pay != 0u);
      }
    }
  }
}

static void proto_c_reader(void) {
  uint8_t v = abox_slot;
  if (v == 1u) {
    __CPROVER_fence("RRfence", "RWfence");
    assert(abox_payload == 77u);
  }
}

/* =========================================================================
 * 8-Thread Dispatcher (T0..T7 with value-passed mode)
 * ========================================================================= */

static void thread_entry(uint8_t tid, uint8_t mode) {
  if (mode == 0u) {
    if (tid < 2u)
      ffi_enter_fast(tid);
    else if (tid < 4u)
      ffi_leave_fast(tid);
    else if (tid == 4u)
      ffi_slow_enter(4u);
    else if (tid == 5u)
      ffi_slow_leave(5u);
    else
      ffi_coord();
  } else {
    if (tid == 0u)
      proto_c_owner();
    else if (tid < 4u)
      proto_c_thief();
    else
      proto_c_reader();
  }
}

int main(void) {
  uint8_t mode = (uint8_t)(nondet_uint() & 1u);

  if (mode == 0u)
    check_young_wb_filter_protocol();

  __CPROVER_ASYNC_0: thread_entry(0u, mode);
  __CPROVER_ASYNC_1: thread_entry(1u, mode);
  __CPROVER_ASYNC_2: thread_entry(2u, mode);
  __CPROVER_ASYNC_3: thread_entry(3u, mode);
  __CPROVER_ASYNC_4: thread_entry(4u, mode);
  __CPROVER_ASYNC_5: thread_entry(5u, mode);
  __CPROVER_ASYNC_6: thread_entry(6u, mode);
  __CPROVER_ASYNC_7: thread_entry(7u, mode);

  return 0;
}
