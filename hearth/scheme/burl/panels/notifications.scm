(define-module (burl panels notifications)
  #:declarative? #f
  #:use-module (burl job)
  #:use-module ((burl list-motion) #:select (text-lines))
  #:use-module (burl notification-markup)
  #:use-module (burl osd)
  #:use-module (burl panel-kit)
  #:use-module (burl panel-view)
  #:use-module (burl panels notifications-view)
  #:use-module (hearth ui)
  #:use-module (hearth controls)
  #:use-module (hearth links)
  #:use-module ((hearth theme) #:select (theme-color))
  #:use-module ((hearth view) #:select (row column scroll text divider embed each tint))
  #:use-module (json)
  #:use-module (services)
  #:use-module (ice-9 match)
  #:use-module (ice-9 regex)
  #:use-module (rnrs bytevectors)
  #:use-module (srfi srfi-1)
  #:use-module (srfi srfi-9)
  #:use-module (srfi srfi-13)
  #:export (make-notifications-ui notifications-message! notifications-nodes notifications-data
            notifications-activate! notifications-input! notifications-disconnected!
            notifications-tick! notifications-observation notifications-publish!
            notification-reader run-notifications-ui notifications-snapshot notifications-open-control
            make-commander commander-add! commander-next! commander-reply! commander-reset!
            gesture-start gesture-move gesture-dx gesture-dy gesture-end
            fold-duplicates record-note note-height drag-nodes
            make-art art-poll! notification-copier notification-icon-lookup
            copy-text! reap-copies!))

;;; Snapshot

(define (field value key) (and (list? value) (ui-field value key)))
(define (require value message) (unless value (error message)))
(define (bounded-text? value limit)
  (and (string? value) (<= (bytevector-length (string->utf8 value)) limit)))
