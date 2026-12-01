//! Official `tokio::net::UnixListener` / `UnixStream` workload mirroring `io/unix.scm`.

use std::time::Instant;
use tokio::io::{AsyncReadExt, AsyncWriteExt};

use crate::metrics::{RunSample, measure_with_lats};

/// 32 concurrent Unix Domain Socket connections x 500 64B RPCs.
pub fn measure_ht_async_unix_echo(rt: &tokio::runtime::Runtime) -> RunSample {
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
                    let mut sock = tokio::net::UnixStream::connect(&p)
                        .await
                        .expect("unix connect");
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
