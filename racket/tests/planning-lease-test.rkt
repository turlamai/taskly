#lang racket/base
(require rackunit racket/file racket/path racket/runtime-path racket/system
         "../taskly/planning-lease.rkt" "../taskly/errors.rkt"
         "../taskly/planning-session.rkt" "../taskly/planning-snapshot-file.rkt"
         "../taskly/db.rkt" "../taskly/planning.rkt")
(define-runtime-path lease-module "../taskly/planning-lease.rkt")
(define-runtime-path errors-module "../taskly/errors.rkt")
(define root (make-temporary-file "taskly-lease-~a" 'directory))
(define (seed path)
  (call-with-output-file path (lambda (out) (display "database fixture" out))))
(define (database-error? e)
  (and (exn:fail:taskly? e) (= 4 (exn:fail:taskly-exit-code e))))
;; Use an independent process, not just two ports on one runtime.
(define (child-attempt path locks)
  (define racket (find-executable-path "racket"))
  (unless racket (error 'lease-test "racket executable not found"))
  (define program
    (format "(let* ([acquire (dynamic-require (string->path ~s) 'acquire-planning-lease!)] [release (dynamic-require (string->path ~s) 'release-planning-lease!)] [taskly? (dynamic-require (string->path ~s) 'exn:fail:taskly?)] [code (dynamic-require (string->path ~s) 'exn:fail:taskly-exit-code)]) (with-handlers ([taskly? (lambda (e) (exit (code e)))]) (release (acquire (string->path ~s) (string->path ~s))) (exit 0)))"
            (path->string lease-module) (path->string lease-module)
            (path->string errors-module) (path->string errors-module)
            (path->string path) (path->string locks)))
  (system*/exit-code racket "-e" program))
(dynamic-wind void
 (lambda ()
   (define path (build-path root "one.sqlite"))
   (define other (build-path root "two.sqlite"))
   (define alias (build-path root 'same "one.sqlite"))
   (define locks (build-path root "locks"))
   (define missing (build-path root "missing.sqlite"))
   (seed path)
   (seed other)
   (define before (file->bytes path))
   (check-exn database-error? (lambda () (acquire-planning-lease! missing locks)))
   (check-false (file-exists? missing))
   (define held (acquire-planning-lease! path locks))
   (dynamic-wind void
     (lambda ()
       (check-exn database-error? (lambda () (acquire-planning-lease! alias locks)))
       (check-equal? (child-attempt path locks) 4)
       (check-equal? (child-attempt alias locks) 4)
       (check-equal? (child-attempt other locks) 0)
       (check-equal? (file->bytes path) before))
     (lambda () (release-planning-lease! held)))
   (release-planning-lease! held)
   (check-equal? (child-attempt alias locks) 0)
   (check-equal? (child-attempt path locks) 0)
   (check-equal? (length (directory-list locks)) 2)
   (check-equal? (file->bytes path) before)
   ;; The lease must be held for the SQLite session's entire lifetime.
   (define database (build-path root "prepared.sqlite"))
   (define legacy (build-path root "legacy.sqlite"))
   (prepare-empty-v6! database)
   (close-taskly-db (create-taskly-db legacy))
   (define legacy-before (file->bytes legacy))
   (check-exn exn:fail:taskly? (lambda () (open-planning-session legacy #:lease-root locks)))
   (check-equal? (child-attempt legacy locks) 0)
   (check-equal? (file->bytes legacy) legacy-before)
   (define s (open-planning-session database #:lease-root locks))
   (dynamic-wind void
     (lambda ()
       (check-equal? (child-attempt database locks) 4)
       (check-exn database-error? (lambda () (open-planning-session database #:lease-root locks)))
       (check-true (exact-positive-integer?
                    (planning-command! s 'create-task "Under lease"
                                       (task-plan 'inbox #f #f 'none #f) #f))))
     (lambda () (close-planning-session! s)))
   (close-planning-session! s)
   (check-equal? (child-attempt database locks) 0)
   (define reopened (open-planning-session database #:lease-root locks))
   (dynamic-wind void
     (lambda ()
       (check-equal? (length (planning-state-tasks (planning-snapshot reopened "2026-12-07" #:view 'all))) 1))
     (lambda () (close-planning-session! reopened))))
 (lambda () (delete-directory/files root)))
