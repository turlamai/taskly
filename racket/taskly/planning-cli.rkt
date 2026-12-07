#lang racket/base

;; Explicit offline V6 CLI adapter. Reuse the session and DTO contracts;
;; never fall back to the V5 default, write preferences, or select a DB.
(require db json racket/path racket/string
         "errors.rkt" "planning-session.rkt" "planning-wire.rkt"
         "planning-snapshot-file.rkt")
(provide run-planning-cli)

(define methods
  '("snapshot" "search" "detail" "create" "save" "complete" "reopen"
    "focus" "create-project" "update-project" "delete-project" "reorder" "delete"))
(define (bad message) (raise-taskly 'validation 2 message))
(define (db-fail message) (raise-taskly 'database 4 message))
(define (one-arg args message)
  (unless (= (length args) 1) (bad message))
  (car args))
(define (no-args args)
  (unless (null? args) (bad "Unexpected planning arguments.")))
(define (payload text)
  (with-handlers ([exn:fail:taskly? raise]
                  [exn:fail? (lambda (_) (bad "Expected exactly one JSON object."))])
    (define in (open-input-string text))
    (define value (read-json in))
    (unless (and (hash? value) (eof-object? (read-json in)))
      (bad "Expected exactly one JSON object."))
    value))
(define (assert-offline-file path)
  (unless (file-exists? path) (db-fail "Planning database does not exist."))
  ;; This is a conservative preflight, NOT an interprocess lock.
  (for ([suffix (in-list '("-wal" "-shm" "-journal"))])
    (define sidecar (string-append (path->string path) suffix))
    (when (or (file-exists? sidecar) (directory-exists? sidecar) (link-exists? sidecar))
      (db-fail "Close the database and resolve its journals before offline planning access."))))
(define (with-planning path proc)
  (assert-offline-file path)
  (define s
    (with-handlers ([exn:fail? (lambda (e) (db-fail (exn-message e)))])
      (open-planning-session path)))
  (dynamic-wind void (lambda () (proc s)) (lambda () (close-planning-session! s))))
(define (file-op thunk status)
  (with-handlers ([exn:fail:taskly? raise]
                  [exn:fail? (lambda (e) (db-fail (exn-message e)))])
    (thunk)
    (hasheq 'status status)))
(define (execute method args path)
  (cond
    [(equal? method "init")
     (no-args args)
     (file-op (lambda () (prepare-empty-v6! path)) "prepared")]
    [(equal? method "upgrade")
     (define source (one-arg args "Upgrade requires a V5 source path."))
     (file-op (lambda () (prepare-v6-copy! source path)) "prepared")]
    [(equal? method "recover")
     (define source (one-arg args "Recover requires a V6 snapshot path."))
     (file-op (lambda () (recover-planning-snapshot! source path)) "prepared")]
    [(equal? method "export")
     (define target (one-arg args "Export requires a new destination path."))
     (file-op (lambda ()
                (with-planning path (lambda (s) (planning-export-snapshot! s target))))
              "exported")]
    [(member method methods)
     (define args-json (payload (one-arg args "Planning method requires one JSON object.")))
     (with-planning path (lambda (s) (planning-rpc/json s method args-json)))]
    [else (bad "Unknown offline planning method.")]))
(define (run-planning-cli positionals flags)
  (unless (and (pair? positionals) (andmap (lambda (k) (memq k '(db json))) (hash-keys flags)))
    (bad "Use planning help; legacy options are not accepted."))
  (define method (car positionals))
  (define args (cdr positionals))
  (cond
    [(equal? method "help")
     (no-args args)
     (displayln "Offline V6 planning (close Taskly and other writers first)")
     (displayln "planning init|upgrade|recover|export --db PATH [SOURCE_OR_DESTINATION]")
     (displayln "planning METHOD JSON_OBJECT --db PATH")
     (displayln (string-join methods ", "))
     0]
    [else
     (define raw (hash-ref flags 'db #f))
     (unless (and (string? raw) (not (string=? (string-trim raw) "")))
       (bad "Offline planning requires an explicit --db PATH."))
     (with-handlers ([exn:fail:taskly? raise]
                     [exn:fail:sql? (lambda (e) (db-fail (exn-message e)))]
                     [exn:fail? (lambda (e) (raise-taskly 'generic 1 (exn-message e)))])
       (define result (execute method args (path->complete-path raw)))
       (write-json result)
       (newline)
       0)]))
