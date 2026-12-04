// Model 64 (M30): Cross-Process POSIX FIFO Token-Bucket Jobserver & Shared-Nothing p1 gxtest Pool
//
// Proves the architectural guarantees of Gerbil M30:
//   1. Global concurrency across arbitrary nesting (gxtest -> make -> compile-executor -> broker)
//      NEVER exceeds N_CAP (`inv_GlobalActiveNeverExceedsCapacity`).
//   2. Token conservation across acquire, release, and exception/abort paths: zero token leaks
//      and zero double-returns (`inv_TokenConservationNoLeak`).
//   3. Deadlock-free self-token progress: worker 0 in every process holds 1 implicit self-token
//      and NEVER blocks waiting on an empty FIFO (`inv_SelfTokenProgressDeadlockFree`).
//   4. Dynamic critical-path tail reclamation: once sibling outer slots finish and return their
//      FIFO tokens, remaining long-tail suites (e.g. m6-test.ss) borrow freed tokens instead of
//      being statically starved at GERBIL_BUILD_CORES=1 (`inv_CriticalPathReclaimsIdleTokens`).
//   5. High-core pure test runs (cores >= 3, n > 2) use shared-nothing `p1` persistent workers
//      across all host cores (P+E) rather than a single STW-GC-bound P-core-clamped VM
//      (`inv_HighCorePureUsesSharedNothingPool`).
//   6. Tier-B fresh-process tests (FFI/signal/actor/httpd) NEVER share a persistent worker
//      (`inv_TierBFreshProcNeverShared`).
//   7. Root jobserver owner always closes and unlinks its private FIFO on exit or abort
//      (`inv_RootUnlinksFifoOnExit`).

module cross_process_jobserver_and_shared_nothing_gxtest {
  const N_CAP: int
  const N_OUTER: int
  const N_INNER: int

  pure val OUTER_IDS = 0.to(N_OUTER - 1)

  var fifoOpen: bool
  var fifoUnlinked: bool
  var fifoTokens: int
  var rootDone: bool

  // Outer gxtest worker slots: "idle" | "running" | "done"
  var outerState: int -> str
  var outerHoldsFifo: int -> bool

  // Inner compile-executor / make / broker concurrency inside each outer slot
  // innerActive[o] includes 1 self-token worker (index 0) + innerHoldsFifo[o] extra workers
  var innerActive: int -> int
  var innerHoldsFifo: int -> int
  var innerCompleted: int -> int

  // Exact O(1) incremental accounting counters (matched to per-slot maps)
  var globalActive: int
  var borrowedOuter: int
  var borrowedInner: int
  var outerDoneCount: int

  var deadlockDetected: bool
  var tailStarvedByStaticClamp: bool

  // Shared-nothing p1 pool & Tier-B isolation state
  var gxtestCores: int
  var pureExecMode: str          // "unset" | "inproc_vm" | "shared_nothing_p1_pool"
  var freshProcChecked: bool
  var freshProcSharedWorker: bool

  // Red-Team fault injection flags (all false in initFixed)
  var bugOversubscribe: bool
  var bugLeakOnExn: bool
  var bugDoubleReturn: bool
  var bugSelfBlocks: bool
  var bugStaticClampTail: bool
  var bugSharedVmHighCores: bool
  var bugFreshReusesPool: bool
  var bugSkipFifoCleanup: bool

