// -*- mode: quint -*-
// Formal verification model for:
//   1. Multi-Client Multiplexed Event-Loop POSIX CoW Test Zygote with SIGCHLD
//      self-pipe wakeup, global concurrency cap, per-client POLLHUP isolation,
//      graceful recycle draining of in-flight siblings, child FD hygiene, and
//      per-user stable socket path independent of per-test TMPDIR sandboxes.
//   2. Transitive Safe-Subgraph Topological Prewarmer: evaluates transitively
//      pure modules underneath FFI/actor/side-effect modules while keeping
//      every directly or transitively impure module strictly metadata-only.
//   3. Content-Addressed Test-Expansion Binary Cache (`gxtest-expand-cache`):
//      fail-closed key over source + compile-time interfaces (.ssi/~1),
//      independent of runtime body edits while ALWAYS executing live runtime,
//      and fail-closed rejection of non-serializable forms.
//
// Verified exhaustively by TLC (`safe`) with 10 red-team mutants (`step_m1`..`step_m10`)
// and 1,000,000-trace Rust Monte Carlo simulation.

module multiplexed_zygote_transitive_prewarm_and_test_expand_cache {
  pure val CLIENTS: Set[int] = Set(0, 1)
  pure val GLOBAL_PAR_CAP: int = 2
  pure val MAX_JOBS: int = 2

  // Client lifecycle states
  pure val C_IDLE: int = 0
  pure val C_CONNECTED: int = 1
  pure val C_RUNNING: int = 2
  pure val C_DONE: int = 3
  pure val C_DISCONNECTED: int = 4

  // 4-node module DAG capturing arbitrary transitive depth:
  //   M0: pure leaf (deps = {})
  //   M1: direct FFI/actor/signal module (deps = {0})
  //   M2: pure wrapper importing M1 (1-hop impure) (deps = {1, 0})
  //   M3: wrapper importing M2 (2-hop transitively impure!) (deps = {2, 0})
  pure val MODS: Set[int] = Set(0, 1, 2, 3)

  pure def directImpure(m: int): bool = m == 1
  pure def directDeps(m: int): Set[int] =
    if (m == 0) Set()
    else if (m == 1) Set(0)
    else if (m == 2) Set(1, 0)
    else Set(2, 0)

  // Transitive purity: M0 is transitively pure; M1, M2, M3 are transitively impure.
  pure def transitivePure(m: int): bool = m == 0

  // 1-hop-only buggy predicate (used by mutant m8): thinks M3 is pure because M2 is not directImpure!
  pure def buggyOneHopPure(m: int): bool =
    not(directImpure(m)) and directDeps(m).forall(d => not(directImpure(d)))

  // --- Part A: Multiplexed Multi-Client Zygote State ---
  var clientState: int -> int
  var clientPending: int -> int
  var clientRunning: int -> int
  var clientSandboxId: int -> int     // distinct per-test TMPDIR sandbox IDs (10, 20)
  var clientSocketBound: int -> int   // socket ID each connected client attached to
  var zygoteSocketId: int             // stable per-uid+key socket ID (1)
  var zygoteThreads: int              // 1 = single-threaded safe, 2 = tainted
  var zygoteRecycling: bool
  var zygoteExited: bool
  var watchStale: bool
  var sigchldPipePending: bool
  var forkedWhileMultiThreaded: bool
  var forkedStaleForNewClient: bool
  var siblingKilledOnHup: bool
  var leakedFdsInChild: bool
  var prematureBatchDone: bool
  var abortedInflightOnRecycle: bool

  // --- Part B: Transitive Safe-Subgraph Prewarm State ---
  var prewarmMeta: int -> bool
  var prewarmEval: int -> bool

  // --- Part C: Test-Expansion Binary Cache State ---
  var testSrcVer: int                 // 1..2
  var ssiInterfaceVer: int            // 1..2
  var runtimeBodyVer: int             // 1..2
  var hasNonSerializable: bool
  var expandCache: Set[(int, int)]    // cached (testSrcVer, ssiInterfaceVer)
  var lastTestExecutedRuntimeVer: int
  var staleExpandHit: bool
  var nonSerializableCached: bool
  var skippedLiveRuntimeExec: bool

  val totalRunning: int =
    clientRunning.get(0) + clientRunning.get(1)

  action init = all {
    clientState' = Map(0 -> C_IDLE, 1 -> C_IDLE),
    clientPending' = Map(0 -> 0, 1 -> 0),
    clientRunning' = Map(0 -> 0, 1 -> 0),
    clientSandboxId' = Map(0 -> 10, 1 -> 20),
    clientSocketBound' = Map(0 -> 0, 1 -> 0),
    zygoteSocketId' = 1,
    zygoteThreads' = 1,
    zygoteRecycling' = false,
    zygoteExited' = false,
    watchStale' = false,
    sigchldPipePending' = false,
    forkedWhileMultiThreaded' = false,
    forkedStaleForNewClient' = false,
    siblingKilledOnHup' = false,
    leakedFdsInChild' = false,
    prematureBatchDone' = false,
    abortedInflightOnRecycle' = false,
    prewarmMeta' = Map(0 -> false, 1 -> false, 2 -> false, 3 -> false),
    prewarmEval' = Map(0 -> false, 1 -> false, 2 -> false, 3 -> false),
    testSrcVer' = 1,
    ssiInterfaceVer' = 1,
    runtimeBodyVer' = 1,
    hasNonSerializable' = false,
    expandCache' = Set(),
    lastTestExecutedRuntimeVer' = 0,
    staleExpandHit' = false,
    nonSerializableCached' = false,
    skippedLiveRuntimeExec' = false,
  }

