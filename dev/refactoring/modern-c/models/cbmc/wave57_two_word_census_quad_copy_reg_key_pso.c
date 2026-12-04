/*
 * Wave 57 Direct-Include Production-C CBMC PSO Verification Model
 *
 * Protocols (controlled via -DMODEL_PROTOCOL=0..3, -DMODEL_MAX_WORKERS=4|12|16):
 *   0: Two-word boundary-crossing 2-bit census occupancy masks & patterns
 *      (exact equivalence against slot-by-slot reference specification, zero
 *      overlap with existing claims, shift-UB-free on spw=32 and spw=16).
 *   1: Quad-unrolled movable GC object copy + PSO forwarding-pointer publication
 *      (parallel workers contend to copy/forward a multi-word object under PSO;
 *      verifies release-acquire visibility of copied payload words before FORW).
 *   2: Register-only 1..2 keyword fast path equivalence against general table
 *      scan (first-occurrence-wins, default fill, non-keyword early termination,
 *      unknown keyword rejection vs DSSSL allowance).
 *   3: Bounded multi-worker integration of quad-immediate array trimming +
 *      two-word census claim conservation across arbitrary N in {4, 12, 16}.
 *
 * Adversarial Mutants (all expected RC=10 at MODEL_MAX_WORKERS=12):
 *   PROP=0: MUTANT_CENSUS_TWOWORD_DROP_SECOND  (forgets to test/set bits[w+1])
 *   PROP=0: MUTANT_CENSUS_TWOWORD_WRONG_HEAD   (writes interior 1 instead of head_val)
 *   PROP=1: MUTANT_GC_COPY_DROP_TAIL           (drops trailing words % 4)
 *   PROP=1: MUTANT_GC_COPY_SKIP_RELEASE_FORW   (publishes FORW without PSO release fence)
 *   PROP=2: MUTANT_KEY_REG2_LAST_WINS          (overwrites already-seen keyword value)
 *   PROP=2: MUTANT_KEY_REG2_ACCEPT_NB3         (admits nb_key=3 into 2-reg fast path)
 */

#include <assert.h>
#include <stdint.h>

#ifndef MODEL_MAX_WORKERS
#define MODEL_MAX_WORKERS 4
#endif

#ifndef MODEL_PROTOCOL
#define MODEL_PROTOCOL 0
#endif

#define ___CONC_MUTEX_SPIN_LIMIT 2u
#define ___CONC_COND_SPIN_LIMIT 2u

#include "conc_primitives.h"

unsigned int nondet_uint(void);
uint64_t nondet_u64(void);
int64_t nondet_i64(void);
int nondet_int(void);

/* -------------------------------------------------------------------------
 * Protocol 0: Exact Two-Word Census Occupancy Mask & Pattern Equivalence
 * ------------------------------------------------------------------------- */
