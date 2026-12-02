#!/usr/bin/env python3
"""Parameterized Quint/TLC verifier, oversubscribed simulation, & static-C gate for Gerbil SMP.

Zero hardcoded host core counts and zero custom environment variables:
concurrency scale is derived directly from Gerbil's official `GERBIL_BUILD_CORES`
environment variable (falling back to `os.cpu_count()`), with a guaranteed 4-core
CI floor (`ci4`):

  1. Layer 1 (Compile-time static C gate self-tests):
     - Synthetic Bug A: checked `___DIRECTSTRUCTURE*` inside `___PRIMITIVELOCK` rejected.
     - Synthetic Anon-Mutex Interrupt Escape: calling a `___POLL`-bearing procedure while
       holding an anonymous mutex (`not-owned`) rejected.
     - Synthetic Forbidden Anonymous Mutex across all `std__*.c` (including `std/actor`) rejected.
     - Synthetic Missing SpinLock STW-GC Safepoint (`%spin-lock-slow!` omitting `%spin-safepoint!`) rejected.
     - Synthetic Missing Runtime Inline-Lock STW-GC Safepoint (`__inline-lock-slow!` omitting `__inline-safepoint!`) rejected.
     - Synthetic Bare HTTP Server Mutex (`mutex-lock!` in `std__net__http__server__server.c`) rejected.
     - Synthetic Unlocked Socket Wait-IO (`device-wait-input!` in `std__io__socket__basic.c`) rejected.
     - Synthetic Bare Compile Executor Mutex (`mutex-lock!` in `gerbil__compiler__base.c`) rejected.
     - Synthetic Lock-Scope Handler `with-catch` (`__with-catch` + `##thread-end-with-uncaught-exception!` in `gerbil__runtime__thread.c`) rejected.
     - Synthetic Bare Runtime Loader Wait/Broadcast (`mutex-unlock!` / `condition-variable-broadcast!` in `gerbil__runtime__loader.c`) rejected.
     - Synthetic Rule 3d Runtime Condvar Helper `___POLL` (`__runtime-cv-wait!` in `gerbil__runtime__util.c`) rejected.
     - Synthetic Rule 3k Raw Struct-Slot Atomic (`__atomic-struct-ref` in stdlib) rejected.
     - Synthetic Rule 3k Numeric Fence Order (`__atomic-fence! 4`) rejected.
     - Synthetic Rule 3k Direct Condvar Primitive (`##condvar-signal-no-reschedule!` outside `util.ss`/`mutex-guard.ss`) rejected.
     - Synthetic Rule 3l Gambit `set_heap_msection` omitting `local_still_escaped_` rejected.
     - Synthetic Rule 3l Gambit direct non-null `heap_msection =` bypassing `set_heap_msection` rejected.
     - Synthetic Rule 3l Gambit `rest_chain_frame_refused` omitting `STACK_PARKED` rejected.
     - Synthetic Rule 3l Gambit `local_young_escaped_ = 1` without `local_still_escaped_` latch rejected.
     - Synthetic Universal Bare-Mutex Ban (`mutex-lock!` in `std__control__prompt.c` / `std__ensemble__network__connection.c`) rejected.
     - Synthetic Rule 3m MT-Unsafe `strerror(` in C-FFI source rejected.
     - Synthetic Rule 3m C23 unaligned `*(uint64_t*)(U8_DATA(...))` deref rejected.
     - Synthetic Rule 3m `X509_get_ext_d2i(` without `GENERAL_NAMES_free(` rejected.
     - Synthetic Rule 3m hardcoded AF_UNIX `108` in `std/io/socket/sockaddr.ss` rejected.
     - Synthetic Rule 3k raw `__atomic-struct-cas!` in stdlib (regression test for `!` boundary) rejected.
     - Synthetic Rule 3k raw numeric Scheme memory order in `__atomic-slot-load` rejected.
     - Synthetic Rule 3k raw numeric C memory order in `___atomic_word_load` rejected.
     - Synthetic Rule 3n `___POLL` inside `%buffer-shard-push-locked!` rejected.
     - Synthetic Rule 3o in-place `(set-cdr! subclasses ...)` in `gerbil/runtime/mop.ss` rejected.
     - Synthetic Rule 3o non-atomic `(&class-type-interface ...)` in `gerbil/runtime/interface.ss` rejected.

  2. Layer 2a (4-core CI floor -- `ci4`):
     Instantiates all 26 `const`-parameterized Quint models at the 4-core minimum,
     exhaustively proves positive `safe` + weakFair `progress` in TLC, and falsifies
     all 97 fault-injected Quint negative controls (126 total controls incl. 29 static):
       - `nursery_tgroup_teardown.qnt`           (4 scopes, 4 negative controls)
       - `connpool_parallel_connect.qnt`         (6 workers, cap=2, 4 negative controls)
       - `channel_dekker_wakeup.qnt`             (2P+2C, cap=2, 3 negative controls)
       - `rwlock_striped_abort.qnt`              (2R+2W, 6 negative controls)
       - `completion_dekker_abandon.qnt`         (3W+2P, 2 negative controls)
       - `semaphore_dekker_relay.qnt`            (4W, permits=2, 3 negative controls)
       - `actor_mailbox_owned.qnt`               (4 senders + 1 receiver, 3 negative controls)
       - `spinlock_stwgc_abort.qnt`              (4 workers + STW-GC, 3 negative controls)
       - `runtime_with_lock_abort.qnt`           (4 workers, 3 negative controls)
       - `runtime_loader_once.qnt`               (4 loaders, 3 negative controls)
       - `socket_close_wait_io.qnt`              (3W+2C, 4 negative controls)
       - `httpd_lifecycle_abort.qnt`             (3C+2S, 4 negative controls)
       - `compile_executor_pool.qnt`             (3W+3J, 4 negative controls)
       - `ffi_handle_lifetime.qnt`               (3U+2C, 4 negative controls)
       - `statement_cache_pool.qnt`              (3W+2C, 4 negative controls)
       - `repl_server_lifecycle.qnt`             (3C+2S, 4 negative controls)
       - `atomic_slot_ownership.qnt`             (3R+2C, 4 negative controls)
       - `unified_condvar_wait_protocol.qnt`     (3W+2S, 4 negative controls)
       - `native_resource_upgrade_lifecycle.qnt` (1O+2C, 4 negative controls)
       - `local_nursery_still_escape.qnt`        (2S+2Y, 4 negative controls)
       - `smp_stack_parked_migration.qnt`        (4P/2VM, 3 negative controls)
       - `ensemble_wait_relock_lifecycle.qnt`    (3W, 4 negative controls)
       - `signal_selfpipe_dispatch.qnt`          (3S, 4 negative controls)
       - `file_device_close_aba.qnt`             (3W+2C, 4 negative controls)
       - `mop_class_cache_publication.qnt`       (3R+2W, 4 negative controls)
       - `buffer_shard_cache_lifecycle.qnt`      (4W, cap=2, 4 negative controls)

  3. Layer 2b (Host-scaled exhaustive TLC -- `host`, whenever `cores > 4`):
     Instantiates all 26 `const`-parameterized Quint models at host concurrency
     (bounded cleanly at polynomial TLC ceilings so 32+ core servers stay fast).

  4. Layer 2c (2x oversubscribed deep multi-seed simulation -- `quint run`):
     Instantiates all 26 `const`-parameterized models at `2 * cores` concurrency
     (4-core CI -> 8, 12-core -> 24, 32-core -> 64) and runs 10,000 deep traces
     per model across 4 deterministic seed shards (260,000 traces total).
"""

from __future__ import annotations

import argparse
import concurrent.futures
import os
import re
import shutil
import socket
import subprocess
import sys
import tempfile
import time
from dataclasses import dataclass
from pathlib import Path

SCRIPT_DIR = Path(__file__).resolve().parent
MODELS_DIR = SCRIPT_DIR / "models"
STATIC_CHECK = SCRIPT_DIR / "check-smp-static-invariants.py"
QUINT = shutil.which("quint") or "/opt/homebrew/bin/quint"


@dataclass(frozen=True)
class ModelParams:
    label: str
    nursery_peers: int
    connpool_workers: int
    connpool_cap: int
    channel_prods: int
    channel_conss: int
    channel_cap: int
    rwlock_readers: int
    rwlock_writers: int
    compl_waiters: int
    compl_posters: int
    sem_workers: int
    sem_permits: int
    mailbox_senders: int
    spinlock_workers: int
    withlock_workers: int
    loader_workers: int
    sock_io_workers: int
    sock_closers: int
    httpd_conns: int
    httpd_stoppers: int
    comp_workers: int
    comp_jobs: int
    ffi_users: int
    ffi_closers: int
    stmt_workers: int
    stmt_closers: int
    repl_clients: int
    repl_stoppers: int
    atomic_readers: int
    atomic_closers: int
    condvar_waiters: int
    condvar_signalers: int
    upgrade_closers: int
    local_nursery_sections: int
    local_nursery_stills: int
    stack_mig_procs: int
    ensemble_workers: int
    signal_count: int
    file_io_workers: int
    file_io_closers: int
    mop_readers: int
    mop_writers: int
    bshard_workers: int
    bshard_cap: int
    locked_ht_readers: int
    locked_ht_writers: int
    wg_workers: int
    wg_tasks: int
    rt_globals_threads: int
    atom_writers: int
    atom_managers: int
    cow_fcache_readers: int
    cow_fcache_updates: int


def detect_cores(cli_cores: int | None) -> int:
    if cli_cores is not None and cli_cores > 0:
        return max(4, cli_cores)
    env_val = os.environ.get("GERBIL_BUILD_CORES", "").strip()
    if env_val.isdigit() and int(env_val) > 0:
        return max(4, int(env_val))
    return max(4, os.cpu_count() or 4)


def params_for_ci4() -> ModelParams:
    return ModelParams(
        label="ci4(4c)",
        nursery_peers=3,       # 1 Probe + 3 Peers = 4 concurrent scopes
        connpool_workers=6,    # 6 contending workers on cap=2 (up to 4 parked waiters)
        connpool_cap=2,
        channel_prods=2,       # 2P + 2C = 4 threads on cap=2 ring
        channel_conss=2,
        channel_cap=2,
        rwlock_readers=2,      # 2R + 2W = 4 threads (covers multi-writer abort forward!)
        rwlock_writers=2,
        compl_waiters=3,       # 3 waiters + 2 racing posters/abandoners
        compl_posters=2,
        sem_workers=4,         # 4 workers competing for 2 permits
        sem_permits=2,
        mailbox_senders=4,     # 4 senders + 1 owned-mx receiver
        spinlock_workers=4,    # 4 workers competing under STW-GC + async abort
        withlock_workers=4,    # 4 workers competing on runtime with-lock under async abort
        loader_workers=4,      # 4 concurrent module loaders racing on single-flight state
        sock_io_workers=3,     # 3 I/O waiters + 2 concurrent closers/half-closers
        sock_closers=2,
        httpd_conns=3,         # 3 connections + 2 stoppers (covers abort-in-drain + retry!)
        httpd_stoppers=2,
        comp_workers=3,        # 3 compile workers + 3 DAG jobs (1 root + 2 dependents)
        comp_jobs=3,
        ffi_users=3,           # 3 concurrent FFI users + 2 concurrent closers / GC will
        ffi_closers=2,
        stmt_workers=3,        # 3 concurrent StatementCache borrowers + 2 closers
        stmt_closers=2,
        repl_clients=3,        # 3 concurrent REPL/SOCKS clients + 2 stoppers
        repl_stoppers=2,
        atomic_readers=3,      # 3 concurrent readers + 2 concurrent closers (Pillar 1)
        atomic_closers=2,
        condvar_waiters=3,     # 3 waiters + 2 signalers (Pillar 2)
        condvar_signalers=2,
        upgrade_closers=3,     # 1 staged owner + 3 concurrent closers (M9 lifecycle)
        local_nursery_sections=2,  # 2 young msections + 2 young still objects (Model 20)
        local_nursery_stills=2,
        stack_mig_procs=4,     # 4 processors across 2 VMs (Model 21)
        ensemble_workers=3,    # 3 workers on owned-mx wait/relock + nested locks (Model 22)
        signal_count=3,        # 3 async POSIX signals + self-pipe coalescing (Model 23)
        file_io_workers=3,     # 3 concurrent FileIO workers + 2 closers / FD-reuse (Model 24)
        file_io_closers=2,
        mop_readers=3,         # 3 MOP readers + 2 writers on properties/methods/seal/interface (Model 25)
        mop_writers=2,
        bshard_workers=4,      # 4 workers on 256B BufferShard cap=2 + STW-GC (Model 26)
        bshard_cap=2,
        locked_ht_readers=3,   # 3 readers + 2 writers on scoped LockedHashTable under abort (Model 27)
        locked_ht_writers=2,
        wg_workers=3,          # 3 workers + 3 tasks on zero-RMW WG + async abort relay (Model 28)
        wg_tasks=3,
        rt_globals_threads=4,  # 4 threads on DCLP once-init + CoW __core + atomic hook (Model 29)
        atom_writers=3,        # 3 writers + 3 managers on Atom fast->managed promotion (Model 30)
        atom_managers=3,
        cow_fcache_readers=3,  # 3 HTTP readers + 2 disk updates/deletes on CoW file cache (Model 31)
        cow_fcache_updates=2,
    )


