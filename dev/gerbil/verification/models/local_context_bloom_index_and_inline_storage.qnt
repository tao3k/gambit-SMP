// -*- mode: quint; -*-
// Formal verification model (Model 49) for Gerbil SMP expander Milestone 2:
//   1. Hierarchical per-scope-tree 2-hash Bloom filter (`self-bloom`, `chain-bloom`)
//      with O(1) `boundary` skip and late-outer-mutation version guard (`root-box`).
//   2. Zero-allocation inline 2-slot local storage (`k0/v0, k1/v1`) with atomic
//      spill-before-publish to unwrapped raw `symbol-hash-table` (and fallback
//      `HashTable` for non-symbol keys).
//   3. Wait-free `phi != 0` boundary skip guarded by `root-box[1]` (`phi-shifted?`)
//      published BEFORE any `local-context` `up`/`down` pointer.
//   4. Strict cross-tree isolation (zero module-wide Bloom/epoch pollution across
//      independent top-level expressions, fixing upstream PR #1507 `1f04f9c7`).
//
// Invariants:
//   - inv_FastResolvePhi0MatchesOracle
//   - inv_FastResolvePhi1MatchesOracle
//   - inv_ChainBloomSupersetWhenFresh
//   - inv_SelfBloomExact
//   - inv_StaleParentTaintsChild
//   - inv_BoundaryPointsToNonLocal
//   - inv_SpillPreservesAllInlineBindings
//   - inv_RebindInlineDoesNotDuplicateOrSpill
//   - inv_PhiShiftedFlagPrecedesUpPublish
//   - inv_NoCrossTreePollution
//
// Red-team mutants: step_m1 .. step_m10.

module local_context_bloom_index_and_inline_storage {
  // Nodes:
  //   0      = non-local boundary context B (e.g. module-context)
  //   1..3   = local-contexts in Scope Tree A (rooted at node 1)
  //   4      = local-context in independent Scope Tree B (rooted at node 4)
  pure val BOUNDARY: int = 0
  pure val TREE_A_NODES: Set[int] = Set(1, 2, 3)
  pure val TREE_B_NODES: Set[int] = Set(4)
  pure val ALL_LOCALS: Set[int] = Set(1, 2, 3, 4)

  // Keys:
  //   1 = sym K1 (bloom bitmask = {0})
  //   2 = sym K2 (bloom bitmask = {1})
  //   3 = sym K3 (bloom bitmask = {0} -> deliberate hash collision with K1!)
  //   4 = non-symbol key K_NONSYM (not represented in Bloom filter)
  pure val K1: int = 1
  pure val K2: int = 2
  pure val K3: int = 3
  pure val K_NONSYM: int = 4
  pure val SYM_KEYS: Set[int] = Set(1, 2, 3)
  pure val ALL_KEYS: Set[int] = Set(1, 2, 3, 4)

  pure def isSymKey(k: int): bool = k == K1 or k == K2 or k == K3

  // Deliberate Bloom collision between K1 and K3 (both map to bit 0).
  pure def bloomSig(k: int): Set[int] =
    if (k == K1 or k == K3) Set(0)
    else if (k == K2) Set(1)
    else Set()

  pure def bloomContains(mask: Set[int], sig: Set[int]): bool =
    sig.subseteq(mask)

  // Values: 0 = unbound, 1..4 = distinct bindings (e.g. 1 = boundary, 2..4 = locals)
  pure val UNBOUND: int = 0
  pure val V_BOUNDARY: int = 1

  // Storage mode for a local-context:
  //   0 = inline (table = #f, bindings in k0/v0, k1/v1)
  //   1 = spilling (raw-table prepared, NOT yet published to table slot;
  //                 concurrent reader may still read inline slots!)
  //   2 = spilled raw symbol-hash-table (table published)
  //   3 = spilled fallback HashTable (non-symbol key inserted)
  pure val MODE_INLINE: int = 0
  pure val MODE_SPILLING: int = 1
  pure val MODE_RAW_SYMTAB: int = 2
  pure val MODE_FALLBACK_HT: int = 3

  // --- State variables ---
  var created: int -> bool
  var parent: int -> int        // super pointer (0 = BOUNDARY)
  var boundary: int -> int      // cached non-local boundary pointer
  var treeOf: int -> int        // 1 = Tree A, 2 = Tree B

  // Per-tree root-box: #(mutVer, phiShifted)
  var mutVer: int -> int        // treeId -> monotonic version
  var phiShifted: int -> bool   // treeId -> whether any local in tree has phi!=0 shift

  // Per-local-context Bloom & version fields
  var snapVer: int -> int       // -1 means permanently tainted (stale parent)
  var selfBloom: int -> Set[int]
  var chainBloom: int -> Set[int]
  var hasChild: int -> bool

  // Per-local-context inline & spilled storage
  var storeMode: int -> int
  var k0: int -> int
  var v0: int -> int
  var k1: int -> int
  var v1: int -> int
  var spilledTab: int -> (int -> int)
  var pendingSpillTab: int -> (int -> int)

  // Per-local-context phi=1 shift state
  var upPublished: int -> bool
  var phi1Bindings: int -> (int -> int)

  // Ground-truth oracle state for exactness verification
  var oraclePhi0: int -> (int -> int)   // node (0..4) -> (key -> val)
  var oraclePhi1: int -> (int -> int)   // node (0..4) -> (key -> val)

  // Bounded operation budget (publishSpill is free so any initiated spill always completes)
  var totalOps: int

  // Deterministic node-distinct value: distinguishes boundary (1), L1 (2/6),
  // L2 (3/7), L3 (4/8), L4 (5/9) and rebind updates without global-counter explosion.
  pure def nextNodeVal(c: int, cur: int): int =
    if (cur == c + 1) c + 5 else c + 1

