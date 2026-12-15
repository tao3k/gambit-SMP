// SPDX-License-Identifier: Apache-2.0 AND LGPL-2.1-or-later
//
// Parameterized Quint/TLC model of Gerbil SMP striped RWLock (`src/std/sync/rwlock.ss`).
//
// Parameterized by `const N_READERS: int` and `const N_WRITERS: int` (zero hardcoded
// host core counts; instantiated across ci4, host GERBIL_BUILD_CORES, and 2x sim
// by `etc/verify-smp-models.py`).
//
// Proves:
//   - Mutual exclusion: an active writer never overlaps with any holding reader or second writer.
//   - 3-bit `cells[0]` lock-free uncontended write fast path (`CAS 0 -> 1` / `1 -> 0`) with
//     bit 0 = writer_active (single source of truth), bit 1 = writer_waiting, bit 2 = reader_waiting.
//   - Dekker SeqCst read-lock fast-path safety (rollback when write-state != 0).
//   - Writer-priority handoff without reader sneak-in (set active bit BEFORE clearing waiting bit).
//   - Writer-abort wakeup forwarding: asynchronously aborting a woken writer when other writers
//     remain queued forwards the wcv signal instead of stranding writers and readers permanently.
//   - Lazy `sync` CAS installation (`%rwlock-ensure-sync!`): uncontended sockets/files
//     allocate zero mutex/condvar; every slow-path waiter installs `sync` via CAS strictly
//     BEFORE publishing bit 1 (`writeWaitingBit`) or bit 2 (`readerWaitingBit`), guaranteeing
//     any fast-path unlocker observing a waiting bit sees non-null `sync`.
//   - Weak-fair temporal progress (zero deadlock / livelock).
//
// Negative controls (TLC must falsify `safe`):
//   - `initBug_WriterAbortNoForward`      : aborted woken writer fails to forward wcv signal.
//   - `initBug_SkipDekkerRollback`        : fast reader skips write-state check/rollback.
//   - `initBug_ClearWaitingBeforeActive`  : handoff clears bit 1 before setting bit 0.
//   - `initBug_AnonMxHandoffLeak`         : async abort during contended anonymous-mx handoff leaks mx.
//   - `initBug_ClearHeldBoxBeforeUnlock`  : clearing held-box before contended mx lock leaks writerHeld.
//   - `initBug_InverseUnlockBeforeHandler`: inverse `do-with-rwlock` unlocks before handler -> double-unlock stripe drift.
//   - `initBug_FastWriteIgnoresReaderWaitBit`: fast writer unlock ignores bit 2 -> strands parked readers.
//   - `initBug_SlowWriteChecksWriterFieldNotBit0`: slow writer checks rw.writer==#f instead of bit 0 -> dual writers.
//   - `initBug_PublishBitBeforeSync`      : slow waiter publishes bit 1/2 before installing lazy `sync` -> null sync wake!
//   - `initBug_FastUnlockSkipSyncWake`    : fast unlocker sees waiting bit but skips `sync` acquire & wake -> stranded waiter!

module rwlock_striped_abort {
  const N_READERS: int
  const N_WRITERS: int

