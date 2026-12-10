#!/usr/bin/env python3
"""Static C & build-artifact SMP safety verifier for Gerbil/Gambit builds.

Catches low-level macro/lock hazards at compile time before tests even run:
  1. Zero unexpanded Gambit '#' macros (`___G_macro_2d_*`) in runtime/stdlib static C.
  2. Primitive-lock critical sections (`___PRIMITIVELOCK` .. `___PRIMITIVEUNLOCK`)
     in stdlib static C must be compiled with `(declare (not safe) (not interrupts-enabled))`:
       - ZERO checked `___DIRECTSTRUCTUREREF` / `___DIRECTSTRUCTURESET` (prevents sentinel
         TypeException crashes like Bug A in `std/sync/nursery.ss`).
       - ZERO `___POLL(` interrupt checkpoints while the primitive spinlock is held
         (prevents async thread-termination lock leaks).
       - Every procedure with `___PRIMITIVELOCK(` must contain a matching `___PRIMITIVEUNLOCK(`.
  3. Whole-program CFG anonymous-mutex non-interruptibility gate (`std__*.c`):
     Tracks live anonymous-mutex ownership (`macro-mutex-lock-anonymously!` setting slot 8
     to `not-owned` through `macro-mutex-unlock!` / `##mutex-signal-and-condvar-wait!`):
       - ZERO direct `___POLL(` checkpoints while an anonymous mutex is held.
       - ZERO calls to any `___POLL`-bearing procedure (or `thread-yield!`/`raise`/`error`)
         while an anonymous mutex is held (prevents permanent lock leak under async interrupt).
  4. Build-artifact freshness invariants (`--check-build`):
       - Zero stray `*_.c` in `build/lib/static/`.
       - Zero `scm > c` or `c > o` in `build/lib/static/`.
       - Zero missing or stale `.o1*` for any `.scm` in `build/lib/std/`.
"""

from __future__ import annotations

import argparse
import glob
import os
import re
import sys
from collections import deque
from pathlib import Path


PROC_SPLIT_RE = re.compile(r"#define\s+___PH_PROC\s+(\S+)")
LOCK_RE = re.compile(r"\b___PRIMITIVELOCK\s*\(")
UNLOCK_RE = re.compile(r"\b___PRIMITIVEUNLOCK\s*\(")
DIRECT_STRUCT_RE = re.compile(r"\b___DIRECTSTRUCTURE(?:REF|SET)\s*\(")
POLL_RE = re.compile(r"\b___POLL\s*\(")
UNEXPANDED_MACRO_RE = re.compile(r"\b___G_macro_2d_[A-Za-z0-9_]+")

GLBL_RE = re.compile(r"___DEF_GLBL\((___L_[A-Za-z0-9_]+)\)")
SLBL_RE = re.compile(r"___DEF_SLBL\((\d+),(___L_[A-Za-z0-9_]+)\)")
GOTO_RE = re.compile(r"___GOTO\((___L_[A-Za-z0-9_]+)\)")
SET_R0_LBL_RE = re.compile(r"___SET_R0\(___LBL\((\d+)\)\)")
JUMP_INT_RE = re.compile(r"___JUMPINT\([^,]+,[^,]+,(___L_[A-Za-z0-9_]+)\)")
JUMP_GLO_RE = re.compile(r"___JUMPGLO(?:SAFE|NOTSAFE)\([^,]+,[^,]+,(___G_[A-Za-z0-9_]+)\)")

ANON_LOCK_SET_RE = re.compile(r"___UNCHECKEDSTRUCTURESET\([^,]+,___SYM_not_2d_owned,___FIX\(8L\)")
ANON_UNLOCK_SET_RE = re.compile(r"___UNCHECKEDSTRUCTURESET\([^,]+,___SYM_not_2d_abandoned,___FIX\(8L\)")

MUTEX_LOCK_OOL_SET = {
    "___G__23__23_mutex_2d_lock_2d_out_2d_of_2d_line_21_",
    "___G__23__23_mutex_2d_lock_2d_anonymously_2d_out_2d_of_2d_line_21_",
    "___G__23__23_mutex_2d_lock_2d_unlocked_2d_owner_2d_out_2d_of_2d_line_21_",
    "___G_std_2f_sync_2f_mutex_2d_guard_23__25_mx_2d_trylock_2d_owned_21_",
    "___G_____runtime_2d_mx_2d_trylock_2d_into_21_",
}
ANON_MUTEX_OOL = "___G__23__23_mutex_2d_lock_2d_anonymously_2d_out_2d_of_2d_line_21_"
MUTEX_UNLOCK_OOL = "___G__23__23_mutex_2d_unlock_2d_out_2d_of_2d_line_21_"
MUTEX_CONDVAR_WAIT = "___G__23__23_mutex_2d_signal_2d_and_2d_condvar_2d_wait_21_"

OWNED_MUTEX_ENFORCED_PREFIXES = (
    "std__",
    "gerbil__runtime__",
    "gerbil__compiler__",
)

FORBIDDEN_IN_ANON_LOCK = {
    "___G_thread_2d_yield_21_",
    "___G__23__23_thread_2d_yield_21_",
    "___G_raise",
    "___G_error",
}

UNIFIED_SMP_CONDVAR_MODULES = frozenset(
    {
        "gerbil__runtime__loader.c",
        "gerbil__runtime__init.c",
        "gerbil__compiler__base.c",
        "gerbil__compiler__base__host.c",
        "gerbil__compiler__base__artifacts.c",
        "gerbil__compiler__base__admission.c",
        "gerbil__compiler__base__context.c",
        "gerbil__compiler__base__executor.c",
        "std__sync__barrier.c",
        "std__sync__channel.c",
        "std__sync__completion.c",
        "std__sync__nursery.c",
        "std__sync__rwlock.c",
        "std__sync__semaphore.c",
        "std__sync__wg.c",
        "std__actor__interaction.c",
        "std__actor__nursery.c",
        "std__db__connpool.c",
        "std__net__http__server__server.c",
        "std__os__device.c",
    }
)

RAW_ATOMIC_STRUCT_HEAD_RE = re.compile(r"\(\s*__atomic-struct-(?:ref|set!|cas!)\b")
RAW_ATOMIC_FENCE_NUM_RE = re.compile(r"\(\s*__atomic-fence!\s+[0-9]+\s*\)")
RAW_CONDVAR_PRIM_RE = re.compile(
    r"(?:##mutex-signal-and-condvar-wait!|##condvar-signal-no-reschedule!)"
)
NUMERIC_TOKEN_RE = re.compile(r"(?:^|[\s(])[0-9]+(?:[\s)]|$)")

# Engineering Iron-Law Gates (Rules 4a, 4b, 4c):
#   4a: Zero hardcoded host paths, hardcoded SMP core counts, or duplicated mask literals.
#   4b: Native semantics only -- zero secondary reinvention (dummy mutex fences, shell SMP wrappers).
#   4c: Zero AI defensive programming bloat (silent exception swallowers in core modules).
HARDCODED_HOST_PATH_RE = re.compile(r'"(?:/Users/|/home/|/opt/homebrew/|/Volumes/)')
HARDCODED_CVMR_LITERAL_RE = re.compile(r"\(\s*##cvmr\s+[0-9]+\s*\)")
HARDCODED_SUBPROC_MULTI_P_RE = re.compile(r'"-:p[2-9][0-9]*"')
HARDCODED_SHARD_MASK_RE = re.compile(r"\(\s*def\s+\+optimizer-shard-mask\+\s+[0-9]+\s*\)")
DUMMY_MUTEX_FENCE_RE = re.compile(
    r"\(\s*with-lock\s+\S+\s+(?:void|\(\s*lambda\s*\(\s*\)\s*(?:\(\s*void\s*\)|#!void)\s*\))\s*\)"
)
GERBIL_BUILD_ENV_RE = re.compile(r"\bGERBIL_BUILD_[A-Z0-9_]+\b")
ALLOWED_GERBIL_BUILD_ENVS = frozenset(
    {
        "GERBIL_BUILD_CORES",
        "GERBIL_BUILD_PREFIX",
        "GERBIL_BUILD_TARGET",
        "GERBIL_BUILD_DEBUG",
        "GERBIL_BUILD_VERBOSE",
        "GERBIL_BUILD_OPTIMIZED",
        "GERBIL_BUILD_RELEASE",
        "GERBIL_BUILD_FLAGS",
        "GERBIL_BUILD_AOT_TOOLS",
        "GERBIL_BUILD_NOOPT",
    }
)
SILENT_SWALLOW_LAMBDA_RE = re.compile(
    r"\(\s*with-catch\s+\(\s*lambda\s*\([^)]*\)\s*(?:#f|#!void|\(\s*void\s*\)|\[\])\s*\)"
)
SILENT_SWALLOW_FALSE_RE = re.compile(r"\(\s*with-catch\s+false\b")

STRICT_NO_SWALLOW_PREFIXES = (
    "gerbil/expander/",
    "gerbil/runtime/",
    "std/sync/",
)
STRICT_NO_SWALLOW_FILES = frozenset(
    {
        "gerbil/compiler/base.ss",
        "gerbil/compiler/base/host.ss",
        "gerbil/compiler/base/artifacts.ss",
        "gerbil/compiler/base/admission.ss",
        "gerbil/compiler/base/context.ss",
        "gerbil/compiler/base/executor.ss",
        "gerbil/compiler/compile.ss",
        "gerbil/compiler/method.ss",
        "gerbil/compiler/optimize.ss",
        "gerbil/compiler/optimize-base.ss",
        "gerbil/compiler/optimize-top.ss",
        "gerbil/compiler/optimize-call.ss",
        "gerbil/compiler/optimize-spec.ss",
        "gerbil/compiler/optimize-xform.ss",
        "gerbil/compiler/optimize-ann.ss",
    }
)


def extract_balanced_sexp(text: str, start: int) -> str:
    """Extract a balanced Scheme S-expression starting at `(` index `start`."""
    depth = 0
    in_str = False
    escape = False
    i = start
    n = len(text)
    while i < n:
        ch = text[i]
        if in_str:
            if escape:
                escape = False
            elif ch == "\\":
                escape = True
            elif ch == '"':
                in_str = False
        elif ch == '"':
            in_str = True
        elif ch == "#" and i + 2 < n and text[i + 1] == "\\":
            i += 2
        elif ch == "(":
            depth += 1
        elif ch == ")":
            depth -= 1
            if depth == 0:
                return text[start : i + 1]
        i += 1
    return text[start:]


def strip_scheme_comments(text: str) -> str:
    """Remove Scheme line comments while preserving string literals and `#\\;` chars."""
    out: list[str] = []
    in_str = False
    escape = False
    i = 0
    n = len(text)
    while i < n:
        ch = text[i]
        if in_str:
            out.append(ch)
            if escape:
                escape = False
            elif ch == "\\":
                escape = True
            elif ch == '"':
                in_str = False
            i += 1
        elif ch == '"':
            in_str = True
            out.append(ch)
            i += 1
        elif ch == "#" and i + 2 < n and text[i + 1] == "\\":
            out.append(text[i : i + 3])
            i += 3
        elif ch == ";":
            while i < n and text[i] != "\n":
                i += 1
        else:
            out.append(ch)
            i += 1
    return "".join(out)


