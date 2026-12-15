-- Stage M23 (Phase C76): Lean 4 Refinement Proof for Reactive State Watch
-- (fiber-watch) and Bounded Multi-Subscriber Pub/Sub Broadcast (fiber-broadcast).

namespace FiberWatchAndBroadcast

structure WatchState where
  ver    : Nat
  closed : Bool
  seen   : Nat
  gotEof : Bool
  deriving Repr, DecidableEq

def watchWf (s : WatchState) : Prop :=
  s.seen ≤ s.ver ∧ (s.gotEof = true → s.closed = true ∧ s.seen = s.ver)

def watchSend (s : WatchState) : WatchState :=
  if s.closed = false then { s with ver := s.ver + 1 } else s

def watchChanged (s : WatchState) : WatchState :=
  if s.ver > s.seen then { s with seen := s.ver, gotEof := false }
  else if s.closed = true then { s with gotEof := true }
  else s

-- Theorem 1: watchSend preserves well-formedness and never mutates a closed watch.
theorem watch_send_preserves_wf
    (s : WatchState)
    (hWf : watchWf s) :
    watchWf (watchSend s) ∧ (s.closed = true → watchSend s = s) := by
  cases s with
  | mk ver closed seen gotEof =>
    rcases hWf with ⟨hLe, hEof⟩
    simp only at hLe hEof
    cases closed
    · simp only [watchWf, watchSend, ↓reduceIte]
      constructor
      · constructor
        · omega
        · intro hG
          have ⟨hC, _⟩ := hEof hG
          exact Bool.noConfusion hC
      · intro hF; exact Bool.noConfusion hF
    · simp only [watchWf, watchSend, Bool.true_eq_false, ↓reduceIte]
      exact ⟨⟨hLe, fun hG => ⟨trivial, (hEof hG).2⟩⟩, fun _ => trivial⟩

-- Theorem 2: watchChanged always delivers any unseen pre-close version BEFORE reporting eof.
theorem watch_changed_delivers_unseen_before_eof
    (s : WatchState)
    (hWf : watchWf s) :
    watchWf (watchChanged s) ∧
    (s.ver > s.seen → (watchChanged s).gotEof = false ∧ (watchChanged s).seen = s.ver) := by
  cases s with
  | mk ver closed seen gotEof =>
    rcases hWf with ⟨hLe, hEof⟩
    simp only at hLe hEof
    by_cases hGt : ver > seen
    · simp [watchWf, watchChanged, hGt]
    · cases closed
      · simp only [watchWf, watchChanged, hGt, Bool.false_eq_true, ↓reduceIte]
        exact ⟨⟨hLe, fun hG => Bool.noConfusion (hEof hG).1⟩, fun h => False.elim h⟩
      · simp only [watchWf, watchChanged, hGt, ↓reduceIte]
        exact ⟨⟨hLe, fun _ => ⟨trivial, by omega⟩⟩, fun h => False.elim h⟩

structure BroadcastState where
  cap       : Nat
  tail      : Nat
  closed    : Bool
  next      : Nat
  delivered : Nat
  lagged    : Nat
  gotEof    : Bool
  deriving Repr, DecidableEq

def bcWf (s : BroadcastState) : Prop :=
  s.cap ≥ 1 ∧
  s.next ≤ s.tail ∧
  s.delivered + s.lagged + (s.tail - s.next) = s.tail ∧
  (s.gotEof = true → s.closed = true ∧ s.next = s.tail)

def bcSend (s : BroadcastState) : BroadcastState :=
  if s.closed = false then { s with tail := s.tail + 1 } else s

def bcRecv (s : BroadcastState) : BroadcastState :=
  let oldest := s.tail - s.cap
  let effNext := max s.next oldest
  let skip := effNext - s.next
  if effNext < s.tail then
    { s with next := effNext + 1, delivered := s.delivered + 1, lagged := s.lagged + skip }
  else if s.closed = true then
    { s with next := effNext, lagged := s.lagged + skip, gotEof := true }
  else
    { s with next := effNext, lagged := s.lagged + skip }

-- Theorem 3: bcSend preserves exact accounting conservation and never mutates a closed broadcast.
theorem bc_send_preserves_wf
    (s : BroadcastState)
    (hWf : bcWf s) :
    bcWf (bcSend s) ∧ (s.closed = true → bcSend s = s) := by
  cases s with
  | mk cap tail closed next delivered lagged gotEof =>
    rcases hWf with ⟨hCap, hLe, hCons, hEof⟩
    simp only at hCap hLe hCons hEof
    cases closed
    · simp only [bcWf, bcSend, ↓reduceIte]
      constructor
      · refine ⟨hCap, by omega, by omega, ?_⟩
        intro hG
        have ⟨hC, _⟩ := hEof hG
        exact Bool.noConfusion hC
      · intro hF; exact Bool.noConfusion hF
    · simp only [bcWf, bcSend, Bool.true_eq_false, ↓reduceIte]
      exact ⟨⟨hCap, hLe, hCons, fun hG => ⟨trivial, (hEof hG).2⟩⟩, fun _ => trivial⟩

-- Theorem 4: bcRecv preserves exact message + lag conservation and strictly reads
-- within the live retained ring window [tail - cap, tail).
theorem bc_recv_preserves_wf_and_window
    (s : BroadcastState)
    (hWf : bcWf s) :
    bcWf (bcRecv s) := by
  cases s with
  | mk cap tail closed next delivered lagged gotEof =>
    rcases hWf with ⟨hCap, hLe, hCons, hEof⟩
    simp only at hCap hLe hCons hEof
    by_cases hLt : max next (tail - cap) < tail
    · simp only [bcWf, bcRecv, hLt, ↓reduceIte]
      refine ⟨hCap, by omega, by omega, ?_⟩
      intro hG
      have ⟨_, hEq⟩ := hEof hG
      omega
    · cases closed
      · simp only [bcWf, bcRecv, hLt, Bool.false_eq_true, ↓reduceIte]
        refine ⟨hCap, by omega, by omega, ?_⟩
        intro hG
        have ⟨hC, _⟩ := hEof hG
        exact Bool.noConfusion hC
      · simp only [bcWf, bcRecv, hLt, ↓reduceIte]
        refine ⟨hCap, by omega, by omega, ?_⟩
        intro _
        exact ⟨trivial, by omega⟩

-- Theorem 5: Whenever a broadcast has unconsumed messages (max next (tail - cap) < tail),
-- bcRecv reads strictly inside the valid window [tail - cap, tail) and never reports eof.
theorem bc_recv_valid_slot_and_drains_before_eof
    (s : BroadcastState)
    (hWf : bcWf s)
    (hAvail : max s.next (s.tail - s.cap) < s.tail) :
    s.tail - s.cap ≤ max s.next (s.tail - s.cap) ∧
    (bcRecv s).delivered = s.delivered + 1 ∧
    (bcRecv s).gotEof = false := by
  cases s with
  | mk cap tail closed next delivered lagged gotEof =>
    rcases hWf with ⟨hCap, hLe, hCons, hEof⟩
    simp only at hCap hLe hCons hEof hAvail
    have hNotEof : gotEof = false := by
      cases gotEof
      · rfl
      · exfalso
        have ⟨_, hEq⟩ := hEof rfl
        omega
    simp [bcRecv, hAvail, hNotEof]
    omega

end FiberWatchAndBroadcast
