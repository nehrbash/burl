(define-module (burl agenda-worker)
  #:use-module (burl tasks-worker)
  #:use-module (json)
  #:use-module (rnrs bytevectors)
  #:use-module (ice-9 binary-ports)
  #:use-module (ice-9 match)
  #:use-module (ice-9 rdelim)
  #:use-module (ice-9 regex)
  #:use-module (web uri)
  #:use-module (srfi srfi-1)
  #:use-module (srfi srfi-9)
  #:use-module (srfi srfi-13)
  #:export (make-agenda-config parse-config config-location config-unit config-twelve-hour?
            iso->ms normalize-events parse-org-events parse-tasks-state parse-report
            base64-decode decode-elisp-output elisp-string elisp-base64
            validate-coordinates location-kind forecast-url geocode-url reverse-urls
            parse-forecast parse-geocode parse-ipinfo parse-nominatim parse-bigdatacloud
            weather-description action-command
            agenda-worker-spec agenda-action-line run-agenda-worker
            make-agenda-client agenda-client-message! agenda-client-request!
            agenda-client-state agenda-client-error agenda-client-pending?))

;; Worker for the `burl-agenda` service: the Emacs task snapshot with the
;; identifiers actions need, calendar events, the forecast and worklog reports.
;; Each agenda panel runs its own copy, having no hub client.

(define heartbeat-ms 5000)
(define agenda-period-ms 300000)
(define weather-period-ms 3600000)
(define weather-stale-ms 900000)
(define file-poll-ms 1000)
(define max-output 786432)
(define max-state-chars 800000)
(define max-events 100)
(define max-tasks 800)
(define max-projects 200)
(define max-report-rows 300)
(define max-line 16384)
(define max-file-bytes 4194304)
(define max-title 240)
(define max-note 16000)           ; under the renderer's 64 KiB in any script
(define org-horizon-days 7)

(define (field object key)
  (and (list? object) (let ((entry (assoc key object))) (and entry (cdr entry)))))

(define (text-or value fallback) (if (string? value) value fallback))

(define (clip text limit)
  (if (> (string-length text) limit) (substring text 0 limit) text))

