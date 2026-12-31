(define-module (burl panels guix)
  #:declarative? #f
  #:use-module (burl panel-kit)
  #:use-module (burl panel-view)
  #:use-module (burl panels guix-view)
  #:use-module (burl settings store)
  #:use-module (hearth ui)
  #:use-module (json)
  #:use-module (text-editor)
  #:use-module (rnrs bytevectors)
  #:use-module (ice-9 binary-ports)
  #:use-module (ice-9 iconv)
  #:use-module (ice-9 match)
  #:use-module (srfi srfi-1)
  #:use-module (srfi srfi-9)
  #:use-module (srfi srfi-13)
  #:export (make-guix-ui guix-ui-update! guix-ui-activate! guix-ui-input! guix-ui-nodes
            guix-ui-data guix-ui-drawing guix-ui-status guix-ui-confirming
            guix-ui-start! guix-ui-tick! guix-ui-actions guix-ui-busy? guix-ui-running
            guix-ui-log guix-ui-channels guix-ui-checking? guix-ui-gc guix-ui-editor
            guix-ui-query guix-ui-results guix-ui-searching? guix-ui-installed
            guix-ui-search-input! guix-ui-last-exit guix-ui-phase guix-ui-gc-summary
            guix-ui-gc-running? parse-channels channel-summary parse-packages parse-installed regexp-quote))

(define max-actions 8)
(define max-log-lines 14)
(define max-results 60)
(define max-result-rows 20)
(define search-delay-ms 300)
(define channel-timeout-ms 60000)
(define search-timeout-ms 30000)
(define gc-chunk 65536)
(define max-partial 4096)

