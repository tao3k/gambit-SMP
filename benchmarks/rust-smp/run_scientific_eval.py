#!/usr/bin/env python3
"""Scientific Alternating-Pair Evaluation Suite: Gambit (gambit fiber) vs Rust (Tokio).

Implements the complete methodology:
  1. Alternating isolated-process pairs (G, R, G, R, ...) eliminating host-load drift,
     with median ratios, 95% t-confidence intervals on log-ratios, CPU-s/op, GC pauses,
     peak RSS, and the 4 anti-masking KPIs (Grouped Geomean, Worst Ratio, Win Share,
     P99 Parity Share).
  2. Adversarial attack on top 2 wins:
     - spawn_blocking task-weight sweep (0us, 10us, 100us, 500us calibrated spin).
     - abort 3-stage breakdown (abort_call -> task_stop -> cleanup_done).
  3. Multi-core scaling curves (p = 1, 2, 4, 8, 12) and efficiency E_12 = Q_12 / (12 * Q_1).
  4. Coordinated-Omission-Free (wrk2-style) open-loop fixed-arrival-rate Q_SLO TCP RPC
     sweep (20k, 50k, 100k req/s) measuring true end-to-end latency (t_done - t_sched).
"""

from __future__ import annotations

import argparse
import json
import math
import os
import re
import statistics
import subprocess
import sys
import time
from pathlib import Path

ROOT = Path(__file__).resolve().parents[2]
BENCH_DIR = ROOT / "benchmarks" / "rust-smp"
RUST_BIN = BENCH_DIR / "target" / "release" / "rust-smp-bench"
GAMBIT_BUILD = ROOT / ".cache" / "benchmarks" / "modern-c-head-build"
GAMBIT_GSI = GAMBIT_BUILD / "gsi" / "gsi"
GAMBIT_BENCH_O1 = BENCH_DIR / "gambit_fiber_bench.o1"
OVERLAY_LIB = Path(
    os.environ.get(
        "GAMBIT_FIBER_OVERLAY",
        "/Users/guangtao/.gemini/antigravity/brain/6b813128-4afe-4fd4-9d8b-e28f9d5bce75/scratch/m41_lib_overlay",
    )
)

# Student-t critical values for 95% two-sided CI (df = n - 1)
T_CRIT_95 = {
    1: 12.706,
    2: 4.303,
    3: 3.182,
    4: 2.776,
    5: 2.571,
    6: 2.447,
    7: 2.365,
    8: 2.306,
    9: 2.262,
    10: 2.228,
}

GAMBIT_RE = re.compile(
    r"\[GAMBIT\]\s+(?P<name>\S+)\s+\|\s+w=(?P<w>\d+)\s+\|\s+work=(?P<work>[\d.]+)s"
    r"(?:\s+\|\s+cpu=(?P<cpu>[\d.]+)s)?"
    r"\s+\|\s+ops/s=(?P<ops>\d+)"
    r"\s+\|\s+p50=(?P<p50>[\d.]+)us\s+\|\s+p95=(?P<p95>[\d.]+)us"
    r"\s+\|\s+p99=(?P<p99>[\d.]+)us\s+\|\s+p99\.9=(?P<p999>[\d.]+)us"
    r"\s+\|\s+max=(?P<max>[\d.]+)us"
    r"(?:\s+\|\s+gcs=(?P<gcs>\d+)\s+\|\s+gc_ms=(?P<gc_ms>[\d.]+))?"
    r"\s+\|\s+rss=(?P<rss>[\d.]+)MiB"
)

GAMBIT_STAGES_RE = re.compile(
    r"\[GAMBIT-STAGES\]\s+(?P<name>\S+)\s+call_p50=(?P<call_p50>[\d.]+)us\s+call_p99=(?P<call_p99>[\d.]+)us"
    r"\s+stop_p50=(?P<stop_p50>[\d.]+)us\s+stop_p99=(?P<stop_p99>[\d.]+)us"
    r"\s+cleanup_p50=(?P<cleanup_p50>[\d.]+)us\s+cleanup_p99=(?P<cleanup_p99>[\d.]+)us"
)

RUST_STAGES_RE = re.compile(
    r"\[RUST-STAGES\]\s+(?P<name>\S+)\s+call_p50=(?P<call_p50>[\d.]+)us\s+call_p99=(?P<call_p99>[\d.]+)us"
    r"\s+stop_p50=(?P<stop_p50>[\d.]+)us\s+stop_p99=(?P<stop_p99>[\d.]+)us"
    r"\s+cleanup_p50=(?P<cleanup_p50>[\d.]+)us\s+cleanup_p99=(?P<cleanup_p99>[\d.]+)us"
)

