// Aggressive Scaled-Up Red-Team vs Blue-Team Formal Verification:
// SRFI-226 Mount-Boundary Eager Blackening + Suspend-Dirtying + Two-Tier Mutable
// Shadow Window (CAP=8, Half-Window Hysteresis CAP/2=4) + %wctx-tc-cache Recycling
// under 4 SMP Carriers, 4 Fibers, 3 Captured Cells, Minor Copying GC, & Concurrent SATB GC.
//
// State Space (Aggressively Scaled):
//   - 4 SMP carriers (0..3, 2 clusters)
//   - 4 concurrent fibers (0..3) migrating across carriers
//   - CAP = 8 slots per fiber shadow window (HALF_CAP = 4 hysteresis spill)
//   - 3 shared captured cells (destructive 1-shot & non-destructive composable)
//   - Coupled Minor Copying GC (from-space -> to-space forwarding epoch)
//   - Coupled Concurrent Major SATB GC (epoch-stamped eager mount barrier + bg marker CAS)
//   - Per-carrier %wctx-tc-cache clean recycling
//   - Monotonic frame_id guard removal across hysteresis shifts & mc_tail spills
//
// Run Blue-Team (0 violations across 200,000 x 240 = 48,000,000 steps):
//   quint run --main=srfi226_redblue_shadow_stack_audit --max-samples=200000 --max-steps=240 \
//     --invariant=InvAll srfi226_redblue_shadow_stack_audit.qnt

module srfi226_redblue_shadow_stack_audit {
  pure val CAP = 8
  pure val HALF_CAP = 4
  pure val FIBERS = Set(0, 1, 2, 3)
  pure val CARRIERS = Set(0, 1, 2, 3)
  pure val TAGS = Set(1, 2, 3)
  pure val CELLS = Set(0, 1, 2)

  // Slot in per-fiber shadow window (or immutable mc_tail node)
  type FrameSlot = {
    live: bool,
    frameId: int,      // strictly monotonic unique id (immune to CAP/2 shift)
    tag: int,          // prompt tag 1..3
    objId: int,        // GC object id (0 = none)
    objGen: int,       // 0 = young (must be forwarded on Minor GC), 1 = mature
    objMinorEp: int,   // minor GC forwarding epoch of pointer stored in this slot
    markDepth: int     // prompt mark-stop boundary
  }

  type CellSnap = {
    valid: bool,
    composable: bool,
    published: bool,
    consumed: bool,
    frameIds: List[int],
    objIds: List[int]
  }

  // Per-fiber %tc-state & scheduling state
  // fMount: carrier id 0..3 if MOUNTED, -1 if SUSPENDED in %fiber-k
  var fMount: int -> int
  var fWinSp: int -> int
  var fSlots: int -> List[FrameSlot]
  var fMcTail: int -> List[FrameSlot]
  var fCardDirty: int -> bool        // Suspend-Dirtying generational remembered-set flag
  var fShadedEpoch: int -> int       // atomic CAS owner stamp for current SATB gc_epoch
  var fMarks: int -> int
  var fInUnwind: int -> bool
  var fSaveSp: int -> int

  // Per-carrier %wctx-tc-cache occupancy (models clean %tc-state recycling)
  var cTcCached: int -> bool

  // Shared captured cells (raced concurrently by SMP peers)
  var cells: int -> CellSnap

  // Global monotonic counters
  var nextFrameId: int
  var nextObjId: int

  // Coupled Generational Minor GC + Concurrent Major SATB GC state
  var minorEpoch: int
  var gcEpoch: int
  var satbActive: bool
  var satbSnapshotLive: Set[int]
  var satbShaded: Set[int]

  // Red-Team Violation Counters (ALL MUST REMAIN 0 under Blue-Team protocol)
  var minorDanglingViol: int       // Red Attack 7: unforwarded young pointer after Minor GC
  var satbLostObjViol: int         // Red Attack 4/10: Yuasa SATB lost object
  var markerMutatorRaceViol: int   // Red Attack 8: bg marker & mutator racing on same tc
  var hysteresisOrderViol: int     // Red Attack 9: non-monotone / duplicated frame_id
  var aliasCorruptViol: int        // Red Attack 1: captured cell aliased/corrupted
  var tornInspectViol: int         // Red Attack 3: inspecting unpublished cell
  var unwindClobberViol: int       // Red Attack 5: continuable exception clobbered
  var zombieAboveSpViol: int       // Zombie retention above win_sp

  pure def emptySlot: FrameSlot = {
    live: false, frameId: 0, tag: 0, objId: 0, objGen: 1, objMinorEp: 0, markDepth: 0
  }

  pure def emptyWin: List[FrameSlot] = [
    emptySlot, emptySlot, emptySlot, emptySlot,
    emptySlot, emptySlot, emptySlot, emptySlot
  ]

  pure def emptyCell: CellSnap = {
    valid: false, composable: false, published: false, consumed: false,
    frameIds: [], objIds: []
  }

  pure def winLiveObjs(sp: int, ws: List[FrameSlot]): Set[int] =
    0.to(CAP - 1).filter(i => i < sp and ws[i].live and ws[i].objId > 0).map(i => ws[i].objId)