  type State = {
    writeActiveBit: bool,     // cells[0] bit 0 (single source of truth for writer ownership)
    writeWaitingBit: bool,    // cells[0] bit 1 (<==> writersWaiting > 0)
    readerWaitingBit: bool,   // cells[0] bit 2 (<==> readersWaiting > 0)
    syncReady: bool,          // lazy CAS-installed #(mx rcv wcv); false on fresh uncontended RWLock
    writerHeld: bool,         // rw.writer != #f (diagnostic metadata, published after bit 0)
    // Readers (sum == N_READERS):
    rIdle: int,
    rSpeculated: int,         // passed relaxed cells[0]==0 pre-check, stripe NOT yet incremented
    rFastChecking: int,       // SeqCst fetch-add(+1) done, about to run SeqCst cells[0]==0 check
    rHolding: int,            // inside read critical section
    rRelinquished: int,       // temporarily released read lock inside `with-read-lock-released`
    rParked: int,             // sleeping on rw.rcv
    rDone: int,
    rInverseUsed: int,        // bounded to 1 inverse release-reacquire cycle for finite TLC progress
    // Writers (sum == N_WRITERS):
    wIdle: int,
    wFastClaimed: int,        // succeeded lock-free CAS(0 -> 1), checking stripes / publishing writer
    wParked: int,             // sleeping on rw.wcv (counted in writersWaiting)
    wWoken: int,              // signaled on rw.wcv, about to re-enter loop (still in writersWaiting)
    wHolding: int,            // inside write critical section (0 or 1)
    wDone: int,
    // Waiter queues & pending wakeups:
    writersWaiting: int,
    readersWaiting: int,
    wSignals: int,            // pending single-writer wcv signals
    rWakePending: bool,       // broadcast pending for rParked
    // Liveness / internal-mutex / inverse-scope fault witnesses:
    strandedWriter: bool,
    strandedReader: bool,
    mxLeaked: bool,
    stripeDrift: bool,
    syncNullWake: bool,
    // Fault-injection switches:
    cfgWriterAbortNoForward: bool,
    cfgSkipDekkerRollback: bool,
    cfgClearWaitBeforeActive: bool,
    cfgAnonMxHandoffLeak: bool,
    cfgClearHeldBoxBeforeUnlock: bool,
    cfgInverseUnlockBeforeHandler: bool,
    cfgFastWriteIgnoresReaderWaitBit: bool,
    cfgSlowWriteChecksWriterFieldNotBit0: bool,
    cfgPublishBitBeforeSync: bool,
    cfgFastUnlockSkipSyncWake: bool,
  }

  var s: State

  pure def mkState(
    noFwd: bool,
    skipDekker: bool,
    badHandoff: bool,
    anonMxLeak: bool,
    earlyClearHeld: bool,
    badInverse: bool,
    ignoreRWaitBit: bool,
    checkWriterField: bool,
    pubBitBeforeSync: bool,
    skipSyncWake: bool
  ): State = {
    writeActiveBit: false,
    writeWaitingBit: false,
    readerWaitingBit: false,
    syncReady: false,
    writerHeld: false,
    rIdle: N_READERS,
    rSpeculated: 0,
    rFastChecking: 0,
    rHolding: 0,
    rRelinquished: 0,
    rParked: 0,
    rDone: 0,
    rInverseUsed: 0,
    wIdle: N_WRITERS,
    wFastClaimed: 0,
    wParked: 0,
    wWoken: 0,
    wHolding: 0,
    wDone: 0,
    writersWaiting: 0,
    readersWaiting: 0,
    wSignals: 0,
    rWakePending: false,
    strandedWriter: false,
    strandedReader: false,
    mxLeaked: false,
    stripeDrift: false,
    syncNullWake: false,
    cfgWriterAbortNoForward: noFwd,
    cfgSkipDekkerRollback: skipDekker,
    cfgClearWaitBeforeActive: badHandoff,
    cfgAnonMxHandoffLeak: anonMxLeak,
    cfgClearHeldBoxBeforeUnlock: earlyClearHeld,
    cfgInverseUnlockBeforeHandler: badInverse,
    cfgFastWriteIgnoresReaderWaitBit: ignoreRWaitBit,
    cfgSlowWriteChecksWriterFieldNotBit0: checkWriterField,
    cfgPublishBitBeforeSync: pubBitBeforeSync,
    cfgFastUnlockSkipSyncWake: skipSyncWake,
  }

  action initFixed                                = s' = mkState(false, false, false, false, false, false, false, false, false, false)
  action initBug_WriterAbortNoForward             = s' = mkState(true,  false, false, false, false, false, false, false, false, false)
  action initBug_SkipDekkerRollback               = s' = mkState(false, true,  false, false, false, false, false, false, false, false)
  action initBug_ClearWaitingBeforeActive         = s' = mkState(false, false, true,  false, false, false, false, false, false, false)
  action initBug_AnonMxHandoffLeak                = s' = mkState(false, false, false, true,  false, false, false, false, false, false)
  action initBug_ClearHeldBoxBeforeUnlock         = s' = mkState(false, false, false, false, true,  false, false, false, false, false)
  action initBug_InverseUnlockBeforeHandler       = s' = mkState(false, false, false, false, false, true,  false, false, false, false)
  action initBug_FastWriteIgnoresReaderWaitBit    = s' = mkState(false, false, false, false, false, false, true,  false, false, false)
  action initBug_SlowWriteChecksWriterFieldNotBit0 = s' = mkState(false, false, false, false, false, false, false, true,  false, false)
  action initBug_PublishBitBeforeSync             = s' = mkState(false, false, false, false, false, false, false, false, true,  false)
  action initBug_FastUnlockSkipSyncWake           = s' = mkState(false, false, false, false, false, false, false, false, false, true)

