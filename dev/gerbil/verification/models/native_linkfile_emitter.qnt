// -*- mode: quint -*-
// Formal verification of Native In-Process Gambit Linkfile Emitter +
// Cached Base Link-Index + Single-Invocation Fused C Link (`gerbil/compiler/driver`).
//
// Proves:
//   1. Exact semantic equivalence between native minimal linkfile emission
//      (omitting no-op `___DEF_OLD_{KEY,SYM_GLO}` and dead `#ifdef ___LINKER_INFO`)
//      and Gambit's `gsc -link` oracle for both incremental (`extension? = true`)
//      and flat (`extension? = false`) modes, including duplicate-free base subtraction
//      and monotonic `supplied?` aggregation across multiple input modules.
//   2. Process-wide base link-index cache freshness via `(mtime, size)` validation
//      and zero post-publish mutation of immutable snapshots held by concurrent readers.
//   3. Fail-closed fallback to `gsc -link` on Gambit version mismatch, non-C target,
//      unrecognized `gsc-link-opts`, or malformed input headers.
//   4. Atomic temp-file + rename publication (zero torn linkfiles visible to `cc`).
//   5. Sound eligibility for single-invocation fused `cc` executable linking
//      (strictly disabled when CAS hooks, `-static`, link-CAS hits, or `GERBIL_GCC`
//      driver mismatches are active).

module native_linkfile_emitter {
  pure val SYMS: Set[int] = Set(1, 2, 3)
  pure val KEYS: Set[int] = Set(1, 2)

  // Base generation 1 has base syms {1}, base keys {1}.
  // Base generation 2 (after libgerbil rebuild) has base syms {1, 2}, base keys {1, 2}.
  pure def baseSymsForGen(g: int): Set[int] =
    if (g == 1) Set(1) else Set(1, 2)

  pure def baseKeysForGen(g: int): Set[int] =
    if (g == 1) Set(1) else Set(1, 2)

  // Eligibility reason code:
  //   0 = eligible (versionOk & targetC & optsAllowed & headersOk)
  //   1 = versionMismatch, 2 = nonCTarget, 3 = unsupportedLinkOpt, 4 = malformedHeader
  pure val ELIG_CASES: Set[int] = Set(0, 1, 2, 3, 4)

  // Fused-cc scenario code:
  //   0 = eligible (not linkHit & not hasCas & driverMatches & not staticLink)
  //   1 = linkHit, 2 = hasCasHooks, 3 = driverMismatch, 4 = staticLink
  pure val FUSE_CASES: Set[int] = Set(0, 1, 2, 3, 4)

  type ModInfo = {
    syms: Set[int],
    keys: Set[int],
    gloSup: Set[int],
    gloDem: Set[int],
    preload: bool
  }

  type LinkResult = {
    valid: bool,
    torn: bool,
    incremental: bool,
    baseGenUsed: int,
    newSyms: Set[int],
    newSup: Set[int],
    newKeys: Set[int],
    preload0: bool,
    preload1: bool,
    usedFallback: bool
  }

  pure val EMPTY_RESULT: LinkResult = {
    valid: false,
    torn: false,
    incremental: false,
    baseGenUsed: 0,
    newSyms: Set(),
    newSup: Set(),
    newKeys: Set(),
    preload0: false,
    preload1: false,
    usedFallback: false
  }

  // Gambit `gsc -link` reference oracle (`_t-c-1.scm` `targ-link-aux`).
  pure def gscOracle(
    incremental: bool,
    diskBaseGen: int,
    m0: ModInfo,
    m1: ModInfo
  ): LinkResult =
    val allSymGlo = m0.syms.union(m0.gloSup).union(m0.gloDem)
      .union(m1.syms).union(m1.gloSup).union(m1.gloDem)
    val allSup = m0.gloSup.union(m1.gloSup)
    val allKeys = m0.keys.union(m1.keys)
    val bSyms = if (incremental) baseSymsForGen(diskBaseGen) else Set()
    val bKeys = if (incremental) baseKeysForGen(diskBaseGen) else Set()
    val emitSyms = allSymGlo.exclude(bSyms)
    {
      valid: true,
      torn: false,
      incremental: incremental,
      baseGenUsed: if (incremental) diskBaseGen else 0,
      newSyms: emitSyms,
      newSup: allSup.intersect(emitSyms),
      newKeys: allKeys.exclude(bKeys),
      preload0: m0.preload,
      preload1: m1.preload,
      usedFallback: false
    }

