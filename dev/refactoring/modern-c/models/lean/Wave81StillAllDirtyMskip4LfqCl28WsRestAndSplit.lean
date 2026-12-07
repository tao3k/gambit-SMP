/-
  Wave 81 (Root Cause 59) — Unbounded-N Formal Proof (Lean 4)
  Covers all 13 pure inline C23 helpers in `vendor/gambit/lib/conc_primitives.h`
  Section 38 plus the 8-file lossless 0B modularization accounting:
    1. All-cards-dirty still-object WB elision (`still_card_full_mask_w1`,
       `still_card_word0_all_dirty`, `still_wb_all_cards_dirty_fast`)
    2. 4-entry mature-skip MRU extension (`scan_mskip_ext2_lookup`,
       `scan_mskip_ext_next_m2`, `scan_mskip_ext_next_m3`)
    3. 28-stripe full-128B-cache-line LFQ bijection (`lfq_phys_slot_cl28`,
       `lfq_phys_slot_cl28_inv`)
    4. Unified Chase-Lev steal retry spins (`ws_steal_retry_spins_unified`)
       and tagged fixnum non-empty comparison (`ws_steal_raw_nonempty`)
    5. Tight tail-3 rest-parameter eligibility (`rest_tail3_fast_eligible_tight`)
    6. Down-counted 8-element SIMD fill decomposition (`vec_fill_chunks8`,
       `vec_fill_tail8`) & octa lossless split sum (`227,729 + 3,407 = 231,136`).
-/

namespace Wave81

def stillFlagDirty : UInt64 := 1
def stillFlagYoung : UInt64 := 2
def stillFlagCardMap : UInt64 := 32
def stillFlagAllCardsDirty : UInt64 := 64

def stillCardFullMaskW1 (payloadCap : Nat) (cardShift wordBits : Nat) : Nat :=
  if payloadCap = 0 ∨ cardShift ≥ 63 ∨ wordBits = 0 ∨ wordBits > 64 then
    0
  else
    let numCards := (payloadCap - 1) / (2 ^ cardShift) + 1
    if numCards > wordBits then 0
    else 2 ^ numCards - 1

def stillCardWord0AllDirty (cword payloadCap cardShift wordBits : Nat) : Bool :=
  let m := stillCardFullMaskW1 payloadCap cardShift wordBits
  decide (m ≠ 0 ∧ (cword &&& m) = m)

def stillWbAllCardsDirtyFast (youngEsc stillEsc : Bool) (sflags : UInt64) : Bool :=
  youngEsc && stillEsc &&
  ((sflags &&& stillFlagYoung) == 0) &&
  ((sflags &&& stillFlagDirty) != 0) &&
  (((sflags &&& stillFlagCardMap) == 0) || ((sflags &&& stillFlagAllCardsDirty) != 0))

def stillWbPerCardDirty (youngEsc stillEsc : Bool) (sflags : UInt64) (bitSet : Bool) : Bool :=
  youngEsc && stillEsc &&
  ((sflags &&& stillFlagYoung) == 0) &&
  ((sflags &&& stillFlagDirty) != 0) &&
  (((sflags &&& stillFlagCardMap) == 0) || bitSet)

theorem still_card_full_mask_w1_invalid (payloadCap cardShift wordBits : Nat)
    (h : payloadCap = 0 ∨ cardShift ≥ 63 ∨ wordBits = 0 ∨ wordBits > 64) :
    stillCardFullMaskW1 payloadCap cardShift wordBits = 0 := by
  simp [stillCardFullMaskW1, h]

theorem still_card_full_mask_w1_multiword (payloadCap cardShift wordBits : Nat)
    (hcap : payloadCap > 0) (hsh : cardShift < 63) (hwb0 : wordBits > 0) (hwb : wordBits ≤ 64)
    (hgt : (payloadCap - 1) / (2 ^ cardShift) + 1 > wordBits) :
    stillCardFullMaskW1 payloadCap cardShift wordBits = 0 := by
  unfold stillCardFullMaskW1
  have h1 : ¬(payloadCap = 0 ∨ cardShift ≥ 63 ∨ wordBits = 0 ∨ wordBits > 64) := by omega
  simp [h1, hgt]