  pure def activeStripes(st: State): int = st.rFastChecking + st.rHolding

  // --- Reader transitions ---

  // Fast-path reader passes relaxed cells[0] == 0 pre-check (before stripe increment).
  action readerFastSpeculate = all {
    s.rIdle > 0,
    not(s.writeActiveBit),
    not(s.writeWaitingBit),
    not(s.readerWaitingBit),
    s' = { ...s, rIdle: s.rIdle - 1, rSpeculated: s.rSpeculated + 1 },
  }

  // Fast-path reader executes SeqCst fetch-add(+1) on its stripe.
  action readerFastIncStripe = all {
    s.rSpeculated > 0,
    s' = { ...s, rSpeculated: s.rSpeculated - 1, rFastChecking: s.rFastChecking + 1 },
  }

  // Fast-path reader finishes SeqCst Dekker check of cells[0].
  action readerFastFinish = all {
    s.rFastChecking > 0,
    if (s.cfgSkipDekkerRollback or (not(s.writeActiveBit) and not(s.writeWaitingBit) and not(s.readerWaitingBit)))
      s' = { ...s, rFastChecking: s.rFastChecking - 1, rHolding: s.rHolding + 1 }
    else
      // Contended: roll back stripe, wake writer if stripes hit 0, install lazy sync, and park setting bit 2.
      s' = {
        ...s,
        rFastChecking: s.rFastChecking - 1,
        rParked: s.rParked + 1,
        readersWaiting: s.readersWaiting + 1,
        readerWaitingBit: true,
        syncReady: if (s.cfgPublishBitBeforeSync) s.syncReady else true,
        syncNullWake: s.syncNullWake or (s.writersWaiting > 0 and not(s.syncReady)),
        wSignals: if (activeStripes(s) - 1 == 0 and s.writersWaiting > 0 and s.wSignals < s.wParked)
                    s.wSignals + 1 else s.wSignals,
      },
  }

  // Slow-path reader installs lazy sync via CAS, acquires rw.mx, sets bit 2 (readerWaitingBit) with SeqCst, then tests bits 0..1.
  action readerSlowPark = all {
    s.rIdle > 0,
    s.writeActiveBit or s.writeWaitingBit,
    s' = {
      ...s,
      rIdle: s.rIdle - 1,
      rParked: s.rParked + 1,
      readersWaiting: s.readersWaiting + 1,
      readerWaitingBit: true,
      syncReady: if (s.cfgPublishBitBeforeSync) s.syncReady else true,
    },
  }

  // Broadcast wakes a parked reader when bits 0..1 == 0; clears bit 2 when readersWaiting hits 0.
  action readerWakeAndAcquire = all {
    s.rParked > 0,
    s.rWakePending,
    not(s.writeActiveBit),
    not(s.writeWaitingBit),
    s' = {
      ...s,
      rParked: s.rParked - 1,
      readersWaiting: s.readersWaiting - 1,
      readerWaitingBit: (s.readersWaiting - 1 > 0),
      rHolding: s.rHolding + 1,
      rWakePending: if (s.rParked - 1 > 0) true else false,
    },
  }

  // Reader temporarily releases read lock inside `with-read-lock-released` (e.g. socket I/O wait).
  action readerInverseRelease = all {
    s.rHolding > 0,
    s.rInverseUsed == 0,
    s' = {
      ...s,
      rHolding: s.rHolding - 1,
      rRelinquished: s.rRelinquished + 1,
      rInverseUsed: 1,
      wSignals: if (activeStripes(s) - 1 == 0 and s.writersWaiting > 0 and s.wSignals < s.wParked)
                  s.wSignals + 1 else s.wSignals,
    },
  }

  // Inverse-scope reader reacquires via fast path when cells[0] == 0.
  action readerInverseReacquireFast = all {
    s.rRelinquished > 0,
    not(s.writeActiveBit),
    not(s.writeWaitingBit),
    not(s.readerWaitingBit),
    s' = {
      ...s,
      rRelinquished: s.rRelinquished - 1,
      rHolding: s.rHolding + 1,
    },
  }

  // Inverse-scope reader parks on rcv when write-state != 0, installing lazy sync before publishing bit 2.
  action readerInverseReacquirePark = all {
    s.rRelinquished > 0,
    s.writeActiveBit or s.writeWaitingBit or s.readerWaitingBit,
    s' = {
      ...s,
      rRelinquished: s.rRelinquished - 1,
      rParked: s.rParked + 1,
      readersWaiting: s.readersWaiting + 1,
      readerWaitingBit: true,
      syncReady: if (s.cfgPublishBitBeforeSync) s.syncReady else true,
    },
  }

  // Bug witness: old `do-with-rwlock` unlocked BEFORE installing handler -> double-unlock stripe drift.
  action readerInverseAbortBeforeHandler = all {
    s.rRelinquished > 0,
    s.cfgInverseUnlockBeforeHandler,
    s' = {
      ...s,
      rRelinquished: s.rRelinquished - 1,
      rDone: s.rDone + 1,
      stripeDrift: true,
    },
  }

  // Reader unlocks stripe and wakes a queued writer via lazy sync if total stripes hit 0.
  action readerUnlock = all {
    s.rHolding > 0,
    if (s.cfgFastUnlockSkipSyncWake and activeStripes(s) - 1 == 0 and s.writersWaiting > 0)
      s' = {
        ...s,
        rHolding: s.rHolding - 1,
        rDone: s.rDone + 1,
        strandedWriter: (s.wSignals == 0 and s.wParked > 0),
      }
    else
      s' = {
        ...s,
        rHolding: s.rHolding - 1,
        rDone: s.rDone + 1,
        syncNullWake: s.syncNullWake or (s.writeWaitingBit and not(s.syncReady)),
        wSignals: if (activeStripes(s) - 1 == 0 and s.writersWaiting > 0 and s.wSignals < s.wParked)
                    s.wSignals + 1 else s.wSignals,
      },
  }

  // --- Writer transitions ---

  // Lock-free uncontended write-lock fast path step 1: SeqCst CAS(cells[0], 0 -> 1).
  // Succeeds ONLY when bit 0 == 0, bit 1 == 0, AND bit 2 == 0.
  action writerFastClaim = all {
    s.wIdle > 0,
    not(s.writeActiveBit),
    not(s.writeWaitingBit),
    not(s.readerWaitingBit),
    s' = {
      ...s,
      wIdle: s.wIdle - 1,
      wFastClaimed: s.wFastClaimed + 1,
      writeActiveBit: true,
    },
  }

  // Lock-free write-lock fast path step 2: check sum-stripes == 0.
  // If 0 -> complete acquisition (set rw.writer = self).
  // If >0 -> roll back bit 0 (1 -> 0, or under rw.mx waking any waiter that set bit 1/2), then slow park.
  action writerFastFinish = all {
    s.wFastClaimed > 0,
    if (activeStripes(s) == 0)
      s' = {
        ...s,
        wFastClaimed: s.wFastClaimed - 1,
        wHolding: s.wHolding + 1,
        writerHeld: true,
      }
    else
      s' = {
        ...s,
        wFastClaimed: s.wFastClaimed - 1,
        writeActiveBit: false,
        wParked: s.wParked + 1,
        writersWaiting: s.writersWaiting + 1,
        writeWaitingBit: true,
        syncReady: if (s.cfgPublishBitBeforeSync) s.syncReady else true,
      },
  }

  // Slow-path writer enters `%rwlock-write-lock-slow!` when fast-path CAS(0 -> 1) failed
  // solely due to `readerWaitingBit` (bits 0..1 == 0 and activeStripes == 0): acquires
  // immediately under rw.mx without parking on rw.wcv!
  action writerSlowImmediateAcquire = all {
    s.wIdle > 0,
    s.readerWaitingBit,
    not(s.writeActiveBit),
    not(s.writeWaitingBit),
    activeStripes(s) == 0,
    s' = {
      ...s,
      wIdle: s.wIdle - 1,
      wHolding: s.wHolding + 1,
      writerHeld: true,
      writeActiveBit: true,
      syncReady: true,
    },
  }

  // Contended writer installs lazy sync via CAS, registers on rw.wcv, and publishes bit 1 (writeWaitingBit)
  // ONLY when the lock is genuinely busy (active writer, queued writer, or active reader stripes).
  action writerSlowPark = all {
    s.wIdle > 0,
    s.writeActiveBit or s.writeWaitingBit or activeStripes(s) > 0,
    s' = {
      ...s,
      wIdle: s.wIdle - 1,
      wParked: s.wParked + 1,
      writersWaiting: s.writersWaiting + 1,
      writeWaitingBit: true,
      syncReady: if (s.cfgPublishBitBeforeSync) s.syncReady else true,
    },
  }

  // Deliver wcv signal to one parked writer.
  action writerDeliverWake = all {
    s.wParked > 0,
    s.wSignals > 0,
    s' = {
      ...s,
      wParked: s.wParked - 1,
      wWoken: s.wWoken + 1,
      wSignals: s.wSignals - 1,
    },
  }

  // Slow-path woken (or freshly registered) writer acquires once bit 0 == 0 & all reader stripes == 0.
  // Bug `cfgSlowWriteChecksWriterFieldNotBit0`: checking `not(writerHeld)` instead of `not(writeActiveBit)`
  // allows a slow writer to enter concurrently with a `wFastClaimed` fast-path writer!
  action writerWokenAcquire = all {
    s.wWoken > 0,
    if (s.cfgSlowWriteChecksWriterFieldNotBit0) not(s.writerHeld) else not(s.writeActiveBit),
    activeStripes(s) == 0,
    if (s.cfgClearWaitBeforeActive and s.writersWaiting == 1 and s.rIdle > 0)
      s' = {
        ...s,
        wWoken: s.wWoken - 1,
        writersWaiting: 0,
        wHolding: s.wHolding + 1,
        writerHeld: true,
        writeActiveBit: true,
        writeWaitingBit: false,
        rIdle: s.rIdle - 1,
        rHolding: s.rHolding + 1,
      }
    else
      s' = {
        ...s,
        wWoken: s.wWoken - 1,
        writersWaiting: s.writersWaiting - 1,
        wHolding: s.wHolding + 1,
        writerHeld: true,
        writeActiveBit: true,
        writeWaitingBit: if (s.writersWaiting - 1 > 0) true else false,
      },
  }

  // Slow-path writer checks lock immediately on registration when bit 0 == 0 (buggy variant checks !writerHeld).
  action writerSlowImmediateBugAcquire = all {
    s.cfgSlowWriteChecksWriterFieldNotBit0,
    s.wIdle > 0,
    s.wFastClaimed > 0,
    not(s.writerHeld),
    activeStripes(s) == 0,
    s' = {
      ...s,
      wIdle: s.wIdle - 1,
      wHolding: s.wHolding + 1,
      writerHeld: true,
      writeActiveBit: true,
    },
  }

  // Woken writer re-parks if lock is still busy.
  action writerWokenRepark = all {
    s.wWoken > 0,
    s.writeActiveBit or activeStripes(s) > 0,
    s' = { ...s, wWoken: s.wWoken - 1, wParked: s.wParked + 1 },
  }

  // Async abort of a woken writer inside `%rwlock-write-lock-slow!` unwind-protect.
  action writerWokenAbort = all {
    s.wWoken > 0,
    if (s.writersWaiting - 1 == 0)
      s' = {
        ...s,
        wWoken: s.wWoken - 1,
        wDone: s.wDone + 1,
        writersWaiting: 0,
        writeWaitingBit: false,
        rWakePending: if (not(s.writeActiveBit) and s.rParked > 0) true else s.rWakePending,
      }
    else if (not(s.writeActiveBit) and activeStripes(s) == 0) (
      if (s.cfgWriterAbortNoForward)
        s' = {
          ...s,
          wWoken: s.wWoken - 1,
          wDone: s.wDone + 1,
          writersWaiting: s.writersWaiting - 1,
          strandedWriter: (s.wSignals == 0 and s.wWoken == 1 and s.wParked > 0),
        }
      else
        s' = {
          ...s,
          wWoken: s.wWoken - 1,
          wDone: s.wDone + 1,
          writersWaiting: s.writersWaiting - 1,
          wSignals: if (s.wSignals < s.wParked) s.wSignals + 1 else s.wSignals,
        }
    ) else
      s' = {
        ...s,
        wWoken: s.wWoken - 1,
        wDone: s.wDone + 1,
        writersWaiting: s.writersWaiting - 1,
      },
  }

  // Async abort while contending on internal rw.mx during entry/handoff.
  action writerMxHandoffAbort = all {
    s.wIdle > 0,
    s.writeActiveBit or s.writeWaitingBit or activeStripes(s) > 0,
    s' = {
      ...s,
      wIdle: s.wIdle - 1,
      wDone: s.wDone + 1,
      mxLeaked: s.mxLeaked or s.cfgAnonMxHandoffLeak,
    },
  }

  // Writer unlocks:
  //   - Fast path (`not(writeWaitingBit) and not(readerWaitingBit)`): lock-free CAS(1 -> 0).
  //   - Slow path (`writeWaitingBit or readerWaitingBit`): clears bit 0 under rw.mx and wakes wcv/rcv.
  //   - Bug `cfgFastWriteIgnoresReaderWaitBit`: ignores bit 2 during fast unlock -> skips rcv broadcast -> strands rParked!
  action writerUnlock = all {
    s.wHolding >= 1,
    s.writerHeld,
    if (s.cfgClearHeldBoxBeforeUnlock and (s.writersWaiting > 0 or s.readersWaiting > 0))
      s' = {
        ...s,
        wHolding: s.wHolding - 1,
        wDone: s.wDone + 1,
      }
    else if (s.cfgFastWriteIgnoresReaderWaitBit and not(s.writeWaitingBit) and s.readerWaitingBit)
      s' = {
        ...s,
        wHolding: s.wHolding - 1,
        wDone: s.wDone + 1,
        writerHeld: false,
        writeActiveBit: false,
        strandedReader: (s.rParked > 0 and not(s.rWakePending)),
      }
    else
      s' = {
        ...s,
        wHolding: s.wHolding - 1,
        wDone: s.wDone + 1,
        writerHeld: false,
        writeActiveBit: false,
        syncNullWake: s.syncNullWake or ((s.writeWaitingBit or s.readerWaitingBit) and not(s.syncReady)),
        wSignals: if (s.writersWaiting > 0 and s.wSignals < s.wParked) s.wSignals + 1 else s.wSignals,
        rWakePending: if (s.writersWaiting == 0 and s.rParked > 0) true else s.rWakePending,
      },
  }

  val allDone = s.rDone == N_READERS and s.wDone == N_WRITERS

  action step = any {
    readerFastSpeculate,
    readerFastIncStripe,
    readerFastFinish,
    readerSlowPark,
    readerWakeAndAcquire,
    readerInverseRelease,
    readerInverseReacquireFast,
    readerInverseReacquirePark,
    readerInverseAbortBeforeHandler,
    readerUnlock,
    writerFastClaim,
    writerFastFinish,
    writerSlowImmediateAcquire,
    writerSlowPark,
    writerSlowImmediateBugAcquire,
    writerMxHandoffAbort,
    writerDeliverWake,
    writerWokenAcquire,
    writerWokenRepark,
    writerWokenAbort,
    writerUnlock,
    all { allDone, s' = s },
  }

  val mutualExclusion = all {
    s.wHolding <= 1,
    s.wFastClaimed + s.wHolding <= 1,
    s.writerHeld implies (s.rHolding == 0),
    (s.wHolding == 1) == s.writerHeld,
    s.writeActiveBit == (s.wFastClaimed + s.wHolding > 0),
  }

  val accountingExact = all {
    s.rIdle + s.rSpeculated + s.rFastChecking + s.rHolding + s.rRelinquished + s.rParked + s.rDone == N_READERS,
    s.wIdle + s.wFastClaimed + s.wParked + s.wWoken + s.wHolding + s.wDone == N_WRITERS,
    s.writersWaiting == s.wParked + s.wWoken,
    s.readersWaiting == s.rParked,
    s.writeWaitingBit == (s.writersWaiting > 0),
    s.readerWaitingBit == (s.readersWaiting > 0),
  }

  val noStrandedWriter = not(s.strandedWriter)
  val noStrandedReader = not(s.strandedReader)
  val noMxLeak = not(s.mxLeaked)
  val noStripeDrift = not(s.stripeDrift)
  val noSyncNullWake = not(s.syncNullWake)
  val syncBeforeWaitingBit = (s.writeWaitingBit or s.readerWaitingBit) implies s.syncReady

  val safe = all {
    mutualExclusion,
    accountingExact,
    noStrandedWriter,
    noStrandedReader,
    noMxLeak,
    noStripeDrift,
    noSyncNullWake,
    syncBeforeWaitingBit,
  }

  temporal progress =
    always(allDone or enabled(step)) and
    weakFair(step, Set(s)).implies(
      eventually(allDone and not(s.writerHeld) and not(s.writeActiveBit) and s.writersWaiting == 0 and s.readersWaiting == 0)
    )
}
