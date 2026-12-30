(define-module (burl panels utilities)
  #:declarative? #f
  #:use-module (burl icons)
  #:use-module (burl ornament)
  #:use-module (burl panel-kit)
  #:use-module ((burl popout-kit)
                #:select (make-arrivals pk-arrive! pk-arrivals-settle! pk-arriving pk-motion?
                          off-track off-thumb with-tip))
  #:use-module ((burl panels capture)
                #:select (make-capture-ui capture-ui-update! capture-ui-activate!
                          capture-ui-pending? capture-ui-status capture-ui-tick!
                          capture-ui-view capture-ui-polish capture-ui-shots-open?
                          elapsed-text recording-title shot-title))
  #:use-module ((burl panels switcher) #:select (fit-size))
  #:use-module ((burl region) #:select (capture-worker-spec))
  #:use-module ((burl toasts) #:select (hit-rect))
  #:use-module (hearth theme)
  #:use-module (hearth ui)
  #:use-module (srfi srfi-1)
  #:use-module (srfi srfi-9)
  #:use-module (srfi srfi-13)
  #:export (make-utilities-ui utilities-message! utilities-activate! utilities-hover!
            utilities-tick! utilities-nodes utilities-height))

;; The utilities drawer: keep awake, screen recorder, recent screenshots and the
;; quick toggles, fed by the burl-session service and the capture worker.

(define (field object key) (and (list? object) (ui-field object key)))
(define (items value) (if (vector? value) (vector->list value) '()))

;; ID -> (LABEL ACTIVE-ICON INACTIVE-ICON)
(define toggle-faces
  '(("wifi" "Wi-Fi" "wifi" "wifi_off")
    ("bluetooth" "Bluetooth" "bluetooth" "bluetooth_disabled")
    ("mic" "Microphone" "mic" "mic_off")
    ("mouseAcceleration" "Mouse acceleration" "mouse" "mouse")
    ("gameMode" "Performance mode" "rocket_launch" "rocket_launch")
    ("breakReminders" "Break reminders" "timer" "timer_off")
    ("clockInReminders" "Clock-in reminders" "work" "work_off")
    ("dnd" "Do not disturb" "do_not_disturb_on" "do_not_disturb_off")
    ("vpn" "VPN" "key" "key")
    ("keepAwake" "Keep awake" "coffee" "coffee")
    ("focusMode" "Focus mode" "center_focus_strong" "center_focus_strong")))

;; action, menu label, button label
(define record-modes
  '(("record_screen" "Record fullscreen" "Fullscreen" "fullscreen")
    ("record_region" "Record region" "Region" "screenshot_region")
    ("record_screen_sound" "Record fullscreen with sound" "Fullscreen + sound" "select_to_speak")
    ("record_region_sound" "Record region with sound" "Region + sound" "volume_up")))

(define recordings-shown 3)
(define recordings-expanded 8)

(define-record-type <utilities>
  (%make-utilities clock state capture shots recordings recorder received mode menu?
                   expanded? action confirm failed? hovered error serial arrivals used?)
  utilities?
  (clock clock)
  (state state set-state!)
  (capture capture)
  (shots shots set-shots!)
  (recordings recordings set-recordings!)
  (recorder recorder set-recorder!)     ; (STATE . ELAPSED-MS)
  (received received set-received!)
  (mode mode set-mode!)
  (menu? menu? set-menu!)
  (expanded? expanded? set-expanded!)
  (action last-action set-last-action!) ; the capture action last sent
  (confirm confirm set-confirm!)        ; (KIND . ID)
  (failed? failed? set-failed!)
  (hovered hovered set-hovered!)
  (error action-error set-action-error!)
  (serial serial set-serial!)
  ;; (LIST . TRACKER) of the rows coming in, only for a host that ticks.
  (arrivals arrivals set-arrivals!)
  ;; Set by the first click: until then the cards fill in as the panel opens.
  (used? used? set-used!))

