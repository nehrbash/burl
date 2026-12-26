(define-module (burl panels sidebar)
  #:declarative? #f
  #:use-module (burl icons)
  #:use-module (burl hypr-ipc)
  #:use-module (burl job)
  #:use-module (burl list-motion)
  #:use-module (burl notification-markup)
  #:use-module (burl panel-kit)
  #:use-module (burl tokens)
  #:use-module ((burl panels notifications)
                #:select (make-notifications-ui notifications-message! notifications-snapshot
                          notifications-disconnected! notifications-open-control
                          notification-reader body-nodes word-budget))
  #:use-module (hearth ui)
  #:use-module (hearth controls)
  #:use-module (hearth theme)
  #:use-module (json)
  #:use-module (ice-9 match)
  #:use-module (srfi srfi-1)
  #:use-module (srfi srfi-9)
  #:use-module (srfi srfi-13)
  #:export (make-sidebar-ui sidebar-message! sidebar-groups sidebar-nodes sidebar-activate!
            sidebar-input! sidebar-step! sidebar-closing? sidebar-expanded time-text notification-icon
            make-panel panel-nodes panel-data panel-activate! panel-input! panel-input-stale?
            panel-tick! panel-viewport! panel-closed? panel-worker-specs))

;; The notification drawer: what is still waiting to be dismissed, grouped by
;; application, newest first.

(define card-width 430)
(define card-gap 8)
(define image-size 42)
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
  (%make-sidebar server expanded drag offsets pending serial status actions viewport foot
                 closing? icons job copy! now clock groups rows exits)
  sidebar?
  (server server)
  (expanded sidebar-expanded set-expanded!)
  (drag drag set-drag!)          ; (KEY X Y DX DY) while a button is held
  (offsets offsets set-offsets!) ; row or group key -> horizontal offset
  (pending pending set-pending!)
  (serial serial set-serial!)
  (status status set-status!)
  (actions actions set-actions!) ; node key -> what it does
  (viewport viewport set-viewport!)
  (foot foot set-foot!)          ; height the utilities panel takes below, or #f
  (closing? sidebar-closing? set-closing!)
  (icons icons set-icons!)       ; icon name -> image or 'none
  (job job set-job!)
  (copy! copy!)
  (now now)
  (clock clock)                  ; monotonic ms, for animations
  (groups group-motion set-group-motion!)
  (rows row-motions)             ; application -> motion
  (exits exits set-exits!))      ; key -> where a swiped one leaves to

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

