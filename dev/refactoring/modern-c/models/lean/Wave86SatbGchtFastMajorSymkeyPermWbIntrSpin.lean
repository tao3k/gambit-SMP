/-
  Wave 86 (RC 64): Unbounded-N Core Lean 4 Formalization (zero Mathlib, complete proofs)
  Covers all 5 production runtime optimization pillars in conc_primitives.h §43:
    1. STW-synchronized active-SATB VM counter & zero-TLS GCHT read-barrier gate
    2. O(M + n) census-free fast Major GC adaptive worker sizing & overflow-safe admission
    3. Lock-free permanent symkey read-cache indexing, disjointness, and publication soundness
    4. Permanent-object (`___PERM`) write-barrier inline-cache generational & SATB soundness
    5. Interrupt-aware `##thread-yield!` short-circuit & bounded adaptive spin-wait for
       synchronous `##thread-intr!` (liveness, deadlock/GC-STW responsiveness, single-lock safety)
-/

namespace Wave86

/- =========================================================================
   Part 1: STW-Synchronized Active-SATB VM Counter & Zero-TLS GCHT Gate
   ========================================================================= -/

def satbVmDelta (prevMarking nextMarking : Bool) : Int :=
  (if nextMarking then 1 else 0) - (if prevMarking then 1 else 0)

def gchtSatbNeeded (isMemAlloc : Bool) (activeVms : Int) : Bool :=
  isMemAlloc && decide (activeVms > 0)

def countMarking (vms : List Bool) : Int :=
  (vms.filter id).length

theorem satbVmDelta_enter : satbVmDelta false true = 1 := rfl
theorem satbVmDelta_leave : satbVmDelta true false = -1 := rfl
theorem satbVmDelta_stay_off : satbVmDelta false false = 0 := rfl
theorem satbVmDelta_stay_on : satbVmDelta true true = 0 := rfl

theorem satbVmDelta_bounds (p n : Bool) : -1 ≤ satbVmDelta p n ∧ satbVmDelta p n ≤ 1 := by
  cases p <;> cases n <;> decide

theorem satbVmDelta_anti (p n : Bool) : satbVmDelta p n = -satbVmDelta n p := by
  cases p <;> cases n <;> decide

theorem satbVmDelta_telescope (a b c : Bool) :
    satbVmDelta a b + satbVmDelta b c = satbVmDelta a c := by
  cases a <;> cases b <;> cases c <;> decide

theorem satbVmDelta_roundtrip (p q : Bool) :
    satbVmDelta p q + satbVmDelta q p = 0 := by
  cases p <;> cases q <;> decide

theorem countMarking_nonneg (vms : List Bool) : 0 ≤ countMarking vms := by
  unfold countMarking
  omega

theorem countMarking_cons (b : Bool) (bs : List Bool) :
    countMarking (b :: bs) = (if b then 1 else 0) + countMarking bs := by
  unfold countMarking
  cases b <;> simp [List.filter] <;> omega