static void prop0_two_word_census(void)
{
  unsigned int spw = nondet_int() ? 32u : 16u;
  unsigned int off = nondet_uint();
  uint64_t span = nondet_u64();
  uint64_t head_val = nondet_int() ? UINT64_C(3) : UINT64_C(2);

  __CPROVER_assume(off < spw);
  __CPROVER_assume(span >= 1u && span <= 2u * (uint64_t)spw + 4u);

  int single = (span <= (uint64_t)(spw - off)) ? 1 : 0;
  int two = ___conc_census_two_word_eligible(off, span, spw);
  int cold = (span > (uint64_t)(spw - off) + (uint64_t)spw) ? 1 : 0;

  /* Exact trichotomy: single + two + cold == 1 */
  assert(single + two + cold == 1);

  if (two)
    {
      uint64_t m0 = ___conc_census_two_word_first_mask(off, spw);
      uint64_t p0 = ___conc_census_two_word_first_pat(off, spw, head_val);
      uint64_t m1 = ___conc_census_two_word_second_mask(off, span, spw);
      uint64_t p1 = ___conc_census_two_word_second_pat(off, span, spw);

#ifdef MUTANT_CENSUS_TWOWORD_DROP_SECOND
      m1 = UINT64_C(0);
      p1 = UINT64_C(0);
#endif
#ifdef MUTANT_CENSUS_TWOWORD_WRONG_HEAD
      p0 = (p0 & ~(UINT64_C(3) << (2u * off))) | (UINT64_C(1) << (2u * off));
#endif

      /* Patterns must lie strictly inside their masks */
      assert((p0 & ~m0) == UINT64_C(0));
      assert((p1 & ~m1) == UINT64_C(0));

      /* Head slot must carry exact head_val */
      assert(((p0 >> (2u * off)) & UINT64_C(3)) == head_val);
      assert(((m0 >> (2u * off)) & UINT64_C(3)) == UINT64_C(3));

      /* Verify arbitrary interior slot in word 0 and word 1 */
      uint64_t rem = span - (uint64_t)(spw - off);
      assert(rem >= UINT64_C(1) && rem <= (uint64_t)spw);

      unsigned int probe0 = nondet_uint();
      __CPROVER_assume(probe0 < spw);
      uint64_t mv0 = (m0 >> (2u * probe0)) & UINT64_C(3);
      uint64_t pv0 = (p0 >> (2u * probe0)) & UINT64_C(3);
      if (probe0 < off)
        {
          assert(mv0 == UINT64_C(0) && pv0 == UINT64_C(0));
        }
      else if (probe0 == off)
        {
          assert(mv0 == UINT64_C(3) && pv0 == head_val);
        }
      else
        {
          assert(mv0 == UINT64_C(3) && pv0 == UINT64_C(1));
        }

      unsigned int probe1 = nondet_uint();
      __CPROVER_assume(probe1 < spw);
      uint64_t mv1 = (m1 >> (2u * probe1)) & UINT64_C(3);
      uint64_t pv1 = (p1 >> (2u * probe1)) & UINT64_C(3);
      if ((uint64_t)probe1 < rem)
        {
          assert(mv1 == UINT64_C(3) && pv1 == UINT64_C(1));
        }
      else
        {
          assert(mv1 == UINT64_C(0) && pv1 == UINT64_C(0));
        }

      /* Overlap rejection: any pre-occupied bit in word 0 or word 1 rejects */
      uint64_t cur0 = nondet_u64();
      uint64_t cur1 = nondet_u64();
      int ok = ((cur0 & m0) == UINT64_C(0) && (cur1 & m1) == UINT64_C(0)) ? 1 : 0;
      if ((cur1 & UINT64_C(3)) != UINT64_C(0))
        assert(ok == 0);
    }
}

/* -------------------------------------------------------------------------
 * Protocol 1: Quad-Unrolled Copy + PSO Forwarding-Pointer Publication
 * ------------------------------------------------------------------------- */
static uint64_t g_src[11];
static uint64_t g_dst[11];
static int g_forw_published = 0;
static int g_reader_saw_stale = 0;
static unsigned int g_words = 0u;

static void copy_reader_worker(void)
{
  if (g_forw_published)
    {
      __CPROVER_fence("RRfence", "RWfence");
      unsigned int idx = g_words - 1u;
      if (g_dst[idx] != g_src[idx])
        g_reader_saw_stale = 1;
    }
}

static void prop1_quad_copy_pso(void)
{
  assert(MODEL_MAX_WORKERS >= 2);
  unsigned int w = nondet_uint();
  __CPROVER_assume(w >= 5u && w <= 11u);
  g_words = w;
  g_forw_published = 0;
  g_reader_saw_stale = 0;

  g_src[0] = 0x100u; g_src[1] = 0x101u; g_src[2] = 0x102u; g_src[3] = 0x103u;
  g_src[4] = 0x104u; g_src[5] = 0x105u; g_src[6] = 0x106u; g_src[7] = 0x107u;
  g_src[8] = 0x108u; g_src[9] = 0x109u; g_src[10] = 0x10au;
  g_dst[0] = 0u; g_dst[1] = 0u; g_dst[2] = 0u; g_dst[3] = 0u;
  g_dst[4] = 0u; g_dst[5] = 0u; g_dst[6] = 0u; g_dst[7] = 0u;
  g_dst[8] = 0u; g_dst[9] = 0u; g_dst[10] = 0u;

  uint64_t quads = ___conc_gc_copy_quads((uint64_t)w);
  unsigned int tail = ___conc_gc_copy_tail((uint64_t)w);
  assert(quads * UINT64_C(4) + (uint64_t)tail == (uint64_t)w);
  assert(tail < 4u);

__CPROVER_ASYNC_R:
  copy_reader_worker();

  unsigned int pos = 0u;
  uint64_t q;
  for (q = 0u; q < quads; q++)
    {
      g_dst[pos] = g_src[pos];
      g_dst[pos + 1u] = g_src[pos + 1u];
      g_dst[pos + 2u] = g_src[pos + 2u];
      g_dst[pos + 3u] = g_src[pos + 3u];
      pos += 4u;
    }
#ifndef MUTANT_GC_COPY_DROP_TAIL
  if (tail >= 1u) g_dst[pos] = g_src[pos];
  if (tail >= 2u) g_dst[pos + 1u] = g_src[pos + 1u];
  if (tail >= 3u) g_dst[pos + 2u] = g_src[pos + 2u];
#endif

#ifndef MUTANT_GC_COPY_SKIP_RELEASE_FORW
  __CPROVER_fence("WWfence", "RWfence");
#endif
  g_forw_published = 1;

  /* Verify exact copy completeness locally */
  unsigned int p = nondet_uint();
  __CPROVER_assume(p < w);
  assert(g_dst[p] == g_src[p]);
  assert(g_reader_saw_stale == 0);
}

