(define-module (burl panels media-view)
  #:pure
  #:use-module (hearth pure)
  #:use-module (hearth view)
  #:use-module (hearth components)
  #:export (media-view))

(define column-width 300)

(define (clamp value low high) (max low (min high value)))

(define (length-text seconds)
  (let* ((total (inexact->exact (floor (max 0 seconds))))
         (hours (quotient total 3600))
         (minutes (quotient (remainder total 3600) 60))
         (rest (remainder total 60))
         (two (lambda (n) (string-pad (number->string n) 2 #\0))))
    (if (> hours 0)
        (string-append (number->string hours) ":" (two minutes) ":" (two rest))
        (string-append (number->string minutes) ":" (two rest)))))

;; A replaced player or track gets new keys, so a press on the old one resolves to nothing.
(define-syntax-rule (retiring token view)
  (each (kept (list token) #:key token) view))

(define (note-line label size tone)
  (text label #:size size #:tone tone))

(define-component (cover nodes size mark)
  (row #:width size #:height size #:shrink 0 #:self "center" #:align "center" #:justify "center"
    (embed nodes #:at #(0 0) #:width size #:height size)
    (and mark (icon mark #:size 70 #:tone 'text-muted #:filled #t))))

(define-component (track-text track title-size artist-size)
  (column #:gap 6 #:shrink 0
    (text (assq-ref track 'title) #:size title-size #:weight 500 #:overflow "wrap")
    (note-line (assq-ref track 'artist) artist-size 'primary)
    (and=> (assq-ref track 'album) (lambda (album) (note-line album 'normal 'text-muted)))))

;;; Transport

(define-component (control glyph action #:key (size 44) on? ring? (fill (tint 'primary 0)))
  (row #:press action #:width size #:height size #:radius (/ size 2) #:shrink 0
       #:align "center" #:justify "center" #:lift (and action 1) #:focus 'press-focus
       #:fill fill #:border (and ring? (tint 'primary 0.8))
    (icon glyph #:size 20 #:filled #t
          #:tone (cond ((not action) (tint 'text 0.45)) (on? 'primary) (else 'text)))))

(define (transport track big?)
  (let* ((loop-status (assq-ref track 'loop))
         (shuffle (assq-ref track 'shuffle))
         (playing? (assq-ref track 'playing))
         (play? (assq-ref track 'play-pause)))
    (row #:gap (if big? 14 6) #:align "center" #:shrink 0
      (control "shuffle" (and (boolean? shuffle) '(shuffle)) #:on? (eq? shuffle #t))
      (control "skip_previous" (and (assq-ref track 'previous) '(transport "previous")))
      (control (if playing? "pause" "play_arrow") (and play? '(transport "play_pause"))
               #:size (if big? 64 52) #:on? #t #:ring? #t #:fill (tint 'primary (if play? 0.03 0.012)))
      (control "skip_next" (and (assq-ref track 'next) '(transport "next")))
      (control (if (equal? loop-status "track") "repeat_one" "repeat") (and (string? loop-status) '(loop))
               #:on? (and (member loop-status '("track" "playlist")) #t)))))

;;; Position

(define diamond (vector (vector "M" 7 0) (vector "L" 14 7) (vector "L" 7 14) (vector "L" 0 7) #("Z")))

(define-component (time-bar position length seekable? width big? token)
  (with-state ((drag #f)) ; (TOKEN . FRACTION) while the pointer holds the handle
    (let* ((held (and drag (equal? (car drag) token) (cdr drag)))
           (position (if held (* held length) position))
           (filled (* width (if (> length 0) (clamp (/ position length) 0 1) 0)))
           (time (lambda (seconds side)
                   (row #:width 40 #:shrink 0 #:justify (if big? side "center")
                     (note-line (length-text seconds) 'smaller 'text-muted))))
           (seek
            (lambda (event)
              (let* ((kind (assoc-ref event "event"))
                     (within (assoc-ref event "within"))
                     (at (and (vector? within) (clamp (vector-ref within 0) 0 1)))
                     (mine? (and drag (equal? (car drag) token))))
                (cond ((and at (or (equal? kind "press") (and mine? (equal? kind "drag"))))
                       (set! drag (cons token at))
                       #t)
                      ((and mine? (equal? kind "release"))
                       (let ((to (or at (cdr drag))))
                         (set! drag #f)
                         (list 'seek to)))
                      ((equal? kind "cancel") (set! drag #f) #t)
                      (else #f))))))
      (row #:gap 8 #:align "center" #:justify "center" #:shrink 0
        (time position "start")
        (row #:width width #:height 24 #:shrink 0 #:input (and seekable? seek)
          (row #:at #(0 11) #:width width #:height 2 #:fill (tint 'primary 0.28))
          (row #:at #(0 11) #:width (max 0.1 filled) #:height 2 #:fill 'primary)
          (path diamond 14 14 #:at (vector (clamp (- filled 7) 0 (- width 14)) 5) #:tone 'primary))
        (time length "end")))))

;;; Lyrics

(define context 3)

;; LINES are (TIME . WORDS); CURRENT is the line being sung, or -1.
(define-component (lyric-list lines current token big?)
  (with-state ((browsed #f) (turned 0)) ; (LINE . OFFSET) scrolled to, and the wheel's remainder
    (let* ((here (list token current))
           (count (length lines))
           (base (max 0 current))
           (middle (clamp (+ base (if (and browsed (equal? (car browsed) here)) (cdr browsed) 0))
                          0 (- count 1)))
           (scroll
            (lambda (event)
              (and (equal? "scroll" (assoc-ref event "event"))
                   (let* ((steps (or (assoc-ref event "steps_y") 0))
                          (total (+ turned (if (zero? steps)
                                               (/ (or (assoc-ref event "delta_y") 0) 40)
                                               steps)))
                          (whole (inexact->exact (truncate total)))
                          (offset (if (and browsed (equal? (car browsed) here)) (cdr browsed) 0)))
                     (set! turned (- total whole))
                     (set! browsed (cons here (clamp (+ offset whole) (- base) (- count 1 base))))
                     (not (zero? whole)))))))
      (column #:height (if big? 250 200) #:shrink 0 #:justify "center" #:gap (if big? 10 8)
              #:input scroll
        (each (index (iota (+ 1 (* 2 context)) (- middle context)) #:key index)
          (if (< -1 index count)
              (let ((line (list-ref lines index))
                    (sung? (= index current)))
                (column #:press (list 'lyric (car line)) #:input scroll #:hover (tint 'text 0)
                        #:focus 'press-focus #:lift 1 #:shrink 0
                  (text (cdr line) #:overflow "wrap" #:weight (if sung? 600 400)
                        #:size (cond (big? (if sung? 'large 'larger)) (sung? 'larger) (else 'normal))
                        #:tone (if sung?
                                   'primary
                                   (tint 'text-muted (list-ref '(1.0 0.85 0.6 0.35)
                                                               (min (abs (- index middle)) context)))))))
              (text " ")))))))

(define (lyric-notice mark label big?)
  (column #:height (if big? 250 200) #:shrink 0 #:justify "center" #:align "center"
          #:gap (if big? 10 8)
    (icon mark #:size 40 #:tone 'text-muted #:filled #t)
    (note-line label 'larger 'text-muted)))

;;; Menus

;; ITEMS are (ID LABEL CHECKED? ACTION); the list opens upwards.
(define-component (split-menu glyph label items open? toggle big?)
  (let ((width (if big? 270 column-width))
        (pad (if big? 0 10))
        (any? (pair? items)))
    (row #:press (and any? toggle) #:width width #:height 34 #:shrink 0 #:gap 8 #:align "center"
         #:pad (vector 0 pad 0 pad) #:radius 6 #:hover (tint 'primary 0.1) #:focus 'press-focus
      (icon glyph #:size 16 #:tone 'primary #:filled #t)
      (text label #:grow 1 #:tone (if any? 'text 'text-muted))
      (and any? (icon "expand_less" #:size 16 #:tone 'text-muted #:filled #t))
      (and open?
           (column #:at (vector 0 (- -4 (* 32 (length items)))) #:width width #:fill 'surface-raised
                   #:radius 12
             (each (item items #:key (first item))
               (match item
                 ((_ name checked? action)
                  (row #:press action #:fill 'surface-raised #:focus 'primary-soft #:radius 12 #:gap 8
                       #:align "center" #:pad #(6 12 6 12) #:height 32 #:shrink 0
                    (if checked?
                        (icon "check" #:size 16 #:tone 'primary #:filled #t)
                        (column #:width 16 #:shrink 0))
                    (text name))))))))))

;;; The panel

;; PLAYERS and OUTPUTS are (CURRENT (ID LABEL CHECKED? ACTION) ...). LYRICS is the lines, 'loading or 'none;
;; INFO what there is to tell about them. TOKEN changes with the player or the track.
(define-component (media-view #:key big? art art-size mark track position length seekable? token
                              lyrics current info players outputs empty-hint status)
  (with-state ((menu #f) (info? #f))
    (let* ((picture (cover art art-size mark))
           (bar (and track (time-bar position length seekable? (if big? 860 204) big? token)))
           (keys (and track (retiring token (transport track big?))))
           (failure (and status (note-line status 'small 'danger)))
           (menu-of (lambda (name choice none-glyph some-glyph none)
                      (match choice
                        ((current . items)
                         (split-menu
                          (if current some-glyph none-glyph)
                          (or current none)
                          (map (match-lambda
                                 ((id label checked? action)
                                  (list id label checked? (lambda () (set! menu #f) action))))
                               items)
                          (eq? menu name)
                          (lambda () (set! menu (and (not (eq? menu name)) name)) #t)
                          big?)))))
           (player-menu (menu-of 'players players "music_off" "animated_images" "No players"))
           (output-menu (menu-of 'outputs outputs "no_sound" "speaker" "No outputs"))
           (words (and (pair? lyrics) (retiring token (lyric-list lyrics current token big?))))
           (empty (column #:grow 1 #:justify "center" #:align "center" #:gap 8
                    (row #:width 96 #:height 96 #:radius 48 #:shrink 0 #:fill 'primary-soft
                         #:align "center" #:justify "center"
                      (icon "queue_music" #:size 44 #:filled #t))
                    (text "Nothing playing" #:size 'extra-large)
                    (note-line empty-hint 'large 'text-muted))))
      (if big?
          (column #:width 1000 #:height 650 #:justify "between" #:gap 12
            (row #:grow 1 #:gap 48 #:align "center"
              picture
              (if track
                  (column #:grow 1 #:basis 0 #:gap 26 #:justify "center"
                    (track-text track 30 18)
                    words
                    failure)
                  empty))
            bar
            (and track
                 (row #:align "center" #:justify "between" #:shrink 0 player-menu keys output-menu)))
          (row #:width 1000 #:height 360 #:pad 26 #:gap 28 #:fill 'surface
            picture
            (if track
                (column #:width column-width #:shrink 0 #:justify "center" #:gap 4
                  (track-text track 'large 'larger)
                  (column #:height 28 #:shrink 0)
                  bar
                  (column #:height 16 #:shrink 0)
                  keys
                  failure)
                empty)
            (and track
                 (column #:width column-width #:shrink 0 #:gap 10
                   (row #:gap 8 #:align "center" #:shrink 0
                     (icon "lyrics" #:filled #t)
                     (text "Lyrics" #:size 'larger #:grow 1)
                     (row #:press (lambda () (set! info? (not info?)) #t) #:width 26 #:height 24
                          #:shrink 0 #:align "center" #:justify "center" #:lift 1 #:focus 'press-focus
                       (icon "more_vert" #:filled #t)))
                   (or words
                       (if (equal? lyrics 'loading)
                           (lyric-notice "lyrics" "Loading lyrics..." big?)
                           (lyric-notice "sentiment_sad" "No lyrics found" big?)))
                   player-menu
                   output-menu
                   (and info?
                        (column #:at #(20 30) #:width 280 #:gap 4 #:pad 12 #:fill 'surface-raised #:radius 12
                          (map (lambda (line)
                                 (text line #:size 'smaller #:tone 'text-muted #:overflow "wrap"))
                               info))))))))))