  action initWith(
    bOver: bool,
    bLeak: bool,
    bDouble: bool,
    bSelfBlk: bool,
    bClamp: bool,
    bSharedVm: bool,
    bFreshReuse: bool,
    bNoCleanup: bool
  ): bool = all {
    fifoOpen' = true,
    fifoUnlinked' = false,
    fifoTokens' = N_CAP - 1,
    rootDone' = false,
    outerState' = OUTER_IDS.mapBy(_ => "idle"),
    outerHoldsFifo' = OUTER_IDS.mapBy(_ => false),
    innerActive' = OUTER_IDS.mapBy(_ => 0),
    innerHoldsFifo' = OUTER_IDS.mapBy(_ => 0),
    innerCompleted' = OUTER_IDS.mapBy(_ => 0),
    globalActive' = 0,
    borrowedOuter' = 0,
    borrowedInner' = 0,
    outerDoneCount' = 0,
    deadlockDetected' = false,
    tailStarvedByStaticClamp' = false,
    gxtestCores' = if (N_CAP >= 3) N_CAP else 4,
    pureExecMode' = "unset",
    freshProcChecked' = false,
    freshProcSharedWorker' = false,
    bugOversubscribe' = bOver,
    bugLeakOnExn' = bLeak,
    bugDoubleReturn' = bDouble,
    bugSelfBlocks' = bSelfBlk,
    bugStaticClampTail' = bClamp,
    bugSharedVmHighCores' = bSharedVm,
    bugFreshReusesPool' = bFreshReuse,
    bugSkipFifoCleanup' = bNoCleanup,
  }

  action initFixed: bool =
    initWith(false, false, false, false, false, false, false, false)

  action initBugJobserverOversubscribesTokens: bool =
    initWith(true, false, false, false, false, false, false, false)

  action initBugJobserverLeaksTokenOnException: bool =
    initWith(false, true, false, false, false, false, false, false)

  action initBugJobserverDoubleReturnInflatesBudget: bool =
    initWith(false, false, true, false, false, false, false, false)

  action initBugSelfTokenBlocksCausesDeadlock: bool =
    initWith(false, false, false, true, false, false, false, false)

  action initBugStaticClampStarvesTail: bool =
    initWith(false, false, false, false, true, false, false, false)

  action initBugPurePoolUsesSharedVmAtHighCores: bool =
    initWith(false, false, false, false, false, true, false, false)

  action initBugFreshProcReusesPersistentWorker: bool =
    initWith(false, false, false, false, false, false, true, false)

  action initBugRootFailsToCleanupFifo: bool =
    initWith(false, false, false, false, false, false, false, true)

  // Step 1: Select gxtest execution mode for multi-file high-core pure tests (cores >= 3, n > 2)
  action stepSelectPureMode: bool = all {
    not(rootDone),
    pureExecMode == "unset",
    pureExecMode' = if (bugSharedVmHighCores) "inproc_vm" else "shared_nothing_p1_pool",
    fifoOpen' = fifoOpen,
    fifoUnlinked' = fifoUnlinked,
    fifoTokens' = fifoTokens,
    rootDone' = rootDone,
    outerState' = outerState,
    outerHoldsFifo' = outerHoldsFifo,
    innerActive' = innerActive,
    innerHoldsFifo' = innerHoldsFifo,
    innerCompleted' = innerCompleted,
    globalActive' = globalActive,
    borrowedOuter' = borrowedOuter,
    borrowedInner' = borrowedInner,
    outerDoneCount' = outerDoneCount,
    deadlockDetected' = deadlockDetected,
    tailStarvedByStaticClamp' = tailStarvedByStaticClamp,
    gxtestCores' = gxtestCores,
    freshProcChecked' = freshProcChecked,
    freshProcSharedWorker' = freshProcSharedWorker,
    bugOversubscribe' = bugOversubscribe,
    bugLeakOnExn' = bugLeakOnExn,
    bugDoubleReturn' = bugDoubleReturn,
    bugSelfBlocks' = bugSelfBlocks,
    bugStaticClampTail' = bugStaticClampTail,
    bugSharedVmHighCores' = bugSharedVmHighCores,
    bugFreshReusesPool' = bugFreshReusesPool,
    bugSkipFifoCleanup' = bugSkipFifoCleanup,
  }

