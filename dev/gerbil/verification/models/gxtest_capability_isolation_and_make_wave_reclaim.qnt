// -*- mode: quint -*-
// Model 58 (M24): Concrete Multi-Worker Capability-Aware gxtest Isolation
// (Direct + Transitive C-FFI & Global-Singleton Teardown Safety), Persistent
// Worker `:recycle` Watermark / Lingering-Thread Retirement, and Concrete
// Dependency-DAG Deadlock-Free `expand-sem` + Periodic GC Reclaim in `:std/make`.
//
// Parameterized by `(N_WORKERS, N_MODULES, EXPAND_CAP, RECLAIM_STRIDE)`:
//   - Exhaustive TLC (`ci4`): `N_WORKERS=2, N_MODULES=3, EXPAND_CAP=1, RECLAIM_STRIDE=2`
//     (strictest 1-permit circular-wait deadlock check on 3-module chain `0 <- 1 <- 2`
//      + concrete 2-worker persistent pool singleton-teardown hang check).
//   - Deep oversubscribed simulation (`1,000,000` traces):
//     `N_WORKERS=12, N_MODULES=8, EXPAND_CAP=3, RECLAIM_STRIDE=4`.
//
// Closes the abstraction gap where earlier models collapsed fresh isolated
// OS subprocesses (`--isolate`) and reused persistent `--worker-token` OS
// worker processes into a single "subprocess" bucket.
module gxtest_capability_isolation_and_make_wave_reclaim {

  const N_WORKERS: int
  const N_MODULES: int
  const EXPAND_CAP: int
  const RECLAIM_STRIDE: int

  pure val WORKERS: Set[int] = 0.to(N_WORKERS - 1)
  pure val MODULES: Set[int] = 0.to(N_MODULES - 1)
  pure val MAX_WORKER_JOBS: int = 2

  // Worker status encoding
  pure val W_DEAD: int        = 0
  pure val W_BUSY: int        = 1
  pure val W_IDLE_POOLED: int = 2

  // Process-global C-FFI / SMP singleton lifecycle inside a worker OS process
  pure val S_UNINIT: int   = 0
  pure val S_ALIVE: int    = 1
  pure val S_SHUTDOWN: int = 2

  // Test file capability classes
  pure val T_PURE: int           = 0 // Pure Scheme unit test
  pure val T_GLOBAL_CAP: int     = 1 // Hybrid `proc-files` global-capability test
  pure val T_DIRECT_FFI: int     = 2 // Direct `*/ffi`, `*/csrc/*`, `begin-ffi`, `shutdown-*`
  pure val T_TRANSITIVE_FFI: int = 3 // Test importing user module that transitively imports C-FFI

  // `:std/make` dependency-DAG module states (`m` depends on `m - 1` for `m > 0`)
  pure val M_INIT: int        = 0
  pure val M_EXPANDING: int   = 1
  pure val M_WAITING_DEP: int = 2
  pure val M_BUILDING: int    = 3
  pure val M_DONE: int        = 4

  type WorkerState = {
    status: int,
    singleton: int,
    bloated: bool,
    lingeringThreads: bool,
    jobsRun: int,
    runningKind: int
  }

  type BugMode =
    | NoBug
    | BugHybridProcPhaseReusesPool
    | BugParallelPoolRunsFfiTest
    | BugFfiImportMissedByClassifier
    | BugTransitiveFfiMissedByClassifier
    | BugReuseBloatedTestWorker
    | BugReuseDirtyThreadWorker
    | BugUnboundedExpandStorm
    | BugExpandSemHeldAcrossDepWait
    | BugSkipPeriodicMakeGc

  type State = {
    bug: BugMode,

    // Concrete multi-worker `gxtest` pool state
    workers: int -> WorkerState,
    ffiRanInPool: bool,
    globalCapRanInPool: bool,
    singletonHang: bool,
    reusedBloated: bool,
    reusedDirtyThreads: bool,
    exceededMaxJobs: bool,

    // Concrete multi-module `:std/make` DAG + `expand-sem` + periodic GC state
    modState: int -> int,
    modHoldsSem: int -> bool,
    builtModules: int,
    gcReclaims: int
  }

