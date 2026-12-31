(define-module (burl look)
  #:use-module (burl icons)
  #:use-module ((burl ornament) #:select (brass))
  #:use-module (hearth theme)
  #:use-module ((hearth view-host) #:select (current-tones))
  #:export (install-look! look-capabilities! look-shaders?))

;; What makes Hearth's components Burl's: brass edges, bark and parchment rows, its icon font, the
;; gem on a rule and the turning spinner.

(define (rgb value)
  (map (lambda (shift) (/ (logand (ash value shift) #xff) 255.0)) '(-16 -8 0)))
(define bark (rgb #x2f2117))
(define parchment (rgb #xead9b5))
(define black '(0.0 0.0 0.0))

(define (light?) (> (vector-ref ((current-tones) 'surface) 1) 0.2))

;; OVER at OPACITY on UNDER, both sRGB, as one opaque colour.
(define (mix under over opacity)
  (theme-linear-color
   (list->vector (append (map (lambda (u o) (+ (* u (- 1 opacity)) (* o opacity))) under over) '(1.0)))))
(define (srgb name)
  (map (lambda (i) (expt (vector-ref ((current-tones) name) i) (/ 2.2))) '(0 1 2)))

;; The scheme's hue over the surface: many schemes' surfaces are grey.
(define (washed opacity)
  (list->vector (map (lambda (under over) (+ (* under (- 1 opacity)) (* over opacity)))
                     (vector->list ((current-tones) 'surface))
                     (vector->list ((current-tones) 'primary)))))

;; Rows lie on the painted page, whose wood and parchment no scheme changes.
(define (page) (if (light?) parchment bark))
(define (gilded opacity) (lambda () (mix (page) (srgb 'primary) opacity)))

(define roles
  `((edge . ,(lambda () (brass 0.28)))
    (tip-edge . ,(lambda () (brass 0.45)))
    (rule . ,(lambda () (brass 0.24)))
    (track . ,(lambda () (washed 0.06)))
    (track-edge . ,(lambda () (brass 0.4)))
    (thumb . ,(lambda () (washed 0.45)))
    (row . ,(lambda () (mix (page) black (if (light?) 0.035 0.16))))
    (row-edge . ,(gilded 0.18))
    (row-hover . ,(gilded 0.10))
    (row-selected . ,(gilded 0.14))))

;; A renderer without a shader root rejects a shader node, so they are opt-in.
(define shaders? #f)
(define (look-shaders?) shaders?)
(define (look-capabilities! capabilities)
  (set! shaders? (and (member "shader" capabilities) #t)))

(define plain-spinner (theme-part "spinner"))
(define (spinner color still?)
  (if shaders?
      `(((kind . "shader") (order . 3)
         (layout . ((position . "absolute") (left . 0) (top . 0) (right . 0) (bottom . 0)))
         (shader . ((name . "popout-spinner.wgsl") (params . ,color) (fps . ,(if still? 0 30))))))
      (plain-spinner color still?)))

(define (gem-rule _color _still?)
  (define line
    `((kind . "rect") (color . ,(theme-color 'rule)) (layout . ((height . 1) (grow . 1) (basis . 0)))))
  (list line
        `((kind . "path") (color . ,(brass 0.6)) (bounds . #(0 0 21 7))
          (path . ((commands . #(#("M" 10.5 0) #("L" 14 3.5) #("L" 10.5 7) #("L" 7 3.5) #("Z"))) (fill . #t)))
          (layout . ((width . 21) (height . 7) (shrink . 0))))
        line))

(define (install-look!)
  (theme-roles-set! roles)
  (theme-icons-set! (lambda (name filled?)
                      (and=> (false-if-exception (icon-text name))
                             (lambda (glyph) (cons glyph (icon-family filled?))))))
  (theme-parts-set! `(("spinner" . ,spinner) ("rule" . ,gem-rule))))
