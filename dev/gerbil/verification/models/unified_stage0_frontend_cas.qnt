// -*- mode: quint -*-
// Model 72: Unified Stage-0 Frontend Content-Addressed Cache
//
// Models two-level dependency-digested Stage-0 frontend caching
// (`.ssi`, `.ssxi.ss`, `.scm`, `~N.scm`, `static/*.scm`, and `jobs.sexp`)
// sharing the single build-scoped `:std/make/cas` store & `CasLease`:
//   1. inv_Stage0WaitActiveDepsBeforeLookup:
//        Active dependent module B never hashes/hits Stage-0 CAS before its
//        in-buildspec dependency A (including hidden macro deps) is completed.
//   2. inv_Stage0TransitiveDepAndIncludeSoundness:
//        Stage-0 CAS hits strictly match exact (srcVer, incVer, depVer, optVer).
//   3. inv_Stage0NonHermeticAndForceBypass:
//        Non-hermetic compile-time IO modules never cache/hit; `force:` never hits.
//   4. inv_Stage0WritableMaterializeBeforePublishAndJobs:
//        CAS hits materialize writable outputs with causal mtimes BEFORE
//        submitting native `gsc` jobs and BEFORE marking `completed`.
//   5. inv_Stage0FailedOrNeedDepsNeverCommits:
//        Failed expansions and `need-deps` replies never publish to CAS.
//   6. inv_Stage0NoMidExpandInputRaceCommit:
//        Mid-expansion input edits (`inputRaced`) refuse Stage-0 CAS commit.
//   7. inv_Stage0HitZeroWorkerSpawnAndSingleLease:
//        Stage-0 CAS ops run under active `CasLease`; pure CAS hits never
//        spawn Stage-0 `gxi` workers.
//   8. inv_Stage0OptAndDirIsolation:
//        Keys bind `(optVer, dirId)` so flag/libdir changes never collide.

module unified_stage0_frontend_cas {
  const N_MODS: int
  const FAULT_MODE: int

  pure val MODS: Set[int] = 1.to(N_MODS)
  // Module 1 = leaf library (may have include & macro/ssxi)
  // Module 2 = consumer depending on Module 1 (hidden or direct dep)
  // Module 3..N_MODS = independent (m == N_MODS is non-hermetic compile-time IO)

  pure def isNonHermetic(m: int): bool = (m == N_MODS)
  pure def dependsOn1(m: int): bool = (m == 2)

  // Key encoding: dir*100000 + m*10000 + opt*1000 + src*100 + inc*10 + dep
  pure def encodeS0Key(dir: int, m: int, opt: int, src: int, inc: int, dep: int): int =
    dir * 100000 + m * 10000 + opt * 1000 + src * 100 + inc * 10 + dep

  var round: int            // 0 -> 1 (build1) -> 2 (between) -> 3 (build2) -> 4 (done)
  var phase: str            // "idle", "running", "draining", "done", "aborted"
  var leaseActive: bool
  var forceBuild: bool
  var dirId: int            // 1 or 2
  var optVer: int           // 1 (optimize=#t) or 2 (optimize=#f)
  var srcVer: int           // 1 or 2 (module 1 source / ssxi / macro version)
  var incVer: int           // 1 or 2 (module 2 included file version)
  var inputRaced: bool
  var workersSpawned: int

  // CAS stores committed full keys
  var casS0Keys: Set[int]

  // Per-module Stage-0 state
  var mState: int -> str    // "idle", "pending", "mat_hit", "expanding", "done", "err"
  var mKeyUsed: int -> int
  var mFromCas: int -> bool
  var mWritable: int -> bool
  var mMaterialized: int -> bool
  var mJobsSubmitted: int -> bool

  // Fault / hazard latches
  var staleDepRead: bool
  var nonHermeticOrForceHit: bool
  var badCommit: bool
  var leaseViolation: bool
  var orderViolation: bool
  var unnecessaryWorker: bool

  pure def expectedKey(dir: int, m: int, opt: int, sv: int, iv: int): int =
    if (m == 1) encodeS0Key(dir, 1, opt, sv, 1, 0)
    else if (dependsOn1(m)) encodeS0Key(dir, m, opt, 1, iv, sv)
    else encodeS0Key(dir, m, opt, 1, 1, 0)

