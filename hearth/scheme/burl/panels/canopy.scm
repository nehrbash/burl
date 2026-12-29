;; Every workspace's bough at once, grown out of its card on the bar with each window as a
;; node, and vines that twine round the chosen window's preview: the window switcher for a
;; held Alt+Tab, or left open to browse.
(define-module (burl panels canopy)
  #:declarative? #f
  #:use-module (burl hypr-ipc)
  #:use-module (burl panel-kit)
  #:use-module (burl panels switcher)
  #:use-module (burl panels workspace)
  #:use-module (burl places)
  #:use-module (burl popout-kit)
  #:use-module (hearth controls)
  #:use-module (hearth panel)
  #:use-module (hearth theme)
  #:use-module (ice-9 format)
  #:use-module (ice-9 match)
  #:use-module (ice-9 textual-ports)
  #:use-module (srfi srfi-1)
  #:use-module (srfi srfi-9)
  #:use-module (srfi srfi-13)
  #:export (make-canopy canopy-nodes canopy-tick! canopy-input! canopy-activate!
            canopy-viewport! canopy-capabilities! canopy-closed? canopy-selected
            canopy-tips))

(define (field value key)
  (and (pair? value) (let ((entry (assoc key value))) (and entry (cdr entry)))))

;;; Boughs

(define (workspace-order name)
  (or (string->number name) (if (string-prefix? "special:" name) +inf.0 1000)))

