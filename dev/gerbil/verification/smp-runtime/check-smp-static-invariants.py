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

# Single-authority Pillar 2 modules implementing SMP owned-mutex & condvar ops
# (plus `gerbil__runtime__hash.c` module-init `Locker::` method registration).
# Every other `std__*.c`, `gerbil__runtime__*.c`, and `gerbil__compiler__*.c`
# file in the entire repository is universally forbidden from referencing bare
# Gambit `mutex-lock!`, `mutex-unlock!`, `condition-variable-signal!`, or
# `condition-variable-broadcast!` (zero hardcoded module allowlists).
BARE_SYNC_AUTHORITY_FILES = frozenset(
    {
        "gerbil__runtime__smp-sync-impl.c",
        "std__sync__mutex-guard.c",
    }
)

RAW_ATOMIC_STRUCT_HEAD_RE = re.compile(r"\(\s*__atomic-struct-(?:ref|set!|cas!|fx-store!)(?=\s)")
RAW_ATOMIC_ANY_HEAD_RE = re.compile(
    r"\(\s*__atomic-(?:slot|fx|struct|fence)(?:-[a-z]+)*!?(?=\s)"
)
RAW_ATOMIC_LAST_NUM_RE = re.compile(r"\s[0-9]+\s*\)$")
RAW_ATOMIC_FENCE_NUM_RE = re.compile(r"\(\s*__atomic-fence!\s+[0-9]+\s*\)")
RAW_C_ATOMIC_CALL_RE = re.compile(
    r"\b(?:___atomic_(?:word_(?:load|store|exchange|cas)|uword_fetch_(?:add|sub|and|ior|xor)|fence_order)|___gc_atomic_slot_load)\s*\("
)
RAW_C_ATOMIC_LAST_NUM_RE = re.compile(r"(?:,|\()\s*[0-9]+\s*\)$")
RAW_CONDVAR_PRIM_RE = re.compile(
    r"(?:##mutex-signal-and-condvar-wait!|##condvar-signal-no-reschedule!)"
)
NUMERIC_TOKEN_RE = re.compile(r"(?:^|[\s(])[0-9]+(?:[\s)]|$)")

# Rule 3m: C-FFI MT-safety, zero-UB, zero-leak, and OS ABI bounds invariants
FFI_MARKER_RE = re.compile(r"\b(?:C-ffi-macrology|C-declare|def-C|begin-ffi|c-lambda)\b")
FFI_UNALIGNED_CAST_RE = re.compile(
    r"\*\s*\(\s*(?:(?:unsigned|signed)\s+)?(?:short|int|long|uint16_t|int16_t|uint32_t|int32_t|uint64_t|int64_t|float|double)\s*\*\s*\)\s*(?:\(\s*(?:U8_DATA|___U8VECTOR_AS)\b|___arg[0-9]+\b)"
    r"|\*\s*___U8VECTOR_AS\s*\(\s*(?:(?:unsigned|signed)\s+)?(?:short|int|long|uint16_t|int16_t|uint32_t|int32_t|uint64_t|int64_t|float|double)\s*\*"
)
FFI_STRPTIME_U8DATA_RE = re.compile(
    r"U8_DATA\s*\([^)]+\)[^;\n]*strptime\s*\(|strptime\s*\([^,\n]*U8_DATA\b"
)
FFI_X509_SAN_D2I_RE = re.compile(r"\bX509_get_ext_d2i\s*\(")
FFI_X509_SAN_FREE_RE = re.compile(r"\b(?:GENERAL_NAMES_free|sk_GENERAL_NAME_pop_free)\s*\(")
SOCKADDR_HARDCODED_108_RE = re.compile(r"\b108\b")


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


def extract_c_ffi_fragments(text: str) -> list[tuple[int, str]]:
    """Extract (start_line, fragment) pairs for `#<<TAG ... TAG` heredocs and string literals."""
    fragments: list[tuple[int, str]] = []
    i = 0
    n = len(text)
    line = 1
    while i < n:
        ch = text[i]
        if ch == "\n":
            line += 1
            i += 1
        elif ch == ";":
            while i < n and text[i] != "\n":
                i += 1
        elif ch == "#" and i + 2 < n and text[i + 1] == "\\":
            i += 3
        elif text.startswith("#<<", i):
            nl = text.find("\n", i + 3)
            if nl == -1:
                break
            tag = text[i + 3 : nl].strip()
            start_ln = line + 1
            body_start = nl + 1
            end_pat = f"\n{tag}"
            pos = body_start - 1
            found = -1
            while True:
                idx = text.find(end_pat, pos)
                if idx == -1:
                    break
                after = idx + len(end_pat)
                if after == n or text[after] in "\r\n":
                    found = idx
                    break
                pos = after
            if found == -1:
                frag = text[body_start:]
                fragments.append((start_ln, frag))
                break
            frag = text[body_start:found]
            fragments.append((start_ln, frag))
            line += text[i:found].count("\n")
            i = found + len(end_pat)
        elif ch == '"':
            start_ln = line
            j = i + 1
            buf: list[str] = []
            esc = False
            while j < n:
                c = text[j]
                if c == "\n":
                    line += 1
                if esc:
                    buf.append(c)
                    esc = False
                elif c == "\\":
                    buf.append(c)
                    esc = True
                elif c == '"':
                    j += 1
                    break
                else:
                    buf.append(c)
                j += 1
            fragments.append((start_ln, "".join(buf)))
            i = j
        else:
            i += 1
    return fragments


