(define-module (burl panels sidebar)
  #:declarative? #f
  #:use-module (burl hypr-ipc)
  #:use-module (burl job)
  #:use-module (burl notification-markup)
  #:use-module (burl ornament)
  #:use-module (burl panel-kit)
  #:use-module (burl panel-view)
  #:use-module (burl tokens)
  #:use-module ((burl panels notifications)
                #:select (make-notifications-ui notifications-message! notifications-snapshot
                          notifications-disconnected! notifications-open-control
                          notification-reader drag-nodes))
  #:use-module ((burl panels notifications-view) #:select (full-body))
  #:use-module ((hearth links) #:select (reap-links!))
  #:use-module (hearth ui)
  #:use-module (hearth theme)
  #:use-module (hearth view)
  #:use-module (hearth components)
  #:use-module (json)
  #:use-module (ice-9 match)
  #:use-module (srfi srfi-1)
  #:use-module (srfi srfi-9)
  #:use-module (srfi srfi-13)
  #:export (make-sidebar-ui sidebar-message! sidebar-groups sidebar-nodes sidebar-activate!
            sidebar-input! sidebar-closing? sidebar-expanded
            make-panel panel-nodes panel-data panel-activate! panel-input!
            panel-input-stale?
            panel-tick! panel-viewport! panel-closed? panel-worker-specs))

;; The notification drawer: what is still waiting to be dismissed, grouped by
;; application, newest first.

(define card-width 430)
(define card-gap 8)
(define image-size 24)
(define preview-count 3)
(define body-limit 4096)          ; the server accepts no longer body
(define max-groups 20)
(define max-rows 20)
(define max-images 8)
(define max-icons 32)
(define clear-fraction 0.3)
(define expand-threshold 20)
(define close-drag 80)
(define slide-ms 272)
(define foot-interval-ms 100)
(define dock-radius 16)
(define expired-reason 1)