(define* (make-utilities-ui #:key (clock panel-monotonic-ms))
  (%make-utilities clock #f (make-capture-ui #:clock clock) '() '() '("idle" . 0) 0
                   0 #f #f #f #f #f #f #f 0 '() #f))

(define (recorder-state model) (car (recorder model)))
(define (running? model) (not (equal? (recorder-state model) "idle")))
(define (busy? model) (and (capture-ui-pending? (capture model)) #t))

(define (elapsed-ms model)
  (+ (cdr (recorder model))
     (if (equal? (recorder-state model) "recording")
         (- ((clock model)) (received model))
         0)))

(define (recorder-of state)
  (let* ((shown (field state "recorder"))
         (name (field shown "state"))
         (elapsed (field shown "elapsed_ms")))
    (cons (cond ((string? name) name)
                ((eq? #t (field state "recording")) "recording")
                (else "idle"))
          (if (integer? elapsed) elapsed 0))))

(define (listed? list id) (find (lambda (item) (equal? (field item "id") id)) list))

(define (capture-message! model message)
  (let ((answer? (and (equal? (field message "type") "result")
                      (busy? model)
                      (equal? (field message "request_id") (capture-ui-pending? (capture model)))
                      (not (equal? (field message "status") "started")))))
    (capture-ui-update! (capture model) message)
    (when answer?
      (set-failed! model (equal? (field message "status") "failed"))
      (set-confirm! model #f))
    (when (equal? (field message "service") "capture")
      (let ((shown (and (equal? (field message "status") "available") (field message "state"))))
        (set-shots! model (items (field shown "items")))
        (set-recordings! model (items (field shown "recordings")))
        (set-recorder! model (recorder-of shown))
        (set-received! model ((clock model)))
        (set-failed! model (and (failed? model) shown #t))
        (when (confirm model)
          (unless (listed? (if (eq? (car (confirm model)) 'shot) (shots model) (recordings model))
                           (cdr (confirm model)))
            (set-confirm! model #f)))))
    #t))

(define (utilities-message! model worker message)
  (cond
   ((equal? worker "capture") (capture-message! model message))
   ((equal? (field message "type") "result")
    (set-action-error! model
                       (and (not (equal? (field message "status") "applied"))
                            (let ((text (field message "error")))
                              (if (string? text) text "Action failed"))))
    #t)
   ((or (equal? (field message "type") "unavailable")
        (equal? (field message "status") "unavailable"))
    (set-state! model #f)
    #t)
   (else
    (let ((next (field message "state")))
      (and next
           (not (equal? next (state model)))
           (begin (set-state! model next) #t))))))

;; #t when the elapsed time or the blinking badge changed.
(define (utilities-tick! model)
  (let ((came (filter pk-arrivals-settle! (map cdr (arrivals model)))))
    (or (capture-ui-tick! (capture model)) (pair? came))))

(define (toggle-value model id)
  (let* ((toggles (field (state model) "toggles"))
         (entry (and (list? toggles)
                     (or (assoc id toggles) (assq (string->symbol id) toggles)))))
    (if (and entry (boolean? (cdr entry))) (cdr entry) 'null)))

(define (suffix key prefix)
  (and (string-prefix? prefix key) (substring key (string-length prefix))))

(define (capture-activate! model key send)
  (define (forward key)
    (capture-ui-activate!
     (capture model) key
     (lambda (request)
       (set-last-action! model (assq-ref request 'action))
       (set-failed! model #f)
       (send request))))
  (cond
   ;; The capture model ignores actions while one is pending, so a confirm row
   ;; opened now could never delete anything.
   ((busy? model) #f)
   (else
    ;; It also ignores everything but the answer while it asks for one.
    (when (and (confirm model) (not (member key '("confirm-delete" "cancel-delete"))))
      (set-confirm! model #f)
      (forward "cancel-delete"))
    ;; An open preview takes only its own keys.
    (when (and (capture-ui-view (capture model))
               (not (string-prefix? "view-" key))
               (not (member key '("confirm-delete" "cancel-delete"))))
      (forward "view-close"))
    (cond
     ((equal? key "view-delete")
      (set-confirm! model (cons 'shot (car (capture-ui-view (capture model))))))
     ((suffix key "delete-") => (lambda (id) (set-confirm! model (cons 'shot id))))
     ((suffix key "remove-") => (lambda (id) (set-confirm! model (cons 'recording id))))
     ((member key '("confirm-delete" "cancel-delete")) (set-confirm! model #f))
     ((equal? key "record-menu") (set-menu! model (not (menu? model))))
     ((equal? key "record-start") (set-menu! model #f))
     ((suffix key "record-mode-")
      => (lambda (text)
           (let ((index (string->number text)))
             (when (and index (< -1 index (length record-modes)))
               (set-mode! model index)
               (set-menu! model #f)))))
     ((equal? key "recordings-expand") (set-expanded! model (not (expanded? model)))))
    (forward key)
    #t)))

(define (utilities-activate! model key send-session send-capture)
  (set-used! model #t)
  (cond
   ((or (equal? key "awake-switch") (string-prefix? "toggle-" key))
    (let ((id (if (equal? key "awake-switch") "keepAwake" (substring key 7))))
      (and (boolean? (toggle-value model id))
           (begin
             (set-serial! model (+ 1 (serial model)))
             (set-action-error! model #f)
             (send-session `((type . "action")
                             (request_id . ,(format #f "utilities-~a" (serial model)))
                             (request . ((action . "toggle") (id . ,id)))))
             #t))))
   (else (capture-activate! model key send-capture))))

(define (utilities-hover! model message)
  (let* ((key (field message "key"))
         (next (cond ((equal? (field message "event") "hover_enter") key)
                     ((equal? (field message "event") "hover_leave")
                      (and (not (equal? key (hovered model))) (hovered model)))
                     (else (hovered model)))))
    (and (not (equal? next (hovered model)))
         (begin (set-hovered! model next) #t))))

;;; Drawing

(define width 430)
;; A card's content starts 20 in, clear of its filigree.
(define pad 10)
(define inner (- width (* 2 pad)))
(define gap 12)
(define root "utilities-panel")

(define glide-ms 220)
(define (glide-time model) (if (and (used? model) (pk-motion?)) glide-ms 0))

;; NODES with the panel, its cards and their filigree moving to a new place and size
;; together.  Text keeps its box, which would cut it off while it grows.
(define (gliding nodes)
  (map (lambda (node)
         (let ((parent (or (assq-ref node 'parent) "")))
           (if (or (equal? (assq-ref node 'key) root)
                   (equal? parent root)
                   (string-suffix? "-frame" parent))
               (acons 'transitions
                      `((place . ,glide-ms)
                        ,@(if (equal? (assq-ref node 'kind) "text") '() `((size . ,glide-ms)))
                        (easing . "out_cubic")
                        ,@(alist-delete 'easing (or (assq-ref node 'transitions) '())))
                      (alist-delete 'transitions node))
               node)))
       nodes))

;; NODES drawn for the panel, held by the group KEY instead.
(define (moved-under key nodes)
  (map (lambda (node)
         (if (equal? (assq-ref node 'parent) root)
             (acons 'parent key (alist-delete 'parent node))
             node))
       nodes))

(define (ink-of color) (if (vector? color) color (theme-color color)))

(define (shape key x y w h radius color . extra)
  `((key . ,key) (parent . ,root) (kind . "rect") (bounds . ,(vector x y w h))
    (color . ,(ink-of color)) (radius . ,radius)
    ,@extra))

(define* (label key text x y w h size color #:optional (family #f))
  `((key . ,key) (parent . ,root) (kind . "text") (bounds . ,(vector x y w h)) (text . ,text)
    (font_size . ,size) (color . ,(theme-color color)) (overflow . "ellipsis")
    ,@(if family `((font_family . ,family)) '())))

;; TEXT in the middle of the box; the renderer measures it.
;; The insets place it under the laid-out root, the bounds in a row's plain group.
(define* (centred key text x y w h size color #:optional family)
  (let ((box (string-append key ":at")))
    (list `((key . ,box) (parent . ,root) (kind . "group")
            (bounds . ,(vector x y w h))
            (layout . ((position . "absolute") (left . ,x) (top . ,y) (width . ,w) (height . ,h)
                       (direction . "row") (justify . "center") (align . "center"))))
          `((key . ,key) (parent . ,box) (kind . "text") (text . ,text) (font_size . ,size)
            (color . ,(theme-color color)) (overflow . "ellipsis")
            (layout . ((shrink . 1) (min_width . 0)))
            ,@(if family `((font_family . ,family)) '())))))

;; A glyph the font subset lacks falls back to plain characters.
(define (symbol-label key name fallback cx cy size color)
  (let ((icon (false-if-exception (icon-text name))))
    (centred key (or icon fallback) (- cx size) (- cy size) (* 2 size) (* 2 size) size color
             (and icon (icon-family #f)))))

(define (hit key x y w h)
  (hit-rect key root x y w h '(input_role . "button")))

(define (text-button model key caption x y w h background color)
  (let ((hovered? (equal? key (hovered model))))
    (cons* (shape (string-append key "-face") x y w h (quotient h 2)
                  (if hovered? 'primary-soft background))
           (trim key x y w h (quotient h 2))
           (hit key x y w h)
           (centred (string-append key "-caption") caption (+ x 6) y (- w 12) h 13
                    (if hovered? 'text color)))))

(define* (icon-button model key name fallback label x y side
                      #:key (background 'surface) (color 'text))
  (let ((hovered? (equal? key (hovered model))))
    (with-tip key label
     (cons* (shape (string-append key "-face") x y side side (quotient side 2)
                  (if hovered? 'primary-soft background))
           (trim key x y side side (quotient side 2))
           (hit key x y side side)
           (symbol-label (string-append key "-icon") name fallback (+ x (quotient side 2))
                         (+ y (quotient side 2)) 18 (if hovered? 'text color))))))

;; A card with a bark rim.
(define (card name y height)
  (let ((frame (string-append name "-frame")) (w (- inner 6)) (h (- height 6)))
    (cons*
     (shape (string-append name "-bark") pad y inner height 17 'bark)
     (shape (string-append name "-face") (+ pad 3) (+ y 3) w h 14 'surface-raised)
     `((key . ,frame) (parent . ,root) (kind . "group")
       (layout . ((position . "absolute") (left . ,(+ pad 3)) (top . ,(+ y 3))
                  (width . ,w) (height . ,h))))
     (ornament-nodes frame frame name #:small? #t))))

;; A brass hairline round a control.
(define (trim key x y w h radius)
  `((key . ,(string-append key "-trim")) (parent . ,root) (kind . "rect")
    (bounds . ,(vector x y w h)) (radius . ,radius) (color . ,(brass 0.0)) ,(brass-border 0.3)))

(define (awake-card model y)
  (let* ((on? (eq? #t (field (field (state model) "keep_awake") "enabled")))
         (since (field (field (state model) "keep_awake") "since"))
         (height (if on? 120 84))
         (x pad))
    (cons
     height
     (append
      (card "awake" y height)
      (cons (shape "awake-disc" (+ x 20) (+ y 16) 44 44 22 (if on? 'primary (off-track)))
            (symbol-label "awake-icon" "coffee" "☕" (+ x 42) (+ y 38) 22
                          (if on? 'on-primary 'text)))
      (list
       (label "awake-title" "Keep Awake" (+ x 76) (+ y 17) 220 22 15 'text)
       (label "awake-detail"
              (cond ((not (state model)) "Session service unavailable")
                    (on? "Prevent lock and sleep")
                    (else "Normal power management"))
              (+ x 76) (+ y 40) 240 20 13 'text-muted)
       (shape "awake-switch-face" (+ x (- inner 72)) (+ y 24) 52 28 14
              (if on? 'primary (off-track)))
       (shape "awake-knob" (+ x (- inner 68)) (+ y 28) 20 20 10
              (if on? 'on-primary (off-thumb))
              `(state . ,(if on? "on" ""))
              '(states . ((on . ((offset . #(24 0)))))))
       (hit "awake-switch" (+ x (- inner 72)) (+ y 24) 52 28))
      (if (and on? (string? since))
          (list (shape "awake-chip" (+ x 20) (+ y 72) 180 24 12 'primary)
                (label "awake-since" (string-append "Active since " since)
                       (+ x 32) (+ y 76) 164 18 12 'on-primary))
          '())))))

;; ITEMS as rows W wide and STEP apart from (X, Y), COLUMNS to a row, which come in,
;; close up and fade out by the item's id.  DRAW takes an item, an x and a y.
(define* (row-list model name items x y w step draw #:key (parent root) (columns 1))
  (define (row-key item) (string-append name "-row-" (field item "id")))
  (let ((away (pk-arrive! (assoc-ref (arrivals model) name) (map row-key items))))
    (cons
     ;; Placed by its offset, so that rows keep their place in a list moved whole.
     `((key . ,name) (parent . ,parent) (kind . "group") (offset . ,(vector x y))
       (transitions . ((offset . ,(if (equal? parent root) (glide-time model) 0))
                       (easing . "out_cubic"))))
     (append-map
      (lambda (item index)
        (let ((key (row-key item))
              (left (* w (remainder index columns)))
              (top (* step (quotient index columns))))
          (pk-arriving
           (cons `((key . ,key) (parent . ,name) (kind . "group")
                   (bounds . ,(vector left top w step)))
                 (moved-under key (draw item left top)))
           (member key away) #:row? #t)))
      items (iota (length items))))))

;;; Screen recorder

(define (recorder-status model)
  (let ((action (and (busy? model) (last-action model))))
    (cond ((and action (string-prefix? "record_region" action)) "Select a region…")
          ((and action (string-prefix? "record_screen" action)) "Starting…")
          ((equal? action "record_stop") "Saving…")
          ((equal? (recorder-state model) "recording") "Recording…")
          ((equal? (recorder-state model) "paused") "Paused")
          (else "Ready"))))

(define (split-button model x y w)
  (let* ((idle? (not (or (running? model) (busy? model))))
         (ink (if idle? 'on-primary 'text-muted))
         (back (if idle? 'primary 'surface))
         (left (+ x (- w 160))))
    (append
     (text-button model "record-start" (caddr (list-ref record-modes (mode model)))
                  left (+ y 2) 124 34 back ink)
     (icon-button model "record-menu" "expand_more" "▾" "What to record" (+ left 126) (+ y 2) 34
                  #:background back #:color ink))))

(define (mode-menu model x y w)
  (append-map
   (lambda (entry index)
     (let ((key (format #f "record-mode-~a" index))
           (top (+ y (* index 34))))
       (append
        (text-button model key "" x top w 30
                     (if (= index (mode model)) 'primary-soft 'surface) 'text)
        (symbol-label (string-append key "-glyph") (cadddr entry) "•"
                      (+ x 18) (+ top 15) 16 'text)
        (list (label (string-append key "-label") (cadr entry) (+ x 36) (+ top 6) (- w 44) 18
                     13 'text)))))
   record-modes (iota (length record-modes))))

(define (record-controls model x y w)
  (let* ((paused? (equal? (recorder-state model) "paused"))
         (capturing? (running? model))
         (elapsed (elapsed-ms model))
         (lit? (or paused? (even? (quotient elapsed 500)))))
    (append
     (list
      (shape "record-badge" x (+ y 3) 72 28 14
             (cond (paused? 'accent) (lit? 'danger) (else 'surface))
             '(transition_ms . 400))
      (label "record-badge-text"
             (cond (paused? "PAUSED") ((and capturing? (not (busy? model))) "REC") (else "WAIT"))
             (+ x 12) (+ y 9) 56 16 12 (if paused? 'background 'on-danger))
      (label "record-elapsed" (string-append "Recording for " (elapsed-text elapsed))
             (+ x 82) (+ y 8) (- w 166) 20 14 'text))
     (icon-button model "record-pause" (if paused? "play_arrow" "pause") (if paused? "▶" "‖")
                  (if paused? "Resume" "Pause")
                  (+ x (- w 76)) y 34 #:background (if paused? 'primary-soft 'surface))
     (icon-button model "record-stop" "stop" "■" "Stop and save" (+ x (- w 36)) y 34
                  #:background 'danger #:color 'on-danger))))

(define (recording-row model item x y w)
  (let* ((id (field item "id"))
         (key (lambda (prefix) (string-append prefix id))))
    (if (equal? (confirm model) (cons 'recording id))
        (append
         (list (label (key "recording-name-") (string-append "Delete " (recording-title item) "?")
                      x (+ y 6) (- w 152) 18 13 'text))
         (text-button model "confirm-delete" "Delete" (+ x (- w 148)) y 70 28 'danger 'on-danger)
         (text-button model "cancel-delete" "Cancel" (+ x (- w 72)) y 72 28 'surface 'text))
        (append
         (list (label (key "recording-name-") (recording-title item) x (+ y 6) (- w 100) 18 13
                      'text-muted))
         (icon-button model (key "play-") "play_arrow" "▶" "Play" (+ x (- w 92)) y 28)
         (icon-button model (key "recordings-folder-") "folder" "⌂" "Show in folder"
                      (+ x (- w 60)) y 28)
         (icon-button model (key "remove-") "delete_forever" "×" "Delete" (+ x (- w 28)) y 28
                      #:color 'danger)))))

;; (HEIGHT . NODES) of the list below the header.
(define (recording-list model x y w)
  (let* ((all (recordings model))
         (limit (if (expanded? model) recordings-expanded recordings-shown))
         (shown (take all (min limit (length all))))
         (more (- (length all) (length shown))))
    (cons
     (+ 34 (* 32 (max 1 (length shown))) (if (> more 0) 18 0))
     (append
      (list (label "recordings-title" "Recordings" x (+ y 6) 200 20 14 'text))
      (icon-button model "recordings-expand" (if (expanded? model) "unfold_less" "unfold_more")
                   (if (expanded? model) "−" "+") (if (expanded? model) "Show fewer" "Show more")
                   (+ x (- w 28)) y 28)
      (if (null? shown)
          (list (label "recordings-empty" "No recordings found" x (+ y 40) 240 20 13
                       'text-muted))
          (row-list model "recordings-list" shown x (+ y 34) w 32
                    (lambda (item x y) (recording-row model item x y w))))
      (if (> more 0)
          (list (label "recordings-more" (format #f "~a more" more)
                       x (+ y 34 (* 32 (length shown))) 200 16 12 'text-muted))
          '())))))

(define (record-card model y)
  (let* ((x (+ pad 20)) (w (- inner 40))
         (menu (if (and (menu? model) (not (running? model))) (* 34 (length record-modes)) 0))
         (below (+ y 60 menu))
         (body (if (running? model)
                   (cons 34 (record-controls model x below w))
                   (recording-list model x below w)))
         (height (+ 60 menu (car body) 22)))
    (cons
     height
     (append
      (card "record" y height)
      (list (shape "record-disc" x (+ y 14) 36 36 18 (if (running? model) 'primary 'surface)))
      (symbol-label "record-icon" "screen_record" "●" (+ x 18) (+ y 32) 20
                    (if (running? model) 'on-primary 'text))
      (list (label "record-title" "Screen Recorder" (+ x 46) (+ y 12) (- w 214) 22 15 'text)
            (label "record-state" (recorder-status model) (+ x 46) (+ y 34) (- w 214) 20 13
                   'text-muted))
      (split-button model x (+ y 13) w)
      (if (> menu 0) (mode-menu model x (+ y 60) w) '())
      (cdr body)))))

;;; Screenshots

(define shot-gap 10)
(define shot-width (quotient (- inner 40 shot-gap) 2))
(define shot-height (quotient (* shot-width 9) 16))
(define shot-radius 8)
(define shot-step (+ shot-height shot-gap))
;; The capture service makes no thumbnails past this many.
(define shots-expanded 60)
(define shot-prefixes '("shot-" "copy-" "edit-" "save-" "delete-"))

(define (hovering-shot? model id)
  (and (hovered model)
       (any (lambda (prefix) (equal? (hovered model) (string-append prefix id))) shot-prefixes)))

(define (frame-ring key x y w h inset color thickness)
  `((key . ,key) (parent . ,root) (kind . "rect")
    (bounds . ,(vector (+ x inset) (+ y inset) (- w (* 2 inset)) (- h (* 2 inset))))
    (radius . ,(- shot-radius inset)) (color . #(0 0 0 0))
    (border . ((width . ,thickness) (color . ,color)))))

;; A picture set into the card's wood, lit while LIT?.
(define (framed-picture prefix asset x y w h lit?)
  (define (key suffix) (string-append prefix suffix))
  (list
   `((key . ,(key "-picture")) (parent . ,root) (kind . "image") (image . ((asset . ,asset)))
     (color . #(1.0 1.0 1.0 1.0)) (bounds . ,(vector x y w h)))
   ;; Image nodes have no corner radius, so a ring of the card's colour covers
   ;; their corners.
   `((key . ,(key "-mask")) (parent . ,root) (kind . "rect")
     (bounds . ,(vector (- x 4) (- y 4) (+ w 8) (+ h 8))) (radius . ,(+ shot-radius 4))
     (color . #(0 0 0 0)) (border . ((width . 4) (color . ,(theme-color 'surface-raised)))))
   (frame-ring (key "-rim") x y w h 0 (theme-color 'bark) 2)
   (frame-ring (key "-brass") x y w h 1 (brass (if lit? 0.95 0.5)) (if lit? 2 1))))

(define (shot-actions id saved?)
  `(("copy-" "content_copy" "C" text)
    ("edit-" "draw" "E" text)
    ,@(if saved? '() '(("save-" "bookmark_add" "S" text)))
    ("delete-" "delete_forever" "×" danger)))

;; The targets stay while the strip is hidden, so moving onto one never drops it.
(define (shot-strip model id saved? x y)
  (let* ((side 28) (height 32) (inset 3)
         (actions (shot-actions id saved?))
         (n (length actions))
         (left (+ x (quotient (- shot-width (* n side) (* 6 (- n 1))) 2)))
         (top (+ y (- shot-height height inset)))
         (strip (string-append "shot-strip-" id))
         (at (lambda (index) (+ left (* index (+ side 6))))))
    (append
     (map (lambda (action index)
            (hit (string-append (car action) id) (at index) (+ top 2) side side))
          actions (iota n))
     (if (hovering-shot? model id)
         (cons
          `((key . ,strip) (parent . ,root) (kind . "group") (leave . 120)
            (bounds . ,(vector x top shot-width height)))
          (map
           (lambda (node)
             (if (equal? (assq-ref node 'parent) root)
                 (acons 'parent strip (alist-delete 'parent node))
                 node))
           (cons
            (shape (string-append strip "-face") (+ x inset) top (- shot-width (* 2 inset)) height
                   5 'surface-raised)
            (append-map
             (lambda (action index)
               (let* ((key (string-append (car action) id))
                      (over? (equal? key (hovered model))))
                 (append
                  (if over?
                      (list (shape (string-append key "-face") (at index) (+ top 2) side side 14
                                   'primary-soft))
                      '())
                  (symbol-label (string-append key "-icon") (cadr action) (caddr action)
                                (+ (at index) 14) (+ top 16) 18 (cadddr action)))))
             actions (iota n)))))
         '()))))

(define (shot-cell model shot x y)
  (let* ((id (field shot "id"))
         (key (string-append "shot-" id))
         (saved? (eq? #t (field shot "saved")))
         (thumb (field shot "thumb"))
         (confirm? (equal? (confirm model) (cons 'shot id))))
    (append
     (list (shape (string-append key "-face") x y shot-width shot-height shot-radius 'surface))
     (if (string? thumb)
         (framed-picture key thumb x y shot-width shot-height (hovering-shot? model id))
         (list (label (string-append key "-name") (or (field shot "name") "") (+ x 10)
                      (+ y (quotient shot-height 2) -9) (- shot-width 20) 18 12 'text-muted)))
     (cond
      (confirm?
       (let ((left (+ x (quotient (- shot-width 150) 2))))
         (append
          (list (shape (string-append key "-ask") (+ x 3) (+ y 3) (- shot-width 6)
                       (- shot-height 6) 5 'surface-raised))
          (centred (string-append key "-question") "Delete screenshot?" x (+ y 18) shot-width 20
                   13 'text)
          (text-button model "confirm-delete" "Delete" left (+ y 50) 72 28 'danger 'on-danger)
          (text-button model "cancel-delete" "Cancel" (+ left 78) (+ y 50) 72 28
                       'surface 'text))))
      (else
       (append
        (if saved?
            (let ((bx (+ x (- shot-width 30))) (by (+ y 6)))
              (cons (shape (string-append key "-badge") bx by 24 24 12 'surface-raised)
                    (centred (string-append key "-saved") (icon-text "bookmark") bx by 24 24 15
                             'primary (icon-family #t))))
            '())
        (list (hit key x y shot-width shot-height))
        (shot-strip model id saved? x y)))))))

;; The card's three contents are each (HEIGHT TALL . NODES) from (0, 0): what is TALL
;; scrolls within HEIGHT.  This one is the thumbnails, newest first.
(define (shot-grid model)
  (let* ((all (shots model))
         (open? (capture-ui-shots-open? (capture model)))
         (shown (take all (min (length all) (if open? shots-expanded 2))))
         (tall (- (* shot-step (quotient (+ 1 (length shown)) 2)) shot-gap))
         (height (min tall (- (* 3 shot-step) shot-gap))))
    (cons*
     height tall
     (row-list model "shots-list" shown 0 0 (+ shot-width shot-gap) shot-step
               (lambda (shot x y) (shot-cell model shot x y))
               #:parent "shots-body" #:columns 2))))

;; The opened screenshot and everything that can be done with it.
(define (shot-preview model w)
  (let* ((view (capture-ui-view (capture model)))
         (id (car view)) (shown (cdr view))
         (shot (listed? (shots model) id))
         (tall (quotient (* w 9) 16))
         (box (and shown (fit-size (field shown "width") (field shown "height") w tall)))
         (x 0) (y 0)
         (below (+ tall 10)))
    (cons*
     (+ tall 44) (+ tall 44)
     (append
      (if box
          (framed-picture "view" (field shown "asset")
                          (+ x (quotient (- w (car box)) 2)) (+ y (quotient (- tall (cdr box)) 2))
                          (car box) (cdr box) #f)
          (cons (shape "view-face" x y w tall shot-radius 'surface)
                (centred "view-loading" "Loading…" x y w tall 13 'text-muted)))
      (if (equal? (confirm model) (cons 'shot id))
          (append
           (list (label "view-question" "Delete screenshot?" x (+ below 8) (- w 160) 20 13 'text))
           (text-button model "confirm-delete" "Delete" (+ x (- w 150)) (+ below 3) 72 28
                        'danger 'on-danger)
           (text-button model "cancel-delete" "Cancel" (+ x (- w 72)) (+ below 3) 72 28
                        'surface 'text))
          (let* ((buttons
                  `(("view-prev" "chevron_left" "<" text "Previous")
                    ("view-next" "chevron_right" ">" text "Next")
                    ("view-copy" "content_copy" "C" text "Copy image")
                    ("view-edit" "draw" "E" text "Annotate")
                    ,@(if (eq? #t (field shot "saved"))
                          '()
                          '(("view-save" "bookmark_add" "S" text "Keep")))
                    ("view-path" "link" "P" text "Copy path")
                    ("view-reveal" "folder_open" "D" text "Show in folder")
                    ("view-delete" "delete_forever" "×" danger "Delete")
                    ("view-close" "close" "x" text "Close")))
                 (n (length buttons))
                 (left (+ x (quotient (- w (- (* n 42) 8)) 2))))
            (append-map
             (lambda (button index)
               (icon-button model (car button) (cadr button) (caddr button)
                            (list-ref button 4)
                            (+ left (* index 42)) below 34 #:color (cadddr button)))
             buttons (iota n))))))))

(define (shots-empty w)
  (cons* 64 64
         (append
          (symbol-label "shots-empty-icon" "no_photography" "" (quotient w 2) 18 24 'text-muted)
          (centred "shots-empty" "No screenshots yet" 0 38 w 20 13 'text-muted))))

;; What `shot-grid', `shot-preview' or `shots-empty' returned, cut to the card while it
;; changes size.  NAME tells the contents apart: one fades out as the next comes in.
(define (shots-body model name body x y w)
  (let* ((key (string-append "shots-" name))
         (away (pk-arrive! (assoc-ref (arrivals model) "shots-body") (list key))))
    (cons*
     `((key . "shots-view") (parent . ,root) (kind . "group")
       (layout . ((position . "absolute") (left . ,x) (top . ,y) (width . ,w)
                  (height . ,(car body)) (direction . "column") (overflow . "scroll"))))
     `((key . "shots-content") (parent . "shots-view") (kind . "group")
       (layout . ((width . ,w) (height . ,(cadr body)) (shrink . 0))))
     (map (lambda (node)
            (if (equal? (assq-ref node 'parent) "shots-body")
                (acons 'parent key (alist-delete 'parent node))
                node))
          (pk-arriving
           (cons `((key . ,key) (parent . "shots-content") (kind . "group") (leave . 120))
                 (moved-under key (cddr body)))
           (pair? away))))))

(define (header-tip model)
  (let ((key (hovered model)))
    (cond ((equal? key "capture-full") "Capture the full screen")
          ((equal? key "capture-region") "Capture a region")
          ((equal? key "polish")
           (if (eq? #t (capture-ui-polish (capture model)))
               "Annotated copies: polished"
               "Annotated copies: plain"))
          ((equal? key "shots-expand")
           (if (capture-ui-shots-open? (capture model)) "Show fewer" "Show more"))
          (else #f))))

;; (TEXT . COLOUR) under the title: a failure, what a button does, the capture
;; service's last word, then what is shown.
(define (shots-status model)
  (let* ((status (capture-ui-status (capture model)))
         (view (capture-ui-view (capture model)))
         (count (length (shots model))))
    (cond ((or (failed? model)
               (member status '("Capture service unavailable"
                                "Screenshot history changed; choose again"
                                "Recording list changed; choose again")))
           (cons status 'danger))
          ((header-tip model) => (lambda (tip) (cons tip 'text-muted)))
          ((not (equal? status "Screenshot history")) (cons status 'text-muted))
          (view (cons (shot-title (listed? (shots model) (car view))) 'text-muted))
          ((= count 0) (cons "Ready" 'text-muted))
          (else (cons (if (= count 1) "1 capture" (format #f "~a captures" count))
                      'text-muted)))))

(define (shots-card model y)
  (let* ((x (+ pad 20)) (w (- inner 40))
         (top (+ y 72))
         (status (shots-status model))
         (polish (capture-ui-polish (capture model)))
         (open? (capture-ui-shots-open? (capture model)))
         (ink (if (busy? model) 'text-muted 'text))
         (view (capture-ui-view (capture model)))
         (body (cond (view (shot-preview model w))
                     ((null? (shots model)) (shots-empty w))
                     (else (shot-grid model))))
         (height (+ 72 (car body) 22)))
    (cons
     height
     (append
      (card "shots" y height)
      (list (shape "shots-disc" x (+ y 14) 36 36 18 'surface))
      (symbol-label "shots-icon" "screenshot_monitor" "S" (+ x 18) (+ y 32) 20 'text)
      (list (label "shots-title" "Screenshots" (+ x 46) (+ y 12) (- w 196) 22 15 'text)
            (label "shots-status" (car status) (+ x 46) (+ y 34) (- w 196) 20 13 (cdr status))
            ;; A carved groove with a lit lip.
            (shape "shots-groove" x (+ y 60) w 1 0 'bark)
            `((key . "shots-groove-lip") (parent . ,root) (kind . "rect")
              (bounds . ,(vector x (+ y 61) w 1)) (color . ,(brass 0.18))))
      (append-map
       (lambda (button index)
         (icon-button model (car button) (cadr button) (caddr button)
                      #f ; `header-tip' names these in the card's header
                      (+ x (- w 142) (* index 37)) (+ y 17) 31
                      #:background (cadddr button) #:color ink))
       `(("capture-full" "fullscreen" "F" surface)
         ("capture-region" "screenshot_region" "R" surface)
         ("polish" "rounded_corner" "P" ,(if (eq? #t polish) 'primary-soft 'surface))
         ("shots-expand" ,(if open? "unfold_less" "unfold_more") ,(if open? "−" "+") surface))
       (iota 4))
      (shots-body model
                  (cond (view "preview") ((null? (shots model)) "none") (else "grid"))
                  body x top w)))))

;;; Quick toggles

(define button-height 44)

(define (stroke-line key x y color thickness)
  `((key . ,key) (parent . ,root) (kind . "path") (bounds . ,(vector x y 20 20))
    (color . ,(ink-of color))
    (path . ((commands . #(#("M" 2 2) #("L" 18 18))) (fill . #f)
             (stroke . ((width . ,thickness)))))))

(define (toggle-button model id x y w)
  (let* ((face (or (assoc-ref toggle-faces id) (list id "help" "help")))
         (value (toggle-value model id))
         (on? (eq? value #t))
         (background (if on? 'primary (off-track)))
         (ink (cond (on? 'on-primary) ((eq? value 'null) 'text-muted) (else 'text)))
         (cx (+ x (quotient w 2))) (cy (+ y (quotient button-height 2)))
         (key (string-append "toggle-" id)))
    (append
     (list
      ;; A checked button squares off.
      (shape (string-append key "-face") x y w button-height (if on? 14 22)
             (cond ((not (equal? key (hovered model))) background)
                   (on? 'accent)
                   (else 'primary-soft)))
      (trim key x y w button-height (if on? 14 22))
      (hit key x y w button-height))
     (symbol-label (string-append key "-icon") (if on? (cadr face) (caddr face))
                   (string (string-ref (car face) 0)) cx cy 22 ink)
     (if (and (eq? value #f) (equal? (cadr face) (caddr face)))
         (list (stroke-line (string-append key "-cut") (- cx 10) (- cy 10) background 5)
               (stroke-line (string-append key "-slash") (- cx 10) (- cy 10) ink 2))
         '()))))

(define (toggle-row model ids y)
  (let* ((n (length ids)) (space (- inner 40))
         (w (quotient (- space (* 8 (- n 1))) n)))
    (append-map (lambda (id index)
                  (toggle-button model id (+ pad 20 (* index (+ w 8))) y w))
                ids (iota n))))

;; The configured ids, split in two rows past six.
(define (toggle-rows model)
  (let* ((ids (filter (lambda (id) (assoc id toggle-faces))
                      (items (field (state model) "toggle_order"))))
         (n (length ids)))
    (cond ((null? ids) '())
          ((> n 6) (let ((split (quotient (+ n 1) 2)))
                     (list (take ids split) (drop ids split))))
          (else (list ids)))))

(define (toggles-card model y)
  (let* ((rows (toggle-rows model))
         (height (+ 58 (* (+ button-height 8) (max 1 (length rows)))))
         (x (+ pad 20))
         (over (and (hovered model) (string-prefix? "toggle-" (hovered model))
                    (substring (hovered model) 7)))
         (face (and over (assoc-ref toggle-faces over))))
    (cons
     height
     (append
      (card "toggles" y height)
      (list
       (label "toggles-title" "Quick Toggles" x (+ y 14) 140 22 15 'text)
       (label "toggles-tip"
              (if face
                  (string-append (car face)
                                 (case (toggle-value model over)
                                   ((#t) " on") ((#f) " off") (else " unavailable")))
                  "")
              (+ x 146) (+ y 16) 188 18 12 'text-muted)
       ;; The celestial seal.
       `((key . "toggles-seal") (parent . ,root) (kind . "path")
         (bounds . ,(vector (+ pad (- inner 42)) (+ y 12) 22 22))
         (color . ,(theme-color 'primary))
         (path . ((commands . #(#("M" 11 1) #("Q" 12 10 21 11) #("Q" 12 12 11 21)
                                #("Q" 10 12 1 11) #("Q" 10 10 11 1) #("Z")))
                  (fill . #t)))))
      (if (null? rows)
          (list (label "toggles-empty" "Session service unavailable" x (+ y 52) 300 20 13
                       'text-muted))
          (append-map (lambda (ids index)
                        (toggle-row model ids (+ y 42 (* index (+ button-height 8)))))
                      rows (iota (length rows))))))))

;; (HEIGHT . NODES) of the stacked cards.
(define (layout model)
  (let loop ((cards (list awake-card record-card shots-card toggles-card)) (y pad) (nodes '()))
    (if (null? cards)
        (let ((error-text (action-error model)))
          (if error-text
              (cons (+ y 24)
                    (append nodes
                            (list (label "utilities-error" error-text pad y inner 20 13 'danger))))
              (cons (+ y (- pad gap)) nodes)))
        (let ((drawn ((car cards) model y)))
          (loop (cdr cards) (+ y (car drawn) gap) (append nodes (cdr drawn)))))))

(define (utilities-height model) (car (layout model)))

(define (utilities-nodes model)
  (let ((drawn (layout model)))
    (list->vector
     ((if (positive? (glide-time model)) gliding identity)
      (cons*
      `((key . ,root) (kind . "group") (bounds . ,(vector 0 0 width (car drawn)))
        (layout . ((width . ,width) (height . ,(car drawn)))))
      ;; Opening the preview drops the thumbnail that had focus; a new key takes it back.
      `((key . ,(if (capture-ui-view (capture model)) "view-focus" "utilities-focus")) (parent . ,root) (kind . "rect") (bounds . #(0 0 1 1))
        (color . #(0.0 0.0 0.0 0.0)) (input . #t) (autofocus . #t))
      (cdr drawn))))))

;;; Panel hooks for (hearth panel-host)

(export make-panel panel-nodes panel-data panel-message! panel-activate! panel-input!
        panel-tick! panel-worker-specs)

(define (make-panel _name)
  (let ((model (make-utilities-ui)))
    (set-arrivals! model `(("recordings-list" . ,(make-arrivals))
                           ("shots-list" . ,(make-arrivals))
                           ("shots-body" . ,(make-arrivals #:shown? #t))))
    model))
(define (panel-nodes model) (utilities-nodes model))
(define (panel-data _model)
  '((sensitive . #t) (surface . "utilities") (image_history . #t)))

(define (session-worker-spec)
  (let* ((source (or (%search-load-path "burl/panels/utilities.scm")
                     (error "burl/panels/utilities.scm is not on the load path")))
         (base (dirname (dirname (dirname (dirname source))))))
    `((name . "session") (program . ,(string-append base "/libexec/session-worker"))
      (arguments . #("bridge")))))

(define (panel-worker-specs _model)
  (list (session-worker-spec) (capture-worker-spec)))

(define (panel-message! model worker message _send!)
  (utilities-message! model worker
                      (if (equal? worker "capture")
                          (panel-service-envelope message "capture")
                          message)))

(define (panel-activate! model key send!)
  (utilities-activate! model key
                       (panel-send-to send! "session") (panel-send-to send! "capture")))

(define (panel-input! model message _channel _epoch _applied _seq send!)
  (let ((step (and (equal? (field message "event") "keypress")
                   (capture-ui-view (capture model))
                   (not (confirm model))
                   (assoc-ref '(("Left" . "view-prev") ("Right" . "view-next"))
                              (field message "name")))))
    (if step
        (panel-activate! model step send!)
        (utilities-hover! model message))))

(define (panel-tick! model _now) (utilities-tick! model))
