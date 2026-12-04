// Model 67 (M33): Process-Isolated Bounded-Heap Stage-0 Worker Pool,
// Memory- & Load-Weighted Closed-Loop AIMD Admission Governor, and
// Zero-Leak Hierarchical POSIX Jobserver Conservation.
//
// Proves the 3-pillar M33 architecture across:
//   1. Coordinator heap isolation (parent never retains expanded Stage-0 ASTs)
//   2. Bounded-heap Stage-0 worker recycling + one-shot overflow recovery
//   3. Closed-loop AIMD CPU/load & memory-weighted admission with guaranteed
//      forward-progress floor (slot 0 never starves under severe host pressure)
//   4. Exact-once FIFO jobserver token conservation across normal completion,
//      hidden-dep `need-deps` retries, and worker crashes/heap-overflows
//   5. Stage-0 worker pool teardown before native tail/final link

module bounded_stage0_and_pressure_admission {

  const N_CORES: int
  const N_STAGE0_CAP: int
  const N_MODS: int
  const RAM_BUDGET: int
  const WORKER_HEAP_CAP: int
  const MAX_JOBS_PER_WORKER: int

  // Bug mode: 0 = fixed, 1..12 = Red-Team fault injections
  var bugMode: int

  // Coordinator & Stage-0 worker pool state (compact flat maps for fast TLC & 1M sim)
  var coordHeap: int
  var wState: int -> str         // "dead" | "idle" | "busy"
  var wHeap: int -> int
  var wJobs: int -> int
  var wMod: int -> int           // -1 if none
  var wCap: int -> int
  var wExtra: int -> bool
  var wPolluted: int -> bool     // true if worker expanded uncompiled active .ss without recycling

  // Module pipeline state:
  // "pending" | "expanding" | "need_deps" | "stage0_done" | "native_active" | "done"
  var modStage: int -> str
  var modOvf: int -> int         // 0 = fresh, 1 = overflowed+boosted
  var modNatExtra: int -> bool
  var linked: bool

  // Pillar 2 & 3: Closed-loop AIMD Admission Governor + POSIX FIFO Jobserver
  var extMemUsed: int            // 0 .. RAM_BUDGET
  var wEff: int                  // 1 .. N_CORES
  var activeSlots: int           // total admitted active jobs (Stage 0 + Stage 1/2)
  var extraTokensHeld: int       // active extra FIFO tokens held (0 .. N_CORES - 1)
  var fifoFree: int              // free '+' bytes in POSIX FIFO
  var reservedMem: int           // memory units reserved by active admitted jobs
  var busyStage0: int            // O(1) count of busy Stage-0 workers
  var nativeReadyCount: int      // O(1) count of modules queued at stage0_done
  var violation: int             // 0 = none, 1..9 = safety & non-starvation breach codes

  val WORKERS = 0.to(N_STAGE0_CAP - 1)
  val MODS = 0.to(N_MODS - 1)

  // Two distinct hidden-dep modes (when N_MODS >= 4):
  //   - clean missing-before-load (e.g. "Cannot find library module"): safe warm reuse (wPolluted=false)
  //   - uncompiled-.ss hidden macro import (m == N_MODS - 1): pollutes phi=+1 state (MUST recycle!)
  def isCleanMissingDep(m: int): bool =
    N_MODS >= 4 and m == N_MODS - 2

  def isPollutingHiddenDep(m: int): bool =
    N_MODS >= 2 and m == N_MODS - 1

  def isHiddenDep(m: int): bool =
    isCleanMissingDep(m) or isPollutingHiddenDep(m)

  def hasHeavyAst(m: int): bool =
    N_MODS >= 2 and m == 1

  def jobMemOf(m: int): int =
    if (hasHeavyAst(m)) 3 else 1

  // 40% live-heap recycle watermark (prevents Gambit copying-GC thrashing cliff)
  def watermarkHeap(cap: int): int =
    if (cap <= 2) 1 else (cap * 2) / 5

  def availMemBudget(extMem: int): int =
    if (RAM_BUDGET > extMem) RAM_BUDGET - extMem else 0

  def allStage0Done(ms: int -> str): bool =
    0.to(N_MODS - 1).forall(m => ms.get(m) == "stage0_done" or ms.get(m) == "native_active" or ms.get(m) == "done")

  def allNativeDone(ms: int -> str): bool =
    0.to(N_MODS - 1).forall(m => ms.get(m) == "done")

