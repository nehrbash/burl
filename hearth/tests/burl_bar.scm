(use-modules (burl bar) (burl icons) (burl motion) (srfi srfi-1) (srfi srfi-13))
(define (check value message) (unless value (error message)))

;; The machine's power and game state must not still the bar under test.
(define scratch (mkdtemp (string-append (or (getenv "TMPDIR") "/tmp") "/burl-bar-XXXXXX")))
(setenv "XDG_STATE_HOME" scratch)
(setenv "XDG_CONFIG_HOME" scratch)
(unsetenv "BURL_NO_AMBIENT")
(motion-sysfs-root scratch)
(define (node* nodes key) (find (lambda (n) (equal? key (assq-ref n 'key))) (vector->list nodes)))
(define (get n key) (and n (assq-ref n key)))
(define (keys nodes) (map (lambda (n) (get n 'key)) (vector->list nodes)))
(define (edge-of bounds) (+ (vector-ref bounds 1) (vector-ref bounds 3)))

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
                                       (workspace -98 "special:mini" "DP-1" 1)
                                       (workspace -97 "special:music" "DP-1" 0))))))
(define (services . extra) (cons (cons "hyprland" hypr) extra))
(define clock '("Thu" "3" "12" "34" "pm"))
(define image '((width . 1) (height . 1) (rgba . #(1 2 3 255))))
(define* (build width height services #:key (classes '()) (icons '()) (edge "left"))
  (bar-nodes #:monitor "DP-1" #:width width #:height height #:services services
             #:classes classes #:icons icons #:clock clock #:now-ms now #:edge edge))

;; Slots
(check (equal? '(1 2 3 4 5 6 7 12 -98 -97) (workspace-ids (assoc-ref hypr "state") "DP-1" 7))
       "ordinary slots come before special ones")

(define scene (build 60 1440 (services)))
(check (= (length (keys scene)) (length (delete-duplicates (keys scene)))) "node keys are unique")
(for-each (lambda (n) (check (<= (string-length (get n 'key)) 128) "keys fit the wire limit")) (vector->list scene))
(check (not (equal? (get (node* scene "ws:12:heading") 'color) (get (node* scene "ws:4:heading") 'color)))
       "the focused active workspace's numeral is not marked")
(check (not (equal? (get (node* scene "ws:4:deck") 'image) (get (node* scene "ws:5:deck") 'image)))
       "a workspace shown elsewhere is not in colour")

;; Application icons
(check (equal? '(("4" . "b") ("5" . "c"))
               (sort (workspace-classes
                      (vector '(("class" . "a") ("focusHistoryID" . 3) ("workspace" . (("name" . "4"))))
                              '(("class" . "b") ("focusHistoryID" . 1) ("workspace" . (("name" . "4"))))
                              '(("class" . "") ("focusHistoryID" . 0) ("workspace" . (("name" . "5"))))
                              '(("class" . "c") ("focusHistoryID" . 9) ("workspace" . (("name" . "5"))))))
                     (lambda (a b) (string<? (car a) (car b)))))
       "a workspace takes the class of its most recently focused window")
(define with-icons (lambda (icons) (build 60 1440 (services) #:classes '(("4" . "app")) #:icons icons)))
(let* ((white '(255 255 255 255)) (blue '(40 60 200 255))
       (icon `((width . 4) (height . 1) (rgba . ,(list->vector (append white blue white white)))))
       (etched (get (get (node* (with-icons `(("app" . ,icon))) "ws:4:app") 'image) 'rgba)))
  (check (equal? '(0 255 0 0) (map (lambda (i) (vector-ref etched (+ 3 (* 4 i)))) (iota 4)))
         "an idle workspace shows only its icon's logo"))
(check (equal? "1" (get (node* (with-icons '(("app" . pending))) "ws:4:count") 'text))
       "a workspace without an icon shows its window count")

;; The column scrolls inside its own region above the focus pill.
(for-each
 (lambda (height)
   (let* ((s (build 60 height (services)))
          (hits (map (lambda (k) (get (node* s k) 'bounds))
                     (filter (lambda (k) (string-suffix? ":hit" k)) (keys s)))))
     (check (<= (edge-of (get (node* s "workspace-view") 'bounds))
                (vector-ref (get (node* s "panel:top") 'bounds) 1))
            "the column ends above the controls")
     (check (every (lambda (a b) (<= (edge-of a) (vector-ref b 1))) hits (cdr hits)) "slots do not overlap")))
 '(720 1080 1440 2160))

;; Status glyphs
;; Cards gliding and coming in
(let* ((motion (make-bar-motion))
       (scene (lambda (monitors . workspaces)
                (bar-nodes #:monitor "DP-1" #:width 60 #:height 1440 #:clock clock #:now-ms now
                           #:motion motion
                           #:services
                           (list (cons "hyprland"
                                       (envelope "hyprland"
                                                 `(("instance" . "x") ("monitors" . ,monitors)
                                                   ("workspaces" . ,(list->vector workspaces)))))))))
       (one (vector (monitor "DP-1" #t 1 'null)))
       (special (workspace -98 "special:mini" "DP-1" 1)))
  (scene one special)
  (check (not (bar-motion-settle! motion)) "nothing to settle at rest")
  (let* ((more (lambda () (scene one special (workspace -97 "special:chat" "DP-1" 1))))
         (grown (more)))
    (check (and (equal? 0.0 (get (node* grown "ws:-97") 'scale))
                (not (get (node* grown "ws:-98") 'scale)))
           "only the new card grows in")
    (check (bar-motion-settle! motion) "the new card has to be drawn again")
    (check (not (get (node* (more) "ws:-97") 'scale)) "a settled card is full size")))

(define (node-state kind name volume mute)
  `(("kind" . ,kind) ("ready" . #t) ("name" . ,name) ("mute" . ,mute)
    ("channel_volumes_linear" . ,(vector volume volume))))
(define (audio volume mute)
  (envelope "audio" `(("defaults" . (("sink" . "s") ("source" . "m")))
                      ("nodes" . ,(vector (node-state "sink" "s" volume mute) (node-state "source" "m" 0.5 #f))))))
(define both '((("bar" . (("status" . (("showAudio" . #t) ("showMicrophone" . #t))))))))

(define (icons . services) (map (lambda (e) (cons (car e) (caddr e))) (status-icons services now '() both)))
(define (icon-of key . services) (assoc-ref (apply icons services) key))
(check (null? (status-icons '() now)) "missing services draw nothing")
(check (null? (status-icons (list (cons "audio" (audio 0.5 #f))) (+ now 60000))) "stale services draw nothing")
(check (equal? "no_sound" (icon-of "status:sink" (cons "audio" (audio 1.0 #t)))) "mute wins over the level")

(define (network enabled connections points)
  (cons "network" (envelope "network" `(("wifi_enabled" . ,enabled) ("active_connections" . ,connections)
                                        ("access_points" . ,points)))))
(define (connection type) `(("id" . "x") ("state" . "activated") ("connection_type" . ,type)))
(for-each (lambda (row) (check (equal? (car row) (icon-of "status:network" (cdr row))) (car row)))
          `(("cable" . ,(network #t (vector (connection "802-11-wireless") (connection "802-3-ethernet")) #()))
            ("network_wifi_2_bar" . ,(network #t (vector (connection "802-11-wireless"))
                                              #((("active" . #f) ("strength" . 90))
                                                (("active" . #t) ("strength" . 45)))))))

(define (bluetooth powered . devices)
  (cons "bluetooth" (envelope "bluetooth" `(("adapters" . ,(vector `(("powered" . ,powered))))
                                            ("devices" . ,(list->vector devices))))))
(define (device icon connected) `(("icon" . ,icon) ("connected" . ,connected)))
(check (equal? '(("status:bluetooth" . "bluetooth_connected") ("status:device-0" . "headphones"))
               (icons (bluetooth #t (device "audio-headset" #t) (device "input-mouse" #f))))
       "connected devices follow the adapter")

(define (battery state value on-battery)
  (cons "upower" (envelope "upower" `(("on_battery" . ,on-battery)
                                      ("display" . (("presence" . "present") ("state" . ,state)
                                                    ("charge" . (("kind" . "percentage") ("value" . ,value)))))))))
(check (list-ref (car (status-icons (list (battery "discharging" 15.0 #t)) now)) 4) "a low battery alerts")

;; Keyboard state
(define (indicated indicators)
  (map (lambda (e) (cons (car e) (caddr e))) (status-icons '() now indicators)))
(check (equal? '(("status:submap" "R") ("status:caps" . "keyboard_capslock_badge") ("status:num" . "looks_one"))
               (indicated '((submap . "resize") (caps . #t) (num . #t))))
       "the submap's letter and the locks lead the stack")
;; Every level resolves to a glyph the font has.
(for-each (lambda (percent)
            (check (every (lambda (name) (string? (icon-text name)))
                          (list (battery-icon (/ percent 100) #t) (battery-icon (/ percent 100) #f)
                                (wifi-icon percent)))
                   "glyph"))
          (iota 101))

(define (syncthing . state) (cons "syncthing" `(("type" . "status") ("available" . #t) ("folders" . ,(list->vector state)))))
(check (equal? "sync_problem" (icon-of "status:syncthing" (syncthing '(("state" . "Error"))))) "a failed folder")
(check (null? (icons (cons "syncthing" '(("available" . #f))))) "an absent syncthing draws nothing")

(define full (services (cons "audio" (audio 0.5 #f)) (bluetooth #t (device "input-mouse" #t))
                       (battery "charging" 50.0 #f)
                       (cons "tray" (envelope "tray" `(("items" . #((("service" . "broken") ("icon" . null))
                                                                    (("service" . "ok")
                                                                     ("icon" . (("width" . 1) ("height" . 1)
                                                                                ("rgba" . #(1 2 3 4))))))))))))
(let ((s (bar-nodes #:monitor "DP-1" #:width 60 #:height 1440 #:services full #:clock clock #:now-ms now
                    #:settings both)))
  (check (not (node* s "tray:0")) "an item without an icon is skipped")
  (check (eq? #t (get (node* s "tray:1") 'input)) "a tray key keeps its place in the inventory")
  ;; Lower stack order, top to bottom, inside the bar.
  (let ((tops (map (lambda (k) (get (node* s k) 'bounds)) '("focus" "tray:1" "clock:above" "status:sink" "status:power"))))
    (check (every (lambda (a b) (<= (edge-of a) (vector-ref b 1))) tops (cdr tops)) "the lower stack does not overlap")
    (check (<= (edge-of (last tops)) 1440) "the lower stack fits"))
  (for-each (lambda (entry)
              (check (key-panel (car entry)) (string-append (car entry) " opens a panel")))
            (status-icons full now '() both)))

(let* ((white '(255 255 255 255)) (red '(240 70 70 255))
       (drawn (lambda (id . pixels)
                (let ((s (bar-nodes #:monitor "DP-1" #:width 60 #:height 1440 #:clock clock #:now-ms now
                                    #:services (services
                                                (cons "tray" (envelope "tray" `(("items" . #((("id" . ,id)
                                                  ("icon" . (("width" . 2) ("height" . 1)
                                                             ("rgba" . ,(list->vector (concatenate pixels)))))))))))))))
                  (list (and (get (get (node* s "tray:0:icon") 'image) 'asset) #t)
                        (and (node* s "tray:0:icon:dot") #t))))))
  (check (equal? '(#t #f) (drawn "discord_status_icon_1" white white)) "a coarse bitmap gives way to the app's mark")
  (check (equal? '(#t #t) (drawn "discord_status_icon_1" white red)) "the mark keeps the app's unread dot")
  (check (equal? '(#f #f) (drawn "discord_status_icon_1" red red)) "a picture that is not a dotted mark stays")
  (check (equal? '(#f #f) (drawn "other" white white)) "other apps keep their own icon"))

;; Hover
(define (target key . services) (hover-target key (cons (cons "hyprland" hypr) services) now))
(check (equal? "wheel" (get (node* scene "bar-bg") 'input)) "the whole bar takes the wheel")
(check (equal? '("workspace" "HEARTH_WORKSPACE=writing") (target "ws:12:hit")) "a workspace lists its other windows")
(check (not (target "ws:4:hit")) "a single window needs no list")
(define menus
  (cons "tray" (envelope "tray" '(("items" . #((("service" . "s") ("path" . "/m") ("menu" . (("path" . "/menu"))))
                                               (("service" . "t") ("path" . "/n") ("menu" . null))))))))
(check (equal? '("tray" "HEARTH_TRAY_MENU=s\n/m") (target "tray:0" menus)) "a tray menu opens")
(check (not (target "tray:7" menus)) "a vanished item does not")

;; Focus timer
(define (tasks-state enabled clocked remaining generated)
  `(("generated_at" . ,generated)
    ("pomodoro" . (("enabled" . ,enabled) ("on-break" . #f) ("clocked-in" . ,clocked)
                   ("total-seconds" . 1200) ("remaining-seconds" . ,remaining)))))
(define ago (- (/ now 1000.0) 10))
(check (= 590 (tasks-remaining-seconds (tasks-state #t #t 600 ago) now)) "an active pomodoro counts down")
(check (= 600 (tasks-remaining-seconds (tasks-state #t #f 600 ago) now)) "an idle pomodoro does not")
(check (= 0 (tasks-remaining-seconds (tasks-state #t #t 5 ago) now)) "the countdown stops at zero")
(define (focus state key field)
  (get (node* (build 60 1440 (apply services (if state (list (cons "burl-tasks" (envelope "tasks" state))) '()))) key) field))
(check (equal? "09:50" (focus (tasks-state #t #t 600 ago) "focus:time" 'text)) "the pill shows the remaining time")

;; Clock
(let ((zone (getenv "TZ")))
  (setenv "TZ" "UTC") (tzset)
  (check (equal? '("Thu" "1" "01" "05" "pm") (clock-text (+ (* 13 3600) 300))) "afternoon wraps")
  (if zone (setenv "TZ" zone) (unsetenv "TZ")) (tzset))

(check (node* (build 60 1440 '()) "bar-unavailable") "a missing compositor is reported")

;; Status settings
(define (settings . bar) `((("bar" . ,bar))))
(define layouts (settings '("status" . (("showKbLayout" . #t)))))
(check (equal? '("status:kblayout" "kblayout" ("de") #f #f)
               (car (status-icons '() now '((layout . "de")) layouts)))
       "the layout code shows when asked for")
(check (not (hover-target "status:kblayout" '() now (settings '("popouts" . (("statusIcons" . #f))))))
       "popouts can be turned off")
(check (equal? "de" (keyboard-layout '(("keyboards" . #((("main" . #t) ("layout" . "us,de(nodeadkeys)")
                                                        ("active_layout_index" . 1)))))))
       "the active layout's code")

;; Focus mode and a bar that is not persistent
(define focused (cons "burl-session" (envelope "burl-session" '(("focus" . #t)))))
(for-each
 (lambda (row)
   (let ((s (bar-nodes #:monitor "DP-1" #:width 60 #:height 1440 #:services (apply services (car row))
                       #:clock clock #:now-ms now #:settings (cadr row) #:revealed? (caddr row))))
     (check (eq? (cadddr row) (and (node* s "bar-reveal") #t)) "hidden only when it should be")))
 `((() () #f #f)
   ((,focused) () #f #t)
   ((,focused) () #t #f)
   (() ,(settings '("persistent" . #f)) #f #t)
   (() ,(settings '("persistent" . #f)) #t #f)))
