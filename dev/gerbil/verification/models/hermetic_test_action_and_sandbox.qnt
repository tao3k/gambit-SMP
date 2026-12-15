// Parameterized Quint formal model (Model 37):
// Red-Team vs Blue-Team verification of B6_HermeticTestEngine:
//   - Tests as first-class Memo/CAS action nodes sharing transitive post-cutoff
//     module digests + declared fixture digests + runtime ABI + whitelisted env.
//   - Automatic Isolation Classification (zero hardcoded test-name lists):
//       * Pure tests execute on warm supervised :std/actor/nursery workers.
//       * Tests declaring `isolation: 'process` OR transitively importing a module
//         tagged with an OS-process-global capability (:std/os/signal, :std/os/process,
//         :std/foreign) automatically execute in an isolated OS subprocess.
//   - Crash Quarantine: any actor worker experiencing a crash/fault is retired and
//     replaced before executing any sibling pure test.
//   - Strict Failure Non-Caching: non-passing verdicts NEVER enter B3 CAS.
//
// Red-Team negative controls (all 7 must be caught by TLC):
//   1. initBug_CacheFailureVerdict              (failing test cached in CAS as stale verdict)
//   2. initBug_IgnoreFixtureDigest              (fixture edit v1->v2 hits stale .pass receipt)
//   3. initBug_RunGlobalCapInSharedActor        (OS-global capability test runs inside shared actor)
//   4. initBug_ReusePoisonedActorAfterCrash     (sibling test runs on dirty/crashed actor worker)
//   5. initBug_IgnoreRuntimeAbiInTestKey        (runtime ABI bump v1->v2 hits stale .pass receipt)
//   6. initBug_TestIgnoresRuntimeBodyDigest     (test binds only to .ssi interface, missing ~0 body edit!)
//   7. initBug_IgnoreWhitelistedEnvInTestKey    (whitelisted env v1->v2 hits stale .pass receipt!)

module hermetic_test_action_and_sandbox {
  // Scenarios:
  //   1: Pure failing test (T_PURE fails in E1 -> must NOT cache; fixed in E2 -> passes)
  //   2: Fixture mutation (T_PURE passes in E1; declared fixture v1->v2 breaks T_PURE in E2)
  //   3: OS-global capability import (T_SYS imports :std/os/signal capability -> MUST use subprocess)
  //   4: Warm actor crash quarantine (T_CRASH crashes actor in E1; T_SIBLING runs next -> must use clean actor)
  //   5: Runtime ABI bump (T_PURE passes in E1; Gambit runtime ABI v1->v2 invalidates CAS in E2)
  //   6: Runtime ~0 body edit with unchanged .ssi interface (compile cuts off, but TEST MUST re-run!)
  //   7: Whitelisted env change v1->v2 (breaks test in E2 -> MUST invalidate CAS!)

  type State = {
    scenario: int,
    stepPhase: int,   // 0=run_first, 1=mutate_or_next, 2=run_second, 3=done

    // Ground truth inputs
    modInterfaceDigest: int, // .ssi digest (unchanged in scenario 6!)
    modRuntimeDigest: int,   // full transitive ~0 runtime body digest (changes in scenario 6!)
    fixtureDigest: int,
    abiDigest: int,
    envDigest: int,
    testShouldPass: bool,
    importsGlobalCap: bool,
    triggersCrash: bool,

    // Warm supervised actor worker state: 0=CLEAN, 1=POISONED_CRASHED
    actorState: int,

    // CAS test receipt cache (keyed by (modRuntimeDigest, fixtureDigest, abiDigest, envDigest))
    casHasEntry: bool,
    casModKey: int,
    casFixKey: int,
    casAbiKey: int,
    casEnvKey: int,
    casVerdictPass: bool,

    // Red-Team fault switches
    bugCacheFailure: bool,
    bugIgnoreFixture: bool,
    bugRunGlobalInActor: bool,
    bugReusePoisonedActor: bool,
    bugIgnoreAbi: bool,
    bugUseInterfaceOnly: bool,
    bugIgnoreEnv: bool,

    // Violation flags
    cachedFailureSeen: bool,
    staleTestHitSeen: bool,
    unsafeSharedActorSeen: bool,
    actorPoisonSeen: bool
  }

  var s: State

  pure def mkState(
    scen: int,
    bCacheFail: bool,
    bIgnFix: bool,
    bGlobalActor: bool,
    bReusePoison: bool,
    bIgnAbi: bool,
    bIfaceOnly: bool,
    bIgnEnv: bool
  ): State = {
    scenario: scen,
    stepPhase: 0,
    modInterfaceDigest: 1,
    modRuntimeDigest: 1,
    fixtureDigest: 1,
    abiDigest: 1,
    envDigest: 1,
    testShouldPass: (scen != 1),
    importsGlobalCap: (scen == 3),
    triggersCrash: (scen == 4),
    actorState: 0,
    casHasEntry: false,
    casModKey: 0,
    casFixKey: 0,
    casAbiKey: 0,
    casEnvKey: 0,
    casVerdictPass: false,
    bugCacheFailure: bCacheFail,
    bugIgnoreFixture: bIgnFix,
    bugRunGlobalInActor: bGlobalActor,
    bugReusePoisonedActor: bReusePoison,
    bugIgnoreAbi: bIgnAbi,
    bugUseInterfaceOnly: bIfaceOnly,
    bugIgnoreEnv: bIgnEnv,
    cachedFailureSeen: false,
    staleTestHitSeen: false,
    unsafeSharedActorSeen: false,
    actorPoisonSeen: false
  }

  action init = {
    nondet sc = Set(1, 2, 3, 4, 5, 6, 7).oneOf()
    s' = mkState(sc, false, false, false, false, false, false, false)
  }
  action initFixed = init

