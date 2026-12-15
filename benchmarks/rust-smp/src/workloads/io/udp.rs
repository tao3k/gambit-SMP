//! Official `tokio::net::UdpSocket` workload mirroring `io/udp.scm`.

use std::time::Instant;

use crate::metrics::{RunSample, measure_with_lats};

/// W lanes x 500 x 64B UDP `send_to` / `recv_from` round-trip echo.
pub fn measure_ht_async_udp_echo(rt: &tokio::runtime::Runtime, workers: usize) -> RunSample {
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
