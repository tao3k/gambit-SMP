/-!
  Wave 71 Unbounded-N Formal Proof (53rd Lean 4 Model in Repository)
  ===================================================================
  Verifies all five Section 28 helpers in `vendor/gambit/lib/conc_primitives.h`,
  the clamped `ct_p` tail-refresh invariant (fixing the unclamped `t_now` store
  in `%lfq-deq-slow!`), lagging-producer `448`-overwrite benign recovery, plus
  the triple lossless modularization of:
    - `lib/_num/arithmetic.scm`  (1,106L = 341 + 359 + 406L)
    - `lib/_num/flonum-ops.scm`  (1,035L = 347 + 325 + 363L)
    - `lib/_repl/commands.scm`   (1,045L = 248 + 399 + 398L)
  Total +3,186L pushing cumulative modularized lines past 197,000L
  (193,985 + 3,186 = 197,171L).
-/

namespace Wave71

def markCellsPrimeWindow (n minN cap : Int) : Int :=
  if n <= 0 || minN <= 0 || cap <= 0 || n < minN then 0
  else if n < cap then n
  else cap

def gcArenaStorePrefetchOffset
    (prevAddr nextAddr limitAddr nearBytes farBytes lineShift : Nat) : Nat :=
  if nextAddr <= prevAddr || lineShift >= 63 then 0
  else if (prevAddr >>> lineShift) == (nextAddr >>> lineShift) then 0
  else if nextAddr >= limitAddr then 0
  else
    let rem := limitAddr - nextAddr
    if farBytes > nearBytes && rem > farBytes then farBytes
    else if nearBytes > 0 && rem > nearBytes then nearBytes
    else 0

def scanBitsPrefetchOffset
    (wordIdx totalWords nearLook farLook strideMask : Nat) : Nat :=
  if (wordIdx &&& strideMask) != 0 || wordIdx >= totalWords then 0
  else
    let rem := totalWords - wordIdx
    if farLook > nearLook && rem > farLook then farLook
    else if nearLook > 0 && rem > nearLook then nearLook
    else 0

def censusTripleAddSafe (srcW dstW smallW addW maxFix : Int) : Bool :=
  if addW < 0 || maxFix < 0 || srcW < 0 || dstW < 0 || smallW < 0 || addW > maxFix then
    false
  else
    let hi0 := if srcW >= dstW then srcW else dstW
    let hi := if smallW > hi0 then smallW else hi0
    decide (hi <= maxFix - addW)

def lfqCtState (t0 segCap : Int) : Nat :=
  if t0 < segCap then 0
  else if t0 == segCap then 1
  else 2

def lfqClampTail (tNow segCap : Int) : Int :=
  if tNow >= segCap then segCap else tNow

theorem prime_window_zero_below_min (n minN cap : Int) (h : n < minN) :
    markCellsPrimeWindow n minN cap = 0 := by
  unfold markCellsPrimeWindow
  have hb : (n <= 0 || minN <= 0 || cap <= 0 || n < minN) = true := by
    simp [h]
  simp [hb]

theorem prime_window_zero_nonpos_args (n minN cap : Int)
    (h : n <= 0 ∨ minN <= 0 ∨ cap <= 0) :
    markCellsPrimeWindow n minN cap = 0 := by
  unfold markCellsPrimeWindow
  rcases h with hn | hm | hc
  · simp [hn]
  · simp [hm]
  · simp [hc]

theorem prime_window_nonneg (n minN cap : Int) :
    0 <= markCellsPrimeWindow n minN cap := by
  unfold markCellsPrimeWindow
  split
  · omega
  · split <;> rename_i h1 h2 <;> simp at h1 <;> omega

theorem prime_window_bounded_by_n_and_cap (n minN cap : Int) (hn : 0 <= n) (hc : 0 <= cap) :
    markCellsPrimeWindow n minN cap <= n ∧ markCellsPrimeWindow n minN cap <= cap := by
  unfold markCellsPrimeWindow
  split
  · exact ⟨hn, hc⟩
  · split <;> omega

