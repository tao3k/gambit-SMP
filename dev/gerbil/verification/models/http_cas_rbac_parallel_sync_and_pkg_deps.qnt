// -*- mode: quint -*-
// Model 44: Authenticated HTTP CAS RBAC, Parallel Bulk Sync & Two-Phase Concurrent `gxpkg deps -i`
//
// Proves the safety invariants of M10 across:
//   1. HTTP CAS Bearer Token RBAC (`:std/make/cas` + `:std/make/cas-http`):
//      - inv_AuthRequiredForProtectedRead:        Protected GET/HEAD requires valid read or write token (401)
//      - inv_WriteTokenRequiredForPut:            PUT requires write token; read-only token rejected (403)
//   2. Parallel Bulk Sync Pipeline (`cas-sync-push!` / `cas-sync-pull!` over nursery):
//      - inv_ParallelPushBlobsBeforeManifest:     Concurrent push workers NEVER upload manifest before its blobs
//      - inv_ParallelPullVerifiesBeforeCommit:    Concurrent pull workers NEVER poison local CAS or commit dangling manifest
//   3. Two-Phase Concurrent `gxpkg deps --install` (`src/tools/gxpkg.ss` + `:std/make/workspace`):
//      - inv_DiamondDepFetchedOncePerSession:     Diamond dep D (A -> B, C -> D) fetched AT MOST ONCE per session
//      - inv_AllTransitiveDepsFetchedBeforeTopoBuild: Phase-2 build NEVER starts before Phase-1 BFS fetch finishes
//      - inv_UpstreamDepBuiltBeforeDependent:     Hybrid Phase-2 build (B8 in-process + B4 subprocess fallback)
//                                                 NEVER builds dependent before its upstream deps finish

module http_cas_rbac_parallel_sync_and_pkg_deps {

  type BugMode =
    | NoBug
    | BugSkipReadAuth
    | BugAllowReadOnlyTokenToPut
    | BugParallelPushManifestBeforeBlobs
    | BugParallelPullSkipVerify
    | BugDuplicateDiamondFetch
    | BugBuildBeforeFetchComplete
    | BugBuildDependentBeforeUpstream

  // 2 manifests (1 -> blob 10, 2 -> blob 20) synced concurrently by workers
  pure val MANIFESTS: Set[int] = Set(1, 2)
  pure def blobOf(m: int): int = m * 10

  // Client auth tiers: 0=none, 1=read-only, 2=read-write
  pure val TIERS: Set[int] = Set(0, 1, 2)

  // Diamond dependency graph: A(0) -> {B(1), C(2)}, B(1) -> {D(3)}, C(2) -> {D(3)}
  // Packages to install for root A: {1, 2, 3}
  pure val DEPS: Set[int] = Set(1, 2, 3)
  pure def upstreamOf(p: int): Set[int] =
    if (p == 1 or p == 2) Set(3) else Set()

  type State = {
    bug: BugMode,
    // 1-2. HTTP CAS RBAC + Parallel Sync state
    serverBlobs: Set[int],
    serverManifests: Set[int],
    serverTamperedBlobs: Set[int],
    localBlobs: Set[int],
    localManifests: Set[int],
    localPoisoned: bool,
    unauthReadSucceeded: bool,
    unauthWriteSucceeded: bool,
    prematurePushObserved: bool,
    // 3. Two-Phase Concurrent gxpkg deps -i state
    fetchedDeps: Set[int],       // packages fetched in Phase 1
    fetchCountD: int,            // number of git fetch calls executed for diamond dep D(3)
    builtDeps: Set[int],         // packages built in Phase 2
    builtBeforeFetchDone: bool,
    builtBeforeUpstream: bool
  }

  var s: State

  pure def initState(b: BugMode): State = {
    bug: b,
    serverBlobs: Set(),
    serverManifests: Set(),
    serverTamperedBlobs: Set(),
    localBlobs: Set(10, 20),
    localManifests: Set(1, 2),
    localPoisoned: false,
    unauthReadSucceeded: false,
    unauthWriteSucceeded: false,
    prematurePushObserved: false,
    fetchedDeps: Set(),
    fetchCountD: 0,
    builtDeps: Set(),
    builtBeforeFetchDone: false,
    builtBeforeUpstream: false
  }