(define (json-parse text)
  (catch #t (lambda () (json-string->scm text)) (lambda _ #f)))

(define (vector-items value limit)
  (if (vector? value)
      (let ((all (vector->list value)))
        (if (> (length all) limit) (take all limit) all))
      '()))

;;; Configuration

(define-record-type <agenda-config>
  (make-agenda-config location unit twelve-hour?)
  agenda-config?
  (location config-location)
  (unit config-unit)
  (twelve-hour? config-twelve-hour?))

;; TEXT is Burl's shell.json.
(define (parse-config text)
  (let ((services (field (json-parse (or text "")) "services")))
    (make-agenda-config
     (clip (string-trim-both (text-or (field services "weatherLocation") "")) 128)
     (if (eq? #t (field services "useFahrenheit")) "F" "C")
     (eq? #t (field services "useTwelveHourClock")))))

;;; Time

(define (local-epoch year month day hour minute second zone)
  (let ((tm (gmtime 0)))
    (set-tm:year tm (- year 1900))
    (set-tm:mon tm (- month 1))
    (set-tm:mday tm day)
    (set-tm:hour tm hour)
    (set-tm:min tm minute)
    (set-tm:sec tm second)
    (set-tm:isdst tm (if zone 0 -1))
    (car (if zone (mktime tm zone) (mktime tm)))))

(define iso-pattern
  (make-regexp
   "^([0-9]{4})-([0-9]{2})-([0-9]{2})(T([0-9]{2}):([0-9]{2})(:([0-9]{2}))?(\\.[0-9]+)?(Z|([+-])([0-9]{2}):?([0-9]{2}))?)?$"))

;; Epoch milliseconds for an ISO date or date-time, or #f. A value without an
;; offset, a bare date included, is local time.
(define (iso->ms text)
  (let ((found (and (string? text) (regexp-exec iso-pattern text))))
    (and found
         (let* ((part (lambda (index)
                        (let ((value (match:substring found index)))
                          (if value (string->number value) 0))))
                (suffix (match:substring found 10))
                (offset (if (and suffix (not (string=? suffix "Z")))
                            (* (if (equal? (match:substring found 11) "-") -1 1)
                               (+ (* 3600 (part 12)) (* 60 (part 13))))
                            0)))
           (catch #t
             (lambda ()
               (* 1000 (- (local-epoch (part 1) (part 2) (part 3) (part 5) (part 6) (part 8)
                                       (and suffix "UTC0"))
                          offset)))
             (lambda _ #f))))))

;;; Calendar

(define (normalize-event event)
  (let ((start (iso->ms (field event "start")))
        (all-day? (eq? #t (field event "allDay"))))
    (and start
         (let* ((end (or (iso->ms (field event "end")) start))
                (end (if all-day? (max end (+ start 86400000)) end)))
           `(("title" . ,(clip (text-or (field event "title") "") max-title))
             ("start" . ,start)
             ("end" . ,(max end start))
             ("allDay" . ,all-day?)
             ("calendar" . ,(clip (text-or (field event "calendar") "personal") 32))
             ("location" . ,(clip (text-or (field event "location") "") max-title))
             ("link" . ,(clip (text-or (field event "link") "") 1024)))))))

(define (normalize-events events)
  (let ((sorted (sort (filter-map normalize-event events)
                      (lambda (a b) (< (field a "start") (field b "start"))))))
    (list->vector (if (> (length sorted) max-events) (take sorted max-events) sorted))))

(define heading-pattern (make-regexp "^\\*+[ \t]+(.*)$"))
(define location-pattern (make-regexp "^[ \t]*:LOCATION:[ \t]*(.+)$" regexp/icase))
(define filetags-pattern (make-regexp "^#\\+FILETAGS:.*@work" regexp/icase))
(define stamp-pattern
  (make-regexp "<([0-9]{4}-[0-9]{2}-[0-9]{2})([^>]*)>"))
(define stamp-time-pattern
  (make-regexp "[ \t]([0-9]{2}:[0-9]{2})(-([0-9]{2}:[0-9]{2}))?"))
(define link-pattern
  (make-regexp
   "https://(meet\\.google\\.com|[A-Za-z0-9_.-]*zoom\\.us|teams\\.microsoft\\.com|[A-Za-z0-9_.-]*webex\\.com)/[^] \t>)]+"))

;; Events of one org calendar file dated TODAY..LAST ("YYYY-MM-DD"), in the
;; shape `sn-gcal/upcoming' returns.
(define (parse-org-events text filename today last)
  (let loop ((lines (string-split (or text "") #\newline))
             (work? (and (string-contains-ci (basename filename) "work") #t))
             (title #f) (place #f) (current #f) (found '()))
    (define (finish)
      (if current (cons current found) found))
    (if (null? lines)
        (reverse (finish))
        (let* ((line (car lines))
               (rest (cdr lines))
               (heading (regexp-exec heading-pattern line)))
          (cond
            ((and (not current) (not title) (null? found) (regexp-exec filetags-pattern line))
             (loop rest #t title place current found))
            (heading
             (loop rest work? (string-trim-both (match:substring heading 1)) #f #f (finish)))
            (current
             (let ((link (and (equal? (field current "link") "")
                              (regexp-exec link-pattern line))))
               (loop rest work? title place
                     (if link
                         (assoc-set! (map (lambda (entry) (cons (car entry) (cdr entry))) current)
                                     "link" (match:substring link 0))
                         current)
                     found)))
            ((not title) (loop rest work? title place current found))
            ((regexp-exec location-pattern line)
             => (lambda (m)
                  (loop rest work? title (string-trim-both (match:substring m 1)) current found)))
            ((regexp-exec stamp-pattern line)
             => (lambda (m)
                  (let ((date (match:substring m 1)))
                    (if (or (string<? date today) (string<? last date))
                        (loop rest work? #f #f #f found)
                        (let* ((times (regexp-exec stamp-time-pattern (match:substring m 2)))
                               (from (and times (match:substring times 1)))
                               (to (and times (or (match:substring times 3) from))))
                          (loop rest work? #f #f
                                `(("title" . ,title)
                                  ("start" . ,(if from (string-append date "T" from ":00") date))
                                  ("end" . ,(if to (string-append date "T" to ":00") ""))
                                  ("allDay" . ,(not from))
                                  ("calendar" . ,(if work? "work" "personal"))
                                  ("location" . ,(or place ""))
                                  ("link" . ""))
                                found))))))
            (else (loop rest work? title place current found)))))))

;;; Tasks

(define (short-field object key limit) (clip (text-or (field object key) "") limit))

;; TEXT is the whole snapshot file. The published `tasks` service drops the
;; identifiers, areas and projects, so they are merged back here.
(define (parse-tasks-state text)
  (let* ((document (json-parse text))
         (base (catch 'invalid-snapshot
                 (lambda () (and document (normalize-snapshot document)))
                 (lambda _ #f))))
    (and base
         (let ((tasks (map (lambda (task raw)
                             `(("id" . ,(short-field raw "id" 1024))
                               ("title" . ,(clip (field task "title") max-title))
                               ("state" . ,(field task "state"))
                               ("project" . ,(clip (field task "project") max-title))
                               ("projectKey" . ,(field task "projectKey"))
                               ("area" . ,(short-field raw "area" max-title))
                               ("areaKey" . ,(short-field raw "areaKey" 1024))
                               ("note" . ,(eq? #t (field raw "note")))
                               ("tags" . ,(list->vector
                                           (map (lambda (tag) (clip tag 32))
                                                (vector-items (field task "tags") 8))))))
                           (vector-items (field base "tasks") max-tasks)
                           (vector-items (field document "tasks") max-tasks)))
               (projects (map (lambda (project)
                                `(("key" . ,(short-field project "key" 1024))
                                  ("project" . ,(short-field project "project" max-title))))
                              (vector-items (field document "projects") max-projects))))
           `(,@(remove (lambda (entry) (equal? (car entry) "tasks")) base)
             ("tasks" . ,(list->vector tasks))
             ("projects" . ,(list->vector projects)))))))

(define (parse-report text)
  (let ((rows (field (json-parse text) "rows")))
    (and (vector? rows)
         (list->vector
          (filter-map
           (lambda (row)
             (let ((seconds (field row "seconds")))
               (and (real? seconds)
                    `(("day" . ,(short-field row "day" 16))
                      ("tag" . ,(short-field row "tag" 32))
                      ("project" . ,(short-field row "project" max-title))
                      ("title" . ,(short-field row "title" max-title))
                      ("seconds" . ,seconds)))))
           (vector-items rows max-report-rows))))))

;;; Emacs

(define base64-alphabet
  "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789+/")

;; The decoded UTF-8 text, or #f when TEXT is not base64.
(define (base64-decode text)
  (let loop ((index 0) (bits 0) (count 0) (bytes '()))
    (define (finish)
      (false-if-exception (utf8->string (u8-list->bytevector (reverse bytes)))))
    (if (= index (string-length text))
        (finish)
        (let ((char (string-ref text index)))
          (cond
            ((char=? char #\=) (finish))
            ((string-index base64-alphabet char)
             => (lambda (value)
                  (let ((bits (logior (ash bits 6) value)) (count (+ count 6)))
                    (if (>= count 8)
                        (let ((left (- count 8)))
                          (loop (+ index 1) (logand bits (- (ash 1 left) 1)) left
                                (cons (ash bits (- left)) bytes)))
                        (loop (+ index 1) bits count bytes)))))
            (else #f))))))

;; `emacsclient -e' prints a string result quoted, escaping non-ASCII bytes in
;; unibyte ones, so results travel as base64.
(define (elisp-base64 expression)
  (string-append
   "(let ((s " expression ")) (base64-encode-string"
   " (if (multibyte-string-p s) (encode-coding-string s 'utf-8) s) t))"))

(define (decode-elisp-output output)
  (let ((text (string-trim-both (or output ""))))
    (and (>= (string-length text) 2)
         (string-prefix? "\"" text)
         (string-suffix? "\"" text)
         (base64-decode (substring text 1 (- (string-length text) 1))))))

(define (elisp-string value)
  (string-append
   "\""
   (string-concatenate
    (map (lambda (char)
           (cond ((char=? char #\\) "\\\\")
                 ((char=? char #\") "\\\"")
                 ((char<? char #\space) " ")
                 (else (string char))))
         (string->list value)))
   "\""))

;;; Weather

(define (validate-coordinates text)
  (let ((parts (map string-trim-both (string-split (or text "") #\,))))
    (and (= (length parts) 2)
         (every (lambda (part) (string-match "^[+-]?([0-9]+(\\.[0-9]*)?|\\.[0-9]+)$" part))
                parts)
         (let ((latitude (string->number (car parts)))
               (longitude (string->number (cadr parts))))
           (and latitude longitude (<= (abs latitude) 90) (<= (abs longitude) 180)
                (cons (car parts) (cadr parts)))))))

;; How the configured location is resolved: `detect, `coordinates, `invalid or
;; `city.
(define (location-kind text)
  (cond ((string-null? text) 'detect)
        ((string-match "^[+-]?[0-9.]+[ \t]*," text)
         (if (validate-coordinates text) 'coordinates 'invalid))
        (else 'city)))

(define (forecast-url latitude longitude)
  (string-append
   "https://api.open-meteo.com/v1/forecast?latitude=" latitude "&longitude=" longitude
   "&hourly=weather_code,temperature_2m,precipitation_probability"
   "&daily=weather_code,temperature_2m_max,temperature_2m_min,sunrise,sunset"
   "&current=temperature_2m,relative_humidity_2m,apparent_temperature,is_day,weather_code,wind_speed_10m"
   "&timezone=auto&forecast_days=7"))

(define (geocode-url city)
  (string-append "https://geocoding-api.open-meteo.com/v1/search?name=" (uri-encode city)
                 "&count=1&language=en&format=json"))

(define (reverse-urls latitude longitude)
  (list (string-append "https://nominatim.openstreetmap.org/reverse?lat=" latitude
                       "&lon=" longitude "&format=geocodejson&accept-language=en")
        (string-append "https://api.bigdatacloud.net/data/reverse-geocode-client?latitude="
                       latitude "&longitude=" longitude "&localityLanguage=en")))

(define (nonempty value) (and (string? value) (not (string-null? value)) (clip value 128)))

(define (parse-ipinfo body)
  (let* ((document (json-parse body))
         (place (validate-coordinates (text-or (field document "loc") ""))))
    (and place (list (car place) (cdr place) (or (nonempty (field document "city")) "")))))

(define (parse-geocode body)
  (let* ((results (field (json-parse body) "results"))
         (result (and (vector? results) (positive? (vector-length results))
                      (vector-ref results 0)))
         (latitude (field result "latitude"))
         (longitude (field result "longitude")))
    (and (real? latitude) (real? longitude)
         (list (number->string (exact->inexact latitude))
               (number->string (exact->inexact longitude))
               (or (nonempty (field result "name")) "")))))

(define (parse-nominatim body)
  (let* ((features (field (json-parse body) "features"))
         (first (and (vector? features) (positive? (vector-length features))
                     (vector-ref features 0)))
         (place (field (field first "properties") "geocoding")))
    (nonempty (if (equal? (field place "type") "city") (field place "name") (field place "city")))))

(define (parse-bigdatacloud body)
  (let ((document (json-parse body)))
    (or (nonempty (field document "city")) (nonempty (field document "locality")))))

(define (weather-description code)
  (case code
    ((0 1) "Clear") ((2) "Partly cloudy") ((3) "Overcast") ((45 48) "Fog")
    ((51 53 55) "Drizzle") ((56 57) "Freezing drizzle")
    ((61 66 80) "Light rain") ((63 81) "Rain") ((65 67 82) "Heavy rain")
    ((71) "Light snow") ((73 77) "Snow") ((75) "Heavy snow")
    ((85) "Light snow showers") ((86) "Heavy snow showers")
    ((95) "Thunderstorm") ((96 99) "Thunderstorm with hail")
    (else "Unknown")))

;; NOW is the local "YYYY-MM-DDTHH:MM" that bounds the hourly forecast.
(define (parse-forecast body now)
  (let* ((document (json-parse body))
         (current (field document "current"))
         (daily (field document "daily"))
         (hourly (field document "hourly"))
         (number (lambda (object key)
                   (let ((value (field object key)))
                     (if (and (real? value) (finite? value)) value (throw 'bad-forecast)))))
         (series (lambda (object key)
                   (let ((value (field object key)))
                     (if (vector? value) value (throw 'bad-forecast)))))
         (at (lambda (values index)
               (if (< index (vector-length values))
                   (vector-ref values index)
                   (throw 'bad-forecast))))
         (clock (lambda (stamp)
                  (if (and (string? stamp) (>= (string-length stamp) 16))
                      (substring stamp 11 16)
                      (throw 'bad-forecast)))))
    (catch 'bad-forecast
      (lambda ()
        (let* ((dates (series daily "time"))
               (maxima (series daily "temperature_2m_max"))
               (minima (series daily "temperature_2m_min"))
               (codes (series daily "weather_code"))
               (days (map (lambda (index)
                            `(("date" . ,(at dates index))
                              ("max" . ,(at maxima index))
                              ("min" . ,(at minima index))
                              ("code" . ,(at codes index))))
                          (iota (min 7 (vector-length dates)))))
               (times (series hourly "time"))
               (temperatures (series hourly "temperature_2m"))
               (hour-codes (series hourly "weather_code"))
               (ahead (filter (lambda (index)
                                (let ((time (at times index)))
                                  (and (string? time) (not (string<? time now)))))
                              (iota (vector-length times))))
               (hours (map (lambda (index)
                             `(("time" . ,(clock (at times index)))
                               ("temperature" . ,(at temperatures index))
                               ("code" . ,(at hour-codes index))))
                           (if (> (length ahead) 24) (take ahead 24) ahead))))
          (unless (every (lambda (day)
                           (and (string? (field day "date")) (real? (field day "max"))
                                (real? (field day "min")) (exact-integer? (field day "code"))))
                         days)
            (throw 'bad-forecast))
          `(("current"
             . (("temperature" . ,(number current "temperature_2m"))
                ("apparent" . ,(number current "apparent_temperature"))
                ("code" . ,(number current "weather_code"))
                ("description" . ,(weather-description (number current "weather_code")))
                ("humidity" . ,(number current "relative_humidity_2m"))
                ("wind_kmh" . ,(number current "wind_speed_10m"))))
            ("sunrise" . ,(clock (at (series daily "sunrise") 0)))
            ("sunset" . ,(clock (at (series daily "sunset") 0)))
            ("days" . ,(list->vector days))
            ("hours" . ,(list->vector hours)))))
      (lambda _ #f))))

;;; Actions

(define task-states '("TODO" "DONE" "HOLD"))
(define inactive-states '("DONE" "HOLD" "DELEGATED" "CANCELLED"))
(define filters '("@work" "@personal"))

(define simple-actions
  '(("clock_out" . "(sn-tasks/clock-out)")
    ("mark_done" . "(sn-tasks/mark-done)")
    ("start_break" . "(sn-tasks/start-break)")
    ("end_break" . "(sn-tasks/end-break)")
    ("toggle_break_reminders" . "(sn-tasks/toggle-break-reminders)")))

(define (find-task state id)
  (find (lambda (task) (equal? id (field task "id")))
        (vector-items (field (field state "tasks") "tasks") max-tasks)))

(define (title-of request)
  (let ((title (field request "title")))
    (and (string? title)
         (let ((trimmed (string-trim-both title)))
           (and (<= 1 (string-length trimmed) 512) trimmed)))))

(define (target-known? state target)
  (let ((tasks (field state "tasks")))
    (or (equal? target "")
        (any (lambda (project) (equal? target (field project "key")))
             (vector-items (field tasks "projects") max-projects))
        (any (lambda (task)
               (or (equal? target (field task "projectKey"))
                   (equal? target (field task "areaKey"))))
             (vector-items (field tasks "tasks") max-tasks)))))

;; What REQUEST does given the last published STATE: (emacs EXPRESSION),
;; (clock-in EXPRESSION), (open URL), (report PERIOD), (note ID), (refresh),
;; (weather), or an error string.
(define (action-command state request)
  (define (value key) (field request key))
  (define (emacs . parts) (list 'emacs (string-concatenate parts)))
  (define action (value "action"))
  (cond
    ((assoc-ref simple-actions action) => emacs)
    ((equal? action "refresh") '(refresh))
    ((equal? action "weather_refresh") '(weather))
    ((equal? action "report")
     (let ((period (value "period")))
       (if (member period '("today" "thisweek")) (list 'report period) "Unknown report period")))
    ((equal? action "clock_in")
     (let ((task (and (string? (value "id")) (not (string-null? (value "id")))
                      (find-task state (value "id")))))
       (cond ((not task) "Task is not in the snapshot")
             ((member (field task "state") inactive-states) "Task is not active")
             (else
              (list 'clock-in
                    (string-append
                     "(if (sn-tasks/clock-in-by-id " (elisp-string (value "id"))
                     ") (progn (sn-tasks/write-state) t) (error \"Task was not found\"))"))))))
    ((member action '("set_state" "archive" "note"))
     (cond ((not (find-task state (value "id"))) "Task is not in the snapshot")
           ((equal? action "note") (list 'note (value "id")))
           ((equal? action "archive")
            (emacs "(sn-tasks/archive-by-id " (elisp-string (value "id")) ")"))
           ((member (value "state") task-states)
            (emacs "(sn-tasks/set-state-by-id " (elisp-string (value "id")) " "
                   (elisp-string (value "state")) ")"))
           (else "Unknown task state")))
    ((equal? action "set_filter")
     (if (member (value "filter") filters)
         (emacs "(sn-tasks/set-filter " (elisp-string (value "filter")) ")")
         "Unknown filter"))
    ((equal? action "add_project")
     (let ((title (title-of request)))
       (if title
           (emacs "(sn-tasks/add-project " (elisp-string title) ")")
           "Empty project title")))
    ((equal? action "add_task")
     (let ((title (title-of request)) (target (value "target")))
       (cond ((not title) "Empty task title")
             ((not (and (string? target) (target-known? state target))) "Unknown task target")
             (else (emacs "(sn-tasks/add-task " (elisp-string target) " "
                          (elisp-string title) ")")))))
    ((equal? action "join")
     (let ((link (value "link"))
           (events (field (field state "agenda") "events")))
       (if (and (string? link) (string-prefix? "https://" link)
                (any (lambda (event) (equal? link (field event "link")))
                     (vector-items events max-events)))
           (list 'open link)
           "Not a calendar link")))
    (else "Unknown action")))

;;; Panel side

(define (agenda-action-line id action)
  `((type . "action") (request_id . ,id) (request . ,action)))

;; TOPICS are what this copy observes: "tasks", "calendar" and "weather".
(define (agenda-worker-spec name . topics)
  (let* ((source (or (%search-load-path "burl/agenda-worker.scm")
                     (error "burl/agenda-worker.scm is not on the load path")))
         (root (dirname (dirname (dirname source)))))
    `((name . ,name) (program . ,(string-append root "/libexec/agenda-worker"))
      (arguments . ,(list->vector topics)))))

;; The `weather` service shape the dashboard's header reads, from the cached state.
(define (weather-headline weather unit)
  (let ((temperature (field (field weather "current") "temperature")))
    (and (real? temperature)
         `(("current"
            . (("temperature" . ,(if (equal? unit "F")
                                     (+ (/ (* temperature 9) 5) 32)
                                     temperature))
               ("description" . ,(field (field weather "current") "description"))
               ("code" . ,(field (field weather "current") "code"))))
           ("unit" . ,unit)))))

(define-record-type <agenda-client>
  (%make-agenda-client state error pending sequence)
  agenda-client?
  (state agenda-client-state set-client-state!)
  (error agenda-client-error set-client-error!)
  (pending client-pending set-client-pending!)
  (sequence client-sequence set-client-sequence!))

(define (make-agenda-client) (%make-agenda-client #f #f '() 0))

;; The worker's messages have string keys, the panel host's own have symbols.
(define (message-field message key)
  (and (list? message)
       (let ((entry (or (assoc key message) (assq (string->symbol key) message))))
         (and entry (cdr entry)))))

;; #t when MESSAGE changed what a panel would draw.
(define (agenda-client-message! client message)
  (let ((type (message-field message "type")))
    (cond
      ((equal? type "result")
       (let ((entry (assoc (message-field message "request_id") (client-pending client))))
         (and entry
              (begin
                (set-client-pending! client (delete entry (client-pending client)))
                (set-client-error!
                 client
                 (and (not (equal? (message-field message "status") "applied"))
                      (text-or (message-field message "error") "Action failed")))
                #t))))
      ((equal? type "unavailable")
       (set-client-pending! client '())
       (set-client-error! client
                          (text-or (message-field message "error") "Agenda worker stopped"))
       #t)
      (else
       (let ((state (message-field message "state")))
         (and (equal? (message-field message "service") "burl-agenda")
              (list? state)
              (not (equal? state (agenda-client-state client)))
              (begin (set-client-state! client state) #t)))))))

(define (agenda-client-pending? client name)
  (any (lambda (entry) (equal? (assq-ref (cdr entry) 'action) name)) (client-pending client)))

;; Sends ACTION, an alist with symbol keys, unless the same one is in flight.
(define (agenda-client-request! client send action)
  (and (not (any (lambda (entry) (equal? (cdr entry) action)) (client-pending client)))
       (< (length (client-pending client)) 8)
       (let* ((next (+ 1 (client-sequence client)))
              (id (string-append "agenda-" (number->string next))))
         (send (agenda-action-line id action))
         (set-client-sequence! client next)
         (set-client-pending! client (acons id action (client-pending client)))
         (set-client-error! client #f)
         id)))

;;; Children

(define (monotonic-ms) (quotient (* 1000 (get-internal-real-time)) internal-time-units-per-second))
(define (epoch-ms) (let ((t (gettimeofday))) (+ (* 1000 (car t)) (quotient (cdr t) 1000))))

(define-record-type <job>
  (make-job pid port chunks size deadline done keep?)
  job?
  (pid job-pid)
  (port job-port set-job-port!)
  (chunks job-chunks set-job-chunks!)
  (size job-size set-job-size!)
  (deadline job-deadline)
  (done job-done)
  (keep? job-keep?))

;; DONE receives the exit code, `timeout or #f for a program that did not start,
;; and the output. KEEP? jobs outlive the worker: they are user actions.
(define* (start-job argv done #:key (limit-ms 5000) (errors? #f) (keep? #f))
  (let* ((ends (pipe))
         (null (open-file "/dev/null" "r+"))
         (pid (catch 'system-error
                (lambda ()
                  (spawn (car argv) argv #:input null #:output (cdr ends)
                         #:error (if errors? (cdr ends) null)))
                (lambda _ #f))))
    (close-port (cdr ends))
    (close-port null)
    (cond (pid (setvbuf (car ends) 'block 65536)
               (make-job pid (car ends) '() 0 (+ (monotonic-ms) limit-ms) done keep?))
          (else (close-port (car ends)) (done #f "") #f))))

(define (job-output job)
  (let ((all (call-with-values open-bytevector-output-port
               (lambda (port get)
                 (for-each (lambda (chunk) (put-bytevector port chunk))
                           (reverse (job-chunks job)))
                 (get)))))
    (or (false-if-exception (utf8->string all)) "")))

(define (kill-job! job)
  (when (job-port job)
    (close-port (job-port job))
    (set-job-port! job #f))
  (false-if-exception (kill (job-pid job) SIGKILL))
  (false-if-exception (waitpid (job-pid job))))

;; #t once the job has ended and DONE has run.
(define (poll-job! job)
  (let drain ()
    (when (and (job-port job) (pair? (car (select (list (job-port job)) '() '() 0))))
      (let ((chunk (get-bytevector-some (job-port job))))
        (cond ((or (eof-object? chunk) (> (+ (job-size job) (bytevector-length chunk)) max-output))
               (close-port (job-port job))
               (set-job-port! job #f))
              (else
               (set-job-chunks! job (cons chunk (job-chunks job)))
               (set-job-size! job (+ (job-size job) (bytevector-length chunk)))
               (drain))))))
  (let ((status (and (not (job-port job)) (waitpid (job-pid job) WNOHANG))))
    (cond ((and status (positive? (car status)))
           ((job-done job) (or (status:exit-val (cdr status)) 'killed) (job-output job))
           #t)
          ((>= (monotonic-ms) (job-deadline job))
           (kill-job! job)
           ((job-done job) 'timeout "")
           #t)
          (else #f))))

;;; Files

(define (absolute-env name)
  (let ((value (getenv name)))
    (and value (string-prefix? "/" value) value)))

(define (home-path . parts)
  (apply string-append (or (getenv "HOME") "") parts))

(define (shell-config-path)
  (or (absolute-env "BURL_SHELL_CONFIG")
      (string-append (or (absolute-env "XDG_CONFIG_HOME") (home-path "/.config"))
                     "/burl/shell.json")))

(define (weather-cache-path)
  (string-append (or (absolute-env "XDG_CACHE_HOME") (home-path "/.cache"))
                 "/burl/hearth-weather.json"))

(define (file-stamp path)
  (let ((info (false-if-exception (stat path))))
    (and info (eq? 'regular (stat:type info))
         (list (stat:mtime info) (stat:mtimensec info) (stat:size info)))))

(define (read-file path)
  (let ((stamp (file-stamp path)))
    (and stamp (<= (caddr stamp) max-file-bytes)
         (false-if-exception
          (call-with-input-file path read-string #:encoding "UTF-8")))))

(define (write-file path text)
  (catch #t
    (lambda ()
      (let ((directory (dirname path))
            (temporary (format #f "~a.~a" path (getpid))))
        (unless (file-exists? directory) (mkdir directory))
        (call-with-output-file temporary
          (lambda (port) (display text port))
          #:encoding "UTF-8")
        (rename-file temporary path)))
    (lambda _ #f)))

(define (calendar-files)
  (filter (lambda (path) (not (string-null? path)))
          (string-split (or (getenv "BURL_CALENDAR_FILE") "") #\:)))

(define (org-events)
  (let* ((now (current-time))
         (date (lambda (seconds) (strftime "%Y-%m-%d" (localtime seconds)))))
    (append-map (lambda (path)
                  (parse-org-events (read-file path) path (date now)
                                    (date (+ now (* 86400 org-horizon-days)))))
                (calendar-files))))

;;; Run loop

(define (first-line text)
  (let* ((line (string-trim-both (car (string-split (string-trim text) #\newline))))
         (line (if (string-prefix? "*ERROR*: " line) (substring line 9) line)))
    (clip line 200)))

(define (run-agenda-worker . topics)
  (define (topic? name) (or (null? topics) (member name topics)))
  (let ((out (current-output-port))
        (in (current-input-port))
        (emacsclient (or (getenv "BURL_EMACSCLIENT") "emacsclient"))
        (curl (or (getenv "BURL_CURL") "curl"))
        (opener (or (getenv "BURL_OPENER") "xdg-open"))
        (jobs '())
        (pending #vu8())
        (config (parse-config (read-file (shell-config-path))))
        (tasks-stamp 'unread)
        (tasks 'null)
        (tasks-error 'null)
        (agenda 'null)
        (agenda-due 0)
        (agenda-running? #f)
        (agenda-redo? #f)
        (calendar-stamps #f)
        (weather 'null)
        (weather-error 'null)
        (weather-due 0)
        (weather-running? #f)
        (reports '())
        (note 'null)
        (files-due 0)
        (last-state #f)
        (last-emit 0))
    (define (emit! value)
      (display (scm->json-string value) out)
      (newline out)
      (force-output out))
    (define (start! argv done . options)
      (let ((job (apply start-job argv done options)))
        (when job (set! jobs (cons job jobs)))))
    (define (reply! id status error-text)
      (emit! `(("type" . "result") ("request_id" . ,id) ("status" . ,status)
               ("error" . ,(or error-text 'null)))))
    (define (emacs! expression done . options)
      (apply start! (list emacsclient "-e" expression) done options))
    (define (refresh-agenda!)
      (if agenda-running?
          (set! agenda-redo? #t)
          (set! agenda-due 0)))
    (define (observe-agenda! now)
      (when (and (not agenda-running?) (>= now agenda-due))
        (set! agenda-running? #t)
        (set! agenda-due (+ now agenda-period-ms))
        (emacs! (elisp-base64 "(sn-gcal/upcoming 168)")
                (lambda (status output)
                  (set! agenda-running? #f)
                  (let* ((text (and (eqv? status 0) (decode-elisp-output output)))
                         (events (and text (json-parse text))))
                    (set! agenda
                          (if (vector? events)
                              `(("source" . "emacs")
                                ("events" . ,(normalize-events (vector->list events))))
                              `(("source" . "org")
                                ("events" . ,(normalize-events (org-events)))))))
                  (when agenda-redo?
                    (set! agenda-redo? #f)
                    (set! agenda-due 0)))
                #:limit-ms 10000)))
    (define (read-tasks!)
      (let* ((path (task-state-file))
             (stamp (file-stamp path)))
        (unless (equal? stamp tasks-stamp)
          (let ((first? (eq? tasks-stamp 'unread)))
            (set! tasks-stamp stamp)
            (cond
              ((not stamp)
               (set! tasks 'null)
               (set! tasks-error "No task snapshot from Emacs")
               (when first? (emacs! "(sn-tasks/write-state)" (const #f))))
              (else
               (let ((parsed (parse-tasks-state (or (read-file path) ""))))
                 (set! tasks (or parsed 'null))
                 (set! tasks-error (if parsed 'null "Invalid task snapshot")))))))))
    (define (watch-files! now)
      (when (>= now files-due)
        (set! files-due (+ now file-poll-ms))
        (when (topic? "tasks") (read-tasks!))
        (let ((stamps (map file-stamp (calendar-files))))
          (when (and calendar-stamps (not (equal? stamps calendar-stamps)))
            (refresh-agenda!))
          (set! calendar-stamps stamps))))

    (define (fetch! url done)
      (start! (list curl "-fsS" "--max-time" "20" "--proto" "=https" "-A" "burl" url)
              (lambda (status output) (done (and (eqv? status 0) output)))
              #:limit-ms 25000))
    (define (weather-failed! message)
      (set! weather-running? #f)
      (set! weather-error message))
    (define (forecast! latitude longitude city)
      (fetch! (forecast-url latitude longitude)
              (lambda (body)
                (let ((forecast (and body (parse-forecast
                                           body (strftime "%Y-%m-%dT%H:%M"
                                                          (localtime (current-time)))))))
                  (if (not forecast)
                      (weather-failed! "Forecast request failed")
                      (let ((value (append `(("city" . ,city)
                                             ("fetched_at_ms" . ,(epoch-ms)))
                                           forecast)))
                        (set! weather-running? #f)
                        (set! weather value)
                        (set! weather-error 'null)
                        (write-file (weather-cache-path)
                                    (scm->json-string
                                     `(("requested" . ,(config-location config))
                                       ("weather" . ,value))))))))))
    (define (reverse-geocode! latitude longitude urls parsers)
      (if (null? urls)
          (forecast! latitude longitude "Unknown City")
          (fetch! (car urls)
                  (lambda (body)
                    (let ((city (and body ((car parsers) body))))
                      (if city
                          (forecast! latitude longitude city)
                          (reverse-geocode! latitude longitude (cdr urls) (cdr parsers))))))))
    (define (start-weather!)
      (let ((location (config-location config))
            (found (lambda (failure)
                     (lambda (place)
                       (if place
                           (apply forecast! place)
                           (weather-failed! failure))))))
        (set! weather-running? #t)
        (case (location-kind location)
          ((invalid)
           (weather-failed! "Enter latitude from -90 to 90 and longitude from -180 to 180."))
          ((coordinates)
           (let ((place (validate-coordinates location)))
             (reverse-geocode! (car place) (cdr place) (reverse-urls (car place) (cdr place))
                               (list parse-nominatim parse-bigdatacloud))))
          ((city)
           (fetch! (geocode-url location)
                   (lambda (body)
                     ((found "Location not found. Try another city or latitude, longitude.")
                      (and body (parse-geocode body))))))
          (else
           (fetch! "https://ipinfo.io/json"
                   (lambda (body)
                     ((found "Could not detect your location. Set a city or coordinates.")
                      (and body (parse-ipinfo body)))))))))
    (define (observe-weather! now)
      (when (and (not weather-running?) (>= now weather-due))
        (set! weather-due (+ now weather-period-ms))
        (set! config (parse-config (read-file (shell-config-path))))
        (start-weather!)))
    (define (load-weather-cache!)
      (let* ((document (json-parse (or (read-file (weather-cache-path)) "")))
             (value (field document "weather"))
             (at (field value "fetched_at_ms")))
        (when (and (equal? (field document "requested") (config-location config))
                   (exact-integer? at))
          (set! weather value)
          (let ((age (- (epoch-ms) at)))
            (when (< -1 age weather-stale-ms)
              (set! weather-due (+ (monotonic-ms) (- weather-period-ms age))))))))

    (define (set-report! period value)
      (set! reports (assoc-set! (map (lambda (entry) (cons (car entry) (cdr entry))) reports)
                                period value)))
    (define (report! id period)
      (let ((old (or (field (assoc-ref reports period) "rows") #())))
        (set-report! period `(("rows" . ,old) ("loading" . #t) ("error" . null)))
        (emacs! (elisp-base64 (string-append "(sn-worklog/report-json "
                                             (elisp-string period) ")"))
                (lambda (status output)
                  (let* ((text (and (eqv? status 0) (decode-elisp-output output)))
                         (rows (and text (parse-report text))))
                    (set-report! period
                                 `(("rows" . ,(or rows old)) ("loading" . #f)
                                   ("error" . ,(if rows 'null "Emacs report request failed"))))
                    (reply! id (if rows "applied" "failed")
                            (and (not rows) "Emacs report request failed"))))
                #:limit-ms 10000)))
    (define (note! id task)
      (emacs! (elisp-base64 (string-append "(sn-tasks/note-by-id " (elisp-string task) ")"))
              (lambda (status output)
                (let ((text (and (eqv? status 0) (decode-elisp-output output))))
                  (when text
                    (set! note `(("id" . ,task)
                                 ("text" . ,(if (> (string-length text) max-note)
                                                (string-append (clip text max-note) "…")
                                                text)))))
                  (reply! id (if text "applied" "failed")
                          (and (not text) "Emacs could not read the note"))))))
    (define (run-emacs! id expression clock-in?)
      (emacs! expression
              (lambda (status output)
                (refresh-agenda!)
                (set! files-due 0)
                (cond
                  ((and (eqv? status 0)
                        (or (not clock-in?) (equal? (string-trim-both output) "t")))
                   (reply! id "applied" #f))
                  ((eq? status 'timeout)
                   (reply! id "unknown"
                           "Emacs did not finish. Check Emacs for a pending prompt."))
                  ((not status) (reply! id "failed" "emacsclient is not installed"))
                  (else (reply! id "failed"
                                (let ((line (first-line output)))
                                  (if (string-null? line) "Emacs refused the action" line))))))
              #:limit-ms (if clock-in? 30000 5000)
              #:errors? #t
              #:keep? #t))
    (define (current-state)
      `(("tasks" . ,tasks)
        ("tasks_error" . ,tasks-error)
        ("agenda" . ,agenda)
        ("weather" . ,weather)
        ("weather_error" . ,weather-error)
        ("unit" . ,(config-unit config))
        ("twelve_hour" . ,(config-twelve-hour? config))
        ("reports" . ,reports)
        ("note" . ,note)))
    (define (act! id request)
      (match (action-command (current-state) request)
        ((? string? refusal) (reply! id "rejected" refusal))
        (('emacs expression) (run-emacs! id expression #f))
        (('clock-in expression) (run-emacs! id expression #t))
        (('report period) (report! id period))
        (('note task) (note! id task))
        (('refresh)
         (refresh-agenda!)
         (emacs! "(progn (setq sn-tasks--last-state-json nil) (sn-tasks/write-state))"
                 (const #f))
         (reply! id "applied" #f))
        (('weather)
         (set! weather-due 0)
         (reply! id "applied" #f))
        (('open url)
         (start! (list opener url)
                 (lambda (status _)
                   (reply! id (if (eqv? status 0) "applied" "unknown")
                           (and (not (eqv? status 0)) "Could not open the link")))
                 #:limit-ms 3600000 #:keep? #t))))
    (define (handle-line! bytes)
      (let* ((message (and=> (false-if-exception (utf8->string bytes)) json-parse))
             (id (field message "request_id")))
        (when (and (equal? (field message "type") "action")
                   (string? id) (<= 1 (string-length id) 128))
          (act! id (field message "request")))))
    ;; #f at end of input.
    (define (read-input!)
      (let ((chunk (get-bytevector-some in)))
        (and (not (eof-object? chunk))
             (let* ((size (+ (bytevector-length pending) (bytevector-length chunk)))
                    (all (make-bytevector size)))
               (bytevector-copy! pending 0 all 0 (bytevector-length pending))
               (bytevector-copy! chunk 0 all (bytevector-length pending) (bytevector-length chunk))
               (let split ((start 0) (at 0))
                 (cond ((= at size)
                        (let* ((rest (- size start))
                               (keep (if (> rest max-line) 0 rest))
                               (tail (make-bytevector keep)))
                          (bytevector-copy! all start tail 0 keep)
                          (set! pending tail)))
                       ((= (bytevector-u8-ref all at) 10)
                        (let ((line (make-bytevector (- at start))))
                          (bytevector-copy! all start line 0 (- at start))
                          (handle-line! line)
                          (split (+ at 1) (+ at 1))))
                       (else (split start (+ at 1)))))
               #t))))
    ;; The renderer and the pipe to it limit a line to 1 MiB.
    (define (fit state)
      (let ((snapshot (field state "tasks")))
        (if (or (not (list? snapshot))
                (<= (string-length (scm->json-string state)) max-state-chars))
            state
            (let* ((all (vector->list (field snapshot "tasks")))
                   (less (list->vector (take all (quotient (length all) 2)))))
              (fit (map (lambda (entry)
                          (if (equal? (car entry) "tasks")
                              (cons "tasks"
                                    (map (lambda (inner)
                                           (if (equal? (car inner) "tasks")
                                               (cons "tasks" less)
                                               inner))
                                         snapshot))
                              entry))
                        state))))))
    (setvbuf out 'line)
    (set-port-encoding! out "UTF-8")
    (setvbuf in 'block 65536)
    (sigaction SIGPIPE SIG_DFL)
    (load-weather-cache!)
    (let loop ()
      (let ((now (monotonic-ms)))
        (watch-files! now)
        (when (topic? "calendar") (observe-agenda! now))
        (when (topic? "weather") (observe-weather! now))
        ;; A callback may start jobs, so the list is detached while polling.
        (let ((polling jobs))
          (set! jobs '())
          (let ((remaining (remove poll-job! polling)))
            (set! jobs (append remaining jobs))))
        (let ((current (current-state)))
          (when (or (not (equal? current last-state)) (>= (- now last-emit) heartbeat-ms))
            (set! last-state current)
            (set! last-emit now)
            (emit! `(("version" . 1) ("service" . "burl-agenda") ("status" . "available")
                     ("observed_at_ms" . ,(epoch-ms)) ("state" . ,(fit current))
                     ("error" . null)))
            (let ((headline (and (equal? topics '("weather"))
                                 (weather-headline weather (config-unit config)))))
              (when headline
                (emit! `(("version" . 1) ("service" . "weather") ("status" . "available")
                         ("observed_at_ms" . ,(epoch-ms)) ("state" . ,headline)
                         ("error" . null)))))))
        (let ((ready (car (select (cons in (filter-map job-port jobs)) '() '()
                                  0 (if (null? jobs) 250000 50000)))))
          (if (or (not (memq in ready)) (read-input!))
              (loop)
              (for-each kill-job! (remove job-keep? jobs))))))))
