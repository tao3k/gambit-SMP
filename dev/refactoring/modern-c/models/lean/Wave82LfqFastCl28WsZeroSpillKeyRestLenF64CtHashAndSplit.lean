/-
  Wave 82 (Root Cause 60) Machine-Checked Lean 4 Model (#64)
  Unbounded-N proofs corresponding to Section 39 of `vendor/gambit/lib/conc_primitives.h`.
-/

namespace Wave82

def headerSlots : Nat := 48
def segSlots : Nat := 448
def cl28Stripes : Nat := 28
def cl28Words : Nat := 16
def cl28Recip : Nat := 73
def cl28Rshift : Nat := 9

/-! ## 1. Small-Domain Exact 28-Stripe LFQ Reciprocal Bijection -/

def lfqWithinFast (u : Nat) : Nat :=
  ((u / 4 + 1) * cl28Recip) / (2 ^ cl28Rshift)

def lfqPhysCl28 (u : Nat) : Nat :=
  headerSlots + (u % cl28Stripes) * cl28Words + (u / cl28Stripes)

def lfqPhysCl28Fast (u : Nat) : Nat :=
  headerSlots + (u - lfqWithinFast u * cl28Stripes) * cl28Words + lfqWithinFast u

def lfqPhysCl28Inv (phys : Nat) : Option Nat :=
  if phys < headerSlots || phys ≥ headerSlots + segSlots then
    none
  else
    let off := phys - headerSlots
    some ((off % cl28Words) * cl28Stripes + (off / cl28Words))

theorem lfq_within_fast_eq_div28 (u : Nat) (hu : u < 2072) :
    lfqWithinFast u = u / 28 := by
  unfold lfqWithinFast cl28Recip cl28Rshift
  omega

theorem lfq_phys_cl28_fast_eq_ref (u : Nat) (hu : u < segSlots) :
    lfqPhysCl28Fast u = lfqPhysCl28 u := by
  have hlt : u < 2072 := by unfold segSlots at hu; omega
  have hw := lfq_within_fast_eq_div28 u hlt
  unfold lfqPhysCl28Fast lfqPhysCl28 cl28Stripes cl28Words
  rw [hw]
  omega

theorem lfq_phys_cl28_fast_in_range (u : Nat) (hu : u < segSlots) :
    headerSlots ≤ lfqPhysCl28Fast u ∧ lfqPhysCl28Fast u < headerSlots + segSlots := by
  rw [lfq_phys_cl28_fast_eq_ref u hu]
  unfold lfqPhysCl28 headerSlots segSlots cl28Stripes cl28Words at *
  omega

theorem lfq_phys_cl28_fast_left_inv (u : Nat) (hu : u < segSlots) :
    lfqPhysCl28Inv (lfqPhysCl28Fast u) = some u := by
  rw [lfq_phys_cl28_fast_eq_ref u hu]
  unfold lfqPhysCl28Inv lfqPhysCl28 headerSlots segSlots cl28Stripes cl28Words at *
  have hcond : (48 + u % 28 * 16 + u / 28 < 48 || 48 + u % 28 * 16 + u / 28 ≥ 48 + 448) = false := by
    simp only [Bool.or_eq_false_iff, decide_eq_false_iff_not]
    omega
  simp only [hcond, Bool.false_eq_true, ↓reduceIte]
  congr 1
  have hq : u / 28 < 16 := by omega
  have hr : u % 28 < 28 := by omega
  have hsub : 48 + u % 28 * 16 + u / 28 - 48 = u / 28 + 16 * (u % 28) := by omega
  omega

theorem lfq_phys_cl28_fast_injective (a b : Nat) (ha : a < segSlots) (hb : b < segSlots)
    (heq : lfqPhysCl28Fast a = lfqPhysCl28Fast b) : a = b := by
  have ha' := lfq_phys_cl28_fast_left_inv a ha
  have hb' := lfq_phys_cl28_fast_left_inv b hb
  rw [heq] at ha'
  rw [ha'] at hb'
  injection hb'

theorem lfq_phys_cl28_fast_window28_disjoint_cl (a b : Nat)
    (ha : a < segSlots) (hb : b < segSlots)
    (hab : a < b) (hwin : b - a < cl28Stripes) :
    (lfqPhysCl28Fast a - headerSlots) / cl28Words ≠
    (lfqPhysCl28Fast b - headerSlots) / cl28Words := by
  rw [lfq_phys_cl28_fast_eq_ref a ha, lfq_phys_cl28_fast_eq_ref b hb]
  unfold lfqPhysCl28 headerSlots segSlots cl28Stripes cl28Words at *
  have hca : (48 + a % 28 * 16 + a / 28 - 48) / 16 = a % 28 := by omega
  have hcb : (48 + b % 28 * 16 + b / 28 - 48) / 16 = b % 28 := by omega
  rw [hca, hcb]
  omega

/-! ## 2. Three-Tier LFQ Producer-Lag Spin Limit & Relax Gate -/

def lfqLagSpinLimitTiered (ythr : Nat) : Nat :=
  if ythr ≤ 16 then 4 else if ythr ≤ 64 then 12 else 24

def lfqLagRelaxDue (wspins ythr : Nat) : Bool :=
  ythr > 64 && wspins ≥ 12

theorem lfq_lag_spin_tiered_bounds (ythr : Nat) :
    4 ≤ lfqLagSpinLimitTiered ythr ∧ lfqLagSpinLimitTiered ythr ≤ 24 := by
  unfold lfqLagSpinLimitTiered
  by_cases h1 : ythr ≤ 16
  · simp [h1]
  · by_cases h2 : ythr ≤ 64
    · simp [h1, h2]
    · simp [h1, h2]

theorem lfq_lag_spin_tiered_monotone (y1 y2 : Nat) (h : y1 ≤ y2) :
    lfqLagSpinLimitTiered y1 ≤ lfqLagSpinLimitTiered y2 := by
  unfold lfqLagSpinLimitTiered
  by_cases h1a : y1 ≤ 16 <;> by_cases h1b : y1 ≤ 64 <;>
  by_cases h2a : y2 ≤ 16 <;> by_cases h2b : y2 ≤ 64 <;>
  simp only [h1a, h1b, h2a, h2b, ↓reduceIte] <;> omega

theorem lfq_lag_relax_silent_under_preemption (wspins ythr : Nat) (h : ythr ≤ 64) :
    lfqLagRelaxDue wspins ythr = false := by
  unfold lfqLagRelaxDue
  have : ¬ (ythr > 64) := by omega
  simp [this]

theorem lfq_lag_relax_within_calm_budget (wspins ythr : Nat)
    (hc : ythr > 64) (hw : wspins ≥ 12) (hlim : wspins < lfqLagSpinLimitTiered ythr) :
    lfqLagRelaxDue wspins ythr = true ∧ wspins < 24 := by
  unfold lfqLagRelaxDue lfqLagSpinLimitTiered at *
  have h1 : ¬ (ythr ≤ 16) := by omega
  have h2 : ¬ (ythr ≤ 64) := by omega
  simp only [h1, h2, ↓reduceIte] at hlim
  exact ⟨by simp [hc, hw], hlim⟩

/-! ## 3. Tagged-Fixnum Near-Tail Predicate -/

def lfqRawNearTail (h0Raw t0Raw marginRaw : Int) : Bool :=
  if t0Raw ≤ h0Raw then true
  else if marginRaw < 0 then false
  else t0Raw - h0Raw ≤ marginRaw

theorem lfq_raw_near_tail_equiv (h0 t0 margin : Int) (hm : margin ≥ 0) :
    lfqRawNearTail (h0 * 8) (t0 * 8) (margin * 8) = decide (h0 + margin ≥ t0) := by
  unfold lfqRawNearTail
  split
  · have hge : h0 + margin ≥ t0 := by omega
    simp [hge]
  · split
    · omega
    · by_cases h : t0 * 8 - h0 * 8 ≤ margin * 8
      · have : h0 + margin ≥ t0 := by omega
        simp [h, this]
      · have : ¬ (h0 + margin ≥ t0) := by omega
        simp [h, this]

/-! ## 4. Pre-Hoisted Chase-Lev Steal Retry & Tagged Depth Guard -/

def wsRetryBaseMax (ythr : Nat) : Nat :=
  if ythr ≤ 32 then 4 else if ythr ≤ 64 then 5 else 6

def wsRetrySpinsUnified (streak rng ythr : Nat) : Nat :=
  let s := if streak < 2 then 2 else if streak > 7 then 7 else streak
  let light := if streak ≤ 3 then 1 else 0
  let bmax := if ythr ≤ 32 then 4 else if ythr ≤ 64 then 5 else 6
  let maxS := bmax - light
  let effS := if s > maxS then maxS else s
  let base := 4 - light * 2
  base + (rng % (2 ^ effS))

def wsRetrySpinsPremax (streak rng baseMax : Nat) : Nat :=
  let s := if streak < 2 then 2 else if streak > 7 then 7 else streak
  let light := if streak ≤ 3 then 1 else 0
  let bmax := if baseMax < 1 then 1 else if baseMax > 6 then 6 else baseMax
  let maxS := bmax - light
  let effS := if s > maxS then maxS else s
  let base := 4 - light * 2
  base + (rng % (2 ^ effS))

theorem ws_retry_base_max_range (ythr : Nat) :
    4 ≤ wsRetryBaseMax ythr ∧ wsRetryBaseMax ythr ≤ 6 := by
  unfold wsRetryBaseMax
  by_cases h1 : ythr ≤ 32
  · simp [h1]
  · by_cases h2 : ythr ≤ 64
    · simp [h1, h2]
    · simp [h1, h2]

theorem ws_retry_spins_premax_eq_unified (streak rng ythr : Nat) :
    wsRetrySpinsPremax streak rng (wsRetryBaseMax ythr) =
    wsRetrySpinsUnified streak rng ythr := by
  unfold wsRetrySpinsPremax wsRetrySpinsUnified wsRetryBaseMax
  by_cases h1 : ythr ≤ 32
  · simp [h1]
  · by_cases h2 : ythr ≤ 64
    · simp [h1, h2]
    · simp [h1, h2]

private theorem clamp_min_le_six (s bmax light : Nat) (hb : bmax ≤ 6) :
    (if s > bmax - light then bmax - light else s) ≤ 6 := by
  by_cases h : s > bmax - light
  · simp only [h, ↓reduceIte]; omega
  · simp only [h, ↓reduceIte]; omega

private theorem pow2_le_64 (k : Nat) (hk : k ≤ 6) : 2 ^ k ≤ 64 := by
  have : 2 ^ k ≤ 2 ^ 6 := Nat.pow_le_pow_right (by omega) hk
  omega

theorem ws_retry_spins_premax_bounds (streak rng baseMax : Nat) :
    2 ≤ wsRetrySpinsPremax streak rng baseMax ∧
    wsRetrySpinsPremax streak rng baseMax ≤ 67 := by
  unfold wsRetrySpinsPremax
  dsimp only
  have hb : (if baseMax < 1 then 1 else if baseMax > 6 then 6 else baseMax) ≤ 6 := by
    by_cases h1 : baseMax < 1
    · simp [h1]
    · by_cases h2 : baseMax > 6
      · simp [h1, h2]
      · simp [h1, h2]; omega
  have heff := clamp_min_le_six
    (if streak < 2 then 2 else if streak > 7 then 7 else streak)
    (if baseMax < 1 then 1 else if baseMax > 6 then 6 else baseMax)
    (if streak ≤ 3 then 1 else 0)
    hb
  have hpow := pow2_le_64 _ heff
  have hpos : 0 < 2 ^ (if (if streak < 2 then 2 else if streak > 7 then 7 else streak) >
                          (if baseMax < 1 then 1 else if baseMax > 6 then 6 else baseMax) -
                          (if streak ≤ 3 then 1 else 0)
                       then (if baseMax < 1 then 1 else if baseMax > 6 then 6 else baseMax) -
                            (if streak ≤ 3 then 1 else 0)
                       else (if streak < 2 then 2 else if streak > 7 then 7 else streak)) :=
    Nat.pow_pos (by omega)
  have hmod := Nat.mod_lt rng hpos
  have hbase_lo : 2 ≤ 4 - (if streak ≤ 3 then 1 else 0) * 2 := by
    by_cases h : streak ≤ 3 <;> simp [h]
  have hbase_hi : 4 - (if streak ≤ 3 then 1 else 0) * 2 ≤ 4 := by
    by_cases h : streak ≤ 3 <;> simp [h]
  omega

def wsStealRawDeep (tRaw bRaw minRaw : Int) : Bool :=
  if bRaw ≤ tRaw then false
  else if minRaw < 0 then true
  else bRaw - tRaw > minRaw

theorem ws_steal_raw_deep_equiv (t b minD : Int) (hm : minD ≥ 0) :
    wsStealRawDeep (t * 8) (b * 8) (minD * 8) = decide (b - t > minD) := by
  unfold wsStealRawDeep
  split
  · have hng : ¬ (b - t > minD) := by omega
    simp [hng]
  · split
    · omega
    · by_cases h : b * 8 - t * 8 > minD * 8
      · have : b - t > minD := by omega
        simp [h, this]
      · have : ¬ (b - t > minD) := by omega
        simp [h, this]

/-! ## 5. Fast-Recovery AIMD Yield Threshold -/

def yieldAdaptSevere (cur dt : Nat) (np hostCpus : Int) : Nat :=
  let maxThr := if hostCpus > 0 && np ≤ hostCpus then 256 else 32
  let clamped := if cur < 16 then 16 else if cur > maxThr then maxThr else cur
  if dt ≥ 250000 then
    let h := clamped / 2
    if h < 16 then 16 else h
  else if dt ≥ 25000 then
    if clamped < 32 then 16
    else
      let h := clamped / 2
      if h < 32 then 32 else h
  else if dt ≤ 10000 then
    let inc := clamped + 16
    if inc > maxThr then maxThr else inc
  else clamped

def yieldAdaptFastRecover (cur dt : Nat) (np hostCpus : Int) : Nat :=
  let maxThr := if hostCpus > 0 && np ≤ hostCpus then 256 else 32
  let clamped := if cur < 16 then 16 else if cur > maxThr then maxThr else cur
  if dt ≥ 250000 then
    let h := clamped / 2
    if h < 16 then 16 else h
  else if dt ≥ 25000 then
    if clamped < 32 then 16
    else
      let h := clamped / 2
      if h < 32 then 32 else h
  else if dt ≤ 10000 then
    let inc := clamped + 32
    if inc > maxThr then maxThr else inc
  else clamped

theorem yield_adapt_fast_halving_identical (cur dt : Nat) (np hostCpus : Int)
    (hdt : dt > 10000) :
    yieldAdaptFastRecover cur dt np hostCpus = yieldAdaptSevere cur dt np hostCpus := by
  unfold yieldAdaptFastRecover yieldAdaptSevere
  dsimp only
  by_cases h1 : dt ≥ 250000
  · simp [h1]
  · by_cases h2 : dt ≥ 25000
    · simp [h1, h2]
    · have h3 : ¬ (dt ≤ 10000) := by omega
      simp [h1, h2, h3]

private theorem adapt_clamped_bounds (c dt maxThr : Nat)
    (hc1 : 16 ≤ c) (hc2 : c ≤ maxThr) (hlo : 16 ≤ maxThr) :
    let res :=
      if dt ≥ 250000 then (if c / 2 < 16 then 16 else c / 2)
      else if dt ≥ 25000 then
        (if c < 32 then 16 else if c / 2 < 32 then 32 else c / 2)
      else if dt ≤ 10000 then (if c + 32 > maxThr then maxThr else c + 32)
      else c
    16 ≤ res ∧ res ≤ maxThr := by
  dsimp only
  by_cases d1 : dt ≥ 250000
  · simp only [d1, ↓reduceIte]
    by_cases h : c / 2 < 16 <;> simp only [h, ↓reduceIte] <;> omega
  · by_cases d2 : dt ≥ 25000
    · simp only [d1, d2, ↓reduceIte]
      by_cases h1 : c < 32
      · simp only [h1, ↓reduceIte]; omega
      · simp only [h1, ↓reduceIte]
        by_cases h2 : c / 2 < 32 <;> simp only [h2, ↓reduceIte] <;> omega
    · by_cases d3 : dt ≤ 10000
      · simp only [d1, d2, d3, ↓reduceIte]
        by_cases h : c + 32 > maxThr <;> simp only [h, ↓reduceIte] <;> omega
      · simp only [d1, d2, d3, ↓reduceIte]
        exact ⟨hc1, hc2⟩

private theorem adapt_core_bounds (cur dt maxThr : Nat) (hlo : 16 ≤ maxThr) :
    let clamped := if cur < 16 then 16 else if cur > maxThr then maxThr else cur
    let res :=
      if dt ≥ 250000 then (if clamped / 2 < 16 then 16 else clamped / 2)
      else if dt ≥ 25000 then
        (if clamped < 32 then 16 else if clamped / 2 < 32 then 32 else clamped / 2)
      else if dt ≤ 10000 then (if clamped + 32 > maxThr then maxThr else clamped + 32)
      else clamped
    16 ≤ res ∧ res ≤ maxThr := by
  have hc : 16 ≤ (if cur < 16 then 16 else if cur > maxThr then maxThr else cur) ∧
            (if cur < 16 then 16 else if cur > maxThr then maxThr else cur) ≤ maxThr := by
    by_cases h1 : cur < 16
    · simp [h1, hlo]
    · by_cases h2 : cur > maxThr
      · simp [h1, h2, hlo]
      · simp [h1, h2]; omega
  exact adapt_clamped_bounds _ dt maxThr hc.1 hc.2 hlo

theorem yield_adapt_fast_oversub_cap (cur dt : Nat) (np hostCpus : Int)
    (hov : hostCpus ≤ 0 ∨ np > hostCpus) :
    16 ≤ yieldAdaptFastRecover cur dt np hostCpus ∧
    yieldAdaptFastRecover cur dt np hostCpus ≤ 32 := by
  unfold yieldAdaptFastRecover
  have hmax : (hostCpus > 0 && np ≤ hostCpus) = false := by
    cases hov with
    | inl h =>
      have : ¬ (hostCpus > 0) := by omega
      simp [this]
    | inr h =>
      have : ¬ (np ≤ hostCpus) := by omega
      simp [this]
  simp only [hmax, Bool.false_eq_true, ↓reduceIte]
  exact adapt_core_bounds cur dt 32 (by omega)

theorem yield_adapt_fast_bounds (cur dt : Nat) (np hostCpus : Int) :
    16 ≤ yieldAdaptFastRecover cur dt np hostCpus ∧
    yieldAdaptFastRecover cur dt np hostCpus ≤ 256 := by
  unfold yieldAdaptFastRecover
  by_cases h : (hostCpus > 0 && np ≤ hostCpus) = true
  · simp only [h, ↓reduceIte]
    exact adapt_core_bounds cur dt 256 (by omega)
  · simp only [h, Bool.false_eq_true, ↓reduceIte]
    have hb := adapt_core_bounds cur dt 32 (by omega)
    omega

private theorem inc16_le_inc32 (c m : Nat) :
    (if c + 16 > m then m else c + 16) ≤ (if c + 32 > m then m else c + 32) := by
  by_cases h1 : c + 16 > m <;> by_cases h2 : c + 32 > m <;>
  simp only [h1, h2, ↓reduceIte] <;> omega

theorem yield_adapt_fast_calm_ge_severe (cur dt : Nat) (np hostCpus : Int)
    (hdt : dt ≤ 10000) :
    yieldAdaptSevere cur dt np hostCpus ≤ yieldAdaptFastRecover cur dt np hostCpus := by
  unfold yieldAdaptSevere yieldAdaptFastRecover
  dsimp only
  have h1 : ¬ (dt ≥ 250000) := by omega
  have h2 : ¬ (dt ≥ 25000) := by omega
  simp only [h1, h2, hdt, ↓reduceIte]
  exact inc16_le_inc32 _ _

/-! ## 6. Single-Pass Key+Rest Entry Dispatch Mode -/

def keyRestDispatchMode (na nbReqOpt np dsssl smallCap mask : Int) : Nat :=
  if na < 0 || nbReqOpt < 0 || np < 2 || smallCap < 1 then 0
  else if na < nbReqOpt || nbReqOpt ≥ np - 1 then 0
  else
    let k := (na - nbReqOpt).toNat
    let nbKey := (np - 1 - nbReqOpt).toNat
    if (k ||| np.toNat) > mask.toNat || nbKey > smallCap.toNat then 0
    else if nbKey ≤ 2 && k ≥ 3 && dsssl == 0 then 2
    else 1

theorem key_rest_dispatch_mode_range (na nbReqOpt np dsssl smallCap mask : Int) :
    keyRestDispatchMode na nbReqOpt np dsssl smallCap mask ≤ 2 := by
  unfold keyRestDispatchMode
  split
  · omega
  · split
    · omega
    · simp only []
      split
      · omega
      · split <;> omega

theorem key_rest_dispatch_zp2_iff (na nbReqOpt np dsssl smallCap mask : Int) :
    keyRestDispatchMode na nbReqOpt np dsssl smallCap mask = 2 ↔
      (na ≥ 0 ∧ nbReqOpt ≥ 0 ∧ np ≥ 2 ∧ smallCap ≥ 1 ∧
       na - nbReqOpt ≥ 3 ∧
       1 ≤ np - 1 - nbReqOpt ∧ np - 1 - nbReqOpt ≤ 2 ∧
       np - 1 - nbReqOpt ≤ smallCap ∧
       ((na - nbReqOpt).toNat ||| np.toNat) ≤ mask.toNat ∧
       dsssl = 0) := by
  unfold keyRestDispatchMode
  dsimp only
  constructor
  · intro h
    split at h
    · contradiction
    · split at h
      · contradiction
      · split at h
        · contradiction
        · split at h
          · rename_i h1 h2 h3 h4
            simp only [Bool.or_eq_true, Bool.and_eq_true, decide_eq_true_eq,
                       beq_iff_eq, not_or] at h1 h2 h3 h4
            omega
          · contradiction
  · rintro ⟨hna, hnr, hnp, hsc, hk3, hnb1, hnb2, hnbsc, hor, hd⟩
    split
    · rename_i h1; simp only [Bool.or_eq_true, decide_eq_true_eq] at h1; omega
    · split
      · rename_i h2; simp only [Bool.or_eq_true, decide_eq_true_eq] at h2; omega
      · split
        · rename_i h3; simp only [Bool.or_eq_true, decide_eq_true_eq] at h3; omega
        · split
          · rfl
          · rename_i h4
            exfalso; apply h4
            simp only [Bool.and_eq_true, decide_eq_true_eq, beq_iff_eq]
            omega

/-! ## 7. Direct Tagged-Fixnum List-Length Predicates -/

def listLenTaggedStepOk (nRaw capRaw stepRaw : Nat) : Bool :=
  capRaw ≥ stepRaw && nRaw ≤ capRaw - stepRaw
def listLenTaggedFastOk (isNull : Bool) (nRaw capRaw : Nat) : Bool := isNull && nRaw ≤ capRaw

theorem list_len_tagged_step_equiv (n cap step : Nat) :
    listLenTaggedStepOk (n * 8) (cap * 8) (step * 8) = decide (cap ≥ step ∧ n + step ≤ cap) := by
  unfold listLenTaggedStepOk
  by_cases h : cap ≥ step ∧ n + step ≤ cap
  · have h1 : cap * 8 ≥ step * 8 := by omega
    have h2 : n * 8 ≤ cap * 8 - step * 8 := by omega
    simp [h, h1, h2]
  · by_cases h1 : cap * 8 ≥ step * 8
    · have h2 : ¬ (n * 8 ≤ cap * 8 - step * 8) := by omega
      simp [h, h1, h2]
    · simp [h, h1]

theorem list_len_tagged_fast_equiv (isNull : Bool) (n cap : Nat) :
    listLenTaggedFastOk isNull (n * 8) (cap * 8) = (isNull && decide (n ≤ cap)) := by
  unfold listLenTaggedFastOk
  cases isNull
  · rfl
  · by_cases h : n ≤ cap
    · have : n * 8 ≤ cap * 8 := by omega
      simp [h, this]
    · have : ¬ (n * 8 ≤ cap * 8) := by omega
      simp [h, this]

/-! ## 8. Exact 16-Lane Cache-Line SIMD Fill Decomposition -/

def vecFillChunks16 (n : Nat) : Nat := n / 16
def vecFillHasChunk8 (n : Nat) : Nat := (n / 8) % 2
def vecFillTail8 (n : Nat) : Nat := n % 8

theorem vec_fill_16_8_tail_partition (n : Nat) :
    16 * vecFillChunks16 n + 8 * vecFillHasChunk8 n + vecFillTail8 n = n := by
  unfold vecFillChunks16 vecFillHasChunk8 vecFillTail8
  omega

theorem vec_fill_448_exact_28_lines :
    vecFillChunks16 448 = 28 ∧ vecFillHasChunk8 448 = 0 ∧ vecFillTail8 448 = 0 := by
  decide

theorem vec_fill_256_exact_16_lines :
    vecFillChunks16 256 = 16 ∧ vecFillHasChunk8 256 = 0 ∧ vecFillTail8 256 = 0 := by
  decide

/-! ## 9. Zero-Shift Tagged-Mask Bucket Hash Byte Offset (Nat bitwise) -/

def ctHashByteOffNat (hash64 maskTagged tagBits : Nat) : Nat :=
  if tagBits ≥ 32 then 0 else (hash64 >>> (32 - tagBits)) &&& maskTagged

theorem ct_hash_byte_off_eq_ref_tag3 (h m : Nat) :
    ctHashByteOffNat h (m <<< 3) 3 = ((h >>> 32) &&& m) <<< 3 := by
  unfold ctHashByteOffNat
  simp only [show ¬ (3 ≥ 32) by omega, ↓reduceIte]
  apply Nat.eq_of_testBit_eq
  intro i
  simp only [Nat.testBit_and, Nat.testBit_shiftLeft, Nat.testBit_shiftRight]
  by_cases hi : i ≥ 3
  · have hsub : 32 - 3 + i = 32 + (i - 3) := by omega
    simp [hi, hsub]
  · simp [hi]

theorem ct_hash_byte_off_aligned8 (h m : Nat) :
    ctHashByteOffNat h (m <<< 3) 3 % 8 = 0 := by
  rw [ct_hash_byte_off_eq_ref_tag3]
  rw [Nat.shiftLeft_eq]
  omega

/-! ## 10. Compact Extended Mature-Skip Base Resolver & Cumulative Split Sum -/

def mskipExt2HitBase (hdr m2 m3 halfBytes : Nat) : Nat :=
  if halfBytes == 0 then 0
  else if m2 ≠ 0 && (hdr - m2) < halfBytes && m2 ≤ hdr then m2
  else if m3 ≠ 0 && (hdr - m3) < halfBytes && m3 ≤ hdr then m3
  else 0

theorem mskip_ext2_hit_base_sound (hdr m2 m3 halfBytes : Nat) :
    let r := mskipExt2HitBase hdr m2 m3 halfBytes
    r = 0 ∨ (r = m2 ∧ m2 ≠ 0 ∧ m2 ≤ hdr ∧ hdr - m2 < halfBytes) ∨
            (r = m3 ∧ m3 ≠ 0 ∧ m3 ≤ hdr ∧ hdr - m3 < halfBytes) := by
  unfold mskipExt2HitBase
  dsimp only
  split
  · left; rfl
  · split
    · rename_i h
      right; left
      simp only [Bool.and_eq_true, decide_eq_true_eq] at h
      exact ⟨rfl, h.1.1, h.2, h.1.2⟩
    · split
      · rename_i h
        right; right
        simp only [Bool.and_eq_true, decide_eq_true_eq] at h
        exact ⟨rfl, h.1.1, h.2, h.1.2⟩
      · left; rfl

theorem mskip_ext2_hit_base_zero_half (hdr m2 m3 : Nat) :
    mskipExt2HitBase hdr m2 m3 0 = 0 := by
  rfl

theorem wave82_octa_split_cumulative_lines :
    231136 + (416 + 401 + 398 + 390 + 387 + 363 + 352 + 347) = 234190 ∧
    (124 + 147 + 145 = 416) ∧
    (158 + 148 + 95  = 401) ∧
    (132 + 135 + 131 = 398) ∧
    (127 + 126 + 137 = 390) ∧
    (131 + 129 + 127 = 387) ∧
    (139 + 118 + 106 = 363) ∧
    (109 + 115 + 128 = 352) ∧
    (113 + 115 + 119 = 347) := by
  decide

end Wave82
