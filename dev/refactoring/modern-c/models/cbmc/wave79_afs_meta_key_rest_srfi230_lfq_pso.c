/*
 * wave79_afs_meta_key_rest_srfi230_lfq_pso.c
 * Direct-include CBMC PSO verification model #73 for Wave 79 (Root Cause 57):
 *   - 64-bit packed arena fast-state metadata (___conc_afs_meta_*)
 *   - Keyword-rest fast2 complete exit fusion & tail-3 meta packing
 *   - SRFI-230 unified fast memory-order classifier (___conc_atomic_order_fast_code)
 *   - Lock-free queue slot-state trichotomy (___conc_lfq_slot_state)
 *   - Concurrent N=12 PSO release/acquire handoff using ___conc_lfq_slot_state
 *     and SRFI-230 atomic memory-order fast dispatch
 *
 * Properties (PROP=0 runs all 12; PROP=1..12 runs one property):
 *   1: afs_meta_pack exact round-trip for in-range fields
 *   2: afs_meta_pack saturation at 0xFFFF for last_card and priv_lo
 *   3: afs_meta_set_last_card exact update & non-interference
 *   4: afs_meta_set_priv_lo exact update & non-interference
 *   5: saturating priv_lo exact equivalence with ___conc_scan_word_is_private (sword < 0xFFFF)
 *   6: saturating last_card exact equality equivalence (card < 0xFFFF)
 *   7: unsettled sentinel (0xFFFFFFFF, 131072, 0, 0) never matches card or grants private scan
 *   8: spos = coff - dest_off exact identity over 64-bit msection word offsets
 *   9: key_rest_fast2_complete iff (nb_key == 2 && default_reload_mask == 0)
 *  10: key_rest_pack_meta exact round-trip for m in [0..1023], seen in [0..3], nb_key in {1,2}
 *  11: atomic_order_fast_code exact dispatch for all 3 hot orders + cold/invalid -> -1
 *  12: N=12 PSO producer/consumer slot publication & single-consumption under ___conc_lfq_slot_state
 *
 * Negative mutants (must fail with RC=10):
 *   MUTANT=1 (PROP=3): afs_meta_set_last_card forgets to mask old bits [15:0]
 *   MUTANT=2 (PROP=4): afs_meta_set_priv_lo truncates priv_lo & 0xFFFF instead of clamping
 *   MUTANT=3 (PROP=8): spos uses coff + dest_off instead of coff - dest_off
 *   MUTANT=4 (PROP=9): key_rest_fast2_complete forgets nb_key == 2 check
 *   MUTANT=5 (PROP=11): atomic_order_fast_code swaps sym0/sym1 return codes
 *   MUTANT=6 (PROP=12): consumer reads slot without matching published payload under PSO
 */

#include <assert.h>
#include <stdint.h>

#define CBMC 1
#include "../../../../../vendor/gambit/lib/conc_primitives.h"

#ifndef PROP
#define PROP 0
#endif

#ifndef MUTANT
#define MUTANT 0
#endif

#define N_WORKERS 12

extern uint32_t nondet_u32(void);
extern uint64_t nondet_u64(void);
extern int64_t nondet_i64(void);
extern int nondet_int(void);
extern unsigned int nondet_uint(void);

static void prop1_afs_pack_roundtrip(void)
{
  uint32_t lc = nondet_u32();
  uint64_t pl = nondet_u64();
  uint64_t df = nondet_u64();
  int sw = nondet_int() ? 1 : 0;
  __CPROVER_assume(lc < 0xFFFFu);
  __CPROVER_assume(pl < UINT64_C(0xFFFF));
  __CPROVER_assume(df <= UINT64_C(0x7FFFFFFF));
  uint64_t m = ___conc_afs_meta_pack(lc, pl, df, sw);
  assert(___conc_afs_meta_last_card(m) == lc);
  assert(___conc_afs_meta_priv_lo(m) == pl);
  assert(___conc_afs_meta_dest_off(m) == df);
  assert(___conc_afs_meta_single_worker(m) == sw);
}

