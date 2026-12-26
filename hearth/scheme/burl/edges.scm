(define-module (burl edges)
  #:use-module (srfi srfi-1)
  #:use-module (srfi srfi-9)
  #:export (edges-config edges-ref edges-insets edges-zones zone-drawer
            make-edges edges-open edges-pending edges-over edges-pressed? edges-event))

;; When the screen-edge drawers open and close: the zones along an output's
;; edges and a pure state machine over pointer events. Actions returned by
;; `edges-event` are (open DRAWER HOVER?) and (close).

;; The pointer crosses from the edge to a drawer's panel through events that
;; briefly belong to neither.
(define linger-ms 150)
(define dismissed-ms 500)
;; A panel process takes a moment to map, during which the pointer cannot be
;; over it.
(define startup-ms 1500)
(define min-thickness 2)
(define sidebar-width 430)
(define utilities-width 430)
(define dashboard-width 854)
(define osd-height 344)
(define small-duration-ms 200)
(define spacing-extra-small 4)
(define spacing-small 8)

(define (field object key)
  (and (pair? object) (let ((entry (assoc key object))) (and entry (cdr entry)))))

(define (lookup object path default)
  (let loop ((value object) (path path))
    (cond ((null? path) value)
          ((and (pair? value) (assoc (car path) value))
           => (lambda (entry) (loop (cdr entry) (cdr path))))
          (else default))))

