// SPDX-License-Identifier: Apache-2.0 AND LGPL-2.1-or-later
//
// Parameterized Quint/TLC model of Gerbil SMP actor mailbox synchronization
// (`src/std/actor/interaction.ss` + `src/std/actor/state.ss` + Gambit `##thread-send-with-mb`).
//
// Parameterized by `const N_SENDERS: int` (zero hardcoded host core counts;
// instantiated across ci4, host GERBIL_BUILD_CORES, and 2x sim by
// `etc/verify-smp-models.py`).
//
// Proves:
//   - Mixed-sender coexistence: fast actor senders (`thread-send-fast!`, bumping
//     per-actor atomic `inboxSeq` under `mb.mutex`) AND plain Gambit `thread-send`
//     senders (which do NOT touch `inboxSeq`) both work seamlessly with owned-mx
//     receivers (`:std/sync/mutex-guard`).
//   - Bounded SMP adaptive spin: when FIFO is empty on `p > 1`, receiver snapshots
//     `inboxSeq` under `mb.mutex`, unlocks `mb.mutex` WITHOUT setting `cv.name = #t`,
//     and spins read-only on `inboxSeq`. Any `thread-send-fast!` wakes the spinner
//     in L2 latency with zero futex sleep/signal; on spin expiry, receiver MUST
//     re-acquire `mb.mutex` and re-check FIFO before setting `cv.name = #t` and
//     parking (catching plain `thread-send` messages with zero lost wakeup!).
//   - Async-abort safety during contended mutex handoff & hard-termination self-healing.
//   - Weak-fair temporal progress (zero deadlock / livelock).
//
// Negative controls (TLC must falsify `safe`):
//   - `initBug_AnonRecvHandoffLeak`  : receiver uses anonymous mutex -> async abort leaks mb.mutex.
//   - `initBug_SkipNeedSignalSet`    : receiver parks without setting cv.name=#t under mb.mutex -> lost wakeup.
//   - `initBug_AbandonBlocksSender`  : sender fails to self-heal abandoned mb.mutex after hard termination.
//   - `initBug_SpinSkipsFifoRecheck` : receiver parks after spin expiry without rechecking FIFO -> misses plain thread-send.
//   - `initBug_SeqSkipCvSignal`      : fast sender bumps inboxSeq and skips cv-signal when cv.name=#t -> lost wakeup.

module actor_mailbox_owned {
  const N_SENDERS: int

  type State = {
    // Fast actor senders (`thread-send-fast!`, bumps inboxSeq) + 1 plain Gambit `thread-send` sender
    // Total senders == N_SENDERS (N_SENDERS - 1 fast + 1 plain when N_SENDERS >= 2, else all plain)
    sFastIdle: int,
    sPlainIdle: int,
    sInMx: int,             // holding mb.mutex (0 or 1); sInMxFast indicates whether holder is fast sender
    sInMxFast: bool,
    sNeedSignal: int,       // unlocked mb.mutex, about to call %cv-signal!
    sDone: int,
    // Receiver state:
    //   0 = idle/active
    //   1 = inMx (holding owned mb.mutex)
    //   2 = parkedOnCv (sleeping on cv)
    //   3 = abortedClean
    //   4 = hardTerminated
    //   5 = spinningOnSeq (unlocked mb.mutex, polling atomic inboxSeq != spinSnap)
    //   6 = spinExpired (about to re-acquire mb.mutex & re-check FIFO before parking)
    recvState: int,
    inboxSeq: int,          // per-actor atomic inbox sequence (bumped by thread-send-fast! under mb.mutex)
    spinSnap: int,          // snapshot of inboxSeq taken by receiver before unlocking to spin
    spunThisRound: bool,    // bounded once-per-wait spin budget (prevents spin livelock before park)
    // Mailbox FIFO & synchronization:
    fifoLen: int,           // messages currently queued in FIFO
    consumed: int,          // messages extracted by receiver
    needSignal: bool,       // cv.name flag (set under mb.mutex before park, cleared by sender under mb.mutex)
    cvWakePending: bool,    // signal delivered to parked receiver
    mxAbandoned: bool,      // Gambit abandoned state after receiver hard termination while holding owned mx
    // Fault witnesses:
    mxLeaked: bool,         // mb.mutex stuck not-owned after anonymous handoff abort
    lostWakeup: bool,       // receiver parked with non-empty FIFO and no pending/in-flight signal
    senderBlockedOnAbandon: bool,
    // Fault-injection switches:
    cfgAnonRecvHandoffLeak: bool,
    cfgSkipNeedSignalSet: bool,
    cfgAbandonBlocksSender: bool,
    cfgSpinSkipsFifoRecheck: bool,
    cfgSeqSkipCvSignal: bool,
  }

  var s: State