(define (field value key) (and (list? value) (ui-field value key)))
(define (items value) (cond ((vector? value) (vector->list value)) ((list? value) value) (else '())))
(define (truncate-list list count) (if (> (length list) count) (take list count) list))

;; GC is (PHASE DELETED FREED OFFSET PARTIAL); PHASE is running, done, failed or lost.
(define-record-type <gc>
  (make-gc phase deleted freed offset partial)
  gc?
  (phase gc-phase set-gc-phase!)
  (deleted gc-deleted set-gc-deleted!)
  (freed gc-freed set-gc-freed!)
  (offset gc-offset set-gc-offset!)
  (partial gc-partial set-gc-partial!))

(define-record-type <guix-ui>
  (%make-guix-ui actions running last phase log fatal note pending confirming
                 start poll state-dir channels checking jobs gc gc-lines editor due searching
                 results installed searched last-read drawing)
  guix-ui?
  (actions actions set-actions!)
  (running running set-running!)
  (last last-run set-last!)
  (phase phase set-phase!)
  (log log-lines set-log!)
  (fatal fatal set-fatal!)
  (note note set-note!)
  (pending pending set-pending!)
  (confirming guix-ui-confirming set-confirming!)
  (start starter)
  (poll poller)
  (state-dir state-dir)
  (channels guix-ui-channels set-channels!)
  (checking guix-ui-checking? set-checking!)
  ;; (NAME HANDLE . HANDLER) for each program in flight.
  (jobs jobs set-jobs!)
  (gc guix-ui-gc set-gc!)
  (gc-lines gc-lines set-gc-lines!)
  (editor guix-ui-editor)
  (due search-due set-search-due!)
  (searching guix-ui-searching? set-searching!)
  (results guix-ui-results set-results!)
  ;; Alist of name to (SOURCE . VERSION), SOURCE being "home" or "ad-hoc".
  (installed guix-ui-installed set-installed!)
  (searched searched set-searched!)
  (last-read last-read set-last-read!)
  (drawing guix-ui-drawing))

(define (default-state-dir)
  (let ((state (getenv "XDG_STATE_HOME")))
    (string-append (if (and state (not (string-null? state)))
                       state
                       (string-append (or (getenv "HOME") "") "/.local/state"))
                   "/burl/gc")))

(define* (make-guix-ui #:key (start start-program) (poll poll-program)
                       (state-dir (default-state-dir)))
  (%make-guix-ui '() #f #f "" '() #f #f #f #f start poll state-dir '() #f '() #f '()
                 (make-text-editor) #f #f '() '() "" 0 (make-panel-view)))

(define (guix-ui-data model) '((surface . "guix")))

(define (guix-ui-actions model) (actions model))
(define (guix-ui-phase model) (phase model))
(define (guix-ui-gc-summary model) (gc-summary (guix-ui-gc model)))
(define (guix-ui-gc-running? model) (gc-active? model))
(define (guix-ui-running model) (running model))
(define (guix-ui-log model) (if (gc-active? model) (gc-lines model) (log-lines model)))
(define (guix-ui-query model) (editor-text (guix-ui-editor model)))
(define (guix-ui-last-exit model) (let ((last (last-run model))) (and last (cadr last))))

(define (parse-action entry)
  (let ((id (field entry "id")) (label (field entry "label")))
    (and (string? id) (string? label)
         (list id label (eq? (field entry "confirm") #t)))))

(define (parse-running value)
  (and (list? value) (string? (field value "label"))
       (list (field value "id") (field value "label")
             (let ((s (field value "elapsed_s"))) (if (number? s) s 0)))))

(define (parse-last value)
  (and (list? value) (string? (field value "label"))
       (list (field value "label")
             (let ((e (field value "exit"))) (if (exact-integer? e) e -1))
             (eq? (field value "cancelled") #t))))

;;; Channels and packages

;; (NAME BRANCH LOCAL UPSTREAM BEHIND CURRENT) for each channel, or #f.
(define (parse-channels text)
  (let* ((document (false-if-exception (json-string->scm text)))
         (channels (field document "channels")))
    (and (vector? channels)
         (filter-map
          (lambda (channel)
            (let ((name (field channel "name")) (local (field channel "local")))
              (and (string? name) (string? local)
                   (let ((upstream (field channel "upstream"))
                         (behind (field channel "behind")))
                     (list name
                           (let ((branch (field channel "branch"))) (if (string? branch) branch ""))
                           local
                           (and (string? upstream) upstream)
                           (and (exact-integer? behind) behind)
                           (eq? (field channel "current") #t))))))
          (truncate-list (vector->list channels) 16)))))

;; (STATE DETAIL VALUE) describing one parsed channel; STATE is current, behind or unknown.
(define (channel-summary channel)
  (apply
   (lambda (name branch local upstream behind current)
     (define (short commit) (if (> (string-length commit) 8) (substring commit 0 8) commit))
     (list (cond (current 'current) ((and behind (> behind 0)) 'behind) (else 'unknown))
           (string-append (short local)
                          (if upstream (string-append " → " (short upstream)) "")
                          (if (string-null? branch) "" (string-append "  ·  " branch)))
           (cond ((not upstream) "not checked")
                 (current "up to date")
                 ((not behind) "differs")
                 (else (format #f "~a commit~a behind" behind (if (= behind 1) "" "s"))))))
   channel))

(define (tab-rows text)
  (filter-map (lambda (line)
                (let ((fields (map string-trim-both (string-split line #\tab))))
                  (and (pair? (cdr fields)) (not (string-null? (car fields))) fields)))
              (string-split text #\newline)))

;; (NAME VERSION LOCATION) rows of `guix package -A`, at most LIMIT.
(define (parse-packages text limit)
  (map (lambda (fields)
         (list (car fields) (cadr fields)
               (if (>= (length fields) 4) (cadddr fields) "")))
       (truncate-list (tab-rows text) limit)))

(define (parse-installed text source)
  (map (lambda (fields) (cons (car fields) (cons source (cadr fields)))) (tab-rows text)))

;; `guix package -A` takes a regexp; a query is literal text.
(define (regexp-quote text)
  (string-concatenate
   (map (lambda (c)
          (if (string-index ".[]()*+?{}|^$\\" c) (string #\\ c) (string c)))
        (string->list text))))

;;; Programs

(define (launch! model name argv timeout handler)
  (catch #t
    (lambda ()
      (let ((handle ((starter model) argv #:timeout-ms timeout)))
        (set-jobs! model (cons (cons* name handle handler)
                               (remove (lambda (job) (equal? (car job) name)) (jobs model))))
        #t))
    (lambda _
      (set-note! model (string-append "Cannot start " (car argv)))
      #f)))

(define (running-job? model name) (and (assoc name (jobs model)) #t))

(define (poll-jobs! model)
  (let loop ((rest (jobs model)) (changed #f))
    (if (null? rest)
        changed
        (let* ((job (car rest))
               (result ((poller model) (cadr job))))
          (if result
              (begin
                (set-jobs! model (delq job (jobs model)))
                (apply (cddr job) result)
                (loop (cdr rest) #t))
              (loop (cdr rest) changed))))))

(define (refresh-channels! model check?)
  (and (not (guix-ui-checking? model))
       (launch! model "channels"
                (if check? '("guix-channel-status") '("guix-channel-status" "--local-only"))
                channel-timeout-ms
                (lambda (ok output errors)
                  (set-checking! model #f)
                  (let ((channels (and ok (parse-channels output))))
                    (if channels
                        (set-channels! model channels)
                        (set-note! model "Could not read channel status")))))
       (begin (set-checking! model #t) #t)))

(define (refresh-installed! model)
  (let ((home (or (getenv "HOME") "")))
    (for-each
     (lambda (profile source)
       (launch! model source (list "guix" "package" "-p" (string-append home profile) "-I")
                search-timeout-ms
                (lambda (ok output errors)
                  (when ok
                    (set-installed!
                     model (append (remove (lambda (entry) (equal? (cadr entry) source))
                                           (guix-ui-installed model))
                                   (parse-installed output source)))))))
     '("/.guix-home/profile" "/.guix-profile")
     '("home" "ad-hoc"))))

(define (guix-ui-start! model)
  (refresh-channels! model #f)
  (refresh-installed! model)
  (resume-gc! model))

(define (search! model)
  (let ((query (string-downcase (string-trim-both (guix-ui-query model)))))
    (set-search-due! model #f)
    (cond
      ((string-null? query)
       (set-results! model '())
       (set-searched! model "")
       (set-searching! model #f))
      ((equal? query (searched model)) (set-searching! model #f))
      (else
       (launch! model "search" (list "guix" "package" "-A" (regexp-quote query))
                search-timeout-ms
                (lambda (ok output errors)
                  (set-searching! model #f)
                  (set-searched! model query)
                  (set-results! model (if ok (parse-packages output max-results) '()))))))))

(define (guix-ui-search-input! model message now)
  (let ((event (field message "event"))
        (before (guix-ui-query model)))
    (and (cond ((equal? event "text")
                (let ((text (field message "text")))
                  (and (string? text)
                       (editor-input! (guix-ui-editor model)
                                      (string-filter (lambda (c) (char>=? c #\space)) text) 128)
                       #t)))
               ((equal? event "keypress") (and (editor-key! (guix-ui-editor model) message) #t))
               (else #f))
         (begin
           (unless (equal? before (guix-ui-query model))
             (set-search-due! model (+ now search-delay-ms))
             (set-searching! model #t))
           #t))))

;;; Garbage collection

;; Detached, so a collection outlives the panel that started it.
(define gc-script
  "echo $$ > \"$1\"; guix gc > \"$2\" 2>&1; echo $? > \"$3\"")

(define (gc-path model name) (string-append (state-dir model) "/" name))

(define (gc-active? model)
  (let ((gc (guix-ui-gc model))) (and gc (eq? (gc-phase gc) 'running))))

(define (fresh-gc) (make-gc 'running 0 #f 0 ""))

(define (read-line-file path)
  (and (file-exists? path)
       (false-if-exception
        (call-with-input-file path
          (lambda (port)
            (let ((value (string->number
                          (string-trim-both (or (let ((c (get-bytevector-n port 32)))
                                                  (and (bytevector? c) (utf8->string c)))
                                                "")))))
              value))))))

(define (gc-alive? model)
  (let ((pid (read-line-file (gc-path model "pid"))))
    (and pid (file-exists? (format #f "/proc/~a" pid)))))

(define (resume-gc! model)
  (when (and (not (file-exists? (gc-path model "exit"))) (gc-alive? model))
    (set-gc! model (fresh-gc))
    (set-gc-lines! model '())))

(define (start-gc! model)
  (and (not (guix-ui-busy? model))
       (catch #t
         (lambda ()
           (make-directories (state-dir model))
           (for-each (lambda (name)
                       (when (file-exists? (gc-path model name))
                         (delete-file (gc-path model name))))
                     '("pid" "log" "exit"))
           (launch! model "gc-launch"
                    (list "setsid" "-f" "sh" "-c" gc-script "sh"
                          (gc-path model "pid") (gc-path model "log") (gc-path model "exit"))
                    5000 (lambda (ok output errors)
                           (unless ok (finish-gc! model 'failed))))
           (set-gc! model (fresh-gc))
           (set-gc-lines! model '())
           #t)
         (lambda _ (set-note! model "Cannot start garbage collection") #t))))

(define (finish-gc! model phase)
  (let ((gc (guix-ui-gc model)))
    (when gc (set-gc-phase! gc phase))))

(define (gc-line! model line)
  (let ((gc (guix-ui-gc model)))
    (cond
      ((or (string-prefix? "deleting " line) (string-contains line "/gnu/store/"))
       (set-gc-deleted! gc (+ 1 (gc-deleted gc))))
      ((not (string-null? (string-trim-both line)))
       (when (string-contains line "freed") (set-gc-freed! gc line))
       (let ((lines (append (gc-lines model) (list line))))
         (set-gc-lines! model (if (> (length lines) max-log-lines)
                                  (take-right lines max-log-lines)
                                  lines)))))))

;; Reads at most one chunk of new log; #t when it had any.
(define (read-gc-log! model)
  (let ((gc (guix-ui-gc model))
        (path (gc-path model "log")))
    (and (file-exists? path)
         (let ((chunk (call-with-input-file path
                        (lambda (port)
                          (seek port (gc-offset gc) SEEK_SET)
                          (get-bytevector-n port gc-chunk))
                        #:binary #t)))
           (and (bytevector? chunk)
                (let* ((text (string-append (gc-partial gc)
                                            (bytevector->string chunk "UTF-8" 'substitute)))
                       (parts (string-split text #\newline))
                       (rest (last parts)))
                  (set-gc-offset! gc (+ (gc-offset gc) (bytevector-length chunk)))
                  (set-gc-partial! gc (if (> (string-length rest) max-partial) "" rest))
                  (for-each (lambda (line) (gc-line! model line)) (drop-right parts 1))
                  #t))))))

(define (poll-gc! model)
  (and (gc-active? model)
       (let* ((read? (read-gc-log! model))
              (status (read-line-file (gc-path model "exit"))))
         (cond
           ;; Drain the log before reporting the result.
           ((and status (not read?))
            (finish-gc! model (if (eqv? status 0) 'done 'failed))
            (refresh-installed! model)
            #t)
           ((and (not status) (read-line-file (gc-path model "pid")) (not (gc-alive? model))
                 (not (file-exists? (gc-path model "exit"))))
            (finish-gc! model 'lost)
            #t)
           (else read?)))))

;; The GC log and /proc are read at most this often.
(define gc-poll-ms 500)

(define (guix-ui-tick! model now)
  (let* ((programs (poll-jobs! model))
         (searched? (and (search-due model) (>= now (search-due model))
                         (not (running-job? model "search"))
                         (begin (search! model) #t)))
         (collected (and (>= (- now (last-read model)) gc-poll-ms)
                         (begin (set-last-read! model now) (poll-gc! model)))))
    (or programs searched? collected)))

(define (guix-ui-update! model message)
  (let ((type (field message "type")))
    (cond
      ((equal? type "actions")
       (let ((error (field message "error")))
         (set-actions! model (truncate-list
                              (filter-map parse-action (items (field message "actions")))
                              max-actions))
         (set-fatal! model (and (string? error) error))
         #t))
      ((equal? type "state")
       (let ((lines (items (field message "log"))) (phase (field message "phase"))
             (was-running (running model)))
         (set-running! model (parse-running (field message "running")))
         (set-last! model (parse-last (field message "last")))
         (set-phase! model (if (string? phase) phase ""))
         (set-log! model (let ((strings (filter string? lines)))
                           (if (> (length strings) max-log-lines)
                               (take-right strings max-log-lines)
                               strings)))
         (set-pending! model #f)
         (set-note! model #f)
         ;; A pull or rebuild moves the channel commits and the profiles.
         (when (and was-running (not (running model)))
           (refresh-channels! model #f)
           (refresh-installed! model)
           (set-searched! model ""))
         #t))
      ((equal? type "error")
       (set-pending! model #f)
       (set-note! model (let ((text (field message "message"))) (if (string? text) text "Guix error")))
       #t)
      ((equal? type "unavailable")
       (set-pending! model #f)
       (set-running! model #f)
       (set-fatal! model "Guix service unavailable")
       #t)
      (else #f))))

(define (format-elapsed seconds)
  (let ((s (max 0 (inexact->exact (floor seconds)))))
    (if (< s 60)
        (format #f "~as" s)
        (format #f "~am ~as" (quotient s 60) (remainder s 60)))))

(define (guix-ui-status model)
  (let ((run (running model)) (last (last-run model)))
    (cond
      ((fatal model) => identity)
      ((note model) => identity)
      (run
       (string-append "Running " (cadr run)
                      (if (string-null? (phase model)) "" (string-append " · " (phase model)))
                      " · " (format-elapsed (caddr run))))
      (last
       (let ((label (car last)) (code (cadr last)))
         (cond ((caddr last) (string-append label " cancelled"))
               ((= code -1) (string-append label " interrupted"))
               ((= code 0) (string-append label " finished"))
               (else (format #f "~a failed (exit ~a)" label code)))))
      (else "Choose an action"))))

(define (guix-ui-busy? model) (and (or (running model) (pending model) (gc-active? model)) #t))

(define (find-action model id) (assoc id (actions model)))

(define (submit! model id send)
  (set-confirming! model #f)
  (send `((type . "run") (id . ,id)))
  (set-pending! model #t)
  (set-note! model #f)
  #t)

(define (confirm! model send)
  (let ((id (guix-ui-confirming model)))
    (cond ((eq? id 'gc)
           (set-confirming! model #f)
           (start-gc! model))
          (else (and id (find-action model id) (not (guix-ui-busy? model))
                     (submit! model id send))))))

;; ACTION is one of confirm, dismiss, cancel, check, gc, (run ID) and search.
(define (guix-ui-activate! model action send)
  (match action
    ('confirm (confirm! model send))
    ('dismiss (and (guix-ui-confirming model) (begin (set-confirming! model #f) #t)))
    ((? (lambda _ (guix-ui-confirming model))) #f)
    ('cancel (and (running model) (begin (send '((type . "cancel"))) #t)))
    ('check (refresh-channels! model #t))
    ('gc (and (not (guix-ui-busy? model)) (begin (set-confirming! model 'gc) #t)))
    (('run id)
     (let ((entry (find-action model id)))
       (cond ((or (not entry) (guix-ui-busy? model)) #f)
             ((caddr entry) (set-confirming! model id) #t)
             (else (submit! model id send)))))
    (_ #f)))

;; ACTION belongs to what the message is for.
(define (guix-ui-input! model message action send)
  (let ((event (field message "event")) (name (field message "name")))
    (cond
      ((equal? event "activate") (guix-ui-activate! model action send))
      ((and (equal? event "keypress") (equal? name "Escape") (guix-ui-confirming model))
       (guix-ui-activate! model 'dismiss send))
      ((and (equal? event "keypress") (equal? name "Return") (guix-ui-confirming model))
       (confirm! model send))
      ((eq? action 'search)
       (guix-ui-search-input! model message (panel-monotonic-ms)))
      (else #f))))

(define (gc-summary gc)
  (cond ((not gc) "Deletes store items nothing references; can take many minutes")
        ((eq? (gc-phase gc) 'running) (format #f "Running · ~a item(s) deleted" (gc-deleted gc)))
        ((eq? (gc-phase gc) 'failed) "Garbage collection failed; see the output")
        ((eq? (gc-phase gc) 'lost) "Garbage collection was interrupted")
        ((gc-freed gc) => identity)
        (else (format #f "~a item(s) deleted" (gc-deleted gc)))))

(define (package-line model package)
  (let ((owned (assoc-ref (guix-ui-installed model) (car package))))
    (list (car package) (caddr package)
          (if owned (format #f "~a · ~a" (cdr owned) (car owned)) (cadr package))
          (->bool owned))))

(define (search-note model)
  (let ((count (length (guix-ui-results model))))
    (cond ((guix-ui-searching? model) "Searching…")
          ((and (zero? count) (not (string-null? (guix-ui-query model)))) "No package matches")
          ((> count max-result-rows) (format #f "and ~a more" (- count max-result-rows)))
          (else #f))))

(define (guix-ui-nodes model)
  (panel-view-nodes! (guix-ui-drawing model) "guix-panel"
    (guix-view #:status (guix-ui-status model)
               #:channels (map (lambda (channel) (cons (car channel) (channel-summary channel)))
                               (guix-ui-channels model))
               #:checking? (guix-ui-checking? model)
               #:actions (actions model)
               #:confirming (guix-ui-confirming model)
               #:running? (->bool (running model))
               #:busy? (guix-ui-busy? model)
               #:store (gc-summary (guix-ui-gc model))
               #:lines (guix-ui-log model)
               #:query (guix-ui-query model)
               #:packages (map (lambda (package) (package-line model package))
                               (truncate-list (guix-ui-results model) max-result-rows))
               #:note (search-note model))))

;;; Panel hooks for (hearth panel-host)

(export make-panel panel-nodes panel-data panel-message! panel-activate! panel-worker-specs panel-input!
        panel-input-stale? panel-start! panel-tick!)
(define (make-panel _name) (make-guix-ui))
(define (panel-nodes model) (guix-ui-nodes model))
(define (panel-data model) (guix-ui-data model))
(define (panel-worker-specs _model) (list (panel-worker "guix" "hearth-guix" #("serve"))))
(define (panel-message! model worker message _send!)
  (unless (equal? worker "guix") (error "Unknown guix worker" worker))
  (guix-ui-update! model message))
(define (action-at model key) (panel-view-action (guix-ui-drawing model) key))
(define (panel-activate! model key send!)
  (guix-ui-activate! model (action-at model key) (panel-send-to send! "guix")))
(define (panel-input! model message channel _epoch _applied _sequence send!)
  (and (equal? channel "desktop")
       (guix-ui-input! model message (action-at model (panel-field message "key"))
                       (panel-send-to send! "guix"))))
(define (panel-input-stale? model message)
  (and (eq? 'search (action-at model (panel-field message "key")))
       (member (panel-field message "event") '("text" "keypress"))
       (not (member (panel-field message "name") '("Return" "Escape")))
       #t))
(define (panel-start! model _send!) (guix-ui-start! model))
(define (panel-tick! model _now) (guix-ui-tick! model (panel-monotonic-ms)))
