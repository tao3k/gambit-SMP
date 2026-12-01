//! Modular workload registry & unified warmup/measurement dispatcher.

pub mod compute;
pub mod io;
pub mod sync;

use std::sync::Arc;

use crate::metrics::{RunSample, measure};

pub fn warmup(
    wname: &str,
    rt: &tokio::runtime::Runtime,
    pool: &Arc<rayon::ThreadPool>,
    threads: usize,
    workers: usize,
    ncpu: usize,
) {
    match wname {
        "par_compute_fib" => {
            compute::bench_par_compute_fib(pool, workers.min(threads.max(1)), 28);
        }
        "par_alloc_gc_m65536" => {
            compute::bench_par_alloc_churn(pool, workers, 200);
        }
        "par_rest_alloc_m65536" => {
            compute::bench_par_rest_alloc(pool, workers, 500);
        }
        "par_gc_pause_live_heap" => {
            let _ = compute::measure_par_live_heap(pool, 2, 1000);
        }
        "par_oldgen_churn_live" => {
            let _ = compute::measure_par_oldgen_churn(pool, 2, 500);
        }
        "par_sync_mailbox_cas" => {
            sync::bench_par_sync_mailbox_cas(rt, workers, 500, 200);
        }
        "ht_concurrent_kv_ycsb" => {
            let _ = compute::measure_ht_kv_ycsb(pool, workers.min(2));
        }
        "ht_mpmc_pipeline" => {
            let _ = sync::measure_ht_mpmc_pipeline(rt, workers.min(2));
        }
        "ht_graph_bfs_churn" => {
            let _ = compute::measure_ht_graph_bfs_churn(pool, workers.min(2));
        }
        "ht_workstealing_dag" => {
            let _ = compute::measure_ht_workstealing_dag(pool, workers);
        }
        "ht_effect_pingpong" => {
            let _ = sync::measure_ht_effect_pingpong(rt, workers.min(2));
        }
        "ht_generator_stream" => {
            let _ = sync::measure_ht_generator_stream(rt, workers.min(2));
        }
        "ht_fiber_fanout_100k" => {
            let _ = sync::measure_ht_fiber_fanout_100k(rt);
        }
        "ht_select_4ch_fanin" => {
            let _ = sync::measure_ht_select_4ch_fanin(rt, workers.min(2));
        }
        "ht_async_tcp_echo" => {
            let _ = io::tcp::measure_ht_async_tcp_echo(rt);
        }
        "ht_async_ipv6_tcp_echo" => {
            let _ = io::tcp::measure_ht_async_ipv6_tcp_echo(rt);
        }
        "ht_async_dns_resolve" => {
            let _ = io::net::measure_ht_async_dns_resolve(rt);
        }
        "ht_async_tcp_stream" => {
            let _ = io::tcp::measure_ht_async_tcp_stream(rt);
        }
        "ht_async_pipe_pingpong" => {
            let _ = io::pipe::measure_ht_async_pipe_pingpong(rt, workers.min(2));
        }
        "ht_async_tcp_fanout_128" => {
            let _ = io::tcp::measure_ht_async_tcp_fanout_128(rt);
        }
        "ht_async_tcp_select_mux" => {
            let _ = io::tcp::measure_ht_async_tcp_select_mux(rt);
        }
        "ht_async_udp_echo" => {
            let _ = io::udp::measure_ht_async_udp_echo(rt, workers.min(2));
        }
        "ht_async_unix_echo" => {
            let _ = io::unix::measure_ht_async_unix_echo(rt);
        }
        "ht_async_buf_lines" => {
            let _ = io::buf::measure_ht_async_buf_lines(rt);
        }
        "ht_async_bidir_copy" => {
            let _ = io::buf::measure_ht_async_bidir_copy(rt);
        }
        "ht_spawn_blocking_4k" => {
            let _ = sync::measure_ht_spawn_blocking_4k(rt);
        }
        "ht_sem_fast" => {
            let _ = sync::measure_ht_sem_fast(rt, workers.min(2));
        }
        "ht_abort_cancel_sleep" => {
            let _ = sync::measure_ht_abort_cancel_sleep(rt);
        }
        "ht_spawn_blocking_w10us" => {
            let _ = sync::measure_ht_spawn_blocking_w10us(rt);
        }
        "ht_spawn_blocking_w100us" => {
            let _ = sync::measure_ht_spawn_blocking_w100us(rt);
        }
        "ht_spawn_blocking_w500us" => {
            let _ = sync::measure_ht_spawn_blocking_w500us(rt);
        }
        "ht_abort_stages" => {
            let _ = sync::measure_ht_abort_stages(rt);
        }
        "ht_slo_tcp_rpc_20k" => {
            let _ = io::slo::measure_ht_slo_tcp_rpc_20k(rt);
        }
        "ht_slo_tcp_rpc_50k" => {
            let _ = io::slo::measure_ht_slo_tcp_rpc_50k(rt);
        }
        "ht_slo_tcp_rpc_100k" => {
            let _ = io::slo::measure_ht_slo_tcp_rpc_100k(rt);
        }
        "full_load_hybrid_tokio_rayon" => {
            compute::bench_full_load_hybrid(rt, pool, ncpu, 26, 200);
        }
        other => panic!("unknown workload in warmup: {other}"),
    }
}

