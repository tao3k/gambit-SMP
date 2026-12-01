//! Official `tokio::net::lookup_host` non-blocking DNS workload mirroring `io/net.scm`.

use std::time::Instant;

use crate::metrics::{RunSample, measure_with_lats};

/// 32 concurrent async tasks x 20 `tokio::net::lookup_host("localhost:80")` resolutions (640 total).
pub fn measure_ht_async_dns_resolve(rt: &tokio::runtime::Runtime) -> RunSample {
    const TASKS: usize = 32;
    const ROUNDS: usize = 20;

    measure_with_lats(|| {
        rt.block_on(async move {
            let mut hs = Vec::with_capacity(TASKS);
            for _ in 0..TASKS {
                hs.push(tokio::spawn(async move {
                    let mut lats = Vec::with_capacity(ROUNDS);
                    let mut acc = 0u64;
                    for _ in 0..ROUNDS {
                        let t0 = Instant::now();
                        let addrs = tokio::net::lookup_host("localhost:80")
                            .await
                            .expect("lookup_host");
                        let cnt = addrs.count() as u64;
                        lats.push(t0.elapsed().as_secs_f64() * 1_000_000.0);
                        acc = acc.wrapping_add(cnt);
                    }
                    (acc, lats)
                }));
            }
            let mut total_acc = 0u64;
            let mut all_lats = Vec::with_capacity(TASKS * ROUNDS);
            for h in hs {
                let (a, mut l) = h.await.expect("dns join");
                total_acc = total_acc.wrapping_add(a);
                all_lats.append(&mut l);
            }
            let total_ops = (TASKS * ROUNDS) as u64;
            (total_acc, total_ops, all_lats)
        })
    })
}
