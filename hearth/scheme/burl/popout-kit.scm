(define-module (burl popout-kit)
  #:use-module (burl icons)
  #:use-module (burl look)
  #:use-module ((burl list-motion) #:select (faded))
  #:use-module (burl motion)
  #:use-module (hearth theme)
  #:use-module (srfi srfi-1)
  #:use-module (srfi srfi-9)
  #:export (tint pk-icon pk-motion? pk-capabilities! pk-shaders?
            make-arrivals pk-arrive! pk-arrivals-settle! pk-arriving))

;; For the surfaces drawn as nodes: the bar, the canopy, the workspaces and the tab rail.

(define (tint name opacity)
  (let ((color (theme-color name)))
    (vector (vector-ref color 0) (vector-ref color 1) (vector-ref color 2) opacity)))

(define* (pk-icon key name #:key (size 18) (color (theme-color 'text)))
  (let ((glyph (false-if-exception (icon-text name))))
    (list `((key . ,key) (kind . "text") (order . 1) (text . ,(or glyph ""))
            (font_family . ,(icon-family #f)) (font_size . ,size) (color . ,color)
            (layout . ((shrink . 0)))))))

(define (pk-motion?) (and (ambience? 'grow) (not (motion-paused?))))

;; A shader node is rejected by a renderer without a shader root, so it is opt-in.
(define pk-shaders? look-shaders?)
(define pk-capabilities! look-capabilities!)

;; The keys of a list as last drawn, and whether some still have to come in.
(define-record-type <arrivals>
  (%make-arrivals known entering)
  arrivals?
  (known known set-known!)
  (entering entering set-entering!))

;; With SHOWN? the first list is there at once instead of coming in.
(define* (make-arrivals #:key shown?) (%make-arrivals (if shown? #f '()) '()))

;; KEYS is what is about to be drawn; returns those still to come in.  A host that
;; never settles passes no TRACKER, and everything is simply there.
(define (pk-arrive! tracker keys)
  (if (not tracker)
      '()
      (begin
        (set-entering! tracker
                       (if (and (known tracker) (pk-motion?))
                           (filter (lambda (key)
                                     (or (member key (entering tracker))
                                         (not (member key (known tracker)))))
                                   keys)
                           '()))
        (set-known! tracker keys)
        (entering tracker))))

;; #t when something was waiting and the scene has to be drawn again.
(define (pk-arrivals-settle! tracker)
  (and tracker
       (pair? (entering tracker))
       (begin (set-entering! tracker '()) #t)))

;; NODES, whose first is the group holding the rest, held faded and low while AWAY?.
;; The renderer's transitions bring them in once drawn without it.  With FROM they
;; grow from that scale instead.  A ROW?, whose key must be its item's own, also
;; glides to a new place and fades where it was once it is no longer drawn.
(define* (pk-arriving nodes away? #:key from row?)
  (let ((nodes (if away? (faded nodes #t 0) nodes))
        (row? (and row? (pk-motion?))))
    (cons (append (cond (away? (if from
                                   `((scale . ,from) (transitions . ((scale . 0))))
                                   '((offset . #(0 8)) (transitions . ((offset . 0))))))
                        (from '((transitions . ((scale . 220) (easing . "out_back")))))
                        (row? '((transitions . ((place . 180) (easing . "out_cubic")))))
                        (else '()))
                  (if row? '((leave . 150)) '())
                  (car nodes))
          (cdr nodes))))