pub fn run_once(
    wname: &str,
    rt: &tokio::runtime::Runtime,
    pool: &Arc<rayon::ThreadPool>,
    workers: usize,
    ncpu: usize,
) -> RunSample {
    match wname {
        "par_compute_fib" => measure(|| compute::bench_par_compute_fib(pool, workers, 36)),
        "par_alloc_gc_m65536" => measure(|| compute::bench_par_alloc_churn(pool, workers, 25_000)),
        "par_rest_alloc_m65536" => {
            measure(|| compute::bench_par_rest_alloc(pool, workers, 120_000))
        }
        "par_gc_pause_live_heap" => compute::measure_par_live_heap(pool, workers, 150_000),
        "par_oldgen_churn_live" => compute::measure_par_oldgen_churn(pool, workers, 40_000),
        "par_sync_mailbox_cas" => {
            measure(|| sync::bench_par_sync_mailbox_cas(rt, workers, 15_000, 4_000))
        }
        "ht_concurrent_kv_ycsb" => compute::measure_ht_kv_ycsb(pool, workers),
        "ht_mpmc_pipeline" => sync::measure_ht_mpmc_pipeline(rt, workers),
        "ht_graph_bfs_churn" => compute::measure_ht_graph_bfs_churn(pool, workers),
        "ht_workstealing_dag" => compute::measure_ht_workstealing_dag(pool, workers),
        "ht_effect_pingpong" => sync::measure_ht_effect_pingpong(rt, workers),
        "ht_generator_stream" => sync::measure_ht_generator_stream(rt, workers),
        "ht_fiber_fanout_100k" => sync::measure_ht_fiber_fanout_100k(rt),
        "ht_select_4ch_fanin" => sync::measure_ht_select_4ch_fanin(rt, workers),
        "ht_async_tcp_echo" => io::tcp::measure_ht_async_tcp_echo(rt),
        "ht_async_ipv6_tcp_echo" => io::tcp::measure_ht_async_ipv6_tcp_echo(rt),
        "ht_async_dns_resolve" => io::net::measure_ht_async_dns_resolve(rt),
        "ht_async_tcp_stream" => io::tcp::measure_ht_async_tcp_stream(rt),
        "ht_async_pipe_pingpong" => io::pipe::measure_ht_async_pipe_pingpong(rt, workers),
        "ht_async_tcp_fanout_128" => io::tcp::measure_ht_async_tcp_fanout_128(rt),
        "ht_async_tcp_select_mux" => io::tcp::measure_ht_async_tcp_select_mux(rt),
        "ht_async_udp_echo" => io::udp::measure_ht_async_udp_echo(rt, workers),
        "ht_async_unix_echo" => io::unix::measure_ht_async_unix_echo(rt),
        "ht_async_buf_lines" => io::buf::measure_ht_async_buf_lines(rt),
        "ht_async_bidir_copy" => io::buf::measure_ht_async_bidir_copy(rt),
        "ht_spawn_blocking_4k" => sync::measure_ht_spawn_blocking_4k(rt),
        "ht_sem_fast" => sync::measure_ht_sem_fast(rt, workers),
        "ht_abort_cancel_sleep" => sync::measure_ht_abort_cancel_sleep(rt),
        "ht_spawn_blocking_w10us" => sync::measure_ht_spawn_blocking_w10us(rt),
        "ht_spawn_blocking_w100us" => sync::measure_ht_spawn_blocking_w100us(rt),
        "ht_spawn_blocking_w500us" => sync::measure_ht_spawn_blocking_w500us(rt),
        "ht_abort_stages" => sync::measure_ht_abort_stages(rt),
        "ht_slo_tcp_rpc_20k" => io::slo::measure_ht_slo_tcp_rpc_20k(rt),
        "ht_slo_tcp_rpc_50k" => io::slo::measure_ht_slo_tcp_rpc_50k(rt),
        "ht_slo_tcp_rpc_100k" => io::slo::measure_ht_slo_tcp_rpc_100k(rt),
        "full_load_hybrid_tokio_rayon" => {
            measure(|| compute::bench_full_load_hybrid(rt, pool, ncpu * 2, 37, 10_000))
        }
        other => panic!("unknown workload in run_once: {other}"),
    }
}
