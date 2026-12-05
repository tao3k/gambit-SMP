//! CLI flag parsing for `rust-smp-bench`.

#[derive(Clone, Debug)]
pub struct Args {
    pub threads: Vec<usize>,
    pub workers: usize,
    pub repeats: usize,
    pub scale_workers_to_threads: bool,
    pub full_load: bool,
    pub filter: Option<String>,
    pub category: Option<String>,
    pub list_matrix: bool,
    pub json_out: Option<String>,
}

pub fn parse_args() -> Args {
    let ncpu = std::thread::available_parallelism()
        .map(|n| n.get())
        .unwrap_or(8);
    let mut threads: Vec<usize> = vec![1, 2, 4, 6, 8, ncpu]
        .into_iter()
        .filter(|&t| t <= ncpu)
        .collect();
    threads.sort_unstable();
    threads.dedup();

    let mut workers = 8usize;
    let mut repeats = 3usize;
    let mut scale_workers_to_threads = false;
    let mut full_load = true;
    let mut filter = None;
    let mut category = None;
    let mut list_matrix = false;
    let mut json_out = None;

    let mut it = std::env::args().skip(1);
    while let Some(arg) = it.next() {
        match arg.as_str() {
            "--threads" => {
                let v = it.next().expect("--threads requires value");
                threads = v
                    .split(',')
                    .filter(|s| !s.is_empty())
                    .map(|s| {
                        s.trim()
                            .trim_start_matches('p')
                            .parse::<usize>()
                            .expect("invalid thread count")
                    })
                    .collect();
            }
            "--workers" => {
                workers = it
                    .next()
                    .expect("--workers requires value")
                    .parse()
                    .expect("invalid --workers");
            }
            "--repeats" => {
                repeats = it
                    .next()
                    .expect("--repeats requires value")
                    .parse()
                    .expect("invalid --repeats");
            }
            "--match-workers-to-max-threads" => {
                scale_workers_to_threads = true;
            }
            "--no-full-load" => {
                full_load = false;
            }
            "--filter" => {
                filter = Some(it.next().expect("--filter requires value"));
            }
            "--category" => {
                category = Some(it.next().expect("--category requires value"));
            }
            "--list-matrix" => {
                list_matrix = true;
            }
            "--json-out" => {
                json_out = Some(it.next().expect("--json-out requires value"));
            }
            "--help" | "-h" => {
                eprintln!(
                    "Usage: rust-smp-bench [--threads 1,2,4,6,8,12] [--workers 8] [--repeats 3] \
                     [--match-workers-to-max-threads] [--no-full-load] [--filter SUBSTR] \
                     [--category compute|scheduler|io|sync] [--list-matrix] [--json-out PATH]"
                );
                std::process::exit(0);
            }
            other => {
                eprintln!("Unknown argument: {other}");
                std::process::exit(2);
            }
        }
    }
    if scale_workers_to_threads {
        if let Some(&max_t) = threads.iter().max() {
            workers = max_t;
        }
    }
    Args {
        threads,
        workers,
        repeats,
        scale_workers_to_threads,
        full_load,
        filter,
        category,
        list_matrix,
        json_out,
    }
}