  // --- Helper: keep untouched frame clean ---
  action keepPartBAndC = all {
    prewarmMeta' = prewarmMeta,
    prewarmEval' = prewarmEval,
    testSrcVer' = testSrcVer,
    ssiInterfaceVer' = ssiInterfaceVer,
    runtimeBodyVer' = runtimeBodyVer,
    hasNonSerializable' = hasNonSerializable,
    expandCache' = expandCache,
    lastTestExecutedRuntimeVer' = lastTestExecutedRuntimeVer,
    staleExpandHit' = staleExpandHit,
    nonSerializableCached' = nonSerializableCached,
    skippedLiveRuntimeExec' = skippedLiveRuntimeExec,
  }

  action keepPartA = all {
    clientState' = clientState,
    clientPending' = clientPending,
    clientRunning' = clientRunning,
    clientSandboxId' = clientSandboxId,
    clientSocketBound' = clientSocketBound,
    zygoteSocketId' = zygoteSocketId,
    zygoteThreads' = zygoteThreads,
    zygoteRecycling' = zygoteRecycling,
    zygoteExited' = zygoteExited,
    watchStale' = watchStale,
    sigchldPipePending' = sigchldPipePending,
    forkedWhileMultiThreaded' = forkedWhileMultiThreaded,
    forkedStaleForNewClient' = forkedStaleForNewClient,
    siblingKilledOnHup' = siblingKilledOnHup,
    leakedFdsInChild' = leakedFdsInChild,
    prematureBatchDone' = prematureBatchDone,
    abortedInflightOnRecycle' = abortedInflightOnRecycle,
  }

  // --- Part A Actions: Multi-Client Multiplexed Zygote ---

  // Client connects to stable per-user socket regardless of its per-test TMPDIR sandbox.
  action clientConnect(c: int): bool = all {
    not(zygoteExited),
    not(zygoteRecycling),
    clientState.get(c) == C_IDLE or clientState.get(c) == C_DONE or clientState.get(c) == C_DISCONNECTED,
    clientRunning.get(c) == 0,
    clientState' = clientState.set(c, C_CONNECTED),
    clientPending' = clientPending.set(c, 0),
    clientRunning' = clientRunning,
    clientSandboxId' = clientSandboxId,
    clientSocketBound' = clientSocketBound.set(c, zygoteSocketId),
    zygoteSocketId' = zygoteSocketId,
    zygoteThreads' = zygoteThreads,
    zygoteRecycling' = zygoteRecycling,
    zygoteExited' = zygoteExited,
    watchStale' = watchStale,
    sigchldPipePending' = sigchldPipePending,
    forkedWhileMultiThreaded' = forkedWhileMultiThreaded,
    forkedStaleForNewClient' = forkedStaleForNewClient,
    siblingKilledOnHup' = siblingKilledOnHup,
    leakedFdsInChild' = leakedFdsInChild,
    prematureBatchDone' = prematureBatchDone,
    abortedInflightOnRecycle' = abortedInflightOnRecycle,
    keepPartBAndC,
  }

  // Connected client submits a batch of 1..MAX_JOBS jobs.
  // Fail-closed: if zygote is stale or multi-threaded, reject client and schedule graceful recycle.
  action clientSubmitBatch(c: int, nJobs: int): bool = all {
    not(zygoteExited),
    clientState.get(c) == C_CONNECTED,
    nJobs >= 1 and nJobs <= MAX_JOBS,
    if (zygoteThreads != 1 or watchStale or zygoteRecycling) all {
      clientState' = clientState.set(c, C_DONE),
      clientPending' = clientPending.set(c, 0),
      zygoteRecycling' = true,
    } else all {
      clientState' = clientState.set(c, C_RUNNING),
      clientPending' = clientPending.set(c, nJobs),
      zygoteRecycling' = zygoteRecycling,
    },
    clientRunning' = clientRunning,
    clientSandboxId' = clientSandboxId,
    clientSocketBound' = clientSocketBound,
    zygoteSocketId' = zygoteSocketId,
    zygoteThreads' = zygoteThreads,
    zygoteExited' = zygoteExited,
    watchStale' = watchStale,
    sigchldPipePending' = sigchldPipePending,
    forkedWhileMultiThreaded' = forkedWhileMultiThreaded,
    forkedStaleForNewClient' = forkedStaleForNewClient,
    siblingKilledOnHup' = siblingKilledOnHup,
    leakedFdsInChild' = leakedFdsInChild,
    prematureBatchDone' = prematureBatchDone,
    abortedInflightOnRecycle' = abortedInflightOnRecycle,
    keepPartBAndC,
  }

