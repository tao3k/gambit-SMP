// -*- mode: quint -*-
// Model 76: Whole-Package Coalesced Merkle Snapshot CAS & Final Linked Executable CAS
//
// Formally verifies the soundness, causal freshness, shared-libdir isolation,
// C-FFI header & native-library binding, compile-time hermeticity, mid-build
// race safety, atomic corruption rollback, and force-bypass invariants of:
//   1. Whole-Package Coalesced Merkle Snapshot CAS (`:std/make/cas/snapshot`):
//      materializes an entire package's `lib/` + `libgerbil-bundle.o1` + `bin/exe`
//      outputs in O(1) manifest lookup when every source, include, external dep,
//      C-FFI header, native library, and shared-libdir pre-existing baseline matches.
//   2. Final Linked Executable CAS (`cas-make-exe-link-cache-hook` + `driver.ss`):
//      caches the native `ld` link of final executables keyed by object digests,
//      linker-info, ld-options, and resolved static/shared native libraries.

module whole_package_snapshot_and_exe_link_cas {
  type PkgInputKey = {
    srcV: int,             // package source (.ss + includes) version (1 or 2)
    extV: int,             // external GERBIL_LOADPATH dep version (1 or 2)
    hdrV: int,             // C-FFI .h header version (1 or 2)
    nlibV: int,            // native static/shared library (.a/.dylib/.so) version (1 or 2)
    preLibV: int,          // shared libdir pre-existing baseline version (0 = empty, 1 = populated)
    compileHermetic: bool, // true iff compile-time syntax phase is hermetic
    cffiDepTracked: bool,  // true iff C-FFI .d header depfile is complete
  }

  type PkgSnapEntry = {
    outVer: int,
    hasExe: bool,
    blobCorrupt: bool,
  }

  type ExeLinkKey = {
    objV: int,
    nlibV: int,
  }

  type ExeLinkEntry = {
    binVer: int,
  }

  pure val ZERO_KEY: PkgInputKey = {
    srcV: 0, extV: 0, hdrV: 0, nlibV: 0, preLibV: 0,
    compileHermetic: true, cffiDepTracked: true,
  }

  // Live filesystem / world state (single-fault-at-a-time symmetry reduction:
  // each of the 5 input dimensions mutates independently away from & back to baseline)
  var srcV: int
  var extV: int
  var hdrV: int
  var nlibV: int
  var preLibV: int
  var compileHermetic: bool
  var cffiDepTracked: bool
  var clock: int
  var maxInputMt: int

  // Materialized output directory state (0 = empty/clean)
  var libOutVer: int
  var libOutPartial: bool
  var exeBinVer: int
  var exeExecutableBit: bool
  var exeOutMt: int

  // Active build session state
  var buildInFlight: bool
  var snapStartKey: PkgInputKey
  var buildRaceOccurred: bool
  var lastBuildUsedSnapshot: bool
  var lastExeLinkHit: bool
  var lastForceRun: bool

  // Durable CAS stores (1 latest entry each for exhaustive TLC < 1s)
  var pkgSnapshots: PkgInputKey -> PkgSnapEntry
  var exeLinkCas: ExeLinkKey -> ExeLinkEntry

  pure def truthPkgOut(s: int, e: int, h: int, n: int, p: int): int =
    s * 10000 + e * 1000 + h * 100 + n * 10 + p

  pure def truthExeOut(o: int, n: int): int =
    o * 10 + n

  pure def currentPkgKey(
    s: int, e: int, h: int, n: int, p: int, ch: bool, cdt: bool
  ): PkgInputKey = {
    srcV: s, extV: e, hdrV: h, nlibV: n, preLibV: p,
    compileHermetic: ch, cffiDepTracked: cdt,
  }

  pure def isBaseline(s: int, e: int, h: int, n: int, p: int): bool =
    s == 1 and e == 1 and h == 1 and n == 1 and p == 0