  action init: bool = all {
    round' = 0,
    phase' = "idle",
    leaseActive' = false,
    forceBuild' = false,
    dirId' = 1,
    optVer' = 1,
    srcVer' = 1,
    incVer' = 1,
    inputRaced' = false,
    workersSpawned' = 0,
    casS0Keys' = Set(),
    mState' = MODS.mapBy(_ => "idle"),
    mKeyUsed' = MODS.mapBy(_ => 0),
    mFromCas' = MODS.mapBy(_ => false),
    mWritable' = MODS.mapBy(_ => true),
    mMaterialized' = MODS.mapBy(_ => false),
    mJobsSubmitted' = MODS.mapBy(_ => false),
    staleDepRead' = false,
    nonHermeticOrForceHit' = false,
    badCommit' = false,
    leaseViolation' = false,
    orderViolation' = false,
    unnecessaryWorker' = false,
  }

  action startBuild: bool = all {
    (round == 0 or round == 2),
    phase == "idle",
    nondet f = Set(false, true).oneOf()
    val nextRound = if (round == 0) 1 else 3
    all {
      round' = nextRound,
      phase' = "running",
      leaseActive' = true,
      forceBuild' = f,
      inputRaced' = false,
      workersSpawned' = 0,
      mState' = MODS.mapBy(_ => "pending"),
      mKeyUsed' = MODS.mapBy(_ => 0),
      mFromCas' = MODS.mapBy(_ => false),
      mWritable' = MODS.mapBy(_ => true),
      mMaterialized' = MODS.mapBy(_ => false),
      mJobsSubmitted' = MODS.mapBy(_ => false),
      dirId' = dirId,
      optVer' = optVer,
      srcVer' = srcVer,
      incVer' = incVer,
      casS0Keys' = casS0Keys,
      staleDepRead' = staleDepRead,
      nonHermeticOrForceHit' = nonHermeticOrForceHit,
      badCommit' = badCommit,
      leaseViolation' = leaseViolation,
      orderViolation' = orderViolation,
      unnecessaryWorker' = unnecessaryWorker,
    }
  }

  // Stage-0 CAS lookup HIT for module m (step 1: lookup & materialize outputs)
  action s0CasHit(m: int): bool = {
    val depReady = (not(dependsOn1(m)) or mState.get(1) == "done")
    val bypass = (isNonHermetic(m) or forceBuild)
    val wantKey = expectedKey(dirId, m, optVer, srcVer, incVer)
    val staleIncOrDepKey = expectedKey(dirId, m, optVer, 1, 1)
    val staleOptOrDirKey = expectedKey(1, m, 1, srcVer, incVer)
    val hitKey =
      if (casS0Keys.contains(wantKey)) wantKey
      else if (FAULT_MODE == 2 and casS0Keys.contains(staleIncOrDepKey)) staleIncOrDepKey
      else if (FAULT_MODE == 8 and casS0Keys.contains(staleOptOrDirKey)) staleOptOrDirKey
      else 0
    val allowBypassHit = (FAULT_MODE == 3 and bypass)
    val allowEarlyDep = (FAULT_MODE == 1 and not(depReady))
    val spawnOnHit = (FAULT_MODE == 7)
    val skipMatBeforeDone = (FAULT_MODE == 4)
    all {
      phase == "running",
      mState.get(m) == "pending",
      hitKey != 0,
      (depReady or allowEarlyDep),
      (not(bypass) or allowBypassHit),
      mState' = mState.set(m, if (skipMatBeforeDone) "done" else "mat_hit"),
      mKeyUsed' = mKeyUsed.set(m, hitKey),
      mFromCas' = mFromCas.set(m, true),
      mWritable' = mWritable.set(m, not(skipMatBeforeDone)),
      mMaterialized' = mMaterialized.set(m, not(skipMatBeforeDone)),
      mJobsSubmitted' = mJobsSubmitted.set(m, skipMatBeforeDone),
      workersSpawned' = if (spawnOnHit) (workersSpawned + 1) else workersSpawned,
      staleDepRead' = (staleDepRead or not(depReady)),
      nonHermeticOrForceHit' = (nonHermeticOrForceHit or bypass),
      leaseViolation' = (leaseViolation or not(leaseActive)),
      orderViolation' = (orderViolation or skipMatBeforeDone),
      unnecessaryWorker' = (unnecessaryWorker or spawnOnHit),
      round' = round,
      phase' = phase,
      leaseActive' = leaseActive,
      forceBuild' = forceBuild,
      dirId' = dirId,
      optVer' = optVer,
      srcVer' = srcVer,
      incVer' = incVer,
      inputRaced' = inputRaced,
      casS0Keys' = casS0Keys,
      badCommit' = badCommit,
    }
  }

