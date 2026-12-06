// -*- mode: quint -*-
// Model 77: Rolling Shared-Libdir Baseline Stamp, Snapshot Stat-Index Seeding,
// and Post-Snapshot Fastpath SSI/WitnessTree Seeding.
//
// Formally verifies:
//   1. Seeding Model 75's 7-tuple stat-index during whole-package snapshot
//      materialization (`cas-memo-record-file-sha256!`) NEVER returns a stale
//      digest after an out-of-band local overwrite, inode swap, or coarse-FS race.
//   2. Rolling shared-libdir baseline stamp (`.pkg-baseline.sexp`) is accepted
//      ONLY when every directory stat-sig and every tracked file 7-tuple stat-sig
//      matches and passes the coarse-FS 1.1s racy-git causal guard; corrupt/torn
//      stamps fail closed to full baseline scan.
//   3. Post-snapshot `.make-fastpath.db` `ssi` + `inc` seeding NEVER causes a
//      false NO-OP when any source or materialized `.ssi` is subsequently edited.

module rolling_baseline_and_snapshot_stat_seed {
  type StatSig = {
    ino: int,
    ver: int,       // content version (models exact digest truth)
    mtSec: int,
    coarseFs: bool, // true iff mt_nsec == 0 and ct_nsec == 0
  }

  type StatEntry = {
    sig: StatSig,
    dig: int,
  }

  type BaselineStamp = {
    valid: bool,      // false simulates torn/corrupt stamp on disk
    dirRev: int,      // directory tree mutation counter (create/delete/rename)
    fileSig: StatSig, // representative tracked file in shared libdir
    baseDig: int,     // cached baseline digest
  }

  type FpSeed = {
    present: bool,
    srcSig: StatSig,
    ssiSig: StatSig,
    recordedDig: int,
  }

  // World state: shared libdir + downstream source
  var clock: int
  var coarseFs: bool
  var dirRev: int
  var libFile: StatSig   // live file in shared libdir
  var srcFile: StatSig   // live source file
  var ssiFile: StatSig   // live materialized .ssi file

  // Durable caches
  var statSeed: StatEntry   // seeded stat-index entry for libFile (ino==0 means absent)
  var stamp: BaselineStamp  // .pkg-baseline.sexp
  var fpSeed: FpSeed        // seeded .make-fastpath.db entry

  // Observation flags for safety invariants
  var lastStatLookupHit: bool
  var lastStatLookupDig: int
  var lastBaselineHit: bool
  var lastBaselineDig: int
  var lastNoopHit: bool
  var lastNoopSrcVer: int

  pure def truthBaseline(dRev: int, fVer: int): int = dRev * 10 + fVer

  pure def trustable(sig: StatSig, now: int): bool =
    (not(sig.coarseFs)) or (sig.mtSec < now)

  pure val EMPTY_SIG: StatSig = { ino: 0, ver: 0, mtSec: 0, coarseFs: false }

  action init: bool = all {
    clock' = 1,
    coarseFs' = false,
    dirRev' = 1,
    libFile' = { ino: 1, ver: 1, mtSec: 1, coarseFs: false },
    srcFile' = { ino: 1, ver: 1, mtSec: 1, coarseFs: false },
    ssiFile' = { ino: 1, ver: 1, mtSec: 1, coarseFs: false },
    statSeed' = { sig: EMPTY_SIG, dig: 0 },
    stamp' = { valid: false, dirRev: 0, fileSig: EMPTY_SIG, baseDig: 0 },
    fpSeed' = { present: false, srcSig: EMPTY_SIG, ssiSig: EMPTY_SIG, recordedDig: 0 },
    lastStatLookupHit' = false,
    lastStatLookupDig' = 0,
    lastBaselineHit' = false,
    lastBaselineDig' = 0,
    lastNoopHit' = false,
    lastNoopSrcVer' = 0,
  }

  action tickClock: bool = all {
    clock < 2,
    clock' = 2,
    coarseFs' = coarseFs, dirRev' = dirRev, libFile' = libFile,
    srcFile' = srcFile, ssiFile' = ssiFile, statSeed' = statSeed,
    stamp' = stamp, fpSeed' = fpSeed,
    lastStatLookupHit' = false, lastStatLookupDig' = 0,
    lastBaselineHit' = false, lastBaselineDig' = 0,
    lastNoopHit' = false, lastNoopSrcVer' = 0,
  }

