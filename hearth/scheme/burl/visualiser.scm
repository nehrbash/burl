(define-module (burl visualiser)
  #:use-module (burl desktop-clock)
  #:use-module (burl hypr-ipc)
  #:use-module (burl motion)
  #:use-module (burl scheme-watch)
  #:use-module (burl system-worker)
  #:use-module (burl tokens)
  #:use-module (hearth theme)
  #:use-module (ice-9 binary-ports)
  #:use-module (ice-9 match)
  #:use-module (rnrs bytevectors)
  #:use-module (srfi srfi-1)
  #:use-module (srfi srfi-9)
  #:export (visualiser-options parse-cava-frame monstercat visualiser-visible?
            visualiser-nodes visualiser-surface-thickness cava-config cava-action
            cava-retry-ms make-cava-feed cava-feed-poll! cava-feed-ports cava-feed-stop!
            run-visualiser))

;; Cava bars on a click-through layer surface below the windows. The surface is
;; docked to the bottom edge, leaving the bar's exclusive zone to the bar.

(define frame-thickness 10)
(define side-fraction 0.4)
(define height-fraction 0.4)
(define corner-radius 12)
(define bar-gap 4)
(define left-gap 8)
(define windows-poll-ms 500)
(define reload-ms 1000)
(define ascii-range 1000)
(define max-buffer 65536)
(define transition-ms 217)
(define cava-retry-ms 5000)