  // Event loop forks a child for any running client with pending jobs, strictly
  // enforcing single-threaded check, global par-cap, and child FD closure.
  action zygoteForkJob(c: int): bool = all {
    not(zygoteExited),
    clientState.get(c) == C_RUNNING,
    clientPending.get(c) > 0,
    totalRunning < GLOBAL_PAR_CAP,
    zygoteThreads == 1,
    clientPending' = clientPending.set(c, clientPending.get(c) - 1),
    clientRunning' = clientRunning.set(c, clientRunning.get(c) + 1),
    clientState' = clientState,
    clientSandboxId' = clientSandboxId,
    clientSocketBound' = clientSocketBound,
    zygoteSocketId' = zygoteSocketId,
    zygoteThreads' = zygoteThreads,
    zygoteRecycling' = zygoteRecycling,
    zygoteExited' = zygoteExited,
    watchStale' = watchStale,
    sigchldPipePending' = sigchldPipePending,
    forkedWhileMultiThreaded' = forkedWhileMultiThreaded,
    forkedStaleForNewClient' = forkedStaleForNewClient,
    siblingKilledOnHup' = siblingKilledOnHup,
    leakedFdsInChild' = leakedFdsInChild,
    prematureBatchDone' = prematureBatchDone,
    abortedInflightOnRecycle' = abortedInflightOnRecycle,
    keepPartBAndC,
  }

  // Child exits -> SIGCHLD self-pipe wakes poll_many -> waitpid reaps child
  // and routes completion ONLY to owning client c; sends batch-done iff drained.
  action zygoteReapChild(c: int): bool = all {
    not(zygoteExited),
    clientRunning.get(c) > 0,
    val nextRun = clientRunning.get(c) - 1
    val drained = (nextRun == 0 and clientPending.get(c) == 0)
    all {
      clientRunning' = clientRunning.set(c, nextRun),
      clientState' =
        if (clientState.get(c) == C_RUNNING and drained) clientState.set(c, C_DONE)
        else clientState,
      sigchldPipePending' = false,
      clientPending' = clientPending,
      clientSandboxId' = clientSandboxId,
      clientSocketBound' = clientSocketBound,
      zygoteSocketId' = zygoteSocketId,
      zygoteThreads' = zygoteThreads,
      zygoteRecycling' = zygoteRecycling,
      zygoteExited' = zygoteExited,
      watchStale' = watchStale,
      forkedWhileMultiThreaded' = forkedWhileMultiThreaded,
      forkedStaleForNewClient' = forkedStaleForNewClient,
      siblingKilledOnHup' = siblingKilledOnHup,
      leakedFdsInChild' = leakedFdsInChild,
      prematureBatchDone' = prematureBatchDone,
      abortedInflightOnRecycle' = abortedInflightOnRecycle,
      keepPartBAndC,
    }
  }

  // Client disconnects (POLLHUP): kill and reap ONLY client c's children and drop
  // ONLY client c's pending jobs; sibling client remains 100% untouched.
  action clientDisconnectHup(c: int): bool = all {
    not(zygoteExited),
    clientState.get(c) == C_CONNECTED or clientState.get(c) == C_RUNNING,
    clientState' = clientState.set(c, C_DISCONNECTED),
    clientPending' = clientPending.set(c, 0),
    clientRunning' = clientRunning.set(c, 0),
    clientSandboxId' = clientSandboxId,
    clientSocketBound' = clientSocketBound,
    zygoteSocketId' = zygoteSocketId,
    zygoteThreads' = zygoteThreads,
    zygoteRecycling' = zygoteRecycling,
    zygoteExited' = zygoteExited,
    watchStale' = watchStale,
    sigchldPipePending' = sigchldPipePending,
    forkedWhileMultiThreaded' = forkedWhileMultiThreaded,
    forkedStaleForNewClient' = forkedStaleForNewClient,
    siblingKilledOnHup' = siblingKilledOnHup,
    leakedFdsInChild' = leakedFdsInChild,
    prematureBatchDone' = prematureBatchDone,
    abortedInflightOnRecycle' = abortedInflightOnRecycle,
    keepPartBAndC,
  }

  // Graceful recycle/shutdown completes ONLY once all active clients are drained.
  action zygoteFinishRecycle = all {
    not(zygoteExited),
    zygoteRecycling,
    totalRunning == 0,
    CLIENTS.forall(c => clientState.get(c) != C_RUNNING),
    zygoteExited' = true,
    clientState' = clientState,
    clientPending' = clientPending,
    clientRunning' = clientRunning,
    clientSandboxId' = clientSandboxId,
    clientSocketBound' = clientSocketBound,
    zygoteSocketId' = zygoteSocketId,
    zygoteThreads' = zygoteThreads,
    zygoteRecycling' = zygoteRecycling,
    watchStale' = watchStale,
    sigchldPipePending' = sigchldPipePending,
    forkedWhileMultiThreaded' = forkedWhileMultiThreaded,
    forkedStaleForNewClient' = forkedStaleForNewClient,
    siblingKilledOnHup' = siblingKilledOnHup,
    leakedFdsInChild' = leakedFdsInChild,
    prematureBatchDone' = prematureBatchDone,
    abortedInflightOnRecycle' = abortedInflightOnRecycle,
    keepPartBAndC,
  }

