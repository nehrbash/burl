(define-module (burl panels tasks)
  #:declarative? #f
  #:use-module (burl agenda-worker)
  #:use-module ((burl list-motion) #:select (faded))
  #:use-module (burl motion)
  #:use-module (burl panel-kit)
  #:use-module (burl tabs)
  #:use-module ((burl panels calendar)
                #:select (field-of vector-items with-alpha icon-glyph icon-node pill-button card
                          circle-commands week-agenda-nodes))
  #:use-module (hearth controls)
  #:use-module (hearth theme)
  #:use-module (text-editor)
  #:use-module (ice-9 match)
  #:use-module (srfi srfi-1)
  #:use-module (srfi srfi-9)
  #:use-module (srfi srfi-13)
  #:export (task-groups worklog-groups worked-text live-remaining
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
                  numbers row-numbers area-numbers targets actions rows nav scroll now closed?
                  grown noted page-width)
  tasks-ui?
  (client client)
  (page-width page-width set-page-width!) ; what the tabs have, across
  (tab tab set-tab!)
  (expanded expanded set-expanded!)
  (selected selected set-selected!)
  (project-open? project-open? set-project-open!)
  (editors editors set-editors!)
  (field active-field set-active-field!)
  (areas areas set-areas!)
  ;; Group key to a number that survives reordering, for keys under 128 bytes.
  (numbers numbers set-numbers!)
  ;; Row and area keys follow their task or area, so a late click cannot hit another.
  (row-numbers row-numbers set-row-numbers!)
  (area-numbers area-numbers set-area-numbers!)
  (targets targets set-targets!)
  (actions actions set-actions!)
  (rows rows set-rows!)
  (nav nav set-nav!)
  (scroll scroll set-scroll!)
  (now now set-now!)
  (closed? closed? set-closed!)
  ;; (GROUP . STATE) of each open group: pending, drawn, then when its rows set off.
  (grown grown set-grown!)
  ;; The id of the task whose note is open, or #f.
  (noted noted set-noted!))

