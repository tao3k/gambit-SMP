/-
  Program P14 / Stage M62: Machine-Checked Refinement Proofs for Zero-dup
  Refcounted Full-Duplex Stream Split (`fiber-tcp-split` / `fiber-unix-split`):
    - Exact refcount conservation (`refs = live(rd) + live(wr)`)
    - Zero premature close while either half remains open
    - Zero double-close (`osCloseCount ≤ 1`) and zero FD leak (`rdDone ∧ wrDone → osCloseCount = 1`)
    - Zero stale shutdown on OS-recycled FD (shutdown executes strictly before `fetch_sub(refs, 1)`)
-/

namespace FiberIoSplitRefcount

structure SplitState where
  refs         : Nat
  rdClosed     : Bool
  wrClosed     : Bool
  rdPhase      : Nat   -- 0=open, 1=cas_won, 2=shut_done, 3=ref_dropped
  wrPhase      : Nat   -- 0=open, 1=cas_won, 2=shut_done, 3=ref_dropped
  fdClosed     : Bool
  osFdOwner    : Nat   -- 1=this stream, 2=recycled S2
  osCloseCount : Nat
  osShutMask   : Nat
  staleOpHit   : Bool
  deriving DecidableEq, Repr

def liveBit (p : Nat) : Nat := if p = 3 then 0 else 1

def initSplit : SplitState :=
  { refs := 2, rdClosed := false, wrClosed := false,
    rdPhase := 0, wrPhase := 0, fdClosed := false,
    osFdOwner := 1, osCloseCount := 0, osShutMask := 0, staleOpHit := false }

def splitInv (st : SplitState) : Prop :=
  st.staleOpHit = false ∧
  st.rdPhase ≤ 3 ∧
  st.wrPhase ≤ 3 ∧
  st.refs = liveBit st.rdPhase + liveBit st.wrPhase ∧
  (st.rdPhase = 0 ↔ st.rdClosed = false) ∧
  (st.wrPhase = 0 ↔ st.wrClosed = false) ∧
  (st.refs > 0 → st.fdClosed = false ∧ st.osFdOwner = 1 ∧ st.osCloseCount = 0) ∧
  (st.refs = 0 → st.fdClosed = true ∧ st.osFdOwner = 2 ∧ st.osCloseCount = 1 ∧ st.osShutMask = 0)

def rdCloseCas (st : SplitState) : SplitState :=
  if st.rdPhase = 0 ∧ st.rdClosed = false then
    { st with rdClosed := true, rdPhase := 1 }
  else st

def rdShutdown (st : SplitState) : SplitState :=
  if st.rdPhase = 1 then
    if st.fdClosed = false then
      { st with
        rdPhase    := 2,
        staleOpHit := if st.osFdOwner = 1 then st.staleOpHit else true,
        osShutMask := if st.osShutMask = 0 ∨ st.osShutMask = 1 then 1 else 3 }
    else
      { st with rdPhase := 2 }
  else st

def rdDropRef (st : SplitState) : SplitState :=
  if st.rdPhase = 2 then
    if st.refs = 1 ∧ st.fdClosed = false then
      { st with rdPhase := 3, refs := 0, fdClosed := true, osFdOwner := 2,
                osCloseCount := st.osCloseCount + 1, osShutMask := 0 }
    else
      { st with rdPhase := 3, refs := st.refs - 1 }
  else st

def wrCloseCas (st : SplitState) : SplitState :=
  if st.wrPhase = 0 ∧ st.wrClosed = false then
    { st with wrClosed := true, wrPhase := 1 }
  else st

def wrShutdown (st : SplitState) : SplitState :=
  if st.wrPhase = 1 then
    if st.fdClosed = false then
      { st with
        wrPhase    := 2,
        staleOpHit := if st.osFdOwner = 1 then st.staleOpHit else true,
        osShutMask := if st.osShutMask = 0 ∨ st.osShutMask = 2 then 2 else 3 }
    else
      { st with wrPhase := 2 }
  else st

def wrDropRef (st : SplitState) : SplitState :=
  if st.wrPhase = 2 then
    if st.refs = 1 ∧ st.fdClosed = false then
      { st with wrPhase := 3, refs := 0, fdClosed := true, osFdOwner := 2,
                osCloseCount := st.osCloseCount + 1, osShutMask := 0 }
    else
      { st with wrPhase := 3, refs := st.refs - 1 }
  else st

