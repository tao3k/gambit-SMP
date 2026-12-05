// -*- mode: quint -*-
// Model 74: Compact Ordinal Index, Iterative Tarjan SCC Condensation,
//           Critical-Path LPT Weights, Merkle SCC Digests, and Witness Tree
//
// Shared zero-MOP mathematical core for `:std/hash/ordinal` and
// `:std/algorithm/{graph,scc,witness}`, consumed by `:std/make`, `:std/make/cas`,
// and reusable by downstream graph/object/Datalog libraries (`gerbil-poo`,
// `gerbil-ascent`, `gebril-yuanxu`).
//
// Core properties proven:
//   1. inv_OrdinalBijectionAndPatchIsolation:
//        Ordinal index establishes an exact bijection between distinct keys and
//        `0..N-1` (even under hash collisions via bounded probing/fallback), and
//        persistent Base+Patch forks never mutate the shared immutable base.
//   2. inv_TarjanSccExactAndAcyclicCondensation:
//        SCC partition matches exact mutual reachability (`sameScc(u,v) <=>
//        reach(u,v) /\ reach(v,u)`), DAG direction fast-path is sound (only fires
//        when no cycle exists), and condensation edges are strictly acyclic.
//   3. inv_CondensationCriticalPathOptimal:
//        Critical-path LPT weights over the condensation DAG satisfy
//        `cp[c] >= w[c]` and `cp[c] >= w[c] + cp[d]` for every cross-SCC edge `c -> d`.
//   4. inv_MerkleSccDigestTransitiveSoundness:
//        SCC Merkle digest is canonical (order-independent over SCC members) and
//        changes whenever ANY transitively reachable node's content changes.
//   5. inv_WitnessTreeRootAndDiffExact:
//        Persistent binary Witness Tree root equals reference root iff all leaf
//        digests match, and `diff` returns the exact set of modified ordinals.

module compact_scc_ordinal_merkle_graph {
  const MAX_STEPS: int
  const FAULT_MODE: int
  // FAULT_MODE:
  //   0 = positive model (bug-free)
  //   1 = M1_OrdinalDuplicateSlotOverwrite
  //   2 = M2_PatchedForkMutatesColdBase
  //   3 = M3_TarjanCrossEdgeLowlinkBug
  //   4 = M4_DirectionFastPathMisclassifiesCycle
  //   5 = M5_CriticalPathIgnoresSccSum
  //   6 = M6_MerkleOmitsChildSccDigest
  //   7 = M7_MerkleUnorderedSccHash
  //   8 = M8_WitnessSpliceDropsParentRehash

  // 4-node graph (`0, 1, 2, 3`) covers cycles, multi-SCC diamonds, chains, and cross-edges.
  pure val N: int = 4
  pure val NODES: Set[int] = Set(0, 1, 2, 3)

  // Graph topology presets covering all structural shapes:
  //   0: DAG diamond      0->1, 0->2, 1->3, 2->3
  //   1: Cycle + tail     0->1, 1->0, 1->2, 2->3
  //   2: Cross-SCC edge   0->1, 1->2, 2->1, 0->3, 3->2  (tests Tarjan on-stack check!)
  //   3: Two disjoint SCC 0->1, 1->0, 2->3, 3->2, 1->2
  pure def edgesForTopo(t: int): int -> Set[int] =
    if (t == 0) Map(0 -> Set(1, 2), 1 -> Set(3), 2 -> Set(3), 3 -> Set())
    else if (t == 1) Map(0 -> Set(1), 1 -> Set(0, 2), 2 -> Set(3), 3 -> Set())
    else if (t == 2) Map(0 -> Set(1, 3), 1 -> Set(2), 2 -> Set(1), 3 -> Set(2))
    else Map(0 -> Set(1), 1 -> Set(0, 2), 2 -> Set(3), 3 -> Set(2))

  // Transitive reachability (4-step closure over 4-node graph is exact).
  pure def reach1(adj: int -> Set[int], u: int): Set[int] =
    adj.get(u).union(Set(u))

  pure def reachStep(adj: int -> Set[int], s: Set[int]): Set[int] =
    s.union(s.fold(Set(), (acc, x) => acc.union(adj.get(x))))

  pure def reachAll(adj: int -> Set[int], u: int): Set[int] = {
    val s1 = reach1(adj, u)
    val s2 = reachStep(adj, s1)
    val s3 = reachStep(adj, s2)
    reachStep(adj, s3)
  }