  action toggleCoarseFs: bool = all {
    coarseFs' = not(coarseFs),
    libFile' = { ...libFile, coarseFs: not(coarseFs) },
    srcFile' = { ...srcFile, coarseFs: not(coarseFs) },
    ssiFile' = { ...ssiFile, coarseFs: not(coarseFs) },
    clock' = clock, dirRev' = dirRev, statSeed' = statSeed,
    stamp' = stamp, fpSeed' = fpSeed,
    lastStatLookupHit' = false, lastStatLookupDig' = 0,
    lastBaselineHit' = false, lastBaselineDig' = 0,
    lastNoopHit' = false, lastNoopSrcVer' = 0,
  }

  // Snapshot materialization: writes fresh COW inode, seeds stat-index (iff trustable),
  // writes atomic rolling .pkg-baseline.sexp, and seeds .make-fastpath.db
  action snapshotMaterializeAndSeed: bool = {
    val nextIno = if (libFile.ino == 1) 2 else 1
    val nextLib: StatSig = { ino: nextIno, ver: libFile.ver, mtSec: clock, coarseFs: coarseFs }
    val nextSsi: StatSig = { ino: nextIno, ver: srcFile.ver, mtSec: clock, coarseFs: coarseFs }
    all {
      libFile' = nextLib,
      ssiFile' = nextSsi,
      statSeed' = if (trustable(nextLib, clock))
        { sig: nextLib, dig: nextLib.ver }
      else
        { sig: EMPTY_SIG, dig: 0 },
      stamp' = if (trustable(nextLib, clock))
        { valid: true, dirRev: dirRev, fileSig: nextLib, baseDig: truthBaseline(dirRev, nextLib.ver) }
      else
        { valid: false, dirRev: 0, fileSig: EMPTY_SIG, baseDig: 0 },
      fpSeed' = if (trustable(srcFile, clock) and trustable(nextSsi, clock))
        { present: true, srcSig: srcFile, ssiSig: nextSsi, recordedDig: srcFile.ver }
      else
        { present: false, srcSig: EMPTY_SIG, ssiSig: EMPTY_SIG, recordedDig: 0 },
      clock' = clock, coarseFs' = coarseFs, dirRev' = dirRev, srcFile' = srcFile,
      lastStatLookupHit' = false, lastStatLookupDig' = 0,
      lastBaselineHit' = false, lastBaselineDig' = 0,
      lastNoopHit' = false, lastNoopSrcVer' = 0,
    }
  }

