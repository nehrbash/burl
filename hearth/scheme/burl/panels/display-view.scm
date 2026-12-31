(define-module (burl panels display-view)
  #:pure
  #:use-module (hearth pure)
  #:use-module (hearth view)
  #:export (display-canvas setting-line))

(define-component (monitor-tile identity name x y width height state)
  (let ((fill (case state ((dragged) 'primary) ((picked) 'primary-soft) (else 'surface))))
    (column #:press (list 'select identity) #:input (list 'tile identity)
            #:width width #:height height #:radius 8 #:fill fill #:hover fill #:focus fill
            #:justify "center" #:pad #(0 8 0 8)
      (text name))))

;; TILES are (IDENTITY NAME X Y WIDTH HEIGHT STATE), placed within the canvas.
(define-component (display-canvas width height tiles)
  (row #:width width #:height height #:radius 12 #:fill 'surface-raised #:self "center" #:shrink 0
    (each (tile tiles #:key (first tile))
      (match tile
        ((identity name x y w h state)
         (column #:at (vector x y) (monitor-tile identity name x y w h state)))))))

(define-component (setting-line label #:rest controls)
  (row #:align "center" #:gap 6 #:min-height 32 #:shrink 0
    (text label #:grow 1)
    controls))
