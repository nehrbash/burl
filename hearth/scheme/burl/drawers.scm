(define-module (burl drawers)
  #:use-module (hearth ui)
  #:use-module (hearth config)
  #:use-module (hearth theme)
  #:use-module (burl edges)
  #:use-module (burl hypr-ipc)
  #:use-module ((burl osd) #:select (osd-reveal-send!))
  #:use-module (burl panel-kit)
  #:use-module (json)
  #:use-module (ice-9 match)
  #:use-module (srfi srfi-1)
  #:export (frame-node sprout-nodes drawers-nodes drawers-anchor drawer-panel
            drawers-perform fullscreen-on? bar-reserved load-shell-config input-event parse-arguments
            drawers-data status-inside? panel-lock-free? replace-step drawers-main))

;; The rounded border around one output and its edge drawers. Run on a
;; full-output overlay that takes input only over the edge zones and hosts the
;; output's panels, whose backgrounds merge into the border:
;;   hearth run DIR/scheme/burl/drawers.scm --surface overlay --host --channel drawers
;;     --monitor OUT --config DIR -- OUT [BAR-EDGE BAR-THICKNESS]
;; A layer surface started with `-- exclude` draws nothing and only reserves
;; its edge, so tiled windows stay inside the border.

(define channel "drawers")
(define ping-interval-ms 250)
(define fullscreen-interval-ms 500)
(define pointer-interval-ms 100)
(define replace-limit-ms 1500)
(define smoothing 20)
(define shadow '((color . #(0.0 0.0 0.0 0.45)) (size . 15)))

(define (f x) (exact->inexact x))
(define (box x y w h) (vector (f x) (f y) (f w) (f h)))
(define (field object key) (and (pair? object) (let ((e (assoc key object))) (and e (cdr e)))))
(define (alpha color a) (vector (vector-ref color 0) (vector-ref color 1) (vector-ref color 2) a))

(define (log-line fmt . args)
  (apply format (current-error-port) (string-append "drawers: " fmt "\n") args))

;;; Frame

;; The border and every hosted panel are one blob, so a panel grows out of the
;; edge it is attached to. The bar draws its own edge, so the blob starts beside it.
(define frame-reach 50)
(define* (frame-node config width height #:key (border? #t))
  (match (edges-insets config)
    ((left top right bottom)
     (let* ((bar (edges-ref config 'bar-edge))
            (size (edges-ref config 'bar-thickness))
            (ox (if (equal? bar "left") size 0))
            (oy (if (equal? bar "top") size 0))
            (ow (- width ox (if (equal? bar "right") size 0)))
            (oh (- height oy (if (equal? bar "bottom") size 0)))
            (iw (max 0 (- width left right))) (ih (max 0 (- height top bottom))))
       `((key . "frame") (kind . "blob") (bounds . ,(box ox oy ow oh))
         (color . ,(theme-color 'surface)) (smoothing . ,smoothing) (shadow . ,shadow)
         ,@(if border?
               `((frame . ((inner . ,(box left top iw ih))
                           (outer . ,(box (- frame-reach) (- frame-reach)
                                          (+ width (* 2 frame-reach)) (+ height (* 2 frame-reach))))
                           (radius . ,(f (min (edges-ref config 'rounding) (/ iw 2) (/ ih 2)))))))
               '()))))))

;;; The dormant sprout

;; A soft bloom at the bottom edge that brightens as the pointer nears the seed.
(define (sprout-nodes config width height over)
  (match (find (lambda (z) (equal? (car z) "edge-sprout-core"))
               (edges-zones config width height))
    (#f '())
    ((_ x _ w _)
     (let* ((cx (+ x (/ w 2)))
            (cy (- height (cadddr (edges-insets config))))
            (radius (* 4 (/ w 3.2)))
            (strength (cond ((equal? over "edge-sprout-core") 1.0)
                            ((equal? over "edge-sprout-halo") 0.4)
                            (else 0.0)))
            (stop (lambda (at opacity) (vector at (vector 1.0 1.0 1.0 opacity)))))
       `(((key . "sprout") (kind . "rect") (order . -1)
          (bounds . ,(box (- cx (* 1.6 radius)) (- cy radius) (* 3.2 radius) (* 2 radius)))
          (color . ,(alpha (theme-color 'primary) strength)) (transition_ms . 200)
          (gradient . ((kind . "radial")
                       (stops . ,(vector (stop 0.0 0.32) (stop 0.35 0.16)
                                         (stop 0.7 0.04) (stop 1.0 0.0)))))))))))

(define (zone-node zone)
  (match zone
    ((name x y w h)
     `((key . ,name) (kind . "rect") (bounds . ,(box x y w h)) (color . #(0.0 0.0 0.0 0.0))
       (order . 2) (input . #t)))))

;; Under a fullscreen window only the backgrounds of panels opened over it are drawn.
(define (drawers-nodes config width height over fullscreen?)
  (list->vector
   (if fullscreen?
       (list (frame-node config width height #:border? #f))
       (cons (frame-node config width height)
             (append (sprout-nodes config width height over)
                     (map zone-node (edges-zones config width height)))))))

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
         ((sidebar) (at "right" (- width right) top))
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

;; How much of the output the bar takes: a hidden bar keeps only the border. An absent
;; bar reserves nothing and is about to appear.
(define (bar-reserved edge thickness monitor monitors)
  (let* ((me (find (lambda (m) (equal? monitor (field m "name")))
                   (if (vector? monitors) (vector->list monitors) '())))
         (reserved (field me "reserved"))
         (size (and (vector? reserved) (= 4 (vector-length reserved))
                    (vector-ref reserved (list-index (lambda (side) (equal? side edge))
                                                     '("left" "top" "right" "bottom"))))))
    (if (and (real? size) (> size 0)) (min size thickness) thickness)))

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

;; The sidebar and utilities may be open beside other panels, so each has its own
;; lock and control socket; `exclusive` in panels.json must agree.
(define (panel-file drawer name)
  (string-append (or (getenv "XDG_RUNTIME_DIR") "") "/hearth/panel/"
                 (if (memq drawer '(sidebar utilities))
                     (string-append (drawer-panel drawer) "/")
                     "")
                 name))

(define (panel-request drawer command)
  (hypr-request (string-append "{\"command\":\"" command "\"}\n")
                #:path (panel-file drawer "control.sock") #:timeout-ms 100 #:line? #t))

(define (pointer-in-popout? drawer) (status-inside? (panel-request drawer "status")))

;; `hearth panel` holds this lock for as long as its panel is up.
(define (panel-lock-free? path)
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

;; One drawer's state machine and panel process, as a procedure taking (event EVENT),
;; (tick HELD?), (stop), (open?) or (over). START! takes DRAWER and HOVER? and returns a
;; process or #f. HELD? keeps the drawer open without the pointer.
(define (make-runner drawer config start!)
  (let ((state (make-edges)) (child #f) (inside? #f) (pointed-at 0)
        (waiting #f))             ; the deadline while the child is `waiting`
    (define (now) (panel-monotonic-ms))
    (define (free?) (panel-lock-free? (panel-file drawer "lock")))
    ;; `hearth panel` only dismisses a panel that is already up, so that one
    ;; has to be gone before the new one starts.
    (define (launch! drawer hover?)
      (if (or hover? (free?))
          (start! drawer hover?)
          (begin
            (panel-request drawer "hide")
            (set! waiting (+ (now) replace-limit-ms))
            'waiting)))
    (define (kill! pid)
      (if (eq? pid 'waiting)
          (set! waiting #f)
          (false-if-exception (kill pid SIGTERM))))
    (define (event! event)
      (call-with-values (lambda () (edges-event config state event (now)))
        (lambda (next actions)
          (set! state next)
          (call-with-values (lambda () (drawers-perform actions child launch! kill!))
            (lambda (process failed?)
              (set! child process)
              (when failed? (event! '(exited))))))))
    (define (gone!)
      (set! child #f)
      (set! inside? #f)
      (event! '(exited)))
    (define (replace!)
      (when waiting
        (case (replace-step (free?) (now) waiting)
          ((launch)
           (let ((pid (start! drawer #f)))
             (set! waiting #f)
             (if pid (set! child pid) (gone!))))
          ((give-up)
           (log-line "the panel before ~a did not leave" drawer)
           (set! waiting #f)))))
    (define (reap!)
      (cond
       ((eq? child 'waiting) (unless waiting (gone!)))
       ((and child
             (catch 'system-error
               (lambda () (not (zero? (car (waitpid child WNOHANG)))))
               (lambda _ #t)))
        (gone!))))
    (define (hovering?) (and child (edges-open state) (cdr (edges-open state))))
    (define (tick! held?)
      (replace!)
      (reap!)
      (when (and (hovering?) (>= (- (now) pointed-at) pointer-interval-ms))
        (set! pointed-at (now))
        (set! inside? (pointer-in-popout? drawer)))
      (event! `(tick ,(or held? inside?))))
    (lambda (operation . arguments)
      (case operation
        ((event) (event! (car arguments)))
        ((tick) (tick! (car arguments)))
        ((open?) (and (edges-open state) #t))
        ((over) (edges-over state))
        ;; Nothing else would close a panel that only follows the pointer.
        ((stop) (when (hovering?) (kill! child)))))))

(define (run-drawers socket bin root monitor config)
  (let ((connection #f) (retry-at 0)
        (width 1920) (height 1080) (keys '()) (dirty? #t)
        (bar-thickness (edges-ref config 'bar-thickness))
        (fullscreen? #f) (polled-at 0) (pressed #f) (beside? #f))
    (define (now) (panel-monotonic-ms))
    (define (start! drawer hover?)
      (catch #t
        (lambda ()
          (spawn (string-append bin "/hearth")
                 `("hearth" "panel" ,(drawer-panel drawer)
                   "--anchor" ,@(drawers-anchor config monitor drawer width height)
                   ,@(if hover? '("--hover") '()) "--config" ,root)
                 #:input (open-input-file "/dev/null")))
        (lambda (key . args) (log-line "cannot open ~a: ~a ~s" drawer key args) #f)))
    (define runners
      (map (lambda (drawer) (cons drawer (make-runner drawer config start!)))
           '(sidebar utilities dashboard)))
    (define (runner drawer) (assq-ref runners drawer))
    (define (over) ((runner 'dashboard) 'over))
    (define (scene) (drawers-nodes config width height (over) fullscreen?))
    ;; An event belongs to the drawer whose zone it names; a drag follows its press.
    (define (event! event)
      (let* ((before (over))
             (target (match event
                       (((or 'enter 'leave 'press) zone . _) (let ((drawer (zone-drawer zone))) (and drawer (runner drawer))))
                       (_ pressed))))
        (when (eq? 'press (car event)) (set! pressed target))
        (match event
          ((and ((or 'enter 'leave) "edge-osd" . _) (kind . _))
           (osd-reveal-send! monitor (eq? kind 'enter)))
          (_ #f))
        (when target (target 'event event))
        (when (eq? 'release (car event)) (set! pressed #f))
        (unless (equal? before (over)) (set! dirty? #t))))
    ;; Utilities sit under an open sidebar for as long as it is open.
    (define (pair-utilities!)
      (let ((sidebar? ((runner 'sidebar) 'open?)))
        (when (and sidebar? (not beside?) (edges-ref config 'utilities-enabled))
          ((runner 'utilities) 'event '(enter "edge-utilities"))
          ((runner 'utilities) 'event '(leave "edge-utilities")))
        (set! beside? sidebar?)))
    (define (poll-fullscreen!)
      (when (>= (- (now) polled-at) fullscreen-interval-ms)
        (set! polled-at (now))
        (let ((monitors (hypr-json "monitors")) (workspaces (hypr-json "workspaces")))
          (when monitors
            (let ((size (bar-reserved (edges-ref config 'bar-edge) bar-thickness monitor monitors)))
              (unless (equal? size (edges-ref config 'bar-thickness))
                (set! config (acons 'bar-thickness size config))
                (set! dirty? #t))))
          (when (and monitors workspaces)
            (let ((next (fullscreen-on? monitor monitors workspaces)))
              (unless (eq? next fullscreen?)
                (set! fullscreen? next)
                (set! dirty? #t)
                (when next
                  (for-each (lambda (entry) ((cdr entry) 'event '(reset))) runners))))))))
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
          (when (theme-poll! (now)) (set! dirty? #t))
          (pump!)
          (pair-utilities!)
          (for-each (lambda (entry)
                      ((cdr entry) 'tick (and (eq? 'utilities (car entry)) beside?)))
                    runners)
          (select (if (and connection (ui-port connection)) (list (ui-port connection)) '())
                  '() '() 0 30000)
          (loop)))
      (lambda () (for-each (lambda (entry) ((cdr entry) 'stop)) runners)))))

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