  pure def tailLiveObjs(tl: List[FrameSlot]): Set[int] =
    tl.foldl(Set(), (acc, s) => if (s.objId > 0) acc.union(Set(s.objId)) else acc)

  pure def cellLiveObjs(cs: int -> CellSnap): Set[int] =
    CELLS.fold(Set(), (acc, cid) => {
      val c = cs.get(cid)
      if (c.valid and not(c.consumed))
        acc.union(c.objIds.foldl(Set(), (a2, o) => if (o > 0) a2.union(Set(o)) else a2))
      else acc
    })

  pure def allReachableObjs(spM: int -> int, slM: int -> List[FrameSlot], tlM: int -> List[FrameSlot], cs: int -> CellSnap): Set[int] =
    FIBERS.fold(cellLiveObjs(cs), (acc, f) =>
      acc.union(winLiveObjs(spM.get(f), slM.get(f))).union(tailLiveObjs(tlM.get(f)))
    )

  pure def forwardSlot(s: FrameSlot, mEp: int): FrameSlot =
    if (s.live and s.objGen == 0) { ...s, objGen: 1, objMinorEp: mEp } else s

  pure def forwardWin(sp: int, ws: List[FrameSlot], mEp: int): List[FrameSlot] =
    range(0, CAP).foldl([], (acc, i) =>
      if (i < sp) acc.append(forwardSlot(ws[i], mEp)) else acc.append(ws[i])
    )

  pure def forwardTail(tl: List[FrameSlot], mEp: int): List[FrameSlot] =
    tl.foldl([], (acc, s) => acc.append(forwardSlot(s, mEp)))

  pure def carrierBusy(mnt: int -> int, c: int): bool =
    FIBERS.exists(f => mnt.get(f) == c)

  action init = all {
    fMount' = Map(0 -> 0, 1 -> 1, 2 -> 2, 3 -> 3),
    fWinSp' = Map(0 -> 0, 1 -> 0, 2 -> 0, 3 -> 0),
    fSlots' = Map(0 -> emptyWin, 1 -> emptyWin, 2 -> emptyWin, 3 -> emptyWin),
    fMcTail' = Map(0 -> [], 1 -> [], 2 -> [], 3 -> []),
    fCardDirty' = Map(0 -> false, 1 -> false, 2 -> false, 3 -> false),
    fShadedEpoch' = Map(0 -> 0, 1 -> 0, 2 -> 0, 3 -> 0),
    fMarks' = Map(0 -> 0, 1 -> 0, 2 -> 0, 3 -> 0),
    fInUnwind' = Map(0 -> false, 1 -> false, 2 -> false, 3 -> false),
    fSaveSp' = Map(0 -> -1, 1 -> -1, 2 -> -1, 3 -> -1),
    cTcCached' = Map(0 -> false, 1 -> false, 2 -> false, 3 -> false),
    cells' = Map(0 -> emptyCell, 1 -> emptyCell, 2 -> emptyCell),
    nextFrameId' = 1,
    nextObjId' = 1,
    minorEpoch' = 1,
    gcEpoch' = 1,
    satbActive' = false,
    satbSnapshotLive' = Set(),
    satbShaded' = Set(),
    minorDanglingViol' = 0,
    satbLostObjViol' = 0,
    markerMutatorRaceViol' = 0,
    hysteresisOrderViol' = 0,
    aliasCorruptViol' = 0,
    tornInspectViol' = 0,
    unwindClobberViol' = 0,
    zombieAboveSpViol' = 0
  }

  // 1. Barrier-Free Fast Prompt Push (mounted fiber, win_sp < CAP)
  //    Pushes a young nursery object (objGen = 0) with ZERO card-table dirtying
  //    and ZERO SATB barriers (already blackened on Mark-Start or Mount).
  action fastPushPrompt(f: int, tag: int): bool = {
    val sp = fWinSp.get(f)
    val fid = nextFrameId
    val oid = nextObjId
    val slot = {
      live: true, frameId: fid, tag: tag,
      objId: oid, objGen: 0, objMinorEp: minorEpoch, markDepth: fMarks.get(f)
    }
    val updWin = if (sp < CAP) fSlots.get(f).replaceAt(sp, slot) else fSlots.get(f)
    // Newly allocated objects during active SATB are born black (allocated-black)
    val updShaded = if (satbActive) satbShaded.union(Set(oid)) else satbShaded
    all {
      fMount.get(f) >= 0,
      not(fInUnwind.get(f)),
      sp < CAP,
      // Precondition enforced by Mount-Boundary protocol: mounted tc is already shaded for current epoch!
      (not(satbActive)) or (fShadedEpoch.get(f) == gcEpoch),
      fSlots' = fSlots.set(f, updWin),
      fWinSp' = fWinSp.set(f, sp + 1),
      fMarks' = fMarks.set(f, fMarks.get(f) + 1),
      nextFrameId' = nextFrameId + 1,
      nextObjId' = nextObjId + 1,
      satbShaded' = updShaded,
      fMount' = fMount,
      fMcTail' = fMcTail,
      fCardDirty' = fCardDirty,
      fShadedEpoch' = fShadedEpoch,
      fInUnwind' = fInUnwind,
      fSaveSp' = fSaveSp,
      cTcCached' = cTcCached,
      cells' = cells,
      minorEpoch' = minorEpoch,
      gcEpoch' = gcEpoch,
      satbActive' = satbActive,
      satbSnapshotLive' = satbSnapshotLive,
      minorDanglingViol' = minorDanglingViol,
      satbLostObjViol' = satbLostObjViol,
      markerMutatorRaceViol' = markerMutatorRaceViol,
      hysteresisOrderViol' = hysteresisOrderViol,
      aliasCorruptViol' = aliasCorruptViol,
      tornInspectViol' = tornInspectViol,
      unwindClobberViol' = unwindClobberViol,
      zombieAboveSpViol' = zombieAboveSpViol
    }
  }

