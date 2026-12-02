// SPDX-License-Identifier: Apache-2.0 AND LGPL-2.1-or-later
//
// Parameterized Quint/TLC model of Gerbil SMP FileIO / OSDevice concurrent
// read/write/seek vs close, OS FD-reuse ABA protection, and buffer-slice bounds
// (`src/std/io/file.ss`, `src/std/os/device.ss`, `src/std/os/socket.ss`).
//
// Parameterized by `const N_IO: int` and `const N_CLOSERS: int`
// (zero hardcoded host core counts; instantiated across ci4, host
// GERBIL_BUILD_CORES, and 2x sim by `etc/verify-smp-models.py`).
//
// Proves:
//   - Zero POSIX FD-reuse ABA corruption: `FileIO` holds `self.lock` (`RWLock`)
//     read-lock across `do-check-device-*` + `read`/`write`/`lseek` syscalls,
//     and `Closer-close` holds `self.lock` write-lock around `device-close`,
//     so OS `close(fd)` + kernel FD recycling can NEVER occur while a syscall
//     is in flight on that `fd`.
//   - Zero `dev.raw = #f` dereference: on `EAGAIN`, `{read InputFileIO}` /
//     `{write OutputFileIO}` snapshot `ioc` from `dev.raw` WHILE STILL HOLDING
//     the read-lock, before `do-with-rwlock` releases read-lock across `##wait-for-io!`.
//   - Zero double OS `close(fd)`: atomic `dev.dir` CAS + `dev.raw` swap guarantees
//     at most one closer calls `close-port`.
//   - Zero raw-syscall C buffer OOB: `check-device-buffer-range!` validates
//     `0 <= start <= end <= len` before entering `__read`/`__write`/`__send`/`__recv`.
//   - Weak-fair progress (`eventually(allDone)`).
//
// Negative controls (TLC must falsify `safe`):
//   - `initBug_UnlockedSyscallFdReuseAba` : `FileIO` drops read-lock around syscall
//                                           -> closer closes FD, OS recycles FD (`fdGen`
//                                           increments), in-flight syscall corrupts new FD!
//   - `initBug_ReadRawAfterUnlock`        : snapshots `ioc` after releasing read-lock
//                                           -> concurrent close sets `dev.raw = #f`!
//   - `initBug_CloseWithoutWriteLock`     : closer bypasses `do-with-write-lock` while
//                                           read syscall is in flight -> FD-reuse ABA!
//   - `initBug_UncheckedSliceBounds`      : omits `check-device-buffer-range!` -> C OOB!

module file_device_close_aba {
  const N_IO: int
  const N_CLOSERS: int

  type State = {
    // OS kernel FD + OSDevice state
    dirOpen: bool,
    rawPresent: bool,
    fdOpen: bool,
    fdGen: int,              // 1 = our FileDevice's fd; >= 2 = recycled by OS to unrelated fd!
    closeCount: int,
    // FileIO.lock RWLock state
    rwReaders: int,
    rwWriter: bool,
    // I/O worker states (sum == N_IO):
    wIdle: int,
    wReadLocked: int,        // holds FileIO.lock read-lock
    wInSyscallLocked: int,   // executing read/write/seek syscall on fdGen==1 under read-lock
    wCheckedUnlocked: int,   // ONLY reachable in cfgUnlockedSyscall (checked dirOpen without lock!)
    wUnlockedPreRaw: int,    // ONLY reachable in cfgReadRawAfterUnlock
    wWaitingIo: int,         // released read-lock after snapshotting ioc, parked in ##wait-for-io!
    wWokenReacq: int,        // woken from ##wait-for-io!, needs to reacquire read-lock
    wReadAfterWait: int,     // re-acquired read-lock after wait; completes or observes closed
    wDone: int,
    // Closer states (sum == N_CLOSERS):
    cIdle: int,
    cWriteLocked: int,       // holds FileIO.lock write-lock
    cUnlockedClose: int,     // ONLY reachable in cfgCloseNoWriteLock
    cDone: int,
    // Fault witnesses:
    fdReuseAba: bool,
    rawNullDeref: bool,
    oobSliceAccess: bool,
    doubleClose: bool,
    // Fault-injection switches:
    cfgUnlockedSyscall: bool,
    cfgReadRawAfterUnlock: bool,
    cfgCloseNoWriteLock: bool,
    cfgUncheckedSlice: bool,
  }

