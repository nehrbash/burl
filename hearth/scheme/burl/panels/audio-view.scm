(define-module (burl panels audio-view)
  #:pure
  #:use-module (hearth pure)
  #:use-module (hearth view)
  #:use-module (hearth components)
  #:export (picker))

;; A button that opens its choices beneath it. OPTIONS are (NAME CHECKED? ACTION).
(define-component (picker label options)
  (with-state ((open? #f))
    (column #:gap 2 #:shrink 0
      (small-pill label (lambda () (set! open? (not open?)) #t)
                  #:glyph (if open? "expand_less" "expand_more"))
      (and open?
           (map (match-lambda
                  ((name checked? action)
                   (radio-row name checked? (lambda () (set! open? #f) action))))
                options)))))