def check_source_file(rel_path: str, text: str) -> list[str]:
    """Rule 3k: enforce zero magic struct-slot offsets/order codes and single-authority SMP condvars."""
    errors: list[str] = []
    cleaned = strip_scheme_comments(text)

    allow_struct_def = rel_path in (
        "gerbil/runtime/util.ss",
        "std/sync/atomic.ss",
    )
    allow_runtime_named_struct = rel_path in (
        "gerbil/runtime/mop.ss",
        "gerbil/runtime/interface.ss",
        "gerbil/runtime/table.ss",
        "gerbil/runtime/thread.ss",
        "gerbil/expander/core.ss",
        "gerbil/expander/module.ss",
    )
    allow_condvar_authority = rel_path in (
        "gerbil/runtime/smp-sync-impl.ss",
        "std/sync/mutex-guard.ss",
    )

    if not allow_struct_def:
        for m in RAW_ATOMIC_STRUCT_HEAD_RE.finditer(cleaned):
            ln = cleaned.count("\n", 0, m.start()) + 1
            full_call = extract_balanced_sexp(cleaned, m.start())
            if not allow_runtime_named_struct:
                errors.append(
                    f"src/{rel_path}:L{ln}: forbidden raw `{full_call.strip()}` "
                    f"(use compile-time MOP `struct-atomic-{{ref,set!,swap!,cas!}}` from `:std/sync/atomic`)"
                )
            else:
                # Runtime bootstrap files (`mop.ss`, `interface.ss`) must use named slot
                # macros + `(__memory-order-code ...)` rather than numeric literals.
                args_str = full_call[m.end() - m.start() : -1]
                if NUMERIC_TOKEN_RE.search(args_str):
                    errors.append(
                        f"src/{rel_path}:L{ln}: numeric literal in runtime `{full_call.strip()}` "
                        f"(use named slot macro + `(__memory-order-code ...)`)"
                    )

        for m in RAW_ATOMIC_FENCE_NUM_RE.finditer(cleaned):
            ln = cleaned.count("\n", 0, m.start()) + 1
            errors.append(
                f"src/{rel_path}:L{ln}: forbidden numeric fence `{m.group(0).strip()}` "
                f"(use `(atomic-fence! <order>)` or `(__atomic-fence! (__memory-order-code ...))`)"
            )

    if not allow_condvar_authority:
        for m in RAW_CONDVAR_PRIM_RE.finditer(cleaned):
            ln = cleaned.count("\n", 0, m.start()) + 1
            errors.append(
                f"src/{rel_path}:L{ln}: forbidden direct `{m.group(0)}` outside single-authority modules "
                f"(use `__runtime-cv-*!` in `gerbil/runtime/util.ss` or `%cv-*!` in `:std/sync/mutex-guard`)"
            )

    # Rule 4a (Zero Hardcoded Design): forbid host paths, hardcoded core counts, and magic mask duplicates.
    for m in HARDCODED_HOST_PATH_RE.finditer(cleaned):
        ln = cleaned.count("\n", 0, m.start()) + 1
        errors.append(
            f"src/{rel_path}:L{ln}: [Rule 4a] hardcoded host path prefix `{m.group(0)}` "
            f"(derive paths dynamically via `(gerbil-home)` / `(gerbil-path)` / env)"
        )
    for m in HARDCODED_CVMR_LITERAL_RE.finditer(cleaned):
        ln = cleaned.count("\n", 0, m.start()) + 1
        errors.append(
            f"src/{rel_path}:L{ln}: [Rule 4a] hardcoded core count `{m.group(0).strip()}` "
            f"(derive target dynamically from `cores` and `(##cpu-count)`)"
        )
    for m in HARDCODED_SUBPROC_MULTI_P_RE.finditer(cleaned):
        ln = cleaned.count("\n", 0, m.start()) + 1
        errors.append(
            f"src/{rel_path}:L{ln}: [Rule 4a] hardcoded multi-core subprocess flag `{m.group(0)}` "
            f"(pin single-job subprocesses to `\"-:p1\"` or derive dynamically)"
        )
    for m in HARDCODED_SHARD_MASK_RE.finditer(cleaned):
        ln = cleaned.count("\n", 0, m.start()) + 1
        errors.append(
            f"src/{rel_path}:L{ln}: [Rule 4a] hardcoded shard mask literal `{m.group(0).strip()}` "
            f"(derive via `(fx1- +optimizer-shard-count+)`)"
        )

    # Rule 4b (Native Semantics / Zero Secondary Reinvention): forbid dummy mutex fences
    # and invented non-native GERBIL_BUILD_* toggle env vars.
    for m in DUMMY_MUTEX_FENCE_RE.finditer(cleaned):
        ln = cleaned.count("\n", 0, m.start()) + 1
        errors.append(
            f"src/{rel_path}:L{ln}: [Rule 4b] dummy mutex fence `{m.group(0).strip()}` "
            f"(use native `(__atomic-fence! (__memory-order-code release))`)"
        )
    for m in GERBIL_BUILD_ENV_RE.finditer(cleaned):
        env_name = m.group(0)
        if env_name not in ALLOWED_GERBIL_BUILD_ENVS:
            ln = cleaned.count("\n", 0, m.start()) + 1
            errors.append(
                f"src/{rel_path}:L{ln}: [Rule 4b] non-native env var `{env_name}` "
                f"(use native semantics; do not invent extra GERBIL_BUILD_* toggles)"
            )

    # Rule 4c (Zero AI Defensive Programming Bloat): forbid silent exception swallowers in core modules.
    is_strict_core = (
        any(rel_path.startswith(p) for p in STRICT_NO_SWALLOW_PREFIXES)
        or rel_path in STRICT_NO_SWALLOW_FILES
    )
    if is_strict_core:
        for m in SILENT_SWALLOW_LAMBDA_RE.finditer(cleaned):
            ln = cleaned.count("\n", 0, m.start()) + 1
            errors.append(
                f"src/{rel_path}:L{ln}: [Rule 4c] silent exception swallower `{m.group(0).strip()}` "
                f"in core module (let invariant violations surface instead of masking them)"
            )
        if not rel_path.startswith("gerbil/runtime/"):
            for m in SILENT_SWALLOW_FALSE_RE.finditer(cleaned):
                ln = cleaned.count("\n", 0, m.start()) + 1
                errors.append(
                    f"src/{rel_path}:L{ln}: [Rule 4c] silent `(with-catch false ...)` "
                    f"in core module (let invariant violations surface instead of masking them)"
                )

    # Rule 4d (No Secondary Reinvention / Native-First Fidelity — Checklist #10):
    #   - NEVER reinvent a userspace Fiber / continuation scheduler on top of Gambit's
    #     native M:N green-thread runtime (`make-thread` / `:std/sync/nursery` /
    #     `:std/actor/nursery` / `:std/sync/completion`). ZERO exemptions outside `std/control/`!
    #   - NEVER introduce duplicate lockfiles (`gerbil.lock`) or parallel build/test
    #     entrypoints that bypass upstream `manifest.lock` / `gerbil build` / `gerbil test`.
    if not rel_path.startswith("std/control/"):
        for m in re.finditer(r"\(\s*define-effect\b|\bEffectContinuation\b", cleaned):
            ln = cleaned.count("\n", 0, m.start()) + 1
            errors.append(
                f"src/{rel_path}:L{ln}: [Rule 4d] forbidden userspace Fiber/effect scheduler "
                f"`{m.group(0).strip()}` (use Gambit native M:N green threads + `:std/sync/nursery` / `:std/sync/completion`)"
            )
    if rel_path.startswith("std/make/") or rel_path.startswith("tools/"):
        if '"gerbil.lock"' in cleaned:
            errors.append(
                f"src/{rel_path}: [Rule 4d] forbidden secondary lockfile `gerbil.lock` "
                f"(use upstream native `manifest.lock`)"
            )

    # Rule 3u (OpenSSL 3 SMP FFI Init Gate): libcrypto.ss must serialize OpenSSL 3
    # global namemap initialization via once-init (`pthread_once` / `CRYPTO_THREAD_run_once`)
    # and resolve hot digests via cached `EVP_MD_fetch` to prevent 12-core STW-GC /
    # `ossl_namemap_stored` rwlock deadlocks.
    if rel_path == "std/crypto/libcrypto.ss":
        has_ossl_once = all(
            req in text
            for req in ("CRYPTO_THREAD_run_once", "ffi_ossl3_ensure_init", "ffi_ossl3_resolve_md", "EVP_MD_fetch", "c-initialize")
        )
        has_pthread_once = all(
            req in text
            for req in ("pthread_once", "ffi_libcrypto_once", "ffi_rand_mutex", "EVP_MD_fetch")
        )
        if not (has_ossl_once or has_pthread_once):
            errors.append(
                f"src/{rel_path}: [Rule 3u] missing required OpenSSL 3 SMP once-init & EVP_MD_fetch primitives"
            )

    # Rule 3v (M1 VFS & Memo Scaling / Zero-Nested-Lock Gate):
    #   - std/make/vfs.ss must NEVER invoke global-locked `path-normalize` on hot paths
    #     and must use sharded tables (`+vfs-shards+`) + lock-free `atomic-fxbox` epoch.
    #   - std/make/memo.ss must NEVER nest `MemoEngine-mx` -> `vfs-durability-last-changed`
    #     or `MemoEngine-mx` -> `memo-get-or-create-entry!`, and must expose `memo-need-all`.
    if rel_path == "std/make/vfs.ss":
        if re.search(r"\(\s*path-normalize\b", cleaned):
            errors.append(
                f"src/{rel_path}: [Rule 3v] forbidden `(path-normalize ...)` in SnapshotVFS "
                f"(causes 12-core realpath/getcwd lock serialization; use `vfs-canonicalize-path`)"
            )
        for req in ("+vfs-shards+", "VfsShard", "epoch-box"):
            if req not in cleaned:
                errors.append(
                    f"src/{rel_path}: [Rule 3v] missing required lock-striped/atomic VFS construct `{req}`"
                )
    if rel_path == "std/make/memo.ss":
        for req in ("+memo-shards+", "memo-need-all", "with-nursery", "make-completion", "current-memo-ctx", "memo-try-fast-hit"):
            if req not in cleaned:
                errors.append(
                    f"src/{rel_path}: [Rule 3v] missing required native M:N Memo construct `{req}`"
                )
        for m in re.finditer(r"\(\s*with-lock\s+\(\s*MemoEngine-mx\b", cleaned):
            lock_sexp = extract_balanced_sexp(cleaned, m.start())
            if "vfs-durability-last-changed" in lock_sexp:
                ln = cleaned.count("\n", 0, m.start()) + 1
                errors.append(
                    f"src/{rel_path}:L{ln}: [Rule 3v] nested VFS call `vfs-durability-last-changed` "
                    f"inside `MemoEngine-mx` (snapshot tiers once into MemoSession)"
                )
            if "memo-get-or-create-entry!" in lock_sexp:
                ln = cleaned.count("\n", 0, m.start()) + 1
                errors.append(
                    f"src/{rel_path}:L{ln}: [Rule 3v] nested shard lock `memo-get-or-create-entry!` "
                    f"inside `MemoEngine-mx` (resolve/create entry before acquiring MemoEngine-mx)"
                )

    # Rule 3w (M2 CAS & Broker Static Model-35/36 Binding):
    #   - std/make/cas.ss must use sharded tables (+cas-shards+), atomic tmp+rename,
    #     read-only chmod (0444/0555), clonefile/hardlink materialization, and active-leases GC guard.
    #   - std/make/broker.ss must build on native :std/sync/semaphore + :std/os/process,
    #     enforce exact-once CAS lease release, and expose broker-memo-hooks capacity delegation.
    if rel_path == "std/make/cas/store.ss":
        for req in ("+cas-shards+", "ffi_cas_clonefile", "ffi_cas_link", "ffi_cas_chmod", "active-leases", "rename-file"):
            if req not in text:
                errors.append(
                    f"src/{rel_path}: [Rule 3w] missing required Model-35 CAS construct `{req}`"
                )
    if rel_path == "std/make/broker.ss":
        for req in ("make-semaphore", "semaphore-acquire!", "semaphore-release!", "start-process!", "broker-memo-hooks", "atomic-fxbox-compare-and-swap!"):
            if req not in cleaned:
                errors.append(
                    f"src/{rel_path}: [Rule 3w] missing required Model-36 Broker construct `{req}`"
                )

    # Rule 3x (M3 Multi-Phase CompilerGraph Static Model-39 Binding):
    #   - std/make/compiler-graph.ss must bind gerbil-version-string + system-type-string into
    #     its Merkle key, separate interface-digest from macro-digest, fan out via memo-need-all,
    #     run compile-module with parallel: #f under B4 Broker, and materialize CAS hits before return.
    if rel_path == "std/make/compiler-graph.ss":
        for req in ("gerbil-version-string", "interface-digest", "macro-digest", "memo-need-all", "call-with-compilation-output", "gsc-compile-dynamic-file", "cas-materialize-manifest!", "cas-publish-manifest!", "broker-memo-key-hooks"):
            if req not in cleaned:
                errors.append(
                    f"src/{rel_path}: [Rule 3x] missing required Model-39 CompilerGraph construct `{req}`"
                )

    # Rule 3y (M4 Hermetic Test Engine Static Model-37 Binding):
    #   - std/make/test-engine.ss must bind gerbil-version-string + system-type-string into
    #     test Merkle keys, auto-classify OS-global capabilities (:std/os/signal, :std/os/process,
    #     :std/foreign), route isolated tests through B4 broker-run-process, isolate pure tests in
    #     thread-groups with quarantine, and cache ONLY passing verdicts in B3 CAS.
    if rel_path == "std/make/test-engine.ss":
        for req in ("gerbil-version-string", "system-type-string", "broker-run-process", "cas-lookup-manifest", "cas-publish-manifest!", "memo-need-all", "make-thread-group", ":std/os/signal", ":std/os/process", ":std/foreign"):
            if req not in cleaned:
                errors.append(
                    f"src/{rel_path}: [Rule 3y] missing required Model-37 HermeticTestEngine construct `{req}`"
                )

    # Rule 3z (M5 Workspace Daemon Static Model-38 Binding):
    #   - std/make/daemon.ss must acquire an exclusive workspace flock (LOCK_EX) to prevent
    #     split-brain, use native kernel watch (kqueue EVFILT_VNODE / inotify IN_Q_OVERFLOW),
    #     recover via full stat rescan on overflow/revoke, enforce monotonic epoch gating against
    #     stale queued events, and cancel+drain active epochs (broker-physical-running == 0)
    #     before publishing the next epoch or releasing client disconnect.
    if rel_path == "std/make/daemon.ss":
        for req in ("flock", "LOCK_EX", "EVFILT_VNODE", "EV_EOF", "NOTE_REVOKE", "IN_Q_OVERFLOW", "broker-physical-running", "make-thread-group", "compiler-graph-build!", "hermetic-test-run!", "memo-evict-values!", "##gc", "##process-statistics", "wd-try-fast-hit", "wd-all-tests-passed?"):
            if req not in cleaned:
                errors.append(
                    f"src/{rel_path}: [Rule 3z] missing required Model-38/40 WorkspaceDaemon construct `{req}`"
                )

    # Rule 3aa (M6 Multi-Package Workspace DAG & Executable CAS Static Model-40 Binding):
    #   - std/make/workspace.ss must enforce deterministic Kahn topological validation
    #     (WorkspaceCycleError), cross-package Early Cutoff (`pkg-iface` vs `pkg-full`),
    #     parallel fan-out (`memo-need-all`), single global broker sharing, and runtime-digest
    #     forwarding to executable CAS (`compiler-graph-build-exes!`).
    #   - std/make/compiler-graph.ss must provide content-addressed executable builds
    #     (`compiler-graph-build-exes!`, `compiler-graph-pkg-digests`) binding transitive
    #     runtime output digests and flags into the CAS key under `broker-with-cpu`.
    if rel_path == "std/make/workspace.ss":
        for req in ("WorkspaceCycleError", "workspace-graph-topo-layers", "memo-need-all", "pkg-iface", "pkg-full", "compiler-graph-build!", "compiler-graph-build-exes!", "compiler-graph-pkg-digests"):
            if req not in cleaned:
                errors.append(
                    f"src/{rel_path}: [Rule 3aa] missing required Model-40 WorkspaceGraph construct `{req}`"
                )
    if rel_path == "std/make/compiler-graph.ss":
        for req in ("compiler-graph-build-exes!", "compiler-graph-pkg-digests", "compile-exe", "broker-with-credit", "execute-pending-compile-jobs!", "abort-pending-compile-jobs!"):
            if req not in cleaned:
                errors.append(
                    f"src/{rel_path}: [Rule 3aa/3ab] missing required Model-40/41 Executable CAS construct `{req}`"
                )

    # Rule 3ab (M7 Zero-Trust Remote CAS Sync & Monorepo Multi-Root Daemon Model-41 Binding):
    #   - std/make/cas.ss must provide verified remote sync (`cas-sync-push!`, `cas-sync-pull!`,
    #     `cas-copy-verified-blob!`, `cas-transfer-manifest!`) verifying SHA-256 on every pulled blob
    #     before publishing manifests atomically last.
    #   - std/make/daemon.ss must support multi-package `workspace-graph` attachment watching all
    #     package roots (`workspace-graph-package-roots`) under one exclusive flock.
    if rel_path == "std/make/cas/remote.ss":
        for req in ("cas-list-manifests", "cas-copy-verified-blob!", "cas-transfer-manifest!", "cas-sync-push!", "cas-sync-pull!"):
            if req not in cleaned:
                errors.append(
                    f"src/{rel_path}: [Rule 3ab] missing required Model-41 Remote CAS Sync construct `{req}`"
                )
    if rel_path == "std/make/daemon.ss":
        for req in ("workspace-graph-package-roots", "workspace-graph-build!", "workspace-graph-advance-epoch!"):
            if req not in cleaned:
                errors.append(
                    f"src/{rel_path}: [Rule 3ab] missing required Model-41 Monorepo Daemon construct `{req}`"
                )

    # Rule 3ac: Model 42 (exe_object_cas_and_readthrough_mirror.qnt) binding:
    #   - driver.ss must expose the stage0-safe `exe-obj-cache:` callback hook in compile-exe;
    #   - compiler-graph.ss must provide `cg-make-exe-obj-cache-hook` with direct .scm hashing
    #     and atomic (.c, .o) CAS pair commit;
    #   - cas.ss must provide transparent read-through (`remote-store`) and write-through
    #     (`write-through?`) mirror support verified via zero-trust SHA-256;
    #   - workspace.ss must expose zero-config `workspace-discover-packages` &
    #     `open-discovered-workspace` validated via Kahn's cycle check.
    if rel_path == "gerbil/compiler/driver.ss":
        if "exe-obj-cache:" not in cleaned:
            errors.append(
                f"src/{rel_path}: [Rule 3ac] missing required Model-42 `exe-obj-cache:` hook"
            )
    if rel_path == "std/make/compiler-graph.ss":
        for req in ("cg-make-exe-obj-cache-hook", "exe-obj-cache:", "read-file-u8vector"):
            if req not in cleaned:
                errors.append(
                    f"src/{rel_path}: [Rule 3ac] missing required Model-42 per-object exe CAS construct `{req}`"
                )
    if rel_path == "std/make/cas/store.ss":
        for req in ("remote-store", "write-through?", "cas-lookup-manifest-local", "remote-hits:"):
            if req not in cleaned:
                errors.append(
                    f"src/{rel_path}: [Rule 3ac] missing required Model-42 read-through/write-through CAS construct `{req}`"
                )
    if rel_path == "std/make/workspace.ss":
        for req in ("workspace-discover-packages", "open-discovered-workspace", "wg-parse-build-script-static"):
            if req not in cleaned:
                errors.append(
                    f"src/{rel_path}: [Rule 3ac] missing required Model-42 auto-discovery construct `{req}`"
                )

    # Rule 3ad: Model 43 (http_cas_transport_and_monorepo_test_guard.qnt) binding:
    #   - cas.ss must provide zero-trust HTTP/1.1 REST Remote CAS client (`CasHttpRemote`,
    #     `cas-http-push-manifest!`, `cas-http-pull-manifest!`, `expected-digest:`);
    #   - cas-http.ss must enforce 400 SHA-256 upload check & 412 dangling manifest check;
    #   - test-engine.ss & workspace.ss must bind transitive runtime digest (`extra-dep-digest:`)
    #     into cross-package test keys and fan out package tests in parallel (`with-nursery`);
    #   - gxpkg.ss must expose the zero-config `workspace` monorepo CLI (`open-discovered-workspace`).
    if rel_path == "std/make/cas/remote.ss":
        for req in ("CasHttpRemote", "cas-http-push-manifest!", "cas-http-pull-manifest!", "expected-digest:"):
            if req not in cleaned:
                errors.append(
                    f"src/{rel_path}: [Rule 3ad] missing required Model-43 HTTP CAS client construct `{req}`"
                )
    if rel_path == "std/make/cas-http.ss":
        for req in ("start-cas-http-server!", "CasDigestMismatchError?", "CasMissingBlobError?", "+status-412+"):
            if req not in cleaned:
                errors.append(
                    f"src/{rel_path}: [Rule 3ad] missing required Model-43 HTTP CAS server construct `{req}`"
                )
    if rel_path == "std/make/test-engine.ss":
        if "extra-dep-digest:" not in cleaned:
            errors.append(
                f"src/{rel_path}: [Rule 3ad] missing required Model-43 `extra-dep-digest:` cross-pkg test key binding"
            )
    if rel_path == "std/make/workspace.ss":
        for req in ("extra-dep-digest:", "wg-reload-changed-runtime-modules!", "with-nursery", "workspace-graph-cancel-active!"):
            if req not in cleaned:
                errors.append(
                    f"src/{rel_path}: [Rule 3ad] missing required Model-43 monorepo test guard construct `{req}`"
                )

    # Rule 3ae: Model 44 (http_cas_rbac_parallel_sync_and_pkg_deps.qnt) binding:
    #   - cas.ss must provide Bearer auth-token support & parallel nursery bulk sync (`cas-for-each-parallel`);
    #   - cas-http.ss must enforce constant-time Bearer RBAC (`cas-http-check-auth`, +status-401+, +status-403+);
    #   - workspace.ss must export `workspace-parse-build-script-static` for hybrid gxpkg in-process builds;
    #   - gxpkg.ss must provide two-phase concurrent `pkg-fetch-graph!` + `pkg-build-graph!` with single-flight
    #     diamond deduplication and shared cross-project CAS (zero redundant `workspace` subcommand!).
    if rel_path == "std/make/cas/remote.ss":
        for req in ("auth-token:", "cas-for-each-parallel", "with-nursery"):
            if req not in cleaned:
                errors.append(
                    f"src/{rel_path}: [Rule 3ae] missing required Model-44 HTTP auth/parallel-sync construct `{req}`"
                )
    if rel_path == "std/make/cas-http.ss":
        for req in ("cas-http-token-equal?", "cas-http-check-auth", "+status-401+", "+status-403+"):
            if req not in cleaned:
                errors.append(
                    f"src/{rel_path}: [Rule 3ae] missing required Model-44 HTTP CAS RBAC construct `{req}`"
                )
    if rel_path == "std/make/workspace.ss":
        if "workspace-parse-build-script-static" not in cleaned:
            errors.append(
                f"src/{rel_path}: [Rule 3ae] missing required Model-44 `workspace-parse-build-script-static`"
            )
    if rel_path == "tools/gxpkg.ss":
        for req in ("pkg-fetch-graph!", "pkg-build-graph!", "workspace-parse-build-script-static", "pkg-shared-cas-dir"):
            if req not in cleaned:
                errors.append(
                    f"src/{rel_path}: [Rule 3ae] missing required Model-44 two-phase concurrent `gxpkg` construct `{req}`"
                )

    # Rule 3af: Model 45 (manifest_lock_and_unified_build_attach.qnt) binding:
    #   - gxpkg.ss must provide deterministic `manifest.lock` (`pkg-manifest-lock-read`, `pkg-manifest-lock-write!`),
    #     `--frozen` drift rejection (`pkg-deps-frozen?`), atomic watch-safe `pkg-write-file-if-changed!` (no kqueue
    #     storm on unchanged `manifest.ss`), and live daemon `(ping)` probe (`pkg-try-daemon-port`,
    #     `pkg-build-has-daemon-override?`) for unified `gerbil build` auto-attach!
    if rel_path == "tools/gxpkg.ss":
        for req in (
            "pkg-manifest-lock-read",
            "pkg-manifest-lock-write!",
            "pkg-deps-frozen?",
            "pkg-write-file-atomic!",
            "pkg-write-file-if-changed!",
            "pkg-try-daemon-port",
            "pkg-build-has-daemon-override?",
        ):
            if req not in cleaned:
                errors.append(
                    f"src/{rel_path}: [Rule 3af] missing required Model-45 lockfile/unified-build construct `{req}`"
                )

    # Rule 3ag: Model 46 (gxtest_unified_cas_and_daemon_attach.qnt) binding:
    #   - gxtest.ss must provide live daemon `(ping)` probe (`gxtest-try-daemon-port`),
    #     workspace target-scope check (`gxtest-daemon-target-ids`), relocatable cross-machine
    #     CAS key normalization (`gxtest-relocatable-path`), verified pass-only Remote CAS
    #     (`gxtest-cas-hit?`, `gxtest-cas-publish-pass!`), and hidden dot-dir skip in recursive discovery!
    if rel_path == "tools/gxtest.ss":
        for req in (
            "gxtest-try-daemon-port",
            "gxtest-daemon-target-ids",
            "gxtest-relocatable-path",
            "gxtest-cas-hit?",
            "gxtest-cas-publish-pass!",
            '(string-prefix? "." arg)',
        ):
            if req not in cleaned:
                errors.append(
                    f"src/{rel_path}: [Rule 3ag] missing required Model-46 unified gxtest construct `{req}`"
                )

    # Rule 3ah: Model 47 (asymmetric_broker_rss_cap_and_hybrid_gxtest.qnt) binding:
    #   - broker.ss must provide native P-core & RAM introspection (`broker-host-perf-cores`,
    #     `broker-host-total-mem-mb`), P-core VP cap (`broker-ensure-smp-vps!`), and dual-dimension
    #     CPU+RSS admission (`broker-acquire-mem!`, `broker-memo-key-hooks`);
    #   - driver.ss must bound persistent `gsc -i` workers (`gsc-worker-pool-cap`,
    #     `gsc-worker-pool-active-count`) and reclaim worker heap (`(##gc)`);
    #   - compiler-graph.ss & daemon.ss must drain idle `gsc` workers (`gsc-worker-pool-shutdown!`);
    #   - gxtest.ss must provide capability-aware hybrid scheduler (`test-file-requires-process?`,
    #     `run-hybrid-tests`) with P-core VP capping (`broker-host-perf-cores`).
    if rel_path == "std/make/broker.ss":
        for req in (
            "broker-host-perf-cores",
            "broker-host-total-mem-mb",
            "broker-ensure-smp-vps!",
            "broker-acquire-mem!",
            "broker-memo-key-hooks",
        ):
            if req not in cleaned:
                errors.append(
                    f"src/{rel_path}: [Rule 3ah] missing required Model-47 asymmetric/RSS broker construct `{req}`"
                )
    if rel_path == "gerbil/compiler/driver.ss":
        for req in ("gsc-worker-pool-cap", "gsc-worker-pool-active-count", "(##gc)"):
            if req not in cleaned:
                errors.append(
                    f"src/{rel_path}: [Rule 3ah] missing required Model-47 bounded gsc-pool construct `{req}`"
                )
    if rel_path in ("std/make/compiler-graph.ss", "std/make/daemon.ss"):
        if "gsc-worker-pool-shutdown!" not in cleaned:
            errors.append(
                f"src/{rel_path}: [Rule 3ah] missing required Model-47 post-wave `gsc-worker-pool-shutdown!` drain"
            )
    if rel_path == "tools/gxtest.ss":
        for req in ("broker-host-perf-cores", "test-file-requires-process?", "run-hybrid-tests"):
            if req not in cleaned:
                errors.append(
                    f"src/{rel_path}: [Rule 3ah] missing required Model-47 hybrid gxtest construct `{req}`"
                )

    # Rule 3ai: Model 48 (self_hosting_incremental_build_pipeline.qnt) binding:
    #   - std/make.ss must cap VPs to P-cores (`make-host-perf-cores`) and memoize
    #     `shell-config` (`+shell-config-cache+`);
    #   - std/build.ss must verify compiled-make freshness against `bundle` and `make-scm`
    #     (avoiding Model 32 `.ssi` cutoff trap);
    #   - tools/build-aot.ss must check per-tool incremental freshness (`aot-tool-fresh?`,
    #     `write-aot-tool-sig!`) before spawning temp staging rebuilds.
    if rel_path == "std/make.ss":
        for req in ("make-host-perf-cores", "+shell-config-cache+"):
            if req not in cleaned:
                errors.append(
                    f"src/{rel_path}: [Rule 3ai] missing required Model-48 self-build construct `{req}`"
                )
    if rel_path == "std/build.ss":
        for req in ("(file-newer? core-ssi bundle)", "(file-newer? src make-scm)"):
            if req not in cleaned:
                errors.append(
                    f"src/{rel_path}: [Rule 3ai] missing required Model-48 compiled-make cutoff guard `{req}`"
                )
    if rel_path == "tools/build-aot.ss":
        for req in ("aot-tool-fresh?", "write-aot-tool-sig!"):
            if req not in cleaned:
                errors.append(
                    f"src/{rel_path}: [Rule 3ai] missing required Model-48 incremental AOT construct `{req}`"
                )

    # Rule 3aj: Model 49 (native_mn_memo_and_fastpath_db.qnt) binding:
    #   - std/make/broker.ss must implement thread-local native M:N capacity delegation
    #     (`current-broker-lease-slot`, `broker-with-credit-released`);
    #   - std/make.ss must implement stat-validated fastpath DB (`load-make-fastpath-db`,
    #     `save-make-fastpath-db!`, `fastpath-stat-stable?`) and selective coordinator subgraph
    #     (`spec-fastpath-inspect`).
    if rel_path == "std/make/broker.ss":
        for req in ("current-broker-lease-slot", "broker-with-credit-released"):
            if req not in cleaned:
                errors.append(
                    f"src/{rel_path}: [Rule 3aj] missing required Model-49 native capacity delegation construct `{req}`"
                )
    if rel_path == "std/make.ss":
        for req in ("load-make-fastpath-db", "save-make-fastpath-db!", "fastpath-stat-stable?", "spec-fastpath-inspect"):
            if req not in cleaned:
                errors.append(
                    f"src/{rel_path}: [Rule 3aj] missing required Model-49 fastpath DB / selective coordinator construct `{req}`"
                )

    # Rule 3ak: Model 50 (incremental_libdir_resolution_and_bundle_stamp.qnt) binding:
    #   - std/make.ss must implement sound selective `libdir`-before-`srcdir` resolution
    #     with `set-load-path!` unwind-protect restore, pre-expansion active-dep wait,
    #     and post-expansion hidden-import re-expand guard (`completed-ids`, `spec-active-import-hints`);
    #   - build/build-bundle.ss must advance the verified `link-sig-path` stamp when
    #     `bundle-up-to-date?` is true without touching `final-out`;
    #   - tools/build-aot.ss must export/expose `build-aot-tools!` for single-VM `build_tools`.
    if rel_path == "std/make.ss":
        for req in ("set-load-path!", "completed-ids", "spec-active-import-hints"):
            if req not in cleaned:
                errors.append(
                    f"src/{rel_path}: [Rule 3ak] missing required Model-50 libdir-first / hidden-import guard construct `{req}`"
                )
    if rel_path == "build/build-bundle.ss":
        if "write-bundle-link-sig!" not in cleaned:
            errors.append(
                f"src/{rel_path}: [Rule 3ak] missing required Model-50 `write-bundle-link-sig!` verified-stamp advance"
            )
    if rel_path == "tools/build-aot.ss":
        if "build-aot-tools!" not in cleaned:
            errors.append(
                f"src/{rel_path}: [Rule 3ak] missing required Model-50 single-VM `build-aot-tools!` entry"
            )

    # Rule 3al: Model 51 (single_vm_bundle_lazy_script_and_stage_fastpaths.qnt) binding:
    #   - std/build-script.ss must lazily load extended B1-B7 modules via native
    #     `import-module` (`bs-resolve`) instead of eagerly importing heavy
    #     `:std/make/{cas,cas-http,compiler-graph,test-engine,daemon,vfs}` at module load;
    #   - build/build-bundle.ss must accept `--after-plan` to run `execute-compilation-output`
    #     then `build-bundle` sequentially in a single `gxi` VM;
    #   - build/build-libgerbil.ss must resolve `../std/build-spec.ss` relative to
    #     `(this-source-file)` (`+build-libgerbil-dir+`) rather than broken cwd-relative paths.
    if rel_path == "std/build-script.ss":
        if "bs-resolve" not in cleaned or "import-module" not in cleaned:
            errors.append(
                f"src/{rel_path}: [Rule 3al] missing required Model-51 lazy extended-module loader (`bs-resolve` / `import-module`)"
            )
        m_imp = re.search(r"\(import\b[^)]*\)", cleaned)
        if m_imp:
            for forbidden in (
                ":std/make/cas-http",
                ":std/make/daemon",
                ":std/make/test-engine",
                ":std/make/compiler-graph",
                ":std/make/cas",
                ":std/make/vfs",
            ):
                if forbidden in m_imp.group(0):
                    errors.append(
                        f"src/{rel_path}: [Rule 3al] forbidden eager top-level import `{forbidden}` "
                        f"(must be lazily loaded via `bs-resolve` only when extended commands run)"
                    )

    # Rule 3am: Model 52 (hybrid_gxtest_concurrent_overlap_and_stdlib_lang_fastpaths.qnt) binding:
    #   - tools/gxtest.ss must partition hybrid pure+proc concurrency within host P-cores &
    #     RAM budget (`gxtest-mem-proc-cap`, `gxtest-hybrid-budget`), use lock-free atomic
    #     receipt sequence numbering (`make-atomic-fxbox`), and reuse precomputed cache keys
    #     (`precomputed-ctx`) across concurrent pure+proc phases.
    if rel_path == "tools/gxtest.ss":
        for req in ("gxtest-mem-proc-cap", "gxtest-hybrid-budget", "make-atomic-fxbox", "precomputed-ctx"):
            if req not in cleaned:
                errors.append(
                    f"src/{rel_path}: [Rule 3am] missing required Model-52 concurrent hybrid gxtest construct `{req}`"
                )
        if "gxtest-worker-gambopt" not in cleaned:
            errors.append(
                f"src/{rel_path}: [Rule 3an] missing required Model-53 `gxtest-worker-gambopt` worker VP clamping construct"
            )
        for req in ("cache-digest-db-lookup-dur", "cache-digest-db-record-dur!"):
            if req not in cleaned:
                errors.append(
                    f"src/{rel_path}: [Rule 3ao] missing required Model-54 duration-history LPT construct `{req}`"
                )

    # Rule 3an/3ap: Model 53 & Model 55 binding:
    #   - gerbil/runtime/mop.ss must use lock-free RCU copy-on-write snapshot publication
    #     for both `__shadow-classes` (`__shadow-classes-cell`) and `__method-specializers`
    #     (`__method-specializers-cell`, `__method-specializers-lock`, forbidding locked
    #     `make-method-specializer-table/lock` read paths).
    if rel_path == "gerbil/runtime/mop.ss":
        for req in ("__shadow-classes-cell", "raw-table-copy", "__atomic-slot-load", "__atomic-slot-exchange!"):
            if req not in cleaned:
                errors.append(
                    f"src/{rel_path}: [Rule 3an] missing required Model-53 lock-free RCU shadow-class construct `{req}`"
                )
        for req in ("__method-specializers-cell", "__method-specializers-lock"):
            if req not in cleaned:
                errors.append(
                    f"src/{rel_path}: [Rule 3ap] missing required Model-55 lock-free RCU method-specializer construct `{req}`"
                )
        if "make-method-specializer-table/lock" in cleaned:
            errors.append(
                f"src/{rel_path}: [Rule 3ap] forbidden locked `make-method-specializer-table/lock` (must use lock-free RCU `__method-specializers-cell`)"
            )

    # Rule 3ao: Model 54 (split_std0_bundle_and_pcore_gxtest_lpt.qnt) binding:
    #   - gerbil/runtime/loader.ss must support lazy single-flight companion bundle loading
    #     (`__ensure-companion-bundle!`, `__loading-bundle-dir`, `libgerbil-std0.o1`) so
    #     libgerbil.dylib executables never dlopen duplicate std0 code while gxi loads it
    #     at most once on first :std/* demand with per-phase freshness checks.
    if rel_path == "gerbil/runtime/loader.ss":
        for req in ("__ensure-companion-bundle!", "__loading-bundle-dir", "libgerbil-std0.o1"):
            if req not in cleaned:
                errors.append(
                    f"src/{rel_path}: [Rule 3ao] missing required Model-54 split-bundle lazy loader construct `{req}`"
                )

    # Rule 3ap: Model 55 (rcu_method_specializer_module_registry_and_single_source_probes.qnt) binding:
    #   - gerbil/expander/module.ss must publish immutable RCU snapshots for `__module-registry`
    #     and `__module-pkg-cache` (`__module-registry-cell`, `__module-registry-publish!`,
    #     `__module-pkg-cache-cell`) with acquire/release ordering.
    #   - gerbil/compiler/base.ss is the single source of truth for `available-perf-cores`
    #     (forbidding duplicated `hw.perflevel0.physicalcpu` sysctl probes in std/make.ss and
    #     std/make/broker.ss).
    #   - std/make/daemon.ss is the single source of truth for `workspace-daemon-try-port`
    #     (forbidding duplicated `daemon.endpoint` parsing in tools/gxtest.ss and tools/gxpkg.ss).
    if rel_path == "gerbil/expander/module.ss":
        for req in ("__module-registry-cell", "__module-registry-publish!", "__module-pkg-cache-cell"):
            if req not in cleaned:
                errors.append(
                    f"src/{rel_path}: [Rule 3ap] missing required Model-55 lock-free RCU module-registry construct `{req}`"
                )
    if rel_path == "gerbil/compiler/base.ss":
        if "available-perf-cores" not in cleaned:
            errors.append(
                f"src/{rel_path}: [Rule 3ap] missing canonical Model-55 `available-perf-cores` P-core introspection primitive"
            )
    if rel_path in ("std/make.ss", "std/make/broker.ss"):
        if "hw.perflevel0.physicalcpu" in cleaned:
            errors.append(
                f"src/{rel_path}: [Rule 3ap] duplicated `hw.perflevel0.physicalcpu` sysctl probe (delegate to canonical `available-perf-cores` in `gerbil/compiler/base.ss`)"
            )
    if rel_path == "std/make/daemon.ss":
        if "workspace-daemon-try-port" not in cleaned:
            errors.append(
                f"src/{rel_path}: [Rule 3ap] missing canonical Model-55 `workspace-daemon-try-port` daemon liveness probe"
            )
    if rel_path in ("tools/gxtest.ss", "tools/gxpkg.ss"):
        if "daemon.endpoint" in cleaned:
            errors.append(
                f"src/{rel_path}: [Rule 3ap] duplicated `daemon.endpoint` probe (delegate to canonical `workspace-daemon-try-port` in `:std/make/daemon`)"
            )

    # Rule 3aq: Model 56 (worker_heap_cap_and_lazy_ssxi_inline_rules.qnt) binding:
    #   - std/make/broker.ss must provide canonical `broker-worker-heap-cap-kb` and
    #     `broker-worker-gambopt` for dynamic native Gambit per-worker heap ceilings (`h<KB>`)
    #     shared by `tools/gxtest.ss` and `std/make/test-engine.ss`.
    #   - gerbil/compiler/optimize.ss must support lazy single-flight inline-rule registration
    #     (`ssxi-make-lazy-inline-rule`, `declare-inline-rule!`, `declare-inline-rules!`) in
    #     `optimizer-load-declarative-ssxi!` so all .ssxi.ss files take the fast path.
    if rel_path == "std/make/broker.ss":
        for req in ("broker-worker-heap-cap-kb", "broker-worker-gambopt"):
            if req not in cleaned:
                errors.append(
                    f"src/{rel_path}: [Rule 3aq] missing required Model-56 native per-worker heap cap construct `{req}`"
                )
    if rel_path in ("tools/gxtest.ss", "std/make/test-engine.ss"):
        for req in ("broker-worker-heap-cap-kb", "broker-worker-gambopt"):
            if req not in cleaned:
                errors.append(
                    f"src/{rel_path}: [Rule 3aq] missing required Model-56 canonical worker GAMBOPT heap cap delegation `{req}`"
                )
    if rel_path == "gerbil/compiler/optimize.ss":
        for req in ("ssxi-make-lazy-inline-rule", "declare-inline-rule!", "declare-inline-rules!"):
            if req not in cleaned:
                errors.append(
                    f"src/{rel_path}: [Rule 3aq] missing required Model-56 lazy declarative .ssxi inline-rule construct `{req}`"
                )

    # Rule 3ar: Model 57 (gsc_worker_memory_bound_and_daemon_exe_parity.qnt) binding:
    #   - gerbil/compiler/base.ss is the single authoritative source of `available-host-mem-mb`,
    #     `worker-heap-cap-kb`, `worker-gambopt`, and `env-with-worker-gambopt` (Rule 4d).
    #   - std/make/broker.ss must delegate to those canonical helpers instead of duplicating
    #     `hw.memsize` / `/proc/meminfo` probes.
    #   - gerbil/compiler/driver.ss must bound persistent `gsc -i` workers via
    #     `env-with-worker-gambopt` + `worker-heap-cap-kb` and self-recycle workers whose
    #     post-GC live heap exceeds watermark (`##process-statistics` + `##get-max-heap` +
    #     `gsc-worker-pool-recycle-count`).
    #   - std/make/daemon.ss must support `exe-specs` via `compiler-graph-build-exes!`.
    if rel_path == "gerbil/compiler/base.ss":
        for req in ("available-host-mem-mb", "worker-heap-cap-kb", "worker-gambopt", "env-with-worker-gambopt"):
            if req not in cleaned:
                errors.append(
                    f"src/{rel_path}: [Rule 3ar] missing canonical Model-57 single-source worker memory helper `{req}`"
                )
        if "/usr/sbin/sysctl" in cleaned:
            errors.append(
                f"src/{rel_path}: [Rule 3ar] hardcoded `/usr/sbin/sysctl` path breaks Nix/sandbox portability (resolve `sysctl` via PATH)"
            )
    if rel_path == "std/make/broker.ss":
        for forbidden in ("hw.memsize", "/proc/meminfo"):
            if forbidden in cleaned:
                errors.append(
                    f"src/{rel_path}: [Rule 3ar] duplicated `{forbidden}` host-memory probe (delegate to canonical `available-host-mem-mb` in `gerbil/compiler/base.ss`)"
                )
        for req in ("available-host-mem-mb", "worker-heap-cap-kb", "worker-gambopt"):
            if req not in cleaned:
                errors.append(
                    f"src/{rel_path}: [Rule 3ar] missing delegation to canonical Model-57 `{req}`"
                )
    if rel_path == "gerbil/compiler/driver.ss":
        for req in (
            "env-with-worker-gambopt",
            "worker-heap-cap-kb",
            "gsc-worker-pool-recycle-count",
            "##process-statistics",
            "##get-max-heap",
        ):
            if req not in cleaned:
                errors.append(
                    f"src/{rel_path}: [Rule 3ar] missing required Model-57 gsc worker memory-bound/recycle construct `{req}`"
                )
    if rel_path == "std/make/daemon.ss":
        for req in ("exe-specs", "compiler-graph-build-exes!"):
            if req not in cleaned:
                errors.append(
                    f"src/{rel_path}: [Rule 3ar] missing required Model-57 daemon executable parity construct `{req}`"
                )

    # Rule 3as: Model 58 (gxtest_capability_isolation_and_make_wave_reclaim.qnt) & Model 47
    # structural binding (closes the exact abstraction gap caught on downstream C-FFI suites):
    #   - tools/gxtest.ss must:
    #       1. Classify direct + transitive FFI / native-dylib / global-pool tests (`:std/ffi`,
    #          `begin-ffi`, `c-lambda`, `/ffi`, `/csrc/`, `shutdown-`, `gxtest-user-module-import?`);
    #       2. In `run-proc-phase!`, pass `isolate? = #t` (NEVER `#f`) to `run-isolated-tests`;
    #       3. In `run-pool-worker-actor!`, check `(test-file-requires-process? file` and route
    #          to `run-single-isolated!` BEFORE spawning/reusing any persistent `--worker-token`;
    #       4. In `run-worker`, check `lingering-th?` and post-GC `##process-statistics` vs
    #          `##get-max-heap` and emit `:recycle` then exit cleanly (`(if recycle? 0 (loop))`).
    #   - std/make.ss must:
    #       1. Define `bounded-import-module` acquiring `expand-sem` with `unwind-protect`
    #          release and ZERO `completion-wait!` / `channel-put` inside `bounded-import-module`;
    #       2. Trigger periodic `(##gc)` reclaim in `build-worker`.
    if rel_path == "tools/gxtest.ss":
        for req in (
            ":std/ffi",
            "begin-ffi",
            "c-lambda",
            "shutdown-",
            "/csrc/",
            "gxtest-user-module-import?",
            "test-file-requires-process?",
            "test-file-requires-fresh-process?",
            ":recycle",
            "lingering-th?",
            "##process-statistics",
            "##get-max-heap",
        ):
            if req not in cleaned:
                errors.append(
                    f"src/{rel_path}: [Rule 3as] missing required Model-58 capability isolation / worker recycle construct `{req}`"
                )
        m_proc_phase = re.search(
            r"\(def \(run-proc-phase!\)(.*?)\(if overlap\?", cleaned, re.S
        )
        if not m_proc_phase:
            errors.append(
                f"src/{rel_path}: [Rule 3as] missing `run-proc-phase!` in `run-hybrid-tests`"
            )
        else:
            pp_body = m_proc_phase.group(1)
            if re.search(r"proc-w\s+#f\s+#f\b", pp_body):
                errors.append(
                    f"src/{rel_path}: [Rule 3as] `run-proc-phase!` passes `isolate? = #f` for global-cap `proc-files` (must be `#t` to prevent cross-test persistent worker hangs)"
                )
            if not re.search(r"proc-w\s+#f\s+#t\b", pp_body):
                errors.append(
                    f"src/{rel_path}: [Rule 3as] `run-proc-phase!` must explicitly pass `isolate? = #t` (`proc-w #f #t`)"
                )
        m_pool_actor = re.search(
            r"\(def \(run-pool-worker-actor!.*?\(def \(run-isolated-worker-actor!",
            cleaned,
            re.S,
        )
        if not m_pool_actor:
            errors.append(
                f"src/{rel_path}: [Rule 3as] missing `run-pool-worker-actor!` definition"
            )
        else:
            pa_body = m_pool_actor.group(0)
            req_idx = pa_body.find("(test-file-requires-fresh-process? file")
            spawn_idx = pa_body.find("spawn-worker")
            if req_idx < 0 or (spawn_idx >= 0 and req_idx > spawn_idx):
                errors.append(
                    f"src/{rel_path}: [Rule 3as] `run-pool-worker-actor!` must guard with `(test-file-requires-fresh-process? file ...)` -> `run-single-isolated!` BEFORE `spawn-worker`/reuse"
                )
        m_run_worker = re.search(
            r"\(def \(run-worker\b.*?\(def \(run-tests\b", cleaned, re.S
        )
        if not m_run_worker or "(if recycle? 0 (loop))" not in m_run_worker.group(0):
            errors.append(
                f"src/{rel_path}: [Rule 3as] `run-worker` must exit cleanly on `:recycle` (`(if recycle? 0 (loop))`)"
            )
    if rel_path == "std/make.ss":
        for req in ("expand-sem", "bounded-import-module", "##gc"):
            if req not in cleaned:
                errors.append(
                    f"src/{rel_path}: [Rule 3as] missing required Model-58 bounded expansion / periodic reclaim construct `{req}`"
                )
        m_bim = re.search(
            r"\(def \(bs-bounded-import-module\b.*?semaphore-release!.*?\)\)\)", cleaned, re.S
        )
        if not m_bim:
            errors.append(
                f"src/{rel_path}: [Rule 3as] missing `bs-bounded-import-module` leaf-scoped helper"
            )
        else:
            bim_body = m_bim.group(0)
            if "unwind-protect" not in bim_body or "semaphore-release!" not in bim_body:
                errors.append(
                    f"src/{rel_path}: [Rule 3as] `bs-bounded-import-module` must release `expand-sem` inside `unwind-protect`"
                )
            for forbidden in ("completion-wait!", "channel-put"):
                if forbidden in bim_body:
                    errors.append(
                        f"src/{rel_path}: [Rule 3as] `bs-bounded-import-module` must NEVER hold `expand-sem` across `{forbidden}` (deadlock risk)"
                    )

    # Rule 3at: Model 59 (universal_exe_obj_cas_and_ffi_header_guard.qnt) binding:
    #   - std/make/cas.ss must provide the single authoritative `cas-make-exe-obj-cache-hook`
    #     with `cas-scm-has-c-include?` fail-closed C-FFI `#include`/`c-declare` bypass guard.
    #   - std/make/compiler-graph.ss must delegate `cg-make-exe-obj-cache-hook` to canonical
    #     `cas-make-exe-obj-cache-hook` (zero duplicated exe-obj CAS logic).
    #   - std/make.ss must lazily attach `exe-obj-cache:` ONLY on `exe:` compiles (never eager
    #     on library-only builds) and release its `CasLease` AFTER `(execute-pending-compile-jobs!)`.
    #   - gerbil/compiler/driver.ss must include `(gambuild-obj-config` in `obj-cc-sig` so CC/CFLAGS
    #     changes always invalidate cached executable `.o` objects.
    if rel_path == "std/make/cas/stat-index.ss":
        for req in ("cas-scm-has-c-include?", "cas-default-exe-abi-sig"):
            if req not in cleaned:
                errors.append(
                    f"src/{rel_path}: [Rule 3at] missing required Model-59 exe-obj CAS / FFI header guard `{req}`"
                )
    if rel_path == "std/make/cas/hooks.ss":
        if "cas-make-exe-obj-cache-hook" not in cleaned:
            errors.append(
                f"src/{rel_path}: [Rule 3at] missing required Model-59 `cas-make-exe-obj-cache-hook`"
            )
    if rel_path == "std/make/compiler-graph.ss":
        if "cas-make-exe-obj-cache-hook" not in cleaned:
            errors.append(
                f"src/{rel_path}: [Rule 3at] `cg-make-exe-obj-cache-hook` must delegate to canonical `cas-make-exe-obj-cache-hook` in `std/make/cas.ss`"
            )
    if rel_path == "std/make.ss":
        if "(import" in cleaned and ":std/make/cas" in cleaned.split("(export", 1)[0]:
            errors.append(
                f"src/{rel_path}: [Rule 3at] forbidden eager `(import ... :std/make/cas)` in `std/make.ss` (must lazy-load ONLY on `exe:` compiles)"
            )
        for req in ("current-make-exe-cas-state", "make-ensure-exe-obj-cache!", "exe-obj-cache:"):
            if req not in cleaned:
                errors.append(
                    f"src/{rel_path}: [Rule 3at] missing required Model-59 lazy exe-obj CAS construct `{req}`"
                )
        m_make_fn = re.search(
            r"\(def \(make buildspec \. rest\).*?\(def \(make-build",
            cleaned,
            re.S,
        )
        if not m_make_fn or "make-release-exe-cas!" not in m_make_fn.group(0):
            errors.append(
                f"src/{rel_path}: [Rule 3at] `make` must release scoped exe CAS lease via `make-release-exe-cas!` in `unwind-protect` AFTER `(execute-pending-compile-jobs!)`"
            )
    if rel_path == "gerbil/compiler/driver.ss":
        m_sep = re.search(
            r"\(let\* \(\(obj-cache \(pgetq exe-obj-cache: opts\)\).*?\(private \(create-temporary-directory",
            cleaned,
            re.S,
        )
        if not m_sep or "gambuild-obj-config" not in m_sep.group(0):
            errors.append(
                f"src/{rel_path}: [Rule 3at] `compile-executable-module/separate` must bind `(gambuild-obj-config ...)` into `obj-cc-sig` so CC/CFLAGS changes invalidate cached `.o`"
            )

    # Rule 3au: Model 60 (lazy_cas_http_and_decoupled_exe_stub_dag.qnt) binding:
    #   - std/make/cas.ss must NOT eagerly import `:std/net/http/client`, `:std/io`, or
    #     `:std/crypto/digest`; it must use native `:std/crypto/libcrypto` (`EVP_MD_CTX_new` +
    #     `foreign-release!` inside `unwind-protect`) and mutex-serialized once-only lazy HTTP
    #     loading (`+cas-http-client-mx+`, `cas-ensure-http-client!`, `(load-module "std/net/http/client")`).
    #   - gerbil/compiler/driver.ss must decouple executable stub compilation (`stub-ref`,
    #     `stub-hit?`, `generate-stub-c`, `compile-and-commit-stub-obj`), pass `output-c`
    #     (NOT `output-scm`) into `prepare-link`, and wire `stub-gen` -> `prep-deps` and
    #     `stub-obj` -> `link-deps`.
    if rel_path in (
        "std/make/cas.ss",
        "std/make/cas/store.ss",
        "std/make/cas/remote.ss",
        "std/make/cas/stat-index.ss",
        "std/make/cas/hooks.ss",
    ):
        hdr = cleaned.split("(export", 1)[0]
        for forbidden_imp in (":std/net/http/client", ":std/io", ":std/crypto/digest"):
            if forbidden_imp in hdr:
                errors.append(
                    f"src/{rel_path}: [Rule 3au] forbidden eager `{forbidden_imp}` import in `{rel_path}` (must stay zero-`:std/io` and lazy-load HTTP client on first `CasHttpRemote` op)"
                )
    if rel_path == "std/make/cas/store.ss":
        for req in (":std/crypto/libcrypto", "EVP_MD_CTX_new", "foreign-release!"):
            if req not in cleaned:
                errors.append(
                    f"src/{rel_path}: [Rule 3au] missing required Model-60 native libcrypto construct `{req}`"
                )
    if rel_path == "std/make/cas/remote.ss":
        for req in ("+cas-http-client-mx+", "cas-ensure-http-client!", '(load-module "std/net/http/client")'):
            if req not in cleaned:
                errors.append(
                    f"src/{rel_path}: [Rule 3au] missing required Model-60 lazy HTTP construct `{req}`"
                )
    if rel_path == "gerbil/compiler/driver.ss":
        m_stub = re.search(
            r"\(stub-ref \(path-strip-directory.*?\(def \(link-executable\)",
            cleaned,
            re.S,
        )
        if not m_stub:
            errors.append(
                f"src/{rel_path}: [Rule 3au] missing Model-60 decoupled/CAS-cached executable stub (`stub-ref`/`stub-hit?`/`generate-stub-c`/`compile-and-commit-stub-obj`)"
            )
        else:
            stub_body = m_stub.group(0)
            for req in ("stub-hit?", "generate-stub-c", "compile-and-commit-stub-obj"):
                if req not in stub_body:
                    errors.append(
                        f"src/{rel_path}: [Rule 3au] missing required Model-60 decoupled stub construct `{req}` in `compile-executable-module/separate`"
                    )
            if ('"-preload" output-c' not in stub_body
                    and "gsc-link-incremental (gerbil-gsc) libgerbil_-c plan-c [output-c]" not in stub_body):
                errors.append(
                    f"src/{rel_path}: [Rule 3au] missing required Model-60 decoupled stub preload `output-c` in `compile-executable-module/separate`"
                )
            if '"-preload" output-scm' in stub_body or "[output-scm]" in stub_body:
                errors.append(
                    f"src/{rel_path}: [Rule 3au] `prepare-link` must pass pre-generated `output-c` (not `output-scm`) so stub compilation is decoupled from `gsc -link`"
                )
        m_dag = re.search(
            r"\(stub-gen\b.*?\(add-compile-job! link-executable",
            cleaned,
            re.S,
        )
        if not m_dag or "prep-deps" not in m_dag.group(0) or "link-deps" not in m_dag.group(0):
            errors.append(
                f"src/{rel_path}: [Rule 3au] parallel executable DAG must wire `stub-gen` -> `prep-deps` and `stub-obj` -> `link-deps`"
            )

    # Rule 3av: Model 61 (merkle_link_info_cas_and_zero_io_make_stack.qnt) binding:
    #   - std/make/cas.ss must provide stat-validated `cas-file-sha256-memo`, fail-closed
    #     `cas-extract-c-linker-info`, `-warnings` bypass, and 5-slot exe-obj CAS hook
    #     (`link-lookup-fn` / `link-commit-fn`).
    #   - gerbil/compiler/driver.ss must unpack `link-lookup` / `link-commit`, check
    #     `link-lookup` inside `prepare-link`, skip `compile-obj #f output_-c` on hit via
    #     `compile-and-commit-link-stub-obj`, and guard `delete-file` with `file-exists?`.
    #   - std/make/vfs.ss must NOT import `:std/io` or `:std/crypto/digest`;
    #     compiler-graph.ss, test-engine.ss, workspace.ss must NOT import `:std/crypto/digest`
    #     (all delegate SHA-256 to canonical `cas-sha256-*`).
    if rel_path == "std/make/cas/stat-index.ss":
        for req in ("cas-file-sha256-memo", "cas-extract-c-linker-info"):
            if req not in cleaned:
                errors.append(
                    f"src/{rel_path}: [Rule 3av] missing required Model-61 Merkle link-info CAS construct `{req}`"
                )
    if rel_path == "std/make/cas/hooks.ss":
        for req in ("gerbil-exe-link-obj-cas-v1", '"-warnings"', "link-lookup-fn", "link-commit-fn"):
            if req not in cleaned:
                errors.append(
                    f"src/{rel_path}: [Rule 3av] missing required Model-61 Merkle link-info CAS construct `{req}`"
                )
    if rel_path == "gerbil/compiler/driver.ss":
        for req in (
            "link-lookup",
            "link-commit",
            "compile-and-commit-link-stub-obj",
            "(when (file-exists? f) (delete-file f))",
        ):
            if req not in cleaned:
                errors.append(
                    f"src/{rel_path}: [Rule 3av] missing required Model-61 link-stub CAS construct `{req}`"
                )
    if rel_path == "std/make/vfs.ss":
        hdr = cleaned.split("(export", 1)[0]
        for forbidden_imp in (":std/io", ":std/crypto/digest"):
            if forbidden_imp in hdr:
                errors.append(
                    f"src/{rel_path}: [Rule 3av] forbidden `{forbidden_imp}` import in `std/make/vfs.ss` (must delegate SHA-256 to canonical `cas-sha256-*`)"
                )
        if "cas-sha256-file" not in cleaned or "cas-sha256-bytes" not in cleaned:
            errors.append(
                f"src/{rel_path}: [Rule 3av] `std/make/vfs.ss` must delegate SHA-256 to `cas-sha256-file` and `cas-sha256-bytes`"
            )
    if rel_path in (
        "std/make/compiler-graph.ss",
        "std/make/test-engine.ss",
        "std/make/workspace.ss",
    ):
        hdr = cleaned.split("(export", 1)[0]
        if ":std/crypto/digest" in hdr:
            errors.append(
                f"src/{rel_path}: [Rule 3av] forbidden `:std/crypto/digest` import (must delegate SHA-256 to canonical `cas-sha256-bytes`)"
            )

    # Rule 3aw: Model 62 (exe_transitive_static_freshness_and_skip_gxc.qnt) binding:
    #   - std/make.ss must define `exe-spec?`, `current-make-exe-skip-gxc?`,
    #     `exe-transitive-runtime-deps` (delegating to native `gxc#find-runtime-module-deps`),
    #     and `static-library-timestamp/load-path` (delegating to native `gxc#static-module-name`).
    #   - `invalidate-dependency-timestamp!` must invalidate BOTH `dep-timestamps` AND
    #     `static-dep-timestamps` before posting completion.
    #   - `spec-freshness-outputs` must use `binary-path` for exe specs (Ninja restat
    #     semantics so `skip-gxc?` / early-cutoff preserve 0-edit NO-OP).
    #   - `compile-exe` must gate skipping `(gxc-compile mod gsc-opts settings #f)` on
    #     `current-make-exe-skip-gxc?`, `(not (settings-full-program-optimization settings))`,
    #     `(not (settings-force settings))`, and `(file-exists? (static-path mod settings))`.
    if rel_path == "std/make.ss":
        for req in (
            "(def (exe-spec? spec)",
            "(def current-make-exe-skip-gxc? (make-parameter #f))",
            "gxc#find-runtime-module-deps",
            "gxc#static-module-name",
            "(def (static-library-timestamp/load-path",
            "static-dep-timestamps",
            "static-dependency-timestamp",
            "exe-transitive-runtime-deps",
        ):
            if req not in cleaned:
                errors.append(
                    f"src/{rel_path}: [Rule 3aw] missing required Model-62 transitive exe freshness / skip-gxc construct `{req}`"
                )
        m_inv = re.search(
            r"\(def \(bs-invalidate-dependency-timestamp!.*?\(def \(bs-dependency-timestamp",
            cleaned,
            re.DOTALL,
        )
        if not m_inv or "static-dep-timestamps" not in m_inv.group(0):
            errors.append(
                f"src/{rel_path}: [Rule 3aw] `bs-invalidate-dependency-timestamp!` must invalidate `static-dep-timestamps` before posting completion"
            )
        m_fresh = re.search(
            r"\(def \(spec-freshness-outputs spec settings\)(.*?)\(def current-make-exe-cas-state",
            cleaned,
            re.DOTALL,
        )
        if not m_fresh or "binary-path modf opts settings" not in m_fresh.group(1):
            errors.append(
                f"src/{rel_path}: [Rule 3aw] `spec-freshness-outputs` must compare executable freshness against `binary-path`"
            )
        m_cexe = re.search(
            r"\(unless\s+\(and\b(.*?)\(gxc-compile\s+mod\s+gsc-opts\s+settings\s+#f\)\)",
            cleaned,
            re.DOTALL,
        )
        if (
            not m_cexe
            or "(current-make-exe-skip-gxc?)" not in m_cexe.group(1)
            or "(not (settings-full-program-optimization settings))" not in m_cexe.group(1)
            or "(not (settings-force settings))" not in m_cexe.group(1)
            or "(file-exists? (static-path mod settings))" not in m_cexe.group(1)
        ):
            errors.append(
                f"src/{rel_path}: [Rule 3aw] `compile-exe` must guard skipping `gxc-compile` with `current-make-exe-skip-gxc?`, not-FPO, not-force, and `file-exists?` on `static-path`"
            )

    # Rule 3ax: Model 63 (ffi_depfile_cas_and_exe_fastpath.qnt) binding:
    #   - gerbil/compiler/driver.ss: `gsc-compile-object` must emit `-MD -MF` when given
    #     a `depfile`, and `compile-and-commit-obj` must pass `(string-append o ".d")`
    #     into `compile-obj` and `obj-commit`.
    #   - std/make/cas.ss: must distinguish real Gambit C-FFI forms (`cas-scm-has-c-ffi?`),
    #     parse compiler depfiles fail-closed (`cas-parse-cc-depfile`), enforce anti-TOCTOU
    #     `(<= h-mt o-mtime)` before C-FFI commit, and re-verify header existence + SHA-256
    #     (`cas-file-sha256-memo`) on C-FFI lookup.
    #   - std/make.ss: must bump `.make-fastpath.db` to `make-fastpath-db-v2`, enforce
    #     `fastpath-stat-stable?` on BOTH `src-st` and `bin-st` in `fastpath-get-exe-deps/db`
    #     and `fastpath-put-exe-deps/db!`, and verify transitive runtime `static/*.scm` via
    #     `try-static-dependency-timestamp` inside `spec-fastpath-inspect`.
    if rel_path == "gerbil/compiler/driver.ss":
        for req in (
            '["-MD" "-MF" depfile]',
            '(string-append o ".d")',
            "(obj-commit scm ref gsc-link-opts obj-cc-sig c o depf)",
        ):
            if req not in cleaned:
                errors.append(
                    f"src/{rel_path}: [Rule 3ax] missing required Model-63 `-MD -MF` depfile construct `{req}`"
                )
    if rel_path == "std/make/cas/stat-index.ss":
        for req in ("(def (cas-scm-has-c-ffi?", "(def (cas-parse-cc-depfile"):
            if req not in cleaned:
                errors.append(
                    f"src/{rel_path}: [Rule 3ax] missing required Model-63 depfile-bound C-FFI CAS construct `{req}`"
                )
    if rel_path == "std/make/cas/hooks.ss":
        for req in ("gerbil-exe-ffi-deps-v1", "gerbil-exe-ffi-obj-cas-v1", "(<= h-mt o-mtime)"):
            if req not in cleaned:
                errors.append(
                    f"src/{rel_path}: [Rule 3ax] missing required Model-63 depfile-bound C-FFI CAS construct `{req}`"
                )
    if rel_path == "std/make.ss":
        for req in (
            "'make-fastpath-db-v2",
            "(def (fastpath-get-exe-deps/db",
            "(def (fastpath-put-exe-deps/db!",
            "(def (bs-try-static-dependency-timestamp",
        ):
            if req not in cleaned:
                errors.append(
                    f"src/{rel_path}: [Rule 3ax] missing required Model-63 `exe:` fastpath construct `{req}`"
                )
        m_fp_get = re.search(
            r"\(def \(fastpath-get-exe-deps/db(.*?)\(def \(fastpath-put-exe-deps/db!",
            cleaned,
            re.DOTALL,
        )
        if (
            not m_fp_get
            or "(fastpath-stat-stable? src-st now)" not in m_fp_get.group(1)
            or "(fastpath-stat-stable? bin-st now)" not in m_fp_get.group(1)
        ):
            errors.append(
                f"src/{rel_path}: [Rule 3ax] `fastpath-get-exe-deps/db` must enforce `fastpath-stat-stable?` on both `src-st` and `bin-st`"
            )
        m_fp_ins = re.search(
            r"\(fastpath-get-exe-deps/db fp-db file exe-bin\)(.*?)\(def \(bs-spec-fastpath-fresh\?",
            cleaned,
            re.DOTALL,
        )
        if not m_fp_ins or "bs-try-static-dependency-timestamp" not in m_fp_ins.group(1):
            errors.append(
                f"src/{rel_path}: [Rule 3ax] `bs-spec-fastpath-inspect` `exe:` branch must verify transitive runtime `static/*.scm` via `bs-try-static-dependency-timestamp`"
            )

    # Rule 3ay: Model 64 (cross_process_jobserver_and_shared_nothing_gxtest.qnt) binding:
    #   - gerbil/compiler/base.ss: single canonical POSIX FIFO token-bucket jobserver
    #     (`jobserver-active?`, `jobserver-try-acquire!`, `jobserver-release!`,
    #     `jobserver-with-token`, `jobserver-with-root`, `create-fifo`, `GERBIL_JOBSERVER`)
    #     wired into `open-compile-executor` (`wait-ready-or-closing?`, `try-next-job-into!`,
    #     `(fx> index 0)` self-token guard, `unwind-protect` exact-once `jobserver-release!`).
    #   - std/make/broker.ss: `phys-self-busy` + `jobserver-try-acquire!` / `jobserver-release!`
    #     gating concurrent OS subprocesses in `broker-run-process`.
    #   - std/make.ss: `jobserver-with-root` and `jobserver-with-token` in `build-worker`.
    #   - tools/gxtest.ss: `jobserver-with-root` + `jobserver-with-token` in `run-isolated-tests`,
    #     dynamic `GERBIL_BUILD_CORES` propagation when `jobserver-active?`, and high-core
    #     (`(fx>= cores 3)`) shared-nothing `p1` persistent pool dispatch in `run-hybrid-tests`.
    if rel_path == "gerbil/compiler/base.ss":
        for req in (
            "(def (jobserver-active?)",
            "(def (jobserver-try-acquire!)",
            "(def (jobserver-release!)",
            "(def (jobserver-with-token",
            "(def (jobserver-with-root",
            "(create-fifo fifo-path)",
            '"GERBIL_JOBSERVER"',
            "(def (wait-ready-or-closing?)",
            "(def (try-next-job-into!",
            "(and js-on? (not (jobserver-try-acquire!)))",
        ):
            if req not in cleaned:
                errors.append(
                    f"src/{rel_path}: [Rule 3ay] missing required Model-64 POSIX FIFO jobserver construct `{req}`"
                )
    if rel_path == "std/make/broker.ss":
        for req in ("phys-self-busy", "jobserver-active?", "jobserver-try-acquire!", "jobserver-release!"):
            if req not in cleaned:
                errors.append(
                    f"src/{rel_path}: [Rule 3ay] missing required Model-64 broker jobserver construct `{req}`"
                )
    if rel_path == "std/make.ss":
        for req in ("jobserver-with-root", "jobserver-with-token"):
            if req not in cleaned:
                errors.append(
                    f"src/{rel_path}: [Rule 3ay] missing required Model-64 make jobserver construct `{req}`"
                )
    if rel_path == "tools/gxtest.ss":
        for req in (
            "jobserver-with-root",
            "jobserver-with-token",
            "(if js-on? (max 1 cores) 1)",
            "(if (and (fx>= cores 3) (fx> (length uncached) 2))",
        ):
            if req not in cleaned:
                errors.append(
                    f"src/{rel_path}: [Rule 3ay] missing required Model-64 jobserver / shared-nothing gxtest construct `{req}`"
                )

    # Rule 3az: Model 65 (pipelined_three_stage_build_and_adaptive_gsc_pool.qnt) binding:
    #   - gerbil/compiler/driver.ss:
    #       1. `gsc-worker-pool-cap` scales adaptively via `available-build-cores`,
    #          `available-perf-cores`, and `available-host-mem-mb` (forbids hardcoded `(min 4`).
    #       2. Decoupled 2-stage native DAG (`gsc-dynamic-stage-plan`, `gsc-run-dynamic-to-c!`,
    #          `gsc-run-dynamic-to-obj!`, `gsc-submit-dynamic-file-jobs!`, `generate-module-c`,
    #          `compile-module-object`).
    #   - std/make.ss:
    #       1. P-core frontend worker cap (`frontend-worker-count`) and non-starving
    #          `pipeline-parallel?` guard so frontend expansion never starves `compile-executor`.
    #       2. Heap-watermark GC (`make-heap-over-watermark?`, `##process-statistics`, `##get-max-heap`).
    if rel_path == "gerbil/compiler/driver.ss":
        for req in (
            "(def (gsc-dynamic-stage-plan",
            "(def (gsc-run-dynamic-to-c!",
            "(def (gsc-run-dynamic-to-obj!",
            "(def (gsc-submit-dynamic-file-jobs!",
            "`(generate-module-c ,input)",
            "`(compile-module-object ,input)",
        ):
            if req not in cleaned:
                errors.append(
                    f"src/{rel_path}: [Rule 3az] missing required Model-65 decoupled 2-stage native DAG construct `{req}`"
                )
        m_cap = re.search(r"\(def \(gsc-worker-pool-cap\)(.*?)\n\(def ", cleaned, re.DOTALL)
        if not m_cap:
            errors.append(
                f"src/{rel_path}: [Rule 3az] missing `(def (gsc-worker-pool-cap))` definition"
            )
        else:
            cap_body = m_cap.group(1)
            for req in ("available-build-cores", "available-perf-cores", "available-host-mem-mb"):
                if req not in cap_body:
                    errors.append(
                        f"src/{rel_path}: [Rule 3az] `gsc-worker-pool-cap` must scale adaptively using `{req}`"
                    )
            if "(min 4 " in cap_body:
                errors.append(
                    f"src/{rel_path}: [Rule 3az] forbidden hardcoded `(min 4 ...)` ceiling in `gsc-worker-pool-cap`"
                )
    if rel_path == "std/make.ss":
        for req in (
            "(def (make-heap-over-watermark?)",
            "##process-statistics",
            "##get-max-heap",
            "(pipeline-parallel?",
            "(frontend-worker-count",
            "(quotient (fx+ build-worker-count 3) 4)",
            "(ensure-smp-build-runtime! frontend-worker-count)",
            "(when (and check-gc? (make-heap-over-watermark?))",
        ):
            if req not in cleaned:
                errors.append(
                    f"src/{rel_path}: [Rule 3az] missing required Model-65 3-stage pipeline / watermark-GC construct `{req}`"
                )

    # Rule 3ba: Model 66 (unified_bundle_exe_object_sharing.qnt) binding:
    #   - gerbil/compiler/driver.ss:
    #       1. Canonical `parse-cc-depfile`, `gsc-depfile-headers-fresh?`, `gsc-dynamic-obj-sig`,
    #          and `'opt-sig-v2` signature binding `(cc-sig, link-opts, cc-cfg)`.
    #       2. Per-executor `+active-dynamic-stage-jobs+` registry cleared via
    #          `register-compile-executor-cleanup! clear-active-dynamic-stage-jobs!`.
    #       3. `resolve-exe-shared-stage` enforcing `allow-shared-stage?` (non-static),
    #          live executor identity check, `files-byte-equal?`, `gsc-depfile-headers-fresh?`,
    #          and live-DAG chaining (`shared-c-deps` -> `prep-deps`, `shared-obj-deps` -> `link-deps`).
    #   - std/make/cas.ss:
    #       Single source of truth (Rule 4d): `cas-parse-cc-depfile` delegates to `parse-cc-depfile`.
    #   - std/make.ss:
    #       Track `rebuilt-bundle-any?` separately from `rebuilt-any?` so `exe:`-only builds do
    #       not redundantly relink `libgerbil-bundle.o1`.
    if rel_path == "gerbil/compiler/driver.ss":
        for req in (
            "(def (parse-cc-depfile",
            "(def (gsc-depfile-headers-fresh?",
            "(def (gsc-dynamic-obj-sig",
            "'opt-sig-v2",
            "(def +active-dynamic-stage-jobs+",
            "(register-compile-executor-cleanup! clear-active-dynamic-stage-jobs!)",
            "(def (resolve-exe-shared-stage",
            "(append shared-c-deps",
            "(append shared-obj-deps",
        ):
            if req not in cleaned:
                errors.append(
                    f"src/{rel_path}: [Rule 3ba] missing required Model-66 unified bundle/exe object sharing construct `{req}`"
                )
    if rel_path == "std/make/cas/stat-index.ss":
        if "(parse-cc-depfile depfile primary-c)" not in cleaned:
            errors.append(
                f"src/{rel_path}: [Rule 3ba] `cas-parse-cc-depfile` must delegate to canonical `parse-cc-depfile` (Rule 4d)"
            )
    if rel_path == "std/make.ss":
        for req in (
            "rebuilt-bundle-any?",
            "(unless (exe-spec? spec)",
            "(or (BuildState-rebuilt-bundle-any? bs)",
        ):
            if req not in cleaned:
                errors.append(
                    f"src/{rel_path}: [Rule 3ba] missing required Model-66 non-redundant exe-only bundle relink guard `{req}`"
                )

    # Rule 3bb: Model 67 (bounded_stage0_and_pressure_admission.qnt) binding:
    #   - gerbil/compiler/base.ss:
    #       1. Native OS pressure telemetry (`sample-host-pressure!`), closed-loop AIMD
    #          (`admission-aimd-update-locked!`), memory-weighted admission
    #          (`compile-job-est-mem-mb`, `admission-try-acquire!`, `admission-release!`,
    #          `admission-with-slot`) with slot-0 forward-progress floor.
    #       2. Single canonical delegation (Rule 4d): `jobserver-with-token` delegates to
    #          `admission-with-slot` and `compile-executor` uses `admission-try-acquire!`
    #          with `peek-ready-mem-mb`.
    #   - std/make.ss:
    #       1. Process-isolated bounded-heap Stage-0 worker pool (`make-stage0-worker-pool`,
    #          `+stage0-worker-loop-expr+`, `+stage0-worker-max-jobs+`, `stage0-compile-spec!`),
    #          pinned via `env-with-worker-gambopt`, delegating native handoff via
    #          `current-compilation-output` + `gsc-submit-dynamic-file-jobs!`.
    #       2. Guaranteed Stage-0 pool teardown in `unwind-protect` before native tail drain.
    if rel_path == "gerbil/compiler/base.ss":
        for req in (
            "(def (sample-host-pressure!",
            "(def (admission-aimd-update-locked!",
            "(cpu-load-floor (fxmax 1 (fxmin cap (fxquotient (fx* cap 2) 3))))",
            "(fxmax cpu-load-floor (fxquotient cur-eff 2))",
            "(def (admission-try-acquire!",
            "(def (admission-release!",
            "(def (admission-with-slot",
            "(def (compile-job-est-mem-mb",
            "(def (compile-executor-pending-count)",
            "(admission-with-slot slot-index (available-build-cores) mem-mb thunk)",
            "(admission-try-acquire! index cap (peek-ready-mem-mb))",
        ):
            if req not in cleaned:
                errors.append(
                    f"src/{rel_path}: [Rule 3bb] missing required Model-67 closed-loop AIMD/memory admission construct `{req}`"
                )
    if rel_path == "std/make.ss":
        for req in (
            "(def +stage0-worker-max-jobs+",
            "(def +stage0-worker-compiled-expr+",
            "(def (make-stage0-worker-pool",
            "(def (bs-stage0-acquire-elastic-slot!",
            "(compile-executor-pending-count)",
            "(def (bs-stage0-compile-spec-once!",
            "(env-with-worker-gambopt #f #f cap-kb)",
            "(core-read-module file)",
            "(def (prune-active-pre-deps-cycles!",
            "(core-invalidate-module! srcpath)",
            "(gsc-submit-dynamic-file-jobs!",
            "((vector-ref pool 1))",
        ):
            if req not in cleaned:
                errors.append(
                    f"src/{rel_path}: [Rule 3bb] missing required Model-67 bounded-heap Stage-0 worker pool construct `{req}`"
                )

    # Rule 3bc: Model 68 (relative_ssi_resolution_and_lpt_workq.qnt) binding:
    #   - gerbil/expander/module.ss:
    #       1. `core-resolve-imported-module-path` resolves packaged relative string
    #          imports to fresh `.ssi` interfaces only when `(current-expander-compiling?)`
    #          is true and `(not (file-newer? norm-src resolved))`.
    #       2. All three dependency resolution sites (`prelude:`, `import`, `export (import: ...)`)
    #          use `core-resolve-imported-module-path` consistently (`inv_ImportExportIdentityConsistent`).
    #   - std/make.ss:
    #       Critical-Path LPT priority ready-queue (`make-priority-workq`, `workq-put!`,
    #       `workq-get!`, `workq-close!`, `compute-critical-path-weights`).
    if rel_path == "gerbil/expander/module.ss":
        for req in (
            "(def (core-resolve-imported-module-path",
            "(current-expander-compiling?)",
            "(not (file-newer? norm-src resolved))",
            "(core-resolve-imported-module-path pre path)",
            "(core-resolve-imported-module-path hd (stx-source stx))",
        ):
            if req not in cleaned:
                errors.append(
                    f"src/{rel_path}: [Rule 3bc] missing required Model-68 relative `.ssi` resolution construct `{req}`"
                )
    if rel_path == "std/make.ss":
        for req in (
            "(def (make-priority-workq)",
            "(def (workq-put!",
            "(def (workq-get!",
            "(def (workq-close!",
            "(def (compute-critical-path-weights",
            "(workq-put! workq (hash-ref cp-weights id 0)",
            "(workq-close! (BuildState-workq bs))",
        ):
            if req not in cleaned:
                errors.append(
                    f"src/{rel_path}: [Rule 3bc] missing required Model-68 LPT priority ready-queue construct `{req}`"
                )

    # Rule 3bd: Model 69 (cross_pkg_exe_stage_and_pcore_gsc_pool.qnt) binding:
    #   - gerbil/compiler/driver.ss:
    #       1. `extract-abi-cc-flags` helper + cross-package `external-pkg?` check in
    #          `resolve-exe-shared-stage` (preserving strict same-pkg & entry matching while
    #          reusing ABI-compatible external `.bundle-obj/*.o` stages).
    #       2. P-core-bounded `gsc-worker-pool-cap` (`(max 1 (min c p mem-cap))`), adaptive
    #          `env-with-worker-gambopt environment #f`, and watermark `(when (> h0 gc-thresh) (##gc))`.
    if rel_path == "gerbil/compiler/driver.ss":
        for req in (
            "(def (extract-abi-cc-flags",
            "(external-pkg?",
            "(extract-abi-cc-flags saved-cc)",
            "(max 1 (min c p mem-cap))",
            "(when (> h0 gc-thresh) (##gc))",
            "environment #f (worker-heap-cap-kb cap)",
        ):
            if req not in cleaned:
                errors.append(
                    f"src/{rel_path}: [Rule 3bd] missing required Model-69 cross-pkg exe reuse / P-core gsc pool construct `{req}`"
                )

    # Rule 3be: Model 70 (parallel_bundle_exe_dag_and_o0_link_table.qnt) binding:
    #   - gerbil/compiler/driver.ss:
    #       `exe-link-table-cc-opts` (`-O0` for Gambit auto-generated `<bin>__exe_.c`),
    #       `compile-obj #f output_-c #f #t`, and `active-dynamic-stage-obj-jobs`.
    #   - std/make.ss:
    #       Parallel `link-package-bundle` submission into `compile-executor` depending on
    #       `(active-dynamic-stage-obj-jobs pkg-bundle-dir)` with `shutdown-gsc-pool? = #f`
    #       and `bundle-linked-in-dag?` anti-double-link guard.
    if rel_path == "gerbil/compiler/driver.ss":
        for req in (
            "(def (exe-link-table-cc-opts",
            "(compile-obj #f output_-c #f #t)",
            "(def (active-dynamic-stage-obj-jobs",
        ):
            if req not in cleaned:
                errors.append(
                    f"src/{rel_path}: [Rule 3be] missing required Model-70 -O0 link-table / stage-job accessor construct `{req}`"
                )
    if rel_path == "std/make.ss":
        for req in (
            "(active-dynamic-stage-obj-jobs pkg-bundle-dir)",
            "(build-directory-bundle! pkg-bundle-dir #f",
            "`(link-package-bundle ,pkg-bundle-dir)",
            "(not (BuildState-bundle-linked-in-dag? bs))",
        ):
            if req not in cleaned:
                errors.append(
                    f"src/{rel_path}: [Rule 3be] missing required Model-70 parallel bundle/exe DAG overlap construct `{req}`"
                )

    # Rule 3bf: Model 71 (unified_library_stage_cas.qnt) binding:
    #   - gerbil/compiler/base.ss: `current-dynamic-stage-cas-hook` parameter.
    #   - std/make/cas.ss: writable APFS-clone/copy materialization (`writable?:`),
    #     skipping hardlinks when `writable?`, atomic depfile synthesis (`cas-write-cc-depfile!`),
    #     and causal timestamp refresh on writable CAS hits.
    #   - gerbil/compiler/driver.ss: namespaced `'dyn-stage-v1` signature (`gsc-dynamic-cas-cc-sig`),
    #     unified dynamic-stage CAS lookup/commit helpers (`gsc-try-dynamic-cas-lookup!`,
    #     `gsc-commit-dynamic-cas!`) wired into `gsc-submit-dynamic-file-jobs!` & `gsc-compile-dynamic-file`.
    #   - std/make.ss: lazy unified dynamic-stage CAS activation (`use-dyn-stage-cas?`,
    #     `current-dynamic-stage-cas-hook`) gated by `dirty-eligible-count >= +stage0-pool-min-dirty+`
    #     or existing `cache/cas` so tiny lib-only builds keep zero CAS startup cost.
    if rel_path == "gerbil/compiler/base.ss":
        if "(def current-dynamic-stage-cas-hook" not in cleaned:
            errors.append(
                f"src/{rel_path}: [Rule 3bf] missing required Model-71 `current-dynamic-stage-cas-hook` parameter"
            )
    if rel_path == "std/make/cas/store.ss":
        for req in ("writable?: (writable? #f)", "(not writable?)"):
            if req not in cleaned:
                errors.append(
                    f"src/{rel_path}: [Rule 3bf] missing required Model-71 writable materialization construct `{req}`"
                )
    if rel_path == "std/make/cas/stat-index.ss":
        for req in ("(def (cas-write-cc-depfile!", "(def (cas-scm-canonical-sha256"):
            if req not in cleaned:
                errors.append(
                    f"src/{rel_path}: [Rule 3bf] missing required Model-71 depfile/canonical-hash construct `{req}`"
                )
    if rel_path == "std/make/cas/hooks.ss":
        for req in (
            "(file-last-access-and-modification-times-set! c-dest)",
            "(file-last-access-and-modification-times-set! o-dest)",
        ):
            if req not in cleaned:
                errors.append(
                    f"src/{rel_path}: [Rule 3bf] missing required Model-71 causal mtime construct `{req}`"
                )
    if rel_path == "gerbil/compiler/driver.ss":
        for req in (
            "(def (gsc-dynamic-cas-cc-sig",
            "'dyn-stage-v1",
            "(def (gsc-try-dynamic-cas-lookup!",
            "(def (gsc-commit-dynamic-cas!",
            "(current-dynamic-stage-cas-hook)",
        ):
            if req not in cleaned:
                errors.append(
                    f"src/{rel_path}: [Rule 3bf] missing required Model-71 library-stage CAS driver construct `{req}`"
                )
    if rel_path == "std/make.ss":
        for req in (
            "use-dyn-stage-cas?",
            "(fx>= dirty-eligible-count +stage0-pool-min-dirty+)",
            "(current-dynamic-stage-cas-hook dyn-cas-hook)",
        ):
            if req not in cleaned:
                errors.append(
                    f"src/{rel_path}: [Rule 3bf] missing required Model-71 lazy unified library-stage CAS construct `{req}`"
                )

    # Rule 3bg: Model 72 (unified_stage0_frontend_cas.qnt) binding:
    #   - std/make/cas.ss: `cas-stage0-non-hermetic?` fail-closed compile-time IO guard,
    #     two-level `cas-make-stage0-cache-hook` (`gerbil-stage0-deps-v1` / `gerbil-stage0-out-v1`),
    #     active-dep wait check (`need-deps`) before hashing dep files, writable COW
    #     materialization with causal mtimes, and mid-expansion input race refusal.
    #   - std/make.ss: `make-ensure-stage0-cache!` sharing the single `exe-cas-st` store/lease,
    #     `gx#__module-source-fingerprints` include capture & transitive non-stdlib dep closure in
    #     `+stage0-worker-loop-expr+`, and Stage-0 CAS lookup BEFORE spawning/acquiring a
    #     Stage-0 `gxi` worker (bypassing lookup on `settings-force`).
    if rel_path == "std/make/cas/stat-index.ss":
        if "(def (cas-stage0-non-hermetic?" not in cleaned:
            errors.append(
                f"src/{rel_path}: [Rule 3bg] missing required Model-72 `(def (cas-stage0-non-hermetic?`"
            )
    if rel_path == "std/make/cas/hooks.ss":
        for req in (
            "(def (cas-make-stage0-cache-hook",
            "'gerbil-stage0-deps-v1",
            "'gerbil-stage0-out-v1",
            "'need-deps",
        ):
            if req not in cleaned:
                errors.append(
                    f"src/{rel_path}: [Rule 3bg] missing required Model-72 Stage-0 frontend CAS construct `{req}`"
                )
    if rel_path == "std/make.ss":
        for req in (
            "(def (make-ensure-stage0-cache!",
            "gx#__module-source-fingerprints",
            "stage0-cas-hook",
            "(not (settings-force settings))",
        ):
            if req not in cleaned:
                errors.append(
                    f"src/{rel_path}: [Rule 3bg] missing required Model-72 Stage-0 CAS integration construct `{req}`"
                )

    # Rule 3bh: Model 73 (unified_bundle_link_cas.qnt) binding:
    #   - std/make/cas.ss: `cas-make-bundle-link-cache-hook` sharing single CasStore & CasLease,
    #     binding ABI, pkg-tag, linker flags + static archives, module rows, `.o` SHA-256 and
    #     `.c` `#ifdef ___LINKER_INFO` (`cas-extract-c-linker-info`), writable atomic COW
    #     materialization with causal mtime, and mid-link input race refusal.
    #   - std/make.ss: `make-ensure-bundle-link-cache!` sharing `exe-cas-st` (slot 5) under
    #     the lazy `use-dyn-stage-cas?` gate, wired into `build-directory-bundle!` with `force?` bypass.
    if rel_path == "std/make/cas/hooks.ss":
        for req in (
            "(def (cas-make-bundle-link-cache-hook",
            "'gerbil-pkg-bundle-cas-v1",
            "cas-extract-c-linker-info",
            "cas-file-sha256-memo",
            "file-last-access-and-modification-times-set!",
        ):
            if req not in cleaned:
                errors.append(
                    f"src/{rel_path}: [Rule 3bh] missing required Model-73 bundle link CAS construct `{req}`"
                )
    if rel_path == "std/make.ss":
        for req in (
            "(def (make-ensure-bundle-link-cache!",
            "bundle-cas-hook",
            "bundle-link-cas-stats",
        ):
            if req not in cleaned:
                errors.append(
                    f"src/{rel_path}: [Rule 3bh] missing required Model-73 bundle link CAS integration construct `{req}`"
                )

    # Rule 3bi: Model 74 (compact_scc_ordinal_merkle_graph.qnt) binding:
    #   - std/hash/ordinal.ss: flat u32vector OrdinalIndex + persistent Base+Patch PatchedIndex
    #   - std/algorithm/graph.ss: CompactGraph CSR + direction bitmask + reverse + dirty-cone
    #   - std/algorithm/scc.ss: iterative Tarjan SCC condensation + critical-path LPT + cycle break
    #   - std/algorithm/witness.ss: persistent binary WitnessTree + O(V+E) scc-merkle-digests
    #   - std/make.ss: consumes `:std/algorithm/graph` & `:std/algorithm/scc` for exact SCC cycle
    #     breaking and condensation critical-path weights (zero duplicate ad-hoc DFS).
    if rel_path == "std/hash/ordinal.ss":
        for req in ("(defstruct OrdinalIndex", "(def (make-ordinal-index", "(defstruct PatchedIndex", "(def (patched-index-fork"):
            if req not in cleaned:
                errors.append(f"src/{rel_path}: [Rule 3bi] missing required Model-74 ordinal index construct `{req}`")
    if rel_path == "std/algorithm/graph.ss":
        for req in ("(defstruct CompactGraph", "(def (make-compact-graph", "(def (compact-graph-reverse", "(def (compact-graph-dirty-cone"):
            if req not in cleaned:
                errors.append(f"src/{rel_path}: [Rule 3bi] missing required Model-74 compact CSR graph construct `{req}`")
    if rel_path == "std/algorithm/scc.ss":
        for req in ("(defstruct SccPartition", "(def (compact-graph-scc", "(def (scc-critical-path-weights", "(def (scc-break-cycle-edges"):
            if req not in cleaned:
                errors.append(f"src/{rel_path}: [Rule 3bi] missing required Model-74 iterative Tarjan SCC construct `{req}`")
    if rel_path == "std/algorithm/witness.ss":
        for req in ("(defstruct WitnessTree", "(def (witness-tree-update", "(def (witness-tree-diff", "(def (scc-merkle-digests"):
            if req not in cleaned:
                errors.append(f"src/{rel_path}: [Rule 3bi] missing required Model-74 witness/Merkle construct `{req}`")
    if rel_path == "std/make.ss":
        for req in (":std/algorithm/scc", "compact-graph-scc", "scc-critical-path-weights", "scc-break-cycle-edges"):
            if req not in cleaned:
                errors.append(f"src/{rel_path}: [Rule 3bi] missing required Model-74 std/make SCC integration `{req}`")

    # Rule 3bj: Model 75 (zero_disk_read_cas_pipeline_and_stat_index.qnt) binding:
    #   - std/make/cas.ss: native C marker scanner (`ffi_cas_scan_markers`, `ffi_cas_find_ascii`),
    #     nanosecond 7-tuple stat signature (`ffi_cas_stat_sig`), cross-process persistent
    #     stat-validated digest shards with racy-git causal guard (`cas-stat-cache-`),
    #     and zero-disk-read manifest-propagated metadata seeding (`cas-memo-record-scm-info!`,
    #     `cas-memo-record-linker-info!`).
    #   - std/make.ss: consumes `:std/algorithm/witness` (`make-witness-tree`, `witness-tree-root-digest`)
    #     for package-level NO-OP snapshot fast-path and parallelizes `spec-active-import-hints`.
    if rel_path == "std/make/cas/store.ss":
        for req in ("ffi_cas_stat_sig", "ffi_cas_find_ascii", "ffi_cas_scan_markers"):
            if req not in cleaned:
                errors.append(f"src/{rel_path}: [Rule 3bj] missing required Model-75 native FFI construct `{req}`")
    if rel_path == "std/make/cas/stat-index.ss":
        for req in (
            "cas-stat-cache-lookup",
            "cas-stat-cache-put!",
            "cas-stat-cache-flush!",
            "cas-memo-record-scm-info!",
            "cas-memo-record-linker-info!",
        ):
            if req not in cleaned:
                errors.append(f"src/{rel_path}: [Rule 3bj] missing required Model-75 stat-index construct `{req}`")
    if rel_path == "std/make.ss":
        for req in (
            ":std/algorithm/witness",
            "make-witness-tree",
            "witness-tree-root-digest",
        ):
            if req not in cleaned:
                errors.append(f"src/{rel_path}: [Rule 3bj] missing required Model-75 WitnessTree integration `{req}`")

    # Rule 3bk: Model 76 (whole_package_snapshot_and_exe_link_cas.qnt) binding:
    #   - std/make/cas/snapshot.ss: `cas-make-pkg-snapshot-hook`, `gerbil-pkg-snapshot-v1`,
    #     `snap-capture-baseline` shared-libdir isolation, `cas-has-blob?` pre-verify & atomic
    #     rollback, and `cas-resolve-ld-native-libs` + `witness-digest` Merkle binding.
    #   - std/make/cas/hooks.ss & gerbil/compiler/driver.ss: `gerbil-exe-link-cas-v1`
    #     final linked executable CAS hook with executable bit & causal mtime.
    #   - std/make.ss (aggregated build/*): `make-ensure-pkg-snapshot-cache!`,
    #     `bs-try-pkg-snapshot-hit!`, and `bs-publish-pkg-snapshot!`.
    if rel_path == "std/make/cas/snapshot.ss":
        for req in (
            "(def (cas-make-pkg-snapshot-hook",
            "'gerbil-pkg-snapshot-v1",
            "snap-capture-baseline",
            "cas-has-blob?",
            "cas-resolve-ld-native-libs",
            "witness-tree-root-digest",
        ):
            if req not in cleaned:
                errors.append(f"src/{rel_path}: [Rule 3bk] missing required Model-76 snapshot construct `{req}`")
    if rel_path == "std/make/cas/hooks.ss":
        for req in (
            "'gerbil-exe-link-cas-v1",
            "cas-resolve-ld-native-libs",
            "exe-link-lookup-fn",
            "exe-link-commit-fn",
        ):
            if req not in cleaned:
                errors.append(f"src/{rel_path}: [Rule 3bk] missing required Model-76 exe-link CAS construct `{req}`")
    if rel_path == "gerbil/compiler/driver.ss":
        for req in (
            "exe-link-lookup",
            "exe-link-commit",
        ):
            if req not in cleaned:
                errors.append(f"src/{rel_path}: [Rule 3bk] missing required Model-76 driver exe-link hook `{req}`")
    if rel_path == "std/make.ss":
        for req in (
            "(def (make-ensure-pkg-snapshot-cache!",
            "bs-try-pkg-snapshot-hit!",
            "bs-publish-pkg-snapshot!",
        ):
            if req not in cleaned:
                errors.append(f"src/{rel_path}: [Rule 3bk] missing required Model-76 make snapshot hook `{req}`")

    # Rule 3bl: Model 77 (rolling_baseline_and_snapshot_stat_seed.qnt) binding:
    #   - std/make/cas/snapshot.ss: `cas-memo-record-file-sha256!` stat-index seeding
    #     during snapshot materialization, verified rolling `.pkg-baseline.sexp`
    #     (`snap-try-load-baseline-stamp` + `snap-write-baseline-stamp!` + `cas-stat-sig-trustable?`).
    #   - std/make.ss (aggregated build/*): `fastpath-seed-ssi/db!` post-snapshot SSI seeding.
    if rel_path == "std/make/cas/snapshot.ss":
        for req in (
            "cas-memo-record-file-sha256!",
            "snap-try-load-baseline-stamp",
            "snap-write-baseline-stamp!",
            "cas-stat-sig-trustable?",
            "'gerbil-pkg-baseline-v1",
        ):
            if req not in cleaned:
                errors.append(f"src/{rel_path}: [Rule 3bl] missing required Model-77 rolling baseline construct `{req}`")
    if rel_path == "std/make.ss":
        if "fastpath-seed-ssi/db!" not in cleaned:
            errors.append(f"src/{rel_path}: [Rule 3bl] missing required rolling baseline `fastpath-seed-ssi/db!` hook")

    # Rule 3bm: Two-tier incremental overlay package bundle (`two_tier_overlay_bundle.qnt`) binding:
    #   - gerbil/runtime/loader.ss: `__register-shared-bundle-delta!`, `__bundle-file-stat`,
    #     `__try-load-dir-bundle-delta` verifying base stat BEFORE registering delta descriptors.
    #   - std/make.ss (aggregated build/*): `bundle-compute-delta-plan`, `bundle-write-base-meta!`,
    #     `bundle-delta-link-count`, `+bundle-delta-name+`.
    if rel_path == "gerbil/runtime/loader.ss":
        for req in (
            "__register-shared-bundle-delta!",
            "__bundle-file-stat",
            "__try-load-dir-bundle-delta",
            "libgerbil-bundle-delta.o1",
            "((eq? kind 'base) (##vector-ref entry 5))",
        ):
            if req not in cleaned:
                errors.append(f"src/{rel_path}: [Rule 3bm] missing required two-tier overlay bundle loader construct `{req}`")
    if rel_path == "std/make.ss":
        for req in (
            "bundle-compute-delta-plan",
            "bundle-write-base-meta!",
            "bundle-delta-link-count",
            "+bundle-delta-name+",
            "__register-shared-bundle-delta!",
        ):
            if req not in cleaned:
                errors.append(f"src/{rel_path}: [Rule 3bm] missing required two-tier overlay bundle builder construct `{req}`")

    # Rule 3bn: Fused single-cc bundle link (`gsc-link-flat` + `bundle-fused-link!`) and
    # O(|Delta|) incremental `.pkg-baseline.sexp` merge (`fused_bundle_link_and_incremental_stamp.qnt`).
    if rel_path == "gerbil/compiler/driver.ss":
        for req in ("(def (gsc-link-flat ", "link-flat scm output: out linker-name: opts", "gambuild-obj-config"):
            if req not in cleaned:
                errors.append(f"src/{rel_path}: [Rule 3bn] missing required warm gsc link-flat construct `{req}`")
    if rel_path == "std/make.ss":
        for req in ("(def (bundle-fused-link! ", "(gsc-link-flat ", "(bundle-fused-link! "):
            if req not in cleaned:
                errors.append(f"src/{rel_path}: [Rule 3bn] missing required fused bundle link construct `{req}`")
    if rel_path == "std/make/cas/snapshot.ss":
        if "snap-write-baseline-stamp-incremental!" not in cleaned:
            errors.append(f"src/{rel_path}: [Rule 3bn] missing required O(|Delta|) incremental baseline stamp construct")

    # Rule 3bo: Direct Compiled-.ssi Fast Loader & Lock-Free Lazy Import Binding
    # (`compiled_ssi_lazy_import_loader.qnt`).
    if rel_path == "gerbil/expander/core.ss":
        for req in ("__core-context-resolve-lazy", "+lazy-imports-key+", "+export-index-key+"):
            if req not in cleaned:
                errors.append(f"src/{rel_path}: [Rule 3bo] missing required lock-free lazy import hook `{req}`")
    if rel_path == "gerbil/expander/module.ss":
        for req in (
            "(def (core-build-module-export-index ",
            "(def (core-context-resolve-lazy ",
            "(def (core-try-load-compiled-ssi ",
            "(__set-core-context-resolve-lazy! core-context-resolve-lazy)",
        ):
            if req not in cleaned:
                errors.append(f"src/{rel_path}: [Rule 3bo] missing required compiled-.ssi fast loader construct `{req}`")

    # Rule 3bp: Native In-Process Gambit Linkfile Emitter + Cached Base Link-Index + Fused C Link
    # (`native_linkfile_emitter.qnt`).
    if rel_path == "gerbil/compiler/driver.ss":
        for req in (
            "(def (load-base-link-index ",
            "(def (gsc-try-link-native! ",
            "(def (gsc-link-incremental ",
            "+base-link-index-cache+",
            "fused-link-cc",
        ):
            if req not in cleaned:
                errors.append(f"src/{rel_path}: [Rule 3bp] missing required native linkfile emitter construct `{req}`")

    # Rule 3bq: Zero-Copy Lock-Free Lazy `prelude-context` + Lazy `top-context` Import
    # (`lazy_prelude_and_top_import.qnt`).
    if rel_path == "gerbil/expander/core.ss":
        if "(core-context-get/lazy ctx key)" not in cleaned:
            errors.append(f"src/{rel_path}: [Rule 3bq] `core-context-bind!` must observe lazy imports via `(core-context-get/lazy ctx key)`")
    if rel_path == "gerbil/expander/module.ss":
        for req in (
            "(vector 'prelude-weak src-ht)",
            "(vector 'top-lazy src-ht)",
            "(def (bind-top-lazy-import-set! ",
        ):
            if req not in cleaned:
                errors.append(f"src/{rel_path}: [Rule 3bq] missing required lazy prelude/top-context construct `{req}`")

    # Rule 3br: Direct Symbolic Expander Tables + Pre-Resolved Lazy Descriptors +
    # Epoch-Guarded Thread-Local Resolution Cache (`expander_resolution_fastpath.qnt`).
    if rel_path == "gerbil/expander/core.ss":
        for req in (
            "(def (expander-table-ref ",
            "(def current-expander-lazy-cache",
            "(def (core-expander-invalidation-epoch)",
            "(def (core-expander-bump-invalidation-epoch!)",
            "(eq? (vector-ref lazy 0) 'frozen)",
            "(gc-table-clear! cmap)",
        ):
            if req not in cleaned:
                errors.append(f"src/{rel_path}: [Rule 3br] missing required expander resolution fastpath construct `{req}`")
    if rel_path == "gerbil/expander/module.ss":
        for req in (
            "(sync-lazy! 'mutable)",
            "(sync-lazy! 'frozen)",
            "(core-expander-bump-invalidation-epoch!)",
            "(make-expander-lazy-cache)",
        ):
            if req not in cleaned:
                errors.append(f"src/{rel_path}: [Rule 3br] missing required expander resolution fastpath construct `{req}`")

    # Rule 3bs: Demand-Driven On-Demand `.ssxi.ss` Loading + Compact Non-Debug `.scm` Emission
    # (`demand_ssxi_and_compact_scm.qnt`).
    if rel_path == "gerbil/compiler/optimize-base.ss":
        for req in (
            "(def __optimizer-demand-load-sym!",
            "(def (__set-optimizer-demand-load-sym!",
            "(__optimizer-demand-load-sym! sym)",
        ):
            if req not in cleaned:
                errors.append(f"src/{rel_path}: [Rule 3bs] missing required demand-ssxi hook `{req}`")
    if rel_path == "gerbil/compiler/optimize.ss":
        for req in (
            "(def +ssxi-own-only-marker+",
            "(def +deferred-ssxi-by-ns-cell+",
            "(def +loading-ssxi-ns+",
            "(def (ssxi-classify-file ",
            "(def (optimizer-prepare-session-ssxi! ",
            "(def (optimizer-demand-load-ns! ",
            "(def (optimizer-purge-committed-deferred-ns! ",
            "(eq? (mutex-state +optimizer-info-mutex+) (current-thread))",
            "(optimizer-overlay-set-snapshot! cur-ov",
            "(__set-optimizer-demand-load-sym! optimizer-demand-load-sym!)",
        ):
            if req not in cleaned:
                errors.append(f"src/{rel_path}: [Rule 3bs] missing required demand-ssxi construct `{req}`")
    if rel_path == "gerbil/compiler/driver.ss":
        for req in (
            "(def (ssxi-code-own-only? ",
            "(def (emit-scm-code ",
            ";;; @ssxi-own-only",
        ):
            if req not in cleaned:
                errors.append(f"src/{rel_path}: [Rule 3bs] missing required demand-ssxi/compact-scm construct `{req}`")

    # Rule 3bt: Zero-Allocation Expander & Compiler Hot-Path Dispatch + Compile-Context Stack
    # (`expander_compiler_fast_dispatch.qnt`).
    if rel_path == "gerbil/expander/core.ss":
        for req in (
            "(def (fast-phi-context? ",
            "(def (core-context-resolve-lazy/cached ",
            "(##vector-set! cache 2 #f)",
            "(##vector-set! cache 4 #f)",
            "(##eq? tid 'gx#user-expander::t)",
            "(method-ref K method)",
            "(##eq? (##type-id (##structure-type stx)) 'gx#syntax-quote::t)",
        ):
            if req not in cleaned:
                errors.append(f"src/{rel_path}: [Rule 3bt] missing required fast-dispatch expander construct `{req}`")
    if rel_path == "gerbil/compiler/base.ss":
        for req in (
            "(def current-compile-context-stack",
            "(def (make-compile-context-stack)",
            "(def (compile-context-stack-push! ",
            "(def (compile-context-stack-pop! ",
            "(def (compile-context-stack-restore! ",
            "(def (current-compile-context-list ",
            "(current-compile-context-list)",
        ):
            if req not in cleaned:
                errors.append(f"src/{rel_path}: [Rule 3bt] missing required compile-context stack construct `{req}`")
    if rel_path == "gerbil/compiler/method.ss":
        for req in (
            "(def current-compile-pass-frame",
            "(def (compile-e-dispatch ",
            "(def (compile-e-apply ",
            "(compile-context-stack-restore! stk saved-top)",
            "(specialize-class klass::t)",
            "(__mop-method-epoch)",
        ):
            if req not in cleaned:
                errors.append(f"src/{rel_path}: [Rule 3bt] missing required compiler pass dispatch construct `{req}`")

    # Rule 3bu: Parallel Native Incremental Base Linkfile Emitter + Cross-Exe Single-Flight Static Object DAG
    if rel_path == "gerbil/compiler/driver.ss":
        for req in (
            "parse-gambit-link-infos-parallel",
            "##vector-cas!",
            "gambit-write-linker-info-header!",
            "emit-linker-info?",
            "+active-exe-static-jobs+",
            "+active-exe-static-batch-dir+",
            "clear-active-exe-static-jobs!",
            "claim-exe-static-batch-entry!",
            "gsc-exe-static-dedup-stats",
        ):
            if req not in cleaned:
                errors.append(f"src/{rel_path}: [Rule 3bu] missing required parallel-linkfile/static-dedup construct `{req}`")
    if rel_path == "tools/build-aot.ss":
        for req in (
            "aot-tool-shared-libgerbil?",
            "aot-tool-v2",
            "(if shared-libgerbil?",
        ):
            if req not in cleaned:
                errors.append(f"src/{rel_path}: [Rule 3bu] missing required shared-stage AOT reuse construct `{req}`")

    return errors


