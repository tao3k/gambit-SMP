// Parameterized Quint model of full-duplex direction-serialized WebSocket I/O
// and two-phase socket-first close with buffer-cache ownership draining in
// `src/std/net/websocket/socket.ss`.
//
// Proves:
//   1. Direction-serialized `send-mx` / `recv-mx` prevents concurrent frame
//      interleaving while keeping full-duplex send + recv concurrent.
//   2. Atomic CAS on `closed?` ensures single-winner teardown (zero double-close
//      and zero duplicate `buffer-cache.put!` recycling).
//   3. Two-phase close (`sock.close` FIRST outside `recv-mx`/`send-mx`, THEN
//      acquire `recv-mx` to close `reader` and `send-mx` to close `writer`)
//      prevents BOTH buffer-cache use-after-recycle AND AB-BA deadlock against
//      a peer-blocked `recv`.
//   4. Rechecking `closed?` INSIDE `send-mx` / `recv-mx` eliminates post-close
//      TOCTOU use-after-recycle on `reader`/`writer` buffers.
//   5. Weak-fair progress: every sender, receiver, and closer terminates cleanly.

module websocket_io_close_lifecycle {
  const N_SENDERS: int
  const N_RECEIVERS: int
  const N_CLOSERS: int

  pure val SENDERS = 1.to(N_SENDERS)
  pure val RECEIVERS = 1.to(N_RECEIVERS)
  pure val CLOSERS = 1.to(N_CLOSERS)

  // Shared WebSocket state
  var closedFlag: bool             // atomic `closed?` slot
  var sockOpen: bool               // underlying `self.sock` open
  var sendMxOwner: int             // 0 = free, >0 = sender id, <0 = -closer id
  var recvMxOwner: int             // 0 = free, >0 = receiver id, <0 = -closer id

  // BIO buffer-cache lifecycle: "live" -> "recycled" -> "reborrowed"
  var writerBufState: str
  var readerBufState: str

  var sockCloseCount: int
  var readerCloseCount: int
  var writerCloseCount: int

  // Per-worker states
  // sender:   "idle" | "checked_unlocked" | "locked" | "io_active" | "done"
  // receiver: "idle" | "checked_unlocked" | "locked" | "io_active" | "done"
  // closer:   "idle" | "claimed" | "sock_closed" | "closing_recv" | "recv_closed" | "closing_send" | "done"
  var senderState: int -> str
  var receiverState: int -> str
  var closerState: int -> str

  // Fault-injection flags (all false in initFixed)
  var bugCloseBufsWithoutLock: bool
  var bugCheckClosedBeforeLock: bool
  var bugNoSendLock: bool
  var bugLockBeforeCloseSock: bool
  var bugNonAtomicClose: bool

  // Safety violation latches
  var useAfterRecycleObserved: bool
  var frameInterleaveObserved: bool
  var deadlockInversionObserved: bool
  var doubleCloseObserved: bool

  action initWith(
    bCloseBufsWithoutLock: bool,
    bCheckClosedBeforeLock: bool,
    bNoSendLock: bool,
    bLockBeforeCloseSock: bool,
    bNonAtomicClose: bool
  ): bool = all {
    closedFlag' = false,
    sockOpen' = true,
    sendMxOwner' = 0,
    recvMxOwner' = 0,
    writerBufState' = "live",
    readerBufState' = "live",
    sockCloseCount' = 0,
    readerCloseCount' = 0,
    writerCloseCount' = 0,
    senderState' = SENDERS.mapBy(_ => "idle"),
    receiverState' = RECEIVERS.mapBy(_ => "idle"),
    closerState' = CLOSERS.mapBy(_ => "idle"),
    bugCloseBufsWithoutLock' = bCloseBufsWithoutLock,
    bugCheckClosedBeforeLock' = bCheckClosedBeforeLock,
    bugNoSendLock' = bNoSendLock,
    bugLockBeforeCloseSock' = bLockBeforeCloseSock,
    bugNonAtomicClose' = bNonAtomicClose,
    useAfterRecycleObserved' = false,
    frameInterleaveObserved' = false,
    deadlockInversionObserved' = false,
    doubleCloseObserved' = false,
  }