  def anyWorkerAlive(ws: int -> str): bool =
    0.to(N_STAGE0_CAP - 1).exists(w => ws.get(w) != "dead")

  def stage0BackpressureCap: int =
    if (N_STAGE0_CAP <= 1) 1 else N_STAGE0_CAP / 2

  action initWithMode(bm: int): bool = all {
    bugMode' = bm,
    coordHeap' = 1,
    wState' = WORKERS.mapBy(_ => "dead"),
    wHeap' = WORKERS.mapBy(_ => 0),
    wJobs' = WORKERS.mapBy(_ => 0),
    wMod' = WORKERS.mapBy(_ => -1),
    wCap' = WORKERS.mapBy(_ => WORKER_HEAP_CAP),
    wExtra' = WORKERS.mapBy(_ => false),
    wPolluted' = WORKERS.mapBy(_ => false),
    modStage' = MODS.mapBy(_ => "pending"),
    modOvf' = MODS.mapBy(_ => 0),
    modNatExtra' = MODS.mapBy(_ => false),
    linked' = false,
    extMemUsed' = 0,
    wEff' = N_CORES,
    activeSlots' = 0,
    extraTokensHeld' = 0,
    fifoFree' = N_CORES - 1,
    reservedMem' = 0,
    busyStage0' = 0,
    nativeReadyCount' = 0,
    violation' = 0,
  }

  action initFixed: bool = initWithMode(0)
  action initBugInProcessAstLeak: bool = initWithMode(1)
  action initBugNoWorkerRecycle: bool = initWithMode(2)
  action initBugIgnoreAimdCap: bool = initWithMode(3)
  action initBugIgnoreMemBudget: bool = initWithMode(4)
  action initBugTokenLeakOnCrash: bool = initWithMode(5)
  action initBugCompileStaleHiddenDep: bool = initWithMode(6)
  action initBugOverflowLeaksSlot: bool = initWithMode(7)
  action initBugNoShutdownBeforeLink: bool = initWithMode(8)
  action initBugCpuLoadSelfStarvation: bool = initWithMode(9)
  action initBugStage0StarvesNativeQueue: bool = initWithMode(10)
  action initBugWarmReusePollutedWorker: bool = initWithMode(11)
  action initBugCyclicPreWaitDeadlock: bool = initWithMode(12)

  // Environment transition: 4 regimes:
  //   0 = healthy (load=0, extMem=0)
  //   1 = mem-squeeze with healthy CPU load (load=0, extMem=RAM_BUDGET/2)
  //   2 = severe CPU load + severe mem pressure (load=2, extMem=RAM_BUDGET-1)
  //   3 = high external CPU load WITH healthy RAM (load=2, extMem=0) — TCP-Vegas guard!
  action envPressureTick(regime: int): bool = {
    val newLoad = if (regime == 2 or regime == 3) 2 else 0
    val newExtMem =
      if (regime == 0 or regime == 3) 0
      else if (regime == 1) RAM_BUDGET / 2
      else RAM_BUDGET - 1
    val memLow = RAM_BUDGET / 3
    val avail = availMemBudget(newExtMem)
    val cpuFloor = if ((N_CORES * 2) / 3 >= 1) (N_CORES * 2) / 3 else 1
    val nextEff =
      if (avail < memLow)
        if (wEff / 2 >= 1) wEff / 2 else 1
      else if (newLoad == 2)
        if (bugMode == 9)
          if (wEff / 2 >= 1) wEff / 2 else 1
        else
          if (wEff / 2 >= cpuFloor) wEff / 2 else cpuFloor
      else if (avail < memLow * 2)
        if (wEff > 1) wEff - 1 else 1
      else
        if (wEff < N_CORES) wEff + 1 else N_CORES
    val cpuStarveBreach = (regime == 3 and avail >= memLow * 2 and wEff >= cpuFloor and nextEff < cpuFloor)
    all {
      not(linked),
      extMemUsed' = newExtMem,
      wEff' = nextEff,
      violation' = if (violation != 0) violation else if (cpuStarveBreach) 6 else 0,
      bugMode' = bugMode, coordHeap' = coordHeap,
      wState' = wState, wHeap' = wHeap, wJobs' = wJobs, wMod' = wMod,
      wCap' = wCap, wExtra' = wExtra, wPolluted' = wPolluted,
      modStage' = modStage, modOvf' = modOvf, modNatExtra' = modNatExtra,
      linked' = linked, activeSlots' = activeSlots,
      extraTokensHeld' = extraTokensHeld, fifoFree' = fifoFree,
      reservedMem' = reservedMem, busyStage0' = busyStage0,
      nativeReadyCount' = nativeReadyCount,
    }
  }