COMPILER_BASE_SUBMODULES = (
    "host.ss",
    "artifacts.ss",
    "admission.ss",
    "context.ss",
    "executor.ss",
)


def read_compiler_base_text(src_root: Path) -> str | None:
    """Aggregate modular `gerbil/compiler/base.ss` + `gerbil/compiler/base/*.ss`."""
    base_ss = src_root / "gerbil" / "compiler" / "base.ss"
    if not base_ss.is_file():
        return None
    parts = [base_ss.read_text(encoding="utf-8", errors="replace")]
    base_dir = src_root / "gerbil" / "compiler" / "base"
    if base_dir.is_dir():
        for sub_name in COMPILER_BASE_SUBMODULES:
            sp = base_dir / sub_name
            if sp.is_file():
                parts.append(sp.read_text(encoding="utf-8", errors="replace"))
    return "\n".join(parts)


def check_source_invariants(src_root: Path) -> tuple[int, list[str]]:
    """Scan `src/gerbil/{runtime,expander,compiler}`, `src/std`, `src/tools`, and `src/build.sh`."""
    errors: list[str] = []
    scanned = 0
    excluded_prefixes = ("std/control/", "std/ensemble/")
    roots = [
        src_root / "gerbil" / "runtime",
        src_root / "gerbil" / "expander",
        src_root / "gerbil" / "compiler",
        src_root / "std",
        src_root / "tools",
    ]
    for root in roots:
        if not root.is_dir():
            continue
        for ss_path in sorted(root.rglob("*.ss")):
            rel = ss_path.relative_to(src_root).as_posix()
            if ss_path.name.endswith("-test.ss"):
                # Rule 3az: keep `src/std/` free of milestone-numbered `m[0-9]+-test.ss` pollution
                # (build/test milestone suites belong under `src/gerbil/test/build/`).
                if rel.startswith("std/") and re.match(r"^m[0-9]+-test\.ss$", ss_path.name):
                    errors.append(
                        f"src/{rel}: [Rule 3az] forbidden milestone test `{ss_path.name}` under `src/std/` "
                        f"(place build/test suites under `src/gerbil/test/build/`)"
                    )
                continue
            if any(rel.startswith(p) for p in excluded_prefixes):
                continue
            scanned += 1
            text = ss_path.read_text(encoding="utf-8", errors="replace")
            if rel == "std/make.ss":
                # Aggregate modular `:std/make/build/*` stack for cross-module Model 49-75
                # structural invariants while still checking each submodule individually above.
                make_build_dir = src_root / "std" / "make" / "build"
                if make_build_dir.is_dir():
                    parts = [text]
                    for sub_name in (
                        "settings.ss", "stage0-worker.ss", "stage0-pool.ss", "fastpath.ss", "bundle.ss",
                        "targets.ss", "deps.ss", "plan.ss", "worker.ss",
                        "coordinator.ss", "prepare.ss", "runner.ss", "engine.ss",
                    ):
                        sp = make_build_dir / sub_name
                        if sp.is_file():
                            sub_txt = sp.read_text(encoding="utf-8", errors="replace")
                            # Enforce Rule 3at (no eager `:std/make/cas` import) on every submodule
                            sub_hdr = strip_scheme_comments(sub_txt).split("(export", 1)[0]
                            if "(import" in sub_hdr and ":std/make/cas" in sub_hdr:
                                errors.append(
                                    f"src/std/make/build/{sub_name}: [Rule 3at] forbidden eager `:std/make/cas` import"
                                )
                            parts.append(sub_txt)
                    errors.extend(check_source_file(rel, "\n".join(parts)))
                else:
                    errors.extend(check_source_file(rel, text))
            elif rel == "gerbil/compiler/base.ss":
                # Aggregate modular `:gerbil/compiler/base/*` stack for cross-module
                # structural invariants while still checking each submodule individually above.
                agg_base = read_compiler_base_text(src_root)
                errors.extend(check_source_file(rel, agg_base if agg_base is not None else text))
            else:
                errors.extend(check_source_file(rel, text))

    # Rule 3bu: verify src/build/build-libgerbil.ss uses native gsc-link-incremental for libgerbil_.c
    build_libgerbil = src_root / "build" / "build-libgerbil.ss"
    if build_libgerbil.is_file():
        blg_cleaned = strip_scheme_comments(build_libgerbil.read_text(encoding="utf-8", errors="replace"))
        if "(gsc-link-incremental" not in blg_cleaned:
            errors.append(
                "src/build/build-libgerbil.ss: [Rule 3bu] missing native `gsc-link-incremental` emission for `libgerbil_.c`"
            )

    # Rule 3bv: enforce prelude ownership fidelity, sharded stat-validated canonical path
    # normalization, and fused empty/prelude-only expander binding resolution.
    rt_init = src_root / "gerbil" / "runtime" / "init.ss"
    if rt_init.is_file():
        if "(gx#core-module->prelude-context core)" not in strip_scheme_comments(rt_init.read_text(encoding="utf-8", errors="replace")):
            errors.append(
                "src/gerbil/runtime/init.ss: [Rule 3bv] `:gerbil/core` prelude must register via `gx#core-module->prelude-context`"
            )
    main_ss = src_root / "gerbil" / "main.ss"
    if main_ss.is_file():
        if "(core-module->prelude-context lang-prelude)" not in strip_scheme_comments(main_ss.read_text(encoding="utf-8", errors="replace")):
            errors.append(
                "src/gerbil/main.ss: [Rule 3bv] `--lang` prelude must register via `core-module->prelude-context`"
            )
    rt_loader = src_root / "gerbil" / "runtime" / "loader.ss"
    if rt_loader.is_file():
        ldr_txt = strip_scheme_comments(rt_loader.read_text(encoding="utf-8", errors="replace"))
        for req in ("__norm-path-shards", "__norm-path-lstat", "__path-normalize-fast", "__clear-norm-path-cache!"):
            if req not in ldr_txt:
                errors.append(
                    f"src/gerbil/runtime/loader.ss: [Rule 3bv] missing stat-validated sharded path-normalize construct `{req}`"
                )
    exp_mod = src_root / "gerbil" / "expander" / "module.ss"
    if exp_mod.is_file():
        em_txt = strip_scheme_comments(exp_mod.read_text(encoding="utf-8", errors="replace"))
        for req in ("(map core-module-export->import", "__path-normalize-fast"):
            if req not in em_txt:
                errors.append(
                    f"src/gerbil/expander/module.ss: [Rule 3bv] missing prelude/path-normalize construct `{req}`"
                )
    exp_core = src_root / "gerbil" / "expander" / "core.ss"
    if exp_core.is_file():
        ec_txt = strip_scheme_comments(exp_core.read_text(encoding="utf-8", errors="replace"))
        for req in ("(##unchecked-structure-ref obj 2 #f #f)", "__path-normalize-fast"):
            if req not in ec_txt:
                errors.append(
                    f"src/gerbil/expander/core.ss: [Rule 3bv] missing fused binding-resolution / path-normalize construct `{req}`"
                )

    # Rule 3bw: enforce Darwin integrated-assembler -O0 C backend fail-closed invariants
    # and runtime-wide wait-free `path-normalize` acceleration with zero recursion.
    if rt_loader.is_file():
        ldr_txt = strip_scheme_comments(rt_loader.read_text(encoding="utf-8", errors="replace"))
        for req in ("__gerbil-path-normalize", "__raw-path-normalize-cell"):
            if req not in ldr_txt:
                errors.append(
                    f"src/gerbil/runtime/loader.ss: [Rule 3bw] missing runtime-wide path-normalize construct `{req}`"
                )
    if rt_init.is_file():
        init_txt = strip_scheme_comments(rt_init.read_text(encoding="utf-8", errors="replace"))
        if "(##global-var-set! (##make-global-var 'path-normalize) __gerbil-path-normalize)" not in init_txt:
            errors.append(
                "src/gerbil/runtime/init.ss: [Rule 3bw] must install `__gerbil-path-normalize` in `gerbil-runtime-init!`"
            )
    drv_ss = src_root / "gerbil" / "compiler" / "driver.ss"
    if drv_ss.is_file():
        drv_txt = strip_scheme_comments(drv_ss.read_text(encoding="utf-8", errors="replace"))
        for req in (
            "gsc-resolve-fast-o0-cc-plan",
            "gsc-fast-o0-cc-sig",
            "gsc-probe-fast-o0-cc!",
            "gsc-rewrite-fast-o0-base-flags",
            "gsc-fast-o0-user-flags-safe?",
        ):
            if req not in drv_txt:
                errors.append(
                    f"src/gerbil/compiler/driver.ss: [Rule 3bw] missing fail-closed fast-O0 C backend construct `{req}`"
                )
    bnd_ss = src_root / "std" / "make" / "build" / "bundle.ss"
    if bnd_ss.is_file():
        if "gsc-resolve-fast-o0-cc-plan" not in strip_scheme_comments(bnd_ss.read_text(encoding="utf-8", errors="replace")):
            errors.append(
                "src/std/make/build/bundle.ss: [Rule 3bw] `bundle-fused-link!` must wire `gsc-resolve-fast-o0-cc-plan`"
            )

    # Rule 3bx: enforce thread-private wait-free L1 + sharded `current-expander-lazy-cache`,
    # fused single-lookup `core-expand-head/bind` + `stx-pair-car`, and `gsc-apply-unopt-cc-options`.
    exp_stx_ss = src_root / "gerbil" / "expander" / "stx.ss"
    if exp_stx_ss.is_file():
        stx_txt = strip_scheme_comments(exp_stx_ss.read_text(encoding="utf-8", errors="replace"))
        for req in ("+stx-not-pair+", "stx-pair-car"):
            if req not in stx_txt:
                errors.append(
                    f"src/gerbil/expander/stx.ss: [Rule 3bx] missing allocation-free head-car construct `{req}`"
                )
    exp_core_ss = src_root / "gerbil" / "expander" / "core.ss"
    if exp_core_ss.is_file():
        ec_txt = strip_scheme_comments(exp_core_ss.read_text(encoding="utf-8", errors="replace"))
        for req in (
            "__primordial-expander-lazy-cache-cell",
            "__expander-lazy-cache-l1",
            "__expander-lazy-cache-tables",
            "core-expand-head/bind",
            "core-expand-expression/head",
        ):
            if req not in ec_txt:
                errors.append(
                    f"src/gerbil/expander/core.ss: [Rule 3bx] missing expander hot-path construct `{req}`"
                )
    if drv_ss.is_file():
        drv_txt = strip_scheme_comments(drv_ss.read_text(encoding="utf-8", errors="replace"))
        if "gsc-apply-unopt-cc-options" not in drv_txt:
            errors.append(
                "src/gerbil/compiler/driver.ss: [Rule 3bx] missing `gsc-apply-unopt-cc-options` for `optimize: #f` auto `-O0` routing"
            )

    # Rule 3by: enforce fail-closed POSIX Copy-on-Write Test Zygote primitives (`:std/os/zygote`)
    # and Resident Zygote integration in `src/tools/gxtest.ss` (`gxtest_cow_zygote_and_resident_pool.qnt`).
    zyg_h = src_root / "std" / "os" / "zygote-native.h"
    zyg_ss = src_root / "std" / "os" / "zygote.ss"
    gxt_ss = src_root / "tools" / "gxtest.ss"
    if zyg_h.is_file():
        zh_txt = zyg_h.read_text(encoding="utf-8", errors="replace")
        for req in (
            "gerbil_zygote_os_thread_count",
            "gerbil_zygote_fork_safe",
            "gerbil_zygote_lock_open",
            "gerbil_zygote_stat_sig",
        ):
            if req not in zh_txt:
                errors.append(
                    f"src/std/os/zygote-native.h: [Rule 3by] missing native zygote primitive `{req}`"
                )
    if zyg_ss.is_file():
        zs_txt = strip_scheme_comments(zyg_ss.read_text(encoding="utf-8", errors="replace"))
        for req in (
            "zygote-single-threaded?",
            "zygote-fork-safe",
            "zygote-watch-table-stale?",
        ):
            if req not in zs_txt:
                errors.append(
                    f"src/std/os/zygote.ss: [Rule 3by] missing zygote safety construct `{req}`"
                )
    if gxt_ss.is_file():
        gx_txt = strip_scheme_comments(gxt_ss.read_text(encoding="utf-8", errors="replace"))
        for req in (
            "gxtest-zygote-eligible?",
            "gxtest-zygote-ffi-or-side-effect-module?",
            "gxtest-zygote-record-watched!",
            "gxtest-zygote-reap-all!",
            "run-zygote-server",
            "run-zygote-tests",
        ):
            if req not in gx_txt:
                errors.append(
                    f"src/tools/gxtest.ss: [Rule 3by] missing resident CoW zygote construct `{req}`"
                )

    # Rule 3bz: enforce tiered dynamic C backend, Gambit codegen de-bloat,
    # proportional work-conserving Stage-0 elastic scheduler, and fail-closed
    # binary `.ssib` module interface snapshots (`tiered_fast_native_build_and_binary_ssi.qnt`).
    exp_mod_ss = src_root / "gerbil" / "expander" / "module.ss"
    wrk_ss = src_root / "std" / "make" / "build" / "worker.ss"
    if exp_mod_ss.is_file():
        em_txt = strip_scheme_comments(exp_mod_ss.read_text(encoding="utf-8", errors="replace"))
        for req in (
            "core-try-read-binary-ssi",
            "core-compiled-ssi-binary-hit-count",
            "gerbil-ssib-v2",
            "core-file-content-fingerprint",
            "u8vector->object",
        ):
            if req not in em_txt:
                errors.append(
                    f"src/gerbil/expander/module.ss: [Rule 3bz] missing binary `.ssib` snapshot construct `{req}`"
                )
    if drv_ss.is_file():
        drv_txt = strip_scheme_comments(drv_ss.read_text(encoding="utf-8", errors="replace"))
        for req in (
            "emit-compiled-ssib!",
            "gsc-codegen-mode",
            "gsc-dynamic-cc-tier",
            "gerbil-ssib-v2",
            "(inlining-limit 0)",
        ):
            if req not in drv_txt:
                errors.append(
                    f"src/gerbil/compiler/driver.ss: [Rule 3bz] missing tiered native build / `.ssib` construct `{req}`"
                )
    if wrk_ss.is_file():
        wk_txt = strip_scheme_comments(wrk_ss.read_text(encoding="utf-8", errors="replace"))
        for req in (
            "bs-stage0-elastic-limit",
            "(fxmax fe-cap (fxmin s0-cap (fx- total-cap p)))",
            "gsc-skip-phi-native?",
        ):
            if req not in wk_txt:
                errors.append(
                    f"src/std/make/build/worker.ss: [Rule 3bz/3ca] missing Stage-0 elastic / fast-meta CAS construct `{req}`"
                )

    # Rule 3ca: enforce parallel root-closure spec projection (`discover-module-closure` +
    # `defbuild-script`), single-pass `%%app-dotted`, fail-closed fast-tier interpreted meta
    # (`gsc-skip-phi-native?` + stale native cleanup), and zero-waste buffered bundle linker
    # (`parallel_closure_fast_meta_and_bundle_link.qnt`).
    deps_ss = src_root / "std" / "make" / "build" / "deps.ss"
    bs_ss = src_root / "std" / "build-script.ss"
    bndl_ss = src_root / "std" / "make" / "build" / "bundle.ss"
    using_ss = src_root / "gerbil" / "core" / "contract" / "using.ss"
    if deps_ss.is_file():
        dp_txt = strip_scheme_comments(deps_ss.read_text(encoding="utf-8", errors="replace"))
        for req in ("discover-module-closure", "parallel-map", "fail-closed?"):
            if req not in dp_txt:
                errors.append(
                    f"src/std/make/build/deps.ss: [Rule 3ca] missing parallel root-closure construct `{req}`"
                )
    if bs_ss.is_file():
        bs_txt = strip_scheme_comments(bs_ss.read_text(encoding="utf-8", errors="replace"))
        for req in ("bs-resolve-build-spec", "discover-module-closure", "roots:", "closure:"):
            if req not in bs_txt:
                errors.append(
                    f"src/std/build-script.ss: [Rule 3ca] missing unified build-script closure construct `{req}`"
                )
    if drv_ss.is_file():
        drv_txt = strip_scheme_comments(drv_ss.read_text(encoding="utf-8", errors="replace"))
        for req in (
            "gsc-skip-phi-native?",
            "cleanup-stale-phi-native-artifacts!",
            "make-c-buf-writer",
            "gambit-write-nstring/buf!",
            "cbuf-flush!",
        ):
            if req not in drv_txt:
                errors.append(
                    f"src/gerbil/compiler/driver.ss: [Rule 3ca] missing fast-meta / buffered linkfile construct `{req}`"
                )
    if bndl_ss.is_file():
        bn_txt = strip_scheme_comments(bndl_ss.read_text(encoding="utf-8", errors="replace"))
        if "bundle-phase-scm-name?" not in bn_txt:
            errors.append(
                "src/std/make/build/bundle.ss: [Rule 3ca] missing zero-waste bundle walk helper `bundle-phase-scm-name?`"
            )
    if using_ss.is_file():
        us_txt = strip_scheme_comments(using_ss.read_text(encoding="utf-8", errors="replace"))
        if "expand-dotted-app" not in us_txt:
            errors.append(
                "src/gerbil/core/contract/using.ss: [Rule 3ca] missing single-pass `expand-dotted-app` fast path"
            )

    # Rule 3cb: enforce Pre-Warmed POSIX CoW Fork-Zygote Stage-0 Worker Pool,
    # Flattened Depth-1 Multi-Mark `syntax-wrap`, Power-of-2 Bitmask Hash Tables,
    # Compact Zero-PRNG `local-context`, and 4-Slot Epoch-Guarded Lazy MRU
    # (`stage0_cow_zygote_and_expander_algebra.qnt`).
    s0w_ss = src_root / "std" / "make" / "build" / "stage0-worker.ss"
    s0p_ss = src_root / "std" / "make" / "build" / "stage0-pool.ss"
    tbl_ss = src_root / "gerbil" / "runtime" / "table.ss"
    hsh_ss = src_root / "gerbil" / "runtime" / "hash.ss"
    stx_ss = src_root / "gerbil" / "expander" / "stx.ss"
    cor_ss = src_root / "gerbil" / "expander" / "core.ss"
    if not s0w_ss.is_file():
        errors.append(
            "src/std/make/build/stage0-worker.ss: [Rule 3cb] missing compiled Stage-0 worker & CoW Zygote seed module"
        )
    else:
        s0w_txt = strip_scheme_comments(s0w_ss.read_text(encoding="utf-8", errors="replace"))
        for req in (
            "stage0-zygote-seed-main",
            "stage0-worker-stdio-main",
            "stage0-external-prewarm-ids",
            "zygote-single-threaded?",
            "zygote-fork-safe",
            "stage0-zygote-reap-all!",
        ):
            if req not in s0w_txt:
                errors.append(
                    f"src/std/make/build/stage0-worker.ss: [Rule 3cb] missing CoW Stage-0 Zygote construct `{req}`"
                )
    if s0p_ss.is_file():
        s0p_txt = strip_scheme_comments(s0p_ss.read_text(encoding="utf-8", errors="replace"))
        for req in (
            "stage0-zygote-fork-count",
            "spawn-zygote-worker",
            "spawn-direct-worker",
            "unix-connect",
        ):
            if req not in s0p_txt:
                errors.append(
                    f"src/std/make/build/stage0-pool.ss: [Rule 3cb] missing CoW Stage-0 pool construct `{req}`"
                )
    if tbl_ss.is_file():
        tb_txt = strip_scheme_comments(tbl_ss.read_text(encoding="utf-8", errors="replace"))
        for req in ("##symbol-hash", "(fx- size 2)", "(fxarithmetic-shift-left i 1)"):
            if req not in tb_txt:
                errors.append(
                    f"src/gerbil/runtime/table.ss: [Rule 3cb] missing power-of-2 bitmask / inline hash construct `{req}`"
                )
    if hsh_ss.is_file():
        hs_txt = strip_scheme_comments(hsh_ss.read_text(encoding="utf-8", errors="replace"))
        for req in ("make-local-symbolic-hash-table", "make-symbolic-hash-table/unseeded"):
            if req not in hs_txt:
                errors.append(
                    f"src/gerbil/runtime/hash.ss: [Rule 3cb] missing compact zero-PRNG symbolic table construct `{req}`"
                )
    if stx_ss.is_file():
        sx_txt = strip_scheme_comments(stx_ss.read_text(encoding="utf-8", errors="replace"))
        for req in ("apply-marks-outer", "compose-outer-marks", "stx-wrap-outer"):
            if req not in sx_txt:
                errors.append(
                    f"src/gerbil/expander/stx.ss: [Rule 3cb] missing flattened multi-mark syntax-wrap construct `{req}`"
                )
    if cor_ss.is_file():
        cr_txt = strip_scheme_comments(cor_ss.read_text(encoding="utf-8", errors="replace"))
        for req in ("make-local-symbolic-hash-table", "(##vector-set! cache 9 #f)", "apply-marks-outer"):
            if req not in cr_txt:
                errors.append(
                    f"src/gerbil/expander/core.ss: [Rule 3cb] missing 4-slot MRU / compact local-context / flat-wrap construct `{req}`"
                )

    # Rule 3cc: enforce Portable Content-Fingerprint Binary `.ssib` v2,
    # Stat-Validated Bounded AST Cache (`read-syntax-from-file`),
    # Inlined Direct Symbolic-Table Probe + Unified Frozen-Context Expander MRU +
    # Explicit Env Threading, and Explicit `-O0` Fast-Meta Eligibility
    # (`portable_ssib_ast_cache_and_unified_expander.qnt`).
    mod_ss_cc = src_root / "gerbil" / "expander" / "module.ss"
    drv_ss_cc = src_root / "gerbil" / "compiler" / "driver.ss"
    syn_ss_cc = src_root / "gerbil" / "runtime" / "syntax.ss"
    snp_ss_cc = src_root / "std" / "make" / "cas" / "snapshot.ss"
    bbl_ss_cc = src_root / "build" / "build-bundle.ss"
    if mod_ss_cc.is_file():
        md_txt = strip_scheme_comments(mod_ss_cc.read_text(encoding="utf-8", errors="replace"))
        for req in ("gerbil-ssib-v2", "core-file-content-fingerprint", "__module-pkg-dir-cell"):
            if req not in md_txt:
                errors.append(
                    f"src/gerbil/expander/module.ss: [Rule 3cc] missing portable .ssib v2 / pkg-dir cache construct `{req}`"
                )
    if drv_ss_cc.is_file():
        dr_txt = strip_scheme_comments(drv_ss_cc.read_text(encoding="utf-8", errors="replace"))
        for req in ("gerbil-ssib-v2", "(record-compilation-file! ssib-path)", '(equal? user-opt "-O0")'):
            if req not in dr_txt:
                errors.append(
                    f"src/gerbil/compiler/driver.ss: [Rule 3cc] missing portable .ssib v2 / CAS record / explicit -O0 fast-meta construct `{req}`"
                )
    if syn_ss_cc.is_file():
        sy_txt = strip_scheme_comments(syn_ss_cc.read_text(encoding="utf-8", errors="replace"))
        for req in ("__syntax-read-cache", "__syntax-file-stat-if-stable", "(< (+ mt 2.0) now)", "syntax-read-cache-stats", "syntax-read-cache-clear!"):
            if req not in sy_txt:
                errors.append(
                    f"src/gerbil/runtime/syntax.ss: [Rule 3cc] missing stat-validated bounded AST cache construct `{req}`"
                )
    if cor_ss.is_file():
        cr_txt = strip_scheme_comments(cor_ss.read_text(encoding="utf-8", errors="replace"))
        for req in ("fast-symtab-ref", "core-resolve-identifier/env", "resolve-identifier/env", "unused-obj"):
            if req not in cr_txt:
                errors.append(
                    f"src/gerbil/expander/core.ss: [Rule 3cc] missing inlined symbolic-table probe / explicit env threading construct `{req}`"
                )
    if snp_ss_cc.is_file():
        sp_txt = strip_scheme_comments(snp_ss_cc.read_text(encoding="utf-8", errors="replace"))
        if '".ssib"' not in sp_txt:
            errors.append(
                'src/std/make/cas/snapshot.ss: [Rule 3cc] missing ".ssib" in `snap-baseline-file-relevant?`'
            )
    if bbl_ss_cc.is_file():
        bb_txt = strip_scheme_comments(bbl_ss_cc.read_text(encoding="utf-8", errors="replace"))
        if "backfill-compiled-ssib!" not in bb_txt:
            errors.append(
                "src/build/build-bundle.ss: [Rule 3cc] missing `backfill-compiled-ssib!` for complete build/lib `.ssib` v2 coverage"
            )

    # Rule 3cd: enforce Unified `defbuild-script` Lazy/Witness Spec Cache & Parallel
    # Spec Branches, Portable Binary `.ssxi.ssb` v1 & Stage-0 Zygote External `.ssxi`
    # Pre-Warm, Balanced Work-Conserving Stage-0 Elastic Floor with CV Wakeup, and
    # Unified `phi=0`/`phi!=0` Expander MRU + Open-`.ss` Fast Path
    # (`unified_defbuild_spec_cache_stage0_ssxib_and_fast_expander.qnt`).
    bs_ss_cd = src_root / "std" / "build-script.ss"
    opt_ss_cd = src_root / "gerbil" / "compiler" / "optimize.ss"
    drv_ss_cd = src_root / "gerbil" / "compiler" / "driver.ss"
    s0w_ss_cd = src_root / "std" / "make" / "build" / "stage0-worker.ss"
    dep_ss_cd = src_root / "std" / "make" / "build" / "deps.ss"
    wrk_ss_cd = src_root / "std" / "make" / "build" / "worker.ss"
    cor_ss_cd = src_root / "gerbil" / "expander" / "core.ss"
    snp_ss_cd = src_root / "std" / "make" / "cas" / "snapshot.ss"
    bbl_ss_cd = src_root / "build" / "build-bundle.ss"
    if bs_ss_cd.is_file():
        bs_txt = strip_scheme_comments(bs_ss_cd.read_text(encoding="utf-8", errors="replace"))
        for req in ("resolve-cached-build-spec", "gerbil-spec-cache-v1", "bs-eval-spec-branches", "parallel-spec:", "(lambda () build-spec)"):
            if req not in bs_txt:
                errors.append(
                    f"src/std/build-script.ss: [Rule 3cd] missing lazy/witness spec cache or parallel-spec construct `{req}`"
                )
    if opt_ss_cd.is_file():
        op_txt = strip_scheme_comments(opt_ss_cd.read_text(encoding="utf-8", errors="replace"))
        for req in ("optimizer-try-read-binary-ssxi", "gerbil-ssxib-v1", "core-file-content-fingerprint", "optimizer-ssxib-stats"):
            if req not in op_txt:
                errors.append(
                    f"src/gerbil/compiler/optimize.ss: [Rule 3cd] missing portable .ssxi.ssb v1 reader construct `{req}`"
                )
    if drv_ss_cd.is_file():
        dr_txt = strip_scheme_comments(drv_ss_cd.read_text(encoding="utf-8", errors="replace"))
        for req in ("emit-compiled-ssxib!", "gerbil-ssxib-v1", "(record-compilation-file! ssxib-path)"):
            if req not in dr_txt:
                errors.append(
                    f"src/gerbil/compiler/driver.ss: [Rule 3cd] missing portable .ssxi.ssb v1 emitter construct `{req}`"
                )
    if s0w_ss_cd.is_file():
        sw_txt = strip_scheme_comments(s0w_ss_cd.read_text(encoding="utf-8", errors="replace"))
        for req in ("gxc#optimizer-load-ssxi-deps", "gxc#optimizer-load-ssxi"):
            if req not in sw_txt:
                errors.append(
                    f"src/std/make/build/stage0-worker.ss: [Rule 3cd] missing Stage-0 Zygote external .ssxi pre-warm `{req}`"
                )
    if dep_ss_cd.is_file():
        dp_txt = strip_scheme_comments(dep_ss_cd.read_text(encoding="utf-8", errors="replace"))
        for req in ("stage0-elastic-floor", "stage0-busy-cv"):
            if req not in dp_txt:
                errors.append(
                    f"src/std/make/build/deps.ss: [Rule 3cd] missing balanced Stage-0 elastic floor / CV construct `{req}`"
                )
    if wrk_ss_cd.is_file():
        wk_txt = strip_scheme_comments(wrk_ss_cd.read_text(encoding="utf-8", errors="replace"))
        for req in ("BuildState-stage0-elastic-floor", "BuildState-stage0-busy-cv", "condition-variable-broadcast!"):
            if req not in wk_txt:
                errors.append(
                    f"src/std/make/build/worker.ss: [Rule 3cd] missing balanced Stage-0 elastic slot / CV wakeup construct `{req}`"
                )
    if cor_ss_cd.is_file():
        cr_txt = strip_scheme_comments(cor_ss_cd.read_text(encoding="utf-8", errors="replace"))
        for req in ("core-source-module-context?", "core-context-resolve-at/cache", "core-expander-mru-promote-frozen!"):
            if req not in cr_txt:
                errors.append(
                    f"src/gerbil/expander/core.ss: [Rule 3cd] missing unified phi=0/phi!=0 MRU or open-.ss fast-path construct `{req}`"
                )
    if snp_ss_cd.is_file():
        sp_txt = strip_scheme_comments(snp_ss_cd.read_text(encoding="utf-8", errors="replace"))
        if '".ssxi.ssb"' not in sp_txt:
            errors.append(
                'src/std/make/cas/snapshot.ss: [Rule 3cd] missing ".ssxi.ssb" in `snap-baseline-file-relevant?`'
            )
    if bbl_ss_cd.is_file():
        bb_txt = strip_scheme_comments(bbl_ss_cd.read_text(encoding="utf-8", errors="replace"))
        if "emit-compiled-ssxib!" not in bb_txt:
            errors.append(
                "src/build/build-bundle.ss: [Rule 3cd] missing `emit-compiled-ssxib!` backfill for build/lib `.ssxi.ssb` coverage"
            )

    # Rule 3ce: enforce Zero-C Pure-Scheme Dev/Check Fast-Build Tier fail-closed
    # FFI/release guards, stale native object/bundle cleanup, cross-tier CAS
    # isolation, and Zero-Allocation Mark-Invariant Datum & Peeled-Spine Syntax
    # Algebra (`zero_c_dev_tier_and_zero_alloc_stx_expander.qnt`).
    cbase_txt_all = read_compiler_base_text(src_root)
    cbase_cleaned_all = strip_scheme_comments(cbase_txt_all) if cbase_txt_all is not None else None
    comp_ss_ce = src_root / "gerbil" / "compiler" / "compile.ss"
    cdrv_ss_ce = src_root / "gerbil" / "compiler" / "driver.ss"
    set_ss_ce = src_root / "std" / "make" / "build" / "settings.ss"
    fp_ss_ce = src_root / "std" / "make" / "build" / "fastpath.ss"
    bnd_ss_ce = src_root / "std" / "make" / "build" / "bundle.ss"
    cg_ss_ce = src_root / "std" / "make" / "compiler-graph.ss"
    stx_ss_ce = src_root / "gerbil" / "expander" / "stx.ss"
    if cbase_cleaned_all is not None:
        if "current-compile-fast-runtime" not in cbase_cleaned_all:
            errors.append(
                "src/gerbil/compiler/base.ss: [Rule 3ce] missing `current-compile-fast-runtime` parameter"
            )
    if comp_ss_ce.is_file():
        cp_txt = strip_scheme_comments(comp_ss_ce.read_text(encoding="utf-8", errors="replace"))
        if "apply-find-foreign-code" not in cp_txt:
            errors.append(
                "src/gerbil/compiler/compile.ss: [Rule 3ce] missing AST FFI classifier `apply-find-foreign-code`"
            )
    if cdrv_ss_ce.is_file():
        dr_txt = strip_scheme_comments(cdrv_ss_ce.read_text(encoding="utf-8", errors="replace"))
        for req in ("gsc-resolve-fast-runtime-flag", "gsc-skip-runtime-native?", "scm-code-has-foreign?", "scm-file-has-foreign-forms?", "cleanup-stale-native-artifacts!"):
            if req not in dr_txt:
                errors.append(
                    f"src/gerbil/compiler/driver.ss: [Rule 3ce] missing Zero-C fail-closed construct `{req}`"
                )
    if set_ss_ce.is_file():
        st_txt = strip_scheme_comments(set_ss_ce.read_text(encoding="utf-8", errors="replace"))
        if "settings-fast-runtime" not in st_txt:
            errors.append(
                "src/std/make/build/settings.ss: [Rule 3ce] missing `settings-fast-runtime` field"
            )
    if fp_ss_ce.is_file():
        fp_txt = strip_scheme_comments(fp_ss_ce.read_text(encoding="utf-8", errors="replace"))
        for req in ("gsc-skip-runtime-native?", "runtime-phase-ready?", "scm-file-has-foreign-forms?"):
            if req not in fp_txt:
                errors.append(
                    f"src/std/make/build/fastpath.ss: [Rule 3ce] missing Dev<->Native freshness construct `{req}`"
                )
    if bnd_ss_ce.is_file():
        bn_txt = strip_scheme_comments(bnd_ss_ce.read_text(encoding="utf-8", errors="replace"))
        if "(and (null? compiled-entries) (gsc-skip-runtime-native?))" not in bn_txt:
            errors.append(
                "src/std/make/build/bundle.ss: [Rule 3ce] missing stale-bundle unlink guard for 0-object Zero-C builds"
            )
    if cg_ss_ce.is_file():
        cg_txt = strip_scheme_comments(cg_ss_ce.read_text(encoding="utf-8", errors="replace"))
        if "CompilerGraph-fast-runtime?" not in cg_txt:
            errors.append(
                "src/std/make/compiler-graph.ss: [Rule 3ce] missing cross-tier `CompilerGraph-fast-runtime?` isolation"
            )
    if stx_ss_ce.is_file():
        sx_txt = strip_scheme_comments(stx_ss_ce.read_text(encoding="utf-8", errors="replace"))
        for req in ("stx-mark-invariant-datum?", "stx-pair-cdr"):
            if req not in sx_txt:
                errors.append(
                    f"src/gerbil/expander/stx.ss: [Rule 3ce] missing zero-alloc syntax algebra construct `{req}`"
                )

    # Rule 3cf: enforce Multi-Client Multiplexed CoW Test Zygote, Transitive
    # Safe-Subgraph Topological Prewarmer, Stable Socket Path, and Content-Addressed
    # Test-Expansion Binary Cache (`multiplexed_zygote_transitive_prewarm_and_test_expand_cache.qnt`).
    zyg_h_cf = src_root / "std" / "os" / "zygote-native.h"
    zyg_ss_cf = src_root / "std" / "os" / "zygote.ss"
    gxt_ss_cf = src_root / "tools" / "gxtest.ss"
    if zyg_h_cf.is_file():
        zh_txt = zyg_h_cf.read_text(encoding="utf-8", errors="replace")
        for req in ("gerbil_zygote_sigchld_init", "gerbil_zygote_sigchld_reset_child", "gerbil_zygote_poll_many", "gerbil_zygote_fd_read_nonblock"):
            if req not in zh_txt:
                errors.append(
                    f"src/std/os/zygote-native.h: [Rule 3cf] missing multiplexed zygote native primitive `{req}`"
                )
    if zyg_ss_cf.is_file():
        zs_txt = strip_scheme_comments(zyg_ss_cf.read_text(encoding="utf-8", errors="replace"))
        for req in ("zygote-sigchld-init!", "zygote-sigchld-reset-child!", "zygote-poll-many", "zygote-fd-read-nonblock"):
            if req not in zs_txt:
                errors.append(
                    f"src/std/os/zygote.ss: [Rule 3cf] missing exported multiplexed zygote primitive `{req}`"
                )
    if gxt_ss_cf.is_file():
        gx_txt = strip_scheme_comments(gxt_ss_cf.read_text(encoding="utf-8", errors="replace"))
        for req in (
            "gxtest-zygote-collect-transitive-prewarm",
            "gxtest-zygote-transitive-pure?",
            "gxtest-expand-form-serializable?",
            "gxtest-expand-cache-key",
            "gxtest-prepare-module-cached",
            "zygote-sigchld-reset-child!",
            "zygote-poll-many",
            "disconnect-client-hup!",
            "release-listener!",
            "\"/tmp/gz-\"",
        ):
            if req not in gx_txt:
                errors.append(
                    f"src/tools/gxtest.ss: [Rule 3cf] missing multiplexed zygote / expand-cache construct `{req}`"
                )

    # Rule 3cg: enforce Hierarchical Local-Context Bloom Index, Zero-Alloc Inline
    # 2-Slot Storage, Bare Unwrapped symbol-hash-table Spill, Late-Outer-Mutation
    # Version Guard, and Wait-Free phi!=0 Boundary Skip
    # (`local_context_bloom_index_and_inline_storage.qnt`).
    exp_core_cg = src_root / "gerbil" / "expander" / "core.ss"
    if exp_core_cg.is_file():
        ec_txt = strip_scheme_comments(exp_core_cg.read_text(encoding="utf-8", errors="replace"))
        for req in (
            "local-bloom-sig",
            "&local-context-boundary",
            "&local-context-root-box",
            "&local-context-snap-ver",
            "&local-context-self-bloom",
            "&local-context-chain-bloom",
            "&local-context-has-child?",
            "local-context-get",
            "local-context-put!",
            "local-context-spill-to-hash!",
            "__expander-context-slot-table",
        ):
            if req not in ec_txt:
                errors.append(
                    f"src/gerbil/expander/core.ss: [Rule 3cg] missing local-context Bloom/inline storage construct `{req}`"
                )
        # Ensure local-context::init! never re-introduces global gensym contention or eager HashTable alloc
        m_init = re.search(r"\(defmethod\s+\{:init!\s+local-context\}(.*?)\n\(defstruct\s+binding", ec_txt, re.S)
        if m_init:
            init_body = m_init.group(1)
            if "(gensym " in init_body:
                errors.append(
                    "src/gerbil/expander/core.ss: [Rule 3cg] forbidden `(gensym ...)` in `{:init! local-context}` "
                    "(causes global SMP gensym lock contention on every lexical frame)"
                )
            if "make-local-symbolic-hash-table" in init_body:
                errors.append(
                    "src/gerbil/expander/core.ss: [Rule 3cg] forbidden eager `make-local-symbolic-hash-table` in "
                    "`{:init! local-context}` (must stay zero-alloc inline until 3rd distinct symbol key)"
                )

    # Rule 3ch: enforce Whole-Chain Unified Expander Resolution Cache (Model 50)
    # and `gxtest` isolated subprocess `--no-zygote` / `--no-daemon` forwarding.
    exp_core_ch = src_root / "gerbil" / "expander" / "core.ss"
    exp_mod_ch = src_root / "gerbil" / "expander" / "module.ss"
    gxt_ss_ch = src_root / "tools" / "gxtest.ss"
    if exp_core_ch.is_file():
        ec_txt = strip_scheme_comments(exp_core_ch.read_text(encoding="utf-8", errors="replace"))
        for req in (
            "__expander-invalidation-epoch-mutex",
            "__module-context-slot-mut-ver",
            "core-extract-raw-symtab",
            "core-source-path?",
            "core-expander-cache-reset!",
            "fast-expander-cache-prepare!",
            "core-context-chain-frozen?",
            "core-expander-mru-promote-source!",
            "core-expander-mru-refresh-source!",
            "core-expander-cache-on-source-put!",
            "&module-context-raw-symtab",
            "&module-context-src-mod?",
            "&phi-context-mut-ver",
        ):
            if req not in ec_txt:
                errors.append(
                    f"src/gerbil/expander/core.ss: [Rule 3ch] missing whole-chain expander cache construct `{req}`"
                )
        m_src_pred = re.search(r"\(def\s+\(core-source-module-context\?\s+ctx\)(.*?)\n\(def\s+\(core-context-resolve-at", ec_txt, re.S)
        if m_src_pred and "string-ref" in m_src_pred.group(1):
            errors.append(
                "src/gerbil/expander/core.ss: [Rule 3ch] `core-source-module-context?` must read precomputed "
                "`&module-context-src-mod?` instead of per-lookup `string-ref` suffix scanning"
            )
    if exp_mod_ch.is_file():
        em_txt = strip_scheme_comments(exp_mod_ch.read_text(encoding="utf-8", errors="replace"))
        for req in ("core-extract-raw-symtab", "core-source-path?"):
            if req not in em_txt:
                errors.append(
                    f"src/gerbil/expander/module.ss: [Rule 3ch] missing module-context init fast-slot helper `{req}`"
                )
    if gxt_ss_ch.is_file():
        gx_txt = strip_scheme_comments(gxt_ss_ch.read_text(encoding="utf-8", errors="replace"))
        m_iso = re.search(r"\(def\s+options\s+\[program\s+([^\]]+)\]", gx_txt, re.S)
        if not m_iso or '"--no-zygote"' not in m_iso.group(1) or '"--no-daemon"' not in m_iso.group(1):
            errors.append(
                "src/tools/gxtest.ss: [Rule 3ch] `run-isolated-tests` child `options` must unconditionally forward "
                "`\"--no-zygote\"` and `\"--no-daemon\"` (`inv_GxtestIsolatedSubprocessNeverEntersZygote`)"
            )

    # Rule 3ci: enforce Syntax-Wrapper Algebra, Single-Hop AST Peel, and Fused syntax-case
    # Dispatch invariants (Model 51).
    stx_ss_ci = src_root / "gerbil" / "expander" / "stx.ss"
    common_ss_ci = src_root / "gerbil" / "expander" / "common.ss"
    stxcase_ss_ci = src_root / "gerbil" / "expander" / "stxcase.ss"
    core_exp_ci = src_root / "gerbil" / "core" / "expander.ss"
    opt_ann_ci = src_root / "gerbil" / "compiler" / "optimize-ann.ss"
    using_ss_ci = src_root / "gerbil" / "core" / "contract" / "using.ss"
    sugar_ss_ci = src_root / "gerbil" / "core" / "sugar.ss"
    if stx_ss_ci.is_file():
        stx_txt = strip_scheme_comments(stx_ss_ci.read_text(encoding="utf-8", errors="replace"))
        for req in ("(def (stx-pair-e ", "(def (stx-wrap-outer-list ", "(##type-id (##structure-type "):
            if req not in stx_txt:
                errors.append(
                    f"src/gerbil/expander/stx.ss: [Rule 3ci] missing syntax-wrapper algebra construct `{req}`"
                )
    if common_ss_ci.is_file():
        cm_txt = strip_scheme_comments(common_ss_ci.read_text(encoding="utf-8", errors="replace"))
        for req in ("stx-pair-e", "stx-pair-car", "stx-pair-cdr", "+stx-not-pair+"):
            if req not in cm_txt:
                errors.append(
                    f"src/gerbil/expander/common.ss: [Rule 3ci] missing fused core-syntax-case construct `{req}`"
                )
    if stxcase_ss_ci.is_file():
        sc_txt = strip_scheme_comments(stxcase_ss_ci.read_text(encoding="utf-8", errors="replace"))
        for req in ("'stx-pair-e", "'stx-pair-car", "'stx-pair-cdr", "'+stx-not-pair+", "stx-wrap-outer-list"):
            if req not in sc_txt:
                errors.append(
                    f"src/gerbil/expander/stxcase.ss: [Rule 3ci] missing fused syntax-case / spine construct `{req}`"
                )
    if core_exp_ci.is_file():
        ce_txt = strip_scheme_comments(core_exp_ci.read_text(encoding="utf-8", errors="replace"))
        for req in ("stx-pair-e", "stx-pair-car", "stx-pair-cdr", "+stx-not-pair+"):
            if req not in ce_txt:
                errors.append(
                    f"src/gerbil/core/expander.ss: [Rule 3ci] missing ExpanderRuntime export `{req}`"
                )
    if opt_ann_ci.is_file():
        oa_txt = strip_scheme_comments(opt_ann_ci.read_text(encoding="utf-8", errors="replace"))
        for req in ("gx#stx-pair-e", "gx#stx-pair-car", "gx#stx-pair-cdr"):
            if req not in oa_txt:
                errors.append(
                    f"src/gerbil/compiler/optimize-ann.ss: [Rule 3ci] missing pure whitelist entry `{req}`"
                )
    if exp_core_ch.is_file():
        ec_txt2 = strip_scheme_comments(exp_core_ch.read_text(encoding="utf-8", errors="replace"))
        if "(def (core-quote-form " not in ec_txt2:
            errors.append(
                "src/gerbil/expander/core.ss: [Rule 3ci] missing shared-env `core-quote-form` helper"
            )
    if using_ss_ci.is_file():
        us_txt = strip_scheme_comments(using_ss_ci.read_text(encoding="utf-8", errors="replace"))
        if "(cons #'%%app tail)" not in us_txt:
            errors.append(
                "src/gerbil/core/contract/using.ss: [Rule 3ci] missing zero-splice `%%app-dotted` fast path"
            )
    if sugar_ss_ci.is_file():
        sg_txt = strip_scheme_comments(sugar_ss_ci.read_text(encoding="utf-8", errors="replace"))
        if "(define-values (parse-pair2)" not in sg_txt:
            errors.append(
                "src/gerbil/core/sugar.ss: [Rule 3ci] missing single-pass `~let` fast path"
            )

    # Rule 3cj: enforce Env-Threaded Core Expansion, Direct %%ref / %%app Fusion,
    # and Fast using / with-class / with-interface invariants (Model 52).
    top_ss_cj = src_root / "gerbil" / "expander" / "top.ss"
    if exp_core_ch.is_file():
        ec_txt3 = strip_scheme_comments(exp_core_ch.read_text(encoding="utf-8", errors="replace"))
        for req in (
            "(def (core-dotted-symbol? ",
            "(def (core-direct-ref-mode ",
            "(def (core-direct-app-mode ",
            "(def (core-expand-core-expr/env ",
            "(def (core-expand-expression/env ",
            "(def (core-quote-form/env ",
            "(def (core-quote-runtime-ref/env/bind ",
            "(__register-core-expr-env-hooks!",
        ):
            if req not in ec_txt3:
                errors.append(
                    f"src/gerbil/expander/core.ss: [Rule 3cj] missing env-threaded / direct-fusion construct `{req}`"
                )
    if top_ss_cj.is_file():
        tp_txt = strip_scheme_comments(top_ss_cj.read_text(encoding="utf-8", errors="replace"))
        for req in (
            "(def (core-expand-call%/env ",
            "(def (core-expand-if%/env ",
            "(def (core-expand-ref%/env ",
            "(def (core-expand-let-values%/env ",
            "(def (core-expand-lambda%/env ",
            "(__register-core-expr-env-hooks!",
        ):
            if req not in tp_txt:
                errors.append(
                    f"src/gerbil/expander/top.ss: [Rule 3cj] missing env-threaded core form `{req}`"
                )
    if using_ss_ci.is_file():
        us_txt2 = strip_scheme_comments(using_ss_ci.read_text(encoding="utf-8", errors="replace"))
        for req in ("(def (using-sigil-kind ", "(cons #'%%ref tail)", "(cons* #'%#let-values '() body)"):
            if req not in us_txt2:
                errors.append(
                    f"src/gerbil/core/contract/using.ss: [Rule 3cj] missing fast using/with-class/%%ref-dotted construct `{req}`"
                )

    # Rule 3ck: enforce Whole-Chain MRU Direct-Hook Mode Cache, Exact Type-ID Dispatch,
    # Zero-Throwaway-Allocation Quote/Key, and Single-Pass Let/Lambda Binding invariants (Model 53).
    if exp_core_ch.is_file():
        ec_txt4 = strip_scheme_comments(exp_core_ch.read_text(encoding="utf-8", errors="replace"))
        for req in (
            "(defrules fast-symtab-ref/u ()",
            "(def (core-resolve-direct-hook-mode/env ",
            "(##type-id (##structure-type ",
            "(local-bloom-sig '%%ref)",
            "(local-bloom-sig '%%app)",
        ):
            if req not in ec_txt4:
                errors.append(
                    f"src/gerbil/expander/core.ss: [Rule 3ck] missing MRU hook-cache / type-id dispatch construct `{req}`"
                )
    stx_ss_ck = src_root / "gerbil" / "expander" / "stx.ss"
    if stx_ss_ck.is_file():
        stx_txt = strip_scheme_comments(stx_ss_ck.read_text(encoding="utf-8", errors="replace"))
        for req in ("'gerbil#AST::t", "'gx#syntax-wrap::t", "'gx#identifier-wrap::t", "'gx#syntax-quote::t"):
            if req not in stx_txt:
                errors.append(
                    f"src/gerbil/expander/stx.ss: [Rule 3ck] missing exact type-id symbol `{req}`"
                )
    if top_ss_cj.is_file():
        tp_txt2 = strip_scheme_comments(top_ss_cj.read_text(encoding="utf-8", errors="replace"))
        for req in (
            "(def (core-parse-bind-values ",
            "(def (core-bind-and-quote-parsed-values!/env ",
            "(def (core-parse-let-bindings ",
        ):
            if req not in tp_txt2:
                errors.append(
                    f"src/gerbil/expander/top.ss: [Rule 3ck] missing single-pass bind/quote construct `{req}`"
                )

    # Rule 3cl: enforce 256-slot Direct-Mapped Whole-Chain & Hook Cache, Direct %#quote
    # Datum Bypass, Single-Unwrap Expression Head Fusion, and Single-Step Core Sugar Collapse (Model 54 / Model 56).
    if exp_core_ch.is_file():
        ec_txt5 = strip_scheme_comments(exp_core_ch.read_text(encoding="utf-8", errors="replace"))
        for req in (
            "(defrules core-expander-dm-index ()",
            "(def (core-expander-dm-find-entry ",
            "(def (core-direct-quote-mode ",
            "(def (core-expand-expression/head/env/pe ",
            "(local-bloom-sig '%#quote)",
            "(make-vector 256 #f)",
        ):
            if req not in ec_txt5:
                errors.append(
                    f"src/gerbil/expander/core.ss: [Rule 3cl] missing direct-mapped cache / quote bypass / head fusion construct `{req}`"
                )
    sugar_ss_cl = src_root / "gerbil" / "core" / "sugar.ss"
    if sugar_ss_cl.is_file():
        sg_txt2 = strip_scheme_comments(sugar_ss_cl.read_text(encoding="utf-8", errors="replace"))
        for req in (
            "(defsyntax% (let*-values stx)",
            "(defsyntax% (let* stx)",
            "(defsyntax% (letrec stx)",
            "(defsyntax% (letrec* stx)",
            "(defsyntax% (and stx)",
            "(defsyntax% (or stx)",
            "(defsyntax% (cond stx)",
            "#'%#let-values",
            "#'%#if",
        ):
            if req not in sg_txt2:
                errors.append(
                    f"src/gerbil/core/sugar.ss: [Rule 3cl] missing single-step core sugar collapse construct `{req}`"
                )

    # Rule 3cm: enforce Zero-##eval Closed Thunk Fast-Eval, Contract Using/With-Class/Dispatch
    # Fusion, Inline Nullable Checks, and Right-Sized Expander Hash Tables (Model 55).
    if exp_core_ch.is_file():
        ec_txt6 = strip_scheme_comments(exp_core_ch.read_text(encoding="utf-8", errors="replace"))
        for req in (
            "(def (core-fast-eval-compile-thunk stx)",
            "(eq? hd '%#lambda)",
            "(def (core-expander-make-chain-ctab ctx source?)",
            "1023",
            "511",
        ):
            if req not in ec_txt6:
                errors.append(
                    f"src/gerbil/expander/core.ss: [Rule 3cm] missing closed-thunk fast-eval / right-sized table construct `{req}`"
                )
    exp_mod_cm = src_root / "gerbil" / "expander" / "module.ss"
    if exp_mod_cm.is_file():
        em_txt = strip_scheme_comments(exp_mod_cm.read_text(encoding="utf-8", errors="replace"))
        if "(make-hash-table-symbolic size: 127)" not in em_txt:
            errors.append(
                "src/gerbil/expander/module.ss: [Rule 3cm] missing right-sized source module-context table `(make-hash-table-symbolic size: 127)`"
            )
    using_ss_cm = src_root / "gerbil" / "core" / "contract" / "using.ss"
    if using_ss_cm.is_file():
        us_txt = strip_scheme_comments(using_ss_cm.read_text(encoding="utf-8", errors="replace"))
        for req in (
            "(def (wrap-using-class-check var klass maybe? inner)",
            "(def (expand-using-class-batch specs body)",
            "(def (expand-using-interface type var iface-id body checked? checked-methods? maybe?)",
            "(def (try-parse-class-spec stx spec)",
        ):
            if req not in us_txt:
                errors.append(
                    f"src/gerbil/core/contract/using.ss: [Rule 3cm] missing single-step using / batch fusion / inline nullable construct `{req}`"
                )
        if "`(? (or not ,instance?))" in us_txt:
            errors.append(
                "src/gerbil/core/contract/using.ss: [Rule 3cm] legacy match-expanding `(? (or not ,instance?))` predicate still present"
            )
    iface_ss_cm = src_root / "gerbil" / "core" / "contract" / "interface.ss"
    if iface_ss_cm.is_file():
        if_txt = strip_scheme_comments(iface_ss_cm.read_text(encoding="utf-8", errors="replace"))
        if "(def (try-positional-fast sig args body)" not in if_txt:
            errors.append(
                "src/gerbil/core/contract/interface.ss: [Rule 3cm] missing pure-positional parallel fast path `try-positional-fast` in `with-dispatch-arguments`"
            )

    # Rule 3cn: enforce Unified phi-context Versioned Whole-Chain Cache, 256-slot dm-vec,
    # Zero-Epoch-Bump Pre-Publication .ssi / prelude-context Init, Cached Contract Locat
    # Formatter, and write-subu8vector fixnum::t Return Type (Model 56).
    if exp_core_ch.is_file():
        ec_txt7 = strip_scheme_comments(exp_core_ch.read_text(encoding="utf-8", errors="replace"))
        for req in (
            "(defstruct (phi-context  expander-context) (super up down mut-ver)",
            "(def __phi-context-slot-mut-ver 6)",
            "(def (core-context-init-put! ctx key val)",
            "(def (core-context-init-remove! ctx key)",
            "versioned-phi-cand?",
            "(fxand (##symbol-hash id) 255)",
        ):
            if req not in ec_txt7:
                errors.append(
                    f"src/gerbil/expander/core.ss: [Rule 3cn] missing unified phi-context versioned cache / init-put construct `{req}`"
                )
    if exp_mod_cm.is_file():
        em_txt2 = strip_scheme_comments(exp_mod_cm.read_text(encoding="utf-8", errors="replace"))
        for req in (
            "core-context-init-put!",
            "core-context-init-remove!",
            "(sync-lazy! 'frozen)",
            "touched-phis",
        ):
            if req not in em_txt2:
                errors.append(
                    f"src/gerbil/expander/module.ss: [Rule 3cn] missing zero-epoch-bump pre-publication .ssi init construct `{req}`"
                )
        if "(expander-table-set! tab +lazy-imports-key+" in em_txt2:
            errors.append(
                "src/gerbil/expander/module.ss: [Rule 3cn] raw `expander-table-set!` on `+lazy-imports-key+` bypasses epoch invalidation (must use `core-context-put!`)"
            )
    types_ss_cn = src_root / "gerbil" / "core" / "contract" / "types.ss"
    if types_ss_cn.is_file():
        ty_txt = strip_scheme_comments(types_ss_cn.read_text(encoding="utf-8", errors="replace"))
        for req in (
            "(def (format-contract-locat locat)",
            "(def (format-contract-locat-written-path path)",
            "__contract-locat-primordial-cache",
            "__contract-locat-locks",
        ):
            if req not in ty_txt:
                errors.append(
                    f"src/gerbil/core/contract/types.ss: [Rule 3cn] missing cached contract locat formatter construct `{req}`"
                )
    builtin_ssxi_cn = src_root / "gerbil" / "builtin.ssxi.ss"
    if builtin_ssxi_cn.is_file():
        bs_txt = strip_scheme_comments(builtin_ssxi_cn.read_text(encoding="utf-8", errors="replace"))
        if "(write-subu8vector [((u8vector::t fixnum::t fixnum::t) fixnum::t effect: (io))" not in bs_txt:
            errors.append(
                "src/gerbil/builtin.ssxi.ss: [Rule 3cn] `write-subu8vector` return type must be `fixnum::t` (matching Gambit runtime)"
            )

    # Rule 3co: enforce Frozen-Origin phi-context (`mut-ver = -1`), Nested Source Submodule
    # `core-source-path?` Classification, Non-Evicting Direct-Mapped Negative Eligibility
    # Sentinel, and Direct `identifier-wrap` Mark Folding (Model 57).
    if exp_core_ch.is_file():
        ec_txt8 = strip_scheme_comments(exp_core_ch.read_text(encoding="utf-8", errors="replace"))
        for req in (
            "(def (core-phi-origin-frozen? ctx)",
            "(def (core-context-chain-status ctx)",
            "(def (core-expander-dm-install-neg! cache ctx)",
            "(fx= (&phi-context-mut-ver c) -1)",
            "(fx= prev-ver -1)",
            "(symbol? leaf)",
        ):
            if req not in ec_txt8:
                errors.append(
                    f"src/gerbil/expander/core.ss: [Rule 3co] missing frozen-origin phi-context / negative-sentinel / nested-source construct `{req}`"
                )
    exp_stx_co = src_root / "gerbil" / "expander" / "stx.ss"
    if exp_stx_co.is_file():
        es_txt = strip_scheme_comments(exp_stx_co.read_text(encoding="utf-8", errors="replace"))
        for req in (
            "(def (compose-outer-marks-list outer-ms inner-ms)",
            "(compose-outer-marks-list outer-wm (&identifier-wrap-marks stx))",
            "(apply-mark mark (&identifier-wrap-marks stx))",
        ):
            if req not in es_txt:
                errors.append(
                    f"src/gerbil/expander/stx.ss: [Rule 3co] missing direct identifier-wrap mark-folding construct `{req}`"
                )

    # Rule 3cp: enforce Per-Session phi=0 syntax-quote ID Cache (`symbol-table-id-cache`),
    # Thread-Private `compile-context-stack` Pass-State Slots (`with-compile-local-env` /
    # `with-compile-path-type`), Direct-Dispatch Expression-Type Evaluators, Fast Predicate
    # Classification, Empty-Mutator Pass-6 Bypass, and Empty-Deferred Demand-Load Short-Circuit (Model 58).
    cmp_base_cp = src_root / "gerbil" / "compiler" / "base.ss"
    cmp_comp_cp = src_root / "gerbil" / "compiler" / "compile.ss"
    cmp_meth_cp = src_root / "gerbil" / "compiler" / "method.ss"
    cmp_otop_cp = src_root / "gerbil" / "compiler" / "optimize-top.ss"
    cmp_ocall_cp = src_root / "gerbil" / "compiler" / "optimize-call.ss"
    cmp_opt_cp = src_root / "gerbil" / "compiler" / "optimize.ss"
    if cbase_cleaned_all is not None:
        cb_txt = cbase_cleaned_all
        for req in (
            "(defstruct symbol-table (gensyms bindings id-cache)",
            "(def (symbol-table-invalidate-id-cache!",
            "(def (identifier-symbol+local? id)",
            "(def (compile-local-env-ref)",
            "(def (compile-path-type-ref)",
            "(defrule (with-compile-local-env",
            "(defrule (with-compile-path-type",
        ):
            if req not in cb_txt:
                errors.append(
                    f"src/gerbil/compiler/base.ss: [Rule 3cp] missing id-cache / pass-state construct `{req}`"
                )
    if cmp_comp_cp.is_file():
        cc_txt = strip_scheme_comments(cmp_comp_cp.read_text(encoding="utf-8", errors="replace"))
        if "(symbol-table-invalidate-id-cache! st)" not in cc_txt:
            errors.append(
                "src/gerbil/compiler/compile.ss: [Rule 3cp] missing `(symbol-table-invalidate-id-cache! st)` in `add-module-binding!`"
            )
    if cmp_meth_cp.is_file():
        cm_txt = strip_scheme_comments(cmp_meth_cp.read_text(encoding="utf-8", errors="replace"))
        for req in (
            "(def (xform-let-locals-push! node locals)",
            "(##vector-set! stk 4 #t)",
            "(##vector-set! stk 4 saved-act)",
        ):
            if req not in cm_txt:
                errors.append(
                    f"src/gerbil/compiler/method.ss: [Rule 3cp] missing pass-state / single-pass locals construct `{req}`"
                )
    if cmp_otop_cp.is_file():
        ot_txt = strip_scheme_comments(cmp_otop_cp.read_text(encoding="utf-8", errors="replace"))
        for req in (
            "(def (basic-expression-type-eval stx raw?)",
            "(def (apply-basic-expression-type stx)",
            "(def (apply-raw-expression-type stx)",
            "(def (apply-extract-lambda-signature stx)",
            "(identifier-symbol+local? id)",
        ):
            if req not in ot_txt:
                errors.append(
                    f"src/gerbil/compiler/optimize-top.ss: [Rule 3cp] missing direct expr-type / id-cache construct `{req}`"
                )
    if cmp_ocall_cp.is_file():
        oc_txt = strip_scheme_comments(cmp_ocall_cp.read_text(encoding="utf-8", errors="replace"))
        for req in (
            "(def (predicate-classify-expr object orig-expr klass)",
            "(def (incompatible-type-from-expr-type? expr-type type)",
        ):
            if req not in oc_txt:
                errors.append(
                    f"src/gerbil/compiler/optimize-call.ss: [Rule 3cp] missing fast predicate classification construct `{req}`"
                )
    if cmp_opt_cp.is_file():
        op_txt = strip_scheme_comments(cmp_opt_cp.read_text(encoding="utf-8", errors="replace"))
        for req in (
            "(when (fx> (hash-length (current-compile-mutators)) 0)",
            "(and (fx> (hash-length def-tbl) 0)",
        ):
            if req not in op_txt:
                errors.append(
                    f"src/gerbil/compiler/optimize.ss: [Rule 3cp] missing empty-mutator bypass / empty-deferred short-circuit `{req}`"
                )

    # Rule 3cq: enforce Extended Thread-Private Compiler Session Carrier (`stk[5..10]`),
    # `with-compile-expander-phi`, Thread-Private Direct GCHT `id-cache` with GC `need-rehash`,
    # 4-Vector Symbolic COW Snapshot & Split `class-names`, Direct `!class?`/`!procedure?`
    # Checks, and Linearizable Epoch-Validated Direct `!procedure` Dispatch (Model 59).
    cmp_obase_cq = src_root / "gerbil" / "compiler" / "optimize-base.ss"
    if cbase_cleaned_all is not None:
        cb_txt = cbase_cleaned_all
        for req in (
            "(def (compile-unwrap-symtab ht)",
            "(def (compile-symtab-get tab sym)",
            "(def (compile-symtab-put! tab sym val)",
            "(defrule (with-compile-expander-phi",
            "(make-gc-table ",
            "(def (id-cache-ref cache id)",
            "(def (id-cache-set! cache id val)",
            "(macro-gc-hash-table-flag-need-rehash)",
            "(def (generate-runtime-binding-id/stk id stk)",
            "(def (identifier-symbol+local?/stk id stk)",
        ):
            if req not in cb_txt:
                errors.append(
                    f"src/gerbil/compiler/base.ss: [Rule 3cq] missing session carrier / direct gcht id-cache construct `{req}`"
                )
    if cmp_meth_cp.is_file():
        cm_txt = strip_scheme_comments(cmp_meth_cp.read_text(encoding="utf-8", errors="replace"))
        for req in (
            "(def (compile-e-fast self stx frame)",
            "(has-session? (##fx>= (##vector-length stk) 11))",
            "(##vector-set! stk 10 ",
            "(##vector-set! stk 10 saved-phi)",
            "(with-compile-expander-phi",
        ):
            if req not in cm_txt:
                errors.append(
                    f"src/gerbil/compiler/method.ss: [Rule 3cq] missing session-carrier seed/restore or fast compile-e construct `{req}`"
                )
    if cmp_obase_cq.is_file():
        ob_txt = strip_scheme_comments(cmp_obase_cq.read_text(encoding="utf-8", errors="replace"))
        for req in (
            "(defstruct optimizer-overlay (snapshot type classes class-names methods",
            "(def (make-sharded-symbolic-table)",
            "(def (sharded-symbolic-get vec sym)",
            "(def (sharded-symbolic-copy-with-updates vec updates)",
            "(def (optimizer-lookup-type/stk sym stk)",
            "(def (optimizer-resolve-class/stk where sym stk)",
            "((!class? c) c)",
            "(if (!procedure? proc) proc (: proc !procedure))",
        ):
            if req not in ob_txt:
                errors.append(
                    f"src/gerbil/compiler/optimize-base.ss: [Rule 3cq] missing symbolic shard / direct type check construct `{req}`"
                )
    if cmp_opt_cp.is_file():
        op_txt = strip_scheme_comments(cmp_opt_cp.read_text(encoding="utf-8", errors="replace"))
        for req in (
            "(current-compile-context-stack #f)",
            "(make-sharded-symbolic-table)",
            "(sharded-symbolic-copy-with-updates",
            "(current-compile-mutators (make-hash-table-symbolic))",
            "(current-compile-local-type (make-hash-table-symbolic))",
            "(with-compile-expander-phi",
        ):
            if req not in op_txt:
                errors.append(
                    f"src/gerbil/compiler/optimize.ss: [Rule 3cq] missing 4-vector symbolic snapshot / demand-load stk isolation construct `{req}`"
                )
    if cmp_otop_cp.is_file():
        ot_txt = strip_scheme_comments(cmp_otop_cp.read_text(encoding="utf-8", errors="replace"))
        for req in (
            "(def +return-type-dispatch-cell+",
            "(def (verify-return-type-dispatch!)",
            "(def (procedure-return-type/direct rator-type ctx stx args)",
            "(def (procedure-apply-return-type/direct rator-type ctx stx args)",
            "(def (basic-expression-type-eval/stk stx raw? stk)",
            "(current-compile-context-stack #f)",
        ):
            if req not in ot_txt:
                errors.append(
                    f"src/gerbil/compiler/optimize-top.ss: [Rule 3cq] missing epoch-validated return-type dispatch / stk threading construct `{req}`"
                )
    if cmp_ocall_cp.is_file():
        oc_txt = strip_scheme_comments(cmp_ocall_cp.read_text(encoding="utf-8", errors="replace"))
        for req in (
            "(def +optimize-call-dispatch-cell+",
            "(def (verify-optimize-call-dispatch!)",
            "(def (procedure-optimize-call/direct rator-type ctx stx args)",
            "(def (procedure-check-arguments/direct self ctx stx args)",
        ):
            if req not in oc_txt:
                errors.append(
                    f"src/gerbil/compiler/optimize-call.ss: [Rule 3cq] missing epoch-validated optimize-call dispatch construct `{req}`"
                )

    # Rule 3cr: enforce Direct AST Dispatch (`tag-cache` + pure-leaf short-circuit +
    # `gx#syntax-quote::t`/`gerbil#AST::t` unwrap), Frame-Threaded Traversal & Structural
    # Sharing (`compile-e-each/frame`, `compile-e-map/share`, `xform-let-binds/share`),
    # Direct AST Destructuring in Optimizer Passes, and Thread-Private Overlay Primitive
    # Class Cache (`prim-classes`) (Model 60).
    if cbase_cleaned_all is not None:
        cb_txt = cbase_cleaned_all
        for req in (
            "(defrule (with-compile-local-env/stk",
            "(defrule (with-compile-path-type/stk",
            "'gx#syntax-quote::t",
            "(&symbol-table-id-cache st)",
        ):
            if req not in cb_txt:
                errors.append(
                    f"src/gerbil/compiler/base.ss: [Rule 3cr] missing stk-threaded env/path or fast id-cache construct `{req}`"
                )
    if cmp_meth_cp.is_file():
        cm_txt = strip_scheme_comments(cmp_meth_cp.read_text(encoding="utf-8", errors="replace"))
        for req in (
            "(def (compile-ast-e stx)",
            "(def (compile-ast-source stx)",
            "(def (make-compile-tag-cache dtab)",
            "(def (compile-e-invoke self stx e method frame)",
            "((##eq? method void-method) #!void)",
            "((##eq? method identity-method) stx)",
            "(def (compile-e-each/frame self tail frame)",
            "(def (compile-e-map/share self tail frame)",
            "(def (xform-let-binds/share self binds frame)",
            "(def (xform-let-locals-binds/stk binds locals stk)",
        ):
            if req not in cm_txt:
                errors.append(
                    f"src/gerbil/compiler/method.ss: [Rule 3cr] missing direct AST dispatch / structural sharing construct `{req}`"
                )
    if cmp_obase_cq.is_file():
        ob_txt = strip_scheme_comments(cmp_obase_cq.read_text(encoding="utf-8", errors="replace"))
        for req in (
            "(defstruct optimizer-overlay (snapshot type classes class-names methods prim-classes",
            "(def (make-optimizer-prim-class-cache)",
            "(def (optimizer-prim-class-index sym)",
            "(def (optimizer-overlay-clear-prim-classes! ov)",
            "(def (optimizer-overlay-set-snapshot! ov snap)",
            "(def (optimizer-declare-type!/stk sym type local? stk)",
        ):
            if req not in ob_txt:
                errors.append(
                    f"src/gerbil/compiler/optimize-base.ss: [Rule 3cr] missing primitive class cache / stk declare construct `{req}`"
                )
    if cmp_opt_cp.is_file():
        op_txt = strip_scheme_comments(cmp_opt_cp.read_text(encoding="utf-8", errors="replace"))
        for req in (
            "(make-optimizer-prim-class-cache)",
            "(optimizer-overlay-set-snapshot! cur-ov",
        ):
            if req not in op_txt:
                errors.append(
                    f"src/gerbil/compiler/optimize.ss: [Rule 3cr] missing overlay prim-classes init or coherent snapshot refresh `{req}`"
                )
    if cmp_otop_cp.is_file():
        ot_txt = strip_scheme_comments(cmp_otop_cp.read_text(encoding="utf-8", errors="replace"))
        for req in (
            "(def (compile-single-binding-id hd)",
            "(def (expression-path-types/stk test stk)",
            "(def (basic-expression-type-call/eval-parts stx tail raw? stk)",
            "(def (basic-expression-type-quote/datum stx obj stk)",
        ):
            if req not in ot_txt:
                errors.append(
                    f"src/gerbil/compiler/optimize-top.ss: [Rule 3cr] missing direct AST destructuring optimizer construct `{req}`"
                )
    if cmp_ocall_cp.is_file():
        oc_txt = strip_scheme_comments(cmp_ocall_cp.read_text(encoding="utf-8", errors="replace"))
        for req in (
            "(def (optimize-call-inline-lambda self stx rator rands)",
            "(xform-operands/frame self stx e frame)",
            "(expression-path-types/stk test stk)",
            "(if (and (##eq? test* test) (##eq? K* K) (##eq? E* E))",
        ):
            if req not in oc_txt:
                errors.append(
                    f"src/gerbil/compiler/optimize-call.ss: [Rule 3cr] missing direct AST call/if optimization construct `{req}`"
                )

    # Rule 3cs: enforce Pre-Resolved 17-Slot Tag-Cache Mode Dispatch & Lock-Free CAS
    # Frame-Handler Registry, Inline `compile-ast-e*`/`compile-ast-head-e` Macros,
    # Thread-Private RCU-Guarded Negative Demand-Load Cache, `eq?` Fixpoint Write
    # Elision in `optimizer-declare-type!/stk`, Pigeonhole-Proven Special-Table Direct
    # Lookups, and Pass 4 `lift-top-lambdas` Direct RHS Tag Guard (Model 61).
    if cbase_cleaned_all is not None:
        cb_txt = cbase_cleaned_all
        for req in (
            "(def (compile-symtab-find-slot tab key)",
            "(def (symbol-in-local-scope?/stk sym stk)",
            "(def (runtime-identifier=?/stk id1 id2 stk)",
        ):
            if req not in cb_txt:
                errors.append(
                    f"src/gerbil/compiler/base.ss: [Rule 3cs] missing M14 fast helper `{req}`"
                )
    if cmp_meth_cp.is_file():
        cm_txt = strip_scheme_comments(cmp_meth_cp.read_text(encoding="utf-8", errors="replace"))
        for req in (
            "(defrule (compile-ast-e* stx)",
            "(defrule (compile-ast-head-e hd)",
            "(def +compile-frame-handlers-box+",
            "(def (register-compile-frame-handler! fn handler)",
            "(def (compile-tag-cache-resolve-mode method)",
            "(##vector-set! frame 6 saved-cid)",
        ):
            if req not in cm_txt:
                errors.append(
                    f"src/gerbil/compiler/method.ss: [Rule 3cs] missing pre-resolved frame dispatch / ctx-id restore construct `{req}`"
                )
    if cmp_obase_cq.is_file():
        ob_txt = strip_scheme_comments(cmp_obase_cq.read_text(encoding="utf-8", errors="replace"))
        for req in (
            "(defstruct optimizer-overlay (snapshot type classes class-names methods prim-classes demand-cache)",
            "(def (make-optimizer-demand-cache)",
            "(def (optimizer-overlay-demand-load-sym! ov sym)",
            "(if (##eq? ov-prev type)",
            "(if (and local? (##eq? prev type))",
        ):
            if req not in ob_txt:
                errors.append(
                    f"src/gerbil/compiler/optimize-base.ss: [Rule 3cs] missing RCU negative demand cache or eq? fixpoint construct `{req}`"
                )
    if cmp_opt_cp.is_file():
        op_txt = strip_scheme_comments(cmp_opt_cp.read_text(encoding="utf-8", errors="replace"))
        for req in (
            "(make-optimizer-demand-cache)",
            "(__set-optimizer-deferred-table-ref!",
        ):
            if req not in op_txt:
                errors.append(
                    f"src/gerbil/compiler/optimize.ss: [Rule 3cs] missing demand-cache init or deferred-table hook `{req}`"
                )
    if cmp_otop_cp.is_file():
        ot_txt = strip_scheme_comments(cmp_otop_cp.read_text(encoding="utf-8", errors="replace"))
        for req in (
            "(def (basic-expression-type-special-lookup sym)",
            "(def (lift-top-lambda-rhs-candidate? expr)",
            "(def (lift-top-lambda-let-values/frame self stx e frame)",
            "(register-compile-frame-handler! refine-type-let-values% refine-type-let-values/frame)",
        ):
            if req not in ot_txt:
                errors.append(
                    f"src/gerbil/compiler/optimize-top.ss: [Rule 3cs] missing Pigeonhole lookup, lift tag guard, or frame handler registration `{req}`"
                )
    if cmp_ocall_cp.is_file():
        oc_txt = strip_scheme_comments(cmp_ocall_cp.read_text(encoding="utf-8", errors="replace"))
        for req in (
            "(def (special-procedure-optimizer-lookup sym)",
            "(def (optimize-call/frame self stx e frame)",
            "(def (optimize-if/frame self stx e frame)",
            "(register-compile-frame-handler! optimize-call% optimize-call/frame)",
        ):
            if req not in oc_txt:
                errors.append(
                    f"src/gerbil/compiler/optimize-call.ss: [Rule 3cs] missing Pigeonhole lookup or frame handler registration `{req}`"
                )
    cmp_oann_cs = src_root / "gerbil" / "compiler" / "optimize-ann.ss"
    if cmp_oann_cs.is_file():
        oa_txt = strip_scheme_comments(cmp_oann_cs.read_text(encoding="utf-8", errors="replace"))
        for req in (
            "(def (optimize-annotation/frame self stx e frame)",
            "(register-compile-frame-handler! optimize-annotation% optimize-annotation/frame)",
        ):
            if req not in oa_txt:
                errors.append(
                    f"src/gerbil/compiler/optimize-ann.ss: [Rule 3cs] missing frame-threaded annotation dispatch `{req}`"
                )

    # Rule 3ct: enforce Sealed Leaf-Bypass Child Traversal & Pre-Unwrapped Dispatch,
    # 12-Slot `stk[11]` Cached `phi=0` `id-cache` with Atomic `with-compile-expander-phi`
    # Unwind, Split-Leaf `id-cache-ref`, Inline `compile-symtab-get*`, Direct-AST Lambda
    # Dispatch/Signature Guard + `/stk` Return-Type/GCT Threading, and Frame-Threaded
    # Direct-AST Runtime Code Generation in `compile.ss` (Model 62).
    if cbase_cleaned_all is not None:
        cb_txt = cbase_cleaned_all
        for req in (
            "(defrule (compile-symtab-get* tab-expr sym-expr)",
            "(def (compile-active-id-cache st phi)",
            "(def (id-cache-ref-slow cache id)",
            "(def (id-cache-set!-slow cache id val)",
            "(def (generate-runtime-binding-id*/stk id stk)",
            "(##vector-set! stk 11 saved-idc)",
        ):
            if req not in cb_txt:
                errors.append(
                    f"src/gerbil/compiler/base.ss: [Rule 3ct] missing 12-slot stk id-cache / symtab-get* construct `{req}`"
                )
    if cmp_meth_cp.is_file():
        cm_txt = strip_scheme_comments(cmp_meth_cp.read_text(encoding="utf-8", errors="replace"))
        for req in (
            "(def (compile-e-fast/pre self stx e tag fast-ast? frame tc)",
            "(##vector-set! stk 11 (compile-active-id-cache st phi))",
            "(##vector-set! stk 11 saved-idc)",
            "(ref-void? (##fx= (##vector-ref tc 2) 0))",
            "(ref-id? (##fx= (##vector-ref tc 2) 1))",
        ):
            if req not in cm_txt:
                errors.append(
                    f"src/gerbil/compiler/method.ss: [Rule 3ct] missing sealed leaf-bypass or stk[11] restore construct `{req}`"
                )
    if cmp_obase_cq.is_file():
        ob_txt = strip_scheme_comments(cmp_obase_cq.read_text(encoding="utf-8", errors="replace"))
        for req in (
            "(def (optimizer-lookup-class-name/stk klass stk)",
            "(def (optimizer-resolve-type-expression/stk where expr stk)",
            "(def (optimizer-type-expression/stk type stk)",
        ):
            if req not in ob_txt:
                errors.append(
                    f"src/gerbil/compiler/optimize-base.ss: [Rule 3ct] missing stk-threaded type-expression helper `{req}`"
                )
    if cmp_otop_cp.is_file():
        ot_txt = strip_scheme_comments(cmp_otop_cp.read_text(encoding="utf-8", errors="replace"))
        for req in (
            "(def (extract-lambda-signature/stk stx stk)",
            "(def (lambda-body-call-ref-head body)",
            "(def (lambda-form-arity-hd hd)",
            "(def (basic-expression-type-lambda/stk stx tail stk)",
            "(def (procedure-return-type/direct/stk rator-type ctx stx args stk)",
            "(def (greatest-common-type/stk stx type-a type-b stk)",
            "(compile-symtab-get* muts",
        ):
            if req not in ot_txt:
                errors.append(
                    f"src/gerbil/compiler/optimize-top.ss: [Rule 3ct] missing direct-AST lambda/return-type/GCT/symtab-get* construct `{req}`"
                )
    cmp_comp_ct = src_root / "gerbil" / "compiler" / "compile.ss"
    if cmp_comp_ct.is_file():
        cc_txt = strip_scheme_comments(cmp_comp_ct.read_text(encoding="utf-8", errors="replace"))
        for req in (
            "(def (double-hash-symbol? sym)",
            "(defrules with-primitive-bind+args/frame ()",
            "(def (generate-runtime-call/frame self stx e frame)",
            "(def (generate-runtime-ref/frame _self _stx e frame)",
            "(def (generate-runtime-quote/frame self stx e _frame)",
            "(def (generate-runtime-if/frame self _stx e frame)",
            "(register-compile-frame-handler! generate-runtime-call% generate-runtime-call/frame)",
            "(register-compile-frame-handler! generate-runtime-ref% generate-runtime-ref/frame)",
        ):
            if req not in cc_txt:
                errors.append(
                    f"src/gerbil/compiler/compile.ss: [Rule 3ct] missing frame-threaded direct-AST runtime codegen construct `{req}`"
                )

    # Rule 3cu: enforce Fast Buffered Non-Debug .scm S-Expression Emitter & 64KB
    # Chunked Byte Comparison (`driver.ss`), Direct-Slot `gc-table` Probe (`base.ss`),
    # Non-Leaf Tag Ordering in `compile-e-fast/pre` (`method.ss`), and 14-Slot `stk`
    # Codegen State (`boolean-context?` / `decls-unsafe?` across `base.ss`, `method.ss`,
    # `compile.ss`, and `optimize-ann.ss`) (Model 63).
    if cbase_cleaned_all is not None:
        cb_txt = cbase_cleaned_all
        for req in (
            "(defrule (id-cache-gcht cache)",
            "(##unchecked-structure-ref cache 1 #f #f)",
            "'gerbil#__gc-table::t",
            "(def (compile-decls-unsafe-list? decls)",
            "(def (compile-boolean-context/stk stk)",
            "(def (compile-decls-unsafe?/stk stk)",
            "(def (set-compile-decls!/stk decls stk)",
            "(defrule (with-compile-boolean-context/stk stk-expr new-val body ...)",
            "(defrule (with-compile-decls/stk stk-expr new-decls body ...)",
        ):
            if req not in cb_txt:
                errors.append(
                    f"src/gerbil/compiler/base.ss: [Rule 3cu] missing direct-slot id-cache / 14-slot stk codegen state construct `{req}`"
                )
    if cmp_meth_cp.is_file():
        cm_txt = strip_scheme_comments(cmp_meth_cp.read_text(encoding="utf-8", errors="replace"))
        for req in (
            "(has-cg? (##fx>= (##vector-length stk) 14))",
            "(##vector-set! stk 12 saved-bc)",
            "(##vector-set! stk 13 saved-du)",
            "((##eq? tag '%#call) 3)\n                ((##eq? tag '%#ref) 1)",
        ):
            if req not in cm_txt:
                errors.append(
                    f"src/gerbil/compiler/method.ss: [Rule 3cu] missing 14-slot stk[12..13] restore or non-leaf tag ordering `{req}`"
                )
    if cmp_comp_ct.is_file():
        cc_txt = strip_scheme_comments(cmp_comp_ct.read_text(encoding="utf-8", errors="replace"))
        for req in (
            "(compile-decls-unsafe?/stk (current-compile-context-stack))",
            "(with-compile-decls/stk ",
            "(set-compile-decls!/stk ",
            "(compile-boolean-context/stk ",
            "(with-compile-boolean-context/stk ",
        ):
            if req not in cc_txt:
                errors.append(
                    f"src/gerbil/compiler/compile.ss: [Rule 3cu] missing 14-slot stk codegen state wiring `{req}`"
                )
    cmp_oann_cu = src_root / "gerbil" / "compiler" / "optimize-ann.ss"
    if cmp_oann_cu.is_file():
        oa_txt = strip_scheme_comments(cmp_oann_cu.read_text(encoding="utf-8", errors="replace"))
        if "(with-compile-boolean-context/stk " not in oa_txt:
            errors.append(
                "src/gerbil/compiler/optimize-ann.ss: [Rule 3cu] missing with-compile-boolean-context/stk wiring"
            )
    cmp_drv_cu = src_root / "gerbil" / "compiler" / "driver.ss"
    if cmp_drv_cu.is_file():
        dr_txt = strip_scheme_comments(cmp_drv_cu.read_text(encoding="utf-8", errors="replace"))
        for req in (
            "(def +scm-sym-safe-ascii+",
            "(def (scm-plain-symbol-string? str)",
            "(def (scm-plain-keyword-string? str)",
            "(def (scm-plain-string? str)",
            "(def (emit-scm-code/fast code port)",
            "(emit-scm-code/fast code (current-output-port))",
            "(##equal? buf-a buf-b)",
            "(##equal? a b)",
        ):
            if req not in dr_txt:
                errors.append(
                    f"src/gerbil/compiler/driver.ss: [Rule 3cu] missing fast .scm emitter or chunked byte-eq construct `{req}`"
                )

    # Rule 3cv: enforce Pair-First Single-Hop AST Dispatch & Hoisted `compile-e-map/frame`
    # (`method.ss`), Right-Sized `512`-Slot `id-cache` + Inlined `id-cache-ref/inline` +
    # Single-Miss `generate-runtime-binding-id-miss/stk` (`base.ss`), Zero-Flush Atomic/Escaped
    # `.scm` Emission & Streaming 64KB Two-Cursor `files-byte-equal-ignoring-timestamp?`
    # (`driver.ss`) (Model 64).
    if cmp_meth_cp.is_file():
        cm_txt = strip_scheme_comments(cmp_meth_cp.read_text(encoding="utf-8", errors="replace"))
        for req in (
            "(defrules compile-e-dispatch-tc! ()",
            "(compile-e-dispatch-tc! self stx e tag fast-ast? frame (##vector-ref frame 5))",
            "(compile-e-dispatch-tc! self el e tag fast-ast? frame tc)",
            "(pair? (##pair? stx))",
            "(el-pair? (##pair? el))",
        ):
            if req not in cm_txt:
                errors.append(
                    f"src/gerbil/compiler/method.ss: [Rule 3cv] missing pair-first single-hop dispatch or hoisted compile-e-map/frame construct `{req}`"
                )
    if cbase_cleaned_all is not None:
        cb_txt = cbase_cleaned_all
        for req in (
            "(make-gc-table 512)",
            "(defrule (id-cache-ref/inline cache-expr id-expr)",
            "(id-cache-ref/inline cache id)",
            "(def (generate-runtime-binding-id-miss/stk id stk stk-len cache)",
        ):
            if req not in cb_txt:
                errors.append(
                    f"src/gerbil/compiler/base.ss: [Rule 3cv] missing right-sized id-cache, inline probe, or single-miss helper `{req}`"
                )
    if cmp_drv_cu.is_file():
        dr_txt = strip_scheme_comments(cmp_drv_cu.read_text(encoding="utf-8", errors="replace"))
        for req in (
            "(def (scm-string-emit-kind str)",
            "(def (put-escaped-ascii-string! s)",
            "((##eq? x #!void)",
            "((##char? x)",
            "(def (u8vector-find-bytes/len hay hlen needle)",
            "(def (u8vector-scan-ws-digits-to-rparen/len v start len)",
            "(def (files-byte-equal-ignoring-timestamp/full? path-a path-b ts-sym)",
        ):
            if req not in dr_txt:
                errors.append(
                    f"src/gerbil/compiler/driver.ss: [Rule 3cv] missing zero-flush atomic/escaped emitter or streaming timestamp cutoff construct `{req}`"
                )

    # Rule 3cw: enforce Fast Meta/SSXI Emission + Hoisted ASCII Symbol Classifier +
    # Stat-First Runtime Freshness Guard (`driver.ss`), Pair-Specialized & Inlined
    # AST Traversal Dispatch (`method.ss`), and Load-Time-Verified Direct-Slot
    # Inline Symbolic Table Probing (`base.ss` + `optimize-base.ss`) (Model 65).
    if cmp_drv_cu.is_file():
        dr_txt = strip_scheme_comments(cmp_drv_cu.read_text(encoding="utf-8", errors="replace"))
        for req in (
            "(def (scm-plain-symbol-string?/tbl str safe)",
            "(def (scm-plain-keyword-string?/tbl str safe)",
            "(safe +scm-sym-safe-ascii+)",
            "(runtime-native-output-fresh? path static-path)\n                               (files-byte-equal-ignoring-timestamp? tmp path ts-sym))",
            "(or (not static-path)\n           (files-byte-equal? path static-path))))",
        ):
            if req not in dr_txt:
                errors.append(
                    f"src/gerbil/compiler/driver.ss: [Rule 3cw] missing fast meta/ssxi emitter, hoisted table, or stat-first freshness guard construct `{req}`"
                )
    if cmp_meth_cp.is_file():
        cm_txt = strip_scheme_comments(cmp_meth_cp.read_text(encoding="utf-8", errors="replace"))
        for req in (
            "(defrules compile-e-dispatch-tc-pair! ()",
            "(compile-e-dispatch-tc-pair! self stx (compile-ast-head-e (##car stx)) frame (##vector-ref frame 5))",
            "(compile-e-dispatch-tc-pair! self el tag frame tc)",
            "(compile-e-dispatch-tc-pair! self rel rtag frame tc)",
            "(compile-e-dispatch-tc-pair! self el (compile-ast-head-e (##car el)) frame tc)",
        ):
            if req not in cm_txt:
                errors.append(
                    f"src/gerbil/compiler/method.ss: [Rule 3cw] missing pair-specialized or inlined traversal dispatch construct `{req}`"
                )
    if cbase_cleaned_all is not None:
        cb_txt = cbase_cleaned_all
        for req in (
            "(error \"raw-table slot offset mismatch\" fields)",
            "(defrules symbolic-table-ref/inline-hash ()",
            "(defrules symbolic-table-ref/inline ()",
            "(not (or (##symbol? __k) (##keyword? __k)))",
            "(symbolic-table-ref/inline tab sym #f)",
        ):
            if req not in cb_txt:
                errors.append(
                    f"src/gerbil/compiler/base.ss: [Rule 3cw] missing load-time raw-table verification or inline symtab probe construct `{req}`"
                )
    cmp_optb_cw = src_root / "gerbil" / "compiler" / "optimize-base.ss"
    if cmp_optb_cw.is_file():
        ob_txt = strip_scheme_comments(cmp_optb_cw.read_text(encoding="utf-8", errors="replace"))
        for req in (
            "(and (##symbol? sym)",
            "(symbolic-table-ref/inline-hash shard sym h #f)",
            "(symbolic-table-ref/inline-hash ov-type sym h #!void)",
            "(symbolic-table-ref/inline-hash ov-cls sym h #f)",
            "(symbolic-table-ref/inline ht sym #f)",
        ):
            if req not in ob_txt:
                errors.append(
                    f"src/gerbil/compiler/optimize-base.ss: [Rule 3cw] missing inline sharded/overlay/local symtab probe construct `{req}`"
                )

    # Rule 3cx: enforce CAS High-Numbered `.oN` Shadow Elimination, Canonical `.o1`
    # Emission, Per-Module `flock(2)` Commit Locking, and L1/L2/L3 Incremental
    # Reconciliation (`cas_object_shadow_and_reconciliation.qnt`).
    cbase_art_cx = src_root / "gerbil" / "compiler" / "base" / "artifacts.ss"
    if cbase_art_cx.is_file():
        art_txt = strip_scheme_comments(cbase_art_cx.read_text(encoding="utf-8", errors="replace"))
        for req in (
            "(def (parse-any-compiled-object-filename",
            "(def (list-compiled-object-files",
            "(def (has-higher-compiled-object?",
            "(def (delete-all-compiled-objects!",
            "(def (module-commit-lock-path",
            "(def (with-module-commit-lock!",
            "(def (register-module-commit-lock-hook!",
        ):
            if req not in art_txt:
                errors.append(
                    f"src/gerbil/compiler/base/artifacts.ss: [Rule 3cx] missing `.oN` hygiene / flock construct `{req}`"
                )
    if cmp_drv_cu.is_file():
        dr_txt = strip_scheme_comments(cmp_drv_cu.read_text(encoding="utf-8", errors="replace"))
        for req in (
            "(delete-all-compiled-objects!",
            "(has-higher-compiled-object?",
            "(current-rt-cutoff-provenance-hook)",
            "(current-compile-canonical-object?)",
            "(with-module-commit-lock!",
            '"-linker-name"',
        ):
            if req not in dr_txt:
                errors.append(
                    f"src/gerbil/compiler/driver.ss: [Rule 3cx] missing canonical `.o1` / provenance / flock construct `{req}`"
                )
    cas_store_cx = src_root / "std" / "make" / "cas" / "store.ss"
    if cas_store_cx.is_file():
        cs_txt = strip_scheme_comments(cas_store_cx.read_text(encoding="utf-8", errors="replace"))
        for req in (
            "ffi_cas_flock_try_open",
            "(def (cas-with-module-commit-lock!",
            "(def (cas-validate-manifest-outputs!",
            "(delete-all-compiled-objects!",
            "(register-module-commit-lock-hook! cas-with-module-commit-lock!)",
        ):
            if req not in cs_txt:
                errors.append(
                    f"src/std/make/cas/store.ss: [Rule 3cx] missing CAS flock / publish gate / L2 purge construct `{req}`"
                )
    cas_si_cx = src_root / "std" / "make" / "cas" / "stat-index.ss"
    if cas_si_cx.is_file():
        si_txt = strip_scheme_comments(cas_si_cx.read_text(encoding="utf-8", errors="replace"))
        for req in (
            "(def (cas-l1-file-digest-matches?",
            "(def (cas-l1-record-file-digest!",
            "(def (cas-record-o1-provenance!",
            "(def (cas-verify-o1-provenance?",
        ):
            if req not in si_txt:
                errors.append(
                    f"src/std/make/cas/stat-index.ss: [Rule 3cx] missing L1 digest / o1 provenance construct `{req}`"
                )
    cas_snap_cx = src_root / "std" / "make" / "cas" / "snapshot.ss"
    if cas_snap_cx.is_file():
        sn_txt = strip_scheme_comments(cas_snap_cx.read_text(encoding="utf-8", errors="replace"))
        for req in ("(parse-any-compiled-object-filename", "(delete-all-compiled-objects!"):
            if req not in sn_txt:
                errors.append(
                    f"src/std/make/cas/snapshot.ss: [Rule 3cx] missing snapshot `.oN` reconciliation construct `{req}`"
                )
    if cg_ss_ce.is_file():
        cg_txt = strip_scheme_comments(cg_ss_ce.read_text(encoding="utf-8", errors="replace"))
        for req in (
            "(def (cg-reconcile-module-dir!",
            "(def (cg-pre-compile-calibrate!",
            "(def (cg-prune-obsolete-phases!",
            "(def (cg-record-outputs-o1-provenance!",
            "(current-compile-canonical-object? #t)",
            "(current-rt-cutoff-provenance-hook",
        ):
            if req not in cg_txt:
                errors.append(
                    f"src/std/make/compiler-graph.ss: [Rule 3cx] missing compiler-graph L2 reconciliation construct `{req}`"
                )
    if set_ss_ce.is_file():
        st_txt = strip_scheme_comments(set_ss_ce.read_text(encoding="utf-8", errors="replace"))
        if "(def (clean-module-libdir-outputs!" not in st_txt:
            errors.append(
                "src/std/make/build/settings.ss: [Rule 3cx] missing single-source `clean-module-libdir-outputs!`"
            )
    if fp_ss_ce.is_file():
        fp_txt = strip_scheme_comments(fp_ss_ce.read_text(encoding="utf-8", errors="replace"))
        for req in ("(has-higher-compiled-object?", "(delete-all-compiled-objects!"):
            if req not in fp_txt:
                errors.append(
                    f"src/std/make/build/fastpath.ss: [Rule 3cx] missing L3 fastpath calibration construct `{req}`"
                )

    # Rule 4b: forbid shell-level SMP runtime wrappers and non-native GERBIL_BUILD_* toggles in src/build.sh.
    build_sh = src_root / "build.sh"
    if build_sh.is_file():
        sh_text = build_sh.read_text(encoding="utf-8", errors="replace")
        if "gxi_smp_opts" in sh_text:
            errors.append(
                "src/build.sh: [Rule 4b] forbidden shell SMP wrapper `gxi_smp_opts` "
                "(configure SMP runtime natively in Scheme via `##cvmr` / `##set-min-heap!`)"
            )
        for m in GERBIL_BUILD_ENV_RE.finditer(sh_text):
            env_name = m.group(0)
            if env_name not in ALLOWED_GERBIL_BUILD_ENVS:
                ln = sh_text.count("\n", 0, m.start()) + 1
                errors.append(
                    f"src/build.sh:L{ln}: [Rule 4b] non-native env var `{env_name}` "
                    f"(use native semantics; do not invent extra GERBIL_BUILD_* toggles)"
                )
        # Rule 3al (Model 51) checks for src/build.sh + src/build/{build-bundle,build-libgerbil}.ss
        for req in ("--after-plan", "libgerbil.order", "tools.stamp"):
            if req not in sh_text:
                errors.append(
                    f"src/build.sh: [Rule 3al] missing required Model-51 single-VM bundle / stage fast-path construct `{req}`"
                )
        # Rule 3am/3ao (Model 52/54) checks for src/build.sh stdlib/lang fast-paths, polydactyl exclusion & split std0 bundle
        for req in ("stdlib.stamp", "lang.stamp", "! -path '*/gerbil/polydactyl*'", "libgerbil-std0.o1"):
            if req not in sh_text:
                errors.append(
                    f"src/build.sh: [Rule 3am/3ao] missing required Model-52/54 construct `{req}`"
                )
    bb_ss = src_root / "build" / "build-bundle.ss"
    if bb_ss.is_file():
        bb_text = bb_ss.read_text(encoding="utf-8", errors="replace")
        for req in ("write-bundle-link-sig!", "--after-plan", "execute-compilation-output",
                    "libgerbil-std0.o1", "__ensure-companion-bundle!"):
            if req not in bb_text:
                errors.append(
                    f"src/build/build-bundle.ss: [Rule 3al/3ao] missing required Model-50/51/54 construct `{req}`"
                )
    bl_ss = src_root / "build" / "build-libgerbil.ss"
    if bl_ss.is_file():
        bl_text = bl_ss.read_text(encoding="utf-8", errors="replace")
        if "+build-libgerbil-dir+" not in bl_text:
            errors.append(
                "src/build/build-libgerbil.ss: [Rule 3al] missing required Model-51 `+build-libgerbil-dir+` source-relative stamp resolution"
            )
        if "hw.perflevel0.physicalcpu" in bl_text:
            errors.append(
                "src/build/build-libgerbil.ss: [Rule 3ap] duplicated `hw.perflevel0.physicalcpu` sysctl probe (delegate to canonical `available-perf-cores`)"
            )

    # Rule 4e (Checklist #11): Forbid internal milestone/model/blueprint progress namespaces
    # (`Model <N>`, `P<N>-<X>`, `M<N>`, `m<N>-*`, `m<N>pkg`, `B1`..`B9`) across ALL
    # production code, comments, docs, and build/core test suites with ZERO exemptions.
    milestone_ns_re = re.compile(
        r"\b(?:Model\s*[0-9]+|P[0-9]+-[A-Z]|M[0-9]{1,2}|B[1-9])\b|\bm[0-9]{1,2}(?:[-_][a-zA-Z]|pkg|herm|nh|tiny|ext|app|exe|ws|test)"
    )
    rule4e_prod_paths: list[Path] = []
    for sub in ("gerbil/runtime", "gerbil/expander", "gerbil/compiler", "std/make", "std/hash", "std/algorithm", "tools"):
        d = src_root / sub
        if d.is_dir():
            rule4e_prod_paths.extend(sorted(d.rglob("*.ss")))
    for single in (
        "std/make.ss",
        "std/make-test.ss",
        "std/build.ss",
        "std/build-script.ss",
        "std/sync/atomic-test.ss",
        "build/build-libgerbil.ss",
        "build/build-bundle.ss",
        "build.sh",
    ):
        p = src_root / single
        if p.is_file():
            rule4e_prod_paths.append(p)
    build_doc = src_root.parent / "doc" / "reference" / "dev" / "build.md"
    if build_doc.is_file():
        rule4e_prod_paths.append(build_doc)
    for fpath in rule4e_prod_paths:
        txt = fpath.read_text(encoding="utf-8", errors="replace")
        m = milestone_ns_re.search(txt)
        if m:
            ln = txt.count("\n", 0, m.start()) + 1
            rel_disp = fpath.relative_to(src_root.parent).as_posix()
            errors.append(
                f"{rel_disp}:L{ln}: [Rule 4e] forbidden milestone/blueprint namespace `{m.group(0)}` "
                f"(use domain-semantic names only)"
            )
    build_tests_dir = src_root / "gerbil" / "test" / "build"
    if build_tests_dir.is_dir():
        for tpath in sorted(build_tests_dir.glob("*-test.ss")):
            if re.match(r"^m[0-9]+-test\.ss$", tpath.name):
                errors.append(
                    f"src/gerbil/test/build/{tpath.name}: [Rule 4e] forbidden milestone-numbered test file "
                    f"(use domain-semantic filename; zero exemptions)"
                )
            txt = tpath.read_text(encoding="utf-8", errors="replace")
            m = milestone_ns_re.search(txt)
            if m:
                ln = txt.count("\n", 0, m.start()) + 1
                errors.append(
                    f"src/gerbil/test/build/{tpath.name}:L{ln}: [Rule 4e] forbidden milestone/blueprint namespace "
                    f"`{m.group(0)}` in build test suite (use domain-semantic names only; zero exemptions)"
                )

    # Rule 4f (Modularity ceiling): Keep top-level facades (`gerbil/compiler/base.ss`,
    # `std/make.ss`, `std/make/cas.ss`) and the build engine orchestrator
    # (`std/make/build/engine.ss`) thin and acyclic.
    for rel_mod, max_lines in (
        ("gerbil/compiler/base.ss", 50),
        ("std/make.ss", 100),
        ("std/make/cas.ss", 100),
        ("std/make/build/engine.ss", 150),
    ):
        mp = src_root / rel_mod
        if mp.is_file():
            n_lines = len(mp.read_text(encoding="utf-8", errors="replace").splitlines())
            if n_lines > max_lines:
                errors.append(
                    f"src/{rel_mod}: [Rule 4f] modularity ceiling exceeded ({n_lines} > {max_lines} lines)"
                )

    return scanned, errors