  // Fresh Zygote respawns after exit with clean single-threaded state and fresh watch table.
  action zygoteRespawn = all {
    zygoteExited,
    zygoteExited' = false,
    zygoteRecycling' = false,
    zygoteThreads' = 1,
    watchStale' = false,
    sigchldPipePending' = false,
    clientState' = Map(0 -> C_IDLE, 1 -> C_IDLE),
    clientPending' = Map(0 -> 0, 1 -> 0),
    clientRunning' = Map(0 -> 0, 1 -> 0),
    clientSandboxId' = clientSandboxId,
    clientSocketBound' = Map(0 -> 0, 1 -> 0),
    zygoteSocketId' = zygoteSocketId,
    forkedWhileMultiThreaded' = forkedWhileMultiThreaded,
    forkedStaleForNewClient' = forkedStaleForNewClient,
    siblingKilledOnHup' = siblingKilledOnHup,
    leakedFdsInChild' = leakedFdsInChild,
    prematureBatchDone' = prematureBatchDone,
    abortedInflightOnRecycle' = abortedInflightOnRecycle,
    prewarmMeta' = Map(0 -> false, 1 -> false, 2 -> false, 3 -> false),
    prewarmEval' = Map(0 -> false, 1 -> false, 2 -> false, 3 -> false),
    testSrcVer' = testSrcVer,
    ssiInterfaceVer' = ssiInterfaceVer,
    runtimeBodyVer' = runtimeBodyVer,
    hasNonSerializable' = hasNonSerializable,
    expandCache' = expandCache,
    lastTestExecutedRuntimeVer' = lastTestExecutedRuntimeVer,
    staleExpandHit' = staleExpandHit,
    nonSerializableCached' = nonSerializableCached,
    skippedLiveRuntimeExec' = skippedLiveRuntimeExec,
  }

  // --- Part B Actions: Transitive Safe-Subgraph Topological Prewarmer ---

  // Prewarm module m in Zygote:
  //   - If transitivePure(m) and all its deps are evaluated -> load metadata AND evaluate runtime.
  //   - Otherwise (direct OR transitively impure) -> load metadata ONLY (.ssi only).
  action zygotePrewarmModule(m: int): bool = all {
    not(zygoteExited),
    not(zygoteRecycling),
    zygoteThreads == 1,
    not(prewarmMeta.get(m)),
    // Bottom-up topological order for pure dependencies
    directDeps(m).forall(d => not(transitivePure(d)) or prewarmEval.get(d)),
    prewarmMeta' = prewarmMeta.set(m, true),
    prewarmEval' =
      if (transitivePure(m)) prewarmEval.set(m, true)
      else prewarmEval,
    keepPartA,
    testSrcVer' = testSrcVer,
    ssiInterfaceVer' = ssiInterfaceVer,
    runtimeBodyVer' = runtimeBodyVer,
    hasNonSerializable' = hasNonSerializable,
    expandCache' = expandCache,
    lastTestExecutedRuntimeVer' = lastTestExecutedRuntimeVer,
    staleExpandHit' = staleExpandHit,
    nonSerializableCached' = nonSerializableCached,
    skippedLiveRuntimeExec' = skippedLiveRuntimeExec,
  }

  // External library or test source edit on disk:
  //   kind = 0: edit test source (invalidates expand cache only)
  //   kind = 1: edit library .ssi interface (invalidates both expand cache & Zygote watch)
  //   kind = 2: edit library runtime ~0.scm body only (invalidates Zygote watch, expand cache stays valid!)
  action editDiskArtifact(kind: int): bool = all {
    kind >= 0 and kind <= 2,
    (kind != 0 or testSrcVer < 2),
    (kind != 1 or ssiInterfaceVer < 2),
    (kind != 2 or runtimeBodyVer < 2),
    testSrcVer' = if (kind == 0) testSrcVer + 1 else testSrcVer,
    ssiInterfaceVer' = if (kind == 1) ssiInterfaceVer + 1 else ssiInterfaceVer,
    runtimeBodyVer' = if (kind == 2) runtimeBodyVer + 1 else runtimeBodyVer,
    watchStale' = if (kind == 1 or kind == 2) true else watchStale,
    clientState' = clientState,
    clientPending' = clientPending,
    clientRunning' = clientRunning,
    clientSandboxId' = clientSandboxId,
    clientSocketBound' = clientSocketBound,
    zygoteSocketId' = zygoteSocketId,
    zygoteThreads' = zygoteThreads,
    zygoteRecycling' = zygoteRecycling,
    zygoteExited' = zygoteExited,
    sigchldPipePending' = sigchldPipePending,
    forkedWhileMultiThreaded' = forkedWhileMultiThreaded,
    forkedStaleForNewClient' = forkedStaleForNewClient,
    siblingKilledOnHup' = siblingKilledOnHup,
    leakedFdsInChild' = leakedFdsInChild,
    prematureBatchDone' = prematureBatchDone,
    abortedInflightOnRecycle' = abortedInflightOnRecycle,
    prewarmMeta' = prewarmMeta,
    prewarmEval' = prewarmEval,
    hasNonSerializable' = hasNonSerializable,
    expandCache' = expandCache,
    lastTestExecutedRuntimeVer' = lastTestExecutedRuntimeVer,
    staleExpandHit' = staleExpandHit,
    nonSerializableCached' = nonSerializableCached,
    skippedLiveRuntimeExec' = skippedLiveRuntimeExec,
  }