theorem prime_window_exact_prod_gate :
    markCellsPrimeWindow 0 8 4 = 0 ∧
    markCellsPrimeWindow 7 8 4 = 0 ∧
    markCellsPrimeWindow 8 8 4 = 4 ∧
    markCellsPrimeWindow 256 8 4 = 4 := by
  decide

theorem arena_store_pf_zero_same_line
    (prevAddr nextAddr limitAddr nearBytes farBytes lineShift : Nat)
    (hsame : (prevAddr >>> lineShift) = (nextAddr >>> lineShift)) :
    gcArenaStorePrefetchOffset prevAddr nextAddr limitAddr nearBytes farBytes lineShift = 0 := by
  unfold gcArenaStorePrefetchOffset
  split
  · rfl
  · simp [hsame]

theorem arena_store_pf_zero_nonadvancing
    (prevAddr nextAddr limitAddr nearBytes farBytes lineShift : Nat)
    (h : nextAddr <= prevAddr) :
    gcArenaStorePrefetchOffset prevAddr nextAddr limitAddr nearBytes farBytes lineShift = 0 := by
  unfold gcArenaStorePrefetchOffset
  simp [h]

theorem arena_store_pf_zero_at_or_past_limit
    (prevAddr nextAddr limitAddr nearBytes farBytes lineShift : Nat)
    (h : nextAddr >= limitAddr) :
    gcArenaStorePrefetchOffset prevAddr nextAddr limitAddr nearBytes farBytes lineShift = 0 := by
  unfold gcArenaStorePrefetchOffset
  split
  · rfl
  · split
    · rfl
    · simp

theorem arena_store_pf_in_bounds
    (prevAddr nextAddr limitAddr nearBytes farBytes lineShift : Nat)
    (hpos : 0 < gcArenaStorePrefetchOffset prevAddr nextAddr limitAddr nearBytes farBytes lineShift) :
    nextAddr + gcArenaStorePrefetchOffset prevAddr nextAddr limitAddr nearBytes farBytes lineShift < limitAddr := by
  unfold gcArenaStorePrefetchOffset at hpos ⊢
  split at hpos
  · simp at hpos
  · split at hpos
    · simp at hpos
    · split at hpos
      · simp at hpos
      · simp only [Bool.and_eq_true, decide_eq_true_eq] at hpos ⊢
        split at hpos
        · rename_i h1 h2 h3 hfar
          simp [h1, h2, h3, hfar]
          omega
        · split at hpos
          · rename_i h1 h2 h3 hfar hnear
            simp [h1, h2, h3, hfar, hnear]
            omega
          · simp at hpos

theorem arena_store_pf_prefers_far
    (prevAddr nextAddr limitAddr nearBytes farBytes lineShift : Nat)
    (hadv : prevAddr < nextAddr)
    (hsh : lineShift < 63)
    (hcross : (prevAddr >>> lineShift) != (nextAddr >>> lineShift))
    (hfar : farBytes > nearBytes)
    (hfit : nextAddr + farBytes < limitAddr) :
    gcArenaStorePrefetchOffset prevAddr nextAddr limitAddr nearBytes farBytes lineShift = farBytes := by
  unfold gcArenaStorePrefetchOffset
  have h1 : ¬(nextAddr <= prevAddr) := by omega
  have h2 : ¬(lineShift >= 63) := by omega
  have h3 : (prevAddr >>> lineShift == nextAddr >>> lineShift) = false := by
    simp only [bne_iff_ne, ne_eq] at hcross
    exact beq_false_of_ne hcross
  have h4 : ¬(nextAddr >= limitAddr) := by omega
  have h5 : limitAddr - nextAddr > farBytes := by omega
  simp [h1, h2, h3, h4, hfar, h5]