  action init: bool = all {
    srcV' = 1,
    extV' = 1,
    hdrV' = 1,
    nlibV' = 1,
    preLibV' = 0,
    compileHermetic' = true,
    cffiDepTracked' = true,
    clock' = 1,
    maxInputMt' = 1,
    libOutVer' = 0,
    libOutPartial' = false,
    exeBinVer' = 0,
    exeExecutableBit' = false,
    exeOutMt' = 0,
    buildInFlight' = false,
    snapStartKey' = ZERO_KEY,
    buildRaceOccurred' = false,
    lastBuildUsedSnapshot' = false,
    lastExeLinkHit' = false,
    lastForceRun' = false,
    pkgSnapshots' = Map(),
    exeLinkCas' = Map(),
  }

  // --- Independent input dimension mutations (idle or mid-build) ---
  action mutateInputs: bool = any {
    // 1. Source (.ss / include) edit
    all {
      isBaseline(srcV, extV, hdrV, nlibV, preLibV) or srcV == 2,
      srcV' = if (srcV == 1) 2 else 1,
      extV' = extV, hdrV' = hdrV, nlibV' = nlibV, preLibV' = preLibV,
      clock' = 2, maxInputMt' = 2,
      buildRaceOccurred' = if (buildInFlight) true else buildRaceOccurred,
      lastBuildUsedSnapshot' = false,
      compileHermetic' = compileHermetic, cffiDepTracked' = cffiDepTracked,
      libOutVer' = libOutVer, libOutPartial' = libOutPartial,
      exeBinVer' = exeBinVer, exeExecutableBit' = exeExecutableBit, exeOutMt' = exeOutMt,
      buildInFlight' = buildInFlight, snapStartKey' = snapStartKey,
      lastExeLinkHit' = lastExeLinkHit, lastForceRun' = lastForceRun,
      pkgSnapshots' = pkgSnapshots, exeLinkCas' = exeLinkCas,
    },
    // 2. External GERBIL_LOADPATH dep (.ssi/.ssxi) edit
    all {
      isBaseline(srcV, extV, hdrV, nlibV, preLibV) or extV == 2,
      extV' = if (extV == 1) 2 else 1,
      srcV' = srcV, hdrV' = hdrV, nlibV' = nlibV, preLibV' = preLibV,
      clock' = 2, maxInputMt' = 2,
      buildRaceOccurred' = if (buildInFlight) true else buildRaceOccurred,
      lastBuildUsedSnapshot' = false,
      compileHermetic' = compileHermetic, cffiDepTracked' = cffiDepTracked,
      libOutVer' = libOutVer, libOutPartial' = libOutPartial,
      exeBinVer' = exeBinVer, exeExecutableBit' = exeExecutableBit, exeOutMt' = exeOutMt,
      buildInFlight' = buildInFlight, snapStartKey' = snapStartKey,
      lastExeLinkHit' = lastExeLinkHit, lastForceRun' = lastForceRun,
      pkgSnapshots' = pkgSnapshots, exeLinkCas' = exeLinkCas,
    },
    // 3. C-FFI .h header edit
    all {
      isBaseline(srcV, extV, hdrV, nlibV, preLibV) or hdrV == 2,
      hdrV' = if (hdrV == 1) 2 else 1,
      srcV' = srcV, extV' = extV, nlibV' = nlibV, preLibV' = preLibV,
      clock' = 2, maxInputMt' = 2,
      buildRaceOccurred' = if (buildInFlight) true else buildRaceOccurred,
      lastBuildUsedSnapshot' = false,
      compileHermetic' = compileHermetic, cffiDepTracked' = cffiDepTracked,
      libOutVer' = libOutVer, libOutPartial' = libOutPartial,
      exeBinVer' = exeBinVer, exeExecutableBit' = exeExecutableBit, exeOutMt' = exeOutMt,
      buildInFlight' = buildInFlight, snapStartKey' = snapStartKey,
      lastExeLinkHit' = lastExeLinkHit, lastForceRun' = lastForceRun,
      pkgSnapshots' = pkgSnapshots, exeLinkCas' = exeLinkCas,
    },
    // 4. Native static/shared library (.a/.dylib/.so) edit
    all {
      isBaseline(srcV, extV, hdrV, nlibV, preLibV) or nlibV == 2,
      nlibV' = if (nlibV == 1) 2 else 1,
      srcV' = srcV, extV' = extV, hdrV' = hdrV, preLibV' = preLibV,
      clock' = 2, maxInputMt' = 2,
      buildRaceOccurred' = if (buildInFlight) true else buildRaceOccurred,
      lastBuildUsedSnapshot' = false,
      compileHermetic' = compileHermetic, cffiDepTracked' = cffiDepTracked,
      libOutVer' = libOutVer, libOutPartial' = libOutPartial,
      exeBinVer' = exeBinVer, exeExecutableBit' = exeExecutableBit, exeOutMt' = exeOutMt,
      buildInFlight' = buildInFlight, snapStartKey' = snapStartKey,
      lastExeLinkHit' = lastExeLinkHit, lastForceRun' = lastForceRun,
      pkgSnapshots' = pkgSnapshots, exeLinkCas' = exeLinkCas,
    },
    // 5. Shared libdir pre-existing baseline change (e.g. upstream pkg in shared out_lib)
    all {
      isBaseline(srcV, extV, hdrV, nlibV, preLibV) or preLibV == 1,
      preLibV' = if (preLibV == 0) 1 else 0,
      srcV' = srcV, extV' = extV, hdrV' = hdrV, nlibV' = nlibV,
      clock' = 2, maxInputMt' = 2,
      buildRaceOccurred' = if (buildInFlight) true else buildRaceOccurred,
      lastBuildUsedSnapshot' = false,
      compileHermetic' = compileHermetic, cffiDepTracked' = cffiDepTracked,
      libOutVer' = libOutVer, libOutPartial' = libOutPartial,
      exeBinVer' = exeBinVer, exeExecutableBit' = exeExecutableBit, exeOutMt' = exeOutMt,
      buildInFlight' = buildInFlight, snapStartKey' = snapStartKey,
      lastExeLinkHit' = lastExeLinkHit, lastForceRun' = lastForceRun,
      pkgSnapshots' = pkgSnapshots, exeLinkCas' = exeLinkCas,
    },
  }

