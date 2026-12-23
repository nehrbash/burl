(define-module (burl settings language)
  #:declarative? #f
  #:use-module (burl settings kit)
  #:use-module (burl agenda-worker)
  #:use-module (text-editor)
  #:use-module (srfi srfi-1)
  #:use-module (srfi srfi-9)
  #:use-module (srfi srfi-13)
  #:export (page-id page-title page-icon make-page page-nodes page-activate! page-input!
            page-tick! page-message! page-worker-specs page-show! locale-name))

(define page-id "language")
(define page-title "Language & region")
(define page-icon "globe")

(define worker "settings-weather")

(define languages
  '(("en" . "English") ("de" . "Deutsch") ("es" . "Español") ("fr" . "Français")
    ("it" . "Italiano") ("ja" . "日本語") ("ko" . "한국어") ("nl" . "Nederlands")
    ("pl" . "Polski") ("pt" . "Português") ("ru" . "Русский") ("sv" . "Svenska")
    ("zh" . "中文")))

;; SEEN is the last forecast's (TIME . ERROR); WAITING is SEEN as it was when a
;; new location was saved, until the worker moves past it.
(define-record-type <language-page>
  (%make-language context editor focused? open status seen waiting sent)
  language-page?
  (context context)
  (editor editor)
  (focused? focused? set-focused!)
  (open open set-open!)
  (status status set-status!)
  (seen seen set-seen!)
  (waiting waiting set-waiting!)
  (sent sent set-sent!))

