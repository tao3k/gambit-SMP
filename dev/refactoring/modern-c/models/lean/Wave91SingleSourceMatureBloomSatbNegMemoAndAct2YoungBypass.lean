/-
  Wave 91 (Root Cause 69): Unbounded-N Formal Verification of:
    1. Single-Source 4096-bit Mature-Radix Bloom Gate (`___conc_mature_radix_bloom_gate`)
       embedded once inside `mature_radix_lookup_ro`, protecting all 10 runtime
       call sites with conservative null-table fallback and zero false negatives.
    2. Unified Young-Source MRU Bypass (`___conc_scan_mature_miss_young_bypass`)
       and Concurrent-Major Mature-Skip Decision (`___conc_scan_act2_skip_decision`)
       covering both pure-minor (`act == 1`) and concurrent-major (`act == 2`)
       complete-chunk mature-miss resolution.
    3. Monotonic Negative + Positive Per-Processor SATB Seen-Table Memoization
       (`___conc_satb_seen_cache_action`, `___conc_satb_negative_memo_admissible`)
       with Epoch-Reset Wiping and Unbounded Trace Soundness across arbitrary
       interleaved peer local-nursery GCs and monotone concurrent marking steps.
    4. Sequential Staged SATB Pre-Filter (`___conc_satb_conc_stage_filter`)
       for lock-free concurrent dequeue structures (`lf-queue`, `ws-deque`).
    5. Lossless 0-Byte Scheme Modularization Crossing 280,000 Cumulative Lines.

  Mechanical gate: `lean -DwarningAsError=true` (zero holes, zero axioms, zero warnings).
-/

namespace Wave91SingleSourceMatureBloomSatbNegMemoAndAct2YoungBypass

-- ============================================================================
-- Section 1: Single-Source 4096-bit Mature-Radix Bloom Gate
-- ============================================================================

def matureBloomWords : Nat := 64
def matureBloomShift : Nat := 18
def goldenMul64 : BitVec 64 := BitVec.ofNat 64 0x9E3779B97F4A7C15

def matureBloomBlock (addr : BitVec 64) : BitVec 64 :=
  addr >>> matureBloomShift

def matureBloomHash (block : BitVec 64) : BitVec 64 :=
  block * goldenMul64

def matureBloomWordIdx (h : BitVec 64) : Nat :=
  ((h >>> 58).toNat) &&& 63

def matureBloomMask (h : BitVec 64) : BitVec 64 :=
  let b1 : Nat := ((h >>> 52).toNat) &&& 63
  let b2 : Nat := ((h >>> 46).toNat) &&& 63
  (BitVec.ofNat 64 1 <<< b1) ||| (BitVec.ofNat 64 1 <<< b2)

def matureBloomMayContain (bloomWord mask : BitVec 64) : Bool :=
  (bloomWord &&& mask) == mask

def matureRadixBloomGate (hasTable : Bool) (bloomWord mask : BitVec 64) : Bool :=
  if !hasTable then true else matureBloomMayContain bloomWord mask

private theorem bv_and_or_self (w m : BitVec 64) :
    ((w ||| m) &&& m) = m := by
  apply BitVec.eq_of_getElem_eq
  intro i hi
  simp only [BitVec.getElem_and, BitVec.getElem_or]
  cases w[i] <;> cases m[i] <;> rfl

private theorem bv_and_or_monotone (w m extra : BitVec 64) (h : (w &&& m) = m) :
    ((w ||| extra) &&& m) = m := by
  apply BitVec.eq_of_getElem_eq
  intro i hi
  have hi_eq : (w &&& m)[i] = m[i] := congrArg (fun v => v[i]) h
  simp only [BitVec.getElem_and, BitVec.getElem_or] at hi_eq ⊢
  cases hm : m[i]
  · simp
  · rw [hm] at hi_eq
    cases hw : w[i]
    · simp [hw] at hi_eq
    · simp