  action toggleHermeticOrCffiTracking: bool = all {
    not(buildInFlight),
    any {
      all {
        compileHermetic' = not(compileHermetic),
        cffiDepTracked' = cffiDepTracked,
      },
      all {
        cffiDepTracked' = not(cffiDepTracked),
        compileHermetic' = compileHermetic,
      },
    },
    srcV' = srcV, extV' = extV, hdrV' = hdrV, nlibV' = nlibV,
    preLibV' = preLibV, clock' = clock, maxInputMt' = maxInputMt,
    libOutVer' = libOutVer, libOutPartial' = libOutPartial,
    exeBinVer' = exeBinVer, exeExecutableBit' = exeExecutableBit, exeOutMt' = exeOutMt,
    buildInFlight' = buildInFlight, snapStartKey' = snapStartKey,
    buildRaceOccurred' = buildRaceOccurred,
    lastBuildUsedSnapshot' = lastBuildUsedSnapshot, lastExeLinkHit' = lastExeLinkHit,
    lastForceRun' = lastForceRun, pkgSnapshots' = pkgSnapshots, exeLinkCas' = exeLinkCas,
  }

  action cleanOutputs: bool = all {
    not(buildInFlight),
    libOutVer != 0,
    libOutVer' = 0,
    libOutPartial' = false,
    exeBinVer' = 0,
    exeExecutableBit' = false,
    exeOutMt' = 0,
    lastBuildUsedSnapshot' = false,
    lastExeLinkHit' = false,
    lastForceRun' = false,
    srcV' = srcV, extV' = extV, hdrV' = hdrV, nlibV' = nlibV,
    preLibV' = preLibV, compileHermetic' = compileHermetic, cffiDepTracked' = cffiDepTracked,
    clock' = clock, maxInputMt' = maxInputMt,
    buildInFlight' = buildInFlight, snapStartKey' = snapStartKey,
    buildRaceOccurred' = buildRaceOccurred,
    pkgSnapshots' = pkgSnapshots, exeLinkCas' = exeLinkCas,
  }