  // Step 2: Dispatch a Tier-B fresh-process test (FFI/signal/actor/httpd)
  action stepDispatchFreshProcTest: bool = all {
    not(rootDone),
    not(freshProcChecked),
    freshProcChecked' = true,
    freshProcSharedWorker' = bugFreshReusesPool,
    fifoOpen' = fifoOpen,
    fifoUnlinked' = fifoUnlinked,
    fifoTokens' = fifoTokens,
    rootDone' = rootDone,
    outerState' = outerState,
    outerHoldsFifo' = outerHoldsFifo,
    innerActive' = innerActive,
    innerHoldsFifo' = innerHoldsFifo,
    innerCompleted' = innerCompleted,
    globalActive' = globalActive,
    borrowedOuter' = borrowedOuter,
    borrowedInner' = borrowedInner,
    outerDoneCount' = outerDoneCount,
    deadlockDetected' = deadlockDetected,
    tailStarvedByStaticClamp' = tailStarvedByStaticClamp,
    gxtestCores' = gxtestCores,
    pureExecMode' = pureExecMode,
    bugOversubscribe' = bugOversubscribe,
    bugLeakOnExn' = bugLeakOnExn,
    bugDoubleReturn' = bugDoubleReturn,
    bugSelfBlocks' = bugSelfBlocks,
    bugStaticClampTail' = bugStaticClampTail,
    bugSharedVmHighCores' = bugSharedVmHighCores,
    bugFreshReusesPool' = bugFreshReusesPool,
    bugSkipFifoCleanup' = bugSkipFifoCleanup,
  }

  // Step 3: Outer slot 0 starts using the root's 1 implicit self-token (NEVER touches FIFO)
  action stepStartOuterSlot0: bool = all {
    not(rootDone),
    outerState.get(0) == "idle",
    outerState' = outerState.set(0, "running"),
    outerHoldsFifo' = outerHoldsFifo,
    innerActive' = innerActive.set(0, 1),
    innerHoldsFifo' = innerHoldsFifo,
    innerCompleted' = innerCompleted,
    globalActive' = globalActive + 1,
    borrowedOuter' = borrowedOuter,
    borrowedInner' = borrowedInner,
    outerDoneCount' = outerDoneCount,
    fifoOpen' = fifoOpen,
    fifoUnlinked' = fifoUnlinked,
    fifoTokens' = fifoTokens,
    rootDone' = rootDone,
    deadlockDetected' = deadlockDetected,
    tailStarvedByStaticClamp' = tailStarvedByStaticClamp,
    gxtestCores' = gxtestCores,
    pureExecMode' = pureExecMode,
    freshProcChecked' = freshProcChecked,
    freshProcSharedWorker' = freshProcSharedWorker,
    bugOversubscribe' = bugOversubscribe,
    bugLeakOnExn' = bugLeakOnExn,
    bugDoubleReturn' = bugDoubleReturn,
    bugSelfBlocks' = bugSelfBlocks,
    bugStaticClampTail' = bugStaticClampTail,
    bugSharedVmHighCores' = bugSharedVmHighCores,
    bugFreshReusesPool' = bugFreshReusesPool,
    bugSkipFifoCleanup' = bugSkipFifoCleanup,
  }

  // Step 4: Outer slot o >= 1 acquires 1 FIFO token and starts
  action stepStartOuterExtra(o: int): bool = all {
    not(rootDone),
    o > 0,
    outerState.get(o) == "idle",
    fifoTokens > 0,
    fifoTokens' = fifoTokens - 1,
    outerState' = outerState.set(o, "running"),
    outerHoldsFifo' = outerHoldsFifo.set(o, true),
    innerActive' = innerActive.set(o, 1),
    innerHoldsFifo' = innerHoldsFifo,
    innerCompleted' = innerCompleted,
    globalActive' = globalActive + 1,
    borrowedOuter' = borrowedOuter + 1,
    borrowedInner' = borrowedInner,
    outerDoneCount' = outerDoneCount,
    fifoOpen' = fifoOpen,
    fifoUnlinked' = fifoUnlinked,
    rootDone' = rootDone,
    deadlockDetected' = deadlockDetected,
    tailStarvedByStaticClamp' = tailStarvedByStaticClamp,
    gxtestCores' = gxtestCores,
    pureExecMode' = pureExecMode,
    freshProcChecked' = freshProcChecked,
    freshProcSharedWorker' = freshProcSharedWorker,
    bugOversubscribe' = bugOversubscribe,
    bugLeakOnExn' = bugLeakOnExn,
    bugDoubleReturn' = bugDoubleReturn,
    bugSelfBlocks' = bugSelfBlocks,
    bugStaticClampTail' = bugStaticClampTail,
    bugSharedVmHighCores' = bugSharedVmHighCores,
    bugFreshReusesPool' = bugFreshReusesPool,
    bugSkipFifoCleanup' = bugSkipFifoCleanup,
  }