  // Pillar 1+2+3: Dispatch a pending (or ready need_deps) module to a Stage-0 worker
  action dispatchStage0(w: int, m: int): bool = {
    val needsExtra = activeSlots > 0
    val jobMem = jobMemOf(m)
    val avail = availMemBudget(extMemUsed)
    val aimdOk = not(needsExtra) or (activeSlots < wEff)
    val memOk = not(needsExtra) or (reservedMem + jobMem <= avail)
    val fifoOk = not(needsExtra) or (fifoFree >= 1)
    val elasticStage0Ok = (nativeReadyCount == 0) or (busyStage0 < stage0BackpressureCap)
    val boosted = modOvf.get(m) == 1
    val shouldRecycle =
      wState.get(w) == "idle" and bugMode != 2 and
      (wHeap.get(w) >= watermarkHeap(wCap.get(w)) or wJobs.get(w) >= MAX_JOBS_PER_WORKER or boosted or (wPolluted.get(w) and bugMode != 11))
    val baseHeap = if (wState.get(w) == "dead" or shouldRecycle) 0 else wHeap.get(w)
    val baseJobs = if (wState.get(w) == "dead" or shouldRecycle) 0 else wJobs.get(w)
    val basePolluted = if (wState.get(w) == "dead" or shouldRecycle) false else wPolluted.get(w)
    val newCap = if (boosted) WORKER_HEAP_CAP * 2 else WORKER_HEAP_CAP
    val preWaitBlocked =
      (bugMode == 12 and N_MODS >= 4 and m == 0 and modStage.get(2) == "pending") or
      (N_MODS >= 4 and m == 2 and modStage.get(0) == "pending" and bugMode == 12)
    val cyclicPreWaitBreach =
      bugMode == 12 and N_MODS >= 4 and modStage.get(0) == "pending" and modStage.get(2) == "pending"
    val nextViol =
      if (violation != 0) violation
      else if (cyclicPreWaitBreach) 9
      else if (not(aimdOk)) 1
      else if (not(memOk)) 2
      else if (not(elasticStage0Ok)) 7
      else if (basePolluted) 8
      else 0
    all {
      not(linked),
      not(preWaitBlocked),
      wState.get(w) != "busy",
      (modStage.get(m) == "pending" or
       (modStage.get(m) == "need_deps" and
        (modStage.get(0) == "stage0_done" or modStage.get(0) == "native_active" or modStage.get(0) == "done"))),
      activeSlots < N_CORES,
      fifoOk,
      (aimdOk or bugMode == 3),
      (memOk or bugMode == 4),
      (elasticStage0Ok or bugMode == 10),
      wState' = wState.set(w, "busy"),
      wHeap' = wHeap.set(w, baseHeap),
      wJobs' = wJobs.set(w, baseJobs),
      wMod' = wMod.set(w, m),
      wCap' = wCap.set(w, newCap),
      wExtra' = wExtra.set(w, needsExtra),
      wPolluted' = wPolluted.set(w, basePolluted),
      coordHeap' = if (bugMode == 1) coordHeap + jobMem else coordHeap,
      modStage' = modStage.set(m, "expanding"),
      activeSlots' = activeSlots + 1,
      extraTokensHeld' = if (needsExtra) extraTokensHeld + 1 else extraTokensHeld,
      fifoFree' = if (needsExtra) fifoFree - 1 else fifoFree,
      reservedMem' = reservedMem + jobMem,
      busyStage0' = busyStage0 + 1,
      nativeReadyCount' = nativeReadyCount,
      violation' = nextViol,
      bugMode' = bugMode, modOvf' = modOvf, modNatExtra' = modNatExtra,
      linked' = linked, extMemUsed' = extMemUsed, wEff' = wEff,
    }
  }

