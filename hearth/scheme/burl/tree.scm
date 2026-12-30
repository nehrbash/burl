(define-module (burl tree)
  #:use-module (burl icons)
  #:use-module (hearth theme)
  #:use-module (json)
  #:use-module (ice-9 match)
  #:use-module (srfi srfi-1)
  #:use-module (srfi srfi-9)
  #:export (grow-ms flight-ms hold-ms
            sections section-id section-icon section-label section-hue enabled-sections
            section-cover art-rect ease-out-cubic ease-in-out-cubic clamp
            make-routes load-routes orb-route root-route route-point
            growth-at depart-ms kindle-ms kindle-start bar-centre
            orb-radius root-radius
            rune-ms rune-light rune-delay rune-path
            mote-base mote-state
            pulse-ms pulse-level bump-ms bump-value
            spatial-next
            book-geometry book-ref turned-rect
            flight-travel flight-tilt flight-unfurl book-flight-rect
            arc-path polyline-path hash-mote
            rgba faded box-node text-node centered-text glyph-node image-node
            rect-node path-node
            shell-config config-ref))

;; The bar's trunk steps out and becomes the tree, and goes back.
(define grow-ms 1000)
(define depart-ms 460)
(define kindle-ms 460)
;; The middle of the bar, in logical pixels.
(define bar-centre 30)
(define flight-ms 800)
(define hold-ms 1200)

(define (clamp value low high) (max low (min high value)))
(define (ease-out-cubic p) (let ((q (- 1 (clamp p 0 1)))) (- 1 (* q q q))))
(define (ease-in-out-cubic p)
  (let ((p (clamp p 0 1)))
    (if (< p 1/2)
        (* 4 p p p)
        (let ((q (- 2 (* 2 p)))) (- 1 (/ (* q q q) 2))))))

;;; Sections