  // Finish Stage-0 CAS hit: after outputs are materialized, submit native jobs and mark done
  action s0CasHitPublish(m: int): bool = all {
    phase == "running",
    mState.get(m) == "mat_hit",
    mMaterialized.get(m),
    mState' = mState.set(m, "done"),
    mJobsSubmitted' = mJobsSubmitted.set(m, true),
    round' = round,
    phase' = phase,
    leaseActive' = leaseActive,
    forceBuild' = forceBuild,
    dirId' = dirId,
    optVer' = optVer,
    srcVer' = srcVer,
    incVer' = incVer,
    inputRaced' = inputRaced,
    workersSpawned' = workersSpawned,
    casS0Keys' = casS0Keys,
    mKeyUsed' = mKeyUsed,
    mFromCas' = mFromCas,
    mWritable' = mWritable,
    mMaterialized' = mMaterialized,
    staleDepRead' = staleDepRead,
    nonHermeticOrForceHit' = nonHermeticOrForceHit,
    badCommit' = badCommit,
    leaseViolation' = leaseViolation,
    orderViolation' = orderViolation,
    unnecessaryWorker' = unnecessaryWorker,
  }

  // Stage-0 CAS miss (or bypass): dispatch to Stage-0 worker
  action s0ExpandStart(m: int): bool = {
    val depReady = (not(dependsOn1(m)) or mState.get(1) == "done")
    val wantKey = expectedKey(dirId, m, optVer, srcVer, incVer)
    val canHit = (not(isNonHermetic(m)) and not(forceBuild) and casS0Keys.contains(wantKey))
    all {
      phase == "running",
      mState.get(m) == "pending",
      depReady,
      not(canHit),
      mState' = mState.set(m, "expanding"),
      mKeyUsed' = mKeyUsed.set(m, wantKey),
      mFromCas' = mFromCas.set(m, false),
      workersSpawned' = workersSpawned + 1,
      round' = round,
      phase' = phase,
      leaseActive' = leaseActive,
      forceBuild' = forceBuild,
      dirId' = dirId,
      optVer' = optVer,
      srcVer' = srcVer,
      incVer' = incVer,
      inputRaced' = inputRaced,
      casS0Keys' = casS0Keys,
      mWritable' = mWritable,
      mMaterialized' = mMaterialized,
      mJobsSubmitted' = mJobsSubmitted,
      staleDepRead' = staleDepRead,
      nonHermeticOrForceHit' = nonHermeticOrForceHit,
      badCommit' = badCommit,
      leaseViolation' = leaseViolation,
      orderViolation' = orderViolation,
      unnecessaryWorker' = unnecessaryWorker,
    }
  }

  // Mid-expansion input edit race while module 1 is actively expanding
  action midExpandInputRace: bool = all {
    phase == "running",
    mState.get(1) == "expanding",
    not(inputRaced),
    srcVer == 1,
    srcVer' = 2,
    inputRaced' = true,
    round' = round,
    phase' = phase,
    leaseActive' = leaseActive,
    forceBuild' = forceBuild,
    dirId' = dirId,
    optVer' = optVer,
    incVer' = incVer,
    workersSpawned' = workersSpawned,
    casS0Keys' = casS0Keys,
    mState' = mState,
    mKeyUsed' = mKeyUsed,
    mFromCas' = mFromCas,
    mWritable' = mWritable,
    mMaterialized' = mMaterialized,
    mJobsSubmitted' = mJobsSubmitted,
    staleDepRead' = staleDepRead,
    nonHermeticOrForceHit' = nonHermeticOrForceHit,
    badCommit' = badCommit,
    leaseViolation' = leaseViolation,
    orderViolation' = orderViolation,
    unnecessaryWorker' = unnecessaryWorker,
  }