  // Stage-0 worker finishes expanding module
  action finishStage0(w: int): bool = {
    val m = wMod.get(w)
    val usedExtra = wExtra.get(w)
    val jobMem = jobMemOf(m)
    val dep0Done = (modStage.get(0) == "stage0_done" or modStage.get(0) == "native_active" or modStage.get(0) == "done")
    val missingHidden = isHiddenDep(m) and not(dep0Done)
    val missingPolluted = isPollutingHiddenDep(m) and not(dep0Done)
    val triggersOverflow = hasHeavyAst(m) and modOvf.get(m) == 0
    val boosted = modOvf.get(m) == 1
    val nextHeap = wHeap.get(w) + jobMem
    val nextJobs = wJobs.get(w) + 1
    val recycleNow = bugMode != 2 and
                     (boosted or nextHeap >= watermarkHeap(wCap.get(w)) or nextJobs >= MAX_JOBS_PER_WORKER)
    val recycleOnNeedDeps = missingPolluted and bugMode != 11
    all {
      wState.get(w) == "busy",
      if (missingHidden and bugMode != 6) all {
        wState' = wState.set(w, if (recycleOnNeedDeps) "dead" else "idle"),
        wHeap' = wHeap.set(w, if (recycleOnNeedDeps) 0 else wHeap.get(w)),
        wJobs' = wJobs.set(w, if (recycleOnNeedDeps) 0 else wJobs.get(w)),
        wCap' = if (recycleOnNeedDeps) wCap.set(w, WORKER_HEAP_CAP) else wCap,
        wPolluted' = wPolluted.set(w, if (recycleOnNeedDeps) false else missingPolluted),
        wMod' = wMod.set(w, -1),
        wExtra' = wExtra.set(w, false),
        modStage' = modStage.set(m, "need_deps"),
        activeSlots' = activeSlots - 1,
        extraTokensHeld' = if (usedExtra) extraTokensHeld - 1 else extraTokensHeld,
        fifoFree' = if (usedExtra) fifoFree + 1 else fifoFree,
        reservedMem' = reservedMem - jobMem,
        busyStage0' = busyStage0 - 1,
        nativeReadyCount' = nativeReadyCount,
        bugMode' = bugMode, coordHeap' = coordHeap, modOvf' = modOvf,
        modNatExtra' = modNatExtra, linked' = linked,
        extMemUsed' = extMemUsed, wEff' = wEff, violation' = violation,
      } else if (triggersOverflow) all {
        wState' = if (bugMode == 7) wState else wState.set(w, "dead"),
        wHeap' = if (bugMode == 7) wHeap else wHeap.set(w, 0),
        wJobs' = if (bugMode == 7) wJobs else wJobs.set(w, 0),
        wMod' = if (bugMode == 7) wMod else wMod.set(w, -1),
        wCap' = wCap.set(w, WORKER_HEAP_CAP),
        wExtra' = if (bugMode == 7) wExtra else wExtra.set(w, false),
        wPolluted' = if (bugMode == 7) wPolluted else wPolluted.set(w, false),
        modStage' = modStage.set(m, "pending"),
        modOvf' = modOvf.set(m, 1),
        activeSlots' = if (bugMode == 7) activeSlots else activeSlots - 1,
        extraTokensHeld' = if (usedExtra and bugMode != 7) extraTokensHeld - 1 else extraTokensHeld,
        fifoFree' = if (usedExtra and bugMode != 5 and bugMode != 7) fifoFree + 1 else fifoFree,
        reservedMem' = if (bugMode == 7) reservedMem else reservedMem - jobMem,
        busyStage0' = if (bugMode == 7) busyStage0 else busyStage0 - 1,
        nativeReadyCount' = nativeReadyCount,
        violation' = if (violation != 0) violation else if (bugMode == 7) 4 else 0,
        bugMode' = bugMode, coordHeap' = coordHeap, modNatExtra' = modNatExtra,
        linked' = linked, extMemUsed' = extMemUsed, wEff' = wEff,
      } else all {
        wState' = wState.set(w, if (recycleNow) "dead" else "idle"),
        wHeap' = wHeap.set(w, if (recycleNow) 0 else nextHeap),
        wJobs' = wJobs.set(w, if (recycleNow) 0 else nextJobs),
        wMod' = wMod.set(w, -1),
        wCap' = if (recycleNow) wCap.set(w, WORKER_HEAP_CAP) else wCap,
        wExtra' = wExtra.set(w, false),
        wPolluted' = wPolluted.set(w, false),
        modStage' = modStage.set(m, "stage0_done"),
        activeSlots' = activeSlots - 1,
        extraTokensHeld' = if (usedExtra) extraTokensHeld - 1 else extraTokensHeld,
        fifoFree' = if (usedExtra) fifoFree + 1 else fifoFree,
        reservedMem' = reservedMem - jobMem,
        busyStage0' = busyStage0 - 1,
        nativeReadyCount' = nativeReadyCount + 1,
        violation' = if (violation != 0) violation else if (missingHidden) 3 else 0,
        bugMode' = bugMode, coordHeap' = coordHeap, modOvf' = modOvf,
        modNatExtra' = modNatExtra, linked' = linked,
        extMemUsed' = extMemUsed, wEff' = wEff,
      }
    }
  }

