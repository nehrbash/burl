(define-module (burl settings services)
  #:declarative? #f
  #:use-module (burl settings kit)
  #:use-module (burl panel-kit)
  #:use-module (ice-9 match)
  #:use-module (srfi srfi-1)
  #:use-module (srfi srfi-9)
  #:export (page-id page-title page-icon make-page page-nodes page-activate! page-input!
            page-tick! page-message! page-worker-specs page-subtitle page-back!))

(define page-id "services")
(define page-title "Services")
(define page-icon "build")

(define worker "settings-media")

;; (number KEY LABEL SUBTEXT PATH DEFAULT SCALE FROM TO STEP): the row shows
;; the stored value divided by SCALE.
(define polling
  '((number "media-refresh" "Media refresh" "How often the media position updates (ms)"
            ("dashboard" "mediaUpdateInterval") 500 1 100 2000 50)
    (number "stats-refresh" "System stats refresh"
            "CPU, memory and GPU update interval (seconds)"
            ("dashboard" "resourceUpdateInterval") 1000 1000 1/2 10 1/2)
    (number "wifi-rescan" "Wi-Fi rescan" "How often available networks are rescanned (seconds)"
            ("nexus" "networkRescanInterval") 15000 1000 5 120 5)))

(define increments
  '((number "volume-step" "Volume step" "Amount the volume changes per scroll (%)"
            ("services" "audioIncrement") 0.1 1/100 1 50 1)
    (number "brightness-step" "Brightness step" "Amount the brightness changes per scroll (%)"
            ("services" "brightnessIncrement") 0.1 1/100 1 50 1)
    (number "max-volume" "Max volume" "Upper limit for output volume (%)"
            ("services" "maxVolume") 1.0 1/100 50 200 5)))

