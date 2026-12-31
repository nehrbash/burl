(define-module (burl panels media)
  #:declarative? #f
  #:use-module (burl panel-kit)
  #:use-module (burl panel-view)
  #:use-module (burl panels media-view)
  #:use-module (burl media-worker)
  #:use-module (hearth ui)
  #:use-module (services)
  #:use-module (hearth components)
  #:use-module (hearth theme)
  #:use-module (json)
  #:use-module (ice-9 match)
  #:use-module (srfi srfi-1)
  #:use-module (srfi srfi-9)
  #:export (make-media-ui media-message! media-nodes media-data media-activate!
            media-input! media-tick! media-closed? media-disconnected!))

(define (field value key) (and (list? value) (ui-field value key)))
(define (text-or value fallback)
  (if (and (string? value) (not (string-null? value)))
      (string-join (string-tokenize value) " ")
      fallback))
(define (vector-items value) (if (vector? value) (vector->list value) '()))
(define (clamp value low high) (max low (min high value)))

(define-record-type <media-ui>
  (%make-media-ui clock envelope received seeked settings manual track
                  lyrics art bars audio pending serial status shown watched closed? spread? drawing)
  media-ui?
  (clock model-clock)
  (envelope envelope set-envelope!)
  (received received set-received!)
  (seeked seeked set-seeked!)
  (settings settings set-settings!)
  (manual manual set-manual!)
  (track track set-track!)
  (lyrics lyrics set-lyrics!)
  (art art set-art!)
  (bars bars set-bars!)
  (audio audio set-audio!)
  (pending pending set-pending!)
  (serial serial set-serial!)
  (status status set-status!)
  (shown shown set-shown!)
  (watched watched set-watched!)
  (closed? media-closed? set-closed!)
  (spread? spread? set-spread!)
  (drawing drawing))

(define* (make-media-ui #:key (clock panel-monotonic-ms))
  (%make-media-ui clock #f 0 #f (media-settings #f "") #f #f #f #f #() #f #f 0 #f #f 'unset #f #f
                  (make-panel-view)))

;;; State

(define (players model)
  (vector-items (field (field (envelope model) "state") "players")))

(define (aliases model)
  (map (lambda (pair) (cons (vector-ref pair 0) (vector-ref pair 1)))
       (vector-items (field (settings model) "aliases"))))

(define (active model)
  (choose-player (players model) (field (settings model) "default_player")
                 (aliases model) (manual model)))

(define (player-key player) (list (field player "name") (field player "owner")))

(define (metadata player key) (field (field player "metadata") key))

(define (artist-text player)
  (string-join (filter string? (vector-items (metadata player "artist"))) ", "))

(define (length-seconds player)
  (let ((value (metadata player "length_us")))
    (if (number? value) (/ value 1000000.0) 0)))

;; The service samples once a second, so a playing position runs on from the sample.
(define (position-seconds model player)
  (if (not player)
      0
      (let* ((sample (or (seeked model) (/ (field player "position_us") 1000000.0)))
             (elapsed (if (equal? (field player "playback_status") "playing")
                          (* (/ (max 0 (- ((model-clock model)) (received model))) 1000.0)
                             (field player "rate"))
                          0))
             (position (max 0 (+ sample elapsed)))
             (length (length-seconds player)))
        (if (> length 0) (min length position) position))))

(define (lyrics-ready model)
  (and (lyrics model) (equal? (field (lyrics model) "status") "ready")
       (vector-items (field (lyrics model) "lines"))))

(define (current-line model)
  (let ((lines (lyrics-ready model)))
    (if lines
        (lyric-index (map (lambda (line) (vector-ref line 0)) lines)
                     (position-seconds model (active model))
                     (field (lyrics model) "offset"))
        -1)))

(define (media-data model)
  `((sensitive . #t) (service . "mpris")
    (status . ,(or (field (envelope model) "status") "unavailable"))))

(define (try-send send! worker request)
  (catch #t
    (lambda () (send! worker request) #t)
    (lambda _ #f)))

(define (track-signature player)
  (and player
       (list (artist-text player) (or (metadata player "title") "")
             (or (metadata player "album") "") (length-seconds player)
             (metadata player "art_url") (metadata player "url"))))

;; Asks for the art and lyrics of a replaced player or track.
(define (follow-player! model send!)
  (let* ((player (active model))
         (signature (track-signature player)))
    (unless (equal? signature (track model))
      (let ((text (lambda (value) (if (string? value) value 'null)))
            (previous (track model)))
        (set-track! model signature)
        ;; The worker answers only for the part that changed.
        (unless (and previous signature (equal? (take previous 4) (take signature 4)))
          (set-lyrics! model #f))
        (unless (and previous signature (equal? (drop previous 4) (drop signature 4)))
          (set-art! model #f))
        (match (or signature '("" "" "" 0 #f #f))
          ((artist title album duration art-url url)
           (try-send send! "media-extras"
                     `((type . "track") (artist . ,artist) (title . ,title) (album . ,album)
                       (duration . ,duration) (art_url . ,(text art-url))
                       (url . ,(text url))))))))))