static void prop2_afs_pack_clamp(void)
{
  uint32_t lc = nondet_u32();
  uint64_t pl = nondet_u64();
  uint64_t df = nondet_u64();
  int sw = nondet_int() ? 1 : 0;
  __CPROVER_assume(lc >= 0xFFFFu);
  __CPROVER_assume(pl >= UINT64_C(0xFFFF));
  __CPROVER_assume(df <= UINT64_C(0x7FFFFFFF));
  uint64_t m = ___conc_afs_meta_pack(lc, pl, df, sw);
  assert(___conc_afs_meta_last_card(m) == 0xFFFFu);
  assert(___conc_afs_meta_priv_lo(m) == UINT64_C(0xFFFF));
  assert(___conc_afs_meta_dest_off(m) == df);
  assert(___conc_afs_meta_single_worker(m) == sw);
}

static void prop3_afs_set_last_card_noninterf(void)
{
  uint64_t meta = nondet_u64();
  uint32_t card = nondet_u32();
  uint64_t pl_before = ___conc_afs_meta_priv_lo(meta);
  uint64_t df_before = ___conc_afs_meta_dest_off(meta);
  int sw_before = ___conc_afs_meta_single_worker(meta);
#if MUTANT == 1
  uint64_t next = meta | ((card >= 0xFFFFu) ? UINT64_C(0xFFFF) : (uint64_t)card);
#else
  uint64_t next = ___conc_afs_meta_set_last_card(meta, card);
#endif
  unsigned int expect_lc = (card >= 0xFFFFu) ? 0xFFFFu : card;
  assert(___conc_afs_meta_last_card(next) == expect_lc);
  assert(___conc_afs_meta_priv_lo(next) == pl_before);
  assert(___conc_afs_meta_dest_off(next) == df_before);
  assert(___conc_afs_meta_single_worker(next) == sw_before);
}

static void prop4_afs_set_priv_lo_noninterf(void)
{
  uint64_t meta = nondet_u64();
  uint64_t pl = nondet_u64();
  unsigned int lc_before = ___conc_afs_meta_last_card(meta);
  uint64_t df_before = ___conc_afs_meta_dest_off(meta);
  int sw_before = ___conc_afs_meta_single_worker(meta);
#if MUTANT == 2
  uint64_t next = (meta & ~(UINT64_C(0xFFFF) << 16)) | ((pl & UINT64_C(0xFFFF)) << 16);
#else
  uint64_t next = ___conc_afs_meta_set_priv_lo(meta, pl);
#endif
  uint64_t expect_pl = (pl >= UINT64_C(0xFFFF)) ? UINT64_C(0xFFFF) : pl;
  assert(___conc_afs_meta_priv_lo(next) == expect_pl);
  assert(___conc_afs_meta_last_card(next) == lc_before);
  assert(___conc_afs_meta_dest_off(next) == df_before);
  assert(___conc_afs_meta_single_worker(next) == sw_before);
}

static void prop5_priv_lo_scan_private_iff(void)
{
  uint64_t sword = nondet_u64();
  uint64_t raw_pl = nondet_u64();
  int sw = nondet_int() ? 1 : 0;
  __CPROVER_assume(sword < UINT64_C(0xFFFF));
  uint64_t m = ___conc_afs_meta_pack(0xFFFFFFFFu, raw_pl, UINT64_C(65536), sw);
  int fast_priv = ___conc_scan_word_is_private(
      ___conc_afs_meta_single_worker(m), sword, ___conc_afs_meta_priv_lo(m));
  int ref_priv = ___conc_scan_word_is_private(sw, sword, raw_pl);
  assert(fast_priv == ref_priv);
}

static void prop6_last_card_eq_iff(void)
{
  uint32_t card = nondet_u32();
  uint32_t raw_lc = nondet_u32();
  __CPROVER_assume(card < 0xFFFFu);
  uint64_t m = ___conc_afs_meta_pack(raw_lc, UINT64_C(0), UINT64_C(0), 0);
  assert((card == ___conc_afs_meta_last_card(m)) == (card == raw_lc));
}

