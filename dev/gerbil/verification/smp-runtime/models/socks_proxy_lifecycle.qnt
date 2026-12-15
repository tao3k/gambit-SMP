// Parameterized Quint model of SOCKS v4/4a/5 server & proxy lifecycle in
// `src/std/net/socks/server.ss` and `src/std/net/socks/client.ss`.
//
// Proves:
//   1. Client `socks-server-socket` two-phase lifecycle (`open -> accepting ->
//      accepted | closed`) keeps `self.sock` visible while `accept` is blocked
//      so concurrent `close` interrupts `accept` cleanly, while post-handoff
//      `close` NEVER hijacks or closes the caller's accepted `StreamSocket`.
//   2. Server `socks-server-state` mutex-protected admission & active socket
//      registry (`socks-state-register-socket!` / `unregister-socket!`) ensures
//      graceful `stop-socks-server!` closes every live client/upstream socket
//      without violent `thread-group-kill!`, allowing `unwind-protect` to detach
//      all BIO buffers and close all FDs with zero leaks.
//   3. Coordinated bidirectional `socks-proxy-pump` (`remaining: 2 -> 1 -> 0`)
//      half-closes (`dst.shutdown SHUT_WR`) on normal single-direction EOF so
//      the sibling direction finishes draining response data, while immediately
//      closing both sockets on I/O error or server stop.
//   4. Weak-fair progress: every connection, pump direction, client bind-accept,
//      and concurrent stopper/closer terminates cleanly with zero leaked FDs.

module socks_proxy_lifecycle {
  const N_CONNS: int
  const N_CLOSERS: int

  pure val CONNS = 1.to(N_CONNS)
  pure val CLOSERS = 1.to(N_CLOSERS)

  // Server state (`socks-server-state`)
  var serverClosed: bool
  var stopperState: int -> str     // "idle" | "done"

  // Per-connection proxy state (`socks-request-handler` + `socks-proxy-pump`)
  var connPhase: int -> str        // "admitting" | "pumping" | "done"
  var inOpen: int -> bool
  var outOpen: int -> bool
  var inReg: int -> bool
  var outReg: int -> bool
  var dirA: int -> str             // "idle" | "active" | "done"
  var dirB: int -> str             // "idle" | "active" | "done"
  var dirBHasData: int -> bool     // pending response bytes on sibling direction
  var remaining: int -> int        // 2 -> 1 -> 0

  // Client `socks-server-socket` two-phase BIND accept vs close
  var bindState: str               // "open" | "accepting" | "accepted" | "closed"
  var bindSockHeld: bool           // whether `self.sock` is still held by socks-server-socket
  var bindSockOpen: bool           // whether underlying BIND StreamSocket FD is open
  var bindAcceptCaller: str        // "idle" | "waiting" | "has_sock" | "done"
  var bindCloserState: int -> str  // "idle" | "done"

  // Fault-injection flags (all false in initFixed)
  var bugBindSwapBeforeAccept: bool
  var bugBindCloseAfterAccept: bool
  var bugCloseBothOnNormalEof: bool
  var bugSkipSocketRegister: bool
  var bugViolentThreadGroupKill: bool

  // Safety violation latches
  var bindAcceptCloseDeadlockObserved: bool
  var postAcceptHijackObserved: bool
  var prematureHalfCloseKillObserved: bool
  var unregisteredLeakOnStopObserved: bool
  var violentKillFdLeakObserved: bool