FFI_MT_UNSAFE_C_RE = re.compile(
    r"^\s*strerror\s*$|\b(?:strerror|inet_ntoa|localtime|gmtime|ctime|asctime|"
    r"gethostbyname|gethostbyaddr|getpwnam|getpwuid|strtok|ttyname)\s*\("
)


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

    # Rule 3k (Universal Memory-Order Hygiene): forbid raw numeric memory-order
    # literals (`0..4`) on ALL Scheme `__atomic-{slot,fx,struct,fence}*` primitives
    # across all runtime, compiler, and stdlib files (zero file exclusions).
    for m in RAW_ATOMIC_ANY_HEAD_RE.finditer(cleaned):
        full_call = extract_balanced_sexp(cleaned, m.start())
        if RAW_ATOMIC_LAST_NUM_RE.search(full_call):
            ln = cleaned.count("\n", 0, m.start()) + 1
            errors.append(
                f"src/{rel_path}:L{ln}: forbidden raw numeric memory-order literal in `{full_call.strip()}` "
                f"(use `(__memory-order-code ...)` or `:std/sync/atomic` macros; Rule 3k)"
            )

    # Rule 3k (Inline C Atomic Hygiene): forbid raw numeric memory-order literals
    # on Gambit `___atomic_*` / `___gc_atomic_slot_load` calls inside `##c-code`
    # fragments (must use `___SRFI230_ORDER_{RELAXED,ACQUIRE,RELEASE,ACQ_REL,SEQ_CST}`).
    if "___atomic_" in text or "___gc_atomic_slot_load" in text:
        for frag_ln, frag in extract_c_ffi_fragments(text):
            c_clean = _strip_c_comments_and_strings(frag)
            for m in RAW_C_ATOMIC_CALL_RE.finditer(c_clean):
                open_idx = m.end() - 1
                depth = 1
                j = open_idx + 1
                while j < len(c_clean) and depth > 0:
                    if c_clean[j] == "(":
                        depth += 1
                    elif c_clean[j] == ")":
                        depth -= 1
                    j += 1
                call = c_clean[m.start() : j]
                if RAW_C_ATOMIC_LAST_NUM_RE.search(call):
                    ln = frag_ln + c_clean.count("\n", 0, m.start())
                    errors.append(
                        f"src/{rel_path}:L{ln}: forbidden raw numeric C memory-order literal in `{call.strip()}` "
                        f"(use `___SRFI230_ORDER_*` from Gambit `runtime_protocols.h`; Rule 3k)"
                    )

    # Rule 3o/3q (Structural Code-to-Model Binding for Runtime MOP, Interface, Table, Hash & Contract — Models 25 & 27):
    if rel_path == "gerbil/core/contract.ss":
        if "body-not-interrupts-enabled?" not in cleaned or "(declare (not interrupts-enabled))" not in cleaned:
            errors.append(
                f"src/{rel_path}: missing `body-not-interrupts-enabled?` propagation of "
                f"`(declare (not interrupts-enabled))` in typed `def/c` / `lambda/c` wrappers (Rule 3p)"
            )
    elif rel_path == "gerbil/runtime/mop.ss":
        if re.search(r"\(\s*set-cdr!\s+subclasses\b", cleaned):
            errors.append(
                f"src/{rel_path}: forbidden in-place `(set-cdr! subclasses ...)` on published "
                f"`class-type-properties` alist (must use persistent copy-on-write + release store; Rule 3o / Model 25)"
            )
        if re.search(r"\(\s*set!\s+\(\s*class-type-properties\b", cleaned):
            errors.append(
                f"src/{rel_path}: forbidden unlocked `(set! (class-type-properties ...) ...)` "
                f"(must use `class-type-properties-put!` with release store; Rule 3o / Model 25)"
            )
        for vec_name in ("__primitive-class", "__boxvalues-class", "__subtype-class", "__char-class", "__special-class"):
            if re.search(rf"\(\s*##vector-set!\s+{re.escape(vec_name)}\b|\(\s*set!\s+{re.escape(vec_name)}\b", cleaned):
                errors.append(
                    f"src/{rel_path}: forbidden non-atomic write to lazy class-of cache `{vec_name}` "
                    f"(must use `@atomic-cache-slot` acquire/CAS release; Rule 3o / Model 25)"
                )
        if "raw-table-copy" not in cleaned or "__mop-method-epoch-bump!" not in cleaned or "__mop-method-epoch" not in cleaned:
            errors.append(
                f"src/{rel_path}: missing CoW `raw-table-copy` method-table publication or "
                f"`__mop-method-epoch` guard for `specialize-class` / `bind-method!` (Rule 3q / Model 25)"
            )
    elif rel_path == "gerbil/runtime/interface.ss":
        if re.search(r"\(\s*set!\s+__next-interface-index\b", cleaned):
            errors.append(
                f"src/{rel_path}: forbidden non-atomic `(set! __next-interface-index ...)` "
                f"(must use atomic `__atomic-fx-fetch-add!` / `__atomic-fx-load`; Rule 3o / Model 25)"
            )
        if re.search(r"\(\s*&class-type-interface\b", cleaned):
            errors.append(
                f"src/{rel_path}: forbidden non-atomic `(&class-type-interface ...)` "
                f"(must use `__atomic-struct-ref ... (+class-slot-interface+) acquire`; Rule 3o / Model 25)"
            )
        if "__prototype-table-cache-if-epoch!" not in cleaned or "__mop-method-epoch" not in cleaned:
            errors.append(
                f"src/{rel_path}: missing epoch-guarded `__prototype-table-cache-if-epoch!` in "
                f"`do-create-prototype` (prevents stale prototype / `#!void` negative cache; Rule 3q / Model 25)"
            )
    elif rel_path == "gerbil/runtime/table.ss":
        m_rehash = re.search(r"\(\s*def\s+\(\s*__raw-table-rehash!(?=\s)", cleaned)
        if m_rehash:
            rehash_body = extract_balanced_sexp(cleaned, m_rehash.start())
            m_swap = re.search(r"\(\s*set!\s+\(\s*&raw-table-table\s+tab\s*\)", rehash_body)
            m_fill = re.search(r"\(\s*__table-set!\s+new-table(?=\s)", rehash_body)
            if not m_fill or not m_swap or m_swap.start() < m_fill.start():
                errors.append(
                    f"src/{rel_path}: `__raw-table-rehash!` must populate `new-table` completely "
                    f"before swapping `(&raw-table-table tab)` (Rule 3q)"
                )
        if "__gc-table-rehash!" in cleaned:
            if (
                "__atomic-struct-cas!" not in cleaned
                or "__atomic-struct-ref" not in cleaned
            ):
                errors.append(
                    f"src/{rel_path}: `gc-table` (`__gc-table-e` / `__gc-table-rehash!`) must publish "
                    f"`gcht`/`immediate` slots via atomic acquire/CAS release (Rule 3s)"
                )
    elif rel_path == "gerbil/runtime/hash.ss":
        if (
            "'Locker::with-read-lock" not in cleaned
            or "'Locker::with-write-lock" not in cleaned
            or "__with-locker-dynamic-fallback" not in cleaned
        ):
            errors.append(
                f"src/{rel_path}: `locked-hash-table` missing scoped `'Locker::with-{{read,write}}-lock` "
                f"dispatch or `held`-guarded `__with-locker-dynamic-fallback` (Rule 3q / Model 27)"
            )
    # Rule 3r (Structural Code-to-Model Binding for Runtime Atomic Globals, DCLP Once-Init,
    # CoW `__core`, Sharded Thread-Locals, Zero-RMW WG, 3-Bit RWLock & SMP-Gated Spin — Models 4, 28, 29):
    elif rel_path == "gerbil/runtime/control.ss":
        if (
            "__continuation-barrier-hook-cell" not in cleaned
            or re.search(r"\(\s*set!\s+__continuation-barrier-hook(?=\s)", cleaned)
        ):
            errors.append(
                f"src/{rel_path}: `__continuation-barrier-hook` must use atomic cell "
                f"`__continuation-barrier-hook-cell` acquire/release (Rule 3r / Model 29)"
            )
    elif rel_path == "gerbil/runtime/thread.ss":
        if (
            "__thread-locals-shards" not in cleaned
            or "__thread-locals-locks" not in cleaned
            or "__thread-locals-mutex" in cleaned
        ):
            errors.append(
                f"src/{rel_path}: `thread-local-table` must use 256B-isolated sharded inline locks "
                f"`__thread-locals-shards` / `__thread-locals-locks` instead of global mutex (Rule 3r / Model 29)"
            )
        if (
            "__unhandled-actor-exception-hook-cell" not in cleaned
            or re.search(r"\(\s*defmutable\*?\s+unhandled-actor-exception-hook(?=\s)", cleaned)
        ):
            errors.append(
                f"src/{rel_path}: `unhandled-actor-exception-hook` must use atomic cell "
                f"`__unhandled-actor-exception-hook-cell` acquire/release (Rule 3r / Model 29)"
            )
    elif rel_path == "gerbil/runtime/system.ss":
        if (
            "__build-manifest-cell" not in cleaned
            or "__gerbil-greeting-cell" not in cleaned
            or re.search(r"\(\s*defmutable\*?\s+(?:build-manifest|gerbil-greeting)(?=\s)", cleaned)
        ):
            errors.append(
                f"src/{rel_path}: `build-manifest` / `gerbil-greeting` must use atomic cells "
                f"`__build-manifest-cell` / `__gerbil-greeting-cell` (Rule 3r / Model 29)"
            )
    elif rel_path == "gerbil/runtime/loader.ss":
        if (
            "__bundle-file-matches?-cell" not in cleaned
            or "__load-scheme-cell" not in cleaned
            or "__load-path-cell" not in cleaned
            or re.search(r"\(\s*set!\s+(?:__bundle-file-matches\?|__load-scheme)(?=\s)", cleaned)
        ):
            errors.append(
                f"src/{rel_path}: loader globals (`__bundle-file-matches?`, `__load-scheme`, `__load-path`) "
                f"must use atomic cells acquire/release (Rule 3r / Model 29)"
            )
    elif rel_path == "gerbil/runtime/eval.ss":
        if (
            "__core-lock" not in cleaned
            or "__core-cell" not in cleaned
            or "raw-table-copy" not in cleaned
            or re.search(r"\(\s*hash-put!\s+__core(?=\s)", cleaned)
        ):
            errors.append(
                f"src/{rel_path}: `__core` syntax table must use CoW `raw-table-copy` + `__core-lock` + "
                f"`__core-cell` release publication (Rule 3r / Model 29)"
            )
    elif rel_path == "gerbil/runtime/init.ss":
        if (
            "__init-mx" not in cleaned
            or "__runtime-initialized-cell" not in cleaned
            or "__expander-loaded-cell" not in cleaned
            or "__eval-module-cell" not in cleaned
        ):
            errors.append(
                f"src/{rel_path}: `gerbil-runtime-init!` / `gerbil-load-expander!` must use atomic DCLP "
                f"`__init-mx` + `__runtime-initialized-cell` / `__expander-loaded-cell` / `__eval-module-cell` (Rule 3r / Model 29)"
            )
    elif rel_path == "std/sync/wg.ss":
        if (
            "%wg-spin-leave-and-relay!" not in cleaned
            or "%wg-abort-clear-sleeper!" not in cleaned
            or "current-vm-processor-count" not in cleaned
        ):
            errors.append(
                f"src/{rel_path}: `WG` worker must use `%wg-spin-leave-and-relay!` + "
                f"`%wg-abort-clear-sleeper!` (async-abort wakeup relay & waking-bit cleanup) "
                f"and SMP-gated zero-RMW steady-state spin (Rule 3r / Model 28)"
            )
        if "first-err" not in cleaned or "ok3 thunk3" not in cleaned or "%WG-SPIN-MASK" not in cleaned:
            errors.append(
                f"src/{rel_path}: `WG` must drain `q` on `rc == 2`, join all workers preserving `first-err`, "
                f"and bound `cores` to `%WG-SPIN-MASK` (Rule 3y)"
            )
    elif rel_path == "std/sync/rwlock.ss":
        if (
            "%rwlock-try-write-fast!" not in cleaned
            or "__atomic-fx-fetch-ior! cells 0 4" not in cleaned
            or "__atomic-fx-fetch-and! cells 0 -5" not in cleaned
        ):
            errors.append(
                f"src/{rel_path}: `RWLock` must bind 3-bit `cells[0]` lock-free write fast path "
                f"`%rwlock-try-write-fast!` and bit-2 `reader_waiting` (`4` / `-5`) protocol (Rule 3r / Model 4)"
            )
        m_init = re.search(r"\(\s*defmethod\s+\{\s*:init!\s+RWLock\s*\}", cleaned)
        init_body = extract_balanced_sexp(cleaned, m_init.start()) if m_init else ""
        if (
            "%rwlock-ensure-sync!" not in cleaned
            or "make-mutex" in init_body
            or "make-condition-variable" in init_body
        ):
            errors.append(
                f"src/{rel_path}: `RWLock` must lazily CAS-install `sync` via `%rwlock-ensure-sync!` "
                f"with zero eager `make-mutex`/`make-condition-variable` in `:init!` (Rule 3t / Model 4)"
            )
    elif rel_path in ("std/sync/completion.ss", "std/sync/semaphore.ss", "std/sync/barrier.ss"):
        if "current-vm-processor-count" not in cleaned:
            errors.append(
                f"src/{rel_path}: adaptive spin must be gated on `##current-vm-processor-count` "
                f"(zero wasted spin on `-:p1`; Rule 3r)"
            )
        if rel_path == "std/sync/completion.ss":
            if (
                "(not interrupts-enabled)" not in cleaned
                or "(unless (##fx= s 0)" not in cleaned
                or "do-completion-try-post!" not in cleaned
            ):
                errors.append(
                    f"src/{rel_path}: `completion.ss` must run `do-completion-try-post!` uninterruptibly "
                    f"and guard `completion-reset!` with `(unless (##fx= s 0)` (Rule 3y / Model 37)"
                )
        elif rel_path == "std/sync/barrier.ss":
            if "struct-atomic-cas! Barrier b tripped 0 2" not in cleaned:
                errors.append(
                    f"src/{rel_path}: `barrier-error!` must use monotonic `struct-atomic-cas! Barrier b tripped 0 2` "
                    f"(preventing `1 -> 2` split-brain overwrite; Rule 3y / Model 37)"
                )
        elif rel_path == "std/sync/semaphore.ss":
            if "%sem-acquire-slow-guarded!" not in cleaned or "%sem-release-if-held!" not in cleaned:
                errors.append(
                    f"src/{rel_path}: `semaphore.ss` must guard slow acquire with `%sem-acquire-slow-guarded!` "
                    f"and non-interruptible `%sem-release-if-held!` (Rule 3y)"
                )
    # Rule 3s (M15): Structural code-to-model bindings for Atom promotion (Model 30),
    # Channel lazy sync + zero-dynamic-wind SMP parking (Model 3), Actor mailbox
    # SMP adaptive inbox-seq spin (Model 7), gc-table atomic publication, CoW log levels,
    # pure read-only compiler/stdlib symbol/vector tables, and nursery helper unwind safety.
    elif rel_path == "std/sync/atom.ss":
        if (
            "%AtomManaged" not in cleaned
            or "%atom-promote-managed!" not in cleaned
            or "with-owned-mutex-wait" not in cleaned
            or re.search(r"\(\s*struct-atomic-(?:set!|swap!)\s+Atom\b", cleaned)
        ):
            errors.append(
                f"src/{rel_path}: `Atom` must bind monotonic `%AtomManaged` promotion via "
                f"`%atom-promote-managed!`, owned `with-owned-mutex-wait`, and CAS-only mutations on "
                f"`Atom.val` (no blind `struct-atomic-set!`/`swap!` clobbering; Rule 3s / Model 30)"
            )
    elif rel_path == "std/sync/channel.ss":
        smp_part = cleaned.split("(else\n  (def (channel-put", 1)[0]
        if (
            "%ch-ensure-sync!" not in smp_part
            or "current-vm-processor-count" not in smp_part
            or "##with-exception-handler" not in smp_part
            or re.search(r"\(\s*unwind-protect\b", smp_part)
            or "struct-atomic-ref Channel ch sync sequentially-consistent" not in smp_part
        ):
            errors.append(
                f"src/{rel_path}: SMP `Channel` must bind lazy `%ch-ensure-sync!`, SeqCst `sync` "
                f"close visibility, `##current-vm-processor-count`-gated spin, and zero-`unwind-protect` "
                f"`##with-exception-handler` parking (Rule 3s / Model 3)"
            )
    elif rel_path == "std/actor/state.ss":
        if "inbox-seq" not in cleaned or "actor-thread-state-release-set!" not in cleaned:
            errors.append(
                f"src/{rel_path}: `ActorState` must declare `inbox-seq` and publish via "
                f"`actor-thread-state-release-set!` (Rule 3s / Model 7)"
            )
    elif rel_path == "std/actor/interaction.ss":
        if (
            "actor-thread-state-acquire" not in cleaned
            or "inbox-seq" not in cleaned
            or "current-vm-processor-count" not in cleaned
        ):
            errors.append(
                f"src/{rel_path}: actor mailbox must bind atomic `inbox-seq` bump in `thread-send-fast!` "
                f"and `##current-vm-processor-count`-gated adaptive spin before `cv.name = #t` park "
                f"(Rule 3s / Model 7)"
            )
    elif rel_path == "std/log/level.ss":
        if (
            "%LogLevels" not in cleaned
            or "__log-levels-cell" not in cleaned
            or "__atomic-slot-load" not in cleaned
        ):
            errors.append(
                f"src/{rel_path}: `default-log-level` / `user-log-level` must read wait-free atomic "
                f"CoW `%LogLevels` snapshot via `__log-levels-cell` (Rule 3s)"
            )
    elif rel_path in (
        "gerbil/compiler/optimize-top.ss",
        "gerbil/compiler/optimize-call.ss",
        "std/db/postgresql-driver.ss",
    ):
        if re.search(
            r"\(\s*def\s+(?:basic-expression-type-annotations|basic-expression-type-special|"
            r"special-procedure-optimizers|\+frontend-messages\+)\s*\n?\s*\((?:make-hash-table-eq|hash-eq)\b",
            cleaned,
        ):
            errors.append(
                f"src/{rel_path}: shared immutable symbol dispatch table must use pure read-only "
                f"`make-hash-table-symbolic` instead of `gc-table` (`make-hash-table-eq`/`hash-eq`; Rule 3s)"
            )
    elif rel_path == "std/sync/nursery.ss":
        if cleaned.count("unwind-protect") < 5:
            errors.append(
                f"src/{rel_path}: `parallel-for` / `parallel-reduce` helper thunks must guard "
                f"`ctrl[48]` decrement with `unwind-protect` (Rule 3s)"
            )
    # Rule 3t (M16): Structural code-to-model bindings for wait-free monotonic CoW
    # `caching-file-handler` (Model 31), wait-free CoW MIME registry, zero-cons HTTP/1.1
    # parser/writer, and zero-UB direct-buffer bio float I/O + ASCII UTF-8 writer.
    elif rel_path == "std/net/http/server/handlers/file.ss":
        if (
            "%FileCacheEntry" not in cleaned
            or "struct-atomic-cas! caching-file-handler" not in cleaned
            or "do-with-lock" in cleaned
            or "make-mutex" in cleaned
        ):
            errors.append(
                f"src/{rel_path}: `caching-file-handler` must publish immutable `%FileCacheEntry` "
                f"via monotonic `struct-atomic-cas!` with zero mutex on hits/misses (Rule 3t / Model 31)"
            )
    elif rel_path == "std/net/mime/struct.ss":
        if (
            "%MimeSnapshot" not in cleaned
            or "__mime-cell" not in cleaned
            or "make-hash-table-string" not in cleaned
            or "make-rwlock" in cleaned
        ):
            errors.append(
                f"src/{rel_path}: MIME registry must use wait-free atomic CoW `%MimeSnapshot` via "
                f"`__mime-cell` and pure read-only `make-hash-table-string` (Rule 3t)"
            )
    elif rel_path == "std/net/mime/types.ss":
        if re.search(r"\(\s*hash-(?:get|ref)\s+mime-(?:types|extensions)\b", cleaned):
            errors.append(
                f"src/{rel_path}: MIME lookup functions must read via wait-free `lookup-mime-type` / "
                f"`lookup-mime-extension` rather than direct mutable table access (Rule 3t)"
            )
    elif rel_path == "std/net/http/common/ioutil.ss":
        if (
            "+http-tchar-table+" not in cleaned
            or "make-hash-table-string" not in cleaned
            or re.search(r"\(\s*memv\s+next\b", cleaned)
        ):
            errors.append(
                f"src/{rel_path}: HTTP/1.1 parser must use O(1) `+http-tchar-table+` and pure "
                f"`make-hash-table-string` `standard-methods` without linear `memv` scans (Rule 3t)"
            )
    elif rel_path == "std/io/bio/writer.ss":
        if (
            "basic-input-buffer" in cleaned
            or "buffer-cache.get 4" in cleaned
            or "buffer-cache.get 8" in cleaned
        ):
            errors.append(
                f"src/{rel_path}: `bio/writer.ss` must type `basic-output-buffer` (not `basic-input-buffer`) "
                f"and use direct-buffer `memcpy` float writes without `buffer-cache.get` (Rule 3t)"
            )
        if "___U8VECTORP" not in cleaned:
            errors.append(
                f"src/{rel_path}: `bio/writer.ss` float/double C-FFI setters must validate `___U8VECTORP` and slice bounds (Rule 3x)"
            )
    elif rel_path == "std/io/bio/reader.ss":
        if "buffer-cache.get 4" in cleaned or "buffer-cache.get 8" in cleaned:
            errors.append(
                f"src/{rel_path}: `bio/reader.ss` must use direct-buffer `memcpy` float reads "
                f"without `buffer-cache.get` / `unwind-protect` (Rule 3t)"
            )
        if "___U8VECTORP" not in cleaned or "#xd800" not in cleaned.lower():
            errors.append(
                f"src/{rel_path}: `bio/reader.ss` must enforce `___U8VECTORP` bounds on float/double C-FFI "
                f"and reject UTF-16 surrogates (`#xd800`..`#xdfff`) / overlong sequences (Rule 3x)"
            )
    # Rule 3u (M17): Structural code-to-model bindings for wait-free atomic-bucket
    # `InternedReprCache` (Model 32), OpenSSL 3 eager init + `EVP_MD_fetch`/`EVP_CIPHER_fetch`
    # + lock-free one-shot `EVP_Digest`, zero-cons direct-buffer JSON reader/writer,
    # `symbol<=?`/`keyword<=?` ordering fix, O(1) `static-mux` + `. rest` fix, and
    # `directory-handler` canonical root-prefix traversal confinement.
    elif rel_path == "std/serde/interned.ss":
        if (
            "%SymBucketTable" not in cleaned
            or "%SymNode" not in cleaned
            or "struct-atomic-ref interned-symbolic-repr" not in cleaned
            or "struct-atomic-cas! interned-symbolic-repr" not in cleaned
            or "with-owned-mutex-wait" not in cleaned
            or "do-with-spin-lock" in cleaned
            or "make-symbolic-table" in cleaned
        ):
            errors.append(
                f"src/{rel_path}: `InternedReprCache` must use wait-free `%SymBucketTable`/`%SymNode`, "
                f"atomic `struct-atomic-ref`/`cas!` on `interned-symbolic-repr`, and `with-owned-mutex-wait` "
                f"with zero `do-with-spin-lock`/`make-symbolic-table` (Rule 3u / Model 32)"
            )
    elif rel_path == "std/crypto/libcrypto.ss":
        if (
            "OPENSSL_init_crypto" not in cleaned
            or "EVP_MD_fetch" not in cleaned
            or "EVP_CIPHER_fetch" not in cleaned
            or "ffi_EVP_Digest" not in cleaned
            or "C-initialize" not in cleaned
        ):
            errors.append(
                f"src/{rel_path}: `libcrypto.ss` must bind eager `C-initialize` `OPENSSL_init_crypto`, "
                f"cached `EVP_MD_fetch`/`EVP_CIPHER_fetch` provider handles, and `ffi_EVP_Digest` (Rule 3u)"
            )
        if (
            "ERR_clear_error" not in cleaned
            or "___U8VECTORP" not in cleaned
            or "INT_MAX" not in cleaned
            or "EVP_CIPHER_CTX_init" in cleaned
            or "EVP_CIPHER_CTX_cleanup" in cleaned
        ):
            errors.append(
                f"src/{rel_path}: `libcrypto.ss` must bind `ERR_clear_error`, enforce `___U8VECTORP`/`INT_MAX` "
                f"bounds in OpenSSL C-FFI wrappers, and omit deprecated `EVP_CIPHER_CTX_init`/`cleanup` (Rule 3w)"
            )
        if "unsigned-int64" not in cleaned or "== 1" not in cleaned:
            errors.append(
                f"src/{rel_path}: `libcrypto.ss` must widen scrypt `N`/`r`/`p` parameters to `unsigned-int64` "
                f"and check `== 1` (not truthy `-2`) on `EVP_DigestSign`/`EVP_PKEY_get_raw_*_key` (Rule 3x)"
            )
    elif rel_path == "std/crypto/digest.ss":
        if "digest-bytes" not in cleaned or "EVP_Digest" not in cleaned:
            errors.append(
                f"src/{rel_path}: `digest.ss` must route one-shot digests via lock-free `digest-bytes` / "
                f"`EVP_Digest` without per-call `Digest`/`make-mutex` allocation (Rule 3u)"
            )
    elif rel_path == "std/encoding/json/reader.ss":
        if (
            "make-hash-table-string" not in cleaned
            or "make-hash-table-symbolic" not in cleaned
            or "is-input-buffer-instance?" not in cleaned
            or re.search(r"\(\s*make-hash-table\s*\)", cleaned)
        ):
            errors.append(
                f"src/{rel_path}: JSON reader must use `is-input-buffer-instance?` direct buffer "
                f"fast paths and specialized `make-hash-table-string`/`make-hash-table-symbolic` (Rule 3u)"
            )
    elif rel_path == "std/encoding/json/writer.ss":
        if (
            "is-output-buffer-instance?" not in cleaned
            or "bio-output-reserve!" not in cleaned
            or "write-json-hash" not in cleaned
        ):
            errors.append(
                f"src/{rel_path}: JSON writer must use direct `is-output-buffer-instance?` / "
                f"`bio-output-reserve!` bulk writes and zero-list `write-json-hash` (Rule 3u)"
            )
    elif rel_path == "std/string/symbol.ss":
        if re.search(r"\(\s*defsymbolic\s+(?:symbol<=|keyword<=)\?\s+\S+\s+\S+\s+string=\?\s*\)", cleaned):
            errors.append(
                f"src/{rel_path}: `symbol<=?`/`keyword<=?` must dispatch `string<=?` (not `string=?`; Rule 3u)"
            )
    elif rel_path == "std/net/http/server/mux/static.ss":
        if (
            "make-hash-table-string" not in cleaned
            or not re.search(r"\[\s*file:[^\]]+\.\s+rest\s*\]", cleaned)
            or not re.search(r"\[\s*dir:[^\]]+\.\s+rest\s*\]", cleaned)
        ):
            errors.append(
                f"src/{rel_path}: `static-mux` must bind O(1) `make-hash-table-string` exact dispatch "
                f"and tail `. rest` on `file:`/`dir:` rule clauses (Rule 3u)"
            )
    elif rel_path == "std/net/http/server/handlers/directory.ss":
        if (
            "path-within-root?" not in cleaned
            or "http-resolve-realpath" not in cleaned
            or "subpath-escapes-root?" not in cleaned
            or "string-prefix?" not in cleaned
        ):
            errors.append(
                f"src/{rel_path}: `directory-handler` must enforce canonical `path-within-root?` "
                f"+ `http-resolve-realpath` + `subpath-escapes-root?` `string-prefix?` confinement "
                f"blocking path traversal and symlink escapes (Rule 3u)"
            )
    elif rel_path == "std/net/ssl/libssl.ss":
        if (
            "pthread_once" not in cleaned
            or "OPENSSL_init_ssl" not in cleaned
            or "ffi_ssl_ctx_new_serialized" not in cleaned
            or "SSL_CTX_get_ex_new_index" not in cleaned
            or "ffi_ssl_ctx_free_catrust" not in cleaned
            or "sk_X509_pop_free" not in cleaned
            or "___U8VECTORP" not in cleaned
            or "SSL_CTX_set_app_data" in cleaned
        ):
            errors.append(
                f"src/{rel_path}: `libssl.ss` must bind `pthread_once` `OPENSSL_init_ssl`, "
                f"serialized `ffi_ssl_ctx_new_serialized`, "
                f"refcount-safe `SSL_CTX_get_ex_new_index`/`ffi_ssl_ctx_free_catrust`/`sk_X509_pop_free` "
                f"(no leaky `SSL_CTX_set_app_data`), and `___U8VECTORP` C slice bounds checks (Rule 3v)"
            )
    elif rel_path == "std/encoding/zlib.ss":
        if "___U8VECTORP" not in cleaned or "Z_STREAM_ERROR" not in cleaned:
            errors.append(
                f"src/{rel_path}: `zlib.ss` C FFI must enforce `___U8VECTORP` and slice bounds returning "
                f"`Z_STREAM_ERROR` in `ffi_zlib_inflate`/`ffi_zlib_deflate` (Rule 3v)"
            )
        if "avail_in" not in cleaned or "avail_out" not in cleaned or "Z_STREAM_END" not in cleaned or "eof?" not in cleaned:
            errors.append(
                f"src/{rel_path}: `zlib.ss` must compute byte progress from `avail_in`/`avail_out` "
                f"(preventing 32-bit 4 GiB wrap), track `eof?`, and drain `Z_FINISH` until `Z_STREAM_END` (Rule 3x)"
            )
    elif rel_path == "std/crypto/random.ss":
        if re.search(
            r"\(\s*if\s+\(\s*fx>\s+strength\s+0\s*\)\s*\(\s*with-libcrypto-error\s+random-bytes!\s*\(\s*RAND_bytes\b",
            cleaned,
        ):
            errors.append(
                f"src/{rel_path}: `random-bytes!` must dispatch `strength > 0` to `RAND_priv_bytes` "
                f"(not inverted `RAND_bytes`; Rule 3v)"
            )
    elif rel_path == "std/string/uuid.ss":
        if (
            "struct-atomic-ref" not in cleaned
            or "struct-atomic-cas!" not in cleaned
            or re.search(r"\(\s*set!\s+\(\s*UUID-str\b", cleaned)
            or re.search(r"\(\s*def\s+\(\s*uuid-hash\b[^)]*\)\s*=>\s*:boolean\b", cleaned)
            or ":std/text/pregexp" in cleaned
        ):
            errors.append(
                f"src/{rel_path}: `uuid.ss` must use atomic `struct-atomic-ref`/`struct-atomic-cas!` on "
                f"`UUID-str`, return `:fixnum` from `uuid-hash`, and avoid `:std/text/pregexp` (Rule 3v)"
            )
    elif rel_path == "std/net/url.ss":
        if re.search(
            r"\(\s*pregexp-match\s+(?:url-rx|url-path-rx|ip4-address-rx|dns-host-rx)\b",
            cleaned,
        ):
            errors.append(
                f"src/{rel_path}: `url.ss` must use zero-regex scanners instead of `pregexp-match` on "
                f"hot URL/path/host parsing paths (Rule 3v)"
            )
    elif rel_path == "std/net/address/parser.ss":
        if (
            re.search(r"\(\s*pregexp-match\s+(?:ip4-address-rx|dns-host-rx)\b", cleaned)
            or re.search(r'"ip6 address string: "\s+what\)\s+string\s+irritant', cleaned)
        ):
            errors.append(
                f"src/{rel_path}: `address/parser.ss` must use zero-regex IPv4/DNS parsing and pass `str` "
                f"(not `string` proc) in `fail!` (Rule 3v)"
            )
    elif rel_path == "std/net/uri.ss":
        if "with-output-to-string" in cleaned:
            errors.append(
                f"src/{rel_path}: `uri.ss` must avoid per-call `with-output-to-string` character port "
                f"allocation on `uri-encode`/`form-url-encode` (Rule 3v)"
            )
    elif rel_path == "std/encoding/base64.ss":
        if (
            "macro-make-fifo" in cleaned
            or "fifo->u8vector" in cleaned
            or "fifo->string" in cleaned
            or cleaned.count("raise-bad-argument") < 3
        ):
            errors.append(
                f"src/{rel_path}: `base64.ss` must use direct table-driven single-allocation codec "
                f"(no 2005 FIFO chunks) with slice bounds validation across all substring/subu8vector APIs (Rule 3v)"
            )
    elif rel_path == "gerbil/runtime/util.ss":
        if (
            "__gensym-counter" not in cleaned
            or not re.search(r"\(\s*def\s+\(\s*gensym\b", cleaned)
            or "__atomic-fx-fetch-add! __gensym-counter" not in cleaned
        ):
            errors.append(
                f"src/{rel_path}: `gerbil/runtime/util.ss` must define wait-free atomic `gensym` "
                f"via `__atomic-fx-fetch-add! __gensym-counter` (preventing Gambit non-atomic "
                f"`##gensym-counter` SMP collisions; Rule 3v)"
            )
    # Rule 3w: Milestone 19 DB SMP & FFI safety, WebSocket two-phase close (Model 34),
    # HTTP/chunked teardown & framing, C-struct/Crypto/Date/Format/OS/u8vector bounds,
    # and zero-bignum Base58 / zero-regex SigV4 invariants.
    elif rel_path == "std/db/sqlite.ss":
        if (
            "SQLITE_OPEN_FULLMUTEX" not in cleaned
            or "SQLITE_OPEN_NOMUTEX" not in cleaned
            or "struct-atomic-ref sqlite-query self stmt acquire" not in cleaned
            or not re.search(r"\(\s*defstruct\s+\(?\s*sqlite-statement\b[\s\S]*?\bdriver\b", cleaned)
        ):
            errors.append(
                f"src/{rel_path}: `sqlite.ss` must default to `SQLITE_OPEN_FULLMUTEX` (unless `SQLITE_OPEN_NOMUTEX` "
                f"explicit), retain a strong `driver` slot on `sqlite-statement`, and re-verify "
                f"`(struct-atomic-ref sqlite-query self stmt acquire)` inside `stmt.mx` (Rule 3w)"
            )
    elif rel_path == "std/db/sqlite-driver.ss":
        if (
            "___U8VECTORP" not in cleaned
            or "INT_MAX" not in cleaned
            or "SQLITE_MISUSE" not in cleaned
            or "SQLITE_TOOBIG" not in cleaned
        ):
            errors.append(
                f"src/{rel_path}: `sqlite-driver.ss` must enforce `___U8VECTORP`, `INT_MAX` bounds, "
                f"and `SQLITE_MISUSE`/`SQLITE_TOOBIG` guards in C-FFI wrappers (Rule 3w)"
            )
    elif rel_path == "std/db/connpool.ss":
        if "##table-ref cp.out" not in cleaned:
            errors.append(
                f"src/{rel_path}: `connpool.ss` must verify `##table-ref cp.out` ownership before "
                f"returning/releasing connections (prevents double-put pool corruption; Rule 3w)"
            )
    elif rel_path == "std/db/cache.ss":
        if "(eq? prev stmt)" not in cleaned:
            errors.append(
                f"src/{rel_path}: `cache.ss` must guard `(eq? prev stmt)` when publishing statements "
                f"so double-put and displaced statements cannot leak or close live entries (Rule 3w)"
            )
    elif rel_path == "std/db/postgresql-driver.ss":
        if (
            "defcall-actor (postgresql-current-notice-handler-set!" not in cleaned
            or "(eq? token query-token)" not in cleaned
            or "drain-deferred-close!" not in cleaned
        ):
            errors.append(
                f"src/{rel_path}: `postgresql-driver.ss` must dispatch `postgresql-current-notice-handler-set!` "
                f"via `defcall-actor`, guard `!reset` with `(eq? token query-token)`, and invoke "
                f"`drain-deferred-close!` (Rule 3w)"
            )
    elif rel_path == "std/db/postgresql.ss":
        if (
            "%CatalogSnap" not in cleaned
            or "struct-atomic-set! catalog c snap" not in cleaned
            or "struct-atomic-swap! postgresql-connection" not in cleaned
        ):
            errors.append(
                f"src/{rel_path}: `postgresql.ss` must publish `catalog` via wait-free CoW `%CatalogSnap` "
                f"and claim connection close atomically via `struct-atomic-swap! postgresql-connection` (Rule 3w)"
            )
    elif rel_path == "std/net/websocket/socket.ss":
        top_unsafe = re.search(r"^\(\s*declare\s+\(\s*not\s+safe\s*\)\s*\)", cleaned, re.M)
        pos_sock = cleaned.find("self.sock.close")
        pos_reader = cleaned.find("self.reader.close")
        pos_writer = cleaned.find("self.writer.close")
        if (
            top_unsafe
            or "send-mx" not in cleaned
            or "recv-mx" not in cleaned
            or "struct-atomic-cas! websocket self closed?" not in cleaned
            or "%frame-mask-copy!" not in cleaned
            or "+ws-max-u63+" not in cleaned
            or "(not (fixnum? len))" not in cleaned
            or pos_sock < 0
            or pos_reader < 0
            or pos_writer < 0
            or not (pos_sock < pos_reader < pos_writer)
        ):
            errors.append(
                f"src/{rel_path}: `websocket/socket.ss` must omit top-level `(declare (not safe))`, "
                f"serialize full-duplex I/O with `send-mx`/`recv-mx`, execute two-phase socket-first close "
                f"(`self.sock.close` -> `self.reader.close` -> `self.writer.close`) guarded by atomic CAS, "
                f"use zero-mutation `%frame-mask-copy!`, and reject MSB-set/non-fixnum frame lengths (Rule 3w / Model 34)"
            )
    elif rel_path == "std/net/http/server/server.ss":
        pos_fin = cleaned.find("(finalize-response! response)")
        pos_body = cleaned.find("(ignore-errors (request.body.close))")
        if (
            "response-handler-acted?" not in cleaned
            or pos_fin < 0
            or pos_body < 0
            or pos_fin > pos_body
        ):
            errors.append(
                f"src/{rel_path}: `http/server/server.ss` must call `(finalize-response! response)` BEFORE "
                f"`(ignore-errors (request.body.close))` (prevents premature HTTPS `SSL*` teardown) "
                f"and guard 500 fallback with `response-handler-acted?` (Rule 3w)"
            )
    elif rel_path == "std/net/http/server/request.ss":
        if "%absolute-form-target?" not in cleaned or "!NoTimeout" not in cleaned:
            errors.append(
                f"src/{rel_path}: `http/server/request.ss` must validate RFC 9112 absolute-form targets via "
                f"`%absolute-form-target?` and clear upgraded/proxied socket timeouts to `!NoTimeout` (Rule 3w)"
            )
    elif rel_path == "std/net/http/common/chunked.ss":
        if (
            "(fxmin need" not in cleaned
            or "(fxzero? gits)" not in cleaned
            or "consume-chunk-trailers!" not in cleaned
        ):
            errors.append(
                f"src/{rel_path}: `chunked.ss` must clamp partial-chunk `sub-need` via `(fxmin need ...)`, "
                f"reject empty chunk lines `(fxzero? gits)`, and consume terminal trailers (Rule 3w)"
            )
    elif rel_path == "std/net/http/client/request.ss":
        if '"wss"' not in cleaned:
            errors.append(
                f"src/{rel_path}: `http/client/request.ss` must TLS-upgrade `\"wss\"` alongside `\"https\"` "
                f"in `http-connect` proxy tunneling (Rule 3w)"
            )
    elif rel_path == "std/ffi.ss":
        if "%check-c-struct-buf" not in cleaned:
            errors.append(
                f"src/{rel_path}: `std/ffi.ss` must enforce `%check-c-struct-buf` minimum u8vector size "
                f"validation in `def-C-struct` and `def-C-union` initializers (Rule 3w)"
            )
        if "int64_t" not in cleaned or "embedded NUL" not in cleaned:
            errors.append(
                f"src/{rel_path}: `std/ffi.ss` must widen `___TRAP_ERRNO` to `int64_t` "
                f"and reject embedded NUL bytes in `string->c-string` (Rule 3x)"
            )
    elif rel_path == "std/crypto/error.ss":
        if "ERR_clear_error" not in cleaned:
            errors.append(
                f"src/{rel_path}: `std/crypto/error.ss` must clear stale per-thread OpenSSL error queues "
                f"via `ERR_clear_error` in `with-libcrypto-error` (Rule 3w)"
            )
    elif rel_path == "std/time/date.ss":
        if (
            "ffi_timegm" not in cleaned
            or "___U8VECTORP" not in cleaned
            or "sizeof (struct tm)" not in cleaned
        ):
            errors.append(
                f"src/{rel_path}: `std/time/date.ss` must stack-copy `struct tm` inside `ffi_timegm` "
                f"(preventing SMP in-place `Date` mutation) and validate `___U8VECTORP` + `sizeof (struct tm)` (Rule 3w)"
            )
    elif rel_path == "std/format/writer.ss":
        if "ffi_format_print_float" not in cleaned or "unwind-protect" not in cleaned:
            errors.append(
                f"src/{rel_path}: `std/format/writer.ss` must validate float specs via `ffi_format_print_float` "
                f"and release `buffer-cache` buffers inside `unwind-protect` (Rule 3w)"
            )
    elif rel_path == "std/os/socket.ss":
        if "struct-atomic-cas! SocketDevice" not in cleaned or "___U8VECTORP" not in cleaned:
            errors.append(
                f"src/{rel_path}: `std/os/socket.ss` must atomically publish `remote`/`local` via "
                f"`struct-atomic-cas! SocketDevice` and validate `___U8VECTORP` in C-FFI I/O wrappers (Rule 3w)"
            )
    elif rel_path == "std/vector/u8vector.ss":
        if "GERBIL_U8_SLICE_OK" not in cleaned:
            errors.append(
                f"src/{rel_path}: `std/vector/u8vector.ss` must enforce `GERBIL_U8_SLICE_OK` bounds "
                f"in native endian C-FFI accessors (Rule 3w)"
            )
    elif rel_path == "std/encoding/base58.ss":
        top_unsafe = re.search(r"^\(\s*declare\s+\(\s*not\s+safe\s*\)\s*\)", cleaned, re.M)
        if top_unsafe or "make-u32vector" not in cleaned:
            errors.append(
                f"src/{rel_path}: `std/encoding/base58.ss` must omit top-level `(declare (not safe))` "
                f"and use zero-bignum `make-u32vector` limb arithmetic (Rule 3w)"
            )
    elif rel_path == "std/io/bio/delimited.ss":
        if (
            "__bio-input-buffer-close" in cleaned
            or "__bio-closer-close" not in cleaned
            or "%bio-try-claim-close! delimited-input-buffer" not in cleaned
        ):
            errors.append(
                f"src/{rel_path}: `delimited.ss` must close underlying readers via atomic "
                f"`%bio-try-claim-close! delimited-input-buffer` + `__bio-closer-close` "
                f"(never raw `__bio-input-buffer-close` which bypasses close-claim and SIGSEGVs on re-close; Rule 3w)"
            )
    elif rel_path == "std/net/s3/sigv4.ss":
        if (
            ":std/text/pregexp" in cleaned
            or "%normalize-header-value" not in cleaned
            or "%ascii-downcase" not in cleaned
        ):
            errors.append(
                f"src/{rel_path}: `std/net/s3/sigv4.ss` must omit `:std/text/pregexp` and use zero-regex "
                f"`%normalize-header-value` / `%ascii-downcase` (Rule 3w)"
            )
    # Rule 3x: Milestone 20 SOCKS lifecycle (Model 35), BIO/OS/Kqueue/Signal FFI
    # hardening, Serde bulk u8vector & UTF-8 safety, direct-buffer CSV, and
    # KMP/linear-time string & pregexp invariants.
    elif rel_path == "std/net/socks/client.ss":
        if (
            "socks-recv-exact!" not in cleaned
            or "socks-proxy-claim-socket!" not in cleaned
            or "socks-server-socket" not in cleaned
            or "'accepting" not in cleaned
            or "'accepted" not in cleaned
            or "interface: Closer" not in cleaned
        ):
            errors.append(
                f"src/{rel_path}: `socks/client.ss` must enforce exact `socks-recv-exact!` framing, "
                f"atomic `socks-proxy-claim-socket!`, `Closer` on `socks-proxy`, and two-phase "
                f"`'accepting`/`'accepted` lifecycle on `socks-server-socket` (Rule 3x / Model 35)"
            )
    elif rel_path == "std/net/socks/server.ss":
        if (
            "thread-group-kill!" in cleaned
            or "socks-server-state" not in cleaned
            or "socks-state-register-socket!" not in cleaned
            or "socks-state-unregister-socket!" not in cleaned
            or "socks-proxy-pump" not in cleaned
            or "SHUT_WR" not in cleaned
            or "socks-drain-reader-to-writer!" not in cleaned
            or "socks4-skip-userid!" not in cleaned
        ):
            errors.append(
                f"src/{rel_path}: `socks/server.ss` must replace `thread-group-kill!` with "
                f"`socks-server-state` socket registry (`socks-state-register/unregister-socket!`), "
                f"half-close `SHUT_WR` in `socks-proxy-pump`, `socks-drain-reader-to-writer!`, and "
                f"`socks4-skip-userid!` (Rule 3x / Model 35)"
            )
    elif rel_path == "std/io/bio/input.ss":
        if "(fx= buflen 0)" not in cleaned:
            errors.append(
                f"src/{rel_path}: `__bio-skip-input` must guard `(fx= buflen 0)` empty buffers "
                f"to avoid zero-progress infinite loops (Rule 3x)"
            )
    elif rel_path == "std/os/device.ss":
        if "___U8VECTORP" not in cleaned:
            errors.append(
                f"src/{rel_path}: `std/os/device.ss` `__read`/`__write` C-FFI wrappers must validate "
                f"`___U8VECTORP` and 64-bit slice bounds (Rule 3x)"
            )
    elif rel_path == "std/os/kqueue.ss":
        if (
            "ffi_kevent" not in cleaned
            or "ffi_alloc_kevents" not in cleaned
            or "%check-kevent-index!" not in cleaned
        ):
            errors.append(
                f"src/{rel_path}: `std/os/kqueue.ss` must track capacity via headered `ffi_kevent` / "
                f"`ffi_alloc_kevents` and validate indices with `%check-kevent-index!` (Rule 3x)"
            )
    elif rel_path == "std/os/signal.ss":
        c_frags = extract_c_ffi_fragments(text)
        c_joined = "\n".join(_strip_c_comments_and_strings(f) for _, f in c_frags)
        if "pthread_sigmask" not in c_joined or re.search(r"\bsigprocmask\s*\(", c_joined):
            errors.append(
                f"src/{rel_path}: `std/os/signal.ss` C-FFI must call thread-safe `pthread_sigmask` "
                f"(never process-undefined `sigprocmask(` in multithreaded SMP; Rule 3x)"
            )
    elif rel_path == "std/serde/marshal.ss":
        if "BulkWriteTraits" not in cleaned or "unwind-protect" not in cleaned:
            errors.append(
                f"src/{rel_path}: `serde/marshal.ss` must implement `BulkWriteTraits` bulk u8vector "
                f"serialization and guard writer resources with `unwind-protect` (Rule 3x)"
            )
    elif rel_path == "std/serde/unmarshal.ss":
        if "read-exact-utf8-string" not in cleaned or "max-depth" not in cleaned:
            errors.append(
                f"src/{rel_path}: `serde/unmarshal.ss` must decode strings/symbols/keywords by exact "
                f"byte count via `read-exact-utf8-string` and enforce `max-depth` (Rule 3x)"
            )
    elif rel_path == "std/serde/deserialize.ss":
        if (
            "EqHashTableBuilder" not in cleaned
            or "GenericHashTableBuilder" not in cleaned
            or cleaned.count("GenericHashTableBuilder::") < 6
        ):
            errors.append(
                f"src/{rel_path}: `serde/deserialize.ss` must bind `ObjectBuilder::push!` on all 6 "
                f"non-generic hash-table builder subtypes via `GenericHashTableBuilder::` (Rule 3x)"
            )
    elif rel_path == "std/encoding/csv.ss":
        if "read-csv-record-fast" not in cleaned or "csv-scratch" not in cleaned:
            errors.append(
                f"src/{rel_path}: `encoding/csv.ss` must provide direct-buffer `read-csv-record-fast` "
                f"with reusable `csv-scratch` (Rule 3x)"
            )
    elif rel_path == "std/string/misc.ss":
        if (
            "substring-move!" not in cleaned
            or "(pred c)" not in cleaned
            or "(criterion c)" in cleaned
        ):
            errors.append(
                f"src/{rel_path}: `string/misc.ss` must use KMP `substring-move!` in `string-subst` "
                f"and call `(pred c)` (not `(criterion c)`) in `string-delete`/`string-filter` (Rule 3x)"
            )
    # Rule 3y: Milestone 21 sync/lifecycle (Models 36-37), UCAN broadcast auth fix,
    # zero-kill REPL & process cleanup, safe log rotation/compression, non-deadlocking
    # SSL shutdown, Serde global-var safety & O(N) cycle scan, RBTree invariants,
    # non-ASCII format bounds, and KMP linear-time glob matching.
    elif rel_path == "std/sync/concurrent.ss":
        if "%lfq-seg-try-push-interp!" not in cleaned or "___GC_WRITE_BARRIER" not in cleaned:
            errors.append(
                f"src/{rel_path}: `concurrent.ss` must keep `%lfq-seg-try-push-interp!` uninterruptible "
                f"and clear popped `WSDeque` slots via `___GC_WRITE_BARRIER` (Rule 3y)"
            )
    elif rel_path == "std/ensemble/network/auth.ss":
        if "(not token.group)" not in cleaned:
            errors.append(
                f"src/{rel_path}: `select-auth-candidate` must enforce `(not token.group)` "
                f"(blocking UCAN broadcast-group authorization bypass; Rule 3y)"
            )
    elif rel_path == "std/net/repl.ss":
        if (
            "thread-terminate!" in cleaned
            or "thread-group-kill!" in cleaned
            or "repl-server-state" not in cleaned
            or "repl-state-close-ports!" not in cleaned
            or "__taint-mx" not in cleaned
        ):
            errors.append(
                f"src/{rel_path}: `net/repl.ss` must eliminate `thread-terminate!`/`thread-group-kill!`, "
                f"use `repl-server-state`/`repl-state-close-ports!`, and serialize taint under `__taint-mx` (Rule 3y)"
            )
    elif rel_path == "std/misc/process.ss":
        if "thread-terminate!" in cleaned:
            errors.append(
                f"src/{rel_path}: `misc/process.ss` must not call violent `thread-terminate!` "
                f"(use cooperative port close + join; Rule 3y)"
            )
    elif rel_path == "std/log/compress.ss":
        if "shell-command" in cleaned or "open-process" not in cleaned or "unwind-protect" not in cleaned:
            errors.append(
                f"src/{rel_path}: `log/compress.ss` must replace `shell-command` with direct `open-process` "
                f"and `unwind-protect` reaping (preventing OS command injection; Rule 3y)"
            )
    elif rel_path == "std/log/rotate.ss":
        if (
            "__rotate-seq" not in cleaned
            or "(unless (equal? compressed-file next-file)" not in cleaned
            or "self.thread-box" not in cleaned
            or "unwind-protect" not in cleaned
        ):
            errors.append(
                f"src/{rel_path}: `log/rotate.ss` must serialize lifecycle via `self.mx`/`self.thread-box` + "
                f"`unwind-protect`, guard identity compressor before `delete-file`, and use `__rotate-seq` (Rule 3y / Model 36)"
            )
    elif rel_path == "std/net/ssl/socket.ss":
        if "do-with-read-lock self.lock" not in cleaned or "self.ssl-mx" not in cleaned:
            errors.append(
                f"src/{rel_path}: `ssl/socket.ss` must run nonblocking `SSL_shutdown` under `do-with-read-lock self.lock` "
                f"+ `self.ssl-mx` outside `with-ssl-socket-close` (preventing close deadlock; Rule 3y)"
            )
    elif rel_path in ("std/net/ssl/client.ss", "std/net/ssl/server.ss"):
        if "(when (ssl-socket? raw)" not in cleaned or "sock.ssl-mx" not in cleaned:
            errors.append(
                f"src/{rel_path}: SSL upgrade must reject double-upgrade `(when (ssl-socket? raw)` "
                f"and serialize handshake under `sock.ssl-mx` (Rule 3y)"
            )
    elif rel_path == "std/serde/util.ss":
        if "##global-var?" not in cleaned:
            errors.append(
                f"src/{rel_path}: `serde/util.ss` must guard `##global-var-ref` with `##global-var?` "
                f"(preventing C SIGSEGV on unbound interned symbols; Rule 3y)"
            )
    elif rel_path == "std/serde/scan.ss":
        if "active" not in cleaned:
            errors.append(
                f"src/{rel_path}: `serde/scan.ss` must track `active` O(1) cycle table in `ScanContext` "
                f"(eliminating O(N^2) cycle-scan DoS; Rule 3y)"
            )
    elif rel_path == "std/struct/rbtree.ss":
        if "make-black" not in cleaned:
            errors.append(
                f"src/{rel_path}: `struct/rbtree.ss` must enforce black-root invariant via `make-black` (Rule 3y)"
            )
    elif rel_path == "std/format/ascii.ss":
        if "(fx< __i 128)" not in cleaned:
            errors.append(
                f"src/{rel_path}: `format/ascii.ss` must guard non-ASCII codepoints with `(fx< __i 128)` (Rule 3y)"
            )
    elif rel_path == "std/text/glob.ss":
        if "kmp" not in cleaned:
            errors.append(
                f"src/{rel_path}: `text/glob.ss` must use linear-time KMP literal-segment matching (Rule 3y)"
            )

    if not allow_condvar_authority:
        for m in RAW_CONDVAR_PRIM_RE.finditer(cleaned):
            ln = cleaned.count("\n", 0, m.start()) + 1
            errors.append(
                f"src/{rel_path}:L{ln}: forbidden direct `{m.group(0)}` outside single-authority modules "
                f"(use `__runtime-cv-*!` in `gerbil/runtime/util.ss` or `%cv-*!` in `:std/sync/mutex-guard`)"
            )

    # Rule 3m: C-FFI MT-safety, zero-UB, zero-leak, and OS ABI bounds checks
    # scanned directly on C string literals and `#<<END-C` heredocs (zero Scheme false positives).
    if FFI_MARKER_RE.search(cleaned):
        c_frags = extract_c_ffi_fragments(text)
        has_x509_d2i = False
        has_x509_free = False
        for frag_ln, frag in c_frags:
            c_clean = _strip_c_comments_and_strings(frag)
            # Note: single-token C-lambda target strings like `"strerror"` contain no nested quotes,
            # so inspect `frag` directly for exact `"strerror"` and `c_clean` for C statements.
            if re.match(r"^\s*strerror\s*$", frag):
                errors.append(
                    f"src/{rel_path}:L{frag_ln}: forbidden MT-unsafe libc FFI `\"strerror\"` "
                    f"(use thread-safe `strerror_r` wrapper; Rule 3m)"
                )
            for m in FFI_MT_UNSAFE_C_RE.finditer(c_clean):
                if m.group(0).strip() == "strerror":
                    continue
                ln = frag_ln + c_clean.count("\n", 0, m.start())
                errors.append(
                    f"src/{rel_path}:L{ln}: forbidden MT-unsafe libc FFI `{m.group(0).strip()}` "
                    f"(use thread-safe `_r` / `getaddrinfo` / `inet_ntop` equivalent; Rule 3m)"
                )
            for m in FFI_UNALIGNED_CAST_RE.finditer(c_clean):
                ln = frag_ln + c_clean.count("\n", 0, m.start())
                errors.append(
                    f"src/{rel_path}:L{ln}: forbidden unaligned/strict-aliasing pointer deref `{m.group(0).strip()}` "
                    f"(use `memcpy` with `sizeof(...)`; Rule 3m)"
                )
            for m in FFI_STRPTIME_U8DATA_RE.finditer(c_clean):
                ln = frag_ln + c_clean.count("\n", 0, m.start())
                errors.append(
                    f"src/{rel_path}:L{ln}: forbidden non-NUL-terminated `U8_DATA` passed to `strptime` "
                    f"(pass NUL-terminated `UTF-8-string`; Rule 3m)"
                )
            if FFI_X509_SAN_D2I_RE.search(c_clean):
                has_x509_d2i = True
            if FFI_X509_SAN_FREE_RE.search(c_clean):
                has_x509_free = True
        if has_x509_d2i and not has_x509_free:
            errors.append(
                f"src/{rel_path}: `X509_get_ext_d2i` without `GENERAL_NAMES_free` (Rule 3m memory-leak gate)"
            )

    if rel_path == "std/io/socket/sockaddr.ss":
        for m in SOCKADDR_HARDCODED_108_RE.finditer(cleaned):
            ln = cleaned.count("\n", 0, m.start()) + 1
            errors.append(
                f"src/{rel_path}:L{ln}: hardcoded AF_UNIX sun_path size `108` "
                f"(query OS ABI `(sockaddr_un-path-max)` instead; Rule 3m)"
            )

    return errors


