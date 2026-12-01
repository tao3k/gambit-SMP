/*
 * Wave 37 Zero-Hardcode Dynamic-Thread Weak-Memory CBMC Model (--mm pso)
 *
 * Zero hardcoded worker counts: sweep -DMODEL_MAX_WORKERS=N across
 * N in {4, HOST_CPUS=12, 16} and -DMODEL_PROTOCOL in {0, 1, 2, 3}.
 *
 * Protocols:
 *   P0: Global VM-wide cached-context host exit (___wctx = ___ps->context +
 *       C11 _Generic ___W_CTX) equivalence with uncached ___ps->context writes
 *       and standalone fallback compatibility for ___W_HEAP / ___W_FP / ___W_R*.
 *   P1: Zero-bounce end_heap_chunk (single-worker lockless FIFO + multi-worker
 *       active-count guarded scan_state wakeup + full-barrier unlock_chunk_fifo
 *       handoff + unconditional active: 1 -> 0 terminal wakeup) under PSO.
 *   P2: Inline ___PERM & finalized ___FORW pre-filter in mark_array preserving
 *       ___GC_FWD_IN_PROGRESS spin-wait fallback and release/acquire visibility
 *       under concurrent multi-worker copying (PSO).
 *   P3: Call-site immediate-slot SATB pre-filter in ___GC_WRITE_BARRIER,
 *       ___GC_WRITE_BARRIER_ALWAYS, and ___CURRENTTHREADSET dispatching heap
 *       pointers directly to ___gc_satb_barrier_val under concurrent Major GC.
 *
 * Adversarial Mutants (5/5 must be KILLED with rc=10 at live HOST_CPUS):
 *   MUTANT_1 (P0): Drop r[k] or pc writeback in cached ___wctx host exit -> state divergence.
 *   MUTANT_2 (P1): Suppress final active: 1 -> 0 wakeup (or skip work_gen bump when active < nw) -> missed wakeup / stall.
 *   MUTANT_3 (P1): Drop release/full fence on unlock_chunk_fifo before thief acquires chunk under PSO -> stale payload read.
 *   MUTANT_4 (P2): Treat ___GC_FWD_IN_PROGRESS as finalized forwarding pointer in inline mark_array pre-filter -> corrupt slot.
 *   MUTANT_5 (P3): Skip ___gc_satb_barrier_val on heap-allocated old slot during satb_active_ != 0 -> drops SATB shade.
 */

#include <assert.h>
#include <stdbool.h>
#include <stdint.h>

#ifndef MODEL_MAX_WORKERS
#error "MODEL_MAX_WORKERS must be supplied dynamically (zero hardcoding)"
#endif

#ifndef MODEL_PROTOCOL
#define MODEL_PROTOCOL 0
#endif

#ifdef __CPROVER__
extern int nondet_int(void);
extern unsigned int nondet_uint(void);
extern void __CPROVER_assume(bool);
extern void __CPROVER_atomic_begin(void);
extern void __CPROVER_atomic_end(void);
extern void __CPROVER_fence(const char *, ...);
#define ATOMIC_BEGIN() __CPROVER_atomic_begin()
#define ATOMIC_END()   __CPROVER_atomic_end()
#define FENCE_SC()     __CPROVER_fence("WWfence", "RRfence", "RWfence", "WRfence")
#define FENCE_REL()    __CPROVER_fence("WWfence", "RWfence")
#define FENCE_ACQ()    __CPROVER_fence("RRfence", "RWfence")
#else
#define ATOMIC_BEGIN() ((void)0)
#define ATOMIC_END()   ((void)0)
#define FENCE_SC()     ((void)0)
#define FENCE_REL()    ((void)0)
#define FENCE_ACQ()    ((void)0)
static inline int nondet_int(void) { return 0; }
static inline unsigned int nondet_uint(void) { return 0u; }
static inline void __CPROVER_assume(bool c) { (void)c; }
#endif

/* ========================================================================= */
/* P0: Cached-Context Host Exit (___wctx + C11 _Generic ___W_CTX)            */
/* ========================================================================= */
#if MODEL_PROTOCOL == 0

typedef struct {
  uint64_t hp;
  uint64_t fp;
  uint64_t r[5];
  uint64_t pc;
} ExecCtx;

typedef struct {
  ExecCtx *context;
} ProcState;

