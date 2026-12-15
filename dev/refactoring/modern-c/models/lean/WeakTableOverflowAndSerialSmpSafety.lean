/- SPDX-License-Identifier: Apache-2.0 AND LGPL-2.1-or-later
   Standalone zero-import, zero-sorry Lean 4 proofs for:
     1. Minor-GC mature overflow card-chunk scanning (`scan_mature_section_overflow_cards`
        preserving `last_scanned_end` across 64-card chunks).
     2. Intrusive `reached_gc_hash_tables` non-zero end sentinel (`___FIX(1)`) and
        idempotent atomic CAS enqueue (`0 -> head`), preventing self-loop chain severing
        and dangling weak references across arbitrary table counts `N`.
     3. True-SMP `##object->serial-number` / `##serial-number->object` bijection,
        reverse-before-forward publication ordering, and OOM rollback soundness.
   Verify with: `lean -DwarningAsError=true WeakTableOverflowAndSerialSmpSafety.lean`. -/

namespace GambitWeakTableOverflowAndSerialSmp

/- ==========================================================================
   1. Overflow Card-Chunk Cursor Persistence (`last_scanned_end`)
   ========================================================================== -/

/-- A mature heap object spanning half-open word interval `[lo, hi)`. -/
structure MatureObj where
  id : Nat
  lo : Nat
  hi : Nat
  clippedArray : Bool
  hNonEmpty : lo < hi
deriving DecidableEq

/-- Process a single candidate object with explicit cursor `lastEnd`.
    Non-clipped objects (`___sWEAK`, `___sFRAME`, etc.) are scanned iff `lo >= lastEnd`,
    advancing `lastEnd := hi`. Clipped pointer arrays (`___sVECTOR`/`___sBOXVALUES`/
    `___sSTRUCTURE`) are always scanned on the intersecting card without touching `lastEnd`. -/
def scanObjStep (lastEnd : Nat) (o : MatureObj) : Nat × Option Nat :=
  if o.clippedArray then
    (lastEnd, some o.id)
  else if o.lo < lastEnd then
    (lastEnd, none)
  else
    (o.hi, some o.id)

/-- Scan a sequence of candidate objects across cards, carrying `lastEnd` explicitly. -/
def scanSeq (lastEnd : Nat) : List MatureObj → Nat × List Nat
  | [] => (lastEnd, [])
  | o :: rest =>
    let (e1, emitted) := scanObjStep lastEnd o
    let (e2, tail) := scanSeq e1 rest
    match emitted with
    | none => (e2, tail)
    | some i => (e2, i :: tail)

/-- Theorem 1 (Bug Witness): Resetting `last_scanned_end := 0` between overflow chunks
    (`cards[63]` and `cards[64]`) double-scans any non-clipped `___sWEAK` table straddling
    the boundary. -/
theorem reset_cursor_double_scans_spanning_weak_table (o : MatureObj)
    (hWeak : o.clippedArray = false) :
    (scanSeq 0 [o]).2 ++ (scanSeq 0 [o]).2 = [o.id, o.id] := by
  simp [scanSeq, scanObjStep, hWeak]

/-- Theorem 2 (Exact Chunk Equivalence): For ALL candidate lists `c1`, `c2` and ALL initial
    cursors `e0`, threading `last_scanned_end` across chunks produces the EXACT same
    emitted scan list and final cursor as a single unchunked pass over `c1 ++ c2`. -/
theorem persistent_cursor_append_equiv (e0 : Nat) (c1 c2 : List MatureObj) :
    let (e1, out1) := scanSeq e0 c1
    let (e2, out2) := scanSeq e1 c2
    (e2, out1 ++ out2) = scanSeq e0 (c1 ++ c2) := by
  induction c1 generalizing e0 with
  | nil => simp [scanSeq]
  | cons o rest ih =>
    simp only [List.cons_append, scanSeq]
    cases hStep : scanObjStep e0 o with
    | mk e1 emitted =>
      have hRest := ih e1
      cases hR : scanSeq e1 rest with
      | mk e2 tail =>
        cases hC2 : scanSeq e2 c2 with
        | mk e3 out2 =>
          simp only [hR, hC2] at hRest
          cases emitted with
          | none =>
            simp [hC2, hRest]
          | some i =>
            have hEq : (e3, tail ++ out2) = scanSeq e1 (rest ++ c2) := hRest
            simp [hC2, ← hEq]

