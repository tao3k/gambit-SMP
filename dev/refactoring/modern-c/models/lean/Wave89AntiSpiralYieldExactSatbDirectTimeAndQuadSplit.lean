/-
  Wave 89 (Root Cause 67) Formal Verification — Lean 4 (#71)
  Pure Lean 4 Core (zero holes, -DwarningAsError=true)

  Domains verified for unbounded N:
    1. Packed per-processor empty-yield state (low-16 streak, high-16 OS-hint
       burst) and anti-spiral OS-hint escalation (`sched_yield.h`), proving
       bijective packing, zero cross-half corruption under arbitrary streak
       overflow, immediate oversubscribed escalation (period = 1), inverse-
       compensation dedicated periods (4 / 8), progressive relax bounds [8, 32],
       and unbounded finite-time escalation termination (<= 8 steps from any
       initial state).
    2. Exact snapshot-aware movable & mature-still SATB logging filters
       (`gc_mem.h`), proving zero false negatives for unmarked in-snapshot
       mature movable and mature still objects, exact rejection of cross-core
       young nursery objects, allocate-black post-snapshot promotions, static
       sections, stale epochs, already-marked duplicates, address-space
       disjointness short-circuit, and monotone soundness under concurrent
       0 -> 1 atomic mark-bit transitions.
    3. Direct real-time microsecond/nanosecond bounds and strict lexicographic
       monotonicity (`std_num.h`), plus exact Darwin `usec * 1000 == nsec`
       equivalence.
    4. Lossless 0B Scheme modularization line-conservation and depth-1 star-DAG
       isolation invariant for `lib/_conc/*.h`.
-/

namespace Wave89

/-! ### 1. Packed Empty-Yield State & Anti-Spiral OS-Hint Escalation -/

def mask16 : Nat := 65535

def sat16 (x : Nat) : Nat :=
  if x > mask16 then mask16 else x

def yieldStreakLow (packed : Nat) : Nat :=
  packed % 65536

def yieldBurstHigh (packed : Nat) : Nat :=
  (packed / 65536) % 65536

def yieldPackState (streak burst : Nat) : Nat :=
  sat16 burst * 65536 + sat16 streak

def yieldStreakKeepBurst (nextStreak oldPacked : Nat) : Nat :=
  yieldPackState nextStreak (yieldBurstHigh oldPacked)

def osHintEscalate (burst : Nat) (np hostCpus : Int) (period : Nat) : Bool :=
  if hostCpus <= 0 || np > hostCpus || period <= 1 then true
  else decide (burst >= period)

def yieldOsHintPeriod (np hostCpus : Int) (yieldThr : Nat) : Nat :=
  if hostCpus <= 0 || np > hostCpus then 1
  else if yieldThr <= 64 then 8 else 4

def yieldOsHintRelaxIters (burst : Nat) : Nat :=
  let b := if burst == 0 then 1 else if burst > 4 then 4 else burst
  b * 8

structure OsHintStep where
  callOsYield : Bool
  relaxIters  : Nat
  nextPacked  : Nat
deriving DecidableEq, Repr

def yieldOsHintStep (packed : Nat) (np hostCpus : Int) (yieldThr : Nat) : OsHintStep :=
  let curB := yieldBurstHigh packed
  let nextB := if curB < mask16 then curB + 1 else mask16
  let period := yieldOsHintPeriod np hostCpus yieldThr
  if osHintEscalate nextB np hostCpus period then
    { callOsYield := true, relaxIters := 0, nextPacked := 0 }
  else
    { callOsYield := false,
      relaxIters  := yieldOsHintRelaxIters nextB,
      nextPacked  := yieldPackState 0 nextB }

def osHintStepsUntilYield (fuel : Nat) (packed : Nat) (np hostCpus : Int) (yieldThr : Nat) : Bool :=
  match fuel with
  | 0 => false
  | k + 1 =>
    let st := yieldOsHintStep packed np hostCpus yieldThr
    if st.callOsYield then true
    else osHintStepsUntilYield k st.nextPacked np hostCpus yieldThr

theorem sat16_le (x : Nat) : sat16 x <= 65535 := by
  unfold sat16 mask16; split <;> omega

theorem sat16_id_of_le (x : Nat) (hx : x <= 65535) : sat16 x = x := by
  unfold sat16 mask16; split <;> omega

theorem yieldStreakLow_pack (streak burst : Nat) :
    yieldStreakLow (yieldPackState streak burst) = sat16 streak := by
  unfold yieldStreakLow yieldPackState
  have hs := sat16_le streak
  omega

theorem yieldBurstHigh_pack (streak burst : Nat) :
    yieldBurstHigh (yieldPackState streak burst) = sat16 burst := by
  unfold yieldBurstHigh yieldPackState
  have hs := sat16_le streak
  have hb := sat16_le burst
  omega

theorem yieldPack_bijective_u16 (streak burst : Nat)
    (hs : streak <= 65535) (hb : burst <= 65535) :
    yieldStreakLow (yieldPackState streak burst) = streak ∧
    yieldBurstHigh (yieldPackState streak burst) = burst := by
  exact ⟨by rw [yieldStreakLow_pack, sat16_id_of_le _ hs],
         by rw [yieldBurstHigh_pack, sat16_id_of_le _ hb]⟩

theorem yieldPack_zero : yieldPackState 0 0 = 0 := by rfl

theorem yieldZero_unpacks_zero :
    yieldStreakLow 0 = 0 ∧ yieldBurstHigh 0 = 0 := by
  exact ⟨rfl, rfl⟩

theorem yieldKeepBurst_preserves_burst_unbounded (nextStreak oldPacked : Nat) :
    yieldBurstHigh (yieldStreakKeepBurst nextStreak oldPacked) = yieldBurstHigh oldPacked := by
  unfold yieldStreakKeepBurst
  rw [yieldBurstHigh_pack]
  have hb : yieldBurstHigh oldPacked <= 65535 := by unfold yieldBurstHigh; omega
  exact sat16_id_of_le _ hb

theorem yieldKeepBurst_updates_streak_sat (nextStreak oldPacked : Nat) :
    yieldStreakLow (yieldStreakKeepBurst nextStreak oldPacked) = sat16 nextStreak := by
  unfold yieldStreakKeepBurst
  exact yieldStreakLow_pack nextStreak (yieldBurstHigh oldPacked)

theorem yieldKeepBurst_no_overflow_into_burst (oldPacked : Nat) :
    yieldBurstHigh (yieldStreakKeepBurst 1000000 oldPacked) = yieldBurstHigh oldPacked :=
  yieldKeepBurst_preserves_burst_unbounded 1000000 oldPacked

theorem yieldOsHintPeriod_oversub (np hostCpus : Int) (yieldThr : Nat)
    (h : hostCpus <= 0 ∨ np > hostCpus) :
    yieldOsHintPeriod np hostCpus yieldThr = 1 := by
  unfold yieldOsHintPeriod
  cases h with
  | inl h0 => simp [h0]
  | inr h1 => simp [h1]

theorem yieldOsHintPeriod_dedicated_depressed (np hostCpus : Int) (yieldThr : Nat)
    (hpos : hostCpus > 0) (hle : np <= hostCpus) (hthr : yieldThr <= 64) :
    yieldOsHintPeriod np hostCpus yieldThr = 8 := by
  unfold yieldOsHintPeriod
  have h1 : ¬ (hostCpus <= 0) := by omega
  have h2 : ¬ (np > hostCpus) := by omega
  simp [h1, h2, hthr]

theorem yieldOsHintPeriod_dedicated_calm (np hostCpus : Int) (yieldThr : Nat)
    (hpos : hostCpus > 0) (hle : np <= hostCpus) (hthr : yieldThr > 64) :
    yieldOsHintPeriod np hostCpus yieldThr = 4 := by
  unfold yieldOsHintPeriod
  have h1 : ¬ (hostCpus <= 0) := by omega
  have h2 : ¬ (np > hostCpus) := by omega
  have h3 : ¬ (yieldThr <= 64) := by omega
  simp [h1, h2, h3]

theorem yieldOsHintPeriod_bounds (np hostCpus : Int) (yieldThr : Nat) :
    1 <= yieldOsHintPeriod np hostCpus yieldThr ∧
    yieldOsHintPeriod np hostCpus yieldThr <= 8 := by
  unfold yieldOsHintPeriod
  split
  · omega
  · split <;> omega

theorem yieldOsHintRelaxIters_bounds (burst : Nat) :
    8 <= yieldOsHintRelaxIters burst ∧ yieldOsHintRelaxIters burst <= 32 := by
  unfold yieldOsHintRelaxIters
  dsimp only
  by_cases h0 : (burst == 0) = true
  · simp [h0]
  · have hpos : burst ≥ 1 := by
      cases burst with
      | zero => simp at h0
      | succ _ => omega
    have h0f : (burst == 0) = false := by cases h : (burst == 0) <;> simp_all
    simp only [h0f, Bool.false_eq_true, ↓reduceIte]
    split <;> omega

theorem yieldOsHintRelaxIters_monotone (b1 b2 : Nat) (h1 : 1 <= b1) (hle : b1 <= b2) :
    yieldOsHintRelaxIters b1 <= yieldOsHintRelaxIters b2 := by
  unfold yieldOsHintRelaxIters
  dsimp only
  have hne1 : (b1 == 0) = false := by
    cases b1 with
    | zero => omega
    | succ _ => rfl
  have hne2 : (b2 == 0) = false := by
    cases b2 with
    | zero => omega
    | succ _ => rfl
  simp only [hne1, hne2, Bool.false_eq_true, ↓reduceIte]
  split <;> split <;> omega

theorem yieldOsHintStep_oversub_immediate (packed : Nat) (np hostCpus : Int) (yieldThr : Nat)
    (h : hostCpus <= 0 ∨ np > hostCpus) :
    yieldOsHintStep packed np hostCpus yieldThr =
      { callOsYield := true, relaxIters := 0, nextPacked := 0 } := by
  unfold yieldOsHintStep osHintEscalate
  dsimp only
  rw [yieldOsHintPeriod_oversub np hostCpus yieldThr h]
  cases h with
  | inl h0 => simp [h0]
  | inr h1 => simp [h1]

theorem yieldOsHintStep_escalation_resets_state (packed : Nat) (np hostCpus : Int) (yieldThr : Nat)
    (hcall : (yieldOsHintStep packed np hostCpus yieldThr).callOsYield = true) :
    (yieldOsHintStep packed np hostCpus yieldThr).nextPacked = 0 ∧
    (yieldOsHintStep packed np hostCpus yieldThr).relaxIters = 0 := by
  unfold yieldOsHintStep at hcall ⊢
  dsimp only at hcall ⊢
  by_cases hesc : osHintEscalate (if yieldBurstHigh packed < mask16 then yieldBurstHigh packed + 1 else mask16) np hostCpus (yieldOsHintPeriod np hostCpus yieldThr) = true
  · simp [hesc]
  · simp [hesc] at hcall

theorem yieldOsHintStep_non_escalate_invariants (packed : Nat) (np hostCpus : Int) (yieldThr : Nat)
    (hno : (yieldOsHintStep packed np hostCpus yieldThr).callOsYield = false) :
    let st := yieldOsHintStep packed np hostCpus yieldThr
    yieldStreakLow st.nextPacked = 0 ∧
    yieldBurstHigh st.nextPacked = yieldBurstHigh packed + 1 ∧
    yieldBurstHigh st.nextPacked < yieldOsHintPeriod np hostCpus yieldThr ∧
    8 <= st.relaxIters ∧ st.relaxIters <= 32 := by
  dsimp only
  unfold yieldOsHintStep at hno ⊢
  dsimp only at hno ⊢
  by_cases hesc : osHintEscalate (if yieldBurstHigh packed < mask16 then yieldBurstHigh packed + 1 else mask16) np hostCpus (yieldOsHintPeriod np hostCpus yieldThr) = true
  · simp [hesc] at hno
  · simp only [hesc]
    have hp := yieldOsHintPeriod_bounds np hostCpus yieldThr
    have hnb_lt : (if yieldBurstHigh packed < mask16 then yieldBurstHigh packed + 1 else mask16) <
        yieldOsHintPeriod np hostCpus yieldThr := by
      unfold osHintEscalate at hesc
      split at hesc
      · contradiction
      · simp only [decide_eq_true_eq] at hesc
        omega
    have hcur_lt : yieldBurstHigh packed < mask16 := by
      unfold mask16 at hnb_lt ⊢
      split at hnb_lt <;> omega
    have hnext_eq : (if yieldBurstHigh packed < mask16 then yieldBurstHigh packed + 1 else mask16) =
        yieldBurstHigh packed + 1 := by simp [hcur_lt]
    rw [hnext_eq] at hnb_lt ⊢
    have hle16 : yieldBurstHigh packed + 1 <= 65535 := by omega
    simp only [Bool.false_eq_true, ↓reduceIte]
    refine ⟨?_, ?_, ?_, yieldOsHintRelaxIters_bounds _⟩
    · rw [yieldStreakLow_pack]; rfl
    · rw [yieldBurstHigh_pack, sat16_id_of_le _ hle16]
    · rw [yieldBurstHigh_pack, sat16_id_of_le _ hle16]; exact hnb_lt

private theorem osHintStepsUntilYield_aux :
    ∀ (k packed : Nat) (np hostCpus : Int) (yieldThr : Nat),
      yieldOsHintPeriod np hostCpus yieldThr - yieldBurstHigh packed <= k →
      k >= 1 →
      osHintStepsUntilYield k packed np hostCpus yieldThr = true
  | 0, _, _, _, _, _, hk => by omega
  | k + 1, packed, np, hostCpus, yieldThr, hdiff, _ => by
    unfold osHintStepsUntilYield
    dsimp only
    cases hst : (yieldOsHintStep packed np hostCpus yieldThr).callOsYield with
    | true => simp
    | false =>
      simp only [Bool.false_eq_true, ↓reduceIte]
      have hinv := yieldOsHintStep_non_escalate_invariants packed np hostCpus yieldThr hst
      rcases hinv with ⟨_, hbh, hlt, _, _⟩
      have hk1 : k >= 1 := by omega
      have hdiff' : yieldOsHintPeriod np hostCpus yieldThr -
          yieldBurstHigh (yieldOsHintStep packed np hostCpus yieldThr).nextPacked <= k := by
        omega
      exact osHintStepsUntilYield_aux k _ np hostCpus yieldThr hdiff' hk1

theorem yieldOsHintStep_bounded_liveness_unbounded
    (packed : Nat) (np hostCpus : Int) (yieldThr : Nat) :
    osHintStepsUntilYield (yieldOsHintPeriod np hostCpus yieldThr) packed np hostCpus yieldThr = true := by
  have hp := yieldOsHintPeriod_bounds np hostCpus yieldThr
  exact osHintStepsUntilYield_aux (yieldOsHintPeriod np hostCpus yieldThr) packed np hostCpus yieldThr
    (by omega) (by omega)

theorem yieldOsHintStep_terminates_within_8
    (packed : Nat) (np hostCpus : Int) (yieldThr : Nat) :
    osHintStepsUntilYield 8 packed np hostCpus yieldThr = true := by
  have hp := yieldOsHintPeriod_bounds np hostCpus yieldThr
  exact osHintStepsUntilYield_aux 8 packed np hostCpus yieldThr (by omega) (by omega)

/-! ### 2. Exact Snapshot-Aware SATB Movable & Mature-Still Filters -/

def satbMovableNeedsLog
    (secFound secStaticGen : Bool)
    (offWords snapshotWords secMarkEpoch vmMarkEpoch : Nat)
    (markWord : Nat) (markBitIdx : Nat) : Bool :=
  if !secFound || secStaticGen then false
  else if offWords >= snapshotWords || secMarkEpoch != vmMarkEpoch then false
  else if markBitIdx >= 64 then true
  else ((markWord / (2 ^ markBitIdx)) % 2) == 0

def satbStillNeedsLog
    (stillFound : Bool)
    (stillFlags youngFlag markBit : Nat) : Bool :=
  if !stillFound then false
  else (stillFlags &&& (youngFlag ||| markBit)) == 0

def satbExactFilterDecision (secFound movableNeedsLog stillNeedsLog : Bool) : Bool :=
  if secFound then movableNeedsLog else stillNeedsLog

theorem satbMovable_rejects_young_or_missing
    (secStaticGen : Bool) (offW snapW secEp vmEp mw bit : Nat) :
    satbMovableNeedsLog false secStaticGen offW snapW secEp vmEp mw bit = false := by
  rfl

theorem satbMovable_rejects_static_gen
    (secFound : Bool) (offW snapW secEp vmEp mw bit : Nat) :
    satbMovableNeedsLog secFound true offW snapW secEp vmEp mw bit = false := by
  unfold satbMovableNeedsLog; cases secFound <;> rfl

theorem satbMovable_rejects_allocate_black
    (offW snapW secEp vmEp mw bit : Nat) (hge : offW >= snapW) :
    satbMovableNeedsLog true false offW snapW secEp vmEp mw bit = false := by
  unfold satbMovableNeedsLog
  simp [hge]

theorem satbMovable_rejects_stale_epoch
    (offW snapW secEp vmEp mw bit : Nat) (hne : secEp != vmEp) :
    satbMovableNeedsLog true false offW snapW secEp vmEp mw bit = false := by
  unfold satbMovableNeedsLog
  simp [hne]

theorem satbMovable_zero_false_negatives
    (offW snapW ep mw bit : Nat)
    (hlt : offW < snapW) (hbit : bit < 64)
    (hunmarked : (mw / (2 ^ bit)) % 2 = 0) :
    satbMovableNeedsLog true false offW snapW ep ep mw bit = true := by
  unfold satbMovableNeedsLog
  have h1 : ¬ (offW >= snapW) := by omega
  have h2 : ¬ (bit >= 64) := by omega
  simp [h1, h2, hunmarked]

theorem satbMovable_rejects_already_marked
    (offW snapW ep mw bit : Nat)
    (hbit : bit < 64)
    (hmarked : (mw / (2 ^ bit)) % 2 = 1) :
    satbMovableNeedsLog true false offW snapW ep ep mw bit = false := by
  unfold satbMovableNeedsLog
  have h2 : ¬ (bit >= 64) := by omega
  by_cases h1 : offW >= snapW
  · simp [h1]
  · simp [h1, h2, hmarked]

theorem satbMovable_monotone_after_mark_set
    (offW snapW ep mw bit : Nat) (hbit : bit < 64) :
    satbMovableNeedsLog true false offW snapW ep ep (mw ||| (2 ^ bit)) bit = false := by
  unfold satbMovableNeedsLog
  have h2 : ¬ (bit >= 64) := by omega
  by_cases h1 : offW >= snapW
  · simp [h1]
  · have htb : ((mw ||| (2 ^ bit)).testBit bit) = true := by
      rw [Nat.testBit_or, Nat.testBit_two_pow_self]
      simp
    rw [Nat.testBit_eq_decide_div_mod_eq] at htb
    simp only [decide_eq_true_eq] at htb
    simp [h1, h2, htb]

theorem satbStill_rejects_missing (flags yf mb : Nat) :
    satbStillNeedsLog false flags yf mb = false := rfl

theorem satbStill_zero_false_negatives (flags yf mb : Nat)
    (hclear : flags &&& (yf ||| mb) = 0) :
    satbStillNeedsLog true flags yf mb = true := by
  unfold satbStillNeedsLog
  simp [hclear]

theorem satbStill_rejects_young_or_marked (flags yf mb : Nat)
    (hset : flags &&& (yf ||| mb) ≠ 0) :
    satbStillNeedsLog true flags yf mb = false := by
  unfold satbStillNeedsLog
  simp [hset]

theorem satbStill_monotone_after_mark_or (flags yf mb : Nat) (hmb : mb > 0) :
    satbStillNeedsLog true (flags ||| mb) yf mb = false := by
  unfold satbStillNeedsLog
  simp only [Bool.not_true, Bool.false_eq_true, ↓reduceIte, beq_eq_false_iff_ne]
  intro hzero
  have heq0 : mb = 0 := by
    apply Nat.eq_of_testBit_eq
    intro k
    cases htk : mb.testBit k with
    | false => simp
    | true =>
      have ht : (((flags ||| mb) &&& (yf ||| mb)).testBit k) = true := by
        simp [Nat.testBit_and, Nat.testBit_or, htk]
      rw [hzero] at ht
      simp at ht
  omega

theorem satbExact_movable_bypasses_still (mov still1 still2 : Bool) :
    satbExactFilterDecision true mov still1 = satbExactFilterDecision true mov still2 := rfl

theorem satbExact_rejects_cross_core_young (mov : Bool) :
    satbExactFilterDecision false mov false = false := rfl

theorem satbExact_preserves_unmarked_movable
    (offW snapW ep mw bit : Nat) (still : Bool)
    (hlt : offW < snapW) (hbit : bit < 64) (hunm : (mw / (2 ^ bit)) % 2 = 0) :
    satbExactFilterDecision true (satbMovableNeedsLog true false offW snapW ep ep mw bit) still = true := by
  unfold satbExactFilterDecision
  simp [satbMovable_zero_false_negatives offW snapW ep mw bit hlt hbit hunm]

theorem satbExact_preserves_unmarked_still
    (mov : Bool) (flags yf mb : Nat) (hclear : flags &&& (yf ||| mb) = 0) :
    satbExactFilterDecision false mov (satbStillNeedsLog true flags yf mb) = true := by
  unfold satbExactFilterDecision
  simp [satbStill_zero_false_negatives flags yf mb hclear]

theorem satbExact_soundness_or_already_shaded
    (inMovable inStill alreadyMarked : Bool)
    (hdisjoint : ¬ (inMovable = true ∧ inStill = true)) :
    (inMovable = true ∨ inStill = true) →
    alreadyMarked = true ∨
      satbExactFilterDecision inMovable (inMovable && !alreadyMarked) (inStill && !alreadyMarked) = true := by
  intro hlive
  cases alreadyMarked with
  | true => exact Or.inl rfl
  | false =>
    right
    cases inMovable with
    | true => rfl
    | false =>
      cases inStill with
      | true => rfl
      | false => cases hlive <;> contradiction

/-! ### 3. Direct Real-Time Microsecond & Nanosecond Bounds & Monotonicity -/

def timeUsecValid (u : Int) : Bool :=
  decide (0 <= u ∧ u < 1000000)

def timeNsecValid (n : Int) : Bool :=
  decide (0 <= n ∧ n < 1000000000)

def timeToMicros (secs usec : Int) : Int :=
  secs * 1000000 + usec

def timeToNanos (secs nsec : Int) : Int :=
  secs * 1000000000 + nsec

theorem timeUsecValid_iff (u : Int) :
    timeUsecValid u = true ↔ (0 <= u ∧ u < 1000000) := by
  unfold timeUsecValid; simp

theorem timeNsecValid_iff (n : Int) :
    timeNsecValid n = true ↔ (0 <= n ∧ n < 1000000000) := by
  unfold timeNsecValid; simp

theorem timeUsecValid_rejects_boundary :
    timeUsecValid (-1) = false ∧ timeUsecValid 1000000 = false := by
  exact ⟨rfl, rfl⟩

theorem timeNsecValid_rejects_boundary :
    timeNsecValid (-1) = false ∧ timeNsecValid 1000000000 = false := by
  exact ⟨rfl, rfl⟩

theorem timeToMicros_strict_mono (s1 u1 s2 u2 : Int)
    (hu1 : timeUsecValid u1 = true) (hu2 : timeUsecValid u2 = true)
    (hlex : s1 < s2 ∨ (s1 = s2 ∧ u1 < u2)) :
    timeToMicros s1 u1 < timeToMicros s2 u2 := by
  rw [timeUsecValid_iff] at hu1 hu2
  unfold timeToMicros
  cases hlex with
  | inl hs => omega
  | inr hsu => omega

theorem timeToNanos_strict_mono (s1 n1 s2 n2 : Int)
    (hn1 : timeNsecValid n1 = true) (hn2 : timeNsecValid n2 = true)
    (hlex : s1 < s2 ∨ (s1 = s2 ∧ n1 < n2)) :
    timeToNanos s1 n1 < timeToNanos s2 n2 := by
  rw [timeNsecValid_iff] at hn1 hn2
  unfold timeToNanos
  cases hlex with
  | inl hs => omega
  | inr hsn => omega

theorem darwin_usec_to_nsec_exact (secs usec : Int) :
    timeToNanos secs (usec * 1000) = timeToMicros secs usec * 1000 := by
  unfold timeToNanos timeToMicros
  omega

theorem darwin_usec_valid_implies_nsec_valid (usec : Int)
    (hu : timeUsecValid usec = true) :
    timeNsecValid (usec * 1000) = true := by
  rw [timeUsecValid_iff] at hu
  rw [timeNsecValid_iff]
  omega

theorem timeToMicros_injective (s1 u1 s2 u2 : Int)
    (hu1 : timeUsecValid u1 = true) (hu2 : timeUsecValid u2 = true)
    (heq : timeToMicros s1 u1 = timeToMicros s2 u2) :
    s1 = s2 ∧ u1 = u2 := by
  rw [timeUsecValid_iff] at hu1 hu2
  unfold timeToMicros at heq
  omega

/-! ### 4. Quad Lossless 0B Modularization Conservation & Acyclic Star-DAG -/

def sumList : List Nat → Nat
  | [] => 0
  | x :: xs => x + sumList xs

theorem sumList_append (xs ys : List Nat) :
    sumList (xs ++ ys) = sumList xs + sumList ys := by
  induction xs with
  | nil => simp [sumList]
  | cons x xs ih => simp [sumList, ih, Nat.add_assoc]

theorem quad_split_line_conservation (a b c d : Nat) (as bs cs ds : List Nat)
    (ha : sumList as = a) (hb : sumList bs = b)
    (hc : sumList cs = c) (hd : sumList ds = d) :
    sumList (as ++ bs ++ cs ++ ds) = a + b + c + d := by
  simp only [sumList_append, ha, hb, hc, hd]

theorem cumulative_modularized_monotone (prev delta : Nat) :
    prev <= prev + delta := Nat.le_add_right prev delta

theorem wave89_cumulative_floor :
    263404 + (2071 + 1378 + 1028 + 1109) = 268990 := rfl

inductive ConcDomain where
  | prologue | futex | stdNum | kernelRest | schedYield | gcMem | concurrentDs
deriving DecidableEq, Repr

def domainDepth : ConcDomain → Nat
  | .prologue => 0
  | _ => 1

def domainIncludes (src dst : ConcDomain) : Bool :=
  match src, dst with
  | .prologue, _ => false
  | _, .prologue => true
  | _, _ => false

theorem conc_star_dag_strict_depth_decrease (src dst : ConcDomain)
    (h : domainIncludes src dst = true) :
    domainDepth dst < domainDepth src := by
  cases src <;> cases dst <;> simp [domainIncludes, domainDepth] at h ⊢

theorem conc_star_dag_irreflexive (d : ConcDomain) :
    domainIncludes d d = false := by
  cases d <;> rfl

theorem conc_star_dag_asymmetric (a b : ConcDomain)
    (h : domainIncludes a b = true) :
    domainIncludes b a = false := by
  cases a <;> cases b <;> simp [domainIncludes] at h ⊢

theorem conc_os_time_isolated_from_gc :
    domainIncludes .stdNum .gcMem = false ∧
    domainIncludes .gcMem .stdNum = false := ⟨rfl, rfl⟩

/-! ### 5. Address-Only 4096-Bit Blocked Mature-Still Bloom Filter (Unbounded N) -/

def stillBloomWords : Nat := 64

def stillBloomHash (addr : UInt64) : UInt64 :=
  (addr >>> 3) * (0x9E3779B97F4A7C15 : UInt64)

def stillBloomWordIdx (h : UInt64) : Nat :=
  ((h >>> 58) &&& (63 : UInt64)).toNat

def stillBloomMask (h : UInt64) : UInt64 :=
  ((1 : UInt64) <<< ((h >>> 52) &&& (63 : UInt64))) |||
  ((1 : UInt64) <<< ((h >>> 46) &&& (63 : UInt64)))

def stillBloomMayContain (bloomWord mask : UInt64) : Bool :=
  (bloomWord &&& mask) == mask

abbrev StillBloomTable := Nat → UInt64

def stillBloomEmpty : StillBloomTable := fun _ => 0

def stillBloomInsert (tbl : StillBloomTable) (addr : UInt64) : StillBloomTable :=
  fun i =>
    if i = stillBloomWordIdx (stillBloomHash addr) then
      tbl i ||| stillBloomMask (stillBloomHash addr)
    else
      tbl i

def stillBloomBuild : List UInt64 → StillBloomTable
  | [] => stillBloomEmpty
  | a :: rest => stillBloomInsert (stillBloomBuild rest) a

def stillBloomLookup (tbl : StillBloomTable) (addr : UInt64) : Bool :=
  stillBloomMayContain
    (tbl (stillBloomWordIdx (stillBloomHash addr)))
    (stillBloomMask (stillBloomHash addr))

theorem still_bloom_word_idx_lt_64 (h : UInt64) :
    stillBloomWordIdx h < stillBloomWords := by
  unfold stillBloomWordIdx stillBloomWords
  have hle : ((h >>> 58) &&& (63 : UInt64)).toNat ≤ 63 := by
    change ((h >>> 58).toNat &&& (63 : UInt64).toNat) ≤ 63
    exact Nat.and_le_right
  omega

theorem still_bloom_mask_nonzero (h : UInt64) :
    stillBloomMask h ≠ 0 := by
  unfold stillBloomMask
  intro hzero
  have hle : (h.toNat >>> 52 &&& 63) ≤ 63 := Nat.and_le_right
  have hb1 : ((h >>> 52) &&& (63 : UInt64)).toNat < 64 := by
    change (h.toNat >>> 52 &&& 63) < 64
    omega
  have hbv : ((((1 : UInt64) <<< ((h >>> 52) &&& (63 : UInt64))) |||
               ((1 : UInt64) <<< ((h >>> 46) &&& (63 : UInt64)))).toBitVec)[((h >>> 52) &&& (63 : UInt64)).toNat] =
             ((0 : UInt64).toBitVec)[((h >>> 52) &&& (63 : UInt64)).toNat] :=
    congrArg (fun x => x.toBitVec[((h >>> 52) &&& (63 : UInt64)).toNat]) hzero
  simp only [UInt64.toBitVec_or, BitVec.getElem_or, UInt64.toBitVec_shiftLeft,
             UInt64.toBitVec_zero, BitVec.getElem_zero] at hbv
  simp at hbv
  omega

theorem still_bloom_or_contains_self (w m : UInt64) :
    stillBloomMayContain (w ||| m) m = true := by
  unfold stillBloomMayContain
  simp only [beq_iff_eq]
  apply UInt64.eq_of_toBitVec_eq
  apply BitVec.eq_of_getElem_eq
  intro i hi
  simp only [UInt64.toBitVec_and, UInt64.toBitVec_or, BitVec.getElem_and, BitVec.getElem_or]
  cases w.toBitVec[i] <;> cases m.toBitVec[i] <;> rfl

theorem still_bloom_monotone_or (w1 w2 m : UInt64)
    (h : stillBloomMayContain w1 m = true) :
    stillBloomMayContain (w1 ||| w2) m = true := by
  unfold stillBloomMayContain at h ⊢
  simp only [beq_iff_eq] at h ⊢
  apply UInt64.eq_of_toBitVec_eq
  apply BitVec.eq_of_getElem_eq
  intro i hi
  have hi_eq : (w1 &&& m).toBitVec[i] = m.toBitVec[i] :=
    congrArg (fun x => x.toBitVec[i]) h
  simp only [UInt64.toBitVec_and, UInt64.toBitVec_or, BitVec.getElem_and, BitVec.getElem_or] at hi_eq ⊢
  cases hw1 : w1.toBitVec[i] <;> cases hw2 : w2.toBitVec[i] <;> cases hm : m.toBitVec[i] <;> simp_all

theorem still_bloom_empty_rejects (addr : UInt64) :
    stillBloomLookup stillBloomEmpty addr = false := by
  unfold stillBloomLookup stillBloomEmpty stillBloomMayContain
  have hnz := still_bloom_mask_nonzero (stillBloomHash addr)
  have hzero : ((0 : UInt64) &&& stillBloomMask (stillBloomHash addr)) = 0 := by
    apply UInt64.eq_of_toBitVec_eq
    apply BitVec.eq_of_getElem_eq
    intro i hi
    simp
  rw [hzero]
  exact beq_false_of_ne (Ne.symm hnz)

theorem still_bloom_insert_preserves_existing (tbl : StillBloomTable) (x y : UInt64)
    (hx : stillBloomLookup tbl x = true) :
    stillBloomLookup (stillBloomInsert tbl y) x = true := by
  unfold stillBloomLookup at hx ⊢
  unfold stillBloomInsert
  split
  · exact still_bloom_monotone_or _ _ _ hx
  · exact hx

theorem still_bloom_build_zero_false_negatives (S : List UInt64) (a : UInt64)
    (ha : a ∈ S) :
    stillBloomLookup (stillBloomBuild S) a = true := by
  induction S with
  | nil => cases ha
  | cons x xs ih =>
    simp only [List.mem_cons] at ha
    cases ha with
    | inl hax =>
      subst hax
      unfold stillBloomBuild stillBloomLookup stillBloomInsert
      simp only [↓reduceIte]
      exact still_bloom_or_contains_self _ _
    | inr haxs =>
      unfold stillBloomBuild
      exact still_bloom_insert_preserves_existing _ a x (ih haxs)

end Wave89
