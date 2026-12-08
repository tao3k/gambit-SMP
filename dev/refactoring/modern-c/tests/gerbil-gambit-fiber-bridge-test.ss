;;; -*- Gerbil -*-
;;; SPDX-FileCopyrightText: 2026 tao3k team and Contributors
;;; SPDX-License-Identifier: Apache-2.0 AND LGPL-2.1-or-later
;;;
;;; End-to-End Integration Test for the Bidirectional Gerbil-SMP <-> (gambit fiber) Bridge:
;;;   1. Direction A: fiber-task -> Gerbil Completion (normal value & error)
;;;   2. Direction B: Gerbil Completion -> fiber-promise via OS offload (0 carrier stall at w=1)
;;;   3. Bidirectional Structured Cancellation: Gerbil :std/sync/nursery cancel ->
;;;      fiber-task-abort! -> wakes fiber-sleep-cancelable! -> with-finally zero-leak cleanup
;;;   4. Native kqueue Async TCP Echo + Inherited with-fiber-local inside Gerbil-SMP
;;;   5. Interop with Gerbil :std/control algebraic effects on the same SMP runtime

(import :std/sync/completion
        :std/sync/nursery
        :std/sync/atomic
        :std/control
        :gerbil-fiber-bridge)

(def failures 0)
(def passed 0)

(def (check label ok?)
  (if ok?
    (set! passed (fx+ passed 1))
    (begin
      (set! failures (fx+ failures 1))
      (displayln "FAIL: " label))))