  // Flag to catch mutant violations of spill reader visibility / non-symbol Bloom skip
  var staleReadObserved: bool
  var nonSymBloomSkipBug: bool
  var duplicateInlineSlot: bool

  // --- Pure helpers ---
  pure val emptyMap: int -> int = ALL_KEYS.mapBy(_ => UNBOUND)

  // Boundary context has pre-existing phi=0 bindings for K1, K2, K3, K_NONSYM
  // and phi=1 binding for K1, K2.
  pure val boundaryPhi0: int -> int =
    ALL_KEYS.mapBy(k => V_BOUNDARY)

  pure val boundaryPhi1: int -> int =
    ALL_KEYS.mapBy(k => if (k == K1 or k == K2) V_BOUNDARY else UNBOUND)

  // Single-frame lookup on a local-context using its concrete representation.
  def localFrameGet(c: int, k: int): int =
    if (storeMode.get(c) == MODE_INLINE or storeMode.get(c) == MODE_SPILLING) (
      if (k0.get(c) == k) v0.get(c)
      else if (k1.get(c) == k) v1.get(c)
      else UNBOUND
    ) else (
      spilledTab.get(c).get(k)
    )

  // Walk up to 4 hops (maximum tree depth <= 3 locals + boundary) for naive oracle phi=0
  def oracleResolvePhi0(c: int, k: int): int =
    if (c == BOUNDARY) oraclePhi0.get(BOUNDARY).get(k)
    else if (oraclePhi0.get(c).get(k) != UNBOUND) oraclePhi0.get(c).get(k)
    else (
      val p1 = parent.get(c)
      if (p1 == BOUNDARY) oraclePhi0.get(BOUNDARY).get(k)
      else if (oraclePhi0.get(p1).get(k) != UNBOUND) oraclePhi0.get(p1).get(k)
      else (
        val p2 = parent.get(p1)
        if (p2 == BOUNDARY) oraclePhi0.get(BOUNDARY).get(k)
        else if (oraclePhi0.get(p2).get(k) != UNBOUND) oraclePhi0.get(p2).get(k)
        else oraclePhi0.get(BOUNDARY).get(k)
      )
    )

  // Naive oracle phi=1
  def oracleResolvePhi1(c: int, k: int): int =
    if (c == BOUNDARY) oraclePhi1.get(BOUNDARY).get(k)
    else if (upPublished.get(c) and oraclePhi1.get(c).get(k) != UNBOUND) oraclePhi1.get(c).get(k)
    else (
      val p1 = parent.get(c)
      if (p1 == BOUNDARY) oraclePhi1.get(BOUNDARY).get(k)
      else if (upPublished.get(p1) and oraclePhi1.get(p1).get(k) != UNBOUND) oraclePhi1.get(p1).get(k)
      else (
        val p2 = parent.get(p1)
        if (p2 == BOUNDARY) oraclePhi1.get(BOUNDARY).get(k)
        else if (upPublished.get(p2) and oraclePhi1.get(p2).get(k) != UNBOUND) oraclePhi1.get(p2).get(k)
        else oraclePhi1.get(BOUNDARY).get(k)
      )
    )

  // Fast-path phi=0 resolution (models core-context-resolve-at/cache exact logic):
  //   - For sym keys: check snapVer == curVer & !bloomContains(chainBloom, sig) -> jump to boundary!
  //   - For each frame: check selfBloom (unless non-sym or fallback HT) before probing localFrameGet!
  def fastResolvePhi0Step(c: int, k: int, curVer: int): int =
    if (c == BOUNDARY) (
      oraclePhi0.get(BOUNDARY).get(k)
    ) else if (isSymKey(k)
               and snapVer.get(c) == curVer
               and not(bloomContains(chainBloom.get(c), bloomSig(k)))) (
      // O(1) boundary skip!
      oraclePhi0.get(boundary.get(c)).get(k)
    ) else if (not(isSymKey(k)) and nonSymBloomSkipBug
               and snapVer.get(c) == curVer
               and not(bloomContains(chainBloom.get(c), Set(0)))) (
      // Mutant M8 path: wrongly applying Bloom skip to non-symbol key
      oraclePhi0.get(boundary.get(c)).get(k)
    ) else (
      val probeHere =
        if (isSymKey(k)) (
          if (bloomContains(selfBloom.get(c), bloomSig(k)))
            localFrameGet(c, k)
          else
            UNBOUND
        ) else (
          localFrameGet(c, k)
        )
      if (probeHere != UNBOUND) probeHere
      else (
        val p1 = parent.get(c)
        if (p1 == BOUNDARY) (
          oraclePhi0.get(BOUNDARY).get(k)
        ) else if (isSymKey(k)
                   and snapVer.get(p1) == curVer
                   and not(bloomContains(chainBloom.get(p1), bloomSig(k)))) (
          oraclePhi0.get(boundary.get(p1)).get(k)
        ) else (
          val probeP1 =
            if (isSymKey(k)) (
              if (bloomContains(selfBloom.get(p1), bloomSig(k)))
                localFrameGet(p1, k)
              else
                UNBOUND
            ) else (
              localFrameGet(p1, k)
            )
          if (probeP1 != UNBOUND) probeP1
          else (
            val p2 = parent.get(p1)
            if (p2 == BOUNDARY) (
              oraclePhi0.get(BOUNDARY).get(k)
            ) else if (isSymKey(k)
                       and snapVer.get(p2) == curVer
                       and not(bloomContains(chainBloom.get(p2), bloomSig(k)))) (
              oraclePhi0.get(boundary.get(p2)).get(k)
            ) else (
              val probeP2 =
                if (isSymKey(k)) (
                  if (bloomContains(selfBloom.get(p2), bloomSig(k)))
                    localFrameGet(p2, k)
                  else
                    UNBOUND
                ) else (
                  localFrameGet(p2, k)
                )
              if (probeP2 != UNBOUND) probeP2
              else oraclePhi0.get(BOUNDARY).get(k)
            )
          )
        )
      )
    )

