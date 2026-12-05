/* Authored target architecture definition only.
 * Passing `sysml -strict -validate` checks structural syntax and resolution;
 * it does NOT assert Quint behavioral exploration, native acceptance, or measured speedup.
 * Cross-linked Quint Models 33-38 and native :std/build/* implementation live in
 * the Gerbil worktree (`etc/models/` and `src/std/build/`).
 */
package GerbilBuildTestSystem {
    private import ScalarValues::*;

    /* ------------------------------------------------------------------
     * 1. Core Value & Identity Domains (Item Definitions)
     * ------------------------------------------------------------------ */

    item def EpochId {
        attribute value : Integer;
    }

    item def ContentDigest {
        attribute algorithm : String;
        attribute hex : String;
    }

    item def PathKey {
        attribute workspaceRelPath : String;
    }

    item def FileObservation {
        attribute path : String;
        attribute kind : String;        /* file | dir | symlink | missing */
        attribute size : Integer;
        attribute mtimeNs : Integer;
        attribute inode : Integer;
        attribute digestHex : String;
        attribute epoch : Integer;
    }

    item def MemoKey {
        attribute namespace : String;   /* scan | expand | emit0 | emit1 | gsc | cc | link | test */
        attribute targetId : String;
        attribute profileHash : String;
    }

    item def ActionManifest {
        attribute actionDigest : String;
        attribute inputDigestsHash : String;
        attribute outputGroupHash : String;
        attribute producerVersion : String;
        attribute durationMs : Integer;
    }

    item def PhaseReadiness {
        attribute moduleId : String;
        attribute ssiDigest : String;
        attribute ssxiDigest : String;
        attribute phase1ClosureDigest : String;
        attribute phase0Digest : String;
        attribute runtimeObjDigest : String;
    }

    item def ResourceGrant {
        attribute cpuCredits : Integer;
        attribute memCreditsMb : Integer;
        attribute tier : String;        /* expand | gsc | cc | link | test */
        attribute leaseId : Integer;
    }

    item def TestVerdict {
        attribute testTargetId : String;
        attribute actionDigest : String;
        attribute outcome : String;     /* pass | fail | error | timeout | skipped */
        attribute isolationMode : String; /* actor | process */
        attribute cacheable : Boolean;
        attribute durationMs : Integer;
    }

    item def WatchEvent {
        attribute path : String;
        attribute eventKind : String;   /* modified | created | deleted | renamed | queue_overflow */
        attribute epochAfter : Integer;
    }

    /* ------------------------------------------------------------------
     * 2. Typed Service Ports
     * ------------------------------------------------------------------ */

    port def VfsQueryPort {
        in item queryPath : PathKey;
        out item observation : FileObservation;
    }

    port def WatchNotifyPort {
        out item watchEvent : WatchEvent;
    }

    port def MemoEvalPort {
        in item key : MemoKey;
        out item manifest : ActionManifest;
    }

    port def CasAccessPort {
        in item manifest : ActionManifest;
        out item digest : ContentDigest;
    }

    port def ResourceBrokerPort {
        in item requestKey : MemoKey;
        out item grant : ResourceGrant;
    }

    port def CompilerActionPort {
        in item key : MemoKey;
        out item readiness : PhaseReadiness;
    }

    port def TestExecutionPort {
        in item key : MemoKey;
        out item verdict : TestVerdict;
    }

    /* ------------------------------------------------------------------
     * 3. Architectural Subsystems (7 Unified Parts)
     * ------------------------------------------------------------------ */

    part def SnapshotVFS {
        doc /* B1: Epoch-stamped virtual filesystem combining Dune stat-digest DB
             * (dev/ino/size/mtime + 1s race-window guard) with OS-native kqueue/inotify
             * watchers. Tracks directory listings and negative lookups (ENOENT). */
        port query : VfsQueryPort;
        port watchOut : WatchNotifyPort;
    }

    part def EffectMemoEngine {
        doc /* B2: Direct-style incremental Memo/DICE graph built natively on :std/control
             * algebraic effects (Koka tail fast-path on hit; OCaml-5 atomic one-shot
             * EffectContinuation suspend on miss/in-flight with CPU credit delegation).
             * Enforces single-flight, dynamic cycle detection, Verifying Traces, and Early Cutoff. */
        port eval : MemoEvalPort;
        port vfs : ~VfsQueryPort;
        port cas : ~CasAccessPort;
        port broker : ~ResourceBrokerPort;
        port compiler : ~CompilerActionPort;
        port tester : ~TestExecutionPort;
    }

    part def ContentAddressedStore {
        doc /* B3: Shared atomic CAS under $GERBIL_PATH/cache/cas (zero extra env vars).
             * Materializes outputs via APFS clonefile/hardlink into target libdir
             * with profile-isolated staging, lease-safe LRU GC, and remote-ready digests. */
        port access : CasAccessPort;
    }

    part def SMPResourceBroker {
        doc /* B4: Single global N-core & memory admission broker regulated solely by
             * GERBIL_BUILD_CORES. Releases CPU credits when one-shot fibers suspend
             * and retains credits until child processes reach physical termination. */
        port admit : ResourceBrokerPort;
    }

    part def MultiPhaseCompilerGraph {
        doc /* B5: Fine-grained 7-action compilation graph (A1..A7):
             * A1 ScanHeader -> A2 ExpandAndSplit (.ssi/.ssxi) -> Lazy A3 EmitPhase1 (~1)
             * -> A4 EmitPhase0 (~0/static) -> A5 GscCompile (.c) -> A6 CcCompile (.o)
             * -> A7 LinkArtifact. Unifies std/make, build-libgerbil, build-bundle, and gxpkg. */
        port compile : CompilerActionPort;
        port broker : ~ResourceBrokerPort;
        port cas : ~CasAccessPort;
    }

    part def HermeticTestEngine {
        doc /* B6: Tests as first-class Memo/CAS actions. Warm supervised :std/actor/nursery
             * workers by default for pure tests; automatic isolated subprocess when a test
             * declares isolation: 'process or imports an OS-process-global capability tag.
             * Never caches non-passing verdicts. */
        port runTest : TestExecutionPort;
        port broker : ~ResourceBrokerPort;
        port cas : ~CasAccessPort;
    }

    part def WorkspaceDaemon {
        doc /* B7: Unified dual-mode kernel supporting zero-daemon one-shot CLI (CI-clean)
             * and persistent resident watch mode (gerbil build -w / gerbil test -w).
             * Coalesces FS events, drains cancelled epochs via :std/sync/nursery, and
             * recovers from watch queue overflow via atomic full stat rescan. */
        port watchIn : ~WatchNotifyPort;
        port memo : ~MemoEvalPort;
    }

    /* ------------------------------------------------------------------
     * 4. Whole-System Composition & Explicit Interfaces
     * ------------------------------------------------------------------ */

    part def UnifiedBuildTestArchitecture {
        part b1_vfs : SnapshotVFS;
        part b2_memo : EffectMemoEngine;
        part b3_cas : ContentAddressedStore;
        part b4_broker : SMPResourceBroker;
        part b5_compiler : MultiPhaseCompilerGraph;
        part b6_tester : HermeticTestEngine;
        part b7_daemon : WorkspaceDaemon;

        interface b7_daemon.watchIn to b1_vfs.watchOut;
        interface b7_daemon.memo to b2_memo.eval;
        interface b2_memo.vfs to b1_vfs.query;
        interface b2_memo.cas to b3_cas.access;
        interface b2_memo.broker to b4_broker.admit;
        interface b2_memo.compiler to b5_compiler.compile;
        interface b2_memo.tester to b6_tester.runTest;
        interface b5_compiler.broker to b4_broker.admit;
        interface b5_compiler.cas to b3_cas.access;
        interface b6_tester.broker to b4_broker.admit;
        interface b6_tester.cas to b3_cas.access;
    }

    /* ------------------------------------------------------------------
     * 5. Behavioral Lifecycle State Machine (Structural Skeleton;
     *    Executable Exploration Owned by Quint Models 33-38)
     * ------------------------------------------------------------------ */

    item def EvRequest;
    item def EvCacheHit;
    item def EvDepsUnchanged;
    item def EvDepsChanged;
    item def EvCycleDetected;
    item def EvActionComplete;
    item def EvActionFailed;
    item def EvEpochCancelled;
    item def EvInvalidate;

    state def MemoNodeLifecycle {
        doc /* Lifecycle of a single MemoKey entry across build epochs in B2_EffectMemoEngine. */
        entry;
        then M0_Absent;
        state M0_Absent;
        state M1_VerifyingTrace;
        state M2_ComputingSingleFlight;
        state M3_SuspendedOnChild;
        state M4_VerifiedClean;
        state M5_EarlyCutoffClean;
        state M6_FailedUncached;
        state M7_Cancelled;

        transition t_miss first M0_Absent accept EvRequest then M2_ComputingSingleFlight;
        transition t_recheck first M4_VerifiedClean accept EvInvalidate then M1_VerifyingTrace;
        transition t_recheck_cutoff first M5_EarlyCutoffClean accept EvInvalidate then M1_VerifyingTrace;
        transition t_cutoff_ok first M1_VerifyingTrace accept EvDepsUnchanged then M5_EarlyCutoffClean;
        transition t_recompute first M1_VerifyingTrace accept EvDepsChanged then M2_ComputingSingleFlight;
        transition t_suspend first M2_ComputingSingleFlight accept EvRequest then M3_SuspendedOnChild;
        transition t_resume first M3_SuspendedOnChild accept EvActionComplete then M2_ComputingSingleFlight;
        transition t_cycle first M2_ComputingSingleFlight accept EvCycleDetected then M6_FailedUncached;
        transition t_finish first M2_ComputingSingleFlight accept EvActionComplete then M4_VerifiedClean;
        transition t_cas_hit first M2_ComputingSingleFlight accept EvCacheHit then M4_VerifiedClean;
        transition t_fail first M2_ComputingSingleFlight accept EvActionFailed then M6_FailedUncached;
        transition t_cancel_run first M2_ComputingSingleFlight accept EvEpochCancelled then M7_Cancelled;
        transition t_cancel_wait first M3_SuspendedOnChild accept EvEpochCancelled then M7_Cancelled;
        transition t_retry_fail first M6_FailedUncached accept EvRequest then M2_ComputingSingleFlight;
        transition t_retry_cancel first M7_Cancelled accept EvRequest then M2_ComputingSingleFlight;
    }

    /* ------------------------------------------------------------------
     * 6. System Requirements (Traceable to Quint Models 33-38 & Iron Laws)
     * ------------------------------------------------------------------ */

    requirement def REQ_01_DynamicMemoSoundness {
        doc /* Every dynamically discovered Scheme dependency (import, #lang, include,
             * phi>=1 macro transformer closure, negative FS lookup) MUST be recorded
             * in the Verifying Trace before an action result can be cached or cut off;
             * impure macro actions bypass CAS (fail-closed provenance). */
    }

    requirement def REQ_02_BitExactDeterminism {
        doc /* Re-running any pure build action across 1..N SMP cores with identical
             * input digests MUST emit bit-for-bit identical CAS outputs
             * (modulo explicitly stripped metadata such as module timestamps). */
    }

    requirement def REQ_03_OneShotContinuationSafety {
        doc /* Every suspended Memo fiber backed by :std/control EffectContinuation MUST
             * undergo exact-once atomic CAS consumption (LIVE -> CONSUMED) or explicit
             * Nursery cancellation cleanup; zero double-resume, zero leaked frames. */
    }

    requirement def REQ_04_UnifiedResourceBoundedness {
        doc /* Combined active CPU credits across expansion, gsc, cc, link, and test
             * execution MUST never exceed GERBIL_BUILD_CORES, MUST release before
             * one-shot suspension, and MUST stay held until child process exit. */
    }

    requirement def REQ_05_HermeticTestSoundness {
        doc /* Test cache hits are valid iff transitive post-cutoff module outputs,
             * declared fixtures, whitelisted env, and runtime ABI match; non-passing
             * verdicts MUST NEVER be cached; OS-global capability imports run isolated. */
    }

    requirement def REQ_06_WatchDropRecovery {
        doc /* Watch-mode event coalescing and kernel queue overflow MUST NEVER serve
             * stale artifacts across epochs; overflow forces atomic full stat rescan
             * and old epochs physically drain before new epochs publish. */
    }

    requirement def REQ_07_ThreeIronLaws {
        doc /* Zero hardcoding; native Gerbil/Gambit SMP semantics with zero extra
             * GERBIL_BUILD_* env vars beyond GERBIL_BUILD_CORES; zero defensive
             * exception-swallowing bloat in core build/test paths. */
    }
}
