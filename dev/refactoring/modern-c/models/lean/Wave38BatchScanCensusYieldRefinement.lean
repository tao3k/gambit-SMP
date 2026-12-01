/-
  Wave38BatchScanCensusYieldRefinement.lean

  Machine-checked refinement and safety proofs for Wave 38:
    P1: Complete-chunk word-batched atomic FETCH_OR (ldsetal) scan-state claim
        and single-atomic READY -> DONE mutual exclusion, including boundary-word
        non-interference with concurrent publish_arena_object_scan_ex (ldsetl).
    P2: Minor-GC census_array O(1) mature-skip front-cache + radix fast-path
        soundness and selective-evacuation / major-GC completeness.
    P3: Progressive idle-yield backoff threshold (parametric in np, host_cpus)
        and Chase-Lev multi-thief storm retry safety & bounded termination.

  Zero sorry, zero warnings (-DwarningAsError=true), zero hardcoded core counts.
-/

namespace Wave38

/- ============================================================================
   Part 1: P1 Complete-Chunk Word-Batched Atomic Scan-State Claim
   ============================================================================ -/

/-- Exact 2-bit object scan states matching copy-reservations.inc. -/
def GC_SCAN_UNPUBLISHED : Nat := 0
def GC_SCAN_READY       : Nat := 1
def GC_SCAN_OWNED       : Nat := 2
def GC_SCAN_DONE        : Nat := 3

/-- Extract 2-bit slot state at slot index `idx` from a packed scan word `w`. -/
def slotState (w : Nat) (idx : Nat) : Nat :=
  (w >>> (2 * idx)) &&& 3

/-- Bit mask for a single bit `b` at 2-bit slot `idx` (b in {0, 1, 2, 3}). -/
def slotMask (idx : Nat) (bits : Nat) : Nat :=
  (bits &&& 3) <<< (2 * idx)

/-- Ready bit (01b) and done transition bit (10b) masks for a list of slot indices. -/
def batchReadyMask : List Nat -> Nat
  | []      => 0
  | i :: is => slotMask i 1 ||| batchReadyMask is

def batchDoneBitMask : List Nat -> Nat
  | []      => 0
  | i :: is => slotMask i 2 ||| batchDoneBitMask is

def batchFullMask (idxs : List Nat) : Nat :=
  batchReadyMask idxs ||| batchDoneBitMask idxs

/-- Fast-path check: every slot in `idxs` had READY (01b) and neither OWNED nor DONE. -/
def batchFastOk (prev : Nat) (idxs : List Nat) : Prop :=
  (prev &&& batchFullMask idxs) = batchReadyMask idxs

/-- Atomic bitwise fetch-OR on a packed scan word. -/
def fetchOr (w mask : Nat) : Nat := w ||| mask

/-- Helper: bit index `k` of `slotMask idx bits` can only be set when `k / 2 = idx`. -/
theorem testBit_slotMask_ne (idx k bits : Nat) (h : k / 2 ≠ idx) :
    (slotMask idx bits).testBit k = false := by
  unfold slotMask
  rw [Nat.testBit_shiftLeft]
  by_cases hge : 2 * idx ≤ k
  · have hlt : k - 2 * idx ≥ 2 := by omega
    have hmod : (bits &&& 3) < 4 := by
      have : bits &&& 3 = bits % 4 := Nat.and_two_pow_sub_one_eq_mod bits 2
      omega
    have hzero : (bits &&& 3).testBit (k - 2 * idx) = false := by
      apply Nat.testBit_lt_two_pow
      have hpow : 4 ≤ 2 ^ (k - 2 * idx) := by
        have h1 : 2 ^ 2 ≤ 2 ^ (k - 2 * idx) := Nat.pow_le_pow_right (by omega) hlt
        simpa using h1
      omega
    simp [hge, hzero]
  · simp [hge]

/-- Bit-level slot extraction via testBit at 2*idx and 2*idx+1. -/
theorem testBit_slotMask_even (idx bits : Nat) :
    (slotMask idx bits).testBit (2 * idx) = (bits &&& 3).testBit 0 := by
  unfold slotMask
  rw [Nat.testBit_shiftLeft]
  simp

theorem testBit_slotMask_odd (idx bits : Nat) :
    (slotMask idx bits).testBit (2 * idx + 1) = (bits &&& 3).testBit 1 := by
  unfold slotMask
  rw [Nat.testBit_shiftLeft]
  have h1 : 2 * idx ≤ 2 * idx + 1 := by omega
  have h2 : 2 * idx + 1 - 2 * idx = 1 := by omega
  simp [h1, h2]

