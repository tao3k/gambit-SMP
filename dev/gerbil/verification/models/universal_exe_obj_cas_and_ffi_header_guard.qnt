// -*- mode: quint -*-
// Model 59 (M25): Universal Zero-Config Executable Object CAS (`:std/make` +
// `:std/make/cas` + `compiler-graph.ss` + `gerbil/compiler/driver.ss`),
// C-FFI `#include`/`c-declare` Header-Safe Bypass Guard, `gambuild-obj-config`
// CC-ABI Key Soundness, and Scoped Lease Lifetime Across Deferred Compile Jobs.
//
// Parameterized by `(N_WORKERS, N_MODS)`:
//   - Exhaustive TLC (`ci4`): `N_WORKERS=2, N_MODS=3` (modules 0,1 = pure Scheme,
//     module 2 = C-FFI `#include`/`c-declare` module).
//   - Oversubscribed 1,000,000-trace (1M) 8-shard simulation: `N_WORKERS=12, N_MODS=6`.
module universal_exe_obj_cas_and_ffi_header_guard {

  const N_WORKERS: int
  const N_MODS: int

  pure val WORKERS: Set[int] = 0.to(N_WORKERS - 1)
  pure val MODS: Set[int]    = 0.to(N_MODS - 1)
  // Last module (`N_MODS - 1`) models a C-FFI module containing `#include` / `c-declare`
  pure def isFfiIncludeMod(m: int): bool = (m == N_MODS - 1)

  type BugMode =
    | NoBug
    | BugEagerCasOnLibOnly
    | BugCacheFfiIncludeModule
    | BugIgnoreCcConfigInKey
    | BugIgnoreScmContentInKey
    | BugEarlyLeaseRelease
    | BugNonAtomicPairCommit
    | BugCommitFfiModuleToCas
    | BugDivergedDuplicateHook

  type CasEntry = {
    modId: int,
    scmVer: int,
    ccVer: int,
    headerVer: int,
    pairComplete: bool
  }

  type JobState = {
    busy: bool,
    modId: int,
    scmVer: int,
    ccVer: int,
    headerVer: int
  }

  type State = {
    bug: BugMode,

    // Build-level lazy CAS + lease lifecycle across `(execute-pending-compile-jobs!)`
    casLoaded: bool,
    exeBuildSeen: bool,
    leaseActive: bool,
    pendingJobs: int,

    // Live mutable workspace & toolchain epochs
    scmEpoch: int -> int,
    ccEpoch: int,
    headerEpoch: int,

    // Concrete worker jobs & CAS store
    jobs: int -> JobState,
    cas: Set[CasEntry],

    // Concrete soundness & safety violation flags
    eagerCasViolation: bool,
    staleHit: bool,
    tornHit: bool,
    commitAfterLeaseRelease: bool,
    divergedHookUsed: bool
  }

  var s: State

  pure val idleJob: JobState = {
    busy: false,
    modId: 0,
    scmVer: 0,
    ccVer: 0,
    headerVer: 0
  }

  pure def initState(b: BugMode): State = {
    bug: b,
    casLoaded: false,
    exeBuildSeen: false,
    leaseActive: false,
    pendingJobs: 0,
    scmEpoch: MODS.mapBy(_ => 0),
    ccEpoch: 0,
    headerEpoch: 0,
    jobs: WORKERS.mapBy(_ => idleJob),
    cas: Set(),
    eagerCasViolation: false,
    staleHit: false,
    tornHit: false,
    commitAfterLeaseRelease: false,
    divergedHookUsed: false
  }