def build_poll_map(c_files: list[Path]) -> dict[str, bool]:
    """Pass 1: map every Gambit procedure label & global symbol to whether it has ___POLL(."""
    poll_map: dict[str, bool] = {}
    for path in c_files:
        text = path.read_text(encoding="utf-8", errors="replace")
        matches = list(PROC_SPLIT_RE.finditer(text))
        for idx, m in enumerate(matches):
            start = m.start()
            end = matches[idx + 1].start() if idx + 1 < len(matches) else len(text)
            body = text[start:end]
            has_poll = POLL_RE.search(body) is not None
            for gm in GLBL_RE.finditer(body):
                lbl = gm.group(1)
                poll_map[lbl] = has_poll
                if lbl.startswith("___L_"):
                    poll_map["___G_" + lbl[5:]] = has_poll
    return poll_map


def check_anon_mutex_cfg(
    file_name: str,
    proc_name: str,
    body: str,
    poll_map: dict[str, bool],
) -> list[str]:
    """Rule 3: basic-block CFG check that no ___POLL or interruptible callee runs under internal mutex."""
    is_enforced_owned = any(file_name.startswith(p) for p in OWNED_MUTEX_ENFORCED_PREFIXES)
    has_anon = (
        ANON_LOCK_SET_RE.search(body) is not None
        or ANON_MUTEX_OOL in body
    )
    if is_enforced_owned and has_anon:
        return [
            f"{file_name}:{proc_name}: forbidden anonymous mutex (`macro-mutex-lock-anonymously!`) "
            f"in SMP sync primitive (use `:std/sync/mutex-guard` owned mutex guard)"
        ]
    # Note: for owned mutexes acquired via `%mx-trylock-owned!`, the return value is
    # boolean (#t on acquired, #f on contended); only direct anonymous locks or
    # unconditional `macro-mutex-lock!` hold unconditionally after acquisition.
    has_uncond_lock = (
        ANON_LOCK_SET_RE.search(body) is not None
        or "___G__23__23_mutex_2d_lock_2d_unlocked_2d_owner_2d_out_2d_of_2d_line_21_" in body
    )
    if not has_uncond_lock:
        return []

    lines = body.splitlines()
    blocks: list[tuple[str, list[tuple[int, str]]]] = []
    lbl_to_idx: dict[str, int] = {}
    slbl_num_to_lbl: dict[str, str] = {}

    cur_lbl = "__entry__"
    cur_lines: list[tuple[int, str]] = []
    for rel_ln, line in enumerate(lines, start=1):
        sm = SLBL_RE.search(line)
        gm = GLBL_RE.search(line)
        new_lbl = None
        if sm:
            slbl_num_to_lbl[sm.group(1)] = sm.group(2)
            new_lbl = sm.group(2)
        elif gm:
            new_lbl = gm.group(1)
        if new_lbl is not None:
            blocks.append((cur_lbl, cur_lines))
            cur_lbl = new_lbl
            cur_lines = []
        else:
            cur_lines.append((rel_ln, line))
    blocks.append((cur_lbl, cur_lines))

    for i, (lbl, _) in enumerate(blocks):
        lbl_to_idx[lbl] = i

    # Forward worklist over (block_idx, lock_held_on_entry).
    visited: set[tuple[int, bool]] = set()
    work: deque[tuple[int, bool]] = deque([(0, False)])
    errors: list[str] = []
    seen_errors: set[str] = set()

    def record(msg: str) -> None:
        if msg not in seen_errors:
            seen_errors.add(msg)
            errors.append(msg)

    def enqueue(lbl: str | None, held_val: bool) -> None:
        if lbl is not None and lbl in lbl_to_idx:
            st = (lbl_to_idx[lbl], held_val)
            if st not in visited:
                work.append(st)

    while work:
        bidx, held = work.popleft()
        if (bidx, held) in visited:
            continue
        visited.add((bidx, held))
        _, blines = blocks[bidx]

        cur_held = held
        pending_ret: str | None = None
        prev_was_if = False
        terminated = False

        for rel_ln, line in blines:
            stripped = line.strip()
            if ANON_LOCK_SET_RE.search(line):
                cur_held = True
            elif ANON_UNLOCK_SET_RE.search(line):
                cur_held = False

            if cur_held and POLL_RE.search(line):
                record(
                    f"{file_name}:{proc_name}+L{rel_ln}: direct ___POLL inside anonymous mutex"
                )

            rm = SET_R0_LBL_RE.search(line)
            if rm:
                pending_ret = slbl_num_to_lbl.get(rm.group(1))

            gm = GOTO_RE.search(line)
            if gm:
                enqueue(gm.group(1), cur_held)
                if not prev_was_if:
                    terminated = True
                    break
                prev_was_if = False
                continue

            ji = JUMP_INT_RE.search(line)
            jg = JUMP_GLO_RE.search(line)
            target = ji.group(1) if ji else (jg.group(1) if jg else None)
            if target is not None:
                if target in MUTEX_LOCK_OOL_SET and target not in (
                    "___G_std_2f_sync_2f_mutex_2d_guard_23__25_mx_2d_trylock_2d_owned_21_",
                    "___G_____runtime_2d_mx_2d_trylock_2d_into_21_",
                ):
                    enqueue(pending_ret, True)
                elif target in (MUTEX_UNLOCK_OOL, MUTEX_CONDVAR_WAIT):
                    enqueue(pending_ret, False)
                else:
                    if cur_held:
                        if target in FORBIDDEN_IN_ANON_LOCK or poll_map.get(target) is True:
                            record(
                                f"{file_name}:{proc_name}+L{rel_ln}: interruptible/yielding call "
                                f"`{target}` inside anonymous mutex"
                            )
                    enqueue(pending_ret, cur_held)
                terminated = True
                break

            if "___JUMPRET(" in line or "___END_P_COD" in line:
                terminated = True
                break

            prev_was_if = stripped.startswith("___IF(")

        if not terminated and bidx + 1 < len(blocks):
            st = (bidx + 1, cur_held)
            if st not in visited:
                work.append(st)

    return errors


