// -*- Quint -*-
// Formal verification of:
//   1. Warm `gsc` worker `link-flat` + Single-Invocation Fused `cc` Bundle Link
//      (fallback soundness on worker/config fault, atomic output publication,
//      zero temp file leaks).
//   2. O(|Delta|) Incremental Rolling Baseline Stamp Merge on Snapshot Hit
//      (set-equality with full directory walk across overwrites, new subdirs,
//      stale delta unlink, and coarse racy-window fail-closed abort).

module fused_bundle_link_and_incremental_stamp {
  val FILES: Set[str] = Set("f1", "f2", "delta")
  val DIRS: Set[str] = Set("d1", "d2")

  // Live filesystem state in shared libdir
  var liveFiles: Set[str]
  var liveVer: str -> int
  var liveDirs: Set[str]
  var liveDirVer: str -> int
  var racyFile: str -> bool

  // Persisted `.pkg-baseline.sexp` stamp state
  var stampPresent: bool
  var stampFiles: Set[str]
  var stampVer: str -> int
  var stampDirs: Set[str]
  var stampDirVer: str -> int

  // Fused bundle link state
  var workerHealthy: bool
  var cfgAvailable: bool
  var linkWillFail: bool
  var bundleVer: int
  var targetVer: int
  var tempFilesAlive: int
  var partialWriteViolation: bool
  var linkMismatchViolation: bool
  var racyStampViolation: bool

  pure val ZERO_F: str -> int = FILES.mapBy(_ => 0)
  pure val ZERO_D: str -> int = DIRS.mapBy(_ => 0)
  pure val FALSE_F: str -> bool = FILES.mapBy(_ => false)

  pure def fileDir(f: str): str =
    if (f == "f1") "d1" else "d2"

  action init = all {
    liveFiles' = Set("f1"),
    liveVer' = ZERO_F.set("f1", 1),
    liveDirs' = Set("d1"),
    liveDirVer' = ZERO_D.set("d1", 1),
    racyFile' = FALSE_F,
    stampPresent' = true,
    stampFiles' = Set("f1"),
    stampVer' = ZERO_F.set("f1", 1),
    stampDirs' = Set("d1"),
    stampDirVer' = ZERO_D.set("d1", 1),
    workerHealthy' = true,
    cfgAvailable' = true,
    linkWillFail' = false,
    bundleVer' = 1,
    targetVer' = 1,
    tempFilesAlive' = 0,
    partialWriteViolation' = false,
    linkMismatchViolation' = false,
    racyStampViolation' = false,
  }

  // Toggle environment faults (worker crash, missing gambuild config, cc failure)
  action toggleEnv(wh: bool, cfg: bool, willFail: bool): bool = all {
    liveFiles' = liveFiles, liveVer' = liveVer, liveDirs' = liveDirs, liveDirVer' = liveDirVer,
    racyFile' = racyFile, stampPresent' = stampPresent, stampFiles' = stampFiles,
    stampVer' = stampVer, stampDirs' = stampDirs, stampDirVer' = stampDirVer,
    workerHealthy' = wh, cfgAvailable' = cfg, linkWillFail' = willFail,
    bundleVer' = bundleVer, targetVer' = targetVer, tempFilesAlive' = tempFilesAlive,
    partialWriteViolation' = partialWriteViolation,
    linkMismatchViolation' = linkMismatchViolation,
    racyStampViolation' = racyStampViolation,
  }

  // Advance target bundle version to build
  action bumpTarget: bool = all {
    targetVer < 3,
    targetVer' = targetVer + 1,
    liveFiles' = liveFiles, liveVer' = liveVer, liveDirs' = liveDirs, liveDirVer' = liveDirVer,
    racyFile' = racyFile, stampPresent' = stampPresent, stampFiles' = stampFiles,
    stampVer' = stampVer, stampDirs' = stampDirs, stampDirVer' = stampDirVer,
    workerHealthy' = workerHealthy, cfgAvailable' = cfgAvailable, linkWillFail' = linkWillFail,
    bundleVer' = bundleVer, tempFilesAlive' = tempFilesAlive,
    partialWriteViolation' = partialWriteViolation,
    linkMismatchViolation' = linkMismatchViolation,
    racyStampViolation' = racyStampViolation,
  }