(define (media-disconnected! model)
  (set-envelope! model #f)
  (set-pending! model #f)
  (set-status! model "Media worker disconnected; action outcome may be unknown"))

(define (extras-message! model message send!)
  (match (field message "type")
    ("settings"
     (set-settings! model message)
     (let ((player (field message "player")))
       (when (and (vector? player) (= 2 (vector-length player)))
         (set-manual! model (cons (vector-ref player 0) (vector-ref player 1)))))
     (follow-player! model send!))
    ("bars" (set-bars! model (field message "values")))
    ("lyrics"
     (let ((current (track model)))
       (when (and current
                  (equal? (field message "artist") (string-trim-both (car current)))
                  (equal? (field message "title") (string-trim-both (cadr current))))
         (set-lyrics! model message))))
    ("art"
     (let* ((current (track model))
            (source (and current (art-source (list-ref current 4) (list-ref current 5)))))
       (when (equal? (field message "source") (or source 'null))
         (set-art! model message))))
    ("unavailable"
     (set-bars! model #())
     (set-art! model #f)
     (set-lyrics! model '((status . "none"))))
    (_ #f)))

(define (mpris-message! model message send!)
  (hearth-service-decode (scm->json-string message))
  (let ((status (field message "status"))
        (previous (field (envelope model) "status")))
    (set-envelope! model message)
    (set-received! model ((model-clock model)))
    (set-seeked! model #f)
    (cond ((equal? status "unavailable")
           (set-status! model (string-append "Media unavailable: "
                                             (text-or (field message "error") "unknown reason"))))
          ((equal? previous "unavailable") (set-status! model #f)))
    (follow-player! model send!)))

(define (media-message! model message send!)
  (match (field message "type")
    ("result"
     (when (and (pending model) (equal? (field message "request_id") (pending model)))
       (set-pending! model #f)
       (set-status! model
         (match (field message "status")
           ((or "applied" "executed") #f)
           ("rejected" "Action rejected; inspect current state")
           (_ "Action outcome unknown; inspect current state")))))
    (_ (cond ((equal? (field message "service") "mpris") (mpris-message! model message send!))
             ((equal? (field message "service") "pipewire") (set-audio! model message))
             ((equal? (field message "type") "unavailable") (media-disconnected! model))
             (else (extras-message! model message send!))))))

;;; Audio outputs

(define (outputs model)
  (let ((state (field (audio model) "state")))
    (filter (lambda (node)
              (and (equal? (field node "kind") "sink") (field node "ready")
                   (integer? (field node "serial"))))
            (vector-items (field state "nodes")))))

(define (default-output? model node)
  (equal? (field (field (field (audio model) "state") "defaults") "sink")
          (field node "name")))

(define (output-name node)
  (text-or (field node "description") (text-or (field node "name") "Unknown output")))

;;; The cover: the visualiser round a dial that holds the art

(define bar-gap 12)

(define (with-alpha color alpha)
  (vector (vector-ref color 0) (vector-ref color 1) (vector-ref color 2) alpha))

(define (mix a b k)
  (apply vector (map (lambda (i) (+ (vector-ref a i) (* k (- (vector-ref b i) (vector-ref a i)))))
                     (iota 4))))

(define (tenth value) (/ (round (* 10.0 value)) 10))

(define (circle cx cy r)
  (let ((k (tenth (* r 0.5523))))
    (vector (vector "M" (+ cx r) cy)
            (vector "C" (+ cx r) (+ cy k) (+ cx k) (+ cy r) cx (+ cy r))
            (vector "C" (- cx k) (+ cy r) (- cx r) (+ cy k) (- cx r) cy)
            (vector "C" (- cx r) (- cy k) (- cx k) (- cy r) cx (- cy r))
            (vector "C" (+ cx k) (- cy r) (+ cx r) (- cy k) (+ cx r) cy)
            #("Z"))))

(define* (path-node key size commands color #:key (order 0) stroke)
  `((key . ,key) (kind . "path") (order . ,order) (color . ,color)
    (bounds . ,(vector 0 0 size size))
    (path . ((commands . ,commands) (fill . ,(not stroke))
             ,@(if stroke `((stroke . ((width . ,stroke)))) '())))))

;; A path holds 64 commands, so the radial bars are split over several.
(define (visualiser-nodes values count size cover-size reach)
  (let* ((angle-step (/ (* 2 (acos -1)) (max 1 count)))
         (center (/ size 2))
         (width (clamp (- (/ 360.0 (max 1 count)) 2) 0.5 16))
         (inner (+ (/ cover-size 2) bar-gap (/ width 2)))
         (commands
          (map (lambda (i)
                 (let* ((raw (if (< i (vector-length values)) (vector-ref values i) 0))
                        (outer (+ inner (* reach (clamp raw 0.01 1))))
                        (dx (cos (* i angle-step)))
                        (dy (sin (* i angle-step))))
                   (list (vector "M" (tenth (+ center (* inner dx))) (tenth (+ center (* inner dy))))
                         (vector "L" (tenth (+ center (* outer dx))) (tenth (+ center (* outer dy)))))))
               (iota count))))
    (let loop ((rest commands) (index 0))
      (if (null? rest)
          '()
          (let ((here (min 32 (length rest))))
            (cons (path-node (format #f "media-bars-~a" index) size
                             (apply vector (concatenate (take rest here)))
                             (theme-color 'primary) #:stroke width)
                  (loop (drop rest here) (+ index 1))))))))

;; Three fine circles and the four points of the compass round the cover.
(define (astrolabe-nodes size)
  (let* ((center (/ size 2))
         (ink (theme-color 'primary))
         (ring (lambda (key radius alpha)
                 (path-node key size (circle center center radius) (with-alpha ink alpha) #:stroke 1)))
         (points (append-map
                  (match-lambda
                    ((dx . dy)
                     (let ((x (+ center (* dx (- center 8)))) (y (+ center (* dy (- center 8)))))
                       (list (vector "M" x (- y 6)) (vector "L" (+ x 6) y)
                             (vector "L" x (+ y 6)) (vector "L" (- x 6) y) #("Z")))))
                  '((0 . -1) (1 . 0) (0 . 1) (-1 . 0)))))
    (list (ring "media-ring-outer" (- center 8) 0.4)
          (ring "media-ring-inner" (- center 13) 0.18)
          (path-node "media-ring-points" size (list->vector points) (with-alpha ink 0.8) #:order 1))))

(define (cover-nodes model image size cover-size)
  (let* ((center (/ size 2))
         (inset (- center (/ cover-size 2)))
         (dial (+ (/ cover-size 2) 6)))
    (append
     (visualiser-nodes (bars model) (field (settings model) "bars") size cover-size
                       (if (spread? model) 44 38))
     (if (spread? model) (astrolabe-nodes size) '())
     (list (path-node "media-dial" size (circle center center dial)
                      (mix (theme-color 'surface) #(0 0 0 1) 0.35) #:order 1)
           (path-node "media-dial-rim" size (circle center center dial)
                      (with-alpha (theme-color 'primary) 0.32) #:order 2 #:stroke 1)
           (path-node "media-dial-inner" size (circle center center (- dial 4))
                      (with-alpha (theme-color 'primary) 0.18) #:order 2 #:stroke 1)
           (if image
               `((key . "media-art") (kind . "image") (order . 3) (image . ,image)
                 (bounds . ,(vector inset inset cover-size cover-size)))
               (path-node "media-art-empty" size (circle center center (/ cover-size 2))
                          (theme-color 'surface-raised) #:order 3))))))

;;; The view

(define (lyric-lines model)
  (let ((lines (lyrics-ready model)))
    (cond ((pair? lines)
           (map (lambda (line) (cons (vector-ref line 0) (text-or (vector-ref line 1) ". . .")))
                lines))
          ((or (not (lyrics model)) (equal? (field (lyrics model) "status") "loading")) 'loading)
          (else 'none))))

(define (lyric-info model)
  (let* ((message (lyrics model))
         (candidate (field message "candidate")))
    (cond ((lyrics-ready model)
           (list (format #f "Backend: ~a" (field message "backend"))
                 (format #f "Selected candidate: ~a | ~a | ~a"
                         (text-or (field candidate "title") "")
                         (text-or (field candidate "artist") "")
                         (text-or (field candidate "album") ""))
                 (format #f "Offset: ~a ms" (inexact->exact (round (field message "offset"))))))
          ((or (not message) (equal? (field message "status") "loading")) '("Loading..."))
          (else '("No lyrics found")))))

(define (first-eight items) (take items (min 8 (length items))))

(define (player-choices model player)
  (cons (and player (player-identity player (aliases model)))
        (map (lambda (other)
               (match (player-key other)
                 ((name owner)
                  (list (format #f "~a ~a" name owner) (player-identity other (aliases model))
                        (and player (equal? (player-key other) (player-key player)))
                        (list 'player name owner)))))
             (first-eight (players model)))))

(define (output-choices model)
  (let* ((all (outputs model))
         (current (or (find (lambda (node) (default-output? model node)) all)
                      (and (pair? all) (car all)))))
    (cons (and current (output-name current))
          (map (lambda (node)
                 (list (format #f "~a" (field node "id")) (output-name node)
                       (default-output? model node) (list 'output (field node "id"))))
               (first-eight all)))))

(define (track-fields player)
  (let ((caps (field player "capabilities"))
        (playing? (equal? (field player "playback_status") "playing")))
    `((title . ,(text-or (metadata player "title") "Unknown title"))
      (artist . ,(text-or (artist-text player) "Unknown artist"))
      (album . ,(text-or (metadata player "album") #f))
      (playing . ,playing?)
      (play-pause . ,(eq? #t (field caps (if playing? "pause" "play"))))
      (previous . ,(eq? #t (field caps "previous")))
      (next . ,(eq? #t (field caps "next")))
      (shuffle . ,(field player "shuffle"))
      (loop . ,(field player "loop_status")))))

(define (media-nodes model)
  (let* ((player (active model))
         (big? (spread? model))
         (size (if big? 420 312))
         (image (let ((image (and (art model) (field (art model) "image"))))
                  (and (pair? image) image)))
         (length (if player (length-seconds player) 0)))
    (panel-view-nodes! (drawing model) "media-panel"
      (media-view
       #:big? big?
       #:art (cover-nodes model image size (if big? 290 200))
       #:art-size size
       #:mark (and (not image)
                   (if (equal? (field (art model) "status") "error") "broken_image" "art_track"))
       #:track (and player (track-fields player))
       #:position (position-seconds model player)
       #:length length
       #:seekable? (and (> length 0) (eq? #t (field (field player "capabilities") "seek")))
       #:token (format #f "~s" (list (and player (player-key player))
                                     (and (track model) (take (track model) 4))))
       #:lyrics (if player (lyric-lines model) 'none)
       #:current (current-line model)
       #:info (lyric-info model)
       #:players (player-choices model player)
       #:outputs (output-choices model)
       #:empty-hint (if (equal? (field (envelope model) "status") "unavailable")
                        (or (status model) "Media service unavailable")
                        "Play something for it to show up here!")
       #:status (status model)))))

;;; Actions

(define (request-id! model)
  (set-serial! model (+ 1 (serial model)))
  (format #f "media-~a" (serial model)))

(define (dispatch! model player action send!)
  (unless (pending model)
    (let ((id (request-id! model)))
      (when (try-send send! "media-action"
                      `((request_id . ,id) (name . ,(field player "name"))
                        (owner . ,(field player "owner")) (action . ,action)))
        (set-pending! model id)
        (set-status! model #f)))))

;; SetPosition needs the track's object path; a player without one only seeks
;; relative to where it is.
(define (seek-to! model player target send!)
  (let* ((length (length-seconds player))
         (target (clamp target 0 (if (> length 0) length target)))
         (id (metadata player "track_id"))
         (micro (lambda (seconds) (inexact->exact (round (* 1000000 seconds))))))
    (when (and (eq? #t (field (field player "capabilities") "seek")) (not (pending model)))
      (dispatch! model player
                 (if (string? id)
                     `((action . "set_position") (track_id . ,id) (position_us . ,(micro target)))
                     `((action . "seek")
                       (offset_us . ,(micro (- target (position-seconds model player))))))
                 send!)
      (when (pending model)
        (set-seeked! model target)
        (set-received! model ((model-clock model)))))))

(define (perform! model action send!)
  (let ((player (active model)))
    (match action
      (('player name owner)
       (set-manual! model (cons name owner))
       (try-send send! "media-extras" `((type . "player") (name . ,name) (owner . ,owner)))
       (follow-player! model send!))
      (('output id)
       (let ((node (find (lambda (node) (equal? id (field node "id"))) (outputs model))))
         (when node
           (try-send send! "audio"
                     `((type . "action") (request_id . ,(request-id! model))
                       (request . ((session . ,(field (field (audio model) "state") "session"))
                                   (id . ,id) (serial . ,(field node "serial"))
                                   (action . ((action . "default"))))))))))
      (('transport name) (when player (dispatch! model player `((action . ,name)) send!)))
      (('shuffle)
       (when player
         (dispatch! model player
                    `((action . "shuffle") (value . ,(not (eq? #t (field player "shuffle")))))
                    send!)))
      (('loop)
       (when player
         (dispatch! model player
                    `((action . "loop")
                      (value . ,(match (field player "loop_status")
                                  ("none" "track")
                                  ("track" "playlist")
                                  (_ "none"))))
                    send!)))
      (('lyric time)
       (when player
         (seek-to! model player (+ time (field (lyrics model) "offset")) send!)))
      (('seek fraction)
       (when player
         (seek-to! model player (* fraction (length-seconds player)) send!)))))
  #t)

(define (media-event! model message send!)
  (panel-view-event! (drawing model) message (lambda (action _) (perform! model action send!))))

(define (media-activate! model key send!) (media-event! model key send!))

(define (media-input! model message send!)
  (cond ((equal? (plain-key message) "Escape")
         (set-closed! model #t)
         #t)
        (else (media-event! model message send!))))

;; #t when the visible clock or the current lyric has moved.
(define (media-tick! model)
  (let* ((player (active model))
         (next (list (inexact->exact (floor (position-seconds model player))) (current-line model)))
         (changed? (not (equal? next (shown model)))))
    (when changed? (set-shown! model next))
    changed?))

(define (watch! model visible? send!)
  (set-watched! model visible?)
  (try-send send! "media-extras" `((type . "watch") (active . ,visible?))))

;;; Panel hooks for (hearth panel-host)

(export make-panel panel-nodes panel-data panel-message! panel-activate! panel-worker-specs
        panel-input! panel-input-stale? panel-tick! panel-closed? panel-start! panel-visible!
        panel-active-player panel-embed!)
(define (make-panel _name) (make-media-ui))
;; The dashboard hides its pages before starting them; on its own the panel is in view.
(define (panel-start! model send!)
  (when (eq? (watched model) 'unset)
    (watch! model #t send!)))
(define (panel-visible! model visible? send!)
  (watch! model visible? send!))
(define (panel-active-player model) (active model))
;; Drawn as the page of a book, which gives it the room of the spread layout.
(define (panel-embed! model _x _y _w _h) (set-spread! model #t))
(define (panel-nodes model) (media-nodes model))
(define (panel-data model) (media-data model))
(define (panel-worker-specs _model)
  (list (panel-worker "media" "hearth-service" #("mpris"))
        `((name . "media-action") (program . ,(string-append (panel-bin-directory) "/hearth-service"))
          (arguments . #("mpris" "--action")) (oneshot . #t))
        (panel-worker "audio" "hearth-audio" #())
        (media-worker-spec "media-extras")))
(define (panel-message! model worker message send!)
  (cond ((equal? worker "audio")
         (set-audio! model (panel-service-envelope message "pipewire")))
        ((member worker '("media" "media-action")) (media-message! model message send!))
        ((equal? worker "media-extras") (extras-message! model message send!))
        (else (error "Unknown media worker" worker)))
  #t)
(define (panel-activate! model key send!) (media-activate! model key send!) #t)
(define (panel-input! model message _channel _epoch _applied _sequence send!)
  (media-input! model message send!))
;; The visualiser redraws constantly, so most input trails the newest scene; a
;; control of a replaced player or track has a key that resolves to nothing.
(define (panel-input-stale? _model _message) #t)
(define (panel-tick! model _now) (media-tick! model))
(define (panel-closed? model) (media-closed? model))