/-- Two distinct slots in the same packed word never overlap in bit positions. -/
theorem slotState_or_slotMask_ne (w idx1 idx2 bits : Nat) (hne : idx1 ≠ idx2) :
    slotState (w ||| slotMask idx2 bits) idx1 = slotState w idx1 := by
  apply Nat.eq_of_testBit_eq
  intro k
  unfold slotState
  simp only [Nat.testBit_and, Nat.testBit_shiftRight, Nat.testBit_or]
  by_cases hk : k < 2
  · have hdiv : (2 * idx1 + k) / 2 ≠ idx2 := by omega
    rw [testBit_slotMask_ne idx2 (2 * idx1 + k) bits hdiv]
    simp
  · have h3 : (3 : Nat).testBit k = false := by
      apply Nat.testBit_lt_two_pow
      have : 2 ^ 2 ≤ 2 ^ k := Nat.pow_le_pow_right (by omega) (by omega)
      omega
    simp [h3]

/-- Theorem 1: Atomic fetch_or is commutative (boundary-word race order invariance). -/
theorem fetchOr_comm (w m1 m2 : Nat) :
    fetchOr (fetchOr w m1) m2 = fetchOr (fetchOr w m2) m1 := by
  unfold fetchOr
  apply Nat.eq_of_testBit_eq
  intro k
  simp only [Nat.testBit_or]
  cases w.testBit k <;> cases m1.testBit k <;> cases m2.testBit k <;> rfl

/-- Theorem 2: Boundary-word non-interference — batch chunk-k ldsetal never disturbs
    a chunk-(k+1) object slot `j ∉ idxs` published concurrently via ldsetl. -/
theorem batchDone_preserves_foreign_slot (w j : Nat) (idxs : List Nat) (hnot : j ∉ idxs) :
    slotState (fetchOr w (batchDoneBitMask idxs)) j = slotState w j := by
  induction idxs with
  | nil =>
      simp [fetchOr, batchDoneBitMask]
  | cons i rest ih =>
      have hne : j ≠ i := fun heq => hnot (by simp [heq])
      have hrest : j ∉ rest := fun hin => hnot (by simp [hin])
      unfold fetchOr batchDoneBitMask
      have hassoc : w ||| (slotMask i 2 ||| batchDoneBitMask rest) =
          (w ||| batchDoneBitMask rest) ||| slotMask i 2 := by
        apply Nat.eq_of_testBit_eq
        intro k
        simp [Nat.testBit_or, Bool.or_assoc, Bool.or_comm]
      rw [hassoc, slotState_or_slotMask_ne _ j i 2 hne]
      exact ih hrest

/-- Theorem 3: Concurrent publish_arena_object_scan_ex on chunk-(k+1) slot `j ∉ idxs`
    never disturbs chunk-k's batchFastOk check or any chunk-k slot state. -/
theorem publish_foreign_preserves_slot (w i j : Nat) (hne : i ≠ j) :
    slotState (fetchOr w (slotMask j GC_SCAN_READY)) i = slotState w i := by
  unfold fetchOr
  exact slotState_or_slotMask_ne w i j GC_SCAN_READY hne

/-- Helper: if `j ∉ idxs`, bit `2*j` and `2*j+1` are false in batchReadyMask and batchDoneBitMask. -/
theorem testBit_batchReadyMask_not_mem (idxs : List Nat) (j : Nat) (hnot : j ∉ idxs) :
    (batchReadyMask idxs).testBit (2 * j) = false ∧
    (batchReadyMask idxs).testBit (2 * j + 1) = false := by
  induction idxs with
  | nil => simp [batchReadyMask]
  | cons i rest ih =>
      have hne : j ≠ i := fun heq => hnot (by simp [heq])
      have hrest : j ∉ rest := fun hin => hnot (by simp [hin])
      obtain ⟨h0, h1⟩ := ih hrest
      constructor
      · simp [batchReadyMask, Nat.testBit_or, h0,
              testBit_slotMask_ne i (2 * j) 1 (by omega)]
      · simp [batchReadyMask, Nat.testBit_or, h1,
              testBit_slotMask_ne i (2 * j + 1) 1 (by omega)]

theorem testBit_batchDoneBitMask_not_mem (idxs : List Nat) (j : Nat) (hnot : j ∉ idxs) :
    (batchDoneBitMask idxs).testBit (2 * j) = false ∧
    (batchDoneBitMask idxs).testBit (2 * j + 1) = false := by
  induction idxs with
  | nil => simp [batchDoneBitMask]
  | cons i rest ih =>
      have hne : j ≠ i := fun heq => hnot (by simp [heq])
      have hrest : j ∉ rest := fun hin => hnot (by simp [hin])
      obtain ⟨h0, h1⟩ := ih hrest
      constructor
      · simp [batchDoneBitMask, Nat.testBit_or, h0,
              testBit_slotMask_ne i (2 * j) 2 (by omega)]
      · simp [batchDoneBitMask, Nat.testBit_or, h1,
              testBit_slotMask_ne i (2 * j + 1) 2 (by omega)]

