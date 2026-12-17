(define-module (burl bar)
  #:use-module (hearth ui)
  #:use-module (hearth hub-client)
  #:use-module (hearth config)
  #:use-module (burl hypr-ipc)
  #:use-module (burl panel-kit)
  #:use-module (json)
  #:use-module (ice-9 format)
  #:use-module (ice-9 match)
  #:use-module (srfi srfi-1)
  #:use-module (srfi srfi-13)
  #:export (bar-nodes bar-envelope-state control-specs control-panel clock-text
            tasks-remaining-seconds workspace-ids bar-add-tick-hook! bar-main run-bar))

;; The woodland bar: a hub client drawing one output's workspaces, live status
;; and the controls that open popouts. Hearth supplies the layer renderer; this
;; controller owns the scene and its liveness ping.

(define shown-workspaces 7)
(define control-area-height 328)
(define window-title-y 88.0)
(define tray-row-y (+ window-title-y 14))
(define max-envelope-age-ms 15000)
(define ping-interval-ms 250)
(define active-window-interval-ms 1000)
(define max-panel-children 8)
(define channel "bar")
;; `hearth bar` passes neither its thickness nor its edge to the controller, so
;; these defaults must match its own; a controller started by `hearth run` may
;; append both after the monitor.
(define default-thickness 60)
(define default-edge "left")
(define asset-prefix "woodland/")

(define (f x) (exact->inexact x))
(define (box x y w h) (vector (f x) (f y) (f w) (f h)))
(define (linear v)
  (let ((v (/ v 255.0)))
    (if (<= v 0.04045) (/ v 12.92) (expt (/ (+ v 0.055) 1.055) 2.4))))
