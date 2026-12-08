/* Authored Gerbil Scheme whole-system architecture decomposition only.
 * Mirrors the actual Gerbil Scheme codebase layout (`src/gerbil/*`, `src/std/*`,
 * `src/build/*`, `src/tools/*`) while owning formal models in `dev/gerbil/verification/`.
 * Passing `sysml -strict -validate` checks structural resolution only; behavioral
 * safety and liveness proofs live in Quint Models 1-38 under `dev/gerbil/verification/models/`.
 */
package GerbilArchitectureOrganization {
    private import ScalarValues::*;
    private import GerbilBuildTestSystem::*;

    /* ------------------------------------------------------------------
     * Cross-Domain Service Ports
     * ------------------------------------------------------------------ */

    port def SmpRuntimePort;
    port def ControlEffectPort;
    port def ActorNurseryPort;
    port def ExpanderCompilerPort;
    port def OsFfiNetPort;
    port def AssuranceGatePort;

    /* ------------------------------------------------------------------
     * 7 Codebase-Aligned Gerbil Architecture Domains
     * ------------------------------------------------------------------ */

    part def GerbilRuntimeDomain {
        doc /* Domain 1: src/gerbil/runtime/* — Gambit Modern-C SMP binding,
             * MOP atomic struct-slot ownership, owned-mutex/condvar protocol,
             * single-flight module loader. Formal Models: 9, 10, 17, 18. */
        port runtimeSvc : SmpRuntimePort;
        port assurance : AssuranceGatePort;
    }

    part def GerbilControlDomain {
        doc /* Domain 2: src/std/control/* — SRFI-226 delimited prompts/marks/barriers,
             * Koka ICFP '21 tail-resumptive handlers, OCaml-5 atomic one-shot
             * EffectContinuation stack rewind, Lexa O(1) capabilities, spawn/control.
             * Formal Models: 34 + verification/srfi226-formal/. */
        port runtime : ~SmpRuntimePort;
        port controlSvc : ControlEffectPort;
        port assurance : AssuranceGatePort;
    }

    part def GerbilConcurrencyActorDomain {
        doc /* Domain 3: src/std/sync/* + src/std/actor/* + src/std/ensemble/* —
             * Structured concurrency (:std/sync/nursery), lock/channel/semaphore/rwlock/
             * completion/spinlock primitives, and true multi-core SMP Actor runtime
             * (:std/actor/nursery, owned mailbox, supervised pools).
             * Formal Models: 1, 3, 4, 5, 6, 7, 8, 28. */
        port runtime : ~SmpRuntimePort;
        port control : ~ControlEffectPort;
        port actorSvc : ActorNurseryPort;
        port assurance : AssuranceGatePort;
    }

    part def GerbilExpanderCompilerDomain {
        doc /* Domain 4: src/gerbil/expander/* + src/gerbil/compiler/* —
             * Single-flight parallel expander, COW optimizer overlay, 100% 8-core
             * bit-for-bit deterministic emission, persistent gsc -i worker pool,
             * streaming pipeline, runtime ~0.scm early cutoff.
             * Formal Models: 13, 20, 21, 23, 27, 30, 32. */
        port runtime : ~SmpRuntimePort;
        port control : ~ControlEffectPort;
        port actorDep : ~ActorNurseryPort;
        port compilerSvc : ExpanderCompilerPort;
        port assurance : AssuranceGatePort;
    }

    part def GerbilIoFfiNetDomain {
        doc /* Domain 5: src/std/os/* + src/std/net/* + src/std/db/* + src/std/crypto/*
             * + src/std/ffi.ss — OS kqueue/inotify/flock/process-native/socket,
             * httpd, connpool, SQLite FULLMUTEX statement cache, native C FFI handle
             * lifetime and multi-stage upgrade handoff.
             * Formal Models: 2, 11, 12, 14, 15, 16, 19. */
        port runtime : ~SmpRuntimePort;
        port actorDep : ~ActorNurseryPort;
        port osSvc : OsFfiNetPort;
        port assurance : AssuranceGatePort;
    }

    part def GerbilBuildTestDomain {
        doc /* Domain 6: src/std/make.ss + src/std/build/* + src/build/* +
             * src/tools/{gxpkg,gxtest}.ss — Unified incremental SMP build, package,
             * and hermetic test system (SnapshotVFS, One-Shot EffectMemoEngine, CAS,
             * Global SMP Resource Broker, 7-Action Compiler Graph, Hermetic Test Engine,
             * Dual-Mode Watch Daemon). Formal Models: 22, 24, 25, 26, 29, 31, 33-38. */
        part system : UnifiedBuildTestArchitecture;
        port control : ~ControlEffectPort;
        port actorDep : ~ActorNurseryPort;
        port compiler : ~ExpanderCompilerPort;
        port os : ~OsFfiNetPort;
        port assurance : AssuranceGatePort;
    }

    part def GerbilVerificationAssuranceDomain {
        doc /* Domain 7: dev/gerbil/verification/ — Parameterized Quint/TLC Models 1-38,
             * 189 Red-Team adversarial negative controls, 50,000-trace 2x-oversub
             * simulations, and Iron-Law Rules 4a/4b/4c static verification gates. */
        port gate : ~AssuranceGatePort;
    }

    /* ------------------------------------------------------------------
     * Whole-Gerbil Architecture Composition
     * ------------------------------------------------------------------ */

    part def GerbilWholeSystem {
        part d1_runtime : GerbilRuntimeDomain;
        part d2_control : GerbilControlDomain;
        part d3_concurrency : GerbilConcurrencyActorDomain;
        part d4_compiler : GerbilExpanderCompilerDomain;
        part d5_io_ffi : GerbilIoFfiNetDomain;
        part d6_build_test : GerbilBuildTestDomain;
        part d7_verification : GerbilVerificationAssuranceDomain;

        interface d2_control.runtime to d1_runtime.runtimeSvc;
        interface d3_concurrency.runtime to d1_runtime.runtimeSvc;
        interface d3_concurrency.control to d2_control.controlSvc;
        interface d4_compiler.runtime to d1_runtime.runtimeSvc;
        interface d4_compiler.control to d2_control.controlSvc;
        interface d4_compiler.actorDep to d3_concurrency.actorSvc;
        interface d5_io_ffi.runtime to d1_runtime.runtimeSvc;
        interface d5_io_ffi.actorDep to d3_concurrency.actorSvc;
        interface d6_build_test.control to d2_control.controlSvc;
        interface d6_build_test.actorDep to d3_concurrency.actorSvc;
        interface d6_build_test.compiler to d4_compiler.compilerSvc;
        interface d6_build_test.os to d5_io_ffi.osSvc;

        interface d7_verification.gate to d1_runtime.assurance;
        interface d7_verification.gate to d2_control.assurance;
        interface d7_verification.gate to d3_concurrency.assurance;
        interface d7_verification.gate to d4_compiler.assurance;
        interface d7_verification.gate to d5_io_ffi.assurance;
        interface d7_verification.gate to d6_build_test.assurance;
    }
}