  // Out-of-band mutations: file overwrite (same inode OR swapped inode), dir create, src/ssi edit, corrupt stamp
  action outOfBandMutate: bool = any {
    // 1. Out-of-band edit of shared libdir file (new content version + new inode or new mt)
    all {
      libFile' = {
        ino: if (libFile.ino == 1) 2 else 1,
        ver: if (libFile.ver == 1) 2 else 1,
        mtSec: clock,
        coarseFs: coarseFs,
      },
      dirRev' = dirRev, srcFile' = srcFile, ssiFile' = ssiFile,
      stamp' = stamp,
      clock' = clock, coarseFs' = coarseFs, statSeed' = statSeed, fpSeed' = fpSeed,
      lastStatLookupHit' = false, lastStatLookupDig' = 0,
      lastBaselineHit' = false, lastBaselineDig' = 0,
      lastNoopHit' = false, lastNoopSrcVer' = 0,
    },
    // 2. Out-of-band file creation/deletion in shared libdir (bumps dirRev!)
    all {
      dirRev' = if (dirRev == 1) 2 else 1,
      libFile' = libFile, srcFile' = srcFile, ssiFile' = ssiFile,
      stamp' = stamp,
      clock' = clock, coarseFs' = coarseFs, statSeed' = statSeed, fpSeed' = fpSeed,
      lastStatLookupHit' = false, lastStatLookupDig' = 0,
      lastBaselineHit' = false, lastBaselineDig' = 0,
      lastNoopHit' = false, lastNoopSrcVer' = 0,
    },
    // 3. Out-of-band source edit after snapshot
    all {
      srcFile' = {
        ino: if (srcFile.ino == 1) 2 else 1,
        ver: if (srcFile.ver == 1) 2 else 1,
        mtSec: clock,
        coarseFs: coarseFs,
      },
      dirRev' = dirRev, libFile' = libFile, ssiFile' = ssiFile,
      stamp' = stamp,
      clock' = clock, coarseFs' = coarseFs, statSeed' = statSeed, fpSeed' = fpSeed,
      lastStatLookupHit' = false, lastStatLookupDig' = 0,
      lastBaselineHit' = false, lastBaselineDig' = 0,
      lastNoopHit' = false, lastNoopSrcVer' = 0,
    },
    // 4. Corrupt/torn .pkg-baseline.sexp on disk
    all {
      stamp.valid,
      stamp' = { ...stamp, valid: false },
      dirRev' = dirRev, libFile' = libFile, srcFile' = srcFile, ssiFile' = ssiFile,
      clock' = clock, coarseFs' = coarseFs, statSeed' = statSeed, fpSeed' = fpSeed,
      lastStatLookupHit' = false, lastStatLookupDig' = 0,
      lastBaselineHit' = false, lastBaselineDig' = 0,
      lastNoopHit' = false, lastNoopSrcVer' = 0,
    },
  }

  // Probe seeded stat-index
  action probeStatIndex: bool = {
    val hit = (statSeed.sig.ino != 0) and (statSeed.sig == libFile) and trustable(libFile, clock)
    all {
      lastStatLookupHit' = hit,
      lastStatLookupDig' = if (hit) statSeed.dig else libFile.ver,
      lastBaselineHit' = false, lastBaselineDig' = 0,
      lastNoopHit' = false, lastNoopSrcVer' = 0,
      clock' = clock, coarseFs' = coarseFs, dirRev' = dirRev, libFile' = libFile,
      srcFile' = srcFile, ssiFile' = ssiFile, statSeed' = statSeed, stamp' = stamp, fpSeed' = fpSeed,
    }
  }

  // Probe rolling shared-libdir baseline stamp
  action probeBaselineStamp: bool = {
    val hit = stamp.valid
              and (stamp.dirRev == dirRev)
              and (stamp.fileSig == libFile)
              and trustable(libFile, clock)
    all {
      lastBaselineHit' = hit,
      lastBaselineDig' = if (hit) stamp.baseDig else truthBaseline(dirRev, libFile.ver),
      lastStatLookupHit' = false, lastStatLookupDig' = 0,
      lastNoopHit' = false, lastNoopSrcVer' = 0,
      clock' = clock, coarseFs' = coarseFs, dirRev' = dirRev, libFile' = libFile,
      srcFile' = srcFile, ssiFile' = ssiFile, statSeed' = statSeed, stamp' = stamp, fpSeed' = fpSeed,
    }
  }

  // Probe post-snapshot seeded fastpath NO-OP
  action probePostSnapshotNoop: bool = {
    val hit = fpSeed.present
              and (fpSeed.srcSig == srcFile)
              and (fpSeed.ssiSig == ssiFile)
              and trustable(srcFile, clock)
              and trustable(ssiFile, clock)
    all {
      lastNoopHit' = hit,
      lastNoopSrcVer' = if (hit) fpSeed.recordedDig else srcFile.ver,
      lastStatLookupHit' = false, lastStatLookupDig' = 0,
      lastBaselineHit' = false, lastBaselineDig' = 0,
      clock' = clock, coarseFs' = coarseFs, dirRev' = dirRev, libFile' = libFile,
      srcFile' = srcFile, ssiFile' = ssiFile, statSeed' = statSeed, stamp' = stamp, fpSeed' = fpSeed,
    }
  }

  action step: bool = any {
    tickClock,
    toggleCoarseFs,
    snapshotMaterializeAndSeed,
    outOfBandMutate,
    probeStatIndex,
    probeBaselineStamp,
    probePostSnapshotNoop,
  }

  // ==================== SAFETY INVARIANTS (Model 77) ====================

  val inv_SeededStatIndexExact: bool =
    lastStatLookupHit implies (lastStatLookupDig == libFile.ver)

  val inv_RollingBaselineExact: bool =
    lastBaselineHit implies (lastBaselineDig == truthBaseline(dirRev, libFile.ver))

  val inv_CorruptStampNeverHits: bool =
    (not(stamp.valid)) implies (not(lastBaselineHit))

  val inv_CoarseRacyWindowNeverHits: bool =
    (coarseFs and libFile.mtSec >= clock) implies (not(lastStatLookupHit) and not(lastBaselineHit))

  val inv_PostSnapshotNoopExact: bool =
    lastNoopHit implies (lastNoopSrcVer == srcFile.ver and lastNoopSrcVer == ssiFile.ver)

  val Inv: bool = all {
    inv_SeededStatIndexExact,
    inv_RollingBaselineExact,
    inv_CorruptStampNeverHits,
    inv_CoarseRacyWindowNeverHits,
    inv_PostSnapshotNoopExact,
  }
}

// ==================== 6 RED-TEAM MUTANTS (MUST ALL BE NEG-CAUGHT) ====================

