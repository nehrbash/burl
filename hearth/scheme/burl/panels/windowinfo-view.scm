(define-module (burl panels windowinfo-view)
  #:pure
  #:use-module (hearth pure)
  #:use-module (hearth view)
  #:use-module (hearth components)
  #:export (window-controls))

;; BASE is the workspace before the ten on offer, CURRENT the window's own.
(define-component (window-controls base current client? floating? pinned?)
  (with-state ((open? #f))
    (let ((button (lambda (label action tone)
                    (pill label action #:tone tone #:grow 1))))
      (column #:gap 8 #:pad 16 #:shrink 0 #:fill 'surface-raised #:radius 14
        (row #:gap 12 #:align "center"
          (text "Move to workspace" #:grow 1)
          (pill (if open? "v" ">") (lambda () (set! open? (not open?)) #t) #:tone 'primary))
        (and open?
             (map (lambda (first)
                    (row #:gap 8
                      (map (lambda (id)
                             (button (number->string id)
                                     (and client? (not (equal? id current)) (list 'move id))
                                     (if (equal? id current) 'surface 'primary-soft)))
                           (iota 5 (+ base first)))))
                  '(1 6)))
        (row #:gap 8
          (button (if floating? "Tile" "Float") (and client? 'float) 'primary-soft)
          (and floating? (button (if pinned? "Unpin" "Pin") 'pin 'primary-soft))
          ;; A pill's disabled label cannot be read on the danger colour.
          (button "Kill" (and client? 'kill) (if client? 'danger 'surface)))))))