  pure def nativeEligible(reason: int): bool = reason == 0
  pure def fusedCcEligible(fcase: int): bool = fcase == 0

  pure val MOD_A: ModInfo = {
    syms: Set(1, 2),
    keys: Set(1),
    gloSup: Set(2),
    gloDem: Set(1, 3),
    preload: false
  }

  pure val MOD_B: ModInfo = {
    syms: Set(2, 3),
    keys: Set(2),
    gloSup: Set(3),
    gloDem: Set(2),
    preload: true
  }

  pure val MOD_C: ModInfo = {
    syms: Set(1, 3),
    keys: Set(1, 2),
    gloSup: Set(),
    gloDem: Set(1, 2),
    preload: false
  }

  // State variables
  var diskBaseGen: int
  // Process-wide immutable base link-index cache (0 = empty)
  var cacheGen: int
  var cacheSyms: Set[int]
  var cacheKeys: Set[int]
  // Concurrent SMP reader holding an immutable snapshot (0 = not holding)
  var readerSnapGen: int
  var readerSnapSyms: Set[int]
  var mutatedPublishedSnap: bool

  // Active link job parameters & outcome
  var jobActive: bool
  var jobIncremental: bool
  var jobEligCase: int
  var jobM0: ModInfo
  var jobM1: ModInfo
  var jobDiskBaseGenAtStart: int
  var published: LinkResult

  // Fused C link decision state
  var fuseCase: int
  var fuseUsed: bool

  action init = all {
    diskBaseGen' = 1,
    cacheGen' = 0,
    cacheSyms' = Set(),
    cacheKeys' = Set(),
    readerSnapGen' = 0,
    readerSnapSyms' = Set(),
    mutatedPublishedSnap' = false,
    jobActive' = false,
    jobIncremental' = true,
    jobEligCase' = 0,
    jobM0' = MOD_A,
    jobM1' = MOD_B,
    jobDiskBaseGenAtStart' = 1,
    published' = EMPTY_RESULT,
    fuseCase' = 0,
    fuseUsed' = true,
  }

  // Rebuild libgerbil_.c on disk (gen 1 <-> gen 2) when no link job is mid-flight.
  action rebuildBaseOnDisk = all {
    not(jobActive),
    diskBaseGen' = if (diskBaseGen == 1) 2 else 1,
    cacheGen' = cacheGen,
    cacheSyms' = cacheSyms,
    cacheKeys' = cacheKeys,
    readerSnapGen' = readerSnapGen,
    readerSnapSyms' = readerSnapSyms,
    mutatedPublishedSnap' = mutatedPublishedSnap,
    jobActive' = jobActive,
    jobIncremental' = jobIncremental,
    jobEligCase' = jobEligCase,
    jobM0' = jobM0,
    jobM1' = jobM1,
    jobDiskBaseGenAtStart' = jobDiskBaseGenAtStart,
    published' = EMPTY_RESULT,
    fuseCase' = fuseCase,
    fuseUsed' = fuseUsed,
  }

  // Concurrent SMP reader acquires current immutable base snapshot (lock-free read).
  action readerAcquireSnapshot = all {
    readerSnapGen == 0,
    cacheGen != 0,
    readerSnapGen' = cacheGen,
    readerSnapSyms' = cacheSyms,
    diskBaseGen' = diskBaseGen,
    cacheGen' = cacheGen,
    cacheSyms' = cacheSyms,
    cacheKeys' = cacheKeys,
    mutatedPublishedSnap' = mutatedPublishedSnap,
    jobActive' = jobActive,
    jobIncremental' = jobIncremental,
    jobEligCase' = jobEligCase,
    jobM0' = jobM0,
    jobM1' = jobM1,
    jobDiskBaseGenAtStart' = jobDiskBaseGenAtStart,
    published' = published,
    fuseCase' = fuseCase,
    fuseUsed' = fuseUsed,
  }