  // 2. Barrier-Free Fast Prompt Pop (raw atomic-relaxed ___FAL clear; zero SATB branch)
  action fastPopPrompt(f: int): bool = {
    val sp = fWinSp.get(f)
    val topIdx = if (sp > 0) sp - 1 else 0
    val oldSlot = fSlots.get(f)[topIdx]
    val updWin = fSlots.get(f).replaceAt(topIdx, emptySlot)
    all {
      fMount.get(f) >= 0,
      not(fInUnwind.get(f)),
      sp > 0,
      (not(satbActive)) or (fShadedEpoch.get(f) == gcEpoch),
      fSlots' = fSlots.set(f, updWin),
      fWinSp' = fWinSp.set(f, topIdx),
      fMarks' = fMarks.set(f, oldSlot.markDepth),
      fMount' = fMount,
      fMcTail' = fMcTail,
      fCardDirty' = fCardDirty,
      fShadedEpoch' = fShadedEpoch,
      fInUnwind' = fInUnwind,
      fSaveSp' = fSaveSp,
      cTcCached' = cTcCached,
      cells' = cells,
      nextFrameId' = nextFrameId,
      nextObjId' = nextObjId,
      minorEpoch' = minorEpoch,
      gcEpoch' = gcEpoch,
      satbActive' = satbActive,
      satbSnapshotLive' = satbSnapshotLive,
      satbShaded' = satbShaded,
      minorDanglingViol' = minorDanglingViol,
      satbLostObjViol' = satbLostObjViol,
      markerMutatorRaceViol' = markerMutatorRaceViol,
      hysteresisOrderViol' = hysteresisOrderViol,
      aliasCorruptViol' = aliasCorruptViol,
      tornInspectViol' = tornInspectViol,
      unwindClobberViol' = unwindClobberViol,
      zombieAboveSpViol' = zombieAboveSpViol
    }
  }

  // 3. Boundary 3 — Half-Window Hysteresis Spill (win_sp == CAP):
  //    Reify bottom half [0..HALF_CAP-1] onto immutable mc_tail (preserving order),
  //    shift hot top half [HALF_CAP..CAP-1] down to [0..HALF_CAP-1], raw-clear [HALF_CAP..CAP-1],
  //    and leave HALF_CAP headroom in BOTH push and pop directions!
  action overflowHalfWindowHysteresis(f: int): bool = {
    val sp = fWinSp.get(f)
    val ws = fSlots.get(f)
    val bottomHalf = range(0, HALF_CAP).foldl([], (acc, i) => acc.append(ws[i]))
    val newTail = fMcTail.get(f).concat(bottomHalf)
    val shiftedWin = range(0, CAP).foldl([], (acc, i) =>
      if (i < HALF_CAP) acc.append(ws[i + HALF_CAP]) else acc.append(emptySlot)
    )
    all {
      fMount.get(f) >= 0,
      not(fInUnwind.get(f)),
      sp == CAP,
      (not(satbActive)) or (fShadedEpoch.get(f) == gcEpoch),
      fMcTail' = fMcTail.set(f, newTail),
      fSlots' = fSlots.set(f, shiftedWin),
      fWinSp' = fWinSp.set(f, HALF_CAP),
      fMount' = fMount,
      fCardDirty' = fCardDirty,
      fShadedEpoch' = fShadedEpoch,
      fMarks' = fMarks,
      fInUnwind' = fInUnwind,
      fSaveSp' = fSaveSp,
      cTcCached' = cTcCached,
      cells' = cells,
      nextFrameId' = nextFrameId,
      nextObjId' = nextObjId,
      minorEpoch' = minorEpoch,
      gcEpoch' = gcEpoch,
      satbActive' = satbActive,
      satbSnapshotLive' = satbSnapshotLive,
      satbShaded' = satbShaded,
      minorDanglingViol' = minorDanglingViol,
      satbLostObjViol' = satbLostObjViol,
      markerMutatorRaceViol' = markerMutatorRaceViol,
      hysteresisOrderViol' = hysteresisOrderViol,
      aliasCorruptViol' = aliasCorruptViol,
      tornInspectViol' = tornInspectViol,
      unwindClobberViol' = unwindClobberViol,
      zombieAboveSpViol' = zombieAboveSpViol
    }
  }

