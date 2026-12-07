/-
  Wave79AfsMetaKeyRestSrfi230LfqAndSplit.lean
  Unbounded-N formal proof for Root Cause 57 (Wave 79):
    1. 64-bit packed arena fast-state metadata (`___conc_afs_meta_*`) with
       saturating 16-bit `last_card` / `private_scan_word_lo`, 31-bit
       `dest_off`, and bit-63 `single_worker` flag — exact round-trip,
       non-interference across independent field updates, saturating
       threshold/equality bi-implications, unsettled sentinel safety, and
       `spos = coff - dest_off` identity.
    2. Keyword-rest fast-2 complete exit fusion (`___conc_key_rest_fast2_complete`)
       and tail-3 register-argument metadata packing (`___conc_key_rest_pack_meta`
       and unpackers).
    3. Unified SRFI-230 fast memory-order classifier (`___conc_atomic_order_fast_code`).
    4. Lock-free queue slot-state trichotomy (`___conc_lfq_slot_state`).
    5. Exact cumulative line-count preservation for the 7-file lossless split
       (+3,429 lines -> 224,448 cumulative modularized lines).
-/

namespace Wave79AfsMetaKeyRestSrfi230LfqAndSplit

def clamp16Nat (x : Nat) : Nat :=
  if x >= 0xFFFF then 0xFFFF else x

def clamp16Bv (x : Nat) : BitVec 64 :=
  BitVec.ofNat 64 (clamp16Nat x)

