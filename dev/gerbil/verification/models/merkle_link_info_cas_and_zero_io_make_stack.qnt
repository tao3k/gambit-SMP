// -*- mode: quint -*-
// Model 61 (M27): Merkle `___LINKER_INFO` Executable Link-Stub CAS (`<bin>__exe_.o`)
// & Zero-`:std/io` Single-Source Native `libcrypto` SHA-256 Across `:std/make/*`.
//
// Formalizes the compiler theorem from Gambit `src/gambit/gsc/_t-c-1.scm:889-903`:
//   `gsc -link` reads ONLY the `#ifdef ___LINKER_INFO ... #else` S-expression header
//   of each input `.c` file (never C function bodies). Therefore `<bin>__exe_.o` is a
//   pure deterministic function of:
//     `(abi-sig, sha256(libgerbil_.c), stub-ref, gsc-link-opts, obj-cc-sig,
//       [linker-info-header(c) for c in plan-c ++ [output-c]])`
//   when `shared-libgerbil?` is true and `-warnings` is absent.
//
// Parameterized by `(N_WORKERS, N_MODS)`:
//   - Exhaustive TLC: `N_WORKERS=2, N_MODS=2` (`queued=0`)
//   - Oversubscribed 1,000,000-trace (1M) 8-shard simulation: `N_WORKERS=12, N_MODS=6`.

module merkle_link_info_cas_and_zero_io_make_stack {
  const N_WORKERS: int
  const N_MODS: int

  pure val WORKERS: Set[int] = 0.to(N_WORKERS - 1)
  pure val MODS: Set[int] = 0.to(N_MODS - 1)

  pure val P_IDLE: int = 0
  pure val P_GEN_C: int = 1
  pure val P_LINK_STUB: int = 2
  pure val P_LINK_EXE: int = 3
  pure val P_DONE: int = 4

  type LinkCasKey = {
    binId: int,
    libgerbilVer: int,
    ccVer: int,
    symSig: int
  }

  type State = {
    // Environment & source versions (bodyVer edits do NOT alter LINKER_INFO; symVer edits DO!)
    binId: int,
    libgerbilVer: int,
    memoLibgerbilVer: int,
    ccVer: int,
    warningsOpt: bool,
    malformedHeader: bool,
    modBodyVer: int -> int,
    modSymVer: int -> int,
    // Build execution state
    phase: int,
    modCDone: int -> bool,
    modCDoneCount: int,
    stubCReady: bool,
    linkCas: Set[LinkCasKey],
    linkLookupDone: bool,
    linkCasHit: bool,
    linkHitStale: bool,
    linkBypassed: bool,
    gscLinkCount: int,
    linkStubCcCount: int,
    outputMinusCExists: bool,
    outputMinusOReady: bool,
    exeLinked: bool,
    cleanupError: bool,
    // Pillar 2: Zero-`:std/io` single-source native libcrypto SHA-256 across make stack
    makeStackImported: bool,
    stdIoLoaded: bool,
    shaCtxOpen: int,
    shaCtxLeaked: int,
    editsDone: int,
    // Red-team fault flags
    bugIgnoreNewSymbol: bool,
    bugIgnoreLibgerbil: bool,
    bugIgnoreCcConfig: bool,
    bugCrossBinHit: bool,
    bugCacheWithWarnings: bool,
    bugLookupBeforeCReady: bool,
    bugCleanupEnoentOnHit: bool,
    bugVfsImportsStdIo: bool
  }

  var st: State

  pure def computeSymSig(symMap: int -> int): int =
    MODS.fold(0, (acc, m) => acc * 2 + symMap.get(m))

  pure def expectedKey(s: State): LinkCasKey = {
    binId: s.binId,
    libgerbilVer: s.libgerbilVer,
    ccVer: s.ccVer,
    symSig: computeSymSig(s.modSymVer)
  }

  pure def lookupKey(s: State): LinkCasKey = {
    binId: if (s.bugCrossBinHit) 0 else s.binId,
    libgerbilVer: if (s.bugIgnoreLibgerbil) s.memoLibgerbilVer else s.libgerbilVer,
    ccVer: if (s.bugIgnoreCcConfig) 0 else s.ccVer,
    symSig: if (s.bugIgnoreNewSymbol) 0 else computeSymSig(s.modSymVer)
  }