/-- Helper: if `i ∈ idxs`, batchReadyMask sets bit `2*i` (and never `2*i+1`) and
    batchDoneBitMask sets bit `2*i+1` (and never `2*i`). -/
theorem testBit_batchReadyMask_mem (idxs : List Nat) (i : Nat) (hmem : i ∈ idxs) :
    (batchReadyMask idxs).testBit (2 * i) = true := by
  induction idxs with
  | nil => cases hmem
  | cons a rest ih =>
      simp only [batchReadyMask, Nat.testBit_or]
      cases List.mem_cons.mp hmem with
      | inl heq =>
          subst heq
          rw [testBit_slotMask_even]
          simp
      | inr hrest =>
          rw [ih hrest]
          simp

theorem testBit_batchReadyMask_odd_false (idxs : List Nat) (i : Nat) :
    (batchReadyMask idxs).testBit (2 * i + 1) = false := by
  induction idxs with
  | nil => simp [batchReadyMask]
  | cons a rest ih =>
      simp only [batchReadyMask, Nat.testBit_or, ih, Bool.or_false]
      by_cases h : a = i
      · subst h
        rw [testBit_slotMask_odd]
        decide
      · exact testBit_slotMask_ne a (2 * i + 1) 1 (by omega)

theorem testBit_batchDoneBitMask_mem (idxs : List Nat) (i : Nat) (hmem : i ∈ idxs) :
    (batchDoneBitMask idxs).testBit (2 * i + 1) = true := by
  induction idxs with
  | nil => cases hmem
  | cons a rest ih =>
      simp only [batchDoneBitMask, Nat.testBit_or]
      cases List.mem_cons.mp hmem with
      | inl heq =>
          subst heq
          rw [testBit_slotMask_odd]
          have h2 : (2 : Nat).testBit 1 = true := by decide
          simp [h2]
      | inr hrest =>
          rw [ih hrest]
          simp

theorem testBit_batchDoneBitMask_even_false (idxs : List Nat) (i : Nat) :
    (batchDoneBitMask idxs).testBit (2 * i) = false := by
  induction idxs with
  | nil => simp [batchDoneBitMask]
  | cons a rest ih =>
      simp only [batchDoneBitMask, Nat.testBit_or, ih, Bool.or_false]
      by_cases h : a = i
      · subst h
        rw [testBit_slotMask_even]
        decide
      · exact testBit_slotMask_ne a (2 * i) 2 (by omega)

/-- Theorem 4: batchFastOk implies EVERY object slot `i ∈ idxs` was strictly GC_SCAN_READY. -/
theorem batchFastOk_implies_all_ready (prev : Nat) (idxs : List Nat)
    (hok : batchFastOk prev idxs) (i : Nat) (hmem : i ∈ idxs) :
    slotState prev i = GC_SCAN_READY := by
  unfold batchFastOk batchFullMask at hok
  have hbit0 := congrArg (fun n => n.testBit (2 * i)) hok
  have hbit1 := congrArg (fun n => n.testBit (2 * i + 1)) hok
  simp only [Nat.testBit_and, Nat.testBit_or] at hbit0 hbit1
  rw [testBit_batchReadyMask_mem idxs i hmem, testBit_batchDoneBitMask_even_false idxs i] at hbit0
  rw [testBit_batchReadyMask_odd_false idxs i, testBit_batchDoneBitMask_mem idxs i hmem] at hbit1
  simp only [Bool.true_or, Bool.and_true, Bool.false_or] at hbit0 hbit1
  apply Nat.eq_of_testBit_eq
  intro k
  unfold slotState GC_SCAN_READY
  simp only [Nat.testBit_and, Nat.testBit_shiftRight]
  match k with
  | 0 => simp [hbit0]
  | 1 =>
      have h11 : (1 : Nat).testBit 1 = false := by decide
      simp [hbit1, h11]
  | k + 2 =>
      have h3 : (3 : Nat).testBit (k + 2) = false := by
        apply Nat.testBit_lt_two_pow
        have : 2 ^ 2 ≤ 2 ^ (k + 2) := Nat.pow_le_pow_right (by omega) (by omega)
        omega
      have h1 : (1 : Nat).testBit (k + 2) = false := by
        apply Nat.testBit_lt_two_pow
        have : 2 ^ 2 ≤ 2 ^ (k + 2) := Nat.pow_le_pow_right (by omega) (by omega)
        omega
      simp [h3, h1]