  var s: State

  pure def mkState(
    unlockedSyscall: bool,
    readRawAfterUnlock: bool,
    closeNoWriteLock: bool,
    uncheckedSlice: bool
  ): State = {
    dirOpen: true,
    rawPresent: true,
    fdOpen: true,
    fdGen: 1,
    closeCount: 0,
    rwReaders: 0,
    rwWriter: false,
    wIdle: N_IO,
    wReadLocked: 0,
    wInSyscallLocked: 0,
    wCheckedUnlocked: 0,
    wUnlockedPreRaw: 0,
    wWaitingIo: 0,
    wWokenReacq: 0,
    wReadAfterWait: 0,
    wDone: 0,
    cIdle: N_CLOSERS,
    cWriteLocked: 0,
    cUnlockedClose: 0,
    cDone: 0,
    fdReuseAba: false,
    rawNullDeref: false,
    oobSliceAccess: false,
    doubleClose: false,
    cfgUnlockedSyscall: unlockedSyscall,
    cfgReadRawAfterUnlock: readRawAfterUnlock,
    cfgCloseNoWriteLock: closeNoWriteLock,
    cfgUncheckedSlice: uncheckedSlice,
  }

  action initFixed                         = s' = mkState(false, false, false, false)
  action initBug_UnlockedSyscallFdReuseAba = s' = mkState(true,  false, false, false)
  action initBug_ReadRawAfterUnlock        = s' = mkState(false, true,  false, false)
  action initBug_CloseWithoutWriteLock     = s' = mkState(false, false, true,  false)
  action initBug_UncheckedSliceBounds      = s' = mkState(false, false, false, true)

