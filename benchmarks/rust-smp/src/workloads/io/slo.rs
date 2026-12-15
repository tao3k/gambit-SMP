//! Coordinated-Omission-Free (`wrk2`-style) open-loop fixed-arrival-rate
//! TCP RPC workload for measuring $Q_{\mathrm{SLO}} = \max\{\lambda : P99 \le L, \text{err} = 0\}$.
//!
//! Each connection schedules requests at deterministic target timestamps
//! `t_sched(i) = t0 + i * interval` independent of server response latency,
//! and records true end-to-end latency `t_done - t_sched` (including any
//! client-side queueing wait caused by server slowdowns — zero coordinated
//! omission).

use std::time::{Duration, Instant};
use tokio::io::{AsyncReadExt, AsyncWriteExt};
use tokio::net::{TcpListener, TcpStream};

use crate::metrics::{RunSample, measure_with_lats};

fn measure_slo_tcp_rpc(rt: &tokio::runtime::Runtime, target_rps: usize) -> RunSample {
    const CONNS: usize = 32;
    const MSG_LEN: usize = 64;
    const DURATION_SECS: f64 = 0.5;
    let rpcs_per_conn = ((target_rps as f64 * DURATION_SECS) / (CONNS as f64))
        .round()
        .max(10.0) as usize;
    let interval_ns = (1_000_000_000.0 * (CONNS as f64)) / (target_rps as f64);

    measure_with_lats(|| {
        rt.block_on(async move {
            let listener = TcpListener::bind("127.0.0.1:0")
                .await
                .expect("slo tcp bind");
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

            // Establish all connections before starting the open-loop clock
            let mut sockets = Vec::with_capacity(CONNS);
            for _ in 0..CONNS {
                let sock = TcpStream::connect(addr).await.expect("connect");
                let _ = sock.set_nodelay(true);
                sockets.push(sock);
            }

            let epoch = Instant::now();
            let mut cli_hs = Vec::with_capacity(CONNS);
            for (cid, mut sock) in sockets.into_iter().enumerate() {
                cli_hs.push(tokio::spawn(async move {
                    let mut tx = [0u8; MSG_LEN];
                    let mut rx = [0u8; MSG_LEN];
                    for (i, b) in tx.iter_mut().enumerate() {
                        *b = ((cid + i) & 0xff) as u8;
                    }
                    // Stagger initial phase evenly across the interval so connections
                    // do not fire in a synchronized thundering herd.
                    let phase_ns = (interval_ns * (cid as f64)) / (CONNS as f64);
                    let mut lats = Vec::with_capacity(rpcs_per_conn);
                    let mut acc = 0u64;
                    for r in 0..rpcs_per_conn {
                        let sched_ns = (phase_ns + (r as f64) * interval_ns) as u64;
                        let target = epoch + Duration::from_nanos(sched_ns);
                        let now = Instant::now();
                        if target > now {
                            let rem = target - now;
                            if rem >= Duration::from_micros(200) {
                                tokio::time::sleep(rem - Duration::from_micros(100)).await;
                            }
                            while Instant::now() < target {
                                tokio::task::yield_now().await;
                            }
                        }
                        tx[0] = (r & 0xff) as u8;
                        sock.write_all(&tx).await.expect("slo write_all");
                        sock.read_exact(&mut rx).await.expect("slo read_exact");
                        let done = Instant::now();
                        let co_lat_us = done
                            .saturating_duration_since(target)
                            .as_secs_f64()
                            * 1_000_000.0;
                        lats.push(co_lat_us);
                        acc = acc.wrapping_add(rx[0] as u64);
                    }
                    (acc, lats)
                }));
            }

            let mut total_acc = 0u64;
            let mut all_lats = Vec::with_capacity(CONNS * rpcs_per_conn);
            for h in cli_hs {
                let (a, mut l) = h.await.expect("slo client join");
                total_acc = total_acc.wrapping_add(a);
                all_lats.append(&mut l);
            }
            let _ = srv.await;
            let total_ops = (CONNS * rpcs_per_conn) as u64;
            (total_acc, total_ops, all_lats)
        })
    })
}

pub fn measure_ht_slo_tcp_rpc_20k(rt: &tokio::runtime::Runtime) -> RunSample {
    measure_slo_tcp_rpc(rt, 20_000)
}

pub fn measure_ht_slo_tcp_rpc_50k(rt: &tokio::runtime::Runtime) -> RunSample {
    measure_slo_tcp_rpc(rt, 50_000)
}

pub fn measure_ht_slo_tcp_rpc_100k(rt: &tokio::runtime::Runtime) -> RunSample {
    measure_slo_tcp_rpc(rt, 100_000)
}
