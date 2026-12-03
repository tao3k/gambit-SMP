// -*- mode: quint -*-
// Model 60 (M26): Lazy CAS HTTP / Native Libcrypto SHA-256 & Decoupled Parallel/CAS Exe Stub DAG
//
// Authoritative parameterized formal model for M26:
//   Pillar 1 (`src/std/make/cas.ss`):
//     - Replaces eager `:std/io` + `:std/crypto/digest` + `:std/net/http/client`
//       imports (~1.6 s cold load) with direct native `:std/crypto/libcrypto`
//       EVP_sha256 streaming (~12 ms, `unwind-protect` guaranteed `foreign-release!`)
//       and mutex-serialized once-only lazy loading of `:std/net/http/client`
//       strictly on first `CasHttpRemote` operation.
//   Pillar 2 (`src/gerbil/compiler/driver.ss`):
//     - Decouples executable stub (`<bin>__exe.scm` -> `<bin>__exe.c` -> `<bin>__exe.o`)
//       from `prepare-link` (`gsc -link`):
//         * On CAS hit (keyed by `(abi, stubRef, sha256(output-scm), linkOpts, ccSig)`),
//           zero `generate-stub-c` and zero `clang -c output-c` execute.
//         * On CAS miss, `generate-stub-c` starts immediately with zero deps,
//           `compile-stub-obj` depends ONLY on `generate-stub-c` (overlapping
//           `clang -c output-c` concurrently with `miss-plan` AND `prepare-link`),
//           `prepare-link` passes pre-generated `output-c` and depends on
//           `(cons stubGen modGens)`, and `link-executable` depends on ALL
//           module `.o` files, `stubObj`, and `stubLinkObj`.

module lazy_cas_http_and_decoupled_exe_stub_dag {
  const N_WORKERS: int
  const N_MODS: int

  pure val S_INIT: int = 0
  pure val S_RUNNING: int = 1
  pure val S_DONE: int = 2
  pure val S_CAS_HIT: int = 3

  pure val W_IDLE: int = 0
  pure val W_SHA_OP: int = 1
  pure val W_HTTP_INIT: int = 2
  pure val W_MOD_GEN: int = 3
  pure val W_MOD_OBJ: int = 4
  pure val W_STUB_GEN: int = 5
  pure val W_STUB_OBJ: int = 6
  pure val W_PREP_LINK: int = 7
  pure val W_STUB_LINK_OBJ: int = 8

  pure val WORKERS: Set[int] = 0.to(N_WORKERS - 1)
  pure val MODS: Set[int] = 0.to(N_MODS - 1)

  type State = {
    // Pillar 1: Lazy HTTP client & native OpenSSL EVP_MD_CTX resource safety
    httpLoaded: bool,
    httpInitOwner: int,
    httpInitActive: int,
    httpLoadCount: int,
    localOpsCount: int,
    remoteOpsCount: int,
    shaCtxOpen: int,
    shaWorkersActive: int,
    shaCtxLeaked: int,
    // Pillar 2: Decoupled & CAS-cached executable stub compilation DAG
    stubBinId: int,
    stubLookupDone: bool,
    stubCasHit: bool,
    stubCasEntryBinId: int,
    stubGenState: int,
    stubObjState: int,
    stubCReady: bool,
    stubOReady: bool,
    stubGenCount: int,
    stubObjCount: int,
    modGenState: int -> int,
    modObjState: int -> int,
    modGenDoneCount: int,
    modObjDoneCount: int,
    prepLinkState: int,
    stubLinkObjState: int,
    exeLinked: bool,
    // Per-worker activity tracking
    wRole: int -> int,
    wTarget: int -> int,
    // Red-team fault flags (all false in nominal model)
    bugEagerHttp: bool,
    bugRacyHttpInit: bool,
    bugUncheckedHttp: bool,
    bugLeakShaCtx: bool,
    bugPrepBeforeStubC: bool,
    bugLinkBeforeStubObj: bool,
    bugCrossBinStubHit: bool,
    bugHitStillCompilesStub: bool
  }

  var st: State

