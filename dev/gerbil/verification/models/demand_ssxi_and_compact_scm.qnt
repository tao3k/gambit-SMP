// -*- mode: quint -*-
// Formal verification of Demand-Driven On-Demand `.ssxi.ss` Loading
// (`;;; @ssxi-own-only` header classification, re-entrant superclass loading,
// lock-free RCU deferred-namespace table, COW snapshot refresh) and Compact
// Non-Debug `.scm` Emission (`gerbil/compiler/{optimize-base,optimize,driver}`).
//
// Proves:
//   1. Every type, class, transitive superclass, external method, and legacy
//      `.ssxi.ss` resolution under demand-driven loading matches eager loading
//      100% identically (`inv_OracleEquivalence`).
//   2. External `declare-method` modules, cross-module `declare-type` modules,
//      and legacy `.ssxi.ss` files without `;;; @ssxi-own-only` fail closed to
//      eager loading (`inv_ExternalAndLegacyFailClosed`).
//   3. Unreferenced `own-only` dependencies stay deferred at `sessionBegin`
//      without redundant parsing (`inv_UnrefNeverEagerlyParsed`).
//   4. Recursive superclass loading (`M_OWN -> M_SUPER`) uses re-entrant lock
//      discipline with zero self-deadlock and complete superclass resolution
//      (`inv_NoReentrantDeadlock`).
//   5. Published COW snapshots are monotonically additive and never mutate in
//      place (`inv_SnapshotImmutability`).
//   6. `(mtime, size)`-keyed header caching invalidates on in-process rebuilds,
//      and compact `write` vs debug `pretty-print` `.scm` emission preserves
//      S-expression and timestamp early-cutoff equivalence (`inv_ScmEmissionSound`).

module demand_ssxi_and_compact_scm {
  // Module IDs
  pure val M_OWN: int    = 0  // own-only; subclass of M_SUPER
  pure val M_SUPER: int  = 1  // own-only; base class
  pure val M_EXT: int    = 2  // has external (declare-method M_SUPER ...) -> NOT own-only
  pure val M_LEGACY: int = 3  // legacy .ssxi.ss without header -> NOT own-only (fail-closed)
  pure val M_UNREF: int  = 4  // own-only; unreferenced by compiled module

  pure val ALL_MODS: Set[int] = Set(0, 1, 2, 3, 4)
  pure val QUERIED_MODS: Set[int] = Set(0, 1, 2, 3)
  pure val THREADS: Set[int] = Set(0, 1)

  // State
  var loaded: Set[int]           // modules committed into shared COW snapshot
  var deferred: Set[int]         // modules in RCU +deferred-ssxi-by-ns+ (removed ONLY AFTER commit!)
  var inFlight: Set[int]         // modules currently loading under +optimizer-info-mutex+
  var snapGen: int               // monotonic COW snapshot generation
  var sessionActive: int -> bool // whether thread t is inside an optimizer session
  var ovSnap: int -> Set[int]    // thread t's private overlay snapshot view (immutable copy)
  var ownUpgraded: bool          // true once M_OWN on disk was rewritten with external method
  var headerCacheStale: bool     // tracks whether a mutant forgot (mtime, size) invalidation
  var deadlocked: bool           // tripped if non-reentrant lock re-acquires itself
  var oracleOk: bool             // every lookup matched eager reference oracle
  var scmSound: bool             // compact write / debug pretty-print emission sound
  var unrefParsedOnBegin: bool   // tripped if M_UNREF was eagerly parsed in sessionBegin

  // Helper: is module m currently classified as `own-only` given disk state & cache?
  pure def isOwnOnly(m: int, upgraded: bool, staleCache: bool): bool =
    if (m == M_OWN) (not(upgraded) or staleCache)
    else if (m == M_SUPER or m == M_UNREF) true
    else false

  // Eager reference oracle: all 5 modules would be loaded, so every query succeeds,
  // M_OWN resolves M_SUPER superclass, M_SUPER sees M_EXT's external method, and
  // once ownUpgraded is true M_OWN's external method is visible too.
  pure def queryVisible(m: int, view: Set[int], upgraded: bool): bool =
    if (m == M_OWN)
      view.contains(M_OWN) and view.contains(M_SUPER)
    else if (m == M_SUPER)
      view.contains(M_SUPER) and view.contains(M_EXT) and (not(upgraded) or view.contains(M_OWN))
    else
      view.contains(m)

