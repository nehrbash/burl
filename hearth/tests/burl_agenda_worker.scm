(setenv "TZ" "UTC0")
(use-modules (burl agenda-worker) (json) (ice-9 popen) (ice-9 rdelim) (ice-9 ftw)
             (rnrs bytevectors) (srfi srfi-1) (srfi srfi-13))
(define (check value message) (unless value (error message)))
(define (field object key) (and (list? object) (assoc-ref object key)))
(define (wire value) (json-string->scm (scm->json-string value)))

;;; Pure parts

(let ((config (parse-config "{\"services\":{\"weatherLocation\":\" 1.5,2 \",\"useFahrenheit\":true}}")))
  (check (equal? '("1.5,2" "F" #f)
                 (list (config-location config) (config-unit config) (config-twelve-hour? config)))
         "config"))
(check (equal? "C" (config-unit (parse-config "not json"))) "config default")

(check (= 0 (iso->ms "1970-01-01T01:00:00+01:00")) "offset")
(check (= 86400000 (iso->ms "1970-01-02")) "date only is local midnight")
(check (not (iso->ms "tomorrow")) "not a date")

(let ((events (normalize-events
               (vector->list
                (wire #((("title" . "b") ("start" . "1970-01-03T00:00:00Z") ("link" . null))
                        (("title" . "a") ("start" . "1970-01-02") ("allDay" . #t))
                        (("title" . "bad") ("start" . "x"))))))))
  (check (equal? '("a" "b") (map (lambda (e) (field e "title")) (vector->list events))) "sorted")
  (check (= 172800000 (field (vector-ref events 0) "end")) "all day lasts a day"))

(let ((events (parse-org-events
               (string-append "#+FILETAGS: :@work:\n"
                              "* Old\n<2026-12-01 Tue 09:00>\n"
                              "* Sync\n:PROPERTIES:\n:LOCATION: Room, 2\n:END:\n"
                              "<2026-12-22 Tue 10:00-10:30>\n"
                              "see https://example.com/x and https://meet.google.com/abc-def>\n"
                              "* Trip\n<2026-12-23 Wed>\n")
               "/x/cal.org" "2026-12-22" "2026-12-29")))
  (check (equal? '("Sync" "Trip") (map (lambda (e) (field e "title")) events)) "horizon")
  (let ((sync (first events)))
    (check (equal? '("2026-12-22T10:00:00" "2026-12-22T10:30:00" "work" "Room, 2"
                     "https://meet.google.com/abc-def")
                   (map (lambda (key) (field sync key)) '("start" "end" "calendar" "location" "link")))
           "org event"))
  (check (field (second events) "allDay") "all day org event"))

(check (equal? "héllo" (base64-decode "aMOpbGxv")) "base64")
(check (not (base64-decode "*")) "not base64")
(check (equal? "hi" (decode-elisp-output "\"aGk=\"\n")) "emacs string")
(check (not (decode-elisp-output "*ERROR*: nope")) "emacs error")
(check (equal? "\"a\\\"b\\\\c d\"" (elisp-string "a\"b\\c\nd")) "elisp escaping")

(check (equal? '(detect coordinates invalid city)
               (map location-kind '("" "51.5, -0.1" "200,0" "Springfield")))
       "location kinds")
(check (string-contains (geocode-url "New York&x=1") "name=New%20York%26x%3D1&") "city is encoded")

(define forecast-body
  (scm->json-string
   `(("current" . (("temperature_2m" . 7.4) ("apparent_temperature" . 4.9) ("weather_code" . 61)
                   ("relative_humidity_2m" . 88) ("wind_speed_10m" . 14.2)))
     ("daily" . (("time" . #("2026-12-22" "2026-12-23"))
                 ("temperature_2m_max" . #(8 9)) ("temperature_2m_min" . #(1 2))
                 ("weather_code" . #(3 0)) ("sunrise" . #("2026-12-22T07:10"))
                 ("sunset" . #("2026-12-22T16:45"))))
     ("hourly" . (("time" . #("2026-12-22T08:00" "2026-12-22T10:00"))
                  ("temperature_2m" . #(1 2)) ("weather_code" . #(0 1)))))))
(let ((forecast (parse-forecast forecast-body "2026-12-22T09:00")))
  (check (equal? "Light rain" (field (field forecast "current") "description")) "description")
  (check (= 2 (vector-length (field forecast "days"))) "days")
  (check (equal? "07:10" (field forecast "sunrise")) "sunrise")
  (check (equal? '("10:00") (map (lambda (h) (field h "time"))
                                 (vector->list (field forecast "hours"))))
         "only the hours ahead"))
(check (not (parse-forecast "{\"error\":true}" "")) "refused forecast")
(check (equal? '("1.0" "2.0" "Town")
               (parse-geocode "{\"results\":[{\"latitude\":1,\"longitude\":2,\"name\":\"Town\"}]}"))
       "geocode")
(check (not (parse-ipinfo "{\"loc\":\"999,0\"}")) "bad detected location")

(define (snapshot)
  `(("generated_at" . 1) ("filter" . "@work")
    ("pomodoro" . (("enabled" . #f) ("on-break" . #f) ("clocked-in" . #f) ("percent" . 0)
                   ("time" . "00:00") ("remaining-seconds" . 0) ("total-seconds" . 0)
                   ("task" . "No Active Task") ("summary" . "")
                   ("keystrokes" . 0) ("keystrokes-target" . 0)))
    ("prefs" . (("pomodoro-on-clock-in" . #t) ("clock-in-reminders" . #t)))
    ("counts" . (("total" . 2) ("visible" . 2)))
    ("projects" . #((("key" . "/p.org") ("project" . "p"))))
    ("tasks" . ,(list->vector
                 (map (lambda (id state)
                        `(("id" . ,id) ("title" . "t") ("state" . ,state) ("project" . "p")
                          ("projectKey" . "/p.org") ("area" . "") ("areaKey" . "") ("tags" . #())))
                      '("open\"id" "done") '("TODO" "DONE"))))))
(define tasks (parse-tasks-state (scm->json-string (snapshot))))
(check (equal? "open\"id" (field (vector-ref (field tasks "tasks") 0) "id")) "ids survive")
(check (not (parse-tasks-state "{}")) "invalid snapshot")

(define state
  `(("tasks" . ,tasks)
    ("agenda" . (("events" . #((("link" . "https://meet.google.com/a"))))))))
(define (command . request) (action-command state request))
(check (string-contains (cadr (command '("action" . "clock_in") '("id" . "open\"id")))
                        "(sn-tasks/clock-in-by-id \"open\\\"id\")")
       "clock in is escaped")
(check (string? (command '("action" . "clock_in") '("id" . "done"))) "finished task")
(check (string? (command '("action" . "clock_in") '("id" . "other"))) "unknown task")
(check (string? (command '("action" . "set_state") '("id" . "done") '("state" . "X") )) "state")
(check (string? (command '("action" . "set_filter") '("filter" . "\")(kill-emacs)"))) "filter")
(check (string? (command '("action" . "add_task") '("target" . "/etc/passwd") '("title" . "x")))
       "unknown target")
(check (pair? (command '("action" . "add_task") '("target" . "/p.org") '("title" . "x"))) "add")
(check (string? (command '("action" . "add_project") '("title" . "   "))) "empty title")
(check (string? (command '("action" . "report") '("period" . "all"))) "period")
(check (equal? '(open "https://meet.google.com/a")
               (command '("action" . "join") '("link" . "https://meet.google.com/a")))
       "join")
(check (string? (command '("action" . "join") '("link" . "https://evil.example/")))
       "only calendar links open")

;;; The worker process, against stand-ins for Emacs and curl

(define root (mkdtemp (string-copy "/tmp/agenda-worker-XXXXXX")))
(define (file name) (string-append root "/" name))
(define (script name body)
  (call-with-output-file (file name)
    (lambda (port) (display (string-append "#!/bin/sh\n" body) port)))
  (chmod (file name) #o700)
  (file name))

(mkdir (file "cache"))
(call-with-output-file (file "cache/sn-tasks-state.json")
  (lambda (port) (display (scm->json-string (snapshot)) port)))
(call-with-output-file (file "shell.json")
  (lambda (port) (display "{\"services\":{\"weatherLocation\":\"Town\",\"useFahrenheit\":true}}" port)))
(call-with-output-file (file "forecast.json") (lambda (port) (display forecast-body port)))

;; base64 of [{"title":"Call","start":"2026-12-22T10:00:00Z"}]
(setenv "BURL_EMACSCLIENT"
        (script "emacsclient"
                (string-append
                 "printf '%s\\n' \"$2\" >> " (file "calls") "\n"
                 "case \"$2\" in\n"
                 "  *sn-gcal/upcoming*) printf '\"%s\"\\n' \"$(printf '%s'"
                 " '[{\"title\":\"Call\",\"start\":\"2026-12-22T10:00:00Z\"}]' | base64 -w0)\" ;;\n"
                 "  *clock-in-by-id*) echo t ;;\n"
                 "  *clock-out*) echo '*ERROR*: No active clock' >&2; exit 1 ;;\n"
                 "esac\n")))
(setenv "BURL_CURL"
        (script "curl"
                (string-append
                 "for url; do :; done\n"
                 "case \"$url\" in\n"
                 "  *geocoding*) echo '{\"results\":[{\"latitude\":1,\"longitude\":2,\"name\":\"Town\"}]}' ;;\n"
                 "  *) cat " (file "forecast.json") " ;;\n"
                 "esac\n")))
(setenv "BURL_SHELL_CONFIG" (file "shell.json"))
(setenv "XDG_CACHE_HOME" (file "cache"))
(setenv "BURL_CALENDAR_FILE" "")

(define libexec
  (string-append (dirname (dirname (canonicalize-path (car (command-line))))) "/libexec/agenda-worker"))
(setenv "GUILE_LOAD_PATH" (string-join %load-path ":"))

(define (start . topics)
  (apply (@@ (ice-9 popen) open-process) OPEN_BOTH libexec topics))

(define (with-worker topics proc)
  (call-with-values (lambda () (apply start topics))
    (lambda (input output pid)
      (set-port-encoding! input "UTF-8")
      (dynamic-wind
        (lambda () #t)
        (lambda ()
          (define deadline (+ (current-time) 30))
          ;; The first message satisfying WANTED?.
          (define (await wanted?)
            (let loop ()
              (check (< (current-time) deadline) "worker timed out")
              (if (or (char-ready? input) (pair? (car (select (list input) '() '() 1))))
                  (let ((line (read-line input)))
                    (check (not (eof-object? line)) "worker stopped")
                    (let ((message (json-string->scm line)))
                      (if (wanted? message) message (loop))))
                  (loop))))
          (define (send id . request)
            (display (scm->json-string (agenda-action-line id request)) output)
            (newline output)
            (force-output output))
          (proc await send))
        (lambda ()
          (close-port output)
          (close-port input)
          (waitpid pid))))))

(define (result id)
  (lambda (message) (equal? id (field message "request_id"))))

(with-worker '("tasks" "calendar")
  (lambda (await send)
    (let ((state (field (await (lambda (m)
                                 (let ((state (field m "state")))
                                   (and (list? (field state "agenda"))
                                        (list? (field state "tasks"))))))
                        "state")))
      (check (equal? "emacs" (field (field state "agenda") "source")) "agenda source")
      (check (eq? 'null (field state "weather")) "weather fetched without being asked"))
    (send "1" '("action" . "clock_in") '("id" . "open\"id"))
    (check (equal? "applied" (field (await (result "1")) "status")) "clock in")
    (send "2" '("action" . "clock_out"))
    (let ((reply (await (result "2"))))
      (check (equal? '("failed" "No active clock")
                     (list (field reply "status") (field reply "error")))
             "failure carries the Emacs message"))
    (send "3" '("action" . "clock_in") '("id" . "done"))
    (check (equal? "rejected" (field (await (result "3")) "status")) "rejected")))

(with-worker '("weather")
  (lambda (await send)
    (let* ((message (await (lambda (m) (equal? "weather" (field m "service")))))
           (state (field message "state")))
      (check (equal? "F" (field state "unit")) "headline unit")
      (check (< 45 (field (field state "current") "temperature") 46) "headline temperature"))))
(check (file-exists? (file "cache/burl/hearth-weather.json")) "forecast is not cached")

(for-each (lambda (name) (false-if-exception (delete-file (file name))))
          '("cache/burl/hearth-weather.json" "cache/sn-tasks-state.json" "emacsclient" "curl"
            "calls" "shell.json" "forecast.json"))
(for-each (lambda (name) (false-if-exception (rmdir (file name)))) '("cache/burl" "cache"))
(rmdir root)
(display "Agenda worker tests passed\n")
