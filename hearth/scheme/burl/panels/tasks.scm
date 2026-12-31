(define-module (burl panels tasks)
  #:declarative? #f
  #:use-module (burl agenda-worker)
  #:use-module (burl panel-kit)
  #:use-module (burl panel-view)
  #:use-module (burl tabs)
  #:use-module ((burl tree) #:select (arc-path))
  #:use-module ((burl panels calendar) #:select (field-of vector-items chip week-view))
  #:use-module (hearth view)
  #:use-module ((hearth components) #:select (panel-body))
  #:use-module ((hearth controls) #:select (with-scroll))
  #:use-module (hearth theme)
  #:use-module (text-editor)
  #:use-module (ice-9 match)
  #:use-module (srfi srfi-1)
  #:use-module (srfi srfi-9)
  #:use-module (srfi srfi-13)
  #:export (task-groups live-remaining
            make-tasks-ui tasks-ui-message! tasks-ui-activate! tasks-ui-input!
            tasks-ui-tick! tasks-ui-nodes tasks-ui-stale?))

(define inactive-states '("DONE" "HOLD" "DELEGATED" "CANCELLED"))
(define max-groups 60)
(define max-rows 120)
(define max-field 512)
(define panel-width 960)
(define body-height 640)
(define row-estimate 44)
(define note-line-estimate 20)

;;; Pure views of the snapshot

(define (inactive? task) (and (member (field-of task "state") inactive-states) #t))

(define (tasks-of snapshot) (vector-items (field-of snapshot "tasks")))

;; Project groups in task order, then the projects without tasks. Each is
;; (KEY TITLE TASKS SECTIONS) and each section (AREA-KEY AREA TASKS), the
;; area-less section first.
(define (task-groups snapshot)
  (define (ordered-keys items key)
    (delete-duplicates (map (lambda (item) (field-of item key)) items)))
  (define tasks (tasks-of snapshot))
  (define (group key)
    (let* ((members (filter (lambda (task) (equal? key (field-of task "projectKey"))) tasks))
           (areas (delete-duplicates (cons "" (map (lambda (t) (or (field-of t "areaKey") ""))
                                                   members)))))
      (list key (field-of (car members) "project") members
            (map (lambda (area)
                   (let ((inside (filter (lambda (t) (equal? area (or (field-of t "areaKey") "")))
                                         members)))
                     (list area
                           (if (string-null? area) "" (or (field-of (car inside) "area") ""))
                           inside)))
                 areas))))
  (let ((keys (ordered-keys tasks "projectKey")))
    (append
     (map group keys)
     (filter-map (lambda (project)
                   (let ((key (field-of project "key")))
                     (and (not (member key keys))
                          (list key (field-of project "project") '() (list (list "" "" '()))))))
                 (vector-items (field-of snapshot "projects"))))))

(define (active-group groups)
  (let ((found (find (lambda (group)
                       (any (lambda (task) (equal? (field-of task "state") "ACTIVE"))
                            (caddr group)))
                     groups)))
    (if found (car found) "")))

(define (pomodoro-of snapshot) (field-of snapshot "pomodoro"))

(define (live-remaining snapshot now-ms)
  (let* ((pomodoro (pomodoro-of snapshot))
         (base (or (field-of pomodoro "remaining-seconds") 0))
         (generated (field-of snapshot "generated_at")))
    (if (and generated (or (field-of pomodoro "enabled") (field-of pomodoro "on-break")))
        (max 0 (inexact->exact (floor (- base (- (/ now-ms 1000) generated)))))
        base)))

(define (clock-text seconds)
  (format #f "~2,'0d:~2,'0d" (quotient seconds 60) (remainder seconds 60)))

(define (worked-text seconds)
  (let ((minutes (inexact->exact (floor (+ (/ seconds 60) 1/2)))))
    (if (>= minutes 60)
        (format #f "~ah ~am" (quotient minutes 60) (remainder minutes 60))
        (format #f "~am" minutes))))

;; Report rows grouped as (DAY TAG SECONDS ROWS), in row order.
(define (worklog-groups rows)
  (let ((keys (delete-duplicates
               (map (lambda (row) (cons (field-of row "day") (field-of row "tag"))) rows))))
    (map (lambda (key)
           (let ((inside (filter (lambda (row)
                                   (and (equal? (car key) (field-of row "day"))
                                        (equal? (cdr key) (field-of row "tag"))))
                                 rows)))
             (list (car key) (cdr key)
                   (fold (lambda (row sum) (+ sum (field-of row "seconds"))) 0 inside)
                   inside)))
         keys)))

;;; Model

(define-record-type <tasks-ui>
  (%make-tasks-ui client tab expanded selected project-open? editors field areas
                  nav scroll-count now closed? noted page-width drawing)
  tasks-ui?
  (client client)
  (page-width page-width set-page-width!) ; what the tabs have, across
  (tab tab set-tab!)
  (expanded expanded set-expanded!)
  (selected selected set-selected!)
  (project-open? project-open? set-project-open!)
  (editors editors set-editors!)
  ;; The id of the field being typed in: a group key or `project'.
  (field active-field set-active-field!)
  (areas areas set-areas!)
  (nav nav set-nav!)
  (scroll-count scroll-count set-scroll-count!) ; moves of the selection, to scroll after each
  (now now set-now!)
  (closed? closed? set-closed!)
  ;; The id of the task whose note is open, or #f.
  (noted noted set-noted!)
  (drawing drawing))

(define* (make-tasks-ui #:optional (now-ms (panel-wall-ms)))
  (%make-tasks-ui (make-agenda-client) "tasks" '() 0 #f '() #f '() '() 0 now-ms #f #f
                  (- panel-width (* 2 (theme-spacing 'panel))) (make-panel-view)))

(define (state model) (agenda-client-state (client model)))

(define (snapshot model)
  (let ((tasks (field-of (state model) "tasks")))
    (and (pair? tasks) tasks)))

(define (tasks-ui-message! model message)
  (and (agenda-client-message! (client model) message)
       (begin
         (set-selected! model (max 0 (min (selected model) (- (length (nav model)) 1))))
         #t)))

(define (tasks-ui-tick! model now-ms)
  (let* ((old (now model))
         (current (snapshot model))
         (changed?
          (or (not (= (quotient now-ms 60000) (quotient old 60000)))
              (and current (equal? (tab model) "tasks")
                   (not (= (live-remaining current now-ms) (live-remaining current old)))))))
    (set-now! model now-ms)
    changed?))

(define (request! model send action)
  (and (not (and (equal? (field-of action "action") "clock_in")
                 (agenda-client-pending? (client model) "clock_in")))
       (agenda-client-request! (client model) send action)
       #t))

(define (clock-in! model send task)
  (and task
       (not (inactive? task))
       (request! model send `((action . "clock_in") (id . ,(field-of task "id"))))))

(define (editor model id)
  (or (assoc-ref (editors model) id)
      (let ((new (make-text-editor)))
        (set-editors! model (acons id new (editors model)))
        new)))

;; TARGET is where a task goes, #f for the new-project field.
(define (submit! model id target send)
  (let ((title (string-trim-both (editor-text (editor model id)))))
    (and (not (string-null? title))
         (request! model send
                   (if target
                       `((action . "add_task") (target . ,target) (title . ,title))
                       `((action . "add_project") (title . ,title))))
         (begin
           (editor-set-text! (editor model id) "")
           (unless target (set-project-open! model #f))
           #t))))

(define (show-tab! model name send)
  (set-tab! model name)
  (cond ((equal? name "calendar") (request! model send '((action . "refresh"))))
        ((member name '("today" "thisweek"))
         (request! model send `((action . "report") (period . ,name)))))
  #t)

(define (perform! model action send)
  (match action
    (('tab name) (show-tab! model name send))
    (('send . request) (request! model send request))
    (('toggle group open?)
     (set-expanded! model (assoc-set! (list-copy (expanded model)) group (not open?)))
     #t)
    (('area group area title)
     (let ((current (assoc-ref (areas model) group)))
       (set-areas! model
                   (assoc-set! (list-copy (areas model)) group
                               (and (not (and current (equal? (car current) area)))
                                    (cons area title)))))
     #t)
    ('project-field
     (set-project-open! model (not (project-open? model)))
     (set-active-field! model (and (project-open? model) 'project))
     #t)
    (('edit id _) (set-active-field! model id) #t)
    (('clock task) (clock-in! model send task))
    (('note id)
     (cond ((equal? id (noted model)) (set-noted! model #f))
           (else (set-noted! model id)
                 (request! model send `((action . "note") (id . ,id)))))
     #t)
    ;; The views of the calendar tab.
    (('join link) (request! model send `((action . "join") (link . ,link))))
    ('refresh (request! model send '((action . "refresh"))))
    (_ #f)))

;; The tab strips' keys are their own, outside the view.
(define tabs
  '(("tasks-tab-tasks" "Tasks" "checklist" (tab "tasks"))
    ("tasks-tab-calendar" "Calendar" "calendar_month" (tab "calendar"))
    ("tasks-tab-today" "Today" "today" (tab "today"))
    ("tasks-tab-thisweek" "This week" "schedule" (tab "thisweek"))))

(define filters
  '(("tasks-filter-work" "Work" "work" (send (action . "set_filter") (filter . "@work")))
    ("tasks-filter-personal" "Personal" "person"
     (send (action . "set_filter") (filter . "@personal")))))

(define (tasks-ui-activate! model key send)
  (let ((action (match (assoc key (append tabs filters))
                  ((_ _ _ action) action)
                  (#f (panel-view-action (drawing model) key)))))
    (and action (perform! model action send))))

(define (tasks-ui-stale? model message)
  (if (member (field-of message "event") '("text" "keypress"))
      (match (panel-view-action (drawing model) (field-of message "key"))
        (('edit . _) #t)
        (_ #f))
      #t))

(define (move-selection! model delta)
  (let ((count (length (nav model))))
    (and (positive? count)
         (begin
           (set-selected! model (max 0 (min (- count 1) (+ (selected model) delta))))
           (set-scroll-count! model (+ 1 (scroll-count model)))
           #t))))

(define (field-input! model id target message send)
  (let ((event (field-of message "event"))
        (name (field-of message "name")))
    (cond
      ((equal? event "press") (set-active-field! model id) #t)
      ((equal? event "text")
       (set-active-field! model id)
       (let ((value (field-of message "text")))
         (and (string? value) (editor-input! (editor model id) value max-field) #t)))
      ((not (equal? event "keypress")) #f)
      ((equal? name "Return") (submit! model id target send))
      ((equal? name "Escape")
       (set-active-field! model #f)
       (unless target (set-project-open! model #f))
       #t)
      (else
       (set-active-field! model id)
       (and (editor-key! (editor model id) message) #t)))))

(define (keyboard! model message send)
  (let ((name (field-of message "name")))
    (cond
      ((not (equal? (field-of message "event") "keypress")) #f)
      ((equal? name "Escape") (set-closed! model #t) #t)
      ((not (equal? (tab model) "tasks")) #f)
      ((equal? name "Up") (move-selection! model -1))
      ((equal? name "Down") (move-selection! model 1))
      ((equal? name "Return")
       (and (< (selected model) (length (nav model)))
            (clock-in! model send (list-ref (nav model) (selected model)))))
      (else #f))))

(define (tasks-ui-input! model message send)
  (match (panel-view-action (drawing model) (field-of message "key"))
    (('edit id target) (field-input! model id target message send))
    (_ (or (panel-view-event!
            (drawing model) message
            (lambda (action message)
              (match action
                (('hover index)
                 (and (equal? (field-of message "event") "hover_enter")
                      (not (= index (selected model)))
                      (begin (set-selected! model index) #t)))
                (_ #f))))
           (keyboard! model message send)))))

;;; Views

(define clear (tint 'surface 0))
(define ring-size 96)

(define (progress-ring fraction on-break? time label)
  (column #:width ring-size #:height ring-size #:shrink 0 #:align "center" #:justify "center" #:gap 4
    (path (arc-path 48 48 45 -90 360) ring-size ring-size 6 #:at #(0 0) #:tone 'primary-soft)
    (and (positive? fraction)
         (path (arc-path 48 48 45 -90 (* 360 (min 1 fraction))) ring-size ring-size 6
               #:at #(0 0) #:tone (if on-break? 'accent 'primary)))
    (text time #:size 22 #:overflow "clip")
    (text label #:size 'small #:tone 'primary #:overflow "clip")))

(define (pomodoro-card current now-ms)
  (let* ((pomodoro (pomodoro-of current))
         (enabled? (eq? #t (field-of pomodoro "enabled")))
         (on-break? (eq? #t (field-of pomodoro "on-break")))
         (clocked? (eq? #t (field-of pomodoro "clocked-in")))
         (total (or (field-of pomodoro "total-seconds") 0))
         (remaining (if current (live-remaining current now-ms) 0))
         (time (clock-text remaining))
         (button (lambda (glyph label action enabled?)
                   (chip label (and enabled? `(send (action . ,action))) #:glyph glyph))))
    (column #:pad 16 #:fill 'surface-raised #:radius 14
      (row #:gap 12 #:align "center"
        (progress-ring (if (positive? total) (/ remaining total) 0) on-break?
                       (if (or enabled? on-break?) time "—")
                       (cond (on-break? "REST") (enabled? "FOCUS") (else "OFF")))
        (column #:gap 8 #:grow 1 #:basis 0
          (text "TASK BREAK REMINDER" #:size 'small #:tone 'primary)
          (text (cond (on-break? (format #f "Rest now · break ends in ~a" time))
                      (enabled? (format #f "Next break in ~a" time))
                      (else "Reminders are off · your task clock is separate"))
                #:size 'smaller #:tone 'text-muted)
          (text (or (field-of pomodoro "task") "No Active Task") #:size 'larger #:overflow "wrap")
          (row
            (button (if enabled? "notifications_off" "notifications_active")
                    (if enabled? "Turn reminders off" "Enable break reminders")
                    "toggle_break_reminders" #t))
          (row #:gap 8
            (button "pause" "Clock out" "clock_out" clocked?)
            (button "check_circle" "Done" "mark_done" clocked?)
            (button (if on-break? "play_arrow" "coffee")
                    (if on-break? "End break" "Take a break")
                    (if on-break? "end_break" "start_break") #t)))))))

(define (input-field model id target placeholder)
  (let* ((current (editor model id))
         (content (editor-text current))
         (active? (equal? id (active-field model)))
         (cursor (editor-cursor current))
         (shown (cond ((string-null? content) (string-append (if active? "|" "") placeholder))
                      (active? (string-append (substring content 0 cursor) "|"
                                              (substring content cursor)))
                      (else content))))
    ;; No press: the host would take Return and space away from the text.
    (row #:input `(edit ,id ,target) #:fill 'surface-raised #:radius 14 #:pad #(8 12 8 12)
         #:gap 8 #:align "center"
      (icon "add" #:tone 'primary)
      (text shown #:tone (if (string-null? content) 'text-muted 'text)
            #:grow 1 #:basis 0 #:min-height 20))))

(define (state-tone state)
  (cond ((equal? state "ACTIVE") 'primary)
        ((equal? state "TODO") 'accent)
        ((member state inactive-states) 'text-muted)
        (else 'text)))

(define (row-button glyph label action)
  (chip #f action #:glyph glyph #:tip label #:fill clear #:ink 'text-muted #:pad #(4 6 4 6)))

(define (task-row task index selected?)
  (let* ((off? (inactive? task))
         (id (field-of task "id"))
         (dim (lambda (tone) (if off? (tint tone 0.5) tone)))
         (fill (if selected? 'primary-soft clear))
         (set-state (lambda (glyph label state)
                      (row-button glyph label
                                  `(send (action . "set_state") (id . ,id) (state . ,state))))))
    (row #:gap 8 #:pad #(0 0 0 12)
      (row #:width 1 #:shrink 0 #:fill (tint 'primary 0.4))
      (row #:press (and (not off?) `(clock ,task)) #:input (and (not off?) `(hover ,index))
           #:fill fill #:hover fill #:focus 'primary-soft #:radius 14
           #:align "center" #:gap 8 #:grow 1 #:basis 0 #:pad #(6 12 6 12)
        (text (field-of task "state") #:size 'small #:tone (dim (state-tone (field-of task "state")))
              #:width 96 #:shrink 0)
        (text (field-of task "title") #:tone (dim 'text) #:overflow "wrap" #:grow 1 #:basis 0)
        (map (lambda (tag)
               (column #:pad #(2 8 2 8) #:fill 'primary-soft #:radius 14
                 (text tag #:size 'small #:tone (dim 'text))))
             (vector-items (field-of task "tags")))
        (and (eq? #t (field-of task "note")) (row-button "description" "Note" `(note ,id)))
        (if off?
            (set-state "restart_alt" "Resume" "TODO")
            (list (set-state "check_circle" "Done" "DONE") (set-state "pause_circle" "Hold" "HOLD")))
        (row-button "archive" "Archive" `(send (action . "archive") (id . ,id)))))))

;; The open note's text, or #f until it arrives.
(define (note-text model)
  (let ((note (field-of (state model) "note")))
    (and (equal? (field-of note "id") (noted model)) (field-of note "text"))))

(define (note-view model)
  (column #:pad #(0 12 8 32)
    (native `((kind . "document") (format . "org") (markup . ,(or (note-text model) "Loading…"))
              (font_size . ,(theme-font-size 'normal)) (input . #t)))))

;; The group list, where its selected row lies down it, and what Up and Down act on.
(define (group-views model current)
  (let* ((groups (task-groups current))
         (default (active-group groups))
         (visible (take groups (min max-groups (length groups))))
         (listed '())
         (count 0)
         (offset 0)
         (selected-offset 0)
         (hidden 0))
    (define (entry task)
      (and (or (< count max-rows) (begin (set! hidden (+ 1 hidden)) #f))
           (let* ((index count)
                  (noted? (equal? (field-of task "id") (noted model))))
             (set! count (+ 1 count))
             (set! listed (cons task listed))
             (when (= index (selected model)) (set! selected-offset offset))
             (set! offset (+ offset row-estimate
                             (if noted?
                                 (* note-line-estimate
                                    (+ 1 (string-count (or (note-text model) "") #\newline)))
                                 0)))
             (list index noted? task))))
    ;; Org ids can be copied with their heading, so a repeat gets its own key.
    (define (keyed entries)
      (let loop ((entries entries) (seen '()) (out '()))
        (match entries
          (() (reverse out))
          (((and entry (_ _ task)) . rest)
           (let* ((id (field-of task "id"))
                  (before (count-if (lambda (other) (equal? other id)) seen)))
             (loop rest (cons id seen)
                   (cons (cons (if (zero? before) id (format #f "~a#~a" id before)) entry) out)))))))
    (define (section key area)
      (match area
        ((area-key area-title items)
         (let ((picked (assoc-ref (areas model) key))
               (rows (keyed (filter-map entry items))))
           (column #:gap 8
             (and (not (string-null? area-title))
                  (chip area-title `(area ,key ,area-key ,area-title) #:fill clear
                        #:ink (if (and picked (equal? (car picked) area-key)) 'accent 'primary)
                        #:justify "start"))
             (each (item rows #:key (car item))
               (match item
                 ((_ index noted? task)
                  (column #:gap 8
                    (task-row task index (= index (selected model)))
                    (and noted? (note-view model)))))))))))
    (define (group entry)
      (match entry
        ((key title tasks sections)
         (let* ((title (if (string-null? (or title "")) "Inbox" title))
                (open? (let ((override (assoc key (expanded model))))
                         (if override (cdr override) (equal? key default))))
                (done (count-if (lambda (t) (member (field-of t "state") '("DONE" "CANCELLED")))
                                tasks))
                (area (assoc-ref (areas model) key)))
           (set! offset (+ offset row-estimate))
           (column #:gap 8
             (chip (format #f "~a   ~a/~a" title done (length tasks)) `(toggle ,key ,open?)
                   #:glyph (if open? "expand_more" "chevron_right")
                   #:fill (tint 'primary 0.07) #:ink 'primary #:justify "start")
             (row #:height 1 #:shrink 0 #:fill (tint 'bark 0.6))
             (and open?
                  (column #:gap 8 #:enter 350
                    (map-in-order (lambda (area) (section key area)) sections)
                    (begin
                      (set! offset (+ offset row-estimate))
                      (input-field model key (if area (car area) key)
                                   (format #f "Add task to ~a…" (if area (cdr area) title)))))))))))
    (let ((views (map-in-order (lambda (entry) (cons (car entry) (group entry))) visible)))
      (set-nav! model (reverse listed))
      (values
       (list (each (view views #:key (car view)) (cdr view))
             (and (or (positive? hidden) (> (length groups) max-groups))
                  (text (format #f "~a tasks and ~a projects not shown"
                                hidden (max 0 (- (length groups) max-groups)))
                        #:tone 'text-muted)))
       (max 0 (- selected-offset 100))))))

(define (count-if predicate items)
  (fold (lambda (item sum) (if (predicate item) (+ sum 1) sum)) 0 items))

(define (tasks-view model current)
  (define filter-name (field-of current "filter"))
  (call-with-values (lambda () (group-views model current))
    (lambda (groups offset)
      (values
       (list
        (pomodoro-card current (now model))
        (row #:gap 8 #:align "center"
          (text (format #f "Projects · ~a tasks"
                        (or (field-of (field-of current "counts") "total") 0))
                #:size 'larger #:grow 1 #:basis 0)
          (embed (tab-strip "tasks-filters" (map (lambda (entry) (take entry 3)) filters)
                            (and (string? filter-name)
                                 (string-append "tasks-filter-" (string-trim filter-name #\@)))
                            240 #:small? #t)
                 #:shrink 0)
          (chip "+ Project" 'project-field
                #:fill (if (project-open? model) 'primary-soft 'surface-raised)))
        (and (project-open? model)
             (input-field model 'project #f (format #f "New project in ~a…" filter-name)))
        groups)
       offset))))

(define (report-view model period)
  (let* ((report (field-of (field-of (state model) "reports") period))
         (rows (vector-items (field-of report "rows")))
         (loading? (or (not report) (eq? #t (field-of report "loading"))))
         (failure (field-of report "error"))
         (groups (worklog-groups rows)))
    (define (day-title day tag)
      (let ((ms (iso->ms day)))
        (string-append (if ms (strftime "%A, %b %-d" (localtime (quotient ms 1000))) day)
                       " · " (if (equal? tag "@work") "Work" "Personal"))))
    (define (entry row-data)
      (let ((title (field-of row-data "title")) (project (field-of row-data "project")))
        (column #:pad 12 #:fill (tint 'primary 0.07) #:radius 14
          (row #:gap 20 #:align "center"
            (column #:grow 1 #:basis 0
              (text title #:size 'larger #:overflow "wrap")
              (and (not (equal? project title))
                   (text project #:tone 'text-muted #:overflow "wrap")))
            (text (worked-text (field-of row-data "seconds")) #:size 'large #:tone 'primary)))))
    (list
     (and (or loading? (string? failure) (null? groups))
          (text (cond (loading? "Loading time…")
                      ((string? failure) failure)
                      (else "No recorded time in this period."))
                #:overflow "wrap"))
     (map (match-lambda
            ((day tag seconds items)
             (column #:gap 8
               (row #:gap 12
                 (text (day-title day tag) #:size 'large #:grow 1 #:basis 0)
                 (text (worked-text seconds) #:size 'large #:tone 'primary))
               (map entry (take items (min 60 (length items)))))))
          (take groups (min 20 (length groups)))))))

(define (scrolled nodes count pixels)
  "NODES with the list scrolled PIXELS down, once for each COUNT."
  (list->vector
   (map (lambda (node)
          (if (equal? "scroll" (and=> (assq-ref node 'layout)
                                      (lambda (layout) (assq-ref layout 'overflow))))
              (car (with-scroll (list node) "offset" count #:pixels pixels))
              node))
        (vector->list nodes))))

;; The renderer copies from the focused node, and a view cannot say what.
(define (copyable model nodes)
  (list->vector
   (map (lambda (node)
          (match (panel-view-action (drawing model) (assq-ref node 'key))
            (('edit id _)
             (acons 'clipboard_text (editor-text (editor model id)) node))
            (_ node)))
        (vector->list nodes))))

(define (tasks-ui-nodes model)
  (let ((current (snapshot model))
        (agenda (field-of (state model) "agenda"))
        (problem (agenda-client-error (client model)))
        (offset 0))
    (define body
      (begin
        ;; Up, Down and Return act only on a list that is shown.
        (unless (and current (equal? (tab model) "tasks")) (set-nav! model '()))
        (cond
          ((member (tab model) '("today" "thisweek")) (report-view model (tab model)))
          ((equal? (tab model) "calendar")
           (week-view (vector-items (field-of agenda "events")) (now model)
                      (eq? #t (field-of (state model) "twelve_hour"))))
          (current
           (call-with-values (lambda () (tasks-view model current))
             (lambda (views selected-offset)
               (set! offset selected-offset)
               views)))
          (else
           (let ((failure (field-of (state model) "tasks_error")))
             (text (if (string? failure) failure "Loading tasks…")
                   #:tone 'text-muted #:overflow "wrap"))))))
    (let ((nodes (panel-view-nodes! (drawing model) "tasks-panel"
                   (panel-body panel-width #:gap 12
                     (embed (tab-strip "tasks-tabs" (map (lambda (entry) (take entry 3)) tabs)
                                       (string-append "tasks-tab-" (tab model)) (page-width model)))
                     (and problem (text problem #:tone 'danger #:overflow "wrap"))
                     (scroll #:gap 12 #:max-height body-height body)))))
      (copyable model
                (if (positive? (scroll-count model))
                    (scrolled nodes (scroll-count model) offset)
                    nodes)))))

;;; Panel hooks for (hearth panel-host)

(export make-panel panel-nodes panel-data panel-message! panel-activate! panel-worker-specs
        panel-start! panel-visible! panel-input! panel-input-stale? panel-tick! panel-closed?
        panel-show-tab! panel-embed!)
;; Drawn as the page of a book, whose margins replace the panel's.
(define (panel-embed! model _x _y width _height) (set-page-width! model width))
(define (panel-show-tab! model name send!)
  (show-tab! model name (panel-send-to send! "agenda")))
(define (make-panel _name) (make-tasks-ui))
(define (panel-nodes model) (tasks-ui-nodes model))
(define (panel-data model) '((sensitive . #t) (surface . "tasks")))
(define (panel-worker-specs _model) (list (agenda-worker-spec "agenda" "tasks" "calendar")))
(define (refresh! model send!)
  (let ((send (panel-send-to send! "agenda")))
    (request! model send '((action . "refresh")))
    (request! model send '((action . "report") (period . "today")))
    (request! model send '((action . "report") (period . "thisweek")))))
(define (panel-start! model send!) (refresh! model send!))
;; The dashboard keeps its pages alive, so showing one again refreshes it.
(define (panel-visible! model visible? send!)
  (and visible? (refresh! model send!)))
(define (panel-message! model _worker message _send!) (tasks-ui-message! model message))
(define (panel-activate! model key send!)
  (tasks-ui-activate! model key (panel-send-to send! "agenda")))
(define (panel-input! model message _channel _epoch _applied _sequence send!)
  (tasks-ui-input! model message (panel-send-to send! "agenda")))
(define (panel-input-stale? model message) (tasks-ui-stale? model message))
(define (panel-tick! model _now) (tasks-ui-tick! model (panel-wall-ms)))
(define (panel-closed? model) (closed? model))