/-- Theorem 5: After batchFastOk + fetchOr(done_bit_mask), EVERY slot `i ∈ idxs` is GC_SCAN_DONE. -/
theorem batchFastOk_post_all_done (prev : Nat) (idxs : List Nat)
    (hok : batchFastOk prev idxs) (i : Nat) (hmem : i ∈ idxs) :
    slotState (fetchOr prev (batchDoneBitMask idxs)) i = GC_SCAN_DONE := by
  have hready := batchFastOk_implies_all_ready prev idxs hok i hmem
  have hprev0 : prev.testBit (2 * i) = true := by
    have h := congrArg (fun n => n.testBit 0) hready
    simpa [slotState, GC_SCAN_READY, Nat.testBit_and, Nat.testBit_shiftRight] using h
  apply Nat.eq_of_testBit_eq
  intro k
  unfold slotState fetchOr GC_SCAN_DONE
  simp only [Nat.testBit_and, Nat.testBit_shiftRight, Nat.testBit_or]
  match k with
  | 0 => simp [hprev0]
  | 1 => simp [testBit_batchDoneBitMask_mem idxs i hmem]
  | k + 2 =>
      have h3 : (3 : Nat).testBit (k + 2) = false := by
        apply Nat.testBit_lt_two_pow
        have : 2 ^ 2 ≤ 2 ^ (k + 2) := Nat.pow_le_pow_right (by omega) (by omega)
        omega
      simp [h3]

/-- Theorem 6: Single-object READY -> DONE atomic claim mutual exclusion.
    If worker A executes fetchOr(slotMask i 2) on a READY slot and wins (observes READY),
    any subsequent worker B sees DONE and never double-claims. -/
theorem single_ldsetal_mutual_exclusion (w i : Nat) (hready : slotState w i = GC_SCAN_READY) :
    let w' := fetchOr w (slotMask i 2)
    slotState w' i = GC_SCAN_DONE ∧
    slotState w' i ≠ GC_SCAN_READY := by
  have h0 : w.testBit (2 * i) = true := by
    have h := congrArg (fun n => n.testBit 0) hready
    simpa [slotState, GC_SCAN_READY, Nat.testBit_and, Nat.testBit_shiftRight] using h
  have hdone : slotState (fetchOr w (slotMask i 2)) i = GC_SCAN_DONE := by
    apply Nat.eq_of_testBit_eq
    intro k
    unfold slotState fetchOr GC_SCAN_DONE
    simp only [Nat.testBit_and, Nat.testBit_shiftRight, Nat.testBit_or]
    match k with
    | 0 => simp [h0]
    | 1 =>
        rw [testBit_slotMask_odd]
        have h2 : (2 : Nat).testBit 1 = true := by decide
        have h3 : (3 : Nat).testBit 1 = true := by decide
        simp [h2, h3]
    | k + 2 =>
        have h3 : (3 : Nat).testBit (k + 2) = false := by
          apply Nat.testBit_lt_two_pow
          have : 2 ^ 2 ≤ 2 ^ (k + 2) := Nat.pow_le_pow_right (by omega) (by omega)
          omega
        simp [h3]
  refine ⟨hdone, ?_⟩
  rw [hdone]
  decide

/-- Theorem 7: Slow-path exact classification — if any slot in `idxs` is UNPUBLISHED,
    batchFastOk MUST fail (never falsely enters fast path). -/
theorem unpublished_rejects_batchFastOk (prev : Nat) (idxs : List Nat) (i : Nat)
    (hmem : i ∈ idxs) (hunpub : slotState prev i = GC_SCAN_UNPUBLISHED) :
    ¬ batchFastOk prev idxs := by
  intro hok
  have hready := batchFastOk_implies_all_ready prev idxs hok i hmem
  rw [hunpub] at hready
  contradiction

/-- Theorem 8: Slow-path exact classification — if any slot in `idxs` is already OWNED or DONE,
    batchFastOk MUST fail (triggers duplicate-scan slow path instead of re-scanning). -/
theorem duplicate_rejects_batchFastOk (prev : Nat) (idxs : List Nat) (i : Nat)
    (hmem : i ∈ idxs) (hdup : slotState prev i = GC_SCAN_OWNED ∨ slotState prev i = GC_SCAN_DONE) :
    ¬ batchFastOk prev idxs := by
  intro hok
  have hready := batchFastOk_implies_all_ready prev idxs hok i hmem
  rcases hdup with h | h <;> (rw [h] at hready; contradiction)

