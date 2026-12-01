//! Process telemetry (`getrusage`) and latency percentile statistics.

use serde::Serialize;
use std::collections::BTreeMap;
use std::hint::black_box;
use std::time::Instant;

use crate::matrix::WorkloadMeta;

#[derive(Clone, Copy, Debug)]
pub struct RusageSnap {
    pub user_s: f64,
    pub sys_s: f64,
    pub max_rss_bytes: u64,
}

pub fn rusage_now() -> RusageSnap {
    unsafe {
        let mut ru: libc::rusage = std::mem::zeroed();
        libc::getrusage(libc::RUSAGE_SELF, &mut ru);
        let user_s = ru.ru_utime.tv_sec as f64 + (ru.ru_utime.tv_usec as f64) * 1e-6;
        let sys_s = ru.ru_stime.tv_sec as f64 + (ru.ru_stime.tv_usec as f64) * 1e-6;
        #[cfg(target_os = "macos")]
        let max_rss_bytes = ru.ru_maxrss as u64;
        #[cfg(not(target_os = "macos"))]
        let max_rss_bytes = (ru.ru_maxrss as u64) * 1024;
        RusageSnap {
            user_s,
            sys_s,
            max_rss_bytes,
        }
    }
}

#[derive(Clone, Debug, Serialize)]
#[serde(rename_all = "camelCase")]
pub struct RunSample {
    pub work_real: f64,
    pub cpu_seconds: f64,
    pub cpu_utilization_pct: f64,
    pub rss_mib: f64,
    pub checksum: u64,
    #[serde(skip_serializing_if = "Option::is_none")]
    pub ops: Option<u64>,
    #[serde(skip_serializing_if = "Option::is_none")]
    pub ops_per_sec: Option<f64>,
    #[serde(skip_serializing_if = "Option::is_none")]
    pub p50_us: Option<f64>,
    #[serde(skip_serializing_if = "Option::is_none")]
    pub p95_us: Option<f64>,
    #[serde(skip_serializing_if = "Option::is_none")]
    pub p99_us: Option<f64>,
    #[serde(skip_serializing_if = "Option::is_none")]
    pub p999_us: Option<f64>,
    #[serde(skip_serializing_if = "Option::is_none")]
    pub max_us: Option<f64>,
}

#[derive(Clone, Debug, Serialize)]
#[serde(rename_all = "camelCase")]
pub struct TopoSummary {
    pub threads: usize,
    pub workers: usize,
    pub work_real: f64,
    pub p95_real: f64,
    pub p99_real: f64,
    pub cpu: f64,
    pub cpu_utilization_pct: f64,
    pub speedup: f64,
    pub efficiency: f64,
    pub rss_mib: f64,
    #[serde(skip_serializing_if = "Option::is_none")]
    pub ops_per_sec: Option<f64>,
    #[serde(skip_serializing_if = "Option::is_none")]
    pub p50_us: Option<f64>,
    #[serde(skip_serializing_if = "Option::is_none")]
    pub p95_us: Option<f64>,
    #[serde(skip_serializing_if = "Option::is_none")]
    pub p99_us: Option<f64>,
    #[serde(skip_serializing_if = "Option::is_none")]
    pub p999_us: Option<f64>,
    #[serde(skip_serializing_if = "Option::is_none")]
    pub max_us: Option<f64>,
    pub samples: Vec<RunSample>,
}

#[derive(Debug, Serialize)]
#[serde(rename_all = "camelCase")]
pub struct BenchReport {
    pub schema: String,
    pub engine: String,
    pub logical_cpus: usize,
    pub workers_mode: String,
    pub repeats: usize,
    pub topologies: Vec<String>,
    pub parity_matrix: Vec<WorkloadMeta>,
    pub scaling_summary: BTreeMap<String, BTreeMap<String, TopoSummary>>,
}

pub fn median(vals: &mut [f64]) -> f64 {
    vals.sort_by(|a, b| a.total_cmp(b));
    let n = vals.len();
    if n == 0 {
        0.0
    } else if n % 2 == 1 {
        vals[n / 2]
    } else {
        0.5 * (vals[n / 2 - 1] + vals[n / 2])
    }
}

pub fn percentile(vals: &mut [f64], q: f64) -> f64 {
    vals.sort_by(|a, b| a.total_cmp(b));
    if vals.is_empty() {
        return 0.0;
    }
    let idx = ((vals.len() as f64) * q).ceil() as usize;
    vals[idx.saturating_sub(1).min(vals.len() - 1)]
}

pub fn p95(vals: &mut [f64]) -> f64 {
    percentile(vals, 0.95)
}

pub fn p99(vals: &mut [f64]) -> f64 {
    percentile(vals, 0.99)
}

pub fn round4(v: f64) -> f64 {
    (v * 10_000.0).round() / 10_000.0
}

pub fn round2(v: f64) -> f64 {
    (v * 100.0).round() / 100.0
}

pub fn measure<F: FnMut() -> u64>(mut f: F) -> RunSample {
    let r0 = rusage_now();
    let t0 = Instant::now();
    let checksum = black_box(f());
    let wall = t0.elapsed().as_secs_f64();
    let r1 = rusage_now();
    let cpu = (r1.user_s - r0.user_s) + (r1.sys_s - r0.sys_s);
    let util = if wall > 0.0 { (cpu / wall) * 100.0 } else { 0.0 };
    RunSample {
        work_real: round4(wall),
        cpu_seconds: round4(cpu.max(0.0)),
        cpu_utilization_pct: round2(util.max(0.0)),
        rss_mib: round2((r1.max_rss_bytes as f64) / (1024.0 * 1024.0)),
        checksum,
        ops: None,
        ops_per_sec: None,
        p50_us: None,
        p95_us: None,
        p99_us: None,
        p999_us: None,
        max_us: None,
    }
}

pub fn measure_with_lats<F: FnMut() -> (u64, u64, Vec<f64>)>(mut f: F) -> RunSample {
    let r0 = rusage_now();
    let t0 = Instant::now();
    let (checksum, ops, mut lats_us) = f();
    let checksum = black_box(checksum);
    let wall = t0.elapsed().as_secs_f64();
    let r1 = rusage_now();
    let cpu = (r1.user_s - r0.user_s) + (r1.sys_s - r0.sys_s);
    let util = if wall > 0.0 { (cpu / wall) * 100.0 } else { 0.0 };
    let ops_per_sec = if wall > 0.0 { round2((ops as f64) / wall) } else { 0.0 };
    let p50_v = round2(percentile(&mut lats_us, 0.50));
    let p95_v = round2(percentile(&mut lats_us, 0.95));
    let p99_v = round2(percentile(&mut lats_us, 0.99));
    let p999_v = round2(percentile(&mut lats_us, 0.999));
    let max_v = round2(lats_us.last().copied().unwrap_or(0.0));
    RunSample {
        work_real: round4(wall),
        cpu_seconds: round4(cpu.max(0.0)),
        cpu_utilization_pct: round2(util.max(0.0)),
        rss_mib: round2((r1.max_rss_bytes as f64) / (1024.0 * 1024.0)),
        checksum,
        ops: Some(ops),
        ops_per_sec: Some(ops_per_sec),
        p50_us: Some(p50_v),
        p95_us: Some(p95_v),
        p99_us: Some(p99_v),
        p999_us: Some(p999_v),
        max_us: Some(max_v),
    }
}