  def fastResolvePhi0(c: int, k: int): int =
    fastResolvePhi0Step(c, k, mutVer.get(treeOf.get(c)))

  // Fast-path phi=1 resolution:
  //   - If !phiShifted[tree]: O(1) jump straight to boundary!
  //   - Else: walk local chain checking upPublished & phi1Bindings!
  def fastResolvePhi1(c: int, k: int): int =
    if (c == BOUNDARY) (
      oraclePhi1.get(BOUNDARY).get(k)
    ) else if (not(phiShifted.get(treeOf.get(c)))) (
      // O(1) boundary skip over all local-contexts!
      oraclePhi1.get(boundary.get(c)).get(k)
    ) else (
      if (upPublished.get(c) and phi1Bindings.get(c).get(k) != UNBOUND)
        phi1Bindings.get(c).get(k)
      else (
        val p1 = parent.get(c)
        if (p1 == BOUNDARY) oraclePhi1.get(BOUNDARY).get(k)
        else if (upPublished.get(p1) and phi1Bindings.get(p1).get(k) != UNBOUND)
          phi1Bindings.get(p1).get(k)
        else (
          val p2 = parent.get(p1)
          if (p2 == BOUNDARY) oraclePhi1.get(BOUNDARY).get(k)
          else if (upPublished.get(p2) and phi1Bindings.get(p2).get(k) != UNBOUND)
            phi1Bindings.get(p2).get(k)
          else oraclePhi1.get(BOUNDARY).get(k)
        )
      )
    )

  // Compute true union of bloomSig for all symbol keys bound in c and ancestors
  def trueChainBloom(c: int): Set[int] =
    if (c == BOUNDARY) Set()
    else (
      val s0 = SYM_KEYS.filter(k => oraclePhi0.get(c).get(k) != UNBOUND)
                       .fold(Set(), (acc, k) => acc.union(bloomSig(k)))
      val p1 = parent.get(c)
      val s1 = if (p1 == BOUNDARY) Set()
               else SYM_KEYS.filter(k => oraclePhi0.get(p1).get(k) != UNBOUND)
                            .fold(Set(), (acc, k) => acc.union(bloomSig(k)))
      val p2 = if (p1 == BOUNDARY) BOUNDARY else parent.get(p1)
      val s2 = if (p2 == BOUNDARY) Set()
               else SYM_KEYS.filter(k => oraclePhi0.get(p2).get(k) != UNBOUND)
                            .fold(Set(), (acc, k) => acc.union(bloomSig(k)))
      s0.union(s1).union(s2)
    )

  def trueSelfBloom(c: int): Set[int] =
    SYM_KEYS.filter(k => oraclePhi0.get(c).get(k) != UNBOUND)
            .fold(Set(), (acc, k) => acc.union(bloomSig(k)))

  // --- Initialization ---
  action init = all {
    // Node 1 (root of Tree A) and Node 4 (root of Tree B) start created over BOUNDARY.
    created' = Map(1 -> true, 2 -> false, 3 -> false, 4 -> true),
    parent' = Map(1 -> BOUNDARY, 2 -> 1, 3 -> 2, 4 -> BOUNDARY),
    boundary' = Map(1 -> BOUNDARY, 2 -> BOUNDARY, 3 -> BOUNDARY, 4 -> BOUNDARY),
    treeOf' = Map(1 -> 1, 2 -> 1, 3 -> 1, 4 -> 2),
    mutVer' = Map(1 -> 0, 2 -> 0),
    phiShifted' = Map(1 -> false, 2 -> false),
    snapVer' = Map(1 -> 0, 2 -> -1, 3 -> -1, 4 -> 0),
    selfBloom' = Map(1 -> Set(), 2 -> Set(), 3 -> Set(), 4 -> Set()),
    chainBloom' = Map(1 -> Set(), 2 -> Set(), 3 -> Set(), 4 -> Set()),
    hasChild' = Map(1 -> false, 2 -> false, 3 -> false, 4 -> false),
    storeMode' = Map(1 -> MODE_INLINE, 2 -> MODE_INLINE, 3 -> MODE_INLINE, 4 -> MODE_INLINE),
    k0' = Map(1 -> UNBOUND, 2 -> UNBOUND, 3 -> UNBOUND, 4 -> UNBOUND),
    v0' = Map(1 -> UNBOUND, 2 -> UNBOUND, 3 -> UNBOUND, 4 -> UNBOUND),
    k1' = Map(1 -> UNBOUND, 2 -> UNBOUND, 3 -> UNBOUND, 4 -> UNBOUND),
    v1' = Map(1 -> UNBOUND, 2 -> UNBOUND, 3 -> UNBOUND, 4 -> UNBOUND),
    spilledTab' = Map(1 -> emptyMap, 2 -> emptyMap, 3 -> emptyMap, 4 -> emptyMap),
    pendingSpillTab' = Map(1 -> emptyMap, 2 -> emptyMap, 3 -> emptyMap, 4 -> emptyMap),
    upPublished' = Map(1 -> false, 2 -> false, 3 -> false, 4 -> false),
    phi1Bindings' = Map(1 -> emptyMap, 2 -> emptyMap, 3 -> emptyMap, 4 -> emptyMap),
    oraclePhi0' = Map(0 -> boundaryPhi0, 1 -> emptyMap, 2 -> emptyMap, 3 -> emptyMap, 4 -> emptyMap),
    oraclePhi1' = Map(0 -> boundaryPhi1, 1 -> emptyMap, 2 -> emptyMap, 3 -> emptyMap, 4 -> emptyMap),
    totalOps' = 0,
    staleReadObserved' = false,
    nonSymBloomSkipBug' = false,
    duplicateInlineSlot' = false,
  }