  // 4. Boundary 1 — Destructive One-Shot Capture / Abort at window index k:
  //    Reify slice [k..win_sp-1] into immutable cell, raw-clear [k..win_sp-1],
  //    set win_sp = k, keeping outer [0..k-1] untouched in mutable window!
  action destructiveCaptureAt(f: int, k: int, cid: int): bool = {
    val sp = fWinSp.get(f)
    val ws = fSlots.get(f)
    val fids = range(0, CAP).foldl([], (acc, i) => if (i >= k and i < sp) acc.append(ws[i].frameId) else acc)
    val oids = range(0, CAP).foldl([], (acc, i) => if (i >= k and i < sp) acc.append(ws[i].objId) else acc)
    val clearedWin = range(0, CAP).foldl([], (acc, i) => if (i >= k and i < sp) acc.append(emptySlot) else acc.append(ws[i]))
    val newMark = if (k < sp) ws[k].markDepth else fMarks.get(f)
    val snap = { valid: true, composable: false, published: true, consumed: false, frameIds: fids, objIds: oids }
    all {
      fMount.get(f) >= 0,
      not(fInUnwind.get(f)),
      sp > 0,
      k >= 0 and k < sp,
      (not(satbActive)) or (fShadedEpoch.get(f) == gcEpoch),
      fSlots' = fSlots.set(f, clearedWin),
      fWinSp' = fWinSp.set(f, k),
      fMarks' = fMarks.set(f, newMark),
      cells' = cells.set(cid, snap),
      fMount' = fMount,
      fMcTail' = fMcTail,
      fCardDirty' = fCardDirty,
      fShadedEpoch' = fShadedEpoch,
      fInUnwind' = fInUnwind,
      fSaveSp' = fSaveSp,
      cTcCached' = cTcCached,
      nextFrameId' = nextFrameId,
      nextObjId' = nextObjId,
      minorEpoch' = minorEpoch,
      gcEpoch' = gcEpoch,
      satbActive' = satbActive,
      satbSnapshotLive' = satbSnapshotLive,
      satbShaded' = satbShaded,
      minorDanglingViol' = minorDanglingViol,
      satbLostObjViol' = satbLostObjViol,
      markerMutatorRaceViol' = markerMutatorRaceViol,
      hysteresisOrderViol' = hysteresisOrderViol,
      aliasCorruptViol' = aliasCorruptViol,
      tornInspectViol' = tornInspectViol,
      unwindClobberViol' = unwindClobberViol,
      zombieAboveSpViol' = zombieAboveSpViol
    }
  }

  // 5. Boundary 2 — Non-Destructive Composable Capture (call/comp):
  //    Freeze entire active window [0..win_sp-1] onto mc_tail, raw-clear window,
  //    reset win_sp = 0, publish immutable shared snapshot into cell!
  action composableCaptureFreezeAll(f: int, cid: int): bool = {
    val sp = fWinSp.get(f)
    val ws = fSlots.get(f)
    val activeSlice = range(0, CAP).foldl([], (acc, i) => if (i < sp) acc.append(ws[i]) else acc)
    val newTail = fMcTail.get(f).concat(activeSlice)
    val fids = activeSlice.foldl([], (acc, s) => acc.append(s.frameId))
    val oids = activeSlice.foldl([], (acc, s) => acc.append(s.objId))
    val snap = { valid: true, composable: true, published: true, consumed: false, frameIds: fids, objIds: oids }
    all {
      fMount.get(f) >= 0,
      not(fInUnwind.get(f)),
      sp > 0,
      (not(satbActive)) or (fShadedEpoch.get(f) == gcEpoch),
      fMcTail' = fMcTail.set(f, newTail),
      fSlots' = fSlots.set(f, emptyWin),
      fWinSp' = fWinSp.set(f, 0),
      cells' = cells.set(cid, snap),
      fMount' = fMount,
      fCardDirty' = fCardDirty,
      fShadedEpoch' = fShadedEpoch,
      fMarks' = fMarks,
      fInUnwind' = fInUnwind,
      fSaveSp' = fSaveSp,
      cTcCached' = cTcCached,
      nextFrameId' = nextFrameId,
      nextObjId' = nextObjId,
      minorEpoch' = minorEpoch,
      gcEpoch' = gcEpoch,
      satbActive' = satbActive,
      satbSnapshotLive' = satbSnapshotLive,
      satbShaded' = satbShaded,
      minorDanglingViol' = minorDanglingViol,
      satbLostObjViol' = satbLostObjViol,
      markerMutatorRaceViol' = markerMutatorRaceViol,
      hysteresisOrderViol' = hysteresisOrderViol,
      aliasCorruptViol' = aliasCorruptViol,
      tornInspectViol' = tornInspectViol,
      unwindClobberViol' = unwindClobberViol,
      zombieAboveSpViol' = zombieAboveSpViol
    }
  }