CORE_WORKLOADS = [
    ("scheduler", "ht_effect_pingpong", "100-rt batch"),
    ("scheduler", "ht_generator_stream", "200-item batch"),
    ("scheduler", "ht_fiber_fanout_100k", "1k-task batch"),
    ("scheduler", "ht_select_4ch_fanin", "64-item round"),
    ("io", "ht_async_tcp_echo", "1 RPC"),
    ("io", "ht_async_ipv6_tcp_echo", "1 RPC"),
    ("io", "ht_async_tcp_stream", "2MiB stream"),
    ("io", "ht_async_pipe_pingpong", "1 roundtrip"),
    ("io", "ht_async_tcp_fanout_128", "1 RPC"),
    ("io", "ht_async_tcp_select_mux", "200-msg lane"),
    ("io", "ht_async_udp_echo", "1 dgram"),
    ("io", "ht_async_unix_echo", "1 RPC"),
    ("io", "ht_async_buf_lines", "1 line"),
    ("io", "ht_async_bidir_copy", "1MiB bidir"),
    ("io", "ht_async_dns_resolve", "1 lookup"),
    ("sync", "ht_spawn_blocking_4k", "64-job batch"),
    ("sync", "ht_sem_fast", "10k-op batch"),
    ("sync", "ht_abort_cancel_sleep", "1 abort+clean"),
]

SCALING_WORKLOADS = [
    "ht_async_tcp_stream",
    "ht_fiber_fanout_100k",
    "ht_async_unix_echo",
    "ht_spawn_blocking_4k",
]

WEIGHT_WORKLOADS = [
    ("0us", "ht_spawn_blocking_4k"),
    ("10us", "ht_spawn_blocking_w10us"),
    ("100us", "ht_spawn_blocking_w100us"),
    ("500us", "ht_spawn_blocking_w500us"),
]

SLO_WORKLOADS = [
    (20_000, "ht_slo_tcp_rpc_20k"),
    (50_000, "ht_slo_tcp_rpc_50k"),
    (100_000, "ht_slo_tcp_rpc_100k"),
]


BYTE_STREAM_WORKLOADS = {"ht_async_tcp_stream", "ht_async_bidir_copy"}

CROSSVAL_WORKLOADS = [
    "ht_async_buf_lines",
    "ht_async_tcp_echo",
    "ht_async_pipe_pingpong",
    "ht_async_unix_echo",
    "ht_async_udp_echo",
    "ht_async_ipv6_tcp_echo",
    "ht_async_bidir_copy",
    "ht_async_tcp_stream",
]


def compute_unit_cpu(wname: str, run: dict) -> tuple[float, str, float]:
    """Return (C_op_or_GiB, unit_label, completed_work) for one run."""
    work_done = run["ops_s"] * run["work_s"]
    if work_done <= 0.0:
        return 0.0, ("ms/GiB" if wname in BYTE_STREAM_WORKLOADS else "us/op"), 0.0
    if wname in BYTE_STREAM_WORKLOADS:
        gib = work_done / (1024.0 ** 3)
        return (run["cpu_s"] * 1e3 / max(gib, 1e-12)), "ms/GiB", work_done
    return (run["cpu_s"] * 1e6 / work_done), "us/op", work_done