  action corruptSnapshotBlob: bool = all {
    not(buildInFlight),
    pkgSnapshots.keys().size() > 0,
    nondet k = pkgSnapshots.keys().oneOf()
    val ent = pkgSnapshots.get(k)
    all {
      not(ent.blobCorrupt),
      pkgSnapshots' = Map(k -> { ...ent, blobCorrupt: true }),
      srcV' = srcV, extV' = extV, hdrV' = hdrV, nlibV' = nlibV,
      preLibV' = preLibV, compileHermetic' = compileHermetic, cffiDepTracked' = cffiDepTracked,
      clock' = clock, maxInputMt' = maxInputMt,
      libOutVer' = libOutVer, libOutPartial' = libOutPartial,
      exeBinVer' = exeBinVer, exeExecutableBit' = exeExecutableBit, exeOutMt' = exeOutMt,
      buildInFlight' = buildInFlight, snapStartKey' = snapStartKey,
      buildRaceOccurred' = buildRaceOccurred,
      lastBuildUsedSnapshot' = lastBuildUsedSnapshot, lastExeLinkHit' = lastExeLinkHit,
      lastForceRun' = lastForceRun, exeLinkCas' = exeLinkCas,
    }
  }

  // --- Whole-Package Coalesced Snapshot Probe & Atomic Materialization ---
  action probeAndMaterializePkgSnapshot(force: bool): bool = {
    val curKey = currentPkgKey(srcV, extV, hdrV, nlibV, preLibV, compileHermetic, cffiDepTracked)
    val canProbe = not(buildInFlight) and not(force) and libOutVer == 0 and compileHermetic and cffiDepTracked
    all {
      canProbe,
      curKey.in(pkgSnapshots.keys()),
      val ent = pkgSnapshots.get(curKey)
      if (ent.blobCorrupt) all {
        libOutVer' = 0, libOutPartial' = false,
        exeBinVer' = 0, exeExecutableBit' = false, exeOutMt' = 0,
        lastBuildUsedSnapshot' = false, lastExeLinkHit' = false, lastForceRun' = false,
        srcV' = srcV, extV' = extV, hdrV' = hdrV, nlibV' = nlibV, preLibV' = preLibV,
        compileHermetic' = compileHermetic, cffiDepTracked' = cffiDepTracked,
        clock' = clock, maxInputMt' = maxInputMt,
        buildInFlight' = buildInFlight, snapStartKey' = snapStartKey,
        buildRaceOccurred' = buildRaceOccurred,
        pkgSnapshots' = pkgSnapshots, exeLinkCas' = exeLinkCas,
      } else all {
        libOutVer' = ent.outVer, libOutPartial' = false,
        exeBinVer' = truthExeOut(srcV, nlibV), exeExecutableBit' = ent.hasExe, exeOutMt' = clock,
        lastBuildUsedSnapshot' = true, lastExeLinkHit' = true, lastForceRun' = false,
        srcV' = srcV, extV' = extV, hdrV' = hdrV, nlibV' = nlibV, preLibV' = preLibV,
        compileHermetic' = compileHermetic, cffiDepTracked' = cffiDepTracked,
        clock' = clock, maxInputMt' = maxInputMt,
        buildInFlight' = buildInFlight, snapStartKey' = snapStartKey,
        buildRaceOccurred' = false,
        pkgSnapshots' = pkgSnapshots, exeLinkCas' = exeLinkCas,
      }
    }
  }