(define* (srgb r g b #:optional (alpha 1.0))
  (vector (linear r) (linear g) (linear b) alpha))

(define ink (srgb 243 231 201))
(define ink-dim (srgb 217 195 145))
(define backdrop (srgb 15 11 8))
(define deck-backing (srgb 47 33 23))
(define control-fill (vector 0.08 0.06 0.045 0.88))
(define control-hover (vector 0.15 0.11 0.08 0.94))
(define control-rule (vector 0.52 0.42 0.29 0.55))
(define tag-fill (vector 0.008 0.006 0.012 0.87))
(define clear (vector 0.0 0.0 0.0 0.0))

(define deck-columns 5)
(define deck-rows 2)
(define deck-size '(1619 . 971))

(define (rect-node key x y w h color . extra)
  `((key . ,key) (kind . "rect") (bounds . ,(box x y w h)) (color . ,color) ,@extra))

(define* (text-node key text x y w h size color #:key (overflow "clip"))
  `((key . ,key) (kind . "text") (bounds . ,(box x y w h)) (text . ,text)
    (font_size . ,(f size)) (color . ,color) (overflow . ,overflow)))

(define* (asset-node key name x y w h #:key source)
  `((key . ,key) (kind . "image") (bounds . ,(box x y w h))
    (image . ((asset . ,(string-append asset-prefix name))))
    ,@(if source `((source . ,source)) '())))

(define (field object key) (and (pair? object) (let ((e (assoc key object))) (and e (cdr e)))))
(define (vector->items v) (if (vector? v) (vector->list v) '()))
(define (compact text limit) (if (> (string-length text) limit) (substring text 0 limit) text))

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

(define (tasks-remaining-seconds state now-ms)
  (let* ((pomodoro (field state "pomodoro"))
         (remaining (or (field pomodoro "remaining-seconds") 0)))
    (if (and (eq? #t (field pomodoro "enabled"))
             (or (eq? #t (field pomodoro "clocked-in")) (eq? #t (field pomodoro "on-break"))))
        (max 0 (- remaining (max 0 (inexact->exact
                                    (floor (- (/ now-ms 1000.0) (field state "generated_at")))))))
        remaining)))

(define (duration-text seconds)
  (format #f "~2,'0d:~2,'0d" (quotient seconds 60) (remainder seconds 60)))

(define weekdays #("Sun" "Mon" "Tue" "Wed" "Thu" "Fri" "Sat"))
;; (DATE . TIME) for the local wall clock at EPOCH-SECONDS.
(define (clock-text epoch-seconds)
  (let ((tm (localtime epoch-seconds)))
    (cons (format #f "~a ~a" (vector-ref weekdays (tm:wday tm)) (tm:mday tm))
          (format #f "~2,'0d:~2,'0d" (tm:hour tm) (tm:min tm)))))

(define (network-label state)
  (if state
      ;; NetworkManager also activates "lo" and virtual bridges (libvirt's
      ;; virbr*), which sort first and say nothing about the uplink.
      (let* ((activated (filter (lambda (c) (and (equal? "activated" (field c "state"))
                                                 (not (equal? "loopback" (field c "connection_type")))))
                                (vector->items (field state "active_connections"))))
             (active (or (find (lambda (c) (member (field c "connection_type")
                                                   '("802-11-wireless" "802-3-ethernet")))
                               activated)
                         (and (pair? activated) (car activated)))))
        (if active (compact (or (field active "id") "Net") 10) "Net"))
      "Net ?"))

(define (audio-label state)
  (if state
      (let* ((sink-name (field (field state "defaults") "sink"))
             (sink (find (lambda (n) (and (equal? "sink" (field n "kind")) (eq? #t (field n "ready"))
                                          (equal? sink-name (field n "name"))))
                         (vector->items (field state "nodes"))))
             (volumes (and sink (let ((v (vector->items (field sink "channel_volumes_linear"))))
                                  (and (pair? v) v)))))
        (cond ((not sink) "Audio")
              ((eq? #t (field sink "mute")) "Mute")
              (volumes
               (format #f "~a%" (inexact->exact
                                 (round (* 100 (/ (fold + 0 (map (lambda (v) (expt (max 0 v) 1/3)) volumes))
                                                  (length volumes)))))))
              (else "Audio")))
      "Audio ?"))

(define (bluetooth-label state)
  (if state
      (format #f "BT ~a" (count (lambda (d) (eq? #t (field d "connected")))
                                (vector->items (field state "devices"))))
      "BT ?"))

(define (battery-label state)
  (if state
      (let ((display (field state "display")))
        (if (equal? "absent" (field display "presence"))
            "AC"
            (let ((charge (field display "charge")))
              (match (field charge "kind")
                ("percentage" (format #f "~a%" (inexact->exact (round (field charge "value")))))
                ("coarse" (let ((level (or (field charge "level") "?")))
                            (string-append (string-upcase (substring level 0 1)) (substring level 1))))
                (_ "Battery ?")))))
      "Bat ?"))

(define (tray-label state)
  (if state (format #f "Tray ~a" (vector-length (or (field state "items") #()))) "Tray ?"))

(define (tasks-label state now-ms)
  (let ((pomodoro (field state "pomodoro")))
    (cond ((not state) "Tasks ?")
          ((and (eq? #t (field pomodoro "enabled"))
                (or (eq? #t (field pomodoro "clocked-in")) (eq? #t (field pomodoro "on-break"))))
           (duration-text (tasks-remaining-seconds state now-ms)))
          (else "Tasks"))))

;; (KIND PANEL SERVICE LABEL-PROCEDURE): the controls top to bottom. PANEL is
;; the name `hearth panel` opens; SERVICE selects the state LABEL-PROCEDURE reads.
(define control-specs
  `((apps "apps" #f ,(lambda _ "Apps"))
    (windows "windows" #f ,(lambda _ "Win"))
    (network "network" "network" ,(lambda (s now) (network-label s)))
    (audio "audio" "audio" ,(lambda (s now) (audio-label s)))
    (media "media" #f ,(lambda _ "Media"))
    (bluetooth "bluetooth" "bluetooth" ,(lambda (s now) (bluetooth-label s)))
    (notifications "notifications" #f ,(lambda _ "Notif"))
    (tray "tray" "tray" ,(lambda (s now) (tray-label s)))
    (display "display" #f ,(lambda _ "Screen"))
    (capture "capture" #f ,(lambda _ "Capture"))
    (battery "dashboard" "upower" ,(lambda (s now) (battery-label s)))
    (tasks "dashboard" "burl-tasks" ,tasks-label)))

(define (control-panel kind)
  (let ((spec (assq kind control-specs))) (and spec (cadr spec))))

;;; Workspaces

(define (digits? text) (and (positive? (string-length text)) (string-every char-numeric? text)))

;; Slot ids top to bottom: 1..SHOWN, then every active, special or foreign
;; workspace outside that range, ascending.
(define (workspace-ids hypr monitor-name shown)
  (let* ((monitors (vector->items (field hypr "monitors")))
         (workspaces (vector->items (field hypr "workspaces")))
         (active (append-map (lambda (m)
                               (filter integer? (list (field m "active_workspace")
                                                      (field m "special_workspace"))))
                             monitors))
         (outside? (lambda (id) (or (< id 1) (> id shown))))
         (extra (append (filter outside? active)
                        (filter-map (lambda (w)
                                      (let ((id (field w "id")))
                                        (and (outside? id)
                                             (or (equal? monitor-name (field w "monitor"))
                                                 (not (digits? (or (field w "name") ""))))
                                             id)))
                                    workspaces))))
    (append (iota shown 1) (sort (delete-duplicates extra) <))))

(define (find-workspace hypr id)
  (find (lambda (w) (equal? id (field w "id"))) (vector->items (field hypr "workspaces"))))

(define (slot-extent hypr id)
  (let ((w (find-workspace hypr id)))
    (+ (if (< id 0) 40 60) (if (and w (positive? (or (field w "windows") 0))) 25 12))))

(define (slot-nodes hypr monitor id x y slot-scale active-ids)
  (let* ((s slot-scale)
         (workspace (find-workspace hypr id))
         (monitors (vector->items (field hypr "monitors")))
         (me (find (lambda (m) (equal? monitor (field m "name"))) monitors))
         (holds? (lambda (m) (or (equal? id (field m "active_workspace"))
                                 (equal? id (field m "special_workspace")))))
         (active? (holds? me))
         (other? (any (lambda (m) (and (not (equal? monitor (field m "name"))) (holds? m))) monitors))
         (occupied (cond (workspace (positive? (or (field workspace "windows") 0)))
                         ((not (memv id active-ids)) #f)
                         (else 'unknown)))
         (name (if workspace (field workspace "name") (number->string id)))
         (card-w (* 40 s)) (card-h (* (if (< id 0) 40 60) s))
         (key (lambda (part) (format #f "ws:~a:~a" id part))))
    (values
     (append
      (if (>= id 0)
          (let* ((sc (* s (if active? 1 0.94)))
                 (bx (+ x (/ (- card-w (* 40 sc)) 2))) (by (+ y (/ (- card-h (* 60 sc)) 2)))
                 (cw (quotient (car deck-size) deck-columns)) (ch (quotient (cdr deck-size) deck-rows))
                 (index (modulo (- id 1) 10))
                 (tag-w (max (* 11 sc) 12)) (tag-h (max (* 12 sc) 12))
                 (tag-x (- (+ bx (* 40 sc)) tag-w)) (tag-y (- (+ by (* 60 sc)) tag-h)))
            (append
             (list (asset-node (key "cradle") (if active? "BranchCradle-selected.png" "BranchCradle-idle.png")
                               (- x (* 8 s)) (- y (* 3 s)) (* 56 s) (* 72 s))
                   (rect-node (key "backing") bx by (* 40 sc) (* 60 sc) deck-backing)
                   (asset-node (key "deck") "deck.png" bx by (* 40 sc) (* 60 sc)
                               #:source (vector (* (remainder index deck-columns) cw)
                                                (* (quotient index deck-columns) ch) cw ch))
                   (asset-node (key "mount") (if active? "BranchMount-selected.png" "BranchMount-idle.png")
                               (- bx (* 5 sc)) (- by (* 5 sc)) (* 50 sc) (* 70 sc)))
             (if other?
                 (list (rect-node (key "other") (+ bx (* 36 sc)) (+ by (* 18 sc)) (* 2 sc) (* 24 sc)
                                  (srgb 217 195 145)))
                 '())
             (list (rect-node (key "tag") tag-x tag-y tag-w tag-h tag-fill)
                   (text-node (key "number") (number->string id) tag-x tag-y
                              (max (* 18 sc) 16) (max (* 15 sc) 13) (max (* 10 sc) 9)
                              (if active? (srgb 255 240 190) (srgb 232 200 125))))
             (if (and active? (eq? #t (field me "focused")))
                 (list (asset-node (key "eye") "focused-eye.png"
                                   (+ x (* 5 s)) (- y (* 7 s)) (* 30 s) (* 19 s)))
                 '())))
          (list (asset-node (key "socket") "socket.png" (+ x (* 5.6 s)) (+ y (* 5.6 s)) (* 28.8 s) (* 28.8 s))
                (asset-node (key "seal") (if active? "special-seal-active.png" "special-seal-idle.png")
                            x y card-w card-h)
                (text-node (key "letter")
                           (let ((bare (string-trim (if (string-prefix? "special:" name)
                                                        (substring name 8) name))))
                             (if (string-null? bare) "?" (string-upcase (substring bare 0 1))))
                           (+ x (* 12 s)) (+ y (* 8 s)) (* 24 s) (* 28 s) (max (* 20 s) 14) ink)))
      (if (eq? #t occupied)
          (list (asset-node (key "occupied") "socket.png" (+ x (* 9 s)) (- (+ y card-h) (* 9.9 s))
                            (max (* 22 s) 14) (max (* 22 s) 14))
                (text-node (key "count") (number->string (or (field workspace "windows") 0))
                           (+ x (* 16 s)) (- (+ y card-h) (* 5 s)) (max (* 18 s) 14) (max (* 16 s) 13)
                           (max (* 10 s) 8) ink))
          '())
      (list (rect-node (key "hit") x y card-w card-h clear '(input . #t))))
     occupied card-h)))

;;; Live status

(define (active-window-nodes active width y)
  (if active
      (values (list (text-node "bar-window" (compact (car active) 48) 2 y (- width 4) 13 8 ink
                               #:overflow "ellipsis"))
              (+ y 14))
      (values (list (text-node "bar-window" "Window ?" 2 y (- width 4) 13 8 ink-dim)) (+ y 14))))

(define (tray-icon item)
  (let ((icon (or (field item "icon") (field item "attention_icon"))))
    (and (pair? icon)
         (let ((w (field icon "width")) (h (field icon "height")) (rgba (field icon "rgba")))
           (and (integer? w) (integer? h) (<= 1 w 256) (<= 1 h 256)
                (vector? rgba) (= (vector-length rgba) (* 4 w h))
                icon)))))

(define (tray-nodes tray width y)
  (if (not tray)
      '()
      (let* ((items (vector->items (field tray "items")))
             (limit (min 8 (max 0 (inexact->exact (floor (/ (- width 4) 16))))))
             (shown (take items (min limit (length items)))))
        (append-map
         (lambda (index item)
           (let ((icon (tray-icon item)) (x (+ 2 (* index 16))))
             (if icon
                 (list `((key . ,(format #f "tray:~a" index)) (kind . "image")
                         (bounds . ,(box x y 14 14)) (input . #t)
                         (image . ((width . ,(field icon "width")) (height . ,(field icon "height"))
                                   (rgba . ,(field icon "rgba"))))))
                 '())))
         (iota (length shown)) shown))))

;;; Controls

(define (control-nodes services now-ms clock width height)
  (append
   (append-map
    (lambda (index spec)
      (let* ((kind (car spec)) (service (caddr spec))
             (state (and service (let ((e (assoc-ref services service)))
                                   (bar-envelope-state e now-ms))))
             (label ((cadddr spec) state now-ms))
             (y (+ (- height control-area-height) (* index 22)))
             (key (format #f "ctl:~a" kind)))
        (list (rect-node key 2 y (- width 4) 20 control-fill
                         '(input . #t)
                         `(states . ((hover . ((color . ,control-hover))))))
              (rect-node (string-append key ":rule") 2 y (- width 4) 1 control-rule)
              (text-node (string-append key ":label") label 4 (+ y 2) (- width 8) 19 11 ink
                         #:overflow "ellipsis"))))
    (iota (length control-specs)) control-specs)
   (let ((y (- height 48)))
     (list (rect-node "bar-clock" 2 y (- width 4) 30 control-fill)
           (text-node "bar-date" (car clock) 2 y (- width 4) 14 10 ink-dim)
           (text-node "bar-time" (cdr clock) 2 (+ y 14) (- width 4) 15 10 ink)))))

;;; Scene

(define (backdrop-nodes width height)
  (list (rect-node "bar-bg" 0 0 width height backdrop)
        (asset-node "bar-trunk" "trunk-60x1440.png" 0 0 width height)))

(define (unavailable-nodes width message)
  (list (text-node "bar-unavailable" "Unavailable" 2 18 (- width 4) 24 8 (srgb 235 195 130)
                   #:overflow "wrap")
        (text-node "bar-message" message 4 44 (- width 8) 96 9 (srgb 226 214 191) #:overflow "wrap")))

;; The node vector for one output. SERVICES maps a hub service name to its
;; latest envelope body; ACTIVE is (TITLE . CLASS) or #f; CLOCK is (DATE . TIME).
(define* (bar-nodes #:key monitor width height services active clock now-ms)
  (let* ((hypr (bar-envelope-state (assoc-ref services "hyprland") now-ms))
         (width (f width)) (height (f height))
         (problem
          (cond ((not hypr) "Awaiting compositor state")
                ((not (find (lambda (m) (equal? monitor (field m "name")))
                            (vector->items (field hypr "monitors"))))
                 "Selected monitor is not present; workspace state is unavailable")
                ((not (and (<= 60 width 512) (>= height 240))) "Invalid workspace bar dimensions")
                (else #f)))
         (ids (and (not problem) (workspace-ids hypr monitor shown-workspaces)))
         (start-y 125.0)
         (controls-top (- height control-area-height))
         (required (and ids (fold + 0 (map (lambda (id) (slot-extent hypr id)) ids))))
         (slot-scale (and ids (min 1 (/ (- controls-top start-y) (max required 1)))))
         (problem (or problem
                      (and (< slot-scale 0.35) "Workspace bar is too short to show every workspace")))
         (head (append (backdrop-nodes width height)
                       (if problem
                           (unavailable-nodes width problem)
                           (list (asset-node "bar-companions" "companions.png"
                                             (- (/ width 2) 15.3) 30 34.6 53.04
                                             #:source (vector 0 140 313 480))))))
         (active-ids (if problem '()
                         (append-map (lambda (m) (filter integer? (list (field m "active_workspace")
                                                                       (field m "special_workspace"))))
                                     (vector->items (field hypr "monitors"))))))
    (call-with-values (lambda () (active-window-nodes active width window-title-y))
      (lambda (window-nodes status-y)
        (list->vector
         (append
          head
          (if problem
              '()
              (let loop ((ids ids) (y start-y) (acc '()))
                (if (null? ids)
                    (reverse-append acc)
                    (call-with-values
                        (lambda ()
                          (slot-nodes hypr monitor (car ids) (- (/ width 2) (* 20 slot-scale)) y
                                      slot-scale active-ids))
                      (lambda (nodes occupied card-h)
                        (loop (cdr ids)
                              (+ y card-h (* slot-scale (if (eq? #t occupied) 25 12)))
                              (cons nodes acc)))))))
          window-nodes
          (tray-nodes (bar-envelope-state (assoc-ref services "tray") now-ms) width status-y)
          (control-nodes services now-ms clock width height)))))))

(define (reverse-append lists) (append-map identity (reverse lists)))

;;; Runtime

(define tick-hooks '())
(define (bar-add-tick-hook! hook) (set! tick-hooks (append tick-hooks (list hook))))

(define (log-line fmt . args)
  (apply format (current-error-port) (string-append "bar: " fmt "\n") args))

(define subscribed-services '("hyprland" "audio" "network" "bluetooth" "tray" "upower" "burl-tasks"))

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

(define (spawn-panel! bin root name anchor extra-environment)
  (spawn (string-append bin "/hearth")
         `("hearth" "panel" ,name ,@(if anchor (cons "--anchor" anchor) '()) "--config" ,root)
         #:environment (append extra-environment
                               (filter (lambda (entry) (not (string-prefix? "HEARTH_PANEL_ANCHOR=" entry)))
                                       (environ)))
         #:input (open-input-file "/dev/null")))

(define (monitor-record name)
  (let ((monitors (hypr-monitors)))
    (and monitors (find (lambda (m) (equal? name (assoc-ref m "name"))) monitors))))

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
         (active #f) (active-polled-at 0) (clock (cons "" "")) (second #f)
         (width thickness) (height 1080) (connection #f) (dirty? #t) (pinged-at 0)
         (retry-at 0) (viewport? #f))
    (define (now) (panel-monotonic-ms))
    (define (scene)
      (bar-nodes #:monitor monitor #:width width #:height height #:services services
                 #:active active #:clock clock #:now-ms (panel-wall-ms)))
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
    (define (launch! name anchor env)
      (set! children (reap-children! children))
      (cond ((not (member name known)) (log-line "panel ~a is not registered in panels.json" name))
            ((>= (length children) max-panel-children) (log-line "panel launch limit reached"))
            (else (catch #t
                    (lambda () (set! children (cons (spawn-panel! bin root name anchor env) children)))
                    (lambda (key . args) (log-line "cannot launch ~a: ~a ~s" name key args))))))
    (define (control-bounds kind)
      (let* ((index (list-index (lambda (s) (eq? kind (car s))) control-specs)))
        (and index (cons (+ (- height control-area-height) (* index 22)) 20))))
    (define (activate-control! kind)
      (let ((bounds (control-bounds kind)) (panel (control-panel kind)))
        (when (and bounds panel)
          (launch! panel (control-anchor monitor edge width (car bounds) (cdr bounds)) '()))))
    (define (activate-workspace! id)
      (let* ((hypr (bar-envelope-state (assoc-ref services "hyprland") (panel-wall-ms)))
             (workspace (and hypr (find-workspace hypr id)))
             (name (and workspace (field workspace "name")))
             (special (and (< id 0) (string-prefix? "special:" (or name ""))
                           (substring name 8))))
        (when hypr
          (unless (hypr-dispatch! (hypr-workspace-commands monitor id special))
            (log-line "compositor refused workspace ~a" id)))))
    (define (activate-tray! index)
      (let* ((tray (bar-envelope-state (assoc-ref services "tray") (panel-wall-ms)))
             (items (and tray (vector->items (field tray "items"))))
             (item (and items (< index (length items)) (list-ref items index)))
             (record (monitor-record monitor))
             (size (and record (monitor-logical-size record)))
             (bar-x (if (and size (equal? edge "right")) (- (car size) width) 0))
             (origin (list (or (and record (assoc-ref record "x")) 0)
                           (or (and record (assoc-ref record "y")) 0))))
        (when item
          (let ((x (+ (inexact->exact (round (+ (car origin) bar-x))) 2 (* 16 index) 7))
                (y (+ (inexact->exact (round (cadr origin))) tray-row-y 7)))
            (if (and (eq? #t (field item "item_is_menu")) (field item "menu"))
                (launch! "tray" #f (list (format #f "HEARTH_TRAY_MENU=~a\n~a"
                                                 (field item "service") (field item "path"))))
                (hub-client-action!
                 hub "tray"
                 `((session . ,(field tray "session")) (service . ,(field item "service"))
                   (owner . ,(field item "owner")) (path . ,(field item "path"))
                   (action . ((action . "activate") (x . ,x) (y . ,y))))))))))
    (define (activate! key)
      (match (string-split key #\:)
        (("ctl" kind) (activate-control! (string->symbol kind)))
        (("ws" id "hit") (activate-workspace! (string->number id)))
        (("tray" index) (activate-tray! (string->number index)))
        (_ #f)))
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
             (equal? (field message "event") "activate")
             (equal? (field message "epoch") (ui-epoch connection))
             (equal? (field message "seq") (ui-applied-seq connection))
             (equal? (field message "seq") (ui-seq connection)))
        (catch #t (lambda () (activate! (field message "key")))
          (lambda (key . args) (log-line "activation failed: ~a ~s" key args))))))
    (define (disconnect-ui!)
      (when connection (ui-close! connection))
      (set! connection #f) (set! retry-at (+ (now) 500)))
    (define (pump-ui!)
      (catch #t
        (lambda ()
          (when (and (not connection) (>= (now) retry-at))
            (set! connection (make-ui-client socket channel (scene) '()))
            (ui-connect! connection) (set! dirty? #f) (set! pinged-at (now)))
          (when connection
            (let drain ()
              (let ((message (ui-receive connection #:timeout 0)))
                (when message
                  (handle-ui-message! message)
                  (when connection (drain)))))
            (when (and connection (>= (- (now) pinged-at) ping-interval-ms))
              (ui-send! connection '((type . "ping"))) (set! pinged-at (now)))
            (when (and connection dirty? (= (ui-applied-seq connection) (ui-seq connection)))
              (set! dirty? #f)
              (ui-sync! connection (scene)))))
        (lambda (key . args)
          (when (memq key '(quit interrupt)) (apply throw key args))
          (log-line "renderer connection lost: ~a ~s" key args)
          (disconnect-ui!))))
    (for-each (lambda (name) (hub-client-subscribe! hub name)) subscribed-services)
    (let loop ()
      (for-each handle-hub-event! (hub-client-poll! hub))
      (let ((wall (panel-wall-ms)))
        (when (>= (- (now) active-polled-at) active-window-interval-ms)
          (set! active-polled-at (now))
          (let ((window (hypr-active-window)))
            (unless (equal? window active) (set! active window) (set! dirty? #t)))
          ;; The layer renderer sends no viewport, so the output's height is the bar's.
          (let* ((record (and (not viewport?) (monitor-record monitor)))
                 (size (and record (monitor-logical-size record))))
            (when (and size (not (= (cdr size) height)))
              (set! height (cdr size)) (set! dirty? #t))))
        (let ((text (clock-text (quotient wall 1000))))
          (unless (equal? text clock) (set! clock text) (set! dirty? #t)))
        (let ((seconds (quotient wall 1000)))
          (unless (eqv? seconds second) (set! second seconds)
                  (when (bar-envelope-state (assoc-ref services "burl-tasks") wall) (set! dirty? #t)))))
      (for-each (lambda (hook) (hook)) tick-hooks)
      (pump-ui!)
      (set! children (reap-children! children))
      (let* ((ports (filter-map identity
                                (list (and connection (ui-port connection))
                                      (hub-client-read-port hub))))
             (write-ports (filter-map identity (list (hub-client-write-port hub))))
             (hub-wait (hub-client-timeout hub))
             (wait-ms (min 100 (or hub-wait 100))))
        (select ports write-ports '() (quotient wait-ms 1000) (* 1000 (remainder wait-ms 1000))))
      (loop))))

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
       (catch 'quit (lambda () (run-bar socket bin root monitor thickness edge)) (lambda _ #f))))))
