(define-module (burl desktop-clock)
  #:use-module (burl system-worker)
  #:use-module (burl tokens)
  #:use-module (hearth ui)
  #:use-module (hearth theme)
  #:use-module (ice-9 match)
  #:use-module (srfi srfi-1)
  #:use-module (srfi srfi-9)
  #:export (clock-options clock-parts clock-placement clock-surface desktop-clock-nodes
            layer-arguments run-layer-scene run-desktop-clock))

;; The desktop clock on its own click-through layer surface below the windows.

(define edge-margin 32)
(define reload-ms 1000)
(define ping-ms 250)

(define positions
  '("top-left" "top-center" "top-right" "middle-left" "middle-center" "middle-right"
    "bottom-left" "bottom-center" "bottom-right"))

(define bark-edge (vector (/ #x2f 255.0) (/ #x21 255.0) (/ #x17 255.0) 1.0))
(define bark-shaded (vector (/ #x4a 255.0) (/ #x34 255.0) (/ #x25 255.0) 1.0))

(define (clock-options settings)
  (define (setting default . path)
    (burl-setting settings (append '("background" "desktopClock") path) default))
  (define (number default low high . path)
    (let ((value (apply setting default path)))
      (if (real? value) (max low (min high value)) default)))
  (let ((position (setting "bottom-right" "position")))
    `((enabled . ,(and (eq? #t (burl-setting settings '("background" "enabled") #t))
                       (eq? #t (setting #f "enabled"))))
      (position . ,(if (member position positions) position "bottom-right"))
      (scale . ,(number 1 0.25 4 "scale"))
      (invert . ,(eq? #t (setting #f "invertColors")))
      (background . ,(eq? #t (setting #f "background" "enabled")))
      (background-opacity . ,(number 0.7 0 1 "background" "opacity"))
      (shadow . ,(eq? #t (setting #t "shadow" "enabled")))
      (shadow-opacity . ,(number 0.7 0 1 "shadow" "opacity"))
      (twelve-hour . ,(eq? #t (burl-setting settings '("services" "useTwelveHourClock") #t))))))

;; (HOUR MINUTE MERIDIEM MONTH DAY WEEKDAY); MERIDIEM is #f on a 24 hour clock.
(define (clock-parts time twelve-hour?)
  (let ((hour (tm:hour time)))
    (list (format #f "~2,'0d" (if twelve-hour? (+ 1 (modulo (+ hour 11) 12)) hour))
          (format #f "~2,'0d" (tm:min time))
          (and twelve-hour? (if (< hour 12) "AM" "PM"))
          (string-upcase (strftime "%B" time))
          (strftime "%d" time)
          (strftime "%A" time))))

;; The layout anchor for POSITION in a WIDTH by HEIGHT surface.
(define (clock-placement position width height)
  (match (string-split position #\-)
    ((vertical horizontal)
     (let ((x (match horizontal
                ("left" (cons edge-margin 0))
                ("center" (cons (/ width 2) 0.5))
                (_ (cons (- width edge-margin) 1))))
           (y (match vertical
                ("top" (cons edge-margin 0))
                ("middle" (cons (/ height 2) 0.5))
                (_ (cons (- height edge-margin) 1)))))
       `((point . ,(vector (car x) (car y))) (align . ,(vector (cdr x) (cdr y)))
         (within . ,(vector 0 0 width height)))))))

;; (EDGE . THICKNESS) of the layer surface the clock needs; a middle position
;; takes the whole width of the output.
(define (clock-surface options output-width)
  (let ((position (assq-ref options 'position))
        (strip (inexact->exact
                (ceiling (+ (* 184 (assq-ref options 'scale)) (* 2 edge-margin))))))
    (cond ((string-prefix? "top-" position) (cons "top" strip))
          ((string-prefix? "bottom-" position) (cons "bottom" strip))
          (else (cons "left" (min 4096 output-width))))))

(define (desktop-clock-nodes options parts width height)
  (if (not (assq-ref options 'enabled))
      #()
      (let* ((scale (assq-ref options 'scale))
             (px (lambda (n) (* n scale 1.0)))
             (dark-ink? (assq-ref options 'invert))
             (primary (if dark-ink? bark-edge (theme-color 'text)))
             (secondary (if dark-ink? bark-shaded (theme-color 'text)))
             (tertiary (if dark-ink? bark-shaded (theme-color 'primary)))
             (faded (lambda (color alpha)
                      (vector (vector-ref color 0) (vector-ref color 1) (vector-ref color 2) alpha)))
             (nodes '()))
        (define (add! node) (set! nodes (cons node nodes)))
        (define (group! key parent layout . extra)
          (add! `((key . ,key) (kind . "group") ,@(if parent `((parent . ,parent)) '())
                  (layout . ,layout) ,@extra)))
        (define* (text! key parent text size color #:key (weight 400) (spacing 0) (lift 0))
          (let ((style `((kind . "text") (text . ,text) (font_size . ,(px size))
                         (font_family . "Rubik") (font_weight . ,weight)
                         (letter_spacing . ,(px spacing)))))
            (group! key parent '((shrink . 0)) `(offset . ,(vector 0 (px lift))))
            (when (assq-ref options 'shadow)
              (add! `((key . ,(string-append key "-shadow")) (parent . ,key) ,@style
                      (color . ,(vector 0.0 0.0 0.0 (assq-ref options 'shadow-opacity)))
                      (layout . ((position . "absolute") (left . 0) (top . ,(px 3)))))))
            (add! `((key . ,(string-append key "-text")) (parent . ,key) ,@style
                    (color . ,color) (layout . ((shrink . 0)))))))
        (match parts
          ((hour minute meridiem month day weekday)
           (group! "clock" #f
                   `((direction . "row") (align . "center") (gap . ,(px 16))
                     (padding . ,(vector (px 16) (px 32) (px 16) (px 32)))
                     (anchor . ,(clock-placement (assq-ref options 'position) width height))))
           (when (assq-ref options 'background)
             (add! `((key . "clock-plate") (parent . "clock") (kind . "rect") (order . -1)
                     (color . ,(faded (theme-color 'surface) (assq-ref options 'background-opacity)))
                     (layout . ((position . "absolute") (left . 0) (top . 0) (right . 0)
                                (bottom . 0))))))
           (group! "clock-time" "clock" `((direction . "row") (align . "center") (gap . ,(px 8))))
           (text! "clock-hour" "clock-time" hour 112 primary #:weight 700)
           (text! "clock-colon" "clock-time" ":" 112 (faded tertiary 0.8) #:lift -12)
           (text! "clock-minute" "clock-time" minute 112 secondary #:weight 700)
           (when meridiem
             (group! "clock-meridiem-box" "clock-time"
                     `((self . "start") (padding . ,(vector (px 22) 0 0 0))))
             (text! "clock-meridiem" "clock-meridiem-box" meridiem 21 secondary))
           (group! "clock-rule-box" "clock"
                   `((self . "stretch") (width . ,(px 4))
                     (padding . ,(vector (px 16) 0 (px 16) 0))))
           (add! `((key . "clock-rule") (parent . "clock-rule-box") (kind . "rect")
                   (color . ,(faded primary 0.8)) (layout . ((grow . 1)))))
           (group! "clock-date" "clock" '((direction . "column")))
           (text! "clock-month" "clock-date" month 21 secondary #:weight 700 #:spacing 4)
           (text! "clock-day" "clock-date" day 37 primary #:weight 500 #:spacing 2)
           (text! "clock-weekday" "clock-date" weekday 21 secondary #:spacing 2)))
        (list->vector (reverse nodes)))))

;;; Layer surface controller

;; --ui-socket S [--bin DIR] [--config DIR] [-- ARGS...] as `hearth run` passes
;; them: (SOCKET CONFIG ARGS).
(define (layer-arguments arguments)
  (let loop ((arguments arguments) (socket #f) (config #f))
    (match arguments
      (("--ui-socket" value . rest) (loop rest value config))
      (("--bin" _ . rest) (loop rest socket config))
      (("--config" value . rest) (loop rest socket value))
      (("--" . rest) (list socket config rest))
      (() (list socket config '()))
      (_ (error "Unknown layer controller arguments" arguments)))))

(define (now-ms) (quotient (* 1000 (get-internal-real-time)) internal-time-units-per-second))

;; Publishes (SCENE WIDTH HEIGHT) on CHANNEL until the renderer goes away.
;; STEP! is called every turn with the time and returns #t when the scene
;; changed; SOURCES returns further ports whose input should end the wait.
(define* (run-layer-scene socket channel scene step! #:key (sources (lambda () '())))
  (let ((connection #f) (width #f) (height #f) (dirty? #f) (pinged 0))
    (define (drain!)
      (let ((message (ui-receive connection #:timeout 0)))
        (when message
          (when (equal? (ui-field message "type") "viewport")
            (let ((w (ui-field message "width")) (h (ui-field message "height")))
              (when (and (real? w) (real? h) (> w 0) (> h 0))
                (unless (and (equal? w width) (equal? h height)) (set! dirty? #t))
                (set! width w)
                (set! height h))))
          (drain!))))
    (set! connection (make-ui-client socket channel #() '()))
    (ui-connect! connection)
    (dynamic-wind
      (lambda () #t)
      (lambda ()
        (let loop ()
          (let ((now (now-ms)))
            (drain!)
            (when (step! now) (set! dirty? #t))
            (when (and dirty? width (= (ui-applied-seq connection) (ui-seq connection)))
              (ui-sync! connection (scene width height))
              (set! dirty? #f))
            (when (>= (- now pinged) ping-ms)
              (set! pinged now)
              (ui-send! connection '((type . "ping")))))
          (select (cons (ui-port connection) (sources)) '() '() 0 100000)
          (loop)))
      (lambda () (ui-close! connection)))))

(define (run-desktop-clock socket)
  (let ((options (clock-options (load-burl-settings)))
        (parts #f)
        (loaded 0))
    (define (step! now)
      (let ((changed? #f))
        (when (>= (- now loaded) reload-ms)
          (set! loaded now)
          (let ((next (clock-options (load-burl-settings))))
            (unless (equal? next options)
              (set! options next)
              (set! changed? #t))))
        (let ((next (clock-parts (localtime (current-time)) (assq-ref options 'twelve-hour))))
          (unless (equal? next parts)
            (set! parts next)
            (set! changed? #t)))
        changed?))
    (run-layer-scene socket "desktop-clock"
                     (lambda (width height) (desktop-clock-nodes options parts width height))
                     step!)))

(when (string-suffix? "scheme/burl/desktop-clock.scm" (car (command-line)))
  (sigaction SIGPIPE SIG_IGN)
  (sigaction SIGTERM (lambda (_) (throw 'quit 0)))
  (sigaction SIGINT (lambda (_) (throw 'quit 0)))
  (match (layer-arguments (cdr (command-line)))
    (((? string? socket) config _)
     (install-tokens! (or config (burl-root)))
     (run-desktop-clock socket))
    (_ (display "Usage: desktop-clock.scm --ui-socket SOCKET [--config DIR]\n" (current-error-port))
       (exit 2))))