  action initFixed = initWith(false, false, false, false, false)

  // Negative control 1: closing reader/writer without acquiring recv-mx/send-mx -> UAF
  action initBug_CloseBufsWithoutLock = initWith(true, false, false, false, false)

  // Negative control 2: checking closed? BEFORE acquiring send-mx/recv-mx -> TOCTOU UAF
  action initBug_CheckClosedBeforeLock = initWith(false, true, false, false, false)

  // Negative control 3: pre-M19 unsynchronized send -> concurrent frame interleaving
  action initBug_NoSendLock = initWith(false, false, true, false, false)

  // Negative control 4: acquiring recv-mx BEFORE closing sock -> AB-BA deadlock vs blocked recv
  action initBug_LockBeforeCloseSockDeadlock = initWith(false, false, false, true, false)

  // Negative control 5: pre-M19 non-atomic closed? -> double close / double buffer-cache.put!
  action initBug_NonAtomicCloseDoubleRecycle = initWith(false, false, false, false, true)

  // ---------------- Senders ----------------

  // Buggy TOCTOU path: sender checks closedFlag BEFORE acquiring send-mx
  action senderCheckUnlocked(s: int): bool = {
    val nextSt = if (closedFlag) "done" else "checked_unlocked"
    all {
      bugCheckClosedBeforeLock,
      not(bugNoSendLock),
      senderState.get(s) == "idle",
      senderState' = senderState.set(s, nextSt),
      closedFlag' = closedFlag,
      sockOpen' = sockOpen,
      sendMxOwner' = sendMxOwner,
      recvMxOwner' = recvMxOwner,
      writerBufState' = writerBufState,
      readerBufState' = readerBufState,
      sockCloseCount' = sockCloseCount,
      readerCloseCount' = readerCloseCount,
      writerCloseCount' = writerCloseCount,
      receiverState' = receiverState,
      closerState' = closerState,
      bugCloseBufsWithoutLock' = bugCloseBufsWithoutLock,
      bugCheckClosedBeforeLock' = bugCheckClosedBeforeLock,
      bugNoSendLock' = bugNoSendLock,
      bugLockBeforeCloseSock' = bugLockBeforeCloseSock,
      bugNonAtomicClose' = bugNonAtomicClose,
      useAfterRecycleObserved' = useAfterRecycleObserved,
      frameInterleaveObserved' = frameInterleaveObserved,
      deadlockInversionObserved' = deadlockInversionObserved,
      doubleCloseObserved' = doubleCloseObserved,
    }
  }

  // Acquire send-mx (normal or post-TOCTOU-check)
  action senderAcquireLock(s: int): bool = {
    val canEnter =
      if (bugCheckClosedBeforeLock) (senderState.get(s) == "checked_unlocked")
      else (senderState.get(s) == "idle")
    all {
      not(bugNoSendLock),
      canEnter,
      sendMxOwner == 0,
      sendMxOwner' = s,
      senderState' = senderState.set(s, "locked"),
      closedFlag' = closedFlag,
      sockOpen' = sockOpen,
      recvMxOwner' = recvMxOwner,
      writerBufState' = writerBufState,
      readerBufState' = readerBufState,
      sockCloseCount' = sockCloseCount,
      readerCloseCount' = readerCloseCount,
      writerCloseCount' = writerCloseCount,
      receiverState' = receiverState,
      closerState' = closerState,
      bugCloseBufsWithoutLock' = bugCloseBufsWithoutLock,
      bugCheckClosedBeforeLock' = bugCheckClosedBeforeLock,
      bugNoSendLock' = bugNoSendLock,
      bugLockBeforeCloseSock' = bugLockBeforeCloseSock,
      bugNonAtomicClose' = bugNonAtomicClose,
      useAfterRecycleObserved' = useAfterRecycleObserved,
      frameInterleaveObserved' = frameInterleaveObserved,
      deadlockInversionObserved' = deadlockInversionObserved,
      doubleCloseObserved' = doubleCloseObserved,
    }
  }

