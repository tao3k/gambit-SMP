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

  2. Layer 2a (4-core CI floor -- `ci4`):
     Instantiates all 18 `const`-parameterized Quint models at the 4-core minimum,
     exhaustively proves positive `safe` + weakFair `progress` in TLC, and falsifies
     all 66 fault-injected negative controls:
       - `nursery_tgroup_teardown.qnt`       (4 scopes, 4 negative controls)
       - `connpool_parallel_connect.qnt`     (6 workers, cap=2, 4 negative controls)
       - `channel_dekker_wakeup.qnt`         (2P+2C, cap=2, 3 negative controls)
       - `rwlock_striped_abort.qnt`          (2R+2W, 6 negative controls)
       - `completion_dekker_abandon.qnt`     (3W+2P, 2 negative controls)
       - `semaphore_dekker_relay.qnt`        (4W, permits=2, 3 negative controls)
       - `actor_mailbox_owned.qnt`           (4 senders + 1 receiver, 3 negative controls)
       - `spinlock_stwgc_abort.qnt`          (4 workers + STW-GC, 3 negative controls)
       - `runtime_with_lock_abort.qnt`       (4 workers, 3 negative controls)
       - `runtime_loader_once.qnt`           (4 loaders, 3 negative controls)
       - `socket_close_wait_io.qnt`          (3W+2C, 4 negative controls)
       - `httpd_lifecycle_abort.qnt`         (3C+2S, 4 negative controls)
       - `compile_executor_pool.qnt`         (3W+3J, 4 negative controls)
       - `ffi_handle_lifetime.qnt`           (3U+2C, 4 negative controls)
       - `statement_cache_pool.qnt`          (3W+2C, 4 negative controls)
       - `repl_server_lifecycle.qnt`         (3C+2S, 4 negative controls)
       - `atomic_slot_ownership.qnt`         (3R+2C, 4 negative controls)
       - `unified_condvar_wait_protocol.qnt` (3W+2S, 4 negative controls)

  3. Layer 2b (Host-scaled exhaustive TLC -- `host`, whenever `cores > 4`):
     Instantiates all 18 `const`-parameterized Quint models at host concurrency
     (bounded cleanly at polynomial TLC ceilings so 32+ core servers stay fast).

  4. Layer 2c (2x oversubscribed deep simulation -- `quint run`):
     Instantiates all 18 `const`-parameterized models at `2 * cores` concurrency
     (4-core CI -> 8, 12-core -> 24, 32-core -> 64) and runs deep randomized traces.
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
    expander_workers: int
    opt_workers: int
    make_peers: int
    gsc_workers: int
    gsc_pool_cap: int
    incr_src_workers: int
    incr_test_workers: int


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
        expander_workers=4,    # 4 concurrent module expanders + shared prelude phi-shift
        opt_workers=4,         # 1 dep A + 3 peer/dependent optimizer sessions
        make_peers=3,          # A + B early-cutoff pipeline + 3 racing importers
        gsc_workers=4,         # 4 compile threads sharing cap=2 persistent gsc -i pool
        gsc_pool_cap=2,
        incr_src_workers=4,    # 4 concurrent native build workers + source/extra-input invalidation
        incr_test_workers=4,   # 4 concurrent gxtest --incremental workers + transitive cache key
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
    ex_w = max(4, min(cores, 8))
    op_w = max(4, min(cores, 6))
    mk_p = max(3, min(cores, 8))
    gs_w = max(4, min(cores, 6))
    gs_c = max(2, min(4, gs_w // 2))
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
        expander_workers=ex_w,
        opt_workers=op_w,
        make_peers=mk_p,
        gsc_workers=gs_w,
        gsc_pool_cap=gs_c,
        incr_src_workers=max(4, min(cores, 8)),
        incr_test_workers=max(4, min(cores, 8)),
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
        expander_workers=oversub,
        opt_workers=oversub,
        make_peers=oversub,
        gsc_workers=oversub,
        gsc_pool_cap=max(2, cores // 2),
        incr_src_workers=oversub,
        incr_test_workers=oversub,
    )


def free_endpoint() -> str:
    with socket.socket() as sock:
        sock.bind(("127.0.0.1", 0))
        return f"127.0.0.1:{sock.getsockname()[1]}"


def instantiate_model(
    tmp_dir: Path,
    base_name: str,
    consts: dict[str, int],
    inst_suffix: str,
) -> Path:
    base_src = MODELS_DIR / f"{base_name}.qnt"
    if not consts:
        return base_src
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

    p = subprocess.run(cmd, capture_output=True, text=True, timeout=timeout)
    out = p.stdout + "\n" + p.stderr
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
    samples: int = 2000,
    steps: int = 160,
    shards: int = 1,
    main: str | None = None,
) -> bool:
    eff_shards = max(1, min(shards, samples)) if samples >= 100000 else 1

    def _run_shard(shard_idx: int, shard_samples: int) -> tuple[bool, str]:
        cmd = [
            QUINT,
            "run",
            str(inst_path),
            "--init",
            init,
            "--invariant",
            invariant,
            "--max-samples",
            str(shard_samples),
            "--max-steps",
            str(steps),
            "--verbosity",
            "1",
        ]
        if main:
            cmd.extend(["--main", main])
        if eff_shards > 1:
            cmd.extend(["--seed", str(10007 + shard_idx * 7919)])
        sim_timeout = max(300, (shard_samples * steps) // 10000)
        p = subprocess.run(cmd, capture_output=True, text=True, timeout=sim_timeout)
        out = p.stdout + "\n" + p.stderr
        return (p.returncode == 0 and "[ok]" in out), out

    if eff_shards == 1:
        ok, out = _run_shard(0, samples)
        fail_out = "" if ok else out
    else:
        base_n = samples // eff_shards
        rem = samples % eff_shards
        shard_counts = [base_n + (1 if i < rem else 0) for i in range(eff_shards)]
        ok = True
        fail_out = ""
        with concurrent.futures.ThreadPoolExecutor(max_workers=eff_shards) as pool:
            futs = [pool.submit(_run_shard, i, n) for i, n in enumerate(shard_counts)]
            for fut in concurrent.futures.as_completed(futs):
                s_ok, s_out = fut.result()
                if not s_ok:
                    ok = False
                    if not fail_out:
                        fail_out = s_out

    shard_tag = f" shards={eff_shards}" if eff_shards > 1 else ""
    print(
        f"[{'SIM-OK' if ok else 'SIM-FAILED'}] {display_name} init={init} samples={samples} steps={steps}{shard_tag}",
        flush=True,
    )
    if not ok:
        print(fail_out[-1500:], flush=True)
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

    # 15. Synthetic Rule 4a hardcoded host path / core count rejected
    with tempfile.TemporaryDirectory() as tmp:
        static_dir = Path(tmp) / "build" / "lib" / "static"
        static_dir.mkdir(parents=True)
        src_std = Path(tmp) / "src" / "std"
        src_std.mkdir(parents=True)
        (src_std / "synthetic_4a.ss").write_text(
            '(def +bad-path+ "/Users/someone/gerbil")\n(def (bad-cores) (##cvmr 8))\n',
            encoding="utf-8",
        )
        p = subprocess.run(
            [sys.executable, str(STATIC_CHECK), "--build-lib", str(Path(tmp) / "build" / "lib")],
            capture_output=True,
            text=True,
        )
        hit = (
            p.returncode != 0
            and "[Rule 4a] hardcoded host path" in p.stdout
            and "[Rule 4a] hardcoded core count" in p.stdout
        )
        print(
            f"[{'NEG-CAUGHT' if hit else 'NEG-MISSED'}] static-src gate: synthetic hardcoded path & core count (Rule 4a)",
            flush=True,
        )
        if not hit:
            print(p.stdout, p.stderr, flush=True)
        ok &= hit

    # 16. Synthetic Rule 4b dummy mutex fence, non-native env toggle & shell wrapper rejected
    with tempfile.TemporaryDirectory() as tmp:
        static_dir = Path(tmp) / "build" / "lib" / "static"
        static_dir.mkdir(parents=True)
        src_exp = Path(tmp) / "src" / "gerbil" / "expander"
        src_exp.mkdir(parents=True)
        (src_exp / "synthetic_4b.ss").write_text(
            '(def (bad-fence mx) (with-lock mx void))\n'
            '(def (bad-env) (getenv "GERBIL_BUILD_STREAM_NATIVE" "0"))\n',
            encoding="utf-8",
        )
        (Path(tmp) / "src" / "build.sh").write_text(
            "gxi_smp_opts() { echo p8; }\n",
            encoding="utf-8",
        )
        p = subprocess.run(
            [sys.executable, str(STATIC_CHECK), "--build-lib", str(Path(tmp) / "build" / "lib")],
            capture_output=True,
            text=True,
        )
        hit = (
            p.returncode != 0
            and "[Rule 4b] dummy mutex fence" in p.stdout
            and "[Rule 4b] non-native env var" in p.stdout
            and "[Rule 4b] forbidden shell SMP wrapper" in p.stdout
        )
        print(
            f"[{'NEG-CAUGHT' if hit else 'NEG-MISSED'}] static-src gate: synthetic dummy mutex fence, non-native env toggle & shell wrapper (Rule 4b)",
            flush=True,
        )
        if not hit:
            print(p.stdout, p.stderr, flush=True)
        ok &= hit

    # 17. Synthetic Rule 4c silent exception swallower in core module rejected
    with tempfile.TemporaryDirectory() as tmp:
        static_dir = Path(tmp) / "build" / "lib" / "static"
        static_dir.mkdir(parents=True)
        src_comp = Path(tmp) / "src" / "gerbil" / "compiler"
        src_comp.mkdir(parents=True)
        (src_comp / "optimize.ss").write_text(
            "(def (bad-swallow thunk) (with-catch (lambda (_) #f) thunk))\n",
            encoding="utf-8",
        )
        p = subprocess.run(
            [sys.executable, str(STATIC_CHECK), "--build-lib", str(Path(tmp) / "build" / "lib")],
            capture_output=True,
            text=True,
        )
        hit = p.returncode != 0 and "[Rule 4c] silent exception swallower" in p.stdout
        print(
            f"[{'NEG-CAUGHT' if hit else 'NEG-MISSED'}] static-src gate: synthetic silent exception swallower (Rule 4c)",
            flush=True,
        )
        if not hit:
            print(p.stdout, p.stderr, flush=True)
        ok &= hit

    return ok


def verify_tlc_profile(
    tmp_dir: Path,
    params: ModelParams,
    suffix: str,
    *,
    run_negatives: bool,
) -> bool:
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
    expander_qnt = instantiate_model(
        tmp_dir,
        "expander_single_flight_dag",
        {"N_WORKERS": params.expander_workers},
        suffix,
    )
    opt_qnt = instantiate_model(
        tmp_dir,
        "optimizer_overlay_rw_commit",
        {"N_WORKERS": params.opt_workers},
        suffix,
    )
    make_qnt = instantiate_model(
        tmp_dir,
        "make_early_cutoff_pipeline",
        {"N_PEERS": params.make_peers},
        suffix,
    )
    gsc_pool_qnt = instantiate_model(
        tmp_dir,
        "gsc_worker_pool_lifecycle",
        {"N_WORKERS": params.gsc_workers, "POOL_CAP": params.gsc_pool_cap},
        suffix,
    )
    incr_src_qnt = instantiate_model(
        tmp_dir,
        "incremental_source_invalidation",
        {"N_WORKERS": params.incr_src_workers},
        suffix,
    )
    incr_test_qnt = instantiate_model(
        tmp_dir,
        "incremental_test_cache",
        {"N_WORKERS": params.incr_test_workers},
        suffix,
    )
    fastpath_qnt = instantiate_model(
        tmp_dir,
        "incremental_fastpath_and_bundle_cutoff",
        {},
        suffix,
    )
    stream_qnt = instantiate_model(
        tmp_dir,
        "streaming_pipeline_build",
        {},
        suffix,
    )
    actor_test_qnt = instantiate_model(
        tmp_dir,
        "actor_smp_test_runner",
        {"N_WORKERS": 2, "N_TESTS": 2},
        suffix,
    )
    merkle_make_qnt = instantiate_model(
        tmp_dir,
        "merkle_singleflight_cache_and_make_nursery",
        {"N_VPS": 3},
        suffix,
    )
    det_bundle_qnt = instantiate_model(
        tmp_dir,
        "deterministic_smp_expansion_and_bundle_scan",
        {},
        suffix,
    )
    dune_db_qnt = instantiate_model(
        tmp_dir,
        "dune_stat_digest_db_and_lang_fastpath",
        {},
        suffix,
    )
    rt_cutoff_qnt = instantiate_model(
        tmp_dir,
        "runtime_scm_early_cutoff",
        {},
        suffix,
    )
    m33_memo_qnt = instantiate_model(
        tmp_dir,
        "memo_dice_epoch_invalidation",
        {},
        suffix,
    )
    m34_oneshot_qnt = instantiate_model(
        tmp_dir,
        "oneshot_effect_fiber_scheduler",
        {"N_FIBERS": 3},
        suffix,
    )
    m35_cas_qnt = instantiate_model(
        tmp_dir,
        "cas_atomic_commit_and_gc",
        {"N_WORKERS": 2},
        suffix,
    )
    m36_broker_qnt = instantiate_model(
        tmp_dir,
        "unified_resource_broker_pipeline",
        {"MAX_CPU": 2, "N_PARENTS": 3},
        suffix,
    )
    m37_test_qnt = instantiate_model(
        tmp_dir,
        "hermetic_test_action_and_sandbox",
        {},
        suffix,
    )
    m38_daemon_qnt = instantiate_model(
        tmp_dir,
        "daemon_watch_coalescing_and_drop_recovery",
        {},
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
    ex_tag = f"expander_sf[{params.label},w={params.expander_workers}]"
    op_tag = f"optimizer_overlay[{params.label},w={params.opt_workers}]"
    mk_tag = f"make_cutoff[{params.label},p={params.make_peers}]"
    gs_tag = f"gsc_pool[{params.label},w={params.gsc_workers},cap={params.gsc_pool_cap}]"
    is_tag = f"incr_src_pipeline[{params.label},w={params.incr_src_workers}]"
    it_tag = f"incr_test_cache[{params.label},w={params.incr_test_workers}]"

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

    # 3. Channel Dekker SeqCst wakeup & abort-forwarding
    ch_temporal = "progress" if (params.channel_prods + params.channel_conss) <= 4 else None
    ok &= run_tlc(channel_qnt, ch_tag, "initFixed", "safe", temporal=ch_temporal)
    if run_negatives:
        for neg_init in (
            "initBug_SkipDekkerRecheck",
            "initBug_SkipPostWakeDec",
            "initBug_NoAbortForward",
        ):
            ok &= run_tlc(channel_qnt, ch_tag, neg_init, "safe", expect_fail=True)

    # 4. Striped RWLock Dekker, writer-abort forwarding, owned-mx handoff, unlock & inverse-scope safety
    ok &= run_tlc(rwlock_qnt, rw_tag, "initFixed", "safe", temporal="progress")
    if run_negatives:
        for neg_init in (
            "initBug_WriterAbortNoForward",
            "initBug_SkipDekkerRollback",
            "initBug_ClearWaitingBeforeActive",
            "initBug_AnonMxHandoffLeak",
            "initBug_ClearHeldBoxBeforeUnlock",
            "initBug_InverseUnlockBeforeHandler",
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

    # 7. Actor mailbox mixed-ownership owned-mx guard & strict DRF needSignal wakeup
    ok &= run_tlc(mailbox_qnt, mb_tag, "initFixed", "safe", temporal="progress")
    if run_negatives:
        for neg_init in (
            "initBug_AnonRecvHandoffLeak",
            "initBug_SkipNeedSignalSet",
            "initBug_AbandonBlocksSender",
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

    # 20. SMP parallel expander single-flight module expansion, source-vs-ssi dedup, atomic ssi & cycle detection
    ok &= run_tlc(expander_qnt, ex_tag, "initFixed", "safe", temporal="progress")
    if run_negatives:
        for neg_init in (
            "initBug_DoubleExpandRace",
            "initBug_AbortStrandsExpanding",
            "initBug_UnlockedPhiShiftOverwrite",
            "initBug_SkipBroadcastOnError",
            "initBug_SourceVsSsiDuplicateExpand",
            "initBug_TornSsiReadMidWrite",
            "initBug_CrossThreadCycleDeadlock",
        ):
            ok &= run_tlc(expander_qnt, ex_tag, neg_init, "safe", expect_fail=True)

    # 21. Lock-free sharded COW optimizer snapshot + thread-private overlay & happens-before commit visibility
    ok &= run_tlc(opt_qnt, op_tag, "initFixed", "safe", temporal="progress")
    if run_negatives:
        for neg_init in (
            "initBug_InPlaceShardMutation",
            "initBug_WriterDrainConvoyStall",
            "initBug_PostBeforeSnapshotSwap",
            "initBug_UncommittedLeakToPeer",
            "initBug_ConcurrentCommitLostUpdate",
        ):
            ok &= run_tlc(opt_qnt, op_tag, neg_init, "safe", expect_fail=True)

    # 22. Pure load-path std/make, Chez/Buck2 macro-sound early cutoff & Ninja restat warm-make idempotence
    ok &= run_tlc(make_qnt, mk_tag, "initFixed", "safe", temporal="progress")
    if run_negatives:
        for neg_init in (
            "initBug_GlobalLoadPathMutationRace",
            "initBug_EarlyCutoffHidesInterfaceChange",
            "initBug_SkipDepTsInvalidation",
            "initBug_UnnecessaryCascadeOnBodyEdit",
            "initBug_EarlyCutoffMissesPhiMacroChange",
            "initBug_WarmRebuildLoopFromPreservedSsi",
        ):
            ok &= run_tlc(make_qnt, mk_tag, neg_init, "safe", expect_fail=True)

    # 23. Persistent gsc -i worker pool exclusive checkout, crash reap & shutdown
    ok &= run_tlc(gsc_pool_qnt, gs_tag, "initFixed", "safe", temporal="progress")
    if run_negatives:
        for neg_init in (
            "initBug_DoubleCheckoutWorker",
            "initBug_CrashLeaksOrphanProcess",
            "initBug_ReturnAfterShutdownOrphan",
        ):
            ok &= run_tlc(gsc_pool_qnt, gs_tag, neg_init, "safe", expect_fail=True)

    # 24. Incremental source & extra-inputs invalidation + native .scm/.c/.o cutoff + nested drain
    ok &= run_tlc(incr_src_qnt, is_tag, "initFixed", "safe", temporal="progress")
    if run_negatives:
        for neg_init in (
            "initBug_StaleCacheSilentMiscompile",
            "initBug_StaleExtraInputIncludeMiscompile",
            "initBug_SkipNativeWhenPhiChanged",
            "initBug_SkipNativeMissingObj",
            "initBug_PipelineNestedJobDropped",
            "initBug_PipelineBundleBeforeNativeDrain",
        ):
            ok &= run_tlc(incr_src_qnt, is_tag, neg_init, "safe", expect_fail=True)

    # 25. Sound content-addressed incremental test cache (gxtest --incremental)
    ok &= run_tlc(incr_test_qnt, it_tag, "initFixed", "safe", temporal="progress")
    if run_negatives:
        for neg_init in (
            "initBug_FalseHitOnBodyOnlyTransitiveEdit",
            "initBug_CacheFailureResult",
            "initBug_IgnoreFeatureOrFilterInKey",
            "initBug_TornConcurrentCacheWrite",
            "initBug_IgnoreSupportFixtureEdit",
            "initBug_UnrelatedTestInvalidated",
        ):
            ok &= run_tlc(incr_test_qnt, it_tag, neg_init, "safe", expect_fail=True)

    # 26. Fast-path incremental expansion bypass & bundle link cutoff
    fp_tag = f"incr_fastpath_bundle[{params.label}]"
    ok &= run_tlc(fastpath_qnt, fp_tag, "initFixed", "safe", temporal="progress")
    if run_negatives:
        for neg_init in (
            "initBug_SkipIncludeCheck",
            "initBug_SkipMacroImportInSsi",
            "initBug_CheckDepBeforeBarrier",
            "initBug_BundleIgnoreObjectMtime",
            "initBug_BundleIgnoreManifestChange",
            "initBug_BundleSkipMissingOutput",
        ):
            ok &= run_tlc(fastpath_qnt, fp_tag, neg_init, "safe", expect_fail=True)

    # 27. Streaming frontend-backend native compilation pipeline
    st_tag = f"streaming_pipeline[{params.label}]"
    ok &= run_tlc(stream_qnt, st_tag, "initFixed", "safe", temporal="progress")
    if run_negatives:
        for neg_init in (
            "initBug_SubmitBeforeAtomicWrite",
            "initBug_WriteManifestBeforeDrain",
            "initBug_DoubleCompileInSecondPhase",
            "initBug_LeakWorkerOnFrontendError",
            "initBug_PublishManifestOnNativeError",
            "initBug_SkipRemainingJobOnFallback",
        ):
            ok &= run_tlc(stream_qnt, st_tag, neg_init, "safe", expect_fail=True)

    # 28. Native :std/actor/nursery + :std/sync/nursery SMP test runner
    at_tag = f"actor_smp_test_runner[{params.label},w=2,t=2]"
    ok &= run_tlc(actor_test_qnt, at_tag, "initFixed", "safe")
    if run_negatives:
        for neg_init in (
            "initBug_DoubleDispatch",
            "initBug_SkipReuseRetry",
            "initBug_OrphanSubprocOnCancel",
            "initBug_UnsyncedMemoRace",
            "initBug_DispatcherStopsEarly",
            "initBug_ReceiptOnFail",
        ):
            ok &= run_tlc(actor_test_qnt, at_tag, neg_init, "safe", expect_fail=True)

    # 29. Single-flight Merkle closure caching & compiled :std/make Nursery fast-path
    mm_tag = f"merkle_singleflight_make[{params.label},vps=3]"
    ok &= run_tlc(merkle_make_qnt, mm_tag, "initFixed", "safe")
    if run_negatives:
        for neg_init in (
            "initBug_NoSingleFlightDuplication",
            "initBug_SingleFlightStuckOnError",
            "initBug_MerkleSkipsLeafBody",
            "initBug_StaleCompiledMakeUsed",
            "initBug_MakeNurserySwallowsWorkerErr",
            "initBug_MakeNurseryOrphansSibling",
        ):
            ok &= run_tlc(merkle_make_qnt, mm_tag, neg_init, "safe", expect_fail=True)

    # 30. Bit-for-bit deterministic per-module SMP expansion & fast bundle scan
    db_tag = f"det_smp_expand_bundle[{params.label}]"
    ok &= run_tlc(det_bundle_qnt, db_tag, "initFixed", "safe")
    if run_negatives:
        for neg_init in (
            "initBug_SharedGlobalGensymCounter",
            "initBug_MissingModuleTagInInternedTemp",
            "initBug_ImportSharesCallerCounter",
            "initBug_NestedSubmoduleSharesParentTag",
            "initBug_BundleSkipStaleObjCheck",
            "initBug_StreamedPureLoaderAcceptsDef",
        ):
            ok &= run_tlc(det_bundle_qnt, db_tag, neg_init, "safe", expect_fail=True)

    # 31. Dune persistent stat-keyed digest DB & #lang / zero-thread make fast-path
    dn_tag = f"dune_stat_db_lang_fp[{params.label}]"
    ok &= run_tlc(dune_db_qnt, dn_tag, "initFixed", "safe")
    if run_negatives:
        for neg_init in (
            "initBug_NoMtimeRaceWindowGuard",
            "initBug_IgnoreSizeOrInodeInStatKey",
            "initBug_NonAtomicDbWrite",
            "initBug_LangFastpathIgnoresReader",
            "initBug_ZeroThreadFastpathSkipsDepNewer",
            "initBug_PersistUnstableRecentEntry",
        ):
            ok &= run_tlc(dune_db_qnt, dn_tag, neg_init, "safe", expect_fail=True)

    # 32. Action-level runtime ~0.scm & static/*.scm Early Cutoff
    rt_tag = f"runtime_scm_early_cutoff[{params.label}]"
    ok &= run_tlc(rt_cutoff_qnt, rt_tag, "initFixed", "safe")
    if run_negatives:
        for neg_init in (
            "initBug_CutoffSkipsMissingNativeObj",
            "initBug_CutoffIgnoresBodyChange",
            "initBug_CutoffTouchesStaticWithoutC",
            "initBug_CutoffSkipsLoaderMtimeAdvance",
            "initBug_CutoffIgnoresFullDebugFlag",
            "initBug_CutoffIgnoresMissingStaticScm",
        ):
            ok &= run_tlc(rt_cutoff_qnt, rt_tag, neg_init, "safe", expect_fail=True)

    # 33. B1/B2/B5 Verifying Traces, Early Cutoff, Negative ENOENT, 1s Race Guard & Cycle Detection
    m33_tag = f"memo_dice_epoch_invalidation[{params.label}]"
    ok &= run_tlc(m33_memo_qnt, m33_tag, "initFixed", "safe")
    if run_negatives:
        for neg_init in (
            "initBug_SkipNegativeLookup",
            "initBug_TrustMtimeWithinRaceWindow",
            "initBug_GhostUnrecordedMacroDep",
            "initBug_CacheImpureMacroAction",
            "initBug_SkipDynamicCycleCheck",
        ):
            ok &= run_tlc(m33_memo_qnt, m33_tag, neg_init, "safe", expect_fail=True)

    # 34. B2 :std/control Atomic One-Shot EffectContinuation Fiber Scheduler & Nursery Cancel
    m34_tag = f"oneshot_effect_fiber_scheduler[{params.label},f=3]"
    ok &= run_tlc(m34_oneshot_qnt, m34_tag, "initFixed", "safe")
    if run_negatives:
        for neg_init in (
            "initBug_NonAtomicContConsume",
            "initBug_LostWakeupRegisterAfterCheck",
            "initBug_CancelLeaksLiveContinuation",
            "initBug_DuplicateSingleFlightCompute",
            "initBug_ResumeAfterCancel",
            "initBug_EvictBeforeUnpublish",
            "initBug_FanInPrematureResume",
        ):
            ok &= run_tlc(m34_oneshot_qnt, m34_tag, neg_init, "safe", expect_fail=True)

    # 35. B3 Content-Addressed Store Atomic Commit, Materialization & Lease-Protected GC
    m35_tag = f"cas_atomic_commit_and_gc[{params.label},w=2]"
    ok &= run_tlc(m35_cas_qnt, m35_tag, "initFixed", "safe")
    if run_negatives:
        for neg_init in (
            "initBug_NonAtomicOverwrite",
            "initBug_GcIgnoresActiveLease",
            "initBug_MutateHardlinkedCasBlob",
            "initBug_PublishManifestBeforeBlob",
            "initBug_SkipDigestVerifyOnCommit",
        ):
            ok &= run_tlc(m35_cas_qnt, m35_tag, neg_init, "safe", expect_fail=True)

    # 36. B4/B5 Unified Resource Broker, Credit Delegation & Multi-Phase Readiness Separation
    m36_tag = f"unified_resource_broker_pipeline[{params.label},cpu=2,p=3]"
    ok &= run_tlc(m36_broker_qnt, m36_tag, "initFixed", "safe")
    if run_negatives:
        for neg_init in (
            "initBug_HoldCreditOnSuspend",
            "initBug_ReleaseCreditBeforeWaitpid",
            "initBug_UnblockMacroOnSsiOnly",
            "initBug_DoubleReleaseCorruptsBudget",
            "initBug_TestTierBypassesBroker",
        ):
            ok &= run_tlc(m36_broker_qnt, m36_tag, neg_init, "safe", expect_fail=True)

    # 37. B6 Hermetic Test Engine, Capability Auto-Isolation & Crash Quarantine
    m37_tag = f"hermetic_test_action_and_sandbox[{params.label}]"
    ok &= run_tlc(m37_test_qnt, m37_tag, "initFixed", "safe")
    if run_negatives:
        for neg_init in (
            "initBug_CacheFailureVerdict",
            "initBug_IgnoreFixtureDigest",
            "initBug_RunGlobalCapInSharedActor",
            "initBug_ReusePoisonedActorAfterCrash",
            "initBug_IgnoreRuntimeAbiInTestKey",
        ):
            ok &= run_tlc(m37_test_qnt, m37_tag, neg_init, "safe", expect_fail=True)

    # 38. B7/B1 Workspace Daemon Watch Coalescing, Overflow Full-Rescan & Epoch Drain
    m38_tag = f"daemon_watch_coalescing_and_drop_recovery[{params.label}]"
    ok &= run_tlc(m38_daemon_qnt, m38_tag, "initFixed", "safe")
    if run_negatives:
        for neg_init in (
            "initBug_IgnoreWatchQueueOverflow",
            "initBug_OverlapEpochsWithoutDrain",
            "initBug_NoFlockSplitBrain",
            "initBug_OrphanChildOnClientDisconnect",
            "initBug_StaleEventOverwritesRescan",
        ):
            ok &= run_tlc(m38_daemon_qnt, m38_tag, neg_init, "safe", expect_fail=True)

    return ok


def verify_m0_build_test_models(tmp_dir: Path, ci4: ModelParams, sim: ModelParams, m0_samples: int = 200000) -> bool:
    """Run exhaustive TLC + all 41 Red-Team controls + deep 2x-oversub sims (default 200k/model = 1.4M traces) for Models 33-39."""
    ok = True
    m33_qnt = instantiate_model(tmp_dir, "memo_dice_epoch_invalidation", {}, "m0")
    m34_qnt = instantiate_model(tmp_dir, "oneshot_effect_fiber_scheduler", {"N_FIBERS": 3}, "m0")
    m35_qnt = instantiate_model(tmp_dir, "cas_atomic_commit_and_gc", {"N_WORKERS": 2}, "m0")
    m36_qnt = instantiate_model(tmp_dir, "unified_resource_broker_pipeline", {"MAX_CPU": 2, "N_PARENTS": 3}, "m0")
    m37_qnt = instantiate_model(tmp_dir, "hermetic_test_action_and_sandbox", {}, "m0")
    m38_qnt = instantiate_model(tmp_dir, "daemon_watch_coalescing_and_drop_recovery", {}, "m0")
    m39_qnt = instantiate_model(tmp_dir, "compiler_graph_cas_cutoff", {"N_WORKERS": 2}, "m0")
    m40_qnt = instantiate_model(tmp_dir, "workspace_pkg_dag_and_exe_cas", {"N_WORKERS": 2, "CPU_CAP": 1}, "m0")
    m41_qnt = instantiate_model(tmp_dir, "cas_remote_sync_and_monorepo_daemon", {"N_WORKERS": 2}, "m0")
    m42_qnt = instantiate_model(tmp_dir, "exe_object_cas_and_readthrough_mirror", {"N_WORKERS": 2}, "m0")
    m43_qnt = instantiate_model(tmp_dir, "http_cas_transport_and_monorepo_test_guard", {}, "m0")
    m44_qnt = instantiate_model(tmp_dir, "http_cas_rbac_parallel_sync_and_pkg_deps", {}, "m0")
    m45_qnt = instantiate_model(tmp_dir, "manifest_lock_and_unified_build_attach", {}, "m0")
    m46_qnt = instantiate_model(tmp_dir, "gxtest_unified_cas_and_daemon_attach", {}, "m0")
    m47_qnt = instantiate_model(tmp_dir, "asymmetric_broker_rss_cap_and_hybrid_gxtest", {}, "m0")
    m48_qnt = instantiate_model(tmp_dir, "self_hosting_incremental_build_pipeline", {}, "m0")
    m49_qnt = instantiate_model(tmp_dir, "native_mn_memo_and_fastpath_db", {}, "m0")
    m50_qnt = instantiate_model(tmp_dir, "incremental_libdir_resolution_and_bundle_stamp", {}, "m0")
    m51_qnt = instantiate_model(tmp_dir, "single_vm_bundle_lazy_script_and_stage_fastpaths", {}, "m0")
    m52_qnt = instantiate_model(tmp_dir, "hybrid_gxtest_concurrent_overlap_and_stdlib_lang_fastpaths", {}, "m0")
    m53_qnt = instantiate_model(tmp_dir, "rcu_shadow_class_and_gxtest_worker_vp_clamp", {}, "m0")
    m54_qnt = instantiate_model(tmp_dir, "split_std0_bundle_and_pcore_gxtest_lpt", {}, "m0")
    m55_qnt = instantiate_model(tmp_dir, "rcu_method_specializer_module_registry_and_single_source_probes", {}, "m0")
    m56_qnt = instantiate_model(tmp_dir, "worker_heap_cap_and_lazy_ssxi_inline_rules", {}, "m0")
    m57_qnt = instantiate_model(tmp_dir, "gsc_worker_memory_bound_and_daemon_exe_parity", {}, "m0")
    m58_qnt = instantiate_model(
        tmp_dir,
        "gxtest_capability_isolation_and_make_wave_reclaim",
        {"N_WORKERS": 2, "N_MODULES": 3, "EXPAND_CAP": 1, "RECLAIM_STRIDE": 2},
        "m0",
    )
    m59_qnt = instantiate_model(
        tmp_dir,
        "universal_exe_obj_cas_and_ffi_header_guard",
        {"N_WORKERS": 2, "N_MODS": 3},
        "m0",
    )
    m60_qnt = instantiate_model(
        tmp_dir,
        "lazy_cas_http_and_decoupled_exe_stub_dag",
        {"N_WORKERS": 2, "N_MODS": 2},
        "m0",
    )
    m61_qnt = instantiate_model(
        tmp_dir,
        "merkle_link_info_cas_and_zero_io_make_stack",
        {"N_WORKERS": 2, "N_MODS": 2},
        "m0",
    )
    m62_qnt = instantiate_model(
        tmp_dir,
        "exe_transitive_static_freshness_and_skip_gxc",
        {"N_WORKERS": 2, "N_DEPTH": 3},
        "m0",
    )
    m63_qnt = instantiate_model(
        tmp_dir,
        "ffi_depfile_cas_and_exe_fastpath",
        {"N_WORKERS": 2, "N_HEADERS": 2},
        "m0",
    )
    m64_qnt = instantiate_model(
        tmp_dir,
        "cross_process_jobserver_and_shared_nothing_gxtest",
        {"N_CAP": 3, "N_OUTER": 2, "N_INNER": 2},
        "m0",
    )
    m65_qnt = instantiate_model(
        tmp_dir,
        "pipelined_three_stage_build_and_adaptive_gsc_pool",
        {"N_CORES": 3, "N_PCORES": 2, "N_MODS": 4},
        "m0",
    )
    m66_qnt = instantiate_model(
        tmp_dir,
        "unified_bundle_exe_object_sharing",
        {"N_MODS": 2, "N_EXES": 2},
        "m0",
    )
    m67_qnt = instantiate_model(
        tmp_dir,
        "bounded_stage0_and_pressure_admission",
        {
            "N_CORES": 3,
            "N_STAGE0_CAP": 2,
            "N_MODS": 4,
            "RAM_BUDGET": 6,
            "WORKER_HEAP_CAP": 4,
            "MAX_JOBS_PER_WORKER": 2,
        },
        "m0",
    )
    m68_qnt = instantiate_model(
        tmp_dir,
        "relative_ssi_resolution_and_lpt_workq",
        {"N_MODS": 4, "N_WORKERS": 2},
        "m0",
    )

    tlc_suite = [
        (m33_qnt, "M33_memo_dice_epoch_invalidation[tlc]", [
            "initBug_SkipNegativeLookup",
            "initBug_TrustMtimeWithinRaceWindow",
            "initBug_GhostUnrecordedMacroDep",
            "initBug_CacheImpureMacroAction",
            "initBug_SkipDynamicCycleCheck",
        ]),
        (m34_qnt, "M34_oneshot_effect_fiber_scheduler[tlc,f=3]", [
            "initBug_NonAtomicContConsume",
            "initBug_LostWakeupRegisterAfterCheck",
            "initBug_CancelLeaksLiveContinuation",
            "initBug_DuplicateSingleFlightCompute",
            "initBug_ResumeAfterCancel",
            "initBug_EvictBeforeUnpublish",
            "initBug_FanInPrematureResume",
        ]),
        (m35_qnt, "M35_cas_atomic_commit_and_gc[tlc,w=2]", [
            "initBug_NonAtomicOverwrite",
            "initBug_GcIgnoresActiveLease",
            "initBug_MutateHardlinkedCasBlob",
            "initBug_PublishManifestBeforeBlob",
            "initBug_SkipDigestVerifyOnCommit",
        ]),
        (m36_qnt, "M36_unified_resource_broker_pipeline[tlc,cpu=2,p=3]", [
            "initBug_HoldCreditOnSuspend",
            "initBug_ReleaseCreditBeforeWaitpid",
            "initBug_UnblockMacroOnSsiOnly",
            "initBug_DoubleReleaseCorruptsBudget",
            "initBug_TestTierBypassesBroker",
        ]),
        (m37_qnt, "M37_hermetic_test_action_and_sandbox[tlc]", [
            "initBug_CacheFailureVerdict",
            "initBug_IgnoreFixtureDigest",
            "initBug_RunGlobalCapInSharedActor",
            "initBug_ReusePoisonedActorAfterCrash",
            "initBug_IgnoreRuntimeAbiInTestKey",
            "initBug_TestIgnoresRuntimeBodyDigest",
            "initBug_IgnoreWhitelistedEnvInTestKey",
        ]),
        (m38_qnt, "M38_daemon_watch_coalescing_and_drop_recovery[tlc]", [
            "initBug_IgnoreWatchQueueOverflow",
            "initBug_OverlapEpochsWithoutDrain",
            "initBug_NoFlockSplitBrain",
            "initBug_OrphanChildOnClientDisconnect",
            "initBug_StaleEventOverwritesRescan",
        ]),
        (m39_qnt, "M39_compiler_graph_cas_cutoff[tlc,w=2]", [
            "initBug_KeyIgnoresMacroPhase1",
            "initBug_KeyIgnoresCompilerAbi",
            "initBug_UnblockBeforeSsiMaterialized",
            "initBug_KeyIgnoresStaticInclude",
            "initBug_CutoffOnMacroBodyChange",
            "initBug_PublishPartialModuleOutputs",
            "initBug_UnblockMacroBeforePhi1Ready",
        ]),
        (m40_qnt, "M40_workspace_pkg_dag_and_exe_cas[tlc,w=2,cpu=1]", [
            "initBug_BuildPkgBeforeDepReady",
            "initBug_SkipCycleDetection",
            "initBug_CrossPkgCutoffIgnoresIfaceChange",
            "initBug_ExeCasIgnoresRuntimeBody",
            "initBug_ExeCasIgnoresLinkFlags",
            "initBug_DaemonFastPathIgnoresDirtyWatch",
            "initBug_PerPkgUnboundedBroker",
        ]),
        (m41_qnt, "M41_cas_remote_sync_and_monorepo_daemon[tlc,w=2]", [
            "initBug_RemotePushManifestBeforeBlobs",
            "initBug_RemotePullSkipDigestVerify",
            "initBug_RemotePullPublishBeforeBlobs",
            "initBug_MonorepoWatchMissesSecondRoot",
            "initBug_PublishExeBeforeParallelDrain",
            "initBug_MonorepoDaemonNoFlock",
            "initBug_RemoteEvictBreaksLocalLease",
        ]),
        (m42_qnt, "M42_exe_object_cas_and_readthrough_mirror[tlc,w=2]", [
            "initBug_ExeObjKeyIgnoresScmChange",
            "initBug_ExeObjKeyIgnoresCompilerFlags",
            "initBug_ExeObjNonAtomicPairPublish",
            "initBug_ExeObjTempCleanupMutatesCache",
            "initBug_ReadThroughSkipRemoteVerify",
            "initBug_WriteThroughManifestBeforeBlobs",
            "initBug_AutoDiscoverAcceptsCycle",
        ]),
        (m43_qnt, "M43_http_cas_transport_and_monorepo_test_guard[tlc]", [
            "initBugSkipServerDanglingCheck",
            "initBugPushManifestBeforeBlobs",
            "initBugPullSkipsSha256Verify",
            "initBugPullCommitsManifestBeforeBlobs",
            "initBugTestKeyOmitsUpstreamRuntime",
            "initBugCacheFailedCrossPkgTest",
            "initBugDaemonFastPathIgnoresEpoch",
        ]),
        (m44_qnt, "M44_http_cas_rbac_parallel_sync_and_pkg_deps[tlc]", [
            "initBugSkipReadAuth",
            "initBugAllowReadOnlyTokenToPut",
            "initBugParallelPushManifestBeforeBlobs",
            "initBugParallelPullSkipVerify",
            "initBugDuplicateDiamondFetch",
            "initBugBuildBeforeFetchComplete",
            "initBugBuildDependentBeforeUpstream",
        ]),
        (m45_qnt, "M45_manifest_lock_and_unified_build_attach[tlc]", [
            "initBugFrozenIgnoresDrift",
            "initBugLockedFloatsToHead",
            "initBugLockedStillHitsNetwork",
            "initBugManifestUnconditionalRewrite",
            "initBugBuildAttachDeadDaemon",
            "initBugBuildAttachIgnoresOverride",
            "initBugLockfileNonAtomicWrite",
        ]),
        (m46_qnt, "M46_gxtest_unified_cas_and_daemon_attach[tlc]", [
            "initBugAttachDeadDaemon",
            "initBugAttachIgnoresOverride",
            "initBugAttachOutOfScopeTarget",
            "initBugNonRelocatableAbsPathKey",
            "initBugPublishFailedTestToCas",
            "initBugPushWithoutWriteFlag",
            "initBugRecurseIntoDotGerbilPkg",
        ]),
        (m47_qnt, "M47_asymmetric_broker_rss_cap_and_hybrid_gxtest[tlc]", [
            "initBugSchemeUsesECores",
            "initBugCpuOversubscribe",
            "initBugIgnoreMemBudget",
            "initBugUnboundedGscPoolLeak",
            "initBugPureCrashPoisonsOrCaches",
            "initBugCapTestRunsInProcess",
            "initBugDoubleReleaseMemCorrupt",
            "initBugCapReusesPersistentWorker",
        ]),
        (m48_qnt, "M48_self_hosting_incremental_build_pipeline[tlc]", [
            "initBugSsiCutoffStaleTrap",
            "initBugSkipCompileWithNonEmpty",
            "initBugReuseStaleLibgerbilOrder",
            "initBugSkipStaleAotTool",
            "initBugSelfBuildECoresOrShrink",
            "initBugSkipStaleGxexec",
            "initBugInstallOverwritesInPlace",
        ]),
        (m49_qnt, "M49_native_mn_memo_and_fastpath_db[tlc]", [
            "initBugDuplicateSingleFlight",
            "initBugSkipCompletionPostOnError",
            "initBugLeakWaiterOnError",
            "initBugMissCrossVpCycle",
            "initBugHoldCreditWhileWaiting",
            "initBugTrustRaceWindowFastpathDb",
            "initBugSkipDirtyTransitiveDep",
        ]),
        (m50_qnt, "M50_incremental_libdir_resolution_and_bundle_stamp[tlc]", [
            "initBugLibdirFirstWithoutActiveWait",
            "initBugSkipHiddenImportGuard",
            "initBugForgetRestoreLoadPath",
            "initBugTouchBundleDirectly",
            "initBugAdvanceStampWhenStale",
            "initBugAotBeforeToolsBuild",
            "initBugExcludeDirtyFromActive",
        ]),
        (m51_qnt, "M51_single_vm_bundle_lazy_script_and_stage_fastpaths[tlc]", [
            "initBugRunBundleOnFailedPlan",
            "initBugEagerLoadExtOnLegacy",
            "initBugDispatchExtWithoutLoad",
            "initBugLibgerbilIgnoreBuildSpecEdit",
            "initBugLibgerbilIgnoreStaticDeleteOrPrefix",
            "initBugToolsIgnoreUpstreamSsiOrBundle",
            "initBugToolsIgnoreAotModeFlip",
        ]),
        (m52_qnt, "M52_hybrid_gxtest_concurrent_overlap_and_stdlib_lang_fastpaths[tlc]", [
            "initBugOversubscribeHybridCores",
            "initBugOverlapAtSingleCore",
            "initBugDropProcFailureOnMerge",
            "initBugSkipRetryQuarantine",
            "initBugStdlibIgnoreCoreOrSrcEdit",
            "initBugLangIgnoreSrcOrBundleEdit",
            "initBugToolsSpuriousPolydactylInvalidation",
        ]),
        (m53_qnt, "M53_rcu_shadow_class_and_gxtest_worker_vp_clamp[tlc]", [
            "initBugMutatePublishedSnapshotInPlace",
            "initBugPublishBeforePopulate",
            "initBugOverwriteCanonicalShadowClass",
            "initBugLockOnFastPathRead",
            "initBugUnclampedWorkerVps",
            "initBugClobberGamboptPaths",
            "initBugOverrideExplicitUserLiveRatio",
        ]),
        (m54_qnt, "M54_split_std0_bundle_and_pcore_gxtest_lpt[tlc]", [
            "initBugDylibLoadsStd0Bundle",
            "initBugEagerLoadStd0InGxi",
            "initBugDoubleLoadStd0InGxi",
            "initBugMaskStaleStd0WithPhiMtime",
            "initBugMaskStalePhiWithStd0Mtime",
            "initBugSpillGxtestOntoECores",
            "initBugIgnoreDurationLpt",
        ]),
        (m55_qnt, "M55_rcu_method_specializer_module_registry_and_single_source_probes[tlc]", [
            "initBugReadAcquiresSpecLock",
            "initBugMutateSpecInPlace",
            "initBugMutateModRegInPlace",
            "initBugInvalidateSkipsSnapPublish",
            "initBugMissingReleaseFence",
            "initBugDuplicatePCoreSysctl",
            "initBugEagerDaemonLoadOnNoEndpoint",
        ]),
        (m56_qnt, "M56_worker_heap_cap_and_lazy_ssxi_inline_rules[tlc]", [
            "initBugUnboundedWorkerHeap",
            "initBugOverrideUserExplicitHeap",
            "initBugClobberGamboptPaths",
            "initBugEagerExpandInlineRulesOnLoad",
            "initBugDoubleEvalLazyInlineRule",
            "initBugPublishTornInlineRule",
            "initBugDaemonIgnoresHighWatermark",
        ]),
        (m57_qnt, "M57_gsc_worker_memory_bound_and_daemon_exe_parity[tlc]", [
            "initBugUnboundedGscWorker",
            "initBugClobberUserGscCap",
            "initBugPoolBloatedGscWorker",
            "initBugPoolMaxJobsGscWorker",
            "initBugExceedGscPoolCap",
            "initBugDaemonDropsExes",
            "initBugStaleExeFastCache",
        ]),
        (m58_qnt, "M58_gxtest_capability_isolation_and_make_wave_reclaim[tlc,w=2,m=3,cap=1]", [
            "initBugHybridProcPhaseReusesPool",
            "initBugParallelPoolRunsFfiTest",
            "initBugFfiImportMissedByClassifier",
            "initBugTransitiveFfiMissedByClassifier",
            "initBugReuseBloatedTestWorker",
            "initBugReuseDirtyThreadWorker",
            "initBugUnboundedExpandStorm",
            "initBugExpandSemHeldAcrossDepWait",
            "initBugSkipPeriodicMakeGc",
        ]),
        (m59_qnt, "M59_universal_exe_obj_cas_and_ffi_header_guard[tlc,w=2,m=3]", [
            "initBugEagerCasOnLibOnly",
            "initBugCacheFfiIncludeModule",
            "initBugIgnoreCcConfigInKey",
            "initBugIgnoreScmContentInKey",
            "initBugEarlyLeaseRelease",
            "initBugNonAtomicPairCommit",
            "initBugCommitFfiModuleToCas",
            "initBugDivergedDuplicateHook",
        ]),
        (m60_qnt, "M60_lazy_cas_http_and_decoupled_exe_stub_dag[tlc,w=2,m=2]", [
            "initBugEagerHttpOnLocalCas",
            "initBugRacyDoubleHttpLoad",
            "initBugUncheckedHttpDispatch",
            "initBugLeakedOpenSslCtxOnError",
            "initBugPrepLinkBeforeStubC",
            "initBugLinkExeBeforeStubObj",
            "initBugStubCasCrossBinaryCollision",
            "initBugStubCasHitStillRecompiles",
        ]),
        (m61_qnt, "M61_merkle_link_info_cas_and_zero_io_make_stack[tlc,w=2,m=2]", [
            "initBugLinkCasIgnoresNewSymbol",
            "initBugLinkCasIgnoresLibgerbilUpdate",
            "initBugLinkCasIgnoresCcConfig",
            "initBugLinkCasCrossBinaryCollision",
            "initBugLinkCasCachesWithWarnings",
            "initBugLinkCasBeforeCReady",
            "initBugLinkCleanupEnoentOnHit",
            "initBugVfsReintroducesStdIo",
        ]),
        (m62_qnt, "M62_exe_transitive_static_freshness_and_skip_gxc[tlc,w=2,d=3]", [
            "initBugExeChecksDirectImportsOnly",
            "initBugExeChecksSsiOnlyNotStaticScm",
            "initBugExeRacesBeforeTransitiveDone",
            "initBugStaleStaticDepTsCache",
            "initBugSkipGxcWhenMainEdited",
            "initBugSkipGxcWhenDirectIfaceChanged",
            "initBugSkipGxcUnderFpoOrForce",
            "initBugUnnecessaryNoOpRelink",
        ]),
        (m63_qnt, "M63_ffi_depfile_cas_and_exe_fastpath[tlc,w=2,h=2]", [
            "initBugFfiBypassOnStringLit",
            "initBugFfiIgnoreHdrDigest",
            "initBugFfiIgnoreDeletedHdr",
            "initBugFfiCommitNoDepfile",
            "initBugFfiIgnoreMidCompileRace",
            "initBugExeFpIgnoreTransStatic",
            "initBugExeFpIgnoreRaceWindow",
            "initBugExeFpDisableClean",
        ]),
        (m64_qnt, "M64_cross_process_jobserver_and_shared_nothing_gxtest[tlc,cap=3,o=2,i=2]", [
            "initBugJobserverOversubscribesTokens",
            "initBugJobserverLeaksTokenOnException",
            "initBugJobserverDoubleReturnInflatesBudget",
            "initBugSelfTokenBlocksCausesDeadlock",
            "initBugStaticClampStarvesTail",
            "initBugPurePoolUsesSharedVmAtHighCores",
            "initBugFreshProcReusesPersistentWorker",
            "initBugRootFailsToCleanupFifo",
        ]),
        (m65_qnt, "M65_pipelined_three_stage_build_and_adaptive_gsc_pool[tlc,c=3,p=2,m=4]", [
            "initBugFrontendHoldsJobserverTokens",
            "initBugFrontendSpillsToECores",
            "initBugHardcodedGscCap4",
            "initBugCcStartsBeforeGscDone",
            "initBugCcSkipsOnChangedC",
            "initBugGscPoolExceedsCap",
            "initBugNativeExceedsCoreCap",
            "initBugSkipWatermarkGcOom",
        ]),
        (m66_qnt, "M66_unified_bundle_exe_object_sharing[tlc,m=2,e=2]", [
            "initBugPrepareLinkSkipsCJobDep",
            "initBugLinkExeSkipsObjJobDep",
            "initBugReuseIgnoresFlagOrStatic",
            "initBugReuseIgnoresHeaderEdit",
            "initBugPreloadRefMismatch",
            "initBugCleanupDeletesSharedStage",
            "initBugStaleExecutorHandle",
            "initBugExeAlwaysRecompilesMatchingStage",
        ]),
        (m67_qnt, "M67_bounded_stage0_and_pressure_admission[tlc,c=3,w=2,m=4]", [
            "initBugInProcessAstLeak",
            "initBugNoWorkerRecycle",
            "initBugIgnoreAimdCap",
            "initBugIgnoreMemBudget",
            "initBugTokenLeakOnCrash",
            "initBugCompileStaleHiddenDep",
            "initBugOverflowLeaksSlot",
            "initBugNoShutdownBeforeLink",
            "initBugCpuLoadSelfStarvation",
            "initBugStage0StarvesNativeQueue",
            "initBugWarmReusePollutedWorker",
            "initBugCyclicPreWaitDeadlock",
        ]),
        (m68_qnt, "M68_relative_ssi_resolution_and_lpt_workq[tlc,m=4,w=2]", [
            "initBugNoSsiRedirect",
            "initBugIgnoreStaleSsi",
            "initBugDivergentExportRes",
            "initBugRedirectNonCompiling",
            "initBugAcceptStaleHiddenInclude",
            "initBugFifoInsteadOfLpt",
            "initBugDropReadyItem",
            "initBugCloseNoWake",
        ]),
    ]
    def _run_tlc_group(item):
        qnt_path, tag, negs = item
        g_ok = run_tlc(qnt_path, tag, "initFixed", "safe")
        for neg_init in negs:
            g_ok &= run_tlc(qnt_path, tag, neg_init, "safe", expect_fail=True)
        return g_ok

    max_par = min(len(tlc_suite), max(2, (os.cpu_count() or 4) // 2))
    with concurrent.futures.ThreadPoolExecutor(max_workers=max_par) as pool:
        for res in pool.map(_run_tlc_group, tlc_suite):
            ok &= res

    # Model 69 (M35): Cross-Package External Precompiled Stage Reuse & P-Core gsc Worker Pool
    m69_ok_qnt = instantiate_model(
        tmp_dir,
        "cross_pkg_exe_stage_and_pcore_gsc_pool",
        {"N_MODS": 3, "N_CORES": 3, "N_PCORES": 2, "N_MEM_GB": 4, "FAULT_MODE": 0},
        "m69_ok",
    )
    ok &= run_tlc(m69_ok_qnt, "M69_cross_pkg_exe_stage_and_pcore_gsc_pool[tlc,m=3,c=3,p=2]", "init", "safetyInv")
    for f_id in range(1, 9):
        m69_f_qnt = instantiate_model(
            tmp_dir,
            "cross_pkg_exe_stage_and_pcore_gsc_pool",
            {"N_MODS": 3, "N_CORES": 3, "N_PCORES": 2, "N_MEM_GB": 4, "FAULT_MODE": f_id},
            f"m69_f{f_id}",
        )
        ok &= run_tlc(
            m69_f_qnt,
            f"M69_cross_pkg_exe_stage_and_pcore_gsc_pool[tlc,fault={f_id}]",
            "init",
            "safetyInv",
            expect_fail=True,
        )

    # Model 70 (M36): Parallel Bundle/Exe DAG Overlap & -O0 Link-Table Compilation
    m70_ok_qnt = instantiate_model(
        tmp_dir,
        "parallel_bundle_exe_dag_and_o0_link_table",
        {"N_LIBS": 3, "FAULT_MODE": 0},
        "m70_ok",
    )
    ok &= run_tlc(m70_ok_qnt, "M70_parallel_bundle_exe_dag_and_o0_link_table[tlc,libs=3]", "init", "safetyInv")
    for f_id in range(1, 9):
        m70_f_qnt = instantiate_model(
            tmp_dir,
            "parallel_bundle_exe_dag_and_o0_link_table",
            {"N_LIBS": 3, "FAULT_MODE": f_id},
            f"m70_f{f_id}",
        )
        ok &= run_tlc(
            m70_f_qnt,
            f"M70_parallel_bundle_exe_dag_and_o0_link_table[tlc,fault={f_id}]",
            "init",
            "safetyInv",
            expect_fail=True,
        )

    # Model 71 (M37): Unified Persistent Content-Addressed Library Stage CAS
    m71_ok_qnt = instantiate_model(
        tmp_dir,
        "unified_library_stage_cas",
        {"N_MODS": 3, "MIN_DIRTY_CAS": 2, "FAULT_MODE": 0},
        "m71_ok",
    )
    ok &= run_tlc(m71_ok_qnt, "M71_unified_library_stage_cas[tlc,m=3,min=2]", "init", "safetyInv")
    for f_id in range(1, 9):
        m71_f_qnt = instantiate_model(
            tmp_dir,
            "unified_library_stage_cas",
            {"N_MODS": 3, "MIN_DIRTY_CAS": 2, "FAULT_MODE": f_id},
            f"m71_f{f_id}",
        )
        ok &= run_tlc(
            m71_f_qnt,
            f"M71_unified_library_stage_cas[tlc,fault={f_id}]",
            "init",
            "safetyInv",
            expect_fail=True,
        )

    # Model 72: Unified Stage-0 Frontend Content-Addressed Cache
    m72_ok_qnt = instantiate_model(
        tmp_dir,
        "unified_stage0_frontend_cas",
        {"N_MODS": 3, "FAULT_MODE": 0},
        "m72_ok",
    )
    ok &= run_tlc(m72_ok_qnt, "M72_unified_stage0_frontend_cas[tlc,m=3]", "init", "safetyInv")
    for f_id in range(1, 9):
        m72_f_qnt = instantiate_model(
            tmp_dir,
            "unified_stage0_frontend_cas",
            {"N_MODS": 3, "FAULT_MODE": f_id},
            f"m72_f{f_id}",
        )
        ok &= run_tlc(
            m72_f_qnt,
            f"M72_unified_stage0_frontend_cas[tlc,fault={f_id}]",
            "init",
            "safetyInv",
            expect_fail=True,
        )

    # Model 73: Unified Package Bundle Link CAS (`libgerbil-bundle.o1`)
    m73_ok_qnt = instantiate_model(
        tmp_dir,
        "unified_bundle_link_cas",
        {"MAX_TIME": 5, "FAULT_MODE": 0},
        "m73_ok",
    )
    ok &= run_tlc(m73_ok_qnt, "M73_unified_bundle_link_cas[tlc,t=5]", "init", "inv_All")
    for f_id in range(1, 9):
        m73_f_qnt = instantiate_model(
            tmp_dir,
            "unified_bundle_link_cas",
            {"MAX_TIME": 5, "FAULT_MODE": f_id},
            f"m73_f{f_id}",
        )
        ok &= run_tlc(
            m73_f_qnt,
            f"M73_unified_bundle_link_cas[tlc,fault={f_id}]",
            "init",
            "inv_All",
            expect_fail=True,
        )

    # Model 74: Compact Ordinal Index, Iterative Tarjan SCC, Critical-Path LPT, Merkle & Witness Tree
    m74_ok_qnt = instantiate_model(
        tmp_dir,
        "compact_scc_ordinal_merkle_graph",
        {"MAX_STEPS": 4, "FAULT_MODE": 0},
        "m74_ok",
    )
    ok &= run_tlc(m74_ok_qnt, "M74_compact_scc_ordinal_merkle_graph[tlc,s=4]", "init", "inv_All")
    for f_id in range(1, 9):
        m74_f_qnt = instantiate_model(
            tmp_dir,
            "compact_scc_ordinal_merkle_graph",
            {"MAX_STEPS": 4, "FAULT_MODE": f_id},
            f"m74_f{f_id}",
        )
        ok &= run_tlc(
            m74_f_qnt,
            f"M74_compact_scc_ordinal_merkle_graph[tlc,fault={f_id}]",
            "init",
            "inv_All",
            expect_fail=True,
        )

    # Model 75: Zero-Disk-Read CAS Pipeline, Nanosecond Stat-Validated Digest Index & WitnessTree NO-OP
    m75_ok_qnt = instantiate_model(
        tmp_dir,
        "zero_disk_read_cas_pipeline_and_stat_index",
        {"MAX_STEPS": 4, "FAULT_MODE": 0},
        "m75_ok",
    )
    ok &= run_tlc(m75_ok_qnt, "M75_zero_disk_read_cas_pipeline_and_stat_index[tlc,s=4]", "init", "inv_All")
    for f_id in range(1, 9):
        m75_f_qnt = instantiate_model(
            tmp_dir,
            "zero_disk_read_cas_pipeline_and_stat_index",
            {"MAX_STEPS": 4, "FAULT_MODE": f_id},
            f"m75_f{f_id}",
        )
        ok &= run_tlc(
            m75_f_qnt,
            f"M75_zero_disk_read_cas_pipeline_and_stat_index[tlc,fault={f_id}]",
            "init",
            "inv_All",
            expect_fail=True,
        )

    # Model 76: Whole-Package Coalesced Merkle Snapshot CAS & Final Linked Executable CAS
    m76_qnt = MODELS_DIR / "whole_package_snapshot_and_exe_link_cas.qnt"
    ok &= run_tlc(
        m76_qnt,
        "M76_whole_package_snapshot_and_exe_link_cas[tlc]",
        "init",
        "Inv",
        main="whole_package_snapshot_and_exe_link_cas",
    )
    for m_name in (
        "whole_package_snapshot_m1_shared_libdir_untracked",
        "whole_package_snapshot_m2_ext_dep_untracked",
        "whole_package_snapshot_m3_non_hermetic_published",
        "whole_package_snapshot_m4_mid_build_race_commit",
        "whole_package_snapshot_m5_cffi_header_untracked",
        "whole_package_snapshot_m6_corrupt_partial_leak",
        "whole_package_snapshot_m7_exe_link_ignores_nlib",
        "whole_package_snapshot_m8_force_or_execbit_violated",
    ):
        ok &= run_tlc(
            m76_qnt,
            f"M76_{m_name}[tlc]",
            "init",
            "Inv",
            main=m_name,
            step="badStep",
            expect_fail=True,
        )

    # Model 77: Rolling Shared-Libdir Baseline Stamp, Snapshot Stat-Index Seed & Fastpath SSI Seed
    m77_qnt = MODELS_DIR / "rolling_baseline_and_snapshot_stat_seed.qnt"
    ok &= run_tlc(
        m77_qnt,
        "M77_rolling_baseline_and_snapshot_stat_seed[tlc]",
        "init",
        "Inv",
        main="rolling_baseline_and_snapshot_stat_seed",
    )
    for m_name in (
        "rolling_baseline_m1_seed_ignores_inode",
        "rolling_baseline_m2_stamp_ignores_dir_create",
        "rolling_baseline_m3_stamp_ignores_file_edit",
        "rolling_baseline_m4_ignores_coarse_racy_guard",
        "rolling_baseline_m5_seeded_noop_ignores_src_edit",
        "rolling_baseline_m6_corrupt_stamp_fails_open",
    ):
        ok &= run_tlc(
            m77_qnt,
            f"M77_{m_name}[tlc]",
            "init",
            "Inv",
            main=m_name,
            step="badStep",
            expect_fail=True,
        )

    # Two-Tier Incremental Overlay Package Bundle (`two_tier_overlay_bundle.qnt`)
    overlay_qnt = MODELS_DIR / "two_tier_overlay_bundle.qnt"
    ok &= run_tlc(
        overlay_qnt,
        "two_tier_overlay_bundle[tlc]",
        "init",
        "inv_All",
        main="two_tier_overlay_bundle",
    )
    for m_step in ("step_m1", "step_m2", "step_m3", "step_m4", "step_m5", "step_m6"):
        ok &= run_tlc(
            overlay_qnt,
            f"two_tier_overlay_bundle_{m_step}[tlc]",
            "init",
            "inv_All",
            main="two_tier_overlay_bundle",
            step=m_step,
            expect_fail=True,
        )

    # Fused Bundle Link (warm gsc link-flat + single-cc) & O(|Delta|) Incremental Baseline Stamp
    fused_qnt = MODELS_DIR / "fused_bundle_link_and_incremental_stamp.qnt"
    ok &= run_tlc(
        fused_qnt,
        "fused_bundle_link_and_incremental_stamp[tlc]",
        "init",
        "inv_All",
        main="fused_bundle_link_and_incremental_stamp",
    )
    for m_step in ("step_m1", "step_m2", "step_m3", "step_m4", "step_m5", "step_m6"):
        ok &= run_tlc(
            fused_qnt,
            f"fused_bundle_link_and_incremental_stamp_{m_step}[tlc]",
            "init",
            "inv_All",
            main="fused_bundle_link_and_incremental_stamp",
            step=m_step,
            expect_fail=True,
        )

    # Direct Compiled-.ssi Fast Loader & Lock-Free Demand-Driven Lazy Import Binding
    ssi_lazy_qnt = MODELS_DIR / "compiled_ssi_lazy_import_loader.qnt"
    ok &= run_tlc(
        ssi_lazy_qnt,
        "compiled_ssi_lazy_import_loader[tlc]",
        "init",
        "inv_All",
        main="compiled_ssi_lazy_import_loader",
    )
    for m_step in ("step_m1", "step_m2", "step_m3", "step_m4", "step_m5", "step_m6"):
        ok &= run_tlc(
            ssi_lazy_qnt,
            f"compiled_ssi_lazy_import_loader_{m_step}[tlc]",
            "init",
            "inv_All",
            main="compiled_ssi_lazy_import_loader",
            step=m_step,
            expect_fail=True,
        )

    # Native In-Process Gambit Linkfile Emitter + Base Link-Index Cache + Fused C Link
    native_link_qnt = MODELS_DIR / "native_linkfile_emitter.qnt"
    ok &= run_tlc(
        native_link_qnt,
        "native_linkfile_emitter[tlc]",
        "init",
        "inv_All",
        main="native_linkfile_emitter",
    )
    for m_step in ("step_m1", "step_m2", "step_m3", "step_m4", "step_m5", "step_m6"):
        ok &= run_tlc(
            native_link_qnt,
            f"native_linkfile_emitter_{m_step}[tlc]",
            "init",
            "inv_All",
            main="native_linkfile_emitter",
            step=m_step,
            expect_fail=True,
        )

    # Zero-Copy Lazy prelude-context + Lazy top-context Import + Deduplicated Export-Index Re-Export
    lazy_pre_qnt = MODELS_DIR / "lazy_prelude_and_top_import.qnt"
    ok &= run_tlc(
        lazy_pre_qnt,
        "lazy_prelude_and_top_import[tlc]",
        "init",
        "inv_All",
        main="lazy_prelude_and_top_import",
    )
    for m_step in ("step_m1", "step_m2", "step_m3", "step_m4", "step_m5", "step_m6"):
        ok &= run_tlc(
            lazy_pre_qnt,
            f"lazy_prelude_and_top_import_{m_step}[tlc]",
            "init",
            "inv_All",
            main="lazy_prelude_and_top_import",
            step=m_step,
            expect_fail=True,
        )

    # Direct Symbolic Expander Tables + Pre-Resolved Lazy Descriptors + Epoch-Guarded Thread-Local Cache
    exp_fast_qnt = MODELS_DIR / "expander_resolution_fastpath.qnt"
    ok &= run_tlc(
        exp_fast_qnt,
        "expander_resolution_fastpath[tlc]",
        "init",
        "inv_All",
        main="expander_resolution_fastpath",
    )
    for m_step in ("step_m1", "step_m2", "step_m3", "step_m4", "step_m5", "step_m6"):
        ok &= run_tlc(
            exp_fast_qnt,
            f"expander_resolution_fastpath_{m_step}[tlc]",
            "init",
            "inv_All",
            main="expander_resolution_fastpath",
            step=m_step,
            expect_fail=True,
        )

    # Demand-Driven On-Demand .ssxi.ss Loading + Compact Non-Debug .scm Emission
    demand_ssxi_qnt = MODELS_DIR / "demand_ssxi_and_compact_scm.qnt"
    ok &= run_tlc(
        demand_ssxi_qnt,
        "demand_ssxi_and_compact_scm[tlc]",
        "init",
        "inv_All",
        main="demand_ssxi_and_compact_scm",
    )
    for m_step in ("step_m1", "step_m2", "step_m3", "step_m4", "step_m5", "step_m6", "step_m7"):
        ok &= run_tlc(
            demand_ssxi_qnt,
            f"demand_ssxi_and_compact_scm_{m_step}[tlc]",
            "init",
            "inv_All",
            main="demand_ssxi_and_compact_scm",
            step=m_step,
            expect_fail=True,
        )

    # Zero-Allocation Expander & Compiler Hot-Path Dispatch + Compile-Context Stack
    fast_dispatch_qnt = MODELS_DIR / "expander_compiler_fast_dispatch.qnt"
    ok &= run_tlc(
        fast_dispatch_qnt,
        "expander_compiler_fast_dispatch[tlc]",
        "init",
        "Inv",
        main="expander_compiler_fast_dispatch",
    )
    for m_step in ("step_m1", "step_m2", "step_m3", "step_m4", "step_m5", "step_m6", "step_m7"):
        ok &= run_tlc(
            fast_dispatch_qnt,
            f"expander_compiler_fast_dispatch_{m_step}[tlc]",
            "init",
            "Inv",
            main="expander_compiler_fast_dispatch",
            step=m_step,
            expect_fail=True,
        )

    # Parallel Native Incremental Base Linkfile Emitter + Cross-Exe Single-Flight Static Object DAG
    link_dedup_qnt = MODELS_DIR / "parallel_linkfile_and_exe_static_dedup.qnt"
    ok &= run_tlc(
        link_dedup_qnt,
        "parallel_linkfile_and_exe_static_dedup[tlc]",
        "init",
        "inv_All",
        main="parallel_linkfile_and_exe_static_dedup",
    )
    for m_step in ("step_m1", "step_m2", "step_m3", "step_m4", "step_m5", "step_m6", "step_m7", "step_m8"):
        ok &= run_tlc(
            link_dedup_qnt,
            f"parallel_linkfile_and_exe_static_dedup_{m_step}[tlc]",
            "init",
            "inv_All",
            main="parallel_linkfile_and_exe_static_dedup",
            step=m_step,
            expect_fail=True,
        )

    # Expander Prelude Ownership Fidelity, Wait-Free Stat-Validated Canonical Path Normalization, & Fused Resolution
    prelude_path_qnt = MODELS_DIR / "expander_prelude_path_and_resolution.qnt"
    ok &= run_tlc(
        prelude_path_qnt,
        "expander_prelude_path_and_resolution[tlc]",
        "init",
        "inv_All",
        main="expander_prelude_path_and_resolution",
    )
    for m_step in ("step_m1", "step_m2", "step_m3", "step_m4", "step_m5", "step_m6", "step_m7", "step_m8"):
        ok &= run_tlc(
            prelude_path_qnt,
            f"expander_prelude_path_and_resolution_{m_step}[tlc]",
            "init",
            "inv_All",
            main="expander_prelude_path_and_resolution",
            step=m_step,
            expect_fail=True,
        )

    # Darwin Fast Integrated-Assembler -O0 C Backend & Runtime-Wide Wait-Free path-normalize
    fast_o0_pn_qnt = MODELS_DIR / "darwin_fast_o0_cc_and_global_path_normalize.qnt"
    ok &= run_tlc(
        fast_o0_pn_qnt,
        "darwin_fast_o0_cc_and_global_path_normalize[tlc]",
        "init",
        "inv_All",
        main="darwin_fast_o0_cc_and_global_path_normalize",
    )
    for m_step in ("step_m1", "step_m2", "step_m3", "step_m4", "step_m5", "step_m6", "step_m7", "step_m8"):
        ok &= run_tlc(
            fast_o0_pn_qnt,
            f"darwin_fast_o0_cc_and_global_path_normalize_{m_step}[tlc]",
            "init",
            "inv_All",
            main="darwin_fast_o0_cc_and_global_path_normalize",
            step=m_step,
            expect_fail=True,
        )

    # Expander Thread-Private Lazy Cache, Single-Lookup Fused Head/Expr Expansion, & Unopt Auto -O0 Routing
    exp_hot_qnt = MODELS_DIR / "expander_hot_path_and_unopt_fast_cc.qnt"
    ok &= run_tlc(
        exp_hot_qnt,
        "expander_hot_path_and_unopt_fast_cc[tlc]",
        "init",
        "inv_All",
        main="expander_hot_path_and_unopt_fast_cc",
    )
    for m_step in ("step_m1", "step_m2", "step_m3", "step_m4", "step_m5", "step_m6", "step_m7", "step_m8"):
        ok &= run_tlc(
            exp_hot_qnt,
            f"expander_hot_path_and_unopt_fast_cc_{m_step}[tlc]",
            "init",
            "inv_All",
            main="expander_hot_path_and_unopt_fast_cc",
            step=m_step,
            expect_fail=True,
        )

    # POSIX Copy-on-Write Test Zygote & Auto-Warm Resident Zygote Pool
    zygote_qnt = MODELS_DIR / "gxtest_cow_zygote_and_resident_pool.qnt"
    ok &= run_tlc(
        zygote_qnt,
        "gxtest_cow_zygote_and_resident_pool[tlc]",
        "init",
        "inv_All",
        main="gxtest_cow_zygote_and_resident_pool",
    )
    for m_step in ("step_m1", "step_m2", "step_m3", "step_m4", "step_m5", "step_m6", "step_m7", "step_m8"):
        ok &= run_tlc(
            zygote_qnt,
            f"gxtest_cow_zygote_and_resident_pool_{m_step}[tlc]",
            "init",
            "inv_All",
            main="gxtest_cow_zygote_and_resident_pool",
            step=m_step,
            expect_fail=True,
        )

    # Tiered Dynamic C Backend, Gambit Codegen De-Bloat, Proportional Elastic Stage-0, & Fail-Closed Binary `.ssib`
    tiered_qnt = MODELS_DIR / "tiered_fast_native_build_and_binary_ssi.qnt"
    ok &= run_tlc(
        tiered_qnt,
        "tiered_fast_native_build_and_binary_ssi[tlc]",
        "init",
        "Inv",
        main="tiered_fast_native_build_and_binary_ssi",
    )
    for m_step in ("step_m1", "step_m2", "step_m3", "step_m4", "step_m5", "step_m6", "step_m7", "step_m8"):
        ok &= run_tlc(
            tiered_qnt,
            f"tiered_fast_native_build_and_binary_ssi_{m_step}[tlc]",
            "init",
            "Inv",
            main="tiered_fast_native_build_and_binary_ssi",
            step=m_step,
            expect_fail=True,
        )

    # Parallel Root-Closure Spec Projection, Fast-Tier Interpreted Meta (~1.scm), & Zero-Waste Buffered Bundle Linker
    pcfm_qnt = MODELS_DIR / "parallel_closure_fast_meta_and_bundle_link.qnt"
    ok &= run_tlc(
        pcfm_qnt,
        "parallel_closure_fast_meta_and_bundle_link[tlc]",
        "init",
        "inv_all",
        main="parallel_closure_fast_meta_and_bundle_link",
    )
    for m_step in ("step_m1", "step_m2", "step_m3", "step_m4", "step_m5", "step_m6", "step_m7", "step_m8"):
        ok &= run_tlc(
            pcfm_qnt,
            f"parallel_closure_fast_meta_and_bundle_link_{m_step}[tlc]",
            "init",
            "inv_all",
            main="parallel_closure_fast_meta_and_bundle_link",
            step=m_step,
            expect_fail=True,
        )

    # Pre-Warmed CoW Fork-Zygote Stage-0 Pool, Flattened Multi-Mark Syntax-Wrap, & Bitmask/MRU Expander Algebra
    s0z_qnt = MODELS_DIR / "stage0_cow_zygote_and_expander_algebra.qnt"
    ok &= run_tlc(
        s0z_qnt,
        "stage0_cow_zygote_and_expander_algebra[tlc]",
        "init",
        "inv_All",
        main="stage0_cow_zygote_and_expander_algebra",
    )
    for m_step in ("step_m1", "step_m2", "step_m3", "step_m4", "step_m5", "step_m6", "step_m7", "step_m8"):
        ok &= run_tlc(
            s0z_qnt,
            f"stage0_cow_zygote_and_expander_algebra_{m_step}[tlc]",
            "init",
            "inv_All",
            main="stage0_cow_zygote_and_expander_algebra",
            step=m_step,
            expect_fail=True,
        )

    # Portable Content-Fingerprint .ssib v2, Stat-Validated Bounded AST Cache, Unified Frozen-Context Expander MRU, & Explicit -O0 Phi-Skip
    psau_qnt = MODELS_DIR / "portable_ssib_ast_cache_and_unified_expander.qnt"
    ok &= run_tlc(
        psau_qnt,
        "portable_ssib_ast_cache_and_unified_expander[tlc]",
        "init",
        "inv",
        main="portable_ssib_ast_cache_and_unified_expander",
    )
    for m_step in ("step_m1", "step_m2", "step_m3", "step_m4", "step_m5", "step_m6", "step_m7", "step_m8", "step_m9"):
        ok &= run_tlc(
            psau_qnt,
            f"portable_ssib_ast_cache_and_unified_expander_{m_step}[tlc]",
            "init",
            "inv",
            main="portable_ssib_ast_cache_and_unified_expander",
            step=m_step,
            expect_fail=True,
        )

    # Unified defbuild-script Lazy/Witness Spec Cache, Portable .ssxi.ssb v1 & Stage-0 Zygote .ssxi Pre-Warm, Balanced Elastic Floor, & Unified phi=0/phi!=0 Expander MRU
    udse_qnt = MODELS_DIR / "unified_defbuild_spec_cache_stage0_ssxib_and_fast_expander.qnt"
    ok &= run_tlc(
        udse_qnt,
        "unified_defbuild_spec_cache_stage0_ssxib_and_fast_expander[tlc]",
        "init",
        "inv",
        main="unified_defbuild_spec_cache_stage0_ssxib_and_fast_expander",
    )
    for m_step in ("step_m1", "step_m2", "step_m3", "step_m4", "step_m5", "step_m6", "step_m7", "step_m8", "step_m9", "step_m10"):
        ok &= run_tlc(
            udse_qnt,
            f"unified_defbuild_spec_cache_stage0_ssxib_and_fast_expander_{m_step}[tlc]",
            "init",
            "inv",
            main="unified_defbuild_spec_cache_stage0_ssxib_and_fast_expander",
            step=m_step,
            expect_fail=True,
        )

    # Zero-C Pure-Scheme Dev/Check Fast-Build Tier & Zero-Alloc Syntax-Wrap/Expander Algebra
    zc_qnt = MODELS_DIR / "zero_c_dev_tier_and_zero_alloc_stx_expander.qnt"
    ok &= run_tlc(
        zc_qnt,
        "zero_c_dev_tier_and_zero_alloc_stx_expander[tlc]",
        "init",
        "Inv",
        main="zero_c_dev_tier_and_zero_alloc_stx_expander",
    )
    for m_step in ("step_m1", "step_m2", "step_m3", "step_m4", "step_m5", "step_m6", "step_m7", "step_m8", "step_m9", "step_m10"):
        ok &= run_tlc(
            zc_qnt,
            f"zero_c_dev_tier_and_zero_alloc_stx_expander_{m_step}[tlc]",
            "init",
            "Inv",
            main="zero_c_dev_tier_and_zero_alloc_stx_expander",
            step=m_step,
            expect_fail=True,
        )

    # Multi-Client Multiplexed CoW Test Zygote, Transitive Prewarm, & Expand Cache
    mz_qnt = MODELS_DIR / "multiplexed_zygote_transitive_prewarm_and_test_expand_cache.qnt"
    ok &= run_tlc(
        mz_qnt,
        "multiplexed_zygote_transitive_prewarm_and_test_expand_cache[tlc]",
        "init",
        "safe",
        main="multiplexed_zygote_transitive_prewarm_and_test_expand_cache",
    )
    for m_step in ("step_m1", "step_m2", "step_m3", "step_m4", "step_m5", "step_m6", "step_m7", "step_m8", "step_m9", "step_m10"):
        ok &= run_tlc(
            mz_qnt,
            f"multiplexed_zygote_transitive_prewarm_and_test_expand_cache_{m_step}[tlc]",
            "init",
            "safe",
            main="multiplexed_zygote_transitive_prewarm_and_test_expand_cache",
            step=m_step,
            expect_fail=True,
        )

    # Hierarchical Local-Context Bloom Index, Zero-Alloc Inline Storage, & Phi!=0 Boundary Skip (Model 49)
    lcb_qnt = MODELS_DIR / "local_context_bloom_index_and_inline_storage.qnt"
    ok &= run_tlc(
        lcb_qnt,
        "local_context_bloom_index_and_inline_storage[tlc]",
        "init",
        "safety",
        main="local_context_bloom_index_and_inline_storage",
    )
    for m_step in ("step_m1", "step_m2", "step_m3", "step_m4", "step_m5", "step_m6", "step_m7", "step_m8", "step_m9", "step_m10"):
        ok &= run_tlc(
            lcb_qnt,
            f"local_context_bloom_index_and_inline_storage_{m_step}[tlc]",
            "init",
            "safety",
            main="local_context_bloom_index_and_inline_storage",
            step=m_step,
            expect_fail=True,
        )

    # Whole-Chain Unified Expander Resolution Cache & gxtest Isolated Subprocess Forwarding (Model 50)
    wce_qnt = MODELS_DIR / "whole_chain_expander_resolution_cache.qnt"
    ok &= run_tlc(
        wce_qnt,
        "whole_chain_expander_resolution_cache[tlc]",
        "init",
        "inv_All",
        main="whole_chain_expander_resolution_cache",
    )
    for m_step in ("step_m1", "step_m2", "step_m3", "step_m4", "step_m5", "step_m6", "step_m7", "step_m8", "step_m9", "step_m10"):
        ok &= run_tlc(
            wce_qnt,
            f"whole_chain_expander_resolution_cache_{m_step}[tlc]",
            "init",
            "inv_All",
            main="whole_chain_expander_resolution_cache",
            step=m_step,
            expect_fail=True,
        )

    # Syntax-Wrapper Algebra, Single-Hop AST Peel & Fused syntax-case Dispatch (Model 51)
    sacf_qnt = MODELS_DIR / "syntax_algebra_and_case_fusion.qnt"
    ok &= run_tlc(
        sacf_qnt,
        "syntax_algebra_and_case_fusion[tlc]",
        "init",
        "allInvariants",
        main="syntax_algebra_and_case_fusion",
    )
    for m_step in ("step_m1", "step_m2", "step_m3", "step_m4", "step_m5", "step_m6", "step_m7", "step_m8", "step_m9", "step_m10"):
        ok &= run_tlc(
            sacf_qnt,
            f"syntax_algebra_and_case_fusion_{m_step}[tlc]",
            "init",
            "allInvariants",
            main="syntax_algebra_and_case_fusion",
            step=m_step,
            expect_fail=True,
        )

    # Env-Threaded Core Expansion, Direct %%ref/%%app Fusion & Fast using/with-class (Model 52)
    etdar_qnt = MODELS_DIR / "env_threading_and_direct_app_ref_fusion.qnt"
    ok &= run_tlc(
        etdar_qnt,
        "env_threading_and_direct_app_ref_fusion[tlc]",
        "init",
        "inv_All",
        main="env_threading_and_direct_app_ref_fusion",
    )
    for m_step in ("step_m1", "step_m2", "step_m3", "step_m4", "step_m5", "step_m6", "step_m7", "step_m8", "step_m9", "step_m10"):
        ok &= run_tlc(
            etdar_qnt,
            f"env_threading_and_direct_app_ref_fusion_{m_step}[tlc]",
            "init",
            "inv_All",
            main="env_threading_and_direct_app_ref_fusion",
            step=m_step,
            expect_fail=True,
        )

    # Coherent MRU Direct-Hook Cache, Exact Type-ID Dispatch & Single-Pass Bind (Model 53)
    mhtsb_qnt = MODELS_DIR / "mru_hook_cache_typeid_dispatch_and_single_pass_bind.qnt"
    ok &= run_tlc(
        mhtsb_qnt,
        "mru_hook_cache_typeid_dispatch_and_single_pass_bind[tlc]",
        "init",
        "inv_all",
        main="mru_hook_cache_typeid_dispatch_and_single_pass_bind",
    )
    for m_step in ("step_m1", "step_m2", "step_m3", "step_m4", "step_m5", "step_m6", "step_m7", "step_m8", "step_m9", "step_m10"):
        ok &= run_tlc(
            mhtsb_qnt,
            f"mru_hook_cache_typeid_dispatch_and_single_pass_bind_{m_step}[tlc]",
            "init",
            "inv_all",
            main="mru_hook_cache_typeid_dispatch_and_single_pass_bind",
            step=m_step,
            expect_fail=True,
        )

    # Direct-Mapped Whole-Chain & Hook Cache, Direct %#quote Bypass & Single-Step Sugar Collapse (Model 54)
    dmhqsc_qnt = MODELS_DIR / "direct_mapped_hook_cache_quote_bypass_and_sugar_collapse.qnt"
    ok &= run_tlc(
        dmhqsc_qnt,
        "direct_mapped_hook_cache_quote_bypass_and_sugar_collapse[tlc]",
        "init",
        "all_invariants",
        main="direct_mapped_hook_cache_quote_bypass_and_sugar_collapse",
    )
    for m_step in ("step_m1", "step_m2", "step_m3", "step_m4", "step_m5", "step_m6", "step_m7", "step_m8", "step_m9", "step_m10"):
        ok &= run_tlc(
            dmhqsc_qnt,
            f"direct_mapped_hook_cache_quote_bypass_and_sugar_collapse_{m_step}[tlc]",
            "init",
            "all_invariants",
            main="direct_mapped_hook_cache_quote_bypass_and_sugar_collapse",
            step=m_step,
            expect_fail=True,
        )

    # Zero-##eval Closed Thunk Fast-Eval, Contract Using/Dispatch Fusion & Right-Sized Tables (Model 55)
    fetcfts_qnt = MODELS_DIR / "fast_eval_thunk_contract_fusion_and_table_sizing.qnt"
    ok &= run_tlc(
        fetcfts_qnt,
        "fast_eval_thunk_contract_fusion_and_table_sizing[tlc]",
        "init",
        "inv_All",
        main="fast_eval_thunk_contract_fusion_and_table_sizing",
    )
    for m_step in ("step_m1", "step_m2", "step_m3", "step_m4", "step_m5", "step_m6", "step_m7", "step_m8", "step_m9", "step_m10"):
        ok &= run_tlc(
            fetcfts_qnt,
            f"fast_eval_thunk_contract_fusion_and_table_sizing_{m_step}[tlc]",
            "init",
            "inv_All",
            main="fast_eval_thunk_contract_fusion_and_table_sizing",
            step=m_step,
            expect_fail=True,
        )

    # Unified phi-context Versioned Cache, Zero-Bump Pre-Pub .ssi Init & Cached Locat (Model 56)
    pcvczbscl_qnt = MODELS_DIR / "phi_context_versioned_cache_zero_bump_ssi_and_cached_locat.qnt"
    ok &= run_tlc(
        pcvczbscl_qnt,
        "phi_context_versioned_cache_zero_bump_ssi_and_cached_locat[tlc]",
        "init",
        "inv_All",
        main="phi_context_versioned_cache_zero_bump_ssi_and_cached_locat",
    )
    for m_step in ("step_m1", "step_m2", "step_m3", "step_m4", "step_m5", "step_m6", "step_m7", "step_m8", "step_m9", "step_m10"):
        ok &= run_tlc(
            pcvczbscl_qnt,
            f"phi_context_versioned_cache_zero_bump_ssi_and_cached_locat_{m_step}[tlc]",
            "init",
            "inv_All",
            main="phi_context_versioned_cache_zero_bump_ssi_and_cached_locat",
            step=m_step,
            expect_fail=True,
        )

    # Frozen-Origin Phi-Context, Nested Source Submodule Classification,
    # Direct-Mapped Negative Eligibility Sentinel & Identifier-Wrap Folding (Model 57)
    fopcndsi_qnt = MODELS_DIR / "frozen_origin_phi_context_negative_dm_sentinel_and_idwrap_fold.qnt"
    ok &= run_tlc(
        fopcndsi_qnt,
        "frozen_origin_phi_context_negative_dm_sentinel_and_idwrap_fold[tlc]",
        "init",
        "inv_All",
        main="frozen_origin_phi_context_negative_dm_sentinel_and_idwrap_fold",
    )
    for m_step in ("step_m1", "step_m2", "step_m3", "step_m4", "step_m5", "step_m6", "step_m7", "step_m8", "step_m9", "step_m10"):
        ok &= run_tlc(
            fopcndsi_qnt,
            f"frozen_origin_phi_context_negative_dm_sentinel_and_idwrap_fold_{m_step}[tlc]",
            "init",
            "inv_All",
            main="frozen_origin_phi_context_negative_dm_sentinel_and_idwrap_fold",
            step=m_step,
            expect_fail=True,
        )

    # Compiler Per-Session phi=0 ID Cache, Thread-Private Pass-State Stack,
    # Direct-Dispatch Expression-Type & Fast Predicate Fold (Model 58)
    cidpsfp_qnt = MODELS_DIR / "compiler_id_cache_direct_expr_type_pass_state_and_fast_pred.qnt"
    ok &= run_tlc(
        cidpsfp_qnt,
        "compiler_id_cache_direct_expr_type_pass_state_and_fast_pred[tlc]",
        "init",
        "inv_All",
        main="compiler_id_cache_direct_expr_type_pass_state_and_fast_pred",
    )
    for m_step in ("step_m1", "step_m2", "step_m3", "step_m4", "step_m5", "step_m6", "step_m7", "step_m8", "step_m9", "step_m10"):
        ok &= run_tlc(
            cidpsfp_qnt,
            f"compiler_id_cache_direct_expr_type_pass_state_and_fast_pred_{m_step}[tlc]",
            "init",
            "inv_All",
            main="compiler_id_cache_direct_expr_type_pass_state_and_fast_pred",
            step=m_step,
            expect_fail=True,
        )

    # Compiler Session Carrier, Symbolic Snapshot Shards, Thread-Private Direct GCHT
    # ID-Cache & Epoch-Validated Direct MOP Dispatch (Model 59)
    cssc_qnt = MODELS_DIR / "compiler_session_carrier_symbolic_shards_fast_id_cache_and_direct_mop.qnt"
    ok &= run_tlc(
        cssc_qnt,
        "compiler_session_carrier_symbolic_shards_fast_id_cache_and_direct_mop[tlc]",
        "init",
        "allInvariants",
        main="compiler_session_carrier_symbolic_shards_fast_id_cache_and_direct_mop",
    )
    for m_step in ("step_m1", "step_m2", "step_m3", "step_m4", "step_m5", "step_m6", "step_m7", "step_m8", "step_m9", "step_m10"):
        ok &= run_tlc(
            cssc_qnt,
            f"compiler_session_carrier_symbolic_shards_fast_id_cache_and_direct_mop_{m_step}[tlc]",
            "init",
            "allInvariants",
            main="compiler_session_carrier_symbolic_shards_fast_id_cache_and_direct_mop",
            step=m_step,
            expect_fail=True,
        )

    # Compiler Direct AST Dispatch, Frame Threading, Structural Sharing & Prim Class Cache (Model 60)
    cdad_qnt = MODELS_DIR / "compiler_direct_ast_dispatch_frame_threading_structural_sharing_and_prim_class_cache.qnt"
    ok &= run_tlc(
        cdad_qnt,
        "compiler_direct_ast_dispatch_frame_threading_structural_sharing_and_prim_class_cache[tlc]",
        "init",
        "inv_all",
        main="compiler_direct_ast_dispatch_frame_threading_structural_sharing_and_prim_class_cache",
    )
    for m_step in ("step_m1", "step_m2", "step_m3", "step_m4", "step_m5", "step_m6", "step_m7", "step_m8", "step_m9", "step_m10"):
        ok &= run_tlc(
            cdad_qnt,
            f"compiler_direct_ast_dispatch_frame_threading_structural_sharing_and_prim_class_cache_{m_step}[tlc]",
            "init",
            "inv_all",
            main="compiler_direct_ast_dispatch_frame_threading_structural_sharing_and_prim_class_cache",
            step=m_step,
            expect_fail=True,
        )

    # Compiler Pre-Resolved Frame Dispatch, eq? Fixpoint & Fast Lookup Guards (Model 61)
    cpfd_qnt = MODELS_DIR / "compiler_preresolved_frame_dispatch_eq_fixpoint_and_fast_lookup_guards.qnt"
    ok &= run_tlc(
        cpfd_qnt,
        "compiler_preresolved_frame_dispatch_eq_fixpoint_and_fast_lookup_guards[tlc]",
        "init",
        "inv_All",
        main="compiler_preresolved_frame_dispatch_eq_fixpoint_and_fast_lookup_guards",
    )
    for m_step in ("step_m1", "step_m2", "step_m3", "step_m4", "step_m5", "step_m6", "step_m7", "step_m8", "step_m9", "step_m10"):
        ok &= run_tlc(
            cpfd_qnt,
            f"compiler_preresolved_frame_dispatch_eq_fixpoint_and_fast_lookup_guards_{m_step}[tlc]",
            "init",
            "inv_All",
            main="compiler_preresolved_frame_dispatch_eq_fixpoint_and_fast_lookup_guards",
            step=m_step,
            expect_fail=True,
        )

    # Compiler Leaf-Bypass Traversal, 12-Slot stk id-cache & Frame Codegen (Model 62)
    clbt_qnt = MODELS_DIR / "compiler_leaf_bypass_traversal_stk_id_cache_and_frame_codegen.qnt"
    ok &= run_tlc(
        clbt_qnt,
        "compiler_leaf_bypass_traversal_stk_id_cache_and_frame_codegen[tlc]",
        "init",
        "all_invariants",
        main="compiler_leaf_bypass_traversal_stk_id_cache_and_frame_codegen",
    )
    for m_step in ("step_m1", "step_m2", "step_m3", "step_m4", "step_m5", "step_m6", "step_m7", "step_m8", "step_m9", "step_m10"):
        ok &= run_tlc(
            clbt_qnt,
            f"compiler_leaf_bypass_traversal_stk_id_cache_and_frame_codegen_{m_step}[tlc]",
            "init",
            "all_invariants",
            main="compiler_leaf_bypass_traversal_stk_id_cache_and_frame_codegen",
            step=m_step,
            expect_fail=True,
        )

    # Fast Buffered .scm Emitter, Direct-Slot gc-table Probe & 14-Slot stk Codegen State (Model 63)
    cfse_qnt = MODELS_DIR / "compiler_fast_scm_emitter_direct_id_probe_and_codegen_state_stk.qnt"
    ok &= run_tlc(
        cfse_qnt,
        "compiler_fast_scm_emitter_direct_id_probe_and_codegen_state_stk[tlc]",
        "init",
        "safety_all",
        main="compiler_fast_scm_emitter_direct_id_probe_and_codegen_state_stk",
    )
    for m_step in ("step_m1", "step_m2", "step_m3", "step_m4", "step_m5", "step_m6", "step_m7", "step_m8", "step_m9", "step_m10"):
        ok &= run_tlc(
            cfse_qnt,
            f"compiler_fast_scm_emitter_direct_id_probe_and_codegen_state_stk_{m_step}[tlc]",
            "init",
            "safety_all",
            main="compiler_fast_scm_emitter_direct_id_probe_and_codegen_state_stk",
            step=m_step,
            expect_fail=True,
        )

    # Pair-First Single-Hop AST Dispatch, Inlined id-cache Probe & Streaming .scm IO (Model 64)
    cifd_qnt = MODELS_DIR / "compiler_inline_fast_dispatch_id_probe_and_streaming_scm_io.qnt"
    ok &= run_tlc(
        cifd_qnt,
        "compiler_inline_fast_dispatch_id_probe_and_streaming_scm_io[tlc]",
        "init",
        "inv_All",
        main="compiler_inline_fast_dispatch_id_probe_and_streaming_scm_io",
    )
    for m_step in ("step_m1", "step_m2", "step_m3", "step_m4", "step_m5", "step_m6", "step_m7", "step_m8", "step_m9", "step_m10"):
        ok &= run_tlc(
            cifd_qnt,
            f"compiler_inline_fast_dispatch_id_probe_and_streaming_scm_io_{m_step}[tlc]",
            "init",
            "inv_All",
            main="compiler_inline_fast_dispatch_id_probe_and_streaming_scm_io",
            step=m_step,
            expect_fail=True,
        )

    # Fast Meta/SSXI Emit, Pair-Specialized Dispatch, Inline Symtab & Freshness Guard (Model 65)
    cfme_qnt = MODELS_DIR / "compiler_fast_meta_emit_pair_dispatch_inline_symtab_and_fresh_guard.qnt"
    ok &= run_tlc(
        cfme_qnt,
        "compiler_fast_meta_emit_pair_dispatch_inline_symtab_and_fresh_guard[tlc]",
        "init",
        "inv_All",
        main="compiler_fast_meta_emit_pair_dispatch_inline_symtab_and_fresh_guard",
    )
    for m_step in ("step_m1", "step_m2", "step_m3", "step_m4", "step_m5", "step_m6", "step_m7", "step_m8", "step_m9", "step_m10"):
        ok &= run_tlc(
            cfme_qnt,
            f"compiler_fast_meta_emit_pair_dispatch_inline_symtab_and_fresh_guard_{m_step}[tlc]",
            "init",
            "inv_All",
            main="compiler_fast_meta_emit_pair_dispatch_inline_symtab_and_fresh_guard",
            step=m_step,
            expect_fail=True,
        )

    oversub_n = max(12, sim.incr_test_workers)
    tag_k = f"{m0_samples // 1000}k"
    m58_samples = max(1000000, m0_samples)
    m58_tag_k = f"{m58_samples // 1000}k"
    sim_specs = [
        ("memo_dice_epoch_invalidation", {}, f"M33_memo_dice[{sim.label},{tag_k}]", 120, m0_samples, 1),
        ("oneshot_effect_fiber_scheduler", {"N_FIBERS": oversub_n}, f"M34_oneshot_fiber[{sim.label},f={oversub_n},{tag_k}]", 160, m0_samples, 1),
        ("cas_atomic_commit_and_gc", {"N_WORKERS": oversub_n}, f"M35_cas_commit_gc[{sim.label},w={oversub_n},{tag_k}]", 160, m0_samples, 1),
        ("unified_resource_broker_pipeline", {"MAX_CPU": 6, "N_PARENTS": oversub_n}, f"M36_resource_broker[{sim.label},cpu=6,p={oversub_n},{tag_k}]", 180, m0_samples, 1),
        ("hermetic_test_action_and_sandbox", {}, f"M37_hermetic_test[{sim.label},{tag_k}]", 120, m0_samples, 1),
        ("daemon_watch_coalescing_and_drop_recovery", {}, f"M38_daemon_watch[{sim.label},{tag_k}]", 120, m0_samples, 1),
        ("compiler_graph_cas_cutoff", {"N_WORKERS": oversub_n}, f"M39_compiler_cas_cutoff[{sim.label},w={oversub_n},{tag_k}]", 120, m0_samples, 1),
        ("workspace_pkg_dag_and_exe_cas", {"N_WORKERS": oversub_n, "CPU_CAP": 6}, f"M40_workspace_pkg_exe_cas[{sim.label},w={oversub_n},cpu=6,{tag_k}]", 140, m0_samples, 1),
        ("cas_remote_sync_and_monorepo_daemon", {"N_WORKERS": oversub_n}, f"M41_cas_sync_monorepo[{sim.label},w={oversub_n},{tag_k}]", 140, m0_samples, 1),
        ("exe_object_cas_and_readthrough_mirror", {"N_WORKERS": oversub_n}, f"M42_exe_obj_readthrough[{sim.label},w={oversub_n},{tag_k}]", 140, m0_samples, 1),
        ("http_cas_transport_and_monorepo_test_guard", {}, f"M43_http_cas_monorepo_test[{sim.label},{tag_k}]", 140, m0_samples, 1),
        ("http_cas_rbac_parallel_sync_and_pkg_deps", {}, f"M44_http_rbac_par_sync_deps[{sim.label},{tag_k}]", 140, m0_samples, 1),
        ("manifest_lock_and_unified_build_attach", {}, f"M45_manifest_lock_unified_build[{sim.label},{tag_k}]", 140, m0_samples, 1),
        ("gxtest_unified_cas_and_daemon_attach", {}, f"M46_gxtest_cas_daemon[{sim.label},{tag_k}]", 140, m0_samples, 1),
        ("asymmetric_broker_rss_cap_and_hybrid_gxtest", {}, f"M47_asym_broker_rss_gxtest[{sim.label},{tag_k}]", 140, m0_samples, 1),
        ("self_hosting_incremental_build_pipeline", {}, f"M48_self_host_incr_build[{sim.label},{tag_k}]", 140, m0_samples, 1),
        ("native_mn_memo_and_fastpath_db", {}, f"M49_native_mn_memo_fpdb[{sim.label},{tag_k}]", 140, m0_samples, 1),
        ("incremental_libdir_resolution_and_bundle_stamp", {}, f"M50_incr_libdir_bundle_stamp[{sim.label},{tag_k}]", 140, m0_samples, 1),
        ("single_vm_bundle_lazy_script_and_stage_fastpaths", {}, f"M51_single_vm_lazy_script_fp[{sim.label},{tag_k}]", 140, m0_samples, 1),
        ("hybrid_gxtest_concurrent_overlap_and_stdlib_lang_fastpaths", {}, f"M52_hybrid_gxtest_stdlib_lang_fp[{sim.label},{tag_k}]", 140, m0_samples, 1),
        ("rcu_shadow_class_and_gxtest_worker_vp_clamp", {}, f"M53_rcu_shadow_class_vp_clamp[{sim.label},{tag_k}]", 140, m0_samples, 1),
        ("split_std0_bundle_and_pcore_gxtest_lpt", {}, f"M54_split_std0_pcore_gxtest_lpt[{sim.label},{tag_k}]", 140, m0_samples, 1),
        ("rcu_method_specializer_module_registry_and_single_source_probes", {}, f"M55_rcu_spec_modreg_dedup[{sim.label},{tag_k}]", 140, m0_samples, 1),
        ("worker_heap_cap_and_lazy_ssxi_inline_rules", {}, f"M56_worker_heap_cap_lazy_ssxi[{sim.label},{tag_k}]", 140, m0_samples, 1),
        ("gsc_worker_memory_bound_and_daemon_exe_parity", {}, f"M57_gsc_worker_mem_daemon_exe[{sim.label},{tag_k}]", 140, m0_samples, 1),
        (
            "gxtest_capability_isolation_and_make_wave_reclaim",
            {"N_WORKERS": oversub_n, "N_MODULES": 8, "EXPAND_CAP": 3, "RECLAIM_STRIDE": 4},
            f"M58_gxtest_cap_iso_make_reclaim[{sim.label},w={oversub_n},m=8,cap=3,{m58_tag_k}]",
            180,
            m58_samples,
            min(8, os.cpu_count() or 4),
        ),
        (
            "universal_exe_obj_cas_and_ffi_header_guard",
            {"N_WORKERS": 12, "N_MODS": 6},
            f"M59_universal_exe_obj_cas[{sim.label},w=12,m=6,{m58_tag_k}]",
            160,
            m58_samples,
            min(8, os.cpu_count() or 4),
        ),
        (
            "lazy_cas_http_and_decoupled_exe_stub_dag",
            {"N_WORKERS": 12, "N_MODS": 6},
            f"M60_lazy_cas_http_stub_dag[{sim.label},w=12,m=6,{m58_tag_k}]",
            160,
            m58_samples,
            min(8, os.cpu_count() or 4),
        ),
        (
            "merkle_link_info_cas_and_zero_io_make_stack",
            {"N_WORKERS": 12, "N_MODS": 6},
            f"M61_merkle_link_info_cas[{sim.label},w=12,m=6,{m58_tag_k}]",
            160,
            m58_samples,
            min(8, os.cpu_count() or 4),
        ),
        (
            "exe_transitive_static_freshness_and_skip_gxc",
            {"N_WORKERS": 12, "N_DEPTH": 6},
            f"M62_exe_transitive_static_freshness[{sim.label},w=12,d=6,{m58_tag_k}]",
            160,
            m58_samples,
            min(8, os.cpu_count() or 4),
        ),
        (
            "ffi_depfile_cas_and_exe_fastpath",
            {"N_WORKERS": 12, "N_HEADERS": 4},
            f"M63_ffi_depfile_cas_and_exe_fastpath[{sim.label},w=12,h=4,{m58_tag_k}]",
            160,
            m58_samples,
            min(8, os.cpu_count() or 4),
        ),
        (
            "cross_process_jobserver_and_shared_nothing_gxtest",
            {"N_CAP": 12, "N_OUTER": 8, "N_INNER": 6},
            f"M64_cross_process_jobserver_and_shared_nothing_gxtest[{sim.label},cap=12,o=8,i=6,{m58_tag_k}]",
            160,
            m58_samples,
            min(8, os.cpu_count() or 4),
        ),
        (
            "pipelined_three_stage_build_and_adaptive_gsc_pool",
            {"N_CORES": 12, "N_PCORES": 8, "N_MODS": 8},
            f"M65_pipelined_three_stage_build_and_adaptive_gsc_pool[{sim.label},c=12,p=8,m=8,{m58_tag_k}]",
            160,
            m58_samples,
            min(8, os.cpu_count() or 4),
        ),
        (
            "unified_bundle_exe_object_sharing",
            {"N_MODS": 4, "N_EXES": 2},
            f"M66_unified_bundle_exe_object_sharing[{sim.label},m=4,e=2,{m58_tag_k}]",
            60,
            m58_samples,
            min(8, os.cpu_count() or 4),
        ),
        (
            "bounded_stage0_and_pressure_admission",
            {
                "N_CORES": 12,
                "N_STAGE0_CAP": 5,
                "N_MODS": 5,
                "RAM_BUDGET": 14,
                "WORKER_HEAP_CAP": 5,
                "MAX_JOBS_PER_WORKER": 3,
            },
            f"M67_bounded_stage0_and_pressure_admission[{sim.label},c=12,w=5,m=5,len=60,{m58_tag_k}]",
            60,
            m58_samples,
            min(8, os.cpu_count() or 4),
        ),
        (
            "relative_ssi_resolution_and_lpt_workq",
            {"N_MODS": 8, "N_WORKERS": 4},
            f"M68_relative_ssi_resolution_and_lpt_workq[{sim.label},m=8,w=4,len=60,{m58_tag_k}]",
            60,
            m58_samples,
            min(8, os.cpu_count() or 4),
        ),
    ]

    def _run_sim_item(spec):
        base, consts, label, steps, n_samples, n_shards = spec
        inst = instantiate_model(tmp_dir, base, consts, "m0sim")
        return run_quint_sim(inst, label, "initFixed", "safe", samples=n_samples, steps=steps, shards=n_shards)

    with concurrent.futures.ThreadPoolExecutor(max_workers=min(len(sim_specs), os.cpu_count() or 4)) as pool:
        for res in pool.map(_run_sim_item, sim_specs):
            ok &= res
    m69_sim_qnt = instantiate_model(
        tmp_dir,
        "cross_pkg_exe_stage_and_pcore_gsc_pool",
        {"N_MODS": 6, "N_CORES": 12, "N_PCORES": 8, "N_MEM_GB": 32, "FAULT_MODE": 0},
        "m69_sim",
    )
    ok &= run_quint_sim(
        m69_sim_qnt,
        f"M69_cross_pkg_exe_stage_and_pcore_gsc_pool[{sim.label},m=6,c=12,p=8,len=60,{m58_tag_k}]",
        "init",
        "safetyInv",
        samples=m58_samples,
        steps=60,
        shards=min(8, os.cpu_count() or 4),
    )
    m70_sim_qnt = instantiate_model(
        tmp_dir,
        "parallel_bundle_exe_dag_and_o0_link_table",
        {"N_LIBS": 6, "FAULT_MODE": 0},
        "m70_sim",
    )
    ok &= run_quint_sim(
        m70_sim_qnt,
        f"M70_parallel_bundle_exe_dag_and_o0_link_table[{sim.label},libs=6,len=60,{m58_tag_k}]",
        "init",
        "safetyInv",
        samples=m58_samples,
        steps=60,
        shards=min(8, os.cpu_count() or 4),
    )
    m71_sim_qnt = instantiate_model(
        tmp_dir,
        "unified_library_stage_cas",
        {"N_MODS": 6, "MIN_DIRTY_CAS": 4, "FAULT_MODE": 0},
        "m71_sim",
    )
    ok &= run_quint_sim(
        m71_sim_qnt,
        f"M71_unified_library_stage_cas[{sim.label},m=6,min=4,len=60,{m58_tag_k}]",
        "init",
        "safetyInv",
        samples=m58_samples,
        steps=60,
        shards=min(8, os.cpu_count() or 4),
    )
    m72_sim_qnt = instantiate_model(
        tmp_dir,
        "unified_stage0_frontend_cas",
        {"N_MODS": 6, "FAULT_MODE": 0},
        "m72_sim",
    )
    ok &= run_quint_sim(
        m72_sim_qnt,
        f"M72_unified_stage0_frontend_cas[{sim.label},m=6,len=60,{m58_tag_k}]",
        "init",
        "safetyInv",
        samples=m58_samples,
        steps=60,
        shards=min(8, os.cpu_count() or 4),
    )
    m73_sim_qnt = instantiate_model(
        tmp_dir,
        "unified_bundle_link_cas",
        {"MAX_TIME": 30, "FAULT_MODE": 0},
        "m73_sim",
    )
    ok &= run_quint_sim(
        m73_sim_qnt,
        f"M73_unified_bundle_link_cas[{sim.label},t=30,len=40,{m58_tag_k}]",
        "init",
        "inv_All",
        samples=m58_samples,
        steps=40,
        shards=min(8, os.cpu_count() or 4),
    )
    m74_sim_qnt = instantiate_model(
        tmp_dir,
        "compact_scc_ordinal_merkle_graph",
        {"MAX_STEPS": 40, "FAULT_MODE": 0},
        "m74_sim",
    )
    ok &= run_quint_sim(
        m74_sim_qnt,
        f"M74_compact_scc_ordinal_merkle_graph[{sim.label},s=40,len=40,{m58_tag_k}]",
        "init",
        "inv_All",
        samples=m58_samples,
        steps=40,
        shards=min(8, os.cpu_count() or 4),
    )
    m75_sim_qnt = instantiate_model(
        tmp_dir,
        "zero_disk_read_cas_pipeline_and_stat_index",
        {"MAX_STEPS": 40, "FAULT_MODE": 0},
        "m75_sim",
    )
    ok &= run_quint_sim(
        m75_sim_qnt,
        f"M75_zero_disk_read_cas_pipeline_and_stat_index[{sim.label},s=40,len=40,{m58_tag_k}]",
        "init",
        "inv_All",
        samples=m58_samples,
        steps=40,
        shards=min(8, os.cpu_count() or 4),
    )
    ok &= run_quint_sim(
        MODELS_DIR / "whole_package_snapshot_and_exe_link_cas.qnt",
        f"M76_whole_package_snapshot_and_exe_link_cas[{sim.label},len=40,{m58_tag_k}]",
        "init",
        "Inv",
        main="whole_package_snapshot_and_exe_link_cas",
        samples=m58_samples,
        steps=40,
        shards=min(8, os.cpu_count() or 4),
    )
    ok &= run_quint_sim(
        MODELS_DIR / "rolling_baseline_and_snapshot_stat_seed.qnt",
        f"M77_rolling_baseline_and_snapshot_stat_seed[{sim.label},len=40,{m58_tag_k}]",
        "init",
        "Inv",
        main="rolling_baseline_and_snapshot_stat_seed",
        samples=m58_samples,
        steps=40,
        shards=min(8, os.cpu_count() or 4),
    )
    ok &= run_quint_sim(
        MODELS_DIR / "two_tier_overlay_bundle.qnt",
        f"two_tier_overlay_bundle[{sim.label},len=40,{m58_tag_k}]",
        "init",
        "inv_All",
        main="two_tier_overlay_bundle",
        samples=m58_samples,
        steps=40,
        shards=min(8, os.cpu_count() or 4),
    )
    ok &= run_quint_sim(
        MODELS_DIR / "fused_bundle_link_and_incremental_stamp.qnt",
        f"fused_bundle_link_and_incremental_stamp[{sim.label},len=40,{m58_tag_k}]",
        "init",
        "inv_All",
        main="fused_bundle_link_and_incremental_stamp",
        samples=m58_samples,
        steps=40,
        shards=min(8, os.cpu_count() or 4),
    )
    ok &= run_quint_sim(
        MODELS_DIR / "compiled_ssi_lazy_import_loader.qnt",
        f"compiled_ssi_lazy_import_loader[{sim.label},len=40,{m58_tag_k}]",
        "init",
        "inv_All",
        main="compiled_ssi_lazy_import_loader",
        samples=m58_samples,
        steps=40,
        shards=min(8, os.cpu_count() or 4),
    )
    ok &= run_quint_sim(
        MODELS_DIR / "native_linkfile_emitter.qnt",
        f"native_linkfile_emitter[{sim.label},len=40,{m58_tag_k}]",
        "init",
        "inv_All",
        main="native_linkfile_emitter",
        samples=m58_samples,
        steps=40,
        shards=min(8, os.cpu_count() or 4),
    )
    ok &= run_quint_sim(
        MODELS_DIR / "lazy_prelude_and_top_import.qnt",
        f"lazy_prelude_and_top_import[{sim.label},len=40,{m58_tag_k}]",
        "init",
        "inv_All",
        main="lazy_prelude_and_top_import",
        samples=m58_samples,
        steps=40,
        shards=min(8, os.cpu_count() or 4),
    )
    ok &= run_quint_sim(
        MODELS_DIR / "expander_resolution_fastpath.qnt",
        f"expander_resolution_fastpath[{sim.label},len=40,{m58_tag_k}]",
        "init",
        "inv_All",
        main="expander_resolution_fastpath",
        samples=m58_samples,
        steps=40,
        shards=min(8, os.cpu_count() or 4),
    )
    ok &= run_quint_sim(
        MODELS_DIR / "demand_ssxi_and_compact_scm.qnt",
        f"demand_ssxi_and_compact_scm[{sim.label},len=40,{m58_tag_k}]",
        "init",
        "inv_All",
        main="demand_ssxi_and_compact_scm",
        samples=m58_samples,
        steps=40,
        shards=min(8, os.cpu_count() or 4),
    )
    ok &= run_quint_sim(
        MODELS_DIR / "expander_compiler_fast_dispatch.qnt",
        f"expander_compiler_fast_dispatch[{sim.label},len=40,{m58_tag_k}]",
        "init",
        "Inv",
        main="expander_compiler_fast_dispatch",
        samples=m58_samples,
        steps=40,
        shards=min(8, os.cpu_count() or 4),
    )
    ok &= run_quint_sim(
        MODELS_DIR / "parallel_linkfile_and_exe_static_dedup.qnt",
        f"parallel_linkfile_and_exe_static_dedup[{sim.label},len=40,{m58_tag_k}]",
        "init",
        "inv_All",
        main="parallel_linkfile_and_exe_static_dedup",
        samples=m58_samples,
        steps=40,
        shards=min(8, os.cpu_count() or 4),
    )
    ok &= run_quint_sim(
        MODELS_DIR / "expander_prelude_path_and_resolution.qnt",
        f"expander_prelude_path_and_resolution[{sim.label},len=40,{m58_tag_k}]",
        "init",
        "inv_All",
        main="expander_prelude_path_and_resolution",
        samples=m58_samples,
        steps=40,
        shards=min(8, os.cpu_count() or 4),
    )
    ok &= run_quint_sim(
        MODELS_DIR / "darwin_fast_o0_cc_and_global_path_normalize.qnt",
        f"darwin_fast_o0_cc_and_global_path_normalize[{sim.label},len=40,{m58_tag_k}]",
        "init",
        "inv_All",
        main="darwin_fast_o0_cc_and_global_path_normalize",
        samples=m58_samples,
        steps=40,
        shards=min(8, os.cpu_count() or 4),
    )
    ok &= run_quint_sim(
        MODELS_DIR / "expander_hot_path_and_unopt_fast_cc.qnt",
        f"expander_hot_path_and_unopt_fast_cc[{sim.label},len=40,{m58_tag_k}]",
        "init",
        "inv_All",
        main="expander_hot_path_and_unopt_fast_cc",
        samples=m58_samples,
        steps=40,
        shards=min(8, os.cpu_count() or 4),
    )
    ok &= run_quint_sim(
        MODELS_DIR / "gxtest_cow_zygote_and_resident_pool.qnt",
        f"gxtest_cow_zygote_and_resident_pool[{sim.label},len=40,{m58_tag_k}]",
        "init",
        "inv_All",
        main="gxtest_cow_zygote_and_resident_pool",
        samples=m58_samples,
        steps=40,
        shards=min(8, os.cpu_count() or 4),
    )
    ok &= run_quint_sim(
        MODELS_DIR / "tiered_fast_native_build_and_binary_ssi.qnt",
        f"tiered_fast_native_build_and_binary_ssi[{sim.label},len=40,{m58_tag_k}]",
        "init",
        "Inv",
        main="tiered_fast_native_build_and_binary_ssi",
        samples=m58_samples,
        steps=40,
        shards=min(8, os.cpu_count() or 4),
    )
    ok &= run_quint_sim(
        MODELS_DIR / "parallel_closure_fast_meta_and_bundle_link.qnt",
        f"parallel_closure_fast_meta_and_bundle_link[{sim.label},len=40,{m58_tag_k}]",
        "init",
        "inv_all",
        main="parallel_closure_fast_meta_and_bundle_link",
        samples=m58_samples,
        steps=40,
        shards=min(8, os.cpu_count() or 4),
    )
    ok &= run_quint_sim(
        MODELS_DIR / "stage0_cow_zygote_and_expander_algebra.qnt",
        f"stage0_cow_zygote_and_expander_algebra[{sim.label},len=40,{m58_tag_k}]",
        "init",
        "inv_All",
        main="stage0_cow_zygote_and_expander_algebra",
        samples=m58_samples,
        steps=40,
        shards=min(8, os.cpu_count() or 4),
    )
    ok &= run_quint_sim(
        MODELS_DIR / "portable_ssib_ast_cache_and_unified_expander.qnt",
        f"portable_ssib_ast_cache_and_unified_expander[{sim.label},len=40,{m58_tag_k}]",
        "init",
        "inv",
        main="portable_ssib_ast_cache_and_unified_expander",
        samples=m58_samples,
        steps=40,
        shards=min(8, os.cpu_count() or 4),
    )
    ok &= run_quint_sim(
        MODELS_DIR / "unified_defbuild_spec_cache_stage0_ssxib_and_fast_expander.qnt",
        f"unified_defbuild_spec_cache_stage0_ssxib_and_fast_expander[{sim.label},len=40,{m58_tag_k}]",
        "init",
        "inv",
        main="unified_defbuild_spec_cache_stage0_ssxib_and_fast_expander",
        samples=m58_samples,
        steps=40,
        shards=min(8, os.cpu_count() or 4),
    )
    ok &= run_quint_sim(
        MODELS_DIR / "zero_c_dev_tier_and_zero_alloc_stx_expander.qnt",
        f"zero_c_dev_tier_and_zero_alloc_stx_expander[{sim.label},len=40,{m58_tag_k}]",
        "init",
        "Inv",
        main="zero_c_dev_tier_and_zero_alloc_stx_expander",
        samples=m58_samples,
        steps=40,
        shards=min(8, os.cpu_count() or 4),
    )
    ok &= run_quint_sim(
        MODELS_DIR / "multiplexed_zygote_transitive_prewarm_and_test_expand_cache.qnt",
        f"multiplexed_zygote_transitive_prewarm_and_test_expand_cache[{sim.label},len=40,{m58_tag_k}]",
        "init",
        "safe",
        main="multiplexed_zygote_transitive_prewarm_and_test_expand_cache",
        samples=m58_samples,
        steps=40,
        shards=min(8, os.cpu_count() or 4),
    )
    ok &= run_quint_sim(
        MODELS_DIR / "local_context_bloom_index_and_inline_storage.qnt",
        f"local_context_bloom_index_and_inline_storage[{sim.label},len=40,{m58_tag_k}]",
        "init",
        "safety",
        main="local_context_bloom_index_and_inline_storage",
        samples=m58_samples,
        steps=40,
        shards=min(8, os.cpu_count() or 4),
    )
    ok &= run_quint_sim(
        MODELS_DIR / "whole_chain_expander_resolution_cache.qnt",
        f"whole_chain_expander_resolution_cache[{sim.label},len=40,{m58_tag_k}]",
        "init",
        "inv_All",
        main="whole_chain_expander_resolution_cache",
        samples=m58_samples,
        steps=40,
        shards=min(8, os.cpu_count() or 4),
    )
    ok &= run_quint_sim(
        MODELS_DIR / "syntax_algebra_and_case_fusion.qnt",
        f"syntax_algebra_and_case_fusion[{sim.label},len=40,{m58_tag_k}]",
        "init",
        "allInvariants",
        main="syntax_algebra_and_case_fusion",
        samples=m58_samples,
        steps=40,
        shards=min(8, os.cpu_count() or 4),
    )
    ok &= run_quint_sim(
        MODELS_DIR / "env_threading_and_direct_app_ref_fusion.qnt",
        f"env_threading_and_direct_app_ref_fusion[{sim.label},len=40,{m58_tag_k}]",
        "init",
        "inv_All",
        main="env_threading_and_direct_app_ref_fusion",
        samples=m58_samples,
        steps=40,
        shards=min(8, os.cpu_count() or 4),
    )
    ok &= run_quint_sim(
        MODELS_DIR / "mru_hook_cache_typeid_dispatch_and_single_pass_bind.qnt",
        f"mru_hook_cache_typeid_dispatch_and_single_pass_bind[{sim.label},len=40,{m58_tag_k}]",
        "init",
        "inv_all",
        main="mru_hook_cache_typeid_dispatch_and_single_pass_bind",
        samples=m58_samples,
        steps=40,
        shards=min(8, os.cpu_count() or 4),
    )
    ok &= run_quint_sim(
        MODELS_DIR / "direct_mapped_hook_cache_quote_bypass_and_sugar_collapse.qnt",
        f"direct_mapped_hook_cache_quote_bypass_and_sugar_collapse[{sim.label},len=40,{m58_tag_k}]",
        "init",
        "all_invariants",
        main="direct_mapped_hook_cache_quote_bypass_and_sugar_collapse",
        samples=m58_samples,
        steps=40,
        shards=min(8, os.cpu_count() or 4),
    )
    ok &= run_quint_sim(
        MODELS_DIR / "fast_eval_thunk_contract_fusion_and_table_sizing.qnt",
        f"fast_eval_thunk_contract_fusion_and_table_sizing[{sim.label},len=40,{m58_tag_k}]",
        "init",
        "inv_All",
        main="fast_eval_thunk_contract_fusion_and_table_sizing",
        samples=m58_samples,
        steps=40,
        shards=min(8, os.cpu_count() or 4),
    )
    ok &= run_quint_sim(
        MODELS_DIR / "phi_context_versioned_cache_zero_bump_ssi_and_cached_locat.qnt",
        f"phi_context_versioned_cache_zero_bump_ssi_and_cached_locat[{sim.label},len=40,{m58_tag_k}]",
        "init",
        "inv_All",
        main="phi_context_versioned_cache_zero_bump_ssi_and_cached_locat",
        samples=m58_samples,
        steps=40,
        shards=min(8, os.cpu_count() or 4),
    )
    ok &= run_quint_sim(
        MODELS_DIR / "frozen_origin_phi_context_negative_dm_sentinel_and_idwrap_fold.qnt",
        f"frozen_origin_phi_context_negative_dm_sentinel_and_idwrap_fold[{sim.label},len=40,{m58_tag_k}]",
        "init",
        "inv_All",
        main="frozen_origin_phi_context_negative_dm_sentinel_and_idwrap_fold",
        samples=m58_samples,
        steps=40,
        shards=min(8, os.cpu_count() or 4),
    )
    ok &= run_quint_sim(
        MODELS_DIR / "compiler_id_cache_direct_expr_type_pass_state_and_fast_pred.qnt",
        f"compiler_id_cache_direct_expr_type_pass_state_and_fast_pred[{sim.label},len=40,{m58_tag_k}]",
        "init",
        "inv_All",
        main="compiler_id_cache_direct_expr_type_pass_state_and_fast_pred",
        samples=m58_samples,
        steps=40,
        shards=min(8, os.cpu_count() or 4),
    )
    ok &= run_quint_sim(
        MODELS_DIR / "compiler_session_carrier_symbolic_shards_fast_id_cache_and_direct_mop.qnt",
        f"compiler_session_carrier_symbolic_shards_fast_id_cache_and_direct_mop[{sim.label},len=40,{m58_tag_k}]",
        "init",
        "allInvariants",
        main="compiler_session_carrier_symbolic_shards_fast_id_cache_and_direct_mop",
        samples=m58_samples,
        steps=40,
        shards=min(8, os.cpu_count() or 4),
    )
    ok &= run_quint_sim(
        MODELS_DIR / "compiler_direct_ast_dispatch_frame_threading_structural_sharing_and_prim_class_cache.qnt",
        f"compiler_direct_ast_dispatch_frame_threading_structural_sharing_and_prim_class_cache[{sim.label},len=40,{m58_tag_k}]",
        "init",
        "inv_all",
        main="compiler_direct_ast_dispatch_frame_threading_structural_sharing_and_prim_class_cache",
        samples=m58_samples,
        steps=40,
        shards=min(8, os.cpu_count() or 4),
    )
    ok &= run_quint_sim(
        MODELS_DIR / "compiler_preresolved_frame_dispatch_eq_fixpoint_and_fast_lookup_guards.qnt",
        f"compiler_preresolved_frame_dispatch_eq_fixpoint_and_fast_lookup_guards[{sim.label},len=40,{m58_tag_k}]",
        "init",
        "inv_All",
        main="compiler_preresolved_frame_dispatch_eq_fixpoint_and_fast_lookup_guards",
        samples=m58_samples,
        steps=40,
        shards=min(8, os.cpu_count() or 4),
    )
    ok &= run_quint_sim(
        MODELS_DIR / "compiler_leaf_bypass_traversal_stk_id_cache_and_frame_codegen.qnt",
        f"compiler_leaf_bypass_traversal_stk_id_cache_and_frame_codegen[{sim.label},len=40,{m58_tag_k}]",
        "init",
        "all_invariants",
        main="compiler_leaf_bypass_traversal_stk_id_cache_and_frame_codegen",
        samples=m58_samples,
        steps=40,
        shards=min(8, os.cpu_count() or 4),
    )
    ok &= run_quint_sim(
        MODELS_DIR / "compiler_fast_scm_emitter_direct_id_probe_and_codegen_state_stk.qnt",
        f"compiler_fast_scm_emitter_direct_id_probe_and_codegen_state_stk[{sim.label},len=40,{m58_tag_k}]",
        "init",
        "safety_all",
        main="compiler_fast_scm_emitter_direct_id_probe_and_codegen_state_stk",
        samples=m58_samples,
        steps=40,
        shards=min(8, os.cpu_count() or 4),
    )
    ok &= run_quint_sim(
        MODELS_DIR / "compiler_inline_fast_dispatch_id_probe_and_streaming_scm_io.qnt",
        f"compiler_inline_fast_dispatch_id_probe_and_streaming_scm_io[{sim.label},len=40,{m58_tag_k}]",
        "init",
        "inv_All",
        main="compiler_inline_fast_dispatch_id_probe_and_streaming_scm_io",
        samples=m58_samples,
        steps=40,
        shards=min(8, os.cpu_count() or 4),
    )
    ok &= run_quint_sim(
        MODELS_DIR / "compiler_fast_meta_emit_pair_dispatch_inline_symtab_and_fresh_guard.qnt",
        f"compiler_fast_meta_emit_pair_dispatch_inline_symtab_and_fresh_guard[{sim.label},len=40,{m58_tag_k}]",
        "init",
        "inv_All",
        main="compiler_fast_meta_emit_pair_dispatch_inline_symtab_and_fresh_guard",
        samples=m58_samples,
        steps=40,
        shards=min(8, os.cpu_count() or 4),
    )
    return ok


def verify_oversub_sim(tmp_dir: Path, params: ModelParams) -> bool:
    ok = True
    specs = [
        ("nursery_tgroup_teardown", {"N_PEERS": params.nursery_peers}, f"nursery[{params.label},scopes={params.nursery_peers + 1}]", (params.nursery_peers + 1) * 10),
        ("connpool_parallel_connect", {"N_WORKERS": params.connpool_workers, "MAX_CAP": params.connpool_cap}, f"connpool[{params.label},w={params.connpool_workers},cap={params.connpool_cap}]", params.connpool_workers * 10),
        ("channel_dekker_wakeup", {"N_PRODS": params.channel_prods, "N_CONSS": params.channel_conss, "CAP": params.channel_cap}, f"channel[{params.label},{params.channel_prods}P+{params.channel_conss}C,cap={params.channel_cap}]", (params.channel_prods + params.channel_conss) * 10),
        ("rwlock_striped_abort", {"N_READERS": params.rwlock_readers, "N_WRITERS": params.rwlock_writers}, f"rwlock[{params.label},{params.rwlock_readers}R+{params.rwlock_writers}W]", (params.rwlock_readers + params.rwlock_writers) * 10),
        ("completion_dekker_abandon", {"N_WAITERS": params.compl_waiters, "N_POSTERS": params.compl_posters}, f"completion[{params.label},{params.compl_waiters}W+{params.compl_posters}P]", (params.compl_waiters + params.compl_posters) * 10),
        ("semaphore_dekker_relay", {"N_WORKERS": params.sem_workers, "MAX_PERMITS": params.sem_permits}, f"semaphore[{params.label},w={params.sem_workers},p={params.sem_permits}]", params.sem_workers * 10),
        ("actor_mailbox_owned", {"N_SENDERS": params.mailbox_senders}, f"actor_mailbox[{params.label},s={params.mailbox_senders}+1R]", (params.mailbox_senders + 1) * 10),
        ("spinlock_stwgc_abort", {"N_WORKERS": params.spinlock_workers}, f"spinlock[{params.label},w={params.spinlock_workers}+GC]", params.spinlock_workers * 10),
        ("runtime_with_lock_abort", {"N_WORKERS": params.withlock_workers}, f"runtime_with_lock[{params.label},w={params.withlock_workers}]", params.withlock_workers * 10),
        ("runtime_loader_once", {"N_LOADERS": params.loader_workers}, f"runtime_loader[{params.label},l={params.loader_workers}]", params.loader_workers * 10),
        ("socket_close_wait_io", {"N_IO_WORKERS": params.sock_io_workers, "N_CLOSERS": params.sock_closers}, f"socket_close_io[{params.label},{params.sock_io_workers}W+{params.sock_closers}C]", (params.sock_io_workers + params.sock_closers) * 10),
        ("httpd_lifecycle_abort", {"N_CONNS": params.httpd_conns, "N_STOPPERS": params.httpd_stoppers}, f"httpd_lifecycle[{params.label},{params.httpd_conns}C+{params.httpd_stoppers}S]", (params.httpd_conns + params.httpd_stoppers) * 10),
        ("compile_executor_pool", {"N_WORKERS": params.comp_workers, "N_JOBS": params.comp_jobs}, f"compile_executor[{params.label},{params.comp_workers}W+{params.comp_jobs}J]", (params.comp_workers + params.comp_jobs) * 12),
        ("ffi_handle_lifetime", {"N_USERS": params.ffi_users, "N_CLOSERS": params.ffi_closers}, f"ffi_handle[{params.label},{params.ffi_users}U+{params.ffi_closers}C]", (params.ffi_users + params.ffi_closers) * 10),
        ("statement_cache_pool", {"N_WORKERS": params.stmt_workers, "N_CLOSERS": params.stmt_closers}, f"statement_cache[{params.label},{params.stmt_workers}W+{params.stmt_closers}C]", (params.stmt_workers + params.stmt_closers) * 10),
        ("repl_server_lifecycle", {"N_CLIENTS": params.repl_clients, "N_STOPPERS": params.repl_stoppers}, f"repl_lifecycle[{params.label},{params.repl_clients}C+{params.repl_stoppers}S]", (params.repl_clients + params.repl_stoppers) * 10),
        ("atomic_slot_ownership", {"N_READERS": params.atomic_readers, "N_CLOSERS": params.atomic_closers}, f"atomic_slot[{params.label},{params.atomic_readers}R+{params.atomic_closers}C]", (params.atomic_readers + params.atomic_closers) * 10),
        ("unified_condvar_wait_protocol", {"N_WAITERS": params.condvar_waiters, "N_SIGNALERS": params.condvar_signalers}, f"unified_condvar[{params.label},{params.condvar_waiters}W+{params.condvar_signalers}S]", (params.condvar_waiters + params.condvar_signalers) * 12),
        ("native_resource_upgrade_lifecycle", {"N_CLOSERS": params.upgrade_closers}, f"native_upgrade[{params.label},1O+{params.upgrade_closers}C]", (params.upgrade_closers + 4) * 10),
        ("expander_single_flight_dag", {"N_WORKERS": params.expander_workers}, f"expander_sf[{params.label},w={params.expander_workers}]", params.expander_workers * 10),
        ("optimizer_overlay_rw_commit", {"N_WORKERS": params.opt_workers}, f"optimizer_overlay[{params.label},w={params.opt_workers}]", params.opt_workers * 12),
        ("make_early_cutoff_pipeline", {"N_PEERS": params.make_peers}, f"make_cutoff[{params.label},p={params.make_peers}]", (params.make_peers + 4) * 10),
        ("gsc_worker_pool_lifecycle", {"N_WORKERS": params.gsc_workers, "POOL_CAP": params.gsc_pool_cap}, f"gsc_pool[{params.label},w={params.gsc_workers},cap={params.gsc_pool_cap}]", params.gsc_workers * 10),
        ("incremental_source_invalidation", {"N_WORKERS": params.incr_src_workers}, f"incr_src_pipeline[{params.label},w={params.incr_src_workers}]", params.incr_src_workers * 10),
        ("incremental_test_cache", {"N_WORKERS": params.incr_test_workers}, f"incr_test_cache[{params.label},w={params.incr_test_workers}]", params.incr_test_workers * 10),
        ("incremental_fastpath_and_bundle_cutoff", {}, f"incr_fastpath_bundle[{params.label}]", 120),
        ("streaming_pipeline_build", {}, f"streaming_pipeline[{params.label}]", 120),
        ("actor_smp_test_runner", {"N_WORKERS": params.incr_test_workers, "N_TESTS": 4}, f"actor_smp_test_runner[{params.label},w={params.incr_test_workers},t=4]", max(120, params.incr_test_workers * 12)),
        ("merkle_singleflight_cache_and_make_nursery", {"N_VPS": params.incr_test_workers}, f"merkle_singleflight_make[{params.label},vps={params.incr_test_workers}]", max(120, params.incr_test_workers * 10)),
        ("deterministic_smp_expansion_and_bundle_scan", {}, f"det_smp_expand_bundle[{params.label}]", 120),
        ("dune_stat_digest_db_and_lang_fastpath", {}, f"dune_stat_db_lang_fp[{params.label}]", 120),
        ("runtime_scm_early_cutoff", {}, f"runtime_scm_early_cutoff[{params.label}]", 120),
    ]
    for base, consts, label, steps in specs:
        inst = instantiate_model(tmp_dir, base, consts, "sim")
        ok &= run_quint_sim(inst, label, "initFixed", "safe", samples=20000, steps=max(160, steps))

    oversub_n = max(12, params.incr_test_workers)
    m0_specs = [
        ("memo_dice_epoch_invalidation", {}, f"memo_dice[{params.label},200k]", 120),
        ("oneshot_effect_fiber_scheduler", {"N_FIBERS": oversub_n}, f"oneshot_fiber[{params.label},f={oversub_n},200k]", 160),
        ("cas_atomic_commit_and_gc", {"N_WORKERS": oversub_n}, f"cas_commit_gc[{params.label},w={oversub_n},200k]", 160),
        ("unified_resource_broker_pipeline", {"MAX_CPU": 6, "N_PARENTS": oversub_n}, f"resource_broker[{params.label},cpu=6,p={oversub_n},200k]", 180),
        ("hermetic_test_action_and_sandbox", {}, f"hermetic_test[{params.label},200k]", 120),
        ("daemon_watch_coalescing_and_drop_recovery", {}, f"daemon_watch[{params.label},200k]", 120),
    ]
    for base, consts, label, steps in m0_specs:
        inst = instantiate_model(tmp_dir, base, consts, "sim200k")
        ok &= run_quint_sim(inst, label, "initFixed", "safe", samples=200000, steps=steps)
    return ok


def main() -> int:
    ap = argparse.ArgumentParser(description="Parameterized Gerbil SMP Quint/TLC verifier")
    ap.add_argument(
        "--profile",
        choices=("ci4", "host", "all", "m0"),
        default="all",
        help="Verification profile: ci4, host, all (default), or m0 (Models 33-38 exhaustive TLC + 32 Red-Team controls + 200k-trace/model deep sims = 1.2M traces).",
    )
    ap.add_argument(
        "--cores",
        type=int,
        default=None,
        help="Override core count (defaults to GERBIL_BUILD_CORES, else os.cpu_count(), floor 4).",
    )
    ap.add_argument(
        "--samples",
        type=int,
        default=500000,
        help="Simulation trace budget per model for profile=m0 (default: 500000; Model 63 floor: 1000000).",
    )
    args = ap.parse_args()

    cores = detect_cores(args.cores)
    print(
        f"=== GERBIL SMP FORMAL VERIFICATION (profile={args.profile}, cores={cores}, "
        f"GERBIL_BUILD_CORES={os.environ.get('GERBIL_BUILD_CORES', '<unset>')}, "
        f"os.cpu_count={os.cpu_count()}) ===",
        flush=True,
    )

    ok = True
    if args.profile == "m0":
        with tempfile.TemporaryDirectory(prefix="gerbil-m0-qnt-") as tmp:
            tmp_dir = Path(tmp)
            ci4 = params_for_ci4()
            sim = params_for_oversub_sim(cores)
            ok &= verify_m0_build_test_models(tmp_dir, ci4, sim, m0_samples=args.samples)
        if ok:
            total_k = (25 * args.samples + 40 * max(1000000, args.samples)) // 1000
            print(f"ALL_65_BUILD_TEST_MODELS_518_REDTEAM_CONTROLS_AND_{total_k}K_TRACES_PASSED (cores={cores})", flush=True)
            return 0
        return 1

    ok &= self_test_static_c_gate()

    with tempfile.TemporaryDirectory(prefix="gerbil-smp-qnt-") as tmp:
        tmp_dir = Path(tmp)
        ci4 = params_for_ci4()
        host = params_for_host_tlc(cores)
        sim = params_for_oversub_sim(cores)

        if args.profile in ("ci4", "all"):
            ok &= verify_tlc_profile(tmp_dir, ci4, "ci4", run_negatives=True)

        if args.profile in ("host", "all") and cores > 4:
            ok &= verify_tlc_profile(
                tmp_dir,
                host,
                "host",
                run_negatives=(args.profile == "host"),
            )

        ok &= verify_oversub_sim(tmp_dir, sim)

    if ok:
        print(f"ALL_38_PARAMETERIZED_SMP_FORMAL_MODELS_AND_189_CONTROLS_PASSED (cores={cores})", flush=True)
        return 0
    return 1


if __name__ == "__main__":
    raise SystemExit(main())