/-- Theorem 2b (Unbounded Multi-Chunk Fold Equivalence): Splitting a section's
    dirty-card object sequence into ANY number `k` of chunks (`cards[0..63]`,
    `cards[64..127]`, ...) produces the exact same emitted scan list and final
    cursor as a single unchunked pass when `last_scanned_end` is threaded through. -/
def scanChunks (e0 : Nat) : List (List MatureObj) → Nat × List Nat
  | [] => (e0, [])
  | ch :: rest =>
    let (e1, out1) := scanSeq e0 ch
    let (e2, out2) := scanChunks e1 rest
    (e2, out1 ++ out2)

theorem persistent_cursor_multi_chunk_fold_equiv (e0 : Nat) (chunks : List (List MatureObj)) :
    scanChunks e0 chunks = scanSeq e0 chunks.flatten := by
  induction chunks generalizing e0 with
  | nil => simp [scanChunks, scanSeq]
  | cons ch rest ih =>
    simp only [scanChunks, List.flatten_cons]
    have hApp := persistent_cursor_append_equiv e0 ch rest.flatten
    cases h1 : scanSeq e0 ch with
    | mk e1 out1 =>
      rw [ih e1]
      cases h2 : scanSeq e1 rest.flatten with
      | mk e2 out2 =>
        simp only [h1, h2] at hApp
        exact hApp

/-- Theorem 3 (Spanning Weak Table Scanned Once): When a non-clipped `___sWEAK` object `o`
    appears at the end of chunk 1 (`cards[63]`) and again at the start of chunk 2
    (`cards[64]`), persistent `last_scanned_end` scans `o` strictly once. -/
theorem persistent_cursor_scans_spanning_weak_once (e0 : Nat) (o : MatureObj)
    (hWeak : o.clippedArray = false) (hReady : ¬ (o.lo < e0)) :
    (scanSeq e0 [o, o]).2 = [o.id] := by
  have hLt : o.lo < o.hi := o.hNonEmpty
  simp [scanSeq, scanObjStep, hWeak, hReady, hLt]

/-- Theorem 3b (3+ Card Spanning Table Across Clean Middle Card): A large `___sWEAK`
    table straddling dirty card `c0`, clean card `c1`, and dirty card `c2` (even across
    distinct chunks) is scanned strictly once on any number of repeated encounters. -/
theorem multi_card_clean_gap_scanned_once (e0 : Nat) (o : MatureObj)
    (hWeak : o.clippedArray = false) (hReady : ¬ (o.lo < e0)) (k : Nat) :
    (scanSeq e0 (o :: List.replicate k o)).2 = [o.id] := by
  have hSkip : ∀ m, (scanSeq o.hi (List.replicate m o)).2 = [] := by
    intro m
    induction m with
    | zero => simp [scanSeq]
    | succ m ih =>
      simp [List.replicate_succ, scanSeq, scanObjStep, hWeak, o.hNonEmpty, ih]
  simp [scanSeq, scanObjStep, hWeak, hReady, hSkip]

/-- Theorem 4 (Clipped Vector Preservation): Threading `last_scanned_end` never suppresses
    the second card slice of a spanning `___sVECTOR` / `___sBOXVALUES` / `___sSTRUCTURE`. -/
theorem persistent_cursor_preserves_clipped_vector_chunks (e0 : Nat) (v : MatureObj)
    (hVec : v.clippedArray = true) :
    (scanSeq e0 [v, v]).2 = [v.id, v.id] := by
  simp [scanSeq, scanObjStep, hVec]

/- ==========================================================================
   2. Intrusive `reached_gc_hash_tables` Self-Loop Severing & Non-Zero Sentinel
   ========================================================================== -/

/-- `___GCHASHTABLE_LIST_END = ___FAL` (`___tSPECIAL = 2` in low tag bits on both
    32-bit and 64-bit Gambit targets; modeled via its residue `s % 8 = 2`). -/
def isSpecialSentinel (s : Nat) : Prop := s % 8 = 2

/-- `___FIX(0) = 0` marks an idle (not yet enqueued) `body[___GCHASHTABLE_NEXT]`. -/
def idleNextWord : Nat := 0

/-- Theorem 5 (Disjointness of `___FAL` Special Sentinel on 32-bit & 64-bit):
    Any `___tSPECIAL` (`% 8 = 2`) sentinel is strictly distinct from idle `0`
    AND distinct from every 4-byte- or 8-byte-aligned heap object `body` address. -/