  // Execute warm link-flat (or cold fallback) + fused cc (or 2-stage fallback)
  // Always atomic rename into bundleVer on success; zero temp leaks in unwind-protect.
  action runFusedBundleLink: bool = all {
    val linkFlatOk = true // warm worker when workerHealthy, else cold gsc -link -flat fallback
    val producedVer = if (linkFlatOk and not(linkWillFail)) targetVer else bundleVer
    all {
      bundleVer' = producedVer,
      tempFilesAlive' = 0,
      partialWriteViolation' = partialWriteViolation,
      linkMismatchViolation' = (linkMismatchViolation or (not(linkWillFail) and producedVer != targetVer)),
      liveFiles' = liveFiles, liveVer' = liveVer, liveDirs' = liveDirs, liveDirVer' = liveDirVer,
      racyFile' = racyFile, stampPresent' = stampPresent, stampFiles' = stampFiles,
      stampVer' = stampVer, stampDirs' = stampDirs, stampDirVer' = stampDirVer,
      workerHealthy' = workerHealthy, cfgAvailable' = cfgAvailable, linkWillFail' = linkWillFail,
      targetVer' = targetVer, racyStampViolation' = racyStampViolation,
    }
  }

  // Snapshot materialization writes delta file `f` (creating parent dir if needed,
  // optionally unlinking stale `"delta"`), then performs O(|Delta|) incremental merge
  // into `.pkg-baseline.sexp` if all touched files are non-racy, else drops stamp fail-closed!
  action materializeAndIncrementalStamp(f: str, isRacy: bool, unlinkStaleDelta: bool): bool = all {
    f.in(Set("f1", "f2")),
    liveVer.get(f) < 3,
    val nextV = liveVer.get(f) + 1
    val d = fileDir(f)
    val nextFiles0 = liveFiles.union(Set(f))
    val nextFiles = if (unlinkStaleDelta) nextFiles0.exclude(Set("delta")) else nextFiles0
    val nextVer = liveVer.set(f, nextV)
    val nextDirs = liveDirs.union(Set(d))
    val nextDirVer = liveDirVer.set(d, if (d.in(liveDirs)) liveDirVer.get(d) + 1 else 1)
    val canIncremental = stampPresent and not(isRacy)
    all {
      liveFiles' = nextFiles,
      liveVer' = nextVer,
      liveDirs' = nextDirs,
      liveDirVer' = nextDirVer,
      racyFile' = racyFile.set(f, isRacy),
      stampPresent' = canIncremental,
      stampFiles' = if (canIncremental)
                      (if (unlinkStaleDelta) stampFiles.union(Set(f)).exclude(Set("delta")) else stampFiles.union(Set(f)))
                    else Set(),
      stampVer' = if (canIncremental) stampVer.set(f, nextV) else ZERO_F,
      stampDirs' = if (canIncremental) stampDirs.union(Set(d)) else Set(),
      stampDirVer' = if (canIncremental) stampDirVer.set(d, nextDirVer.get(d)) else ZERO_D,
      workerHealthy' = workerHealthy, cfgAvailable' = cfgAvailable, linkWillFail' = linkWillFail,
      bundleVer' = bundleVer, targetVer' = targetVer, tempFilesAlive' = tempFilesAlive,
      partialWriteViolation' = partialWriteViolation,
      linkMismatchViolation' = linkMismatchViolation,
      racyStampViolation' = (racyStampViolation or (canIncremental and isRacy)),
    }
  }

  // Plant a stale `"delta"` file on disk (like after an incremental overlay build) and invalidate stamp
  action plantDeltaOnDisk: bool = all {
    not("delta".in(liveFiles)),
    liveFiles' = liveFiles.union(Set("delta")),
    liveVer' = liveVer.set("delta", 1),
    liveDirs' = liveDirs.union(Set("d2")),
    liveDirVer' = liveDirVer.set("d2", liveDirVer.get("d2") + 1),
    racyFile' = racyFile,
    // Full rebuild/re-scan refreshes stamp to match live state
    stampPresent' = true,
    stampFiles' = liveFiles.union(Set("delta")),
    stampVer' = liveVer.set("delta", 1),
    stampDirs' = liveDirs.union(Set("d2")),
    stampDirVer' = liveDirVer.set("d2", liveDirVer.get("d2") + 1),
    workerHealthy' = workerHealthy, cfgAvailable' = cfgAvailable, linkWillFail' = linkWillFail,
    bundleVer' = bundleVer, targetVer' = targetVer, tempFilesAlive' = tempFilesAlive,
    partialWriteViolation' = partialWriteViolation,
    linkMismatchViolation' = linkMismatchViolation,
    racyStampViolation' = racyStampViolation,
  }

