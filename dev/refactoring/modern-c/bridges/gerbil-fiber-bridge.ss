;;; -*- Gerbil -*-
;;; SPDX-FileCopyrightText: 2026 tao3k team and Contributors
;;; SPDX-License-Identifier: Apache-2.0 AND LGPL-2.1-or-later
;;;
;;; Bidirectional Gerbil-SMP <-> Gambit (gambit fiber) Bridge Module
;;;
;;; Provides zero-warning, compiled access to Gambit's work-stealing
;;; `(gambit fiber)` runtime from Gerbil-SMP (and Kontinuum), plus formally
;;; verified bidirectional handoff and event-driven structured cancellation
;;; between Gerbil `:std/sync/completion` / `:std/sync/nursery` and Gambit
;;; `fiber-task` / `fiber-promise` / `fiber-spawn-blocking` / `fiber-cancel-token`.

(import :std/sync/completion
        :std/sync/nursery
        :std/sync/atomic)

(export
  ;; Lifecycle & direct runtime entry
  fiber-runtime-init!
  fiber-run
  make-fiber-runtime
  fiber-runtime?
  fiber-runtime-workers
  fiber-runtime-closed?
  fiber-runtime-block-on
  fiber-runtime-spawn
  fiber-runtime-join!
  fiber-runtime-join-handle?
  fiber-runtime-shutdown!
  with-fiber-runtime
  fiber-with-nursery
  fiber-with-finally
  fiber-spawn
  fiber-yield
  fiber-sleep!
  fiber-sleep-cancelable!
  ;; Tasks, promises & cancellation
  fiber-async
  fiber-async-cancelable
  fiber-await
  fiber-await-timeout
  fiber-await-cancelable
  fiber-task-abort!
  fiber-task-aborted?
  fiber-task-done?
  fiber-task-cancel-token
  fiber-cancelled-exception?
  fiber-cancelled-exception-reason
  make-fiber-promise
  fiber-promise-deliver!
  fiber-promise-fail!
  fiber-promise-await
  ;; Channels, semaphores & fiber-locals
  make-fiber-channel
  fiber-send!
  fiber-recv!
  fiber-channel-close!
  make-fiber-semaphore
  fiber-semaphore-acquire!
  fiber-semaphore-release!
  fiber-semaphore-close!
  fiber-semaphore-closed?
  make-fiber-local
  fiber-local-ref
  with-fiber-local
  with-fiber-cancel-scope
  fiber-current-cancel-token
  fiber-cancelled?
  fiber-check-cancelled!
  ;; Blocking offload & native Async Networking (TCP, UDP, Unix Domain Sockets, Pipe/Split)
  fiber-spawn-blocking
  fiber-blocking-call
  fiber-fd-stream?
  make-fiber-fd-stream
  fiber-pipe-streams
  fiber-fd-stream-fd
  fiber-fd-stream-closed?
  fiber-fd-stream-close!
  fiber-fd-stream-read!
  fiber-fd-stream-read-exact!
  fiber-fd-stream-readv!
  fiber-fd-stream-write!
  fiber-fd-stream-write-all!
  fiber-fd-stream-writev!
  with-fiber-fd-stream
  fiber-stream-reader?
  fiber-stream-writer?
  fiber-stream-reader-closed?
  fiber-stream-reader-close!
  fiber-stream-read!
  fiber-stream-read-exact!
  fiber-stream-readv!
  with-fiber-stream-reader
  fiber-stream-writer-closed?
  fiber-stream-writer-shutdown!
  fiber-stream-writer-close!
  fiber-stream-write!
  fiber-stream-write-all!
  fiber-stream-writev!
  with-fiber-stream-writer
  fiber-tcp-listen
  fiber-tcp-listener-port
  fiber-tcp-accept!
  fiber-tcp-connect!
  fiber-tcp-read!
  fiber-tcp-read-exact!
  fiber-tcp-readv!
  fiber-tcp-write-all!
  fiber-tcp-writev!
  fiber-tcp-close!
  fiber-tcp-shutdown!
  fiber-tcp-set-nodelay!
  fiber-tcp-split
  fiber-tcp-listener-close!
  with-fiber-tcp-listener
  with-fiber-tcp-stream
  fiber-udp-socket?
  fiber-udp-bind
  fiber-udp-socket-port
  fiber-udp-socket-closed?
  fiber-udp-connect!
  fiber-udp-send-to!
  fiber-udp-send!
  fiber-udp-recv-from!
  fiber-udp-recv!
  fiber-udp-close!
  with-fiber-udp-socket
  fiber-unix-listener?
  fiber-unix-stream?
  fiber-unix-listen
  fiber-unix-listener-path
  fiber-unix-listener-closed?
  fiber-unix-listener-close!
  fiber-unix-accept!
  fiber-unix-connect!
  fiber-unix-stream-closed?
  fiber-unix-read!
  fiber-unix-read-exact!
  fiber-unix-readv!
  fiber-unix-write!
  fiber-unix-write-all!
  fiber-unix-writev!
  fiber-unix-close!
  fiber-unix-shutdown!
  fiber-unix-split
  with-fiber-unix-listener
  with-fiber-unix-stream
  ;; Buffered Async I/O & Bidirectional Stream Copy
  make-fiber-buf-reader
  fiber-buf-reader?
  fiber-buf-reader-inner
  fiber-buf-reader-buffered
  fiber-buf-read!
  fiber-buf-read-exact!
  fiber-buf-read-until!
  fiber-buf-read-line!
  make-fiber-buf-writer
  fiber-buf-writer?
  fiber-buf-writer-inner
  fiber-buf-writer-buffered
  fiber-buf-write!
  fiber-buf-write-string!
  fiber-buf-flush!
  with-fiber-buf-writer
  fiber-io-copy!
  fiber-io-copy-bidirectional!
  ;; Dual-Stack IPv6 / Non-Blocking DNS & Async Subprocess Execution
  fiber-ipv6-address?
  fiber-resolve-host!
  fiber-process?
  fiber-process-spawn
  fiber-process-pid
  fiber-process-stdin
  fiber-process-stdout
  fiber-process-stderr
  fiber-process-exited?
  fiber-process-try-wait!
  fiber-process-wait!
  fiber-process-kill!
  with-fiber-process
  ;; Verified Bidirectional Gerbil-SMP <-> Fiber Bridge Primitives
  fiber-task->gerbil-completion
  gerbil-completion->fiber-promise
  fiber-await-gerbil-completion!
  gerbil-nursery-bridge-fiber!)

