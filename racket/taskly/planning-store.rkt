#lang racket/base
;; Staged v6 migration on an isolated candidate connection only.
;; Never called by the v5 open path. The caller owns backup and cutover.
(require db racket/match "planning.rkt" "errors.rkt")
(provide migrate-planning-candidate! candidate-plan candidate-set-plan!)

(define (fail message) (raise-taskly 'database 4 message))
(define (nullable value) (if value value sql-null))
(define (value-or-false v) (if (sql-null? v) #f v))
(define (require-v6 conn)
  (unless (= (query-value conn "PRAGMA user_version") 6)
    (fail "Expected a staged v6 database.")))

(define (migrate-planning-candidate! conn)
  (call-with-transaction
   conn
   (lambda ()
     (define version (query-value conn "PRAGMA user_version"))
     (cond
       [(= version 6) (void)]
       [(= version 5)
        ;; Validate all legacy dates before writing anything. No guessed
        ;; dates, completion timestamps or start dates.
        (for ([row (in-list (query-rows conn "SELECT id, due_date FROM tasks"))])
          (define due (value-or-false (vector-ref row 1)))
          (when (and due (not (civil-day? due)))
            (fail (format "Invalid legacy due date on task ~a." (vector-ref row 0)))))
        (query-exec conn "CREATE TABLE task_plans (task_id INTEGER PRIMARY KEY REFERENCES tasks(id) ON DELETE CASCADE, schedule TEXT NOT NULL CHECK(schedule IN ('inbox','anytime','someday','dated')), start_date TEXT, deadline TEXT, recurrence TEXT NOT NULL CHECK(recurrence IN ('none','daily','weekly','monthly')), anchor INTEGER, completed_on TEXT, successor_id INTEGER)")
        (query-exec conn "INSERT INTO task_plans(task_id,schedule,deadline,recurrence) SELECT id,'anytime',due_date,'none' FROM tasks")
        (query-exec conn "CREATE TABLE daily_focus (day TEXT NOT NULL, slot INTEGER NOT NULL CHECK(slot BETWEEN 1 AND 3), task_id INTEGER NOT NULL REFERENCES tasks(id) ON DELETE CASCADE, PRIMARY KEY(day,slot), UNIQUE(day,task_id))")
        ;; SQLite user_version participates in the transaction. A failed
        ;; migration must leave schema and version at v5 together.
        (query-exec conn "PRAGMA user_version = 6")]
       [else (fail "Planning migration requires a v5 candidate.")]))))

(define (candidate-plan conn id)
  (require-v6 conn)
  (define row (query-maybe-row conn "SELECT schedule,start_date,deadline,recurrence,anchor FROM task_plans WHERE task_id=?" id))
  (and row
       (match row
         [(vector schedule start deadline recurrence anchor)
          (validate-plan!
           (task-plan (string->symbol schedule) (value-or-false start)
                      (value-or-false deadline) (string->symbol recurrence)
                      (value-or-false anchor)))])))

(define (candidate-set-plan! conn id plan)
  (validate-plan! plan)
  (call-with-transaction
   conn
   (lambda ()
     (require-v6 conn)
     (unless (candidate-plan conn id) (fail "Task planning record not found."))
     (query-exec conn "UPDATE task_plans SET schedule=?,start_date=?,deadline=?,recurrence=?,anchor=? WHERE task_id=?"
                 (symbol->string (task-plan-schedule plan))
                 (nullable (task-plan-start plan))
                 (nullable (task-plan-deadline plan))
                 (symbol->string (task-plan-recurrence plan))
                 (nullable (task-plan-anchor plan)) id)
     ;; Keep legacy deadline projection intact. A cleared deadline must
     ;; not retain a legacy reminder time.
     (query-exec conn "UPDATE tasks SET due_date=?, due_time=CASE WHEN ? IS NULL THEN NULL ELSE due_time END WHERE id=?"
                 (nullable (task-plan-deadline plan))
                 (nullable (task-plan-deadline plan)) id)
     plan)))