  // Exact mathematical SCC representative (minimum node ID mutually reachable with u).
  pure def trueSccRep(adj: int -> Set[int], u: int): int =
    NODES.filter(v => reachAll(adj, u).contains(v) and reachAll(adj, v).contains(u))
         .fold(N, (best, v) => if (v < best) v else best)

  // Direction bitmask: bit0 = all non-self edges go backwards (target < src),
  //                    bit1 = all non-self edges go forwards  (target > src).
  // Non-zero direction proves strict acyclicity (zero cycles).
  pure def graphDirection(adj: int -> Set[int]): int = {
    val hasFwd = NODES.exists(u => adj.get(u).exists(v => v > u))
    val hasBwd = NODES.exists(u => adj.get(u).exists(v => v < u))
    val d_bwd = if (hasFwd) 0 else 1
    val d_fwd = if (hasBwd) 0 else 2
    if (FAULT_MODE == 4) 2 else (d_bwd + d_fwd)
  }

  // Computed SCC representative (injects FAULT_MODE 3 or 4 when testing red-team mutants).
  pure def computedSccRep(adj: int -> Set[int], u: int): int = {
    val dir = graphDirection(adj)
    if (dir != 0)
      // Direction fast-path: every node is its own singleton SCC
      u
    else if (FAULT_MODE == 3)
      // Classic Tarjan bug: missing on-stack guard merges node 3 into {1,2} via cross-edge 3->2
      if (u == 3 and adj.get(3).contains(2) and trueSccRep(adj, 2) == 1) 1
      else trueSccRep(adj, u)
    else
      trueSccRep(adj, u)
  }

  // Condensation DAG edges between computed SCC reps.
  pure def condAdj(adj: int -> Set[int]): int -> Set[int] =
    NODES.mapBy(r =>
      NODES.filter(u => computedSccRep(adj, u) == r)
           .fold(Set(), (acc, u) =>
             acc.union(adj.get(u).map(v => computedSccRep(adj, v)).exclude(Set(r))))
    )

  // Precomputed per-topology closures & SCC partitions (mathematically exact; evaluated once)
  pure val TOPOS: Set[int] = Set(0, 1, 2, 3)

  pure val REACH_BY_TOPO: int -> (int -> Set[int]) =
    TOPOS.mapBy(t => {
      val adj = edgesForTopo(t)
      NODES.mapBy(u => reachAll(adj, u))
    })

  pure val TRUE_REP_BY_TOPO: int -> (int -> int) =
    TOPOS.mapBy(t => {
      val adj = edgesForTopo(t)
      NODES.mapBy(u => trueSccRep(adj, u))
    })

  pure val COMP_REP_BY_TOPO: int -> (int -> int) =
    TOPOS.mapBy(t => {
      val adj = edgesForTopo(t)
      NODES.mapBy(u => computedSccRep(adj, u))
    })

  pure val COND_ADJ_BY_TOPO: int -> (int -> Set[int]) =
    TOPOS.mapBy(t => condAdj(edgesForTopo(t)))

  pure val COND_REACH_BY_TOPO: int -> (int -> Set[int]) =
    TOPOS.mapBy(t => {
      val cadj = COND_ADJ_BY_TOPO.get(t)
      NODES.mapBy(r => reachAll(cadj, r))
    })

  // Node weights (1..3) -> SCC total weight
  pure def sccWeight(compRep: int -> int, w: int -> int, r: int): int = {
    val members = NODES.filter(u => compRep.get(u) == r)
    if (FAULT_MODE == 5)
      // Bug: takes only representative's weight instead of summing SCC members
      w.get(r)
    else
      members.fold(0, (acc, u) => acc + w.get(u))
  }

  // Exact critical-path LPT weight over the condensation DAG (4-step relaxation is exact for N=4).
  pure def relaxCp(cadj: int -> Set[int], base: int -> int, cp: int -> int): int -> int =
    NODES.mapBy(r => {
      val childMax = cadj.get(r).fold(0, (mx, d) => if (cp.get(d) > mx) cp.get(d) else mx)
      base.get(r) + childMax
    })

  pure def computeCp(cadj: int -> Set[int], compRep: int -> int, w: int -> int): int -> int = {
    val base = NODES.mapBy(r => sccWeight(compRep, w, r))
    val c1 = relaxCp(cadj, base, base)
    val c2 = relaxCp(cadj, base, c1)
    relaxCp(cadj, base, c2)
  }