def params_for_host_tlc(cores: int) -> ModelParams:
    nursery_scopes = min(cores, 16)
    cp_workers = min(cores, 16)
    cp_cap = max(2, min(4, cp_workers // 3))
    ch_threads = min(cores, 12)
    ch_half = max(2, ch_threads // 2)
    ch_cap = max(2, min(4, ch_half))
    rw_r = max(2, min(cores, 12) // 2)
    rw_w = max(2, min(4, cores // 3))
    c_w = max(3, min(cores, 12))
    c_p = max(2, min(4, cores // 3))
    s_w = max(4, min(cores, 12))
    s_p = max(2, min(4, s_w // 3))
    mb_s = max(4, min(cores, 12))
    sp_w = max(4, min(cores, 10))
    wl_w = max(4, min(cores, 10))
    ld_w = max(4, min(cores, 12))
    sk_w = max(3, min(cores, 8))
    sk_c = max(2, min(4, cores // 3))
    ht_c = max(3, min(cores, 8))
    ht_s = max(2, min(4, cores // 3))
    ce_w = max(3, min(6, cores // 2))
    ce_j = max(3, min(5, cores // 2))
    ff_u = max(3, min(cores, 8))
    ff_c = max(2, min(4, cores // 3))
    sc_w = max(3, min(cores, 8))
    sc_c = max(2, min(4, cores // 3))
    rp_c = max(3, min(cores, 8))
    rp_s = max(2, min(4, cores // 3))
    at_r = max(3, min(cores, 8))
    at_c = max(2, min(4, cores // 3))
    cv_w = max(3, min(cores, 6))
    cv_s = max(2, min(3, cores // 4))
    up_c = max(3, min(cores, 8))
    ln_s = max(2, min(3, cores // 4))
    ln_y = 2
    sm_p = max(4, min(cores, 12))
    en_w = max(3, min(4, cores // 3))
    sg_n = max(3, min(6, cores // 2))
    fi_w = max(3, min(cores, 8))
    fi_c = max(2, min(4, cores // 3))
    mp_r = max(3, min(cores, 6))
    mp_w = max(2, min(3, cores // 4))
    bs_w = max(4, min(cores, 8))
    bs_c = max(2, min(4, cores // 3))
    lh_r = max(3, min(cores, 8))
    lh_w = max(2, min(4, cores // 3))
    wg_w = max(3, min(4, cores // 3))
    wg_t = max(3, min(4, cores // 3))
    rt_t = max(4, min(cores, 8))
    am_w = max(3, min(5, cores // 2))
    am_m = max(3, min(4, cores // 3))
    fc_r = max(3, min(cores, 8))
    fc_u = max(2, min(4, cores // 3))
    return ModelParams(
        label=f"host({cores}c)",
        nursery_peers=nursery_scopes - 1,
        connpool_workers=cp_workers,
        connpool_cap=cp_cap,
        channel_prods=ch_half,
        channel_conss=ch_half,
        channel_cap=ch_cap,
        rwlock_readers=rw_r,
        rwlock_writers=rw_w,
        compl_waiters=c_w,
        compl_posters=c_p,
        sem_workers=s_w,
        sem_permits=s_p,
        mailbox_senders=mb_s,
        spinlock_workers=sp_w,
        withlock_workers=wl_w,
        loader_workers=ld_w,
        sock_io_workers=sk_w,
        sock_closers=sk_c,
        httpd_conns=ht_c,
        httpd_stoppers=ht_s,
        comp_workers=ce_w,
        comp_jobs=ce_j,
        ffi_users=ff_u,
        ffi_closers=ff_c,
        stmt_workers=sc_w,
        stmt_closers=sc_c,
        repl_clients=rp_c,
        repl_stoppers=rp_s,
        atomic_readers=at_r,
        atomic_closers=at_c,
        condvar_waiters=cv_w,
        condvar_signalers=cv_s,
        upgrade_closers=up_c,
        local_nursery_sections=ln_s,
        local_nursery_stills=ln_y,
        stack_mig_procs=sm_p,
        ensemble_workers=en_w,
        signal_count=sg_n,
        file_io_workers=fi_w,
        file_io_closers=fi_c,
        mop_readers=mp_r,
        mop_writers=mp_w,
        bshard_workers=bs_w,
        bshard_cap=bs_c,
        locked_ht_readers=lh_r,
        locked_ht_writers=lh_w,
        wg_workers=wg_w,
        wg_tasks=wg_t,
        rt_globals_threads=rt_t,
        atom_writers=am_w,
        atom_managers=am_m,
        cow_fcache_readers=fc_r,
        cow_fcache_updates=fc_u,
    )


def params_for_oversub_sim(cores: int) -> ModelParams:
    oversub = cores * 2
    return ModelParams(
        label=f"sim-2x({oversub}w)",
        nursery_peers=oversub - 1,
        connpool_workers=oversub,
        connpool_cap=max(2, cores // 2),
        channel_prods=cores,
        channel_conss=cores,
        channel_cap=max(2, cores // 2),
        rwlock_readers=cores,
        rwlock_writers=cores,
        compl_waiters=oversub,
        compl_posters=cores,
        sem_workers=oversub,
        sem_permits=max(2, cores // 2),
        mailbox_senders=oversub,
        spinlock_workers=oversub,
        withlock_workers=oversub,
        loader_workers=oversub,
        sock_io_workers=oversub,
        sock_closers=cores,
        httpd_conns=oversub,
        httpd_stoppers=cores,
        comp_workers=oversub,
        comp_jobs=oversub,
        ffi_users=oversub,
        ffi_closers=cores,
        stmt_workers=oversub,
        stmt_closers=cores,
        repl_clients=oversub,
        repl_stoppers=cores,
        atomic_readers=oversub,
        atomic_closers=cores,
        condvar_waiters=oversub,
        condvar_signalers=cores,
        upgrade_closers=oversub,
        local_nursery_sections=max(3, min(6, cores // 2)),
        local_nursery_stills=max(3, min(4, cores // 3)),
        stack_mig_procs=oversub,
        ensemble_workers=oversub,
        signal_count=oversub,
        file_io_workers=oversub,
        file_io_closers=cores,
        mop_readers=oversub,
        mop_writers=cores,
        bshard_workers=oversub,
        bshard_cap=max(2, cores // 2),
        locked_ht_readers=oversub,
        locked_ht_writers=cores,
        wg_workers=oversub,
        wg_tasks=oversub,
        rt_globals_threads=oversub,
        atom_writers=oversub,
        atom_managers=cores,
        cow_fcache_readers=oversub,
        cow_fcache_updates=cores,
    )


def free_endpoint() -> str:
    with socket.socket() as sock:
        sock.bind(("", 0))
        return f"127.0.0.1:{sock.getsockname()[1]}"


def instantiate_model(
    tmp_dir: Path,
    base_name: str,
    consts: dict[str, int],
    inst_suffix: str,
) -> Path:
    base_src = MODELS_DIR / f"{base_name}.qnt"
    link_dst = tmp_dir / f"{base_name}.qnt"
    if not link_dst.exists():
        link_dst.symlink_to(base_src)
    mod_name = f"{base_name}_{inst_suffix}"
    inst_path = tmp_dir / f"{mod_name}.qnt"
    assignments = ", ".join(f"{k} = {v}" for k, v in consts.items())
    inst_path.write_text(
        f"module {mod_name} {{\n"
        f"  import {base_name}({assignments}).* from \"./{base_name}\"\n"
        f"}}\n",
        encoding="utf-8",
    )
    return inst_path


def run_tlc(
    inst_path: Path,
    display_name: str,
    init: str,
    invariant: str,
    *,
    expect_fail: bool = False,
    temporal: str | None = None,
    timeout: int = 300,
) -> bool:
    out = ""
    p = None
    for attempt in range(3):
        cmd = [
            QUINT,
            "verify",
            str(inst_path),
            "--init",
            init,
            "--invariant",
            invariant,
            "--backend",
            "tlc",
            "--server-endpoint",
            free_endpoint(),
        ]
        if temporal:
            cmd.extend(["--temporal", temporal])

        with tempfile.TemporaryDirectory(prefix="tlc-run-", dir=str(inst_path.parent)) as run_cwd:
            p = subprocess.run(cmd, capture_output=True, text=True, timeout=timeout, cwd=run_cwd)
        out = p.stdout + "\n" + p.stderr
        if "Address already in use" in out or "Failed to bind to address" in out:
            if attempt < 2:
                time.sleep(0.5 * (attempt + 1))
                continue
        break
    assert p is not None
    matches = list(
        re.finditer(
            r"([\d,]+) states generated(?: \([^)]*\))?, "
            r"([\d,]+) distinct states found(?: \([^)]*\))?, "
            r"([\d,]+) states left on queue",
            out,
        )
    )
    stats = (
        f"gen={matches[-1].group(1)} distinct={matches[-1].group(2)} queued={matches[-1].group(3)}"
        if matches
        else "no-tlc-stats"
    )

    if expect_fail:
        ok = (
            p.returncode != 0
            and "Error: Invariant q_inv is violated." in out
            and "State 1:" in out
        )
        tag = "NEG-CAUGHT" if ok else "NEG-MISSED"
    else:
        ok = (
            p.returncode == 0
            and "Model checking completed. No error has been found." in out
            and re.search(r"\b0 states left on queue\.", out) is not None
            and (temporal is None or "Finished checking temporal properties" in out)
        )
        tag = "POS-PROVEN" if ok else "POS-FAILED"

    print(
        f"[{tag}] {display_name} init={init} inv={invariant} temporal={temporal or '-'} ({stats})",
        flush=True,
    )
    if not ok:
        print(out[-2000:], flush=True)
        return False
    return True


def run_quint_sim(
    inst_path: Path,
    display_name: str,
    init: str,
    invariant: str,
    samples: int = 10000,
    steps: int = 240,
    shards: int = 4,
) -> bool:
    t0 = time.monotonic()
    shard_count = max(1, shards)
    per_shard = max(1, (samples + shard_count - 1) // shard_count)
    seeds = [f"0x{(0x1001 * (idx + 1)):x}" for idx in range(shard_count)]
    ok = True
    last_out = ""
    for seed in seeds:
        cmd = [
            QUINT,
            "run",
            str(inst_path),
            "--init",
            init,
            "--invariant",
            invariant,
            "--max-samples",
            str(per_shard),
            "--max-steps",
            str(steps),
            "--seed",
            seed,
            "--verbosity",
            "1",
        ]
        p = subprocess.run(cmd, capture_output=True, text=True, timeout=240)
        out = p.stdout + "\n" + p.stderr
        if p.returncode != 0 or "[ok]" not in out:
            ok = False
            last_out = out
            break
    elapsed = time.monotonic() - t0
    total_samples = per_shard * shard_count
    print(
        f"[{'SIM-OK' if ok else 'SIM-FAILED'}] {display_name} init={init} "
        f"samples={total_samples} ({shard_count}x{per_shard}) steps={steps} ({elapsed:.1f}s)",
        flush=True,
    )
    if not ok:
        print(last_out[-1500:], flush=True)
        return False
    return True


def self_test_static_c_gate() -> bool:
    ok = True
    # 1. Synthetic Bug A: checked ___DIRECTSTRUCTURESET inside ___PRIMITIVELOCK
    with tempfile.TemporaryDirectory() as tmp:
        static_dir = Path(tmp) / "static"
        static_dir.mkdir()
        (static_dir / "std__synthetic__bug_a.c").write_text(
            "#define ___PH_PROC ___H_synthetic_bug_a\n"
            "___BEGIN_P_COD\n"
            "   ___PRIMITIVELOCK(___R2,___FIX(1L),___FIX(9L))\n"
            "   ___DIRECTSTRUCTURESET(___R3,___R4,___FIX(3L),___SUB(1),___FAL)\n"
            "   ___PRIMITIVEUNLOCK(___R2,___FIX(1L),___FIX(9L))\n"
            "___END_P_COD\n",
            encoding="utf-8",
        )
        p = subprocess.run(
            [sys.executable, str(STATIC_CHECK), "--build-lib", tmp],
            capture_output=True,
            text=True,
            timeout=30,
        )
        hit = p.returncode != 0 and "checked ___DIRECTSTRUCTURE*" in p.stdout
        print(
            f"[{'NEG-CAUGHT' if hit else 'NEG-MISSED'}] static-c-gate synthetic Bug A (rc={p.returncode})",
            flush=True,
        )
        if not hit:
            print(p.stdout, p.stderr, flush=True)
        ok &= hit

    # 2. Synthetic Anonymous-Mutex Interrupt Escape: calling a ___POLL callee while holding anon mx
    #    (uses non-std filename so Rule 3 CFG poll-escape is tested independently of the global std__ anon-mx ban)
    with tempfile.TemporaryDirectory() as tmp:
        static_dir = Path(tmp) / "static"
        static_dir.mkdir()
        (static_dir / "std__synthetic__anon_poll.c").write_text(
            "#define ___PH_PROC ___H_synthetic_poll_callee\n"
            "___BEGIN_P_COD\n"
            "___DEF_GLBL(___L_synthetic_poll_callee)\n"
            "   ___POLL(1)\n"
            "   ___JUMPRET(___R0)\n"
            "___END_P_COD\n"
            "#define ___PH_PROC ___H_synthetic_anon_caller\n"
            "___BEGIN_P_COD\n"
            "___DEF_GLBL(___L_synthetic_anon_caller)\n"
            "   ___PRIMITIVELOCK(___R1,___FIX(1L),___FIX(9L))\n"
            "   ___UNCHECKEDSTRUCTURESET(___R1,___SYM_not_2d_owned,___FIX(8L),___FAL,___FAL)\n"
            "   ___PRIMITIVEUNLOCK(___R1,___FIX(1L),___FIX(9L))\n"
            "   ___SET_R0(___LBL(2))\n"
            "   ___JUMPINT(___SET_NARGS(0),___PRC(1),___L_synthetic_poll_callee)\n"
            "___DEF_SLBL(2,___L2_synthetic_anon_caller)\n"
            "   ___UNCHECKEDSTRUCTURESET(___R1,___SYM_not_2d_abandoned,___FIX(8L),___FAL,___FAL)\n"
            "   ___JUMPRET(___R0)\n"
            "___END_P_COD\n",
            encoding="utf-8",
        )
        p = subprocess.run(
            [sys.executable, str(STATIC_CHECK), "--build-lib", tmp],
            capture_output=True,
            text=True,
            timeout=30,
        )
        hit = p.returncode != 0 and ("forbidden anonymous mutex" in p.stdout or "inside anonymous mutex" in p.stdout)
        print(
            f"[{'NEG-CAUGHT' if hit else 'NEG-MISSED'}] static-c-gate synthetic anon-mutex hazard (rc={p.returncode})",
            flush=True,
        )
        if not hit:
            print(p.stdout, p.stderr, flush=True)
        ok &= hit

    # 3. Synthetic Forbidden Anonymous Mutex in std/actor (proves whole-stdlib std__ ban)
    with tempfile.TemporaryDirectory() as tmp:
        static_dir = Path(tmp) / "static"
        static_dir.mkdir()
        (static_dir / "std__actor__synthetic_anon_mx.c").write_text(
            "#define ___PH_PROC ___H_synthetic_actor_anon\n"
            "___BEGIN_P_COD\n"
            "___DEF_GLBL(___L_synthetic_actor_anon)\n"
            "   ___JUMPGLOSAFE(___SET_NARGS(2),1,___G__23__23_mutex_2d_lock_2d_anonymously_2d_out_2d_of_2d_line_21_)\n"
            "___END_P_COD\n",
            encoding="utf-8",
        )
        p = subprocess.run(
            [sys.executable, str(STATIC_CHECK), "--build-lib", tmp],
            capture_output=True,
            text=True,
            timeout=30,
        )
        hit = p.returncode != 0 and "forbidden anonymous mutex" in p.stdout
        print(
            f"[{'NEG-CAUGHT' if hit else 'NEG-MISSED'}] static-c-gate synthetic forbidden anon-mutex in std/actor (rc={p.returncode})",
            flush=True,
        )
        if not hit:
            print(p.stdout, p.stderr, flush=True)
        ok &= hit

    # 4. Synthetic Missing SpinLock STW-GC Safepoint in std__sync__spinlock.c
    with tempfile.TemporaryDirectory() as tmp:
        static_dir = Path(tmp) / "static"
        static_dir.mkdir()
        (static_dir / "std__sync__spinlock.c").write_text(
            "#define ___PH_PROC ___H_std_2f_sync_2f_spinlock_23__25_spin_2d_lock_2d_slow_21_\n"
            "___BEGIN_P_COD\n"
            "___DEF_GLBL(___L_std_2f_sync_2f_spinlock_23__25_spin_2d_lock_2d_slow_21_)\n"
            "   ___JUMPGLONOTSAFE(___SET_NARGS(0),1,___G__23__23_thread_2d_yield_21_)\n"
            "___END_P_COD\n",
            encoding="utf-8",
        )
        p = subprocess.run(
            [sys.executable, str(STATIC_CHECK), "--build-lib", tmp],
            capture_output=True,
            text=True,
            timeout=30,
        )
        hit = p.returncode != 0 and "STW-GC AB-BA deadlock risk" in p.stdout
        print(
            f"[{'NEG-CAUGHT' if hit else 'NEG-MISSED'}] static-c-gate synthetic spinlock missing STW-GC safepoint (rc={p.returncode})",
            flush=True,
        )
        if not hit:
            print(p.stdout, p.stderr, flush=True)
        ok &= hit

    # 5. Synthetic Missing Runtime Inline-Lock STW-GC Safepoint in gerbil__runtime__util.c
    with tempfile.TemporaryDirectory() as tmp:
        static_dir = Path(tmp) / "static"
        static_dir.mkdir()
        (static_dir / "gerbil__runtime__util.c").write_text(
            "#define ___PH_PROC ___H_____inline_2d_lock_2d_slow_21_\n"
            "___BEGIN_P_COD\n"
            "___DEF_GLBL(___L_____inline_2d_lock_2d_slow_21_)\n"
            "   ___JUMPGLONOTSAFE(___SET_NARGS(0),1,___G__23__23_thread_2d_yield_21_)\n"
            "___END_P_COD\n",
            encoding="utf-8",
        )
        p = subprocess.run(
            [sys.executable, str(STATIC_CHECK), "--build-lib", tmp],
            capture_output=True,
            text=True,
            timeout=30,
        )
        hit = p.returncode != 0 and "STW-GC AB-BA deadlock risk" in p.stdout
        print(
            f"[{'NEG-CAUGHT' if hit else 'NEG-MISSED'}] static-c-gate synthetic runtime inline-lock missing STW-GC safepoint (rc={p.returncode})",
            flush=True,
        )
        if not hit:
            print(p.stdout, p.stderr, flush=True)
        ok &= hit

    # 6. Synthetic bare mutex-lock! in HTTP server rejected (Rule 3f)
    with tempfile.TemporaryDirectory() as tmp:
        static_dir = Path(tmp) / "static"
        static_dir.mkdir()
        (static_dir / "std__net__http__server__server.c").write_text(
            "#define ___PH_PROC ___H_std_2f_net_2f_http_2f_server_2f_server_23_do_2d_server_2d_stop_21_\n"
            "___BEGIN_P_COD\n"
            "   ___JUMPGLONOTSAFE(___SET_NARGS(1),___G_mutex_2d_lock_21_)\n"
            "___END_P_COD\n",
            encoding="utf-8",
        )
        p = subprocess.run(
            [sys.executable, str(STATIC_CHECK), "--build-lib", tmp],
            capture_output=True,
            text=True,
        )
        hit = p.returncode != 0 and "bare `___G_mutex_2d_lock_21_` in unified SMP condvar module" in p.stdout
        print(
            f"[{'NEG-CAUGHT' if hit else 'NEG-MISSED'}] static-C gate: synthetic bare mutex-lock! in HTTP server",
            flush=True,
        )
        if not hit:
            print(p.stdout, p.stderr, flush=True)
        ok &= hit

    # 7. Synthetic unlocked device-wait-input! inside basic-socket-wait-input! rejected (Rule 3g)
    with tempfile.TemporaryDirectory() as tmp:
        static_dir = Path(tmp) / "static"
        static_dir.mkdir()
        (static_dir / "std__io__socket__basic.c").write_text(
            "#define ___PH_PROC ___H_std_2f_io_2f_socket_2f_basic_23_____basic_2d_socket_2d_wait_2d_input_21_\n"
            "___BEGIN_P_COD\n"
            "   ___JUMPGLONOTSAFE(___SET_NARGS(2),___G_std_2f_os_2f_device_23_device_2d_wait_2d_input_21_)\n"
            "___END_P_COD\n",
            encoding="utf-8",
        )
        p = subprocess.run(
            [sys.executable, str(STATIC_CHECK), "--build-lib", tmp],
            capture_output=True,
            text=True,
        )
        hit = p.returncode != 0 and "unlocked `___G_std_2f_os_2f_device_23_device_2d_wait_2d_input_21_`" in p.stdout
        print(
            f"[{'NEG-CAUGHT' if hit else 'NEG-MISSED'}] static-C gate: synthetic unlocked device-wait-input! in socket basic",
            flush=True,
        )
        if not hit:
            print(p.stdout, p.stderr, flush=True)
        ok &= hit

    # 8. Synthetic bare mutex-lock! in compile executor rejected (Rule 3h)
    with tempfile.TemporaryDirectory() as tmp:
        static_dir = Path(tmp) / "static"
        static_dir.mkdir()
        (static_dir / "gerbil__compiler__base.c").write_text(
            "#define ___PH_PROC ___H_gxc_23_open_2d_compile_2d_executor\n"
            "___BEGIN_P_COD\n"
            "   ___JUMPGLONOTSAFE(___SET_NARGS(1),___G_mutex_2d_lock_21_)\n"
            "___END_P_COD\n",
            encoding="utf-8",
        )
        p = subprocess.run(
            [sys.executable, str(STATIC_CHECK), "--build-lib", tmp],
            capture_output=True,
            text=True,
        )
        hit = p.returncode != 0 and "bare `___G_mutex_2d_lock_21_` in unified SMP condvar module" in p.stdout
        print(
            f"[{'NEG-CAUGHT' if hit else 'NEG-MISSED'}] static-C gate: synthetic bare mutex-lock! in compile executor",
            flush=True,
        )
        if not hit:
            print(p.stdout, p.stderr, flush=True)
        ok &= hit

    # 9. Synthetic with-catch swallowing async abort in lock-scope unwind handler rejected (Rule 3i)
    with tempfile.TemporaryDirectory() as tmp:
        static_dir = Path(tmp) / "static"
        static_dir.mkdir()
        (static_dir / "gerbil__runtime__thread.c").write_text(
            "#define ___PH_PROC ___H_____with_2d_lock\n"
            "___BEGIN_P_COD\n"
            "   ___JUMPGLONOTSAFE(___SET_NARGS(2),___G_____with_2d_catch)\n"
            "   ___JUMPGLONOTSAFE(___SET_NARGS(1),___G__23__23_thread_2d_end_2d_with_2d_uncaught_2d_exception_21_)\n"
            "___END_P_COD\n",
            encoding="utf-8",
        )
        p = subprocess.run(
            [sys.executable, str(STATIC_CHECK), "--build-lib", tmp],
            capture_output=True,
            text=True,
        )
        hit = p.returncode != 0 and "forbidden `___G_____with_2d_catch` alongside" in p.stdout
        print(
            f"[{'NEG-CAUGHT' if hit else 'NEG-MISSED'}] static-C gate: synthetic with-catch in lock-scope unwind handler",
            flush=True,
        )
        if not hit:
            print(p.stdout, p.stderr, flush=True)
        ok &= hit

    # 10. Synthetic bare condition-variable-broadcast! in runtime loader rejected (Rule 3j)
    with tempfile.TemporaryDirectory() as tmp:
        static_dir = Path(tmp) / "static"
        static_dir.mkdir()
        (static_dir / "gerbil__runtime__loader.c").write_text(
            "#define ___PH_PROC ___H_load_2d_module\n"
            "___BEGIN_P_COD\n"
            "   ___JUMPGLONOTSAFE(___SET_NARGS(1),___G_condition_2d_variable_2d_broadcast_21_)\n"
            "___END_P_COD\n",
            encoding="utf-8",
        )
        p = subprocess.run(
            [sys.executable, str(STATIC_CHECK), "--build-lib", tmp],
            capture_output=True,
            text=True,
        )
        hit = p.returncode != 0 and "bare `___G_condition_2d_variable_2d_broadcast_21_` in unified SMP condvar module" in p.stdout
        print(
            f"[{'NEG-CAUGHT' if hit else 'NEG-MISSED'}] static-C gate: synthetic bare condvar broadcast in runtime loader",
            flush=True,
        )
        if not hit:
            print(p.stdout, p.stderr, flush=True)
        ok &= hit

    # 11. Synthetic ___POLL inside __runtime-cv-wait! rejected (Rule 3d)
    with tempfile.TemporaryDirectory() as tmp:
        static_dir = Path(tmp) / "static"
        static_dir.mkdir()
        (static_dir / "gerbil__runtime__util.c").write_text(
            "#define ___PH_PROC ___H_____runtime_2d_cv_2d_wait_21_\n"
            "___BEGIN_P_COD\n"
            "   ___POLL(1)\n"
            "___END_P_COD\n",
            encoding="utf-8",
        )
        p = subprocess.run(
            [sys.executable, str(STATIC_CHECK), "--build-lib", tmp],
            capture_output=True,
            text=True,
        )
        hit = p.returncode != 0 and "___POLL found in runtime atomic lock/mutex helper" in p.stdout
        print(
            f"[{'NEG-CAUGHT' if hit else 'NEG-MISSED'}] static-C gate: synthetic ___POLL in __runtime-cv-wait!",
            flush=True,
        )
        if not hit:
            print(p.stdout, p.stderr, flush=True)
        ok &= hit

    # 12. Synthetic Rule 3k raw __atomic-struct-ref in stdlib rejected
    with tempfile.TemporaryDirectory() as tmp:
        static_dir = Path(tmp) / "build" / "lib" / "static"
        static_dir.mkdir(parents=True)
        src_std = Path(tmp) / "src" / "std" / "sync"
        src_std.mkdir(parents=True)
        (src_std / "synthetic.ss").write_text(
            "(def (bad obj) (__atomic-struct-ref obj 3 1))\n",
            encoding="utf-8",
        )
        p = subprocess.run(
            [sys.executable, str(STATIC_CHECK), "--build-lib", str(Path(tmp) / "build" / "lib")],
            capture_output=True,
            text=True,
        )
        hit = p.returncode != 0 and "forbidden raw `(__atomic-struct-ref obj 3 1)`" in p.stdout
        print(
            f"[{'NEG-CAUGHT' if hit else 'NEG-MISSED'}] static-src gate: synthetic raw __atomic-struct-ref in stdlib (Rule 3k)",
            flush=True,
        )
        if not hit:
            print(p.stdout, p.stderr, flush=True)
        ok &= hit

    # 13. Synthetic Rule 3k numeric __atomic-fence! rejected
    with tempfile.TemporaryDirectory() as tmp:
        static_dir = Path(tmp) / "build" / "lib" / "static"
        static_dir.mkdir(parents=True)
        src_std = Path(tmp) / "src" / "std" / "sync"
        src_std.mkdir(parents=True)
        (src_std / "synthetic.ss").write_text(
            "(def (bad) (__atomic-fence! 4))\n",
            encoding="utf-8",
        )
        p = subprocess.run(
            [sys.executable, str(STATIC_CHECK), "--build-lib", str(Path(tmp) / "build" / "lib")],
            capture_output=True,
            text=True,
        )
        hit = p.returncode != 0 and "forbidden numeric fence `(__atomic-fence! 4)`" in p.stdout
        print(
            f"[{'NEG-CAUGHT' if hit else 'NEG-MISSED'}] static-src gate: synthetic numeric __atomic-fence! (Rule 3k)",
            flush=True,
        )
        if not hit:
            print(p.stdout, p.stderr, flush=True)
        ok &= hit

    # 14. Synthetic Rule 3k direct ##condvar-signal-no-reschedule! outside authority rejected
    with tempfile.TemporaryDirectory() as tmp:
        static_dir = Path(tmp) / "build" / "lib" / "static"
        static_dir.mkdir(parents=True)
        src_std = Path(tmp) / "src" / "std" / "sync"
        src_std.mkdir(parents=True)
        (src_std / "synthetic.ss").write_text(
            "(def (bad cv) (##condvar-signal-no-reschedule! cv #t))\n",
            encoding="utf-8",
        )
        p = subprocess.run(
            [sys.executable, str(STATIC_CHECK), "--build-lib", str(Path(tmp) / "build" / "lib")],
            capture_output=True,
            text=True,
        )
        hit = p.returncode != 0 and "forbidden direct `##condvar-signal-no-reschedule!`" in p.stdout
        print(
            f"[{'NEG-CAUGHT' if hit else 'NEG-MISSED'}] static-src gate: synthetic direct ##condvar-signal-no-reschedule! (Rule 3k)",
            flush=True,
        )
        if not hit:
            print(p.stdout, p.stderr, flush=True)
        ok &= hit

    # 15. Synthetic Rule 3l Gambit set_heap_msection omitting local_still_escaped_ rejected
    with tempfile.TemporaryDirectory() as tmp:
        static_dir = Path(tmp) / "build" / "lib" / "static"
        static_dir.mkdir(parents=True)
        mem_dir = Path(tmp) / "src" / "gambit" / "lib" / "_mem"
        mem_dir.mkdir(parents=True)
        (mem_dir / "heap-sections.inc").write_text(
            "___HIDDEN void set_heap_msection(___processor_state ___ps, ___msection *ms)\n"
            "{\n  heap_msection = ms;\n  alloc_heap_ptr = alloc_heap_start;\n}\n"
            "static int rest_chain_frame_refused(___processor_state ps, const section_claim *claim)\n"
            "{\n  if (claim->stack_state!=STACK_PARKED || ___VMSTATE_FROM_PSTATE(claim->stack_owner)!=___VMSTATE_FROM_PSTATE(ps)) return 1;\n  return 0;\n}\n",
            encoding="utf-8",
        )
        p = subprocess.run(
            [sys.executable, str(STATIC_CHECK), "--build-lib", str(Path(tmp) / "build" / "lib")],
            capture_output=True,
            text=True,
        )
        hit = p.returncode != 0 and "set_heap_msection: missing `local_still_escaped_`" in p.stdout
        print(
            f"[{'NEG-CAUGHT' if hit else 'NEG-MISSED'}] static-gambit-C gate: synthetic set_heap_msection missing local_still_escaped_ (Rule 3l)",
            flush=True,
        )
        if not hit:
            print(p.stdout, p.stderr, flush=True)
        ok &= hit

    # 16. Synthetic Rule 3l Gambit ___store_global omitting local_still_escaped_ rejected
    with tempfile.TemporaryDirectory() as tmp:
        static_dir = Path(tmp) / "build" / "lib" / "static"
        static_dir.mkdir(parents=True)
        mem_dir = Path(tmp) / "src" / "gambit" / "lib" / "_mem"
        mem_dir.mkdir(parents=True)
        (mem_dir / "global-bindings.inc").write_text(
            "___EXP_FUNC(void,___store_global)(___processor_state ps, ___glo_struct *global, ___SCMOBJ value)\n"
            "{\n  if (ps != 0 && ___MEM_ALLOCATED(value)) ps->mem.local_young_escaped_ = 1;\n}\n",
            encoding="utf-8",
        )
        p = subprocess.run(
            [sys.executable, str(STATIC_CHECK), "--build-lib", str(Path(tmp) / "build" / "lib")],
            capture_output=True,
            text=True,
        )
        hit = p.returncode != 0 and "___store_global: must latch both" in p.stdout
        print(
            f"[{'NEG-CAUGHT' if hit else 'NEG-MISSED'}] static-gambit-C gate: synthetic ___store_global missing local_still_escaped_ (Rule 3l)",
            flush=True,
        )
        if not hit:
            print(p.stdout, p.stderr, flush=True)
        ok &= hit

    # 17. Synthetic Rule 3l Gambit rest_chain_frame_refused rejecting STACK_PARKED / cross-VM rejected
    with tempfile.TemporaryDirectory() as tmp:
        static_dir = Path(tmp) / "build" / "lib" / "static"
        static_dir.mkdir(parents=True)
        mem_dir = Path(tmp) / "src" / "gambit" / "lib" / "_mem"
        mem_dir.mkdir(parents=True)
        (mem_dir / "heap-sections.inc").write_text(
            "___HIDDEN void set_heap_msection(___processor_state ___ps, ___msection *ms)\n"
            "{\n  ___ps->mem.local_still_escaped_ = 1; ___ps->mem.local_young_escaped_ = 0;\n"
            "  ___ps->mem.wb_last_card_lo_ = 0; ___ps->mem.wb_young_lo_ = 0; ___ps->mem.wb_young_span_ = 0;\n"
            "  heap_msection = ms;\n}\n"
            "static int rest_chain_frame_refused(___processor_state ps, const section_claim *claim)\n"
            "{\n  if (claim->stack_owner!=ps) return 1;\n  return 0;\n}\n",
            encoding="utf-8",
        )
        p = subprocess.run(
            [sys.executable, str(STATIC_CHECK), "--build-lib", str(Path(tmp) / "build" / "lib")],
            capture_output=True,
            text=True,
        )
        hit = p.returncode != 0 and "rest_chain_frame_refused: missing `STACK_PARKED`" in p.stdout
        print(
            f"[{'NEG-CAUGHT' if hit else 'NEG-MISSED'}] static-gambit-C gate: synthetic rest_chain_frame_refused missing STACK_PARKED (Rule 3l)",
            flush=True,
        )
        if not hit:
            print(p.stdout, p.stderr, flush=True)
        ok &= hit

        # Rule 3l (Gambit C GC invariant): universal escape monotonicity
        # (`local_young_escaped_ = 1` without `local_still_escaped_`) rejected.
        (mem_dir / "heap-sections.inc").write_text(
            "static void set_heap_msection(___processor_state ___ps, ___msection *ms)\n{\n"
            "  ___ps->mem.local_still_escaped_ = 1;\n"
            "  ___ps->mem.local_young_escaped_ = 0;\n"
            "  ___ps->mem.wb_last_card_lo_ = 0;\n"
            "  ___ps->mem.wb_young_lo_ = 0;\n"
            "  ___ps->mem.wb_young_span_ = 0;\n"
            "  heap_msection = ms;\n}\n"
            "static int rest_chain_frame_refused(___processor_state ps, const section_claim *claim)\n{\n"
            "  if (claim->stack_owner!=ps && !(claim->state==STACK_PARKED && ___VMSTATE_FROM_PSTATE(ps)==claim->vm)) return 1;\n"
            "  return 0;\n}\n",
            encoding="utf-8",
        )
        (mem_dir / "rc-allocation.inc").write_text(
            "static int store_rc_root(___processor_state ps, ___SCMOBJ val)\n{\n"
            "  if (___MEM_ALLOCATED(val))\n"
            "    ps->mem.local_young_escaped_ = 1;\n"
            "  return 1;\n}\n",
            encoding="utf-8",
        )
        p = subprocess.run(
            [sys.executable, str(STATIC_CHECK), "--build-lib", str(Path(tmp) / "build" / "lib")],
            capture_output=True,
            text=True,
        )
        hit = p.returncode != 0 and "without latching or checking `local_still_escaped_`" in p.stdout
        print(
            f"[{'NEG-CAUGHT' if hit else 'NEG-MISSED'}] static-gambit-C gate: synthetic local_young_escaped_=1 without local_still_escaped_ (Rule 3l)",
            flush=True,
        )
        if not hit:
            print(p.stdout, p.stderr, flush=True)
        ok &= hit

        # Universal repo-wide bare-mutex ban (zero hardcoded module allowlist):
        # arbitrary stdlib modules (`std__control__prompt.c`, `std__ensemble__*`)
        # referencing bare `mutex-lock!` / `condition-variable-broadcast!` must be rejected.
        (mem_dir / "rc-allocation.inc").unlink()
        (static_dir / "std__ensemble__network__connection.c").write_text(
            "#define ___PH_PROC ___H_std_2f_ensemble_2f_network_2f_connection_23_connection_2d_parent_2d_join_21_\n"
            "___BEGIN_P_COD\n"
            "   ___JUMPGLONOTSAFE(___SET_NARGS(1),___G_mutex_2d_lock_21_)\n"
            "___END_P_COD\n",
            encoding="utf-8",
        )
        p = subprocess.run(
            [sys.executable, str(STATIC_CHECK), "--build-lib", str(Path(tmp) / "build" / "lib")],
            capture_output=True,
            text=True,
        )
        hit = p.returncode != 0 and "std__ensemble__network__connection.c" in p.stdout and "bare `___G_mutex_2d_lock_21_`" in p.stdout
        print(
            f"[{'NEG-CAUGHT' if hit else 'NEG-MISSED'}] static-C gate: universal bare mutex-lock! ban on std__ensemble__network__connection.c",
            flush=True,
        )
        if not hit:
            print(p.stdout, p.stderr, flush=True)
        ok &= hit

    # 20-23. Rule 3m C-FFI MT-safety, zero-UB, zero-leak, and OS ABI bounds gates
    with tempfile.TemporaryDirectory() as tmp:
        static_dir = Path(tmp) / "build" / "lib" / "static"
        static_dir.mkdir(parents=True)
        src_std = Path(tmp) / "src" / "std"
        (src_std / "os").mkdir(parents=True)
        (src_std / "vector").mkdir(parents=True)
        (src_std / "net" / "ssl").mkdir(parents=True)
        (src_std / "io" / "socket").mkdir(parents=True)

        # 20. MT-unsafe strerror() in C-FFI source
        err_ss = src_std / "os" / "synthetic_err.ss"
        err_ss.write_text(
            '(C-ffi-macrology)\n(def-C-lambda (strerror (errno : int)) => char-string "strerror")\n',
            encoding="utf-8",
        )
        p = subprocess.run(
            [sys.executable, str(STATIC_CHECK), "--build-lib", str(Path(tmp) / "build" / "lib")],
            capture_output=True,
            text=True,
        )
        hit = p.returncode != 0 and "MT-unsafe libc FFI" in p.stdout
        print(
            f"[{'NEG-CAUGHT' if hit else 'NEG-MISSED'}] static-src gate: synthetic MT-unsafe strerror in C-FFI (Rule 3m)",
            flush=True,
        )
        if not hit:
            print(p.stdout, p.stderr, flush=True)
        ok &= hit
        err_ss.unlink()

        # 21. Unaligned strict-aliasing pointer deref on U8_DATA
        u8_ss = src_std / "vector" / "synthetic_u8.ss"
        u8_ss.write_text(
            '(C-ffi-macrology)\n(def-C-lambda bad (scheme-object int) unsigned-int64 "___return(*(uint64_t*)(U8_DATA(___arg1) + ___arg2));")\n',
            encoding="utf-8",
        )
        p = subprocess.run(
            [sys.executable, str(STATIC_CHECK), "--build-lib", str(Path(tmp) / "build" / "lib")],
            capture_output=True,
            text=True,
        )
        hit = p.returncode != 0 and "unaligned/strict-aliasing pointer deref" in p.stdout
        print(
            f"[{'NEG-CAUGHT' if hit else 'NEG-MISSED'}] static-src gate: synthetic unaligned *(uint64_t*)(U8_DATA) UB (Rule 3m)",
            flush=True,
        )
        if not hit:
            print(p.stdout, p.stderr, flush=True)
        ok &= hit
        u8_ss.unlink()

        # 22. X509_get_ext_d2i leak without GENERAL_NAMES_free
        ssl_ss = src_std / "net" / "ssl" / "synthetic_x509.ss"
        ssl_ss.write_text(
            '(C-ffi-macrology)\n(C-declare "static void f(X509 *c) { void *p = X509_get_ext_d2i(c, 0, NULL, NULL); (void)p; }")\n',
            encoding="utf-8",
        )
        p = subprocess.run(
            [sys.executable, str(STATIC_CHECK), "--build-lib", str(Path(tmp) / "build" / "lib")],
            capture_output=True,
            text=True,
        )
        hit = p.returncode != 0 and "X509_get_ext_d2i` without `GENERAL_NAMES_free`" in p.stdout
        print(
            f"[{'NEG-CAUGHT' if hit else 'NEG-MISSED'}] static-src gate: synthetic X509_get_ext_d2i leak without GENERAL_NAMES_free (Rule 3m)",
            flush=True,
        )
        if not hit:
            print(p.stdout, p.stderr, flush=True)
        ok &= hit
        ssl_ss.unlink()

        # 23. Hardcoded Linux 108 sun_path size in std/io/socket/sockaddr.ss
        sa_ss = src_std / "io" / "socket" / "sockaddr.ss"
        sa_ss.write_text(
            "(def (sockaddr->address sa) (let ((path (make-u8vector 108))) path))\n",
            encoding="utf-8",
        )
        p = subprocess.run(
            [sys.executable, str(STATIC_CHECK), "--build-lib", str(Path(tmp) / "build" / "lib")],
            capture_output=True,
            text=True,
        )
        hit = p.returncode != 0 and "hardcoded AF_UNIX sun_path size `108`" in p.stdout
        print(
            f"[{'NEG-CAUGHT' if hit else 'NEG-MISSED'}] static-src gate: synthetic hardcoded AF_UNIX 108 in sockaddr.ss (Rule 3m)",
            flush=True,
        )
        if not hit:
            print(p.stdout, p.stderr, flush=True)
        ok &= hit

    # 24-29. Rule 3k (struct-cas! + Scheme/C numeric memory orders), Rule 3n (BufferCache ___POLL),
    #        and Rule 3o (MOP/Interface atomic publication structural binding).
    with tempfile.TemporaryDirectory() as tmp:
        static_dir = Path(tmp) / "build" / "lib" / "static"
        static_dir.mkdir(parents=True)
        src_std = Path(tmp) / "src" / "std" / "control"
        src_std.mkdir(parents=True)
        src_rt = Path(tmp) / "src" / "gerbil" / "runtime"
        src_rt.mkdir(parents=True)

        # 24. Raw __atomic-struct-cas! in stdlib (regression test for `!` boundary bug)
        f24 = src_std / "synthetic_cas.ss"
        f24.write_text(
            "(def (bad ek) (__atomic-struct-cas! ek 8 0 1 3))\n",
            encoding="utf-8",
        )
        p = subprocess.run(
            [sys.executable, str(STATIC_CHECK), "--build-lib", str(Path(tmp) / "build" / "lib")],
            capture_output=True,
            text=True,
        )
        hit = p.returncode != 0 and "forbidden raw `(__atomic-struct-cas! ek 8 0 1 3)`" in p.stdout
        print(
            f"[{'NEG-CAUGHT' if hit else 'NEG-MISSED'}] static-src gate: synthetic raw __atomic-struct-cas! in stdlib (Rule 3k)",
            flush=True,
        )
        if not hit:
            print(p.stdout, p.stderr, flush=True)
        ok &= hit
        f24.unlink()

        # 25. Raw numeric Scheme memory-order literal on __atomic-slot-load
        f25 = src_std / "synthetic_ord.ss"
        f25.write_text(
            "(def (bad v) (__atomic-slot-load v 0 1))\n",
            encoding="utf-8",
        )
        p = subprocess.run(
            [sys.executable, str(STATIC_CHECK), "--build-lib", str(Path(tmp) / "build" / "lib")],
            capture_output=True,
            text=True,
        )
        hit = p.returncode != 0 and "forbidden raw numeric memory-order literal" in p.stdout
        print(
            f"[{'NEG-CAUGHT' if hit else 'NEG-MISSED'}] static-src gate: synthetic raw numeric Scheme memory order (Rule 3k)",
            flush=True,
        )
        if not hit:
            print(p.stdout, p.stderr, flush=True)
        ok &= hit
        f25.unlink()

        # 26. Raw numeric C memory-order literal inside ##c-code
        f26 = src_std / "synthetic_cord.ss"
        f26.write_text(
            '(def (bad p) (##c-code "___RESULT = ___atomic_word_load(___ARG1, 1);" p))\n',
            encoding="utf-8",
        )
        p = subprocess.run(
            [sys.executable, str(STATIC_CHECK), "--build-lib", str(Path(tmp) / "build" / "lib")],
            capture_output=True,
            text=True,
        )
        hit = p.returncode != 0 and "forbidden raw numeric C memory-order literal" in p.stdout
        print(
            f"[{'NEG-CAUGHT' if hit else 'NEG-MISSED'}] static-src gate: synthetic raw numeric C memory order in ##c-code (Rule 3k)",
            flush=True,
        )
        if not hit:
            print(p.stdout, p.stderr, flush=True)
        ok &= hit
        f26.unlink()

        # 27. Rule 3n ___POLL inside %buffer-shard-push-locked! in std__io__bio__cache.c
        f27 = static_dir / "std__io__bio__cache.c"
        f27.write_text(
            "#define ___PH_PROC ___H_std_2f_io_2f_bio_2f_cache_23__25_buffer_2d_shard_2d_push_2d_locked_21_\n"
            "___BEGIN_P_COD\n"
            "   ___POLL(1)\n"
            "___END_P_COD\n",
            encoding="utf-8",
        )
        p = subprocess.run(
            [sys.executable, str(STATIC_CHECK), "--build-lib", str(Path(tmp) / "build" / "lib")],
            capture_output=True,
            text=True,
        )
        hit = p.returncode != 0 and "___POLL found in BufferCache shard locked helper" in p.stdout
        print(
            f"[{'NEG-CAUGHT' if hit else 'NEG-MISSED'}] static-C gate: synthetic ___POLL in %buffer-shard-push-locked! (Rule 3n)",
            flush=True,
        )
        if not hit:
            print(p.stdout, p.stderr, flush=True)
        ok &= hit
        f27.unlink()

        # 28. Rule 3o in-place (set-cdr! subclasses ...) in gerbil/runtime/mop.ss
        f28 = src_rt / "mop.ss"
        f28.write_text(
            "(def (bad subclasses klass) (set-cdr! subclasses (cons klass (cdr subclasses))))\n",
            encoding="utf-8",
        )
        p = subprocess.run(
            [sys.executable, str(STATIC_CHECK), "--build-lib", str(Path(tmp) / "build" / "lib")],
            capture_output=True,
            text=True,
        )
        hit = p.returncode != 0 and "forbidden in-place `(set-cdr! subclasses ...)`" in p.stdout
        print(
            f"[{'NEG-CAUGHT' if hit else 'NEG-MISSED'}] static-src gate: synthetic in-place set-cdr! subclasses in mop.ss (Rule 3o)",
            flush=True,
        )
        if not hit:
            print(p.stdout, p.stderr, flush=True)
        ok &= hit
        f28.unlink()

        # 29. Rule 3o non-atomic (&class-type-interface ...) in gerbil/runtime/interface.ss
        f29 = src_rt / "interface.ss"
        f29.write_text(
            "(def (bad klass) (&class-type-interface klass))\n",
            encoding="utf-8",
        )
        p = subprocess.run(
            [sys.executable, str(STATIC_CHECK), "--build-lib", str(Path(tmp) / "build" / "lib")],
            capture_output=True,
            text=True,
        )
        hit = p.returncode != 0 and "forbidden non-atomic `(&class-type-interface ...)`" in p.stdout
        print(
            f"[{'NEG-CAUGHT' if hit else 'NEG-MISSED'}] static-src gate: synthetic non-atomic &class-type-interface in interface.ss (Rule 3o)",
            flush=True,
        )
        if not hit:
            print(p.stdout, p.stderr, flush=True)
        ok &= hit
        f29.unlink()

        # 30. Rule 3p: gerbil/core/contract.ss missing body-not-interrupts-enabled? propagation
        src_core = Path(tmp) / "src" / "gerbil" / "core"
        src_core.mkdir(parents=True, exist_ok=True)
        f30 = src_core / "contract.ss"
        f30.write_text("(defsyntax (def/c stx) stx)\n", encoding="utf-8")
        p = subprocess.run(
            [sys.executable, str(STATIC_CHECK), "--build-lib", str(Path(tmp) / "build" / "lib")],
            capture_output=True,
            text=True,
        )
        hit = p.returncode != 0 and "missing `body-not-interrupts-enabled?`" in p.stdout
        print(
            f"[{'NEG-CAUGHT' if hit else 'NEG-MISSED'}] static-src gate: contract.ss missing not-interrupts-enabled propagation (Rule 3p)",
            flush=True,
        )
        if not hit:
            print(p.stdout, p.stderr, flush=True)
        ok &= hit
        f30.unlink()

        # 31. Rule 3p: compiled outer wrapper has ___POLL despite (declare (not interrupts-enabled))
        src_sync = Path(tmp) / "src" / "std" / "sync"
        src_sync.mkdir(parents=True, exist_ok=True)
        f31_ss = src_sync / "synthetic_wrap.ss"
        f31_ss.write_text(
            "(def (%sync-ni-helper (v :- :vector))\n  (declare (not interrupts-enabled))\n  v)\n",
            encoding="utf-8",
        )
        f31_c = static_dir / "std__sync__synthetic_wrap.c"
        f31_c.write_text(
            "#define ___PH_PROC ___H_std_2f_sync_2f_synthetic__wrap_23__25_sync_2d_ni_2d_helper\n"
            "___BEGIN_P_COD\n"
            "   ___POLL(1)\n"
            "___END_P_COD\n",
            encoding="utf-8",
        )
        p = subprocess.run(
            [sys.executable, str(STATIC_CHECK), "--build-lib", str(Path(tmp) / "build" / "lib")],
            capture_output=True,
            text=True,
        )
        hit = p.returncode != 0 and "___POLL found in typed-def outer wrapper" in p.stdout
        print(
            f"[{'NEG-CAUGHT' if hit else 'NEG-MISSED'}] static-C+src gate: typed-def outer wrapper with ___POLL (Rule 3p)",
            flush=True,
        )
        if not hit:
            print(p.stdout, p.stderr, flush=True)
        ok &= hit
        f31_ss.unlink()
        f31_c.unlink()

        # 32. Rule 3q: mop.ss missing CoW raw-table-copy / __mop-method-epoch guard
        f32 = src_rt / "mop.ss"
        f32.write_text("(def (bind-method! k id p) (symbolic-table-set! k id p))\n", encoding="utf-8")
        p = subprocess.run(
            [sys.executable, str(STATIC_CHECK), "--build-lib", str(Path(tmp) / "build" / "lib")],
            capture_output=True,
            text=True,
        )
        hit = p.returncode != 0 and "missing CoW `raw-table-copy` method-table publication" in p.stdout
        print(
            f"[{'NEG-CAUGHT' if hit else 'NEG-MISSED'}] static-src gate: mop.ss missing CoW/epoch guard (Rule 3q)",
            flush=True,
        )
        if not hit:
            print(p.stdout, p.stderr, flush=True)
        ok &= hit
        f32.unlink()

        # 33. Rule 3q: interface.ss missing epoch-guarded __prototype-table-cache-if-epoch!
        f33 = src_rt / "interface.ss"
        f33.write_text("(def (create-prototype d k o) (__prototype-table-set! k d o))\n", encoding="utf-8")
        p = subprocess.run(
            [sys.executable, str(STATIC_CHECK), "--build-lib", str(Path(tmp) / "build" / "lib")],
            capture_output=True,
            text=True,
        )
        hit = p.returncode != 0 and "missing epoch-guarded `__prototype-table-cache-if-epoch!`" in p.stdout
        print(
            f"[{'NEG-CAUGHT' if hit else 'NEG-MISSED'}] static-src gate: interface.ss missing epoch prototype guard (Rule 3q)",
            flush=True,
        )
        if not hit:
            print(p.stdout, p.stderr, flush=True)
        ok &= hit
        f33.unlink()

        # 34. Rule 3q: table.ss __raw-table-rehash! swapping backing vector before populating
        f34 = src_rt / "table.ss"
        f34.write_text(
            "(def (__raw-table-rehash! tab)\n"
            "  (let ((new-table (make-vector 16 #f)))\n"
            "    (set! (&raw-table-table tab) new-table)\n"
            "    (__table-set! new-table 0 eq-hash eq? 'a 1 void void)))\n",
            encoding="utf-8",
        )
        p = subprocess.run(
            [sys.executable, str(STATIC_CHECK), "--build-lib", str(Path(tmp) / "build" / "lib")],
            capture_output=True,
            text=True,
        )
        hit = p.returncode != 0 and "`__raw-table-rehash!` must populate `new-table` completely" in p.stdout
        print(
            f"[{'NEG-CAUGHT' if hit else 'NEG-MISSED'}] static-src gate: table.ss early swap in __raw-table-rehash! (Rule 3q)",
            flush=True,
        )
        if not hit:
            print(p.stdout, p.stderr, flush=True)
        ok &= hit
        f34.unlink()

        # 35. Rule 3q: hash.ss missing scoped Locker hooks or held-guarded fallback
        f35 = src_rt / "hash.ss"
        f35.write_text("(def (__with-locker-dynamic l b e t) (dynamic-wind b t e))\n", encoding="utf-8")
        p = subprocess.run(
            [sys.executable, str(STATIC_CHECK), "--build-lib", str(Path(tmp) / "build" / "lib")],
            capture_output=True,
            text=True,
        )
        hit = p.returncode != 0 and "`locked-hash-table` missing scoped `'Locker::with-{read,write}-lock`" in p.stdout
        print(
            f"[{'NEG-CAUGHT' if hit else 'NEG-MISSED'}] static-src gate: hash.ss missing scoped Locker hooks (Rule 3q)",
            flush=True,
        )
        if not hit:
            print(p.stdout, p.stderr, flush=True)
        ok &= hit
        f35.unlink()

        # 36. Rule 3r: eval.ss in-place (hash-put! __core ...) instead of CoW raw-table-copy
        f36 = src_rt / "eval.ss"
        f36.write_text("(def __core (make-hash-table-eq))\n(def (__core-bind-syntax! id e) (hash-put! __core id e))\n", encoding="utf-8")
        p = subprocess.run(
            [sys.executable, str(STATIC_CHECK), "--build-lib", str(Path(tmp) / "build" / "lib")],
            capture_output=True,
            text=True,
        )
        hit = p.returncode != 0 and "`__core` syntax table must use CoW `raw-table-copy`" in p.stdout
        print(
            f"[{'NEG-CAUGHT' if hit else 'NEG-MISSED'}] static-src gate: eval.ss in-place __core mutation (Rule 3r)",
            flush=True,
        )
        if not hit:
            print(p.stdout, p.stderr, flush=True)
        ok &= hit
        f36.unlink()

        # 37. Rule 3r: init.ss missing atomic DCLP once-init guards
        f37 = src_rt / "init.ss"
        f37.write_text("(def __expander-loaded #f)\n(def (gerbil-load-expander!) (unless __expander-loaded (set! __expander-loaded #t)))\n", encoding="utf-8")
        p = subprocess.run(
            [sys.executable, str(STATIC_CHECK), "--build-lib", str(Path(tmp) / "build" / "lib")],
            capture_output=True,
            text=True,
        )
        hit = p.returncode != 0 and "`gerbil-runtime-init!` / `gerbil-load-expander!` must use atomic DCLP" in p.stdout
        print(
            f"[{'NEG-CAUGHT' if hit else 'NEG-MISSED'}] static-src gate: init.ss unprotected once-init (Rule 3r)",
            flush=True,
        )
        if not hit:
            print(p.stdout, p.stderr, flush=True)
        ok &= hit
        f37.unlink()

        # 38. Rule 3r: thread.ss global __thread-locals-mutex / defmutable* unhandled-actor-exception-hook
        f38 = src_rt / "thread.ss"
        f38.write_text("(def __thread-locals-mutex (make-mutex 'tl))\n(defmutable* unhandled-actor-exception-hook #f :? :procedure)\n", encoding="utf-8")
        p = subprocess.run(
            [sys.executable, str(STATIC_CHECK), "--build-lib", str(Path(tmp) / "build" / "lib")],
            capture_output=True,
            text=True,
        )
        hit = (
            p.returncode != 0
            and "`thread-local-table` must use 256B-isolated sharded inline locks" in p.stdout
            and "`unhandled-actor-exception-hook` must use atomic cell" in p.stdout
        )
        print(
            f"[{'NEG-CAUGHT' if hit else 'NEG-MISSED'}] static-src gate: thread.ss global mutex & non-atomic hook (Rule 3r)",
            flush=True,
        )
        if not hit:
            print(p.stdout, p.stderr, flush=True)
        ok &= hit
        f38.unlink()

        # 39. Rule 3r: wg.ss missing async-abort wakeup relay / SMP-gated zero-RMW spin
        f39 = src_sync / "wg.ss"
        f39.write_text("(def (worker wg) (unwind-protect (void) (%wg-spin-leave! wg #f)))\n", encoding="utf-8")
        p = subprocess.run(
            [sys.executable, str(STATIC_CHECK), "--build-lib", str(Path(tmp) / "build" / "lib")],
            capture_output=True,
            text=True,
        )
        hit = p.returncode != 0 and "`WG` worker must use `%wg-spin-leave-and-relay!`" in p.stdout
        print(
            f"[{'NEG-CAUGHT' if hit else 'NEG-MISSED'}] static-src gate: wg.ss missing abort relay / zero-RMW spin (Rule 3r)",
            flush=True,
        )
        if not hit:
            print(p.stdout, p.stderr, flush=True)
        ok &= hit
        f39.unlink()

        # 40. Rule 3r: rwlock.ss missing 3-bit cells[0] lock-free write fast path / bit-2 reader_waiting
        f40 = src_sync / "rwlock.ss"
        f40.write_text("(def (rwlock-write-lock! rw) (with-internal-mutex-cancellable! rw.mx (void)))\n", encoding="utf-8")
        p = subprocess.run(
            [sys.executable, str(STATIC_CHECK), "--build-lib", str(Path(tmp) / "build" / "lib")],
            capture_output=True,
            text=True,
        )
        hit = p.returncode != 0 and "`RWLock` must bind 3-bit `cells[0]` lock-free write fast path" in p.stdout
        print(
            f"[{'NEG-CAUGHT' if hit else 'NEG-MISSED'}] static-src gate: rwlock.ss missing 3-bit write fast path (Rule 3r)",
            flush=True,
        )
        if not hit:
            print(p.stdout, p.stderr, flush=True)
        ok &= hit
        f40.unlink()

        # 41. Rule 3r: completion.ss unconditional spin without ##current-vm-processor-count gate
        f41 = src_sync / "completion.ss"
        f41.write_text("(def (%completion-wait-slow! c tm o) (let poll ((k 16)) (if (fx> k 0) (poll (fx- k 1)) #f)))\n", encoding="utf-8")
        p = subprocess.run(
            [sys.executable, str(STATIC_CHECK), "--build-lib", str(Path(tmp) / "build" / "lib")],
            capture_output=True,
            text=True,
        )
        hit = p.returncode != 0 and "adaptive spin must be gated on `##current-vm-processor-count`" in p.stdout
        print(
            f"[{'NEG-CAUGHT' if hit else 'NEG-MISSED'}] static-src gate: completion.ss ungated spin on p1 (Rule 3r)",
            flush=True,
        )
        if not hit:
            print(p.stdout, p.stderr, flush=True)
        ok &= hit
        f41.unlink()

        # 42. Rule 3s: atom.ss blind struct-atomic-set! on Atom.val / missing %AtomManaged promotion
        f42 = src_sync / "atom.ss"
        f42.write_text("(def (reset! a v) (struct-atomic-set! Atom a val v release))\n", encoding="utf-8")
        p = subprocess.run(
            [sys.executable, str(STATIC_CHECK), "--build-lib", str(Path(tmp) / "build" / "lib")],
            capture_output=True,
            text=True,
        )
        hit = p.returncode != 0 and "`Atom` must bind monotonic `%AtomManaged` promotion" in p.stdout
        print(
            f"[{'NEG-CAUGHT' if hit else 'NEG-MISSED'}] static-src gate: atom.ss blind store / missing %AtomManaged (Rule 3s)",
            flush=True,
        )
        if not hit:
            print(p.stdout, p.stderr, flush=True)
        ok &= hit
        f42.unlink()

        # 43. Rule 3s: channel.ss unwind-protect / eager mutex in SMP branch
        f43 = src_sync / "channel.ss"
        f43.write_text("(def (channel-get ch) (unwind-protect (void) (void)))\n", encoding="utf-8")
        p = subprocess.run(
            [sys.executable, str(STATIC_CHECK), "--build-lib", str(Path(tmp) / "build" / "lib")],
            capture_output=True,
            text=True,
        )
        hit = p.returncode != 0 and "SMP `Channel` must bind lazy `%ch-ensure-sync!`" in p.stdout
        print(
            f"[{'NEG-CAUGHT' if hit else 'NEG-MISSED'}] static-src gate: channel.ss unwind-protect / missing lazy sync (Rule 3s)",
            flush=True,
        )
        if not hit:
            print(p.stdout, p.stderr, flush=True)
        ok &= hit
        f43.unlink()

        # 44. Rule 3s: actor/interaction.ss missing atomic inbox-seq adaptive spin
        src_actor = Path(tmp) / "src" / "std" / "actor"
        src_actor.mkdir(parents=True, exist_ok=True)
        f44 = src_actor / "interaction.ss"
        f44.write_text("(def (mailbox-next-blocking!) (void))\n", encoding="utf-8")
        p = subprocess.run(
            [sys.executable, str(STATIC_CHECK), "--build-lib", str(Path(tmp) / "build" / "lib")],
            capture_output=True,
            text=True,
        )
        hit = p.returncode != 0 and "actor mailbox must bind atomic `inbox-seq`" in p.stdout
        print(
            f"[{'NEG-CAUGHT' if hit else 'NEG-MISSED'}] static-src gate: actor/interaction.ss missing inbox-seq spin (Rule 3s)",
            flush=True,
        )
        if not hit:
            print(p.stdout, p.stderr, flush=True)
        ok &= hit
        f44.unlink()

        # 45. Rule 3s: table.ss non-atomic gc-table publication
        f45 = src_rt / "table.ss"
        f45.write_text("(def (__gc-table-rehash! tab) (set! (&gc-table-gcht tab) #f))\n", encoding="utf-8")
        p = subprocess.run(
            [sys.executable, str(STATIC_CHECK), "--build-lib", str(Path(tmp) / "build" / "lib")],
            capture_output=True,
            text=True,
        )
        hit = p.returncode != 0 and "`gc-table` (`__gc-table-e` / `__gc-table-rehash!`) must publish" in p.stdout
        print(
            f"[{'NEG-CAUGHT' if hit else 'NEG-MISSED'}] static-src gate: table.ss non-atomic gc-table publish (Rule 3s)",
            flush=True,
        )
        if not hit:
            print(p.stdout, p.stderr, flush=True)
        ok &= hit
        f45.unlink()

        # 46. Rule 3s: log/level.ss mutex-locked log-level reads without CoW snapshot
        src_log = Path(tmp) / "src" / "std" / "log"
        src_log.mkdir(parents=True, exist_ok=True)
        f46 = src_log / "level.ss"
        f46.write_text("(def (default-log-level) (do-with-lock __log-levels-mx __default-level))\n", encoding="utf-8")
        p = subprocess.run(
            [sys.executable, str(STATIC_CHECK), "--build-lib", str(Path(tmp) / "build" / "lib")],
            capture_output=True,
            text=True,
        )
        hit = p.returncode != 0 and "`default-log-level` / `user-log-level` must read wait-free atomic" in p.stdout
        print(
            f"[{'NEG-CAUGHT' if hit else 'NEG-MISSED'}] static-src gate: log/level.ss missing CoW snapshot (Rule 3s)",
            flush=True,
        )
        if not hit:
            print(p.stdout, p.stderr, flush=True)
        ok &= hit
        f46.unlink()

        # 47. Rule 3s: compiler/optimize-top.ss shared immutable table using gc-table make-hash-table-eq
        src_comp = Path(tmp) / "src" / "gerbil" / "compiler"
        src_comp.mkdir(parents=True, exist_ok=True)
        f47 = src_comp / "optimize-top.ss"
        f47.write_text("(def basic-expression-type-annotations (make-hash-table-eq))\n", encoding="utf-8")
        p = subprocess.run(
            [sys.executable, str(STATIC_CHECK), "--build-lib", str(Path(tmp) / "build" / "lib")],
            capture_output=True,
            text=True,
        )
        hit = p.returncode != 0 and "shared immutable symbol dispatch table must use pure read-only" in p.stdout
        print(
            f"[{'NEG-CAUGHT' if hit else 'NEG-MISSED'}] static-src gate: optimize-top.ss gc-table global (Rule 3s)",
            flush=True,
        )
        if not hit:
            print(p.stdout, p.stderr, flush=True)
        ok &= hit
        f47.unlink()

        # 48. Synthetic Rule 3m strict-aliasing cast *(double*)___arg1 in def-C rejected
        f48 = Path(tmp) / "src" / "std" / "io" / "bio" / "synthetic_ub.ss"
        f48.parent.mkdir(parents=True, exist_ok=True)
        f48.write_text(
            '(def-C (__bad (buf :- :u8vector)) => :flonum "({double r = *(double*)___arg1; r;})")\n',
            encoding="utf-8",
        )
        p = subprocess.run(
            [sys.executable, str(STATIC_CHECK), "--build-lib", str(Path(tmp) / "build" / "lib")],
            capture_output=True,
            text=True,
        )
        hit = p.returncode != 0 and "forbidden unaligned/strict-aliasing pointer deref" in p.stdout
        print(
            f"[{'NEG-CAUGHT' if hit else 'NEG-MISSED'}] static-src gate: def-C *(double*)___arg1 strict-aliasing UB (Rule 3m)",
            flush=True,
        )
        if not hit:
            print(p.stdout, p.stderr, flush=True)
        ok &= hit
        f48.unlink()

        # 49. Synthetic Rule 3t rwlock.ss eager make-mutex in :init! rejected
        f49 = Path(tmp) / "src" / "std" / "sync" / "rwlock.ss"
        f49.parent.mkdir(parents=True, exist_ok=True)
        f49.write_text(
            "(defmethod {:init! RWLock} (lambda (self) (set! self.mx (make-mutex 'rw))))\n"
            "(def (%rwlock-try-write-fast! rw) (__atomic-fx-fetch-ior! cells 0 4 4) (__atomic-fx-fetch-and! cells 0 -5 2))\n",
            encoding="utf-8",
        )
        p = subprocess.run(
            [sys.executable, str(STATIC_CHECK), "--build-lib", str(Path(tmp) / "build" / "lib")],
            capture_output=True,
            text=True,
        )
        hit = p.returncode != 0 and "must lazily CAS-install `sync` via `%rwlock-ensure-sync!`" in p.stdout
        print(
            f"[{'NEG-CAUGHT' if hit else 'NEG-MISSED'}] static-src gate: rwlock.ss eager mutex in :init! (Rule 3t)",
            flush=True,
        )
        if not hit:
            print(p.stdout, p.stderr, flush=True)
        ok &= hit
        f49.unlink()

        # 50. Synthetic Rule 3t handlers/file.ss mutex-locked caching-file-handler rejected
        f50 = Path(tmp) / "src" / "std" / "net" / "http" / "server" / "handlers" / "file.ss"
        f50.parent.mkdir(parents=True, exist_ok=True)
        f50.write_text(
            "(def (new-caching-file-handler p) (make-caching-file-handler p #f #f (make-mutex 'cfh)))\n"
            "(def (f self) (do-with-lock self.mx (set! self.cache #f)))\n",
            encoding="utf-8",
        )
        p = subprocess.run(
            [sys.executable, str(STATIC_CHECK), "--build-lib", str(Path(tmp) / "build" / "lib")],
            capture_output=True,
            text=True,
        )
        hit = p.returncode != 0 and "must publish immutable `%FileCacheEntry`" in p.stdout
        print(
            f"[{'NEG-CAUGHT' if hit else 'NEG-MISSED'}] static-src gate: handlers/file.ss mutex caching-file-handler (Rule 3t)",
            flush=True,
        )
        if not hit:
            print(p.stdout, p.stderr, flush=True)
        ok &= hit
        f50.unlink()

        # 51. Synthetic Rule 3t mime/struct.ss RWLock mutable table rejected
        f51 = Path(tmp) / "src" / "std" / "net" / "mime" / "struct.ss"
        f51.parent.mkdir(parents=True, exist_ok=True)
        f51.write_text(
            "(def __mime-lock (make-rwlock 'mime-types))\n(def mime-types (make-hash-table))\n",
            encoding="utf-8",
        )
        p = subprocess.run(
            [sys.executable, str(STATIC_CHECK), "--build-lib", str(Path(tmp) / "build" / "lib")],
            capture_output=True,
            text=True,
        )
        hit = p.returncode != 0 and "MIME registry must use wait-free atomic CoW `%MimeSnapshot`" in p.stdout
        print(
            f"[{'NEG-CAUGHT' if hit else 'NEG-MISSED'}] static-src gate: mime/struct.ss RWLock mutable table (Rule 3t)",
            flush=True,
        )
        if not hit:
            print(p.stdout, p.stderr, flush=True)
        ok &= hit
        f51.unlink()

        # 52. Synthetic Rule 3t mime/types.ss unlocked direct hash-get rejected
        f52 = Path(tmp) / "src" / "std" / "net" / "mime" / "types.ss"
        f52.parent.mkdir(parents=True, exist_ok=True)
        f52.write_text(
            "(def (get-mime-type name) (hash-get mime-types name))\n",
            encoding="utf-8",
        )
        p = subprocess.run(
            [sys.executable, str(STATIC_CHECK), "--build-lib", str(Path(tmp) / "build" / "lib")],
            capture_output=True,
            text=True,
        )
        hit = p.returncode != 0 and "MIME lookup functions must read via wait-free `lookup-mime-type`" in p.stdout
        print(
            f"[{'NEG-CAUGHT' if hit else 'NEG-MISSED'}] static-src gate: mime/types.ss unlocked hash-get race (Rule 3t)",
            flush=True,
        )
        if not hit:
            print(p.stdout, p.stderr, flush=True)
        ok &= hit
        f52.unlink()

        # 53. Synthetic Rule 3t http/common/ioutil.ss linear memv scan rejected
        f53 = Path(tmp) / "src" / "std" / "net" / "http" / "common" / "ioutil.ss"
        f53.parent.mkdir(parents=True, exist_ok=True)
        f53.write_text(
            "(def standard-methods (hash (\"GET\" #t)))\n"
            "(def (bad next) (memv next '(33 35)))\n",
            encoding="utf-8",
        )
        p = subprocess.run(
            [sys.executable, str(STATIC_CHECK), "--build-lib", str(Path(tmp) / "build" / "lib")],
            capture_output=True,
            text=True,
        )
        hit = p.returncode != 0 and "HTTP/1.1 parser must use O(1) `+http-tchar-table+`" in p.stdout
        print(
            f"[{'NEG-CAUGHT' if hit else 'NEG-MISSED'}] static-src gate: http/common/ioutil.ss linear memv scan (Rule 3t)",
            flush=True,
        )
        if not hit:
            print(p.stdout, p.stderr, flush=True)
        ok &= hit
        f53.unlink()

        # 54. Synthetic Rule 3t bio/writer.ss buffer-cache float alloc / wrong basic-input-buffer type rejected
        f54 = Path(tmp) / "src" / "std" / "io" / "bio" / "writer.ss"
        f54.parent.mkdir(parents=True, exist_ok=True)
        f54.write_text(
            "(def (bio-write-string-utf8 (bio : basic-input-buffer) s a b) (buffer-cache.get 8))\n",
            encoding="utf-8",
        )
        p = subprocess.run(
            [sys.executable, str(STATIC_CHECK), "--build-lib", str(Path(tmp) / "build" / "lib")],
            capture_output=True,
            text=True,
        )
        hit = p.returncode != 0 and "`bio/writer.ss` must type `basic-output-buffer`" in p.stdout
        print(
            f"[{'NEG-CAUGHT' if hit else 'NEG-MISSED'}] static-src gate: bio/writer.ss buffer-cache float / input-buffer type bug (Rule 3t)",
            flush=True,
        )
        if not hit:
            print(p.stdout, p.stderr, flush=True)
        ok &= hit
        f54.unlink()

    return ok


def verify_tlc_profile(
    tmp_dir: Path,
    params: ModelParams,
    suffix: str,
    *,
    run_negatives: bool,
    workers: int = 4,
) -> bool:
    _tlc_fn = globals()["run_tlc"]
    tlc_jobs: list[tuple[tuple, dict]] = []

    def run_tlc(*a, **kw) -> bool:
        tlc_jobs.append((a, kw))
        return True

    ok = True
    nursery_qnt = instantiate_model(
        tmp_dir, "nursery_tgroup_teardown", {"N_PEERS": params.nursery_peers}, suffix
    )
    connpool_qnt = instantiate_model(
        tmp_dir,
        "connpool_parallel_connect",
        {"N_WORKERS": params.connpool_workers, "MAX_CAP": params.connpool_cap},
        suffix,
    )
    channel_qnt = instantiate_model(
        tmp_dir,
        "channel_dekker_wakeup",
        {
            "N_PRODS": params.channel_prods,
            "N_CONSS": params.channel_conss,
            "CAP": params.channel_cap,
        },
        suffix,
    )
    rwlock_qnt = instantiate_model(
        tmp_dir,
        "rwlock_striped_abort",
        {"N_READERS": params.rwlock_readers, "N_WRITERS": params.rwlock_writers},
        suffix,
    )
    compl_qnt = instantiate_model(
        tmp_dir,
        "completion_dekker_abandon",
        {"N_WAITERS": params.compl_waiters, "N_POSTERS": params.compl_posters},
        suffix,
    )
    sem_qnt = instantiate_model(
        tmp_dir,
        "semaphore_dekker_relay",
        {"N_WORKERS": params.sem_workers, "MAX_PERMITS": params.sem_permits},
        suffix,
    )
    mailbox_qnt = instantiate_model(
        tmp_dir,
        "actor_mailbox_owned",
        {"N_SENDERS": params.mailbox_senders},
        suffix,
    )
    spinlock_qnt = instantiate_model(
        tmp_dir,
        "spinlock_stwgc_abort",
        {"N_WORKERS": params.spinlock_workers},
        suffix,
    )
    withlock_qnt = instantiate_model(
        tmp_dir,
        "runtime_with_lock_abort",
        {"N_WORKERS": params.withlock_workers},
        suffix,
    )
    loader_qnt = instantiate_model(
        tmp_dir,
        "runtime_loader_once",
        {"N_LOADERS": params.loader_workers},
        suffix,
    )
    socket_qnt = instantiate_model(
        tmp_dir,
        "socket_close_wait_io",
        {"N_IO_WORKERS": params.sock_io_workers, "N_CLOSERS": params.sock_closers},
        suffix,
    )
    httpd_qnt = instantiate_model(
        tmp_dir,
        "httpd_lifecycle_abort",
        {"N_CONNS": params.httpd_conns, "N_STOPPERS": params.httpd_stoppers},
        suffix,
    )
    comp_qnt = instantiate_model(
        tmp_dir,
        "compile_executor_pool",
        {"N_WORKERS": params.comp_workers, "N_JOBS": params.comp_jobs},
        suffix,
    )
    ffi_qnt = instantiate_model(
        tmp_dir,
        "ffi_handle_lifetime",
        {"N_USERS": params.ffi_users, "N_CLOSERS": params.ffi_closers},
        suffix,
    )
    stmt_qnt = instantiate_model(
        tmp_dir,
        "statement_cache_pool",
        {"N_WORKERS": params.stmt_workers, "N_CLOSERS": params.stmt_closers},
        suffix,
    )
    repl_qnt = instantiate_model(
        tmp_dir,
        "repl_server_lifecycle",
        {"N_CLIENTS": params.repl_clients, "N_STOPPERS": params.repl_stoppers},
        suffix,
    )
    atomic_qnt = instantiate_model(
        tmp_dir,
        "atomic_slot_ownership",
        {"N_READERS": params.atomic_readers, "N_CLOSERS": params.atomic_closers},
        suffix,
    )
    condvar_qnt = instantiate_model(
        tmp_dir,
        "unified_condvar_wait_protocol",
        {"N_WAITERS": params.condvar_waiters, "N_SIGNALERS": params.condvar_signalers},
        suffix,
    )
    upgrade_qnt = instantiate_model(
        tmp_dir,
        "native_resource_upgrade_lifecycle",
        {"N_CLOSERS": params.upgrade_closers},
        suffix,
    )
    local_nursery_qnt = instantiate_model(
        tmp_dir,
        "local_nursery_still_escape",
        {"N_SECTIONS": params.local_nursery_sections, "N_STILL": params.local_nursery_stills},
        suffix,
    )
    stack_mig_qnt = instantiate_model(
        tmp_dir,
        "smp_stack_parked_migration",
        {"N_PROCS": params.stack_mig_procs},
        suffix,
    )
    ensemble_qnt = instantiate_model(
        tmp_dir,
        "ensemble_wait_relock_lifecycle",
        {"N_WORKERS": params.ensemble_workers},
        suffix,
    )
    signal_qnt = instantiate_model(
        tmp_dir,
        "signal_selfpipe_dispatch",
        {"N_SIGNALS": params.signal_count},
        suffix,
    )
    file_io_qnt = instantiate_model(
        tmp_dir,
        "file_device_close_aba",
        {"N_IO": params.file_io_workers, "N_CLOSERS": params.file_io_closers},
        suffix,
    )
    mop_cache_qnt = instantiate_model(
        tmp_dir,
        "mop_class_cache_publication",
        {"N_READERS": params.mop_readers, "N_WRITERS": params.mop_writers},
        suffix,
    )
    bshard_qnt = instantiate_model(
        tmp_dir,
        "buffer_shard_cache_lifecycle",
        {"N_WORKERS": params.bshard_workers, "SHARD_CAP": params.bshard_cap},
        suffix,
    )
    locked_ht_qnt = instantiate_model(
        tmp_dir,
        "locked_hashtable_scoped_locker",
        {"N_READERS": params.locked_ht_readers, "N_WRITERS": params.locked_ht_writers},
        suffix,
    )
    wg_qnt = instantiate_model(
        tmp_dir,
        "wg_zero_rmw_parker",
        {"N_WORKERS": params.wg_workers, "N_TASKS": params.wg_tasks},
        suffix,
    )
    rt_globals_qnt = instantiate_model(
        tmp_dir,
        "runtime_globals_once_cow",
        {"N_THREADS": params.rt_globals_threads},
        suffix,
    )
    atom_prom_qnt = instantiate_model(
        tmp_dir,
        "atom_managed_promotion",
        {"N_WRITERS": params.atom_writers, "N_MANAGERS": params.atom_managers},
        suffix,
    )
    cow_fcache_qnt = instantiate_model(
        tmp_dir,
        "cow_file_cache",
        {"N_READERS": params.cow_fcache_readers, "N_UPDATES": params.cow_fcache_updates},
        suffix,
    )

    n_tag = f"nursery[{params.label},scopes={params.nursery_peers + 1}]"
    c_tag = f"connpool[{params.label},w={params.connpool_workers},cap={params.connpool_cap}]"
    ch_tag = f"channel[{params.label},{params.channel_prods}P+{params.channel_conss}C,cap={params.channel_cap}]"
    rw_tag = f"rwlock[{params.label},{params.rwlock_readers}R+{params.rwlock_writers}W]"
    cm_tag = f"completion[{params.label},{params.compl_waiters}W+{params.compl_posters}P]"
    sm_tag = f"semaphore[{params.label},w={params.sem_workers},p={params.sem_permits}]"
    mb_tag = f"actor_mailbox[{params.label},s={params.mailbox_senders}+1R]"
    sp_tag = f"spinlock[{params.label},w={params.spinlock_workers}+GC]"
    wl_tag = f"runtime_with_lock[{params.label},w={params.withlock_workers}]"
    ld_tag = f"runtime_loader[{params.label},l={params.loader_workers}]"
    sk_tag = f"socket_close_io[{params.label},{params.sock_io_workers}W+{params.sock_closers}C]"
    ht_tag = f"httpd_lifecycle[{params.label},{params.httpd_conns}C+{params.httpd_stoppers}S]"
    ce_tag = f"compile_executor[{params.label},{params.comp_workers}W+{params.comp_jobs}J]"
    ff_tag = f"ffi_handle[{params.label},{params.ffi_users}U+{params.ffi_closers}C]"
    sc_tag = f"statement_cache[{params.label},{params.stmt_workers}W+{params.stmt_closers}C]"
    rp_tag = f"repl_lifecycle[{params.label},{params.repl_clients}C+{params.repl_stoppers}S]"
    at_tag = f"atomic_slot[{params.label},{params.atomic_readers}R+{params.atomic_closers}C]"
    cv_tag = f"unified_condvar[{params.label},{params.condvar_waiters}W+{params.condvar_signalers}S]"
    up_tag = f"native_upgrade[{params.label},1O+{params.upgrade_closers}C]"

    # 1. Nursery / tgroup teardown
    ok &= run_tlc(nursery_qnt, n_tag, "initFixed", "safe", temporal="progress")
    if run_negatives:
        for neg_init in (
            "initBugA_SafeSentinel",
            "initBugB_DoubleTeardown",
            "initBugC_LeakTgroup",
            "initBugD_OrphanOnAbort",
        ):
            ok &= run_tlc(nursery_qnt, n_tag, neg_init, "safe", expect_fail=True)

    # 2. ConnectionPool parallel-connect
    ok &= run_tlc(connpool_qnt, c_tag, "initFixed", "safe", temporal="progress")
    if run_negatives:
        for neg_init in (
            "initBug_NoPendingReserve",
            "initBug_NoAbortRelease",
            "initBug_CommitAfterClose",
            "initBug_NoAbortForward",
        ):
            ok &= run_tlc(connpool_qnt, c_tag, neg_init, "safe", expect_fail=True)

    # 3. Channel Dekker SeqCst wakeup, lazy sync close visibility & abort-forwarding
    ch_temporal = "progress" if (params.channel_prods + params.channel_conss) <= 4 else None
    ok &= run_tlc(channel_qnt, ch_tag, "initFixed", "safe", temporal=ch_temporal)
    if run_negatives:
        for neg_init in (
            "initBug_SkipDekkerRecheck",
            "initBug_SkipPostWakeDec",
            "initBug_NoAbortForward",
            "initBug_CloseSkipsSyncCheck",
            "initBug_ParkWithoutSyncInit",
        ):
            ok &= run_tlc(channel_qnt, ch_tag, neg_init, "safe", expect_fail=True)

    # 4. Striped RWLock Dekker, 3-bit lock-free write fast path, writer-abort forwarding & inverse-scope safety
    ok &= run_tlc(rwlock_qnt, rw_tag, "initFixed", "safe", temporal="progress")
    if run_negatives:
        for neg_init in (
            "initBug_WriterAbortNoForward",
            "initBug_SkipDekkerRollback",
            "initBug_ClearWaitingBeforeActive",
            "initBug_AnonMxHandoffLeak",
            "initBug_ClearHeldBoxBeforeUnlock",
            "initBug_InverseUnlockBeforeHandler",
            "initBug_FastWriteIgnoresReaderWaitBit",
            "initBug_SlowWriteChecksWriterFieldNotBit0",
            "initBug_PublishBitBeforeSync",
            "initBug_FastUnlockSkipSyncWake",
        ):
            ok &= run_tlc(rwlock_qnt, rw_tag, neg_init, "safe", expect_fail=True)

    # 5. Completion Dekker abandon wakeup & async-abort waiter registration
    ok &= run_tlc(compl_qnt, cm_tag, "initFixed", "safe", temporal="progress")
    if run_negatives:
        for neg_init in (
            "initBug_AbandonNoWake",
            "initBug_AbortLeaksWaiters",
        ):
            ok &= run_tlc(compl_qnt, cm_tag, neg_init, "safe", expect_fail=True)

    # 6. Semaphore permit conservation & async-abort wakeup relay
    ok &= run_tlc(sem_qnt, sm_tag, "initFixed", "safe", temporal="progress")
    if run_negatives:
        for neg_init in (
            "initBug_NoAbortRelay",
            "initBug_AbortLeaksWaiters",
            "initBug_PermitOverAcquire",
        ):
            ok &= run_tlc(sem_qnt, sm_tag, neg_init, "safe", expect_fail=True)

    # 7. Actor mailbox mixed-ownership owned-mx guard, inbox-seq SMP spin & strict DRF needSignal wakeup
    ok &= run_tlc(mailbox_qnt, mb_tag, "initFixed", "safe", temporal="progress")
    if run_negatives:
        for neg_init in (
            "initBug_AnonRecvHandoffLeak",
            "initBug_SkipNeedSignalSet",
            "initBug_AbandonBlocksSender",
            "initBug_SpinSkipsFifoRecheck",
            "initBug_SeqSkipCvSignal",
        ):
            ok &= run_tlc(mailbox_qnt, mb_tag, neg_init, "safe", expect_fail=True)

    # 8. SpinLock STW-GC safepoint & async-abort atomic held-box scope safety
    ok &= run_tlc(spinlock_qnt, sp_tag, "initFixed", "safe", temporal="progress")
    if run_negatives:
        for neg_init in (
            "initBug_NoSpinPollGcDeadlock",
            "initBug_LockBeforeHandlerLeak",
            "initBug_NoHeldBoxDoubleUnlock",
        ):
            ok &= run_tlc(spinlock_qnt, sp_tag, neg_init, "safe", expect_fail=True)

    # 9. Runtime with-lock / with-dynamic-lock owned-mutex handoff & post-unlock abort safety
    ok &= run_tlc(withlock_qnt, wl_tag, "initFixed", "safe", temporal="progress")
    if run_negatives:
        for neg_init in (
            "initBug_LockBeforeHandlerLeak",
            "initBug_PostUnlockDoubleUnlockStealsPeer",
            "initBug_HandoffAbortMissesOwnedMx",
        ):
            ok &= run_tlc(withlock_qnt, wl_tag, neg_init, "safe", expect_fail=True)

    # 10. Runtime single-flight module loader / __eval-import abort & broadcast safety
    ok &= run_tlc(loader_qnt, ld_tag, "initFixed", "safe", temporal="progress")
    if run_negatives:
        for neg_init in (
            "initBug_AbortBeforeCatchStrandsLoading",
            "initBug_SkipBroadcastOnError",
            "initBug_BareMutexLeakOnFindError",
        ):
            ok &= run_tlc(loader_qnt, ld_tag, neg_init, "safe", expect_fail=True)

    # 11. OSDevice / basic-socket / ssl-socket concurrent wait-io vs close & half-close safety
    ok &= run_tlc(socket_qnt, sk_tag, "initFixed", "safe", temporal="progress")
    if run_negatives:
        for neg_init in (
            "initBug_ReadRawAfterUnlock",
            "initBug_NonAtomicDeviceClose",
            "initBug_ReleaseSslBeforeClear",
            "initBug_HalfCloseNoStageOrWake",
        ):
            ok &= run_tlc(socket_qnt, sk_tag, neg_init, "safe", expect_fail=True)

    # 12. HTTP server lifecycle, owned-mutex drain, listener/handler registration & abort safety
    ok &= run_tlc(httpd_qnt, ht_tag, "initFixed", "safe", temporal="progress")
    if run_negatives:
        for neg_init in (
            "initBug_AbortClearWithoutMx",
            "initBug_StartListenerBeforeRegister",
            "initBug_ThreadStartFailLeaksHandler",
            "initBug_SetupOutsideFinallyLeaksHandler",
        ):
            ok &= run_tlc(httpd_qnt, ht_tag, neg_init, "safe", expect_fail=True)

    # 13. Compile executor DAG pool owned-mutex condvar wait, abort unwind & broadcast safety
    ok &= run_tlc(comp_qnt, ce_tag, "initFixed", "safe", temporal="progress")
    if run_negatives:
        for neg_init in (
            "initBug_BareMutexAbandon",
            "initBug_AbortLeaksActive",
            "initBug_SkipFailPropagation",
            "initBug_CloseMissesBroadcast",
        ):
            ok &= run_tlc(comp_qnt, ce_tag, neg_init, "safe", expect_fail=True)

    # 14. Native C FFI handle lifetime (SQLite/Crypto/Zlib) & BIO buffer-cache single-put safety
    ok &= run_tlc(ffi_qnt, ff_tag, "initFixed", "safe", temporal="progress")
    if run_negatives:
        for neg_init in (
            "initBug_CheckBeforeLockUAF",
            "initBug_ReleaseBeforeClearDoubleFree",
            "initBug_DoubleBufferCachePut",
            "initBug_FlushErrorLeaksHandle",
        ):
            ok &= run_tlc(ffi_qnt, ff_tag, neg_init, "safe", expect_fail=True)

    # 15. StatementCache exclusive borrow, displaced/post-close cleanup & double-close safety
    ok &= run_tlc(stmt_qnt, sc_tag, "initFixed", "safe", temporal="progress")
    if run_negatives:
        for neg_init in (
            "initBug_UnlockedDoubleBorrow",
            "initBug_LeakDisplacedStmt",
            "initBug_PutAfterCloseLeaks",
            "initBug_DoubleCloseStmt",
        ):
            ok &= run_tlc(stmt_qnt, sc_tag, neg_init, "safe", expect_fail=True)

    # 16. REPL/SOCKS/Process admission-vs-shutdown, cleanup ordering & atomic socket claim safety
    ok &= run_tlc(repl_qnt, rp_tag, "initFixed", "safe", temporal="progress")
    if run_negatives:
        for neg_init in (
            "initBug_LateAdmitAfterStop",
            "initBug_KillBeforeRemoveLeaksEntry",
            "initBug_UnjoinedHelperOrphan",
            "initBug_DoubleCloseNullDeref",
        ):
            ok &= run_tlc(repl_qnt, rp_tag, neg_init, "safe", expect_fail=True)

    # 17. Pillar 1 generic MOP atomic struct-slot lazy-publish & single-winner swap-to-#f ownership
    ok &= run_tlc(atomic_qnt, at_tag, "initFixed", "safe", temporal="progress")
    if run_negatives:
        for neg_init in (
            "initBug_RelaxedPublishTornRead",
            "initBug_NonAtomicCheckThenClose",
            "initBug_FreeBeforeSwapClear",
            "initBug_HardcodedSlotDrift",
        ):
            ok &= run_tlc(atomic_qnt, at_tag, neg_init, "safe", expect_fail=True)

    # 18. Pillar 2 generic unified owned-mutex + condvar wait/signal/abort-relay protocol
    cv_temporal = "progress" if (params.condvar_waiters + params.condvar_signalers) <= 5 else None
    ok &= run_tlc(condvar_qnt, cv_tag, "initFixed", "safe", temporal=cv_temporal)
    if run_negatives:
        for neg_init in (
            "initBug_AnonMxHandoffLeak",
            "initBug_SplitUnlockAndPark",
            "initBug_AbandonedDeadlocksPeer",
            "initBug_AbortSkipsWaiterRelay",
        ):
            ok &= run_tlc(condvar_qnt, cv_tag, neg_init, "safe", expect_fail=True)

    # 19. Multi-stage native resource upgrade & zero-leak ownership handoff (Zlib/SSL/HTTP/SMTP)
    ok &= run_tlc(upgrade_qnt, up_tag, "initFixed", "safe", temporal="progress")
    if run_negatives:
        for neg_init in (
            "initBug_FailBeforeInnerGuardLeaksOuter",
            "initBug_FreeWithoutNativeEnd",
            "initBug_IntermediateWrapNotOwned",
            "initBug_NonAtomicDoubleRelease",
        ):
            ok &= run_tlc(upgrade_qnt, up_tag, neg_init, "safe", expect_fail=True)

    # 20. Gambit local-nursery young-still escape, section switch, WB cache & global store
    ln_tag = f"local_nursery_escape[{params.label},{params.local_nursery_sections}S+{params.local_nursery_stills}Y]"
    ok &= run_tlc(local_nursery_qnt, ln_tag, "initFixed", "safe", temporal="progress")
    if run_negatives:
        for neg_init in (
            "initBug_SwitchSkipsStillLatch",
            "initBug_GlobalSkipsStillLatch",
            "initBug_SwitchSkipsWbClear",
            "initBug_UnboundedLocalCompaction",
        ):
            ok &= run_tlc(local_nursery_qnt, ln_tag, neg_init, "safe", expect_fail=True)

    # 21. Gambit SMP STACK_PARKED cross-processor migration & VM isolation
    sm_tag = f"stack_parked_mig[{params.label},{params.stack_mig_procs}P]"
    ok &= run_tlc(stack_mig_qnt, sm_tag, "initFixed", "safe", temporal="progress")
    if run_negatives:
        for neg_init in (
            "initBug_RejectCrossProcParked",
            "initBug_AdmitCrossProcActive",
            "initBug_AdmitCrossVmParked",
        ):
            ok &= run_tlc(stack_mig_qnt, sm_tag, neg_init, "safe", expect_fail=True)

    # 22. Pillar 2 high-level owned-mutex wait-relock, nested lock order & prompt registry safety
    en_tag = f"ensemble_wait_relock[{params.label},{params.ensemble_workers}W]"
    en_temporal = "progress" if params.ensemble_workers <= 4 else None
    ok &= run_tlc(ensemble_qnt, en_tag, "initFixed", "safe", temporal=en_temporal)
    if run_negatives:
        for neg_init in (
            "initBug_BareLockNoUnwindAbandons",
            "initBug_SplitRelockNoAbandonedHeal",
            "initBug_UnsafeStateCheckUnlockRace",
            "initBug_LockOrderInversionDeadlock",
        ):
            ok &= run_tlc(ensemble_qnt, en_tag, neg_init, "safe", expect_fail=True)

    # 23. POSIX signal self-pipe coalescing, atomic pending counters & handler lifecycle
    sg_tag = f"signal_selfpipe[{params.label},{params.signal_count}S]"
    ok &= run_tlc(signal_qnt, sg_tag, "initFixed", "safe", temporal="progress")
    if run_negatives:
        for neg_init in (
            "initBug_ClearWakeAfterScan",
            "initBug_ClearWakeBeforeDrain",
            "initBug_NonAtomicPendingDec",
            "initBug_RemoveWithoutClearPending",
        ):
            ok &= run_tlc(signal_qnt, sg_tag, neg_init, "safe", expect_fail=True)

    # 24. FileIO / OSDevice concurrent I/O vs close, OS FD-reuse ABA & slice bounds safety
    fi_tag = f"file_device_aba[{params.label},{params.file_io_workers}W+{params.file_io_closers}C]"
    ok &= run_tlc(file_io_qnt, fi_tag, "initFixed", "safe", temporal="progress")
    if run_negatives:
        for neg_init in (
            "initBug_UnlockedSyscallFdReuseAba",
            "initBug_ReadRawAfterUnlock",
            "initBug_CloseWithoutWriteLock",
            "initBug_UncheckedSliceBounds",
        ):
            ok &= run_tlc(file_io_qnt, fi_tag, neg_init, "safe", expect_fail=True)

    # 25. Runtime MOP & Interface CoW properties/methods, epoch-guarded caches & ARM64 publication
    mp_tag = f"mop_class_cache[{params.label},{params.mop_readers}R+{params.mop_writers}W]"
    ok &= run_tlc(mop_cache_qnt, mp_tag, "initFixed", "safe", temporal="progress")
    if run_negatives:
        for neg_init in (
            "initBug_UnlockedFieldListLostUpdate",
            "initBug_InPlaceSetCdrTornRead",
            "initBug_RelaxedPublishArm64Uninit",
            "initBug_SealBeforeSpecializer",
            "initBug_InPlaceMethodTableMutation",
            "initBug_StaleSpecializerPublish",
            "initBug_StaleInterfacePrototypeCache",
        ):
            ok &= run_tlc(mop_cache_qnt, mp_tag, neg_init, "safe", expect_fail=True)

    # 26. 256B-padded fixed-array BufferCache shard & atomic ObjectCache lifecycle under STW-GC/abort
    bs_tag = f"buffer_shard_cache[{params.label},{params.bshard_workers}W,cap={params.bshard_cap}]"
    ok &= run_tlc(bshard_qnt, bs_tag, "initFixed", "safe", temporal="progress")
    if run_negatives:
        for neg_init in (
            "initBug_UnlockedPopDuplicateBuf",
            "initBug_SkipSlotClearGcLeak",
            "initBug_FlushRaceTopUnderflow",
            "initBug_PollInsideShardLockLeak",
        ):
            ok &= run_tlc(bshard_qnt, bs_tag, neg_init, "safe", expect_fail=True)

    # 27. Scoped LockedHashTable (RWLock/SpinLock/guarded fallback) under async abort
    lh_tag = f"locked_hashtable[{params.label},{params.locked_ht_readers}R+{params.locked_ht_writers}W]"
    ok &= run_tlc(locked_ht_qnt, lh_tag, "initFixed", "safe", temporal="progress")
    if run_negatives:
        for neg_init in (
            "initBug_DynamicWindBeforeInterruptLeaksLock",
            "initBug_DoubleUnlockOnUnwind",
            "initBug_ReadWithoutLockTornHash",
            "initBug_WriterNoExclusion",
        ):
            ok &= run_tlc(locked_ht_qnt, lh_tag, neg_init, "safe", expect_fail=True)

    # 28. Zero-RMW Workgroup Parker, Dekker Sleep Recheck & Async-Abort Wakeup Relay
    wg_tag = f"wg_zero_rmw[{params.label},{params.wg_workers}W+{params.wg_tasks}T]"
    ok &= run_tlc(wg_qnt, wg_tag, "initFixed", "safe", temporal="progress")
    if run_negatives:
        for neg_init in (
            "initBug_AbortNoRelay",
            "initBug_SkipSleepDekkerCheck",
            "initBug_CloseNoBroadcast",
            "initBug_SuppressWakeWithoutSpinner",
            "initBug_AbortInWaitLeaksWakingBit",
        ):
            ok &= run_tlc(wg_qnt, wg_tag, neg_init, "safe", expect_fail=True)

    # 29. Runtime Atomic Globals, DCLP Once-Init & CoW `__core` Symbolic Table
    rt_tag = f"runtime_globals[{params.label},{params.rt_globals_threads}T]"
    ok &= run_tlc(rt_globals_qnt, rt_tag, "initFixed", "safe", temporal="progress")
    if run_negatives:
        for neg_init in (
            "initBug_UnprotectedDoubleInit",
            "initBug_PublishBeforeInitDone",
            "initBug_InPlaceCoreMutate",
            "initBug_TornHookToctou",
        ):
            ok &= run_tlc(rt_globals_qnt, rt_tag, neg_init, "safe", expect_fail=True)

    # 30. Linearizable Lock-Free-to-Managed Atom Promotion (Validator/Watcher/Abort Safety)
    am_tag = f"atom_managed[{params.label},{params.atom_writers}W+{params.atom_managers}M]"
    ok &= run_tlc(atom_prom_qnt, am_tag, "initFixed", "safe", temporal="progress")
    if run_negatives:
        for neg_init in (
            "initBug_ResetBlindStore",
            "initBug_FastToctouValidator",
            "initBug_FastToctouWatcher",
            "initBug_DemoteOnRemoveWatch",
            "initBug_UnlockedValidatorSet",
        ):
            ok &= run_tlc(atom_prom_qnt, am_tag, neg_init, "safe", expect_fail=True)

    # 31. Wait-Free Monotonic CoW HTTP CachingFileHandler (Zero Stale Regression / Zero Tear)
    fc_tag = f"cow_file_cache[{params.label},{params.cow_fcache_readers}R+{params.cow_fcache_updates}U]"
    ok &= run_tlc(cow_fcache_qnt, fc_tag, "initFixed", "safe", temporal="progress")
    if run_negatives:
        for neg_init in (
            "initBug_BlindStoreRegression",
            "initBug_SplitFieldTear",
            "initBug_SkipInvalidateOnDelete",
            "initBug_ServeWithoutMtimeCheck",
        ):
            ok &= run_tlc(cow_fcache_qnt, fc_tag, neg_init, "safe", expect_fail=True)

    with concurrent.futures.ThreadPoolExecutor(max_workers=max(1, min(workers, 4))) as pool:
        futs = [pool.submit(_tlc_fn, *a, **kw) for a, kw in tlc_jobs]
        for fut in futs:
            ok &= fut.result()

    return ok


def verify_oversub_sim(
    tmp_dir: Path,
    params: ModelParams,
    *,
    sim_samples: int = 10000,
    sim_shards: int = 4,
    workers: int = 4,
) -> bool:
    specs = [
        ("nursery_tgroup_teardown", {"N_PEERS": params.nursery_peers}, f"nursery[{params.label},scopes={params.nursery_peers + 1}]", (params.nursery_peers + 1) * 12),
        ("connpool_parallel_connect", {"N_WORKERS": params.connpool_workers, "MAX_CAP": params.connpool_cap}, f"connpool[{params.label},w={params.connpool_workers},cap={params.connpool_cap}]", params.connpool_workers * 12),
        ("channel_dekker_wakeup", {"N_PRODS": params.channel_prods, "N_CONSS": params.channel_conss, "CAP": params.channel_cap}, f"channel[{params.label},{params.channel_prods}P+{params.channel_conss}C,cap={params.channel_cap}]", (params.channel_prods + params.channel_conss) * 12),
        ("rwlock_striped_abort", {"N_READERS": params.rwlock_readers, "N_WRITERS": params.rwlock_writers}, f"rwlock[{params.label},{params.rwlock_readers}R+{params.rwlock_writers}W]", (params.rwlock_readers + params.rwlock_writers) * 12),
        ("completion_dekker_abandon", {"N_WAITERS": params.compl_waiters, "N_POSTERS": params.compl_posters}, f"completion[{params.label},{params.compl_waiters}W+{params.compl_posters}P]", (params.compl_waiters + params.compl_posters) * 12),
        ("semaphore_dekker_relay", {"N_WORKERS": params.sem_workers, "MAX_PERMITS": params.sem_permits}, f"semaphore[{params.label},w={params.sem_workers},p={params.sem_permits}]", params.sem_workers * 12),
        ("actor_mailbox_owned", {"N_SENDERS": params.mailbox_senders}, f"actor_mailbox[{params.label},s={params.mailbox_senders}+1R]", (params.mailbox_senders + 1) * 12),
        ("spinlock_stwgc_abort", {"N_WORKERS": params.spinlock_workers}, f"spinlock[{params.label},w={params.spinlock_workers}+GC]", params.spinlock_workers * 12),
        ("runtime_with_lock_abort", {"N_WORKERS": params.withlock_workers}, f"runtime_with_lock[{params.label},w={params.withlock_workers}]", params.withlock_workers * 12),
        ("runtime_loader_once", {"N_LOADERS": params.loader_workers}, f"runtime_loader[{params.label},l={params.loader_workers}]", params.loader_workers * 12),
        ("socket_close_wait_io", {"N_IO_WORKERS": params.sock_io_workers, "N_CLOSERS": params.sock_closers}, f"socket_close_io[{params.label},{params.sock_io_workers}W+{params.sock_closers}C]", (params.sock_io_workers + params.sock_closers) * 12),
        ("httpd_lifecycle_abort", {"N_CONNS": params.httpd_conns, "N_STOPPERS": params.httpd_stoppers}, f"httpd_lifecycle[{params.label},{params.httpd_conns}C+{params.httpd_stoppers}S]", (params.httpd_conns + params.httpd_stoppers) * 12),
        ("compile_executor_pool", {"N_WORKERS": params.comp_workers, "N_JOBS": params.comp_jobs}, f"compile_executor[{params.label},{params.comp_workers}W+{params.comp_jobs}J]", (params.comp_workers + params.comp_jobs) * 14),
        ("ffi_handle_lifetime", {"N_USERS": params.ffi_users, "N_CLOSERS": params.ffi_closers}, f"ffi_handle[{params.label},{params.ffi_users}U+{params.ffi_closers}C]", (params.ffi_users + params.ffi_closers) * 12),
        ("statement_cache_pool", {"N_WORKERS": params.stmt_workers, "N_CLOSERS": params.stmt_closers}, f"statement_cache[{params.label},{params.stmt_workers}W+{params.stmt_closers}C]", (params.stmt_workers + params.stmt_closers) * 12),
        ("repl_server_lifecycle", {"N_CLIENTS": params.repl_clients, "N_STOPPERS": params.repl_stoppers}, f"repl_lifecycle[{params.label},{params.repl_clients}C+{params.repl_stoppers}S]", (params.repl_clients + params.repl_stoppers) * 12),
        ("atomic_slot_ownership", {"N_READERS": params.atomic_readers, "N_CLOSERS": params.atomic_closers}, f"atomic_slot[{params.label},{params.atomic_readers}R+{params.atomic_closers}C]", (params.atomic_readers + params.atomic_closers) * 12),
        ("unified_condvar_wait_protocol", {"N_WAITERS": params.condvar_waiters, "N_SIGNALERS": params.condvar_signalers}, f"unified_condvar[{params.label},{params.condvar_waiters}W+{params.condvar_signalers}S]", (params.condvar_waiters + params.condvar_signalers) * 14),
        ("native_resource_upgrade_lifecycle", {"N_CLOSERS": params.upgrade_closers}, f"native_upgrade[{params.label},1O+{params.upgrade_closers}C]", (params.upgrade_closers + 4) * 12),
        ("local_nursery_still_escape", {"N_SECTIONS": params.local_nursery_sections, "N_STILL": params.local_nursery_stills}, f"local_nursery_escape[{params.label},{params.local_nursery_sections}S+{params.local_nursery_stills}Y]", 260),
        ("smp_stack_parked_migration", {"N_PROCS": params.stack_mig_procs}, f"stack_parked_mig[{params.label},{params.stack_mig_procs}P]", 240),
        ("ensemble_wait_relock_lifecycle", {"N_WORKERS": params.ensemble_workers}, f"ensemble_wait_relock[{params.label},{params.ensemble_workers}W]", params.ensemble_workers * 14),
        ("signal_selfpipe_dispatch", {"N_SIGNALS": params.signal_count}, f"signal_selfpipe[{params.label},{params.signal_count}S]", params.signal_count * 12),
        ("file_device_close_aba", {"N_IO": params.file_io_workers, "N_CLOSERS": params.file_io_closers}, f"file_device_aba[{params.label},{params.file_io_workers}W+{params.file_io_closers}C]", (params.file_io_workers + params.file_io_closers) * 12),
        ("mop_class_cache_publication", {"N_READERS": params.mop_readers, "N_WRITERS": params.mop_writers}, f"mop_class_cache[{params.label},{params.mop_readers}R+{params.mop_writers}W]", (params.mop_readers + params.mop_writers) * 12),
        ("buffer_shard_cache_lifecycle", {"N_WORKERS": params.bshard_workers, "SHARD_CAP": params.bshard_cap}, f"buffer_shard_cache[{params.label},{params.bshard_workers}W,cap={params.bshard_cap}]", params.bshard_workers * 14),
        ("locked_hashtable_scoped_locker", {"N_READERS": params.locked_ht_readers, "N_WRITERS": params.locked_ht_writers}, f"locked_hashtable[{params.label},{params.locked_ht_readers}R+{params.locked_ht_writers}W]", (params.locked_ht_readers + params.locked_ht_writers) * 12),
        ("wg_zero_rmw_parker", {"N_WORKERS": params.wg_workers, "N_TASKS": params.wg_tasks}, f"wg_zero_rmw[{params.label},{params.wg_workers}W+{params.wg_tasks}T]", (params.wg_workers + params.wg_tasks) * 14),
        ("runtime_globals_once_cow", {"N_THREADS": params.rt_globals_threads}, f"runtime_globals[{params.label},{params.rt_globals_threads}T]", params.rt_globals_threads * 12),
        ("atom_managed_promotion", {"N_WRITERS": params.atom_writers, "N_MANAGERS": params.atom_managers}, f"atom_managed[{params.label},{params.atom_writers}W+{params.atom_managers}M]", (params.atom_writers + params.atom_managers) * 12),
        ("cow_file_cache", {"N_READERS": params.cow_fcache_readers, "N_UPDATES": params.cow_fcache_updates}, f"cow_file_cache[{params.label},{params.cow_fcache_readers}R+{params.cow_fcache_updates}U]", (params.cow_fcache_readers + params.cow_fcache_updates) * 12),
    ]
    jobs = []
    for base, consts, label, steps in specs:
        inst = instantiate_model(tmp_dir, base, consts, "sim")
        jobs.append((inst, label, max(240, steps)))
    ok = True
    with concurrent.futures.ThreadPoolExecutor(max_workers=max(1, min(workers, 8))) as pool:
        futs = [
            pool.submit(
                run_quint_sim,
                inst,
                label,
                "initFixed",
                "safe",
                sim_samples,
                steps,
                sim_shards,
            )
            for inst, label, steps in jobs
        ]
        for fut in futs:
            ok &= fut.result()
    return ok


def main() -> int:
    ap = argparse.ArgumentParser(description="Parameterized Gerbil SMP Quint/TLC verifier")
    ap.add_argument(
        "--profile",
        choices=("ci4", "host", "all"),
        default="all",
        help="Verification profile: ci4 (4-core CI floor), host (GERBIL_BUILD_CORES/cpu_count), or all (default).",
    )
    ap.add_argument(
        "--cores",
        type=int,
        default=None,
        help="Override core count (defaults to GERBIL_BUILD_CORES, else os.cpu_count(), floor 4).",
    )
    ap.add_argument(
        "--sim-samples",
        type=int,
        default=10000,
        help="Total randomized simulation traces per model in sim-2x (default: 10000).",
    )
    ap.add_argument(
        "--sim-shards",
        type=int,
        default=4,
        help="Number of independent deterministic seed shards per model in sim-2x (default: 4).",
    )
    args = ap.parse_args()

    cores = detect_cores(args.cores)
    print(
        f"=== GERBIL SMP FORMAL VERIFICATION (profile={args.profile}, cores={cores}, "
        f"sim_samples={args.sim_samples}x{args.sim_shards}shards, "
        f"GERBIL_BUILD_CORES={os.environ.get('GERBIL_BUILD_CORES', '<unset>')}, "
        f"os.cpu_count={os.cpu_count()}) ===",
        flush=True,
    )

    ok = True
    ok &= self_test_static_c_gate()

    with tempfile.TemporaryDirectory(prefix="gerbil-smp-qnt-") as tmp:
        tmp_dir = Path(tmp)
        ci4 = params_for_ci4()
        host = params_for_host_tlc(cores)
        sim = params_for_oversub_sim(cores)

        if args.profile in ("ci4", "all"):
            ok &= verify_tlc_profile(tmp_dir, ci4, "ci4", run_negatives=True, workers=cores)

        if args.profile in ("host", "all") and cores > 4:
            ok &= verify_tlc_profile(
                tmp_dir,
                host,
                "host",
                run_negatives=(args.profile == "host"),
                workers=cores,
            )

        ok &= verify_oversub_sim(
            tmp_dir,
            sim,
            sim_samples=args.sim_samples,
            sim_shards=args.sim_shards,
            workers=cores,
        )

    if ok:
        print(
            f"ALL_31_PARAMETERIZED_SMP_FORMAL_MODELS_AND_184_CONTROLS_PASSED "
            f"(cores={cores}, sim_traces={31 * args.sim_samples})",
            flush=True,
        )
        return 0
    return 1


if __name__ == "__main__":
    raise SystemExit(main())