;; (ID SHELL-JSON-FLAG ICON LABEL)
(define sections
  '(("dashboard" "showDashboard" "dashboard" "Dashboard")
    ("media" "showMedia" "queue_music" "Media")
    ("performance" "showPerformance" "speed" "Performance")
    ("weather" "showWeather" "cloud" "Weather")
    ("tasks" #f "checklist" "Tasks")
    ("settings" #f "settings" "Settings")))

(define section-id first)
(define section-icon third)
(define section-label fourth)

(define hues
  #((141 232 213) (180 178 255) (139 206 255) (244 166 202) (232 213 150)))

;; (R G B) of the Nth orb, in 0..255.
(define (section-hue index) (vector-ref hues (modulo index (vector-length hues))))

;; DASHBOARD is the "dashboard" object of shell.json; a missing flag means shown.
(define (enabled-sections dashboard)
  (filter (lambda (section)
            (let* ((flag (second section))
                   (entry (and flag (pair? dashboard) (assoc flag dashboard))))
              (not (and entry (eq? (cdr entry) #f)))))
          sections))

;;; Painted tree geometry

(define art-aspect 1.12)

;; (X Y WIDTH HEIGHT) of the painting: bottom-centred on a WIDTH x HEIGHT output.
(define (art-rect width height)
  (let* ((h (* height 0.97))
         (w (min (* width 0.88) (* h art-aspect))))
    (list (/ (- width w) 2) (- height h) w h)))

(define orb-radii #(0.0195 0.0340 0.0360 0.0398 0.0400 0.0365))
(define (orb-radius index) (vector-ref orb-radii index))
(define root-radius 0.026)

;; A route is (ARRIVAL . POINTS), each point #(x y progress) in painting fractions.
(define-record-type <routes>
  (make-routes orbs roots)
  routes?
  (orbs routes-orbs)
  (roots routes-roots))

(define (load-routes file)
  (let* ((document (call-with-input-file file json->scm))
         (route (lambda (entry)
                  (cons (assoc-ref entry "arrival") (assoc-ref entry "points"))))
         (group (lambda (name)
                  (list->vector (map route (vector->list (assoc-ref document name)))))))
    (make-routes (group "orbs") (group "roots"))))

(define (orb-route routes index) (vector-ref (routes-orbs routes) index))
(define (root-route routes index) (vector-ref (routes-roots routes) index))

;; (X . Y) at PROGRESS along POINTS, interpolating between neighbours.
(define (route-point points progress)
  (let ((t (clamp progress 0 1))
        (count (vector-length points)))
    (let loop ((low 0) (high (- count 1)))
      (if (> (- high low) 1)
          (let ((middle (quotient (+ low high) 2)))
            (if (>= (vector-ref (vector-ref points middle) 2) t)
                (loop low middle)
                (loop middle high)))
          (let* ((a (vector-ref points low))
                 (b (vector-ref points high))
                 (span (- (vector-ref b 2) (vector-ref a 2)))
                 (f (if (> span 0) (clamp (/ (- t (vector-ref a 2)) span) 0 1) 1))
                 (mix (lambda (i) (+ (vector-ref a i) (* f (- (vector-ref b i) (vector-ref a i)))))))
            (cons (mix 0) (mix 1)))))))

;; How far the tree has grown at ENTRANCE, 0..1 of the way out of the bar; `grown' in
;; tree.wgsl.
(define grows-from 0.28)
(define (growth-at entrance)
  (- 1 (expt (- 1 (clamp (/ (- entrance grows-from) (- 1 grows-from)) 0 1)) 1.6)))

;; When, in milliseconds, the medallion at a limb's end lights: as the growth ARRIVAL
;; reaches it, and never before the trunk stands still.
(define (kindle-start arrival)
  (* grow-ms
     (max (+ 0.64 (* 0.12 arrival))
          (+ grows-from (* (- 1 grows-from) (- 1 (expt (- 1 (min 1 arrival)) (/ 1 1.6))))))))

;;; Ambient motion, all in milliseconds

(define (ease-in-out-sine p) (/ (- 1 (cos (* (acos -1) (clamp p 0 1)))) 2))

(define rune-in-ms 1300)
(define rune-hold-ms 450)
(define rune-out-ms 2300)
(define rune-ms (+ rune-in-ms rune-hold-ms rune-out-ms))

;; 0..1, how brightly a rune shows MS after it woke.
(define (rune-light ms)
  (cond ((<= ms 0) 0.0)
        ((< ms rune-in-ms) (ease-in-out-sine (/ ms rune-in-ms)))
        ((<= ms (+ rune-in-ms rune-hold-ms)) 1.0)
        ((< ms rune-ms)
         (- 1 (ease-in-out-sine (/ (- ms rune-in-ms rune-hold-ms) rune-out-ms))))
        (else 0.0)))

;; The wait before a rune, FRACTION in 0..1 choosing within the range.
(define (rune-delay first? fraction)
  (+ (if first? 1800 4000) (inexact->exact (round (* fraction (if first? 3200 6000))))))

(define mote-low 0.12)
(define (mote-base i) (+ 0.15 (/ (modulo (hash-mote i 23) 20) 100.0)))

;; The alpha mote I heads for AGE ms after the tree appeared, and over how long.
(define (mote-state i age)
  (let* ((h1 (hash-mote i 11))
         (h2 (hash-mote i 23))
         (pause (modulo h1 2600))
         (down (+ 4500 (modulo h2 1700)))
         (up (+ 5500 (modulo h1 1900)))
         (at (modulo age (+ pause down up))))
    (if (and (>= at pause) (< at (+ pause down)))
        (values mote-low down)
        (values (mote-base i) up))))

(define pulse-rise-ms 180)
(define pulse-fall-ms 1100)
(define pulse-ms (+ pulse-rise-ms pulse-fall-ms))

;; 0..1, the flare of a medallion MS after light reached it.
(define (pulse-level ms)
  (cond ((<= ms 0) 0.0)
        ((< ms pulse-rise-ms) (ease-out-cubic (/ ms pulse-rise-ms)))
        ((< ms pulse-ms) (- 1 (ease-out-cubic (/ (- ms pulse-rise-ms) pulse-fall-ms))))
        (else 0.0)))

(define bump-ms 200)

;; FROM moving to TO, MS after it set off.
(define (bump-value from to ms)
  (+ from (* (- to from) (ease-out-cubic (/ ms bump-ms)))))

;; Stroked in a box SIZE wide and half as tall again; EVEN? picks the lower mark.
(define (rune-path size even?)
  (let* ((point (lambda (op x y) (vector op (* x size) (* y 1.5 size))))
         (move (lambda (x y) (point "M" x y)))
         (line (lambda (x y) (point "L" x y))))
    (vector (move 0.5 0.08) (line 0.5 0.92)
            (move 0.18 0.32) (line 0.5 0.10) (line 0.82 0.32)
            (if even? (move 0.2 0.60) (move 0.5 0.38))
            (if even? (line 0.5 0.80) (line 0.82 0.55))
            (if even? (line 0.8 0.60) (line 0.5 0.72)))))

;;; Navigation

;; The id in NODES, each (ID X Y), that lies best in direction DX DY from CURRENT.
(define (spatial-next nodes current dx dy)
  (let ((from (assoc current nodes)))
    (cond
      ((null? nodes) #f)
      ((not from) (car (car nodes)))
      (else
       (let loop ((rest nodes) (best current) (score +inf.0))
         (if (null? rest)
             best
             (let* ((node (car rest))
                    (x (- (second node) (second from)))
                    (y (- (third node) (third from)))
                    (forward (+ (* x dx) (* y dy))))
               (if (<= forward 1)
                   (loop (cdr rest) best score)
                   (let* ((side (abs (- (* x dy) (* y dx))))
                          (ratio (/ side forward))
                          (next (* (sqrt (+ (* x x) (* y y))) (+ 1 (* 2 ratio ratio)))))
                     (if (< next score)
                         (loop (cdr rest) (car node) next)
                         (loop (cdr rest) best score)))))))))))

;;; Grimoire

;; Keys: book (x y w h), page (x y w h clear of its frame) and stage (x y w h whose clicks
;; the open book takes).  The tree turns aside for it, to the left.
(define (book-geometry width height)
  (let* ((w (min (* width 0.586) (* height 1.042)))
         (h (/ w 1.5))
         (x (- width w (* width 0.035)))
         (y (/ (- height h) 2))
         (q (/ w 1500)))
    `((book . (,x ,y ,w ,h))
      (page . (,(+ x (* 104 q)) ,(+ y (* 100 q)) ,(- w (* 208 q)) ,(- h (* 200 q))))
      (stage . (,(- x 8) ,(- y 8) ,(+ w 16) ,(+ h 16))))))

;; The leftmost and rightmost orbs, across the painting.
(define orbs-from 0.1648)
(define orbs-to 0.82)

;; The painting TURN of the way, 0..1, to standing left of the open book, seen from aside.
(define (turned-rect width height turn)
  (match (art-rect width height)
    ((x y w h)
     (let* ((room (first (assq-ref (book-geometry width height) 'book)))
            (margin (* 0.072 height))
            (span (- orbs-to orbs-from))
            (narrow (min (* 0.72 w) (/ (- room (* 2 margin)) span)))
            (left (- (/ (- room (* span narrow)) 2) (* orbs-from narrow)))
            (mix (lambda (from to) (+ from (* turn (- to from))))))
       (list (mix x left) y (mix w narrow) h)))))

(define (book-ref geometry key) (assq-ref geometry key))

(define (flight-travel flight) (ease-in-out-cubic (/ flight 0.5)))

;; Radians the book is turned clockwise in flight.
(define (flight-tilt flight) (* -8 (- 1 (flight-travel flight)) (/ (acos -1) 180)))

;; How far the cover has opened.
(define (flight-unfurl flight)
  (/ (- 1 (cos (* (acos -1) (clamp (/ (- flight 0.3) 0.7) 0 1)))) 2))

;; The book image while it flies from ORIGIN (X . Y) to its resting RECT.
(define (book-flight-rect rect origin flight)
  (let* ((travel (flight-travel flight))
         (scale (+ 0.08 (* 0.92 travel))))
    (apply (lambda (x y w h)
             (let ((cx (+ (* (car origin) (- 1 travel)) (* (+ x (/ w 2)) travel)))
                   (cy (+ (* (cdr origin) (- 1 travel)) (* (+ y (/ h 2)) travel))))
               (list (- cx (/ (* w scale) 2)) (- cy (/ (* h scale) 2)) (* w scale) (* h scale))))
           rect)))

;; The cover of SECTION's book.  Settings has none of its own.
(define (section-cover section)
  (format #f "woodland/tree/cover-~a.png"
          (if (equal? section "settings") "dashboard" section)))

;;; Paths

(define pi (acos -1))

;; Path commands for a clockwise arc; degrees from three o'clock.
(define (arc-path cx cy radius start sweep)
  (let* ((steps (max 1 (inexact->exact (ceiling (/ (abs sweep) 90)))))
         (step (* (/ sweep steps) (/ pi 180)))
         (handle (* 4/3 (tan (/ step 4)) radius))
         (at (lambda (i) (+ (* start (/ pi 180)) (* i step)))))
    (list->vector
     (cons (vector "M" (+ cx (* radius (cos (at 0)))) (+ cy (* radius (sin (at 0)))))
           (map (lambda (i)
                  (let* ((a (at i)) (b (at (+ i 1)))
                         (ax (+ cx (* radius (cos a)))) (ay (+ cy (* radius (sin a))))
                         (bx (+ cx (* radius (cos b)))) (by (+ cy (* radius (sin b)))))
                    (vector "C"
                            (- ax (* handle (sin a))) (+ ay (* handle (cos a)))
                            (+ bx (* handle (sin b))) (- by (* handle (cos b)))
                            bx by)))
                (iota steps))))))

;; VALUES oldest first, right-aligned in a WIDTH x HEIGHT box holding CAPACITY of
;; them.  CLOSED? drops to the baseline for a fill.  #f with fewer than two.
(define (polyline-path values capacity maximum width height closed?)
  (let ((count (length values)))
    (and (>= count 2)
         (let* ((step (/ width (max 1 (- capacity 1))))
                (points (map (lambda (value i)
                               (cons (- width (* step (- count 1 i)))
                                     (- height (* height (clamp (/ value (max maximum 1)) 0 1)))))
                             values (iota count)))
                (line (cons (vector "M" (car (car points)) (cdr (car points)))
                            (map (lambda (p) (vector "L" (car p) (cdr p))) (cdr points)))))
           (list->vector
            (if closed?
                (append line (list (vector "L" width height)
                                   (vector "L" (car (car points)) height)
                                   (vector "Z")))
                line))))))

;; A stable pseudo-random 32-bit value for mote A, stream B.
(define (hash-mote a b)
  (modulo (+ (* (+ a 1) 2654435761) (* (+ b 1) 40503)) 4294967296))

;;; Nodes placed by bounds.  Each returns a node list, ready for a layout container.

;; Theme-style linear colour from 0..255 channels.
(define* (rgba channels #:optional (alpha 1))
  (theme-linear-color
   (vector (/ (first channels) 255.0) (/ (second channels) 255.0) (/ (third channels) 255.0) alpha)))

(define (faded color alpha)
  (vector (vector-ref color 0) (vector-ref color 1) (vector-ref color 2) alpha))

(define (extend node parent extra)
  (append node (if parent `((parent . ,parent)) '()) extra))

(define* (box-node key x y w h #:key parent (extra '()))
  (list (extend `((key . ,key) (kind . "group") (bounds . ,(vector x y w h))) parent extra)))

(define* (rect-node key x y w h color #:key parent (extra '()))
  (list (extend `((key . ,key) (kind . "rect") (bounds . ,(vector x y w h)) (color . ,color))
                parent extra)))

;; A box shorter than the line draws nothing, so H grows to fit SIZE.
(define* (text-node key x y w h text size color #:key parent (extra '()))
  (list (extend `((key . ,key) (kind . "text") (order . 1)
                  (bounds . ,(vector x y w (max h (inexact->exact (ceiling (* 1.6 size))))))
                  (text . ,text) (font_size . ,size) (color . ,color) (overflow . "ellipsis"))
                parent extra)))

;; Text centred in its box, or aligned by JUSTIFY, which only layout can do.  The
;; insets place it under a laid-out parent; elsewhere the bounds do.
(define* (centered-text key x y w h text size color #:key parent (justify "center") family)
  (list (extend `((key . ,key) (kind . "group") (order . 1) (bounds . ,(vector x y w h))
                  (layout . ((direction . "row") (align . "center") (justify . ,justify)
                             (position . "absolute") (left . ,x) (top . ,y)
                             (width . ,w) (height . ,h))))
                parent '())
        `((key . ,(string-append key "-text")) (kind . "text")
          (parent . ,key) (text . ,text) (font_size . ,size)
          (color . ,color) (overflow . "ellipsis") (layout . ())
          ,@(if family `((font_family . ,family)) '()))))

;; A Material symbol, or a diamond for one the font subset does not carry.
(define* (glyph-node key x y w h name size color #:key parent filled?)
  (let ((glyph (false-if-exception (icon-text name))))
    (centered-text key x y w h (or glyph "\u25c6") size color
                   #:parent parent #:family (and glyph (icon-family filled?)))))

(define* (image-node key x y w h asset #:key parent (alpha 1.0) (extra '()))
  (list (extend `((key . ,key) (kind . "image") (bounds . ,(vector x y w h))
                  (image . ((asset . ,asset))) (color . ,(vector 1.0 1.0 1.0 alpha)))
                parent extra)))

;; COMMANDS are relative to the box.  Without WIDTH the path is filled.
(define* (path-node key x y w h commands color #:key parent width)
  (list (extend `((key . ,key) (kind . "path") (order . 1) (bounds . ,(vector x y w h))
                  (color . ,color)
                  (path . ((commands . ,commands)
                           ,@(if width `((stroke . ((width . ,width)))) '((fill . #t))))))
                parent '())))

;;; The owner's shell.json

(define (config-ref object . keys)
  (fold (lambda (key value)
          (and (pair? value) (let ((entry (assoc key value))) (and entry (cdr entry)))))
        object keys))

;; '() when there is no readable shell.json.
(define (shell-config)
  (let* ((home (or (getenv "XDG_CONFIG_HOME")
                   (string-append (or (getenv "HOME") "") "/.config")))
         (file (string-append home "/burl/shell.json"))
         (document (false-if-exception (call-with-input-file file json->scm))))
    (if (pair? document) document '())))