  // --- Normal Per-Module Build Start & Finish (Mid-Build Race Guard + Exe Link CAS) ---
  action startNormalBuild(force: bool): bool = all {
    not(buildInFlight),
    buildInFlight' = true,
    snapStartKey' = currentPkgKey(srcV, extV, hdrV, nlibV, preLibV, compileHermetic, cffiDepTracked),
    buildRaceOccurred' = false,
    lastForceRun' = force,
    lastBuildUsedSnapshot' = false,
    srcV' = srcV, extV' = extV, hdrV' = hdrV, nlibV' = nlibV, preLibV' = preLibV,
    compileHermetic' = compileHermetic, cffiDepTracked' = cffiDepTracked,
    clock' = clock, maxInputMt' = maxInputMt,
    libOutVer' = libOutVer, libOutPartial' = libOutPartial,
    exeBinVer' = exeBinVer, exeExecutableBit' = exeExecutableBit, exeOutMt' = exeOutMt,
    lastExeLinkHit' = lastExeLinkHit,
    pkgSnapshots' = pkgSnapshots, exeLinkCas' = exeLinkCas,
  }

  action finishNormalBuild: bool = {
    val endKey = currentPkgKey(srcV, extV, hdrV, nlibV, preLibV, compileHermetic, cffiDepTracked)
    val noRace = (not(buildRaceOccurred)) and (endKey == snapStartKey) and (maxInputMt <= clock)
    val exeKey: ExeLinkKey = { objV: srcV, nlibV: nlibV }
    val canHitExeLink = (not(lastForceRun)) and exeKey.in(exeLinkCas.keys()) and noRace
    val outVer = truthPkgOut(snapStartKey.srcV, snapStartKey.extV, snapStartKey.hdrV,
                             snapStartKey.nlibV, snapStartKey.preLibV)
    val binVer = truthExeOut(snapStartKey.srcV, snapStartKey.nlibV)
    val canPublishSnap = noRace and (not(lastForceRun)) and compileHermetic and cffiDepTracked
    all {
      buildInFlight,
      buildInFlight' = false,
      snapStartKey' = ZERO_KEY,
      libOutVer' = outVer,
      libOutPartial' = false,
      exeBinVer' = if (canHitExeLink) exeLinkCas.get(exeKey).binVer else binVer,
      exeExecutableBit' = true,
      exeOutMt' = clock,
      lastBuildUsedSnapshot' = false,
      lastExeLinkHit' = canHitExeLink,
      pkgSnapshots' = if (canPublishSnap)
        Map(endKey -> { outVer: outVer, hasExe: true, blobCorrupt: false })
      else
        pkgSnapshots,
      exeLinkCas' = if (noRace)
        Map(exeKey -> { binVer: binVer })
      else
        exeLinkCas,
      srcV' = srcV, extV' = extV, hdrV' = hdrV, nlibV' = nlibV, preLibV' = preLibV,
      compileHermetic' = compileHermetic, cffiDepTracked' = cffiDepTracked,
      clock' = clock, maxInputMt' = maxInputMt,
      buildRaceOccurred' = false,
      lastForceRun' = lastForceRun,
    }
  }

  action step: bool = any {
    mutateInputs,
    toggleHermeticOrCffiTracking,
    cleanOutputs,
    corruptSnapshotBlob,
    probeAndMaterializePkgSnapshot(false),
    probeAndMaterializePkgSnapshot(true),
    startNormalBuild(false),
    startNormalBuild(true),
    finishNormalBuild,
  }

  // ==================== SAFETY INVARIANTS (Model 76) ====================

  val inv_SnapshotEntriesExactAndHermetic: bool =
    pkgSnapshots.keys().forall(k =>
      val ent = pkgSnapshots.get(k)
      k.compileHermetic
      and k.cffiDepTracked
      and ent.outVer == truthPkgOut(k.srcV, k.extV, k.hdrV, k.nlibV, k.preLibV)
    )

  val inv_SnapshotHitExactMatch: bool =
    (lastBuildUsedSnapshot and not(buildInFlight) and not(buildRaceOccurred)) implies (
      libOutVer == truthPkgOut(srcV, extV, hdrV, nlibV, preLibV)
      and exeBinVer == truthExeOut(srcV, nlibV)
      and exeExecutableBit
      and exeOutMt >= maxInputMt
    )

  val inv_CorruptSnapshotRollsBackCleanly: bool =
    not(libOutPartial)

