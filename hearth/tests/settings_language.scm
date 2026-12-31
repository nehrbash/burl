(use-modules (settings-driver))

(define page (load-page 'language))
(define field "City or latitude, longitude")
(environment-set! "LANG" "en_US.UTF-8")
(define model (make-page page))
(define (type! text) (event! page model field `((event . "text") (text . ,text))))
(define (forecast! city at)
  ((page 'page-message!) model "settings-weather"
   `(("service" . "burl-agenda")
     ("state" . (("weather" . (("city" . ,city) ("fetched_at_ms" . ,at))) ("weather_error" . null))))
   send!))

(check (shown? page model "English") "the locale's language is named")
(check (shown? page model "°F") "units follow the locale")

(event! page model field '((event . "press")))
(type! "New")
;; Only a button gets Space as a keypress; a field gets it typed.
(type! " ")
(type! "York")
(key! page model field "Return")
(check (equal? (stored "services" "weatherLocation") "New York") "Space and Return reach a field")
(check (equal? (map car sent) '("settings-weather")) "the forecast is asked again")
(forecast! "New York" 5)
(check (shown? page model "New York") "the dashboard worker's city is shown")

(type! "x")
(key! page model field "Escape")
(check (not (shown? page model "New Yorkx")) "Escape puts the saved location back")

(press! page model "Temperature")
(press! page model "°C")
(check (eq? #f (stored "services" "useFahrenheit")) "unit is saved")
(check (= 2 (length sent)) "a new unit asks for the forecast again")

(display "Language page tests passed\n")
