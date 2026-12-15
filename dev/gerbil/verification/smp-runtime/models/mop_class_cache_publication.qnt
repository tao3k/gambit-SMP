// SPDX-License-Identifier: Apache-2.0 AND LGPL-2.1-or-later
//
// Parameterized Quint/TLC model of Gerbil Runtime MOP & Interface SMP
// atomic publication (`src/gerbil/runtime/mop.ss`, `src/gerbil/runtime/interface.ss`).
//
// Parameterized by `const N_READERS: int` and `const N_WRITERS: int`
// (zero hardcoded host core counts; instantiated across ci4, host
// GERBIL_BUILD_CORES, and 2x sim by `etc/verify-smp-models.py`).
//
// Proves:
//   - Zero lost updates on `class-type-properties` (slot 9): serialized under
//     `__class-type-properties-lock` with persistent copy-on-write alist updates.
//   - Zero torn in-place list or method-table reads: both `class-type-properties`
//     and `class-type-methods` use copy-on-write snapshot publication with C23
//     release/acquire ordering (never mutating a published table in place).
//   - Zero ARM64 uninitialized payload observation (`propsVisibleVer == propsVer`).
//   - Zero stale sealed-without-specializer hazard: `seal-class!` sets
//     `class-type-flag-sealed` only while `specializer` is installed under
//     `__class-type-specializer-lock`, and `flush-caches!` unseals before clearing.
//   - Zero stale specializer or interface-prototype/negative-cache publication:
//     `bind-method!` bumps monotonic `__mop-method-epoch-cell` under
//     `__class-type-specializer-lock -> __class-type-interface-lock`, and both
//     `specialize-class` and `do-create-prototype` reject & retry stale candidates
//     whose snapshot epoch no longer matches `__mop-method-epoch`.
//   - Weak-fair completion of all readers and writers (`eventually(allDone)`).
//
// Negative controls (TLC must falsify `safe`):
//   - `initBug_UnlockedFieldListLostUpdate`   : unlocked properties write -> lost update!
//   - `initBug_InPlaceSetCdrTornRead`         : in-place `set-cdr!` on live alist -> torn read!
//   - `initBug_RelaxedPublishArm64Uninit`     : relaxed store -> ARM64 uninit payload read!
//   - `initBug_SealBeforeSpecializer`         : sets sealed bit before specializer -> sealed `#f`!
//   - `initBug_InPlaceMethodTableMutation`    : mutates published `class-type-methods` in-place
//                                               while lock-free reader scans -> torn method read!
//   - `initBug_StaleSpecializerPublish`       : `specialize-class` omits epoch check -> publishes
//                                               stale specializer after `bind-method!` flush!
//   - `initBug_StaleInterfacePrototypeCache`  : `do-create-prototype` omits epoch check -> installs
//                                               stale prototype / `#!void` cache after rebind!

module mop_class_cache_publication {
  const N_READERS: int
  const N_WRITERS: int

  type State = {
    // class::t slot 9 (`properties`) persistent copy-on-write state
    propsLockHeld: bool,
    propsVer: int,
    propsVisibleVer: int,
    expectedUpdates: int,
    appliedUpdates: int,
    // class::t slot 11 (`methods`), monotonic `__mop-method-epoch`, slot 12 (`specializer`),
    // slot 13 (`interface`), and slot 3 (`flags` sealed bit).
    // Note: keep methodVer/methodEpoch bounded by writer count (<= N_WRITERS + 1)
    // so TLC state space stays compact across ci4 and host(12c).
    methodVer: int,
    methodEpoch: int,
    specPublished: bool,
    specVer: int,              // methodVer reflected in installed specializer (0 if #f)
    ifaceCached: bool,
    ifaceVer: int,             // methodVer reflected in installed interface prototype (0 if none)
    sealedFlag: bool,
    // Reader states (sum == N_READERS)
    rIdle: int,
    rTraversingProps: int,     // lock-free reader walking props & methods snapshots
    rCheckingSealed: int,      // reader observed sealedFlag==true, checking specializer
    rComputingSpec: int,       // reader executing ___specialize-class outside lock
    rSpecSnapEpoch: int,       // minimum snapshot epoch held by in-flight rComputingSpec
    rComputingIface: int,      // reader executing do-create-prototype outside lock
    rIfaceSnapEpoch: int,      // minimum snapshot epoch held by in-flight rComputingIface
    rDone: int,
    // Writer states (sum == N_WRITERS)
    wIdle: int,
    wHoldingPropsLock: int,
    wUnlockedStaleSnap: int,
    wUnlockedSnapVer: int,
    wSealing: int,
    wDone: int,
    // Fault witnesses
    lostPropUpdate: bool,
    tornInplaceRead: bool,
    tornMethodRead: bool,
    uninitArm64Read: bool,
    sealedWithoutSpec: bool,
    staleSpecPublished: bool,
    staleIfaceCached: bool,
    // Fault-injection switches
    cfgUnlockedFieldList: bool,
    cfgInPlaceSetCdr: bool,
    cfgRelaxedPublish: bool,
    cfgSealBeforeSpec: bool,
    cfgInPlaceMethodMut: bool,
    cfgSkipSpecEpoch: bool,
    cfgSkipIfaceEpoch: bool,
  }