def run_gambit_single(wname: str, cores: int, timeout: int = 90, overlay_dir: Path | None = None) -> dict:
    env = os.environ.copy()
    env["FIBER_WORKERS"] = str(cores)
    env["GAMBIT_BENCH_FILTER"] = wname
    ovl = overlay_dir if overlay_dir is not None else OVERLAY_LIB
    lib_dir = str(ovl) if ovl.is_dir() else str(GAMBIT_BUILD / "lib")
    cmd = [
        str(GAMBIT_GSI),
        f"-:p{cores},~~bin={GAMBIT_BUILD / 'bin'},~~include={GAMBIT_BUILD / 'include'},~~lib={lib_dir}",
        str(GAMBIT_BENCH_O1),
    ]
    proc = subprocess.run(cmd, env=env, capture_output=True, text=True, timeout=timeout)
    if proc.returncode != 0:
        raise RuntimeError(f"Gambit {wname} p{cores} failed rc={proc.returncode}:\n{proc.stderr}\n{proc.stdout}")
    res = None
    stages = None
    for line in proc.stdout.splitlines():
        m = GAMBIT_RE.search(line)
        if m and m.group("name") == wname:
            res = {
                "work_s": float(m.group("work")),
                "cpu_s": float(m.group("cpu")) if m.group("cpu") else 0.0,
                "ops_s": float(m.group("ops")),
                "p50_us": float(m.group("p50")),
                "p95_us": float(m.group("p95")),
                "p99_us": float(m.group("p99")),
                "p999_us": float(m.group("p999")),
                "max_us": float(m.group("max")),
                "gcs": int(m.group("gcs")) if m.group("gcs") else 0,
                "gc_ms": float(m.group("gc_ms")) if m.group("gc_ms") else 0.0,
                "rss_mib": float(m.group("rss")),
            }
        ms = GAMBIT_STAGES_RE.search(line)
        if ms and ms.group("name") == wname:
            stages = {k: float(v) for k, v in ms.groupdict().items() if k != "name"}
    if res is None:
        raise RuntimeError(f"Gambit {wname} p{cores} produced no matching output:\n{proc.stdout}\n{proc.stderr}")
    if stages:
        res["stages"] = stages
    return res


def run_rust_single(wname: str, cores: int, timeout: int = 90) -> dict:
    out_json = Path(f"/tmp/rust_sci_{wname}_p{cores}_{os.getpid()}.json")
    if out_json.exists():
        out_json.unlink()
    cmd = [
        str(RUST_BIN),
        "--threads",
        str(cores),
        "--workers",
        str(cores),
        "--repeats",
        "1",
        "--no-full-load",
        "--filter",
        wname,
        "--json-out",
        str(out_json),
    ]
    proc = subprocess.run(cmd, capture_output=True, text=True, timeout=timeout)
    if proc.returncode != 0:
        raise RuntimeError(f"Rust {wname} p{cores} failed rc={proc.returncode}:\n{proc.stderr}\n{proc.stdout}")
    data = json.loads(out_json.read_text())
    out_json.unlink(missing_ok=True)
    topo = data["scalingSummary"][wname][f"p{cores}"]
    res = {
        "work_s": float(topo["workReal"]),
        "cpu_s": float(topo["cpu"]),
        "ops_s": float(topo["opsPerSec"]),
        "p50_us": float(topo["p50Us"]),
        "p95_us": float(topo["p95Us"]),
        "p99_us": float(topo["p99Us"]),
        "p999_us": float(topo["p999Us"]),
        "max_us": float(topo["maxUs"]),
        "rss_mib": float(topo["rssMib"]),
    }
    stages = None
    for line in proc.stdout.splitlines():
        ms = RUST_STAGES_RE.search(line)
        if ms and ms.group("name") == wname:
            # Take the measurement line (second match, after warmup)
            stages = {k: float(v) for k, v in ms.groupdict().items() if k != "name"}
    if stages:
        res["stages"] = stages
    return res


def ratio_ci_95(ratios: list[float]) -> tuple[float, float, float]:
    """Return (median, ci_low, ci_high) via log-domain Student-t 95% CI."""
    clean = [r for r in ratios if r > 0]
    med = statistics.median(clean)
    n = len(clean)
    if n < 2:
        return med, med, med
    logs = [math.log(r) for r in clean]
    mean_l = sum(logs) / n
    var_l = sum((x - mean_l) ** 2 for x in logs) / (n - 1)
    se = math.sqrt(var_l / n)
    t_val = T_CRIT_95.get(n - 1, 2.0)
    return med, math.exp(mean_l - t_val * se), math.exp(mean_l + t_val * se)


def geomean(vals: list[float]) -> float:
    clean = [v for v in vals if v > 0]
    if not clean:
        return 0.0
    return math.exp(sum(math.log(v) for v in clean) / len(clean))