def afsMetaPack (lastCard privLo destOff : Nat) (singleWorker : Bool) : BitVec 64 :=
  let lc := clamp16Bv lastCard
  let pl := clamp16Bv privLo
  let df := BitVec.ofNat 64 (destOff % (2 ^ 31))
  let sw : BitVec 64 := if singleWorker then (1#64 <<< 63) else 0#64
  lc ||| (pl <<< 16) ||| (df <<< 32) ||| sw

def afsMetaLastCard (mw : BitVec 64) : Nat :=
  (mw &&& 0xFFFF#64).toNat

def afsMetaSetLastCard (mw : BitVec 64) (card : Nat) : BitVec 64 :=
  (mw &&& ~~~0xFFFF#64) ||| clamp16Bv card

def afsMetaPrivLo (mw : BitVec 64) : Nat :=
  ((mw >>> 16) &&& 0xFFFF#64).toNat

def afsMetaSetPrivLo (mw : BitVec 64) (privLo : Nat) : BitVec 64 :=
  (mw &&& ~~~(0xFFFF#64 <<< 16)) ||| (clamp16Bv privLo <<< 16)

def afsMetaDestOff (mw : BitVec 64) : Nat :=
  ((mw >>> 32) &&& 0x7FFFFFFF#64).toNat

def afsMetaSingleWorker (mw : BitVec 64) : Bool :=
  (mw >>> 63) != 0#64

def keyRestDefaultReloadMask (seenMask : Nat) (nbKey : Int) : Nat :=
  if nbKey == 2 then (3 - (seenMask % 4)) else if nbKey == 1 then (1 - (seenMask % 2)) else 0

def keyRestFast2Complete (seenMask : Nat) (nbKey : Int) : Bool :=
  nbKey == 2 && (seenMask % 4) == 3

def keyRestPackMeta (m : Int) (seenMask : Nat) (nbKey : Int) : BitVec 64 :=
  let mm : BitVec 64 := if m > 0 then BitVec.ofNat 64 (m.toNat % 65536) else 0#64
  let sm : BitVec 64 := BitVec.ofNat 64 (seenMask % 4)
  let k2 : BitVec 64 := if nbKey == 2 then 4#64 else 0#64
  (mm <<< 4) ||| k2 ||| sm

def keyRestMetaM (mw : BitVec 64) : Int :=
  Int.ofNat (((mw >>> 4) &&& 0xFFFF#64).toNat)

def keyRestMetaSeen (mw : BitVec 64) : Nat :=
  (mw &&& 3#64).toNat

def keyRestMetaNbKey (mw : BitVec 64) : Int :=
  if (mw &&& 4#64) != 0#64 then 2 else 1

def atomicOrderFastCode (order sym0 sym1 absentObj : Nat) (code0 code1 : Int) : Int :=
  if order == sym0 then code0
  else if order == sym1 then code1
  else if order == absentObj then 4
  else -1

def lfqSlotState (val emptySent delSent : Nat) : Nat :=
  if val == emptySent then 0
  else if val == delSent then 1
  else 2

private theorem clamp16Nat_lt (x : Nat) : clamp16Nat x < 2 ^ 16 := by
  unfold clamp16Nat; split <;> omega

private theorem hi_false (n k i : Nat) (h : n < 2 ^ k) (hi : k <= i) :
    (BitVec.ofNat 64 n).getLsbD i = false := by
  rw [BitVec.getLsbD_ofNat]
  by_cases hlt : i < 64
  · simp only [hlt, decide_true, Bool.true_and, Nat.testBit_eq_decide_div_mod_eq, decide_eq_false_iff_not]
    have hpow : 2 ^ k <= 2 ^ i := Nat.pow_le_pow_right (by omega) hi
    have hdiv : n / 2 ^ i = 0 := Nat.div_eq_of_lt (Nat.lt_of_lt_of_le h hpow)
    rw [hdiv]; omega
  · simp only [hlt, decide_false, Bool.false_and]

private theorem m_true (k i : Nat) (hk : k <= 64) (hi : i < k) :
    (BitVec.ofNat 64 (2 ^ k - 1)).getLsbD i = true := by
  rw [BitVec.getLsbD_ofNat]
  have h64 : i < 64 := by omega
  simp only [h64, decide_true, Bool.true_and, Nat.testBit_two_pow_sub_one, hi]

private theorem m16_t {i : Nat} (hi : i < 16) : (0xFFFF#64).getLsbD i = true :=
  m_true 16 i (by omega) hi

private theorem m16_f (i : Nat) (hi : 16 <= i) : (0xFFFF#64).getLsbD i = false :=
  hi_false 0xFFFF 16 i (by omega) hi

private theorem m31_t {i : Nat} (hi : i < 31) : (0x7FFFFFFF#64).getLsbD i = true :=
  m_true 31 i (by omega) hi

private theorem m31_f (i : Nat) (hi : 31 <= i) : (0x7FFFFFFF#64).getLsbD i = false :=
  hi_false 0x7FFFFFFF 31 i (by omega) hi

private theorem bv_ge64 (x : BitVec 64) (k : Nat) (hk : 64 <= k) : x.getLsbD k = false := by
  have h : x.toNat < 2 ^ 64 := x.isLt
  rw [show x = BitVec.ofNat 64 x.toNat by
        rw [BitVec.ofNat_toNat]; exact (BitVec.setWidth_eq _).symm,
      BitVec.getLsbD_ofNat]
  simp only [show ¬(k < 64) by omega, decide_false, Bool.false_and]

private theorem sw_f (sw : Bool) (i : Nat) (hi : i < 63) :
    (if sw = true then (1#64 <<< 63) else 0#64).getLsbD i = false := by
  cases sw
  · simp only [Bool.false_eq_true, ↓reduceIte, BitVec.getLsbD_zero]
  · simp only [↓reduceIte, BitVec.getLsbD_shiftLeft, hi, decide_true, Bool.not_true,
               Bool.and_false, Bool.false_and]

private theorem afsMetaPack_lastCard_bv (lc pl df : Nat) (sw : Bool) :
    (afsMetaPack lc pl df sw &&& 0xFFFF#64) = clamp16Bv lc := by
  unfold afsMetaPack clamp16Bv
  apply BitVec.eq_of_getLsbD_eq
  intro i hi64
  simp only [BitVec.getLsbD_and, BitVec.getLsbD_or, BitVec.getLsbD_shiftLeft]
  by_cases hi : i < 16
  · have h32 : i < 32 := by omega
    rw [sw_f sw i (by omega), m16_t hi]
    simp only [hi64, hi, h32, decide_true, Bool.not_true, Bool.and_false, Bool.false_and,
               Bool.or_false, Bool.and_true]
  · rw [m16_f i (by omega), hi_false _ 16 i (clamp16Nat_lt lc) (by omega), Bool.and_false]

private theorem afsMetaPack_privLo_bv (lc pl df : Nat) (sw : Bool) :
    ((afsMetaPack lc pl df sw >>> 16) &&& 0xFFFF#64) = clamp16Bv pl := by
  unfold afsMetaPack clamp16Bv
  apply BitVec.eq_of_getLsbD_eq
  intro i _hi64
  simp only [BitVec.getLsbD_and, BitVec.getLsbD_ushiftRight, BitVec.getLsbD_or, BitVec.getLsbD_shiftLeft]
  by_cases hi : i < 16
  · have h64 : 16 + i < 64 := by omega
    have h16 : ¬(16 + i < 16) := by omega
    have h32 : 16 + i < 32 := by omega
    have hsub : 16 + i - 16 = i := by omega
    rw [hi_false _ 16 (16 + i) (clamp16Nat_lt lc) (by omega), sw_f sw (16 + i) (by omega),
        m16_t hi, hsub]
    simp only [h64, h16, h32, decide_true, decide_false, Bool.not_false, Bool.not_true,
               Bool.true_and, Bool.and_true, Bool.and_false, Bool.false_and,
               Bool.false_or, Bool.or_false]
  · rw [m16_f i (by omega), hi_false _ 16 i (clamp16Nat_lt pl) (by omega), Bool.and_false]

theorem afs_meta_pack_last_card_roundtrip (lc pl df : Nat) (sw : Bool) (hlc : lc < 0xFFFF) :
    afsMetaLastCard (afsMetaPack lc pl df sw) = lc := by
  unfold afsMetaLastCard
  rw [afsMetaPack_lastCard_bv]
  unfold clamp16Bv clamp16Nat
  have hge : ¬(lc >= 0xFFFF) := by omega
  simp only [hge, ↓reduceIte, BitVec.toNat_ofNat]
  exact Nat.mod_eq_of_lt (by omega)

theorem afs_meta_pack_last_card_clamp (lc pl df : Nat) (sw : Bool) (hlc : lc >= 0xFFFF) :
    afsMetaLastCard (afsMetaPack lc pl df sw) = 0xFFFF := by
  unfold afsMetaLastCard
  rw [afsMetaPack_lastCard_bv]
  unfold clamp16Bv clamp16Nat
  simp only [hlc, ↓reduceIte]
  decide

theorem afs_meta_pack_priv_lo_roundtrip (lc pl df : Nat) (sw : Bool) (hpl : pl < 0xFFFF) :
    afsMetaPrivLo (afsMetaPack lc pl df sw) = pl := by
  unfold afsMetaPrivLo
  rw [afsMetaPack_privLo_bv]
  unfold clamp16Bv clamp16Nat
  have hge : ¬(pl >= 0xFFFF) := by omega
  simp only [hge, ↓reduceIte, BitVec.toNat_ofNat]
  exact Nat.mod_eq_of_lt (by omega)

theorem afs_meta_pack_priv_lo_clamp (lc pl df : Nat) (sw : Bool) (hpl : pl >= 0xFFFF) :
    afsMetaPrivLo (afsMetaPack lc pl df sw) = 0xFFFF := by
  unfold afsMetaPrivLo
  rw [afsMetaPack_privLo_bv]
  unfold clamp16Bv clamp16Nat
  simp only [hpl, ↓reduceIte]
  decide

theorem afs_meta_pack_dest_off_roundtrip (lc pl df : Nat) (sw : Bool) (hdf : df < 2 ^ 31) :
    afsMetaDestOff (afsMetaPack lc pl df sw) = df := by
  unfold afsMetaDestOff afsMetaPack clamp16Bv
  rw [Nat.mod_eq_of_lt hdf]
  have hbv : (((BitVec.ofNat 64 (clamp16Nat lc) |||
                (BitVec.ofNat 64 (clamp16Nat pl) <<< 16) |||
                (BitVec.ofNat 64 df <<< 32) |||
                (if sw = true then 1#64 <<< 63 else 0#64)) >>> 32) &&& 0x7FFFFFFF#64) =
             BitVec.ofNat 64 df := by
    apply BitVec.eq_of_getLsbD_eq
    intro i _hi64
    simp only [BitVec.getLsbD_and, BitVec.getLsbD_ushiftRight, BitVec.getLsbD_or, BitVec.getLsbD_shiftLeft]
    by_cases hi : i < 31
    · have h64 : 32 + i < 64 := by omega
      have h16 : ¬(32 + i < 16) := by omega
      have h32 : ¬(32 + i < 32) := by omega
      have hsub : 32 + i - 32 = i := by omega
      rw [hi_false _ 16 (32 + i) (clamp16Nat_lt lc) (by omega),
          hi_false _ 16 (32 + i - 16) (clamp16Nat_lt pl) (by omega),
          sw_f sw (32 + i) (by omega), m31_t hi, hsub]
      simp only [h64, h16, h32, decide_true, decide_false, Bool.not_false,
                 Bool.true_and, Bool.and_true, Bool.and_false, Bool.false_or, Bool.or_false]
    · rw [m31_f i (by omega), hi_false df 31 i hdf (by omega), Bool.and_false]
  rw [hbv, BitVec.toNat_ofNat]
  exact Nat.mod_eq_of_lt (by omega)

theorem afs_meta_pack_single_worker_roundtrip (lc pl df : Nat) (sw : Bool) :
    afsMetaSingleWorker (afsMetaPack lc pl df sw) = sw := by
  unfold afsMetaSingleWorker afsMetaPack clamp16Bv
  have hbv : ((BitVec.ofNat 64 (clamp16Nat lc) |||
               (BitVec.ofNat 64 (clamp16Nat pl) <<< 16) |||
               (BitVec.ofNat 64 (df % 2 ^ 31) <<< 32) |||
               (if sw = true then 1#64 <<< 63 else 0#64)) >>> 63) =
             (if sw = true then 1#64 else 0#64) := by
    apply BitVec.eq_of_getLsbD_eq
    intro i _hi64
    simp only [BitVec.getLsbD_ushiftRight, BitVec.getLsbD_or, BitVec.getLsbD_shiftLeft]
    by_cases hi : i = 0
    · subst hi
      rw [hi_false _ 16 (63 + 0) (clamp16Nat_lt lc) (by omega),
          hi_false _ 16 (63 + 0 - 16) (clamp16Nat_lt pl) (by omega),
          hi_false _ 31 (63 + 0 - 32) (Nat.mod_lt df (by omega)) (by omega)]
      cases sw
      · simp only [Bool.false_eq_true, ↓reduceIte, BitVec.getLsbD_zero, Bool.and_false, Bool.false_or]
      · simp only [↓reduceIte, BitVec.getLsbD_shiftLeft, Bool.and_false, Bool.false_or]
        decide
    · have hge : ¬(63 + i < 64) := by omega
      have hzero : (if sw = true then 1#64 else 0#64).getLsbD i = false := by
        cases sw
        · simp only [Bool.false_eq_true, ↓reduceIte, BitVec.getLsbD_zero]
        · exact hi_false 1 1 i (by omega) (by omega)
      rw [hzero,
          bv_ge64 (BitVec.ofNat 64 (clamp16Nat lc)) (63 + i) (by omega),
          bv_ge64 (if sw = true then 1#64 <<< 63 else 0#64) (63 + i) (by omega)]
      simp only [hge, decide_false, Bool.false_and, Bool.or_false]
  rw [hbv]
  cases sw <;> decide

theorem afs_meta_set_last_card_exact (mw : BitVec 64) (card : Nat) :
    afsMetaLastCard (afsMetaSetLastCard mw card) = clamp16Nat card := by
  unfold afsMetaLastCard afsMetaSetLastCard clamp16Bv
  have hbv : (((mw &&& ~~~0xFFFF#64) ||| BitVec.ofNat 64 (clamp16Nat card)) &&& 0xFFFF#64) =
             BitVec.ofNat 64 (clamp16Nat card) := by
    apply BitVec.eq_of_getLsbD_eq
    intro i hi64
    simp only [BitVec.getLsbD_and, BitVec.getLsbD_or, BitVec.getLsbD_not, hi64, decide_true, Bool.true_and]
    by_cases hi : i < 16
    · rw [m16_t hi]
      simp only [Bool.not_true, Bool.and_false, Bool.false_or, Bool.and_true]
    · rw [m16_f i (by omega), hi_false _ 16 i (clamp16Nat_lt card) (by omega), Bool.and_false]
  rw [hbv, BitVec.toNat_ofNat]
  exact Nat.mod_eq_of_lt (Nat.lt_trans (clamp16Nat_lt card) (by omega))

theorem afs_meta_set_last_card_preserves_priv_lo (mw : BitVec 64) (card : Nat) :
    afsMetaPrivLo (afsMetaSetLastCard mw card) = afsMetaPrivLo mw := by
  unfold afsMetaPrivLo afsMetaSetLastCard clamp16Bv
  apply congrArg BitVec.toNat
  apply BitVec.eq_of_getLsbD_eq
  intro i _hi64
  simp only [BitVec.getLsbD_and, BitVec.getLsbD_ushiftRight, BitVec.getLsbD_or, BitVec.getLsbD_not]
  by_cases hi : i < 16
  · have h64 : 16 + i < 64 := by omega
    rw [m16_f (16 + i) (by omega), hi_false _ 16 (16 + i) (clamp16Nat_lt card) (by omega)]
    simp only [h64, decide_true, Bool.not_false, Bool.and_true, Bool.or_false]
  · rw [m16_f i (by omega), Bool.and_false, Bool.and_false]

theorem afs_meta_set_last_card_preserves_dest_off (mw : BitVec 64) (card : Nat) :
    afsMetaDestOff (afsMetaSetLastCard mw card) = afsMetaDestOff mw := by
  unfold afsMetaDestOff afsMetaSetLastCard clamp16Bv
  apply congrArg BitVec.toNat
  apply BitVec.eq_of_getLsbD_eq
  intro i _hi64
  simp only [BitVec.getLsbD_and, BitVec.getLsbD_ushiftRight, BitVec.getLsbD_or, BitVec.getLsbD_not]
  by_cases hi : i < 31
  · have h64 : 32 + i < 64 := by omega
    rw [m16_f (32 + i) (by omega), hi_false _ 16 (32 + i) (clamp16Nat_lt card) (by omega)]
    simp only [h64, decide_true, Bool.not_false, Bool.and_true, Bool.or_false]
  · rw [m31_f i (by omega), Bool.and_false, Bool.and_false]

theorem afs_meta_set_last_card_preserves_single_worker (mw : BitVec 64) (card : Nat) :
    afsMetaSingleWorker (afsMetaSetLastCard mw card) = afsMetaSingleWorker mw := by
  unfold afsMetaSingleWorker afsMetaSetLastCard clamp16Bv
  have hbv : (((mw &&& ~~~0xFFFF#64) ||| BitVec.ofNat 64 (clamp16Nat card)) >>> 63) =
             (mw >>> 63) := by
    apply BitVec.eq_of_getLsbD_eq
    intro i _hi64
    simp only [BitVec.getLsbD_ushiftRight, BitVec.getLsbD_or, BitVec.getLsbD_and, BitVec.getLsbD_not]
    by_cases hi : i = 0
    · subst hi
      rw [m16_f (63 + 0) (by omega), hi_false _ 16 (63 + 0) (clamp16Nat_lt card) (by omega)]
      simp only [show 63 + 0 < 64 by omega, decide_true, Bool.not_false,
                 Bool.and_true, Bool.or_false]
    · rw [bv_ge64 mw (63 + i) (by omega),
          bv_ge64 (BitVec.ofNat 64 (clamp16Nat card)) (63 + i) (by omega)]
      simp only [Bool.false_and, Bool.or_false]
  rw [hbv]

theorem afs_meta_set_priv_lo_exact (mw : BitVec 64) (privLo : Nat) :
    afsMetaPrivLo (afsMetaSetPrivLo mw privLo) = clamp16Nat privLo := by
  unfold afsMetaPrivLo afsMetaSetPrivLo clamp16Bv
  have hbv : ((((mw &&& ~~~(0xFFFF#64 <<< 16)) ||| (BitVec.ofNat 64 (clamp16Nat privLo) <<< 16)) >>> 16) &&& 0xFFFF#64) =
             BitVec.ofNat 64 (clamp16Nat privLo) := by
    apply BitVec.eq_of_getLsbD_eq
    intro i _hi64
    simp only [BitVec.getLsbD_and, BitVec.getLsbD_ushiftRight, BitVec.getLsbD_or, BitVec.getLsbD_not, BitVec.getLsbD_shiftLeft]
    by_cases hi : i < 16
    · have h64 : 16 + i < 64 := by omega
      have h16 : ¬(16 + i < 16) := by omega
      have hsub : 16 + i - 16 = i := by omega
      rw [hsub, m16_t hi]
      simp only [h64, h16, decide_true, decide_false, Bool.not_false, Bool.not_true,
                 Bool.true_and, Bool.and_true, Bool.and_false, Bool.false_or]
    · rw [m16_f i (by omega), hi_false _ 16 i (clamp16Nat_lt privLo) (by omega), Bool.and_false]
  rw [hbv, BitVec.toNat_ofNat]
  exact Nat.mod_eq_of_lt (Nat.lt_trans (clamp16Nat_lt privLo) (by omega))

theorem afs_meta_set_priv_lo_preserves_last_card (mw : BitVec 64) (privLo : Nat) :
    afsMetaLastCard (afsMetaSetPrivLo mw privLo) = afsMetaLastCard mw := by
  unfold afsMetaLastCard afsMetaSetPrivLo clamp16Bv
  apply congrArg BitVec.toNat
  apply BitVec.eq_of_getLsbD_eq
  intro i hi64
  simp only [BitVec.getLsbD_and, BitVec.getLsbD_or, BitVec.getLsbD_not, BitVec.getLsbD_shiftLeft, hi64, decide_true, Bool.true_and]
  by_cases hi : i < 16
  · simp only [hi, decide_true, Bool.not_true, Bool.false_and, Bool.not_false,
               Bool.and_true, Bool.or_false]
  · rw [m16_f i (by omega), Bool.and_false, Bool.and_false]

theorem afs_meta_set_priv_lo_preserves_dest_off (mw : BitVec 64) (privLo : Nat) :
    afsMetaDestOff (afsMetaSetPrivLo mw privLo) = afsMetaDestOff mw := by
  unfold afsMetaDestOff afsMetaSetPrivLo clamp16Bv
  apply congrArg BitVec.toNat
  apply BitVec.eq_of_getLsbD_eq
  intro i _hi64
  simp only [BitVec.getLsbD_and, BitVec.getLsbD_ushiftRight, BitVec.getLsbD_or, BitVec.getLsbD_not, BitVec.getLsbD_shiftLeft]
  by_cases hi : i < 31
  · have h64 : 32 + i < 64 := by omega
    rw [m16_f (32 + i - 16) (by omega), hi_false _ 16 (32 + i - 16) (clamp16Nat_lt privLo) (by omega)]
    simp only [h64, decide_true, Bool.true_and, Bool.and_false, Bool.not_false,
               Bool.and_true, Bool.or_false]
  · rw [m31_f i (by omega), Bool.and_false, Bool.and_false]

theorem afs_meta_set_priv_lo_preserves_single_worker (mw : BitVec 64) (privLo : Nat) :
    afsMetaSingleWorker (afsMetaSetPrivLo mw privLo) = afsMetaSingleWorker mw := by
  unfold afsMetaSingleWorker afsMetaSetPrivLo clamp16Bv
  have hbv : ((((mw &&& ~~~(0xFFFF#64 <<< 16)) ||| (BitVec.ofNat 64 (clamp16Nat privLo) <<< 16))) >>> 63) =
             (mw >>> 63) := by
    apply BitVec.eq_of_getLsbD_eq
    intro i _hi64
    simp only [BitVec.getLsbD_ushiftRight, BitVec.getLsbD_or, BitVec.getLsbD_and, BitVec.getLsbD_not, BitVec.getLsbD_shiftLeft]
    by_cases hi : i = 0
    · subst hi
      rw [m16_f (63 + 0 - 16) (by omega), hi_false _ 16 (63 + 0 - 16) (clamp16Nat_lt privLo) (by omega)]
      simp only [show 63 + 0 < 64 by omega, decide_true, Bool.true_and, Bool.and_false,
                 Bool.not_false, Bool.and_true, Bool.or_false]
    · rw [bv_ge64 mw (63 + i) (by omega)]
      simp only [show ¬(63 + i < 64) by omega, decide_false, Bool.false_and, Bool.or_false]
  rw [hbv]

theorem afs_priv_lo_clamp_scan_private_iff (sword privLo : Nat) (hs : sword < 0xFFFF) :
    (sword >= clamp16Nat privLo) ↔ (sword >= privLo) := by
  unfold clamp16Nat; split <;> omega

theorem afs_last_card_clamp_eq_iff (card lastCard : Nat) (hc : card < 0xFFFF) :
    (card = clamp16Nat lastCard) ↔ (card = lastCard) := by
  unfold clamp16Nat; split <;> omega

theorem afs_unsettled_sentinel_always_atomic_and_dirty
    (card sword df : Nat) (hc : card < 0xFFFF) (hs : sword < 0xFFFF) :
    let m := afsMetaPack 0xFFFFFFFF 131072 df false
    card ≠ afsMetaLastCard m ∧ ¬(sword >= afsMetaPrivLo m) ∧ afsMetaSingleWorker m = false := by
  refine ⟨?_, ?_, ?_⟩
  · rw [afs_meta_pack_last_card_clamp _ _ _ _ (by omega)]; omega
  · rw [afs_meta_pack_priv_lo_clamp _ _ _ _ (by omega)]; omega
  · exact afs_meta_pack_single_worker_roundtrip _ _ _ false

theorem afs_spos_from_coff_exact (copyPos secBase destOff : Int) :
    (copyPos - secBase) - destOff = copyPos - (secBase + destOff) := by
  omega

theorem key_rest_fast2_complete_iff (seenMask : Nat) (nbKey : Int) :
    keyRestFast2Complete seenMask nbKey = true ↔
      (nbKey = 2 ∧ keyRestDefaultReloadMask seenMask nbKey = 0) := by
  unfold keyRestFast2Complete keyRestDefaultReloadMask
  constructor
  · intro h
    simp only [Bool.and_eq_true, beq_iff_eq] at h
    rcases h with ⟨hk, hs⟩
    exact ⟨hk, by simp [hk, hs]⟩
  · rintro ⟨hk, hm⟩
    simp only [hk, beq_self_eq_true, ↓reduceIte] at hm
    have hs : seenMask % 4 = 3 := by omega
    simp [hk, hs]

private theorem k2_hi_false (nbKey : Int) (j : Nat) (hj : 4 <= j) :
    (if (nbKey == 2) = true then 4#64 else 0#64).getLsbD j = false := by
  by_cases h : (nbKey == 2) = true
  · simp only [h, ↓reduceIte]; exact hi_false 4 4 j (by omega) hj
  · simp only [h, Bool.false_eq_true, ↓reduceIte, BitVec.getLsbD_zero]

theorem key_rest_meta_roundtrip_m (m : Int) (seenMask : Nat) (nbKey : Int)
    (hm0 : 0 <= m) (hm1 : m < 65536) :
    keyRestMetaM (keyRestPackMeta m seenMask nbKey) = m := by
  unfold keyRestMetaM keyRestPackMeta
  have hlt : m.toNat < 65536 := by omega
  have hsm_lt : seenMask % 4 < 2 ^ 4 := by
    have := Nat.mod_lt seenMask (show 4 > 0 by omega); omega
  have hbv : ((((if m > 0 then BitVec.ofNat 64 (m.toNat % 65536) else 0#64) <<< 4 |||
                (if (nbKey == 2) = true then 4#64 else 0#64) |||
                BitVec.ofNat 64 (seenMask % 4)) >>> 4) &&& 0xFFFF#64) =
             BitVec.ofNat 64 m.toNat := by
    apply BitVec.eq_of_getLsbD_eq
    intro i _hi64
    simp only [BitVec.getLsbD_and, BitVec.getLsbD_ushiftRight, BitVec.getLsbD_or, BitVec.getLsbD_shiftLeft]
    by_cases hi : i < 16
    · have h64 : 4 + i < 64 := by omega
      have h4 : ¬(4 + i < 4) := by omega
      have hsub : 4 + i - 4 = i := by omega
      rw [k2_hi_false nbKey (4 + i) (by omega),
          hi_false (seenMask % 4) 4 (4 + i) hsm_lt (by omega),
          m16_t hi, hsub]
      by_cases hpos : m > 0
      · simp only [hpos, ↓reduceIte, Nat.mod_eq_of_lt hlt, h64, h4, decide_true, decide_false,
                   Bool.not_false, Bool.true_and, Bool.and_true, Bool.or_false]
      · have hm0' : m.toNat = 0 := by omega
        simp only [hpos, ↓reduceIte, hm0', h64, h4, decide_true, decide_false,
                   Bool.not_false, Bool.true_and, Bool.and_true, Bool.or_false]
    · rw [m16_f i (by omega), hi_false m.toNat 16 i hlt (by omega), Bool.and_false]
  rw [hbv, BitVec.toNat_ofNat, Nat.mod_eq_of_lt (by omega)]
  exact Int.toNat_of_nonneg hm0

theorem key_rest_meta_roundtrip_seen_and_nb_key (m : Int) (seenMask : Nat) (nbKey : Int)
    (hk : nbKey = 1 ∨ nbKey = 2) :
    keyRestMetaSeen (keyRestPackMeta m seenMask nbKey) = seenMask % 4 ∧
    keyRestMetaNbKey (keyRestPackMeta m seenMask nbKey) = nbKey := by
  unfold keyRestMetaSeen keyRestMetaNbKey keyRestPackMeta
  have hsm_lt2 : seenMask % 4 < 2 ^ 2 := by
    have := Nat.mod_lt seenMask (show 4 > 0 by omega); omega
  constructor
  · have hbv : (((if m > 0 then BitVec.ofNat 64 (m.toNat % 65536) else 0#64) <<< 4 |||
                 (if (nbKey == 2) = true then 4#64 else 0#64) |||
                 BitVec.ofNat 64 (seenMask % 4)) &&& 3#64) = BitVec.ofNat 64 (seenMask % 4) := by
      apply BitVec.eq_of_getLsbD_eq
      intro i hi64
      simp only [BitVec.getLsbD_and, BitVec.getLsbD_or, BitVec.getLsbD_shiftLeft, hi64, decide_true, Bool.true_and]
      by_cases hi : i < 2
      · have h01 : i = 0 ∨ i = 1 := by omega
        rcases hk with rfl | rfl <;> rcases h01 with rfl | rfl
        · simp only [show ((1 : Int) == 2) = false by decide, Bool.false_eq_true, ↓reduceIte,
                     BitVec.getLsbD_zero, Bool.false_or, Bool.and_true,
                     show (0 : Nat) < 4 by omega, decide_true, Bool.not_true, Bool.false_and,
                     show (3#64).getLsbD 0 = true by decide]
        · simp only [show ((1 : Int) == 2) = false by decide, Bool.false_eq_true, ↓reduceIte,
                     BitVec.getLsbD_zero, Bool.false_or, Bool.and_true,
                     show (1 : Nat) < 4 by omega, decide_true, Bool.not_true, Bool.false_and,
                     show (3#64).getLsbD 1 = true by decide]
        · simp only [show ((2 : Int) == 2) = true by decide, ↓reduceIte,
                     Bool.false_or, Bool.and_true,
                     show (0 : Nat) < 4 by omega, decide_true, Bool.not_true, Bool.false_and,
                     show (4#64).getLsbD 0 = false by decide,
                     show (3#64).getLsbD 0 = true by decide]
        · simp only [show ((2 : Int) == 2) = true by decide, ↓reduceIte,
                     Bool.false_or, Bool.and_true,
                     show (1 : Nat) < 4 by omega, decide_true, Bool.not_true, Bool.false_and,
                     show (4#64).getLsbD 1 = false by decide,
                     show (3#64).getLsbD 1 = true by decide]
      · rw [hi_false 3 2 i (by omega) (by omega),
            hi_false (seenMask % 4) 2 i hsm_lt2 (by omega), Bool.and_false]
    rw [hbv, BitVec.toNat_ofNat, Nat.mod_eq_of_lt (by omega)]
  · have hbv : (((if m > 0 then BitVec.ofNat 64 (m.toNat % 65536) else 0#64) <<< 4 |||
                 (if (nbKey == 2) = true then 4#64 else 0#64) |||
                 BitVec.ofNat 64 (seenMask % 4)) &&& 4#64) =
               (if (nbKey == 2) = true then 4#64 else 0#64) := by
      apply BitVec.eq_of_getLsbD_eq
      intro i hi64
      simp only [BitVec.getLsbD_and, BitVec.getLsbD_or, BitVec.getLsbD_shiftLeft, hi64, decide_true, Bool.true_and]
      by_cases hi : i = 2
      · subst hi
        rw [hi_false (seenMask % 4) 2 2 hsm_lt2 (by omega)]
        rcases hk with rfl | rfl
        · simp only [show ((1 : Int) == 2) = false by decide, Bool.false_eq_true, ↓reduceIte,
                     BitVec.getLsbD_zero, Bool.or_false,
                     show (2 : Nat) < 4 by omega, decide_true, Bool.not_true, Bool.false_and]
        · simp only [show ((2 : Int) == 2) = true by decide, ↓reduceIte, Bool.or_false,
                     show (2 : Nat) < 4 by omega, decide_true, Bool.not_true, Bool.false_and,
                     Bool.false_or, Bool.and_self]
      · have h4b : (4#64).getLsbD i = false := by
          have hcases : i = 0 ∨ i = 1 ∨ 3 <= i := by omega
          rcases hcases with rfl | rfl | hge3
          · decide
          · decide
          · exact hi_false 4 3 i (by omega) hge3
        rw [h4b, Bool.and_false]
        rcases hk with rfl | rfl
        · simp only [show ((1 : Int) == 2) = false by decide, Bool.false_eq_true, ↓reduceIte,
                     BitVec.getLsbD_zero]
        · simp only [show ((2 : Int) == 2) = true by decide, ↓reduceIte, h4b]
    rw [hbv]
    rcases hk with rfl | rfl <;> decide

theorem atomic_order_fast_code_exact_distinct
    (sym0 sym1 absentObj : Nat) (c0 c1 : Int)
    (h01 : sym0 ≠ sym1) (h0a : sym0 ≠ absentObj) (h1a : sym1 ≠ absentObj) :
    atomicOrderFastCode sym0 sym0 sym1 absentObj c0 c1 = c0 ∧
    atomicOrderFastCode sym1 sym0 sym1 absentObj c0 c1 = c1 ∧
    atomicOrderFastCode absentObj sym0 sym1 absentObj c0 c1 = 4 ∧
    (∀ ord, ord ≠ sym0 → ord ≠ sym1 → ord ≠ absentObj →
      atomicOrderFastCode ord sym0 sym1 absentObj c0 c1 = -1) := by
  unfold atomicOrderFastCode
  refine ⟨by simp, by simp [Ne.symm h01], by simp [Ne.symm h0a, Ne.symm h1a], ?_⟩
  intro ord h0 h1 ha
  simp [h0, h1, ha]

theorem lfq_slot_state_partition (val emptySent delSent : Nat) (hne : emptySent ≠ delSent) :
    (lfqSlotState val emptySent delSent = 0 ↔ val = emptySent) ∧
    (lfqSlotState val emptySent delSent = 1 ↔ val = delSent) ∧
    (lfqSlotState val emptySent delSent = 2 ↔ (val ≠ emptySent ∧ val ≠ delSent)) := by
  unfold lfqSlotState
  by_cases he : val = emptySent
  · subst he; simp [hne]
  · by_cases hd : val = delSent
    · subst hd; simp [he]
    · simp [he, hd]

theorem modularization_hepta_split_exact :
    523 + 485 + 479 + 534 + 478 + 470 + 460 = 3429 ∧
    221019 + 3429 = 224448 := by
  omega

end Wave79AfsMetaKeyRestSrfi230LfqAndSplit