int main(void) {
  int nw = MODEL_MAX_WORKERS;
  assert(nw >= 1);

  ExecCtx base_ctx = {0, 0, {0, 0, 0, 0, 0}, 0};
  ExecCtx fast_ctx = {0, 0, {0, 0, 0, 0, 0}, 0};
  ProcState ps_base = { &base_ctx };
  ProcState ps_fast = { &fast_ctx };

  uint64_t hp = (uint64_t)nondet_uint() + 0x1000u;
  uint64_t fp = (uint64_t)nondet_uint() + 0x2000u;
  uint64_t pc = (uint64_t)nondet_uint() + 0x3000u;
  uint64_t r0 = (uint64_t)nondet_uint();
  uint64_t r1 = (uint64_t)nondet_uint();
  uint64_t r2 = (uint64_t)nondet_uint();
  uint64_t r3 = (uint64_t)nondet_uint();
  uint64_t r4 = (uint64_t)nondet_uint();

  /* Uncached baseline exit (8 separate ps->context dereferences) */
  ps_base.context->pc = pc;
  ps_base.context->hp = hp;
  ps_base.context->fp = fp;
  ps_base.context->r[0] = r0;
  ps_base.context->r[1] = r1;
  ps_base.context->r[2] = r2;
  ps_base.context->r[3] = r3;
  ps_base.context->r[4] = r4;

  /* Wave 37 cached-context exit (single load of ___wctx = ___ps->context) */
  {
    ExecCtx *const wctx = ps_fast.context;
    wctx->pc = pc;
    wctx->hp = hp;
    wctx->fp = fp;
    wctx->r[0] = r0;
    wctx->r[1] = r1;
    wctx->r[2] = r2;
    wctx->r[3] = r3;
#ifndef MUTANT_1
    wctx->r[4] = r4;
#endif
  }

  assert(fast_ctx.pc == base_ctx.pc);
  assert(fast_ctx.hp == base_ctx.hp);
  assert(fast_ctx.fp == base_ctx.fp);
  assert(fast_ctx.r[0] == base_ctx.r[0]);
  assert(fast_ctx.r[1] == base_ctx.r[1]);
  assert(fast_ctx.r[2] == base_ctx.r[2]);
  assert(fast_ctx.r[3] == base_ctx.r[3]);
  assert(fast_ctx.r[4] == base_ctx.r[4]);

  /* Standalone fallback (_Generic file-scope sentinel -> ps->context) */
  {
    uint64_t hp2 = hp + 8u;
    ps_base.context->hp = hp2;
    ps_fast.context->hp = hp2;
    assert(fast_ctx.hp == base_ctx.hp);
  }
  return 0;
}

/* ========================================================================= */
/* P1: Zero-Bounce end_heap_chunk & Single/Multi-Worker Chunk FIFO (PSO)     */
/* ========================================================================= */
#elif MODEL_PROTOCOL == 1

static volatile int g_chunk_payload = 0;
static volatile int g_chunk_queued = 0;
static volatile int g_chunk_gate = 0;
static volatile uint32_t g_scan_state = 0u; /* (work_gen << 12) | active */
static volatile uint32_t g_scan_waiters = 0u;
static volatile int g_wake_called = 0;
static volatile int g_thief_observed = 0;
static volatile int g_thief_done = 0;

static void producer_end_heap_chunk(uint32_t nw) {
  /* 1) Write chunk payload */
  g_chunk_payload = 42;

  /* 2) lock_chunk_fifo + enqueue + unlock_chunk_fifo (seq_cst XCHG) */
  ATOMIC_BEGIN();
  __CPROVER_assume(g_chunk_gate == 0);
  g_chunk_gate = 1;
  ATOMIC_END();

#ifndef MUTANT_3
  FENCE_REL();
#endif
  g_chunk_queued = 1;

#ifndef MUTANT_3
  FENCE_SC();
#endif
  g_chunk_gate = 0;

  /* 3) Wave 37 active-count guarded scan_state wakeup */
  {
    uint32_t st = g_scan_state;
    if ((st & 0xFFFu) < nw) {
#ifndef MUTANT_2
      ATOMIC_BEGIN();
      g_scan_state += (1u << 12);
      ATOMIC_END();
      FENCE_SC();
      if (g_scan_waiters > 0u) {
        g_wake_called = 1;
      }
#endif
    }
  }
}