;; SHELL is the parsed shell.json, or '().
(define* (edges-config shell #:key (bar-edge "left") (bar-thickness 60))
  (define (number path default)
    (let ((v (lookup shell path default))) (if (and (real? v) (>= v 0)) v default)))
  (define (flag path default) (eq? #t (lookup shell path default)))
  (define (text path default)
    (let ((v (lookup shell path default))) (if (string? v) v default)))
  `((bar-edge . ,bar-edge)
    (bar-thickness . ,bar-thickness)
    (thickness . ,(number '("border" "thickness") 10))
    (rounding . ,(number '("border" "rounding") 25))
    (sidebar-enabled . ,(flag '("sidebar" "enabled") #t))
    (sidebar-hover . ,(flag '("sidebar" "showOnHover") #f))
    (sidebar-hover-height . ,(number '("sidebar" "minHoverThreshold") 200))
    (sidebar-drag . ,(number '("sidebar" "dragThreshold") 80))
    (dashboard-enabled . ,(flag '("dashboard" "enabled") #t))
    (dashboard-living . ,(equal? "living" (text '("dashboard" "navStyle") "living")))
    (dashboard-hover . ,(flag '("dashboard" "showOnHover") #t))
    (dashboard-grow . ,(flag '("dashboard" "livingHoverGrow") #t))
    (dashboard-drag . ,(number '("dashboard" "dragThreshold") 50))
    (utilities-enabled . ,(flag '("utilities" "enabled") #t))
    (osd-enabled . ,(flag '("osd" "enabled") #t))
    (dwell-ms . ,(* small-duration-ms
                    (number '("appearance" "anim" "durations" "scale") 1)))))

(define (edges-ref config key) (assq-ref config key))

;; (LEFT TOP RIGHT BOTTOM) of the frame: the bar's edge is as wide as the bar.
(define (edges-insets config)
  (map (lambda (side)
         (if (equal? side (edges-ref config 'bar-edge))
             (edges-ref config 'bar-thickness)
             (edges-ref config 'thickness)))
       '("left" "top" "right" "bottom")))

(define (zone name x y w h width height)
  (let* ((x0 (max 0 x)) (y0 (max 0 y))
         (x1 (min width (+ x w))) (y1 (min height (+ y h))))
    (and (> x1 x0) (> y1 y0) (list name x0 y0 (- x1 x0) (- y1 y0)))))

;; (NAME X Y W H) in output pixels; later zones lie above earlier ones.
(define (edges-zones config width height)
  (let* ((insets (edges-insets config))
         (left (car insets)) (top (cadr insets)) (right (caddr insets)) (bottom (cadddr insets))
         (thickness (edges-ref config 'thickness))
         (rounding (edges-ref config 'rounding))
         (strip (max min-thickness thickness))
         (inner-width (max 1 (- width left right)))
         (inner-height (max 1 (- height top bottom)))
         (centre (+ left (/ inner-width 2))))
    (filter
     identity
     (append
      (list
       (and (edges-ref config 'sidebar-enabled)
            (zone "edge-sidebar" (- width min-thickness) 0 min-thickness
                  (edges-ref config 'sidebar-hover-height) width height))
       (and (edges-ref config 'utilities-enabled)
            (zone "edge-utilities" (- width right utilities-width rounding) (- height strip)
                  (+ right utilities-width rounding) strip width height))
       (and (edges-ref config 'osd-enabled)
            (zone "edge-osd" (- width min-thickness) (- (/ height 2) (/ osd-height 2))
                  min-thickness osd-height width height)))
      (cond
       ((not (edges-ref config 'dashboard-enabled)) '())
       ((not (edges-ref config 'dashboard-living))
        (list (zone "edge-dashboard" (- centre (/ dashboard-width 2) rounding) 0
                    (+ dashboard-width (* 2 rounding)) strip width height)))
       ((edges-ref config 'dashboard-grow)
        (let* ((trunk (max 40 (min 88 (round (* inner-height 0.05)))))
               (halo (max (* 5 trunk) (* 0.05 inner-width)))
               (core (* 1.6 trunk))
               (y (- height bottom spacing-extra-small))
               (h (+ thickness spacing-small)))
          (list (zone "edge-sprout-halo" (- centre halo) y (* 2 halo) h width height)
                (zone "edge-sprout-core" (- centre core) y (* 2 core) h width height))))
       (else '()))))))

(define-record-type <edges>
  (%make-edges over press open pending closing? away dwell quiet grace)
  edges?
  (grace edges-grace)        ; until then an unseen panel is not closed for want of the pointer
  (over edges-over)          ; zone under the pointer
  (press edges-press)        ; (ZONE X Y) while the button is down
  (open edges-open)          ; (DRAWER . HOVER?)
  (pending edges-pending)    ; (DRAWER . HOVER?) to open once `open` is gone
  (closing? edges-closing?)
  (away edges-away)
  (dwell edges-dwell)
  (quiet edges-quiet))       ; DRAWER -> time before which it may not reopen

(define (make-edges) (%make-edges #f #f #f #f #f #f #f '() 0))

(define (edges-pressed? state) (and (edges-press state) #t))

(define* (update state #:key (over (edges-over state)) (press (edges-press state))
                 (open (edges-open state)) (pending (edges-pending state))
                 (closing? (edges-closing? state)) (away (edges-away state))
                 (dwell (edges-dwell state)) (quiet (edges-quiet state))
                 (grace (edges-grace state)))
  (%make-edges over press open pending closing? away dwell quiet grace))

(define (zone-drawer name)
  (assoc-ref '(("edge-sidebar" . sidebar) ("edge-utilities" . utilities)
               ("edge-dashboard" . dashboard) ("edge-sprout-halo" . dashboard)
               ("edge-sprout-core" . dashboard))
             name))

(define (keep state) (values state '()))

(define (close state)
  (if (or (not (edges-open state)) (edges-closing? state))
      (keep state)
      (values (update state #:closing? #t #:away #f) '((close)))))

;; A drawer opened on purpose is not replaced by one the pointer brushes past.
(define (request state drawer hover? now)
  (let ((open (edges-open state)))
    (cond ((< now (or (assq-ref (edges-quiet state) drawer) 0)) (keep state))
          ((not open)
           (values (update state #:open (cons drawer hover?) #:closing? #f #:away #f
                           #:grace (+ now startup-ms))
                   `((open ,drawer ,hover?))))
          ((eq? (car open) drawer) (keep state))
          ((and hover? (not (cdr open))) (keep state))
          (else (close (update state #:pending (cons drawer hover?)))))))

(define (enter config state name now)
  (let ((state (update state #:over name)))
    (cond ((and (equal? name "edge-sidebar") (edges-ref config 'sidebar-hover))
           (request state 'sidebar #t now))
          ((equal? name "edge-utilities") (request state 'utilities #t now))
          ((and (equal? name "edge-dashboard") (edges-ref config 'dashboard-hover))
           (request state 'dashboard #t now))
          ((equal? name "edge-sprout-core") (keep (update state #:dwell now)))
          (else (keep state)))))

(define (leave state name)
  (keep (if (equal? name (edges-over state))
            (update state #:over #f #:dwell #f)
            state)))

(define (drag config state x y now)
  (let ((press (edges-press state)))
    (if (not press)
        (keep state)
        (let ((name (car press)) (dx (- x (cadr press))) (dy (- y (caddr press))))
          (cond ((and (equal? name "edge-sidebar") (< dx (- (edges-ref config 'sidebar-drag))))
                 (request (update state #:quiet '()) 'sidebar (edges-ref config 'sidebar-hover) now))
                ((and (equal? name "edge-dashboard") (> dy (edges-ref config 'dashboard-drag)))
                 (request (update state #:quiet '()) 'dashboard (edges-ref config 'dashboard-hover) now))
                ((and (equal? name "edge-dashboard") (< dy (- (edges-ref config 'dashboard-drag)))
                      (edges-open state) (eq? 'dashboard (car (edges-open state))))
                 (close state))
                (else (keep state)))))))

(define (exited state now)
  (let* ((open (edges-open state))
         (pending (edges-pending state))
         (quiet (if (and open (not (edges-closing? state)))
                    (assq-set! (map (lambda (e) (cons (car e) (cdr e))) (edges-quiet state))
                               (car open) (+ now dismissed-ms))
                    (edges-quiet state)))
         (gone (update state #:open #f #:pending #f #:closing? #f #:away #f #:quiet quiet)))
    (if pending
        (request gone (car pending) (cdr pending) now)
        (keep gone))))

(define (tick config state inside? now)
  (let ((open (edges-open state)) (dwell (edges-dwell state)))
    (cond
     ((and dwell (>= (- now dwell) (edges-ref config 'dwell-ms)))
      (request (update state #:dwell #f) 'dashboard #f now))
     ((or (not open) (not (cdr open)) (edges-closing? state)) (keep state))
     (inside? (keep (update state #:away #f #:grace 0)))
     ((or (edges-press state) (eq? (car open) (zone-drawer (edges-over state))))
      (keep (update state #:away #f)))
     ((< now (edges-grace state)) (keep state))
     ((not (edges-away state)) (keep (update state #:away now)))
     ((>= (- now (edges-away state)) linger-ms) (close state))
     (else (keep state)))))

;; EVENT is (enter ZONE), (leave ZONE), (press ZONE X Y), (drag X Y), (release),
;; (exited) when the panel process is gone, (reset) to close everything, or
;; (tick INSIDE?) with INSIDE? true while the pointer is over the panel.
;; Returns the next state and the actions to carry out.
(define (edges-event config state event now)
  (case (car event)
    ((enter) (enter config state (cadr event) now))
    ((leave) (leave state (cadr event)))
    ((press) (keep (update state #:press (cdr event))))
    ((drag) (drag config state (cadr event) (caddr event) now))
    ((release) (keep (update state #:press #f)))
    ((exited) (exited state now))
    ((reset) (close (update state #:over #f #:press #f #:dwell #f #:pending #f)))
    ((tick) (tick config state (cadr event) now))
    (else (keep state))))
