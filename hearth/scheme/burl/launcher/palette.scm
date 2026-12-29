;; The launcher's colours: theme tokens, the current scheme's named colours, and
;; the fixed woodland paints.
(define-module (burl launcher palette)
  #:use-module (burl schemes)
  #:use-module (hearth theme)
  #:use-module (ice-9 format)
  #:use-module (srfi srfi-1)
  #:export (hex-linear mix-hex ui scheme-hex scheme-ink ink-over palette-stamp veil))

(define (channels hex)
  (map (lambda (at) (string->number (substring hex at (+ at 2)) 16)) '(0 2 4)))

;; Hearth takes linear channels everywhere.
(define* (hex-linear hex #:optional (alpha 1.0))
  (theme-linear-color
   (list->vector (append (map (lambda (value) (/ value 255.0)) (channels hex)) (list alpha)))))

;; Mixed as sRGB.
(define (mix-hex a b amount)
  (apply format #f "~2,'0x~2,'0x~2,'0x"
         (map (lambda (x y) (inexact->exact (round (+ (* x (- 1 amount)) (* y amount)))))
              (channels a) (channels b))))

;; Theme token NAME at ALPHA.
(define* (ui name #:optional (alpha 1.0))
  (let ((color (theme-color name)))
    (vector (vector-ref color 0) (vector-ref color 1) (vector-ref color 2) alpha)))

;; Light over dark blended in linear space looks stronger than an sRGB blend;
;; this is about the look ALPHA has there.
(define (veil alpha) (expt alpha 1.6))

;; Changes whenever another scheme is installed.
(define (palette-stamp) (map theme-color core-color-tokens))

(define stamp #f)
(define colours '())

(define (scheme-colours)
  (let ((now (palette-stamp)))
    (unless (equal? now stamp)
      (let ((scheme (read-current-scheme
                     (scheme-state-file getenv (or (getenv "HOME") "/")))))
        ;; A file caught mid-write leaves the stamp alone, so the next scene retries.
        (when scheme
          (set! colours (or (assq-ref scheme 'colours) '()))
          (set! stamp now))))
    colours))

(define (scheme-hex name fallback) (or (assoc-ref (scheme-colours) name) fallback))

(define* (scheme-ink name fallback #:optional (alpha 1.0))
  (hex-linear (scheme-hex name fallback) alpha))

;; The scheme's text or deepest surface, whichever reads better over FILL.
(define (ink-over fill)
  (let ((text (scheme-hex "onSurface" "efe3ca"))
        (surface (scheme-hex "surfaceContainerLowest" "0c0e13")))
    (hex-linear (if (> (colour-contrast text fill) (colour-contrast surface fill))
                    text surface))))