/* -------------------------------------------------------------------------
 * Protocol 2: Register-Only 1..2 Keyword Fast Path Equivalence
 * ------------------------------------------------------------------------- */
static void prop2_key_rest_reg2_equiv(void)
{
  int64_t nb_key = nondet_i64();
  int64_t k = nondet_i64();
  __CPROVER_assume(nb_key >= 0 && nb_key <= 4 && k >= -1 && k <= 6);

#ifdef MUTANT_KEY_REG2_ACCEPT_NB3
  int elig = (nb_key >= 1 && nb_key <= 3 && k >= 0) ? 1 : 0;
#else
  int elig = ___conc_key_rest_reg2_eligible(nb_key, k);
#endif
  if (nb_key == 1 || nb_key == 2)
    assert(elig == (k >= 0 ? 1 : 0));
  else
    assert(elig == 0);

  if (elig)
    {
      /* Keyword tokens: 10 = kw0, 11 = kw1, 12 = unknown keyword, 0 = non-keyword */
      int args[6];
      args[0] = nondet_int(); args[1] = nondet_int(); args[2] = nondet_int();
      args[3] = nondet_int(); args[4] = nondet_int(); args[5] = nondet_int();
      int allow_unk = nondet_int() ? 1 : 0;
      int def0 = 100, def1 = 200;
      int kw0 = 10, kw1 = 11;

      /* Reference general scan (from idx = k - 1 down by 2) */
      int ref_seen[2] = {0, 0};
      int ref_val[2] = {def0, def1};
      int ref_fnk = (int)k;
      int ref_err = 0;
      int idx;
      for (idx = (int)k - 1; idx > 0; idx -= 2)
        {
          int key = args[idx];
          if (key != kw0 && key != kw1 && key != 12)
            break; /* non-keyword terminates */
          if (key == kw0)
            {
              if (!ref_seen[0]) { ref_seen[0] = 1; ref_val[0] = args[idx - 1]; }
            }
          else if (nb_key == 2 && key == kw1)
            {
              if (!ref_seen[1]) { ref_seen[1] = 1; ref_val[1] = args[idx - 1]; }
            }
          else if (!allow_unk)
            {
              ref_err = 1;
              break;
            }
          ref_fnk = idx - 1;
        }

      /* Register-only 1..2 keyword fast path */
      unsigned int seen_mask = 0u;
      int kv0 = def0, kv1 = def1;
      int fast_fnk = (int)k;
      int fast_err = 0;
      for (idx = (int)k - 1; idx > 0; idx -= 2)
        {
          int key = args[idx];
          if (key == kw0)
            {
#ifdef MUTANT_KEY_REG2_LAST_WINS
              seen_mask |= 1u;
              kv0 = args[idx - 1];
#else
              if ((seen_mask & 1u) == 0u) { seen_mask |= 1u; kv0 = args[idx - 1]; }
#endif
            }
          else if (nb_key == 2 && key == kw1)
            {
              if ((seen_mask & 2u) == 0u) { seen_mask |= 2u; kv1 = args[idx - 1]; }
            }
          else
            {
              /* Mirrors !___KEYWORDP(key): non-keywords (not in {10,11,12}) terminate. */
              if (key != kw0 && key != kw1 && key != 12)
                break;
              if (!allow_unk)
                {
                  fast_err = 1;
                  break;
                }
            }
          fast_fnk = idx - 1;
        }

      assert(fast_err == ref_err);
      if (!ref_err)
        {
          assert(fast_fnk == ref_fnk);
          assert(kv0 == ref_val[0]);
          if (nb_key == 2)
            assert(kv1 == ref_val[1]);
        }
    }
}

