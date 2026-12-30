;; Every workspace's limb at once, grown out of its card on the bar with a picture of each
;; window hung from it, and one that arches over and round the chosen window's: the window
;; switcher for a held Alt+Tab, or left open to browse.
(define-module (burl panels canopy)
  #:declarative? #f
  #:use-module (burl hypr-ipc)
  #:use-module (burl ornament)
  #:use-module (burl panel-kit)
  #:use-module (burl panels switcher)
  #:use-module (burl panels workspace)
  #:use-module (burl places)
  #:use-module (burl popout-kit)
  #:use-module ((burl system-worker) #:select (burl-setting load-burl-settings))
  #:use-module ((burl tokens) #:select (bark-hues bark-tone))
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
         (in-card-order names places))))

(define (in-card-order names places)
  (sort names (lambda (a b)
                (let* ((at (lambda (name) (assoc-ref places name)))
                       (both? (and (at a) (at b)))
                       (x (if both? (at a) (workspace-order a)))
                       (y (if both? (at b) (workspace-order b))))
                  (or (< x y) (and (= x y) (string<? a b)))))))

(define bar-width 60)
(define limb-inset 8)                   ; how far over the bar a limb starts
(define edge-gap 56)
(define grow-ms 620)
(define settle-ms 400)
(define arch-ms 1700)

;; The top and height of the band each of COUNT limbs ends in on a screen HEIGHT tall, the
;; whole crown below the arch.
(define (bands count height)
  (let ((top (max edge-gap (* 0.135 height))))
    (values top (min 156 (/ (- height top 14) (max 1 count))))))

;; How far out the bough in ROW of COUNT starts to bear windows: the middle ones furthest.
(define (crown-reach row count room)
  (* (min 230 (* 0.2 room)) (sin (* 3.1416 (/ (+ row 1/2) (max 1 count))))))

;; How far along the limb of workspace NAME each of its COUNT windows is, and how long the
;; limb is, which ends DROP from its root, OUT further than it need be and with ROOM across for the last window.
(define (limb-span name count out drop room)
  (let* ((seed (bough-seed name))
         ;; Where it has settled, which takes a limb with far to fall longer.
         (start (+ 235 out (max 0 (- (* 0.9 drop) 280)) (* 50 (random-at (+ seed 5)))))
         (step (min 226 (/ (- room bar-width start) (max 1 (- count 1)))))
         (alongs (map (lambda (i)
                        (+ start (* i step) (* (min 16 (/ step 5)) (random-at (+ seed (* i 31))))))
                      (iota count))))
    (values alongs (+ (if (pair? alongs) (last alongs) (+ 130 out)) 170))))

;; The height of a limb ALONG it, from ROOT at the bar to END; limb.wgsl has the same curve.
(define (limb-y root end length along)
  (let ((t (max 0 (min 1 (/ (+ along limb-inset) (min (max 280 (* 0.9 (abs (- end root))))
                                                            (* 0.75 (+ length limb-inset))))))))
    (+ root (* (- end root) t t (- 3 (* 2 t))))))

;;; State