(define (visualiser-options settings)
  (define (setting name default)
    (burl-setting settings (list "background" "visualiser" name) default))
  (define (factor name)
    (let ((value (setting name 1))) (if (real? value) (max 0 (min 8 value)) 1)))
  (let ((bars (burl-setting settings '("services" "visualiserBars") 45)))
    `((enabled . ,(and (eq? #t (burl-setting settings '("background" "enabled") #t))
                       (eq? #t (setting "enabled" #f))))
      (auto-hide . ,(eq? #t (setting "autoHide" #t)))
      (rounding . ,(factor "rounding"))
      (spacing . ,(factor "spacing"))
      (bars . ,(if (exact-integer? bars) (max 1 (min 128 bars)) 45)))))

(define* (cava-config bars #:key (channels "mono") (framerate 30) (noise-reduction 85))
  (format #f "[general]
bars = ~a
framerate = ~a
lower_cutoff_freq = 50
higher_cutoff_freq = 10000
[input]
method = pipewire
source = auto
[output]
method = raw
raw_target = /dev/stdout
data_format = ascii
ascii_max_range = ~a
bar_delimiter = 59
frame_delimiter = 10
channels = ~a
[smoothing]
noise_reduction = ~a
" bars framerate ascii-range channels noise-reduction))

;; COUNT values in 0..1 from one line of cava's ascii output, or #f.
(define (parse-cava-frame line count)
  (let ((values (filter-map (lambda (text)
                              (let ((n (string->number text)))
                                (and n (real? n)
                                     (exact->inexact (max 0 (min 1 (/ n ascii-range)))))))
                            (string-split (string-trim-both line) #\;))))
    (and (= count (length values)) values)))

;; Each bar keeps at least two thirds of its neighbour, from both sides.
(define (monstercat values)
  (define (sweep values)
    (reverse
     (cdr (fold (lambda (value state)
                  (let ((carry (max value (/ (car state) 1.5))))
                    (cons carry (cons carry (cdr state)))))
                (list 0.0)
                values))))
  (map max (sweep values) (reverse (sweep (reverse values)))))

;; With auto hide the bars show only while every window on the monitor's active
;; workspace floats.
(define (visualiser-visible? options monitors clients output)
  (and (assq-ref options 'enabled)
       (or (not (assq-ref options 'auto-hide))
           (let* ((monitor (and (vector? monitors)
                                (find (lambda (m) (equal? output (assoc-ref m "name")))
                                      (vector->list monitors))))
                  (workspace (and monitor (assoc-ref monitor "activeWorkspace")))
                  (id (and workspace (assoc-ref workspace "id"))))
             (every (lambda (client)
                      (or (not (equal? id (assoc-ref (or (assoc-ref client "workspace") '()) "id")))
                          (eq? #t (assoc-ref client "floating"))))
                    (if (vector? clients) (vector->list clients) '()))))))

(define (bar-height output-height)
  (inexact->exact (round (* height-fraction (- output-height (* 2 frame-thickness))))))

;; The surface reaches the screen edge, so it also covers the frame.
(define (visualiser-surface-thickness output-height)
  (+ (bar-height output-height) frame-thickness))

;; A full-height bar with rounded top corners; only its offset changes, so the
;; renderer animates it without tessellating again.
(define (bar-path width height radius)
  (if (> radius 0)
      (vector (vector "M" 0 height) (vector "L" 0 radius) (vector "Q" 0 0 radius 0)
              (vector "L" (- width radius) 0) (vector "Q" width 0 width radius)
              (vector "L" width height) #("Z"))
      (vector (vector "M" 0 height) (vector "L" 0 0) (vector "L" width 0)
              (vector "L" width height) #("Z"))))

;; VALUES mirrors outwards from both edges: low frequencies sit innermost on the
;; left and outermost on the right of the gap's left edge.
(define (visualiser-nodes options values width height visible?)
  (let* ((count (length values))
         (left (* left-gap (assq-ref options 'spacing)))
         (area (- width left frame-thickness))
         (side (* area side-fraction))
         (slot (if (zero? count) 0 (/ side count)))
         (bar (- slot (* bar-gap (assq-ref options 'spacing))))
         (tall (- height frame-thickness))
         (ink (theme-color 'primary)))
    (if (or (<= bar 0) (<= tall 0))
        #()
        (let ((path (bar-path (exact->inexact bar) (exact->inexact height)
                              (exact->inexact
                               (min (* corner-radius (assq-ref options 'rounding)) (/ bar 2)))))
              (reversed (reverse values)))
          (define (side-nodes name origin values)
            (map (lambda (index value)
                   (let ((shown? (and visible? (> value 0.001))))
                     `((key . ,(format #f "visualiser-~a-~a" name index))
                       (kind . "path")
                       (bounds . ,(vector (+ origin (* index slot)) 0 bar height))
                       (offset . ,(vector 0 (if visible? (* tall (- 1 value)) height)))
                       (color . ,(vector (vector-ref ink 0) (vector-ref ink 1) (vector-ref ink 2)
                                         (if shown? 0.7 0.0)))
                       (transition_ms . ,transition-ms)
                       (path . ((commands . ,path) (fill . #t))))))
                 (iota count) values))
          (list->vector
           (append (side-nodes "left" left reversed)
                   (side-nodes "right" (+ left (* area (- 1 side-fraction))) values)))))))

;;; Cava

;; A cava that died, with PipeWire restarting say, is started again after RETRY-AT.
(define (cava-action visible? running? now retry-at)
  (cond ((not visible?) (and running? 'stop))
        ((and (not running?) (>= now retry-at)) 'start)
        (else #f)))

(define (start-cava config)
  (let* ((directory (string-append (or (getenv "XDG_RUNTIME_DIR") "/tmp") "/hearth"))
         (file (string-append directory "/burl-visualiser-" (number->string (getpid)) ".conf"))
         (ends (pipe))
         (null (open-file "/dev/null" "r+")))
    (false-if-exception (mkdir directory #o700))
    (call-with-output-file file (lambda (port) (display config port)))
    (let ((pid (false-if-exception
                (spawn "cava" (list "cava" "-p" file)
                       #:input null #:output (cdr ends) #:error null))))
      (close-port (cdr ends))
      (close-port null)
      (if pid
          (begin (setvbuf (car ends) 'block 65536) (list pid (car ends) file))
          (begin (close-port (car ends))
                 (false-if-exception (delete-file file))
                 (display "visualiser: cannot run cava\n" (current-error-port))
                 #f)))))

(define (stop-cava! cava)
  (match cava
    ((pid port file)
     (close-port port)
     (false-if-exception (kill pid SIGTERM))
     (false-if-exception (waitpid pid))
     (false-if-exception (delete-file file)))))

;; (LINE . REST): the newest complete line of TEXT, or #f, and what follows it.
(define (newest-line text)
  (let ((end (string-rindex text #\newline)))
    (if (not end)
        (cons #f text)
        (let ((start (string-rindex text #\newline 0 end)))
          (cons (substring text (if start (+ start 1) 0) end)
                (substring text (+ end 1)))))))

;; A cava run on CONFIG only while its bars are wanted.
(define-record-type <cava-feed>
  (%make-cava-feed config cava buffer retry-at)
  cava-feed?
  (config feed-config)
  (cava feed-cava set-feed-cava!)
  (buffer feed-buffer set-feed-buffer!)
  (retry-at feed-retry-at set-feed-retry-at!))

(define (make-cava-feed config) (%make-cava-feed config #f "" 0))

(define (cava-feed-ports feed)
  (match (feed-cava feed)
    ((_ port _) (list port))
    (#f '())))

(define (cava-feed-stop! feed)
  (when (feed-cava feed)
    (stop-cava! (feed-cava feed))
    (set-feed-cava! feed #f)
    (set-feed-buffer! feed "")))

;; The newest line of bars since the last call, `ended' once cava has stopped, or #f.
(define (cava-feed-poll! feed wanted? now)
  (define (retry-later!) (set-feed-retry-at! feed (+ now cava-retry-ms)))
  (case (cava-action wanted? (and (feed-cava feed) #t) now (feed-retry-at feed))
    ((stop) (cava-feed-stop! feed) 'ended)
    ((start)
     (set-feed-cava! feed (start-cava (feed-config feed)))
     (unless (feed-cava feed) (retry-later!))
     #f)
    (else
     (match (cava-feed-ports feed)
       (() #f)
       ((port)
        (and (pair? (car (select (list port) '() '() 0 0)))
             (let ((chunk (get-bytevector-some port)))
               (if (eof-object? chunk)
                   (begin (cava-feed-stop! feed) (retry-later!) 'ended)
                   (match (newest-line (string-append (feed-buffer feed) (utf8->string chunk)))
                     ((line . rest)
                      (set-feed-buffer! feed (if (> (string-length rest) max-buffer) "" rest))
                      line))))))))))

(define (run-visualiser socket output)
  (define (silence options) (make-list (assq-ref options 'bars) 0.0))
  (define (feed-for options) (make-cava-feed (cava-config (assq-ref options 'bars))))
  (let* ((options (visualiser-options (load-burl-settings)))
         (values (silence options))
         (feed (feed-for options))
         (visible? #f)
         (watch (make-scheme-watch))
         (polled 0)
         (loaded 0))
    ;; #t when the values changed.
    (define (read-frame! now)
      (match (cava-feed-poll! feed visible? now)
        (#f #f)
        ('ended (set! values (silence options)) #t)
        (line
         (let ((frame (parse-cava-frame line (length values))))
           (and frame
                (let ((next (monstercat frame)))
                  (and (not (equal? next values))
                       (begin (set! values next) #t))))))))
    (define (step! now)
      (let ((changed? (scheme-watch-poll! watch now)))
        (when (>= (- now loaded) reload-ms)
          (set! loaded now)
          (let ((next (visualiser-options (load-burl-settings))))
            (unless (equal? next options)
              (cava-feed-stop! feed)
              (set! options next)
              (set! feed (feed-for options))
              (set! values (silence options))
              (set! changed? #t))))
        (when (>= (- now polled) windows-poll-ms)
          (set! polled now)
          (let ((next (and (assq-ref options 'enabled)
                           ;; Hidden also stops cava.
                           (not (motion-paused?))
                           (visualiser-visible? options (hypr-json "monitors") (hypr-json "clients")
                                                output))))
            (unless (eq? next visible?)
              (set! visible? next)
              (set! changed? #t))))
        (or (read-frame! now) changed?)))
    (dynamic-wind
      (lambda () #t)
      (lambda ()
        (run-layer-scene socket "visualiser"
                         (lambda (width height)
                           (if (assq-ref options 'enabled)
                               (visualiser-nodes options values width height visible?)
                               #()))
                         step!
                         #:sources (lambda () (cava-feed-ports feed))))
      (lambda () (cava-feed-stop! feed)))))

(when (string-suffix? "scheme/burl/visualiser.scm" (car (command-line)))
  (sigaction SIGPIPE SIG_IGN)
  (sigaction SIGTERM (lambda (_) (throw 'quit 0)))
  (sigaction SIGINT (lambda (_) (throw 'quit 0)))
  (match (layer-arguments (cdr (command-line)))
    (((? string? socket) config (output))
     (install-tokens! (or config (burl-root)))
     (run-visualiser socket output))
    (_ (display "Usage: visualiser.scm --ui-socket SOCKET [--config DIR] -- OUTPUT\n"
                (current-error-port))
       (exit 2))))