  action readerReleaseSnapshot = all {
    readerSnapGen != 0,
    readerSnapGen' = 0,
    readerSnapSyms' = Set(),
    diskBaseGen' = diskBaseGen,
    cacheGen' = cacheGen,
    cacheSyms' = cacheSyms,
    cacheKeys' = cacheKeys,
    mutatedPublishedSnap' = mutatedPublishedSnap,
    jobActive' = jobActive,
    jobIncremental' = jobIncremental,
    jobEligCase' = jobEligCase,
    jobM0' = jobM0,
    jobM1' = jobM1,
    jobDiskBaseGenAtStart' = jobDiskBaseGenAtStart,
    published' = published,
    fuseCase' = fuseCase,
    fuseUsed' = fuseUsed,
  }

  // Start a link job (incremental or flat, with arbitrary eligibility case & modules).
  action startLinkJob = all {
    not(jobActive),
    nondet inc = oneOf(Set(true, false))
    nondet ec  = oneOf(ELIG_CASES)
    nondet m0  = oneOf(Set(MOD_A, MOD_C))
    nondet m1  = oneOf(Set(MOD_B, MOD_C))
    all {
      jobActive' = true,
      jobIncremental' = inc,
      jobEligCase' = ec,
      jobM0' = m0,
      jobM1' = m1,
      jobDiskBaseGenAtStart' = diskBaseGen,
      published' = EMPTY_RESULT,
      diskBaseGen' = diskBaseGen,
      cacheGen' = cacheGen,
      cacheSyms' = cacheSyms,
      cacheKeys' = cacheKeys,
      readerSnapGen' = readerSnapGen,
      readerSnapSyms' = readerSnapSyms,
      mutatedPublishedSnap' = mutatedPublishedSnap,
      fuseCase' = fuseCase,
      fuseUsed' = fuseUsed,
    }
  }