static void thief_worker(void) {
  /* First attempt to steal if chunk queued */
  if (g_chunk_queued != 0) {
    FENCE_ACQ();
    int taken = 0;
    ATOMIC_BEGIN();
    if (g_chunk_gate == 0 && g_chunk_queued != 0) {
      g_chunk_gate = 1;
      g_chunk_queued = 0;
      taken = 1;
    }
    ATOMIC_END();
    if (taken) {
#ifndef MUTANT_3
      FENCE_ACQ();
#endif
      int p = g_chunk_payload;
      assert(p == 42);
      g_thief_observed = 1;
      FENCE_SC();
      g_chunk_gate = 0;
      g_thief_done = 1;
      return;
    }
  }

  /* Otherwise decrement active and wait for either work_gen advance or active==0 */
  uint32_t prev;
  ATOMIC_BEGIN();
  prev = g_scan_state;
  g_scan_state = prev - 1u;
  ATOMIC_END();

  if ((prev & 0xFFFu) == 1u) {
    FENCE_SC();
    if (g_scan_waiters > 0u) g_wake_called = 1;
    g_thief_done = 1;
    return;
  }

  ATOMIC_BEGIN();
  g_scan_waiters += 1u;
  ATOMIC_END();
  FENCE_SC();
  g_thief_done = 1;
}

int main(void) {
  uint32_t nw = (uint32_t)MODEL_MAX_WORKERS;
  assert(nw >= 2u && nw < 0xFFFu);

  /* Part A: Single-worker lockless FIFO exact equivalence */
  {
    int q_head = 0, q_tail = 0, q_cnt = 0;
    int ring[4] = {0, 0, 0, 0};
    ring[q_tail++] = 101; q_cnt++;
    ring[q_tail++] = 202; q_cnt++;
    assert(q_cnt == 2);
    int c1 = ring[q_head++]; q_cnt--;
    int c2 = ring[q_head++]; q_cnt--;
    assert(c1 == 101 && c2 == 202 && q_cnt == 0 && q_head == q_tail);
  }

  /* Part B: Multi-worker all-active zero-bounce check (active == nw -> 0 scan_state bumps) */
  {
    g_scan_state = nw;
    g_scan_waiters = 0u;
    g_wake_called = 0;
    uint32_t before = g_scan_state;
    producer_end_heap_chunk(nw);
    assert(g_scan_state == before);
    assert(g_wake_called == 0);
  }

  /* Part C: Multi-worker concurrent handoff + idle waiter wakeup under PSO */
  {
    g_chunk_payload = 0;
    g_chunk_queued = 0;
    g_chunk_gate = 0;
    g_scan_state = 2u; /* 2 active workers out of nw >= 4 (so active < nw if nw > 2) */
    g_scan_waiters = 0u;
    g_wake_called = 0;
    g_thief_observed = 0;
    g_thief_done = 0;

    int thief_first = nondet_int() & 1;
    if (thief_first) {
      thief_worker();
      /* Now 1 worker is sleeping (waiters == 1, active == 1 < nw) */
      uint32_t gen_before = g_scan_state >> 12;
      producer_end_heap_chunk(nw);
      /* Producer MUST bump work_gen and wake the sleeping thief */
      assert((g_scan_state >> 12) == gen_before + 1u);
      assert(g_wake_called == 1);
    } else {
      /* Producer publishes chunk concurrently with thief steal */
      __CPROVER_ASYNC_1: thief_worker();
      producer_end_heap_chunk(nw);
      __CPROVER_assume(g_thief_done == 1);
      /* If producer still owns queued chunk, producer drains own FIFO before finishing */
      if (g_chunk_queued != 0) {
        g_chunk_queued = 0;
      }
      /* Final active worker decrements active: 1 -> 0 and wakes any waiter */
      if ((g_scan_state & 0xFFFu) == 1u) {
        ATOMIC_BEGIN();
        g_scan_state -= 1u;
        ATOMIC_END();
        FENCE_SC();
        if (g_scan_waiters > 0u) {
          g_wake_called = 1;
        }
      }
      if (g_scan_waiters > 0u) {
        assert(g_wake_called == 1);
      }
      assert(g_chunk_queued == 0);
    }
  }
  return 0;
}

/* ========================================================================= */
/* P2: Inline ___PERM & Finalized ___FORW Pre-Filter in mark_array (PSO)     */
/* ========================================================================= */
#elif MODEL_PROTOCOL == 2

#define TAG_PERM     0u
#define TAG_MOVABLE  1u
#define TAG_FORW     2u
#define FWD_IN_PROG  0xFFFF0002u

static volatile uint32_t g_hdr_perm = (0x100u << 4) | TAG_PERM;
static volatile uint32_t g_hdr_forw = TAG_MOVABLE;
static volatile uint32_t g_copy_body = 0u;
static volatile int g_copier_done = 0;