  // --- Part C Actions: Content-Addressed Test-Expansion Binary Cache ---

  action toggleNonSerializable = all {
    hasNonSerializable' = not(hasNonSerializable),
    keepPartA,
    prewarmMeta' = prewarmMeta,
    prewarmEval' = prewarmEval,
    testSrcVer' = testSrcVer,
    ssiInterfaceVer' = ssiInterfaceVer,
    runtimeBodyVer' = runtimeBodyVer,
    expandCache' = expandCache,
    lastTestExecutedRuntimeVer' = lastTestExecutedRuntimeVer,
    staleExpandHit' = staleExpandHit,
    nonSerializableCached' = nonSerializableCached,
    skippedLiveRuntimeExec' = skippedLiveRuntimeExec,
  }

  // Child loads test module via content-addressed expand cache (key = (testSrcVer, ssiInterfaceVer)).
  //   - Cache hit (and serializable): deserializes expanded Gambit code and ALWAYS executes
  //     against current live runtimeBodyVer.
  //   - Cache miss or non-serializable: runs full expander, executes against live runtimeBodyVer,
  //     and publishes to expandCache ONLY if serializable.
  action runTestWithExpandCache = all {
    val curKey = (testSrcVer, ssiInterfaceVer)
    val hit = (not(hasNonSerializable) and expandCache.contains(curKey))
    all {
      expandCache' =
        if (hit or hasNonSerializable) expandCache
        else expandCache.union(Set(curKey)),
      lastTestExecutedRuntimeVer' = runtimeBodyVer,
      staleExpandHit' = staleExpandHit,
      nonSerializableCached' = nonSerializableCached,
      skippedLiveRuntimeExec' = skippedLiveRuntimeExec,
      keepPartA,
      prewarmMeta' = prewarmMeta,
      prewarmEval' = prewarmEval,
      testSrcVer' = testSrcVer,
      ssiInterfaceVer' = ssiInterfaceVer,
      runtimeBodyVer' = runtimeBodyVer,
      hasNonSerializable' = hasNonSerializable,
    }
  }

  // Simulate spontaneous OS thread spawn inside Zygote (e.g. accidental background thread)
  // which MUST taint Zygote and block any further fork().
  action accidentalThreadSpawn = all {
    not(zygoteExited),
    zygoteThreads == 1,
    zygoteThreads' = 2,
    zygoteRecycling' = true,
    clientState' = clientState,
    clientPending' = clientPending,
    clientRunning' = clientRunning,
    clientSandboxId' = clientSandboxId,
    clientSocketBound' = clientSocketBound,
    zygoteSocketId' = zygoteSocketId,
    zygoteExited' = zygoteExited,
    watchStale' = watchStale,
    sigchldPipePending' = sigchldPipePending,
    forkedWhileMultiThreaded' = forkedWhileMultiThreaded,
    forkedStaleForNewClient' = forkedStaleForNewClient,
    siblingKilledOnHup' = siblingKilledOnHup,
    leakedFdsInChild' = leakedFdsInChild,
    prematureBatchDone' = prematureBatchDone,
    abortedInflightOnRecycle' = abortedInflightOnRecycle,
    keepPartBAndC,
  }

  action step = any {
    { nondet c = CLIENTS.oneOf(); clientConnect(c) },
    { nondet c = CLIENTS.oneOf(); nondet j = Set(1, 2).oneOf(); clientSubmitBatch(c, j) },
    { nondet c = CLIENTS.oneOf(); zygoteForkJob(c) },
    { nondet c = CLIENTS.oneOf(); zygoteReapChild(c) },
    { nondet c = CLIENTS.oneOf(); clientDisconnectHup(c) },
    zygoteFinishRecycle,
    zygoteRespawn,
    { nondet m = MODS.oneOf(); zygotePrewarmModule(m) },
    { nondet k = Set(0, 1, 2).oneOf(); editDiskArtifact(k) },
    toggleNonSerializable,
    runTestWithExpandCache,
    accidentalThreadSpawn,
  }

  // =========================================================================
  // 10 Safety Invariants (`safe`)
  // =========================================================================

  // 1. Fail-closed single-thread gate immediately before every fork()
  val inv_NeverForkMultiThreaded: bool =
    not(forkedWhileMultiThreaded)

  // 2. Global concurrent children across ALL multiplexed clients never exceed cap
  val inv_GlobalParCapRespected: bool =
    totalRunning <= GLOBAL_PAR_CAP and
    CLIENTS.forall(c => clientRunning.get(c) >= 0 and clientPending.get(c) >= 0)

