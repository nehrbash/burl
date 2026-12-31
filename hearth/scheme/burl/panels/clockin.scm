(define-module (burl panels clockin)
  #:declarative? #f
  #:use-module (burl panel-kit)
  #:use-module (burl panel-view)
  #:use-module (burl tabs)
  #:use-module (burl task-nudge)
  #:use-module (burl tasks-worker)
  #:use-module (hearth theme)
  #:use-module (hearth view)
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
                 width height shown defer drawing)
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
  (defer defer set-defer!)
  (drawing drawing))

;; (burl task-nudge) looks these up at run time, which a record accessor, being
;; syntax, does not survive.
(define (clockin-snapshot model) (model-state model))
(define (clockin-set-defer! model minutes) (set-defer! model minutes))

(define (make-clockin)
  (%make-clockin #f (make-text-editor) (make-text-editor) 'search 0 0 0 #f #f
                 '() #f #f #f 0 '() #f 1920 1080 #f (read-defer-minutes) (make-panel-view)))

(define (clockin-reset! model)
  (set-search! model (make-text-editor))
  (set-add-editor! model (make-text-editor))
  (set-active! model 'search)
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

(define (perform model action send!)
  (match action
    ((or 'search 'add) (set-active! model action) #t)
    ('backdrop (and (not (on-break? model)) (dismiss! model)))
    (('pick index)
     (and (< index (length (clockin-matching model)))
          (begin (set-selected! model index) (choose! model send!))))
    ('submit (choose! model send!))
    ('clock-out (request! model send! "clock-out") #t)
    ('defer (dismiss! model))
    ('stop-reminders
     (when (snapshot-reminders? (clockin-snapshot model))
       (request! model send! "toggle-clock-in-reminders"))
     (signal! model 'stop-reminders)
     (set-closed! model #t)
     #t)
    ('stop-break
     (signal! model 'break-dismissed)
     (request! model send! "stop-pomodoro")
     #t)
    ('restart (end-break! model send!))
    (('toggle name) (request! model send! name) #t)
    (('filter filter) (request! model send! "set-filter" (cons 'filter filter)) #t)
    (_ #f)))

(define (panel-activate! model key send!)
  (let ((outcome (clockin-activate! model key send!)))
    (publish-close! model)
    outcome))

(define (clockin-activate! model key send!)
  (let ((action (match key
                  ;; The tab strip's keys are its own.
                  ("clockin-filter-work" '(filter "@work"))
                  ("clockin-filter-personal" '(filter "@personal"))
                  (_ (panel-view-action (drawing model) key)))))
    (and action (perform model action send!))))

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
       (let* ((searching? (eq? (active model) 'search))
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
        (field (panel-view-action (drawing model) (task-field message "key"))))
    (when (memq field '(search add)) (set-active! model field))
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
      (if (eq? (active model) 'add)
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

(define* (action-button caption action #:optional (tone 'surface-raised) #:key autofocus)
  (row #:press action #:autofocus autofocus #:fill tone #:hover tone #:focus 'accent
       #:lift (and action 1) #:radius 999 #:pad #(8 16 8 16) #:align "center"
       #:justify "center" #:shrink 0
    (text caption #:size 'larger #:focus 'background
          #:tone (cond ((eq? tone 'primary) 'on-primary) (action 'text) (else 'text-muted)))))

(define (header model now)
  (let* ((state (clockin-snapshot model))
         (pomodoro (task-field state "pomodoro"))
         (enabled? (eq? #t (task-field pomodoro "enabled")))
         (brass (theme-color 'primary))
         (break? (on-break? model))
         (remaining (countdown-text (live-remaining state now))))
    (row #:gap 16 #:align "center"
      (column #:width 92 #:height 92 #:shrink 0 #:justify "center" #:align "center"
        (embed (append (seal-nodes "clockin-seal" 0 0 92 brass 0.5)
                       (progress-nodes "clockin-progress" 0 0 92 8 2 (ring-value state now)
                                       (if break? (theme-color 'accent) brass)
                                       (vector (vector-ref brass 0) (vector-ref brass 1)
                                               (vector-ref brass 2) 0.12)))
               #:at #(0 0) #:width 92 #:height 92)
        (text (if enabled? remaining "FOCUS") #:size (if enabled? 20 13) #:family "Iosevka"))
      (column #:gap 6 #:grow 1 #:basis 0
        (text (if break? "REST & REFLECT" "CHOOSE YOUR TASK")
              #:size 'smaller #:tone 'primary #:spacing 2)
        (text (cond (break? "Take a break")
                    ((snapshot-clocked-in? state) "Switch your focus")
                    (else "Begin a focus session"))
              #:size 24 #:overflow "wrap")
        (text (cond (break? (format #f "Relax your hands. ~a remaining." remaining))
                    ((snapshot-clocked-in? state)
                     (format #f "Current: ~a" (or (task-field pomodoro "task") "")))
                    (else "Search tasks or projects, then press Enter to clock in."))
              #:tone 'text-muted)))))

(define (caret editor)
  (let ((text (editor-text editor)) (at (editor-cursor editor)))
    (string-append (substring text 0 at) "▏" (substring text at))))

(define (field model name editor glyph placeholder)
  (let ((active? (eq? (active model) name))
        (empty? (string-null? (editor-text editor))))
    (row #:input name #:autofocus (eq? name 'search) #:gap 8 #:align "center"
         #:pad #(10 14 10 14) #:shrink 0 #:fill 'surface-raised #:radius 14
      (icon glyph #:tone 'primary)
      (text (cond ((not empty?) (if active? (caret editor) (editor-text editor)))
                  (active? (string-append "▏" placeholder))
                  (else placeholder))
            #:tone (if empty? 'text-muted 'text) #:size 'larger #:grow 1 #:basis 0))))

(define (task-row task index selected?)
  (let* ((tags (task-field task "tags"))
         (detail (string-join
                  (filter (lambda (s) (and (string? s) (not (string-null? s))))
                          (cons (task-field task "project")
                                (if (vector? tags) (vector->list tags) '())))
                  " · ")))
    (row #:press (list 'pick index) #:gap 14 #:align "center" #:pad #(6 11 6 11)
         #:height row-height #:shrink 0 #:radius 14
         #:fill (and selected? 'row-selected)
         #:hover (if selected? 'row-selected 'surface-raised) #:focus 'row-selected
      (text (or (task-field task "state") "") #:size 'small #:tone 'primary #:width 64 #:shrink 0)
      (column #:gap 4 #:grow 1 #:basis 0
        (text (or (task-field task "title") "") #:size 'larger)
        (and (not (string-null? detail)) (text detail #:tone 'text-muted)))
      (icon "play_arrow" #:tone 'primary))))

(define (card-width model) (max 320 (min 840 (- (width model) 48))))
(define (card-height model)
  (max 320 (min (if (on-break? model) 520 820) (- (height model) 48))))
(define (list-height model)
  (max row-height (- (card-height model) 436 (if (clockin-error model) 40 0))))

(define (task-list model)
  (let* ((matching (clockin-matching model))
         (rows (take matching (min max-rows (length matching))))
         (filter-name (or (task-field (clockin-snapshot model) "filter") "@work")))
    (scroll #:gap row-gap #:height (list-height model)
      (map (lambda (task index)
             (task-row task index (= index (clockin-selected model))))
           rows (iota (length rows)))
      (and (null? rows)
           (text (if (string-null? (clockin-query model))
                     (format #f "No available tasks in ~a" filter-name)
                     "No matching tasks")
                 #:tone 'text-muted #:overflow "wrap" #:self "center"))
      (and (> (length matching) max-rows)
           (text (format #f "~a more — refine the search" (- (length matching) max-rows))
                 #:tone 'text-muted)))))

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

(define (report-row entry)
  (let ((title (task-field entry "title"))
        (project (task-field entry "project")))
    (row #:gap 20 #:pad 12 #:align "center" #:fill (tint 'primary 0.07) #:radius 14
      (column #:gap 2 #:grow 1 #:basis 0
        (text title #:size 'larger #:overflow "wrap")
        (and (not (equal? project title)) (text project #:tone 'text-muted)))
      (text (duration-label (task-field entry "seconds")) #:size 'large #:tone 'primary))))

(define (report-list model)
  (let ((message (cond ((report-loading model) "Loading time…")
                       ((report-error model))
                       ((null? (report model)) "No recorded time in this period.")
                       (else #f))))
    (scroll #:gap 12 #:height (max 80 (- (card-height model) 225))
      (and message (text message #:overflow "wrap"))
      (map (match-lambda
             ((day tag seconds rows)
              (column #:gap 8 #:shrink 0
                (row #:gap 12
                  (text (day-label day) " · " (if (equal? tag "@work") "Work" "Personal")
                        #:size 'large #:grow 1 #:basis 0)
                  (text (duration-label seconds) #:size 'large #:tone 'primary))
                (map report-row rows))))
           (report-groups (report model))))))

(define (picker model)
  (let* ((state (clockin-snapshot model))
         (filter-name (or (task-field state "filter") "@work"))
         (prefs (task-field state "prefs"))
         (pref (lambda (caption name action)
                 (action-button caption (list 'toggle action)
                                (if (eq? #f (task-field prefs name)) 'surface-raised 'primary-soft)))))
    (list
     (row #:gap 8 #:align "center"
       (text (length (clockin-matching model)) " of " (length (available-tasks state))
             " available tasks" #:tone 'text-muted #:grow 1 #:basis 0)
       (embed (tab-strip "clockin-filters"
                         '(("clockin-filter-work" "Work" "work")
                           ("clockin-filter-personal" "Personal" "person"))
                         (string-append "clockin-filter-" (string-trim filter-name #\@))
                         240 #:small? #t)))
     (field model 'search (search model) "search" "Search tasks, projects or tags")
     (task-list model)
     (field model 'add (add-editor model) "add" (format #f "New task in ~a" filter-name))
     (row #:gap 8 #:wrap #t
       (pref "Pomodoro on clock-in" "pomodoro-on-clock-in" "toggle-pomodoro-on-clock-in")
       (pref "Clock-in reminders" "clock-in-reminders" "toggle-clock-in-reminders")))))

(define (actions model)
  (let ((state (clockin-snapshot model)))
    (row #:gap 8 #:wrap #t
      (if (on-break? model)
          (list (action-button "End break & stop" 'stop-break)
                (action-button "End break & restart" 'restart 'primary #:autofocus #t))
          (list (action-button (cond ((pending model) "Clocking in…")
                                     ((snapshot-clocked-in? state) "Switch task")
                                     (else "Clock in"))
                               (and (pair? (clockin-matching model)) (not (pending model)) 'submit)
                               'primary)
                (and (snapshot-clocked-in? state) (action-button "Clock out" 'clock-out))
                (action-button (if (positive? (defer model))
                                   (format #f "Defer ~a min (Esc)" (defer model))
                                   "Dismiss (Esc)")
                               'defer)
                (and (snapshot-reminders? state)
                     (action-button "Stop reminders" 'stop-reminders)))))))

(define (read-defer-minutes)
  (let ((home (getenv "HOME")) (config (getenv "XDG_CONFIG_HOME")))
    (cdr (parse-nudge-config
          (false-if-exception
           (call-with-input-file
               (string-append (or config (string-append home "/.config")) "/burl/shell.json")
             (@ (ice-9 textual-ports) get-string-all)))))))

;; The theme's ornaments without its surface, which the card draws.
(define (ornaments key width height)
  (filter-map (lambda (node)
                (and (not (eqv? -100 (assq-ref node 'order)))
                     (if (equal? key (assq-ref node 'parent)) (alist-delete 'parent node) node)))
              (theme-frame key width height)))

;; A view's scroll cannot be told where to go.
(define (follow-selection model nodes)
  (list->vector
   (map (lambda (node)
          (if (equal? "scroll" (assq-ref (or (assq-ref node 'layout) '()) 'overflow))
              (acons 'scroll `((to . "offset") (id . ,(scroll-id model))
                               (pixels . ,(scroll-top model)))
                     node)
              node))
        (vector->list nodes))))

(define (panel-nodes model)
  (set-shown! model (live-remaining (clockin-snapshot model) (panel-wall-ms)))
  (let* ((w (card-width model))
         (h (card-height model))
         (nodes
          (panel-view-nodes! (drawing model) "clockin-backdrop"
            (column #:width (width model) #:height (height model) #:align "center"
                    #:justify "center" #:input 'backdrop #:fill (tint 'background 0.72)
              ;; Takes the clicks that would reach the backdrop.
              (column #:input 'card #:width w #:height h #:shrink 0 #:pad 28 #:gap 12
                      #:fill 'surface #:radius 14
                (header model (panel-wall-ms))
                (if (on-break? model) (report-list model) (picker model))
                (divider (tint 'primary 0.24))
                (and (clockin-error model)
                     (text (clockin-error model) #:tone 'danger #:overflow "wrap" #:max-height 54))
                (actions model)
                (embed (ornaments "clockin-card" w h) #:at #(0 0) #:width w #:height h)))
            #:focus? #f)))
    (if (on-break? model) nodes (follow-selection model nodes))))

;;; Panel hooks for (hearth panel-host)

(define (make-panel _name) (make-clockin))
(define (panel-data _model) '((sensitive . #t) (surface . "clockin")))
(define (panel-viewport! model w h) (set-width! model w) (set-height! model h))
(define (panel-start! model send!) (request! model send! "refresh"))
(define (panel-worker-specs _model) (list (tasks-worker-spec "tasks")))
(define (panel-tick! model _now)
  (not (equal? (shown model) (live-remaining (clockin-snapshot model) (panel-wall-ms)))))
(define (panel-closed? model) (closed? model))