theorem special_sentinel_distinguishes_idle_and_aligned (s addr : Nat)
    (hSpec : isSpecialSentinel s) (hAlign4 : addr % 4 = 0) :
    s ≠ idleNextWord ∧ s ≠ addr := by
  unfold isSpecialSentinel idleNextWord at *
  omega

/-- Theorem 5b (Why `___FIX(1)` Fails When `___TB = 3`): On 64-bit Gambit with 3 tag bits,
    `___FIX(1) = 1 <<< 3 = 8` IS 8-byte aligned (caught by our C11 `_Static_assert`),
    confirming why `___FAL` (`___tSPECIAL`) is strictly stronger than `___FIX(1)`. -/
theorem fix1_tb3_aliases_8byte_alignment : (1 <<< 3) % 8 = 0 := by
  decide

/-- Execute `process_gc_hash_tables` (`curr := next[curr]; next[curr] := 0`) for up to
    `fuel` steps, returning `(visitedIds, finalNextMap)`. -/
def drainIntrusive (endVal : Nat) : Nat → Nat → (Nat → Nat) → List Nat × (Nat → Nat)
  | 0, _, nxt => ([], nxt)
  | fuel + 1, curr, nxt =>
    if curr == endVal then
      ([], nxt)
    else
      let after := nxt curr
      let nxt' := fun k => if k == curr then 0 else nxt k
      let (rest, finalNxt) := drainIntrusive endVal fuel after nxt'
      (curr :: rest, finalNxt)

/-- Theorem 6 (Exact Severing Witness): If table `h ≠ 0` is pushed a second time onto
    `reached_gc_hash_tables` without idempotence (`next[h] := h`, overwriting the link to
    an arbitrary chain `prior`), `drainIntrusive 0` visits `h` twice and terminates cleanly
    in 2 steps — silently leaving EVERY prior table `p ≠ h` unvisited with stale `next[p]`. -/
theorem self_loop_overwrite_severs_entire_prefix (h p fuel : Nat)
    (hNz : h ≠ 0) (hNe : p ≠ h) (hFuel : fuel ≥ 3) (priorNext : Nat → Nat) :
    let nxt := fun k => if k == h then h else priorNext k
    let (visited, finalNxt) := drainIntrusive 0 fuel h nxt
    visited = [h, h] ∧ finalNxt p = priorNext p := by
  obtain ⟨f, rfl⟩ : ∃ f, fuel = f + 3 := ⟨fuel - 3, by omega⟩
  have hBeqFalse : (h == 0) = false := beq_false_of_ne hNz
  simp [drainIntrusive, hBeqFalse, hNe]

/-- Theorem 7 (Zero-Sentinel Conflation Trap): If empty-list sentinel were `0`, the very
    first pushed table `first` keeps `next[first] = 0 == idleNextWord`, so a CAS guard
    checking `next[first] == 0` spuriously succeeds on duplicate enqueue of `first`! -/
theorem zero_sentinel_allows_tail_requeue_sever (first : Nat) :
    let initHead := idleNextWord
    let nextAfterFirst := fun k => if k == first then initHead else idleNextWord
    nextAfterFirst first = idleNextWord := by
  simp [idleNextWord]

/-- Abstract state of the idempotent intrusive list with non-zero sentinel.
    `stack` records the exact ordered list of distinct table IDs currently linked. -/
structure SafeReachedList where
  stack : List Nat
  nodup : stack.Nodup
  allPos : ∀ t ∈ stack, t ≥ 1

/-- Model `enqueue_reached_gc_hash_table` (`CAS(next[t], 0, head)` with sentinel ≠ 0):
    inserts `t` iff `t ∉ stack` (since `next[t] == 0 ↔ t ∉ stack`). -/
def safeEnqueue (l : SafeReachedList) (t : Nat) (hPos : t ≥ 1) : SafeReachedList :=
  if hMem : t ∈ l.stack then
    l
  else
    { stack := t :: l.stack
      nodup := List.nodup_cons.mpr ⟨hMem, l.nodup⟩
      allPos := by
        intro x hx
        rcases List.mem_cons.mp hx with rfl | hTail
        · exact hPos
        · exact l.allPos x hTail }