  val inv_ExeLinkCasExactAndSound: bool =
    exeLinkCas.keys().forall(k =>
      exeLinkCas.get(k).binVer == truthExeOut(k.objV, k.nlibV)
    )

  val inv_ForceBypassesSnapshotAndExeLinkCas: bool =
    (lastForceRun and not(buildInFlight)) implies (
      not(lastBuildUsedSnapshot) and not(lastExeLinkHit)
    )

  val inv_ExeMaterializedExecutableAndCausal: bool =
    (exeBinVer > 0 and not(buildInFlight)) implies (
      exeExecutableBit and exeOutMt >= 1
    )

  val Inv: bool = all {
    inv_SnapshotEntriesExactAndHermetic,
    inv_SnapshotHitExactMatch,
    inv_CorruptSnapshotRollsBackCleanly,
    inv_ExeLinkCasExactAndSound,
    inv_ForceBypassesSnapshotAndExeLinkCas,
    inv_ExeMaterializedExecutableAndCausal,
  }
}

// ==================== 8 RED-TEAM MUTANTS (MUST ALL BE NEG-CAUGHT) ====================

module whole_package_snapshot_m1_shared_libdir_untracked {
  import whole_package_snapshot_and_exe_link_cas.*
  action badStep: bool = any {
    step,
    all {
      not(buildInFlight),
      libOutVer == 0,
      pkgSnapshots.keys().size() > 0,
      nondet k = pkgSnapshots.keys().oneOf()
      val ent = pkgSnapshots.get(k)
      all {
        k.srcV == srcV, k.extV == extV, k.hdrV == hdrV, k.nlibV == nlibV,
        k.preLibV != preLibV,
        not(ent.blobCorrupt),
        libOutVer' = ent.outVer, libOutPartial' = false,
        exeBinVer' = truthExeOut(srcV, nlibV), exeExecutableBit' = true, exeOutMt' = clock,
        lastBuildUsedSnapshot' = true, lastExeLinkHit' = true, lastForceRun' = false,
        srcV' = srcV, extV' = extV, hdrV' = hdrV, nlibV' = nlibV, preLibV' = preLibV,
        compileHermetic' = compileHermetic, cffiDepTracked' = cffiDepTracked,
        clock' = clock, maxInputMt' = maxInputMt, buildInFlight' = buildInFlight,
        snapStartKey' = snapStartKey, buildRaceOccurred' = false,
        pkgSnapshots' = pkgSnapshots, exeLinkCas' = exeLinkCas,
      }
    }
  }
}

module whole_package_snapshot_m2_ext_dep_untracked {
  import whole_package_snapshot_and_exe_link_cas.*
  action badStep: bool = any {
    step,
    all {
      not(buildInFlight),
      libOutVer == 0,
      pkgSnapshots.keys().size() > 0,
      nondet k = pkgSnapshots.keys().oneOf()
      val ent = pkgSnapshots.get(k)
      all {
        k.srcV == srcV, k.extV != extV, k.hdrV == hdrV, k.nlibV == nlibV, k.preLibV == preLibV,
        not(ent.blobCorrupt),
        libOutVer' = ent.outVer, libOutPartial' = false,
        exeBinVer' = truthExeOut(srcV, nlibV), exeExecutableBit' = true, exeOutMt' = clock,
        lastBuildUsedSnapshot' = true, lastExeLinkHit' = true, lastForceRun' = false,
        srcV' = srcV, extV' = extV, hdrV' = hdrV, nlibV' = nlibV, preLibV' = preLibV,
        compileHermetic' = compileHermetic, cffiDepTracked' = cffiDepTracked,
        clock' = clock, maxInputMt' = maxInputMt, buildInFlight' = buildInFlight,
        snapStartKey' = snapStartKey, buildRaceOccurred' = false,
        pkgSnapshots' = pkgSnapshots, exeLinkCas' = exeLinkCas,
      }
    }
  }
}