(define* (make-sidebar-ui #:key (copy! wl-copy!) (now panel-wall-ms) (clock panel-monotonic-ms))
  (let ((server (make-notifications-ui)))
    (notifications-disconnected! server)
    (%make-sidebar server '() #f '() #f 0 #f '() #f #f #f '() #f copy! now
                   clock (make-motion slide-ms) (make-hash-table) '())))

(define (sidebar-message! model message)
  (let ((id (field message "request_id")))
    (notifications-message! (server model) message)
    (when (and (pending model) (equal? id (pending model)))
      (set-pending! model #f)
      (set-status! model (and (not (equal? (field message "status") "ok"))
                              "Action rejected; try again"))
      (set-offsets! model '()))))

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

;; A glyph the font subset lacks falls back to a character any font has.
(define (glyph name fallback)
  (catch #t
    (lambda () (values (icon-text name) (icon-family #f)))
    (lambda _ (values fallback "DejaVu Sans"))))

(define (icon-label key name fallback size color layout)
  (call-with-values (lambda () (glyph name fallback))
    (lambda (text family)
      (list `((key . ,key) (kind . "text") (order . 3) (text . ,text) (font_size . ,size)
              (font_family . ,family) (color . ,color) (layout . ((shrink . 0) ,@layout)))))))

(define (icon-button key name fallback style ink layout)
  (cons `((key . ,key) (kind . "group") (order . 3) (input . #t) (input_role . "button")
          (states . ((hover . ((offset . #(0 -1)))) (pressed . ((offset . #(0 1))))))
          (layout . ((direction . "row") (align . "center") (justify . "center")
                     (padding . #(6 12 6 12)) (shrink . 0) ,@layout))
          (children . ,(vector (string-append key "-icon"))))
        (map (lambda (node) (if (assq 'parent node) node (acons 'parent key node)))
             (append (layout-fill (string-append key "-bg") (theme-color style)
                                  #:states `((focus . ((color . ,(theme-color 'accent))))))
                     (icon-label (string-append key "-icon") name fallback 16 ink '())))))

(define (groove key)
  (layout-column key '((gap . 0) (shrink . 0))
    (list `((key . ,(string-append key "-cut")) (kind . "rect")
            (color . ,(linear (theme-color 'bark) 0.4)) (layout . ((height . 1)))))
    (list `((key . ,(string-append key "-lip")) (kind . "rect")
            (color . ,(linear (theme-color 'primary) 0.12)) (layout . ((height . 1)))))))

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
    (append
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
             (bounds . ,(vector (- c (* 0.2 size)) (- c (* 0.26 size)) (* 0.4 size) (* 0.52 size))))))))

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

(define (group-key app) (format #f "g~a" (string-hash app)))

(define (urgency-of group)
  (fold (lambda (item worst) (max worst (field item "urgency"))) 0 group))

;; The round slot left of a group: its picture, else the application's icon,
;; else a glyph guessed from the summary.
(define (avatar-nodes model key group images?)
  (let* ((urgency (urgency-of group))
         (critical? (= urgency 2))
         (ink (theme-color (if critical? 'on-danger 'text)))
         (fill (theme-color (case urgency ((2) 'danger) ((0) 'surface) (else 'primary-soft))))
         (picture (and images?
                       (any (lambda (item)
                              (and (list? (field item "image"))
                                   (scaled-image (field item "image") image-size)))
                            group)))
         (name (any icon-name group))
         (icon (let ((found (and images? name (assoc-ref (icons model) name))))
                 (and (pair? found) found)))
         (slot (string-append key "-avatar"))
         (child (lambda (node) (acons 'parent slot node)))
         (image-node (lambda (value side)
                       (child `((key . ,(string-append slot "-image")) (kind . "image") (order . 1)
                                (image . ,value)
                                (bounds . ,(vector (/ (- image-size side) 2) (/ (- image-size side) 2)
                                                   side side)))))))
    (append
     (list `((key . ,slot) (kind . "group")
             (layout . ((width . ,image-size) (height . ,image-size) (shrink . 0) (self . "start"))))
           (child `((key . ,(string-append slot "-disc")) (kind . "rect") (color . ,fill)
                    (radius . ,(/ image-size 2))
                    (bounds . ,(vector 0 0 image-size image-size)))))
     (cond (picture (list (image-node picture 32)))
           (icon (list (image-node icon 25)))
           (else
            (call-with-values
                (lambda () (glyph (notification-icon (field (car group) "summary") urgency) "●"))
              (lambda (text family)
                (list (child `((key . ,(string-append slot "-glyph")) (kind . "text") (order . 1)
                               (text . ,text) (font_family . ,family) (font_size . 20)
                               (color . ,ink) (bounds . #(11 9 22 26))))))))))))

(define (row-key id) (format #f "row-~a" id))

;; NODES, a row or group keyed KEY, at its place in PHASE: swiped sideways, or
;; held LIFT away from where the list now puts it.
(define (placed model key nodes phase lift)
  (let* ((x (case phase
              ((leaving) (or (assoc-ref (exits model) key) card-width))
              ((entering) card-width)
              (else (or (assoc-ref (offsets model) key) 0))))
         (held? (and (drag model) (equal? key (car (drag model)))))
         (nodes (faded nodes (not (eq? phase 'shown)) slide-ms)))
    (cons (append `((offset . ,(vector x lift))
                    (transitions . ((offset . ,(if (or held? (not (zero? lift))) 0 slide-ms)))))
                  (car nodes))
          (cdr nodes))))

(define (handle key)
  (layout-fill key #(0.0 0.0 0.0 0.0) #:input? #t #:order 0))

(define (row-nodes model item expanded? add!)
  (let* ((id (field item "id"))
         (key (format #f "row-~a" id))
         (critical? (eqv? 2 (field item "urgency")))
         (ink (theme-color 'text))
         (muted (theme-color (if critical? 'accent 'text-muted)))
         (summary (field item "summary"))
         (body (markup-plain (field item "body") body-limit))
         (small (theme-font-size 'smaller)))
    (if (not expanded?)
         (layout-row key '((gap . 8) (shrink . 0))
           (handle (string-append key "-hit"))
           (layout-text (string-append key "-summary") (clip (one-line summary) 200)
                        #:color ink #:style '((shrink . 1) (max_width . "60%")))
           (layout-text (string-append key "-body") (clip (one-line body) 200)
                        #:color muted #:style '((grow . 1) (shrink . 1) (basis . 0))))
        (let ((button (lambda (suffix name fallback action)
                        (let ((button-key (string-append key suffix)))
                          (add! button-key action)
                          (icon-button button-key name fallback 'surface-raised ink '((grow . 1))))))
              (text (body-nodes (string-append key "-body")
                                (if (string-null? body) "No body here! :/" (field item "body"))
                                (theme-font-size 'normal) muted)))
          (for-each (match-lambda ((node . action) (add! node action))) (cdr text))
          (layout-column key '((gap . 6) (padding . #(12 12 12 12)) (shrink . 0))
            (layout-fill (string-append key "-bg")
                         (theme-color (if critical? 'primary-soft 'surface))
                         #:input? #t)
            (layout-row (string-append key "-head") '((gap . 8))
              (layout-text (string-append key "-summary") (clip summary 400) #:color ink
                           #:overflow "wrap" #:style '((grow . 1) (shrink . 1)))
              (layout-text (string-append key "-time")
                           (time-text (field item "created_at_ms") ((now model)))
                           #:size small #:color (theme-color 'text-muted)
                           #:style '((shrink . 0))))
            (car text)
            (apply layout-row (string-append key "-actions") '((gap . 8) (wrap . #t))
              (append
               (list (button "-close" "close" "×" `(command ((type . "dismiss") (id . ,id)))))
               (if (and (active? item) (eq? #t (field item "actionable")))
                   (map (lambda (action index)
                          (let ((action-key (format #f "~a-action-~a" key index)))
                            (add! action-key `(command ((type . "invoke") (id . ,id)
                                                        (key . ,(field action "key")))))
                            (layout-button action-key (clip (field action "label") 32) #t 'surface-raised
                                           #:layout '((grow . 1)))))
                        (take (items (field item "actions"))
                              (min 4 (length (items (field item "actions")))))
                        (iota 4))
                   '())
               (list (button "-copy" "content_copy" "❐" `(copy ,(field item "body")))))))))))

;; About how tall a row comes out, for closing the list up.
(define (row-height item expanded?)
  (if (not expanded?)
      18
      (let ((body (markup-plain (field item "body") body-limit)))
        (+ 24
           (* 18 (text-lines (field item "summary") 240 13))
           6
           (* 18 (text-lines (if (string-null? body) "-" body) 282 13))
           6
           34))))

(define (rows-of model app)
  (or (hash-ref (row-motions model) app)
      (let ((motion (make-motion slide-ms)))
        (hash-set! (row-motions model) app motion)
        motion)))

;; Anything that came back starts at its place, not where it was swiped to.
(define (unswipe! model keys)
  (set-offsets! model (remove (lambda (entry) (member (car entry) keys)) (offsets model)))
  (set-exits! model (remove (lambda (entry) (member (car entry) keys)) (exits model))))

(define (group-nodes model group images? add!)
  (let* ((app (car group))
         (all (cdr group))
         (key (group-key app))
         (expanded? (and (member app (sidebar-expanded model)) #t))
         (wanted (take all (min (length all) (if expanded? max-rows preview-count))))
         (rows (rows-of model app))
         (came (motion-sync! rows
                             (map (lambda (item) (cons (field item "id") item)) wanted)
                             ((clock model))))
         (entries (motion-list rows))
         (row-gap (if expanded? 4 0))
         (heights (map (lambda (entry) (row-height (motion-value entry) expanded?)) entries))
         (lifts (motion-lifts! rows heights row-gap))
         (critical? (= (urgency-of all) 2))
         (pill-ink (theme-color (if critical? 'on-danger 'text-muted)))
         (pill (string-append key "-pill"))
         (small (theme-font-size 'smaller)))
    (unswipe! model (map row-key came))
    (add! pill `(expand ,app))
    ;; (HEIGHT . NODES)
    (cons
     (+ 24 (max image-size (fold (lambda (height sum) (+ sum row-gap height)) 26 heights)))
     (layout-row key '((gap . 12) (padding . #(12 12 12 12)) (shrink . 0))
       (layout-fill (string-append key "-bg") (theme-color 'surface-raised) #:input? #t)
       (avatar-nodes model key all images?)
       (apply layout-column (string-append key "-column")
              `((grow . 1) (shrink . 1) (basis . 0) (gap . ,row-gap))
         (layout-row (string-append key "-header") '((gap . 8) (align . "center"))
           (layout-text (string-append key "-app") (clip (one-line app) 64) #:size small
                        #:color (theme-color 'text-muted) #:style '((grow . 1) (shrink . 1)))
           (layout-text (string-append key "-time")
                        (time-text (field (car all) "created_at_ms") ((now model)))
                        #:size small #:color (theme-color 'text-muted) #:style '((shrink . 0)))
           (cons `((key . ,pill) (kind . "group") (order . 3) (input . #t) (input_role . "button")
                   (layout . ((direction . "row") (align . "center") (gap . 4)
                              (padding . #(2 8 2 10)) (shrink . 0)))
                   (children . ,(vector (string-append pill "-count")
                                        (string-append pill "-icon"))))
                 (map (lambda (node) (acons 'parent pill node))
                      (append
                       (layout-fill (string-append pill "-bg")
                                    (theme-color (if critical? 'danger 'surface)))
                       (layout-text (string-append pill "-count") (number->string (length all))
                                    #:size small #:color pill-ink)
                       (icon-label (string-append pill "-icon")
                                   (if expanded? "expand_less" "expand_more")
                                   (if expanded? "▴" "▾") 16 pill-ink '())))))
         (map (lambda (entry lift)
                (let ((item (motion-value entry)))
                  (placed model (row-key (motion-key entry))
                          (row-nodes model item expanded? add!)
                          (motion-phase entry) lift)))
              entries lifts))))))

;; The groups' nodes, closing up over what has left; #f when there are none.
(define (list-nodes model snapshot groups add!)
  (if (not snapshot)
      ;; The first list after this appears in place, without sliding in.
      (begin (set-group-motion! model (make-motion slide-ms))
             (hash-clear! (row-motions model))
             #f)
      (let* ((motion (group-motion model))
             (came (motion-sync! motion (map (lambda (group) (cons (car group) group)) groups)
                                 ((clock model))))
             (entries (motion-list motion)))
        (unswipe! model (map group-key came))
        (and (pair? entries)
             (let* ((blocks
                     (parameterize ((word-budget (vector 800)))
                       (map (lambda (entry index)
                              (group-nodes model (motion-value entry) (< index max-images) add!))
                            entries (iota (length entries)))))
                    (lifts (motion-lifts! motion (map car blocks) card-gap)))
               (map (lambda (entry block lift)
                      (placed model (group-key (motion-key entry)) (cdr block)
                              (motion-phase entry) lift))
                    entries blocks lifts))))))

;; The scheme's colours have no "container low": halfway from the lowest to the container.
(define (container-low)
  (list->vector (map (lambda (a b) (/ (+ a b) 2))
                     (vector->list (theme-color 'background))
                     (vector->list (theme-color 'surface)))))

;; The brass frame of Burl's OccultFrame: a line, a fainter one inside it and a
;; diamond in each corner.
(define (dock-frame-nodes)
  (let ((brass (theme-color 'primary)))
    (define (line key inset radius alpha)
      `((key . ,key) (kind . "rect") (order . -1) (color . #(0.0 0.0 0.0 0.0))
        (radius . ,radius) (border . ((width . 1) (color . ,(linear brass alpha))))
        (layout . ((position . "absolute") (left . ,inset) (top . ,inset)
                   (right . ,inset) (bottom . ,inset)))))
    (define (diamond key horizontal vertical)
      `((key . ,key) (kind . "path") (order . -1) (color . ,(linear brass 0.75))
        (bounds . #(0 0 5 5))
        (path . ((commands . #(#("M" 2.5 0) #("L" 5 2.5) #("L" 2.5 5) #("L" 0 2.5) #("Z")))
                 (fill . #t)))
        (layout . ((position . "absolute") (width . 5) (height . 5)
                   (,horizontal . 16) (,vertical . 16)))))
    (list (line "dock-line" 0 dock-radius 0.45)
          (line "dock-inner-line" 6 (- dock-radius 6) 0.14)
          (diamond "dock-mark-tl" 'left 'top) (diamond "dock-mark-tr" 'right 'top)
          (diamond "dock-mark-bl" 'left 'bottom) (diamond "dock-mark-br" 'right 'bottom))))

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

(define (sidebar-nodes model)
  (let* ((actions '())
         (add! (lambda (key action) (set! actions (acons key action actions))))
         (snapshot (notifications-snapshot (server model)))
         (groups (if snapshot (sidebar-groups snapshot) '()))
         (count (fold (lambda (g n) (+ n (length (cdr g)))) 0 groups))
         (shown (take groups (min max-groups (length groups))))
         (brass (theme-color 'primary))
         (height (max 120 (- (if (viewport model) (cdr (viewport model)) 1080)
                             (if (foot model) (+ card-gap (foot model)) (* 2 card-gap)))))
         (message (cond ((not snapshot) "Notification server unavailable")
                        (else (status model))))
         (blocks (list-nodes model snapshot shown add!))
         (nodes
          (layout-column "sidebar-card"
              `((width . ,card-width) (height . ,height) (padding . #(6 6 6 16)) (gap . 12))
            ;; The host draws the drawer's background; this only takes drags.
            (layout-fill "sidebar-bg" #(0.0 0.0 0.0 0.0) #:input? #t #:order -2)
            (layout-column "dock" '((grow . 1) (shrink . 1) (min_height . 0) (padding . 12) (gap . 12))
              (layout-fill "dock-bg" (container-low) #:order -3 #:radius dock-radius)
              (parchment-nodes (- card-width 22 (* 2 grain-inset)) (- height 28 (* 2 grain-inset)))
              (dock-frame-nodes)
              (layout-row "title" '((gap . 4) (padding . 4) (shrink . 0))
                (and (> count 0)
                     (layout-text "title-count" (number->string count) #:color brass
                                  #:size (theme-font-size 'larger) #:style '((shrink . 0))))
                (layout-text "title-text"
                             (cond ((zero? count) "Notifications")
                                   ((= count 1) "notification")
                                   (else "notifications"))
                             #:color brass #:size (theme-font-size 'larger)
                             #:style '((grow . 1) (shrink . 1))))
              (groove "title-groove")
              (and message
                   (layout-text "status" message #:color (theme-color 'danger) #:overflow "wrap"))
              (if (not blocks)
                  (layout-column "empty" '((grow . 1) (justify . "center") (gap . 28))
                    (seal-nodes 84)
                    (layout-text "empty-text" "All up to date!"
                                 #:size (theme-font-size 'extra-large)
                                 #:color (theme-color 'text-muted)
                                 #:style '((self . "center"))))
                  (apply layout-scroll "list" `((grow . 1) (shrink . 1) (min_height . 0) (gap . ,card-gap))
                         blocks))
              (and (> count 0)
                   (begin
                     (add! "clear-all" '(command ((type . "clear_all"))))
                     (icon-button "clear-all" "clear_all" "✕" 'primary-soft (theme-color 'text)
                                  '((position . "absolute") (right . 12) (bottom . 12))))))
            (groove "foot-groove"))))
    (set-actions! model actions)
    (list->vector nodes)))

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
  (unless (eq? expand? (and (member app (sidebar-expanded model)) #t))
    ;; Rows shown or folded away do not animate as arrivals.
    (hash-remove! (row-motions model) app)
    (set-expanded! model (if expand?
                             (cons app (sidebar-expanded model))
                             (delete app (sidebar-expanded model))))))

;; Ends what the last scene started; #t when it has to be drawn again.
(define (sidebar-step! model)
  (let ((now ((clock model))))
    (fold (lambda (motion changed?) (or (motion-step! motion now) changed?))
          #f
          (cons (group-motion model)
                (hash-map->list (lambda (_app motion) motion) (row-motions model))))))

(define (sidebar-activate! model key send)
  (match (assoc-ref (actions model) key)
    (('command command) (command! model command send))
    (('expand app) (toggle! model app (not (member app (sidebar-expanded model)))) #t)
    (('copy text) ((copy! model) text) #t)
    (('link url) (open-link! url))
    (_ #f)))

;; The group or notification a pointer-following node stands for.
(define (drag-target model key)
  (let* ((snapshot (notifications-snapshot (server model)))
         (groups (if snapshot (sidebar-groups snapshot) '())))
    (cond
     ((equal? key "sidebar-bg") '(card))
     ((string-prefix? "row-" key)
      (let* ((id (string->number (car (string-split (substring key 4) #\-))))
             (group (find (lambda (g) (any (lambda (n) (equal? id (field n "id"))) (cdr g))) groups)))
        (and group
             `(row ,(format #f "row-~a" id) ,(car group)
                   ,(find (lambda (n) (equal? id (field n "id"))) (cdr group))))))
     (else
      (let ((group (find (lambda (g) (equal? key (string-append (group-key (car g)) "-bg"))) groups)))
        (and group `(group ,(group-key (car group)) ,(car group))))))))

(define (set-offset! model key value)
  (set-offsets! model (let ((rest (filter (lambda (e) (not (equal? (car e) key))) (offsets model))))
                        (if value (acons key value rest) rest))))

;; Dragging sideways dismisses past a fraction of the width, up or down folds a
;; group, and dragging the drawer itself back to the edge closes it.
(define (sidebar-input! model message send)
  (let ((event (field message "event"))
        (key (field message "key"))
        (x (field message "x"))
        (y (field message "y")))
    (cond
     ((equal? event "context")
      (match (drag-target model key)
        ((or ('row _ app _) ('group _ app))
         (toggle! model app (not (member app (sidebar-expanded model))))
         #t)
        (_ #f)))
     ((equal? event "press")
      (let ((target (drag-target model key)))
        (and target (real? x) (real? y)
             (begin (set-drag! model (list (if (pair? (cdr target)) (cadr target) key)
                                           x y 0 target))
                    #f))))
     ((not (drag model)) #f)
     ((equal? event "cancel")
      (set-offset! model (car (drag model)) #f)
      (set-drag! model #f)
      #t)
     (else
      (match (drag model)
        ((node x0 y0 previous target)
         (let ((dx (if (real? x) (- x x0) previous))
               (dy (if (real? y) (- y y0) 0)))
           (match (cons event target)
             (("drag" 'card)
              (when (> dx close-drag) (set-closing! model #t))
              #f)
             (("drag" kind _ app . rest)
              (cond ((and (> (abs dy) expand-threshold) (> (abs dy) (abs dx)))
                     (toggle! model app (> dy 0))
                     (set-offset! model node #f))
                    (else (set-offset! model node dx)))
              (set-drag! model (list node x0 y0 dx target))
              #t)
             (("release" 'card) (set-drag! model #f) #f)
             (("release" kind _ app . rest)
              (set-drag! model #f)
              (let* ((command
                      (and (>= (abs dx) (* clear-fraction card-width))
                           (if (eq? kind 'group)
                               `((type . "clear_group") (app_name . ,app))
                               (let ((item (car rest)))
                                 `((type . "dismiss") (id . ,(field item "id")))))))
                     (sent? (and command (command! model command send))))
                (when sent?
                  (set-exits! model (acons node (if (> dx 0) card-width (- card-width))
                                           (exits model))))
                (set-offset! model node (and sent? (if (> dx 0) card-width (- card-width))))
                #t))
             (_ #f)))))))))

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
         (moved? (sidebar-step! model))
         (minute-now (quotient ((now model)) 60000))
         (aged? (not (eqv? minute-now (minute state)))))
    (set-minute! state minute-now)
    (reap-links!)
    (set-children! state
                   (filter (lambda (pid) (zero? (car (waitpid pid WNOHANG)))) (children state)))
    (or foot? received? icon? moved? aged?)))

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
