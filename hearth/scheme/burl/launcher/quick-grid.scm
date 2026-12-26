;; Content.qml's quick grid: up to eight twigs on branches above the search bar.
(define-module (burl launcher quick-grid)
  #:use-module (srfi srfi-1)
  #:use-module (burl launcher model)
  #:use-module (burl launcher palette)
  #:use-module (burl launcher preview-card)
  #:export (page-size page-count page-slice turn-page twig-place quick-grid-nodes
            centred-text))

(define page-size 8)
(define grid-height 194)

(define (page-count n) (max 1 (quotient (+ n (- page-size 1)) page-size)))

(define (page-slice entries page)
  (let ((start (* page page-size)))
    (if (>= start (length entries))
        '()
        (let ((tail (drop entries start)))
          (take tail (min page-size (length tail)))))))

(define (turn-page page delta n)
  (modulo (+ page delta) (page-count n)))

;; A root laid out around its own width, since text has no alignment of its own.
;; WITHIN is the (WIDTH . HEIGHT) of the viewport the renderer keeps it inside.
(define* (centred-text key x y limit text size color within #:key family)
  `((key . ,key) (kind . "text") (bounds . #(0 0 0 0)) (text . ,(clip-text text 256))
    (font_size . ,size) (color . ,color) (overflow . "ellipsis")
    (font_family . ,(or family "Burl Sans"))
    (layout . ((max_width . ,limit)
               (anchor . ((point . ,(vector x y)) (align . #(0.5 0))
                          (within . ,(vector 0 0 (car within) (cdr within)))))))))

(define (reach index) (+ 0.18 (* (quotient index 2) 0.055)))
(define (side index) (if (even? index) -1 1))

;; Top-left and width of twig INDEX in a grid WIDTH wide.
(define (twig-place index width)
  (let ((w (* width 0.30)))
    (values (- (* width (+ 0.5 (* (side index) (reach index)))) (/ w 2))
            (+ 5 (* 43 (quotient index 2)))
            w)))

(define (branch i width)
  (let* ((row (quotient i 2))
         (x (* width (+ 0.5 (* (side i) (reach i)))))
         (y (+ 22 (* 43 row)))
         (middle (/ width 2)))
    (list (vector "M" middle (- grid-height 14))
          (vector "C" middle (+ y 28) x (+ y 35) x y))))

;; Paths rather than curves, whose colours cannot fade: the bark of each row, then
;; the light along every branch.
(define (branch-nodes x y width count)
  (define (strokes key indices thickness color)
    `((key . ,key) (kind . "path") (bounds . ,(vector x y width grid-height))
      (color . ,color)
      (path . ((commands . ,(list->vector (append-map (lambda (i) (branch i width)) indices)))
               (fill . #f) (stroke . ((width . ,thickness)))))))
  (append
   (map (lambda (row)
          (strokes (format #f "grid-bark-~a" row)
                   (filter (lambda (i) (< i count)) (list (* 2 row) (+ 1 (* 2 row))))
                   (- 5 (* row 0.7)) (hex-linear "4a3425")))
        (iota (quotient (+ count 1) 2)))
   (list (strokes "grid-light" (iota count) 0.8 (hex-linear "d9c391" 0.45)))))

;; CHOICES are the labels of this page. BOTTOM is the grid's lower edge.
(define (quick-grid-nodes choices count page title viewport-width bottom)
  (let* ((width (min (- viewport-width 80) 900))
         (x0 (/ (- viewport-width width) 2))
         (y0 (- bottom grid-height))
         (middle (/ viewport-width 2))
         (parchment (hex-linear "f3e7c9")))
    (append
     (list (centred-text "grid-title" middle (- y0 28) (min 500 width) title 18 parchment
                         (cons viewport-width bottom) #:family "DejaVu Serif"))
     (branch-nodes x0 y0 width (length choices))
     (append-map
      (lambda (label i)
        (call-with-values (lambda () (twig-place i width))
          (lambda (tx ty tw)
            (let ((x (+ x0 tx)) (y (+ y0 ty)))
              (list
               (rect-node (format #f "twig-~a" i) x y tw 34 (ui 'surface 0.96)
                          #:radius 17 #:border (cons 1 (scheme-ink "outline" "96928b"))
                          #:input? #t
                          #:extra
                          `((states
                             . ((hover
                                 . ((color . ,(scheme-ink "surfaceContainerHighest"
                                                          "303540" 0.96))
                                    (border . ((width . 1)
                                               (color . ,(ui 'primary))))))))))
               (text-node (format #f "twig-~a-key" i) (+ x 12) (+ y 10) 36 14
                          (format #f "Alt+~a" (+ i 1)) 11 (ui 'primary))
               (text-node (format #f "twig-~a-label" i) (+ x 58) (+ y 9) (max 1 (- tw 70)) 16
                          label 12 (ui 'text)))))))
      choices (iota (length choices)))
     (list (rect-node "grid-pager" (- middle 120) (- bottom 24) 240 24 (vector 0 0 0 0)
                      #:extra '((input . "wheel")))
           (centred-text "grid-footer" middle (- bottom 16) width
                         (format #f "~a connections   ·   ~a/~a   ·   Alt+[ ] browse   ·   Alt+← back"
                                 count (+ page 1) (page-count count))
                         11 parchment (cons viewport-width bottom))))))