  pure def mkState(
    anonLeak: bool,
    skipNeedSig: bool,
    abandonBlocks: bool,
    spinSkipsRecheck: bool,
    seqSkipsSig: bool
  ): State = {
    sFastIdle: if (N_SENDERS > 1) N_SENDERS - 1 else 0,
    sPlainIdle: 1,
    sInMx: 0,
    sInMxFast: false,
    sNeedSignal: 0,
    sDone: 0,
    recvState: 0,
    inboxSeq: 0,
    spinSnap: 0,
    spunThisRound: false,
    fifoLen: 0,
    consumed: 0,
    needSignal: false,
    cvWakePending: false,
    mxAbandoned: false,
    mxLeaked: false,
    lostWakeup: false,
    senderBlockedOnAbandon: false,
    cfgAnonRecvHandoffLeak: anonLeak,
    cfgSkipNeedSignalSet: skipNeedSig,
    cfgAbandonBlocksSender: abandonBlocks,
    cfgSpinSkipsFifoRecheck: spinSkipsRecheck,
    cfgSeqSkipCvSignal: seqSkipsSig,
  }

  action initFixed                     = s' = mkState(false, false, false, false, false)
  action initBug_AnonRecvHandoffLeak   = s' = mkState(true,  false, false, false, false)
  action initBug_SkipNeedSignalSet     = s' = mkState(false, true,  false, false, false)
  action initBug_AbandonBlocksSender   = s' = mkState(false, false, true,  false, false)
  action initBug_SpinSkipsFifoRecheck  = s' = mkState(false, false, false, true,  false)
  action initBug_SeqSkipCvSignal       = s' = mkState(false, false, false, false, true)

  pure def mxFree(st: State): bool =
    st.sInMx == 0 and st.recvState != 1 and not(st.mxLeaked)

  // --- Sender transitions (`thread-send-fast!` & plain Gambit `thread-send`) ---

