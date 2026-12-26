(define-module (burl panels workspace)
  #:declarative? #f
  #:use-module (burl panel-kit)
  #:use-module (burl hypr-ipc)
  #:use-module (burl job)
  #:use-module (burl motion)
  #:use-module (burl popout-kit)
  #:use-module (hearth controls)
  #:use-module (hearth theme)
  #:use-module (json)
  #:use-module (ice-9 match)
  #:use-module (srfi srfi-1)
  #:use-module (srfi srfi-9)
  #:use-module (srfi srfi-13)
  #:export (workspace-windows make-workspace-ui workspace-nodes workspace-data
            workspace-activate! workspace-input! workspace-tick! workspace-closed?
            workspace-capabilities! workspace-limbs))

(define max-windows 8)

(define (field value key)
  (and (pair? value) (let ((entry (assoc key value))) (and entry (cdr entry)))))

(define (history client)
  (let ((id (field client "focusHistoryID")))
    (if (integer? id) id (expt 2 31))))

;; CLIENTS is the parsed `j/clients` vector.  Outside special workspaces the most
;; recently focused window is left out: it is the one already on screen.
(define (workspace-windows clients name)
  (let* ((here (filter (lambda (client)
                         (and (equal? (field (field client "workspace") "name") name)
                              (string? (field client "address"))))
                       (cond ((vector? clients) (vector->list clients))
                             ((list? clients) clients)
                             (else '()))))
         (current (and (pair? here)
                       (not (string-prefix? "special:" name))
                       (reduce (lambda (client best)
                                 (if (< (history client) (history best)) client best))
                               #f here)))
         (others (if current (delete current here eq?) here)))
    (if (> (length others) max-windows) (take others max-windows) others)))

(define (text-of client key)
  (let ((value (field client key))) (if (string? value) value "")))

(define (window-class client)
  (let ((class (text-of client "class")))
    (if (string-null? class) (text-of client "initialClass") class)))

(define (window-label client)
  (let ((title (text-of client "title")) (class (window-class client)))
    (cond ((not (string-null? title)) title)
          ((not (string-null? class)) class)
          (else "Window"))))

;; Starts `hearth-desktop --class-icon` and returns a thunk that never blocks:
;; #f while it runs, then the image or 'none.
(define (spawn-icon-lookup class)
  (let ((job (start-job (string-append (panel-bin-directory) "/hearth-desktop")
                        (list "hearth-desktop" "--class-icon" class))))
    (lambda ()
      (match (poll-job job)
        (#f #f)
        (() 'none)
        ((text)
         (let ((icon (field (false-if-exception (json-string->scm text)) "icon")))
           (if (pair? icon)
               (map (lambda (name) (cons (string->symbol name) (field icon name)))
                    '("width" "height" "rgba"))
               'none)))))))

(define-record-type <workspace-ui>
  (%make-workspace-ui name windows icons jobs lookup dispatch closed?
                      shaders started arrived hovered)
  workspace-ui?
  (name workspace-name)
  (windows windows)
  (icons icons set-icons!)
  (jobs jobs set-jobs!)
  (lookup lookup)
  (dispatch dispatch)
  (closed? workspace-closed? set-closed!)
  (shaders shaders set-shaders!)        ; unknown until the renderer says
  (started started set-started!)        ; when the bough began to grow
  (arrived arrived set-arrived!)        ; windows the bough has reached
  (hovered hovered set-hovered!))

;; LOOKUP takes a window class and returns a poll thunk, see spawn-icon-lookup.
(define* (make-workspace-ui name clients #:key (lookup spawn-icon-lookup)
                            (dispatch hypr-dispatch!))
  (%make-workspace-ui name (workspace-windows clients name) '() #f lookup dispatch #f
                      'unknown #f '() #f))

(define (workspace-capabilities! model capabilities)
  (pk-capabilities! capabilities)
  (set-shaders! model (pk-shaders?)))

;;; The bough

(define growth-ms 1250)
;; (u . arrival) along the bough, as `knot` in shaders/bough.wgsl has them.
(define bough-arrivals
  '((0.01 . 0.0) (0.1 . 0.098) (0.2 . 0.2) (0.3 . 0.298) (0.4 . 0.4078) (0.5 . 0.5098)
    (0.6 . 0.6196) (0.7 . 0.7216) (0.8 . 0.8235) (0.9 . 0.9294) (0.95 . 0.9922)))

(define (bough-arrival u)
  (let loop ((before (car bough-arrivals)) (rest (cdr bough-arrivals)))
    (let ((after (car rest)))
      (if (and (> u (car after)) (pair? (cdr rest)))
          (loop after (cdr rest))
          (let ((p (max 0 (min 1 (/ (- u (car before)) (max 0.001 (- (car after) (car before))))))))
            (+ (cdr before) (* (- (cdr after) (cdr before)) p)))))))

(define (random-at seed)
  (let ((n (* (sin (+ (* seed 127.1) 311.7)) 43758.5453)))
    (- n (floor n))))

(define (branch-seed name)
  (fold (lambda (char seed) (modulo (+ (* seed 31) (char->integer char)) 65521))
        13 (string->list name)))

;; The inverse of the renderer's in_out_cubic, as milliseconds into the growth.
(define (growth-time growth)
  (* growth-ms (if (< growth 0.5)
                   (expt (/ growth 4) 1/3)
                   (- 1 (/ (expt (* 2 (- 1 growth)) 1/3) 2)))))

;; (X Y DELAY-MS) per window: the limb's tip as fractions of the panel, and when
;; the growing limb is far enough along to carry its medallion.
(define (workspace-limbs name count)
  (let ((seed (branch-seed name)))
    (map (lambda (i)
           (let* ((at (+ seed (* i 31)))
                  (x (if (= count 1)
                         (+ 0.45 (* (random-at at) 0.16))
                         (+ 0.19 (/ (* i 0.68) (- count 1)) (* (- (random-at at) 0.5) 0.045))))
                  (y (if (even? (+ i seed))
                         (+ 0.16 (* (random-at (+ at 77)) 0.07))
                         (+ 0.71 (* (random-at (+ at 41)) 0.06))))
                  (start (min 0.72 (* (/ (+ (bough-arrival (max 0.08 (- x 0.09))) 0.038) 1.04) 0.72)))
                  (span (min 0.38 (- 1 start))))
             (list x y (inexact->exact (round (growth-time (+ start (* 0.42 span))))))))
         (iota count))))

(define (pack-tip tip)
  (+ (* 4096 (inexact->exact (round (* 2047 (max 0 (min 1 (car tip)))))))
     (inexact->exact (round (* 4095 (max 0 (min 1 (cadr tip))))))))

(define (panel-size name count)
  (let* ((width (inexact->exact
                 (round (min 760 (max 340 (+ 140 (* count 86)
                                             (* 70 (random-at (+ 5 (branch-seed name))))))))))
         (height (max 250 (+ 20 (quotient (* width 809) 1942)))))
    (values width height)))

(define (bough-shape name width height)
  (let* ((seed (branch-seed name))
         (flipped? (zero? (modulo seed 3)))
         (silhouette (list-ref '(-0.1 0.1 0) (modulo seed 3)))
         (tall (* width (+ 0.32 (* 0.16 (random-at seed))))))
    (values (- (/ height 2) (* tall (if flipped? 0.47 0.53))) tall flipped?
            (if flipped? silhouette (- silhouette)))))

(define (ambient?) (and (ambience? 'sway) (not (motion-paused?))))

(define (shader-params model width height tips mode)
  (call-with-values (lambda () (bough-shape (workspace-name model) width height))
    (lambda (top tall flipped? bend)
      (let ((accent (theme-color 'primary)))
        (list->vector
         (map exact->inexact
              (append tips (make-list (- 8 (length tips)) 0)
                      (list (/ top height) (/ tall height) (if flipped? 1 0) bend
                            (vector-ref accent 0) (vector-ref accent 1) (vector-ref accent 2)
                            mode))))))))

(define (shader-node key order params fps progress)
  `((key . ,key) (kind . "shader") (order . ,order)
    (shader . ((name . "bough.wgsl")
               (images . #("woodland/bough.png" "woodland/bough/growth.png"))
               (params . ,params)
               (fps . ,fps)
               ,@(if progress `((progress . ,progress)) '())))
    (layout . ,(absolute-fill))))

(define (bough-nodes model width height limbs)
  (case (shaders model)
    ((unknown) '())
    ((#f)
     (call-with-values (lambda () (bough-shape (workspace-name model) width height))
       (lambda (top tall flipped? bend)
         (list `((key . "workspace-bough") (kind . "image") (order . 0)
                 (image . ((asset . "woodland/bough.png")))
                 (color . #(1.0 1.0 1.0 0.9))
                 (layout . ((position . "absolute") (left . 0) (top . ,top)
                            (width . ,width) (height . ,tall))))))))
    (else
     (let ((tips (map pack-tip limbs))
           (hover (hovered model))
           (grow? (pk-motion?))
           (ambient (if (ambient?) 1 0)))
       (cons
        (shader-node "workspace-growth" 0 (shader-params model width height tips ambient)
                     (if (positive? ambient) 20 0)
                     `((from . ,(if grow? 0 1)) (to . 1) (ms . ,growth-ms) (easing . "in_out_cubic")))
        (if (and grow? hover (< hover (length tips)))
            (list (shader-node (format #f "workspace-embers-~a" hover) 1
                               (shader-params model width height (list (list-ref tips hover)) 2)
                               24 #f))
            '()))))))

;;; Lookups and input

(define (start-lookups! model)
  (set-jobs!
   model
   (filter-map
    (lambda (class)
      (catch #t
        (lambda () (cons class ((lookup model) class)))
        (lambda _
          (set-icons! model (acons class 'none (icons model)))
          #f)))
    (delete-duplicates (remove string-null? (map window-class (windows model)))))))

(define (reached model now)
  (let ((limbs (workspace-limbs (workspace-name model) (length (windows model)))))
    (filter (lambda (i)
              (or (not (pk-motion?))
                  (>= (- now (started model)) (caddr (list-ref limbs i)))))
            (iota (length limbs)))))

;; #t when an icon arrived, or the growing bough reached another window.
(define* (workspace-tick! model #:optional (now (panel-monotonic-ms)))
  (unless (jobs model) (start-lookups! model))
  (unless (started model) (set-started! model now))
  (let ((finished (filter-map (match-lambda
                                ((class . poll)
                                 (let ((image (poll))) (and image (cons class image)))))
                              (jobs model)))
        (next (reached model now)))
    (when (pair? finished)
      (set-icons! model (append finished (icons model)))
      (set-jobs! model (remove (lambda (job) (assoc (car job) finished)) (jobs model))))
    (and (or (pair? finished) (not (equal? next (arrived model))))
         (begin (set-arrived! model next) #t))))

(define (valid-address? address)
  (and (string? address)
       (< 2 (string-length address) 24)
       (string-prefix? "0x" address)
       (string-every char-set:hex-digit address 2)))

(define (focus-commands address)
  (list (list (string-append "hl.dsp.focus({ window = \"address:" address "\" })")
              (string-append "focuswindow address:" address))))

(define (window-index model key)
  (let* ((prefix "workspace-window-")
         (index (and (string? key) (string-prefix? prefix key)
                     (string->number (substring key (string-length prefix))))))
    (and (exact-integer? index) (< -1 index (length (windows model))) index)))

(define (workspace-activate! model key)
  (let ((index (window-index model key)))
    (and index
         (let ((address (field (list-ref (windows model) index) "address")))
           (and (valid-address? address)
                (begin
                  ((dispatch model) (focus-commands address))
                  (set-closed! model #t)
                  #t))))))

(define (workspace-input! model message)
  (let ((event (field message "event"))
        (index (window-index model (field message "key"))))
    (cond
     ((equal? event "activate") (workspace-activate! model (field message "key")))
     ((and (equal? event "hover_enter") index)
      (set-hovered! model index)
      #t)
     ((and (equal? event "hover_leave") index (eqv? index (hovered model)))
      (set-hovered! model #f)
      #t)
     ((and (equal? event "keypress") (equal? (field message "name") "Escape"))
      (set-closed! model #t)
      #t)
     (else #f))))

(define (workspace-data model)
  `((surface . "workspace") (workspace . ,(workspace-name model))))

(define medallion-size 56)
(define icon-size 36)
(define slot-width 140)

(define (absolute-fill)
  '((position . "absolute") (left . 0) (top . 0) (right . 0) (bottom . 0)))

(define (seal key file order opacity states)
  (list `((key . ,key) (kind . "image") (order . ,order)
          (image . ((asset . ,(string-append "woodland/" file))))
          (color . #(1.0 1.0 1.0 ,opacity))
          ,@states
          (layout . ,(absolute-fill)))))

(define (medallion model key client hovered?)
  (let* ((class (window-class client))
         (image (assoc-ref (icons model) class))
         (inset (/ (- medallion-size icon-size) 2)))
    (layout-column (string-append key "-medallion")
                   `((width . ,medallion-size) (height . ,medallion-size)
                     (align . "center") (justify . "center"))
      (seal (string-append key "-seal") "special-seal-idle.png" 0 1.0 '())
      (seal (string-append key "-glow") "special-seal-active.png" 1 (if hovered? 1.0 0.0)
            '((states . ((focus . ((color . #(1.0 1.0 1.0 1.0))))))))
      (and (pair? image)
           (layout-image (string-append key "-icon") image
                         #:style `((position . "absolute") (left . ,inset) (top . ,inset)
                                   (width . ,icon-size) (height . ,icon-size))))
      ;; Kept under the icon, unseen: a click in flight is refused if the button's words change.
      (layout-text (string-append key "-letter")
                   (string-upcase (string-take (if (string-null? class) (window-label client) class)
                                               1))
                   #:size (theme-font-size 'extra-large) #:order 2
                   #:color (if (pair? image) (tint 'text 0.0) (theme-color 'text))))))

(define (window-slot model index client limb width height)
  (let* ((key (string-append "workspace-window-" (number->string index)))
         (away? (not (memv index (arrived model))))
         (body
          (layout-column
           (string-append key "-body")
           `((align . "center") (gap . 4) (width . ,slot-width))
           (medallion model key client (eqv? index (hovered model)))
           (layout-column (string-append key "-plate")
                          '((max_width . 136) (self . "center") (align . "center") (padding . #(4 9 4 9)))
             (layout-fill (string-append key "-plate-bg") (theme-color 'surface-raised)
                          #:states `((focus . ((color . ,(theme-color 'primary-soft))))))
             (layout-text (string-append key "-title") (window-label client)
                          #:size (theme-font-size 'small))))))
    (cons
     `((key . ,key) (kind . "group") (input . #t) (input_role . "button") (order . 2)
       (transitions . ((offset . 150)))
       (states . ((hover . ((offset . #(0 -3)))) (pressed . ((offset . #(0 1))))))
       (layout . ((position . "absolute")
                  (left . ,(- (* (car limb) width) (/ slot-width 2)))
                  (top . ,(- (* (cadr limb) height) (/ medallion-size 2)))
                  (width . ,slot-width))))
     (map (lambda (node) (if (assq 'parent node) node (acons 'parent key node)))
          (pk-arriving body away?)))))

(define (workspace-nodes model)
  (let ((count (length (windows model))))
    (call-with-values (lambda () (panel-size (workspace-name model) count))
      (lambda (width height)
        (let ((limbs (workspace-limbs (workspace-name model) count)))
          (list->vector
           (cons
            `((key . "workspace-focus") (parent . "workspace-panel") (kind . "rect")
              (bounds . #(0 0 1 1)) (color . #(0 0 0 0)) (input . #t) (autofocus . #t))
            (apply layout-column "workspace-panel" `((width . ,width) (height . ,height))
                   (bough-nodes model width height limbs)
                   (map (lambda (index client limb)
                          (window-slot model index client limb width height))
                        (iota count) (windows model) limbs)))))))))

;;; Panel hooks for (hearth panel-host)

(export make-panel panel-nodes panel-data panel-activate! panel-input! panel-input-stale? panel-tick!
        panel-closed? panel-capabilities!)
(define (make-panel _name)
  (make-workspace-ui (or (getenv "HEARTH_WORKSPACE") "") (hypr-json "clients")))
(define (panel-capabilities! model capabilities) (workspace-capabilities! model capabilities))
(define (panel-nodes model) (workspace-nodes model))
(define (panel-data model) (workspace-data model))
(define (panel-activate! model key _send!) (workspace-activate! model key))
(define (panel-input! model message _channel _epoch _applied _sequence _send!)
  (workspace-input! model message))
(define (panel-tick! model now) (workspace-tick! model now))
;; The window list never changes while open, so a click made during a redraw
;; still names the right window.
(define (panel-input-stale? _model message)
  (and (member (field message "event") '("activate" "hover_enter" "hover_leave")) #t))
(define (panel-closed? model) (workspace-closed? model))
