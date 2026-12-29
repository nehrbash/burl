(define-module (burl schemes)
  #:use-module (burl settings store)
  #:use-module (json)
  #:use-module (srfi srfi-1)
  #:use-module (srfi srfi-13)
  #:export (scheme-state-file read-current-scheme
            parse-scheme-catalog parse-scheme-modes parse-scheme-variants
            scheme-list-command scheme-modes-command scheme-variants-command
            scheme-select-command scheme-mode-command scheme-variant-command
            scheme-theme-overrides colour-contrast legible-colours))

;; Colour schemes are owned by the `burl` program; this reads what it records
;; and builds the commands that change it.

(define max-entries 128)

(define (scheme-state-file env home)
  (let ((state (env "XDG_STATE_HOME")))
    (string-append (if (and state (not (string-null? state)))
                       state
                       (string-append home "/.local/state"))
                   "/burl/scheme.json")))

(define (hex-colour? value)
  (and (string? value) (= (string-length value) 6) (string-every char-set:hex-digit value)))

(define (colour-entries value)
  (if (list? value)
      (filter (lambda (entry) (and (pair? entry) (hex-colour? (cdr entry)))) value)
      '()))

;;; Legibility

(define (channels hex)
  (map (lambda (index) (string->number (substring hex index (+ index 2)) 16)) '(0 2 4)))

(define (mix from to amount)
  (string-concatenate
   (map (lambda (a b)
          (string-pad (number->string
                       (inexact->exact (round (+ (* a (- 1 amount)) (* b amount)))) 16)
                      2 #\0))
        (channels from) (channels to))))

(define (luminance hex)
  (apply + (map (lambda (weight value)
                  (let ((v (/ value 255.0)))
                    (* weight (if (<= v 0.03928) (/ v 12.92) (expt (/ (+ v 0.055) 1.055) 2.4)))))
                '(0.2126 0.7152 0.0722) (channels hex))))

;; The WCAG ratio of two hex colours.
(define (colour-contrast a b)
  (let ((x (+ 0.05 (luminance a))) (y (+ 0.05 (luminance b))))
    (/ (max x y) (min x y))))

(define mix-steps 20)

;; COLOUR moved toward the first of TOWARD only as far as LEGIBLE? needs, then
;; toward the next.
(define (settle colour legible? . toward)
  (let try ((goals toward) (step 0))
    (cond ((null? goals) (last toward))
          ((> step mix-steps) (try (cdr goals) 0))
          (else (let ((mixed (mix colour (car goals) (/ step mix-steps))))
                  (if (legible? mixed) mixed (try goals (+ step 1))))))))

(define (pole-against back)
  (if (> (colour-contrast "ffffff" back) (colour-contrast "000000" back)) "ffffff" "000000"))

;; COLOURS with each role readable where Burl's panels draw it: text and accents on the
;; raised surface, text on the soft primary, and labels on the filled colours.  Many
;; palettes pair these otherwise, such as a container meant only for its own ink.
(define (legible-colours colours)
  (define (ref name) (assoc-ref colours name))
  (define (set name value) (set! colours (map (lambda (entry)
                                                (if (equal? (car entry) name)
                                                    (cons name value)
                                                    entry))
                                              colours)))
  (define (readable back ratio) (lambda (ink) (>= (colour-contrast ink back) ratio)))
  (let ((raised (ref "surfaceContainerHigh")) (surface (ref "surfaceContainer")))
    (when (and raised surface (ref "onSurface"))
      (set "onSurface" (settle (ref "onSurface") (readable raised 4.5) (pole-against raised)))
      (let ((text (ref "onSurface")))
        (when (ref "onSurfaceVariant")
          (set "onSurfaceVariant" (settle (ref "onSurfaceVariant") (readable raised 4.5) text)))
        (for-each (lambda (name)
                    (when (ref name) (set name (settle (ref name) (readable raised 3) text))))
                  '("primary" "tertiary" "error"))
        (when (ref "primaryContainer")
          (let ((muted (or (ref "onSurfaceVariant") text)))
            (set "primaryContainer"
                 (settle (ref "primaryContainer")
                         (lambda (back) (and (>= (colour-contrast text back) 4.5)
                                             (>= (colour-contrast muted back) 3)))
                         surface))))))
    (for-each (lambda (ink fill)
                (when (and (ref ink) (ref fill))
                  (set ink (settle (ref ink) (readable (ref fill) 4.5) (pole-against (ref fill))))))
              '("onPrimary" "onError") '("primary" "error")))
  colours)

;; The alist name, flavour, mode, variant and colours, or #f when the file is
;; missing or caught mid-write.
(define (read-current-scheme file)
  (and (file-exists? file)
       (false-if-exception
        (let* ((document (read-json-document file))
               (text (lambda (key default)
                       (let ((value (json-ref document (list key) default)))
                         (if (string? value) value default)))))
          `((name . ,(text "name" "nocturne"))
            (flavour . ,(text "flavour" "default"))
            (mode . ,(text "mode" "dark"))
            (variant . ,(text "variant" "tonalspot"))
            (colours . ,(legible-colours
                         (colour-entries (json-ref document '("colours") '())))))))))

(define (nocturne-first a b)
  (cond ((string=? a b) #f)
        ((string=? a "nocturne") #t)
        ((string=? b "nocturne") #f)
        (else (string<? a b))))

;; `burl scheme list` output as ((NAME FLAVOUR COLOURS) ...), or #f.
(define (parse-scheme-catalog text)
  (let ((schemes (false-if-exception (json-string->scm text))))
    (and (pair? schemes) (every pair? schemes)
         (let ((entries
                (append-map
                 (lambda (name)
                   (let ((flavours (assoc-ref schemes name)))
                     (if (and (pair? flavours) (every pair? flavours))
                         (map (lambda (flavour)
                                (list name flavour (colour-entries (assoc-ref flavours flavour))))
                              (sort (map car flavours) string<?))
                         '())))
                 (sort (map car schemes) nocturne-first))))
           (if (> (length entries) max-entries) (take entries max-entries) entries)))))

(define (lines text)
  (filter (lambda (line) (not (string-null? line)))
          (map string-trim-both (string-split text #\newline))))

(define (parse-scheme-modes text)
  (filter (lambda (mode) (member mode '("light" "dark"))) (lines text)))

(define (parse-scheme-variants text)
  (let ((names (filter (lambda (name) (and (< (string-length name) 32)
                                           (string-every char-set:letter name)))
                       (lines text))))
    (if (> (length names) 32) (take names 32) names)))

(define scheme-list-command '("burl" "scheme" "list"))
(define scheme-modes-command '("burl" "scheme" "list" "--modes"))
(define scheme-variants-command '("burl" "scheme" "list" "--variants"))

(define (scheme-select-command name flavour)
  (list "burl" "scheme" "set" "--name" name "--flavour" flavour))

(define (scheme-mode-command mode)
  (and (member mode '("light" "dark")) (list "burl" "scheme" "set" "--mode" mode)))

(define (scheme-variant-command variant)
  (list "burl" "scheme" "set" "--variant" variant))

(define theme-roles
  '((background . "surfaceContainerLowest") (surface . "surfaceContainer")
    (surface-raised . "surfaceContainerHigh") (primary . "primary")
    (primary-soft . "primaryContainer") (on-primary . "onPrimary")
    (bark . "outlineVariant") (accent . "tertiary") (text . "onSurface")
    (text-muted . "onSurfaceVariant")
    (danger . "error") (on-danger . "onError")))

;; SCHEME's colours as (hearth theme) overrides, sRGB vectors by token name.
(define (scheme-theme-overrides scheme)
  (let ((colours (or (assq-ref scheme 'colours) '())))
    (filter-map
     (lambda (role)
       (let ((hex (assoc-ref colours (cdr role))))
         (and hex
              (cons (car role)
                    (list->vector
                     (append (map (lambda (index)
                                    (/ (string->number (substring hex index (+ index 2)) 16) 255.0))
                                  '(0 2 4))
                             '(1)))))))
     theme-roles)))
