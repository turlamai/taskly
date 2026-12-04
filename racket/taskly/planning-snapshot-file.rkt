#lang racket/base
;; Trusted local snapshot boundary. Neither paths nor SQL are accepted
;; from the planning wire dispatcher.
(require db racket/file racket/path
         "planning-backup.rkt" "errors.rkt")
(provide candidate-write-snapshot! recover-planning-snapshot!)

(define (fail message) (raise-taskly 'database 4 message))
(define (occupied? path)
  (or (file-exists? path) (directory-exists? path) (link-exists? path)))
(define (sidecars? path)
  (for/or ([suffix '("-wal" "-shm" "-journal")])
    (occupied? (string-append (path->string path) suffix))))
(define (check-target! path)
  (when (or (occupied? path) (sidecars? path))
    (fail "Snapshot destination or journal already exists.")))
(define (with-readonly path proc)
  (define conn (sqlite3-connect #:database path #:mode 'read-only))
  (dynamic-wind void (lambda () (proc conn)) (lambda () (disconnect conn))))
(define (verify! conn)
  (unless (= 6 (query-value conn "PRAGMA user_version"))
    (fail "Snapshot requires a prepared V6 database."))
  (unless (equal? (query-list conn "PRAGMA integrity_check") '("ok"))
    (fail "SQLite snapshot integrity check failed."))
  (unless (null? (query-rows conn "PRAGMA foreign_key_check"))
    (fail "SQLite snapshot foreign key check failed."))
  (candidate-validate-live! conn))

(define (candidate-write-snapshot! conn target)
  (unless (= 6 (query-value conn "PRAGMA user_version"))
    (fail "Snapshot requires a prepared V6 database."))
  (define dest (path->complete-path target))
  (check-target! dest)
  (define parent (path-only dest))
  (unless (and parent (directory-exists? parent))
    (fail "Snapshot destination directory does not exist."))
  ;; VACUUM INTO requires no active transaction. The serialized session
  ;; owns the connection. SQLite includes committed WAL content itself.
  (define stage (make-temporary-file ".taskly-snapshot-~a" 'directory parent))
  (define staged (build-path stage "snapshot.sqlite"))
  (dynamic-wind
   void
   (lambda ()
     (query-exec conn "VACUUM INTO ?" (path->string staged))
     (with-readonly staged verify!)
     (when (sidecars? staged)
       (fail "Snapshot is not a standalone database."))
     (check-target! dest)
     ;; Never replace a file, including one created after the first check.
     (rename-file-or-directory staged dest #f)
     dest)
   (lambda () (delete-directory/files stage))))

(define (recover-planning-snapshot! source target)
  (define original (path->complete-path source))
  (unless (and (file-exists? original) (not (sidecars? original)))
    (fail "Recovery requires a standalone snapshot without journals."))
  ;; Recovery creates a fresh file; it never opens the source writable.
  (check-target! (path->complete-path target))
  (with-readonly original
    (lambda (conn)
      (verify! conn)
      (candidate-write-snapshot! conn target))))