  action initWith(
    bBindSwapBeforeAccept: bool,
    bBindCloseAfterAccept: bool,
    bCloseBothOnNormalEof: bool,
    bSkipSocketRegister: bool,
    bViolentThreadGroupKill: bool
  ): bool = all {
    serverClosed' = false,
    stopperState' = CLOSERS.mapBy(_ => "idle"),
    connPhase' = CONNS.mapBy(_ => "admitting"),
    inOpen' = CONNS.mapBy(_ => false),
    outOpen' = CONNS.mapBy(_ => false),
    inReg' = CONNS.mapBy(_ => false),
    outReg' = CONNS.mapBy(_ => false),
    dirA' = CONNS.mapBy(_ => "idle"),
    dirB' = CONNS.mapBy(_ => "idle"),
    dirBHasData' = CONNS.mapBy(_ => true),
    remaining' = CONNS.mapBy(_ => 0),
    bindState' = "open",
    bindSockHeld' = true,
    bindSockOpen' = true,
    bindAcceptCaller' = "idle",
    bindCloserState' = CLOSERS.mapBy(_ => "idle"),
    bugBindSwapBeforeAccept' = bBindSwapBeforeAccept,
    bugBindCloseAfterAccept' = bBindCloseAfterAccept,
    bugCloseBothOnNormalEof' = bCloseBothOnNormalEof,
    bugSkipSocketRegister' = bSkipSocketRegister,
    bugViolentThreadGroupKill' = bViolentThreadGroupKill,
    bindAcceptCloseDeadlockObserved' = false,
    postAcceptHijackObserved' = false,
    prematureHalfCloseKillObserved' = false,
    unregisteredLeakOnStopObserved' = false,
    violentKillFdLeakObserved' = false,
  }

  action initFixed = initWith(false, false, false, false, false)

  // Negative control 1: clearing `self.sock` before blocking in `accept` prevents
  // concurrent `close` from interrupting blocked `accept`.
  action initBug_BindSwapBeforeAccept = initWith(true, false, false, false, false)

  // Negative control 2: closing `socks-server-socket` after `accept` hand-off
  // hijacks and closes the caller's live `StreamSocket`.
  action initBug_BindCloseAfterAccept = initWith(false, true, false, false, false)

  // Negative control 3: unconditional dual-close on normal single-direction EOF
  // kills the sibling direction while draining response bytes.
  action initBug_CloseBothOnNormalEof = initWith(false, false, true, false, false)

  // Negative control 4: omitting `socks-state-register-socket!` lets active
  // sockets escape `stop-socks-server!` teardown.
  action initBug_SkipSocketRegister = initWith(false, false, false, true, false)

  // Negative control 5: violent `thread-group-kill!` terminates workers without
  // running `unwind-protect`, leaking open sockets / BIO buffers.
  action initBug_ViolentThreadGroupKill = initWith(false, false, false, false, true)

  // ---------------- Server Connection Admission & Proxy Pump ----------------

  action connAdmit(c: int): bool = {
    val admitted = not(serverClosed)
    val regNow = admitted and not(bugSkipSocketRegister)
    all {
      connPhase.get(c) == "admitting",
      connPhase' = connPhase.set(c, if (admitted) "pumping" else "done"),
      inOpen' = inOpen.set(c, admitted),
      outOpen' = outOpen.set(c, admitted),
      inReg' = inReg.set(c, regNow),
      outReg' = outReg.set(c, regNow),
      dirA' = dirA.set(c, if (admitted) "active" else "done"),
      dirB' = dirB.set(c, if (admitted) "active" else "done"),
      dirBHasData' = dirBHasData.set(c, if (admitted) true else false),
      remaining' = remaining.set(c, if (admitted) 2 else 0),
      serverClosed' = serverClosed,
      stopperState' = stopperState,
      bindState' = bindState,
      bindSockHeld' = bindSockHeld,
      bindSockOpen' = bindSockOpen,
      bindAcceptCaller' = bindAcceptCaller,
      bindCloserState' = bindCloserState,
      bugBindSwapBeforeAccept' = bugBindSwapBeforeAccept,
      bugBindCloseAfterAccept' = bugBindCloseAfterAccept,
      bugCloseBothOnNormalEof' = bugCloseBothOnNormalEof,
      bugSkipSocketRegister' = bugSkipSocketRegister,
      bugViolentThreadGroupKill' = bugViolentThreadGroupKill,
      bindAcceptCloseDeadlockObserved' = bindAcceptCloseDeadlockObserved,
      postAcceptHijackObserved' = postAcceptHijackObserved,
      prematureHalfCloseKillObserved' = prematureHalfCloseKillObserved,
      unregisteredLeakOnStopObserved' = unregisteredLeakOnStopObserved,
      violentKillFdLeakObserved' = violentKillFdLeakObserved,
    }
  }

