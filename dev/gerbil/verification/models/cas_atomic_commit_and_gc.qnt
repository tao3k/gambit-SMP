// Parameterized Quint formal model (Model 35):
// Red-Team vs Blue-Team verification of B3_ContentAddressedStore:
//   - Atomic blob & ActionManifest publish under $GERBIL_PATH/cache/cas via
//     tmp.<pid>.<seq> + rename (never exposing partial writes or dangling manifests).
//   - Concurrent readers acquire active epoch leases before materializing outputs
//     via copy-on-write clonefile / read-only hardlink + rename into target libdir.
//   - Concurrent LRU GC sweeper only reclaims blobs/manifests with zero active leases.
//   - Writer crashes mid-staging leave only orphan tmp files (never visible CAS entries).
//
// Red-Team negative controls (all 5 must be caught by TLC):
//   1. initBug_NonAtomicOverwrite          (writing directly to CAS path exposes torn read)
//   2. initBug_GcIgnoresActiveLease        (GC deletes blob pinned by active epoch lease)
//   3. initBug_MutateHardlinkedCasBlob     (in-place write to materialized file corrupts CAS)
//   4. initBug_PublishManifestBeforeBlob   (ActionManifest visible before output blob commits)
//   5. initBug_SkipDigestVerifyOnCommit    (corrupt/aliased content committed under wrong key)

module cas_atomic_commit_and_gc {
  const N_WORKERS: int
  pure val WORKERS = 1.to(N_WORKERS)

  // Blob state: 0=ABSENT, 1=PARTIAL_VISIBLE (illegal!), 2=COMMITTED_CLEAN, 3=CORRUPTED
  // Worker state: 0=IDLE, 1=WRITING_TMP, 2=BLOB_COMMITTED, 3=READING_LEASED, 4=DONE, 5=CRASHED

  type State = {
    workerState: int -> int,
    workerLease: int -> bool,
    blobState: int,
    blobContentVer: int,
    manifestVisible: bool,
    manifestBlobKey: int,
    materializedReadOnly: bool,
    gcDone: bool,

    // Red-Team fault switches
    bugNonAtomicOverwrite: bool,
    bugGcIgnoresLease: bool,
    bugMutateHardlink: bool,
    bugManifestBeforeBlob: bool,
    bugSkipDigestVerify: bool,

    // Violation flags
    tornReadSeen: bool,
    gcDeletedLiveSeen: bool,
    casCorruptionSeen: bool,
    danglingManifestSeen: bool,
    digestMismatchSeen: bool
  }

  var s: State

  pure def mkState(
    bNonAtomic: bool,
    bGcNoLease: bool,
    bMutHardlink: bool,
    bManBeforeBlob: bool,
    bSkipDigest: bool
  ): State = {
    workerState: WORKERS.mapBy(_ => 0),
    workerLease: WORKERS.mapBy(_ => false),
    blobState: 0,
    blobContentVer: 0,
    manifestVisible: false,
    manifestBlobKey: 0,
    materializedReadOnly: false,
    gcDone: false,
    bugNonAtomicOverwrite: bNonAtomic,
    bugGcIgnoresLease: bGcNoLease,
    bugMutateHardlink: bMutHardlink,
    bugManifestBeforeBlob: bManBeforeBlob,
    bugSkipDigestVerify: bSkipDigest,
    tornReadSeen: false,
    gcDeletedLiveSeen: false,
    casCorruptionSeen: false,
    danglingManifestSeen: false,
    digestMismatchSeen: false
  }

  action init = { s' = mkState(false, false, false, false, false) }
  action initFixed = init

  action initBug_NonAtomicOverwrite = { s' = mkState(true, false, false, false, false) }
  action initBug_GcIgnoresActiveLease = { s' = mkState(false, true, false, false, false) }
  action initBug_MutateHardlinkedCasBlob = { s' = mkState(false, false, true, false, false) }
  action initBug_PublishManifestBeforeBlob = { s' = mkState(false, false, false, true, false) }
  action initBug_SkipDigestVerifyOnCommit = { s' = mkState(false, false, false, false, true) }

  // Writer begins staging blob to private tmp.<pid>.<seq>
  action startWrite(w: int): bool = all {
    s.workerState.get(w) == 0,
    if (s.bugNonAtomicOverwrite) {
      // Bug: opens final CAS path directly and writes partial bytes
      s' = {
        ...s,
        workerState: s.workerState.set(w, 1),
        blobState: if (s.blobState == 0) 1 else s.blobState
      }
    } else if (s.bugManifestBeforeBlob) {
      // Bug: publishes ActionManifest before output blob is atomically committed
      s' = {
        ...s,
        workerState: s.workerState.set(w, 1),
        manifestVisible: true,
        manifestBlobKey: 42
      }
    } else {
      // Clean: write only to private tmp file (CAS visibility unchanged)
      s' = {
        ...s,
        workerState: s.workerState.set(w, 1)
      }
    }
  }

  // Writer crashes mid-staging (leaves private tmp only unless non-atomic)
  action crashMidWrite(w: int): bool = all {
    s.workerState.get(w) == 1,
    s' = {
      ...s,
      workerState: s.workerState.set(w, 5)
    }
  }

  // Writer finishes staging and atomically renames blob into CAS (with digest verification)
  action commitBlob(w: int): bool = all {
    s.workerState.get(w) == 1,
    val committedVer = if (s.bugSkipDigestVerify) 99 else 42
    val badDigest = (committedVer != 42)
    s' = {
      ...s,
      workerState: s.workerState.set(w, 2),
      blobState: 2,
      blobContentVer: committedVer,
      digestMismatchSeen: s.digestMismatchSeen or badDigest
    }
  }

  // Writer atomically publishes ActionManifest AFTER blob is committed
  action publishManifest(w: int): bool = all {
    s.workerState.get(w) == 2,
    s.blobState == 2,
    s' = {
      ...s,
      workerState: s.workerState.set(w, 4),
      manifestVisible: true,
      manifestBlobKey: 42
    }
  }