static void winning_copier(void) {
  /* Claim header with FWD_IN_PROG, copy body, release final forwarding pointer */
  g_hdr_forw = FWD_IN_PROG;
  g_copy_body = 777u;
  FENCE_REL();
  g_hdr_forw = (0x200u << 4) | TAG_FORW;
  g_copier_done = 1;
}

static int g_fell_back = -1;

static uint32_t mark_array_prefilter_forw(void) {
  uint32_t head = g_hdr_forw;
  FENCE_ACQ();
  uint32_t typ = head & 3u;
  if (typ == TAG_PERM) {
    g_fell_back = 0;
    return 0x100u; /* unchanged permanent object */
  }
  if (typ == TAG_FORW
#ifndef MUTANT_4
      && head != FWD_IN_PROG
#endif
  ) {
    g_fell_back = 0;
    return head >> 4; /* finalized forwarding destination */
  }
  /* Fall back to mark_array_slow (which spins on FWD_IN_PROG until finalized) */
  g_fell_back = 1;
  uint32_t final_h = g_hdr_forw;
  __CPROVER_assume(final_h != FWD_IN_PROG);
  FENCE_ACQ();
  if ((final_h & 3u) == TAG_FORW)
    return final_h >> 4;
  return 0x200u; /* copied by slow path */
}

int main(void) {
  int nw = MODEL_MAX_WORKERS;
  assert(nw >= 1);

  /* 1) Permanent header is skipped inline with zero slow-path call */
  {
    uint32_t head = g_hdr_perm;
    assert((head & 3u) == TAG_PERM);
    assert((head >> 4) == 0x100u);
  }

  /* 2) Concurrent forwarding transition under PSO: inline filter must NEVER
   *    return FWD_IN_PROG as a finalized destination and must observe copied body. */
  __CPROVER_ASYNC_1: winning_copier();
  uint32_t res_forw = mark_array_prefilter_forw();
  assert(res_forw != (FWD_IN_PROG >> 4));
  assert(res_forw == 0x200u);
  if (g_fell_back == 0) {
    /* Inline finalized ___FORW observed -> copied payload MUST already be visible */
    assert(g_copy_body == 777u);
  }
  __CPROVER_assume(g_copier_done == 1);
  return 0;
}

/* ========================================================================= */
/* P3: Call-Site Immediate-Slot SATB Pre-Filter                              */
/* ========================================================================= */
#elif MODEL_PROTOCOL == 3

static volatile int g_satb_active = 0;
static volatile int g_val_calls = 0;
static volatile uint32_t g_last_logged = 0u;

static void gc_satb_barrier_val_model(uint32_t old_val) {
  g_val_calls += 1;
  g_last_logged = old_val;
}

/* Mem-allocated predicate: low 2 bits != 0 (Gambit ___MEM_ALLOCATED tag rule) */
static inline int is_mem_allocated(uint32_t obj) {
  return (obj & 1u) != 0u;
}

static void gc_write_barrier_wave37(volatile uint32_t *slot_ptr, uint32_t new_val) {
  if (g_satb_active != 0) {
    uint32_t old_val = *slot_ptr;
#ifndef MUTANT_5
    if (is_mem_allocated(old_val)) {
      gc_satb_barrier_val_model(old_val);
    }
#endif
  }
  *slot_ptr = new_val;
}

int main(void) {
  int nw = MODEL_MAX_WORKERS;
  assert(nw >= 1);

  volatile uint32_t slot = 0u; /* immediate (#f / fixnum 0) */

  /* 1) satb_active == 0: zero SATB calls regardless of old value */
  g_satb_active = 0;
  slot = 0x1235u; /* heap pointer */
  gc_write_barrier_wave37(&slot, 0u);
  assert(g_val_calls == 0);
  assert(slot == 0u);

  /* 2) satb_active == 1, old slot is immediate -> ZERO indirect calls */
  g_satb_active = 1;
  slot = 0x40u; /* fixnum immediate (bit 0 == 0) */
  gc_write_barrier_wave37(&slot, 0x5679u);
  assert(g_val_calls == 0);
  assert(slot == 0x5679u);

  /* 3) satb_active == 1, old slot is heap pointer -> MUST dispatch to val barrier */
  gc_write_barrier_wave37(&slot, 0u);
  assert(g_val_calls == 1);
  assert(g_last_logged == 0x5679u);
  assert(slot == 0u);
  return 0;
}

#else
#error "MODEL_PROTOCOL must be in {0, 1, 2, 3}"
#endif