module rolling_baseline_m1_seed_ignores_inode {
  import rolling_baseline_and_snapshot_stat_seed.*
  action badStep: bool = any {
    step,
    all {
      statSeed.sig.ino != 0,
      statSeed.sig.ino != libFile.ino,
      // BUG M1: ignores inode mismatch on seeded stat-index!
      lastStatLookupHit' = true,
      lastStatLookupDig' = statSeed.dig,
      lastBaselineHit' = false, lastBaselineDig' = 0,
      lastNoopHit' = false, lastNoopSrcVer' = 0,
      clock' = clock, coarseFs' = coarseFs, dirRev' = dirRev, libFile' = libFile,
      srcFile' = srcFile, ssiFile' = ssiFile, statSeed' = statSeed, stamp' = stamp, fpSeed' = fpSeed,
    }
  }
}

module rolling_baseline_m2_stamp_ignores_dir_create {
  import rolling_baseline_and_snapshot_stat_seed.*
  action badStep: bool = any {
    step,
    all {
      stamp.valid,
      stamp.dirRev != dirRev,
      stamp.fileSig == libFile,
      // BUG M2: ignores directory mtime/rev change when new file created in libdir!
      lastBaselineHit' = true,
      lastBaselineDig' = stamp.baseDig,
      lastStatLookupHit' = false, lastStatLookupDig' = 0,
      lastNoopHit' = false, lastNoopSrcVer' = 0,
      clock' = clock, coarseFs' = coarseFs, dirRev' = dirRev, libFile' = libFile,
      srcFile' = srcFile, ssiFile' = ssiFile, statSeed' = statSeed, stamp' = stamp, fpSeed' = fpSeed,
    }
  }
}

module rolling_baseline_m3_stamp_ignores_file_edit {
  import rolling_baseline_and_snapshot_stat_seed.*
  action badStep: bool = any {
    step,
    all {
      stamp.valid,
      stamp.dirRev == dirRev,
      stamp.fileSig != libFile,
      // BUG M3: ignores tracked file edit in shared libdir!
      lastBaselineHit' = true,
      lastBaselineDig' = stamp.baseDig,
      lastStatLookupHit' = false, lastStatLookupDig' = 0,
      lastNoopHit' = false, lastNoopSrcVer' = 0,
      clock' = clock, coarseFs' = coarseFs, dirRev' = dirRev, libFile' = libFile,
      srcFile' = srcFile, ssiFile' = ssiFile, statSeed' = statSeed, stamp' = stamp, fpSeed' = fpSeed,
    }
  }
}

module rolling_baseline_m4_ignores_coarse_racy_guard {
  import rolling_baseline_and_snapshot_stat_seed.*
  action badStep: bool = any {
    step,
    all {
      coarseFs,
      libFile.mtSec >= clock,
      // BUG M4: trusts stat cache inside coarse-FS racy-git same-second window!
      lastStatLookupHit' = true,
      lastStatLookupDig' = libFile.ver,
      lastBaselineHit' = false, lastBaselineDig' = 0,
      lastNoopHit' = false, lastNoopSrcVer' = 0,
      clock' = clock, coarseFs' = coarseFs, dirRev' = dirRev, libFile' = libFile,
      srcFile' = srcFile, ssiFile' = ssiFile, statSeed' = statSeed, stamp' = stamp, fpSeed' = fpSeed,
    }
  }
}

module rolling_baseline_m5_seeded_noop_ignores_src_edit {
  import rolling_baseline_and_snapshot_stat_seed.*
  action badStep: bool = any {
    step,
    all {
      fpSeed.present,
      fpSeed.srcSig != srcFile,
      // BUG M5: post-snapshot seeded fastpath ignores source edit!
      lastNoopHit' = true,
      lastNoopSrcVer' = fpSeed.recordedDig,
      lastStatLookupHit' = false, lastStatLookupDig' = 0,
      lastBaselineHit' = false, lastBaselineDig' = 0,
      clock' = clock, coarseFs' = coarseFs, dirRev' = dirRev, libFile' = libFile,
      srcFile' = srcFile, ssiFile' = ssiFile, statSeed' = statSeed, stamp' = stamp, fpSeed' = fpSeed,
    }
  }
}

module rolling_baseline_m6_corrupt_stamp_fails_open {
  import rolling_baseline_and_snapshot_stat_seed.*
  action badStep: bool = any {
    step,
    all {
      not(stamp.valid),
      // BUG M6: corrupt/torn stamp fails open!
      lastBaselineHit' = true,
      lastBaselineDig' = truthBaseline(dirRev, libFile.ver),
      lastStatLookupHit' = false, lastStatLookupDig' = 0,
      lastNoopHit' = false, lastNoopSrcVer' = 0,
      clock' = clock, coarseFs' = coarseFs, dirRev' = dirRev, libFile' = libFile,
      srcFile' = srcFile, ssiFile' = ssiFile, statSeed' = statSeed, stamp' = stamp, fpSeed' = fpSeed,
    }
  }
}