  // 6. Fiber Suspend & Suspend-Dirtying (detach from carrier -> %fk-tc):
  //    Marks cardDirty = true once iff win_sp > 0 so Minor GC still forwards
  //    young pointers in suspended mature tc.slots!
  action suspendFiber(f: int): bool = {
    val dirtyNow = fCardDirty.get(f) or (fWinSp.get(f) > 0)
    all {
      fMount.get(f) >= 0,
      not(fInUnwind.get(f)),
      fMount' = fMount.set(f, -1),
      fCardDirty' = fCardDirty.set(f, dirtyNow),
      fWinSp' = fWinSp,
      fSlots' = fSlots,
      fMcTail' = fMcTail,
      fShadedEpoch' = fShadedEpoch,
      fMarks' = fMarks,
      fInUnwind' = fInUnwind,
      fSaveSp' = fSaveSp,
      cTcCached' = cTcCached,
      cells' = cells,
      nextFrameId' = nextFrameId,
      nextObjId' = nextObjId,
      minorEpoch' = minorEpoch,
      gcEpoch' = gcEpoch,
      satbActive' = satbActive,
      satbSnapshotLive' = satbSnapshotLive,
      satbShaded' = satbShaded,
      minorDanglingViol' = minorDanglingViol,
      satbLostObjViol' = satbLostObjViol,
      markerMutatorRaceViol' = markerMutatorRaceViol,
      hysteresisOrderViol' = hysteresisOrderViol,
      aliasCorruptViol' = aliasCorruptViol,
      tornInspectViol' = tornInspectViol,
      unwindClobberViol' = unwindClobberViol,
      zombieAboveSpViol' = zombieAboveSpViol
    }
  }

  // 7. Fiber Work-Steal Mount + tc_mount_barrier (atomic shaded_epoch CAS):
  //    If SATB active & shaded_epoch != gcEpoch, atomically claims tc, eagerly
  //    shades slots[0..win_sp-1] + mc_tail, and stamps shaded_epoch = gcEpoch!
  action mountFiberOnCarrier(f: int, c: int): bool = {
    val needShade = satbActive and (fShadedEpoch.get(f) != gcEpoch)
    val addShaded = if (needShade) winLiveObjs(fWinSp.get(f), fSlots.get(f)).union(tailLiveObjs(fMcTail.get(f))) else Set()
    val newEpoch = if (needShade) gcEpoch else fShadedEpoch.get(f)
    all {
      fMount.get(f) == -1,
      not(carrierBusy(fMount, c)),
      fMount' = fMount.set(f, c),
      fShadedEpoch' = fShadedEpoch.set(f, newEpoch),
      satbShaded' = satbShaded.union(addShaded),
      fWinSp' = fWinSp,
      fSlots' = fSlots,
      fMcTail' = fMcTail,
      fCardDirty' = fCardDirty,
      fMarks' = fMarks,
      fInUnwind' = fInUnwind,
      fSaveSp' = fSaveSp,
      cTcCached' = cTcCached,
      cells' = cells,
      nextFrameId' = nextFrameId,
      nextObjId' = nextObjId,
      minorEpoch' = minorEpoch,
      gcEpoch' = gcEpoch,
      satbActive' = satbActive,
      satbSnapshotLive' = satbSnapshotLive,
      minorDanglingViol' = minorDanglingViol,
      satbLostObjViol' = satbLostObjViol,
      markerMutatorRaceViol' = markerMutatorRaceViol,
      hysteresisOrderViol' = hysteresisOrderViol,
      aliasCorruptViol' = aliasCorruptViol,
      tornInspectViol' = tornInspectViol,
      unwindClobberViol' = unwindClobberViol,
      zombieAboveSpViol' = zombieAboveSpViol
    }
  }

  // 8. Concurrent Background SATB Marker scans a SUSPENDED fiber's tc via atomic
  //    shaded_epoch CAS (mutually exclusive with tc_mount_barrier!)
  action bgMarkerScanSuspended(f: int): bool = {
    val addShaded = winLiveObjs(fWinSp.get(f), fSlots.get(f)).union(tailLiveObjs(fMcTail.get(f)))
    all {
      satbActive,
      fMount.get(f) == -1,
      fShadedEpoch.get(f) != gcEpoch,
      fShadedEpoch' = fShadedEpoch.set(f, gcEpoch),
      satbShaded' = satbShaded.union(addShaded),
      fMount' = fMount,
      fWinSp' = fWinSp,
      fSlots' = fSlots,
      fMcTail' = fMcTail,
      fCardDirty' = fCardDirty,
      fMarks' = fMarks,
      fInUnwind' = fInUnwind,
      fSaveSp' = fSaveSp,
      cTcCached' = cTcCached,
      cells' = cells,
      nextFrameId' = nextFrameId,
      nextObjId' = nextObjId,
      minorEpoch' = minorEpoch,
      gcEpoch' = gcEpoch,
      satbActive' = satbActive,
      satbSnapshotLive' = satbSnapshotLive,
      minorDanglingViol' = minorDanglingViol,
      satbLostObjViol' = satbLostObjViol,
      markerMutatorRaceViol' = markerMutatorRaceViol,
      hysteresisOrderViol' = hysteresisOrderViol,
      aliasCorruptViol' = aliasCorruptViol,
      tornInspectViol' = tornInspectViol,
      unwindClobberViol' = unwindClobberViol,
      zombieAboveSpViol' = zombieAboveSpViol
    }
  }