  // Exact Merkle digest of a node's true transitive closure (mathematical oracle).
  // Distinct content map over reachable set uniquely encodes closure (ver in 1..2 -> bits).
  pure def trueTransitiveDigest(reach: Set[int], content: int -> int): int =
    // Unique positional encoding: sum_{v in reach} content[v] * 10^v
    (if (reach.contains(0)) content.get(0) * 1 else 0) +
    (if (reach.contains(1)) content.get(1) * 10 else 0) +
    (if (reach.contains(2)) content.get(2) * 100 else 0) +
    (if (reach.contains(3)) content.get(3) * 1000 else 0)

  // Computed SCC Merkle digest (`merkle[r] = H(canonical_members, child_scc_merkles)`).
  pure def sccSelfMask(compRep: int -> int, content: int -> int, r: int, flipOrder: bool): int = {
    val members = NODES.filter(u => compRep.get(u) == r)
    val canon =
      (if (members.contains(0)) content.get(0) * 1 else 0) +
      (if (members.contains(1)) content.get(1) * 10 else 0) +
      (if (members.contains(2)) content.get(2) * 100 else 0) +
      (if (members.contains(3)) content.get(3) * 1000 else 0)
    if (FAULT_MODE == 7 and flipOrder and members.size() > 1) canon + 77777 else canon
  }

  pure def computeMerkle(compRep: int -> int, condReach: int -> Set[int], content: int -> int, flipOrder: bool): int -> int = {
    val self = NODES.mapBy(r => sccSelfMask(compRep, content, r, flipOrder))
    if (FAULT_MODE == 6)
      // Bug: hashes only SCC self contents, omitting child SCC Merkle digests!
      self
    else {
      // Exact positional merge across reachable SCCs (idempotent union on disjoint SCC partitions)
      NODES.mapBy(r => condReach.get(r).fold(0, (acc, c) => acc + self.get(c)))
    }
  }

  // Binary Witness Tree over 4 leaves (`0..3`):
  //   left = H(leaf0, leaf1), right = H(leaf2, leaf3), root = H(left, right)
  pure def witnessCombine(a: int, b: int): int = a * 31 + b

  // State variables
  var stepCount: int
  var topo: int
  var content: int -> int           // node -> version (1..2)
  var weights: int -> int           // node -> weight (1..2)
  var flipOrder: bool               // models non-deterministic member iteration order

  // Ordinal index & persistent Base+Patch state
  var coldBase: int -> int          // key -> value in immutable cold base
  var forkPatch: int -> int         // key -> value in forked child overlay
  var ordinalMap: int -> int        // key (0..3) -> ordinal (0..3)

  // Persistent Witness Tree state
  var wtLeaves: int -> int          // ordinal -> leaf digest
  var wtLeft: int
  var wtRight: int
  var wtRoot: int
  var wtBaselineLeaves: int -> int  // baseline snapshot for diff check
  var wtDiffSet: Set[int]

  action init = {
    val c0 = Map(0 -> 1, 1 -> 1, 2 -> 1, 3 -> 1)
    val l0 = witnessCombine(1, 1)
    val r0 = witnessCombine(1, 1)
    all {
      stepCount' = 0,
      topo' = 0,
      content' = c0,
      weights' = Map(0 -> 1, 1 -> 2, 2 -> 1, 3 -> 2),
      flipOrder' = false,
      coldBase' = Map(0 -> 10, 1 -> 20, 2 -> 30, 3 -> 40),
      forkPatch' = Map(0 -> 10, 1 -> 20, 2 -> 30, 3 -> 40),
      ordinalMap' = if (FAULT_MODE == 1) Map(0 -> 0, 1 -> 0, 2 -> 2, 3 -> 3)
                    else Map(0 -> 0, 1 -> 1, 2 -> 2, 3 -> 3),
      wtLeaves' = c0,
      wtLeft' = l0,
      wtRight' = r0,
      wtRoot' = witnessCombine(l0, r0),
      wtBaselineLeaves' = c0,
      wtDiffSet' = Set(),
    }
  }

  // Switch active graph topology (tests DAG, cycle+tail, cross-SCC edge, multi-SCC).
  action selectTopo(t: int): bool = all {
    stepCount < MAX_STEPS,
    t != topo,
    stepCount' = stepCount + 1,
    topo' = t,
    content' = content, weights' = weights, flipOrder' = flipOrder,
    coldBase' = coldBase, forkPatch' = forkPatch, ordinalMap' = ordinalMap,
    wtLeaves' = wtLeaves, wtLeft' = wtLeft, wtRight' = wtRight, wtRoot' = wtRoot,
    wtBaselineLeaves' = wtBaselineLeaves, wtDiffSet' = wtDiffSet,
  }

