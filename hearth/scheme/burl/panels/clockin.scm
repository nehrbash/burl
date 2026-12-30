(define-module (burl panels clockin)
  #:declarative? #f
  #:use-module (burl icons)
  #:use-module (burl panel-kit)
  #:use-module (burl tabs)
  #:use-module (burl task-nudge)
  #:use-module (burl tasks-worker)
  #:use-module (hearth controls)
  #:use-module (hearth theme)
  #:use-module (text-editor)
  #:use-module (ice-9 match)
  #:use-module (srfi srfi-1)
  #:use-module (srfi srfi-9)
  #:use-module (srfi srfi-13)
  #:export (clockin-reset! clockin-snapshot clockin-take-signals! clockin-escape!
            clockin-activate! clockin-input! clockin-set-defer!
            clockin-matching clockin-selected clockin-query clockin-error clockin-pending?
            duration-label report-groups
            make-panel panel-start! panel-viewport! panel-nodes panel-data panel-message!
            panel-activate! panel-input! panel-input-stale? panel-tick! panel-closed?
            panel-worker-specs))

;; The full-screen clock-in picker and break card. The panel host opens it on
;; request; (burl task-nudge) raises it on its own.

(define max-rows 150)
(define max-query 120)
(define row-height 56)
(define row-gap 4)

(define-record-type <clockin>
  (%make-clockin state search add active selected scroll-top scroll-id pending error
                 report report-loading report-error fetched sequence signals closed
                 width height shown defer)
  clockin?
  (state model-state set-state!)
  (search search set-search!)
  (add add-editor set-add-editor!)
  (active active set-active!)
  (selected clockin-selected set-selected!)
  (scroll-top scroll-top set-scroll-top!)
  (scroll-id scroll-id set-scroll-id!)
  (pending pending set-pending!)
  (error clockin-error set-error!)
  (report report set-report!)
  (report-loading report-loading set-report-loading!)
  (report-error report-error set-report-error!)
  (fetched fetched? set-fetched!)
  (sequence sequence set-sequence!)
  (signals signals set-signals!)
  (closed closed? set-closed!)
  (width width set-width!)
  (height height set-height!)
  (shown shown set-shown!)
  (defer defer set-defer!))

;; (burl task-nudge) looks these up at run time, which a record accessor, being
;; syntax, does not survive.
(define (clockin-snapshot model) (model-state model))
(define (clockin-set-defer! model minutes) (set-defer! model minutes))

