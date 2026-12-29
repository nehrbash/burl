;; Every workspace's bough at once, grown from the bar's trunk with each window as a node:
;; the window switcher for a held Alt+Tab, or left open to browse.
(define-module (burl panels canopy)
  #:declarative? #f
  #:use-module (burl hypr-ipc)
  #:use-module (burl panel-kit)
  #:use-module (burl panels switcher)
  #:use-module (burl panels workspace)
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

;; ((NAME . WINDOWS) ...), numbered workspaces first and scratchpads last.  Each window
;; is a (burl panels switcher) one; within a bough they keep a steady order.
(define (boughs clients)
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
                       (let ((x (workspace-order a)) (y (workspace-order b)))
                         (or (< x y) (and (= x y) (string<? a b)))))))))

(define bar-width 60)
(define edge-gap 36)
(define grow-ms 620)
(define settle-ms 400)

;; (TOP . HEIGHT) of the band each of COUNT boughs has on a screen HEIGHT tall.
(define (bands count height)
  (let ((band (min 260 (/ (- height (* 2 edge-gap)) (max 1 count)))))
    (values (/ (- height (* band count)) 2) band)))

;; (X Y) per window of bough NAME, as wide as ROOM allows, from the trunk's outer edge
;; and the bough's own middle.
(define (bough-tips name count band room)
  (let* ((seed (bough-seed name))
         (swing (max 18 (min 58 (- (/ band 2) 74))))
         (start (+ bar-width (if (= count 1) 150 104) (* 60 (random-at (+ seed 5)))))
         (step (min 140 (/ (- room start) (max 1 (- count 1))))))
    (map (lambda (i)
           (let ((at (+ seed (* i 31))))
             (list (+ start (* i step) (* (min 16 (/ step 5)) (random-at at)))
                   (* (if (even? (+ i seed)) -1 1)
                      (- swing (* 0.18 swing (random-at (+ at 77))))))))
         (iota count))))

;;; State