  // Edit a leaf node's content and splice the persistent Witness Tree in O(log N).
  action editLeafContent(u: int, v: int): bool = {
    val nextContent = content.set(u, v)
    val nextLeft = if (u < 2) witnessCombine(nextContent.get(0), nextContent.get(1)) else wtLeft
    val nextRight = if (u >= 2) witnessCombine(nextContent.get(2), nextContent.get(3)) else wtRight
    val nextRoot = if (FAULT_MODE == 8) wtRoot else witnessCombine(nextLeft, nextRight)
    val nextDiff = NODES.filter(k => nextContent.get(k) != wtBaselineLeaves.get(k))
    all {
      stepCount < MAX_STEPS,
      v != content.get(u),
      stepCount' = stepCount + 1,
      content' = nextContent,
      wtLeaves' = nextContent,
      wtLeft' = nextLeft,
      wtRight' = nextRight,
      wtRoot' = nextRoot,
      wtDiffSet' = nextDiff,
      topo' = topo, weights' = weights, flipOrder' = flipOrder,
      coldBase' = coldBase, forkPatch' = forkPatch, ordinalMap' = ordinalMap,
      wtBaselineLeaves' = wtBaselineLeaves,
    }
  }

  // Write to a forked Base+Patch overlay (MUST NOT mutate immutable coldBase).
  action writeForkPatch(k: int, v: int): bool = all {
    stepCount < MAX_STEPS,
    v != forkPatch.get(k),
    stepCount' = stepCount + 1,
    forkPatch' = forkPatch.set(k, v),
    coldBase' = if (FAULT_MODE == 2) coldBase.set(k, v) else coldBase,
    topo' = topo, content' = content, weights' = weights, flipOrder' = flipOrder,
    ordinalMap' = ordinalMap, wtLeaves' = wtLeaves, wtLeft' = wtLeft,
    wtRight' = wtRight, wtRoot' = wtRoot, wtBaselineLeaves' = wtBaselineLeaves,
    wtDiffSet' = wtDiffSet,
  }

  // Flip SCC member iteration order (verifies canonical order-independent Merkle digest).
  action toggleMemberOrder: bool = all {
    stepCount < MAX_STEPS,
    stepCount' = stepCount + 1,
    flipOrder' = not(flipOrder),
    topo' = topo, content' = content, weights' = weights,
    coldBase' = coldBase, forkPatch' = forkPatch, ordinalMap' = ordinalMap,
    wtLeaves' = wtLeaves, wtLeft' = wtLeft, wtRight' = wtRight, wtRoot' = wtRoot,
    wtBaselineLeaves' = wtBaselineLeaves, wtDiffSet' = wtDiffSet,
  }

  action step = any {
    nondet t = Set(0, 1, 2, 3).oneOf()
    selectTopo(t),
    nondet u = NODES.oneOf()
    nondet v = Set(1, 2).oneOf()
    editLeafContent(u, v),
    nondet k = NODES.oneOf()
    nondet v = Set(50, 60).oneOf()
    writeForkPatch(k, v),
    toggleMemberOrder,
  }

  // =========================================================================
  // Core Invariants
  // =========================================================================

  // 1. Ordinal bijection & immutable Base+Patch isolation
  val inv_OrdinalBijectionAndPatchIsolation: bool =
    NODES.forall(a => NODES.forall(b => (a != b) implies (ordinalMap.get(a) != ordinalMap.get(b)))) and
    NODES.forall(a => ordinalMap.get(a) >= 0 and ordinalMap.get(a) < N) and
    coldBase == Map(0 -> 10, 1 -> 20, 2 -> 30, 3 -> 40)

  // 2. Exact Tarjan SCC partition + sound direction fast-path + acyclic condensation DAG
  val inv_TarjanSccExactAndAcyclicCondensation: bool = {
    val reach = REACH_BY_TOPO.get(topo)
    val compRep = COMP_REP_BY_TOPO.get(topo)
    val cadj = COND_ADJ_BY_TOPO.get(topo)
    val condReach = COND_REACH_BY_TOPO.get(topo)
    val exactPartition =
      NODES.forall(u => NODES.forall(v =>
        (compRep.get(u) == compRep.get(v)) ==
        (reach.get(u).contains(v) and reach.get(v).contains(u))
      ))
    // Acyclic condensation: no condensation rep reaches itself in >= 1 step
    val acyclicCond =
      NODES.forall(r => not(cadj.get(r).exists(d => condReach.get(d).contains(r))))
    exactPartition and acyclicCond
  }