  // Stage-0 expansion succeeds and optionally commits to CAS
  action s0ExpandFinishAndCommit(m: int): bool = {
    val nonHerm = isNonHermetic(m)
    val raced = (inputRaced and (m == 1 or m == 2))
    val shouldCommit =
      if (FAULT_MODE == 3) not(raced)
      else if (FAULT_MODE == 6) not(nonHerm)
      else (not(nonHerm) and not(raced))
    val nextLease = if (FAULT_MODE == 7) false else leaseActive
    all {
      phase == "running",
      mState.get(m) == "expanding",
      mState' = mState.set(m, "done"),
      mMaterialized' = mMaterialized.set(m, true),
      mWritable' = mWritable.set(m, true),
      mJobsSubmitted' = mJobsSubmitted.set(m, true),
      casS0Keys' = if (shouldCommit) casS0Keys.union(Set(mKeyUsed.get(m))) else casS0Keys,
      badCommit' = (badCommit or (shouldCommit and (nonHerm or raced))),
      leaseViolation' = (leaseViolation or (shouldCommit and not(nextLease))),
      leaseActive' = nextLease,
      round' = round,
      phase' = phase,
      forceBuild' = forceBuild,
      dirId' = dirId,
      optVer' = optVer,
      srcVer' = srcVer,
      incVer' = incVer,
      inputRaced' = inputRaced,
      workersSpawned' = workersSpawned,
      mKeyUsed' = mKeyUsed,
      mFromCas' = mFromCas,
      staleDepRead' = staleDepRead,
      nonHermeticOrForceHit' = nonHermeticOrForceHit,
      orderViolation' = orderViolation,
      unnecessaryWorker' = unnecessaryWorker,
    }
  }

  // Stage-0 expansion fails (syntax error / need-deps abort): NEVER commit!
  action s0ExpandFail(m: int): bool = {
    val commitOnErr = (FAULT_MODE == 5)
    all {
      phase == "running",
      mState.get(m) == "expanding",
      mState' = mState.set(m, "err"),
      phase' = "aborted",
      leaseActive' = false,
      casS0Keys' = if (commitOnErr) casS0Keys.union(Set(mKeyUsed.get(m))) else casS0Keys,
      badCommit' = (badCommit or commitOnErr),
      round' = round,
      forceBuild' = forceBuild,
      dirId' = dirId,
      optVer' = optVer,
      srcVer' = srcVer,
      incVer' = incVer,
      inputRaced' = inputRaced,
      workersSpawned' = workersSpawned,
      mKeyUsed' = mKeyUsed,
      mFromCas' = mFromCas,
      mWritable' = mWritable,
      mMaterialized' = mMaterialized,
      mJobsSubmitted' = mJobsSubmitted,
      staleDepRead' = staleDepRead,
      nonHermeticOrForceHit' = nonHermeticOrForceHit,
      leaseViolation' = leaseViolation,
      orderViolation' = orderViolation,
      unnecessaryWorker' = unnecessaryWorker,
    }
  }

  // Finish build once all modules are done, release lease, and allow edits before round 2
  action finishBuild: bool = all {
    phase == "running",
    MODS.forall(m => mState.get(m) == "done"),
    nondet nextDir = Set(dirId, 2).oneOf()
    nondet nextOpt = Set(optVer, 2).oneOf()
    nondet nextSrc = Set(srcVer, 2).oneOf()
    nondet nextInc = Set(incVer, 2).oneOf()
    all {
      round' = if (round == 1) 2 else 4,
      phase' = "idle",
      leaseActive' = false,
      dirId' = nextDir,
      optVer' = nextOpt,
      srcVer' = nextSrc,
      incVer' = nextInc,
      inputRaced' = false,
      mState' = MODS.mapBy(_ => "idle"),
      mKeyUsed' = MODS.mapBy(_ => 0),
      mFromCas' = MODS.mapBy(_ => false),
      mWritable' = MODS.mapBy(_ => true),
      mMaterialized' = MODS.mapBy(_ => false),
      mJobsSubmitted' = MODS.mapBy(_ => false),
      forceBuild' = forceBuild,
      workersSpawned' = workersSpawned,
      casS0Keys' = casS0Keys,
      staleDepRead' = staleDepRead,
      nonHermeticOrForceHit' = nonHermeticOrForceHit,
      badCommit' = badCommit,
      leaseViolation' = leaseViolation,
      orderViolation' = orderViolation,
      unnecessaryWorker' = unnecessaryWorker,
    }
  }