  pure def mkState(
    binId: int,
    casHit: bool,
    casEntryBinId: int,
    bEagerHttp: bool,
    bRacyHttp: bool,
    bUncheckedHttp: bool,
    bLeakSha: bool,
    bPrepBeforeStubC: bool,
    bLinkBeforeStubObj: bool,
    bCrossBin: bool,
    bHitRecomp: bool
  ): State = {
    httpLoaded: false,
    httpInitOwner: -1,
    httpInitActive: 0,
    httpLoadCount: 0,
    localOpsCount: 0,
    remoteOpsCount: 0,
    shaCtxOpen: 0,
    shaWorkersActive: 0,
    shaCtxLeaked: 0,
    stubBinId: binId,
    stubLookupDone: not(bCrossBin),
    stubCasHit: if (bCrossBin) false else casHit,
    stubCasEntryBinId: if (bCrossBin) -1 else casEntryBinId,
    stubGenState: if (not(bCrossBin) and casHit) S_CAS_HIT else S_INIT,
    stubObjState: if (not(bCrossBin) and casHit) S_CAS_HIT else S_INIT,
    stubCReady: (not(bCrossBin) and casHit),
    stubOReady: (not(bCrossBin) and casHit),
    stubGenCount: 0,
    stubObjCount: 0,
    modGenState: MODS.mapBy(_ => S_INIT),
    modObjState: MODS.mapBy(_ => S_INIT),
    modGenDoneCount: 0,
    modObjDoneCount: 0,
    prepLinkState: S_INIT,
    stubLinkObjState: S_INIT,
    exeLinked: false,
    wRole: WORKERS.mapBy(_ => W_IDLE),
    wTarget: WORKERS.mapBy(_ => -1),
    bugEagerHttp: bEagerHttp,
    bugRacyHttpInit: bRacyHttp,
    bugUncheckedHttp: bUncheckedHttp,
    bugLeakShaCtx: bLeakSha,
    bugPrepBeforeStubC: bPrepBeforeStubC,
    bugLinkBeforeStubObj: bLinkBeforeStubObj,
    bugCrossBinStubHit: bCrossBin,
    bugHitStillCompilesStub: bHitRecomp
  }

