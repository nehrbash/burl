(define-module (burl drawers)
  #:use-module (hearth ui)
  #:use-module (hearth config)
  #:use-module (hearth theme)
  #:use-module (burl edges)
  #:use-module (burl hypr-ipc)
  #:use-module (burl panel-kit)
  #:use-module (json)
  #:use-module (ice-9 match)
  #:use-module (srfi srfi-1)
  #:export (frame-nodes sprout-nodes drawers-nodes drawers-anchor drawer-panel
            drawers-perform fullscreen-on? load-shell-config input-event parse-arguments
            drawers-data status-inside? panel-lock-free? replace-step drawers-main))

;; The rounded border around one output and its edge drawers. Run on a
;; full-output overlay that takes input only over the edge zones:
;;   hearth run DIR/scheme/burl/drawers.scm --surface overlay --channel drawers
;;     --monitor OUT --config DIR -- OUT [BAR-EDGE BAR-THICKNESS]
;; A layer surface started with `-- exclude` draws nothing and only reserves
;; its edge, so tiled windows stay inside the border.

(define channel "drawers")
(define ping-interval-ms 250)
(define fullscreen-interval-ms 500)
(define pointer-interval-ms 100)
(define replace-limit-ms 1500)
(define shadow-rings '((1.5 . 0.20) (4.5 . 0.13) (7.5 . 0.08) (10.5 . 0.045) (13.5 . 0.02)))
(define kappa 0.5523)
(define sprout-rings 14)

(define (f x) (exact->inexact x))
(define (box x y w h) (vector (f x) (f y) (f w) (f h)))
(define (field object key) (and (pair? object) (let ((e (assoc key object))) (and e (cdr e)))))
(define (alpha color a) (vector (vector-ref color 0) (vector-ref color 1) (vector-ref color 2) a))

(define (log-line fmt . args)
  (apply format (current-error-port) (string-append "drawers: " fmt "\n") args))

;;; Frame

(define (strip key x y w h color)
  (and (> w 0) (> h 0)
       `((key . ,key) (kind . "rect") (bounds . ,(box x y w h)) (color . ,color))))

;; The wedge between a square corner at (X, Y) and its quarter circle, which
;; extends SX, SY (each 1 or -1) into the opening.
(define (corner key x y sx sy radius color)
  (let* ((r (f radius))
         (at-x (lambda (v) (if (> sx 0) v (- r v))))
         (at-y (lambda (v) (if (> sy 0) v (- r v))))
         (k (* r (- 1 kappa))))
    `((key . ,key) (kind . "path") (color . ,color)
      (bounds . ,(box (if (> sx 0) x (- x r)) (if (> sy 0) y (- y r)) r r))
      (path . ((fill . #t)
               (commands . ,(vector (vector "M" (at-x 0.0) (at-y 0.0))
                                    (vector "L" (at-x r) (at-y 0.0))
                                    (vector "C" (at-x k) (at-y 0.0) (at-x 0.0) (at-y k)
                                            (at-x 0.0) (at-y r))
                                    (vector "Z"))))))))

(define (rounded-commands w h r)
  (let ((w (f w)) (h (f h)) (r (f r)) (k (* (f r) (- 1 kappa))))
    (vector (vector "M" r 0.0) (vector "L" (- w r) 0.0)
            (vector "C" (- w k) 0.0 w k w r) (vector "L" w (- h r))
            (vector "C" w (- h k) (- w k) h (- w r) h) (vector "L" r h)
            (vector "C" k h 0.0 (- h k) 0.0 (- h r)) (vector "L" 0.0 r)
            (vector "C" 0.0 k k 0.0 r 0.0) (vector "Z"))))

;; The bar draws its own edge, so the strips and corners start beside it.
(define (frame-nodes config width height)
  (match (edges-insets config)
    ((left top right bottom)
     (let* ((color (theme-color 'surface))
            (bar (edges-ref config 'bar-edge))
            (size (edges-ref config 'bar-thickness))
            (ox (if (equal? bar "left") size 0))
            (oy (if (equal? bar "top") size 0))
            (ow (- width ox (if (equal? bar "right") size 0)))
            (oh (- height oy (if (equal? bar "bottom") size 0)))
            (ix left) (iy top)
            (iw (max 0 (- width left right))) (ih (max 0 (- height top bottom)))
            (radius (min (edges-ref config 'rounding) (/ iw 2) (/ ih 2))))
       (filter
        identity
        (append
         (map (match-lambda
                ((inset . opacity)
                 (let ((w (- iw (* 2 inset))) (h (- ih (* 2 inset))))
                   (and (> w 0) (> h 0)
                        `((key . ,(format #f "frame-shadow-~a" (inexact->exact (floor inset))))
                          (kind . "path") (color . ,(vector 0.0 0.0 0.0 opacity))
                          (bounds . ,(box (+ ix inset) (+ iy inset) w h))
                          (path . ((commands . ,(rounded-commands w h (max 0 (- radius inset))))
                                   (fill . #f) (stroke . ((width . 3))))))))))
              shadow-rings)
         (list
          (and (not (equal? bar "top")) (strip "frame-top" ox oy ow (- iy oy) color))
          (and (not (equal? bar "bottom"))
               (strip "frame-bottom" ox (+ iy ih) ow (- (+ oy oh) iy ih) color))
          (and (not (equal? bar "left")) (strip "frame-left" ox iy (- ix ox) ih color))
          (and (not (equal? bar "right"))
               (strip "frame-right" (+ ix iw) iy (- (+ ox ow) ix iw) ih color)))
         (if (> radius 0)
             (list (corner "frame-corner-tl" ix iy 1 1 radius color)
                   (corner "frame-corner-tr" (+ ix iw) iy -1 1 radius color)
                   (corner "frame-corner-bl" ix (+ iy ih) 1 -1 radius color)
                   (corner "frame-corner-br" (+ ix iw) (+ iy ih) -1 -1 radius color))
             '())))))))

;;; The dormant sprout

(define (circle-commands radius)
  (rounded-commands (* 2 radius) (* 2 radius) radius))

;; A soft bloom at the bottom edge that brightens as the pointer nears the seed.
(define (sprout-nodes config width height over)
  (let ((core (find (lambda (z) (equal? (car z) "edge-sprout-core"))
                    (edges-zones config width height))))
    (if (not core)
        '()
        (match core
          ((_ x _ w _)
           (let* ((cx (+ x (/ w 2)))
                  (cy (- height (cadddr (edges-insets config))))
                  (trunk (/ w 3.2))
                  (glow (cond ((equal? over "edge-sprout-core") 1.0)
                              ((equal? over "edge-sprout-halo") 0.4)
                              (else 0.0)))
                  (tone (theme-color 'primary)))
             ;; Many faint discs stand in for a radial gradient.
             (map (lambda (index)
                    (let ((r (* 4 trunk (- 1 (/ index (+ sprout-rings 1))))))
                      `((key . ,(format #f "sprout-~a" index)) (kind . "path")
                        (bounds . ,(box (- cx r) (- cy r) (* 2 r) (* 2 r)))
                        (color . ,(alpha tone (* glow 0.028)))
                        (transition_ms . 200)
                        (path . ((commands . ,(circle-commands r)) (fill . #t))))))
                  (iota sprout-rings))))))))

(define (zone-node zone)
  (match zone
    ((name x y w h)
     `((key . ,name) (kind . "rect") (bounds . ,(box x y w h)) (color . #(0.0 0.0 0.0 0.0))
       (order . 2) (input . #t)))))

;; Under a fullscreen window nothing is drawn or takes input; the one blank
;; node keeps the scene non-empty.
(define (drawers-nodes config width height over fullscreen?)
  (list->vector
   (if fullscreen?
       `(((key . "frame-off") (kind . "group") (bounds . ,(box 0 0 0 0))))
       (append (frame-nodes config width height)
               (sprout-nodes config width height over)
               (map zone-node (edges-zones config width height))))))

;; A press on an edge zone must not move the keyboard here: Escape would then
;; end the whole controller.
(define (drawers-data) '((input_region . "nodes") (keyboard . "none")))

;;; Drawers

(define (drawer-panel drawer)
  (assq-ref '((sidebar . "sidebar") (utilities . "utilities") (dashboard . "dashboard")) drawer))

;; The `--anchor` values placing DRAWER's popout on a WIDTH by HEIGHT output.
(define (drawers-anchor config monitor drawer width height)
  (match (edges-insets config)
    ((left top right bottom)
     (let ((at (lambda (edge x y)
                 (cons* monitor edge (map (lambda (v) (number->string (f v))) (list x y 0 0))))))
       (case drawer
         ((sidebar) (at "right" width 0))
         ((utilities) (at "bottom" (- width right) (- height bottom)))
         ((dashboard)
          (if (edges-ref config 'dashboard-living)
              (at "bottom" (/ (+ left (- width right)) 2) (- height bottom))
              (at "top" (/ (+ left (- width right)) 2) top))))))))

;; Carries out ACTIONS against CHILD, the open panel's process or #f.
;; LAUNCH! takes DRAWER and HOVER? and returns a process or #f; KILL! ends one.
;; Returns the new child and whether a launch failed.
(define (drawers-perform actions child launch! kill!)
  (let loop ((actions actions) (child child) (failed? #f))
    (match actions
      (() (values child failed?))
      ((('open drawer hover?) . rest)
       (let ((next (launch! drawer hover?)))
         (loop rest (or next child) (or failed? (not next)))))
      ((('close) . rest)
       (when child (kill! child))
       (loop rest child failed?)))))

;; MONITORS and WORKSPACES are the compositor's JSON vectors.
(define (fullscreen-on? monitor monitors workspaces)
  (let* ((items (lambda (v) (if (vector? v) (vector->list v) '())))
         (me (find (lambda (m) (equal? monitor (field m "name"))) (items monitors)))
         (special (field (field me "specialWorkspace") "id"))
         (id (if (and (integer? special) (not (zero? special)))
                 special
                 (field (field me "activeWorkspace") "id"))))
    (and id
         (any (lambda (w) (and (equal? id (field w "id")) (eq? #t (field w "hasfullscreen"))))
              (items workspaces)))))

(define (load-shell-config path)
  (or (and path (file-exists? path)
           (catch #t
             (lambda () (call-with-input-file path json->scm))
             (lambda (key . args) (log-line "cannot read ~a: ~a" path key) #f)))
      '()))

;; The edge event for a renderer input message, or #f.
(define (input-event message)
  (let ((key (field message "key")) (x (field message "x")) (y (field message "y")))
    (match (field message "event")
      ("hover_enter" `(enter ,key))
      ("hover_leave" `(leave ,key))
      ("press" (and (real? x) (real? y) `(press ,key ,x ,y)))
      ("drag" (and (real? x) (real? y) `(drag ,x ,y)))
      ((or "release" "cancel") '(release))
      (_ #f))))

;;; Runtime

(define (parse-arguments args)
  (let loop ((args args) (socket #f) (bin #f) (config #f))
    (match args
      (("--ui-socket" value . rest) (loop rest value bin config))
      (("--bin" value . rest) (loop rest socket value config))
      (("--config" value . rest) (loop rest socket bin value))
      (("--control" _ . rest) (loop rest socket bin config))
      (("--" "exclude") (list socket bin config 'exclude))
      (("--" monitor) (list socket bin config 'drawers monitor "left" 60))
      (("--" monitor (and edge (or "left" "right" "top" "bottom")) thickness)
       (let ((size (string->number thickness)))
         (unless (and size (exact-integer? size) (< 0 size 4097))
           (error "Invalid bar thickness" thickness))
         (list socket bin config 'drawers monitor edge size)))
      (_ (error "Usage: drawers.scm --ui-socket S --bin DIR --config DIR -- MONITOR [BAR-EDGE BAR-THICKNESS] | exclude"
                args)))))

(define (run-exclusion socket)
  (let ((connection (make-ui-client socket channel
                                    (vector '((key . "exclusion") (kind . "group")))
                                    '())))
    (ui-connect! connection)
    (let loop ((pinged 0))
      (let drain () (when (ui-receive connection #:timeout 0) (drain)))
      (let ((now (panel-monotonic-ms)))
        (when (>= (- now pinged) ping-interval-ms) (ui-send! connection '((type . "ping"))))
        (select (list (ui-port connection)) '() '() 0 (* 1000 ping-interval-ms))
        (loop (if (>= (- now pinged) ping-interval-ms) now pinged))))))

;; A panel unmapped for a capture reports no pointer but is still in use.
(define (status-inside? reply)
  (let ((status (and reply (false-if-exception (json-string->scm reply)))))
    (or (eq? #t (field status "pointer"))
        (eq? #t (field status "suspended")))))

(define (panel-file name)
  (string-append (or (getenv "XDG_RUNTIME_DIR") "") "/hearth/panel/" name))

(define (panel-request command)
  (hypr-request (string-append "{\"command\":\"" command "\"}\n")
                #:path (panel-file "control.sock") #:timeout-ms 100 #:line? #t))

(define (pointer-in-popout?) (status-inside? (panel-request "status")))

;; `hearth panel` holds this lock for as long as its panel is up.
(define* (panel-lock-free? #:optional (path (panel-file "lock")))
  (or (not (file-exists? path))
      (catch 'system-error
        (lambda ()
          (call-with-input-file path
            (lambda (port)
              (flock port (logior LOCK_EX LOCK_NB))
              (flock port LOCK_UN)
              #t)))
        (lambda _ #f))))

;; What to do about a panel waiting for the previous one to leave.
(define (replace-step free? now deadline)
  (cond (free? 'launch) ((< now deadline) 'wait) (else 'give-up)))

(define (run-drawers socket bin root monitor config)
  (let ((state (make-edges)) (child #f) (connection #f) (retry-at 0)
        (width 1920) (height 1080) (keys '()) (dirty? #t)
        (fullscreen? #f) (polled-at 0) (inside? #f) (pointed-at 0)
        (waiting #f))             ; (DRAWER . DEADLINE) while the child is `waiting`
    (define (now) (panel-monotonic-ms))
    (define (scene) (drawers-nodes config width height (edges-over state) fullscreen?))
    (define (start! drawer hover?)
      (catch #t
        (lambda ()
          (spawn (string-append bin "/hearth")
                 `("hearth" "panel" ,(drawer-panel drawer)
                   "--anchor" ,@(drawers-anchor config monitor drawer width height)
                   ,@(if hover? '("--hover") '()) "--config" ,root)
                 #:input (open-input-file "/dev/null")))
        (lambda (key . args) (log-line "cannot open ~a: ~a ~s" drawer key args) #f)))
    ;; `hearth panel` only dismisses a panel that is already up, so that one
    ;; has to be gone before the new one starts.
    (define (launch! drawer hover?)
      (if (or hover? (panel-lock-free?))
          (start! drawer hover?)
          (begin
            (panel-request "hide")
            (set! waiting (cons drawer (+ (now) replace-limit-ms)))
            'waiting)))
    (define (kill! pid)
      (if (eq? pid 'waiting)
          (set! waiting #f)
          (false-if-exception (kill pid SIGTERM))))
    (define (event! event)
      (let ((over (edges-over state)))
        (call-with-values (lambda () (edges-event config state event (now)))
          (lambda (next actions)
            (set! state next)
            (unless (equal? over (edges-over state)) (set! dirty? #t))
            (call-with-values (lambda () (drawers-perform actions child launch! kill!))
              (lambda (process failed?)
                (set! child process)
                (when failed? (event! '(exited)))))))))
    (define (gone!)
      (set! child #f)
      (set! inside? #f)
      (event! '(exited)))
    (define (replace!)
      (when waiting
        (case (replace-step (panel-lock-free?) (now) (cdr waiting))
          ((launch)
           (let ((pid (start! (car waiting) #f)))
             (set! waiting #f)
             (if pid (set! child pid) (gone!))))
          ((give-up)
           (log-line "the previous panel did not leave")
           (set! waiting #f)))))
    (define (reap!)
      (cond
       ((eq? child 'waiting) (unless waiting (gone!)))
       ((and child
             (catch 'system-error
               (lambda () (not (zero? (car (waitpid child WNOHANG)))))
               (lambda _ #t)))
        (gone!))))
    (define (poll-fullscreen!)
      (when (>= (- (now) polled-at) fullscreen-interval-ms)
        (set! polled-at (now))
        (let ((monitors (hypr-json "monitors")) (workspaces (hypr-json "workspaces")))
          (when (and monitors workspaces)
            (let ((next (fullscreen-on? monitor monitors workspaces)))
              (unless (eq? next fullscreen?)
                (set! fullscreen? next)
                (set! dirty? #t)
                (when next (event! '(reset)))))))))
    (define (handle! message)
      (match (field message "type")
        ("viewport"
         (let ((w (field message "width")) (h (field message "height")))
           (when (and (real? w) (real? h) (> w 0) (> h 0))
             (set! width w) (set! height h) (set! dirty? #t))))
        ;; Pointer events count even when a newer scene is already in flight.
        ("input"
         (when (and (equal? (field message "channel") channel)
                    (equal? (field message "epoch") (ui-epoch connection)))
           (let ((event (input-event message)))
             (when event (event! event)))))
        ("ack"
         (when (equal? (field message "status") "rejected")
           (log-line "scene rejected: ~a" (field message "reason"))))
        (_ #f)))
    (define (keys-of nodes) (map (lambda (n) (assq-ref n 'key)) (vector->list nodes)))
    (define (pump!)
      (catch #t
        (lambda ()
          (when (and (not connection) (>= (now) retry-at))
            (let ((nodes (scene)))
              (set! connection (make-ui-client socket channel nodes (drawers-data)))
              (ui-connect! connection)
              (set! keys (keys-of nodes))
              (set! dirty? #f)))
          (when connection
            (let drain ()
              (let ((message (ui-receive connection #:timeout 0)))
                (when message (handle! message) (drain))))
            (when (and dirty? (= (ui-applied-seq connection) (ui-seq connection)))
              (let* ((nodes (scene)) (next (keys-of nodes)))
                (ui-patch! connection nodes
                           (list->vector (lset-difference equal? keys next))
                           #:data (drawers-data))
                (set! keys next)
                (set! dirty? #f)))))
        (lambda (key . args)
          (when (memq key '(quit interrupt)) (apply throw key args))
          (log-line "renderer connection lost: ~a ~s" key args)
          (when connection (ui-close! connection))
          (set! connection #f)
          (set! retry-at (+ (now) 500)))))
    (dynamic-wind
      (lambda () #t)
      (lambda ()
        (let loop ()
          (poll-fullscreen!)
          (pump!)
          (replace!)
          (reap!)
          (when (and child (edges-open state) (cdr (edges-open state))
                     (>= (- (now) pointed-at) pointer-interval-ms))
            (set! pointed-at (now))
            (set! inside? (pointer-in-popout?)))
          (event! `(tick ,inside?))
          (select (if (and connection (ui-port connection)) (list (ui-port connection)) '())
                  '() '() 0 30000)
          (loop)))
      ;; Nothing else would close a popout that only follows the pointer.
      (lambda ()
        (when (and child (edges-open state) (cdr (edges-open state))) (kill! child))))))

(define (drawers-main args)
  (setvbuf (current-error-port) 'line)
  (sigaction SIGPIPE SIG_IGN)
  (sigaction SIGTERM (lambda (_) (throw 'quit 0)))
  (sigaction SIGINT (lambda (_) (throw 'quit 0)))
  (match (parse-arguments args)
    ((socket _ _ 'exclude)
     (catch 'quit (lambda () (run-exclusion socket)) (lambda _ #f)))
    ((socket bin root 'drawers monitor edge thickness)
     (let ((root (canonicalize-path root))
           (shell (or (getenv "BURL_SHELL_JSON")
                      (string-append (or (getenv "XDG_CONFIG_HOME")
                                         (string-append (getenv "HOME") "/.config"))
                                     "/burl/shell.json"))))
       (config-load! root)
       (setenv "HEARTH_BIN" bin)
       (catch 'quit
         (lambda ()
           (run-drawers socket bin root monitor
                        (edges-config (load-shell-config shell)
                                      #:bar-edge edge #:bar-thickness thickness)))
         (lambda _ #f))))))

(when (string-suffix? "scheme/burl/drawers.scm" (car (command-line)))
  (drawers-main (cdr (command-line))))
