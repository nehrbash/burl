(define-module (burl panels utilities-view)
  #:pure
  #:use-module (hearth pure)
  #:use-module (hearth view)
  #:use-module ((burl panels capture-view) #:select (record-modes))
  #:export (utilities-view))

;; A card's content starts 20 in from its edge, clear of the filigree.
(define width 430)
(define inner 410)
(define content 370)
(define shot-width 180)
(define shot-height 101)
(define shot-gap 10)

;; ID -> (LABEL ACTIVE-ICON INACTIVE-ICON)
(define faces
  '(("wifi" "Wi-Fi" "wifi" "wifi_off")
    ("bluetooth" "Bluetooth" "bluetooth" "bluetooth_disabled")
    ("mic" "Microphone" "mic" "mic_off")
    ("mouseAcceleration" "Mouse acceleration" "mouse" "mouse")
    ("gameMode" "Performance mode" "rocket_launch" "rocket_launch")
    ("breakReminders" "Break reminders" "timer" "timer_off")
    ("clockInReminders" "Clock-in reminders" "work" "work_off")
    ("dnd" "Do not disturb" "do_not_disturb_on" "do_not_disturb_off")
    ("vpn" "VPN" "key" "key")
    ("keepAwake" "Keep awake" "coffee" "coffee")
    ("focusMode" "Focus mode" "center_focus_strong" "center_focus_strong")))