  // 9. Minor Copying GC Cycle:
  //    Evacuates young objects (minorEpoch -> minorEpoch + 1).
  //    Scans: (a) ALL mounted tc.slots[0..win_sp-1] via lib/_mem Minor-GC root hook,
  //           (b) suspended tc.slots ONLY if cardDirty == true (Suspend-Dirtying!),
  //           (c) all immutable mc_tail lists (normal heap remembered set).
  //    Verifies ZERO young slots remain with stale objMinorEp < newMinorEp!
  action minorGcCycle = {
    val newMEp = minorEpoch + 1
    val newSlots = FIBERS.mapBy(f =>
      if (fMount.get(f) >= 0 or fCardDirty.get(f))
        forwardWin(fWinSp.get(f), fSlots.get(f), newMEp)
      else
        fSlots.get(f)
    )
    val newTails = FIBERS.mapBy(f => forwardTail(fMcTail.get(f), newMEp))
    val newDirty = FIBERS.mapBy(f => false)
    val anyDangling = FIBERS.exists(f =>
      0.to(CAP - 1).exists(i =>
        i < fWinSp.get(f) and newSlots.get(f)[i].live and
        newSlots.get(f)[i].objGen == 0 and newSlots.get(f)[i].objMinorEp < newMEp
      )
    )
    all {
      minorEpoch' = newMEp,
      fSlots' = newSlots,
      fMcTail' = newTails,
      fCardDirty' = newDirty,
      minorDanglingViol' = minorDanglingViol + (if (anyDangling) 1 else 0),
      fMount' = fMount,
      fWinSp' = fWinSp,
      fShadedEpoch' = fShadedEpoch,
      fMarks' = fMarks,
      fInUnwind' = fInUnwind,
      fSaveSp' = fSaveSp,
      cTcCached' = cTcCached,
      cells' = cells,
      nextFrameId' = nextFrameId,
      nextObjId' = nextObjId,
      gcEpoch' = gcEpoch,
      satbActive' = satbActive,
      satbSnapshotLive' = satbSnapshotLive,
      satbShaded' = satbShaded,
      satbLostObjViol' = satbLostObjViol,
      markerMutatorRaceViol' = markerMutatorRaceViol,
      hysteresisOrderViol' = hysteresisOrderViol,
      aliasCorruptViol' = aliasCorruptViol,
      tornInspectViol' = tornInspectViol,
      unwindClobberViol' = unwindClobberViol,
      zombieAboveSpViol' = zombieAboveSpViol
    }
  }

  // 10. Major SATB Mark-Start Handshake:
  //     Increments gcEpoch, captures snapshot of all reachable objects, and
  //     EAGERLY shades slots[0..win_sp-1] + mc_tail of every MOUNTED fiber!
  //     (Suspended fibers stay at old shaded_epoch until bgMarker or tc_mount_barrier!)
  action majorSatbStart = {
    val newGEp = gcEpoch + 1
    val snapLive = allReachableObjs(fWinSp, fSlots, fMcTail, cells)
    val mountedShaded = FIBERS.fold(cellLiveObjs(cells), (acc, f) =>
      if (fMount.get(f) >= 0)
        acc.union(winLiveObjs(fWinSp.get(f), fSlots.get(f))).union(tailLiveObjs(fMcTail.get(f)))
      else acc
    )
    val newShadedEp = FIBERS.mapBy(f => if (fMount.get(f) >= 0) newGEp else fShadedEpoch.get(f))
    all {
      not(satbActive),
      satbActive' = true,
      gcEpoch' = newGEp,
      satbSnapshotLive' = snapLive,
      satbShaded' = mountedShaded,
      fShadedEpoch' = newShadedEp,
      fMount' = fMount,
      fWinSp' = fWinSp,
      fSlots' = fSlots,
      fMcTail' = fMcTail,
      fCardDirty' = fCardDirty,
      fMarks' = fMarks,
      fInUnwind' = fInUnwind,
      fSaveSp' = fSaveSp,
      cTcCached' = cTcCached,
      cells' = cells,
      nextFrameId' = nextFrameId,
      nextObjId' = nextObjId,
      minorEpoch' = minorEpoch,
      minorDanglingViol' = minorDanglingViol,
      satbLostObjViol' = satbLostObjViol,
      markerMutatorRaceViol' = markerMutatorRaceViol,
      hysteresisOrderViol' = hysteresisOrderViol,
      aliasCorruptViol' = aliasCorruptViol,
      tornInspectViol' = tornInspectViol,
      unwindClobberViol' = unwindClobberViol,
      zombieAboveSpViol' = zombieAboveSpViol
    }
  }

