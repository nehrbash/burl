;; Brass filigree for panels and cards: scrolling corners that run into a hairline, a crest
;; over the top edge and a band of runes on the lower one that spells the panel's name.
(define-module (burl ornament)
  #:use-module (hearth theme)
  #:use-module (srfi srfi-1)
  #:export (ornament-nodes brass brass-border rune-strokes rune-places))

(define (brass opacity)
  (let ((ink (theme-color 'primary)))
    (vector (vector-ref ink 0) (vector-ref ink 1) (vector-ref ink 2) opacity)))

(define (brass-border opacity) `(border . ((width . 1) (color . ,(brass opacity)))))

(define* (path-node key parent width height commands opacity #:key fill? (layout '()))
  `((key . ,key) (parent . ,parent) (kind . "path") (order . 1) (color . ,(brass opacity))
    (bounds . ,(vector 0 0 width height))
    (path . ((commands . ,(list->vector commands)) (fill . ,(and fill? #t))
             ,@(if fill? '() '((stroke . ((width . 1)))))))
    (layout . ((width . ,width) (height . ,height) (shrink . 0) ,@layout))))

;;; Runes

;; Elder Futhark by letter, as strokes in a cell 5 wide and 10 tall.
(define runes
  '((#\a ((0 0) (0 10)) ((0 0) (5 4)) ((0 3.5) (5 7.5)))
    (#\b ((0 0) (0 10)) ((0 0) (4 2.5) (0 5) (4 7.5) (0 10)))
    (#\c ((4 1) (0 5) (4 9)))
    (#\d ((0 0) (0 10)) ((5 0) (5 10)) ((0 1) (5 9)) ((5 1) (0 9)))
    (#\e ((0 10) (0 0) (2.5 3) (5 0) (5 10)))
    (#\f ((0 0) (0 10)) ((0 5) (5 1)) ((0 8) (5 4)))
    (#\g ((0 0) (5 10)) ((5 0) (0 10)))
    (#\h ((0 0) (0 10)) ((5 0) (5 10)) ((0 3.5) (5 6.5)))
    (#\i ((2.5 0) (2.5 10)))
    (#\j ((3 1) (0 4) (3 7)) ((2 3) (5 6) (2 9)))
    (#\l ((0 10) (0 0) (4 4)))
    (#\m ((0 10) (0 0) (5 5)) ((5 10) (5 0) (0 5)))
    (#\n ((2.5 0) (2.5 10)) ((0 3.5) (5 6.5)))
    (#\o ((0 10) (5 4) (2.5 0) (0 4) (5 10)))
    (#\p ((5 0) (3 2.5) (0 0) (0 10) (3 7.5) (5 10)))
    (#\r ((0 10) (0 0) (4 2.5) (0 5) (5 10)))
    (#\s ((4 0) (0 3.5) (4 6.5) (0 10)))
    (#\t ((2.5 10) (2.5 0)) ((0 3) (2.5 0) (5 3)))
    (#\u ((0 10) (0 0) (5 4) (5 10)))
    (#\w ((0 10) (0 0) (4 2.5) (0 5)))
    (#\x ((2.5 0) (2.5 10)) ((0 0) (2.5 4) (5 0)))))

(define (rune-strokes letter)
  (assv-ref runes (rune-letter letter)))

(define (rune-letter letter)
  (case letter ((#\k #\q) #\c) ((#\v) #\u) ((#\y) #\j) ((#\z) #\x) (else letter)))

;; Where each letter of NAME is in `runes', as book.wgsl numbers them.
(define (rune-places name)
  (filter-map (lambda (letter)
                (list-index (lambda (rune) (eqv? (car rune) (rune-letter letter))) runes))
              (string->list (string-downcase name))))

(define max-runes 13)

(define (rune-band key parent name scale)
  (let* ((strokes (filter-map rune-strokes (string->list (string-downcase name))))
         (strokes (take strokes (min max-runes (length strokes))))
         (step (* 10 scale)) (height (if (< scale 1) 11 13)) (top (/ (- height (* 9 scale)) 2)))
    (path-node key parent (max 1 (- (* step (length strokes)) (* 4 scale))) height
               (append-map
                (lambda (rune i)
                  (append-map
                   (lambda (line)
                     (map (lambda (point command)
                            (vector command (+ 0.5 (* i step) (* scale (first point)))
                                    (+ top (* 0.9 scale (second point)))))
                          line (cons "M" (make-list (- (length line) 1) "L"))))
                   rune))
                strokes (iota (length strokes)))
               0.6)))

;;; Corners

;; From the corner's gem along both edges, in a box ARM on a side.
(define arm 64)
(define sweep '(("M" 9.5 26) ("C" 9.5 13 13 9.5 26 9.5)))
(define scrolls
  '(("M" 26 9.5) ("L" 64 9.5)
    ("M" 27 9.5) ("C" 34 9 37 2.5 43 3.5) ("C" 47.5 4.5 46 8.5 43 7.3)
    ("M" 40 9.5) ("C" 47 10 49 17 55 15.5) ("C" 59 14 57 10.8 54.5 12.4)))
(define leaves
  '(("M" 25 11) ("Q" 28 17.5 36 15) ("Q" 32 10.5 25 11) ("Z")))
(define gem '(("M" 17 13.6) ("L" 20.4 17) ("L" 17 20.4) ("L" 13.6 17) ("Z")))

(define (corner-nodes parent prefix scale horizontal vertical)
  (let* ((size (* arm scale))
         (place (lambda (x y)
                  (list (if (eq? horizontal 'right) (- size (* scale x)) (* scale x))
                        (if (eq? vertical 'bottom) (- size (* scale y)) (* scale y)))))
         (draw (lambda (commands turned?)
                 (map (lambda (command)
                        (let loop ((rest (cdr command)) (points '()))
                          (if (null? rest)
                              (apply vector (car command) (reverse points))
                              (loop (cddr rest)
                                    (append (reverse (if turned?
                                                         (place (cadr rest) (car rest))
                                                         (place (car rest) (cadr rest))))
                                            points)))))
                      commands)))
         (both (lambda (commands) (append (draw commands #f) (draw commands #t))))
         (node (lambda (name commands opacity fill?)
                 (path-node (string-append prefix name) parent size size commands opacity
                            #:fill? fill?
                            #:layout `((position . "absolute") (,horizontal . 0) (,vertical . 0))))))
    (list (node "-scroll" (append (draw sweep #f) (both scrolls)) 0.5 #f)
          (node "-leaves" (both leaves) 0.42 #t)
          (node "-gem" (draw gem #f) 0.85 #t))))

;;; Edges

(define crest-width 60)
(define (crest-node key parent height)
  (let* ((c (/ height 2)) (middle (/ crest-width 2))
         (side (lambda (way)
                 (define (x v) (+ middle (* way v)))
                 (list (vector "M" (x 6) c) (vector "L" (x 30) c)
                       (vector "M" (x 7) c)
                       (vector "C" (x 13) c (x 15) (- c 5.5) (x 20) (- c 5))
                       (vector "C" (x 24) (- c 4) (x 22.5) (- c 0.8) (x 20) (- c 2))
                       (vector "M" (x 7) c)
                       (vector "C" (x 11) c (x 12) (+ c 5) (x 16) (+ c 4.5))
                       (vector "C" (x 19) (+ c 3.6) (x 18) (+ c 1.2) (x 16) (+ c 2))))))
    (path-node key parent crest-width height
               (append (list (vector "M" middle (- c 5)) (vector "L" (+ middle 5) c)
                             (vector "L" middle (+ c 5)) (vector "L" (- middle 5) c) #("Z")
                             (vector "M" middle (- c 2)) (vector "L" (+ middle 2) c)
                             (vector "L" middle (+ c 2)) (vector "L" (- middle 2) c) #("Z"))
                       (side 1) (side -1))
               0.7)))

(define (line-node key parent layout)
  `((key . ,key) (parent . ,parent) (kind . "rect") (order . 1) (color . ,(brass 0.5))
    (layout . ,layout)))

;; An edge from corner to corner with MIDDLE, a node made for its parent, set into it.
(define (edge-nodes parent key arm height side middle)
  (cons* `((key . ,key) (parent . ,parent) (kind . "group") (order . 1)
           (layout . ((position . "absolute") (left . ,arm) (right . ,arm)
                      (,side . ,(if (= height 13) 3 0)) (height . ,height)
                      (direction . "row") (align . "center") (gap . ,(if middle 8 0)))))
         (let ((line (lambda (suffix)
                       (line-node (string-append key suffix) key
                                  '((height . 1) (grow . 1) (shrink . 1) (basis . 0))))))
           (if middle
               (list (line "-a") (middle key) (line "-b"))
               (list (line "-a"))))))

;; Ornaments for the laid-out group PARENT, filling it, their keys starting with PREFIX.
;; NAME is spelled in runes.  SMALL? suits a card inside a panel.
(define* (ornament-nodes parent prefix name #:key small? (crest? (not small?)))
  ;; Either way the hairline falls on a whole pixel, 9 or 5 in.
  (let* ((scale (if small? (/ 5.5 9.5) 1)) (height (if small? 11 13)) (inset (if small? 5 9))
         (reach (* arm scale))
         (key (lambda (suffix) (string-append prefix suffix))))
    (append
     (append-map (lambda (corner)
                   (corner-nodes parent (key (car corner)) scale (cadr corner) (caddr corner)))
                 '(("-tl" left top) ("-tr" right top) ("-bl" left bottom) ("-br" right bottom)))
     (edge-nodes parent (key "-top") reach height 'top
                 (and crest? (lambda (group) (crest-node (key "-crest") group height))))
     (edge-nodes parent (key "-bottom") reach height 'bottom
                 (and (any rune-strokes (string->list (string-downcase name)))
                      (lambda (group)
                        (rune-band (key "-runes") group name (if small? 0.8 1)))))
     (map (lambda (side)
            (line-node (key (string-append "-" (symbol->string side))) parent
                       `((position . "absolute") (top . ,reach) (bottom . ,reach)
                         (,side . ,inset) (width . 1))))
          '(left right)))))
