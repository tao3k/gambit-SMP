//! Async I/O parity benchmarks mirroring Gambit's `lib/gambit/fiber/io/` directory:
//!   - `tcp.rs`  <-> `io/tcp.scm` (IPv4 & IPv6)
//!   - `udp.rs`  <-> `io/udp.scm`
//!   - `unix.rs` <-> `io/unix.scm`
//!   - `pipe.rs` <-> `io/fd.scm`
//!   - `buf.rs`  <-> `io/buf.scm`
//!   - `net.rs`  <-> `io/net.scm` (non-blocking DNS)

pub mod buf;
pub mod net;
pub mod pipe;
pub mod slo;
pub mod tcp;
pub mod udp;
pub mod unix;
