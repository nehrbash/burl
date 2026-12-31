(define-module (burl panels power)
  #:declarative? #f
  #:use-module (burl panel-kit)
  #:use-module (burl panel-view)
  #:use-module (burl panels power-view)
  #:use-module ((burl popout-kit) #:select (pk-motion?))
  #:use-module (burl system-worker)
  #:use-module (hearth ui)
  #:use-module (services)
  #:use-module (json)
  #:use-module (ice-9 match)
  #:use-module (srfi srfi-1)
  #:use-module (srfi srfi-9)
  #:use-module (srfi srfi-13)
  #:export (make-power-ui power-ui-update! power-ui-battery! power-ui-activate! power-ui-nodes
            power-ui-drawing))

(define (field value key) (and (list? value) (ui-field value key)))

(define-record-type <power-ui>
  (%make-power-ui power battery status pending error sequence drawing)
  power-ui?
  (power power-info set-power!)
  (battery battery set-battery!)
  (status status set-status!)
  (pending pending set-pending!)
  (error action-error set-action-error!)
  (sequence sequence set-sequence!)
  (drawing power-ui-drawing))

(define (make-power-ui) (%make-power-ui #f #f "Loading power profiles…" #f #f 0 (make-panel-view)))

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

;; ACTION is (profile NAME).
(define (power-ui-activate! model action send)
  (match action
    (('profile profile)
     (and (not (pending model))
         (member profile (advertised model))
         (not (equal? profile (current-profile model)))
         (let ((id (string-append "power-" (number->string (+ 1 (sequence model))))))
           (send (system-action-line id `((action . "set_profile") (profile . ,profile))))
           (set-sequence! model (+ 1 (sequence model)))
           (set-pending! model id)
           (set-action-error! model #f)
           #t)))
    (_ #f)))

(define (power-ui-nodes model)
  (let ((degraded (field (power-info model) "degraded")))
    (panel-view-nodes! (power-ui-drawing model) "power-panel"
      (power-view #:battery (battery-lines model)
                  #:degraded (and (string? degraded) degraded)
                  #:current (current-profile model)
                  #:available (if (pending model) '() (advertised model))
                  #:status (status model)
                  #:failure (action-error model)
                  #:motion? (pk-motion?)))))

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
  (power-ui-activate! model (panel-view-action (power-ui-drawing model) key) (panel-send-to send! "system")))