def run_alternating_pairs(wname: str, cores: int, pairs: int) -> dict:
    g_runs, r_runs, loads = [], [], []
    for i in range(pairs):
        loads.append(os.getloadavg()[0])
        # Alternate G-first and R-first across pairs (ABBA / GRRG) to cancel linear drift
        if i % 2 == 0:
            g_runs.append(run_gambit_single(wname, cores))
            r_runs.append(run_rust_single(wname, cores))
        else:
            r_runs.append(run_rust_single(wname, cores))
            g_runs.append(run_gambit_single(wname, cores))
    ops_ratios = [g["ops_s"] / max(r["ops_s"], 1e-9) for g, r in zip(g_runs, r_runs)]
    p99_ratios = [g["p99_us"] / max(r["p99_us"], 1e-9) for g, r in zip(g_runs, r_runs)]
    med_ops, ci_lo, ci_hi = ratio_ci_95(ops_ratios)
    med_p99, p99_lo, p99_hi = ratio_ci_95(p99_ratios)
    g_u = [compute_unit_cpu(wname, x) for x in g_runs]
    r_u = [compute_unit_cpu(wname, x) for x in r_runs]
    unit_lbl = g_u[0][1] if g_u else "us/op"
    g_cunit_med = statistics.median([x[0] for x in g_u])
    r_cunit_med = statistics.median([x[0] for x in r_u])
    cunit_ratios = [gu[0] / max(ru[0], 1e-9) for gu, ru in zip(g_u, r_u) if gu[0] > 0 and ru[0] > 0]
    res = {
        "workload": wname,
        "cores": cores,
        "host_load_1m_med": round(statistics.median(loads), 2),
        "pairs": pairs,
        "g_ops_med": statistics.median([x["ops_s"] for x in g_runs]),
        "r_ops_med": statistics.median([x["ops_s"] for x in r_runs]),
        "g_work_done_med": statistics.median([x[2] for x in g_u]),
        "r_work_done_med": statistics.median([x[2] for x in r_u]),
        "ops_ratio_med": med_ops,
        "ops_ratio_ci95": [ci_lo, ci_hi],
        "g_p50_med": statistics.median([x["p50_us"] for x in g_runs]),
        "r_p50_med": statistics.median([x["p50_us"] for x in r_runs]),
        "g_p99_med": statistics.median([x["p99_us"] for x in g_runs]),
        "r_p99_med": statistics.median([x["p99_us"] for x in r_runs]),
        "p99_ratio_med": med_p99,
        "p99_ratio_ci95": [p99_lo, p99_hi],
        "g_cpu_med": statistics.median([x["cpu_s"] for x in g_runs]),
        "r_cpu_med": statistics.median([x["cpu_s"] for x in r_runs]),
        "cpu_unit_label": unit_lbl,
        "g_cpu_unit_med": g_cunit_med,
        "r_cpu_unit_med": r_cunit_med,
        "cpu_unit_ratio_med": statistics.median(cunit_ratios) if cunit_ratios else 0.0,
        "g_gcs_med": statistics.median([x["gcs"] for x in g_runs]),
        "g_gc_ms_med": statistics.median([x["gc_ms"] for x in g_runs]),
        "g_rss_max": max(x["rss_mib"] for x in g_runs),
        "r_rss_max": max(x["rss_mib"] for x in r_runs),
        "g_runs": g_runs,
        "r_runs": r_runs,
    }
    if all("stages" in x for x in g_runs) and all("stages" in x for x in r_runs):
        res["g_stages_med"] = {
            k: statistics.median([x["stages"][k] for x in g_runs])
            for k in g_runs[0]["stages"]
        }
        res["r_stages_med"] = {
            k: statistics.median([x["stages"][k] for x in r_runs])
            for k in r_runs[0]["stages"]
        }
    return res