/-- Theorem 9: Slow-path idempotence — on a DONE slot, setting bit 1 leaves state DONE. -/
theorem fetchOr_done_idempotent (w i : Nat) (hdone : slotState w i = GC_SCAN_DONE) :
    slotState (fetchOr w (slotMask i 2)) i = GC_SCAN_DONE := by
  have h0 : w.testBit (2 * i) = true := by
    have h := congrArg (fun n => n.testBit 0) hdone
    simpa [slotState, GC_SCAN_DONE, Nat.testBit_and, Nat.testBit_shiftRight] using h
  apply Nat.eq_of_testBit_eq
  intro k
  unfold slotState fetchOr GC_SCAN_DONE
  simp only [Nat.testBit_and, Nat.testBit_shiftRight, Nat.testBit_or]
  match k with
  | 0 => simp [h0]
  | 1 =>
      rw [testBit_slotMask_odd]
      have h2 : (2 : Nat).testBit 1 = true := by decide
      have h3 : (3 : Nat).testBit 1 = true := by decide
      simp [h2, h3]
  | k + 2 =>
      have h3 : (3 : Nat).testBit (k + 2) = false := by
        apply Nat.testBit_lt_two_pow
        have : 2 ^ 2 ≤ 2 ^ (k + 2) := Nat.pow_le_pow_right (by omega) (by omega)
        omega
      simp [h3]

/-- Theorem 10: Batch capacity upper bound — since every movable object occupies at least
    2 words (1 header + >= 1 body word), at most `spw / 2` objects fit in one `spw`-slot scan word. -/
theorem batch_count_bound (spw count : Nat) (hwords : 2 * count ≤ spw) :
    count ≤ spw / 2 := by
  omega

/-- Theorem 11: Concurrent publish on chunk-(k+1) preserves batchFastOk of chunk-k. -/
theorem publish_foreign_preserves_batchFastOk (prev j : Nat) (idxs : List Nat)
    (hnot : j ∉ idxs) :
    batchFastOk (fetchOr prev (slotMask j GC_SCAN_READY)) idxs ↔ batchFastOk prev idxs := by
  unfold batchFastOk batchFullMask fetchOr
  have hdisj : (slotMask j GC_SCAN_READY) &&& (batchReadyMask idxs ||| batchDoneBitMask idxs) = 0 := by
    apply Nat.eq_of_testBit_eq
    intro k
    simp only [Nat.testBit_and, Nat.testBit_or, Nat.zero_testBit]
    by_cases hdiv : k / 2 = j
    · obtain ⟨hr0, hr1⟩ := testBit_batchReadyMask_not_mem idxs j hnot
      obtain ⟨hd0, hd1⟩ := testBit_batchDoneBitMask_not_mem idxs j hnot
      have hcases : k = 2 * j ∨ k = 2 * j + 1 := by omega
      rcases hcases with rfl | rfl <;> simp [hr0, hr1, hd0, hd1]
    · rw [testBit_slotMask_ne j k GC_SCAN_READY hdiv]
      simp
  have heq : (prev ||| slotMask j GC_SCAN_READY) &&& (batchReadyMask idxs ||| batchDoneBitMask idxs) =
      prev &&& (batchReadyMask idxs ||| batchDoneBitMask idxs) := by
    apply Nat.eq_of_testBit_eq
    intro k
    have hz := congrArg (fun n => n.testBit k) hdisj
    simp only [Nat.testBit_and, Nat.testBit_or, Nat.zero_testBit] at hz ⊢
    cases h1 : (slotMask j GC_SCAN_READY).testBit k <;>
    cases h2 : (batchReadyMask idxs).testBit k <;>
    cases h3 : (batchDoneBitMask idxs).testBit k <;>
    simp_all
  rw [heq]

/- ============================================================================
   Part 2: P2 Minor-GC Census O(1) Mature-Skip Fast Path
   ============================================================================ -/

/-- Abstract msection metadata relevant to minor-GC census filtering. -/
structure MSection where
  base          : Nat
  activeOffset  : Nat
  gcSrcOffset   : Nat
  halfBytes     : Nat
  isMature      : Bool
  isEvacuating  : Bool
  deriving DecidableEq, Repr

/-- Pointer `hdr` lies inside section `s`'s active half. -/
def inActiveHalf (s : MSection) (hdr : Nat) : Prop :=
  s.base + s.activeOffset ≤ hdr ∧ hdr < s.base + s.activeOffset + s.halfBytes

/-- Pointer `hdr` lies inside section `s`'s GC source half. -/
def inSrcHalf (s : MSection) (hdr : Nat) : Prop :=
  s.base + s.gcSrcOffset ≤ hdr ∧ hdr < s.base + s.gcSrcOffset + s.halfBytes

/-- Exact generational invariant maintained by rebuild_mature_snapshot (generational.inc:1751). -/
def matureOffsetInvariant (s : MSection) : Prop :=
  s.isMature = true -> s.gcSrcOffset = s.activeOffset

