(define-module (burl panels power)
  #:declarative? #f
  #:use-module (burl panel-kit)
  #:use-module (burl popout-kit)
  #:use-module (burl system-worker)
  #:use-module (hearth ui)
  #:use-module (hearth controls)
  #:use-module (hearth theme)
  #:use-module (services)
  #:use-module (json)
  #:use-module (srfi srfi-1)
  #:use-module (srfi srfi-9)
  #:use-module (srfi srfi-13)
  #:export (make-power-ui power-ui-update! power-ui-battery! power-ui-activate! power-ui-nodes))

(define (field value key) (and (list? value) (ui-field value key)))

(define profile-labels
  '(("power-saver" . "Power saver") ("balanced" . "Balanced") ("performance" . "Performance")))

(define-record-type <power-ui>
  (%make-power-ui power battery status pending error sequence)
  power-ui?
  (power power-info set-power!)
  (battery battery set-battery!)
  (status status set-status!)
  (pending pending set-pending!)
  (error action-error set-action-error!)
  (sequence sequence set-sequence!))

(define (make-power-ui) (%make-power-ui #f #f "Loading power profiles…" #f #f 0))

(define (current-profile model)
  (let ((profile (field (power-info model) "profile"))) (and (string? profile) profile)))

(define (advertised model)
  (let ((profiles (field (power-info model) "profiles")))
    (if (vector? profiles) (vector->list profiles) '())))

(define (power-ui-update! model message)
  (let ((type (field message "type")))
    (cond
      ((equal? type "result")
       (and (equal? (field message "request_id") (pending model))
            (begin
              (set-pending! model #f)
              (set-action-error! model
                                 (and (not (equal? (field message "status") "applied"))
                                      (let ((text (field message "error")))
                                        (if (string? text) text "Profile change failed"))))
              #t)))
      ((equal? type "unavailable")
       (set-power! model #f)
       (set-pending! model #f)
       (set-status! model "Power profile service unavailable")
       #t)
      (else
       (let ((power (field (field message "state") "power")))
         (and power
              (not (equal? power (power-info model)))
              (begin
                (set-power! model power)
                (set-status! model (if (null? (advertised model))
                                       "Power profiles unavailable"
                                       #f))
                #t)))))))

;; ENVELOPE is the upower service envelope.
(define (power-ui-battery! model envelope)
  (let ((state (and (equal? (field envelope "status") "available") (field envelope "state"))))
    (and (not (equal? state (battery model)))
         (begin (set-battery! model state) #t))))

(define (duration-text seconds)
  (let ((minutes (quotient seconds 60)))
    (if (>= minutes 60)
        (format #f "~ah ~am" (quotient minutes 60) (modulo minutes 60))
        (format #f "~am" minutes))))

(define (battery-lines model)
  (let ((device (field (battery model) "display")))
    (cond
      ((not (battery model)) '("Battery details unavailable"))
      ((or (not device) (equal? (field device "presence") "absent")) '("No battery detected"))
      (else
       (let* ((charge (field device "charge"))
              (discharging? (eq? #t (field (battery model) "on_battery")))
              (seconds (field device (if discharging? "time_to_empty_seconds" "time_to_full_seconds"))))
         (list
          (cond ((equal? (field charge "kind") "percentage")
                 (format #f "Remaining: ~a%" (inexact->exact (round (field charge "value")))))
                ((equal? (field charge "kind") "coarse")
                 (string-append "Remaining: " (string-titlecase (field charge "level"))))
                (else "Charge unknown"))
          (string-append
           (if discharging? "Time remaining: " "Time until charged: ")
           (cond ((and (integer? seconds) (> seconds 0)) (duration-text seconds))
                 ((or discharging? (equal? (field device "state") "charging")) "Calculating…")
                 (else "Fully charged!")))))))))

(define (power-ui-activate! model key send)
  (let ((profile (find (lambda (name) (equal? key (string-append "power-profile-" name)))
                       (map car profile-labels))))
    (and profile
         (not (pending model))
         (member profile (advertised model))
         (not (equal? profile (current-profile model)))
         (let ((id (string-append "power-" (number->string (+ 1 (sequence model))))))
           (send (system-action-line id `((action . "set_profile") (profile . ,profile))))
           (set-sequence! model (+ 1 (sequence model)))
           (set-pending! model id)
           (set-action-error! model #f)
           #t))))

(define profile-icons
  '(("power-saver" . "energy_savings_leaf") ("balanced" . "balance") ("performance" . "rocket_launch")))

(define profile-size 40)
(define profile-gap 24)

;; The filled disc behind the current profile; it slides to the next one.
(define (indicator current)
  (let ((index (list-index (lambda (entry) (equal? (car entry) current)) profile-labels)))
    (and index
         `(((key . "power-profile-indicator") (kind . "rect") (order . 0) (radius . 999)
            (color . ,(theme-color 'primary))
            (offset . ,(vector (* index (+ profile-size profile-gap)) 0))
            (transitions . ((offset . ,(if (pk-motion?) 250 0))))
            (layout . ((position . "absolute") (left . 4) (top . 4)
                       (width . ,profile-size) (height . ,profile-size))))))))

(define (power-ui-nodes model)
  (let* ((current (current-profile model))
         (degraded (let ((reason (field (power-info model) "degraded")))
                     (and (string? reason) reason)))
         (button
          (lambda (entry)
            (let ((name (car entry)))
              (pk-icon-button (string-append "power-profile-" name) (assoc-ref profile-icons name)
                              (cdr entry)
                              #:enabled? (and (not (pending model)) (member name (advertised model)) #t)
                              #:checked? (equal? name current) #:fill? #f
                              #:size profile-size #:icon-size 22)))))
    (pk-popout "power" 260
      (list
       (apply layout-column "power-battery" '((gap . 4))
              (map (lambda (line index)
                     (layout-text (format #f "power-battery-~a" index) line))
                   (battery-lines model) (iota (length (battery-lines model)))))
       (and degraded
            (layout-column "power-degraded" '((gap . 4) (padding . #(10 14 10 14)))
              (layout-fill "power-degraded-bg" (theme-color 'danger))
              (layout-text "power-degraded-title" "Performance degraded"
                           #:color (theme-color 'on-danger))
              (layout-text "power-degraded-reason" (string-append "Reason: " degraded)
                           #:color (theme-color 'on-danger) #:overflow "wrap")))
       (apply layout-row "power-profiles"
              `((justify . "between") (align . "center") (self . "center") (gap . ,profile-gap)
                (padding . 4))
              (layout-fill "power-profiles-bg" (theme-color 'surface-raised) #:radius 999)
              (indicator current)
              (map button profile-labels))
       (pk-caption "power-status"
                   (or (status model)
                       (format #f "Power profile: ~a" (or (assoc-ref profile-labels current) "Unknown")))
                   #:style '((self . "center")))
       (and (action-error model)
            (pk-caption "power-error" (action-error model) #:overflow "wrap"
                        #:color (theme-color 'danger))))
      #:gap 12)))

;;; Panel hooks for (hearth panel-host)

(export make-panel panel-nodes panel-data panel-message! panel-activate! panel-worker-specs)
(define (make-panel _name) (make-power-ui))
(define (panel-nodes model) (power-ui-nodes model))
(define (panel-data model) '((surface . "power")))
(define (panel-worker-specs _model)
  (list (system-worker-spec "system")
        (panel-worker "upower" "hearth-service" #("upower"))))
(define (panel-message! model worker message _send!)
  (cond ((equal? worker "system") (power-ui-update! model message))
        ((equal? worker "upower")
         (power-ui-battery! model
                            (hearth-service-decode
                             (scm->json-string (panel-service-envelope message "upower")))))
        (else (error "Unknown power worker" worker))))
(define (panel-activate! model key send!)
  (power-ui-activate! model key (panel-send-to send! "system")))