  action initFixed = {
    nondet casHit = oneOf(Set(false, true))
    nondet binId = oneOf(Set(0, 1))
    st' = mkState(binId, casHit, binId,
                  false, false, false, false, false, false, false, false)
  }

  // ---- Pillar 1 Actions: Local CAS SHA-256 (EVP_MD_CTX) & Lazy HTTP Init ----

  action startLocalShaOp(w: int): bool = all {
    st.wRole.get(w) == W_IDLE,
    st.localOpsCount < 4,
    st' = {
      ...st,
      localOpsCount: st.localOpsCount + 1,
      shaCtxOpen: st.shaCtxOpen + 1,
      shaWorkersActive: st.shaWorkersActive + 1,
      httpLoaded: if (st.bugEagerHttp) true else st.httpLoaded,
      httpLoadCount: if (st.bugEagerHttp and not(st.httpLoaded)) st.httpLoadCount + 1 else st.httpLoadCount,
      wRole: st.wRole.set(w, W_SHA_OP)
    }
  }

  action finishLocalShaOp(w: int, errPath: bool): bool = all {
    st.wRole.get(w) == W_SHA_OP,
    st' = {
      ...st,
      shaCtxOpen: if (errPath and st.bugLeakShaCtx) st.shaCtxOpen else st.shaCtxOpen - 1,
      shaWorkersActive: st.shaWorkersActive - 1,
      shaCtxLeaked: if (errPath and st.bugLeakShaCtx) st.shaCtxLeaked + 1 else st.shaCtxLeaked,
      wRole: st.wRole.set(w, W_IDLE)
    }
  }

  action startRemoteHttpInit(w: int): bool = all {
    st.wRole.get(w) == W_IDLE,
    not(st.httpLoaded),
    st.remoteOpsCount < 3,
    st.bugRacyHttpInit or (st.httpInitOwner == -1),
    st' = {
      ...st,
      httpInitOwner: if (st.bugRacyHttpInit) st.httpInitOwner else w,
      httpInitActive: st.httpInitActive + 1,
      wRole: st.wRole.set(w, W_HTTP_INIT)
    }
  }

  action finishRemoteHttpInit(w: int): bool = all {
    st.wRole.get(w) == W_HTTP_INIT,
    st' = {
      ...st,
      httpLoaded: true,
      httpInitOwner: if (st.httpInitOwner == w) -1 else st.httpInitOwner,
      httpInitActive: st.httpInitActive - 1,
      httpLoadCount: st.httpLoadCount + 1,
      remoteOpsCount: st.remoteOpsCount + 1,
      wRole: st.wRole.set(w, W_IDLE)
    }
  }

  action runRemoteHttpOpFast(w: int): bool = all {
    st.wRole.get(w) == W_IDLE,
    st.remoteOpsCount < 3,
    st.httpLoaded or st.bugUncheckedHttp,
    st' = {
      ...st,
      remoteOpsCount: st.remoteOpsCount + 1
    }
  }

  // ---- Pillar 2 Actions: Decoupled Parallel & CAS-Cached Exe Stub DAG ----

  action startModGen(w: int, m: int): bool = all {
    st.wRole.get(w) == W_IDLE,
    st.modGenState.get(m) == S_INIT,
    st' = {
      ...st,
      modGenState: st.modGenState.set(m, S_RUNNING),
      wRole: st.wRole.set(w, W_MOD_GEN),
      wTarget: st.wTarget.set(w, m)
    }
  }

  action finishModGen(w: int): bool = {
    val m = st.wTarget.get(w)
    all {
      st.wRole.get(w) == W_MOD_GEN,
      m >= 0,
      st' = {
        ...st,
        modGenState: st.modGenState.set(m, S_DONE),
        modGenDoneCount: st.modGenDoneCount + 1,
        wRole: st.wRole.set(w, W_IDLE),
        wTarget: st.wTarget.set(w, -1)
      }
    }
  }

  action startModObj(w: int, m: int): bool = all {
    st.wRole.get(w) == W_IDLE,
    st.modGenState.get(m) == S_DONE,
    st.modObjState.get(m) == S_INIT,
    st' = {
      ...st,
      modObjState: st.modObjState.set(m, S_RUNNING),
      wRole: st.wRole.set(w, W_MOD_OBJ),
      wTarget: st.wTarget.set(w, m)
    }
  }

  action finishModObj(w: int): bool = {
    val m = st.wTarget.get(w)
    all {
      st.wRole.get(w) == W_MOD_OBJ,
      m >= 0,
      st' = {
        ...st,
        modObjState: st.modObjState.set(m, S_DONE),
        modObjDoneCount: st.modObjDoneCount + 1,
        wRole: st.wRole.set(w, W_IDLE),
        wTarget: st.wTarget.set(w, -1)
      }
    }
  }

  // Stub CAS lookup transition (checks `stub-ref` key match; buggy mode omits `stub-ref`)
  action lookupStubCas(w: int): bool = all {
    st.wRole.get(w) == W_IDLE,
    not(st.stubLookupDone),
    st' = {
      ...st,
      stubLookupDone: true,
      stubCasHit: true,
      stubCasEntryBinId: if (st.bugCrossBinStubHit) 0 else st.stubBinId,
      stubGenState: S_CAS_HIT,
      stubObjState: S_CAS_HIT,
      stubCReady: true,
      stubOReady: true
    }
  }

  // Decoupled stub generation (`output-scm` -> `output-c`): zero deps!
  action startStubGen(w: int): bool = all {
    st.wRole.get(w) == W_IDLE,
    st.stubLookupDone,
    (st.stubGenState == S_INIT) or (st.bugHitStillCompilesStub and st.stubGenState == S_CAS_HIT),
    st' = {
      ...st,
      stubGenState: S_RUNNING,
      stubGenCount: st.stubGenCount + 1,
      wRole: st.wRole.set(w, W_STUB_GEN)
    }
  }

  action finishStubGen(w: int): bool = all {
    st.wRole.get(w) == W_STUB_GEN,
    st' = {
      ...st,
      stubGenState: S_DONE,
      stubCReady: true,
      wRole: st.wRole.set(w, W_IDLE)
    }
  }

  // Decoupled stub object compilation (`output-c` -> `output-o`): depends ONLY on `stubCReady`,
  // running CONCURRENTLY with `miss-plan` AND `prepare-link`!
  action startStubObj(w: int): bool = all {
    st.wRole.get(w) == W_IDLE,
    st.stubCReady,
    (st.stubObjState == S_INIT) or (st.bugHitStillCompilesStub and st.stubObjState == S_CAS_HIT),
    st' = {
      ...st,
      stubObjState: S_RUNNING,
      stubObjCount: st.stubObjCount + 1,
      wRole: st.wRole.set(w, W_STUB_OBJ)
    }
  }

  action finishStubObj(w: int): bool = all {
    st.wRole.get(w) == W_STUB_OBJ,
    st' = {
      ...st,
      stubObjState: S_DONE,
      stubOReady: true,
      wRole: st.wRole.set(w, W_IDLE)
    }
  }

  // `prepare-link` (`gsc -link ... -preload output-c`): depends on ALL `modGenState == S_DONE` AND `stubCReady`
  action startPrepLink(w: int): bool = all {
    st.wRole.get(w) == W_IDLE,
    st.prepLinkState == S_INIT,
    st.modGenDoneCount == N_MODS,
    st.stubCReady or st.bugPrepBeforeStubC,
    st' = {
      ...st,
      prepLinkState: S_RUNNING,
      wRole: st.wRole.set(w, W_PREP_LINK)
    }
  }

  action finishPrepLink(w: int): bool = all {
    st.wRole.get(w) == W_PREP_LINK,
    st' = {
      ...st,
      prepLinkState: S_DONE,
      wRole: st.wRole.set(w, W_IDLE)
    }
  }

  // `compile-obj output_-c` -> `output_-o`: depends on `prepLinkState == S_DONE`
  action startStubLinkObj(w: int): bool = all {
    st.wRole.get(w) == W_IDLE,
    st.prepLinkState == S_DONE,
    st.stubLinkObjState == S_INIT,
    st' = {
      ...st,
      stubLinkObjState: S_RUNNING,
      wRole: st.wRole.set(w, W_STUB_LINK_OBJ)
    }
  }

  action finishStubLinkObj(w: int): bool = all {
    st.wRole.get(w) == W_STUB_LINK_OBJ,
    st' = {
      ...st,
      stubLinkObjState: S_DONE,
      wRole: st.wRole.set(w, W_IDLE)
    }
  }

  // Final `link-executable`: depends on ALL `modObjState == S_DONE`, `stubOReady`, and `stubLinkObjState == S_DONE`
  action runLinkExecutable: bool = all {
    not(st.exeLinked),
    st.modObjDoneCount == N_MODS,
    st.stubLinkObjState == S_DONE,
    st.stubOReady or st.bugLinkBeforeStubObj,
    st' = { ...st, exeLinked: true }
  }

  action step = any {
    nondet w = WORKERS.oneOf()
    startLocalShaOp(w),
    nondet w = WORKERS.oneOf()
    finishLocalShaOp(w, false),
    nondet w = WORKERS.oneOf()
    finishLocalShaOp(w, true),
    nondet w = WORKERS.oneOf()
    startRemoteHttpInit(w),
    nondet w = WORKERS.oneOf()
    finishRemoteHttpInit(w),
    nondet w = WORKERS.oneOf()
    runRemoteHttpOpFast(w),
    nondet w = WORKERS.oneOf()
    lookupStubCas(w),
    nondet w = WORKERS.oneOf()
    startStubGen(w),
    nondet w = WORKERS.oneOf()
    finishStubGen(w),
    nondet w = WORKERS.oneOf()
    startStubObj(w),
    nondet w = WORKERS.oneOf()
    finishStubObj(w),
    nondet w = WORKERS.oneOf()
    startPrepLink(w),
    nondet w = WORKERS.oneOf()
    finishPrepLink(w),
    nondet w = WORKERS.oneOf()
    startStubLinkObj(w),
    nondet w = WORKERS.oneOf()
    finishStubLinkObj(w),
    nondet w = WORKERS.oneOf()
    nondet m = MODS.oneOf()
    startModGen(w, m),
    nondet w = WORKERS.oneOf()
    finishModGen(w),
    nondet w = WORKERS.oneOf()
    nondet m = MODS.oneOf()
    startModObj(w, m),
    nondet w = WORKERS.oneOf()
    finishModObj(w),
    runLinkExecutable
  }

  // =================== SAFETY INVARIANTS (8 Core Properties) ===================

  // 1. Local-only CAS builds & tests NEVER load `:std/net/http/client`
  val inv_LocalCasNeverLoadsHttp: bool =
    (st.remoteOpsCount == 0 and st.httpInitActive == 0)
      implies (not(st.httpLoaded) and st.httpLoadCount == 0)

  // 2. Concurrent remote CAS workers serialize lazy HTTP init at most once and never dispatch before load
  val inv_HttpLazyInitAtMostOnce: bool = all {
    st.httpLoadCount <= 1,
    (st.remoteOpsCount > 0) implies st.httpLoaded
  }

  // 3. OpenSSL EVP_MD_CTX handles NEVER leak on normal or error paths
  val inv_ZeroOpenSslCtxLeak: bool = all {
    st.shaCtxLeaked == 0,
    st.shaCtxOpen >= 0,
    (st.shaWorkersActive == 0) implies (st.shaCtxOpen == 0)
  }

  // 4. `prepare-link` (`gsc -link ... -preload output-c`) NEVER runs before `output-c` and all module `.c` files exist
  val inv_PrepareLinkRequiresAllCAndStubC: bool =
    (st.prepLinkState != S_INIT) implies all {
      st.stubCReady,
      st.modGenDoneCount == N_MODS
    }

  // 5. Final `link-executable` NEVER runs before ALL `.o` objects (modules + decoupled stub + link stub) are ready
  val inv_LinkExecutableRequiresAllObjs: bool =
    st.exeLinked implies all {
      st.stubOReady,
      st.stubLinkObjState == S_DONE,
      st.modObjDoneCount == N_MODS
    }

  // 6. CAS hit on `<bin>__exe.scm` guarantees ZERO `generate-stub-c` and ZERO `clang -c output-c`
  val inv_StubCasHitSkipsStubCompile: bool =
    st.stubCasHit implies (st.stubGenCount == 0 and st.stubObjCount == 0)

  // 7. Stub CAS key binds `stub-ref` (`stubBinId`), preventing cross-binary `___LNK_*` collisions
  val inv_StubCasRefIsolation: bool =
    st.stubCasHit implies (st.stubCasEntryBinId == st.stubBinId)

  // 8. Decoupled `compile-stub-obj` only requires `stubCReady` (never starts with missing `.c`)
  val inv_StubObjRequiresStubC: bool =
    (st.stubObjState == S_RUNNING or st.stubObjState == S_DONE) implies st.stubCReady

  val safe: bool = all {
    inv_LocalCasNeverLoadsHttp,
    inv_HttpLazyInitAtMostOnce,
    inv_ZeroOpenSslCtxLeak,
    inv_PrepareLinkRequiresAllCAndStubC,
    inv_LinkExecutableRequiresAllObjs,
    inv_StubCasHitSkipsStubCompile,
    inv_StubCasRefIsolation,
    inv_StubObjRequiresStubC
  }

  // =================== ADVERSARIAL RED-TEAM CONTROLS (8/8) ===================

  action initBugEagerHttpOnLocalCas = {
    st' = mkState(0, true, 0, true, false, false, false, false, false, false, false)
  }

  action initBugRacyDoubleHttpLoad = {
    st' = mkState(0, true, 0, false, true, false, false, false, false, false, false)
  }

  action initBugUncheckedHttpDispatch = {
    st' = mkState(0, true, 0, false, false, true, false, false, false, false, false)
  }

  action initBugLeakedOpenSslCtxOnError = {
    st' = mkState(0, true, 0, false, false, false, true, false, false, false, false)
  }

  action initBugPrepLinkBeforeStubC = {
    st' = mkState(0, false, 0, false, false, false, false, true, false, false, false)
  }

  action initBugLinkExeBeforeStubObj = {
    st' = mkState(0, false, 0, false, false, false, false, false, true, false, false)
  }

  action initBugStubCasCrossBinaryCollision = {
    // Binary 1 hits CAS entry belonging to binary 0 because `stub-ref` was omitted from CAS key
    st' = mkState(1, true, 0, false, false, false, false, false, false, true, false)
  }

  action initBugStubCasHitStillRecompiles = {
    st' = mkState(0, true, 0, false, false, false, false, false, false, false, true)
  }
}
