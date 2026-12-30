(define-module (burl sound-trees)
  #:use-module (burl desktop-clock)
  #:use-module (burl hypr-ipc)
  #:use-module (burl motion)
  #:use-module (burl scheme-watch)
  #:use-module (burl spectrum)
  #:use-module (burl system-worker)
  #:use-module (burl tokens)
  #:use-module (hearth ui)
  #:use-module (ice-9 match)
  #:use-module (srfi srfi-1)
  #:use-module (srfi srfi-26)
  #:use-module (stage-control)
  #:export (sound-trees-beside window-beside follow bloom-targets beats push-beats sound-tree-nodes run-sound-trees))

;; A painted tree on each side of the music player, its boughs lit by the left and the
;; right channel and in leaf and blossom while they stay loud. The overlay is unmapped, and nothing listens, while no player shows.

;; As in shaders/sound-tree.wgsl.
(define bands 13)
(define pad 40)
;; TREE in assets/woodland/limbs.py, which prints how many boughs each tree has.
(define aspect 595/2048)
(define left-boughs 11)
(define right-boughs 8)
(define bar-width 60)
(define narrowest 120)
(define fps 60)
(define grow-ms 1100)
(define fade-ms 260)
;; How long the light takes to come most of the way up to the sound, and to sink back.
(define glow-ms '(220 . 900))
;; Bloom follows the swell of the music and not its beats, which would open the leaves in jerks.
(define swell-ms '(2200 . 5500))
(define bloom-ms '(1200 . 1800))
;; How long the music has been silent before the leaves go.
(define rest-ms 4000)
;; Beats are what stands out of the sound around them. As many as sound-tree.wgsl's TRAIL are
;; on their way out along a bough, one every BEAT-MS.
(define around-ms '(420 . 420))
(define trail 9)
(define beat-ms 75)
(define windows-poll-ms 250)
(define reload-ms 1000)

;; The window classes that trees grow beside, in lower case.
(define (sound-trees-beside settings)
  (let ((classes (burl-setting settings '("background" "soundTrees" "beside") #())))
    (if (vector? classes)
        (map string-downcase (filter string? (vector->list classes)))
        '())))

(define (field value . keys)
  (fold (lambda (key value) (and (pair? value) (assoc-ref value key))) value keys))

;; #(X Y WIDTH HEIGHT) on OUTPUT of the window of one of CLASSES that it shows, or #f.
(define (window-beside classes monitors clients output)
  (let* ((entries (lambda (value) (if (vector? value) (vector->list value) '())))
         (monitor (find (lambda (m) (equal? output (field m "name"))) (entries monitors)))
         ;; By name, as Hyprland gives every special workspace the same id in places.
         (special (field monitor "specialWorkspace" "name"))
         (shown (if (member special '(#f "")) (field monitor "activeWorkspace" "name") special))
         (window (and monitor
                      (find (lambda (client)
                              (and (member (string-downcase (or (field client "class") "")) classes)
                                   (equal? shown (field client "workspace" "name"))
                                   (eqv? 0 (or (field client "fullscreen") 0))))
                            (entries clients)))))
    (match (and window (cons (field window "at") (field window "size")))
      ((#(x y) . #(width height))
       (vector (- x (field monitor "x")) (- y (field monitor "y")) width height))
      (_ #f))))

;; LEVELS shared out among BOUGHS, each as loud as the loudest of its share, and silence for
;; the rest of the shader's levels.
(define (bough-levels levels boughs)
  (append (map (lambda (bough)
                 (let ((from (floor (* bands (/ bough boughs))))
                       (to (ceiling (* bands (/ (1+ bough) boughs)))))
                   (apply max (take (drop levels from) (- to from)))))
               (iota boughs))
          (make-list (- bands boughs) 0.0)))

;; VALUES after MS of following TARGETS at PACE, as (RISE . FALL). They come to rest at 0, so
;; that a silent tree is not drawn again.
(define (follow values targets pace ms)
  (map (lambda (value target)
         (let* ((pace (if (> target value) (car pace) (cdr pace)))
                (next (+ value (* (- target value) (- 1 (exp (- (/ ms pace))))))))
           (if (and (= target 0) (< next 0.01)) 0.0 next)))
       values targets))

;; What BLOOMS are to follow while the music swells to SWELL. They only grow while it is
;; PLAYING?, and all go when it is not.
(define (bloom-targets blooms swell playing?)
  (map (lambda (bloom swell) (if playing? (max bloom swell) 0.0)) blooms swell))

;; How far each of LEVELS stands out of the sound AROUND it, 0..1.
(define (beats levels around)
  (map (lambda (level around) (max 0.0 (min 1.0 (* 2.4 (- level around 0.03))))) levels around))

;; TRAILS, a list of every band's beat from the newest, having heard NOW. NEXT? starts a new one.
(define (push-beats trails now next?)
  (if next?
      (cons now (drop-right trails 1))
      (cons (map max now (car trails)) (cdr trails))))

;; TRAILS bough by bough, three beats to a number, as sound-tree.wgsl unpacks them.
(define (pack-trails trails)
  (define (pack . beats)
    (let loop ((bytes (map (lambda (beat) (inexact->exact (round (* 255 beat)))) beats)))
      (match bytes
        (() '())
        ((a b c . rest) (cons (+ (* 65536 a) (* 256 b) c) (loop rest))))))
  (apply append-map pack trails))

;; A bough's level and bloom as sound-tree.wgsl unpacks them.
(define (pack-bough level bloom)
  (+ (round (* 1000 level)) (min 0.99 (/ (round (* 250 bloom)) 250))))

;; The trees standing on WINDOW's bottom edge, as tall as it where there is room. LEVELS are
;; the left channel's from the bass up, then the right's, and so are BLOOMS and each of TRAILS,
;; whose newest is as far THROUGH its time.
(define (sound-tree-nodes levels blooms trails through window output-width shown?)
  (match window
    (#(x y width height)
     (define (tree name room edge part boughs mirrored?)
       (let* ((wide (min room (* aspect height)))
              (tall (/ wide aspect))
              (left (if mirrored? edge (- edge wide))))
         (if (< wide narrowest)
             '()
             `(((key . ,(string-append "sound-tree-" name)) (kind . "shader")
                (bounds . ,(vector (exact->inexact (- left pad))
                                   (exact->inexact (- (+ y height) tall pad))
                                   (exact->inexact (+ wide (* 2 pad)))
                                   (exact->inexact (+ tall (* 2 pad)))))
                (shader . ((name . "sound-tree.wgsl")
                           (images . ,(vector (string-append "woodland/sound-tree-" name ".png")
                                              (string-append "woodland/sound-tree-" name "-map.png")
                                              (string-append "woodland/sound-tree-" name "-leaf.png")
                                              (string-append "woodland/sound-tree-" name "-leaf-map.png")))
                           (params . ,(list->vector
                                       (append (map pack-bough
                                                    (bough-levels (part levels) boughs)
                                                    (bough-levels (part blooms) boughs))
                                               (list (let ((accent (pack-color (art-color 'primary))))
                                                       (if mirrored? (- -1 accent) accent)))
                                               (bark-hues)
                                               (pack-trails
                                                (map (lambda (beats) (bough-levels (part beats) boughs))
                                                     trails))
                                               (list through))))
                           (fps . ,fps)
                           (progress . ((from . ,(if shown? 0 1)) (to . ,(if shown? 1 0))
                                        (ms . ,(if shown? grow-ms fade-ms))
                                        (easing . ,(if shown? "out_cubic" "linear")))))))))))
     (list->vector
      (append (tree "left" (- x bar-width) x (cut take <> bands) left-boughs #f)
              (tree "right" (- output-width x width) (+ x width) (cut drop <> bands)
                    right-boughs #t))))
    (_ #())))

(define silence (make-list (* 2 bands) 0.0))
(define no-beats (make-list trail silence))

(define (run-sound-trees socket control output)
  (let ((client (make-ui-client socket "sound-trees" #()
                                '((input_region . "nodes") (keyboard . "none"))))
        (watch (make-scheme-watch))
        (feed (make-spectrum-feed bands #:channels 2 #:fps fps))
        (classes '())
        (levels silence) (glow silence) (swell silence) (blooms silence) (heard 0)
        (around silence) (trails no-beats) (newest 0) (played #f)
        (window #f) (shown? #f) (mapped? #f) (unmap-at #f)
        (width #f) (loaded 0) (polled 0))
    (define (drain!)
      (let ((message (ui-receive client #:timeout 0)))
        (when message
          (when (equal? (ui-field message "type") "viewport")
            (set! width (ui-field message "width")))
          (drain!))))
    (define (poll-window! now)
      (when (>= (- now loaded) reload-ms)
        (set! loaded now)
        (set! classes (sound-trees-beside (load-burl-settings))))
      (when (>= (- now polled) windows-poll-ms)
        (set! polled now)
        (let ((next (and (pair? classes) (not (motion-paused?))
                         (window-beside classes (hypr-json "monitors") (hypr-json "clients")
                                        output))))
          (when next (set! window next))
          (set! shown? (and next #t)))))
    ;; The window has gone before its trees have faded, so they are drawn where it was.
    (define (map! now)
      (cond (shown?
             (set! unmap-at #f)
             (unless mapped? (set! mapped? (stage-overlay-command! control "show"))))
            ((and mapped? (not unmap-at)) (set! unmap-at (+ now fade-ms)))
            ((and unmap-at (>= now unmap-at) (stage-overlay-command! control "hide"))
             (set! mapped? #f)
             (set! unmap-at #f)
             (set! window #f))))
    (define (listen! now)
      (match (spectrum-feed-poll! feed shown? now)
        (#f #f)
        ('ended (set! levels silence))
        (next (set! levels next)))
      (let ((ms (min 100 (- now heard))))
        (set! glow (follow glow levels glow-ms ms))
        (set! swell (follow swell levels swell-ms ms))
        (set! around (follow around levels around-ms ms))
        (when (any (cut > <> 0.05) levels) (set! played now))
        (set! blooms (follow blooms
                             (bloom-targets blooms swell (and played (< (- now played) rest-ms)))
                             bloom-ms ms))
        (let ((next? (>= (- now newest) beat-ms)))
          (set! trails (push-beats trails (beats levels around) next?))
          ;; Kept to its pace, so that the pulses run evenly.
          (when next?
            (set! newest (if (> (- now newest) (* 3 beat-ms)) now (+ newest beat-ms)))))
        (set! heard now)))
    (ui-connect! client)
    (dynamic-wind
      (const #t)
      (lambda ()
        (let loop ()
          (let ((now ((motion-clock))))
            (drain!)
            (scheme-watch-poll! watch now)
            (poll-window! now)
            (map! now)
            (listen! now)
            (ui-sync! client (if (and mapped? width)
                                 (sound-tree-nodes glow blooms trails
                                                   (max 0.0 (min 1.0 (/ (- now newest) beat-ms 1.0)))
                                                   window width shown?)
                                 #())))
          (select (cons (ui-port client) (spectrum-feed-ports feed)) '() '()
                  0 (cond ((not (or shown? mapped?)) 250000)
                          ;; A frame, while pulses are running.
                          ((equal? trails no-beats) 50000)
                          (else 15000)))
          (loop)))
      (lambda ()
        (spectrum-feed-stop! feed)
        (ui-close! client)))))

(when (string-suffix? "scheme/burl/sound-trees.scm" (car (command-line)))
  (sigaction SIGPIPE SIG_IGN)
  (sigaction SIGTERM (lambda (_) (throw 'quit 0)))
  (sigaction SIGINT (lambda (_) (throw 'quit 0)))
  (match (command-line)
    ((_ "--ui-socket" socket "--control" control "--bin" bin "--config" config "--" output)
     (setenv "HEARTH_BIN" bin)
     (install-tokens! config)
     (run-sound-trees socket control output))
    (_ (display "Usage: sound-trees.scm, as `hearth run --surface overlay --hidden' starts it, -- OUTPUT\n"
                (current-error-port))
       (exit 2))))