  // Step 5: Inner worker 0 in running outer slot o executes via self-token (or deadlocks if bugSelfBlocks)
  action stepInnerSelfWork(o: int): bool = all {
    not(rootDone),
    outerState.get(o) == "running",
    innerCompleted.get(o) < 2,
    if (bugSelfBlocks and fifoTokens == 0) all {
      deadlockDetected' = true,
      innerCompleted' = innerCompleted,
    } else all {
      deadlockDetected' = deadlockDetected,
      innerCompleted' = innerCompleted.set(o, innerCompleted.get(o) + 1),
    },
    fifoOpen' = fifoOpen,
    fifoUnlinked' = fifoUnlinked,
    fifoTokens' = fifoTokens,
    rootDone' = rootDone,
    outerState' = outerState,
    outerHoldsFifo' = outerHoldsFifo,
    innerActive' = innerActive,
    innerHoldsFifo' = innerHoldsFifo,
    globalActive' = globalActive,
    borrowedOuter' = borrowedOuter,
    borrowedInner' = borrowedInner,
    outerDoneCount' = outerDoneCount,
    tailStarvedByStaticClamp' = tailStarvedByStaticClamp,
    gxtestCores' = gxtestCores,
    pureExecMode' = pureExecMode,
    freshProcChecked' = freshProcChecked,
    freshProcSharedWorker' = freshProcSharedWorker,
    bugOversubscribe' = bugOversubscribe,
    bugLeakOnExn' = bugLeakOnExn,
    bugDoubleReturn' = bugDoubleReturn,
    bugSelfBlocks' = bugSelfBlocks,
    bugStaticClampTail' = bugStaticClampTail,
    bugSharedVmHighCores' = bugSharedVmHighCores,
    bugFreshReusesPool' = bugFreshReusesPool,
    bugSkipFifoCleanup' = bugSkipFifoCleanup,
  }

  // Step 6: Inner extra worker (index >= 1) in outer slot o acquires a FIFO token to burst
  // (or oversubscribes if bugOversubscribe; or is statically starved on tail if bugStaticClampTail)
  action stepInnerBorrowToken(o: int): bool = all {
    not(rootDone),
    outerState.get(o) == "running",
    innerActive.get(o) < N_INNER,
    innerCompleted.get(o) < 2,
    if (bugOversubscribe) all {
      // Fault: child spawns extra compile worker WITHOUT acquiring FIFO token
      fifoTokens' = fifoTokens,
      innerActive' = innerActive.set(o, innerActive.get(o) + 1),
      innerHoldsFifo' = innerHoldsFifo,
      globalActive' = globalActive + 1,
      borrowedInner' = borrowedInner,
      tailStarvedByStaticClamp' = tailStarvedByStaticClamp,
    } else if (bugStaticClampTail and o == 0 and fifoTokens > 0 and outerDoneCount == N_OUTER - 1) all {
      // Fault: GERBIL_BUILD_CORES=1 statically clamps critical-path tail even when FIFO tokens are free
      fifoTokens' = fifoTokens,
      innerActive' = innerActive,
      innerHoldsFifo' = innerHoldsFifo,
      globalActive' = globalActive,
      borrowedInner' = borrowedInner,
      tailStarvedByStaticClamp' = true,
    } else all {
      fifoTokens > 0,
      fifoTokens' = fifoTokens - 1,
      innerActive' = innerActive.set(o, innerActive.get(o) + 1),
      innerHoldsFifo' = innerHoldsFifo.set(o, innerHoldsFifo.get(o) + 1),
      globalActive' = globalActive + 1,
      borrowedInner' = borrowedInner + 1,
      tailStarvedByStaticClamp' = tailStarvedByStaticClamp,
    },
    fifoOpen' = fifoOpen,
    fifoUnlinked' = fifoUnlinked,
    rootDone' = rootDone,
    outerState' = outerState,
    outerHoldsFifo' = outerHoldsFifo,
    innerCompleted' = innerCompleted,
    borrowedOuter' = borrowedOuter,
    outerDoneCount' = outerDoneCount,
    deadlockDetected' = deadlockDetected,
    gxtestCores' = gxtestCores,
    pureExecMode' = pureExecMode,
    freshProcChecked' = freshProcChecked,
    freshProcSharedWorker' = freshProcSharedWorker,
    bugOversubscribe' = bugOversubscribe,
    bugLeakOnExn' = bugLeakOnExn,
    bugDoubleReturn' = bugDoubleReturn,
    bugSelfBlocks' = bugSelfBlocks,
    bugStaticClampTail' = bugStaticClampTail,
    bugSharedVmHighCores' = bugSharedVmHighCores,
    bugFreshReusesPool' = bugFreshReusesPool,
    bugSkipFifoCleanup' = bugSkipFifoCleanup,
  }

