// -*- mode: quint -*-
// Model 43: Zero-Trust HTTP/REST Remote CAS Transport & Cross-Package Monorepo Test Guard
//
// Proves the safety invariants of M9 across:
//   1. Zero-Trust HTTP/1.1 Remote CAS Client & Server (`:std/make/cas` + `:std/make/cas-http`):
//      - inv_HttpServerNoDanglingManifest:       Server rejects PUT manifest (412) unless all blobs exist
//      - inv_HttpPushBlobsBeforeManifest:        Client HEAD/PUTs every blob before PUT manifest
//      - inv_HttpPullVerifiesSha256NoPoison:     Client re-hashes SHA-256 on GET blob; tampered blob rejected
//      - inv_LocalNoDanglingManifestAfterHttpPull: Local manifest published ONLY after all blobs verified
//   2. Cross-Package Monorepo Hermetic Test Guard & B7 Daemon Fast-Path (`workspace.ss`, `test-engine.ss`, `daemon.ss`):
//      - inv_CrossPkgTestKeyIncludesTransitiveRuntime: Upstream runtime-only edit invalidates downstream
//                                                      test CAS even when library compilation cuts off!
//      - inv_FailedCrossPkgTestNeverCached:            Failed cross-package test verdict NEVER cached
//      - inv_DaemonMonorepoFastPathEpochBound:         Daemon O(1) test fast-path NEVER serves stale epoch

module http_cas_transport_and_monorepo_test_guard {

  type BugMode =
    | NoBug
    | BugSkipServerDanglingCheck
    | BugPushManifestBeforeBlobs
    | BugPullSkipsSha256Verify
    | BugPullCommitsManifestBeforeBlobs
    | BugTestKeyOmitsUpstreamRuntime
    | BugCacheFailedCrossPkgTest
    | BugDaemonFastPathIgnoresEpoch

  // Two blobs per manifest (b1, b2) for concise exhaustive TLC state space
  pure val BLOBS: Set[int] = Set(1, 2)
  pure val MANIFEST_ID: int = 10

  type State = {
    bug: BugMode,
    // HTTP CAS protocol state
    localBlobs: Set[int],
    localManifests: Set[int],
    localPoisoned: bool,
    httpBlobs: Set[int],
    httpManifests: Set[int],
    httpTampered: Set[int],
    pushInFlight: bool,
    clientPushedManifestPrematurely: bool,
    pullInFlight: bool,
    // Monorepo cross-package test guard state
    epoch: int,               // 0 -> 1 on upstream pkgBase runtime-only edit
    baseIfaceVer: int,        // stays 0 (runtime-only edit -> pkgMid lib cuts off!)
    baseRtVer: int,           // 0 (passing runtime) -> 1 (broken runtime)
    midLibCutOff: bool,
    testCasPassKeys: Set[int], // cached pass keys (sound key = baseRtVer; buggy key = baseIfaceVer)
    lastTestRunEpoch: int,    // -1 if never run
    lastTestPassed: bool,
    stalePassHitObserved: bool,
    failedCachedObserved: bool,
    // Daemon O(1) monorepo test fast-path cache
    daemonFastEpoch: int,     // -1 if empty
    daemonFastHitStale: bool
  }

  var s: State

  pure def initState(b: BugMode): State = {
    bug: b,
    localBlobs: Set(1, 2),
    localManifests: Set(10),
    localPoisoned: false,
    httpBlobs: Set(),
    httpManifests: Set(),
    httpTampered: Set(),
    pushInFlight: false,
    clientPushedManifestPrematurely: false,
    pullInFlight: false,
    epoch: 0,
    baseIfaceVer: 0,
    baseRtVer: 0,
    midLibCutOff: false,
    testCasPassKeys: Set(),
    lastTestRunEpoch: -1,
    lastTestPassed: false,
    stalePassHitObserved: false,
    failedCachedObserved: false,
    daemonFastEpoch: -1,
    daemonFastHitStale: false
  }

  action init = {
    s' = initState(NoBug)
  }

  action initFixed = init

  // --- HTTP CAS Push Actions (Machine A -> HTTP Server) ---

  action httpPushBlob(b: int): bool = all {
    b.in(s.localBlobs),
    not(b.in(s.httpBlobs)),
    s' = { ...s, httpBlobs: s.httpBlobs.union(Set(b)), pushInFlight: true }
  }