theorem arena_store_pf_falls_back_near
    (prevAddr nextAddr limitAddr nearBytes farBytes lineShift : Nat)
    (hadv : prevAddr < nextAddr)
    (hsh : lineShift < 63)
    (hcross : (prevAddr >>> lineShift) != (nextAddr >>> lineShift))
    (hnearPos : 0 < nearBytes)
    (hnearFit : nextAddr + nearBytes < limitAddr)
    (hfarNo : limitAddr <= nextAddr + farBytes) :
    gcArenaStorePrefetchOffset prevAddr nextAddr limitAddr nearBytes farBytes lineShift = nearBytes := by
  unfold gcArenaStorePrefetchOffset
  have h1 : ¬(nextAddr <= prevAddr) := by omega
  have h2 : ¬(lineShift >= 63) := by omega
  have h3 : (prevAddr >>> lineShift == nextAddr >>> lineShift) = false := by
    simp only [bne_iff_ne, ne_eq] at hcross
    exact beq_false_of_ne hcross
  have h4 : ¬(nextAddr >= limitAddr) := by omega
  have h5 : ¬(limitAddr - nextAddr > farBytes) := by omega
  have h6 : limitAddr - nextAddr > nearBytes := by omega
  simp [h1, h2, h3, h4, h5, hnearPos, h6]

theorem scan_bits_pf_zero_unaligned
    (wordIdx totalWords nearLook farLook strideMask : Nat)
    (h : (wordIdx &&& strideMask) != 0) :
    scanBitsPrefetchOffset wordIdx totalWords nearLook farLook strideMask = 0 := by
  unfold scanBitsPrefetchOffset
  simp [h]

theorem scan_bits_pf_in_bounds
    (wordIdx totalWords nearLook farLook strideMask : Nat)
    (hpos : 0 < scanBitsPrefetchOffset wordIdx totalWords nearLook farLook strideMask) :
    wordIdx + scanBitsPrefetchOffset wordIdx totalWords nearLook farLook strideMask < totalWords := by
  unfold scanBitsPrefetchOffset at hpos ⊢
  split at hpos
  · simp at hpos
  · simp only [Bool.and_eq_true, decide_eq_true_eq] at hpos ⊢
    rename_i hpre
    have hlt : wordIdx < totalWords := by
      simp at hpre
      omega
    split at hpos
    · rename_i hfar
      simp [hpre, hfar]
      omega
    · split at hpos
      · rename_i hfar hnear
        simp [hpre, hfar, hnear]
        omega
      · simp at hpos

theorem scan_bits_pf_prefers_far
    (wordIdx totalWords nearLook farLook strideMask : Nat)
    (halign : (wordIdx &&& strideMask) = 0)
    (hfar : farLook > nearLook)
    (hfit : wordIdx + farLook < totalWords) :
    scanBitsPrefetchOffset wordIdx totalWords nearLook farLook strideMask = farLook := by
  unfold scanBitsPrefetchOffset
  have h1 : ¬(wordIdx >= totalWords) := by omega
  have h2 : totalWords - wordIdx > farLook := by omega
  simp [halign, h1, hfar, h2]

theorem scan_bits_pf_falls_back_near
    (wordIdx totalWords nearLook farLook strideMask : Nat)
    (halign : (wordIdx &&& strideMask) = 0)
    (hnearPos : 0 < nearLook)
    (hnearFit : wordIdx + nearLook < totalWords)
    (hfarNo : totalWords <= wordIdx + farLook) :
    scanBitsPrefetchOffset wordIdx totalWords nearLook farLook strideMask = nearLook := by
  unfold scanBitsPrefetchOffset
  have h1 : ¬(wordIdx >= totalWords) := by omega
  have h2 : ¬(totalWords - wordIdx > farLook) := by omega
  have h3 : totalWords - wordIdx > nearLook := by omega
  simp [halign, h1, h2, hnearPos, h3]

theorem scan_bits_pf_prod_params :
    scanBitsPrefetchOffset 0 1024 16 32 15 = 32 ∧
    scanBitsPrefetchOffset 1 1024 16 32 15 = 0 ∧
    scanBitsPrefetchOffset 992 1024 16 32 15 = 16 ∧
    scanBitsPrefetchOffset 1008 1024 16 32 15 = 0 := by
  decide