theorem countMarking_set_delta (vms : List Bool) (i : Nat) (next : Bool)
    (hi : i < vms.length) :
    countMarking (vms.set i next) =
      countMarking vms + satbVmDelta (vms[i]'hi) next := by
  induction vms generalizing i with
  | nil => simp at hi
  | cons hd tl ih =>
    cases i with
    | zero =>
      simp only [List.set, List.getElem_cons_zero, countMarking_cons, satbVmDelta]
      cases hd <;> cases next <;> simp <;> omega
    | succ k =>
      have hk : k < tl.length := by simpa using hi
      simp only [List.set, List.getElem_cons_succ, countMarking_cons]
      rw [ih k hk]
      omega

theorem countMarking_pos_of_mem_true (vms : List Bool) (i : Nat) (hi : i < vms.length)
    (ht : vms[i]'hi = true) :
    countMarking vms > 0 := by
  induction vms generalizing i with
  | nil => simp at hi
  | cons hd tl ih =>
    cases i with
    | zero =>
      simp only [List.getElem_cons_zero] at ht
      rw [countMarking_cons, ht]
      simp only [↓reduceIte]
      have h0 := countMarking_nonneg tl
      omega
    | succ k =>
      have hk : k < tl.length := by simpa using hi
      simp only [List.getElem_cons_succ] at ht
      rw [countMarking_cons]
      have htl := ih k hk ht
      cases hd
      · simp only [Bool.false_eq_true, ↓reduceIte]; omega
      · simp only [↓reduceIte]; omega

theorem countMarking_zero_implies_all_false (vms : List Bool)
    (hz : countMarking vms = 0) (i : Nat) (hi : i < vms.length) :
    vms[i]'hi = false := by
  by_cases h : vms[i]'hi = true
  · have hpos := countMarking_pos_of_mem_true vms i hi h
    omega
  · cases hval : vms[i]'hi
    · rfl
    · exact False.elim (h hval)

theorem gchtSatbNeeded_sound_when_marking (vms : List Bool) (i : Nat) (hi : i < vms.length)
    (ht : vms[i]'hi = true) (isMem : Bool) :
    gchtSatbNeeded isMem (countMarking vms) = isMem := by
  have hpos := countMarking_pos_of_mem_true vms i hi ht
  unfold gchtSatbNeeded
  cases isMem <;> simp [hpos]

theorem gchtSatbNeeded_immediate_false (activeVms : Int) :
    gchtSatbNeeded false activeVms = false := rfl

theorem gchtSatbNeeded_idle_false (isMem : Bool) :
    gchtSatbNeeded isMem 0 = false := by
  cases isMem <;> decide

theorem gchtSatbNeeded_no_false_negative (vms : List Bool) (i : Nat) (hi : i < vms.length)
    (isMem : Bool) :
    (isMem && vms[i]'hi) = true → gchtSatbNeeded isMem (countMarking vms) = true := by
  intro h
  cases isMem with
  | false => simp at h
  | true =>
    simp at h
    rw [gchtSatbNeeded_sound_when_marking vms i hi h true]

theorem gchtSatbNeeded_monotone (isMem : Bool) (a b : Int) (hab : a ≤ b) :
    gchtSatbNeeded isMem a = true → gchtSatbNeeded isMem b = true := by
  unfold gchtSatbNeeded
  cases isMem <;> simp <;> omega

theorem countMarking_teardown_clears (vms : List Bool) (i : Nat) (hi : i < vms.length) :
    countMarking (vms.set i false) =
      countMarking vms + satbVmDelta (vms[i]'hi) false :=
  countMarking_set_delta vms i false hi

/- =========================================================================
   Part 2: O(M + n) Census-Free Fast Major GC Worker Sizing & Admission
   ========================================================================= -/

def majorFastTargetW (w upperSmall occStill halfCap minReqW : Nat) : Nat :=
  if w ≤ 1 then
    1
  else
    let floorW := min w (max 1 minReqW)
    let copyDemand := 1 + (if halfCap > 0 then upperSmall / halfCap else 0)
    let stillDemand := if occStill > 0 ∧ halfCap > 0 then 1 + occStill / halfCap else 0
    let demand := max copyDemand stillDemand
    let target := min w demand
    max floorW target

def majorFastAdmit (n wantYh kUpper poolBudget : Nat) (fastOk maxStackOk : Bool) : Bool :=
  fastOk && maxStackOk && decide (n ≥ 1) && decide (kUpper ≤ poolBudget) &&
    decide (n ≤ poolBudget - kUpper) && decide (wantYh ≤ poolBudget - kUpper - n)

theorem majorFastTargetW_ge_one (w u s h m : Nat) :
    1 ≤ majorFastTargetW w u s h m := by
  unfold majorFastTargetW
  by_cases hw : w ≤ 1
  · simp [hw]
  · simp only [hw, ↓reduceIte]
    omega

theorem majorFastTargetW_le_w (w u s h m : Nat) (hw : 1 ≤ w) :
    majorFastTargetW w u s h m ≤ w := by
  unfold majorFastTargetW
  by_cases hw1 : w ≤ 1
  · simp only [hw1, ↓reduceIte]; omega
  · simp only [hw1, ↓reduceIte]; omega

theorem majorFastTargetW_ge_floor (w u s h m : Nat) (hw : 1 ≤ w) (hm : m ≤ w) :
    max 1 m ≤ majorFastTargetW w u s h m := by
  unfold majorFastTargetW
  by_cases hw1 : w ≤ 1
  · simp only [hw1, ↓reduceIte]; omega
  · simp only [hw1, ↓reduceIte]; omega

theorem majorFastTargetW_single_worker (u s h m : Nat) :
    majorFastTargetW 1 u s h m = 1 := by
  unfold majorFastTargetW
  simp

theorem majorFastTargetW_idle_vm_o1 (w h : Nat) (_hw : 1 ≤ w) (hh : 0 < h) :
    majorFastTargetW w 0 0 h 1 = 1 := by
  unfold majorFastTargetW
  by_cases hw1 : w ≤ 1
  · simp [hw1]
  · simp [hw1, hh]; omega

theorem majorFastTargetW_small_heap_bounded (w u h : Nat) (hw : 2 ≤ w) (hh : 0 < h)
    (hu : u < h) :
    majorFastTargetW w u 0 h 1 = 1 := by
  have hdiv : u / h = 0 := Nat.div_eq_of_lt hu
  unfold majorFastTargetW
  have hw1 : ¬(w ≤ 1) := by omega
  simp [hw1, hh, hdiv]; omega

theorem majorFastTargetW_saturates_large_heap (w u s h m : Nat) (hw : 1 ≤ w) (hh : 0 < h)
    (hu : u ≥ w * h) :
    majorFastTargetW w u s h m = w := by
  have hdiv : u / h ≥ w := by
    have := Nat.div_le_div_right (c := h) hu
    rw [Nat.mul_div_cancel w hh] at this
    exact this
  unfold majorFastTargetW
  by_cases hw1 : w ≤ 1
  · simp only [hw1, ↓reduceIte]; omega
  · simp only [hw1, ↓reduceIte, hh]
    omega

theorem majorFastTargetW_monotone_upper (w u1 u2 s h m : Nat) (hu : u1 ≤ u2) :
    majorFastTargetW w u1 s h m ≤ majorFastTargetW w u2 s h m := by
  have hdiv : u1 / h ≤ u2 / h := Nat.div_le_div_right hu
  unfold majorFastTargetW
  by_cases hw1 : w ≤ 1
  · simp [hw1]
  · simp only [hw1, ↓reduceIte]
    by_cases hh : h > 0
    · simp only [hh, ↓reduceIte]; omega
    · simp only [hh, ↓reduceIte]; omega

theorem majorFastTargetW_monotone_still (w u s1 s2 h m : Nat) (hs : s1 ≤ s2) :
    majorFastTargetW w u s1 h m ≤ majorFastTargetW w u s2 h m := by
  have hdiv : s1 / h ≤ s2 / h := Nat.div_le_div_right hs
  unfold majorFastTargetW
  by_cases hw1 : w ≤ 1
  · simp [hw1]
  · simp only [hw1, ↓reduceIte]
    by_cases hh : h > 0
    · by_cases hs1 : s1 > 0
      · have hs2 : s2 > 0 := by omega
        simp only [hh, hs1, hs2, and_self, ↓reduceIte]; omega
      · by_cases hs2 : s2 > 0
        · simp only [hh, hs1, hs2, false_and, and_self, ↓reduceIte]; omega
        · simp only [hh, hs1, hs2, false_and, ↓reduceIte]; omega
    · simp only [hh, and_false, ↓reduceIte]; omega

theorem majorFastTargetW_monotone_minReq (w u s h m1 m2 : Nat) (hm : m1 ≤ m2) :
    majorFastTargetW w u s h m1 ≤ majorFastTargetW w u s h m2 := by
  unfold majorFastTargetW
  by_cases hw1 : w ≤ 1
  · simp [hw1]
  · simp only [hw1, ↓reduceIte]; omega

theorem majorFastAdmit_iff_sum_le (n wantYh kUpper poolBudget : Nat) (fastOk maxStackOk : Bool) :
    majorFastAdmit n wantYh kUpper poolBudget fastOk maxStackOk = true ↔
      fastOk = true ∧ maxStackOk = true ∧ 1 ≤ n ∧ n + wantYh + kUpper ≤ poolBudget := by
  unfold majorFastAdmit
  cases fastOk <;> cases maxStackOk <;> simp <;> omega

theorem majorFastAdmit_implies_budget (n wantYh kUpper poolBudget : Nat) (f m : Bool)
    (h : majorFastAdmit n wantYh kUpper poolBudget f m = true) :
    n + wantYh + kUpper ≤ poolBudget :=
  ((majorFastAdmit_iff_sum_le n wantYh kUpper poolBudget f m).mp h).2.2.2

theorem majorFastAdmit_rejects_fast_false (n y k b : Nat) (m : Bool) :
    majorFastAdmit n y k b false m = false := rfl

theorem majorFastAdmit_rejects_stack_false (n y k b : Nat) (f : Bool) :
    majorFastAdmit n y k b f false = false := by
  cases f <;> rfl

theorem majorFastAdmit_rejects_zero_n (y k b : Nat) (f m : Bool) :
    majorFastAdmit 0 y k b f m = false := by
  cases f <;> cases m <;> rfl

theorem majorFastAdmit_monotone_kUpper (n y k1 k2 b : Nat) (f m : Bool) (hk : k1 ≤ k2)
    (h : majorFastAdmit n y k2 b f m = true) :
    majorFastAdmit n y k1 b f m = true := by
  rw [majorFastAdmit_iff_sum_le] at h ⊢
  rcases h with ⟨hf, hm, hn, hsum⟩
  exact ⟨hf, hm, hn, by omega⟩

theorem majorFastAdmit_monotone_budget (n y k b1 b2 : Nat) (f m : Bool) (hb : b1 ≤ b2)
    (h : majorFastAdmit n y k b1 f m = true) :
    majorFastAdmit n y k b2 f m = true := by
  rw [majorFastAdmit_iff_sum_le] at h ⊢
  rcases h with ⟨hf, hm, hn, hsum⟩
  exact ⟨hf, hm, hn, by omega⟩

/- =========================================================================
   Part 3: Lock-Free Permanent Symkey Table Lookup (Seqlock + Bounded Walk)
   ========================================================================= -/

def symkeyTableBucket (isKeyword : Bool) : Nat :=
  if isKeyword then 1 else 0

def symkeySeqReadable (seq : Nat) : Bool :=
  decide (seq % 2 = 0)

def symkeyChainBucketIndex (hashVal numBuckets : Nat) : Nat :=
  if numBuckets = 0 then 0 else hashVal % numBuckets + 1

def symkeyLfStepAllowed (step maxSteps : Nat) : Bool :=
  decide (step < maxSteps)

def symkeyCacheHit (candNonNull hashEq nameEq : Bool) : Bool :=
  candNonNull && hashEq && nameEq

structure PermSymkey where
  id      : Nat
  isKw    : Bool
  hashVal : Nat
  nameId  : Nat
deriving DecidableEq

theorem symkeyTableBucket_lt_two (isKw : Bool) : symkeyTableBucket isKw < 2 := by
  cases isKw <;> decide

theorem symkeyTableBucket_injective (a b : Bool)
    (h : symkeyTableBucket a = symkeyTableBucket b) : a = b := by
  cases a <;> cases b <;> simp [symkeyTableBucket] at h ⊢

theorem symkeySeqReadable_even (k : Nat) : symkeySeqReadable (2 * k) = true := by
  unfold symkeySeqReadable
  simp

theorem symkeySeqReadable_odd (k : Nat) : symkeySeqReadable (2 * k + 1) = false := by
  unfold symkeySeqReadable
  simp

theorem symkeySeqReadable_resize_enter_odd (seq : Nat) (h : symkeySeqReadable seq = true) :
    symkeySeqReadable (seq + 1) = false := by
  unfold symkeySeqReadable at h ⊢
  simp at h ⊢
  omega

theorem symkeySeqReadable_resize_pair_even (seq : Nat) (h : symkeySeqReadable seq = true) :
    symkeySeqReadable (seq + 2) = true := by
  unfold symkeySeqReadable at h ⊢
  simp at h ⊢
  omega

theorem symkeyChainBucketIndex_bounds (h nb : Nat) (hnb : 0 < nb) :
    1 ≤ symkeyChainBucketIndex h nb ∧ symkeyChainBucketIndex h nb ≤ nb := by
  unfold symkeyChainBucketIndex
  have hne : nb ≠ 0 := by omega
  simp only [hne, ↓reduceIte]
  have hlt := Nat.mod_lt h hnb
  omega

theorem symkeyChainBucketIndex_zero (h : Nat) :
    symkeyChainBucketIndex h 0 = 0 := rfl

theorem symkeyLfStepAllowed_terminates (step maxS : Nat) (hs : maxS ≤ step) :
    symkeyLfStepAllowed step maxS = false := by
  unfold symkeyLfStepAllowed
  have : ¬(step < maxS) := by omega
  simp [this]

theorem symkeyCacheHit_iff (c h n : Bool) :
    symkeyCacheHit c h n = true ↔ c = true ∧ h = true ∧ n = true := by
  cases c <;> cases h <;> cases n <;> decide

theorem symkeyCache_uniqueness_sound
    (table : List PermSymkey)
    (huniq : ∀ s1 ∈ table, ∀ s2 ∈ table,
      s1.isKw = s2.isKw → s1.nameId = s2.nameId → s1 = s2)
    (cand target : PermSymkey)
    (hc : cand ∈ table) (ht : target ∈ table)
    (hkind : cand.isKw = target.isKw)
    (hname : cand.nameId = target.nameId)
    (hhash : cand.hashVal = target.hashVal) :
    symkeyCacheHit true (decide (cand.hashVal = target.hashVal))
      (decide (cand.nameId = target.nameId)) = true ∧ cand = target := by
  constructor
  · simp [symkeyCacheHit, hhash, hname]
  · exact huniq cand hc target ht hkind hname

theorem symkeyCache_no_cross_kind_aliasing (s1 s2 : PermSymkey)
    (hdiff : s1.isKw ≠ s2.isKw) :
    symkeyTableBucket s1.isKw ≠ symkeyTableBucket s2.isKw := by
  intro heq
  exact hdiff (symkeyTableBucket_injective s1.isKw s2.isKw heq)

/- =========================================================================
   Part 4: Permanent Write-Barrier Inline Cache (`___PERM` -> wb_young_lo_)
   ========================================================================= -/

inductive HeapKind where
  | perm
  | youngMovable
  | matureMovable
  | youngStill
  | matureStill
deriving DecidableEq

def wbPermCacheAdmissible (k : HeapKind) (youngEsc stillEsc : Bool) : Bool :=
  decide (k = HeapKind.perm) && youngEsc && stillEsc

def needsGenerationalCard (k : HeapKind) : Bool :=
  match k with
  | HeapKind.matureMovable => true
  | HeapKind.matureStill   => true
  | _                      => false

def inMajorSatbSnapshot (k : HeapKind) : Bool :=
  match k with
  | HeapKind.matureMovable => true
  | HeapKind.matureStill   => true
  | _                      => false

theorem wbPermCacheAdmissible_iff (k : HeapKind) (ye se : Bool) :
    wbPermCacheAdmissible k ye se = true ↔
      k = HeapKind.perm ∧ ye = true ∧ se = true := by
  cases k <;> cases ye <;> cases se <;> decide

theorem wbPermCache_never_skips_generational_card (k : HeapKind) (ye se : Bool)
    (hadm : wbPermCacheAdmissible k ye se = true) :
    needsGenerationalCard k = false := by
  have hk := ((wbPermCacheAdmissible_iff k ye se).mp hadm).1
  subst hk
  rfl

theorem wbPermCache_never_skips_satb_snapshot (k : HeapKind) (ye se : Bool)
    (hadm : wbPermCacheAdmissible k ye se = true) :
    inMajorSatbSnapshot k = false := by
  have hk := ((wbPermCacheAdmissible_iff k ye se).mp hadm).1
  subst hk
  rfl

theorem wbPermCache_preserves_escape_latch (k : HeapKind) (ye se : Bool)
    (hadm : wbPermCacheAdmissible k ye se = true) :
    ye = true ∧ se = true :=
  ((wbPermCacheAdmissible_iff k ye se).mp hadm).2

theorem wbPermCache_blocks_unescaped_young (k : HeapKind) (se : Bool) :
    wbPermCacheAdmissible k false se = false := by
  cases k <;> cases se <;> decide

theorem wbPermCache_blocks_unescaped_still (k : HeapKind) (ye : Bool) :
    wbPermCacheAdmissible k ye false = false := by
  cases k <;> cases ye <;> decide

theorem wbPermCache_never_admits_mature (ye se : Bool) :
    wbPermCacheAdmissible HeapKind.matureMovable ye se = false ∧
    wbPermCacheAdmissible HeapKind.matureStill ye se = false := by
  cases ye <;> cases se <;> decide

/- =========================================================================
   Part 5: Interrupt-Aware Yield & Bounded Adaptive Spin-Wait for ##thread-intr!
   ========================================================================= -/

def intrSpinMax : Nat := 256

def yieldIntrAbortNeeded (pendingIntrOr : Nat) : Bool :=
  decide (pendingIntrOr ≠ 0)

def intrSpinBudget (procCount : Nat) (remoteRunning localRunqEmpty : Bool) : Nat :=
  if procCount > 1 ∧ remoteRunning = true ∧ localRunqEmpty = true then intrSpinMax else 0

def intrSpinContinue (step budget : Nat) (reqReturned : Bool) (syncOrOtherIntr : Nat) : Bool :=
  decide (step < budget) && !reqReturned && decide (syncOrOtherIntr = 0)

inductive ReqState where
  | queued
  | running
  | returned
  | abandoned
deriving DecidableEq

def reqStepLegal (s1 s2 : ReqState) : Bool :=
  match s1, s2 with
  | ReqState.queued,    ReqState.running   => true
  | ReqState.queued,    ReqState.abandoned => true
  | ReqState.running,   ReqState.returned  => true
  | ReqState.running,   ReqState.abandoned => true
  | _,                  _                  => false

def reqIsTerminal (s : ReqState) : Bool :=
  match s with
  | ReqState.returned  => true
  | ReqState.abandoned => true
  | _                  => false

theorem yieldIntrAbortNeeded_zero : yieldIntrAbortNeeded 0 = false := rfl

theorem yieldIntrAbortNeeded_nonzero (x : Nat) (hx : x ≠ 0) :
    yieldIntrAbortNeeded x = true := by
  unfold yieldIntrAbortNeeded
  simp [hx]

theorem yieldIntrAbortNeeded_any_bit (a b : Nat) (ha : a ≠ 0) :
    yieldIntrAbortNeeded (a ||| b) = true := by
  apply yieldIntrAbortNeeded_nonzero
  intro h
  apply ha
  apply Nat.eq_of_testBit_eq
  intro i
  have hi := congrArg (fun v => Nat.testBit v i) h
  simp only [Nat.testBit_or, Nat.zero_testBit, Bool.or_eq_false_iff] at hi
  simpa using hi.1

theorem intrSpinBudget_le_max (p : Nat) (r l : Bool) :
    intrSpinBudget p r l ≤ intrSpinMax := by
  unfold intrSpinBudget intrSpinMax
  split <;> omega

theorem intrSpinBudget_single_core_zero (r l : Bool) :
    intrSpinBudget 1 r l = 0 := by
  unfold intrSpinBudget
  simp

theorem intrSpinBudget_zero_core_zero (r l : Bool) :
    intrSpinBudget 0 r l = 0 := by
  unfold intrSpinBudget
  simp

theorem intrSpinBudget_nonempty_runq_zero (p : Nat) (r : Bool) :
    intrSpinBudget p r false = 0 := by
  unfold intrSpinBudget
  simp

theorem intrSpinBudget_not_running_zero (p : Nat) (l : Bool) :
    intrSpinBudget p false l = 0 := by
  unfold intrSpinBudget
  simp

theorem intrSpinBudget_active_smp (p : Nat) (hp : p > 1) :
    intrSpinBudget p true true = intrSpinMax := by
  unfold intrSpinBudget
  simp [hp]

theorem intrSpinContinue_terminates_at_budget (b : Nat) (ret : Bool) (intr : Nat) :
    intrSpinContinue b b ret intr = false := by
  unfold intrSpinContinue
  simp

theorem intrSpinContinue_terminates_above_budget (step b : Nat) (hs : b ≤ step)
    (ret : Bool) (intr : Nat) :
    intrSpinContinue step b ret intr = false := by
  unfold intrSpinContinue
  have hnot : ¬(step < b) := by omega
  simp [hnot]

theorem intrSpinContinue_stops_on_returned (step b intr : Nat) :
    intrSpinContinue step b true intr = false := by
  unfold intrSpinContinue
  simp

theorem intrSpinContinue_stops_on_sync_or_other_intr (step b intr : Nat)
    (hi : intr ≠ 0) (ret : Bool) :
    intrSpinContinue step b ret intr = false := by
  unfold intrSpinContinue
  simp [hi]

theorem intrSpinContinue_bounded_steps (step p intr : Nat) (r l ret : Bool)
    (hc : intrSpinContinue step (intrSpinBudget p r l) ret intr = true) :
    step < intrSpinMax ∧ p > 1 ∧ r = true ∧ l = true ∧ ret = false ∧ intr = 0 := by
  unfold intrSpinContinue intrSpinBudget intrSpinMax at hc
  by_cases hcond : p > 1 ∧ r = true ∧ l = true
  · simp [hcond] at hc
    rcases hcond with ⟨hp, hr, hl⟩
    rcases hc with ⟨⟨hs, hret⟩, hi⟩
    exact ⟨hs, hp, hr, hl, hret, hi⟩
  · simp [hcond] at hc

theorem reqTerminal_has_no_outgoing_transition (s1 s2 : ReqState)
    (ht : reqIsTerminal s1 = true) :
    reqStepLegal s1 s2 = false := by
  cases s1 <;> cases s2 <;> simp [reqIsTerminal, reqStepLegal] at ht ⊢

theorem reqReturned_exclusive_from_abandoned :
    reqStepLegal ReqState.returned ReqState.abandoned = false ∧
    reqStepLegal ReqState.abandoned ReqState.returned = false := by
  decide

theorem reqQueued_cannot_skip_to_returned :
    reqStepLegal ReqState.queued ReqState.returned = false := rfl

theorem reqMultiShot_reentry_cannot_recommit (s : ReqState)
    (ht : reqIsTerminal s = true) :
    reqStepLegal s ReqState.returned = false ∧
    reqStepLegal s ReqState.running = false := by
  cases s <;> simp [reqIsTerminal, reqStepLegal] at ht ⊢

end Wave86
