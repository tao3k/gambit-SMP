// Parameterized Quint formal model (Model 39):
// Red-Team vs Blue-Team verification of B5_MultiPhaseCompilerGraph (M3):
//   - Bridges B1_SnapshotVFS + B2_EffectMemoEngine + B3_ContentAddressedStore +
//     B4_SMPResourceBroker into Gerbil's real multi-phase Scheme/C compiler pipeline.
//   - Module B exports both runtime bindings (interfaceDigest = hash(.ssi, .ssxi.ss))
//     and compile-time macros (macroDigest = hash(.ssi, .ssxi.ss, ~1.o1)).
//   - Downstream consumer A0 (phi=0 runtime user) depends ONLY on B's interfaceDigest;
//     downstream consumer A1 (phi>=1 macro user) depends on B's macroDigest.
//   - Every module builds into CAS via Merkle Action Key:
//       key = hash(compilerAbi, srcVer, includeVer, depPhaseDigests)
//     On CAS hit (e.g. clean rebuild / branch switch), ALL outputs (.ssi/.ssxi/~0.o1/~1.o1)
//     MUST finish atomic clonefile+rename materialization into libdir BEFORE unblocking
//     downstream consumers.
//   - On CAS miss, ALL outputs (including native ~0.o1 / ~1.o1) MUST finish compiling
//     BEFORE publishing the CAS ActionManifest.
//
// Red-Team negative controls (all 7 must be caught by TLC):
//   1. initBug_KeyIgnoresMacroPhase1        (A1 key omits B's ~1 macro digest -> stale CAS hit!)
//   2. initBug_KeyIgnoresCompilerAbi        (CAS key omits ABI/flags -> ABI-incompatible CAS hit!)
//   3. initBug_UnblockBeforeSsiMaterialized (unblocks A0/A1 before CAS clonefile finishes -> ENOENT!)
//   4. initBug_KeyIgnoresStaticInclude      (CAS key omits (include ...) digest -> poisoned CAS hit!)
//   5. initBug_CutoffOnMacroBodyChange      (A1 cuts off when B's ~1 macro body changed -> stale macro!)
//   6. initBug_PublishPartialModuleOutputs  (publishes CAS manifest before ~0.o1 backend finishes -> partial CAS!)
//   7. initBug_UnblockMacroBeforePhi1Ready  (unblocks macro consumer A1 before ~1.o1 compiles -> dlopen race!)

module compiler_graph_cas_cutoff {
  const N_WORKERS: int
  pure val WORKERS = 1.to(N_WORKERS)

  // Epoch versions: 1=initial, 2=edited
  // Pipelined frontend/backend readiness:
  //   bLibdirReady: 0=NONE, 1=FRONTEND_SSI_READY (unblocks runtime A0!),
  //                 2=PHI1_MACRO_READY (unblocks macro A1!),
  //                 3=FULL_WITH_NATIVE_O1 (enables atomic CAS manifest publish!)

  type State = {
    // Ground-truth workspace / toolchain inputs
    compilerAbi: int,      // 1 or 2
    bBodyVer: int,         // 1 or 2 (runtime ~0 body only; interfaceDigest unchanged!)
    bMacroVer: int,        // 1 or 2 (compile-time ~1 macro body; changes macroDigest!)
    a0IncludeVer: int,     // 1 or 2 (static (include "hdr.scm") of A0)

    // Pipelined libdir materialization & backend state
    bLibdirReady: int,     // 0=NONE, 1=SSI_ONLY, 2=SSI_PLUS_PHI1, 3=FULL_NATIVE
    bInterfaceDigest: int, // always 10 (stable across body-only & macro-body edits)
    bMacroDigest: int,     // 100 + bMacroVer
    bPublishedInCas: int,  // 0=NONE, 1=PARTIAL_FRONTEND_ONLY, 2=FULL_COMPLETE

    // CAS recorded entries for A0 and A1 (epoch-1 builds seeded in CAS)
    casA0Present: bool,
    casA0Abi: int,
    casA0IncludeVer: int,
    casA0IfaceDig: int,

    casA1Present: bool,
    casA1Abi: int,
    casA1MacroDig: int,

    // Pipelined build phase: 0=IDLE, 1=B_FRONTEND_DONE, 2=B_PHI1_DONE, 3=B_BACKEND_DONE
    stepPhase: int,
    a0EvaluatedCorrect: bool,
    a1EvaluatedCorrect: bool,

    // Red-Team fault switches
    bugKeyIgnoresMacro1: bool,
    bugKeyIgnoresAbi: bool,
    bugUnblockBeforeMat: bool,
    bugKeyIgnoresInclude: bool,
    bugCutoffOnMacroBody: bool,
    bugPublishPartial: bool,
    bugUnblockMacroBeforePhi1: bool,

    // Violation flags
    staleMacroCasHitSeen: bool,
    abiMismatchCasHitSeen: bool,
    unmaterializedReadSeen: bool,
    staleIncludeCasHitSeen: bool,
    wrongMacroCutoffSeen: bool,
    partialCasManifestSeen: bool
  }

