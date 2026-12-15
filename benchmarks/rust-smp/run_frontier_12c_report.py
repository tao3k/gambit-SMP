#!/usr/bin/env python3
"""One-command 12-core Gambit-SMP vs Gerbil-SMP vs Rust Tokio frontier benchmark report generator.

Compiles and runs:
  1. Gambit C-compiled `gambit_fiber_bench.scm` (12 workers, including batched channels)
  2. Gambit C-compiled `gambit_continuation_bench.scm` (12 workers)
  3. Gambit C-compiled Stage M10-M14 parallel-effect & inherited-ctx fiber benchmark (12 workers)
  4. Gerbil C-compiled `gerbil_control_bench.ss` (12 threads) when available
  5. Rust Tokio `rust-smp-bench` (12 threads, 12 workers) when available

Writes JSON + Markdown reports into `.cache/benchmarks/frontier-12c-report/`.
"""
from __future__ import annotations

import argparse
import json
import os
import re
import subprocess
import tempfile
from pathlib import Path

REPO_ROOT = Path(__file__).resolve().parents[2]
BENCH_DIR = Path(__file__).resolve().parent

FRONTIER_M12_SCM = r"""
(##demand-module srfi/226)
(##demand-module gambit/effect)
(##demand-module gambit/parallel)
(##demand-module gambit/fiber)
(import (gambit) (srfi 226) (gambit effect) (gambit parallel) (gambit fiber))

(define (bench name iters work)
  (work)
  (let* ((t0 (real-time))
         (_ (let loop ((i 0)) (if (fx< i iters) (begin (work) (loop (fx+ i 1))))))
         (dt (- (real-time) t0))
         (ops/s (/ iters (max dt 1e-9)))
         (us/op (* (/ dt iters) 1e6)))
    (display "[FRONTIER] ") (display name)
    (display " | iters=") (display iters)
    (display " | elapsed=") (display (/ (round (* dt 10000.0)) 10000.0)) (display "s")
    (display " | us/op=") (display (/ (round (* us/op 100.0)) 100.0))
    (display " | ops/s=") (display (inexact->exact (round ops/s)))
    (newline)))

(let* ((w (or (string->number (getenv "FIBER_WORKERS" "12")) 12))
       (pool (make-work-stealing-pool w))
       (vec (make-vector 4096 1))
       (e-cfg (make-effect 'frontier-par-cfg)))
  (parameterize ((current-work-stealing-pool pool))
    (bench "parallel_vector_map_pure_4096" 2000
      (lambda () (parallel-vector-map (lambda (x) (fx+ x 1)) vec 256)))
    (with-handler ((tail: e-cfg (x) (fx+ x 1)))
      (with-continuation-mark 'req 'id-1
        (bench "parallel_vector_map_tail_handler_mark_4096" 2000
          (lambda () (parallel-vector-map (lambda (x) (perform e-cfg x)) vec 256))))))
  (work-stealing-pool-shutdown! pool))

(let ((w (or (string->number (getenv "FIBER_WORKERS" "12")) 12))
      (e-cfg (make-effect 'frontier-fib-cfg)))
  (run-fibers
   (lambda ()
     (bench "fiber_spawn_pure_batch64" 500
       (lambda ()
         (with-nursery
          (lambda (n)
            (let loop ((i 0))
              (if (fx< i 64)
                  (begin (fiber-spawn (lambda () #!void) n) (loop (fx+ i 1)))))))))
     (with-handler ((tail: e-cfg (x) (fx+ x 1)))
       (with-continuation-mark 'trace 't1
         (bench "fiber_spawn_inherited_ctx_batch64" 500
           (lambda ()
             (with-nursery
              (lambda (n)
                (let loop ((i 0))
                  (if (fx< i 64)
                      (begin (fiber-spawn (lambda () (perform e-cfg 1)) n) (loop (fx+ i 1)))))))))))
     (let ((c0 (make-fiber-channel 16))
           (c1 (make-fiber-channel 16))
           (c2 (make-fiber-channel 16))
           (c3 (make-fiber-channel 16)))
       (bench "fiber_select_4ch_fanin_64" 500
         (lambda ()
           (with-nursery
            (lambda (n)
              (fiber-spawn (lambda () (let lp ((i 0)) (if (fx< i 16) (begin (fiber-send! c0 i) (lp (fx+ i 1)))))) n)
              (fiber-spawn (lambda () (let lp ((i 0)) (if (fx< i 16) (begin (fiber-send! c1 i) (lp (fx+ i 1)))))) n)
              (fiber-spawn (lambda () (let lp ((i 0)) (if (fx< i 16) (begin (fiber-send! c2 i) (lp (fx+ i 1)))))) n)
              (fiber-spawn (lambda () (let lp ((i 0)) (if (fx< i 16) (begin (fiber-send! c3 i) (lp (fx+ i 1)))))) n)
              (let lp ((got 0))
                (if (fx< got 64)
                    (begin
                      (fiber-select
                        (recv: c0 (v) v)
                        (recv: c1 (v) v)
                        (recv: c2 (v) v)
                        (recv: c3 (v) v))
                      (lp (fx+ got 1)))))))))))
   workers: w))
(exit 0)
"""

