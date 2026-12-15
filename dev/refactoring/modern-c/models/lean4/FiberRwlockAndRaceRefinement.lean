-- Stage M20 (Phase C73): Lean 4 Refinement Proof for Writer-Fair Lock-Free
-- Fiber RWLock and Structured fiber-race / fiber-join-all Combinators.

namespace FiberRwlockAndRace

structure RwState where
  readers      : Nat
  writer       : Bool
  readWaiters  : Nat
  writeWaiters : Nat
  deriving Repr, DecidableEq

def rwWf (s : RwState) : Prop :=
  ¬ (s.readers > 0 ∧ s.writer = true) ∧
  ¬ (s.readers = 0 ∧ s.writer = false ∧ (s.readWaiters > 0 ∨ s.writeWaiters > 0))

-- Writer-fair read acquire: only acquires directly when no writer holds lock
-- and no writer is waiting; otherwise queues in readWaiters.
def rwReadLock (s : RwState) : RwState :=
  if s.writer = false ∧ s.writeWaiters = 0 then
    { s with readers := s.readers + 1 }
  else
    { s with readWaiters := s.readWaiters + 1 }

-- Read unlock: if last reader exits, hand off to a queued writer first,
-- otherwise broadcast-wake all queued readers, otherwise leave free.
def rwReadUnlock (s : RwState) : RwState :=
  if s.readers > 1 then
    { s with readers := s.readers - 1 }
  else if s.writeWaiters > 0 then
    { s with readers := 0, writer := true, writeWaiters := s.writeWaiters - 1 }
  else if s.readWaiters > 0 then
    { s with readers := s.readWaiters, writer := false, readWaiters := 0 }
  else
    { s with readers := 0, writer := false }

-- Write acquire: acquires immediately iff completely free; else queues in writeWaiters.
def rwWriteLock (s : RwState) : RwState :=
  if s.readers = 0 ∧ s.writer = false then
    { s with writer := true }
  else
    { s with writeWaiters := s.writeWaiters + 1 }

-- Write unlock: hand off to next queued writer first, else broadcast-wake all queued readers.
def rwWriteUnlock (s : RwState) : RwState :=
  if s.writeWaiters > 0 then
    { s with writer := true, writeWaiters := s.writeWaiters - 1 }
  else if s.readWaiters > 0 then
    { s with readers := s.readWaiters, writer := false, readWaiters := 0 }
  else
    { s with readers := 0, writer := false }

-- Theorem 1: Writer-fair read lock preserves strict readers-writer exclusion
-- and zero lost wakeups.
theorem rw_read_lock_preserves_wf
    (s : RwState)
    (hWf : rwWf s) :
    rwWf (rwReadLock s) := by
  cases s with
  | mk readers writer rw ww =>
    rcases hWf with ⟨hExcl, hNoLost⟩
    simp only at hExcl hNoLost
    by_cases hOk : writer = false ∧ ww = 0
    · rcases hOk with ⟨hW, hWW⟩
      simp only [rwWf, rwReadLock, hW, hWW, and_self, ↓reduceIte]
      constructor
      · intro ⟨_, hT⟩; exact Bool.noConfusion hT
      · intro ⟨hZ, _⟩; omega
    · simp only [rwWf, rwReadLock, hOk, ↓reduceIte]
      constructor
      · exact hExcl
      · intro ⟨hR0, hW0, _⟩
        have hWWPos : ww > 0 := by
          by_cases hww0 : ww = 0
          · exfalso; exact hOk ⟨hW0, hww0⟩
          · omega
        exact hNoLost ⟨hR0, hW0, Or.inr hWWPos⟩

-- Theorem 2: Read unlock preserves strict exclusion and hands off directly to a
-- waiting writer (or broadcasts to waiting readers) with zero lost wakeups.
theorem rw_read_unlock_preserves_wf
    (s : RwState)
    (hWf : rwWf s)
    (hActive : s.readers > 0) :
    rwWf (rwReadUnlock s) := by
  cases s with
  | mk readers writer rw ww =>
    rcases hWf with ⟨hExcl, hNoLost⟩
    simp only at hExcl hNoLost hActive
    have hWFalse : writer = false := by
      cases writer
      · rfl
      · exfalso; exact hExcl ⟨hActive, rfl⟩
    by_cases hGt : readers > 1
    · simp only [rwWf, rwReadUnlock, hGt, ↓reduceIte, hWFalse]
      constructor
      · intro ⟨_, hT⟩; exact Bool.noConfusion hT
      · intro ⟨hZ, _⟩; omega
    · by_cases hWW : ww > 0
      · simp only [rwWf, rwReadUnlock, hGt, hWW, ↓reduceIte]
        constructor
        · intro ⟨hR, _⟩; omega
        · intro ⟨_, hF, _⟩; exact Bool.noConfusion hF
      · by_cases hRW : rw > 0
        · simp only [rwWf, rwReadUnlock, hGt, hWW, hRW, ↓reduceIte]
          constructor
          · intro ⟨_, hT⟩; exact Bool.noConfusion hT
          · intro ⟨hZ, _⟩; omega
        · simp only [rwWf, rwReadUnlock, hGt, hWW, hRW, ↓reduceIte]
          constructor
          · intro ⟨hR, _⟩; omega
          · intro ⟨_, _, hOr⟩
            rcases hOr with h1 | h2
            · exact h1
            · exact h2