(define notification-items
  '((section "Notifications")
    (choice "notifs-fullscreen" "Show in fullscreen"
            "Whether notifications appear over fullscreen apps"
            ("notifs" "fullscreen") "on" (("off" . "Off") ("on" . "On")))
    (switch "expire" "Expire automatically" "Dismiss notifications after their timeout"
            ("notifs" "expire") #t)
    (switch "expanded" "Open expanded" "Show notifications expanded by default"
            ("notifs" "openExpanded") #f)
    (number "timeout" "Default timeout" "Time before a notification dismisses (ms)"
            ("notifs" "defaultExpireTimeout") 5000 1 1000 60000 500)
    (number "group-preview" "Group preview count"
            "Notifications shown per group before collapsing"
            ("notifs" "groupPreviewNum") 3 1 1 10 1)
    (section "Toasts")
    (choice "toasts-fullscreen" "Show in fullscreen"
            "Whether toasts appear over fullscreen apps"
            ("utilities" "toasts" "fullscreen") "off"
            (("off" . "Off") ("important" . "Important") ("all" . "On")))
    (number "max-toasts" "Visible toasts" "Maximum number of toasts shown at once"
            ("utilities" "maxToasts") 4 1 1 10 1)
    (section "Toast events")
    (switch "charging" "Charging changes" #f ("utilities" "toasts" "chargingChanged") #t)
    (switch "game-mode" "Performance mode changes" #f
            ("utilities" "toasts" "gameModeChanged") #t)
    (switch "dnd" "Do not disturb changes" #f ("utilities" "toasts" "dndChanged") #t)
    (switch "audio-out" "Audio output changes" #f
            ("utilities" "toasts" "audioOutputChanged") #t)
    (switch "audio-in" "Audio input changes" #f
            ("utilities" "toasts" "audioInputChanged") #t)
    (switch "caps" "Caps lock changes" #f ("utilities" "toasts" "capsLockChanged") #t)
    (switch "num" "Num lock changes" #f ("utilities" "toasts" "numLockChanged") #t)
    (switch "layout" "Keyboard layout changes" #f
            ("utilities" "toasts" "kbLayoutChanged") #t)
    (switch "vpn" "VPN changes" #f ("utilities" "toasts" "vpnChanged") #t)
    (switch "now-playing" "Now playing" #f ("utilities" "toasts" "nowPlaying") #f)))

(define lyrics-backends '(("Auto" . "Auto") ("Local" . "Local") ("LRCLIB" . "LRCLIB")
                          ("NetEase" . "NetEase")))

(define gpu-types '(("" . "Auto") ("NVIDIA" . "NVIDIA") ("GENERIC" . "Generic")
                    ("None" . "None")))

(define-record-type <services-page>
  (%make-services context view open players)
  services-page?
  (context context)
  (view view set-view!)
  (open open set-open!)
  (players players set-players!))

(define (make-page context) (%make-services context 'main #f '()))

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

(define (get model path default)
  (let ((value (context-setting (context model) path default)))
    (cond ((boolean? default) (if (boolean? value) value default))
          ((real? default) (if (real? value) value default))
          (else (if (string? value) value default)))))

(define (player-choices model)
  (let ((current (get model '("services" "defaultPlayer") "Spotify")))
    (cons '("" . "Auto")
          (map (lambda (name) (cons name name))
               (delete-duplicates
                (append (players model) (if (string=? current "") '() (list current))))))))

;; An unknown GPU string means "None", as the QML page reads it.
(define (gpu-value model)
  (let ((text (string-upcase (get model '("services" "gpuType") ""))))
    (cond ((member text '("" "NVIDIA" "GENERIC")) text)
          (else "None"))))

(define (main-items model)
  (append
   '((section "Notifications")
     (link "notifications" "notifications" "Notifications" "Notifications, toasts, timeouts")
     (section "Polling"))
   polling
   `((section "Media & lyrics")
     (choice "lyrics" "Lyrics backend" "Source used to fetch synced lyrics"
             ("services" "lyricsBackend") "Auto" ,lyrics-backends)
     (choice "player" "Default player" "Preferred media player when several are open"
             ("services" "defaultPlayer") "Spotify" ,(player-choices model))
     (section "Input increments"))
   increments
   `((section "Service tuning")
     (switch "smart-scheme" "Smart colour scheme"
             "Derive theme mode and variant from the wallpaper"
             ("services" "smartScheme") #t)
     (choice "gpu" "GPU" "Override for GPU type" ("services" "gpuType") "" ,gpu-types))))

(define (items model)
  (if (eq? (view model) 'main) (main-items model) notification-items))

(define (shown value scale)
  (let ((result (/ (round (* 100 (/ (inexact->exact value) scale))) 100)))
    result))

(define (stored value scale)
  (let ((result (* value scale)))
    (if (integer? result) (inexact->exact result) (exact->inexact result))))

(define (value-of model path default)
  (if (equal? path '("services" "gpuType"))
      (gpu-value model)
      (get model path default)))

(define (item-node model item index)
  (match item
    (('section text)
     (kit-section (format #f "services-heading-~a" index) text #:first? (zero? index)))
    (('link name icon label status)
     (kit-nav (string-append "services-" name) icon label #:status status))
    (('switch name label subtext path default)
     (kit-toggle (string-append "services-" name) label (get model path default)
                 #:subtext subtext))
    (('number name label subtext path default scale from to step)
     (kit-stepper (string-append "services-" name) label (shown (get model path default) scale)
                  #:subtext subtext #:from from #:to to #:step step))
    (('choice name label subtext path default options)
     (kit-select (string-append "services-" name) label (map cdr options)
                 (list-index (lambda (option) (equal? (car option) (value-of model path default)))
                             options)
                 (equal? (open model) name)
                 #:subtext subtext))))

(define (item-activate! model item key)
  (match item
    (('link name . _)
     (and (equal? key (string-append "services-" name))
          (begin (set-view! model 'notifications) (set-open! model #f) #t)))
    (('switch name _ _ path default)
     (and (equal? key (string-append "services-" name))
          (context-set! (context model) path (not (get model path default)))))
    (('number name _ _ path default scale from to step)
     (let ((direction (kit-stepper-direction (string-append "services-" name) key)))
       (and direction
            (context-set! (context model) path
                          (stored (kit-step (shown (get model path default) scale)
                                            direction from to step)
                                  scale)))))
    (('choice name _ _ path _ options)
     (let* ((row (string-append "services-" name))
            (index (kit-select-option row key)))
       (cond ((equal? key row) (set-open! model (and (not (equal? (open model) name)) name)) #t)
             ((and index (< index (length options)))
              (set-open! model #f)
              (context-set! (context model) path (car (list-ref options index))))
             (else #f))))
    (_ #f)))

(define (page-activate! model key _send!)
  (any (lambda (item) (item-activate! model item key)) (items model)))

(define (page-subtitle model)
  (and (eq? (view model) 'notifications) "Notifications"))

(define (page-back! model _send!)
  (set-view! model 'main)
  (set-open! model #f))

(define (page-input! model message _send!)
  (and (open model)
       (equal? (kit-field-of message "event") "keypress")
       (equal? (kit-field-of message "name") "Escape")
       (begin (set-open! model #f) #t)))
(define (page-tick! _model _now) #f)

(define (page-nodes model)
  (let ((rows (items model)))
    (apply kit-column "services-page-body" `((width . ,(kit-width)) (gap . 4) (shrink . 0))
           (map (lambda (item index) (item-node model item index)) rows (iota (length rows))))))
