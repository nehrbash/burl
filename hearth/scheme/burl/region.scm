;; The area picker: a full-output overlay that snaps to windows, takes a dragged
;; rectangle and hands it to the capture worker.  Panel names choose the mode:
;; areapicker[-freeze][-clip].
(define-module (burl region)
  #:declarative? #f
  #:use-module (burl panel-kit)
  #:use-module (burl hypr-ipc)
  #:use-module (hearth theme)
  #:use-module (json)
  #:use-module (srfi srfi-1)
  #:use-module (srfi srfi-9)
  #:use-module (srfi srfi-13)
  #:export (capture-worker-spec picker-windows window-at drag-rect tween-rect
            geometry-argument make-picker picker-nodes picker-input! picker-message!
            picker-tick! picker-start! picker-viewport! picker-closed? picker-phase
            picker-selection))

(define (field value key)
  (and (pair? value) (let ((entry (assoc key value))) (and entry (cdr entry)))))

(define (home-directory variable fallback)
  (let ((value (getenv variable)))
    (if (and value (positive? (string-length value)))
        value
        (string-append (or (getenv "HOME") "") fallback))))

;; The capture worker with Burl's notification name, polish switch and
;; recordings directory.
(define (capture-worker-spec)
  (panel-worker
   "capture" "hearth-capture"
   (vector "--app-name" "burl"
           "--polish-state" (string-append (home-directory "XDG_STATE_HOME" "/.local/state")
                                           "/burl/screenshot-polish.json")
           "--recordings" (let ((chosen (or (getenv "BURL_RECORDINGS_DIR") "")))
                             (if (string-null? chosen)
                                 (string-append (home-directory "XDG_VIDEOS_DIR" "/Videos")
                                                "/Recordings")
                                 chosen)))))

;;; Geometry: rectangles are #(x y width height) in output-local logical pixels.

(define (rect x y width height) (vector x y width height))
(define (rx r) (vector-ref r 0))
(define (ry r) (vector-ref r 1))
(define (rw r) (vector-ref r 2))
(define (rh r) (vector-ref r 3))