  action httpPushManifest: bool = all {
    MANIFEST_ID.in(s.localManifests),
    not(MANIFEST_ID.in(s.httpManifests)),
    // Sound client pushes manifest ONLY after all blobs are on HTTP server;
    // buggy client attempts premature PUT /cas/manifests/10!
    if (s.bug == BugPushManifestBeforeBlobs) true else BLOBS.subseteq(s.httpBlobs),
    val premature = not(BLOBS.subseteq(s.httpBlobs))
    if (s.bug == BugSkipServerDanglingCheck) {
      s' = { ...s, httpManifests: s.httpManifests.union(Set(MANIFEST_ID)), pushInFlight: false,
             clientPushedManifestPrematurely: s.clientPushedManifestPrematurely or premature }
    } else if (BLOBS.subseteq(s.httpBlobs)) {
      s' = { ...s, httpManifests: s.httpManifests.union(Set(MANIFEST_ID)), pushInFlight: false }
    } else {
      // Server 412 Precondition Failed: rejects dangling manifest, but client violated push order!
      s' = { ...s, pushInFlight: false,
             clientPushedManifestPrematurely: true }
    }
  }

  // Rogue client attempts PUT /cas/manifests/10 directly when server lacks blobs
  action adversaryPutDanglingManifest: bool = all {
    not(BLOBS.subseteq(s.httpBlobs)),
    not(MANIFEST_ID.in(s.httpManifests)),
    if (s.bug == BugSkipServerDanglingCheck) {
      s' = { ...s, httpManifests: s.httpManifests.union(Set(MANIFEST_ID)) }
    } else {
      // Server 412 rejects dangling manifest
      s' = s
    }
  }

  // Adversary tampers with an HTTP server blob in-transit / at-rest
  action adversaryTamperHttpBlob(b: int): bool = all {
    b.in(s.httpBlobs),
    not(b.in(s.httpTampered)),
    s' = { ...s, httpTampered: s.httpTampered.union(Set(b)) }
  }

  // --- Cold Machine B Wipe + HTTP Read-Through Pull ---

  action coldMachineWipeLocal: bool = all {
    s.localManifests != Set(),
    not(s.pullInFlight),
    MANIFEST_ID.in(s.httpManifests),
    s' = { ...s, localBlobs: Set(), localManifests: Set(), localPoisoned: false }
  }

  action httpReadThroughStart: bool = all {
    not(MANIFEST_ID.in(s.localManifests)),
    MANIFEST_ID.in(s.httpManifests),
    not(s.pullInFlight),
    if (s.bug == BugPullCommitsManifestBeforeBlobs) {
      // Buggy client publishes local manifest BEFORE pulling blobs!
      s' = { ...s, localManifests: s.localManifests.union(Set(MANIFEST_ID)), pullInFlight: true }
    } else {
      s' = { ...s, pullInFlight: true }
    }
  }

  action httpPullBlob(b: int): bool = all {
    s.pullInFlight,
    b.in(s.httpBlobs),
    not(b.in(s.localBlobs)),
    if (b.in(s.httpTampered)) {
      if (s.bug == BugPullSkipsSha256Verify) {
        // Buggy client skips SHA-256 verification -> local CAS poisoned!
        s' = { ...s, localBlobs: s.localBlobs.union(Set(b)), localPoisoned: true }
      } else {
        // Sound zero-trust client raises CasDigestMismatchError & aborts pull!
        s' = { ...s, pullInFlight: false }
      }
    } else {
      s' = { ...s, localBlobs: s.localBlobs.union(Set(b)) }
    }
  }

  action httpPullCommitManifest: bool = all {
    s.pullInFlight,
    not(MANIFEST_ID.in(s.localManifests)),
    BLOBS.subseteq(s.localBlobs),
    s' = { ...s, localManifests: s.localManifests.union(Set(MANIFEST_ID)), pullInFlight: false }
  }

  // --- Cross-Package Monorepo Test Guard & Daemon Fast-Path ---

  action editBaseRuntimeOnly: bool = all {
    s.epoch == 0,
    s' = {
      ...s,
      epoch: 1,
      baseRtVer: 1,
      // Interface unchanged -> pkgMid library compilation cuts off!
      midLibCutOff: true,
      // Sound daemon invalidates fast-path cache on epoch advance!
      daemonFastEpoch: if (s.bug == BugDaemonFastPathIgnoresEpoch) s.daemonFastEpoch else -1
    }
  }

  action runMidCrossPkgTest: bool = {
    val testKey = if (s.bug == BugTestKeyOmitsUpstreamRuntime) s.baseIfaceVer else s.baseRtVer
    val casHit = testKey.in(s.testCasPassKeys)
    val truePass = (s.baseRtVer == 0)
    all {
      if (casHit) {
        // CAS HIT: if truePass is false, this is a catastrophic stale PASS hit!
        s' = {
          ...s,
          lastTestRunEpoch: s.epoch,
          lastTestPassed: true,
          stalePassHitObserved: s.stalePassHitObserved or not(truePass),
          daemonFastEpoch: s.epoch
        }
      } else if (truePass) {
        // Real run PASS -> cache pass key + pin daemon fast-path for current epoch
        s' = {
          ...s,
          testCasPassKeys: s.testCasPassKeys.union(Set(testKey)),
          lastTestRunEpoch: s.epoch,
          lastTestPassed: true,
          daemonFastEpoch: s.epoch
        }
      } else {
        // Real run FAIL -> NEVER cache failure in CAS or daemon fast-path!
        if (s.bug == BugCacheFailedCrossPkgTest) {
          s' = {
            ...s,
            testCasPassKeys: s.testCasPassKeys.union(Set(testKey)),
            lastTestRunEpoch: s.epoch,
            lastTestPassed: false,
            failedCachedObserved: true
          }
        } else {
          s' = {
            ...s,
            lastTestRunEpoch: s.epoch,
            lastTestPassed: false,
            daemonFastEpoch: -1
          }
        }
      }
    }
  }

  action daemonTestFastPathRequest: bool = all {
    s.daemonFastEpoch >= 0,
    if (s.bug == BugDaemonFastPathIgnoresEpoch) {
      // Buggy fast-path serves cached result even after epoch advanced!
      s' = { ...s, daemonFastHitStale: s.daemonFastHitStale or (s.daemonFastEpoch != s.epoch) }
    } else {
      all {
        s.daemonFastEpoch == s.epoch,
        s.lastTestPassed,
        s' = s
      }
    }
  }

  action step = any {
    nondet b = BLOBS.oneOf()
    httpPushBlob(b),
    httpPushManifest,
    adversaryPutDanglingManifest,
    nondet b = BLOBS.oneOf()
    adversaryTamperHttpBlob(b),
    coldMachineWipeLocal,
    httpReadThroughStart,
    nondet b = BLOBS.oneOf()
    httpPullBlob(b),
    httpPullCommitManifest,
    editBaseRuntimeOnly,
    runMidCrossPkgTest,
    daemonTestFastPathRequest
  }

  // --- 7 Core Safety Invariants ---

  // 1. Server NEVER holds a dangling manifest (412 enforcement)
  val inv_HttpServerNoDanglingManifest: bool =
    MANIFEST_ID.in(s.httpManifests) implies BLOBS.subseteq(s.httpBlobs)

  // 2. Client NEVER attempts to push manifest before blobs
  val inv_HttpPushBlobsBeforeManifest: bool =
    not(s.clientPushedManifestPrematurely)

  // 3. Zero-trust SHA-256 pull verification: tampered HTTP blob NEVER poisons local CAS
  val inv_HttpPullVerifiesSha256NoPoison: bool =
    not(s.localPoisoned)

  // 4. Local CAS NEVER holds a dangling manifest during/after HTTP pull
  val inv_LocalNoDanglingManifestAfterHttpPull: bool =
    MANIFEST_ID.in(s.localManifests) implies BLOBS.subseteq(s.localBlobs)

  // 5. Cross-package test key includes transitive upstream runtime digest (zero stale PASS!)
  val inv_CrossPkgTestKeyIncludesTransitiveRuntime: bool =
    not(s.stalePassHitObserved)

  // 6. Failed cross-package test is NEVER cached in test CAS
  val inv_FailedCrossPkgTestNeverCached: bool =
    not(s.failedCachedObserved) and not(1.in(s.testCasPassKeys))

  // 7. Daemon monorepo test O(1) fast-path is strictly epoch-bound & pass-only
  val inv_DaemonMonorepoFastPathEpochBound: bool =
    not(s.daemonFastHitStale) and (s.daemonFastEpoch >= 0 implies s.daemonFastEpoch == s.epoch)

  val inv_All: bool = and {
    inv_HttpServerNoDanglingManifest,
    inv_HttpPushBlobsBeforeManifest,
    inv_HttpPullVerifiesSha256NoPoison,
    inv_LocalNoDanglingManifestAfterHttpPull,
    inv_CrossPkgTestKeyIncludesTransitiveRuntime,
    inv_FailedCrossPkgTestNeverCached,
    inv_DaemonMonorepoFastPathEpochBound
  }

  val safe: bool = inv_All

  // --- 7 Red-Team Negative Control Initializers ---
  action initBugSkipServerDanglingCheck     = { s' = initState(BugSkipServerDanglingCheck) }
  action initBugPushManifestBeforeBlobs     = { s' = initState(BugPushManifestBeforeBlobs) }
  action initBugPullSkipsSha256Verify       = { s' = initState(BugPullSkipsSha256Verify) }
  action initBugPullCommitsManifestBeforeBlobs = { s' = initState(BugPullCommitsManifestBeforeBlobs) }
  action initBugTestKeyOmitsUpstreamRuntime = { s' = initState(BugTestKeyOmitsUpstreamRuntime) }
  action initBugCacheFailedCrossPkgTest     = { s' = initState(BugCacheFailedCrossPkgTest) }
  action initBugDaemonFastPathIgnoresEpoch  = { s' = initState(BugDaemonFastPathIgnoresEpoch) }
}
