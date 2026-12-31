(define-module (burl toasts)
  #:use-module (burl hypr-ipc)
  #:use-module (burl icons)
  #:use-module (burl panel-kit)
  #:use-module (burl panel-view)
  #:use-module (burl scheme-watch)
  #:use-module (burl tokens)
  #:use-module (hearth hub-client)
  #:use-module (hearth ui)
  #:use-module ((hearth view) #:select (row column text each))
  #:use-module (ice-9 match)
  #:use-module (ice-9 regex)
  #:use-module (srfi srfi-1)
  #:use-module (srfi srfi-9)
  #:export (make-toast keyboard-toasts device-toast dnd-toast game-mode-toast focus-toast
            keep-awake-toast charger-toast battery-toast countdown-toast
            make-toast-queue toast-queue-ingest! toast-queue-tick! toast-queue-dismiss!
            toast-queue-visible toast-queue-ids toast-nodes run-toasts))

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
  (make-entry toast since)
  entry?
  (toast entry-toast)
  (since entry-since))

(define-record-type <queue>
  (%make-queue entries seen)
  queue?
  (entries queue-entries set-queue-entries!)
  (seen queue-seen set-queue-seen!))

(define (make-toast-queue) (%make-queue '() '()))

(define (entry-id entry) (field (entry-toast entry) "id"))
(define (toast-queue-ids queue) (map entry-id (queue-entries queue)))

;; Removes the entries DONE? picks; #t when there was one.
(define (drop-entries! queue done?)
  (let ((kept (remove done? (queue-entries queue))))
    (and (< (length kept) (length (queue-entries queue)))
         (begin (set-queue-entries! queue kept) #t))))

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
             (let ((entries (cons (make-entry toast now) (queue-entries queue))))
               (set-queue-entries! queue (take entries (min max-entries (length entries)))))))))
     (items (field state "toasts")))
    (let ((closed? (drop-entries! queue (lambda (entry)
                                          (and (negative? (field (entry-toast entry) "timeout_ms"))
                                               (not (member (entry-id entry) open)))))))
      (or changed closed?))))

(define (toast-queue-tick! queue now)
  (drop-entries! queue (lambda (entry)
                         (let ((timeout (field (entry-toast entry) "timeout_ms")))
                           (and (positive? timeout) (>= (- now (entry-since entry)) timeout))))))

(define (toast-queue-dismiss! queue id)
  (drop-entries! queue (lambda (entry) (equal? id (entry-id entry)))))

;; The toasts to show, newest first.  MODE is the toasts.fullscreen setting.
(define (toast-queue-visible queue fullscreen? mode maximum)
  (let ((allowed (filter (lambda (toast)
                           (or (not fullscreen?)
                               (equal? mode "all")
                               (and (equal? mode "important")
                                    (member (field toast "type") '("warning" "error")))))
                         (map entry-toast (queue-entries queue)))))
    (take allowed (max 0 (min maximum (length allowed))))))

;;; Cards

(define card-width 420)
(define card-height 68)
(define card-gap 8)
(define margin 12)

(define (glyph name) (or (false-if-exception (icon-text name)) ""))

(define (plain text) (regexp-substitute/global #f "<[^>]*>" text 'pre 'post))

;; (BACKGROUND BORDER DISC DISC-INK INK) theme tokens per toast type.
(define (palette type)
  (cond ((equal? type "success") '(primary-soft primary primary on-primary text))
        ((equal? type "warning") '(primary surface surface text on-primary))
        ((equal? type "error") '(danger danger on-danger danger on-danger))
        (else '(surface text-muted surface-raised text-muted text))))

(define (toast-card toast)
  (match (palette (field toast "type"))
    ((background border disc disc-ink ink)
     (row #:press (list 'dismiss (field toast "id")) #:fill background #:hover background
          #:border border #:radius 17 #:height card-height #:shrink 0 #:pad #(12 16 12 12) #:gap 12
          #:align "center" #:enter exit-ms #:leave exit-ms #:glide exit-ms
       (row #:width 44 #:height 44 #:radius 16 #:fill disc #:shrink 0 #:align "center" #:justify "center"
         (text (glyph (field toast "icon")) #:size 22 #:tone disc-ink #:family (icon-family #f)))
       (column #:grow 1 #:min-width 0 #:gap 1
         (text (field toast "title") #:size 'larger #:tone ink)
         (text (plain (field toast "message")) #:tone ink))))))

;; VISIBLE is what `toast-queue-visible` returned; newest sits at the bottom.
(define (toast-nodes drawing visible width height)
  (let* ((inner (max 0 (- height (* 2 margin))))
         (fitting (min (length visible) (quotient (+ inner card-gap) (+ card-height card-gap))))
         (nodes (panel-view-nodes!
                 drawing "toasts"
                 (column #:width card-width #:height inner #:gap card-gap #:justify "end"
                   (each (toast (reverse (take visible fitting)) #:key (field toast "id"))
                     (toast-card toast)))
                 #:focus? #f)))
    (vector-set! nodes 0 (acons 'bounds (vector (max 0 (- width card-width margin)) margin card-width inner)
                                (vector-ref nodes 0)))
    nodes))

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
        (watch (make-scheme-watch))
        (session #f) (connection #f) (dirty? #t) (pinged-at 0) (retry-at 0)
        (size (cons width 1080)) (sized-at #f) (drawing (make-panel-view)))
    (define (now) (panel-monotonic-ms))
    (define (scene)
      (toast-nodes
       drawing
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
      (when (and (equal? "input" (field message "type"))
                 (panel-view-event! drawing message
                                    (lambda (action _)
                                      (match action
                                        (('dismiss id) (toast-queue-dismiss! queue id))))))
        (set! dirty? #t)))
    (hub-client-subscribe! hub "burl-session")
    (let loop ()
      (for-each handle-event! (hub-client-poll! hub))
      (when (scheme-watch-poll! watch (now)) (set! dirty? #t))
      (when (toast-queue-tick! queue (now)) (set! dirty? #t))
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
            (when (and dirty? (= (ui-applied-seq connection) (ui-seq connection)))
              (ui-sync! connection (scene))
              (set! dirty? #f))))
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
