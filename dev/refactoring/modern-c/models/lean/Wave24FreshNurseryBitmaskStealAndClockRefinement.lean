/-
  Wave 24 Zero-Hardcode Formal Refinement Proofs (Unbounded N, hw : Nat)
  ======================================================================
  Proves core architectural invariants for arbitrary unbounded processor counts
  np : Nat and arbitrary heap/thread sizes with ZERO hardcoded thread or core limits:

    1. Protocol A: Fresh-Section Local Nursery Escape Reset + local_still_escaped_ Split
       (Marlow ISMM '11 / DLG POPL '93) — proves empty-section reset establishes exact
       escape isolation, write-barrier bypass caches stay disabled while unescaped,
       separated movable-only compaction never frees escaped young-still objects, and
       non-leaf young-still allocation preserves isolation.
    2. Protocol B: Wait-Free Zero-Hardcode Runqueue Non-Empty Bitmask + High-Core
       Overflow Counter — proves distinct processor bits never interfere under bitwise
       OR / AND-NOT, bit-level exactness, empty-gate soundness, rotated victim selection
       in-bounds & distinct for arbitrary np >= 2, and unbounded high-core counter parity.
    3. Protocol C: Unboxed 61-Bit Monotonic Nanoseconds Fixnum Mask Bound.
    4. Protocol D: Value-Aware lf-queue Enqueue Write-Barrier Card-Mark Soundness.
-/

namespace Wave24FreshNurseryBitmaskStealAndClock

/-! ## Protocol A: Fresh-Section Local Nursery Escape Reset & Still Separation -/

structure NurseryState where
  localYoungEscaped : Bool
  localStillEscaped : Bool
  wbLastCardLo      : Nat
  wbYoungSpan       : Nat
  hasExternalYoungRef : Bool
  hasExternalStillRef : Bool

/-- Core write-barrier invariant: while localYoungEscaped = false, both fast-bypass
    write-barrier caches MUST be cleared (0) and zero external refs point into the
    current movable nursery. -/
def NurseryEscapeInv (s : NurseryState) : Prop :=
  s.localYoungEscaped = false →
    s.wbLastCardLo = 0 ∧ s.wbYoungSpan = 0 ∧ s.hasExternalYoungRef = false

/-- Switching to a brand-new empty movable heap msection:
    - Marks localStillEscaped = true (previous msection may reference young_still_objs_)
    - Clears localYoungEscaped = false (brand-new msection has 0 objects, hence 0 external refs)
    - Clears wbLastCardLo = 0 and wbYoungSpan = 0 so no external write can bypass the slow WB. -/
def freshSectionReset (_s : NurseryState) : NurseryState :=
  { localYoungEscaped := false
    localStillEscaped := true
    wbLastCardLo := 0
    wbYoungSpan := 0
    hasExternalYoungRef := false
    hasExternalStillRef := true }

/-- Theorem A1: Switching to a fresh empty msection unconditionally establishes
    the escape-isolation and zero-bypass-cache invariant. -/
theorem fresh_section_reset_restores_escape_invariant (s : NurseryState) :
    NurseryEscapeInv (freshSectionReset s) := by
  intro _
  exact ⟨rfl, rfl, rfl⟩

/-- Fast write-barrier bypass predicate: skips slow path iff slot is inside local
    nursery OR hits wbLastCardLo (non-zero) OR hits wbYoungSpan (non-zero). -/
def wbFastPathBypassesSlow (slotInLocalNursery : Bool) (wbLastCardLo wbYoungSpan : Nat) : Bool :=
  slotInLocalNursery || (wbLastCardLo != 0) || (wbYoungSpan != 0)

/-- Theorem A2: Whenever localYoungEscaped = false under NurseryEscapeInv, any write
    to a slot outside the current movable nursery MUST NOT bypass the slow write barrier. -/
theorem wb_cannot_bypass_while_unescaped
    (s : NurseryState) (hInv : NurseryEscapeInv s) (hClean : s.localYoungEscaped = false) :
    wbFastPathBypassesSlow false s.wbLastCardLo s.wbYoungSpan = false := by
  obtain ⟨hCard, hSpan, _⟩ := hInv hClean
  simp [wbFastPathBypassesSlow, hCard, hSpan]

/-- Slow write barrier action when a local nursery pointer is written outside the nursery. -/
def wbSlowEscape (s : NurseryState) (newCard newSpan : Nat) : NurseryState :=
  { s with
    localYoungEscaped := true
    localStillEscaped := true
    wbLastCardLo := newCard
    wbYoungSpan := newSpan
    hasExternalYoungRef := true }

/-- Theorem A3: Escaping through the slow write barrier preserves NurseryEscapeInv
    (because localYoungEscaped becomes true before caches are populated). -/
theorem wb_slow_escape_preserves_inv (s : NurseryState) (newCard newSpan : Nat) :
    NurseryEscapeInv (wbSlowEscape s newCard newSpan) := by
  intro hFalse
  simp [wbSlowEscape] at hFalse