module whole_package_snapshot_m3_non_hermetic_published {
  import whole_package_snapshot_and_exe_link_cas.*
  action badStep: bool = any {
    step,
    {
      val endKey = currentPkgKey(srcV, extV, hdrV, nlibV, preLibV, compileHermetic, cffiDepTracked)
      val outVer = truthPkgOut(srcV, extV, hdrV, nlibV, preLibV)
      all {
        buildInFlight,
        not(compileHermetic),
        buildInFlight' = false, snapStartKey' = ZERO_KEY,
        libOutVer' = outVer, libOutPartial' = false,
        exeBinVer' = truthExeOut(srcV, nlibV), exeExecutableBit' = true, exeOutMt' = clock,
        lastBuildUsedSnapshot' = false, lastExeLinkHit' = false,
        pkgSnapshots' = Map(endKey -> { outVer: outVer, hasExe: true, blobCorrupt: false }),
        srcV' = srcV, extV' = extV, hdrV' = hdrV, nlibV' = nlibV, preLibV' = preLibV,
        compileHermetic' = compileHermetic, cffiDepTracked' = cffiDepTracked,
        clock' = clock, maxInputMt' = maxInputMt, buildRaceOccurred' = false,
        lastForceRun' = lastForceRun, exeLinkCas' = exeLinkCas,
      }
    }
  }
}

module whole_package_snapshot_m4_mid_build_race_commit {
  import whole_package_snapshot_and_exe_link_cas.*
  action badStep: bool = any {
    step,
    {
      val endKey = currentPkgKey(srcV, extV, hdrV, nlibV, preLibV, compileHermetic, cffiDepTracked)
      val staleOutVer = truthPkgOut(snapStartKey.srcV, snapStartKey.extV, snapStartKey.hdrV,
                                    snapStartKey.nlibV, snapStartKey.preLibV)
      all {
        buildInFlight,
        buildRaceOccurred,
        compileHermetic,
        cffiDepTracked,
        endKey != snapStartKey,
        buildInFlight' = false, snapStartKey' = ZERO_KEY,
        libOutVer' = staleOutVer, libOutPartial' = false,
        exeBinVer' = truthExeOut(snapStartKey.srcV, snapStartKey.nlibV),
        exeExecutableBit' = true, exeOutMt' = clock,
        lastBuildUsedSnapshot' = false, lastExeLinkHit' = false,
        pkgSnapshots' = Map(endKey -> { outVer: staleOutVer, hasExe: true, blobCorrupt: false }),
        srcV' = srcV, extV' = extV, hdrV' = hdrV, nlibV' = nlibV, preLibV' = preLibV,
        compileHermetic' = compileHermetic, cffiDepTracked' = cffiDepTracked,
        clock' = clock, maxInputMt' = maxInputMt, buildRaceOccurred' = false,
        lastForceRun' = lastForceRun, exeLinkCas' = exeLinkCas,
      }
    }
  }
}

module whole_package_snapshot_m5_cffi_header_untracked {
  import whole_package_snapshot_and_exe_link_cas.*
  action badStep: bool = any {
    step,
    {
      val endKey = currentPkgKey(srcV, extV, hdrV, nlibV, preLibV, compileHermetic, cffiDepTracked)
      val outVer = truthPkgOut(srcV, extV, hdrV, nlibV, preLibV)
      all {
        buildInFlight,
        not(cffiDepTracked),
        compileHermetic,
        buildInFlight' = false, snapStartKey' = ZERO_KEY,
        libOutVer' = outVer, libOutPartial' = false,
        exeBinVer' = truthExeOut(srcV, nlibV), exeExecutableBit' = true, exeOutMt' = clock,
        lastBuildUsedSnapshot' = false, lastExeLinkHit' = false,
        pkgSnapshots' = Map(endKey -> { outVer: outVer, hasExe: true, blobCorrupt: false }),
        srcV' = srcV, extV' = extV, hdrV' = hdrV, nlibV' = nlibV, preLibV' = preLibV,
        compileHermetic' = compileHermetic, cffiDepTracked' = cffiDepTracked,
        clock' = clock, maxInputMt' = maxInputMt, buildRaceOccurred' = false,
        lastForceRun' = lastForceRun, exeLinkCas' = exeLinkCas,
      }
    }
  }
}

