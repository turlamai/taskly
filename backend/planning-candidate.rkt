#lang racket/base
;; Deliberately isolated development route. The process environment grants
;; access to one existing prepared V6 file; no browser-supplied filename,
;; creation, migration, restore, or V5 fallback.
(require "../racket/taskly/planning-session.rkt"
         "../racket/taskly/planning-wire.rkt")
(provide make-planning-candidate candidate-dispatch! candidate-close!)
(struct candidate (session) #:mutable)
(define (make-planning-candidate) (candidate #f))
(define (configured-path)
  (and (equal? (getenv "TASKLY_E2E") "1")
       (let ([p (getenv "TASKLY_PLANNING_CANDIDATE")])
         (and p (not (equal? p "")) p))))
(define (candidate-dispatch! c method args)
  (define path (configured-path))
  (cond
    [(equal? method "status")
     (unless (and (hash? args) (zero? (hash-count args)))
       (error 'planning "Status takes no arguments."))
     (hasheq 'enabled (and path #t))]
    [else
     (unless path (error 'planning "Planning candidate is disabled."))
     (unless (candidate-session c)
       (set-candidate-session! c (open-planning-session path)))
     (planning-rpc/json (candidate-session c) method args)]))
(define (candidate-close! c)
  (when (candidate-session c)
    (close-planning-session! (candidate-session c))
    (set-candidate-session! c #f)))