theorem init_split_inv : splitInv initSplit := by
  unfold splitInv initSplit liveBit
  dsimp only
  refine ⟨rfl, by omega, by omega, rfl, ?_, ?_, ?_, ?_⟩
  · exact ⟨fun _ => rfl, fun _ => rfl⟩
  · exact ⟨fun _ => rfl, fun _ => rfl⟩
  · intro _; exact ⟨rfl, rfl, rfl⟩
  · intro h; omega

theorem rd_close_cas_preserves_inv (st : SplitState) (h : splitInv st) :
    splitInv (rdCloseCas st) := by
  rcases h with ⟨hNoHit, hRp, hWp, hRef, hRdIff, hWrIff, hPos, hZero⟩
  unfold rdCloseCas
  split
  · rename_i hc
    unfold splitInv
    dsimp only
    have hlive : liveBit 1 = liveBit st.rdPhase := by
      unfold liveBit; simp [hc.1]
    refine ⟨hNoHit, by omega, hWp, by rw [hlive]; exact hRef, ?_, hWrIff, hPos, hZero⟩
    exact ⟨fun h1 => by omega, fun h2 => by cases h2⟩
  · exact ⟨hNoHit, hRp, hWp, hRef, hRdIff, hWrIff, hPos, hZero⟩

theorem rd_shutdown_preserves_inv (st : SplitState) (h : splitInv st) :
    splitInv (rdShutdown st) := by
  rcases h with ⟨hNoHit, hRp, hWp, hRef, hRdIff, hWrIff, hPos, hZero⟩
  unfold rdShutdown
  split
  · rename_i hr1
    have hlive1 : liveBit st.rdPhase = 1 := by unfold liveBit; simp [hr1]
    have hrefs_pos : st.refs > 0 := by omega
    have hopen := hPos hrefs_pos
    split
    · unfold splitInv
      dsimp only
      have hlive2 : liveBit 2 = liveBit st.rdPhase := by unfold liveBit; simp [hr1]
      refine ⟨by rw [hopen.2.1]; simp only [↓reduceIte]; exact hNoHit, by omega, hWp,
              by rw [hlive2]; exact hRef, ?_, hWrIff, hPos, ?_⟩
      · exact ⟨fun h1 => by omega, fun hf => by
          have h0 := hRdIff.mpr hf; omega⟩
      · intro hz; omega
    · rename_i hcl
      exact False.elim (hcl hopen.1)
  · exact ⟨hNoHit, hRp, hWp, hRef, hRdIff, hWrIff, hPos, hZero⟩

theorem rd_drop_ref_preserves_inv (st : SplitState) (h : splitInv st) :
    splitInv (rdDropRef st) := by
  rcases h with ⟨hNoHit, hRp, hWp, hRef, hRdIff, hWrIff, hPos, hZero⟩
  unfold rdDropRef
  split
  · rename_i hr2
    have hlive2 : liveBit st.rdPhase = 1 := by unfold liveBit; simp [hr2]
    have hrefs_pos : st.refs > 0 := by omega
    have hopen := hPos hrefs_pos
    split
    · rename_i hlast
      have hlw : liveBit st.wrPhase = 0 := by omega
      unfold splitInv
      dsimp only
      refine ⟨hNoHit, by omega, hWp, ?_, ?_, hWrIff, ?_, ?_⟩
      · unfold liveBit at *; simp only [↓reduceIte]; omega
      · exact ⟨fun h1 => by omega, fun hf => by have h0 := hRdIff.mpr hf; omega⟩
      · intro hgt; omega
      · intro _; exact ⟨rfl, rfl, by omega, rfl⟩
    · rename_i hnotlast
      have hrefs_ge2 : st.refs ≥ 2 := by
        cases h1 : st.refs with
        | zero => omega
        | succ k =>
          cases k with
          | zero => exact False.elim (hnotlast ⟨h1, hopen.1⟩)
          | succ m => omega
      unfold splitInv
      dsimp only
      refine ⟨hNoHit, by omega, hWp, ?_, ?_, hWrIff, ?_, ?_⟩
      · unfold liveBit at *; simp only [↓reduceIte]; omega
      · exact ⟨fun h1 => by omega, fun hf => by have h0 := hRdIff.mpr hf; omega⟩
      · intro _; exact hopen
      · intro hz; omega
  · exact ⟨hNoHit, hRp, hWp, hRef, hRdIff, hWrIff, hPos, hZero⟩