def check_source_invariants(src_root: Path) -> tuple[int, list[str]]:
    """Scan all `src/gerbil/{core,runtime,compiler}/*.ss` and `src/std/**/*.ss` for Rules 3k/3m/3o/3p/3q (zero exclusions)."""
    errors: list[str] = []
    scanned = 0
    roots = [
        src_root / "gerbil" / "core",
        src_root / "gerbil" / "runtime",
        src_root / "gerbil" / "compiler",
        src_root / "std",
    ]
    for root in roots:
        if not root.is_dir():
            continue
        for ss_path in sorted(root.rglob("*.ss")):
            rel = ss_path.relative_to(src_root).as_posix()
            if ss_path.name.endswith("-test.ss"):
                continue
            scanned += 1
            text = ss_path.read_text(encoding="utf-8", errors="replace")
            errors.extend(check_source_file(rel, text))
    builtin_ssxi = src_root / "gerbil" / "builtin.ssxi.ss"
    if builtin_ssxi.is_file():
        scanned += 1
        bclean = strip_scheme_comments(builtin_ssxi.read_text(encoding="utf-8", errors="replace"))
        if re.search(r"\(\s*gensym\s+(?:\[[^\]]*unchecked:|\([^)]*\)[^)]*unchecked:)", bclean, re.S):
            errors.append(
                "src/gerbil/builtin.ssxi.ss: `gensym` must NOT declare `unchecked:` "
                "(would lower to Gambit's non-atomic `##gensym` under SMP; Rule 3v)"
            )
    pregexp_scm = src_root / "std" / "text" / "pregexp" / "pregexp.scm"
    if pregexp_scm.is_file():
        scanned += 1
        pclean = strip_scheme_comments(pregexp_scm.read_text(encoding="utf-8", errors="replace"))
        if (
            "pregexp-join-reverse" not in pclean
            or "(= m-i m-n)" not in pclean
            or "pregexp-match-positions-from" not in pclean
            or "(if (string? pat) (pregexp pat) pat)" not in pclean
        ):
            errors.append(
                "src/std/text/pregexp/pregexp.scm: `pregexp-replace*`/`pregexp-replace-aux` must use "
                "O(N) `pregexp-join-reverse` with zero-length advance `(= m-i m-n)` and `pregexp-match-positions-from` "
                "preserving `^` anchor, and `pregexp-split` must hoist `(if (string? pat) (pregexp pat) pat)` (Rule 3x)"
            )
    return scanned, errors