  action init = { s' = initState(NoBug) }
  action initFixed = init

  // --- 1. RBAC HTTP Requests ---

  action httpReadRequest(tier: int, m: int): bool = all {
    m.in(s.serverManifests),
    if (tier == 0) {
      if (s.bug == BugSkipReadAuth) {
        s' = { ...s, unauthReadSucceeded: true }
      } else {
        s' = s // 401 Unauthorized
      }
    } else {
      s' = s // 200 OK
    }
  }

  action httpPutBlobRequest(tier: int, m: int): bool = {
    val b = blobOf(m)
    all {
      b.in(s.localBlobs),
      not(b.in(s.serverBlobs)),
      if (tier == 2) {
        s' = { ...s, serverBlobs: s.serverBlobs.union(Set(b)) }
      } else if (tier == 1 and s.bug == BugAllowReadOnlyTokenToPut) {
        s' = { ...s, serverBlobs: s.serverBlobs.union(Set(b)), unauthWriteSucceeded: true }
      } else {
        s' = s // 401/403 rejected
      }
    }
  }

  // --- 2. Parallel Bulk Push & Pull Workers ---

  action parallelPushManifest(m: int): bool = {
    val b = blobOf(m)
    all {
      m.in(s.localManifests),
      not(m.in(s.serverManifests)),
      if (s.bug == BugParallelPushManifestBeforeBlobs) true else b.in(s.serverBlobs),
      if (b.in(s.serverBlobs)) {
        s' = { ...s, serverManifests: s.serverManifests.union(Set(m)) }
      } else {
        s' = { ...s, prematurePushObserved: true }
      }
    }
  }

  action adversaryTamperServerBlob(m: int): bool = {
    val b = blobOf(m)
    all {
      b.in(s.serverBlobs),
      not(b.in(s.serverTamperedBlobs)),
      s' = { ...s, serverTamperedBlobs: s.serverTamperedBlobs.union(Set(b)) }
    }
  }

  action wipeLocalForParallelPull: bool = all {
    s.serverManifests != Set(),
    s.localManifests != Set(),
    s' = { ...s, localBlobs: Set(), localManifests: Set(), localPoisoned: false }
  }

  action parallelPullManifest(m: int): bool = {
    val b = blobOf(m)
    all {
      m.in(s.serverManifests),
      not(m.in(s.localManifests)),
      if (b.in(s.serverTamperedBlobs)) {
        if (s.bug == BugParallelPullSkipVerify) {
          s' = {
            ...s,
            localBlobs: s.localBlobs.union(Set(b)),
            localManifests: s.localManifests.union(Set(m)),
            localPoisoned: true
          }
        } else {
          s' = s
        }
      } else {
        s' = {
          ...s,
          localBlobs: s.localBlobs.union(Set(b)),
          localManifests: s.localManifests.union(Set(m))
        }
      }
    }
  }

  // --- 3. Two-Phase Concurrent `gxpkg deps -i` ---

  // Phase 1a: Concurrent BFS fetch of direct deps B(1) and C(2)
  action phase1FetchDirectDep(p: int): bool = all {
    (p == 1 or p == 2),
    not(p.in(s.fetchedDeps)),
    s' = { ...s, fetchedDeps: s.fetchedDeps.union(Set(p)) }
  }

  // Phase 1b: Fetch diamond transitive dep D(3) discovered from B(1) or C(2)
  action phase1FetchDiamondD: bool = all {
    (1.in(s.fetchedDeps) or 2.in(s.fetchedDeps)),
    if (s.bug == BugDuplicateDiamondFetch) {
      // Buggy DFS (legacy gxpkg): lacks session single-flight dedup -> fetches D twice!
      all {
        s.fetchCountD < 2,
        s' = { ...s, fetchedDeps: s.fetchedDeps.union(Set(3)), fetchCountD: s.fetchCountD + 1 }
      }
    } else {
      // Sound single-flight session dedup: D is fetched AT MOST ONCE!
      all {
        not(3.in(s.fetchedDeps)),
        s' = { ...s, fetchedDeps: s.fetchedDeps.union(Set(3)), fetchCountD: s.fetchCountD + 1 }
      }
    }
  }

  // Phase 2: Kahn topological parallel build (hybrid B8 in-process + B4 subprocess fallback)
  action phase2BuildDep(p: int): bool = {
    val allFetched = DEPS.subseteq(s.fetchedDeps)
    val upDone = upstreamOf(p).subseteq(s.builtDeps)
    all {
      p.in(s.fetchedDeps),
      not(p.in(s.builtDeps)),
      if (s.bug == BugBuildBeforeFetchComplete) true else allFetched,
      if (s.bug == BugBuildDependentBeforeUpstream) true else upDone,
      s' = {
        ...s,
        builtDeps: s.builtDeps.union(Set(p)),
        builtBeforeFetchDone: s.builtBeforeFetchDone or not(allFetched),
        builtBeforeUpstream: s.builtBeforeUpstream or not(upDone)
      }
    }
  }

  action step = any {
    nondet tier = TIERS.oneOf()
    nondet m = MANIFESTS.oneOf()
    httpReadRequest(tier, m),
    nondet tier = TIERS.oneOf()
    nondet m = MANIFESTS.oneOf()
    httpPutBlobRequest(tier, m),
    nondet m = MANIFESTS.oneOf()
    parallelPushManifest(m),
    nondet m = MANIFESTS.oneOf()
    adversaryTamperServerBlob(m),
    wipeLocalForParallelPull,
    nondet m = MANIFESTS.oneOf()
    parallelPullManifest(m),
    nondet p = Set(1, 2).oneOf()
    phase1FetchDirectDep(p),
    phase1FetchDiamondD,
    nondet p = DEPS.oneOf()
    phase2BuildDep(p)
  }

  // --- 7 Core Safety Invariants ---

  val inv_AuthRequiredForProtectedRead: bool = not(s.unauthReadSucceeded)
  val inv_WriteTokenRequiredForPut: bool = not(s.unauthWriteSucceeded)
  val inv_ParallelPushBlobsBeforeManifest: bool =
    not(s.prematurePushObserved) and
    s.serverManifests.forall(m => blobOf(m).in(s.serverBlobs))
  val inv_ParallelPullVerifiesBeforeCommit: bool =
    not(s.localPoisoned) and
    s.localManifests.forall(m => blobOf(m).in(s.localBlobs))
  val inv_DiamondDepFetchedOncePerSession: bool =
    s.fetchCountD <= 1
  val inv_AllTransitiveDepsFetchedBeforeTopoBuild: bool =
    not(s.builtBeforeFetchDone)
  val inv_UpstreamDepBuiltBeforeDependent: bool =
    not(s.builtBeforeUpstream)

  val safe: bool = and {
    inv_AuthRequiredForProtectedRead,
    inv_WriteTokenRequiredForPut,
    inv_ParallelPushBlobsBeforeManifest,
    inv_ParallelPullVerifiesBeforeCommit,
    inv_DiamondDepFetchedOncePerSession,
    inv_AllTransitiveDepsFetchedBeforeTopoBuild,
    inv_UpstreamDepBuiltBeforeDependent
  }

  // --- 7 Red-Team Negative Controls ---
  action initBugSkipReadAuth                    = { s' = initState(BugSkipReadAuth) }
  action initBugAllowReadOnlyTokenToPut         = { s' = initState(BugAllowReadOnlyTokenToPut) }
  action initBugParallelPushManifestBeforeBlobs = { s' = initState(BugParallelPushManifestBeforeBlobs) }
  action initBugParallelPullSkipVerify          = { s' = initState(BugParallelPullSkipVerify) }
  action initBugDuplicateDiamondFetch           = { s' = initState(BugDuplicateDiamondFetch) }
  action initBugBuildBeforeFetchComplete        = { s' = initState(BugBuildBeforeFetchComplete) }
  action initBugBuildDependentBeforeUpstream    = { s' = initState(BugBuildDependentBeforeUpstream) }
}