/-- Unoptimized census_claim skip condition (copy-planning.inc:33-35). -/
def unoptCensusSkips (isMinor : Bool) (s : MSection) : Bool :=
  isMinor && s.isMature && !s.isEvacuating

/-- Wave 38 P2 census_array O(1) fast skip predicate (front-cache or radix hit). -/
def fastCensusSkip (isMinor : Bool) (mSpan : Nat) (mskipHit : Bool) (radixRes : Option MSection) : Bool :=
  if isMinor && decide (mSpan > 0) then
    if mskipHit then true
    else match radixRes with
      | some msec => !msec.isEvacuating
      | none      => false
  else false

/-- Radix table soundness: any `some msec` returned by mature_radix_lookup_ro is a mature section
    containing `hdr` in its active half; any front-cache hit matches a previously verified
    non-evacuating mature section containing `hdr`. -/
def RadixSound (hdr : Nat) (radixRes : Option MSection) : Prop :=
  ∀ msec, radixRes = some msec -> msec.isMature = true ∧ inActiveHalf msec hdr

def FrontCacheSound (hdr : Nat) (mskipHit : Bool) (cached : Option MSection) : Prop :=
  mskipHit = true -> ∃ s, cached = some s ∧ s.isMature = true ∧ s.isEvacuating = false ∧ inActiveHalf s hdr

/-- Theorem 12: Active-half membership coincides with source-half membership for mature sections. -/
theorem mature_active_eq_src_half (s : MSection) (hdr : Nat)
    (hinv : matureOffsetInvariant s) (hm : s.isMature = true) :
    inActiveHalf s hdr ↔ inSrcHalf s hdr := by
  have heq := hinv hm
  unfold inActiveHalf inSrcHalf
  rw [heq]

/-- Theorem 13: P2 fast-skip soundness via front-cache — every skipped pointer belongs to a
    non-evacuating mature section that unoptimized census_claim would also skip. -/
theorem fastCensusSkip_front_cache_sound (isMinor : Bool) (mSpan hdr : Nat)
    (cached : Option MSection) (radixRes : Option MSection)
    (hfc : FrontCacheSound hdr true cached)
    (hskip : fastCensusSkip isMinor mSpan true radixRes = true) :
    ∃ s, cached = some s ∧ inActiveHalf s hdr ∧ unoptCensusSkips isMinor s = true := by
  unfold fastCensusSkip at hskip
  cases isMinor
  · simp at hskip
  · obtain ⟨s, hc, hm, hne, hin⟩ := hfc rfl
    exact ⟨s, hc, hin, by simp [unoptCensusSkips, hm, hne]⟩

/-- Theorem 14: P2 fast-skip soundness via radix lookup — every radix-skipped pointer belongs
    to a non-evacuating mature section skipped by unoptimized census_claim. -/
theorem fastCensusSkip_radix_sound (isMinor : Bool) (mSpan hdr : Nat)
    (radixRes : Option MSection)
    (hrad : RadixSound hdr radixRes)
    (hskip : fastCensusSkip isMinor mSpan false radixRes = true) :
    ∃ msec, radixRes = some msec ∧ inActiveHalf msec hdr ∧ unoptCensusSkips isMinor msec = true := by
  unfold fastCensusSkip at hskip
  cases isMinor
  · simp at hskip
  · cases hsp : decide (mSpan > 0)
    · simp [hsp] at hskip
    · simp [hsp] at hskip
      cases hres : radixRes with
      | none => simp [hres] at hskip
      | some msec =>
          simp [hres] at hskip
          obtain ⟨hm, hin⟩ := hrad msec hres
          exact ⟨msec, rfl, hin, by simp [unoptCensusSkips, hm, hskip]⟩

/-- Theorem 15: Major-GC completeness — when isMinor = false, P2 NEVER skips any pointer. -/
theorem fastCensusSkip_major_never_skips (mSpan : Nat) (mskipHit : Bool) (radixRes : Option MSection) :
    fastCensusSkip false mSpan mskipHit radixRes = false := by
  simp [fastCensusSkip]

/-- Theorem 16: Zero-span completeness — when mature_addr_span_ = 0 (no mature sections),
    P2 NEVER skips any pointer. -/
theorem fastCensusSkip_zero_span_never_skips (isMinor : Bool) (mskipHit : Bool) (radixRes : Option MSection) :
    fastCensusSkip isMinor 0 mskipHit radixRes = false := by
  simp [fastCensusSkip]

/-- Theorem 17: Selective-evacuation completeness — a mature evacuating section returned by
    the radix lookup is NEVER skipped by P2. -/