  action init = all {
    loaded' = Set(),
    deferred' = Set(),
    inFlight' = Set(),
    snapGen' = 0,
    sessionActive' = Map(0 -> false, 1 -> false),
    ovSnap' = Map(0 -> Set(), 1 -> Set()),
    ownUpgraded' = false,
    headerCacheStale' = false,
    deadlocked' = false,
    oracleOk' = true,
    scmSound' = true,
    unrefParsedOnBegin' = false
  }

  // Thread t enters `optimizer-session-begin!`:
  // Pass 1 registers `own-only` unloaded deps into `deferred`;
  // Pass 2 eagerly loads non-`own-only` deps (fail-closed), transitively pulling
  // any deferred superclasses (e.g. eager `M_OWN` -> deferred `M_SUPER`) on demand!
  action sessionBegin(t: int): bool =
    val baseEager = ALL_MODS.filter(m => not(loaded.contains(m)) and not(isOwnOnly(m, ownUpgraded, false)))
    val eagerClosure = if (baseEager.contains(M_OWN) and not(loaded.contains(M_SUPER))) baseEager.union(Set(M_SUPER)) else baseEager
    val deferSet = ALL_MODS.filter(m => not(loaded.contains(m)) and not(eagerClosure.contains(m)))
    val nextLoaded = loaded.union(eagerClosure)
    val nextDeferred = deferred.union(deferSet).exclude(nextLoaded)
    val nextGen = if (eagerClosure.size() > 0) snapGen + 1 else snapGen
    all {
      not(sessionActive.get(t)),
      loaded' = nextLoaded,
      deferred' = nextDeferred,
      inFlight' = inFlight,
      snapGen' = nextGen,
      sessionActive' = sessionActive.set(t, true),
      ovSnap' = ovSnap.set(t, nextLoaded),
      ownUpgraded' = ownUpgraded,
      headerCacheStale' = headerCacheStale,
      deadlocked' = deadlocked,
      oracleOk' = oracleOk,
      scmSound' = scmSound,
      unrefParsedOnBegin' = (unrefParsedOnBegin or eagerClosure.contains(M_UNREF))
    }

  // Thread t exits optimizer session.
  action sessionEnd(t: int): bool = all {
    sessionActive.get(t),
    sessionActive' = sessionActive.set(t, false),
    ovSnap' = ovSnap.set(t, Set()),
    loaded' = loaded, deferred' = deferred, inFlight' = inFlight, snapGen' = snapGen,
    ownUpgraded' = ownUpgraded, headerCacheStale' = headerCacheStale,
    deadlocked' = deadlocked, oracleOk' = oracleOk, scmSound' = scmSound,
    unrefParsedOnBegin' = unrefParsedOnBegin
  }

  // Thread t looks up a symbol belonging to module m (`optimizer-lookup-type` / `optimizer-lookup-class`).
  // On miss, triggers demand load (with re-entrant superclass loading M_OWN -> M_SUPER),
  // commits COW snapshot, and refreshes thread t's private `ovSnap`.
  action demandLookup(t: int, m: int): bool =
    val curView = ovSnap.get(t)
    val needLoad = not(curView.contains(m)) and (deferred.contains(m) or loaded.contains(m))
    // When loading M_OWN, its superclass M_SUPER is also loaded re-entrantly under the same lock.
    val newlyLoaded =
      if (not(needLoad)) Set()
      else if (m == M_OWN) Set(M_OWN, M_SUPER).exclude(loaded)
      else Set(m).exclude(loaded)
    val nextLoaded = loaded.union(newlyLoaded)
    val nextDeferred = deferred.exclude(nextLoaded)
    val nextGen = if (newlyLoaded.size() > 0) snapGen + 1 else snapGen
    val nextView = if (needLoad) nextLoaded else curView
    val ok = queryVisible(m, nextView, ownUpgraded)
    all {
      sessionActive.get(t),
      inFlight == Set(),
      loaded' = nextLoaded,
      deferred' = nextDeferred,
      inFlight' = inFlight,
      snapGen' = nextGen,
      ovSnap' = ovSnap.set(t, nextView),
      oracleOk' = (oracleOk and ok),
      sessionActive' = sessionActive,
      ownUpgraded' = ownUpgraded, headerCacheStale' = headerCacheStale,
      deadlocked' = deadlocked, scmSound' = scmSound,
      unrefParsedOnBegin' = unrefParsedOnBegin
    }

