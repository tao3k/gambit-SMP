//! Official `tokio::net::unix::pipe` workload mirroring `io/fd.scm`.

use std::time::Instant;
use tokio::io::{AsyncReadExt, AsyncWriteExt};
use tokio::net::unix::pipe;

use crate::metrics::{RunSample, measure_with_lats};

/// W concurrent OS pipe pairs x 1000 64B round-trips.
pub fn measure_ht_async_pipe_pingpong(rt: &tokio::runtime::Runtime, workers: usize) -> RunSample {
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
                    for (i, b) in tx.iter_mut().enumerate() {
                        *b = ((lane + i) & 0xff) as u8;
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