;; #t as the pointer comes to a control, #f as it goes, 'other for the rest.
(define (pointed event)
  (match (assoc-ref event "event")
    ("hover_enter" #t)
    ("hover_leave" #f)
    (_ 'other)))

;; An input action that tells TELL whether the pointer is on the control.
(define (hovering tell)
  (lambda (event)
    (let ((on (pointed event)))
      (and (boolean? on) (begin (tell on) #t)))))

;; Which NAME the pointer is on, CURRENT having been, once it came to or left NAME.
(define (held current name on)
  (cond (on name) ((equal? current name) #f) (else current)))

(define-component (tool glyph action #:key (side 34) (fill 'surface) (tone 'text) tip watch)
  (with-state ((over? #f))
    (row #:press action #:tip tip #:input (hovering (lambda (on) (set! over? on) (and watch (watch on))))
         #:width side #:height side #:radius (quotient side 2) #:shrink 0 #:align "center" #:justify "center"
         #:fill fill #:hover 'primary-soft #:focus 'primary-soft #:border 'edge
      (icon glyph #:size 18 #:tone (if over? 'text tone)))))

(define-component (chip label action fill tone #:key (size 28))
  (with-state ((over? #f))
    (row #:press action #:input (hovering (lambda (on) (set! over? on)))
         #:height size #:radius (quotient size 2) #:shrink 0 #:align "center" #:justify "center"
         #:pad #(0 6 0 6) #:fill fill #:hover 'primary-soft #:focus 'primary-soft #:border 'edge
      (text label #:size 13 #:tone (if over? 'text tone)))))

;; FRAME is the filigree, laid over the face.
(define-component (card frame pad glide #:rest children)
  (column #:fill 'bark #:radius 17 #:pad 3 #:shrink 0 #:glide glide
    (column #:fill 'surface-raised #:radius 14 #:pad pad #:glide glide
      (embed frame #:at #(0 0) #:width "100%" #:height "100%")
      children)))

(define (disc glyph size side fill tone)
  (row #:width side #:height side #:radius (quotient side 2) #:shrink 0 #:fill fill
       #:align "center" #:justify "center"
    (icon glyph #:size size #:tone tone)))

(define (heading label detail tone)
  (column #:grow 1 #:basis 0 #:min-width 0
    (text label #:size 15 #:height 22)
    (text detail #:size 13 #:height 20 #:tone tone)))

;;; Keep awake

(define-component (awake-card frame glide available? on? toggle since)
  (let ((chip? (and on? since)))
    (card frame (vector 13 17 (if on? 21 19) 17) glide
      (column #:gap 10 #:height (if on? 80 46)
        (row #:height 46 #:gap 12 #:align "start"
          (disc "coffee" 22 44 (if on? 'primary 'track) (if on? 'on-primary 'text))
          (column #:grow 1 #:basis 0 #:min-width 0 #:pad #(1 0 0 0)
            (text "Keep Awake" #:size 15 #:height 23)
            (text (cond ((not available?) "Session service unavailable")
                        (on? "Prevent lock and sleep")
                        (else "Normal power management"))
                  #:size 13 #:height 20 #:tone 'text-muted))
          (column #:pad #(8 0 0 0) #:shrink 0
            (row #:press toggle #:tip "Keep awake" #:width 52 #:height 28 #:radius 14
                 #:fill (if on? 'primary 'track) #:hover (if on? 'primary 'track) #:focus 'primary-soft
              (row #:at (vector (if on? 28 4) 4) #:glide 150 #:width 20 #:height 20 #:radius 10
                   #:fill (if on? 'on-primary 'thumb)))))
        (and chip?
             (row #:self "start" #:width 180 #:height 24 #:radius 12 #:fill 'primary #:align "center"
                  #:pad #(0 12 0 12)
               (text (string-append "Active since " since) #:size 12 #:tone 'on-primary)))))))

;;; Screen recorder

(define-component (mode-row index entry selected? action)
  (row #:press action #:height 30 #:radius 15 #:fill (if selected? 'primary-soft 'surface)
       #:hover 'primary-soft #:focus 'primary-soft #:border 'edge #:align "center" #:gap 10 #:pad #(0 10 0 10)
    (icon (fourth entry) #:size 16)
    (text (second entry) #:size 13 #:grow 1)))

(define (record-controls paused? capturing? busy? lit? elapsed)
  (row #:height 34 #:gap 10 #:align "center"
    (row #:width 72 #:height 28 #:radius 14 #:shrink 0 #:ease 400 #:align "center" #:pad #(0 0 0 12)
         #:fill (cond (paused? 'accent) (lit? 'danger) (else 'surface))
      (text (cond (paused? "PAUSED") ((and capturing? (not busy?)) "REC") (else "WAIT"))
            #:size 12 #:tone (if paused? 'background 'on-danger)))
    (text (string-append "Recording for " elapsed) #:size 14 #:grow 1 #:basis 0 #:min-width 0)
    (row #:gap 6 #:shrink 0
      (tool (if paused? "play_arrow" "pause") '(capture (send "record_pause"))
            #:fill (if paused? 'primary-soft 'surface) #:tip (if paused? "Resume" "Pause"))
      (tool "stop" '(capture (send "record_stop")) #:fill 'danger #:tone 'on-danger #:tip "Stop and save"))))

(define (recording-row id name confirm?)
  (if confirm?
      (row #:height 28 #:gap 6 #:align "center"
        (text (string-append "Delete " name "?") #:size 13 #:grow 1 #:basis 0 #:min-width 0)
        (chip "Delete" '(capture confirm) 'danger 'on-danger #:width 70)
        (chip "Cancel" '(capture cancel) 'surface 'text #:width 72))
      (row #:height 28 #:gap 4 #:align "center"
        (text name #:size 13 #:tone 'text-muted #:grow 1 #:basis 0 #:min-width 0)
        (tool "play_arrow" `(capture (send "play_recording" ,id)) #:side 28 #:tip "Play")
        (tool "folder" '(capture (send "open_recordings")) #:side 28 #:tip "Show in folder")
        (tool "delete_forever" `(capture (ask "recording" ,id)) #:side 28 #:tone 'danger #:tip "Delete"))))

;; RECORDINGS are (ID TITLE), the newest of TOTAL.
(define-component (record-card frame glide #:key running? paused? busy? status lit? elapsed mode
                               recordings total confirm)
  (with-state ((menu? #f) (all? #f))
    (let* ((idle? (not (or running? busy?)))
           (ink (if idle? 'on-primary 'text-muted))
           (back (if idle? 'primary 'surface))
           (shown (take recordings (min (length recordings) (if all? 8 3))))
           (more (- total (length shown))))
      (card frame #(9 17 19 17) glide
        (row #:height 42 #:gap 10 #:align "center"
          (disc "screen_record" 20 36 (if running? 'primary 'surface) (if running? 'on-primary 'text))
          (heading "Screen Recorder" status 'text-muted)
          (row #:gap 2 #:shrink 0
            (chip (third (list-ref record-modes mode))
                  (lambda () (set! menu? #f) `(capture (record ,mode)))
                  back ink #:size 34 #:width 124)
            (tool "expand_more" (and (not busy?) (lambda () (set! menu? (not menu?)) '(capture #f)))
                  #:fill back #:tone ink #:tip "What to record")))
        (column #:pad #(6 0 0 0)
          (and menu? (not running?)
               (column #:gap 4 #:pad #(0 0 4 0)
                 (each (index (iota (length record-modes)) #:key index)
                   (mode-row index (list-ref record-modes index) (= index mode)
                             (and (not busy?)
                                  (lambda () (set! menu? #f) `(capture (record ,index))))))))
          (if running?
              (record-controls paused? (not paused?) busy? lit? elapsed)
              (column
                (row #:height 28 #:align "center" #:shrink 0
                  (text "Recordings" #:size 14 #:grow 1)
                  (tool (if all? "unfold_less" "unfold_more")
                        (and (not busy?) (lambda () (set! all? (not all?)) '(capture #f)))
                        #:side 28 #:tip (if all? "Show fewer" "Show more")))
                (column #:pad #(6 0 0 0)
                  (if (null? shown)
                      (column #:height 32 #:pad #(6 0 0 0)
                        (text "No recordings found" #:size 13 #:tone 'text-muted))
                      (each (item shown #:key (first item))
                        (column #:height 32 #:shrink 0 #:enter 220 #:glide 180 #:leave 150
                          (match item
                            ((id name) (recording-row id name (equal? confirm id)))))))
                  (and (> more 0)
                       (column #:height 18
                         (text (format #f "~a more" more) #:size 12 #:tone 'text-muted)))))))))))

;;; Screenshots

(define (strip-actions id saved?)
  `(((send "copy_image" ,id) "content_copy" text)
    ((send "edit_image" ,id) "draw" text)
    ,@(if saved? '() `(((send "save" ,id) "bookmark_add" text)))
    ((ask "shot" ,id) "delete_forever" danger)))

;; DIM and LIT are the framed picture, or #f without one. The targets stay while the
;; strip is hidden, so moving onto one never drops it.
(define-component (shot-cell id name saved? dim lit confirm?)
  (with-state ((over #f))
    (let* ((open (list 'open id))
           (watch (lambda (target) (hovering (lambda (on) (set! over (held over target on))))))
           (actions (strip-actions id saved?))
           (count (length actions))
           (left (quotient (- shot-width (* count 28) (* 6 (- count 1))) 2))
           (top (- shot-height 35)))
      (row #:press (and (not confirm?) (list 'capture open)) #:input (and (not confirm?) (watch open))
           #:width shot-width #:height shot-height #:radius 8 #:fill 'surface #:hover (tint 'text 0)
           #:align "center" #:pad #(0 10 0 10)
        (if dim
            (embed (if over lit dim) #:at #(0 0) #:width shot-width #:height shot-height)
            (text name #:size 12 #:tone 'text-muted #:grow 1 #:basis 0 #:min-width 0))
        (and confirm?
             (column #:at #(3 3) #:width (- shot-width 6) #:height (- shot-height 6) #:radius 5
                     #:fill 'surface-raised))
        (and confirm?
             (column #:at #(0 18) #:width shot-width #:align "center"
               (text "Delete screenshot?" #:size 13)))
        (and confirm?
             (row #:at #(15 50) #:gap 6
               (chip "Delete" '(capture confirm) 'danger 'on-danger #:width 72)
               (chip "Cancel" '(capture cancel) 'surface 'text #:width 72)))
        (and saved? (not confirm?)
             (row #:at (vector (- shot-width 30) 6) #:width 24 #:height 24 #:radius 12 #:fill 'surface-raised
                  #:align "center" #:justify "center"
               (icon "bookmark" #:size 15 #:tone 'primary #:filled #t)))
        (and over (not confirm?)
             (row #:at (vector 3 top) #:width (- shot-width 6) #:height 32 #:radius 5 #:fill 'surface-raised
                  #:leave 120))
        (and (not confirm?)
             (each (index (iota count) #:key (second (list-ref actions index)))
               (match (list-ref actions index)
                 ((action glyph tone)
                  (row #:press (list 'capture action) #:input (watch action)
                       #:at (vector (+ left (* index 34)) (+ top 2)) #:width 28 #:height 28 #:radius 14
                       #:hover 'primary-soft #:align "center" #:justify "center"
                    (and over (icon glyph #:size 18 #:tone tone #:leave 120)))))))))))

(define (view-buttons id)
  `(((step -1) "chevron_left" text "Previous")
    ((step 1) "chevron_right" text "Next")
    ((send "copy_image" ,id) "content_copy" text "Copy image")
    ((send "edit_image" ,id) "draw" text "Annotate")
    ((send "save" ,id) "bookmark_add" text "Keep")
    ((send "copy_path" ,id) "link" text "Copy path")
    ((send "reveal" ,id) "folder_open" text "Show in folder")
    ((ask "shot" ,id) "delete_forever" danger "Delete")
    (close "close" text "Close")))

(define (preview id saved? picture confirm?)
  (column #:shrink 0
    (row #:height (quotient (* content 9) 16) #:radius 8 #:fill (and (not picture) 'surface)
         #:align "center" #:justify "center"
      (if picture
          (embed picture #:at #(0 0) #:width content #:height (quotient (* content 9) 16))
          (text "Loading…" #:size 13 #:tone 'text-muted)))
    (if confirm?
        (row #:height 44 #:pad #(13 0 3 0) #:gap 6 #:align "center"
          (text "Delete screenshot?" #:size 13 #:grow 1)
          (chip "Delete" '(capture confirm) 'danger 'on-danger #:width 72)
          (chip "Cancel" '(capture cancel) 'surface 'text #:width 72))
        (row #:height 44 #:pad #(10 0 0 0) #:gap 8 #:justify "center"
          (map (match-lambda
                 ((action glyph tone tip) (tool glyph (list 'capture action) #:tone tone #:tip tip)))
               (if saved?
                   (remove (lambda (button) (equal? "bookmark_add" (second button))) (view-buttons id))
                   (view-buttons id)))))))

;; SHOTS are (ID NAME SAVED? DIM LIT) and VIEW the opened one as (ID SAVED? PICTURE CONFIRM?).
(define-component (shots-card frame glide #:key shots view confirm open? polish? busy? status tone failed?)
  (with-state ((tip #f))
    (let* ((button (lambda (action glyph hint fill)
                     (tool glyph (list 'capture action) #:side 31 #:fill fill #:tone (if busy? 'text-muted 'text)
                           #:watch (lambda (on) (set! tip (held tip hint on))))))
           (rows (quotient (+ 1 (length shots)) 2))
           (tall (- (* (+ shot-height shot-gap) rows) shot-gap))
           (kind (cond (view "preview") ((null? shots) "none") (else "grid"))))
      (card frame #(9 17 19 17) glide
        (row #:height 42 #:gap 10 #:align "center"
          (disc "screenshot_monitor" 20 36 'surface 'text)
          (if (and tip (not failed?))
              (heading "Screenshots" tip 'text-muted)
              (heading "Screenshots" status tone))
          (row #:gap 6 #:shrink 0
            (button '(send "capture_full") "fullscreen" "Capture the full screen" 'surface)
            (button '(send "capture_region") "screenshot_region" "Capture a region" 'surface)
            (button '(send "toggle_polish") "rounded_corner"
                    (if polish? "Annotated copies: polished" "Annotated copies: plain")
                    (if polish? 'primary-soft 'surface))
            (button 'expand (if open? "unfold_less" "unfold_more") (if open? "Show fewer" "Show more")
                    'surface)))
        ;; A carved groove with a lit lip.
        (column #:pad #(6 0 10 0)
          (divider 'bark)
          (divider (tint 'primary 0.18)))
        (each (body (list kind) #:key body)
          (column #:enter 220 #:leave 120
            (match body
              ("preview"
               (match view ((id saved? picture confirm?) (preview id saved? picture confirm?))))
              ("none"
               (column #:height 64 #:align "center" #:pad #(6 0 0 0) #:gap 8
                 (icon "no_photography" #:size 24 #:tone 'text-muted)
                 (text "No screenshots yet" #:size 13 #:tone 'text-muted)))
              (_
               (scroll #:height (min tall (- (* 3 (+ shot-height shot-gap)) shot-gap))
                 (row #:wrap #t #:gap shot-gap #:shrink 0
                   (each (shot shots #:key (first shot))
                     (column #:width shot-width #:height shot-height #:shrink 0
                             #:enter 220 #:glide 180 #:leave 150
                       (match shot
                         ((id name saved? dim lit)
                          (shot-cell id name saved? dim lit (equal? confirm id))))))))))))))))

;;; Quick toggles

(define seal
  (vector (vector "M" 11 1) (vector "Q" 12 10 21 11) (vector "Q" 12 12 11 21) (vector "Q" 10 12 1 11)
          (vector "Q" 10 10 11 1) (vector "Z")))
(define slash (vector (vector "M" 2 2) (vector "L" 18 18)))

;; A checked button squares off.
(define (toggle-button id value size watch)
  (match (or (assoc id faces) (list id "help" "help" "help"))
    ((_ label active inactive)
     (let* ((on? (eq? value #t))
            (fill (if on? 'primary 'track))
            (ink (cond (on? 'on-primary) ((eq? value 'null) 'text-muted) (else 'text)))
            (at (vector (- (quotient size 2) 10) 12))
            (cut? (and (eq? value #f) (equal? active inactive))))
       (row #:press (and (boolean? value) (list 'toggle id)) #:input (hovering watch)
            #:width size #:height 44 #:radius (if on? 14 22) #:fill fill #:shrink 0
            #:hover (if on? 'accent 'primary-soft) #:focus 'primary-soft #:border 'edge
            #:align "center" #:justify "center"
         (icon (if on? active inactive) #:size 22 #:tone ink)
         (and cut? (path slash 20 20 5 #:tone fill #:at at))
         (and cut? (path slash 20 20 2 #:tone ink #:at at)))))))

;; ROWS are lists of (ID . VALUE), a VALUE that is no boolean being unknown.
(define-component (toggles-card frame glide rows)
  (with-state ((tip #f))
    (let ((shown (and tip (assoc tip (concatenate rows)))))
      (card frame #(11 17 21 17) glide
        (row #:height 22 #:align "center"
          (text "Quick Toggles" #:size 15 #:width 146)
          (text (match shown
                  (#f "")
                  ((id . value)
                   (string-append (match (assoc id faces) ((_ label . _) label) (#f id))
                                  (match value (#t " on") (#f " off") (_ " unavailable")))))
                #:size 12 #:tone 'text-muted #:width 188)
          (path seal 22 22 #:tone 'primary #:at #(348 -2)))
        (column #:pad #(6 0 0 0) #:gap 8
          (if (null? rows)
              (column #:height 44 #:pad #(10 0 0 0)
                (text "Session service unavailable" #:size 13 #:tone 'text-muted))
              (map (lambda (ids)
                     (let* ((count (length ids))
                            (size (quotient (- content (* 8 (- count 1))) count)))
                       (row #:gap 8
                         (each (entry ids #:key (car entry))
                           (toggle-button (car entry) (cdr entry) size
                                          (lambda (on) (set! tip (held tip (car entry) on))))))))
                   rows)))))))

;;; The drawer

;; FRAMES are the four cards' filigree; AWAKE, RECORDER and SHOTS the arguments of theirs.
(define-component (utilities-view #:key focus frames glide awake recorder shots toggles failure)
  (match frames
    ((awake-frame record-frame shots-frame toggles-frame)
     (column #:width width #:pad (quotient (- width inner) 2) #:gap 12
       (embed focus #:at #(0 0))
       (apply awake-card awake-frame glide awake)
       (apply record-card record-frame glide recorder)
       (apply shots-card shots-frame glide shots)
       (toggles-card toggles-frame glide toggles)
       (and failure (text failure #:size 13 #:tone 'danger #:height 20))))))