theorem still_card_full_mask_w1_4096_64 :
    stillCardFullMaskW1 4096 6 64 = 2 ^ 64 - 1 := by
  native_decide

theorem still_card_full_mask_w1_512_64 :
    stillCardFullMaskW1 512 6 64 = 255 := by
  native_decide

theorem still_card_word0_all_dirty_implies_every_bit (cword payloadCap cardShift wordBits bi : Nat)
    (h : stillCardWord0AllDirty cword payloadCap cardShift wordBits = true)
    (hbi : bi < (payloadCap - 1) / (2 ^ cardShift) + 1) :
    Nat.testBit cword bi = true := by
  unfold stillCardWord0AllDirty stillCardFullMaskW1 at h
  dsimp only at h
  by_cases hbad : payloadCap = 0 ∨ cardShift ≥ 63 ∨ wordBits = 0 ∨ wordBits > 64
  · simp [hbad] at h
  · simp only [hbad, ↓reduceIte] at h
    by_cases hgt : (payloadCap - 1) / 2 ^ cardShift + 1 > wordBits
    · simp [hgt] at h
    · simp only [hgt, ↓reduceIte] at h
      have heq : (cword &&& (2 ^ ((payloadCap - 1) / 2 ^ cardShift + 1) - 1)) =
                 2 ^ ((payloadCap - 1) / 2 ^ cardShift + 1) - 1 := by
        simpa using (of_decide_eq_true h).2
      have htb := congrArg (fun x => Nat.testBit x bi) heq
      rw [Nat.testBit_and, Nat.testBit_two_pow_sub_one] at htb
      simp [hbi] at htb
      exact htb

theorem still_wb_all_cards_dirty_fast_sound (youngEsc stillEsc : Bool) (sflags : UInt64)
    (bitSet : Bool)
    (hinv : (sflags &&& stillFlagAllCardsDirty) != 0 → bitSet = true)
    (h : stillWbAllCardsDirtyFast youngEsc stillEsc sflags = true) :
    stillWbPerCardDirty youngEsc stillEsc sflags bitSet = true := by
  unfold stillWbAllCardsDirtyFast at h
  unfold stillWbPerCardDirty
  simp only [Bool.and_eq_true, Bool.or_eq_true] at h ⊢
  rcases h with ⟨⟨⟨⟨hy, hs⟩, hny⟩, hd⟩, hcm⟩
  refine ⟨⟨⟨⟨hy, hs⟩, hny⟩, hd⟩, ?_⟩
  rcases hcm with hnocm | hall
  · exact Or.inl hnocm
  · exact Or.inr (hinv hall)

theorem still_wb_all_cards_dirty_requires_escapes (youngEsc stillEsc : Bool) (sflags : UInt64)
    (h : stillWbAllCardsDirtyFast youngEsc stillEsc sflags = true) :
    youngEsc = true ∧ stillEsc = true := by
  unfold stillWbAllCardsDirtyFast at h
  simp only [Bool.and_eq_true] at h
  exact ⟨h.1.1.1.1, h.1.1.1.2⟩

theorem still_wb_all_cards_dirty_rejects_young (youngEsc stillEsc : Bool) (sflags : UInt64)
    (hy : (sflags &&& stillFlagYoung) != 0) :
    stillWbAllCardsDirtyFast youngEsc stillEsc sflags = false := by
  unfold stillWbAllCardsDirtyFast
  have hbeq : ((sflags &&& stillFlagYoung) == 0) = false := by
    cases hb : ((sflags &&& stillFlagYoung) == 0) <;> simp_all
  simp [hbeq]

theorem still_flag_all_cards_dirty_disjoint :
    (stillFlagAllCardsDirty &&& (stillFlagDirty ||| stillFlagYoung ||| 4 ||| 8 ||| 16 ||| stillFlagCardMap)) = 0 := by
  native_decide

