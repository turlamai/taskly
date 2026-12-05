#lang racket/base
;; Development route only, on the persistent business worker. A host
;; environment path grants access to an existing V6 file; no page paths.
(require racket/path "../racket/taskly/planning-manager.rkt")
(provide make-planning-candidate candidate-dispatch! candidate-close!)
(struct candidate (manager))
(define (make-planning-candidate) (candidate (make-planning-manager)))
(define (configured-path)
  (and (equal? (getenv "TASKLY_E2E") "1")
       (let ([p (getenv "TASKLY_PLANNING_CANDIDATE")])
         (and p (not (equal? p "")) (path->complete-path p)))))
(define (candidate-dispatch! c method args)
  (define path (configured-path))
  (define m (candidate-manager c))
  (cond
    [(equal? method "status")
     (unless (and (hash? args) (zero? (hash-count args)))
       (error 'planning "Status takes no arguments."))
     (if path
         (let ([s (planning-manager-activate! m path)])
           (hasheq 'enabled #t 'generation (planning-selection-generation s)))
         (hasheq 'enabled #f))]
    [else
     (unless path (error 'planning "Planning candidate is disabled."))
     (unless (and (hash? args) (= 2 (hash-count args))
                  (hash-has-key? args 'generation) (hash-has-key? args 'payload)
                  (hash? (hash-ref args 'payload)))
       (error 'planning "Expected planning generation and payload."))
     ;; Only status may bind a newly configured database. Never substitute
     ;; the current generation for one observed by the caller.
     (unless (equal? path (planning-selection-path (planning-manager-state m)))
       (error 'planning "Planning candidate must be bound by status."))
     (planning-manager-dispatch! m (hash-ref args 'generation)
                                 method (hash-ref args 'payload))]))
(define (candidate-close! c)
  (planning-manager-close! (candidate-manager c))
  (void))
