#!/usr/bin/env python3
"""Paired Rust (Tokio + Rayon) vs Gambit Scheme SMP multicore comparison runner.

Runs matched workloads across 1..N cores (up to full machine saturation),
compares work_real, scaling speedup, CPU utilization, GC pause %, and RSS,
and writes structured JSON + Markdown summary into .cache/benchmarks/rust-vs-gambit/.
"""
from __future__ import annotations

import argparse
import importlib.util
import json
import os
import re
import subprocess
import sys
import tempfile
from pathlib import Path

HT_RESULT_RE = re.compile(
    r"HT_RESULT\s+name=(\S+)\s+workers=(\d+)\s+ops=(\d+)\s+samples=(\d+)\s+"
    r"work_real=([0-9.eE+-]+)\s+ops_per_sec=([0-9.eE+-]+)\s+"
    r"p50_us=([0-9.eE+-]+)\s+p95_us=([0-9.eE+-]+)\s+p99_us=([0-9.eE+-]+)\s+"
    r"p999_us=([0-9.eE+-]+)\s+max_us=([0-9.eE+-]+)\s+gcs=(\d+)\s+gc_real=([0-9.eE+-]+)"
)
HT_WORKLOADS = [
    "ht_concurrent_kv_ycsb",
    "ht_mpmc_pipeline",
    "ht_graph_bfs_churn",
    "ht_workstealing_dag",
]

REPO_ROOT = Path(__file__).resolve().parents[2]
BENCH_DIR = Path(__file__).resolve().parent


def load_multicore_module():
    mod_path = REPO_ROOT / "vendor/gambit/tests/smp/multicore/run-multicore-suite.py"
    spec = importlib.util.spec_from_file_location("run_multicore_suite", mod_path)
    assert spec and spec.loader
    mod = importlib.util.module_from_spec(spec)
    spec.loader.exec_module(mod)
    return mod