  // Enter write-frame on writer's BIO buffer
  action senderStartIo(s: int): bool = {
    val otherActive = SENDERS.exists(o => o != s and senderState.get(o) == "io_active")
    val sawClosed = not(bugCheckClosedBeforeLock) and closedFlag
    val uafNow = useAfterRecycleObserved or (not(sawClosed) and writerBufState != "live")
    val interleaveNow = frameInterleaveObserved or (not(sawClosed) and otherActive)
    val nextSt = if (sawClosed) "done" else "io_active"
    val nextOwner = if (sawClosed and sendMxOwner == s) 0 else sendMxOwner
    all {
      if (bugNoSendLock) (senderState.get(s) == "idle")
      else (senderState.get(s) == "locked" and sendMxOwner == s),
      senderState' = senderState.set(s, nextSt),
      sendMxOwner' = nextOwner,
      useAfterRecycleObserved' = uafNow,
      frameInterleaveObserved' = interleaveNow,
      closedFlag' = closedFlag,
      sockOpen' = sockOpen,
      recvMxOwner' = recvMxOwner,
      writerBufState' = writerBufState,
      readerBufState' = readerBufState,
      sockCloseCount' = sockCloseCount,
      readerCloseCount' = readerCloseCount,
      writerCloseCount' = writerCloseCount,
      receiverState' = receiverState,
      closerState' = closerState,
      bugCloseBufsWithoutLock' = bugCloseBufsWithoutLock,
      bugCheckClosedBeforeLock' = bugCheckClosedBeforeLock,
      bugNoSendLock' = bugNoSendLock,
      bugLockBeforeCloseSock' = bugLockBeforeCloseSock,
      bugNonAtomicClose' = bugNonAtomicClose,
      deadlockInversionObserved' = deadlockInversionObserved,
      doubleCloseObserved' = doubleCloseObserved,
    }
  }

  // Finish write-frame (succeeds or aborts with IOClosed) and release send-mx
  action senderFinishIo(s: int): bool = {
    val uafNow = useAfterRecycleObserved or (writerBufState != "live")
    val nextOwner = if (sendMxOwner == s) 0 else sendMxOwner
    all {
      senderState.get(s) == "io_active",
      senderState' = senderState.set(s, "done"),
      sendMxOwner' = nextOwner,
      useAfterRecycleObserved' = uafNow,
      closedFlag' = closedFlag,
      sockOpen' = sockOpen,
      recvMxOwner' = recvMxOwner,
      writerBufState' = writerBufState,
      readerBufState' = readerBufState,
      sockCloseCount' = sockCloseCount,
      readerCloseCount' = readerCloseCount,
      writerCloseCount' = writerCloseCount,
      receiverState' = receiverState,
      closerState' = closerState,
      bugCloseBufsWithoutLock' = bugCloseBufsWithoutLock,
      bugCheckClosedBeforeLock' = bugCheckClosedBeforeLock,
      bugNoSendLock' = bugNoSendLock,
      bugLockBeforeCloseSock' = bugLockBeforeCloseSock,
      bugNonAtomicClose' = bugNonAtomicClose,
      frameInterleaveObserved' = frameInterleaveObserved,
      deadlockInversionObserved' = deadlockInversionObserved,
      doubleCloseObserved' = doubleCloseObserved,
    }
  }

  // ---------------- Receivers ----------------

  action receiverCheckUnlocked(r: int): bool = {
    val nextSt = if (closedFlag) "done" else "checked_unlocked"
    all {
      bugCheckClosedBeforeLock,
      receiverState.get(r) == "idle",
      receiverState' = receiverState.set(r, nextSt),
      closedFlag' = closedFlag,
      sockOpen' = sockOpen,
      sendMxOwner' = sendMxOwner,
      recvMxOwner' = recvMxOwner,
      writerBufState' = writerBufState,
      readerBufState' = readerBufState,
      sockCloseCount' = sockCloseCount,
      readerCloseCount' = readerCloseCount,
      writerCloseCount' = writerCloseCount,
      senderState' = senderState,
      closerState' = closerState,
      bugCloseBufsWithoutLock' = bugCloseBufsWithoutLock,
      bugCheckClosedBeforeLock' = bugCheckClosedBeforeLock,
      bugNoSendLock' = bugNoSendLock,
      bugLockBeforeCloseSock' = bugLockBeforeCloseSock,
      bugNonAtomicClose' = bugNonAtomicClose,
      useAfterRecycleObserved' = useAfterRecycleObserved,
      frameInterleaveObserved' = frameInterleaveObserved,
      deadlockInversionObserved' = deadlockInversionObserved,
      doubleCloseObserved' = doubleCloseObserved,
    }
  }

