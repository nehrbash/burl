(define-module (burl panels capture-view)
  #:pure
  #:use-module (hearth pure)
  #:use-module (hearth view)
  #:use-module (hearth components)
  #:export (record-modes capture-view))

;; worker action, menu label, button label, glyph
(define record-modes
  '(("record_screen" "Record fullscreen" "Fullscreen" "fullscreen")
    ("record_region" "Record region" "Region" "screenshot_region")
    ("record_screen_sound" "Record fullscreen with sound" "Fullscreen + sound" "select_to_speak")
    ("record_region_sound" "Record region with sound" "Region + sound" "volume_up")))

(define cell-width 300)
(define cell-height 169)
(define corner 8)

(define* (square glyph tip action #:key (fill 'surface) (tone 'text))
  (icon-button glyph tip action #:size 30 #:fill fill #:tone tone))

;; An #:input that tells SET whether the pointer is over the control.
(define (hovering set)
  (lambda (event)
    (match (or (assoc-ref event "event") (assoc-ref event 'event))
      ("hover_enter" (set #t) #t)
      ("hover_leave" (set #f) #t)
      (_ #f))))

;; A square button without a tip that reports the pointer.
(define-component (watched glyph action hover #:key at (fill 'surface) (tone 'text))
  (row #:at at #:press action #:input (and action hover) #:fill fill #:focus 'press-focus
       #:border 'edge #:width 30 #:height 30 #:radius 15 #:shrink 0 #:align "center" #:justify "center"
    (icon glyph #:size 18 #:tone (if action tone 'text-muted))))

;; Images have no corner radius, so the corners are painted over in the colour behind.
(define-component (corner-mask w h)
  (let ((r corner))
    (path (vector (vector "M" 0 0) (vector "L" r 0) (vector "Q" 0 0 0 r) #("Z")
                  (vector "M" w 0) (vector "L" w r) (vector "Q" w 0 (- w r) 0) #("Z")
                  (vector "M" w h) (vector "L" (- w r) h) (vector "Q" w h w (- h r)) #("Z")
                  (vector "M" 0 h) (vector "L" 0 (- h r)) (vector "Q" 0 h r h) #("Z"))
          w h #:at #(0 0) #:tone 'surface-raised)))

(define-component (picture asset w h)
  (row #:width w #:height h #:shrink 0
    (image `((asset . ,asset)) 1.0 #:at #(0 0) #:width w #:height h)
    (corner-mask w h)))

(define (ring-commands w h)
  (let ((x (- w 1)) (y (- h 1)) (r (- corner 1)))
    (vector (vector "M" (+ 1 r) 1) (vector "L" (- x r) 1) (vector "Q" x 1 x (+ 1 r))
            (vector "L" x (- y r)) (vector "Q" x y (- x r) y) (vector "L" (+ 1 r) y)
            (vector "Q" 1 y 1 (- y r)) (vector "L" 1 (+ 1 r)) (vector "Q" 1 1 (+ 1 r) 1) #("Z"))))

(define-component (shot-cell id name thumb saved? viewed? free? over? hover)
  (let ((strip (lambda (x glyph action tone)
                 (watched glyph action hover #:tone tone #:at (vector x (- cell-height 32))))))
    (row #:press (and free? (list 'open id)) #:input (and free? hover) #:fill 'background
         #:hover 'background #:width cell-width #:height cell-height #:radius corner #:shrink 0
      (if thumb
          (picture thumb cell-width cell-height)
          (text name #:at #(8 76) #:width (- cell-width 16) #:size 'smaller #:tone 'text-muted))
      (and saved? (icon "bookmark" #:at (vector (- cell-width 26) 6) #:tone 'primary))
      (and over?
           (list (strip 8 "content_copy" (and free? (list 'send "copy_image" id)) 'text)
                 (strip 42 "draw" (and free? (list 'send "edit_image" id)) 'text)
                 (and (not saved?) (strip 76 "bookmark_add" (and free? (list 'send "save" id)) 'text))
                 (strip (if saved? 76 110) "delete_forever" (and free? (list 'ask "shot" id)) 'danger)))
      (and (or viewed? over?)
           (path (ring-commands cell-width cell-height) cell-width cell-height 2
                 #:at #(0 0) #:tone (if viewed? 'primary (tint 'primary 0.5)))))))

(define-component (block #:rest children)
  (column #:gap 8 #:pad 12 #:fill 'surface-raised #:radius 14 #:shrink 0 children))

(define-component (block-header glyph name detail #:rest controls)
  (row #:align "center" #:gap 8
    (row #:width 30 #:height 30 #:shrink 0 #:align "center" #:justify "center" (icon glyph #:size 22))
    (column #:grow 1 #:min-width 0
      (text name #:size 'larger)
      (and detail (caption detail)))
    controls))

;; RECORDER is (STATE MODE ELAPSED LIT? STATUS); RECORDINGS are (ID TITLE).
(define-component (recorder-block recorder recordings live? free?)
  (with-state ((menu? #f) (all? #f))
    (match recorder
      ((state mode elapsed lit? status)
       (let* ((running? (not (equal? state "idle")))
              (paused? (equal? state "paused"))
              (idle? (and live? (not running?))))
         (block
           (block-header "screen_record" "Screen Recorder" status
             (pill (third (list-ref record-modes mode))
                   (and idle? free? (lambda () (set! menu? #f) (list 'record mode)))
                   #:tone 'primary-soft)
             (square "expand_more" "What to record" (and idle? (lambda () (set! menu? (not menu?)) #t))))
           (and menu? (not running?)
                (column #:gap 2
                  (map (lambda (entry index)
                         (match entry
                           ((_ label _ glyph)
                            (row #:press (and free? idle? (lambda () (set! menu? #f) (list 'record index)))
                                 #:fill (if (= index mode) 'primary-soft 'surface) #:radius 10
                                 #:height 32 #:shrink 0 #:align "center" #:gap 10 #:pad #(0 8 0 8)
                              (icon glyph)
                              (text label)))))
                       record-modes (iota (length record-modes)))))
           (if running?
               (row #:align "center" #:gap 10
                 (row #:width 72 #:height 26 #:radius 13 #:shrink 0 #:align "center" #:pad #(0 0 0 12)
                      #:fill (cond (paused? 'primary) (lit? 'danger) (else 'surface))
                   (text (if paused? "PAUSED" "REC") #:size 'smaller #:tone (if paused? 'background 'text)))
                 (text "Recording for " elapsed #:size 'larger #:grow 1 #:min-width 0)
                 (square (if paused? "play_arrow" "pause") (if paused? "Resume" "Pause")
                         (and free? '(send "record_pause")) #:fill (if paused? 'primary-soft 'surface))
                 (square "stop" "Stop and save" (and free? '(send "record_stop")) #:fill 'danger))
               (column #:gap 4
                 (block-header "list" "Recordings" #f
                   (square (if all? "unfold_less" "unfold_more") (if all? "Show fewer" "Show more")
                           (and live? (lambda () (set! all? (not all?)) #t))))
                 (if (null? recordings)
                     (text "No recordings found" #:tone 'text-muted)
                     (scroll #:gap 2 #:max-height (if all? 320 100)
                       (each (entry (if all? recordings (take recordings (min 3 (length recordings))))
                              #:key (first entry))
                         (match entry
                           ((id name)
                            (row #:align "center" #:gap 4 #:height 30 #:shrink 0
                              (text name #:tone 'text-muted #:grow 1 #:min-width 0)
                              (square "play_arrow" "Play" (and free? (list 'send "play_recording" id)))
                              (square "folder" "Show in folder" (and free? '(send "open_recordings")))
                              (square "delete_forever" "Delete" (and free? (list 'ask "recording" id))
                                      #:tone 'danger)))))))))))))))

;; SHOTS are (ID NAME THUMB SAVED?); VIEWED is the id that is open, or #f.
(define-component (history-block shots truncated? polish open? viewed live? free?)
  ;; One value: a control that stops taking input never hears the pointer leave.
  (with-state ((over #f))
    (let ((shown (if open? shots (take shots (min 2 (length shots)))))
          (pointed (lambda (id)
                     (hovering (lambda (on?)
                                 (cond (on? (set! over id))
                                       ((equal? over id) (set! over #f))))))))
      (block
        (block-header "screenshot_monitor" "Screenshots" #f
          (caption (string-append (number->string (length shots)) (if truncated? "+" "")))
          (and (boolean? polish)
               (watched "rounded_corner" (and free? '(send "toggle_polish"))
                        (pointed 'polish)
                        #:fill (if polish 'primary-soft 'surface)))
          (square (if open? "unfold_less" "unfold_more") (if open? "Show fewer" "Show more")
                  (and live? 'expand)))
        (and (equal? over 'polish) (boolean? polish)
             (caption (if polish
                          "Copied annotations get rounded corners and a shadow"
                          "Copied annotations stay plain")))
        (if (null? shots)
            (text "No screenshots yet" #:tone 'text-muted)
            (scroll #:max-height (* 3 (+ cell-height 8))
              (row #:wrap #t #:gap 8 #:width (+ (* 2 cell-width) 8)
                (each (shot shown #:key (first shot))
                  (match shot
                    ((id name thumb saved?)
                     (shot-cell id name thumb saved? (equal? id viewed) free?
                                (equal? over id) (pointed id))))))))))))

;; VIEWED is (ID NAME SAVED? PICTURE); PICTURE is (ASSET WIDTH HEIGHT), or #f while it loads.
(define-component (viewer viewed live? free?)
  (match viewed
    ((id name saved? shown)
     (let ((act (lambda (name) (and free? (list 'send name id)))))
       (overlay #:fill 'scrim
         (column #:width 648 #:pad 24 #:gap 10 #:align "center" #:fill 'surface-raised #:radius 14
           (text name #:size 'larger)
           (match shown
             ((asset w h) (picture asset w h))
             (#f (text "Loading…" #:tone 'text-muted)))
           (row #:gap 6 #:justify "center"
             (square "chevron_left" "Previous" (and free? '(step -1)))
             (square "chevron_right" "Next" (and free? '(step 1)))
             (square "content_copy" "Copy image" (act "copy_image"))
             (square "draw" "Annotate" (act "edit_image"))
             (and (not saved?) (square "bookmark_add" "Keep" (act "save")))
             (square "link" "Copy path" (act "copy_path"))
             (square "folder_open" "Show in folder" (act "reveal"))
             (square "delete_forever" "Delete" (and free? (list 'ask "shot" id)) #:tone 'danger)
             (square "close" "Close" (and live? 'close)))))))))

;; COLOR is (HEX SWATCH) of the last pick; CONFIRM names what a delete would remove.
(define-component (capture-view status color recorder recordings shots truncated? polish open?
                                viewed confirm busy? connected?)
  (let* ((live? (not (or confirm viewed)))
         (free? (and live? (not busy?))))
    (panel-body 680 #:gap 12
      (scroll #:gap 12 #:max-height 720
        (text status #:size 'larger #:tone 'text-muted #:overflow "wrap")
        (row #:align "center" #:gap 8 #:wrap #t #:shrink 0
          (pill "Full screen" (and free? '(send "capture_full")))
          (pill "Select region" (and free? '(send "capture_region")))
          (pill "Pick color" (and free? '(send "pick_color")))
          (match color
            ((hex swatch)
             (row #:align "center" #:gap 8 #:grow 1
               (and swatch (row #:width 28 #:height 26 #:radius 13 #:shrink 0 #:fill swatch))
               (text (or hex "No color yet") #:tone 'text-muted)))))
        ;; Keyed so that losing the service drops what the card had open.
        (each (link (list (if connected? "up" "down")) #:key link)
          (recorder-block recorder recordings live? free?))
        (history-block shots truncated? polish open? (and viewed (first viewed)) live? free?))
      (and viewed (viewer viewed (not confirm) (and (not confirm) (not busy?))))
      (and confirm
           (confirmation (string-append "Delete " confirm "?") #f (and (not busy?) 'confirm) 'cancel
                         #:label "Delete" #:tone 'danger #:width 400)))))
