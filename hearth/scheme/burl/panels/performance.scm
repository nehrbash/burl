(define-module (burl panels performance)
  #:declarative? #f
  #:use-module (burl frame)
  #:use-module (burl panel-kit)
  #:use-module (burl performance-worker)
  #:use-module ((burl popout-kit) #:select (pk-capabilities! pk-shaders? pk-motion?))
  #:use-module ((burl tokens) #:select (art-color wash))
  #:use-module (burl tree)
  #:use-module (hearth controls)
  #:use-module (hearth theme)
  #:use-module (srfi srfi-1)
  #:use-module (srfi srfi-9)
  #:export (make-performance-ui performance-message! performance-nodes
            performance-activate! format-rate format-total))

(define-record-type <performance-ui>
  (%make-performance-ui state failure disk settings fahrenheit? charge)
  performance-ui?
  (state state set-state!)
  (failure failure set-failure!)
  (disk disk set-disk!)
  (settings settings)
  (fahrenheit? fahrenheit?)
  ;; (FROM . TO) of the battery's level, 0..1, or #f before the first.
  (charge charge set-charge!))

(define (make-performance-ui config)
  (%make-performance-ui #f #f #f
                        (or (config-ref config "dashboard" "performance") '())
                        (eq? #t (config-ref config "services" "useFahrenheitPerformance"))
                        #f))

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

(define (performance-activate! model key)
  (and (equal? key "perf-disk")
       (pair? (disks model))
       (let* ((names (map (lambda (entry) (field entry "name")) (disks model)))
              (rest (member (field (current-disk model) "name") names)))
         (set-disk! model (if (pair? (cdr rest)) (cadr rest) (car names)))
         #t)))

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

(define (card key width height . children)
  (apply layout-column key `((width . ,width) (height . ,height) (shrink . 0))
         (rounded-rect (string-append key "-bg") 0 0 width height 12
                       (theme-color 'surface-raised))
         (woodland-frame-nodes (string-append key "-frame") 0 0 width height)
         children))

(define (font name) (theme-font-size name))

(define* (rounded-rect key x y width height radius color #:key parent)
  (rect-node key x y width height color #:parent parent
             #:extra `((radius . ,(min radius (/ width 2) (/ height 2))))))

;; A ring of SWEEP degrees from START, filled to FRACTION.
(define (gauge key x y size start sweep fraction color)
  (let* ((c (/ size 2))
         (radius (- c 6))
         (fill (clamp (if (real? fraction) fraction 0) 0 1)))
    (append
     (path-node (string-append key "-track") x y size size
                (arc-path c c radius start sweep) (faded color 0.18) #:width 8)
     (if (> fill 0.005)
         (path-node (string-append key "-fill") x y size size
                    (arc-path c c radius start (* sweep fill)) color #:width 8)
         '()))))

(define (hero model key title icon data color)
  (let* ((usage (field data "usage"))
         (celsius (field data "temperature"))
         (hot? (and celsius (> celsius 90)))
         (tone (if hot? (theme-color 'danger) color))
         (degrees (and celsius
                       (inexact->exact
                        (ceiling (if (fahrenheit? model) (+ 32 (* 1.8 celsius)) celsius))))))
    (card key 400 160
          (gauge (string-append key "-badge") 14 14 56 -90 360 usage color)
          (glyph-node (string-append key "-icon") 14 14 56 56 icon 22 color)
          (text-node (string-append key "-title") 84 20 170 22 title (font 'large) color)
          (text-node (string-append key "-name") 84 46 190 18 (or (field data "name") "Unknown")
                     (font 'small) (theme-color 'text-muted))
          (glyph-node (string-append key "-thermometer") 18 96 24 24 "thermometer" 20 tone)
          (text-node (string-append key "-temperature") 48 99 120 20
                     (if degrees
                         (format #f "~a°~a" degrees (if (fahrenheit? model) "F" "C"))
                         "—")
                     (font 'larger) (theme-color 'text))
          (rounded-rect (string-append key "-bar") 20 134 180 8 4 (faded color 0.18))
          (rounded-rect (string-append key "-level") 20 134
                        (* 180 (clamp (/ (or celsius 0) 100) 0 1)) 8 4 tone)
          (text-node (string-append key "-usage-label") 300 20 80 16 "Usage"
                     (font 'small) (theme-color 'text-muted))
          (gauge (string-append key "-dial") 276 44 104 -90 360 usage color)
          (centered-text (string-append key "-usage") 276 44 104 104 (percent usage)
                         (font 'extra-large) color))))

(define (ring-card key title icon used total color extra)
  (let ((fraction (and used total (> total 0) (/ used total))))
    (card key 270 210
          (glyph-node (string-append key "-icon") 14 12 26 26 icon 20 color #:filled? #t)
          (text-node (string-append key "-title") 48 15 190 22 title (font 'large)
                     (theme-color 'text))
          (gauge (string-append key "-ring") 80 42 110 135 270 fraction color)
          (centered-text (string-append key "-percent") 80 72 110 34 (percent fraction)
                         (font 'extra-large) color)
          (centered-text (string-append key "-used") 80 106 110 18 "Used"
                         (font 'small) (theme-color 'text-muted))
          (centered-text (string-append key "-amount") 10 152 250 20
                         (if fraction (format-kib used total) "Unavailable")
                         (font 'normal) (theme-color 'text))
          extra)))

(define (storage-card model)
  (let ((entry (current-disk model)))
    (ring-card "perf-storage" "Storage" "hard_drive"
               (field entry "used") (field entry "total") (theme-color 'accent)
               (append
                (box-node "perf-disk" 55 176 160 26
                          #:extra (if (pair? (disks model))
                                      '((input . #t) (input_role . "button"))
                                      '()))
                (rounded-rect "perf-disk-bg" 0 0 160 26 13 (wash (theme-color 'accent) 0.18)
                              #:parent "perf-disk")
                (centered-text "perf-disk-name" 0 0 160 26
                               (if entry (field entry "name") "No disks")
                               (font 'normal) (theme-color 'text) #:parent "perf-disk")))))

(define chart-width 358)
(define chart-height 82)

(define (sparkline key values maximum color alpha)
  (let ((area (polyline-path values 31 maximum chart-width (- chart-height 2) #t))
        (line (polyline-path values 31 maximum chart-width (- chart-height 2) #f)))
    (if area
        (append (path-node (string-append key "-area") 16 44 chart-width chart-height
                           area (faded color alpha))
                (path-node (string-append key "-line") 16 44 chart-width chart-height
                           line color #:width 2))
        '())))

(define (network-card model)
  (let* ((network (field (state model) "network"))
         (history (lambda (name)
                    (let ((value (field network name)))
                      (if (vector? value) (vector->list value) '()))))
         (down (history "history_down"))
         (up (history "history_up"))
         (maximum (apply max 1024 (append down up)))
         (value (lambda (name) (or (field network name) 0)))
         (row (lambda (key y icon caption text color)
                (append
                 (glyph-node (string-append key "-icon") 14 y 20 20 icon 16 color)
                 (text-node (string-append key "-label") 40 (+ y 3) 100 16 caption
                            (font 'small) (theme-color 'text-muted))
                 (centered-text (string-append key "-value") 150 y 224 20 text (font 'normal)
                                color #:justify "end")))))
    (card "perf-network" 390 220
          (glyph-node "perf-network-icon" 14 12 24 24 "swap_vert" 20 (theme-color 'primary))
          (text-node "perf-network-title" 46 14 200 22 "Network" (font 'large)
                     (theme-color 'text))
          (append-map (lambda (i)
                        (rect-node (format #f "perf-network-grid-~a" i)
                                   16 (+ 44 (* i (/ chart-height 3))) chart-width 1
                                   (faded (theme-color 'primary) (if (= i 3) 0.25 0.1))))
                      (iota 4))
          (sparkline "perf-network-up" up maximum (theme-color 'text-muted) 0.15)
          (sparkline "perf-network-down" down maximum (theme-color 'accent) 0.2)
          (if (< (length down) 2)
              (centered-text "perf-network-wait" 16 44 chart-width chart-height
                             "Collecting data..." (font 'small) (theme-color 'text-muted))
              '())
          (row "perf-download" 138 "download" "Download" (format-rate (value "down"))
               (theme-color 'accent))
          (row "perf-upload" 162 "upload" "Upload" (format-rate (value "up"))
               (theme-color 'text-muted))
          (row "perf-total" 186 "history" "Total"
               (format #f "↓ ~a  ↑ ~a" (format-total (value "down_total"))
                       (format-total (value "up_total")))
               (theme-color 'text-muted)))))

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
  (let* ((level (battery-level battery))
         (color (faded (theme-color 'primary) 0.45))
         (charging? (equal? (field battery "status") "Charging")))
    (card "perf-battery" 150 200
          (if (pk-shaders?)
              (list (charge-node "perf-battery-level" (car (charge model)) level color))
              (rounded-rect "perf-battery-level" 0 (* 200 (- 1 level)) 150 (* 200 level) 12
                            color))
          (glyph-node "perf-battery-icon" 10 10 28 28 "battery_full" 24 (theme-color 'primary))
          (text-node "perf-battery-title" 14 46 120 20 "Battery" (font 'larger)
                     (theme-color 'text))
          (centered-text "perf-battery-time" 10 130 128 18 (battery-time battery) (font 'small)
                         (theme-color 'text-muted) #:justify "end")
          (if charging?
              (glyph-node "perf-battery-bolt" 14 156 28 28 "bolt" 22 (theme-color 'primary)
                          #:filled? #t)
              '())
          (centered-text "perf-battery-percent" 40 152 98 36 (percent level) (font 'extra-large)
                         (theme-color 'text) #:justify "end"))))

(define (cards model)
  (let ((gpu (field (state model) "gpu"))
        (memory (field (state model) "memory"))
        (battery (field (state model) "battery")))
    (filter
     identity
     (list
      (and (shown? model "showCpu")
           (hero model "perf-cpu" "CPU" "memory" (field (state model) "cpu")
                 (theme-color 'primary)))
      (and (shown? model "showGpu") gpu
           (hero model "perf-gpu" "GPU" "desktop_windows" gpu (theme-color 'accent)))
      (and (shown? model "showStorage") (storage-card model))
      (and (shown? model "showNetwork") (network-card model))
      (and (shown? model "showMemory")
           (ring-card "perf-memory" "Memory" "memory_alt" (field memory "used")
                      (field memory "total") (theme-color 'accent) '()))
      (and (shown? model "showBattery") battery (battery-card model battery))))))

(define (performance-nodes model)
  (let ((shown (cards model)))
    (list->vector
     (layout-column "perf-panel" '((width . 840) (gap . 12))
       (cond
         ((failure model)
          (layout-text "perf-error" (failure model) #:color (art-color 'danger)))
         ((not (state model))
          (layout-text "perf-waiting" "Measuring…" #:color (art-color 'text)))
         (else '()))
       (if (null? shown)
           (layout-column "perf-empty" '((align . "center") (gap . 8) (padding . 32))
             (layout-text "perf-empty-title" "No widgets enabled" #:size (font 'large)
                          #:color (art-color 'text))
             (layout-text "perf-empty-hint" "Enable widgets in the dashboard settings"
                          #:color (art-color 'text)))
           (apply layout-row "perf-cards" '((wrap . #t) (gap . 12) (justify . "center")) shown))))))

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
