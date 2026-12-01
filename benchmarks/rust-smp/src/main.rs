use rayon::prelude::*;
use serde::Serialize;
use std::collections::{BTreeMap, HashMap};
use std::hint::black_box;
use std::sync::atomic::{AtomicU64, Ordering};
use std::sync::{Arc, Barrier, RwLock};
use std::time::Instant;

// ---------------------------------------------------------------------------
// Process CPU & RSS telemetry (POSIX getrusage)
// ---------------------------------------------------------------------------

#[derive(Clone, Copy, Debug)]
struct RusageSnap {
    user_s: f64,
    sys_s: f64,
    max_rss_bytes: u64,
}

fn rusage_now() -> RusageSnap {
    unsafe {
        let mut ru: libc::rusage = std::mem::zeroed();
        libc::getrusage(libc::RUSAGE_SELF, &mut ru);
        let user_s = ru.ru_utime.tv_sec as f64 + (ru.ru_utime.tv_usec as f64) * 1e-6;
        let sys_s = ru.ru_stime.tv_sec as f64 + (ru.ru_stime.tv_usec as f64) * 1e-6;
        // On macOS ru_maxrss is in bytes; on Linux it is in KiB.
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
struct RunSample {
    work_real: f64,
    cpu_seconds: f64,
    cpu_utilization_pct: f64,
    rss_mib: f64,
    checksum: u64,
    #[serde(skip_serializing_if = "Option::is_none")]
    ops: Option<u64>,
    #[serde(skip_serializing_if = "Option::is_none")]
    ops_per_sec: Option<f64>,
    #[serde(skip_serializing_if = "Option::is_none")]
    p50_us: Option<f64>,
    #[serde(skip_serializing_if = "Option::is_none")]
    p95_us: Option<f64>,
    #[serde(skip_serializing_if = "Option::is_none")]
    p99_us: Option<f64>,
    #[serde(skip_serializing_if = "Option::is_none")]
    p999_us: Option<f64>,
    #[serde(skip_serializing_if = "Option::is_none")]
    max_us: Option<f64>,
}

#[derive(Clone, Debug, Serialize)]
#[serde(rename_all = "camelCase")]
struct TopoSummary {
    threads: usize,
    workers: usize,
    work_real: f64,
    p95_real: f64,
    p99_real: f64,
    cpu: f64,
    cpu_utilization_pct: f64,
    speedup: f64,
    efficiency: f64,
    rss_mib: f64,
    #[serde(skip_serializing_if = "Option::is_none")]
    ops_per_sec: Option<f64>,
    #[serde(skip_serializing_if = "Option::is_none")]
    p50_us: Option<f64>,
    #[serde(skip_serializing_if = "Option::is_none")]
    p95_us: Option<f64>,
    #[serde(skip_serializing_if = "Option::is_none")]
    p99_us: Option<f64>,
    #[serde(skip_serializing_if = "Option::is_none")]
    p999_us: Option<f64>,
    #[serde(skip_serializing_if = "Option::is_none")]
    max_us: Option<f64>,
    samples: Vec<RunSample>,
}

#[derive(Debug, Serialize)]
#[serde(rename_all = "camelCase")]
struct BenchReport {
    schema: String,
    engine: String,
    logical_cpus: usize,
    workers_mode: String,
    repeats: usize,
    topologies: Vec<String>,
    scaling_summary: BTreeMap<String, BTreeMap<String, TopoSummary>>,
}

fn median(vals: &mut [f64]) -> f64 {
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

fn percentile(vals: &mut [f64], q: f64) -> f64 {
    vals.sort_by(|a, b| a.total_cmp(b));
    if vals.is_empty() {
        return 0.0;
    }
    let idx = ((vals.len() as f64) * q).ceil() as usize;
    vals[idx.saturating_sub(1).min(vals.len() - 1)]
}

fn p95(vals: &mut [f64]) -> f64 {
    percentile(vals, 0.95)
}

fn p99(vals: &mut [f64]) -> f64 {
    percentile(vals, 0.99)
}

fn round4(v: f64) -> f64 {
    (v * 10_000.0).round() / 10_000.0
}

fn round2(v: f64) -> f64 {
    (v * 100.0).round() / 100.0
}

fn measure<F: FnMut() -> u64>(mut f: F) -> RunSample {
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

fn measure_with_lats<F: FnMut() -> (u64, u64, Vec<f64>)>(mut f: F) -> RunSample {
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

// ---------------------------------------------------------------------------
// 1. par_compute_fib (Rayon) — 1:1 match with Gambit fib(36)
// ---------------------------------------------------------------------------

#[inline(never)]
fn fib(n: i64) -> i64 {
    if n < 2 {
        n
    } else {
        fib(n - 1) + fib(n - 2)
    }
}

fn bench_par_compute_fib(pool: &rayon::ThreadPool, workers: usize, fib_n: i64) -> u64 {
    let expected = if fib_n == 36 { 14_930_352_i64 } else { 0 };
    pool.install(|| {
        let vals: Vec<i64> = (0..workers)
            .into_par_iter()
            .map(|_| fib(black_box(fib_n)))
            .collect();
        let mut sum = 0u64;
        for v in vals {
            if expected != 0 {
                assert_eq!(v, expected, "fib mismatch");
            }
            sum = sum.wrapping_add(v as u64);
        }
        sum
    })
}

// ---------------------------------------------------------------------------
// 2. par_alloc_gc_m65536 (Rayon) — 1:1 match with Gambit churn-worker
// ---------------------------------------------------------------------------

fn churn_worker(id: usize, iters: usize) -> f64 {
    let mut acc = 0.0_f64;
    for i in 0..iters {
        let fill = (id + (i % 17)) as f64;
        let v = vec![fill; 256];
        let s_str = i.to_string();
        let tup = Box::new((i, id, v));
        let pair = Box::new((i, s_str));
        let s = tup.2[0] + tup.2[255];
        acc += s + if !pair.1.is_empty() { 1.0 } else { 0.0 };
        black_box((&tup, &pair));
    }
    acc
}

fn bench_par_alloc_churn(pool: &rayon::ThreadPool, workers: usize, iters: usize) -> u64 {
    pool.install(|| {
        let vals: Vec<f64> = (0..workers)
            .into_par_iter()
            .map(|id| churn_worker(id, iters))
            .collect();
        let mut sum = 0.0_f64;
        for v in vals {
            assert!(v > 0.0, "alloc churn mismatch");
            sum += v;
        }
        sum.to_bits()
    })
}

// ---------------------------------------------------------------------------
// 3. par_rest_alloc_m65536 (Rayon) — 1:1 match with Gambit variadic/kw rest
// ---------------------------------------------------------------------------

#[inline(never)]
fn rsum(a: i64, b: i64, rest: &[i64]) -> i64 {
    // Allocate a small heap Vec to mirror Scheme's rest-list allocation cost,
    // while keeping idiomatic Rust slice traversal.
    let heap_rest = black_box(rest.to_vec());
    let mut acc = a + b;
    for &x in &heap_rest {
        acc += x;
    }
    acc
}

#[inline(never)]
fn kwsum(a: i64, k1: Option<i64>, k2: Option<i64>, rest: &[i64]) -> i64 {
    let heap_rest = black_box(rest.to_vec());
    a + k1.unwrap_or(3) + k2.unwrap_or(5) + (heap_rest.len() as i64)
}

fn bench_par_rest_alloc(pool: &rayon::ThreadPool, workers: usize, iters: usize) -> u64 {
    let expected = (iters as i64) * 45;
    pool.install(|| {
        let vals: Vec<i64> = (0..workers)
            .into_par_iter()
            .map(|_| {
                let mut acc = 0_i64;
                for _ in 0..iters {
                    acc += rsum(1, 2, black_box(&[3, 4, 5, 6, 7, 8]))
                        + kwsum(1, Some(2), Some(4), black_box(&[9, 10]));
                }
                acc
            })
            .collect();
        let mut sum = 0u64;
        for v in vals {
            assert_eq!(v, expected, "rest mismatch");
            sum = sum.wrapping_add(v as u64);
        }
        sum
    })
}

// ---------------------------------------------------------------------------
// 4. par_gc_pause_live_heap (Rayon) — 1:1 match with Gambit 8x16384 live tree
// ---------------------------------------------------------------------------

enum LiveTree {
    Leaf {
        seed: i64,
        _next: i64,
        _pair: Box<(i64, i64)>,
        _vec: Vec<i64>,
    },
    Node(Box<LiveTree>, Box<LiveTree>),
}

fn build_live_tree(depth: u32, seed: i64) -> LiveTree {
    if depth == 0 {
        LiveTree::Leaf {
            seed,
            _next: seed + 1,
            _pair: Box::new((seed, seed + 2)),
            _vec: vec![seed; 6],
        }
    } else {
        LiveTree::Node(
            Box::new(build_live_tree(depth - 1, seed * 2 + 1)),
            Box::new(build_live_tree(depth - 1, seed * 2 + 2)),
        )
    }
}

fn sum_tree_sample(t: &LiveTree) -> i64 {
    match t {
        LiveTree::Leaf { seed, .. } => *seed,
        LiveTree::Node(l, r) => sum_tree_sample(l).wrapping_add(sum_tree_sample(r)),
    }
}

fn bench_par_live_heap(pool: &rayon::ThreadPool, workers: usize, mutator_iters: usize) -> u64 {
    // Build all live trees BEFORE timing (mirrors Gambit's barrier + (##gc) before t0).
    let trees: Vec<LiveTree> = pool.install(|| {
        (0..workers)
            .into_par_iter()
            .map(|w| build_live_tree(14, (w + 1) as i64))
            .collect()
    });
    let trees = Arc::new(trees);
    let r0 = rusage_now();
    let t0 = Instant::now();
    let checksum = pool.install(|| {
        let vals: Vec<i64> = (0..workers)
            .into_par_iter()
            .map(|w| {
                let mut s = 0_i64;
                for i in 0..mutator_iters {
                    let tmp = black_box(vec![(w + i) as i64; 64]);
                    s = s.wrapping_add(tmp[0]);
                }
                s.wrapping_add(sum_tree_sample(&trees[w]))
            })
            .collect();
        let mut total = 0u64;
        for v in vals {
            assert!(v != 0, "live heap mismatch");
            total = total.wrapping_add(v as u64);
        }
        total
    });
    let _ = (r0, t0);
    drop(trees);
    checksum
}

// Version that measures ONLY the mutator + tree-retention phase (exact match to Gambit's work_real).
fn measure_par_live_heap(pool: &rayon::ThreadPool, workers: usize, mutator_iters: usize) -> RunSample {
    let trees: Vec<LiveTree> = pool.install(|| {
        (0..workers)
            .into_par_iter()
            .map(|w| build_live_tree(14, (w + 1) as i64))
            .collect()
    });
    let sample = measure(|| {
        pool.install(|| {
            let vals: Vec<i64> = (0..workers)
                .into_par_iter()
                .map(|w| {
                    let mut s = 0_i64;
                    for i in 0..mutator_iters {
                        let tmp = black_box(vec![(w + i) as i64; 64]);
                        s = s.wrapping_add(tmp[0]);
                    }
                    s.wrapping_add(sum_tree_sample(&trees[w]))
                })
                .collect();
            let mut total = 0u64;
            for v in vals {
                assert!(v != 0, "live heap mismatch");
                total = total.wrapping_add(v as u64);
            }
            total
        })
    });
    drop(trees);
    sample
}

// ---------------------------------------------------------------------------
// 4b. par_oldgen_churn_live (Rayon) — 1:1 match with Gambit large old-gen churn
// ---------------------------------------------------------------------------

struct OldNode {
    _id: i64,
    seq: i64,
    _pair: Box<(i64, i64)>,
    payload: Vec<i64>,
}

fn make_old_node(id: i64, seq: i64) -> Box<OldNode> {
    Box::new(OldNode {
        _id: id,
        seq,
        _pair: Box::new((seq, seq + 1)),
        payload: vec![seq; 16],
    })
}

fn measure_par_oldgen_churn(pool: &rayon::ThreadPool, workers: usize, iters: usize) -> RunSample {
    const RING_LEN: usize = 4096;
    let mut rings: Vec<Vec<Box<OldNode>>> = pool.install(|| {
        (0..workers)
            .into_par_iter()
            .map(|w| {
                (0..RING_LEN)
                    .map(|i| make_old_node(w as i64, i as i64))
                    .collect()
            })
            .collect()
    });
    let sample = measure(|| {
        pool.install(|| {
            let vals: Vec<i64> = rings
                .par_iter_mut()
                .enumerate()
                .map(|(w, ring)| {
                    let mut s = 0_i64;
                    for i in 0..iters {
                        let slot = i & (RING_LEN - 1);
                        let probe = (i + 17) & (RING_LEN - 1);
                        let node = make_old_node(w as i64, (i + RING_LEN) as i64);
                        ring[slot] = black_box(node);
                        let p = &ring[probe];
                        s = s.wrapping_add(p.seq).wrapping_add(p.payload[0]);
                    }
                    s
                })
                .collect();
            let mut total = 0u64;
            for v in vals {
                assert!(v != 0, "oldgen churn mismatch");
                total = total.wrapping_add(v as u64);
            }
            total
        })
    });
    drop(rings);
    sample
}

// ---------------------------------------------------------------------------
// 5. par_sync_mailbox_cas (Tokio + AtomicU64) — 1:1 match with Gambit mailbox/CAS
// ---------------------------------------------------------------------------

fn bench_par_sync_mailbox_cas(
    rt: &tokio::runtime::Runtime,
    workers: usize,
    cas_per_worker: u64,
    msgs_per_pair: u64,
) -> u64 {
    rt.block_on(async move {
        let shared = Arc::new(AtomicU64::new(0));
        let mut handles = Vec::with_capacity(workers);
        for _ in 0..workers {
            let shared_c = Arc::clone(&shared);
            handles.push(tokio::spawn(async move {
                // Contended CAS loop (exact match to Gambit ##vector-cas! retry loop)
                for _ in 0..cas_per_worker {
                    let mut old = shared_c.load(Ordering::Relaxed);
                    loop {
                        match shared_c.compare_exchange_weak(
                            old,
                            old + 1,
                            Ordering::AcqRel,
                            Ordering::Relaxed,
                        ) {
                            Ok(_) => break,
                            Err(cur) => old = cur,
                        }
                    }
                }
                // Producer -> consumer async mailbox pair
                let (tx, mut rx) = tokio::sync::mpsc::unbounded_channel::<u64>();
                let child = tokio::spawn(async move {
                    let mut acc = 0u64;
                    for _ in 0..msgs_per_pair {
                        acc += rx.recv().await.expect("channel closed early");
                    }
                    acc
                });
                for _ in 0..msgs_per_pair {
                    tx.send(1).expect("send failed");
                }
                let r = child.await.expect("child join failed");
                assert_eq!(r, msgs_per_pair, "mailbox mismatch");
                r
            }));
        }
        let mut msg_total = 0u64;
        for h in handles {
            msg_total += h.await.expect("worker join failed");
        }
        let final_cas = shared.load(Ordering::Acquire);
        assert_eq!(final_cas, (workers as u64) * cas_per_worker, "cas counter mismatch");
        final_cas + msg_total
    })
}

// ---------------------------------------------------------------------------
// 6. full_load_hybrid_tokio_rayon — Saturates all CPU cores with mixed async + CPU + alloc
// ---------------------------------------------------------------------------

fn bench_full_load_hybrid(
    rt: &tokio::runtime::Runtime,
    pool: &Arc<rayon::ThreadPool>,
    tasks: usize,
    fib_n: i64,
    churn_iters: usize,
) -> u64 {
    rt.block_on(async move {
        let counter = Arc::new(AtomicU64::new(0));
        let mut handles = Vec::with_capacity(tasks);
        for id in 0..tasks {
            let pool_c = Arc::clone(pool);
            let counter_c = Arc::clone(&counter);
            handles.push(tokio::spawn(async move {
                let (tx, rx) = tokio::sync::oneshot::channel::<u64>();
                pool_c.spawn(move || {
                    let f = fib(black_box(fib_n)) as u64;
                    let c = churn_worker(id, churn_iters).to_bits();
                    counter_c.fetch_add(1, Ordering::Relaxed);
                    let _ = tx.send(f ^ c);
                });
                rx.await.expect("rayon oneshot dropped")
            }));
        }
        let mut acc = 0u64;
        for h in handles {
            acc ^= h.await.expect("hybrid join failed");
        }
        assert_eq!(counter.load(Ordering::Acquire), tasks as u64);
        acc
    })
}

// ---------------------------------------------------------------------------
// 7. ht_concurrent_kv_ycsb — 80% Read / 20% Write Sharded Concurrent KV
//    1:1 match with Gambit (gambit concurrent) concurrent-table
// ---------------------------------------------------------------------------

fn measure_ht_kv_ycsb(pool: &rayon::ThreadPool, workers: usize) -> RunSample {
    const KEYSPACE: u64 = 8192;
    const SHARDS: usize = 64;
    const BATCHES_PER_WORKER: usize = 160;
    const BATCH_OPS: usize = 256;

    let shards: Vec<RwLock<HashMap<u64, Arc<(u64, u64, Vec<u64>)>>>> = (0..SHARDS)
        .map(|_| RwLock::new(HashMap::new()))
        .collect();
    for k in 0..KEYSPACE {
        let s = (k as usize) & (SHARDS - 1);
        shards[s]
            .write()
            .unwrap()
            .insert(k, Arc::new((k, 0, vec![k; 8])));
    }

    measure_with_lats(|| {
        pool.install(|| {
            let results: Vec<(u64, Vec<f64>)> = (0..workers)
                .into_par_iter()
                .map(|w| {
                    let mut wlat = Vec::with_capacity(BATCHES_PER_WORKER);
                    let mut seed = ((w as u64).wrapping_mul(1_103_515_245).wrapping_add(12345)) & 0x7fff_ffff;
                    let mut cs = 0u64;
                    for b in 0..BATCHES_PER_WORKER {
                        let bt0 = Instant::now();
                        for o in 0..BATCH_OPS {
                            seed = (seed.wrapping_mul(1_664_525).wrapping_add(1_013_904_223)) & 0x7fff_ffff;
                            let key = seed & (KEYSPACE - 1);
                            let s = (key as usize) & (SHARDS - 1);
                            if ((seed >> 16) % 5) == 0 {
                                let val = Arc::new((key, (b + o) as u64, vec![key; 8]));
                                shards[s].write().unwrap().insert(key, val);
                            } else {
                                let guard = shards[s].read().unwrap();
                                if let Some(v) = guard.get(&key) {
                                    cs = cs.wrapping_add(v.0);
                                }
                            }
                        }
                        wlat.push(bt0.elapsed().as_secs_f64() * 1_000_000.0);
                    }
                    (cs, wlat)
                })
                .collect();
            let mut total_cs = 0u64;
            let mut all_lats = Vec::with_capacity(workers * BATCHES_PER_WORKER);
            for (c, mut l) in results {
                total_cs = total_cs.wrapping_add(c);
                all_lats.append(&mut l);
            }
            (total_cs, (workers * BATCHES_PER_WORKER * BATCH_OPS) as u64, all_lats)
        })
    })
}

// ---------------------------------------------------------------------------
// 8. ht_mpmc_pipeline — Multi-Stage High-Throughput MPMC Pipeline
//    1:1 match with Gambit (gambit concurrent) lf-queue pipeline
// ---------------------------------------------------------------------------

fn measure_ht_mpmc_pipeline(rt: &tokio::runtime::Runtime, workers: usize) -> RunSample {
    let half = (workers / 2).max(1);
    const BATCHES_PER_PROD: usize = 250;
    const BATCH_MSGS: usize = 64;
    let msgs_per_prod = BATCHES_PER_PROD * BATCH_MSGS;
    let total_msgs = (half * msgs_per_prod) as u64;

    measure_with_lats(|| {
        rt.block_on(async move {
            let epoch = Instant::now();
            // Stage 1 -> Stage 2 -> Stage 3 via tokio unbounded channels (sharded per stage lane)
            let mut q1_txs = Vec::with_capacity(half);
            let mut q1_rxs = Vec::with_capacity(half);
            let mut q2_txs = Vec::with_capacity(half);
            let mut q2_rxs = Vec::with_capacity(half);
            for _ in 0..half {
                let (t1, r1) = tokio::sync::mpsc::unbounded_channel::<(u64, f64)>();
                let (t2, r2) = tokio::sync::mpsc::unbounded_channel::<(u64, f64, Vec<u64>)>();
                q1_txs.push(t1);
                q1_rxs.push(r1);
                q2_txs.push(t2);
                q2_rxs.push(r2);
            }

            let mut transformers = Vec::with_capacity(half);
            for (mut rx, tx) in q1_rxs.into_iter().zip(q2_txs.into_iter()) {
                transformers.push(tokio::spawn(async move {
                    for _ in 0..msgs_per_prod {
                        let (id, ts) = rx.recv().await.expect("q1 closed");
                        let _ = tx.send((id + 1, ts, vec![id; 4]));
                    }
                }));
            }

            let mut consumers = Vec::with_capacity(half);
            for mut rx in q2_rxs.into_iter() {
                consumers.push(tokio::spawn(async move {
                    let mut wlat = Vec::with_capacity(BATCHES_PER_PROD);
                    let mut cs = 0u64;
                    let mut in_batch = 0usize;
                    let mut batch_max = 0.0f64;
                    for _ in 0..msgs_per_prod {
                        let (id, ts, _v) = rx.recv().await.expect("q2 closed");
                        let dt = epoch.elapsed().as_secs_f64() * 1_000_000.0 - ts;
                        if dt > batch_max {
                            batch_max = dt;
                        }
                        cs = cs.wrapping_add(id);
                        in_batch += 1;
                        if in_batch == BATCH_MSGS {
                            wlat.push(batch_max);
                            in_batch = 0;
                            batch_max = 0.0;
                        }
                    }
                    (cs, wlat)
                }));
            }

            let mut producers = Vec::with_capacity(half);
            for (i, tx) in q1_txs.into_iter().enumerate() {
                producers.push(tokio::spawn(async move {
                    for b in 0..BATCHES_PER_PROD {
                        let ts = epoch.elapsed().as_secs_f64() * 1_000_000.0;
                        for m in 0..BATCH_MSGS {
                            let id = (i * msgs_per_prod + b * BATCH_MSGS + m) as u64;
                            let _ = tx.send((id, ts));
                        }
                    }
                }));
            }

            for h in producers {
                h.await.unwrap();
            }
            for h in transformers {
                h.await.unwrap();
            }
            let mut total_cs = 0u64;
            let mut all_lats = Vec::with_capacity(half * BATCHES_PER_PROD);
            for h in consumers {
                let (c, mut l) = h.await.unwrap();
                total_cs = total_cs.wrapping_add(c);
                all_lats.append(&mut l);
            }
            (total_cs, total_msgs, all_lats)
        })
    })
}

// ---------------------------------------------------------------------------
// 9. ht_graph_bfs_churn — Large Live Old-Gen Graph Traversal + Dynamic Churn
//    1:1 match with Gambit 32,768-node x 8-edge persistent graph
// ---------------------------------------------------------------------------

struct GraphNode {
    id: u64,
    edges: [usize; 8],
    _payload: Vec<u64>,
}

fn make_graph_node(id: u64, n_nodes: usize) -> Arc<GraphNode> {
    let mut edges = [0usize; 8];
    for e in 0..8 {
        edges[e] = ((id.wrapping_mul(31).wrapping_add((e as u64) * 997).wrapping_add(17)) as usize)
            & (n_nodes - 1);
    }
    Arc::new(GraphNode {
        id,
        edges,
        _payload: vec![id; 8],
    })
}

fn measure_ht_graph_bfs_churn(pool: &rayon::ThreadPool, workers: usize) -> RunSample {
    const N_NODES: usize = 32_768;
    const WAVES_PER_WORKER: usize = 128;
    const NODES_PER_WAVE: usize = 256;

    let graph: Vec<RwLock<Arc<GraphNode>>> = (0..N_NODES)
        .map(|i| RwLock::new(make_graph_node(i as u64, N_NODES)))
        .collect();

    measure_with_lats(|| {
        pool.install(|| {
            let results: Vec<(u64, Vec<f64>)> = (0..workers)
                .into_par_iter()
                .map(|w| {
                    let mut wlat = Vec::with_capacity(WAVES_PER_WORKER);
                    let base = w * (N_NODES / workers.max(1));
                    let mut acc = 0u64;
                    for wv in 0..WAVES_PER_WORKER {
                        let wt0 = Instant::now();
                        for k in 0..NODES_PER_WAVE {
                            let idx = (base + wv * 64 + k) & (N_NODES - 1);
                            let edges = {
                                let g = graph[idx].read().unwrap();
                                g.edges
                            };
                            for &nbr_idx in &edges {
                                let nbr = graph[nbr_idx].read().unwrap();
                                acc = acc.wrapping_add(nbr.id);
                            }
                            if (k & 7) == 0 {
                                let new_node = make_graph_node((idx + wv) as u64, N_NODES);
                                *graph[idx].write().unwrap() = new_node;
                            }
                        }
                        wlat.push(wt0.elapsed().as_secs_f64() * 1_000_000.0);
                    }
                    (acc, wlat)
                })
                .collect();
            let mut total_cs = 0u64;
            let mut all_lats = Vec::with_capacity(workers * WAVES_PER_WORKER);
            for (c, mut l) in results {
                total_cs = total_cs.wrapping_add(c);
                all_lats.append(&mut l);
            }
            (
                total_cs,
                (workers * WAVES_PER_WORKER * NODES_PER_WAVE * 8) as u64,
                all_lats,
            )
        })
    })
}

// ---------------------------------------------------------------------------
// 10. ht_workstealing_dag — Irregular Skewed Task DAG Work-Stealing
//     1:1 match with Gambit Chase-Lev ws-deque bursty wave work-stealing
// ---------------------------------------------------------------------------

#[inline(never)]
fn dag_task_work(id: u64) -> u64 {
    let n = 8 + ((id & 31) as usize);
    let v = black_box(vec![id; n]);
    let mut acc = 0u64;
    for &x in &v {
        acc = acc.wrapping_add(x);
    }
    acc
}

fn measure_ht_workstealing_dag(pool: &rayon::ThreadPool, _workers: usize) -> RunSample {
    const WAVES: usize = 128;
    const TASKS_PER_WAVE: usize = 512;

    measure_with_lats(|| {
        pool.install(|| {
            let mut wlat = Vec::with_capacity(WAVES);
            let mut total_cs = 0u64;
            for wv in 0..WAVES {
                let wt0 = Instant::now();
                let wave_sum: u64 = (0..TASKS_PER_WAVE)
                    .into_par_iter()
                    .map(|k| dag_task_work((wv * TASKS_PER_WAVE + k) as u64))
                    .reduce(|| 0u64, |a, b| a.wrapping_add(b));
                total_cs = total_cs.wrapping_add(wave_sum);
                wlat.push(wt0.elapsed().as_secs_f64() * 1_000_000.0);
            }
            (total_cs, (WAVES * TASKS_PER_WAVE) as u64, wlat)
        })
    })
}

// ---------------------------------------------------------------------------
// CLI & Runner
// ---------------------------------------------------------------------------

struct Args {
    threads: Vec<usize>,
    workers: usize,
    repeats: usize,
    scale_workers_to_threads: bool,
    full_load: bool,
    filter: Option<String>,
    json_out: Option<String>,
}

fn parse_args() -> Args {
    let ncpu = std::thread::available_parallelism()
        .map(|n| n.get())
        .unwrap_or(8);
    let mut threads: Vec<usize> = vec![1, 2, 4, 6, 8, ncpu]
        .into_iter()
        .filter(|&t| t <= ncpu)
        .collect();
    threads.sort_unstable();
    threads.dedup();

    let mut workers = 8usize;
    let mut repeats = 3usize;
    let mut scale_workers_to_threads = false;
    let mut full_load = true;
    let mut filter = None;
    let mut json_out = None;

    let mut it = std::env::args().skip(1);
    while let Some(arg) = it.next() {
        match arg.as_str() {
            "--threads" => {
                let v = it.next().expect("--threads requires value");
                threads = v
                    .split(',')
                    .filter(|s| !s.is_empty())
                    .map(|s| s.trim().trim_start_matches('p').parse::<usize>().expect("invalid thread count"))
                    .collect();
            }
            "--workers" => {
                workers = it.next().expect("--workers requires value").parse().expect("invalid --workers");
            }
            "--repeats" => {
                repeats = it.next().expect("--repeats requires value").parse().expect("invalid --repeats");
            }
            "--match-workers-to-max-threads" => {
                scale_workers_to_threads = true;
            }
            "--no-full-load" => {
                full_load = false;
            }
            "--filter" => {
                filter = Some(it.next().expect("--filter requires value"));
            }
            "--json-out" => {
                json_out = Some(it.next().expect("--json-out requires value"));
            }
            "--help" | "-h" => {
                eprintln!(
                    "Usage: rust-smp-bench [--threads 1,2,4,6,8,12] [--workers 8] [--repeats 3] [--match-workers-to-max-threads] [--no-full-load] [--json-out PATH]"
                );
                std::process::exit(0);
            }
            other => {
                eprintln!("Unknown argument: {other}");
                std::process::exit(2);
            }
        }
    }
    if scale_workers_to_threads {
        if let Some(&max_t) = threads.iter().max() {
            workers = max_t;
        }
    }
    Args {
        threads,
        workers,
        repeats,
        scale_workers_to_threads,
        full_load,
        filter,
        json_out,
    }
}

// ---------------------------------------------------------------------------
// 11. ht_effect_pingpong — 1:1 Tokio bounded-channel ping-pong vs (gambit fiber)
// ---------------------------------------------------------------------------

fn measure_ht_effect_pingpong(rt: &tokio::runtime::Runtime, workers: usize) -> RunSample {
    const BATCHES_PER_PAIR: usize = 150;
    const ROUNDS_PER_BATCH: usize = 100;
    let pairs = workers.max(1);

    measure_with_lats(|| {
        rt.block_on(async move {
            let mut handles = Vec::with_capacity(pairs);
            for p in 0..pairs {
                handles.push(tokio::spawn(async move {
                    let (tx1, mut rx1) = tokio::sync::mpsc::channel::<u64>(16);
                    let (tx2, mut rx2) = tokio::sync::mpsc::channel::<u64>(16);
                    let total_rounds = BATCHES_PER_PAIR * ROUNDS_PER_BATCH;
                    let responder = tokio::spawn(async move {
                        for _ in 0..total_rounds {
                            if let Some(v) = rx1.recv().await {
                                let _ = tx2.send(v.wrapping_add(1)).await;
                            }
                        }
                    });
                    let mut lats = Vec::with_capacity(BATCHES_PER_PAIR);
                    let mut acc = 0u64;
                    for b in 0..BATCHES_PER_PAIR {
                        let bt0 = Instant::now();
                        for r in 0..ROUNDS_PER_BATCH {
                            let val = (p as u64) + (b as u64) * 1000 + (r as u64);
                            let _ = tx1.send(val).await;
                            if let Some(reply) = rx2.recv().await {
                                acc = acc.wrapping_add(reply);
                            }
                        }
                        lats.push(bt0.elapsed().as_secs_f64() * 1_000_000.0);
                    }
                    let _ = responder.await;
                    (acc, lats)
                }));
            }
            let mut total_acc = 0u64;
            let mut all_lats = Vec::with_capacity(pairs * BATCHES_PER_PAIR);
            for h in handles {
                let (a, mut l) = h.await.expect("pingpong join failed");
                total_acc = total_acc.wrapping_add(a);
                all_lats.append(&mut l);
            }
            let total_ops = (pairs * BATCHES_PER_PAIR * ROUNDS_PER_BATCH) as u64;
            (total_acc, total_ops, all_lats)
        })
    })
}

// ---------------------------------------------------------------------------
// 12. ht_generator_stream — 1:1 Tokio async producer/consumer stream vs (gambit fiber)
// ---------------------------------------------------------------------------

fn measure_ht_generator_stream(rt: &tokio::runtime::Runtime, workers: usize) -> RunSample {
    const BATCHES_PER_LANE: usize = 150;
    const ITEMS_PER_BATCH: usize = 200;
    let lanes = workers.max(1);

    measure_with_lats(|| {
        rt.block_on(async move {
            let mut handles = Vec::with_capacity(lanes);
            for lane in 0..lanes {
                handles.push(tokio::spawn(async move {
                    let (tx, mut rx) = tokio::sync::mpsc::channel::<u64>(32);
                    let total_items = BATCHES_PER_LANE * ITEMS_PER_BATCH;
                    let prod = tokio::spawn(async move {
                        for i in 0..total_items {
                            let _ = tx.send((lane as u64).wrapping_add(i as u64)).await;
                        }
                    });
                    let mut lats = Vec::with_capacity(BATCHES_PER_LANE);
                    let mut acc = 0u64;
                    for _ in 0..BATCHES_PER_LANE {
                        let bt0 = Instant::now();
                        for _ in 0..ITEMS_PER_BATCH {
                            if let Some(v) = rx.recv().await {
                                acc = acc.wrapping_add(v);
                            }
                        }
                        lats.push(bt0.elapsed().as_secs_f64() * 1_000_000.0);
                    }
                    let _ = prod.await;
                    (acc, lats)
                }));
            }
            let mut total_acc = 0u64;
            let mut all_lats = Vec::with_capacity(lanes * BATCHES_PER_LANE);
            for h in handles {
                let (a, mut l) = h.await.expect("stream join failed");
                total_acc = total_acc.wrapping_add(a);
                all_lats.append(&mut l);
            }
            let total_ops = (lanes * BATCHES_PER_LANE * ITEMS_PER_BATCH) as u64;
            (total_acc, total_ops, all_lats)
        })
    })
}

// ---------------------------------------------------------------------------
// 13. ht_fiber_fanout_100k — 100,000 structured tasks (100 nurseries x 1000)
// ---------------------------------------------------------------------------

fn measure_ht_fiber_fanout_100k(rt: &tokio::runtime::Runtime) -> RunSample {
    const NURSERIES: usize = 100;
    const PER_NURSERY: usize = 1000;

    measure_with_lats(|| {
        rt.block_on(async move {
            let completed = Arc::new(AtomicU64::new(0));
            let mut lats = Vec::with_capacity(NURSERIES);
            for _ in 0..NURSERIES {
                let bt0 = Instant::now();
                let mut hs = Vec::with_capacity(PER_NURSERY);
                for _ in 0..PER_NURSERY {
                    let c = Arc::clone(&completed);
                    hs.push(tokio::spawn(async move {
                        tokio::task::yield_now().await;
                        c.fetch_add(1, Ordering::Relaxed);
                    }));
                }
                for h in hs {
                    h.await.expect("fanout join failed");
                }
                lats.push(bt0.elapsed().as_secs_f64() * 1_000_000.0);
            }
            let tot = completed.load(Ordering::Acquire);
            assert_eq!(tot, (NURSERIES * PER_NURSERY) as u64);
            (tot, tot, lats)
        })
    })
}

// ---------------------------------------------------------------------------
// 14. ht_select_4ch_fanin — 12 lanes x 100 rounds x 4-arm tokio::select! (64 items/round)
// ---------------------------------------------------------------------------

fn measure_ht_select_4ch_fanin(rt: &tokio::runtime::Runtime, workers: usize) -> RunSample {
    const ROUNDS_PER_LANE: usize = 100;
    const PER_CH: usize = 16;
    let lanes = workers.max(1);

    measure_with_lats(|| {
        rt.block_on(async move {
            let mut handles = Vec::with_capacity(lanes);
            for lane in 0..lanes {
                handles.push(tokio::spawn(async move {
                    let mut lats = Vec::with_capacity(ROUNDS_PER_LANE);
                    let mut acc = 0u64;
                    for _ in 0..ROUNDS_PER_LANE {
                        let bt0 = Instant::now();
                        let (tx0, mut rx0) = tokio::sync::mpsc::channel::<u64>(16);
                        let (tx1, mut rx1) = tokio::sync::mpsc::channel::<u64>(16);
                        let (tx2, mut rx2) = tokio::sync::mpsc::channel::<u64>(16);
                        let (tx3, mut rx3) = tokio::sync::mpsc::channel::<u64>(16);
                        let p0 = tokio::spawn(async move { for i in 0..PER_CH { let _ = tx0.send(i as u64).await; } });
                        let p1 = tokio::spawn(async move { for i in 0..PER_CH { let _ = tx1.send(i as u64).await; } });
                        let p2 = tokio::spawn(async move { for i in 0..PER_CH { let _ = tx2.send(i as u64).await; } });
                        let p3 = tokio::spawn(async move { for i in 0..PER_CH { let _ = tx3.send(i as u64).await; } });
                        let mut got = 0usize;
                        let target = PER_CH * 4;
                        while got < target {
                            tokio::select! {
                                Some(v) = rx0.recv() => { acc = acc.wrapping_add(v + lane as u64); got += 1; }
                                Some(v) = rx1.recv() => { acc = acc.wrapping_add(v + lane as u64); got += 1; }
                                Some(v) = rx2.recv() => { acc = acc.wrapping_add(v + lane as u64); got += 1; }
                                Some(v) = rx3.recv() => { acc = acc.wrapping_add(v + lane as u64); got += 1; }
                            }
                        }
                        let _ = tokio::join!(p0, p1, p2, p3);
                        lats.push(bt0.elapsed().as_secs_f64() * 1_000_000.0);
                    }
                    (acc, lats)
                }));
            }
            let mut total_acc = 0u64;
            let mut all_lats = Vec::with_capacity(lanes * ROUNDS_PER_LANE);
            for h in handles {
                let (a, mut l) = h.await.expect("select fanin join failed");
                total_acc = total_acc.wrapping_add(a);
                all_lats.append(&mut l);
            }
            let total_ops = (lanes * ROUNDS_PER_LANE * PER_CH * 4) as u64;
            (total_acc, total_ops, all_lats)
        })
    })
}

// ---------------------------------------------------------------------------
// 15. ht_async_tcp_echo — 32 concurrent loopback TCP connections x 500 64B RPCs
// ---------------------------------------------------------------------------

fn measure_ht_async_tcp_echo(rt: &tokio::runtime::Runtime) -> RunSample {
    use tokio::io::{AsyncReadExt, AsyncWriteExt};
    use tokio::net::{TcpListener, TcpStream};

    const CONNS: usize = 32;
    const RPCS_PER_CONN: usize = 500;
    const MSG_LEN: usize = 64;

    measure_with_lats(|| {
        rt.block_on(async move {
            let listener = TcpListener::bind("127.0.0.1:0").await.expect("tcp bind");
            let addr = listener.local_addr().expect("local_addr");

            let srv = tokio::spawn(async move {
                let mut srv_hs = Vec::with_capacity(CONNS);
                for _ in 0..CONNS {
                    let (mut sock, _) = listener.accept().await.expect("accept");
                    let _ = sock.set_nodelay(true);
                    srv_hs.push(tokio::spawn(async move {
                        let mut buf = [0u8; MSG_LEN];
                        loop {
                            if sock.read_exact(&mut buf).await.is_err() {
                                break;
                            }
                            if sock.write_all(&buf).await.is_err() {
                                break;
                            }
                        }
                    }));
                }
                for h in srv_hs {
                    let _ = h.await;
                }
            });

            let mut cli_hs = Vec::with_capacity(CONNS);
            for cid in 0..CONNS {
                cli_hs.push(tokio::spawn(async move {
                    let mut sock = TcpStream::connect(addr).await.expect("connect");
                    let _ = sock.set_nodelay(true);
                    let mut tx = [0u8; MSG_LEN];
                    let mut rx = [0u8; MSG_LEN];
                    for i in 0..MSG_LEN {
                        tx[i] = ((cid + i) & 0xff) as u8;
                    }
                    let mut lats = Vec::with_capacity(RPCS_PER_CONN);
                    let mut acc = 0u64;
                    for r in 0..RPCS_PER_CONN {
                        tx[0] = (r & 0xff) as u8;
                        let t0 = Instant::now();
                        sock.write_all(&tx).await.expect("write_all");
                        sock.read_exact(&mut rx).await.expect("read_exact");
                        lats.push(t0.elapsed().as_secs_f64() * 1_000_000.0);
                        acc = acc.wrapping_add(rx[0] as u64);
                    }
                    (acc, lats)
                }));
            }

            let mut total_acc = 0u64;
            let mut all_lats = Vec::with_capacity(CONNS * RPCS_PER_CONN);
            for h in cli_hs {
                let (a, mut l) = h.await.expect("tcp echo client join");
                total_acc = total_acc.wrapping_add(a);
                all_lats.append(&mut l);
            }
            let _ = srv.await;
            let total_ops = (CONNS * RPCS_PER_CONN) as u64;
            (total_acc, total_ops, all_lats)
        })
    })
}

// ---------------------------------------------------------------------------
// 16. ht_async_tcp_stream — 8 concurrent loopback TCP streams x 2 MiB (16 KiB chunks)
// ---------------------------------------------------------------------------

fn measure_ht_async_tcp_stream(rt: &tokio::runtime::Runtime) -> RunSample {
    use tokio::io::{AsyncReadExt, AsyncWriteExt};
    use tokio::net::{TcpListener, TcpStream};

    const STREAMS: usize = 8;
    const CHUNK_LEN: usize = 16384;
    const CHUNKS_PER_STREAM: usize = 128; // 2 MiB per stream, 16 MiB total
    const BYTES_PER_STREAM: usize = CHUNK_LEN * CHUNKS_PER_STREAM;

    measure_with_lats(|| {
        rt.block_on(async move {
            let listener = TcpListener::bind("127.0.0.1:0").await.expect("tcp stream bind");
            let addr = listener.local_addr().expect("local_addr");

            let srv = tokio::spawn(async move {
                let mut srv_hs = Vec::with_capacity(STREAMS);
                for _ in 0..STREAMS {
                    let (mut sock, _) = listener.accept().await.expect("accept");
                    let _ = sock.set_nodelay(true);
                    srv_hs.push(tokio::spawn(async move {
                        let mut buf = vec![0u8; CHUNK_LEN];
                        let mut got = 0usize;
                        while got < BYTES_PER_STREAM {
                            let n = sock.read(&mut buf).await.expect("read");
                            if n == 0 {
                                break;
                            }
                            got += n;
                        }
                        got as u64
                    }));
                }
                let mut sum = 0u64;
                for h in srv_hs {
                    sum += h.await.expect("srv stream join");
                }
                sum
            });

            let mut cli_hs = Vec::with_capacity(STREAMS);
            for sid in 0..STREAMS {
                cli_hs.push(tokio::spawn(async move {
                    let mut sock = TcpStream::connect(addr).await.expect("connect");
                    let _ = sock.set_nodelay(true);
                    let chunk = vec![(sid as u8).wrapping_add(1); CHUNK_LEN];
                    let t0 = Instant::now();
                    for _ in 0..CHUNKS_PER_STREAM {
                        sock.write_all(&chunk).await.expect("write_all");
                    }
                    let _ = sock.shutdown().await;
                    t0.elapsed().as_secs_f64() * 1_000_000.0
                }));
            }

            let mut lats = Vec::with_capacity(STREAMS);
            for h in cli_hs {
                lats.push(h.await.expect("cli stream join"));
            }
            let total_bytes = srv.await.expect("srv join");
            assert_eq!(total_bytes, (STREAMS * BYTES_PER_STREAM) as u64);
            (total_bytes, total_bytes, lats)
        })
    })
}

// ---------------------------------------------------------------------------
// 16b. ht_async_pipe_pingpong — W concurrent OS pipe pairs x 1000 64B round-trips
// ---------------------------------------------------------------------------

fn measure_ht_async_pipe_pingpong(rt: &tokio::runtime::Runtime, workers: usize) -> RunSample {
    use tokio::io::{AsyncReadExt, AsyncWriteExt};
    use tokio::net::unix::pipe;

    const ROUNDS: usize = 1000;
    const MSG_LEN: usize = 64;
    let lanes = workers.max(1);

    measure_with_lats(|| {
        rt.block_on(async move {
            let mut hs = Vec::with_capacity(lanes);
            for lane in 0..lanes {
                hs.push(tokio::spawn(async move {
                    let (mut tx1, mut rx1) = pipe::pipe().expect("pipe1");
                    let (mut tx2, mut rx2) = pipe::pipe().expect("pipe2");
                    let resp = tokio::spawn(async move {
                        let mut buf = [0u8; MSG_LEN];
                        for _ in 0..ROUNDS {
                            rx1.read_exact(&mut buf).await.expect("pipe rx1");
                            buf[0] = buf[0].wrapping_add(1);
                            tx2.write_all(&buf).await.expect("pipe tx2");
                        }
                    });
                    let mut tx = [0u8; MSG_LEN];
                    let mut rx = [0u8; MSG_LEN];
                    for i in 0..MSG_LEN {
                        tx[i] = ((lane + i) & 0xff) as u8;
                    }
                    let mut lats = Vec::with_capacity(ROUNDS);
                    let mut acc = 0u64;
                    for r in 0..ROUNDS {
                        tx[0] = (r & 0xff) as u8;
                        let t0 = Instant::now();
                        tx1.write_all(&tx).await.expect("pipe tx1");
                        rx2.read_exact(&mut rx).await.expect("pipe rx2");
                        lats.push(t0.elapsed().as_secs_f64() * 1_000_000.0);
                        acc = acc.wrapping_add(rx[0] as u64);
                    }
                    let _ = resp.await;
                    (acc, lats)
                }));
            }
            let mut total_acc = 0u64;
            let mut all_lats = Vec::with_capacity(lanes * ROUNDS);
            for h in hs {
                let (a, mut l) = h.await.expect("pipe lane join");
                total_acc = total_acc.wrapping_add(a);
                all_lats.append(&mut l);
            }
            let total_ops = (lanes * ROUNDS) as u64;
            (total_acc, total_ops, all_lats)
        })
    })
}

// ---------------------------------------------------------------------------
// 16c. ht_async_tcp_fanout_128 — 128 concurrent loopback TCP conns x 100 256B RPCs
// ---------------------------------------------------------------------------

fn measure_ht_async_tcp_fanout_128(rt: &tokio::runtime::Runtime) -> RunSample {
    use tokio::io::{AsyncReadExt, AsyncWriteExt};
    use tokio::net::{TcpListener, TcpStream};

    const CONNS: usize = 128;
    const RPCS_PER_CONN: usize = 100;
    const MSG_LEN: usize = 256;

    measure_with_lats(|| {
        rt.block_on(async move {
            let listener = TcpListener::bind("127.0.0.1:0").await.expect("fanout bind");
            let addr = listener.local_addr().expect("fanout addr");

            let srv = tokio::spawn(async move {
                let mut srv_hs = Vec::with_capacity(CONNS);
                for _ in 0..CONNS {
                    let (mut sock, _) = listener.accept().await.expect("fanout accept");
                    let _ = sock.set_nodelay(true);
                    srv_hs.push(tokio::spawn(async move {
                        let mut buf = [0u8; MSG_LEN];
                        loop {
                            if sock.read_exact(&mut buf).await.is_err() {
                                break;
                            }
                            if sock.write_all(&buf).await.is_err() {
                                break;
                            }
                        }
                    }));
                }
                for h in srv_hs {
                    let _ = h.await;
                }
            });

            let mut cli_hs = Vec::with_capacity(CONNS);
            for cid in 0..CONNS {
                cli_hs.push(tokio::spawn(async move {
                    let mut sock = TcpStream::connect(addr).await.expect("fanout connect");
                    let _ = sock.set_nodelay(true);
                    let mut tx = [0u8; MSG_LEN];
                    let mut rx = [0u8; MSG_LEN];
                    for i in 0..MSG_LEN {
                        tx[i] = ((cid + i) & 0xff) as u8;
                    }
                    let mut lats = Vec::with_capacity(RPCS_PER_CONN);
                    let mut acc = 0u64;
                    for r in 0..RPCS_PER_CONN {
                        tx[0] = (r & 0xff) as u8;
                        let t0 = Instant::now();
                        sock.write_all(&tx).await.expect("fanout write_all");
                        sock.read_exact(&mut rx).await.expect("fanout read_exact");
                        lats.push(t0.elapsed().as_secs_f64() * 1_000_000.0);
                        acc = acc.wrapping_add(rx[0] as u64);
                    }
                    (acc, lats)
                }));
            }

            let mut total_acc = 0u64;
            let mut all_lats = Vec::with_capacity(CONNS * RPCS_PER_CONN);
            for h in cli_hs {
                let (a, mut l) = h.await.expect("fanout cli join");
                total_acc = total_acc.wrapping_add(a);
                all_lats.append(&mut l);
            }
            let _ = srv.await;
            let total_ops = (CONNS * RPCS_PER_CONN) as u64;
            (total_acc, total_ops, all_lats)
        })
    })
}

// ---------------------------------------------------------------------------
// 16d. ht_async_tcp_select_mux — 8 lanes x 4-socket tokio::select! multiplexing
// ---------------------------------------------------------------------------

fn measure_ht_async_tcp_select_mux(rt: &tokio::runtime::Runtime) -> RunSample {
    use tokio::io::{AsyncReadExt, AsyncWriteExt};
    use tokio::net::{TcpListener, TcpStream};

    const LANES: usize = 8;
    const MSGS_PER_SOCK: usize = 50;
    const MSG_LEN: usize = 64;
    const TARGET_BYTES_PER_LANE: usize = 4 * MSGS_PER_SOCK * MSG_LEN;

    measure_with_lats(|| {
        rt.block_on(async move {
            let mut lane_hs = Vec::with_capacity(LANES);
            for lane in 0..LANES {
                lane_hs.push(tokio::spawn(async move {
                    let listener = TcpListener::bind("127.0.0.1:0").await.expect("mux bind");
                    let addr = listener.local_addr().expect("mux addr");

                    let mut senders = Vec::with_capacity(4);
                    for sidx in 0..4 {
                        senders.push(tokio::spawn(async move {
                            let mut sock = TcpStream::connect(addr).await.expect("mux connect");
                            let _ = sock.set_nodelay(true);
                            let mut msg = [0u8; MSG_LEN];
                            for i in 0..MSG_LEN {
                                msg[i] = ((lane + sidx + i) & 0xff) as u8;
                            }
                            for m in 0..MSGS_PER_SOCK {
                                msg[0] = (m & 0xff) as u8;
                                sock.write_all(&msg).await.expect("mux write");
                                tokio::task::yield_now().await;
                            }
                            let _ = sock.shutdown().await;
                        }));
                    }

                    let (mut s0, _) = listener.accept().await.expect("acc0");
                    let (mut s1, _) = listener.accept().await.expect("acc1");
                    let (mut s2, _) = listener.accept().await.expect("acc2");
                    let (mut s3, _) = listener.accept().await.expect("acc3");
                    let _ = s0.set_nodelay(true);
                    let _ = s1.set_nodelay(true);
                    let _ = s2.set_nodelay(true);
                    let _ = s3.set_nodelay(true);

                    let mut b0 = [0u8; 4096];
                    let mut b1 = [0u8; 4096];
                    let mut b2 = [0u8; 4096];
                    let mut b3 = [0u8; 4096];
                    let (mut d0, mut d1, mut d2, mut d3) = (false, false, false, false);
                    let mut got = 0usize;
                    let mut acc = 0u64;
                    let t0 = Instant::now();
                    while got < TARGET_BYTES_PER_LANE {
                        tokio::select! {
                            Ok(n) = s0.read(&mut b0), if !d0 => {
                                if n == 0 { d0 = true; } else { got += n; acc = acc.wrapping_add(b0[0] as u64); }
                            }
                            Ok(n) = s1.read(&mut b1), if !d1 => {
                                if n == 0 { d1 = true; } else { got += n; acc = acc.wrapping_add(b1[0] as u64); }
                            }
                            Ok(n) = s2.read(&mut b2), if !d2 => {
                                if n == 0 { d2 = true; } else { got += n; acc = acc.wrapping_add(b2[0] as u64); }
                            }
                            Ok(n) = s3.read(&mut b3), if !d3 => {
                                if n == 0 { d3 = true; } else { got += n; acc = acc.wrapping_add(b3[0] as u64); }
                            }
                            else => break,
                        }
                    }
                    let lat = t0.elapsed().as_secs_f64() * 1_000_000.0;
                    for sh in senders {
                        let _ = sh.await;
                    }
                    assert_eq!(got, TARGET_BYTES_PER_LANE);
                    (acc, lat)
                }));
            }
            let mut total_acc = 0u64;
            let mut lats = Vec::with_capacity(LANES);
            for h in lane_hs {
                let (a, l) = h.await.expect("mux lane join");
                total_acc = total_acc.wrapping_add(a);
                lats.push(l);
            }
            let total_ops = (LANES * 4 * MSGS_PER_SOCK) as u64;
            (total_acc, total_ops, lats)
        })
    })
}

// ---------------------------------------------------------------------------
// 16b. ht_async_udp_echo — W lanes x 500 x 64B UDP recv_from/send_to echo
//      1:1 match with Gambit fiber-udp-bind / recv-from! / send-to!
// ---------------------------------------------------------------------------

fn measure_ht_async_udp_echo(rt: &tokio::runtime::Runtime, workers: usize) -> RunSample {
    let lanes = workers.max(1);
    const ROUNDS: usize = 500;
    const MSG_LEN: usize = 64;

    measure_with_lats(|| {
        rt.block_on(async move {
            let mut lane_hs = Vec::with_capacity(lanes);
            for lane in 0..lanes {
                lane_hs.push(tokio::spawn(async move {
                    let srv = tokio::net::UdpSocket::bind("127.0.0.1:0")
                        .await
                        .expect("udp bind srv");
                    let sport = srv.local_addr().expect("udp local_addr");
                    let cli = tokio::net::UdpSocket::bind("127.0.0.1:0")
                        .await
                        .expect("udp bind cli");

                    let responder = tokio::spawn(async move {
                        let mut buf = [0u8; MSG_LEN];
                        for _ in 0..ROUNDS {
                            let (n, peer) = srv.recv_from(&mut buf).await.expect("udp srv recv");
                            buf[0] = buf[0].wrapping_add(1);
                            srv.send_to(&buf[..n], peer).await.expect("udp srv send");
                        }
                    });

                    let mut tx = [0u8; MSG_LEN];
                    let mut rx = [0u8; MSG_LEN];
                    for (i, b) in tx.iter_mut().enumerate() {
                        *b = ((lane + i) & 255) as u8;
                    }
                    let mut lats = Vec::with_capacity(ROUNDS);
                    let mut acc = 0u64;
                    for r in 0..ROUNDS {
                        tx[0] = (r & 255) as u8;
                        let rt0 = Instant::now();
                        cli.send_to(&tx, sport).await.expect("udp cli send");
                        let (n, _peer) = cli.recv_from(&mut rx).await.expect("udp cli recv");
                        lats.push(rt0.elapsed().as_secs_f64() * 1_000_000.0);
                        acc = acc.wrapping_add(rx[0] as u64 + n as u64);
                    }
                    responder.await.expect("udp responder join");
                    (acc, lats)
                }));
            }
            let mut total_acc = 0u64;
            let mut all_lats = Vec::with_capacity(lanes * ROUNDS);
            for h in lane_hs {
                let (a, mut l) = h.await.expect("udp lane join");
                total_acc = total_acc.wrapping_add(a);
                all_lats.append(&mut l);
            }
            let total_ops = (lanes * ROUNDS) as u64;
            (total_acc, total_ops, all_lats)
        })
    })
}

// ---------------------------------------------------------------------------
// 16c. ht_async_unix_echo — 32 concurrent Unix Domain Socket conns x 500 64B RPCs
//      1:1 match with Gambit fiber-unix-listen / accept! / connect!
// ---------------------------------------------------------------------------

fn measure_ht_async_unix_echo(rt: &tokio::runtime::Runtime) -> RunSample {
    use tokio::io::{AsyncReadExt, AsyncWriteExt};
    const CONNS: usize = 32;
    const RPCS: usize = 500;
    const MSG_LEN: usize = 64;

    measure_with_lats(|| {
        rt.block_on(async move {
            let pid = std::process::id();
            let nanos = std::time::SystemTime::now()
                .duration_since(std::time::UNIX_EPOCH)
                .unwrap()
                .subsec_nanos();
            let path = format!("/tmp/rust-bench-unix-{pid}-{nanos}.sock");
            let _ = std::fs::remove_file(&path);
            let listener = tokio::net::UnixListener::bind(&path).expect("unix bind");

            let srv = tokio::spawn(async move {
                let mut hs = Vec::with_capacity(CONNS);
                for _ in 0..CONNS {
                    let (mut sock, _) = listener.accept().await.expect("unix accept");
                    hs.push(tokio::spawn(async move {
                        let mut buf = [0u8; MSG_LEN];
                        loop {
                            match sock.read_exact(&mut buf).await {
                                Ok(_) => {
                                    if sock.write_all(&buf).await.is_err() {
                                        break;
                                    }
                                }
                                Err(_) => break,
                            }
                        }
                    }));
                }
                for h in hs {
                    let _ = h.await;
                }
            });

            let mut clients = Vec::with_capacity(CONNS);
            for cid in 0..CONNS {
                let p = path.clone();
                clients.push(tokio::spawn(async move {
                    let mut sock = tokio::net::UnixStream::connect(&p).await.expect("unix connect");
                    let mut tx = [0u8; MSG_LEN];
                    let mut rx = [0u8; MSG_LEN];
                    for (i, b) in tx.iter_mut().enumerate() {
                        *b = ((cid + i) & 255) as u8;
                    }
                    let mut lats = Vec::with_capacity(RPCS);
                    let mut acc = 0u64;
                    for r in 0..RPCS {
                        tx[0] = (r & 255) as u8;
                        let rt0 = Instant::now();
                        sock.write_all(&tx).await.expect("unix write");
                        sock.read_exact(&mut rx).await.expect("unix read");
                        lats.push(rt0.elapsed().as_secs_f64() * 1_000_000.0);
                        acc = acc.wrapping_add(rx[0] as u64);
                    }
                    (acc, lats)
                }));
            }

            let mut total_acc = 0u64;
            let mut all_lats = Vec::with_capacity(CONNS * RPCS);
            for c in clients {
                let (a, mut l) = c.await.expect("unix client join");
                total_acc = total_acc.wrapping_add(a);
                all_lats.append(&mut l);
            }
            let _ = srv.await;
            let _ = std::fs::remove_file(&path);
            let total_ops = (CONNS * RPCS) as u64;
            (total_acc, total_ops, all_lats)
        })
    })
}

// ---------------------------------------------------------------------------
// 17. ht_spawn_blocking_4k — 64 batches x 64 tokio::task::spawn_blocking jobs
// ---------------------------------------------------------------------------

fn measure_ht_spawn_blocking_4k(rt: &tokio::runtime::Runtime) -> RunSample {
    const BATCHES: usize = 64;
    const PER_BATCH: usize = 64;

    measure_with_lats(|| {
        rt.block_on(async move {
            let mut lats = Vec::with_capacity(BATCHES);
            let mut acc = 0u64;
            for b in 0..BATCHES {
                let bt0 = Instant::now();
                let mut hs = Vec::with_capacity(PER_BATCH);
                for i in 0..PER_BATCH {
                    let x = (b * PER_BATCH + i) as u64;
                    hs.push(tokio::task::spawn_blocking(move || x.wrapping_mul(3).wrapping_add(1)));
                }
                for h in hs {
                    acc = acc.wrapping_add(h.await.expect("spawn_blocking join"));
                }
                lats.push(bt0.elapsed().as_secs_f64() * 1_000_000.0);
            }
            let total_ops = (BATCHES * PER_BATCH) as u64;
            (acc, total_ops, lats)
        })
    })
}

// ---------------------------------------------------------------------------
// 18. ht_sem_fast — W tasks x 200,000 uncontended Semaphore try_acquire + release
// ---------------------------------------------------------------------------

fn measure_ht_sem_fast(rt: &tokio::runtime::Runtime, workers: usize) -> RunSample {
    const BATCHES: usize = 20;
    const PER_BATCH: usize = 10_000;
    let lanes = workers.max(1);

    measure_with_lats(|| {
        rt.block_on(async move {
            let mut hs = Vec::with_capacity(lanes);
            for _ in 0..lanes {
                hs.push(tokio::spawn(async move {
                    let sem = tokio::sync::Semaphore::new(1);
                    let mut lats = Vec::with_capacity(BATCHES);
                    let mut acc = 0u64;
                    for _ in 0..BATCHES {
                        let bt0 = Instant::now();
                        for _ in 0..PER_BATCH {
                            let p = sem.try_acquire().expect("try_acquire");
                            acc = acc.wrapping_add(1);
                            drop(p);
                        }
                        lats.push(bt0.elapsed().as_secs_f64() * 1_000_000.0);
                    }
                    (acc, lats)
                }));
            }
            let mut total_acc = 0u64;
            let mut all_lats = Vec::with_capacity(lanes * BATCHES);
            for h in hs {
                let (a, mut l) = h.await.expect("sem join");
                total_acc = total_acc.wrapping_add(a);
                all_lats.append(&mut l);
            }
            let total_ops = (lanes * BATCHES * PER_BATCH) as u64;
            (total_acc, total_ops, all_lats)
        })
    })
}

// ---------------------------------------------------------------------------
// 19. ht_abort_cancel_sleep — 500 rounds of task_local! + sleep(10s) + abort()
// ---------------------------------------------------------------------------

tokio::task_local! {
    static REQ_ID: u64;
}

fn measure_ht_abort_cancel_sleep(rt: &tokio::runtime::Runtime) -> RunSample {
    const ROUNDS: usize = 500;

    measure_with_lats(|| {
        rt.block_on(async move {
            let mut lats = Vec::with_capacity(ROUNDS);
            let mut acc = 0u64;
            for r in 0..ROUNDS {
                let (tx, rx) = tokio::sync::oneshot::channel::<u64>();
                let handle = tokio::spawn(REQ_ID.scope(r as u64, async move {
                    let id = REQ_ID.with(|v| *v);
                    let _ = tx.send(id);
                    tokio::time::sleep(std::time::Duration::from_secs(10)).await;
                }));
                let got_id = rx.await.expect("started");
                let t0 = Instant::now();
                handle.abort();
                let _ = handle.await;
                lats.push(t0.elapsed().as_secs_f64() * 1_000_000.0);
                acc = acc.wrapping_add(got_id);
            }
            (acc, ROUNDS as u64, lats)
        })
    })
}

fn main() {
    let args = parse_args();
    let ncpu = std::thread::available_parallelism()
        .map(|n| n.get())
        .unwrap_or(8);

    // Silence unused helper warning
    let _ = (bench_par_live_heap as fn(&rayon::ThreadPool, usize, usize) -> u64, Barrier::new);

    println!(
        "=== Rust SMP Benchmark Suite (Rayon + Tokio) | CPUs={ncpu} | workers={} | repeats={} | topologies={:?} ===",
        args.workers, args.repeats, args.threads
    );

    let mut workloads: Vec<&str> = vec![
        "par_compute_fib",
        "par_alloc_gc_m65536",
        "par_rest_alloc_m65536",
        "par_gc_pause_live_heap",
        "par_oldgen_churn_live",
        "par_sync_mailbox_cas",
        "ht_concurrent_kv_ycsb",
        "ht_mpmc_pipeline",
        "ht_graph_bfs_churn",
        "ht_workstealing_dag",
        "ht_effect_pingpong",
        "ht_generator_stream",
        "ht_fiber_fanout_100k",
        "ht_select_4ch_fanin",
        "ht_async_tcp_echo",
        "ht_async_tcp_stream",
        "ht_async_pipe_pingpong",
        "ht_async_tcp_fanout_128",
        "ht_async_tcp_select_mux",
        "ht_async_udp_echo",
        "ht_async_unix_echo",
        "ht_spawn_blocking_4k",
        "ht_sem_fast",
        "ht_abort_cancel_sleep",
    ];
    if args.full_load {
        workloads.push("full_load_hybrid_tokio_rayon");
    }
    if let Some(ref f) = args.filter {
        workloads.retain(|w| w.contains(f.as_str()));
    }

    let mut scaling_summary: BTreeMap<String, BTreeMap<String, TopoSummary>> = BTreeMap::new();

    for wname in workloads {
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

            // Warmup 1 iteration for thread-pool spinup / allocator arenas
            match wname {
                "par_compute_fib" => {
                    bench_par_compute_fib(&pool, args.workers.min(t.max(1)), 28);
                }
                "par_alloc_gc_m65536" => {
                    bench_par_alloc_churn(&pool, args.workers, 200);
                }
                "par_rest_alloc_m65536" => {
                    bench_par_rest_alloc(&pool, args.workers, 500);
                }
                "par_gc_pause_live_heap" => {
                    let _ = measure_par_live_heap(&pool, 2, 1000);
                }
                "par_oldgen_churn_live" => {
                    let _ = measure_par_oldgen_churn(&pool, 2, 500);
                }
                "par_sync_mailbox_cas" => {
                    bench_par_sync_mailbox_cas(&rt, args.workers, 500, 200);
                }
                "ht_concurrent_kv_ycsb" => {
                    let _ = measure_ht_kv_ycsb(&pool, args.workers.min(2));
                }
                "ht_mpmc_pipeline" => {
                    let _ = measure_ht_mpmc_pipeline(&rt, args.workers.min(2));
                }
                "ht_graph_bfs_churn" => {
                    let _ = measure_ht_graph_bfs_churn(&pool, args.workers.min(2));
                }
                "ht_workstealing_dag" => {
                    let _ = measure_ht_workstealing_dag(&pool, args.workers);
                }
                "ht_effect_pingpong" => {
                    let _ = measure_ht_effect_pingpong(&rt, args.workers.min(2));
                }
                "ht_generator_stream" => {
                    let _ = measure_ht_generator_stream(&rt, args.workers.min(2));
                }
                "ht_fiber_fanout_100k" => {
                    let _ = measure_ht_fiber_fanout_100k(&rt);
                }
                "ht_select_4ch_fanin" => {
                    let _ = measure_ht_select_4ch_fanin(&rt, args.workers.min(2));
                }
                "ht_async_tcp_echo" => {
                    let _ = measure_ht_async_tcp_echo(&rt);
                }
                "ht_async_tcp_stream" => {
                    let _ = measure_ht_async_tcp_stream(&rt);
                }
                "ht_async_pipe_pingpong" => {
                    let _ = measure_ht_async_pipe_pingpong(&rt, args.workers.min(2));
                }
                "ht_async_tcp_fanout_128" => {
                    let _ = measure_ht_async_tcp_fanout_128(&rt);
                }
                "ht_async_tcp_select_mux" => {
                    let _ = measure_ht_async_tcp_select_mux(&rt);
                }
                "ht_async_udp_echo" => {
                    let _ = measure_ht_async_udp_echo(&rt, args.workers.min(2));
                }
                "ht_async_unix_echo" => {
                    let _ = measure_ht_async_unix_echo(&rt);
                }
                "ht_spawn_blocking_4k" => {
                    let _ = measure_ht_spawn_blocking_4k(&rt);
                }
                "ht_sem_fast" => {
                    let _ = measure_ht_sem_fast(&rt, args.workers.min(2));
                }
                "ht_abort_cancel_sleep" => {
                    let _ = measure_ht_abort_cancel_sleep(&rt);
                }
                "full_load_hybrid_tokio_rayon" => {
                    bench_full_load_hybrid(&rt, &pool, ncpu, 26, 200);
                }
                _ => unreachable!(),
            }

            let mut samples = Vec::with_capacity(args.repeats);
            for _ in 0..args.repeats {
                let s = match wname {
                    "par_compute_fib" => measure(|| bench_par_compute_fib(&pool, args.workers, 36)),
                    "par_alloc_gc_m65536" => measure(|| bench_par_alloc_churn(&pool, args.workers, 25_000)),
                    "par_rest_alloc_m65536" => measure(|| bench_par_rest_alloc(&pool, args.workers, 120_000)),
                    "par_gc_pause_live_heap" => measure_par_live_heap(&pool, args.workers, 150_000),
                    "par_oldgen_churn_live" => measure_par_oldgen_churn(&pool, args.workers, 40_000),
                    "par_sync_mailbox_cas" => {
                        measure(|| bench_par_sync_mailbox_cas(&rt, args.workers, 15_000, 4_000))
                    }
                    "ht_concurrent_kv_ycsb" => measure_ht_kv_ycsb(&pool, args.workers),
                    "ht_mpmc_pipeline" => measure_ht_mpmc_pipeline(&rt, args.workers),
                    "ht_graph_bfs_churn" => measure_ht_graph_bfs_churn(&pool, args.workers),
                    "ht_workstealing_dag" => measure_ht_workstealing_dag(&pool, args.workers),
                    "ht_effect_pingpong" => measure_ht_effect_pingpong(&rt, args.workers),
                    "ht_generator_stream" => measure_ht_generator_stream(&rt, args.workers),
                    "ht_fiber_fanout_100k" => measure_ht_fiber_fanout_100k(&rt),
                    "ht_select_4ch_fanin" => measure_ht_select_4ch_fanin(&rt, args.workers),
                    "ht_async_tcp_echo" => measure_ht_async_tcp_echo(&rt),
                    "ht_async_tcp_stream" => measure_ht_async_tcp_stream(&rt),
                    "ht_async_pipe_pingpong" => measure_ht_async_pipe_pingpong(&rt, args.workers),
                    "ht_async_tcp_fanout_128" => measure_ht_async_tcp_fanout_128(&rt),
                    "ht_async_tcp_select_mux" => measure_ht_async_tcp_select_mux(&rt),
                    "ht_async_udp_echo" => measure_ht_async_udp_echo(&rt, args.workers),
                    "ht_async_unix_echo" => measure_ht_async_unix_echo(&rt),
                    "ht_spawn_blocking_4k" => measure_ht_spawn_blocking_4k(&rt),
                    "ht_sem_fast" => measure_ht_sem_fast(&rt, args.workers),
                    "ht_abort_cancel_sleep" => measure_ht_abort_cancel_sleep(&rt),
                    "full_load_hybrid_tokio_rayon" => {
                        // Heavy full-machine load: 2 * ncpu tasks (24 tasks on 12-core M2 Pro)
                        measure(|| bench_full_load_hybrid(&rt, &pool, ncpu * 2, 37, 10_000))
                    }
                    _ => unreachable!(),
                };
                samples.push(s);
            }

            let mut walls: Vec<f64> = samples.iter().map(|s| s.work_real).collect();
            let mut cpus: Vec<f64> = samples.iter().map(|s| s.cpu_seconds).collect();
            let mut utils: Vec<f64> = samples.iter().map(|s| s.cpu_utilization_pct).collect();
            let med_wall = round4(median(&mut walls));
            let p95_wall = round4(p95(&mut walls));
            let p99_wall = round4(p99(&mut walls));
            let med_cpu = round4(median(&mut cpus));
            let med_util = round2(median(&mut utils));
            let max_rss = samples
                .iter()
                .map(|s| s.rss_mib)
                .fold(0.0_f64, f64::max);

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
        schema: "rust-smp-bench.v1".to_string(),
        engine: "rust-rayon-tokio".to_string(),
        logical_cpus: ncpu,
        workers_mode: if args.scale_workers_to_threads {
            format!("scaled-to-max-threads({})", args.workers)
        } else {
            format!("fixed({})", args.workers)
        },
        repeats: args.repeats,
        topologies: args.threads.iter().map(|t| format!("p{t}")).collect(),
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