def run_gambit_scaling(
    runtime_dir: Path,
    topologies: list[str],
    workers: int,
    repeats: int,
) -> dict:
    mc = load_multicore_module()
    runtime_dir = runtime_dir.resolve()
    gsi = runtime_dir / "gsi/gsi"
    gsc = runtime_dir / "gsc/gsc"
    if not gsi.is_file() or not gsc.is_file():
        raise FileNotFoundError(f"Built Gambit runtime not found under {runtime_dir}")

    env = mc.build_env(runtime_dir)
    summary: dict[str, dict[str, dict]] = {}

    with tempfile.TemporaryDirectory(prefix="gambit-vs-rust-") as tmp:
        work = Path(tmp)
        for sname, (marker, extra_opt, code) in mc.SCALING_WORKLOADS.items():
            # Parameterize worker count if != 8
            patched_code = code.lstrip()
            if workers != 8:
                patched_code = (
                    patched_code.replace("(= i 8)", f"(= i {workers})")
                    .replace("(= w 8)", f"(= w {workers})")
                    .replace("(make-vector 8 #f)", f"(make-vector {workers} #f)")
                    .replace("(n-workers 8)", f"(n-workers {workers})")
                    .replace("workers=8", f"workers={workers}")
                )
            scm = work / f"{sname}.scm"
            scm.write_text(patched_code)
            o1 = mc.compile_o1(gsc, runtime_dir, scm, work / f"{sname}.o1", work, env)

            by_topo: dict[str, dict] = {}
            p1_wall = None
            for topo in topologies:
                runs = []
                for _ in range(repeats):
                    r = mc.run_timed(
                        [str(gsi), f"-:={runtime_dir},{topo}{extra_opt}", str(o1)],
                        work,
                        env,
                        timeout=120,
                        max_footprint_bytes=4 * 1024 * 1024 * 1024,
                    )
                    if r["exit"] != 0 or marker not in r["stdout"]:
                        raise RuntimeError(f"Gambit {sname}[{topo}] failed: {r}")
                    m_w = mc.WORK_REAL_RE.search(r["stdout"])
                    m_g = mc.GC_REAL_RE.search(r["stdout"])
                    m_c = mc.GCS_RE.search(r["stdout"])
                    work_s = float(m_w.group(1)) if m_w else r["realSeconds"]
                    gc_s = float(m_g.group(1)) if m_g else 0.0
                    gcs = int(m_c.group(1)) if m_c else 0
                    runs.append((work_s, r["cpuSeconds"], gc_s, gcs, r["peakRssMiB"]))

                runs.sort(key=lambda x: x[0])
                med = runs[len(runs) // 2]
                work_s, cpu_s, gc_s, gcs, rss_mib = med
                if topo == "p1" and work_s > 0:
                    p1_wall = work_s
                p_num = int(topo[1:])
                speedup = round(p1_wall / work_s, 2) if (p1_wall and work_s > 0) else 1.0
                eff = round(speedup / p_num, 2)
                gc_pct = round(100.0 * gc_s / work_s, 1) if work_s > 0 else 0.0
                by_topo[topo] = {
                    "threads": p_num,
                    "workers": workers,
                    "workReal": round(work_s, 4),
                    "cpu": round(cpu_s, 4),
                    "speedup": speedup,
                    "efficiency": eff,
                    "gcCount": gcs,
                    "gcReal": round(gc_s, 4),
                    "gcPausePct": gc_pct,
                    "rssMiB": round(rss_mib, 2),
                }
                print(
                    f"[GAMBIT] {sname:26s} {topo:3s}: work={work_s:.4f}s cpu={cpu_s:.3f}s "
                    f"S={speedup:5.2f}x E={eff:.2f} gc={gc_s:.3f}s({gc_pct:4.1f}%) rss={rss_mib:.1f}MiB",
                    flush=True,
                )
            summary[sname] = by_topo

        # High-throughput + P50/P95/P99/P99.9 workloads (gambit_ht_bench.scm)
        ht_src = BENCH_DIR / "gambit_ht_bench.scm"
        if ht_src.is_file():
            ht_o1 = mc.compile_o1(gsc, runtime_dir, ht_src, work / "gambit_ht_bench.o1", work, env)
            for ht_name in HT_WORKLOADS:
                by_topo = {}
                p1_wall = None
                for topo in topologies:
                    runs = []
                    for _ in range(repeats):
                        ht_env = dict(env)
                        ht_env["HT_TARGET"] = ht_name
                        ht_env["HT_WORKERS"] = str(workers)
                        r = mc.run_timed(
                            [str(gsi), f"-:={runtime_dir},{topo}", str(ht_o1)],
                            work,
                            ht_env,
                            timeout=180,
                            max_footprint_bytes=4 * 1024 * 1024 * 1024,
                        )
                        m = HT_RESULT_RE.search(r["stdout"])
                        if r["exit"] != 0 or not m:
                            raise RuntimeError(f"Gambit {ht_name}[{topo}] failed: {r}")
                        work_s = float(m.group(5))
                        ops_s = float(m.group(6))
                        p50_us = float(m.group(7))
                        p95_us = float(m.group(8))
                        p99_us = float(m.group(9))
                        p999_us = float(m.group(10))
                        max_us = float(m.group(11))
                        gcs = int(m.group(12))
                        gc_s = float(m.group(13))
                        runs.append((work_s, r["cpuSeconds"], gc_s, gcs, r["peakRssMiB"],
                                     ops_s, p50_us, p95_us, p99_us, p999_us, max_us))
                    runs.sort(key=lambda x: x[0])
                    work_s, cpu_s, gc_s, gcs, rss_mib, ops_s, p50_u, p95_u, p99_u, p999_u, max_u = runs[len(runs) // 2]
                    if topo == "p1" and work_s > 0:
                        p1_wall = work_s
                    p_num = int(topo[1:])
                    speedup = round(p1_wall / work_s, 2) if (p1_wall and work_s > 0) else 1.0
                    eff = round(speedup / p_num, 2)
                    gc_pct = round(100.0 * gc_s / work_s, 1) if work_s > 0 else 0.0
                    by_topo[topo] = {
                        "threads": p_num,
                        "workers": workers,
                        "workReal": round(work_s, 4),
                        "cpu": round(cpu_s, 4),
                        "speedup": speedup,
                        "efficiency": eff,
                        "gcCount": gcs,
                        "gcReal": round(gc_s, 4),
                        "gcPausePct": gc_pct,
                        "rssMiB": round(rss_mib, 2),
                        "opsPerSec": round(ops_s, 2),
                        "p50Us": round(p50_u, 2),
                        "p95Us": round(p95_u, 2),
                        "p99Us": round(p99_u, 2),
                        "p999Us": round(p999_u, 2),
                        "maxUs": round(max_u, 2),
                    }
                    print(
                        f"[GAMBIT] {ht_name:26s} {topo:3s}: work={work_s:.4f}s ops/s={ops_s:10.0f} "
                        f"p50={p50_u:7.1f}us p99={p99_u:7.1f}us p99.9={p999_u:7.1f}us "
                        f"S={speedup:5.2f}x gc={gc_pct:4.1f}% rss={rss_mib:.1f}MiB",
                        flush=True,
                    )
                summary[ht_name] = by_topo
    return summary


def run_interleaved_ab_ba(
    runtime_dir: Path,
    rust_bin: Path,
    topologies: list[str],
    workers: int,
    repeats: int,
) -> tuple[dict, dict, dict]:
    """Run strictly alternating per-workload AB/BA pairs (R-G, G-R, ...) so
    shared-host load spikes cancel symmetrically across Rust and Gambit."""
    import math

    mc = load_multicore_module()
    runtime_dir = runtime_dir.resolve()
    gsi = runtime_dir / "gsi/gsi"
    gsc = runtime_dir / "gsc/gsc"
    if not gsi.is_file() or not gsc.is_file():
        raise FileNotFoundError(f"Built Gambit runtime not found under {runtime_dir}")
    if not rust_bin.is_file():
        raise FileNotFoundError(f"Built Rust benchmark binary not found at {rust_bin}")

    env = mc.build_env(runtime_dir)
    rust_summary: dict[str, dict[str, dict]] = {}
    gambit_summary: dict[str, dict[str, dict]] = {}
    interleaved_meta: dict[str, dict[str, dict]] = {}

    def _median(vals: list[float]) -> float:
        s = sorted(vals)
        return s[len(s) // 2]

    def _run_rust_once(wname: str, topo: str, work: Path, tag: str) -> dict:
        out_p = work / f"rust_{tag}.json"
        p_num = topo.lstrip("p")
        subprocess.run(
            [
                str(rust_bin),
                "--no-full-load",
                "--filter",
                wname,
                "--threads",
                p_num,
                "--workers",
                str(workers),
                "--repeats",
                "1",
                "--json-out",
                str(out_p),
            ],
            check=True,
            stdout=subprocess.DEVNULL,
            stderr=subprocess.DEVNULL,
            timeout=180,
        )
        d = json.loads(out_p.read_text())["scalingSummary"]
        if wname not in d or topo not in d[wname]:
            raise RuntimeError(f"Rust --filter {wname}[{topo}] missing from keys={list(d.keys())}")
        return d[wname][topo]

    with tempfile.TemporaryDirectory(prefix="gambit-vs-rust-abba-") as tmp:
        work = Path(tmp)
        # Pre-compile all Gambit .o1 binaries BEFORE timing any workload pair
        compiled_scaling: dict[str, tuple[Path, str, str]] = {}
        for sname, (marker, extra_opt, code) in mc.SCALING_WORKLOADS.items():
            patched_code = code.lstrip()
            if workers != 8:
                patched_code = (
                    patched_code.replace("(= i 8)", f"(= i {workers})")
                    .replace("(= w 8)", f"(= w {workers})")
                    .replace("(make-vector 8 #f)", f"(make-vector {workers} #f)")
                    .replace("(n-workers 8)", f"(n-workers {workers})")
                    .replace("workers=8", f"workers={workers}")
                )
            scm = work / f"{sname}.scm"
            scm.write_text(patched_code)
            o1 = mc.compile_o1(gsc, runtime_dir, scm, work / f"{sname}.o1", work, env)
            compiled_scaling[sname] = (o1, marker, extra_opt)

        ht_src = BENCH_DIR / "gambit_ht_bench.scm"
        ht_o1 = (
            mc.compile_o1(gsc, runtime_dir, ht_src, work / "gambit_ht_bench.o1", work, env)
            if ht_src.is_file()
            else None
        )

        workloads: list[tuple[str, bool]] = [(s, False) for s in compiled_scaling]
        if ht_o1 is not None:
            workloads.extend((h, True) for h in HT_WORKLOADS)

        for wname, is_ht in workloads:
            r_by_t: dict[str, dict] = {}
            g_by_t: dict[str, dict] = {}
            m_by_t: dict[str, dict] = {}
            r_p1 = None
            g_p1 = None

            for topo in topologies:
                p_num = int(topo[1:])
                r_samples: list[dict] = []
                g_samples: list[dict] = []
                pair_records: list[dict] = []
                load_before = round(os.getloadavg()[0], 2)

                for rep in range(repeats):
                    order = "R-G" if (rep % 2 == 0) else "G-R"

                    def _do_gambit() -> dict:
                        if not is_ht:
                            o1, marker, extra_opt = compiled_scaling[wname]
                            res = mc.run_timed(
                                [str(gsi), f"-:={runtime_dir},{topo}{extra_opt}", str(o1)],
                                work,
                                env,
                                timeout=120,
                                max_footprint_bytes=4 * 1024 * 1024 * 1024,
                            )
                            if res["exit"] != 0 or marker not in res["stdout"]:
                                raise RuntimeError(f"Gambit {wname}[{topo}] failed: {res}")
                            m_w = mc.WORK_REAL_RE.search(res["stdout"])
                            m_g = mc.GC_REAL_RE.search(res["stdout"])
                            m_c = mc.GCS_RE.search(res["stdout"])
                            work_s = float(m_w.group(1)) if m_w else res["realSeconds"]
                            gc_s = float(m_g.group(1)) if m_g else 0.0
                            gcs = int(m_c.group(1)) if m_c else 0
                            return {
                                "workReal": work_s,
                                "cpu": res["cpuSeconds"],
                                "gcReal": gc_s,
                                "gcCount": gcs,
                                "rssMiB": res["peakRssMiB"],
                            }
                        ht_env = dict(env)
                        ht_env["HT_TARGET"] = wname
                        ht_env["HT_WORKERS"] = str(workers)
                        res = mc.run_timed(
                            [str(gsi), f"-:={runtime_dir},{topo}", str(ht_o1)],
                            work,
                            ht_env,
                            timeout=180,
                            max_footprint_bytes=4 * 1024 * 1024 * 1024,
                        )
                        m = HT_RESULT_RE.search(res["stdout"])
                        if res["exit"] != 0 or not m:
                            raise RuntimeError(f"Gambit {wname}[{topo}] failed: {res}")
                        return {
                            "workReal": float(m.group(5)),
                            "cpu": res["cpuSeconds"],
                            "gcReal": float(m.group(13)),
                            "gcCount": int(m.group(12)),
                            "rssMiB": res["peakRssMiB"],
                            "opsPerSec": float(m.group(6)),
                            "p50Us": float(m.group(7)),
                            "p95Us": float(m.group(8)),
                            "p99Us": float(m.group(9)),
                            "p999Us": float(m.group(10)),
                            "maxUs": float(m.group(11)),
                        }

                    if order == "R-G":
                        rs = _run_rust_once(wname, topo, work, f"{wname}_{topo}_{rep}")
                        gs = _do_gambit()
                    else:
                        gs = _do_gambit()
                        rs = _run_rust_once(wname, topo, work, f"{wname}_{topo}_{rep}")

                    r_w = float(rs["workReal"])
                    g_w = float(gs["workReal"])
                    r_samples.append(rs)
                    g_samples.append(gs)
                    pair_records.append(
                        {
                            "pair": rep,
                            "order": order,
                            "rustWorkReal": round(r_w, 5),
                            "gambitWorkReal": round(g_w, 5),
                            "ratioGambitOverRust": round(g_w / r_w, 4) if r_w > 0 else None,
                            "loadavg1m": round(os.getloadavg()[0], 2),
                        }
                    )

                load_after = round(os.getloadavg()[0], 2)
                r_med = sorted(r_samples, key=lambda x: x["workReal"])[len(r_samples) // 2]
                g_med = sorted(g_samples, key=lambda x: x["workReal"])[len(g_samples) // 2]
                rw = float(r_med["workReal"])
                gw = float(g_med["workReal"])
                if topo == "p1" and rw > 0:
                    r_p1 = rw
                if topo == "p1" and gw > 0:
                    g_p1 = gw
                r_sp = round(r_p1 / rw, 2) if (r_p1 and rw > 0) else 1.0
                g_sp = round(g_p1 / gw, 2) if (g_p1 and gw > 0) else 1.0
                r_by_t[topo] = {
                    "threads": p_num,
                    "workers": workers,
                    "workReal": round(rw, 4),
                    "cpu": round(float(r_med.get("cpu", 0.0)), 4),
                    "speedup": r_sp,
                    "efficiency": round(r_sp / p_num, 2),
                    "rssMiB": round(float(r_med.get("rssMib", r_med.get("rssMiB", 0.0))), 2),
                }
                if "opsPerSec" in r_med:
                    r_by_t[topo]["opsPerSec"] = round(float(r_med["opsPerSec"]), 2)
                gc_pct = round(100.0 * g_med["gcReal"] / gw, 1) if gw > 0 else 0.0
                g_entry = {
                    "threads": p_num,
                    "workers": workers,
                    "workReal": round(gw, 4),
                    "cpu": round(g_med["cpu"], 4),
                    "speedup": g_sp,
                    "efficiency": round(g_sp / p_num, 2),
                    "gcCount": g_med["gcCount"],
                    "gcReal": round(g_med["gcReal"], 4),
                    "gcPausePct": gc_pct,
                    "rssMiB": round(g_med["rssMiB"], 2),
                }
                if is_ht:
                    for k in ("opsPerSec", "p50Us", "p95Us", "p99Us", "p999Us", "maxUs"):
                        g_entry[k] = round(g_med[k], 2)
                g_by_t[topo] = g_entry
                p_ratios = [pr["ratioGambitOverRust"] for pr in pair_records if pr["ratioGambitOverRust"]]
                med_pair_ratio = round(_median(p_ratios), 4) if p_ratios else None
                gm_pair_ratio = (
                    round(math.exp(sum(math.log(x) for x in p_ratios) / len(p_ratios)), 4)
                    if p_ratios
                    else None
                )
                m_by_t[topo] = {
                    "loadavgBefore": load_before,
                    "loadavgAfter": load_after,
                    "medianRatioGambitOverRust": round(gw / rw, 4) if rw > 0 else None,
                    "pairedMedianRatioGambitOverRust": med_pair_ratio,
                    "pairedGeomeanRatioGambitOverRust": gm_pair_ratio,
                    "pairs": pair_records,
                }
                print(
                    f"[AB/BA] {wname:26s} {topo:3s}: gambit={gw:.4f}s rust={rw:.4f}s "
                    f"med_ratio={gw/rw if rw>0 else float('inf'):.3f}x "
                    f"pair_med={med_pair_ratio:.3f}x gc={gc_pct:4.1f}% "
                    f"load={load_before:.2f}->{load_after:.2f}",
                    flush=True,
                )

            rust_summary[wname] = r_by_t
            gambit_summary[wname] = g_by_t
            interleaved_meta[wname] = m_by_t

    return rust_summary, gambit_summary, interleaved_meta


def main() -> int:
    parser = argparse.ArgumentParser(description="Compare Rust (Tokio+Rayon) vs Gambit Scheme SMP scaling.")
    parser.add_argument(
        "--gambit-runtime",
        type=Path,
        default=REPO_ROOT
        / ".cache/tasks/modern-c-frame-contract/build/gambit-core/b27ea5d13cf7b840b9b942b1dc1b813d37b03d88e91c46a55814dc3cbcbb5a81/source",
    )
    parser.add_argument("--rust-bin", type=Path, default=REPO_ROOT / ".cache/rust-smp-target/release/rust-smp-bench")
    parser.add_argument("--topologies", default="p1,p2,p4,p6,p8,p12")
    parser.add_argument("--workers", type=int, default=12)
    parser.add_argument("--repeats", type=int, default=3)
    parser.add_argument(
        "--interleaved",
        action="store_true",
        help="Run strictly alternating per-workload AB/BA (R-G / G-R) pairs with loadavg telemetry.",
    )
    parser.add_argument("--out-dir", type=Path, default=REPO_ROOT / ".cache/benchmarks/rust-vs-gambit")
    args = parser.parse_args()

    topologies = [t.strip() for t in args.topologies.split(",") if t.strip()]
    args.out_dir.mkdir(parents=True, exist_ok=True)
    rust_json = args.out_dir / f"rust_w{args.workers}.json"

    if args.interleaved:
        print(
            f"Running INTERLEAVED AB/BA Rust vs Gambit benchmark workers={args.workers} "
            f"topologies={topologies} pairs={args.repeats}...",
            flush=True,
        )
        rust_summary, gambit_summary, interleaved_meta = run_interleaved_ab_ba(
            args.gambit_runtime, args.rust_bin, topologies, args.workers, args.repeats
        )
        rust_json.write_text(json.dumps({"scalingSummary": rust_summary}, indent=2) + "\n")
        combined = {
            "schema": "rust-vs-gambit-smp-comparison.v1",
            "mode": "interleaved-ab-ba",
            "workers": args.workers,
            "repeats": args.repeats,
            "topologies": topologies,
            "rust": rust_summary,
            "gambit": gambit_summary,
            "interleavedPairs": interleaved_meta,
        }
    else:
        print(f"Running Rust benchmark ({args.rust_bin}) workers={args.workers} topologies={topologies}...")
        subprocess.run(
            [
                str(args.rust_bin),
                "--threads",
                ",".join(t.lstrip("p") for t in topologies),
                "--workers",
                str(args.workers),
                "--repeats",
                str(args.repeats),
                "--json-out",
                str(rust_json),
            ],
            check=True,
        )
        rust_data = json.loads(rust_json.read_text())

        print(f"\nRunning Gambit SMP benchmark ({args.gambit_runtime}) workers={args.workers} topologies={topologies}...")
        gambit_summary = run_gambit_scaling(args.gambit_runtime, topologies, args.workers, args.repeats)
        rust_summary = rust_data["scalingSummary"]
        combined = {
            "schema": "rust-vs-gambit-smp-comparison.v1",
            "mode": "blocked",
            "workers": args.workers,
            "repeats": args.repeats,
            "topologies": topologies,
            "rust": rust_summary,
            "gambit": gambit_summary,
        }

    out_json = args.out_dir / f"comparison_w{args.workers}.json"
    out_json.write_text(json.dumps(combined, indent=2) + "\n")

    import math

    print("\n=== SIDE-BY-SIDE RATIO (Gambit / Rust work_real; lower = closer to Rust) ===")
    for t in topologies:
        ratios = []
        wins = 0
        for wname, g_by_t in gambit_summary.items():
            r_by_t = rust_summary.get(wname, {})
            g = g_by_t[t]["workReal"]
            r = r_by_t[t]["workReal"]
            ratio = g / r if r > 0 else float("inf")
            if ratio <= 1.0:
                wins += 1
            if r > 0 and g > 0:
                ratios.append(ratio)
            print(f"  {wname:24s} | {t}: {g:.4f}s vs {r:.4f}s ({ratio:.3f}x)")
        if ratios:
            gm = math.exp(sum(math.log(x) for x in ratios) / len(ratios))
            print(f"  [SUMMARY {t}] wins={wins}/{len(ratios)} gambit/rust_gm={gm:.4f}x rust/gambit_gm={1.0/gm:.4f}x")

    print(f"\nSaved combined comparison to {out_json}")
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