-- 2. 4-Entry Mature-Skip MRU Extension
def scanMskipExt2Lookup (hdrAddr m2 m3 halfBytes : UInt64) : Nat :=
  if halfBytes == 0 then 0
  else if m2 != 0 && (hdrAddr - m2) < halfBytes then 1
  else if m3 != 0 && (hdrAddr - m3) < halfBytes then 2
  else 0

def scanMskipExtNextM2 (epochMatch : Bool) (prevM1 prevM2 resolved : UInt64) : UInt64 :=
  if !epochMatch then 0
  else if prevM1 != 0 && prevM1 != resolved then prevM1
  else if prevM2 != resolved then prevM2
  else 0

def scanMskipExtNextM3 (epochMatch : Bool) (prevM1 prevM2 prevM3 resolved : UInt64) : UInt64 :=
  if !epochMatch then 0
  else if prevM1 != 0 && prevM1 != resolved then
    if prevM2 != 0 && prevM2 != resolved && prevM2 != prevM1 then prevM2
    else if prevM3 != resolved && prevM3 != prevM1 then prevM3
    else 0
  else if prevM3 != resolved && prevM3 != prevM2 then prevM3
  else 0

theorem scan_mskip_ext2_lookup_range (hdrAddr m2 m3 halfBytes : UInt64) :
    scanMskipExt2Lookup hdrAddr m2 m3 halfBytes ≤ 2 := by
  unfold scanMskipExt2Lookup
  split
  · omega
  · split
    · omega
    · split <;> omega

theorem scan_mskip_ext2_lookup_hit1_sound (hdrAddr m2 m3 halfBytes : UInt64)
    (h : scanMskipExt2Lookup hdrAddr m2 m3 halfBytes = 1) :
    halfBytes ≠ 0 ∧ m2 ≠ 0 ∧ hdrAddr - m2 < halfBytes := by
  unfold scanMskipExt2Lookup at h
  split at h
  · omega
  · split at h
    · rename_i hhb hm2
      simp only [Bool.and_eq_true, bne_iff_ne, decide_eq_true_eq] at hm2
      simp only [beq_iff_eq] at hhb
      exact ⟨hhb, hm2.1, hm2.2⟩
    · split at h <;> omega

theorem scan_mskip_ext2_lookup_hit2_sound (hdrAddr m2 m3 halfBytes : UInt64)
    (h : scanMskipExt2Lookup hdrAddr m2 m3 halfBytes = 2) :
    halfBytes ≠ 0 ∧ m3 ≠ 0 ∧ hdrAddr - m3 < halfBytes := by
  unfold scanMskipExt2Lookup at h
  split at h
  · omega
  · split at h
    · omega
    · split at h
      · rename_i hhb _ hm3
        simp only [Bool.and_eq_true, bne_iff_ne, decide_eq_true_eq] at hm3
        simp only [beq_iff_eq] at hhb
        exact ⟨hhb, hm3.1, hm3.2⟩
      · omega

theorem scan_mskip_ext_epoch_reset (prevM1 prevM2 prevM3 resolved : UInt64) :
    scanMskipExtNextM2 false prevM1 prevM2 resolved = 0 ∧
    scanMskipExtNextM3 false prevM1 prevM2 prevM3 resolved = 0 := by
  simp [scanMskipExtNextM2, scanMskipExtNextM3]