  action init = { s' = initState(NoBug) }
  action initFixed = init

  // 8 Adversarial Red-Team Negative Control Initializers
  action initBugEagerCasOnLibOnly     = { s' = initState(BugEagerCasOnLibOnly) }
  action initBugCacheFfiIncludeModule = { s' = initState(BugCacheFfiIncludeModule) }
  action initBugIgnoreCcConfigInKey   = { s' = initState(BugIgnoreCcConfigInKey) }
  action initBugIgnoreScmContentInKey = { s' = initState(BugIgnoreScmContentInKey) }
  action initBugEarlyLeaseRelease     = { s' = initState(BugEarlyLeaseRelease) }
  action initBugNonAtomicPairCommit   = { s' = initState(BugNonAtomicPairCommit) }
  action initBugCommitFfiModuleToCas  = { s' = initState(BugCommitFfiModuleToCas) }
  action initBugDivergedDuplicateHook = { s' = initState(BugDivergedDuplicateHook) }

  // Action 1: Library-only or NO-OP `:std/make` run MUST NOT eagerly load `:std/make/cas`!
  action runLibOnlyBuild: bool = all {
    not(s.exeBuildSeen),
    not(s.leaseActive),
    if (s.bug == BugEagerCasOnLibOnly) {
      s' = { ...s, casLoaded: true, eagerCasViolation: true }
    } else {
      s' = s
    }
  }

  // Action 2: Lazily acquire CAS + lease when an `exe:` target enters `compile-exe`.
  action beginExeBuild: bool = all {
    not(s.leaseActive),
    s.pendingJobs == 0,
    s' = {
      ...s,
      casLoaded: true,
      exeBuildSeen: true,
      leaseActive: true,
      divergedHookUsed: s.divergedHookUsed or (s.bug == BugDivergedDuplicateHook)
    }
  }

  // Action 3: Lookup module `m` in `exe-obj-cache` during `compile-executable-module/separate`.
  // C-FFI `#include`/`c-declare` modules bypass CAS fail-closed; pure Scheme modules match
  // exact `(modId, scmVer, ccVer)` and materialize atomically via APFS clonefile/hardlink.
  action lookupOrScheduleMod(w: int, m: int): bool = {
    val j = s.jobs.get(w)
    val ffiMod = isFfiIncludeMod(m)
    val curScm = s.scmEpoch.get(m)
    val curCc  = s.ccEpoch
    val curHdr = s.headerEpoch
    val bypass = ffiMod and (s.bug != BugCacheFfiIncludeModule)
    val matchingEntries =
      if (bypass) Set()
      else s.cas.filter(e =>
        e.modId == m and
        (if (s.bug == BugIgnoreScmContentInKey) true else e.scmVer == curScm) and
        (if (s.bug == BugIgnoreCcConfigInKey) true else e.ccVer == curCc)
      )
    all {
      s.leaseActive,
      not(j.busy),
      if (matchingEntries.size() > 0) {
        // Cache HIT: verify every matching entry is genuinely fresh & pair-complete!
        val anyStale = matchingEntries.exists(e =>
          e.scmVer != curScm or e.ccVer != curCc or (ffiMod and e.headerVer != curHdr)
        )
        val anyTorn = matchingEntries.exists(e => not(e.pairComplete))
        s' = {
          ...s,
          staleHit: s.staleHit or anyStale,
          tornHit: s.tornHit or anyTorn
        }
      } else {
        // Cache MISS or C-FFI bypass: schedule deferred `compile-and-commit-obj` job on worker `w`
        s' = {
          ...s,
          pendingJobs: s.pendingJobs + 1,
          jobs: s.jobs.set(w, {
            busy: true,
            modId: m,
            scmVer: curScm,
            ccVer: curCc,
            headerVer: curHdr
          })
        }
      }
    }
  }

  // Action 4: Deferred worker finishes `gsc -c` + `clang -c` and commits `.c + .o` to CAS.
  action finishAndCommitMod(w: int): bool = {
    val j = s.jobs.get(w)
    val ffiMod = isFfiIncludeMod(j.modId)
    val shouldCommit =
      (not(ffiMod)) or
      (s.bug == BugCacheFfiIncludeModule) or
      (s.bug == BugCommitFfiModuleToCas)
    val newEntry: CasEntry = {
      modId: j.modId,
      scmVer: j.scmVer,
      ccVer: j.ccVer,
      headerVer: j.headerVer,
      pairComplete: s.bug != BugNonAtomicPairCommit
    }
    all {
      j.busy,
      s.pendingJobs > 0,
      s' = {
        ...s,
        pendingJobs: s.pendingJobs - 1,
        jobs: s.jobs.set(w, idleJob),
        cas: if (shouldCommit) s.cas.union(Set(newEntry)) else s.cas,
        commitAfterLeaseRelease: s.commitAfterLeaseRelease or (shouldCommit and not(s.leaseActive))
      }
    }
  }

  // Action 5: Release `CasLease` in `make`'s `unwind-protect` AFTER `(execute-pending-compile-jobs!)` drains.
  action releaseExeCasLease: bool = all {
    s.leaseActive,
    (s.pendingJobs == 0) or (s.bug == BugEarlyLeaseRelease),
    s' = { ...s, leaseActive: false }
  }

  // Action 6: External edits between/across builds (C header, CC flags, or module `.scm` content).
  action editExternalHeader: bool = all {
    not(s.leaseActive),
    s.pendingJobs == 0,
    s.headerEpoch == 0,
    s' = { ...s, headerEpoch: 1 }
  }

  action editCcConfig: bool = all {
    not(s.leaseActive),
    s.pendingJobs == 0,
    s.ccEpoch == 0,
    s' = { ...s, ccEpoch: 1 }
  }

  action editScm(m: int): bool = all {
    not(s.leaseActive),
    s.pendingJobs == 0,
    s.scmEpoch.get(m) == 0,
    s' = { ...s, scmEpoch: s.scmEpoch.set(m, 1) }
  }

  action step = any {
    runLibOnlyBuild,
    beginExeBuild,
    nondet w = WORKERS.oneOf()
    nondet m = MODS.oneOf()
    lookupOrScheduleMod(w, m),
    nondet w = WORKERS.oneOf()
    finishAndCommitMod(w),
    releaseExeCasLease,
    editExternalHeader,
    editCcConfig,
    nondet m = MODS.oneOf()
    editScm(m),
  }

  // ---- Positive Safety Invariants ----

  // 1. Zero eager CAS loading on library-only / NO-OP `:std/make` invocations
  val inv_LazyCasZeroStartupOnLibOnly: bool =
    not(s.eagerCasViolation) and (s.exeBuildSeen or not(s.casLoaded))

  // 2. Zero stale hits across `.scm` content edits, `CC`/`CFLAGS` changes, or external `.h` header edits
  val inv_ZeroStaleOrTornExeObjHit: bool =
    not(s.staleHit) and not(s.tornHit)

  // 3. C-FFI `#include`/`c-declare` modules NEVER enter CAS (fail-closed header safety)
  val inv_NoFfiIncludeModuleInCas: bool =
    s.cas.forall(e => not(isFfiIncludeMod(e.modId)) and e.pairComplete)

  // 4. Scoped `CasLease` remains held across ALL deferred `compile-and-commit-obj` jobs
  val inv_LeaseHeldAcrossDeferredCompileJobs: bool =
    not(s.commitAfterLeaseRelease) and ((s.pendingJobs == 0) or s.leaseActive)

  // 5. Single canonical CAS exe-obj hook (no diverged duplicate in `compiler-graph.ss`)
  val inv_SingleSourceExeObjCasHook: bool =
    not(s.divergedHookUsed)

  val safe: bool = and {
    inv_LazyCasZeroStartupOnLibOnly,
    inv_ZeroStaleOrTornExeObjHit,
    inv_NoFfiIncludeModuleInCas,
    inv_LeaseHeldAcrossDeferredCompileJobs,
    inv_SingleSourceExeObjCasHook
  }
}