TYPED_DEF_NOT_INTR_RE = re.compile(
    r"\(\s*def\s+\(([^\s()]+)([^)]*(?:\([^)]*\)[^)]*)*)\)(?:\s*=>\s*\S+)?\s*"
    r"\(\s*declare\s+(?:[^()]|\([^()]*\))*\(\s*not\s+interrupts-enabled\s*\)",
    re.S,
)


def _gambit_mangle(sym: str) -> str:
    return "".join(
        ch if ch.isalnum() else ("__" if ch == "_" else f"_{ord(ch):02x}_")
        for ch in sym
    )


def check_typed_def_not_intr_wrappers(
    src_root: Path, poll_map: dict[str, bool]
) -> list[str]:
    """Rule 3p: every typed `(def (f (x :- T)) (declare ... (not interrupts-enabled)) ...)`
    across all non-test sources must compile with 0 `___POLL(` in BOTH its inner `__f`
    body AND its generated outer `f` wrapper (verifies `gerbil/core/contract.ss` propagation).
    """
    errors: list[str] = []
    roots = [
        src_root / "gerbil" / "runtime",
        src_root / "gerbil" / "compiler",
        src_root / "std",
    ]
    for root in roots:
        if not root.is_dir():
            continue
        for ss_path in sorted(root.rglob("*.ss")):
            if ss_path.name.endswith("-test.ss"):
                continue
            rel = ss_path.relative_to(src_root).as_posix()
            text = ss_path.read_text(encoding="utf-8", errors="replace")
            if "interrupts-enabled" not in text:
                continue
            cleaned = strip_scheme_comments(text)
            ns_none = bool(re.search(r"^\s*namespace:\s*#f\b", cleaned, re.M))
            mod_id = rel[:-3]
            for m in TYPED_DEF_NOT_INTR_RE.finditer(cleaned):
                name, args = m.group(1), m.group(2)
                if not any(tok in args for tok in (":-", " : ", " :?", " ::-")):
                    continue
                if ns_none:
                    outer = "___H_" + _gambit_mangle(name)
                    inner = "___H_" + _gambit_mangle("__" + name)
                else:
                    outer = "___H_" + _gambit_mangle(mod_id + "#" + name)
                    inner = "___H_" + _gambit_mangle(mod_id + "#__" + name)
                if outer in poll_map and poll_map[outer]:
                    errors.append(
                        f"src/{rel}::{name} ({outer}): ___POLL found in typed-def outer wrapper "
                        f"despite `(declare (not interrupts-enabled))` (Rule 3p)"
                    )
                if inner in poll_map and poll_map[inner]:
                    errors.append(
                        f"src/{rel}::{name} ({inner}): ___POLL found in typed-def inner body "
                        f"despite `(declare (not interrupts-enabled))` (Rule 3p)"
                    )
    return errors