  // Direction A (in -> out) hits normal EOF while sockets are still open.
  // Fixed: if dirB still active (rem == 1), only half-closes out (SHUT_WR);
  // closes both only when rem == 0.
  action pumpDirANormalEof(c: int): bool = {
    val nextRem = remaining.get(c) - 1
    val closeBoth = (nextRem == 0) or bugCloseBothOnNormalEof
    val prematureKill =
      prematureHalfCloseKillObserved or
      (closeBoth and nextRem > 0 and dirB.get(c) == "active" and dirBHasData.get(c))
    all {
      connPhase.get(c) == "pumping",
      dirA.get(c) == "active",
      inOpen.get(c),
      outOpen.get(c),
      dirA' = dirA.set(c, "done"),
      remaining' = remaining.set(c, nextRem),
      connPhase' = connPhase.set(c, if (nextRem == 0) "done" else "pumping"),
      inOpen' = inOpen.set(c, if (closeBoth) false else inOpen.get(c)),
      outOpen' = outOpen.set(c, if (closeBoth) false else outOpen.get(c)),
      inReg' = inReg.set(c, if (closeBoth) false else inReg.get(c)),
      outReg' = outReg.set(c, if (closeBoth) false else outReg.get(c)),
      prematureHalfCloseKillObserved' = prematureKill,
      serverClosed' = serverClosed,
      stopperState' = stopperState,
      dirB' = dirB,
      dirBHasData' = dirBHasData,
      bindState' = bindState,
      bindSockHeld' = bindSockHeld,
      bindSockOpen' = bindSockOpen,
      bindAcceptCaller' = bindAcceptCaller,
      bindCloserState' = bindCloserState,
      bugBindSwapBeforeAccept' = bugBindSwapBeforeAccept,
      bugBindCloseAfterAccept' = bugBindCloseAfterAccept,
      bugCloseBothOnNormalEof' = bugCloseBothOnNormalEof,
      bugSkipSocketRegister' = bugSkipSocketRegister,
      bugViolentThreadGroupKill' = bugViolentThreadGroupKill,
      bindAcceptCloseDeadlockObserved' = bindAcceptCloseDeadlockObserved,
      postAcceptHijackObserved' = postAcceptHijackObserved,
      unregisteredLeakOnStopObserved' = unregisteredLeakOnStopObserved,
      violentKillFdLeakObserved' = violentKillFdLeakObserved,
    }
  }

  // Direction A encounters an I/O error or server-stop close -> immediately closes both.
  action pumpDirAError(c: int): bool = {
    val nextRem = remaining.get(c) - 1
    all {
      connPhase.get(c) == "pumping",
      dirA.get(c) == "active",
      dirA' = dirA.set(c, "done"),
      remaining' = remaining.set(c, nextRem),
      connPhase' = connPhase.set(c, if (nextRem == 0) "done" else "pumping"),
      inOpen' = inOpen.set(c, false),
      outOpen' = outOpen.set(c, false),
      inReg' = inReg.set(c, false),
      outReg' = outReg.set(c, false),
      serverClosed' = serverClosed,
      stopperState' = stopperState,
      dirB' = dirB,
      dirBHasData' = dirBHasData,
      bindState' = bindState,
      bindSockHeld' = bindSockHeld,
      bindSockOpen' = bindSockOpen,
      bindAcceptCaller' = bindAcceptCaller,
      bindCloserState' = bindCloserState,
      bugBindSwapBeforeAccept' = bugBindSwapBeforeAccept,
      bugBindCloseAfterAccept' = bugBindCloseAfterAccept,
      bugCloseBothOnNormalEof' = bugCloseBothOnNormalEof,
      bugSkipSocketRegister' = bugSkipSocketRegister,
      bugViolentThreadGroupKill' = bugViolentThreadGroupKill,
      bindAcceptCloseDeadlockObserved' = bindAcceptCloseDeadlockObserved,
      postAcceptHijackObserved' = postAcceptHijackObserved,
      prematureHalfCloseKillObserved' = prematureHalfCloseKillObserved,
      unregisteredLeakOnStopObserved' = unregisteredLeakOnStopObserved,
      violentKillFdLeakObserved' = violentKillFdLeakObserved,
    }
  }