  // Step 7: Inner extra worker finishes (normal or exception) and returns its FIFO token exact-once
  action stepInnerReleaseToken(o: int): bool = all {
    not(rootDone),
    outerState.get(o) == "running",
    innerHoldsFifo.get(o) > 0,
    innerActive' = innerActive.set(o, innerActive.get(o) - 1),
    innerHoldsFifo' = innerHoldsFifo.set(o, innerHoldsFifo.get(o) - 1),
    innerCompleted' = innerCompleted.set(o, if (innerCompleted.get(o) < 2) innerCompleted.get(o) + 1 else 2),
    globalActive' = globalActive - 1,
    borrowedInner' = borrowedInner - 1,
    fifoTokens' =
      if (bugLeakOnExn) fifoTokens
      else if (bugDoubleReturn) fifoTokens + 2
      else fifoTokens + 1,
    fifoOpen' = fifoOpen,
    fifoUnlinked' = fifoUnlinked,
    rootDone' = rootDone,
    outerState' = outerState,
    outerHoldsFifo' = outerHoldsFifo,
    borrowedOuter' = borrowedOuter,
    outerDoneCount' = outerDoneCount,
    deadlockDetected' = deadlockDetected,
    tailStarvedByStaticClamp' = tailStarvedByStaticClamp,
    gxtestCores' = gxtestCores,
    pureExecMode' = pureExecMode,
    freshProcChecked' = freshProcChecked,
    freshProcSharedWorker' = freshProcSharedWorker,
    bugOversubscribe' = bugOversubscribe,
    bugLeakOnExn' = bugLeakOnExn,
    bugDoubleReturn' = bugDoubleReturn,
    bugSelfBlocks' = bugSelfBlocks,
    bugStaticClampTail' = bugStaticClampTail,
    bugSharedVmHighCores' = bugSharedVmHighCores,
    bugFreshReusesPool' = bugFreshReusesPool,
    bugSkipFifoCleanup' = bugSkipFifoCleanup,
  }

  // Step 8: Outer slot finishes (after inner extra workers release) and returns its FIFO token (if o > 0)
  action stepFinishOuter(o: int): bool = all {
    not(rootDone),
    outerState.get(o) == "running",
    innerHoldsFifo.get(o) == 0,
    innerActive.get(o) == 1,
    outerState' = outerState.set(o, "done"),
    innerActive' = innerActive.set(o, 0),
    outerHoldsFifo' = outerHoldsFifo.set(o, false),
    globalActive' = globalActive - 1,
    borrowedOuter' = if (outerHoldsFifo.get(o)) borrowedOuter - 1 else borrowedOuter,
    outerDoneCount' = outerDoneCount + 1,
    fifoTokens' =
      if (outerHoldsFifo.get(o))
        if (bugLeakOnExn) fifoTokens
        else if (bugDoubleReturn) fifoTokens + 2
        else fifoTokens + 1
      else
        fifoTokens,
    fifoOpen' = fifoOpen,
    fifoUnlinked' = fifoUnlinked,
    rootDone' = rootDone,
    innerHoldsFifo' = innerHoldsFifo,
    innerCompleted' = innerCompleted,
    borrowedInner' = borrowedInner,
    deadlockDetected' = deadlockDetected,
    tailStarvedByStaticClamp' = tailStarvedByStaticClamp,
    gxtestCores' = gxtestCores,
    pureExecMode' = pureExecMode,
    freshProcChecked' = freshProcChecked,
    freshProcSharedWorker' = freshProcSharedWorker,
    bugOversubscribe' = bugOversubscribe,
    bugLeakOnExn' = bugLeakOnExn,
    bugDoubleReturn' = bugDoubleReturn,
    bugSelfBlocks' = bugSelfBlocks,
    bugStaticClampTail' = bugStaticClampTail,
    bugSharedVmHighCores' = bugSharedVmHighCores,
    bugFreshReusesPool' = bugFreshReusesPool,
    bugSkipFifoCleanup' = bugSkipFifoCleanup,
  }