(define (field value key) (and (list? value) (ui-field value key)))
(define (items value) (if (vector? value) (vector->list value) '()))

(define-record-type <sidebar>
  (%make-sidebar server expanded drag offsets pending serial status drawing viewport foot
                 closing? icons job copy! now)
  sidebar?
  (server server)
  (expanded sidebar-expanded set-expanded!)
  (drag drag set-drag!)          ; (TARGET X Y DX) while a button is held
  (offsets offsets set-offsets!) ; swipe action -> horizontal offset
  (pending pending set-pending!)
  (serial serial set-serial!)
  (status status set-status!)
  (drawing drawing)
  (viewport viewport set-viewport!)
  (foot foot set-foot!)          ; height the utilities panel takes below, or #f
  (closing? sidebar-closing? set-closing!)
  (icons icons set-icons!)       ; icon name -> image or 'none
  (job job set-job!)
  (copy! copy!)
  (now now))

(define (wl-copy! text)
  (catch #t
    (lambda ()
      (let* ((ends (pipe))
             (pid (spawn "wl-copy" '("wl-copy") #:search-path? #t #:input (car ends))))
        (close-port (car ends))
        (set-port-encoding! (cdr ends) "UTF-8")
        ;; A body is at most 16 KiB, which the pipe holds without blocking.
        (display text (cdr ends))
        (close-port (cdr ends))
        pid))
    (lambda (key . args)
      (format (current-error-port) "sidebar: cannot copy: ~a\n" key)
      #f)))

(define* (make-sidebar-ui #:key (copy! wl-copy!) (now panel-wall-ms))
  (let ((server (make-notifications-ui)))
    (notifications-disconnected! server)
    (%make-sidebar server '() #f '() #f 0 #f (make-panel-view) #f #f #f '() #f copy! now)))

(define (sidebar-message! model message)
  (let ((id (field message "request_id")))
    (notifications-message! (server model) message)
    (cond ((and (pending model) (equal? id (pending model)))
           (set-pending! model #f)
           (let ((ok? (equal? (field message "status") "ok")))
             (unless ok? (set-offsets! model '()))
             (set-status! model (and (not ok?) "Action rejected; try again"))))
          ;; What was swiped away but is still there comes back.
          ((and (equal? (field message "type") "state") (not (pending model)) (not (drag model)))
           (set-offsets! model '())))))

;;; Grouping

(define (active? item) (memv (field item "closed_reason") '(null #f)))

;; Expiry only takes a notification off the screen; it stays until dismissed.
(define (waiting snapshot)
  (sort (append (items (field snapshot "active"))
                (filter (lambda (item) (eqv? expired-reason (field item "closed_reason")))
                        (items (field snapshot "history"))))
        (lambda (a b)
          (let ((x (field a "created_at_ms")) (y (field b "created_at_ms")))
            (if (= x y) (> (field a "id") (field b "id")) (> x y))))))

;; ((APP . NOTIFICATIONS) ...), ordered by each application's newest.
(define (sidebar-groups snapshot)
  (let loop ((rest (waiting snapshot)) (groups '()))
    (if (null? rest)
        (map (lambda (group) (cons (car group) (reverse (cdr group)))) (reverse groups))
        (let* ((item (car rest))
               (app (field item "app_name"))
               (group (assoc app groups)))
          (loop (cdr rest)
                (if group
                    (map (lambda (g) (if (equal? (car g) app) (cons app (cons item (cdr g))) g))
                         groups)
                    (cons (list app item) groups)))))))

(define (time-text created-ms now-ms)
  (let* ((minutes (max 0 (quotient (- now-ms created-ms) 60000)))
         (hours (quotient minutes 60))
         (days (quotient hours 24)))
    (cond ((< minutes 1) "now")
          ((> days 0) (format #f "~ad" days))
          ((> hours 0) (format #f "~ah" hours))
          (else (format #f "~am" minutes)))))

(define (notification-icon summary urgency)
  (let ((text (string-downcase summary)))
    (or (any (match-lambda
               ((needle . icon) (and (string-contains text needle) icon)))
             '(("reboot" . "restart_alt") ("recording" . "screen_record") ("battery" . "power")
               ("screenshot" . "screenshot_monitor") ("welcome" . "waving_hand")
               ("time" . "schedule") ("a break" . "schedule") ("installed" . "download")
               ("update" . "update") ("unable to" . "deployed_code_alert")
               ("profile" . "person") ("file" . "folder_copy")))
        (if (eqv? urgency 2) "release_alert" "chat"))))

;;; Drawing

(define (clip text limit)
  (if (> (string-length text) limit)
      (string-append (substring text 0 (- limit 1)) "…")
      text))

(define (one-line text) (string-join (string-tokenize text) " "))

(define (linear color a)
  (vector (vector-ref color 0) (vector-ref color 1) (vector-ref color 2) a))

(define (seal-nodes size)
  (let* ((ink (theme-color 'primary))
         (c (/ size 2.0))
         (stroke (lambda (key commands opacity)
                   `((key . ,key) (kind . "path") (color . ,(linear ink (* 0.6 opacity)))
                     (parent . "seal") (bounds . ,(vector 0 0 size size))
                     (path . ((commands . ,commands) (fill . #f) (stroke . ((width . 1))))))))
         (circle (lambda (r)
                   (let ((k (* r 0.5523)))
                     (vector (vector "M" (+ c r) c)
                             (vector "C" (+ c r) (+ c k) (+ c k) (+ c r) c (+ c r))
                             (vector "C" (- c k) (+ c r) (- c r) (+ c k) (- c r) c)
                             (vector "C" (- c r) (- c k) (- c k) (- c r) c (- c r))
                             (vector "C" (+ c k) (- c r) (+ c r) (- c k) (+ c r) c)
                             (vector "Z")))))
         (pi 3.14159265358979)
         (ticks (apply vector
                       (append-map
                        (lambda (i)
                          (let* ((angle (* i (/ pi 6)))
                                 (half (/ (if (zero? (modulo i 3)) 7 3) 2.0))
                                 (x (+ c (* (cos angle) size 0.465)))
                                 (y (+ c (* (sin angle) size 0.465)))
                                 (dx (* half (cos angle))) (dy (* half (sin angle))))
                            (list (vector "M" (- x dx) (- y dy)) (vector "L" (+ x dx) (+ y dy)))))
                        (iota 12))))
         (d (* size 0.48 0.7071)))
    (list `((key . "seal") (kind . "group") (layout . ((width . ,size) (height . ,size) (self . "center") (shrink . 0))))
          (stroke "seal-outer" (circle (* 0.49 size)) 0.55)
          (stroke "seal-middle" (circle (* 0.44 size)) 0.55)
          (stroke "seal-inner" (circle (* 0.325 size)) 0.55)
          (stroke "seal-ticks" ticks 1.0)
          (stroke "seal-diamond"
                  (vector (vector "M" c (- c d)) (vector "L" (+ c d) c) (vector "L" c (+ c d))
                          (vector "L" (- c d) c) (vector "Z"))
                  0.5)
          `((key . "seal-star") (kind . "text") (parent . "seal") (text . "✦")
            (font_size . ,(* 0.4 size)) (color . ,(linear ink 0.6))
            (bounds . ,(vector (- c (* 0.2 size)) (- c (* 0.26 size)) (* 0.4 size) (* 0.52 size)))))))

(define (scaled-image image side)
  (let ((width (field image "width")) (height (field image "height")) (rgba (field image "rgba")))
    (and (integer? width) (integer? height) (< 0 width 513) (< 0 height 513)
         (vector? rgba) (= (vector-length rgba) (* 4 width height))
         (let* ((scale (min 1 (/ side (max width height))))
                (w (max 1 (floor (* width scale))))
                (h (max 1 (floor (* height scale))))
                (pixels (make-vector (* w h 4))))
           (do ((y 0 (+ y 1))) ((= y h))
             (do ((x 0 (+ x 1))) ((= x w))
               (let ((from (* 4 (+ (* (quotient (* y height) h) width) (quotient (* x width) w))))
                     (to (* 4 (+ (* y w) x))))
                 (do ((channel 0 (+ channel 1))) ((= channel 4))
                   (vector-set! pixels (+ to channel) (vector-ref rgba (+ from channel)))))))
           `((width . ,w) (height . ,h) (rgba . ,pixels))))))

(define (icon-name item)
  (let ((icon (field item "app_icon")) (entry (field item "desktop_entry")))
    (cond ((and (string? icon) (not (string-null? icon))) icon)
          ((and (string? entry) (not (string-null? entry))) entry)
          (else #f))))

(define (urgency-of group)
  (fold (lambda (item worst) (max worst (field item "urgency"))) 0 group))

;; The round slot heading a group: its picture, else the application's icon,
;; else a glyph guessed from the summary.
(define (avatar model group images?)
  (let* ((urgency (urgency-of group))
         (picture (and images?
                       (any (lambda (item)
                              (and (list? (field item "image"))
                                   (scaled-image (field item "image") (* 2 image-size))))
                            group)))
         (name (any icon-name group))
         (found (and images? name (assoc-ref (icons model) name))))
    (row #:width image-size #:height image-size #:radius (/ image-size 2) #:shrink 0
         #:fill (case urgency ((2) 'danger) ((0) 'surface) (else 'primary-soft))
         #:align "center" #:justify "center"
      (cond (picture (image picture #:width 20 #:height 20))
            ((pair? found) (image found #:width 18 #:height 18))
            (else (icon (notification-icon (field (car group) "summary") urgency) #:size 14
                        #:tone (if (= urgency 2) 'on-danger 'text)))))))

(define* (lifting action tip content #:key (pad #(6 12 6 12)) (radius 14))
  (row #:press action #:tip tip #:fill 'surface-raised #:hover 'surface-raised #:focus 'accent
       #:radius radius #:pad pad #:lift 1 #:grow 1 #:align "center" #:justify "center"
    content))

(define (item-row model app item expanded?)
  (let* ((id (field item "id"))
         (critical? (eqv? 2 (field item "urgency")))
         (ground (if critical? 'primary-soft 'surface))
         (muted (if critical? 'accent 'text-muted))
         (summary (field item "summary"))
         (body (markup-plain (field item "body") body-limit))
         (swipe `(swipe ,app ,id)))
    (if (not expanded?)
        (row #:input swipe #:gap 8 #:shrink 0 #:glide slide-ms #:enter slide-ms #:leave slide-ms
          (text (clip (one-line summary) 200) #:max-width "60%")
          (text (clip (one-line body) 200) #:tone muted #:grow 1 #:basis 0))
        (column #:input swipe #:gap 6 #:pad 12 #:shrink 0 #:radius 14 #:fill ground #:hover ground
                #:glide slide-ms #:enter slide-ms #:leave slide-ms
          (row #:gap 8
            (text (clip summary 400) #:overflow "wrap" #:grow 1)
            (caption (time-text (field item "created_at_ms") ((now model))) #:shrink 0))
          (full-body (if (string-null? body) "No body here! :/" (field item "body"))
                     #:size (theme-font-size 'normal) #:tone muted)
          (row #:gap 8 #:wrap #t
            (lifting `(command ((type . "dismiss") (id . ,id))) "Dismiss" (icon "close" #:size 16))
            (if (and (active? item) (eq? #t (field item "actionable")))
                (map (lambda (action)
                       (lifting `(command ((type . "invoke") (id . ,id) (key . ,(field action "key"))))
                                #f (text (clip (field action "label") 32))
                                #:pad #(8 16 8 16) #:radius 999))
                     (let ((actions (items (field item "actions"))))
                       (take actions (min 4 (length actions)))))
                '())
            (lifting `(copy ,(field item "body")) "Copy text" (icon "content_copy" #:size 16)))))))

(define (group-card model group images?)
  (let* ((app (car group))
         (all (cdr group))
         (expanded? (and (member app (sidebar-expanded model)) #t))
         (critical? (= (urgency-of all) 2))
         (ink (if critical? 'on-danger 'text-muted)))
    (column #:input `(swipe ,app) #:pad 12 #:radius 14 #:shrink 0
            #:fill 'surface-raised #:hover 'surface-raised
            #:glide slide-ms #:enter slide-ms #:leave slide-ms
      ;; Keyed by the fold, so that rows shown or folded away do not come in as arrivals.
      (each (open? (list expanded?) #:key (if open? "open" "shut"))
        (column #:gap (if open? 4 0)
          (row #:gap 8 #:align "center" #:pad #(0 0 4 0)
            (avatar model all images?)
            (caption (clip (one-line app) 64) #:grow 1)
            (caption (time-text (field (car all) "created_at_ms") ((now model))) #:shrink 0)
            (row #:press `(toggle ,app) #:align "center" #:gap 4 #:pad #(2 8 2 10) #:radius 14
                 #:shrink 0 #:fill (if critical? 'danger 'surface)
              (text (length all) #:size 'smaller #:tone ink)
              (icon (if open? "expand_less" "expand_more") #:size 16 #:tone ink)))
          (each (item (take all (min (length all) (if open? max-rows preview-count)))
                      #:key (field item "id"))
            (item-row model app item open?)))))))

;; The scheme's colours have no "container low": halfway from the lowest to the container.
(define (container-low)
  (list->vector (map (lambda (a b) (/ (+ a b) 2))
                     (vector->list (theme-color 'background))
                     (vector->list (theme-color 'surface)))))

;; The brass line of Burl's OccultFrame.
(define (dock-outline)
  (list `((key . "dock-line") (kind . "rect") (order . -1) (color . ,(brass 0.0))
          (radius . ,dock-radius) ,(brass-border 0.45)
          (layout . ((position . "absolute") (left . 0) (top . 0) (right . 0) (bottom . 0))))))

;; Images have square corners, so the grain stays this far inside the round ones.
(define grain-inset 5)

(define (parchment-nodes width height)
  (let ((root (burl-root)))
    (if (and root (file-exists? (string-append root "/assets/woodland/parchment-menu.png")))
        (list `((key . "dock-grain") (kind . "image") (order . -2)
                (image . ((asset . "woodland/parchment-menu.png")))
                (source . ,(let ((scale (min (/ 1536 width) (/ 1024 height))))
                             (vector 0 0 (* scale width) (* scale height))))
                ;; Blended in linear light, this is what 0.035 is in sRGB.
                (color . #(1.0 1.0 1.0 0.006))
                (layout . ((position . "absolute") (left . ,grain-inset) (top . ,grain-inset)
                           (width . ,width) (height . ,height)))))
        '())))

(define (dock-art width height)
  (define cover '(layout . ((position . "absolute") (left . 0) (top . 0) (right . 0) (bottom . 0))))
  (cons `((key . "dock-art") (kind . "group") ,cover)
        (map (lambda (node) (if (assq 'parent node) node (acons 'parent "dock-art" node)))
             (append
              (list `((key . "dock-bg") (kind . "rect") (order . -3) (color . ,(container-low))
                      (radius . ,dock-radius) ,cover))
              (parchment-nodes (- width (* 2 grain-inset)) (- height (* 2 grain-inset)))
              (dock-outline)
              (ornament-nodes "dock-art" "dock-frame" "notifications")))))

(define (listed? groups target)
  (match target
    (('swipe app . id)
     (let ((group (assoc app groups)))
       (and group
            (or (null? id)
                (any (lambda (item) (eqv? (car id) (field item "id"))) (cdr group))))))))

(define (groove)
  (column #:shrink 0 (divider (tint 'bark 0.4)) (divider (tint 'primary 0.12))))

(define (sidebar-nodes model)
  (let* ((snapshot (notifications-snapshot (server model)))
         (groups (if snapshot (sidebar-groups snapshot) '()))
         (count (fold (lambda (g n) (+ n (length (cdr g)))) 0 groups))
         (shown (take groups (min max-groups (length groups))))
         (height (max 120 (- (if (viewport model) (cdr (viewport model)) 1080)
                             (if (foot model) (+ card-gap (foot model)) (* 2 card-gap)))))
         (dock-width (- card-width 22))
         (dock-height (- height 26))     ; less the padding, the gap and the groove
         (message (if snapshot (status model) "Notification server unavailable")))
    ;; What has gone does not come back where it was swiped to.
    (set-offsets! model (filter (lambda (entry) (listed? groups (car entry))) (offsets model)))
    (drag-nodes
     (panel-view-nodes!
      (drawing model) "sidebar-card"
      (column #:width card-width #:height height #:pad #(6 6 6 16) #:gap 12 #:input '(swipe)
        (column #:grow 1 #:min-height 0 #:pad 20 #:gap 12
          (embed (dock-art dock-width dock-height) #:at #(0 0) #:width "100%" #:height "100%")
          (row #:gap 4 #:pad 4 #:shrink 0
            (and (> count 0) (heading count #:tone 'primary #:shrink 0))
            (heading (cond ((zero? count) "Notifications")
                           ((= count 1) "notification")
                           (else "notifications"))
                     #:tone 'primary #:grow 1)
            (and (> count 0)
                 (button "Clear all" #:press '(command ((type . "clear_all"))) #:radius 999
                         #:pad #(4 12 4 12) #:focus 'accent #:lift 1)))
          (groove)
          (and message (text message #:tone 'danger #:overflow "wrap"))
          (if (null? shown)
              (column #:grow 1 #:justify "center" #:gap 28
                (embed (seal-nodes 84) #:width 84 #:height 84 #:self "center" #:shrink 0)
                (text "All up to date!" #:size 'extra-large #:tone 'text-muted #:self "center"))
              (scroll #:grow 1 #:min-height 0 #:gap card-gap
                (each (entry (map cons (iota (length shown)) shown) #:key (cadr entry))
                  (group-card model (cdr entry) (< (car entry) max-images))))))
        (groove))
      #:focus? #f)
     (drawing model)
     (lambda (action)
       (match action
         (('swipe _ . _) (or (assoc-ref (offsets model) action) 0))
         (_ #f)))
     (if (drag model) 0 slide-ms))))

;;; Input

(define (command! model command send)
  (let ((snapshot (notifications-snapshot (server model))))
    (and snapshot
         (not (pending model))
         (begin
           (set-serial! model (+ 1 (serial model)))
           (set-pending! model (serial model))
           (set-status! model #f)
           (send `((request_id . ,(serial model)) (epoch . ,(field snapshot "epoch"))
                   (revision . ,(field snapshot "revision")) (command . ,command)))
           #t))))

(define (toggle! model app expand?)
  (set-expanded! model (if expand?
                           (lset-adjoin equal? (sidebar-expanded model) app)
                           (delete app (sidebar-expanded model)))))

(define (flip! model app)
  (toggle! model app (not (member app (sidebar-expanded model))))
  #t)

(define (set-offset! model target value)
  (set-offsets! model (let ((rest (remove (lambda (e) (equal? (car e) target)) (offsets model))))
                        (if value (acons target value rest) rest))))

;; Dragging sideways dismisses past a fraction of the width, up or down folds a
;; group, and dragging the drawer itself, `(swipe)', back to the edge closes it.
(define (swipe! model target message send)
  (let ((event (field message "event"))
        (x (field message "x"))
        (y (field message "y")))
    (cond
     ((equal? event "context")
      (match target
        (('swipe app . _) (flip! model app))
        (_ #f)))
     ((equal? event "press")
      (when (and (real? x) (real? y))
        (set-drag! model (list target x y 0)))
      #f)
     ((not (drag model)) #f)
     (else
      (match (drag model)
        ((held x0 y0 previous)
         (let ((dx (if (real? x) (- x x0) previous))
               (dy (if (real? y) (- y y0) 0)))
           (match (cons event held)
             (("cancel" . _)
              (set-offset! model held #f)
              (set-drag! model #f)
              #t)
             (("drag" 'swipe)
              (when (> dx close-drag) (set-closing! model #t))
              #f)
             (("drag" 'swipe app . _)
              (cond ((and (> (abs dy) expand-threshold) (> (abs dy) (abs dx)))
                     (toggle! model app (> dy 0))
                     (set-offset! model held #f))
                    (else (set-offset! model held dx)))
              (set-drag! model (list held x0 y0 dx))
              #t)
             (("release" 'swipe) (set-drag! model #f) #f)
             (("release" 'swipe app . id)
              (set-drag! model #f)
              (set-offset! model held
                           (and (>= (abs dx) (* clear-fraction card-width))
                                (command! model
                                          (if (null? id)
                                              `((type . "clear_group") (app_name . ,app))
                                              `((type . "dismiss") (id . ,(car id))))
                                          send)
                                (if (> dx 0) card-width (- card-width))))
              #t)
             (_ #f)))))))))

(define (performer model send)
  (lambda (action message)
    (match action
      (('command command) (command! model command send))
      (('toggle app) (flip! model app))
      (('copy text) ((copy! model) text) #t)
      (('swipe . _) (swipe! model action message send)))))

(define (sidebar-activate! model key send)
  (panel-view-event! (drawing model) key (performer model send)))

(define (sidebar-input! model message send)
  (panel-view-event! (drawing model) message (performer model send)))

;;; Panel hooks

(define-record-type <panel-state>
  (make-panel-state ui control reader retry-at children minute looked-at)
  panel-state?
  (ui panel-ui)
  (control control set-control!)
  (reader reader set-reader!)
  (retry-at retry-at set-retry-at!)
  (children children set-children!)
  (minute minute set-minute!)
  (looked-at looked-at set-looked-at!))

(define (make-panel _name)
  (letrec ((state (make-panel-state
                   (make-sidebar-ui
                    #:copy! (lambda (text)
                              (let ((pid (wl-copy! text)))
                                (when pid (set-children! state (cons pid (children state)))))))
                   #f #f 0 '() #f 0)))
    state))

(define (socket-path)
  (or (getenv "HEARTH_NOTIFICATIONS_SOCKET")
      (string-append (or (getenv "XDG_RUNTIME_DIR") (format #f "/run/user/~a" (getuid)))
                     "/hearth/notifications.sock")))

;; The connection is read here rather than as a panel worker: a snapshot with
;; pictures outgrows the panel host's 1 MiB line limit.
(define (panel-worker-specs _state) '())

(define (panel-data _state) '((sensitive . #t)))
(define (panel-nodes state) (sidebar-nodes (panel-ui state)))

(define (disconnect! state)
  (when (control state) (false-if-exception (close-port (control state))))
  (set-control! state #f)
  (set-retry-at! state (+ (panel-monotonic-ms) 1000))
  (set-pending! (panel-ui state) #f)
  (notifications-disconnected! (server (panel-ui state))))

(define (poll-server! state)
  (catch #t
    (lambda ()
      (and (or (control state) (>= (panel-monotonic-ms) (retry-at state)))
           (begin
             (unless (control state)
               (set-control! state (notifications-open-control (socket-path)))
               (set-reader! state (notification-reader (control state))))
             (let drain ((changed? #f) (budget 16))
               (let ((message (and (> budget 0) ((reader state)))))
                 (if message
                     (begin (sidebar-message! (panel-ui state) message)
                            (drain #t (- budget 1)))
                     changed?))))))
    (lambda (key . args)
      (when (memq key '(quit interrupt)) (apply throw key args))
      (let ((was? (control state)))
        (disconnect! state)
        (and was? #t)))))

(define (poll-icons! model)
  (match (job model)
    ((name . running)
     (let ((result (poll-job running)))
       (and result
            (let* ((reply (and (pair? result)
                               (false-if-exception (json-string->scm (car result)))))
                   (image (field reply "icon")))
              (set-job! model #f)
              (set-icons! model (acons name (or (and (list? image) (scaled-image image image-size))
                                                'none)
                                       (icons model)))
              #t))))
    (#f
     (let* ((snapshot (notifications-snapshot (server model)))
            (name (and snapshot
                       (< (length (icons model)) max-icons)
                       (any (lambda (group)
                              (let ((name (any icon-name (cdr group))))
                                (and name (not (assoc name (icons model))) name)))
                            (sidebar-groups snapshot)))))
       (when name
         (catch #t
           (lambda ()
             (set-job! model (cons name (start-job (string-append (panel-bin-directory)
                                                                  "/hearth-desktop")
                                                   (list "hearth-desktop" "--class-icon" name)))))
           (lambda _ (set-icons! model (acons name 'none (icons model))))))
       #f))))

;; How far up from the bottom of the output an open utilities panel reaches.
(define (utilities-foot)
  (let* ((reply (hypr-request "{\"command\":\"status\"}\n" #:line? #t #:timeout-ms 100
                              #:path (string-append (or (getenv "XDG_RUNTIME_DIR") "")
                                                    "/hearth/panel/utilities/control.sock")))
         (status (and reply (false-if-exception (json-string->scm reply)))))
    (match (list (field status "panel") (field status "size"))
      ((#((? real?) (? real? y) (? real?) (? real?)) #((? real?) (? real? height)))
       (max 0 (- height y)))
      (_ #f))))

(define (poll-foot! state now)
  (and (>= (- now (looked-at state)) foot-interval-ms)
       (let ((next (utilities-foot)))
         (set-looked-at! state now)
         (and (not (equal? next (foot (panel-ui state))))
              (begin (set-foot! (panel-ui state) next) #t)))))

(define (panel-tick! state now-ms)
  (let* ((model (panel-ui state))
         (foot? (poll-foot! state now-ms))
         (received? (poll-server! state))
         (icon? (poll-icons! model))
         (minute-now (quotient ((now model)) 60000))
         (aged? (not (eqv? minute-now (minute state)))))
    (set-minute! state minute-now)
    (reap-links!)
    (set-children! state
                   (filter (lambda (pid) (zero? (car (waitpid pid WNOHANG)))) (children state)))
    (or foot? received? icon? aged?)))

(define (panel-viewport! state width height)
  (set-viewport! (panel-ui state) (cons width height)))

(define (send-to state)
  (lambda (request)
    (catch #t
      (lambda ()
        (unless (control state) (error "Notification server disconnected"))
        (ui-write-json! (control state) request))
      (lambda (key . args)
        (when (memq key '(quit interrupt)) (apply throw key args))
        (disconnect! state)))))

(define (panel-activate! state key _send!)
  (sidebar-activate! (panel-ui state) key (send-to state)))

(define (panel-input! state message _channel _epoch _applied _sequence _send!)
  (sidebar-input! (panel-ui state) message (send-to state)))

;; Each drag step redraws, so the next pointer event usually names an older scene.
(define (panel-input-stale? _state message)
  (and (member (field message "event") '("press" "drag" "release" "cancel" "context")) #t))

(define (panel-closed? state) (sidebar-closing? (panel-ui state)))