  // Direction B (out -> in) finishes draining response data normally and hits EOF.
  action pumpDirBDrainFinish(c: int): bool = {
    val nextRem = remaining.get(c) - 1
    val closeBoth = (nextRem == 0)
    all {
      connPhase.get(c) == "pumping",
      dirB.get(c) == "active",
      inOpen.get(c),
      outOpen.get(c),
      dirB' = dirB.set(c, "done"),
      dirBHasData' = dirBHasData.set(c, false),
      remaining' = remaining.set(c, nextRem),
      connPhase' = connPhase.set(c, if (nextRem == 0) "done" else "pumping"),
      inOpen' = inOpen.set(c, if (closeBoth) false else inOpen.get(c)),
      outOpen' = outOpen.set(c, if (closeBoth) false else outOpen.get(c)),
      inReg' = inReg.set(c, if (closeBoth) false else inReg.get(c)),
      outReg' = outReg.set(c, if (closeBoth) false else outReg.get(c)),
      serverClosed' = serverClosed,
      stopperState' = stopperState,
      dirA' = dirA,
      bindState' = bindState,
      bindSockHeld' = bindSockHeld,
      bindSockOpen' = bindSockOpen,
      bindAcceptCaller' = bindAcceptCaller,
      bindCloserState' = bindCloserState,
      bugBindSwapBeforeAccept' = bugBindSwapBeforeAccept,
      bugBindCloseAfterAccept' = bugBindCloseAfterAccept,
      bugCloseBothOnNormalEof' = bugCloseBothOnNormalEof,
      bugSkipSocketRegister' = bugSkipSocketRegister,
      bugViolentThreadGroupKill' = bugViolentThreadGroupKill,
      bindAcceptCloseDeadlockObserved' = bindAcceptCloseDeadlockObserved,
      postAcceptHijackObserved' = postAcceptHijackObserved,
      prematureHalfCloseKillObserved' = prematureHalfCloseKillObserved,
      unregisteredLeakOnStopObserved' = unregisteredLeakOnStopObserved,
      violentKillFdLeakObserved' = violentKillFdLeakObserved,
    }
  }

  // Direction B exits on I/O error or server-stop close -> immediately closes both.
  action pumpDirBError(c: int): bool = {
    val nextRem = remaining.get(c) - 1
    all {
      connPhase.get(c) == "pumping",
      dirB.get(c) == "active",
      dirB' = dirB.set(c, "done"),
      remaining' = remaining.set(c, nextRem),
      connPhase' = connPhase.set(c, if (nextRem == 0) "done" else "pumping"),
      inOpen' = inOpen.set(c, false),
      outOpen' = outOpen.set(c, false),
      inReg' = inReg.set(c, false),
      outReg' = outReg.set(c, false),
      serverClosed' = serverClosed,
      stopperState' = stopperState,
      dirA' = dirA,
      dirBHasData' = dirBHasData,
      bindState' = bindState,
      bindSockHeld' = bindSockHeld,
      bindSockOpen' = bindSockOpen,
      bindAcceptCaller' = bindAcceptCaller,
      bindCloserState' = bindCloserState,
      bugBindSwapBeforeAccept' = bugBindSwapBeforeAccept,
      bugBindCloseAfterAccept' = bugBindCloseAfterAccept,
      bugCloseBothOnNormalEof' = bugCloseBothOnNormalEof,
      bugSkipSocketRegister' = bugSkipSocketRegister,
      bugViolentThreadGroupKill' = bugViolentThreadGroupKill,
      bindAcceptCloseDeadlockObserved' = bindAcceptCloseDeadlockObserved,
      postAcceptHijackObserved' = postAcceptHijackObserved,
      prematureHalfCloseKillObserved' = prematureHalfCloseKillObserved,
      unregisteredLeakOnStopObserved' = unregisteredLeakOnStopObserved,
      violentKillFdLeakObserved' = violentKillFdLeakObserved,
    }
  }