(define* (make-tasks-ui #:optional (now-ms (panel-wall-ms)))
  (%make-tasks-ui (make-agenda-client) "tasks" '() 0 #f '() #f '() '() '(0) '(0) '() '() '() '()
                  0 now-ms #f '() #f (- panel-width 52)))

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
         (sprouting? (any (lambda (entry) (eq? (cdr entry) 'drawn)) (grown model)))
         (changed?
          (or sprouting?
              (not (= (quotient now-ms 60000) (quotient old 60000)))
              (and current (equal? (tab model) "tasks")
                   (not (= (live-remaining current now-ms) (live-remaining current old)))))))
    (set-now! model now-ms)
    (when sprouting?
      (set-grown! model (map (lambda (entry)
                               (if (eq? (cdr entry) 'drawn) (cons (car entry) now-ms) entry))
                             (grown model))))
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

(define (editor model key)
  (or (assoc-ref (editors model) key)
      (let ((new (make-text-editor)))
        (set-editors! model (acons key new (editors model)))
        new)))

(define (submit! model key send)
  (let* ((entry (assoc key (targets model)))
         (text (string-trim-both (editor-text (editor model key)))))
    (and entry
         (not (string-null? text))
         (let ((action (match (cdr entry)
                         (('project) `((action . "add_project") (title . ,text)))
                         (('task target)
                          `((action . "add_task") (target . ,target) (title . ,text))))))
           (and (request! model send action)
                (begin
                  (editor-set-text! (editor model key) "")
                  (when (equal? (cdr entry) '(project))
                    (set-project-open! model #f))
                  #t))))))

(define (show-tab! model name send)
  (set-tab! model name)
  (cond ((equal? name "calendar") (request! model send '((action . "refresh"))))
        ((member name '("today" "thisweek"))
         (request! model send `((action . "report") (period . ,name)))))
  #t)

(define (tasks-ui-activate! model key send)
  (if (assoc key (targets model))
      (begin (set-active-field! model key) #t)
      (match (assoc-ref (actions model) key)
        (#f #f)
        (('tab name) (show-tab! model name send))
        (('toggle group open?)
         (set-expanded! model (assoc-set! (list-copy (expanded model)) group (not open?)))
         #t)
        (('area group area title)
         (let ((current (assoc-ref (areas model) group)))
           (set-areas! model
                       (assoc-set! (list-copy (areas model)) group
                                   (if (and current (equal? (car current) area))
                                       #f
                                       (cons area title)))))
         #t)
        (('project-field)
         (set-project-open! model (not (project-open? model)))
         (set-active-field! model (and (project-open? model) "tasks-field-project"))
         #t)
        (('clock task) (clock-in! model send task))
        (('note id)
         (cond ((equal? id (noted model)) (set-noted! model #f))
               (else (set-noted! model id)
                     (request! model send `((action . "note") (id . ,id)))))
         #t)
        (('send action) (request! model send action)))))

(define (tasks-ui-stale? model message)
  (let ((key (field-of message "key")))
    (if (member (field-of message "event") '("text" "keypress"))
        (and (assoc key (targets model)) #t)
        #t)))

(define (move-selection! model delta)
  (let ((count (length (nav model))))
    (and (positive? count)
         (begin
           (set-selected! model (max 0 (min (- count 1) (+ (selected model) delta))))
           (set-scroll! model (+ 1 (scroll model)))
           #t))))

(define (field-input! model key message send)
  (let ((event (field-of message "event"))
        (name (field-of message "name")))
    (set-active-field! model key)
    (cond
      ((equal? event "text")
       (let ((value (field-of message "text")))
         (and (string? value) (editor-input! (editor model key) value max-field) #t)))
      ((not (equal? event "keypress")) #f)
      ((equal? name "Return") (submit! model key send))
      ((equal? name "Escape")
       (set-active-field! model #f)
       (when (equal? key "tasks-field-project") (set-project-open! model #f))
       #t)
      (else (and (editor-key! (editor model key) message) #t)))))

(define (tasks-ui-input! model message send)
  (let ((key (field-of message "key"))
        (event (field-of message "event"))
        (name (field-of message "name")))
    (cond
      ((assoc key (targets model)) (field-input! model key message send))
      ((equal? event "hover_enter")
       (let ((index (assoc-ref (rows model) key)))
         (and index (not (= index (selected model)))
              (begin (set-selected! model index) #t))))
      ((not (equal? event "keypress")) #f)
      ((equal? name "Escape") (set-closed! model #t) #t)
      ((not (equal? (tab model) "tasks")) #f)
      ((equal? name "Up") (move-selection! model -1))
      ((equal? name "Down") (move-selection! model 1))
      ((equal? name "Return")
       (and (< (selected model) (length (nav model)))
            (clock-in! model send (list-ref (nav model) (selected model)))))
      (else #f))))

;;; Nodes

(define (size name) (theme-font-size name))
(define (muted) (theme-color 'text-muted))
(define (surface) (theme-color 'surface-raised))
(define (clear) (with-alpha (theme-color 'surface) 0))

(define (rule key color style)
  (list `((key . ,key) (kind . "rect") (order . 1) (color . ,color) (layout . ,style))))

(define ring-size 96)

(define (arc-commands center radius fraction)
  (let ((steps (max 1 (inexact->exact (ceiling (* 64 fraction))))))
    (list->vector
     (map (lambda (step)
            (let ((angle (* 2 (acos -1) (/ (* fraction step) steps))))
              (vector (if (= step 0) "M" "L")
                      (+ center (* radius (sin angle)))
                      (- center (* radius (cos angle))))))
          (iota (+ steps 1))))))

(define (ring-path key commands color)
  (list `((key . ,key) (kind . "path") (order . 1) (color . ,color)
          (bounds . ,(vector 0 0 ring-size ring-size))
          (path . ((commands . ,commands) (fill . #f) (stroke . ((width . 6)))))
          (layout . ((position . "absolute") (left . 0) (top . 0)
                     (width . ,ring-size) (height . ,ring-size))))))

(define (progress-ring fraction on-break? time caption)
  (layout-column "tasks-ring" `((width . ,ring-size) (height . ,ring-size) (shrink . 0)
                                (align . "center") (justify . "center") (gap . 4))
    (ring-path "tasks-ring-track" (circle-commands 48 48 45) (theme-color 'primary-soft))
    (and (positive? fraction)
         (ring-path "tasks-ring-value" (arc-commands 48 45 (min 1 fraction))
                    (theme-color (if on-break? 'accent 'primary))))
    (layout-text "tasks-ring-time" time #:size 22 #:overflow "clip")
    (layout-text "tasks-ring-caption" caption #:size (size 'small)
                 #:color (theme-color 'primary) #:overflow "clip")))

(define (pomodoro-card act current now-ms)
  (let* ((pomodoro (pomodoro-of current))
         (enabled? (eq? #t (field-of pomodoro "enabled")))
         (on-break? (eq? #t (field-of pomodoro "on-break")))
         (clocked? (eq? #t (field-of pomodoro "clocked-in")))
         (total (or (field-of pomodoro "total-seconds") 0))
         (remaining (if current (live-remaining current now-ms) 0))
         (time (clock-text remaining))
         (button
          (lambda (name icon label action enabled)
            (pill-button (act name `(send ((action . ,action)))) #:icon icon #:label label
                         #:enabled? enabled))))
    (card "tasks-pomodoro" (surface) '((padding . 16))
      (layout-row "tasks-pomodoro-row" '((gap . 12) (align . "center"))
        (progress-ring (if (positive? total) (/ remaining total) 0) on-break?
                       (if (or enabled? on-break?) time "—")
                       (cond (on-break? "REST") (enabled? "FOCUS") (else "OFF")))
        (layout-column "tasks-pomodoro-text" '((gap . 8) (grow . 1) (basis . 0))
          (layout-text "tasks-pomodoro-title" "TASK BREAK REMINDER" #:size (size 'small)
                       #:color (theme-color 'primary))
          (layout-text "tasks-pomodoro-status"
                       (cond (on-break? (format #f "Rest now · break ends in ~a" time))
                             (enabled? (format #f "Next break in ~a" time))
                             (else "Reminders are off · your task clock is separate"))
                       #:size (size 'smaller) #:color (muted))
          (layout-text "tasks-pomodoro-task" (or (field-of pomodoro "task") "No Active Task")
                       #:size (size 'larger) #:overflow "wrap")
          (layout-row "tasks-pomodoro-toggle" '()
            (button "reminders" (if enabled? "notifications_off" "notifications_active")
                    (if enabled? "Turn reminders off" "Enable break reminders")
                    "toggle_break_reminders" #t))
          (layout-row "tasks-pomodoro-buttons" '((gap . 8))
            (button "clock-out" "pause" "Clock out" "clock_out" clocked?)
            (button "mark-done" "check_circle" "Done" "mark_done" clocked?)
            (button "break" (if on-break? "play_arrow" "coffee")
                    (if on-break? "End break" "Take a break")
                    (if on-break? "end_break" "start_break") #t)))))))

(define (input-field model key placeholder)
  (let* ((current (editor model key))
         (text (editor-text current))
         (active? (equal? key (active-field model)))
         (cursor (editor-cursor current))
         (shown (cond ((string-null? text) (string-append (if active? "|" "") placeholder))
                      (active? (string-append (substring text 0 cursor) "|"
                                              (substring text cursor)))
                      (else text))))
    (card (string-append key "-box") (surface) '((padding . #(8 12 8 12)))
      (layout-row (string-append key "-row") '((gap . 8) (align . "center"))
        (or (icon-node (string-append key "-add") "add" 18 (theme-color 'primary))
            (layout-text (string-append key "-add") "+" #:color (theme-color 'primary)))
        (list `((key . ,key) (kind . "text") (order . 1) (text . ,shown)
                (font_size . ,(size 'normal))
                (color . ,(if (string-null? text) (muted) (theme-color 'text)))
                (overflow . "ellipsis") (input . #t) (clipboard_text . ,text)
                (layout . ((grow . 1) (basis . 0) (min_height . 20)))))))))

(define (state-color state)
  (cond ((equal? state "ACTIVE") (theme-color 'primary))
        ((equal? state "TODO") (theme-color 'accent))
        ((member state inactive-states) (muted))
        (else (theme-color 'text))))

(define (task-row act key task selected?)
  (let* ((off? (inactive? task))
         (id (field-of task "id"))
         (dim (lambda (color) (if off? (with-alpha color 0.5) color)))
         (row-key (act key `(clock ,task)))
         (action (lambda (suffix icon fallback request)
                   (pill-button (act (string-append key "-" suffix) `(send ,request))
                                #:icon icon #:fallback fallback #:fill (clear)
                                #:ink (muted) #:padding #(4 6 4 6)))))
    (define (set-state suffix icon fallback state)
      (action suffix icon fallback `((action . "set_state") (id . ,id) (state . ,state))))
    (layout-row (string-append key "-line") '((gap . 8) (align . "stretch") (padding . #(0 0 0 12)))
      (rule (string-append key "-twig") (with-alpha (theme-color 'primary) 0.4)
            '((width . 1) (shrink . 0)))
      (cons `((key . ,row-key) (kind . "group") (input . ,(not off?)) (input_role . "button")
              (layout . ((direction . "row") (align . "center") (gap . 8) (grow . 1) (basis . 0)
                         (padding . #(6 12 6 12)))))
            (map (lambda (node)
                   (if (assq 'parent node) node (acons 'parent row-key node)))
                 (append
                  (layout-fill (string-append row-key "-bg")
                               (if selected? (theme-color 'primary-soft) (clear))
                               #:states `((focus . ((color . ,(theme-color 'primary-soft))))))
                  (layout-text (string-append key "-state") (field-of task "state")
                               #:size (size 'small) #:color (dim (state-color (field-of task "state")))
                               #:style '((width . 96) (shrink . 0)))
                  (layout-text (string-append key "-title") (field-of task "title")
                               #:color (dim (theme-color 'text)) #:overflow "wrap"
                               #:style '((grow . 1) (basis . 0)))
                  (append-map
                   (lambda (tag index)
                     (let ((tag-key (format #f "~a-tag-~a" key index)))
                       (card tag-key (theme-color 'primary-soft) '((padding . #(2 8 2 8)))
                         (layout-text (string-append tag-key "-text") tag #:size (size 'small)
                                      #:color (dim (theme-color 'text))))))
                   (vector-items (field-of task "tags"))
                   (iota (length (vector-items (field-of task "tags")))))
                  (if (eq? #t (field-of task "note"))
                      (pill-button (act (string-append key "-note") `(note ,id))
                                   #:icon "description" #:fallback "Note" #:fill (clear)
                                   #:ink (muted) #:padding #(4 6 4 6))
                      '())
                  (if off?
                      (set-state "resume" "restart_alt" "Resume" "TODO")
                      (append (set-state "done" "check_circle" "Done" "DONE")
                              (set-state "hold" "pause_circle" "Hold" "HOLD")))
                  (action "archive" "archive" "Archive"
                          `((action . "archive") (id . ,id)))))))))

(define (group-number! model key)
  (or (assoc-ref (numbers model) key)
      (let ((next (length (numbers model))))
        (set-numbers! model (acons key next (numbers model)))
        next)))

;; The open note's text, or #f until it arrives.
(define (note-text model)
  (let ((note (field-of (state model) "note")))
    (and (equal? (field-of note "id") (noted model)) (field-of note "text"))))

(define (note-nodes model key)
  (layout-column (string-append key "-note-body") '((padding . #(0 12 8 32)))
    (layout-document (string-append key "-note-text") "org" (or (note-text model) "Loading…")
                     #:links? #t)))

(define max-numbered 4000)

;; TABLE is (NEXT . ALIST); numbers are never reused, even once the alist is dropped.
(define (stable-number table key)
  (match table
    ((next . known)
     (let ((found (assoc-ref known key)))
       (if found
           (values found table)
           (values next
                   (cons (+ next 1)
                         (acons key next (if (< (length known) max-numbered) known '())))))))))

(define (row-number! model task)
  (call-with-values (lambda () (stable-number (row-numbers model) (field-of task "id")))
    (lambda (number table) (set-row-numbers! model table) number)))

(define (area-number! model key)
  (call-with-values (lambda () (stable-number (area-numbers model) key))
    (lambda (number table) (set-area-numbers! model table) number)))

(define grow-ms 900)

;; NODES of row INDEX in GROUP, sliding out from the twig while the group is new.
(define (grow-in model group index nodes)
  (let ((state (assoc-ref (grown model) group))
        (ms (+ 350 (* 30 (min index 10)))))
    (if (or (not state) (null? nodes) (and (number? state) (>= (- (now model) state) grow-ms)))
        nodes
        (let* ((away? (not (number? state)))
               (drawn (faded nodes away? ms))
               (line (car drawn)))
          (cons (append line `((offset . ,(vector (if away? -24 0) 0))
                               (transitions . ((offset . ,ms)))))
                (cdr drawn))))))

;; Records that GROUP is drawn, OPEN? or not.
(define (grow-group! model group open?)
  (let ((state (assoc-ref (grown model) group)))
    (cond ((not open?) (set-grown! model (alist-delete group (grown model))))
          ((and (not state) (not (motion-paused?)))
           (set-grown! model (acons group 'pending (grown model)))))))

(define (grow-drawn! model)
  (set-grown! model (map (lambda (entry)
                           (if (eq? (cdr entry) 'pending) (cons (car entry) 'drawn) entry))
                         (grown model))))

;; Returns the group list's nodes and records what Up, Down and typing act on.
(define (group-nodes model act current)
  (let* ((groups (task-groups current))
         (default (active-group groups))
         (visible (take groups (min max-groups (length groups))))
         (nav '())
         (row-keys '())
         (targets '())
         (count 0)
         (offset 0)
         (selected-offset 0)
         (hidden 0))
    (define (row task)
      (if (< count max-rows)
          (let* ((index count)
                 (number (row-number! model task))
                 (key (if (assoc (format #f "tasks-row-~a" number) row-keys)
                          (format #f "row-~a-~a" number index)
                          (format #f "row-~a" number))))
            (set! count (+ 1 count))
            (set! nav (cons task nav))
            (set! row-keys (acons (string-append "tasks-" key) index row-keys))
            (when (= index (selected model)) (set! selected-offset offset))
            (set! offset (+ offset row-estimate))
            (let ((line (task-row act key task (= index (selected model)))))
              (cond ((equal? (field-of task "id") (noted model))
                     (set! offset (+ offset (* note-line-estimate
                                               (+ 1 (string-count (or (note-text model) "")
                                                                  #\newline)))))
                     (append line (note-nodes model key)))
                    (else line))))
          (begin (set! hidden (+ 1 hidden)) '())))
    (define (group entry)
      (match entry
        ((key title tasks sections)
         (let* ((number (group-number! model key))
                (name (format #f "group-~a" number))
                (title (if (string-null? (or title "")) "Inbox" title))
                (open? (let ((override (assoc key (expanded model))))
                         (if override (cdr override) (equal? key default))))
                (done (count-if (lambda (t) (member (field-of t "state") '("DONE" "CANCELLED")))
                                tasks))
                (area (assoc-ref (areas model) key))
                (sprout 0)
                (field-key (string-append "tasks-field-" (number->string number))))
           (set! offset (+ offset row-estimate))
           (grow-group! model key open?)
           (apply layout-column (string-append "tasks-block-" name) '((gap . 8))
             (pill-button (act name `(toggle ,key ,open?))
                          #:icon (if open? "expand_more" "chevron_right")
                          #:label (format #f "~a~a   ~a/~a"
                                          (cond ((icon-glyph "expand_more") "")
                                                (open? "- ")
                                                (else "+ "))
                                          title done (length tasks))
                          #:fill (with-alpha (theme-color 'primary) 0.07)
                          #:ink (theme-color 'primary) #:layout '((justify . "start")))
             (rule (string-append "tasks-" name "-groove")
                   (with-alpha (theme-color 'bark) 0.6) '((height . 1) (shrink . 0)))
             (if open?
                 (append
                  (map-in-order
                       (lambda (section index)
                         (match section
                           ((area-key area-title items)
                            (let ((section-key
                                   (if (string-null? area-title)
                                       (format #f "~a-loose-~a" name index)
                                       (format #f "~a-area-~a" name
                                               (area-number! model (list key area-key))))))
                              (apply layout-column (string-append "tasks-section-" section-key)
                                     '((gap . 8))
                                (if (string-null? area-title)
                                    '()
                                    (pill-button
                                     (act section-key `(area ,key ,area-key ,area-title))
                                     #:label area-title #:fill (clear)
                                     #:ink (theme-color (if (and area (equal? (car area) area-key))
                                                            'accent
                                                            'primary))
                                     #:layout '((justify . "start"))))
                                (map-in-order
                                 (lambda (task)
                                   (let ((index sprout))
                                     (set! sprout (+ 1 sprout))
                                     (grow-in model key index (row task))))
                                 items))))))
                       sections (iota (length sections)))
                  (begin
                    (set! targets (acons field-key
                                         (list 'task (if area (car area) key))
                                         targets))
                    (set! offset (+ offset row-estimate))
                    (list (input-field model field-key
                                       (format #f "Add task to ~a…"
                                               (if area (cdr area) title))))))
                 '()))))))
    (let ((nodes (map-in-order group visible)))
      (set-nav! model (reverse nav))
      (set-rows! model row-keys)
      (set-targets! model (append targets (targets-of-project model)))
      (values
       (append nodes
               (if (or (positive? hidden) (> (length groups) max-groups))
                   (list (layout-text "tasks-truncated"
                                      (format #f "~a tasks and ~a projects not shown"
                                              hidden (max 0 (- (length groups) max-groups)))
                                      #:color (muted)))
                   '()))
       selected-offset))))

(define (count-if predicate items)
  (fold (lambda (item sum) (if (predicate item) (+ sum 1) sum)) 0 items))

(define (targets-of-project model)
  (if (project-open? model) '(("tasks-field-project" project)) '()))

(define (tasks-view model act current)
  (define filter-name (field-of current "filter"))
  (define (filter-tab name label icon)
    (list (act (string-append "filter-" (substring name 1))
               `(send ((action . "set_filter") (filter . ,name))))
          label icon))
  (call-with-values (lambda () (group-nodes model act current))
    (lambda (groups selected-offset)
      (values
       (append
        (list
         (pomodoro-card act current (now model))
         (layout-row "tasks-projects" '((gap . 8) (align . "center"))
           (layout-text "tasks-projects-title"
                        (format #f "Projects · ~a tasks"
                                (or (field-of (field-of current "counts") "total") 0))
                        #:size (size 'larger) #:style '((grow . 1) (basis . 0)))
           (tab-strip "tasks-filters"
                      (list (filter-tab "@work" "Work" "work")
                            (filter-tab "@personal" "Personal" "person"))
                      (and (string? filter-name)
                           (string-append "tasks-filter-" (string-trim filter-name #\@)))
                      240 #:small? #t)
           (pill-button (act "new-project" '(project-field)) #:label "+ Project"
                        #:fill (if (project-open? model) (theme-color 'primary-soft) (surface))))
         (if (project-open? model)
             (input-field model "tasks-field-project"
                          (format #f "New project in ~a…" filter-name))
             '()))
        groups)
       (max 0 (+ selected-offset -100))))))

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
    (define (entry key row)
      (let ((title (field-of row "title")) (project (field-of row "project")))
        (card key (with-alpha (theme-color 'primary) 0.07) '((padding . 12))
          (layout-row (string-append key "-row") '((gap . 20) (align . "center"))
            (layout-column (string-append key "-text") '((grow . 1) (basis . 0))
              (layout-text (string-append key "-title") title #:size (size 'larger) #:overflow "wrap")
              (and (not (equal? project title))
                   (layout-text (string-append key "-project") project #:color (muted)
                                #:overflow "wrap")))
            (layout-text (string-append key "-time") (worked-text (field-of row "seconds"))
                         #:size (size 'large) #:color (theme-color 'primary))))))
    (cons
     (and (or loading? (string? failure) (null? groups))
          (layout-text "report-status"
                       (cond (loading? "Loading time…")
                             ((string? failure) failure)
                             (else "No recorded time in this period."))
                       #:overflow "wrap"))
     (map (lambda (group index)
            (match group
              ((day tag seconds items)
               (let ((key (format #f "report-~a" index)))
                 (apply layout-column key '((gap . 8))
                   (layout-row (string-append key "-head") '((gap . 12))
                     (layout-text (string-append key "-day") (day-title day tag)
                                  #:size (size 'large) #:style '((grow . 1) (basis . 0)))
                     (layout-text (string-append key "-total") (worked-text seconds)
                                  #:size (size 'large) #:color (theme-color 'primary)))
                   (map (lambda (row n) (entry (format #f "~a-~a" key n) row))
                        (take items (min 60 (length items)))
                        (iota (min 60 (length items)))))))))
          (take groups (min 20 (length groups)))
          (iota (min 20 (length groups)))))))

(define tabs '(("tasks" "Tasks" "checklist") ("calendar" "Calendar" "calendar_month")
               ("today" "Today" "today") ("thisweek" "This week" "schedule")))

(define (tasks-ui-nodes model)
  (let* ((registered '())
         (act (lambda (name action)
                (let ((key (string-append "tasks-" name)))
                  (set! registered (acons key action registered))
                  key)))
         (current (snapshot model))
         (agenda (field-of (state model) "agenda"))
         (scroll-offset 0)
         (body
          (cond
            ((member (tab model) '("today" "thisweek")) (report-view model (tab model)))
            ((equal? (tab model) "calendar")
             (list (week-agenda-nodes act (vector-items (field-of agenda "events")) (now model)
                                      (eq? #t (field-of (state model) "twelve_hour")))))
            (current
             (call-with-values (lambda () (tasks-view model act current))
               (lambda (nodes offset)
                 (set! scroll-offset offset)
                 nodes)))
            (else
             (list (layout-text "tasks-waiting"
                                (let ((failure (field-of (state model) "tasks_error")))
                                  (if (string? failure) failure "Loading tasks…"))
                                #:color (muted) #:overflow "wrap")))))
         (problem (agenda-client-error (client model)))
         (scroller (apply layout-scroll "tasks-scroll" `((gap . 12) (max_height . ,body-height))
                          body))
         (nodes
          (layout-column "tasks-panel" `((width . ,panel-width) (padding . 26) (gap . 12))
            (tab-strip "tasks-tabs"
                       (map (lambda (entry)
                              (cons (act (string-append "tab-" (car entry)) `(tab ,(car entry)))
                                    (cdr entry)))
                            tabs)
                       (string-append "tasks-tab-" (tab model)) (page-width model))
            (and problem (layout-text "tasks-problem" problem #:color (theme-color 'danger)
                                      #:overflow "wrap"))
            (if (positive? (scroll model))
                (with-scroll scroller "offset" (scroll model) #:pixels scroll-offset)
                scroller))))
    (unless (and current (equal? (tab model) "tasks"))
      (set-targets! model '())
      (set-rows! model '())
      (set-nav! model '())
      (set-grown! model '()))
    (grow-drawn! model)
    (set-actions! model registered)
    (list->vector
     (cons `((key . "tasks-focus") (parent . "tasks-panel") (kind . "rect")
             (bounds . #(0 0 1 1)) (color . ,(theme-color 'surface)) (input . #t) (autofocus . #t))
           nodes))))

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
  (unless visible? (set-grown! model '()))
  (and visible? (refresh! model send!)))
(define (panel-message! model _worker message _send!) (tasks-ui-message! model message))
(define (panel-activate! model key send!)
  (tasks-ui-activate! model key (panel-send-to send! "agenda")))
(define (panel-input! model message _channel _epoch _applied _sequence send!)
  (tasks-ui-input! model message (panel-send-to send! "agenda")))
(define (panel-input-stale? model message) (tasks-ui-stale? model message))
(define (panel-tick! model _now) (tasks-ui-tick! model (panel-wall-ms)))
(define (panel-closed? model) (closed? model))
