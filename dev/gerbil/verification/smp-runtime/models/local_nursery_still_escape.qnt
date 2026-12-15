// SPDX-License-Identifier: Apache-2.0 AND LGPL-2.1-or-later
//
// Parameterized Quint/TLC protocol-level model of Gambit's processor-local
// nursery compaction, young-still escape tracking, heap msection switching,
// write-barrier bypass caches, and global/RC root publication:
//   - `src/gambit/lib/_mem/heap-sections.inc` (`set_heap_msection`)
//   - `src/gambit/lib/_mem/allocation-limits.inc` (`bump_heap_section_for_demand`,
//     `___heap_rearm_after_collection`, `___heap_limit`, `___stack_limit`)
//   - `src/gambit/lib/_mem/global-bindings.inc` (`___store_global`)
//   - `src/gambit/lib/_mem/rc-allocation.inc` (`store_rc_root`)
//   - `src/gambit/lib/_mem/local-nursery.inc` (`try_local_movable_nursery_gc_ext`,
//     `local_mov_sweep_young_still`, `try_local_young_still_gc`)
//   - `src/gambit/lib/_mem/generational.inc` (`___gc_write_barrier_slow_val`,
//     `still_mark_dirty_slot`)
//
// Parameterized by `const N_SECTIONS: int` and `const N_STILL: int` (zero
// hardcoded core counts; instantiated across ci4, host, and 2x sim by
// `etc/verify-smp-models.py`).
//
// Proves:
//   - Zero Still & Movable Use-After-Free (`noUseAfterFree`):
//     (a) no young still object reachable from any active nursery section, prior
//         young nursery section, mature container, or global/RC root is ever
//         prematurely swept (`FREED`) by local nursery GC;
//     (b) no active-nursery movable object stored into a mature card is ever
//         silently relocated by local nursery GC due to a stale WB cache bypass.
//   - Universal Escape-Flag Monotonicity (`escapeMonotonicity`):
//     `local_young_escaped_ != 0` ALWAYS implies `local_still_escaped_ != 0`
//     (matching the `memory_state.h.in` cross-section escape invariant).
//   - Bounded Escaped-Tail Retention (`boundedEscapedRetention`): local
//     movable-only compactions while `localStillEscaped > 0` stay bounded
//     (`<= 8`), ensuring prompt yield to STW Minor GC.
//   - Weak-fair temporal liveness (`progress`): deadlock-free, and under weak
//     fairness of STW GC every unreachable young still object is eventually
//     reclaimed.
//
// Negative controls (TLC must falsify `safe`):
//   - `initBug_SwitchSkipsStillLatch`    : switching heap_msection (e.g.
//                                          `bump_heap_section_for_demand`) omits
//                                          `local_still_escaped_ = 1` -> still UAF!
//   - `initBug_GlobalSkipsStillLatch`    : `___store_global` / `store_rc_root`
//                                          sets `local_young_escaped_ = 1` without
//                                          `local_still_escaped_ = 1` -> breaks
//                                          escape monotonicity!
//   - `initBug_SwitchSkipsWbClear`       : switching heap_msection clears
//                                          `local_young_escaped_` without
//                                          clearing `wb_last_card_lo_`/`wb_young_lo_`
//                                          so a subsequent store of an active-section
//                                          movable object into a cached mature card
//                                          bypasses WB -> movable relocation UAF!
//   - `initBug_UnboundedLocalCompaction` : removes the `local_still_escaped_ < 9`
//                                          yield bound -> violates bounded
//                                          escaped-tail retention!

module local_nursery_still_escape {
  const N_SECTIONS: int
  const N_STILL: int

  pure val SECS: Set[int] = 1.to(N_SECTIONS)
  pure val STILLS: Set[int] = 1.to(N_STILL)

  // Still object lifecycle state:
  //   0 = UNALLOC
  //   1 = YOUNG_LIVE   (on young_still_objs_)
  //   2 = MATURE_LIVE  (promoted by STW GC onto still_objs)
  //   3 = FREED        (munmap/free'd)
  type State = {
    activeSec: int,
    secHasAlloc: int -> bool,
    // Each section s holds an optional movable root referencing still id (0 = none)
    secRef: int -> int,
    matureRef: int,
    globalRef: int,
    // Still object lifecycle state
    stillState: int -> int,
    // Processor-local escape tracking & WB bypass cache state
    localYoungEscaped: bool,
    localStillEscaped: int,
    wbCacheArmed: bool,
    wbCacheStale: bool,
    // Active-nursery movable object stored into mature card without WB marking
    matureMovUnmarked: bool,
    // Fault witnesses
    uafDetected: bool,
    danglingMovableUaf: bool,
    unboundedCompaction: bool,
    // Fault-injection switches
    cfgSwitchSkipsStillLatch: bool,
    cfgGlobalSkipsStillLatch: bool,
    cfgSwitchSkipsWbClear: bool,
    cfgUnboundedLocalCompaction: bool,
  }

