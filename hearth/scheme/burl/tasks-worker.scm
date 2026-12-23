(define-module (burl tasks-worker)
  #:use-module (json)
  #:use-module (rnrs bytevectors)
  #:use-module (ice-9 binary-ports)
  #:use-module (ice-9 match)
  #:use-module (srfi srfi-1)
  #:use-module (srfi srfi-9)
  #:use-module (srfi srfi-13)
  #:export (task-state-file make-tasks-observer tasks-observer-poll!
            normalize-snapshot tasks-envelope parse-action-line action-command action-result
            tasks-action-line tasks-worker-spec run-tasks-worker))

;; Hub worker for the `burl-tasks` service: publishes the Emacs task snapshot, a
;; JSON file, as `{version, service, status, observed_at_ms, state, error}`
;; lines, and runs the fixed Emacs task calls its clients name. Panels run their
;; own copy, having no hub client.

(define heartbeat-ms 5000)
(define poll-ms 1000)
(define max-bytes 1048576)
(define max-tasks 4096)
(define max-tags 128)
(define max-output 262144)
(define max-line 16384)
(define max-jobs 8)
(define max-report-rows 200)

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
    `(("id" . ,(let ((entry (assoc "id" task)))
                 (if (and entry (string? (cdr entry))) (text "task id" (cdr entry) 1024) "")))
      ("title" . ,(text "task title" (required task "title" "task") 1024))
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
  (%make-tasks-observer path last-text last-failure last-emit state)
  tasks-observer?
  (path observer-path)
  (last-text observer-text set-observer-text!)
  (last-failure observer-failure set-observer-failure!)
  (last-emit observer-emit set-observer-emit!)
  (state observer-state set-observer-state!))

(define (make-tasks-observer path) (%make-tasks-observer path #f #f #f #f))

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
           (set-observer-state! observer state)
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

;;; Actions

(define (field object key)
  (and (list? object) (let ((entry (assoc key object))) (and entry (cdr entry)))))

(define (lisp-string value)
  (string-append
   "\""
   (string-concatenate
    (map (lambda (c)
           (case c ((#\\) "\\\\") ((#\") "\\\"") (else (string c))))
         (string->list value)))
   "\""))

(define (plain-text? value limit)
  (and (string? value)
       (not (string-null? value))
       (<= (bytevector-length (string->utf8 value)) limit)
       (not (string-index value (lambda (c) (char<? c #\space))))))

(define closed-states '("DONE" "HOLD" "DELEGATED" "CANCELLED"))

(define simple-actions
  '(("clock-out" . "(sn-tasks/clock-out)")
    ("end-break" . "(sn-tasks/end-break)")
    ("start-break" . "(sn-tasks/start-break)")
    ("stop-pomodoro" . "(sn-tasks/stop-pomodoro)")
    ("toggle-clock-in-reminders" . "(sn-tasks/toggle-clock-in-reminders)")
    ("toggle-pomodoro-on-clock-in" . "(sn-tasks/toggle-pomodoro-on-clock-in)")
    ("refresh" . "(progn (setq sn-tasks--last-state-json nil) (sn-tasks/write-state))")))

(define (emacs sexp timeout-ms) (list (list "emacsclient" "-e" sexp) timeout-ms))

;; (ARGV TIMEOUT-MS) for REQUEST against the last observed STATE, or an error
;; string. Only the expressions built here ever reach Emacs.
(define (action-command state request enabled?)
  (let ((action (field request "action")))
    (cond
     ((not enabled?) "Emacs task integration is unavailable.")
     ((and (string? action) (assoc-ref simple-actions action))
      => (lambda (sexp) (emacs sexp 5000)))
     ((equal? action "clock-in")
      (let* ((id (field request "id"))
             (tasks (field state "tasks"))
             (task (and (plain-text? id 1024) (vector? tasks)
                        (find (lambda (task) (equal? id (field task "id"))) (vector->list tasks)))))
        (cond ((not task) "Task is not in the current list")
              ((member (field task "state") closed-states) "Task cannot be clocked into")
              (else (emacs (format #f "(if (sn-tasks/clock-in-by-id ~a) (progn (sn-tasks/write-state) t) (error \"Task was not found\"))"
                                   (lisp-string id))
                           30000)))))
     ((equal? action "set-filter")
      (let ((filter (field request "filter")))
        (if (member filter '("@work" "@personal"))
            (emacs (format #f "(sn-tasks/set-filter ~a)" (lisp-string filter)) 5000)
            "Unknown filter")))
     ((equal? action "add-task")
      (let ((title (field request "title")))
        (if (and (plain-text? title 512) (not (string-null? (string-trim-both title))))
            (emacs (format #f "(sn-tasks/add-task \"\" ~a)" (lisp-string (string-trim-both title))) 5000)
            "Task title is empty or too long")))
     ((equal? action "report")
      (emacs "(sn-worklog/report-json \"today\")" 10000))
     (else "Unknown action"))))

;; emacsclient prints a Lisp string literal.
(define (unquote-lisp raw)
  (let* ((s (string-trim-both raw))
         (s (if (and (> (string-length s) 1) (string-prefix? "\"" s) (string-suffix? "\"" s))
                (substring s 1 (- (string-length s) 1))
                s)))
    (let loop ((chars (string->list s)) (out '()))
      (cond ((null? chars) (list->string (reverse! out)))
            ((and (char=? (car chars) #\\) (pair? (cdr chars)))
             (let ((c (cadr chars)))
               (loop (cddr chars)
                     (cons (case c ((#\n) #\newline) ((#\t) #\tab) ((#\r) #\return) (else c)) out))))
            (else (loop (cdr chars) (cons (car chars) out)))))))

(define (short value)
  (if (and (string? value) (> (string-length value) 200))
      (string-append (substring value 0 199) "…")
      value))

(define (report-rows output)
  (let* ((document (false-if-exception (json-string->scm (unquote-lisp output))))
         (rows (field document "rows")))
    (and (vector? rows)
         (list->vector
          (take-at-most
           (filter-map
            (lambda (row)
              (let ((day (field row "day")) (tag (field row "tag")) (project (field row "project"))
                    (title (field row "title")) (seconds (field row "seconds")))
                (and (every string? (list day tag project title)) (real? seconds) (>= seconds 0)
                     `(("day" . ,(short day)) ("tag" . ,(short tag)) ("project" . ,(short project))
                       ("title" . ,(short title)) ("seconds" . ,seconds)))))
            (vector->list rows))
           max-report-rows)))))