  // Pillar 1 teardown: shutdown all idle Stage-0 workers as soon as Stage-0 work completes
  action shutdownStage0Pool: bool = all {
    allStage0Done(modStage),
    anyWorkerAlive(wState),
    WORKERS.forall(w => wState.get(w) != "busy"),
    bugMode != 8,
    wState' = WORKERS.mapBy(_ => "dead"),
    wHeap' = WORKERS.mapBy(_ => 0),
    wJobs' = WORKERS.mapBy(_ => 0),
    wCap' = WORKERS.mapBy(_ => WORKER_HEAP_CAP),
    wPolluted' = WORKERS.mapBy(_ => false),
    wMod' = wMod, wExtra' = wExtra,
    bugMode' = bugMode, coordHeap' = coordHeap, modStage' = modStage,
    modOvf' = modOvf, modNatExtra' = modNatExtra, linked' = linked,
    extMemUsed' = extMemUsed, wEff' = wEff, activeSlots' = activeSlots,
    extraTokensHeld' = extraTokensHeld, fifoFree' = fifoFree,
    reservedMem' = reservedMem, busyStage0' = busyStage0,
    nativeReadyCount' = nativeReadyCount, violation' = violation,
  }

  // Pillar 2+3: Admit Stage 1/2 native compilation under unified AIMD + memory + FIFO gate
  action startNativeJob(m: int): bool = {
    val needsExtra = activeSlots > 0
    val jobMem = jobMemOf(m)
    val avail = availMemBudget(extMemUsed)
    val aimdOk = not(needsExtra) or (activeSlots < wEff)
    val memOk = not(needsExtra) or (reservedMem + jobMem <= avail)
    val fifoOk = not(needsExtra) or (fifoFree >= 1)
    val nextViol =
      if (violation != 0) violation
      else if (not(aimdOk)) 1
      else if (not(memOk)) 2
      else 0
    all {
      modStage.get(m) == "stage0_done",
      activeSlots < N_CORES,
      fifoOk,
      (aimdOk or bugMode == 3),
      (memOk or bugMode == 4),
      modStage' = modStage.set(m, "native_active"),
      modNatExtra' = modNatExtra.set(m, needsExtra),
      activeSlots' = activeSlots + 1,
      extraTokensHeld' = if (needsExtra) extraTokensHeld + 1 else extraTokensHeld,
      fifoFree' = if (needsExtra) fifoFree - 1 else fifoFree,
      reservedMem' = reservedMem + jobMem,
      busyStage0' = busyStage0,
      nativeReadyCount' = nativeReadyCount - 1,
      violation' = nextViol,
      bugMode' = bugMode, coordHeap' = coordHeap, wState' = wState,
      wHeap' = wHeap, wJobs' = wJobs, wMod' = wMod, wCap' = wCap, wExtra' = wExtra, wPolluted' = wPolluted,
      modOvf' = modOvf, linked' = linked, extMemUsed' = extMemUsed, wEff' = wEff,
    }
  }

  action finishNativeJob(m: int): bool = {
    val usedExtra = modNatExtra.get(m)
    val jobMem = jobMemOf(m)
    all {
      modStage.get(m) == "native_active",
      modStage' = modStage.set(m, "done"),
      modNatExtra' = modNatExtra.set(m, false),
      activeSlots' = activeSlots - 1,
      extraTokensHeld' = if (usedExtra) extraTokensHeld - 1 else extraTokensHeld,
      fifoFree' = if (usedExtra) fifoFree + 1 else fifoFree,
      reservedMem' = reservedMem - jobMem,
      busyStage0' = busyStage0,
      nativeReadyCount' = nativeReadyCount,
      bugMode' = bugMode, coordHeap' = coordHeap, wState' = wState,
      wHeap' = wHeap, wJobs' = wJobs, wMod' = wMod, wCap' = wCap, wExtra' = wExtra, wPolluted' = wPolluted,
      modOvf' = modOvf, linked' = linked, extMemUsed' = extMemUsed, wEff' = wEff,
      violation' = violation,
    }
  }