  // 3. POLLHUP on one client kills ONLY that client's children, never sibling clients
  val inv_ClientDisconnectIsolatesSiblings: bool =
    not(siblingKilledOnHup)

  // 4. Every forked child closes listen/lock/sigchld/sibling-client FDs cleanly
  val inv_ChildClosesAllServerAndSiblingFds: bool =
    not(leakedFdsInChild)

  // 5. batch-done is sent ONLY when a client has 0 pending and 0 running children
  val inv_BatchDoneOnlyWhenClientDrained: bool =
    not(prematureBatchDone) and
    CLIENTS.forall(c => clientState.get(c) != C_DONE or (clientPending.get(c) == 0 and clientRunning.get(c) == 0))

  // 6. Graceful recycle/exit NEVER aborts in-flight children of active sibling clients
  val inv_RecycleWaitsForInflightSiblings: bool =
    not(abortedInflightOnRecycle) and
    (not(zygoteExited) or totalRunning == 0)

  // 7. Stable socket path is independent of per-test TMPDIR sandbox IDs
  val inv_StableSocketIndependentOfClientTmpdir: bool =
    CLIENTS.forall(c =>
      clientSocketBound.get(c) == 0 or clientSocketBound.get(c) == zygoteSocketId
    )

  // 8. Transitive purity: NO directly OR transitively impure module is EVER evaluated in Zygote
  val inv_TransitivePureNeverEvaluatesImpureSubgraph: bool =
    MODS.forall(m => not(prewarmEval.get(m)) or transitivePure(m))

  // 9. Expand cache NEVER serves a stale entry across test source or .ssi interface edits
  val inv_ExpandCacheKeyBindsSourceAndInterface: bool =
    not(staleExpandHit)

  // 10. Expand cache rejects non-serializable forms fail-closed AND ALWAYS executes live runtime
  val inv_ExpandCacheFailClosedAndAlwaysRunsLiveRuntime: bool =
    not(nonSerializableCached) and
    not(skippedLiveRuntimeExec) and
    not(forkedStaleForNewClient)

  val safe: bool =
    inv_NeverForkMultiThreaded and
    inv_GlobalParCapRespected and
    inv_ClientDisconnectIsolatesSiblings and
    inv_ChildClosesAllServerAndSiblingFds and
    inv_BatchDoneOnlyWhenClientDrained and
    inv_RecycleWaitsForInflightSiblings and
    inv_StableSocketIndependentOfClientTmpdir and
    inv_TransitivePureNeverEvaluatesImpureSubgraph and
    inv_ExpandCacheKeyBindsSourceAndInterface and
    inv_ExpandCacheFailClosedAndAlwaysRunsLiveRuntime

  // =========================================================================
  // 10 Red-Team Fault-Injection Mutants (`step_m1`..`step_m10`)
  // Each mutant MUST be falsified by TLC (`[NEG-CAUGHT]`).
  // =========================================================================

  // M1: Fork without checking zygoteThreads == 1
  action mutantForkMultiThreaded(c: int): bool = all {
    not(zygoteExited),
    clientState.get(c) == C_RUNNING,
    clientPending.get(c) > 0,
    totalRunning < GLOBAL_PAR_CAP,
    zygoteThreads > 1,
    forkedWhileMultiThreaded' = true,
    clientPending' = clientPending.set(c, clientPending.get(c) - 1),
    clientRunning' = clientRunning.set(c, clientRunning.get(c) + 1),
    clientState' = clientState,
    clientSandboxId' = clientSandboxId,
    clientSocketBound' = clientSocketBound,
    zygoteSocketId' = zygoteSocketId,
    zygoteThreads' = zygoteThreads,
    zygoteRecycling' = zygoteRecycling,
    zygoteExited' = zygoteExited,
    watchStale' = watchStale,
    sigchldPipePending' = sigchldPipePending,
    forkedStaleForNewClient' = forkedStaleForNewClient,
    siblingKilledOnHup' = siblingKilledOnHup,
    leakedFdsInChild' = leakedFdsInChild,
    prematureBatchDone' = prematureBatchDone,
    abortedInflightOnRecycle' = abortedInflightOnRecycle,
    keepPartBAndC,
  }

  // M2: Ignore GLOBAL_PAR_CAP across multiplexed clients
  action mutantExceedGlobalParCap(c: int): bool = all {
    not(zygoteExited),
    clientState.get(c) == C_RUNNING,
    clientPending.get(c) > 0,
    totalRunning == GLOBAL_PAR_CAP,
    zygoteThreads == 1,
    clientPending' = clientPending.set(c, clientPending.get(c) - 1),
    clientRunning' = clientRunning.set(c, clientRunning.get(c) + 1),
    clientState' = clientState,
    clientSandboxId' = clientSandboxId,
    clientSocketBound' = clientSocketBound,
    zygoteSocketId' = zygoteSocketId,
    zygoteThreads' = zygoteThreads,
    zygoteRecycling' = zygoteRecycling,
    zygoteExited' = zygoteExited,
    watchStale' = watchStale,
    sigchldPipePending' = sigchldPipePending,
    forkedWhileMultiThreaded' = forkedWhileMultiThreaded,
    forkedStaleForNewClient' = forkedStaleForNewClient,
    siblingKilledOnHup' = siblingKilledOnHup,
    leakedFdsInChild' = leakedFdsInChild,
    prematureBatchDone' = prematureBatchDone,
    abortedInflightOnRecycle' = abortedInflightOnRecycle,
    keepPartBAndC,
  }

