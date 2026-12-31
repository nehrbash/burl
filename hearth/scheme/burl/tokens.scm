(define-module (burl tokens)
  #:use-module (burl schemes)
  #:use-module (burl look)
  #:use-module (hearth theme)
  #:export (burl-root install-tokens! refresh-tokens! art-color art-tone bark-tone bark-hues
            pack-color toned wash))

;; The config root is the directory above scheme/burl/, which holds this module.
(define (burl-root)
  (let ((file (search-path %load-path "burl/tokens.scm")))
    (and file (dirname (dirname (dirname (canonicalize-path file)))))))

(define installed-root #f)
(define installed-colours #f)
(define woodland '())

;; Theme token NAME for ink over the painted wood, pages and night sky, which stay dark
;; under a light scheme: there it is the woodland colour, its gold in the scheme's hue.
(define (art-color name)
  (let ((painted (and (light-scheme?) (assq-ref woodland name))))
    (cond ((not painted) (theme-color name))
          ((eq? name 'primary) (toned painted))
          (else painted))))

(define tone-strength 0.5)

;; The `tone' that recolours painted art for the scheme: its darks towards the token SHADE,
;; its gilding towards the token LIGHT.  #f under the colours the art was painted in.
(define* (art-tone #:key (shade 'surface) (light 'primary) (strength tone-strength))
  (define (rgb name)
    (let ((color (theme-color name)))
      (vector (vector-ref color 0) (vector-ref color 1) (vector-ref color 2))))
  (and (not (equal? (theme-color 'primary) (assq-ref woodland 'primary)))
       `((shade . ,(rgb shade)) (light . ,(rgb light)) (strength . ,strength))))

(define (luminance color)
  (+ (* 0.2126 (vector-ref color 0)) (* 0.7152 (vector-ref color 1))
     (* 0.0722 (vector-ref color 2))))

;; Bark catches less of the accent than gilding does.
(define (bark-tone) (art-tone #:light 'text-muted #:strength 0.4))

;; COLOR as 0xRRGGBB, for a shader parameter.
(define (pack-color color)
  (let ((byte (lambda (i) (inexact->exact (round (* 255 (max 0 (min 1 (vector-ref color i)))))))))
    (+ (* 65536 (byte 0)) (* 256 (byte 1)) (byte 2))))

;; The shade and light of `bark-tone' for the shaders that draw limbs, whose BARK is its
;; strength: each packed, brightened to keep a dark hue exact, or -1 for no tone.
(define (bark-hues)
  (let ((tone (bark-tone)))
    (define (hue color)
      (let ((most (max 1e-4 (apply max (vector->list color)))))
        (pack-color (list->vector (map (lambda (value) (/ value most)) (vector->list color))))))
    (if tone
        (list (hue (assq-ref tone 'shade)) (hue (assq-ref tone 'light)))
        '(-1 -1))))

;; The linear COLOR as Hearth's shaders/image.wgsl draws a pixel of it under `art-tone'.
(define (toned color)
  (let ((tone (art-tone)))
    (if (not tone)
        color
        (let* ((shade (assq-ref tone 'shade)) (light (assq-ref tone 'light))
               (lum (luminance color))
               (at (max 0.0 (min 1.0 (/ (- lum 0.03) 0.32))))
               (blend (* at at (- 3.0 (* 2.0 at))))
               (shade-lum (max 1e-4 (luminance shade))) (light-lum (max 1e-4 (luminance light)))
               (clipped (map (lambda (i)
                               (min 1.0 (* lum (+ (* (- 1.0 blend) (/ (vector-ref shade i) shade-lum))
                                                  (* blend (/ (vector-ref light i) light-lum))))))
                             '(0 1 2)))
               (lost (- lum (luminance (list->vector clipped))))
               (white (/ (max 0.0 lost) (max 1e-4 (+ (- 1.0 lum) lost)))))
          (list->vector
           (append (map (lambda (i hue)
                          (+ (* (- 1.0 tone-strength) (vector-ref color i))
                             (* tone-strength (+ hue (* white (- 1.0 hue))))))
                        '(0 1 2) clipped)
                   (list (vector-ref color 3))))))))

(define (light-scheme?) (> (vector-ref (theme-color 'surface) 1) 0.2))

;; COLOR as a tint of strength ALPHA under text.  The renderer blends linearly, where
;; light over dark looks far stronger than ALPHA says.
(define (wash color alpha)
  (vector (vector-ref color 0) (vector-ref color 1) (vector-ref color 2)
          (if (light-scheme?) alpha (expt alpha 1.6))))

;; The current scheme's overrides: none without a state file, #f when it cannot
;; be read.
(define (scheme-colours)
  (let ((file (scheme-state-file getenv (or (getenv "HOME") ""))))
    (if (file-exists? file)
        (let ((scheme (read-current-scheme file)))
          (and scheme (scheme-theme-overrides scheme)))
        '())))

(define (load-tokens! dir colours)
  (let ((file (string-append dir "/tokens.json")))
    (theme-load-json! file)
    (set! woodland (map (lambda (name) (cons name (theme-color name))) core-color-tokens))
    (theme-load-json! file #:colors colours))
  (set! installed-root dir)
  (set! installed-colours colours))

(define* (install-tokens! #:optional (dir (burl-root)))
  (install-look!)
  (load-tokens! dir (or (scheme-colours) '())))

;; #t when the scheme's colours changed and were installed.  An unreadable state
;; file keeps the colours already shown.
(define (refresh-tokens!)
  (let ((colours (scheme-colours)))
    (and colours
         (not (equal? colours installed-colours))
         (begin (load-tokens! (or installed-root (burl-root)) colours) #t))))