  var s: State

  pure val deadWorker: WorkerState = {
    status: W_DEAD,
    singleton: S_UNINIT,
    bloated: false,
    lingeringThreads: false,
    jobsRun: 0,
    runningKind: T_PURE
  }

  pure def initState(b: BugMode): State = {
    bug: b,
    workers: WORKERS.mapBy(_ => deadWorker),
    ffiRanInPool: false,
    globalCapRanInPool: false,
    singletonHang: false,
    reusedBloated: false,
    reusedDirtyThreads: false,
    exceededMaxJobs: false,
    modState: MODULES.mapBy(_ => M_INIT),
    modHoldsSem: MODULES.mapBy(_ => false),
    builtModules: 0,
    gcReclaims: 0
  }

  action init = { s' = initState(NoBug) }
  action initFixed = init

  // 9 Adversarial Red-Team Negative Control Initializers
  action initBugHybridProcPhaseReusesPool     = { s' = initState(BugHybridProcPhaseReusesPool) }
  action initBugParallelPoolRunsFfiTest       = { s' = initState(BugParallelPoolRunsFfiTest) }
  action initBugFfiImportMissedByClassifier   = { s' = initState(BugFfiImportMissedByClassifier) }
  action initBugTransitiveFfiMissedByClassifier = { s' = initState(BugTransitiveFfiMissedByClassifier) }
  action initBugReuseBloatedTestWorker        = { s' = initState(BugReuseBloatedTestWorker) }
  action initBugReuseDirtyThreadWorker        = { s' = initState(BugReuseDirtyThreadWorker) }
  action initBugUnboundedExpandStorm          = { s' = initState(BugUnboundedExpandStorm) }
  action initBugExpandSemHeldAcrossDepWait    = { s' = initState(BugExpandSemHeldAcrossDepWait) }
  action initBugSkipPeriodicMakeGc            = { s' = initState(BugSkipPeriodicMakeGc) }

  pure def activeExpandCount(st: State): int =
    MODULES.filter(m => st.modHoldsSem.get(m)).size()

  // ---- Part 1: Concrete Multi-Worker `gxtest` Capability Dispatch & Pool Reuse ----

  action dispatchTest(w: int, kind: int): bool = {
    val ws = s.workers.get(w)
    // Sound static + transitive classifier (`test-file-requires-process?`)
    val classifiedAsProc =
      if (kind == T_GLOBAL_CAP) true
      else if (kind == T_DIRECT_FFI) s.bug != BugFfiImportMissedByClassifier
      else if (kind == T_TRANSITIVE_FFI) s.bug != BugTransitiveFfiMissedByClassifier
      else false
    // Sound dispatch: ONLY pure tests may reuse persistent `--worker-token` pool workers.
    val routedToPool =
      if (kind == T_PURE) true
      else if (kind == T_GLOBAL_CAP) s.bug == BugHybridProcPhaseReusesPool
      else (not(classifiedAsProc) or s.bug == BugParallelPoolRunsFfiTest)

    if (not(routedToPool)) {
      // Fresh isolated OS subprocess (`run-single-isolated!`): clean process, fresh
      // singleton (`S_UNINIT`), exits after job -> zero cross-test contamination or hang.
      s' = s
    } else all {
      ws.status != W_BUSY,
      val isReused = ws.status == W_IDLE_POOLED
      // Concrete `kontinuum` P0 hang semantics: running an FFI/global-singleton test
      // on a reused worker whose process-global singleton was previously torn down
      // (`S_SHUTDOWN`) hangs permanently on `kevent` / dead pool!
      val triggersHang =
        isReused and
        (ws.singleton == S_SHUTDOWN) and
        (kind == T_DIRECT_FFI or kind == T_TRANSITIVE_FFI or kind == T_GLOBAL_CAP)
      val nextSingleton =
        if (isReused) ws.singleton
        else if (kind == T_PURE) S_UNINIT
        else S_ALIVE
      val nextJobs = if (isReused) ws.jobsRun + 1 else 1
      val nextW: WorkerState = {
        status: W_BUSY,
        singleton: nextSingleton,
        bloated: if (isReused) ws.bloated else false,
        lingeringThreads: if (isReused) ws.lingeringThreads else false,
        jobsRun: nextJobs,
        runningKind: kind
      }
      s' = {
        ...s,
        workers: s.workers.set(w, nextW),
        ffiRanInPool: s.ffiRanInPool or kind == T_DIRECT_FFI or kind == T_TRANSITIVE_FFI,
        globalCapRanInPool: s.globalCapRanInPool or kind == T_GLOBAL_CAP,
        singletonHang: s.singletonHang or triggersHang,
        reusedBloated: s.reusedBloated or (isReused and ws.bloated),
        reusedDirtyThreads: s.reusedDirtyThreads or (isReused and ws.lingeringThreads),
        exceededMaxJobs: s.exceededMaxJobs or (isReused and ws.jobsRun >= MAX_WORKER_JOBS)
      }
    }
  }

  // Persistent `--worker-token` worker completes a job, runs `(##gc)`, inspects
  // post-GC heap (> 50% `GAMBOPT` cap) & lingering threads in `tg`, and either
  // emits `:recycle` (retiring to `W_DEAD`) or returns cleanly to `W_IDLE_POOLED`.
  action completeWorkerJob(w: int, postGcBloated: bool, leakedThreads: bool): bool = {
    val ws = s.workers.get(w)
    all {
      ws.status == W_BUSY,
      val hitMaxJobs = ws.jobsRun >= MAX_WORKER_JOBS
      val mustRecycle =
        hitMaxJobs or
        (postGcBloated and s.bug != BugReuseBloatedTestWorker) or
        (leakedThreads and s.bug != BugReuseDirtyThreadWorker)
      // If an FFI/global-cap test erroneously ran inside the pool worker, its teardown
      // (`shutdown-default-smp-pool!`) leaves the worker's process-global singleton SHUTDOWN.
      val postSingleton =
        if (ws.runningKind == T_DIRECT_FFI or ws.runningKind == T_TRANSITIVE_FFI or ws.runningKind == T_GLOBAL_CAP)
          S_SHUTDOWN
        else ws.singleton
      val nextW: WorkerState =
        if (mustRecycle) deadWorker
        else {
          status: W_IDLE_POOLED,
          singleton: postSingleton,
          bloated: postGcBloated,
          lingeringThreads: leakedThreads,
          jobsRun: ws.jobsRun,
          runningKind: T_PURE
        }
      s' = {
        ...s,
        workers: s.workers.set(w, nextW)
      }
    }
  }

  // ---- Part 2: Concrete Dependency-DAG `:std/make` `expand-sem` & Periodic GC ----

  // Coordinator for module `m` acquires leaf-scoped `expand-sem` to call `import-module`.
  action makeAcquireExpand(m: int): bool = {
    val cur = activeExpandCount(s)
    all {
      s.modState.get(m) == M_INIT,
      (cur < EXPAND_CAP) or (s.bug == BugUnboundedExpandStorm and cur <= EXPAND_CAP),
      s' = {
        ...s,
        modState: s.modState.set(m, M_EXPANDING),
        modHoldsSem: s.modHoldsSem.set(m, true)
      }
    }
  }

  // Coordinator finishes `import-module`, releases `expand-sem` inside `unwind-protect`,
  // and transitions to `M_WAITING_DEP` (waiting on `completions[m - 1]` if `m > 0`).
  // Under `BugExpandSemHeldAcrossDepWait`, it keeps holding `expand-sem` across the wait!
  action makeFinishExpand(m: int): bool = all {
    s.modState.get(m) == M_EXPANDING,
    s' = {
      ...s,
      modState: s.modState.set(m, M_WAITING_DEP),
      modHoldsSem: s.modHoldsSem.set(m, s.bug == BugExpandSemHeldAcrossDepWait)
    }
  }

  // Coordinator sees dependency `m - 1` completed (`M_DONE`) (or `m == 0` has no dep)
  // and enqueues module `m` onto `workch` (`M_BUILDING`).
  action makeDepSatisfiedEnqueue(m: int): bool = all {
    s.modState.get(m) == M_WAITING_DEP,
    if (m == 0) true else (s.modState.get(m - 1) == M_DONE),
    s' = {
      ...s,
      modState: s.modState.set(m, M_BUILDING),
      modHoldsSem: s.modHoldsSem.set(m, false)
    }
  }

  // Build worker finishes compiling module `m`, posts `completions[m]`, and triggers
  // periodic `(##gc)` every `RECLAIM_STRIDE` built modules.
  action makeCompleteBuild(m: int): bool = all {
    s.modState.get(m) == M_BUILDING,
    val nextBuilt = s.builtModules + 1
    val doGc = ((nextBuilt % RECLAIM_STRIDE) == 0) and (s.bug != BugSkipPeriodicMakeGc)
    s' = {
      ...s,
      modState: s.modState.set(m, M_DONE),
      builtModules: nextBuilt,
      gcReclaims: if (doGc) s.gcReclaims + 1 else s.gcReclaims
    }
  }

  action step = any {
    nondet w = WORKERS.oneOf()
    nondet k = Set(T_PURE, T_GLOBAL_CAP, T_DIRECT_FFI, T_TRANSITIVE_FFI).oneOf()
    dispatchTest(w, k),

    nondet w = WORKERS.oneOf()
    nondet b = Set(false, true).oneOf()
    nondet l = Set(false, true).oneOf()
    completeWorkerJob(w, b, l),

    nondet m = MODULES.oneOf()
    makeAcquireExpand(m),

    nondet m = MODULES.oneOf()
    makeFinishExpand(m),

    nondet m = MODULES.oneOf()
    makeDepSatisfiedEnqueue(m),

    nondet m = MODULES.oneOf()
    makeCompleteBuild(m),
  }

  // ---- Concrete Safety & Deadlock-Freedom Invariants ----

  // 1. Zero cross-test global-singleton hang & zero FFI/global-cap execution in persistent pool
  val inv_GlobalCapAndFfiNeverSharePersistentWorker: bool =
    not(s.ffiRanInPool) and
    not(s.globalCapRanInPool) and
    not(s.singletonHang) and
    WORKERS.forall(w => s.workers.get(w).singleton != S_SHUTDOWN)

  // 2. No bloated, thread-leaking, or over-quota persistent worker is ever pooled or reused
  val inv_ContaminatedOrBloatedTestWorkerNeverReused: bool =
    not(s.reusedBloated) and
    not(s.reusedDirtyThreads) and
    not(s.exceededMaxJobs) and
    WORKERS.forall(w =>
      val ws = s.workers.get(w)
      (ws.status != W_IDLE_POOLED) or (not(ws.bloated) and not(ws.lingeringThreads) and ws.jobsRun < MAX_WORKER_JOBS)
    )

  // 3. `expand-sem` strictly bounded & concrete circular-wait deadlock-free across DAG `0 <- 1 <- ...`
  pure def makeCanProgress(st: State): bool =
    MODULES.exists(m =>
      val ms = st.modState.get(m)
      val depReady = if (m == 0) true else (st.modState.get(m - 1) == M_DONE)
      (ms == M_INIT and activeExpandCount(st) < EXPAND_CAP) or
      (ms == M_EXPANDING) or
      (ms == M_WAITING_DEP and depReady) or
      (ms == M_BUILDING)
    )

  val inv_ExpandSemBoundedAndDeadlockFree: bool =
    val cur = activeExpandCount(s)
    val allDone = MODULES.forall(m => s.modState.get(m) == M_DONE)
    and {
      cur >= 0,
      cur <= EXPAND_CAP,
      MODULES.forall(m => (s.modState.get(m) != M_WAITING_DEP) or not(s.modHoldsSem.get(m))),
      allDone or makeCanProgress(s)
    }

  // 4. Periodic `(##gc)` reclaim stays strictly locked to `builtModules / RECLAIM_STRIDE`
  val inv_PeriodicMakeReclaimConsistent: bool =
    s.gcReclaims == (s.builtModules / RECLAIM_STRIDE)

  val safe: bool = and {
    inv_GlobalCapAndFfiNeverSharePersistentWorker,
    inv_ContaminatedOrBloatedTestWorkerNeverReused,
    inv_ExpandSemBoundedAndDeadlockFree,
    inv_PeriodicMakeReclaimConsistent
  }
}