  var s: State

  pure def mkState(
    switchSkipsStillLatch: bool,
    globalSkipsStillLatch: bool,
    switchSkipsWbClear: bool,
    unboundedLocalCompaction: bool
  ): State = {
    activeSec: 1,
    secHasAlloc: SECS.mapBy(sec => false),
    secRef: SECS.mapBy(sec => 0),
    matureRef: 0,
    globalRef: 0,
    stillState: STILLS.mapBy(id => 0),
    localYoungEscaped: false,
    localStillEscaped: 0,
    wbCacheArmed: false,
    wbCacheStale: false,
    matureMovUnmarked: false,
    uafDetected: false,
    danglingMovableUaf: false,
    unboundedCompaction: false,
    cfgSwitchSkipsStillLatch: switchSkipsStillLatch,
    cfgGlobalSkipsStillLatch: globalSkipsStillLatch,
    cfgSwitchSkipsWbClear: switchSkipsWbClear,
    cfgUnboundedLocalCompaction: unboundedLocalCompaction,
  }

  action initFixed = all {
    s' = mkState(false, false, false, false),
  }

  action initBug_SwitchSkipsStillLatch = all {
    s' = mkState(true, false, false, false),
  }

  action initBug_GlobalSkipsStillLatch = all {
    s' = mkState(false, true, false, false),
  }

  action initBug_SwitchSkipsWbClear = all {
    s' = mkState(false, false, true, false),
  }

  action initBug_UnboundedLocalCompaction = all {
    s' = mkState(false, false, false, true),
  }

  pure def hasAnyYoungStill(st: State): bool =
    STILLS.exists(id => st.stillState.get(id) == 1)

  pure def isReachable(st: State, id: int): bool =
    SECS.exists(sec => st.secRef.get(sec) == id)
      or st.matureRef == id
      or st.globalRef == id

  pure def isReachableFromActiveNursery(st: State, id: int): bool =
    st.secRef.get(st.activeSec) == id