  action receiverAcquireLock(r: int): bool = {
    val canEnter =
      if (bugCheckClosedBeforeLock) (receiverState.get(r) == "checked_unlocked")
      else (receiverState.get(r) == "idle")
    all {
      canEnter,
      recvMxOwner == 0,
      recvMxOwner' = r,
      receiverState' = receiverState.set(r, "locked"),
      closedFlag' = closedFlag,
      sockOpen' = sockOpen,
      sendMxOwner' = sendMxOwner,
      writerBufState' = writerBufState,
      readerBufState' = readerBufState,
      sockCloseCount' = sockCloseCount,
      readerCloseCount' = readerCloseCount,
      writerCloseCount' = writerCloseCount,
      senderState' = senderState,
      closerState' = closerState,
      bugCloseBufsWithoutLock' = bugCloseBufsWithoutLock,
      bugCheckClosedBeforeLock' = bugCheckClosedBeforeLock,
      bugNoSendLock' = bugNoSendLock,
      bugLockBeforeCloseSock' = bugLockBeforeCloseSock,
      bugNonAtomicClose' = bugNonAtomicClose,
      useAfterRecycleObserved' = useAfterRecycleObserved,
      frameInterleaveObserved' = frameInterleaveObserved,
      deadlockInversionObserved' = deadlockInversionObserved,
      doubleCloseObserved' = doubleCloseObserved,
    }
  }

  action receiverStartIo(r: int): bool = {
    val sawClosed = not(bugCheckClosedBeforeLock) and closedFlag
    val uafNow = useAfterRecycleObserved or (not(sawClosed) and readerBufState != "live")
    val nextSt = if (sawClosed) "done" else "io_active"
    val nextOwner = if (sawClosed) 0 else recvMxOwner
    all {
      receiverState.get(r) == "locked",
      recvMxOwner == r,
      receiverState' = receiverState.set(r, nextSt),
      recvMxOwner' = nextOwner,
      useAfterRecycleObserved' = uafNow,
      closedFlag' = closedFlag,
      sockOpen' = sockOpen,
      sendMxOwner' = sendMxOwner,
      writerBufState' = writerBufState,
      readerBufState' = readerBufState,
      sockCloseCount' = sockCloseCount,
      readerCloseCount' = readerCloseCount,
      writerCloseCount' = writerCloseCount,
      senderState' = senderState,
      closerState' = closerState,
      bugCloseBufsWithoutLock' = bugCloseBufsWithoutLock,
      bugCheckClosedBeforeLock' = bugCheckClosedBeforeLock,
      bugNoSendLock' = bugNoSendLock,
      bugLockBeforeCloseSock' = bugLockBeforeCloseSock,
      bugNonAtomicClose' = bugNonAtomicClose,
      frameInterleaveObserved' = frameInterleaveObserved,
      deadlockInversionObserved' = deadlockInversionObserved,
      doubleCloseObserved' = doubleCloseObserved,
    }
  }

  action receiverFinishIo(r: int): bool = {
    val uafNow = useAfterRecycleObserved or (readerBufState != "live")
    all {
      receiverState.get(r) == "io_active",
      recvMxOwner == r,
      receiverState' = receiverState.set(r, "done"),
      recvMxOwner' = 0,
      useAfterRecycleObserved' = uafNow,
      closedFlag' = closedFlag,
      sockOpen' = sockOpen,
      sendMxOwner' = sendMxOwner,
      writerBufState' = writerBufState,
      readerBufState' = readerBufState,
      sockCloseCount' = sockCloseCount,
      readerCloseCount' = readerCloseCount,
      writerCloseCount' = writerCloseCount,
      senderState' = senderState,
      closerState' = closerState,
      bugCloseBufsWithoutLock' = bugCloseBufsWithoutLock,
      bugCheckClosedBeforeLock' = bugCheckClosedBeforeLock,
      bugNoSendLock' = bugNoSendLock,
      bugLockBeforeCloseSock' = bugLockBeforeCloseSock,
      bugNonAtomicClose' = bugNonAtomicClose,
      frameInterleaveObserved' = frameInterleaveObserved,
      deadlockInversionObserved' = deadlockInversionObserved,
      doubleCloseObserved' = doubleCloseObserved,
    }
  }

