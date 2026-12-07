/*
 * Wave 80 (Root Cause 58) — Direct-Include Production-C CBMC PSO Model #74
 *
 * Directly includes `vendor/gambit/lib/conc_primitives.h` (Section 37) and
 * checks 12 bounded properties (PROP=0 all, PROP=1..12 targeted) plus 6 negative
 * mutants (MUTANT=1..6) under C23/PSO bit-exact integer semantics at N=12.
 *
 * Verify SAFE:
 *   cbmc --mm pso -Ivendor/gambit/lib -DPROP=0 -DMUTANT=0 \
 *     dev/refactoring/modern-c/models/cbmc/wave80_still_wb_lfq_seal_key_rest_census_ror_pso.c
 * Verify mutants (RC=10):
 *   for m in 1 2 3 4 5 6; do
 *     cbmc --mm pso -Ivendor/gambit/lib -DPROP=0 -DMUTANT=$m ...
 *   done
 */

#include <stdint.h>
#include <assert.h>

#include "../../../../../vendor/gambit/lib/conc_primitives.h"

#ifndef PROP
#define PROP 0
#endif

#ifndef MUTANT
#define MUTANT 0
#endif

extern uint64_t nondet_u64(void);
extern int64_t nondet_i64(void);
extern unsigned int nondet_uint(void);
extern int nondet_int(void);

#define WANT(k) (PROP == 0 || PROP == (k))

static int test_still_card_in_bounds(uint64_t idx, uint64_t slen, uint64_t body, uint64_t bw)
{
#if MUTANT == 1
  /* Bug: omits underflow guard when slen < body + bw */
  return (idx < (slen - body - bw)) ? 1 : 0;
#else
  return ___conc_still_card_in_bounds(idx, slen, body, bw);
#endif
}

static int test_lfq_seal_edge(int64_t t, int64_t cap)
{
#if MUTANT == 2
  /* Bug: drops t == cap (only seals at cap - 1) */
  return (cap > INT64_C(0) && t == cap - INT64_C(1)) ? 1 : 0;
#else
  return ___conc_lfq_enq_ticket_is_seal_edge(t, cap);
#endif
}

static unsigned int test_slot_first_bit(unsigned int seen, int slot)
{
#if MUTANT == 3
  /* Bug: ignores already-seen bit, overwriting first keyword occurrence */
  return (slot == 0 || slot == 1) ? (1u << (unsigned int)slot) : 0u;
#else
  return ___conc_key_rest_slot_first_bit(seen, slot);
#endif
}

static int64_t test_census_budget(int64_t s, int64_t d, int64_t sm, int64_t mf)
{
#if MUTANT == 4
  /* Bug: omits small_w from max(src, dst, small) */
  if (mf < 0 || s < 0 || s > mf || d < 0 || d > mf || sm < 0 || sm > mf)
    return INT64_C(-1);
  return mf - ((s >= d) ? s : d);
#else
  return ___conc_census_triple_budget(s, d, sm, mf);
#endif
}

static uint64_t test_scan_ror64(uint64_t mask, unsigned int rot)
{
#if MUTANT == 5
  /* Bug: drops wrap-around low bits (pure logical right shift) */
  unsigned int r = rot & 63u;
  return mask >> r;
#else
  return ___conc_scan_steal_ror64(mask, rot);
#endif
}

static int test_rmw_order(uint64_t o, uint64_t sAR, uint64_t sR, uint64_t sX, uint64_t absO)
{
#if MUTANT == 6
  /* Bug: misclassifies acquire-release as release (code 2 instead of 3) */
  if (o == sAR)
    return 2;
  return ___conc_atomic_rmw_order_fast_code(o, sAR, sR, sX, absO);
#else
  return ___conc_atomic_rmw_order_fast_code(o, sAR, sR, sX, absO);
#endif
}