(define (make-clockin)
  (%make-clockin #f (make-text-editor) (make-text-editor) "clockin-search" 0 0 0 #f #f
                 '() #f #f #f 0 '() #f 1920 1080 #f (read-defer-minutes)))

(define (clockin-reset! model)
  (set-search! model (make-text-editor))
  (set-add-editor! model (make-text-editor))
  (set-active! model "clockin-search")
  (set-selected! model 0)
  (set-scroll-top! model 0)
  (set-error! model #f)
  (set-closed! model #f)
  (set-signals! model '()))

(define (clockin-query model) (editor-text (search model)))
(define (clockin-pending? model) (and (pending model) #t))
(define (on-break? model) (snapshot-on-break? (clockin-snapshot model)))

(define (clockin-matching model)
  (matching-tasks (available-tasks (clockin-snapshot model)) (clockin-query model)))

(define (signal! model name)
  (set-signals! model (append (signals model) (list name))))

(define (clockin-take-signals! model)
  (let ((taken (signals model)))
    (set-signals! model '())
    taken))

;; Returns the request id, or #f when the worker could not be reached.
(define (request! model send! action . entries)
  (set-sequence! model (+ 1 (sequence model)))
  (let ((id (format #f "clockin-~a" (sequence model))))
    (catch #t
      (lambda ()
        (send! "tasks" (tasks-action-line id `((action . ,action) ,@entries)))
        id)
      (lambda _
        (set-error! model "Emacs task integration is unavailable.")
        #f))))

(define (fetch-report! model send!)
  (let ((id (request! model send! "report")))
    (set-report-loading! model id)
    (set-report-error! model (and (not id) "Emacs report request failed"))))

(define (select! model index)
  (let ((count (min max-rows (length (clockin-matching model)))))
    (set-selected! model (max 0 (min index (- count 1))))))

(define (end-break! model send!)
  (signal! model 'break-dismissed)
  (request! model send! "end-break")
  #t)

(define (clock-in! model task send!)
  (unless (pending model)
    (set-error! model #f)
    (set-pending! model (request! model send! "clock-in"
                                  (cons 'id (or (task-field task "id") "")))))
  #t)

(define (choose! model send!)
  (cond ((pending model) #f)
        ((on-break? model) (end-break! model send!))
        (else
         (let ((matching (clockin-matching model)))
           (and (< (clockin-selected model) (length matching))
                (clock-in! model (list-ref matching (clockin-selected model)) send!))))))

(define (dismiss! model)
  (signal! model 'dismiss)
  (set-closed! model #t)
  #t)

;; Escape ends a break, and otherwise defers.
(define (clockin-escape! model send!)
  (if (on-break? model) (end-break! model send!) (dismiss! model)))

(define (submit-new-task! model send!)
  (let ((title (string-trim-both (editor-text (add-editor model)))))
    (and (not (string-null? title))
         (request! model send! "add-task" (cons 'title title))
         (begin (editor-set-text! (add-editor model) "") #t))))

(define (apply-result! model message)
  (let ((id (task-field message "request_id"))
        (applied? (equal? (task-field message "status") "applied"))
        (reason (task-field message "error")))
    (cond
     ((and id (equal? id (pending model)))
      (set-pending! model #f)
      (if applied?
          (begin (set-error! model #f)
                 (signal! model 'clock-in-succeeded)
                 (unless (on-break? model) (set-closed! model #t)))
          (set-error! model (or reason "Emacs could not clock into the task.")))
      #t)
     ((and id (equal? id (report-loading model)))
      (set-report-loading! model #f)
      (if applied?
          (let ((rows (task-field message "rows")))
            (set-report! model (if (vector? rows) (vector->list rows) '()))
            (set-report-error! model #f))
          (set-report-error! model (or reason "Emacs report request failed")))
      #t)
     ((and id (not applied?))
      (set-error! model (or reason "Emacs rejected the request"))
      #t)
     (else #f))))

(define (apply-snapshot! model state send!)
  (let ((before (clockin-matching model)))
    (set-state! model state)
    (unless (equal? before (clockin-matching model))
      (set-selected! model 0)
      (set-scroll-top! model 0))
    (cond ((not (snapshot-on-break? state)) (set-fetched! model #f))
          ((not (fetched? model))
           (set-fetched! model #t)
           (fetch-report! model send!)))
    #t))

(define (panel-message! model worker message send!)
  (unless (equal? worker "tasks") (error "Unknown clock-in worker" worker))
  (match (task-field message "type")
    ("unavailable"
     (set-pending! model #f)
     (set-report-loading! model #f)
     (set-error! model "Emacs task integration is unavailable.")
     #t)
    ("result" (apply-result! model message))
    (_
     ;; A failed observation keeps the last snapshot on screen.
     (let ((state (task-field message "state")))
       (and (equal? (task-field message "service") "burl-tasks")
            state
            (not (equal? state (clockin-snapshot model)))
            (apply-snapshot! model state send!))))))

(define (row-index key)
  (and (string-prefix? "clockin-task-" key) (string->number (substring key 13))))

(define (panel-activate! model key send!)
  (let ((outcome (clockin-activate! model key send!)))
    (publish-close! model)
    outcome))

(define (clockin-activate! model key send!)
  (cond
   ((not (string? key)) #f)
   ((member key '("clockin-search" "clockin-add")) (set-active! model key) #t)
   ((equal? key "clockin-backdrop") (and (not (on-break? model)) (dismiss! model)))
   ((row-index key)
    => (lambda (index)
         (and (< index (length (clockin-matching model)))
              (begin (set-selected! model index) (choose! model send!)))))
   ((equal? key "clockin-submit") (choose! model send!))
   ((equal? key "clockin-clock-out") (request! model send! "clock-out") #t)
   ((equal? key "clockin-defer") (dismiss! model))
   ((equal? key "clockin-stop-reminders")
    (when (snapshot-reminders? (clockin-snapshot model))
      (request! model send! "toggle-clock-in-reminders"))
    (signal! model 'stop-reminders)
    (set-closed! model #t)
    #t)
   ((equal? key "clockin-stop-break")
    (signal! model 'break-dismissed)
    (request! model send! "stop-pomodoro")
    #t)
   ((equal? key "clockin-restart") (end-break! model send!))
   ((equal? key "clockin-pref-pomodoro") (request! model send! "toggle-pomodoro-on-clock-in") #t)
   ((equal? key "clockin-pref-reminders") (request! model send! "toggle-clock-in-reminders") #t)
   ((member key '("clockin-filter-work" "clockin-filter-personal"))
    (request! model send! "set-filter"
              (cons 'filter (if (equal? key "clockin-filter-work") "@work" "@personal")))
    #t)
   (else #f)))

(define (move-selection! model delta)
  (and (not (on-break? model))
       (pair? (clockin-matching model))
       (begin
         (select! model (+ (clockin-selected model) delta))
         (let* ((view (list-height model))
                (top (* (clockin-selected model) (+ row-height row-gap))))
           (set-scroll-top! model (max 0 (min top (max (scroll-top model)
                                                       (- (+ top row-height) view)))))
           (set-scroll-id! model (+ 1 (scroll-id model))))
         #t)))

(define (edit! model change)
  (and (not (on-break? model))
       (let* ((searching? (equal? (active model) "clockin-search"))
              (editor (if searching? (search model) (add-editor model)))
              (before (editor-text editor)))
         (and (change editor)
              (begin
                (when (and searching? (not (equal? before (editor-text editor))))
                  (set-selected! model 0)
                  (set-scroll-top! model 0)
                  (set-scroll-id! model (+ 1 (scroll-id model))))
                #t)))))

(define (clockin-input! model message send!)
  (let ((event (task-field message "event"))
        (name (task-field message "name"))
        (key (task-field message "key")))
    (when (member key '("clockin-search" "clockin-add")) (set-active! model key))
    (cond
     ((equal? event "text")
      (let ((value (task-field message "text")))
        (and value
             (edit! model (lambda (editor)
                            (editor-input! editor (string-map (lambda (c) (if (char<? c #\space) #\space c))
                                                              value)
                                           max-query))))))
     ((not (equal? event "keypress")) #f)
     ((equal? name "Escape") (clockin-escape! model send!))
     ((equal? name "Up") (move-selection! model -1))
     ((equal? name "Down") (move-selection! model 1))
     ((equal? name "Return")
      (if (equal? (active model) "clockin-add")
          (submit-new-task! model send!)
          (choose! model send!)))
     (else (edit! model (lambda (editor) (editor-key! editor message)))))))

(define (panel-input! model message channel _epoch _applied _sequence send!)
  (and (equal? channel "desktop")
       (let ((outcome (clockin-input! model message send!)))
         (publish-close! model)
         outcome)))

;; Keys typed while a scene is in flight still belong to the field.
(define (panel-input-stale? _model message)
  (and (member (task-field message "event") '("text" "keypress")) #t))

;; A panel opened by hand tells the resident nudge to defer, as its own would.
(define (publish-close! model)
  (when (any (lambda (s) (memq s '(dismiss stop-reminders break-dismissed))) (signals model))
    (request-write! (request-file) "close")
    (set-signals! model '())))

;;; Scene

(define (linear v)
  (if (<= v 0.04045) (/ v 12.92) (expt (/ (+ v 0.055) 1.055) 2.4)))
(define (with-alpha color alpha)
  (vector (vector-ref color 0) (vector-ref color 1) (vector-ref color 2) alpha))
(define clear #(0.0 0.0 0.0 0.0))
(define selected-fill
  (vector (linear (/ 61 255.0)) (linear (/ 71 255.0)) (linear (/ 91 255.0)) 1.0))

(define (size name) (theme-font-size name))

(define* (label key text #:key (size (size 'normal)) (color (theme-color 'text))
                (style '()) (overflow "ellipsis") (family #f) (spacing #f))
  (let ((node (car (layout-text key text #:size size #:color color #:style style
                                #:overflow overflow))))
    (list (append node
                  (if family `((font_family . ,family)) '())
                  (if spacing `((letter_spacing . ,spacing)) '())))))

(define (icon key name fallback color)
  (let ((glyph (false-if-exception (icon-text name))))
    (label key (or glyph fallback) #:size 18 #:color color #:family (and glyph (icon-family #f))
           #:style '((shrink . 0)))))

(define (button key caption enabled? style)
  (layout-button key caption enabled? style #:text-size (size 'larger)))

(define (header model now)
  (let* ((state (clockin-snapshot model))
         (pomodoro (task-field state "pomodoro"))
         (enabled? (eq? #t (task-field pomodoro "enabled")))
         (brass (theme-color 'primary))
         (break? (on-break? model))
         (remaining (countdown-text (live-remaining state now))))
    (layout-row "clockin-header" '((gap . 16) (align . "center"))
      (apply layout-column "clockin-dial"
             '((width . 92) (height . 92) (shrink . 0) (justify . "center") (align . "center"))
             (append
              (map list (seal-nodes "clockin-seal" 0 0 92 brass 0.5))
              (map list (progress-nodes "clockin-progress" 0 0 92 8 2 (ring-value state now)
                                        (if break? (theme-color 'accent) brass)
                                        (with-alpha brass 0.12)))
              (list (label "clockin-time" (if enabled? remaining "FOCUS")
                           #:size (if enabled? 20 13) #:family "Iosevka"))))
      (layout-column "clockin-heading" '((gap . 6) (grow . 1) (basis . 0))
        (label "clockin-kicker" (if break? "REST & REFLECT" "CHOOSE YOUR TASK")
               #:size (size 'smaller) #:color brass #:spacing 2)
        (label "clockin-title" (cond (break? "Take a break")
                                     ((snapshot-clocked-in? state) "Switch your focus")
                                     (else "Begin a focus session"))
               #:size 24 #:overflow "wrap")
        (label "clockin-subtitle"
               (cond (break? (format #f "Relax your hands. ~a remaining." remaining))
                     ((snapshot-clocked-in? state)
                      (format #f "Current: ~a" (or (task-field pomodoro "task") "")))
                     (else "Search tasks or projects, then press Enter to clock in."))
               #:color (theme-color 'text-muted))))))

(define (caret editor)
  (let ((text (editor-text editor)) (at (editor-cursor editor)))
    (string-append (substring text 0 at) "▏" (substring text at))))

(define* (field-nodes model key editor icon-name fallback placeholder #:key autofocus?)
  (let* ((active? (equal? (active model) key))
         (empty? (string-null? (editor-text editor)))
         (nodes (layout-row key '((gap . 8) (align . "center") (padding . #(10 14 10 14)) (shrink . 0))
                  (layout-fill (string-append key "-bg") (theme-color 'surface-raised))
                  (icon (string-append key "-icon") icon-name fallback (theme-color 'primary))
                  (label (string-append key "-text")
                         (cond ((not empty?) (if active? (caret editor) (editor-text editor)))
                               (active? (string-append "▏" placeholder))
                               (else placeholder))
                         #:color (theme-color (if empty? 'text-muted 'text))
                         #:size (size 'larger) #:style '((grow . 1) (basis . 0))))))
    (cons (append (car nodes) `((input . #t) ,@(if autofocus? '((autofocus . #t)) '())))
          (cdr nodes))))

(define (task-row task index selected?)
  (let* ((key (format #f "clockin-task-~a" index))
         (sub (lambda (suffix) (string-append key suffix)))
         (tags (task-field task "tags"))
         (detail (string-join
                  (filter (lambda (s) (and (string? s) (not (string-null? s))))
                          (cons (task-field task "project")
                                (if (vector? tags) (vector->list tags) '())))
                  " · ")))
    (layout-row (sub "-row")
      `((gap . 14) (align . "center") (padding . #(6 11 6 11)) (height . ,row-height) (shrink . 0))
      (list `((key . ,key) (kind . "rect") (order . -1) (input . #t) (input_role . "button")
              (color . ,(if selected? selected-fill clear))
              (states . ((hover . ((color . ,(if selected? selected-fill
                                                 (theme-color 'surface-raised)))))
                         (focus . ((color . ,selected-fill)))))
              (layout . ((position . "absolute") (left . 0) (top . 0) (right . 0) (bottom . 0)))))
      (label (sub "-state") (or (task-field task "state") "") #:size (size 'small)
             #:color (theme-color 'primary) #:style '((width . 64) (shrink . 0)))
      (layout-column (sub "-info") '((gap . 4) (grow . 1) (basis . 0))
        (label (sub "-title") (or (task-field task "title") "") #:size (size 'larger))
        (and (not (string-null? detail))
             (label (sub "-detail") detail #:color (theme-color 'text-muted))))
      (icon (sub "-play") "play_arrow" "▶" (theme-color 'primary)))))

(define (card-width model) (max 320 (min 840 (- (width model) 48))))
(define (card-height model)
  (max 320 (min (if (on-break? model) 520 820) (- (height model) 48))))
(define (list-height model)
  (max row-height (- (card-height model) 436 (if (clockin-error model) 40 0))))

(define (task-list model)
  (let* ((matching (clockin-matching model))
         (rows (take matching (min max-rows (length matching))))
         (filter-name (or (task-field (clockin-snapshot model) "filter") "@work")))
    (with-scroll
     (apply layout-scroll "clockin-list" `((gap . ,row-gap) (height . ,(list-height model)))
            (append
             (map (lambda (task index)
                    (task-row task index (= index (clockin-selected model))))
                  rows (iota (length rows)))
             (list (and (null? rows)
                        (label "clockin-empty"
                               (if (string-null? (clockin-query model))
                                   (format #f "No available tasks in ~a" filter-name)
                                   "No matching tasks")
                               #:color (theme-color 'text-muted) #:overflow "wrap"
                               #:style '((self . "center"))))
                   (and (> (length matching) max-rows)
                        (label "clockin-more"
                               (format #f "~a more — refine the search" (- (length matching) max-rows))
                               #:color (theme-color 'text-muted))))))
     "offset" (scroll-id model) #:pixels (scroll-top model))))

(define (duration-label seconds)
  (let ((minutes (inexact->exact (round (/ seconds 60)))))
    (if (>= minutes 60)
        (format #f "~ah ~am" (quotient minutes 60) (remainder minutes 60))
        (format #f "~am" minutes))))

;; ((DAY TAG SECONDS ROWS) ...) in first-seen order.
(define (report-groups rows)
  (define (key row) (cons (task-field row "day") (task-field row "tag")))
  (map (lambda (k)
         (let ((members (filter (lambda (row) (equal? (key row) k)) rows)))
           (list (car k) (cdr k)
                 (fold (lambda (row sum) (+ sum (task-field row "seconds"))) 0 members)
                 members)))
       (delete-duplicates (map key rows))))

(define (day-label day)
  (or (false-if-exception
       (let ((parsed (car (strptime "%Y-%m-%d" day))))
         (set-tm:hour parsed 12)
         (strftime "%A, %b %e" (cdr (mktime parsed)))))
      day))

(define (report-nodes model)
  (let ((message (cond ((report-loading model) "Loading time…")
                       ((report-error model))
                       ((null? (report model)) "No recorded time in this period.")
                       (else #f)))
        (primary (theme-color 'primary)))
    (apply layout-scroll "clockin-report" `((gap . 12) (height . ,(max 80 (- (card-height model) 225))))
           (cons
            (and message (label "clockin-report-status" message #:overflow "wrap"))
            (map (lambda (group g)
                   (match group
                     ((day tag seconds rows)
                      (let ((base (format #f "clockin-day-~a" g)))
                        (apply layout-column base '((gap . 8) (shrink . 0))
                               (layout-row (string-append base "-head") '((gap . 12))
                                 (label (string-append base "-name")
                                        (format #f "~a · ~a" (day-label day)
                                                (if (equal? tag "@work") "Work" "Personal"))
                                        #:size (size 'large) #:style '((grow . 1) (basis . 0)))
                                 (label (string-append base "-total") (duration-label seconds)
                                        #:size (size 'large) #:color primary))
                               (map (lambda (row r)
                                      (let ((key (format #f "~a-row-~a" base r))
                                            (title (task-field row "title"))
                                            (project (task-field row "project")))
                                        (layout-row key '((gap . 20) (padding . 12) (align . "center"))
                                          (layout-fill (string-append key "-bg") (with-alpha primary 0.07))
                                          (layout-column (string-append key "-info")
                                                         '((gap . 2) (grow . 1) (basis . 0))
                                            (label (string-append key "-title") title
                                                   #:size (size 'larger) #:overflow "wrap")
                                            (and (not (equal? project title))
                                                 (label (string-append key "-project") project
                                                        #:color (theme-color 'text-muted))))
                                          (label (string-append key "-time")
                                                 (duration-label (task-field row "seconds"))
                                                 #:size (size 'large) #:color primary))))
                                    rows (iota (length rows))))))))
                 (report-groups (report model))
                 (iota (length (report-groups (report model)))))))))

(define (picker model)
  (let* ((state (clockin-snapshot model))
         (filter-name (or (task-field state "filter") "@work")))
    (list
     (layout-row "clockin-counts" '((gap . 8) (align . "center"))
       (label "clockin-count"
              (format #f "~a of ~a available tasks" (length (clockin-matching model))
                      (length (available-tasks state)))
              #:color (theme-color 'text-muted) #:style '((grow . 1) (basis . 0)))
       (tab-strip "clockin-filters"
                  '(("clockin-filter-work" "Work" "work")
                    ("clockin-filter-personal" "Personal" "person"))
                  (string-append "clockin-filter-" (string-trim filter-name #\@))
                  240 #:small? #t))
     (field-nodes model "clockin-search" (search model) "search" "›""Search tasks, projects or tags"
                  #:autofocus? #t)
     (task-list model)
     (field-nodes model "clockin-add" (add-editor model) "add" "+"
                  (format #f "New task in ~a" filter-name))
     (let ((prefs (task-field state "prefs")))
       (define (pill key name pref)
         (button key name #t (if (eq? #f (task-field prefs pref)) 'surface-raised 'primary-soft)))
       (layout-row "clockin-prefs" '((gap . 8) (wrap . #t))
         (pill "clockin-pref-pomodoro" "Pomodoro on clock-in" "pomodoro-on-clock-in")
         (pill "clockin-pref-reminders" "Clock-in reminders" "clock-in-reminders"))))))

(define (actions model defer-minutes)
  (let ((state (clockin-snapshot model)))
    (apply layout-row "clockin-actions" '((gap . 8) (wrap . #t))
           (if (on-break? model)
               (list (button "clockin-stop-break" "End break & stop" #t 'surface-raised)
                     (map (lambda (node)
                            (if (equal? (assq-ref node 'key) "clockin-restart")
                                (acons 'autofocus #t node)
                                node))
                          (button "clockin-restart" "End break & restart" #t 'primary)))
               (list (button "clockin-submit"
                             (cond ((pending model) "Clocking in…")
                                   ((snapshot-clocked-in? state) "Switch task")
                                   (else "Clock in"))
                             (and (pair? (clockin-matching model)) (not (pending model)))
                             'primary)
                     (and (snapshot-clocked-in? state)
                          (button "clockin-clock-out" "Clock out" #t 'surface-raised))
                     (button "clockin-defer"
                             (if (positive? defer-minutes)
                                 (format #f "Defer ~a min (Esc)" defer-minutes)
                                 "Dismiss (Esc)")
                             #t 'surface-raised)
                     (and (snapshot-reminders? state)
                          (button "clockin-stop-reminders" "Stop reminders" #t 'surface-raised)))))))

(define (read-defer-minutes)
  (let ((home (getenv "HOME")) (config (getenv "XDG_CONFIG_HOME")))
    (cdr (parse-nudge-config
          (false-if-exception
           (call-with-input-file
               (string-append (or config (string-append home "/.config")) "/burl/shell.json")
             (@ (ice-9 textual-ports) get-string-all)))))))

(define (panel-nodes model)
  (set-shown! model (live-remaining (clockin-snapshot model) (panel-wall-ms)))
  (let* ((w (card-width model))
         (h (card-height model))
         (card (apply layout-column "clockin-card"
                      `((width . ,w) (height . ,h) (padding . 28) (gap . 12))
                      (append
                       (list (layout-fill "clockin-card-bg" (theme-color 'surface) #:input? #t)
                             (header model (panel-wall-ms)))
                       (if (on-break? model) (list (report-nodes model)) (picker model))
                       (list (list `((key . "clockin-rule") (kind . "rect")
                                     (color . ,(with-alpha (theme-color 'primary) 0.24))
                                     (layout . ((height . 1) (shrink . 0)))))
                             (and (clockin-error model)
                                  (label "clockin-error" (clockin-error model)
                                         #:color (theme-color 'danger) #:overflow "wrap"
                                         #:style '((max_height . 54))))
                             (actions model (defer model))))))
         (root (acons 'bounds (vector (quotient (inexact->exact (round (- (width model) w))) 2)
                                      (quotient (inexact->exact (round (- (height model) h))) 2)
                                      0 0)
                      (car card))))
    (list->vector
     (append
      (list `((key . "clockin-backdrop") (kind . "rect") (input . #t)
              (bounds . ,(vector 0 0 (width model) (height model)))
              (color . ,(with-alpha (theme-color 'background) 0.72))))
      (cons root (cdr card))
      (map (lambda (node) (if (assq 'parent node) node (acons 'parent "clockin-card" node)))
           (theme-frame "clockin-card" w h))))))

;;; Panel hooks for (hearth panel-host)

(define (make-panel _name) (make-clockin))
(define (panel-data _model) '((sensitive . #t) (surface . "clockin")))
(define (panel-viewport! model w h) (set-width! model w) (set-height! model h))
(define (panel-start! model send!) (request! model send! "refresh"))
(define (panel-worker-specs _model) (list (tasks-worker-spec "tasks")))
(define (panel-tick! model _now)
  (not (equal? (shown model) (live-remaining (clockin-snapshot model) (panel-wall-ms)))))
(define (panel-closed? model) (closed? model))