def check_c_file(
    path: Path,
    check_locks: bool,
    poll_map: dict[str, bool],
) -> list[str]:
    errors: list[str] = []
    text = path.read_text(encoding="utf-8", errors="replace")

    # 1. Unexpanded Gambit '#' macro references
    bad_macros = sorted(set(UNEXPANDED_MACRO_RE.findall(text)))
    if bad_macros:
        sample = ", ".join(bad_macros[:5])
        errors.append(f"{path.name}: unexpanded Gambit macro(s): {sample}")

    if not check_locks:
        return errors

    # 2 & 3. Primitive-lock and anonymous-mutex critical-section safety per C host procedure
    matches = list(PROC_SPLIT_RE.finditer(text))
    for idx, m in enumerate(matches):
        proc_name = m.group(1)
        start = m.start()
        end = matches[idx + 1].start() if idx + 1 < len(matches) else len(text)
        body = text[start:end]

        if LOCK_RE.search(body):
            if not UNLOCK_RE.search(body):
                errors.append(
                    f"{path.name}:{proc_name}: ___PRIMITIVELOCK without ___PRIMITIVEUNLOCK"
                )
            else:
                held = False
                for rel_ln, line in enumerate(body.splitlines(), start=1):
                    if LOCK_RE.search(line):
                        held = True
                    if held:
                        if DIRECT_STRUCT_RE.search(line):
                            errors.append(
                                f"{path.name}:{proc_name}+L{rel_ln}: checked ___DIRECTSTRUCTURE* "
                                f"inside ___PRIMITIVELOCK (missing `(declare (not safe))`?)"
                            )
                        if POLL_RE.search(line):
                            errors.append(
                                f"{path.name}:{proc_name}+L{rel_ln}: interrupt ___POLL "
                                f"inside ___PRIMITIVELOCK (missing `(declare (not interrupts-enabled))`?)"
                            )
                    if UNLOCK_RE.search(line):
                        held = False
                if held:
                    errors.append(
                        f"{path.name}:{proc_name}: ___PRIMITIVELOCK still held at procedure end"
                    )

        errors.extend(check_anon_mutex_cfg(path.name, proc_name, body, poll_map))

        # Rule 3b: every runtime helper in std__sync__mutex-guard.c (except module init)
        # must be 100% ___POLL-free so callers have zero interrupt window across owned mx ops.
        if path.name == "std__sync__mutex-guard.c" and not proc_name.endswith("_23_"):
            if POLL_RE.search(body):
                errors.append(
                    f"{path.name}:{proc_name}: ___POLL found in mutex-guard runtime helper"
                )

        # Rule 3c: std__sync__spinlock.c atomic lock/unlock helpers must be 100% ___POLL-free,
        # while %spin-safepoint! MUST keep ___POLL( and %spin-lock-slow! MUST either execute
        # ___POLL( (inlined safepoint) or call %spin-safepoint! on its unlocked retry path,
        # with ZERO ___POLL( on its acquired return block.
        if path.name == "std__sync__spinlock.c":
            if any(
                proc_name.endswith(s)
                for s in (
                    "_25_spin_2d_trylock_2d_into_21_",
                    "_25_spin_2d_burst_2d_into_21_",
                    "_25_spin_2d_unlock_2d_if_2d_held_21_",
                )
            ):
                if POLL_RE.search(body):
                    errors.append(
                        f"{path.name}:{proc_name}: ___POLL found in atomic spinlock helper"
                    )
            elif proc_name.endswith("_25_spin_2d_safepoint_21_"):
                if not POLL_RE.search(body):
                    errors.append(
                        f"{path.name}:{proc_name}: missing ___POLL STW-GC safepoint in %spin-safepoint!"
                    )
            elif proc_name.endswith("_25_spin_2d_lock_2d_slow_21_"):
                has_safepoint = (
                    POLL_RE.search(body) is not None
                    or "_25_spin_2d_safepoint_21_" in body
                )
                if not has_safepoint:
                    errors.append(
                        f"{path.name}:{proc_name}: missing ___POLL / %spin-safepoint! in %spin-lock-slow! (STW-GC AB-BA deadlock risk)"
                    )
                # Ensure the acquired-return block (target of ___IF(___EQP(___R1,___TRU))) is 100% ___POLL-free.
                m_acq = re.search(
                    r"___IF\(___EQP\(___R1,___TRU\)\)\s*\n\s*___GOTO\((___L_[A-Za-z0-9_]+)\)",
                    body,
                )
                if m_acq:
                    acq_lbl = m_acq.group(1)
                    idx_lbl = body.find(f"___DEF_GLBL({acq_lbl})")
                    if idx_lbl != -1:
                        acq_tail = body[idx_lbl:]
                        end_ret = acq_tail.find("___JUMPRET(")
                        acq_block = acq_tail[: end_ret + 32] if end_ret != -1 else acq_tail
                        if POLL_RE.search(acq_block):
                            errors.append(
                                f"{path.name}:{proc_name}: ___POLL found on acquired-return block `{acq_lbl}`"
                            )

        # Rule 3d: gerbil__runtime__util.c & gerbil__compiler__base.c atomic inline-lock,
        # owned-mutex, and condvar helpers must be 100% ___POLL-free, while
        # __inline-safepoint! MUST keep ___POLL( and __inline-lock-slow! MUST either
        # execute ___POLL( or call __inline-safepoint! on its unlocked retry path
        # with ZERO ___POLL( on its acquired return block.
        if path.name in (
            "gerbil__runtime__util.c",
            "gerbil__compiler__base.c",
            "gerbil__compiler__base__executor.c",
            "gerbil__compiler__base__admission.c",
        ):
            if any(
                proc_name.endswith(s)
                for s in (
                    "_____inline_2d_lock_2d_owner_2d_dead_3f_",
                    "_____inline_2d_trylock_2d_into_21_",
                    "_____inline_2d_burst_2d_into_21_",
                    "_____inline_2d_unlock_2d_if_2d_held_21_",
                    "_____runtime_2d_abandoned_2d_mutex_2d_exc_3f_",
                    "_____runtime_2d_mx_2d_owned_2d_by_3f_",
                    "_____runtime_2d_mx_2d_trylock_2d_into_21_",
                    "_____runtime_2d_mx_2d_lock_2d_slow_21_",
                    "_____runtime_2d_mx_2d_lock_2d_into_21_",
                    "_____runtime_2d_mx_2d_unlock_2d_if_2d_held_21_",
                    "_____runtime_2d_cv_2d_wait_21_",
                    "_____runtime_2d_cv_2d_wait_2d_timeout_21_",
                    "_____runtime_2d_cv_2d_signal_21_",
                    "_____runtime_2d_cv_2d_broadcast_21_",
                )
            ):
                if POLL_RE.search(body):
                    errors.append(
                        f"{path.name}:{proc_name}: ___POLL found in runtime atomic lock/mutex helper"
                    )
            elif proc_name.endswith("_____inline_2d_safepoint_21_"):
                if not POLL_RE.search(body):
                    errors.append(
                        f"{path.name}:{proc_name}: missing ___POLL STW-GC safepoint in __inline-safepoint!"
                    )
            elif proc_name.endswith("_____inline_2d_lock_2d_slow_21_"):
                has_safepoint = (
                    POLL_RE.search(body) is not None
                    or "_____inline_2d_safepoint_21_" in body
                )
                if not has_safepoint:
                    errors.append(
                        f"{path.name}:{proc_name}: missing ___POLL / __inline-safepoint! in __inline-lock-slow! (STW-GC AB-BA deadlock risk)"
                    )
                m_acq = re.search(
                    r"___IF\(___EQP\(___R1,___TRU\)\)\s*\n\s*___GOTO\((___L_[A-Za-z0-9_]+)\)",
                    body,
                )
                if m_acq:
                    acq_lbl = m_acq.group(1)
                    idx_lbl = body.find(f"___DEF_GLBL({acq_lbl})")
                    if idx_lbl != -1:
                        acq_tail = body[idx_lbl:]
                        end_ret = acq_tail.find("___JUMPRET(")
                        acq_block = acq_tail[: end_ret + 32] if end_ret != -1 else acq_tail
                        if POLL_RE.search(acq_block):
                            errors.append(
                                f"{path.name}:{proc_name}: ___POLL found on acquired-return block `{acq_lbl}`"
                            )

        # Rule 3e: gerbil__runtime__control.c `__with-unwind-protect!` normal-exit
        # claim and exception-handler claim paths must be 100% ___POLL-free so an
        # async interrupt cannot skip or duplicate cleanup.
        if path.name == "gerbil__runtime__control.c" and proc_name == "___H_____with_2d_unwind_2d_protect_21_":
            # Everything from the post-K return label (first ___DEF_SLBL after
            # ___JUMPGENNOTSAFE calling K) through procedure end is either the
            # normal-exit claim or the exception-handler claim -- must have 0 ___POLL(.
            k_call = re.search(r"___JUMPGENNOTSAFE\(___SET_NARGS\(0\),___CLO\(___R4,\d+\)\)", body)
            if k_call:
                post_k = body[k_call.end():]
                if POLL_RE.search(post_k):
                    errors.append(
                        f"{path.name}:{proc_name}: ___POLL found in post-K normal-exit or exception-handler claim path"
                    )

        # Rule 3f/3h/3j (Unified SMP Condvar & Mutex Gate): all 15 SMP condvar
        # modules across runtime, compiler, and stdlib must NEVER call bare Gambit
        # `mutex-lock!`, `mutex-unlock!`, `condition-variable-signal!`, or
        # `condition-variable-broadcast!` under SMP (all ops must use owned mutex
        # guards + centralized `__runtime-cv-*!` / `%cv-*!` primitives).
        if path.name in UNIFIED_SMP_CONDVAR_MODULES:
            for bare_sym in (
                "___G_mutex_2d_lock_21_",
                "___G_mutex_2d_unlock_21_",
                "___G_condition_2d_variable_2d_signal_21_",
                "___G_condition_2d_variable_2d_broadcast_21_",
            ):
                if bare_sym in body:
                    errors.append(
                        f"{path.name}:{proc_name}: bare `{bare_sym}` in unified SMP condvar module "
                        f"(use owned mutex guards + `__runtime-cv-*!` / `%cv-*!`)"
                    )

        # Rule 3g: std__io__socket__basic.c `__basic-socket-wait-input!` and
        # `__basic-socket-wait-output!` must snapshot the device io-condvar while
        # holding the read lock (`__device-input-condvar` / `__device-output-condvar`)
        # and NEVER call `device-wait-input!` / `device-wait-output!` after unlocking
        # (prevents concurrent `device-close` nulling `dev.raw` -> SIGSEGV).
        if path.name == "std__io__socket__basic.c":
            if proc_name.endswith("_____basic_2d_socket_2d_wait_2d_input_21_") or proc_name.endswith(
                "_____basic_2d_socket_2d_wait_2d_output_21_"
            ):
                for bad_wait in (
                    "___G_std_2f_os_2f_device_23_device_2d_wait_2d_input_21_",
                    "___G_std_2f_os_2f_device_23_device_2d_wait_2d_output_21_",
                ):
                    if bad_wait in body:
                        errors.append(
                            f"{path.name}:{proc_name}: unlocked `{bad_wait}` call inside socket wait-io "
                            f"(must snapshot io-condvar under read lock before `with-read-lock-released`)"
                        )

        # Rule 3i: lock-scope exception handlers (`with-lock`, `with-read-lock`,
        # `with-write-lock`, `with-read-lock-released`, `with-spinlock`) that bail
        # via `##thread-end-with-uncaught-exception!` must NEVER wrap `(handler e)`
        # in `with-catch` (prevents async `##thread-intr!` from being swallowed and
        # bypassing outer `with-catch`/unlock scopes).
        if path.name in (
            "gerbil__runtime__thread.c",
            "std__sync__rwlock.c",
            "std__sync__spinlock.c",
        ):
            if "___G__23__23_thread_2d_end_2d_with_2d_uncaught_2d_exception_21_" in body:
                for catch_sym in ("___G_____with_2d_catch", "___G_with_2d_catch"):
                    if catch_sym in body:
                        errors.append(
                            f"{path.name}:{proc_name}: forbidden `{catch_sym}` alongside "
                            f"`##thread-end-with-uncaught-exception!` in lock-scope unwind handler "
                            f"(swallows async `##thread-intr!` during `(handler e)`)"
                        )

    return errors