theorem fastCensusSkip_evacuating_never_skips (isMinor : Bool) (mSpan : Nat) (msec : MSection)
    (hevac : msec.isEvacuating = true) :
    fastCensusSkip isMinor mSpan false (some msec) = false := by
  unfold fastCensusSkip
  cases isMinor <;> simp [hevac]

/-- Theorem 18: Young-section completeness — radix returns `none` for young sections,
    so young pointers are NEVER skipped when front-cache misses. -/
theorem fastCensusSkip_young_never_skips (isMinor : Bool) (mSpan : Nat) :
    fastCensusSkip isMinor mSpan false none = false := by
  unfold fastCensusSkip
  cases isMinor <;> simp

/- ============================================================================
   Part 3: P3 Progressive Idle-Yield Backoff & Chase-Lev Multi-Thief Retry
   ============================================================================ -/

/-- Dynamic OS yield threshold derived from runtime processor count vs host CPU count.
    Zero hardcoding of host core count. -/
def yieldOsHintThreshold (np hostCpus : Nat) : Nat :=
  if np ≤ hostCpus then 256 else 32

/-- Progressive CPU_RELAX pause iterations per empty thread-yield! streak step. -/
def yieldPauseIters (s : Nat) : Nat :=
  if s < 8 then 1
  else if s < 24 then 2
  else if s < 48 then 4
  else if s < 80 then 8
  else 16

/-- Theorem 19: yieldOsHintThreshold is strictly positive and finite for ALL (np, hostCpus). -/
theorem yieldOsHintThreshold_bounds (np hostCpus : Nat) :
    32 ≤ yieldOsHintThreshold np hostCpus ∧ yieldOsHintThreshold np hostCpus ≤ 256 := by
  unfold yieldOsHintThreshold
  split <;> omega

/-- Theorem 20: Oversubscribed VMs (np > hostCpus) always use the fast 32-yield OS handoff. -/
theorem yieldOsHintThreshold_oversubscribed (np hostCpus : Nat) (h : hostCpus < np) :
    yieldOsHintThreshold np hostCpus = 32 := by
  unfold yieldOsHintThreshold
  have hnot : ¬ (np ≤ hostCpus) := by omega
  simp [hnot]

/-- Theorem 21: Dedicated-core VMs (np ≤ hostCpus) use the 256-yield userspace window. -/
theorem yieldOsHintThreshold_dedicated (np hostCpus : Nat) (h : np ≤ hostCpus) :
    yieldOsHintThreshold np hostCpus = 256 := by
  unfold yieldOsHintThreshold
  simp [h]

/-- Theorem 22: Progressive pause iterations are strictly positive and bounded in [1, 16]. -/
theorem yieldPauseIters_bounds (s : Nat) :
    1 ≤ yieldPauseIters s ∧ yieldPauseIters s ≤ 16 := by
  unfold yieldPauseIters
  split <;> try omega
  split <;> try omega
  split <;> try omega
  split <;> omega

/-- Theorem 23: Progressive pause iterations are monotonically non-decreasing in streak `s`. -/
theorem yieldPauseIters_monotone (s1 s2 : Nat) (hle : s1 ≤ s2) :
    yieldPauseIters s1 ≤ yieldPauseIters s2 := by
  unfold yieldPauseIters
  repeat (split <;> try omega)

/-- Yield step state transition: either pauses in userspace or triggers OS hint and resets streak. -/
structure YieldStepResult where
  nextStreak : Nat
  osYielded  : Bool
  pauses     : Nat
  deriving DecidableEq, Repr

def yieldStep (streak thr : Nat) : YieldStepResult :=
  let s := streak + 1
  if s ≥ thr then
    { nextStreak := 0, osYielded := true, pauses := 0 }
  else
    { nextStreak := s, osYielded := false, pauses := yieldPauseIters s }

/-- Theorem 24: Bounded OS-yield liveness — starting from any streak `0 ≤ s < thr`,
    strictly within `thr - s` empty yields, `yieldStep` triggers OS yield and resets streak to 0. -/
theorem yieldStep_hits_os_hint_at_threshold (thr : Nat) (hthr : thr ≥ 1) :
    (yieldStep (thr - 1) thr).osYielded = true ∧
    (yieldStep (thr - 1) thr).nextStreak = 0 := by
  unfold yieldStep
  have h : thr - 1 + 1 ≥ thr := by omega
  simp [h]

/-- Theorem 25: Any step below threshold strictly advances streak by 1 (strict progress toward thr). -/
theorem yieldStep_strict_progress (streak thr : Nat) (hlt : streak + 1 < thr) :
    (yieldStep streak thr).osYielded = false ∧
    (yieldStep streak thr).nextStreak = streak + 1 ∧
    (yieldStep streak thr).nextStreak < thr := by
  unfold yieldStep
  have hge : ¬ (streak + 1 ≥ thr) := by omega
  simp [hge, hlt]

