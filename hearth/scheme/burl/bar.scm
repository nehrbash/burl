(define-module (burl bar)
  #:use-module (hearth ui)
  #:use-module (hearth hub-client)
  #:use-module (hearth config)
  #:use-module (hearth theme)
  #:use-module ((burl system-worker) #:select (load-burl-settings burl-setting))
  #:use-module (burl brightness)
  #:use-module (burl hover)
  #:use-module (burl hypr-ipc)
  #:use-module (burl icons)
  #:use-module (burl job)
  #:use-module ((burl popout-kit) #:select (make-arrivals pk-arrive! pk-arrivals-settle! pk-motion?))
  #:use-module (burl motion)
  #:use-module (burl panel-kit)
  #:use-module (burl places)
  #:use-module ((burl tokens) #:select (art-color art-tone toned))
  #:use-module (json)
  #:use-module (ice-9 format)
  #:use-module (ice-9 match)
  #:use-module (srfi srfi-1)
  #:use-module (srfi srfi-9)
  #:use-module (srfi srfi-13)
  #:export (bar-nodes bar-envelope-state status-icons key-panel clock-text
            hover-target tasks-remaining-seconds workspace-ids workspace-classes
            bar-hidden? keyboard-layout bar-add-tick-hook! bar-main run-bar
            make-bar-motion bar-motion-settle!))

;; The woodland bar: a hub client drawing one output's workspaces, focus timer,
;; tray, clock and status glyphs. Hearth supplies the layer renderer; this
;; controller owns the scene and its liveness ping.

(define max-envelope-age-ms 15000)
(define ping-interval-ms 250)
(define windows-interval-ms 1000)
(define indicators-interval-ms 500)
(define max-panel-children 8)
(define max-class-icons 64)
(define level-step 10)
(define channel "bar")
(define default-thickness 60)
(define default-edge "left")
(define asset-prefix "woodland/")