theorem wr_close_cas_preserves_inv (st : SplitState) (h : splitInv st) :
    splitInv (wrCloseCas st) := by
  rcases h with ⟨hNoHit, hRp, hWp, hRef, hRdIff, hWrIff, hPos, hZero⟩
  unfold wrCloseCas
  split
  · rename_i hc
    unfold splitInv
    dsimp only
    have hlive : liveBit 1 = liveBit st.wrPhase := by
      unfold liveBit; simp [hc.1]
    refine ⟨hNoHit, hRp, by omega, by rw [hlive]; exact hRef, hRdIff, ?_, hPos, hZero⟩
    exact ⟨fun h1 => by omega, fun h2 => by cases h2⟩
  · exact ⟨hNoHit, hRp, hWp, hRef, hRdIff, hWrIff, hPos, hZero⟩

theorem wr_shutdown_preserves_inv (st : SplitState) (h : splitInv st) :
    splitInv (wrShutdown st) := by
  rcases h with ⟨hNoHit, hRp, hWp, hRef, hRdIff, hWrIff, hPos, hZero⟩
  unfold wrShutdown
  split
  · rename_i hw1
    have hlive1 : liveBit st.wrPhase = 1 := by unfold liveBit; simp [hw1]
    have hrefs_pos : st.refs > 0 := by omega
    have hopen := hPos hrefs_pos
    split
    · unfold splitInv
      dsimp only
      have hlive2 : liveBit 2 = liveBit st.wrPhase := by unfold liveBit; simp [hw1]
      refine ⟨by rw [hopen.2.1]; simp only [↓reduceIte]; exact hNoHit, hRp, by omega,
              by rw [hlive2]; exact hRef, hRdIff, ?_, hPos, ?_⟩
      · exact ⟨fun h1 => by omega, fun hf => by
          have h0 := hWrIff.mpr hf; omega⟩
      · intro hz; omega
    · rename_i hcl
      exact False.elim (hcl hopen.1)
  · exact ⟨hNoHit, hRp, hWp, hRef, hRdIff, hWrIff, hPos, hZero⟩

theorem wr_drop_ref_preserves_inv (st : SplitState) (h : splitInv st) :
    splitInv (wrDropRef st) := by
  rcases h with ⟨hNoHit, hRp, hWp, hRef, hRdIff, hWrIff, hPos, hZero⟩
  unfold wrDropRef
  split
  · rename_i hw2
    have hlive2 : liveBit st.wrPhase = 1 := by unfold liveBit; simp [hw2]
    have hrefs_pos : st.refs > 0 := by omega
    have hopen := hPos hrefs_pos
    split
    · rename_i hlast
      have hlr : liveBit st.rdPhase = 0 := by omega
      unfold splitInv
      dsimp only
      refine ⟨hNoHit, hRp, by omega, ?_, hRdIff, ?_, ?_, ?_⟩
      · unfold liveBit at *; simp only [↓reduceIte]; omega
      · exact ⟨fun h1 => by omega, fun hf => by have h0 := hWrIff.mpr hf; omega⟩
      · intro hgt; omega
      · intro _; exact ⟨rfl, rfl, by omega, rfl⟩
    · rename_i hnotlast
      have hrefs_ge2 : st.refs ≥ 2 := by
        cases h1 : st.refs with
        | zero => omega
        | succ k =>
          cases k with
          | zero => exact False.elim (hnotlast ⟨h1, hopen.1⟩)
          | succ m => omega
      unfold splitInv
      dsimp only
      refine ⟨hNoHit, hRp, by omega, ?_, hRdIff, ?_, ?_, ?_⟩
      · unfold liveBit at *; simp only [↓reduceIte]; omega
      · exact ⟨fun h1 => by omega, fun hf => by have h0 := hWrIff.mpr hf; omega⟩
      · intro _; exact hopen
      · intro hz; omega
  · exact ⟨hNoHit, hRp, hWp, hRef, hRdIff, hWrIff, hPos, hZero⟩

theorem no_premature_close_while_reader_open (st : SplitState)
    (h : splitInv st) (hr : st.rdClosed = false) :
    st.fdClosed = false ∧ st.osFdOwner = 1 ∧ st.osCloseCount = 0 := by
  rcases h with ⟨_, _, _, hRef, hRdIff, _, hPos, _⟩
  have hr0 := hRdIff.mpr hr
  have hlive : liveBit st.rdPhase = 1 := by unfold liveBit; simp [hr0]
  exact hPos (by omega)

theorem both_halves_done_closes_once (st : SplitState)
    (h : splitInv st) (hr : st.rdPhase = 3) (hw : st.wrPhase = 3) :
    st.fdClosed = true ∧ st.osCloseCount = 1 := by
  rcases h with ⟨_, _, _, hRef, _, _, _, hZero⟩
  have hrz : st.refs = 0 := by
    rw [hRef, hr, hw]; rfl
  have hz := hZero hrz
  exact ⟨hz.1, hz.2.2.1⟩

end FiberIoSplitRefcount