  // I/O worker begins `Reader-read` / `Writer-write` / `Seeker-seek`.
  // Fixed: acquires `FileIO.lock` read-lock and validates slice bounds first.
  action workerEnter = all {
    s.wIdle > 0,
    if (s.cfgUnlockedSyscall)
      // Bug: checks `dirOpen` WITHOUT holding `FileIO.lock` read-lock!
      if (s.dirOpen)
        s' = { ...s, wIdle: s.wIdle - 1, wCheckedUnlocked: s.wCheckedUnlocked + 1 }
      else
        s' = { ...s, wIdle: s.wIdle - 1, wDone: s.wDone + 1 }
    else
      all {
        not(s.rwWriter),
        s' = {
          ...s,
          wIdle: s.wIdle - 1,
          wReadLocked: s.wReadLocked + 1,
          rwReaders: s.rwReaders + 1,
        },
      },
  }

  // Worker with invalid slice range:
  // Fixed `check-device-buffer-range!` raises ContractViolation before syscall.
  // Bug (`cfgUncheckedSlice`): enters C syscall with OOB slice!
  action workerBadSliceCheck = all {
    s.wReadLocked > 0,
    s.dirOpen,
    s' = {
      ...s,
      wReadLocked: s.wReadLocked - 1,
      wDone: s.wDone + 1,
      rwReaders: s.rwReaders - 1,
      oobSliceAccess: s.oobSliceAccess or s.cfgUncheckedSlice,
    },
  }

  // Worker enters raw OS `read`/`write`/`lseek` syscall under `FileIO.lock` read-lock.
  action workerStartSyscallLocked = all {
    s.wReadLocked > 0,
    if (s.dirOpen)
      s' = { ...s, wReadLocked: s.wReadLocked - 1, wInSyscallLocked: s.wInSyscallLocked + 1 }
    else
      // Device already closed -> raises io-closed cleanly and releases read-lock.
      s' = {
        ...s,
        wReadLocked: s.wReadLocked - 1,
        wDone: s.wDone + 1,
        rwReaders: s.rwReaders - 1,
      },
  }

  // Locked syscall completes: checks whether OS FD generation was recycled while in flight!
  action workerFinishSyscallLocked = all {
    s.wInSyscallLocked > 0,
    val aba = (not(s.fdOpen) or s.fdGen != 1)
    s' = {
      ...s,
      wInSyscallLocked: s.wInSyscallLocked - 1,
      wDone: s.wDone + 1,
      rwReaders: s.rwReaders - 1,
      fdReuseAba: s.fdReuseAba or aba,
    },
  }

  // Buggy unlocked worker executes `read(dev.fd, ...)` after earlier `do-check-device-open`:
  // if closer closed FD and OS recycled it (`fdGen != 1`), FD-reuse ABA occurs!
  action workerBugExecUnlockedSyscall = all {
    s.wCheckedUnlocked > 0,
    val aba = (not(s.fdOpen) or s.fdGen != 1)
    s' = {
      ...s,
      wCheckedUnlocked: s.wCheckedUnlocked - 1,
      wDone: s.wDone + 1,
      fdReuseAba: s.fdReuseAba or aba,
    },
  }

  // Locked syscall returned EAGAIN -> prepare to park in `##wait-for-io!`.
  // Fixed: snapshots `ioc` from `dev.raw` BEFORE `do-with-rwlock` releases read-lock.
  // Bug (`cfgReadRawAfterUnlock`): releases read-lock FIRST, then derefs `dev.raw`!
  action workerStartWaitIo = all {
    s.wInSyscallLocked > 0,
    s.dirOpen,
    s.rawPresent,
    if (s.cfgReadRawAfterUnlock)
      s' = {
        ...s,
        wInSyscallLocked: s.wInSyscallLocked - 1,
        wUnlockedPreRaw: s.wUnlockedPreRaw + 1,
        rwReaders: s.rwReaders - 1,
      }
    else
      s' = {
        ...s,
        wInSyscallLocked: s.wInSyscallLocked - 1,
        wWaitingIo: s.wWaitingIo + 1,
        rwReaders: s.rwReaders - 1,
      },
  }

  // Buggy path (`cfgReadRawAfterUnlock`): reads `dev.raw` after releasing read-lock!
  action workerBugReadRawUnlocked = all {
    s.wUnlockedPreRaw > 0,
    if (not(s.rawPresent))
      s' = { ...s, wUnlockedPreRaw: s.wUnlockedPreRaw - 1, wDone: s.wDone + 1, rawNullDeref: true }
    else
      s' = { ...s, wUnlockedPreRaw: s.wUnlockedPreRaw - 1, wWaitingIo: s.wWaitingIo + 1 },
  }

  // Waiter wakes from `##wait-for-io!` (either I/O ready or device-close broadcast / STAGE_CLOSED).
  action workerWakeFromWaitIo = all {
    s.wWaitingIo > 0,
    s' = { ...s, wWaitingIo: s.wWaitingIo - 1, wWokenReacq: s.wWokenReacq + 1 },
  }

  // Woken waiter re-acquires `FileIO.lock` read-lock (`do-with-rwlock` exit) and re-checks state.
  action workerReacquireReadLock = all {
    s.wWokenReacq > 0,
    not(s.rwWriter),
    s' = {
      ...s,
      wWokenReacq: s.wWokenReacq - 1,
      wReadAfterWait: s.wReadAfterWait + 1,
      rwReaders: s.rwReaders + 1,
    },
  }

  // Post-wait retry under read-lock: observes closed device cleanly or completes I/O syscall
  // (verifying FD generation has not been recycled while holding read-lock).
  action workerFinishAfterWait = all {
    s.wReadAfterWait > 0,
    val aba = s.dirOpen and (not(s.fdOpen) or s.fdGen != 1)
    s' = {
      ...s,
      wReadAfterWait: s.wReadAfterWait - 1,
      wDone: s.wDone + 1,
      rwReaders: s.rwReaders - 1,
      fdReuseAba: s.fdReuseAba or aba,
    },
  }

  // Closer begins `Closer-close`.
  // Fixed: acquires `FileIO.lock` write-lock (`do-with-write-lock`).
  // Bug (`cfgCloseNoWriteLock`): bypasses write-lock and calls `device-close` directly!
  action closerEnter = all {
    s.cIdle > 0,
    if (s.cfgCloseNoWriteLock)
      s' = { ...s, cIdle: s.cIdle - 1, cUnlockedClose: s.cUnlockedClose + 1 }
    else
      all {
        not(s.rwWriter),
        s.rwReaders == 0,
        s' = { ...s, cIdle: s.cIdle - 1, cWriteLocked: s.cWriteLocked + 1, rwWriter: true },
      },
  }

  // Locked closer executes atomic `device-close` and releases write-lock.
  action closerExecWriteLocked = all {
    s.cWriteLocked > 0,
    val claimed = s.dirOpen and s.rawPresent
    val nextCloseCount = if (claimed) s.closeCount + 1 else s.closeCount
    s' = {
      ...s,
      dirOpen: false,
      rawPresent: false,
      fdOpen: false,
      closeCount: nextCloseCount,
      doubleClose: s.doubleClose or (nextCloseCount > 1),
      cWriteLocked: s.cWriteLocked - 1,
      cDone: s.cDone + 1,
      rwWriter: false,
    },
  }

  // Buggy unlocked closer executes `device-close` without write-lock!
  action closerBugExecUnlocked = all {
    s.cUnlockedClose > 0,
    val claimed = s.dirOpen and s.rawPresent
    val nextCloseCount = if (claimed) s.closeCount + 1 else s.closeCount
    s' = {
      ...s,
      dirOpen: false,
      rawPresent: false,
      fdOpen: false,
      closeCount: nextCloseCount,
      doubleClose: s.doubleClose or (nextCloseCount > 1),
      cUnlockedClose: s.cUnlockedClose - 1,
      cDone: s.cDone + 1,
    },
  }

  // Unrelated OS thread opens a new file/pipe/socket right after `close(fd)` and
  // kernel immediately recycles the exact same integer fd (`fdGen`: 1 -> 2)!
  action osRecycleClosedFd = all {
    not(s.fdOpen),
    s.fdGen == 1,
    s' = { ...s, fdGen: 2 },
  }

  val allDone = (
    s.wDone == N_IO
    and s.cDone == N_CLOSERS
    and s.rwReaders == 0
    and not(s.rwWriter)
  )

  action stutter = all {
    allDone,
    s' = s,
  }

  action step = any {
    workerEnter,
    workerBadSliceCheck,
    workerStartSyscallLocked,
    workerFinishSyscallLocked,
    workerBugExecUnlockedSyscall,
    workerStartWaitIo,
    workerBugReadRawUnlocked,
    workerWakeFromWaitIo,
    workerReacquireReadLock,
    workerFinishAfterWait,
    closerEnter,
    closerExecWriteLocked,
    closerBugExecUnlocked,
    osRecycleClosedFd,
    stutter,
  }

  val safe = and {
    not(s.fdReuseAba),
    not(s.rawNullDeref),
    not(s.oobSliceAccess),
    not(s.doubleClose),
    s.closeCount <= 1,
    // RWLock mutual exclusion
    not(s.rwWriter and s.rwReaders > 0),
    s.rwReaders >= 0,
    s.rwReaders == (s.wReadLocked + s.wInSyscallLocked + s.wReadAfterWait),
    // Exact worker & closer conservation
    (s.wIdle + s.wReadLocked + s.wInSyscallLocked + s.wCheckedUnlocked + s.wUnlockedPreRaw + s.wWaitingIo + s.wWokenReacq + s.wReadAfterWait + s.wDone) == N_IO,
    (s.cIdle + s.cWriteLocked + s.cUnlockedClose + s.cDone) == N_CLOSERS,
  }

  temporal progress =
    always(allDone or enabled(step))
      and weakFair(step, Set(s)).implies(eventually(allDone))
}