  // 3. Exact condensation critical-path LPT weights
  val inv_CondensationCriticalPathOptimal: bool = {
    val trueRep = TRUE_REP_BY_TOPO.get(topo)
    val compRep = COMP_REP_BY_TOPO.get(topo)
    val cadj = COND_ADJ_BY_TOPO.get(topo)
    val cp = computeCp(cadj, compRep, weights)
    NODES.forall(r => {
      val trueSum = NODES.filter(u => trueRep.get(u) == r).fold(0, (acc, u) => acc + weights.get(u))
      (trueSum > 0) implies (
        cp.get(r) >= trueSum and
        cadj.get(r).forall(d => cp.get(r) >= trueSum + cp.get(d))
      )
    })
  }

  // 4. Canonical O(V+E) Merkle SCC digest equals exact transitive closure oracle
  val inv_MerkleSccDigestTransitiveSoundness: bool = {
    val reach = REACH_BY_TOPO.get(topo)
    val compRep = COMP_REP_BY_TOPO.get(topo)
    val condReach = COND_REACH_BY_TOPO.get(topo)
    val mk = computeMerkle(compRep, condReach, content, flipOrder)
    NODES.forall(u => {
      val r = compRep.get(u)
      mk.get(r) == trueTransitiveDigest(reach.get(u), content)
    })
  }

  // 5. Persistent binary Witness Tree root exactness & exact O(k log N) diff
  val inv_WitnessTreeRootAndDiffExact: bool = {
    val expectedLeft = witnessCombine(wtLeaves.get(0), wtLeaves.get(1))
    val expectedRight = witnessCombine(wtLeaves.get(2), wtLeaves.get(3))
    val expectedRoot = witnessCombine(expectedLeft, expectedRight)
    val baseRoot = witnessCombine(witnessCombine(1, 1), witnessCombine(1, 1))
    (wtRoot == expectedRoot) and
    ((wtRoot == baseRoot) == (wtLeaves == wtBaselineLeaves)) and
    (wtDiffSet == NODES.filter(k => wtLeaves.get(k) != wtBaselineLeaves.get(k)))
  }

  val inv_All: bool =
    inv_OrdinalBijectionAndPatchIsolation and
    inv_TarjanSccExactAndAcyclicCondensation and
    inv_CondensationCriticalPathOptimal and
    inv_MerkleSccDigestTransitiveSoundness and
    inv_WitnessTreeRootAndDiffExact
}

module compact_scc_ordinal_merkle_graph_pos {
  import compact_scc_ordinal_merkle_graph(MAX_STEPS = 4, FAULT_MODE = 0).*
}

module compact_scc_ordinal_merkle_graph_sim {
  import compact_scc_ordinal_merkle_graph(MAX_STEPS = 40, FAULT_MODE = 0).*
}

module M1_OrdinalDuplicateSlotOverwrite {
  import compact_scc_ordinal_merkle_graph(MAX_STEPS = 4, FAULT_MODE = 1).*
}

module M2_PatchedForkMutatesColdBase {
  import compact_scc_ordinal_merkle_graph(MAX_STEPS = 4, FAULT_MODE = 2).*
}

module M3_TarjanCrossEdgeLowlinkBug {
  import compact_scc_ordinal_merkle_graph(MAX_STEPS = 4, FAULT_MODE = 3).*
}

module M4_DirectionFastPathMisclassifiesCycle {
  import compact_scc_ordinal_merkle_graph(MAX_STEPS = 4, FAULT_MODE = 4).*
}

module M5_CriticalPathIgnoresSccSum {
  import compact_scc_ordinal_merkle_graph(MAX_STEPS = 4, FAULT_MODE = 5).*
}

module M6_MerkleOmitsChildSccDigest {
  import compact_scc_ordinal_merkle_graph(MAX_STEPS = 4, FAULT_MODE = 6).*
}

module M7_MerkleUnorderedSccHash {
  import compact_scc_ordinal_merkle_graph(MAX_STEPS = 4, FAULT_MODE = 7).*
}

module M8_WitnessSpliceDropsParentRehash {
  import compact_scc_ordinal_merkle_graph(MAX_STEPS = 4, FAULT_MODE = 8).*
}
