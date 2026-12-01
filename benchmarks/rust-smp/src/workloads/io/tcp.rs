//! Official `tokio::net::TcpListener` / `TcpStream` workloads mirroring `io/tcp.scm`.

use std::time::Instant;
use tokio::io::{AsyncReadExt, AsyncWriteExt};
use tokio::net::{TcpListener, TcpStream};

use crate::metrics::{RunSample, measure_with_lats};

/// Shared TCP echo engine for IPv4 (`127.0.0.1:0`) and IPv6 (`[::1]:0`).
/// 32 concurrent loopback TCP connections x 500 64B RPCs.
fn measure_tcp_echo_on(rt: &tokio::runtime::Runtime, bind_addr: &'static str) -> RunSample {
    const CONNS: usize = 32;
    const RPCS_PER_CONN: usize = 500;
    const MSG_LEN: usize = 64;

    measure_with_lats(|| {
        rt.block_on(async move {
            let listener = TcpListener::bind(bind_addr).await.expect("tcp bind");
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
                    for (i, b) in tx.iter_mut().enumerate() {
                        *b = ((cid + i) & 0xff) as u8;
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

/// 32 concurrent IPv4 loopback TCP connections x 500 64B RPCs.
pub fn measure_ht_async_tcp_echo(rt: &tokio::runtime::Runtime) -> RunSample {
    measure_tcp_echo_on(rt, "127.0.0.1:0")
}

/// 32 concurrent IPv6 (`[::1]`) loopback TCP connections x 500 64B RPCs.
pub fn measure_ht_async_ipv6_tcp_echo(rt: &tokio::runtime::Runtime) -> RunSample {
    measure_tcp_echo_on(rt, "[::1]:0")
}

/// 8 concurrent loopback TCP streams x 2 MiB (16 KiB chunks, 16 MiB total).
pub fn measure_ht_async_tcp_stream(rt: &tokio::runtime::Runtime) -> RunSample {
    const STREAMS: usize = 8;
    const CHUNK_LEN: usize = 16384;
    const CHUNKS_PER_STREAM: usize = 128;
    const BYTES_PER_STREAM: usize = CHUNK_LEN * CHUNKS_PER_STREAM;

    measure_with_lats(|| {
        rt.block_on(async move {
            let listener = TcpListener::bind("127.0.0.1:0")
                .await
                .expect("tcp stream bind");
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

/// 128 concurrent loopback TCP connections x 100 256B RPCs.
pub fn measure_ht_async_tcp_fanout_128(rt: &tokio::runtime::Runtime) -> RunSample {
    const CONNS: usize = 128;
    const RPCS_PER_CONN: usize = 100;
    const MSG_LEN: usize = 256;

    measure_with_lats(|| {
        rt.block_on(async move {
            let listener = TcpListener::bind("127.0.0.1:0")
                .await
                .expect("fanout bind");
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
                    for (i, b) in tx.iter_mut().enumerate() {
                        *b = ((cid + i) & 0xff) as u8;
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

/// 8 lanes x 4-socket `tokio::select!` multiplexing.
pub fn measure_ht_async_tcp_select_mux(rt: &tokio::runtime::Runtime) -> RunSample {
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
                            for (i, b) in msg.iter_mut().enumerate() {
                                *b = ((lane + sidx + i) & 0xff) as u8;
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
