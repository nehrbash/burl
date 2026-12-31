(define-module (burl panels weather)
  #:declarative? #f
  #:use-module (burl agenda-worker)
  #:use-module (burl panel-kit)
  #:use-module (burl panel-view)
  #:use-module ((burl panels calendar) #:select (field-of vector-items chip))
  #:use-module (hearth view)
  #:use-module ((hearth components) #:select (panel-body caption))
  #:use-module (ice-9 match)
  #:use-module (srfi srfi-9)
  #:export (weather-icon-name temperature-text weather-clock
            make-weather-ui weather-ui-message! weather-ui-activate! weather-ui-tick!
            weather-ui-nodes))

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

(define (stat glyph size tone label value . gap)
  (row #:gap (if (pair? gap) (car gap) 8) #:align "center" #:shrink 0
    (icon glyph #:size size #:tone tone)
    (column (caption label) (text value))))

(define (detail glyph label value)
  (column #:grow 1 #:basis 0 #:height 60 #:justify "center" #:align "center"
          #:fill 'surface-raised #:radius 14
    (stat glyph 24 'primary label value 12)))

(define (day-card day index unit)
  (column #:grow 1 #:basis 0 #:align "center" #:gap 8 #:pad #(12 4 12 4)
          #:fill 'surface-raised #:radius 14
    (text (if (= index 0) "Today" (day-label (field day "date") "%a"))
          #:size 'larger #:tone 'primary)
    (caption (day-label (field day "date") "%b %-d"))
    (icon (weather-icon-name (field day "code")) #:size 36 #:tone 'accent)
    (text (temperature-text (field day "min") unit) " / "
          (temperature-text (field day "max") unit)
          #:tone 'accent)))

;; STATE is the agenda worker's state or #f.
(define (weather-view state now-ms)
  (let* ((weather (field-of state "weather"))
         (weather (and (pair? weather) weather))
         (failure (field-of state "weather_error"))
         (unit (or (field-of state "unit") "C"))
         (twelve-hour? (eq? #t (field-of state "twelve_hour")))
         (current (field-of weather "current"))
         (wind (field-of current "wind_kmh"))
         (degree (lambda (value)
                   (string-append (temperature-text value unit) unit))))
    (column #:gap 12
      (row #:align "center" #:gap 20
        (column #:gap 4 #:grow 1 #:basis 0
          (text (if weather (field weather "city") "Loading...") #:size 'extra-large)
          (caption (strftime "%A, %B %-d" (localtime (quotient now-ms 1000)))))
        (stat "wb_twilight" 32 'accent "Sunrise"
              (weather-clock (field-of weather "sunrise") twelve-hour?))
        (stat "bedtime" 32 'accent "Sunset"
              (weather-clock (field-of weather "sunset") twelve-hour?)))
      (and (string? failure)
           (row #:gap 12 #:align "center"
             (text failure #:tone 'danger #:overflow "wrap" #:grow 1 #:basis 0)
             (chip "Retry" 'retry)))
      (column #:align "center" #:pad 12 #:fill 'surface-raised #:radius 14
        (row #:gap 24 #:align "center"
          (icon (if weather (weather-icon-name (field current "code")) "cloud_alert")
                #:size 96 #:tone 'accent)
          (column
            (text (degree (field-of current "temperature"))
                  #:size 56 #:tone 'primary #:overflow "clip")
            (text (if weather (field current "description") "No weather")
                  #:size 'larger #:tone 'text-muted))))
      (row #:gap 12
        (detail "water_drop" "Humidity"
                (format #f "~a%" (if weather (round-half-up (field current "humidity")) 0)))
        (detail "thermostat" "Feels Like" (degree (field-of current "apparent")))
        (detail "air" "Wind"
                (if (and (real? wind) (not (zero? wind))) (format #f "~a km/h" wind) "--")))
      (and weather (text "7-Day Forecast" #:size 'larger))
      (and weather
           (let ((days (vector-items (field weather "days"))))
             (row #:gap 12
               (map (lambda (day index) (day-card day index unit))
                    days (iota (length days)))))))))

;;; The weather panel

(define-record-type <weather-ui>
  (%make-weather-ui client now drawing closed?)
  weather-ui?
  (client client)
  (now now set-now!)
  (drawing drawing)
  (closed? closed? set-closed!))

(define* (make-weather-ui #:optional (now-ms (panel-wall-ms)))
  (%make-weather-ui (make-agenda-client) now-ms (make-panel-view) #f))

(define (weather-ui-message! model message)
  (agenda-client-message! (client model) message))

;; #t when the date in the header has changed.
(define (weather-ui-tick! model now-ms)
  (let* ((date (lambda (ms) (strftime "%F" (localtime (quotient ms 1000)))))
         (changed? (not (string=? (date now-ms) (date (now model))))))
    (set-now! model now-ms)
    changed?))

(define (weather-ui-activate! model key send)
  (panel-view-event!
   (drawing model) key
   (lambda (action _message)
     (match action
       ('retry (and (agenda-client-request! (client model) send '((action . "weather_refresh")))
                    #t))))))

(define (weather-ui-nodes model)
  (let ((problem (agenda-client-error (client model))))
    (panel-view-nodes! (drawing model) "weather-panel"
      (panel-body 840 #:gap 12
        (and problem (text problem #:tone 'danger #:overflow "wrap"))
        (weather-view (agenda-client-state (client model)) (now model))))))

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