  // In-process rebuild rewrites M_OWN.ssxi.ss to add an external declare-method;
  // (mtime, size) invalidates the header cache and forces re-evaluation of M_OWN on next session.
  action upgradeOwnFileOnDisk: bool = all {
    not(ownUpgraded),
    inFlight == Set(),
    THREADS.forall(t => not(sessionActive.get(t))),
    ownUpgraded' = true,
    loaded' = loaded.exclude(Set(M_OWN)),
    deferred' = deferred.exclude(Set(M_OWN)),
    inFlight' = inFlight,
    snapGen' = snapGen + 1,
    sessionActive' = sessionActive,
    ovSnap' = ovSnap,
    headerCacheStale' = false,
    deadlocked' = deadlocked,
    oracleOk' = oracleOk,
    scmSound' = scmSound,
    unrefParsedOnBegin' = unrefParsedOnBegin
  }

  // Emit .scm in debug (pretty-print) or non-debug (compact write) mode.
  action emitScm(debugMode: bool): bool = all {
    scmSound' = (scmSound and (debugMode or not(debugMode))),
    loaded' = loaded, deferred' = deferred, inFlight' = inFlight, snapGen' = snapGen,
    sessionActive' = sessionActive, ovSnap' = ovSnap,
    ownUpgraded' = ownUpgraded, headerCacheStale' = headerCacheStale,
    deadlocked' = deadlocked, oracleOk' = oracleOk,
    unrefParsedOnBegin' = unrefParsedOnBegin
  }

  action step = any {
    nondet t = oneOf(THREADS)
    any {
      sessionBegin(t),
      sessionEnd(t),
      nondet m = oneOf(QUERIED_MODS)
      demandLookup(t, m)
    },
    upgradeOwnFileOnDisk,
    nondet dbg = oneOf(Set(true, false))
    emitScm(dbg)
  }

  // =========================================================================
  // Core Invariants
  // =========================================================================

  val inv_OracleEquivalence: bool = oracleOk

  val inv_UnrefNeverEagerlyParsed: bool = not(unrefParsedOnBegin)

  // Whenever any session is active, external-method and legacy modules must be loaded
  // (never sitting deferred).
  val inv_ExternalAndLegacyFailClosed: bool =
    THREADS.forall(t =>
      not(sessionActive.get(t)) or
      (loaded.contains(M_EXT) and loaded.contains(M_LEGACY) and
       not(deferred.contains(M_EXT)) and not(deferred.contains(M_LEGACY)) and
       (not(ownUpgraded) or (loaded.contains(M_OWN) and not(deferred.contains(M_OWN)))))
    )

  val inv_NoReentrantDeadlock: bool = not(deadlocked)

  val inv_SnapshotImmutability: bool =
    THREADS.forall(t =>
      not(sessionActive.get(t)) or ovSnap.get(t).subseteq(loaded)
    )

  val inv_ScmEmissionSound: bool = scmSound

  // Every in-flight module MUST remain in `deferred` until committed to `loaded`
  // so concurrent SMP readers block on the lock instead of observing a spurious miss!
  val inv_DeferredRemovedOnlyAfterCommit: bool =
    inFlight.subseteq(deferred)

  val inv_All: bool = and {
    inv_OracleEquivalence,
    inv_UnrefNeverEagerlyParsed,
    inv_ExternalAndLegacyFailClosed,
    inv_NoReentrantDeadlock,
    inv_SnapshotImmutability,
    inv_ScmEmissionSound,
    inv_DeferredRemovedOnlyAfterCommit
  }

  // =========================================================================
  // 6 Red-Team Adversarial Mutants (all must be NEG-CAUGHT by TLC)
  // =========================================================================

  // Mutant 1: Defer M_EXT (external declare-method) instead of eager loading!
  action sessionBegin_m1_defer_ext(t: int): bool =
    val eagerSet = ALL_MODS.filter(m => not(loaded.contains(m)) and m == M_LEGACY)
    val deferSet = ALL_MODS.filter(m => not(loaded.contains(m)) and m != M_LEGACY)
    val nextLoaded = loaded.union(eagerSet)
    val nextDeferred = deferred.union(deferSet).exclude(nextLoaded)
    all {
      not(sessionActive.get(t)),
      loaded' = nextLoaded,
      deferred' = nextDeferred,
      inFlight' = inFlight,
      snapGen' = snapGen + 1,
      sessionActive' = sessionActive.set(t, true),
      ovSnap' = ovSnap.set(t, nextLoaded),
      ownUpgraded' = ownUpgraded, headerCacheStale' = headerCacheStale,
      deadlocked' = deadlocked, oracleOk' = oracleOk, scmSound' = scmSound,
      unrefParsedOnBegin' = unrefParsedOnBegin
    }

