(define-module (burl settings mouse)
  #:declarative? #f
  #:use-module (burl settings kit)
  #:use-module (json)
  #:use-module (ice-9 match)
  #:use-module (srfi srfi-1)
  #:use-module (srfi srfi-9)
  #:export (page-id page-title page-icon make-page page-nodes page-activate! page-input!
            page-tick! page-message! page-worker-specs page-show!
            eval-command option-value))

(define page-id "mouse")
(define page-title "Mouse")
(define page-icon "mouse")

(define keys '("accel_profile" "sensitivity" "natural_scroll" "left_handed"))
(define timeout-ms 3000)

(define (eval-command key value)
  (format #f "hl.config({ input = { ~a = ~a } })" key
          (cond ((boolean? value) (if value "true" "false"))
                ((string? value) (scm->json-string value))
                (else (number->string (exact->inexact value))))))

;; The value in `hyprctl -j getoption` output for KEY, or #f when malformed.
;; Booleans come back boxed so that #f stays distinct from a failed read.
(define (option-value key output)
  (let ((parsed (false-if-exception (json-string->scm output))))
    (and (pair? parsed)
         (cond ((equal? key "accel_profile")
                (let ((value (assoc-ref parsed "str")))
                  (and (string? value) (list value))))
               ((equal? key "sensitivity")
                (let ((value (assoc-ref parsed "float")))
                  (and (real? value) (list value))))
               (else
                (let ((entry (assoc "bool" parsed)))
                  (cond ((and entry (boolean? (cdr entry))) (list (cdr entry)))
                        ((assoc-ref parsed "int")
                         => (lambda (number) (list (not (eqv? number 0)))))
                        (else #f))))))))

(define (accepted? actual key value)
  (let ((got (assoc-ref actual key)))
    (if (equal? key "sensitivity")
        (and (real? got) (< (abs (- got value)) 0.001))
        (equal? got value))))

(define-record-type <page>
  (%make-page context actual ready? error job)
  page?
  (context context)
  (actual actual set-actual!)
  (ready? ready? set-ready!)
  (error page-error set-error!)
  (job job set-job!))

(define (make-page context) (%make-page context '() #f #f #f))

(define (run! model argv next)
  (let ((handle (false-if-exception
                 (context-run (context model) argv #:timeout-ms timeout-ms))))
    (if handle
        (set-job! model (cons handle next))
        (next #f ""))))

;; PATCH is the (KEY . VALUE) just written, checked against what Hyprland reports.
(define (read! model remaining found patch write-failed?)
  (match remaining
    (()
     (set-actual! model found)
     (set-ready! model #t)
     (when patch
       (cond ((not (accepted? found (car patch) (cdr patch)))
              (set-error! model "The compositor did not accept the mouse settings."))
             ((not write-failed?)
              (unless (context-set! (context model) (list "mouse" (car patch)) (cdr patch))
                (set-error! model "Could not save mouse settings."))))))
    ((key . rest)
     (run! model (list "hyprctl" "-j" "getoption" (string-append "input:" key))
           (lambda (ok? output)
             (let ((value (and ok? (option-value key output))))
               (cond (value
                      (read! model rest (acons key (car value) found) patch write-failed?))
                     (else
                      (set-ready! model #f)
                      (set-error! model "Could not read mouse settings.")))))))))

(define (refresh! model)
  (unless (job model)
    (set-error! model #f)
    (read! model keys '() #f #f)))

(define (set-value! model key value)
  (when (and (ready? model) (not (job model)))
    (set-error! model #f)
    (run! model (list "hyprctl" "eval" (eval-command key value))
          (lambda (ok? _output)
            (unless ok? (set-error! model "Could not apply mouse settings."))
            (read! model keys '() (cons key value) (not ok?))))))

(define (value model key default)
  (let ((entry (assoc key (actual model))))
    (if entry (cdr entry) default)))

(define (sensitivity model)
  (inexact->exact (round (* 100 (value model "sensitivity" 0)))))

(define (acceleration? model)
  (equal? (value model "accel_profile" "") "adaptive"))

(define (page-nodes model)
  (let ((enabled? (and (ready? model) (not (job model))))
        (percent (sensitivity model)))
    (kit-column
     "mouse" `((width . ,(kit-width)) (gap . 2) (shrink . 0))
     (kit-section "mouse-pointer" "Mouse & trackball" #:first? #t)
     (kit-toggle "mouse-acceleration" "Pointer acceleration" (acceleration? model)
                 #:subtext "Adaptive speed for trackballs; turn off for consistent gaming movement"
                 #:enabled? enabled?)
     (kit-stepper "mouse-sensitivity" "Sensitivity" percent #:subtext "Pointer speed"
                  #:from (if enabled? -100 percent) #:to (if enabled? 100 percent) #:step 5)
     (kit-toggle "mouse-natural" "Natural scrolling" (value model "natural_scroll" #f)
                 #:enabled? enabled?)
     (kit-toggle "mouse-left" "Left-handed buttons" (value model "left_handed" #f)
                 #:subtext "Swap the primary and secondary mouse buttons" #:enabled? enabled?)
     (and (page-error model)
          (kit-note "mouse-error" (page-error model) #:color (kit-color "error")))
     (kit-nav "mouse-refresh" "refresh" "Refresh mouse settings"))))

(define (page-show! model _send!) (refresh! model))

(define (page-activate! model key _send!)
  (cond
   ((equal? key "mouse-acceleration")
    (set-value! model "accel_profile" (if (acceleration? model) "flat" "adaptive"))
    #t)
   ((equal? key "mouse-natural")
    (set-value! model "natural_scroll" (not (value model "natural_scroll" #f)))
    #t)
   ((equal? key "mouse-left")
    (set-value! model "left_handed" (not (value model "left_handed" #f)))
    #t)
   ((equal? key "mouse-refresh") (refresh! model) #t)
   ((kit-stepper-direction "mouse-sensitivity" key)
    => (lambda (direction)
         (set-value! model "sensitivity"
                     (/ (kit-step (sensitivity model) direction -100 100 5) 100))
         #t))
   (else #f)))

(define (page-tick! model _now)
  (match (job model)
    ((handle . next)
     (let ((result (context-poll (context model) handle)))
       (and result
            (begin
              (set-job! model #f)
              (next (car result) (cadr result))
              #t))))
    (_ #f)))

(define (page-input! _model _message _send!) #f)
(define (page-message! _model _worker _message _send!) #f)
(define (page-worker-specs _model) '())