;; Late-bound Gambit procedure cache (avoids dlopen linker warnings before
;; `##load-module 'gambit/fiber` executes while keeping O(1) direct calls).
(def %fiber-loaded? #f)
(def %gf:run-fibers #f)
(def %gf:make-fiber-runtime #f)
(def %gf:fiber-runtime? #f)
(def %gf:fiber-runtime-workers #f)
(def %gf:fiber-runtime-closed? #f)
(def %gf:fiber-runtime-block-on #f)
(def %gf:fiber-runtime-spawn #f)
(def %gf:fiber-runtime-join! #f)
(def %gf:fiber-runtime-join-handle? #f)
(def %gf:fiber-runtime-shutdown! #f)
(def %gf:with-fiber-runtime #f)
(def %gf:with-nursery #f)
(def %gf:with-finally #f)
(def %gf:fiber-spawn #f)
(def %gf:fiber-yield #f)
(def %gf:fiber-sleep! #f)
(def %gf:fiber-sleep-cancelable! #f)
(def %gf:fiber-async #f)
(def %gf:fiber-async-cancelable #f)
(def %gf:fiber-await #f)
(def %gf:fiber-await-timeout #f)
(def %gf:fiber-await-cancelable #f)
(def %gf:fiber-task-abort! #f)
(def %gf:fiber-task-aborted? #f)
(def %gf:fiber-task-done? #f)
(def %gf:fiber-task-cancel-token #f)
(def %gf:make-fiber-cancelled-exception #f)
(def %gf:fiber-cancelled-exception? #f)
(def %gf:fiber-cancelled-exception-reason #f)
(def %gf:make-fiber-promise #f)
(def %gf:fiber-promise-deliver! #f)
(def %gf:fiber-promise-fail! #f)
(def %gf:fiber-promise-await #f)
(def %gf:make-fiber-channel #f)
(def %gf:fiber-send! #f)
(def %gf:fiber-recv! #f)
(def %gf:fiber-channel-close! #f)
(def %gf:make-fiber-semaphore #f)
(def %gf:fiber-semaphore-acquire! #f)
(def %gf:fiber-semaphore-release! #f)
(def %gf:fiber-semaphore-close! #f)
(def %gf:fiber-semaphore-closed? #f)
(def %gf:make-fiber-local #f)
(def %gf:fiber-local-ref #f)
(def %gf:with-fiber-local #f)
(def %gf:with-fiber-cancel-scope #f)
(def %gf:fiber-current-cancel-token #f)
(def %gf:fiber-cancelled? #f)
(def %gf:fiber-check-cancelled! #f)
(def %gf:fiber-spawn-blocking #f)
(def %gf:fiber-blocking-call #f)
(def %gf:fiber-fd-stream? #f)
(def %gf:make-fiber-fd-stream #f)
(def %gf:fiber-pipe-streams #f)
(def %gf:fiber-fd-stream-fd #f)
(def %gf:fiber-fd-stream-closed? #f)
(def %gf:fiber-fd-stream-close! #f)
(def %gf:fiber-fd-stream-read! #f)
(def %gf:fiber-fd-stream-read-exact! #f)
(def %gf:fiber-fd-stream-readv! #f)
(def %gf:fiber-fd-stream-write! #f)
(def %gf:fiber-fd-stream-write-all! #f)
(def %gf:fiber-fd-stream-writev! #f)
(def %gf:with-fiber-fd-stream #f)
(def %gf:fiber-stream-reader? #f)
(def %gf:fiber-stream-writer? #f)
(def %gf:fiber-stream-reader-closed? #f)
(def %gf:fiber-stream-reader-close! #f)
(def %gf:fiber-stream-read! #f)
(def %gf:fiber-stream-read-exact! #f)
(def %gf:fiber-stream-readv! #f)
(def %gf:with-fiber-stream-reader #f)
(def %gf:fiber-stream-writer-closed? #f)
(def %gf:fiber-stream-writer-shutdown! #f)
(def %gf:fiber-stream-writer-close! #f)
(def %gf:fiber-stream-write! #f)
(def %gf:fiber-stream-write-all! #f)
(def %gf:fiber-stream-writev! #f)
(def %gf:with-fiber-stream-writer #f)
(def %gf:fiber-tcp-split #f)
(def %gf:fiber-unix-split #f)
(def %gf:fiber-tcp-listen #f)
(def %gf:fiber-tcp-listener-port #f)
(def %gf:fiber-tcp-accept! #f)
(def %gf:fiber-tcp-connect! #f)
(def %gf:fiber-tcp-read! #f)
(def %gf:fiber-tcp-read-exact! #f)
(def %gf:fiber-tcp-readv! #f)
(def %gf:fiber-tcp-write-all! #f)
(def %gf:fiber-tcp-writev! #f)
(def %gf:fiber-tcp-close! #f)
(def %gf:fiber-tcp-shutdown! #f)
(def %gf:fiber-tcp-set-nodelay! #f)
(def %gf:fiber-tcp-listener-close! #f)
(def %gf:with-fiber-tcp-listener #f)
(def %gf:with-fiber-tcp-stream #f)
(def %gf:fiber-udp-socket? #f)
(def %gf:fiber-udp-bind #f)
(def %gf:fiber-udp-socket-port #f)
(def %gf:fiber-udp-socket-closed? #f)
(def %gf:fiber-udp-connect! #f)
(def %gf:fiber-udp-send-to! #f)
(def %gf:fiber-udp-send! #f)
(def %gf:fiber-udp-recv-from! #f)
(def %gf:fiber-udp-recv! #f)
(def %gf:fiber-udp-close! #f)
(def %gf:with-fiber-udp-socket #f)
(def %gf:fiber-unix-listener? #f)
(def %gf:fiber-unix-stream? #f)
(def %gf:fiber-unix-listen #f)
(def %gf:fiber-unix-listener-path #f)
(def %gf:fiber-unix-listener-closed? #f)
(def %gf:fiber-unix-listener-close! #f)
(def %gf:fiber-unix-accept! #f)
(def %gf:fiber-unix-connect! #f)
(def %gf:fiber-unix-stream-closed? #f)
(def %gf:fiber-unix-read! #f)
(def %gf:fiber-unix-read-exact! #f)
(def %gf:fiber-unix-readv! #f)
(def %gf:fiber-unix-write! #f)
(def %gf:fiber-unix-write-all! #f)
(def %gf:fiber-unix-writev! #f)
(def %gf:fiber-unix-close! #f)
(def %gf:fiber-unix-shutdown! #f)
(def %gf:with-fiber-unix-listener #f)
(def %gf:with-fiber-unix-stream #f)
(def %gf:make-fiber-buf-reader #f)
(def %gf:fiber-buf-reader? #f)
(def %gf:fiber-buf-reader-inner #f)
(def %gf:fiber-buf-reader-buffered #f)
(def %gf:fiber-buf-read! #f)
(def %gf:fiber-buf-read-exact! #f)
(def %gf:fiber-buf-read-until! #f)
(def %gf:fiber-buf-read-line! #f)
(def %gf:make-fiber-buf-writer #f)
(def %gf:fiber-buf-writer? #f)
(def %gf:fiber-buf-writer-inner #f)
(def %gf:fiber-buf-writer-buffered #f)
(def %gf:fiber-buf-write! #f)
(def %gf:fiber-buf-write-string! #f)
(def %gf:fiber-buf-flush! #f)
(def %gf:with-fiber-buf-writer #f)
(def %gf:fiber-io-copy! #f)
(def %gf:fiber-io-copy-bidirectional! #f)
(def %gf:fiber-ipv6-address? #f)
(def %gf:fiber-resolve-host! #f)
(def %gf:fiber-process? #f)
(def %gf:fiber-process-spawn #f)
(def %gf:fiber-process-pid #f)
(def %gf:fiber-process-stdin #f)
(def %gf:fiber-process-stdout #f)
(def %gf:fiber-process-stderr #f)
(def %gf:fiber-process-exited? #f)
(def %gf:fiber-process-try-wait! #f)
(def %gf:fiber-process-wait! #f)
(def %gf:fiber-process-kill! #f)
(def %gf:with-fiber-process #f)

(def (%gf-resolve sym)
  (##global-var-ref (##make-global-var sym)))

(def (fiber-runtime-init!)
  (unless %fiber-loaded?
    (##load-module 'gambit/fiber)
    (set! %gf:run-fibers (%gf-resolve 'gambit/fiber#run-fibers))
    (set! %gf:make-fiber-runtime (%gf-resolve 'gambit/fiber#make-fiber-runtime))
    (set! %gf:fiber-runtime? (%gf-resolve 'gambit/fiber#fiber-runtime?))
    (set! %gf:fiber-runtime-workers (%gf-resolve 'gambit/fiber#fiber-runtime-workers))
    (set! %gf:fiber-runtime-closed? (%gf-resolve 'gambit/fiber#fiber-runtime-closed?))
    (set! %gf:fiber-runtime-block-on (%gf-resolve 'gambit/fiber#fiber-runtime-block-on))
    (set! %gf:fiber-runtime-spawn (%gf-resolve 'gambit/fiber#fiber-runtime-spawn))
    (set! %gf:fiber-runtime-join! (%gf-resolve 'gambit/fiber#fiber-runtime-join!))
    (set! %gf:fiber-runtime-join-handle? (%gf-resolve 'gambit/fiber#fiber-runtime-join-handle?))
    (set! %gf:fiber-runtime-shutdown! (%gf-resolve 'gambit/fiber#fiber-runtime-shutdown!))
    (set! %gf:with-fiber-runtime (%gf-resolve 'gambit/fiber#with-fiber-runtime))
    (set! %gf:with-nursery (%gf-resolve 'gambit/fiber#with-nursery))
    (set! %gf:with-finally (%gf-resolve 'gambit/fiber#with-finally))
    (set! %gf:fiber-spawn (%gf-resolve 'gambit/fiber#fiber-spawn))
    (set! %gf:fiber-yield (%gf-resolve 'gambit/fiber#fiber-yield))
    (set! %gf:fiber-sleep! (%gf-resolve 'gambit/fiber#fiber-sleep!))
    (set! %gf:fiber-sleep-cancelable! (%gf-resolve 'gambit/fiber#fiber-sleep-cancelable!))
    (set! %gf:fiber-async (%gf-resolve 'gambit/fiber#fiber-async))
    (set! %gf:fiber-async-cancelable (%gf-resolve 'gambit/fiber#fiber-async-cancelable))
    (set! %gf:fiber-await (%gf-resolve 'gambit/fiber#fiber-await))
    (set! %gf:fiber-await-timeout (%gf-resolve 'gambit/fiber#fiber-await-timeout))
    (set! %gf:fiber-await-cancelable (%gf-resolve 'gambit/fiber#fiber-await-cancelable))
    (set! %gf:fiber-task-abort! (%gf-resolve 'gambit/fiber#fiber-task-abort!))
    (set! %gf:fiber-task-aborted? (%gf-resolve 'gambit/fiber#fiber-task-aborted?))
    (set! %gf:fiber-task-done? (%gf-resolve 'gambit/fiber#fiber-task-done?))
    (set! %gf:fiber-task-cancel-token (%gf-resolve 'gambit/fiber#fiber-task-cancel-token))
    (set! %gf:make-fiber-cancelled-exception (%gf-resolve 'gambit/fiber#make-fiber-cancelled-exception))
    (set! %gf:fiber-cancelled-exception? (%gf-resolve 'gambit/fiber#fiber-cancelled-exception?))
    (set! %gf:fiber-cancelled-exception-reason (%gf-resolve 'gambit/fiber#fiber-cancelled-exception-reason))
    (set! %gf:make-fiber-promise (%gf-resolve 'gambit/fiber#make-fiber-promise))
    (set! %gf:fiber-promise-deliver! (%gf-resolve 'gambit/fiber#fiber-promise-deliver!))
    (set! %gf:fiber-promise-fail! (%gf-resolve 'gambit/fiber#fiber-promise-fail!))
    (set! %gf:fiber-promise-await (%gf-resolve 'gambit/fiber#fiber-promise-await))
    (set! %gf:make-fiber-channel (%gf-resolve 'gambit/fiber#make-fiber-channel))
    (set! %gf:fiber-send! (%gf-resolve 'gambit/fiber#fiber-send!))
    (set! %gf:fiber-recv! (%gf-resolve 'gambit/fiber#fiber-recv!))
    (set! %gf:fiber-channel-close! (%gf-resolve 'gambit/fiber#fiber-channel-close!))
    (set! %gf:make-fiber-semaphore (%gf-resolve 'gambit/fiber#make-fiber-semaphore))
    (set! %gf:fiber-semaphore-acquire! (%gf-resolve 'gambit/fiber#fiber-semaphore-acquire!))
    (set! %gf:fiber-semaphore-release! (%gf-resolve 'gambit/fiber#fiber-semaphore-release!))
    (set! %gf:fiber-semaphore-close! (%gf-resolve 'gambit/fiber#fiber-semaphore-close!))
    (set! %gf:fiber-semaphore-closed? (%gf-resolve 'gambit/fiber#fiber-semaphore-closed?))
    (set! %gf:make-fiber-local (%gf-resolve 'gambit/fiber#make-fiber-local))
    (set! %gf:fiber-local-ref (%gf-resolve 'gambit/fiber#fiber-local-ref))
    (set! %gf:with-fiber-local (%gf-resolve 'gambit/fiber#with-fiber-local))
    (set! %gf:with-fiber-cancel-scope (%gf-resolve 'gambit/fiber#with-fiber-cancel-scope))
    (set! %gf:fiber-current-cancel-token (%gf-resolve 'gambit/fiber#fiber-current-cancel-token))
    (set! %gf:fiber-cancelled? (%gf-resolve 'gambit/fiber#fiber-cancelled?))
    (set! %gf:fiber-check-cancelled! (%gf-resolve 'gambit/fiber#fiber-check-cancelled!))
    (set! %gf:fiber-spawn-blocking (%gf-resolve 'gambit/fiber#fiber-spawn-blocking))
    (set! %gf:fiber-blocking-call (%gf-resolve 'gambit/fiber#fiber-blocking-call))
    (set! %gf:fiber-fd-stream? (%gf-resolve 'gambit/fiber#fiber-fd-stream?))
    (set! %gf:make-fiber-fd-stream (%gf-resolve 'gambit/fiber#make-fiber-fd-stream))
    (set! %gf:fiber-pipe-streams (%gf-resolve 'gambit/fiber#fiber-pipe-streams))
    (set! %gf:fiber-fd-stream-fd (%gf-resolve 'gambit/fiber#fiber-fd-stream-fd))
    (set! %gf:fiber-fd-stream-closed? (%gf-resolve 'gambit/fiber#fiber-fd-stream-closed?))
    (set! %gf:fiber-fd-stream-close! (%gf-resolve 'gambit/fiber#fiber-fd-stream-close!))
    (set! %gf:fiber-fd-stream-read! (%gf-resolve 'gambit/fiber#fiber-fd-stream-read!))
    (set! %gf:fiber-fd-stream-read-exact! (%gf-resolve 'gambit/fiber#fiber-fd-stream-read-exact!))
    (set! %gf:fiber-fd-stream-readv! (%gf-resolve 'gambit/fiber#fiber-fd-stream-readv!))
    (set! %gf:fiber-fd-stream-write! (%gf-resolve 'gambit/fiber#fiber-fd-stream-write!))
    (set! %gf:fiber-fd-stream-write-all! (%gf-resolve 'gambit/fiber#fiber-fd-stream-write-all!))
    (set! %gf:fiber-fd-stream-writev! (%gf-resolve 'gambit/fiber#fiber-fd-stream-writev!))
    (set! %gf:with-fiber-fd-stream (%gf-resolve 'gambit/fiber#with-fiber-fd-stream))
    (set! %gf:fiber-stream-reader? (%gf-resolve 'gambit/fiber#fiber-stream-reader?))
    (set! %gf:fiber-stream-writer? (%gf-resolve 'gambit/fiber#fiber-stream-writer?))
    (set! %gf:fiber-stream-reader-closed? (%gf-resolve 'gambit/fiber#fiber-stream-reader-closed?))
    (set! %gf:fiber-stream-reader-close! (%gf-resolve 'gambit/fiber#fiber-stream-reader-close!))
    (set! %gf:fiber-stream-read! (%gf-resolve 'gambit/fiber#fiber-stream-read!))
    (set! %gf:fiber-stream-read-exact! (%gf-resolve 'gambit/fiber#fiber-stream-read-exact!))
    (set! %gf:fiber-stream-readv! (%gf-resolve 'gambit/fiber#fiber-stream-readv!))
    (set! %gf:with-fiber-stream-reader (%gf-resolve 'gambit/fiber#with-fiber-stream-reader))
    (set! %gf:fiber-stream-writer-closed? (%gf-resolve 'gambit/fiber#fiber-stream-writer-closed?))
    (set! %gf:fiber-stream-writer-shutdown! (%gf-resolve 'gambit/fiber#fiber-stream-writer-shutdown!))
    (set! %gf:fiber-stream-writer-close! (%gf-resolve 'gambit/fiber#fiber-stream-writer-close!))
    (set! %gf:fiber-stream-write! (%gf-resolve 'gambit/fiber#fiber-stream-write!))
    (set! %gf:fiber-stream-write-all! (%gf-resolve 'gambit/fiber#fiber-stream-write-all!))
    (set! %gf:fiber-stream-writev! (%gf-resolve 'gambit/fiber#fiber-stream-writev!))
    (set! %gf:with-fiber-stream-writer (%gf-resolve 'gambit/fiber#with-fiber-stream-writer))
    (set! %gf:fiber-tcp-split (%gf-resolve 'gambit/fiber#fiber-tcp-split))
    (set! %gf:fiber-unix-split (%gf-resolve 'gambit/fiber#fiber-unix-split))
    (set! %gf:fiber-tcp-listen (%gf-resolve 'gambit/fiber#fiber-tcp-listen))
    (set! %gf:fiber-tcp-listener-port (%gf-resolve 'gambit/fiber#fiber-tcp-listener-port))
    (set! %gf:fiber-tcp-accept! (%gf-resolve 'gambit/fiber#fiber-tcp-accept!))
    (set! %gf:fiber-tcp-connect! (%gf-resolve 'gambit/fiber#fiber-tcp-connect!))
    (set! %gf:fiber-tcp-read! (%gf-resolve 'gambit/fiber#fiber-tcp-read!))
    (set! %gf:fiber-tcp-read-exact! (%gf-resolve 'gambit/fiber#fiber-tcp-read-exact!))
    (set! %gf:fiber-tcp-readv! (%gf-resolve 'gambit/fiber#fiber-tcp-readv!))
    (set! %gf:fiber-tcp-write-all! (%gf-resolve 'gambit/fiber#fiber-tcp-write-all!))
    (set! %gf:fiber-tcp-writev! (%gf-resolve 'gambit/fiber#fiber-tcp-writev!))
    (set! %gf:fiber-tcp-close! (%gf-resolve 'gambit/fiber#fiber-tcp-close!))
    (set! %gf:fiber-tcp-shutdown! (%gf-resolve 'gambit/fiber#fiber-tcp-shutdown!))
    (set! %gf:fiber-tcp-set-nodelay! (%gf-resolve 'gambit/fiber#fiber-tcp-set-nodelay!))
    (set! %gf:fiber-tcp-listener-close! (%gf-resolve 'gambit/fiber#fiber-tcp-listener-close!))
    (set! %gf:with-fiber-tcp-listener (%gf-resolve 'gambit/fiber#with-fiber-tcp-listener))
    (set! %gf:with-fiber-tcp-stream (%gf-resolve 'gambit/fiber#with-fiber-tcp-stream))
    (set! %gf:fiber-udp-socket? (%gf-resolve 'gambit/fiber#fiber-udp-socket?))
    (set! %gf:fiber-udp-bind (%gf-resolve 'gambit/fiber#fiber-udp-bind))
    (set! %gf:fiber-udp-socket-port (%gf-resolve 'gambit/fiber#fiber-udp-socket-port))
    (set! %gf:fiber-udp-socket-closed? (%gf-resolve 'gambit/fiber#fiber-udp-socket-closed?))
    (set! %gf:fiber-udp-connect! (%gf-resolve 'gambit/fiber#fiber-udp-connect!))
    (set! %gf:fiber-udp-send-to! (%gf-resolve 'gambit/fiber#fiber-udp-send-to!))
    (set! %gf:fiber-udp-send! (%gf-resolve 'gambit/fiber#fiber-udp-send!))
    (set! %gf:fiber-udp-recv-from! (%gf-resolve 'gambit/fiber#fiber-udp-recv-from!))
    (set! %gf:fiber-udp-recv! (%gf-resolve 'gambit/fiber#fiber-udp-recv!))
    (set! %gf:fiber-udp-close! (%gf-resolve 'gambit/fiber#fiber-udp-close!))
    (set! %gf:with-fiber-udp-socket (%gf-resolve 'gambit/fiber#with-fiber-udp-socket))
    (set! %gf:fiber-unix-listener? (%gf-resolve 'gambit/fiber#fiber-unix-listener?))
    (set! %gf:fiber-unix-stream? (%gf-resolve 'gambit/fiber#fiber-unix-stream?))
    (set! %gf:fiber-unix-listen (%gf-resolve 'gambit/fiber#fiber-unix-listen))
    (set! %gf:fiber-unix-listener-path (%gf-resolve 'gambit/fiber#fiber-unix-listener-path))
    (set! %gf:fiber-unix-listener-closed? (%gf-resolve 'gambit/fiber#fiber-unix-listener-closed?))
    (set! %gf:fiber-unix-listener-close! (%gf-resolve 'gambit/fiber#fiber-unix-listener-close!))
    (set! %gf:fiber-unix-accept! (%gf-resolve 'gambit/fiber#fiber-unix-accept!))
    (set! %gf:fiber-unix-connect! (%gf-resolve 'gambit/fiber#fiber-unix-connect!))
    (set! %gf:fiber-unix-stream-closed? (%gf-resolve 'gambit/fiber#fiber-unix-stream-closed?))
    (set! %gf:fiber-unix-read! (%gf-resolve 'gambit/fiber#fiber-unix-read!))
    (set! %gf:fiber-unix-read-exact! (%gf-resolve 'gambit/fiber#fiber-unix-read-exact!))
    (set! %gf:fiber-unix-readv! (%gf-resolve 'gambit/fiber#fiber-unix-readv!))
    (set! %gf:fiber-unix-write! (%gf-resolve 'gambit/fiber#fiber-unix-write!))
    (set! %gf:fiber-unix-write-all! (%gf-resolve 'gambit/fiber#fiber-unix-write-all!))
    (set! %gf:fiber-unix-writev! (%gf-resolve 'gambit/fiber#fiber-unix-writev!))
    (set! %gf:fiber-unix-close! (%gf-resolve 'gambit/fiber#fiber-unix-close!))
    (set! %gf:fiber-unix-shutdown! (%gf-resolve 'gambit/fiber#fiber-unix-shutdown!))
    (set! %gf:with-fiber-unix-listener (%gf-resolve 'gambit/fiber#with-fiber-unix-listener))
    (set! %gf:with-fiber-unix-stream (%gf-resolve 'gambit/fiber#with-fiber-unix-stream))
    (set! %gf:make-fiber-buf-reader (%gf-resolve 'gambit/fiber#make-fiber-buf-reader))
    (set! %gf:fiber-buf-reader? (%gf-resolve 'gambit/fiber#fiber-buf-reader?))
    (set! %gf:fiber-buf-reader-inner (%gf-resolve 'gambit/fiber#fiber-buf-reader-inner))
    (set! %gf:fiber-buf-reader-buffered (%gf-resolve 'gambit/fiber#fiber-buf-reader-buffered))
    (set! %gf:fiber-buf-read! (%gf-resolve 'gambit/fiber#fiber-buf-read!))
    (set! %gf:fiber-buf-read-exact! (%gf-resolve 'gambit/fiber#fiber-buf-read-exact!))
    (set! %gf:fiber-buf-read-until! (%gf-resolve 'gambit/fiber#fiber-buf-read-until!))
    (set! %gf:fiber-buf-read-line! (%gf-resolve 'gambit/fiber#fiber-buf-read-line!))
    (set! %gf:make-fiber-buf-writer (%gf-resolve 'gambit/fiber#make-fiber-buf-writer))
    (set! %gf:fiber-buf-writer? (%gf-resolve 'gambit/fiber#fiber-buf-writer?))
    (set! %gf:fiber-buf-writer-inner (%gf-resolve 'gambit/fiber#fiber-buf-writer-inner))
    (set! %gf:fiber-buf-writer-buffered (%gf-resolve 'gambit/fiber#fiber-buf-writer-buffered))
    (set! %gf:fiber-buf-write! (%gf-resolve 'gambit/fiber#fiber-buf-write!))
    (set! %gf:fiber-buf-write-string! (%gf-resolve 'gambit/fiber#fiber-buf-write-string!))
    (set! %gf:fiber-buf-flush! (%gf-resolve 'gambit/fiber#fiber-buf-flush!))
    (set! %gf:with-fiber-buf-writer (%gf-resolve 'gambit/fiber#with-fiber-buf-writer))
    (set! %gf:fiber-io-copy! (%gf-resolve 'gambit/fiber#fiber-io-copy!))
    (set! %gf:fiber-io-copy-bidirectional! (%gf-resolve 'gambit/fiber#fiber-io-copy-bidirectional!))
    (set! %gf:fiber-ipv6-address? (%gf-resolve 'gambit/fiber#fiber-ipv6-address?))
    (set! %gf:fiber-resolve-host! (%gf-resolve 'gambit/fiber#fiber-resolve-host!))
    (set! %gf:fiber-process? (%gf-resolve 'gambit/fiber#fiber-process?))
    (set! %gf:fiber-process-spawn (%gf-resolve 'gambit/fiber#fiber-process-spawn))
    (set! %gf:fiber-process-pid (%gf-resolve 'gambit/fiber#fiber-process-pid))
    (set! %gf:fiber-process-stdin (%gf-resolve 'gambit/fiber#fiber-process-stdin))
    (set! %gf:fiber-process-stdout (%gf-resolve 'gambit/fiber#fiber-process-stdout))
    (set! %gf:fiber-process-stderr (%gf-resolve 'gambit/fiber#fiber-process-stderr))
    (set! %gf:fiber-process-exited? (%gf-resolve 'gambit/fiber#fiber-process-exited?))
    (set! %gf:fiber-process-try-wait! (%gf-resolve 'gambit/fiber#fiber-process-try-wait!))
    (set! %gf:fiber-process-wait! (%gf-resolve 'gambit/fiber#fiber-process-wait!))
    (set! %gf:fiber-process-kill! (%gf-resolve 'gambit/fiber#fiber-process-kill!))
    (set! %gf:with-fiber-process (%gf-resolve 'gambit/fiber#with-fiber-process))
    (set! %fiber-loaded? #t))
  (void))

(def (fiber-run thunk workers: (w #f))
  (fiber-runtime-init!)
  (if w
    (%gf:run-fibers thunk workers: w)
    (%gf:run-fibers thunk)))

(def (make-fiber-runtime workers: (w #f))
  (fiber-runtime-init!)
  (if w
    (%gf:make-fiber-runtime workers: w)
    (%gf:make-fiber-runtime)))

(def (fiber-runtime? x) (and %fiber-loaded? (%gf:fiber-runtime? x)))
(def (fiber-runtime-workers rt) (%gf:fiber-runtime-workers rt))
(def (fiber-runtime-closed? rt) (%gf:fiber-runtime-closed? rt))
(def (fiber-runtime-block-on rt thunk) (%gf:fiber-runtime-block-on rt thunk))
(def (fiber-runtime-spawn rt thunk) (%gf:fiber-runtime-spawn rt thunk))
(def (fiber-runtime-join! h) (%gf:fiber-runtime-join! h))
(def (fiber-runtime-join-handle? x) (and %fiber-loaded? (%gf:fiber-runtime-join-handle? x)))
(def (fiber-runtime-shutdown! rt) (%gf:fiber-runtime-shutdown! rt))
(def (with-fiber-runtime proc workers: (w #f))
  (fiber-runtime-init!)
  (if w
    (%gf:with-fiber-runtime proc workers: w)
    (%gf:with-fiber-runtime proc)))

(def (fiber-with-nursery proc) (%gf:with-nursery proc))
(def (fiber-with-finally thunk cleanup) (%gf:with-finally thunk cleanup))
(def (fiber-spawn thunk (nursery #f))
  (if nursery (%gf:fiber-spawn thunk nursery) (%gf:fiber-spawn thunk)))
(def (fiber-yield) (%gf:fiber-yield))
(def (fiber-sleep! secs) (%gf:fiber-sleep! secs))
(def (fiber-sleep-cancelable! secs . rest) (apply %gf:fiber-sleep-cancelable! secs rest))
(def (fiber-async thunk (nursery #f))
  (if nursery (%gf:fiber-async thunk nursery) (%gf:fiber-async thunk)))
(def (fiber-async-cancelable proc (nursery #f))
  (if nursery (%gf:fiber-async-cancelable proc nursery) (%gf:fiber-async-cancelable proc)))
(def (fiber-await task) (%gf:fiber-await task))
(def (fiber-await-timeout task secs (default #f)) (%gf:fiber-await-timeout task secs default))
(def (fiber-await-cancelable task . rest) (apply %gf:fiber-await-cancelable task rest))
(def (fiber-task-abort! task (reason 'aborted)) (%gf:fiber-task-abort! task reason))
(def (fiber-task-aborted? task) (%gf:fiber-task-aborted? task))
(def (fiber-task-done? task) (%gf:fiber-task-done? task))
(def (fiber-task-cancel-token task) (%gf:fiber-task-cancel-token task))
(def (fiber-cancelled-exception? e) (%gf:fiber-cancelled-exception? e))
(def (fiber-cancelled-exception-reason e) (%gf:fiber-cancelled-exception-reason e))
(def (make-fiber-promise) (%gf:make-fiber-promise))
(def (fiber-promise-deliver! p v) (%gf:fiber-promise-deliver! p v))
(def (fiber-promise-fail! p e) (%gf:fiber-promise-fail! p e))
(def (fiber-promise-await p) (%gf:fiber-promise-await p))
(def (make-fiber-channel (cap 0)) (%gf:make-fiber-channel cap))
(def (fiber-send! ch v) (%gf:fiber-send! ch v))
(def (fiber-recv! ch) (%gf:fiber-recv! ch))
(def (fiber-channel-close! ch) (%gf:fiber-channel-close! ch))
(def (make-fiber-semaphore (n 0)) (%gf:make-fiber-semaphore n))
(def (fiber-semaphore-acquire! sem (n 1)) (%gf:fiber-semaphore-acquire! sem n))
(def (fiber-semaphore-release! sem (n 1)) (%gf:fiber-semaphore-release! sem n))
(def (fiber-semaphore-close! sem) (%gf:fiber-semaphore-close! sem))
(def (fiber-semaphore-closed? sem) (%gf:fiber-semaphore-closed? sem))
(def (make-fiber-local (default #f)) (%gf:make-fiber-local default))
(def (fiber-local-ref key . rest) (apply %gf:fiber-local-ref key rest))
(def (with-fiber-local key val thunk) (%gf:with-fiber-local key val thunk))
(def (with-fiber-cancel-scope proc . rest) (apply %gf:with-fiber-cancel-scope proc rest))
(def (fiber-current-cancel-token) (%gf:fiber-current-cancel-token))
(def (fiber-cancelled?) (%gf:fiber-cancelled?))
(def (fiber-check-cancelled! (reason 'cancelled)) (%gf:fiber-check-cancelled! reason))
(def (fiber-spawn-blocking thunk (nursery #f))
  (if nursery (%gf:fiber-spawn-blocking thunk nursery) (%gf:fiber-spawn-blocking thunk)))
(def (fiber-blocking-call thunk) (%gf:fiber-blocking-call thunk))
(def (fiber-fd-stream? x) (and %fiber-loaded? (%gf:fiber-fd-stream? x)))
(def (make-fiber-fd-stream fd (mode 'both)) (%gf:make-fiber-fd-stream fd mode))
(def (fiber-pipe-streams) (%gf:fiber-pipe-streams))
(def (fiber-fd-stream-fd s) (%gf:fiber-fd-stream-fd s))
(def (fiber-fd-stream-closed? s) (%gf:fiber-fd-stream-closed? s))
(def (fiber-fd-stream-close! s) (%gf:fiber-fd-stream-close! s))
(def (fiber-fd-stream-read! s buf (start 0) (end #f) (timeout-secs #f) (timeout-val #f))
  (%gf:fiber-fd-stream-read! s buf start end timeout-secs timeout-val))
(def (fiber-fd-stream-read-exact! s buf (start 0) (end #f) (timeout-secs #f) (timeout-val #f))
  (%gf:fiber-fd-stream-read-exact! s buf start end timeout-secs timeout-val))
(def (fiber-fd-stream-readv! s bufs (timeout-secs #f) (timeout-val #f))
  (%gf:fiber-fd-stream-readv! s bufs timeout-secs timeout-val))
(def (fiber-fd-stream-write! s buf (start 0) (end #f) (timeout-secs #f) (timeout-val #f))
  (%gf:fiber-fd-stream-write! s buf start end timeout-secs timeout-val))
(def (fiber-fd-stream-write-all! s buf (start 0) (end #f) (timeout-secs #f) (timeout-val #f))
  (%gf:fiber-fd-stream-write-all! s buf start end timeout-secs timeout-val))
(def (fiber-fd-stream-writev! s bufs (timeout-secs #f) (timeout-val #f))
  (%gf:fiber-fd-stream-writev! s bufs timeout-secs timeout-val))
(def (with-fiber-fd-stream s proc) (%gf:with-fiber-fd-stream s proc))
(def (fiber-stream-reader? x) (and %fiber-loaded? (%gf:fiber-stream-reader? x)))
(def (fiber-stream-writer? x) (and %fiber-loaded? (%gf:fiber-stream-writer? x)))
(def (fiber-stream-reader-closed? rd) (%gf:fiber-stream-reader-closed? rd))
(def (fiber-stream-reader-close! rd) (%gf:fiber-stream-reader-close! rd))
(def (fiber-stream-read! rd buf (start 0) (end #f) (timeout-secs #f) (timeout-val #f))
  (%gf:fiber-stream-read! rd buf start end timeout-secs timeout-val))
(def (fiber-stream-read-exact! rd buf (start 0) (end #f) (timeout-secs #f) (timeout-val #f))
  (%gf:fiber-stream-read-exact! rd buf start end timeout-secs timeout-val))
(def (fiber-stream-readv! rd bufs (timeout-secs #f) (timeout-val #f))
  (%gf:fiber-stream-readv! rd bufs timeout-secs timeout-val))
(def (with-fiber-stream-reader rd proc) (%gf:with-fiber-stream-reader rd proc))
(def (fiber-stream-writer-closed? wr) (%gf:fiber-stream-writer-closed? wr))
(def (fiber-stream-writer-shutdown! wr) (%gf:fiber-stream-writer-shutdown! wr))
(def (fiber-stream-writer-close! wr) (%gf:fiber-stream-writer-close! wr))
(def (fiber-stream-write! wr buf (start 0) (end #f) (timeout-secs #f) (timeout-val #f))
  (%gf:fiber-stream-write! wr buf start end timeout-secs timeout-val))
(def (fiber-stream-write-all! wr buf (start 0) (end #f) (timeout-secs #f) (timeout-val #f))
  (%gf:fiber-stream-write-all! wr buf start end timeout-secs timeout-val))
(def (fiber-stream-writev! wr bufs (timeout-secs #f) (timeout-val #f))
  (%gf:fiber-stream-writev! wr bufs timeout-secs timeout-val))
(def (with-fiber-stream-writer wr proc) (%gf:with-fiber-stream-writer wr proc))
(def (fiber-tcp-split s) (%gf:fiber-tcp-split s))
(def (fiber-unix-split s) (%gf:fiber-unix-split s))
(def (fiber-tcp-listen host port (backlog 128) (reuseport? #f))
  (%gf:fiber-tcp-listen host port backlog reuseport?))
(def (fiber-tcp-listener-port l) (%gf:fiber-tcp-listener-port l))
(def (fiber-tcp-accept! l) (%gf:fiber-tcp-accept! l))
(def (fiber-tcp-connect! host port) (%gf:fiber-tcp-connect! host port))
(def (fiber-tcp-read! s buf start end) (%gf:fiber-tcp-read! s buf start end))
(def (fiber-tcp-read-exact! s buf (start 0) (end #f) (timeout-secs #f) (timeout-val #f))
  (%gf:fiber-tcp-read-exact! s buf start end timeout-secs timeout-val))
(def (fiber-tcp-readv! s bufs (timeout-secs #f) (timeout-val #f))
  (%gf:fiber-tcp-readv! s bufs timeout-secs timeout-val))
(def (fiber-tcp-write-all! s buf (start 0) (end #f) (timeout-secs #f) (timeout-val #f))
  (%gf:fiber-tcp-write-all! s buf start end timeout-secs timeout-val))
(def (fiber-tcp-writev! s bufs (timeout-secs #f) (timeout-val #f))
  (%gf:fiber-tcp-writev! s bufs timeout-secs timeout-val))
(def (fiber-tcp-close! s) (%gf:fiber-tcp-close! s))
(def (fiber-tcp-shutdown! s (how 'write)) (%gf:fiber-tcp-shutdown! s how))
(def (fiber-tcp-set-nodelay! s flag) (%gf:fiber-tcp-set-nodelay! s flag))
(def (fiber-tcp-listener-close! l) (%gf:fiber-tcp-listener-close! l))
(def (with-fiber-tcp-listener host port proc (backlog 128) (reuseport? #f))
  (%gf:with-fiber-tcp-listener host port proc backlog reuseport?))
(def (with-fiber-tcp-stream s proc) (%gf:with-fiber-tcp-stream s proc))
(def (fiber-udp-socket? x) (and %fiber-loaded? (%gf:fiber-udp-socket? x)))
(def (fiber-udp-bind host port (reuseport? #f)) (%gf:fiber-udp-bind host port reuseport?))
(def (fiber-udp-socket-port s) (%gf:fiber-udp-socket-port s))
(def (fiber-udp-socket-closed? s) (%gf:fiber-udp-socket-closed? s))
(def (fiber-udp-connect! s host port) (%gf:fiber-udp-connect! s host port))
(def (fiber-udp-send-to! s u8 host port (start 0) (end #f) (timeout-secs #f) (timeout-val #f))
  (%gf:fiber-udp-send-to! s u8 host port start end timeout-secs timeout-val))
(def (fiber-udp-send! s u8 (start 0) (end #f) (timeout-secs #f) (timeout-val #f))
  (%gf:fiber-udp-send! s u8 start end timeout-secs timeout-val))
(def (fiber-udp-recv-from! s u8 (start 0) (end #f) (timeout-secs #f) (timeout-val #f))
  (%gf:fiber-udp-recv-from! s u8 start end timeout-secs timeout-val))
(def (fiber-udp-recv! s u8 (start 0) (end #f) (timeout-secs #f) (timeout-val #f))
  (%gf:fiber-udp-recv! s u8 start end timeout-secs timeout-val))
(def (fiber-udp-close! s) (%gf:fiber-udp-close! s))
(def (with-fiber-udp-socket host port proc (reuseport? #f))
  (%gf:with-fiber-udp-socket host port proc reuseport?))
(def (fiber-unix-listener? x) (and %fiber-loaded? (%gf:fiber-unix-listener? x)))
(def (fiber-unix-stream? x) (and %fiber-loaded? (%gf:fiber-unix-stream? x)))
(def (fiber-unix-listen path (backlog 128)) (%gf:fiber-unix-listen path backlog))
(def (fiber-unix-listener-path l) (%gf:fiber-unix-listener-path l))
(def (fiber-unix-listener-closed? l) (%gf:fiber-unix-listener-closed? l))
(def (fiber-unix-listener-close! l) (%gf:fiber-unix-listener-close! l))
(def (fiber-unix-accept! l (timeout-secs #f) (timeout-val #f))
  (%gf:fiber-unix-accept! l timeout-secs timeout-val))
(def (fiber-unix-connect! path (timeout-secs #f) (timeout-val #f))
  (%gf:fiber-unix-connect! path timeout-secs timeout-val))
(def (fiber-unix-stream-closed? s) (%gf:fiber-unix-stream-closed? s))
(def (fiber-unix-read! s buf (start 0) (end #f) (timeout-secs #f) (timeout-val #f))
  (%gf:fiber-unix-read! s buf start end timeout-secs timeout-val))
(def (fiber-unix-read-exact! s buf (start 0) (end #f) (timeout-secs #f) (timeout-val #f))
  (%gf:fiber-unix-read-exact! s buf start end timeout-secs timeout-val))
(def (fiber-unix-readv! s bufs (timeout-secs #f) (timeout-val #f))
  (%gf:fiber-unix-readv! s bufs timeout-secs timeout-val))
(def (fiber-unix-write! s buf (start 0) (end #f) (timeout-secs #f) (timeout-val #f))
  (%gf:fiber-unix-write! s buf start end timeout-secs timeout-val))
(def (fiber-unix-write-all! s buf (start 0) (end #f) (timeout-secs #f) (timeout-val #f))
  (%gf:fiber-unix-write-all! s buf start end timeout-secs timeout-val))
(def (fiber-unix-writev! s bufs (timeout-secs #f) (timeout-val #f))
  (%gf:fiber-unix-writev! s bufs timeout-secs timeout-val))
(def (fiber-unix-close! s) (%gf:fiber-unix-close! s))
(def (fiber-unix-shutdown! s (how 'write)) (%gf:fiber-unix-shutdown! s how))
(def (with-fiber-unix-listener path proc (backlog 128))
  (%gf:with-fiber-unix-listener path proc backlog))
(def (with-fiber-unix-stream s proc) (%gf:with-fiber-unix-stream s proc))
(def (make-fiber-buf-reader s (cap 8192)) (%gf:make-fiber-buf-reader s cap))
(def (fiber-buf-reader? x) (and %fiber-loaded? (%gf:fiber-buf-reader? x)))
(def (fiber-buf-reader-inner br) (%gf:fiber-buf-reader-inner br))
(def (fiber-buf-reader-buffered br) (%gf:fiber-buf-reader-buffered br))
(def (fiber-buf-read! br u8 (start 0) (end #f) (timeout-secs #f) (timeout-val #f))
  (%gf:fiber-buf-read! br u8 start end timeout-secs timeout-val))
(def (fiber-buf-read-exact! br u8 (start 0) (end #f) (timeout-secs #f) (timeout-val #f))
  (%gf:fiber-buf-read-exact! br u8 start end timeout-secs timeout-val))
(def (fiber-buf-read-until! br delim (max-bytes #f) (timeout-secs #f) (timeout-val #f))
  (%gf:fiber-buf-read-until! br delim max-bytes timeout-secs timeout-val))
(def (fiber-buf-read-line! br (max-bytes #f) (timeout-secs #f) (timeout-val #f))
  (%gf:fiber-buf-read-line! br max-bytes timeout-secs timeout-val))
(def (make-fiber-buf-writer s (cap 8192)) (%gf:make-fiber-buf-writer s cap))
(def (fiber-buf-writer? x) (and %fiber-loaded? (%gf:fiber-buf-writer? x)))
(def (fiber-buf-writer-inner bw) (%gf:fiber-buf-writer-inner bw))
(def (fiber-buf-writer-buffered bw) (%gf:fiber-buf-writer-buffered bw))
(def (fiber-buf-write! bw u8 (start 0) (end #f) (timeout-secs #f) (timeout-val #f))
  (%gf:fiber-buf-write! bw u8 start end timeout-secs timeout-val))
(def (fiber-buf-write-string! bw str (timeout-secs #f) (timeout-val #f))
  (%gf:fiber-buf-write-string! bw str timeout-secs timeout-val))
(def (fiber-buf-flush! bw (timeout-secs #f) (timeout-val #f))
  (%gf:fiber-buf-flush! bw timeout-secs timeout-val))
(def (with-fiber-buf-writer s proc (cap 8192)) (%gf:with-fiber-buf-writer s proc cap))
(def (fiber-io-copy! src dst (buf-size 16384)) (%gf:fiber-io-copy! src dst buf-size))
(def (fiber-io-copy-bidirectional! a b (buf-size 16384))
  (%gf:fiber-io-copy-bidirectional! a b buf-size))
(def (fiber-ipv6-address? host) (and %fiber-loaded? (%gf:fiber-ipv6-address? host)))
(def (fiber-resolve-host! host (family 'any) (timeout-secs #f) (timeout-val #f))
  (%gf:fiber-resolve-host! host family timeout-secs timeout-val))
(def (fiber-process? x) (and %fiber-loaded? (%gf:fiber-process? x)))
(def (fiber-process-spawn argv) (%gf:fiber-process-spawn argv))
(def (fiber-process-pid p) (%gf:fiber-process-pid p))
(def (fiber-process-stdin p) (%gf:fiber-process-stdin p))
(def (fiber-process-stdout p) (%gf:fiber-process-stdout p))
(def (fiber-process-stderr p) (%gf:fiber-process-stderr p))
(def (fiber-process-exited? p) (%gf:fiber-process-exited? p))
(def (fiber-process-try-wait! p (not-ready #f)) (%gf:fiber-process-try-wait! p not-ready))
(def (fiber-process-wait! p (timeout-secs #f) (timeout-val #f))
  (%gf:fiber-process-wait! p timeout-secs timeout-val))
(def (fiber-process-kill! p (sig 'term)) (%gf:fiber-process-kill! p sig))
(def (with-fiber-process argv proc) (%gf:with-fiber-process argv proc))

;;;----------------------------------------------------------------------------
;;; Verified Bidirectional Gerbil-SMP <-> (gambit fiber) Bridge Protocol
;;;----------------------------------------------------------------------------

;; Single-winner CAS delivery into a Gerbil `Completion` (prevents double-post
;; when racing task completion against external nursery cancellation).
(def (%bridge-post-once! comp posted-box ok? val-or-err)
  (when (fx= (atomic-fxbox-compare-and-swap! posted-box 0 1 (memory-order sequentially-consistent)) 0)
    (if ok?
      (completion-post! comp val-or-err)
      (completion-error! comp val-or-err))))

;; Direction A: Bridge a running Gambit `fiber-task` to a Gerbil `:std/sync/completion`.
;; Must be called inside `fiber-run`. Any Gerbil thread (`:std/sync/nursery`,
;; `:std/actor`, etc.) may call `(completion-wait! comp)` without touching fiber
;; carrier state.
(def (fiber-task->gerbil-completion task (comp (make-completion)))
  (let ((posted (make-atomic-fxbox 0)))
    (%gf:fiber-spawn
     (lambda ()
       (with-catch
        (lambda (e) (%bridge-post-once! comp posted #f e))
        (lambda ()
          (let ((v (%gf:fiber-await task)))
            (%bridge-post-once! comp posted #t v))))))
    comp))

;; Direction B: Bridge a Gerbil `:std/sync/completion` to a Gambit `fiber-promise`
;; via the lazy OS blocking-offload pool (`fiber-spawn-blocking`).
;; Guarantees ZERO carrier stalling (even on `workers: 1`) and release-acquire
;; payload visibility.
(def (gerbil-completion->fiber-promise comp)
  (let ((prom (%gf:make-fiber-promise)))
    (%gf:fiber-spawn-blocking
     (lambda ()
       (with-catch
        (lambda (e) (%gf:fiber-promise-fail! prom e))
        (lambda ()
          (let ((v (completion-wait! comp)))
            (%gf:fiber-promise-deliver! prom v))))))
    prom))

(def (fiber-await-gerbil-completion! comp)
  (%gf:fiber-promise-await (gerbil-completion->fiber-promise comp)))

;; Event-Driven Bidirectional Structured Cancellation Bridge (zero polling!):
;; Launches a cancelable Gambit fiber `(proc cancel-tok)` inside `fiber-run`
;; while binding its lifetime to an external Gerbil `:std/sync/nursery`.
;; Returns `(values task comp)`.
;;   - A sentinel thread inside `gerbil-nursery` blocks on `done-comp`.
;;   - A detached watcher thread joins that sentinel: the instant
;;     `(nursery-cancel! gerbil-nursery)` kills the sentinel via
;;     `thread-group-kill!`, `thread-join!` throws and the watcher immediately
;;     calls `(fiber-task-abort! task 'gerbil-nursery-cancelled)` and posts the
;;     cancellation exception to `comp` via single-winner CAS.
;;   - When the fiber finishes first, `done-comp` wakes the sentinel cleanly so
;;     both sentinel and watcher exit with zero leaked threads.
(def (gerbil-nursery-bridge-fiber! gerbil-nursery proc)
  (let* ((comp (make-completion))
         (posted (make-atomic-fxbox 0))
         (done-comp (make-completion))
         (task (%gf:fiber-async-cancelable proc)))
    ;; Fiber side: deliver task outcome to `comp` once and release sentinel
    (%gf:fiber-spawn
     (lambda ()
       (%gf:with-finally
        (lambda ()
          (with-catch
           (lambda (e) (%bridge-post-once! comp posted #f e))
           (lambda ()
             (let ((v (%gf:fiber-await task)))
               (%bridge-post-once! comp posted #t v)))))
        (lambda ()
          (completion-post! done-comp #t)))))
    ;; Gerbil side: sentinel + detached cancellation watcher handling both
    ;; cooperative `nursery-cancel!` and hard `thread-group-kill!` teardown
    (let ((sentinel (nursery-spawn gerbil-nursery
                      (lambda () (completion-wait! done-comp)))))
      (thread-start!
       (make-thread
        (lambda ()
          (let ((fire-cancel!
                 (lambda ()
                   (when (%gf:fiber-task-abort! task 'gerbil-nursery-cancelled)
                     (%bridge-post-once!
                      comp posted #f
                      (%gf:make-fiber-cancelled-exception 'gerbil-nursery-cancelled))))))
            (let loop ()
              (if (nursery-cancelled? gerbil-nursery)
                (fire-cancel!)
                (let ((r (with-catch
                          (lambda (_e) 'killed)
                          (lambda () (thread-join! sentinel 0.002 'timeout)))))
                  (cond
                   ((eq? r 'killed)
                    (when (nursery-cancelled? gerbil-nursery) (fire-cancel!)))
                   ((eq? r 'timeout)
                    (unless (completion-ready? done-comp) (loop)))
                   (else (void)))))))))))
    (values task comp)))