  // ---------------- Two-Phase Closers ----------------

  // Atomic CAS(closedFlag: false -> true); losers exit immediately.
  // In bugNonAtomicClose mode, two closers can both observe false before setting true.
  action closerClaim(c: int): bool = {
    val won =
      if (bugNonAtomicClose) true
      else not(closedFlag)
    val nextSt = if (won) "claimed" else "done"
    all {
      closerState.get(c) == "idle",
      closedFlag' = if (bugNonAtomicClose) closedFlag else true,
      closerState' = closerState.set(c, nextSt),
      sockOpen' = sockOpen,
      sendMxOwner' = sendMxOwner,
      recvMxOwner' = recvMxOwner,
      writerBufState' = writerBufState,
      readerBufState' = readerBufState,
      sockCloseCount' = sockCloseCount,
      readerCloseCount' = readerCloseCount,
      writerCloseCount' = writerCloseCount,
      senderState' = senderState,
      receiverState' = receiverState,
      bugCloseBufsWithoutLock' = bugCloseBufsWithoutLock,
      bugCheckClosedBeforeLock' = bugCheckClosedBeforeLock,
      bugNoSendLock' = bugNoSendLock,
      bugLockBeforeCloseSock' = bugLockBeforeCloseSock,
      bugNonAtomicClose' = bugNonAtomicClose,
      useAfterRecycleObserved' = useAfterRecycleObserved,
      frameInterleaveObserved' = frameInterleaveObserved,
      deadlockInversionObserved' = deadlockInversionObserved,
      doubleCloseObserved' = doubleCloseObserved,
    }
  }

  // Phase 1: Close underlying socket FIRST outside recv-mx / send-mx.
  // In bugLockBeforeCloseSock mode, trying to acquire recv-mx while sockOpen and
  // a receiver is parked in io_active causes AB-BA deadlock inversion!
  action closerPhase1CloseSock(c: int): bool = {
    val blockedRecvHolding =
      sockOpen and recvMxOwner > 0 and receiverState.get(recvMxOwner) == "io_active"
    val deadlockNow = deadlockInversionObserved or (bugLockBeforeCloseSock and blockedRecvHolding)
    val nextSockClose = sockCloseCount + 1
    val dblNow = doubleCloseObserved or (nextSockClose > 1)
    all {
      closerState.get(c) == "claimed",
      // Under bugLockBeforeCloseSock, closer cannot close sock until recvMxOwner == 0
      // (unless triggering the deadlock latch).
      not(bugLockBeforeCloseSock) or recvMxOwner == 0 or blockedRecvHolding,
      closedFlag' = true,
      sockOpen' = if (bugLockBeforeCloseSock and blockedRecvHolding) sockOpen else false,
      sockCloseCount' = if (bugLockBeforeCloseSock and blockedRecvHolding) sockCloseCount else nextSockClose,
      closerState' = if (bugLockBeforeCloseSock and blockedRecvHolding) closerState else closerState.set(c, "sock_closed"),
      deadlockInversionObserved' = deadlockNow,
      doubleCloseObserved' = if (bugLockBeforeCloseSock and blockedRecvHolding) doubleCloseObserved else dblNow,
      sendMxOwner' = sendMxOwner,
      recvMxOwner' = recvMxOwner,
      writerBufState' = writerBufState,
      readerBufState' = readerBufState,
      readerCloseCount' = readerCloseCount,
      writerCloseCount' = writerCloseCount,
      senderState' = senderState,
      receiverState' = receiverState,
      bugCloseBufsWithoutLock' = bugCloseBufsWithoutLock,
      bugCheckClosedBeforeLock' = bugCheckClosedBeforeLock,
      bugNoSendLock' = bugNoSendLock,
      bugLockBeforeCloseSock' = bugLockBeforeCloseSock,
      bugNonAtomicClose' = bugNonAtomicClose,
      useAfterRecycleObserved' = useAfterRecycleObserved,
      frameInterleaveObserved' = frameInterleaveObserved,
    }
  }