def print_regression_comparison(old_path: Path, new_rows: list[dict]):
    old_data = json.loads(old_path.read_text())
    old_map = {r["workload"]: r for r in old_data.get("matrix", [])}
    old_load = old_data.get("host_load_start", [0])[0]
    print(f"\n=== Per-Item Regression & Exact Decomposition vs {old_path.name} (baseline load={old_load:.2f}) ===")
    print(
        f"{'Workload':<25} | {'G_new/G_old':>11} | {'R_new/R_old':>11} | {'q_new/q_old':>11} "
        f"| {'G P99 old->new':>18} | {'G C_op old->new':>22} | {'Flag':<8}"
    )
    print("-" * 122)
    regressions = []
    for r in new_rows:
        nm = r["workload"]
        o = old_map.get(nm)
        if not o:
            continue
        g_rel = r["g_ops_med"] / max(o["g_ops_med"], 1e-9)
        r_rel = r["r_ops_med"] / max(o["r_ops_med"], 1e-9)
        q_rel = r["ops_ratio_med"] / max(o["ops_ratio_med"], 1e-9)
        o_cu = o.get("g_cpu_unit_med")
        if o_cu is None:
            o_cu_list = [compute_unit_cpu(nm, x)[0] for x in o.get("g_runs", [])]
            o_cu = statistics.median(o_cu_list) if o_cu_list else 0.0
        n_cu = r["g_cpu_unit_med"]
        ul = r["cpu_unit_label"]
        flag = ""
        if g_rel < 0.90 or (r["g_p99_med"] > 1.35 * max(o["g_p99_med"], 1e-9) and r["p99_ratio_med"] > 1.25):
            flag = "REGRESS"
            regressions.append(nm)
        print(
            f"{nm:<25} | {g_rel:>10.2f}x | {r_rel:>10.2f}x | {q_rel:>10.2f}x "
            f"| {o['g_p99_med']:>7.0f}->{r['g_p99_med']:>7.0f}u "
            f"| {o_cu:>7.1f}->{n_cu:>7.1f} {ul:<6} | {flag:<8}"
        )
    print(f"  Regressions flagged: {len(regressions)} ({', '.join(regressions) if regressions else 'none'})")