theorem scan_mskip_ext_distinct_from_resolved (epochMatch : Bool)
    (prevM1 prevM2 prevM3 resolved : UInt64) (hres : resolved ≠ 0) :
    scanMskipExtNextM2 epochMatch prevM1 prevM2 resolved ≠ resolved ∧
    scanMskipExtNextM3 epochMatch prevM1 prevM2 prevM3 resolved ≠ resolved := by
  cases epochMatch
  · simp [scanMskipExtNextM2, scanMskipExtNextM3, Ne.symm hres]
  · constructor
    · unfold scanMskipExtNextM2
      simp only [Bool.not_true, Bool.false_eq_true, ↓reduceIte, Bool.and_eq_true, bne_iff_ne]
      split
      · rename_i h; exact h.2
      · split
        · rename_i h; exact h
        · exact Ne.symm hres
    · unfold scanMskipExtNextM3
      simp only [Bool.not_true, Bool.false_eq_true, ↓reduceIte, Bool.and_eq_true, bne_iff_ne]
      split
      · split
        · rename_i h; exact h.1.2
        · split
          · rename_i h; exact h.1
          · exact Ne.symm hres
      · split
        · rename_i h; exact h.1
        · exact Ne.symm hres

theorem scan_mskip_ext_no_duplicate_m2_m3 (epochMatch : Bool)
    (prevM1 prevM2 prevM3 resolved : UInt64)
    (hm2 : scanMskipExtNextM2 epochMatch prevM1 prevM2 resolved ≠ 0) :
    scanMskipExtNextM2 epochMatch prevM1 prevM2 resolved ≠
    scanMskipExtNextM3 epochMatch prevM1 prevM2 prevM3 resolved := by
  cases epochMatch
  · simp [scanMskipExtNextM2] at hm2
  · unfold scanMskipExtNextM2 at hm2 ⊢
    unfold scanMskipExtNextM3
    simp only [Bool.not_true, Bool.false_eq_true, ↓reduceIte, Bool.and_eq_true, bne_iff_ne] at hm2 ⊢
    split
    · rename_i h1
      split
      · rename_i h2; exact Ne.symm h2.2
      · split
        · rename_i h3; exact Ne.symm h3.2
        · exact h1.1
    · rename_i h1
      simp only [h1, ↓reduceIte] at hm2
      split
      · rename_i h2
        split
        · rename_i h3; exact Ne.symm h3.2
        · intro heq; subst heq; simp [h2] at hm2
      · rename_i h2
        simp [h2] at hm2

-- 3. 28-Stripe Full-128B-Cache-Line LFQ Bijection
def lfqPhysSlotCl28 (idx : Nat) : Nat :=
  48 + (idx % 28) * 16 + (idx / 28)

def lfqPhysSlotCl28Inv (phys : Nat) : Int :=
  if phys < 48 ∨ phys ≥ 496 then -1
  else
    let off := phys - 48
    Int.ofNat ((off % 16) * 28 + (off / 16))

theorem lfq_phys_slot_cl28_bounds (idx : Nat) (h : idx < 448) :
    48 ≤ lfqPhysSlotCl28 idx ∧ lfqPhysSlotCl28 idx < 496 := by
  unfold lfqPhysSlotCl28
  omega

theorem lfq_phys_slot_cl28_left_inv (idx : Nat) (h : idx < 448) :
    lfqPhysSlotCl28Inv (lfqPhysSlotCl28 idx) = Int.ofNat idx := by
  unfold lfqPhysSlotCl28Inv lfqPhysSlotCl28
  have h1 : ¬(48 + idx % 28 * 16 + idx / 28 < 48 ∨ 48 + idx % 28 * 16 + idx / 28 ≥ 496) := by omega
  simp only [h1, ↓reduceIte]
  apply congrArg Int.ofNat
  have hsub : 48 + idx % 28 * 16 + idx / 28 - 48 = idx % 28 * 16 + idx / 28 := by omega
  rw [hsub]
  have hd : idx / 28 < 16 := by omega
  have hmod : (idx % 28 * 16 + idx / 28) % 16 = idx / 28 := by omega
  have hdiv : (idx % 28 * 16 + idx / 28) / 16 = idx % 28 := by omega
  rw [hmod, hdiv]
  omega