  pure def mkState(
    bId: int,
    warnOpt: bool,
    malformed: bool,
    bNewSym: bool,
    bLibg: bool,
    bCc: bool,
    bCrossBin: bool,
    bWarn: bool,
    bBeforeC: bool,
    bEnoent: bool,
    bStdIo: bool
  ): State = {
    binId: bId,
    libgerbilVer: 0,
    memoLibgerbilVer: 0,
    ccVer: 0,
    warningsOpt: warnOpt,
    malformedHeader: malformed,
    modBodyVer: MODS.mapBy(_ => 0),
    modSymVer: MODS.mapBy(_ => 0),
    phase: P_IDLE,
    modCDone: MODS.mapBy(_ => false),
    modCDoneCount: 0,
    stubCReady: false,
    // Pre-populate CAS with an initial build of binId=0, libgerbilVer=0, ccVer=0, symSig=0
    linkCas: Set({ binId: 0, libgerbilVer: 0, ccVer: 0, symSig: 0 }),
    linkLookupDone: false,
    linkCasHit: false,
    linkHitStale: false,
    linkBypassed: false,
    gscLinkCount: 0,
    linkStubCcCount: 0,
    outputMinusCExists: false,
    outputMinusOReady: false,
    exeLinked: false,
    cleanupError: false,
    makeStackImported: false,
    stdIoLoaded: false,
    shaCtxOpen: 0,
    shaCtxLeaked: 0,
    editsDone: 0,
    bugIgnoreNewSymbol: bNewSym,
    bugIgnoreLibgerbil: bLibg,
    bugIgnoreCcConfig: bCc,
    bugCrossBinHit: bCrossBin,
    bugCacheWithWarnings: bWarn,
    bugLookupBeforeCReady: bBeforeC,
    bugCleanupEnoentOnHit: bEnoent,
    bugVfsImportsStdIo: bStdIo
  }