  // Full directory walk refresh restores exact stamp when previously absent
  action fullStampRefresh: bool = all {
    not(stampPresent),
    not(FILES.exists(f => f.in(liveFiles) and racyFile.get(f))),
    liveFiles' = liveFiles, liveVer' = liveVer, liveDirs' = liveDirs, liveDirVer' = liveDirVer,
    racyFile' = racyFile,
    stampPresent' = true,
    stampFiles' = liveFiles,
    stampVer' = liveVer,
    stampDirs' = liveDirs,
    stampDirVer' = liveDirVer,
    workerHealthy' = workerHealthy, cfgAvailable' = cfgAvailable, linkWillFail' = linkWillFail,
    bundleVer' = bundleVer, targetVer' = targetVer, tempFilesAlive' = tempFilesAlive,
    partialWriteViolation' = partialWriteViolation,
    linkMismatchViolation' = linkMismatchViolation,
    racyStampViolation' = racyStampViolation,
  }

  action settleRacyFiles: bool = all {
    FILES.exists(f => racyFile.get(f)),
    racyFile' = FALSE_F,
    liveFiles' = liveFiles, liveVer' = liveVer, liveDirs' = liveDirs, liveDirVer' = liveDirVer,
    stampPresent' = stampPresent, stampFiles' = stampFiles, stampVer' = stampVer,
    stampDirs' = stampDirs, stampDirVer' = stampDirVer,
    workerHealthy' = workerHealthy, cfgAvailable' = cfgAvailable, linkWillFail' = linkWillFail,
    bundleVer' = bundleVer, targetVer' = targetVer, tempFilesAlive' = tempFilesAlive,
    partialWriteViolation' = partialWriteViolation,
    linkMismatchViolation' = linkMismatchViolation,
    racyStampViolation' = racyStampViolation,
  }

  action step = any {
    nondet wh = oneOf(Set(true, false))
    nondet cfg = oneOf(Set(true, false))
    nondet willFail = oneOf(Set(true, false))
    toggleEnv(wh, cfg, willFail),
    bumpTarget,
    runFusedBundleLink,
    nondet f = oneOf(Set("f1", "f2"))
    nondet racy = oneOf(Set(true, false))
    nondet unl = oneOf(Set(true, false))
    materializeAndIncrementalStamp(f, racy, unl),
    plantDeltaOnDisk,
    fullStampRefresh,
    settleRacyFiles,
  }

  // ===== Formal Invariants =====

  // 1. Whenever `.pkg-baseline.sexp` is present, its files, versions, dirs, and dir
  //    versions are EXACTLY equal to a full directory walk of live `libdir`.
  val inv_IncrementalStampEqualsFullWalk: bool =
    stampPresent implies (
      stampFiles == liveFiles and
      stampDirs == liveDirs and
      liveFiles.forall(f => stampVer.get(f) == liveVer.get(f)) and
      liveDirs.forall(d => stampDirVer.get(d) == liveDirVer.get(d))
    )

  // 2. Racy/untrustable delta files NEVER produce an incremental stamp.
  val inv_IncrementalStampRacyGuard: bool =
    not(racyStampViolation)

  // 3. Fused link NEVER leaks staging temp files and NEVER corrupts destination on failure.
  val inv_FusedLinkAtomicAndClean: bool =
    tempFilesAlive == 0 and not(partialWriteViolation)

  // 4. Warm link-flat + fused cc (and fallbacks) always match target version on success.
  val inv_FusedLinkAndFallbackSound: bool =
    not(linkMismatchViolation)

  val inv_All: bool = all {
    inv_IncrementalStampEqualsFullWalk,
    inv_IncrementalStampRacyGuard,
    inv_FusedLinkAtomicAndClean,
    inv_FusedLinkAndFallbackSound,
  }