(define (truthy? value) (not (memv value '(#f 0 null))))

;; The rectangles of the windows showing on MONITOR, topmost first: pinned, then
;; fullscreen, then floating, then the rest.
(define (picker-windows clients monitor)
  (let* ((special (field monitor "specialWorkspace"))
         (workspace (if (let ((name (field special "name")))
                          (and (string? name) (not (string-null? name))))
                        (field special "id")
                        (field (field monitor "activeWorkspace") "id")))
         (origin-x (or (field monitor "x") 0))
         (origin-y (or (field monitor "y") 0))
         (rank (lambda (client)
                 (+ (if (truthy? (field client "pinned")) 4 0)
                    (if (truthy? (field client "fullscreen")) 2 0)
                    (if (truthy? (field client "floating")) 1 0)))))
    (filter-map
     (lambda (client)
       (let ((at (field client "at")) (size (field client "size")))
         (and (vector? at) (vector? size)
              (rect (- (vector-ref at 0) origin-x) (- (vector-ref at 1) origin-y)
                    (vector-ref size 0) (vector-ref size 1)))))
     (stable-sort
      (filter (lambda (client)
                (equal? (field (field client "workspace") "id") workspace))
              (if (vector? clients) (vector->list clients) '()))
      (lambda (a b) (> (rank a) (rank b)))))))

(define (contains? r x y)
  (and (<= (rx r) x (+ (rx r) (rw r))) (<= (ry r) y (+ (ry r) (rh r)))))

(define (window-at windows x y)
  (find (lambda (r) (contains? r x y)) windows))

(define (drag-rect x0 y0 x1 y1)
  (rect (min x0 x1) (min y0 y1) (abs (- x1 x0)) (abs (- y1 y0))))

(define (ease t) (- 1 (expt (- 1 t) 3)))

(define (mix a b t) (+ a (* (- b a) t)))

(define (tween-rect from to t)
  (let ((k (ease (max 0 (min 1 t)))))
    (rect (mix (rx from) (rx to) k) (mix (ry from) (ry to) k)
          (mix (rw from) (rw to) k) (mix (rh from) (rh to) k))))

(define (exact-round value) (inexact->exact (round value)))

;; grim's "X,Y WxH" in global coordinates, or #f for an empty selection.
(define (geometry-argument r origin-x origin-y)
  (let ((x (inexact->exact (ceiling (rx r)))) (y (inexact->exact (ceiling (ry r))))
        (w (inexact->exact (floor (rw r)))) (h (inexact->exact (floor (rh r)))))
    (and (> w 0) (> h 0)
         (format #f "~a,~a ~ax~a" (+ x origin-x) (+ y origin-y) w h))))

;;; Model

(define snap-ms 220)
(define fade-ms 330)
(define hide-ms 120)

(define-record-type <picker>
  (%make-picker freeze? clipboard? origin size windows border rounding
                phase frame from to started on-client? press opacity faded
                due request serial send clock queried requery)
  picker?
  (freeze? freeze?)
  (clipboard? clipboard?)
  (origin origin)
  (size size set-size!)
  (windows windows set-windows!)
  (border border)
  (rounding rounding)
  ;; freezing, select, hiding, saving, closing or closed.
  (phase picker-phase set-phase!)
  (frame frame set-frame!)
  (from from set-from!)
  (to picker-selection set-to!)
  (started started set-started!)
  (on-client? on-client? set-on-client!)
  (press press set-press!)
  (opacity opacity-target set-opacity-target!)
  (faded faded set-faded!)
  (due due set-due!)
  (request request set-request!)
  (serial serial set-serial!)
  (send send-proc set-send!)
  (clock clock)
  (queried queried set-queried!)
  (requery requery))

(define* (make-picker #:key freeze? clipboard? monitor (clients #()) cursor
                      (border 2) (rounding 0) (clock panel-monotonic-ms)
                      (requery (lambda () #f)))
  (let* ((size (or (and monitor (monitor-logical-size monitor)) '(1920 . 1080)))
         (windows (picker-windows clients monitor))
         (under (and cursor (window-at windows
                                       (- (car cursor) (or (field monitor "x") 0))
                                       (- (cdr cursor) (or (field monitor "y") 0)))))
         (first (or under
                    (and (pair? windows) (car windows))
                    (rect (- (quotient (car size) 2) 100) (- (quotient (cdr size) 2) 100)
                          200 200))))
    (%make-picker freeze? clipboard?
                  (cons (or (field monitor "x") 0) (or (field monitor "y") 0))
                  size windows border rounding
                  (if freeze? 'freezing 'select)
                  #f first first 0 (and (pair? windows) #t) #f 1 (clock)
                  0 #f 0 #f clock 0 requery)))

(define (picker-closed? model) (eq? (picker-phase model) 'closed))

(define (progress model duration since)
  (min 1 (/ (- ((clock model)) since) duration)))

;; The selection as drawn now.
(define (shown model)
  (if (press model)
      (picker-selection model)
      (tween-rect (from model) (picker-selection model)
                  (progress model (if (eq? (picker-phase model) 'closing) fade-ms snap-ms)
                            (started model)))))

(define (retarget! model target)
  (set-from! model (shown model))
  (set-to! model target)
  (set-started! model ((clock model))))

(define (opacity model)
  (case (picker-phase model)
    ((freezing hiding) 0)
    ((closing) (- 1 (progress model fade-ms (started model))))
    ;; Fades in from when the overlay, or the frozen frame, first appeared.
    (else (progress model fade-ms (faded model)))))

(define (close! model)
  (set-press! model #f)
  (retarget! model (rect 0 0 (car (size model)) (cdr (size model))))
  (set-phase! model 'closing))

(define (send-action! model fields)
  (set-serial! model (+ 1 (serial model)))
  (let ((id (format #f "picker-~a" (serial model))))
    (set-request! model id)
    (catch #t
      (lambda ()
        ((send-proc model) "capture" (append `((type . "action") (request_id . ,id)) fields)))
      (lambda _ (close! model)))))

(define (output-name monitor) (or (field monitor "name") ""))

(define (picker-start! model send! output)
  (set-send! model send!)
  (when (freeze? model)
    (send-action! model `((action . "freeze") (output . ,output)))))

;; MESSAGE is from the capture worker.
(define (picker-message! model message)
  (cond
   ((equal? (field message "type") "unavailable")
    (and (not (eq? (picker-phase model) 'closed))
         (begin (close! model) #t)))
   ((and (equal? (field message "type") "result")
         (request model)
         (equal? (field message "request_id") (request model)))
    (let ((status (field message "status")))
      (cond
       ((equal? status "started") #f)
       ((equal? status "frozen")
        (set-frame! model (field message "frame"))
        (set-phase! model 'select)
        (set-faded! model ((clock model)))
        #t)
       (else
        (set-request! model #f)
        (close! model)
        #t))))
   (else #f)))

(define (capture! model)
  (let ((r (picker-selection model)))
    (cond
     ((not (geometry-argument r 0 0)) #f)
     ((freeze? model)
      (set-phase! model 'saving)
      (send-action! model
                    `((action . "capture_frame")
                      (region . ,(vector (rx r) (ry r) (rw r) (rh r)))
                      (logical . ,(vector (car (size model)) (cdr (size model))))
                      (clipboard_only . ,(and (clipboard? model) #t))))
      #t)
     (else
      ;; The dimming must leave the screen before it is captured.
      (set-phase! model 'hiding)
      (set-due! model (+ ((clock model)) hide-ms))
      #t))))

(define (number value) (if (real? value) value 0))

(define (window-index key)
  (and (string? key) (string-prefix? "pick-window-" key)
       (string->number (substring key (string-length "pick-window-")))))

;; Escape works while the worker is busy too: the overlay holds every input, so a
;; stalled program must not keep it up.  A late result is then ignored.
(define (dismiss! model)
  (and (not (memq (picker-phase model) '(closing closed)))
       (begin
         (set-request! model #f)
         (if (memq (picker-phase model) '(freezing hiding))
             ;; Nothing is drawn yet, so there is nothing to fade.
             (set-phase! model 'closed)
             (close! model))
         #t)))

(define (picker-input! model message)
  (let ((event (field message "event"))
        (x (number (field message "x")))
        (y (number (field message "y"))))
    (cond
     ((and (equal? event "keypress") (equal? (field message "name") "Escape"))
      (dismiss! model))
     ((not (eq? (picker-phase model) 'select)) #f)
     (else
      (cond
      ((equal? event "hover_enter")
       (let ((index (window-index (field message "key"))))
         (and index (not (press model)) (< -1 index (length (windows model)))
              (begin
                (set-on-client! model #t)
                (retarget! model (list-ref (windows model) index))
                #t))))
      ((equal? event "press")
       (retarget! model (picker-selection model))
       (set-press! model (cons x y))
       #t)
      ((equal? event "drag")
       (let ((start (press model)))
         (and start (not (and (= x (car start)) (= y (cdr start))))
              (begin
                (set-on-client! model #f)
                (set-to! model (drag-rect (car start) (cdr start) x y))
                #t))))
      ((equal? event "release")
       (and (press model)
            (begin (set-press! model #f)
                   (set-from! model (picker-selection model))
                   (capture! model))))
      ((equal? event "cancel") (set-press! model #f) #f)
      (else #f))))))

(define requery-ms 500)

;; #t while the scene changes.
(define (picker-tick! model now)
  (case (picker-phase model)
    ((hiding)
     (and (due model) (>= now (due model))
          (begin
            (set-due! model #f)
            (send-action!
             model `((action . "capture_geometry")
                     (geometry . ,(geometry-argument (picker-selection model)
                                                     (car (origin model)) (cdr (origin model))))
                     (clipboard_only . ,(and (clipboard? model) #t))))
            #t)))
    ((closing)
     (when (>= (- now (started model)) fade-ms) (set-phase! model 'closed))
     #t)
    ((select)
     ;; Windows keep moving under a live picker; a frozen one keeps its own.
     (when (and (not (freeze? model)) (not (press model))
                (>= (- now (queried model)) requery-ms))
       (set-queried! model now)
       (let ((next ((requery model))))
         (when next (set-windows! model next))))
     (or (< (- now (started model)) (+ snap-ms 60))
         (< (- now (faded model)) (+ fade-ms 60))))
    (else #f)))

(define (picker-viewport! model width height)
  (set-size! model (cons (exact-round width) (exact-round height))))

;;; Scene

(define (with-alpha color alpha)
  (vector (vector-ref color 0) (vector-ref color 1) (vector-ref color 2) alpha))

(define (fill key x y width height color order)
  `((key . ,key) (kind . "rect") (order . ,order)
    (bounds . ,(vector x y (max 0 width) (max 0 height))) (color . ,color)))

(define (path key x y width height color order commands stroke)
  `((key . ,key) (kind . "path") (order . ,order)
    (bounds . ,(vector x y (max 0 width) (max 0 height))) (color . ,color)
    (path . ((commands . ,commands)
             ,@(if stroke
                   `((fill . #f) (stroke . ((width . ,stroke))))
                   '((fill . #t)))))))

(define (rounded-outline width height inset radius)
  (let* ((lo (exact->inexact inset)) (right (- width inset)) (bottom (- height inset))
         (r (max 0 (min radius (/ (- right lo) 2) (/ (- bottom lo) 2)))))
    (vector (vector "M" (+ lo r) lo)
            (vector "L" (- right r) lo)
            (vector "Q" right lo right (+ lo r))
            (vector "L" right (- bottom r))
            (vector "Q" right bottom (- right r) bottom)
            (vector "L" (+ lo r) bottom)
            (vector "Q" lo bottom lo (- bottom r))
            (vector "L" lo (+ lo r))
            (vector "Q" lo lo (+ lo r) lo)
            #("Z"))))

;; The slivers between a square hole and its rounded corners.
(define (corner-fills x y width height radius color)
  (let ((r (min radius (/ width 2) (/ height 2))))
    (if (<= r 0)
        '()
        (list
         (path "pick-corner-tl" x y r r color 2
               (vector (vector "M" 0 0) (vector "L" r 0) (vector "Q" 0 0 0 r) #("Z")) #f)
         (path "pick-corner-tr" (+ x width (- r)) y r r color 2
               (vector (vector "M" r 0) (vector "L" 0 0) (vector "Q" r 0 r r) #("Z")) #f)
         (path "pick-corner-bl" x (+ y height (- r)) r r color 2
               (vector (vector "M" 0 r) (vector "L" 0 0) (vector "Q" 0 r r r) #("Z")) #f)
         (path "pick-corner-br" (+ x width (- r)) (+ y height (- r)) r r color 2
               (vector (vector "M" r r) (vector "L" r 0) (vector "Q" r r 0 r) #("Z")) #f)))))

(define (frame-nodes model alpha)
  (let ((frame (frame model)))
    (if (not frame)
        '()
        (let ((scale (exact->inexact (/ (car (size model)) (field frame "width")))))
          (map (lambda (tile index)
                 `((key . ,(format #f "pick-frame-~a" index)) (kind . "image") (order . 0)
                   (image . ((asset . ,(field tile "asset"))))
                   (color . ,(vector 1.0 1.0 1.0 alpha))
                   (bounds . ,(vector (* scale (field tile "x")) (* scale (field tile "y"))
                                      (* scale (field tile "width"))
                                      (* scale (field tile "height"))))))
               (vector->list (field frame "tiles"))
               (iota (vector-length (field frame "tiles"))))))))

(define (selection-nodes model alpha)
  (let* ((r (shown model))
         (x (exact->inexact (rx r))) (y (exact->inexact (ry r)))
         (w (exact->inexact (rw r))) (h (exact->inexact (rh r)))
         (width (car (size model))) (height (cdr (size model)))
         (dim (with-alpha (theme-color 'primary-soft) (* 0.3 alpha)))
         (rounding (if (on-client? model) (rounding model) 0))
         ;; The renderer rejects strokes wider than 16.
         (border (min 16 (if (on-client? model) (border model) 2))))
    (append
     (list (fill "pick-dim-top" 0 0 width y dim 1)
           (fill "pick-dim-bottom" 0 (+ y h) width (- height y h) dim 1)
           (fill "pick-dim-left" 0 y x h dim 1)
           (fill "pick-dim-right" (+ x w) y (- width x w) h dim 1))
     (corner-fills x y w h rounding dim)
     (if (> border 0)
         (let ((ow (+ w (* 2 border))) (oh (+ h (* 2 border))))
           (list (path "pick-border" (- x border) (- y border) ow oh
                       (with-alpha (theme-color 'primary) alpha) 3
                       (rounded-outline ow oh (/ border 2)
                                        (if (> rounding 0) (+ rounding (/ border 2)) 0))
                       border)))
         '()))))

(define (hit-node key r order . extra)
  `((key . ,key) (kind . "rect") (order . ,order) (input . #t)
    (bounds . ,(vector (rx r) (ry r) (rw r) (rh r))) (color . #(0 0 0 0)) ,@extra))

(define (picker-nodes model)
  (let ((alpha (exact->inexact (opacity model)))
        (count (length (windows model))))
    (list->vector
     (append
      (list (hit-node "pick-background" (rect 0 0 (car (size model)) (cdr (size model))) 4
                      '(autofocus . #t)))
      ;; Later nodes are hit first, so the topmost window goes last.
      (reverse (map (lambda (r index)
                      (hit-node (format #f "pick-window-~a" index) r (- (+ 5 count) index)))
                    (windows model) (iota count)))
      (frame-nodes model alpha)
      (if (memq (picker-phase model) '(freezing hiding closed))
          '()
          (selection-nodes model alpha))))))

;;; Panel hooks for (hearth panel-host)

(export make-panel panel-nodes panel-data panel-message! panel-worker-specs panel-input!
        panel-input-stale? panel-start! panel-tick! panel-closed? panel-viewport!)

(define (hypr-option name)
  (let ((value (field (hypr-json (string-append "getoption " name)) "int")))
    (and (integer? value) value)))

;; The monitor this picker covers, or the focused one when it was not told.
(define (own-monitor)
  (let ((monitors (hypr-monitors)) (output (getenv "HEARTH_PANEL_OUTPUT")))
    (and monitors
         (or (and output (find (lambda (m) (equal? output (field m "name"))) monitors))
             (find (lambda (m) (eq? #t (field m "focused"))) monitors)
             (and (pair? monitors) (car monitors))))))

(define outputs (make-weak-key-hash-table))

(define (make-panel name)
  (let* ((parts (string-split name #\-))
         (monitor (own-monitor))
         (position (hypr-json "cursorpos"))
         (model (make-picker
                 #:freeze? (and (member "freeze" parts) #t)
                 #:clipboard? (and (member "clip" parts) #t)
                 #:monitor monitor
                 #:clients (or (hypr-json "clients") #())
                 #:cursor (and (field position "x") (cons (field position "x")
                                                          (field position "y")))
                 #:border (or (hypr-option "general:border_size") 1)
                 #:rounding (or (hypr-option "decoration:rounding") 0)
                 #:requery (lambda ()
                             (let ((monitor (own-monitor))
                                   (clients (hypr-json "clients")))
                               (and monitor clients (picker-windows clients monitor)))))))
    (hashq-set! outputs model (output-name monitor))
    model))

(define (panel-nodes model) (picker-nodes model))
;; A host stage would otherwise animate the guest in and out, moving a frozen frame.
(define (panel-data _model)
  '((sensitive . #t) (surface . "areapicker") (reveal . null)))
(define (panel-worker-specs _model) (list (capture-worker-spec)))
(define (panel-start! model send!) (picker-start! model send! (hashq-ref outputs model "")))
(define (panel-message! model _worker message _send!) (picker-message! model message))
(define (panel-input! model message _channel _epoch _applied _sequence _send!)
  (picker-input! model message))
(define (panel-input-stale? _model message)
  (and (member (field message "event") '("press" "drag" "release" "hover_enter" "keypress")) #t))
(define (panel-tick! model now) (picker-tick! model now))
(define (panel-closed? model) (picker-closed? model))
(define (panel-viewport! model width height) (picker-viewport! model width height))
