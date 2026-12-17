(use-modules (burl bar) (hearth ui) (srfi srfi-1) (srfi srfi-13) (json) (ice-9 match))
(define (check value message) (unless value (error message)))
(define (field node key) (assoc-ref node key))
(define (node nodes key) (find (lambda (n) (equal? key (field n "key"))) (vector->list nodes)))
(define (node* nodes key) (find (lambda (n) (equal? key (assq-ref n 'key))) (vector->list nodes)))
(define (get n key) (or (assq-ref n key) (assoc-ref n (symbol->string key))))
(define (keys nodes) (map (lambda (n) (get n 'key)) (vector->list nodes)))
(define (has-prefix nodes prefix) (filter (lambda (k) (string-prefix? prefix k)) (keys nodes)))

(define now 1800000000000)
(define (envelope service state)
  `(("version" . 1) ("service" . ,service) ("status" . "available") ("observed_at_ms" . ,now)
    ("state" . ,state) ("error" . null)))
(define (monitor name focused active special)
  `(("name" . ,name) ("focused" . ,focused) ("active_workspace" . ,active) ("special_workspace" . ,special)))
(define (workspace id name monitor windows)
  `(("id" . ,id) ("name" . ,name) ("monitor" . ,monitor) ("windows" . ,windows)))
(define hypr
  (envelope "hyprland"
            `(("instance" . "x")
              ("monitors" . ,(vector (monitor "DP-1" #t 12 -98) (monitor "DP-2" #f 4 'null)))
              ("workspaces" . ,(vector (workspace 4 "4" "DP-2" 1) (workspace 12 "writing" "DP-1" 2)
                                       (workspace -98 "special:mini" "DP-1" 1))))))
(define sink
  `(("kind" . "sink") ("ready" . #t) ("name" . "s") ("mute" . #f)
    ("channel_volumes_linear" . #(0.125 0.125))))
(define audio (envelope "audio" `(("defaults" . (("sink" . "s"))) ("nodes" . ,(vector sink)))))
(define (services . extra) (cons (cons "hyprland" hypr) extra))

(define (build width height services)
  (bar-nodes #:monitor "DP-1" #:width width #:height height #:services services
             #:active (cons "Editor - Draft" "editor") #:clock (cons "Thu 3" "12:34") #:now-ms now))

;; Slots
(let ((ids (workspace-ids (field hypr "state") "DP-1" 7)))
  (check (equal? ids '(1 2 3 4 5 6 7 -98 12)) "excess active and special workspaces stay visible"))
(check (equal? '(1 2 3 4 5 6 7) (workspace-ids '(("monitors" . #()) ("workspaces" . #())) "DP-1" 7))
       "an empty compositor shows the fixed slots")

(define scene (build 60 1440 (services)))
(check (vector? scene) "the scene is a node vector")
(check (= (length (keys scene)) (length (delete-duplicates (keys scene)))) "node keys are unique")
(for-each (lambda (n) (check (<= (string-length (get n 'key)) 128) "keys fit the wire limit")) (vector->list scene))
(check (= 9 (length (filter (lambda (k) (string-suffix? ":hit" k)) (keys scene)))) "nine slots take input")
(check (get (node* scene "ws:12:eye") 'kind) "the focused active workspace shows the eye")
(check (not (node* scene "ws:4:eye")) "another monitor's active workspace has no eye")
(check (node* scene "ws:4:other") "a workspace shown elsewhere is marked")
(check (node* scene "ws:12:count") "an occupied workspace shows its window count")
(check (not (node* scene "ws:1:count")) "an empty workspace shows no count")
(check (equal? "M" (get (node* scene "ws:-98:letter") 'text)) "a special workspace is labelled by its first letter")
(check (equal? "woodland/BranchCradle-selected.png"
               (assq-ref (get (node* scene "ws:12:cradle") 'image) 'asset))
       "the active cradle uses the selected art")
(let ((deck (get (node* scene "ws:3:deck") 'source)))
  (check (= (vector-ref deck 0) (* 2 323)) "slot 3 crops the third deck column")
  (check (= (vector-ref deck 1) 0) "slot 3 crops the first deck row"))
(check (= (vector-ref (get (node* scene "ws:6:deck") 'source) 1) 485) "slot 6 crops the second deck row")
(check (= (vector-ref (get (node* scene "bar-companions") 'source) 3) 480) "the companion crop is fixed")

;; Slot rectangles stay above the controls and apart from each other, at common heights.
(for-each
 (lambda (height)
   (let* ((s (build 60 height (services)))
          (controls-top (- height 328))
          (hits (map (lambda (k) (get (node* s k) 'bounds))
                     (filter (lambda (k) (string-suffix? ":hit" k)) (keys s)))))
     (check (every (lambda (b) (<= (+ (vector-ref b 1) (vector-ref b 3)) controls-top)) hits)
            "slots end above the controls")
     (check (every (lambda (a b) (< (+ (vector-ref a 1) (vector-ref a 3)) (vector-ref b 1)))
                   hits (cdr hits))
            "slots do not overlap")))
 '(720 1080 2160))

;; Controls
(check (equal? '(apps windows network audio media bluetooth notifications tray display capture battery tasks)
               (map car control-specs))
       "the controls keep their order")
(check (= 12 (length (filter (lambda (k) (string-prefix? "ctl:" k)) (filter (lambda (k) (not (string-contains k ":" 4))) (keys scene)))))
       "twelve controls take input")
(check (equal? "dashboard" (control-panel 'battery)) "the battery opens the dashboard")
(check (equal? "dashboard" (control-panel 'tasks)) "the tasks control opens the dashboard")
(check (get (node* scene "ctl:audio") 'input) "a control takes input")
(let ((b (get (node* scene "ctl:apps") 'bounds)))
  (check (= (vector-ref b 1) 1112.0) "the first control sits at the control area top"))
(define (label scene kind) (get (node* scene (format #f "ctl:~a:label" kind)) 'text))
;; The label SERVICE's envelope gives KIND's control.
(define (label-with service body kind)
  (label (build 60 1440 (services (cons service body))) kind))
(define (mute-sink) (acons "mute" #t (alist-delete "mute" sink)))
(define (battery charge)
  (envelope "upower" `(("display" . (("presence" . "present") ("charge" . ,charge))))))

(check (equal? "Audio ?" (label scene 'audio)) "a missing audio service reads unavailable")
(check (equal? "50%" (label-with "audio" audio 'audio)) "volume is cube-rooted")
(check (equal? "Mute"
               (label-with "audio"
                           (envelope "audio" `(("defaults" . (("sink" . "s"))) ("nodes" . ,(vector (mute-sink)))))
                           'audio))
       "a muted sink reads Mute")
(check (equal? "Net" (label-with "network" (envelope "network" '(("active_connections" . #()))) 'network))
       "no connection reads Net")
(check (equal? "home"
               (label-with "network"
                           (envelope "network" `(("active_connections"
                                                  . ,(vector '(("id" . "home") ("state" . "activated"))))))
                           'network))
       "the active connection is named")
(check (equal? "home"
               (label-with "network"
                           (envelope "network"
                                     `(("active_connections"
                                        . ,(vector '(("id" . "lo") ("state" . "activated")
                                                     ("connection_type" . "loopback"))
                                                   '(("id" . "virbr1") ("state" . "activated")
                                                     ("connection_type" . "bridge"))
                                                   '(("id" . "home") ("state" . "activated")
                                                     ("connection_type" . "802-11-wireless"))))))
                           'network))
       "the uplink is named over loopback and bridges")
(check (equal? "BT 1"
               (label-with "bluetooth"
                           (envelope "bluetooth" `(("devices" . ,(vector '(("connected" . #t))
                                                                         '(("connected" . #f))))))
                           'bluetooth))
       "connected devices are counted")
(check (equal? "AC"
               (label-with "upower" (envelope "upower" '(("display" . (("presence" . "absent"))))) 'battery))
       "no battery reads AC")
(check (equal? "87%"
               (label-with "upower" (battery '(("kind" . "percentage") ("value" . 87.4))) 'battery))
       "a percentage battery is rounded")
(check (equal? "Full"
               (label-with "upower" (battery '(("kind" . "coarse") ("level" . "full"))) 'battery))
       "a coarse battery is capitalised")


;; Tasks
(define (tasks-state enabled clocked remaining generated)
  `(("generated_at" . ,generated)
    ("pomodoro" . (("enabled" . ,enabled) ("on-break" . #f) ("clocked-in" . ,clocked)
                   ("remaining-seconds" . ,remaining)))))
(check (= 590 (tasks-remaining-seconds (tasks-state #t #t 600 (- (/ now 1000.0) 10)) now))
       "an active pomodoro counts down from its snapshot")
(check (= 600 (tasks-remaining-seconds (tasks-state #t #f 600 (- (/ now 1000.0) 10)) now))
       "an idle pomodoro does not count down")
(check (= 0 (tasks-remaining-seconds (tasks-state #t #t 5 (- (/ now 1000.0) 60)) now)) "the countdown stops at zero")
(check (equal? "09:50"
               (label (build 60 1440 (services (cons "burl-tasks" (envelope "tasks" (tasks-state #t #t 600 (- (/ now 1000.0) 10)))))) 'tasks))
       "the tasks control shows the remaining time")
(check (equal? "Tasks" (label (build 60 1440 (services (cons "burl-tasks" (envelope "tasks" (tasks-state #f #f 0 0))))) 'tasks))
       "an idle pomodoro reads Tasks")

;; Staleness
(let ((old (cons "audio" (acons "observed_at_ms" (- now 15001) (alist-delete "observed_at_ms" audio)))))
  (check (equal? "Audio ?" (label (build 60 1440 (services old)) 'audio)) "an old observation expires"))
(check (not (bar-envelope-state (acons "status" "unavailable" (alist-delete "status" audio)) now))
       "an unavailable envelope has no state")

;; Failure strips keep the controls
(let ((down (build 60 1440 '())))
  (check (node* down "bar-unavailable") "no compositor state shows the unavailable text")
  (check (string-contains (get (node* down "bar-message") 'text) "Awaiting") "the reason is shown")
  (check (null? (has-prefix down "ws:")) "no workspace slots without state")
  (check (node* down "ctl:audio") "controls remain without state"))
(check (string-contains (get (node* (bar-nodes #:monitor "gone" #:width 60 #:height 1440 #:services (services)
                                               #:active #f #:clock (cons "" "") #:now-ms now) "bar-message") 'text)
                        "not present")
       "a missing monitor is reported")
(check (string-contains (get (node* (build 60 400 (services)) "bar-message") 'text) "too short")
       "a bar too short for the slots says so")
(check (equal? "Window ?" (get (node* (bar-nodes #:monitor "DP-1" #:width 60 #:height 1440 #:services (services)
                                                  #:active #f #:clock (cons "" "") #:now-ms now) "bar-window") 'text))
       "an unknown active window reads Window ?")

;; Tray icons
(let* ((icon `(("width" . 2) ("height" . 2) ("rgba" . ,(make-vector 16 255))))
       (tray (envelope "tray" `(("session" . "s") ("items" . ,(vector `(("service" . "a") ("owner" . "a") ("path" . "/") ("icon" . ,icon))
                                                                       '(("service" . "b") ("owner" . "b") ("path" . "/"))))))))
  (let ((s (build 60 1440 (services (cons "tray" tray)))))
    (check (node* s "tray:0") "a tray item with an icon is drawn")
    (check (not (node* s "tray:1")) "a tray item without an icon is skipped")
    (check (equal? "Tray 2" (label s 'tray)) "the tray control counts items")))

;; The wire accepts the scene: JSON encodes and the baseline stays small.
(check (string? (scm->json-string scene)) "the scene encodes as JSON")
(check (< (string-length (scm->json-string scene)) 200000) "the scene stays well under 1 MiB")
(check (<= (vector-length scene) 4096) "the scene stays under the node cap")
(let ((c (clock-text 0))) (check (and (string? (car c)) (= 5 (string-length (cdr c)))) "the clock formats"))
(display "Burl bar tests passed\n")
