//! Official `tokio::io::{BufReader, BufWriter, copy_bidirectional}` workloads
//! mirroring Gambit's `io/buf.scm` (`fiber-buf-reader`, `fiber-buf-writer`,
//! `fiber-io-copy-bidirectional!`) and `fiber-tcp-split`.

use std::time::Instant;
use tokio::io::{AsyncBufReadExt, AsyncReadExt, AsyncWriteExt, BufReader, BufWriter, copy_bidirectional};
use tokio::net::{TcpListener, TcpStream};

use crate::metrics::{RunSample, measure_with_lats};

/// 16 concurrent split TCP connections x 500 64B `\n`-terminated line round-trips
/// using official `BufReader::read_line` + `BufWriter::write_all` + `flush`.
pub fn measure_ht_async_buf_lines(rt: &tokio::runtime::Runtime) -> RunSample {
    const CONNS: usize = 16;
    const LINES: usize = 500;

    measure_with_lats(|| {
        rt.block_on(async move {
            let listener = TcpListener::bind("127.0.0.1:0")
                .await
                .expect("buf_lines bind");
            let addr = listener.local_addr().expect("buf_lines local_addr");

            let srv = tokio::spawn(async move {
                let mut hs = Vec::with_capacity(CONNS);
                for _ in 0..CONNS {
                    let (sock, _) = listener.accept().await.expect("buf_lines accept");
                    let _ = sock.set_nodelay(true);
                    hs.push(tokio::spawn(async move {
                        let (rd, wr) = sock.into_split();
                        let mut br = BufReader::with_capacity(8192, rd);
                        let mut bw = BufWriter::with_capacity(8192, wr);
                        let mut line = String::with_capacity(128);
                        loop {
                            line.clear();
                            match br.read_line(&mut line).await {
                                Ok(0) | Err(_) => break,
                                Ok(_) => {
                                    if bw.write_all(line.as_bytes()).await.is_err()
                                        || bw.flush().await.is_err()
                                    {
                                        break;
                                    }
                                }
                            }
                        }
                    }));
                }
                for h in hs {
                    let _ = h.await;
                }
            });

            let payload = format!("{}\n", "a".repeat(63));
            let mut clients = Vec::with_capacity(CONNS);
            for _ in 0..CONNS {
                let pay = payload.clone();
                clients.push(tokio::spawn(async move {
                    let sock = TcpStream::connect(addr)
                        .await
                        .expect("buf_lines connect");
                    let _ = sock.set_nodelay(true);
                    let (rd, wr) = sock.into_split();
                    let mut br = BufReader::with_capacity(8192, rd);
                    let mut bw = BufWriter::with_capacity(8192, wr);
                    let mut line = String::with_capacity(128);
                    let mut lats = Vec::with_capacity(LINES);
                    let mut acc = 0u64;
                    for _ in 0..LINES {
                        line.clear();
                        let rt0 = Instant::now();
                        bw.write_all(pay.as_bytes()).await.expect("buf_lines write");
                        bw.flush().await.expect("buf_lines flush");
                        let n = br.read_line(&mut line).await.expect("buf_lines read_line");
                        lats.push(rt0.elapsed().as_secs_f64() * 1_000_000.0);
                        acc = acc.wrapping_add(n as u64);
                    }
                    (acc, lats)
                }));
            }

            let mut total_acc = 0u64;
            let mut all_lats = Vec::with_capacity(CONNS * LINES);
            for c in clients {
                let (a, mut l) = c.await.expect("buf_lines cli join");
                total_acc = total_acc.wrapping_add(a);
                all_lats.append(&mut l);
            }
            let _ = srv.await;
            let total_ops = (CONNS * LINES) as u64;
            (total_acc, total_ops, all_lats)
        })
    })
}