(define (take-at-most items n) (if (> (length items) n) (take items n) items))

(define (first-line output)
  (let ((line (string-trim-both (car (string-split (string-trim output) #\newline)))))
    (if (> (string-length line) 200) (substring line 0 200) line)))

;; The result fields for ACTION given the exit STATUS (an integer, `timeout, or
;; #f when the program did not start) and its OUTPUT.
(define (action-result action status output)
  (define (failed message) `(("status" . "failed") ("error" . ,message)))
  (define applied '(("status" . "applied") ("error" . null)))
  (cond
   ((eq? status 'timeout)
    (failed (if (equal? action "clock-in")
                "Emacs did not finish clocking in. Check Emacs for a pending prompt."
                "Emacs did not answer in time")))
   ((not status) (failed "emacsclient is not installed"))
   ((equal? action "clock-in")
    (if (and (eqv? status 0) (equal? (string-trim-both output) "t"))
        applied
        (failed (let ((line (first-line output)))
                  (if (or (string-null? line) (eqv? status 0))
                      "Emacs could not clock into the task."
                      line)))))
   ((equal? action "report")
    (let ((rows (and (eqv? status 0) (report-rows output))))
      (cond (rows (append applied `(("rows" . ,rows))))
            ((eqv? status 0) (failed "Invalid report data"))
            (else (failed "Emacs report request failed")))))
   ((eqv? status 0) applied)
   (else (failed (let ((line (first-line output)))
                   (if (string-null? line) "Emacs rejected the request" line))))))

;; The stdin line a panel sends to its own copy, shaped like the hub's.
(define (tasks-action-line id request)
  `((type . "action") (request_id . ,id) (request . ,request)))

;; (ID . REQUEST) for an action line, or #f when there is no id to answer.
(define (parse-action-line line)
  (let* ((message (false-if-exception (json-string->scm line)))
         (id (field message "request_id")))
    (and (equal? (field message "type") "action")
         (plain-text? id 128)
         (cons id (field message "request")))))

(define (tasks-worker-spec name)
  (let* ((source (or (%search-load-path "burl/tasks-worker.scm")
                     (error "burl/tasks-worker.scm is not on the load path")))
         (root (dirname (dirname (dirname source)))))
    `((name . ,name) (program . ,(string-append root "/libexec/tasks-worker"))
      (arguments . #()))))

;;; Run loop

(define-record-type <job>
  (make-job pid port chunks size deadline done)
  job?
  (pid job-pid)
  (port job-port set-job-port!)
  (chunks job-chunks set-job-chunks!)
  (size job-size set-job-size!)
  (deadline job-deadline)
  (done job-done))

(define (monotonic-ms) (quotient (* 1000 (get-internal-real-time)) internal-time-units-per-second))
(define (epoch-ms) (let ((t (gettimeofday))) (+ (* 1000 (car t)) (quotient (cdr t) 1000))))

(define (start-job argv timeout-ms done)
  (let* ((ends (pipe))
         (null (open-file "/dev/null" "r"))
         (pid (catch 'system-error
                (lambda ()
                  (spawn (car argv) argv #:input null #:output (cdr ends) #:error (cdr ends)))
                (lambda _ #f))))
    (close-port (cdr ends))
    (close-port null)
    (cond (pid (setvbuf (car ends) 'block 65536)
               (make-job pid (car ends) '() 0 (+ (monotonic-ms) timeout-ms) done))
          (else (close-port (car ends)) (done #f "") #f))))

(define (job-output job)
  (let ((all (make-bytevector (job-size job))))
    (fold (lambda (chunk offset)
            (bytevector-copy! chunk 0 all offset (bytevector-length chunk))
            (+ offset (bytevector-length chunk)))
          0 (reverse (job-chunks job)))
    (or (false-if-exception (utf8->string all)) "")))

(define (close-job-port! job)
  (when (job-port job)
    (close-port (job-port job))
    (set-job-port! job #f)))

(define (kill-job! job)
  (close-job-port! job)
  (false-if-exception (kill (job-pid job) SIGKILL))
  (false-if-exception (waitpid (job-pid job))))

;; #t once the job has ended and DONE has run.
(define (poll-job! job)
  (let drain ()
    (when (and (job-port job) (pair? (car (select (list (job-port job)) '() '() 0))))
      (let ((chunk (get-bytevector-some (job-port job))))
        (cond ((or (eof-object? chunk) (> (+ (job-size job) (bytevector-length chunk)) max-output))
               (close-job-port! job))
              (else
               (set-job-chunks! job (cons chunk (job-chunks job)))
               (set-job-size! job (+ (job-size job) (bytevector-length chunk)))
               (drain))))))
  (let ((status (and (not (job-port job)) (waitpid (job-pid job) WNOHANG))))
    (cond ((and status (positive? (car status)))
           ((job-done job) (or (status:exit-val (cdr status)) 'killed) (job-output job))
           #t)
          ((>= (monotonic-ms) (job-deadline job))
           (kill-job! job)
           ((job-done job) 'timeout "")
           #t)
          (else #f))))

;; Publishes and serves actions until standard input closes.
(define* (run-tasks-worker #:optional (path (task-state-file)))
  (let ((observer (make-tasks-observer path))
        (out (current-output-port))
        (in (current-input-port))
        (enabled? (equal? (getenv "BURL_EMACS_INTEGRATION") "1"))
        (jobs '())
        (clocking? #f)
        (bootstrapped? #f)
        (pending #vu8())
        (next-poll 0))
    (define (emit! value)
      (display (scm->json-string value) out)
      (newline out)
      (force-output out))
    (define (start! argv timeout-ms done)
      (let ((job (start-job argv timeout-ms done)))
        (when job (set! jobs (cons job jobs)))))
    (define (reply! id result)
      (emit! `(("type" . "result") ("request_id" . ,id) ,@result)))
    (define (act! id request)
      (let ((action (field request "action"))
            (command (action-command (observer-state observer) request enabled?)))
        (cond
         ((string? command) (reply! id `(("status" . "rejected") ("error" . ,command))))
         ((or (>= (length jobs) max-jobs) (and clocking? (equal? action "clock-in")))
          (reply! id '(("status" . "rejected") ("error" . "A task request is still running"))))
         (else
          (when (equal? action "clock-in") (set! clocking? #t))
          (match command
            ((argv timeout-ms)
             (start! argv timeout-ms
                     (lambda (status output)
                       (when (equal? action "clock-in") (set! clocking? #f))
                       (set! next-poll 0)
                       (reply! id (action-result action status output))))))))))
    (define (handle-line! bytes)
      (let* ((text (false-if-exception (utf8->string bytes)))
             (action (and text (parse-action-line text))))
        (when action (act! (car action) (cdr action)))))
    ;; #f at end of input.
    (define (read-input!)
      (let ((chunk (get-bytevector-some in)))
        (and (not (eof-object? chunk))
             (let* ((size (+ (bytevector-length pending) (bytevector-length chunk)))
                    (all (make-bytevector size)))
               (bytevector-copy! pending 0 all 0 (bytevector-length pending))
               (bytevector-copy! chunk 0 all (bytevector-length pending) (bytevector-length chunk))
               (let split ((start 0) (at 0))
                 (cond ((= at size)
                        (let* ((rest (- size start))
                               (keep (if (> rest max-line) 0 rest))
                               (tail (make-bytevector keep)))
                          (bytevector-copy! all start tail 0 keep)
                          (set! pending tail)))
                       ((= (bytevector-u8-ref all at) 10)
                        (let ((line (make-bytevector (- at start))))
                          (bytevector-copy! all start line 0 (- at start))
                          (handle-line! line)
                          (split (+ at 1) (+ at 1))))
                       (else (split start (+ at 1)))))
               #t))))
    (setvbuf out 'line)
    (setvbuf in 'block 65536)
    (sigaction SIGPIPE SIG_DFL)
    (let loop ()
      (let ((now (monotonic-ms)))
        (when (>= now next-poll)
          (set! next-poll (+ now poll-ms))
          (when (and enabled? (not bootstrapped?) (not (file-exists? path)))
            (set! bootstrapped? #t)
            (start! (list "emacsclient" "-e" "(sn-tasks/write-state)") 5000 (const #f)))
          (let ((envelope (tasks-observer-poll! observer now (epoch-ms))))
            (when envelope (emit! envelope))))
        ;; A callback may start jobs, so the list is detached while polling.
        (let ((polling jobs))
          (set! jobs '())
          (let ((remaining (remove poll-job! polling)))
            (set! jobs (append remaining jobs))))
        (let ((ready (car (select (cons in (filter-map job-port jobs)) '() '()
                                  0 (if (null? jobs) 200000 50000)))))
          (if (or (not (memq in ready)) (read-input!))
              (loop)
              (for-each kill-job! jobs)))))))

(when (string-suffix? "burl/tasks-worker.scm" (car (command-line)))
  (match (cdr (command-line))
    (() (run-tasks-worker))
    (("--state" file) (run-tasks-worker file))
    (_ (format (current-error-port) "Usage: tasks-worker [--state FILE]\n") (exit 2))))