  // Phase 2a: Acquire recv-mx (unless bugCloseBufsWithoutLock) and close reader
  action closerAcquireRecvMx(c: int): bool = all {
    not(bugCloseBufsWithoutLock),
    closerState.get(c) == "sock_closed",
    recvMxOwner == 0,
    recvMxOwner' = -c,
    closerState' = closerState.set(c, "closing_recv"),
    closedFlag' = closedFlag,
    sockOpen' = sockOpen,
    sendMxOwner' = sendMxOwner,
    writerBufState' = writerBufState,
    readerBufState' = readerBufState,
    sockCloseCount' = sockCloseCount,
    readerCloseCount' = readerCloseCount,
    writerCloseCount' = writerCloseCount,
    senderState' = senderState,
    receiverState' = receiverState,
    bugCloseBufsWithoutLock' = bugCloseBufsWithoutLock,
    bugCheckClosedBeforeLock' = bugCheckClosedBeforeLock,
    bugNoSendLock' = bugNoSendLock,
    bugLockBeforeCloseSock' = bugLockBeforeCloseSock,
    bugNonAtomicClose' = bugNonAtomicClose,
    useAfterRecycleObserved' = useAfterRecycleObserved,
    frameInterleaveObserved' = frameInterleaveObserved,
    deadlockInversionObserved' = deadlockInversionObserved,
    doubleCloseObserved' = doubleCloseObserved,
  }

  action closerCloseReader(c: int): bool = {
    val activeRecv = RECEIVERS.exists(r => receiverState.get(r) == "io_active")
    val nextRC = readerCloseCount + 1
    val uafNow = useAfterRecycleObserved or activeRecv
    val dblNow = doubleCloseObserved or (nextRC > 1)
    val nextRecvOwner = if (recvMxOwner == -c) 0 else recvMxOwner
    all {
      if (bugCloseBufsWithoutLock) (closerState.get(c) == "sock_closed")
      else (closerState.get(c) == "closing_recv" and recvMxOwner == -c),
      readerBufState' = "recycled",
      readerCloseCount' = nextRC,
      recvMxOwner' = nextRecvOwner,
      closerState' = closerState.set(c, "recv_closed"),
      useAfterRecycleObserved' = uafNow,
      doubleCloseObserved' = dblNow,
      closedFlag' = closedFlag,
      sockOpen' = sockOpen,
      sendMxOwner' = sendMxOwner,
      writerBufState' = writerBufState,
      sockCloseCount' = sockCloseCount,
      writerCloseCount' = writerCloseCount,
      senderState' = senderState,
      receiverState' = receiverState,
      bugCloseBufsWithoutLock' = bugCloseBufsWithoutLock,
      bugCheckClosedBeforeLock' = bugCheckClosedBeforeLock,
      bugNoSendLock' = bugNoSendLock,
      bugLockBeforeCloseSock' = bugLockBeforeCloseSock,
      bugNonAtomicClose' = bugNonAtomicClose,
      frameInterleaveObserved' = frameInterleaveObserved,
      deadlockInversionObserved' = deadlockInversionObserved,
    }
  }