  // --- Valid Protocol Actions ---

  // 1. Create child local-context c (2 under 1, or 3 under 2)
  action createChild(c: int, p: int): bool = all {
    totalOps < 4,
    not(created.get(c)),
    created.get(p),
    storeMode.get(p) != MODE_SPILLING,
    val tid = treeOf.get(p)
    val curV = mutVer.get(tid)
    val fresh = snapVer.get(p) == curV
    all {
      created' = created.set(c, true),
      parent' = parent.set(c, p),
      boundary' = boundary.set(c, boundary.get(p)),
      treeOf' = treeOf.set(c, tid),
      hasChild' = hasChild.set(p, true),
      snapVer' = snapVer.set(c, if (fresh) curV else -1),
      chainBloom' = chainBloom.set(c, if (fresh) chainBloom.get(p) else Set()),
      selfBloom' = selfBloom.set(c, Set()),
      mutVer' = mutVer,
      phiShifted' = phiShifted,
      storeMode' = storeMode,
      k0' = k0, v0' = v0, k1' = k1, v1' = v1,
      spilledTab' = spilledTab,
      pendingSpillTab' = pendingSpillTab,
      upPublished' = upPublished,
      phi1Bindings' = phi1Bindings,
      oraclePhi0' = oraclePhi0,
      oraclePhi1' = oraclePhi1,
      totalOps' = totalOps + 1,
      staleReadObserved' = staleReadObserved,
      nonSymBloomSkipBug' = nonSymBloomSkipBug,
      duplicateInlineSlot' = duplicateInlineSlot,
    }
  }

  // 2. Bind (or rebind) a key at phi=0 in an existing local-context c (inline or already-spilled).
  //    If inline is full (2 distinct keys already) or key is non-symbol, transitions to MODE_SPILLING
  //    first (preparing table BEFORE publishing) so concurrent readers are modeled explicitly!
  action bindPhi0(c: int, k: int): bool = all {
    totalOps < 4,
    created.get(c),
    storeMode.get(c) != MODE_SPILLING,
    val v = nextNodeVal(c, oraclePhi0.get(c).get(k))
    val tid = treeOf.get(c)
    val mode = storeMode.get(c)
    val ck0 = k0.get(c)
    val ck1 = k1.get(c)
    val needsSpill = (mode == MODE_INLINE) and
                     (not(isSymKey(k)) or (ck0 != UNBOUND and ck0 != k and ck1 != UNBOUND and ck1 != k))
    val bumpVer = hasChild.get(c)
    val newVer = if (bumpVer and mutVer.get(tid) < 4) mutVer.get(tid) + 1 else mutVer.get(tid)
    val sig = bloomSig(k)
    if (needsSpill) (
      val baseTab = emptyMap
      val t1 = if (ck0 != UNBOUND) baseTab.set(ck0, v0.get(c)) else baseTab
      val t2 = if (ck1 != UNBOUND) t1.set(ck1, v1.get(c)) else t1
      val t3 = t2.set(k, v)
      all {
        storeMode' = storeMode.set(c, MODE_SPILLING),
        pendingSpillTab' = pendingSpillTab.set(c, t3),
        k0' = k0, v0' = v0, k1' = k1, v1' = v1,
        spilledTab' = spilledTab,
        selfBloom' = selfBloom.set(c, selfBloom.get(c).union(sig)),
        chainBloom' = chainBloom.set(c, chainBloom.get(c).union(sig)),
        mutVer' = mutVer.set(tid, newVer),
        oraclePhi0' = oraclePhi0,
        totalOps' = totalOps + 1,
        created' = created, parent' = parent, boundary' = boundary, treeOf' = treeOf,
        phiShifted' = phiShifted, snapVer' = snapVer, hasChild' = hasChild,
        upPublished' = upPublished, phi1Bindings' = phi1Bindings, oraclePhi1' = oraclePhi1,
        staleReadObserved' = staleReadObserved, nonSymBloomSkipBug' = nonSymBloomSkipBug,
        duplicateInlineSlot' = duplicateInlineSlot,
      }
    ) else if (mode == MODE_INLINE) (
      val updSlot0 = (ck0 == UNBOUND) or (ck0 == k)
      all {
        k0' = if (updSlot0) k0.set(c, k) else k0,
        v0' = if (updSlot0) v0.set(c, v) else v0,
        k1' = if (not(updSlot0)) k1.set(c, k) else k1,
        v1' = if (not(updSlot0)) v1.set(c, v) else v1,
        selfBloom' = selfBloom.set(c, selfBloom.get(c).union(sig)),
        chainBloom' = chainBloom.set(c, chainBloom.get(c).union(sig)),
        mutVer' = mutVer.set(tid, newVer),
        oraclePhi0' = oraclePhi0.set(c, oraclePhi0.get(c).set(k, v)),
        totalOps' = totalOps + 1,
        storeMode' = storeMode, spilledTab' = spilledTab, pendingSpillTab' = pendingSpillTab,
        created' = created, parent' = parent, boundary' = boundary, treeOf' = treeOf,
        phiShifted' = phiShifted, snapVer' = snapVer, hasChild' = hasChild,
        upPublished' = upPublished, phi1Bindings' = phi1Bindings, oraclePhi1' = oraclePhi1,
        staleReadObserved' = staleReadObserved, nonSymBloomSkipBug' = nonSymBloomSkipBug,
        duplicateInlineSlot' = duplicateInlineSlot,
      }
    ) else (
      val nextMode = if (not(isSymKey(k))) MODE_FALLBACK_HT else mode
      all {
        storeMode' = storeMode.set(c, nextMode),
        spilledTab' = spilledTab.set(c, spilledTab.get(c).set(k, v)),
        selfBloom' = selfBloom.set(c, selfBloom.get(c).union(sig)),
        chainBloom' = chainBloom.set(c, chainBloom.get(c).union(sig)),
        mutVer' = mutVer.set(tid, newVer),
        oraclePhi0' = oraclePhi0.set(c, oraclePhi0.get(c).set(k, v)),
        totalOps' = totalOps + 1,
        k0' = k0, v0' = v0, k1' = k1, v1' = v1, pendingSpillTab' = pendingSpillTab,
        created' = created, parent' = parent, boundary' = boundary, treeOf' = treeOf,
        phiShifted' = phiShifted, snapVer' = snapVer, hasChild' = hasChild,
        upPublished' = upPublished, phi1Bindings' = phi1Bindings, oraclePhi1' = oraclePhi1,
        staleReadObserved' = staleReadObserved, nonSymBloomSkipBug' = nonSymBloomSkipBug,
        duplicateInlineSlot' = duplicateInlineSlot,
      }
    )
  }