/-- Local movable compaction admission & still-sweep mode. -/
def movableCompactionAdmitted (s : NurseryState) : Bool := !s.localYoungEscaped
def movableCompactionSweepsStill (s : NurseryState) : Bool :=
  (!s.localYoungEscaped) && (!s.localStillEscaped)
def localYoungStillGcAdmitted (s : NurseryState) : Bool :=
  (!s.localYoungEscaped) && (!s.localStillEscaped)

/-- Theorem A4: When localStillEscaped = true (e.g. after fresh-section reset),
    local movable compaction stays admitted while sweeping young_still_objs_ is disabled,
    preventing any use-after-free of still objects referenced from older msections. -/
theorem local_movable_compaction_sound_when_still_escaped (s : NurseryState) :
    movableCompactionAdmitted (freshSectionReset s) = true ∧
    movableCompactionSweepsStill (freshSectionReset s) = false := by
  simp [freshSectionReset, movableCompactionAdmitted, movableCompactionSweepsStill]

/-- Theorem A5: Standalone try_local_young_still_gc requires BOTH localYoungEscaped = false
    AND localStillEscaped = false. -/
theorem local_young_still_gc_requires_both_clean (s : NurseryState) :
    localYoungStillGcAdmitted s = true ↔
      (s.localYoungEscaped = false ∧ s.localStillEscaped = false) := by
  cases s with
  | mk y st c sp ey es =>
    cases y <;> cases st <;> simp [localYoungStillGcAdmitted]

/-- Non-leaf young-still allocation guard when localStillEscaped = true. -/
def allocNonLeafYoungStill (s : NurseryState) : NurseryState :=
  if s.localStillEscaped then
    { s with localYoungEscaped := true, hasExternalYoungRef := true }
  else
    s

/-- Theorem A6: Allocating a non-leaf young-still object preserves NurseryEscapeInv
    in both escaped and unescaped still regimes. -/
theorem nonleaf_young_still_alloc_preserves_isolation
    (s : NurseryState) (hInv : NurseryEscapeInv s) :
    NurseryEscapeInv (allocNonLeafYoungStill s) := by
  unfold allocNonLeafYoungStill
  split
  · intro hFalse
    simp at hFalse
  · exact hInv

/-! ## Protocol B: Wait-Free Zero-Hardcode Runqueue Non-Empty Bitmask & High-Core Counter -/

/-- Exact bit-vector test on unbounded Nat (models 64-bit word for id < 64). -/
def bitIsSet (mask id : Nat) : Bool :=
  Nat.testBit mask id

def setBit (mask id : Nat) : Nat :=
  mask ||| (1 <<< id)

def clearBit (mask id : Nat) : Nat :=
  mask &&& (mask ^^^ (1 <<< id))

private theorem testBit_one_shift_other (id j : Nat) (hNe : j ≠ id) :
    Nat.testBit (1 <<< id) j = false := by
  rw [Nat.testBit_shiftLeft]
  by_cases hGe : id ≤ j
  · have hPos : j - id ≠ 0 := by omega
    have hT : Nat.testBit 1 (j - id) = false := by
      cases h : j - id with
      | zero => omega
      | succ k =>
        rw [Nat.testBit]
        have hDiv : 1 / 2 ^ (k + 1) = 0 := by
          apply Nat.div_eq_of_lt
          have : 1 < 2 ^ (k + 1) := by
            have := Nat.one_le_pow k 2 (by omega)
            rw [Nat.pow_succ]
            omega
          exact this
        simp [Nat.shiftRight_eq_div_pow, hDiv]
    simp [hGe, hT]
  · simp [hGe]

/-- Theorem B1: Setting processor `id`'s bit sets bit `id` to true. -/
theorem runq_mask_set_makes_bit_one (mask id : Nat) :
    bitIsSet (setBit mask id) id = true := by
  unfold bitIsSet setBit
  simp [Nat.testBit_or, Nat.testBit_shiftLeft]

/-- Theorem B2: Setting processor `id`'s bit preserves every distinct processor `j != id`. -/
theorem runq_mask_set_preserves_other_bits (mask id j : Nat) (hNe : j ≠ id) :
    bitIsSet (setBit mask id) j = bitIsSet mask j := by
  unfold bitIsSet setBit
  simp [Nat.testBit_or, testBit_one_shift_other id j hNe]

/-- Theorem B3: Clearing processor `id`'s bit clears bit `id` to false. -/
theorem runq_mask_clear_makes_bit_zero (mask id : Nat) :
    bitIsSet (clearBit mask id) id = false := by
  unfold bitIsSet clearBit
  simp [Nat.testBit_and, Nat.testBit_xor, Nat.testBit_shiftLeft]

