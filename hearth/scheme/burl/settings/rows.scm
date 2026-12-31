(define-module (burl settings rows)
  #:use-module (burl settings kit)
  #:use-module (hearth components)
  #:use-module (hearth view)
  #:use-module (ice-9 match)
  #:use-module (srfi srfi-1)
  #:export (setting-value setting-toggle setting-select setting-stepper setting-perform!))

;; Rows bound to one entry of shell.json.  PATH is its keys; what they do is an action that
;; `setting-perform!' carries out.

;; The value at PATH, or DEFAULT when what is there is of another type.
(define (setting-value context path default)
  (let ((value (context-setting context path default)))
    (if (or (and (boolean? default) (boolean? value)) (and (real? default) (real? value))
            (and (string? default) (string? value)))
        value
        default)))

(define* (setting-toggle context path default label #:key detail (enabled? #t))
  (let ((on? (setting-value context path default)))
    (form-toggle label on? (and enabled? `(set ,path ,(not on?))) #:detail detail)))

;; CHOICES are (VALUE . LABEL).  OTHER names a value that is none of them.
(define* (setting-select context path default choices label #:key detail (enabled? #t)
                         (value (context-setting context path default))
                         (other (const #f)))
  (form-select label (map cdr choices)
               (or (list-index (lambda (choice) (equal? value (car choice))) choices) (other value))
               (and enabled? `(choose ,path ,(map car choices))) #:detail detail))

;; Shows the stored value divided by SCALE.
(define* (setting-stepper context path default label #:key detail (scale 1) (from 0) (to 99) (step 1)
                          (enabled? #t))
  (let ((shown (/ (round (* 100 (/ (inexact->exact (setting-value context path default)) scale))) 100)))
    (form-stepper label shown (and enabled? `(scale ,path ,scale))
                  #:detail detail #:from from #:to to #:step step)))

;; Whether ACTION came from one of these rows and was saved.
(define (setting-perform! context action)
  (match action
    (('set path value) (context-set! context path value))
    (('choose path values index) (context-set! context path (list-ref values index)))
    (('scale path scale value)
     (let ((stored (* (inexact->exact value) scale)))
       (context-set! context path (if (integer? stored) stored (exact->inexact stored)))))
    (_ #f)))