  var s: State

  pure def mkState(
    bNoMacroKey: bool,
    bNoAbiKey: bool,
    bUnblockEarly: bool,
    bNoIncKey: bool,
    bWrongCutoff: bool,
    bPartialPub: bool,
    bUnblockMacroEarly: bool
  ): State = {
    compilerAbi: 1,
    bBodyVer: 1,
    bMacroVer: 1,
    a0IncludeVer: 1,
    bLibdirReady: 0,
    bInterfaceDigest: 10,
    bMacroDigest: 101,
    bPublishedInCas: 0,
    // Seed CAS with valid epoch-1 artifacts for A0 & A1 (simulating clean rebuild / branch switch)
    casA0Present: true,
    casA0Abi: 1,
    casA0IncludeVer: 1,
    casA0IfaceDig: 10,
    casA1Present: true,
    casA1Abi: 1,
    casA1MacroDig: 101,
    stepPhase: 0,
    a0EvaluatedCorrect: false,
    a1EvaluatedCorrect: false,
    bugKeyIgnoresMacro1: bNoMacroKey,
    bugKeyIgnoresAbi: bNoAbiKey,
    bugUnblockBeforeMat: bUnblockEarly,
    bugKeyIgnoresInclude: bNoIncKey,
    bugCutoffOnMacroBody: bWrongCutoff,
    bugPublishPartial: bPartialPub,
    bugUnblockMacroBeforePhi1: bUnblockMacroEarly,
    staleMacroCasHitSeen: false,
    abiMismatchCasHitSeen: false,
    unmaterializedReadSeen: false,
    staleIncludeCasHitSeen: false,
    wrongMacroCutoffSeen: false,
    partialCasManifestSeen: false
  }