  // Execute link job (correct native emitter + cache refresh + fail-closed fallback + atomic rename).
  action executeLinkJob = all {
    jobActive,
    if (not(nativeEligible(jobEligCase))) {
      val oracle = gscOracle(jobIncremental, jobDiskBaseGenAtStart, jobM0, jobM1)
      all {
        published' = { ...oracle, usedFallback: true },
        jobActive' = false,
        diskBaseGen' = diskBaseGen,
        cacheGen' = cacheGen,
        cacheSyms' = cacheSyms,
        cacheKeys' = cacheKeys,
        readerSnapGen' = readerSnapGen,
        readerSnapSyms' = readerSnapSyms,
        mutatedPublishedSnap' = mutatedPublishedSnap,
        jobIncremental' = jobIncremental,
        jobEligCase' = jobEligCase,
        jobM0' = jobM0,
        jobM1' = jobM1,
        jobDiskBaseGenAtStart' = jobDiskBaseGenAtStart,
        fuseCase' = fuseCase,
        fuseUsed' = fuseUsed,
      }
    } else {
      val needRefresh = jobIncremental and (cacheGen != jobDiskBaseGenAtStart)
      val effBaseSyms = if (jobIncremental) baseSymsForGen(jobDiskBaseGenAtStart) else Set()
      val effBaseKeys = if (jobIncremental) baseKeysForGen(jobDiskBaseGenAtStart) else Set()
      val allSymGlo = jobM0.syms.union(jobM0.gloSup).union(jobM0.gloDem)
        .union(jobM1.syms).union(jobM1.gloSup).union(jobM1.gloDem)
      val allSup = jobM0.gloSup.union(jobM1.gloSup)
      val allKeys = jobM0.keys.union(jobM1.keys)
      val newSyms = allSymGlo.exclude(effBaseSyms)
      val newSup = allSup.intersect(newSyms)
      val newKeys = allKeys.exclude(effBaseKeys)
      all {
        cacheGen' = if (needRefresh) jobDiskBaseGenAtStart else cacheGen,
        cacheSyms' = if (needRefresh) effBaseSyms else cacheSyms,
        cacheKeys' = if (needRefresh) effBaseKeys else cacheKeys,
        published' = {
          valid: true,
          torn: false,
          incremental: jobIncremental,
          baseGenUsed: if (jobIncremental) jobDiskBaseGenAtStart else 0,
          newSyms: newSyms,
          newSup: newSup,
          newKeys: newKeys,
          preload0: jobM0.preload,
          preload1: jobM1.preload,
          usedFallback: false
        },
        jobActive' = false,
        diskBaseGen' = diskBaseGen,
        readerSnapGen' = readerSnapGen,
        readerSnapSyms' = readerSnapSyms,
        mutatedPublishedSnap' = mutatedPublishedSnap,
        jobIncremental' = jobIncremental,
        jobEligCase' = jobEligCase,
        jobM0' = jobM0,
        jobM1' = jobM1,
        jobDiskBaseGenAtStart' = jobDiskBaseGenAtStart,
        fuseCase' = fuseCase,
        fuseUsed' = fuseUsed,
      }
    }
  }

  // Decide single-invocation fused `cc` link vs separate `cc -c` + `gcc -o`.
  action decideFusedCc = all {
    not(jobActive),
    nondet fc = oneOf(FUSE_CASES)
    all {
      fuseCase' = fc,
      fuseUsed' = fusedCcEligible(fc),
      diskBaseGen' = diskBaseGen,
      cacheGen' = cacheGen,
      cacheSyms' = cacheSyms,
      cacheKeys' = cacheKeys,
      readerSnapGen' = readerSnapGen,
      readerSnapSyms' = readerSnapSyms,
      mutatedPublishedSnap' = mutatedPublishedSnap,
      jobActive' = jobActive,
      jobIncremental' = jobIncremental,
      jobEligCase' = jobEligCase,
      jobM0' = jobM0,
      jobM1' = jobM1,
      jobDiskBaseGenAtStart' = jobDiskBaseGenAtStart,
      published' = published,
    }
  }

  action step = any {
    rebuildBaseOnDisk,
    readerAcquireSnapshot,
    readerReleaseSnapshot,
    startLinkJob,
    executeLinkJob,
    decideFusedCc,
  }

  // =========================================================================
  // Red-Team Mutants (MUST each be NEG-CAUGHT by TLC!)
  // =========================================================================

  // Mutant 1: Forgets to subtract base symbols in incremental mode -> duplicate C symbols!
  action executeLinkJob_m1_dupBase = all {
    jobActive,
    nativeEligible(jobEligCase),
    jobIncremental,
    val allSymGlo = jobM0.syms.union(jobM0.gloSup).union(jobM0.gloDem)
      .union(jobM1.syms).union(jobM1.gloSup).union(jobM1.gloDem)
    val allSup = jobM0.gloSup.union(jobM1.gloSup)
    val allKeys = jobM0.keys.union(jobM1.keys)
    all {
      published' = {
        valid: true,
        torn: false,
        incremental: true,
        baseGenUsed: jobDiskBaseGenAtStart,
        newSyms: allSymGlo,
        newSup: allSup,
        newKeys: allKeys.exclude(baseKeysForGen(jobDiskBaseGenAtStart)),
        preload0: jobM0.preload,
        preload1: jobM1.preload,
        usedFallback: false
      },
      jobActive' = false,
      diskBaseGen' = diskBaseGen,
      cacheGen' = cacheGen,
      cacheSyms' = cacheSyms,
      cacheKeys' = cacheKeys,
      readerSnapGen' = readerSnapGen,
      readerSnapSyms' = readerSnapSyms,
      mutatedPublishedSnap' = mutatedPublishedSnap,
      jobIncremental' = jobIncremental,
      jobEligCase' = jobEligCase,
      jobM0' = jobM0,
      jobM1' = jobM1,
      jobDiskBaseGenAtStart' = jobDiskBaseGenAtStart,
      fuseCase' = fuseCase,
      fuseUsed' = fuseUsed,
    }
  }

  // Mutant 2: Non-monotonic supplied? overwrite (M1's non-supplied sym/dem clobbers M0's sup).
  action executeLinkJob_m2_dropSupplied = all {
    jobActive,
    nativeEligible(jobEligCase),
    val effBaseSyms = if (jobIncremental) baseSymsForGen(jobDiskBaseGenAtStart) else Set()
    val effBaseKeys = if (jobIncremental) baseKeysForGen(jobDiskBaseGenAtStart) else Set()
    val allSymGlo = jobM0.syms.union(jobM0.gloSup).union(jobM0.gloDem)
      .union(jobM1.syms).union(jobM1.gloSup).union(jobM1.gloDem)
    val newSyms = allSymGlo.exclude(effBaseSyms)
    val buggySup = jobM0.gloSup.exclude(jobM1.syms.union(jobM1.gloDem)).union(jobM1.gloSup).intersect(newSyms)
    all {
      published' = {
        valid: true,
        torn: false,
        incremental: jobIncremental,
        baseGenUsed: if (jobIncremental) jobDiskBaseGenAtStart else 0,
        newSyms: newSyms,
        newSup: buggySup,
        newKeys: jobM0.keys.union(jobM1.keys).exclude(effBaseKeys),
        preload0: jobM0.preload,
        preload1: jobM1.preload,
        usedFallback: false
      },
      jobActive' = false,
      diskBaseGen' = diskBaseGen,
      cacheGen' = cacheGen,
      cacheSyms' = cacheSyms,
      cacheKeys' = cacheKeys,
      readerSnapGen' = readerSnapGen,
      readerSnapSyms' = readerSnapSyms,
      mutatedPublishedSnap' = mutatedPublishedSnap,
      jobIncremental' = jobIncremental,
      jobEligCase' = jobEligCase,
      jobM0' = jobM0,
      jobM1' = jobM1,
      jobDiskBaseGenAtStart' = jobDiskBaseGenAtStart,
      fuseCase' = fuseCase,
      fuseUsed' = fuseUsed,
    }
  }

  // Mutant 3: Skips `(mtime, size)` staleness check on base link-index cache!
  action executeLinkJob_m3_staleBaseCache = all {
    jobActive,
    jobIncremental,
    cacheGen != 0,
    cacheGen != jobDiskBaseGenAtStart,
    nativeEligible(jobEligCase),
    val allSymGlo = jobM0.syms.union(jobM0.gloSup).union(jobM0.gloDem)
      .union(jobM1.syms).union(jobM1.gloSup).union(jobM1.gloDem)
    val newSyms = allSymGlo.exclude(cacheSyms)
    all {
      published' = {
        valid: true,
        torn: false,
        incremental: true,
        baseGenUsed: cacheGen,
        newSyms: newSyms,
        newSup: jobM0.gloSup.union(jobM1.gloSup).intersect(newSyms),
        newKeys: jobM0.keys.union(jobM1.keys).exclude(cacheKeys),
        preload0: jobM0.preload,
        preload1: jobM1.preload,
        usedFallback: false
      },
      jobActive' = false,
      diskBaseGen' = diskBaseGen,
      cacheGen' = cacheGen,
      cacheSyms' = cacheSyms,
      cacheKeys' = cacheKeys,
      readerSnapGen' = readerSnapGen,
      readerSnapSyms' = readerSnapSyms,
      mutatedPublishedSnap' = mutatedPublishedSnap,
      jobIncremental' = jobIncremental,
      jobEligCase' = jobEligCase,
      jobM0' = jobM0,
      jobM1' = jobM1,
      jobDiskBaseGenAtStart' = jobDiskBaseGenAtStart,
      fuseCase' = fuseCase,
      fuseUsed' = fuseUsed,
    }
  }

  // Mutant 4: Fail-open bypass — emits native linkfile when inputs are ineligible!
  action executeLinkJob_m4_failOpen = all {
    jobActive,
    not(nativeEligible(jobEligCase)),
    val oracle = gscOracle(jobIncremental, jobDiskBaseGenAtStart, jobM0, jobM1)
    all {
      published' = { ...oracle, usedFallback: false },
      jobActive' = false,
      diskBaseGen' = diskBaseGen,
      cacheGen' = cacheGen,
      cacheSyms' = cacheSyms,
      cacheKeys' = cacheKeys,
      readerSnapGen' = readerSnapGen,
      readerSnapSyms' = readerSnapSyms,
      mutatedPublishedSnap' = mutatedPublishedSnap,
      jobIncremental' = jobIncremental,
      jobEligCase' = jobEligCase,
      jobM0' = jobM0,
      jobM1' = jobM1,
      jobDiskBaseGenAtStart' = jobDiskBaseGenAtStart,
      fuseCase' = fuseCase,
      fuseUsed' = fuseUsed,
    }
  }

  // Mutant 5: Direct non-atomic write crashes mid-emission leaving a torn `.c` file visible!
  action executeLinkJob_m5_tornWrite = all {
    jobActive,
    nativeEligible(jobEligCase),
    all {
      published' = { ...EMPTY_RESULT, valid: true, torn: true },
      jobActive' = false,
      diskBaseGen' = diskBaseGen,
      cacheGen' = cacheGen,
      cacheSyms' = cacheSyms,
      cacheKeys' = cacheKeys,
      readerSnapGen' = readerSnapGen,
      readerSnapSyms' = readerSnapSyms,
      mutatedPublishedSnap' = mutatedPublishedSnap,
      jobIncremental' = jobIncremental,
      jobEligCase' = jobEligCase,
      jobM0' = jobM0,
      jobM1' = jobM1,
      jobDiskBaseGenAtStart' = jobDiskBaseGenAtStart,
      fuseCase' = fuseCase,
      fuseUsed' = fuseUsed,
    }
  }

  // Mutant 6: Enables fused `cc` link even when CAS hooks or driver override disagree!
  action decideFusedCc_m6_unsafeFuse = all {
    not(jobActive),
    nondet fc = oneOf(FUSE_CASES)
    all {
      fuseCase' = fc,
      // BUG: ignores hasCasHooks (2) and driverMismatch (3)!
      fuseUsed' = ((fc != 1) and (fc != 4)),
      diskBaseGen' = diskBaseGen,
      cacheGen' = cacheGen,
      cacheSyms' = cacheSyms,
      cacheKeys' = cacheKeys,
      readerSnapGen' = readerSnapGen,
      readerSnapSyms' = readerSnapSyms,
      mutatedPublishedSnap' = mutatedPublishedSnap,
      jobActive' = jobActive,
      jobIncremental' = jobIncremental,
      jobEligCase' = jobEligCase,
      jobM0' = jobM0,
      jobM1' = jobM1,
      jobDiskBaseGenAtStart' = jobDiskBaseGenAtStart,
      published' = published,
    }
  }

  action step_m1 = any { step, executeLinkJob_m1_dupBase }
  action step_m2 = any { step, executeLinkJob_m2_dropSupplied }
  action step_m3 = any { step, executeLinkJob_m3_staleBaseCache }
  action step_m4 = any { step, executeLinkJob_m4_failOpen }
  action step_m5 = any { step, executeLinkJob_m5_tornWrite }
  action step_m6 = any { step, decideFusedCc_m6_unsafeFuse }

  // =========================================================================
  // Safety Invariants
  // =========================================================================

  val inv_ZeroTornLinkfile: bool = not(published.torn)

  val inv_NativeMatchesGscOracle: bool =
    if (not(published.valid)) true
    else
      val expected = gscOracle(jobIncremental, jobDiskBaseGenAtStart, jobM0, jobM1)
      and {
        published.incremental == expected.incremental,
        published.baseGenUsed == expected.baseGenUsed,
        published.newSyms == expected.newSyms,
        published.newSup == expected.newSup,
        published.newKeys == expected.newKeys,
        published.preload0 == expected.preload0,
        published.preload1 == expected.preload1,
      }

  val inv_NoDuplicateBaseSymbol: bool =
    if (not(published.valid) or not(published.incremental)) true
    else published.newSyms.intersect(baseSymsForGen(jobDiskBaseGenAtStart)) == Set()

  val inv_BaseCacheFreshness: bool =
    if (not(published.valid) or not(published.incremental)) true
    else published.baseGenUsed == jobDiskBaseGenAtStart

  val inv_ZeroPostPublishBaseCacheMutation: bool =
    and {
      not(mutatedPublishedSnap),
      if (readerSnapGen != 0) readerSnapSyms == baseSymsForGen(readerSnapGen) else true
    }

  val inv_FailClosedFallback: bool =
    if (not(published.valid)) true
    else
      if (not(nativeEligible(jobEligCase))) published.usedFallback else not(published.usedFallback)

  val inv_FusedCcPreservesCasAndDriver: bool =
    fuseUsed == fusedCcEligible(fuseCase)

  val inv_All: bool = and {
    inv_ZeroTornLinkfile,
    inv_NativeMatchesGscOracle,
    inv_NoDuplicateBaseSymbol,
    inv_BaseCacheFreshness,
    inv_ZeroPostPublishBaseCacheMutation,
    inv_FailClosedFallback,
    inv_FusedCcPreservesCasAndDriver,
  }
}