  var s: State

  pure def mkState(
    unlockedFieldList: bool,
    inPlaceSetCdr: bool,
    relaxedPublish: bool,
    sealBeforeSpec: bool,
    inPlaceMethodMut: bool,
    skipSpecEpoch: bool,
    skipIfaceEpoch: bool
  ): State = {
    propsLockHeld: false,
    propsVer: 1,
    propsVisibleVer: 1,
    expectedUpdates: 0,
    appliedUpdates: 0,
    methodVer: 1,
    methodEpoch: 1,
    specPublished: false,
    specVer: 0,
    ifaceCached: false,
    ifaceVer: 0,
    sealedFlag: false,
    rIdle: N_READERS,
    rTraversingProps: 0,
    rCheckingSealed: 0,
    rComputingSpec: 0,
    rSpecSnapEpoch: 0,
    rComputingIface: 0,
    rIfaceSnapEpoch: 0,
    rDone: 0,
    wIdle: N_WRITERS,
    wHoldingPropsLock: 0,
    wUnlockedStaleSnap: 0,
    wUnlockedSnapVer: 0,
    wSealing: 0,
    wDone: 0,
    lostPropUpdate: false,
    tornInplaceRead: false,
    tornMethodRead: false,
    uninitArm64Read: false,
    sealedWithoutSpec: false,
    staleSpecPublished: false,
    staleIfaceCached: false,
    cfgUnlockedFieldList: unlockedFieldList,
    cfgInPlaceSetCdr: inPlaceSetCdr,
    cfgRelaxedPublish: relaxedPublish,
    cfgSealBeforeSpec: sealBeforeSpec,
    cfgInPlaceMethodMut: inPlaceMethodMut,
    cfgSkipSpecEpoch: skipSpecEpoch,
    cfgSkipIfaceEpoch: skipIfaceEpoch,
  }

  action initFixed                            = s' = mkState(false, false, false, false, false, false, false)
  action initBug_UnlockedFieldListLostUpdate  = s' = mkState(true,  false, false, false, false, false, false)
  action initBug_InPlaceSetCdrTornRead        = s' = mkState(false, true,  false, false, false, false, false)
  action initBug_RelaxedPublishArm64Uninit    = s' = mkState(false, false, true,  false, false, false, false)
  action initBug_SealBeforeSpecializer        = s' = mkState(false, false, false, true,  false, false, false)
  action initBug_InPlaceMethodTableMutation   = s' = mkState(false, false, false, false, true,  false, false)
  action initBug_StaleSpecializerPublish      = s' = mkState(false, false, false, false, false, true,  false)
  action initBug_StaleInterfacePrototypeCache = s' = mkState(false, false, false, false, false, false, true)