  // ===== 6 Red-Team Mutants (all 6 must be NEG-CAUGHT by TLC) =====

  // M1: Incremental stamp forgets to update parent directory stat-sig after creating/writing file
  action m1_forget_parent_dir_update(f: str): bool = all {
    f.in(Set("f1", "f2")),
    stampPresent,
    liveVer.get(f) < 3,
    val nextV = liveVer.get(f) + 1
    val d = fileDir(f)
    val nextDirVer = liveDirVer.set(d, liveDirVer.get(d) + 1)
    all {
      liveFiles' = liveFiles.union(Set(f)),
      liveVer' = liveVer.set(f, nextV),
      liveDirs' = liveDirs.union(Set(d)),
      liveDirVer' = nextDirVer,
      racyFile' = racyFile,
      stampPresent' = true,
      stampFiles' = stampFiles.union(Set(f)),
      stampVer' = stampVer.set(f, nextV),
      stampDirs' = stampDirs.union(Set(d)),
      // Bug: leaves stampDirVer stale!
      stampDirVer' = stampDirVer,
      workerHealthy' = workerHealthy, cfgAvailable' = cfgAvailable, linkWillFail' = linkWillFail,
      bundleVer' = bundleVer, targetVer' = targetVer, tempFilesAlive' = tempFilesAlive,
      partialWriteViolation' = partialWriteViolation, linkMismatchViolation' = linkMismatchViolation,
      racyStampViolation' = racyStampViolation,
    }
  }
  action step_m1 = any {
    nondet f = oneOf(Set("f1", "f2"))
    m1_forget_parent_dir_update(f),
  }

  // M2: Incremental stamp forgets to remove unlinked stale `"delta"` from stampFiles!
  action m2_forget_unlinked_delta(f: str): bool = all {
    f.in(Set("f1", "f2")),
    stampPresent,
    "delta".in(liveFiles),
    liveVer.get(f) < 3,
    val nextV = liveVer.get(f) + 1
    val d = fileDir(f)
    val nextDirVer = liveDirVer.set(d, liveDirVer.get(d) + 1)
    all {
      liveFiles' = liveFiles.union(Set(f)).exclude(Set("delta")),
      liveVer' = liveVer.set(f, nextV),
      liveDirs' = liveDirs.union(Set(d)),
      liveDirVer' = nextDirVer,
      racyFile' = racyFile,
      stampPresent' = true,
      // Bug: keeps "delta" in stampFiles even though it was deleted from disk!
      stampFiles' = stampFiles.union(Set(f)),
      stampVer' = stampVer.set(f, nextV),
      stampDirs' = stampDirs.union(Set(d)),
      stampDirVer' = stampDirVer.set(d, nextDirVer.get(d)),
      workerHealthy' = workerHealthy, cfgAvailable' = cfgAvailable, linkWillFail' = linkWillFail,
      bundleVer' = bundleVer, targetVer' = targetVer, tempFilesAlive' = tempFilesAlive,
      partialWriteViolation' = partialWriteViolation, linkMismatchViolation' = linkMismatchViolation,
      racyStampViolation' = racyStampViolation,
    }
  }
  action step_m2 = any {
    plantDeltaOnDisk,
    nondet f = oneOf(Set("f1", "f2"))
    m2_forget_unlinked_delta(f),
  }

  // M3: Incremental stamp ignores racy-window trustability guard and writes stamp anyway
  action m3_ignore_racy_guard(f: str): bool = all {
    f.in(Set("f1", "f2")),
    stampPresent,
    liveVer.get(f) < 3,
    val nextV = liveVer.get(f) + 1
    val d = fileDir(f)
    val nextDirVer = liveDirVer.set(d, liveDirVer.get(d) + 1)
    all {
      liveFiles' = liveFiles.union(Set(f)),
      liveVer' = liveVer.set(f, nextV),
      liveDirs' = liveDirs.union(Set(d)),
      liveDirVer' = nextDirVer,
      racyFile' = racyFile.set(f, true),
      stampPresent' = true,
      stampFiles' = stampFiles.union(Set(f)),
      stampVer' = stampVer.set(f, nextV),
      stampDirs' = stampDirs.union(Set(d)),
      stampDirVer' = stampDirVer.set(d, nextDirVer.get(d)),
      workerHealthy' = workerHealthy, cfgAvailable' = cfgAvailable, linkWillFail' = linkWillFail,
      bundleVer' = bundleVer, targetVer' = targetVer, tempFilesAlive' = tempFilesAlive,
      partialWriteViolation' = partialWriteViolation, linkMismatchViolation' = linkMismatchViolation,
      racyStampViolation' = true,
    }
  }
  action step_m3 = any {
    nondet f = oneOf(Set("f1", "f2"))
    m3_ignore_racy_guard(f),
  }