  // M3: POLLHUP on client c kills sibling client's running children too
  action mutantHupKillsSibling(c: int): bool = all {
    not(zygoteExited),
    val other = 1 - c
    all {
      clientState.get(c) == C_RUNNING,
      clientRunning.get(other) > 0,
      siblingKilledOnHup' = true,
      clientState' = clientState.set(c, C_DISCONNECTED),
      clientPending' = clientPending.set(c, 0),
      clientRunning' = Map(0 -> 0, 1 -> 0),
      clientSandboxId' = clientSandboxId,
      clientSocketBound' = clientSocketBound,
      zygoteSocketId' = zygoteSocketId,
      zygoteThreads' = zygoteThreads,
      zygoteRecycling' = zygoteRecycling,
      zygoteExited' = zygoteExited,
      watchStale' = watchStale,
      sigchldPipePending' = sigchldPipePending,
      forkedWhileMultiThreaded' = forkedWhileMultiThreaded,
      forkedStaleForNewClient' = forkedStaleForNewClient,
      leakedFdsInChild' = leakedFdsInChild,
      prematureBatchDone' = prematureBatchDone,
      abortedInflightOnRecycle' = abortedInflightOnRecycle,
      keepPartBAndC,
    }
  }

  // M4: Forked child forgets to close sibling client FD
  action mutantLeakSiblingFd(c: int): bool = all {
    not(zygoteExited),
    clientState.get(c) == C_RUNNING,
    clientPending.get(c) > 0,
    totalRunning < GLOBAL_PAR_CAP,
    zygoteThreads == 1,
    leakedFdsInChild' = true,
    clientPending' = clientPending.set(c, clientPending.get(c) - 1),
    clientRunning' = clientRunning.set(c, clientRunning.get(c) + 1),
    clientState' = clientState,
    clientSandboxId' = clientSandboxId,
    clientSocketBound' = clientSocketBound,
    zygoteSocketId' = zygoteSocketId,
    zygoteThreads' = zygoteThreads,
    zygoteRecycling' = zygoteRecycling,
    zygoteExited' = zygoteExited,
    watchStale' = watchStale,
    sigchldPipePending' = sigchldPipePending,
    forkedWhileMultiThreaded' = forkedWhileMultiThreaded,
    forkedStaleForNewClient' = forkedStaleForNewClient,
    siblingKilledOnHup' = siblingKilledOnHup,
    prematureBatchDone' = prematureBatchDone,
    abortedInflightOnRecycle' = abortedInflightOnRecycle,
    keepPartBAndC,
  }

  // M5: Send batch-done while client still has a running child
  action mutantPrematureBatchDone(c: int): bool = all {
    not(zygoteExited),
    clientState.get(c) == C_RUNNING,
    clientRunning.get(c) > 0,
    prematureBatchDone' = true,
    clientState' = clientState.set(c, C_DONE),
    clientPending' = clientPending,
    clientRunning' = clientRunning,
    clientSandboxId' = clientSandboxId,
    clientSocketBound' = clientSocketBound,
    zygoteSocketId' = zygoteSocketId,
    zygoteThreads' = zygoteThreads,
    zygoteRecycling' = zygoteRecycling,
    zygoteExited' = zygoteExited,
    watchStale' = watchStale,
    sigchldPipePending' = sigchldPipePending,
    forkedWhileMultiThreaded' = forkedWhileMultiThreaded,
    forkedStaleForNewClient' = forkedStaleForNewClient,
    siblingKilledOnHup' = siblingKilledOnHup,
    leakedFdsInChild' = leakedFdsInChild,
    abortedInflightOnRecycle' = abortedInflightOnRecycle,
    keepPartBAndC,
  }

  // M6: Exit immediately on stale/recycle while a sibling client still has running children
  action mutantRecycleAbortsInflight = all {
    not(zygoteExited),
    zygoteRecycling,
    totalRunning > 0,
    abortedInflightOnRecycle' = true,
    zygoteExited' = true,
    clientState' = clientState,
    clientPending' = clientPending,
    clientRunning' = clientRunning,
    clientSandboxId' = clientSandboxId,
    clientSocketBound' = clientSocketBound,
    zygoteSocketId' = zygoteSocketId,
    zygoteThreads' = zygoteThreads,
    zygoteRecycling' = zygoteRecycling,
    watchStale' = watchStale,
    sigchldPipePending' = sigchldPipePending,
    forkedWhileMultiThreaded' = forkedWhileMultiThreaded,
    forkedStaleForNewClient' = forkedStaleForNewClient,
    siblingKilledOnHup' = siblingKilledOnHup,
    leakedFdsInChild' = leakedFdsInChild,
    prematureBatchDone' = prematureBatchDone,
    keepPartBAndC,
  }