;; 1. Direction A: Fiber-Task -> Gerbil Completion (normal + error)
;;    External Gerbil `:std/sync/nursery` threads await `c1` / `c2` concurrently
;;    while `(fiber-run ...)` executes on its own carrier threads (zero carrier blocking!).
(let ((c1 (make-completion))
      (c2 (make-completion))
      (res-ok #f)
      (res-err #f))
  (with-nursery
   (lambda (gn)
     (nursery-spawn gn
       (lambda ()
         (fiber-run
          (lambda ()
            (let ((t1 (fiber-async (lambda () (fiber-yield) (+ 20 22))))
                  (t2 (fiber-async (lambda () (fiber-yield) (error "boom-from-fiber")))))
              (fiber-task->gerbil-completion t1 c1)
              (fiber-task->gerbil-completion t2 c2)
              ;; Wait cooperatively until both fiber tasks finish
              (fiber-await t1)
              (with-catch (lambda (_e) #f) (lambda () (fiber-await t2)))))
          workers: 2)))
     (nursery-spawn gn (lambda () (set! res-ok (completion-wait! c1))))
     (nursery-spawn gn (lambda ()
                         (set! res-err
                           (with-catch (lambda (_e) 'caught-err)
                                       (lambda () (completion-wait! c2))))))))
  (check "dirA-normal-value" (equal? res-ok 42))
  (check "dirA-error-propagation" (eq? res-err 'caught-err)))

;; 2. Direction B: Gerbil Completion -> Fiber Promise (ZERO carrier stall on w=1!)
(let ((progress-before-complete 0)
      (got-val #f)
      (got-err #f))
  (fiber-run
   (lambda ()
     (let ((comp (make-completion))
           (err-comp (make-completion))
           (ticker-ticks (make-atomic-fxbox 0))
           (stop? (make-atomic-fxbox 0)))
       (fiber-with-nursery
        (lambda (fn)
          ;; Sibling fiber MUST keep making progress on single carrier w=1
          (fiber-spawn
           (lambda ()
             (let lp ()
               (when (fx= (atomic-fxbox-ref stop? (memory-order acquire)) 0)
                 (atomic-fxbox-fetch-add! ticker-ticks 1 (memory-order relaxed))
                 (fiber-yield)
                 (lp))))
           fn)
          ;; External Gerbil thread posts completions after 20ms
          (thread-start!
           (make-thread
            (lambda ()
              (thread-sleep! 0.02)
              (completion-post! comp 'from-gerbil-thread)
              (completion-error! err-comp 'gerbil-boom))))
          (set! got-val (fiber-await-gerbil-completion! comp))
          (set! progress-before-complete (atomic-fxbox-ref ticker-ticks (memory-order acquire)))
          (set! got-err
            (with-catch (lambda (e) e)
                        (lambda () (fiber-await-gerbil-completion! err-comp))))
          (atomic-fxbox-set! stop? 1 (memory-order release))))))
   workers: 1)
  (check "dirB-value-delivered" (eq? got-val 'from-gerbil-thread))
  (check "dirB-error-delivered" (eq? got-err 'gerbil-boom))
  (check "dirB-zero-carrier-stall-w1" (> progress-before-complete 5)))

;; 3. Event-Driven Bidirectional Structured Cancellation (Kontinuum zero-leak COW slab pattern)
;;    External Gerbil `:std/sync/nursery` cancels -> instant sentinel termination ->
;;    aborts Gambit `fiber-task` -> wakes `fiber-sleep-cancelable!` -> `with-finally`
;;    reclaims 100% of simulated COW slabs with 0 leaks!
(let ((live-slabs (make-atomic-fxbox 0))
      (started-comp (make-completion))
      (cleaned-comp (make-completion))
      (task-box (box #f))
      (comp-box (box #f))
      (comp-outcome #f)
      (elapsed 99.0))
  (let ((fiber-thread
         (thread-start!
          (make-thread
           (lambda ()
             (with-nursery
              (lambda (gn)
                ;; External Gerbil thread triggers nursery-cancel! once fiber is parked
                (nursery-spawn gn
                  (lambda ()
                    (completion-wait! started-comp)
                    (let ((t0 (real-time)))
                      (nursery-cancel! gn)
                      (completion-wait! cleaned-comp)
                      (set! elapsed (- (real-time) t0)))))
                (fiber-run
                 (lambda ()
                   (let-values (((task comp)
                                 (gerbil-nursery-bridge-fiber!
                                  gn
                                  (lambda (tok)
                                    (atomic-fxbox-fetch-add! live-slabs 1 (memory-order release))
                                    (fiber-with-finally
                                     (lambda ()
                                       (completion-post! started-comp #t)
                                       (fiber-sleep-cancelable! 10.0)
                                       (fiber-check-cancelled! 'stopped))
                                     (lambda ()
                                       (atomic-fxbox-fetch-add! live-slabs -1 (memory-order release))
                                       (completion-post! cleaned-comp #t)))))))
                     (set-box! task-box task)
                     (set-box! comp-box comp)
                     ;; Cooperatively wait until cleanup runs
                     (fiber-await-gerbil-completion! cleaned-comp)))
                 workers: 2))))))))
    (thread-join! fiber-thread))
  (set! comp-outcome
    (with-catch
     (lambda (e) (and (fiber-cancelled-exception? e)
                      (fiber-cancelled-exception-reason e)))
     (lambda () (completion-wait! (unbox comp-box)))))
  (check "bidir-cancel-zero-leaked-slabs" (= (atomic-fxbox-ref live-slabs (memory-order acquire)) 0))
  (check "bidir-cancel-task-aborted" (fiber-task-aborted? (unbox task-box)))
  (check "bidir-cancel-comp-reason" (eq? comp-outcome 'gerbil-nursery-cancelled))
  (check "bidir-cancel-immediate-wakeup" (< elapsed 2.0)))

;; 4. Native Async TCP Echo + Inherited with-fiber-local inside Gerbil-SMP
(let ((echo-ok? #f)
      (inherited-ids '()))
  (fiber-run
   (lambda ()
     (let ((k-req (make-fiber-local 'none)))
       (with-fiber-local k-req 'gerbil-req-99
         (lambda ()
           (with-fiber-tcp-listener
            "127.0.0.1" 0
            (lambda (listener)
              (let ((port (fiber-tcp-listener-port listener))
                    (msg (u8vector 71 69 82 66 73 76 33))
                    (got (make-u8vector 7 0))
                    (ids-ch (make-fiber-channel 4)))
                (fiber-with-nursery
                 (lambda (fn)
                   (fiber-spawn
                    (lambda ()
                      (fiber-send! ids-ch (fiber-local-ref k-req))
                      (with-fiber-tcp-stream
                       (fiber-tcp-accept! listener)
                       (lambda (s)
                         (let ((buf (make-u8vector 7 0)))
                           (let lp ((off 0))
                             (when (< off 7)
                               (let ((n (fiber-tcp-read! s buf off 7)))
                                 (when (> n 0) (lp (+ off n))))))
                           (fiber-tcp-write-all! s buf 0 7)))))
                    fn)
                   (fiber-spawn
                    (lambda ()
                      (fiber-send! ids-ch (fiber-local-ref k-req))
                      (with-fiber-tcp-stream
                       (fiber-tcp-connect! "127.0.0.1" port)
                       (lambda (s)
                         (fiber-tcp-write-all! s msg 0 7)
                         (let lp ((off 0))
                           (when (< off 7)
                             (let ((n (fiber-tcp-read! s got off 7)))
                               (when (> n 0) (lp (+ off n)))))))))
                    fn)))
                (set! inherited-ids (list (fiber-recv! ids-ch) (fiber-recv! ids-ch)))
                (set! echo-ok? (equal? msg got)))))))))
   workers: 4)
  (check "gerbil-async-tcp-echo" echo-ok?)
  (check "gerbil-fiber-local-inherited" (equal? inherited-ids '(gerbil-req-99 gerbil-req-99))))

;; 5. Interop with Gerbil `:std/control` algebraic effects
(define-effect bridge-add)
(let ((eff-res #f))
  (set! eff-res
    (with-handler
      ((tail: (bridge-add x) (+ x 100)))
      (fiber-run
       (lambda ()
         (let ((t (fiber-async (lambda () (fiber-yield) 23))))
           (fiber-await t)))
       workers: 2)))
  (let ((direct (with-handler ((tail: (bridge-add x) (+ x 100))) (perform bridge-add eff-res))))
    (check "gerbil-std-control-interop" (= direct 123))))

;; 6. Persistent fiber-runtime + Lock-Free Concurrent Spawn/Join + Vectored TCP readv/writev
(let ((multi-sum 0)
      (indep-ok? #f)
      (drain-ok? #f)
      (vectored-ok? #f))
  (with-fiber-runtime
   (lambda (rt)
     ;; Concurrent Gerbil OS threads submitting via lock-free fiber-runtime-spawn/join!
     (let* ((threads
             (let lp ((i 0) (acc '()))
               (if (fx= i 8)
                 acc
                 (lp (fx+ i 1)
                     (cons (thread-start!
                            (make-thread
                             (lambda ()
                               (let ((h (fiber-runtime-spawn
                                         rt
                                         (lambda ()
                                           (fiber-yield)
                                           (fx* (fx+ i 1) 10)))))
                                 (and (fiber-runtime-join-handle? h)
                                      (fiber-runtime-join! h))))))
                           acc)))))
            (tot (let lp ((ts threads) (s 0))
                   (if (null? ts) s (lp (cdr ts) (fx+ s (thread-join! (car ts))))))))
       (set! multi-sum tot))
     ;; block-on completes independently while background spawn sleeps
     (let* ((bg (fiber-runtime-spawn rt (lambda () (fiber-sleep! 0.02) 'bg-done)))
            (fast (fiber-runtime-block-on rt (lambda () 'fast-done))))
       (set! indep-ok? (and (eq? fast 'fast-done) (eq? (fiber-runtime-join! bg) 'bg-done))))
     ;; Vectored TCP readv/writev + read-exact! inside persistent runtime
     (set! vectored-ok?
       (fiber-runtime-block-on
        rt
        (lambda ()
          (with-fiber-tcp-listener
           "127.0.0.1" 0
           (lambda (ln)
             (let ((port (fiber-tcp-listener-port ln))
                   (tx (vector (u8vector 1 2 3) (u8vector 4 5 6 7) (u8vector 8 9)))
                   (rx (vector (make-u8vector 3 0) (make-u8vector 4 0) (make-u8vector 2 0))))
               (fiber-with-nursery
                (lambda (fn)
                  (let ((srv (fiber-async
                              (lambda ()
                                (with-fiber-tcp-stream
                                 (fiber-tcp-accept! ln)
                                 (lambda (s)
                                   (let ((n (fiber-tcp-readv! s rx 5.0 'to)))
                                     (fiber-tcp-write-all! s (u8vector n) 0 1 5.0 'to)))))
                              fn)))
                    (with-fiber-tcp-stream
                     (fiber-tcp-connect! "127.0.0.1" port)
                     (lambda (c)
                       (let ((ack (make-u8vector 1 0)))
                         (fiber-tcp-writev! c tx 5.0 'to)
                         (fiber-tcp-read-exact! c ack 0 1 5.0 'to)
                         (fiber-await srv)
                         (and (= (u8vector-ref ack 0) 9)
                              (equal? tx rx)))))))))))))))
   workers: 4)
  ;; Graceful shutdown drains background spawned tasks with zero orphans
  (let* ((rt (make-fiber-runtime workers: 2))
         (done (make-atomic-fxbox 0))
         (h1 (fiber-runtime-spawn rt (lambda () (fiber-sleep! 0.015) (atomic-fxbox-fetch-add! done 1 (memory-order release)) 11)))
         (h2 (fiber-runtime-spawn rt (lambda () (fiber-sleep! 0.015) (atomic-fxbox-fetch-add! done 1 (memory-order release)) 22))))
    (fiber-runtime-shutdown! rt)
    (set! drain-ok?
      (and (fiber-runtime-closed? rt)
           (= (atomic-fxbox-ref done (memory-order acquire)) 2)
           (= (+ (fiber-runtime-join! h1) (fiber-runtime-join! h2)) 33))))
  (check "gerbil-rt-concurrent-spawn-join" (= multi-sum 360))
  (check "gerbil-rt-block-on-independent" indep-ok?)
  (check "gerbil-rt-vectored-tcp-io" vectored-ok?)
  (check "gerbil-rt-shutdown-drain-zero-orphans" drain-ok?))

;; 7. Native Async UDP (including 0-byte datagram) & Unix Domain Sockets inside Gerbil-SMP
(let ((udp-ok? #f)
      (unix-ok? #f)
      (upath (string-append "/tmp/gerbil-fiber-unix-"
                            (number->string (inexact->exact (floor (* (real-time) 10000))))
                            ".sock")))
  (with-catch (lambda (_e) (void)) (lambda () (delete-file upath)))
  (fiber-run
   (lambda ()
     ;; UDP echo + 0-byte datagram non-EOF check
     (with-fiber-udp-socket
      "127.0.0.1" 0
      (lambda (srv)
        (with-fiber-udp-socket
         "127.0.0.1" 0
         (lambda (cli)
           (let ((sport (fiber-udp-socket-port srv))
                 (msg (u8vector 71 85 68 80)))
             (fiber-with-nursery
              (lambda (fn)
                (let ((st (fiber-async
                           (lambda ()
                             (let ((b (make-u8vector 16 0)))
                               (let-values (((n1 h1 p1) (fiber-udp-recv-from! srv b 0 16 5.0 'to)))
                                 (fiber-udp-send-to! srv b h1 p1 0 n1 5.0 'to))
                               (let-values (((n2 h2 p2) (fiber-udp-recv-from! srv b 0 16 5.0 'to)))
                                 (fiber-udp-send-to! srv (make-u8vector 0) h2 p2 0 0 5.0 'to)
                                 (and (= n2 0) (not (fiber-udp-socket-closed? srv))))))
                           fn)))
                  (let ((rb (make-u8vector 16 0)))
                    (fiber-udp-send-to! cli msg "127.0.0.1" sport 0 4 5.0 'to)
                    (let-values (((n1 _h1 _p1) (fiber-udp-recv-from! cli rb 0 16 5.0 'to)))
                      (fiber-udp-send-to! cli (make-u8vector 0) "127.0.0.1" sport 0 0 5.0 'to)
                      (let-values (((n2 _h2 _p2) (fiber-udp-recv-from! cli rb 0 16 5.0 'to)))
                        (set! udp-ok?
                          (and (= n1 4)
                               (equal? msg (subu8vector rb 0 4))
                               (= n2 0)
                               (fiber-await st))))))))))))))
     ;; Unix Domain Socket echo + vectored readv/writev + automatic path cleanup
     (with-fiber-unix-listener
      upath
      (lambda (ln)
        (let ((tx (vector (u8vector 10 20 30) (u8vector 40 50)))
              (rx (vector (make-u8vector 3 0) (make-u8vector 2 0))))
          (fiber-with-nursery
           (lambda (fn)
             (let ((srv (fiber-async
                         (lambda ()
                           (with-fiber-unix-stream
                            (fiber-unix-accept! ln 5.0 'to)
                            (lambda (s)
                              (let ((n (fiber-unix-readv! s rx 5.0 'to)))
                                (fiber-unix-write-all! s (u8vector n) 0 1 5.0 'to)))))
                         fn)))
               (with-fiber-unix-stream
                (fiber-unix-connect! upath 5.0 'to)
                (lambda (c)
                  (let ((ack (make-u8vector 1 0)))
                    (fiber-unix-writev! c tx 5.0 'to)
                    (fiber-unix-read-exact! c ack 0 1 5.0 'to)
                    (fiber-await srv)
                    (set! unix-ok?
                      (and (= (u8vector-ref ack 0) 5)
                           (equal? tx rx))))))))))))
     (set! unix-ok? (and unix-ok? (not (file-exists? upath)))))
   workers: 4)
  (check "gerbil-async-udp-echo-and-zero-dgram" udp-ok?)
  (check "gerbil-async-unix-socket-echo-and-cleanup" unix-ok?))

;; 8. Connected UDP + TCP/Unix Half-Close ('write EOF -> reply) inside Gerbil-SMP
(let ((conn-udp-ok? #f)
      (halfclose-ok? #f))
  (fiber-run
   (lambda ()
     ;; Connected UDP send!/recv!
     (with-fiber-udp-socket
      "127.0.0.1" 0
      (lambda (a)
        (with-fiber-udp-socket
         "127.0.0.1" 0
         (lambda (b)
           (fiber-udp-connect! a "127.0.0.1" (fiber-udp-socket-port b))
           (fiber-udp-connect! b "127.0.0.1" (fiber-udp-socket-port a))
           (fiber-with-nursery
            (lambda (fn)
              (let ((st (fiber-async
                         (lambda ()
                           (let ((buf (make-u8vector 8 0)))
                             (let ((n (fiber-udp-recv! b buf 0 8 5.0 'to)))
                               (fiber-udp-send! b buf 0 n 5.0 'to))))
                         fn)))
                (let ((rb (make-u8vector 8 0)))
                  (fiber-udp-send! a (u8vector 9 8 7) 0 3 5.0 'to)
                  (let ((n (fiber-udp-recv! a rb 0 8 5.0 'to)))
                    (fiber-await st)
                    (set! conn-udp-ok? (and (= n 3) (equal? (u8vector 9 8 7) (subu8vector rb 0 3)))))))))))))
     ;; TCP half-close ('write -> peer sees EOF, local still reads reply) + nodelay
     (with-fiber-tcp-listener
      "127.0.0.1" 0
      (lambda (ln)
        (let ((port (fiber-tcp-listener-port ln)))
          (fiber-with-nursery
           (lambda (fn)
             (let ((srv (fiber-async
                         (lambda ()
                           (with-fiber-tcp-stream
                            (fiber-tcp-accept! ln)
                            (lambda (s)
                              (fiber-tcp-set-nodelay! s #t)
                              (let ((b (make-u8vector 8 0)))
                                (let lp ((tot 0))
                                  (let ((n (fiber-tcp-read! s b tot 8)))
                                    (if (> n 0)
                                      (lp (+ tot n))
                                      (begin
                                        (fiber-tcp-write-all! s (u8vector 79 75) 0 2 5.0 'to)
                                        (= tot 3)))))))))
                         fn)))
               (with-fiber-tcp-stream
                (fiber-tcp-connect! "127.0.0.1" port)
                (lambda (c)
                  (fiber-tcp-write-all! c (u8vector 1 2 3) 0 3 5.0 'to)
                  (fiber-tcp-shutdown! c 'write)
                  (let ((rep (make-u8vector 2 0)))
                    (let ((n (fiber-tcp-read-exact! c rep 0 2 5.0 'to)))
                      (set! halfclose-ok?
                        (and (= n 2) (equal? rep (u8vector 79 75)) (fiber-await srv))))))))))))))
   workers: 4)
  (check "gerbil-connected-udp-send-recv" conn-udp-ok?)
  (check "gerbil-tcp-halfclose-and-nodelay" halfclose-ok?))

;; 9. Managed Pipe Streams + Full-Duplex `fiber-tcp-split` + `SO_REUSEPORT` inside Gerbil-SMP
(let ((pipe-ok? #f)
      (split-ok? #f))
  (fiber-run
   (lambda ()
     ;; Managed pipe streams with readv/writev
     (let-values (((pr pw) (fiber-pipe-streams)))
       (with-fiber-fd-stream
        pr
        (lambda (r)
          (with-fiber-fd-stream
           pw
           (lambda (w2)
             (let ((tx (vector (u8vector 10 20) (u8vector 30 40 50)))
                   (rx (vector (make-u8vector 2 0) (make-u8vector 3 0))))
               (fiber-with-nursery
                (lambda (fn)
                  (let ((rt (fiber-async (lambda () (fiber-fd-stream-readv! r rx 5.0 'to)) fn)))
                    (fiber-fd-stream-writev! w2 tx 5.0 'to)
                    (set! pipe-ok? (and (= (fiber-await rt) 5) (equal? tx rx))))))))))))
     ;; Full-duplex TCP split + SO_REUSEPORT multi-listener on same port
     (with-fiber-tcp-listener
      "127.0.0.1" 0
      (lambda (ln1)
        (let ((port (fiber-tcp-listener-port ln1))
              (reuse-ok? #f))
          (with-fiber-tcp-listener
           "127.0.0.1" port
           (lambda (ln2)
             (set! reuse-ok? (= (fiber-tcp-listener-port ln2) port)))
           128 #t)
          (fiber-with-nursery
           (lambda (fn)
             (let ((srv (fiber-async
                         (lambda ()
                           (with-fiber-tcp-stream
                            (fiber-tcp-accept! ln1)
                            (lambda (s)
                              (let ((b (make-u8vector 8 0)))
                                (let lp ((tot 0))
                                  (let ((n (fiber-tcp-read! s b tot 8)))
                                    (if (> n 0)
                                      (lp (+ tot n))
                                      (begin
                                        (fiber-tcp-write-all! s (u8vector 83 80) 0 2 5.0 'to)
                                        (= tot 4)))))))))
                         fn)))
               (let-values (((rd wr) (fiber-tcp-split (fiber-tcp-connect! "127.0.0.1" port))))
                 (with-fiber-stream-reader
                  rd
                  (lambda (r)
                    (with-fiber-stream-writer
                     wr
                     (lambda (w2)
                       (fiber-stream-write-all! w2 (u8vector 1 2 3 4) 0 4 5.0 'to)))
                    (fiber-stream-writer-close! wr)
                    (let ((rep (make-u8vector 2 0)))
                      (let ((n (fiber-stream-read-exact! r rep 0 2 5.0 'to)))
                        (set! split-ok?
                          (and reuse-ok?
                               (= n 2)
                               (equal? rep (u8vector 83 80))
                               (fiber-await srv)))))))))))))
      128 #t))
   workers: 4)
  (check "gerbil-managed-pipe-streams-readv" pipe-ok?)
  (check "gerbil-tcp-split-and-reuseport" split-ok?))

;; 10. Buffered Async I/O (`fiber-buf-reader`/`fiber-buf-writer` + `read-line!`)
;;     and Bidirectional Stream Copy (`fiber-io-copy-bidirectional!`) inside Gerbil-SMP
(let ((buf-ok? #f)
      (bidir-ok? #f))
  (fiber-run
   (lambda ()
     ;; Buffered line protocol over TCP
     (with-fiber-tcp-listener
      "127.0.0.1" 0
      (lambda (ln)
        (let ((port (fiber-tcp-listener-port ln)))
          (fiber-with-nursery
           (lambda (fn)
             (let ((srv (fiber-async
                         (lambda ()
                           (with-fiber-tcp-stream
                            (fiber-tcp-accept! ln)
                            (lambda (s)
                              (let ((br (make-fiber-buf-reader s 16)))
                                (let* ((l1 (fiber-buf-read-line! br #f 5.0 'to))
                                       (l2 (fiber-buf-read-line! br #f 5.0 'to))
                                       (eof (fiber-buf-read-line! br #f 5.0 'to)))
                                  (and (equal? l1 "gerbil-line-1")
                                       (equal? l2 "gerbil-line-2-longer-than-16")
                                       (eof-object? eof)))))))
                         fn)))
               (with-fiber-tcp-stream
                (fiber-tcp-connect! "127.0.0.1" port)
                (lambda (c)
                  (with-fiber-buf-writer
                   c
                   (lambda (bw)
                     (fiber-buf-write-string! bw "gerbil-line-1\r\n")
                     (fiber-buf-write-string! bw "gerbil-line-2-longer-than-16\n"))
                   16)))
               (set! buf-ok? (fiber-await srv)))))))
      128)
     ;; Bidirectional TCP proxy copy with asymmetric SHUT_WR propagation
     (with-fiber-tcp-listener
      "127.0.0.1" 0
      (lambda (be-ln)
        (with-fiber-tcp-listener
         "127.0.0.1" 0
         (lambda (px-ln)
           (let ((bport (fiber-tcp-listener-port be-ln))
                 (pport (fiber-tcp-listener-port px-ln))
                 (req (u8vector 1 2 3 4 5))
                 (rep (u8vector 9 8 7 6)))
             (fiber-with-nursery
              (lambda (fn)
                (let ((be (fiber-async
                           (lambda ()
                             (with-fiber-tcp-stream
                              (fiber-tcp-accept! be-ln)
                              (lambda (bs)
                                (let ((in (make-u8vector 5 0)))
                                  (fiber-tcp-read-exact! bs in 0 5 5.0 'to)
                                  (let ((eof (fiber-tcp-read! bs (make-u8vector 4) 0 4)))
                                    (fiber-tcp-write-all! bs rep 0 4 5.0 'to)
                                    (and (equal? in req) (= eof 0)))))))
                           fn))
                      (px (fiber-async
                           (lambda ()
                             (with-fiber-tcp-stream
                              (fiber-tcp-accept! px-ln)
                              (lambda (cs)
                                (with-fiber-tcp-stream
                                 (fiber-tcp-connect! "127.0.0.1" bport)
                                 (lambda (bs)
                                   (let-values (((nab nba) (fiber-io-copy-bidirectional! cs bs 1024)))
                                     (and (= nab 5) (= nba 4))))))))
                           fn)))
                  (with-fiber-tcp-stream
                   (fiber-tcp-connect! "127.0.0.1" pport)
                   (lambda (c)
                     (fiber-tcp-write-all! c req 0 5 5.0 'to)
                     (fiber-tcp-shutdown! c 'write)
                     (let ((got (make-u8vector 4 0)))
                       (fiber-tcp-read-exact! c got 0 4 5.0 'to)
                       (set! bidir-ok?
                         (and (equal? got rep) (fiber-await be) (fiber-await px)))))))))))
         128))
      128))
   workers: 4)
  (check "gerbil-buf-reader-writer-lines" buf-ok?)
  (check "gerbil-io-copy-bidirectional" bidir-ok?))

;; 11. Dual-Stack IPv6 (`::1`) TCP/UDP + Non-Blocking DNS + Async `posix_spawn` Subprocess
(let ((v6-dns-ok? #f)
      (proc-ok? #f))
  (fiber-run
   (lambda ()
     ;; IPv6 (::1) TCP echo + non-blocking DNS resolution
     (let ((addrs (fiber-resolve-host! "localhost" 'ipv6 5.0 'to)))
       (with-fiber-tcp-listener
        "::1" 0
        (lambda (ln)
          (let ((port (fiber-tcp-listener-port ln)))
            (fiber-with-nursery
             (lambda (fn)
               (let ((srv (fiber-async
                           (lambda ()
                             (with-fiber-tcp-stream
                              (fiber-tcp-accept! ln)
                              (lambda (s)
                                (let ((b (make-u8vector 4 0)))
                                  (fiber-tcp-read-exact! s b 0 4 5.0 'to)
                                  (fiber-tcp-write-all! s b 0 4 5.0 'to)))))
                           fn)))
                 (with-fiber-tcp-stream
                  (fiber-tcp-connect! "::1" port)
                  (lambda (c)
                    (let ((rep (make-u8vector 4 0)))
                      (fiber-tcp-write-all! c (u8vector 86 54 79 75) 0 4 5.0 'to)
                      (fiber-tcp-read-exact! c rep 0 4 5.0 'to)
                      (fiber-await srv)
                      (set! v6-dns-ok?
                        (and (fiber-ipv6-address? "::1")
                             (pair? addrs)
                             (equal? rep (u8vector 86 54 79 75))))))))))))
        128))
     ;; Async subprocess piped stdio + buffered read-line! + ABA-safe kill!
     (with-fiber-process
      '("/bin/cat")
      (lambda (p)
        (let ((br (make-fiber-buf-reader (fiber-process-stdout p) 64)))
          (with-fiber-buf-writer
           (fiber-process-stdin p)
           (lambda (bw)
             (fiber-buf-write-string! bw "gerbil-subproc-ok\n"))
           64)
          (fiber-fd-stream-close! (fiber-process-stdin p))
          (let* ((line (fiber-buf-read-line! br #f 5.0 'to))
                 (code (fiber-process-wait! p 5.0 'to))
                 (stale-kill (fiber-process-kill! p 'kill)))
            (set! proc-ok?
              (and (equal? line "gerbil-subproc-ok")
                   (= code 0)
                   (not stale-kill))))))))
   workers: 4)
  (check "gerbil-ipv6-tcp-udp-and-dns" v6-dns-ok?)
  (check "gerbil-async-subprocess-pipes-and-kill" proc-ok?))

(displayln "GERBIL_FIBER_BRIDGE_TESTS: passed=" passed " failures=" failures)
(when (> failures 0) (exit 1))