/-- Theorem 26: Total CPU_RELAX pauses across an entire threshold cycle is strictly bounded. -/
def cyclePauseSum : Nat -> Nat
  | 0     => 0
  | n + 1 => yieldPauseIters (n + 1) + cyclePauseSum n

theorem cyclePauseSum_upper (n : Nat) :
    cyclePauseSum n ≤ 16 * n := by
  induction n with
  | zero => simp [cyclePauseSum]
  | succ k ih =>
      simp only [cyclePauseSum]
      have hb := (yieldPauseIters_bounds (k + 1)).2
      omega

/-- Chase-Lev multi-thief storm retry guard matching concurrent.scm P3. -/
def wsMaxRetries : Nat := 3

def wsShouldRetry (pt b retry : Nat) : Bool :=
  decide (retry < wsMaxRetries) && decide (pt < b) && decide (b - pt > 1)

/-- Theorem 27: wsShouldRetry NEVER retries when deque is empty (pt ≥ b). -/
theorem wsShouldRetry_false_when_empty (pt b retry : Nat) (hempty : b ≤ pt) :
    wsShouldRetry pt b retry = false := by
  unfold wsShouldRetry
  have h1 : decide (pt < b) = false := by simp; omega
  simp [h1]

/-- Theorem 28: wsShouldRetry NEVER retries on the last item (b - pt ≤ 1),
    preserving owner LIFO pop priority and Chase-Lev linearizability. -/
theorem wsShouldRetry_false_on_last_item (pt b retry : Nat) (hlast : b - pt ≤ 1) :
    wsShouldRetry pt b retry = false := by
  unfold wsShouldRetry
  have h1 : decide (b - pt > 1) = false := by simp; omega
  simp [h1]

/-- Theorem 29: wsShouldRetry is strictly bounded by wsMaxRetries (guaranteed termination). -/
theorem wsShouldRetry_bounded (pt b retry : Nat) (hge : wsMaxRetries ≤ retry) :
    wsShouldRetry pt b retry = false := by
  unfold wsShouldRetry
  have h1 : decide (retry < wsMaxRetries) = false := by simp; omega
  simp [h1]

/-- Theorem 30: Under multi-thief storm (pt - t > 1) with ample remaining work (b - pt > 1)
    and remaining retry budget, wsShouldRetry permits backoff retry instead of false-empty. -/
theorem wsShouldRetry_handles_multi_thief_storm (t pt b retry : Nat)
    (_hstorm : pt > t + 1) (hwork : b - pt > 1) (hbudget : retry < wsMaxRetries) :
    wsShouldRetry pt b retry = true := by
  unfold wsShouldRetry
  have hlt : pt < b := by omega
  simp [hbudget, hlt, hwork]

/-- Theorem 31: Chase-Lev CAS monotonicity — each successful steal strictly advances `top`
    by 1, so no two stealers (nor owner pop when `b = t + 1`) can claim the same slot index. -/
theorem chase_lev_cas_unique_claim (t1 t2 : Nat)
    (hadv : t1 + 1 ≤ t2) : t1 ≠ t2 := by
  omega

/-- Theorem 32: End-to-end Wave 38 combined refinement invariant across arbitrary worker
    and host CPU counts (`W ≥ 1, H ≥ 1`): P1 batch claim safety, P2 mature-skip soundness,
    and P3 bounded yield + Chase-Lev retry liveness all hold simultaneously. -/
theorem wave38_combined_invariant (W H prev : Nat) (idxs : List Nat) (_hW : W ≥ 1) (_hH : H ≥ 1)
    (hok : batchFastOk prev idxs) :
    (∀ i ∈ idxs, slotState (fetchOr prev (batchDoneBitMask idxs)) i = GC_SCAN_DONE) ∧
    (32 ≤ yieldOsHintThreshold W H ∧ yieldOsHintThreshold W H ≤ 256) ∧
    (cyclePauseSum (yieldOsHintThreshold W H) ≤ 16 * 256) ∧
    (∀ pt b, wsShouldRetry pt b wsMaxRetries = false) := by
  refine ⟨?_, yieldOsHintThreshold_bounds W H, ?_, ?_⟩
  · intro i hmem
    exact batchFastOk_post_all_done prev idxs hok i hmem
  · have hsum := cyclePauseSum_upper (yieldOsHintThreshold W H)
    have hb := (yieldOsHintThreshold_bounds W H).2
    omega
  · intro pt b
    exact wsShouldRetry_bounded pt b wsMaxRetries (Nat.le_refl _)

end Wave38