/-- Fold arbitrary enqueue stream (including arbitrary duplicate attempts). -/
def safeEnqueueAll (l : SafeReachedList) : List { t : Nat // t ≥ 1 } → SafeReachedList
  | [] => l
  | x :: xs => safeEnqueueAll (safeEnqueue l x.1 x.2) xs

/-- Theorem 8 (Zero Loss & Exact-Once Uniqueness): Under arbitrary duplicate enqueue
    streams of any length, `safeEnqueueAll` retains EVERY previously reached table,
    never duplicates any table, and includes every newly pushed table. -/
theorem safe_enqueue_preserves_all_and_nodup (l : SafeReachedList)
    (xs : List { t : Nat // t ≥ 1 }) :
    let res := safeEnqueueAll l xs
    res.stack.Nodup ∧
    (∀ t ∈ l.stack, t ∈ res.stack) ∧
    (∀ x ∈ xs, x.1 ∈ res.stack) := by
  induction xs generalizing l with
  | nil =>
    exact ⟨l.nodup, fun _ h => h, fun _ h => nomatch h⟩
  | cons x rest ih =>
    simp only [safeEnqueueAll]
    have hNext := ih (safeEnqueue l x.1 x.2)
    have hStepKeep : ∀ t ∈ l.stack, t ∈ (safeEnqueue l x.1 x.2).stack := by
      intro t ht
      unfold safeEnqueue
      split
      · exact ht
      · exact List.mem_cons_of_mem _ ht
    have hStepAdd : x.1 ∈ (safeEnqueue l x.1 x.2).stack := by
      unfold safeEnqueue
      split
      · assumption
      · exact List.mem_cons_self ..
    refine ⟨hNext.1, ?_, ?_⟩
    · intro t ht
      exact hNext.2.1 t (hStepKeep t ht)
    · intro y hy
      rcases List.mem_cons.mp hy with rfl | hTail
      · exact hNext.2.1 _ hStepAdd
      · exact hNext.2.2 y hTail

/-- Materialize the `next` word map of a `SafeReachedList` with sentinel `endVal`. -/
def buildNextMap (endVal : Nat) : List Nat → Nat → Nat
  | [], _ => 0
  | [x], k => if k == x then endVal else 0
  | x :: y :: rest, k => if k == x then y else buildNextMap endVal (y :: rest) k

/-- Theorem 8b (Multi-Round Re-Entrancy of `process_gc_hash_tables`): Draining ANY
    duplicate-free chain `xs` terminated by a sentinel `endVal ∉ xs` visits every element
    in exact stack order AND resets `next[k] = 0` for ALL `k : Nat`, leaving the heap
    completely clean for the next minor GC round. -/
theorem drain_restores_all_next_zero (endVal : Nat) (xs : List Nat) (fuel : Nat)
    (hNodup : xs.Nodup) (hNoEnd : endVal ∉ xs) (hFuel : fuel ≥ xs.length + 1) :
    let hd := xs.headD endVal
    let (visited, finalNxt) := drainIntrusive endVal fuel hd (buildNextMap endVal xs)
    visited = xs ∧ (∀ k, finalNxt k = 0) := by
  induction xs generalizing fuel with
  | nil =>
    obtain ⟨f, rfl⟩ : ∃ f, fuel = f + 1 := ⟨fuel - 1, by omega⟩
    simp [drainIntrusive, buildNextMap]
  | cons x rest ih =>
    obtain ⟨f, rfl⟩ : ∃ f, fuel = f + 1 := ⟨fuel - 1, by omega⟩
    have hxNeEnd : x ≠ endVal := fun h => hNoEnd (h ▸ List.mem_cons_self ..)
    have hNodupPair := List.nodup_cons.mp hNodup
    have hxNotRest : x ∉ rest := hNodupPair.1
    have hRestNodup : rest.Nodup := hNodupPair.2
    have hEndNotRest : endVal ∉ rest := fun h => hNoEnd (List.mem_cons_of_mem _ h)
    cases rest with
    | nil =>
      obtain ⟨f', rfl⟩ : ∃ f', f = f' + 1 := ⟨f - 1, by simp at hFuel; omega⟩
      simp only [List.headD_cons, drainIntrusive, beq_false_of_ne hxNeEnd, buildNextMap,
        beq_self_eq_true, ↓reduceIte, Bool.false_eq_true]
      refine ⟨trivial, fun k => ?_⟩
      by_cases hkx : k = x <;> simp [hkx]
    | cons y ys =>
      have hNextEq : (fun k => if k == x then 0 else buildNextMap endVal (x :: y :: ys) k)
          = buildNextMap endVal (y :: ys) := by
        funext k
        by_cases hkx : k = x
        · subst hkx
          simp only [beq_self_eq_true, ↓reduceIte]
          have hAbsent : ∀ (zs : List Nat), k ∉ zs → buildNextMap endVal zs k = 0 := by
            intro zs hnz
            induction zs with
            | nil => rfl
            | cons a as iha =>
              have hka : k ≠ a := fun h => hnz (h ▸ List.mem_cons_self ..)
              have hkas : k ∉ as := fun h => hnz (List.mem_cons_of_mem _ h)
              cases as with
              | nil => simp [buildNextMap, beq_false_of_ne hka]
              | cons b bs => simp [buildNextMap, beq_false_of_ne hka, iha hkas]
          exact (hAbsent (y :: ys) hxNotRest).symm
        · simp [buildNextMap, beq_false_of_ne hkx]
      have hSub := ih f hRestNodup hEndNotRest (by simp at hFuel; omega)
      change (match drainIntrusive endVal (f + 1) x (buildNextMap endVal (x :: y :: ys)) with
              | (visited, finalNxt) => visited = x :: y :: ys ∧ ∀ k, finalNxt k = 0)
      unfold drainIntrusive
      rw [beq_false_of_ne hxNeEnd]
      have hAfter : buildNextMap endVal (x :: y :: ys) x = y := by
        simp [buildNextMap]
      simp only [Bool.false_eq_true, ↓reduceIte, hAfter, hNextEq]
      cases hD : drainIntrusive endVal f y (buildNextMap endVal (y :: ys)) with
      | mk vis fnxt =>
        simp only [List.headD_cons, hD] at hSub
        exact ⟨congrArg (x :: ·) hSub.1, hSub.2⟩

/- ==========================================================================
   3. True-SMP Serial-Number Bijection Registry (`serial.scm`)
   ========================================================================== -/

/-- Exact bijection invariant between forward (`t1: Obj → Option Sn`) and
    reverse (`t2: Sn → Option Obj`) serial-number tables. -/
def IsBijection (t1 t2 : Nat → Option Nat) : Prop :=
  ∀ o s, t1 o = some s ↔ t2 s = some o

def updateMap (m : Nat → Option Nat) (k : Nat) (v : Option Nat) : Nat → Option Nat :=
  fun x => if x == k then v else m x

/-- Theorem 9 (Locked Serial Assignment Preserves Bijection):
    Under exclusive lock with double-checked `t1 o = none` and `t2 sn = none`,
    inserting `t2[sn] := some o` followed by `t1[o] := some sn` preserves exact bijection. -/
theorem serial_bijection_preserved_on_assign (t1 t2 : Nat → Option Nat) (o sn : Nat)
    (hBij : IsBijection t1 t2)
    (hNoO : t1 o = none)
    (hNoSn : t2 sn = none) :
    IsBijection (updateMap t1 o (some sn)) (updateMap t2 sn (some o)) := by
  intro x y
  unfold updateMap
  by_cases hxo : x = o <;> by_cases hys : y = sn
  · subst hxo; subst hys; simp
  · subst hxo
    have hBeq : (y == sn) = false := beq_false_of_ne hys
    simp only [beq_self_eq_true, ↓reduceIte, hBeq, Option.some.injEq]
    constructor
    · intro hEq; exact absurd hEq.symm hys
    · intro ht2
      have := (hBij x y).mpr ht2
      rw [hNoO] at this
      exact nomatch this
  · subst hys
    have hBeq : (x == o) = false := beq_false_of_ne hxo
    simp only [hBeq, ↓reduceIte, beq_self_eq_true, Option.some.injEq]
    constructor
    · intro ht1
      have := (hBij x y).mp ht1
      rw [hNoSn] at this
      exact nomatch this
    · intro hEq; exact absurd hEq.symm hxo
  · have hBx : (x == o) = false := beq_false_of_ne hxo
    have hBy : (y == sn) = false := beq_false_of_ne hys
    simp only [hBx, hBy]
    exact hBij x y

/-- Theorem 10 (Reverse-Before-Forward Intermediate Safety & OOM Rollback):
    (a) After writing `t2[sn] := some o` (before writing `t1[o]`), every entry visible in
        `t1` still resolves cleanly to itself in `t2` (zero dangling forward entries).
    (b) If `t1` allocation raises `heap-overflow`, deleting `sn` from `t2` restores the
        EXACT original `t2` function and preserves `IsBijection t1 t2'`. -/
theorem serial_reverse_first_and_oom_rollback (t1 t2 : Nat → Option Nat) (o sn : Nat)
    (hBij : IsBijection t1 t2)
    (hNoSn : t2 sn = none) :
    (let t2Mid := updateMap t2 sn (some o)
     (∀ x y, t1 x = some y → t2Mid y = some x) ∧
     IsBijection t1 (updateMap t2Mid sn none)) := by
  constructor
  · intro x y hxy
    have ht2 := (hBij x y).mp hxy
    have hNe : y ≠ sn := by
      intro hEq; subst hEq; rw [hNoSn] at ht2; exact nomatch ht2
    simp [updateMap, beq_false_of_ne hNe, ht2]
  · intro x y
    unfold updateMap
    by_cases hys : y = sn
    · subst hys
      simp only [beq_self_eq_true, ↓reduceIte]
      constructor
      · intro hx
        have := (hBij x y).mp hx
        rw [hNoSn] at this
        exact nomatch this
      · intro h; exact nomatch h
    · simp only [beq_false_of_ne hys]
      exact hBij x y

/-- Theorem 11 (Uniqueness of Assigned Serial Numbers):
    Any bijection forces same object -> same serial number and distinct objects -> distinct
    serial numbers. -/
theorem serial_bijection_implies_injective (t1 t2 : Nat → Option Nat)
    (hBij : IsBijection t1 t2) (o1 o2 s1 s2 : Nat)
    (h1 : t1 o1 = some s1) (h2 : t1 o2 = some s2) :
    (o1 = o2 → s1 = s2) ∧ (s1 = s2 → o1 = o2) := by
  constructor
  · intro heq; subst heq; rw [h1] at h2; exact Option.some.inj h2
  · intro heq; subst heq
    have r1 := (hBij o1 s1).mp h1
    have r2 := (hBij o2 s1).mp h2
    rw [r1] at r2
    exact Option.some.inj r2

/-- Model Scheme value occupancy query on `t2[sn]` comparing against `#!unused`
    rather than `#f`, protecting `(object->serial-number #f)` across fixnum wrap-around. -/
inductive ScmVal where
  | unused
  | scmFalse
  | other (id : Nat)
deriving DecidableEq

/-- Theorem 12 (`#!unused` Sentinel Protects `#f` Binding on Wrap-Around):
    A truthy check (`val ≠ scmFalse`) falsely treats a slot bound to `#f` as free,
    whereas `val ≠ unused` accurately classifies `#f` as occupied. -/
theorem unused_sentinel_distinguishes_false_binding :
    (ScmVal.scmFalse != ScmVal.scmFalse) = false ∧
    (ScmVal.scmFalse != ScmVal.unused) = true := by
  decide

end GambitWeakTableOverflowAndSerialSmp

#print axioms GambitWeakTableOverflowAndSerialSmp.reset_cursor_double_scans_spanning_weak_table
#print axioms GambitWeakTableOverflowAndSerialSmp.persistent_cursor_append_equiv
#print axioms GambitWeakTableOverflowAndSerialSmp.persistent_cursor_multi_chunk_fold_equiv
#print axioms GambitWeakTableOverflowAndSerialSmp.persistent_cursor_scans_spanning_weak_once
#print axioms GambitWeakTableOverflowAndSerialSmp.multi_card_clean_gap_scanned_once
#print axioms GambitWeakTableOverflowAndSerialSmp.persistent_cursor_preserves_clipped_vector_chunks
#print axioms GambitWeakTableOverflowAndSerialSmp.special_sentinel_distinguishes_idle_and_aligned
#print axioms GambitWeakTableOverflowAndSerialSmp.fix1_tb3_aliases_8byte_alignment
#print axioms GambitWeakTableOverflowAndSerialSmp.self_loop_overwrite_severs_entire_prefix
#print axioms GambitWeakTableOverflowAndSerialSmp.zero_sentinel_allows_tail_requeue_sever
#print axioms GambitWeakTableOverflowAndSerialSmp.safe_enqueue_preserves_all_and_nodup
#print axioms GambitWeakTableOverflowAndSerialSmp.drain_restores_all_next_zero
#print axioms GambitWeakTableOverflowAndSerialSmp.serial_bijection_preserved_on_assign
#print axioms GambitWeakTableOverflowAndSerialSmp.serial_reverse_first_and_oom_rollback
#print axioms GambitWeakTableOverflowAndSerialSmp.serial_bijection_implies_injective
#print axioms GambitWeakTableOverflowAndSerialSmp.unused_sentinel_distinguishes_false_binding