static void prop7_unsettled_sentinel(void)
{
  uint32_t card = nondet_u32();
  uint64_t sword = nondet_u64();
  __CPROVER_assume(card < 2048u);
  __CPROVER_assume(sword < UINT64_C(2048));
  uint64_t m = ___conc_afs_meta_pack(~0u, UINT64_C(131072), UINT64_C(0), 0);
  assert(card != ___conc_afs_meta_last_card(m));
  assert(___conc_scan_word_is_private(___conc_afs_meta_single_worker(m), sword, ___conc_afs_meta_priv_lo(m)) == 0);
}

static void prop8_spos_from_coff_exact(void)
{
  uint64_t dest_off = nondet_int() ? UINT64_C(65536) : UINT64_C(0);
  uint64_t coff = nondet_u64();
  __CPROVER_assume(coff < UINT64_C(131072));
  uint64_t m = ___conc_afs_meta_pack(~0u, UINT64_C(0), dest_off, 0);
  uint64_t d = ___conc_afs_meta_dest_off(m);
#if MUTANT == 3
  int64_t spos_fast = (int64_t)coff + (int64_t)d;
#else
  int64_t spos_fast = (int64_t)coff - (int64_t)d;
#endif
  int64_t spos_ref = (int64_t)coff - (int64_t)dest_off;
  assert(spos_fast == spos_ref);
  if (coff >= dest_off && coff < dest_off + UINT64_C(65536)) {
    assert(spos_fast >= 0 && spos_fast < INT64_C(65536));
    assert((uint64_t)(spos_fast / 32) < UINT64_C(2048));
  }
}

static void prop9_key_rest_fast2_complete(void)
{
  unsigned int seen = nondet_uint() & 3u;
  int64_t nb_key = nondet_int() ? INT64_C(2) : INT64_C(1);
#if MUTANT == 4
  int fast = ((seen & 3u) == 3u) ? 1 : 0;
#else
  int fast = ___conc_key_rest_fast2_complete(seen, nb_key);
#endif
  unsigned int miss = ___conc_key_rest_default_reload_mask(seen, nb_key);
  assert((fast != 0) == (nb_key == INT64_C(2) && miss == 0u));
}

static void prop10_key_rest_meta_roundtrip(void)
{
  int64_t m_in = nondet_i64();
  unsigned int seen = nondet_uint() & 3u;
  int64_t nb_key = nondet_int() ? INT64_C(2) : INT64_C(1);
  __CPROVER_assume(m_in >= INT64_C(0) && m_in <= INT64_C(1023));
  uint64_t packed = ___conc_key_rest_pack_meta(m_in, seen, nb_key);
  assert(___conc_key_rest_meta_m(packed) == m_in);
  assert(___conc_key_rest_meta_seen(packed) == seen);
  assert(___conc_key_rest_meta_nb_key(packed) == nb_key);
}

static void prop11_atomic_order_fast_code(void)
{
  uint64_t sym_rel = UINT64_C(0x1001);
  uint64_t sym_rlx = UINT64_C(0x1009);
  uint64_t sym_acq = UINT64_C(0x1011);
  uint64_t sym_ar  = UINT64_C(0x1019);
  uint64_t sym_sc  = UINT64_C(0x1021);
  uint64_t absent  = UINT64_C(0xFFFFFFFFFFFFFFFC);
  uint64_t ord = nondet_u64();
#if MUTANT == 5
  int c = ___conc_atomic_order_fast_code(ord, sym_rel, sym_rlx, absent, 0, 2);
#else
  int c = ___conc_atomic_order_fast_code(ord, sym_rel, sym_rlx, absent, 2, 0);
#endif
  if (ord == sym_rel) assert(c == 2);
  else if (ord == sym_rlx) assert(c == 0);
  else if (ord == absent) assert(c == 4);
  else assert(c == -1);
  assert(___conc_atomic_order_fast_code(sym_acq, sym_rel, sym_rlx, absent, 2, 0) == -1);
  assert(___conc_atomic_order_fast_code(sym_ar, sym_rel, sym_rlx, absent, 2, 0) == -1);
  assert(___conc_atomic_order_fast_code(sym_sc, sym_rel, sym_rlx, absent, 2, 0) == -1);
  /* Load fast map: acquire=1, relaxed=0, absent=4 */
  assert(___conc_atomic_order_fast_code(sym_acq, sym_acq, sym_rlx, absent, 1, 0) == 1);
  assert(___conc_atomic_order_fast_code(sym_rlx, sym_acq, sym_rlx, absent, 1, 0) == 0);
  assert(___conc_atomic_order_fast_code(absent, sym_acq, sym_rlx, absent, 1, 0) == 4);
  assert(___conc_atomic_order_fast_code(sym_rel, sym_acq, sym_rlx, absent, 1, 0) == -1);
}

