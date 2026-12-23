(define-module (burl toasts)
  #:use-module (burl hypr-ipc)
  #:use-module (burl icons)
  #:use-module (burl panel-kit)
  #:use-module (burl tokens)
  #:use-module (hearth hub-client)
  #:use-module (hearth theme)
  #:use-module (hearth ui)
  #:use-module (ice-9 match)
  #:use-module (ice-9 regex)
  #:use-module (srfi srfi-1)
  #:use-module (srfi srfi-9)
  #:export (make-toast keyboard-toasts device-toast dnd-toast game-mode-toast focus-toast
            keep-awake-toast charger-toast battery-toast countdown-toast
            make-toast-queue toast-queue-ingest! toast-queue-tick! toast-queue-dismiss!
            toast-queue-visible toast-queue-ids toast-nodes rounded-path hit-rect run-toasts))

;; System toasts: what each event says, the on-screen queue, its woodland cards
;; and the layer controller that draws them.  `(burl session-worker)` produces
;; the events; `hearth run` starts the controller on a right-edge layer.

(define (field object key) (and (pair? object) (let ((e (assoc key object))) (and e (cdr e)))))
(define (items value) (if (vector? value) (vector->list value) '()))

;;; Events

(define* (make-toast title message icon #:key (type "info") (timeout-ms 0))
  `(("title" . ,title) ("message" . ,message) ("icon" . ,icon) ("type" . ,type)
    ("timeout_ms" . ,(cond ((not (zero? timeout-ms)) timeout-ms)
                           ((equal? type "warning") 7000)
                           ((equal? type "error") 10000)
                           (else 5000)))))

;; PREVIOUS and CURRENT are ((caps . BOOL) (num . BOOL) (layout . STRING)) or
;; #f before the first reading; WANTED? answers for a settings key.
(define (keyboard-toasts previous current wanted?)
  (define (changed key)
    (and previous current (not (equal? (assq-ref previous key) (assq-ref current key)))))
  (append
   (if (and (changed 'caps) (wanted? "capsLockChanged"))
       (list (if (assq-ref current 'caps)
                 (make-toast "Caps lock enabled" "Caps lock is currently enabled"
                             "keyboard_capslock_badge")
                 (make-toast "Caps lock disabled" "Caps lock is currently disabled"
                             "keyboard_capslock")))
       '())
   (if (and (changed 'num) (wanted? "numLockChanged"))
       (list (if (assq-ref current 'num)
                 (make-toast "Num lock enabled" "Num lock is currently enabled" "looks_one")
                 (make-toast "Num lock disabled" "Num lock is currently disabled" "timer_1")))
       '())
   (if (and (changed 'layout) (assq-ref previous 'layout) (assq-ref current 'layout)
            (wanted? "kbLayoutChanged"))
       (list (make-toast "Keyboard layout changed"
                         (string-append "Layout changed to: " (assq-ref current 'layout))
                         "keyboard"))
       '())))

;; KIND is "sink" or "source"; PREVIOUS the last default node name, or #f.
(define (device-toast kind previous name description)
  (and previous name (not (equal? previous name))
       (if (equal? kind "sink")
           (make-toast "Audio output changed" (string-append "Now using: " description) "volume_up")
           (make-toast "Audio input changed" (string-append "Now using: " description) "mic"))))

(define (dnd-toast on?)
  (if on?
      (make-toast "Do not disturb enabled" "Popup notifications are now disabled"
                  "do_not_disturb_on")
      (make-toast "Do not disturb disabled" "Popup notifications are now enabled"
                  "do_not_disturb_off")))

(define (game-mode-toast on?)
  (if on?
      (make-toast "Performance mode enabled" "Your performance preferences are active"
                  "rocket_launch")
      (make-toast "Performance mode disabled" "Desktop settings restored" "rocket_launch")))

(define (focus-toast on?)
  (if on?
      (make-toast "Focus mode on" "Gaps, rounding, animations, opacity off" "center_focus_strong")
      (make-toast "Focus mode off" "Window chrome restored" "center_focus_strong")))

(define (keep-awake-toast on?)
  (if on?
      (make-toast "Keep awake enabled" "Preventing sleep mode" "coffee")
      (make-toast "Keep awake disabled" "Normal power management" "coffee")))

(define (charger-toast plugged?)
  (if plugged?
      (make-toast "Charger plugged in" "Battery is charging" "power")
      (make-toast "Charger unplugged" "Battery is discharging" "power_off")))

;; A critical warning stays until the charger is connected.
(define (battery-toast level)
  (let ((critical? (eq? #t (assoc-ref level "critical"))))
    (make-toast (or (assoc-ref level "title") "Battery warning")
                (or (assoc-ref level "message") "Battery level is low")
                (or (assoc-ref level "icon") "battery_android_alert")
                #:type (if critical? "error" "warning")
                #:timeout-ms (if critical? -1 0))))

(define (countdown-toast seconds)
  (make-toast (format #f "Hibernating in ~a seconds" seconds) "Plug in a charger to cancel"
              "battery_android_alert" #:type "error" #:timeout-ms -1))

;;; Queue

(define exit-ms 220)
(define max-seen 64)
(define max-entries 16)

(define-record-type <entry>
  (make-entry toast phase since)
  entry?
  (toast entry-toast)
  ;; entering, shown or closing
  (phase entry-phase set-entry-phase!)
  (since entry-since set-entry-since!))

(define-record-type <queue>
  (%make-queue entries seen)
  queue?
  (entries queue-entries set-queue-entries!)
  (seen queue-seen set-queue-seen!))

(define (make-toast-queue) (%make-queue '() '()))

(define (entry-id entry) (field (entry-toast entry) "id"))
(define (toast-queue-ids queue) (map entry-id (queue-entries queue)))

(define (close-entry! entry now)
  (unless (eq? 'closing (entry-phase entry))
    (set-entry-phase! entry 'closing)
    (set-entry-since! entry now)))

;; STATE is the burl-session state: "toasts" oldest first and the ids of the
;; "sticky" ones still open.  WALL is epoch ms, NOW monotonic.  Returns #t when
;; the queue changed.
(define (toast-queue-ingest! queue state wall now)
  (let ((open (items (field state "sticky")))
        (changed #f))
    (for-each
     (lambda (toast)
       (let ((id (field toast "id")) (timeout (field toast "timeout_ms"))
             (created (field toast "created_ms")))
         (when (and (string? id) (not (member id (queue-seen queue))))
           (set-queue-seen! queue (let ((seen (cons id (queue-seen queue))))
                                    (take seen (min max-seen (length seen)))))
           ;; A replayed observation must not bring back expired toasts.
           (when (and (real? timeout)
                      (if (negative? timeout)
                          (member id open)
                          (and (real? created) (< (- wall created) timeout))))
             (set! changed #t)
             (let ((entries (cons (make-entry toast 'entering now) (queue-entries queue))))
               (set-queue-entries! queue (take entries (min max-entries (length entries)))))))))
     (items (field state "toasts")))
    (for-each (lambda (entry)
                (when (and (negative? (field (entry-toast entry) "timeout_ms"))
                           (not (member (entry-id entry) open))
                           (not (eq? 'closing (entry-phase entry))))
                  (set! changed #t)
                  (close-entry! entry now)))
              (queue-entries queue))
    changed))

(define (toast-queue-tick! queue now)
  (let ((changed #f))
    (for-each
     (lambda (entry)
       (let ((timeout (field (entry-toast entry) "timeout_ms")))
         (case (entry-phase entry)
           ((entering) (set-entry-phase! entry 'shown) (set! changed #t))
           ((shown) (when (and (positive? timeout) (>= (- now (entry-since entry)) timeout))
                      (close-entry! entry now)
                      (set! changed #t))))))
     (queue-entries queue))
    (let ((kept (remove (lambda (entry)
                          (and (eq? 'closing (entry-phase entry))
                               (>= (- now (entry-since entry)) exit-ms)))
                        (queue-entries queue))))
      (unless (= (length kept) (length (queue-entries queue)))
        (set-queue-entries! queue kept)
        (set! changed #t)))
    changed))

(define (toast-queue-dismiss! queue id now)
  (let ((entry (find (lambda (e) (equal? id (entry-id e))) (queue-entries queue))))
    (and entry (begin (close-entry! entry now) #t))))

;; (TOAST . PHASE) newest first.  MODE is the toasts.fullscreen setting.
(define (toast-queue-visible queue fullscreen? mode maximum)
  (let ((allowed (filter (lambda (entry)
                           (or (not fullscreen?)
                               (equal? mode "all")
                               (and (equal? mode "important")
                                    (member (field (entry-toast entry) "type") '("warning" "error")))))
                         (queue-entries queue))))
    (let loop ((rest allowed) (open 0) (kept '()))
      (cond ((null? rest) (reverse kept))
            ((eq? 'closing (entry-phase (car rest)))
             (loop (cdr rest) open (cons (cons (entry-toast (car rest)) 'closing) kept)))
            ((>= open maximum) (loop (cdr rest) open kept))
            (else (loop (cdr rest) (+ open 1)
                        (cons (cons (entry-toast (car rest)) (entry-phase (car rest))) kept)))))))

;;; Cards

(define card-width 420)
(define card-height 68)
(define card-gap 8)
(define margin 12)
(define slide (vector (+ card-width margin) 0))

(define (rounded-path width height radius)
  (let ((r (min radius (/ width 2) (/ height 2))))
    (vector (vector "M" r 0)
            (vector "L" (- width r) 0) (vector "Q" width 0 width r)
            (vector "L" width (- height r)) (vector "Q" width height (- width r) height)
            (vector "L" r height) (vector "Q" 0 height 0 (- height r))
            (vector "L" 0 r) (vector "Q" 0 0 r 0) #("Z"))))

(define (glyph name) (or (false-if-exception (icon-text name)) ""))

(define (plain text) (regexp-substitute/global #f "<[^>]*>" text 'pre 'post))

;; (BACKGROUND BORDER DISC DISC-INK INK) theme tokens per toast type.
(define (palette type)
  (cond ((equal? type "success") '(primary-soft primary primary on-primary text))
        ((equal? type "warning") '(primary surface surface text on-primary))
        ((equal? type "error") '(danger danger on-danger danger on-danger))
        (else '(surface text-muted surface-raised text-muted text))))

(define (path-node key parent x y w h radius color . extra)
  `((key . ,key) (parent . ,parent) (kind . "path") (bounds . ,(vector x y w h)) (color . ,color)
    (path . ((commands . ,(rounded-path w h radius)) (fill . #t)))
    ,@extra))

;; Path nodes cannot take input, so a clear rectangle above one does.
(define (hit-rect key parent x y w h . extra)
  `((key . ,key) (parent . ,parent) (kind . "rect") (bounds . ,(vector x y w h))
    (color . #(0 0 0 0)) (input . #t) ,@extra))

(define (label key parent text x y w h size color . extra)
  `((key . ,key) (parent . ,parent) (kind . "text") (order . 3) (bounds . ,(vector x y w h))
    (text . ,text) (font_size . ,size) (color . ,color) (overflow . "ellipsis") ,@extra))

(define (card-nodes toast phase x y)
  (match (palette (field toast "type"))
    ((background border disc disc-ink ink)
     (let* ((key (string-append "toast-" (field toast "id")))
            (part (lambda (suffix) (string-append key suffix)))
            (away `((offset . ,slide))))
       (list
        `((key . ,key) (kind . "group") (bounds . ,(vector x y card-width card-height))
          ;; A group moves its children only when it is laid out.
          (layout . ((width . ,card-width) (height . ,card-height)))
          (state . ,(case phase ((entering) "enter") ((closing) "exit") (else "")))
          (states . ((enter . ,away) (exit . ,away)))
          (transition_ms . ,exit-ms))
        (path-node (part "-border") key 0 0 card-width card-height 17 (theme-color border)
                   '(order . 0))
        (path-node (part "-face") key 1 1 (- card-width 2) (- card-height 2) 16
                   (theme-color background) '(order . 1))
        (hit-rect (part "-hit") key 0 0 card-width card-height '(order . 4))
        (path-node (part "-disc") key 12 12 44 44 16 (theme-color disc) '(order . 2))
        (label (part "-icon") key (glyph (field toast "icon")) 23 19 26 30 22
               (theme-color disc-ink) `(font_family . ,(icon-family #f)))
        (label (part "-title") key (field toast "title") 68 13 (- card-width 84) 22 15
               (theme-color ink))
        (label (part "-message") key (plain (field toast "message")) 68 36 (- card-width 84) 20 13
               (theme-color ink)))))))

;; VISIBLE is what `toast-queue-visible` returned; newest sits at the bottom.
(define (toast-nodes visible width height)
  (let ((x (max 0 (- width card-width margin))))
    (list->vector
     (let loop ((rest visible) (bottom (- height margin)))
       (if (or (null? rest) (< (- bottom card-height) 0))
           '()
           (append (card-nodes (caar rest) (cdar rest) x (- bottom card-height))
                   (loop (cdr rest) (- bottom card-height card-gap))))))))

(define (toast-key-id key)
  (and (string-prefix? "toast-" key) (string-suffix? "-hit" key)
       (substring key 6 (- (string-length key) 4))))

;;; Controller

(define ping-interval-ms 250)

;; (WIDTH . HEIGHT) left to a right-edge layer.
(define (layer-size monitor-name width)
  (let* ((monitor (find (lambda (m) (equal? monitor-name (assoc-ref m "name")))
                        (or (hypr-monitors) '())))
         (size (and monitor (monitor-logical-size monitor)))
         (reserved (and monitor (assoc-ref monitor "reserved"))))
    (cons width
          (if size
              (- (cdr size)
                 (if (and (vector? reserved) (= 4 (vector-length reserved)))
                     (+ (vector-ref reserved 1) (vector-ref reserved 3))
                     0))
              1080))))

(define* (run-toasts socket monitor #:key (width (+ card-width (* 2 margin))))
  (let ((hub (make-hub-client #:label (string-append "toasts-" monitor)))
        (queue (make-toast-queue))
        (session #f) (connection #f) (dirty? #t) (pinged-at 0) (retry-at 0)
        (size (cons width 1080)) (sized-at #f))
    (define (now) (panel-monotonic-ms))
    (define (scene)
      (toast-nodes
       (toast-queue-visible queue (eq? #t (field session "fullscreen"))
                            (or (field session "toast_fullscreen") "off")
                            (or (field session "max_toasts") 4))
       (car size) (cdr size)))
    (define (handle-event! event)
      (when (equal? "burl-session" (field event "service"))
        (let ((state (and (equal? "observation" (field event "type"))
                          (field (field event "body") "state"))))
          (when (pair? state)
            (set! session state)
            (toast-queue-ingest! queue state (panel-wall-ms) (now))
            (set! dirty? #t)))))
    (define (handle-message! message)
      (when (and (equal? "input" (field message "type")) (equal? "activate" (field message "event")))
        (let ((id (toast-key-id (field message "key"))))
          (when (and id (toast-queue-dismiss! queue id (now))) (set! dirty? #t)))))
    (hub-client-subscribe! hub "burl-session")
    (let loop ()
      (for-each handle-event! (hub-client-poll! hub))
      (when (or (not sized-at) (>= (- (now) sized-at) 5000))
        (let ((next (layer-size monitor width)))
          (unless (equal? next size) (set! size next) (set! dirty? #t)))
        (set! sized-at (now)))
      (catch #t
        (lambda ()
          (when (and (not connection) (>= (now) retry-at))
            (set! connection (make-ui-client socket "toasts" (scene) '()))
            (ui-connect! connection) (set! dirty? #f) (set! pinged-at (now)))
          (when connection
            (let drain ()
              (let ((message (ui-receive connection #:timeout 0)))
                (when message (handle-message! message) (drain))))
            (when (>= (- (now) pinged-at) ping-interval-ms)
              (ui-send! connection '((type . "ping"))) (set! pinged-at (now)))
            (when (= (ui-applied-seq connection) (ui-seq connection))
              ;; An entering card must reach the screen before it moves again.
              (cond (dirty? (ui-sync! connection (scene)) (set! dirty? #f))
                    ((toast-queue-tick! queue (now)) (set! dirty? #t))))))
        (lambda (key . args)
          (when (memq key '(quit interrupt)) (apply throw key args))
          (when connection (ui-close! connection))
          (set! connection #f) (set! dirty? #t) (set! retry-at (+ (now) 500))))
      (select (filter identity (list (hub-client-read-port hub)
                                     (and connection (ui-port connection))))
              '() '() 0 50000)
      (loop))))

(when (string-suffix? "scheme/burl/toasts.scm" (car (command-line)))
  (sigaction SIGPIPE SIG_IGN)
  (sigaction SIGTERM (lambda (_) (throw 'quit 0)))
  (sigaction SIGINT (lambda (_) (throw 'quit 0)))
  (match (cdr (command-line))
    (("--ui-socket" socket _ ... "--" monitor)
     (install-tokens!)
     (catch 'quit (lambda () (run-toasts socket monitor)) (lambda _ #f)))
    (_ (display "Usage: hearth run scheme/burl/toasts.scm --surface layer ... -- MONITOR\n"
                (current-error-port))
       (exit 2))))
