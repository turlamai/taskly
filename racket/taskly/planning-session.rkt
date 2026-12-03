#lang racket/base
;; Candidate-only application boundary. No Glaze/Rivet dependencies.
;; The session owns the connection and serializes every request.
(require db json racket/file racket/path racket/list
         "planning.rkt" "planning-store.rkt" "planning-backup.rkt"
         "errors.rkt" "clock.rkt")
(provide open-planning-session close-planning-session!
         planning-command! planning-snapshot
         (struct-out planning-row) (struct-out planning-state))

(struct session (conn lock closed?) #:mutable)
(struct planning-row (id project title completed plan completed-on) #:transparent)
(struct planning-state (day tasks projects focus review) #:transparent)
(define (fail message) (raise-taskly 'validation 2 message))
(define (opt v) (if (sql-null? v) #f v))
(define (open-planning-session path)
  ;; No implicit creation or migration: caller explicitly prepares a
  ;; separate candidate first. Never open the active v5 database here.
  (unless (file-exists? path) (fail "Planning candidate does not exist."))
  (define conn (sqlite3-connect #:database path #:mode 'read/write))
  (with-handlers ([exn:fail? (lambda (e) (disconnect conn) (raise e))])
    (unless (= (query-value conn "PRAGMA user_version") 6)
      (fail "Planning session requires a prepared v6 candidate."))
    (query-exec conn "PRAGMA foreign_keys=ON")
    (unless (= (query-value conn "PRAGMA foreign_keys") 1)
      (fail "Foreign keys could not be enabled."))
    ;; Validate logical consistency before accepting mutations.
    (candidate-export-v2 conn)
    (session conn (make-semaphore 1) #f)))
(define (with-session s proc)
  (call-with-semaphore (session-lock s)
    (lambda ()
      (when (session-closed? s) (fail "Planning session is closed."))
      (proc (session-conn s)))))
(define (close-planning-session! s)
  (call-with-semaphore (session-lock s)
    (lambda ()
      (unless (session-closed? s)
        (disconnect (session-conn s))
        (set-session-closed?! s #t)))))
(define (snapshot conn day view project)
  (unless (civil-day? day) (fail "Invalid planning day."))
  (unless (memq view '(all inbox today upcoming anytime someday logbook project))
    (fail "Unknown planning view."))
  (when (and (eq? view 'project) (not (exact-positive-integer? project)))
    (fail "Project view requires an ID."))
  (define tasks
    (for/list ([row (in-list (query-rows conn "SELECT t.id,t.list_id,t.text,t.completed,p.completed_on FROM tasks t JOIN task_plans p ON p.task_id=t.id ORDER BY t.id"))])
      (define id (vector-ref row 0))
      (planning-row id (opt (vector-ref row 1)) (vector-ref row 2)
                    (= 1 (vector-ref row 3)) (candidate-plan conn id)
                    (opt (vector-ref row 4)))))
  (define visible
    (filter (lambda (t)
              (case view
                [(all) #t]
                [(logbook) (planning-row-completed t)]
                [(project) (equal? project (planning-row-project t))]
                [else (and (not (planning-row-completed t))
                           (plan-in-view? (planning-row-plan t) view day))]))
            tasks))
  (planning-state day visible (candidate-projects conn)
                  (candidate-focus conn day) (candidate-review conn day)))
(define (planning-snapshot s day #:view [view 'today] #:project [project #f])
  (with-session s (lambda (conn) (snapshot conn day view project))))

;; Closed command vocabulary; transport adapters must translate typed DTOs
;; into these operations. No SQL, filesystem paths or arbitrary procedure
;; invocation accepted through this dispatcher.
(define (planning-command! s command . args)
  (with-session s
    (lambda (conn)
      (case command
        [(create-task)
         (unless (= (length args) 3) (fail "Expected title, plan and project."))
         (candidate-create-task! conn (car args) (cadr args) #:project (caddr args))]
        [(set-plan) (apply candidate-set-plan! conn args)]
        [(move-task) (apply candidate-move-task! conn args)]
        [(delete-task) (apply candidate-delete-task! conn args)]
        [(complete) (apply candidate-complete! conn args)]
        [(reopen) (apply candidate-reopen! conn args)]
        [(toggle-focus) (apply candidate-toggle-focus! conn args)]
        [(create-project)
         (unless (= (length args) 2) (fail "Expected name and area."))
         (candidate-create-project! conn (car args) #:area (cadr args))]
        [(update-project)
         (unless (= (length args) 3) (fail "Expected ID, name and area."))
         (candidate-update-project! conn (car args) (cadr args) #:area (caddr args))]
        [(delete-project) (apply candidate-delete-project! conn args)]
        [(export-backup)
         (unless (null? args) (fail "Export accepts no arguments."))
         (candidate-export-v2 conn)]
        ;; Restore accepts already-confirmed data from a trusted adapter,
        ;; not an arbitrary path. UI confirmation is a separate gate.
        [(restore-backup)
         (unless (= (length args) 1) (fail "Expected confirmed backup payload."))
         (define p (car args))
         (unless (hash? p) (fail "Expected backup object."))
         (candidate-restore-v2! conn
           (if (equal? (hash-ref p 'version #f) 1) (legacy-backup->v2 p) p))]
        [else (fail "Unknown planning command.")]))))