;; ((NAME . WINDOWS) ...) in the order of their cards in PLACES, else numbered workspaces
;; first and scratchpads last.  Each window is a (burl panels switcher) one; within a bough
;; they keep a steady order.
(define (boughs clients places)
  (let* ((clients (cond ((vector? clients) (vector->list clients))
                        ((list? clients) clients)
                        (else '())))
         (place (lambda (window)
                  (let ((client (find (lambda (c)
                                        (equal? (field c "address") (assq-ref window 'address)))
                                      clients)))
                    (or (field (field client "workspace") "name") ""))))
         (placed (map (lambda (window) (cons (place window) window)) (window-list clients)))
         (names (delete-duplicates (map car placed))))
    (map (lambda (name)
           (cons name (sort (filter-map (lambda (entry) (and (equal? (car entry) name) (cdr entry)))
                                        placed)
                            (lambda (a b)
                              (string<? (assq-ref a 'address) (assq-ref b 'address))))))
         (sort names (lambda (a b)
                       (let* ((at (lambda (name) (assoc-ref places name)))
                              (both? (and (at a) (at b)))
                              (x (if both? (at a) (workspace-order a)))
                              (y (if both? (at b) (workspace-order b))))
                         (or (< x y) (and (= x y) (string<? a b)))))))))

(define bar-width 60)
(define edge-gap 56)
(define grow-ms 620)
(define settle-ms 400)
(define vines-ms 1500)

;; The top and height of the band each of COUNT boughs has on a screen HEIGHT tall, the
;; whole crown a little above the middle.
(define (bands count height)
  (let ((band (min 176 (/ (- height (* 2 edge-gap)) (max 1 count)))))
    (values (max edge-gap (- (* 0.47 height) (/ (* band count) 2))) band)))

;; How far out the bough in ROW of COUNT starts to bear windows: the middle ones furthest.
(define (crown-reach row count room)
  (* (min 150 (* 0.12 room)) (sin (* 3.1416 (/ (+ row 1/2) (max 1 count))))))

;; (X Y) per window of bough NAME, OUT along it and as wide as ROOM allows, from the trunk's
;; outer edge and the bough's own middle.
(define (bough-tips name count band out room)
  (let* ((seed (bough-seed name))
         (swing (max 18 (min 58 (- (/ band 2) 74))))
         (start (+ bar-width (if (= count 1) 170 130) out (* 60 (random-at (+ seed 5)))))
         (step (min 140 (/ (- room start) (max 1 (- count 1))))))
    (map (lambda (i)
           (let ((at (+ seed (* i 31))))
             (list (+ start (* i step) (* (min 16 (/ step 5)) (random-at at)))
                   (* (if (even? (+ i seed)) -1 1)
                      (- swing (* 0.18 swing (random-at (+ at 77))))))))
         (iota count))))

;;; State

(define-record-type <canopy>
  (%make-canopy boughs places windows recent selected viewport shaders? icons previews send started
                arrived hold steps dispatch closed?)
  canopy?
  (boughs canopy-boughs)
  (places places)                       ; workspace names to the middles of their cards
  (windows canopy-windows)              ; every bough's, in the order drawn
  (recent recent)                       ; their places, most recently focused first
  (selected canopy-selected set-selected!)
  (viewport viewport set-viewport!)
  (shaders? shaders? set-shaders!)
  (icons icons)
  (previews previews)
  (send send-proc set-send!)
  (started started set-started!)
  (arrived arrived set-arrived!)
  (hold hold set-hold!)                 ; the file a held Alt+Tab writes, or #f
  (steps steps set-steps!)              ; how many of its steps have been taken
  (dispatch dispatch)
  (closed? canopy-closed? set-closed!))

;;; hyprland/actions.lua writes "HELD STEPS" to this file, as a second press or the
;;; release of Alt cannot reach the panel through its host.

(define (hold-file)
  (let ((runtime (getenv "XDG_RUNTIME_DIR")))
    (and runtime (not (string-null? runtime)) (string-append runtime "/burl-canopy"))))

;; (HELD? . STEPS), or #f.
(define (read-hold path)
  (match (or (false-if-exception
              (map string->number
                   (string-tokenize (call-with-input-file path get-string-all))))
             '())
    (((? exact-integer? held) (? exact-integer? steps)) (cons (= held 1) steps))
    (_ #f)))

(define (fresh? path)
  (false-if-exception (< (- (current-time) (stat:mtime (stat path))) 3)))

(define* (make-canopy clients #:key (dispatch hypr-dispatch!) lookup hold (places '()))
  (let* ((boughs (boughs clients places))
         (windows (append-map cdr boughs))
         (recent (sort (iota (length windows))
                       (lambda (a b)
                         (< (assq-ref (list-ref windows a) 'history)
                            (assq-ref (list-ref windows b) 'history)))))
         (hold (and hold (fresh? hold) (read-hold hold) hold)))
    (%make-canopy boughs places windows recent
                  (match recent (() #f) ((only) only) ((_ previous . _) previous))
                  '(1280 . 720) #f
                  (if lookup (make-app-icons lookup) (make-app-icons))
                  (make-previews) #f #f '() hold 1 dispatch #f)))

(define (close! model)
  (when (hold model)
    (false-if-exception (delete-file (hold model)))
    (set-hold! model #f))
  (set-closed! model #t)
  #t)

(define (selected-window model)
  (and (canopy-selected model) (list-ref (canopy-windows model) (canopy-selected model))))

(define (select! model index)
  (and index (not (eqv? index (canopy-selected model)))
       (begin (set-selected! model index) #t)))

(define (step! model delta)
  (let ((order (recent model)))
    (and (pair? order)
         (select! model
                  (list-ref order
                            (modulo (+ delta (list-index (lambda (i)
                                                           (eqv? i (canopy-selected model)))
                                                         order))
                                    (length order)))))))

(define (go! model)
  (let ((window (selected-window model)))
    (when window
      (panel-after-release!
       (lambda () ((dispatch model) (window-commands 'focus (assq-ref window 'address))))))
    (close! model)))

;;; Layout

(define (preview-size model)
  (let* ((width (car (viewport model)))
         (card (min 1000 (* 0.4 width))))
    (and (>= width 1200)
         (cons (inexact->exact (round card)) (inexact->exact (round (+ 46 (* card 0.58))))))))

(define (bough-room model)
  (let ((card (preview-size model)))
    (- (car (viewport model)) (if card (+ (car card) (* 3 edge-gap)) 0) 90)))

;; Where the bar has the card of workspace NAME, or about there.
(define (card-y model name)
  (min (- (cdr (viewport model)) 60)
       (or (assoc-ref (places model) name)
           (let ((number (string->number name)))
             (+ 154 (* 78 (- (min (or number 7) 8) 1)))))))

;; Per bough: (NAME FIRST-INDEX MIDDLE BAND TIPS ROOT), the tips' Y from the bough's middle.
(define (placed-boughs model)
  (let ((boughs (canopy-boughs model)) (room (bough-room model)))
    (call-with-values (lambda () (bands (length boughs) (cdr (viewport model))))
      (lambda (top band)
        (let loop ((rest boughs) (first 0) (row 0))
          (match rest
            (() '())
            (((name . windows) . more)
             (let ((count (length windows)))
               (cons (list name first (+ top (* band (+ row 1/2))) band
                           (bough-tips name count band (crown-reach row (length boughs) room) room)
                           (card-y model name))
                     (loop more (+ first count) (+ row 1)))))))))))

;; (X Y BOUGH) of every window, in the order drawn.
(define (canopy-tips model)
  (append-map (match-lambda*
                (((_ _ middle _ tips _) row)
                 (map (match-lambda ((x y) (list x (+ middle y) row))) tips)))
              (placed-boughs model) (iota (length (canopy-boughs model)))))

;; The window beside the chosen one on its bough, or the nearest on the next bough over.
(define (neighbour model along across)
  (let ((tips (canopy-tips model)) (from (canopy-selected model)))
    (and from
         (match (list-ref tips from)
           ((x _ row)
            (if (zero? across)
                (let ((to (+ from along)))
                  (and (< -1 to (length tips)) (= row (third (list-ref tips to))) to))
                (let ((wanted (modulo (+ row across) (length (canopy-boughs model)))))
                  (fold (lambda (tip i best)
                          (if (and (= wanted (third tip))
                                   (or (not best)
                                       (< (abs (- (first tip) x))
                                          (abs (- (first (list-ref tips best)) x)))))
                              i best))
                        #f tips (iota (length tips))))))))))

;;; Drawing

(define (chunks items size)
  (if (> (length items) size)
      (cons (take items size) (chunks (drop items size) size))
      (list items)))

;; The trunk's edge, where the boughs leave it, as `bough-shader' has it.
(define trunk-edge (+ bar-width 10))

(define (bough-nodes model row placed)
  (match placed
    ((name first middle band tips root)
     (let* ((root (- root (* 40 (bough-gather (length tips)))))
            (width (+ 110 (car (last tips))))
            (top (- (min root (- middle (/ band 2))) 110))
            (height (- (+ (max root (+ middle (/ band 2))) 110) top))
            (at (lambda (tip) (list (first-of tip) (- (+ middle (cadr tip)) top))))
            (pack (lambda (tip) (pack-tip (at tip) width height)))
            (seed (modulo (bough-seed name) 97))
            (chosen (canopy-selected model))
            (here (and chosen (<= first chosen (+ first (length tips) -1)) (- chosen first)))
            (grow? (pk-motion?))
            (alive? (ambient?))
            (leader (let ((end (last tips)))
                      (list (+ (car end) 84) (+ (* 0.4 (cadr end)) (* 30 (- (random-at seed) 0.5))))))
            (node (lambda (key order tips seed mode gather fps progress)
                    (bough-shader key order tips #:style `((left . 0) (top . ,top))
                                  #:width width #:height height #:bar trunk-edge
                                  #:root (- root top) #:seed seed
                                  #:mode mode #:gather gather #:fps fps #:progress progress))))
       (append
        (map (lambda (part i)
               (node (format #f "canopy-bough-~a-~a" row i) 1
                     (append (map pack part)
                             (if (and (< (length part) max-windows)
                                      (= (+ (* i max-windows) (length part)) (length tips)))
                                 (list (- (pack leader)))
                                 '()))
                     (+ seed (* i 13)) (if alive? 1 0) (bough-gather (length tips))
                     (if alive? 20 0)
                     `((from . ,(if grow? 0 1)) (to . 1) (ms . ,grow-ms)
                       (easing . "in_out_cubic"))))
             (chunks tips max-windows) (iota (length (chunks tips max-windows))))
        (if (and grow? here (settled? model))
            (let ((place (modulo here max-windows)))
              (list (node (format #f "canopy-embers-~a" chosen) 2 (list (pack (list-ref tips here)))
                          (+ seed (* 13 (quotient here max-windows)) (* 7 place)) 2
                          (bough-gather (length tips)) 24 #f)))
            '()))))))

(define first-of car)

(define (settled? model)
  (= (length (arrived model)) (length (canopy-windows model))))

;; A leafy twig from the card of each workspace that has no window.
(define (twig-nodes model)
  (filter-map
   (lambda (number)
     (let* ((name (number->string number)) (seed (bough-seed name))
            (root (- (card-y model name) 40))
            (width 260) (height 260) (middle (/ height 2)))
       (and (not (assoc name (canopy-boughs model)))
            (bough-shader (string-append "canopy-twig-" name) 1
                          (map (lambda (tip) (- (pack-tip tip width height)))
                               (list (list (+ 190 (* 30 (random-at seed))) (- middle 30))
                                     (list (+ 140 (* 30 (random-at (+ seed 1)))) (+ middle 22))))
                          #:style `((left . 0) (top . ,(- root middle)))
                          #:width width #:height height #:bar trunk-edge #:root middle
                          #:seed (modulo seed 97) #:mode (if (ambient?) 1 0) #:gather 1
                          #:fps (if (ambient?) 20 0)
                          #:progress `((from . ,(if (pk-motion?) 0 1)) (to . 1) (ms . ,grow-ms)
                                       (easing . "in_out_cubic"))))))
   (iota shown-workspaces 1)))

;; The vines that leave the trunk above and below the cards and twine round the preview.
(define (vine-nodes model)
  (match (and (canopy-selected model) (preview-size model))
    ((width . height)
     (let* ((left (preview-left model width)) (top (preview-top model height))
            (cards (append (map (lambda (n) (card-y model (number->string n)))
                                (iota shown-workspaces 1))
                           (map sixth (placed-boughs model))))
            (across (min (car (viewport model)) (+ left width 70)))
            (placed (placed-boughs model))
            (low (+ (apply max cards) 46))
            ;; Above the crown, and through the gap between boughs nearest the straight way.
            (over (- (- (third (car placed)) (/ (fourth (car placed)) 2)) 12))
            (under (let ((way (+ (* 0.7 low) (* 0.3 (+ top height)))))
                     (fold (lambda (bough best)
                             (let ((gap (+ (third bough) (/ (fourth bough) 2) -4)))
                               (if (< (abs (- gap way)) (abs (- best way))) gap best)))
                           over placed)))
            (accent (theme-color 'primary)))
       `(((key . "canopy-vines") (kind . "shader") (order . -1)
          (shader . ((name . "wreath.wgsl") (images . #("woodland/roots.png"))
                     (params . ,(list->vector
                                 (map exact->inexact
                                      (list left top width height
                                            bar-width (- (apply min cards) 48)
                                            bar-width low
                                            11 (if (ambient?) 1 0) over under
                                            (vector-ref accent 0) (vector-ref accent 1)
                                            (vector-ref accent 2) 0))))
                     (fps . ,(if (ambient?) 20 0))
                     (progress . ((from . ,(if (pk-motion?) 0 1)) (to . 1) (ms . ,vines-ms)
                                  (easing . "in_out_cubic")))))
          (layout . ((position . "absolute") (left . 0) (top . 0)
                     (width . ,across) (height . ,(cdr (viewport model)))))))))
    (_ '())))

;; Midway between the longest bough and the screen's far edge.
(define (preview-left model width)
  (let ((reach (+ 90 (fold max 0 (map car (canopy-tips model))))) (screen (car (viewport model))))
    (min (- screen width (* 2 edge-gap))
         (max reach (round (+ reach (/ (- screen reach width) 2)))))))

(define (preview-top model height)
  (round (/ (- (cdr (viewport model)) height) 2)))

(define (preview-nodes model)
  (let ((size (preview-size model)) (window (selected-window model)))
    (if (not (and size window))
        '()
        (match size
          ((width . height)
           (let ((class (assq-ref window 'class)))
             (match (preview-card "canopy-preview" width height #:selected? #t
                                  #:image (previews-image (previews model) "window"
                                                          (assq-ref window 'id))
                                  #:icon (app-icon (icons model) class)
                                  #:title (assq-ref window 'title)
                                  #:detail (assq-ref window 'workspace))
               ((card . parts)
                (cons `((key . "canopy-preview") (kind . "group") (order . -2)
                        (layout . ((position . "absolute")
                                   (left . ,(preview-left model width))
                                   (top . ,(preview-top model height))
                                   (width . ,width) (height . ,height))))
                      parts)))))))))

;; Light behind the wood round the chosen window, and over the card its bough grows from.
(define (halo-nodes model)
  (match (and (canopy-selected model) (memv (canopy-selected model) (arrived model))
              (list-ref (canopy-tips model) (canopy-selected model)))
    ((x y _)
     (let* ((halo (lambda (key x y size strength)
                    (define (stop at alpha)
                      (vector at (with-alpha (theme-color 'primary) (* strength alpha))))
                    `(((key . ,key) (kind . "rect") (order . 0) (color . #(1.0 1.0 1.0 1.0))
                       (gradient . ((kind . "radial")
                                    (stops . ,(vector (stop 0 0.6) (stop 0.42 0.45) (stop 0.6 0.14)
                                                      (stop 1 0)))))
                       (layout . ((position . "absolute") (left . ,(- x (/ size 2)))
                                  (top . ,(- y (/ size 2))) (width . ,size) (height . ,size))))))))
       (list (halo "canopy-halo" x y 150 1)
             (halo "canopy-card-halo" (/ bar-width 2)
                   (sixth (list-ref (placed-boughs model) (third (list-ref (canopy-tips model)
                                                                           (canopy-selected model)))))
                   110 0.5))))
    (_ '())))

(define backdrop-key "canopy-backdrop")

(define (canopy-nodes model)
  (match (viewport model)
    ((width . height)
     (let* ((placed (placed-boughs model))
            (rows (iota (length placed)))
            (chosen (canopy-selected model))
            (plates? (or (null? placed) (>= (fourth (car placed)) 150))))
       (list->vector
        (cons
         `((key . ,backdrop-key) (kind . "rect") (input . #t) (autofocus . #t)
           (capture_keys . #("Tab" "Escape"))
           (bounds . ,(vector 0 0 width height))
           (color . #(0.0 0.0 0.0 0.0)))
         (apply layout-column "canopy" `((width . ,width) (height . ,height))
                ;; The bar shows through beside it.
                (list `((key . "canopy-shade") (kind . "rect") (order . -3)
                        (color . ,(with-alpha (theme-color 'background) 0.8))
                        (layout . ((position . "absolute") (left . ,bar-width) (top . 0)
                                   (width . ,(- width bar-width)) (height . ,height)))))
                (append
                 (if (shaders? model)
                     (append-map (lambda (row bough) (map list (bough-nodes model row bough)))
                                 rows placed)
                     '())
                 (if (shaders? model) (map list (append (twig-nodes model) (vine-nodes model))) '())
                 (halo-nodes model)
                 (map (lambda (index window tip)
                        (let ((class (assq-ref window 'class)) (title (assq-ref window 'title))
                              (lit? (eqv? index chosen)))
                          (bough-slot (format #f "canopy-window-~a" index)
                                      (cond ((not (string-null? title)) title)
                                            ((not (string-null? class)) class)
                                            (else "Window"))
                                      class (app-icon (icons model) class)
                                      (first tip) (second tip)
                                      #:lit? lit? #:away? (not (memv index (arrived model)))
                                      #:above? (< (second tip) (sixth (list-ref placed (third tip))))
                                      #:plate? (or plates? lit?))))
                      (iota (length (canopy-windows model))) (canopy-windows model)
                      (canopy-tips model))
                 (list (preview-nodes model))))))))))

;;; Events

(define (canopy-activate! model key)
  (cond ((equal? key backdrop-key) (close! model))
        ((window-place model key) => (lambda (index) (set-selected! model index) (go! model)))
        (else #f)))

(define (window-place model key)
  (let ((index (and (string? key) (string-prefix? "canopy-window-" key)
                    (string->number (substring key (string-length "canopy-window-"))))))
    (and (exact-integer? index) (< -1 index (length (canopy-windows model))) index)))

(define* (canopy-input! model message #:optional (now (panel-monotonic-ms)))
  (match (field message "event")
    ("activate" (canopy-activate! model (field message "key")))
    ;; The canopy opening under a resting pointer is no choice of window.
    ("hover_enter" (and (started model) (> (- now (started model)) settle-ms)
                        (select! model (window-place model (field message "key")))))
    ("keypress"
     (match (field message "name")
       ("Escape" (close! model))
       ("Return" (go! model))
       ("Tab" (step! model (if (modifier? message "shift") -1 1)))
       ("Left" (select! model (neighbour model -1 0)))
       ("Right" (select! model (neighbour model 1 0)))
       ("Up" (select! model (neighbour model 0 -1)))
       ("Down" (select! model (neighbour model 0 1)))
       (_ #f)))
    (_ #f)))

(define (hold-tick! model)
  (match (and (hold model) (read-hold (hold model)))
    ((held? . wanted)
     (let ((stepped? (and (not (= wanted (steps model)))
                          (step! model (- wanted (steps model))))))
       (set-steps! model wanted)
       (if held? stepped? (go! model))))
    (_ #f)))

(define (reached model now)
  (filter-map (lambda (tip index)
                (and (or (not (pk-motion?))
                         (>= (- now (started model))
                             (* grow-ms (bough-growth-share (car tip)))))
                     index))
              (canopy-tips model) (iota (length (canopy-windows model)))))

(define (stream! model now)
  (let ((size (preview-size model)) (window (selected-window model)))
    (when (and size window (send-proc model) (not (canopy-closed? model)))
      (let ((box (card-preview-box (car size) (cdr size))))
        (previews-stream! (previews model) (send-proc model) now
                          #:selected (assq-ref window 'id)
                          #:width (car box) #:height (cdr box))))))

(define (canopy-tick! model now)
  (unless (started model) (set-started! model now))
  (let* ((held? (hold-tick! model))
         (next (reached model now))
         (grown? (not (equal? next (arrived model))))
         (icons? (app-icons-tick! (icons model)
                                  (delete-duplicates (map (lambda (w) (assq-ref w 'class))
                                                          (canopy-windows model))))))
    (set-arrived! model next)
    (stream! model now)
    (or held? grown? icons?)))

(define (canopy-viewport! model width height)
  (let ((size (cons (inexact->exact (round width)) (inexact->exact (round height)))))
    (and (not (equal? size (viewport model)))
         (begin (set-viewport! model size) #t))))

(define (canopy-capabilities! model capabilities)
  (pk-capabilities! capabilities)
  (set-shaders! model (pk-shaders?)))

;;; Panel hooks for (hearth panel-host)

(export make-panel panel-nodes panel-data panel-worker-specs panel-start! panel-message!
        panel-activate! panel-input! panel-input-stale? panel-tick! panel-closed?
        panel-capabilities! panel-viewport!)
(define (make-panel _name)
  (make-canopy (hypr-json "clients") #:hold (hold-file)
               #:places (places-read (focused-monitor (hypr-json "monitors")))))
(define (focused-monitor monitors)
  (field (and (vector? monitors)
              (find (lambda (monitor) (eq? #t (field monitor "focused"))) (vector->list monitors)))
         "name"))
(define (panel-nodes model) (canopy-nodes model))
(define (panel-data _model) '((sensitive . #t) (surface . "canopy")))
(define (panel-worker-specs _model) (list (previews-worker-spec)))
(define (panel-start! model send!) (set-send! model send!))
(define (panel-message! model _worker message _send!)
  (previews-message! (previews model) message))
(define (panel-activate! model key _send!) (canopy-activate! model key))
(define (panel-input! model message _channel _epoch _applied _sequence _send!)
  (canopy-input! model message))
;; The window list never changes while open, so input made during a redraw still holds.
(define (panel-input-stale? _model message)
  (and (member (field message "event") '("activate" "hover_enter" "keypress")) #t))
(define (panel-tick! model now) (canopy-tick! model now))
(define (panel-closed? model) (canopy-closed? model))
(define (panel-capabilities! model capabilities) (canopy-capabilities! model capabilities))
(define (panel-viewport! model width height) (canopy-viewport! model width height))
