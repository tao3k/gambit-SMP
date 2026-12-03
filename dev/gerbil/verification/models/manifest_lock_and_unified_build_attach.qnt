// -*- mode: quint -*-
// Model 45: Deterministic `manifest.lock`, Watch-Safe `manifest.ss` & Unified `gerbil build` Auto-Attach
//
// Proves the safety invariants of M11 across:
//   1. Reproducible `manifest.lock` & `--frozen` CI Mode (`src/tools/gxpkg.ss`):
//      - inv_FrozenFailsOnMissingOrDriftedLock:  --frozen rejects missing lock, undeclared dep, or SHA drift
//      - inv_LockedCheckoutMatchesExactCommit:   Locked install checks out exact locked commit SHA (never floats)
//      - inv_LockedLocalCommitSkipsNetworkFetch: Locked commit already present locally skips remote git fetch/pull
//      - inv_LockfileAtomicNoTornRead:           manifest.lock written via tmp + atomic rename (0 torn reads)
//   2. Watch-Loop-Free `manifest.ss` Generation:
//      - inv_ManifestWriteIfChangedNoWatchStorm: Identical manifest.ss content triggers 0 FS writes (no kqueue storm)
//   3. Unified `gerbil build` Auto-Attach & Hybrid In-Process B5/B8 Fast-Path:
//      - inv_BuildAutoAttachProbesLiveness:      Probes daemon (ping) before RPC attach; clean fallback if stale
//      - inv_BuildOverrideBypassesDaemon:        Explicit flags (--no-cas/--remote-cas/--release/--debug) bypass daemon

module manifest_lock_and_unified_build_attach {

  type BugMode =
    | NoBug
    | BugFrozenIgnoresDrift
    | BugLockedFloatsToHead
    | BugLockedStillHitsNetwork
    | BugManifestUnconditionalRewrite
    | BugBuildAttachDeadDaemon
    | BugBuildAttachIgnoresOverride
    | BugLockfileNonAtomicWrite

  // Commits: 1 = locked commit, 2 = newer remote HEAD commit
  type State = {
    bug: BugMode,
    lockPresent: bool,
    lockCommit: int,           // 0 if none, 1 if locked at SHA 1
    lockDepComplete: bool,     // false if gerbil.pkg added an unlocked dep
    lockTorn: bool,
    remoteHead: int,           // advances 1 -> 2
    localCommit: int,          // 0 if not cloned, 1 or 2
    frozenViolated: bool,
    lockedFloatObserved: bool,
    redundantNetFetch: bool,
    // manifest.ss watch-storm safety
    manifestContentVer: int,   // 1
    manifestDiskVer: int,      // 1
    spuriousManifestWrite: bool,
    // gerbil build auto-attach
    daemonAlive: bool,
    daemonEndpointExists: bool,
    attachedDeadDaemon: bool,
    bypassViolated: bool
  }

  var s: State

  pure def initState(b: BugMode): State = {
    bug: b,
    lockPresent: true,
    lockCommit: 1,
    lockDepComplete: true,
    lockTorn: false,
    remoteHead: 1,
    localCommit: 1,
    frozenViolated: false,
    lockedFloatObserved: false,
    redundantNetFetch: false,
    manifestContentVer: 1,
    manifestDiskVer: 1,
    spuriousManifestWrite: false,
    daemonAlive: true,
    daemonEndpointExists: true,
    attachedDeadDaemon: false,
    bypassViolated: false
  }