  // Phase 2b: Acquire send-mx (unless bugCloseBufsWithoutLock) and close writer
  action closerAcquireSendMx(c: int): bool = all {
    not(bugCloseBufsWithoutLock),
    closerState.get(c) == "recv_closed",
    sendMxOwner == 0,
    sendMxOwner' = -c,
    closerState' = closerState.set(c, "closing_send"),
    closedFlag' = closedFlag,
    sockOpen' = sockOpen,
    recvMxOwner' = recvMxOwner,
    writerBufState' = writerBufState,
    readerBufState' = readerBufState,
    sockCloseCount' = sockCloseCount,
    readerCloseCount' = readerCloseCount,
    writerCloseCount' = writerCloseCount,
    senderState' = senderState,
    receiverState' = receiverState,
    bugCloseBufsWithoutLock' = bugCloseBufsWithoutLock,
    bugCheckClosedBeforeLock' = bugCheckClosedBeforeLock,
    bugNoSendLock' = bugNoSendLock,
    bugLockBeforeCloseSock' = bugLockBeforeCloseSock,
    bugNonAtomicClose' = bugNonAtomicClose,
    useAfterRecycleObserved' = useAfterRecycleObserved,
    frameInterleaveObserved' = frameInterleaveObserved,
    deadlockInversionObserved' = deadlockInversionObserved,
    doubleCloseObserved' = doubleCloseObserved,
  }

  action closerCloseWriter(c: int): bool = {
    val activeSend = SENDERS.exists(s => senderState.get(s) == "io_active")
    val nextWC = writerCloseCount + 1
    val uafNow = useAfterRecycleObserved or activeSend
    val dblNow = doubleCloseObserved or (nextWC > 1)
    val nextSendOwner = if (sendMxOwner == -c) 0 else sendMxOwner
    all {
      if (bugCloseBufsWithoutLock) (closerState.get(c) == "recv_closed")
      else (closerState.get(c) == "closing_send" and sendMxOwner == -c),
      writerBufState' = "recycled",
      writerCloseCount' = nextWC,
      sendMxOwner' = nextSendOwner,
      closerState' = closerState.set(c, "done"),
      useAfterRecycleObserved' = uafNow,
      doubleCloseObserved' = dblNow,
      closedFlag' = closedFlag,
      sockOpen' = sockOpen,
      recvMxOwner' = recvMxOwner,
      readerBufState' = readerBufState,
      sockCloseCount' = sockCloseCount,
      readerCloseCount' = readerCloseCount,
      senderState' = senderState,
      receiverState' = receiverState,
      bugCloseBufsWithoutLock' = bugCloseBufsWithoutLock,
      bugCheckClosedBeforeLock' = bugCheckClosedBeforeLock,
      bugNoSendLock' = bugNoSendLock,
      bugLockBeforeCloseSock' = bugLockBeforeCloseSock,
      bugNonAtomicClose' = bugNonAtomicClose,
      frameInterleaveObserved' = frameInterleaveObserved,
      deadlockInversionObserved' = deadlockInversionObserved,
    }
  }

  // Unrelated connection reborrows a recycled buffer from buffer-cache
  action externalReborrowWriterBuf: bool = all {
    writerBufState == "recycled",
    writerBufState' = "reborrowed",
    closedFlag' = closedFlag,
    sockOpen' = sockOpen,
    sendMxOwner' = sendMxOwner,
    recvMxOwner' = recvMxOwner,
    readerBufState' = readerBufState,
    sockCloseCount' = sockCloseCount,
    readerCloseCount' = readerCloseCount,
    writerCloseCount' = writerCloseCount,
    senderState' = senderState,
    receiverState' = receiverState,
    closerState' = closerState,
    bugCloseBufsWithoutLock' = bugCloseBufsWithoutLock,
    bugCheckClosedBeforeLock' = bugCheckClosedBeforeLock,
    bugNoSendLock' = bugNoSendLock,
    bugLockBeforeCloseSock' = bugLockBeforeCloseSock,
    bugNonAtomicClose' = bugNonAtomicClose,
    useAfterRecycleObserved' = useAfterRecycleObserved,
    frameInterleaveObserved' = frameInterleaveObserved,
    deadlockInversionObserved' = deadlockInversionObserved,
    doubleCloseObserved' = doubleCloseObserved,
  }

