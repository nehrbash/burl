(define-module (burl settings services)
  #:declarative? #f
  #:use-module (burl panel-view)
  #:use-module (burl settings kit)
  #:use-module (burl settings rows)
  #:use-module (burl panel-kit)
  #:use-module (hearth components)
  #:use-module (hearth view)
  #:use-module (srfi srfi-1)
  #:use-module (srfi srfi-9)
  #:export (page-id page-title page-icon make-page page-nodes page-activate! page-input!
            page-message! page-worker-specs page-subtitle page-back!))

(define page-id "services")
(define page-title "Services")
(define page-icon "build")

(define worker "settings-media")

(define lyrics-backends '(("Auto" . "Auto") ("Local" . "Local") ("LRCLIB" . "LRCLIB")
                          ("NetEase" . "NetEase")))

(define gpu-types '(("" . "Auto") ("NVIDIA" . "NVIDIA") ("GENERIC" . "Generic")
                    ("None" . "None")))

(define-record-type <services-page>
  (%make-services context drawing view players)
  services-page?
  (context context)
  (drawing drawing)
  (view view set-view!)
  (players players set-players!))

(define (make-page context) (%make-services context (make-panel-view) 'main '()))

(define (page-worker-specs _model)
  (list (panel-worker worker "hearth-service" #("mpris"))))

(define (page-message! model from message _send!)
  (and (equal? from worker)
       (let ((found (kit-field-of (kit-field-of message "state") "players")))
         (and (vector? found)
              (let ((names (delete-duplicates
                            (filter-map (lambda (player)
                                          (let ((name (kit-field-of player "identity")))
                                            (and (string? name) name)))
                                        (vector->list found)))))
                (and (not (equal? names (players model)))
                     (begin (set-players! model names) #t)))))))

(define (player-choices model)
  (let ((current (setting-value (context model) '("services" "defaultPlayer") "Spotify")))
    (cons '("" . "Auto")
          (map (lambda (name) (cons name name))
               (delete-duplicates
                (append (players model) (if (string=? current "") '() (list current))))))))

;; An unknown GPU string means "None".
(define (gpu-value model)
  (let ((text (string-upcase (setting-value (context model) '("services" "gpuType") ""))))
    (if (member text '("" "NVIDIA" "GENERIC")) text "None")))

(define (toggle model path default label detail)
  (setting-toggle (context model) path default label #:detail detail))

;; Shows the stored value divided by SCALE.
(define (number model path default label detail from to step scale)
  (setting-stepper (context model) path default label
                   #:detail detail #:from from #:to to #:step step #:scale scale))

(define* (choice model path default choices label detail
                 #:optional (value (setting-value (context model) path default)))
  (setting-select (context model) path default choices label #:detail detail #:value value))

(define (main-view model)
  (form
   #:gap 4
   (section "Notifications" #:first? #t)
   (form-link "notifications" "Notifications" 'notifications
              #:detail "Notifications, toasts, timeouts")
   (section "Polling")
   (number model '("dashboard" "mediaUpdateInterval") 500 "Media refresh"
           "How often the media position updates (ms)" 100 2000 50 1)
   (number model '("dashboard" "resourceUpdateInterval") 1000 "System stats refresh"
           "CPU, memory and GPU update interval (seconds)" 1/2 10 1/2 1000)
   (number model '("nexus" "networkRescanInterval") 15000 "Wi-Fi rescan"
           "How often available networks are rescanned (seconds)" 5 120 5 1000)
   (section "Media & lyrics")
   (choice model '("services" "lyricsBackend") "Auto" lyrics-backends "Lyrics backend"
           "Source used to fetch synced lyrics")
   (choice model '("services" "defaultPlayer") "Spotify" (player-choices model) "Default player"
           "Preferred media player when several are open")
   (section "Input increments")
   (number model '("services" "audioIncrement") 0.1 "Volume step"
           "Amount the volume changes per scroll (%)" 1 50 1 1/100)
   (number model '("services" "brightnessIncrement") 0.1 "Brightness step"
           "Amount the brightness changes per scroll (%)" 1 50 1 1/100)
   (number model '("services" "maxVolume") 1.0 "Max volume" "Upper limit for output volume (%)"
           50 200 5 1/100)
   (section "Service tuning")
   (toggle model '("services" "smartScheme") #t "Smart colour scheme"
           "Derive theme mode and variant from the wallpaper")
   (choice model '("services" "gpuType") "" gpu-types "GPU" "Override for GPU type"
           (gpu-value model))))

(define (notification-view model)
  (define (event key label default)
    (toggle model (list "utilities" "toasts" key) default label #f))
  (form
   #:gap 4
   (section "Notifications" #:first? #t)
   (choice model '("notifs" "fullscreen") "on" '(("off" . "Off") ("on" . "On"))
           "Show in fullscreen" "Whether notifications appear over fullscreen apps")
   (toggle model '("notifs" "expire") #t "Expire automatically"
           "Dismiss notifications after their timeout")
   (toggle model '("notifs" "openExpanded") #f "Open expanded"
           "Show notifications expanded by default")
   (number model '("notifs" "defaultExpireTimeout") 5000 "Default timeout"
           "Time before a notification dismisses (ms)" 1000 60000 500 1)
   (number model '("notifs" "groupPreviewNum") 3 "Group preview count"
           "Notifications shown per group before collapsing" 1 10 1 1)
   (section "Toasts")
   (choice model '("utilities" "toasts" "fullscreen") "off"
           '(("off" . "Off") ("important" . "Important") ("all" . "On"))
           "Show in fullscreen" "Whether toasts appear over fullscreen apps")
   (number model '("utilities" "maxToasts") 4 "Visible toasts"
           "Maximum number of toasts shown at once" 1 10 1 1)
   (section "Toast events")
   (event "chargingChanged" "Charging changes" #t)
   (event "gameModeChanged" "Performance mode changes" #t)
   (event "dndChanged" "Do not disturb changes" #t)
   (event "audioOutputChanged" "Audio output changes" #t)
   (event "audioInputChanged" "Audio input changes" #t)
   (event "capsLockChanged" "Caps lock changes" #t)
   (event "numLockChanged" "Num lock changes" #t)
   (event "kbLayoutChanged" "Keyboard layout changes" #t)
   (event "vpnChanged" "VPN changes" #t)
   (event "nowPlaying" "Now playing" #f)))

;; Keyed by view so that a menu left open on one does not open on the other.
(define (page-nodes model)
  (page-view-nodes!
   (drawing model) page-id
   (column (each (shown (list (view model)) #:key shown)
             (if (eq? shown 'main) (main-view model) (notification-view model))))))

(define (perform model)
  (lambda (action _message)
    (if (eq? action 'notifications)
        (set-view! model action)
        (setting-perform! (context model) action))
    #t))

(define (page-activate! model key _send!)
  (panel-view-event! (drawing model) key (perform model)))

(define (page-input! model message _send!)
  (panel-view-event! (drawing model) message (perform model)))

(define (page-subtitle model)
  (and (eq? (view model) 'notifications) "Notifications"))

(define (page-back! model _send!) (set-view! model 'main))
