;; The launcher's fixed layers: sky, moon, graph, search pill and captions.
(define-module (burl launcher scene)
  #:use-module (srfi srfi-1)
  #:use-module (burl launcher model)
  #:use-module (burl launcher palette)
  #:use-module (burl launcher preview-card)
  #:use-module (burl launcher quick-grid)
  #:export (moon-phase sky-nodes graph-nodes search-geometry search-nodes caption-nodes
            status-nodes confirm-nodes))

(define synodic-seconds (* 29.530588853 86400))
;; The new moon of 2000-01-06 18:14 UTC.
(define new-moon-epoch 947182440)

;; 0 at new, 0.5 at full.
(define (moon-phase seconds)
  (let ((cycles (/ (- seconds new-moon-epoch) synodic-seconds)))
    (exact->inexact (- cycles (floor cycles)))))

(define asset-directory "woodland/launcher/")
(define (asset name) (string-append asset-directory name))

(define (progress closing?)
  (if closing?
      '((from . 1) (to . 0) (ms . 300) (easing . "in_cubic"))
      '((from . 0) (to . 1) (ms . 480) (easing . "out_cubic"))))

;; SHADERS? is whether the renderer can run them; CAMERA? whether the graph is up.
;; STILL? holds the sky's clock, so that nothing in it drifts.
(define* (sky-nodes width height #:key shaders? camera? closing? phase still?)
  (if (not shaders?)
      ;; The colour tints the gradient.
      (list (rect-node "sky" 0 0 width height #(1 1 1 1)
                       #:extra `((gradient
                                  . ((angle . 90)
                                     (stops . ,(vector (vector 0 (hex-linear "070c1d"))
                                                       (vector 0.5 (hex-linear "172435"))
                                                       (vector 1 (hex-linear "261c30")))))))))
      (let ((node (lambda (key name images params)
                    `((key . ,key) (kind . "shader") (bounds . ,(vector 0 0 width height))
                      (shader . ((name . ,name)
                                 (images . ,images)
                                 (params . ,params)
                                 ,@(if camera? '((camera_of . "graph")) '())
                                 (fps . ,(if still? 0 30))
                                 (progress . ,(progress closing?))))))))
        ;; The shaders read the second `params' vector's and the first one's x.
        (list
         (node "sky" "launcher-sky.wgsl"
               (vector (asset "sky-clouds.png") (asset "veil-clouds.png")
                       (asset "fragments.png") (asset "islands.png"))
               (if still? (vector 1) #()))
         (let ((size (max 180 (* height 0.36))))
           (node "moon" "launcher-moon.wgsl" (vector (asset "moon.png"))
                 (vector phase size (* width 0.72) (+ (* height 0.13) (/ size 2))
                         (if still? 1 0))))))))

(define (graph-nodes width height wire state)
  (list `((key . "gm") (kind . "graph_model") (model . ,wire))
        `((key . "graph") (kind . "graph") (bounds . ,(vector 0 0 width height))
          (input . #t) (capture_keys . #("Tab" "Escape")) (graph . ,state))))

;;; Search pill

(define pill-width 880)
(define pill-height 64)

;; The pill's box and the typed text's: (X Y W H TEXT-X TEXT-Y TEXT-W TEXT-H).
(define (search-geometry width height)
  (let* ((w (min pill-width (- width 32)))
         (x (/ (- width w) 2))
         (y (- height (* height 0.08) pill-height)))
    (list x y w pill-height (+ x 68) (+ y 20) (max 1 (- w 68 48)) 24)))

(define placeholder "Search…   >app|roam filters   > actions   ? web search")
(define text-size 18)
(define (pill-colour)
  (hex-linear (mix-hex "ead9b5" (scheme-hex "primaryContainer" "514329") 0.15)))

;; QUERY is the whole text; SHOWN the visible line; POINTS its (INDEX . X).
(define (search-nodes width height query shown points cursor selection glyph copy)
  (apply
   (lambda (x y w h tx ty tw th)
     (let ((x-of (lambda (index)
                   (let ((point (assv index points)))
                     (and point (cdr point)))))
           (search (glyph "search"))
           (close (glyph "close")))
       (append
        (list (rect-node "search-box" x y w h (pill-colour) #:radius (/ h 2)
                         #:border (cons 2 (hex-linear "4a3425")) #:input? #t
                         #:extra `((autofocus . #t) (clipboard_text . ,copy)))
              (rect-node "search-icon-disc" (+ x 12) (+ y 8) 48 48 (hex-linear "567436")
                         #:radius 24))
        (if search
            (list (text-node "search-icon" (+ x 22) (+ y 18) 30 30 search 29
                             (hex-linear "f3e7c9") #:overflow "clip" #:family "Burl Icons"))
            '())
        (let ((from (and selection (x-of (car selection))))
              (to (and selection (x-of (cdr selection)))))
          (if (and from to)
              (list (rect-node "search-selection" (min from to) ty (max 1 (abs (- to from))) th
                               (hex-linear "567436" 0.35)))
              '()))
        (list (if (string-null? query)
                  (text-node "search-text" (+ tx 2) (+ ty 3) tw 20 placeholder 14
                             (hex-linear "4a3425" 0.8))
                  (text-node "search-text" tx ty tw th shown text-size (hex-linear "2f2117")
                             #:overflow "clip" #:family "DejaVu Sans"))
              (rect-node "search-caret" (or (x-of cursor) tx) ty 2 th (hex-linear "2f2117")))
        (if (or (string-null? query) (not close))
            '()
            (list (rect-node "search-clear" (- (+ x w) 44) (+ y 16) 32 32 (vector 0 0 0 0)
                             #:radius 16 #:input? #t)
                  (text-node "search-clear-icon" (- (+ x w) 40) (+ y 20) 26 26 close 22
                             (hex-linear "4a3425") #:overflow "clip" #:family "Burl Icons"))))))
   (search-geometry width height)))

(define (caption-nodes width height caption)
  (if (not caption)
      '()
      (apply
       (lambda (x y w . _)
         (list (rect-node "caption" x (- y 42) w 34 (hex-linear "4a3425") #:radius 12
                          #:input? #t)
               (centred-text "caption-text" (/ width 2) (- y 33) (- w 24) caption 14
                             (hex-linear "f3e7c9") (cons width height))))
       (search-geometry width height))))

(define (status-nodes width height status)
  (if (or (not status) (string-null? status))
      '()
      (apply
       (lambda (x y w h . _)
         (list (centred-text "file-status" (/ width 2) (+ y h 8) w status 12
                             (hex-linear "f3e7c9") (cons width height))))
       (search-geometry width height))))

(define (confirm-nodes width height title)
  (let* ((w (min 420 (- width 32)))
         (x (/ (- width w) 2))
         (y (- (/ height 2) 73))
         (ink (ui 'text)))
    (list (rect-node "confirm-shade" 0 0 width height (ui 'scrim 0.6)
                     #:extra '((input . "block")))
          (rect-node "confirm-card" x y w 146 (ui 'surface-raised) #:radius 16
                     #:border (cons 2 (hex-linear "4a3425")))
          (text-node "confirm-title" (+ x 24) (+ y 22) (- w 48) 28 title 18 ink)
          (text-node "confirm-detail" (+ x 24) (+ y 54) (- w 48) 24
                     "This action cannot be undone." 13 (ui 'text-muted))
          (rect-node "confirm-yes" (+ x 24) (+ y 94) 150 36 (ui 'primary-soft)
                     #:radius 18 #:input? #t)
          (text-node "confirm-yes-label" (+ x 48) (+ y 102) 120 22 "Confirm" 14 ink)
          (rect-node "confirm-no" (+ x 190) (+ y 94) 126 36 (ui 'surface)
                     #:radius 18 #:input? #t)
          (text-node "confirm-no-label" (+ x 224) (+ y 102) 80 22 "Cancel" 14 ink))))