  action finalLink: bool = all {
    not(linked),
    allNativeDone(modStage),
    activeSlots == 0,
    (not(anyWorkerAlive(wState)) or bugMode == 8),
    linked' = true,
    violation' = if (violation != 0) violation else if (anyWorkerAlive(wState)) 5 else 0,
    bugMode' = bugMode, coordHeap' = coordHeap, wState' = wState,
    wHeap' = wHeap, wJobs' = wJobs, wMod' = wMod, wCap' = wCap, wExtra' = wExtra, wPolluted' = wPolluted,
    modStage' = modStage, modOvf' = modOvf, modNatExtra' = modNatExtra,
    extMemUsed' = extMemUsed, wEff' = wEff, activeSlots' = activeSlots,
    extraTokensHeld' = extraTokensHeld, fifoFree' = fifoFree, reservedMem' = reservedMem,
    busyStage0' = busyStage0, nativeReadyCount' = nativeReadyCount,
  }

  action stutter: bool = all {
    linked,
    bugMode' = bugMode, coordHeap' = coordHeap, wState' = wState,
    wHeap' = wHeap, wJobs' = wJobs, wMod' = wMod, wCap' = wCap, wExtra' = wExtra, wPolluted' = wPolluted,
    modStage' = modStage, modOvf' = modOvf, modNatExtra' = modNatExtra,
    linked' = linked, extMemUsed' = extMemUsed, wEff' = wEff,
    activeSlots' = activeSlots, extraTokensHeld' = extraTokensHeld,
    fifoFree' = fifoFree, reservedMem' = reservedMem, busyStage0' = busyStage0,
    nativeReadyCount' = nativeReadyCount, violation' = violation,
  }

  action step: bool = any {
    nondet r = oneOf(Set(0, 1, 2, 3))
    envPressureTick(r),
    nondet w = oneOf(WORKERS)
    nondet m = oneOf(MODS)
    dispatchStage0(w, m),
    nondet w = oneOf(WORKERS)
    finishStage0(w),
    shutdownStage0Pool,
    nondet m = oneOf(MODS)
    startNativeJob(m),
    nondet m = oneOf(MODS)
    finishNativeJob(m),
    finalLink,
    stutter,
  }

  // ===== 8 Safety & Conservation Invariants =====
  val inv_CoordHeapBounded: bool = coordHeap <= 1

  val inv_WorkerHeapWithinCap: bool =
    WORKERS.forall(w =>
      (wState.get(w) == "dead" implies (wHeap.get(w) == 0 and wJobs.get(w) == 0)) and
      wHeap.get(w) <= wCap.get(w) and
      wJobs.get(w) <= MAX_JOBS_PER_WORKER
    )

  val inv_AdmittedConcurrencyWithinAimdCap: bool =
    violation != 1 and activeSlots >= 0 and activeSlots <= N_CORES and wEff >= 1 and wEff <= N_CORES

  val inv_MemoryBudgetNeverBreached: bool =
    violation != 2 and reservedMem >= 0

  val inv_JobserverTokenConserved: bool =
    fifoFree >= 0 and extraTokensHeld >= 0 and (fifoFree + extraTokensHeld == N_CORES - 1)

  val inv_HiddenDepNeverCompilesStale: bool = violation != 3
  val inv_OverflowRecoveredNoSlotLeak: bool = violation != 4
  val inv_Stage0ShutdownReclaimsRamBeforeLink: bool = violation != 5
  val inv_NoCpuLoadSelfStarvation: bool = violation != 6
  val inv_Stage0YieldsToNativeQueue: bool = violation != 7
  val inv_WarmReuseNeverPollutesExpander: bool = violation != 8
  val inv_PreWaitGraphAcyclic: bool = violation != 9

  val safe: bool = and {
    inv_CoordHeapBounded,
    inv_WorkerHeapWithinCap,
    inv_AdmittedConcurrencyWithinAimdCap,
    inv_MemoryBudgetNeverBreached,
    inv_JobserverTokenConserved,
    inv_HiddenDepNeverCompilesStale,
    inv_OverflowRecoveredNoSlotLeak,
    inv_Stage0ShutdownReclaimsRamBeforeLink,
    inv_NoCpuLoadSelfStarvation,
    inv_Stage0YieldsToNativeQueue,
    inv_WarmReuseNeverPollutesExpander,
    inv_PreWaitGraphAcyclic,
  }
}