  // 3. Step 2 of spill: release-publish prepared raw-table/fallback-HT into table slot!
  action publishSpill(c: int): bool = all {
    created.get(c),
    storeMode.get(c) == MODE_SPILLING,
    val tab = pendingSpillTab.get(c)
    val hasNonSym = tab.get(K_NONSYM) != UNBOUND
    all {
      storeMode' = storeMode.set(c, if (hasNonSym) MODE_FALLBACK_HT else MODE_RAW_SYMTAB),
      spilledTab' = spilledTab.set(c, tab),
      oraclePhi0' = oraclePhi0.set(c, tab),
      totalOps' = totalOps,
      k0' = k0, v0' = v0, k1' = k1, v1' = v1, pendingSpillTab' = pendingSpillTab,
      created' = created, parent' = parent, boundary' = boundary, treeOf' = treeOf,
      mutVer' = mutVer, phiShifted' = phiShifted, snapVer' = snapVer,
      selfBloom' = selfBloom, chainBloom' = chainBloom, hasChild' = hasChild,
      upPublished' = upPublished, phi1Bindings' = phi1Bindings, oraclePhi1' = oraclePhi1,
      staleReadObserved' = staleReadObserved, nonSymBloomSkipBug' = nonSymBloomSkipBug,
      duplicateInlineSlot' = duplicateInlineSlot,
    }
  }

  // 4. Shift local-context c to phi=+1 and bind key k at phi=1.
  //    MUST set phiShifted[tree] = true BEFORE (or atomically with) publishing upPublished[c]!
  action shiftAndBindPhi1(c: int, k: int): bool = all {
    totalOps < 4,
    created.get(c),
    isSymKey(k),
    val tid = treeOf.get(c)
    val v = nextNodeVal(c, oraclePhi1.get(c).get(k))
    all {
      phiShifted' = phiShifted.set(tid, true),
      upPublished' = upPublished.set(c, true),
      phi1Bindings' = phi1Bindings.set(c, phi1Bindings.get(c).set(k, v)),
      oraclePhi1' = oraclePhi1.set(c, oraclePhi1.get(c).set(k, v)),
      totalOps' = totalOps + 1,
      created' = created, parent' = parent, boundary' = boundary, treeOf' = treeOf,
      mutVer' = mutVer, snapVer' = snapVer, selfBloom' = selfBloom,
      chainBloom' = chainBloom, hasChild' = hasChild,
      storeMode' = storeMode, k0' = k0, v0' = v0, k1' = k1, v1' = v1,
      spilledTab' = spilledTab, pendingSpillTab' = pendingSpillTab,
      oraclePhi0' = oraclePhi0,
      staleReadObserved' = staleReadObserved, nonSymBloomSkipBug' = nonSymBloomSkipBug,
      duplicateInlineSlot' = duplicateInlineSlot,
    }
  }

  // Main transition relation
  action step = any {
    createChild(2, 1),
    createChild(3, 2),
    {
      nondet c = oneOf(ALL_LOCALS)
      nondet k = oneOf(ALL_KEYS)
      bindPhi0(c, k)
    },
    {
      nondet c = oneOf(ALL_LOCALS)
      publishSpill(c)
    },
    {
      nondet c = oneOf(ALL_LOCALS)
      nondet k = oneOf(SYM_KEYS)
      shiftAndBindPhi1(c, k)
    },
  }

  // --- Safety Invariants (10) ---

  val inv_FastResolvePhi0MatchesOracle: bool =
    ALL_LOCALS.forall(c =>
      created.get(c) implies
        ALL_KEYS.forall(k => fastResolvePhi0(c, k) == oracleResolvePhi0(c, k)))

  val inv_FastResolvePhi1MatchesOracle: bool =
    ALL_LOCALS.forall(c =>
      created.get(c) implies
        ALL_KEYS.forall(k => fastResolvePhi1(c, k) == oracleResolvePhi1(c, k)))

  val inv_ChainBloomSupersetWhenFresh: bool =
    ALL_LOCALS.forall(c =>
      (created.get(c) and snapVer.get(c) == mutVer.get(treeOf.get(c))) implies
        trueChainBloom(c).subseteq(chainBloom.get(c)))