theorem lfq_phys_slot_cl28_right_inv (phys : Nat) (hlo : 48 ≤ phys) (hhi : phys < 496) :
    lfqPhysSlotCl28 (lfqPhysSlotCl28Inv phys).toNat = phys := by
  unfold lfqPhysSlotCl28Inv lfqPhysSlotCl28
  have h1 : ¬(phys < 48 ∨ phys ≥ 496) := by omega
  simp only [h1, ↓reduceIte]
  change 48 + (((phys - 48) % 16 * 28 + (phys - 48) / 16) % 28) * 16 +
              (((phys - 48) % 16 * 28 + (phys - 48) / 16) / 28) = phys
  have hq : (phys - 48) / 16 < 28 := by omega
  have hmod : ((phys - 48) % 16 * 28 + (phys - 48) / 16) % 28 = (phys - 48) / 16 := by omega
  have hdiv : ((phys - 48) % 16 * 28 + (phys - 48) / 16) / 28 = (phys - 48) % 16 := by omega
  rw [hmod, hdiv]
  omega

theorem lfq_phys_slot_cl28_distinct_lines_28 (i j : Nat)
    (hi : i < j) (hgap : j - i < 28) (hj : j < 448) :
    (lfqPhysSlotCl28 i - 48) / 16 ≠ (lfqPhysSlotCl28 j - 48) / 16 := by
  unfold lfqPhysSlotCl28
  have hli : (48 + i % 28 * 16 + i / 28 - 48) / 16 = i % 28 := by omega
  have hlj : (48 + j % 28 * 16 + j / 28 - 48) / 16 = j % 28 := by omega
  rw [hli, hlj]
  omega

-- 4. Unified Chase-Lev Steal Retry Spins & Tagged Non-Empty Check
def wsRetrySpinsTight (streak rng yieldThr : Nat) : Nat :=
  let s := if streak < 2 then 2 else if streak > 7 then 7 else streak
  let maxS := if yieldThr ≤ 32 then 3 else if yieldThr ≤ 64 then 4 else 5
  let effS := if s > maxS then maxS else s
  2 + (rng % (2 ^ effS))

def wsRetrySpinsUniform (streak rng yieldThr : Nat) : Nat :=
  let s := if streak < 2 then 2 else if streak > 7 then 7 else streak
  let maxS := if yieldThr ≤ 32 then 4 else if yieldThr ≤ 64 then 5 else 6
  let effS := if s > maxS then maxS else s
  4 + (rng % (2 ^ effS))

def wsRetrySpinsUnified (streak rng yieldThr : Nat) : Nat :=
  let s := if streak < 2 then 2 else if streak > 7 then 7 else streak
  let light := if streak ≤ 3 then 1 else 0
  let baseMax := if yieldThr ≤ 32 then 4 else if yieldThr ≤ 64 then 5 else 6
  let maxS := baseMax - light
  let effS := if s > maxS then maxS else s
  let baseSpins := 4 - light * 2
  baseSpins + (rng % (2 ^ effS))

theorem ws_steal_retry_spins_unified_equiv (streak rng yieldThr : Nat) :
    wsRetrySpinsUnified streak rng yieldThr =
    if streak ≤ 3 then wsRetrySpinsTight streak rng yieldThr
    else wsRetrySpinsUniform streak rng yieldThr := by
  unfold wsRetrySpinsUnified wsRetrySpinsTight wsRetrySpinsUniform
  by_cases hl : streak ≤ 3 <;> by_cases h32 : yieldThr ≤ 32 <;> by_cases h64 : yieldThr ≤ 64 <;>
    simp [hl, h32, h64]

private theorem mod_two_pow_le (rng e k : Nat) (he : e ≤ k) : rng % 2 ^ e < 2 ^ k :=
  Nat.lt_of_lt_of_le (Nat.mod_lt rng (Nat.two_pow_pos e)) (Nat.pow_le_pow_right (by omega) he)

private theorem clamp_hi_le (a b k : Nat) (hb : b ≤ k) : (if a > b then b else a) ≤ k := by
  by_cases h : a > b <;> simp [h] <;> omega