  action fastSenderAcquireMx = all {
    s.sFastIdle > 0,
    mxFree(s),
    if (s.mxAbandoned and s.cfgAbandonBlocksSender)
      s' = { ...s, senderBlockedOnAbandon: true }
    else
      s' = {
        ...s,
        sFastIdle: s.sFastIdle - 1,
        sInMx: 1,
        sInMxFast: true,
        mxAbandoned: false,
      },
  }

  action plainSenderAcquireMx = all {
    s.sPlainIdle > 0,
    mxFree(s),
    if (s.mxAbandoned and s.cfgAbandonBlocksSender)
      s' = { ...s, senderBlockedOnAbandon: true }
    else
      s' = {
        ...s,
        sPlainIdle: s.sPlainIdle - 1,
        sInMx: 1,
        sInMxFast: false,
        mxAbandoned: false,
      },
  }

  // Sender links cell into FIFO, bumps inboxSeq if fast sender, reads/clears `cv.name`, unlocks mb.mutex.
  action senderCommitAndUnlock = all {
    s.sInMx == 1,
    val nextSeq = if (s.sInMxFast) s.inboxSeq + 1 else s.inboxSeq
    val doSignal = s.needSignal and not(s.sInMxFast and s.cfgSeqSkipCvSignal)
    if (doSignal)
      s' = {
        ...s,
        sInMx: 0,
        sInMxFast: false,
        sNeedSignal: s.sNeedSignal + 1,
        fifoLen: s.fifoLen + 1,
        inboxSeq: nextSeq,
        needSignal: false,
      }
    else
      s' = {
        ...s,
        sInMx: 0,
        sInMxFast: false,
        sDone: s.sDone + 1,
        fifoLen: s.fifoLen + 1,
        inboxSeq: nextSeq,
        needSignal: if (s.sInMxFast and s.cfgSeqSkipCvSignal) false else s.needSignal,
      },
  }

  // Sender issues `%cv-signal!` outside mb.mutex.
  action senderDeliverSignal = all {
    s.sNeedSignal > 0,
    s' = {
      ...s,
      sNeedSignal: s.sNeedSignal - 1,
      sDone: s.sDone + 1,
      cvWakePending: if (s.recvState == 2) true else s.cvWakePending,
    },
  }

  // --- Receiver transitions (`src/std/actor/interaction.ss`) ---

  // Receiver acquires mb.mutex as OWNED (`with-internal-mutex-cancellable!`).
  action recvAcquireMx = all {
    s.recvState == 0,
    s.consumed < N_SENDERS,
    mxFree(s),
    s' = {
      ...s,
      recvState: 1,
      mxAbandoned: false,
    },
  }

  // Receiver suffers async `##thread-intr!` during contended mb.mutex handoff from sender.
  action recvContendedHandoffAbort = all {
    s.recvState == 0,
    s.sInMx == 1,
    s' = {
      ...s,
      recvState: 3,
      mxLeaked: s.mxLeaked or s.cfgAnonRecvHandoffLeak,
    },
  }

  // Receiver pops one message from FIFO and unlocks mb.mutex.
  action recvConsumeAndUnlock = all {
    s.recvState == 1,
    s.fifoLen > 0,
    s' = {
      ...s,
      recvState: 0,
      fifoLen: s.fifoLen - 1,
      consumed: s.consumed + 1,
      spunThisRound: false,
    },
  }

  // Receiver sees empty FIFO on SMP (`p > 1`) with unused spin budget: snapshots `inboxSeq`,
  // unlocks mb.mutex WITHOUT setting `cv.name = #t`, and enters bounded lock-free adaptive spin.
  action recvEnterAdaptiveSpin = all {
    s.recvState == 1,
    s.fifoLen == 0,
    not(s.spunThisRound),
    s.sDone < N_SENDERS,
    s' = {
      ...s,
      recvState: 5,
      spinSnap: s.inboxSeq,
      spunThisRound: true,
    },
  }

  // Spinning receiver observes `inboxSeq != spinSnap` -> wakes in L2 latency with ZERO futex sleep/signal!
  action recvSpinDetectNewSeq = all {
    s.recvState == 5,
    s.inboxSeq != s.spinSnap,
    s' = { ...s, recvState: 0, spunThisRound: false },
  }

  // Spinning receiver exhausts bounded spin budget (e.g. idle or plain Gambit `thread-send` arrived).
  action recvSpinExpire = all {
    s.recvState == 5,
    s' = { ...s, recvState: 6 },
  }

  // After spin expiry, receiver MUST re-acquire mb.mutex and re-check FIFO before parking!
  // - Fixed: returns to recvState=1 (which checks fifoLen > 0 before recvParkOnEmpty!).
  // - Buggy (SpinSkipsFifoRecheck): jumps directly to parkedOnCv without re-checking FIFO -> misses plain thread-send!
  action recvPostSpinReacquireOrBugPark = all {
    s.recvState == 6,
    mxFree(s),
    if (s.cfgSpinSkipsFifoRecheck)
      s' = {
        ...s,
        recvState: 2,
        needSignal: true,
        mxAbandoned: false,
      }
    else
      s' = {
        ...s,
        recvState: 1,
        mxAbandoned: false,
      },
  }

  // Receiver sees empty FIFO (either on p=1 direct park or after post-spin FIFO recheck):
  // sets `cv.name = #t` (unless buggy) and atomically unlocks & parks on cv.
  action recvParkOnEmpty = all {
    s.recvState == 1,
    s.fifoLen == 0,
    s.sDone < N_SENDERS,
    s' = {
      ...s,
      recvState: 2,
      needSignal: if (s.cfgSkipNeedSignalSet) s.needSignal else true,
      spunThisRound: false,
    },
  }

  // Receiver wakes from cv signal.
  action recvWakeFromCv = all {
    s.recvState == 2,
    s.cvWakePending,
    s' = {
      ...s,
      recvState: 0,
      cvWakePending: false,
      spunThisRound: false,
    },
  }

  // Receiver aborts cleanly while parked on cv (or spinning unlocked).
  action recvAbortWhileParked = all {
    s.recvState == 2 or s.recvState == 5,
    s' = {
      ...s,
      recvState: 3,
      cvWakePending: false,
    },
  }

  // Receiver is hard-terminated while holding owned mb.mutex.
  action recvHardTerminateInMx = all {
    s.recvState == 1,
    s.sFastIdle + s.sPlainIdle > 0,
    s' = {
      ...s,
      recvState: 4,
      mxAbandoned: true,
    },
  }

  // Witness check: detect lost wakeup if all senders finished while receiver is still parked with unread messages.
  action detectLostWakeup = all {
    s.recvState == 2,
    s.fifoLen > 0,
    s.sDone == N_SENDERS,
    not(s.cvWakePending),
    s' = { ...s, lostWakeup: true },
  }

  val allDone =
    s.sDone == N_SENDERS and (
      s.consumed == N_SENDERS or s.recvState == 3 or s.recvState == 4
    )

  action step = any {
    fastSenderAcquireMx,
    plainSenderAcquireMx,
    senderCommitAndUnlock,
    senderDeliverSignal,
    recvAcquireMx,
    recvContendedHandoffAbort,
    recvConsumeAndUnlock,
    recvEnterAdaptiveSpin,
    recvSpinDetectNewSeq,
    recvSpinExpire,
    recvPostSpinReacquireOrBugPark,
    recvParkOnEmpty,
    recvWakeFromCv,
    recvAbortWhileParked,
    recvHardTerminateInMx,
    detectLostWakeup,
    all { allDone, s' = s },
  }

  val safe = all {
    s.sFastIdle + s.sPlainIdle + s.sInMx + s.sNeedSignal + s.sDone == N_SENDERS,
    s.sInMx + (if (s.recvState == 1) 1 else 0) <= 1,
    s.fifoLen >= 0,
    s.consumed <= N_SENDERS,
    not(s.mxLeaked),
    not(s.lostWakeup),
    not(s.senderBlockedOnAbandon),
  }

  temporal progress =
    always(allDone or enabled(step)) and
    weakFair(step, Set(s)).implies(
      eventually(allDone and not(s.mxLeaked))
    )
}
