//! Official Tokio scheduler, channel, `tokio::select!`, semaphore,
//! `spawn_blocking`, and `task_local!` / `JoinHandle::abort` workloads.

use std::sync::Arc;
use std::sync::atomic::{AtomicU64, Ordering};
use std::time::Instant;

use crate::metrics::{RunSample, measure_with_lats};

/// Contended CAS + async unbounded mailbox pair.
pub fn bench_par_sync_mailbox_cas(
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
        assert_eq!(
            final_cas,
            (workers as u64) * cas_per_worker,
            "cas counter mismatch"
        );
        final_cas + msg_total
    })
}

/// Multi-stage MPMC pipeline via `tokio::sync::mpsc::unbounded_channel`.
pub fn measure_ht_mpmc_pipeline(rt: &tokio::runtime::Runtime, workers: usize) -> RunSample {
    let half = (workers / 2).max(1);
    const BATCHES_PER_PROD: usize = 250;
    const BATCH_MSGS: usize = 64;
    let msgs_per_prod = BATCHES_PER_PROD * BATCH_MSGS;
    let total_msgs = (half * msgs_per_prod) as u64;

    measure_with_lats(|| {
        rt.block_on(async move {
            let epoch = Instant::now();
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

/// Bounded-channel ping-pong mirroring Gambit `make-fiber-channel` (cap 16).
pub fn measure_ht_effect_pingpong(rt: &tokio::runtime::Runtime, workers: usize) -> RunSample {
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

/// Async producer/consumer stream over bounded channel (cap 32).
pub fn measure_ht_generator_stream(rt: &tokio::runtime::Runtime, workers: usize) -> RunSample {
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

/// 100,000 structured tasks (100 nurseries x 1000).
pub fn measure_ht_fiber_fanout_100k(rt: &tokio::runtime::Runtime) -> RunSample {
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

/// W lanes x 100 rounds x 4-arm `tokio::select!` (64 items/round).
pub fn measure_ht_select_4ch_fanin(rt: &tokio::runtime::Runtime, workers: usize) -> RunSample {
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
                        let p0 = tokio::spawn(async move {
                            for i in 0..PER_CH {
                                let _ = tx0.send(i as u64).await;
                            }
                        });
                        let p1 = tokio::spawn(async move {
                            for i in 0..PER_CH {
                                let _ = tx1.send(i as u64).await;
                            }
                        });
                        let p2 = tokio::spawn(async move {
                            for i in 0..PER_CH {
                                let _ = tx2.send(i as u64).await;
                            }
                        });
                        let p3 = tokio::spawn(async move {
                            for i in 0..PER_CH {
                                let _ = tx3.send(i as u64).await;
                            }
                        });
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

/// 64 batches x 64 `tokio::task::spawn_blocking` jobs.
pub fn measure_ht_spawn_blocking_4k(rt: &tokio::runtime::Runtime) -> RunSample {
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
                    hs.push(tokio::task::spawn_blocking(move || {
                        x.wrapping_mul(3).wrapping_add(1)
                    }));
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

/// W tasks x 200,000 uncontended `tokio::sync::Semaphore::try_acquire` + drop.
pub fn measure_ht_sem_fast(rt: &tokio::runtime::Runtime, workers: usize) -> RunSample {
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

tokio::task_local! {
    static REQ_ID: u64;
}

/// 500 rounds of `tokio::task_local!` + `sleep(10s)` + `JoinHandle::abort()`.
pub fn measure_ht_abort_cancel_sleep(rt: &tokio::runtime::Runtime) -> RunSample {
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
