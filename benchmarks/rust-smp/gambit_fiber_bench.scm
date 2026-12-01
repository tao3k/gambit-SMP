;;;============================================================================
;;; Phase C4-A: Paired 1:1 Gambit (gambit fiber) / (gambit effect) vs Rust Tokio
;;; 12-Core High-Order Benchmark Suite
;;;
;;; Workloads (exact 1:1 parameters with benchmarks/rust-smp/src/main.rs):
;;;   1. ht_effect_pingpong    : 12 pairs x 150 batches x 100 bounded-ch (cap=16) rounds
;;;   2. ht_generator_stream   : 12 lanes x 150 batches x 200 bounded-ch (cap=32) items
;;;   3. ht_fiber_fanout_100k  : 100 structured nurseries x 1000 yielding fibers = 100,000
;;;   4. lexa_cap_tail_12c     : 12 workers x 200 batches x 1000 O(1) Lexa perform-cap ops
;;;============================================================================

(##demand-module gambit/fiber)
(##demand-module gambit/effect)
(##demand-module srfi/230)
(import (gambit fiber))
(import (gambit effect))
(import (srfi 230))

(declare
  (standard-bindings)
  (extended-bindings)
  (block))

(c-declare "#include <sys/resource.h>")
(define get-peak-rss-mib
  (c-lambda () double
    "struct rusage r; getrusage(RUSAGE_SELF, &r);
#ifdef __APPLE__
     ___return((double)r.ru_maxrss / (1024.0 * 1024.0));
#else
     ___return((double)r.ru_maxrss / 1024.0);
#endif"))

(define (now-ns)
  (##current-time-nanoseconds))

(define (now-us)
  (fxquotient (##current-time-nanoseconds) 1000))

(define (vector-sort-fx! v)
  (let ((n (vector-length v)))
    (let loop ((i 1))
      (if (fx< i n)
          (let ((key (vector-ref v i)))
            (let inner ((j (fx- i 1)))
              (if (and (fx>= j 0) (fx> (vector-ref v j) key))
                  (begin
                    (vector-set! v (fx+ j 1) (vector-ref v j))
                    (inner (fx- j 1)))
                  (vector-set! v (fx+ j 1) key)))
            (loop (fx+ i 1)))))))

(define (percentile sorted-v p)
  (let* ((n (vector-length sorted-v))
         (idx (min (fx- n 1) (inexact->exact (floor (* p n))))))
    (vector-ref sorted-v idx)))

(define (report-result name workers total-ops elapsed-us samples s0 s1)
  (vector-sort-fx! samples)
  (let* ((ops-s (inexact->exact (round (/ (* total-ops 1000000.0) (max 1 elapsed-us)))))
         (cpu-s (/ (round (* 10000.0 (+ (- (f64vector-ref s1 0) (f64vector-ref s0 0))
                                        (- (f64vector-ref s1 1) (f64vector-ref s0 1)))))
                   10000.0))
         (gcs (inexact->exact (round (- (f64vector-ref s1 6) (f64vector-ref s0 6)))))
         (gc-ms (inexact->exact (round (* 1000.0 (- (f64vector-ref s1 5) (f64vector-ref s0 5))))))
         (rss (/ (round (* 10.0 (get-peak-rss-mib))) 10.0)))
    (display "[GAMBIT] ") (display name)
    (display " | w=") (display workers)
    (display " | work=") (display (/ (round (/ elapsed-us 100.0)) 10000.0)) (display "s")
    (display " | cpu=") (display cpu-s) (display "s")
    (display " | ops/s=") (display ops-s)
    (display " | p50=") (display (percentile samples 0.50)) (display "us")
    (display " | p95=") (display (percentile samples 0.95)) (display "us")
    (display " | p99=") (display (percentile samples 0.99)) (display "us")
    (display " | p99.9=") (display (percentile samples 0.999)) (display "us")
    (display " | max=") (display (percentile samples 1.00)) (display "us")
    (display " | gcs=") (display gcs)
    (display " | gc_ms=") (display gc-ms)
    (display " | rss=") (display rss) (display "MiB")
    (newline)))

(define bench-filter
  (let ((f (getenv "GAMBIT_BENCH_FILTER" "")))
    (if (string=? f "") #f f)))

(define (string-contains? haystack needle)
  (let ((hlen (string-length haystack))
        (nlen (string-length needle)))
    (if (fx= nlen 0)
        #t
        (let loop ((i 0))
          (if (fx> (fx+ i nlen) hlen)
              #f
              (let inner ((j 0))
                (if (fx= j nlen)
                    #t
                    (if (char=? (string-ref haystack (fx+ i j)) (string-ref needle j))
                        (inner (fx+ j 1))
                        (loop (fx+ i 1))))))))))

(define (bench-selected? name)
  (or (not bench-filter) (string-contains? name bench-filter)))

(define workers
  (let ((env (getenv "FIBER_WORKERS" "12")))
    (or (string->number env) 12)))

(define bench-cold-runtime?
  (equal? (getenv "BENCH_COLD_RUNTIME" "0") "1"))

(define *bench-runtime* #f)

(define (run-bench-fibers thunk w)
  (if (and *bench-runtime* (not bench-cold-runtime?))
      (fiber-runtime-block-on *bench-runtime* thunk)
      (run-fibers thunk workers: w)))

;;;----------------------------------------------------------------------------
;;; 1. ht_effect_pingpong (1:1 match with Rust Tokio mpsc::channel(16))

(define (bench-ht-effect-pingpong w)
  (let* ((pairs (max 1 w))
         (batches 150)
         (rounds 100)
         (total-rounds (fx* batches rounds))
         (samples (make-vector (fx* pairs batches) 0))
         (s0 (##process-statistics))
         (t0 (now-us)))
    (run-bench-fibers
     (lambda ()
       (with-nursery
        (lambda (n)
          (let ploop ((p 0))
            (if (fx< p pairs)
                (begin
                  (fiber-spawn
                   (lambda ()
                     (let ((c1 (make-fiber-channel 16))
                           (c2 (make-fiber-channel 16))
                           (base (fx* p batches)))
                       (with-nursery
                        (lambda (pn)
                          (fiber-spawn
                           (lambda ()
                             (let rloop ((i 0))
                               (if (fx< i total-rounds)
                                   (let ((v (fiber-recv! c1)))
                                     (fiber-send! c2 (fx+ v 1))
                                     (rloop (fx+ i 1))))))
                           pn)
                          (fiber-spawn
                           (lambda ()
                             (let bloop ((b 0) (acc 0))
                               (if (fx< b batches)
                                   (let ((bt0 (now-us)))
                                     (let iloop ((r 0) (a acc))
                                       (if (fx< r rounds)
                                           (begin
                                             (fiber-send! c1 (fx+ p r))
                                             (iloop (fx+ r 1) (fx+ a (fiber-recv! c2))))
                                           (begin
                                             (vector-set! samples (fx+ base b) (fx- (now-us) bt0))
                                             (bloop (fx+ b 1) a))))))))
                           pn)))))
                   n)
                  (ploop (fx+ p 1))))))))
     w)
    (let ((elapsed (fx- (now-us) t0))
          (s1 (##process-statistics)))
      (report-result "ht_effect_pingpong" w (* pairs total-rounds) elapsed samples s0 s1))))

;;;----------------------------------------------------------------------------
;;; 2. ht_generator_stream (1:1 match with Rust Tokio mpsc::channel(32))

(define (bench-ht-generator-stream w)
  (let* ((lanes (max 1 w))
         (batches 150)
         (items 200)
         (total-items (fx* batches items))
         (samples (make-vector (fx* lanes batches) 0))
         (s0 (##process-statistics))
         (t0 (now-us)))
    (run-bench-fibers
     (lambda ()
       (with-nursery
        (lambda (n)
          (let lloop ((lane 0))
            (if (fx< lane lanes)
                (begin
                  (fiber-spawn
                   (lambda ()
                     (let ((ch (make-fiber-channel 32))
                           (base (fx* lane batches)))
                       (with-nursery
                        (lambda (ln)
                          (fiber-spawn
                           (lambda ()
                             (let ploop ((i 0))
                               (if (fx< i total-items)
                                   (begin
                                     (fiber-send! ch (fx+ lane i))
                                     (ploop (fx+ i 1))))))
                           ln)
                          (fiber-spawn
                           (lambda ()
                             (let bloop ((b 0) (acc 0))
                               (if (fx< b batches)
                                   (let ((bt0 (now-us)))
                                     (let iloop ((i 0) (a acc))
                                       (if (fx< i items)
                                           (iloop (fx+ i 1) (fx+ a (fiber-recv! ch)))
                                           (begin
                                             (vector-set! samples (fx+ base b) (fx- (now-us) bt0))
                                             (bloop (fx+ b 1) a))))))))
                           ln)))))
                   n)
                  (lloop (fx+ lane 1))))))))
     w)
    (let ((elapsed (fx- (now-us) t0))
          (s1 (##process-statistics)))
      (report-result "ht_generator_stream" w (* lanes total-items) elapsed samples s0 s1))))

;;;----------------------------------------------------------------------------
;;; 2b. ht_generator_stream_batch16 (Stage M14 batched Vyukov ring channel, chunk=16)

(define (bench-ht-generator-stream-batch16 w)
  (let* ((lanes (max 1 w))
         (batches 150)
         (items 200)
         (total-items (fx* batches items))
         (samples (make-vector (fx* lanes batches) 0))
         (s0 (##process-statistics))
         (t0 (now-us)))
    (run-bench-fibers
     (lambda ()
       (with-nursery
        (lambda (n)
          (let lloop ((lane 0))
            (if (fx< lane lanes)
                (begin
                  (fiber-spawn
                   (lambda ()
                     (let ((ch (make-fiber-channel 32))
                           (base (fx* lane batches)))
                       (with-nursery
                        (lambda (ln)
                          (fiber-spawn
                           (lambda ()
                             (let ((sbuf (make-vector 16 0)))
                               (let ploop ((i 0))
                                 (if (fx< i total-items)
                                     (let ((chunk (min 16 (fx- total-items i))))
                                       (let fill ((j 0))
                                         (if (fx< j chunk)
                                             (begin
                                               (vector-set! sbuf j (fx+ lane (fx+ i j)))
                                               (fill (fx+ j 1)))))
                                       (fiber-send-batch! ch sbuf 0 chunk)
                                       (ploop (fx+ i chunk)))))))
                           ln)
                          (fiber-spawn
                           (lambda ()
                             (let ((rbuf (make-vector 16 #f)))
                               (let bloop ((b 0) (acc 0))
                                 (if (fx< b batches)
                                     (let ((bt0 (now-us)))
                                       (let iloop ((i 0) (a acc))
                                         (if (fx< i items)
                                             (let* ((want (min 16 (fx- items i)))
                                                    (k (fiber-recv-batch! ch rbuf 0 want)))
                                               (let sum ((j 0) (s a))
                                                 (if (fx< j k)
                                                     (sum (fx+ j 1) (fx+ s (vector-ref rbuf j)))
                                                     (iloop (fx+ i k) s))))
                                             (begin
                                               (vector-set! samples (fx+ base b) (fx- (now-us) bt0))
                                               (bloop (fx+ b 1) a)))))))))
                           ln)))))
                   n)
                  (lloop (fx+ lane 1))))))))
     w)
    (let ((elapsed (fx- (now-us) t0))
          (s1 (##process-statistics)))
      (report-result "ht_generator_stream_batch16" w (* lanes total-items) elapsed samples s0 s1))))

;;;----------------------------------------------------------------------------
;;; 3. ht_fiber_fanout_100k (100 nurseries x 1000 yielding fibers = 100,000)

(define (bench-ht-fiber-fanout-100k w)
  (let* ((nurseries 100)
         (per-nursery 1000)
         (completed (make-atomic-fxbox 0))
         (samples (make-vector nurseries 0))
         (s0 (##process-statistics))
         (t0 (now-us)))
    (run-bench-fibers
     (lambda ()
       (let nloop ((ni 0))
         (if (fx< ni nurseries)
             (let ((bt0 (now-us)))
               (with-nursery
                (lambda (n)
                  (let floop ((fi 0))
                    (if (fx< fi per-nursery)
                        (begin
                          (fiber-spawn
                           (lambda ()
                             (fiber-yield)
                             (atomic-fxbox+/fetch! completed 1))
                           n)
                          (floop (fx+ fi 1)))))))
               (vector-set! samples ni (fx- (now-us) bt0))
               (nloop (fx+ ni 1))))))
     w)
    (let ((elapsed (fx- (now-us) t0))
          (s1 (##process-statistics)))
      (if (not (fx= (atomic-fxbox-ref completed) (fx* nurseries per-nursery)))
          (error "fanout count mismatch" (atomic-fxbox-ref completed)))
      (report-result "ht_fiber_fanout_100k" w (* nurseries per-nursery) elapsed samples s0 s1))))

;;;----------------------------------------------------------------------------
;;; 4. lexa_cap_tail_12c (Lexa OOPSLA '24 O(1) Lexical Capability Fast Path)

(define (bench-lexa-cap-tail w)
  (let* ((batches 200)
         (batch-size 1000)
         (samples (make-vector (fx* w batches) 0))
         (s0 (##process-statistics))
         (t0 (now-us))
         (threads
          (let loop ((i 0) (acc '()))
            (if (fx= i w)
                acc
                (loop (fx+ i 1)
                      (cons
                       (thread-start!
                        (make-thread
                         (lambda ()
                           (let ((base (fx* i batches)))
                             (with-capability-handler add-cap
                               (tail: (x) (fx+ x 1))
                               (let bloop ((b 0))
                                 (if (fx< b batches)
                                     (let ((bt0 (now-us)))
                                       (let iloop ((k 0) (a 0))
                                         (if (fx< k batch-size)
                                             (iloop (fx+ k 1) (perform-cap add-cap a))
                                             a))
                                       (vector-set! samples (fx+ base b) (fx- (now-us) bt0))
                                       (bloop (fx+ b 1))))))))))
                       acc))))))
    (for-each thread-join! threads)
    (let ((elapsed (fx- (now-us) t0))
          (s1 (##process-statistics)))
      (report-result "lexa_cap_tail" w (* w batches batch-size) elapsed samples s0 s1))))

;;;----------------------------------------------------------------------------
;;; 5. ht_select_4ch_fanin (1:1 match with Rust tokio::select! 4-arm fan-in)

(define (bench-ht-select-4ch-fanin w)
  (let* ((lanes (max 1 w))
         (rounds 100)
         (per-ch 16)
         (target (fx* per-ch 4))
         (samples (make-vector (fx* lanes rounds) 0))
         (s0 (##process-statistics))
         (t0 (now-us)))
    (run-bench-fibers
     (lambda ()
       (with-nursery
        (lambda (n)
          (let lloop ((lane 0))
            (if (fx< lane lanes)
                (begin
                  (fiber-spawn
                   (lambda ()
                     (let ((base (fx* lane rounds)))
                       (let rloop ((r 0) (acc 0))
                         (if (fx< r rounds)
                             (let ((bt0 (now-us))
                                   (c0 (make-fiber-channel 16))
                                   (c1 (make-fiber-channel 16))
                                   (c2 (make-fiber-channel 16))
                                   (c3 (make-fiber-channel 16)))
                               (with-nursery
                                (lambda (rn)
                                  (fiber-spawn (lambda () (let lp ((i 0)) (if (fx< i per-ch) (begin (fiber-send! c0 i) (lp (fx+ i 1)))))) rn)
                                  (fiber-spawn (lambda () (let lp ((i 0)) (if (fx< i per-ch) (begin (fiber-send! c1 i) (lp (fx+ i 1)))))) rn)
                                  (fiber-spawn (lambda () (let lp ((i 0)) (if (fx< i per-ch) (begin (fiber-send! c2 i) (lp (fx+ i 1)))))) rn)
                                  (fiber-spawn (lambda () (let lp ((i 0)) (if (fx< i per-ch) (begin (fiber-send! c3 i) (lp (fx+ i 1)))))) rn)
                                  (let glp ((got 0) (a acc))
                                    (if (fx< got target)
                                        (let ((v (fiber-select
                                                   (recv: c0 (x) x)
                                                   (recv: c1 (x) x)
                                                   (recv: c2 (x) x)
                                                   (recv: c3 (x) x))))
                                          (glp (fx+ got 1) (fx+ a (fx+ v lane))))
                                        (set! acc a)))))
                               (vector-set! samples (fx+ base r) (fx- (now-us) bt0))
                               (rloop (fx+ r 1) acc))))))
                   n)
                  (lloop (fx+ lane 1))))))))
     w)
    (let ((elapsed (fx- (now-us) t0))
          (s1 (##process-statistics)))
      (report-result "ht_select_4ch_fanin" w (* lanes rounds target) elapsed samples s0 s1))))

;;;----------------------------------------------------------------------------
;;; 6. ht_async_tcp_echo (1:1 match with Rust tokio::net 32 conns x 500 64B RPCs)

(define (tcp-read-exact! stream buf len)
  (fx= (fiber-tcp-read-exact! stream buf 0 len) len))

(define (bench-ht-async-tcp-echo w)
  (let* ((conns 32)
         (rpcs 500)
         (msg-len 64)
         (samples (make-vector (fx* conns rpcs) 0))
         (s0 (##process-statistics))
         (t0 (now-us)))
    (run-bench-fibers
     (lambda ()
       (with-fiber-tcp-listener
        "127.0.0.1" 0
        (lambda (listener)
          (let ((port (fiber-tcp-listener-port listener)))
            (with-nursery
             (lambda (n)
               (fiber-spawn
                (lambda ()
                  (with-nursery
                   (lambda (sn)
                     (let alp ((i 0))
                       (if (fx< i conns)
                           (let ((conn (fiber-tcp-accept! listener)))
                             (fiber-spawn
                              (lambda ()
                                (with-fiber-tcp-stream
                                 conn
                                 (lambda (s)
                                   (let ((buf (make-u8vector msg-len 0)))
                                     (let elp ()
                                       (if (tcp-read-exact! s buf msg-len)
                                           (begin
                                             (fiber-tcp-write-all! s buf 0 msg-len)
                                             (elp))))))))
                              sn)
                             (alp (fx+ i 1))))))))
                n)
               (let clp ((cid 0))
                 (if (fx< cid conns)
                     (begin
                       (fiber-spawn
                        (lambda ()
                          (with-fiber-tcp-stream
                           (fiber-tcp-connect! "127.0.0.1" port)
                           (lambda (s)
                             (let ((tx (make-u8vector msg-len 0))
                                   (rx (make-u8vector msg-len 0))
                                   (base (fx* cid rpcs)))
                               (let fill ((i 0))
                                 (if (fx< i msg-len)
                                     (begin
                                       (u8vector-set! tx i (fxand (fx+ cid i) 255))
                                       (fill (fx+ i 1)))))
                               (let rlp ((r 0))
                                 (if (fx< r rpcs)
                                     (begin
                                       (u8vector-set! tx 0 (fxand r 255))
                                       (let ((rt0 (now-us)))
                                         (fiber-tcp-write-all! s tx 0 msg-len)
                                         (tcp-read-exact! s rx msg-len)
                                         (vector-set! samples (fx+ base r) (fx- (now-us) rt0)))
                                       (rlp (fx+ r 1)))))))))
                        n)
                       (clp (fx+ cid 1)))))))))))
     w)
    (let ((elapsed (fx- (now-us) t0))
          (s1 (##process-statistics)))
      (report-result "ht_async_tcp_echo" w (* conns rpcs) elapsed samples s0 s1))))

;;;----------------------------------------------------------------------------
;;; 7. ht_async_tcp_stream (1:1 match with Rust tokio::net 8 streams x 2 MiB)

(define (bench-ht-async-tcp-stream w)
  (let* ((streams 8)
         (chunk-len 16384)
         (chunks 128)
         (bytes-per-stream (fx* chunk-len chunks))
         (samples (make-vector streams 0))
         (s0 (##process-statistics))
         (t0 (now-us)))
    (run-bench-fibers
     (lambda ()
       (with-fiber-tcp-listener
        "127.0.0.1" 0
        (lambda (listener)
          (let ((port (fiber-tcp-listener-port listener)))
            (with-nursery
             (lambda (n)
               (fiber-spawn
                (lambda ()
                  (with-nursery
                   (lambda (sn)
                     (let alp ((i 0))
                       (if (fx< i streams)
                           (let ((conn (fiber-tcp-accept! listener)))
                             (fiber-spawn
                              (lambda ()
                                (with-fiber-tcp-stream
                                 conn
                                 (lambda (s)
                                   (let ((buf (make-u8vector chunk-len 0)))
                                     (let rlp ((got 0))
                                       (if (fx< got bytes-per-stream)
                                           (let ((k (fiber-tcp-read! s buf 0 chunk-len)))
                                             (if (fx> k 0)
                                                 (rlp (fx+ got k))))))))))
                              sn)
                             (alp (fx+ i 1))))))))
                n)
               (let clp ((sid 0))
                 (if (fx< sid streams)
                     (begin
                       (fiber-spawn
                        (lambda ()
                          (with-fiber-tcp-stream
                           (fiber-tcp-connect! "127.0.0.1" port)
                           (lambda (s)
                             (let ((chunk (make-u8vector chunk-len (fxand (fx+ sid 1) 255)))
                                   (st0 (now-us)))
                               (let wlp ((c 0))
                                 (if (fx< c chunks)
                                     (begin
                                       (fiber-tcp-write-all! s chunk 0 chunk-len)
                                       (wlp (fx+ c 1)))))
                               (vector-set! samples sid (fx- (now-us) st0))))))
                        n)
                       (clp (fx+ sid 1)))))))))))
     w)
    (let ((elapsed (fx- (now-us) t0))
          (s1 (##process-statistics)))
      (report-result "ht_async_tcp_stream" w (* streams bytes-per-stream) elapsed samples s0 s1))))

;;;----------------------------------------------------------------------------
;;; 7b. ht_async_pipe_pingpong (1:1 match with Rust tokio::net::unix::pipe W x 1000 x 64B)

(define (fd-read-exact! fd buf len)
  (fx= (fiber-fd-read-exact! fd buf 0 len) len))

(define (fd-write-all! fd buf len)
  (fx= (fiber-fd-write-all! fd buf 0 len) len))

(define (bench-ht-async-pipe-pingpong w)
  (let* ((lanes (max 1 w))
         (rounds 1000)
         (msg-len 64)
         (samples (make-vector (fx* lanes rounds) 0))
         (s0 (##process-statistics))
         (t0 (now-us)))
    (run-bench-fibers
     (lambda ()
       (with-nursery
        (lambda (n)
          (let lloop ((lane 0))
            (if (fx< lane lanes)
                (begin
                  (fiber-spawn
                   (lambda ()
                     (let* ((p1 (fiber-pipe))
                            (p2 (fiber-pipe))
                            (r1 (car p1)) (w1 (cdr p1))
                            (r2 (car p2)) (w2 (cdr p2))
                            (base (fx* lane rounds)))
                       (with-finally
                        (lambda ()
                          (with-nursery
                           (lambda (pn)
                             (fiber-spawn
                              (lambda ()
                                (let ((buf (make-u8vector msg-len 0)))
                                  (let rlp ((i 0))
                                    (if (fx< i rounds)
                                        (begin
                                          (fd-read-exact! r1 buf msg-len)
                                          (u8vector-set! buf 0 (fxand (fx+ (u8vector-ref buf 0) 1) 255))
                                          (fd-write-all! w2 buf msg-len)
                                          (rlp (fx+ i 1)))))))
                              pn)
                             (fiber-spawn
                              (lambda ()
                                (let ((tx (make-u8vector msg-len 0))
                                      (rx (make-u8vector msg-len 0)))
                                  (let fill ((i 0))
                                    (if (fx< i msg-len)
                                        (begin
                                          (u8vector-set! tx i (fxand (fx+ lane i) 255))
                                          (fill (fx+ i 1)))))
                                  (let ilp ((r 0))
                                    (if (fx< r rounds)
                                        (begin
                                          (u8vector-set! tx 0 (fxand r 255))
                                          (let ((rt0 (now-us)))
                                            (fd-write-all! w1 tx msg-len)
                                            (fd-read-exact! r2 rx msg-len)
                                            (vector-set! samples (fx+ base r) (fx- (now-us) rt0)))
                                          (ilp (fx+ r 1)))))))
                              pn))))
                        (lambda ()
                          (fiber-fd-close! r1)
                          (fiber-fd-close! w1)
                          (fiber-fd-close! r2)
                          (fiber-fd-close! w2)))))
                   n)
                  (lloop (fx+ lane 1))))))))
     w)
    (let ((elapsed (fx- (now-us) t0))
          (s1 (##process-statistics)))
      (report-result "ht_async_pipe_pingpong" w (* lanes rounds) elapsed samples s0 s1))))

;;;----------------------------------------------------------------------------
;;; 7c. ht_async_tcp_fanout_128 (1:1 match with Rust tokio::net 128 conns x 100 256B RPCs)

(define (bench-ht-async-tcp-fanout-128 w)
  (let* ((conns 128)
         (rpcs 100)
         (msg-len 256)
         (samples (make-vector (fx* conns rpcs) 0))
         (s0 (##process-statistics))
         (t0 (now-us)))
    (run-bench-fibers
     (lambda ()
       (with-fiber-tcp-listener
        "127.0.0.1" 0
        (lambda (listener)
          (let ((port (fiber-tcp-listener-port listener)))
            (with-nursery
             (lambda (n)
               (fiber-spawn
                (lambda ()
                  (with-nursery
                   (lambda (sn)
                     (let alp ((i 0))
                       (if (fx< i conns)
                           (let ((conn (fiber-tcp-accept! listener)))
                             (fiber-spawn
                              (lambda ()
                                (with-fiber-tcp-stream
                                 conn
                                 (lambda (s)
                                   (let ((buf (make-u8vector msg-len 0)))
                                     (let elp ()
                                       (if (tcp-read-exact! s buf msg-len)
                                           (begin
                                             (fiber-tcp-write-all! s buf 0 msg-len)
                                             (elp))))))))
                              sn)
                             (alp (fx+ i 1))))))))
                n)
               (let clp ((cid 0))
                 (if (fx< cid conns)
                     (begin
                       (fiber-spawn
                        (lambda ()
                          (with-fiber-tcp-stream
                           (fiber-tcp-connect! "127.0.0.1" port)
                           (lambda (s)
                             (let ((tx (make-u8vector msg-len 0))
                                   (rx (make-u8vector msg-len 0))
                                   (base (fx* cid rpcs)))
                               (let fill ((i 0))
                                 (if (fx< i msg-len)
                                     (begin
                                       (u8vector-set! tx i (fxand (fx+ cid i) 255))
                                       (fill (fx+ i 1)))))
                               (let rlp ((r 0))
                                 (if (fx< r rpcs)
                                     (begin
                                       (u8vector-set! tx 0 (fxand r 255))
                                       (let ((rt0 (now-us)))
                                         (fiber-tcp-write-all! s tx 0 msg-len)
                                         (tcp-read-exact! s rx msg-len)
                                         (vector-set! samples (fx+ base r) (fx- (now-us) rt0)))
                                       (rlp (fx+ r 1)))))))))
                        n)
                       (clp (fx+ cid 1)))))))))
        256))
     w)
    (let ((elapsed (fx- (now-us) t0))
          (s1 (##process-statistics)))
      (report-result "ht_async_tcp_fanout_128" w (* conns rpcs) elapsed samples s0 s1))))

;;;----------------------------------------------------------------------------
;;; 7d. ht_async_tcp_select_mux (1:1 match with Rust 8 lanes x 4-socket tokio::select!)

(define (bench-ht-async-tcp-select-mux w)
  (let* ((lanes 8)
         (msgs-per-sock 50)
         (msg-len 64)
         (target-bytes (fx* 4 (fx* msgs-per-sock msg-len)))
         (samples (make-vector lanes 0))
         (s0 (##process-statistics))
         (t0 (now-us)))
    (run-bench-fibers
     (lambda ()
       (with-nursery
        (lambda (n)
          (let lloop ((lane 0))
            (if (fx< lane lanes)
                (begin
                  (fiber-spawn
                   (lambda ()
                     (with-fiber-tcp-listener
                      "127.0.0.1" 0
                      (lambda (listener)
                        (let ((port (fiber-tcp-listener-port listener)))
                          (with-nursery
                           (lambda (ln)
                             (let slp ((sidx 0))
                               (if (fx< sidx 4)
                                   (begin
                                     (fiber-spawn
                                      (lambda ()
                                        (with-fiber-tcp-stream
                                         (fiber-tcp-connect! "127.0.0.1" port)
                                         (lambda (s)
                                           (let ((msg (make-u8vector msg-len 0)))
                                             (let fill ((i 0))
                                               (if (fx< i msg-len)
                                                   (begin
                                                     (u8vector-set! msg i (fxand (fx+ lane (fx+ sidx i)) 255))
                                                     (fill (fx+ i 1)))))
                                             (let mlp ((m 0))
                                               (if (fx< m msgs-per-sock)
                                                   (begin
                                                     (u8vector-set! msg 0 (fxand m 255))
                                                     (fiber-tcp-write-all! s msg 0 msg-len)
                                                     (fiber-yield)
                                                     (mlp (fx+ m 1)))))))))
                                      ln)
                                     (slp (fx+ sidx 1)))))
                             (let* ((s0s (fiber-tcp-accept! listener))
                                    (s1s (fiber-tcp-accept! listener))
                                    (s2s (fiber-tcp-accept! listener))
                                    (s3s (fiber-tcp-accept! listener)))
                               (with-finally
                                (lambda ()
                                  (let ((lt0 (now-us))
                                        (active (list (cons 'recv s0s)
                                                      (cons 'recv s1s)
                                                      (cons 'recv s2s)
                                                      (cons 'recv s3s))))
                                    (let rlp ((got 0) (ops active))
                                      (if (and (fx< got target-bytes) (pair? ops))
                                          (call-with-values
                                           (lambda () (fiber-select-ops ops))
                                           (lambda (idx chunk)
                                             (if (eof-object? chunk)
                                                 (let rm ((xs ops) (i 0) (acc '()))
                                                   (if (null? xs)
                                                       (rlp got (reverse acc))
                                                       (if (fx= i idx)
                                                           (rm (cdr xs) (fx+ i 1) acc)
                                                           (rm (cdr xs) (fx+ i 1) (cons (car xs) acc)))))
                                                 (rlp (fx+ got (u8vector-length chunk)) ops))))
                                          (begin
                                            (if (not (fx= got target-bytes))
                                                (error "tcp select mux bytes mismatch" got target-bytes))
                                            (vector-set! samples lane (fx- (now-us) lt0)))))))
                                (lambda ()
                                  (fiber-tcp-close! s0s)
                                  (fiber-tcp-close! s1s)
                                  (fiber-tcp-close! s2s)
                                  (fiber-tcp-close! s3s))))))))))
                   n)
                  (lloop (fx+ lane 1))))))))
     w)
    (let ((elapsed (fx- (now-us) t0))
          (s1 (##process-statistics)))
      (report-result "ht_async_tcp_select_mux" w (* lanes 4 msgs-per-sock) elapsed samples s0 s1))))

;;;----------------------------------------------------------------------------
;;; 7e. ht_async_udp_echo (1:1 match with Rust tokio::net::UdpSocket W x 500 x 64B)

(define (bench-ht-async-udp-echo w)
  (let* ((lanes (max 1 w))
         (rounds 500)
         (msg-len 64)
         (samples (make-vector (fx* lanes rounds) 0))
         (s0 (##process-statistics))
         (t0 (now-us)))
    (run-bench-fibers
     (lambda ()
       (with-nursery
        (lambda (n)
          (let lloop ((lane 0))
            (if (fx< lane lanes)
                (begin
                  (fiber-spawn
                   (lambda ()
                     (with-fiber-udp-socket
                      "127.0.0.1" 0
                      (lambda (srv)
                        (with-fiber-udp-socket
                         "127.0.0.1" 0
                         (lambda (cli)
                           (let ((sport (fiber-udp-socket-port srv))
                                 (base (fx* lane rounds)))
                             (with-nursery
                              (lambda (un)
                                (fiber-spawn
                                 (lambda ()
                                   (let ((buf (make-u8vector msg-len 0)))
                                     (let rlp ((i 0))
                                       (if (fx< i rounds)
                                           (begin
                                             (call-with-values
                                              (lambda () (fiber-udp-recv-from! srv buf 0 msg-len))
                                              (lambda (k h p)
                                                (u8vector-set! buf 0 (fxand (fx+ (u8vector-ref buf 0) 1) 255))
                                                (fiber-udp-send-to! srv buf h p 0 k)))
                                             (rlp (fx+ i 1)))))))
                                 un)
                                (fiber-spawn
                                 (lambda ()
                                   (let ((tx (make-u8vector msg-len 0))
                                         (rx (make-u8vector msg-len 0)))
                                     (let fill ((i 0))
                                       (if (fx< i msg-len)
                                           (begin
                                             (u8vector-set! tx i (fxand (fx+ lane i) 255))
                                             (fill (fx+ i 1)))))
                                     (let ilp ((r 0))
                                       (if (fx< r rounds)
                                           (begin
                                             (u8vector-set! tx 0 (fxand r 255))
                                             (let ((rt0 (now-us)))
                                               (fiber-udp-send-to! cli tx "127.0.0.1" sport 0 msg-len)
                                               (call-with-values
                                                (lambda () (fiber-udp-recv-from! cli rx 0 msg-len))
                                                (lambda (k h p)
                                                  (vector-set! samples (fx+ base r) (fx- (now-us) rt0)))))
                                             (ilp (fx+ r 1)))))))
                                 un)))))))))
                   n)
                  (lloop (fx+ lane 1))))))))
     w)
    (let ((elapsed (fx- (now-us) t0))
          (s1 (##process-statistics)))
      (report-result "ht_async_udp_echo" w (* lanes rounds) elapsed samples s0 s1))))

;;;----------------------------------------------------------------------------
;;; 7f. ht_async_unix_echo (1:1 match with Rust tokio::net::UnixStream 32 conns x 500 64B RPCs)

(define (unix-read-exact! stream buf len)
  (fx= (fiber-unix-read-exact! stream buf 0 len) len))

(define (bench-ht-async-unix-echo w)
  (let* ((conns 32)
         (rpcs 500)
         (msg-len 64)
         (samples (make-vector (fx* conns rpcs) 0))
         (upath (string-append "/tmp/gf-bench-unix-"
                               (number->string (inexact->exact (floor (* (real-time) 10000))))
                               ".sock"))
         (s0 (##process-statistics))
         (t0 (now-us)))
    (with-exception-catcher (lambda (_) #!void) (lambda () (delete-file upath)))
    (run-bench-fibers
     (lambda ()
       (with-fiber-unix-listener
        upath
        (lambda (listener)
          (with-nursery
           (lambda (n)
             (fiber-spawn
              (lambda ()
                (with-nursery
                 (lambda (sn)
                   (let alp ((i 0))
                     (if (fx< i conns)
                         (let ((conn (fiber-unix-accept! listener)))
                           (fiber-spawn
                            (lambda ()
                              (with-fiber-unix-stream
                               conn
                               (lambda (s)
                                 (let ((buf (make-u8vector msg-len 0)))
                                   (let elp ()
                                     (if (unix-read-exact! s buf msg-len)
                                         (begin
                                           (fiber-unix-write-all! s buf 0 msg-len)
                                           (elp))))))))
                            sn)
                           (alp (fx+ i 1))))))))
              n)
             (let clp ((cid 0))
               (if (fx< cid conns)
                   (begin
                     (fiber-spawn
                      (lambda ()
                        (with-fiber-unix-stream
                         (fiber-unix-connect! upath)
                         (lambda (s)
                           (let ((tx (make-u8vector msg-len 0))
                                 (rx (make-u8vector msg-len 0))
                                 (base (fx* cid rpcs)))
                             (let fill ((i 0))
                               (if (fx< i msg-len)
                                   (begin
                                     (u8vector-set! tx i (fxand (fx+ cid i) 255))
                                     (fill (fx+ i 1)))))
                             (let rlp ((r 0))
                               (if (fx< r rpcs)
                                   (begin
                                     (u8vector-set! tx 0 (fxand r 255))
                                     (let ((rt0 (now-us)))
                                       (fiber-unix-write-all! s tx 0 msg-len)
                                       (unix-read-exact! s rx msg-len)
                                       (vector-set! samples (fx+ base r) (fx- (now-us) rt0)))
                                     (rlp (fx+ r 1)))))))))
                      n)
                     (clp (fx+ cid 1))))))))))
     w)
    (let ((elapsed (fx- (now-us) t0))
          (s1 (##process-statistics)))
      (report-result "ht_async_unix_echo" w (* conns rpcs) elapsed samples s0 s1))))

;;;----------------------------------------------------------------------------
;;; 7g. ht_async_buf_lines (1:1 match with Rust tokio::io::BufReader::read_line + BufWriter)
;;;     16 concurrent loopback TCP connections x 500 64-byte \n-terminated lines

(define (bench-ht-async-buf-lines w)
  (let* ((conns 16)
         (lines 500)
         (samples (make-vector (fx* conns lines) 0))
         (payload (string-append (make-string 63 #\a) "\n"))
         (s0 (##process-statistics))
         (t0 (now-us)))
    (run-bench-fibers
     (lambda ()
       (with-fiber-tcp-listener
        "127.0.0.1" 0
        (lambda (listener)
          (let ((port (fiber-tcp-listener-port listener)))
            (with-nursery
             (lambda (n)
               (fiber-spawn
                (lambda ()
                  (with-nursery
                   (lambda (sn)
                     (let alp ((i 0))
                       (if (fx< i conns)
                           (let ((conn (fiber-tcp-accept! listener)))
                             (fiber-spawn
                              (lambda ()
                                (call-with-values
                                 (lambda () (fiber-tcp-split conn))
                                 (lambda (rd wr)
                                   (with-fiber-stream-reader
                                    rd
                                    (lambda (r)
                                      (with-fiber-stream-writer
                                       wr
                                       (lambda (w2)
                                         (let ((br (make-fiber-buf-reader r 8192))
                                               (bw (make-fiber-buf-writer w2 8192)))
                                           (let elp ()
                                             (let ((line (fiber-buf-read-line! br)))
                                               (if (not (eof-object? line))
                                                   (begin
                                                     (fiber-buf-write-string! bw line)
                                                     (fiber-buf-write-string! bw "\n")
                                                     (fiber-buf-flush! bw)
                                                     (elp)))))))))))))
                              sn)
                             (alp (fx+ i 1))))))))
                n)
               (let clp ((cid 0))
                 (if (fx< cid conns)
                     (begin
                       (fiber-spawn
                        (lambda ()
                          (call-with-values
                           (lambda () (fiber-tcp-split (fiber-tcp-connect! "127.0.0.1" port)))
                           (lambda (rd wr)
                             (with-fiber-stream-reader
                              rd
                              (lambda (r)
                                (with-fiber-stream-writer
                                 wr
                                 (lambda (w2)
                                   (let ((br (make-fiber-buf-reader r 8192))
                                         (bw (make-fiber-buf-writer w2 8192))
                                         (base (fx* cid lines)))
                                     (let rlp ((i 0))
                                       (if (fx< i lines)
                                           (let ((rt0 (now-us)))
                                             (fiber-buf-write-string! bw payload)
                                             (fiber-buf-flush! bw)
                                             (let ((got (fiber-buf-read-line! br)))
                                               (if (or (eof-object? got) (not (fx= (string-length got) 63)))
                                                   (error "buf-lines mismatch" got)))
                                             (vector-set! samples (fx+ base i) (fx- (now-us) rt0))
                                             (rlp (fx+ i 1)))))))))))))
                        n)
                       (clp (fx+ cid 1)))))))))
        128))
     w)
    (let ((elapsed (fx- (now-us) t0))
          (s1 (##process-statistics)))
      (report-result "ht_async_buf_lines" w (* conns lines) elapsed samples s0 s1))))

;;;----------------------------------------------------------------------------
;;; 7h. ht_async_bidir_copy (1:1 match with Rust tokio::io::copy_bidirectional)
;;;     8 concurrent full-duplex TCP proxy lanes x 256 KiB each direction (4 MiB total)

(define (bench-ht-async-bidir-copy w)
  (let* ((lanes 8)
         (half-bytes (* 256 1024))
         (chunk 16384)
         (samples (make-vector lanes 0))
         (s0 (##process-statistics))
         (t0 (now-us)))
    (run-bench-fibers
     (lambda ()
       (with-fiber-tcp-listener
        "127.0.0.1" 0
        (lambda (backend-ln)
          (with-fiber-tcp-listener
           "127.0.0.1" 0
           (lambda (proxy-ln)
             (let ((bport (fiber-tcp-listener-port backend-ln))
                   (pport (fiber-tcp-listener-port proxy-ln)))
               (with-nursery
                (lambda (n)
                  ;; Backend accept loop
                  (fiber-spawn
                   (lambda ()
                     (with-nursery
                      (lambda (bn)
                        (let alp ((i 0))
                          (if (fx< i lanes)
                              (let ((conn (fiber-tcp-accept! backend-ln)))
                                (fiber-spawn
                                 (lambda ()
                                   (with-fiber-tcp-stream
                                    conn
                                    (lambda (s)
                                      (let ((buf (make-u8vector chunk 0))
                                            (rep (make-u8vector chunk 90)))
                                        (let rlp ((got 0))
                                          (let ((k (fiber-tcp-read! s buf 0 chunk)))
                                            (if (fx> k 0)
                                                (rlp (fx+ got k))
                                                (if (not (fx= got half-bytes))
                                                    (error "bidir backend bytes mismatch" got)))))
                                        (let wlp ((sent 0))
                                          (if (fx< sent half-bytes)
                                              (let ((k (min chunk (fx- half-bytes sent))))
                                                (fiber-tcp-write-all! s rep 0 k)
                                                (wlp (fx+ sent k)))))
                                        (fiber-tcp-shutdown! s 'write)))))
                                 bn)
                                (alp (fx+ i 1))))))))
                   n)
                  ;; Proxy accept loop running fiber-io-copy-bidirectional!
                  (fiber-spawn
                   (lambda ()
                     (with-nursery
                      (lambda (pn)
                        (let alp ((i 0))
                          (if (fx< i lanes)
                              (let ((cli-s (fiber-tcp-accept! proxy-ln)))
                                (fiber-spawn
                                 (lambda ()
                                   (with-fiber-tcp-stream
                                    cli-s
                                    (lambda (cs)
                                      (with-fiber-tcp-stream
                                       (fiber-tcp-connect! "127.0.0.1" bport)
                                       (lambda (bs)
                                         (call-with-values
                                          (lambda () (fiber-io-copy-bidirectional! cs bs chunk))
                                          (lambda (nab nba)
                                            (if (or (not (fx= nab half-bytes))
                                                    (not (fx= nba half-bytes)))
                                                (error "bidir proxy mismatch" nab nba)))))))))
                                 pn)
                                (alp (fx+ i 1))))))))
                   n)
                  ;; Client lanes
                  (let clp ((lane 0))
                    (if (fx< lane lanes)
                        (begin
                          (fiber-spawn
                           (lambda ()
                             (with-fiber-tcp-stream
                              (fiber-tcp-connect! "127.0.0.1" pport)
                              (lambda (s)
                                (let ((req (make-u8vector chunk (fxand (fx+ lane 1) 255)))
                                      (rx (make-u8vector chunk 0))
                                      (lt0 (now-us)))
                                  (let wlp ((sent 0))
                                    (if (fx< sent half-bytes)
                                        (let ((k (min chunk (fx- half-bytes sent))))
                                          (fiber-tcp-write-all! s req 0 k)
                                          (wlp (fx+ sent k)))))
                                  (fiber-tcp-shutdown! s 'write)
                                  (let rlp ((got 0))
                                    (if (fx< got half-bytes)
                                        (let ((k (fiber-tcp-read! s rx 0 chunk)))
                                          (if (fx> k 0)
                                              (rlp (fx+ got k))
                                              (error "bidir cli short read" got)))))
                                  (vector-set! samples lane (fx- (now-us) lt0))))))
                           n)
                          (clp (fx+ lane 1)))))))))
           128))
        128))
     w)
    (let ((elapsed (fx- (now-us) t0))
          (s1 (##process-statistics)))
      (report-result "ht_async_bidir_copy" w (* lanes 2 half-bytes) elapsed samples s0 s1))))

;;;----------------------------------------------------------------------------
;;; 7i. ht_async_ipv6_tcp_echo (1:1 match with Rust tokio::net::TcpListener::bind("[::1]:0"))
;;;     32 concurrent IPv6 (::1) loopback TCP connections x 500 64B RPCs

(define (bench-ht-async-ipv6-tcp-echo w)
  (let* ((conns 32)
         (rpcs 500)
         (msg-len 64)
         (samples (make-vector (fx* conns rpcs) 0))
         (s0 (##process-statistics))
         (t0 (now-us)))
    (run-bench-fibers
     (lambda ()
       (with-fiber-tcp-listener
        "::1" 0
        (lambda (listener)
          (let ((port (fiber-tcp-listener-port listener)))
            (with-nursery
             (lambda (n)
               (fiber-spawn
                (lambda ()
                  (with-nursery
                   (lambda (sn)
                     (let alp ((i 0))
                       (if (fx< i conns)
                           (let ((conn (fiber-tcp-accept! listener)))
                             (fiber-spawn
                              (lambda ()
                                (with-fiber-tcp-stream
                                 conn
                                 (lambda (s)
                                   (let ((buf (make-u8vector msg-len 0)))
                                     (let elp ()
                                       (if (tcp-read-exact! s buf msg-len)
                                           (begin
                                             (fiber-tcp-write-all! s buf 0 msg-len)
                                             (elp))))))))
                              sn)
                             (alp (fx+ i 1))))))))
                n)
               (let clp ((cid 0))
                 (if (fx< cid conns)
                     (begin
                       (fiber-spawn
                        (lambda ()
                          (with-fiber-tcp-stream
                           (fiber-tcp-connect! "::1" port)
                           (lambda (s)
                             (let ((tx (make-u8vector msg-len 0))
                                   (rx (make-u8vector msg-len 0))
                                   (base (fx* cid rpcs)))
                               (let fill ((i 0))
                                 (if (fx< i msg-len)
                                     (begin
                                       (u8vector-set! tx i (fxand (fx+ cid i) 255))
                                       (fill (fx+ i 1)))))
                               (let rlp ((r 0))
                                 (if (fx< r rpcs)
                                     (begin
                                       (u8vector-set! tx 0 (fxand r 255))
                                       (let ((rt0 (now-us)))
                                         (fiber-tcp-write-all! s tx 0 msg-len)
                                         (tcp-read-exact! s rx msg-len)
                                         (vector-set! samples (fx+ base r) (fx- (now-us) rt0)))
                                       (rlp (fx+ r 1)))))))))
                        n)
                       (clp (fx+ cid 1)))))))))
        128))
     w)
    (let ((elapsed (fx- (now-us) t0))
          (s1 (##process-statistics)))
      (report-result "ht_async_ipv6_tcp_echo" w (* conns rpcs) elapsed samples s0 s1))))

;;;----------------------------------------------------------------------------
;;; 7j. ht_async_dns_resolve (1:1 match with Rust tokio::net::lookup_host("localhost:80"))
;;;     32 concurrent fibers x 20 non-blocking DNS lookups (640 total)

(define (bench-ht-async-dns-resolve w)
  (let* ((tasks 32)
         (rounds 20)
         (samples (make-vector (fx* tasks rounds) 0))
         (s0 (##process-statistics))
         (t0 (now-us)))
    (run-bench-fibers
     (lambda ()
       (with-nursery
        (lambda (n)
          (let tlp ((tid 0))
            (if (fx< tid tasks)
                (begin
                  (fiber-spawn
                   (lambda ()
                     (let ((base (fx* tid rounds)))
                       (let rlp ((r 0))
                         (if (fx< r rounds)
                             (let ((rt0 (now-us)))
                               (let ((res (fiber-resolve-host! "localhost")))
                                 (if (null? res) (error "dns empty"))
                                 (vector-set! samples (fx+ base r) (fx- (now-us) rt0)))
                               (rlp (fx+ r 1)))))))
                   n)
                  (tlp (fx+ tid 1))))))))
     w)
    (let ((elapsed (fx- (now-us) t0))
          (s1 (##process-statistics)))
      (report-result "ht_async_dns_resolve" w (* tasks rounds) elapsed samples s0 s1))))

;;;----------------------------------------------------------------------------
;;; 8. ht_spawn_blocking_4k (1:1 match with Rust tokio::task::spawn_blocking 64x64)

(define (bench-ht-spawn-blocking-4k w)
  (let* ((batches 64)
         (per-batch 64)
         (samples (make-vector batches 0))
         (s0 (##process-statistics))
         (t0 (now-us)))
    (run-bench-fibers
     (lambda ()
       (let blp ((b 0) (acc 0))
         (if (fx< b batches)
             (let ((bt0 (now-us))
                   (tasks (make-vector per-batch #f)))
               (let slp ((i 0))
                 (if (fx< i per-batch)
                     (let ((x (fx+ (fx* b per-batch) i)))
                       (vector-set! tasks i (fiber-spawn-blocking (lambda () (fx+ (fx* x 3) 1))))
                       (slp (fx+ i 1)))))
               (let jlp ((i 0) (a acc))
                 (if (fx< i per-batch)
                     (jlp (fx+ i 1) (fx+ a (fiber-await (vector-ref tasks i))))
                     (begin
                       (vector-set! samples b (fx- (now-us) bt0))
                       (blp (fx+ b 1) a))))))))
     w)
    (let ((elapsed (fx- (now-us) t0))
          (s1 (##process-statistics)))
      (report-result "ht_spawn_blocking_4k" w (* batches per-batch) elapsed samples s0 s1))))

;;;----------------------------------------------------------------------------
;;; 9. ht_sem_fast (1:1 match with Rust tokio::sync::Semaphore W x 200,000)

(define (bench-ht-sem-fast w)
  (let* ((lanes (max 1 w))
         (batches 20)
         (per-batch 10000)
         (samples (make-vector (fx* lanes batches) 0))
         (s0 (##process-statistics))
         (t0 (now-us)))
    (run-bench-fibers
     (lambda ()
       (with-nursery
        (lambda (n)
          (let lloop ((lane 0))
            (if (fx< lane lanes)
                (begin
                  (fiber-spawn
                   (lambda ()
                     (let ((sem (make-fiber-semaphore 1))
                           (base (fx* lane batches)))
                       (let blp ((b 0))
                         (if (fx< b batches)
                             (let ((bt0 (now-us)))
                               (let ilp ((i 0))
                                 (if (fx< i per-batch)
                                     (begin
                                       (fiber-semaphore-try-acquire! sem)
                                       (fiber-semaphore-release! sem)
                                       (ilp (fx+ i 1)))))
                               (vector-set! samples (fx+ base b) (fx- (now-us) bt0))
                               (blp (fx+ b 1)))))))
                   n)
                  (lloop (fx+ lane 1))))))))
     w)
    (let ((elapsed (fx- (now-us) t0))
          (s1 (##process-statistics)))
      (report-result "ht_sem_fast" w (* lanes batches per-batch) elapsed samples s0 s1))))

;;;----------------------------------------------------------------------------
;;; 10. ht_abort_cancel_sleep (1:1 match with Rust task_local! + sleep + abort)

(define (bench-ht-abort-cancel-sleep w)
  (let* ((rounds 500)
         (k-req (make-fiber-local 0))
         (samples (make-vector rounds 0))
         (s0 (##process-statistics))
         (t0 (now-us)))
    (run-bench-fibers
     (lambda ()
       (let rlp ((r 0))
         (if (fx< r rounds)
             (let ((os (make-fiber-oneshot))
                   (done (make-fiber-oneshot)))
               (let ((task (fiber-async-cancelable
                            (lambda (tok)
                              (with-finally
                               (lambda ()
                                 (with-fiber-local
                                  k-req
                                  r
                                  (lambda ()
                                    (fiber-oneshot-send! os (fiber-local-ref k-req))
                                    (fiber-sleep-cancelable! 10.0))))
                               (lambda ()
                                 (fiber-oneshot-send! done #t)))))))
                 (fiber-oneshot-recv! os)
                 (let ((at0 (now-us)))
                   (fiber-task-abort! task 'bench)
                   (with-exception-catcher (lambda (e) #f) (lambda () (fiber-await task)))
                   (fiber-oneshot-recv! done)
                   (vector-set! samples r (fx- (now-us) at0))))
               (rlp (fx+ r 1))))))
     w)
    (let ((elapsed (fx- (now-us) t0))
          (s1 (##process-statistics)))
      (report-result "ht_abort_cancel_sleep" w rounds elapsed samples s0 s1))))

;;;----------------------------------------------------------------------------
;;; 11. Adversarial Attack: spawn_blocking task-weight sweep (10us, 100us, 500us)

(define (bench-ht-spawn-blocking-weighted name w batches per-batch work-us)
  (let* ((dur-ns (fx* work-us 1000))
         (samples (make-vector batches 0))
         (s0 (##process-statistics))
         (t0 (now-us)))
    (run-bench-fibers
     (lambda ()
       (let blp ((b 0) (acc 0))
         (if (fx< b batches)
             (let ((bt0 (now-us))
                   (tasks (make-vector per-batch #f)))
               (let slp ((i 0))
                 (if (fx< i per-batch)
                     (let ((x (fx+ (fx* b per-batch) i)))
                       (vector-set!
                        tasks i
                        (fiber-spawn-blocking
                         (lambda ()
                           (let ((start (now-ns)))
                             (let spin ((v (fxand (fx+ (fx* x 3) 1) 65535)))
                               (if (fx< (fx- (now-ns) start) dur-ns)
                                   (spin (fxand (fx+ (fx* v 25173) 13849) 65535))
                                   v))))))
                       (slp (fx+ i 1)))))
               (let jlp ((i 0) (a acc))
                 (if (fx< i per-batch)
                     (jlp (fx+ i 1) (fx+ a (fiber-await (vector-ref tasks i))))
                     (begin
                       (vector-set! samples b (fx- (now-us) bt0))
                       (blp (fx+ b 1) a))))))))
     w)
    (let ((elapsed (fx- (now-us) t0))
          (s1 (##process-statistics)))
      (report-result name w (* batches per-batch) elapsed samples s0 s1))))

;;;----------------------------------------------------------------------------
;;; 12. Adversarial Attack: 3-stage cancellation breakdown (call -> stop -> cleanup)

(define (bench-ht-abort-stages w)
  (let* ((rounds 500)
         (k-req (make-fiber-local 0))
         (call-us (make-vector rounds 0))
         (stop-us (make-vector rounds 0))
         (clean-us (make-vector rounds 0))
         (samples (make-vector rounds 0))
         (s0 (##process-statistics))
         (t0 (now-us)))
    (run-bench-fibers
     (lambda ()
       (let rlp ((r 0))
         (if (fx< r rounds)
             (let ((os (make-fiber-oneshot))
                   (done (make-fiber-oneshot))
                   (clean-ts (vector 0)))
               (let ((task (fiber-async-cancelable
                            (lambda (tok)
                              (with-finally
                               (lambda ()
                                 (with-fiber-local
                                  k-req
                                  r
                                  (lambda ()
                                    (fiber-oneshot-send! os (fiber-local-ref k-req))
                                    (fiber-sleep-cancelable! 10.0))))
                               (lambda ()
                                 (vector-set! clean-ts 0 (now-ns))
                                 (fiber-oneshot-send! done #t)))))))
                 (fiber-oneshot-recv! os)
                 (let* ((t-issue (now-ns))
                        (_ (fiber-task-abort! task 'bench))
                        (t-call (now-ns))
                        (_ (with-exception-catcher (lambda (e) #f) (lambda () (fiber-await task))))
                        (t-stop (now-ns))
                        (_ (fiber-oneshot-recv! done))
                        (t-clean (vector-ref clean-ts 0))
                        (dc (fxquotient (max 0 (fx- t-call t-issue)) 1000))
                        (ds (fxquotient (max 0 (fx- t-stop t-issue)) 1000))
                        (dcl (fxquotient (max 0 (fx- t-clean t-issue)) 1000)))
                   (vector-set! call-us r dc)
                   (vector-set! stop-us r ds)
                   (vector-set! clean-us r dcl)
                   (vector-set! samples r (max ds dcl))))
               (rlp (fx+ r 1))))))
     w)
    (let ((elapsed (fx- (now-us) t0))
          (s1 (##process-statistics)))
      (vector-sort-fx! call-us)
      (vector-sort-fx! stop-us)
      (vector-sort-fx! clean-us)
      (display "[GAMBIT-STAGES] ht_abort_stages")
      (display " call_p50=") (display (percentile call-us 0.50)) (display "us")
      (display " call_p99=") (display (percentile call-us 0.99)) (display "us")
      (display " stop_p50=") (display (percentile stop-us 0.50)) (display "us")
      (display " stop_p99=") (display (percentile stop-us 0.99)) (display "us")
      (display " cleanup_p50=") (display (percentile clean-us 0.50)) (display "us")
      (display " cleanup_p99=") (display (percentile clean-us 0.99)) (display "us")
      (newline)
      (report-result "ht_abort_stages" w rounds elapsed samples s0 s1))))

;;;----------------------------------------------------------------------------
;;; 13. Coordinated-Omission-Free (wrk2-style) Open-Loop Q_SLO TCP RPC

(define (bench-ht-slo-tcp-rpc name w target-rps)
  (let* ((conns 32)
         (msg-len 64)
         (rpcs-per-conn (max 10 (inexact->exact (round (/ (* target-rps 0.5) conns)))))
         (interval-ns (inexact->exact (round (/ (* 1000000000.0 conns) target-rps))))
         (samples (make-vector (fx* conns rpcs-per-conn) 0))
         (s0 (##process-statistics))
         (t0 (now-us)))
    (run-bench-fibers
     (lambda ()
       (with-fiber-tcp-listener
        "127.0.0.1" 0
        (lambda (listener)
          (let ((port (fiber-tcp-listener-port listener))
                (socks (make-vector conns #f)))
            (with-nursery
             (lambda (n)
               (fiber-spawn
                (lambda ()
                  (with-nursery
                   (lambda (sn)
                     (let alp ((i 0))
                       (if (fx< i conns)
                           (let ((s (fiber-tcp-accept! listener)))
                             (fiber-spawn
                              (lambda ()
                                (with-finally
                                 (lambda ()
                                   (let ((buf (make-u8vector msg-len 0)))
                                     (let elp ()
                                       (if (tcp-read-exact! s buf msg-len)
                                           (begin
                                             (fiber-tcp-write-all! s buf 0 msg-len)
                                             (elp))))))
                                 (lambda () (fiber-tcp-close! s))))
                              sn)
                             (alp (fx+ i 1))))))))
                n)
               ;; Establish all client sockets before open-loop epoch starts
               (let clp ((cid 0))
                 (if (fx< cid conns)
                     (begin
                       (vector-set! socks cid (fiber-tcp-connect! "127.0.0.1" port))
                       (clp (fx+ cid 1)))))
               (let ((epoch-ns (now-ns)))
                 (let slp ((cid 0))
                   (if (fx< cid conns)
                       (let ((s (vector-ref socks cid))
                             (base (fx* cid rpcs-per-conn))
                             (phase-ns (fxquotient (fx* interval-ns cid) conns)))
                         (fiber-spawn
                          (lambda ()
                            (with-finally
                             (lambda ()
                               (let ((tx (make-u8vector msg-len 0))
                                     (rx (make-u8vector msg-len 0)))
                                 (let fill ((i 0))
                                   (if (fx< i msg-len)
                                       (begin
                                         (u8vector-set! tx i (fxand (fx+ cid i) 255))
                                         (fill (fx+ i 1)))))
                                 (let rlp ((r 0))
                                   (if (fx< r rpcs-per-conn)
                                       (let ((target-ns (fx+ epoch-ns (fx+ phase-ns (fx* r interval-ns)))))
                                         (let wait ()
                                           (let ((rem (fx- target-ns (now-ns))))
                                             (if (fx> rem 200000)
                                                 (begin
                                                   (fiber-sleep! (* (- rem 100000) 1e-9))
                                                   (wait))
                                                 (if (fx> rem 0)
                                                     (begin
                                                       (fiber-yield)
                                                       (wait))))))
                                         (u8vector-set! tx 0 (fxand r 255))
                                         (fiber-tcp-write-all! s tx 0 msg-len)
                                         (tcp-read-exact! s rx msg-len)
                                         (let ((done-ns (now-ns)))
                                           (vector-set! samples (fx+ base r)
                                                        (fxquotient (max 0 (fx- done-ns target-ns)) 1000)))
                                         (rlp (fx+ r 1)))))))
                             (lambda () (fiber-tcp-close! s))))
                          n)
                         (slp (fx+ cid 1))))))))))))
     w)
    (let ((elapsed (fx- (now-us) t0))
          (s1 (##process-statistics)))
      (report-result name w (* conns rpcs-per-conn) elapsed samples s0 s1))))

(define (run-if-selected name thunk)
  (if (bench-selected? name)
      (begin
        (thunk)
        (##gc))))

;; Run all paired benchmarks (GC between isolated workloads, matching Rust Runtime drop)
(define (run-all-benches)
  (run-if-selected "ht_effect_pingpong" (lambda () (bench-ht-effect-pingpong workers)))
  (run-if-selected "ht_generator_stream" (lambda () (bench-ht-generator-stream workers)))
  (run-if-selected "ht_generator_stream_batch16" (lambda () (bench-ht-generator-stream-batch16 workers)))
  (run-if-selected "ht_fiber_fanout_100k" (lambda () (bench-ht-fiber-fanout-100k workers)))
  (run-if-selected "ht_select_4ch_fanin" (lambda () (bench-ht-select-4ch-fanin workers)))
  (run-if-selected "ht_async_tcp_echo" (lambda () (bench-ht-async-tcp-echo workers)))
  (run-if-selected "ht_async_tcp_stream" (lambda () (bench-ht-async-tcp-stream workers)))
  (run-if-selected "ht_async_pipe_pingpong" (lambda () (bench-ht-async-pipe-pingpong workers)))
  (run-if-selected "ht_async_tcp_fanout_128" (lambda () (bench-ht-async-tcp-fanout-128 workers)))
  (run-if-selected "ht_async_tcp_select_mux" (lambda () (bench-ht-async-tcp-select-mux workers)))
  (run-if-selected "ht_async_udp_echo" (lambda () (bench-ht-async-udp-echo workers)))
  (run-if-selected "ht_async_unix_echo" (lambda () (bench-ht-async-unix-echo workers)))
  (run-if-selected "ht_async_buf_lines" (lambda () (bench-ht-async-buf-lines workers)))
  (run-if-selected "ht_async_bidir_copy" (lambda () (bench-ht-async-bidir-copy workers)))
  (run-if-selected "ht_async_ipv6_tcp_echo" (lambda () (bench-ht-async-ipv6-tcp-echo workers)))
  (run-if-selected "ht_async_dns_resolve" (lambda () (bench-ht-async-dns-resolve workers)))
  (run-if-selected "ht_spawn_blocking_4k" (lambda () (bench-ht-spawn-blocking-4k workers)))
  (run-if-selected "ht_sem_fast" (lambda () (bench-ht-sem-fast workers)))
  (run-if-selected "ht_abort_cancel_sleep" (lambda () (bench-ht-abort-cancel-sleep workers)))
  (run-if-selected "lexa_cap_tail_12c" (lambda () (bench-lexa-cap-tail workers)))
  ;; Opt-in eval & Q_SLO workloads (run when explicitly matched by GAMBIT_BENCH_FILTER)
  (if bench-filter
      (begin
        (run-if-selected "ht_spawn_blocking_w10us" (lambda () (bench-ht-spawn-blocking-weighted "ht_spawn_blocking_w10us" workers 32 64 10)))
        (run-if-selected "ht_spawn_blocking_w100us" (lambda () (bench-ht-spawn-blocking-weighted "ht_spawn_blocking_w100us" workers 16 64 100)))
        (run-if-selected "ht_spawn_blocking_w500us" (lambda () (bench-ht-spawn-blocking-weighted "ht_spawn_blocking_w500us" workers 8 64 500)))
        (run-if-selected "ht_abort_stages" (lambda () (bench-ht-abort-stages workers)))
        (run-if-selected "ht_slo_tcp_rpc_20k" (lambda () (bench-ht-slo-tcp-rpc "ht_slo_tcp_rpc_20k" workers 20000)))
        (run-if-selected "ht_slo_tcp_rpc_50k" (lambda () (bench-ht-slo-tcp-rpc "ht_slo_tcp_rpc_50k" workers 50000)))
        (run-if-selected "ht_slo_tcp_rpc_100k" (lambda () (bench-ht-slo-tcp-rpc "ht_slo_tcp_rpc_100k" workers 100000))))))

(if bench-cold-runtime?
    (run-all-benches)
    (with-fiber-runtime
     (lambda (rt)
       (set! *bench-runtime* rt)
       ;; Warm carrier pool once, matching Rust tokio::runtime::Runtime startup
       (fiber-runtime-block-on rt (lambda () (fiber-yield)))
       (run-all-benches)
       (set! *bench-runtime* #f))
     workers: workers))
(exit 0)