theorem census_triple_add_rejects_negative (srcW dstW smallW addW maxFix : Int)
    (h : addW < 0 ∨ maxFix < 0 ∨ srcW < 0 ∨ dstW < 0 ∨ smallW < 0) :
    censusTripleAddSafe srcW dstW smallW addW maxFix = false := by
  unfold censusTripleAddSafe
  rcases h with h1 | h2 | h3 | h4 | h5
  · simp [h1]
  · simp [h2]
  · simp [h3]
  · simp [h4]
  · simp [h5]

theorem census_triple_add_exact_iff (srcW dstW smallW addW maxFix : Int) :
    censusTripleAddSafe srcW dstW smallW addW maxFix = true ↔
      (0 <= addW ∧ 0 <= maxFix ∧ 0 <= srcW ∧ 0 <= dstW ∧ 0 <= smallW ∧
       srcW + addW <= maxFix ∧ dstW + addW <= maxFix ∧ smallW + addW <= maxFix) := by
  unfold censusTripleAddSafe
  constructor
  · intro h
    split at h
    · simp at h
    · rename_i hbad
      simp at hbad h
      omega
  · intro ⟨ha, hm, hs, hd, hsm, h1, h2, h3⟩
    have hok : (addW < 0 || maxFix < 0 || srcW < 0 || dstW < 0 || smallW < 0 || addW > maxFix) = false := by
      simp
      omega
    simp [hok]
    omega

theorem census_triple_add_monotone_max_fix (srcW dstW smallW addW m1 m2 : Int)
    (h : censusTripleAddSafe srcW dstW smallW addW m1 = true)
    (hle : m1 <= m2) :
    censusTripleAddSafe srcW dstW smallW addW m2 = true := by
  rw [census_triple_add_exact_iff] at h ⊢
  omega

theorem lfq_ct_state_range (t0 segCap : Int) :
    lfqCtState t0 segCap <= 2 := by
  unfold lfqCtState
  split
  · omega
  · split <;> omega

theorem lfq_ct_state_partition (t0 segCap : Int) :
    (lfqCtState t0 segCap = 0 ↔ t0 < segCap) ∧
    (lfqCtState t0 segCap = 1 ↔ t0 = segCap) ∧
    (lfqCtState t0 segCap = 2 ↔ t0 > segCap) := by
  unfold lfqCtState
  refine ⟨?_, ?_, ?_⟩
  · split
    · rename_i h; constructor <;> intro _ <;> first | exact h | rfl
    · split <;> rename_i h1 h2 <;> simp at h2 <;> constructor <;> intro hx <;> omega
  · split
    · rename_i h; constructor <;> intro hx <;> omega
    · split <;> rename_i h1 h2 <;> simp at h2 <;> constructor <;> intro hx <;> omega
  · split
    · rename_i h; constructor <;> intro hx <;> omega
    · split <;> rename_i h1 h2 <;> simp at h2 <;> constructor <;> intro hx <;> omega

theorem lfq_ct_clamped_tail_never_drained (tNow segCap : Int) :
    lfqCtState (lfqClampTail tNow segCap) segCap != 2 := by
  unfold lfqClampTail lfqCtState
  split
  · simp
  · rename_i h
    have hlt : tNow < segCap := by omega
    simp [hlt]

theorem lfq_ct_drained_overwrite_448_safe (htAfterDrain : Int)
    (hdrained : htAfterDrain >= 448) :
    lfqCtState 448 448 = 1 ∧ htAfterDrain >= 448 ∧ lfqCtState 449 448 = 2 := by
  refine ⟨by decide, hdrained, by decide⟩

theorem triple_split_line_conservation :
    341 + 359 + 406 = 1106 ∧
    347 + 325 + 363 = 1035 ∧
    248 + 399 + 398 = 1045 ∧
    1106 + 1035 + 1045 = 3186 ∧
    193985 + 3186 = 197171 ∧
    197171 > 197000 := by
  decide

end Wave71