def check_build_freshness(build_lib: Path) -> list[str]:
    errors: list[str] = []
    std_root = build_lib / "std"
    static_root = build_lib / "static"

    if std_root.is_dir():
        bundle = build_lib / "libgerbil-std.o1"
        bundle0 = build_lib / "libgerbil-std0.o1"
        if bundle.is_file():
            bundle_mtime = bundle.stat().st_mtime
            bundle0_mtime = max(bundle_mtime, bundle0.stat().st_mtime) if bundle0.is_file() else bundle_mtime
            stale_bundle: list[str] = []
            for dp, _, files in os.walk(std_root):
                for fname in files:
                    # Compiled phase units (`*~0.scm` in libgerbil-std0.o1 or libgerbil-std.o1;
                    # `*~1.scm`+ in libgerbil-std.o1) must never be newer than their bundle.
                    if fname.endswith(".scm") and "~" in fname:
                        scm = os.path.join(dp, fname)
                        target_mtime = bundle0_mtime if fname.endswith("~0.scm") else bundle_mtime
                        if os.path.getmtime(scm) > target_mtime + 0.5:
                            stale_bundle.append(os.path.relpath(scm, std_root))
            if stale_bundle:
                errors.append(
                    f"build/lib/libgerbil-std.o1: older than {len(stale_bundle)} std .scm file(s): "
                    + ", ".join(stale_bundle[:10])
                )
        else:
            stale_o1: list[str] = []
            for dp, _, files in os.walk(std_root):
                for fname in files:
                    if fname.endswith(".scm"):
                        scm = os.path.join(dp, fname)
                        base = scm[:-4]
                        objs = [
                            p
                            for p in glob.glob(base + ".o*")
                            if not p.endswith(".dSYM") and os.path.isfile(p)
                        ]
                        if not objs or os.path.getmtime(scm) > max(
                            os.path.getmtime(p) for p in objs
                        ) + 0.5:
                            stale_o1.append(os.path.relpath(scm, std_root))
            if stale_o1:
                errors.append(
                    f"build/lib/std: {len(stale_o1)} missing/stale .o1 file(s): "
                    + ", ".join(stale_o1[:10])
                )

    if static_root.is_dir():
        stray = sorted(glob.glob(str(static_root / "*_.c")))
        if stray:
            errors.append(
                f"build/lib/static: {len(stray)} stray *_.c file(s): "
                + ", ".join(os.path.basename(p) for p in stray[:10])
            )
        scm_newer = 0
        c_newer = 0
        for fname in os.listdir(static_root):
            if fname.endswith(".scm"):
                base = fname[:-4]
                scm = static_root / fname
                c_file = static_root / (base + ".c")
                o_file = static_root / (base + ".o")
                if c_file.exists() and scm.stat().st_mtime > c_file.stat().st_mtime + 0.5:
                    scm_newer += 1
                if (
                    o_file.exists()
                    and c_file.exists()
                    and c_file.stat().st_mtime > o_file.stat().st_mtime + 0.5
                ):
                    c_newer += 1
        if scm_newer or c_newer:
            errors.append(
                f"build/lib/static: freshness violation (scm_newer={scm_newer}, c_newer={c_newer})"
            )

    return errors