  action externalReborrowReaderBuf: bool = all {
    readerBufState == "recycled",
    readerBufState' = "reborrowed",
    closedFlag' = closedFlag,
    sockOpen' = sockOpen,
    sendMxOwner' = sendMxOwner,
    recvMxOwner' = recvMxOwner,
    writerBufState' = writerBufState,
    sockCloseCount' = sockCloseCount,
    readerCloseCount' = readerCloseCount,
    writerCloseCount' = writerCloseCount,
    senderState' = senderState,
    receiverState' = receiverState,
    closerState' = closerState,
    bugCloseBufsWithoutLock' = bugCloseBufsWithoutLock,
    bugCheckClosedBeforeLock' = bugCheckClosedBeforeLock,
    bugNoSendLock' = bugNoSendLock,
    bugLockBeforeCloseSock' = bugLockBeforeCloseSock,
    bugNonAtomicClose' = bugNonAtomicClose,
    useAfterRecycleObserved' = useAfterRecycleObserved,
    frameInterleaveObserved' = frameInterleaveObserved,
    deadlockInversionObserved' = deadlockInversionObserved,
    doubleCloseObserved' = doubleCloseObserved,
  }

  val allDone: bool = and {
    SENDERS.forall(s => senderState.get(s) == "done"),
    RECEIVERS.forall(r => receiverState.get(r) == "done"),
    CLOSERS.forall(c => closerState.get(c) == "done"),
  }

  action stutter: bool = all {
    allDone,
    closedFlag' = closedFlag,
    sockOpen' = sockOpen,
    sendMxOwner' = sendMxOwner,
    recvMxOwner' = recvMxOwner,
    writerBufState' = writerBufState,
    readerBufState' = readerBufState,
    sockCloseCount' = sockCloseCount,
    readerCloseCount' = readerCloseCount,
    writerCloseCount' = writerCloseCount,
    senderState' = senderState,
    receiverState' = receiverState,
    closerState' = closerState,
    bugCloseBufsWithoutLock' = bugCloseBufsWithoutLock,
    bugCheckClosedBeforeLock' = bugCheckClosedBeforeLock,
    bugNoSendLock' = bugNoSendLock,
    bugLockBeforeCloseSock' = bugLockBeforeCloseSock,
    bugNonAtomicClose' = bugNonAtomicClose,
    useAfterRecycleObserved' = useAfterRecycleObserved,
    frameInterleaveObserved' = frameInterleaveObserved,
    deadlockInversionObserved' = deadlockInversionObserved,
    doubleCloseObserved' = doubleCloseObserved,
  }

  action step = any {
    nondet s = oneOf(SENDERS)
    any {
      senderCheckUnlocked(s),
      senderAcquireLock(s),
      senderStartIo(s),
      senderFinishIo(s),
    },
    nondet r = oneOf(RECEIVERS)
    any {
      receiverCheckUnlocked(r),
      receiverAcquireLock(r),
      receiverStartIo(r),
      receiverFinishIo(r),
    },
    nondet c = oneOf(CLOSERS)
    any {
      closerClaim(c),
      closerPhase1CloseSock(c),
      closerAcquireRecvMx(c),
      closerCloseReader(c),
      closerAcquireSendMx(c),
      closerCloseWriter(c),
    },
    externalReborrowWriterBuf,
    externalReborrowReaderBuf,
    stutter,
  }

  // ---------------- Safety & Liveness Properties ----------------

  val noUseAfterRecycle: bool = not(useAfterRecycleObserved)
  val noFrameInterleave: bool = not(frameInterleaveObserved)
  val noDeadlockInversion: bool = not(deadlockInversionObserved)
  val noDoubleClose: bool = not(doubleCloseObserved)
  val terminalClean: bool = allDone implies and {
    not(sockOpen),
    closedFlag,
    sendMxOwner == 0,
    recvMxOwner == 0,
    sockCloseCount == 1,
    readerCloseCount == 1,
    writerCloseCount == 1,
    readerBufState != "live",
    writerBufState != "live",
  }

  val safe: bool = and {
    noUseAfterRecycle,
    noFrameInterleave,
    noDeadlockInversion,
    noDoubleClose,
    terminalClean,
  }

  temporal progress =
    weakFair(step, (closedFlag, sockOpen, sendMxOwner, recvMxOwner, writerBufState, readerBufState, sockCloseCount, readerCloseCount, writerCloseCount, senderState, receiverState, closerState))
      implies eventually(allDone)
}
