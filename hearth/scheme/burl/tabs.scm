;; Tabs on an engraved rail.  The rail rises into a carved arch round the shown tab, and
;; the arch glides along it when another is picked.
(define-module (burl tabs)
  #:use-module (burl icons)
  #:use-module (burl popout-kit)
  #:use-module (hearth controls)
  #:use-module (hearth theme)
  #:use-module (ice-9 match)
  #:use-module (srfi srfi-1)
  #:export (tab-strip tab-strip-height))

(define tab-strip-height 48)
(define small-height 34)
(define glide-ms 260)
;; Room at either end of the rail for the outermost arch's scrolls.
(define end-room 14)

(define (fade color opacity)
  (vector (vector-ref color 0) (vector-ref color 1) (vector-ref color 2) opacity))

(define (diamond x y r)
  (list (vector "M" x (- y r)) (vector "L" (+ x r) y) (vector "L" x (+ y r))
        (vector "L" (- x r) y) #("Z")))

;; Commands drawn on the right of X = MIDDLE, or mirrored to its left.
(define (mirrored middle way commands)
  (map (lambda (command)
         (let loop ((rest (cdr command)) (out (list (car command))))
           (if (null? rest)
               (list->vector (reverse out))
               (loop (cddr rest)
                     (cons* (cadr rest) (+ middle (* way (car rest))) out)))))
       commands))
(define (both-sides middle commands)
  (append (mirrored middle 1 commands) (mirrored middle -1 commands)))

;; Half an arch HALF wide standing on the rail at BASE: notched shoulders and an ogee crown.
(define (half-arch half base)
  `(("M" ,(+ half 7) ,base)
    ("Q" ,half ,base ,half ,(- base 7))
    ("L" ,half 19)
    ("Q" ,(- half 9) 19 ,(- half 9) 10)
    ("L" 17 10)
    ("C" 8 10 4 9 0 3)))

(define (scroll half base)
  `(("M" ,(+ half 5) ,base)
    ("C" ,(+ half 9) ,base ,(+ half 9) ,(- base 6) ,(+ half 14) ,(- base 5.5))
    ("C" ,(+ half 18) ,(- base 4.5) ,(+ half 16.5) ,(- base 1.4) ,(+ half 14) ,(- base 2.4))))

;; What a small strip slides under its shown tab: the crest of a panel's frame.
(define (crest base)
  `(("M" 7 ,base)
    ("C" 13 ,base 15 ,(- base 5.5) 20 ,(- base 5))
    ("C" 24 ,(- base 4) 22.5 ,(- base 0.8) 20 ,(- base 2))
    ("M" 7 ,base)
    ("C" 11 ,base 12 ,(+ base 4.5) 16 ,(+ base 4))
    ("C" 19 ,(+ base 3.3) 18 ,(+ base 1.2) 16 ,(+ base 2))))

;; TABS is a list of (KEY LABEL ICON), ICON an icon name or #f, and SELECTED the shown one's
;; KEY.  KEY is what a click activates; node keys otherwise start with NAME.  The strip is
;; WIDTH wide, its tabs equal and no wider than TAB-LIMIT.  GROUND, a colour, backs a strip
;; that lies on artwork.
(define* (tab-strip name tabs selected width
                    #:key small? (ink (theme-color 'primary)) (tab-limit 190) (style '())
                    ground)
  (define height (if small? small-height tab-strip-height))
  (define base (- height 6.5))
  (define count (max 1 (length tabs)))
  (define tab-width
    (floor (min tab-limit (/ (- width (* 2 end-room)) count))))
  (define left (floor (/ (- width (* tab-width count)) 2)))
  (define shown (list-index (lambda (tab) (equal? (car tab) selected)) tabs))
  (define ms (if (pk-motion?) glide-ms 0))
  (define (key suffix) (string-append name suffix))
  (define (at index) (+ left (* index tab-width)))
  (define (in parent node) (acons 'parent parent node))
  (define* (path id x w commands opacity #:key fill? (order 2))
    `((key . ,(key id)) (kind . "path") (order . ,order) (color . ,(fade ink opacity))
      (bounds . ,(vector x 0 w height))
      (path . ((commands . ,(list->vector commands)) (fill . ,(and fill? #t))
               ,@(if fill? '() '((stroke . ((width . 1)))))))))
  (define (rail id from to)
    `((key . ,(key id)) (kind . "rect") (order . 1) (color . ,(fade ink 0.4))
      (bounds . ,(vector from (- base 0.5) (max 0 (- to from)) 1))
      (transitions . ((place . ,ms) (size . ,ms) (easing . "out_cubic")))))
  (define middle (/ tab-width 2))
  (define half (- middle 5))
  (define marker
    (if (not shown)
        '()
        (let ((group (key "-marker")))
          (cons
           `((key . ,group) (kind . "group") (order . 2)
             (bounds . ,(vector (at shown) 0 tab-width height))
             (transitions . ((place . ,ms) (easing . "out_cubic"))))
           (map (lambda (node) (in group node))
                (if small?
                    (list (path "-crest" 0 tab-width (both-sides middle (crest base)) 0.8)
                          (path "-gem" 0 tab-width (diamond middle base 4) 0.95 #:fill? #t))
                    (list
                     `((key . ,(key "-glow")) (kind . "rect") (order . 0) (color . #(1 1 1 1))
                       (bounds . ,(vector (- middle half) 20 (* 2 half) (- base 20)))
                       (gradient . ((kind . "linear") (angle . 90)
                                    (stops . ,(vector (vector 0 (fade ink 0.0))
                                                      (vector 1 (fade ink 0.09)))))))
                     (path "-arch" 0 tab-width (both-sides middle (half-arch half base)) 0.85)
                     ;; A path is cut off at its bounds, and these reach past the tab.
                     (path "-scrolls" (- end-room) (+ tab-width (* 2 end-room))
                           (both-sides (+ middle end-room) (scroll half base)) 0.6)
                     (path "-studs" 0 tab-width
                           (append (diamond (- middle half -3) 13 1.8)
                                   (diamond (+ middle half -3) 13 1.8))
                           0.7 #:fill? #t)
                     (path "-gem" 0 tab-width (diamond middle base 3.5) 0.95
                           #:fill? #t))))))))
  (define (tab-nodes tab index)
    (match tab
      ((id label icon)
       (let* ((on? (eqv? index shown))
              (color (if on? ink (theme-color 'text-muted)))
              (part (lambda (suffix) (string-append name "-" (number->string index) suffix)))
              (row (part "-label"))
              (tinted (lambda (nodes)
                        (map (lambda (node)
                               (append `((parent . ,row) (transitions . ((color . ,ms)))) node))
                             nodes))))
         (append
          (list
           `((key . ,id) (kind . "rect") (order . 5) (radius . 4) (color . ,(fade ink 0.0))
             (bounds . ,(vector (+ (at index) 8) (if small? 1 13) (- tab-width 16)
                                (- base (if small? 7 17))))
             (input . #t) (input_role . "button") (transitions . ((color . 120)))
             (states . ((hover . ((color . ,(fade ink 0.07))))
                        (pressed . ((color . ,(fade ink 0.14))))
                        (focus . ((color . ,(fade ink 0.1))
                                  (border . ((width . 1) (color . ,(fade ink 0.55)))))))))
           `((key . ,row) (kind . "group") (order . 3)
             (layout . ((position . "absolute") (left . ,(at index)) (top . ,(if small? 0 12))
                        (width . ,tab-width) (height . ,(- base (if small? 5 15)))
                        (direction . "row") (align . "center") (justify . "center")
                        (gap . 7) (padding . #(0 8 0 8))))))
          (if icon
              (tinted (pk-icon (part "-icon") icon #:size (if small? 14 17) #:color color))
              '())
          (tinted
           (map (lambda (node) (acons 'font_weight (if on? 600 400) node))
                (layout-text (part "-text") label #:color color
                             #:size (control-font (if small? 'smaller 'normal)))))
          (if on?
              '()
              (list (path (string-append "-" (number->string index) "-tick") (at index) tab-width
                          (diamond middle base 2) 0.5 #:fill? #t))))))))
  (define-values (gap-from gap-to)
    (cond ((not shown) (values width width))
          (small? (values (+ (at shown) middle -7) (+ (at shown) middle 7)))
          (else (values (+ (at shown) (- middle half 7)) (+ (at shown) middle half 7)))))
  (cons `((key . ,name) (kind . "group")
          (layout . ((width . ,width) (height . ,height) (shrink . 0) ,@style)))
        (map (lambda (node) (if (assq 'parent node) node (in name node)))
             (append (if ground
                         (list `((key . ,(key "-ground")) (kind . "rect") (order . 0)
                                 (color . #(1 1 1 1)) (bounds . ,(vector 0 0 width base))
                                 (gradient . ((kind . "linear") (angle . 90)
                                              (stops . ,(vector (vector 0 (fade ground 0.0))
                                                                (vector 0.35 (fade ground 0.85))
                                                                (vector 1 (fade ground 0.94))))))))
                         '())
                     (list (rail "-rail-left" 0 gap-from) (rail "-rail-right" gap-to width))
                     (list (path "-ends" 0 width
                                 (append (diamond 2 base 2) (diamond (- width 2) base 2))
                                 0.7 #:fill? #t))
                     marker
                     (append-map tab-nodes tabs (iota (length tabs)))))))