  action initBug_CacheFailureVerdict           = { s' = mkState(1, true,  false, false, false, false, false, false) }
  action initBug_IgnoreFixtureDigest           = { s' = mkState(2, false, true,  false, false, false, false, false) }
  action initBug_RunGlobalCapInSharedActor     = { s' = mkState(3, false, false, true,  false, false, false, false) }
  action initBug_ReusePoisonedActorAfterCrash  = { s' = mkState(4, false, false, false, true,  false, false, false) }
  action initBug_IgnoreRuntimeAbiInTestKey     = { s' = mkState(5, false, false, false, false, true,  false, false) }
  action initBug_TestIgnoresRuntimeBodyDigest  = { s' = mkState(6, false, false, false, false, false, true,  false) }
  action initBug_IgnoreWhitelistedEnvInTestKey = { s' = mkState(7, false, false, false, false, false, false, true)  }

  // Phase 0: Execute first test action
  action runFirstTest: bool = all {
    s.stepPhase == 0,
    val useSubproc = s.importsGlobalCap and not(s.bugRunGlobalInActor)
    val badSharedActor = s.importsGlobalCap and not(useSubproc)
    val crashed = s.triggersCrash
    val passed = s.testShouldPass and not(crashed)

    // Only passing verdicts may be written to CAS (unless bugCacheFailure)
    val writeCas = passed or s.bugCacheFailure
    val badCachedFail = writeCas and not(passed)

    // If actor crashed: clean Nursery quarantines & respawns fresh actor (0); bug leaves POISONED (1)
    val nextActorState =
      if (crashed and not(useSubproc)) (if (s.bugReusePoisonedActor) 1 else 0)
      else s.actorState

    val storedModKey = if (s.bugUseInterfaceOnly) s.modInterfaceDigest else s.modRuntimeDigest

    s' = {
      ...s,
      stepPhase: 1,
      actorState: nextActorState,
      casHasEntry: writeCas,
      casModKey: if (writeCas) storedModKey else s.casModKey,
      casFixKey: if (writeCas) s.fixtureDigest else s.casFixKey,
      casAbiKey: if (writeCas) s.abiDigest else s.casAbiKey,
      casEnvKey: if (writeCas) s.envDigest else s.casEnvKey,
      casVerdictPass: if (writeCas) passed else s.casVerdictPass,
      cachedFailureSeen: s.cachedFailureSeen or badCachedFail,
      unsafeSharedActorSeen: s.unsafeSharedActorSeen or badSharedActor
    }
  }

  // Phase 1: Mutate input or prepare sibling test
  action transitionToSecond: bool = all {
    s.stepPhase == 1,
    val nextFix = if (s.scenario == 2) 2 else s.fixtureDigest
    val nextAbi = if (s.scenario == 5) 2 else s.abiDigest
    val nextRt  = if (s.scenario == 6) 2 else s.modRuntimeDigest
    val nextEnv = if (s.scenario == 7) 2 else s.envDigest
    val nextShouldPass =
      if (s.scenario == 1) true        // User fixed external flaky/failing state
      else if (s.scenario == 2) false  // Fixture v2 breaks test!
      else if (s.scenario == 5) false  // Runtime ABI v2 breaks test!
      else if (s.scenario == 6) false  // Runtime ~0 body edit breaks test even though .ssi unchanged!
      else if (s.scenario == 7) false  // Whitelisted env v2 breaks test!
      else true
    s' = {
      ...s,
      stepPhase: 2,
      modRuntimeDigest: nextRt,
      fixtureDigest: nextFix,
      abiDigest: nextAbi,
      envDigest: nextEnv,
      testShouldPass: nextShouldPass,
      triggersCrash: false
    }
  }

  // Phase 2: Second test lookup / execution (or sibling pure test on actor worker)
  action runSecondTest: bool = all {
    s.stepPhase == 2,
    val curModKey = if (s.bugUseInterfaceOnly) s.modInterfaceDigest else s.modRuntimeDigest
    val modMatch = (s.casModKey == curModKey)
    val fixMatch = if (s.bugIgnoreFixture) true else (s.casFixKey == s.fixtureDigest)
    val abiMatch = if (s.bugIgnoreAbi) true else (s.casAbiKey == s.abiDigest)
    val envMatch = if (s.bugIgnoreEnv) true else (s.casEnvKey == s.envDigest)
    val cacheHit = (s.scenario != 4) and s.casHasEntry and modMatch and fixMatch and abiMatch and envMatch

    val observedPass = if (cacheHit) s.casVerdictPass else s.testShouldPass
    val staleHit = cacheHit and (observedPass != s.testShouldPass)
    val poisonedRun = (s.scenario == 4) and (s.actorState == 1)

    s' = {
      ...s,
      stepPhase: 3,
      staleTestHitSeen: s.staleTestHitSeen or staleHit,
      actorPoisonSeen: s.actorPoisonSeen or poisonedRun
    }
  }

  action stutter: bool = all {
    s.stepPhase == 3,
    s' = s
  }

  action step = any {
    runFirstTest,
    transitionToSecond,
    runSecondTest,
    stutter
  }

  // === Formal Safety Invariants ===
  val inv_NeverCacheFailure: bool = not(s.cachedFailureSeen)
  val inv_FixtureAndAbiDigestSound: bool = not(s.staleTestHitSeen)
  val inv_GlobalCapAutoIsolated: bool = not(s.unsafeSharedActorSeen)
  val inv_CrashQuarantinedNoPoison: bool = not(s.actorPoisonSeen)

  val safe: bool = all {
    inv_NeverCacheFailure,
    inv_FixtureAndAbiDigestSound,
    inv_GlobalCapAutoIsolated,
    inv_CrashQuarantinedNoPoison
  }
}