  // Reader acquires active epoch lease and checks CAS manifest/blob
  action readerStart(w: int): bool = all {
    s.workerState.get(w) == 0,
    (s.manifestVisible or s.blobState == 1),
    val torn = (s.blobState == 1)
    val dangling = s.manifestVisible and (s.blobState == 0)
    val badVer = (s.blobState == 2) and (s.blobContentVer != s.manifestBlobKey) and s.manifestVisible
    s' = {
      ...s,
      workerState: s.workerState.set(w, 3),
      workerLease: s.workerLease.set(w, true),
      tornReadSeen: s.tornReadSeen or torn,
      danglingManifestSeen: s.danglingManifestSeen or dangling,
      digestMismatchSeen: s.digestMismatchSeen or badVer
    }
  }

  // Reader materializes blob into target libdir (APFS clonefile / read-only hardlink) and releases lease
  action readerMaterialize(w: int): bool = all {
    s.workerState.get(w) == 3,
    val missingWhileLeased = (s.blobState == 0)
    val corruptWhileLeased = (s.blobState == 3)
    s' = {
      ...s,
      workerState: s.workerState.set(w, 4),
      workerLease: s.workerLease.set(w, false),
      materializedReadOnly: true,
      gcDeletedLiveSeen: s.gcDeletedLiveSeen or missingWhileLeased,
      casCorruptionSeen: s.casCorruptionSeen or corruptWhileLeased
    }
  }

  // Downstream tool modifies materialized output in target libdir
  action downstreamEditTarget: bool = all {
    s.materializedReadOnly,
    s.blobState == 2,
    if (s.bugMutateHardlink) {
      // Bug: overwrites hardlinked file in place without unlink/tmp+rename -> corrupts CAS blob!
      s' = {
        ...s,
        blobState: 3,
        casCorruptionSeen: true
      }
    } else {
      // Clean: materialized files are read-only / COW clonefile and replaced via unlink+rename
      s' = s
    }
  }

  // Concurrent LRU GC sweeper attempts to reclaim unleased CAS entry
  action gcSweep: bool = {
    val anyLease = WORKERS.exists(w => s.workerLease.get(w))
    all {
      not(s.gcDone),
      s.blobState == 2,
      (not(anyLease) or s.bugGcIgnoresLease),
      s' = {
        ...s,
        blobState: 0,
        manifestVisible: false,
        gcDone: true,
        gcDeletedLiveSeen: s.gcDeletedLiveSeen or anyLease
      }
    }
  }

  action stutter: bool = all {
    s' = s
  }

  action step = any {
    nondet w = WORKERS.oneOf()
    any {
      startWrite(w),
      crashMidWrite(w),
      commitBlob(w),
      publishManifest(w),
      readerStart(w),
      readerMaterialize(w),
    },
    downstreamEditTarget,
    gcSweep,
    stutter
  }

  // === Formal Safety Invariants ===
  val inv_NoTornRead: bool = not(s.tornReadSeen)
  val inv_LeaseProtectedGC: bool = not(s.gcDeletedLiveSeen)
  val inv_CasImmutableNoCorruption: bool = not(s.casCorruptionSeen)
  val inv_NoDanglingManifest: bool = not(s.danglingManifestSeen)
  val inv_ContentDigestBinding: bool = not(s.digestMismatchSeen)

  val safe: bool = all {
    inv_NoTornRead,
    inv_LeaseProtectedGC,
    inv_CasImmutableNoCorruption,
    inv_NoDanglingManifest,
    inv_ContentDigestBinding
  }
}