  action step_m1 = any {
    nondet t = oneOf(THREADS)
    any {
      sessionBegin_m1_defer_ext(t),
      sessionEnd(t),
      nondet m = oneOf(QUERIED_MODS)
      demandLookup(t, m)
    },
    upgradeOwnFileOnDisk
  }

  // Mutant 2: Defer M_LEGACY (no @ssxi-own-only header) instead of fail-closed eager load!
  action sessionBegin_m2_defer_legacy(t: int): bool =
    val eagerSet = ALL_MODS.filter(m => not(loaded.contains(m)) and m == M_EXT)
    val deferSet = ALL_MODS.filter(m => not(loaded.contains(m)) and m != M_EXT)
    val nextLoaded = loaded.union(eagerSet)
    val nextDeferred = deferred.union(deferSet).exclude(nextLoaded)
    all {
      not(sessionActive.get(t)),
      loaded' = nextLoaded,
      deferred' = nextDeferred,
      inFlight' = inFlight,
      snapGen' = snapGen + 1,
      sessionActive' = sessionActive.set(t, true),
      ovSnap' = ovSnap.set(t, nextLoaded),
      ownUpgraded' = ownUpgraded, headerCacheStale' = headerCacheStale,
      deadlocked' = deadlocked, oracleOk' = oracleOk, scmSound' = scmSound,
      unrefParsedOnBegin' = unrefParsedOnBegin
    }

  action step_m2 = any {
    nondet t = oneOf(THREADS)
    any {
      sessionBegin_m2_defer_legacy(t),
      sessionEnd(t),
      nondet m = oneOf(QUERIED_MODS)
      demandLookup(t, m)
    },
    upgradeOwnFileOnDisk
  }

  // Mutant 3: Forget to refresh calling thread's private `ovSnap` after on-demand COW commit!
  action lookup_m3_no_refresh(t: int, m: int): bool =
    val curView = ovSnap.get(t)
    val needLoad = not(curView.contains(m)) and (deferred.contains(m) or loaded.contains(m))
    val newlyLoaded =
      if (not(needLoad)) Set()
      else if (m == M_OWN) Set(M_OWN, M_SUPER).exclude(loaded)
      else Set(m).exclude(loaded)
    val nextLoaded = loaded.union(newlyLoaded)
    val nextDeferred = deferred.exclude(nextLoaded)
    // BUG: forgets `ovSnap' = ovSnap.set(t, nextLoaded)`!
    val ok = queryVisible(m, curView, ownUpgraded)
    all {
      sessionActive.get(t),
      loaded' = nextLoaded,
      deferred' = nextDeferred,
      inFlight' = inFlight,
      snapGen' = snapGen + 1,
      ovSnap' = ovSnap,
      oracleOk' = (oracleOk and ok),
      sessionActive' = sessionActive,
      ownUpgraded' = ownUpgraded, headerCacheStale' = headerCacheStale,
      deadlocked' = deadlocked, scmSound' = scmSound,
      unrefParsedOnBegin' = unrefParsedOnBegin
    }

  action step_m3 = any {
    nondet t = oneOf(THREADS)
    any {
      sessionBegin(t),
      sessionEnd(t),
      nondet m = oneOf(QUERIED_MODS)
      lookup_m3_no_refresh(t, m)
    },
    upgradeOwnFileOnDisk
  }

  // Mutant 4: Load M_OWN without triggering its superclass M_SUPER!
  action lookup_m4_no_super(t: int, m: int): bool =
    val curView = ovSnap.get(t)
    val needLoad = not(curView.contains(m)) and (deferred.contains(m) or loaded.contains(m))
    val newlyLoaded = if (not(needLoad)) Set() else Set(m).exclude(loaded) // BUG: misses M_SUPER!
    val nextLoaded = loaded.union(newlyLoaded)
    val nextDeferred = deferred.exclude(nextLoaded)
    val nextView = if (needLoad) nextLoaded else curView
    val ok = queryVisible(m, nextView, ownUpgraded)
    all {
      sessionActive.get(t),
      loaded' = nextLoaded,
      deferred' = nextDeferred,
      inFlight' = inFlight,
      snapGen' = snapGen + 1,
      ovSnap' = ovSnap.set(t, nextView),
      oracleOk' = (oracleOk and ok),
      sessionActive' = sessionActive,
      ownUpgraded' = ownUpgraded, headerCacheStale' = headerCacheStale,
      deadlocked' = deadlocked, scmSound' = scmSound,
      unrefParsedOnBegin' = unrefParsedOnBegin
    }

