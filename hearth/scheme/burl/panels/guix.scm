(define-module (burl panels guix)
  #:declarative? #f
  #:use-module (burl panel-kit)
  #:use-module (burl settings store)
  #:use-module (hearth ui)
  #:use-module (hearth controls)
  #:use-module (hearth theme)
  #:use-module (json)
  #:use-module (text-editor)
  #:use-module (rnrs bytevectors)
  #:use-module (ice-9 binary-ports)
  #:use-module (ice-9 iconv)
  #:use-module (srfi srfi-1)
  #:use-module (srfi srfi-9)
  #:use-module (srfi srfi-13)
  #:export (make-guix-ui guix-ui-update! guix-ui-activate! guix-ui-input! guix-ui-nodes
            guix-ui-data guix-ui-status guix-ui-confirming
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
                 results installed searched last-read)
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
  (last-read last-read set-last-read!))

(define (default-state-dir)
  (let ((state (getenv "XDG_STATE_HOME")))
    (string-append (if (and state (not (string-null? state)))
                       state
                       (string-append (or (getenv "HOME") "") "/.local/state"))
                   "/burl/gc")))

(define* (make-guix-ui #:key (start start-program) (poll poll-program)
                       (state-dir (default-state-dir)))
  (%make-guix-ui '() #f #f "" '() #f #f #f #f start poll state-dir '() #f '() #f '()
                 (make-text-editor) #f #f '() '() "" 0))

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

(define (guix-ui-activate! model key send)
  (cond
    ((equal? key "guix-confirm") (confirm! model send))
    ((equal? key "guix-cancel-confirm")
     (and (guix-ui-confirming model) (begin (set-confirming! model #f) #t)))
    ((guix-ui-confirming model) #f)
    ((equal? key "guix-cancel")
     (and (running model) (begin (send '((type . "cancel"))) #t)))
    ((equal? key "guix-check") (refresh-channels! model #t))
    ((equal? key "guix-gc")
     (and (not (guix-ui-busy? model)) (begin (set-confirming! model 'gc) #t)))
    ((and (string? key) (string-prefix? "guix-run-" key))
     (let ((action (find-action model (substring key 9))))
       (cond ((not action) #f)
             ((guix-ui-busy? model) #f)
             ((caddr action) (set-confirming! model (car action)) #t)
             (else (submit! model (car action) send)))))
    (else #f)))

(define (guix-ui-input! model message send)
  (let ((event (field message "event")) (name (field message "name")))
    (cond
      ((equal? event "activate") (guix-ui-activate! model (field message "key") send))
      ((and (equal? event "keypress") (equal? name "Escape") (guix-ui-confirming model))
       (guix-ui-activate! model "guix-cancel-confirm" send))
      ((and (equal? event "keypress") (equal? name "Return") (guix-ui-confirming model))
       (confirm! model send))
      ((equal? (field message "key") "guix-search")
       (guix-ui-search-input! model message (panel-monotonic-ms)))
      (else #f))))

(define (gc-summary gc)
  (cond ((not gc) "Deletes store items nothing references; can take many minutes")
        ((eq? (gc-phase gc) 'running) (format #f "Running · ~a item(s) deleted" (gc-deleted gc)))
        ((eq? (gc-phase gc) 'failed) "Garbage collection failed; see the output")
        ((eq? (gc-phase gc) 'lost) "Garbage collection was interrupted")
        ((gc-freed gc) => identity)
        (else (format #f "~a item(s) deleted" (gc-deleted gc)))))

(define (guix-ui-nodes model)
  (let* ((muted (theme-color 'text-muted))
         (size (lambda (name) (theme-font-size name)))
         (confirming (guix-ui-confirming model))
         (idle? (and (not confirming) (not (guix-ui-busy? model))))
         (heading (lambda (key text)
                    (layout-text key text #:size (size 'large) #:color muted)))
         (card
           (lambda (action)
             (let ((id (car action)))
               (layout-row (string-append "guix-card-" id)
                           '((align . "center") (gap . 12) (padding . #(8 12 8 12)))
                 (layout-fill (string-append "guix-card-" id "-bg")
                              (theme-color (if (equal? id confirming) 'primary-soft 'surface-raised)))
                 (layout-text (string-append "guix-name-" id) (cadr action)
                              #:size (size 'large) #:style '((grow . 1)))
                 (layout-button (string-append "guix-run-" id) (if (caddr action) "Choose…" "Run")
                                idle? 'primary-soft #:text-size (size 'larger))))))
         (channel-row
           (lambda (channel index)
             (let ((summary (channel-summary channel))
                   (key (format #f "guix-channel-~a" index)))
               (layout-row key '((align . "center") (gap . 12) (padding . #(6 12 6 12)))
                 (layout-fill (string-append key "-bg") (theme-color 'surface-raised))
                 (layout-column (string-append key "-labels") '((grow . 1) (shrink . 1))
                   (layout-text (string-append key "-name") (car channel) #:size (size 'larger))
                   (layout-text (string-append key "-detail") (cadr summary)
                                #:size (size 'small) #:color muted))
                 (layout-text (string-append key "-state") (caddr summary)
                              #:color (if (eq? (car summary) 'behind) (theme-color 'danger) muted))))))
         (log-pane
           (apply layout-column "guix-log-pane"
                  '((gap . 2) (padding . 12) (min_height . 40))
             (layout-fill "guix-log-pane-bg" (theme-color 'surface-raised))
             (map (lambda (line index)
                    (layout-text (string-append "guix-log-" (number->string index)) line
                                 #:size (size 'small) #:color muted))
                  (guix-ui-log model) (iota (length (guix-ui-log model))))))
         (package-row
           (lambda (package index)
             (let ((key (format #f "guix-package-~a" index))
                   (owned (assoc (car package) (guix-ui-installed model))))
               (layout-row key '((align . "center") (gap . 12) (padding . #(4 12 4 12)))
                 (layout-fill (string-append key "-bg") (theme-color 'surface-raised))
                 (layout-column (string-append key "-labels") '((grow . 1) (shrink . 1))
                   (layout-text (string-append key "-name") (car package) #:size (size 'larger))
                   (layout-text (string-append key "-location") (caddr package)
                                #:size (size 'small) #:color muted))
                 (layout-text (string-append key "-version")
                              (if owned
                                  (format #f "~a · ~a" (cddr owned) (cadr owned))
                                  (cadr package))
                              #:color (if owned (theme-color 'primary) muted))))))
         (query (guix-ui-query model))
         (shown (truncate-list (guix-ui-results model) max-result-rows))
         (search-box
           (list->nodes
            `((key . "guix-search") (kind . "group") (input . #t)
              (layout . ((direction . "row") (padding . #(8 12 8 12)) (shrink . 0))))
            (layout-fill "guix-search-bg" (theme-color 'surface-raised))
            (layout-text "guix-search-text"
                         (if (string-null? query) "Search packages" query)
                         #:size (size 'larger)
                         #:color (if (string-null? query) muted (theme-color 'text)))))
         (overlay
           (and confirming
                (let ((entry (and (string? confirming) (find-action model confirming))))
                  (layout-column "guix-confirm-overlay"
                                 '((position . "absolute") (left . 0) (top . 0) (right . 0)
                                   (bottom . 0) (align . "center") (justify . "center"))
                    (layout-fill "guix-confirm-scrim" (theme-color 'scrim) #:input? #t #:order 0)
                    (layout-column "guix-confirm-card" '((width . 440) (padding . 24) (gap . 12))
                      (layout-fill "guix-confirm-card-bg" (theme-color 'surface-raised) #:order 0)
                      (layout-text "guix-confirm-title"
                                   (cond ((eq? confirming 'gc) "Collect garbage now?")
                                         (else (format #f "~a now?"
                                                       (if entry (cadr entry) confirming))))
                                   #:size (size 'extra-large) #:overflow "wrap")
                      (layout-text "guix-confirm-detail" "This runs in the background."
                                   #:size (size 'larger) #:color muted #:overflow "wrap")
                      (layout-row "guix-confirm-actions" '((gap . 12))
                        (layout-button "guix-confirm" "Confirm" #t 'primary
                                       #:text-size (size 'larger) #:layout '((grow . 1)))
                        (layout-button "guix-cancel-confirm" "Cancel" #t 'surface
                                       #:text-size (size 'larger) #:layout '((grow . 1)))))))))
         (nodes
           (layout-column "guix-panel" '((width . 640) (padding . 20) (gap . 12))
             (layout-row "guix-header" '((align . "center") (gap . 12))
               (layout-column "guix-heading" '((grow . 1) (gap . 4))
                 (layout-text "guix-title" "Guix" #:size (size 'extra-large))
                 (layout-text "guix-status" (guix-ui-status model)
                              #:size (size 'larger) #:color muted))
               (and (running model)
                    (layout-button "guix-cancel" "Cancel" (not confirming) 'surface-raised
                                   #:text-size (size 'larger))))
             (apply layout-scroll "guix-body" '((gap . 8) (max_height . 640))
               (append
                (list (heading "guix-channels-heading" "Channels"))
                (map channel-row (guix-ui-channels model) (iota (length (guix-ui-channels model))))
                (list (layout-button "guix-check"
                                     (if (guix-ui-checking? model) "Checking…" "Check upstream")
                                     (not (guix-ui-checking? model)) 'surface-raised)
                      (heading "guix-rebuild-heading" "Rebuild"))
                (map card (actions model))
                (list (heading "guix-store-heading" "Store")
                      (layout-row "guix-gc-row" '((align . "center") (gap . 12) (padding . #(8 12 8 12)))
                        (layout-fill "guix-gc-row-bg" (theme-color 'surface-raised))
                        (layout-text "guix-gc-detail" (gc-summary (guix-ui-gc model))
                                     #:overflow "wrap" #:style '((grow . 1) (shrink . 1)))
                        (layout-button "guix-gc" "Collect garbage" idle? 'primary-soft))
                      (heading "guix-activity-heading" "Output")
                      log-pane
                      (heading "guix-packages-heading" "Packages")
                      search-box)
                (map package-row shown (iota (length shown)))
                (list (cond
                        ((guix-ui-searching? model)
                         (layout-text "guix-search-state" "Searching…" #:color muted))
                        ((and (not (string-null? query)) (null? (guix-ui-results model)))
                         (layout-text "guix-search-state" "No package matches" #:color muted))
                        ((> (length (guix-ui-results model)) max-result-rows)
                         (layout-text "guix-search-state"
                                      (format #f "and ~a more"
                                              (- (length (guix-ui-results model)) max-result-rows))
                                      #:color muted))
                        (else #f)))))
             overlay)))
    (list->vector
      (cons `((key . "guix-focus") (parent . "guix-panel") (kind . "rect")
              (bounds . #(0 0 1 1)) (color . ,(theme-color 'surface)) (input . #t)
              (autofocus . #t))
            nodes))))

;; ROOT followed by the CHILDREN node lists, adopted by it.
(define (list->nodes root . children)
  (let ((key (assq-ref root 'key)))
    (cons root
          (append-map (lambda (nodes)
                        (map (lambda (node) (if (assq 'parent node) node (acons 'parent key node)))
                             nodes))
                      children))))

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
(define (panel-activate! model key send!) (guix-ui-activate! model key (panel-send-to send! "guix")))
(define (panel-input! model message channel _epoch _applied _sequence send!)
  (and (equal? channel "desktop") (guix-ui-input! model message (panel-send-to send! "guix"))))
(define (panel-input-stale? _model message)
  (and (equal? (panel-field message "key") "guix-search")
       (member (panel-field message "event") '("text" "keypress"))
       (not (member (panel-field message "name") '("Return" "Escape")))
       #t))
(define (panel-start! model _send!) (guix-ui-start! model))
(define (panel-tick! model _now) (guix-ui-tick! model (panel-monotonic-ms)))
