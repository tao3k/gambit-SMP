//! Rayon CPU, allocation, retained live-heap, old-gen churn, concurrent KV,
//! graph traversal, work-stealing DAG, and hybrid Tokio+Rayon workloads.

use rayon::prelude::*;
use std::collections::HashMap;
use std::hint::black_box;
use std::sync::atomic::{AtomicU64, Ordering};
use std::sync::{Arc, RwLock};
use std::time::Instant;

use crate::metrics::{RunSample, measure, measure_with_lats};

// 1. par_compute_fib (Rayon) — 1:1 match with Gambit fib(36)
#[inline(never)]
pub fn fib(n: i64) -> i64 {
    if n < 2 {
        n
    } else {
        fib(n - 1) + fib(n - 2)
    }
}

pub fn bench_par_compute_fib(pool: &rayon::ThreadPool, workers: usize, fib_n: i64) -> u64 {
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

// 2. par_alloc_gc_m65536 (Rayon) — 1:1 match with Gambit churn-worker
pub fn churn_worker(id: usize, iters: usize) -> f64 {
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

pub fn bench_par_alloc_churn(pool: &rayon::ThreadPool, workers: usize, iters: usize) -> u64 {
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

// 3. par_rest_alloc_m65536 (Rayon) — 1:1 match with Gambit variadic/kw rest
#[inline(never)]
fn rsum(a: i64, b: i64, rest: &[i64]) -> i64 {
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

pub fn bench_par_rest_alloc(pool: &rayon::ThreadPool, workers: usize, iters: usize) -> u64 {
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

// 4. par_gc_pause_live_heap (Rayon) — 1:1 match with Gambit 8x16384 live tree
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

pub fn measure_par_live_heap(
    pool: &rayon::ThreadPool,
    workers: usize,
    mutator_iters: usize,
) -> RunSample {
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

// 4b. par_oldgen_churn_live (Rayon) — 1:1 match with Gambit large old-gen churn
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

pub fn measure_par_oldgen_churn(
    pool: &rayon::ThreadPool,
    workers: usize,
    iters: usize,
) -> RunSample {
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

// 6. full_load_hybrid_tokio_rayon — mixed async + CPU + alloc saturation
pub fn bench_full_load_hybrid(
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

// 7. ht_concurrent_kv_ycsb — 80% Read / 20% Write Sharded Concurrent KV
pub fn measure_ht_kv_ycsb(pool: &rayon::ThreadPool, workers: usize) -> RunSample {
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
                    let mut seed =
                        ((w as u64).wrapping_mul(1_103_515_245).wrapping_add(12345)) & 0x7fff_ffff;
                    let mut cs = 0u64;
                    for b in 0..BATCHES_PER_WORKER {
                        let bt0 = Instant::now();
                        for o in 0..BATCH_OPS {
                            seed = (seed.wrapping_mul(1_664_525).wrapping_add(1_013_904_223))
                                & 0x7fff_ffff;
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
            (
                total_cs,
                (workers * BATCHES_PER_WORKER * BATCH_OPS) as u64,
                all_lats,
            )
        })
    })
}

// 9. ht_graph_bfs_churn — Large Live Old-Gen Graph Traversal + Dynamic Churn
struct GraphNode {
    id: u64,
    edges: [usize; 8],
    _payload: Vec<u64>,
}

fn make_graph_node(id: u64, n_nodes: usize) -> Arc<GraphNode> {
    let mut edges = [0usize; 8];
    for (e, slot) in edges.iter_mut().enumerate() {
        *slot = ((id
            .wrapping_mul(31)
            .wrapping_add((e as u64) * 997)
            .wrapping_add(17)) as usize)
            & (n_nodes - 1);
    }
    Arc::new(GraphNode {
        id,
        edges,
        _payload: vec![id; 8],
    })
}

pub fn measure_ht_graph_bfs_churn(pool: &rayon::ThreadPool, workers: usize) -> RunSample {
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

// 10. ht_workstealing_dag — Irregular Skewed Task DAG Work-Stealing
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

pub fn measure_ht_workstealing_dag(pool: &rayon::ThreadPool, _workers: usize) -> RunSample {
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
