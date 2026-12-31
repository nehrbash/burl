(define-module (burl panels display)
  #:declarative? #f
  #:use-module (burl panel-kit)
  #:use-module (burl panel-view)
  #:use-module (burl panels display-view)
  #:use-module ((hearth ui) #:select (ui-field))
  #:use-module (hearth view)
  #:use-module (hearth components)
  #:use-module (ice-9 match)
  #:use-module (rnrs bytevectors)
  #:use-module (srfi srfi-1)
  #:use-module (srfi srfi-9)
  #:export (make-display-ui display-ui-update! display-ui-nodes display-ui-view display-ui-drawing
            display-ui-data display-ui-activate! display-ui-input! display-ui-dismiss!
            display-ui-tick! display-ui-status display-ui-selected
            canvas-fit snap-position quantise-scale next-scale))

(define (field value key) (and (list? value) (ui-field value key)))
(define (items value key) (let ((result (field value key))) (if (vector? result) (vector->list result) '())))
(define (bounded? value limit)
  (and (string? value) (<= (bytevector-length (string->utf8 value)) limit)
       (not (string-index value #\nul))))
(define (require value message) (unless value (error message)))
(define (token? value) (and (bounded? value 512) (positive? (string-length value))))
(define (find-monitor snapshot identity)
  (find (lambda (monitor) (equal? identity (field monitor "identity")))
        (items snapshot "monitors")))

(define canvas-height 180)
(define canvas-pad 16)
(define snap-pixels 16)
(define max-mode-rows 64)

;; DRAG is (IDENTITY PRESS-X PRESS-Y START-X START-Y X Y), or #f.
(define-record-type <display-ui>
  (%make-ui envelope staged selected status serial width pending deadline drag modes-open seconds
            drawing)
  display-ui?
  (envelope envelope set-envelope!)
  (staged staged set-staged!)
  (selected display-ui-selected set-selected!)
  (status display-ui-status set-status!)
  (serial serial set-serial!)
  (width width set-width!)
  (pending pending set-pending!)
  (deadline deadline set-deadline!)
  (drag drag set-drag!)
  (modes-open modes-open? set-modes-open!)
  (seconds seconds set-seconds!)
  (drawing display-ui-drawing))

(define (make-display-ui)
  (%make-ui #f #f #f "Waiting for compositor" 0 372 #f #f #f #f #f (make-panel-view)))

(define (display-ui-data model)
  `((service . "display") (selected . ,(or (display-ui-selected model) ""))
    (preview_deadline_ms . ,(or (deadline model) 'null))))

(define (invalidate! model)
  (set-drag! model #f)
  (set-modes-open! model #f))

(define (clear-preview! model)
  (set-deadline! model #f)
  (set-seconds! model #f)
  (set-pending! model #f)
  (set-staged! model #f))

(define (validate-mode mode)
  (require (and (integer? (field mode "width")) (<= 1 (field mode "width") 32768)
                (integer? (field mode "height")) (<= 1 (field mode "height") 32768)
                (number? (field mode "refresh_hz")) (> (field mode "refresh_hz") 0)
                (<= (field mode "refresh_hz") 1000))
           "Invalid display mode"))

(define (validate-snapshot snapshot)
  (require (and (token? (field snapshot "owner")) (integer? (field snapshot "generation"))
                (vector? (field snapshot "monitors")) (<= 1 (vector-length (field snapshot "monitors")) 32))
           "Invalid display snapshot")
  (for-each
    (lambda (monitor)
      (let ((config (field monitor "config")) (brightness (field monitor "brightness")))
        (require (and (token? (field monitor "identity")) (bounded? (field monitor "name") 256)
                      (bounded? (field monitor "description") 4096)
                      (equal? (field monitor "identity") (field config "identity"))
                      (boolean? (field config "enabled")) (integer? (field config "x"))
                      (integer? (field config "y")) (number? (field config "scale"))
                      (<= 0.5 (field config "scale") 3.0) (integer? (field config "transform"))
                      (<= 0 (field config "transform") 7)
                      (member (field config "bit_depth") '(8 10))
                      (or (eq? (field config "vrr") 'null)
                          (and (integer? (field config "vrr")) (<= 0 (field config "vrr") 3)))
                      (vector? (field monitor "available_modes"))
                      (list? (field brightness "adapter")))
                 "Invalid display monitor"))
      (let ((mode (field (field monitor "config") "mode")))
        (unless (eq? mode 'null) (validate-mode mode)))
      (for-each validate-mode (items monitor "available_modes")))
    (items snapshot "monitors"))
  (require (or (eq? (field snapshot "config_error") 'null)
               (bounded? (field snapshot "config_error") 1024))
           "Invalid display config status")
  snapshot)

(define (display-ui-update! model message)
  (let ((service (field message "service")) (type (field message "type")))
    (cond
      ((equal? service "display")
       (if (equal? (field message "status") "available")
           (let* ((snapshot (validate-snapshot (field message "state")))
                  (was-available (equal? (field (envelope model) "status") "available"))
                  (old (and (envelope model) (field (envelope model) "state")))
                  (generation-changed (or (not old)
                                          (not (equal? (field old "generation") (field snapshot "generation")))))
                  (owner-changed (and old (not (equal? (field old "owner") (field snapshot "owner"))))))
             (when (or generation-changed owner-changed)
               (invalidate! model))
             (when (and generation-changed (staged model))
               (set-staged! model #f)
               (unless (integer? (field snapshot "preview_deadline_ms"))
                 (set-status! model "Display state changed; staged edits were discarded")))
             (when owner-changed
               (clear-preview! model)
               (set-status! model "Compositor changed; refresh before editing"))
             (set-envelope! model message)
             (when (string? (field snapshot "config_error"))
               (set-status! model (field snapshot "config_error")))
             (unless (find-monitor snapshot (display-ui-selected model))
               (set-selected! model (field (car (items snapshot "monitors")) "identity")))
             (when (integer? (field snapshot "preview_deadline_ms"))
               (set-deadline! model (field snapshot "preview_deadline_ms")))
             (unless (integer? (field snapshot "preview_deadline_ms"))
               (set-deadline! model #f))
             (when (and (not was-available) (not owner-changed))
               (set-status! model "Display settings")))
           (begin
             (clear-preview! model)
             (invalidate! model)
             (set-envelope! model message)
             (set-status! model "Display service unavailable"))))
      ((equal? type "result")
       (when (and (pending model) (equal? (field message "request_id") (pending model)))
         (set-pending! model #f)
         (if (member (field message "status") '("previewing" "kept" "reverted" "expired"))
             (begin
               (invalidate! model)
               (set-deadline! model
                 (if (equal? (field message "status") "previewing")
                     (and (integer? (field message "deadline_ms")) (field message "deadline_ms"))
                     #f))
               (when (member (field message "status") '("kept" "reverted" "expired"))
                 (set-staged! model #f))
               (set-status! model (match (field message "status")
                                    ("previewing" "Previewing; Keep or Revert within 15 seconds")
                                    ("kept" "Display settings saved")
                                    ("reverted" "Display settings reverted")
                                    (_ "Preview expired and was reverted"))))
             (if (equal? (field message "status") "brightness_set")
                 (set-status! model "Brightness updated")
                 (begin
                   (set-staged! model #f)
                   (set-status! model "Display action failed; refresh before retrying"))))))
      (else (error "Unexpected display worker message")))))

(define (snapshot model)
  (and (equal? (field (envelope model) "status") "available")
       (field (envelope model) "state")))

(define (base-configs model)
  (or (staged model)
      (map (lambda (monitor) (field monitor "config")) (items (snapshot model) "monitors"))))

(define (config-for model identity)
  (find (lambda (config) (equal? (field config "identity") identity))
        (base-configs model)))

(define (selected-config model) (config-for model (display-ui-selected model)))

(define (replace-assoc object key value)
  (acons key value (alist-delete key object)))

(define (editable? model)
  (not (string? (field (snapshot model) "config_error"))))

(define (stage! model identity update)
  (if (not (editable? model))
      (begin (set-status! model (field (snapshot model) "config_error")) #f)
      (begin
        (let ((next (map (lambda (config)
                           (if (equal? (field config "identity") identity) (update config) config))
                         (base-configs model))))
          (set-staged! model next))
        (invalidate! model)
        (set-status! model "Edits staged; Apply to test them")
        #t)))

(define (stage-selected! model update) (stage! model (display-ui-selected model) update))

(define (send-action! model action send)
  (let* ((snapshot (snapshot model))
         (next-serial (+ 1 (serial model)))
         (request-id (format #f "display-~a" next-serial))
         (request `((type . "action")
                    (request . ((request_id . ,request-id)
                                (owner . ,(field snapshot "owner"))
                                (generation . ,(field snapshot "generation"))
                                (action . ,action))))))
    (set-serial! model next-serial)
    (set-pending! model request-id)
    (send request)))

(define (preview! model send)
  (send-action! model `((action . "preview") (configs . ,(list->vector (base-configs model)))) send))

;;; Geometry

(define (config-mode model config)
  (let ((mode (field config "mode")))
    (if (list? mode)
        mode
        (let ((available (items (find-monitor (snapshot model) (field config "identity")) "available_modes")))
          (if (pair? available) (car available) '(("width" . 1920) ("height" . 1080)))))))

;; Logical size on screen: pixels over scale, sides swapped for quarter turns.
(define (logical-size model config)
  (let* ((mode (config-mode model config))
         (scale (field config "scale"))
         (w (/ (field mode "width") scale))
         (h (/ (field mode "height") scale)))
    (if (odd? (field config "transform")) (cons h w) (cons w h))))

;; (X Y W H) of every enabled monitor, keyed by its snapshot index.
;; (IDENTITY X Y W H) of every enabled monitor.
(define (enabled-rects model)
  (filter-map
    (lambda (monitor)
      (let* ((identity (field monitor "identity"))
             (config (config-for model identity)))
        (and (field config "enabled")
             (let ((size (logical-size model config)))
               (list identity (field config "x") (field config "y") (car size) (cdr size))))))
    (items (snapshot model) "monitors")))

;; (FIT ORIGIN-X ORIGIN-Y) mapping logical positions into a WIDTH by HEIGHT canvas.
(define (canvas-fit rects width height pad)
  (if (null? rects)
      (list 0.1 0 0)
      (let* ((min-x (apply min (map second rects)))
             (min-y (apply min (map third rects)))
             (span-w (max 1 (- (apply max (map (lambda (r) (+ (second r) (fourth r))) rects)) min-x)))
             (span-h (max 1 (- (apply max (map (lambda (r) (+ (third r) (fifth r))) rects)) min-y)))
             (avail-w (- width (* 2 pad)))
             (avail-h (- height (* 2 pad)))
             (fit (exact->inexact (min (/ avail-w span-w) (/ avail-h span-h)))))
        (list fit
              (- min-x (/ (- (/ avail-w fit) span-w) 2))
              (- min-y (/ (- (/ avail-h fit) span-h) 2))))))

;; Snaps a W by H tile at X Y onto the edges of OTHERS, within THRESHOLD logical pixels.
(define (snap-position x y w h others threshold)
  (define (nearest value candidates)
    (let loop ((rest candidates) (best value) (distance threshold))
      (cond ((null? rest) best)
            ((< (abs (- (car rest) value)) distance)
             (loop (cdr rest) (car rest) (abs (- (car rest) value))))
            (else (loop (cdr rest) best distance)))))
  (define (edges start size extent)
    (list start (+ start size) (- start extent) (- (+ start size) extent)))
  (cons (nearest x (append-map (lambda (r) (edges (second r) (fourth r) w)) others))
        (nearest y (append-map (lambda (r) (edges (third r) (fifth r) h)) others))))

(define (whole-scale? width height candidate)
  (and (<= 1/2 candidate 3) (integer? (/ width candidate)) (integer? (/ height candidate))))

;; Hyprland only takes scales that leave a whole logical size, in 1/120 steps.
(define (quantise-scale scale width height)
  (let ((base (inexact->exact (round (* scale 120)))))
    (let loop ((distance 0))
      (if (> distance 90)
          (/ (round (* scale 100)) 100.0)
          (let ((found (find (lambda (n) (whole-scale? width height (/ n 120)))
                             (list (- base distance) (+ base distance)))))
            (if found (exact->inexact (/ found 120)) (loop (+ distance 1))))))))

;; The next valid scale beyond CURRENT in DIRECTION, a quarter step away when possible.
(define (next-scale current direction width height)
  (let* ((now (inexact->exact (round (* current 120))))
         (goal (+ now (* direction 30)))
         (beyond? (lambda (n) (and (positive? (* direction (- n now)))
                                   (whole-scale? width height (/ n 120))))))
    (let loop ((distance 0))
      (if (> distance 90)
          current
          (let ((found (find beyond? (list (+ goal (* direction distance))
                                           (- goal (* direction distance))))))
            (if found (exact->inexact (/ found 120)) (loop (+ distance 1))))))))

;; A monitor that was off has no position of its own, so it lands right of the rest.
(define (right-edge model)
  (fold (lambda (rect edge) (max edge (+ (second rect) (fourth rect)))) 0 (enabled-rects model)))

(define (toggle-enabled! model send)
  (let* ((config (selected-config model))
         (enabled (field config "enabled")))
    (cond
      ((and enabled (= 1 (count (lambda (config) (field config "enabled")) (base-configs model))))
       (set-status! model "At least one display must remain enabled"))
      (else
       (let ((edge (inexact->exact (round (right-edge model)))))
         (when (stage-selected! model
                 (lambda (value)
                   (let ((next (replace-assoc value "enabled" (not enabled))))
                     (if enabled next (replace-assoc (replace-assoc next "x" edge) "y" 0)))))
           (preview! model send)))))))

;;; Input

(define (idle? model)
  (and (snapshot model) (editable? model) (not (pending model)) (not (deadline model))))

(define (drag-start! model identity x y)
  (let ((config (config-for model identity)))
    (and config (field config "enabled")
         (begin
           (set-drag! model (list identity x y (field config "x") (field config "y")
                                  (field config "x") (field config "y")))
           #t))))

(define (drag-move! model x y)
  (match (drag model)
    ((identity px py sx sy _ _)
     (let* ((rects (enabled-rects model))
            (fit (car (canvas-fit rects (width model) canvas-height canvas-pad)))
            (size (logical-size model (config-for model identity)))
            (position (snap-position (+ sx (/ (- x px) fit)) (+ sy (/ (- y py) fit))
                                     (car size) (cdr size)
                                     (remove (lambda (r) (equal? (car r) identity)) rects)
                                     (/ snap-pixels fit))))
       (set-drag! model (list identity px py sx sy
                              (inexact->exact (round (car position)))
                              (inexact->exact (round (cdr position)))))
       #t))
    (_ #f)))

(define (drag-end! model send)
  (match (drag model)
    ((identity _ _ sx sy x y)
     (set-drag! model #f)
     (cond ((and (= sx x) (= sy y)) #t)
           (else
            (when (stage! model identity
                          (lambda (value) (replace-assoc (replace-assoc value "x" x) "y" y)))
              (preview! model send))
            #t)))
    (_ #f)))

(define (tile-input! model identity message send)
  (let ((event (field message "event"))
        (x (field message "x"))
        (y (field message "y")))
    (cond
      ((and (equal? event "press") (number? x) (number? y) (idle? model))
       (set-selected! model identity)
       (drag-start! model identity x y))
      ((and (equal? event "drag") (drag model) (number? x) (number? y) (idle? model))
       (drag-move! model x y))
      ((and (equal? event "release") (drag model)) (drag-end! model send))
      ((equal? event "cancel") (and (drag model) (begin (set-drag! model #f) #t)))
      (else #f))))

(define (cycle-selection! model step)
  (let* ((monitors (items (snapshot model) "monitors"))
         (index (or (list-index (lambda (item) (equal? (field item "identity") (display-ui-selected model)))
                                monitors)
                    0)))
    (set-selected! model (field (list-ref monitors (modulo (+ index step) (length monitors))) "identity"))
    (invalidate! model)))

(define (adjust-brightness! model step send)
  (let ((percent (field (field (find-monitor (snapshot model) (display-ui-selected model)) "brightness")
                        "percent")))
    (if (integer? percent)
        (send-action! model `((action . "set_brightness") (identity . ,(display-ui-selected model))
                              (percent . ,(max 0 (min 100 (+ percent step)))))
                      send)
        (set-status! model "Brightness control is unavailable for this display"))))

(define (step-scale! model direction)
  (stage-selected! model
    (lambda (value)
      (let ((mode (config-mode model value)))
        (replace-assoc value "scale"
                       (next-scale (field value "scale") direction
                                   (field mode "width") (field mode "height")))))))

(define (act! model action send)
  (match action
    (('select-step step) (cycle-selection! model step))
    ('modes (set-modes-open! model (not (modes-open? model))))
    (('mode index)
     (let ((modes (items (find-monitor (snapshot model) (display-ui-selected model)) "available_modes")))
       (when (< index (length modes))
         (stage-selected! model
           (lambda (value) (replace-assoc value "mode" (list-ref modes index)))))))
    (('scale direction) (step-scale! model direction))
    ('rotate
     (stage-selected! model
       (lambda (value)
         (let ((t (field value "transform")))
           (replace-assoc value "transform" (+ (* 4 (quotient t 4)) (modulo (+ t 1) 4)))))))
    (('move axis delta)
     (stage-selected! model
       (lambda (value) (replace-assoc value axis (+ (field value axis) delta)))))
    ('bit-depth
     (stage-selected! model
       (lambda (value)
         (replace-assoc value "bit_depth" (if (= 10 (field value "bit_depth")) 8 10)))))
    ('vrr
     (stage-selected! model
       (lambda (value)
         (let ((policy (field value "vrr")))
           (replace-assoc value "vrr" (if (integer? policy) (modulo (+ policy 1) 4) 0))))))
    ('enable (toggle-enabled! model send))
    (('brightness step) (adjust-brightness! model step send))
    ('reset
     (set-staged! model #f)
     (invalidate! model)
     (set-status! model "Staged edits discarded"))
    ('preview (preview! model send))
    ('keep (send-action! model '((action . "keep")) send))
    ('revert (send-action! model '((action . "revert")) send))))

(define (perform model send)
  (lambda (action message)
    (match action
      (('tile identity) (tile-input! model identity message send))
      (('select identity)
       (and (find-monitor (snapshot model) identity)
            (begin
              (unless (equal? identity (display-ui-selected model))
                (set-selected! model identity)
                (invalidate! model))
              #t)))
      (_ (and (snapshot model) (not (pending model))
              (or (not (deadline model)) (memq action '(keep revert)))
              (begin (act! model action send) #t))))))

(define (display-ui-input! model message send)
  (panel-view-event! (display-ui-drawing model) message (perform model send)))

(define (display-ui-activate! model key send)
  (panel-view-event! (display-ui-drawing model) key (perform model send)))

;; Whether there was a preview to revert or an open mode list to close.
(define (display-ui-dismiss! model send)
  (cond ((not (snapshot model)) #f)
        ((deadline model) ((perform model send) 'revert #f) #t)
        ((and (modes-open? model) (editable? model)) ((perform model send) 'modes #f) #t)
        (else #f)))

(define (seconds-left model now-ms)
  (and (deadline model) (max 0 (quotient (+ (- (deadline model) now-ms) 999) 1000))))

(define (display-ui-tick! model now-ms)
  (let ((left (seconds-left model now-ms)))
    (when (and left (>= now-ms (deadline model)))
      (set-status! model "Preview deadline passed; waiting for service rollback"))
    (and (not (equal? left (seconds model)))
         (begin (set-seconds! model left) #t))))

;;; Scene

(define (vrr-label config)
  (match (field config "vrr")
    (0 "off") (1 "always") (2 "fullscreen") (3 "fullscreen video/game") (_ "inherit global")))

(define transform-labels #("Normal" "90°" "180°" "270°"))

(define (transform-label t)
  (string-append (if (>= t 4) "Flipped " "") (vector-ref transform-labels (modulo t 4))))

(define (mode-label mode)
  (if (list? mode)
      (format #f "~a×~a  ~aHz" (field mode "width") (field mode "height")
              (inexact->exact (round (field mode "refresh_hz"))))
      "Preferred"))

(define (canvas-view model)
  (let* ((rects (enabled-rects model))
         (frame (canvas-fit rects (width model) canvas-height canvas-pad))
         (fit (first frame)))
    (display-canvas
     (width model) canvas-height
     (map (match-lambda
            ((identity x y w h)
             (let* ((dragged (and (drag model) (equal? identity (car (drag model))) (drag model)))
                    (lx (if dragged (list-ref dragged 5) x))
                    (ly (if dragged (list-ref dragged 6) y)))
               (list identity (field (find-monitor (snapshot model) identity) "name")
                     (+ canvas-pad (* (- lx (second frame)) fit) 2)
                     (+ canvas-pad (* (- ly (third frame)) fit) 2)
                     (max 1 (- (* w fit) 4))
                     (max 1 (- (* h fit) 4))
                     (cond (dragged 'dragged)
                           ((equal? identity (display-ui-selected model)) 'picked)
                           (else #f))))))
          rects))))

(define (small-button glyph label action)
  (icon-button glyph label action #:fill 'surface-raised #:size 30))

(define (controls-view model page?)
  (let* ((monitor (find-monitor (snapshot model) (display-ui-selected model)))
         (config (selected-config model))
         (modes (items monitor "available_modes"))
         (vrr (vrr-label config)))
    (column #:gap 6
      (setting-line (mode-label (field config "mode"))
        (pill (if (modes-open? model) "Close" "Choose") 'modes #:pad #(5 14 5 14)
              #:glyph (if (modes-open? model) "expand_less" "expand_more")))
      (and (modes-open? model)
           (scroll #:gap 2 #:max-height 180
             (map (lambda (mode index)
                    (radio-row (mode-label mode) (equal? mode (field config "mode")) (list 'mode index)))
                  (take modes (min max-mode-rows (length modes)))
                  (iota (min max-mode-rows (length modes))))))
      (setting-line (format #f "Scale: ~,3f×" (field config "scale"))
        (small-button "remove" "Smaller" '(scale -1))
        (small-button "add" "Larger" '(scale 1)))
      (setting-line (format #f "Transform: ~a" (transform-label (field config "transform")))
        (small-button "cached" "Rotate" 'rotate))
      (setting-line "10-bit colour" (switch (= 10 (field config "bit_depth")) 'bit-depth))
      (setting-line "Output enabled" (switch (eq? (field config "enabled") #t) 'enable))
      (setting-line (format #f "Position: ~a, ~a" (field config "x") (field config "y"))
        ;; The icon subset has no four-way arrows.
        (small-pill "←" '(move "x" -100))
        (small-pill "→" '(move "x" 100))
        (small-pill "↑" '(move "y" -100))
        (small-pill "↓" '(move "y" 100)))
      (if page?
          (pill (format #f "VRR: ~a" vrr) 'vrr #:glyph "cached" #:pad #(5 14 5 14))
          (caption (format #f "VRR policy: ~a" vrr)))
      (and (staged model)
           (row #:gap 8
             (small-pill "Reset" 'reset #:grow 1)
             (small-pill "Apply" 'preview #:tone 'primary #:grow 1))))))

(define (detail-view model page?)
  (let* ((monitor (find-monitor (snapshot model) (display-ui-selected model)))
         (percent (field (field monitor "brightness") "percent"))
         (error-text (field (snapshot model) "config_error"))
         (live? (not (deadline model))))
    (column #:gap 8
      (and (deadline model)
           (column #:gap 8 #:pad 12 #:fill 'primary-soft #:radius 12
             (text (format #f "Keep these display changes? Reverting in ~as" (or (seconds model) 15))
                   #:overflow "wrap")
             (row #:gap 8
               (small-pill "Revert" 'revert #:grow 1)
               (small-pill "Keep" 'keep #:tone 'primary #:grow 1))))
      (row #:align "center" #:gap 8
        (small-button "chevron_left" "Previous monitor" (and live? '(select-step -1)))
        (column #:grow 1 #:basis 0 #:min-width 0 #:align "center"
          (heading (field monitor "name"))
          (caption (field monitor "description") #:max-width "100%"))
        (small-button "chevron_right" "Next monitor" (and live? '(select-step 1))))
      (setting-line (if (integer? percent)
                        (format #f "Brightness: ~a%" percent)
                        "Brightness: unsupported")
        (small-button "remove" "Dimmer" (and live? '(brightness -10)))
        (small-button "add" "Brighter" (and live? '(brightness 10))))
      (cond ((string? error-text) (caption error-text #:tone 'danger #:overflow "wrap"))
            (live? (controls-view model page?))
            (else #f)))))

;; On the settings page the shell has the title, and VRR can be changed.
(define (display-ui-view model canvas-width page?)
  (set-width! model canvas-width)
  (let ((state (snapshot model)))
    (panel-body (+ canvas-width 48)
      (and (not page?) (title "Monitors"))
      (and (not (equal? (display-ui-status model) "Display settings"))
           (caption (display-ui-status model) #:overflow "wrap"))
      (and state (not (string? (field state "config_error"))) (canvas-view model))
      ;; Keyed so that a press held while the display under it changes is dropped.
      (if state
          (each (target (list (format #f "~a ~a ~a" (field state "owner") (field state "generation")
                                      (display-ui-selected model)))
                        #:key target)
            (detail-view model page?))
          (caption "Display inventory is unavailable")))))

(define (display-ui-nodes model)
  (panel-view-nodes! (display-ui-drawing model) "display-panel" (display-ui-view model 372 #f)))

;;; Panel hooks for (hearth panel-host)

(export make-panel panel-nodes panel-data panel-message! panel-activate! panel-worker-specs panel-input!
        panel-input-stale? panel-tick!)
(define (make-panel _name) (make-display-ui))
(define (panel-nodes model) (display-ui-nodes model))
(define (panel-data model) (display-ui-data model))
(define (panel-worker-specs _model)
  (list (acons 'shutdown_grace_ms 16000 (panel-worker "display" "hearth-display" #()))))
(define (panel-message! model worker message _send!)
  (unless (equal? worker "display") (error "Unknown display worker" worker))
  (display-ui-update! model (panel-service-envelope message "display"))
  #t)
(define (panel-activate! model key send!)
  (display-ui-activate! model key (panel-send-to send! "display"))
  #t)
(define (panel-input! model message channel _epoch _applied _sequence send!)
  (and (panel-desktop-input? message channel)
       (display-ui-input! model message (panel-send-to send! "display"))))
;; A drag outruns the scene it causes.
(define (panel-input-stale? model message)
  (panel-view-stale? (display-ui-drawing model) message))
(define (panel-tick! model _now)
  (display-ui-tick! model (panel-wall-ms)))
