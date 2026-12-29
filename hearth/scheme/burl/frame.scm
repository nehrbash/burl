(define-module (burl frame)
  #:use-module (burl ornament)
  #:use-module (hearth theme)
  #:use-module (srfi srfi-1)
  #:export (woodland-frame-nodes burl-frame install-frame!))

(define panel-radius 28)

(define (rounded-rectangle width height inset radius)
  (let ((lo inset) (right (- width inset)) (bottom (- height inset)))
    (vector (vector "M" (+ lo radius) lo)
            (vector "L" (- right radius) lo)
            (vector "Q" right lo right (+ lo radius))
            (vector "L" right (- bottom radius))
            (vector "Q" right bottom (- right radius) bottom)
            (vector "L" (+ lo radius) bottom)
            (vector "Q" lo bottom lo (- bottom radius))
            (vector "L" lo (+ lo radius))
            (vector "Q" lo lo (+ lo radius) lo) #("Z"))))

(define (woodland-frame-nodes key x y width height)
  (let* ((ink (theme-color 'primary))
         (scale (min 1 (/ width 72) (/ height 72)))
         (alpha (lambda (opacity)
                  (vector (vector-ref ink 0) (vector-ref ink 1) (vector-ref ink 2) opacity)))
         (path (lambda (suffix commands opacity fill?)
                 `((key . ,(string-append key suffix)) (kind . "path") (order . 1)
                   (bounds . ,(vector x y width height)) (color . ,(alpha opacity))
                   (path . ((commands . ,commands) (fill . ,fill?)
                            ,@(if fill? '() `((stroke . ((width . ,scale)))))))))))
    (append
      (list (path "-outer" (rounded-rectangle width height (* 0.5 scale) (* 12 scale)) 0.45 #f)
            (path "-inner" (rounded-rectangle width height (* 6 scale) (* 6 scale)) 0.14 #f))
      (map (lambda (i)
             (let ((cx (if (odd? i) (- width (* 18 scale)) (* 18 scale)))
                   (cy (if (> i 1) (- height (* 18 scale)) (* 18 scale)))
                   (r (* 2.12 scale)))
               (path (format #f "-corner-~a" i)
                 (vector (vector "M" cx (- cy r)) (vector "L" (+ cx r) cy)
                         (vector "L" cx (+ cy r)) (vector "L" (- cx r) cy) #("Z")) 0.75 #t)))
           (iota 4)))))

;; Frame pieces are placed by layout so they follow a panel whose height is not known
;; Panels that draw their own ornaments, or none.
(define plain-panels
  '("workspace-panel" "sidebar-card" "utilities-panel" "cheatsheet-panel"))

(define (panel-ornaments root-key . _)
  (if (member root-key plain-panels)
      '()
      (ornament-nodes root-key "burl-frame"
                      (if (string-suffix? "-panel" root-key)
                          (string-drop-right root-key (string-length "-panel"))
                          root-key))))

;; Nodes behind the content of a panel that stands alone: the surface fill, an outline and
;; the ornaments.  The workspace bough grows over the desktop itself.
(define (burl-frame root-key _width _height)
  (if (equal? root-key "workspace-panel")
      '()
      (cons `((key . "burl-panel-surface") (parent . ,root-key) (kind . "rect") (order . -100)
              (color . ,(theme-color 'surface)) (radius . 12) ,(brass-border 0.45)
              (layout . ((position . "absolute") (left . 0) (top . 0) (right . 0) (bottom . 0))))
            (panel-ornaments root-key))))

(define (install-frame!)
  (theme-frame-set! burl-frame)
  (theme-merge-set! "frame" panel-radius panel-ornaments))
