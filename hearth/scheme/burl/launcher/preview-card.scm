;; NodePreview.qml: the pill that grows out of the current node. Positions are
;; relative to the node's right edge, where `anchor_to' puts the group.
(define-module (burl launcher preview-card)
  #:use-module (srfi srfi-1)
  #:use-module (srfi srfi-13)
  #:use-module (burl launcher model)
  #:export (preview-nodes preview-ring clip-text text-node rect-node curve))

(define pill-width 360)

(define (clip-text text limit)
  (cond ((not (string? text)) "")
        ((> (string-length text) limit) (string-append (substring text 0 (- limit 1)) "…"))
        (else text)))

(define* (text-node key x y w h text size color #:key parent (overflow "ellipsis") weight family)
  ;; Hearth drops the whole text of an ellipsis box lower than 1.35 font sizes.
  (let* ((height (if (equal? overflow "ellipsis") (max h (ceiling (* 1.35 size))) h))
         (y (- y (/ (- height h) 2))))
    `((key . ,key) (kind . "text") (bounds . ,(vector x y w height))
      (text . ,(clip-text text 512))
      (font_size . ,size) (color . ,color) (overflow . ,overflow)
      (font_family . ,(or family "Burl Sans"))
      ,@(if weight `((font_weight . ,weight)) '())
      ,@(if parent `((parent . ,parent)) '()))))

(define* (rect-node key x y w h color #:key parent radius border input? (extra '()))
  `((key . ,key) (kind . "rect") (bounds . ,(vector x y w h)) (color . ,color)
    ,@(if radius `((radius . ,radius)) '())
    ,@(if border `((border . ((width . ,(car border)) (color . ,(cdr border))))) '())
    ,@(if parent `((parent . ,parent)) '())
    ,@(if input? '((input . #t) (capture_keys . #("Tab" "Escape"))) '())
    ,@extra))

(define (curve points width colour)
  `((points . ,(list->vector points)) (width . ,(vector width width)) (color . ,colour)))

(define (line x0 y0 x1 y1 width colour)
  (curve (list x0 y0 x0 y0 x1 y1 x1 y1) width colour))

(define (detail-height text width)
  (if (> (* 6.4 (string-length text)) width) 33 17))

(define (scaled node zoom)
  (define (times value) (* value zoom))
  (define (each values) (list->vector (map times (vector->list values))))
  (define (curve-part part)
    (if (eq? (car part) 'color) part (cons (car part) (each (cdr part)))))
  (map (lambda (entry)
         (case (car entry)
           ((bounds) (cons 'bounds (each (cdr entry))))
           ((font_size radius) (cons (car entry) (times (cdr entry))))
           ((border) `(border . ((width . ,(times (assq-ref (cdr entry) 'width)))
                                 (color . ,(assq-ref (cdr entry) 'color)))))
           ((curves) (cons 'curves
                           (list->vector
                            (map (lambda (curve) (map curve-part curve))
                                 (vector->list (cdr entry))))))
           (else entry)))
       node))

;; PREVIEW is ((kind . S) (title . S) (details . (S ...)) (action . S)). The card is
;; measured in graph units, so it grows with the camera like its node.
(define* (preview-nodes id preview #:key actions? (zoom 1.0))
  (let* ((disc (* 2 preview-radius))
         (left (- disc))
         (width (+ pill-width disc))
         (inset 18)
         (text-width (max 1 (- width (+ disc 18) 48)))
         (kind (or (assq-ref preview 'kind) ""))
         (title (or (assq-ref preview 'title) ""))
         (action (or (assq-ref preview 'action) ""))
         (details (take (or (assq-ref preview 'details) '())
                        (min 4 (length (or (assq-ref preview 'details) '())))))
         (hint (string-join
                (append (if (string-null? action) '() (list (string-append "Enter · " action)))
                        (if actions? '("Shift+Enter · Actions") '()))
                "    "))
         (title-height (if (> (* 10 (string-length title)) text-width) 49 25))
         (rows (append
                (if (string-null? kind) '() (list (list "kind" kind 12 17 (hex-srgb "c7ae7b"))))
                (list (list "title" title 18 title-height (hex-srgb "efe3ca")))
                (map (lambda (detail i)
                       (list (format #f "detail-~a" i) detail 12
                             (detail-height detail text-width) (hex-srgb "c8c3b9")))
                     details (iota (length details)))
                (if (string-null? hint) '()
                    (list (list "hint" hint 12 17 (hex-srgb "c8c3b9"))))))
         (content (+ (fold + 0 (map cadddr rows)) (* 5 (- (length rows) 1))))
         (height (max 140 disc (+ content 48)))
         (top (/ height -2))
         (radius (/ height 2))
         (gold (lambda (alpha) (hex-linear "c7ae7b" alpha)))
         (text-left (+ left disc 18))
         (right (+ left width))
         (arc (- right radius))
         (upper (+ top 16))
         (lower (- (+ top height) 16)))
    (define (row-nodes rows y)
      (if (null? rows)
          '()
          (let ((row (car rows)))
            (cons (text-node (string-append "preview-" (car row)) text-left y text-width
                             (cadddr row) (cadr row) (caddr row) (car (cddddr row))
                             #:parent "preview"
                             #:overflow (if (> (cadddr row) 25) "wrap" "ellipsis")
                             #:weight (and (equal? (car row) "title") 700))
                  (row-nodes (cdr rows) (+ y (cadddr row) 5))))))
    (cons
     `((key . "preview") (kind . "group")
       (anchor_to . ((graph . "graph") (node . ,id) (edge . "right"))))
     (map
      (lambda (node) (scaled node zoom))
      (append
       (list
           (rect-node "preview-pill" left top width height (hex-linear "1b1e26")
                      #:parent "preview" #:radius radius #:border (cons 1.5 (gold 1.0)))
           (rect-node "preview-inner" (+ left 5) (+ top 5) (- width 10) (- height 10)
                      (vector 0 0 0 0) #:parent "preview" #:radius (- radius 5)
                      #:border (cons 1 (gold 0.28)))
           `((key . "preview-flourish") (kind . "curves") (parent . "preview")
             ;; Curve points are relative to these bounds' origin.
             (bounds . ,(vector 0 0 width height))
             (curves
              . ,(vector
                  (curve (list text-left upper (+ text-left 18) (- upper 12)
                               (+ text-left 22) (+ upper 12) (+ text-left 38) upper)
                         1 (gold 0.55))
                  (line (+ text-left 38) upper arc upper 1 (gold 0.55))
                  (curve (list arc upper (+ arc 38) upper (+ arc 34) (+ upper 24)
                               (+ arc 24) (+ upper 7))
                         1 (gold 0.55))
                  (curve (list (+ arc 24) (+ upper 7) (+ arc 14) (- upper 6)
                               (+ arc 46) (- upper 5) (+ arc 30) (+ upper 7))
                         1 (gold 0.55))
                  (curve (list (+ text-left 12) lower (+ text-left 22) (- lower 10)
                               (+ text-left 32) (+ lower 10) (+ text-left 42) lower)
                         1 (gold 0.35))
                  (line (+ text-left 42) lower arc lower 1 (gold 0.35))
                  (line (- right 24) -5 (- right 19) 0 1 (gold 1.0))
                  (line (- right 19) 0 (- right 24) 5 1 (gold 1.0))
                  (line (- right 24) 5 (- right 29) 0 1 (gold 1.0))
                  (line (- right 29) 0 (- right 24) -5 1 (gold 1.0))))))
       (row-nodes rows (/ content -2)))))))

;; The pick's disc again, above the pill, inside its ticked ring.
(define (preview-ring id)
  `((key . "preview-disc") (kind . "graph_node") (graph . "graph") (node . ,id)
    (ring . ((gap . 12) (width . 1) (color . ,(hex-linear "c7ae7b" 0.65)) (ticks . 32)
             (major_every . 4) (major . ,(vector 3 8 0.8)) (minor . ,(vector 1 4 0.4))))))