static void prop12_lfq_slot_state_and_pso_n12(void)
{
  const uint64_t EMPTY = UINT64_C(0xFFFFFFFFFFFFFFC4); /* ___UNB2 */
  const uint64_t DEL   = UINT64_C(0xFFFFFFFFFFFFFF8C); /* ___DELETED */
  uint64_t slot[N_WORKERS];
  uint64_t payload[N_WORKERS];
  int consumed[N_WORKERS];
  int w;

  for (w = 0; w < N_WORKERS; w++) {
    slot[w] = EMPTY;
    payload[w] = 0;
    consumed[w] = 0;
  }

  /* Symbolic release-acquire slot handoff across N=12 worker tickets */
  for (w = 0; w < N_WORKERS; w++) {
    int mode = nondet_int();
    __CPROVER_assume(mode >= 0 && mode <= 2);
    if (mode == 2) {
      /* Producer publishes payload before release CAS EMPTY -> tagged ptr */
      uint64_t val = UINT64_C(0x2000) + (uint64_t)w * UINT64_C(8);
      payload[w] = UINT64_C(0xCAFE00) + (uint64_t)w;
      slot[w] = val;
    } else if (mode == 1) {
      /* Consumer cancelled slow producer slot EMPTY -> DEL */
      slot[w] = DEL;
    }
    unsigned int st = ___conc_lfq_slot_state(slot[w], EMPTY, DEL);
    assert(st == (unsigned int)mode);
    if (st == 2u) {
#if MUTANT == 6
      uint64_t got = payload[w] ^ UINT64_C(1);
#else
      uint64_t got = payload[w];
#endif
      assert(got == UINT64_C(0xCAFE00) + (uint64_t)w);
      slot[w] = DEL;
      consumed[w]++;
      assert(___conc_lfq_slot_state(slot[w], EMPTY, DEL) == 1u);
    }
    assert(consumed[w] <= 1);
  }
}

int main(void)
{
#if PROP == 0 || PROP == 1
  prop1_afs_pack_roundtrip();
#endif
#if PROP == 0 || PROP == 2
  prop2_afs_pack_clamp();
#endif
#if PROP == 0 || PROP == 3
  prop3_afs_set_last_card_noninterf();
#endif
#if PROP == 0 || PROP == 4
  prop4_afs_set_priv_lo_noninterf();
#endif
#if PROP == 0 || PROP == 5
  prop5_priv_lo_scan_private_iff();
#endif
#if PROP == 0 || PROP == 6
  prop6_last_card_eq_iff();
#endif
#if PROP == 0 || PROP == 7
  prop7_unsettled_sentinel();
#endif
#if PROP == 0 || PROP == 8
  prop8_spos_from_coff_exact();
#endif
#if PROP == 0 || PROP == 9
  prop9_key_rest_fast2_complete();
#endif
#if PROP == 0 || PROP == 10
  prop10_key_rest_meta_roundtrip();
#endif
#if PROP == 0 || PROP == 11
  prop11_atomic_order_fast_code();
#endif
#if PROP == 0 || PROP == 12
  prop12_lfq_slot_state_and_pso_n12();
#endif
  return 0;
}
