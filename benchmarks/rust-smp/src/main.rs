//! Modular Rust SMP Benchmark Suite (Tokio + Rayon) paired 1:1 with Gambit `(gambit fiber)`.

mod cli;
mod matrix;
mod metrics;
mod workloads;

use std::collections::BTreeMap;
use std::sync::Arc;

use crate::matrix::{PARITY_MATRIX, lookup};
use crate::metrics::{BenchReport, RunSample, TopoSummary, median, p95, p99, round2, round4};

fn main() {
    let args = cli::parse_args();
    let ncpu = std::thread::available_parallelism()
        .map(|n| n.get())
        .unwrap_or(8);

    if args.list_matrix {
        println!("=== Gambit <-> Rust Semantic Parity Matrix ({} workloads) ===", PARITY_MATRIX.len());
        for m in PARITY_MATRIX {
            println!(
                "{:10} | {:26} | {:44} | {}",
                m.category, m.name, m.rust_api, m.gambit_api
            );
        }
        return;
    }

    println!(
        "=== Rust SMP Benchmark Suite (Rayon + Tokio) | CPUs={ncpu} | workers={} | repeats={} | topologies={:?} ===",
        args.workers, args.repeats, args.threads
    );

    let mut selected: Vec<&str> = PARITY_MATRIX.iter().map(|m| m.name).collect();
    if args.full_load {
        selected.push("full_load_hybrid_tokio_rayon");
    }
    if let Some(ref cat) = args.category {
        selected.retain(|w| lookup(w).map(|m| m.category == cat.as_str()).unwrap_or(false));
    }
    if let Some(ref f) = args.filter {
        selected.retain(|w| w.contains(f.as_str()));
    }

    let mut scaling_summary: BTreeMap<String, BTreeMap<String, TopoSummary>> = BTreeMap::new();

    for wname in selected {
        let mut by_topo: BTreeMap<String, TopoSummary> = BTreeMap::new();
        let mut p1_med: Option<f64> = None;

        for &t in &args.threads {
            let pool = Arc::new(
                rayon::ThreadPoolBuilder::new()
                    .num_threads(t)
                    .build()
                    .expect("failed to build rayon pool"),
            );
            let rt = tokio::runtime::Builder::new_multi_thread()
                .worker_threads(t)
                .enable_all()
                .build()
                .expect("failed to build tokio runtime");

            workloads::warmup(wname, &rt, &pool, t, args.workers, ncpu);

            let mut samples = Vec::with_capacity(args.repeats);
            for _ in 0..args.repeats {
                samples.push(workloads::run_once(wname, &rt, &pool, args.workers, ncpu));
            }

            let mut walls: Vec<f64> = samples.iter().map(|s| s.work_real).collect();
            let mut cpus: Vec<f64> = samples.iter().map(|s| s.cpu_seconds).collect();
            let mut utils: Vec<f64> = samples.iter().map(|s| s.cpu_utilization_pct).collect();
            let med_wall = round4(median(&mut walls));
            let p95_wall = round4(p95(&mut walls));
            let p99_wall = round4(p99(&mut walls));
            let med_cpu = round4(median(&mut cpus));
            let med_util = round2(median(&mut utils));
            let max_rss = samples.iter().map(|s| s.rss_mib).fold(0.0_f64, f64::max);

            let opt_med = |f: fn(&RunSample) -> Option<f64>| -> Option<f64> {
                let mut vs: Vec<f64> = samples.iter().filter_map(f).collect();
                if vs.is_empty() {
                    None
                } else {
                    Some(round2(median(&mut vs)))
                }
            };
            let med_ops_s = opt_med(|s| s.ops_per_sec);
            let med_p50_us = opt_med(|s| s.p50_us);
            let med_p95_us = opt_med(|s| s.p95_us);
            let med_p99_us = opt_med(|s| s.p99_us);
            let med_p999_us = opt_med(|s| s.p999_us);
            let med_max_us = opt_med(|s| s.max_us);

            if t == 1 && med_wall > 0.0 {
                p1_med = Some(med_wall);
            }
            let speedup = match p1_med {
                Some(b) if med_wall > 0.0 => round2(b / med_wall),
                _ => 1.0,
            };
            let efficiency = round2(speedup / (t as f64));
            let topo_key = format!("p{t}");
            let effective_workers = if wname == "full_load_hybrid_tokio_rayon" {
                ncpu * 2
            } else {
                args.workers
            };

            if let (Some(ops_s), Some(p50u), Some(p99u), Some(p999u)) =
                (med_ops_s, med_p50_us, med_p99_us, med_p999_us)
            {
                println!(
                    "[RUST] {wname:28} {topo_key:3}: work={med_wall:.4}s ops/s={ops_s:10.0} p50={p50u:7.1}us p99={p99u:7.1}us p99.9={p999u:7.1}us S={speedup:5.2}x rss={max_rss:.1}MiB"
                );
            } else {
                println!(
                    "[RUST] {wname:28} {topo_key:3}: work={med_wall:.4}s p95={p95_wall:.4}s p99={p99_wall:.4}s cpu={med_cpu:.3}s ({med_util:6.1}%) S={speedup:5.2}x E={efficiency:.2} rss={max_rss:.1}MiB"
                );
            }

            by_topo.insert(
                topo_key,
                TopoSummary {
                    threads: t,
                    workers: effective_workers,
                    work_real: med_wall,
                    p95_real: p95_wall,
                    p99_real: p99_wall,
                    cpu: med_cpu,
                    cpu_utilization_pct: med_util,
                    speedup,
                    efficiency,
                    rss_mib: max_rss,
                    ops_per_sec: med_ops_s,
                    p50_us: med_p50_us,
                    p95_us: med_p95_us,
                    p99_us: med_p99_us,
                    p999_us: med_p999_us,
                    max_us: med_max_us,
                    samples,
                },
            );
        }
        scaling_summary.insert(wname.to_string(), by_topo);
    }

    let report = BenchReport {
        schema: "rust-smp-bench.v2".to_string(),
        engine: "rust-rayon-tokio".to_string(),
        logical_cpus: ncpu,
        workers_mode: if args.scale_workers_to_threads {
            format!("scaled-to-max-threads({})", args.workers)
        } else {
            format!("fixed({})", args.workers)
        },
        repeats: args.repeats,
        topologies: args.threads.iter().map(|t| format!("p{t}")).collect(),
        parity_matrix: PARITY_MATRIX.to_vec(),
        scaling_summary,
    };

    if let Some(path) = args.json_out {
        let p = std::path::Path::new(&path);
        if let Some(parent) = p.parent() {
            std::fs::create_dir_all(parent).expect("create json parent dir");
        }
        std::fs::write(p, serde_json::to_string_pretty(&report).unwrap() + "\n")
            .expect("write json report");
        println!("Wrote Rust benchmark report to {path}");
    }
}
