;; One world with two rooms: the launcher's sky above the dashboard's tree.  Either
;; panel starts in its own room; the camera pans to the other, which is built on the
;; first visit.
(define-module (burl launcher world)
  #:use-module ((burl list-motion) #:select ((faded . fade)))
  #:use-module ((burl launcher palette) #:select (veil))
  #:use-module (burl motion)
  #:use-module (burl panel-kit)
  #:use-module (burl tokens)
  #:use-module (burl tree)
  #:use-module (hearth panel-host)
  #:use-module (ice-9 match)
  #:use-module (ice-9 threads)
  #:use-module (srfi srfi-1)
  #:use-module (srfi srfi-13)
  #:export (make-world world-go! world-room world-at world-moving? close-pan-ms pan-curve
            panel-nodes panel-data panel-message! panel-activate! panel-worker-specs
            panel-input! panel-start! panel-tick! panel-closed? panel-viewport!
            panel-input-stale? panel-capabilities! panel-leave!))

;; The launcher's own way up as it opens, and a flight from one room to the other.
(define open-ms 520)
(define flight-ms 950)
;; The launcher opens with the camera already among the boughs, and closes as it sinks back
;; towards them; its fade outlasts the panel, and the camera moves on through it.
(define opens-from 0.42)
(define closes-at 0.78)
(define close-pan-ms 480)
(define closing-fade-ms 130)
(define night-ms 420)
(define pan-heights 1.12)
;; The search bar and its lists show once this much of the climb is over.
(define (arrival-ms w) (* (if (get w 'opening?) 0.45 0.66) (get w 'ms)))
(define chrome-ms 250)
;; The opening pan waits for the output's real size and what the renderer can do, but not
;; for ever.
(define viewport-settle-ms 30)
(define viewport-patience-ms 250)

(define (get w key) (hashq-ref w key))
(define (put! w key value) (hashq-set! w key value))

(define (with node key value) (acons key value (alist-delete key node)))

;;; Rooms

;; A room is an alist of hooks, loaded late because the panels import this module.
(define (room-hooks id)
  (if (eq? id 'sky)
      (module-ref (resolve-interface '(burl panels launcher)) 'sky-room)
      (module-ref (resolve-interface '(burl panels dashboard)) 'tree-room)))

(define (hook w id name)
  (assq-ref (assq-ref (get w 'hooks) id) name))

(define (world-room w id) (assq-ref (get w 'models) id))

;; Calls room ID's hook NAME, or answers #f without the room or the hook.
(define (call w id name . arguments)
  (let ((model (world-room w id)) (proc (hook w id name)))
    (and model proc (apply proc model arguments))))

(define (add-room! w id hooks model)
  (put! w 'hooks (acons id hooks (or (get w 'hooks) '())))
  (put! w 'models (acons id model (or (get w 'models) '()))))

(define (level id) (if (eq? id 'sky) 1.0 0.0))

(define* (make-world home model #:key (hooks (room-hooks home)) (guest-hooks room-hooks)
                     (spawn start-worker))
  (let ((w (make-hash-table)))
    (for-each (match-lambda ((key . value) (put! w key value)))
              `((home . ,home) (at . ,home) (from . 0.0) (since . #f) (now . 0) (born . #f)
                (ms . ,open-ms) (easing . "in_out_cubic") (shut . #f) (shut-since . 0)
                ;; The graph's own reveal outlasts the opening pan.
                (opening? . ,(eq? home 'sky))
                (width . 1280) (height . 720) (viewport-at . #f) (capabilities . #f)
                (layers . ,(make-hash-table)) (wake . #f) (hover . #f) (parked . ())
                (spec . #f) (late? . #f) (guest-hooks . ,guest-hooks) (spawn . ,spawn)
                (guest . #f) (guest-pending? . #f) (workers . ()) (guest-send . #f)
                (home-send . #f)))
    (add-room! w home hooks model)
    w))

(define (world-at w) (get w 'at))
(define (visible? w id) (or (eq? id (get w 'at)) (not (resting? w))))

(define (ensure-room! w id)
  (unless (world-room w id)
    (let* ((hooks ((get w 'guest-hooks) id))
           (model ((assq-ref hooks 'make))))
      (add-room! w id hooks model)
      (call w id 'viewport (get w 'width) (get w 'height))
      (when (get w 'capabilities) (call w id 'capabilities (get w 'capabilities)))
      (call w id 'arrive (get w 'now))
      (put! w 'guest id)
      (put! w 'guest-pending? #t))))

;; The host starts and reads the home room's workers; the guest's are run here.
(define (start-guest! w)
  (put! w 'guest-pending? #f)
  (let* ((id (get w 'guest))
         (specs (map (lambda (spec)
                       (worker-with-config spec (panel-bin-directory) (burl-root)))
                     (or (call w id 'specs) '())))
         (name-of (lambda (spec) (assq-ref spec 'name)))
         (services (list (cons 'results (vector '())) (cons 'jobs (vector '()))
                         (cons 'closing (vector #f)) (cons 'busy (vector #f))
                         (cons 'result-lock (make-mutex))))
         (send! (make-backend-send (lambda () (get w 'workers))
                                   (map (lambda (spec) (cons (name-of spec) spec)) specs))))
    (put! w 'guest-send send!)
    (put! w 'workers services)
    (for-each
     (lambda (spec)
       (unless (assq-ref spec 'oneshot)
         (catch #t
           (lambda ()
             (put! w 'workers
                   (acons (name-of spec) ((get w 'spawn) spec) (get w 'workers))))
           (lambda (key . arguments)
             (format (current-error-port) "room worker ~a unavailable: ~a ~s\n"
                     (name-of spec) key arguments)
             (call w id 'message (name-of spec)
                   '((type . "unavailable") (status . "unavailable")
                     (error . "Service unavailable"))
                   send!)))))
     specs)
    (call w id 'start send!)))

(define (guest-messages! w)
  (let ((id (get w 'guest)) (send! (get w 'guest-send)) (changed? #f))
    (define (deliver! name message)
      (when (guarded (string-append "message from " name)
                     (lambda () (call w id 'message name message send!)))
        (set! changed? #t)))
    (for-each
     (match-lambda
       ((name . (? worker? worker))
        (if (worker-alive? worker)
            (for-each (lambda (message) (deliver! name message))
                      (catch #t
                        (lambda () (read-worker! worker))
                        (lambda _ (stop-guest-worker! worker) '())))
            (unless (worker-failure-reported? worker)
              (stop-guest-worker! worker)
              (deliver! name `((type . "unavailable") (status . "unavailable")
                               (error . ,(format #f "~a worker stopped" name)))))))
       (_ #f))
     (get w 'workers))
    (let ((queue (assq-ref (get w 'workers) 'results))
          (lock (assq-ref (get w 'workers) 'result-lock)))
      (when (and queue (pair? (vector-ref queue 0)))
        (for-each (match-lambda ((name message) (deliver! name message)))
                  (with-mutex lock
                    (let ((replies (vector-ref queue 0)))
                      (vector-set! queue 0 '())
                      replies)))))
    changed?))

(define (stop-guest-worker! worker)
  (set-worker-failure-reported! worker #t)
  (close-worker! worker))

(define (guarded what thunk)
  (catch #t thunk
    (lambda (key . arguments)
      (format (current-error-port) "world ~a failed: ~a ~s\n" what key arguments)
      #f)))

(define (send-for w id)
  (if (eq? id (get w 'home))
      (get w 'home-send)
      (or (get w 'guest-send) (lambda _ #f))))

;;; Camera: 0 at the tree, 1 in the sky

;; Progress of the renderer's EASING at T.  "in_out_cubic" stands for its
;; default offset easing, a smoothstep.
(define (pan-curve easing t)
  (let ((t (clamp t 0 1)))
    (cond ((equal? easing "out_cubic") (- 1 (expt (- 1 t) 3)))
          ((equal? easing "in_cubic") (* t t t))
          (else (* t t (- 3 (* 2 t)))))))

;; A renderer that cannot ease offsets otherwise keeps every layer on its default,
;; so that the sky and the tree stay together.
(define (eased? w)
  (and (member "transition_easing" (or (get w 'capabilities) '())) #t))
(define (easing-for w wanted) (if (eased? w) wanted "in_out_cubic"))

(define (animated?) (and (not (motion-paused?)) (ambience? 'grow)))

(define (elapsed w) (- (get w 'now) (get w 'since)))
(define (waiting? w)
  (and (not (get w 'shut)) (not (get w 'since))
       (not (= (get w 'from) (level (get w 'at))))))
(define (resting? w)
  (and (not (get w 'shut)) (not (get w 'since)) (not (waiting? w))))
(define (world-moving? w) (not (resting? w)))

(define (ratio w since)
  (let ((ms (get w 'ms)))
    (if (zero? ms) 1 (/ (- (get w 'now) since) ms))))

;; Where a closing camera is bound: never up again.
(define (shut-level w)
  (if (world-shaders? w) (min closes-at (get w 'shut)) 0.0))

(define (camera w)
  (let ((to (level (get w 'at))) (from (get w 'from)))
    (cond ((get w 'shut)
           => (lambda (start)
                (+ start (* (- (shut-level w) start)
                            (pan-curve (get w 'easing) (ratio w (get w 'shut-since)))))))
          ((get w 'since)
           (+ from (* (- to from) (pan-curve (get w 'easing) (ratio w (get w 'since))))))
          (else from))))

(define (wake-at! w time)
  (put! w 'wake (if (get w 'wake) (min (get w 'wake) time) time)))

(define (aim! w from to ms easing)
  (put! w 'ms ms)
  (put! w 'easing easing)
  (put! w 'spec `((from . ,(exact->inexact from)) (to . ,to)
                  (ms . ,ms) (easing . ,easing))))

(define (start-pan! w)
  (put! w 'since (get w 'now))
  (when (and (get w 'opening?) (world-shaders? w) (animated?))
    (put! w 'from (max opens-from (get w 'from))))
  (let ((opening? (get w 'opening?)))
    (aim! w (get w 'from) (level (get w 'at))
          (cond ((not (animated?)) 0) (opening? open-ms) (else flight-ms))
          (easing-for w (if opening? "out_cubic" "in_out_cubic"))))
  (wake-at! w (+ (get w 'now) (arrival-ms w))))

;; A launcher closing from the sky sinks back as it fades, and returns if
;; the action it was closing for fails.  #t when that changed the camera.
(define (shut-sync! w)
  (let ((closing? (and (eq? (get w 'at) 'sky) (call w 'sky 'closing?))))
    (cond ((and closing? (not (get w 'shut)))
           (let ((from (camera w)))
             (put! w 'shut from)
             (put! w 'shut-since (get w 'now))
             (put! w 'since #f)
             (put! w 'from from)
             (put! w 'opening? #f)
             (aim! w from (shut-level w) (if (animated?) close-pan-ms 0)
                   (easing-for w "in_out_cubic"))
             (wake-at! w (+ (get w 'now) 1))
             #t))
          ((and (not closing?) (get w 'shut))
           (put! w 'from (camera w))
           (put! w 'shut #f)
           (start-pan! w)
           #t)
          (else #f))))

(define (world-go! w id)
  (and (not (eq? id (get w 'at)))
       (not (call w (get w 'at) 'closing?))
       (let ((from (camera w)))
         (ensure-room! w id)
         (if (eq? id 'sky)
             (call w 'tree 'lift (get w 'now))
             (call w 'tree 'arrive (get w 'now)))
         (put! w 'from from)
         (put! w 'at id)
         (put! w 'hover #f)
         (put! w 'opening? #f)
         (start-pan! w)
         ;; A resting panel ticks seldom, so `now' may be long past.
         (put! w 'late? #t)
         #t)))

(define (other id) (if (eq? id 'sky) 'tree 'sky))

(define (settle! w)
  (put! w 'since #f)
  (put! w 'from (level (get w 'at)))
  (when (eq? (get w 'at) 'tree)
    ;; The graph stays out of sight so that its nodes keep their places.
    (put! w 'parked
          (filter (lambda (node) (member (assq-ref node 'key) '("gm" "graph")))
                  (room-scene w 'sky)))
    (hash-clear! (get w 'layers)))
  (call w (other (get w 'at)) 'leave)
  (when (eq? (get w 'at) 'tree) (call w 'tree 'land (get w 'now))))

(define (camera-tick! w)
  (cond
    ((and (get w 'since) (>= (elapsed w) (+ (get w 'ms) 40))) (settle! w) #t)
    ((and (waiting? w)
          (if (and (get w 'viewport-at) (get w 'capabilities))
              (>= (- (get w 'now) (get w 'viewport-at)) viewport-settle-ms)
              (>= (- (get w 'now) (get w 'born)) viewport-patience-ms)))
     (start-pan! w)
     #t)
    (else #f)))

;;; Scene

(define (room-scene w id)
  (let ((nodes (call w id 'nodes)))
    (if nodes (vector->list nodes) '())))

(define (quiet node)
  (remove (lambda (entry)
            (memq (car entry) '(input input_role autofocus capture_keys clipboard_text)))
          node))

;; While the camera moves only the initial focus of the room it is bound for takes input.
(define (hushed nodes arriving?)
  (map (lambda (node) (if (and arriving? (assq-ref node 'autofocus)) node (quiet node))) nodes))

(define (adopt nodes parent)
  (map (lambda (node) (if (assq-ref node 'parent) node (with node 'parent parent))) nodes))

(define (raise nodes by)
  (map (lambda (node)
         (if (assq-ref node 'parent) node
             (with node 'order (+ by (or (assq-ref node 'order) 0)))))
       nodes))

;; Where the rooms are being sent.
(define (shown w)
  (cond ((get w 'shut) (shut-level w))
        ((waiting? w) (get w 'from))
        (else (level (get w 'at)))))

;; Both room groups stay in every scene, so a pan always has a place to start from.  A tree
;; drawn by shaders stays where it is: they fly the camera past it.
(define (room-group w key order rest)
  (let ((y (if (and (equal? key "room-tree") (world-shaders? w))
               0
               (* pan-heights (get w 'height) (- (shown w) rest))))
        (moving? (and (or (get w 'since) (get w 'shut))
                      (not (and (equal? key "room-tree") (world-shaders? w))))))
    `((key . ,key) (kind . "group") (order . ,order) (offset . ,(vector 0 y))
      (transitions . ((offset . ,(if moving? (get w 'ms) 0))
                      ,@(if (and moving? (eased? w))
                            `((easing . ,(get w 'easing)))
                            '()))))))

(define (sky-layer key)
  (let ((starts? (lambda (prefix) (string-prefix? prefix key))))
    (cond ((equal? key "sky") 'backdrop)
          ((equal? key "gm") 'model)
          ((or (equal? key "graph") (starts? "preview")) 'world)
          ((or (starts? "twig-") (starts? "grid-")) 'grid)
          ((or (starts? "sheet") (starts? "action-")) 'sheet)
          ((starts? "caption") 'caption)
          ((starts? "confirm-") 'confirm)
          (else 'search))))

(define (chrome-shown? w)
  (and (eq? (get w 'at) 'sky)
       (not (call w 'sky 'closing?))
       (or (resting? w)
           (and (get w 'since) (>= (elapsed w) (arrival-ms w))))))

;; NODES of one layer of the sky, fading in when they appear and out when they go.
;; A new node starts clear and is coloured by the next scene.
(define (layer-nodes w name nodes)
  (let* ((layers (get w 'layers)) (now (get w 'now)) (known (hashq-ref layers name))
         (show? (chrome-shown? w))
         (chrome-ms (if (animated?) chrome-ms 0)))
    (match known
      (#f
       (if (null? nodes)
           '()
           (begin
             (hashq-set! layers name (vector nodes #f #f))
             (wake-at! w (+ now 1))
             (fade nodes #t chrome-ms))))
      (#(last shown-at gone-at)
       (cond
         ((pair? nodes)
          (let ((since (and show? (or shown-at now))))
            (hashq-set! layers name (vector nodes since #f))
            (cond ((not show?) (fade nodes #t chrome-ms))
                  ((<= (- now since) (+ chrome-ms 40)) (fade nodes #f chrome-ms))
                  (else nodes))))
         ((and gone-at (>= (- now gone-at) chrome-ms))
          (hashq-remove! layers name)
          '())
         (else
          (hashq-set! layers name (vector last #f (or gone-at now)))
          (wake-at! w (+ (or gone-at now) chrome-ms))
          (map quiet (fade last #t chrome-ms))))))))

;; The preview's disc also has a `graph' field, naming the graph it belongs to.
(define (graph-of node)
  (and (equal? (assq-ref node 'kind) "graph") (assq-ref node 'graph)))

(define (paned w nodes)
  (map (lambda (node)
         (let ((spec (get w 'spec))
               (clear (vector 1 1 1 (shown w))))
           (cond
             ((assq-ref node 'shader)
              => (lambda (shader)
                   ;; At rest in the sky its planets fly by the shader's own progress.
                   (if (and (resting? w) (eq? (get w 'at) 'sky))
                       node
                       (with node 'shader (with shader 'progress (camera-spec w))))))
             ((equal? (assq-ref node 'key) "sky")
              (with (with node 'color clear) 'transitions `((color . ,(get w 'ms)))))
             ((graph-of node)
              => (lambda (graph)
                   ;; The pan would bring the cut at the graph's own edge into view.
                   (let ((graph (if (resting? w)
                                    graph
                                    (with graph 'bleed (* pan-heights (get w 'height))))))
                     ;; A closing graph carries its own fade.
                     (with node 'graph
                           (if (and spec (not (get w 'shut)) (not (get w 'opening?)))
                               (with graph 'fade spec)
                               graph)))))
             (else node))))
       nodes))

(define (parked-nodes w)
  (map (lambda (node)
         (match (graph-of node)
           (#f node)
           (graph (with (quiet node) 'graph (with graph 'orbit #f)))))
       (paned w (get w 'parked))))

;; NODES, faded out once a closing world has drawn them as they were.
(define (leaving w nodes)
  (if (get w 'shut)
      (fade nodes (> (get w 'now) (get w 'shut-since)) (if (animated?) closing-fade-ms 0))
      nodes))

(define (sky-nodes w)
  (let* ((scene (room-scene w 'sky))
         (scene (if (and (resting? w) (eq? (get w 'at) 'sky))
                    scene
                    (hushed scene (eq? (get w 'at) 'sky))))
         (part (lambda (name)
                 (filter (lambda (node) (eq? name (sky-layer (assq-ref node 'key)))) scene))))
    (append
     (raise (paned w (part 'backdrop)) -9)
     (part 'model)
     (adopt (call-with-values
                (lambda ()
                  (partition (lambda (node) (string-prefix? "preview" (assq-ref node 'key)))
                             (paned w (part 'world))))
              (lambda (preview graph) (append graph (leaving w preview))))
            "room-sky")
     (append-map (lambda (name order) (raise (layer-nodes w name (part name)) order))
                 '(grid sheet caption search confirm) '(10 11 12 13 20))
     (if (and (resting? w) (eq? (get w 'at) 'sky)) (descend-band w) '()))))

(define (parchment alpha) (rgba '(243 231 201) alpha))

;; An edge of the room that leads to the other one: a glow and an arrow on hover.
(define (edge-band w key y height stops icon)
  (let ((lit (if (equal? (get w 'hover) key) 1.0 0.0)))
    (append
     (rect-node key 0 y (get w 'width) height (vector 1 1 1 lit)
                #:extra `((input . #t) (gradient . ((angle . 90) (stops . ,stops)))
                          (transitions . ((color . 180)))))
     (map (lambda (node)
            (if (assq-ref node 'text) (with node 'transitions '((color . 180))) node))
          (glyph-node (string-append key "-arrow") 0 y (get w 'width) height icon 24
                      (parchment (* 0.85 lit)))))))

(define (descend-band w)
  (let* ((height (get w 'height)) (band (min 64 (* 0.08 height))))
    (raise (edge-band w "sky-descend" (- height band) band
                      (vector (vector 0 (parchment 0)) (vector 1 (parchment (veil 0.10))))
                      "keyboard_double_arrow_down")
           14)))

(define (ascend-band w)
  (raise (edge-band w "tree-ascend" 0 (min 56 (* 0.1 (get w 'height)))
                    (vector (vector 0 (parchment (veil 0.10))) (vector 1 (parchment 0)))
                    "expand_less")
         2))

(define (world-shaders? w)
  (and (member "shader" (or (get w 'capabilities) '())) #t))

;; The camera's flight, or the tree's way out of the bar, from -1 to 0.
(define (camera-spec w)
  (or (and (eq? (get w 'at) 'tree) (resting? w) (call w 'tree 'entrance))
      (get w 'spec)
      '((from . 0.0) (to . 0.0) (ms . 1) (easing . "linear"))))

(define (filmed w node)
  (match (assq-ref node 'shader)
    (#f node)
    (shader (with node 'shader (with shader 'progress (camera-spec w))))))

;; Boughs that rush past the camera while it flies between the rooms.
(define (bough-nodes w)
  (if (and (world-shaders? w) (or (get w 'since) (get w 'shut)))
      (list (filmed w `((key . "boughs") (kind . "shader") (order . 9)
                        (bounds . ,(vector 0 0 (get w 'width) (get w 'height)))
                        (shader . ((name . "boughs.wgsl")
                                   (images . #("woodland/limb-2.png" "woodland/limb-3.png"))
                                   (fps . 0))))))
      '()))

;; The night both rooms share, whose layers sink by their distance as the camera climbs.
(define (backdrop w)
  (match (or (call w 'tree 'rect) (art-rect (get w 'width) (get w 'height)))
    ((x y width height)
     (map (lambda (node) (filmed w (with node 'order -10)))
          ((module-ref (resolve-interface '(burl panels dashboard)) 'scene-nodes)
           (world-shaders? w) (get w 'width) (get w 'height) x y width height
           (if (animated?) 12 0) #:camera? #t)))))

(define (tree-nodes w)
  (if (world-room w 'tree)
      (let* ((rest? (and (resting? w) (eq? (get w 'at) 'tree)))
             (scene (remove (lambda (node) (equal? (assq-ref node 'key) "tree-room"))
                            (room-scene w 'tree))))
        (adopt (append (if rest?
                           scene
                           (map (lambda (node)
                                  (if (member (assq-ref node 'key) '("tree-growth" "tree-owl-bird"))
                                      (filmed w node)
                                      node))
                                (hushed scene (eq? (get w 'at) 'tree))))
                       (if rest? (ascend-band w) '()))
               "room-tree"))
      ;; The launcher rises past a bare tree; its orbs come with the first visit.
      (match (art-rect (get w 'width) (get w 'height))
        ((x y width height)
         (adopt (if (world-shaders? w)
                    (list (filmed w ((module-ref (resolve-interface '(burl panels dashboard))
                                                 'bare-tree)
                                     (get w 'width) (get w 'height))))
                    (image-node "tree-tree" x y width height "woodland/tree/tree.png"))
                "room-tree")))))

;; Until the output's size is known the pictures only load, out of the frame; a tree that
;; comes out of the bar also waits to hear whether it is drawn by shaders.
(define (sized? w)
  (if (eq? (get w 'home) 'tree)
      (or (get w 'capabilities) (not (call w 'tree 'entrance)))
      (or (get w 'viewport-at) (not (waiting? w)))))

(define (offstage nodes)
  (map (lambda (node)
         (if (or (assq-ref node 'shader) (assq-ref node 'image))
             (with node 'bounds (vector -8 -8 1 1))
             node))
       nodes))

;; The launcher opens on plain night, which clears once the camera moves: until then the
;; pictures load, and the renderer has yet to say whether shaders draw the rooms.
(define (night w)
  (if (and (get w 'opening?) (not (resting? w)))
      (rect-node "night" 0 0 (get w 'width) (get w 'height)
                 (rgba '(17 18 27) (if (waiting? w) 1 0))
                 #:extra `((order . 9)
                           (transitions . ((color . ,(if (animated?) night-ms 0))))))
      '()))

(define (undecided? w)
  (and (get w 'opening?) (waiting? w) (not (get w 'capabilities))))

(define (panel-nodes w)
  (shut-sync! w)
  (let ((nodes (append
                (list (room-group w "room-sky" 1 1) (room-group w "room-tree" 2 0))
                (if (and (not (undecided? w)) (or (world-shaders? w) (visible? w 'tree)))
                    (leaving w (backdrop w))
                    '())
                (if (and (visible? w 'tree) (not (undecided? w)))
                    (leaving w (tree-nodes w))
                    '())
                (if (visible? w 'sky) (sky-nodes w) (parked-nodes w))
                (leaving w (bough-nodes w))
                (night w))))
    (list->vector (if (sized? w) nodes (offstage nodes)))))

;;; Panel hooks

(define (panel-data w) (call w (get w 'home) 'data))
(define (panel-worker-specs w) (call w (get w 'home) 'specs))

(define (panel-start! w send!)
  (put! w 'home-send send!)
  (call w (get w 'home) 'start send!))

(define (panel-message! w worker message send!)
  (put! w 'home-send send!)
  (let ((home (get w 'home)))
    (and (call w home 'message worker message send!) (visible? w home))))

(define (panel-viewport! w width height)
  (put! w 'width width)
  (put! w 'height height)
  (unless (get w 'viewport-at) (put! w 'viewport-at (get w 'now)))
  (for-each (lambda (id) (call w id 'viewport width height)) '(sky tree)))

(define (panel-capabilities! w capabilities)
  (put! w 'capabilities capabilities)
  (for-each (lambda (id) (call w id 'capabilities capabilities)) '(sky tree)))

(define (panel-activate! w key send!)
  (put! w 'home-send send!)
  (cond ((not (resting? w)) #f)
        ((member key '("tree-ascend" "tree-trunk" "tree-owl")) (world-go! w 'sky))
        ((equal? key "sky-descend") (world-go! w 'tree))
        (else (call w (get w 'at) 'activate key (send-for w (get w 'at))))))

(define (typed? event) (member event '("text" "keypress")))

(define (held-control? message)
  (let ((held (panel-field message "modifiers")))
    (equal? (if (vector? held) (vector->list held) held) '("ctrl"))))

;; Text that means something other than a shortcut of the tree starts a search.
(define (search-text? w message)
  (let ((text (panel-field message "text")))
    (and (eq? (get w 'at) 'tree) (string? text) (not (string-null? text))
         (not (string-every (char-set-union char-set:whitespace char-set:digit) text))
         (call w 'tree 'idle?))))

(define (panel-input! w message channel epoch applied sequence send!)
  (put! w 'home-send send!)
  (let ((event (panel-field message "event"))
        (key (panel-field message "key"))
        (name (panel-field message "name")))
    (define (forward!)
      (let ((at (get w 'at)))
        (call w at 'input message channel epoch applied sequence (send-for w at))))
    (cond
      ((not (panel-desktop-input? message channel)) #f)
      ((and (equal? event "keypress") (held-control? message) (equal? name "Up")
            (eq? (get w 'at) 'tree))
       (world-go! w 'sky))
      ((and (equal? event "keypress") (held-control? message) (equal? name "Down")
            (eq? (get w 'at) 'sky))
       (world-go! w 'tree))
      ((and (equal? event "text") (search-text? w message))
       (world-go! w 'sky)
       (forward!)
       #t)
      ((typed? event) (forward!))
      ((not (resting? w)) #f)
      ((member key '("tree-ascend" "sky-descend"))
       (match event
         ("hover_enter" (put! w 'hover key) #t)
         ("hover_leave" (put! w 'hover #f) #t)
         (_ #f)))
      (else (forward!)))))

(define (panel-input-stale? w message)
  (let ((event (panel-field message "event")) (key (panel-field message "key")))
    (cond ((typed? event) (call w (get w 'at) 'stale? message))
          ((not (resting? w)) #f)
          ((member key '("tree-ascend" "sky-descend")) #t)
          (else (call w (get w 'at) 'stale? message)))))

(define (panel-tick! w time)
  (put! w 'now time)
  (unless (get w 'born) (put! w 'born time))
  (when (get w 'late?)
    (put! w 'late? #f)
    (when (get w 'since)
      (put! w 'since time)
      (wake-at! w (+ time (arrival-ms w)))))
  (let ((changed? #f))
    (define (mark! value) (when value (set! changed? #t)))
    (when (and (get w 'wake) (>= time (get w 'wake)))
      (put! w 'wake #f)
      (mark! #t))
    (mark! (shut-sync! w))
    (mark! (camera-tick! w))
    (cond ((get w 'guest-pending?)
           (guarded "guest start" (lambda () (start-guest! w)))
           (mark! #t))
          ((get w 'guest) (mark! (and (guest-messages! w) (visible? w (get w 'guest))))))
    (call w 'sky 'hold (not (resting? w)))
    (for-each (lambda (id) (mark! (and (call w id 'tick time) (visible? w id))))
              '(sky tree))
    (mark! (call w 'sky 'fly time (and (resting? w) (eq? (get w 'at) 'sky))))
    changed?))

(define (panel-closed? w)
  (or (call w 'sky 'closed?) (call w 'tree 'closed?)))

(define (panel-leave! w)
  (call w (get w 'at) 'depart))
