(define-module (burl settings language)
  #:declarative? #f
  #:use-module (burl agenda-worker)
  #:use-module (burl panel-view)
  #:use-module (burl settings kit)
  #:use-module (burl settings rows)
  #:use-module (hearth components)
  #:use-module (hearth view)
  #:use-module (ice-9 match)
  #:use-module (text-editor)
  #:use-module (srfi srfi-1)
  #:use-module (srfi srfi-9)
  #:use-module (srfi srfi-13)
  #:export (page-id page-title page-icon make-page page-nodes page-activate! page-input!
            page-message! page-worker-specs page-show!))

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
  (%make-language context editor focused? status seen waiting sent drawing)
  language-page?
  (context context)
  (editor editor)
  (focused? focused? set-focused!)
  (status status set-status!)
  (seen seen set-seen!)
  (waiting waiting set-waiting!)
  (sent sent set-sent!)
  (drawing drawing))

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
  (let ((model (%make-language context (make-text-editor) #f #f '(#f . #f) #f 0 (make-panel-view))))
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

(define (location-event! model message send!)
  (let ((event (kit-field-of message "event"))
        (name (kit-field-of message "name")))
    ;; Tab moves the renderer's focus without pressing the field.
    (when (member event '("press" "text" "keypress"))
      (set-focused! model #t))
    (cond ((equal? event "press") #t)
          ((not (focused? model)) #f)
          ((and (equal? event "keypress") (equal? name "Return"))
           (apply-location! model send!)
           #t)
          (else (kit-editor-message! (editor model) message #:limit 128)))))

(define (perform model send!)
  (lambda (action message)
    (match action
      ('location (location-event! model message send!))
      ('apply (apply-location! model send!) #t)
      (('choose path . _)
       (when (and (setting-perform! (context model) action)
                  (equal? path '("services" "useFahrenheit")))
         (refresh-weather! model send!))
       #t))))

(define (page-activate! model key send!)
  (panel-view-event! (drawing model) key (perform model send!)))

(define (page-input! model message send!)
  (if (and (focused? model)
           (equal? (kit-field-of message "event") "keypress")
           (equal? (kit-field-of message "name") "Escape"))
      (begin
        (set-focused! model #f)
        (editor-set-text! (editor model) (saved-location model))
        #t)
      (panel-view-event! (drawing model) message (perform model send!))))

;; The second label stores #t.
(define (choice model key default labels label detail)
  (let ((path (list "services" key)))
    (setting-select (context model) path default (map cons '(#f #t) labels) label #:detail detail
                    #:value (setting-value (context model) path default))))

(define (page-view model)
  (let* ((name (locale-name (context-env (context model))))
         (language (or (assoc-ref languages (car (string-split name #\_))) name))
         (text-editor (editor model)))
    (form #:gap 4
     (section "Language" #:first? #t)
     (form-item "System language" #f
                #:detail (format #f "System locale (~a); configured outside Burl" name)
       (text language #:tone 'text-muted))
     (section "Weather")
     (form-field "City or latitude, longitude" (editor-text text-editor)
                 (and (focused? model) (editor-cursor text-editor)) 'location
                 #:detail "Leave empty to detect your location from your IP address")
     (and (status model)
          (note (cdr (status model)) #:tone (if (car (status model)) 'text-muted 'danger)))
     (button-row (form-button "Apply" 'apply #:tone 'primary #:glyph "location_on"))
     (section "Units")
     (choice model "useFahrenheit" (imperial? model) '("°C" "°F")
             "Temperature" "Units for weather temperatures")
     (choice model "useFahrenheitPerformance" #f '("°C" "°F")
             "System temperatures" "Units for CPU and GPU temperatures")
     (section "Time & date")
     (choice model "useTwelveHourClock" (twelve-hour? model) '("24-hour" "12-hour")
             "Clock format" "How times are shown across the shell"))))

(define (page-nodes model) (page-view-nodes! (drawing model) page-id (page-view model)))