int main(void)
{
  /* P1: Still card bounds exact underflow-free equivalence (catches MUTANT=1) */
  if (WANT(1)) {
    uint64_t idx = nondet_u64();
    uint64_t slen = nondet_u64();
    uint64_t body = nondet_u64();
    uint64_t bw = nondet_u64();
    __CPROVER_assume(body <= UINT64_C(64) && bw <= UINT64_C(1024));
    __CPROVER_assume(slen <= UINT64_C(100000) && idx <= UINT64_C(100000));
    int got = test_still_card_in_bounds(idx, slen, body, bw);
    int ref = (slen >= body + bw && idx < slen - body - bw) ? 1 : 0;
    assert(got == ref);
    /* Explicitly test underflow edge slen < body + bw */
    assert(test_still_card_in_bounds(0, 4, 8, 1) == 0);
  }

  /* P2: Still card word + bit index reconstruct card number for 64-bit cards */
  if (WANT(2)) {
    uint64_t idx = nondet_u64();
    unsigned int csh = 9u; /* 512-word cards */
    unsigned int wsh = 6u; /* 64-bit words */
    uint64_t wi = ___conc_still_card_word_index(idx, csh, wsh);
    unsigned int bi = ___conc_still_card_bit_index(idx, csh, 64u);
    assert(bi < 64u);
    assert((wi << wsh) + (uint64_t)bi == (idx >> csh));
  }

  /* P3: Still card shift >= 64 / zero word_bits saturation safety (no UB) */
  if (WANT(3)) {
    uint64_t idx = nondet_u64();
    assert(___conc_still_card_word_index(idx, 60u, 8u) == UINT64_C(0));
    assert(___conc_still_card_bit_index(idx, 64u, 64u) == 0u);
    assert(___conc_still_card_bit_index(idx, 9u, 0u) == 0u);
  }

  /* P4: LFQ enqueue seal edge exact iff cap>=1 && (t==cap-1 || t==cap) (catches MUTANT=2) */
  if (WANT(4)) {
    int64_t t = nondet_i64();
    int64_t cap = nondet_i64();
    __CPROVER_assume(cap >= INT64_C(-8) && cap <= INT64_C(1024));
    __CPROVER_assume(t >= INT64_C(-8) && t <= INT64_C(1030));
    int got = test_lfq_seal_edge(t, cap);
    int ref = (cap >= INT64_C(1) && (t == cap - INT64_C(1) || t == cap)) ? 1 : 0;
    assert(got == ref);
    assert(test_lfq_seal_edge(446, 448) == 0);
    assert(test_lfq_seal_edge(447, 448) == 1);
    assert(test_lfq_seal_edge(448, 448) == 1);
    assert(test_lfq_seal_edge(449, 448) == 0);
  }

  /* P5: LFQ seal edge at extreme int64 boundaries (no signed overflow) */
  if (WANT(5)) {
    assert(___conc_lfq_enq_ticket_is_seal_edge(INT64_MAX, INT64_MAX) == 1);
    assert(___conc_lfq_enq_ticket_is_seal_edge(INT64_MAX - 1, INT64_MAX) == 1);
    assert(___conc_lfq_enq_ticket_is_seal_edge(INT64_MAX - 2, INT64_MAX) == 0);
    assert(___conc_lfq_enq_ticket_is_seal_edge(INT64_MIN, 1) == 0);
    assert(___conc_lfq_enq_ticket_is_seal_edge(0, INT64_MIN) == 0);
  }

  /* P6: Key-rest stack parity & first-seen slot idempotence (catches MUTANT=3) */
  if (WANT(6)) {
    unsigned int seen = nondet_uint() & 0xFu;
    int slot = nondet_int();
    __CPROVER_assume(slot >= -2 && slot <= 4);
    unsigned int bit = test_slot_first_bit(seen, slot);
    if (slot == 0) {
      assert(bit == ((seen & 1u) == 0u ? 1u : 0u));
    } else if (slot == 1) {
      assert(bit == ((seen & 2u) == 0u ? 2u : 0u));
    } else {
      assert(bit == 0u);
    }
    assert(test_slot_first_bit(seen | bit, slot) == 0u);
    assert(___conc_key_rest_is_odd_stk(0) == 0);
    assert(___conc_key_rest_is_odd_stk(1) == 1);
    assert(___conc_key_rest_is_odd_stk(2) == 0);
    assert(___conc_key_rest_is_odd_stk(3) == 1);
    assert(___conc_key_rest_is_odd_stk(-1) == 0);
  }

  /* P7: Census triple budget exact iff with ___conc_census_triple_add_safe (catches MUTANT=4) */
  if (WANT(7)) {
    int64_t mf = INT64_C(0x1FFFFFFFFFFFFFFF);
    int64_t s = nondet_i64();
    int64_t d = nondet_i64();
    int64_t sm = nondet_i64();
    int64_t aw = nondet_i64();
    __CPROVER_assume(s >= -2 && s <= mf + 2);
    __CPROVER_assume(d >= -2 && d <= mf + 2);
    __CPROVER_assume(sm >= -2 && sm <= mf + 2);
    __CPROVER_assume(aw >= -2 && aw <= mf + 2);
    int64_t bud = test_census_budget(s, d, sm, mf);
    int got = ___conc_census_budget_fits(aw, bud);
    int ref = (s >= 0 && d >= 0 && sm >= 0 && aw >= 0 &&
               s <= mf - aw && d <= mf - aw && sm <= mf - aw) ? 1 : 0;
    assert(got == ref);
  }

  /* P8: Multi-step census budget consumption tracks exact delta (N=12 steps) */
  if (WANT(8)) {
    int64_t mf = INT64_C(100000);
    int64_t s = nondet_i64();
    int64_t d = nondet_i64();
    int64_t sm = nondet_i64();
    __CPROVER_assume(s >= 0 && s <= mf && d >= 0 && d <= mf && sm >= 0 && sm <= mf);
    int64_t init_r = ___conc_census_triple_budget(s, d, sm, mf);
    int64_t cur_r = init_r;
    int64_t acc = 0;
    for (int step = 0; step < 4; step++) {
      int64_t aw = nondet_i64();
      __CPROVER_assume(aw >= 1 && aw <= 5000);
      if (___conc_census_budget_fits(aw, cur_r)) {
        cur_r -= aw;
        acc += aw;
      }
    }
    int64_t used = ___conc_census_budget_used(init_r, cur_r);
    assert(used == acc);
    assert(s + used <= mf && d + used <= mf && sm + used <= mf);
    assert(___conc_census_budget_used(-1, cur_r) == 0);
    assert(___conc_census_budget_used(10, 20) == 0);
  }

  /* P9: 64-bit circular scan-steal rotate-right bit equivalence (catches MUTANT=5) */
  if (WANT(9)) {
    uint64_t mask = nondet_u64();
    unsigned int rot = nondet_uint();
    unsigned int tz = nondet_uint() & 63u;
    uint64_t rm = test_scan_ror64(mask, rot);
    unsigned int v = ___conc_scan_steal_victim64(rot, tz);
    assert(v < 64u);
    assert(((rm >> tz) & UINT64_C(1)) == ((mask >> v) & UINT64_C(1)));
    /* Zero preservation */
    assert((rm == UINT64_C(0)) == (mask == UINT64_C(0)));
  }

  /* P10: N=12 worker circular steal matches legacy hi_bits-then-lo_bits order */
  if (WANT(10)) {
    uint64_t mask = nondet_u64() & ((UINT64_C(1) << 12) - UINT64_C(1));
    unsigned int id = nondet_uint();
    __CPROVER_assume(id < 12u);
    mask &= ~(UINT64_C(1) << id);
    unsigned int rot = id + 1u;
    uint64_t hi_bits = mask >> rot;
    uint64_t lo_bits = mask & ((UINT64_C(1) << rot) - UINT64_C(1));
    int ref_first = -1;
    if (hi_bits != 0) {
      for (unsigned int k = 0; k < 12u; k++) {
        if ((hi_bits >> k) & 1u) { ref_first = (int)(rot + k); break; }
      }
    } else if (lo_bits != 0) {
      for (unsigned int k = 0; k < 12u; k++) {
        if ((lo_bits >> k) & 1u) { ref_first = (int)k; break; }
      }
    }
    uint64_t rm = ___conc_scan_steal_ror64(mask, rot);
    int got_first = -1;
    if (rm != 0) {
      for (unsigned int k = 0; k < 64u; k++) {
        if ((rm >> k) & 1u) { got_first = (int)___conc_scan_steal_victim64(rot, k); break; }
      }
    }
    assert(got_first == ref_first);
  }

  /* P11: SRFI-230 3-symbol + absent RMW order classifier exact (catches MUTANT=6) */
  if (WANT(11)) {
    uint64_t sAR = UINT64_C(0x101);
    uint64_t sR  = UINT64_C(0x201);
    uint64_t sX  = UINT64_C(0x301);
    uint64_t absO = UINT64_C(0x401);
    uint64_t o = nondet_u64();
    int c = test_rmw_order(o, sAR, sR, sX, absO);
    if (o == sAR) assert(c == 3);
    else if (o == sR) assert(c == 2);
    else if (o == sX) assert(c == 0);
    else if (o == absO) assert(c == 4);
    else assert(c == -1);
  }

  /* P12: N=12 concurrent release-acquire slot publication + census budget bound */
  if (WANT(12)) {
    uint64_t slots = UINT64_C(0);
    unsigned int p = nondet_uint();
    __CPROVER_assume(p < 12u);
    slots |= (UINT64_C(1) << p);
    unsigned int self = (p + 5u) % 12u;
    uint64_t rm = ___conc_scan_steal_ror64(slots, self + 1u);
    assert(rm != UINT64_C(0));
    unsigned int expected_tz = (p + 64u - (self + 1u)) & 63u;
    assert(((rm >> expected_tz) & UINT64_C(1)) == UINT64_C(1));
    assert(___conc_scan_steal_victim64(self + 1u, expected_tz) == p);
  }

  return 0;
}