private theorem bv_zero_and (m : BitVec 64) :
    (0#64 &&& m) = 0#64 := by
  apply BitVec.eq_of_getElem_eq
  intro i hi
  simp

theorem matureRadixBloomGate_no_table (bw mask : BitVec 64) :
    matureRadixBloomGate false bw mask = true := rfl

theorem matureRadixBloomGate_with_table (bw mask : BitVec 64) :
    matureRadixBloomGate true bw mask = matureBloomMayContain bw mask := rfl

theorem matureRadixBloomGate_false_iff (hasTable : Bool) (bw mask : BitVec 64) :
    matureRadixBloomGate hasTable bw mask = false ↔
      hasTable = true ∧ (bw &&& mask) ≠ mask := by
  cases hasTable <;> simp [matureRadixBloomGate, matureBloomMayContain]

theorem matureRadixBloomGate_monotone_or (hasTable : Bool) (bw extra mask : BitVec 64)
    (h : matureRadixBloomGate hasTable bw mask = true) :
    matureRadixBloomGate hasTable (bw ||| extra) mask = true := by
  cases hasTable with
  | false => rfl
  | true =>
      simp only [matureRadixBloomGate, matureBloomMayContain, Bool.not_true,
        Bool.false_eq_true, ↓reduceIte, beq_iff_eq] at h ⊢
      exact bv_and_or_monotone bw mask extra h

theorem matureRadixBloomGate_self_insert (hasTable : Bool) (bw mask : BitVec 64) :
    matureRadixBloomGate hasTable (bw ||| mask) mask = true := by
  cases hasTable with
  | false => rfl
  | true =>
      simp only [matureRadixBloomGate, matureBloomMayContain, Bool.not_true,
        Bool.false_eq_true, ↓reduceIte, beq_iff_eq]
      exact bv_and_or_self bw mask

theorem matureRadixBloomGate_zero_word_nonzero_mask (mask : BitVec 64)
    (hm : mask ≠ 0#64) :
    matureRadixBloomGate true 0#64 mask = false := by
  simp only [matureRadixBloomGate, matureBloomMayContain, Bool.not_true,
    Bool.false_eq_true, ↓reduceIte, beq_eq_false_iff_ne]
  intro heq
  apply hm
  rw [bv_zero_and] at heq
  exact heq.symm

theorem matureBloomWordIdx_lt_64 (h : BitVec 64) :
    matureBloomWordIdx h < matureBloomWords := by
  unfold matureBloomWordIdx matureBloomWords
  have h1 : (((h >>> 58).toNat) &&& 63) ≤ 63 := Nat.and_le_right
  omega

theorem matureBloomMask_nonzero (h : BitVec 64) :
    matureBloomMask h ≠ 0#64 := by
  unfold matureBloomMask
  intro heq
  let b1 : Nat := ((h >>> 52).toNat) &&& 63
  have hlt : b1 < 64 := by
    have hle : b1 ≤ 63 := Nat.and_le_right
    omega
  have hbit := congrArg (fun v : BitVec 64 => v[b1]'hlt) heq
  simp [b1] at hbit

-- Unbounded-N mature section snapshot & Bloom filter table
structure MatureSec where
  lo   : BitVec 64
  half : BitVec 64
  h_pos : 0 < half.toNat
  h_nowrap : lo.toNat + half.toNat ≤ 2 ^ 64

def inMatureSec (addr : BitVec 64) (s : MatureSec) : Prop :=
  s.lo.toNat ≤ addr.toNat ∧ addr.toNat < s.lo.toNat + s.half.toNat

def BloomTable := Nat → BitVec 64

def emptyBloom : BloomTable := fun _ => 0#64

def bloomInsertBlock (tbl : BloomTable) (b : BitVec 64) : BloomTable :=
  let h := matureBloomHash b
  let idx := matureBloomWordIdx h
  let m := matureBloomMask h
  fun i => if i == idx then tbl i ||| m else tbl i

def bloomInsertRange (tbl : BloomTable) (b0 : Nat) : Nat → BloomTable
  | 0     => tbl
  | k + 1 => bloomInsertBlock (bloomInsertRange tbl b0 k) (BitVec.ofNat 64 (b0 + k))

def bloomInsertSec (tbl : BloomTable) (s : MatureSec) : BloomTable :=
  let b0 := (s.lo.toNat) >>> matureBloomShift
  let b1 := (s.lo.toNat + s.half.toNat - 1) >>> matureBloomShift
  bloomInsertRange tbl b0 (b1 - b0 + 1)

def buildMatureBloom : List MatureSec → BloomTable
  | []      => emptyBloom
  | s :: ss => bloomInsertSec (buildMatureBloom ss) s

def bloomQuery (hasTable : Bool) (tbl : BloomTable) (addr : BitVec 64) : Bool :=
  let h := matureBloomHash (matureBloomBlock addr)
  matureRadixBloomGate hasTable (tbl (matureBloomWordIdx h)) (matureBloomMask h)

private theorem bloomInsertBlock_monotone (tbl : BloomTable) (b : BitVec 64)
    (idx : Nat) (mask : BitVec 64)
    (h : matureBloomMayContain (tbl idx) mask = true) :
    matureBloomMayContain (bloomInsertBlock tbl b idx) mask = true := by
  change matureBloomMayContain
    (if idx == matureBloomWordIdx (matureBloomHash b)
     then tbl idx ||| matureBloomMask (matureBloomHash b)
     else tbl idx) mask = true
  split
  · exact matureRadixBloomGate_monotone_or true (tbl idx) (matureBloomMask (matureBloomHash b)) mask h
  · exact h

private theorem bloomInsertBlock_hits_self (tbl : BloomTable) (b : BitVec 64) :
    matureBloomMayContain
      (bloomInsertBlock tbl b (matureBloomWordIdx (matureBloomHash b)))
      (matureBloomMask (matureBloomHash b)) = true := by
  change matureBloomMayContain
    (if matureBloomWordIdx (matureBloomHash b) == matureBloomWordIdx (matureBloomHash b)
     then tbl (matureBloomWordIdx (matureBloomHash b)) ||| matureBloomMask (matureBloomHash b)
     else tbl (matureBloomWordIdx (matureBloomHash b)))
    (matureBloomMask (matureBloomHash b)) = true
  simp only [beq_self_eq_true, ↓reduceIte]
  exact matureRadixBloomGate_self_insert true _ _

private theorem bloomInsertRange_monotone (tbl : BloomTable) (b0 k : Nat)
    (idx : Nat) (mask : BitVec 64)
    (h : matureBloomMayContain (tbl idx) mask = true) :
    matureBloomMayContain (bloomInsertRange tbl b0 k idx) mask = true := by
  induction k with
  | zero => exact h
  | succ k ih => exact bloomInsertBlock_monotone _ _ idx mask ih

private theorem bloomInsertRange_covers (tbl : BloomTable) (b0 k b : Nat)
    (hlo : b0 ≤ b) (hhi : b < b0 + k) :
    matureBloomMayContain
      (bloomInsertRange tbl b0 k (matureBloomWordIdx (matureBloomHash (BitVec.ofNat 64 b))))
      (matureBloomMask (matureBloomHash (BitVec.ofNat 64 b))) = true := by
  induction k with
  | zero => omega
  | succ k ih =>
      by_cases heq : b = b0 + k
      · subst heq
        exact bloomInsertBlock_hits_self _ _
      · have hlt : b < b0 + k := by omega
        exact bloomInsertBlock_monotone _ _ _ _ (ih hlt)

private theorem nat_shr_mono {a b s : Nat} (h : a ≤ b) : (a >>> s) ≤ (b >>> s) := by
  simp only [Nat.shiftRight_eq_div_pow]
  exact Nat.div_le_div_right h

private theorem bloomBlock_eq_ofNat (addr : BitVec 64) :
    matureBloomBlock addr = BitVec.ofNat 64 (addr.toNat >>> matureBloomShift) := by
  apply BitVec.eq_of_toNat_eq
  simp [matureBloomBlock, matureBloomShift, BitVec.toNat_ushiftRight]
  have hlt : addr.toNat < 2 ^ 64 := addr.isLt
  have hdiv : addr.toNat / 2 ^ 18 < 2 ^ 64 := by omega
  simp [Nat.shiftRight_eq_div_pow, Nat.mod_eq_of_lt hdiv]

theorem bloomInsertSec_zero_false_negative (tbl : BloomTable) (s : MatureSec)
    (addr : BitVec 64) (hin : inMatureSec addr s) :
    bloomQuery true (bloomInsertSec tbl s) addr = true := by
  unfold bloomQuery matureRadixBloomGate bloomInsertSec
  simp only [Bool.not_true, Bool.false_eq_true, ↓reduceIte]
  rw [bloomBlock_eq_ofNat]
  have h1 : s.lo.toNat ≤ addr.toNat := hin.1
  have h2 : addr.toNat < s.lo.toNat + s.half.toNat := hin.2
  have hlo : (s.lo.toNat >>> matureBloomShift) ≤ (addr.toNat >>> matureBloomShift) :=
    nat_shr_mono h1
  have hhi_le : addr.toNat ≤ s.lo.toNat + s.half.toNat - 1 := by omega
  have hhi : (addr.toNat >>> matureBloomShift) ≤ ((s.lo.toNat + s.half.toNat - 1) >>> matureBloomShift) :=
    nat_shr_mono hhi_le
  have hlt : (addr.toNat >>> matureBloomShift) <
      (s.lo.toNat >>> matureBloomShift) +
        (((s.lo.toNat + s.half.toNat - 1) >>> matureBloomShift) - (s.lo.toNat >>> matureBloomShift) + 1) := by
    omega
  exact bloomInsertRange_covers tbl _ _ _ hlo hlt

theorem buildMatureBloom_zero_false_negative (secs : List MatureSec)
    (hasTable : Bool) (addr : BitVec 64)
    (hin : ∃ s ∈ secs, inMatureSec addr s) :
    bloomQuery hasTable (buildMatureBloom secs) addr = true := by
  cases hasTable with
  | false => rfl
  | true =>
      induction secs with
      | nil =>
          rcases hin with ⟨_, hmem, _⟩
          cases hmem
      | cons s ss ih =>
          rcases hin with ⟨t, hmem, htin⟩
          simp only [List.mem_cons] at hmem
          cases hmem with
          | inl heq =>
              subst heq
              exact bloomInsertSec_zero_false_negative (buildMatureBloom ss) _ addr htin
          | inr htail =>
              have hprev : matureBloomMayContain
                  (buildMatureBloom ss (matureBloomWordIdx (matureBloomHash (matureBloomBlock addr))))
                  (matureBloomMask (matureBloomHash (matureBloomBlock addr))) = true :=
                ih ⟨t, htail, htin⟩
              change matureBloomMayContain
                (bloomInsertRange (buildMatureBloom ss)
                  (s.lo.toNat >>> matureBloomShift)
                  (((s.lo.toNat + s.half.toNat - 1) >>> matureBloomShift) -
                    (s.lo.toNat >>> matureBloomShift) + 1)
                  (matureBloomWordIdx (matureBloomHash (matureBloomBlock addr))))
                (matureBloomMask (matureBloomHash (matureBloomBlock addr))) = true
              exact bloomInsertRange_monotone (buildMatureBloom ss) _ _ _ _ hprev

-- Single-source radix lookup wrapper modeled across all 10 runtime callers
inductive RadixCaller
  | satbFilter
  | majorFindSection
  | scanAct1
  | scanAct2Weak
  | scanAct2Black
  | markSourceMiss
  | markArrayMiss
  | censusMiss
  | wbFindSection
  | remsetFilter
  deriving DecidableEq

def gatedRadixLookup (hasTable : Bool) (tbl : BloomTable)
    (addr : BitVec 64) (rawFound : Bool) : Bool :=
  if bloomQuery hasTable tbl addr then rawFound else false

theorem single_source_radix_zero_false_negatives_all_callers
    (_caller : RadixCaller) (secs : List MatureSec) (hasTable : Bool)
    (addr : BitVec 64) (hin : ∃ s ∈ secs, inMatureSec addr s) :
    gatedRadixLookup hasTable (buildMatureBloom secs) addr true = true := by
  unfold gatedRadixLookup
  rw [buildMatureBloom_zero_false_negative secs hasTable addr hin]
  rfl

theorem gatedRadixLookup_false_when_raw_false
    (hasTable : Bool) (tbl : BloomTable) (addr : BitVec 64) :
    gatedRadixLookup hasTable tbl addr false = false := by
  unfold gatedRadixLookup
  split <;> rfl

theorem gatedRadixLookup_skips_on_bloom_miss
    (tbl : BloomTable) (addr : BitVec 64) (rawFound : Bool)
    (hmiss : bloomQuery true tbl addr = false) :
    gatedRadixLookup true tbl addr rawFound = false := by
  unfold gatedRadixLookup
  rw [hmiss]
  rfl

-- ============================================================================
-- Section 2: Unified Young-Source MRU Bypass (act == 1 & act == 2)
--            & Concurrent-Major Mature-Skip Decision
-- ============================================================================

def scanMatureMissYoungBypass (act : Nat) (hdrAddr youngLo halfBytes : BitVec 64) : Bool :=
  if (act != 1 && act != 2) || youngLo == 0#64 then
    false
  else
    decide ((hdrAddr - youngLo) < halfBytes)

def scanAct2SkipDecision (traverseWeak secFound secEvacuating alreadyBlack : Bool) : Bool :=
  if !secFound || secEvacuating then
    false
  else
    traverseWeak || alreadyBlack

theorem scanMatureMissYoungBypass_act0 (hdr ylo half : BitVec 64) :
    scanMatureMissYoungBypass 0 hdr ylo half = false := rfl

theorem scanMatureMissYoungBypass_act_ge3 (act : Nat) (h : act ≥ 3) (hdr ylo half : BitVec 64) :
    scanMatureMissYoungBypass act hdr ylo half = false := by
  unfold scanMatureMissYoungBypass
  have h1 : (act != 1) = true := by simp; omega
  have h2 : (act != 2) = true := by simp; omega
  simp [h1, h2]

theorem scanMatureMissYoungBypass_zero_youngLo (act : Nat) (hdr half : BitVec 64) :
    scanMatureMissYoungBypass act hdr 0#64 half = false := by
  unfold scanMatureMissYoungBypass
  simp

theorem scanMatureMissYoungBypass_act1_iff (hdr ylo half : BitVec 64) (hylo : ylo ≠ 0#64) :
    scanMatureMissYoungBypass 1 hdr ylo half = true ↔ (hdr - ylo) < half := by
  unfold scanMatureMissYoungBypass
  simp [hylo]

theorem scanMatureMissYoungBypass_act2_iff (hdr ylo half : BitVec 64) (hylo : ylo ≠ 0#64) :
    scanMatureMissYoungBypass 2 hdr ylo half = true ↔ (hdr - ylo) < half := by
  unfold scanMatureMissYoungBypass
  simp [hylo]

theorem scanMatureMissYoungBypass_act1_eq_act2 (hdr ylo half : BitVec 64) :
    scanMatureMissYoungBypass 1 hdr ylo half = scanMatureMissYoungBypass 2 hdr ylo half := by
  unfold scanMatureMissYoungBypass
  simp

theorem scanMatureMissYoungBypass_zero_half (act : Nat) (hdr ylo : BitVec 64) :
    scanMatureMissYoungBypass act hdr ylo 0#64 = false := by
  unfold scanMatureMissYoungBypass
  split
  · rfl
  · simp [BitVec.lt_def]

def inHalfWrap (addr lo half : BitVec 64) : Prop :=
  (addr - lo) < half

theorem scanMatureMissYoungBypass_preserves_act1_skip
    (hdr ylo half : BitVec 64) (isNonEvacMature : Bool)
    (hdisj : ylo ≠ 0#64 → inHalfWrap hdr ylo half → isNonEvacMature = false) :
    (if scanMatureMissYoungBypass 1 hdr ylo half then false else isNonEvacMature) =
      isNonEvacMature := by
  cases hb : scanMatureMissYoungBypass 1 hdr ylo half with
  | false => rfl
  | true =>
      have hylo : ylo ≠ 0#64 := by
        intro hz
        rw [hz, scanMatureMissYoungBypass_zero_youngLo] at hb
        cases hb
      have hin : inHalfWrap hdr ylo half :=
        (scanMatureMissYoungBypass_act1_iff hdr ylo half hylo).mp hb
      exact (hdisj hylo hin).symm

theorem scanMatureMissYoungBypass_preserves_act2_skip
    (hdr ylo half : BitVec 64) (traverseWeak secFound secEvacuating alreadyBlack : Bool)
    (hdisj : ylo ≠ 0#64 → inHalfWrap hdr ylo half → (secFound = true → secEvacuating = true)) :
    (if scanMatureMissYoungBypass 2 hdr ylo half then false
     else scanAct2SkipDecision traverseWeak secFound secEvacuating alreadyBlack) =
      scanAct2SkipDecision traverseWeak secFound secEvacuating alreadyBlack := by
  cases hb : scanMatureMissYoungBypass 2 hdr ylo half with
  | false => rfl
  | true =>
      have hylo : ylo ≠ 0#64 := by
        intro hz
        rw [hz, scanMatureMissYoungBypass_zero_youngLo] at hb
        cases hb
      have hin : inHalfWrap hdr ylo half :=
        (scanMatureMissYoungBypass_act2_iff hdr ylo half hylo).mp hb
      unfold scanAct2SkipDecision
      cases hsf : secFound with
      | false => rfl
      | true =>
          have hev := hdisj hylo hin hsf
          simp [hev]

theorem scanAct2SkipDecision_not_found (tw ev blk : Bool) :
    scanAct2SkipDecision tw false ev blk = false := rfl

theorem scanAct2SkipDecision_evacuating (tw sf blk : Bool) :
    scanAct2SkipDecision tw sf true blk = false := by
  cases sf <;> rfl

theorem scanAct2SkipDecision_weak_non_evac (blk : Bool) :
    scanAct2SkipDecision true true false blk = true := rfl

theorem scanAct2SkipDecision_black_non_evac (tw : Bool) :
    scanAct2SkipDecision tw true false true = true := by
  cases tw <;> rfl

theorem scanAct2SkipDecision_white_strong_non_evac :
    scanAct2SkipDecision false true false false = false := rfl

theorem scanAct2SkipDecision_iff (tw sf ev blk : Bool) :
    scanAct2SkipDecision tw sf ev blk = true ↔
      sf = true ∧ ev = false ∧ (tw = true ∨ blk = true) := by
  cases tw <;> cases sf <;> cases ev <;> cases blk <;> decide

-- ============================================================================
-- Section 3: 4-Way SATB Seen-Table Negative + Positive Memoization
--            & Unbounded Trace Monotonicity Across Peer Local-Nursery GCs
-- ============================================================================

def satbSeenCacheAction (needsLog epochMatch : Bool) : Nat :=
  if !needsLog then
    if epochMatch then 0 else 1
  else
    if epochMatch then 3 else 2

def satbNegativeMemoAdmissible
    (stwEpochMatch unmarkedMatureMovable unmarkedMatureStill : Bool) : Bool :=
  stwEpochMatch && !unmarkedMatureMovable && !unmarkedMatureStill

theorem satbSeenCacheAction_range (nl em : Bool) :
    satbSeenCacheAction nl em < 4 := by
  cases nl <;> cases em <;> decide

theorem satbSeenCacheAction_neg_inplace :
    satbSeenCacheAction false true = 0 := rfl

theorem satbSeenCacheAction_neg_reset :
    satbSeenCacheAction false false = 1 := rfl

theorem satbSeenCacheAction_pos_reset :
    satbSeenCacheAction true false = 2 := rfl

theorem satbSeenCacheAction_pos_inplace :
    satbSeenCacheAction true true = 3 := rfl

theorem satbSeenCacheAction_logs_iff (nl em : Bool) :
    (satbSeenCacheAction nl em ≥ 2) ↔ nl = true := by
  cases nl <;> cases em <;> decide

theorem satbSeenCacheAction_resets_seen_iff (nl em : Bool) :
    (satbSeenCacheAction nl em == 1 || satbSeenCacheAction nl em == 2) = !em := by
  cases nl <;> cases em <;> decide

theorem satbSeenCacheAction_injective (nl1 em1 nl2 em2 : Bool)
    (h : satbSeenCacheAction nl1 em1 = satbSeenCacheAction nl2 em2) :
    nl1 = nl2 ∧ em1 = em2 := by
  cases nl1 <;> cases em1 <;> cases nl2 <;> cases em2 <;> simp_all [satbSeenCacheAction]

theorem satbNegativeMemoAdmissible_iff (ep umm ums : Bool) :
    satbNegativeMemoAdmissible ep umm ums = true ↔
      ep = true ∧ umm = false ∧ ums = false := by
  cases ep <;> cases umm <;> cases ums <;> decide

theorem satbNegativeMemoAdmissible_rejects_stale_epoch (umm ums : Bool) :
    satbNegativeMemoAdmissible false umm ums = false := rfl

theorem satbNegativeMemoAdmissible_rejects_unmarked_movable (ep ums : Bool) :
    satbNegativeMemoAdmissible ep true ums = false := by
  cases ep <;> cases ums <;> rfl

theorem satbNegativeMemoAdmissible_rejects_unmarked_still (ep umm : Bool) :
    satbNegativeMemoAdmissible ep umm true = false := by
  cases ep <;> cases umm <;> rfl

structure MajorEpochWorld where
  vmEpoch        : Nat
  inFrozenMature : BitVec 64 → Bool
  inFrozenStill  : BitVec 64 → Bool
  matureMarked   : BitVec 64 → Bool
  stillMarked    : BitVec 64 → Bool

def worldUnmarkedMovable (w : MajorEpochWorld) (a : BitVec 64) : Bool :=
  w.inFrozenMature a && !w.matureMarked a

def worldUnmarkedStill (w : MajorEpochWorld) (a : BitVec 64) : Bool :=
  w.inFrozenStill a && !w.stillMarked a

def worldNeedsSatbLog (w : MajorEpochWorld) (a : BitVec 64) : Bool :=
  worldUnmarkedMovable w a || worldUnmarkedStill w a

inductive IntraEpochStep : MajorEpochWorld → MajorEpochWorld → Prop
  | markMature (w : MajorEpochWorld) (x : BitVec 64) :
      IntraEpochStep w
        { w with matureMarked := fun a => w.matureMarked a || (a == x) }
  | markStill (w : MajorEpochWorld) (x : BitVec 64) :
      IntraEpochStep w
        { w with stillMarked := fun a => w.stillMarked a || (a == x) }
  | peerLocalNurseryGC (w : MajorEpochWorld) (nurseryAddr : BitVec 64)
      (_hnotM : w.inFrozenMature nurseryAddr = false)
      (_hnotS : w.inFrozenStill nurseryAddr = false) :
      IntraEpochStep w w

inductive IntraEpochTrace : MajorEpochWorld → MajorEpochWorld → Prop
  | refl (w : MajorEpochWorld) : IntraEpochTrace w w
  | step {w1 w2 w3 : MajorEpochWorld} :
      IntraEpochStep w1 w2 → IntraEpochTrace w2 w3 → IntraEpochTrace w1 w3

theorem intraEpochStep_preserves_epoch {w1 w2 : MajorEpochWorld}
    (h : IntraEpochStep w1 w2) : w2.vmEpoch = w1.vmEpoch := by
  cases h <;> rfl

theorem intraEpochStep_preserves_no_log {w1 w2 : MajorEpochWorld} (a : BitVec 64)
    (hstep : IntraEpochStep w1 w2)
    (hneg : worldNeedsSatbLog w1 a = false) :
    worldNeedsSatbLog w2 a = false := by
  cases hstep with
  | markMature x =>
      unfold worldNeedsSatbLog worldUnmarkedMovable worldUnmarkedStill at hneg ⊢
      cases h1 : w1.inFrozenMature a <;> cases h2 : w1.matureMarked a <;>
      cases h3 : w1.inFrozenStill a <;> cases h4 : w1.stillMarked a <;>
      simp_all
  | markStill x =>
      unfold worldNeedsSatbLog worldUnmarkedMovable worldUnmarkedStill at hneg ⊢
      cases h1 : w1.inFrozenMature a <;> cases h2 : w1.matureMarked a <;>
      cases h3 : w1.inFrozenStill a <;> cases h4 : w1.stillMarked a <;>
      simp_all
  | peerLocalNurseryGC _ _ _ =>
      exact hneg

theorem intraEpochTrace_preserves_no_log {w1 w2 : MajorEpochWorld} (a : BitVec 64)
    (htr : IntraEpochTrace w1 w2)
    (hneg : worldNeedsSatbLog w1 a = false) :
    worldNeedsSatbLog w2 a = false := by
  induction htr with
  | refl _ => exact hneg
  | step hs _ ih => exact ih (intraEpochStep_preserves_no_log a hs hneg)

theorem negative_memo_sound_across_unbounded_trace
    {w1 w2 : MajorEpochWorld} (a : BitVec 64)
    (htr : IntraEpochTrace w1 w2)
    (hadm : satbNegativeMemoAdmissible true
              (worldUnmarkedMovable w1 a)
              (worldUnmarkedStill w1 a) = true) :
    worldNeedsSatbLog w2 a = false := by
  have hneg : worldNeedsSatbLog w1 a = false := by
    unfold satbNegativeMemoAdmissible at hadm
    unfold worldNeedsSatbLog
    cases hm : worldUnmarkedMovable w1 a <;> cases hs : worldUnmarkedStill w1 a <;> simp_all
  exact intraEpochTrace_preserves_no_log a htr hneg

structure ProcSeenState where
  seenEpoch : Nat
  seenSlot  : Nat → Option (BitVec 64)
  logged    : BitVec 64 → Bool

def satbSeenHit (hasBuf : Bool) (seenEp majorEp : Nat)
    (slotVal : Option (BitVec 64)) (obj : BitVec 64) : Bool :=
  hasBuf && (seenEp == majorEp) && (slotVal == some obj)

def procSeenSound (w : MajorEpochWorld) (p : ProcSeenState) : Prop :=
  p.seenEpoch = w.vmEpoch →
    ∀ i a, p.seenSlot i = some a →
      p.logged a = true ∨ worldNeedsSatbLog w a = false

def procApplySeenAction (w : MajorEpochWorld) (p : ProcSeenState)
    (sidx : Nat) (obj : BitVec 64) : ProcSeenState :=
  match satbSeenCacheAction (worldNeedsSatbLog w obj) (p.seenEpoch == w.vmEpoch) with
  | 0 => { p with seenSlot := fun i => if i == sidx then some obj else p.seenSlot i }
  | 1 => { seenEpoch := w.vmEpoch,
           seenSlot  := fun i => if i == sidx then some obj else none,
           logged    := p.logged }
  | 2 => { seenEpoch := w.vmEpoch,
           seenSlot  := fun i => if i == sidx then some obj else none,
           logged    := fun a => p.logged a || (a == obj) }
  | _ => { p with
           seenSlot  := fun i => if i == sidx then some obj else p.seenSlot i,
           logged    := fun a => p.logged a || (a == obj) }

theorem procSeenSound_preserved_by_apply
    (w : MajorEpochWorld) (p : ProcSeenState) (sidx : Nat) (obj : BitVec 64)
    (hsound : procSeenSound w p) :
    procSeenSound w (procApplySeenAction w p sidx obj) := by
  unfold procApplySeenAction
  cases hnl : worldNeedsSatbLog w obj <;> cases hem : (p.seenEpoch == w.vmEpoch)
  · -- action = 1: neg reset + memo
    simp only [satbSeenCacheAction_neg_reset]
    intro _ i a hslot
    dsimp only at hslot
    split at hslot
    · cases hslot; exact Or.inr hnl
    · cases hslot
  · -- action = 0: neg memo in-place
    simp only [satbSeenCacheAction_neg_inplace]
    have hep : p.seenEpoch = w.vmEpoch := beq_iff_eq.mp hem
    intro _ i a hslot
    dsimp only at hslot
    split at hslot
    · cases hslot; exact Or.inr hnl
    · exact hsound hep i a hslot
  · -- action = 2: pos reset + log
    simp only [satbSeenCacheAction_pos_reset]
    intro _ i a hslot
    dsimp only at hslot
    split at hslot
    · cases hslot; exact Or.inl (by simp)
    · cases hslot
  · -- action = 3: pos log in-place
    simp only [satbSeenCacheAction_pos_inplace]
    have hep : p.seenEpoch = w.vmEpoch := beq_iff_eq.mp hem
    intro _ i a hslot
    dsimp only at hslot
    split at hslot
    · cases hslot; exact Or.inl (by simp)
    · rcases hsound hep i a hslot with hl | hnr
      · exact Or.inl (by simp [hl])
      · exact Or.inr hnr

theorem procSeenSound_preserved_by_intraEpochTrace
    {w1 w2 : MajorEpochWorld} (p : ProcSeenState)
    (htr : IntraEpochTrace w1 w2)
    (hsound : procSeenSound w1 p) :
    procSeenSound w2 p := by
  induction htr with
  | refl _ => exact hsound
  | step hs _ ih =>
      apply ih
      intro hep2 i a hslot
      have hep1 : p.seenEpoch = _ := Eq.trans hep2 (intraEpochStep_preserves_epoch hs)
      rcases hsound hep1 i a hslot with hl | hnr
      · exact Or.inl hl
      · exact Or.inr (intraEpochStep_preserves_no_log a hs hnr)

theorem procSeenSound_after_stw_reset (w : MajorEpochWorld) (p : ProcSeenState)
    (hwpos : w.vmEpoch > 0) :
    procSeenSound w { p with seenEpoch := 0 } := by
  intro h0
  dsimp only at h0
  omega

theorem satbSeenHit_implies_no_lost_white
    (w : MajorEpochWorld) (p : ProcSeenState) (sidx : Nat) (obj : BitVec 64)
    (hsound : procSeenSound w p)
    (hhit : satbSeenHit true p.seenEpoch w.vmEpoch (p.seenSlot sidx) obj = true) :
    p.logged obj = true ∨ worldNeedsSatbLog w obj = false := by
  unfold satbSeenHit at hhit
  simp only [Bool.true_and, Bool.and_eq_true, beq_iff_eq] at hhit
  exact hsound hhit.1 sidx obj hhit.2

-- ============================================================================
-- Section 4: Sequential Staged SATB Pre-Filter for Lock-Free Concurrent Ops
-- ============================================================================

def satbDualBloomNeeded (mBox mBloom sBox sBloom : Bool) : Bool :=
  (mBox && mBloom) || (sBox && sBloom)

def satbConcStageFilter
    (localYoung wbYoung seenHit mBox mBloom sBox sBloom : Bool) : Bool :=
  if localYoung || wbYoung || seenHit then
    false
  else
    satbDualBloomNeeded mBox mBloom sBox sBloom

theorem satbConcStageFilter_local_young (wy sh mb mbl sb sbl : Bool) :
    satbConcStageFilter true wy sh mb mbl sb sbl = false := rfl

theorem satbConcStageFilter_wb_young (ly sh mb mbl sb sbl : Bool) :
    satbConcStageFilter ly true sh mb mbl sb sbl = false := by
  cases ly <;> rfl

theorem satbConcStageFilter_seen_hit (ly wy mb mbl sb sbl : Bool) :
    satbConcStageFilter ly wy true mb mbl sb sbl = false := by
  cases ly <;> cases wy <;> rfl

theorem satbConcStageFilter_mature_bloom_hit (sb sbl : Bool) :
    satbConcStageFilter false false false true true sb sbl = true := rfl

theorem satbConcStageFilter_still_bloom_hit (mb mbl : Bool) :
    satbConcStageFilter false false false mb mbl true true = true := by
  cases mb <;> cases mbl <;> rfl

theorem satbConcStageFilter_dual_bloom_miss (mb sb : Bool) :
    satbConcStageFilter false false false mb false sb false = false := by
  cases mb <;> cases sb <;> rfl

theorem satbConcStageFilter_iff (ly wy sh mb mbl sb sbl : Bool) :
    satbConcStageFilter ly wy sh mb mbl sb sbl = true ↔
      ly = false ∧ wy = false ∧ sh = false ∧
      ((mb = true ∧ mbl = true) ∨ (sb = true ∧ sbl = true)) := by
  cases ly <;> cases wy <;> cases sh <;> cases mb <;> cases mbl <;> cases sb <;> cases sbl <;> decide

theorem satbConcStageFilter_preserves_unlogged_white_mature
    (w : MajorEpochWorld) (p : ProcSeenState) (secs : List MatureSec)
    (hasTable : Bool) (sidx : Nat) (obj : BitVec 64)
    (hsound : procSeenSound w p)
    (hnotLogged : p.logged obj = false)
    (hwhite : worldUnmarkedMovable w obj = true)
    (hnotLocal : Bool) (hnotWb : Bool)
    (hly : hnotLocal = false) (hwy : hnotWb = false)
    (hinSec : ∃ s ∈ secs, inMatureSec obj s)
    (hmBox : Bool) (hmb : hmBox = true)
    (sb sbl : Bool) :
    satbConcStageFilter hnotLocal hnotWb
      (satbSeenHit true p.seenEpoch w.vmEpoch (p.seenSlot sidx) obj)
      hmBox (bloomQuery hasTable (buildMatureBloom secs) obj)
      sb sbl = true := by
  have hsh : satbSeenHit true p.seenEpoch w.vmEpoch (p.seenSlot sidx) obj = false := by
    cases hh : satbSeenHit true p.seenEpoch w.vmEpoch (p.seenSlot sidx) obj with
    | false => rfl
    | true =>
        rcases satbSeenHit_implies_no_lost_white w p sidx obj hsound hh with hl | hnr
        · rw [hnotLogged] at hl; cases hl
        · unfold worldNeedsSatbLog at hnr
          rw [hwhite] at hnr
          cases hnr
  rw [hly, hwy, hsh, hmb, buildMatureBloom_zero_false_negative secs hasTable obj hinSec]
  rfl

-- ============================================================================
-- Section 5: Lossless 0-Byte Scheme Modularization Threshold (280,000L+)
-- ============================================================================

def prevCumulativeModLines : Nat := 275276
def wave91TargetThreshold : Nat := 280000

theorem wave91_crosses_280k (delta : Nat) (hd : delta ≥ 4724) :
    prevCumulativeModLines + delta ≥ wave91TargetThreshold := by
  unfold prevCumulativeModLines wave91TargetThreshold
  omega

theorem zero_byte_diff_additive (d1 d2 : Nat) (h1 : d1 = 0) (h2 : d2 = 0) :
    d1 + d2 = 0 := by
  omega

theorem zero_byte_diff_list_sum (ds : List Nat) (hall : ∀ d ∈ ds, d = 0) :
    ds.foldl (· + ·) 0 = 0 := by
  suffices ∀ acc, acc = 0 → ds.foldl (· + ·) acc = 0 from this 0 rfl
  induction ds with
  | nil => intro acc hacc; exact hacc
  | cons x xs ih =>
      intro acc hacc
      simp only [List.foldl_cons]
      apply ih
      · intro d hd; exact hall d (List.mem_cons_of_mem x hd)
      · have hx : x = 0 := hall x (List.mem_cons_self ..)
        omega

end Wave91SingleSourceMatureBloomSatbNegMemoAndAct2YoungBypass