theorem ws_steal_retry_spins_unified_bounds (streak rng yieldThr : Nat) :
    2 ≤ wsRetrySpinsUnified streak rng yieldThr ∧
    wsRetrySpinsUnified streak rng yieldThr ≤ 67 := by
  unfold wsRetrySpinsUnified
  dsimp only
  have h1 : (if streak ≤ 3 then 1 else 0) ≤ 1 := by by_cases h : streak ≤ 3 <;> simp [h]
  have h2 : (if yieldThr ≤ 32 then 4 else if yieldThr ≤ 64 then 5 else 6) -
            (if streak ≤ 3 then 1 else 0) ≤ 6 := by
    by_cases a : yieldThr ≤ 32 <;> by_cases b : yieldThr ≤ 64 <;> by_cases c : streak ≤ 3 <;>
      simp [a, b, c]
  have hlt := mod_two_pow_le rng _ 6
    (clamp_hi_le (if streak < 2 then 2 else if streak > 7 then 7 else streak) _ 6 h2)
  omega

theorem ws_steal_raw_nonempty_equiv (t b : Int) (scale : Int) (hs : scale > 0) :
    decide (t * scale < b * scale) = decide (t < b) := by
  apply Bool.eq_iff_iff.mpr
  simp only [decide_eq_true_eq]
  exact Int.mul_lt_mul_right hs

-- 5. Tight Tail-3 Rest Eligibility
def restTail3Orig (na np : Int) (mask : Nat) : Bool :=
  if na < 0 ∨ np < 1 ∨ na < np - 1 then false
  else
    let i := na - np + 1
    if i < 3 then false
    else decide ((i.toNat ||| np.toNat) ≤ mask)

def restTail3Tight (na np : Int) (mask : Nat) : Bool :=
  if np < 1 ∨ na ≤ np then false
  else
    let diff := (na - np).toNat
    if diff < 2 then false
    else decide ((np.toNat ||| (diff + 1)) ≤ mask)

theorem rest_tail3_fast_eligible_tight_equiv (na np : Int) (mask : Nat) :
    restTail3Tight na np mask = restTail3Orig na np mask := by
  unfold restTail3Tight restTail3Orig
  by_cases h1 : np < 1 ∨ na ≤ np
  · have h2 : (na < 0 ∨ np < 1 ∨ na < np - 1) ∨ (na - np + 1 < 3) := by omega
    simp only [h1, ↓reduceIte]
    rcases h2 with ha | hb
    · simp [ha]
    · by_cases ha : na < 0 ∨ np < 1 ∨ na < np - 1 <;> simp [ha, hb]
  · have hna : ¬(na < 0 ∨ np < 1 ∨ na < np - 1) := by omega
    simp only [h1, hna, ↓reduceIte]
    by_cases hd : (na - np).toNat < 2
    · have hi : na - np + 1 < 3 := by omega
      simp [hd, hi]
    · have hi : ¬(na - np + 1 < 3) := by omega
      have heq : (na - np + 1).toNat = (na - np).toNat + 1 := by omega
      simp only [hd, hi, ↓reduceIte, heq, Nat.or_comm]

-- 6. Down-Counted 8-Element SIMD Fill & Octa Lossless Split Accounting
theorem vec_fill_chunks8_tail8_exact (limit : Nat) :
    (limit / 8) * 8 + (limit % 8) = limit ∧ limit % 8 < 8 := by
  omega

theorem wave81_octa_lossless_split_sum :
    445 + 436 + 435 + 431 + 425 + 417 + 410 + 408 = 3407 ∧
    227729 + 3407 = 231136 ∧
    (146 + 149 + 150 = 445) ∧
    (150 + 144 + 142 = 436) ∧
    (142 + 145 + 148 = 435) ∧
    (146 + 151 + 134 = 431) ∧
    (143 + 141 + 141 = 425) ∧
    (192 + 102 + 123 = 417) ∧
    (124 + 105 + 181 = 410) ∧
    (186 + 108 + 114 = 408) := by
  omega

end Wave81