  val inv_SelfBloomExact: bool =
    ALL_LOCALS.forall(c =>
      created.get(c) implies trueSelfBloom(c).subseteq(selfBloom.get(c)))

  val inv_StaleParentTaintsChild: bool =
    ALL_LOCALS.forall(c =>
      (created.get(c) and parent.get(c) != BOUNDARY) implies (
        val p = parent.get(c)
        val tid = treeOf.get(c)
        // If parent is stale (snapVer[p] < mutVer[tid]), child cannot claim fresh
        (snapVer.get(p) != mutVer.get(tid)) implies (snapVer.get(c) != mutVer.get(tid))
      ))

  val inv_BoundaryPointsToNonLocal: bool =
    ALL_LOCALS.forall(c =>
      created.get(c) implies (boundary.get(c) == BOUNDARY))

  val inv_SpillPreservesAllInlineBindings: bool =
    not(staleReadObserved) and
    ALL_LOCALS.forall(c =>
      (created.get(c) and (storeMode.get(c) == MODE_RAW_SYMTAB or storeMode.get(c) == MODE_FALLBACK_HT)) implies
        ALL_KEYS.forall(k => spilledTab.get(c).get(k) == oraclePhi0.get(c).get(k)))

  val inv_RebindInlineDoesNotDuplicateOrSpill: bool =
    not(duplicateInlineSlot) and
    ALL_LOCALS.forall(c =>
      (created.get(c) and storeMode.get(c) == MODE_INLINE) implies
        not(k0.get(c) != UNBOUND and k0.get(c) == k1.get(c)))

  val inv_PhiShiftedFlagPrecedesUpPublish: bool =
    ALL_LOCALS.forall(c =>
      (created.get(c) and upPublished.get(c)) implies phiShifted.get(treeOf.get(c)))

  // Tree B (node 4) is never polluted by mutations/shifts in Tree A (nodes 1..3)
  val inv_NoCrossTreePollution: bool =
    (oraclePhi0.get(4) == emptyMap implies (
      selfBloom.get(4) == Set() and chainBloom.get(4) == Set() and mutVer.get(2) == 0
    )) and
    (not(upPublished.get(4)) implies not(phiShifted.get(2)))

  val safety: bool = all {
    inv_FastResolvePhi0MatchesOracle,
    inv_FastResolvePhi1MatchesOracle,
    inv_ChainBloomSupersetWhenFresh,
    inv_SelfBloomExact,
    inv_StaleParentTaintsChild,
    inv_BoundaryPointsToNonLocal,
    inv_SpillPreservesAllInlineBindings,
    inv_RebindInlineDoesNotDuplicateOrSpill,
    inv_PhiShiftedFlagPrecedesUpPublish,
    inv_NoCrossTreePollution,
  }

  // --- 10 Red-Team Mutants ---

  // M1: Forget to bump mutVer on late outer mutation (hasChild == true)
  action m1_forgetBumpMutVer(c: int, k: int): bool = all {
    totalOps < 4,
    created.get(c),
    hasChild.get(c),
    storeMode.get(c) == MODE_INLINE,
    k0.get(c) == UNBOUND,
    isSymKey(k),
    val v = nextNodeVal(c, oraclePhi0.get(c).get(k))
    val sig = bloomSig(k)
    all {
      k0' = k0.set(c, k),
      v0' = v0.set(c, v),
      selfBloom' = selfBloom.set(c, selfBloom.get(c).union(sig)),
      chainBloom' = chainBloom.set(c, chainBloom.get(c).union(sig)),
      oraclePhi0' = oraclePhi0.set(c, oraclePhi0.get(c).set(k, v)),
      totalOps' = totalOps + 1,
      mutVer' = mutVer, // BUG: did not bump mutVer!
      created' = created, parent' = parent, boundary' = boundary, treeOf' = treeOf,
      phiShifted' = phiShifted, snapVer' = snapVer, hasChild' = hasChild,
      storeMode' = storeMode, k1' = k1, v1' = v1, spilledTab' = spilledTab,
      pendingSpillTab' = pendingSpillTab, upPublished' = upPublished,
      phi1Bindings' = phi1Bindings, oraclePhi1' = oraclePhi1,
      staleReadObserved' = staleReadObserved, nonSymBloomSkipBug' = nonSymBloomSkipBug,
      duplicateInlineSlot' = duplicateInlineSlot,
    }
  }
  action step_m1 = any { step, m1_forgetBumpMutVer(1, K2) }

  // M2: Child of stale parent copies curVer instead of -1 (the subtle grandchild bug!)
  action m2_staleParentChildClaimsFresh = all {
    totalOps < 4,
    not(created.get(3)),
    created.get(2),
    snapVer.get(2) != mutVer.get(1),
    all {
      created' = created.set(3, true),
      parent' = parent.set(3, 2),
      boundary' = boundary.set(3, BOUNDARY),
      treeOf' = treeOf.set(3, 1),
      hasChild' = hasChild.set(2, true),
      snapVer' = snapVer.set(3, mutVer.get(1)), // BUG: claims fresh despite stale parent!
      chainBloom' = chainBloom.set(3, chainBloom.get(2)),
      selfBloom' = selfBloom.set(3, Set()),
      mutVer' = mutVer, phiShifted' = phiShifted,
      storeMode' = storeMode, k0' = k0, v0' = v0, k1' = k1, v1' = v1,
      spilledTab' = spilledTab, pendingSpillTab' = pendingSpillTab,
      upPublished' = upPublished, phi1Bindings' = phi1Bindings,
      oraclePhi0' = oraclePhi0, oraclePhi1' = oraclePhi1, totalOps' = totalOps + 1,
      staleReadObserved' = staleReadObserved, nonSymBloomSkipBug' = nonSymBloomSkipBug,
      duplicateInlineSlot' = duplicateInlineSlot,
    }
  }
  action step_m2 = any { step, m2_staleParentChildClaimsFresh }

