(define-module (burl panels performance)
  #:declarative? #f
  #:use-module (burl frame)
  #:use-module (burl panel-kit)
  #:use-module (burl panel-view)
  #:use-module (burl performance-worker)
  #:use-module ((burl popout-kit) #:select (pk-capabilities! pk-shaders? pk-motion?))
  #:use-module ((burl tokens) #:select (art-color wash))
  #:use-module (burl tree)
  #:use-module (hearth theme)
  #:use-module (hearth view)
  #:use-module (srfi srfi-1)
  #:use-module (srfi srfi-9)
  #:export (make-performance-ui performance-message! performance-nodes
            performance-activate! format-rate format-total))

(define-record-type <performance-ui>
  (%make-performance-ui state failure disk settings fahrenheit? charge drawing)
  performance-ui?
  (state state set-state!)
  (failure failure set-failure!)
  (disk disk set-disk!)
  (settings settings)
  (fahrenheit? fahrenheit?)
  ;; (FROM . TO) of the battery's level, 0..1, or #f before the first.
  (charge charge set-charge!)
  (drawing drawing))

(define (make-performance-ui config)
  (%make-performance-ui #f #f #f
                        (or (config-ref config "dashboard" "performance") '())
                        (eq? #t (config-ref config "services" "useFahrenheitPerformance"))
                        #f (make-panel-view)))

;; A missing flag means shown.
(define (shown? model flag) (not (equal? (assoc flag (settings model)) (cons flag #f))))

(define (field object . keys)
  ;; The host's own messages have symbol keys, a worker's have strings.
  (let ((value (fold (lambda (key value) (panel-field value key)) object keys)))
    (and (not (eq? value 'null)) value)))

(define (performance-message! model message)
  (cond
    ((equal? (field message "type") "unavailable")
     (set-state! model #f)
     (set-failure! model "Performance worker stopped")
     #t)
    ((equal? (field message "service") "burl-performance")
     (let ((next (field message "state")))
       (and (not (equal? next (state model)))
            (let ((level (battery-level (field next "battery"))))
              (set-charge! model (cons (if (charge model) (cdr (charge model)) level) level))
              (set-state! model next)
              (set-failure! model #f)
              #t))))
    (else #f)))

(define (battery-level battery)
  (exact->inexact (/ (or (field battery "percent") 0) 100)))

(define (disks model)
  (let ((value (field (state model) "disks")))
    (if (vector? value) (vector->list value) '())))

(define (current-disk model)
  (let ((all (disks model)))
    (and (pair? all)
         (or (find (lambda (entry) (equal? (field entry "name") (disk model))) all)
             (car all)))))

(define (next-disk! model)
  (and (pair? (disks model))
       (let* ((names (map (lambda (entry) (field entry "name")) (disks model)))
              (rest (member (field (current-disk model) "name") names)))
         (set-disk! model (if (pair? (cdr rest)) (cadr rest) (car names)))
         #t)))

(define (performance-activate! model key)
  (panel-view-event! (drawing model) key (lambda (_action _message) (next-disk! model))))

;;; Formatting

(define (scaled value units)
  (let loop ((value (exact->inexact value)) (units units))
    (if (or (< value 1024) (null? (cdr units)))
        (format #f "~,1f ~a" value (car units))
        (loop (/ value 1024) (cdr units)))))

(define (format-rate bytes) (scaled bytes '("B/s" "KB/s" "MB/s" "GB/s")))
(define (format-total bytes) (scaled bytes '("B" "KB" "MB" "GB")))

(define (format-kib used total)
  (let loop ((divisor 1) (units '("KiB" "MiB" "GiB" "TiB")))
    (if (or (< (/ total divisor) 1024) (null? (cdr units)))
        (format #f "~,1f / ~,1f ~a" (exact->inexact (/ used divisor))
                (exact->inexact (/ total divisor)) (car units))
        (loop (* divisor 1024) (cdr units)))))

(define (percent fraction)
  (if (real? fraction)
      (format #f "~a%" (inexact->exact (round (* 100 fraction))))
      "...%"))

;;; Cards

;; The frame comes last, to lie over whatever fills the card.
(define (card name width height . children)
  (column #:key name #:width width #:height height #:shrink 0 #:fill 'surface-raised #:radius 12
    children
    (embed (woodland-frame-nodes (string-append "perf-" name "-frame") 0 0 width height)
           #:at #(0 0) #:width width #:height height)))

;; VIEW in the middle of a box, or at the end JUSTIFY names.
(define* (boxed x y width height view #:optional (justify "center"))
  (row #:at (vector x y) #:width width #:height height #:align "center" #:justify justify
    view))

(define (bar x y width height tone)
  (row #:at (vector x y) #:width width #:height height #:radius (/ height 2) #:fill tone))

;; A ring of SWEEP degrees from START, filled to FRACTION.
(define (gauge x y size start sweep fraction tone)
  (let* ((c (/ size 2))
         (fill (clamp (if (real? fraction) fraction 0) 0 1))
         (ring (lambda (sweep tone)
                 (path (arc-path c c (- c 6) start sweep) size size 8 #:at (vector x y)
                       #:tone tone))))
    (list (ring sweep (tint tone 0.18))
          (and (> fill 0.005) (ring (* sweep fill) tone)))))

(define (hero model name title glyph data tone)
  (let* ((usage (field data "usage"))
         (celsius (field data "temperature"))
         (heat (if (and celsius (> celsius 90)) 'danger tone))
         (degrees (and celsius
                       (inexact->exact
                        (ceiling (if (fahrenheit? model) (+ 32 (* 1.8 celsius)) celsius))))))
    (card name 471 160
      (gauge 14 14 56 -90 360 usage tone)
      (boxed 14 14 56 56 (icon glyph #:size 22 #:tone tone))
      (text title #:at #(84 20) #:width 170 #:size 'large #:tone tone)
      (text (or (field data "name") "Unknown")
            #:at #(84 46) #:width 190 #:size 'small #:tone 'text-muted)
      (boxed 18 96 24 24 (icon "thermometer" #:size 20 #:tone heat))
      (text (if degrees (format #f "~a°~a" degrees (if (fahrenheit? model) "F" "C")) "—")
            #:at #(48 99) #:width 120 #:size 'larger)
      (bar 20 134 180 8 (tint tone 0.18))
      (bar 20 134 (* 180 (clamp (/ (or celsius 0) 100) 0 1)) 8 heat)
      (text "Usage" #:at #(371 20) #:width 80 #:size 'small #:tone 'text-muted)
      (gauge 347 44 104 -90 360 usage tone)
      (boxed 347 44 104 104 (text (percent usage) #:size 'extra-large #:tone tone)))))

(define (ring-card name title glyph used total tone . extra)
  (let ((fraction (and used total (> total 0) (/ used total))))
    (card name 270 220
      (boxed 14 12 26 26 (icon glyph #:size 20 #:tone tone #:filled #t))
      (text title #:at #(48 15) #:width 190 #:size 'large)
      (gauge 80 42 110 135 270 fraction tone)
      (boxed 80 72 110 34 (text (percent fraction) #:size 'extra-large #:tone tone))
      (boxed 80 106 110 18 (text "Used" #:size 'small #:tone 'text-muted))
      (boxed 10 152 250 20 (text (if fraction (format-kib used total) "Unavailable")))
      extra)))

(define (storage-card model)
  (let ((entry (current-disk model))
        (pale (wash (theme-color 'accent) 0.18)))
    (ring-card "storage" "Storage" "hard_drive" (field entry "used") (field entry "total") 'accent
      (row #:press (and (pair? (disks model)) 'next-disk) #:at #(55 176) #:width 160 #:height 26
           #:radius 13 #:fill pale #:hover pale #:align "center" #:justify "center"
        (text (if entry (field entry "name") "No disks"))))))

(define chart-width 358)
(define chart-height 82)

(define (sparkline values maximum tone alpha)
  (let ((area (polyline-path values 31 maximum chart-width (- chart-height 2) #t))
        (line (polyline-path values 31 maximum chart-width (- chart-height 2) #f)))
    (and area
         (list (path area chart-width chart-height #:at #(16 44) #:tone (tint tone alpha))
               (path line chart-width chart-height 2 #:at #(16 44) #:tone tone)))))

(define (network-card model)
  (let* ((network (field (state model) "network"))
         (history (lambda (name)
                    (let ((value (field network name)))
                      (if (vector? value) (vector->list value) '()))))
         (down (history "history_down"))
         (up (history "history_up"))
         (maximum (apply max 1024 (append down up)))
         (value (lambda (name) (or (field network name) 0)))
         (line (lambda (y glyph caption shown tone)
                 (list (boxed 14 y 20 20 (icon glyph #:size 16 #:tone tone))
                       (text caption #:at (vector 40 (+ y 3)) #:width 100 #:size 'small
                             #:tone 'text-muted)
                       (boxed 150 y 224 20 (text shown #:tone tone) "end")))))
    (card "network" 390 220
      (boxed 14 12 24 24 (icon "swap_vert" #:size 20 #:tone 'primary))
      (text "Network" #:at #(46 14) #:width 200 #:size 'large)
      (map (lambda (i)
             (divider (tint 'primary (if (= i 3) 0.25 0.1))
                      #:at (vector 16 (+ 44 (* i (/ chart-height 3)))) #:width chart-width))
           (iota 4))
      (sparkline up maximum 'text-muted 0.15)
      (sparkline down maximum 'accent 0.2)
      (and (< (length down) 2)
           (boxed 16 44 chart-width chart-height
                  (text "Collecting data..." #:size 'small #:tone 'text-muted)))
      (line 138 "download" "Download" (format-rate (value "down")) 'accent)
      (line 162 "upload" "Upload" (format-rate (value "up")) 'text-muted)
      (line 186 "history" "Total"
            (format #f "↓ ~a  ↑ ~a" (format-total (value "down_total"))
                    (format-total (value "up_total")))
            'text-muted))))

(define (battery-time battery)
  (let ((status (field battery "status"))
        (seconds (field battery "seconds_to_empty")))
    (cond ((equal? status "Full") "Full")
          ((member status '("Charging" "Not charging")) "Charging")
          ((and seconds (> seconds 0))
           (let ((hours (quotient seconds 3600))
                 (minutes (quotient (remainder seconds 3600) 60)))
             (if (> hours 0) (format #f "~ah ~am" hours minutes) (format #f "~am" minutes))))
          (else "..."))))

;; The battery's level, rising or falling from the one before.
(define (charge-node key from level color)
  `((key . ,key) (kind . "shader") (bounds . #(0 0 150 200))
    (shader . ((name . "tank.wgsl")
               (params . ,(vector (vector-ref color 0) (vector-ref color 1) (vector-ref color 2)
                                  (vector-ref color 3) 12.0))
               (fps . 0)
               (progress . ((from . ,from) (to . ,level) (easing . "out_cubic")
                            (ms . ,(if (and (pk-motion?) (not (= from level))) 500 0))))))))

(define (battery-card model battery)
  (let ((level (battery-level battery))
        (color (faded (theme-color 'primary) 0.45)))
    (card "battery" 150 200
      (if (pk-shaders?)
          (embed (list (charge-node "perf-battery-level" (car (charge model)) level color))
                 #:at #(0 0) #:width 150 #:height 200)
          (row #:at (vector 0 (* 200 (- 1 level))) #:width 150 #:height (* 200 level)
               #:radius 12 #:fill color))
      (boxed 10 10 28 28 (icon "battery_full" #:size 24 #:tone 'primary))
      (text "Battery" #:at #(14 46) #:width 120 #:size 'larger)
      (boxed 10 130 128 18 (text (battery-time battery) #:size 'small #:tone 'text-muted) "end")
      (and (equal? (field battery "status") "Charging")
           (boxed 14 156 28 28 (icon "bolt" #:size 22 #:tone 'primary #:filled #t)))
      (boxed 40 152 98 36 (text (percent level) #:size 'extra-large) "end"))))

(define (cards model)
  (let ((gpu (field (state model) "gpu"))
        (memory (field (state model) "memory"))
        (battery (field (state model) "battery")))
    (filter
     identity
     (list
      (and (shown? model "showCpu")
           (hero model "cpu" "CPU" "memory" (field (state model) "cpu") 'primary))
      (and (shown? model "showGpu") gpu
           (hero model "gpu" "GPU" "desktop_windows" gpu 'accent))
      (and (shown? model "showStorage") (storage-card model))
      (and (shown? model "showNetwork") (network-card model))
      (and (shown? model "showMemory")
           (ring-card "memory" "Memory" "memory_alt" (field memory "used")
                      (field memory "total") 'accent))
      (and (shown? model "showBattery") battery (battery-card model battery))))))

;; Text outside the cards lies on the dashboard's painted art.
(define (performance-nodes model)
  (let ((shown (cards model))
        (ink (art-color 'text)))
    (panel-view-nodes! (drawing model) "perf-panel"
      (column #:width 954 #:gap 12
        (cond
          ((failure model) (text (failure model) #:tone (art-color 'danger)))
          ((not (state model)) (text "Measuring…" #:tone ink))
          (else #f))
        (if (null? shown)
            (column #:align "center" #:gap 8 #:pad 32
              (text "No widgets enabled" #:size 'large #:tone ink)
              (text "Enable widgets in the dashboard settings" #:tone ink))
            (row #:wrap #t #:gap 12 #:justify "center" shown)))
      #:focus? #f)))

;;; Panel hooks for (hearth panel-host); panel-visible! is the dashboard's.

(export make-panel panel-nodes panel-data panel-message! panel-activate! panel-worker-specs
        panel-input-stale? panel-visible! panel-capabilities!)
(define (panel-capabilities! _model capabilities) (pk-capabilities! capabilities))
(define (panel-input-stale? _model _message) #t)
(define (make-panel _name) (make-performance-ui (shell-config)))
(define (panel-nodes model) (performance-nodes model))
(define (panel-data model) '((surface . "performance")))
(define (panel-worker-specs _model) (list (performance-worker-spec "performance")))
(define (panel-message! model _worker message _send!) (performance-message! model message))
(define (panel-activate! model key _send!) (performance-activate! model key))
(define (panel-visible! _model visible? send!)
  (send! "performance" `((type . "watch") (active . ,visible?))))