GAMBIT_FIBER_RE = re.compile(
    r"\[GAMBIT\]\s+(\S+)\s+\|\s+w=(\d+)\s+\|\s+work=([0-9.]+)s\s+\|\s+ops/s=(\d+)\s+\|"
    r"\s+p50=(\d+)us\s+\|\s+p95=(\d+)us\s+\|\s+p99=(\d+)us\s+\|\s+p99\.9=(\d+)us\s+\|"
    r"\s+max=(\d+)us\s+\|\s+gcs=(\d+)\s+\|\s+gc_ms=(\d+)\s+\|\s+rss=([0-9.]+)MiB"
)
GAMBIT_CONT_RE = re.compile(
    r"^(\S+)\s+\|\s+w=(\d+)\s+\|\s+ops/s=(\d+)\s+\|\s+P50=(\d+)us\s+\|\s+P95=(\d+)us\s+\|"
    r"\s+P99=(\d+)us\s+\|\s+Max=(\d+)us$",
    re.MULTILINE,
)
FRONTIER_RE = re.compile(
    r"\[FRONTIER\]\s+(\S+)\s+\|\s+iters=(\d+)\s+\|\s+elapsed=([0-9.]+)s\s+\|"
    r"\s+us/op=([0-9.]+)\s+\|\s+ops/s=(\d+)"
)
RUST_HT_RE = re.compile(
    r"\[RUST\]\s+(\S+)\s+p(\d+):\s+work=([0-9.]+)s\s+ops/s=\s*(\d+)\s+"
    r"p50=\s*([0-9.]+)us\s+p99=\s*([0-9.]+)us\s+p99\.9=\s*([0-9.]+)us\s+"
    r"S=\s*[0-9.]+x\s+rss=([0-9.]+)MiB"
)
GERBIL_CTRL_RE = re.compile(
    r"\[GERBIL\]\s+(\S+)\s+\|\s+w=(\d+)\s+\|\s+ops/s=(\d+)\s+\|\s+P50=(\d+)us\s+\|\s+P95=(\d+)us\s+\|"
    r"\s+P99=(\d+)us\s+\|\s+Max=(\d+)us"
)


def run_cmd(cmd: list[str], env: dict[str, str] | None = None) -> str:
    res = subprocess.run(cmd, env=env, stdout=subprocess.PIPE, stderr=subprocess.STDOUT, text=True, check=True)
    return res.stdout