  action init = { s' = initState(NoBug) }
  action initFixed = init

  // --- 1. Remote Advance & Lockfile Drift ---

  action remoteAdvanceHead: bool = all {
    s.remoteHead == 1,
    s' = { ...s, remoteHead: 2 }
  }

  action addUnlockedDepInGerbilPkg: bool = all {
    s.lockDepComplete,
    s' = { ...s, lockDepComplete: false }
  }

  action deleteLockfile: bool = all {
    s.lockPresent,
    s' = { ...s, lockPresent: false, lockCommit: 0 }
  }

  // --- 2. Locked & Frozen `gerbil deps -i` ---

  action runFrozenInstall: bool = {
    val drifted = not(s.lockPresent) or not(s.lockDepComplete) or (s.localCommit != 0 and s.localCommit != s.lockCommit)
    all {
      if (drifted) {
        if (s.bug == BugFrozenIgnoresDrift) {
          s' = { ...s, frozenViolated: true }
        } else {
          // Sound --frozen: fails fast cleanly with zero mutation!
          s' = s
        }
      } else {
        s' = s
      }
    }
  }

  action runLockedInstall: bool = all {
    s.lockPresent,
    s.lockDepComplete,
    if (s.localCommit == s.lockCommit) {
      // Exact locked commit ALREADY present locally -> MUST skip network fetch!
      if (s.bug == BugLockedStillHitsNetwork) {
        s' = { ...s, redundantNetFetch: true }
      } else if (s.bug == BugLockedFloatsToHead and s.remoteHead != s.lockCommit) {
        s' = { ...s, localCommit: s.remoteHead, lockedFloatObserved: true }
      } else {
        s' = s
      }
    } else {
      // Cold clone/checkout under lockfile -> MUST check out exact lockCommit!
      if (s.bug == BugLockedFloatsToHead and s.remoteHead != s.lockCommit) {
        s' = { ...s, localCommit: s.remoteHead, lockedFloatObserved: true }
      } else {
        s' = { ...s, localCommit: s.lockCommit }
      }
    }
  }

  action writeLockfile: bool = all {
    if (s.bug == BugLockfileNonAtomicWrite) {
      // Non-atomic truncate+write exposes torn lockfile to concurrent readers!
      s' = { ...s, lockPresent: true, lockCommit: s.remoteHead, lockDepComplete: true, lockTorn: true }
    } else {
      // Atomic tmp.<pid> + rename(2): zero torn read window!
      s' = { ...s, lockPresent: true, lockCommit: s.remoteHead, lockDepComplete: true, lockTorn: false }
    }
  }

  // --- 3. Watch-Safe `manifest.ss` Regeneration ---

  action regenerateManifest: bool = all {
    if (s.manifestContentVer == s.manifestDiskVer) {
      if (s.bug == BugManifestUnconditionalRewrite) {
        // Buggy truncate+write fires spurious kqueue NOTE_WRITE -> infinite watch loop!
        s' = { ...s, spuriousManifestWrite: true }
      } else {
        // Sound write-file-if-changed!: skips write completely when bytes match!
        s' = s
      }
    } else {
      s' = { ...s, manifestDiskVer: s.manifestContentVer }
    }
  }

  // --- 4. Unified `gerbil build` Auto-Attach ---

  action daemonCrashStaleEndpoint: bool = all {
    s.daemonAlive,
    s' = { ...s, daemonAlive: false, daemonEndpointExists: true }
  }

  action runUnifiedGerbilBuild(hasOverride: bool): bool = all {
    s.daemonEndpointExists,
    if (hasOverride) {
      if (s.bug == BugBuildAttachIgnoresOverride) {
        s' = { ...s, bypassViolated: true }
      } else {
        s' = s
      }
    } else if (not(s.daemonAlive)) {
      if (s.bug == BugBuildAttachDeadDaemon) {
        s' = { ...s, attachedDeadDaemon: true }
      } else {
        // Probes (ping) -> detects stale endpoint -> falls back cleanly to in-process B5/CAS!
        s' = s
      }
    } else {
      s' = s
    }
  }

  action step = any {
    remoteAdvanceHead,
    addUnlockedDepInGerbilPkg,
    deleteLockfile,
    runFrozenInstall,
    runLockedInstall,
    writeLockfile,
    regenerateManifest,
    daemonCrashStaleEndpoint,
    nondet ov = Set(true, false).oneOf()
    runUnifiedGerbilBuild(ov)
  }

  // --- 7 Core Safety Invariants ---

  val inv_FrozenFailsOnMissingOrDriftedLock: bool = not(s.frozenViolated)
  val inv_LockedCheckoutMatchesExactCommit: bool = not(s.lockedFloatObserved)
  val inv_LockedLocalCommitSkipsNetworkFetch: bool = not(s.redundantNetFetch)
  val inv_LockfileAtomicNoTornRead: bool = not(s.lockTorn)
  val inv_ManifestWriteIfChangedNoWatchStorm: bool = not(s.spuriousManifestWrite)
  val inv_BuildAutoAttachProbesLiveness: bool = not(s.attachedDeadDaemon)
  val inv_BuildOverrideBypassesDaemon: bool = not(s.bypassViolated)

  val safe: bool = and {
    inv_FrozenFailsOnMissingOrDriftedLock,
    inv_LockedCheckoutMatchesExactCommit,
    inv_LockedLocalCommitSkipsNetworkFetch,
    inv_LockfileAtomicNoTornRead,
    inv_ManifestWriteIfChangedNoWatchStorm,
    inv_BuildAutoAttachProbesLiveness,
    inv_BuildOverrideBypassesDaemon
  }

  // --- 7 Red-Team Negative Controls ---
  action initBugFrozenIgnoresDrift           = { s' = initState(BugFrozenIgnoresDrift) }
  action initBugLockedFloatsToHead           = { s' = initState(BugLockedFloatsToHead) }
  action initBugLockedStillHitsNetwork       = { s' = initState(BugLockedStillHitsNetwork) }
  action initBugManifestUnconditionalRewrite = { s' = initState(BugManifestUnconditionalRewrite) }
  action initBugBuildAttachDeadDaemon        = { s' = initState(BugBuildAttachDeadDaemon) }
  action initBugBuildAttachIgnoresOverride   = { s' = initState(BugBuildAttachIgnoresOverride) }
  action initBugLockfileNonAtomicWrite       = { s' = initState(BugLockfileNonAtomicWrite) }
}
