(define-module (burl osd)
  #:use-module (burl brightness)
  #:use-module (burl frame)
  #:use-module (burl icons)
  #:use-module (burl scheme-watch)
  #:use-module (burl tokens)
  #:use-module (burl volume-osd)
  #:use-module (hearth theme)
  #:use-module (hearth hub-client)
  #:use-module (hearth ui)
  #:use-module (json)
  #:use-module (stage-control)
  #:use-module (ice-9 format)
  #:use-module (ice-9 match)
  #:use-module (ice-9 rdelim)
  #:use-module (rnrs bytevectors)
  #:use-module (srfi srfi-1)
  #:use-module (srfi srfi-9)
  #:export (srgb linear-fill glyph rounded-commands circle-commands path-node label-nodes
            read-shell-settings setting
            make-osd osd-observe-audio! osd-observe-brightness! osd-input! osd-result!
            osd-tick! osd-visible? osd-nodes osd-reveal! osd-settings! osd-command!
            osd-reveal-path osd-reveal-send! run-osd osd-main))

;; The volume, microphone and brightness sliders on one output's right edge.

;;; Drawing shared with the notification surfaces

;; Text takes sRGB fractions, fills and paths linear ones.
(define* (srgb r g b #:optional (alpha 1.0))
  (vector (/ r 255.0) (/ g 255.0) (/ b 255.0) alpha))

(define (linear v)
  (if (<= v 0.04045) (/ v 12.92) (expt (/ (+ v 0.055) 1.055) 2.4)))

(define (linear-fill color)
  (match color
    (#(r g b alpha) (vector (linear r) (linear g) (linear b) alpha))))

;; The icon font is a subset, so a glyph it lacks is #f and the caller draws its own.
(define (glyph name)
  (false-if-exception (icon-text name)))

(define kappa 0.5523)

(define (rounded-commands x y w h radius)
  (let* ((r (min radius (/ w 2) (/ h 2)))
         (k (* r (- 1 kappa)))
         (right (+ x w))
         (bottom (+ y h)))
    (vector (vector "M" (+ x r) y)
            (vector "L" (- right r) y)
            (vector "C" (- right k) y right (+ y k) right (+ y r))
            (vector "L" right (- bottom r))
            (vector "C" right (- bottom k) (- right k) bottom (- right r) bottom)
            (vector "L" (+ x r) bottom)
            (vector "C" (+ x k) bottom x (- bottom k) x (- bottom r))
            (vector "L" x (+ y r))
            (vector "C" x (+ y k) (+ x k) y (+ x r) y)
            (vector "Z"))))

(define (circle-commands diameter)
  (rounded-commands 0 0 diameter diameter (/ diameter 2)))

(define* (path-node key bounds commands color #:key stroke (extra '()))
  `((key . ,key) (kind . "path") (bounds . ,bounds) (color . ,(linear-fill color))
    (path . ((commands . ,commands)
             ,@(if stroke
                   `((fill . #f) (stroke . ((width . ,stroke))))
                   '((fill . #t)))))
    ,@extra))

;; TEXT centred in the box; the renderer measures it.
(define* (label-nodes key text x y w h size color
                      #:key (family "Iosevka Aile") (weight 400) parent (order 1))
  (list `((key . ,(string-append key ":at")) (kind . "group") (order . ,order)
          ,@(if parent `((parent . ,parent)) '())
          (bounds . ,(vector x y w h))
          (layout . ((position . "absolute") (left . ,x) (top . ,y) (width . ,w) (height . ,h)
                     (direction . "row") (justify . "center") (align . "center"))))
        `((key . ,key) (kind . "text") (parent . ,(string-append key ":at")) (text . ,text)
          (font_size . ,size) (font_family . ,family) (font_weight . ,weight)
          (color . ,color) (layout . ((shrink . 0))))))

;;; Settings

(define (field value key) (and (list? value) (ui-field value key)))

(define* (read-shell-settings #:optional
                              (path (string-append (or (getenv "XDG_CONFIG_HOME")
                                                       (string-append (or (getenv "HOME") "") "/.config"))
                                                   "/burl/shell.json")))
  (or (false-if-exception (call-with-input-file path json->scm)) '()))

;; The value at KEYS in SETTINGS, else DEFAULT; false is a value.
(define (setting settings default . keys)
  (let loop ((value settings) (keys keys))
    (if (null? keys)
        value
        (let ((entry (and (list? value) (assoc (car keys) value))))
          (if entry (loop (cdr entry) (cdr keys)) default)))))

;;; State

(define handle 30)
(define slider-height 150)
(define travel (- slider-height handle))
(define card-width 52)
(define edge-margin 10)
(define card-padding 16)
(define slider-gap 12)
(define slide-ms 270)
;; How long a handle shows its number after a change.
(define moving-ms 500)
;; A dragged value stands in for the observed one until the service catches up.
(define override-ms 1500)
(define action-limit-ms 1000)

(define-record-type <osd>
  (%make-osd settings monitor audio levels changed overrides deadline hovered drag
             desired in-flight scrolled revealed)
  osd?
  (settings settings set-settings!)
  (monitor osd-monitor)
  (audio audio set-audio!)
  ;; KIND -> (LEVEL . MUTED?), KIND one of sink, source, brightness
  (levels levels set-levels!)
  ;; KIND -> time of the last change
  (changed changed set-changed!)
  ;; KIND -> (LEVEL . UNTIL)
  (overrides overrides set-overrides!)
  (deadline deadline set-deadline!)
  (hovered hovered set-hovered!)
  ;; KIND being dragged, or #f
  (drag drag set-drag!)
  ;; KIND -> value not yet sent
  (desired desired set-desired!)
  ;; SERVICE -> (REQUEST-ID . SENT-AT)
  (in-flight in-flight set-in-flight!)
  (scrolled scrolled set-scrolled!)
  ;; The pointer is at the screen edge beside the card.
  (revealed revealed set-revealed!))

(define* (make-osd #:key (settings '()) monitor)
  (%make-osd settings monitor #f '() '() '() 0 #f #f '() '() 0.0 #f))

(define (osd-settings! o next) (set-settings! o next))

;; The pointer needs a moment to get from the edge onto the card.
(define release-grace-ms 500)

(define (osd-reveal! o on? now)
  (set-revealed! o on?)
  (unless on?
    (set-deadline! o (max (deadline o) (+ now release-grace-ms)))))

;; A line on the control socket: "reveal" or "release".
(define (osd-command! o line now)
  (match (string-trim-both line)
    ("reveal" (osd-reveal! o #t now))
    ("release" (osd-reveal! o #f now))
    (_ #f)))

;; The datagram socket the OSD of MONITOR takes `osd-command!` lines on.
(define (osd-reveal-path monitor)
  (string-append (or (getenv "XDG_RUNTIME_DIR") "/tmp") "/hearth/osd-" (or monitor "focused") ".sock"))

;; For the surface that owns the screen edges. #f when no OSD is listening.
(define (osd-reveal-send! monitor on?)
  (let ((port (socket AF_UNIX SOCK_DGRAM 0)))
    (dynamic-wind
      (const #t)
      (lambda ()
        (false-if-exception
         (begin (sendto port (string->utf8 (if on? "reveal" "release"))
                        AF_UNIX (osd-reveal-path monitor) MSG_DONTWAIT)
                #t)))
      (lambda () (close-port port)))))

(define (listen-reveal monitor)
  (false-if-exception
   (let ((path (osd-reveal-path monitor))
         (port (socket AF_UNIX SOCK_DGRAM 0)))
     (false-if-exception (mkdir (dirname path) #o700))
     (false-if-exception (delete-file path))
     (bind port AF_UNIX path)
     port)))

(define (put alist key value) (acons key value (alist-delete key alist)))

(define (enabled? o) (setting (settings o) #t "osd" "enabled"))
(define (hide-delay o) (setting (settings o) 2000 "osd" "hideDelay"))
(define (max-volume o) (min 1 (setting (settings o) 1 "services" "maxVolume")))

(define (show! o now)
  (set-deadline! o (+ now (hide-delay o))))

;; The first reading of a level only records it.
(define (observe-level! o kind level now)
  (let ((previous (assq-ref (levels o) kind)))
    (when (and level (not (equal? level previous)))
      (set-levels! o (put (levels o) kind level))
      (when previous
        (set-changed! o (put (changed o) kind now))
        (show! o now)))))

(define (osd-observe-audio! o envelope now)
  (when (equal? (field envelope "status") "available")
    (set-audio! o envelope)
    (observe-level! o 'sink (audio-level envelope "sink") now)
    (observe-level! o 'source (audio-level envelope "source") now)))

(define (osd-observe-brightness! o envelope now)
  (when (equal? (field envelope "status") "available")
    (let ((percent (brightness-level (field envelope "state") (osd-monitor o))))
      (when (integer? percent)
        (observe-level! o 'brightness (cons (/ percent 100) #f) now)))))

(define (osd-visible? o now)
  (and (enabled? o)
       (or (revealed o) (and (hovered o) #t) (and (drag o) #t) (< now (deadline o)))))

(define (shown-level o kind now)
  (let ((observed (assq-ref (levels o) kind))
        (override (assq-ref (overrides o) kind)))
    (cond ((and override (or (eq? (drag o) kind) (< now (cdr override))))
           (cons (car override) #f))
          (else observed))))

(define (kinds o)
  (filter (lambda (kind)
            (case kind
              ((source) (setting (settings o) #f "osd" "enableMicrophone"))
              ((brightness) (and (setting (settings o) #t "osd" "enableBrightness")
                                 (assq-ref (levels o) 'brightness)
                                 #t))
              (else #t)))
          '(sink source brightness)))

;;; Input

(define (limit o kind) (if (eq? kind 'brightness) 1 (max-volume o)))

(define (request-level! o kind value now)
  (let ((value (max 0 (min (limit o kind) value))))
    (set-overrides! o (put (overrides o) kind (cons value (+ now override-ms))))
    (set-desired! o (put (desired o) kind value))
    (set-changed! o (put (changed o) kind now))
    (show! o now)))

(define (card-height o)
  (let ((count (length (kinds o))))
    (+ (* count slider-height) (* (max 0 (- count 1)) slider-gap) (* 2 card-padding))))

;; (X . Y) of the card's corner in a WIDTH by HEIGHT output.
(define (card-origin o width height)
  (cons (- width card-width edge-margin)
        (max 0 (quotient (- height (card-height o)) 2))))

(define (slider-top o kind width height)
  (+ (cdr (card-origin o width height)) card-padding
     (* (or (list-index (lambda (k) (eq? k kind)) (kinds o)) 0) (+ slider-height slider-gap))))

;; The level a pointer at Y asks of KIND: the handle's centre follows it.
(define (pointer-level o kind y width height)
  (let ((fraction (- 1 (/ (- y (slider-top o kind width height) (/ handle 2)) travel))))
    (* (limit o kind) (max 0 (min 1 fraction)))))

(define (key-kind key)
  (assoc-ref '(("osd-hit-sink" . sink) ("osd-hit-source" . source)
               ("osd-hit-brightness" . brightness))
             key))

;; Handles one renderer input message for a WIDTH by HEIGHT output. Returns #t
;; when the scene may have changed.
(define (osd-input! o message width height now)
  (let* ((key (field message "key"))
         (event (field message "event"))
         (kind (key-kind key))
         (y (field message "y")))
    (cond
     ((not (and (string? key) (string? event))) #f)
     ((equal? event "hover_enter") (set-hovered! o key) #t)
     ((equal? event "hover_leave")
      (when (equal? key (hovered o))
        (set-hovered! o #f)
        (show! o now))
      #t)
     ((and kind (member event '("press" "drag")) (real? y))
      (set-drag! o kind)
      (request-level! o kind (pointer-level o kind y width height) now)
      #t)
     ((member event '("release" "cancel"))
      (set-drag! o #f)
      (show! o now)
      #t)
     ((and kind (equal? event "scroll"))
      (let ((total (+ (scrolled o) (or (field message "steps_y") 0))))
        (if (< (abs total) 1)
            (begin (set-scrolled! o total) #f)
            (let ((current (car (or (shown-level o kind now) '(0 . #f))))
                  (step (if (eq? kind 'brightness)
                            (setting (settings o) 0.1 "services" "brightnessIncrement")
                            (setting (settings o) 0.1 "services" "audioIncrement"))))
              (set-scrolled! o 0.0)
              ;; Positive steps are downward.
              (request-level! o kind (+ current (if (positive? total) (- step) step)) now)
              #t))))
     (else #f))))

(define (action-for o kind value)
  (if (eq? kind 'brightness)
      (list "burl-brightness"
            `((action . "set") (connector . ,(or (osd-monitor o) ""))
              (percent . ,(inexact->exact (round (* 100 value))))))
      (let ((body (audio-action (audio o) (if (eq? kind 'sink) "sink" "source") value)))
        (and body (list "audio" body)))))

(define (osd-result! o service id)
  (let ((entry (assoc service (in-flight o))))
    (when (and entry (equal? (car (cdr entry)) id))
      (set-in-flight! o (alist-delete service (in-flight o))))))

;; Sends the newest requested level of each service that has no action out.
;; SEND returns a request id.
(define (osd-tick! o send now)
  (set-in-flight! o (filter (lambda (entry) (< (- now (cddr entry)) action-limit-ms))
                            (in-flight o)))
  (for-each (lambda (wanted)
              (match (action-for o (car wanted) (cdr wanted))
                (#f (set-desired! o (alist-delete (car wanted) (desired o))))
                ((service body)
                 (unless (assoc service (in-flight o))
                   (set-desired! o (alist-delete (car wanted) (desired o)))
                   (set-in-flight! o (acons service (cons (send service body) now)
                                            (in-flight o)))))))
            (desired o)))

;;; Scene

(define clear (vector 0.0 0.0 0.0 0.0))
;; Bark does not follow the scheme.
(define (track-edge) (linear-fill (srgb 47 33 23 0.45)))

(define* (pill key x y w h color radius #:key (extra '()))
  `((key . ,key) (kind . "rect") (bounds . ,(vector x y w h)) (color . ,color)
    (radius . ,radius) ,@extra))

(define (percent value) (inexact->exact (round (* 100 value))))

(define (icon-name o kind level)
  (match kind
    ('sink (volume-icon (car level) (cdr level)))
    ('source (microphone-icon (car level) (cdr level)))
    ('brightness (format #f "brightness_~a" (+ 1 (inexact->exact (round (* 6 (car level)))))))))

;; A sun whose core grows with the level, for when the font lacks the glyph.
(define (sun-nodes key parent level)
  (let ((core (+ 6 (* 6 level)))
        (ink (theme-color 'surface))
        (extra `((parent . ,parent) (order . 2))))
    (cons (pill (string-append key "-sun") (- 15 (/ core 2)) (- 15 (/ core 2)) core core
                ink (/ core 2) #:extra extra)
          (map (lambda (i)
                 (let ((angle (* i (/ (* 2 (acos -1)) 8))))
                   (pill (format #f "~a-ray-~a" key i)
                         (+ 14 (* 9 (cos angle))) (+ 14 (* 9 (sin angle))) 2 2
                         ink 1 #:extra extra)))
               (iota 8)))))

(define (face-nodes o kind level moving? parent)
  (let* ((key (format #f "osd-face-~a" kind))
         (text (and (not moving?) (glyph (icon-name o kind level)))))
    (cond (moving?
           (label-nodes key (number->string (percent (car level))) 0 0 handle handle 12
                        (theme-color 'surface) #:parent parent #:order 2))
          (text (label-nodes key text 0 0 handle handle 18 (theme-color 'surface)
                             #:family (icon-family #f) #:parent parent #:order 2))
          ((eq? kind 'brightness) (sun-nodes key parent (car level)))
          (else '()))))

;; The renderer moves a group's children only when the group is laid out; bounds
;; alone leave them at the parent's corner.
(define (placed x y width height)
  `((position . "absolute") (left . ,x) (top . ,y) (width . ,width) (height . ,height)))

(define (slider-nodes o kind x y now)
  (let* ((level (or (shown-level o kind now) '(0 . #f)))
         (fraction (if (zero? (limit o kind)) 0 (min 1 (/ (car level) (limit o kind)))))
         (drop (exact->inexact (* (- 1 fraction) travel)))
         (moving? (or (eq? (drag o) kind)
                      (< (- now (or (assq-ref (changed o) kind) (- moving-ms))) moving-ms)))
         (ease (if (drag o) 0 slide-ms))
         (name (lambda (part) (format #f "osd-~a-~a" part kind)))
         (moves `((offset . ,(vector 0 drop)) (transitions . ((offset . ,ease))))))
    (append
     (list `((key . ,(name "slider")) (kind . "group") (parent . "osd") (order . 2)
             (bounds . ,(vector x y handle slider-height))
             (layout . ,(placed x y handle slider-height)))
           (pill (name "track") 0 0 handle slider-height (theme-color 'surface-raised) (/ handle 2)
                 #:extra `((parent . ,(name "slider"))
                           (border . ((width . 1) (color . ,(track-edge))))))
           (pill (name "cap") 0 travel handle handle (theme-color 'primary) (/ handle 2)
                 #:extra `((parent . ,(name "slider")) (order . 2)))
           ;; A scrolling group is the renderer's only clip; the fill slides inside it.
           `((key . ,(name "clip")) (kind . "group") (parent . ,(name "slider")) (order . 2)
             (bounds . ,(vector 0 (/ handle 2) handle travel))
             (layout . ,(cons '(overflow . "scroll") (placed 0 (/ handle 2) handle travel))))
           `((key . ,(name "fill")) (kind . "rect") (parent . ,(name "clip"))
             (bounds . ,(vector 0 0 handle travel)) (color . ,(theme-color 'primary)) ,@moves)
           `((key . ,(name "knob")) (kind . "group") (parent . ,(name "slider")) (order . 3)
             (bounds . ,(vector 0 0 handle handle)) ,@moves)
           (pill (name "disc") 0 0 handle handle (theme-color 'text) (/ handle 2)
                 #:extra `((parent . ,(name "knob")))))
     (face-nodes o kind level moving? (name "knob"))
     (list `((key . ,(format #f "osd-hit-~a" kind)) (kind . "rect") (parent . ,(name "slider"))
             (order . 5) (bounds . ,(vector 0 0 handle slider-height)) (color . ,clear)
             (input . #t))))))

;; The scene for a WIDTH by HEIGHT output; OPEN? #f parks the card off the edge.
(define (osd-nodes o width height open? now)
  (match (card-origin o width height)
    ((x . y)
     (let ((card-h (card-height o)))
       (list->vector
        (append
         (list `((key . "osd") (kind . "group") (bounds . ,(vector x y card-width card-h))
                 (layout . ((position . "absolute")))
                 (offset . ,(vector (if open? 0 (+ card-width edge-margin)) 0))
                 (transitions . ((offset . ,slide-ms))))
               (pill "osd-panel" 0 0 card-width card-h (theme-color 'surface) 26
                     #:extra '((parent . "osd")))
               `((key . "osd-back") (kind . "rect") (parent . "osd") (order . 1)
                 (bounds . ,(vector 0 0 card-width card-h)) (color . ,clear) (input . #t)))
         (map (lambda (node) (acons 'parent "osd" node))
              (woodland-frame-nodes "osd-frame" 0 0 card-width card-h))
         (append-map (lambda (kind index)
                       (slider-nodes o kind (/ (- card-width handle) 2)
                                     (+ card-padding (* index (+ slider-height slider-gap))) now))
                     (kinds o) (iota (length (kinds o))))))))))

;;; Runtime

(define (now-ms) (quotient (* 1000 (get-internal-real-time)) internal-time-units-per-second))

;; MONITOR names the output the overlay renderer was started on. DRAIN, when
;; given, is a port taking `osd-command!` lines.
(define* (run-osd renderer overlay-control #:key monitor drain)
  (let ((o (make-osd #:settings (read-shell-settings) #:monitor monitor))
        (hub (make-hub-client #:label (string-append "osd-" (or monitor "focused"))))
        (watch (make-scheme-watch))
        (control (listen-reveal monitor))
        (settings-read-at 0)
        (connection #f) (width 1920) (height 1080)
        (mapped? #f) (open? #f) (unmap-at #f) (retry-at 0))
    (define (read-control! now)
      (when (and control (pair? (car (select (list control) '() '() 0))))
        (let* ((buffer (make-bytevector 64))
               (count (false-if-exception (car (recvfrom! control buffer)))))
          (when (and count (> count 0))
            (let ((line (make-bytevector count)))
              (bytevector-copy! buffer 0 line 0 count)
              (osd-command! o (or (false-if-exception (utf8->string line)) "") now)
              (read-control! now))))))
    (define (send service body) (hub-client-action! hub service body))
    (define (handle-hub! event now)
      (let ((type (field event "type")) (service (field event "service")))
        (cond ((equal? type "result") (osd-result! o service (field event "request_id")))
              ((not (equal? type "observation")) #f)
              ((equal? service "audio") (osd-observe-audio! o (field event "body") now))
              ((equal? service "burl-brightness")
               (osd-observe-brightness! o (field event "body") now)))))
    (define (handle-ui! message now)
      (match (field message "type")
        ("viewport"
         (let ((w (field message "width")) (h (field message "height")))
           (when (and (integer? w) (integer? h) (> w 0) (> h 0))
             (set! width w)
             (set! height h))))
        ("input"
         (when (equal? (field message "epoch") (ui-epoch connection))
           (osd-input! o message width height now)))
        (_ #f)))
    (define (pump-ui! now)
      (catch #t
        (lambda ()
          (when (and (not connection) (>= now retry-at))
            (set! connection (make-ui-client renderer "volume-osd"
                                             (osd-nodes o width height #f now)
                                             '((input_region . "nodes") (keyboard . "none"))))
            (ui-connect! connection)
            (set! mapped? #f)
            (set! open? #f))
          (when connection
            (let drain-ui ()
              (let ((message (ui-receive connection #:timeout 0)))
                (when message
                  (handle-ui! message now)
                  (drain-ui))))
            (let ((want? (osd-visible? o now)))
              (cond (want?
                     (set! unmap-at #f)
                     (unless mapped?
                       (set! mapped? (stage-overlay-command! overlay-control "show")))
                     (set! open? mapped?))
                    (open?
                     (set! open? #f)
                     (set! unmap-at (+ now slide-ms)))
                    ((and unmap-at (>= now unmap-at))
                     (when (stage-overlay-command! overlay-control "hide")
                       (set! mapped? #f)
                       (set! unmap-at #f)))))
            (ui-sync! connection (osd-nodes o width height open? now))))
        (lambda (key . args)
          (when (memq key '(quit interrupt)) (apply throw key args))
          (when connection (ui-close! connection))
          (set! connection #f)
          (set! retry-at (+ now 500)))))
    (hub-client-subscribe! hub "audio")
    (hub-client-subscribe! hub "burl-brightness")
    (let loop ()
      (let ((now (now-ms)))
        (scheme-watch-poll! watch now)
        (when (>= (- now settings-read-at) 1000)
          (set! settings-read-at now)
          (osd-settings! o (read-shell-settings)))
        (read-control! now)
        (for-each (lambda (event) (handle-hub! event now)) (hub-client-poll! hub))
        (osd-tick! o send now)
        (pump-ui! now))
      (let* ((ports (filter-map identity
                                (list drain control (hub-client-read-port hub)
                                      (and connection (ui-port connection)))))
             (ready (car (select ports
                                 (filter-map identity (list (hub-client-write-port hub)))
                                 '() 0 (if (or mapped? unmap-at) 50000 200000)))))
        (when (and drain (memq drain ready))
          (let ((line (read-line drain)))
            (if (eof-object? line)
                (set! drain #f)
                (osd-command! o line (now-ms))))))
      (loop))))

(define (osd-main args)
  (sigaction SIGPIPE SIG_IGN)
  (sigaction SIGTERM (lambda (_) (throw 'quit 0)))
  (sigaction SIGINT (lambda (_) (throw 'quit 0)))
  (match args
    ;; As `hearth run' starts it.
    (("--ui-socket" renderer "--control" control "--bin" _ "--config" _ "--" monitor)
     (osd-main (list renderer control monitor)))
    ((renderer control . rest)
     (install-tokens!)
     (run-osd renderer control
              #:monitor (and (pair? rest) (car rest))
              #:drain (and (not (isatty? (current-input-port))) (current-input-port))))
    (_ (display "Usage: guile -L scheme scheme/burl/osd.scm RENDERER OVERLAY-CONTROL [MONITOR]\n"
                (current-error-port))
       (exit 2))))

(when (string-suffix? "scheme/burl/osd.scm" (car (command-line)))
  (osd-main (cdr (command-line))))