  // Graceful `stop-socks-server!`: marks `closed? = true`, snapshots & clears
  // `state.sockets`, and closes all registered sockets (waking blocked pumps).
  // Under `bugViolentThreadGroupKill`, workers are killed without running
  // `unwind-protect`, leaking their open FDs.
  action serverStop(s: int): bool = {
    val leakedUnreg =
      CONNS.exists(c =>
        connPhase.get(c) == "pumping" and
        ((inOpen.get(c) and not(inReg.get(c))) or (outOpen.get(c) and not(outReg.get(c)))))
    val activePumps = CONNS.exists(c => connPhase.get(c) == "pumping")
    val violentNow = violentKillFdLeakObserved or (bugViolentThreadGroupKill and activePumps)
    all {
      stopperState.get(s) == "idle",
      serverClosed' = true,
      stopperState' = stopperState.set(s, "done"),
      inOpen' = CONNS.mapBy(c =>
        if (bugViolentThreadGroupKill) inOpen.get(c)
        else if (inReg.get(c)) false else inOpen.get(c)),
      outOpen' = CONNS.mapBy(c =>
        if (bugViolentThreadGroupKill) outOpen.get(c)
        else if (outReg.get(c)) false else outOpen.get(c)),
      inReg' = CONNS.mapBy(c => false),
      outReg' = CONNS.mapBy(c => false),
      connPhase' =
        if (bugViolentThreadGroupKill)
          CONNS.mapBy(c => if (connPhase.get(c) == "pumping") "done" else connPhase.get(c))
        else connPhase,
      dirA' =
        if (bugViolentThreadGroupKill)
          CONNS.mapBy(c => if (connPhase.get(c) == "pumping") "done" else dirA.get(c))
        else dirA,
      dirB' =
        if (bugViolentThreadGroupKill)
          CONNS.mapBy(c => if (connPhase.get(c) == "pumping") "done" else dirB.get(c))
        else dirB,
      remaining' =
        if (bugViolentThreadGroupKill)
          CONNS.mapBy(c => if (connPhase.get(c) == "pumping") 0 else remaining.get(c))
        else remaining,
      unregisteredLeakOnStopObserved' = (unregisteredLeakOnStopObserved or leakedUnreg),
      violentKillFdLeakObserved' = violentNow,
      dirBHasData' = dirBHasData,
      bindState' = bindState,
      bindSockHeld' = bindSockHeld,
      bindSockOpen' = bindSockOpen,
      bindAcceptCaller' = bindAcceptCaller,
      bindCloserState' = bindCloserState,
      bugBindSwapBeforeAccept' = bugBindSwapBeforeAccept,
      bugBindCloseAfterAccept' = bugBindCloseAfterAccept,
      bugCloseBothOnNormalEof' = bugCloseBothOnNormalEof,
      bugSkipSocketRegister' = bugSkipSocketRegister,
      bugViolentThreadGroupKill' = bugViolentThreadGroupKill,
      bindAcceptCloseDeadlockObserved' = bindAcceptCloseDeadlockObserved,
      postAcceptHijackObserved' = postAcceptHijackObserved,
      prematureHalfCloseKillObserved' = prematureHalfCloseKillObserved,
    }
  }

  // ---------------- Client `socks-server-socket` Two-Phase BIND Accept / Close ----------------

  action bindAcceptStart: bool = all {
    bindAcceptCaller == "idle",
    bindState == "open",
    bindState' = "accepting",
    bindSockHeld' = if (bugBindSwapBeforeAccept) false else bindSockHeld,
    bindAcceptCaller' = "waiting",
    bindSockOpen' = bindSockOpen,
    bindCloserState' = bindCloserState,
    serverClosed' = serverClosed,
    stopperState' = stopperState,
    connPhase' = connPhase,
    inOpen' = inOpen,
    outOpen' = outOpen,
    inReg' = inReg,
    outReg' = outReg,
    dirA' = dirA,
    dirB' = dirB,
    dirBHasData' = dirBHasData,
    remaining' = remaining,
    bugBindSwapBeforeAccept' = bugBindSwapBeforeAccept,
    bugBindCloseAfterAccept' = bugBindCloseAfterAccept,
    bugCloseBothOnNormalEof' = bugCloseBothOnNormalEof,
    bugSkipSocketRegister' = bugSkipSocketRegister,
    bugViolentThreadGroupKill' = bugViolentThreadGroupKill,
    bindAcceptCloseDeadlockObserved' = bindAcceptCloseDeadlockObserved,
    postAcceptHijackObserved' = postAcceptHijackObserved,
    prematureHalfCloseKillObserved' = prematureHalfCloseKillObserved,
    unregisteredLeakOnStopObserved' = unregisteredLeakOnStopObserved,
    violentKillFdLeakObserved' = violentKillFdLeakObserved,
  }

  action bindAcceptRejectClosed: bool = all {
    bindAcceptCaller == "idle",
    bindState == "closed",
    bindAcceptCaller' = "done",
    bindState' = bindState,
    bindSockHeld' = bindSockHeld,
    bindSockOpen' = bindSockOpen,
    bindCloserState' = bindCloserState,
    serverClosed' = serverClosed,
    stopperState' = stopperState,
    connPhase' = connPhase,
    inOpen' = inOpen,
    outOpen' = outOpen,
    inReg' = inReg,
    outReg' = outReg,
    dirA' = dirA,
    dirB' = dirB,
    dirBHasData' = dirBHasData,
    remaining' = remaining,
    bugBindSwapBeforeAccept' = bugBindSwapBeforeAccept,
    bugBindCloseAfterAccept' = bugBindCloseAfterAccept,
    bugCloseBothOnNormalEof' = bugCloseBothOnNormalEof,
    bugSkipSocketRegister' = bugSkipSocketRegister,
    bugViolentThreadGroupKill' = bugViolentThreadGroupKill,
    bindAcceptCloseDeadlockObserved' = bindAcceptCloseDeadlockObserved,
    postAcceptHijackObserved' = postAcceptHijackObserved,
    prematureHalfCloseKillObserved' = prematureHalfCloseKillObserved,
    unregisteredLeakOnStopObserved' = unregisteredLeakOnStopObserved,
    violentKillFdLeakObserved' = violentKillFdLeakObserved,
  }

  // `receive-e` completes and `accept` re-acquires `self.mx` to commit hand-off.
  action bindAcceptFinish: bool = {
    val commitOk = (bindState == "accepting") and bindSockOpen
    all {
      bindAcceptCaller == "waiting",
      bindState' = if (commitOk) "accepted" else "closed",
      bindSockHeld' = if (commitOk and bugBindCloseAfterAccept) true else false,
      bindSockOpen' = if (commitOk) bindSockOpen else false,
      bindAcceptCaller' = if (commitOk) "has_sock" else "done",
      bindCloserState' = bindCloserState,
      serverClosed' = serverClosed,
      stopperState' = stopperState,
      connPhase' = connPhase,
      inOpen' = inOpen,
      outOpen' = outOpen,
      inReg' = inReg,
      outReg' = outReg,
      dirA' = dirA,
      dirB' = dirB,
      dirBHasData' = dirBHasData,
      remaining' = remaining,
      bugBindSwapBeforeAccept' = bugBindSwapBeforeAccept,
      bugBindCloseAfterAccept' = bugBindCloseAfterAccept,
      bugCloseBothOnNormalEof' = bugCloseBothOnNormalEof,
      bugSkipSocketRegister' = bugSkipSocketRegister,
      bugViolentThreadGroupKill' = bugViolentThreadGroupKill,
      bindAcceptCloseDeadlockObserved' = bindAcceptCloseDeadlockObserved,
      postAcceptHijackObserved' = postAcceptHijackObserved,
      prematureHalfCloseKillObserved' = prematureHalfCloseKillObserved,
      unregisteredLeakOnStopObserved' = unregisteredLeakOnStopObserved,
      violentKillFdLeakObserved' = violentKillFdLeakObserved,
    }
  }

  // Caller finishes using the accepted `StreamSocket` and closes it.
  action bindCallerReleaseSock: bool = {
    val hijacked = postAcceptHijackObserved or not(bindSockOpen)
    all {
      bindAcceptCaller == "has_sock",
      bindSockOpen' = false,
      bindAcceptCaller' = "done",
      postAcceptHijackObserved' = hijacked,
      bindState' = bindState,
      bindSockHeld' = bindSockHeld,
      bindCloserState' = bindCloserState,
      serverClosed' = serverClosed,
      stopperState' = stopperState,
      connPhase' = connPhase,
      inOpen' = inOpen,
      outOpen' = outOpen,
      inReg' = inReg,
      outReg' = outReg,
      dirA' = dirA,
      dirB' = dirB,
      dirBHasData' = dirBHasData,
      remaining' = remaining,
      bugBindSwapBeforeAccept' = bugBindSwapBeforeAccept,
      bugBindCloseAfterAccept' = bugBindCloseAfterAccept,
      bugCloseBothOnNormalEof' = bugCloseBothOnNormalEof,
      bugSkipSocketRegister' = bugSkipSocketRegister,
      bugViolentThreadGroupKill' = bugViolentThreadGroupKill,
      bindAcceptCloseDeadlockObserved' = bindAcceptCloseDeadlockObserved,
      prematureHalfCloseKillObserved' = prematureHalfCloseKillObserved,
      unregisteredLeakOnStopObserved' = unregisteredLeakOnStopObserved,
      violentKillFdLeakObserved' = violentKillFdLeakObserved,
    }
  }

  // Concurrent `{close socks-server-socket}`
  action bindClose(s: int): bool = {
    val canInterrupt = (bindState == "open") or (bindState == "accepting")
    val missedInterrupt =
      canInterrupt and not(bindSockHeld) and (bindAcceptCaller == "waiting") and bindSockOpen
    val closeNow =
      (canInterrupt and bindSockHeld) or
      (bugBindCloseAfterAccept and (bindState == "accepted") and bindSockHeld)
    val hijackNow =
      postAcceptHijackObserved or (closeNow and (bindAcceptCaller == "has_sock"))
    all {
      bindCloserState.get(s) == "idle",
      bindCloserState' = bindCloserState.set(s, "done"),
      bindState' = if (canInterrupt) "closed" else bindState,
      bindSockHeld' = if (closeNow) false else bindSockHeld,
      bindSockOpen' = if (closeNow) false else bindSockOpen,
      bindAcceptCloseDeadlockObserved' = (bindAcceptCloseDeadlockObserved or missedInterrupt),
      postAcceptHijackObserved' = hijackNow,
      bindAcceptCaller' = bindAcceptCaller,
      serverClosed' = serverClosed,
      stopperState' = stopperState,
      connPhase' = connPhase,
      inOpen' = inOpen,
      outOpen' = outOpen,
      inReg' = inReg,
      outReg' = outReg,
      dirA' = dirA,
      dirB' = dirB,
      dirBHasData' = dirBHasData,
      remaining' = remaining,
      bugBindSwapBeforeAccept' = bugBindSwapBeforeAccept,
      bugBindCloseAfterAccept' = bugBindCloseAfterAccept,
      bugCloseBothOnNormalEof' = bugCloseBothOnNormalEof,
      bugSkipSocketRegister' = bugSkipSocketRegister,
      bugViolentThreadGroupKill' = bugViolentThreadGroupKill,
      prematureHalfCloseKillObserved' = prematureHalfCloseKillObserved,
      unregisteredLeakOnStopObserved' = unregisteredLeakOnStopObserved,
      violentKillFdLeakObserved' = violentKillFdLeakObserved,
    }
  }

  val allDone: bool = and {
    CONNS.forall(c => connPhase.get(c) == "done"),
    CLOSERS.forall(s => stopperState.get(s) == "done"),
    CLOSERS.forall(s => bindCloserState.get(s) == "done"),
    bindAcceptCaller == "done",
  }

  action stutter: bool = all {
    allDone,
    serverClosed' = serverClosed,
    stopperState' = stopperState,
    connPhase' = connPhase,
    inOpen' = inOpen,
    outOpen' = outOpen,
    inReg' = inReg,
    outReg' = outReg,
    dirA' = dirA,
    dirB' = dirB,
    dirBHasData' = dirBHasData,
    remaining' = remaining,
    bindState' = bindState,
    bindSockHeld' = bindSockHeld,
    bindSockOpen' = bindSockOpen,
    bindAcceptCaller' = bindAcceptCaller,
    bindCloserState' = bindCloserState,
    bugBindSwapBeforeAccept' = bugBindSwapBeforeAccept,
    bugBindCloseAfterAccept' = bugBindCloseAfterAccept,
    bugCloseBothOnNormalEof' = bugCloseBothOnNormalEof,
    bugSkipSocketRegister' = bugSkipSocketRegister,
    bugViolentThreadGroupKill' = bugViolentThreadGroupKill,
    bindAcceptCloseDeadlockObserved' = bindAcceptCloseDeadlockObserved,
    postAcceptHijackObserved' = postAcceptHijackObserved,
    prematureHalfCloseKillObserved' = prematureHalfCloseKillObserved,
    unregisteredLeakOnStopObserved' = unregisteredLeakOnStopObserved,
    violentKillFdLeakObserved' = violentKillFdLeakObserved,
  }

  action step = any {
    nondet c = oneOf(CONNS)
    any {
      connAdmit(c),
      pumpDirANormalEof(c),
      pumpDirAError(c),
      pumpDirBDrainFinish(c),
      pumpDirBError(c),
    },
    nondet s = oneOf(CLOSERS)
    any {
      serverStop(s),
      bindClose(s),
    },
    bindAcceptStart,
    bindAcceptRejectClosed,
    bindAcceptFinish,
    bindCallerReleaseSock,
    stutter,
  }

  // ---------------- Safety & Liveness Properties ----------------

  val noBindAcceptCloseDeadlock: bool = not(bindAcceptCloseDeadlockObserved)
  val noPostAcceptHijack: bool = not(postAcceptHijackObserved)
  val noPrematureHalfCloseKill: bool = not(prematureHalfCloseKillObserved)
  val noUnregisteredLeakOnStop: bool = not(unregisteredLeakOnStopObserved)
  val noViolentKillFdLeak: bool = not(violentKillFdLeakObserved)

  val terminalClean: bool = allDone implies and {
    serverClosed,
    not(bindSockOpen),
    not(bindSockHeld),
    CONNS.forall(c =>
      not(inOpen.get(c)) and not(outOpen.get(c)) and
      not(inReg.get(c)) and not(outReg.get(c)) and
      remaining.get(c) == 0),
  }

  val safe: bool = and {
    noBindAcceptCloseDeadlock,
    noPostAcceptHijack,
    noPrematureHalfCloseKill,
    noUnregisteredLeakOnStop,
    noViolentKillFdLeak,
    terminalClean,
  }

  temporal progress =
    weakFair(step, (serverClosed, stopperState, connPhase, inOpen, outOpen, inReg, outReg, dirA, dirB, dirBHasData, remaining, bindState, bindSockHeld, bindSockOpen, bindAcceptCaller, bindCloserState))
      implies eventually(allDone)
}