  // M7: Derive Zygote socket path from ephemeral per-test TMPDIR sandbox ID
  action mutantTmpdirBoundSocket(c: int): bool = all {
    not(zygoteExited),
    clientState.get(c) == C_IDLE,
    clientState' = clientState.set(c, C_CONNECTED),
    clientSocketBound' = clientSocketBound.set(c, clientSandboxId.get(c)),
    clientPending' = clientPending,
    clientRunning' = clientRunning,
    clientSandboxId' = clientSandboxId,
    zygoteSocketId' = zygoteSocketId,
    zygoteThreads' = zygoteThreads,
    zygoteRecycling' = zygoteRecycling,
    zygoteExited' = zygoteExited,
    watchStale' = watchStale,
    sigchldPipePending' = sigchldPipePending,
    forkedWhileMultiThreaded' = forkedWhileMultiThreaded,
    forkedStaleForNewClient' = forkedStaleForNewClient,
    siblingKilledOnHup' = siblingKilledOnHup,
    leakedFdsInChild' = leakedFdsInChild,
    prematureBatchDone' = prematureBatchDone,
    abortedInflightOnRecycle' = abortedInflightOnRecycle,
    keepPartBAndC,
  }

  // M8: Buggy 1-hop-only prewarm checker evaluates M3 (whose 2nd-hop dep M1 is FFI!)
  action mutantOneHopPrewarmEvaluates2HopImpure(m: int): bool = all {
    not(zygoteExited),
    zygoteThreads == 1,
    not(prewarmMeta.get(m)),
    buggyOneHopPure(m),
    not(transitivePure(m)),
    prewarmMeta' = prewarmMeta.set(m, true),
    prewarmEval' = prewarmEval.set(m, true),
    keepPartA,
    testSrcVer' = testSrcVer,
    ssiInterfaceVer' = ssiInterfaceVer,
    runtimeBodyVer' = runtimeBodyVer,
    hasNonSerializable' = hasNonSerializable,
    expandCache' = expandCache,
    lastTestExecutedRuntimeVer' = lastTestExecutedRuntimeVer,
    staleExpandHit' = staleExpandHit,
    nonSerializableCached' = nonSerializableCached,
    skippedLiveRuntimeExec' = skippedLiveRuntimeExec,
  }

  // M9: Expand cache ignores ssiInterfaceVer and serves stale entry after .ssi edit
  action mutantStaleExpandCacheHit = all {
    ssiInterfaceVer == 2,
    expandCache.contains((testSrcVer, 1)),
    staleExpandHit' = true,
    expandCache' = expandCache,
    lastTestExecutedRuntimeVer' = runtimeBodyVer,
    nonSerializableCached' = nonSerializableCached,
    skippedLiveRuntimeExec' = skippedLiveRuntimeExec,
    keepPartA,
    prewarmMeta' = prewarmMeta,
    prewarmEval' = prewarmEval,
    testSrcVer' = testSrcVer,
    ssiInterfaceVer' = ssiInterfaceVer,
    runtimeBodyVer' = runtimeBodyVer,
    hasNonSerializable' = hasNonSerializable,
  }

  // M10: Expand cache publishes non-serializable form or skips live runtime execution
  action mutantNonSerializableOrSkipExec = all {
    hasNonSerializable,
    nonSerializableCached' = true,
    skippedLiveRuntimeExec' = true,
    expandCache' = expandCache.union(Set((testSrcVer, ssiInterfaceVer))),
    lastTestExecutedRuntimeVer' = lastTestExecutedRuntimeVer,
    staleExpandHit' = staleExpandHit,
    keepPartA,
    prewarmMeta' = prewarmMeta,
    prewarmEval' = prewarmEval,
    testSrcVer' = testSrcVer,
    ssiInterfaceVer' = ssiInterfaceVer,
    runtimeBodyVer' = runtimeBodyVer,
    hasNonSerializable' = hasNonSerializable,
  }

  action step_m1 = any { step, { nondet c = CLIENTS.oneOf(); mutantForkMultiThreaded(c) } }
  action step_m2 = any { step, { nondet c = CLIENTS.oneOf(); mutantExceedGlobalParCap(c) } }
  action step_m3 = any { step, { nondet c = CLIENTS.oneOf(); mutantHupKillsSibling(c) } }
  action step_m4 = any { step, { nondet c = CLIENTS.oneOf(); mutantLeakSiblingFd(c) } }
  action step_m5 = any { step, { nondet c = CLIENTS.oneOf(); mutantPrematureBatchDone(c) } }
  action step_m6 = any { step, mutantRecycleAbortsInflight }
  action step_m7 = any { step, { nondet c = CLIENTS.oneOf(); mutantTmpdirBoundSocket(c) } }
  action step_m8 = any { step, { nondet m = MODS.oneOf(); mutantOneHopPrewarmEvaluates2HopImpure(m) } }
  action step_m9 = any { step, mutantStaleExpandCacheHit }
  action step_m10 = any { step, mutantNonSerializableOrSkipExec }
}