def _strip_c_comments_and_strings(text: str) -> str:
    """Replace C comments and string/char literals with spaces, preserving newlines."""
    out: list[str] = []
    i = 0
    n = len(text)
    while i < n:
        ch = text[i]
        if ch == "/" and i + 1 < n and text[i + 1] == "/":
            while i < n and text[i] != "\n":
                out.append(" ")
                i += 1
        elif ch == "/" and i + 1 < n and text[i + 1] == "*":
            out.append("  ")
            i += 2
            while i < n:
                if text[i] == "*" and i + 1 < n and text[i + 1] == "/":
                    out.append("  ")
                    i += 2
                    break
                out.append("\n" if text[i] == "\n" else " ")
                i += 1
        elif ch in ('"', "'"):
            quote = ch
            out.append(" ")
            i += 1
            while i < n:
                c = text[i]
                if c == "\\" and i + 1 < n:
                    out.append(" ")
                    out.append("\n" if text[i + 1] == "\n" else " ")
                    i += 2
                    continue
                out.append("\n" if c == "\n" else " ")
                i += 1
                if c == quote:
                    break
        else:
            out.append(ch)
            i += 1
    return "".join(out)


def _extract_c_func_body(text: str, func_name: str) -> str | None:
    """Extract the brace-delimited body of a C function definition by name.

    Handles both ANSI C prototypes (`ret fn(...) {`) and Gambit K&R `___P(...)` /
    `___EXP_FUNC(ret, fn) ___P(...) {` definitions.
    """
    cleaned = _strip_c_comments_and_strings(text)
    pat = re.compile(rf"(?:^|\n)[^\n;{{}}]*\b{re.escape(func_name)}\b", re.MULTILINE)
    n = len(cleaned)
    for m in pat.finditer(cleaned):
        i = m.end()
        # Skip optional closing `)` from `___EXP_FUNC(void, fn)`
        while i < n and cleaned[i] in " \t\r\n)":
            i += 1
        # Skip optional `___P` macro token before parameter list
        if cleaned.startswith("___P", i):
            i += 4
            while i < n and cleaned[i] in " \t\r\n":
                i += 1
        if i >= n or cleaned[i] != "(":
            continue
        # Skip balanced parameter list `(...)`
        pdepth = 1
        i += 1
        while i < n and pdepth > 0:
            if cleaned[i] == "(":
                pdepth += 1
            elif cleaned[i] == ")":
                pdepth -= 1
            i += 1
        while i < n and cleaned[i] in " \t\r\n":
            i += 1
        if i >= n or cleaned[i] != "{":
            continue
        depth = 1
        body_start = i + 1
        i = body_start
        while i < n and depth > 0:
            if cleaned[i] == "{":
                depth += 1
            elif cleaned[i] == "}":
                depth -= 1
            i += 1
        if depth == 0:
            return cleaned[body_start : i - 1]
    return None


