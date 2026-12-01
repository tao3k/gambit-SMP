//! Async I/O parity benchmarks mirroring Gambit's `lib/gambit/fiber/io/` directory:
//!   - `tcp.rs`  <-> `io/tcp.scm`
//!   - `udp.rs`  <-> `io/udp.scm`
//!   - `unix.rs` <-> `io/unix.scm`
//!   - `pipe.rs` <-> `io/fd.scm`
//!   - `buf.rs`  <-> `io/buf.scm`

pub mod buf;
pub mod pipe;
pub mod tcp;
pub mod udp;
pub mod unix;
