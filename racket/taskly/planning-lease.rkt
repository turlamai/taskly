#lang racket/base
;; Candidate only. One shared private local lock root is required.
;; Never lock SQLite itself: Windows may enforce mandatory file locks.
(require racket/file racket/path "errors.rkt")
(provide acquire-planning-lease! release-planning-lease!)
(struct lease (port) #:transparent)
(define (fail message) (raise-taskly 'database 4 message))
(define (acquire-planning-lease! path lock-root)
  (with-handlers ([exn:fail:taskly? raise]
                  [exn:fail? (lambda (_) (fail "Planning database lease is unavailable."))])
    (unless (file-exists? path) (fail "Planning database does not exist."))
    (define identity (file-or-directory-identity path))
    (define root (path->complete-path lock-root))
    (when (link-exists? root) (fail "Invalid planning lease directory."))
    (make-directory* root)
    (define marker (build-path root (format "~a.lock" identity)))
    (when (or (link-exists? marker) (directory-exists? marker))
      (fail "Invalid planning lease marker."))
    ;; Append never truncates an existing marker, even under contention.
    ;; Retain markers forever: unlinking an in-use file can split ownership.
    (define port (open-output-file marker #:exists 'append))
    (with-handlers ([exn:fail? (lambda (e) (close-output-port port) (raise e))])
      (unless (port-try-file-lock? port 'exclusive)
        (fail "Planning database is in use by another participant."))
      (unless (and (file-exists? path)
                   (equal? identity (file-or-directory-identity path)))
        (fail "Planning database changed during lease acquisition."))
      (lease port))))
(define (release-planning-lease! held)
  ;; Closing the port also releases the OS lock. Idempotent.
  (unless (port-closed? (lease-port held))
    (close-output-port (lease-port held))))