def main() -> int:
    ap = argparse.ArgumentParser(description="Run 12-core Gambit-SMP vs Rust Tokio frontier benchmark report")
    ap.add_argument("--runtime", default=str(REPO_ROOT / ".cache/benchmarks/modern-c-head-build"))
    ap.add_argument("--lib-overlay", default="")
    ap.add_argument("--workers", type=int, default=12)
    ap.add_argument("--out-dir", default=str(REPO_ROOT / ".cache/benchmarks/frontier-12c-report"))
    ap.add_argument("--gerbil-home", default=str(REPO_ROOT / ".data/worktrees/gerbil-smp/build"))
    ap.add_argument("--gerbil-overlay", default=str(REPO_ROOT / ".cache/benchmarks/gerbil-control-overlay"))
    ap.add_argument("--skip-rust", action="store_true")
    ap.add_argument("--skip-gerbil", action="store_true")
    args = ap.parse_args()

    rt = Path(args.runtime).resolve()
    gsc = rt / "gsc/gsc"
    gsi = rt / "gsi/gsi"
    lib_dir = Path(args.lib_overlay).resolve() if args.lib_overlay else (rt / "lib")
    opts = f"~~bin={rt}/bin,~~lib={lib_dir},~~include={rt}/include"
    out_dir = Path(args.out_dir).resolve()
    out_dir.mkdir(parents=True, exist_ok=True)

    env = os.environ.copy()
    env["FIBER_WORKERS"] = str(args.workers)
    env["C1_WORKERS"] = str(args.workers)

    report: dict = {
        "workers": args.workers,
        "gambit_fiber": {},
        "gambit_cont": {},
        "gambit_frontier": {},
        "gerbil_control": {},
        "rust": {},
    }

    with tempfile.TemporaryDirectory(prefix="frontier-12c-") as td:
        tmp = Path(td)
        fiber_o1 = tmp / "gambit_fiber_bench.o1"
        cont_o1 = tmp / "gambit_continuation_bench.o1"
        front_scm = tmp / "gambit_frontier_m12_bench.scm"
        front_o1 = tmp / "gambit_frontier_m12_bench.o1"
        front_scm.write_text(FRONTIER_M12_SCM)

        for src, dst in [
            (BENCH_DIR / "gambit_fiber_bench.scm", fiber_o1),
            (BENCH_DIR / "gambit_continuation_bench.scm", cont_o1),
            (front_scm, front_o1),
        ]:
            run_cmd([str(gsc), f"-:{opts}", "-o", str(dst), str(src)], env=env)

        out_fiber = run_cmd([str(gsi), f"-:p{args.workers},{opts}", str(fiber_o1)], env=env)
        for m in GAMBIT_FIBER_RE.finditer(out_fiber):
            report["gambit_fiber"][m.group(1)] = {
                "workers": int(m.group(2)),
                "work_s": float(m.group(3)),
                "ops_per_sec": int(m.group(4)),
                "p50_us": int(m.group(5)),
                "p95_us": int(m.group(6)),
                "p99_us": int(m.group(7)),
                "p999_us": int(m.group(8)),
                "max_us": int(m.group(9)),
                "gcs": int(m.group(10)),
                "gc_ms": int(m.group(11)),
                "rss_mib": float(m.group(12)),
            }

        out_cont = run_cmd([str(gsi), f"-:p{args.workers},{opts}", str(cont_o1)], env=env)
        for m in GAMBIT_CONT_RE.finditer(out_cont):
            report["gambit_cont"][m.group(1)] = {
                "workers": int(m.group(2)),
                "ops_per_sec": int(m.group(3)),
                "p50_us": int(m.group(4)),
                "p95_us": int(m.group(5)),
                "p99_us": int(m.group(6)),
                "max_us": int(m.group(7)),
            }

        out_front = run_cmd([str(gsi), f"-:p{args.workers},{opts}", str(front_o1)], env=env)
        for m in FRONTIER_RE.finditer(out_front):
            report["gambit_frontier"][m.group(1)] = {
                "iters": int(m.group(2)),
                "elapsed_s": float(m.group(3)),
                "us_per_op": float(m.group(4)),
                "ops_per_sec": int(m.group(5)),
            }

        gerbil_home = Path(args.gerbil_home).resolve()
        gerbil_ov = Path(args.gerbil_overlay).resolve()
        gxc = gerbil_home / "bin/gxc"
        gxi = gerbil_home / "bin/gxi"
        gerbil_bench = BENCH_DIR / "gerbil_control_bench.ss"
        if not args.skip_gerbil and gxc.is_file() and gxi.is_file() and gerbil_bench.is_file():
            gtd = tmp / "gerbil-bench-out"
            gtd.mkdir(parents=True, exist_ok=True)
            genv = env.copy()
            lp_parts = [str(gtd)]
            if gerbil_ov.is_dir():
                lp_parts.insert(0, str(gerbil_ov))
            lp_parts.append(str(gerbil_home / "lib"))
            genv["GERBIL_LOADPATH"] = ":".join(lp_parts)
            run_cmd([str(gxc), "-O", "-d", str(gtd), str(gerbil_bench)], env=genv)
            out_gerbil = run_cmd(
                [str(gxi), f"-:p{args.workers}", "-e", "(import :gerbil_control_bench) (main)"],
                env=genv,
            )
            for m in GERBIL_CTRL_RE.finditer(out_gerbil):
                report["gerbil_control"][m.group(1)] = {
                    "workers": int(m.group(2)),
                    "ops_per_sec": int(m.group(3)),
                    "p50_us": int(m.group(4)),
                    "p95_us": int(m.group(5)),
                    "p99_us": int(m.group(6)),
                    "max_us": int(m.group(7)),
                }

    rust_bin = BENCH_DIR / "target/release/rust-smp-bench"
    if not args.skip_rust and rust_bin.is_file():
        out_rust = run_cmd(
            [str(rust_bin), "--threads", str(args.workers), "--workers", str(args.workers), "--repeats", "1", "--no-full-load"]
        )
        for m in RUST_HT_RE.finditer(out_rust):
            report["rust"][m.group(1)] = {
                "threads": int(m.group(2)),
                "work_s": float(m.group(3)),
                "ops_per_sec": int(m.group(4)),
                "p50_us": float(m.group(5)),
                "p99_us": float(m.group(6)),
                "p999_us": float(m.group(7)),
                "rss_mib": float(m.group(8)),
            }

    (out_dir / "report.json").write_text(json.dumps(report, indent=2) + "\n")

    import math

    PARITY_CATEGORIES = [
        (
            "1A. Scheduler, Channels & Select Parity (`tokio::sync`/`spawn`/`select!` vs `(gambit fiber)`)",
            "Scheduler & Channels",
            [
                ("ht_effect_pingpong", "make-fiber-channel ping-pong", "tokio::sync::mpsc(16)", "batch(100 rts)"),
                ("ht_generator_stream", "fiber-channel stream", "tokio::sync::mpsc(32)", "batch(200 items)"),
                ("ht_generator_stream_batch16", "fiber-channel batch16", "tokio::sync::mpsc(32)", "batch(200 items)"),
                ("ht_fiber_fanout_100k", "with-nursery + fiber-spawn", "tokio::spawn + yield_now", "nursery(1k tasks)"),
                ("ht_select_4ch_fanin", "fiber-select (4ch)", "tokio::select! (4ch)", "round(64 items)"),
                ("lexa_cap_tail", "effect tail handler", "N/A", "batch(10k ops)"),
            ],
        ),
        (
            "1B. Native Async I/O Parity Matrix (`tokio::{net,io}` vs `lib/gambit/fiber/io/*`)",
            "Async I/O Matrix",
            [
                ("ht_async_tcp_echo", "io/tcp.scm read-exact!/write-all!", "tokio::net::TcpStream RPC", "1 rpc (64B)"),
                ("ht_async_ipv6_tcp_echo", "io/tcp.scm [::1] IPv6 RPC", "tokio::net::TcpStream [::1] IPv6", "1 rpc (64B)"),
                ("ht_async_dns_resolve", "io/net.scm fiber-resolve-host!", "tokio::net::lookup_host", "1 lookup"),
                ("ht_async_tcp_stream", "io/tcp.scm 16KiB stream", "tokio::net::TcpStream 16KiB", "1 stream (2MiB)"),
                ("ht_async_tcp_fanout_128", "io/tcp.scm 128-conn fanout", "tokio::net::TcpListener 128", "1 rpc (256B)"),
                ("ht_async_tcp_select_mux", "fiber-select (4x TCP)", "tokio::select! (4x TCP)", "1 lane (200 msgs)"),
                ("ht_async_udp_echo", "io/udp.scm recv-from!/send-to!", "tokio::net::UdpSocket", "1 dgram (64B)"),
                ("ht_async_unix_echo", "io/unix.scm AF_UNIX RPC", "tokio::net::UnixStream", "1 rpc (64B)"),
                ("ht_async_pipe_pingpong", "io/fd.scm OS pipe", "tokio::net::unix::pipe", "1 rt (64B)"),
                ("ht_async_buf_lines", "io/buf.scm BufReader/Writer + split", "tokio::io::BufReader/Writer + into_split", "1 line (64B)"),
                ("ht_async_bidir_copy", "io/buf.scm copy-bidirectional!", "tokio::io::copy_bidirectional", "1 lane (512KiB)"),
            ],
        ),
        (
            "1C. Sync, Blocking Offload & Structured Cancellation Parity",
            "Sync / Offload / Cancel",
            [
                ("ht_spawn_blocking_4k", "blocking.scm spawn-blocking", "tokio::task::spawn_blocking", "batch(64 jobs)"),
                ("ht_sem_fast", "locks.scm semaphore try-acquire!", "tokio::sync::Semaphore", "batch(10k ops)"),
                ("ht_abort_cancel_sleep", "fiber-local + sleep + abort!", "task_local! + sleep + abort", "1 abort+join"),
            ],
        ),
    ]

    def geomean(xs: list[float]) -> float:
        return math.exp(sum(math.log(x) for x in xs) / len(xs)) if xs else 0.0

    # Collect rigorous summary KPIs (unmasked by arithmetic outliers)
    all_ratios: list[tuple[str, float, float]] = []  # (name, tput_ratio, p99_ratio_g_over_r)
    cat_ratios: dict[str, list[tuple[str, float, float]]] = {}
    section_blocks: list[str] = []
    seen_keys: set[str] = set()

    for heading, cat_label, specs in PARITY_CATEGORIES:
        rows = []
        cat_list: list[tuple[str, float, float]] = []
        for k, g_api, r_api, lat_unit in specs:
            gv = report["gambit_fiber"].get(k)
            if not gv:
                continue
            seen_keys.add(k)
            rust_key = "ht_generator_stream" if k == "ht_generator_stream_batch16" else k
            rv = report["rust"].get(rust_key)
            r_ops = f"{rv['ops_per_sec']:,}" if rv else "N/A"
            r_p50 = f"{rv['p50_us']:.1f}us" if rv else "N/A"
            r_p99 = f"{rv['p99_us']:.1f}us" if rv else "N/A"
            r_rss = f"{rv['rss_mib']:.1f}MiB" if rv else "N/A"
            ratio_v = (gv["ops_per_sec"] / rv["ops_per_sec"]) if (rv and rv["ops_per_sec"] > 0) else None
            p99_ratio_v = (gv["p99_us"] / rv["p99_us"]) if (rv and rv["p99_us"] > 0) else None
            ratio = f"{ratio_v:.2f}x" if ratio_v is not None else "N/A"
            p99_r_str = f"{p99_ratio_v:.2f}x" if p99_ratio_v is not None else "N/A"
            gc_str = f"{gv['gcs']} ({gv['gc_ms']}ms)"
            if ratio_v is not None and k != "ht_generator_stream_batch16":
                entry = (k, ratio_v, p99_ratio_v if p99_ratio_v is not None else 1.0)
                all_ratios.append(entry)
                cat_list.append(entry)
            rows.append(
                f"| `{k}` | {lat_unit} | {gv['ops_per_sec']:,} | {gv['p50_us']}us | {gv['p99_us']}us | {gc_str} | {gv['rss_mib']}MiB | {r_ops} | {r_p50} | {r_p99} | {r_rss} | {ratio} | {p99_r_str} |"
            )
        if cat_list:
            cat_ratios[cat_label] = cat_list
        if rows:
            section_blocks += [
                f"## {heading}",
                "| Workload | Lat Unit | Gambit ops/s | G P50 | G P99 | G GCs(ms) | G RSS | Rust ops/s | R P50 | R P99 | R RSS | Tput G/R | P99 G/R |",
                "|---|---|---:|---:|---:|---:|---:|---:|---:|---:|---:|---:|---:|",
                *rows,
                "",
            ]

    # Compute executive scorecard (4 anti-masking KPIs)
    scorecard_lines: list[str] = []
    if all_ratios:
        gm_all = geomean([r for _, r, _ in all_ratios])
        am_all = sum(r for _, r, _ in all_ratios) / len(all_ratios)
        worst_tput = min(all_ratios, key=lambda x: x[1])
        worst_p99 = max(all_ratios, key=lambda x: x[2])
        tput_wins = sum(1 for _, r, _ in all_ratios if r >= 1.0)
        p99_wins = sum(1 for _, _, pr in all_ratios if pr <= 1.0)
        report["summary_kpis"] = {
            "paired_count": len(all_ratios),
            "geomean_all": round(gm_all, 4),
            "arithmean_all": round(am_all, 4),
            "worst_tput": {"workload": worst_tput[0], "ratio": round(worst_tput[1], 4)},
            "worst_p99_g_over_r": {"workload": worst_p99[0], "ratio": round(worst_p99[2], 4)},
            "tput_win_share": f"{tput_wins}/{len(all_ratios)}",
            "p99_parity_share": f"{p99_wins}/{len(all_ratios)}",
            "grouped_geomeans": {
                c: round(geomean([r for _, r, _ in lst]), 4) for c, lst in cat_ratios.items()
            },
        }
        scorecard_lines += [
            "## 0. Executive Parity Scorecard (Anti-Masking KPIs; `batch16` excluded from paired geomean)",
            "| Metric | Value | Notes |",
            "|---|---:|---|",
            f"| **Overall Paired Geomean (`Gambit/Tokio`)** | **{gm_all:.3f}x** | Equal-weight geometric mean across {len(all_ratios)} distinct paired workloads (arith mean: {am_all:.3f}x) |",
        ]
        for c, lst in cat_ratios.items():
            scorecard_lines.append(
                f"| Group Geomean — **{c}** | **{geomean([r for _, r, _ in lst]):.3f}x** | {len(lst)} workloads |"
            )
        scorecard_lines += [
            f"| **Worst Throughput Ratio (`min G/R`)** | **{worst_tput[1]:.3f}x** | `{worst_tput[0]}` |",
            f"| **Worst Tail-Latency Ratio (`max G_P99/R_P99`)** | **{worst_p99[2]:.2f}x** | `{worst_p99[0]}` (lower is better; `<= 1.00x` beats Tokio P99) |",
            f"| **Throughput Win Share (`G/R >= 1.00x`)** | **{tput_wins} / {len(all_ratios)}** | Workloads where Gambit throughput >= Tokio |",
            f"| **P99 Latency Parity Share (`G_P99 <= R_P99`)** | **{p99_wins} / {len(all_ratios)}** | Workloads where Gambit P99 <= Tokio P99 |",
            "",
        ]

    lines = [
        f"# Frontier {args.workers}-Core Gambit-SMP vs Gerbil-SMP vs Rust Tokio Semantic Parity Matrix Report",
        "",
        *scorecard_lines,
        *section_blocks,
    ]
    # Emit any remaining uncategorized workloads transparently
    extra_rows = []
    for k, gv in report["gambit_fiber"].items():
        if k in seen_keys:
            continue
        rv = report["rust"].get(k)
        r_ops = f"{rv['ops_per_sec']:,}" if rv else "N/A"
        r_p50 = f"{rv['p50_us']:.1f}us" if rv else "N/A"
        r_p99 = f"{rv['p99_us']:.1f}us" if rv else "N/A"
        r_rss = f"{rv['rss_mib']:.1f}MiB" if rv else "N/A"
        ratio = f"{gv['ops_per_sec'] / rv['ops_per_sec']:.2f}x" if (rv and rv["ops_per_sec"] > 0) else "N/A"
        extra_rows.append(
            f"| `{k}` | {gv['ops_per_sec']:,} | {gv['p50_us']}us | {gv['p99_us']}us | {gv['rss_mib']}MiB | {r_ops} | {r_p50} | {r_p99} | {r_rss} | {ratio} |"
        )
    if extra_rows:
        lines += [
            "## 1D. Additional Workloads",
            "| Workload | Gambit ops/s | Gambit P50 | Gambit P99 | Gambit RSS | Rust ops/s | Rust P50 | Rust P99 | Rust RSS | Gambit/Rust |",
            "|---|---:|---:|---:|---:|---:|---:|---:|---:|---:|",
            *extra_rows,
            "",
        ]

    lines += [
        "",
        "## 2. Algebraic Effect & Continuation Benchmarks",
        "| Workload | ops/s | P50 | P95 | P99 | Max |",
        "|---|---:|---:|---:|---:|---:|",
    ]
    for k, cv in report["gambit_cont"].items():
        lines.append(
            f"| `{k}` | {cv['ops_per_sec']:,} | {cv['p50_us']}us | {cv['p95_us']}us | {cv['p99_us']}us | {cv['max_us']}us |"
        )

    lines += [
        "",
        "## 3. Parallel Effects & Context-Inheriting Fibers (C-Compiled)",
        "| Workload | iters | us/op | ops/s |",
        "|---|---:|---:|---:|",
    ]
    for k, fv in report["gambit_frontier"].items():
        lines.append(f"| `{k}` | {fv['iters']} | {fv['us_per_op']:.2f}us | {fv['ops_per_sec']:,} |")

    if report["gerbil_control"]:
        lines += [
            "",
            "## 4. Compiled Gerbil-SMP `:std/control` Benchmarks (`gxc -O`)",
            "| Workload | ops/s | P50 | P95 | P99 | Max |",
            "|---|---:|---:|---:|---:|---:|",
        ]
        for k, gv in report["gerbil_control"].items():
            lines.append(
                f"| `{k}` | {gv['ops_per_sec']:,} | {gv['p50_us']}us | {gv['p95_us']}us | {gv['p99_us']}us | {gv['max_us']}us |"
            )

    md = "\n".join(lines) + "\n"
    (out_dir / "report.md").write_text(md)
    print(md)
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