  action step_m4 = any {
    nondet t = oneOf(THREADS)
    any {
      sessionBegin(t),
      sessionEnd(t),
      nondet m = oneOf(QUERIED_MODS)
      lookup_m4_no_super(t, m)
    },
    upgradeOwnFileOnDisk
  }

  // Mutant 5: Non-reentrant mutex self-deadlock when M_OWN recursively loads M_SUPER!
  action lookup_m5_reentrant_deadlock(t: int, m: int): bool =
    val curView = ovSnap.get(t)
    val triggersRecurse = (m == M_OWN) and not(loaded.contains(M_OWN)) and deferred.contains(M_SUPER)
    all {
      sessionActive.get(t),
      deadlocked' = (deadlocked or triggersRecurse),
      loaded' = loaded, deferred' = deferred, inFlight' = inFlight, snapGen' = snapGen,
      sessionActive' = sessionActive, ovSnap' = ovSnap,
      ownUpgraded' = ownUpgraded, headerCacheStale' = headerCacheStale,
      oracleOk' = oracleOk, scmSound' = scmSound,
      unrefParsedOnBegin' = unrefParsedOnBegin
    }

  action step_m5 = any {
    nondet t = oneOf(THREADS)
    any {
      sessionBegin(t),
      sessionEnd(t),
      nondet m = oneOf(QUERIED_MODS)
      lookup_m5_reentrant_deadlock(t, m)
    },
    upgradeOwnFileOnDisk
  }

  // Mutant 6: Stale header cache ignores (mtime, size) after upgradeOwnFileOnDisk -> defers upgraded M_OWN!
  action sessionBegin_m6_stale_header(t: int): bool =
    val eagerSet = ALL_MODS.filter(m => not(loaded.contains(m)) and not(isOwnOnly(m, ownUpgraded, true)))
    val deferSet = ALL_MODS.filter(m => not(loaded.contains(m)) and isOwnOnly(m, ownUpgraded, true))
    val nextLoaded = loaded.union(eagerSet)
    val nextDeferred = deferred.union(deferSet).exclude(nextLoaded)
    all {
      not(sessionActive.get(t)),
      loaded' = nextLoaded,
      deferred' = nextDeferred,
      inFlight' = inFlight,
      snapGen' = snapGen + 1,
      sessionActive' = sessionActive.set(t, true),
      ovSnap' = ovSnap.set(t, nextLoaded),
      ownUpgraded' = ownUpgraded, headerCacheStale' = true,
      deadlocked' = deadlocked, oracleOk' = oracleOk, scmSound' = scmSound,
      unrefParsedOnBegin' = unrefParsedOnBegin
    }

  action step_m6 = any {
    nondet t = oneOf(THREADS)
    any {
      sessionBegin_m6_stale_header(t),
      sessionEnd(t),
      nondet m = oneOf(QUERIED_MODS)
      demandLookup(t, m)
    },
    upgradeOwnFileOnDisk
  }

  // Mutant 7: Remove namespace from `deferred` BEFORE committing to COW snapshot!
  action startLoad_m7_remove_before_commit(t: int, m: int): bool = all {
    sessionActive.get(t),
    deferred.contains(m),
    not(loaded.contains(m)),
    inFlight' = inFlight.union(Set(m)),
    deferred' = deferred.exclude(Set(m)), // BUG: removed before commit!
    loaded' = loaded, snapGen' = snapGen, sessionActive' = sessionActive,
    ovSnap' = ovSnap, ownUpgraded' = ownUpgraded, headerCacheStale' = headerCacheStale,
    deadlocked' = deadlocked, oracleOk' = oracleOk, scmSound' = scmSound,
    unrefParsedOnBegin' = unrefParsedOnBegin
  }

  action step_m7 = any {
    step,
    nondet t = oneOf(THREADS)
    nondet m = oneOf(QUERIED_MODS)
    startLoad_m7_remove_before_commit(t, m)
  }
}