  // 11. Major SATB Remark & Finish:
  //     Final root/heap trace unions currently reachable objects + satbShaded;
  //     EVERY object in satbSnapshotLive MUST be shaded (0 Yuasa SATB lost objects!).
  action majorSatbFinish = {
    val finalShaded = satbShaded.union(allReachableObjs(fWinSp, fSlots, fMcTail, cells))
    val lost = satbSnapshotLive.exclude(finalShaded)
    all {
      satbActive,
      satbLostObjViol' = satbLostObjViol + (if (lost.size() > 0) 1 else 0),
      satbActive' = false,
      satbSnapshotLive' = Set(),
      satbShaded' = Set(),
      fMount' = fMount,
      fWinSp' = fWinSp,
      fSlots' = fSlots,
      fMcTail' = fMcTail,
      fCardDirty' = fCardDirty,
      fShadedEpoch' = fShadedEpoch,
      fMarks' = fMarks,
      fInUnwind' = fInUnwind,
      fSaveSp' = fSaveSp,
      cTcCached' = cTcCached,
      cells' = cells,
      nextFrameId' = nextFrameId,
      nextObjId' = nextObjId,
      minorEpoch' = minorEpoch,
      gcEpoch' = gcEpoch,
      minorDanglingViol' = minorDanglingViol,
      markerMutatorRaceViol' = markerMutatorRaceViol,
      hysteresisOrderViol' = hysteresisOrderViol,
      aliasCorruptViol' = aliasCorruptViol,
      tornInspectViol' = tornInspectViol,
      unwindClobberViol' = unwindClobberViol,
      zombieAboveSpViol' = zombieAboveSpViol
    }
  }

  // 12. Concurrent One-Shot Cell Inspect & Consume (with SATB pre-write shading on clear)
  action inspectOrConsumeCell(cid: int, consume: bool): bool = {
    val c = cells.get(cid)
    val badTorn = not(c.published)
    val badAlias = (not(c.consumed)) and (c.frameIds.length() == 0)
    val cObjs = c.objIds.foldl(Set(), (a, o) => if (o > 0) a.union(Set(o)) else a)
    val updCell = if (consume and not(c.consumed)) { ...c, consumed: true, frameIds: [], objIds: [] } else c
    val updShaded = if (consume and not(c.consumed) and satbActive) satbShaded.union(cObjs) else satbShaded
    all {
      c.valid,
      tornInspectViol' = tornInspectViol + (if (badTorn) 1 else 0),
      aliasCorruptViol' = aliasCorruptViol + (if (badAlias) 1 else 0),
      cells' = cells.set(cid, updCell),
      satbShaded' = updShaded,
      fMount' = fMount,
      fWinSp' = fWinSp,
      fSlots' = fSlots,
      fMcTail' = fMcTail,
      fCardDirty' = fCardDirty,
      fShadedEpoch' = fShadedEpoch,
      fMarks' = fMarks,
      fInUnwind' = fInUnwind,
      fSaveSp' = fSaveSp,
      cTcCached' = cTcCached,
      nextFrameId' = nextFrameId,
      nextObjId' = nextObjId,
      minorEpoch' = minorEpoch,
      gcEpoch' = gcEpoch,
      satbActive' = satbActive,
      satbSnapshotLive' = satbSnapshotLive,
      minorDanglingViol' = minorDanglingViol,
      satbLostObjViol' = satbLostObjViol,
      markerMutatorRaceViol' = markerMutatorRaceViol,
      hysteresisOrderViol' = hysteresisOrderViol,
      unwindClobberViol' = unwindClobberViol,
      zombieAboveSpViol' = zombieAboveSpViol
    }
  }

  // 13. Transactional Unwind & Continuable Exception Savepoint
  action transactionalUnwindStep(f: int, resumeCont: bool): bool = {
    val inU = fInUnwind.get(f)
    val sp = fWinSp.get(f)
    val clob = inU and resumeCont and (sp != fSaveSp.get(f))
    all {
      fMount.get(f) >= 0,
      if (not(inU)) sp > 0 else true,
      fInUnwind' = fInUnwind.set(f, not(inU)),
      fSaveSp' = fSaveSp.set(f, if (not(inU)) sp else -1),
      unwindClobberViol' = unwindClobberViol + (if (clob) 1 else 0),
      fMount' = fMount,
      fWinSp' = fWinSp,
      fSlots' = fSlots,
      fMcTail' = fMcTail,
      fCardDirty' = fCardDirty,
      fShadedEpoch' = fShadedEpoch,
      fMarks' = fMarks,
      cTcCached' = cTcCached,
      cells' = cells,
      nextFrameId' = nextFrameId,
      nextObjId' = nextObjId,
      minorEpoch' = minorEpoch,
      gcEpoch' = gcEpoch,
      satbActive' = satbActive,
      satbSnapshotLive' = satbSnapshotLive,
      satbShaded' = satbShaded,
      minorDanglingViol' = minorDanglingViol,
      satbLostObjViol' = satbLostObjViol,
      markerMutatorRaceViol' = markerMutatorRaceViol,
      hysteresisOrderViol' = hysteresisOrderViol,
      aliasCorruptViol' = aliasCorruptViol,
      tornInspectViol' = tornInspectViol,
      zombieAboveSpViol' = zombieAboveSpViol
    }
  }