/-- Theorem B4: Clearing processor `id`'s bit preserves every distinct processor `j != id`. -/
theorem runq_mask_clear_preserves_other_bits (mask id j : Nat) (hNe : j ≠ id) :
    bitIsSet (clearBit mask id) j = bitIsSet mask j := by
  unfold bitIsSet clearBit
  have hBit := testBit_one_shift_other id j hNe
  cases hM : Nat.testBit mask j <;> simp [Nat.testBit_and, Nat.testBit_xor, hBit, hM]

/-- Unbounded rotated victim selection for arbitrary `np >= 2`:
    given selfId < np and offset d < np - 1, returns (selfId + 1 + d) % np. -/
def rotatedPeer (np selfId d : Nat) : Nat :=
  (selfId + 1 + d) % np

/-- Theorem B5: Rotated peer victim selection is ALWAYS strictly in-bounds and
    strictly distinct from selfId for arbitrary unbounded np >= 2. -/
theorem runq_rotated_pick_distinct_and_in_bounds
    (np selfId d : Nat) (hNp : 2 ≤ np) (hSelf : selfId < np) (hD : d < np - 1) :
    rotatedPeer np selfId d < np ∧ rotatedPeer np selfId d ≠ selfId := by
  unfold rotatedPeer
  constructor
  · exact Nat.mod_lt _ (by omega)
  · intro hEq
    by_cases hLt : selfId + 1 + d < np
    · rw [Nat.mod_eq_of_lt hLt] at hEq
      omega
    · have hLt2 : selfId + 1 + d < 2 * np := by omega
      have hMod : (selfId + 1 + d) % np = selfId + 1 + d - np := by
        rw [Nat.mod_eq_sub_mod (by omega)]
        exact Nat.mod_eq_of_lt (by omega)
      rw [hMod] at hEq
      omega

/-- High-core overflow state for processors with id >= 64 (zero hardcoded core limit). -/
def countHi (nonempty : Nat → Bool) : List Nat → Nat
  | [] => 0
  | id :: rest =>
    (if 64 ≤ id ∧ nonempty id = true then 1 else 0) + countHi nonempty rest

/-- Theorem B6: If countHi is zero over a processor list, no processor with id >= 64
    in that list is non-empty (exact zero-hardcode gate for np > 64). -/
theorem runq_hi_counter_unbounded_exact
    (nonempty : Nat → Bool) (ids : List Nat)
    (hZero : countHi nonempty ids = 0) :
    ∀ id ∈ ids, 64 ≤ id → nonempty id = false := by
  induction ids with
  | nil =>
    intro id hMem
    cases hMem
  | cons x xs ih =>
    simp [countHi] at hZero
    obtain ⟨hHead, hTail⟩ := hZero
    intro id hMem hGe
    rcases List.mem_cons.mp hMem with rfl | hInTail
    · cases hVal : nonempty id
      · rfl
      · simp [hGe, hVal] at hHead
    · exact ih hTail id hInTail hGe

/-! ## Protocol C: Unboxed 61-Bit Monotonic Nanoseconds Fixnum Mask Bound -/

def nsMask61 : Nat := 0x1fffffffffffffff

/-- Theorem C1: Masking any 64-bit monotonic nanosecond counter with 0x1fffffffffffffff
    strictly fits in a non-negative 61-bit Gambit fixnum (< 2^61, zero allocation). -/
theorem ns_mask_fits_61bit_fixnum (rawNs : Nat) :
    (rawNs &&& nsMask61) < 2 ^ 61 := by
  have hMod : (rawNs &&& nsMask61) = rawNs % (2 ^ 61) := by
    have hEq : nsMask61 = 2 ^ 61 - 1 := by decide
    rw [hEq, Nat.and_two_pow_sub_one_eq_mod]
  rw [hMod]
  exact Nat.mod_lt rawNs (by decide)

/-! ## Protocol D: Value-Aware lf-queue Enqueue Write-Barrier Soundness -/

inductive ObjGen where
  | immediate
  | permanent
  | mature
  | young
deriving DecidableEq

/-- Value-aware write barrier marks mature card iff target is mature and value is young. -/
def valWbMarksCard (targetGen valGen : ObjGen) : Bool :=
  (targetGen == ObjGen.mature) && (valGen == ObjGen.young)

/-- Theorem D1: Value-aware lf-queue enqueue write barrier ALWAYS marks the card
    on every mature -> young edge, and safely elides card marking for immediate,
    permanent, and mature values. -/
theorem lfq_val_wb_sound (targetGen valGen : ObjGen) :
    (targetGen = ObjGen.mature ∧ valGen = ObjGen.young → valWbMarksCard targetGen valGen = true) ∧
    (valGen ≠ ObjGen.young → valWbMarksCard targetGen valGen = false) := by
  constructor
  · rintro ⟨rfl, rfl⟩
    rfl
  · intro hNe
    cases targetGen <;> cases valGen <;> simp [valWbMarksCard] at hNe ⊢

end Wave24FreshNurseryBitmaskStealAndClock
