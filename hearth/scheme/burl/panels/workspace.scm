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
            workspace-capabilities! workspace-limbs
            bough-shader bough-slot bough-gather bough-seed bough-growth-share
            leafy-tips pack-tip random-at ambient? max-windows panel-height))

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
                      shaders started arrived hovered anchor viewport-height)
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
  (hovered hovered set-hovered!)
  (anchor anchor)                       ; ((EDGE . BAR-WIDTH) . Y), or #f
  (viewport-height viewport-height set-viewport-height!))

;; LOOKUP takes a window class and returns a poll thunk, see spawn-icon-lookup.
(define* (make-workspace-ui name clients #:key (lookup spawn-icon-lookup)
                            (dispatch hypr-dispatch!) (anchor #f))
  (%make-workspace-ui name (workspace-windows clients name) '() #f lookup dispatch #f
                      'unknown #f '() #f anchor #f))

(define (workspace-capabilities! model capabilities)
  (pk-capabilities! capabilities)
  (set-shaders! model (pk-shaders?)))

;;; The bough

(define growth-ms 1250)
(define panel-height 300)               ; panels.json centres the popout on this
(define tip-step 92)
(define row-inset 68)                   ; from the panel's edge to a row of tips
(define ring 29)
(define strand-span 0.62)

(define (random-at seed)
  (let ((n (* (sin (+ (* seed 127.1) 311.7)) 43758.5453)))
    (- n (floor n))))

(define (bough-seed name)
  (fold (lambda (char seed) (modulo (+ (* seed 31) (char->integer char)) 65521))
        13 (string->list name)))

(define (strand-start x) (* 0.22 (max 0 (min 1 (/ x 760)))))

;; How much of the growing time has gone when the strand to X closes on its window:
;; the inverse of the renderer's in_out_cubic.
(define (bough-growth-share x)
  (let ((growth (+ (strand-start x) (* 0.85 strand-span))))
    (if (< growth 0.5)
        (expt (/ growth 4) 1/3)
        (- 1 (/ (expt (* 2 (- 1 growth)) 1/3) 2)))))

;; (X Y DELAY-MS) per window, in pixels from the bar's inner edge and the panel's
;; top: the middle of the ring round its icon, and when the strand has closed on it.
(define (workspace-limbs name count)
  (let ((seed (bough-seed name)))
    (map (lambda (i)
           (let* ((at (+ seed (* i 31)))
                  (x (+ (if (= count 1) 132 92) (* i tip-step) (* 14 (random-at at))))
                  (inset (+ row-inset (* 12 (random-at (+ at 77)))))
                  (y (if (even? (+ i seed)) inset (- panel-height inset))))
             (list x y (inexact->exact (round (* growth-ms (bough-growth-share x)))))))
         (iota count))))

;; How far COUNT strands share one limb: many leave the trunk on their own and twist
;; together, a few would only cross.
(define (bough-gather count)
  (case count ((0 1 2) 1) ((3) 0.7) ((4) 0.35) (else 0)))

;; Tips of leafy strands that hold no window, as far as the shader's eight allow.
(define (leafy-tips name limbs root)
  (let* ((seed (bough-seed name))
         (last-x (if (pair? limbs) (car (last limbs)) 60))
         (first-up? (and (pair? limbs) (< (cadr (car limbs)) (/ panel-height 2))))
         (last-up? (and (pair? limbs) (< (cadr (last limbs)) (/ panel-height 2))))
         ;; A lone limb's leader rises away from its last window.
         (lift (* (bough-gather (length limbs)) (if last-up? 26 -34)))
         (tips (list (list (+ last-x 74)
                           (+ (/ panel-height 2) lift (* 40 (- (random-at seed) 0.5))))
                     (list 66 (if first-up?
                                  (min (- panel-height 40) (+ root 74))
                                  (max 40 (- root 74)))))))
    (take tips (max 0 (min 2 (- max-windows (length limbs)))))))

(define (panel-width limbs)
  (inexact->exact (round (+ 90 (if (pair? limbs) (car (last limbs)) 60)))))

;; The hovered control's middle, down from the panel's top as the host places it.
(define (root-y model)
  (match (anchor model)
    ((_ . y)
     (let* ((top (- y (/ panel-height 2)))
            (height (viewport-height model))
            (top (if height (min top (- height 8 panel-height)) top)))
       (max 12 (min (- panel-height 12) (- y (max 8 top))))))
    (_ (/ panel-height 2))))

(define (bar-width model) (match (anchor model) (((_ . width) . _) width) (_ 60)))
(define (mirrored? model) (match (anchor model) ((("right" . _) . _) #t) (_ #f)))

(define* (pack-tip tip width #:optional (height panel-height))
  (define (share value size) (max 0 (min 1 (/ value size))))
  (+ (* 4096 (inexact->exact (round (* 2047 (share (car tip) width)))))
     (inexact->exact (round (* 4095 (share (cadr tip) height))))))

(define (ambient?) (and (ambience? 'sway) (not (motion-paused?))))

;; A bough HEIGHT tall laid out by STYLE, WIDTH across from the bar's outer edge.
;; TIPS are packed over that width; ROOT is where it leaves a BAR so wide.
(define* (bough-shader key order tips #:key style width bar root seed mode gather fps
                       progress mirrored? (height panel-height))
  (let ((accent (theme-color 'primary)))
    `((key . ,key) (kind . "shader") (order . ,order)
      (shader . ((name . "bough.wgsl")
                 (images . #("woodland/roots.png"))
                 (params . ,(list->vector
                             (map exact->inexact
                                  (append tips (make-list (- max-windows (length tips)) 0)
                                          (list (- bar 8) root seed (if mirrored? 1 0)
                                                (vector-ref accent 0) (vector-ref accent 1)
                                                (vector-ref accent 2)
                                                (+ mode (/ gather 2)))))))
                 (fps . ,fps)
                 ,@(if progress `((progress . ,progress)) '())))
      (layout . ((position . "absolute") (width . ,width) (height . ,height)
                 ,@style)))))

;; Reaches back over the bar, so the strands leave the trunk itself.
(define (shader-node model key order tips seed mode width fps progress)
  (let ((bar (bar-width model)))
    (bough-shader key order tips
                  #:style `((top . 0) (left . ,(if (mirrored? model) 0 (- bar))))
                  #:width (+ width bar) #:bar bar #:root (root-y model) #:seed seed
                  #:mode mode #:gather (bough-gather (length (windows model)))
                  #:fps fps #:progress progress #:mirrored? (mirrored? model))))

(define (bough-nodes model width limbs)
  (case (shaders model)
    ((unknown) '())
    ((#f)
     (list `((key . "workspace-bough") (kind . "image") (order . 0)
             (image . ((asset . "woodland/bough.png")))
             (layout . ,(absolute-fill)))))
    (else
     (let* ((bar (bar-width model))
            (pack (lambda (tip) (pack-tip (cons (+ bar (car tip)) (cdr tip)) (+ width bar))))
            (name (workspace-name model))
            (seed (modulo (bough-seed name) 97))
            (tips (map pack limbs))
            (leafy (map (lambda (tip) (- (pack tip))) (leafy-tips name limbs (root-y model))))
            (hover (hovered model))
            (grow? (pk-motion?))
            (ambient (if (ambient?) 1 0)))
       (cons
        (shader-node model "workspace-growth" 0 (append tips leafy) seed ambient width
                     (if (positive? ambient) 20 0)
                     `((from . ,(if grow? 0 1)) (to . 1) (ms . ,growth-ms) (easing . "in_out_cubic")))
        (if (and grow? hover (< hover (length tips)))
            ;; The shader seeds each strand by its place in the list.
            (list (shader-node model (format #f "workspace-embers-~a" hover) 1
                               (list (list-ref tips hover)) (+ seed (* 7 hover)) 2 width 24 #f))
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

;; Its own reveal: the host's would draw a panel behind the bough and slide both.
(define (workspace-data model)
  `((surface . "workspace") (workspace . ,(workspace-name model))
    (reveal . ((key . "panel-body")))))

(define medallion-size 56)
(define heart-size 54)                  ; what the ring closes on
(define icon-size 34)
(define slot-width 140)
(define slot-height 104)

(define (absolute-fill)
  '((position . "absolute") (left . 0) (top . 0) (right . 0) (bottom . 0)))

(define (medallion key label class image lit?)
  (let ((inset (/ (- heart-size icon-size) 2)))
    (layout-column (string-append key "-medallion")
                   `((width . ,heart-size) (height . ,heart-size) (shrink . 0)
                     (align . "center") (justify . "center"))
      (layout-fill (string-append key "-heart")
                   (if lit? (theme-color 'primary-soft) (tint 'surface 0.94))
                   #:radius 999
                   #:states `((focus . ((color . ,(theme-color 'primary-soft))))))
      (and (pair? image)
           (layout-image (string-append key "-icon") image
                         #:style `((position . "absolute") (left . ,inset) (top . ,inset)
                                   (width . ,icon-size) (height . ,icon-size))))
      ;; Kept under the icon, unseen: a click in flight is refused if the button's words change.
      (layout-text (string-append key "-letter")
                   (string-upcase (string-take (if (string-null? class) label class) 1))
                   #:size (theme-font-size 'extra-large) #:order 2
                   #:color (if (pair? image) (tint 'text 0.0) (theme-color 'text))))))

(define (name-plate key label)
  (layout-column (string-append key "-plate")
                 '((max_width . 136) (align . "center") (padding . #(3 10 3 10)))
    (layout-fill (string-append key "-plate-bg") (tint 'surface 0.98)
                 #:states `((focus . ((color . ,(theme-color 'primary-soft))))))
    (layout-text (string-append key "-title") label
                 #:size (theme-font-size 'small))))

;; A window's button with its icon in the ring at X Y and its name ABOVE? or below it.
(define* (bough-slot key label class image x y #:key lit? away? above? (plate? #t))
  (let* ((medal (medallion key label class image lit?))
         (parts (if plate? (list medal (name-plate key label)) (list medal)))
         (body
          (apply layout-column
                 (string-append key "-body")
                 `((align . "center") (gap . 11) (width . ,slot-width) (height . ,slot-height)
                   (justify . ,(if above? "end" "start")))
                 (if above? (reverse parts) parts))))
    (cons
     `((key . ,key) (kind . "group") (input . #t) (input_role . "button") (order . 2)
       (states . ((pressed . ((offset . #(0 1))))))
       (layout . ((position . "absolute")
                  (left . ,(- x (/ slot-width 2)))
                  (top . ,(if above?
                              (- (+ y (/ heart-size 2)) slot-height)
                              (- y (/ heart-size 2))))
                  (width . ,slot-width) (height . ,slot-height))))
     (map (lambda (node) (if (assq 'parent node) node (acons 'parent key node)))
          (pk-arriving body away?)))))

(define (window-slot model index client limb width)
  (let ((class (window-class client)))
    (bough-slot (string-append "workspace-window-" (number->string index))
                (window-label client) class (assoc-ref (icons model) class)
                (if (mirrored? model) (- width (car limb)) (car limb)) (cadr limb)
                #:lit? (eqv? index (hovered model))
                #:away? (not (memv index (arrived model)))
                ;; The plate goes on the side its strand does not come from.
                #:above? (< (cadr limb) (root-y model)))))

(define (workspace-nodes model)
  (let* ((count (length (windows model)))
         (limbs (workspace-limbs (workspace-name model) count))
         (width (panel-width limbs)))
    (list->vector
     (cons
      `((key . "workspace-focus") (parent . "workspace-panel") (kind . "rect")
        (bounds . #(0 0 1 1)) (color . #(0 0 0 0)) (input . #t) (autofocus . #t))
      (apply layout-column "workspace-panel" `((width . ,width) (height . ,panel-height))
             (bough-nodes model width limbs)
             (map (lambda (index client limb) (window-slot model index client limb width))
                  (iota count) (windows model) limbs))))))

;;; Panel hooks for (hearth panel-host)

(export make-panel panel-nodes panel-data panel-activate! panel-input! panel-input-stale? panel-tick!
        panel-closed? panel-capabilities! panel-viewport!)
(define (make-panel _name)
  (make-workspace-ui (or (getenv "HEARTH_WORKSPACE") "") (hypr-json "clients")
                     #:anchor (parse-anchor (getenv "BURL_PANEL_ANCHOR"))))
(define (panel-viewport! model _width height)
  (and (not (eqv? height (viewport-height model)))
       (begin (set-viewport-height! model height) #t)))
;; TEXT is the --anchor fields, "OUTPUT EDGE X Y W H", as bar.scm passes them.
(define (parse-anchor text)
  (match (string-split (or text "") #\space)
    ((_ edge _ y width height)
     (let ((y (string->number y)) (width (string->number width)) (height (string->number height)))
       (and (real? y) (real? width) (real? height)
            (cons (cons edge width) (+ y (/ height 2))))))
    (_ #f)))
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