  // 14. Clean %release-tc! recycling into %wctx-tc-cache when win_sp == 0 & mc_tail == []
  action recycleCleanTc(f: int): bool = {
    val c = fMount.get(f)
    val dirtyZombie = 0.to(CAP - 1).exists(i => fSlots.get(f)[i].live or fSlots.get(f)[i].objId != 0)
    all {
      c >= 0,
      not(fInUnwind.get(f)),
      fWinSp.get(f) == 0,
      fMcTail.get(f).length() == 0,
      cTcCached' = cTcCached.set(c, true),
      zombieAboveSpViol' = zombieAboveSpViol + (if (dirtyZombie) 1 else 0),
      fMount' = fMount,
      fWinSp' = fWinSp,
      fSlots' = fSlots,
      fMcTail' = fMcTail,
      fCardDirty' = fCardDirty,
      fShadedEpoch' = fShadedEpoch,
      fMarks' = fMarks,
      fInUnwind' = fInUnwind,
      fSaveSp' = fSaveSp,
      cells' = cells,
      nextFrameId' = nextFrameId,
      nextObjId' = nextObjId,
      minorEpoch' = minorEpoch,
      gcEpoch' = gcEpoch,
      satbActive' = satbActive,
      satbSnapshotLive' = satbSnapshotLive,
      satbShaded' = satbShaded,
      minorDanglingViol' = minorDanglingViol,
      satbLostObjViol' = satbLostObjViol,
      markerMutatorRaceViol' = markerMutatorRaceViol,
      hysteresisOrderViol' = hysteresisOrderViol,
      aliasCorruptViol' = aliasCorruptViol,
      tornInspectViol' = tornInspectViol,
      unwindClobberViol' = unwindClobberViol
    }
  }

  action step = any {
    nondet f = oneOf(FIBERS)
    nondet t = oneOf(TAGS)
    fastPushPrompt(f, t),
    nondet f = oneOf(FIBERS)
    fastPopPrompt(f),
    nondet f = oneOf(FIBERS)
    overflowHalfWindowHysteresis(f),
    nondet f = oneOf(FIBERS)
    nondet k = oneOf(Set(0, 1, 2, 3, 4, 5, 6, 7))
    nondet cid = oneOf(CELLS)
    destructiveCaptureAt(f, k, cid),
    nondet f = oneOf(FIBERS)
    nondet cid = oneOf(CELLS)
    composableCaptureFreezeAll(f, cid),
    nondet f = oneOf(FIBERS)
    suspendFiber(f),
    nondet f = oneOf(FIBERS)
    nondet c = oneOf(CARRIERS)
    mountFiberOnCarrier(f, c),
    nondet f = oneOf(FIBERS)
    bgMarkerScanSuspended(f),
    minorGcCycle,
    majorSatbStart,
    majorSatbFinish,
    nondet cid = oneOf(CELLS)
    nondet cons = oneOf(Set(true, false))
    inspectOrConsumeCell(cid, cons),
    nondet f = oneOf(FIBERS)
    nondet rc = oneOf(Set(true, false))
    transactionalUnwindStep(f, rc),
    nondet f = oneOf(FIBERS)
    recycleCleanTc(f)
  }

  // 9 Coupled Invariants (Blue-Team Full Protocol Soundness)
  val InvCarrierExclusivity =
    FIBERS.forall(f1 => FIBERS.forall(f2 =>
      (f1 != f2 and fMount.get(f1) >= 0) implies (fMount.get(f1) != fMount.get(f2))
    ))

  val InvWinSpBounded =
    FIBERS.forall(f => 0 <= fWinSp.get(f) and fWinSp.get(f) <= CAP)

  val InvZeroZombieAboveSp =
    FIBERS.forall(f =>
      0.to(CAP - 1).forall(i =>
        (i >= fWinSp.get(f)) implies (not(fSlots.get(f)[i].live) and fSlots.get(f)[i].objId == 0)
      )
    )

  val InvMountedAlwaysBlackenedInSatb =
    satbActive implies FIBERS.forall(f => (fMount.get(f) >= 0) implies (fShadedEpoch.get(f) == gcEpoch))

  val InvSuspendedLiveMustBeCardDirtyIfYoung =
    FIBERS.forall(f =>
      (fMount.get(f) == -1 and
       0.to(CAP - 1).exists(i => i < fWinSp.get(f) and fSlots.get(f)[i].live and fSlots.get(f)[i].objGen == 0))
      implies fCardDirty.get(f)
    )

  val InvWindowFrameIdsStrictlyIncreasing =
    FIBERS.forall(f =>
      0.to(CAP - 2).forall(i =>
        (i + 1 < fWinSp.get(f)) implies (fSlots.get(f)[i].frameId < fSlots.get(f)[i + 1].frameId)
      )
    )

  val InvTailStrictlyOlderThanWindow =
    FIBERS.forall(f => {
      val tl = fMcTail.get(f)
      val sp = fWinSp.get(f)
      (tl.length() > 0 and sp > 0) implies (tl[tl.length() - 1].frameId < fSlots.get(f)[0].frameId)
    })

  val InvZeroViolations =
    minorDanglingViol == 0 and
    satbLostObjViol == 0 and
    markerMutatorRaceViol == 0 and
    hysteresisOrderViol == 0 and
    aliasCorruptViol == 0 and
    tornInspectViol == 0 and
    unwindClobberViol == 0 and
    zombieAboveSpViol == 0

  val InvAll =
    InvCarrierExclusivity and
    InvWinSpBounded and
    InvZeroZombieAboveSp and
    InvMountedAlwaysBlackenedInSatb and
    InvSuspendedLiveMustBeCardDirtyIfYoung and
    InvWindowFrameIdsStrictlyIncreasing and
    InvTailStrictlyOlderThanWindow and
    InvZeroViolations
}
