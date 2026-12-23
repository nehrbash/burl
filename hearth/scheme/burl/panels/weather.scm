(define-module (burl panels weather)
  #:declarative? #f
  #:use-module (burl agenda-worker)
  #:use-module (burl panel-kit)
  #:use-module ((burl panels calendar)
                #:select (field-of vector-items icon-node pill-button card))
  #:use-module (hearth controls)
  #:use-module (hearth theme)
  #:use-module (ice-9 match)
  #:use-module (srfi srfi-1)
  #:use-module (srfi srfi-9)
  #:export (weather-icon-name temperature-text weather-clock
            make-weather-ui weather-ui-message! weather-ui-activate! weather-ui-tick!
            weather-ui-nodes weather-view-nodes))

(define (finite-number? value) (and (real? value) (finite? value)))
(define field field-of)

;;; Forecast view

(define (weather-icon-name code)
  (case code
    ((0 1) "clear_day") ((2) "partly_cloudy_day") ((3) "cloud") ((45 48) "foggy")
    ((51 53 55 56 57 61 63 65 66 67 80 81 82) "rainy")
    ((71 73 77 85) "cloudy_snowing") ((75 86) "snowing_heavy")
    ((95 96 99) "thunderstorm")
    (else "air")))

(define (round-half-up value) (inexact->exact (floor (+ value 0.5))))