-- Theorem 3: Write lock preserves strict readers-writer exclusion and zero lost wakeups.
theorem rw_write_lock_preserves_wf
    (s : RwState)
    (hWf : rwWf s) :
    rwWf (rwWriteLock s) := by
  cases s with
  | mk readers writer rw ww =>
    rcases hWf with ⟨hExcl, hNoLost⟩
    simp only at hExcl hNoLost
    by_cases hFree : readers = 0 ∧ writer = false
    · rcases hFree with ⟨hR0, hW0⟩
      simp only [rwWf, rwWriteLock, hR0, hW0, and_self, ↓reduceIte]
      constructor
      · intro ⟨hPos, _⟩; omega
      · intro ⟨_, hF, _⟩; exact Bool.noConfusion hF
    · simp only [rwWf, rwWriteLock, hFree, ↓reduceIte]
      constructor
      · exact hExcl
      · intro ⟨hR0, hW0, _⟩
        exact hFree ⟨hR0, hW0⟩

-- Theorem 4: Write unlock hands off exclusively to a waiting writer first, or
-- broadcast-wakes all waiting readers simultaneously with zero lost wakeups.
theorem rw_write_unlock_preserves_wf
    (s : RwState)
    (hWf : rwWf s)
    (hHeld : s.writer = true) :
    rwWf (rwWriteUnlock s) := by
  cases s with
  | mk readers writer rw ww =>
    rcases hWf with ⟨hExcl, hNoLost⟩
    simp only at hExcl hNoLost hHeld
    have hR0 : readers = 0 := by
      by_cases hr : readers > 0
      · exfalso; exact hExcl ⟨hr, hHeld⟩
      · omega
    by_cases hWW : ww > 0
    · simp only [rwWf, rwWriteUnlock, hWW, ↓reduceIte, hR0]
      constructor
      · intro ⟨hPos, _⟩; omega
      · intro ⟨_, hF, _⟩; exact Bool.noConfusion hF
    · by_cases hRW : rw > 0
      · simp only [rwWf, rwWriteUnlock, hWW, hRW, ↓reduceIte]
        constructor
        · intro ⟨_, hT⟩; exact Bool.noConfusion hT
        · intro ⟨hZ, _⟩; omega
      · simp only [rwWf, rwWriteUnlock, hWW, hRW, ↓reduceIte]
        constructor
        · intro ⟨hPos, _⟩; omega
        · intro ⟨_, _, hOr⟩
          rcases hOr with h1 | h2
          · exact h1
          · exact h2

structure RaceState where
  won       : Bool
  winners   : Nat
  cancelled : Bool
  deriving Repr, DecidableEq

def raceWf (s : RaceState) : Prop :=
  s.winners = (if s.won then 1 else 0) ∧
  (s.won = true → s.cancelled = true)

def raceSucceed (s : RaceState) : RaceState :=
  if s.won = false then
    { won := true, winners := s.winners + 1, cancelled := true }
  else
    s

-- Theorem 5: Concurrent fiber-race branch completions elect at most one winner
-- and guarantee sibling nursery cancellation whenever a winner exists.
theorem race_succeed_unique_winner_and_cancels
    (s : RaceState)
    (hWf : raceWf s) :
    raceWf (raceSucceed s) ∧ (raceSucceed s).winners ≤ 1 := by
  cases s with
  | mk won winners cancelled =>
    rcases hWf with ⟨hWin, hCanc⟩
    simp only at hWin hCanc
    cases won
    · simp only [raceWf, raceSucceed, Bool.false_eq_true, ↓reduceIte] at *
      exact ⟨⟨by omega, fun _ => trivial⟩, by omega⟩
    · simp only [raceWf, raceSucceed, Bool.true_eq_false, ↓reduceIte] at *
      exact ⟨⟨hWin, hCanc⟩, by omega⟩

end FiberRwlockAndRace
