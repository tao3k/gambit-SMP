;;; -*- Gerbil -*-
;;; SPDX-FileCopyrightText: 2026 tao3k team and Contributors
;;; SPDX-License-Identifier: Apache-2.0 AND LGPL-2.1-or-later
;;;
;;; Reproducer for upstream `gerbil-smp` `src/std/sync/nursery.ss` double-bug:
;;;
;;;   Bug A (`nursery.ss:57-68`, `%tgroup-detach-from-parent!`):
;;;     Expands Gambit's `macro-tgroup-tgroups-deq-remove!` ->
;;;     `(##direct-structure-set! item-next item-prev 3 '#<type thread-group> #f)`.
;;;     When `tgroup` is the tail/sole child of `parent`, `item-next` is the
;;;     deque sentinel `#<thread-groups>` (type `thread-groups`, NOT `thread-group`),
;;;     raising a TypeException on every `parallel-for`, `parallel-map`,
;;;     `parallel-reduce`, and `with-nursery` exit.
;;;
;;;   Bug B (`nursery.ss:63-68` + `242-254`, Leaked Lock + Self-Deadlock):
;;;     `(macro-lock-tgroup! parent)` is acquired before `macro-tgroup-tgroups-deq-remove!`
;;;     without unlocking on exception. When Bug A throws:
;;;       1) In `with-nursery` (`line 242`), `(set! cleaned? #t)` is AFTER line 242,
;;;          so `unwind-protect`'s `finally` clause (`line 254`) immediately re-enters
;;;          `%tgroup-detach-from-parent!` and tries `(macro-lock-tgroup! parent)` a
;;;          second time -> INSTANT SELF-DEADLOCK on the very first `with-nursery` call!
;;;       2) In `parallel-for`/`parallel-map`/`parallel-reduce`, `(set! cleaned? #t)` is
;;;          before `%pfor-finish-and-check!`, so the first call throws TypeException
;;;          AND leaves `parent`'s tgroup lock permanently held -> any subsequent
;;;          `make-thread-group` / `parallel-*` call deadlocks permanently!
;;;
;;; Runs deterministically in < 3 seconds via 1-second watchdog thread.

(import :std/sync/nursery)

(def (run-with-watchdog name thunk)
  (let* ((done? #f)
         (w (spawn (lambda ()
                     (thread-sleep! 1.0)
                     (unless done?
                       (displayln name " | status=SELF_DEADLOCKED | detail=parent tgroup lock leaked on exception")
                       (force-output)
                       (##exit-abruptly 0))))))
    (let ((res (with-catch
                 (lambda (e)
                   (cons 'CRASH
                         (let ((s (with-output-to-string
                                    (lambda () (display-exception e)))))
                           (substring s 0 (min 140 (string-length s))))))
                 (lambda ()
                   (cons 'OK (thunk))))))
      (set! done? #t)
      (displayln name " | status=" (car res) " | detail=" (cdr res))
      (force-output)
      (##exit-abruptly 0))))

(def (main . args)
  (let ((which (if (pair? args) (car args) "parallel-map")))
    (cond
     ((equal? which "with-nursery")
      (run-with-watchdog
        'REPRO_NURSERY_WITH_NURSERY
        (lambda () (with-nursery (lambda (n) (nursery-spawn n (lambda () 42)) 42)))))
     ((equal? which "parallel-for")
      (run-with-watchdog
        'REPRO_NURSERY_PARALLEL_FOR
        (lambda () (let ((v (make-vector 4 0)))
                     (parallel-for 0 4 (lambda (i) (vector-set! v i i)))
                     v))))
     ((equal? which "parallel-map")
      (run-with-watchdog
        'REPRO_NURSERY_PARALLEL_MAP
        (lambda () (parallel-map (lambda (x) (+ x 1)) '(1 2 3 4)))))
     ((equal? which "parallel-reduce")
      (run-with-watchdog
        'REPRO_NURSERY_PARALLEL_REDUCE
        (lambda () (parallel-reduce (lambda (x) (+ x 1)) 0 + '(1 2 3 4)))))
     ((equal? which "deadlock-after-pmap")
      (run-with-watchdog
        'REPRO_NURSERY_DEADLOCK_AFTER_PMAP
        (lambda ()
          (with-catch (lambda (_e) 'caught)
                      (lambda () (parallel-map (lambda (x) (+ x 1)) '(1 2 3 4))))
          ;; Now parent tgroup lock is leaked -> next make-thread-group deadlocks!
          (make-thread-group 'child-after-leak))))
     (else
      (displayln "usage: with-nursery | parallel-for | parallel-map | parallel-reduce | deadlock-after-pmap")))))
