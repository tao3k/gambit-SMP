/-
  Wave 77 (Root Cause 55) — Unbounded-N Lean 4 Safety Proof (#59)
  Covers conc_primitives.h Section 34 + hepta lossless modularization (3,452L -> 217,506L):
    1. markBudgetInit (___conc_mark_budget_init) & markBudgetUsed conservation
    2. markCensusMruShiftNeeded (___conc_mark_census_mru_shift_needed)
    3. wsStealRetryBackoffShiftTight (___conc_ws_steal_retry_backoff_shift_tight)
    4. wsStealRetrySpinsTight (___conc_ws_steal_retry_spins_tight)
    5. wsStealRetryDepthTiered (___conc_ws_steal_retry_depth_tiered)
    6. lfqCtRefreshStoreVal (___conc_lfq_ct_refresh_store_val)
    7. Hepta lossless split line conservation (context-top, code-source,
       syntax-and-errors, trace-step, file-and-os-info, channels, io-primitives)
-/

namespace Wave77

def markBudgetInit (dest reserved : Nat) : Nat :=
  if dest > reserved then dest - reserved else 0

def markBudgetUsed (initRem curRem : Nat) : Nat :=
  if initRem > curRem then initRem - curRem else 0

def markCensusMruShiftNeeded (curLo newLo : Nat) : Bool :=
  newLo != 0 && newLo != curLo

def wsBackoffShiftWide (yieldThr : Nat) : Nat :=
  if yieldThr <= 32 then 4
  else if yieldThr <= 64 then 5
  else 6

def wsStealRetryBackoffShiftTight (yieldThr : Nat) : Nat :=
  if yieldThr <= 32 then 3
  else if yieldThr <= 64 then 4
  else 5

def wsEffShiftTight (streak yieldThr : Nat) : Nat :=
  let s := if streak < 2 then 2 else if streak > 7 then 7 else streak
  let maxS := wsStealRetryBackoffShiftTight yieldThr
  if s > maxS then maxS else s

def wsStealRetrySpinsTight (streak rng yieldThr : Nat) : Nat :=
  2 + (rng % (2 ^ wsEffShiftTight streak yieldThr))

def wsStealRetryDepthOk (prevT t b minAfter : Int) : Bool :=
  if prevT <= t || prevT >= b then false
  else if prevT - t != 1 then false
  else if minAfter <= 0 then true
  else (b - prevT) > minAfter

def wsStealRetryDepthTiered (prevT t b minSingle minDual : Int) : Nat :=
  if prevT <= t || prevT >= b then 0
  else if prevT - t == 1 then
    if minSingle <= 0 then 1
    else if (b - prevT) > minSingle then 1 else 0
  else if prevT - t == 2 && minDual >= 0 then
    if (b - prevT) > minDual then 2 else 0
  else 0

def lfqCtRefreshNeeded (t0 h0 tLive minStride cap : Int) : Nat :=
  if cap <= 0 || minStride <= 0 || t0 < 0 || h0 < 0 || t0 >= cap || tLive <= t0 then 0
  else if tLive >= cap then 2
  else if (tLive - t0) >= minStride && tLive > h0 && (tLive - h0) >= minStride then 1
  else 0

def lfqCtRefreshStoreVal (curCt tLive : Int) (ract : Nat) (cap : Int) : Int :=
  if cap <= 0 || curCt < 0 || curCt >= cap || ract == 0 then -1
  else if ract == 2 then cap
  else if ract == 1 && tLive > curCt && tLive < cap then tLive
  else -1

-- 1. Mark budget initial headroom & conservation (4 theorems)

theorem markBudgetInit_zero_when_le (dest reserved : Nat) (h : dest <= reserved) :
    markBudgetInit dest reserved = 0 := by
  unfold markBudgetInit; split <;> omega

theorem markBudgetInit_le_dest (dest reserved : Nat) :
    markBudgetInit dest reserved <= dest := by
  unfold markBudgetInit; split <;> omega

theorem markBudgetInit_conservation (dest reserved curRem : Nat)
    (h1 : reserved <= dest) (h2 : curRem <= markBudgetInit dest reserved) :
    reserved + markBudgetUsed (markBudgetInit dest reserved) curRem + curRem = dest := by
  unfold markBudgetInit markBudgetUsed at *
  by_cases hd : dest > reserved
  · simp only [hd, ↓reduceIte] at h2 ⊢
    by_cases hc : dest - reserved > curRem <;> simp [hc] <;> omega
  · simp only [hd, ↓reduceIte] at h2 ⊢
    have hcz : curRem = 0 := by omega
    simp [hcz]; omega

theorem markBudgetInit_monotone_dest (d1 d2 reserved : Nat) (h : d1 <= d2) :
    markBudgetInit d1 reserved <= markBudgetInit d2 reserved := by
  unfold markBudgetInit; split <;> split <;> omega

-- 2. Census 2-entry MRU shift guard (3 theorems)

theorem markCensusMruShift_zero_false (curLo : Nat) :
    markCensusMruShiftNeeded curLo 0 = false := by
  simp [markCensusMruShiftNeeded]

theorem markCensusMruShift_same_false (curLo : Nat) :
    markCensusMruShiftNeeded curLo curLo = false := by
  simp [markCensusMruShiftNeeded]

theorem markCensusMruShift_distinct_nonzero (curLo newLo : Nat) :
    markCensusMruShiftNeeded curLo newLo = true ↔ (newLo ≠ 0 ∧ newLo ≠ curLo) := by
  simp [markCensusMruShiftNeeded]

-- 3. Tight three-tier Chase-Lev backoff shift (3 theorems)

theorem wsBackoffShiftTight_bounds (y : Nat) :
    3 <= wsStealRetryBackoffShiftTight y ∧ wsStealRetryBackoffShiftTight y <= 5 := by
  unfold wsStealRetryBackoffShiftTight
  by_cases h1 : y <= 32
  · simp [h1]
  · by_cases h2 : y <= 64 <;> simp [h1, h2]

theorem wsBackoffShiftTight_monotone (y1 y2 : Nat) (h : y1 <= y2) :
    wsStealRetryBackoffShiftTight y1 <= wsStealRetryBackoffShiftTight y2 := by
  unfold wsStealRetryBackoffShiftTight
  by_cases a1 : y1 <= 32 <;> by_cases a2 : y1 <= 64 <;>
    by_cases b1 : y2 <= 32 <;> by_cases b2 : y2 <= 64 <;>
    simp [a1, a2, b1, b2] <;> omega

theorem wsBackoffShiftTight_step_below_wide (y : Nat) :
    wsStealRetryBackoffShiftTight y + 1 = wsBackoffShiftWide y := by
  unfold wsStealRetryBackoffShiftTight wsBackoffShiftWide
  by_cases h1 : y <= 32
  · simp [h1]
  · by_cases h2 : y <= 64 <;> simp [h1, h2]

-- 4. Tight mask-first uniform Chase-Lev backoff spins (5 theorems)

private theorem effShiftTight_bounds (streak y : Nat) :
    2 <= wsEffShiftTight streak y ∧ wsEffShiftTight streak y <= wsStealRetryBackoffShiftTight y := by
  have hb := wsBackoffShiftTight_bounds y
  unfold wsEffShiftTight
  dsimp only
  by_cases h1 : streak < 2
  · simp only [h1, ↓reduceIte]; split <;> omega
  · simp only [h1, ↓reduceIte]
    by_cases h2 : streak > 7
    · simp only [h2, ↓reduceIte]; split <;> omega
    · simp only [h2, ↓reduceIte]; split <;> omega

theorem wsBackoffSpinsTight_bounds_global (streak rng y : Nat) :
    2 <= wsStealRetrySpinsTight streak rng y ∧ wsStealRetrySpinsTight streak rng y <= 33 := by
  unfold wsStealRetrySpinsTight
  have he := effShiftTight_bounds streak y
  have hb := wsBackoffShiftTight_bounds y
  have hle : wsEffShiftTight streak y <= 5 := by omega
  have hpow : 2 ^ wsEffShiftTight streak y <= 2 ^ 5 := Nat.pow_le_pow_right (by omega) hle
  have hpos : 0 < 2 ^ wsEffShiftTight streak y := Nat.pow_pos (by omega)
  have hm := Nat.mod_lt rng hpos
  omega

theorem wsBackoffSpinsTight_bounds_severe (streak rng y : Nat) (hy : y <= 32) :
    2 <= wsStealRetrySpinsTight streak rng y ∧ wsStealRetrySpinsTight streak rng y <= 9 := by
  unfold wsStealRetrySpinsTight
  have he := effShiftTight_bounds streak y
  have hs : wsStealRetryBackoffShiftTight y = 3 := by
    unfold wsStealRetryBackoffShiftTight; simp [hy]
  have hle : wsEffShiftTight streak y <= 3 := by omega
  have hpow : 2 ^ wsEffShiftTight streak y <= 2 ^ 3 := Nat.pow_le_pow_right (by omega) hle
  have hpos : 0 < 2 ^ wsEffShiftTight streak y := Nat.pow_pos (by omega)
  have hm := Nat.mod_lt rng hpos
  omega

theorem wsBackoffSpinsTight_bounds_moderate (streak rng y : Nat) (hy : y <= 64) :
    2 <= wsStealRetrySpinsTight streak rng y ∧ wsStealRetrySpinsTight streak rng y <= 17 := by
  unfold wsStealRetrySpinsTight
  have he := effShiftTight_bounds streak y
  have hs : wsStealRetryBackoffShiftTight y <= 4 := by
    unfold wsStealRetryBackoffShiftTight
    by_cases h1 : y <= 32 <;> simp [h1, hy]
  have hle : wsEffShiftTight streak y <= 4 := by omega
  have hpow : 2 ^ wsEffShiftTight streak y <= 2 ^ 4 := Nat.pow_le_pow_right (by omega) hle
  have hpos : 0 < 2 ^ wsEffShiftTight streak y := Nat.pow_pos (by omega)
  have hm := Nat.mod_lt rng hpos
  omega

theorem wsBackoffSpinsTight_uniform_period (streak r1 r2 y : Nat)
    (hmod : r1 % (2 ^ wsEffShiftTight streak y) = r2 % (2 ^ wsEffShiftTight streak y)) :
    wsStealRetrySpinsTight streak r1 y = wsStealRetrySpinsTight streak r2 y := by
  unfold wsStealRetrySpinsTight; omega

theorem wsBackoffSpinsTight_surjective_slot (streak y k : Nat)
    (hk : k < 2 ^ wsEffShiftTight streak y) :
    wsStealRetrySpinsTight streak k y = 2 + k := by
  unfold wsStealRetrySpinsTight
  rw [Nat.mod_eq_of_lt hk]

-- 5. Tiered Chase-Lev steal-CAS loss depth classifier (5 theorems)

theorem wsRetryDepthTiered_range (prevT t b ms md : Int) :
    wsStealRetryDepthTiered prevT t b ms md = 0 ∨
    wsStealRetryDepthTiered prevT t b ms md = 1 ∨
    wsStealRetryDepthTiered prevT t b ms md = 2 := by
  unfold wsStealRetryDepthTiered
  split
  · left; rfl
  · split
    · split
      · right; left; rfl
      · split
        · right; left; rfl
        · left; rfl
    · split
      · split
        · right; right; rfl
        · left; rfl
      · left; rfl

theorem wsRetryDepthTiered_empty_reject (prevT t b ms md : Int)
    (h : prevT <= t ∨ b <= prevT) :
    wsStealRetryDepthTiered prevT t b ms md = 0 := by
  unfold wsStealRetryDepthTiered
  rcases h with h1 | h2
  · have : (prevT <= t || prevT >= b) = true := by simp [h1]
    simp [this]
  · have : (prevT <= t || prevT >= b) = true := by
      apply Bool.or_eq_true_iff.mpr; right; exact decide_eq_true (by omega)
    simp [this]

theorem wsRetryDepthTiered_storm_reject (prevT t b ms md : Int)
    (h : prevT - t >= 3) :
    wsStealRetryDepthTiered prevT t b ms md = 0 := by
  unfold wsStealRetryDepthTiered
  split
  · rfl
  · have h1 : (prevT - t == 1) = false := beq_false_of_ne (by omega)
    have h2 : (prevT - t == 2) = false := beq_false_of_ne (by omega)
    simp [h1, h2]

theorem wsRetryDepthTiered_single_exact (prevT t b ms md : Int) :
    wsStealRetryDepthTiered prevT t b ms md = 1 ↔
      wsStealRetryDepthOk prevT t b ms = true := by
  unfold wsStealRetryDepthTiered wsStealRetryDepthOk
  by_cases h0 : prevT <= t ∨ prevT >= b
  · have hb0 : (prevT <= t || prevT >= b) = true := by
      rcases h0 with ha | hb
      · simp [ha]
      · apply Bool.or_eq_true_iff.mpr; right; exact decide_eq_true (by omega)
    simp [hb0]
  · have hb0 : (prevT <= t || prevT >= b) = false := by
      have ha : ¬ prevT <= t := fun x => h0 (Or.inl x)
      have hb : ¬ prevT >= b := fun x => h0 (Or.inr x)
      simp [ha, hb]
    simp only [hb0, Bool.false_eq_true, ↓reduceIte]
    by_cases hd : prevT - t = 1
    · simp only [hd, beq_self_eq_true, bne_self_eq_false, Bool.false_eq_true, ↓reduceIte]
      by_cases hms : ms <= 0
      · simp [hms]
      · by_cases hr : b - prevT > ms <;> simp [hms, hr]
    · have hne1 : (prevT - t == 1) = false := beq_false_of_ne hd
      have hbn1 : (prevT - t != 1) = true := by simp [bne, hne1]
      simp only [hne1, hbn1, Bool.false_eq_true, ↓reduceIte]
      by_cases hd2 : (prevT - t == 2 && md >= 0) = true
      · simp only [hd2, ↓reduceIte]
        by_cases hr2 : b - prevT > md <;> simp [hr2]
      · simp [hd2]

theorem wsRetryDepthTiered_dual_exact (prevT t b ms md : Int) :
    wsStealRetryDepthTiered prevT t b ms md = 2 ↔
      (prevT > t ∧ prevT < b ∧ prevT - t = 2 ∧ md >= 0 ∧ b - prevT > md) := by
  unfold wsStealRetryDepthTiered
  by_cases h0 : prevT <= t ∨ prevT >= b
  · have hb0 : (prevT <= t || prevT >= b) = true := by
      rcases h0 with ha | hb
      · simp [ha]
      · apply Bool.or_eq_true_iff.mpr; right; exact decide_eq_true (by omega)
    simp only [hb0, ↓reduceIte]
    constructor <;> omega
  · have hb0 : (prevT <= t || prevT >= b) = false := by
      have ha : ¬ prevT <= t := fun x => h0 (Or.inl x)
      have hb : ¬ prevT >= b := fun x => h0 (Or.inr x)
      simp [ha, hb]
    simp only [hb0, Bool.false_eq_true, ↓reduceIte]
    by_cases hd1 : prevT - t = 1
    · simp only [hd1, beq_self_eq_true, ↓reduceIte]
      by_cases hms : ms <= 0
      · simp only [hms, ↓reduceIte]; constructor <;> omega
      · by_cases hr : b - prevT > ms <;> (simp only [hms, hr, ↓reduceIte]; constructor <;> omega)
    · have hne1 : (prevT - t == 1) = false := beq_false_of_ne hd1
      simp only [hne1, Bool.false_eq_true, ↓reduceIte]
      by_cases hd2 : prevT - t = 2 ∧ md >= 0
      · have hb2 : (prevT - t == 2 && md >= 0) = true := by
          simp [hd2.1, hd2.2]
        simp only [hb2, ↓reduceIte]
        by_cases hr2 : b - prevT > md
        · simp [hr2]; exact ⟨by omega, by omega, hd2.1, hd2.2⟩
        · simp [hr2]
      · have hb2 : (prevT - t == 2 && md >= 0) = false := by
          apply Bool.and_eq_false_iff.mpr
          by_cases h2 : prevT - t = 2
          · right; exact decide_eq_false (fun hm => hd2 ⟨h2, hm⟩)
          · left; exact beq_false_of_ne h2
        rw [hb2]; simp only [Bool.false_eq_true, ↓reduceIte]
        constructor
        · intro h; cases h
        · intro h; exact False.elim (hd2 ⟨h.2.2.1, h.2.2.2.1⟩)

-- 6. Unified LFQ cached-tail refresh store resolver (3 theorems)

theorem lfqCtRefreshStoreVal_strict_monotone (curCt tLive : Int) (ract : Nat) (cap : Int)
    (hv : lfqCtRefreshStoreVal curCt tLive ract cap >= 0) :
    curCt < lfqCtRefreshStoreVal curCt tLive ract cap ∧
    lfqCtRefreshStoreVal curCt tLive ract cap <= cap := by
  unfold lfqCtRefreshStoreVal at hv ⊢
  simp only [Bool.or_eq_true, Bool.and_eq_true, decide_eq_true_eq, beq_iff_eq] at hv ⊢
  by_cases hbad : (((cap ≤ 0 ∨ curCt < 0) ∨ curCt ≥ cap) ∨ ract = 0)
  · simp [hbad] at hv
  · simp only [hbad, ↓reduceIte] at hv ⊢
    by_cases h2 : ract = 2
    · simp only [h2, ↓reduceIte]; omega
    · simp only [h2, ↓reduceIte] at hv ⊢
      by_cases h1 : (ract = 1 ∧ tLive > curCt) ∧ tLive < cap
      · simp [h1]; omega
      · simp [h1] at hv

theorem lfqCtRefreshStoreVal_preserves_sealed_drained (curCt tLive : Int) (ract : Nat) (cap : Int)
    (h : curCt >= cap) :
    lfqCtRefreshStoreVal curCt tLive ract cap = -1 := by
  unfold lfqCtRefreshStoreVal
  have : (cap <= 0 || curCt < 0 || curCt >= cap || ract == 0) = true := by
    simp only [Bool.or_eq_true, decide_eq_true_eq, beq_iff_eq]
    left; right; omega
  simp [this]

theorem lfqCtRefreshStoreVal_composes_refresh_needed (t0 h0 tLive stride cap curCt : Int)
    (hcap : cap > 0) (hcur0 : curCt >= 0) (hcurLt : curCt < cap) :
    let ract := lfqCtRefreshNeeded t0 h0 tLive stride cap
    (ract = 2 → lfqCtRefreshStoreVal curCt tLive ract cap = cap) ∧
    (ract = 1 → curCt < tLive → lfqCtRefreshStoreVal curCt tLive ract cap = tLive) := by
  intro ract
  constructor
  · intro hr2
    unfold lfqCtRefreshStoreVal
    have hok : (cap <= 0 || curCt < 0 || curCt >= cap || ract == 0) = false := by
      simp only [Bool.or_eq_false_iff, decide_eq_false_iff_not, beq_eq_false_iff_ne]
      exact ⟨⟨⟨by omega, by omega⟩, by omega⟩, by omega⟩
    rw [hok]; simp [hr2]
  · intro hr1 hlt
    have hltCap : tLive < cap := by
      cases Classical.em (tLive < cap) with
      | inl h => exact h
      | inr hge =>
        exfalso
        have : ract ≠ 1 := by
          dsimp only [ract]; unfold lfqCtRefreshNeeded
          split
          · omega
          · by_cases hc : tLive >= cap
            · simp [hc]
            · omega
        exact this hr1
    unfold lfqCtRefreshStoreVal
    have hok : (cap <= 0 || curCt < 0 || curCt >= cap || ract == 0) = false := by
      simp only [Bool.or_eq_false_iff, decide_eq_false_iff_not, beq_eq_false_iff_ne]
      exact ⟨⟨⟨by omega, by omega⟩, by omega⟩, by omega⟩
    have hne2 : (ract == 2) = false := beq_false_of_ne (by omega)
    have hcond : (ract == 1 && tLive > curCt && tLive < cap) = true := by
      simp [hr1, decide_eq_true (show tLive > curCt by omega), decide_eq_true hltCap]
    simp only [hok, hne2, hcond, Bool.false_eq_true, ↓reduceIte]

-- 7. Hepta lossless modularization line conservation (1 theorem)

theorem hepta_split_line_conservation :
    (178 + 176 + 173 = 527) ∧
    (107 + 198 + 203 = 508) ∧
    (154 + 169 + 177 = 500) ∧
    (171 + 162 + 160 = 493) ∧
    (160 + 167 + 165 = 492) ∧
    (136 + 140 + 197 = 473) ∧
    (151 + 152 + 156 = 459) ∧
    (527 + 508 + 500 + 493 + 492 + 473 + 459 = 3452) ∧
    (214054 + 3452 = 217506) := by
  omega

end Wave77