  // M3: Forget to update chainBloom on bind
  action m3_forgetChainBloom = all {
    totalOps < 4,
    created.get(1),
    storeMode.get(1) == MODE_INLINE,
    k0.get(1) == UNBOUND,
    val v = nextNodeVal(1, oraclePhi0.get(1).get(K1))
    all {
      k0' = k0.set(1, K1),
      v0' = v0.set(1, v),
      selfBloom' = selfBloom.set(1, selfBloom.get(1).union(bloomSig(K1))),
      chainBloom' = chainBloom, // BUG: omitted chainBloom update!
      oraclePhi0' = oraclePhi0.set(1, oraclePhi0.get(1).set(K1, v)),
      totalOps' = totalOps + 1,
      created' = created, parent' = parent, boundary' = boundary, treeOf' = treeOf,
      mutVer' = mutVer, phiShifted' = phiShifted, snapVer' = snapVer, hasChild' = hasChild,
      storeMode' = storeMode, k1' = k1, v1' = v1, spilledTab' = spilledTab,
      pendingSpillTab' = pendingSpillTab, upPublished' = upPublished,
      phi1Bindings' = phi1Bindings, oraclePhi1' = oraclePhi1,
      staleReadObserved' = staleReadObserved, nonSymBloomSkipBug' = nonSymBloomSkipBug,
      duplicateInlineSlot' = duplicateInlineSlot,
    }
  }
  action step_m3 = any { step, m3_forgetChainBloom }

  // M4: Forget to update selfBloom on bind
  action m4_forgetSelfBloom = all {
    totalOps < 4,
    created.get(1),
    storeMode.get(1) == MODE_INLINE,
    k0.get(1) == UNBOUND,
    val v = nextNodeVal(1, oraclePhi0.get(1).get(K1))
    all {
      k0' = k0.set(1, K1),
      v0' = v0.set(1, v),
      selfBloom' = selfBloom, // BUG: omitted selfBloom update!
      chainBloom' = chainBloom.set(1, chainBloom.get(1).union(bloomSig(K1))),
      oraclePhi0' = oraclePhi0.set(1, oraclePhi0.get(1).set(K1, v)),
      totalOps' = totalOps + 1,
      created' = created, parent' = parent, boundary' = boundary, treeOf' = treeOf,
      mutVer' = mutVer, phiShifted' = phiShifted, snapVer' = snapVer, hasChild' = hasChild,
      storeMode' = storeMode, k1' = k1, v1' = v1, spilledTab' = spilledTab,
      pendingSpillTab' = pendingSpillTab, upPublished' = upPublished,
      phi1Bindings' = phi1Bindings, oraclePhi1' = oraclePhi1,
      staleReadObserved' = staleReadObserved, nonSymBloomSkipBug' = nonSymBloomSkipBug,
      duplicateInlineSlot' = duplicateInlineSlot,
    }
  }
  action step_m4 = any { step, m4_forgetSelfBloom }

  // M5: Spill drops k0 instead of migrating it into spilled table
  action m5_spillDropsInline = all {
    created.get(1),
    storeMode.get(1) == MODE_SPILLING,
    k0.get(1) != UNBOUND,
    val tab = pendingSpillTab.get(1)
    val brokenTab = tab.set(k0.get(1), UNBOUND) // BUG: lost k0 during spill!
    all {
      storeMode' = storeMode.set(1, MODE_RAW_SYMTAB),
      spilledTab' = spilledTab.set(1, brokenTab),
      oraclePhi0' = oraclePhi0.set(1, tab),
      totalOps' = totalOps,
      k0' = k0, v0' = v0, k1' = k1, v1' = v1, pendingSpillTab' = pendingSpillTab,
      created' = created, parent' = parent, boundary' = boundary, treeOf' = treeOf,
      mutVer' = mutVer, phiShifted' = phiShifted, snapVer' = snapVer,
      selfBloom' = selfBloom, chainBloom' = chainBloom, hasChild' = hasChild,
      upPublished' = upPublished, phi1Bindings' = phi1Bindings, oraclePhi1' = oraclePhi1,
      staleReadObserved' = staleReadObserved, nonSymBloomSkipBug' = nonSymBloomSkipBug,
      duplicateInlineSlot' = duplicateInlineSlot,
    }
  }
  action step_m5 = any { step, m5_spillDropsInline }

  // M6: Clear k0/v0 BEFORE publishing spilled table -> concurrent reader sees lost binding!
  action m6_clearInlineBeforePublish = all {
    created.get(1),
    storeMode.get(1) == MODE_SPILLING,
    k0.get(1) != UNBOUND,
    all {
      k0' = k0.set(1, UNBOUND), // BUG: cleared before table publish!
      v0' = v0.set(1, UNBOUND),
      staleReadObserved' = true,
      storeMode' = storeMode, k1' = k1, v1' = v1,
      spilledTab' = spilledTab, pendingSpillTab' = pendingSpillTab,
      created' = created, parent' = parent, boundary' = boundary, treeOf' = treeOf,
      mutVer' = mutVer, phiShifted' = phiShifted, snapVer' = snapVer,
      selfBloom' = selfBloom, chainBloom' = chainBloom, hasChild' = hasChild,
      upPublished' = upPublished, phi1Bindings' = phi1Bindings,
      oraclePhi0' = oraclePhi0, oraclePhi1' = oraclePhi1, totalOps' = totalOps,
      nonSymBloomSkipBug' = nonSymBloomSkipBug, duplicateInlineSlot' = duplicateInlineSlot,
    }
  }
  action step_m6 = any { step, m6_clearInlineBeforePublish }

