(define-module (burl tasks-worker)
  #:use-module (json)
  #:use-module (rnrs bytevectors)
  #:use-module (ice-9 binary-ports)
  #:use-module (ice-9 match)
  #:use-module (srfi srfi-1)
  #:use-module (srfi srfi-9)
  #:use-module (srfi srfi-13)
  #:export (task-state-file make-tasks-observer tasks-observer-poll!
            normalize-snapshot tasks-envelope run-tasks-worker))

;; Hub worker for the `tasks` service: publishes the Emacs task snapshot, a
;; JSON file, as `{version, service, status, observed_at_ms, state, error}`
;; lines on standard output, one per change and one every heartbeat.

(define heartbeat-ms 5000)
(define poll-ms 1000)
(define max-bytes 1048576)
(define max-tasks 4096)
(define max-tags 128)

(define (task-state-file)
  (let ((cache (getenv "XDG_CACHE_HOME")) (home (getenv "HOME")))
    (cond ((and cache (string-prefix? "/" cache)) (string-append cache "/sn-tasks-state.json"))
          (home (string-append home "/.cache/sn-tasks-state.json"))
          (else (error "HOME is missing")))))

(define (fail message . args) (throw 'invalid-snapshot (apply format #f message args)))

(define (finite-number? v) (and (real? v) (not (nan? v)) (not (inf? v))))
(define (count? v) (and (exact-integer? v) (>= v 0)))

(define (text field-name value limit)
  (unless (string? value) (fail "Task snapshot ~a is not text" field-name))
  (unless (<= (bytevector-length (string->utf8 value)) limit)
    (fail "Task snapshot ~a is too long" field-name))
  value)

(define (flag field-name value)
  (unless (boolean? value) (fail "Task snapshot ~a is not a boolean" field-name))
  value)

(define (count field-name value)
  (unless (count? value) (fail "Task snapshot ~a is not a count" field-name))
  value)

(define (required object key what)
  (let ((entry (and (list? object) (assoc key object))))
    (unless entry (fail "Task snapshot is missing ~a.~a" what key))
    (cdr entry)))

;; Validates a parsed snapshot and returns it with only the fields consumers
;; read, in the shape the service has always published.
(define (normalize-snapshot document)
  (unless (list? document) (fail "Task snapshot is not an object"))
  (let* ((generated (required document "generated_at" "snapshot"))
         (pomodoro (required document "pomodoro" "snapshot"))
         (prefs (required document "prefs" "snapshot"))
         (counts (required document "counts" "snapshot"))
         (tasks (required document "tasks" "snapshot"))
         (percent (required pomodoro "percent" "pomodoro")))
    (unless (and (finite-number? generated) (>= generated 0))
      (fail "Invalid task snapshot timestamp"))
    (unless (and (finite-number? percent) (<= 0 percent 100))
      (fail "Invalid pomodoro percentage"))
    (unless (vector? tasks) (fail "Task snapshot tasks is not a list"))
    (when (> (vector-length tasks) max-tasks) (fail "Task snapshot has too many tasks"))
    (let ((total (count "counts.total" (required counts "total" "counts")))
          (visible (count "counts.visible" (required counts "visible" "counts"))))
      (when (> visible total) (fail "Visible task count exceeds total"))
      `(("generated_at" . ,generated)
        ("filter" . ,(text "filter" (required document "filter" "snapshot") 128))
        ("pomodoro"
         . (("enabled" . ,(flag "pomodoro.enabled" (required pomodoro "enabled" "pomodoro")))
            ("on-break" . ,(flag "pomodoro.on-break" (required pomodoro "on-break" "pomodoro")))
            ("clocked-in" . ,(flag "pomodoro.clocked-in" (required pomodoro "clocked-in" "pomodoro")))
            ("percent" . ,percent)
            ("time" . ,(text "pomodoro.time" (required pomodoro "time" "pomodoro") 32))
            ("remaining-seconds"
             . ,(count "pomodoro.remaining-seconds" (required pomodoro "remaining-seconds" "pomodoro")))
            ("total-seconds"
             . ,(count "pomodoro.total-seconds" (required pomodoro "total-seconds" "pomodoro")))
            ("task" . ,(text "pomodoro.task" (required pomodoro "task" "pomodoro") 4096))
            ("summary" . ,(text "pomodoro.summary" (required pomodoro "summary" "pomodoro") 4096))
            ("keystrokes" . ,(count "pomodoro.keystrokes" (required pomodoro "keystrokes" "pomodoro")))
            ("keystrokes-target"
             . ,(count "pomodoro.keystrokes-target"
                       (required pomodoro "keystrokes-target" "pomodoro")))))
        ("prefs"
         . (("pomodoro-on-clock-in"
             . ,(flag "prefs.pomodoro-on-clock-in" (required prefs "pomodoro-on-clock-in" "prefs")))
            ("clock-in-reminders"
             . ,(flag "prefs.clock-in-reminders" (required prefs "clock-in-reminders" "prefs")))))
        ("counts" . (("total" . ,total) ("visible" . ,visible)))
        ("tasks" . ,(list->vector (map normalize-task (vector->list tasks))))))))

(define (normalize-task task)
  (let ((tags (required task "tags" "task")))
    (unless (and (vector? tags) (<= (vector-length tags) max-tags))
      (fail "Task has too many tags"))
    `(("title" . ,(text "task title" (required task "title" "task") 1024))
      ("state" . ,(text "task state" (required task "state" "task") 64))
      ("project" . ,(text "project title" (required task "project" "task") 1024))
      ("projectKey" . ,(text "project key" (required task "projectKey" "task") 1024))
      ("projectHeading" . ,(flag "task projectHeading" (let ((entry (assoc "projectHeading" task)))
                                                         (and entry (cdr entry)))))
      ("tags" . ,(list->vector
                  (map (lambda (tag) (text "task tag" tag 256)) (vector->list tags)))))))

;; The service envelope: STATE and no error, or no state and ERROR-TEXT.
(define (tasks-envelope observed-at-ms state error-text)
  `(("version" . 1) ("service" . "burl-tasks")
    ("status" . ,(if state "available" "unavailable"))
    ("observed_at_ms" . ,observed-at-ms)
    ("state" . ,(or state 'null))
    ("error" . ,(if state 'null error-text))))

(define (bounded-error message)
  (if (<= (bytevector-length (string->utf8 message)) 512)
      message
      (let loop ((length (min 509 (string-length message))))
        (let ((head (substring message 0 length)))
          (if (<= (bytevector-length (string->utf8 head)) 509)
              (string-append head "…")
              (loop (- length 1)))))))

;; Reads at most max-bytes of a regular file; returns the text or raises
;; invalid-snapshot.
(define (read-state-file path)
  (let ((info (catch 'system-error
                (lambda () (stat path))
                (lambda (key . args)
                  (fail "Open task state file ~a: ~a" path (strerror (system-error-errno (cons key args))))))))
    (unless (eq? 'regular (stat:type info)) (fail "Task state path is not a regular file"))
    (when (> (stat:size info) max-bytes) (fail "Task state file exceeds 1 MiB"))
    (let ((bytes (call-with-input-file path get-bytevector-all #:binary #t)))
      (when (or (eof-object? bytes) (> (bytevector-length bytes) max-bytes))
        (fail "Task state file exceeds 1 MiB"))
      (or (false-if-exception (utf8->string bytes)) (fail "Task state file is not UTF-8")))))

(define-record-type <tasks-observer>
  (%make-tasks-observer path last-text last-failure last-emit)
  tasks-observer?
  (path observer-path)
  (last-text observer-text set-observer-text!)
  (last-failure observer-failure set-observer-failure!)
  (last-emit observer-emit set-observer-emit!))

(define (make-tasks-observer path) (%make-tasks-observer path #f #f #f))

;; Returns the envelope to publish now, or #f when nothing changed and the
;; heartbeat is not due. NOW-MS is a monotonic clock, EPOCH-MS the wall clock
;; stamped into the envelope.
(define (tasks-observer-poll! observer now-ms epoch-ms)
  (let ((outcome (catch 'invalid-snapshot
                   (lambda ()
                     (let* ((text (read-state-file (observer-path observer)))
                            (state (normalize-snapshot
                                    (catch #t (lambda () (json-string->scm text))
                                      (lambda _ (fail "Parse task state JSON"))))))
                       (list 'ok text state)))
                   (lambda (key message) (list 'error message)))))
    (let ((due? (or (not (observer-emit observer))
                    (>= (- now-ms (observer-emit observer)) heartbeat-ms))))
      (match outcome
        (('ok text state)
         (let ((changed? (or (not (equal? text (observer-text observer))) (observer-failure observer))))
           (set-observer-text! observer text)
           (set-observer-failure! observer #f)
           (and (or changed? due?)
                (begin (set-observer-emit! observer now-ms)
                       (tasks-envelope epoch-ms state #f)))))
        (('error message)
         (let* ((failure (bounded-error message))
                (changed? (or (not (equal? failure (observer-failure observer))) (observer-text observer))))
           (set-observer-text! observer #f)
           (set-observer-failure! observer failure)
           (and (or changed? due?)
                (begin (set-observer-emit! observer now-ms)
                       (tasks-envelope epoch-ms #f failure)))))))))

(define (monotonic-ms) (quotient (* 1000 (get-internal-real-time)) internal-time-units-per-second))
(define (epoch-ms) (let ((t (gettimeofday))) (+ (* 1000 (car t)) (quotient (cdr t) 1000))))

(define (stdin-closed? timeout-ms)
  (let ((ready (car (select (list (current-input-port)) '() '()
                            (quotient timeout-ms 1000) (* 1000 (remainder timeout-ms 1000))))))
    (and (pair? ready) (eof-object? (peek-char (current-input-port))))))

;; Publishes until standard input closes.
(define* (run-tasks-worker #:optional (path (task-state-file)))
  (let ((observer (make-tasks-observer path)) (out (current-output-port)))
    (setvbuf out 'line)
    (sigaction SIGPIPE SIG_DFL)
    (let loop ()
      (let ((envelope (tasks-observer-poll! observer (monotonic-ms) (epoch-ms))))
        (when envelope
          (display (scm->json-string envelope) out)
          (newline out)
          (force-output out)))
      (unless (stdin-closed? poll-ms) (loop)))))

(when (string-suffix? "burl/tasks-worker.scm" (car (command-line)))
  (match (cdr (command-line))
    (() (run-tasks-worker))
    (("--state" file) (run-tasks-worker file))
    (_ (format (current-error-port) "Usage: tasks-worker [--state FILE]\n") (exit 2))))