(define-record-type <canopy>
  (%make-canopy boughs places windows recent selected viewport shaders? icons previews send started
                arrived hold steps dispatch closed? thumbs)
  canopy?
  (boughs canopy-boughs)
  (places places)                       ; workspace names to the middles of their cards
  (windows canopy-windows)              ; every bough's, in the order drawn
  (recent recent)                       ; their places, most recently focused first
  (selected canopy-selected set-selected!)
  (viewport measured-viewport set-viewport!) ; #f until the host has said
  (shaders? shaders? set-shaders!)
  (icons icons)
  (previews previews)
  (send send-proc set-send!)
  (started started set-started!)
  (arrived arrived set-arrived!)
  (hold hold set-hold!)                 ; the file a held Alt+Tab writes, or #f
  (steps steps set-steps!)              ; how many of its steps have been taken
  (dispatch dispatch)
  (closed? canopy-closed? set-closed!)
  ;; Apart from `previews': a small picture of every window, and a large one of one.
  (thumbs thumbs))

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
                  #f #f
                  (if lookup (make-app-icons lookup) (make-app-icons))
                  (make-previews) #f #f '() hold 1 dispatch #f (make-previews "thumbs"))))

(define (viewport model) (or (measured-viewport model) '(1280 . 720)))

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

;; Whether there is room for the arch and the preview in it.
(define (arched? model) (>= (car (viewport model)) 1200))

;; The capture worker takes no fractions, nor 1024.0.
(define (whole number) (inexact->exact (round number)))

;; The size of WINDOW's picture within WIDTH by HEIGHT, from its last capture or its own size.
(define (picture-size image window width height)
  (match (cond (image (cons (assq-ref image 'width) (assq-ref image 'height)))
               ((assq-ref window 'size)
                => (match-lambda (#((? positive? w) (? positive? h)) (cons w h)) (_ #f)))
               (else #f))
    ((w . h) (let ((scale (min (/ width w) (/ height h))))
               (cons (max 16 (whole (* scale w))) (max 16 (whole (* scale h))))))
    (_ (picture-size '((width . 16) (height . 9)) #f width height))))

;; The most the preview's picture may take up inside the arch.
(define (preview-box model)
  (match (viewport model)
    ((width . height) (cons (min 1000 (whole (* 0.32 width))) (min 720 (whole (* 0.46 height)))))))

(define mat 22)                         ; between a preview and its frame, for the filigree

;; Its left, top, width and height with the frame, in the middle of arch.png's opening.
(define (preview-place model)
  (match (viewport model)
    ((width . height)
     (let* ((window (selected-window model)) (box (preview-box model))
            (size (picture-size (previews-image (previews model) "window" (assq-ref window 'id))
                                window (car box) (cdr box)))
            (w (+ (car size) (* 2 mat))) (h (+ (cdr size) (* 2 mat))))
       (list (round (- (+ bar-width (* 0.7 (- width bar-width))) (/ w 2)))
             (round (- (* 0.52 height) (/ h 2)))
             w h)))))

(define (bough-room model)
  (let ((width (car (viewport model))))
    (if (arched? model) (- (* 0.47 width) 80) (- width 90))))

;; Where the bar has the card of workspace NAME, or about there.
(define (card-y model name)
  (min (- (cdr (viewport model)) 60)
       (or (assoc-ref (places model) name)
           (let ((number (string->number name)))
             (+ 154 (* 78 (- (min (or number 7) 8) 1)))))))

;; Whether a BAND is tall enough to hang pictures in.
(define (hung? band) (>= band 92))

;; Per card on the bar, windows or none: (NAME FIRST-INDEX END BAND TIPS ROOT LENGTH), the
;; tips as (X Y).
(define (limbs model)
  (let* ((boughs (canopy-boughs model)) (room (bough-room model))
         (names (in-card-order (delete-duplicates
                                (append (map car boughs)
                                        (map number->string (iota shown-workspaces 1))))
                               (places model)))
         (rows (length names)))
    (call-with-values (lambda () (bands rows (cdr (viewport model))))
      (lambda (top band)
        (let loop ((rest names) (first 0) (row 0))
          (match rest
            (() '())
            ((name . more)
             (let ((count (length (or (assoc-ref boughs name) '())))
                   (root (card-y model name))
                   ;; Its pictures hang below it.
                   (end (+ top (* band row) (if (hung? band) 20 (/ band 2)))))
               (call-with-values
                   (lambda () (limb-span name count (crown-reach row rows room)
                                         (abs (- end root)) room))
                 (lambda (alongs length)
                   (cons (list name first end band
                               (map (lambda (along)
                                      (list (+ bar-width along) (limb-y root end length along)))
                                    alongs)
                               root length)
                         (loop more (+ first count) (+ row 1)))))))))))))

;; The most a hung picture may take up, or #f when the limbs are too crowded for any.
(define (thumb-box model)
  (match (placed-boughs model)
    (() #f)
    ((and placed ((_ _ _ band . _) . _))
     (let* ((gaps (append-map (lambda (limb)
                                (let ((xs (map first (fifth limb))))
                                  (map - (cdr xs) (drop-right xs 1))))
                              placed))
            (height (min (- band 46) (* 9/16 (- (fold min 210 gaps) 14)))))
       (and (hung? band) (>= height 40)
            (cons (whole (* 16/9 height)) (whole height)))))))

;; The limbs that bear windows, which `canopy-tips' numbers.
(define (placed-boughs model)
  (filter (lambda (limb) (pair? (fifth limb))) (limbs model)))

;; (X Y BOUGH) of every window, in the order drawn.
(define (canopy-tips model)
  (append-map (lambda (limb row) (map (match-lambda ((x y) (list x y row))) (fifth limb)))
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

(define (settled? model)
  (= (length (arrived model)) (length (canopy-windows model))))

;; The trunk past the bar's edge, in line with the strip of it that the bar draws.
(define (trunk-node model)
  (let ((width 234) (tone (bark-tone)))
    `((key . "canopy-trunk") (kind . "image") (order . -1)
      (image . ((asset . "woodland/roots.png")))
      (source . ,(vector (* 2 (+ bar-width 65)) 0 (* 2 width) 2880))
      ,@(if tone `((tone . ,tone)) '())
      (layout . ((position . "absolute") (left . ,bar-width) (top . 0)
                 (width . ,width) (height . ,(cdr (viewport model))))))))

;; In the order of limb.wgsl's twigs.
(define limb-art
  #(#("woodland/bough.png" "woodland/bough-growth.png")
    #("woodland/limb-2.png" "woodland/limb-2-growth.png")
    #("woodland/limb-3.png" "woodland/limb-3-growth.png")))

(define (limb-node key order limb row mode stop lit? progress)
  (match limb
    ((name _ end _ _ root length)
     (let* ((height (max 150 (min 236 (+ 60 (* 0.3 length)))))
            (seed (modulo (bough-seed name) 97))
            (left (- bar-width limb-inset))
            (top (- (min root end) height)) (tall (+ (abs (- root end)) (* 2 height)))
            (accent (theme-color 'primary)) (hues (bark-hues)) (alive? (ambient?)))
       `((key . ,key) (kind . "shader") (order . ,order)
         (shader . ((name . "limb.wgsl")
                    (images . ,(vector-ref limb-art (modulo row 3)))
                    (params . ,(list->vector
                                (map exact->inexact
                                     (list 0 (- root top) (+ length limb-inset) (- end top)
                                           height seed (if (even? row) 1 -1) mode
                                           (if lit? 1 0) (- stop left) (modulo row 3)
                                           (first hues)
                                           (vector-ref accent 0) (vector-ref accent 1)
                                           (vector-ref accent 2) (second hues)))))
                    (fps . ,(if alive? (if (= mode 2) 60 30) 0))
                    ,@(if progress `((progress . ,progress)) '())))
         (layout . ((position . "absolute") (left . ,left) (top . ,top)
                    (width . ,(+ length limb-inset 60)) (height . ,tall))))))))

(define (limb-nodes model)
  (let* ((limbs (limbs model)) (chosen (canopy-selected model))
         (here? (lambda (limb)
                  (and chosen (<= (second limb) chosen (+ (second limb) (length (fifth limb)) -1))))))
    (append
     (map (lambda (limb row)
            (limb-node (string-append "canopy-limb-" (first limb)) 0 limb row (if (ambient?) 1 0)
                       0 (here? limb)
                       `((from . ,(if (pk-motion?) 0 1)) (to . 1) (ms . ,grow-ms)
                         (easing . "in_out_cubic"))))
          limbs (iota (length limbs)))
     (filter-map
      (lambda (limb row)
        (and (ambient?) (settled? model) (here? limb)
             (limb-node (format #f "canopy-sap-~a" chosen) 1 limb row 2
                        (first (list-ref (fifth limb) (- chosen (second limb)))) #t #f)))
      limbs (iota (length limbs))))))
;; The limb that arches over the crown from the trunk and round the preview.
(define (arch-nodes model)
  (match (viewport model)
    ((width . height)
     (if (not (and (arched? model) (selected-window model)))
         '()
         (let ((accent (theme-color 'primary)) (hues (bark-hues)) (alive (if (ambient?) 1 0)))
           `(((key . "canopy-arch") (kind . "shader") (order . -1)
              (shader . ((name . "arch.wgsl")
                         (images . #("woodland/arch.png" "woodland/arch-growth.png"))
                         (params . ,(list->vector
                                     (map exact->inexact
                                          `(0 0 ,(- width bar-width) ,height
                                            ,(- (first (preview-place model)) bar-width)
                                            ,@(cdr (preview-place model))
                                            11 ,alive 0 ,(first hues)
                                            ,(vector-ref accent 0) ,(vector-ref accent 1)
                                            ,(vector-ref accent 2) ,(second hues)))))
                         (fps . ,(* 20 alive))
                         (progress . ((from . ,(if (pk-motion?) 0 1)) (to . 1) (ms . ,arch-ms)
                                      (easing . "in_out_cubic")))))
              (layout . ((position . "absolute") (left . ,bar-width) (top . 0)
                         (width . ,(- width bar-width)) (height . ,height))))))))))

(define (at left top width height)
  `(layout . ((position . "absolute") (left . ,left) (top . ,top)
              (width . ,width) (height . ,height))))

;; The picture of a window, IMAGE or its ICON until there is one, in a box at LEFT TOP.
(define (picture-nodes key image icon left top width height order opacity)
  (cons `((key . ,(string-append key "-ground")) (kind . "rect") (order . ,order)
          (color . ,(theme-color 'background)) ,(at left top width height))
        (cond
         (image `(((key . ,(string-append key "-picture")) (kind . "image") (order . ,(+ order 1))
                   (image . ,(preview-source image)) (color . ,(vector 1.0 1.0 1.0 opacity))
                   ,(at left top width height))))
         ((pair? icon)
          (let ((side (round (* 0.4 (min width height)))))
            `(((key . ,(string-append key "-stand-in")) (kind . "image") (order . ,(+ order 1))
               (image . ,icon) (color . #(1.0 1.0 1.0 0.7))
               ,(at (+ left (round (/ (- width side) 2))) (+ top (round (/ (- height side) 2)))
                    side side)))))
         (else '()))))

;; What runes spell a CLASS such as app.zen_browser.zen: its last part.
(define (rune-name class) (last (string-split class #\.)))

(define (preview-nodes model)
  (let ((window (selected-window model)) (key "canopy-preview"))
    (if (not (and window (arched? model)))
        '()
        (match (preview-place model)
          ((left top width height)
           (let* ((class (assq-ref window 'class))
                  (icon (app-icon (icons model) class))
                  (number (string->number (assq-ref window 'workspace)))
                  (place (if (and number (exact-integer? number) (positive? number))
                             (format #f "~@r" number)
                             (assq-ref window 'workspace)))
                  (plate (lambda (suffix style . children)
                           (apply layout-row (string-append key suffix)
                                  `((shrink . 1) (align . "center") (justify . "center") ,@style)
                                  (list `((key . ,(string-append key suffix "-bg")) (kind . "rect")
                                          (order . -1) (color . ,(theme-color 'surface)) (radius . 6)
                                          ,(brass-border 0.6)
                                          (layout . ((position . "absolute") (left . 0) (top . 0)
                                                     (right . 0) (bottom . 0)))))
                                  children))))
             (append
              (list `((key . ,key) (kind . "group") (order . -2) ,(at left top width height)))
              (map
               (lambda (node) (if (assq 'parent node) node (acons 'parent key node)))
               (append
                (list `((key . ,(string-append key "-frame")) (kind . "rect") (order . -1)
                        (color . ,(theme-color 'surface)) (radius . 12) ,(brass-border 0.7)
                        ,(at 0 0 width height)))
                (picture-nodes key (previews-image (previews model) "window" (assq-ref window 'id))
                               icon mat mat (- width (* 2 mat)) (- height (* 2 mat)) 0 1.0)
                (ornament-nodes key "canopy-preview-ornament" (rune-name class) #:crest? #f)
                ;; Set into the frame's edges: the numeral as on its card, and the title.
                (map (lambda (node)
                       (if (equal? (assq-ref node 'key) (string-append key "-head"))
                           (acons 'order 3 node) node))
                     (layout-column (string-append key "-head")
                                    `((position . "absolute") (left . 0) (top . -13) (width . ,width)
                                      (align . "center"))
                       (plate "-place" '((min_width . 44) (padding . #(3 12 3 12)))
                              (layout-text (string-append key "-numeral") place
                                           #:size (theme-font-size 'normal)
                                           #:color (theme-color 'primary)))))
                (map (lambda (node)
                       (if (equal? (assq-ref node 'key) (string-append key "-foot"))
                           (acons 'order 3 node) node))
                     (layout-column (string-append key "-foot")
                                    `((position . "absolute") (left . 0) (top . ,(+ height 10))
                                      (width . ,width) (align . "center"))
                       (plate "-name" `((max_width . ,(- width 40)) (gap . 10) (padding . #(7 16 7 16)))
                              (if (pair? icon)
                                  (layout-image (string-append key "-icon") icon
                                                #:style '((width . 22) (height . 22) (shrink . 0)))
                                  '())
                              (layout-text (string-append key "-title") (assq-ref window 'title)
                                           #:size (theme-font-size 'normal)))))))))))))) 

(define (above-medal nodes) (cons (acons 'order 4 (car nodes)) (cdr nodes)))
(define medal 34)                       ; of the icon a picture hangs from

;; Window INDEX as a button: its picture hung from its limb at X Y by its icon, with its title.
(define (hung-slot model index window x y box)
  (let* ((key (format #f "canopy-window-~a" index)) (lit? (eqv? index (canopy-selected model)))
         (part (lambda (suffix) (string-append key suffix)))
         (class (assq-ref window 'class)) (icon (app-icon (icons model) class))
         (image (previews-image (thumbs model) "window" (assq-ref window 'id)))
         (width (car box)) (height (cdr box)) (drop (+ (/ medal 2) 5))
         (size (picture-size image window width height))
         (left (round (/ (- width (car size)) 2)))
         (inset (/ (- medal 22) 2)))
    (cons
     `((key . ,key) (kind . "group") (input . #t) (input_role . "button") (order . 2)
       (states . ((pressed . ((offset . #(0 1))))))
       ,(at (round (- x (/ width 2))) (round (- y (/ medal 2))) width (+ drop height 22)))
     (map
      (lambda (node) (if (assq 'parent node) node (acons 'parent key node)))
      (pk-arriving
       (layout-column (part "-body") `((width . ,width) (height . ,(+ drop height 22)))
         (picture-nodes key image #f left drop (car size) (cdr size) 0 (if lit? 1.0 0.82))
         (list `((key . ,(part "-rim")) (kind . "rect") (order . 2) (color . #(0 0 0 0)) (radius . 3)
                 (border . ((width . ,(if lit? 2 1)) (color . ,(brass (if lit? 1.0 0.5)))))
                 ,(at (- left 2) (- drop 2) (+ (car size) 4) (+ (cdr size) 4)))
               `((key . ,(part "-medal")) (kind . "rect") (order . 3) (radius . ,(/ medal 2))
                 (color . ,(theme-color (if lit? 'primary-soft 'surface)))
                 (border . ((width . ,(if lit? 2 1)) (color . ,(brass (if lit? 1.0 0.7)))))
                 ,(at (/ (- width medal) 2) 0 medal medal)))
         (if (pair? icon)
             (list `((key . ,(part "-icon")) (kind . "image") (order . 4) (image . ,icon)
                     (color . #(1.0 1.0 1.0 1.0))
                     ,(at (+ (/ (- width medal) 2) inset) inset 22 22)))
             (above-medal (layout-column (part "-initial")
                            `((position . "absolute") (left . ,(/ (- width medal) 2)) (top . 0)
                              (width . ,medal) (height . ,medal) (align . "center")
                              (justify . "center"))
               (layout-text (part "-letter")
                            (string-upcase (string-take (if (string-null? class) "?" class) 1))))))
         (layout-column (part "-foot")
                        `((position . "absolute") (left . 0) (top . ,(+ drop (cdr size) 3))
                          (width . ,width) (align . "center"))
           (layout-column (part "-plate") `((max_width . ,width) (padding . #(1 8 1 8)))
             (layout-fill (part "-plate-bg") (tint 'surface (if lit? 1.0 0.85)) #:radius 6)
             (layout-text (part "-title") (window-label window) #:size (theme-font-size 'small)))))
       (not (memv index (arrived model))))))))

(define (window-label window)
  (let ((class (assq-ref window 'class)) (title (assq-ref window 'title)))
    (cond ((not (string-null? title)) title)
          ((not (string-null? class)) class)
          (else "Window"))))

;; Light behind the wood round the chosen window, and over the card its bough grows from.
(define (disc key x y size order . fields)
  `((key . ,key) (kind . "rect") (order . ,order) (radius . ,(/ size 2)) ,@fields
    (layout . ((position . "absolute") (left . ,(- x (/ size 2))) (top . ,(- y (/ size 2)))
               (width . ,size) (height . ,size)))))

;; The setting of each window in its limb, with light round the chosen one's and a rim round
;; the card that its limb grows from.
(define (setting-nodes model)
  (define tips (canopy-tips model))
  (define box (thumb-box model))
  (define (rim width opacity)
    `(border . ((width . ,width) (color . ,(with-alpha (theme-color 'primary) opacity)))))
  (append-map
   (lambda (index)
     (match (list-ref tips index)
       ((x y row)
        (let ((lit? (eqv? index (canopy-selected model)))
              (key (lambda (part) (format #f "canopy-~a-~a" part index)))
              (stop (lambda (at alpha) (vector at (with-alpha (theme-color 'primary) alpha)))))
          (append
           (if lit?
               (list (disc (key "halo") x (if box (+ y 22 (/ (cdr box) 2)) y)
                           (if box (* 1.9 (car box)) 190) 1 '(color . #(1.0 1.0 1.0 1.0))
                           `(gradient . ((kind . "radial")
                                         (stops . ,(vector (stop 0 0.5) (stop 0.35 0.34)
                                                           (stop 0.65 0.09) (stop 1 0))))))
                     ;; Where bar.scm draws the card and its numeral in their slot.
                     `((key . "canopy-card-rim") (kind . "rect") (order . 1)
                       (color . #(0 0 0 0)) (radius . 6) ,(rim 2 1)
                       (layout . ((position . "absolute") (left . 7) (width . 42) (height . 70)
                                  (top . ,(- (sixth (list-ref (placed-boughs model) row)) 44))))))
               '())
           (if box
               '()
               (list (disc (key "setting") x y 66 1 '(color . #(0.012 0.008 0.005 1.0))
                           (rim 2 (if lit? 1 0.6)))
                     (disc (key "rim") x y 58 3 '(color . #(0 0 0 0)) (rim 1 (if lit? 0.9 0.3))))))))))
   (arrived model)))
(define backdrop-key "canopy-backdrop")

(define (canopy-nodes model)
  (match (viewport model)
    ((width . height)
     (let* ((placed (placed-boughs model))
            (chosen (canopy-selected model)) (box (thumb-box model))
            (plates? (or (null? placed) (>= (fourth (car placed)) 110))))
       (list->vector
        (cons
         `((key . ,backdrop-key) (kind . "rect") (input . #t) (autofocus . #t)
           (capture_keys . #("Tab" "Escape"))
           (bounds . ,(vector 0 0 width height))
           (color . #(0.0 0.0 0.0 0.0)))
         (if (not (measured-viewport model)) '() (apply layout-column "canopy" `((width . ,width) (height . ,height))
                ;; The bar shows through beside it.
                (list `((key . "canopy-shade") (kind . "rect") (order . -3)
                        (color . ,(with-alpha (theme-color 'background) 0.8))
                        (layout . ((position . "absolute") (left . ,bar-width) (top . 0)
                                   (width . ,(- width bar-width)) (height . ,height)))))
                (append
                 (if (shaders? model)
                     (map list (cons (trunk-node model)
                                     (append (limb-nodes model) (arch-nodes model))))
                     '())
                 (map list (setting-nodes model))
                 (map (lambda (index window tip)
                        (let ((class (assq-ref window 'class)) (lit? (eqv? index chosen)))
                          (if box
                              (hung-slot model index window (first tip) (second tip) box)
                              (bough-slot (format #f "canopy-window-~a" index)
                                      (window-label window)
                                      class (app-icon (icons model) class)
                                      (first tip) (second tip)
                                      #:lit? lit? #:away? (not (memv index (arrived model)))
                                      #:above? (< (second tip) (sixth (list-ref placed (third tip))))
                                      #:plate? (or plates? lit?)))))
                      (iota (length (canopy-windows model))) (canopy-windows model)
                      (canopy-tips model))
                 (list (preview-nodes model)))))))))))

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
  (let ((age (- now (started model))))
    (append-map
     (lambda (limb)
       (filter-map (lambda (tip index)
                     (and (or (not (pk-motion?))
                              (>= age (* grow-ms (growth-share (/ (- (car tip) bar-width)
                                                                  (seventh limb))))))
                          index))
                   (fifth limb) (iota (length (fifth limb)) (second limb))))
     (placed-boughs model))))

;; The share of the growing time gone when a limb has grown so far ALONG its length: the
;; inverse of the renderer's in_out_cubic, a little late.
(define (growth-share along)
  (let ((grown (min 1 (+ 0.08 along))))
    (if (< grown 0.5)
        (expt (/ grown 4) 1/3)
        (- 1 (/ (expt (* 2 (- 1 grown)) 1/3) 2)))))

(define (stream! model now)
  (let ((window (selected-window model)) (send (send-proc model)) (box (thumb-box model))
        (ids (delete "" (map (lambda (window) (assq-ref window 'id)) (canopy-windows model)))))
    (when (and window send (not (canopy-closed? model)))
      (when (arched? model)
        (match (preview-box model)
          ;; More than it is drawn at, for a scaled screen.
          ((width . height)
           (previews-stream! (previews model) send now #:selected (assq-ref window 'id)
                             #:width (min 1024 (* 2 width)) #:height (min 1024 (* 2 height))))))
      (when box
        ;; Every window at once, then each in its turn.
        (let ((blank (remove (lambda (id) (previews-settled? (thumbs model) `(("window" . ,id)))) ids))
              (width (* 2 (car box))) (height (* 2 (cdr box))))
          (if (pair? blank)
              (previews-request! (thumbs model) send #:windows blank #:width width #:height height)
              (previews-stream! (thumbs model) send now #:others ids
                                #:width width #:height height)))))))

(define (canopy-tick! model now)
  (unless (or (started model) (not (measured-viewport model))) (set-started! model now))
  (let* ((held? (hold-tick! model))
         (next (if (started model) (reached model now) '()))
         (grown? (not (equal? next (arrived model))))
         (icons? (app-icons-tick! (icons model)
                                  (delete-duplicates (map (lambda (w) (assq-ref w 'class))
                                                          (canopy-windows model))))))
    (set-arrived! model next)
    (when (started model) (stream! model now))
    (or held? grown? icons?)))

(define (canopy-viewport! model width height)
  (let ((size (cons (inexact->exact (round width)) (inexact->exact (round height)))))
    (and (not (equal? size (measured-viewport model)))
         (begin (set-viewport! model size) #t))))

(define (canopy-capabilities! model capabilities)
  (pk-capabilities! capabilities)
  (set-shaders! model (pk-shaders?)))

;;; Panel hooks for (hearth panel-host)

(export make-panel panel-nodes panel-data panel-worker-specs panel-start! panel-message!
        panel-activate! panel-input! panel-input-stale? panel-tick! panel-closed?
        panel-capabilities! panel-viewport!)
(define (make-panel _name)
  (make-canopy (switchable (hypr-json "clients")) #:hold (hold-file)
               #:places (places-read (focused-monitor (hypr-json "monitors")))))
;; CLIENTS but those whose class the setting general.switcher.leaveOut lists.
(define (switchable clients)
  (let ((left-out (burl-setting (load-burl-settings) '("general" "switcher" "leaveOut") #())))
    (if (and (vector? clients) (vector? left-out))
        (list->vector (remove (lambda (client)
                                (member (field client "class") (vector->list left-out)))
                              (vector->list clients)))
        clients)))
(define (focused-monitor monitors)
  (field (and (vector? monitors)
              (find (lambda (monitor) (eq? #t (field monitor "focused"))) (vector->list monitors)))
         "name"))
(define (panel-nodes model) (canopy-nodes model))
(define (panel-data _model) '((sensitive . #t) (surface . "canopy")))
(define (panel-worker-specs _model) (list (previews-worker-spec) (previews-worker-spec "thumbs")))
(define (panel-start! model send!) (set-send! model send!))
(define (panel-message! model worker message _send!)
  (previews-message! (if (equal? worker "thumbs") (thumbs model) (previews model)) message))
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