(define (locale-name env)
  (let ((value (any (lambda (name)
                      (let ((value (env name)))
                        (and value (not (string-null? value)) value)))
                    '("LC_ALL" "LC_MESSAGES" "LANG"))))
    (if value (car (string-split value #\.)) "C")))

;; Measurement and clock conventions follow the locale when nothing is set.
(define (imperial? model)
  (let ((name (locale-name (context-env (context model)))))
    (and (member name '("en_US" "en_GB" "en_LR" "my_MM")) #t)))

(define (twelve-hour? model)
  (and (member (locale-name (context-env (context model))) '("en_US" "en_AU" "en_IN" "en_PH"))
       #t))

(define (saved-location model)
  (let ((value (context-setting (context model) '("services" "weatherLocation") "")))
    (if (string? value) value "")))

(define (make-page context)
  (let ((model (%make-language context (make-text-editor) #f #f #f '(#f . #f) #f 0)))
    (editor-set-text! (editor model) (saved-location model))
    model))

(define (page-show! model _send!)
  (unless (focused? model)
    (editor-set-text! (editor model) (saved-location model))))

;; The worker the dashboard reads, which geocodes `services.weatherLocation`.
(define (page-worker-specs _model)
  (list (agenda-worker-spec worker "weather")))

(define (show-status! model next)
  (and (not (equal? next (status model)))
       (begin (set-status! model next) #t)))

(define (page-message! model from message _send!)
  (and
   (equal? from worker)
   (cond
    ((equal? (kit-field-of message "type") "unavailable")
     (set-waiting! model #f)
     (show-status! model '(#f . "Weather service unavailable")))
    ((equal? (kit-field-of message "service") "burl-agenda")
     (let* ((state (kit-field-of message "state"))
            (weather (kit-field-of state "weather"))
            (weather (and (pair? weather) weather))
            (city (and weather (kit-field-of weather "city")))
            (problem (kit-field-of state "weather_error"))
            (now (cons (and weather (kit-field-of weather "fetched_at_ms"))
                       (and (string? problem) problem))))
       (set-seen! model now)
       (unless (equal? now (waiting model))
         (set-waiting! model #f))
       (and (not (waiting model))
            (show-status! model (cond ((string? problem) (cons #f problem))
                                      ((string? city) (cons #t city))
                                      (else #f))))))
    (else #f))))

(define (flag model key default)
  (let ((value (context-setting (context model) (list "services" key) default)))
    (if (boolean? value) value default)))

;; (KEY LABEL SUBTEXT SETTING DEFAULT OPTIONS); the second option stores #t.
(define (choices model)
  `(("language-temperature" "Temperature" "Units for weather temperatures"
     "useFahrenheit" ,(imperial? model) ("°C" "°F"))
    ("language-system-temperature" "System temperatures" "Units for CPU and GPU temperatures"
     "useFahrenheitPerformance" #f ("°C" "°F"))
    ("language-clock" "Clock format" "How times are shown across the shell"
     "useTwelveHourClock" ,(twelve-hour? model) ("24-hour" "12-hour"))))

(define (refresh-weather! model send!)
  (set-sent! model (+ 1 (sent model)))
  (set-waiting! model (seen model))
  (set-status! model '(#t . "Looking up the location…"))
  (send! worker (agenda-action-line (format #f "settings-weather-~a" (sent model))
                                    '((action . "weather_refresh")))))

(define (apply-location! model send!)
  (set-focused! model #f)
  (when (context-set! (context model) '("services" "weatherLocation")
                      (string-trim-both (editor-text (editor model))))
    (refresh-weather! model send!)))

(define (page-activate! model key send!)
  (cond
   ((equal? key "language-location") (set-focused! model #t) #t)
   ((equal? key "language-apply") (apply-location! model send!) #t)
   (else
    (any (lambda (choice)
           (let ((row (car choice)))
             (cond ((equal? key row)
                    (set-open! model (and (not (equal? (open model) row)) row))
                    #t)
                   ((kit-select-option row key)
                    => (lambda (index)
                         (and (< index 2)
                              (begin
                                (set-open! model #f)
                                (when (and (context-set! (context model)
                                                         (list "services" (cadddr choice))
                                                         (= index 1))
                                           (equal? (cadddr choice) "useFahrenheit"))
                                  (refresh-weather! model send!))
                                #t))))
                   (else #f))))
         (choices model)))))

(define (page-input! model message send!)
  (let ((event (kit-field-of message "event"))
        (name (kit-field-of message "name")))
    ;; Tab moves the renderer's focus without activating the field.
    (when (and (equal? (kit-field-of message "key") "language-location")
               (member event '("text" "keypress"))
               (not (equal? name "Escape")))
      (set-focused! model #t))
    (cond ((and (equal? event "keypress") (equal? name "Escape"))
           (cond ((focused? model)
                  (set-focused! model #f)
                  (editor-set-text! (editor model) (saved-location model))
                  #t)
                 ((open model) (set-open! model #f) #t)
                 (else #f)))
          ((not (focused? model)) #f)
          ((and (equal? event "keypress") (equal? name "Return"))
           (apply-location! model send!)
           #t)
          (else (kit-editor-message! (editor model) message #:limit 128)))))

(define (page-tick! _model _now) #f)

(define (select-node model choice)
  (apply (lambda (row label subtext setting default options)
           (kit-select row label options (if (flag model setting default) 1 0)
                       (equal? (open model) row) #:subtext subtext))
         choice))

(define (page-nodes model)
  (let* ((name (locale-name (context-env (context model))))
         (language (or (assoc-ref languages (car (string-split name #\_))) name))
         (rows (map (lambda (choice) (select-node model choice)) (choices model))))
    (kit-column
     "language-page-body" `((width . ,(kit-width)) (gap . 4) (shrink . 0))
     (kit-section "language-heading" "Language" #:first? #t)
     (kit-item "language-system" "System language"
               #:subtext (format #f "System locale (~a); configured outside Burl" name)
               #:trailing (list (kit-text "language-native" language
                                          #:color (kit-color "onSurfaceVariant")))
               #:input? #f)
     (kit-section "language-weather" "Weather")
     (kit-field "language-location" (editor model) (focused? model) "City or latitude, longitude"
                #:supporting "Leave empty to detect your location from your IP address")
     (and (status model)
          (kit-note "language-status" (cdr (status model))
                    #:color (kit-color (if (car (status model)) "onSurfaceVariant" "error"))))
     (kit-button-row "language-tools"
                     (kit-button "language-apply" "Apply" #:icon "location_on" #:style 'primary))
     (kit-section "language-units" "Units")
     (car rows)
     (cadr rows)
     (kit-section "language-time" "Time & date")
     (caddr rows))))