(define (f x) (exact->inexact x))
(define (box x y w h) (vector (f x) (f y) (f w) (f h)))
(define* (painted r g b #:optional (alpha 1.0))
  (theme-linear-color (vector (/ r 255.0) (/ g 255.0) (/ b 255.0) alpha)))
;; A colour picked from the art, following it into the scheme.
(define (wood . channels) (toned (apply painted channels)))
(define (with-alpha color alpha)
  (vector (vector-ref color 0) (vector-ref color 1) (vector-ref color 2) alpha))

;; Read at each use, so a new scheme reaches the next scene.
(define-syntax-rule (define-ink name expression)
  (define-syntax name (identifier-syntax expression)))

(define-ink card-backing (wood 47 33 23))
(define-ink parchment (wood 243 231 201))
(define-ink parchment-edge (wood 217 195 145))
(define-ink clock-ink (wood 248 232 200))
(define-ink backdrop (art-color 'background))
(define-ink brass (art-color 'primary))
(define-ink break-ink (art-color 'accent))
(define-ink alert (art-color 'danger))
(define-ink hover-wash (with-alpha (art-color 'primary) 0.16))
(define clear (vector 0.0 0.0 0.0 0.0))

;; The grid of cards.png, which assets/woodland/cards.py writes.
(define deck-columns 5)
(define deck-cards 10)
(define deck-cell '(88 . 132))

(define (rect-node key x y w h color . extra)
  `((key . ,key) (kind . "rect") (bounds . ,(box x y w h)) (color . ,color) ,@extra))

(define* (text-node key text x y w h size color #:key (overflow "clip"))
  `((key . ,key) (kind . "text") (bounds . ,(box x y w h)) (text . ,text)
    (font_size . ,(f size)) (color . ,color) (overflow . ,overflow)))

;; Text centred on (CX, CY); the renderer measures it.
(define* (centred-text key text cx cy size color #:key (family "Burl Sans") (weight 400) (spacing 0))
  (let ((w 80) (h (* 2 size)))
    (list `((key . ,(string-append key ":at")) (kind . "group")
            (bounds . ,(box (- cx (/ w 2)) (- cy (/ h 2)) w h))
            ;; Without absolute placement a parent with a layout would flow it.
            (layout . ((position . "absolute") (left . ,(f (- cx (/ w 2)))) (top . ,(f (- cy (/ h 2))))
                       (width . ,(f w)) (height . ,(f h))
                       (direction . "row") (justify . "center") (align . "center"))))
          `((key . ,key) (kind . "text") (parent . ,(string-append key ":at")) (text . ,text)
            (font_size . ,(f size)) (font_family . ,family) (font_weight . ,weight)
            ,@(if (zero? spacing) '() `((letter_spacing . ,(f spacing))))
            (color . ,color) (layout . ((shrink . 0)))))))

(define* (icon-nodes key name cx cy size color #:key filled?)
  (centred-text key (icon-text name) cx cy size color #:family (icon-family filled?)))

(define* (asset-node key name x y w h #:key source tone (extra '()))
  `((key . ,key) (kind . "image") (bounds . ,(box x y w h))
    (image . ((asset . ,(string-append asset-prefix name))))
    ,@(if source `((source . ,source)) '())
    ,@(if tone `((tone . ,tone)) '())
    ,@extra))

;; An opening W by H cut into the trunk, centred on CX from TOP down at scale S. Its
;; picture has a clear margin that ornaments/build.mjs calls MARGIN.
(define* (hollow-node key name w h cx top #:key (s 1))
  (asset-node key name (- cx (* s (+ 4 (/ w 2)))) (- top (* 4 s)) (* s (+ w 8)) (* s (+ h 8))
              #:tone (art-tone)))

;; An icon set into the bark: shaded above, with light on the lower edge of the cut.
(define* (inlaid-icon-nodes key name cx cy size color #:key filled?)
  (append
   (icon-nodes (string-append key ":shade") name cx (- cy 1) size (wood 0 0 0 0.85) #:filled? filled?)
   (icon-nodes (string-append key ":lip") name cx (+ cy 1) size (wood 190 145 98 0.4) #:filled? filled?)
   (icon-nodes key name cx cy size color #:filled? filled?)))

;; Etching is gold in its dim lines too, where bark and mounts turn to shadow.
(define (etched-tone) (art-tone #:shade 'primary))

(define (divider-node key cx cy)
  (asset-node key "divider.png" (- cx 22) (- cy 4) 44 8 #:tone (art-tone)))

;; The inlay from TOP to BOTTOM behind the controls; build.mjs draws its ends and middle.
(define (panel-nodes cx top bottom)
  (let* ((x (- cx 30)) (end (min 40 (/ (- bottom top) 2)))
         (slice (lambda (key y height from length)
                  (asset-node key "ebony-panel.png" x y 60 height #:source (vector 0 from 120 length)
                              #:tone (art-tone)))))
    ;; The middle runs under the ends, whose edges are blended on a scaled output.
    (list (slice "panel:middle" (+ top end -2) (max 1 (- bottom top (* 2 end) -4)) 80 40)
          (slice "panel:top" top end 0 80)
          (slice "panel:bottom" (- bottom end) end 120 80))))

(define (hit-node key x y w h)
  (rect-node key x y w h clear '(input . #t) `(radius . ,(f (min 10 (/ h 2))))
             `(states . ((hover . ((color . ,hover-wash)))))))

(define (image-value image)
  (map (lambda (name) (cons (string->symbol name) (field image name))) '("width" "height" "rgba")))

(define (field object key) (and (pair? object) (let ((e (assoc key object))) (and e (cdr e)))))
(define (vector->items v) (if (vector? v) (vector->list v) '()))

;;; Service state

;; The state of an envelope body that is available and fresh, else #f.
(define (bar-envelope-state envelope now-ms)
  (and (pair? envelope)
       (equal? 1 (field envelope "version"))
       (equal? "available" (field envelope "status"))
       (let ((observed (field envelope "observed_at_ms")))
         (and (real? observed)
              (<= (- now-ms observed) max-envelope-age-ms)
              (<= (- observed now-ms) 2000)))
       (let ((state (field envelope "state"))) (and (pair? state) state))))

(define (pomodoro-running? pomodoro)
  (and (eq? #t (field pomodoro "enabled"))
       (or (eq? #t (field pomodoro "clocked-in")) (eq? #t (field pomodoro "on-break")))))

(define (tasks-remaining-seconds state now-ms)
  (let* ((pomodoro (field state "pomodoro"))
         (remaining (or (field pomodoro "remaining-seconds") 0)))
    (if (pomodoro-running? pomodoro)
        (max 0 (- remaining (max 0 (inexact->exact
                                    (floor (- (/ now-ms 1000.0) (field state "generated_at")))))))
        remaining)))

(define (duration-text seconds)
  (format #f "~2,'0d:~2,'0d" (quotient seconds 60) (remainder seconds 60)))

(define weekdays #("Sun" "Mon" "Tue" "Wed" "Thu" "Fri" "Sat"))
;; (WEEKDAY DAY HOUR MINUTE MERIDIEM) for the local wall clock at EPOCH-SECONDS.
(define (clock-text epoch-seconds)
  (let* ((tm (localtime epoch-seconds)) (hour (tm:hour tm)) (twelve (modulo hour 12)))
    (list (vector-ref weekdays (tm:wday tm))
          (number->string (tm:mday tm))
          (format #f "~2,'0d" (if (zero? twelve) 12 twelve))
          (format #f "~2,'0d" (tm:min tm))
          (if (< hour 12) "am" "pm"))))

;; (VOLUME . MUTED?) of the default node of KIND ("sink" or "source"), else #f.
(define (default-level state kind)
  (let* ((name (field (field state "defaults") kind))
         (node (find (lambda (n) (and (equal? kind (field n "kind")) (eq? #t (field n "ready"))
                                      (equal? name (field n "name"))))
                     (vector->items (field state "nodes"))))
         (volumes (vector->items (field node "channel_volumes_linear"))))
    (and node (pair? volumes)
         (cons (/ (fold + 0 (map (lambda (v) (expt (max 0 v) 1/3)) volumes)) (length volumes))
               (eq? #t (field node "mute"))))))

(define (network-icon state)
  (define (active? type)
    (any (lambda (c) (and (equal? "activated" (field c "state"))
                          (equal? type (field c "connection_type"))))
         (vector->items (field state "active_connections"))))
  (cond ((active? "802-3-ethernet") "cable")
        ((eq? #f (field state "wifi_enabled")) "wifi_off")
        ((active? "802-11-wireless")
         (let ((point (find (lambda (p) (eq? #t (field p "active")))
                            (vector->items (field state "access_points")))))
           (wifi-icon (or (field point "strength") 100))))
        (else "wifi_find")))

(define (profile-icon system)
  (let ((profile (field (field system "power") "profile")))
    (cond ((equal? profile "power-saver") "energy_savings_leaf")
          ((equal? profile "performance") "rocket_launch")
          (else "balance"))))

(define (battery-glyph state system)
  (let* ((display (field state "display")) (charge (field display "charge"))
         (charging? (member (field display "state") '("charging" "fully_charged" "pending_charge"))))
    (cond ((not (equal? "present" (field display "presence"))) (list (profile-icon system) #t #f))
          ((equal? "percentage" (field charge "kind"))
           (let ((fraction (/ (field charge "value") 100)))
             (list (battery-icon fraction (and charging? #t)) #t
                   (and (eq? #t (field state "on_battery")) (<= fraction 0.2)))))
          (else (list "battery_full" #t #f)))))

;; SETTINGS is what `load-burl-settings` returned.
(define (bar-setting settings default . path)
  (let ((value (burl-setting settings (cons "bar" path) default)))
    (if (boolean? value) value default)))

;; (KEY PANEL ICON FILLED? ALERT?) per status glyph, top to bottom; ICON is a
;; glyph name or a list holding short text. A service without state contributes
;; nothing rather than a guess. INDICATORS is what `hypr-indicators` returned,
;; with the keyboard's `layout` code added.
(define* (status-icons services now-ms #:optional (indicators '()) (settings '()))
  (define (state name) (bar-envelope-state (assoc-ref services name) now-ms))
  (define (shown? key default) (bar-setting settings default "status" key))
  (define locks? (shown? "showLockStatus" #t))
  (let ((audio (state "audio")) (network (state "network")) (bluetooth (state "bluetooth"))
        (power (state "upower")) (syncthing (assoc-ref services "syncthing"))
        (system (state "burl-system")) (submap (assq-ref indicators 'submap)))
    (define (level kind icon)
      (let ((level (and audio (default-level audio kind))))
        (if level (list (list (string-append "status:" kind) "audio" (icon (car level) (cdr level)) #f #f)) '())))
    (append
     (if submap
         (list (list "status:submap" #f (list (string-upcase (substring submap 0 1))) #f #f))
         '())
     (if (and locks? (assq-ref indicators 'caps))
         (list (list "status:caps" #f "keyboard_capslock_badge" #f #f)) '())
     (if (and locks? (assq-ref indicators 'num))
         (list (list "status:num" #f "looks_one" #f #f)) '())
     (if (shown? "showAudio" #f) (level "sink" volume-icon) '())
     (if (shown? "showMicrophone" #f) (level "source" microphone-icon) '())
     (if (and (shown? "showKbLayout" #f) (assq-ref indicators 'layout))
         (list (list "status:kblayout" "kblayout" (list (assq-ref indicators 'layout)) #f #f))
         '())
     (if (and network (shown? "showNetwork" #t))
         (list (list "status:network" "network" (network-icon network) #f #f)) '())
     (if (and bluetooth (shown? "showBluetooth" #t))
         (let ((connected (filter (lambda (d) (eq? #t (field d "connected")))
                                  (vector->items (field bluetooth "devices"))))
               (powered? (any (lambda (a) (eq? #t (field a "powered")))
                              (vector->items (field bluetooth "adapters")))))
           (cons (list "status:bluetooth" "bluetooth"
                       (cond ((not powered?) "bluetooth_disabled")
                             ((pair? connected) "bluetooth_connected")
                             (else "bluetooth"))
                       #f #f)
                 (map (lambda (index device)
                        (list (format #f "status:device-~a" index) "bluetooth"
                              (bluetooth-device-icon (or (field device "icon") "")) #t #f))
                      (iota (min 3 (length connected))) (take connected (min 3 (length connected))))))
         '())
     (if (eq? #t (field syncthing "available"))
         (let* ((folders (vector->items (field syncthing "folders")))
                (failed? (or (string? (field syncthing "error"))
                             (any (lambda (d) (equal? "Error" (field d "state"))) folders))))
           (list (list "status:syncthing" "syncthing"
                       (cond (failed? "sync_problem")
                             ((any (lambda (d) (eq? #t (field d "paused"))) folders) "sync_disabled")
                             (else "sync"))
                       #f failed?)))
         '())
     (if (pair? (vector->items (field system "disks")))
         (list (list "status:disks" "disks" "usb" #f #f)) '())
     (if (and power (shown? "showBattery" #t)) (match (battery-glyph power system)
                 ((icon filled? alert?) (list (list "status:power" "power" icon filled? alert?))))
         '()))))

;; The panel a click on KEY opens, or #f.
(define (key-panel key)
  (assoc-ref '(("bar-owl" . "apps") ("focus" . "dashboard")
               ("status:sink" . "audio") ("status:source" . "audio") ("status:network" . "network")
               ("status:kblayout" . "kblayout")
               ("status:bluetooth" . "bluetooth") ("status:device-0" . "bluetooth")
               ("status:device-1" . "bluetooth") ("status:device-2" . "bluetooth")
               ("status:syncthing" . "syncthing") ("status:disks" . "disks")
               ("status:power" . "power"))
             key))

;; Whether the bar is off screen: it stays only while persistent and outside
;; focus mode, and otherwise shows while REVEALED?.
(define (bar-hidden? settings services now-ms revealed?)
  (let ((session (bar-envelope-state (assoc-ref services "burl-session") now-ms)))
    (and (not revealed?)
         (or (not (bar-setting settings #t "persistent"))
             (eq? #t (field session "focus"))))))

;; The popout resting on KEY opens, as (PANEL . ENVIRONMENT), or #f.
(define* (hover-target key services now-ms #:optional (settings '()))
  (define (state name) (bar-envelope-state (assoc-ref services name) now-ms))
  (define (popouts? name) (bar-setting settings #t "popouts" name))
  (match (string-split key #\:)
    (("focus") '("reminders"))
    (((or "tray" "status") . _) (=> pass) (if (popouts? (if (string-prefix? "tray" key) "tray" "statusIcons")) (pass) #f))
    (("tray" index)
     (let* ((items (vector->items (field (state "tray") "items"))) (index (string->number index))
            (item (and (< index (length items)) (list-ref items index))))
       (and (pair? (field item "menu"))
            (list "tray" (format #f "HEARTH_TRAY_MENU=~a\n~a" (field item "service") (field item "path"))))))
    ;; The panel leaves out the window an ordinary workspace already shows.
    (("ws" id "hit")
     (let* ((id (string->number id)) (workspace (find-workspace (state "hyprland") id)))
       (and workspace
            (>= (or (field workspace "windows") 0) (if (< id 0) 1 2))
            (list "workspace" (string-append "HEARTH_WORKSPACE=" (field workspace "name"))))))
    (("status" _) (let ((panel (key-panel key))) (and panel (list panel))))
    (_ #f)))

;;; Workspaces

(define (digits? text) (and (positive? (string-length text)) (string-every char-numeric? text)))

;; Slot ids top to bottom: 1..SHOWN, then every active, special or foreign
;; workspace outside that range, ordinary ones first.
(define (workspace-ids hypr monitor-name shown)
  (let* ((monitors (vector->items (field hypr "monitors")))
         (workspaces (vector->items (field hypr "workspaces")))
         (active (append-map (lambda (m)
                               (filter integer? (list (field m "active_workspace")
                                                      (field m "special_workspace"))))
                             monitors))
         (outside? (lambda (id) (or (< id 1) (> id shown))))
         (extra (delete-duplicates
                 (append (filter outside? active)
                         (filter-map (lambda (w)
                                       (let ((id (field w "id")))
                                         (and (outside? id)
                                              (or (equal? monitor-name (field w "monitor"))
                                                  (not (digits? (or (field w "name") ""))))
                                              id)))
                                     workspaces)))))
    (call-with-values (lambda () (partition positive? (sort extra <)))
      (lambda (ordinary special) (append (iota shown 1) ordinary special)))))

(define (find-workspace hypr id)
  (find (lambda (w) (equal? id (field w "id"))) (vector->items (field hypr "workspaces"))))

(define (occupied? workspace) (and workspace (positive? (or (field workspace "windows") 0))))

;; WORKSPACE-NAME -> class of its most recently focused window, from `clients`.
(define (workspace-classes clients)
  (define (rank client) (let ((r (field client "focusHistoryID"))) (if (and (integer? r) (>= r 0)) r 1000000)))
  (fold (lambda (client result)
          (let ((name (field (field client "workspace") "name")) (class (field client "class")))
            (if (and (string? name) (string? class) (not (string-null? class)) (not (assoc name result)))
                (acons name class result)
                result)))
        '()
        (sort (vector->items clients) (lambda (a b) (< (rank a) (rank b))))))

(define card-width 40)
(define card-height 60)
(define socket-size 22)
;; An active card's frame reaches 14 above its slot, and a socket to the foot of it.
(define slot-gap 20)

(define (slot-card-height id) (if (< id 0) card-width card-height))
;; Numbered cards keep room for a socket, so that they stay put as workspaces fill and empty.
(define (slot-extent hypr id)
  (+ (slot-card-height id)
     (if (or (>= id 0) (occupied? (find-workspace hypr id))) 10 0)))

;; Offsets of IDS from the top of the column, and its total height. The special
;; workspaces stand off from the ordinary ones.
(define (slot-offsets hypr ids)
  (let loop ((ids ids) (y 0) (previous 1) (result '()))
    (if (null? ids)
        (values (reverse result) (max 0 (- y slot-gap)))
        (let* ((id (car ids)) (y (if (and (< id 0) (> previous 0)) (+ y 8) y)))
          (loop (cdr ids) (+ y (slot-extent hypr id) slot-gap) id (cons y result))))))

;; ICON's logo alone in gold: its pixels fall into two colours, and the rarer is the logo.
(define (etch-icon icon)
  (let* ((rgba (assq-ref icon 'rgba)) (count (quotient (vector-length rgba) 4))
         (at (lambda (i channel) (vector-ref rgba (+ (* 4 i) channel))))
         (light (lambda (i) (+ (at i 0) (at i 1) (at i 2))))
         (solid (filter (lambda (i) (> (at i 3) 200)) (iota count)))
         (colour (lambda (i) (list (at i 0) (at i 1) (at i 2))))
         (gap (lambda (a b) (fold (lambda (p q sum) (+ sum (* (- p q) (- p q)))) 0 a b)))
         (mean (lambda (pixels default)
                 (if (null? pixels)
                     default
                     (map (lambda (channel)
                            (/ (fold (lambda (i sum) (+ sum (at i channel))) 0.0 pixels) (length pixels)))
                          '(0 1 2))))))
    (if (null? solid)
        icon
        (let loop ((pass 0)
                   (one (colour (reduce (lambda (i best) (if (< (light i) (light best)) i best)) #f solid)))
                   (two (colour (reduce (lambda (i best) (if (> (light i) (light best)) i best)) #f solid))))
          (call-with-values
              (lambda () (partition (lambda (i) (<= (gap (colour i) one) (gap (colour i) two))) solid))
            (lambda (ones twos)
              (if (< pass 6)
                  (loop (+ pass 1) (mean ones one) (mean twos two))
                  (let* ((ones? (< (length ones) (length twos)))
                         (logo (if ones? one two)) (ground (if ones? two one))
                         (axis (map - logo ground)) (span (max 1.0 (gap logo ground)))
                         (etched (make-vector (* 4 count) 0)))
                    (for-each
                     (lambda (i)
                       (let* ((along (/ (apply + (map (lambda (c g a) (* (- c g) a)) (colour i) ground axis)) span))
                              (shown (max 0.0 (min 1.0 (/ (- along 0.3) 0.45)))))
                         (vector-set! etched (* 4 i) 217)
                         (vector-set! etched (+ (* 4 i) 1) 192)
                         (vector-set! etched (+ (* 4 i) 2) 138)
                         (vector-set! etched (+ (* 4 i) 3) (inexact->exact (round (* shown (at i 3)))))))
                     (iota count))
                    (acons 'rgba etched (alist-delete 'rgba icon))))))))))

(define etched-icons (make-weak-key-hash-table))
(define (etched-icon icon)
  (or (hashq-ref etched-icons icon)
      (let ((etched (etch-icon icon))) (hashq-set! etched-icons icon etched) etched)))

(define (slot-nodes hypr monitor id classes icons x y s)
  (let* ((workspace (find-workspace hypr id))
         (monitors (vector->items (field hypr "monitors")))
         (me (find (lambda (m) (equal? monitor (field m "name"))) monitors))
         (holds? (lambda (m) (or (equal? id (field m "active_workspace"))
                                 (equal? id (field m "special_workspace")))))
         (active? (holds? me))
         (other (find (lambda (m) (and (not (equal? monitor (field m "name"))) (holds? m))) monitors))
         (name (or (field workspace "name") (number->string id)))
         (card-w (* card-width s)) (card-h (* (slot-card-height id) s))
         (key (lambda (part) (format #f "ws:~a:~a" id part))))
    (append
     (if (>= id 0)
         (let* ((heading (* 10 s))
                (w (* s (if active? 40 34))) (h (* w 3/2))
                (bx (+ x (/ (- card-w w) 2) (* -2 s)))
                (by (+ y (* s (if active? 2 7))))
                (top (- by heading))
                (cw (car deck-cell)) (ch (cdr deck-cell))
                (index (modulo (- id 1) deck-cards))
                (label (format #f "~@r" id))
                (focused? (and active? (eq? #t (field me "focused")))))
           (append
            (list (if active?
                      (asset-node (key "shadow") "card-shadow.png"
                                  (- bx (* 10 s)) (- top (* 10 s)) (+ w (* 20 s))
                                  (+ h heading (* 24 s)))
                      (asset-node (key "niche") "card-niche.png" (- bx (* 6 s)) (- top (* 6 s))
                                  (+ w (* 12 s)) (+ h heading (* 12 s)) #:tone (art-tone)))
                  ;; The numeral heads the card, as on a tarot card, clear of the figure.
                  (rect-node (key "heading") bx top w (+ heading (* 4 s))
                             (if focused? (wood 217 180 110) (wood 26 19 14))
                             `(radius . ,(f (* 3 s))))
                  (asset-node (key "deck") (if (or active? other) "cards.png" "cards-etched.png")
                              bx by w h
                              #:source (vector (* (remainder index deck-columns) cw)
                                               (* (quotient index deck-columns) ch) cw ch)
                              #:tone (and (not active?) (not other) (etched-tone)))
                  (if active?
                      (asset-node (key "frame") "card-frame.png" (- bx (* 6 s)) (- top (* 6 s))
                                  (+ w (* 12 s)) (+ h heading (* 12 s)) #:tone (art-tone))
                      (rect-node (key "frame") bx top w (+ h heading) clear
                                 `(radius . ,(f (* 3 s)))
                                 `(border . ((width . 1)
                                             (color . ,(wood 217 180 110 (if other 0.9 0.4))))))))
            (centred-text (key "number") label (+ bx (/ w 2)) (+ top (* 7.5 s)) (* 9 s)
                          (cond (focused? (wood 34 22 14)) ((or active? other) (wood 255 240 190))
                                (else (wood 214 184 122)))
                          #:family "Burl Numerals" #:weight 900)))
         (let* ((bare (if (string-prefix? "special:" name) (substring name 8) name))
                (icon (special-workspace-icon bare))
                (cx (+ x (/ card-w 2))) (cy (+ y (/ card-h 2))))
           (append
            (list (hollow-node (key "seal")
                               (if active? "special-seal-active.png" "special-seal-idle.png")
                               40 40 cx y #:s s))
            (if icon
                (icon-nodes (key "letter") icon cx cy (* 20 s) parchment #:filled? #t)
                (centred-text (key "letter")
                              (if (string-null? bare) "?" (string-upcase (substring bare 0 1)))
                              cx cy (* 20 s) parchment)))))
     (if (occupied? workspace)
         (let* ((sx (+ x (* 9 s))) (sy (+ y card-h (* -0.6 socket-size s)))
                (icon (assoc-ref icons (or (assoc-ref classes name) ""))))
           (append
            (list (asset-node (key "occupied") "socket.png" (- sx (* 1.375 s)) (- sy (* 1.375 s))
                              (* 24.75 s) (* 24.75 s) #:tone (art-tone)))
            (if (pair? icon)
                ;; At 16 a 48px icon halves exactly on a 1.5x output.
                (list `((key . ,(key "app")) (kind . "image")
                        (bounds . ,(box (+ sx (* 3 s)) (+ sy (* 3 s)) (* 16 s) (* 16 s)))
                        (image . ,(if active? icon (etched-icon icon)))
                        ,@(let ((tone (and (not active?) (etched-tone)))) (if tone `((tone . ,tone)) '()))))
                (centred-text (key "count") (number->string (field workspace "windows"))
                              (+ sx (* 11 s)) (+ sy (* 11 s)) (* 10 s) parchment))))
         '())
     (list (rect-node (key "hit") x y card-w (* s (slot-extent hypr id)) clear '(input . #t)
                      `(radius . ,(f (* 8 s))))))))

;;; Cards coming in and moving up

;; What each stack of the bar last drew, so that a new card grows in.
(define-record-type <bar-motion>
  (%make-bar-motion cards tray)
  bar-motion?
  (cards bar-motion-cards)
  (tray bar-motion-tray))

(define (make-bar-motion)
  (%make-bar-motion (make-arrivals #:shown? #t) (make-arrivals #:shown? #t)))

;; #t when the last scene held cards back and has to be drawn again.
(define (bar-motion-settle! motion)
  (let ((cards? (pk-arrivals-settle! (bar-motion-cards motion)))
        (tray? (pk-arrivals-settle! (bar-motion-tray motion))))
    (or cards? tray?)))

;; Each of SLOTS, a card's nodes, in a group over its entry in AREAS that grows in,
;; glides to a new place and fades out.  TRACKER is #f for a scene drawn once.
(define (moving-slots tracker keys areas slots)
  (let ((away (pk-arrive! tracker keys)))
    (map (lambda (key area nodes)
           (cons `((key . ,key) (kind . "group") (bounds . ,area)
                   ,@(cond ((member key away) '((scale . 0.0) (transitions . ((scale . 0)))))
                           ((and tracker (pk-motion?))
                            '((leave . 200)
                              (transitions . ((place . 200) (scale . 300)
                                              (easing . "out_cubic")))))
                           (else '())))
                 (map (lambda (node) (if (assq 'parent node) node (acons 'parent key node)))
                      nodes)))
         keys areas slots)))

(define (workspace-column hypr monitor classes icons cx top room width motion)
  (let ((ids (workspace-ids hypr monitor shown-workspaces)))
    (call-with-values (lambda () (slot-offsets hypr ids))
      (lambda (offsets content)
        ;; The first card's eye and the last seal's mount overhang the column.
        (let* ((head 14) (tail 8)
               (scale (max 0.65 (min 1 (/ (- room head tail) (max 1 content)))))
               (parent (lambda (node) (if (assq 'parent node) node (acons 'parent "workspace-cards" node)))))
          (append
           (list `((key . "workspace-view") (kind . "group") (bounds . ,(box 0 (- top head) width room))
                   (layout . ((overflow . "scroll") (height . ,(f room)))))
                 `((key . "workspaces") (kind . "group") (parent . "workspace-view")
                   (layout . ((width . ,(f width)) (height . ,(f (+ head tail (* scale content)))) (shrink . 0))))
                 ;; A group right under a laid-out one measures its nodes from its own corner,
                 ;; and the cards' are placed in the column.
                 '((key . "workspace-cards") (kind . "group") (parent . "workspaces")))
           (map parent
                (concatenate
                 (let ((tops (map (lambda (offset) (+ head (* scale offset))) offsets)))
                   (moving-slots (and motion (bar-motion-cards motion))
                                 (map (lambda (id) (format #f "ws:~a" id)) ids)
                                 (map (lambda (id y)
                                        (box (- cx (* 20 scale)) y (* card-width scale)
                                             (* scale (slot-extent hypr id))))
                                      ids tops)
                                 (map (lambda (id y)
                                        (slot-nodes hypr monitor id classes icons
                                                    (- cx (* 20 scale)) y scale))
                                      ids tops)))))))))))

;;; Lower stack, measured from the bottom edge

(define status-step 30)
(define status-bottom 80.5)
(define clock-height 178)
(define focus-height 78)
(define tray-step 36.4)

(define (tray-icon item)
  (let ((icon (or (field item "icon") (field item "attention_icon"))))
    (and (pair? icon)
         (let ((w (field icon "width")) (h (field icon "height")) (rgba (field icon "rgba")))
           (and (integer? w) (integer? h) (<= 1 w 256) (<= 1 h 256)
                (vector? rgba) (= (vector-length rgba) (* 4 w h))
                icon)))))

;; Apps whose tray bitmap is too small for the bar, by the start of their item's id.
(define tray-marks
  '(("Slack_status_icon" . "tray/slack.png") ("discord_status_icon" . "tray/discord.png")))
(define smallest-sharp-icon 40)

;; The colour of the dot an app painted on its white ICON, 'none when it is plain, or #f
;; for any other picture. Both apps put the dot in the right half.
(define (tray-dot icon)
  (let* ((width (field icon "width")) (rgba (field icon "rgba")) (count (quotient (vector-length rgba) 4)))
    (let loop ((i 0) (left width) (n 0) (r 0) (g 0) (b 0))
      (if (< i count)
          (let* ((at (* 4 i)) (red (vector-ref rgba at)) (green (vector-ref rgba (+ at 1)))
                 (blue (vector-ref rgba (+ at 2))))
            (if (and (> (vector-ref rgba (+ at 3)) 200)
                     (> (- (max red green blue) (min red green blue)) 90))
                (loop (+ i 1) (min left (remainder i width)) (+ n 1) (+ r red) (+ g green) (+ b blue))
                (loop (+ i 1) left n r g b)))
          (cond ((zero? n) 'none)
                ((>= left (* 0.4 width)) (painted (/ r n) (/ g n) (/ b n)))
                (else #f))))))

;; (ASSET . DOT) for an item drawn from its mark, DOT as `tray-dot` returns it, else #f.
(define (tray-mark item icon)
  (let ((mark (find (lambda (mark) (string-prefix? (car mark) (or (field item "id") ""))) tray-marks)))
    (and mark
         (< (max (field icon "width") (field icon "height")) smallest-sharp-icon)
         (let ((dot (tray-dot icon))) (and dot (cons (cdr mark) dot))))))

;; (INDEX ICON . MARK) for each drawable tray item, INDEX its place in the inventory.
(define (tray-entries tray)
  (let* ((items (vector->items (field tray "items")))
         (entries (filter-map (lambda (index item)
                                (let ((icon (tray-icon item)))
                                  (and icon (cons* index icon (tray-mark item icon)))))
                              (iota (length items)) items)))
    (take entries (min 6 (length entries)))))

(define (status-nodes icons cx first-y)
  (append-map
   (lambda (index entry)
     (match entry
       ((key panel icon filled? alert?)
        (let ((y (+ first-y (* index status-step))))
          (append
           (if panel (list (hit-node key (- cx 20) (- y 15) 40 status-step)) '())
           (match icon
             ((letter)
              (centred-text (string-append key ":icon") letter cx y 16 brass
                            #:family "DejaVu Sans Mono" #:weight 700))
             (_ (inlaid-icon-nodes (string-append key ":icon") icon cx y 20 (if alert? alert parchment-edge)
                            #:filled? filled?))))))))
   (iota (length icons)) icons))

(define (clock-nodes clock cx top)
  (match clock
    ((weekday day hour minute meridiem)
     (append
      (list (divider-node "clock:above" cx (- top 2))
            (divider-node "clock:below" cx (+ top clock-height 2)))
      (icon-nodes "clock:icon" "calendar_month" cx (+ top 16.5) 20 clock-ink)
      (centred-text "clock:weekday" weekday cx (+ top 41.5) 16 clock-ink)
      (centred-text "clock:day" day cx (+ top 67) 20 clock-ink)
      (list (rect-node "clock:rule" (- cx 15) (+ top 87) 30 1 (wood 0 0 0 0.8))
            (rect-node "clock:rule-lip" (- cx 15) (+ top 88) 30 1 (wood 190 145 98 0.35)))
      (centred-text "clock:hour" hour cx (+ top 106.5) 19 clock-ink #:spacing 1)
      (centred-text "clock:minute" minute cx (+ top 136.5) 19 clock-ink #:spacing 1)
      (centred-text "clock:meridiem" meridiem cx (+ top 163) 16 clock-ink)))))

(define (tray-picture-nodes key entry cx y)
  (match entry
    ((_ icon . #f)
     (list `((key . ,key) (kind . "image") (bounds . ,(box (- cx 10) (- y 10) 20 20))
             (image . ,(image-value icon)))))
    ((_ icon asset . dot)
     (cons (asset-node key asset (- cx 10) (- y 10) 20 20 #:tone (etched-tone))
           (if (eq? dot 'none)
               '()
               (list (rect-node (string-append key ":rim") (+ cx 2.5) (- y 11.5) 10 10 card-backing
                                '(radius . 5.0))
                     (rect-node (string-append key ":dot") (+ cx 4) (- y 10) 7 7 dot
                                '(radius . 3.5))))))))

(define (tray-nodes entries cx first-y motion)
  (let ((keys (map (lambda (entry) (format #f "tray:~a" (car entry))) entries))
        (tops (map (lambda (place) (+ first-y (* place tray-step))) (iota (length entries)))))
    (concatenate
     (moving-slots
      (and motion (bar-motion-tray motion))
      (map (lambda (key) (string-append key ":slot")) keys)
      (map (lambda (y) (box (- cx 22) (- y 22) 44 44)) tops)
      (map (lambda (key entry y)
             `(,@(tray-picture-nodes (string-append key ":icon") entry cx y)
               ,(rect-node key (- cx 18) (- y 18) 36 36 clear '(input . #t) '(radius . 18.0))))
           keys entries tops)))))

(define (focus-nodes state now-ms cx top)
  (let* ((pomodoro (field state "pomodoro"))
         (enabled? (eq? #t (field pomodoro "enabled")))
         (break? (eq? #t (field pomodoro "on-break")))
         (ink (if break? break-ink brass))
         (total (or (field pomodoro "total-seconds") 0))
         (remaining (if state (tasks-remaining-seconds state now-ms) 0))
         (left (if (and enabled? (positive? total)) (min 1 (/ remaining total)) 0))
         (frame (inexact->exact (round (* 24 left)))))
    (append
     (list (hit-node "focus" (- cx 19) top 38 focus-height))
     (centred-text "focus:label" (if break? "BREAK" "FOCUS") cx (+ top 13) 8.5 ink
                   #:family "DejaVu Sans" #:spacing 0.6)
     ;; timer-rings.png holds the ring's 25 steps at twice its logical size.
     (list (asset-node "focus:ring" "timer-rings.png" (- cx 18) (+ top 18) 36 36
                       #:source (vector (* 72 frame) (if break? 72 0) 72 72)
                       #:tone (art-tone #:light (if break? 'accent 'primary))))
     (icon-nodes "focus:icon" "schedule" cx (+ top 36) 20 clock-ink)
     (centred-text "focus:time" (cond ((not state) "–") (enabled? (duration-text remaining)) (else "OFF"))
                   cx (+ top 62) 10 clock-ink #:family "DejaVu Sans"))))

;;; Scene

(define (unavailable-nodes width message)
  (list (text-node "bar-unavailable" "Unavailable" 2 116 (- width 4) 24 8 (art-color 'accent)
                   #:overflow "wrap")
        (text-node "bar-message" message 4 142 (- width 8) 96 9 (art-color 'text) #:overflow "wrap")))

;; The strip left at the screen edge while the bar is hidden.
(define (hidden-nodes width height edge strip)
  (vector (rect-node "bar-reveal" (if (equal? edge "right") (- width strip) 0) 0 strip height
                     backdrop '(input . #t))))

;; The node vector for one output. SERVICES maps a hub service name to its
;; latest body, CLASSES a workspace name to a window class, ICONS a window class
;; to its image; CLOCK is a `clock-text` list; SETTINGS is what
;; `load-burl-settings` returned.
(define* (bar-nodes #:key monitor width height services (classes '()) (icons '()) (indicators '())
                    clock now-ms (edge "left") (settings '()) revealed? motion)
  (if (bar-hidden? settings services now-ms revealed?)
      (hidden-nodes width height edge (burl-setting settings '("border" "thickness") 10))
      (full-nodes monitor width height services classes icons indicators clock now-ms edge settings
                  motion)))

(define (full-nodes monitor width height services classes icons indicators clock now-ms edge settings
                    motion)
  (let* ((state (lambda (name) (bar-envelope-state (assoc-ref services name) now-ms)))
         (hypr (state "hyprland"))
         (cx (/ width 2))
         (status (status-icons services now-ms indicators settings))
         (status-y (- height status-bottom (* status-step (max 0 (- (length status) 1)))))
         (clock-top (- status-y 53.5 clock-height))
         (tray (tray-entries (state "tray")))
         (tray-y (- clock-top 35 (* tray-step (max 0 (- (length tray) 1)))))
         (focus-top (if (null? tray) (- clock-top 24 focus-height) (- tray-y 30 focus-height)))
         (top 123.5)
         (panel-top (- focus-top 20))
         (problem
          (cond ((not hypr) "Awaiting compositor state")
                ((not (find (lambda (m) (equal? monitor (field m "name")))
                            (vector->items (field hypr "monitors"))))
                 "Selected monitor is not present; workspace state is unavailable")
                (else #f))))
    (list->vector
     (append
      ;; A bar that can hide must see the pointer over its gaps too.
      (list (rect-node "bar-bg" 0 0 width height backdrop
                       (cons 'input (if (bar-hidden? settings services now-ms #f) #t "wheel")))
            ;; Bark catches less of the accent than gilding does.
            (asset-node "bar-trunk" "trunk-strip.png" 0 0 width height
                        #:tone (art-tone #:light 'text-muted #:strength 0.7))
            (asset-node "bar-owl" "companions.png" (- cx 17.3) 30 34.6 53.04
                        #:source (vector 0 140 313 480)
                        #:extra '((input . #t) (states . ((hover . ((offset . #(0.0 -2.0)))))))))
      (if problem
          (unavailable-nodes width problem)
          (workspace-column hypr monitor classes icons cx top (max 80 (- panel-top top)) width
                            motion))
      (panel-nodes cx panel-top (- height 34))
      (focus-nodes (state "burl-tasks") now-ms cx focus-top)
      (tray-nodes tray cx tray-y motion)
      (clock-nodes clock cx clock-top)
      (status-nodes status cx status-y)))))

;;; Runtime

(define tick-hooks '())
(define (bar-add-tick-hook! hook) (set! tick-hooks (append tick-hooks (list hook))))

(define (log-line fmt . args)
  (apply format (current-error-port) (string-append "bar: " fmt "\n") args))

(define subscribed-services
  '("hyprland" "audio" "network" "bluetooth" "tray" "upower" "syncthing" "burl-tasks" "burl-system"
    "burl-session"))

;; The focused keyboard's layout code from `j/devices`, or #f.
(define (keyboard-layout devices)
  (let* ((keyboards (vector->items (field devices "keyboards")))
         (keyboard (or (find (lambda (k) (eq? #t (field k "main"))) keyboards)
                       (and (pair? keyboards) (car keyboards))))
         (codes (string-split (or (field keyboard "layout") "") #\,))
         (index (field keyboard "active_layout_index")))
    (and (exact-integer? index) (< -1 index (length codes))
         (let ((code (string-trim-both (car (string-split (list-ref codes index) #\()))))
           (and (not (string-null? code)) code)))))

;; How long the pointer may be gone before a revealed bar hides again.
(define reveal-linger-ms 300)

(define (registered-panels root)
  (let ((path (string-append root "/panels.json")))
    (if (file-exists? path)
        (map car (call-with-input-file path json->scm))
        '())))

(define (reap-children! children)
  (filter (lambda (pid)
            (catch 'system-error
              (lambda () (eqv? 0 (car (waitpid pid WNOHANG))))
              (lambda _ #f)))
          children))

(define (spawn-panel! bin root name anchor extra-environment hover?)
  (spawn (string-append bin "/hearth")
         `("hearth" "panel" ,name ,@(if anchor (cons "--anchor" anchor) '())
           ,@(if hover? '("--hover") '()) "--config" ,root)
         #:environment (append (if anchor
                                   (list (string-append "BURL_PANEL_ANCHOR=" (string-join anchor " ")))
                                   '())
                               extra-environment
                               (filter (lambda (entry) (not (string-prefix? "HEARTH_PANEL_ANCHOR=" entry)))
                                       (environ)))
         #:input (open-input-file "/dev/null")))

;; Looks window classes up one at a time in the background. REQUEST! queues a
;; class, POLL! returns (CLASS . IMAGE-or-none) once a lookup has finished.
(define (make-class-icons bin)
  (let ((queue '()) (job #f))
    (define (start! class)
      (set! job (cons class (start-job (string-append bin "/hearth-desktop")
                                       (list "hearth-desktop" "--class-icon" class)))))
    (define (image-in text)
      (let ((image (field (false-if-exception (json-string->scm text)) "icon")))
        (if (pair? image) (image-value image) 'none)))
    (values
     (lambda (class) (set! queue (append queue (list class))))
     (lambda ()
       (cond
        (job (match job
               ((class . process)
                (let ((result (poll-job process)))
                  (and result
                       (begin
                         (set! job #f)
                         (cons class (if (pair? result) (image-in (car result)) 'none))))))))
        ((pair? queue)
         (let ((class (car queue)))
           (set! queue (cdr queue))
           (catch #t (lambda () (start! class) #f)
             (lambda (key . args)
               (log-line "cannot look up the icon of ~a: ~a" class key)
               (cons class 'none)))))
        (else #f))))))

(define (monitor-record name)
  (let ((monitors (hypr-monitors)))
    (and monitors (find (lambda (m) (equal? name (assoc-ref m "name"))) monitors))))

;; Whether the pointer is over the open popout. A popout that does not answer
;; does not hold itself open.
(define (pointer-in-popout?)
  (let* ((path (string-append (or (getenv "XDG_RUNTIME_DIR") "") "/hearth/panel/control.sock"))
         (reply (hypr-request "{\"command\":\"status\"}\n" #:path path #:timeout-ms 100 #:line? #t)))
    (eq? #t (field (and reply (false-if-exception (json-string->scm reply))) "pointer"))))

;; The popout anchor beside the bar on EDGE for a control at Y with HEIGHT.
(define (control-anchor monitor edge width y height)
  (let* ((record (monitor-record monitor))
         (size (and record (monitor-logical-size record))))
    (and size
         (cons monitor
               (cons edge
                     (map (lambda (v) (number->string (f v)))
                          (list (if (equal? edge "right") (max 0 (- (car size) width)) 0)
                                y width height)))))))

(define (parse-arguments args)
  (let loop ((args args) (socket #f) (bin #f) (config #f))
    (match args
      (("--ui-socket" value . rest) (loop rest value bin config))
      (("--bin" value . rest) (loop rest socket value config))
      (("--config" value . rest) (loop rest socket bin value))
      (("--" monitor) (list socket bin config monitor default-thickness default-edge))
      (("--" monitor thickness) (list socket bin config monitor (string->number thickness) default-edge))
      (("--" monitor thickness (and edge (or "left" "right")))
       (list socket bin config monitor (string->number thickness) edge))
      (_ (error "Usage: bar.scm --ui-socket S --bin DIR --config DIR -- MONITOR [THICKNESS [left|right]]"
                args)))))

(define* (run-bar socket bin root monitor #:optional (thickness default-thickness) (edge default-edge))
  (let* ((hub (make-hub-client #:label (string-append "bar-" monitor)))
         (services (map (lambda (name) (cons name #f)) subscribed-services))
         (known (registered-panels root))
         (children '())
         (classes '()) (icons '()) (windows-polled-at 0) (clock (clock-text (current-time))) (second #f)
         (drawn #()) (places '())
         (motion (make-bar-motion))
         (indicators '()) (indicators-polled-at 0)
         (hover (make-hover)) (hover-y 0) (popout #f) (after-popout #f) (clicked #f)
         (brightness (make-brightness monitor))
         (width thickness) (height 1080) (connection #f) (dirty? #t) (pinged-at 0)
         (retry-at 0) (viewport? #f)
         (settings (load-burl-settings)) (revealed? #f) (left-at #f))
    (define-values (request-icon! poll-icons!) (make-class-icons bin))
    (define (now) (panel-monotonic-ms))
    (define (scene)
      (set! drawn (bar-nodes #:monitor monitor #:width width #:height height #:services services
                             #:classes classes #:icons icons #:clock clock #:edge edge
                             #:indicators indicators #:now-ms (panel-wall-ms)
                             #:settings settings #:revealed? revealed? #:motion motion))
      (publish-places!)
      drawn)
    (define (publish-places!)
      (let* ((hypr (field (assoc-ref services "hyprland") "state"))
             (next (card-places drawn
                                (lambda (id)
                                  (let ((name (field (find-workspace hypr id) "name")))
                                    (cond ((string? name) name)
                                          ((positive? id) (number->string id))
                                          (else #f)))))))
        (unless (equal? next places)
          (set! places next)
          (places-write! monitor next))))
    ;; How much of the output the bar's surface should keep from windows.
    (define (surface-data)
      `((late_gestures . #t)
        (exclusive_zone . ,(if (bar-hidden? settings services (panel-wall-ms) #f)
                               (burl-setting settings '("border" "thickness") 10)
                               thickness))))
    (define (target-of key)
      (hover-target key services (panel-wall-ms) settings))
    (define (drawn-bounds key)
      (let ((node (find (lambda (n) (equal? key (assq-ref n 'key))) (vector->list drawn))))
        (and node (assq-ref node 'bounds))))
    (define (anchor-for key)
      (let ((bounds (drawn-bounds key)))
        (and bounds
             (let ((h (vector-ref bounds 3)))
               ;; A workspace card moves with its column's scrolling, which only
               ;; the renderer knows, so its popout goes beside the pointer.
               (control-anchor monitor edge width
                               (if (string-prefix? "ws:" key)
                                   (max 0 (- hover-y (/ h 2)))
                                   (vector-ref bounds 1))
                               h)))))
    (define (update-windows!)
      (let ((clients (hypr-json "clients")))
        (when (vector? clients)
          (let ((next (workspace-classes clients)))
            (unless (equal? next classes)
              (set! classes next) (set! dirty? #t)
              (for-each (lambda (class)
                          (when (and (not (assoc class icons)) (< (length icons) max-class-icons))
                            (set! icons (acons class 'pending icons))
                            (request-icon! class)))
                        (delete-duplicates (map cdr next))))))))
    (define (set-service! name envelope)
      (unless (equal? envelope (assoc-ref services name))
        (set! services (assoc-set! services name envelope))
        (set! dirty? #t)))
    (define (handle-hub-event! event)
      (let ((type (field event "type")) (name (field event "service")))
        (cond ((and (equal? type "observation") (assoc name services))
               (set-service! name (field event "body")))
              ((and (equal? type "unavailable") (assoc name services))
               (set-service! name #f)))))
    ;; The process id of the opened panel, or #f.
    (define* (launch! name anchor env #:key hover?)
      (set! children (reap-children! children))
      (cond ((not (member name known)) (log-line "panel ~a is not registered in panels.json" name) #f)
            ((>= (length children) max-panel-children) (log-line "panel launch limit reached") #f)
            (else (catch #t
                    (lambda ()
                      (let ((pid (spawn-panel! bin root name anchor env hover?)))
                        (set! children (cons pid children))
                        pid))
                    (lambda (key . args) (log-line "cannot launch ~a: ~a ~s" name key args) #f)))))
    ;; POPOUT is (PID . TARGET) of the open hover popout, TARGET as `hover-target`
    ;; returns it; CLICKED the process of the last panel a click opened.
    (define (close-popout!)
      (when popout
        (hover-closing! hover)
        (kill (car popout) SIGTERM)))
    ;; A click keeps the hover popout it asks for, and closes it when clicked again.
    (define (open-panel! key target)
      (let ((anchor (anchor-for key)))
        (define (open!) (set! clicked (launch! (car target) anchor (cdr target))))
        (hover-quiet! hover (now))
        (cond ((not popout) (open!))
              ((not (and (equal? key (hover-open hover)) (equal? target (cdr popout))))
               (set! after-popout open!) (close-popout!))
              ((hover-pinned? hover) (close-popout!))
              (else (hover-pin! hover)))))
    (define (step-hover!)
      (when (and popout (not (memv (car popout) children)))
        (set! popout #f)
        (hover-closed! hover (now))
        (when after-popout
          (let ((open! after-popout)) (set! after-popout #f) (open!))))
      (when (and clicked (not (memv clicked children)))
        (set! clicked #f)
        (hover-quiet! hover (now) 500))
      (let ((target target-of))
        (case (hover-step! hover (now) target pointer-in-popout?)
          ((open)
           (let* ((key (hover-open hover)) (target (target key)) (anchor (anchor-for key))
                  (pid (and anchor (launch! (car target) anchor (cdr target) #:hover? #t))))
             (if pid (set! popout (cons pid target)) (hover-closed! hover (now)))))
          ((close) (close-popout!)))))
    (define* (activate-workspace! id #:key bring?)
      (let* ((hypr (bar-envelope-state (assoc-ref services "hyprland") (panel-wall-ms)))
             (workspace (and hypr (find-workspace hypr id)))
             (name (and workspace (field workspace "name")))
             (special (and (< id 0) (string-prefix? "special:" (or name ""))
                           (substring name 8))))
        (when hypr
          (unless (hypr-dispatch! (hypr-workspace-commands monitor id special #:bring? bring?))
            (log-line "compositor refused workspace ~a" id)))))
    (define (step-workspace! direction)
      (let* ((hypr (bar-envelope-state (assoc-ref services "hyprland") (panel-wall-ms)))
             (me (find (lambda (m) (equal? monitor (field m "name")))
                       (vector->items (field hypr "monitors"))))
             (active (field me "active_workspace")) (special (field me "special_workspace"))
             (next (and (integer? active) (max 1 (min shown-workspaces (+ active direction))))))
        ;; Scrolling first puts an open special workspace away.
        (cond ((and (integer? special) (negative? special)) (activate-workspace! special))
              ((and next (not (= next active))) (activate-workspace! next)))))
    (define (step-volume! target direction)
      (set! children (reap-children! children))
      (when (< (length children) max-panel-children)
        (set! children
              (cons (spawn "wpctl" (list "wpctl" "set-volume" "-l" "1.0" target
                                         (format #f "~a%~a" level-step (if (positive? direction) "-" "+")))
                           #:search-path? #t)
                    children))))
    (define (tray-item index)
      (let* ((tray (bar-envelope-state (assoc-ref services "tray") (panel-wall-ms)))
             (items (vector->items (field tray "items"))))
        (values tray (and index (< index (length items)) (list-ref items index)))))
    ;; A click on the tray opens its menu even with hover popouts off.
    (define (open-tray-menu! key)
      (let ((target (hover-target key services (panel-wall-ms))))
        (when target (open-panel! key target))))
    (define (activate-tray! key index)
      (call-with-values (lambda () (tray-item index))
        (lambda (tray item)
          (cond
           ((not item) #f)
           ((and (eq? #t (field item "item_is_menu")) (field item "menu")) (open-tray-menu! key))
           (else
            (let* ((record (monitor-record monitor))
                   (size (and record (monitor-logical-size record)))
                   (bar-x (if (and size (equal? edge "right")) (- (car size) width) 0))
                   (bounds (drawn-bounds key))
                   (at (lambda (origin offset extent)
                         (inexact->exact (round (+ (or (and record (assoc-ref record origin)) 0)
                                                   offset (/ extent 2)))))))
              (when bounds
                (hub-client-action!
                 hub "tray"
                 `((session . ,(field tray "session")) (service . ,(field item "service"))
                   (owner . ,(field item "owner")) (path . ,(field item "path"))
                   (action . ((action . "activate")
                              (x . ,(at "x" (+ bar-x (vector-ref bounds 0)) (vector-ref bounds 2)))
                              (y . ,(at "y" (vector-ref bounds 1) (vector-ref bounds 3))))))))))))))
    (define (activate! key)
      (match (string-split key #\:)
        (("ws" id "hit")
         (hover-quiet! hover (now))
         (close-popout!)
         (activate-workspace! (string->number id) #:bring? #t))
        (("tray" index) (activate-tray! key (string->number index)))
        (_ (let ((panel (key-panel key))) (when panel (open-panel! key (list panel)))))))
    (define (open-context! key)
      (match (string-split key #\:)
        (("tray" _) (open-tray-menu! key))
        (_ #f)))
    ;; Touchpads report fractions of a wheel step; whole steps act.
    (define scrolled 0)
    (define (scroll! key steps y)
      (define (in-workspaces?)
        (let ((view (drawn-bounds "workspace-view")))
          (and view (<= (vector-ref view 1) y (+ (vector-ref view 1) (vector-ref view 3))))))
      (set! scrolled (+ scrolled steps))
      (when (>= (abs scrolled) 1)
        (let ((direction (if (positive? scrolled) 1 -1)))
          (set! scrolled 0)
          (let ((on? (lambda (action) (bar-setting settings #t "scrollActions" action))))
            (cond ((in-workspaces?) (when (on? "workspaces") (step-workspace! direction)))
                  ((equal? key "status:sink") (step-volume! "@DEFAULT_AUDIO_SINK@" direction))
                  ((equal? key "status:source") (step-volume! "@DEFAULT_AUDIO_SOURCE@" direction))
                  ((< y (/ height 2))
                   (when (on? "volume") (step-volume! "@DEFAULT_AUDIO_SINK@" direction)))
                  ((on? "brightness")
                   (brightness-step! brightness (* direction (- level-step)))))))))
    (define (pointer-entered! key)
      (set! left-at #f)
      (when (and (equal? key "bar-reveal") (bar-setting settings #t "showOnHover"))
        (set! revealed? #t) (set! dirty? #t)))
    (define (conceal!)
      (when (and revealed? left-at (not popout) (>= (- (now) left-at) reveal-linger-ms))
        (set! revealed? #f) (set! dirty? #t)))
    (define (handle-ui-message! message)
      (when (getenv "BURL_BAR_TRACE")
        (log-line "ui ~a ~a" (field message "type") (or (field message "status") (field message "connected") "")))
      (cond
       ((and (equal? (field message "type") "ack") (equal? (field message "status") "rejected"))
        (log-line "scene rejected: ~a" (field message "reason"))
        ;; Patches after a rejected baseline never apply; start a new epoch.
        (when (eqv? 1 (field message "seq")) (disconnect-ui!)))
       ((equal? (field message "type") "viewport")
        (let ((w (field message "width")) (h (field message "height")))
          (when (and (real? w) (real? h) (> w 0) (> h 0))
            (unless (and (= w width) (= h height) viewport?) (set! dirty? #t))
            (set! width w) (set! height h) (set! viewport? #t))))
       ((and (equal? (field message "type") "input")
             (equal? (field message "channel") channel)
             (equal? (field message "epoch") (ui-epoch connection))
             (member (field message "event") '("hover_enter" "hover_leave")))
        ;; Reported once, so it counts even when the scene has moved on.
        (let ((key (field message "key")))
          (if (equal? (field message "event") "hover_leave")
              (begin (set! left-at (now)) (hover-leave! hover key))
              (begin (set! hover-y (field message "y"))
                     (hover-enter! hover key (now))
                     (pointer-entered! key)))))
       ((and (equal? (field message "type") "input")
             (equal? (field message "channel") channel)
             (equal? (field message "epoch") (ui-epoch connection))
             ;; Each wheel step redraws the bar, so the next one names an older scene.
             (or (equal? (field message "event") "scroll")
                 (and (equal? (field message "seq") (ui-applied-seq connection))
                      (equal? (field message "seq") (ui-seq connection)))))
        (catch #t
          (lambda ()
            (let ((key (field message "key")))
              (match (field message "event")
                ("activate" (activate! key))
                ("context" (open-context! key))
                ("scroll" (scroll! key (or (field message "steps_y") 0) (field message "y")))
                (_ #f))))
          (lambda (key . args) (log-line "input failed: ~a ~s" key args))))))
    (define (disconnect-ui!)
      (when connection (ui-close! connection))
      (hover-leave! hover (hover-key hover))
      (set! left-at (now))
      (set! connection #f) (set! retry-at (+ (now) 500)))
    (define (pump-ui!)
      (catch #t
        (lambda ()
          (when (and (not connection) (>= (now) retry-at))
            (set! connection (make-ui-client socket channel (scene) (surface-data)))
            (ui-connect! connection) (set! dirty? #f) (set! pinged-at (now)))
          (when connection
            (let drain ()
              (let ((message (ui-receive connection #:timeout 0)))
                (when message
                  (handle-ui-message! message)
                  (when connection (drain)))))
            (when (and connection (>= (- (now) pinged-at) ping-interval-ms))
              (ui-send! connection '((type . "ping"))) (set! pinged-at (now)))
            ;; Only once the held-back scene is applied, or there is nothing to glide from.
            (when (and connection (not dirty?) (= (ui-applied-seq connection) (ui-seq connection))
                       (bar-motion-settle! motion))
              (set! dirty? #t))
            (when (and connection dirty? (= (ui-applied-seq connection) (ui-seq connection)))
              (set! dirty? #f)
              (ui-sync! connection (scene) #:data (surface-data)))))
        (lambda (key . args)
          (when (memq key '(quit interrupt)) (apply throw key args))
          (log-line "renderer connection lost: ~a ~s" key args)
          (disconnect-ui!))))
    (for-each (lambda (name) (hub-client-subscribe! hub name)) subscribed-services)
    (define (step!)
      (for-each handle-hub-event! (hub-client-poll! hub))
      (let ((wall (panel-wall-ms)))
        (let ((found (poll-icons!)))
          (when found (set! icons (assoc-set! icons (car found) (cdr found))) (set! dirty? #t)))
        (when (>= (- (now) windows-polled-at) windows-interval-ms)
          (set! windows-polled-at (now))
          (update-windows!)
          (let ((next (load-burl-settings)))
            (unless (equal? next settings) (set! settings next) (set! dirty? #t)))
          ;; Until the renderer reports a viewport the output's height is the bar's.
          (let* ((record (and (not viewport?) (monitor-record monitor)))
                 (size (and record (monitor-logical-size record))))
            (when (and size (not (= (cdr size) height)))
              (set! height (cdr size)) (set! dirty? #t))))
        (when (>= (- (now) indicators-polled-at) indicators-interval-ms)
          (set! indicators-polled-at (now))
          (let* ((layout (and (bar-setting settings #f "status" "showKbLayout")
                              (keyboard-layout (hypr-json "devices"))))
                 (next (append (if layout `((layout . ,layout)) '()) (or (hypr-indicators) '()))))
            (unless (equal? next indicators) (set! indicators next) (set! dirty? #t))))
        (let ((text (clock-text (quotient wall 1000))))
          (unless (equal? text clock) (set! clock text) (set! dirty? #t)))
        (let ((seconds (quotient wall 1000)))
          (unless (eqv? seconds second) (set! second seconds)
                  (when (bar-envelope-state (assoc-ref services "burl-tasks") wall) (set! dirty? #t)))))
      (when (theme-poll! (now)) (set! dirty? #t))
      (for-each (lambda (hook) (hook)) tick-hooks)
      (pump-ui!)
      (set! children (reap-children! children))
      (step-hover!)
      (conceal!)
      (brightness-tick! brightness)
      (let* ((ports (filter-map identity
                                (list (and connection (ui-port connection))
                                      (hub-client-read-port hub))))
             (write-ports (filter-map identity (list (hub-client-write-port hub))))
             (hub-wait (hub-client-timeout hub))
             (wait-ms (min 100 (or hub-wait 100) (or (hover-wait hover (now)) 100))))
        (select ports write-ports '() (quotient wait-ms 1000) (* 1000 (remainder wait-ms 1000)))))
    (dynamic-wind
      (lambda () #t)
      (lambda () (let loop () (step!) (loop)))
      ;; Nothing else would close a popout that only follows the pointer.
      close-popout!)))

(define (bar-main args)
  (setvbuf (current-error-port) 'line)
  (sigaction SIGPIPE SIG_IGN)
  (sigaction SIGTERM (lambda (_) (throw 'quit 0)))
  (sigaction SIGINT (lambda (_) (throw 'quit 0)))
  (match (parse-arguments args)
    ((socket bin config monitor thickness edge)
     (let ((root (canonicalize-path config)))
       (config-load! root)
       (setenv "HEARTH_BIN" bin)
       (unless (getenv "HEARTH_ICON_THEME")
         (let ((theme (getenv "QS_ICON_THEME"))) (when theme (setenv "HEARTH_ICON_THEME" theme))))
       (catch 'quit (lambda () (run-bar socket bin root monitor thickness edge)) (lambda _ #f))))))
