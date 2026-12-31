(define-module (burl settings power)
  #:declarative? #f
  #:use-module (burl panel-view)
  #:use-module (burl settings kit)
  #:use-module (burl settings rows)
  #:use-module (hearth components)
  #:use-module (srfi srfi-9)
  #:export (page-id page-title page-icon make-page page-nodes page-activate! page-input!))

(define page-id "power")
(define page-title "Power & idle")
(define page-icon "bedtime")

(define delays
  '((0 . "Never") (60 . "1 minute") (120 . "2 minutes") (300 . "5 minutes") (600 . "10 minutes")
    (900 . "15 minutes") (1800 . "30 minutes") (3600 . "1 hour")))
(define sleep-modes
  '(("suspend" . "Suspend") ("suspendThenHibernate" . "Suspend, then hibernate")
    ("hibernate" . "Hibernate")))
(define lid-actions
  '(("sleep" . "Sleep") ("lock" . "Lock") ("screenOff" . "Turn screen off")
    ("nothing" . "Do nothing")))

(define-record-type <page>
  (make-power-page context drawing error)
  page?
  (context context)
  (drawing drawing)
  (error page-error set-error!))

(define (make-page context) (make-power-page context (make-panel-view) #f))

(define (custom-timeouts? model)
  (let ((timeouts (context-setting (context model) '("general" "idle" "timeouts") #())))
    (and (vector? timeouts) (positive? (vector-length timeouts)))))

(define (lid-present? model)
  (file-exists? (or ((context-env (context model)) "BURL_LID") "/proc/acpi/button/lid")))

(define (page-view model)
  (define custom? (custom-timeouts? model))
  (define handles-lid? (setting-value (context model) '("general" "lid" "handle") #t))
  (define (idle key default choices label detail)
    (setting-select (context model) (list "general" "idle" key) default choices label #:detail detail
                    #:enabled? (not custom?)
                    #:other (lambda (value) (and (number? value) (format #f "~a s" value)))))
  (define (lid key default label detail)
    (setting-select (context model) (list "general" "lid" key) default lid-actions label
                    #:detail detail #:enabled? handles-lid?))
  (define (toggle group key default label detail)
    (setting-toggle (context model) (list "general" group key) default label #:detail detail))
  (form
   (and custom? (form-info "Custom timeouts active" "general.idle.timeouts overrides the stages below"))
   (section "When idle" #:first? (not custom?))
   (idle "lockAfter" 300 delays "Lock screen" "Lock after no activity")
   (idle "screenOffAfter" 600 delays "Turn screen off" "Display sleeps; activity wakes it")
   (idle "sleepAfter" 0 delays "Sleep" "Put the computer to sleep")
   (idle "sleepAction" "suspend" sleep-modes "Sleep mode" "What Sleep does")
   (section "Stay awake")
   (toggle "idle" "inhibitWhenAudio" #t "While audio is playing" "Idle actions wait for playback to stop")
   (toggle "idle" "inhibitWhenCharging" #f "While charging" "Idle actions only run on battery")
   (toggle "idle" "lockBeforeSleep" #t "Lock before sleep" "Lock the screen whenever the system suspends")
   (and (lid-present? model)
        (list
         (section "Lid")
         (toggle "lid" "handle" #t "Handle lid in Burl" "Off leaves the lid to the system's own setting")
         (lid "action" "sleep" "On battery" "When the lid closes")
         (lid "actionOnPower" "sleep" "On power" "When the lid closes while charging")
         (lid "actionDocked" "nothing" "With external monitor" "When the lid closes while docked")))
   (and (page-error model) (note (page-error model) #:tone 'danger))))

(define (page-nodes model) (page-view-nodes! (drawing model) page-id (page-view model)))

(define (perform model)
  (lambda (action _message)
    (set-error! model (and (not (setting-perform! (context model) action)) "Could not save the setting."))
    #t))
(define (page-activate! model key _send!) (panel-view-event! (drawing model) key (perform model)))
(define (page-input! model message _send!) (panel-view-event! (drawing model) message (perform model)))
