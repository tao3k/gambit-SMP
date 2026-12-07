/-
  Wave 84 (Root Cause 62) — Unbounded-N Lean 4 Proof Suite (Model #66)

  Formally verifies all 10 pure inline C23 helpers and the companion constant
  `___CONC_LFQ_CT_REFRESH_STRIDE_LOW = 4` in `conc_primitives.h` Section 41,
  plus lossless 11-coordinator / 33-fragment Scheme modularization conservation
  (`+3,213L -> 240,433L` cumulative, crossing `240,000L`):
    1. `yieldAdaptCalm512Hyst`: bounds `[16, 512] ⊆ [1, 65535]`, oversubscription
       cap `32`, exact oversub equivalence to `yieldAdaptCalm512`, severe/moderate
       one-step collapse `512 -> 128`, warm `(10, 25) us` `-32` bleed-down toward
       `256`, normal calm `(5, 10] us` cap/hold at `256`, deep calm `<= 5 us`
       8-step climb `256 -> 512`, and FULL bi-monotonicity (non-decreasing in
       `curThr` AND non-increasing in `dtNs`) for all unbounded `Nat` inputs.
    2. `lfqCtRefreshStrideAdaptive`: exact tier dispatch (`low` when `<= 64`,
       `hi` when `> 64`), positivity, interval bounds, and monotonicity.
    3. `lfqEnqOpenTicketIsLast` & `lfqEnqClosedTicketIsFirst` (untagged and
       tagged-fixnum `Raw` variants): exact partition of legacy seal-edge
       predicates, mutual exclusion, non-positive capacity rejection, positive
       scaling isomorphism (`x ↦ x * s`, `s > 0`), and `cap = 448` specialization.
    4. `lfqLagSpinRelaxPeriod`: saturating `4 * lagLim` within `uint32_t`,
       monotonicity, exact unclipped scaling, saturation threshold, positivity.
    5. `ctBucketHasPairAt`, `ctUpdateFoundValid`, `ctUpdateFastBytesOk`:
       overflow-free byte bounds, prefix monotonicity, 2-pair peel soundness,
       SATB/empty/alignment/max/avail rejection, and exact isomorphism to
       `ctSetFastBytesOk(..., isInsert := false, ...)`.
    6. Lossless 11-coordinator / 33-fragment undeca-split conservation
       (`+3,213L`, all fragment lengths in `[52, 200]`, cumulative `240,433L`).

  Standalone Lean 4 core (no Mathlib). Verified with `-DwarningAsError=true`.
-/

namespace Wave84Calm512HystLfqAdaptiveSplitSealLagCtUpdateAndUndecaSplit

-- ============================================================================
-- Private integer scaling helpers (pure Lean 4 core)
-- ============================================================================

private theorem int_mul_pos_of_pos {a s : Int} (ha : a > 0) (hs : s > 0) : a * s > 0 := by
  exact Int.mul_pos ha hs

private theorem int_mul_lt_iff_of_pos {a b s : Int} (hs : s > 0) :
    a * s < b * s ↔ a < b := by
  constructor
  · intro h
    by_cases hab : a < b
    · exact hab
    · have hge : b ≤ a := by omega
      have hdiff : (a - b) * s ≥ 0 := Int.mul_nonneg (by omega) (by omega)
      have : a * s - b * s = (a - b) * s := by rw [Int.sub_mul]
      omega
  · intro h
    have hdiff : (b - a) * s > 0 := Int.mul_pos (by omega) hs
    have : b * s - a * s = (b - a) * s := by rw [Int.sub_mul]
    omega

private theorem int_mul_eq_iff_of_pos {a b s : Int} (hs : s > 0) :
    a * s = b * s ↔ a = b := by
  constructor
  · intro h
    by_cases hlt : a < b
    · have := (int_mul_lt_iff_of_pos hs).mpr hlt; omega
    · by_cases hgt : b < a
      · have := (int_mul_lt_iff_of_pos hs).mpr hgt; omega
      · omega
  · intro h; subst h; rfl

-- ============================================================================
-- Section 1: Bi-Monotone Calm-512 Yield Hysteresis
-- ============================================================================

def yieldAdaptCalm512 (curThr dtNs : Nat) (np hostCpus : Int) : Nat :=
  let severeMin := 16
  let normalMin := 32
  let maxThr := if hostCpus > 0 && np ≤ hostCpus then 512 else 32
  let clamped := if curThr < severeMin then severeMin
                 else if curThr > maxThr then maxThr else curThr
  if dtNs ≥ 250000 then
    let halved := clamped / 2
    if halved < severeMin then severeMin else halved
  else if dtNs ≥ 25000 then
    if clamped < normalMin then severeMin
    else
      let halved := clamped / 2
      if halved < normalMin then normalMin else halved
  else if dtNs ≤ 10000 then
    let step := if clamped ≥ 128 then 64 else 32
    let inc := clamped + step
    if inc > maxThr then maxThr else inc
  else
    clamped

def yieldAdaptCalm512Hyst (curThr dtNs : Nat) (np hostCpus : Int) : Nat :=
  let severeMin := 16
  let normalMin := 32
  let maxThr := if hostCpus > 0 && np ≤ hostCpus then 512 else 32
  let midCap := if maxThr < 256 then maxThr else 256
  let clamped := if curThr < severeMin then severeMin
                 else if curThr > maxThr then maxThr else curThr
  if dtNs ≥ 250000 then
    let halved0 := clamped / 2
    let halved := if halved0 > 128 then 128 else halved0
    if halved < severeMin then severeMin else halved
  else if dtNs ≥ 25000 then
    if clamped < normalMin then severeMin
    else
      let halved0 := clamped / 2
      let halved := if halved0 > 128 then 128 else halved0
      if halved < normalMin then normalMin else halved
  else if dtNs > 10000 then
    if clamped > midCap then
      let dec := clamped - 32
      if dec < midCap then midCap else dec
    else
      clamped
  else if dtNs > 5000 then
    if clamped ≥ midCap then
      clamped
    else
      let step := if clamped ≥ 128 then 64 else 32
      let inc := clamped + step
      if inc > midCap then midCap else inc
  else if clamped ≥ midCap then
    let inc := clamped + 32
    if inc > maxThr then maxThr else inc
  else
    let step := if clamped ≥ 128 then 64 else 32
    let inc := clamped + step
    if inc > midCap then midCap else inc

def yieldIterDeepCalm (k curThr : Nat) (np hostCpus : Int) : Nat :=
  match k with
  | 0 => curThr
  | n + 1 => yieldIterDeepCalm n (yieldAdaptCalm512Hyst curThr 0 np hostCpus) np hostCpus

private def clampTo (x lo hi : Nat) : Nat :=
  if x < lo then lo else if x > hi then hi else x

private theorem clampTo_bounds {x lo hi : Nat} (h : lo ≤ hi) :
    lo ≤ clampTo x lo hi ∧ clampTo x lo hi ≤ hi := by
  unfold clampTo; split <;> (try split) <;> omega

private theorem clampTo_mono {x y lo hi : Nat} (hxy : x ≤ y) (h : lo ≤ hi) :
    clampTo x lo hi ≤ clampTo y lo hi := by
  unfold clampTo; split <;> split <;> (try split) <;> (try split) <;> omega

private theorem clampTo_id {x lo hi : Nat} (h1 : lo ≤ x) (h2 : x ≤ hi) :
    clampTo x lo hi = x := by
  unfold clampTo; split <;> (try split) <;> omega

private def hystCore (c maxThr midCap dtNs : Nat) : Nat :=
  if dtNs ≥ 250000 then
    max 16 (min 128 (c / 2))
  else if dtNs ≥ 25000 then
    if c < 32 then 16 else max 32 (min 128 (c / 2))
  else if dtNs > 10000 then
    if c > midCap then max midCap (c - 32) else c
  else if dtNs > 5000 then
    if c ≥ midCap then c else min midCap (c + if c ≥ 128 then 64 else 32)
  else if c ≥ midCap then
    min maxThr (c + 32)
  else
    min midCap (c + if c ≥ 128 then 64 else 32)

private theorem yieldAdaptCalm512Hyst_eq_core_ded {curThr dtNs : Nat} {np hostCpus : Int}
    (hDed : hostCpus > 0 ∧ np ≤ hostCpus) :
    yieldAdaptCalm512Hyst curThr dtNs np hostCpus =
    hystCore (clampTo curThr 16 512) 512 256 dtNs := by
  unfold yieldAdaptCalm512Hyst hystCore clampTo
  have hb : (hostCpus > 0 && np ≤ hostCpus) = true := by
    simp [decide_eq_true hDed.1, decide_eq_true hDed.2]
  simp only [hb, ↓reduceIte]
  generalize (if curThr < 16 then 16 else if curThr > 512 then 512 else curThr) = c
  by_cases h1 : dtNs ≥ 250000
  · simp only [h1, ↓reduceIte]; split <;> split <;> omega
  · by_cases h2 : dtNs ≥ 25000
    · simp only [h1, h2, ↓reduceIte]; by_cases h32 : c < 32
      · simp [h32]
      · simp only [h32, ↓reduceIte]; split <;> split <;> omega
    · by_cases h3 : dtNs > 10000
      · simp only [h1, h2, h3, ↓reduceIte]; by_cases hm : c > 256
        · simp only [hm, ↓reduceIte]; split <;> (try split) <;> omega
        · simp [hm]
      · by_cases h4 : dtNs > 5000
        · simp only [h1, h2, h3, h4, ↓reduceIte]; by_cases hm : c ≥ 256
          · simp [hm]
          · simp only [hm, ↓reduceIte]; split <;> (try split) <;> (try split) <;> omega
        · simp only [h1, h2, h3, h4, ↓reduceIte]; by_cases hm : c ≥ 256
          · simp only [hm, ↓reduceIte]; split <;> (try split) <;> omega
          · simp only [hm, ↓reduceIte]; split <;> (try split) <;> (try split) <;> omega

private theorem yieldAdaptCalm512Hyst_eq_core_over {curThr dtNs : Nat} {np hostCpus : Int}
    (hOver : ¬(hostCpus > 0 ∧ np ≤ hostCpus)) :
    yieldAdaptCalm512Hyst curThr dtNs np hostCpus =
    hystCore (clampTo curThr 16 32) 32 32 dtNs := by
  unfold yieldAdaptCalm512Hyst hystCore clampTo
  have hb : (hostCpus > 0 && np ≤ hostCpus) = false := by
    by_cases h1 : hostCpus > 0
    · have h2 : ¬(np ≤ hostCpus) := fun h => hOver ⟨h1, h⟩
      simp [decide_eq_true h1, decide_eq_false h2]
    · simp [decide_eq_false h1]
  simp only [hb, Bool.false_eq_true, ↓reduceIte]
  generalize (if curThr < 16 then 16 else if curThr > 32 then 32 else curThr) = c
  by_cases h1 : dtNs ≥ 250000
  · simp only [h1, ↓reduceIte]; split <;> split <;> omega
  · by_cases h2 : dtNs ≥ 25000
    · simp only [h1, h2, ↓reduceIte]; by_cases h32 : c < 32
      · simp [h32]
      · simp only [h32, ↓reduceIte]; split <;> split <;> omega
    · by_cases h3 : dtNs > 10000
      · simp only [h1, h2, h3, ↓reduceIte]; by_cases hm : c > 32
        · simp only [hm, ↓reduceIte]; split <;> (try split) <;> omega
        · simp [hm]
      · by_cases h4 : dtNs > 5000
        · simp only [h1, h2, h3, h4, ↓reduceIte]; by_cases hm : c ≥ 32
          · simp [hm]
          · simp only [hm, ↓reduceIte]; split <;> (try split) <;> (try split) <;> omega
        · simp only [h1, h2, h3, h4, ↓reduceIte]; by_cases hm : c ≥ 32
          · simp only [hm, ↓reduceIte]; split <;> (try split) <;> omega
          · simp only [hm, ↓reduceIte]; split <;> (try split) <;> (try split) <;> omega

private theorem hystCore_bounds {c maxThr midCap dtNs : Nat}
    (h1 : 16 ≤ c) (h2 : c ≤ maxThr) (h3 : 32 ≤ midCap) (h4 : midCap ≤ maxThr) :
    16 ≤ hystCore c maxThr midCap dtNs ∧ hystCore c maxThr midCap dtNs ≤ maxThr := by
  unfold hystCore
  by_cases d1 : dtNs ≥ 250000
  · simp only [d1, ↓reduceIte]; omega
  · by_cases d2 : dtNs ≥ 25000
    · simp only [d1, d2, ↓reduceIte]; split <;> omega
    · by_cases d3 : dtNs > 10000
      · simp only [d1, d2, d3, ↓reduceIte]; split <;> omega
      · by_cases d4 : dtNs > 5000
        · simp only [d1, d2, d3, d4, ↓reduceIte]; split <;> (try split) <;> omega
        · simp only [d1, d2, d3, d4, ↓reduceIte]; split <;> (try split) <;> omega

private theorem hystCore_mono_c {c1 c2 maxThr midCap dtNs : Nat}
    (hc : c1 ≤ c2) (h1 : 16 ≤ c1) (h2 : c2 ≤ maxThr)
    (h3 : 32 ≤ midCap) (h4 : midCap ≤ maxThr) (h5 : midCap ≤ 256) :
    hystCore c1 maxThr midCap dtNs ≤ hystCore c2 maxThr midCap dtNs := by
  unfold hystCore
  by_cases d1 : dtNs ≥ 250000
  · simp only [d1, ↓reduceIte]; omega
  · by_cases d2 : dtNs ≥ 25000
    · simp only [d1, d2, ↓reduceIte]; split <;> split <;> omega
    · by_cases d3 : dtNs > 10000
      · simp only [d1, d2, d3, ↓reduceIte]; split <;> split <;> omega
      · by_cases d4 : dtNs > 5000
        · simp only [d1, d2, d3, d4, ↓reduceIte]; split <;> split <;> (try split) <;> (try split) <;> omega
        · simp only [d1, d2, d3, d4, ↓reduceIte]; split <;> split <;> (try split) <;> (try split) <;> omega

private theorem hystCore_anti_dt {c maxThr midCap d1 d2 : Nat}
    (hd : d1 ≤ d2) (h1 : 16 ≤ c) (h2 : c ≤ maxThr)
    (h3 : 32 ≤ midCap) (h4 : midCap ≤ maxThr) (h5 : midCap ≤ 256) :
    hystCore c maxThr midCap d2 ≤ hystCore c maxThr midCap d1 := by
  unfold hystCore
  by_cases a1 : d2 ≥ 250000 <;> by_cases b1 : d1 ≥ 250000
  · simp only [a1, b1, ↓reduceIte]; omega
  · by_cases b2 : d1 ≥ 25000
    · simp only [a1, b1, b2, ↓reduceIte]; split <;> omega
    · by_cases b3 : d1 > 10000
      · simp only [a1, b1, b2, b3, ↓reduceIte]; split <;> omega
      · by_cases b4 : d1 > 5000
        · simp only [a1, b1, b2, b3, b4, ↓reduceIte]; split <;> (try split) <;> omega
        · simp only [a1, b1, b2, b3, b4, ↓reduceIte]; split <;> (try split) <;> omega
  · omega
  · by_cases a2 : d2 ≥ 25000
    · by_cases b2 : d1 ≥ 25000
      · simp only [a1, b1, a2, b2, ↓reduceIte]; split <;> omega
      · by_cases b3 : d1 > 10000
        · simp only [a1, b1, a2, b2, b3, ↓reduceIte]; split <;> split <;> omega
        · by_cases b4 : d1 > 5000
          · simp only [a1, b1, a2, b2, b3, b4, ↓reduceIte]; split <;> split <;> (try split) <;> omega
          · simp only [a1, b1, a2, b2, b3, b4, ↓reduceIte]; split <;> split <;> (try split) <;> omega
    · have b2 : ¬(d1 ≥ 25000) := by omega
      by_cases a3 : d2 > 10000
      · by_cases b3 : d1 > 10000
        · simp only [a1, b1, a2, b2, a3, b3, ↓reduceIte]; omega
        · by_cases b4 : d1 > 5000
          · simp only [a1, b1, a2, b2, a3, b3, b4, ↓reduceIte]; split <;> split <;> (try split) <;> omega
          · simp only [a1, b1, a2, b2, a3, b3, b4, ↓reduceIte]; split <;> split <;> (try split) <;> omega
      · have b3 : ¬(d1 > 10000) := by omega
        by_cases a4 : d2 > 5000
        · by_cases b4 : d1 > 5000
          · simp only [a1, b1, a2, b2, a3, b3, a4, b4, ↓reduceIte]; omega
          · simp only [a1, b1, a2, b2, a3, b3, a4, b4, ↓reduceIte]; split <;> (try split) <;> omega
        · have b4 : ¬(d1 > 5000) := by omega
          simp only [a1, b1, a2, b2, a3, b3, a4, b4, ↓reduceIte]; omega

theorem yield_hyst_bounds_dedicated (curThr dtNs : Nat) (np hostCpus : Int)
    (hDed : hostCpus > 0 ∧ np ≤ hostCpus) :
    16 ≤ yieldAdaptCalm512Hyst curThr dtNs np hostCpus ∧
    yieldAdaptCalm512Hyst curThr dtNs np hostCpus ≤ 512 := by
  rw [yieldAdaptCalm512Hyst_eq_core_ded hDed]
  have hc := clampTo_bounds (x := curThr) (lo := 16) (hi := 512) (by omega)
  exact hystCore_bounds hc.1 hc.2 (by omega) (by omega)

theorem yield_hyst_bounds_oversub (curThr dtNs : Nat) (np hostCpus : Int)
    (hOver : ¬(hostCpus > 0 ∧ np ≤ hostCpus)) :
    16 ≤ yieldAdaptCalm512Hyst curThr dtNs np hostCpus ∧
    yieldAdaptCalm512Hyst curThr dtNs np hostCpus ≤ 32 := by
  rw [yieldAdaptCalm512Hyst_eq_core_over hOver]
  have hc := clampTo_bounds (x := curThr) (lo := 16) (hi := 32) (by omega)
  exact hystCore_bounds hc.1 hc.2 (by omega) (by omega)

theorem yield_hyst_fits_u16 (curThr dtNs : Nat) (np hostCpus : Int) :
    1 ≤ yieldAdaptCalm512Hyst curThr dtNs np hostCpus ∧
    yieldAdaptCalm512Hyst curThr dtNs np hostCpus ≤ 65535 := by
  by_cases hDed : hostCpus > 0 ∧ np ≤ hostCpus
  · have h := yield_hyst_bounds_dedicated curThr dtNs np hostCpus hDed; omega
  · have h := yield_hyst_bounds_oversub curThr dtNs np hostCpus hDed; omega

theorem yield_hyst_eq_calm512_when_oversub (curThr dtNs : Nat) (np hostCpus : Int)
    (hOver : ¬(hostCpus > 0 ∧ np ≤ hostCpus)) :
    yieldAdaptCalm512Hyst curThr dtNs np hostCpus =
    yieldAdaptCalm512 curThr dtNs np hostCpus := by
  rw [yieldAdaptCalm512Hyst_eq_core_over hOver]
  have hc := clampTo_bounds (x := curThr) (lo := 16) (hi := 32) (by omega)
  unfold clampTo at hc
  unfold yieldAdaptCalm512 hystCore clampTo
  have hb : (hostCpus > 0 && np ≤ hostCpus) = false := by
    by_cases h1 : hostCpus > 0
    · have h2 : ¬(np ≤ hostCpus) := fun h => hOver ⟨h1, h⟩
      simp [decide_eq_true h1, decide_eq_false h2]
    · simp [decide_eq_false h1]
  simp only [hb, Bool.false_eq_true, ↓reduceIte]
  generalize (if curThr < 16 then 16 else if curThr > 32 then 32 else curThr) = c at hc ⊢
  by_cases d1 : dtNs ≥ 250000
  · simp only [d1, ↓reduceIte]; split <;> omega
  · by_cases d2 : dtNs ≥ 25000
    · simp only [d1, d2, ↓reduceIte]; by_cases h32 : c < 32
      · simp [h32]
      · simp only [h32, ↓reduceIte]; split <;> omega
    · by_cases d3 : dtNs > 10000
      · have dn : ¬(dtNs ≤ 10000) := by omega
        simp only [d1, d2, d3, dn, ↓reduceIte]; split <;> omega
      · have dn : dtNs ≤ 10000 := by omega
        by_cases d4 : dtNs > 5000
        · simp only [d1, d2, d3, d4, dn, ↓reduceIte]; split <;> (try split) <;> (try split) <;> omega
        · simp only [d1, d2, d3, d4, dn, ↓reduceIte]; split <;> (try split) <;> (try split) <;> omega

theorem yield_hyst_le_calm512_everywhere (curThr dtNs : Nat) (np hostCpus : Int) :
    yieldAdaptCalm512Hyst curThr dtNs np hostCpus ≤
    yieldAdaptCalm512 curThr dtNs np hostCpus := by
  by_cases hDed : hostCpus > 0 ∧ np ≤ hostCpus
  · rw [yieldAdaptCalm512Hyst_eq_core_ded hDed]
    have hc := clampTo_bounds (x := curThr) (lo := 16) (hi := 512) (by omega)
    unfold clampTo at hc
    unfold yieldAdaptCalm512 hystCore clampTo
    have hb : (hostCpus > 0 && np ≤ hostCpus) = true := by
      simp [decide_eq_true hDed.1, decide_eq_true hDed.2]
    simp only [hb, ↓reduceIte]
    generalize (if curThr < 16 then 16 else if curThr > 512 then 512 else curThr) = c at hc ⊢
    by_cases d1 : dtNs ≥ 250000
    · simp only [d1, ↓reduceIte]; split <;> omega
    · by_cases d2 : dtNs ≥ 25000
      · simp only [d1, d2, ↓reduceIte]; by_cases h32 : c < 32
        · simp [h32]
        · simp only [h32, ↓reduceIte]; split <;> omega
      · by_cases d3 : dtNs > 10000
        · have dn : ¬(dtNs ≤ 10000) := by omega
          simp only [d1, d2, d3, dn, ↓reduceIte]; split <;> omega
        · have dn : dtNs ≤ 10000 := by omega
          by_cases d4 : dtNs > 5000
          · simp only [d1, d2, d3, d4, dn, ↓reduceIte]; split <;> (try split) <;> (try split) <;> omega
          · simp only [d1, d2, d3, d4, dn, ↓reduceIte]; split <;> (try split) <;> (try split) <;> omega
  · rw [yield_hyst_eq_calm512_when_oversub curThr dtNs np hostCpus hDed]
    exact Nat.le_refl _

theorem yield_hyst_severe_collapse_512_to_128 (dtNs : Nat) (np hostCpus : Int)
    (hDed : hostCpus > 0 ∧ np ≤ hostCpus) (hSev : dtNs ≥ 250000) :
    yieldAdaptCalm512Hyst 512 dtNs np hostCpus = 128 := by
  rw [yieldAdaptCalm512Hyst_eq_core_ded hDed, clampTo_id (by omega) (by omega)]
  unfold hystCore; simp [hSev]

theorem yield_hyst_moderate_collapse_512_to_128 (dtNs : Nat) (np hostCpus : Int)
    (hDed : hostCpus > 0 ∧ np ≤ hostCpus) (hMod : dtNs ≥ 25000) (hLt : dtNs < 250000) :
    yieldAdaptCalm512Hyst 512 dtNs np hostCpus = 128 := by
  rw [yieldAdaptCalm512Hyst_eq_core_ded hDed, clampTo_id (by omega) (by omega)]
  have hn : ¬(dtNs ≥ 250000) := by omega
  unfold hystCore; simp [hn, hMod]

theorem yield_hyst_any_high_collapses_to_128_on_25us (curThr dtNs : Nat) (np hostCpus : Int)
    (hDed : hostCpus > 0 ∧ np ≤ hostCpus) (hHi : curThr ≥ 256) (hMod : dtNs ≥ 25000) :
    yieldAdaptCalm512Hyst curThr dtNs np hostCpus = 128 := by
  rw [yieldAdaptCalm512Hyst_eq_core_ded hDed]
  have hc1 : 256 ≤ clampTo curThr 16 512 := by unfold clampTo; split <;> (try split) <;> omega
  have hc2 : clampTo curThr 16 512 ≤ 512 := (clampTo_bounds (by omega)).2
  unfold hystCore
  by_cases hSev : dtNs ≥ 250000
  · simp only [hSev, ↓reduceIte]; omega
  · simp only [hSev, hMod, ↓reduceIte]; split <;> omega

theorem yield_hyst_warm_bleeds_above_256 (curThr dtNs : Nat) (np hostCpus : Int)
    (hDed : hostCpus > 0 ∧ np ≤ hostCpus) (hLo : 256 < curThr) (hHi : curThr ≤ 512)
    (hW1 : 10000 < dtNs) (hW2 : dtNs < 25000) :
    256 ≤ yieldAdaptCalm512Hyst curThr dtNs np hostCpus ∧
    yieldAdaptCalm512Hyst curThr dtNs np hostCpus < curThr := by
  rw [yieldAdaptCalm512Hyst_eq_core_ded hDed, clampTo_id (by omega) (by omega)]
  have d1 : ¬(dtNs ≥ 250000) := by omega
  have d2 : ¬(dtNs ≥ 25000) := by omega
  unfold hystCore; simp only [d1, d2, hW1, hLo, ↓reduceIte]; omega

theorem yield_hyst_warm_holds_le_256 (curThr dtNs : Nat) (np hostCpus : Int)
    (hDed : hostCpus > 0 ∧ np ≤ hostCpus) (hLo : 16 ≤ curThr) (hHi : curThr ≤ 256)
    (hW1 : 10000 < dtNs) (hW2 : dtNs < 25000) :
    yieldAdaptCalm512Hyst curThr dtNs np hostCpus = curThr := by
  rw [yieldAdaptCalm512Hyst_eq_core_ded hDed, clampTo_id (by omega) (by omega)]
  have d1 : ¬(dtNs ≥ 250000) := by omega
  have d2 : ¬(dtNs ≥ 25000) := by omega
  have hng : ¬(curThr > 256) := by omega
  unfold hystCore; simp [d1, d2, hW1, hng]

theorem yield_hyst_normal_calm_never_exceeds_256_from_below (curThr dtNs : Nat)
    (np hostCpus : Int) (hDed : hostCpus > 0 ∧ np ≤ hostCpus)
    (hLe : curThr ≤ 256) (hC1 : 5000 < dtNs) (hC2 : dtNs ≤ 10000) :
    yieldAdaptCalm512Hyst curThr dtNs np hostCpus ≤ 256 := by
  rw [yieldAdaptCalm512Hyst_eq_core_ded hDed]
  have hc : clampTo curThr 16 512 ≤ 256 := by unfold clampTo; split <;> (try split) <;> omega
  have d1 : ¬(dtNs ≥ 250000) := by omega
  have d2 : ¬(dtNs ≥ 25000) := by omega
  have d3 : ¬(dtNs > 10000) := by omega
  unfold hystCore; simp only [d1, d2, d3, hC1, ↓reduceIte]; split <;> omega

theorem yield_hyst_normal_calm_holds_above_256 (curThr dtNs : Nat) (np hostCpus : Int)
    (hDed : hostCpus > 0 ∧ np ≤ hostCpus) (hLo : 256 ≤ curThr) (hHi : curThr ≤ 512)
    (hC1 : 5000 < dtNs) (hC2 : dtNs ≤ 10000) :
    yieldAdaptCalm512Hyst curThr dtNs np hostCpus = curThr := by
  rw [yieldAdaptCalm512Hyst_eq_core_ded hDed, clampTo_id (by omega) (by omega)]
  have d1 : ¬(dtNs ≥ 250000) := by omega
  have d2 : ¬(dtNs ≥ 25000) := by omega
  have d3 : ¬(dtNs > 10000) := by omega
  unfold hystCore; simp [d1, d2, d3, hC1, hLo]

theorem yield_hyst_deep_calm_8_steps_256_to_512 (np hostCpus : Int)
    (hDed : hostCpus > 0 ∧ np ≤ hostCpus) :
    yieldIterDeepCalm 8 256 np hostCpus = 512 := by
  have hstep : ∀ x, 256 ≤ x → x ≤ 480 → yieldAdaptCalm512Hyst x 0 np hostCpus = x + 32 := by
    intro x h1 h2
    rw [yieldAdaptCalm512Hyst_eq_core_ded hDed, clampTo_id (by omega) (by omega)]
    unfold hystCore; simp [h1]; omega
  simp only [yieldIterDeepCalm, hstep 256 (by omega) (by omega),
    hstep 288 (by omega) (by omega), hstep 320 (by omega) (by omega),
    hstep 352 (by omega) (by omega), hstep 384 (by omega) (by omega),
    hstep 416 (by omega) (by omega), hstep 448 (by omega) (by omega),
    hstep 480 (by omega) (by omega)]

theorem yield_hyst_deep_calm_7_steps_strictly_below_512 (np hostCpus : Int)
    (hDed : hostCpus > 0 ∧ np ≤ hostCpus) :
    yieldIterDeepCalm 7 256 np hostCpus = 480 := by
  have hstep : ∀ x, 256 ≤ x → x ≤ 448 → yieldAdaptCalm512Hyst x 0 np hostCpus = x + 32 := by
    intro x h1 h2
    rw [yieldAdaptCalm512Hyst_eq_core_ded hDed, clampTo_id (by omega) (by omega)]
    unfold hystCore; simp [h1]; omega
  simp only [yieldIterDeepCalm, hstep 256 (by omega) (by omega),
    hstep 288 (by omega) (by omega), hstep 320 (by omega) (by omega),
    hstep 352 (by omega) (by omega), hstep 384 (by omega) (by omega),
    hstep 416 (by omega) (by omega), hstep 448 (by omega) (by omega)]

theorem yield_hyst_monotone_in_curThr (t1 t2 dtNs : Nat) (np hostCpus : Int)
    (hle : t1 ≤ t2) :
    yieldAdaptCalm512Hyst t1 dtNs np hostCpus ≤
    yieldAdaptCalm512Hyst t2 dtNs np hostCpus := by
  by_cases hDed : hostCpus > 0 ∧ np ≤ hostCpus
  · rw [yieldAdaptCalm512Hyst_eq_core_ded hDed, yieldAdaptCalm512Hyst_eq_core_ded hDed]
    exact hystCore_mono_c (clampTo_mono hle (by omega))
      (clampTo_bounds (by omega)).1 (clampTo_bounds (by omega)).2 (by omega) (by omega) (by omega)
  · rw [yieldAdaptCalm512Hyst_eq_core_over hDed, yieldAdaptCalm512Hyst_eq_core_over hDed]
    exact hystCore_mono_c (clampTo_mono hle (by omega))
      (clampTo_bounds (by omega)).1 (clampTo_bounds (by omega)).2 (by omega) (by omega) (by omega)

theorem yield_hyst_antitone_in_dtNs (curThr d1 d2 : Nat) (np hostCpus : Int)
    (hle : d1 ≤ d2) :
    yieldAdaptCalm512Hyst curThr d2 np hostCpus ≤
    yieldAdaptCalm512Hyst curThr d1 np hostCpus := by
  by_cases hDed : hostCpus > 0 ∧ np ≤ hostCpus
  · rw [yieldAdaptCalm512Hyst_eq_core_ded hDed, yieldAdaptCalm512Hyst_eq_core_ded hDed]
    exact hystCore_anti_dt hle
      (clampTo_bounds (by omega)).1 (clampTo_bounds (by omega)).2 (by omega) (by omega) (by omega)
  · rw [yieldAdaptCalm512Hyst_eq_core_over hDed, yieldAdaptCalm512Hyst_eq_core_over hDed]
    exact hystCore_anti_dt hle
      (clampTo_bounds (by omega)).1 (clampTo_bounds (by omega)).2 (by omega) (by omega) (by omega)

theorem yield_hyst_bimonotone (t1 t2 d1 d2 : Nat) (np hostCpus : Int)
    (ht : t1 ≤ t2) (hd : d1 ≤ d2) :
    yieldAdaptCalm512Hyst t1 d2 np hostCpus ≤
    yieldAdaptCalm512Hyst t2 d1 np hostCpus := by
  exact Nat.le_trans
    (yield_hyst_antitone_in_dtNs t1 d1 d2 np hostCpus hd)
    (yield_hyst_monotone_in_curThr t1 t2 d1 np hostCpus ht)

theorem yield_hyst_severe_floor_16 (curThr dtNs : Nat) (np hostCpus : Int)
    (hSev : dtNs ≥ 250000) :
    16 ≤ yieldAdaptCalm512Hyst curThr dtNs np hostCpus := by
  have _ := hSev
  by_cases hDed : hostCpus > 0 ∧ np ≤ hostCpus
  · exact (yield_hyst_bounds_dedicated curThr dtNs np hostCpus hDed).1
  · exact (yield_hyst_bounds_oversub curThr dtNs np hostCpus hDed).1

theorem yield_hyst_moderate_floor_32_from_ge32 (curThr dtNs : Nat) (np hostCpus : Int)
    (hGe : curThr ≥ 32) (hMod : dtNs ≥ 25000) (hLt : dtNs < 250000) :
    32 ≤ yieldAdaptCalm512Hyst curThr dtNs np hostCpus := by
  have dn : ¬(dtNs ≥ 250000) := by omega
  by_cases hDed : hostCpus > 0 ∧ np ≤ hostCpus
  · rw [yieldAdaptCalm512Hyst_eq_core_ded hDed]
    have hc : 32 ≤ clampTo curThr 16 512 := by unfold clampTo; split <;> (try split) <;> omega
    unfold hystCore; simp only [dn, hMod, ↓reduceIte]; split <;> omega
  · rw [yieldAdaptCalm512Hyst_eq_core_over hDed]
    have hc : 32 ≤ clampTo curThr 16 32 := by unfold clampTo; split <;> (try split) <;> omega
    unfold hystCore; simp only [dn, hMod, ↓reduceIte]; split <;> omega

-- ============================================================================
-- Section 2: Preemption-Adaptive LFQ Tail-Cache Refresh Stride
-- ============================================================================

def lfqCtRefreshStrideLow : Int := 4
def lfqCtRefreshStrideHi : Int := 8

def lfqCtRefreshStrideAdaptive (ythr : Nat) (sLow sHi : Int) : Int :=
  if ythr ≤ 64 then sLow else sHi

theorem lfq_stride_contended_selects_low (ythr : Nat) (sLow sHi : Int) (h : ythr ≤ 64) :
    lfqCtRefreshStrideAdaptive ythr sLow sHi = sLow := by
  simp [lfqCtRefreshStrideAdaptive, h]

theorem lfq_stride_calm_selects_hi (ythr : Nat) (sLow sHi : Int) (h : ythr > 64) :
    lfqCtRefreshStrideAdaptive ythr sLow sHi = sHi := by
  have hn : ¬(ythr ≤ 64) := by omega
  simp [lfqCtRefreshStrideAdaptive, hn]

theorem lfq_stride_pos_preserved (ythr : Nat) (sLow sHi : Int)
    (h1 : sLow > 0) (h2 : sHi > 0) :
    lfqCtRefreshStrideAdaptive ythr sLow sHi > 0 := by
  unfold lfqCtRefreshStrideAdaptive; split <;> omega

theorem lfq_stride_bounds (ythr : Nat) (sLow sHi : Int) (hle : sLow ≤ sHi) :
    sLow ≤ lfqCtRefreshStrideAdaptive ythr sLow sHi ∧
    lfqCtRefreshStrideAdaptive ythr sLow sHi ≤ sHi := by
  unfold lfqCtRefreshStrideAdaptive; split <;> omega

theorem lfq_stride_monotone (y1 y2 : Nat) (sLow sHi : Int)
    (hy : y1 ≤ y2) (hs : sLow ≤ sHi) :
    lfqCtRefreshStrideAdaptive y1 sLow sHi ≤ lfqCtRefreshStrideAdaptive y2 sLow sHi := by
  unfold lfqCtRefreshStrideAdaptive; split <;> split <;> omega

theorem lfq_stride_scale_equiv (ythr : Nat) (sLow sHi scale : Int) :
    lfqCtRefreshStrideAdaptive ythr (sLow * scale) (sHi * scale) =
    lfqCtRefreshStrideAdaptive ythr sLow sHi * scale := by
  unfold lfqCtRefreshStrideAdaptive; split <;> rfl

theorem lfq_stride_default_constants_ordered :
    0 < lfqCtRefreshStrideLow ∧ lfqCtRefreshStrideLow < lfqCtRefreshStrideHi := by
  decide

-- ============================================================================
-- Section 3: Split-Branch LFQ Enqueue Seal-Edge Predicates (Untagged & Raw)
-- ============================================================================

def lfqEnqTicketIsSealEdge (t cap : Int) : Bool :=
  cap > 0 && (t == cap - 1 || t == cap)

def lfqEnqOpenTicketIsLast (t cap : Int) : Bool :=
  cap > 0 && t == cap - 1

def lfqEnqClosedTicketIsFirst (t cap : Int) : Bool :=
  cap > 0 && t == cap

def lfqEnqTicketRawSealEdge (tRaw lastRaw capRaw : Int) : Bool :=
  capRaw > 0 && lastRaw < capRaw && (tRaw == lastRaw || tRaw == capRaw)

def lfqEnqOpenTicketIsLastRaw (tRaw lastRaw capRaw : Int) : Bool :=
  capRaw > 0 && lastRaw < capRaw && tRaw == lastRaw

def lfqEnqClosedTicketIsFirstRaw (tRaw capRaw : Int) : Bool :=
  capRaw > 0 && tRaw == capRaw

theorem lfq_enq_split_seal_exact_partition (t cap : Int) :
    (if t < cap then lfqEnqOpenTicketIsLast t cap
                else lfqEnqClosedTicketIsFirst t cap) =
    lfqEnqTicketIsSealEdge t cap := by
  unfold lfqEnqOpenTicketIsLast lfqEnqClosedTicketIsFirst lfqEnqTicketIsSealEdge
  by_cases hcap : cap > 0
  · by_cases hlt : t < cap
    · have hne : (t == cap) = false := beq_eq_false_iff_ne.mpr (by omega)
      simp [hlt, hcap, hne]
    · have hne : (t == cap - 1) = false := beq_eq_false_iff_ne.mpr (by omega)
      simp [hlt, hcap, hne]
  · simp [hcap]

theorem lfq_enq_split_seal_mutually_exclusive (t cap : Int) :
    ¬(lfqEnqOpenTicketIsLast t cap = true ∧ lfqEnqClosedTicketIsFirst t cap = true) := by
  unfold lfqEnqOpenTicketIsLast lfqEnqClosedTicketIsFirst
  intro ⟨h1, h2⟩
  simp only [Bool.and_eq_true, decide_eq_true_eq, beq_iff_eq] at h1 h2
  omega

theorem lfq_enq_split_seal_nonpos_cap_false (t cap : Int) (h : cap ≤ 0) :
    lfqEnqOpenTicketIsLast t cap = false ∧ lfqEnqClosedTicketIsFirst t cap = false := by
  unfold lfqEnqOpenTicketIsLast lfqEnqClosedTicketIsFirst
  have hn : ¬(cap > 0) := by omega
  simp [decide_eq_false hn]

theorem lfq_enq_split_seal_cap448 (t : Int) :
    (lfqEnqOpenTicketIsLast t 448 = true ↔ t = 447) ∧
    (lfqEnqClosedTicketIsFirst t 448 = true ↔ t = 448) := by
  unfold lfqEnqOpenTicketIsLast lfqEnqClosedTicketIsFirst
  simp [beq_iff_eq]

theorem lfq_enq_split_seal_raw_exact_partition (tRaw lastRaw capRaw : Int)
    (hOrd : lastRaw < capRaw) :
    (if tRaw < capRaw then lfqEnqOpenTicketIsLastRaw tRaw lastRaw capRaw
                      else lfqEnqClosedTicketIsFirstRaw tRaw capRaw) =
    lfqEnqTicketRawSealEdge tRaw lastRaw capRaw := by
  unfold lfqEnqOpenTicketIsLastRaw lfqEnqClosedTicketIsFirstRaw lfqEnqTicketRawSealEdge
  by_cases hcap : capRaw > 0
  · by_cases hlt : tRaw < capRaw
    · have hne : (tRaw == capRaw) = false := beq_eq_false_iff_ne.mpr (by omega)
      simp [hlt, hcap, hOrd, hne]
    · have hne : (tRaw == lastRaw) = false := beq_eq_false_iff_ne.mpr (by omega)
      simp [hlt, hcap, hOrd, hne]
  · simp [hcap]

theorem lfq_enq_open_raw_scale_iso (t cap s : Int) (hs : s > 0) :
    lfqEnqOpenTicketIsLastRaw (t * s) ((cap - 1) * s) (cap * s) =
    lfqEnqOpenTicketIsLast t cap := by
  unfold lfqEnqOpenTicketIsLastRaw lfqEnqOpenTicketIsLast
  have hlt : (cap - 1) * s < cap * s := (int_mul_lt_iff_of_pos hs).mpr (by omega)
  have hcap : cap * s > 0 ↔ cap > 0 := by
    constructor
    · intro h
      have : 0 * s < cap * s := by simpa using h
      exact (int_mul_lt_iff_of_pos hs).mp this
    · intro h; exact int_mul_pos_of_pos h hs
  have heq : t * s = (cap - 1) * s ↔ t = cap - 1 := int_mul_eq_iff_of_pos hs
  by_cases hc : cap > 0
  · have hc' : cap * s > 0 := hcap.mpr hc
    by_cases ht : t = cap - 1
    · simp [hc, hc', hlt, ht]
    · have hb1 : (t * s == (cap - 1) * s) = false :=
        beq_eq_false_iff_ne.mpr (fun h => ht (heq.mp h))
      have hb2 : (t == cap - 1) = false := beq_eq_false_iff_ne.mpr ht
      simp [hc, hc', hlt, hb1, hb2]
  · have hc' : ¬(cap * s > 0) := fun h => hc (hcap.mp h)
    simp [decide_eq_false hc, decide_eq_false hc']

theorem lfq_enq_closed_raw_scale_iso (t cap s : Int) (hs : s > 0) :
    lfqEnqClosedTicketIsFirstRaw (t * s) (cap * s) =
    lfqEnqClosedTicketIsFirst t cap := by
  unfold lfqEnqClosedTicketIsFirstRaw lfqEnqClosedTicketIsFirst
  have hcap : cap * s > 0 ↔ cap > 0 := by
    constructor
    · intro h
      have : 0 * s < cap * s := by simpa using h
      exact (int_mul_lt_iff_of_pos hs).mp this
    · intro h; exact int_mul_pos_of_pos h hs
  have heq : t * s = cap * s ↔ t = cap := int_mul_eq_iff_of_pos hs
  by_cases hc : cap > 0
  · have hc' : cap * s > 0 := hcap.mpr hc
    by_cases ht : t = cap
    · simp [hc, hc', ht]
    · have hb1 : (t * s == cap * s) = false :=
        beq_eq_false_iff_ne.mpr (fun h => ht (heq.mp h))
      have hb2 : (t == cap) = false := beq_eq_false_iff_ne.mpr ht
      simp [hc, hc', hb1, hb2]
  · have hc' : ¬(cap * s > 0) := fun h => hc (hcap.mp h)
    simp [decide_eq_false hc, decide_eq_false hc']

-- ============================================================================
-- Section 4: Saturating LFQ Producer-Lag Spin Relax Period
-- ============================================================================

def u32Max : Nat := 4294967295

def lfqLagSpinRelaxPeriod (lagLim : Nat) : Nat :=
  if lagLim > u32Max / 4 then u32Max else lagLim * 4

theorem lfq_lag_relax_period_bounded (lagLim : Nat) :
    lfqLagSpinRelaxPeriod lagLim ≤ u32Max := by
  unfold lfqLagSpinRelaxPeriod u32Max; split <;> omega

theorem lfq_lag_relax_period_exact_below_cap (lagLim : Nat) (h : lagLim ≤ u32Max / 4) :
    lfqLagSpinRelaxPeriod lagLim = lagLim * 4 := by
  unfold lfqLagSpinRelaxPeriod; split <;> omega

theorem lfq_lag_relax_period_saturates (lagLim : Nat) (h : lagLim > u32Max / 4) :
    lfqLagSpinRelaxPeriod lagLim = u32Max := by
  unfold lfqLagSpinRelaxPeriod; split <;> omega

theorem lfq_lag_relax_period_monotone (a b : Nat) (h : a ≤ b) :
    lfqLagSpinRelaxPeriod a ≤ lfqLagSpinRelaxPeriod b := by
  unfold lfqLagSpinRelaxPeriod u32Max; split <;> split <;> omega

theorem lfq_lag_relax_period_pos_of_pos (lagLim : Nat) (h : lagLim > 0) :
    lfqLagSpinRelaxPeriod lagLim > 0 := by
  unfold lfqLagSpinRelaxPeriod u32Max; split <;> omega

-- ============================================================================
-- Section 5: Byte-Domain Concurrent-Table Pair Peel & Update-Only Eligibility
-- ============================================================================

def ctBucketHasPairAt (bbytes offBytes pairBytes : Nat) : Bool :=
  pairBytes ≠ 0 && offBytes ≤ bbytes && pairBytes ≤ bbytes - offBytes

def ctUpdateFoundValid (posBytes curBytes pairBytes : Nat) : Bool :=
  pairBytes ≠ 0 && posBytes < curBytes && posBytes % pairBytes == 0 &&
  pairBytes ≤ curBytes - posBytes

def ctSetFastBytesOk (satbAct curBytes : Nat) (isInsert : Bool)
    (availBytes hdrBytes pairBytes maxBytes : Nat) : Bool :=
  if satbAct ≠ 0 || pairBytes == 0 || curBytes % pairBytes ≠ 0 then false
  else
    let addB := if isInsert then pairBytes else 0
    if curBytes > maxBytes || addB > maxBytes - curBytes then false
    else
      let newB := curBytes + addB
      if newB == 0 || availBytes < hdrBytes || newB > availBytes - hdrBytes then false
      else true

def ctUpdateFastBytesOk (satbAct curBytes availBytes hdrBytes pairBytes maxBytes : Nat) : Bool :=
  if satbAct ≠ 0 || pairBytes == 0 || curBytes == 0 || curBytes > maxBytes ||
     curBytes % pairBytes ≠ 0 then false
  else if availBytes < hdrBytes || curBytes > availBytes - hdrBytes then false
  else true

theorem ct_bucket_has_pair_at_iff (bbytes offBytes pairBytes : Nat) :
    ctBucketHasPairAt bbytes offBytes pairBytes = true ↔
    (pairBytes > 0 ∧ offBytes + pairBytes ≤ bbytes) := by
  unfold ctBucketHasPairAt
  simp only [Bool.and_eq_true, decide_eq_true_eq]
  omega

theorem ct_bucket_has_pair_downward (bbytes o1 o2 pairBytes : Nat)
    (ho : o1 ≤ o2) (h : ctBucketHasPairAt bbytes o2 pairBytes = true) :
    ctBucketHasPairAt bbytes o1 pairBytes = true := by
  rw [ct_bucket_has_pair_at_iff] at h ⊢; omega

theorem ct_bucket_two_pair_peel_sound (bbytes : Nat) :
    (ctBucketHasPairAt bbytes 0 16 = true ↔ 16 ≤ bbytes) ∧
    (ctBucketHasPairAt bbytes 16 16 = true ↔ 32 ≤ bbytes) := by
  constructor <;> rw [ct_bucket_has_pair_at_iff] <;> omega

theorem ct_update_found_implies_has_pair (posBytes curBytes pairBytes : Nat)
    (h : ctUpdateFoundValid posBytes curBytes pairBytes = true) :
    ctBucketHasPairAt curBytes posBytes pairBytes = true := by
  unfold ctUpdateFoundValid at h
  simp only [Bool.and_eq_true, decide_eq_true_eq, beq_iff_eq] at h
  rw [ct_bucket_has_pair_at_iff]; omega

theorem ct_update_found_rejects_sentinel (curBytes pairBytes : Nat) :
    ctUpdateFoundValid curBytes curBytes pairBytes = false := by
  unfold ctUpdateFoundValid
  simp

theorem ct_update_found_implies_nonempty (posBytes curBytes pairBytes : Nat)
    (h : ctUpdateFoundValid posBytes curBytes pairBytes = true) :
    curBytes ≥ pairBytes ∧ pairBytes > 0 := by
  unfold ctUpdateFoundValid at h
  simp only [Bool.and_eq_true, decide_eq_true_eq, beq_iff_eq] at h
  omega

theorem ct_update_fast_bytes_ok_iso_set_false
    (satbAct curBytes availBytes hdrBytes pairBytes maxBytes : Nat) :
    ctUpdateFastBytesOk satbAct curBytes availBytes hdrBytes pairBytes maxBytes =
    ctSetFastBytesOk satbAct curBytes false availBytes hdrBytes pairBytes maxBytes := by
  unfold ctUpdateFastBytesOk ctSetFastBytesOk
  by_cases hsatb : satbAct ≠ 0 <;>
    by_cases hpair : pairBytes = 0 <;>
    by_cases hcur0 : curBytes = 0 <;>
    by_cases hmod : curBytes % pairBytes ≠ 0 <;>
    by_cases hmax : curBytes > maxBytes <;>
    by_cases hhdr : availBytes < hdrBytes <;>
    by_cases hav : curBytes > availBytes - hdrBytes <;>
    simp_all <;> omega

theorem ct_update_fast_bytes_ok_safety
    (satbAct curBytes availBytes hdrBytes pairBytes maxBytes : Nat)
    (h : ctUpdateFastBytesOk satbAct curBytes availBytes hdrBytes pairBytes maxBytes = true) :
    satbAct = 0 ∧ pairBytes > 0 ∧ curBytes > 0 ∧ curBytes ≤ maxBytes ∧
    curBytes % pairBytes = 0 ∧ hdrBytes + curBytes ≤ availBytes := by
  unfold ctUpdateFastBytesOk at h
  split at h
  · contradiction
  · split at h
    · contradiction
    · rename_i h1 h2
      simp only [Bool.or_eq_true, decide_eq_true_eq, beq_iff_eq, not_or] at h1 h2
      omega

theorem ct_update_fast_bytes_rejects_satb
    (satbAct curBytes availBytes hdrBytes pairBytes maxBytes : Nat)
    (h : satbAct ≠ 0) :
    ctUpdateFastBytesOk satbAct curBytes availBytes hdrBytes pairBytes maxBytes = false := by
  unfold ctUpdateFastBytesOk
  simp [h]

theorem ct_update_fast_bytes_rejects_empty
    (satbAct availBytes hdrBytes pairBytes maxBytes : Nat) :
    ctUpdateFastBytesOk satbAct 0 availBytes hdrBytes pairBytes maxBytes = false := by
  unfold ctUpdateFastBytesOk
  simp

-- ============================================================================
-- Section 6: Unbounded-N Update Copy Preservation & Undeca-Split Conservation
-- ============================================================================

def listSum : List Nat → Nat
  | [] => 0
  | x :: xs => x + listSum xs

theorem concat_length_eq_sum {α : Type} (frags : List (List α)) :
    frags.flatten.length = listSum (frags.map List.length) := by
  induction frags with
  | nil => rfl
  | cons f fs ih =>
    simp [List.flatten, List.length_append, listSum, ih]

theorem three_way_concat_assoc {α : Type} (a b c : List α) :
    [a, b, c].flatten = (a ++ b) ++ c := by
  simp [List.flatten, List.append_assoc]

def wave84FragLines : List (List Nat) :=
  [ [179, 58, 172],   -- _io/dir-event-open/dir-and-event-ports.scm (409)
    [200, 128, 71],   -- _repl/commands/source-highlight-and-frames.scm (399)
    [97, 70, 192],    -- _num/arithmetic/subtraction-mul-and-abs.scm (359)
    [171, 56, 73],    -- _num/trig-hyperbolic/exp-log-and-trig.scm (300)
    [54, 72, 169],    -- _module/modref-and-parse.scm (295)
    [80, 65, 108],    -- _repl/decompile/bindings-and-calls.scm (253)
    [105, 76, 71],    -- _repl/decompile/async-and-subprocedures.scm (252)
    [72, 111, 65],    -- _repl/commands/help-and-backtrace.scm (248)
    [113, 59, 69],    -- _num/exceptions-predicates/comparisons-and-signs.scm (241)
    [96, 52, 87],     -- _num/bignum-core/copy-and-normalization.scm (235)
    [58, 77, 87] ]    -- _eval/cte/relink-add-and-clone.scm (222)

def wave84CoordOrigLines : List Nat :=
  [409, 399, 359, 300, 295, 253, 252, 248, 241, 235, 222]

theorem wave84_undeca_split_counts :
    wave84FragLines.length = 11 ∧
    wave84FragLines.flatten.length = 33 ∧
    wave84FragLines.map listSum = wave84CoordOrigLines := by
  decide

theorem wave84_undeca_split_total_and_cumulative :
    listSum wave84CoordOrigLines = 3213 ∧
    237220 + listSum wave84CoordOrigLines = 240433 ∧
    237220 + listSum wave84CoordOrigLines > 240000 := by
  decide

theorem wave84_undeca_split_all_frags_in_52_200 :
    wave84FragLines.flatten.all (fun n => 52 ≤ n && n ≤ 200) = true := by
  decide

end Wave84Calm512HystLfqAdaptiveSplitSealLagCtUpdateAndUndecaSplit