def check_gambit_mem_invariants(src_root: Path) -> tuple[int, list[str]]:
    """Rule 3l: structural code-to-model binding for Gambit's C GC invariants
    (Models 20 & 21: local_nursery_still_escape & smp_stack_parked_migration).

    Verifies directly against `src/gambit/lib/_mem/` when present:
      1. `set_heap_msection` in `heap-sections.inc` is the centralized choke
         point that latches `local_still_escaped_` on non-empty/still switches
         and clears `local_young_escaped_` plus all write-barrier bypass caches
         (`wb_last_card_lo_`, `wb_young_lo_`, `wb_young_span_`).
      2. No other runtime section-switch routine in `lib/_mem/` writes directly
         to `heap_msection =` (outside `set_heap_msection` and init/reset
         allowlisted functions).
      3. `___store_global` in `global-bindings.inc` latches BOTH
         `local_young_escaped_` and `local_still_escaped_`.
      4. `rest_chain_frame_refused` in `heap-sections.inc` admits frozen
         same-VM `STACK_PARKED` sections (`STACK_PARKED` + `___VMSTATE_FROM_PSTATE`)
         while preserving strict `claim->stack_owner!=ps` refusal for active
         and cross-VM sections.
    """
    mem_dir = src_root / "gambit" / "lib" / "_mem"
    if not mem_dir.is_dir():
        return 0, []

    errors: list[str] = []
    scanned = 0

    hs_path = mem_dir / "heap-sections.inc"
    if hs_path.is_file():
        scanned += 1
        hs_text = hs_path.read_text(encoding="utf-8", errors="replace")
        body = _extract_c_func_body(hs_text, "set_heap_msection")
        if body is None:
            errors.append("gambit/lib/_mem/heap-sections.inc: missing `set_heap_msection` definition (Rule 3l)")
        else:
            for req in (
                "local_still_escaped_",
                "local_young_escaped_",
                "wb_last_card_lo_",
                "wb_young_lo_",
                "wb_young_span_",
            ):
                if req not in body:
                    errors.append(
                        f"gambit/lib/_mem/heap-sections.inc:set_heap_msection: missing `{req}` "
                        f"escape/WB-cache invariant enforcement (Rule 3l / Model 20)"
                    )

        rcf_body = _extract_c_func_body(hs_text, "rest_chain_frame_refused")
        if rcf_body is None:
            errors.append("gambit/lib/_mem/heap-sections.inc: missing `rest_chain_frame_refused` definition (Rule 3l)")
        else:
            if "STACK_PARKED" not in rcf_body:
                errors.append(
                    "gambit/lib/_mem/heap-sections.inc:rest_chain_frame_refused: missing `STACK_PARKED` "
                    "cross-processor admission check (Rule 3l / Model 21)"
                )
            if "___VMSTATE_FROM_PSTATE" not in rcf_body:
                errors.append(
                    "gambit/lib/_mem/heap-sections.inc:rest_chain_frame_refused: missing `___VMSTATE_FROM_PSTATE` "
                    "same-VM isolation check (Rule 3l / Model 21)"
                )

    gb_path = mem_dir / "global-bindings.inc"
    if gb_path.is_file():
        scanned += 1
        gb_text = gb_path.read_text(encoding="utf-8", errors="replace")
        sg_body = _extract_c_func_body(gb_text, "___store_global")
        if sg_body is None:
            errors.append("gambit/lib/_mem/global-bindings.inc: missing `___store_global` definition (Rule 3l)")
        else:
            if "local_young_escaped_" not in sg_body or "local_still_escaped_" not in sg_body:
                errors.append(
                    "gambit/lib/_mem/global-bindings.inc:___store_global: must latch both "
                    "`local_young_escaped_` and `local_still_escaped_` on allocated global store (Rule 3l / Model 20)"
                )

    # Single choke-point check: outside set_heap_msection and init/cleanup zeroing
    # (`heap_msection = 0`), no file in lib/_mem/ may directly assign a non-null
    # msection to `heap_msection =`.
    # Universal escape-flag monotonicity check (Model 20 `escapeMonotonicity`):
    # every `local_young_escaped_ = 1` in `lib/_mem/*.inc` must pair with
    # `local_still_escaped_` (either guarded by `local_still_escaped_ != 0` or
    # latching `local_still_escaped_ = 1`).
    direct_assign_re = re.compile(r"\bheap_msection\s*(?<![=!<>])=(?!=)\s*([^;]+);")
    young_esc_re = re.compile(r"\blocal_young_escaped_\s*=\s*1\s*;")
    for inc_path in sorted(mem_dir.glob("*.inc")):
        if inc_path.name in ("heap-sections.inc", "global-bindings.inc"):
            text = inc_path.read_text(encoding="utf-8", errors="replace")
        else:
            scanned += 1
            text = inc_path.read_text(encoding="utf-8", errors="replace")
        cleaned_inc = _strip_c_comments_and_strings(text)
        hs_set_body = _extract_c_func_body(text, "set_heap_msection") if inc_path.name == "heap-sections.inc" else None
        for m in direct_assign_re.finditer(cleaned_inc):
            rhs = m.group(1).strip()
            if rhs in ("0", "NULL"):
                continue
            if hs_set_body is not None and m.group(0) in hs_set_body:
                continue
            line_no = cleaned_inc.count("\n", 0, m.start()) + 1
            errors.append(
                f"gambit/lib/_mem/{inc_path.name}:{line_no}: direct non-null `{m.group(0).strip()}` "
                f"bypasses `set_heap_msection` escape-invariant choke point (Rule 3l / Model 20)"
            )
        lines = cleaned_inc.splitlines()
        for idx, line in enumerate(lines):
            if young_esc_re.search(line):
                prev_win = "\n".join(lines[max(0, idx - 10) : idx])
                next_win = "\n".join(lines[idx : min(len(lines), idx + 4)])
                if "local_still_escaped_" not in prev_win and "local_still_escaped_" not in next_win:
                    errors.append(
                        f"gambit/lib/_mem/{inc_path.name}:{idx + 1}: sets `local_young_escaped_ = 1` "
                        f"without latching or checking `local_still_escaped_` (Rule 3l / Model 20)"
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
            poll_map[m.group(1)] = has_poll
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
        if path.name in ("gerbil__runtime__util.c", "gerbil__compiler__base.c"):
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

        # Rule 3f/3h/3j (Universal Repo-Wide SMP Condvar & Mutex Gate): EVERY
        # compiled runtime, compiler, and stdlib module (outside the two
        # single-authority Pillar 2 modules and `gerbil__runtime__hash.c`
        # module-init `Locker::` method bindings) must NEVER call bare Gambit
        # `mutex-lock!`, `mutex-unlock!`, `condition-variable-signal!`, or
        # `condition-variable-broadcast!` under SMP.
        is_hash_locker_init = (
            path.name == "gerbil__runtime__hash.c"
            and proc_name == "___H_gerbil_2f_runtime_2f_hash_23_"
        )
        if path.name not in BARE_SYNC_AUTHORITY_FILES and not is_hash_locker_init:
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

        # Rule 3n: ObjectCache (`std__cache.c`) and 128B-padded BufferCache
        # (`std__io__bio__cache.c`) locked critical-section helpers must be 100%
        # ___POLL-free so async `##thread-intr!` cannot leak shard/cache spinlocks
        # or leave half-updated stack/top invariants (Model 26).
        if path.name == "std__cache.c" and any(
            proc_name.endswith(s)
            for s in (
                "_25_object_2d_cache_2d_flush_2d_locked_21_",
                "_25_object_2d_cache_2d_pop_2d_locked_21_",
                "_25_object_2d_cache_2d_push_2d_locked_21_",
            )
        ):
            if POLL_RE.search(body):
                errors.append(
                    f"{path.name}:{proc_name}: ___POLL found in ObjectCache locked helper (Rule 3n / Model 26)"
                )

        if path.name == "std__io__bio__cache.c" and any(
            proc_name.endswith(s)
            for s in (
                "_25_buffer_2d_shard_2d_try_2d_pop_2d_locked_21_",
                "_25_buffer_2d_shard_2d_push_2d_locked_21_",
                "_25_buffer_2d_shard_2d_flush_2d_locked_21_",
            )
        ):
            if POLL_RE.search(body):
                errors.append(
                    f"{path.name}:{proc_name}: ___POLL found in BufferCache shard locked helper (Rule 3n / Model 26)"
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
        if bundle.is_file():
            bundle_mtime = bundle.stat().st_mtime
            stale_bundle: list[str] = []
            for dp, _, files in os.walk(std_root):
                for fname in files:
                    if fname.endswith(".scm"):
                        scm = os.path.join(dp, fname)
                        if os.path.getmtime(scm) > bundle_mtime + 0.5:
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
    default_gerbil_root = (
        Path(__file__).resolve().parents[3] / ".data" / "worktrees" / "gerbil-smp"
    )
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument(
        "--build-lib",
        type=Path,
        default=default_gerbil_root / "build" / "lib",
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
    gambit_mem_scanned = 0
    if src_root is not None and src_root.is_dir():
        src_scanned, src_errors = check_source_invariants(src_root)
        errors.extend(src_errors)
        if poll_map:
            errors.extend(check_typed_def_not_intr_wrappers(src_root, poll_map))
        gambit_mem_scanned, gambit_errors = check_gambit_mem_invariants(src_root)
        errors.extend(gambit_errors)

    if errors:
        print(f"SMP STATIC INVARIANT CHECK FAILED ({len(errors)} violation(s)):")
        for err in errors:
            print(f"  - {err}")
        return 1

    print(
        f"SMP STATIC INVARIANTS OK "
        f"(scanned={len(target_files)} static C files, primitive_lock_files={lock_procs_files}, "
        f"indexed_procs={len(poll_map)}, src_files={src_scanned}, "
        f"gambit_mem_files={gambit_mem_scanned}, violations=0)"
    )
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
