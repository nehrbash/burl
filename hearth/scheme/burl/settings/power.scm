(define-module (burl settings power)
  #:declarative? #f
  #:use-module (burl settings kit)
  #:use-module (ice-9 match)
  #:use-module (srfi srfi-1)
  #:use-module (srfi srfi-9)
  #:export (page-id page-title page-icon make-page page-nodes page-activate! page-input!
            page-tick! page-message! page-worker-specs))

(define page-id "power")
(define page-title "Power & idle")
(define page-icon "bedtime")

(define delays '(0 60 120 300 600 900 1800 3600))
(define delay-labels
  '("Never" "1 minute" "2 minutes" "5 minutes" "10 minutes" "15 minutes" "30 minutes" "1 hour"))

(define lid-values '("sleep" "lock" "screenOff" "nothing"))
(define lid-labels '("Sleep" "Lock" "Turn screen off" "Do nothing"))

;; KEY PATH DEFAULT VALUES LABELS LABEL SUBTEXT
(define idle-selects
  `(("power-lock" ("general" "idle" "lockAfter") 300 ,delays ,delay-labels
     "Lock screen" "Lock after no activity")
    ("power-screen" ("general" "idle" "screenOffAfter") 600 ,delays ,delay-labels
     "Turn screen off" "Display sleeps; activity wakes it")
    ("power-sleep" ("general" "idle" "sleepAfter") 0 ,delays ,delay-labels
     "Sleep" "Put the computer to sleep")
    ("power-mode" ("general" "idle" "sleepAction") "suspend"
     ("suspend" "suspendThenHibernate" "hibernate")
     ("Suspend" "Suspend, then hibernate" "Hibernate")
     "Sleep mode" "What Sleep does")))

(define lid-selects
  `(("power-lid-battery" ("general" "lid" "action") "sleep" ,lid-values ,lid-labels
     "On battery" "When the lid closes")
    ("power-lid-power" ("general" "lid" "actionOnPower") "sleep" ,lid-values ,lid-labels
     "On power" "When the lid closes while charging")
    ("power-lid-docked" ("general" "lid" "actionDocked") "nothing" ,lid-values ,lid-labels
     "With external monitor" "When the lid closes while docked")))

;; KEY PATH DEFAULT LABEL SUBTEXT
(define toggles
  '(("power-audio" ("general" "idle" "inhibitWhenAudio") #t
     "While audio is playing" "Idle actions wait for playback to stop")
    ("power-charging" ("general" "idle" "inhibitWhenCharging") #f
     "While charging" "Idle actions only run on battery")
    ("power-lock-sleep" ("general" "idle" "lockBeforeSleep") #t
     "Lock before sleep" "Lock the screen whenever the system suspends")))

(define lid-toggle
  '("power-lid-handle" ("general" "lid" "handle") #t
    "Handle lid in Burl" "Off leaves the lid to the system's own setting"))

(define-record-type <page>
  (%make-page context open error)
  page?
  (context context)
  (open open-select set-open!)
  (error page-error set-error!))

(define (make-page context) (%make-page context #f #f))

(define (setting model path default) (context-setting (context model) path default))

(define (save! model path value)
  (set-error! model (and (not (context-set! (context model) path value))
                         "Could not save the setting.")))

(define (custom-timeouts? model)
  (let ((timeouts (setting model '("general" "idle" "timeouts") #())))
    (and (vector? timeouts) (positive? (vector-length timeouts)))))

(define (lid-present? model)
  (file-exists? (or ((context-env (context model)) "BURL_LID") "/proc/acpi/button/lid")))

(define (handles-lid? model)
  (match lid-toggle
    ((_ path default . _) (not (eq? (setting model path default) #f)))))

(define (select-enabled? model key)
  (cond ((assoc key idle-selects) (not (custom-timeouts? model)))
        ((assoc key lid-selects) (and (lid-present? model) (handles-lid? model)))
        (else #f)))

(define (select-row model select)
  (match select
    ((key path default values labels label subtext)
     (let* ((value (setting model path default))
            (index (list-index (lambda (candidate) (equal? candidate value)) values))
            (enabled? (select-enabled? model key))
            (custom (and (not index) (number? value) (format #f "~a s" value)))
            (shown (if custom (append labels (list custom)) labels))
            (open? (and enabled? (equal? (open-select model) key))))
       (kit-select key label (if open? labels shown)
                   (or index (and custom (length labels)))
                   open? #:subtext subtext #:enabled? enabled?)))))

(define (toggle-row model toggle)
  (match toggle
    ((key path default label subtext)
     (kit-toggle key label (not (eq? (setting model path default) #f)) #:subtext subtext))))

(define (page-nodes model)
  (let ((custom? (custom-timeouts? model))
        (row (lambda (select) (select-row model select)))
        (switch (lambda (toggle) (toggle-row model toggle))))
    (apply
     kit-column "power" `((width . ,(kit-width)) (gap . 2) (shrink . 0))
     (append
      (list (and custom? (kit-info "power-custom" "Custom timeouts active"
                                   "general.idle.timeouts overrides the stages below"))
            (kit-section "power-idle" "When idle" #:first? (not custom?)))
      (map row idle-selects)
      (list (kit-section "power-awake" "Stay awake"))
      (map switch toggles)
      (if (lid-present? model)
          (cons* (kit-section "power-lid" "Lid") (switch lid-toggle) (map row lid-selects))
          '())
      (list (and (page-error model)
                 (kit-note "power-error" (page-error model) #:color (kit-color "error"))))))))

(define (choose! model activated)
  (find (lambda (select)
          (match select
            ((key path _ values . _)
             (let ((index (kit-select-option key activated)))
               (and index (< index (length values)) (select-enabled? model key)
                    (begin
                      (save! model path (list-ref values index))
                      (set-open! model #f)
                      #t))))))
        (append idle-selects lid-selects)))

(define (page-activate! model key _send!)
  (cond
   ((select-enabled? model key)
    (set-open! model (and (not (equal? (open-select model) key)) key))
    #t)
   ((find (lambda (toggle) (equal? (car toggle) key))
          (if (lid-present? model) (cons lid-toggle toggles) toggles))
    => (match-lambda
         ((_ path default . _)
          (save! model path (eq? (setting model path default) #f))
          #t)))
   ((choose! model key) #t)
   (else #f)))

(define (page-input! model message _send!)
  (and (open-select model)
       (equal? (kit-field-of message "event") "keypress")
       (equal? (kit-field-of message "name") "Escape")
       (begin (set-open! model #f) #t)))
(define (page-tick! _model _now) #f)
(define (page-message! _model _worker _message _send!) #f)
(define (page-worker-specs _model) '())