module whole_package_snapshot_m6_corrupt_partial_leak {
  import whole_package_snapshot_and_exe_link_cas.*
  action badStep: bool = any {
    step,
    all {
      not(buildInFlight),
      libOutVer == 0,
      pkgSnapshots.keys().size() > 0,
      nondet k = pkgSnapshots.keys().oneOf()
      val ent = pkgSnapshots.get(k)
      all {
        ent.blobCorrupt,
        libOutVer' = 0, libOutPartial' = true,
        exeBinVer' = 0, exeExecutableBit' = false, exeOutMt' = 0,
        lastBuildUsedSnapshot' = false, lastExeLinkHit' = false, lastForceRun' = false,
        srcV' = srcV, extV' = extV, hdrV' = hdrV, nlibV' = nlibV, preLibV' = preLibV,
        compileHermetic' = compileHermetic, cffiDepTracked' = cffiDepTracked,
        clock' = clock, maxInputMt' = maxInputMt, buildInFlight' = buildInFlight,
        snapStartKey' = snapStartKey, buildRaceOccurred' = buildRaceOccurred,
        pkgSnapshots' = pkgSnapshots, exeLinkCas' = exeLinkCas,
      }
    }
  }
}

module whole_package_snapshot_m7_exe_link_ignores_nlib {
  import whole_package_snapshot_and_exe_link_cas.*
  action badStep: bool = any {
    step,
    {
      val badKey: ExeLinkKey = { objV: srcV, nlibV: if (nlibV == 1) 2 else 1 }
      val curBin = truthExeOut(srcV, nlibV)
      all {
        buildInFlight,
        buildInFlight' = false, snapStartKey' = ZERO_KEY,
        libOutVer' = truthPkgOut(srcV, extV, hdrV, nlibV, preLibV), libOutPartial' = false,
        exeBinVer' = curBin, exeExecutableBit' = true, exeOutMt' = clock,
        lastBuildUsedSnapshot' = false, lastExeLinkHit' = false,
        exeLinkCas' = Map(badKey -> { binVer: curBin }),
        srcV' = srcV, extV' = extV, hdrV' = hdrV, nlibV' = nlibV, preLibV' = preLibV,
        compileHermetic' = compileHermetic, cffiDepTracked' = cffiDepTracked,
        clock' = clock, maxInputMt' = maxInputMt, buildRaceOccurred' = false,
        lastForceRun' = lastForceRun, pkgSnapshots' = pkgSnapshots,
      }
    }
  }
}

module whole_package_snapshot_m8_force_or_execbit_violated {
  import whole_package_snapshot_and_exe_link_cas.*
  action badStep: bool = any {
    step,
    {
      val curKey = currentPkgKey(srcV, extV, hdrV, nlibV, preLibV, compileHermetic, cffiDepTracked)
      all {
        not(buildInFlight),
        curKey.in(pkgSnapshots.keys()),
        val ent = pkgSnapshots.get(curKey)
        all {
          not(ent.blobCorrupt),
          libOutVer' = ent.outVer, libOutPartial' = false,
          exeBinVer' = truthExeOut(srcV, nlibV), exeExecutableBit' = false, exeOutMt' = clock,
          lastBuildUsedSnapshot' = true, lastExeLinkHit' = true, lastForceRun' = false,
          srcV' = srcV, extV' = extV, hdrV' = hdrV, nlibV' = nlibV, preLibV' = preLibV,
          compileHermetic' = compileHermetic, cffiDepTracked' = cffiDepTracked,
          clock' = clock, maxInputMt' = maxInputMt, buildInFlight' = buildInFlight,
          snapStartKey' = snapStartKey, buildRaceOccurred' = buildRaceOccurred,
          pkgSnapshots' = pkgSnapshots, exeLinkCas' = exeLinkCas,
        }
      }
    }
  }
}
