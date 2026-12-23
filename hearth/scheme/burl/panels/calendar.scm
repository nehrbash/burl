(define-module (burl panels calendar)
  #:declarative? #f
  #:use-module (burl agenda-worker)
  #:use-module (burl icons)
  #:use-module (burl panel-kit)
  #:use-module (hearth ui)
  #:use-module (hearth controls)
  #:use-module (hearth theme)
  #:use-module (ice-9 match)
  #:use-module (srfi srfi-1)
  #:use-module (srfi srfi-9)
  #:export (with-alpha field-of vector-items icon-glyph icon-node pill-button card
            circle-commands local-day-start clock-label duration-span countdown-text
            month-grid shift-month upcoming-events week-days
            agenda-card-nodes week-agenda-nodes month-nodes
            make-calendar-ui calendar-ui-message! calendar-ui-activate! calendar-ui-tick!
            calendar-ui-nodes calendar-ui-escape!))

;;; Shared drawing

(define (field-of object key) (and (list? object) (ui-field object key)))

(define (vector-items value) (if (vector? value) (vector->list value) '()))

(define (with-alpha color alpha)
  (vector (vector-ref color 0) (vector-ref color 1) (vector-ref color 2) alpha))

;; #f until the glyph is part of the icon font.
(define (icon-glyph name)
  (false-if-exception (icon-text name)))

(define (icon-node key name size color)
  (let ((glyph (icon-glyph name)))
    (and glyph
         (list (acons 'font_family (icon-family #f)
                      (car (layout-text key glyph #:size size #:color color #:overflow "clip"
                                        #:style '((shrink . 0)))))))))

;; A button with an icon and/or a label. A button with only an icon shows
;; FALLBACK while the font lacks the glyph.
(define* (pill-button key #:key icon label fallback (enabled? #t) (fill (theme-color 'primary-soft))
                      (ink (theme-color 'text)) (size (theme-font-size 'normal))
                      (padding #(6 12 6 12)) (layout '()))
  (let* ((glyph (and icon (icon-node (string-append key "-icon") icon (+ size 4) ink)))
         (caption (or label (and (not glyph) fallback)))
         (dim (if enabled? ink (with-alpha ink 0.4))))
    (cons `((key . ,key) (kind . "group") (order . 3)
            (input . ,enabled?) (input_role . "button") (transitions . ((offset . 80)))
            (states . ((hover . ((offset . #(0 -1)))) (pressed . ((offset . #(0 1))))))
            (layout . ((direction . "row") (align . "center") (justify . "center")
                       (gap . 6) (padding . ,padding) (shrink . 0) ,@layout)))
          (map (lambda (node)
                 (if (assq 'parent node) node (acons 'parent key node)))
               (append
                (layout-fill (string-append key "-bg") (if enabled? fill (with-alpha fill 0.25))
                             #:states `((focus . ((color . ,(theme-color 'accent))))))
                (if glyph
                    (list (acons 'color dim (alist-delete 'color (car glyph))))
                    '())
                (if caption
                    (list `((key . ,(string-append key "-text")) (kind . "text") (order . 1)
                            (text . ,caption) (font_size . ,size) (color . ,dim)
                            (overflow . "ellipsis") (layout . ())))
                    '()))))))

(define (card key fill style . children)
  (apply layout-column key style (layout-fill (string-append key "-fill") fill) children))

(define (circle-commands cx cy radius)
  (let ((k (* radius 0.5523)))
    (vector (vector "M" cx (- cy radius))
            (vector "C" (+ cx k) (- cy radius) (+ cx radius) (- cy k) (+ cx radius) cy)
            (vector "C" (+ cx radius) (+ cy k) (+ cx k) (+ cy radius) cx (+ cy radius))
            (vector "C" (- cx k) (+ cy radius) (- cx radius) (+ cy k) (- cx radius) cy)
            (vector "C" (- cx radius) (- cy k) (- cx k) (- cy radius) cx (- cy radius))
            #("Z"))))

;;; Dates

(define (local-day-start seconds offset)
  (let ((tm (localtime seconds)))
    (set-tm:sec tm 0)
    (set-tm:min tm 0)
    (set-tm:hour tm 0)
    (set-tm:mday tm (+ (tm:mday tm) offset))
    (set-tm:isdst tm -1)
    (car (mktime tm))))

(define (format-ms format-string ms)
  (strftime format-string (localtime (quotient ms 1000))))

(define (clock-label ms twelve-hour?)
  (format-ms (if twelve-hour? "%-I:%M %p" "%H:%M") ms))

(define (duration-span minutes)
  (let ((hours (quotient minutes 60)) (rest (remainder minutes 60)))
    (cond ((< minutes 60) (format #f "~a min" minutes))
          ((positive? rest) (format #f "~a h ~a min" hours rest))
          (else (format #f "~a h" hours)))))

(define (minutes-up ms) (max 1 (quotient (+ ms 59999) 60000)))

(define (day-end-ms now-ms days)
  (* 1000 (local-day-start (quotient now-ms 1000) days)))

(define (countdown-text event now-ms twelve-hour?)
  (let ((start (field-of event "start")))
    (cond
      ((<= start now-ms)
       (format #f "now · ~a left" (duration-span (minutes-up (- (field-of event "end") now-ms)))))
      ((< start (day-end-ms now-ms 1))
       (format #f "in ~a" (duration-span (minutes-up (- start now-ms)))))
      ((< start (day-end-ms now-ms 2))
       (format #f "tomorrow ~a" (clock-label start twelve-hour?)))
      (else (string-append (format-ms "%a %-d %b" start) " · "
                           (clock-label start twelve-hour?))))))

;; (YEAR . MONTH) moved by DELTA months, MONTH counting from 1.
(define (shift-month month delta)
  (let ((index (+ (* 12 (car month)) (- (cdr month) 1) delta)))
    (cons (floor-quotient index 12) (+ 1 (floor-remainder index 12)))))

(define (noon year month day)
  (let ((tm (gmtime 0)))
    (set-tm:year tm (- year 1900))
    (set-tm:mon tm (- month 1))
    (set-tm:mday tm day)
    (set-tm:hour tm 12)
    (set-tm:isdst tm -1)
    (localtime (car (mktime tm)))))

;; The 42 cells, from a Sunday, of the six weeks showing MONTH.
(define (month-grid month now-ms)
  (let ((first (noon (car month) (cdr month) 1))
        (today (localtime (quotient now-ms 1000))))
    (map (lambda (index)
           (let ((tm (noon (car month) (cdr month) (+ 1 (- index (tm:wday first))))))
             `((day . ,(tm:mday tm))
               (in-month . ,(= (+ 1 (tm:mon tm)) (cdr month)))
               (weekend . ,(and (memv (tm:wday tm) '(0 6)) #t))
               (today . ,(and (= (tm:year tm) (tm:year today))
                              (= (tm:yday tm) (tm:yday today)))))))
         (iota 42))))

(define (upcoming-events events now-ms)
  (filter (lambda (event)
            (and (not (field-of event "allDay")) (> (field-of event "end") now-ms)))
          events))

;; Seven (START-MS . EVENTS) pairs from today.
(define (week-days events now-ms)
  (map (lambda (offset)
         (let ((start (day-end-ms now-ms offset))
               (end (day-end-ms now-ms (+ offset 1))))
           (cons start
                 (filter (lambda (event)
                           (and (< (field-of event "start") end) (> (field-of event "end") start)))
                         events))))
       (iota 7)))

;;; Agenda views
;; ACT registers an action under a name and returns the node key for it.

(define (size name) (theme-font-size name))
(define (muted) (theme-color 'text-muted))
(define (calendar-color name)
  (theme-color (if (equal? name "work") 'accent 'primary)))

(define (dot key diameter color)
  (list `((key . ,key) (kind . "path") (order . 2) (color . ,color)
          (bounds . ,(vector 0 0 diameter diameter))
          (path . ((commands . ,(circle-commands (/ diameter 2) (/ diameter 2) (/ diameter 2)))
                   (fill . #t)))
          (layout . ((width . ,diameter) (height . ,diameter) (shrink . 0))))))

(define (linked? event)
  (let ((link (field-of event "link")))
    (and (string? link) (not (string-null? link)))))

(define (join-button act name event fill)
  (pill-button (act (format #f "~a-~a" name (string-hash (field-of event "link") 100000000))
                    `((action . "join") (link . ,(field-of event "link"))))
               #:label "Join" #:fill fill #:ink (theme-color 'on-primary)))

(define (stack key gap . children)
  (apply layout-column key `((gap . ,gap) (grow . 1) (basis . 0)) children))

(define following-rows 3)

;; The next event with its countdown and join link, then what follows it.
(define (agenda-card-nodes act events now-ms twelve-hour?)
  (let* ((upcoming (upcoming-events events now-ms))
         (next (and (pair? upcoming) (car upcoming)))
         (following (if next (cdr upcoming) '()))
         (today-end (day-end-ms now-ms 1))
         (all-day (filter (lambda (event)
                            (and (field-of event "allDay")
                                 (< (field-of event "start") today-end)
                                 (> (field-of event "end") (day-end-ms now-ms 0))))
                          events))
         (place (and next (car (string-split (or (field-of next "location") "") #\,))))
         (color (if next (calendar-color (field-of next "calendar")) (theme-color 'text))))
    (layout-column "agenda" '((gap . 8))
      (card "agenda-next" (with-alpha color 0.12) '((padding . 12))
        (layout-row "agenda-next-row" '((gap . 8) (align . "center"))
          (and next (dot "agenda-next-dot" 10 color))
          (stack "agenda-next-text" 0
            (layout-text "agenda-next-title" (if next (field-of next "title") "Nothing coming up")
                         #:size (size 'larger) #:overflow "wrap")
            (layout-text "agenda-next-when"
                         (cond ((not next) "No more events today")
                               ((string-null? place) (countdown-text next now-ms twelve-hour?))
                               (else (string-append (countdown-text next now-ms twelve-hour?)
                                                    " · " place)))
                         #:size (size 'smaller)
                         #:color (if (and next (<= (field-of next "start") now-ms)) color (muted))))
          (and next (linked? next) (join-button act "join-next" next color))))
      (and next (>= (field-of next "start") today-end)
           (layout-text "agenda-none-today" "No more events today"
                        #:size (size 'smaller) #:color (muted)))
      (and (pair? all-day)
           (layout-text "agenda-all-day"
                        (string-append "All day · "
                                       (string-join (map (lambda (e) (field-of e "title")) all-day)
                                                    ", "))
                        #:size (size 'smaller) #:color (muted)))
      (apply layout-column "agenda-following" '((gap . 6))
             (map (lambda (event index)
                    (let ((key (format #f "agenda-row-~a" index))
                          (start (field-of event "start")))
                      (layout-row key '((gap . 8) (align . "center"))
                        (dot (string-append key "-dot") 6
                             (calendar-color (field-of event "calendar")))
                        (layout-text (string-append key "-time")
                                     (if (>= start today-end)
                                         (string-append (format-ms "%a %-d %b" start) "\n"
                                                        (clock-label start twelve-hour?))
                                         (clock-label start twelve-hour?))
                                     #:size (size 'smaller) #:color (muted) #:overflow "wrap"
                                     #:style '((width . 100) (shrink . 0)))
                        (layout-text (string-append key "-title") (field-of event "title")
                                     #:size (size 'smaller) #:style '((grow . 1) (basis . 0)))
                        (cond ((linked? event)
                               (icon-node (string-append key "-kind") "videocam" 14 (muted)))
                              ((not (string-null? (or (field-of event "location") "")))
                               (icon-node (string-append key "-kind") "location_on" 14 (muted)))
                              (else #f)))))
                  (take following (min following-rows (length following)))
                  (iota (min following-rows (length following)))))
      (and (> (length following) following-rows)
           (layout-text "agenda-more"
                        (format #f "+~a more upcoming" (- (length following) following-rows))
                        #:size (size 'smaller) #:color (muted))))))

(define max-day-events 12)

;; The next seven days, day by day.
(define (week-agenda-nodes act events now-ms twelve-hour?)
  (define (event-card key event)
    (card key (with-alpha (calendar-color (field-of event "calendar")) 0.1) '((padding . 12))
      (layout-row (string-append key "-row") '((gap . 16) (align . "center"))
        (layout-text (string-append key "-time")
                     (if (field-of event "allDay")
                         "All day"
                         (string-append (clock-label (field-of event "start") twelve-hour?) "\n"
                                        (clock-label (field-of event "end") twelve-hour?)))
                     #:size (size 'larger) #:overflow "wrap"
                     #:style '((width . 125) (shrink . 0)))
        (stack (string-append key "-text") 2
          (layout-text (string-append key "-title") (field-of event "title")
                       #:size (size 'larger) #:overflow "wrap")
          (layout-text (string-append key "-place")
                       (let ((place (or (field-of event "location") "")))
                         (if (string-null? place)
                             (field-of event "calendar")
                             (string-append (field-of event "calendar") " · " place)))
                       #:color (muted) #:overflow "wrap"))
        (and (linked? event)
             (join-button act (string-append "join-" key) event
                          (calendar-color (field-of event "calendar")))))))
  (layout-column "week" '((gap . 10))
    (layout-row "week-head" '((align . "center") (gap . 12))
      (layout-text "week-title" "Next seven days" #:size (size 'large) #:style '((grow . 1)))
      (pill-button (act "calendar-refresh" '((action . "refresh"))) #:label "Refresh"))
    (apply layout-column "week-days" '((gap . 10))
           (map (lambda (day index)
                  (let ((key (format #f "week-day-~a" index))
                        (items (cdr day)))
                    (apply layout-column key '((gap . 6))
                           (layout-text (string-append key "-date")
                                        (format-ms "%A, %B %-d" (car day))
                                        #:size (size 'larger) #:color (theme-color 'primary))
                           (if (null? items)
                               (layout-text (string-append key "-empty") "Nothing scheduled"
                                            #:color (muted))
                               '())
                           (map (lambda (event n)
                                  (event-card (format #f "~a-~a" key n) event))
                                (take items (min max-day-events (length items)))
                                (iota (min max-day-events (length items)))))))
                (week-days events now-ms)
                (iota 7)))))

(define cell-width 42)
(define cell-height 30)

(define (month-cell key cell)
  (let* ((today? (assq-ref cell 'today))
         (color (cond (today? (theme-color 'on-primary))
                      ((assq-ref cell 'weekend) (theme-color 'accent))
                      (else (muted))))
         (color (if (or today? (assq-ref cell 'in-month)) color (with-alpha color 0.4))))
    (layout-column key `((width . ,cell-width) (height . ,cell-height) (align . "center")
                         (justify . "center") (shrink . 0))
      (and today?
           (list `((key . ,(string-append key "-today")) (kind . "path") (order . -1)
                   (color . ,(theme-color 'primary)) (bounds . #(0 0 28 28))
                   (path . ((commands . ,(circle-commands 14 14 14)) (fill . #t)))
                   (layout . ((position . "absolute") (left . ,(/ (- cell-width 28) 2)) (top . 1)
                              (width . 28) (height . 28))))))
      (layout-text (string-append key "-day") (number->string (assq-ref cell 'day))
                   #:size (size 'smaller) #:color color #:overflow "clip"))))

(define (month-nodes act month now-ms)
  (let ((cells (month-grid month now-ms)))
    (layout-column "month" '((gap . 4) (width . 312) (shrink . 0))
      (layout-row "month-nav" '((align . "center") (gap . 4))
        (pill-button (act "month-previous" '(month -1)) #:icon "chevron_left" #:fallback "<"
                     #:fill (with-alpha (theme-color 'primary) 0))
        (pill-button (act "month-today" '(month-today))
                     #:label (format-ms "%B %Y" (* 1000 (car (mktime (noon (car month)
                                                                           (cdr month) 1)))))
                     #:ink (theme-color 'primary) #:fill (with-alpha (theme-color 'primary) 0)
                     #:layout '((grow . 1)))
        (pill-button (act "month-next" '(month 1)) #:icon "chevron_right" #:fallback ">"
                     #:fill (with-alpha (theme-color 'primary) 0)))
      (apply layout-row "month-weekdays" '((gap . 3))
             (map (lambda (name index)
                    (layout-column (format #f "month-weekday-~a" index)
                        `((width . ,cell-width) (align . "center"))
                      (layout-text (format #f "month-weekday-~a-name" index) name
                                   #:size (size 'smaller)
                                   #:color (if (memv index '(0 6))
                                               (theme-color 'accent)
                                               (theme-color 'text)))))
                  '("S" "M" "T" "W" "T" "F" "S") (iota 7)))
      (apply layout-column "month-weeks" '((gap . 3))
             (map (lambda (week)
                    (apply layout-row (format #f "month-week-~a" week) '((gap . 3))
                           (map (lambda (day)
                                  (let ((index (+ (* 7 week) day)))
                                    (month-cell (format #f "month-cell-~a" index)
                                                (list-ref cells index))))
                                (iota 7))))
                  (iota 6))))))

;;; The calendar panel

(define-record-type <calendar-ui>
  (%make-calendar-ui client month week? now actions closed?)
  calendar-ui?
  (client client)
  (month month set-month!)
  (week? week? set-week!)
  (now now set-now!)
  (actions actions set-actions!)
  (closed? closed? set-closed!))

(define* (make-calendar-ui #:optional (now-ms (panel-wall-ms)))
  (%make-calendar-ui (make-agenda-client) #f #f now-ms '() #f))

(define (calendar-ui-message! model message)
  (agenda-client-message! (client model) message))

(define (state model) (agenda-client-state (client model)))

(define (current-month model)
  (or (month model)
      (let ((tm (localtime (quotient (now model) 1000))))
        (cons (+ 1900 (tm:year tm)) (+ 1 (tm:mon tm))))))

;; #t when the minute, which the countdowns show, has changed.
(define (calendar-ui-tick! model now-ms)
  (let ((changed? (not (= (quotient now-ms 60000) (quotient (now model) 60000)))))
    (set-now! model now-ms)
    changed?))

(define (calendar-ui-escape! model)
  (if (week? model) (set-week! model #f) (set-closed! model #t))
  #t)

(define (calendar-ui-activate! model key send)
  (match (assoc-ref (actions model) key)
    (#f #f)
    (('month delta) (set-month! model (shift-month (current-month model) delta)) #t)
    (('month-today) (set-month! model #f) #t)
    (('mode week?) (set-week! model week?) #t)
    (action (and (agenda-client-request! (client model) send action) #t))))

(define (calendar-ui-nodes model)
  (let* ((registered '())
         (act (lambda (name action)
                (let ((key (string-append "calendar-" name)))
                  (set! registered (acons key action registered))
                  key)))
         (agenda (field-of (state model) "agenda"))
         (events (vector-items (field-of agenda "events")))
         (twelve-hour? (eq? #t (field-of (state model) "twelve_hour")))
         (problem (agenda-client-error (client model)))
         (status (cond (problem problem)
                       ((not (list? agenda)) "Loading calendar…")
                       ((equal? (field-of agenda "source") "org")
                        "Emacs is unavailable; showing the org files")
                       (else #f)))
         (nodes
          (layout-column "calendar-panel" `((width . ,720) (padding . 16) (gap . 12))
            (and status (layout-text "calendar-status" status #:color (muted) #:overflow "wrap"))
            (if (week? model)
                (layout-column "calendar-week" '((gap . 10))
                  (pill-button (act "back" '(mode #f)) #:label "Back to month")
                  (layout-scroll "calendar-scroll" '((max_height . 560))
                    (week-agenda-nodes act events (now model) twelve-hour?)))
                (layout-row "calendar-columns" '((gap . 16) (align . "start"))
                  (month-nodes act (current-month model) (now model))
                  (layout-column "calendar-agenda" '((gap . 8) (grow . 1) (basis . 0))
                    (layout-text "calendar-agenda-title" "AGENDA"
                                 #:color (theme-color 'primary) #:size (size 'larger))
                    (agenda-card-nodes act events (now model) twelve-hour?)
                    (pill-button (act "open" '(mode #t)) #:label "Open calendar")))))))
    (set-actions! model registered)
    (list->vector
     (cons `((key . "calendar-focus") (parent . "calendar-panel") (kind . "rect")
             (bounds . #(0 0 1 1)) (color . ,(theme-color 'surface)) (input . #t) (autofocus . #t))
           nodes))))

;;; Panel hooks for (hearth panel-host)

(export make-panel panel-nodes panel-data panel-message! panel-activate! panel-worker-specs
        panel-start! panel-input! panel-input-stale? panel-tick! panel-closed?)
;; Keys name their target, so one from an older scene cannot act on another.
(define (panel-input-stale? _model _message) #t)
(define (make-panel _name) (make-calendar-ui))
(define (panel-nodes model) (calendar-ui-nodes model))
(define (panel-data model) '((sensitive . #t) (surface . "calendar")))
(define (panel-worker-specs _model) (list (agenda-worker-spec "agenda" "calendar")))
(define (panel-start! model send!)
  (when (calendar-ui? model)
    (agenda-client-request! (client model) (panel-send-to send! "agenda")
                            '((action . "refresh")))))
(define (panel-message! model _worker message _send!) (calendar-ui-message! model message))
(define (panel-activate! model key send!)
  (calendar-ui-activate! model key (panel-send-to send! "agenda")))
(define (panel-input! model message _channel _epoch _applied _sequence _send!)
  (and (equal? (panel-field message "event") "keypress")
       (equal? (panel-field message "name") "Escape")
       (calendar-ui-escape! model)))
(define (panel-tick! model _now) (calendar-ui-tick! model (panel-wall-ms)))
(define (panel-closed? model) (and (calendar-ui? model) (closed? model)))