  // Allocate a young still object onto young_still_objs_ and bind it in the
  // active nursery (zero write barrier, matching normal Scheme let-binding/cons
  // inside the active nursery msection).
  action allocYoungStillInActive(id: int): bool = all {
    s.stillState.get(id) == 0,
    s' = {
      ...s,
      secHasAlloc: s.secHasAlloc.set(s.activeSec, true),
      secRef: s.secRef.set(s.activeSec, id),
      stillState: s.stillState.set(id, 1),
    },
  }

  // Allocate a movable object in the active nursery without storing a still ref
  action allocMovableInActive = all {
    not(s.secHasAlloc.get(s.activeSec)),
    s' = {
      ...s,
      secHasAlloc: s.secHasAlloc.set(s.activeSec, true),
    },
  }

  // Store a reachable young still object into a mature container (arms wb_last_card_lo_).
  // If a stale WB cache survived a section switch, the inline write barrier
  // bypasses ___gc_write_barrier_slow_val!
  action storeStillIntoMature(id: int): bool = all {
    s.stillState.get(id) == 1,
    isReachable(s, id),
    val bypassed = s.wbCacheStale
    val nextYoungEsc = if (bypassed) s.localYoungEscaped else true
    val nextStillEsc =
      if (bypassed) s.localStillEscaped
      else if (s.localStillEscaped == 0) 1
      else s.localStillEscaped
    s' = {
      ...s,
      matureRef: id,
      localYoungEscaped: nextYoungEsc,
      localStillEscaped: nextStillEsc,
      wbCacheArmed: true,
    },
  }

  // Store an active-nursery movable object into a mature container.
  // If wb_last_card_lo_ was not cleared on set_heap_msection, the inline WB
  // fast-path bypasses ___gc_write_barrier_slow_val, leaving localYoungEscaped
  // false while mature space holds an unmarked pointer into activeSec!
  action storeMovableIntoMature = all {
    s.secHasAlloc.get(s.activeSec),
    val bypassed = s.wbCacheStale
    val nextYoungEsc = if (bypassed) s.localYoungEscaped else true
    val nextStillEsc =
      if (bypassed) s.localStillEscaped
      else if (s.localStillEscaped == 0) 1
      else s.localStillEscaped
    s' = {
      ...s,
      localYoungEscaped: nextYoungEsc,
      localStillEscaped: nextStillEsc,
      wbCacheArmed: true,
      matureMovUnmarked: s.matureMovUnmarked or (bypassed and not(nextYoungEsc)),
    },
  }

  // Store a reachable young still object into a prior young section (e.g. an
  // older environment vector outside [alloc_heap_start, alloc_heap_limit)).
  action storeIntoPriorSec(sec: int, id: int): bool = all {
    sec != s.activeSec,
    s.secHasAlloc.get(sec),
    s.stillState.get(id) == 1,
    isReachable(s, id),
    val bypassed = s.wbCacheStale
    val nextStillEsc =
      if (bypassed) s.localStillEscaped
      else if (s.localStillEscaped == 0) 1
      else s.localStillEscaped
    s' = {
      ...s,
      secRef: s.secRef.set(sec, id),
      localStillEscaped: nextStillEsc,
      wbCacheArmed: true,
    },
  }

  // ___store_global(ps, global, value) / store_rc_root(ps, ..., value):
  // publishes a reachable young still object to a VM global or RC root
  // (not traced by local nursery GC!).
  action storeGlobal(id: int): bool = all {
    s.stillState.get(id) == 1,
    isReachable(s, id),
    val nextStillEsc =
      if (s.cfgGlobalSkipsStillLatch) s.localStillEscaped
      else if (s.localStillEscaped == 0) 1
      else s.localStillEscaped
    s' = {
      ...s,
      globalRef: id,
      localYoungEscaped: true,
      localStillEscaped: nextStillEsc,
    },
  }

  // Mutator overwrites the active nursery slot with #f/another ref, leaving the
  // still object reachable ONLY via prior sections / mature / global (or dead).
  action clearActiveRef = all {
    s.secRef.get(s.activeSec) != 0,
    s' = {
      ...s,
      secRef: s.secRef.set(s.activeSec, 0),
    },
  }

  // Mutator drops all references to a still object so it becomes genuinely dead.
  action dropAllRefs(id: int): bool = all {
    s.stillState.get(id) == 1 or s.stillState.get(id) == 2,
    isReachable(s, id),
    s' = {
      ...s,
      secRef: SECS.mapBy(sec => if (s.secRef.get(sec) == id) 0 else s.secRef.get(sec)),
      matureRef: if (s.matureRef == id) 0 else s.matureRef,
      globalRef: if (s.globalRef == id) 0 else s.globalRef,
    },
  }

  // set_heap_msection(ps, nextSec): single architectural choke point for ALL
  // heap section transitions (___heap_limit, bump_heap_section_for_demand,
  // ___stack_limit, ___heap_rearm_after_collection, rest-section claims).
  action switchHeapSection(nextSec: int): bool = all {
    nextSec != s.activeSec,
    val priorNonEmpty = s.secHasAlloc.get(s.activeSec) or hasAnyYoungStill(s)
    val nextStillEsc =
      if (s.cfgSwitchSkipsStillLatch) s.localStillEscaped
      else if (priorNonEmpty and s.localStillEscaped == 0) 1
      else s.localStillEscaped
    val nextWbArmed = if (s.cfgSwitchSkipsWbClear) s.wbCacheArmed else false
    val nextWbStale = if (s.cfgSwitchSkipsWbClear) s.wbCacheArmed else false
    s' = {
      ...s,
      activeSec: nextSec,
      localYoungEscaped: false,
      localStillEscaped: nextStillEsc,
      wbCacheArmed: nextWbArmed,
      wbCacheStale: nextWbStale,
      matureMovUnmarked: false,
    },
  }

  // try_local_movable_nursery_gc_ext + local_mov_sweep_young_still:
  // Traces ONLY activeSec (local_mov_mark skips any movable object outside
  // [alloc_heap_start, hp), mature objects, and globals).
  // Relocates activeSec movable objects and sweeps unmarked young_still_objs_
  // whenever localStillEscaped == 0!
  action localNurseryGC = all {
    not(s.localYoungEscaped),
    s.secHasAlloc.get(s.activeSec),
    s.cfgUnboundedLocalCompaction or s.localStillEscaped < 9,
    val hasYoungStill = (s.localStillEscaped == 0) and hasAnyYoungStill(s)
    val nextStillState =
      if (hasYoungStill)
        STILLS.mapBy(id =>
          if (s.stillState.get(id) == 1 and not(isReachableFromActiveNursery(s, id))) 3
          else s.stillState.get(id)
        )
      else s.stillState
    val nextStillEsc =
      if (s.localStillEscaped > 0)
        if (s.localStillEscaped < 10) s.localStillEscaped + 1 else 10
      else 0
    val hitUaf = STILLS.exists(id => isReachable(s, id) and nextStillState.get(id) == 3)
    val hitMovUaf = s.matureMovUnmarked
    val hitUnbounded = nextStillEsc > 9
    s' = {
      ...s,
      stillState: nextStillState,
      localStillEscaped: nextStillEsc,
      wbCacheArmed: false,
      wbCacheStale: false,
      matureMovUnmarked: false,
      uafDetected: s.uafDetected or hitUaf,
      danglingMovableUaf: s.danglingMovableUaf or hitMovUaf,
      unboundedCompaction: s.unboundedCompaction or hitUnbounded,
    },
  }

  // Global STW Minor/Major GC: traces ALL roots (all sections, mature, globals),
  // frees unreachable young still objects, promotes live young still objects to
  // MATURE_LIVE, and resets all local escape flags and WB caches.
  action stwGC = all {
    hasAnyYoungStill(s) or s.localYoungEscaped or s.localStillEscaped > 0 or s.wbCacheArmed,
    val nextStillState = STILLS.mapBy(id =>
      if (s.stillState.get(id) == 1)
        if (isReachable(s, id)) 2 else 3
      else s.stillState.get(id)
    )
    s' = {
      ...s,
      stillState: nextStillState,
      localYoungEscaped: false,
      localStillEscaped: 0,
      wbCacheArmed: false,
      wbCacheStale: false,
      matureMovUnmarked: false,
    },
  }

  // Done stutter once all still objects are allocated and either promoted or freed
  action stutterDone = all {
    STILLS.forall(id => s.stillState.get(id) == 2 or s.stillState.get(id) == 3),
    not(s.localYoungEscaped),
    s.localStillEscaped == 0,
    s' = s,
  }

  action step = any {
    nondet id = oneOf(STILLS)
    allocYoungStillInActive(id),
    allocMovableInActive,
    nondet id = oneOf(STILLS)
    storeStillIntoMature(id),
    storeMovableIntoMature,
    nondet sec = oneOf(SECS)
    nondet id = oneOf(STILLS)
    storeIntoPriorSec(sec, id),
    nondet id = oneOf(STILLS)
    storeGlobal(id),
    clearActiveRef,
    nondet id = oneOf(STILLS)
    dropAllRefs(id),
    nondet nextSec = oneOf(SECS)
    switchHeapSection(nextSec),
    localNurseryGC,
    stwGC,
    stutterDone,
  }

  // Safety invariants
  val noUseAfterFree: bool =
    not(s.uafDetected) and
    not(s.danglingMovableUaf) and
    STILLS.forall(id => isReachable(s, id) implies s.stillState.get(id) != 3)

  val escapeMonotonicity: bool =
    s.localYoungEscaped implies (s.localStillEscaped > 0)

  val boundedEscapedRetention: bool =
    not(s.unboundedCompaction) and s.localStillEscaped <= 9

  val safe: bool = and {
    noUseAfterFree,
    escapeMonotonicity,
    boundedEscapedRetention,
  }

  // Deadlock-freedom + weak-fair STW GC liveness:
  // Every dead young still object is eventually reclaimed.
  val allDone: bool =
    STILLS.forall(id => s.stillState.get(id) == 2 or s.stillState.get(id) == 3)
      and not(s.localYoungEscaped)
      and s.localStillEscaped == 0
      and safe

  temporal progress =
    always(allDone or enabled(step))
      and weakFair(stwGC, Set(s)).implies(
        always(
          STILLS.forall(id =>
            (s.stillState.get(id) == 1 and not(isReachable(s, id)))
              implies eventually(s.stillState.get(id) == 3)
          )
        )
      )
}