  action init = { s' = mkState(false, false, false, false, false, false, false) }
  action initFixed = init

  action initBug_KeyIgnoresMacroPhase1        = { s' = mkState(true,  false, false, false, false, false, false) }
  action initBug_KeyIgnoresCompilerAbi        = { s' = mkState(false, true,  false, false, false, false, false) }
  action initBug_UnblockBeforeSsiMaterialized = { s' = mkState(false, false, true,  false, false, false, false) }
  action initBug_KeyIgnoresStaticInclude      = { s' = mkState(false, false, false, true,  false, false, false) }
  action initBug_CutoffOnMacroBodyChange      = { s' = mkState(false, false, false, false, true,  false, false) }
  action initBug_PublishPartialModuleOutputs  = { s' = mkState(false, false, false, false, false, true,  false) }
  action initBug_UnblockMacroBeforePhi1Ready  = { s' = mkState(false, false, false, false, false, false, true)  }

  // Adversarial workspace/toolchain mutations BEFORE build starts (stepPhase == 0)
  action editBBodyOnly: bool = all {
    s.stepPhase == 0,
    s.bBodyVer == 1,
    s' = { ...s, bBodyVer: 2 }
  }

  action editBMacroBody: bool = all {
    s.stepPhase == 0,
    s.bMacroVer == 1,
    s' = { ...s, bMacroVer: 2, bMacroDigest: 102 }
  }

  action editA0StaticInclude: bool = all {
    s.stepPhase == 0,
    s.a0IncludeVer == 1,
    s' = { ...s, a0IncludeVer: 2 }
  }

  action switchCompilerAbi: bool = all {
    s.stepPhase == 0,
    s.compilerAbi == 1,
    s' = { ...s, compilerAbi: 2 }
  }

  // Pipelined Phase 1a: Frontend emit (.ssi + .ssxi.ss + ~0.scm + ~1.scm)
  // Unblocks runtime consumer A0 immediately (BEFORE B's ~0.o1 backend finishes)!
  action buildBFrontend: bool = all {
    s.stepPhase == 0,
    if (s.bugPublishPartial) {
      // Bug: publishes CAS manifest when only frontend exists (~0.o1 not compiled yet!)
      s' = {
        ...s,
        stepPhase: 1,
        bLibdirReady: 1,
        bPublishedInCas: 1,
        partialCasManifestSeen: true
      }
    } else if (s.bugUnblockBeforeMat) {
      // Bug: marks B frontend ready BEFORE .ssi/.ssxi clonefile materializes in libdir!
      s' = {
        ...s,
        stepPhase: 1,
        bLibdirReady: 0
      }
    } else {
      // Clean pipelined frontend: .ssi/.ssxi.ss ready -> runtime consumer A0 unblocked!
      s' = {
        ...s,
        stepPhase: 1,
        bLibdirReady: 1
      }
    }
  }

  // Pipelined Phase 1b: Compile macro phase ~1.o1 (unblocks macro consumer A1!)
  action buildBPhi1Macro: bool = all {
    s.stepPhase == 1,
    s' = {
      ...s,
      stepPhase: 2,
      bLibdirReady: if (s.bugUnblockBeforeMat) 0 else 2
    }
  }

  // Pipelined Phase 1c: Compile runtime native ~0.o1 backend & publish complete CAS manifest
  // Note: A0 and A1 may ALREADY have started/completed concurrently while this runs!
  action buildBBackendAndPublish: bool = all {
    s.stepPhase == 2,
    s' = {
      ...s,
      stepPhase: 3,
      bLibdirReady: if (s.bugUnblockBeforeMat) 0 else 3,
      bPublishedInCas: 2
    }
  }

  // Phase 2a: Evaluate phi=0 runtime consumer A0 — PIPELINED as soon as stepPhase >= 1!
  action evalConsumerA0: bool = all {
    s.stepPhase >= 1,
    not(s.a0EvaluatedCorrect),
    val libReady = (s.bLibdirReady >= 1)
    val abiMatch = s.bugKeyIgnoresAbi or (s.casA0Abi == s.compilerAbi)
    val incMatch = s.bugKeyIgnoresInclude or (s.casA0IncludeVer == s.a0IncludeVer)
    val ifaceMatch = (s.casA0IfaceDig == s.bInterfaceDigest)
    val casHit = s.casA0Present and abiMatch and incMatch and ifaceMatch
    val badAbiHit = casHit and (s.casA0Abi != s.compilerAbi)
    val badIncHit = casHit and (s.casA0IncludeVer != s.a0IncludeVer)
    s' = {
      ...s,
      a0EvaluatedCorrect: true,
      unmaterializedReadSeen: s.unmaterializedReadSeen or not(libReady),
      abiMismatchCasHitSeen: s.abiMismatchCasHitSeen or badAbiHit,
      staleIncludeCasHitSeen: s.staleIncludeCasHitSeen or badIncHit
    }
  }

  // Phase 2b: Evaluate phi>=1 macro consumer A1 — PIPELINED as soon as stepPhase >= 2 (~1.o1 ready)!
  // (With Red-Team bug: unblocks at stepPhase >= 1 before ~1.o1 finishes!)
  action evalConsumerA1: bool = all {
    if (s.bugUnblockMacroBeforePhi1) (s.stepPhase >= 1) else (s.stepPhase >= 2),
    not(s.a1EvaluatedCorrect),
    val libReady = (s.bLibdirReady >= 2)
    val abiMatch = s.bugKeyIgnoresAbi or (s.casA1Abi == s.compilerAbi)
    val macroMatch = s.bugKeyIgnoresMacro1 or (s.casA1MacroDig == s.bMacroDigest)
    val casHit = s.casA1Present and abiMatch and macroMatch
    val badAbiHit = casHit and (s.casA1Abi != s.compilerAbi)
    val badMacroCasHit = casHit and (s.casA1MacroDig != s.bMacroDigest)
    // Early cutoff check for phi>=1: ONLY valid if bMacroDigest unchanged!
    val wrongCutoff = s.bugCutoffOnMacroBody and (s.bMacroVer == 2)
    s' = {
      ...s,
      a1EvaluatedCorrect: true,
      unmaterializedReadSeen: s.unmaterializedReadSeen or not(libReady),
      abiMismatchCasHitSeen: s.abiMismatchCasHitSeen or badAbiHit,
      staleMacroCasHitSeen: s.staleMacroCasHitSeen or badMacroCasHit,
      wrongMacroCutoffSeen: s.wrongMacroCutoffSeen or wrongCutoff
    }
  }

  action stutter: bool = all {
    s' = s
  }

  action step = any {
    editBBodyOnly,
    editBMacroBody,
    editA0StaticInclude,
    switchCompilerAbi,
    buildBFrontend,
    buildBPhi1Macro,
    buildBBackendAndPublish,
    evalConsumerA0,
    evalConsumerA1,
    stutter
  }

  // === Formal Safety Invariants ===
  val inv_NoStaleMacroCasHit: bool = not(s.staleMacroCasHitSeen)
  val inv_NoAbiMismatchCasHit: bool = not(s.abiMismatchCasHitSeen)
  val inv_MaterializedBeforeUnblock: bool = not(s.unmaterializedReadSeen)
  val inv_NoStaleIncludeCasHit: bool = not(s.staleIncludeCasHitSeen)
  val inv_NoWrongMacroCutoff: bool = not(s.wrongMacroCutoffSeen)
  val inv_NoPartialManifestPublish: bool = not(s.partialCasManifestSeen)

  val safe: bool = all {
    inv_NoStaleMacroCasHit,
    inv_NoAbiMismatchCasHit,
    inv_MaterializedBeforeUnblock,
    inv_NoStaleIncludeCasHit,
    inv_NoWrongMacroCutoff,
    inv_NoPartialManifestPublish
  }
}