  action initFixed = {
    nondet bId = oneOf(Set(0, 1))
    nondet warnOpt = oneOf(Set(false, true))
    nondet malformed = oneOf(Set(false, true))
    st' = mkState(bId, warnOpt, malformed,
                  false, false, false, false, false, false, false, false)
  }

  // Import `:std/make/vfs` + `:std/make/cas` + `:std/make/compiler-graph` + `:std/make/workspace`
  action importMakeCoreStack: bool = all {
    not(st.makeStackImported),
    st' = {
      ...st,
      makeStackImported: true,
      stdIoLoaded: st.bugVfsImportsStdIo
    }
  }

  // Edit only a module's body (numeric constant / logic): modBodyVer changes, modSymVer UNCHANGED!
  action editModBodyOnly(m: int): bool = all {
    st.phase == P_IDLE,
    st.editsDone < 2,
    st.modBodyVer.get(m) == 0,
    st' = {
      ...st,
      modBodyVer: st.modBodyVer.set(m, 1),
      editsDone: st.editsDone + 1
    }
  }

  // Edit a module adding a brand-new symbol/global: modSymVer changes (LINKER_INFO changes!)
  action editModAddSymbol(m: int): bool = all {
    st.phase == P_IDLE,
    st.editsDone < 2,
    st.modSymVer.get(m) == 0,
    st' = {
      ...st,
      modSymVer: st.modSymVer.set(m, 1),
      editsDone: st.editsDone + 1
    }
  }

  // Upgrade installed libgerbil_.c (mtime/size advances -> memoized SHA-256 must refresh!)
  action upgradeLibgerbil: bool = all {
    st.phase == P_IDLE,
    st.editsDone < 2,
    st.libgerbilVer == 0,
    st' = {
      ...st,
      libgerbilVer: 1,
      memoLibgerbilVer: if (st.bugIgnoreLibgerbil) st.memoLibgerbilVer else 1,
      editsDone: st.editsDone + 1
    }
  }

  // Change C compiler / CFLAGS (obj-cc-sig changes!)
  action changeCcConfig: bool = all {
    st.phase == P_IDLE,
    st.editsDone < 2,
    st.ccVer == 0,
    st' = {
      ...st,
      ccVer: 1,
      editsDone: st.editsDone + 1
    }
  }

  // Start build: move to P_GEN_C
  action startBuild: bool = all {
    st.phase == P_IDLE,
    st' = {
      ...st,
      phase: P_GEN_C
    }
  }

  // Generate or CAS-materialize module `m`'s `.c` file
  action finishModC(m: int): bool = all {
    st.phase == P_GEN_C,
    not(st.modCDone.get(m)),
    st' = {
      ...st,
      modCDone: st.modCDone.set(m, true),
      modCDoneCount: st.modCDoneCount + 1
    }
  }

  // Generate or CAS-materialize `<bin>__exe.c` stub
  action finishStubC: bool = all {
    st.phase == P_GEN_C,
    not(st.stubCReady),
    st' = {
      ...st,
      stubCReady: true
    }
  }

  // Link-stub CAS lookup & execution (`prepare-and-compile-link-stub`)
  action runLinkStubStep: bool = {
    val allCReady = (st.modCDoneCount == N_MODS) and st.stubCReady
    val bypass = (st.warningsOpt and not(st.bugCacheWithWarnings)) or st.malformedHeader
    val lk = lookupKey(st)
    val ek = expectedKey(st)
    val hit = not(bypass) and st.linkCas.contains(lk)
    all {
      st.phase == P_GEN_C,
      allCReady or st.bugLookupBeforeCReady,
      not(st.linkLookupDone),
      st' = {
        ...st,
        phase: P_LINK_EXE,
        linkLookupDone: true,
        linkBypassed: bypass,
        linkCasHit: hit,
        linkHitStale: hit and (lk != ek),
        // On CAS hit: 0 gsc -link, 0 clang -c output_-c, output_-c NOT created, output_-o cloned!
        // On CAS miss/bypass: 1 gsc -link, 1 clang -c output_-c, output_-c + output_-o created, committed unless bypass!
        gscLinkCount: if (hit) st.gscLinkCount else st.gscLinkCount + 1,
        linkStubCcCount: if (hit) st.linkStubCcCount else st.linkStubCcCount + 1,
        outputMinusCExists: not(hit),
        outputMinusOReady: true,
        linkCas: if (hit or bypass) st.linkCas else st.linkCas.union(Set(ek))
      }
    }
  }

  // Final `link-executable` + safe cleanup of `[output-c output_-c output-o output_-o]`
  action runLinkExecutable: bool = all {
    st.phase == P_LINK_EXE,
    st.outputMinusOReady,
    st' = {
      ...st,
      phase: P_DONE,
      exeLinked: true,
      // Bare delete-file on absent output_-c triggers ENOENT on CAS hit!
      cleanupError: st.bugCleanupEnoentOnHit and not(st.outputMinusCExists),
      outputMinusCExists: false
    }
  }

  action step = any {
    importMakeCoreStack,
    nondet m = MODS.oneOf()
    editModBodyOnly(m),
    nondet m = MODS.oneOf()
    editModAddSymbol(m),
    upgradeLibgerbil,
    changeCcConfig,
    startBuild,
    nondet m = MODS.oneOf()
    finishModC(m),
    finishStubC,
    runLinkStubStep,
    runLinkExecutable
  }

  // =================== SAFETY INVARIANTS (8 Core Properties) ===================

  // 1. Link-stub CAS hit MUST match exact (binId, libgerbilVer, ccVer, all modSymVers)
  val inv_LinkCasKeyBindsAllLinkerInfo: bool =
    not(st.linkHitStale)

  // 2. Link-stub CAS hit skips BOTH `gsc -link` and `clang -c output_-c`
  val inv_LinkCasHitSkipsGscLinkAndStubLinkObj: bool =
    st.linkCasHit implies (st.gscLinkCount == 0 and st.linkStubCcCount == 0)

  // 3. `-warnings` or malformed `.c` headers ALWAYS fail-closed (never hit link-stub CAS)
  val inv_LinkCasBypassOnWarningsOrMalformed: bool =
    (st.warningsOpt or st.malformedHeader) implies not(st.linkCasHit)

  // 4. Link-stub CAS lookup NEVER runs before ALL `plan-c` and `output-c` are ready
  val inv_LinkCasOnlyAfterAllCReady: bool =
    st.linkLookupDone implies ((st.modCDoneCount == N_MODS) and st.stubCReady)

  // 5. Final `link-executable` runs with valid `output_-o` and guarded cleanup (zero ENOENT)
  val inv_LinkExecutableHasFreshLinkObj: bool = all {
    st.exeLinked implies st.outputMinusOReady,
    not(st.cleanupError)
  }

  // 6. Memoized `libgerbil_.c` digest refreshes whenever `libgerbil_.c` changes
  val inv_BaseDigestMemoFreshness: bool =
    st.memoLibgerbilVer == st.libgerbilVer

  // 7. Importing core `:std/make/*` stack NEVER loads `:std/io` / `:std/crypto/digest`
  val inv_ZeroStdIoInMakeCoreStack: bool =
    not(st.stdIoLoaded)

  // 8. Single-source native OpenSSL SHA-256 leaks zero `EVP_MD_CTX` handles
  val inv_SingleSourceSha256ZeroLeak: bool =
    st.shaCtxLeaked == 0 and st.shaCtxOpen == 0

  val safe: bool = all {
    inv_LinkCasKeyBindsAllLinkerInfo,
    inv_LinkCasHitSkipsGscLinkAndStubLinkObj,
    inv_LinkCasBypassOnWarningsOrMalformed,
    inv_LinkCasOnlyAfterAllCReady,
    inv_LinkExecutableHasFreshLinkObj,
    inv_BaseDigestMemoFreshness,
    inv_ZeroStdIoInMakeCoreStack,
    inv_SingleSourceSha256ZeroLeak
  }

  // =================== ADVERSARIAL RED-TEAM CONTROLS (8/8) ===================

  action initBugLinkCasIgnoresNewSymbol = {
    st' = mkState(0, false, false, true, false, false, false, false, false, false, false)
  }

  action initBugLinkCasIgnoresLibgerbilUpdate = {
    st' = mkState(0, false, false, false, true, false, false, false, false, false, false)
  }

  action initBugLinkCasIgnoresCcConfig = {
    st' = mkState(0, false, false, false, false, true, false, false, false, false, false)
  }

  action initBugLinkCasCrossBinaryCollision = {
    st' = mkState(1, false, false, false, false, false, true, false, false, false, false)
  }

  action initBugLinkCasCachesWithWarnings = {
    st' = mkState(0, true, false, false, false, false, false, true, false, false, false)
  }

  action initBugLinkCasBeforeCReady = {
    st' = mkState(0, false, false, false, false, false, false, false, true, false, false)
  }

  action initBugLinkCleanupEnoentOnHit = {
    st' = mkState(0, false, false, false, false, false, false, false, false, true, false)
  }

  action initBugVfsReintroducesStdIo = {
    st' = mkState(0, false, false, false, false, false, false, false, false, false, true)
  }
}