def run_crossval(specs: list[str], cores: int, pairs: int) -> dict:
    """Strictly alternating round-robin cross-validation across multiple Gambit overlays & 1 Rust baseline."""
    parsed = []
    for s in specs:
        lbl, path_s = s.split(":", 1)
        parsed.append((lbl, Path(path_s)))
    print(f"\n=== Controlled Round-Robin Cross-Validation ({', '.join(l for l, _ in parsed)} vs Tokio | p={cores}, N={pairs}) ===")
    results = {}
    for wname in CROSSVAL_WORKLOADS:
        g_by = {lbl: [] for lbl, _ in parsed}
        r_runs = []
        loads = []
        for i in range(pairs):
            loads.append(os.getloadavg()[0])
            order = [(lbl, ovl) for lbl, ovl in parsed] + [("Tokio", None)]
            rot = i % len(order)
            order = order[rot:] + order[:rot]
            for lbl, ovl in order:
                if lbl == "Tokio":
                    r_runs.append(run_rust_single(wname, cores))
                else:
                    g_by[lbl].append(run_gambit_single(wname, cores, overlay_dir=ovl))
        r_ops = statistics.median([x["ops_s"] for x in r_runs])
        r_p99 = statistics.median([x["p99_us"] for x in r_runs])
        r_cu, ul, r_wd = compute_unit_cpu(wname, r_runs[len(r_runs) // 2])
        r_cu = statistics.median([compute_unit_cpu(wname, x)[0] for x in r_runs])
        print(f"\n  [{wname}] (load={statistics.median(loads):.2f} | Tokio: {r_ops:,.0f} ops/s, P99={r_p99:.1f}us, C_op={r_cu:.2f} {ul})")
        w_out = {"load_med": round(statistics.median(loads), 2), "tokio": {"ops_med": r_ops, "p99_med": r_p99, "c_op_med": r_cu, "unit": ul}}
        base_runs = None
        base_lbl = None
        for lbl, _ in parsed:
            runs = g_by[lbl]
            ops_med = statistics.median([x["ops_s"] for x in runs])
            p99_med = statistics.median([x["p99_us"] for x in runs])
            cu_med = statistics.median([compute_unit_cpu(wname, x)[0] for x in runs])
            gr, gr_lo, gr_hi = ratio_ci_95([g["ops_s"] / max(r["ops_s"], 1e-9) for g, r in zip(runs, r_runs)])
            p99r = statistics.median([g["p99_us"] / max(r["p99_us"], 1e-9) for g, r in zip(runs, r_runs)])
            extra = ""
            if base_runs is None:
                base_runs = runs
                base_lbl = lbl
            else:
                rel, rel_lo, rel_hi = ratio_ci_95([b["ops_s"] / max(a["ops_s"], 1e-9) for a, b in zip(base_runs, runs)])
                extra = f" | vs {base_lbl}: {rel:.2f}x [{rel_lo:.2f},{rel_hi:.2f}]"
            w_out[lbl] = {"ops_med": ops_med, "p99_med": p99_med, "c_op_med": cu_med, "gr_med": gr, "gr_ci95": [gr_lo, gr_hi], "p99_ratio_med": p99r}
            print(f"    {lbl:<8}: {ops_med:>13,.0f} ops/s | G/R={gr:>5.2f}x [{gr_lo:.2f},{gr_hi:.2f}] | P99={p99_med:>7.1f}u ({p99r:>4.2f}x) | C_op={cu_med:>7.2f} {ul}{extra}")
        results[wname] = w_out
    return results


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("--pairs", type=int, default=3, help="Alternating pairs per workload")
    ap.add_argument("--cores", type=int, default=12)
    ap.add_argument("--mode", choices=["all", "matrix", "attack", "scaling", "slo", "crossval"], default="all")
    ap.add_argument("--out", type=Path, default=None)
    ap.add_argument("--compare", type=Path, default=None, help="Baseline JSON for exact per-item decomposition")
    ap.add_argument("--crossval", nargs="+", default=None, help="LABEL:OVERLAY_DIR specs for --mode crossval")
    args = ap.parse_args()

    t_start = time.time()
    load_start = os.getloadavg()
    report = {
        "schema": "scientific-eval.v2",
        "cores": args.cores,
        "pairs": args.pairs,
        "host_load_start": list(load_start),
    }

    if args.mode == "crossval":
        if not args.crossval:
            raise SystemExit("--mode crossval requires --crossval LABEL:OVERLAY_DIR ...")
        report["crossval"] = run_crossval(args.crossval, args.cores, args.pairs)
        report["host_load_end"] = list(os.getloadavg())
        report["elapsed_s"] = round(time.time() - t_start, 2)
        if args.out:
            args.out.parent.mkdir(parents=True, exist_ok=True)
            args.out.write_text(json.dumps(report, indent=2) + "\n")
        return

    if args.mode in ("all", "matrix"):
        print(f"\n=== 1. Alternating-Pair {args.cores}-Core Semantic Parity Matrix (N={args.pairs} ABBA pairs) ===")
        print(
            f"{'Workload':<25} | {'Cat':<5} | {'Lat Unit':<13} | {'Gambit ops/s':>12} | {'Tokio ops/s':>12} "
            f"| {'G/R [95% CI]':>20} | {'G P99':>8} | {'R P99':>8} | {'P99 G/R':>7} | {'GCs(ms)':>8} | {'C_op G/R':>18}"
        )
        print("-" * 160)
        rows = []
        by_cat = {"scheduler": [], "io": [], "sync": []}
        for cat, wname, lat_unit in CORE_WORKLOADS:
            r = run_alternating_pairs(wname, args.cores, args.pairs)
            r["category"] = cat
            r["lat_unit"] = lat_unit
            rows.append(r)
            by_cat[cat].append(r)
            ci = r["ops_ratio_ci95"]
            cu_str = f"{r['g_cpu_unit_med']:.1f}/{r['r_cpu_unit_med']:.1f} {r['cpu_unit_label']}"
            gc_str = f"{int(r['g_gcs_med'])}({r['g_gc_ms_med']:.0f})"
            print(
                f"{wname:<25} | {cat:<5} | {lat_unit:<13} | {r['g_ops_med']:>12,.0f} | {r['r_ops_med']:>12,.0f} "
                f"| {r['ops_ratio_med']:>5.2f}x [{ci[0]:.2f},{ci[1]:.2f}] "
                f"| {r['g_p99_med']:>7.1f}u | {r['r_p99_med']:>7.1f}u | {r['p99_ratio_med']:>6.2f}x "
                f"| {gc_str:>8} | {cu_str:>18}"
            )
        all_ratios = [r["ops_ratio_med"] for r in rows]
        all_p99 = [r["p99_ratio_med"] for r in rows]
        wins = sum(1 for x in all_ratios if x >= 1.0)
        p99_strict = sum(1 for x in all_p99 if x <= 1.00)
        p99_parity = sum(1 for x in all_p99 if x <= 1.25)
        dual_strict = [r["workload"] for r in rows if r["ops_ratio_med"] >= 1.0 and r["p99_ratio_med"] <= 1.00]
        dual_parity = [r["workload"] for r in rows if r["ops_ratio_med"] >= 1.0 and r["p99_ratio_med"] <= 1.25]
        worst_ops = min(rows, key=lambda x: x["ops_ratio_med"])
        worst_p99 = max(rows, key=lambda x: x["p99_ratio_med"])
        n_w = len(rows)
        kpis = {
            "overall_geomean": geomean(all_ratios),
            "scheduler_geomean": geomean([r["ops_ratio_med"] for r in by_cat["scheduler"]]),
            "io_geomean": geomean([r["ops_ratio_med"] for r in by_cat["io"]]),
            "sync_geomean": geomean([r["ops_ratio_med"] for r in by_cat["sync"]]),
            "worst_ops_workload": worst_ops["workload"],
            "worst_ops_ratio": worst_ops["ops_ratio_med"],
            "worst_p99_workload": worst_p99["workload"],
            "worst_p99_ratio": worst_p99["p99_ratio_med"],
            "win_share": f"{wins}/{n_w}",
            "p99_strict_share": f"{p99_strict}/{n_w}",
            "p99_parity_share": f"{p99_parity}/{n_w}",
            "dual_strict_share": f"{len(dual_strict)}/{n_w}",
            "dual_strict_workloads": dual_strict,
            "dual_parity_share": f"{len(dual_parity)}/{n_w}",
            "dual_parity_workloads": dual_parity,
        }
        report["matrix"] = rows
        report["kpis"] = kpis
        print("\n--- Anti-Masking KPIs + Dual-Compliance Rates (Alternating-Pair Isolated-Process) ---")
        print(
            f"  1. Geomeans           : Overall={kpis['overall_geomean']:.3f}x | "
            f"Scheduler={kpis['scheduler_geomean']:.3f}x | Async I/O={kpis['io_geomean']:.3f}x | Sync={kpis['sync_geomean']:.3f}x"
        )
        print(
            f"  2. Worst Ratios       : min G/R = {kpis['worst_ops_ratio']:.3f}x ({kpis['worst_ops_workload']}) | "
            f"max G_P99/R_P99 = {kpis['worst_p99_ratio']:.2f}x ({kpis['worst_p99_workload']})"
        )
        print(f"  3. Win Share          : {kpis['win_share']} ({100*wins/n_w:.1f}%) (G_ops >= R_ops)")
        print(f"  4. P99 <= 1.00x / 1.25x: {kpis['p99_strict_share']} ({100*p99_strict/n_w:.1f}%) | {kpis['p99_parity_share']} ({100*p99_parity/n_w:.1f}%)")
        print(f"  5. Dual-Compliance <=1.00x: {kpis['dual_strict_share']} ({100*len(dual_strict)/n_w:.1f}%) [{', '.join(dual_strict)}]")
        print(f"  6. Dual-Compliance <=1.25x: {kpis['dual_parity_share']} ({100*len(dual_parity)/n_w:.1f}%) [{', '.join(dual_parity)}]")
        if args.compare and args.compare.exists():
            print_regression_comparison(args.compare, rows)

    if args.mode in ("all", "attack"):
        print(f"\n=== 2. Adversarial Attack on Top 2 Wins (N={args.pairs} ABBA pairs) ===")
        print("--- 2a. spawn_blocking Task-Weight Sweep (0us -> 10us -> 100us -> 500us) ---")
        print(f"{'Weight':<8} | {'Workload':<25} | {'Gambit jobs/s':>13} | {'Tokio jobs/s':>13} | {'G/R [95% CI]':>20} | {'G P99':>8} | {'R P99':>8}")
        print("-" * 108)
        weight_rows = []
        for label, wname in WEIGHT_WORKLOADS:
            r = run_alternating_pairs(wname, args.cores, args.pairs)
            r["weight"] = label
            weight_rows.append(r)
            ci = r["ops_ratio_ci95"]
            print(
                f"{label:<8} | {wname:<25} | {r['g_ops_med']:>13,.0f} | {r['r_ops_med']:>13,.0f} "
                f"| {r['ops_ratio_med']:>5.2f}x [{ci[0]:.2f},{ci[1]:.2f}] | {r['g_p99_med']:>7.1f}u | {r['r_p99_med']:>7.1f}u"
            )
        print("\n--- 2b. Cancellation 3-Stage Endpoint Audit (abort_call -> task_stop -> cleanup_done) ---")
        ab = run_alternating_pairs("ht_abort_stages", args.cores, args.pairs)
        gs, rs = ab["g_stages_med"], ab["r_stages_med"]
        print(
            f"  Gambit : call P50/P99={gs['call_p50']:.1f}/{gs['call_p99']:.1f}us | "
            f"stop P50/P99={gs['stop_p50']:.1f}/{gs['stop_p99']:.1f}us | "
            f"cleanup P50/P99={gs['cleanup_p50']:.1f}/{gs['cleanup_p99']:.1f}us | ops/s={ab['g_ops_med']:,.0f}"
        )
        print(
            f"  Tokio  : call P50/P99={rs['call_p50']:.1f}/{rs['call_p99']:.1f}us | "
            f"stop P50/P99={rs['stop_p50']:.1f}/{rs['stop_p99']:.1f}us | "
            f"cleanup P50/P99={rs['cleanup_p50']:.1f}/{rs['cleanup_p99']:.1f}us | ops/s={ab['r_ops_med']:,.0f}"
        )
        print(
            f"  Ratio  : full-cleanup ops/s G/R = {ab['ops_ratio_med']:.2f}x "
            f"[{ab['ops_ratio_ci95'][0]:.2f},{ab['ops_ratio_ci95'][1]:.2f}]"
        )
        report["attack"] = {"spawn_blocking_sweep": weight_rows, "abort_stages": ab}

    if args.mode in ("all", "scaling"):
        print("\n=== 3. Core-Scaling Curves & Efficiency E_k = Q_k / (k * Q_1) across p=1,2,4,8,12 ===")
        scaling = {}
        for wname in SCALING_WORKLOADS:
            print(f"\n  [{wname}]")
            print(f"  {'Cores':>5} | {'Gambit ops/s':>13} | {'G E_k':>6} | {'G P99':>8} | {'Tokio ops/s':>13} | {'R E_k':>6} | {'R P99':>8} | {'G/R':>6}")
            w_res = {}
            g_q1 = r_q1 = None
            for p in (1, 2, 4, 8, 12):
                r = run_alternating_pairs(wname, p, min(args.pairs, 2))
                if p == 1:
                    g_q1 = r["g_ops_med"]
                    r_q1 = r["r_ops_med"]
                g_ek = r["g_ops_med"] / (p * g_q1) if g_q1 else 1.0
                r_ek = r["r_ops_med"] / (p * r_q1) if r_q1 else 1.0
                r["g_efficiency"] = g_ek
                r["r_efficiency"] = r_ek
                w_res[f"p{p}"] = r
                print(
                    f"  {p:>5} | {r['g_ops_med']:>13,.0f} | {g_ek:>5.2f}x | {r['g_p99_med']:>7.1f}u "
                    f"| {r['r_ops_med']:>13,.0f} | {r_ek:>5.2f}x | {r['r_p99_med']:>7.1f}u | {r['ops_ratio_med']:>5.2f}x"
                )
            scaling[wname] = w_res
        report["scaling"] = scaling

    if args.mode in ("all", "slo"):
        print(f"\n=== 4. Coordinated-Omission-Free Open-Loop Fixed-Arrival-Rate Q_SLO (N={args.pairs} ABBA pairs) ===")
        print(
            f"{'Target rps':>10} | {'G achv rps':>10} | {'G P50':>7} | {'G P99':>8} | {'G Max':>8} "
            f"| {'R achv rps':>10} | {'R P50':>7} | {'R P99':>8} | {'R Max':>8} | {'P99 G/R':>7}"
        )
        print("-" * 108)
        slo_rows = []
        for target_rps, wname in SLO_WORKLOADS:
            r = run_alternating_pairs(wname, args.cores, args.pairs)
            r["target_rps"] = target_rps
            slo_rows.append(r)
            g_max = statistics.median([x["max_us"] for x in r["g_runs"]])
            r_max = statistics.median([x["max_us"] for x in r["r_runs"]])
            print(
                f"{target_rps:>10,} | {r['g_ops_med']:>10,.0f} | {r['g_p50_med']:>6.1f}u | {r['g_p99_med']:>7.1f}u | {g_max:>7.1f}u "
                f"| {r['r_ops_med']:>10,.0f} | {r['r_p50_med']:>6.1f}u | {r['r_p99_med']:>7.1f}u | {r_max:>7.1f}u | {r['p99_ratio_med']:>6.2f}x"
            )
        report["slo"] = slo_rows

    report["host_load_end"] = list(os.getloadavg())
    report["elapsed_s"] = round(time.time() - t_start, 2)
    print(f"\nDone in {report['elapsed_s']}s | host load {load_start[0]:.2f} -> {report['host_load_end'][0]:.2f}")
    if args.out:
        args.out.parent.mkdir(parents=True, exist_ok=True)
        args.out.write_text(json.dumps(report, indent=2) + "\n")
        print(f"Saved JSON report to {args.out}")


if __name__ == "__main__":
    main()