(define-record-type <canopy>
  (%make-canopy boughs windows recent selected viewport shaders? icons previews send started
                arrived hold steps dispatch closed?)
  canopy?
  (boughs canopy-boughs)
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

(define* (make-canopy clients #:key (dispatch hypr-dispatch!) lookup hold)
  (let* ((boughs (boughs clients))
         (windows (append-map cdr boughs))
         (recent (sort (iota (length windows))
                       (lambda (a b)
                         (< (assq-ref (list-ref windows a) 'history)
                            (assq-ref (list-ref windows b) 'history)))))
         (hold (and hold (fresh? hold) (read-hold hold) hold)))
    (%make-canopy boughs windows recent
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

;; Per bough: (NAME FIRST-INDEX MIDDLE BAND TIPS), the tips' Y from the bough's middle.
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
                           (bough-tips name count band room))
                     (loop more (+ first count) (+ row 1)))))))))))

;; (X Y BOUGH) of every window, in the order drawn.
(define (canopy-tips model)
  (append-map (match-lambda*
                (((_ _ middle _ tips) row)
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

(define (bough-nodes model row placed)
  (match placed
    ((name first middle _ tips)
     (let* ((width (+ 90 (car (last tips))))
            (root (/ panel-height 2))
            (pack (lambda (tip) (pack-tip (list (first-of tip) (+ root (cadr tip))) width)))
            (seed (modulo (bough-seed name) 97))
            (chosen (canopy-selected model))
            (here (and chosen (<= first chosen (+ first (length tips) -1)) (- chosen first)))
            (grow? (pk-motion?))
            (alive? (and here (ambient?)))
            (top (- middle root))
            (node (lambda (key order tips seed mode gather fps progress)
                    (bough-shader key order tips #:style `((left . 0) (top . ,top))
                                  #:width width #:bar bar-width #:root root #:seed seed
                                  #:mode mode #:gather gather #:fps fps #:progress progress))))
       (append
        (map (lambda (part i)
               (node (format #f "canopy-bough-~a-~a" row i) 1
                     (append (map pack part)
                             (if (zero? i)
                                 (map (lambda (tip) (- (pack-tip tip width)))
                                      (leafy-tips name
                                                  (map (lambda (tip)
                                                         (list (first-of tip) (+ root (cadr tip))))
                                                       part)
                                                  root))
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

;; The seal's picture, whose ring is 40 across.
(define seal-size 48)

(define (seal-nodes row placed lit?)
  (match placed
    ((name _ middle . _)
     (let* ((key (format #f "canopy-seal-~a" row))
            (bare (if (string-prefix? "special:" name) (substring name 8) name))
            (number (string->number bare))
            (words (if (and number (> number 0))
                       (format #f "~@r" number)
                       (string-upcase (string-take bare 1)))))
       (list
        (layout-image key `((asset . ,(if lit? "woodland/special-seal-active.png"
                                          "woodland/special-seal-idle.png")))
                      #:order 3
                      #:style `((position . "absolute")
                                (left . ,(/ (- bar-width seal-size) 2))
                                (top . ,(- middle (/ seal-size 2)))
                                (width . ,seal-size) (height . ,seal-size)))
        (match (layout-row (string-append key "-name")
                           `((position . "absolute") (left . 0) (top . ,(- middle 12))
                             (width . ,bar-width) (height . 24)
                             (justify . "center") (align . "center"))
                 (layout-text (string-append key "-words") words #:size 17))
          ((row . inside) (cons (acons 'order 4 row) inside))))))))

;; Midway between the longest bough and the screen's far edge.
(define (preview-left model width)
  (let ((reach (+ 90 (fold max 0 (map car (canopy-tips model))))) (screen (car (viewport model))))
    (min (- screen width (* 2 edge-gap))
         (max reach (round (+ reach (/ (- screen reach width) 2)))))))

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
                (cons `((key . "canopy-preview") (kind . "group") (order . 5)
                        (layout . ((position . "absolute")
                                   (left . ,(preview-left model width))
                                   (top . ,(round (/ (- (cdr (viewport model)) height) 2)))
                                   (width . ,width) (height . ,height))))
                      parts)))))))))

;; Light behind the wood round the chosen window.
(define (halo-nodes model)
  (match (and (canopy-selected model) (memv (canopy-selected model) (arrived model))
              (list-ref (canopy-tips model) (canopy-selected model)))
    ((x y _)
     (let ((stop (lambda (at alpha) (vector at (with-alpha (theme-color 'primary) alpha)))))
       (list `(((key . "canopy-halo") (kind . "rect") (order . 0) (color . #(1.0 1.0 1.0 1.0))
                (gradient . ((kind . "radial")
                             (stops . ,(vector (stop 0 0.6) (stop 0.42 0.45) (stop 0.6 0.14)
                                               (stop 1 0)))))
                (layout . ((position . "absolute") (left . ,(- x 75)) (top . ,(- y 75))
                           (width . 150) (height . 150))))))))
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
           (color . ,(with-alpha (theme-color 'background) 0.8)))
         (apply layout-column "canopy" `((width . ,width) (height . ,height))
                (layout-image "canopy-trunk" '((asset . "woodland/trunk-strip.png")) #:order 0
                              #:style `((position . "absolute") (left . 0) (top . 0)
                                        (width . ,bar-width) (height . ,height)))
                (append
                 (if (shaders? model)
                     (append-map (lambda (row bough) (map list (bough-nodes model row bough)))
                                 rows placed)
                     '())
                 (append-map (lambda (row bough)
                               (seal-nodes row bough
                                           (and chosen (<= (second bough) chosen
                                                           (+ (second bough)
                                                              (length (fifth bough)) -1)))))
                             rows placed)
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
                                      #:above? (< (second tip) (third (list-ref placed (third tip))))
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
(define (make-panel _name) (make-canopy (hypr-json "clients") #:hold (hold-file)))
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
