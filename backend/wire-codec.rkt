#lang racket/base

;; Schema-driven JSON <-> RVT1 wire codec (#141).
;;
;; rivet-schema.json stays the single source of the RPC contract: record
;; field order, optional void-encoding and list element types all come
;; from that file at load time — nothing here hardcodes a DTO shape. The
;; web side speaks camelCase JSON objects; RVT1 speaks field-ordered
;; lists with (void) for absent optionals. This module is the only place
;; the two representations meet.
;;
;; The engine itself (racket/taskly) is untouched: the adapter drives the
;; production backend module over real RVT1 frames (backend/rvt1.rkt),
;; exactly the path racket/tests/backend-wire-test.rkt exercises.

(require glaze/api      ; exn:fail:glaze:bad-param — message passes both carriers
         json
         racket/file
         racket/match
         racket/runtime-path
         racket/string
         racket/async-channel
         racket/match
         (prefix-in dto: "../racket/taskly/rivet-schema.rkt")
         (prefix-in engine: "../racket/taskly/backend.rkt"))

(provide rpc-spec
         rpc-names
         json->wire
         wire->json
         rpc/json)

(define-runtime-path schema-path "../rivet-schema.json")

(define schema
  (call-with-input-file schema-path read-json))

(define record-table
  (for/hash ([r (in-list (hash-ref schema 'records))])
    (values (hash-ref r 'name) r)))

(define rpc-table
  (for/hash ([r (in-list (hash-ref schema 'rpcs))])
    (values (hash-ref r 'name) r)))

(define (rpc-names)
  (sort (hash-keys rpc-table) string<?))

(define (rpc-spec name)
  (hash-ref rpc-table name
            (lambda () (error 'rpc/json "unknown RPC: ~a" name))))

;; ---- identifier mapping -------------------------------------------------
;; Schema names are kebab-case (list-id, show-completed); the web DTOs are
;; camelCase (listId, showCompleted). The mapping is mechanical and total.

(define (kebab->camel s)
  (define parts (string-split s "-"))
  (string-append*
   (cons (car parts)
         (for/list ([p (in-list (cdr parts))])
           (if (zero? (string-length p))
               ""
               (string-append (string-upcase (substring p 0 1))
                              (substring p 1)))))))

(define (camel->kebab s)
  (regexp-replace* #rx"([A-Z])" s
                   (lambda (m) (string-append "-" (string-downcase m)))))

(module+ test
  (require rackunit)
  (check-equal? (kebab->camel "list-id") "listId")
  (check-equal? (kebab->camel "show-completed") "showCompleted")
  (check-equal? (kebab->camel "id") "id")
  (check-equal? (camel->kebab "listId") "list-id")
  (check-equal? (camel->kebab "showCompleted") "show-completed")
  (for ([r (in-list (hash-ref schema 'rpcs))])
    (for ([a (in-list (hash-ref r 'arguments))])
      (check-equal? (camel->kebab (kebab->camel (hash-ref a 'name)))
                    (hash-ref a 'name)))))

;; ---- JSON -> wire --------------------------------------------------------

(define constructors
  (hash
   "AppInfo" dto:AppInfo
   "BackupPreview" dto:BackupPreview
   "QuickAddParse" dto:QuickAddParse
   "ReminderDecision" dto:ReminderDecision
   "Settings" dto:Settings
   "SmartCounts" dto:SmartCounts
   "Snapshot" dto:Snapshot
   "Subtask" dto:Subtask
   "Task" dto:Task
   "TodoList" dto:TodoList
   "UpdateCheck" dto:UpdateCheck
   "UpdateState" dto:UpdateState))

(define (json->wire v t)
  (match (hash-ref t 'kind)
    ["scalar"
     (match (hash-ref t 'name)
       ["Void" (void)]
       ["Any" v]
       ["Int64"
        (unless (exact-integer? v)
          (error 'rpc/json "expected integer, got: ~e" v))
        v]
       ["Bool"
        (unless (boolean? v)
          (error 'rpc/json "expected boolean, got: ~e" v))
        v]
       ["String"
        (unless (string? v)
          (error 'rpc/json "expected string, got: ~e" v))
        v]
       [other (error 'rpc/json "unsupported scalar type: ~a" other)])]
    ["optional"
     ;; Only JSON null means absent — #f and 0 are real values.
     (if (eq? v 'null)
         (void)
         (json->wire v (hash-ref t 'element)))]
    ["list"
     (unless (list? v)
       (error 'rpc/json "expected array, got: ~e" v))
     (for/list ([x (in-list v)])
       (json->wire x (hash-ref t 'element)))]
    ["record"
     (unless (hash? v)
       (error 'rpc/json "expected object for record ~a, got: ~e"
              (hash-ref t 'name) v))
     (define rec (hash-ref record-table (hash-ref t 'name)))
     (apply (hash-ref constructors (hash-ref t 'name))
            (for/list ([f (in-list (hash-ref rec 'fields))])
              (define key (string->symbol (kebab->camel (hash-ref f 'name))))
              (json->wire (hash-ref v key 'null) (hash-ref f 'type))))]
    [kind (error 'rpc/json "unsupported type kind: ~a" kind)]))

;; ---- wire -> JSON --------------------------------------------------------

(define (wire->json v t)
  (match (hash-ref t 'kind)
    ["scalar"
     (match (hash-ref t 'name)
       ["Void" 'null]
       ["Any" (if (void? v) 'null v)]
       [else (if (void? v) 'null v)])]
    ["optional"
     (if (void? v) 'null (wire->json v (hash-ref t 'element)))]
    ["list"
     (for/list ([x (in-list v)])
       (wire->json x (hash-ref t 'element)))]
    ["record"
     (define rec (hash-ref record-table (hash-ref t 'name)))
     (define fields (hash-ref rec 'fields))
     (for/hash ([f (in-list fields)])
       (define name (hash-ref f 'name))
       (values (string->symbol (kebab->camel name))
               (wire->json (dto:record-ref v (string->symbol name)) (hash-ref f 'type))))]
    [kind (error 'rpc/json "unsupported type kind: ~a" kind)]))

;; A persistent application-owned worker keeps SQLite connections and
;; updater threads outside the short-lived Glaze request custodians.
(define requests (make-async-channel))
(define worker-lock (make-semaphore 1))
(define worker (box #f))
(define (start-business-worker!)
  (call-with-semaphore
   worker-lock
   (lambda ()
     (unless (unbox worker)
       (set-box! worker
         (thread
          (lambda ()
            (let loop ()
              (match-define (list thunk reply) (async-channel-get requests))
              (with-handlers ([exn:fail? (lambda (e) (async-channel-put reply (cons 'error e)))])
                (async-channel-put reply (cons 'ok (thunk))))
              (loop)))))))))
(provide start-business-worker!)
(define (on-business-worker thunk)
  (unless (unbox worker) (error 'taskly "business worker not started"))
  (define reply (make-async-channel))
  (async-channel-put requests (list thunk reply))
  (match (async-channel-get reply)
    [(cons 'ok v) v]
    [(cons 'error e) (raise e)]))

(define handlers
  (hash
   "open_database" engine:open_database
   "create_database" engine:create_database
   "migrate_database" engine:migrate_database
   "export_backup" engine:export_backup
   "preview_backup" engine:preview_backup
   "restore_backup" engine:restore_backup
   "close_database" engine:close_database
   "load_snapshot" engine:load_snapshot
   "add_task" engine:add_task
   "update_task" engine:update_task
   "update_task_text" engine:update_task_text
   "set_completed" engine:set_completed
   "delete_task" engine:delete_task
   "search_tasks" engine:search_tasks
   "create_list" engine:create_list
   "update_list" engine:update_list
   "delete_list" engine:delete_list
   "default_database" engine:default_database
   "parse_due" engine:parse_due
   "parse_quick_add" engine:parse_quick_add
   "reminder_decisions" engine:reminder_decisions
   "acknowledge_reminder" engine:acknowledge_reminder
   "get_settings" engine:get_settings
   "set_setting" engine:set_setting
   "get_setting" engine:get_setting
   "check_updates" engine:check_updates
   "start_download" engine:start_download
   "update_state" engine:update_state
   "app_info" engine:app_info))
(define (rpc/json name args)
  (define spec (rpc-spec name))
  (define arguments
    (for/list ([a (in-list (hash-ref spec 'arguments))])
      (define key (string->symbol (kebab->camel (hash-ref a 'name))))
      (json->wire (hash-ref args key 'null) (hash-ref a 'type))))
  (on-business-worker
   (lambda ()
     (with-handlers ([exn:fail?
                      (lambda (e)
                        (raise (exn:fail:glaze:bad-param
                                (exn-message e) (current-continuation-marks))))])
       (wire->json (apply (hash-ref handlers name) arguments)
                   (hash-ref spec 'result))))))
