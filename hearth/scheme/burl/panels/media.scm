(define-module (burl panels media)
  #:declarative? #f
  #:use-module (burl panel-kit)
  #:use-module (burl media-worker)
  #:use-module (burl icons)
  #:use-module (hearth ui)
  #:use-module (services)
  #:use-module (hearth controls)
  #:use-module (hearth theme)
  #:use-module (json)
  #:use-module (ice-9 match)
  #:use-module (srfi srfi-1)
  #:use-module (srfi srfi-9)
  #:export (make-media-ui media-message! media-nodes media-data media-activate!
            media-input! media-tick! media-closed? media-disconnected!
            media-length-text))

(define (field value key) (and (list? value) (ui-field value key)))
(define (text-or value fallback)
  (if (and (string? value) (not (string-null? value)))
      (string-join (string-tokenize value) " ")
      fallback))
(define (vector-items value) (if (vector? value) (vector->list value) '()))
(define (clamp value low high) (max low (min high value)))

;;; Geometry

(define panel-width 1000)
(define panel-height 360)
(define column-width 300)
(define bar-gap 12)
(define seek-steps 40)
(define lyric-context 3)

;; The page of a book, which has the whole panel to itself.
(define spread-width 1000)
(define spread-height 650)

(define-record-type <media-ui>
  (%make-media-ui clock envelope received seeked settings manual view identity track
                  lyrics art bars audio pending serial status buttons menu info?
                  browse wheel drag shown watched closed? spread?)
  media-ui?
  (clock model-clock)
  (envelope envelope set-envelope!)
  (received received set-received!)
  (seeked seeked set-seeked!)
  (settings settings set-settings!)
  (manual manual set-manual!)
  (view view set-view!)
  (identity identity set-identity!)
  (track track set-track!)
  (lyrics lyrics set-lyrics!)
  (art art set-art!)
  (bars bars set-bars!)
  (audio audio set-audio!)
  (pending pending set-pending!)
  (serial serial set-serial!)
  (status status set-status!)
  (buttons buttons set-buttons!)
  (menu menu set-menu!)
  (info? info? set-info!)
  (browse browse set-browse!)
  (wheel wheel set-wheel!)
  (drag drag set-drag!)
  (shown shown set-shown!)
  (watched watched set-watched!)
  (closed? media-closed? set-closed!)
  (spread? spread? set-spread!))

(define (visual-size model) (if (spread? model) 420 312))
(define (cover-size model) (if (spread? model) 290 200))
(define (bar-reach model) (if (spread? model) 44 38))
(define (slider-width model) (if (spread? model) 860 204))

(define* (make-media-ui #:key (clock panel-monotonic-ms))
  (%make-media-ui clock #f 0 #f (media-settings #f "") #f 0 #f #f #f #f #() #f #f 0 #f '()
                  #f #f 0 0 #f #f 'unset #f #f))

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

(define (media-length-text seconds)
  (let* ((total (inexact->exact (floor (max 0 seconds))))
         (hours (quotient total 3600))
         (minutes (quotient (remainder total 3600) 60))
         (rest (remainder total 60)))
    (if (> hours 0)
        (format #f "~a:~2,'0d:~2,'0d" hours minutes rest)
        (format #f "~a:~2,'0d" minutes rest))))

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

(define (bump! model)
  (set-view! model (+ 1 (view model)))
  (set-buttons! model '()))

(define (try-send send! worker request)
  (catch #t
    (lambda () (send! worker request) #t)
    (lambda _ #f)))

(define (track-signature player)
  (and player
       (list (artist-text player) (or (metadata player "title") "")
             (or (metadata player "album") "") (length-seconds player)
             (metadata player "art_url") (metadata player "url"))))

;; Retires the keys of a replaced player or track, and asks for its art and lyrics.
(define (follow-player! model send!)
  (let* ((player (active model))
         (next (cons (and player (player-key player)) (map player-key (players model))))
         (signature (track-signature player)))
    (unless (equal? next (identity model))
      (set-identity! model next)
      (set-drag! model #f)
      (bump! model))
    (unless (equal? signature (track model))
      (let ((text (lambda (value) (if (string? value) value 'null)))
            (previous (track model)))
        (set-track! model signature)
        ;; The worker answers only for the part that changed.
        (unless (and previous signature (equal? (take previous 4) (take signature 4)))
          (set-lyrics! model #f)
          (set-browse! model 0)
          (set-drag! model #f)
          (bump! model))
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
  (set-drag! model #f)
  (bump! model)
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
         (set-lyrics! model message)
         (set-browse! model 0)
         (bump! model))))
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

;;; Nodes

(define icon-fallbacks
  '(("play_arrow" . "▶") ("pause" . "❚❚") ("skip_previous" . "|◀") ("skip_next" . "▶|")
    ("shuffle" . "⇄") ("repeat" . "↻") ("repeat_one" . "↻1") ("lyrics" . "♪")
    ("more_vert" . "⋮") ("queue_music" . "♫") ("art_track" . "♫") ("broken_image" . "!")
    ("sentiment_sad" . "☹") ("check" . "✓") ("animated_images" . "♫") ("music_off" . "✕")
    ("expand_less" . "▴") ("speaker" . "♪") ("no_sound" . "✕")))

(define (glyph key name size color)
  (let ((icon (false-if-exception (icon-text name))))
    (list `((key . ,key) (kind . "text") (order . 2)
            (text . ,(or icon (assoc-ref icon-fallbacks name) "?"))
            ,@(if icon `((font_family . ,(icon-family #t))) '())
            (font_size . ,size) (color . ,color) (layout . ((shrink . 0)))))))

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

(define* (rounded width height radius #:optional (right radius))
  (let ((r (min radius (/ width 2) (/ height 2)))
        (s (min right (/ width 2) (/ height 2))))
    (vector (vector "M" r 0) (vector "L" (- width s) 0) (vector "Q" width 0 width s)
            (vector "L" width (- height s)) (vector "Q" width height (- width s) height)
            (vector "L" r height) (vector "Q" 0 height 0 (- height r))
            (vector "L" 0 r) (vector "Q" 0 0 r 0) #("Z"))))

(define* (path-node key width height commands color #:key (order 0) stroke)
  `((key . ,key) (kind . "path") (order . ,order) (color . ,color)
    (bounds . ,(vector 0 0 width height))
    (path . ((commands . ,commands) (fill . ,(not stroke))
             ,@(if stroke `((stroke . ((width . ,stroke)))) '())))))

;; A node with a repeated field would keep the later, original value on the wire.
(define (set-head nodes . entries)
  (cons (append entries
                (remove (lambda (field) (assq (car field) entries)) (car nodes)))
        (cdr nodes)))

;; A path holds 64 commands, so the radial bars are split over several.
(define (visualiser-nodes model values count)
  (let* ((angle-step (/ (* 2 (acos -1)) (max 1 count)))
         (size (visual-size model))
         (center (/ size 2))
         (width (clamp (- (/ 360.0 (max 1 count)) 2) 0.5 16))
         (inner (+ (/ (cover-size model) 2) bar-gap (/ width 2)))
         (commands
          (map (lambda (i)
                 (let* ((raw (if (< i (vector-length values)) (vector-ref values i) 0))
                        (outer (+ inner (* (bar-reach model) (clamp raw 0.01 1))))
                        (dx (cos (* i angle-step)))
                        (dy (sin (* i angle-step))))
                   (list (vector "M" (tenth (+ center (* inner dx))) (tenth (+ center (* inner dy))))
                         (vector "L" (tenth (+ center (* outer dx))) (tenth (+ center (* outer dy)))))))
               (iota count))))
    (let loop ((rest commands) (index 0))
      (if (null? rest)
          '()
          (let ((here (min 32 (length rest))))
            (cons (path-node (format #f "media-bars-~a" index) size size
                             (apply vector (concatenate (take rest here)))
                             (theme-color 'primary) #:stroke width)
                  (loop (drop rest here) (+ index 1))))))))

(define (cover-nodes model)
  (let* ((image (and (art model) (field (art model) "image")))
         (visual-size (visual-size model))
         (center (/ visual-size 2))
         (cover-size (cover-size model))
         (inset (- center (/ cover-size 2)))
         (dial (+ (/ cover-size 2) 6))
         (failed? (equal? (field (art model) "status") "error"))
         (count (field (settings model) "bars")))
    (apply layout-row "media-cover"
           `((width . ,visual-size) (height . ,visual-size) (shrink . 0) (self . "center")
             (align . "center") (justify . "center"))
           (append
            (map list (visualiser-nodes model (bars model) count))
            (if (spread? model) (list (astrolabe-nodes visual-size)) '())
            (list
             (list (path-node "media-dial" visual-size visual-size (circle center center dial)
                              (mix (theme-color 'surface) #(0 0 0 1) 0.35) #:order 1))
             (list (path-node "media-dial-rim" visual-size visual-size (circle center center dial)
                              (with-alpha (theme-color 'primary) 0.32) #:order 2 #:stroke 1))
             (list (path-node "media-dial-inner" visual-size visual-size
                              (circle center center (- dial 4))
                              (with-alpha (theme-color 'primary) 0.18) #:order 2 #:stroke 1)))
            (if (pair? image)
                (list (list `((key . "media-art") (kind . "image") (order . 3) (image . ,image)
                              (bounds . ,(vector inset inset cover-size cover-size)))))
                (list (list (path-node "media-art-empty" visual-size visual-size
                                       (circle center center (/ cover-size 2))
                                       (theme-color 'surface-raised) #:order 3))
                      (set-head (glyph "media-art-icon"
                                       (if failed? "broken_image" "art_track") 70
                                       (theme-color 'text-muted))
                                '(order . 4))))))))

(define (register! model key action)
  (set-buttons! model (acons key action (buttons model)))
  key)

(define (generation-key model name) (format #f "view-~a-~a" (view model) name))

(define (button model name action icon width height fill ink radius enabled?)
  (let* ((key (generation-key model name))
         (nodes (layout-row key `((width . ,width) (height . ,height) (shrink . 0)
                                  (align . "center") (justify . "center"))
                  (list `((key . ,(string-append key "-bg")) (kind . "rect")
                          (bounds . ,(vector 0 0 width height)) (radius . ,radius)
                          (color . ,(if enabled?
                                        fill
                                        (with-alpha fill (* 0.4 (vector-ref fill 3)))))))
                  (glyph (string-append key "-icon") icon 20
                         (if enabled? ink (with-alpha ink 0.45))))))
    (when enabled? (register! model key action))
    (set-head nodes `(input . ,enabled?) '(input_role . "button") '(transitions . ((offset . 80)))
              '(states . ((hover . ((offset . #(0 -1)))) (pressed . ((offset . #(0 1)))))))))

(define (transport-row model player)
  (let* ((caps (field player "capabilities"))
         (playing? (equal? (field player "playback_status") "playing"))
         (shuffle (field player "shuffle"))
         (repeat (field player "loop_status"))
         (clear (with-alpha (theme-color 'primary) 0))
         (play-size (if (spread? model) 64 52))
         (flat (lambda (name action icon enabled? on?)
                 (button model name action icon 44 44 clear
                         (theme-color (if on? 'primary 'text)) 22 enabled?))))
    (layout-row "media-transport" `((gap . ,(if (spread? model) 14 6)) (align . "center")
                                    (shrink . 0))
      (flat "shuffle" '(shuffle) "shuffle" (boolean? shuffle) (eq? shuffle #t))
      (flat "previous" '(transport "previous") "skip_previous" (eq? #t (field caps "previous")) #f)
      (let ((nodes (button model "play-pause" '(transport "play_pause")
                           (if playing? "pause" "play_arrow") play-size play-size
                           (with-alpha (theme-color 'primary) 0.03) (theme-color 'primary)
                           (/ play-size 2)
                           (eq? #t (field caps (if playing? "pause" "play"))))))
        (append nodes
                (list (cons `(parent . ,(field (car nodes) "key"))
                            (path-node "media-play-ring" play-size play-size
                                       (circle (/ play-size 2) (/ play-size 2) (- (/ play-size 2) 1))
                                       (with-alpha (theme-color 'primary) 0.8)
                                       #:order 1 #:stroke 1.5)))))
      (flat "next" '(transport "next") "skip_next" (eq? #t (field caps "next")) #f)
      (flat "loop" '(loop) (if (equal? repeat "track") "repeat_one" "repeat")
            (string? repeat) (and (member repeat '("track" "playlist")) #t)))))

(define diamond (vector (vector "M" 7 0) (vector "L" 14 7) (vector "L" 7 14) (vector "L" 0 7) #("Z")))

;; Three fine circles and the four points of the compass round the cover.
(define (astrolabe-nodes size)
  (let* ((center (/ size 2))
         (ink (theme-color 'primary))
         (ring (lambda (key radius alpha)
                 (path-node key size size (circle center center radius) (with-alpha ink alpha)
                            #:stroke 1)))
         (points (append-map
                  (match-lambda
                    ((dx . dy)
                     (let ((x (+ center (* dx (- center 8)))) (y (+ center (* dy (- center 8)))))
                       (list (vector "M" x (- y 6)) (vector "L" (+ x 6) y)
                             (vector "L" x (+ y 6)) (vector "L" (- x 6) y) #("Z")))))
                  '((0 . -1) (1 . 0) (0 . 1) (-1 . 0)))))
    (list (ring "media-ring-outer" (- center 8) 0.4)
          (ring "media-ring-inner" (- center 13) 0.18)
          (path-node "media-ring-points" size size (list->vector points) (with-alpha ink 0.8)
                     #:order 1))))

(define (slider-nodes model fraction seekable?)
  (let* ((slider-width (slider-width model))
         (filled (* slider-width (clamp fraction 0 1)))
         (rect (lambda (key x y w h color order)
                 (list `((key . ,key) (kind . "rect") (order . ,order) (color . ,color)
                         (bounds . ,(vector x y w h))))))
         (step (/ slider-width seek-steps)))
    (apply layout-row "media-slider"
           `((width . ,slider-width) (height . 24) (shrink . 0))
           (rect "media-slider-track" 0 11 slider-width 2
                 (with-alpha (theme-color 'primary) 0.28) 0)
           (rect "media-slider-fill" 0 11 (max 0.1 filled) 2 (theme-color 'primary) 1)
           (list `((key . "media-slider-handle") (kind . "path") (order . 2)
                   (color . ,(theme-color 'primary))
                   (bounds . ,(vector (clamp (- filled 7) 0 (- slider-width 14)) 5 14 14))
                   (path . ((commands . ,diamond) (fill . #t)))))
           (if seekable?
               (map (lambda (i)
                      (list `((key . ,(format #f "media-seek-~a" i)) (kind . "rect") (order . 3)
                              (color . #(0 0 0 0)) (input . #t)
                              (bounds . ,(vector (* i step) 0 step 24)))))
                    (iota seek-steps))
               '()))))

(define* (label key value size color #:key (weight #f) (style '()))
  (let ((nodes (layout-text key value #:size size #:color color #:style style)))
    (if weight (set-head nodes `(font_weight . ,weight)) nodes)))

(define (spacer key height)
  (layout-row key `((height . ,height) (shrink . 0))))

(define (details-column model player)
  (layout-column "media-details" `((width . ,column-width) (shrink . 0) (justify . "center")
                                   (gap . 4))
    (track-nodes model player (theme-font-size 'large) (theme-font-size 'larger))
    (spacer "media-gap-time" 28)
    (time-row model player)
    (spacer "media-gap-buttons" 16)
    (transport-row model player)
    (status-line model)))

(define (track-nodes model player title-size artist-size)
  (let ((album (text-or (metadata player "album") #f)))
    (layout-column "media-track" '((gap . 6) (shrink . 0))
      (set-head (layout-text "media-title" (text-or (metadata player "title") "Unknown title")
                             #:size title-size #:color (theme-color 'text) #:overflow "wrap")
                '(font_weight . 500))
      (label "media-artist" (text-or (artist-text player) "Unknown artist")
             artist-size (theme-color 'primary))
      (and album (label "media-album" album (theme-font-size 'normal) (theme-color 'text-muted))))))

(define (status-line model)
  (and (status model)
       (label "media-status" (status model) (theme-font-size 'small) (theme-color 'danger))))

(define (time-row model player)
  (let* ((length (length-seconds player))
         (position (if (drag model)
                       (* (cdr (drag model)) length)
                       (position-seconds model player)))
         (time (lambda (key value side)
                 (layout-row (string-append key "-box")
                             `((width . 40) (shrink . 0)
                               (justify . ,(if (spread? model) side "center")))
                   (label key value (theme-font-size 'smaller) (theme-color 'text-muted))))))
    (layout-row "media-time" '((gap . 8) (align . "center") (justify . "center") (shrink . 0))
      (time "media-position" (media-length-text position) "start")
      (slider-nodes model (if (> length 0) (/ position length) 0)
                    (and (> length 0) (eq? #t (field (field player "capabilities") "seek"))))
      (time "media-length" (media-length-text length) "end"))))

(define (lyric-row model lines index current middle)
  (let ((key (format #f "media-lyric-slot-~a" index)))
    (if (< -1 index (length lines))
        (let* ((line (list-ref lines index))
               (words (text-or (vector-ref line 1) ". . ."))
               (distance (abs (- index middle)))
               (color (if (= index current)
                          (theme-color 'primary)
                          (with-alpha (theme-color 'text-muted)
                                      (list-ref '(1.0 0.85 0.6 0.35)
                                                (min distance lyric-context)))))
               (key (generation-key model (format #f "lyric-~a" index))))
          (register! model key (list 'lyric (vector-ref line 0)))
          (set-head (layout-text key words #:color color #:overflow "wrap"
                                 #:size (theme-font-size
                                         (cond ((spread? model) (if (= index current) 'large 'larger))
                                               ((= index current) 'larger)
                                               (else 'normal))))
                    '(input . #t) '(input_role . "button")
                    `(font_weight . ,(if (= index current) 600 400))
                    `(states . ((hover . ((offset . #(2 0))))))))
        (layout-text key " " #:size (theme-font-size 'normal)))))

(define (lyric-list model)
  (let* ((lines (lyrics-ready model))
         (state (field (lyrics model) "status"))
         (muted (theme-color 'text-muted))
         (style `((height . ,(if (spread? model) 250 200)) (shrink . 0) (justify . "center")
                  (gap . ,(if (spread? model) 10 8))))
         (notice (lambda (icon text)
                   (layout-column "media-lyrics-list" (append style '((align . "center")))
                     (glyph "media-lyrics-notice-icon" icon 40 muted)
                     (label "media-lyrics-notice" text (theme-font-size 'larger) muted)))))
    (cond
     ((and lines (pair? lines))
      (let* ((count (length lines))
             (current (current-line model))
             (middle (clamp (+ (max 0 current) (browse model)) 0 (- count 1))))
        (apply layout-column "media-lyrics-list" style
               (list `((key . "media-lyrics-wheel") (kind . "rect") (order . -1)
                       (color . #(0 0 0 0)) (input . "wheel")
                       (layout . ((position . "absolute") (left . 0) (top . 0)
                                  (right . 0) (bottom . 0)))))
               (map (lambda (offset)
                      (lyric-row model lines (+ middle offset) current middle))
                    (iota (+ 1 (* 2 lyric-context)) (- lyric-context))))))
     ((or (not (lyrics model)) (equal? state "loading")) (notice "lyrics" "Loading lyrics..."))
     (else (notice "sentiment_sad" "No lyrics found")))))

(define (card-background key)
  (layout-fill key (theme-color 'surface-raised)))

(define (info-popup model)
  (let* ((message (lyrics model))
         (candidate (field message "candidate"))
         (muted (theme-color 'text-muted))
         (line (lambda (key text)
                 (layout-text key text #:color muted #:overflow "wrap"
                              #:size (theme-font-size 'smaller)))))
    (set-head
     (apply layout-column "media-info-popup"
            '((position . "absolute") (top . 30) (right . 0) (width . 280) (gap . 4)
              (padding . 12))
            (card-background "media-info-bg")
            (cond
             ((lyrics-ready model)
              (list (line "media-info-backend"
                          (format #f "Backend: ~a" (field message "backend")))
                    (line "media-info-candidate"
                          (format #f "Selected candidate: ~a | ~a | ~a"
                                  (text-or (field candidate "title") "")
                                  (text-or (field candidate "artist") "")
                                  (text-or (field candidate "album") "")))
                    (line "media-info-offset"
                          (format #f "Offset: ~a ms"
                                  (inexact->exact (round (field message "offset")))))))
             ((or (not message) (equal? (field message "status") "loading"))
              (list (line "media-info-loading" "Loading...")))
             (else (list (line "media-info-none" "No lyrics found")))))
     '(order . 20))))

(define (menu-item model key action icon text)
  (register! model key action)
  (set-head (layout-row key '((gap . 8) (align . "center") (padding . #(6 12 6 12)))
              (layout-fill (string-append key "-bg") (theme-color 'surface-raised)
                           #:states `((focus . ((color . ,(theme-color 'primary-soft))))))
              (if icon
                  (glyph (string-append key "-icon") icon 16 (theme-color 'primary))
                  (spacer (string-append key "-icon") 16))
              (label (string-append key "-text") text (theme-font-size 'normal)
                     (theme-color 'text)))
            '(input . #t) '(input_role . "button")
            '(states . ((hover . ((offset . #(2 0))))))))

(define (split-button model name icon text enabled? items)
  (let* ((open? (eq? (menu model) name))
         (key (format #f "media-menu-~a" name)))
    (when enabled? (register! model key (list 'menu name)))
    (set-head
     (layout-row key `((width . ,(if (spread? model) 270 column-width)) (height . 34) (shrink . 0)
                       (gap . 8) (align . "center")
                       (padding . ,(if (spread? model) 0 #(0 10 0 10))))
       (layout-fill (string-append key "-bg") (with-alpha (theme-color 'primary) 0)
                    #:radius 6
                    #:states `((hover . ((color . ,(with-alpha (theme-color 'primary) 0.1))))))
       (glyph (string-append key "-icon") icon 16 (theme-color 'primary))
       (label (string-append key "-label") text (theme-font-size 'normal)
              (theme-color (if enabled? 'text 'text-muted)) #:style '((grow . 1) (shrink . 1)))
       (and enabled? (glyph (string-append key "-arrow") "expand_less" 16
                            (theme-color 'text-muted)))
       (and open?
            (set-head
             (apply layout-column (string-append key "-list")
                    '((position . "absolute") (left . 0) (right . 0) (bottom . 38)
                      (max_height . 220))
                    (card-background (string-append key "-list-bg"))
                    items)
             '(order . 30))))
     `(input . ,enabled?) '(input_role . "button")
     `(order . ,(if open? 10 1)))))

(define (player-menu model player)
  (let ((all (players model)))
    (split-button
     model 'players
     (if player "animated_images" "music_off")
     (if player (player-identity player (aliases model)) "No players")
     (pair? all)
     (map (lambda (other index)
            (menu-item model (generation-key model (format #f "player-~a" index))
                       (cons 'player (player-key other))
                       (and player (equal? (player-key other) (player-key player)) "check")
                       (player-identity other (aliases model))))
          (take all (min 8 (length all))) (iota (min 8 (length all)))))))

(define (output-menu model)
  (let* ((all (outputs model))
         (current (or (find (lambda (node) (default-output? model node)) all)
                      (and (pair? all) (car all)))))
    (split-button
     model 'outputs
     (if current "speaker" "no_sound")
     (if current (output-name current) "No outputs")
     (pair? all)
     (map (lambda (node)
            (menu-item model (generation-key model (format #f "output-~a" (field node "id")))
                       (list 'output node)
                       (and (default-output? model node) "check")
                       (output-name node)))
          (take all (min 8 (length all)))))))

(define (lyrics-column model player)
  (layout-column "media-lyrics" `((width . ,column-width) (shrink . 0) (gap . 10))
    (layout-row "media-lyrics-header" '((gap . 8) (align . "center") (shrink . 0))
      (glyph "media-lyrics-icon" "lyrics" 18 (theme-color 'text))
      (label "media-lyrics-title" "Lyrics" (theme-font-size 'larger) (theme-color 'text)
             #:style '((grow . 1)))
      (begin
        (register! model "media-info" '(info))
        (set-head (layout-row "media-info" '((width . 26) (height . 24) (align . "center")
                                             (justify . "center"))
                    (glyph "media-info-icon" "more_vert" 18 (theme-color 'text)))
                  '(input . #t) '(input_role . "button")
                  '(states . ((hover . ((offset . #(0 -1)))))))))
    (lyric-list model)
    (player-menu model player)
    (output-menu model)
    (and (info? model) (info-popup model))))

(define (empty-column model)
  (let ((muted (theme-color 'text-muted)))
    (layout-column "media-empty" '((grow . 1) (justify . "center") (align . "center") (gap . 8))
      (layout-row "media-empty-badge" '((width . 96) (height . 96) (align . "center")
                                        (justify . "center"))
        (list (path-node "media-empty-shape" 96 96 (circle 48 48 48) (theme-color 'primary-soft)))
        (glyph "media-empty-icon" "queue_music" 44 (theme-color 'text)))
      (label "media-empty-title" "Nothing playing" (theme-font-size 'extra-large)
             (theme-color 'text))
      (label "media-empty-hint"
             (if (equal? (field (envelope model) "status") "unavailable")
                 (or (status model) "Media service unavailable")
                 "Play something for it to show up here!")
             (theme-font-size 'large) muted))))

(define (media-nodes model)
  (set-buttons! model '())
  (let ((player (active model)))
    (list->vector
     (cons
      `((key . "media-focus") (parent . "media-panel") (kind . "rect")
        (bounds . #(0 0 1 1)) (color . #(0 0 0 0)) (input . #t) (autofocus . #t))
      (if (spread? model) (spread-nodes model player) (card-nodes model player))))))

(define (card-nodes model player)
  (apply layout-row "media-panel"
         `((width . ,panel-width) (height . ,panel-height) (padding . 26) (gap . 28))
         (layout-fill "media-plate" (theme-color 'surface) #:order -2)
         (cover-nodes model)
         (if player
             (list (details-column model player) (lyrics-column model player))
             (list (empty-column model)))))

;; The cover and what is playing above, the controls across the foot.
(define (spread-nodes model player)
  (layout-column "media-panel" `((width . ,spread-width) (height . ,spread-height)
                                 (justify . "between") (gap . 12))
    (layout-row "media-stage" '((grow . 1) (gap . 48) (align . "center"))
      (cover-nodes model)
      (if player
          (layout-column "media-details" '((grow . 1) (shrink . 1) (basis . 0) (gap . 26)
                                           (justify . "center"))
            (track-nodes model player 30 18)
            (and (pair? (or (lyrics-ready model) '())) (lyric-list model))
            (status-line model))
          (empty-column model)))
    (and player (time-row model player))
    (and player
         (layout-row "media-foot" '((align . "center") (justify . "between") (shrink . 0))
           (player-menu model player)
           (transport-row model player)
           (output-menu model)))))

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
        (set-received! model ((model-clock model)))
        (set-browse! model 0)))))

(define (media-activate! model key send!)
  (let ((player (active model)))
    (match (assoc-ref (buttons model) key)
      (('menu name) (set-menu! model (and (not (eq? (menu model) name)) name)))
      (('info) (set-info! model (not (info? model))))
      (('player name owner)
       (set-manual! model (cons name owner))
       (set-menu! model #f)
       (try-send send! "media-extras" `((type . "player") (name . ,name) (owner . ,owner)))
       (follow-player! model send!))
      (('output node)
       (set-menu! model #f)
       (try-send send! "audio"
                 `((type . "action") (request_id . ,(request-id! model))
                   (request . ((session . ,(field (field (audio model) "state") "session"))
                               (id . ,(field node "id")) (serial . ,(field node "serial"))
                               (action . ((action . "default"))))))))
      (('transport action) (when player (dispatch! model player `((action . ,action)) send!)))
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
      (_ #f))))

(define (seek-index key)
  (and (string? key) (string-prefix? "media-seek-" key)
       (string->number (substring key (string-length "media-seek-")))))

;; Pointer positions are surface coordinates; the pressed step locates the slider.
(define (media-input! model message send!)
  (let ((event (field message "event"))
        (key (field message "key"))
        (x (field message "x"))
        (player (active model)))
    (cond
     ((and (equal? event "keypress") (equal? (field message "name") "Escape"))
      (set-closed! model #t)
      #t)
     ((and (equal? event "scroll") (lyrics-ready model) (string? key)
           (or (equal? key "media-lyrics-wheel") (string-contains key "-lyric-")))
      (let* ((steps (or (field message "steps_y") 0))
             (delta (if (zero? steps) (/ (or (field message "delta_y") 0) 40) steps))
             (total (+ (wheel model) delta))
             (whole (inexact->exact (truncate total)))
             (count (length (lyrics-ready model)))
             (base (max 0 (current-line model))))
        (set-wheel! model (- total whole))
        (set-browse! model (clamp (+ (browse model) whole) (- base) (- count 1 base)))
        (not (zero? whole))))
     ((and (seek-index key) player (number? x))
      (let ((index (seek-index key)))
        (match event
          ("press"
           (let ((fraction (/ (+ index 0.5) seek-steps)))
             (set-drag! model (cons (- x (* fraction (slider-width model))) fraction))
             #t))
          ((or "drag" "release")
           (and (drag model)
                (let* ((origin (car (drag model)))
                       (fraction (clamp (/ (- x origin) (slider-width model)) 0 1)))
                  (cond ((equal? event "drag") (set-drag! model (cons origin fraction)))
                        (else
                         (set-drag! model #f)
                         (seek-to! model player (* fraction (length-seconds player)) send!)))
                  #t)))
          ("cancel" (set-drag! model #f) #t)
          (_ #f))))
     (else #f))))

;; #t when the visible clock or the current lyric has moved.
(define (media-tick! model)
  (let* ((player (active model))
         (line (current-line model))
         (next (list (inexact->exact (floor (position-seconds model player))) line))
         (changed? (not (equal? next (shown model)))))
    (when changed?
      (unless (and (shown model) (= line (cadr (shown model))))
        (set-browse! model 0))
      (set-shown! model next))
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
;; Drawn as the page of a book, enlarged there from SPREAD-WIDTH by SPREAD-HEIGHT.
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
;; The visualiser redraws constantly, so most input trails the newest scene; keys
;; carry their own generation and a retired one resolves to nothing.
(define (panel-input-stale? _model _message) #t)
(define (panel-tick! model _now) (media-tick! model))
(define (panel-closed? model) (media-closed? model))
