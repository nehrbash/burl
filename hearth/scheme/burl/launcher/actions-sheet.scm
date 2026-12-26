;; ActionsOverlay.qml: the parchment-framed list above the search bar.
(define-module (burl launcher actions-sheet)
  #:use-module (srfi srfi-1)
  #:use-module (burl launcher palette)
  #:use-module (burl launcher preview-card)
  #:export (sheet-reveal sheet-scroll move-row sheet-nodes))

(define visible-rows 8)
(define row-height 57)
(define row-gap 8)
(define padding 12)
(define sheet-width 640)

(define (move-row index delta count)
  (max 0 (min (- count 1) (+ index delta))))

;; TOP is the first row shown.
(define (sheet-scroll top delta count)
  (max 0 (min (- count visible-rows) (+ top delta))))

;; The least scroll from TOP that shows SELECTED.
(define (sheet-reveal top selected count)
  (sheet-scroll (min selected (max top (- selected (- visible-rows 1)))) 0 count))

;; ROWS are ((name . S) (desc . S) (icon . S)). BOTTOM is the sheet's lower
;; edge; GLYPH maps an icon name to its text or #f.
(define (sheet-nodes rows selected top viewport-width bottom glyph)
  (if (null? rows)
      '()
      (let* ((count (length rows))
             (shown (min visible-rows count))
             (width (min sheet-width (- viewport-width 32)))
             (height (+ (* shown (+ row-height row-gap)) padding))
             (x (/ (- viewport-width width) 2))
             (y (- bottom height))
             (start (sheet-scroll top 0 count))
             (slot-of (- selected start)))
        (append
         (list (rect-node "sheet" x y width height (ui 'surface) #:radius 25
                          #:border (cons 4 (hex-linear "4a3425"))
                          #:extra '((input . "block"))))
         ;; One node moved by its offset, so the renderer animates between rows.
         (if (< -1 slot-of shown)
             (list (rect-node "sheet-highlight" (+ x padding) (+ y padding)
                              (- width (* 2 padding)) (min row-height (- height padding))
                              (ui 'primary (veil 0.12)) #:radius 16
                              #:extra `((offset . ,(vector 0 (* slot-of (+ row-height row-gap))))
                                        (transition_ms . 350))))
             '())
         (append-map
          (lambda (row slot)
            (let* ((index (+ start slot))
                   (ry (+ y padding (* slot (+ row-height row-gap))))
                   (rx (+ x padding))
                   (rw (- width (* 2 padding)))
                   (icon (glyph (or (assq-ref row 'icon) "")))
                   (key (lambda (part) (format #f "action-~a~a" index part))))
              (append
               (list (rect-node (key "") rx ry rw (min row-height (- height padding))
                                (vector 0 0 0 0) #:radius 16 #:input? #t
                                #:extra `((states
                                           . ((hover
                                               . ((color . ,(ui 'text (veil 0.08))))))))))
               (if icon
                   (list (text-node (key "-icon") (+ rx 20) (+ ry 16) 28 28 icon 24
                                    (ui 'primary) #:overflow "clip"
                                    #:family "Burl Icons"))
                   '())
               (list (text-node (key "-name") (+ rx 56) (+ ry 9) (- rw 76) 20
                                (or (assq-ref row 'name) "") 14 (ui 'text))
                     (text-node (key "-desc") (+ rx 56) (+ ry 31) (- rw 76) 17
                                (or (assq-ref row 'desc) "") 12
                                (scheme-ink "outline" "96928b"))))))
          (take (drop rows start) shown) (iota shown))))))