/// 8 concurrent full-duplex TCP proxy lanes using official `tokio::io::copy_bidirectional`.
/// Each lane sends 256 KiB -> half-close (`shutdown()`) -> backend replies 256 KiB (512 KiB/lane, 4 MiB total).
pub fn measure_ht_async_bidir_copy(rt: &tokio::runtime::Runtime) -> RunSample {
    const LANES: usize = 8;
    const HALF_BYTES: usize = 256 * 1024;
    const CHUNK: usize = 16 * 1024;

    measure_with_lats(|| {
        rt.block_on(async move {
            let backend_ln = TcpListener::bind("127.0.0.1:0")
                .await
                .expect("bidir backend bind");
            let baddr = backend_ln.local_addr().expect("bidir baddr");
            let proxy_ln = TcpListener::bind("127.0.0.1:0")
                .await
                .expect("bidir proxy bind");
            let paddr = proxy_ln.local_addr().expect("bidir paddr");

            let backend = tokio::spawn(async move {
                let mut hs = Vec::with_capacity(LANES);
                for _ in 0..LANES {
                    let (mut sock, _) = backend_ln.accept().await.expect("bidir be accept");
                    let _ = sock.set_nodelay(true);
                    hs.push(tokio::spawn(async move {
                        let mut buf = vec![0u8; CHUNK];
                        let mut got = 0usize;
                        loop {
                            let n = sock.read(&mut buf).await.expect("bidir be read");
                            if n == 0 {
                                break;
                            }
                            got += n;
                        }
                        assert_eq!(got, HALF_BYTES);
                        let rep = vec![0x5Au8; CHUNK];
                        let mut sent = 0usize;
                        while sent < HALF_BYTES {
                            let n = (HALF_BYTES - sent).min(CHUNK);
                            sock.write_all(&rep[..n]).await.expect("bidir be write");
                            sent += n;
                        }
                        let _ = sock.shutdown().await;
                    }));
                }
                for h in hs {
                    let _ = h.await;
                }
            });

            let proxy = tokio::spawn(async move {
                let mut hs = Vec::with_capacity(LANES);
                for _ in 0..LANES {
                    let (mut cli_s, _) = proxy_ln.accept().await.expect("bidir px accept");
                    let _ = cli_s.set_nodelay(true);
                    hs.push(tokio::spawn(async move {
                        let mut be_s = TcpStream::connect(baddr).await.expect("bidir px connect");
                        let _ = be_s.set_nodelay(true);
                        let (ab, ba) = copy_bidirectional(&mut cli_s, &mut be_s)
                            .await
                            .expect("copy_bidirectional");
                        assert_eq!(ab as usize, HALF_BYTES);
                        assert_eq!(ba as usize, HALF_BYTES);
                        ab + ba
                    }));
                }
                let mut tot = 0u64;
                for h in hs {
                    tot += h.await.expect("bidir px join");
                }
                tot
            });

            let mut clients = Vec::with_capacity(LANES);
            for lane in 0..LANES {
                clients.push(tokio::spawn(async move {
                    let mut sock = TcpStream::connect(paddr).await.expect("bidir cli connect");
                    let _ = sock.set_nodelay(true);
                    let req = vec![(lane as u8).wrapping_add(1); CHUNK];
                    let mut rx = vec![0u8; CHUNK];
                    let t0 = Instant::now();
                    let mut sent = 0usize;
                    while sent < HALF_BYTES {
                        let n = (HALF_BYTES - sent).min(CHUNK);
                        sock.write_all(&req[..n]).await.expect("bidir cli write");
                        sent += n;
                    }
                    let _ = sock.shutdown().await;
                    let mut got = 0usize;
                    while got < HALF_BYTES {
                        let n = sock.read(&mut rx).await.expect("bidir cli read");
                        if n == 0 {
                            break;
                        }
                        got += n;
                    }
                    assert_eq!(got, HALF_BYTES);
                    t0.elapsed().as_secs_f64() * 1_000_000.0
                }));
            }

            let mut lats = Vec::with_capacity(LANES);
            for c in clients {
                lats.push(c.await.expect("bidir cli join"));
            }
            let total_bytes = proxy.await.expect("bidir proxy join");
            let _ = backend.await;
            assert_eq!(total_bytes, (LANES * 2 * HALF_BYTES) as u64);
            (total_bytes, total_bytes, lats)
        })
    })
}