;; CELSIUS in UNIT, rounded, with the degree sign and no unit letter.
(define (temperature-text celsius unit)
  (if (finite-number? celsius)
      (format #f "~a°" (round-half-up (if (equal? unit "F") (+ (/ (* celsius 9) 5) 32) celsius)))
      "--°"))

(define (weather-clock time twelve-hour?)
  (match (and (string? time) (map string->number (string-split time #\:)))
    (((? integer? hour) (? integer? minute))
     (format #f "~a:~2,'0d~a"
             (if twelve-hour? (+ 1 (modulo (- hour 1) 12)) hour)
             minute
             (cond ((not twelve-hour?) "") ((< hour 12) " AM") (else " PM"))))
    (_ "--:--")))

(define (day-label date format-string)
  (let ((ms (iso->ms date)))
    (if ms (strftime format-string (localtime (quotient ms 1000))) "")))

(define (size name) (theme-font-size name))
(define (muted) (theme-color 'text-muted))
(define (surface) (theme-color 'surface-raised))

(define (icon-or-text key name pixels color fallback)
  (or (icon-node key name pixels color)
      (layout-text key fallback #:size (size 'smaller) #:color color #:overflow "wrap")))

(define (sun-stat key icon label value)
  (layout-row key '((gap . 8) (align . "center") (shrink . 0))
    (icon-node (string-append key "-icon") icon 32 (theme-color 'accent))
    (layout-column (string-append key "-text") '()
      (layout-text (string-append key "-label") label #:size (size 'smaller) #:color (muted))
      (layout-text (string-append key "-value") value #:size (size 'normal)))))

(define (detail key icon label value)
  (card key (surface) '((grow . 1) (basis . 0) (height . 60) (justify . "center") (align . "center"))
    (layout-row (string-append key "-row") '((gap . 12) (align . "center"))
      (icon-node (string-append key "-icon") icon 24 (theme-color 'primary))
      (layout-column (string-append key "-text") '()
        (layout-text (string-append key "-label") label #:size (size 'smaller) #:color (muted))
        (layout-text (string-append key "-value") value #:size (size 'normal))))))

(define (day-card day index unit)
  (let ((key (format #f "weather-day-~a" index)))
    (card key (surface) '((grow . 1) (basis . 0) (align . "center") (gap . 8) (padding . #(12 4 12 4)))
      (layout-text (string-append key "-name")
                   (if (= index 0) "Today" (day-label (field day "date") "%a"))
                   #:size (size 'larger) #:color (theme-color 'primary))
      (layout-text (string-append key "-date") (day-label (field day "date") "%b %-d")
                   #:size (size 'smaller) #:color (muted))
      (icon-or-text (string-append key "-icon") (weather-icon-name (field day "code")) 36
                    (theme-color 'accent) (weather-description (field day "code")))
      (layout-text (string-append key "-range")
                   (string-append (temperature-text (field day "min") unit) " / "
                                  (temperature-text (field day "max") unit))
                   #:size (size 'normal) #:color (theme-color 'accent)))))

;; The tab for STATE, the agenda worker's state or #f.
(define (weather-view-nodes state now-ms)
  (let* ((weather (field-of state "weather"))
         (weather (and (pair? weather) weather))
         (failure (field-of state "weather_error"))
         (unit (or (field-of state "unit") "C"))
         (twelve-hour? (eq? #t (field-of state "twelve_hour")))
         (current (field-of weather "current"))
         (code (field-of current "code"))
         (wind (field-of current "wind_kmh"))
         (degree (lambda (value)
                   (string-append (temperature-text value unit) unit))))
    (layout-column "weather-view" '((gap . 12))
      (layout-row "weather-header" '((align . "center") (gap . 20) (padding . #(0 16 0 16)))
        (layout-column "weather-place" '((gap . 4) (grow . 1) (basis . 0))
          (layout-text "weather-city" (if weather (field weather "city") "Loading...")
                       #:size (size 'extra-large))
          (layout-text "weather-date"
                       (strftime "%A, %B %-d" (localtime (quotient now-ms 1000)))
                       #:size (size 'smaller) #:color (muted)))
        (sun-stat "weather-sunrise" "wb_twilight" "Sunrise"
                  (weather-clock (field-of weather "sunrise") twelve-hour?))
        (sun-stat "weather-sunset" "bedtime" "Sunset"
                  (weather-clock (field-of weather "sunset") twelve-hour?)))
      (and (string? failure)
           (layout-row "weather-failure" '((gap . 12) (align . "center"))
             (layout-text "weather-error" failure #:color (theme-color 'danger) #:overflow "wrap"
                          #:style '((grow . 1) (basis . 0)))
             (pill-button "weather-retry" #:label "Retry")))
      (card "weather-now" (surface) '((align . "center") (padding . 12))
        (layout-row "weather-now-row" '((gap . 24) (align . "center"))
          (icon-or-text "weather-now-icon" (if weather (weather-icon-name code) "cloud_alert") 96
                        (theme-color 'accent) "")
          (layout-column "weather-now-text" '()
            (layout-text "weather-temperature"
                         (degree (field-of current "temperature"))
                         #:size 56 #:color (theme-color 'primary) #:overflow "clip")
            (layout-text "weather-description"
                         (if weather (field current "description") "No weather")
                         #:size (size 'larger) #:color (muted)))))
      (layout-row "weather-details" '((gap . 12))
        (detail "weather-humidity" "water_drop" "Humidity"
                (format #f "~a%" (if weather (round-half-up (field current "humidity")) 0)))
        (detail "weather-feels" "thermostat" "Feels Like" (degree (field-of current "apparent")))
        (detail "weather-wind" "air" "Wind"
                (if (and (real? wind) (not (zero? wind))) (format #f "~a km/h" wind) "--")))
      (and weather
           (layout-text "weather-forecast-title" "7-Day Forecast" #:size (size 'larger)))
      (and weather
           (let ((days (vector-items (field weather "days"))))
             (apply layout-row "weather-days" '((gap . 12))
                    (map (lambda (day index) (day-card day index unit))
                         days (iota (length days)))))))))

;;; The weather panel

(define-record-type <weather-ui>
  (%make-weather-ui client now closed?)
  weather-ui?
  (client client)
  (now now set-now!)
  (closed? closed? set-closed!))

(define* (make-weather-ui #:optional (now-ms (panel-wall-ms)))
  (%make-weather-ui (make-agenda-client) now-ms #f))

(define (weather-ui-message! model message)
  (agenda-client-message! (client model) message))

;; #t when the date in the header has changed.
(define (weather-ui-tick! model now-ms)
  (let* ((date (lambda (ms) (strftime "%F" (localtime (quotient ms 1000)))))
         (changed? (not (string=? (date now-ms) (date (now model))))))
    (set-now! model now-ms)
    changed?))

(define (weather-ui-activate! model key send)
  (and (equal? key "weather-retry")
       (agenda-client-request! (client model) send '((action . "weather_refresh")))
       #t))

(define (weather-ui-nodes model)
  (list->vector
   (cons `((key . "weather-focus") (parent . "weather-panel") (kind . "rect")
           (bounds . #(0 0 1 1)) (color . ,(theme-color 'surface)) (input . #t) (autofocus . #t))
         (layout-column "weather-panel" '((width . 840) (padding . 16) (gap . 12))
           (let ((problem (agenda-client-error (client model))))
             (and problem
                  (layout-text "weather-status" problem #:color (theme-color 'danger)
                               #:overflow "wrap")))
           (weather-view-nodes (agenda-client-state (client model)) (now model))))))

;;; Panel hooks for (hearth panel-host)

;; The dashboard imports this whole module, so hooks it does not define itself
;; reach it and must ignore its model.
(export make-panel panel-nodes panel-data panel-message! panel-activate! panel-worker-specs
        panel-input! panel-input-stale? panel-tick! panel-closed?)
(define (panel-input-stale? _model _message) #t)
(define (make-panel _name) (make-weather-ui))
(define (panel-nodes model) (weather-ui-nodes model))
(define (panel-data model) '((sensitive . #t) (surface . "weather")))
(define (panel-worker-specs _model) (list (agenda-worker-spec "agenda" "weather")))
(define (panel-message! model _worker message _send!) (weather-ui-message! model message))
(define (panel-activate! model key send!)
  (weather-ui-activate! model key (panel-send-to send! "agenda")))
(define (panel-input! model message _channel _epoch _applied _sequence _send!)
  (and (weather-ui? model)
       (equal? (panel-field message "event") "keypress")
       (equal? (panel-field message "name") "Escape")
       (begin (set-closed! model #t) #t)))
(define (panel-tick! model _now) (weather-ui-tick! model (panel-wall-ms)))
(define (panel-closed? model) (and (weather-ui? model) (closed? model)))
