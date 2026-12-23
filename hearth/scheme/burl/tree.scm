(define-module (burl tree)
  #:use-module (burl icons)
  #:use-module (hearth theme)
  #:use-module (json)
  #:use-module (srfi srfi-1)
  #:use-module (srfi srfi-9)
  #:export (grow-ms flight-ms hold-ms stage-count
            sections section-id section-icon section-label section-hue enabled-sections
            art-rect ease-out-cubic ease-in-out-cubic clamp
            make-routes load-routes orb-route root-route route-point
            orb-reveal root-route-progress root-reveal
            orb-radius root-radius
            growth-images
            spatial-next
            book-geometry book-ref
            flight-travel flight-unfurl book-flight-rect sheet-frame sheet-source
            arc-path polyline-path hash-mote
            rgba faded box-node text-node centered-text glyph-node image-node
            rect-node path-node
            shell-config config-ref))

(define grow-ms 650)
(define flight-ms 650)
(define hold-ms 1200)
(define stage-count 10)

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

(define (orb-reveal growth arrival)
  (clamp (/ (- (/ growth arrival) 0.85) 0.15) 0 1))

(define (root-route-progress growth arrival)
  (clamp (+ 0.65 (* 0.35 (/ (- (/ growth arrival) 0.85) 0.15))) 0 1))

(define (root-reveal progress) (clamp (/ (- progress 0.65) 0.35) 0 1))

;; (ASSET . OPACITY) for every growth image the scene holds at GROWTH.  The
;; stages leave the scene once grown, to free their share of the image budget.
(define (growth-images growth)
  (let ((full "woodland/tree/tree.png"))
    (if (>= growth 1)
        (list (cons full 1.0))
        (let ((stage (inexact->exact (floor (* growth stage-count)))))
          (append
           (map (lambda (k)
                  (cons (format #f "woodland/tree/growth-~a.png" k) (if (= k stage) 1.0 0.0)))
                (iota (- stage-count 1) 1))
           (list (cons full 0.0)))))))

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

;; Keys: stage-top, stage (x y w h the open book claims), page (x y w h of the
;; parchment), book (x y w h of the image).
(define (book-geometry width height)
  (let* ((stage-w (min 1600 (* width 0.90)))
         (stage-h (* height 0.80))
         (stage-x (/ (- width stage-w) 2))
         (stage-y (/ (- height stage-h) 2))
         (spine (* stage-w 0.18))
         (space (- stage-w spine))
         (aspect (/ (* 720 0.644657969) (* 500 0.623445168)))
         (page-h (min stage-h (/ space aspect)))
         (page-w (* page-h aspect))
         (page-x (+ stage-x spine (/ (- space page-w) 2)))
         (page-y (+ stage-y (/ (- stage-h page-h) 2)))
         (book-w (/ page-w 0.644657969))
         (book-h (/ (* book-w 500) 720)))
    `((stage-top . ,stage-y)
      (stage . (,stage-x ,stage-y ,stage-w ,stage-h))
      (page . (,page-x ,page-y ,page-w ,page-h))
      (book . (,(- page-x (* book-w 0.262282372)) ,(- page-y (* book-h 0.187282503))
               ,book-w ,book-h)))))

(define (book-ref geometry key) (assq-ref geometry key))

(define (flight-travel flight) (ease-in-out-cubic (/ flight 0.35)))

(define (flight-unfurl flight)
  (/ (- 1 (cos (* (acos -1) (clamp (/ (- flight 0.38) 0.62) 0 1)))) 2))

;; The book image while it flies from ORIGIN (X . Y) to its resting RECT.
(define (book-flight-rect rect origin flight)
  (let* ((travel (flight-travel flight))
         (scale (+ 0.08 (* 0.92 travel))))
    (apply (lambda (x y w h)
             (let ((cx (+ (* (car origin) (- 1 travel)) (* (+ x (/ w 2)) travel)))
                   (cy (+ (* (cdr origin) (- 1 travel)) (* (+ y (/ h 2)) travel))))
               (list (- cx (/ (* w scale) 2)) (- cy (/ (* h scale) 2)) (* w scale) (* h scale))))
           rect)))

(define (sheet-layout section)
  (if (equal? section "tasks") '(49 7 360 250) '(25 5 540 375)))

(define (sheet-frame section flight)
  (let ((frames (car (sheet-layout section))))
    (inexact->exact (round (* (flight-unfurl flight) (- frames 1))))))

;; Image-pixel crop of FRAME in SECTION's page-turn sheet.
(define (sheet-source section frame)
  (apply (lambda (_ columns w h)
           (vector (* w (remainder frame columns)) (* h (quotient frame columns)) w h))
         (sheet-layout section)))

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
