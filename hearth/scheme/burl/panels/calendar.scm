(define-module (burl panels calendar)
  #:declarative? #f
  #:use-module (burl agenda-worker)
  #:use-module (burl panel-kit)
  #:use-module (burl panel-view)
  #:use-module ((burl tokens) #:select (wash))
  #:use-module ((hearth ui) #:select (ui-field))
  #:use-module (hearth view)
  #:use-module ((hearth components) #:select (panel-body))
  #:use-module ((hearth controls) #:select (layout-fill layout-text))
  #:use-module (hearth theme)
  #:use-module (ice-9 match)
  #:use-module (srfi srfi-1)
  #:use-module (srfi srfi-9)
  #:export (field-of vector-items countdown-text month-grid shift-month upcoming-events week-days
            chip week-view
            make-calendar-ui calendar-ui-message! calendar-ui-activate! calendar-ui-tick!
            calendar-ui-nodes calendar-ui-escape!))

(define (field-of object key) (and (list? object) (ui-field object key)))

(define (vector-items value) (if (vector? value) (vector->list value) '()))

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

;;; Views

;; A button in the shape of these panels' own, which a pill is not.
(define* (chip label action #:key glyph (fill 'primary-soft) (ink 'text) tip (grow 0)
               (justify "center") (pad #(6 12 6 12)))
  (let ((fill (if action fill (tint fill 0.25)))
        (ink (if action ink (tint ink 0.4))))
    (row #:press action #:tip tip #:fill fill #:hover fill #:focus 'accent #:lift (and action 1)
         #:radius 14 #:pad pad #:gap 6 #:align "center" #:justify justify #:grow grow #:shrink 0
      (and glyph (icon glyph #:size 17 #:tone ink #:focus 'background))
      (and label (text label #:tone ink #:focus 'background)))))

(define (calendar-color event)
  (if (equal? (field-of event "calendar") "work") 'accent 'primary))

(define (washed tone alpha) (wash (theme-color tone) alpha))

(define (location event) (or (field-of event "location") ""))

(define (linked? event)
  (let ((link (field-of event "link")))
    (and (string? link) (not (string-null? link)))))

;; Keyed by its link, so a late press cannot join another meeting.
(define (join-chip event fill)
  (and (linked? event)
       (each (link (list (field-of event "link")) #:key link)
         (chip "Join" `(join ,link) #:fill fill #:ink 'on-primary))))

(define (small label . tone)
  (text label #:size 'smaller #:tone (if (pair? tone) (car tone) 'text-muted)))

(define following-rows 3)
(define max-day-events 12)

;; The next event with its countdown and join link, then what follows it.
(define (agenda-card events now-ms twelve-hour?)
  (let* ((upcoming (upcoming-events events now-ms))
         (next (and (pair? upcoming) (car upcoming)))
         (following (if next (cdr upcoming) '()))
         (today-end (day-end-ms now-ms 1))
         (all-day (filter (lambda (event)
                            (and (field-of event "allDay")
                                 (< (field-of event "start") today-end)
                                 (> (field-of event "end") (day-end-ms now-ms 0))))
                          events))
         (place (and next (car (string-split (location next) #\,))))
         (tone (if next (calendar-color next) 'text)))
    (column #:gap 8
      (column #:pad 12 #:fill (washed tone 0.12) #:radius 14
        (row #:gap 8 #:align "center"
          (and next (dot tone 10))
          (column #:grow 1 #:basis 0
            (text (if next (field-of next "title") "Nothing coming up")
                  #:size 'larger #:overflow "wrap")
            (small (cond ((not next) "No more events today")
                         ((string-null? place) (countdown-text next now-ms twelve-hour?))
                         (else (string-append (countdown-text next now-ms twelve-hour?)
                                              " · " place)))
                   (if (and next (<= (field-of next "start") now-ms)) tone 'text-muted)))
          (and next (join-chip next tone))))
      (and next (>= (field-of next "start") today-end) (small "No more events today"))
      (and (pair? all-day)
           (small (string-append "All day · "
                                 (string-join (map (lambda (e) (field-of e "title")) all-day)
                                              ", "))))
      (column #:gap 6
        (map (lambda (event)
               (let ((start (field-of event "start")))
                 (row #:gap 8 #:align "center"
                   (dot (calendar-color event) 6)
                   (text (if (>= start today-end)
                             (string-append (format-ms "%a %-d %b" start) "\n"
                                            (clock-label start twelve-hour?))
                             (clock-label start twelve-hour?))
                         #:size 'smaller #:tone 'text-muted #:overflow "wrap"
                         #:width 100 #:shrink 0)
                   (text (field-of event "title") #:size 'smaller #:grow 1 #:basis 0)
                   (let ((kind (cond ((linked? event) "videocam")
                                     ((not (string-null? (location event))) "location_on")
                                     (else #f))))
                     (and kind (icon kind #:size 14 #:tone 'text-muted))))))
             (take following (min following-rows (length following)))))
      (and (> (length following) following-rows)
           (small (format #f "+~a more upcoming" (- (length following) following-rows)))))))

(define (event-card event twelve-hour?)
  (column #:pad 12 #:fill (washed (calendar-color event) 0.1) #:radius 14
    (row #:gap 16 #:align "center"
      (text (if (field-of event "allDay")
                "All day"
                (string-append (clock-label (field-of event "start") twelve-hour?) "\n"
                               (clock-label (field-of event "end") twelve-hour?)))
            #:size 'larger #:overflow "wrap" #:width 125 #:shrink 0)
      (column #:gap 2 #:grow 1 #:basis 0
        (text (field-of event "title") #:size 'larger #:overflow "wrap")
        (text (if (string-null? (location event))
                  (field-of event "calendar")
                  (string-append (field-of event "calendar") " · " (location event)))
              #:tone 'text-muted #:overflow "wrap"))
      (join-chip event (calendar-color event)))))

;; The next seven days, day by day.
(define (week-view events now-ms twelve-hour?)
  (column #:gap 10
    (row #:align "center" #:gap 12
      (text "Next seven days" #:size 'large #:grow 1)
      (chip "Refresh" 'refresh))
    (column #:gap 10
      (map (match-lambda
             ((start . items)
              (column #:gap 6
                (text (format-ms "%A, %B %-d" start) #:size 'larger #:tone 'primary)
                (and (null? items) (text "Nothing scheduled" #:tone 'text-muted))
                (map (lambda (event) (event-card event twelve-hour?))
                     (take items (min max-day-events (length items)))))))
           (week-days events now-ms)))))

(define cell-width 42)
(define cell-height 30)

(define (month-cell cell)
  (let* ((today? (assq-ref cell 'today))
         (tone (cond (today? 'on-primary)
                     ((assq-ref cell 'weekend) 'accent)
                     (else 'text-muted))))
    (column #:width cell-width #:height cell-height #:align "center" #:justify "center" #:shrink 0
      (and today? (row #:at (vector (/ (- cell-width 28) 2) 1) #:width 28 #:height 28
                       #:radius 14 #:fill 'primary))
      (small (number->string (assq-ref cell 'day))
             (if (or today? (assq-ref cell 'in-month)) tone (tint tone 0.4))))))

(define (month-view month now-ms)
  (let ((cells (month-grid month now-ms))
        (clear (tint 'primary 0)))
    (column #:gap 4 #:width 312 #:shrink 0
      (row #:align "center" #:gap 4
        (chip #f '(month -1) #:glyph "chevron_left" #:tip "Previous month" #:fill clear)
        (chip (format-ms "%B %Y" (* 1000 (car (mktime (noon (car month) (cdr month) 1)))))
              'month-today #:ink 'primary #:fill clear #:grow 1)
        (chip #f '(month 1) #:glyph "chevron_right" #:tip "Next month" #:fill clear))
      (row #:gap 3
        (map (lambda (name index)
               (column #:width cell-width #:align "center"
                 (small name (if (memv index '(0 6)) 'accent 'text))))
             '("S" "M" "T" "W" "T" "F" "S") (iota 7)))
      (column #:gap 3
        (map (lambda (week)
               (row #:gap 3 (map month-cell (take (drop cells (* 7 week)) 7))))
             (iota 6))))))

;; The dashboard opens the tasks page on this key, so it cannot be a view's own.
(define (open-button)
  (let ((key "calendar-open"))
    (cons `((key . ,key) (kind . "group") (input . #t) (input_role . "button")
            (transitions . ((offset . 80)))
            (states . ((hover . ((offset . #(0 -1)))) (pressed . ((offset . #(0 1))))))
            (layout . ((direction . "row") (justify . "center") (padding . #(6 12 6 12))
                       (grow . 1))))
          (map (lambda (node) (acons 'parent key node))
               (append (layout-fill "calendar-open-fill" (theme-color 'primary-soft)
                                    #:states `((focus . ((color . ,(theme-color 'accent))))))
                       (layout-text "calendar-open-text" "Open calendar"))))))

;;; The calendar panel

(define-record-type <calendar-ui>
  (%make-calendar-ui client month week? now drawing closed?)
  calendar-ui?
  (client client)
  (month month set-month!)
  (week? week? set-week!)
  (now now set-now!)
  (drawing drawing)
  (closed? closed? set-closed!))

(define* (make-calendar-ui #:optional (now-ms (panel-wall-ms)))
  (%make-calendar-ui (make-agenda-client) #f #f now-ms (make-panel-view) #f))

(define (calendar-ui-message! model message)
  (agenda-client-message! (client model) message))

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

(define (perform! model action send)
  (define (request! request)
    (and (agenda-client-request! (client model) send request) #t))
  (match action
    (('month delta) (set-month! model (shift-month (current-month model) delta)) #t)
    ('month-today (set-month! model #f) #t)
    (('mode week?) (set-week! model week?) #t)
    (('join link) (request! `((action . "join") (link . ,link))))
    ('refresh (request! '((action . "refresh"))))))

(define (calendar-ui-activate! model key send)
  (if (equal? key "calendar-open")
      (perform! model '(mode #t) send)
      (panel-view-event! (drawing model) key
                         (lambda (action _message) (perform! model action send)))))

(define (calendar-ui-nodes model)
  (let* ((state (agenda-client-state (client model)))
         (agenda (field-of state "agenda"))
         (events (vector-items (field-of agenda "events")))
         (twelve-hour? (eq? #t (field-of state "twelve_hour")))
         (status (cond ((agenda-client-error (client model)))
                       ((not (list? agenda)) "Loading calendar…")
                       ((equal? (field-of agenda "source") "org")
                        "Emacs is unavailable; showing the org files")
                       (else #f))))
    (panel-view-nodes! (drawing model) "calendar-panel"
      (panel-body 740 #:gap 12
        (and status (text status #:tone 'text-muted #:overflow "wrap"))
        (if (week? model)
            (column #:gap 10
              (chip "Back to month" '(mode #f))
              (scroll #:max-height 560 (week-view events (now model) twelve-hour?)))
            (row #:gap 16 #:align "start"
              (month-view (current-month model) (now model))
              (column #:gap 8 #:grow 1 #:basis 0
                (text "AGENDA" #:tone 'primary #:size 'larger)
                (agenda-card events (now model) twelve-hour?)
                (embed (open-button)))))))))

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
