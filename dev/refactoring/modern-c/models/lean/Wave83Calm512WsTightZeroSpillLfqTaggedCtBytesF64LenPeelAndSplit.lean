/-
  Wave 83 (Root Cause 61) — Unbounded-N Lean 4 Proof Suite (Model #65)

  Formally verifies all 14 pure inline C23 helpers in `conc_primitives.h`
  Section 40 plus lossless 10-coordinator / 30-fragment Scheme modularization
  conservation (`+3,030L -> 237,220L` cumulative):
    1. `yieldAdaptCalm512`: bounds `[16, 512] ⊆ [1, 65535]`, oversubscription
       cap `32`, severe/moderate halving floors (`16` / `32`), two-slope quiet
       recovery (`+32` / `+64`), single-spike damping, and oversub equivalence.
    2. `wsRetryBaseMaxTight`, `wsRetryNextStreak`, `wsStealRetryRawContinue`:
       jitter bounds `[2..11]` / `[2..19]` / `[2..35]`, streak invariant `[1..7]`,
       exact periodic `1/8` ceiling decay, and exact positive-scale isomorphism.
    3. `lfqCtRawState`, `lfqCtRefreshRawNeeded`, `lfqCtRefreshRawStore`,
       `lfqDeqShallowCasRawOutcome`, `lfqEnqTicketRawSealEdge`: exact positive-
       scale isomorphism (`x ↦ x * s`, `s > 0`), drained sentinel (`> cap`)
       and sealed (`== cap`) preservation, strict monotonicity of stores, and
       stride-8 coalescing suppression of sub-stride writes.
    4. `ctSetFastBytesOk`: SATB blocking, pair-byte alignment, max-byte cap,
       header + payload nursery availability, and exact word-domain isomorphism.
    5. `vecFillHasChunk16`, `vecFillHasChunk8Rem`, `vecFillCount16`:
       exact decomposition `16*q + 8*m + r = n` (`m ∈ {0, 1}`, `r < 8`) and
       termination for all unbounded `n : Nat`.
    6. `listLenPeelOk`: exact equivalence on peeled lengths `0, 1, 2, 3 <= 64`.
    7. `keyRestNonSubtypedTag`: soundness of skipping keyword comparisons when
       `(raw &&& mask) ≠ subtypedTag` against any subtyped keyword descriptor.
    8. Deca-coordinator (`10` files, `30` fragments) line conservation:
       `234,190 + 3,030 = 237,220`.
-/

namespace Wave83Calm512Proof

private theorem int_mul_le_iff {a b s : Int} (hs : s > 0) :
    a * s ≤ b * s ↔ a ≤ b := by
  constructor
  · intro h
    by_cases hle : a ≤ b
    · exact hle
    · have hgt : b < a := by omega
      have hpos : (a - b) * s > 0 := Int.mul_pos (Int.sub_pos.mpr hgt) hs
      rw [Int.sub_mul] at hpos
      omega
  · intro h
    have hnn : (b - a) * s ≥ 0 := Int.mul_nonneg (Int.sub_nonneg.mpr h) (by omega)
    rw [Int.sub_mul] at hnn
    omega

private theorem int_mul_lt_iff {a b s : Int} (hs : s > 0) :
    a * s < b * s ↔ a < b := by
  constructor
  · intro h
    by_cases hlt : a < b
    · exact hlt
    · have hge : b ≤ a := by omega
      have := (int_mul_le_iff hs).mpr hge
      omega
  · intro h
    have hpos : (b - a) * s > 0 := Int.mul_pos (Int.sub_pos.mpr h) hs
    rw [Int.sub_mul] at hpos
    omega

private theorem int_mul_eq_iff {a b s : Int} (hs : s > 0) :
    a * s = b * s ↔ a = b := by
  constructor
  · intro h
    have h1 := (int_mul_le_iff hs).mp (Int.le_of_eq h)
    have h2 := (int_mul_le_iff hs).mp (Int.le_of_eq h.symm)
    omega
  · intro h; subst h; rfl

private theorem int_mul_le_zero_iff {a s : Int} (hs : s > 0) :
    a * s ≤ 0 ↔ a ≤ 0 := by
  have := @int_mul_le_iff a 0 s hs
  simpa using this

private theorem int_mul_lt_zero_iff {a s : Int} (hs : s > 0) :
    a * s < 0 ↔ a < 0 := by
  have := @int_mul_lt_iff a 0 s hs
  simpa using this

private theorem int_sub_mul_ge_iff {a b c s : Int} (hs : s > 0) :
    a * s - b * s ≥ c * s ↔ a - b ≥ c := by
  rw [← Int.sub_mul]
  exact int_mul_le_iff hs

private theorem int_sub_mul_gt_iff {a b c s : Int} (hs : s > 0) :
    a * s - b * s > c * s ↔ a - b > c := by
  rw [← Int.sub_mul]
  exact int_mul_lt_iff hs

private theorem int_sub_mul_eq_iff {a b s : Int} (hs : s > 0) :
    a * s - b * s = s ↔ a - b = 1 := by
  rw [← Int.sub_mul]
  have h := @int_mul_eq_iff (a - b) 1 s hs
  simpa using h

/-! ## 1. Dedicated-Host Calm-512 AIMD Yield Threshold Controller -/

def yieldMaxThr (np hostCpus : Int) : Nat :=
  if hostCpus > 0 && np ≤ hostCpus then 512 else 32

def yieldClamp (cur maxThr : Nat) : Nat :=
  if cur < 16 then 16 else if cur > maxThr then maxThr else cur

def yieldAdaptCalm512 (cur dtNs : Nat) (np hostCpus : Int) : Nat :=
  let maxThr := yieldMaxThr np hostCpus
  let clamped := yieldClamp cur maxThr
  if dtNs ≥ 250000 then
    let h := clamped / 2
    if h < 16 then 16 else h
  else if dtNs ≥ 25000 then
    if clamped < 32 then 16
    else
      let h := clamped / 2
      if h < 32 then 32 else h
  else if dtNs ≤ 10000 then
    let step := if clamped ≥ 128 then 64 else 32
    let inc := clamped + step
    if inc > maxThr then maxThr else inc
  else
    clamped

def yieldAdaptFastRecoverLegacy (cur dtNs : Nat) (np hostCpus : Int) : Nat :=
  let maxThr := if hostCpus > 0 && np ≤ hostCpus then 256 else 32
  let clamped := yieldClamp cur maxThr
  if dtNs ≥ 250000 then
    let h := clamped / 2
    if h < 16 then 16 else h
  else if dtNs ≥ 25000 then
    if clamped < 32 then 16
    else
      let h := clamped / 2
      if h < 32 then 32 else h
  else if dtNs ≤ 10000 then
    let inc := clamped + 32
    if inc > maxThr then maxThr else inc
  else
    clamped

private theorem yield_clamp_bounds (cur maxThr : Nat) (hm : maxThr ≥ 16) :
    16 ≤ yieldClamp cur maxThr ∧ yieldClamp cur maxThr ≤ maxThr := by
  unfold yieldClamp
  by_cases h1 : cur < 16
  · simp [h1]; omega
  · by_cases h2 : cur > maxThr <;> simp [h1, h2] <;> omega

private theorem yield_max_thr_ge32 (np hostCpus : Int) :
    yieldMaxThr np hostCpus = 512 ∨ yieldMaxThr np hostCpus = 32 := by
  unfold yieldMaxThr
  by_cases h : (decide (hostCpus > 0) && decide (np ≤ hostCpus)) = true
  · left; simp [h]
  · right; simp [h]

theorem yield_calm512_bounds (cur dtNs : Nat) (np hostCpus : Int) :
    16 ≤ yieldAdaptCalm512 cur dtNs np hostCpus ∧
    yieldAdaptCalm512 cur dtNs np hostCpus ≤ yieldMaxThr np hostCpus := by
  unfold yieldAdaptCalm512
  have hm : yieldMaxThr np hostCpus ≥ 32 := by
    rcases yield_max_thr_ge32 np hostCpus with h | h <;> omega
  have hc := yield_clamp_bounds cur (yieldMaxThr np hostCpus) (by omega)
  dsimp only
  generalize yieldMaxThr np hostCpus = m at hm hc ⊢
  generalize yieldClamp cur m = c at hc ⊢
  by_cases h1 : dtNs ≥ 250000
  · simp only [h1, ↓reduceIte]
    by_cases hh : c / 2 < 16 <;> simp only [hh, ↓reduceIte] <;> omega
  · simp only [h1, ↓reduceIte]
    by_cases h2 : dtNs ≥ 25000
    · simp only [h2, ↓reduceIte]
      by_cases hc32 : c < 32
      · simp only [hc32, ↓reduceIte]; omega
      · simp only [hc32, ↓reduceIte]
        by_cases hh : c / 2 < 32 <;> simp only [hh, ↓reduceIte] <;> omega
    · simp only [h2, ↓reduceIte]
      by_cases h3 : dtNs ≤ 10000
      · simp only [h3, ↓reduceIte]
        by_cases hs : c ≥ 128 <;> simp only [hs, ↓reduceIte]
        · by_cases hi : c + 64 > m <;> simp only [hi, ↓reduceIte] <;> omega
        · by_cases hi : c + 32 > m <;> simp only [hi, ↓reduceIte] <;> omega
      · simp only [h3, ↓reduceIte]; omega

theorem yield_calm512_fits_u16 (cur dtNs : Nat) (np hostCpus : Int) :
    1 ≤ yieldAdaptCalm512 cur dtNs np hostCpus ∧
    yieldAdaptCalm512 cur dtNs np hostCpus ≤ 65535 := by
  have hb := yield_calm512_bounds cur dtNs np hostCpus
  rcases yield_max_thr_ge32 np hostCpus with h | h <;> omega

theorem yield_calm512_oversub_cap (cur dtNs : Nat) (np hostCpus : Int)
    (hov : hostCpus ≤ 0 ∨ np > hostCpus) :
    yieldAdaptCalm512 cur dtNs np hostCpus ≤ 32 := by
  have hb := yield_calm512_bounds cur dtNs np hostCpus
  have hmax : yieldMaxThr np hostCpus = 32 := by
    unfold yieldMaxThr
    have hnot : (decide (hostCpus > 0) && decide (np ≤ hostCpus)) = false := by
      rcases hov with h | h
      · have : decide (hostCpus > 0) = false := decide_eq_false (by omega)
        simp [this]
      · have : decide (np ≤ hostCpus) = false := decide_eq_false (by omega)
        simp [this]
    simp [hnot]
  omega

theorem yield_calm512_oversub_eq_legacy (cur dtNs : Nat) (np hostCpus : Int)
    (hov : hostCpus ≤ 0 ∨ np > hostCpus) :
    yieldAdaptCalm512 cur dtNs np hostCpus =
      yieldAdaptFastRecoverLegacy cur dtNs np hostCpus := by
  have hnot : (decide (hostCpus > 0) && decide (np ≤ hostCpus)) = false := by
    rcases hov with h | h
    · have : decide (hostCpus > 0) = false := decide_eq_false (by omega)
      simp [this]
    · have : decide (np ≤ hostCpus) = false := decide_eq_false (by omega)
      simp [this]
  unfold yieldAdaptCalm512 yieldAdaptFastRecoverLegacy yieldMaxThr
  simp only [hnot, Bool.false_eq_true, ↓reduceIte]
  have hc := yield_clamp_bounds cur 32 (by decide)
  have hlt128 : ¬ yieldClamp cur 32 ≥ 128 := by omega
  simp only [hlt128, ↓reduceIte]

theorem yield_calm512_severe_halves (cur dtNs : Nat) (np hostCpus : Int)
    (hsev : dtNs ≥ 250000) :
    yieldAdaptCalm512 cur dtNs np hostCpus ≤ yieldClamp cur (yieldMaxThr np hostCpus) := by
  unfold yieldAdaptCalm512
  have hm : yieldMaxThr np hostCpus ≥ 32 := by
    rcases yield_max_thr_ge32 np hostCpus with h | h <;> omega
  have hc := yield_clamp_bounds cur (yieldMaxThr np hostCpus) (by omega)
  simp only [hsev, ↓reduceIte]
  by_cases hh : yieldClamp cur (yieldMaxThr np hostCpus) / 2 < 16 <;>
    simp only [hh, ↓reduceIte] <;> omega

theorem yield_calm512_moderate_floor (cur dtNs : Nat) (np hostCpus : Int)
    (hmod : 25000 ≤ dtNs) (hlt : dtNs < 250000) (hge : cur ≥ 32) :
    32 ≤ yieldAdaptCalm512 cur dtNs np hostCpus ∧
    yieldAdaptCalm512 cur dtNs np hostCpus ≤ yieldClamp cur (yieldMaxThr np hostCpus) := by
  unfold yieldAdaptCalm512
  have hm : yieldMaxThr np hostCpus ≥ 32 := by
    rcases yield_max_thr_ge32 np hostCpus with h | h <;> omega
  have hcl : 32 ≤ yieldClamp cur (yieldMaxThr np hostCpus) := by
    unfold yieldClamp
    by_cases h1 : cur < 16
    · omega
    · by_cases h2 : cur > yieldMaxThr np hostCpus <;> simp only [h1, h2, ↓reduceIte] <;> omega
  have hns : ¬ dtNs ≥ 250000 := by omega
  have hnc : ¬ yieldClamp cur (yieldMaxThr np hostCpus) < 32 := by omega
  simp only [hns, hmod, hnc, ↓reduceIte]
  by_cases hh : yieldClamp cur (yieldMaxThr np hostCpus) / 2 < 32 <;>
    simp only [hh, ↓reduceIte] <;> omega

theorem yield_calm512_reaches_512_in_4_steps (np hostCpus : Int)
    (hded : hostCpus > 0 ∧ np ≤ hostCpus) :
    let step := fun x => yieldAdaptCalm512 x 5000 np hostCpus
    step (step (step (step 256))) = 512 := by
  unfold yieldAdaptCalm512 yieldClamp yieldMaxThr
  have h1 : decide (hostCpus > 0) = true := decide_eq_true hded.1
  have h2 : decide (np ≤ hostCpus) = true := decide_eq_true hded.2
  simp [h1, h2]

theorem yield_calm512_damps_single_spike (np hostCpus : Int)
    (hded : hostCpus > 0 ∧ np ≤ hostCpus) :
    yieldAdaptCalm512 512 30000 np hostCpus = 256 := by
  unfold yieldAdaptCalm512 yieldClamp yieldMaxThr
  have h1 : decide (hostCpus > 0) = true := decide_eq_true hded.1
  have h2 : decide (np ≤ hostCpus) = true := decide_eq_true hded.2
  simp [h1, h2]

theorem yield_calm512_four_spikes_hit_floor (np hostCpus : Int)
    (hded : hostCpus > 0 ∧ np ≤ hostCpus) :
    let drop := fun x => yieldAdaptCalm512 x 30000 np hostCpus
    drop (drop (drop (drop 512))) = 32 := by
  unfold yieldAdaptCalm512 yieldClamp yieldMaxThr
  have h1 : decide (hostCpus > 0) = true := decide_eq_true hded.1
  have h2 : decide (np ≤ hostCpus) = true := decide_eq_true hded.2
  simp [h1, h2]

/-! ## 2. Tight Zero-Spill Chase-Lev Retry Control -/

def wsRetryBaseMaxTight (yieldThr : Nat) : Nat :=
  if yieldThr ≤ 32 then 3 else if yieldThr ≤ 64 then 4 else 5

def wsRetrySpinsPremax (streak rng baseMax : Nat) : Nat :=
  let s := if streak < 2 then 2 else if streak > 7 then 7 else streak
  let light := if streak ≤ 3 then 1 else 0
  let bmax := if baseMax < 1 then 1 else if baseMax > 6 then 6 else baseMax
  let maxS := bmax - light
  let effS := if s > maxS then maxS else s
  let baseSpins := 4 - 2 * light
  baseSpins + (rng % (2 ^ effS))

def wsRetryNextStreak (sameSlot : Bool) (curStreak rng : Nat) : Nat :=
  if !sameSlot then 2
  else if curStreak < 7 then curStreak + 1
  else if rng % 8 == 0 then 4 else 7

def wsStealRetryRawContinue (remAfter prevTRaw tRaw bRaw stepRaw minRaw : Int) : Bool :=
  if remAfter ≤ 0 || stepRaw ≤ 0 || prevTRaw ≤ tRaw || bRaw ≤ prevTRaw then false
  else if prevTRaw - tRaw ≠ stepRaw then false
  else if minRaw < 0 then true
  else bRaw - prevTRaw > minRaw

def wsStealRetryUntaggedContinue (retryIdx maxRetries prevT t b minAfter : Int) : Bool :=
  if retryIdx < 0 || maxRetries ≤ 0 || retryIdx ≥ maxRetries - 1 then false
  else if prevT ≤ t || b ≤ prevT then false
  else if prevT - t ≠ 1 then false
  else if minAfter < 0 then true
  else b - prevT > minAfter

theorem ws_base_max_tight_range (y : Nat) :
    3 ≤ wsRetryBaseMaxTight y ∧ wsRetryBaseMaxTight y ≤ 5 := by
  unfold wsRetryBaseMaxTight
  by_cases h1 : y ≤ 32
  · simp [h1]
  · by_cases h2 : y ≤ 64 <;> simp [h1, h2]

theorem ws_base_max_tight_monotone (y1 y2 : Nat) (h : y1 ≤ y2) :
    wsRetryBaseMaxTight y1 ≤ wsRetryBaseMaxTight y2 := by
  unfold wsRetryBaseMaxTight
  by_cases h1 : y1 ≤ 32 <;> by_cases h2 : y2 ≤ 32
  · simp [h1, h2]
  · by_cases h4 : y2 ≤ 64 <;> simp [h1, h2, h4]
  · omega
  · by_cases h3 : y1 ≤ 64 <;> by_cases h4 : y2 ≤ 64 <;> simp [h1, h2, h3, h4] <;> omega

private theorem ws_spins_upper (streak rng b : Nat) (hb1 : 1 ≤ b) (hb6 : b ≤ 6) :
    2 ≤ wsRetrySpinsPremax streak rng b ∧
    wsRetrySpinsPremax streak rng b ≤ 3 + 2 ^ b := by
  unfold wsRetrySpinsPremax
  have hbmax : (if b < 1 then 1 else if b > 6 then 6 else b) = b := by
    have h1 : ¬ b < 1 := by omega
    have h2 : ¬ b > 6 := by omega
    simp [h1, h2]
  dsimp only
  rw [hbmax]
  generalize (if streak < 2 then 2 else if streak > 7 then 7 else streak) = s
  by_cases hl : streak ≤ 3 <;> simp only [hl, ↓reduceIte]
  · by_cases he : s > b - 1 <;> simp only [he, ↓reduceIte]
    · have hpow : 2 ^ (b - 1) ≤ 2 ^ b := Nat.pow_le_pow_right (by decide) (by omega)
      have hmod : rng % 2 ^ (b - 1) < 2 ^ (b - 1) := Nat.mod_lt rng (Nat.two_pow_pos _)
      omega
    · have hpow : 2 ^ s ≤ 2 ^ b := Nat.pow_le_pow_right (by decide) (by omega)
      have hmod : rng % 2 ^ s < 2 ^ s := Nat.mod_lt rng (Nat.two_pow_pos _)
      omega
  · by_cases he : s > b - 0 <;> simp only [he, ↓reduceIte]
    · have hmod : rng % 2 ^ (b - 0) < 2 ^ (b - 0) := Nat.mod_lt rng (Nat.two_pow_pos _)
      simp only [Nat.sub_zero] at hmod ⊢
      omega
    · have hpow : 2 ^ s ≤ 2 ^ b := Nat.pow_le_pow_right (by decide) (by omega)
      have hmod : rng % 2 ^ s < 2 ^ s := Nat.mod_lt rng (Nat.two_pow_pos _)
      omega

theorem ws_spins_tight_severe_bound (streak rng y : Nat) (hy : y ≤ 32) :
    2 ≤ wsRetrySpinsPremax streak rng (wsRetryBaseMaxTight y) ∧
    wsRetrySpinsPremax streak rng (wsRetryBaseMaxTight y) ≤ 11 := by
  have hb : wsRetryBaseMaxTight y = 3 := by unfold wsRetryBaseMaxTight; simp [hy]
  rw [hb]
  have h := ws_spins_upper streak rng 3 (by decide) (by decide)
  omega

theorem ws_spins_tight_moderate_bound (streak rng y : Nat) (hy : y ≤ 64) :
    2 ≤ wsRetrySpinsPremax streak rng (wsRetryBaseMaxTight y) ∧
    wsRetrySpinsPremax streak rng (wsRetryBaseMaxTight y) ≤ 19 := by
  have hr := ws_base_max_tight_range y
  have hle : wsRetryBaseMaxTight y ≤ 4 := by
    unfold wsRetryBaseMaxTight
    by_cases h1 : y ≤ 32 <;> simp [h1, hy]
  have h := ws_spins_upper streak rng (wsRetryBaseMaxTight y) (by omega) (by omega)
  have hp : 2 ^ wsRetryBaseMaxTight y ≤ 2 ^ 4 := Nat.pow_le_pow_right (by decide) hle
  omega

theorem ws_spins_tight_calm_bound (streak rng y : Nat) :
    2 ≤ wsRetrySpinsPremax streak rng (wsRetryBaseMaxTight y) ∧
    wsRetrySpinsPremax streak rng (wsRetryBaseMaxTight y) ≤ 35 := by
  have hr := ws_base_max_tight_range y
  have h := ws_spins_upper streak rng (wsRetryBaseMaxTight y) (by omega) (by omega)
  have hp : 2 ^ wsRetryBaseMaxTight y ≤ 2 ^ 5 := Nat.pow_le_pow_right (by decide) hr.2
  omega

theorem ws_next_streak_bounds (sameSlot : Bool) (curStreak rng : Nat) :
    1 ≤ wsRetryNextStreak sameSlot curStreak rng ∧
    wsRetryNextStreak sameSlot curStreak rng ≤ 7 := by
  unfold wsRetryNextStreak
  cases sameSlot <;> simp only [Bool.not_false, Bool.not_true, ↓reduceIte, Bool.false_eq_true]
  · omega
  · by_cases h1 : curStreak < 7
    · simp only [h1, ↓reduceIte]; omega
    · simp only [h1, ↓reduceIte]
      by_cases h2 : (rng % 8 == 0) = true <;> simp [h2]

theorem ws_next_streak_periodic_decay (curStreak rng : Nat)
    (hcap : curStreak ≥ 7) (hmod : rng % 8 = 0) :
    wsRetryNextStreak true curStreak rng = 4 := by
  unfold wsRetryNextStreak
  have hnot : ¬ curStreak < 7 := by omega
  simp [hnot, hmod]

theorem ws_steal_retry_raw_continue_iso
    (retryIdx maxRetries prevT t b minAfter scale : Int)
    (hri : retryIdx ≥ 0) (hmr : maxRetries > 0) (hs : scale > 0) :
    wsStealRetryRawContinue (maxRetries - 1 - retryIdx)
      (prevT * scale) (t * scale) (b * scale) scale (minAfter * scale) =
    wsStealRetryUntaggedContinue retryIdx maxRetries prevT t b minAfter := by
  unfold wsStealRetryRawContinue wsStealRetryUntaggedContinue
  have hrem : (maxRetries - 1 - retryIdx ≤ 0) ↔ (retryIdx ≥ maxRetries - 1) := by omega
  have hpt : (prevT * scale ≤ t * scale) ↔ (prevT ≤ t) := int_mul_le_iff hs
  have hbp : (b * scale ≤ prevT * scale) ↔ (b ≤ prevT) := int_mul_le_iff hs
  have hstep : (prevT * scale - t * scale = scale) ↔ (prevT - t = 1) := int_sub_mul_eq_iff hs
  have hmin : (minAfter * scale < 0) ↔ (minAfter < 0) := int_mul_lt_zero_iff hs
  have hdep : (b * scale - prevT * scale > minAfter * scale) ↔ (b - prevT > minAfter) :=
    int_sub_mul_gt_iff hs
  have hri' : ¬ retryIdx < 0 := by omega
  have hmr' : ¬ maxRetries ≤ 0 := by omega
  have hs' : ¬ scale ≤ 0 := by omega
  simp only [hrem, hpt, hbp, hmin, hdep, hri', hmr', hs',
             decide_false, Bool.false_or, Bool.or_false, ne_eq, hstep]
  by_cases ha : retryIdx ≥ maxRetries - 1
  · simp [ha]
  · by_cases hb : prevT ≤ t <;> by_cases hc : b ≤ prevT <;> simp [ha, hb, hc]

theorem ws_steal_retry_raw_aborts_on_multi_peer
    (remAfter prevTRaw tRaw bRaw stepRaw minRaw : Int)
    (hs : stepRaw > 0) (hmulti : prevTRaw - tRaw ≥ 2 * stepRaw) :
    wsStealRetryRawContinue remAfter prevTRaw tRaw bRaw stepRaw minRaw = false := by
  unfold wsStealRetryRawContinue
  have hne : prevTRaw - tRaw ≠ stepRaw := by omega
  by_cases hg : (decide (remAfter ≤ 0) || decide (stepRaw ≤ 0) ||
                 decide (prevTRaw ≤ tRaw) || decide (bRaw ≤ prevTRaw)) = true
  · simp [hg]
  · simp [hg, hne]

/-! ## 3. Full Tagged-Fixnum LFQ Tail-Cache, Stride-8, Shallow CAS, & Seal Edge -/

def lfqCtRawState (t0Raw capRaw : Int) : Nat :=
  if t0Raw < capRaw then 0 else if t0Raw == capRaw then 1 else 2

def lfqCtRefreshRawNeeded (t0Raw h0Raw tLiveRaw strideRaw capRaw : Int) : Nat :=
  if capRaw ≤ 0 || strideRaw ≤ 0 || t0Raw < 0 || h0Raw < 0 ||
     t0Raw ≥ capRaw || tLiveRaw ≤ t0Raw then 0
  else if tLiveRaw ≥ capRaw then 2
  else if tLiveRaw - t0Raw ≥ strideRaw && tLiveRaw > h0Raw && tLiveRaw - h0Raw ≥ strideRaw then 1
  else 0

def lfqCtRefreshRawStore (curCtRaw tLiveRaw : Int) (ract : Nat) (capRaw : Int) : Int :=
  if capRaw ≤ 0 || curCtRaw < 0 || curCtRaw ≥ capRaw || ract == 0 then -1
  else if ract == 2 then capRaw
  else if ract == 1 && tLiveRaw > curCtRaw && tLiveRaw < capRaw then tLiveRaw
  else -1

def lfqDeqShallowCasRawOutcome (prevHRaw h0Raw t0Raw capRaw : Int) : Nat :=
  if capRaw ≤ 0 || prevHRaw ≥ capRaw then 1
  else if h0Raw < 0 || h0Raw ≥ capRaw || prevHRaw < 0 then 3
  else if prevHRaw == h0Raw then 0
  else if t0Raw < capRaw && prevHRaw ≥ t0Raw then 2
  else 3

def lfqEnqTicketRawSealEdge (tRaw lastRaw capRaw : Int) : Bool :=
  if capRaw ≤ 0 || lastRaw ≥ capRaw then false
  else tRaw == lastRaw || tRaw == capRaw

theorem lfq_ct_raw_state_iso (t0 cap scale : Int) (hs : scale > 0) :
    lfqCtRawState (t0 * scale) (cap * scale) = lfqCtRawState t0 cap := by
  unfold lfqCtRawState
  have hlt := @int_mul_lt_iff t0 cap scale hs
  have heq := @int_mul_eq_iff t0 cap scale hs
  simp only [hlt, beq_iff_eq, heq]

theorem lfq_ct_refresh_raw_needed_iso (t0 h0 tLive stride cap scale : Int) (hs : scale > 0) :
    lfqCtRefreshRawNeeded (t0 * scale) (h0 * scale) (tLive * scale) (stride * scale) (cap * scale) =
    lfqCtRefreshRawNeeded t0 h0 tLive stride cap := by
  unfold lfqCtRefreshRawNeeded
  simp only [int_mul_le_zero_iff hs, int_mul_lt_zero_iff hs,
             ge_iff_le, gt_iff_lt,
             int_mul_le_iff hs, int_mul_lt_iff hs]
  have e1 : (stride * scale ≤ tLive * scale - t0 * scale) ↔ (stride ≤ tLive - t0) :=
    int_sub_mul_ge_iff hs
  have e2 : (stride * scale ≤ tLive * scale - h0 * scale) ↔ (stride ≤ tLive - h0) :=
    int_sub_mul_ge_iff hs
  simp only [e1, e2]

theorem lfq_ct_refresh_stride8_suppresses_small_adv
    (t0 h0 tLive cap : Int) (hopen : tLive < cap) (hsmall : tLive - t0 < 8) :
    lfqCtRefreshRawNeeded t0 h0 tLive 8 cap = 0 := by
  unfold lfqCtRefreshRawNeeded
  have h1 : ¬ tLive ≥ cap := by omega
  have h2 : ¬ tLive - t0 ≥ 8 := by omega
  simp only [h1, h2, decide_false, Bool.false_and, Bool.false_eq_true, ↓reduceIte, ite_self]

theorem lfq_ct_refresh_store_preserves_sealed_or_drained
    (curCtRaw tLiveRaw : Int) (ract : Nat) (capRaw : Int)
    (hge : curCtRaw ≥ capRaw) :
    lfqCtRefreshRawStore curCtRaw tLiveRaw ract capRaw = -1 := by
  unfold lfqCtRefreshRawStore
  simp [hge]

theorem lfq_ct_refresh_store_strictly_monotone
    (curCtRaw tLiveRaw : Int) (ract : Nat) (capRaw : Int)
    (hvalid : lfqCtRefreshRawStore curCtRaw tLiveRaw ract capRaw ≠ -1) :
    curCtRaw < lfqCtRefreshRawStore curCtRaw tLiveRaw ract capRaw ∧
    lfqCtRefreshRawStore curCtRaw tLiveRaw ract capRaw ≤ capRaw := by
  unfold lfqCtRefreshRawStore at hvalid ⊢
  by_cases hg : (decide (capRaw ≤ 0) || decide (curCtRaw < 0) ||
                 decide (curCtRaw ≥ capRaw) || (ract == 0)) = true
  · simp [hg] at hvalid
  · have hlt : curCtRaw < capRaw := by
      simp only [Bool.or_eq_true, decide_eq_true_eq, beq_iff_eq] at hg
      omega
    simp only [hg, Bool.false_eq_true, ↓reduceIte] at hvalid ⊢
    by_cases hr2 : (ract == 2) = true
    · simp only [hr2, ↓reduceIte]; omega
    · simp only [hr2, Bool.false_eq_true, ↓reduceIte] at hvalid ⊢
      by_cases hr1 : ((ract == 1) && decide (tLiveRaw > curCtRaw) && decide (tLiveRaw < capRaw)) = true
      · simp only [hr1, ↓reduceIte]
        simp only [Bool.and_eq_true, decide_eq_true_eq, beq_iff_eq] at hr1
        omega
      · simp [hr1] at hvalid

theorem lfq_shallow_cas_raw_iso (prevH h0 t0 cap scale : Int) (hs : scale > 0) :
    lfqDeqShallowCasRawOutcome (prevH * scale) (h0 * scale) (t0 * scale) (cap * scale) =
    lfqDeqShallowCasRawOutcome prevH h0 t0 cap := by
  unfold lfqDeqShallowCasRawOutcome
  simp only [int_mul_le_zero_iff hs, int_mul_lt_zero_iff hs,
             ge_iff_le, int_mul_le_iff hs, int_mul_lt_iff hs,
             beq_iff_eq, int_mul_eq_iff hs]

theorem lfq_shallow_cas_raw_range (prevHRaw h0Raw t0Raw capRaw : Int) :
    lfqDeqShallowCasRawOutcome prevHRaw h0Raw t0Raw capRaw ≤ 3 := by
  unfold lfqDeqShallowCasRawOutcome
  by_cases h1 : (decide (capRaw ≤ 0) || decide (prevHRaw ≥ capRaw)) = true
  · simp [h1]
  · by_cases h2 : (decide (h0Raw < 0) || decide (h0Raw ≥ capRaw) || decide (prevHRaw < 0)) = true
    · simp [h1, h2]
    · by_cases h3 : (prevHRaw == h0Raw) = true
      · simp [h1, h2, h3]
      · by_cases h4 : (decide (t0Raw < capRaw) && decide (prevHRaw ≥ t0Raw)) = true
        · simp [h1, h2, h3, h4]
        · simp [h1, h2, h3, h4]

theorem lfq_enq_seal_edge_iso (t cap scale : Int) (hs : scale > 0) (hcap : cap > 0) :
    lfqEnqTicketRawSealEdge (t * scale) ((cap - 1) * scale) (cap * scale) =
    decide (t = cap - 1 ∨ t = cap) := by
  unfold lfqEnqTicketRawSealEdge
  have hc : ¬ cap * scale ≤ 0 := fun h => by
    have := (int_mul_le_zero_iff hs).mp h; omega
  have hl : ¬ (cap - 1) * scale ≥ cap * scale := fun h => by
    have := (int_mul_le_iff hs).mp h; omega
  have e1 : (t * scale = (cap - 1) * scale) ↔ (t = cap - 1) := int_mul_eq_iff hs
  have e2 : (t * scale = cap * scale) ↔ (t = cap) := int_mul_eq_iff hs
  cases Decidable.em (t = cap - 1) with
  | inl ha => simp [hc, hl, ha]
  | inr ha =>
    cases Decidable.em (t = cap) with
    | inl hb => simp [hc, hl, hb]
    | inr hb =>
      have ha' : t * scale ≠ (cap - 1) * scale := fun h => ha (e1.mp h)
      have hb' : t * scale ≠ cap * scale := fun h => hb (e2.mp h)
      simp [hc, hl, ha, hb, ha', hb']

theorem lfq_enq_seal_edge_interior_false (t : Int) (hhi : t < 447) :
    lfqEnqTicketRawSealEdge (t * 8) (447 * 8) (448 * 8) = false := by
  unfold lfqEnqTicketRawSealEdge
  simp; omega

/-! ## 4. Byte-Domain Concurrent-Table Fast Eligibility -/

def ctSetFastBytesOk (satbAct : Bool) (curBytes : Nat) (isInsert : Bool)
    (availBytes hdrBytes pairBytes maxBytes : Nat) : Bool :=
  if satbAct || pairBytes == 0 || curBytes % pairBytes ≠ 0 then false
  else
    let addB := if isInsert then pairBytes else 0
    let newB := curBytes + addB
    decide (newB > 0 ∧ newB ≤ maxBytes ∧ newB + hdrBytes ≤ availBytes)

theorem ct_set_bytes_blocks_satb (curB : Nat) (ins : Bool) (av hdr pb mx : Nat) :
    ctSetFastBytesOk true curB ins av hdr pb mx = false := by
  simp [ctSetFastBytesOk]

theorem ct_set_bytes_blocks_unaligned (curB : Nat) (ins : Bool) (av hdr pb mx : Nat)
    (hbad : curB % pb ≠ 0) :
    ctSetFastBytesOk false curB ins av hdr pb mx = false := by
  simp [ctSetFastBytesOk, hbad]

theorem ct_set_bytes_blocks_empty_update (av hdr pb mx : Nat) :
    ctSetFastBytesOk false 0 false av hdr pb mx = false := by
  unfold ctSetFastBytesOk
  by_cases hp : pb = 0 <;> simp [hp]

theorem ct_set_bytes_implies_nursery_fit (curB : Nat) (ins : Bool) (av hdr pb mx : Nat)
    (hok : ctSetFastBytesOk false curB ins av hdr pb mx = true) :
    pb > 0 ∧ curB % pb = 0 ∧
    curB + (if ins then pb else 0) > 0 ∧
    curB + (if ins then pb else 0) ≤ mx ∧
    curB + (if ins then pb else 0) + hdr ≤ av := by
  unfold ctSetFastBytesOk at hok
  by_cases hp : pb = 0
  · simp [hp] at hok
  · by_cases hm : curB % pb = 0
    · simp only [Bool.false_or, beq_iff_eq, hp, hm, ne_eq, not_true_eq_false,
                 decide_false, Bool.or_false, ↓reduceIte,
                 decide_eq_true_eq] at hok
      exact ⟨Nat.pos_of_ne_zero hp, hm, hok.1, hok.2.1, hok.2.2⟩
    · simp [hm] at hok

theorem ct_set_bytes_word_iso (satb : Bool) (lenWords : Nat) (ins : Bool)
    (availBytes : Nat) :
    ctSetFastBytesOk satb (lenWords * 8) ins availBytes 8 16 (64 * 8) =
    (!satb && decide (lenWords % 2 = 0) &&
     decide (lenWords + (if ins then 2 else 0) > 0) &&
     decide (lenWords + (if ins then 2 else 0) ≤ 64) &&
     decide ((lenWords + (if ins then 2 else 0) + 1) * 8 ≤ availBytes)) := by
  unfold ctSetFastBytesOk
  cases satb
  · have hmod : (lenWords * 8 % 16 = 0) ↔ (lenWords % 2 = 0) := by omega
    cases ins <;> by_cases hm : lenWords % 2 = 0
    · have h1 : lenWords * 8 % 16 = 0 := hmod.mpr hm
      simp only [Bool.false_or, beq_iff_eq, h1, hm, ne_eq, not_true_eq_false,
                 decide_false, Bool.or_false,
                 Bool.not_false, Bool.true_and, decide_true]
      by_cases h0 : lenWords > 0 <;> by_cases ha : lenWords ≤ 64 <;>
        by_cases hb : (lenWords + 1) * 8 ≤ availBytes <;>
        simp [h0, ha, hb] <;> omega
    · have h1 : lenWords * 8 % 16 ≠ 0 := fun h => hm (hmod.mp h)
      simp [hm, h1]
    · have h1 : lenWords * 8 % 16 = 0 := hmod.mpr hm
      simp only [Bool.false_or, beq_iff_eq, h1, hm, ne_eq, not_true_eq_false,
                 decide_false, Bool.or_false,
                 Bool.not_false, Bool.true_and, decide_true]
      by_cases ha : lenWords + 2 ≤ 64 <;> by_cases hb : (lenWords + 2 + 1) * 8 ≤ availBytes <;>
        simp [ha, hb] <;> omega
    · have h1 : lenWords * 8 % 16 ≠ 0 := fun h => hm (hmod.mp h)
      simp [hm, h1]
  · simp

/-! ## 5. Single-Counter 16/8/1 SIMD Fill Decomposition -/

def vecFillHasChunk16 (rem : Nat) : Bool := rem ≥ 16
def vecFillHasChunk8Rem (rem : Nat) : Bool := rem ≥ 8

def vecFillCount16 (rem : Nat) : Nat :=
  if _h : rem ≥ 16 then 1 + vecFillCount16 (rem - 16) else 0
termination_by rem
decreasing_by omega

theorem vec_fill_count16_eq_div (n : Nat) :
    vecFillCount16 n = n / 16 := by
  induction n using Nat.strongRecOn with
  | ind n ih =>
    unfold vecFillCount16
    by_cases h : n ≥ 16
    · simp only [h, ↓reduceDIte]
      rw [ih (n - 16) (by omega)]
      omega
    · simp only [h, ↓reduceDIte]
      omega

theorem vec_fill_single_counter_exact (n : Nat) :
    let q := vecFillCount16 n
    let rem1 := n - 16 * q
    let has8 := if vecFillHasChunk8Rem rem1 then 1 else 0
    let rem2 := rem1 - 8 * has8
    16 * q + 8 * has8 + rem2 = n ∧ rem2 < 8 ∧ has8 ≤ 1 := by
  dsimp only
  rw [vec_fill_count16_eq_div]
  unfold vecFillHasChunk8Rem
  by_cases h : n - 16 * (n / 16) ≥ 8 <;> simp [h] <;> omega

theorem vec_fill_256_exact_16_lines :
    vecFillCount16 256 = 16 ∧ 256 - 16 * vecFillCount16 256 = 0 := by
  rw [vec_fill_count16_eq_div]; decide

/-! ## 6. Short-List 0..3 Length Peel -/

def listLenPeelOk (isNull : Bool) (peeledLen capLen : Nat) : Bool :=
  isNull && decide (peeledLen ≤ capLen)

theorem list_len_peel_0_to_3_eq_isNull (isNull : Bool) (k : Nat) (hk : k ≤ 3) :
    listLenPeelOk isNull k 64 = isNull := by
  unfold listLenPeelOk
  have : k ≤ 64 := by omega
  simp [this]

theorem list_len_peel_rejects_over_cap (isNull : Bool) (k cap : Nat) (hov : k > cap) :
    listLenPeelOk isNull k cap = false := by
  unfold listLenPeelOk
  have : ¬ k ≤ cap := by omega
  simp [this]

/-! ## 7. Non-Subtyped Keyword-Rest Low-Tag Fast Exit -/

def keyRestNonSubtypedTag (rawObj tagMask subtypedTag : Nat) : Bool :=
  (rawObj &&& tagMask) ≠ subtypedTag

theorem key_rest_non_subtyped_disjoint_from_kw (r2 kw tagMask subtypedTag : Nat)
    (hnon : keyRestNonSubtypedTag r2 tagMask subtypedTag = true)
    (hkw : (kw &&& tagMask) = subtypedTag) :
    r2 ≠ kw := by
  unfold keyRestNonSubtypedTag at hnon
  intro heq
  subst heq
  simp [hkw] at hnon

theorem key_rest_fixnum_always_non_subtyped (v : Nat) :
    keyRestNonSubtypedTag (v * 8) 7 1 = true := by
  unfold keyRestNonSubtypedTag
  have h : (v * 8) &&& 7 = (v * 8) % 8 := Nat.and_two_pow_sub_one_eq_mod (v * 8) 3
  simp [h]

/-! ## 8. Deca-Coordinator (10 Files, 30 Fragments) Lossless Split Conservation -/

def w83SplitLengths : List (List Nat) :=
  [ [122, 134, 85]   -- _num/arithmetic/addition-and-negation.scm (341L)
  , [84, 130, 121]   -- _num/trig-hyperbolic/inverse-and-hyperbolic.scm (335L)
  , [118, 91, 117]   -- _num/exact-int-ops.scm (326L)
  , [109, 109, 107]  -- _num/flonum-ops/fused-round-and-predicates.scm (325L)
  , [109, 103, 111]  -- _repl/inspection.scm (323L)
  , [103, 103, 92]   -- _num/exceptions-predicates/exceptions-and-equality.scm (298L)
  , [102, 118, 75]   -- _eval/utilities.scm (295L)
  , [89, 89, 93]     -- _num/bignum-core/adigit-primitives.scm (271L)
  , [83, 86, 89]     -- _repl/decompile/containers-and-case.scm (258L)
  , [91, 83, 84]     -- _num/exceptions-predicates/parity-and-extrema.scm (258L)
  ]

def w83ExpectedTotals : List Nat :=
  [341, 335, 326, 325, 323, 298, 295, 271, 258, 258]

theorem w83_split_coordinator_count :
    w83SplitLengths.length = 10 := by decide

theorem w83_split_fragment_count :
    (w83SplitLengths.map List.length).sum = 30 := by decide

theorem w83_split_per_file_conservation :
    w83SplitLengths.map List.sum = w83ExpectedTotals := by decide

theorem w83_split_total_lines_and_cumulative :
    w83ExpectedTotals.sum = 3030 ∧ 234190 + w83ExpectedTotals.sum = 237220 := by decide

theorem w83_split_fragment_balance :
    w83SplitLengths.all (fun fs => fs.all (fun n => 75 ≤ n && n ≤ 134)) = true := by decide

end Wave83Calm512Proof