def main() -> int:
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument(
        "--build-lib",
        type=Path,
        default=Path(__file__).resolve().parent.parent / "build" / "lib",
        help="Path to Gerbil build/lib directory",
    )
    parser.add_argument(
        "--check-build",
        action="store_true",
        help="Also verify build/lib/std .o1 and build/lib/static freshness invariants",
    )
    parser.add_argument(
        "--src-root",
        type=Path,
        default=None,
        help="Path to Gerbil src/ directory for Rule 3k source checks (auto-detected if sibling of build/)",
    )
    args = parser.parse_args()

    static_dir = args.build_lib / "static"
    if not static_dir.is_dir():
        print(f"ERROR: static directory not found: {static_dir}", file=sys.stderr)
        return 2

    target_files = [
        p
        for p in sorted(static_dir.glob("*.c"))
        if p.name.startswith("std__")
        or p.name.startswith("gerbil__runtime__")
        or p.name.startswith("gerbil__compiler__")
    ]
    poll_map = build_poll_map(target_files)

    errors: list[str] = []
    lock_procs_files = 0
    for c_path in target_files:
        if LOCK_RE.search(c_path.read_text(encoding="utf-8", errors="replace")):
            lock_procs_files += 1
        errors.extend(check_c_file(c_path, check_locks=True, poll_map=poll_map))

    if args.check_build:
        errors.extend(check_build_freshness(args.build_lib))

    src_root = args.src_root
    if src_root is None:
        candidate = args.build_lib.resolve().parent.parent / "src"
        if candidate.is_dir():
            src_root = candidate
    src_scanned = 0
    if src_root is not None and src_root.is_dir():
        src_scanned, src_errors = check_source_invariants(src_root)
        errors.extend(src_errors)

    if errors:
        print(f"SMP STATIC INVARIANT CHECK FAILED ({len(errors)} violation(s)):")
        for err in errors:
            print(f"  - {err}")
        return 1

    print(
        f"SMP STATIC INVARIANTS OK "
        f"(scanned={len(target_files)} static C files, primitive_lock_files={lock_procs_files}, "
        f"indexed_procs={len(poll_map)}, src_files={src_scanned}, violations=0)"
    )
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
