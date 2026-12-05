;;; -*- Gerbil -*-
;;; Compiled 12-core Gerbil-SMP :std/control benchmark
;;; Measures C-compiled tail-resumptive algebraic effects, Lexa O(1) lexical
;;; capabilities, one-shot suspend/resume continuations, and spawn/control
;;; parallel context propagation across W OS threads.

(import :std/control)
(export main)

(declare (standard-bindings) (extended-bindings) (not safe))

(define (now-us)
  (inexact->exact (floor (* (real-time) 1000000.0))))

(define (vector-sort-fx! v)
  ;; Simple in-place insertion/quicksort for sample vectors (<= 4000 elems)
  (let ((n (vector-length v)))
    (let qs ((lo 0) (hi (fx- n 1)))
      (when (fx< lo hi)
        (let ((pivot (vector-ref v (fxarithmetic-shift-right (fx+ lo hi) 1))))
          (let loop ((i lo) (j hi))
            (let ((i2 (let li ((k i))
                        (if (fx< (vector-ref v k) pivot) (li (fx+ k 1)) k)))
                  (j2 (let lj ((k j))
                        (if (fx> (vector-ref v k) pivot) (lj (fx- k 1)) k))))
              (if (fx<= i2 j2)
                  (let ((tmp (vector-ref v i2)))
                    (vector-set! v i2 (vector-ref v j2))
                    (vector-set! v j2 tmp)
                    (loop (fx+ i2 1) (fx- j2 1)))
                  (begin
                    (qs lo j2)
                    (qs i2 hi))))))))))

(define (pct v p)
  (let* ((n (vector-length v))
         (idx (min (fx- n 1) (inexact->exact (floor (* p (fx- n 1)))))))
    (vector-ref v idx)))

(define (report name w total-ops elapsed-us samples)
  (vector-sort-fx! samples)
  (let* ((sec (max (/ elapsed-us 1000000.0) 1e-9))
         (ops/s (inexact->exact (round (/ total-ops sec)))))
    (display "[GERBIL] ") (display name)
    (display " | w=") (display w)
    (display " | ops/s=") (display ops/s)
    (display " | P50=") (display (pct samples 0.50)) (display "us")
    (display " | P95=") (display (pct samples 0.95)) (display "us")
    (display " | P99=") (display (pct samples 0.99)) (display "us")
    (display " | Max=") (display (vector-ref samples (fx- (vector-length samples) 1))) (display "us")
    (newline)))

(define (run-parallel-bench name w batches batch-size worker-fn)
  (let* ((samples (make-vector (fx* w batches) 0))
         (t0 (now-us))
         (threads
          (let loop ((i 0) (acc '()))
            (if (fx= i w)
                acc
                (loop (fx+ i 1)
                      (cons (thread-start!
                             (make-thread
                              (lambda ()
                                (worker-fn i samples (fx* i batches) batches batch-size))))
                            acc))))))
    (for-each thread-join! threads)
    (report name w (* w batches batch-size) (fx- (now-us) t0) samples)))

(define (bench-gerbil-tail-resumptive w)
  (let ((e-add (make-effect 'gerbil-add)))
    (run-parallel-bench
     "gerbil_tail_resumptive" w 200 1000
     (lambda (_id samples base batches batch-size)
       (with-handler ((tail: (e-add x) (fx+ x 1)))
         (let bloop ((b 0))
           (when (fx< b batches)
             (let ((bt0 (now-us)))
               (let iloop ((k 0) (a 0))
                 (if (fx< k batch-size)
                     (iloop (fx+ k 1) (perform e-add a))
                     a))
               (vector-set! samples (fx+ base b) (fx- (now-us) bt0))
               (bloop (fx+ b 1))))))))))

(define (bench-gerbil-cap-tail w)
  (run-parallel-bench
   "gerbil_cap_tail" w 200 1000
   (lambda (_id samples base batches batch-size)
     (call-with-tail-capability
      (lambda (x) (fx+ x 1))
      (lambda (cap)
        (let bloop ((b 0))
          (when (fx< b batches)
            (let ((bt0 (now-us)))
              (let iloop ((k 0) (a 0))
                (if (fx< k batch-size)
                    (iloop (fx+ k 1) (perform-cap cap a))
                    a))
              (vector-set! samples (fx+ base b) (fx- (now-us) bt0))
              (bloop (fx+ b 1))))))))))

(define (bench-gerbil-oneshot-suspend w)
  (let ((e-step (make-effect 'gerbil-step)))
    (run-parallel-bench
     "gerbil_oneshot_suspend" w 100 200
     (lambda (_id samples base batches batch-size)
       (with-handler (((e-step k x) (resume k (fx+ x 1))))
         (let bloop ((b 0))
           (when (fx< b batches)
             (let ((bt0 (now-us)))
               (let iloop ((k 0) (a 0))
                 (if (fx< k batch-size)
                     (iloop (fx+ k 1) (perform e-step a))
                     a))
               (vector-set! samples (fx+ base b) (fx- (now-us) bt0))
               (bloop (fx+ b 1))))))))))

(define (bench-gerbil-spawn-control w)
  (let ((e-cfg (make-effect 'gerbil-spawn-cfg)))
    (run-parallel-bench
     "gerbil_spawn_control" w 20 25
     (lambda (_id samples base batches batch-size)
       (with-handler ((tail: (e-cfg x) (fx+ x 1)))
         (with-continuation-mark 'req 'gerbil-bench
           (let bloop ((b 0))
             (when (fx< b batches)
               (let ((bt0 (now-us)))
                 (let iloop ((k 0) (ts '()))
                   (if (fx< k batch-size)
                       (iloop (fx+ k 1)
                              (cons (spawn/control (lambda () (perform e-cfg k))) ts))
                       (for-each thread-join! ts)))
                 (vector-set! samples (fx+ base b) (fx- (now-us) bt0))
                 (bloop (fx+ b 1)))))))))))

(define (main . _args)
  (let ((w (or (string->number (getenv "FIBER_WORKERS" "12")) 12)))
    (bench-gerbil-tail-resumptive w)
    (##gc)
    (bench-gerbil-cap-tail w)
    (##gc)
    (bench-gerbil-oneshot-suspend w)
    (##gc)
    (bench-gerbil-spawn-control w)))
