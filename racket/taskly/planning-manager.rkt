#lang racket/base
;; Host-owned V6 activation boundary. No browser-supplied paths or
;; persistent configuration changes. One manager owns one active session.
(require racket/file racket/path "planning-session.rkt" "planning-wire.rkt" "errors.rkt")
(provide make-planning-manager planning-manager-state
         planning-manager-activate! planning-manager-close! planning-manager-dispatch!
         (struct-out planning-selection))

(struct planning-selection (path generation) #:transparent)
(struct manager (lock session path identity generation) #:mutable)
(define (make-planning-manager) (manager (make-semaphore 1) #f #f #f 0))
(define (fail msg) (raise-taskly 'validation 2 msg))
(define (selection m) (planning-selection (manager-path m) (manager-generation m)))
(define (locked m proc) (call-with-semaphore (manager-lock m) proc))
(define (planning-manager-state m)
  (locked m (lambda () (selection m))))

(define (planning-manager-activate! m path)
  (locked m
    (lambda ()
      (define target (path->complete-path path))
      (unless (file-exists? target) (fail "Planning candidate does not exist."))
      (define identity (file-or-directory-identity target))
      (cond
        [(and (manager-session m) (equal? identity (manager-identity m)))
         (selection m)]
        [else
         ;; Opening/validation can fail; leave the existing selection,
         ;; generation and session-owned undo/reminder state untouched.
         (define next (open-planning-session target))
         (with-handlers ([exn:fail?
                          (lambda (e)
                            (close-planning-session! next)
                            (raise e))])
           (when (manager-session m)
             (close-planning-session! (manager-session m))))
         (set-manager-session! m next)
         (set-manager-path! m target)
         (set-manager-identity! m identity)
         (set-manager-generation! m (add1 (manager-generation m)))
         (selection m)]))))

(define (planning-manager-close! m)
  (locked m
    (lambda ()
      (when (manager-session m)
        (close-planning-session! (manager-session m))
        (set-manager-session! m #f)
        (set-manager-path! m #f)
        (set-manager-identity! m #f)
        (set-manager-generation! m (add1 (manager-generation m))))
      (selection m))))

(define (planning-manager-dispatch! m generation method args)
  ;; Do not release the lock between validation and the wire call.
  ;; Even compound wire operations (create then read) are isolated from
  ;; a database switch. Never pass the raw session to the host.
  (locked m
    (lambda ()
      (unless (and (exact-nonnegative-integer? generation)
                   (= generation (manager-generation m)))
        (fail "Stale planning database generation."))
      (unless (manager-session m) (fail "No active planning database."))
      (planning-rpc/json (manager-session m) method args))))
