;;; -*- Gerbil -*-
;;; SPDX-FileCopyrightText: 2026 tao3k team and Contributors
;;; SPDX-License-Identifier: Apache-2.0 AND LGPL-2.1-or-later
;;;
;;; Reproducible live witness for Gerbil `:std/control` Phase C51 & C52 parity gaps
;;; discovered by Kontinuum (`gerbil-smp/src/std/control/{prompt,effect}.ss`).
;;;
;;; Run:
;;;   GERBIL_HOME=.data/worktrees/gerbil-smp/build \
;;;     .data/worktrees/gerbil-smp/build/bin/gxi \
;;;     dev/refactoring/modern-c/tests/gerbil-std-control-c51-c52-repro.ss

(import :std/control)

(define-effect eff-e1)
(define-effect eff-e2)
(define-effect eff-ask)

;; 1. Counterexample C51a: `call/1cc` rejected by continuation barrier-entry
;;    MUST NOT burn the live one-shot continuation (`prompt.ss:263-301`).
(def (check-c51-barrier-precheck)
  (let ((tag (make-continuation-prompt-tag 'c51-barrier))
        (captured-k #f)
        (raised? #f))
    (call-with-continuation-prompt
      (lambda ()
        (call-with-continuation-barrier
          (lambda ()
            (call/1cc
              (lambda (k)
                (set! captured-k k)
                'captured-inside-barrier)
              tag)))
        (with-catch
          (lambda (_e) (set! raised? #t) 'blocked)
          (lambda () (captured-k 'illegal-entry-into-barrier))))
      tag
      values)
    (let ((consumed? (one-shot-continuation-consumed? captured-k)))
      (displayln "REPRO_C51_BARRIER | raised=" raised?
                 " | consumed_after_reject=" consumed?
                 " | status=" (if (and raised? (not consumed?))
                                'FIXED_C51_OK
                                'COUNTEREXAMPLE_C51_BURNED_BEFORE_BARRIER)))))

;; 2. Counterexample C51b: `call/1cc` rejected by missing target prompt
;;    MUST NOT burn the live one-shot continuation (`prompt.ss:263-287`).
(def (check-c51-missing-prompt-precheck)
  (let ((tag (make-continuation-prompt-tag 'c51-prompt))
        (captured-k #f)
        (raised? #f))
    (call-with-continuation-prompt
      (lambda ()
        (call/1cc
          (lambda (k)
            (set! captured-k k)
            'captured-inside-prompt)
          tag))
      tag
      values)
    ;; Now outside `tag`: target prompt is NOT active!
    (with-catch
      (lambda (_e) (set! raised? #t) 'missing-prompt)
      (lambda () (captured-k 'illegal-missing-prompt)))
    (let ((consumed? (one-shot-continuation-consumed? captured-k)))
      (displayln "REPRO_C51_PROMPT  | raised=" raised?
                 " | consumed_after_reject=" consumed?
                 " | status=" (if (and raised? (not consumed?))
                                'FIXED_C51_OK
                                'COUNTEREXAMPLE_C51_BURNED_BEFORE_PROMPT)))))

;; 3. Counterexample C52a: Outer `tail:` handler dynamic scope hijacking by
;;    inner handler (`effect.ss:218-225`).
(def (check-c52-tail-scope-isolation)
  (let ((actual
         (with-handler ((tail: (eff-e2) 'outer-e2))
           (with-handler ((tail: (eff-e1) (perform eff-e2)))
             (with-handler ((tail: (eff-e2) 'inner-e2))
               (perform eff-e1))))))
    (displayln "REPRO_C52_SCOPE   | expected=outer-e2 | actual=" actual
               " | status=" (if (eq? actual 'outer-e2)
                              'FIXED_C52_OK
                              'COUNTEREXAMPLE_C52_SCOPE_HIJACKED))))

;; 4. Counterexample C52b: Bounded same-effect `tail:` handler delegation
;;    (detects self-recursion before stack overflow using a 2-call guard).
(def (check-c52-tail-delegation)
  (let ((inner-hits 0))
    (let ((actual
           (with-handler ((tail: (eff-ask) 'outer-ask))
             (with-handler ((tail: (eff-ask)
                              (set! inner-hits (fx+ inner-hits 1))
                              (if (fx> inner-hits 1)
                                'self-recursed-into-inner
                                (perform eff-ask))))
               (perform eff-ask)))))
      (displayln "REPRO_C52_DELEG   | expected=outer-ask | actual=" actual
                 " | inner_hits=" inner-hits
                 " | status=" (if (and (eq? actual 'outer-ask) (fx= inner-hits 1))
                                'FIXED_C52_OK
                                'COUNTEREXAMPLE_C52_SELF_RECURSION)))))

(check-c51-barrier-precheck)
(check-c51-missing-prompt-precheck)
(check-c52-tail-scope-isolation)
(check-c52-tail-delegation)
