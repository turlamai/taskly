#lang racket/base

(require db
         rackunit
         racket/date
         racket/file
         racket/path
         "../taskly/clock.rkt"
         "../taskly/config.rkt"
         "../taskly/date-parser.rkt"
         "../taskly/db.rkt"
         "../taskly/errors.rkt"
         "../taskly/model.rkt"
         "../taskly/paths.rkt"
         "../taskly/reminder.rkt"
         "../taskly/service.rkt"
         "../taskly/validation.rkt")

(define fixed-now (find-seconds 0 15 10 20 9 2026 #t))
(define temp-root (make-temporary-file "taskly-racket-test-~a" 'directory))

(dynamic-wind
 void
 (lambda ()
   (parameterize ([current-clock (lambda () fixed-now)]
                  [current-taskly-home temp-root])
     ;; Validation is shared behavior, not a UI concern.
     (check-equal? (validate-task-text! "  hello  ") "hello")
     (check-exn exn:fail:taskly? (lambda () (validate-task-text! "   ")))
     (check-exn exn:fail:taskly? (lambda () (validate-list-name! "")))

     ;; Date grammar parity with CLI-SPEC.md.
     (check-equal? (parse-date-time "2026-09-20") "2026-09-20")
     (check-false (parse-date-time "2026-02-30"))
     (check-equal? (parse-date-time "+2h") "2026-09-20 12:15:00")
     ;; Day/week/month-shaped relative expressions use civil-calendar
     ;; arithmetic so the local wall clock does not drift across DST.
     (check-equal? (parse-date-time "+1d") "2026-09-21 10:15:00")
     (check-equal? (parse-date-time "+1w") "2026-09-27 10:15:00")
     (check-equal? (parse-date-time "+1M") "2026-10-20 10:15:00")
     (check-equal? (parse-date-time "@10:30") "2026-09-20 10:30:00")
     (check-equal? (parse-date-time "@09:00") "2026-09-21 09:00:00")
     (check-equal? (parse-date-time "@10:30 tomorrow") "2026-09-21 10:30:00")
     (check-equal? (parse-date-time "@10:30 mon") "2026-09-21 10:30:00")
     ;; The CLI contract accepts mixed-case meridiems. Quick add also
     ;; recognizes mixed-case day modifiers; the shared parser must agree.
     (check-equal? (parse-date-time "@10:30AM") "2026-09-20 10:30:00")
     (check-equal? (parse-date-time "@12Am") "2026-09-21 00:00:00")
     (check-equal? (parse-date-time "@12PM") "2026-09-20 12:00:00")
     (check-equal? (parse-date-time "@8pM ToMoRrOw") "2026-09-21 20:00:00")
     (check-equal? (parse-date-time "@10:30AM MON") "2026-09-21 10:30:00")
     (check-false (parse-date-time "@10:60AM"))
     (define-values (mixed-date mixed-time) (parse-due-expression "@8PM TMW"))
     (check-equal? mixed-date "2026-09-21")
     (check-equal? mixed-time "20:00")
     (define-values (mixed-text mixed-command)
       (extract-quick-add-command "buy milk @8PM TMW"))
     (check-equal? mixed-text "buy milk")
     (check-equal? mixed-command "@8PM TMW")
     (check-equal? (parse-date-time mixed-command) "2026-09-21 20:00:00")
     (define-values (today-date today-time) (parse-due-expression "today"))
     (check-equal? today-date "2026-09-20")
     (check-false today-time)
     (define-values (tonight-date tonight-time) (parse-due-expression "tonight"))
     (check-equal? tonight-date "2026-09-20")
     (check-equal? tonight-time "20:00")

     ;; Quick-add extraction: one grammar behind parse_quick_add for all hosts.
     (define-values (qa-text qa-command) (extract-quick-add-command "买牛奶 @10am"))
     (check-equal? qa-text "买牛奶")
     (check-equal? qa-command "@10am")
     (define-values (qa-2-text qa-2-command) (extract-quick-add-command "买菜 +1d"))
     (check-equal? qa-2-text "买菜")
     (check-equal? qa-2-command "+1d")
     (define-values (qa-3-text qa-3-command) (extract-quick-add-command "no command"))
     (check-equal? qa-3-text "no command")
     (check-false qa-3-command)

     ;; Config and path resolution are now one implementation for all hosts.
     (define config (make-hash))
     (hash-set! config "language" "en")
     (hash-set! config "last-selected-list-id" "7")
     (hash-set! config "last-db-path" (path->string (build-path temp-root "custom.db")))
     (write-config! config)
     (define loaded-config (read-config))
     (check-equal? (config-language loaded-config) "en")
     (check-equal? (config-last-selected-list-id loaded-config) 7)
     (check-equal? (resolve-database-path #f loaded-config)
                   (path->complete-path (build-path temp-root "custom.db")))

     ;; SQLite v5 and the product editing slice.
     (define db-path (build-path temp-root "slice.db"))
     (define service (open-taskly-service db-path))
     (define db (taskly-service-db service))
     (check-equal? (query-value (taskly-db-connection db) "PRAGMA user_version") 5)
     (define initial-lists (service-lists service))
     (check-equal? (length initial-lists) 1)
     (define default-list (car initial-lists))
     (check-equal? (todo-list-name default-list) default-list-name)
     (check-equal? (todo-list-color default-list) default-list-color)

     (define created (service-add-task! service "  first task  " #:due-date "2026-09-20"))
     (check-equal? (task-item-text created) "first task")
     (check-equal? (service-counts service) '(1 1 1 0))
     (check-equal? (length (service-tasks service #:view 'today)) 1)

     (define edited (service-update-task-text! service (task-item-id created) "renamed"))
     (check-equal? (task-item-text edited) "renamed")
     (define completed (service-set-completed! service (task-item-id created) #t))
     (check-true (task-item-completed completed))
     (check-equal? (service-counts service) '(0 0 0 1))
     (check-equal? (length (service-tasks service #:view 'today #:show-completed #t)) 1)

     (define personal (service-add-list! service "Personal" #:icon "🏠"))
     (define renamed-list
       (service-update-list!
        service
        (struct-copy todo-list personal [name "Home"] [icon #f] [color #f])))
     (check-equal? (todo-list-name renamed-list) "Home")
     (check-false (todo-list-icon renamed-list))
     (check-false (todo-list-color renamed-list))

     (define second (service-add-task! service "home" #:list-id (todo-list-id renamed-list)))
     (define moved
       (service-update-task!
        service
        (struct-copy task-item second
                     [list-id (todo-list-id default-list)]
                     [text "moved home"]
                     [due-date "2026-09-21"]
                     [due-time "09:30"]
                     [completed #t]
                     [notes "note"])))
     (check-equal? (task-item-list-id moved) (todo-list-id default-list))
     (check-equal? (task-item-text moved) "moved home")
     (check-equal? (task-item-due-date moved) "2026-09-21")
     (check-equal? (task-item-due-time moved) "09:30")
     (check-equal? (task-item-notes moved) "note")
     (check-true (task-item-completed moved))
     (check-equal? (task-item-created-at moved) (task-item-created-at second))

     ;; v5 detail fields: validated on write and round-tripped through the
     ;; JSON columns (trimmed, persisted, re-read).
     (define detailed
       (service-update-task!
        service
        (struct-copy task-item moved
                     [priority 3]
                     [tags (list " family ")]
                     [subtasks (list (subtask " buy milk " #f)
                                     (subtask "call back" #t))]
                     [url "https://example.com/moved"])))
     (check-equal? (task-item-priority detailed) 3)
     (check-equal? (task-item-tags detailed) (list "family"))
     (check-equal? (task-item-subtasks detailed)
                   (list (subtask "buy milk" #f) (subtask "call back" #t)))
     (check-equal? (task-item-url detailed) "https://example.com/moved")
     (define re-read (service-task service (task-item-id moved)))
     (check-equal? (task-item-priority re-read) 3)
     (check-equal? (task-item-tags re-read) (list "family"))
     (check-equal? (task-item-subtasks re-read)
                   (list (subtask "buy milk" #f) (subtask "call back" #t)))
     (check-equal? (task-item-url re-read) "https://example.com/moved")
     (check-exn exn:fail:taskly?
                (lambda ()
                  (service-update-task!
                   service
                   (struct-copy task-item moved [priority 9]))))
     (check-exn exn:fail:taskly?
                (lambda ()
                  (service-update-task!
                   service
                   (struct-copy task-item moved [tags (list "")]))))

     ;; Deleting a list still cascades tasks that remain in it.
     (define doomed (service-add-task! service "delete me" #:list-id (todo-list-id renamed-list)))
     (check-true (service-delete-list! service (todo-list-id renamed-list)))
     (check-false (service-task service (task-item-id doomed)))
     (check-not-false (service-task service (task-item-id moved)))

     (close-taskly-service service)

     ;; Reminder eligibility, startup summarization and session de-duplication
     ;; belong to the shared service. Native hosts only acknowledge their OS
     ;; handoff; the clock/calendar is explicit here for midnight/DST-safe
     ;; deterministic fixtures.
     (define reminder-path (build-path temp-root "reminders.db"))
     (define reminder-service (open-taskly-service reminder-path))
     (for ([i (in-range 4)])
       (service-add-task! reminder-service (format "overdue ~a" i)
                          #:due-date "2026-09-19" #:due-time "23:59"))
     (service-add-task! reminder-service "future"
                        #:due-date "2026-09-21" #:due-time "00:00")
     (define done-due
       (service-add-task! reminder-service "already done"
                          #:due-date "2026-09-19"))
     (service-set-completed! reminder-service (task-item-id done-due) #t)
     (define startup-decisions
       (service-reminder-decisions!
        reminder-service #t #:now-date "2026-09-20" #:now-time "00:00"))
     (check-equal? (length startup-decisions) 1)
     (define summary (car startup-decisions))
     (check-equal? (reminder-decision-kind summary) "summary")
     (check-equal? (reminder-decision-count summary) 4)
     (check-false (reminder-decision-task summary))
     (check-equal? (service-reminder-decision-phase
                    reminder-service (reminder-decision-token summary))
                   "emitted")
     (check-true (service-acknowledge-reminder!
                  reminder-service (reminder-decision-token summary)
                  "attempted"))
     (check-true (service-acknowledge-reminder!
                  reminder-service (reminder-decision-token summary)
                  "delivered"))
     ;; Repeated wakeups cannot duplicate a decision, even after delivery.
     (check-equal?
      (service-reminder-decisions!
       reminder-service #f #:now-date "2026-09-20" #:now-time "00:01")
      '())

     ;; A task becoming due later is emitted once. A failed native handoff is
     ;; terminal for this session and does not create a retry duplicate.
     (define later
       (service-add-task! reminder-service "later"
                          #:due-date "2026-09-20" #:due-time "00:02"))
     (check-equal?
      (service-reminder-decisions!
       reminder-service #f #:now-date "2026-09-20" #:now-time "00:01")
      '())
     (define later-decisions
       (service-reminder-decisions!
        reminder-service #f #:now-date "2026-09-20" #:now-time "00:02"))
     (check-equal? (length later-decisions) 1)
     (check-equal? (task-item-id
                    (reminder-decision-task (car later-decisions)))
                   (task-item-id later))
     (check-true (service-acknowledge-reminder!
                  reminder-service
                  (reminder-decision-token (car later-decisions))
                  "attempted"))
     (check-true (service-acknowledge-reminder!
                  reminder-service
                  (reminder-decision-token (car later-decisions))
                  "failed"))
     (check-equal?
      (service-reminder-decisions!
       reminder-service #f #:now-date "2026-09-20" #:now-time "00:03")
      '())

     ;; Reopening the database starts a new logical session. An outstanding
     ;; token from the old service cannot acknowledge the new one.
     (define stale-token (reminder-decision-token summary))
     (close-taskly-service reminder-service)
     (define reopened (open-taskly-service reminder-path))
     (check-false
      (service-acknowledge-reminder! reopened stale-token "attempted"))
     (check-not-false
      (service-reminder-decisions!
       reopened #t #:now-date "2026-09-20" #:now-time "00:03"))
     (close-taskly-service reopened)

     ;; ---- database lifecycle primitives (PRODUCT-SPEC §2a) ----------------

     ;; Exclusive create refuses an existing target before writing anything.
     (define lifecycle-dir (build-path temp-root "lifecycle"))
     (define lifecycle-path (build-path lifecycle-dir "taskly.sqlite"))
     (define lifecycle-db (create-taskly-db lifecycle-path))
     (check-true (file-exists? lifecycle-path))
     (check-exn exn:fail:taskly?
                (lambda () (create-taskly-db lifecycle-path)))
     (check-exn
      exn:fail:taskly?
      (lambda ()
        (validate-database-name! "bad/name"))
      "invalid filename characters are rejected")

     ;; The identity probe accepts Taskly databases and refuses everything
     ;; else — relocate must never adopt a foreign file.
     (check-true (taskly-database-file? lifecycle-path))
     (check-false (taskly-database-file? (build-path temp-root "absent.db")))
     (define foreign-path (build-path temp-root "foreign.db"))
     (call-with-output-file foreign-path (lambda (out) (displayln "not sqlite" out)))
     (check-false (taskly-database-file? foreign-path))

     ;; Copy-migrate is all-or-nothing: success switches the file with every
     ;; row preserved; failure leaves source and target untouched.
     (for ([i (in-range 3)])
       (db-add-task! lifecycle-db
                     (task-item 0 (todo-list-id (car (db-lists lifecycle-db)))
                                (format "task ~a" i) #f #f #f
                                (local-timestamp) #f #f 0 (list) (list) #f)))
     (define migrate-dir (build-path temp-root "lifecycle-moved"))
     (migrate-database-file! lifecycle-db
                             (build-path migrate-dir "taskly.sqlite"))
     (check-true (file-exists? (build-path migrate-dir "taskly.sqlite")))
     (check-true (file-exists? lifecycle-path) "the source file stays in place")
     (check-equal? (db-count-incomplete lifecycle-db) 3)
     (check-exn exn:fail:taskly?
                (lambda ()
                  (migrate-database-file! lifecycle-db
                                          (build-path migrate-dir "taskly.sqlite")))
                "an occupied target is rejected")
     (define unwritable-target
       (build-path (build-path migrate-dir "taskly.sqlite" "not-a-dir") "x.db"))
     (check-exn exn:fail:taskly?
                (lambda ()
                  (migrate-database-file! lifecycle-db unwritable-target))
                "a failing copy leaves the source untouched")
     (check-false (file-exists? unwritable-target))

     ;; Backup restore replaces lists + tasks in one transaction and re-maps
     ;; list references (DATA-FORMAT §9).
     (define source-lists (db-lists lifecycle-db))
     (db-restore-backup!
      lifecycle-db
      (list (list "Restored" "⭐" -16745729) (list "Second" #f #f))
      (list (task-item 0 0 "restored one" "2026-09-20" #f #f
                       (local-timestamp) "notes" #f 2 (list "tag") (list) #f)
            (task-item 0 1 "restored two" #f #f #t
                       (local-timestamp) #f #f 0 (list)
                       (list (subtask "step" #f)) #f)))
     (define restored-lists (db-lists lifecycle-db))
     (check-equal? (length restored-lists) 2)
     (check-equal? (todo-list-name (car restored-lists)) "Restored")
     (check-equal? (db-count-incomplete lifecycle-db) 1)
     (check-equal? (db-count-completed lifecycle-db) 1)
     (define restored-two
       (for/or ([t (in-list (db-tasks lifecycle-db #:show-completed #t))])
         (and (string=? (task-item-text t) "restored two") t)))
     (check-not-false restored-two)
     (check-equal?
      (todo-list-name
       (db-list-by-id lifecycle-db (task-item-list-id restored-two)))
      "Second"
      "task list references are re-mapped to the reassigned ids")
     (close-taskly-db lifecycle-db)))
 (lambda ()
   (delete-directory/files temp-root)))