  action stutter: bool = all {
    (round == 4 or phase == "aborted"),
    round' = round,
    phase' = phase,
    leaseActive' = leaseActive,
    forceBuild' = forceBuild,
    dirId' = dirId,
    optVer' = optVer,
    srcVer' = srcVer,
    incVer' = incVer,
    inputRaced' = inputRaced,
    workersSpawned' = workersSpawned,
    casS0Keys' = casS0Keys,
    mState' = mState,
    mKeyUsed' = mKeyUsed,
    mFromCas' = mFromCas,
    mWritable' = mWritable,
    mMaterialized' = mMaterialized,
    mJobsSubmitted' = mJobsSubmitted,
    staleDepRead' = staleDepRead,
    nonHermeticOrForceHit' = nonHermeticOrForceHit,
    badCommit' = badCommit,
    leaseViolation' = leaseViolation,
    orderViolation' = orderViolation,
    unnecessaryWorker' = unnecessaryWorker,
  }

  action step: bool = any {
    startBuild,
    nondet m = MODS.oneOf()
    any {
      s0CasHit(m),
      s0CasHitPublish(m),
      s0ExpandStart(m),
      s0ExpandFinishAndCommit(m),
      s0ExpandFail(m),
    },
    midExpandInputRace,
    finishBuild,
    stutter,
  }

  // ===== 8 Safety Invariants =====

  val inv_Stage0WaitActiveDepsBeforeLookup: bool =
    not(staleDepRead)

  val inv_Stage0TransitiveDepAndIncludeSoundness: bool =
    MODS.forall(m =>
      not(mFromCas.get(m)) or
      (mState.get(m) != "mat_hit" and mState.get(m) != "done") or
      mKeyUsed.get(m) == expectedKey(dirId, m, optVer, srcVer, incVer))

  val inv_Stage0NonHermeticAndForceBypass: bool =
    not(nonHermeticOrForceHit) and
    not(casS0Keys.exists(k => (k / 10000) % 10 == N_MODS))

  val inv_Stage0WritableMaterializeBeforePublishAndJobs: bool =
    not(orderViolation) and
    MODS.forall(m =>
      mState.get(m) != "done" or
      (mMaterialized.get(m) and mWritable.get(m) and mJobsSubmitted.get(m)))

  val inv_Stage0FailedOrNeedDepsNeverCommits: bool =
    not(badCommit)

  val inv_Stage0NoMidExpandInputRaceCommit: bool =
    not(badCommit)

  val inv_Stage0HitZeroWorkerSpawnAndSingleLease: bool =
    not(leaseViolation) and not(unnecessaryWorker)

  val inv_Stage0OptAndDirIsolation: bool =
    MODS.forall(m =>
      not(mFromCas.get(m)) or
      (mState.get(m) != "mat_hit" and mState.get(m) != "done") or
      mKeyUsed.get(m) == expectedKey(dirId, m, optVer, srcVer, incVer))

  val safetyInv: bool = all {
    inv_Stage0WaitActiveDepsBeforeLookup,
    inv_Stage0TransitiveDepAndIncludeSoundness,
    inv_Stage0NonHermeticAndForceBypass,
    inv_Stage0WritableMaterializeBeforePublishAndJobs,
    inv_Stage0FailedOrNeedDepsNeverCommits,
    inv_Stage0NoMidExpandInputRaceCommit,
    inv_Stage0HitZeroWorkerSpawnAndSingleLease,
    inv_Stage0OptAndDirIsolation,
  }
}
