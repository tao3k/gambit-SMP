/-
  Wave 85 (Root Cause 63) — Pure Lean 4 Core Unbounded-N Model (#67)

  Mechanically verifies all 10 `vendor/gambit/lib/conc_primitives.h` Section 42
  inline helpers plus the 11-coordinator -> 37-fragment lossless modularization
  line-conservation invariants:
    1. `calm512Hyst2`: two-tier bi-monotone yield threshold adaptation
       (moderate `25..250 us` halving `512 -> 256 -> 128`, severe `>= 250 us`
       one-step collapse `512 -> 128`, warm `-32` bleed-down, normal calm hold
       at `256`, deep calm `+32` climb `256 -> 512`, oversub `[16, 32]` cap,
       full unbounded bi-monotonicity, and dominance over Wave 84 `calm512Hyst`).
    2. `lfqPhysSlotByteOffCl28Raw`: exact byte-offset 28-stripe cache-line
       bijection `{0, 8, ..., 447*8} -> {48*8, ..., 495*8}`, alignment, header
       exclusion, and identity with `lfqPhysSlotCl28Fast idx * 8`.
    3. `lfqEnqTicketOpenRaw`: tagged-fixnum open-ticket guard, scale invariance,
       and exact partition with open-last and closed-first seal predicates.
    4. `lfqSlotIsValue`: direct value predicate isomorphic to `lfqSlotState == 2`.
    5. `wsSlotByteOffRaw`: zero-shift tagged-fixnum ring-buffer byte offset
       `((idx <<< k) &&& (mask <<< k)) = (idx &&& mask) <<< k`, alignment,
       mask bound, and wrap-around periodicity.
    6. `wsStealRawRetrySingle`: overflow-free zero-shift single-step Chase-Lev
       steal retry guard isomorphic to `wsStealRetryDepthTiered(..., -1) != 0`.
    7. `wsPopRawState`: three-way Dekker owner-pop classifier and scale invariance.
    8. `wsPushRawFull`: overflow-free tagged-fixnum capacity check, scale invariance,
       and monotonicity.
    9. `wsRetryRngStep`: non-degenerate `BitVec 32` xorshift32 step that NEVER
       returns `0` (even for `rng = 0, psSeed = 0x9e3779b9`) and is bijective
       on non-zero 32-bit states.
   10. `ctCowPublishCasOrder`: release-only (`2`) CoW publish order vs `acq_rel`
       (`3`), preserving release publication for acquire readers.
   11. Lossless 11-coordinator -> 37-fragment modularization conservation
       (`+3,623L`, range `[60..192L]`, `240,433 + 3,623 = 244,056L`).
-/

namespace Wave85Calm512Hyst2

/-! ## 1. Two-Tier Bi-Monotone `calm512Hyst2` Yield Adaptation -/

def clampTo (lo hi x : Nat) : Nat :=
  if x < lo then lo else if x > hi then hi else x

private def maxThrFor (np hostCpus : Int) : Nat :=
  if hostCpus > 0 && np ≤ hostCpus then 512 else 32

private def midCapFor (maxThr : Nat) : Nat :=
  min maxThr 256

private def calm512HystCore (midCap maxThr c dtNs : Nat) : Nat :=
  if dtNs ≥ 250000 then
    max 16 (min 128 (c / 2))
  else if dtNs ≥ 25000 then
    if c < 32 then 16 else max 32 (min 128 (c / 2))
  else if dtNs > 10000 then
    if c > midCap then max midCap (c - 32) else c
  else if dtNs > 5000 then
    if c ≥ midCap then c
    else min midCap (c + if c ≥ 128 then 64 else 32)
  else
    if c ≥ midCap then min maxThr (c + 32)
    else min midCap (c + if c ≥ 128 then 64 else 32)

private def calm512Hyst2Core (midCap maxThr c dtNs : Nat) : Nat :=
  if dtNs ≥ 250000 then
    max 16 (min 128 (c / 2))
  else if dtNs ≥ 25000 then
    if c < 32 then 16 else max 32 (c / 2)
  else if dtNs > 10000 then
    if c > midCap then max midCap (c - 32) else c
  else if dtNs > 5000 then
    if c ≥ midCap then c
    else min midCap (c + if c ≥ 128 then 64 else 32)
  else
    if c ≥ midCap then min maxThr (c + 32)
    else min midCap (c + if c ≥ 128 then 64 else 32)

def calm512Hyst (curThr dtNs : Nat) (np hostCpus : Int) : Nat :=
  let maxThr := maxThrFor np hostCpus
  let midCap := midCapFor maxThr
  let c := clampTo 16 maxThr curThr
  calm512HystCore midCap maxThr c dtNs

def calm512Hyst2 (curThr dtNs : Nat) (np hostCpus : Int) : Nat :=
  let maxThr := maxThrFor np hostCpus
  let midCap := midCapFor maxThr
  let c := clampTo 16 maxThr curThr
  calm512Hyst2Core midCap maxThr c dtNs

private theorem clampTo_bounds (lo hi x : Nat) (h : lo ≤ hi) :
    lo ≤ clampTo lo hi x ∧ clampTo lo hi x ≤ hi := by
  unfold clampTo
  (try split) <;> (try split) <;> omega

private theorem clampTo_mono (lo hi x y : Nat) (h : lo ≤ hi) (hxy : x ≤ y) :
    clampTo lo hi x ≤ clampTo lo hi y := by
  unfold clampTo
  split <;> split <;> (try split) <;> (try split) <;> omega

private theorem clampTo_idem (lo hi x : Nat) (h : lo ≤ hi) :
    clampTo lo hi (clampTo lo hi x) = clampTo lo hi x := by
  unfold clampTo
  split <;> (try split) <;> (try split) <;> (try split) <;> omega

private theorem band_severe_bounds (c : Nat) :
    16 ≤ max 16 (min 128 (c / 2)) ∧ max 16 (min 128 (c / 2)) ≤ 128 := by omega

private theorem core2_bounds (midCap maxThr c dtNs : Nat)
    (hlo : 16 ≤ c) (hhi : c ≤ maxThr)
    (hmid : midCap = min maxThr 256)
    (hmax : maxThr = 512 ∨ maxThr = 32) :
    16 ≤ calm512Hyst2Core midCap maxThr c dtNs ∧
    calm512Hyst2Core midCap maxThr c dtNs ≤ maxThr := by
  unfold calm512Hyst2Core
  subst hmid
  by_cases hs : dtNs ≥ 250000
  · simp only [hs, ↓reduceIte]; rcases hmax with rfl | rfl <;> omega
  · by_cases hm : dtNs ≥ 25000
    · simp only [hs, hm, ↓reduceIte]; rcases hmax with rfl | rfl <;> split <;> omega
    · by_cases hw : dtNs > 10000
      · simp only [hs, hm, hw, ↓reduceIte]; rcases hmax with rfl | rfl <;> split <;> omega
      · by_cases hn : dtNs > 5000
        · simp only [hs, hm, hw, hn, ↓reduceIte]; rcases hmax with rfl | rfl <;> split <;> omega
        · simp only [hs, hm, hw, hn, ↓reduceIte]; rcases hmax with rfl | rfl <;> split <;> omega

private theorem core2_mono_cur (midCap maxThr c1 c2 dtNs : Nat)
    (h12 : c1 ≤ c2) (h1 : 16 ≤ c1) (h2 : c2 ≤ maxThr)
    (hmid : midCap = min maxThr 256)
    (hmax : maxThr = 512 ∨ maxThr = 32) :
    calm512Hyst2Core midCap maxThr c1 dtNs ≤
    calm512Hyst2Core midCap maxThr c2 dtNs := by
  unfold calm512Hyst2Core
  subst hmid
  by_cases hs : dtNs ≥ 250000
  · simp only [hs, ↓reduceIte]; omega
  · by_cases hm : dtNs ≥ 25000
    · simp only [hs, hm, ↓reduceIte]; split <;> split <;> omega
    · by_cases hw : dtNs > 10000
      · simp only [hs, hm, hw, ↓reduceIte]; split <;> split <;> omega
      · by_cases hn : dtNs > 5000
        · simp only [hs, hm, hw, hn, ↓reduceIte]
          rcases hmax with rfl | rfl <;> split <;> split <;> (try split) <;> (try split) <;> omega
        · simp only [hs, hm, hw, hn, ↓reduceIte]
          rcases hmax with rfl | rfl <;> split <;> split <;> (try split) <;> (try split) <;> omega

private theorem core2_band_le (midCap maxThr c : Nat)
    (hlo : 16 ≤ c) (hhi : c ≤ maxThr)
    (hmid : midCap = min maxThr 256)
    (hmax : maxThr = 512 ∨ maxThr = 32) :
    let bSev := max 16 (min 128 (c / 2))
    let bMod := if c < 32 then 16 else max 32 (c / 2)
    let bWarm := if c > midCap then max midCap (c - 32) else c
    let bNorm := if c ≥ midCap then c else min midCap (c + if c ≥ 128 then 64 else 32)
    let bDeep := if c ≥ midCap then min maxThr (c + 32) else min midCap (c + if c ≥ 128 then 64 else 32)
    bSev ≤ bMod ∧ bMod ≤ bWarm ∧ bWarm ≤ bNorm ∧ bNorm ≤ bDeep := by
  subst hmid
  rcases hmax with rfl | rfl <;>
  refine ⟨?_, ?_, ?_, ?_⟩ <;> (try split) <;> (try split) <;> (try split) <;> omega

private theorem core2_anti_dt (midCap maxThr c dt1 dt2 : Nat)
    (hdt : dt1 ≤ dt2) (hlo : 16 ≤ c) (hhi : c ≤ maxThr)
    (hmid : midCap = min maxThr 256)
    (hmax : maxThr = 512 ∨ maxThr = 32) :
    calm512Hyst2Core midCap maxThr c dt2 ≤
    calm512Hyst2Core midCap maxThr c dt1 := by
  have ⟨hsm, hmw, hwn, hnd⟩ := core2_band_le midCap maxThr c hlo hhi hmid hmax
  unfold calm512Hyst2Core
  by_cases s2 : dt2 ≥ 250000 <;> by_cases s1 : dt1 ≥ 250000
  · simp only [s2, s1, ↓reduceIte]; exact Nat.le_refl _
  · by_cases m1 : dt1 ≥ 25000
    · simp only [s2, s1, m1, ↓reduceIte]; exact hsm
    · by_cases w1 : dt1 > 10000
      · simp only [s2, s1, m1, w1, ↓reduceIte]; omega
      · by_cases n1 : dt1 > 5000 <;> simp only [s2, s1, m1, w1, n1, ↓reduceIte] <;> omega
  · omega
  · by_cases m2 : dt2 ≥ 25000 <;> by_cases m1 : dt1 ≥ 25000
    · simp only [s2, s1, m2, m1, ↓reduceIte]; exact Nat.le_refl _
    · by_cases w1 : dt1 > 10000
      · simp only [s2, s1, m2, m1, w1, ↓reduceIte]; exact hmw
      · by_cases n1 : dt1 > 5000 <;> simp only [s2, s1, m2, m1, w1, n1, ↓reduceIte] <;> omega
    · omega
    · by_cases w2 : dt2 > 10000 <;> by_cases w1 : dt1 > 10000
      · simp only [s2, s1, m2, m1, w2, w1, ↓reduceIte]; exact Nat.le_refl _
      · by_cases n1 : dt1 > 5000 <;> simp only [s2, s1, m2, m1, w2, w1, n1, ↓reduceIte] <;> omega
      · omega
      · by_cases n2 : dt2 > 5000 <;> by_cases n1 : dt1 > 5000
        · simp only [s2, s1, m2, m1, w2, w1, n2, n1, ↓reduceIte]; exact Nat.le_refl _
        · simp only [s2, s1, m2, m1, w2, w1, n2, n1, ↓reduceIte]; exact hnd
        · omega
        · simp only [s2, s1, m2, m1, w2, w1, n2, n1, ↓reduceIte]; exact Nat.le_refl _

private theorem maxThrFor_cases (np hostCpus : Int) :
    maxThrFor np hostCpus = 512 ∨ maxThrFor np hostCpus = 32 := by
  unfold maxThrFor
  split <;> simp

theorem calm512Hyst2_bounds_dedicated (curThr dtNs : Nat) (np hostCpus : Int)
    (hded : hostCpus > 0 ∧ np ≤ hostCpus) :
    16 ≤ calm512Hyst2 curThr dtNs np hostCpus ∧
    calm512Hyst2 curThr dtNs np hostCpus ≤ 512 := by
  unfold calm512Hyst2
  have hm : maxThrFor np hostCpus = 512 := by
    unfold maxThrFor; simp [hded.1, hded.2]
  rw [hm]
  have hc := clampTo_bounds 16 512 curThr (by omega)
  exact core2_bounds (midCapFor 512) 512 _ dtNs hc.1 hc.2 rfl (Or.inl rfl)

theorem calm512Hyst2_bounds_oversub (curThr dtNs : Nat) (np hostCpus : Int)
    (hov : ¬(hostCpus > 0 ∧ np ≤ hostCpus)) :
    16 ≤ calm512Hyst2 curThr dtNs np hostCpus ∧
    calm512Hyst2 curThr dtNs np hostCpus ≤ 32 := by
  unfold calm512Hyst2
  have hm : maxThrFor np hostCpus = 32 := by
    unfold maxThrFor
    split
    · next h =>
      simp only [Bool.and_eq_true, decide_eq_true_eq] at h
      exact absurd h hov
    · rfl
  rw [hm]
  have hc := clampTo_bounds 16 32 curThr (by omega)
  exact core2_bounds (midCapFor 32) 32 _ dtNs hc.1 hc.2 rfl (Or.inr rfl)

theorem calm512Hyst2_u16_safe (curThr dtNs : Nat) (np hostCpus : Int) :
    calm512Hyst2 curThr dtNs np hostCpus ≤ 65535 := by
  by_cases h : hostCpus > 0 ∧ np ≤ hostCpus
  · have := (calm512Hyst2_bounds_dedicated curThr dtNs np hostCpus h).2; omega
  · have := (calm512Hyst2_bounds_oversub curThr dtNs np hostCpus h).2; omega

theorem calm512Hyst2_mono_cur (c1 c2 dtNs : Nat) (np hostCpus : Int) (h12 : c1 ≤ c2) :
    calm512Hyst2 c1 dtNs np hostCpus ≤ calm512Hyst2 c2 dtNs np hostCpus := by
  unfold calm512Hyst2
  have hmc := maxThrFor_cases np hostCpus
  have hge : 16 ≤ maxThrFor np hostCpus := by rcases hmc with h | h <;> omega
  have hb1 := clampTo_bounds 16 (maxThrFor np hostCpus) c1 hge
  have hb2 := clampTo_bounds 16 (maxThrFor np hostCpus) c2 hge
  exact core2_mono_cur _ _ _ _ dtNs (clampTo_mono _ _ c1 c2 hge h12) hb1.1 hb2.2 rfl hmc

theorem calm512Hyst2_anti_dt (curThr dt1 dt2 : Nat) (np hostCpus : Int) (hdt : dt1 ≤ dt2) :
    calm512Hyst2 curThr dt2 np hostCpus ≤ calm512Hyst2 curThr dt1 np hostCpus := by
  unfold calm512Hyst2
  have hmc := maxThrFor_cases np hostCpus
  have hge : 16 ≤ maxThrFor np hostCpus := by rcases hmc with h | h <;> omega
  have hb := clampTo_bounds 16 (maxThrFor np hostCpus) curThr hge
  exact core2_anti_dt _ _ _ dt1 dt2 hdt hb.1 hb.2 rfl hmc

theorem calm512Hyst2_bimonotone (c1 c2 dt1 dt2 : Nat) (np hostCpus : Int)
    (hc : c1 ≤ c2) (hdt : dt1 ≤ dt2) :
    calm512Hyst2 c1 dt2 np hostCpus ≤ calm512Hyst2 c2 dt1 np hostCpus :=
  Nat.le_trans
    (calm512Hyst2_mono_cur c1 c2 dt2 np hostCpus hc)
    (calm512Hyst2_anti_dt c2 dt1 dt2 np hostCpus hdt)

theorem calm512Hyst2_preclamp_idem (curThr dtNs : Nat) (np hostCpus : Int) :
    calm512Hyst2 (clampTo 16 (maxThrFor np hostCpus) curThr) dtNs np hostCpus =
    calm512Hyst2 curThr dtNs np hostCpus := by
  unfold calm512Hyst2
  dsimp only
  have hmc := maxThrFor_cases np hostCpus
  have hge : 16 ≤ maxThrFor np hostCpus := by rcases hmc with h | h <;> omega
  rw [clampTo_idem 16 (maxThrFor np hostCpus) curThr hge]

theorem calm512Hyst2_dominates_hyst (curThr dtNs : Nat) (np hostCpus : Int) :
    calm512Hyst curThr dtNs np hostCpus ≤ calm512Hyst2 curThr dtNs np hostCpus := by
  unfold calm512Hyst calm512Hyst2 calm512HystCore calm512Hyst2Core
  by_cases hs : dtNs ≥ 250000 <;> simp [hs]
  by_cases hm : dtNs ≥ 25000 <;> simp [hm]
  (repeat split) <;> omega

theorem calm512Hyst2_eq_hyst_oversub (curThr dtNs : Nat) (np hostCpus : Int)
    (hov : ¬(hostCpus > 0 ∧ np ≤ hostCpus)) :
    calm512Hyst2 curThr dtNs np hostCpus = calm512Hyst curThr dtNs np hostCpus := by
  unfold calm512Hyst2 calm512Hyst
  have hm : maxThrFor np hostCpus = 32 := by
    unfold maxThrFor
    split
    · next h =>
      simp only [Bool.and_eq_true, decide_eq_true_eq] at h
      exact absurd h hov
    · rfl
  rw [hm]
  have hb := clampTo_bounds 16 32 curThr (by omega)
  unfold calm512Hyst2Core calm512HystCore
  by_cases hs : dtNs ≥ 250000 <;> simp [hs]
  by_cases hmod : dtNs ≥ 25000 <;> simp [hmod]
  split <;> omega

theorem calm512Hyst2_eq_hyst_outside_mod_hi (curThr dtNs : Nat) (np hostCpus : Int)
    (hout : ¬(25000 ≤ dtNs ∧ dtNs < 250000 ∧ curThr > 256)) :
    calm512Hyst2 curThr dtNs np hostCpus = calm512Hyst curThr dtNs np hostCpus := by
  unfold calm512Hyst2 calm512Hyst calm512Hyst2Core calm512HystCore
  by_cases hs : dtNs ≥ 250000 <;> simp [hs]
  by_cases hmod : dtNs ≥ 25000 <;> simp [hmod]
  have hcle : clampTo 16 (maxThrFor np hostCpus) curThr ≤ 256 := by
    unfold clampTo
    have hmc := maxThrFor_cases np hostCpus
    rcases hmc with h | h <;> rw [h] <;> split <;> (try split) <;> omega
  split <;> omega

theorem calm512Hyst2_severe_512_to_128 (dtNs : Nat) (np hostCpus : Int)
    (hded : hostCpus > 0 ∧ np ≤ hostCpus) (hs : dtNs ≥ 250000) :
    calm512Hyst2 512 dtNs np hostCpus = 128 := by
  unfold calm512Hyst2
  have hm : maxThrFor np hostCpus = 512 := by unfold maxThrFor; simp [hded.1, hded.2]
  rw [hm]; unfold clampTo calm512Hyst2Core; simp [hs]

theorem calm512Hyst2_moderate_512_to_256 (dtNs : Nat) (np hostCpus : Int)
    (hded : hostCpus > 0 ∧ np ≤ hostCpus) (h1 : dtNs ≥ 25000) (h2 : dtNs < 250000) :
    calm512Hyst2 512 dtNs np hostCpus = 256 := by
  unfold calm512Hyst2
  have hm : maxThrFor np hostCpus = 512 := by unfold maxThrFor; simp [hded.1, hded.2]
  rw [hm]; unfold clampTo calm512Hyst2Core
  have hns : ¬(dtNs ≥ 250000) := by omega
  simp [hns, h1]

theorem calm512Hyst2_strictly_above_hyst_512_mod (dtNs : Nat) (np hostCpus : Int)
    (hded : hostCpus > 0 ∧ np ≤ hostCpus) (h1 : dtNs ≥ 25000) (h2 : dtNs < 250000) :
    calm512Hyst 512 dtNs np hostCpus < calm512Hyst2 512 dtNs np hostCpus := by
  rw [calm512Hyst2_moderate_512_to_256 dtNs np hostCpus hded h1 h2]
  unfold calm512Hyst
  have hm : maxThrFor np hostCpus = 512 := by unfold maxThrFor; simp [hded.1, hded.2]
  rw [hm]; unfold clampTo calm512HystCore
  have hns : ¬(dtNs ≥ 250000) := by omega
  simp [hns, h1]

theorem calm512Hyst2_two_step_mod_512_to_128 (d1 d2 : Nat) (np hostCpus : Int)
    (hded : hostCpus > 0 ∧ np ≤ hostCpus)
    (h1a : d1 ≥ 25000) (h1b : d1 < 250000)
    (h2a : d2 ≥ 25000) (h2b : d2 < 250000) :
    calm512Hyst2 (calm512Hyst2 512 d1 np hostCpus) d2 np hostCpus = 128 := by
  rw [calm512Hyst2_moderate_512_to_256 d1 np hostCpus hded h1a h1b]
  unfold calm512Hyst2
  have hm : maxThrFor np hostCpus = 512 := by unfold maxThrFor; simp [hded.1, hded.2]
  rw [hm]; unfold clampTo calm512Hyst2Core
  have hns : ¬(d2 ≥ 250000) := by omega
  simp [hns, h2a]

theorem calm512Hyst2_fixed_points_dedicated (np hostCpus : Int)
    (hded : hostCpus > 0 ∧ np ≤ hostCpus) :
    calm512Hyst2 16 250000 np hostCpus = 16 ∧
    calm512Hyst2 32 25000 np hostCpus = 32 ∧
    calm512Hyst2 256 15000 np hostCpus = 256 ∧
    calm512Hyst2 256 8000 np hostCpus = 256 ∧
    calm512Hyst2 512 4000 np hostCpus = 512 := by
  have hm : maxThrFor np hostCpus = 512 := by unfold maxThrFor; simp [hded.1, hded.2]
  simp [calm512Hyst2, hm, midCapFor, clampTo, calm512Hyst2Core]

theorem calm512Hyst2_deep_calm_8_steps_256_to_512 :
    let step := fun x => calm512Hyst2 x 4000 12 12
    step (step (step (step (step (step (step (step 256))))))) = 512 := by
  decide

theorem calm512Hyst2_warm_8_steps_512_to_256 :
    let step := fun x => calm512Hyst2 x 15000 12 12
    step (step (step (step (step (step (step (step 512))))))) = 256 := by
  decide

theorem calm512Hyst2_mod_4_steps_512_to_32 :
    let step := fun x => calm512Hyst2 x 50000 12 12
    step (step (step (step 512))) = 32 := by
  decide

theorem calm512Hyst2_normal_calm_holds_above_256 (c dtNs : Nat) (np hostCpus : Int)
    (hded : hostCpus > 0 ∧ np ≤ hostCpus)
    (hc1 : 256 ≤ c) (hc2 : c ≤ 512)
    (hd1 : 5000 < dtNs) (hd2 : dtNs ≤ 10000) :
    calm512Hyst2 c dtNs np hostCpus = c := by
  unfold calm512Hyst2
  have hm : maxThrFor np hostCpus = 512 := by unfold maxThrFor; simp [hded.1, hded.2]
  rw [hm]; unfold midCapFor clampTo calm512Hyst2Core
  have hns : ¬(dtNs ≥ 250000) := by omega
  have hnm : ¬(dtNs ≥ 25000) := by omega
  have hnw : ¬(dtNs > 10000) := by omega
  simp only [hns, hnm, hnw, hd1, ↓reduceIte]
  split <;> (try split) <;> (try split) <;> omega

/-! ## 2. Exact Tagged-Fixnum 28-Stripe LFQ Byte-Offset Bijection -/

def lfqPhysSlotCl28Fast (idx : Nat) : Nat :=
  let within := (((idx / 4) + 1) * 73) / 512
  let stripe := idx - within * 28
  48 + stripe * 16 + within

def lfqPhysSlotByteOffCl28Raw (idxRaw : Nat) : Nat :=
  let within := (((idxRaw / 32) + 1) * 73) / 512
  let stripeB := idxRaw - within * 224
  384 + stripeB * 16 + within * 8

theorem lfq_within_exact_below_2072 (idx : Nat) (h : idx < 2072) :
    (((idx / 4) + 1) * 73) / 512 = idx / 28 := by
  omega

theorem lfqPhysSlotByteOffCl28Raw_eq_fast_mul8 (idx : Nat) (h : idx < 2072) :
    lfqPhysSlotByteOffCl28Raw (idx * 8) = lfqPhysSlotCl28Fast idx * 8 := by
  unfold lfqPhysSlotByteOffCl28Raw lfqPhysSlotCl28Fast
  dsimp only
  have hd : idx * 8 / 32 = idx / 4 := by omega
  rw [hd]
  have hw : (((idx / 4) + 1) * 73) / 512 = idx / 28 := by omega
  have hle : (idx / 28) * 28 ≤ idx := Nat.div_mul_le_self idx 28
  rw [hw]
  omega

theorem lfqPhysSlotByteOffCl28Raw_eq_divmod (idx : Nat) (h : idx < 448) :
    lfqPhysSlotByteOffCl28Raw (idx * 8) = (48 + (idx % 28) * 16 + idx / 28) * 8 := by
  rw [lfqPhysSlotByteOffCl28Raw_eq_fast_mul8 idx (by omega)]
  unfold lfqPhysSlotCl28Fast
  dsimp only
  have hw : (((idx / 4) + 1) * 73) / 512 = idx / 28 := by omega
  rw [hw]
  omega

theorem lfqPhysSlotByteOffCl28Raw_aligned (idx : Nat) (h : idx < 448) :
    lfqPhysSlotByteOffCl28Raw (idx * 8) % 8 = 0 := by
  rw [lfqPhysSlotByteOffCl28Raw_eq_divmod idx h]; omega

theorem lfqPhysSlotByteOffCl28Raw_bounds (idx : Nat) (h : idx < 448) :
    384 ≤ lfqPhysSlotByteOffCl28Raw (idx * 8) ∧
    lfqPhysSlotByteOffCl28Raw (idx * 8) < 3968 := by
  rw [lfqPhysSlotByteOffCl28Raw_eq_divmod idx h]; omega

theorem lfqPhysSlotByteOffCl28Raw_injective (i j : Nat) (hi : i < 448) (hj : j < 448)
    (heq : lfqPhysSlotByteOffCl28Raw (i * 8) = lfqPhysSlotByteOffCl28Raw (j * 8)) :
    i = j := by
  rw [lfqPhysSlotByteOffCl28Raw_eq_divmod i hi, lfqPhysSlotByteOffCl28Raw_eq_divmod j hj] at heq
  omega

theorem lfqPhysSlotByteOffCl28Raw_surjective (slot : Nat) (hlo : 48 ≤ slot) (hhi : slot < 496) :
    ∃ idx : Nat, idx < 448 ∧ lfqPhysSlotByteOffCl28Raw (idx * 8) = slot * 8 := by
  let off := slot - 48
  let stripe := off / 16
  let within := off % 16
  refine ⟨within * 28 + stripe, by omega, ?_⟩
  rw [lfqPhysSlotByteOffCl28Raw_eq_divmod _ (by omega)]
  omega

theorem lfqPhysSlotByteOffCl28Raw_boundaries :
    lfqPhysSlotByteOffCl28Raw 0 = 384 ∧
    lfqPhysSlotByteOffCl28Raw 8 = 512 ∧
    lfqPhysSlotByteOffCl28Raw (27 * 8) = 3840 ∧
    lfqPhysSlotByteOffCl28Raw (28 * 8) = 392 ∧
    lfqPhysSlotByteOffCl28Raw (447 * 8) = 3960 := by
  decide

/-! ## 3. Tagged-Fixnum Open-Ticket & Seal-Edge Partition -/

def lfqEnqTicketOpenRaw (tRaw capRaw : Int) : Bool :=
  capRaw > 0 && tRaw ≥ 0 && tRaw < capRaw

def lfqEnqOpenLastRaw (tRaw lastRaw capRaw : Int) : Bool :=
  capRaw > 0 && lastRaw < capRaw && tRaw == lastRaw

def lfqEnqClosedFirstRaw (tRaw capRaw : Int) : Bool :=
  capRaw > 0 && tRaw == capRaw

theorem lfqEnqTicketOpenRaw_scale_iso (t cap s : Int) (hs : s > 0) :
    lfqEnqTicketOpenRaw (t * s) (cap * s) = (cap > 0 && t ≥ 0 && t < cap) := by
  unfold lfqEnqTicketOpenRaw
  by_cases hc : cap > 0 <;> by_cases ht0 : t ≥ 0 <;> by_cases htc : t < cap
  · have h1 : cap * s > 0 := Int.mul_pos hc hs
    have h2 : t * s ≥ 0 := Int.mul_nonneg ht0 (Int.le_of_lt hs)
    have h3 : t * s < cap * s := Int.mul_lt_mul_of_pos_right htc hs
    simp [hc, ht0, htc, h1, h2, h3]
  · have h3 : ¬(t * s < cap * s) := by
      have : cap * s ≤ t * s := Int.mul_le_mul_of_nonneg_right (by omega) (Int.le_of_lt hs)
      omega
    simp [hc, ht0, htc, h3]
  · have h2 : ¬(t * s ≥ 0) := by
      have : t * s < 0 := by
        have := Int.mul_lt_mul_of_pos_right (show t < 0 by omega) hs
        simpa using this
      omega
    simp [hc, ht0, htc, h2]
  · have h2 : ¬(t * s ≥ 0) := by
      have := Int.mul_lt_mul_of_pos_right (show t < 0 by omega) hs
      simp at this; omega
    simp [hc, ht0, htc, h2]
  · have h1 : ¬(cap * s > 0) := by
      have := Int.mul_le_mul_of_nonneg_right (show cap ≤ 0 by omega) (Int.le_of_lt hs)
      simp at this; omega
    simp [hc, h1]
  · have h1 : ¬(cap * s > 0) := by
      have := Int.mul_le_mul_of_nonneg_right (show cap ≤ 0 by omega) (Int.le_of_lt hs)
      simp at this; omega
    simp [hc, h1]
  · have h1 : ¬(cap * s > 0) := by
      have := Int.mul_le_mul_of_nonneg_right (show cap ≤ 0 by omega) (Int.le_of_lt hs)
      simp at this; omega
    simp [hc, h1]
  · have h1 : ¬(cap * s > 0) := by
      have := Int.mul_le_mul_of_nonneg_right (show cap ≤ 0 by omega) (Int.le_of_lt hs)
      simp at this; omega
    simp [hc, h1]

theorem lfqEnqTicketOpenRaw_nonpos_cap (tRaw capRaw : Int) (h : capRaw ≤ 0) :
    lfqEnqTicketOpenRaw tRaw capRaw = false := by
  unfold lfqEnqTicketOpenRaw
  have : ¬(capRaw > 0) := by omega
  simp [this]

theorem lfqEnqTicketOpenRaw_disjoint_closedFirst (tRaw capRaw : Int) :
    !(lfqEnqTicketOpenRaw tRaw capRaw && lfqEnqClosedFirstRaw tRaw capRaw) = true := by
  unfold lfqEnqTicketOpenRaw lfqEnqClosedFirstRaw
  by_cases h : tRaw = capRaw
  · subst h; simp
  · have hb : (tRaw == capRaw) = false := beq_eq_false_iff_ne.mpr h
    simp [hb]

theorem lfqEnqOpenLastRaw_implies_open (tRaw lastRaw capRaw : Int) (hl : lastRaw ≥ 0)
    (h : lfqEnqOpenLastRaw tRaw lastRaw capRaw = true) :
    lfqEnqTicketOpenRaw tRaw capRaw = true := by
  unfold lfqEnqOpenLastRaw at h
  unfold lfqEnqTicketOpenRaw
  simp only [Bool.and_eq_true, decide_eq_true_eq, beq_iff_eq] at h ⊢
  omega

/-! ## 4. Direct LFQ Slot Value Predicate -/

def lfqSlotState (rawVal emptySent delSent : UInt64) : Nat :=
  if rawVal == emptySent then 0
  else if rawVal == delSent then 1
  else 2

def lfqSlotIsValue (rawVal emptySent delSent : UInt64) : Bool :=
  rawVal != emptySent && rawVal != delSent

theorem lfqSlotIsValue_iff_state_two (rawVal emptySent delSent : UInt64) :
    lfqSlotIsValue rawVal emptySent delSent = (lfqSlotState rawVal emptySent delSent == 2) := by
  unfold lfqSlotIsValue lfqSlotState
  by_cases h1 : rawVal = emptySent
  · subst h1; simp
  · by_cases h2 : rawVal = delSent
    · subst h2; simp [beq_eq_false_iff_ne.mpr h1]
    · simp [beq_eq_false_iff_ne.mpr h1, beq_eq_false_iff_ne.mpr h2]
      exact ⟨h1, h2⟩

theorem lfqSlotIsValue_false_on_sentinels (emptySent delSent : UInt64) :
    lfqSlotIsValue emptySent emptySent delSent = false ∧
    lfqSlotIsValue delSent emptySent delSent = false := by
  simp [lfqSlotIsValue]

theorem lfqSlotIsValue_symm_sentinels (rawVal s1 s2 : UInt64) :
    lfqSlotIsValue rawVal s1 s2 = lfqSlotIsValue rawVal s2 s1 := by
  unfold lfqSlotIsValue
  exact Bool.and_comm _ _

/-! ## 5. Zero-Shift Tagged-Fixnum Chase-Lev Ring-Buffer Byte Offset -/

def wsSlotByteOffRaw (idxRaw maskRaw : BitVec 64) : BitVec 64 :=
  idxRaw &&& maskRaw

theorem wsSlotByteOffRaw_shift_iso (idx mask : BitVec 64) (k : Nat) :
    wsSlotByteOffRaw (idx <<< k) (mask <<< k) = (idx &&& mask) <<< k := by
  unfold wsSlotByteOffRaw
  ext i
  simp [BitVec.getElem_and, BitVec.getElem_shiftLeft]
  by_cases h : i < k <;> simp [h]

theorem wsSlotByteOffRaw_aligned_8 (idx mask : BitVec 64) :
    (wsSlotByteOffRaw (idx <<< 3) (mask <<< 3)).toNat % 8 = 0 := by
  rw [wsSlotByteOffRaw_shift_iso, BitVec.toNat_shiftLeft]
  have hsh : (idx &&& mask).toNat <<< 3 = (idx &&& mask).toNat * 8 := by
    rw [Nat.shiftLeft_eq]
  rw [hsh]
  omega

theorem wsSlotByteOffRaw_bound_pow2 (idx : Nat) (p : Nat) (hp : p ≤ 60) :
    let cap := 2 ^ p
    let mask : BitVec 64 := BitVec.ofNat 64 (cap - 1)
    let iv : BitVec 64 := BitVec.ofNat 64 idx
    (wsSlotByteOffRaw (iv <<< 3) (mask <<< 3)).toNat < cap * 8 := by
  intro cap mask iv
  rw [wsSlotByteOffRaw_shift_iso]
  have hcap_pos : 0 < cap := Nat.two_pow_pos p
  have hcap_lt : cap * 8 < 2 ^ 64 := by
    have : 2 ^ p * 2 ^ 3 ≤ 2 ^ 63 := by
      rw [← Nat.pow_add]; exact Nat.pow_le_pow_right (by omega) (by omega)
    omega
  have hand_le : (iv &&& mask).toNat ≤ mask.toNat := by
    rw [BitVec.toNat_and]; exact Nat.and_le_right
  have hmask_eq : mask.toNat = cap - 1 := by
    change (cap - 1) % 2 ^ 64 = cap - 1
    exact Nat.mod_eq_of_lt (by omega)
  have hlt : (iv &&& mask).toNat < cap := by omega
  rw [BitVec.toNat_shiftLeft]
  have hsh : (iv &&& mask).toNat <<< 3 = (iv &&& mask).toNat * 8 := by
    rw [Nat.shiftLeft_eq]
  rw [hsh, Nat.mod_eq_of_lt (by omega)]
  omega

theorem wsSlotByteOffRaw_nat_periodic (idx : Nat) (p : Nat) :
    let cap := 2 ^ p
    let mask := cap - 1
    (((idx + cap) &&& mask) * 8) = ((idx &&& mask) * 8) := by
  intro cap mask
  have h : (idx + 2 ^ p) &&& (2 ^ p - 1) = idx &&& (2 ^ p - 1) := by
    rw [Nat.and_two_pow_sub_one_eq_mod, Nat.and_two_pow_sub_one_eq_mod, Nat.add_mod_right]
  exact congrArg (· * 8) h

/-! ## 6. Tagged-Fixnum Single-Step Chase-Lev Initial Steal Retry Guard -/

def wsStealRetryDepthTiered (prevT t b minSingle minDual : Int) : Nat :=
  if prevT ≤ t || prevT ≥ b then 0
  else
    let diff := prevT - t
    let rem := b - prevT
    if diff == 1 then
      if minSingle ≤ 0 then 1 else if rem > minSingle then 1 else 0
    else if diff == 2 && minDual ≥ 0 then
      if rem > minDual then 2 else 0
    else 0

def wsStealRawRetrySingle (prevTRaw tRaw bRaw stepRaw minRaw : Int) : Bool :=
  if stepRaw ≤ 0 || prevTRaw ≤ tRaw || prevTRaw ≥ bRaw then false
  else if prevTRaw - tRaw != stepRaw then false
  else if minRaw ≤ 0 then true
  else (bRaw - prevTRaw) > minRaw

theorem wsStealRawRetrySingle_nonpos_step (prevT t b step minR : Int) (hs : step ≤ 0) :
    wsStealRawRetrySingle prevT t b step minR = false := by
  unfold wsStealRawRetrySingle; simp [hs]

theorem wsStealRawRetrySingle_rejects_storm (prevT t b step minR : Int)
    (hs : step > 0) (hstorm : prevT - t ≥ 2 * step) :
    wsStealRawRetrySingle prevT t b step minR = false := by
  unfold wsStealRawRetrySingle
  have hne : prevT - t ≠ step := by omega
  (repeat split) <;> simp_all [bne_iff_ne]

theorem wsStealRawRetrySingle_rejects_thin (prevT t b step minR : Int)
    (hmin : minR > 0) (hthin : b - prevT ≤ minR) :
    wsStealRawRetrySingle prevT t b step minR = false := by
  unfold wsStealRawRetrySingle
  have hng : ¬((b - prevT) > minR) := by omega
  (repeat split) <;> simp_all

theorem wsStealRawRetrySingle_accepts_unit_deep (t b step minR : Int)
    (hs : step > 0) (hdeep : b - (t + step) > max 0 minR) :
    wsStealRawRetrySingle (t + step) t b step minR = true := by
  unfold wsStealRawRetrySingle
  have h1 : ¬(step ≤ 0) := by omega
  have h2 : ¬(t + step ≤ t) := by omega
  have h3 : ¬(t + step ≥ b) := by omega
  have h4 : (t + step) - t = step := by omega
  have h5 : b - (t + step) > minR := by omega
  by_cases hm : minR ≤ 0 <;> simp [h1, h2, h3, h4, hm, h5]

private theorem int_mul_le_iff_of_pos {x y s : Int} (hs : s > 0) :
    (x * s ≤ y * s) ↔ (x ≤ y) := by
  constructor
  · intro h
    by_cases hle : x ≤ y
    · exact hle
    · have hgt : y < x := by omega
      have := Int.mul_lt_mul_of_pos_right hgt hs
      omega
  · intro h; exact Int.mul_le_mul_of_nonneg_right h (Int.le_of_lt hs)

private theorem int_mul_lt_iff_of_pos {x y s : Int} (hs : s > 0) :
    (x * s < y * s) ↔ (x < y) := by
  constructor
  · intro h
    by_cases hlt : x < y
    · exact hlt
    · have hge : y ≤ x := by omega
      have := Int.mul_le_mul_of_nonneg_right hge (Int.le_of_lt hs)
      omega
  · intro h; exact Int.mul_lt_mul_of_pos_right h hs

theorem wsStealRawRetrySingle_scale_iso (prevT t b minSingle s : Int) (hs : s > 0) :
    wsStealRawRetrySingle (prevT * s) (t * s) (b * s) s (minSingle * s) =
    (wsStealRetryDepthTiered prevT t b minSingle (-1) != 0) := by
  unfold wsStealRawRetrySingle wsStealRetryDepthTiered
  have hns : ¬(s ≤ 0) := by omega
  have hsub1 : prevT * s - t * s = (prevT - t) * s := by rw [Int.sub_mul]
  have hsub2 : b * s - prevT * s = (b - prevT) * s := by rw [Int.sub_mul]
  have heq1 : ((prevT - t) * s = s) ↔ (prevT - t = 1) := by
    constructor
    · intro h
      have h' : (prevT - t) * s = 1 * s := by simpa using h
      exact Int.eq_of_mul_eq_mul_right (by omega) h'
    · intro h; rw [h]; simp
  have hmin0 : (minSingle * s ≤ 0) ↔ (minSingle ≤ 0) := by
    have := int_mul_le_iff_of_pos (x := minSingle) (y := 0) hs; simpa using this
  have hgt_min : ((b - prevT) * s > minSingle * s) ↔ (b - prevT > minSingle) :=
    int_mul_lt_iff_of_pos hs
  by_cases h1 : prevT ≤ t
  · have h1' : prevT * s ≤ t * s := (int_mul_le_iff_of_pos hs).mpr h1
    simp [h1, h1']
  · by_cases h2 : prevT ≥ b
    · have h2' : prevT * s ≥ b * s := (int_mul_le_iff_of_pos hs).mpr h2
      simp [h1, h2, h2']
    · have h1' : ¬(prevT * s ≤ t * s) := fun x => h1 ((int_mul_le_iff_of_pos hs).mp x)
      have h2' : ¬(prevT * s ≥ b * s) := fun x => h2 ((int_mul_le_iff_of_pos hs).mp x)
      by_cases hd : prevT - t = 1
      · have hd' : prevT * s - t * s = s := by rw [hsub1, hd]; simp
        by_cases hm : minSingle ≤ 0
        · have hm' : minSingle * s ≤ 0 := hmin0.mpr hm
          simp [hns, h1, h2, h1', h2', hd, hd', hm, hm']
        · have hm' : ¬(minSingle * s ≤ 0) := fun x => hm (hmin0.mp x)
          by_cases hr : b - prevT > minSingle
          · have hr' : b * s - prevT * s > minSingle * s := by rw [hsub2]; exact hgt_min.mpr hr
            simp [hns, h1, h2, h1', h2', hd, hd', hm, hm', hr, hr']
          · have hr' : ¬(b * s - prevT * s > minSingle * s) := by
              rw [hsub2]; exact fun x => hr (hgt_min.mp x)
            simp [hns, h1, h2, h1', h2', hd, hd', hm, hm', hr, hr']
      · have hd' : prevT * s - t * s ≠ s := by rw [hsub1]; exact fun x => hd (heq1.mp x)
        have hbf : (prevT - t == 1) = false := beq_eq_false_iff_ne.mpr hd
        simp [hns, h1, h2, h1', h2', hd', hbf]

/-! ## 7. Tagged-Fixnum Three-Way Chase-Lev Dekker Owner-Pop Classifier -/

def wsPopRawState (tRaw bRaw : Int) : Nat :=
  if tRaw > bRaw then 0 else if tRaw == bRaw then 1 else 2

theorem wsPopRawState_range (tRaw bRaw : Int) :
    wsPopRawState tRaw bRaw ≤ 2 := by
  unfold wsPopRawState; split <;> (try split) <;> omega

theorem wsPopRawState_partition (tRaw bRaw : Int) :
    (wsPopRawState tRaw bRaw = 0 ↔ tRaw > bRaw) ∧
    (wsPopRawState tRaw bRaw = 1 ↔ tRaw = bRaw) ∧
    (wsPopRawState tRaw bRaw = 2 ↔ tRaw < bRaw) := by
  unfold wsPopRawState
  refine ⟨?_, ?_, ?_⟩
  · by_cases h1 : tRaw > bRaw
    · simp [h1]
    · by_cases h2 : tRaw = bRaw <;> simp [h1, h2]
  · by_cases h1 : tRaw > bRaw
    · simp [h1]; omega
    · by_cases h2 : tRaw = bRaw <;> simp [h1, h2]
  · by_cases h1 : tRaw > bRaw
    · simp [h1]; omega
    · by_cases h2 : tRaw = bRaw
      · simp [h2]
      · have : tRaw < bRaw := by omega
        simp [h1, beq_eq_false_iff_ne.mpr h2, this]

theorem wsPopRawState_scale_iso (t b s : Int) (hs : s > 0) :
    wsPopRawState (t * s) (b * s) = wsPopRawState t b := by
  unfold wsPopRawState
  by_cases h1 : t > b
  · have h1' : t * s > b * s := Int.mul_lt_mul_of_pos_right h1 hs
    simp [h1, h1']
  · by_cases h2 : t = b
    · subst h2; simp
    · have hlt : t < b := by omega
      have h1' : ¬(t * s > b * s) := by
        have := Int.mul_lt_mul_of_pos_right hlt hs; omega
      have h2' : t * s ≠ b * s := fun heq => h2 (Int.eq_of_mul_eq_mul_right (by omega) heq)
      simp [h1, h1', beq_eq_false_iff_ne.mpr h2, beq_eq_false_iff_ne.mpr h2']

/-! ## 8. Tagged-Fixnum Chase-Lev Owner-Push Capacity Guard -/

def wsPushRawFull (bRaw cachedTRaw capRaw : Int) : Bool :=
  if capRaw ≤ 0 then true
  else if bRaw < cachedTRaw then false
  else (bRaw - cachedTRaw) ≥ capRaw

theorem wsPushRawFull_nonpos_cap (b ct cap : Int) (h : cap ≤ 0) :
    wsPushRawFull b ct cap = true := by
  unfold wsPushRawFull; simp [h]

theorem wsPushRawFull_iff_sub_ge (b ct cap : Int) (hcap : cap > 0) :
    wsPushRawFull b ct cap = decide (b - ct ≥ cap) := by
  unfold wsPushRawFull
  have hnc : ¬(cap ≤ 0) := by omega
  by_cases hlt : b < ct
  · have : ¬(b - ct ≥ cap) := by omega
    simp [hnc, hlt, this]
  · simp [hnc, hlt]

theorem wsPushRawFull_scale_iso (b ct cap s : Int) (hs : s > 0) :
    wsPushRawFull (b * s) (ct * s) (cap * s) = wsPushRawFull b ct cap := by
  by_cases hc : cap ≤ 0
  · have hc' : cap * s ≤ 0 := by
      have := Int.mul_le_mul_of_nonneg_right hc (Int.le_of_lt hs); simpa using this
    rw [wsPushRawFull_nonpos_cap _ _ _ hc', wsPushRawFull_nonpos_cap _ _ _ hc]
  · have hcp : cap > 0 := by omega
    have hcp' : cap * s > 0 := Int.mul_pos hcp hs
    rw [wsPushRawFull_iff_sub_ge _ _ _ hcp', wsPushRawFull_iff_sub_ge _ _ _ hcp, ← Int.sub_mul]
    by_cases h : b - ct ≥ cap
    · have h' : (b - ct) * s ≥ cap * s := Int.mul_le_mul_of_nonneg_right h (Int.le_of_lt hs)
      simp [h, h']
    · have h' : ¬((b - ct) * s ≥ cap * s) := by
        have := Int.mul_lt_mul_of_pos_right (show b - ct < cap by omega) hs; omega
      simp [h, h']

theorem wsPushRawFull_mono_b (b1 b2 ct cap : Int) (hb : b1 ≤ b2)
    (h1 : wsPushRawFull b1 ct cap = true) :
    wsPushRawFull b2 ct cap = true := by
  unfold wsPushRawFull at h1 ⊢
  (repeat split) <;> simp_all <;> omega

theorem wsPushRawFull_anti_ct (b ct1 ct2 cap : Int) (hct : ct1 ≤ ct2)
    (h2 : wsPushRawFull b ct2 cap = true) :
    wsPushRawFull b ct1 cap = true := by
  unfold wsPushRawFull at h2 ⊢
  (repeat split) <;> simp_all <;> omega

/-! ## 9. Non-Degenerate `BitVec 32` Xorshift32 Backoff PRNG Step -/

def xorshift32 (r : BitVec 32) : BitVec 32 :=
  let r1 := r ^^^ (r <<< 13)
  let r2 := r1 ^^^ (r1 >>> 17)
  r2 ^^^ (r2 <<< 5)

def wsRetryRngStep (rng psSeed : BitVec 32) : BitVec 32 :=
  let r0 :=
    if rng == 0#32 then
      let s := psSeed ^^^ 0x9e3779b9#32
      if s == 0#32 then 0x9e3779b9#32 else s
    else rng
  xorshift32 r0

private theorem xor_shl_eq_zero_imp (x : BitVec 32) (k : Nat) (hk : 0 < k)
    (h : x ^^^ (x <<< k) = 0#32) : x = 0#32 := by
  have hbit : ∀ i : Nat, (hi : i < 32) → x[i] = false := by
    intro i
    induction i using Nat.strongRecOn with
    | ind i ih =>
      intro hi
      have h0 := congrArg (fun v : BitVec 32 => v[i]) h
      simp [BitVec.getElem_xor, BitVec.getElem_shiftLeft] at h0
      by_cases hik : i < k
      · simp [hik] at h0; exact h0
      · simp [hik] at h0
        have hp : x[i - k] = false := ih (i - k) (by omega) (by omega)
        simp [hp] at h0; exact h0
  ext i hi; simp [hbit i hi]

private theorem xor_shr_eq_zero_imp (x : BitVec 32) (k : Nat) (hk : 0 < k)
    (h : x ^^^ (x >>> k) = 0#32) : x = 0#32 := by
  have hbit : ∀ d : Nat, ∀ i : Nat, (hi : i < 32) → 31 - i = d → x[i] = false := by
    intro d
    induction d using Nat.strongRecOn with
    | ind d ih =>
      intro i hi hd
      have h0 := congrArg (fun v : BitVec 32 => v[i]) h
      simp [BitVec.getElem_xor, BitVec.getElem_ushiftRight] at h0
      by_cases hik : k + i < 32
      · have hp : x[k + i] = false := ih (31 - (k + i)) (by omega) (k + i) hik rfl
        have hlt : ¬(32 ≤ k + i) := by omega
        simp [BitVec.getLsbD_eq_getElem hik, hp] at h0
        exact h0
      · have hge : x.getLsbD (k + i) = false := BitVec.getLsbD_of_ge x (k + i) (by omega)
        simp [hge] at h0; exact h0
  ext i hi; simp [hbit (31 - i) i hi rfl]

theorem xorshift32_zero : xorshift32 0#32 = 0#32 := by
  decide

theorem xorshift32_nonzero (x : BitVec 32) (hx : x ≠ 0#32) :
    xorshift32 x ≠ 0#32 := by
  unfold xorshift32
  intro h
  have h2 := xor_shl_eq_zero_imp _ 5 (by omega) h
  have h1 := xor_shr_eq_zero_imp _ 17 (by omega) h2
  have h0 := xor_shl_eq_zero_imp _ 13 (by omega) h1
  exact hx h0

private theorem bv32_xor_shl_dist (a b : BitVec 32) (k : Nat) :
    (a ^^^ b) <<< k = (a <<< k) ^^^ (b <<< k) := by
  ext i
  simp [BitVec.getElem_xor, BitVec.getElem_shiftLeft]
  by_cases h : i < k <;> simp [h]

private theorem bv32_xor_shr_dist (a b : BitVec 32) (k : Nat) :
    (a ^^^ b) >>> k = (a >>> k) ^^^ (b >>> k) := by
  ext i
  simp [BitVec.getElem_xor, BitVec.getElem_ushiftRight]

private theorem bv32_xor_swap4 (a b c d : BitVec 32) :
    (a ^^^ b) ^^^ (c ^^^ d) = (a ^^^ c) ^^^ (b ^^^ d) := by
  ext i
  simp only [BitVec.getElem_xor]
  cases a[i] <;> cases b[i] <;> cases c[i] <;> cases d[i] <;> rfl

theorem xorshift32_linear (a b : BitVec 32) :
    xorshift32 (a ^^^ b) = xorshift32 a ^^^ xorshift32 b := by
  unfold xorshift32
  dsimp only
  rw [bv32_xor_shl_dist, bv32_xor_swap4,
      bv32_xor_shr_dist, bv32_xor_swap4,
      bv32_xor_shl_dist, bv32_xor_swap4]

theorem xorshift32_injective (x y : BitVec 32) (h : xorshift32 x = xorshift32 y) :
    x = y := by
  have h0 : xorshift32 (x ^^^ y) = 0#32 := by
    rw [xorshift32_linear, h, BitVec.xor_self]
  have hxy : x ^^^ y = 0#32 :=
    Classical.byContradiction fun hne => xorshift32_nonzero (x ^^^ y) hne h0
  ext i
  have hi := congrArg (fun v : BitVec 32 => v[i]) hxy
  simp only [BitVec.getElem_xor, BitVec.getElem_zero] at hi
  cases hx : x[i] <;> cases hy : y[i] <;> simp_all

theorem wsRetryRngStep_never_zero (rng psSeed : BitVec 32) :
    wsRetryRngStep rng psSeed ≠ 0#32 := by
  unfold wsRetryRngStep
  apply xorshift32_nonzero
  by_cases hr : rng = 0#32
  · subst hr
    simp only [beq_self_eq_true, ↓reduceIte]
    by_cases hs : psSeed ^^^ 0x9e3779b9#32 = 0#32
    · rw [hs]; decide
    · simp only [beq_eq_false_iff_ne.mpr hs, Bool.false_eq_true, ↓reduceIte]; exact hs
  · simp only [beq_eq_false_iff_ne.mpr hr, Bool.false_eq_true, ↓reduceIte]; exact hr

theorem wsRetryRngStep_colliding_seed_nonzero :
    wsRetryRngStep 0#32 0x9e3779b9#32 ≠ 0#32 := by
  decide

/-! ## 10. Release-Only CoW Concurrent-Table Publish Order -/

def ctCowPublishCasOrder (needPrevRead : Bool) : Nat :=
  if needPrevRead then 3 else 2

theorem ctCowPublishCasOrder_release_when_no_prev :
    ctCowPublishCasOrder false = 2 := rfl

theorem ctCowPublishCasOrder_acqrel_when_prev :
    ctCowPublishCasOrder true = 3 := rfl

theorem ctCowPublishCasOrder_always_has_release (needPrevRead : Bool) :
    ctCowPublishCasOrder needPrevRead ≥ 2 := by
  cases needPrevRead <;> decide

theorem ctCowPublishCasOrder_strictly_weaker_without_prev :
    ctCowPublishCasOrder false < ctCowPublishCasOrder true := by
  decide

/-! ## 11. Lossless 11-Coordinator -> 37-Fragment Modularization Conservation -/

def wave85CoordinatorFrags : List (Nat × List Nat) :=
  [ (1296, [188, 192, 188, 188, 186, 176, 178])
  , ( 277, [88, 87, 102])
  , ( 267, [89, 104, 74])
  , ( 235, [67, 67, 101])
  , ( 231, [84, 82, 65])
  , ( 230, [77, 73, 80])
  , ( 228, [72, 73, 83])
  , ( 220, [64, 80, 76])
  , ( 216, [74, 70, 72])
  , ( 213, [70, 73, 70])
  , ( 210, [60, 71, 79])
  ]

theorem wave85_split_coord_count : wave85CoordinatorFrags.length = 11 := by
  decide

theorem wave85_split_frag_count :
    (wave85CoordinatorFrags.map (fun p => p.2.length)).foldl (· + ·) 0 = 37 := by
  decide

theorem wave85_split_each_conserved :
    wave85CoordinatorFrags.all (fun p => p.2.foldl (· + ·) 0 == p.1) = true := by
  decide

theorem wave85_split_total_lines :
    (wave85CoordinatorFrags.map (fun p => p.1)).foldl (· + ·) 0 = 3623 := by
  decide

theorem wave85_split_cumulative_lines : 240433 + 3623 = 244056 := by
  decide

theorem wave85_split_fragment_bounds :
    wave85CoordinatorFrags.all (fun p => p.2.all (fun n => 60 ≤ n && n ≤ 192)) = true := by
  decide

end Wave85Calm512Hyst2