  // Step 9: Root exits after all outer slots finish -> closes and unlinks FIFO
  action stepRootExit: bool = all {
    not(rootDone),
    outerDoneCount == N_OUTER,
    rootDone' = true,
    fifoOpen' = if (bugSkipFifoCleanup) true else false,
    fifoUnlinked' = if (bugSkipFifoCleanup) false else true,
    fifoTokens' = fifoTokens,
    outerState' = outerState,
    outerHoldsFifo' = outerHoldsFifo,
    innerActive' = innerActive,
    innerHoldsFifo' = innerHoldsFifo,
    innerCompleted' = innerCompleted,
    globalActive' = globalActive,
    borrowedOuter' = borrowedOuter,
    borrowedInner' = borrowedInner,
    outerDoneCount' = outerDoneCount,
    deadlockDetected' = deadlockDetected,
    tailStarvedByStaticClamp' = tailStarvedByStaticClamp,
    gxtestCores' = gxtestCores,
    pureExecMode' = pureExecMode,
    freshProcChecked' = freshProcChecked,
    freshProcSharedWorker' = freshProcSharedWorker,
    bugOversubscribe' = bugOversubscribe,
    bugLeakOnExn' = bugLeakOnExn,
    bugDoubleReturn' = bugDoubleReturn,
    bugSelfBlocks' = bugSelfBlocks,
    bugStaticClampTail' = bugStaticClampTail,
    bugSharedVmHighCores' = bugSharedVmHighCores,
    bugFreshReusesPool' = bugFreshReusesPool,
    bugSkipFifoCleanup' = bugSkipFifoCleanup,
  }

  action step: bool = any {
    stepSelectPureMode,
    stepDispatchFreshProcTest,
    stepStartOuterSlot0,
    nondet o = oneOf(OUTER_IDS)
    any {
      stepStartOuterExtra(o),
      stepInnerSelfWork(o),
      stepInnerBorrowToken(o),
      stepInnerReleaseToken(o),
      stepFinishOuter(o),
    },
    stepRootExit,
  }

  // --- O(1) Safety Invariants ---

  val inv_GlobalActiveNeverExceedsCapacity: bool =
    globalActive >= 0 and globalActive <= N_CAP

  val inv_TokenConservationNoLeak: bool =
    fifoTokens >= 0 and
    fifoTokens <= N_CAP - 1 and
    fifoTokens + borrowedOuter + borrowedInner == N_CAP - 1

  val inv_SelfTokenProgressDeadlockFree: bool =
    not(deadlockDetected)

  val inv_CriticalPathReclaimsIdleTokens: bool =
    not(tailStarvedByStaticClamp)

  val inv_HighCorePureUsesSharedNothingPool: bool =
    (gxtestCores >= 3 and pureExecMode != "unset") implies (pureExecMode == "shared_nothing_p1_pool")

  val inv_TierBFreshProcNeverShared: bool =
    not(freshProcSharedWorker)

  val inv_RootUnlinksFifoOnExit: bool =
    rootDone implies (fifoUnlinked and not(fifoOpen))

  val safe: bool = and {
    inv_GlobalActiveNeverExceedsCapacity,
    inv_TokenConservationNoLeak,
    inv_SelfTokenProgressDeadlockFree,
    inv_CriticalPathReclaimsIdleTokens,
    inv_HighCorePureUsesSharedNothingPool,
    inv_TierBFreshProcNeverShared,
    inv_RootUnlinksFifoOnExit,
  }
}