  // Lock-free reader starts reading `class-type-properties` and `class-type-methods`.
  action readerReadPropsStart = all {
    s.rIdle > 0,
    val uninit = s.propsVer > s.propsVisibleVer
    s' = {
      ...s,
      rIdle: s.rIdle - 1,
      rTraversingProps: s.rTraversingProps + 1,
      uninitArm64Read: s.uninitArm64Read or uninit,
    },
  }

  // Reader finishes traversing properties/methods snapshot and checks sealed dispatch.
  action readerFinishProps = all {
    s.rTraversingProps > 0,
    if (s.sealedFlag)
      s' = {
        ...s,
        rTraversingProps: s.rTraversingProps - 1,
        rCheckingSealed: s.rCheckingSealed + 1,
      }
    else
      s' = {
        ...s,
        rTraversingProps: s.rTraversingProps - 1,
        rDone: s.rDone + 1,
      },
  }

  action readerCheckSealedSpec = all {
    s.rCheckingSealed > 0,
    val missingSpec = s.sealedFlag and not(s.specPublished)
    s' = {
      ...s,
      rCheckingSealed: s.rCheckingSealed - 1,
      rDone: s.rDone + 1,
      sealedWithoutSpec: s.sealedWithoutSpec or missingSpec,
    },
  }

  // Reader enters `specialize-class` miss path: snapshots `__mop-method-epoch`
  // before running `___specialize-class` outside `__class-type-specializer-lock`.
  action readerStartSpecialize = all {
    s.rIdle > 0,
    not(s.specPublished),
    s.rComputingSpec == 0,
    s' = {
      ...s,
      rIdle: s.rIdle - 1,
      rComputingSpec: 1,
      rSpecSnapEpoch: s.methodEpoch,
    },
  }

  // Reader acquires `__class-type-specializer-lock` and commits candidate only
  // if `epoch == __mop-method-epoch` (otherwise retries).
  action readerCommitSpecialize = all {
    s.rComputingSpec > 0,
    if (s.specPublished)
      // Another thread already published a fresh specializer
      s' = { ...s, rComputingSpec: 0, rSpecSnapEpoch: 0, rDone: s.rDone + 1 }
    else if (s.cfgSkipSpecEpoch or s.rSpecSnapEpoch == s.methodEpoch)
      val stale = s.rSpecSnapEpoch < s.methodVer
      s' = {
        ...s,
        rComputingSpec: 0,
        rSpecSnapEpoch: 0,
        rDone: s.rDone + 1,
        specPublished: true,
        specVer: s.rSpecSnapEpoch,
        staleSpecPublished: s.staleSpecPublished or stale,
      }
    else
      // Epoch changed concurrently: reject stale candidate and retry fresh
      s' = {
        ...s,
        rSpecSnapEpoch: s.methodEpoch,
      },
  }

  // Reader enters `do-create-prototype` miss path: snapshots `__mop-method-epoch`
  // before calling `specialize-class` and constructing prototype / `#!void`.
  action readerStartCreateProto = all {
    s.rIdle > 0,
    not(s.ifaceCached),
    s.rComputingIface == 0,
    s' = {
      ...s,
      rIdle: s.rIdle - 1,
      rComputingIface: 1,
      rIfaceSnapEpoch: s.methodEpoch,
    },
  }

  // Reader calls `__prototype-table-cache-if-epoch!` under `__class-type-interface-lock`.
  action readerCommitCreateProto = all {
    s.rComputingIface > 0,
    if (s.cfgSkipIfaceEpoch or s.rIfaceSnapEpoch == s.methodEpoch)
      val stale = s.rIfaceSnapEpoch < s.methodVer
      s' = {
        ...s,
        rComputingIface: 0,
        rIfaceSnapEpoch: 0,
        rDone: s.rDone + 1,
        ifaceCached: true,
        ifaceVer: s.rIfaceSnapEpoch,
        staleIfaceCached: s.staleIfaceCached or stale,
      }
    else
      // Epoch changed concurrently: reject stale prototype / `#!void` and retry fresh
      s' = {
        ...s,
        rIfaceSnapEpoch: s.methodEpoch,
      },
  }

  // Writer enters locked `class-type-properties-put!` or subclass registration.
  action writerAcquirePropsLock = all {
    s.wIdle > 0,
    not(s.propsLockHeld),
    s' = {
      ...s,
      wIdle: s.wIdle - 1,
      wHoldingPropsLock: s.wHoldingPropsLock + 1,
      propsLockHeld: true,
    },
  }

  action writerCommitPropsLocked = all {
    s.wHoldingPropsLock > 0,
    val nextVer = s.propsVer + 1
    val torn = s.cfgInPlaceSetCdr and (s.rTraversingProps > 0)
    val nextVis = if (s.cfgRelaxedPublish) s.propsVisibleVer else nextVer
    s' = {
      ...s,
      wHoldingPropsLock: s.wHoldingPropsLock - 1,
      wDone: s.wDone + 1,
      propsLockHeld: false,
      propsVer: nextVer,
      propsVisibleVer: nextVis,
      expectedUpdates: s.expectedUpdates + 1,
      appliedUpdates: s.appliedUpdates + 1,
      tornInplaceRead: s.tornInplaceRead or torn,
    },
  }

  // Buggy unlocked `class-type-field-list` path (ONLY under cfgUnlockedFieldList).
  action writerBugUnlockedReadProps = all {
    s.cfgUnlockedFieldList,
    s.wIdle > 0,
    s.wUnlockedStaleSnap == 0,
    s' = {
      ...s,
      wIdle: s.wIdle - 1,
      wUnlockedStaleSnap: 1,
      wUnlockedSnapVer: s.propsVer,
    },
  }

  action writerBugUnlockedWriteProps = all {
    s.wUnlockedStaleSnap > 0,
    val lost = s.propsVer != s.wUnlockedSnapVer
    val nextVer = s.wUnlockedSnapVer + 1
    s' = {
      ...s,
      wUnlockedStaleSnap: 0,
      wDone: s.wDone + 1,
      propsVer: nextVer,
      propsVisibleVer: nextVer,
      expectedUpdates: s.expectedUpdates + 1,
      appliedUpdates: if (lost) s.appliedUpdates else s.appliedUpdates + 1,
      lostPropUpdate: s.lostPropUpdate or lost,
    },
  }

  // Writer executes `seal-class!` (fixed: installs specializer then atomically sets
  // sealed flag under `__class-type-specializer-lock`; bug: sets sealed before spec).
  action writerStartSeal = all {
    s.wIdle > 0,
    not(s.sealedFlag),
    if (s.cfgSealBeforeSpec)
      s' = {
        ...s,
        wIdle: s.wIdle - 1,
        wSealing: s.wSealing + 1,
        sealedFlag: true,
      }
    else
      s' = {
        ...s,
        wIdle: s.wIdle - 1,
        wSealing: s.wSealing + 1,
        specPublished: true,
        specVer: s.methodVer,
      },
  }

  action writerFinishSeal = all {
    s.wSealing > 0,
    // Under fixed `seal-class!`, if a concurrent `bind-method!` flushed `specPublished`
    // while `wSealing` was in flight, retry specializing before setting `sealedFlag`.
    if (not(s.cfgSealBeforeSpec) and not(s.specPublished))
      s' = {
        ...s,
        specPublished: true,
        specVer: s.methodVer,
      }
    else
      s' = {
        ...s,
        wSealing: s.wSealing - 1,
        wDone: s.wDone + 1,
        specPublished: true,
        specVer: if (s.specPublished) s.specVer else s.methodVer,
        sealedFlag: true,
      },
  }

  // `bind-method!` with `rebind?: #t`: CoW-publishes new `class-type-methods`,
  // atomically bumps `__mop-method-epoch` under `specializer-lock -> interface-lock`,
  // unseals `flags`, and flushes `specializer` + `interface` tables.
  // Under `cfgInPlaceMethodMut`, mutating the live `symbolic-table` in place tears
  // any concurrent lock-free reader (`rTraversingProps > 0` or `rComputingSpec > 0`).
  action writerBindMethodRebind = all {
    s.wIdle > 0,
    val nextMethodVer = s.methodVer + 1
    val tornMethod = s.cfgInPlaceMethodMut and (s.rTraversingProps > 0 or s.rComputingSpec > 0)
    s' = {
      ...s,
      wIdle: s.wIdle - 1,
      wDone: s.wDone + 1,
      methodVer: nextMethodVer,
      methodEpoch: nextMethodVer,
      sealedFlag: false,
      specPublished: false,
      specVer: 0,
      ifaceCached: false,
      ifaceVer: 0,
      tornMethodRead: s.tornMethodRead or tornMethod,
    },
  }

  action arm64DrainStoreBuffer = all {
    s.propsVisibleVer < s.propsVer,
    s' = { ...s, propsVisibleVer: s.propsVer },
  }

  val allDone = (
    s.rDone == N_READERS
    and s.wDone == N_WRITERS
    and not(s.propsLockHeld)
    and s.propsVisibleVer == s.propsVer
  )

  action stutter = all {
    allDone,
    s' = s,
  }

  action step = any {
    readerReadPropsStart,
    readerFinishProps,
    readerCheckSealedSpec,
    readerStartSpecialize,
    readerCommitSpecialize,
    readerStartCreateProto,
    readerCommitCreateProto,
    writerAcquirePropsLock,
    writerCommitPropsLocked,
    writerBugUnlockedReadProps,
    writerBugUnlockedWriteProps,
    writerStartSeal,
    writerFinishSeal,
    writerBindMethodRebind,
    arm64DrainStoreBuffer,
    stutter,
  }

  val safe = and {
    not(s.lostPropUpdate),
    not(s.tornInplaceRead),
    not(s.tornMethodRead),
    not(s.uninitArm64Read),
    not(s.sealedWithoutSpec),
    not(s.staleSpecPublished),
    not(s.staleIfaceCached),
    s.appliedUpdates == s.expectedUpdates,
    s.propsVisibleVer == s.propsVer,
    // Sealed class always has a current specializer table
    not(s.sealedFlag and not(s.specPublished)),
    not(s.specPublished and s.specVer < s.methodVer),
    not(s.ifaceCached and s.ifaceVer < s.methodVer),
    // Lock exclusivity
    s.wHoldingPropsLock <= 1,
    s.propsLockHeld == (s.wHoldingPropsLock == 1),
    // Exact thread conservation
    (s.rIdle + s.rTraversingProps + s.rCheckingSealed + s.rComputingSpec + s.rComputingIface + s.rDone) == N_READERS,
    (s.wIdle + s.wHoldingPropsLock + s.wUnlockedStaleSnap + s.wSealing + s.wDone) == N_WRITERS,
  }

  temporal progress =
    always(allDone or enabled(step))
      and weakFair(step, Set(s)).implies(eventually(allDone))
}