(define (uint? value maximum) (and (integer? value) (exact? value) (<= 0 value maximum)))
(define (u64? value) (uint? value 18446744073709551615))
(define (optional? predicate value) (or (eq? value 'null) (predicate value)))
(define (short value length)
  (let ((text (if (string? value) (string-join (string-tokenize value) " ") "Unknown")))
    (if (> (string-length text) length) (string-append (substring text 0 (- length 1)) "…") text)))
(define (now-ms) (let ((now (gettimeofday))) (+ (* 1000 (car now)) (quotient (cdr now) 1000))))
(define (validate-snapshot snapshot)
  (require (and (bounded-text? (field snapshot "epoch") 256) (not (string-null? (field snapshot "epoch")))
                (u64? (field snapshot "revision")) (boolean? (field snapshot "dnd"))
                (boolean? (field snapshot "fullscreen"))) "Invalid notification snapshot identity")
  (let ((manual (field snapshot "fullscreen_manual")) (automatic (field snapshot "fullscreen_automatic"))
        (source (field snapshot "fullscreen_source")) (failure (field snapshot "fullscreen_error")))
    (require (and (boolean? manual) (boolean? automatic)
                  (eq? (field snapshot "fullscreen") (or manual automatic))
                  (member source '("disabled" "available" "unavailable"))
                  (if (equal? source "unavailable")
                      (and automatic (bounded-text? failure 512) (not (string-null? failure)))
                      (eq? failure 'null))
                  (or (not (equal? source "disabled")) (not automatic)))
             "Invalid notification fullscreen state"))
  (for-each
    (lambda (key)
      (let ((records (field snapshot key)))
        (require (and (vector? records) (<= (vector-length records) 100)) "Notification collection exceeds limit")
        (for-each
          (lambda (record)
            (require (and (uint? (field record "id") 4294967295) (> (field record "id") 0)
                          (u64? (field record "revision")) (u64? (field record "created_at_ms"))
                          (uint? (field record "urgency") 2)
                          (optional? (lambda (value) (uint? value 4)) (field record "closed_reason"))) "Invalid notification identity")
            (for-each (lambda (name) (require (bounded-text? (field record name) 4096) "Notification text exceeds limit"))
                      '("app_name" "summary" "app_icon"))
            (require (bounded-text? (field record "body") 16384) "Notification body exceeds limit")
            (for-each (lambda (name) (require (boolean? (field record name)) "Invalid notification flag"))
                      '("resident" "transient" "popup" "actionable"))
            (for-each (lambda (name) (require (optional? (lambda (value) (bounded-text? value 4096)) (field record name))
                                             "Invalid notification optional text")) '("image_path" "desktop_entry" "category"))
            (let ((actions (field record "actions")) (image (field record "image")))
              (require (and (vector? actions) (<= (vector-length actions) 32)) "Notification actions exceed limit")
              (for-each (lambda (action)
                          (require (and (bounded-text? (field action "key") 4096) (bounded-text? (field action "label") 4096))
                                   "Invalid notification action")) (vector->list actions))
              (unless (eq? image 'null)
                (let ((w (field image "width")) (h (field image "height")) (pixels (field image "rgba")))
                  (require (and (uint? w 512) (> w 0) (uint? h 512) (> h 0)
                                (vector? pixels) (<= (vector-length pixels) 1048576)
                                (= (vector-length pixels) (* w h 4))
                                (every (lambda (value) (uint? value 255)) (vector->list pixels))) "Invalid notification image")))))
          (vector->list records)))) '("active" "history"))
  snapshot)

;;; Text

(define (time-text created now)
  (let ((minutes (quotient (max 0 (- now created)) 60000)))
    (cond ((< minutes 1) "now")
          ((< minutes 60) (format #f "~am" minutes))
          ((< minutes 1440) (format #f "~ah" (quotient minutes 60)))
          (else (format #f "~ad" (quotient minutes 1440))))))

(define (notification-glyph-name summary urgency)
  (let ((text (string-downcase (if (string? summary) summary ""))))
    (or (any (match-lambda
               ((word . icon) (and (string-contains text word) icon)))
             '(("reboot" . "restart_alt") ("recording" . "screen_record") ("battery" . "power")
               ("screenshot" . "screenshot_monitor") ("welcome" . "waving_hand")
               ("time" . "schedule") ("a break" . "schedule") ("installed" . "download")
               ("update" . "update") ("unable to" . "deployed_code_alert")
               ("profile" . "person") ("file" . "folder_copy")))
        (if (eqv? urgency 2) "release_alert" "chat"))))

;; ((RECORD ID ...) ...) with repeats of the same message folded into the first.
(define (fold-duplicates records)
  (define (same? a b)
    (every (lambda (name) (equal? (field a name) (field b name))) '("app_name" "summary" "body")))
  (reverse
   (fold (lambda (record groups)
           (let ((at (find (lambda (group) (same? (car group) record)) groups)))
             (if at
                 (map (lambda (group)
                        (if (eq? group at)
                            (append group (list (field record "id")))
                            group))
                      groups)
                 (cons (list record (field record "id")) groups))))
         '()
         records)))

;;; Commands, one at a time: the server refuses any made against an old revision

(define-record-type <commander>
  (%make-commander serial pending queue)
  commander?
  (serial serial set-serial!)
  (pending pending set-pending!)
  (queue queue set-queue!))

(define (make-commander) (%make-commander 0 #f '()))
(define (commander-reset! c) (set-pending! c #f) (set-queue! c '()))
(define (commander-add! c command)
  (when (< (length (queue c)) 100)
    (set-queue! c (append (queue c) (list command)))))
;; The request to send now against SNAPSHOT, or #f.
(define (commander-next! c snapshot)
  (and snapshot (not (pending c)) (pair? (queue c))
       (let ((command (car (queue c))))
         (set-queue! c (cdr (queue c)))
         (set-serial! c (+ 1 (serial c)))
         (set-pending! c (serial c))
         `((request_id . ,(serial c)) (epoch . ,(field snapshot "epoch"))
           (revision . ,(field snapshot "revision")) (command . ,command)))))
;; 'ok or 'rejected when MESSAGE answers the pending request, else #f.
(define (commander-reply! c message)
  (and (pending c) (equal? (field message "request_id") (pending c))
       (begin
         (set-pending! c #f)
         (if (equal? (field message "status") "ok")
             'ok
             (begin (set-queue! c '()) 'rejected)))))

;;; Gestures

(define (gesture-start x y) (vector x y 0 0 #f))
(define (gesture-move g x y)
  (let ((dx (- x (vector-ref g 0))) (dy (- y (vector-ref g 1))))
    (vector (vector-ref g 0) (vector-ref g 1) dx dy
            (or (vector-ref g 4) (> (abs dx) 4) (> (abs dy) 4)))))
(define (gesture-dx g) (vector-ref g 2))
(define (gesture-dy g) (vector-ref g 3))
(define (gesture-moved? g) (vector-ref g 4))
;; 'left or 'right past THRESHOLD of WIDTH, 'snap for a shorter drag, else 'click.
(define (gesture-end g width threshold)
  (cond ((>= (abs (gesture-dx g)) (* width threshold)) (if (< (gesture-dx g) 0) 'left 'right))
        ((gesture-moved? g) 'snap)
        (else 'click)))

;;; Images and icons

(define (preview-image image limit)
  (let* ((width (field image "width")) (height (field image "height"))
         (scale (min 1 (/ limit (max width height))))
         (w (max 1 (inexact->exact (floor (* width scale)))))
         (h (max 1 (inexact->exact (floor (* height scale)))))
         (source (field image "rgba")) (pixels (make-vector (* w h 4))))
    (do ((y 0 (+ y 1))) ((= y h))
      (do ((x 0 (+ x 1))) ((= x w))
        (let ((from (* 4 (+ (* (quotient (* y height) h) width) (quotient (* x width) w))))
              (to (* 4 (+ (* y w) x))))
          (do ((channel 0 (+ channel 1))) ((= channel 4))
            (vector-set! pixels (+ to channel) (vector-ref source (+ from channel)))))))
    `((width . ,w) (height . ,h) (rgba . ,pixels))))

;; NAME -> a handle for `lookup-poll`, or #f.
(define (lookup-start name)
  (false-if-exception
   (start-job (string-append (panel-bin-directory) "/hearth-desktop")
              (list "hearth-desktop" "--class-icon" name))))
(define (lookup-poll job)
  (let ((result (poll-job job)))
    (and result
         (let ((icon (and (pair? result)
                          (field (false-if-exception (json-string->scm (car result))) "icon"))))
           (if (and (list? icon) (field icon "rgba")) icon 'none)))))

;; (START . POLL); a parameter so tests look nothing up.
(define notification-icon-lookup (make-parameter (cons lookup-start lookup-poll)))

;; Downscaled pictures and themed icons, both bounded.
(define-record-type <art>
  (%make-art images icons queue job)
  art?
  (images art-images)
  (icons art-icons)
  (queue art-queue set-art-queue!)
  (job art-job set-art-job!))

(define max-cached 200)
(define max-scene-images 16)

(define (make-art) (%make-art (make-hash-table) (make-hash-table) '() #f))

(define (art-picture art record)
  (let ((image (field record "image"))
        (key (list (field record "id") (field record "revision"))))
    (and (list? image)
         (or (hash-ref (art-images art) key)
             (let ((small (preview-image image 48)))
               (when (>= (hash-count (const #t) (art-images art)) max-cached)
                 (hash-clear! (art-images art)))
               (hash-set! (art-images art) key small)
               small)))))

(define (icon-names record)
  (filter (lambda (name)
            (and (string? name) (not (string-null? name)) (not (string-index name #\/))
                 (not (string-prefix? "-" name)) (< (string-length name) 128)))
          (list (field record "desktop_entry") (field record "app_icon"))))

(define (art-icon art record)
  (any (lambda (name)
         (match (hash-ref (art-icons art) name)
           (#f
            (when (< (hash-count (const #t) (art-icons art)) max-cached)
              (hash-set! (art-icons art) name 'pending)
              (set-art-queue! art (append (art-queue art) (list name))))
            #f)
           ((? list? icon) icon)
           (_ #f)))
       (icon-names record)))

;; Advances icon lookups; #t when one arrived.
(define (art-poll! art)
  (match (art-job art)
    ((name . handle)
     (let ((found ((cdr (notification-icon-lookup)) handle)))
       (and found
            (begin
              (set-art-job! art #f)
              (hash-set! (art-icons art) name
                         (if (list? found) (preview-image found 32) 'none))
              #t))))
    (#f
     (when (pair? (art-queue art))
       (let* ((name (car (art-queue art)))
              (handle ((car (notification-icon-lookup)) name)))
         (set-art-queue! art (cdr (art-queue art)))
         (if handle
             (set-art-job! art (cons name handle))
             (hash-set! (art-icons art) name 'none))))
     #f)))

;;; Clipboard

(define (wl-copy text)
  (catch #t
    (lambda ()
      (let ((ends (pipe)) (null (open-file "/dev/null" "r+")))
        (let ((pid (spawn "wl-copy" '("wl-copy") #:search-path? #t
                          #:input (car ends) #:output null #:error null)))
          (close-port (car ends))
          (close-port null)
          (set-port-encoding! (cdr ends) "UTF-8")
          (display text (cdr ends))
          (close-port (cdr ends))
          pid)))
    (lambda _ #f)))

;; TEXT -> the copying process's id, or #f.
(define notification-copier (make-parameter wl-copy))
(define copies '())
(define (copy-text! text)
  (let ((pid ((notification-copier) text)))
    (when (integer? pid) (set! copies (cons pid copies)))
    (and pid #t)))
(define (reap-copies!)
  (set! copies (filter (lambda (pid)
                         (false-if-exception (zero? (car (waitpid pid WNOHANG)))))
                       copies)))

;;; Cards

;; About how tall a popup card comes out, for the space a closed one keeps.
(define (note-height record expanded?)
  (let* ((body (markup-plain (field record "body") 1024))
         (summary (short (field record "summary") 160))
         (lines (lambda (text width size line) (* line (text-lines text width size))))
         (content
          (if expanded?
              (+ 17 4
                 (max 26 (lines summary 170 14 19))
                 (if (string-null? body) 0 (+ 4 (lines body 314 12 17)))
                 4 28)
              (+ 26 (if (string-null? body) 0 (+ 4 17))))))
    (+ 24 (max 42 content))))

(define (action-label action)
  (let ((label (field action "label")))
    (if (and (string? label) (not (string-null? label))) (short label 24) "Open")))

;; (PICTURE ICON GLYPH FAMILY) of RECORD's round picture.
(define (art-spec art record images?)
  (let ((found (glyph (notification-glyph-name (field record "summary") (field record "urgency"))))
        (name (string-trim-both (field record "app_name"))))
    (list (and images? (art-picture art record))
          (and images? (art-icon art record))
          (or found (if (string-null? name) "!" (string-upcase (substring name 0 1))))
          (if found "Burl Icons" "Iosevka Aile"))))

;; The note (burl panels notifications-view) draws of RECORD.
(define* (record-note art record #:key (count 1) (actionable? (field record "actionable"))
                      (images? #t))
  (let* ((preview (markup-plain (field record "body") 1024))
         (actions (if actionable? (vector->list (field record "actions")) '())))
    (list (short (field record "app_name") 64)
          (short (if (> count 1)
                     (format #f "~a  ×~a" (field record "summary") count)
                     (field record "summary"))
                 160)
          (time-text (field record "created_at_ms") (now-ms))
          (short preview 160)
          (field record "body")
          (map (lambda (action) (cons (field action "key") (action-label action)))
               (take actions (min 4 (length actions))))
          (field record "urgency")
          (art-spec art record images?))))

;; NODES with each card shifted by what OFFSET-OF says of its action: a number, or #f for no card.
(define (drag-nodes nodes drawing offset-of ms)
  (list->vector
   (map (lambda (node)
          (let* ((action (panel-view-action drawing (assq-ref node 'key)))
                 (dx (and action (offset-of action))))
            (if dx
                (cons* `(offset . ,(vector dx 0))
                       `(transitions . ((offset . ,ms) ,@(or (assq-ref node 'transitions) '())))
                       (alist-delete 'transitions (alist-delete 'offset node)))
                node)))
        (vector->list nodes))))

;;; Notification centre

(define center-width 460)
(define group-width 412)
(define item-width 340)
(define max-groups 30)
(define max-expanded-items 40)
(define copied-ms 3000)

(define-record-type <notifications-ui>
  (%make-model settings snapshot connected commander art expanded hidden gesture swiped copied
               status minute drawing)
  notifications-ui?
  (settings settings)
  (snapshot snapshot set-snapshot!) (connected connected? set-connected!)
  (commander commander)
  (art art)
  ;; application names whose group is open
  (expanded expanded set-expanded!)
  ;; ids swiped away here; the server cannot forget a single past notification
  (hidden hidden set-hidden!)
  ;; (TARGET . GESTURE) or #f, TARGET being (group APP) or (item ID)
  (gesture gesture set-gesture!)
  ;; (TARGET . DX) let go past the threshold, held there until the server answers
  (swiped swiped set-swiped!)
  ;; (ID . UNTIL) or #f
  (copied copied set-copied!)
  (status status set-status!)
  (minute minute set-minute!)
  (drawing drawing))

(define* (make-notifications-ui #:key (settings (read-shell-settings)))
  (%make-model settings #f #f (make-commander) (make-art) '() '() #f #f #f
               "Waiting for notification server" 0 (make-panel-view)))

(define (notifications-snapshot model) (and (connected? model) (snapshot model)))
(define (notifications-data model) `((sensitive . #t) (service . "notifications") (connected . ,(connected? model))))
(define (notifications-disconnected! model)
  (set-connected! model #f) (commander-reset! (commander model)) (set-gesture! model #f)
  (set-swiped! model #f)
  (set-status! model "Server disconnected; pending action outcome unknown"))

(define (flush! model send)
  (let ((request (and send (commander-next! (commander model) (notifications-snapshot model)))))
    (when request (send request))))

(define* (notifications-message! model message #:optional send)
  (let ((next (field message "snapshot")))
    (when next
      (validate-snapshot next)
      (let ((same-epoch? (and (snapshot model)
                              (equal? (field next "epoch") (field (snapshot model) "epoch")))))
        (when same-epoch?
          (require (>= (field next "revision") (field (snapshot model) "revision")) "Stale notification snapshot"))
        (unless (and (connected? model) same-epoch?)
          (commander-reset! (commander model))
          (set-hidden! model '())
          (set-status! model "")))
      (set-snapshot! model next) (set-connected! model #t)
      (set-swiped! model #f))
    (case (commander-reply! (commander model) message)
      ((ok) (set-status! model ""))
      ((rejected)
       ;; Whatever was hidden ahead of the answer is still there.
       (set-hidden! model '())
       (set-swiped! model #f)
       (set-status! model "Action rejected; try again")))
    (flush! model send)))

(define (records model section)
  (let ((value (and (snapshot model) (field (snapshot model) section))))
    (if (vector? value) (vector->list value) '())))

;; Everything not yet closed by the user or its application; expiry keeps it.
(define (listed model)
  (sort (remove (lambda (record) (memv (field record "id") (hidden model)))
                (append (records model "active")
                        (remove (lambda (record) (memv (field record "closed_reason") '(2 3)))
                                (records model "history"))))
        (lambda (a b) (> (field a "created_at_ms") (field b "created_at_ms")))))

;; ((APP RECORD ...) ...), newest application first.
(define (grouped records)
  (map (lambda (app)
         (cons app (filter (lambda (r) (equal? app (field r "app_name"))) records)))
       (delete-duplicates (map (lambda (r) (field r "app_name")) records))))

(define (seal key)
  (define (at angle r)
    (list (+ 42 (* r (cos angle))) (+ 42 (* r (sin angle)))))
  (define (ring suffix size width)
    (line suffix (vector (- 42 (/ size 2)) (- 42 (/ size 2)) size size) (circle-commands size) width))
  (define brass
    (match (theme-color 'primary) (#(r g b _) (vector r g b 0.6))))
  ;; `path-node` converts from sRGB, and theme colours are linear already.
  (define (line suffix bounds commands width)
    (let ((node (path-node (string-append key suffix) bounds commands #(0 0 0 0)
                           #:stroke width #:extra `((parent . ,key)))))
      (acons 'color brass (alist-delete 'color node))))
  (cons `((key . ,key) (kind . "group") (layout . ((width . 84) (height . 84) (self . "center") (shrink . 0))))
        (append
         (list (ring "-outer" 80 1.5) (ring "-middle" 56 1) (ring "-inner" 18 1.5))
         (map (lambda (i)
                (let ((angle (* i (/ (acos -1) 6))))
                  (line (format #f "-ray-~a" i) (vector 0 0 84 84)
                        (vector (apply vector "M" (at angle 30)) (apply vector "L" (at angle 37)))
                        1)))
              (iota 12)))))

(define (group-views model groups preview)
  (let ((budget max-expanded-items) (images 0)
        (active (map (lambda (r) (field r "id")) (records model "active"))))
    (map (match-lambda
           ((app . records)
            (let* ((open? (and (member app (expanded model)) #t))
                   (shown (take records (min (if open? budget preview) (length records))))
                   (lead (or (find (lambda (r) (list? (field r "image"))) records) (car records))))
              (when open? (set! budget (- budget (length shown))))
              (set! images (+ images 1))
              (list app (length records)
                    (any (lambda (r) (eqv? 2 (field r "urgency"))) records)
                    (time-text (field (car records) "created_at_ms") (now-ms))
                    (list (art-spec (art model) lead (<= images max-scene-images))
                          (field lead "urgency"))
                    open?
                    (map (lambda (record)
                           (let ((id (field record "id")))
                             ;; A new revision is a new item, so a press on the old one is lost.
                             (list (format #f "~a-~a" id (field record "revision"))
                                   id
                                   (record-note (art model) record #:images? #f
                                                #:actionable? (and (memv id active)
                                                                   (field record "actionable")))
                                   (eqv? id (and=> (copied model) car)))))
                         shown)))))
         groups)))

(define (notifications-nodes model)
  (let* ((state (snapshot model))
         (items (listed model))
         (count (length items))
         (groups (grouped items))
         (groups (group-views model (take groups (min max-groups (length groups)))
                              (setting (settings model) 3 "notifs" "groupPreviewNum")))
         (dnd? (and state (field state "dnd")))
         (paused? (and state (field state "fullscreen_manual")))
         ;; Commands are keyed by it: a change of state cancels a press on an old one.
         (stamp (if state (format #f "~a ~a" (field state "epoch") (field state "revision")) ""))
         (command (lambda (label action tone)
                    (chip (and (connected? model) action) #:label label #:tone tone))))
    (drag-nodes
     (panel-view-nodes!
      (drawing model) "notifications-panel"
      (column #:width center-width #:max-height 760 #:pad 24 #:gap 8
        (row #:gap 6 #:align "center"
          (and (> count 0) (text count #:size 'larger #:tone 'primary))
          (text (cond ((zero? count) "Notifications") ((= count 1) "notification") (else "notifications"))
                #:size 'larger #:tone 'primary #:grow 1)
          (each (at (list stamp) #:key at)
            (row #:gap 6
              (command (if dnd? "DND on" "DND off") (list 'dnd (not dnd?))
                       (if dnd? 'primary 'primary-soft))
              (command (if paused? "Paused" "Pause") (list 'pause (not paused?))
                       (if paused? 'primary 'primary-soft)))))
        (divider (tint 'primary 0.3))
        (and (not (string-null? (status model)))
             (text (status model) #:size 'smaller #:tone 'text-muted))
        ;; The same rule the toasts follow.
        (and state
             (or paused?
                 (and (field state "fullscreen")
                      (equal? "off" (setting (settings model) "on" "notifs" "fullscreen"))))
             (text (if (equal? (field state "fullscreen_source") "unavailable")
                       "Popups paused (safe fallback: compositor unavailable)"
                       "Popups paused")
                   #:size 'smaller #:tone 'text-muted))
        ;; Always there, so that the last group can fade out of it.
        (scroll #:gap 8 #:shrink 1 #:min-height 0
          (each (group groups #:key (car group))
            (apply group-card group))
          (and (null? groups)
               (column #:gap 24 #:pad 40 #:align "center"
                 (embed (seal "seal") #:width 84 #:height 84 #:self "center" #:shrink 0)
                 (text "All up to date!" #:size 'large #:tone 'text-muted))))
        (and (> count 0)
             (each (at (list stamp) #:key at)
               (row #:justify "end" (command "Clear all" '(clear-all) 'primary-soft))))))
     (drawing model)
     (lambda (action)
       (match action
         (((or 'group 'item) _)
          (cond ((gesture model)
                 => (match-lambda ((target . g) (if (equal? target action) (gesture-dx g) 0))))
                ((swiped model)
                 => (match-lambda ((target . dx) (if (equal? target action) dx 0))))
                (else 0)))
         (_ #f)))
     (if (gesture model) 0 200))))

;;; Panel input

(define (record-of model id)
  (find (lambda (r) (eqv? id (field r "id")))
        (append (records model "active") (records model "history"))))

(define (request! model command send)
  (commander-add! (commander model) command)
  (flush! model send))

(define (set-open! model app open?)
  (set-expanded! model (if open?
                           (if (member app (expanded model)) (expanded model) (cons app (expanded model)))
                           (delete app (expanded model)))))

(define (dismiss! model id send)
  ;; A past notification gets no newer state to leave the list by.
  (unless (any (lambda (r) (eqv? id (field r "id"))) (records model "active"))
    (set-hidden! model (cons id (hidden model))))
  (request! model `((type . "dismiss") (id . ,id)) send))

(define (perform! model action send)
  (and (connected? model)
       (match action
         (('toggle app) (set-open! model app (not (member app (expanded model)))) #t)
         (('close id) (dismiss! model id send) #t)
         (('invoke id key) (request! model `((type . "invoke") (id . ,id) (key . ,key)) send) #t)
         (('copy id)
          (let ((record (record-of model id)))
            (when (and record (copy-text! (field record "body")))
              (set-copied! model (cons id (+ (panel-monotonic-ms) copied-ms))))
            #t))
         (('dnd value) (request! model `((type . "set_dnd") (value . ,value)) send) #t)
         (('pause value) (request! model `((type . "set_fullscreen") (value . ,value)) send) #t)
         (('clear-all) (request! model '((type . "clear_all")) send) #t)
         (_ #f))))

;; KEY is a node that was pressed.
(define (notifications-activate! model key send)
  (panel-view-event! (drawing model) key (lambda (action _) (perform! model action send))))

(define (target-app model target)
  (match target
    (('group app) app)
    (('item id) (and=> (record-of model id) (lambda (r) (field r "app_name"))))))

(define (gesture-event! model target message send)
  (let ((event (field message "event")) (x (field message "x")) (y (field message "y")))
    (match (list event target)
      (("press" ((or 'group 'item) _))
       (set-gesture! model (cons target (gesture-start x y)))
       #t)
      (("context" ((or 'group 'item) _))
       (let ((app (target-app model target)))
         (and app (begin (set-open! model app (not (member app (expanded model)))) #t))))
      (((or "drag" "release" "cancel") _)
       (match (gesture model)
         ((held . g)
          (and (equal? held target)
               (let ((g (if (equal? event "cancel") g (gesture-move g x y)))
                     (app (target-app model held)))
                 (cond
                  ((equal? event "drag")
                   (set-gesture! model (cons held g))
                   (when (and app (> (abs (gesture-dy g))
                                     (setting (settings model) 20 "notifs" "expandThreshold")))
                     (set-open! model app (positive? (gesture-dy g)))))
                  (else
                   (set-gesture! model #f)
                   (when (and (equal? event "release")
                              (memq (gesture-end g (if (eq? (car held) 'group) group-width item-width)
                                                 (setting (settings model) 0.3 "notifs" "clearThreshold"))
                                    '(left right)))
                     (set-swiped! model (cons held (gesture-dx g)))
                     (match held
                       (('group app) (request! model `((type . "clear_group") (app_name . ,app)) send))
                       (('item id) (dismiss! model id send))))))
                 #t)))
         (#f #f)))
      (_ #f))))

(define (notifications-input! model message epoch applied sequence send)
  (let ((event (field message "event"))
        (seq (field message "seq"))
        (key (field message "key")))
    (and (equal? (field message "type") "input") (equal? (field message "channel") "notifications")
         (equal? (field message "epoch") epoch)
         (string? key) (exact-integer? seq) (<= seq sequence)
         (cond ((or (equal? event "activate") (control-key-activate? message))
                (and (= seq applied sequence)
                     (let ((link (field message "link")))
                       (if link
                           (open-link! link)
                           (notifications-activate! model key send))
                       #t)))
               (else (panel-view-event! (drawing model) message
                                        (lambda (target message)
                                          (gesture-event! model target message send))))))))

;; #t when the view changed with time.
(define (notifications-tick! model now)
  (reap-copies!)
  (reap-links!)
  (let ((icon? (art-poll! (art model)))
        (expired? (and (copied model) (>= now (cdr (copied model)))))
        (minute-now (quotient (now-ms) 60000)))
    (when expired? (set-copied! model #f))
    (let ((turned? (not (= minute-now (minute model)))))
      (set-minute! model minute-now)
      (or icon? expired? turned?))))

;;; Published observation

(define (image-description record)
  (let ((image (field record "image")))
    `((kind . ,(cond ((list? image) "rgba") ((string? (field record "image_path")) "path")
                     ((not (string-null? (field record "app_icon"))) "icon") (else "none")))
      (width . ,(if (list? image) (field image "width") 'null))
      (height . ,(if (list? image) (field image "height") 'null)))))
(define (notification-preview record)
  `((id . ,(field record "id")) (revision . ,(field record "revision"))
    (app_name . ,(short (field record "app_name") 64))
    (summary . ,(short (field record "summary") 128)) (body . ,(short (field record "body") 256))
    (text_truncated . ,(or (> (string-length (field record "app_name")) 64)
                           (> (string-length (field record "summary")) 128) (> (string-length (field record "body")) 256)))
    (urgency . ,(field record "urgency")) (resident . ,(field record "resident"))
    (popup . ,(field record "popup")) (actionable . ,(field record "actionable"))
    (created_at_ms . ,(field record "created_at_ms")) (closed_reason . ,(field record "closed_reason"))
    (action_count . ,(vector-length (field record "actions"))) (image . ,(image-description record))))
(define (notifications-observation snapshot timestamp)
  (validate-snapshot snapshot)
  (let* ((active (vector->list (field snapshot "active"))) (history (vector->list (field snapshot "history")))
         (keep (lambda (record) (not (field record "transient"))))
         (durable-active (filter keep active)) (durable-history (filter keep history))
         (shown-active (take durable-active (min 32 (length durable-active))))
         (shown-history (take durable-history (min (- 32 (length shown-active)) (length durable-history)))))
    `((version . 1) (service . "notifications") (status . "available") (observed_at_ms . ,timestamp) (error . null)
      (state . ((epoch . ,(field snapshot "epoch")) (revision . ,(field snapshot "revision"))
                (dnd . ,(field snapshot "dnd")) (fullscreen . ,(field snapshot "fullscreen"))
                (fullscreen_manual . ,(field snapshot "fullscreen_manual"))
                (fullscreen_automatic . ,(field snapshot "fullscreen_automatic"))
                (fullscreen_source . ,(field snapshot "fullscreen_source"))
                (fullscreen_error . ,(if (equal? (field snapshot "fullscreen_source") "unavailable")
                                         "Fullscreen source unavailable; safe suppression enabled" 'null))
                (active . ,(list->vector (map notification-preview shown-active)))
                (history . ,(list->vector (map notification-preview shown-history)))
                (withheld_transient_count . ,(- (+ (length active) (length history)) (+ (length durable-active) (length durable-history))))
                (dropped_count . ,(- (+ (length durable-active) (length durable-history)) (+ (length shown-active) (length shown-history)))))))))
(define* (notifications-publish! observation #:key command)
  (let ((envelope (json-string->scm (scm->json-string observation))))
    (if command (hearth-service-publish! envelope #:command command)
        (hearth-service-publish! envelope))))

;;; Server connection

(define (notification-reader socket)
  (let ((pending (make-bytevector 0)) (limit (+ (* 4 1024 1024) 1024)))
    (lambda ()
      (let read-next ()
        (let ((newline (let loop ((i 0))
                         (and (< i (bytevector-length pending))
                              (if (= (bytevector-u8-ref pending i) 10) i (loop (+ i 1)))))))
          (cond
            (newline
             (require (<= newline limit) "Notification frame exceeds 4 MiB")
             (let ((line (make-bytevector newline)) (rest (make-bytevector (- (bytevector-length pending) newline 1))))
               (bytevector-copy! pending 0 line 0 newline)
               (bytevector-copy! pending (+ newline 1) rest 0 (bytevector-length rest)) (set! pending rest)
               (let ((text (utf8->string line)))
                 (require (equal? line (string->utf8 text)) "Invalid notification UTF-8")
                 (call-with-input-string text
                   (lambda (port)
                     (let ((value (json->scm port)))
                       (require (eof-object? (read-char port)) "Trailing notification JSON") value))))))
            ((null? (car (select (list socket) '() '() 0))) #f)
            (else
             (let* ((bytes (make-bytevector 8192)) (count (recv! socket bytes)))
               (require (> count 0) "Notification server disconnected")
               (require (<= (+ count (bytevector-length pending)) (+ limit 8192)) "Notification frame exceeds 4 MiB")
               (let ((next (make-bytevector (+ count (bytevector-length pending)))))
                 (bytevector-copy! pending 0 next 0 (bytevector-length pending))
                 (bytevector-copy! bytes 0 next (bytevector-length pending) count) (set! pending next)))
             (read-next))))))))
(define (notifications-open-control path) (open-control path))
(define (open-control path)
  (let ((socket (socket AF_UNIX SOCK_STREAM 0)))
    (catch #t
      (lambda ()
        (fcntl socket F_SETFL (logior O_NONBLOCK (fcntl socket F_GETFL)))
        (connect socket AF_UNIX path)
        (ui-write-json! socket '((request_id . 0) (command . ((type . "subscribe"))))) socket)
      (lambda (key . arguments) (close-port socket) (apply throw key arguments)))))

(define (run-publisher path)
  (let ((socket #f) (read-message #f) (last-observed 'null))
    (define (unavailable reason)
      (catch #t
        (lambda () (notifications-publish!
                     `((version . 1) (service . "notifications") (status . "unavailable")
                       (observed_at_ms . ,(now-ms)) (state . null) (error . ,reason))))
        (lambda _ (display "Notification observation publication failed\n" (current-error-port)))))
    (dynamic-wind
      (lambda () #t)
      (lambda ()
        (let loop ()
          (catch #t
            (lambda ()
              (unless socket (set! socket (open-control path)) (set! read-message (notification-reader socket)))
              (let drain ()
                (let ((message (read-message)))
                  (when message
                    (when (field message "snapshot")
                      (let ((observation (notifications-observation (field message "snapshot") (now-ms))))
                        (set! last-observed observation)
                        (notifications-publish! observation)))
                    (drain))))
              (when (and (null? (car (select (list socket) '() '() 5))) (list? last-observed))
                (notifications-publish! last-observed)))
            (lambda (key . arguments)
              (when (memq key '(quit interrupt)) (apply throw key arguments))
              (when socket (close-port socket)) (set! socket #f) (set! last-observed 'null)
              (unavailable "Notification server unavailable") (select '() '() '() 1)))
          (loop)))
      (lambda () (when socket (close-port socket)) (unavailable "Notification publisher stopped")))))

(define (run-notifications-ui renderer path)
  (let ((model (make-notifications-ui)) (control #f) (read-message #f) (connection #f) (dirty? #t))
    (define (send value) (require control "Notification server disconnected") (ui-write-json! control value))
    (dynamic-wind
      (lambda () #t)
      (lambda ()
        (let loop ()
          (catch #t
            (lambda ()
              (unless control (set! control (open-control path)) (set! read-message (notification-reader control)))
              (let drain ()
                (let ((message (read-message)))
                  (when message (notifications-message! model message send) (set! dirty? #t) (drain)))))
            (lambda (key . arguments)
              (when (memq key '(quit interrupt)) (apply throw key arguments))
              (when control (close-port control)) (set! control #f)
              (notifications-disconnected! model) (set! dirty? #t)))
          (when (notifications-tick! model (panel-monotonic-ms)) (set! dirty? #t))
          (catch #t
            (lambda ()
              (unless connection
                (set! connection (make-ui-client renderer "notifications" (notifications-nodes model)
                                                 (notifications-data model)))
                (ui-connect! connection) (set! dirty? #f))
              (let drain ()
                (let ((message (ui-receive connection #:timeout 0)))
                  (when message
                    (when (and (equal? (field message "type") "ack") (equal? (field message "status") "rejected"))
                      (error "Renderer rejected notification scene"))
                    (when (notifications-input! model message (ui-epoch connection) (ui-applied-seq connection)
                                                (ui-seq connection) send)
                      (set! dirty? #t))
                    (drain))))
              (when dirty?
                (ui-sync! connection (notifications-nodes model) #:data (notifications-data model))
                (set! dirty? #f)))
            (lambda (key . arguments)
              (when (memq key '(quit interrupt)) (apply throw key arguments))
              (when connection (ui-close! connection)) (set! connection #f)
              (when control (close-port control)) (set! control #f)
              (notifications-disconnected! model) (set! dirty? #t)))
          (select (append (if control (list control) '()) (if (and connection (ui-port connection)) (list (ui-port connection)) '()))
                  '() '() (if (and control connection) 0 1) 100000)
          (loop)))
      (lambda () (when control (close-port control)) (when connection (ui-close! connection))))))

(when (string-suffix? "scheme/burl/panels/notifications.scm" (car (command-line)))
  (sigaction SIGPIPE SIG_IGN)
  (sigaction SIGTERM (lambda (_) (throw 'quit 0)))
  (sigaction SIGINT (lambda (_) (throw 'quit 0)))
  (match (cdr (command-line))
    (("--publish" control) (run-publisher control))
    ((renderer control) (run-notifications-ui renderer control))
    (_ (display "Usage: guile -L scheme scheme/burl/panels/notifications.scm RENDERER CONTROL | --publish CONTROL\n" (current-error-port)) (exit 2))))

;;; Panel hooks for (hearth panel-host)

(export make-panel panel-nodes panel-data panel-message! panel-activate! panel-worker-specs panel-input!
        panel-input-stale? panel-tick!)
(define (notifications-socket-path)
  (or (getenv "HEARTH_NOTIFICATIONS_SOCKET")
      (let ((runtime (or (getenv "XDG_RUNTIME_DIR") (format #f "/run/user/~a" (getuid)))))
        (string-append runtime "/hearth/notifications.sock"))))
(define (make-panel _name)
  (let ((model (make-notifications-ui)))
    (notifications-disconnected! model)
    model))
(define (panel-nodes model) (notifications-nodes model))
(define (panel-data model) (notifications-data model))
(define (panel-worker-specs _model)
  (list `((name . "notifications") (socket . ,(notifications-socket-path)))))
(define (panel-message! model _worker message send!)
  (if (equal? (panel-field message "type") "unavailable")
      (notifications-disconnected! model)
      (notifications-message! model message (panel-send-to send! "notifications")))
  #t)
(define (panel-activate! model key send!)
  (notifications-activate! model key (panel-send-to send! "notifications"))
  #t)
(define (panel-input! model message channel epoch applied sequence send!)
  (and (panel-desktop-input? message channel)
       (notifications-input! model (panel-replace-channel message "notifications") epoch
                             applied sequence (panel-send-to send! "notifications"))))
;; A drag redraws continually, so its own events are usually a scene behind.
(define (panel-input-stale? _model message)
  (and (member (panel-field message "event") '("press" "drag" "release" "cancel")) #t))
(define (panel-tick! model now) (notifications-tick! model now))