  // M7: Publish up pointer BEFORE setting phiShifted = true
  action m7_publishUpBeforeFlag = all {
    totalOps < 4,
    created.get(1),
    not(phiShifted.get(1)),
    val v = nextNodeVal(1, oraclePhi1.get(1).get(K1))
    all {
      phiShifted' = phiShifted, // BUG: phiShifted stays false!
      upPublished' = upPublished.set(1, true),
      phi1Bindings' = phi1Bindings.set(1, phi1Bindings.get(1).set(K1, v)),
      oraclePhi1' = oraclePhi1.set(1, oraclePhi1.get(1).set(K1, v)),
      totalOps' = totalOps + 1,
      created' = created, parent' = parent, boundary' = boundary, treeOf' = treeOf,
      mutVer' = mutVer, snapVer' = snapVer, selfBloom' = selfBloom,
      chainBloom' = chainBloom, hasChild' = hasChild,
      storeMode' = storeMode, k0' = k0, v0' = v0, k1' = k1, v1' = v1,
      spilledTab' = spilledTab, pendingSpillTab' = pendingSpillTab,
      oraclePhi0' = oraclePhi0,
      staleReadObserved' = staleReadObserved, nonSymBloomSkipBug' = nonSymBloomSkipBug,
      duplicateInlineSlot' = duplicateInlineSlot,
    }
  }
  action step_m7 = any { step, m7_publishUpBeforeFlag }

  // M8: Apply Bloom skip to non-symbol key K_NONSYM
  action m8_nonSymBloomSkip = all {
    created.get(1),
    oraclePhi0.get(1).get(K_NONSYM) != UNBOUND,
    not(bloomContains(chainBloom.get(1), Set(0))),
    all {
      nonSymBloomSkipBug' = true,
      created' = created, parent' = parent, boundary' = boundary, treeOf' = treeOf,
      mutVer' = mutVer, phiShifted' = phiShifted, snapVer' = snapVer,
      selfBloom' = selfBloom, chainBloom' = chainBloom, hasChild' = hasChild,
      storeMode' = storeMode, k0' = k0, v0' = v0, k1' = k1, v1' = v1,
      spilledTab' = spilledTab, pendingSpillTab' = pendingSpillTab,
      upPublished' = upPublished, phi1Bindings' = phi1Bindings,
      oraclePhi0' = oraclePhi0, oraclePhi1' = oraclePhi1, totalOps' = totalOps,
      staleReadObserved' = staleReadObserved, duplicateInlineSlot' = duplicateInlineSlot,
    }
  }
  action step_m8 = any { step, m8_nonSymBloomSkip }

  // M9: Module-wide pollution (Tree A leaks Bloom/mutVer into independent Tree B, like PR #1507)
  action m9_crossTreePollution = all {
    created.get(1),
    selfBloom.get(1) != Set(),
    all {
      chainBloom' = chainBloom.set(4, chainBloom.get(4).union(selfBloom.get(1))), // BUG: leaks into Tree B!
      created' = created, parent' = parent, boundary' = boundary, treeOf' = treeOf,
      mutVer' = mutVer, phiShifted' = phiShifted, snapVer' = snapVer,
      selfBloom' = selfBloom, hasChild' = hasChild,
      storeMode' = storeMode, k0' = k0, v0' = v0, k1' = k1, v1' = v1,
      spilledTab' = spilledTab, pendingSpillTab' = pendingSpillTab,
      upPublished' = upPublished, phi1Bindings' = phi1Bindings,
      oraclePhi0' = oraclePhi0, oraclePhi1' = oraclePhi1, totalOps' = totalOps,
      staleReadObserved' = staleReadObserved, nonSymBloomSkipBug' = nonSymBloomSkipBug,
      duplicateInlineSlot' = duplicateInlineSlot,
    }
  }
  action step_m9 = any { step, m9_crossTreePollution }

  // M10: Rebinding inline k0 appends to k1 instead of overwriting v0 (stale v0 shadows new v1!)
  action m10_rebindDuplicatesInline = all {
    totalOps < 4,
    created.get(1),
    storeMode.get(1) == MODE_INLINE,
    k0.get(1) == K1,
    k1.get(1) == UNBOUND,
    val v = nextNodeVal(1, oraclePhi0.get(1).get(K1))
    all {
      k1' = k1.set(1, K1),      // BUG: duplicate key in k1 instead of updating v0!
      v1' = v1.set(1, v),
      oraclePhi0' = oraclePhi0.set(1, oraclePhi0.get(1).set(K1, v)),
      totalOps' = totalOps + 1,
      duplicateInlineSlot' = true,
      k0' = k0, v0' = v0, storeMode' = storeMode,
      spilledTab' = spilledTab, pendingSpillTab' = pendingSpillTab,
      created' = created, parent' = parent, boundary' = boundary, treeOf' = treeOf,
      mutVer' = mutVer, phiShifted' = phiShifted, snapVer' = snapVer,
      selfBloom' = selfBloom, chainBloom' = chainBloom, hasChild' = hasChild,
      upPublished' = upPublished, phi1Bindings' = phi1Bindings, oraclePhi1' = oraclePhi1,
      staleReadObserved' = staleReadObserved, nonSymBloomSkipBug' = nonSymBloomSkipBug,
    }
  }
  action step_m10 = any { step, m10_rebindDuplicatesInline }
}