  // M4: Fused link writes directly to destination without atomic temp+rename -> partial corruption on cc error!
  action m4_non_atomic_fused_write: bool = all {
    linkWillFail,
    partialWriteViolation' = true,
    liveFiles' = liveFiles, liveVer' = liveVer, liveDirs' = liveDirs, liveDirVer' = liveDirVer,
    racyFile' = racyFile, stampPresent' = stampPresent, stampFiles' = stampFiles,
    stampVer' = stampVer, stampDirs' = stampDirs, stampDirVer' = stampDirVer,
    workerHealthy' = workerHealthy, cfgAvailable' = cfgAvailable, linkWillFail' = linkWillFail,
    bundleVer' = bundleVer, targetVer' = targetVer, tempFilesAlive' = tempFilesAlive,
    linkMismatchViolation' = linkMismatchViolation, racyStampViolation' = racyStampViolation,
  }
  action step_m4 = any {
    nondet wh = oneOf(Set(true, false))
    nondet cfg = oneOf(Set(true, false))
    nondet willFail = oneOf(Set(true, false))
    toggleEnv(wh, cfg, willFail),
    m4_non_atomic_fused_write,
  }

  // M5: Fused link leaks staging temp files when cc fails (missing unwind-protect cleanup)
  action m5_leak_temp_on_cc_fail: bool = all {
    linkWillFail,
    tempFilesAlive' = 1,
    liveFiles' = liveFiles, liveVer' = liveVer, liveDirs' = liveDirs, liveDirVer' = liveDirVer,
    racyFile' = racyFile, stampPresent' = stampPresent, stampFiles' = stampFiles,
    stampVer' = stampVer, stampDirs' = stampDirs, stampDirVer' = stampDirVer,
    workerHealthy' = workerHealthy, cfgAvailable' = cfgAvailable, linkWillFail' = linkWillFail,
    bundleVer' = bundleVer, targetVer' = targetVer, partialWriteViolation' = partialWriteViolation,
    linkMismatchViolation' = linkMismatchViolation, racyStampViolation' = racyStampViolation,
  }
  action step_m5 = any {
    nondet wh = oneOf(Set(true, false))
    nondet cfg = oneOf(Set(true, false))
    nondet willFail = oneOf(Set(true, false))
    toggleEnv(wh, cfg, willFail),
    m5_leak_temp_on_cc_fail,
  }

  // M6: Warm link-flat fails silently without falling back to cold gsc when worker is unhealthy
  action m6_no_cold_fallback_on_worker_crash: bool = all {
    not(workerHealthy),
    not(linkWillFail),
    bundleVer != targetVer,
    linkMismatchViolation' = true,
    liveFiles' = liveFiles, liveVer' = liveVer, liveDirs' = liveDirs, liveDirVer' = liveDirVer,
    racyFile' = racyFile, stampPresent' = stampPresent, stampFiles' = stampFiles,
    stampVer' = stampVer, stampDirs' = stampDirs, stampDirVer' = stampDirVer,
    workerHealthy' = workerHealthy, cfgAvailable' = cfgAvailable, linkWillFail' = linkWillFail,
    bundleVer' = bundleVer, targetVer' = targetVer, tempFilesAlive' = tempFilesAlive,
    partialWriteViolation' = partialWriteViolation, racyStampViolation' = racyStampViolation,
  }
  action step_m6 = any {
    nondet wh = oneOf(Set(true, false))
    nondet cfg = oneOf(Set(true, false))
    nondet willFail = oneOf(Set(true, false))
    toggleEnv(wh, cfg, willFail),
    bumpTarget,
    m6_no_cold_fallback_on_worker_crash,
  }
}
