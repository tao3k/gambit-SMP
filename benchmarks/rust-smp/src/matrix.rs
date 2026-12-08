//! Canonical 1:1 Semantic Parity Matrix between Rust (Tokio/Rayon) and Gambit `(gambit fiber)`.

use serde::Serialize;

#[derive(Clone, Copy, Debug, Serialize)]
#[serde(rename_all = "camelCase")]
pub struct WorkloadMeta {
    pub name: &'static str,
    pub category: &'static str,
    pub rust_api: &'static str,
    pub gambit_api: &'static str,
    pub unit: &'static str,
}

pub const PARITY_MATRIX: &[WorkloadMeta] = &[
    // Compute / Memory / GC-Heap Scaling (Rayon <-> Gambit parallel/SMP)
    WorkloadMeta {
        name: "par_compute_fib",
        category: "compute",
        rust_api: "rayon::into_par_iter",
        gambit_api: "(gambit parallel) work-stealing",
        unit: "wall_s",
    },
    WorkloadMeta {
        name: "par_alloc_gc_m65536",
        category: "compute",
        rust_api: "rayon::into_par_iter + Vec/Box",
        gambit_api: "parallel allocator + GC",
        unit: "wall_s",
    },
    WorkloadMeta {
        name: "par_rest_alloc_m65536",
        category: "compute",
        rust_api: "rayon::into_par_iter + slice::to_vec",
        gambit_api: "variadic/kw rest allocation",
        unit: "wall_s",
    },
    WorkloadMeta {
        name: "par_gc_pause_live_heap",
        category: "compute",
        rust_api: "rayon + retained LiveTree",
        gambit_api: "parallel mutator + live heap",
        unit: "wall_s",
    },
    WorkloadMeta {
        name: "par_oldgen_churn_live",
        category: "compute",
        rust_api: "rayon + ring Box churn",
        gambit_api: "parallel old-gen ring churn",
        unit: "wall_s",
    },
    WorkloadMeta {
        name: "par_sync_mailbox_cas",
        category: "sync",
        rust_api: "AtomicU64::compare_exchange_weak + tokio::mpsc",
        gambit_api: "CAS + async mailbox",
        unit: "wall_s",
    },
    WorkloadMeta {
        name: "ht_concurrent_kv_ycsb",
        category: "compute",
        rust_api: "rayon + 64-shard RwLock<HashMap>",
        gambit_api: "(gambit concurrent) concurrent-table",
        unit: "ops/s",
    },
    WorkloadMeta {
        name: "ht_mpmc_pipeline",
        category: "scheduler",
        rust_api: "tokio::sync::mpsc::unbounded_channel",
        gambit_api: "(gambit concurrent) lf-queue pipeline",
        unit: "msgs/s",
    },
    WorkloadMeta {
        name: "ht_graph_bfs_churn",
        category: "compute",
        rust_api: "rayon + RwLock<Arc<GraphNode>>",
        gambit_api: "parallel graph traversal + churn",
        unit: "edges/s",
    },
    WorkloadMeta {
        name: "ht_workstealing_dag",
        category: "compute",
        rust_api: "rayon::into_par_iter",
        gambit_api: "Chase-Lev work-stealing deque",
        unit: "tasks/s",
    },
    // Core Fiber Scheduler, Channels & Select (Tokio <-> Gambit fiber)
    WorkloadMeta {
        name: "ht_effect_pingpong",
        category: "scheduler",
        rust_api: "tokio::sync::mpsc::channel(16)",
        gambit_api: "make-fiber-channel / fiber-send! / fiber-recv!",
        unit: "roundtrips/s",
    },
    WorkloadMeta {
        name: "ht_generator_stream",
        category: "scheduler",
        rust_api: "tokio::sync::mpsc::channel(32)",
        gambit_api: "fiber-channel / fiber-send-batch! / fiber-recv-batch!",
        unit: "items/s",
    },
    WorkloadMeta {
        name: "ht_fiber_fanout_100k",
        category: "scheduler",
        rust_api: "tokio::spawn + yield_now",
        gambit_api: "with-nursery + fiber-spawn + fiber-yield",
        unit: "tasks/s",
    },
    WorkloadMeta {
        name: "ht_select_4ch_fanin",
        category: "scheduler",
        rust_api: "tokio::select! (4x mpsc::Receiver)",
        gambit_api: "fiber-select (4x recv:)",
        unit: "items/s",
    },
    // Native Async I/O Matrix (tokio::net + tokio::io <-> gambit/fiber/io/*)
    WorkloadMeta {
        name: "ht_async_tcp_echo",
        category: "io",
        rust_api: "tokio::net::TcpStream::{read_exact,write_all}",
        gambit_api: "io/tcp.scm fiber-tcp-{read-exact!,write-all!}",
        unit: "rpcs/s",
    },
    WorkloadMeta {
        name: "ht_async_ipv6_tcp_echo",
        category: "io",
        rust_api: "tokio::net::TcpStream ([::1] IPv6)",
        gambit_api: "io/tcp.scm fiber-tcp ([::1] IPv6)",
        unit: "rpcs/s",
    },
    WorkloadMeta {
        name: "ht_async_dns_resolve",
        category: "io",
        rust_api: "tokio::net::lookup_host",
        gambit_api: "io/net.scm fiber-resolve-host!",
        unit: "lookups/s",
    },
    WorkloadMeta {
        name: "ht_async_tcp_stream",
        category: "io",
        rust_api: "tokio::net::TcpStream 16KiB streaming",
        gambit_api: "io/tcp.scm fiber-tcp-{read!,write-all!}",
        unit: "bytes/s",
    },
    WorkloadMeta {
        name: "ht_async_pipe_pingpong",
        category: "io",
        rust_api: "tokio::net::unix::pipe::{Sender,Receiver}",
        gambit_api: "io/fd.scm fiber-pipe / fiber-fd-{read!,write!}",
        unit: "roundtrips/s",
    },
    WorkloadMeta {
        name: "ht_async_tcp_fanout_128",
        category: "io",
        rust_api: "tokio::net::TcpListener 128-conn fanout",
        gambit_api: "io/tcp.scm 128-conn fiber-tcp-echo",
        unit: "rpcs/s",
    },
    WorkloadMeta {
        name: "ht_async_tcp_select_mux",
        category: "io",
        rust_api: "tokio::select! (4x TcpStream::read)",
        gambit_api: "fiber-select (4x fiber-tcp-stream)",
        unit: "msgs/s",
    },
    WorkloadMeta {
        name: "ht_async_udp_echo",
        category: "io",
        rust_api: "tokio::net::UdpSocket::{send_to,recv_from}",
        gambit_api: "io/udp.scm fiber-udp-{send-to!,recv-from!}",
        unit: "dgrams/s",
    },
    WorkloadMeta {
        name: "ht_async_unix_echo",
        category: "io",
        rust_api: "tokio::net::UnixStream::{read_exact,write_all}",
        gambit_api: "io/unix.scm fiber-unix-{read-exact!,write-all!}",
        unit: "rpcs/s",
    },
    WorkloadMeta {
        name: "ht_async_buf_lines",
        category: "io",
        rust_api: "tokio::io::{BufReader::read_line,BufWriter} + into_split",
        gambit_api: "io/buf.scm fiber-buf-{read-line!,write-string!,flush!} + fiber-tcp-split",
        unit: "lines/s",
    },
    WorkloadMeta {
        name: "ht_async_bidir_copy",
        category: "io",
        rust_api: "tokio::io::copy_bidirectional (TCP proxy)",
        gambit_api: "io/buf.scm fiber-io-copy-bidirectional! (TCP proxy)",
        unit: "bytes/s",
    },
    // Sync, Blocking Offload & Cancellation (tokio::{task,sync} <-> gambit/fiber)
    WorkloadMeta {
        name: "ht_spawn_blocking_4k",
        category: "sync",
        rust_api: "tokio::task::spawn_blocking",
        gambit_api: "blocking.scm fiber-spawn-blocking",
        unit: "jobs/s",
    },
    WorkloadMeta {
        name: "ht_sem_fast",
        category: "sync",
        rust_api: "tokio::sync::Semaphore::try_acquire",
        gambit_api: "locks.scm fiber-semaphore-try-acquire!",
        unit: "ops/s",
    },
    WorkloadMeta {
        name: "ht_abort_cancel_sleep",
        category: "sync",
        rust_api: "tokio::task_local! + sleep + JoinHandle::abort",
        gambit_api: "with-fiber-local + fiber-sleep-cancelable! + fiber-task-abort!",
        unit: "aborts/s",
    },
    // Adversarial Attack & Open-Loop Coordinated-Omission-Free Q_SLO Matrix
    WorkloadMeta {
        name: "ht_spawn_blocking_w10us",
        category: "eval",
        rust_api: "tokio::task::spawn_blocking (10us spin)",
        gambit_api: "blocking.scm fiber-spawn-blocking (10us spin)",
        unit: "jobs/s",
    },
    WorkloadMeta {
        name: "ht_spawn_blocking_w100us",
        category: "eval",
        rust_api: "tokio::task::spawn_blocking (100us spin)",
        gambit_api: "blocking.scm fiber-spawn-blocking (100us spin)",
        unit: "jobs/s",
    },
    WorkloadMeta {
        name: "ht_spawn_blocking_w500us",
        category: "eval",
        rust_api: "tokio::task::spawn_blocking (500us spin)",
        gambit_api: "blocking.scm fiber-spawn-blocking (500us spin)",
        unit: "jobs/s",
    },
    WorkloadMeta {
        name: "ht_abort_stages",
        category: "eval",
        rust_api: "JoinHandle::abort -> await -> Drop guard (3-stage)",
        gambit_api: "fiber-task-abort! -> fiber-await -> with-finally (3-stage)",
        unit: "aborts/s",
    },
    WorkloadMeta {
        name: "ht_slo_tcp_rpc_20k",
        category: "slo",
        rust_api: "Open-loop 20k req/s CO-free TCP RPC (32 conns)",
        gambit_api: "Open-loop 20k req/s CO-free fiber-tcp RPC (32 conns)",
        unit: "rpcs/s",
    },
    WorkloadMeta {
        name: "ht_slo_tcp_rpc_50k",
        category: "slo",
        rust_api: "Open-loop 50k req/s CO-free TCP RPC (32 conns)",
        gambit_api: "Open-loop 50k req/s CO-free fiber-tcp RPC (32 conns)",
        unit: "rpcs/s",
    },
    WorkloadMeta {
        name: "ht_slo_tcp_rpc_100k",
        category: "slo",
        rust_api: "Open-loop 100k req/s CO-free TCP RPC (32 conns)",
        gambit_api: "Open-loop 100k req/s CO-free fiber-tcp RPC (32 conns)",
        unit: "rpcs/s",
    },
];

pub fn lookup(name: &str) -> Option<&'static WorkloadMeta> {
    PARITY_MATRIX.iter().find(|m| m.name == name)
}