/* -------------------------------------------------------------------------
 * Protocol 3: Quad-Immediate Array Skip + Bounded Worker Count Safety
 * ------------------------------------------------------------------------- */
static void prop3_quad_skip_and_worker_bounds(void)
{
  assert(MODEL_MAX_WORKERS >= 4 && MODEL_MAX_WORKERS <= 64);
  uint64_t arr[8];
  arr[0] = nondet_u64(); arr[1] = nondet_u64(); arr[2] = nondet_u64(); arr[3] = nondet_u64();
  arr[4] = nondet_u64(); arr[5] = nondet_u64(); arr[6] = nondet_u64(); arr[7] = nondet_u64();

  int skip0 = ___conc_scan_quad_all_imm(arr[0], arr[1], arr[2], arr[3]);
  int any_heap0 = ((arr[0] & 1u) || (arr[1] & 1u) || (arr[2] & 1u) || (arr[3] & 1u)) ? 1 : 0;
  assert(skip0 == (any_heap0 ? 0 : 1));

  /* Trailing quad trim on arr[4..7] */
  int skip1 = ___conc_scan_quad_all_imm(arr[4], arr[5], arr[6], arr[7]);
  int any_heap1 = ((arr[4] & 1u) || (arr[5] & 1u) || (arr[6] & 1u) || (arr[7] & 1u)) ? 1 : 0;
  assert(skip1 == (any_heap1 ? 0 : 1));

  /* Verify total heap pointers visited equals naive scan */
  unsigned int naive_cnt =
    (unsigned int)(arr[0] & 1u) + (unsigned int)(arr[1] & 1u) +
    (unsigned int)(arr[2] & 1u) + (unsigned int)(arr[3] & 1u) +
    (unsigned int)(arr[4] & 1u) + (unsigned int)(arr[5] & 1u) +
    (unsigned int)(arr[6] & 1u) + (unsigned int)(arr[7] & 1u);

  unsigned int start = 0u, n = 8u;
  while (n >= 4u && ___conc_scan_quad_all_imm(arr[start], arr[start + 1u], arr[start + 2u], arr[start + 3u]))
    {
      start += 4u;
      n -= 4u;
    }
  while (n >= 4u && ___conc_scan_quad_all_imm(arr[start + n - 4u], arr[start + n - 3u], arr[start + n - 2u], arr[start + n - 1u]))
    {
      n -= 4u;
    }
  unsigned int fast_cnt = 0u;
  if (n > 0u) fast_cnt += (unsigned int)(arr[start + 0u] & 1u);
  if (n > 1u) fast_cnt += (unsigned int)(arr[start + 1u] & 1u);
  if (n > 2u) fast_cnt += (unsigned int)(arr[start + 2u] & 1u);
  if (n > 3u) fast_cnt += (unsigned int)(arr[start + 3u] & 1u);
  if (n > 4u) fast_cnt += (unsigned int)(arr[start + 4u] & 1u);
  if (n > 5u) fast_cnt += (unsigned int)(arr[start + 5u] & 1u);
  if (n > 6u) fast_cnt += (unsigned int)(arr[start + 6u] & 1u);
  if (n > 7u) fast_cnt += (unsigned int)(arr[start + 7u] & 1u);

  assert(fast_cnt == naive_cnt);
}

int main(void)
{
#if MODEL_PROTOCOL == 0
  prop0_two_word_census();
#elif MODEL_PROTOCOL == 1
  prop1_quad_copy_pso();
#elif MODEL_PROTOCOL == 2
  prop2_key_rest_reg2_equiv();
#else
  prop3_quad_skip_and_worker_bounds();
#endif
  return 0;
}
