(define-module (burl panels capture)
  #:declarative? #f
  #:use-module (burl panel-kit)
  #:use-module ((burl popout-kit) #:select (with-tip))
  #:use-module ((burl panels switcher) #:select (glyph-node fit-size))
  #:use-module ((burl region) #:select (capture-worker-spec))
  #:use-module (hearth ui)
  #:use-module (hearth theme)
  #:use-module (hearth controls)
  #:use-module (srfi srfi-1)
  #:use-module (srfi srfi-9)
  #:use-module (srfi srfi-13)
  #:export (make-capture-ui capture-ui-update! capture-ui-disconnected!
            capture-ui-nodes capture-ui-data capture-ui-activate! capture-ui-input!
            capture-ui-status capture-ui-pending? capture-ui-tick! elapsed-text
            capture-ui-view capture-ui-polish capture-ui-shots-open?
            recording-title shot-title))

(define (field object key) (and (list? object) (ui-field object key)))
(define (items object key)
  (let ((value (field object key))) (if (vector? value) (vector->list value) '())))
(define (bounded-text value limit)
  (and (string? value) (<= (string-length value) limit)
       (not (string-index value #\nul))))

(define-record-type <capture-ui>
  (%make-ui clock snapshot received pending serial status confirm mode menu?
            shots-open? recordings-open? hover view shown-second)
  capture-ui?
  (clock clock)
  (snapshot snapshot set-snapshot!)
  (received received set-received!)
  ;; (request-id . action)
  (pending pending set-pending!)
  (serial serial set-serial!)
  (status capture-ui-status set-status!)
  ;; ((kind . "shot" | "recording") (id . ID) (name . NAME))
  (confirm confirm set-confirm!)
  (mode mode set-mode!)
  (menu? menu? set-menu!)
  (shots-open? shots-open? set-shots-open!)
  (recordings-open? recordings-open? set-recordings-open!)
  (hover hover set-hover!)
  ;; (item-id . asset-or-#f) while the preview is open.
  (view view set-view!)
  (shown-second shown-second set-shown-second!))

(define (capture-ui-pending? model) (and (pending model) (car (pending model))))

(define* (make-capture-ui #:key (clock panel-monotonic-ms))
  (%make-ui clock #f 0 #f 0 "Waiting for screenshot service" #f 0 #f #f #f #f #f #f))

(define (capture-ui-data _model)
  '((sensitive . #t) (surface . "desktop-capture") (image_history . #t)))

(define (capture-ui-disconnected! model)
  (set-snapshot! model #f)
  (set-pending! model #f)
  (set-confirm! model #f)
  (set-view! model #f)
  (set-menu! model #f)
  (set-status! model "Capture service unavailable"))

(define (shots model) (items (snapshot model) "items"))
(define (recordings model) (items (snapshot model) "recordings"))
;; (ID . VIEW) while a screenshot is open; VIEW is #f until its picture is ready.
(define (capture-ui-view model) (view model))
(define (capture-ui-shots-open? model) (shots-open? model))
(define (capture-ui-polish model) (field (snapshot model) "polish"))

(define (find-by-id list id)
  (find (lambda (item) (equal? (field item "id") id)) list))

;;; Recorder

(define (recorder-state model)
  (let ((state (field (field (snapshot model) "recorder") "state")))
    (cond ((string? state) state)
          ((eq? #t (field (snapshot model) "recording")) "recording")
          (else "idle"))))

(define (running? model) (not (equal? (recorder-state model) "idle")))

(define (elapsed-ms model)
  (let ((base (field (field (snapshot model) "recorder") "elapsed_ms")))
    (+ (if (integer? base) base 0)
       (if (equal? (recorder-state model) "recording")
           (- ((clock model)) (received model))
           0))))

(define (elapsed-text milliseconds)
  (let* ((seconds (quotient milliseconds 1000))
         (hours (quotient seconds 3600))
         (minutes (quotient (remainder seconds 3600) 60))
         (rest (remainder seconds 60)))
    (if (> hours 0)
        (format #f "~a:~2,'0d:~2,'0d" hours minutes rest)
        (format #f "~a:~2,'0d" minutes rest))))

(define* (stamp-date stamp shown #:optional (format "%Y%m%d%H%M%S"))
  (and (string? stamp)
       (false-if-exception
        (let ((parsed (car (strptime format stamp))))
          (set-tm:isdst parsed -1)
          (strftime shown (cdr (mktime parsed)))))))

;; The date a screenshot is named for, else its name.
(define (shot-title item)
  (let ((name (or (field item "name") "")) (shown "%a %d %b, %H:%M"))
    (or (stamp-date name shown) (stamp-date name shown "%Y-%m-%d_%H.%M.%S") name)))

(define (recording-title item)
  (let ((date (stamp-date (field item "stamp") "%a %d %b %Y, %H:%M:%S")))
    (if date
        (string-append "Recording at " date)
        (or (field item "name") "Recording"))))

;; action, menu label, button label, glyph
(define modes
  '(("record_screen" "Record fullscreen" "Fullscreen" "fullscreen")
    ("record_region" "Record region" "Region" "screenshot_region")
    ("record_screen_sound" "Record fullscreen with sound" "Fullscreen + sound" "select_to_speak")
    ("record_region_sound" "Record region with sound" "Region + sound" "volume_up")))

(define (recorder-status model)
  (let ((action (and (pending model) (cdr (pending model)))))
    (cond ((and action (string-prefix? "record_region" action)) "Select a region…")
          ((and action (string-prefix? "record_screen" action)) "Starting…")
          ((equal? action "record_stop") "Saving…")
          ((equal? (recorder-state model) "recording") "Recording…")
          ((equal? (recorder-state model) "paused") "Paused")
          (else "Ready"))))

;; #t when the elapsed time or the blinking badge changed.
(define (capture-ui-tick! model)
  (and (equal? (recorder-state model) "recording")
       (let ((half (quotient (elapsed-ms model) 500)))
         (and (not (eqv? half (shown-second model)))
              (begin (set-shown-second! model half) #t)))))

;;; Messages

(define (check-state state)
  (unless (and (vector? (field state "items"))
               (boolean? (field state "truncated"))
               (<= (vector-length (field state "items")) 200)
               (<= (length (items state "recordings")) 50))
    (error "Invalid capture history"))
  (for-each
   (lambda (item)
     (unless (and (bounded-text (field item "id") 128)
                  (bounded-text (field item "name") 255)
                  (boolean? (field item "saved"))
                  (integer? (field item "bytes"))
                  (<= 0 (field item "bytes") (* 128 1024 1024)))
       (error "Invalid screenshot history item")))
   (items state "items")))

(define (result-status message)
  (let ((status (field message "status")))
    (cond ((equal? status "captured") "Screenshot captured and copied")
          ((equal? status "color_picked")
           (string-append "Copied color " (or (field message "color") "")))
          ((equal? status "copied") "Screenshot copied")
          ((equal? status "saved") "Screenshot saved")
          ((equal? status "deleted") "Screenshot deleted")
          ((equal? status "path_copied") "Path copied")
          ((equal? status "editing") "Opening the editor")
          ((equal? status "revealed") "Opening the folder")
          ((equal? status "playing") "Opening the recording")
          ((equal? status "polish") "Screenshot polish changed")
          ((equal? status "recording") "Recording…")
          ((equal? status "recording_saved") "Recording saved")
          ((equal? status "cancelled") "Capture cancelled")
          ((equal? status "failed") "Capture failed")
          (else "Capture action finished"))))

(define (finish! model message)
  (let ((status (field message "status"))
        (detail (field message "message"))
        (action (cdr (pending model))))
    (set-pending! model #f)
    (set-confirm! model #f)
    (if (equal? action "preview")
        (let ((shown (field message "view")))
          (if (and (view model) (equal? status "viewed") shown
                   (equal? (field message "item_id") (car (view model))))
              (set-view! model (cons (car (view model)) shown))
              (begin
                (set-view! model #f)
                (set-status! model "Preview unavailable"))))
        (set-status! model (if (bounded-text detail 256) detail (result-status message))))))

(define (capture-ui-update! model message)
  (cond
   ((equal? (field message "service") "capture")
    (if (equal? (field message "status") "available")
        (let ((state (field message "state")))
          (check-state state)
          (set-snapshot! model state)
          (set-received! model ((clock model)))
          (when (and (view model) (not (find-by-id (shots model) (car (view model)))))
            (set-view! model #f))
          (when (equal? (capture-ui-status model) "Waiting for screenshot service")
            (set-status! model "Screenshot history")))
        (capture-ui-disconnected! model)))
   ((and (equal? (field message "type") "result")
         (pending model)
         (equal? (field message "request_id") (car (pending model)))
         (not (equal? (field message "status") "started")))
    (finish! model message))
   (else #f)))

;;; Actions

(define* (send-action! model action send #:key item status)
  (and (not (pending model))
       (begin
         (set-serial! model (+ 1 (serial model)))
         (let ((id (format #f "capture-~a" (serial model))))
           (set-pending! model (cons id action))
           (unless (equal? action "preview")
             (set-status! model
                          (or status
                              (cond ((string-prefix? "capture_" action)
                                     "Hiding panel before capture…")
                                    ((equal? action "pick_color") "Choose a pixel…")
                                    (else "Working…")))))
           (send `((type . "action") (request_id . ,id) (action . ,action)
                   ,@(if item `((item_id . ,item)) '())))
           #t))))

(define (request-delete! model send)
  (let* ((target (confirm model))
         (recording? (equal? (assq-ref target 'kind) "recording"))
         (id (assq-ref target 'id)))
    (set-confirm! model #f)
    (cond
     ((not (find-by-id (if recording? (recordings model) (shots model)) id))
      (set-status! model (if recording?
                             "Recording list changed; choose again"
                             "Screenshot history changed; choose again")))
     (else
      (when (and (view model) (equal? (car (view model)) id)) (set-view! model #f))
      (send-action! model (if recording? "delete_recording" "delete") send #:item id
                    #:status (if recording? "Deleting recording…" "Deleting screenshot…"))))))

(define (ask-delete! model kind item)
  (when item
    (set-confirm! model `((kind . ,kind) (id . ,(field item "id"))
                          (name . ,(if (equal? kind "recording")
                                       (recording-title item)
                                       (field item "name")))))))

(define (open-view! model id send)
  (and (find-by-id (shots model) id)
       (send-action! model "preview" send #:item id)
       (set-view! model (cons id #f))))

(define (step-view! model delta send)
  (let* ((ids (map (lambda (item) (field item "id")) (shots model)))
         (index (list-index (lambda (id) (equal? id (car (view model)))) ids)))
    (and index
         (let ((next (+ index delta)))
           (and (< -1 next (length ids)) (open-view! model (list-ref ids next) send))))))

(define (key-id key prefix)
  (and (string? key) (string-prefix? prefix key) (substring key (string-length prefix))))

(define (start-recording! model index send)
  (set-menu! model #f)
  (unless (running? model)
    (set-mode! model index)
    (send-action! model (car (list-ref modes index)) send)))

(define (view-activate! model key send)
  (let ((id (car (view model))))
    (cond
     ((equal? key "view-close") (set-view! model #f))
     ((equal? key "view-prev") (step-view! model -1 send))
     ((equal? key "view-next") (step-view! model 1 send))
     ((equal? key "view-copy") (send-action! model "copy_image" send #:item id))
     ((equal? key "view-edit") (send-action! model "edit_image" send #:item id))
     ((equal? key "view-save") (send-action! model "save" send #:item id))
     ((equal? key "view-path") (send-action! model "copy_path" send #:item id))
     ((equal? key "view-reveal") (send-action! model "reveal" send #:item id))
     ((equal? key "view-delete") (ask-delete! model "shot" (find-by-id (shots model) id))))))

(define (main-activate! model key send)
  (cond
   ((equal? key "capture-full") (send-action! model "capture_full" send))
   ((equal? key "capture-region") (send-action! model "capture_region" send))
   ((equal? key "pick-color") (send-action! model "pick_color" send))
   ((equal? key "record-start") (start-recording! model (mode model) send))
   ((key-id key "record-mode-")
    => (lambda (text)
         (let ((index (string->number text)))
           (when (and index (< -1 index (length modes)))
             (start-recording! model index send)))))
   ((equal? key "record-menu") (set-menu! model (not (menu? model))))
   ((equal? key "record-pause") (send-action! model "record_pause" send))
   ((equal? key "record-stop") (send-action! model "record_stop" send))
   ((equal? key "polish") (send-action! model "toggle_polish" send))
   ((equal? key "shots-expand") (set-shots-open! model (not (shots-open? model))))
   ((equal? key "recordings-expand") (set-recordings-open! model (not (recordings-open? model))))
   ((key-id key "recordings-folder") (send-action! model "open_recordings" send))
   ((key-id key "shot-") => (lambda (id) (open-view! model id send)))
   ((key-id key "copy-") => (lambda (id) (send-action! model "copy_image" send #:item id)))
   ((key-id key "edit-") => (lambda (id) (send-action! model "edit_image" send #:item id)))
   ((key-id key "save-") => (lambda (id) (send-action! model "save" send #:item id)))
   ((key-id key "delete-")
    => (lambda (id) (ask-delete! model "shot" (find-by-id (shots model) id))))
   ((key-id key "play-")
    => (lambda (id) (send-action! model "play_recording" send #:item id)))
   ((key-id key "remove-")
    => (lambda (id) (ask-delete! model "recording" (find-by-id (recordings model) id))))
   (else #f)))

(define (capture-ui-activate! model key send)
  (cond
   ((confirm model)
    (cond ((equal? key "cancel-delete") (set-confirm! model #f))
          ((equal? key "confirm-delete") (unless (pending model) (request-delete! model send)))))
   ((view model) (view-activate! model key send))
   (else (main-activate! model key send))))

(define (hovered-id key)
  (any (lambda (prefix) (key-id key prefix))
       '("shot-" "copy-" "edit-" "save-" "delete-")))

;; #t when the scene changed.
(define (capture-ui-input! model message send)
  (let ((event (field message "event"))
        (key (field message "key")))
    (cond
     ((equal? event "activate") (capture-ui-activate! model key send) #t)
     ((equal? event "hover_enter")
      (cond
       ((equal? key "polish") (set-hover! model 'polish) #t)
       ((hovered-id key)
        => (lambda (id)
             (and (not (equal? id (hover model)))
                  (begin (set-hover! model id) #t))))
       (else #f)))
     ((equal? event "hover_leave")
      ;; The renderer reports the leave before the next enter.
      (and (hover model)
           (if (eq? (hover model) 'polish)
               (equal? key "polish")
               (equal? (hovered-id key) (hover model)))
           (begin (set-hover! model #f) #t)))
     ((and (equal? event "keypress") (view model) (not (confirm model)))
      (let ((name (field message "name")))
        (cond ((equal? name "Left") (step-view! model -1 send) #t)
              ((equal? name "Right") (step-view! model 1 send) #t)
              (else #f))))
     (else #f))))

;;; Scene

(define (color-value value)
  (and (string? value) (= (string-length value) 7) (char=? (string-ref value 0) #\#)
       (catch #t
         (lambda ()
           (theme-linear-color
            (vector (/ (string->number (substring value 1 3) 16) 255.0)
                    (/ (string->number (substring value 3 5) 16) 255.0)
                    (/ (string->number (substring value 5 7) 16) 255.0) 1.0)))
         (lambda _ #f))))

(define (with-order nodes order)
  (cons (acons 'order order (car nodes)) (cdr nodes)))

(define (group key layout enabled? . children)
  (cons `((key . ,key) (kind . "group") ,@(if enabled? '((input . #t)) '())
          (layout . ,layout))
        (map (lambda (node) (acons 'parent key node)) children)))

;; A pill unless RADIUS says otherwise.
(define* (fill-rect key bounds style #:optional (radius (/ (vector-ref bounds 3) 2)))
  `((key . ,key) (kind . "rect") (order . 0) (bounds . ,bounds) (radius . ,radius)
    (color . ,(theme-color style))))

(define corner 8)

;; Image nodes have no corner radius, so a ring of the colour behind covers the
;; corners of the one at (0 0) sized W by H.
(define (corner-mask key w h order)
  `((key . ,key) (kind . "rect") (order . ,order)
    (bounds . ,(vector -4 -4 (+ w 8) (+ h 8))) (radius . ,(+ corner 4))
    (color . #(0 0 0 0))
    (border . ((width . 4) (color . ,(theme-color 'surface-raised))))))

;; A square icon button.
(define* (icon-button key glyph fallback label enabled? #:key (style 'surface) (color 'text))
  (with-tip key label
   (group key '((width . 30) (height . 30) (shrink . 0)) enabled?
         (fill-rect (string-append key "-bg") #(0 0 30 30) style)
         (glyph-node (string-append key "-glyph") glyph fallback
                     #:color (theme-color (if enabled? color 'text-muted))
                     #:bounds #(6 6 18 18)))))

(define (size name) (theme-font-size name))
(define (muted) (theme-color 'text-muted))

(define (heading-glyph key glyph)
  (group key '((width . 30) (height . 30) (shrink . 0)) #f
         (glyph-node (string-append key "-glyph") glyph "" #:size 22 #:bounds #(4 4 22 22))))

(define (card key . children)
  (apply layout-column key '((gap . 8) (padding . 12) (align . "stretch"))
         (layout-fill (string-append key "-bg") (theme-color 'surface-raised))
         children))

(define (button model key title enabled? style)
  (layout-button key title (and enabled? (not (pending model))) style))

(define (actions-row model live?)
  (let* ((last-hex (field (snapshot model) "last_color"))
         (last-color (color-value last-hex)))
    (layout-row "capture-actions" '((align . "center") (gap . 8) (wrap . #t))
      (button model "capture-full" "Full screen" live? 'surface-raised)
      (button model "capture-region" "Select region" live? 'surface-raised)
      (button model "pick-color" "Pick color" live? 'surface-raised)
      (layout-row "capture-last" '((align . "center") (gap . 8) (grow . 1))
        (and last-color
             (layout-row "capture-last-color" '((width . 28) (height . 26) (shrink . 0))
               (layout-fill "capture-last-color-fill" last-color)))
        (layout-text "capture-last-color-label" (if (string? last-hex) last-hex "No color yet")
                     #:color (muted))))))

(define (recording-controls model live?)
  (let* ((paused? (equal? (recorder-state model) "paused"))
         (elapsed (elapsed-ms model))
         (lit? (or paused? (even? (quotient elapsed 500))))
         (enabled? (and live? (not (pending model)))))
    (layout-row "record-controls" '((align . "center") (gap . 10))
      (group "record-badge" '((width . 72) (height . 26) (shrink . 0)) #f
             (fill-rect "record-badge-bg" #(0 0 72 26)
                        (cond (paused? 'primary) (lit? 'danger) (else 'surface)))
             `((key . "record-badge-text") (kind . "text") (order . 2)
               (text . ,(if paused? "PAUSED" "REC")) (font_size . 12)
               (color . ,(theme-color (if paused? 'background 'text)))
               (bounds . #(12 5 56 16))))
      (layout-column "record-elapsed-box" '((grow . 1) (min_width . 0))
        (layout-text "record-elapsed" (string-append "Recording for " (elapsed-text elapsed))
                     #:size (size 'larger)))
      (icon-button "record-pause" (if paused? "play_arrow" "pause") (if paused? ">" "||")
                   (if paused? "Resume" "Pause") enabled?
                   #:style (if paused? 'primary-soft 'surface))
      (icon-button "record-stop" "stop" "[]" "Stop and save" enabled? #:style 'danger))))

(define (recording-row model item live?)
  (let ((id (field item "id"))
        (enabled? (and live? (not (pending model)))))
    (layout-row (string-append "recording-" id) '((align . "center") (gap . 4) (height . 30)
                                                  (shrink . 0))
      (layout-column (string-append "recording-title-" id) '((grow . 1) (min_width . 0))
        (layout-text (string-append "recording-name-" id) (recording-title item)
                     #:color (muted)))
      (icon-button (string-append "play-" id) "play_arrow" ">" "Play" enabled?)
      (icon-button (string-append "recordings-folder-" id) "folder" "Dir" "Show in folder" enabled?)
      (icon-button (string-append "remove-" id) "delete_forever" "x" "Delete" enabled?
                   #:color 'danger))))

(define (recording-list model live?)
  (let* ((all (recordings model))
         (open? (recordings-open? model))
         (rows (if open? all (take all (min 3 (length all))))))
    (layout-column "recordings" '((gap . 4) (align . "stretch"))
      (layout-row "recordings-header" '((align . "center") (gap . 8))
        (heading-glyph "recordings-icon" "list")
        (layout-column "recordings-title-box" '((grow . 1))
          (layout-text "recordings-title" "Recordings" #:size (size 'larger)))
        (icon-button "recordings-expand" (if open? "unfold_less" "unfold_more")
                     (if open? "-" "+") (if open? "Show fewer" "Show more") live?))
      (if (null? rows)
          (layout-text "recordings-empty" "No recordings found" #:color (muted))
          (apply layout-scroll "recordings-rows"
                 `((gap . 2) (align . "stretch") (max_height . ,(if open? 320 100)))
                 (map (lambda (item) (recording-row model item live?)) rows))))))

(define (mode-menu model live?)
  (apply layout-column "record-modes" '((gap . 2) (align . "stretch"))
         (map (lambda (entry index)
                (let ((key (format #f "record-mode-~a" index)))
                  (group key '((height . 32) (shrink . 0)) (and live? (not (pending model)))
                         (fill-rect (string-append key "-bg") #(0 0 320 32)
                                    (if (= index (mode model)) 'primary-soft 'surface) 10)
                         (glyph-node (string-append key "-glyph") (cadddr entry) ""
                                     #:bounds #(8 7 18 18))
                         `((key . ,(string-append key "-label")) (kind . "text") (order . 2)
                           (text . ,(cadr entry)) (font_size . 13)
                           (color . ,(theme-color 'text)) (bounds . #(36 7 270 18))))))
              modes (iota (length modes)))))

(define (recorder-card model live?)
  (let ((running (running? model)))
    (card "recorder"
      (layout-row "recorder-header" '((align . "center") (gap . 10))
        (heading-glyph "recorder-icon" "screen_record")
        (layout-column "recorder-titles" '((grow . 1) (min_width . 0))
          (layout-text "recorder-title" "Screen Recorder" #:size (size 'larger))
          (layout-text "recorder-status" (recorder-status model) #:size (size 'smaller)
                       #:color (muted)))
        (button model "record-start" (caddr (list-ref modes (mode model)))
                (and live? (not running)) 'primary-soft)
        (icon-button "record-menu" "expand_more" "v" "What to record" (and live? (not running))))
      (and (menu? model) (not running) (mode-menu model live?))
      (if running
          (recording-controls model live?)
          (recording-list model live?)))))

(define cell-width 300)
(define cell-height 169)

;; The brass ring on the previewed cell, fainter under the pointer.
(define (selection-ring key alpha)
  (let ((color (theme-color 'primary)))
    (list `((key . ,(string-append key "-ring")) (kind . "rect") (order . 4)
            (bounds . ,(vector 0 0 cell-width cell-height)) (radius . ,corner)
            (color . #(0 0 0 0))
            (border . ((width . 2)
                       (color . ,(vector (vector-ref color 0) (vector-ref color 1)
                                         (vector-ref color 2)
                                         (* alpha (vector-ref color 3))))))))))

(define (shot-cell model item live?)
  (let* ((id (field item "id"))
         (key (string-append "shot-" id))
         (saved? (eq? #t (field item "saved")))
         (thumb (field item "thumb"))
         (enabled? (and live? (not (pending model)))))
    (define (strip-button prefix glyph fallback left color)
      (let ((button-key (string-append prefix id)))
        (cons `((key . ,button-key) (kind . "group") (order . 3)
                ,@(if enabled? '((input . #t)) '())
                (bounds . ,(vector left (- cell-height 32) 30 30)))
              (list `((key . ,(string-append button-key "-bg")) (kind . "rect") (order . 0)
                      (parent . ,button-key) (bounds . #(0 0 30 30))
                      (radius . 15) (color . ,(theme-color 'surface)))
                    (acons 'parent button-key
                           (glyph-node (string-append button-key "-glyph") glyph fallback
                                       #:color (theme-color color) #:bounds #(6 6 18 18)))))))
    (cons
     `((key . ,key) (kind . "group") ,@(if enabled? '((input . #t)) '())
       (layout . ((width . ,cell-width) (height . ,cell-height) (shrink . 0))))
     (map
      (lambda (node) (if (assq 'parent node) node (acons 'parent key node)))
      (append
       (list (fill-rect (string-append key "-bg") (vector 0 0 cell-width cell-height) 'background
                        corner)
             (if (string? thumb)
                 `((key . ,(string-append key "-thumb")) (kind . "image") (order . 1)
                   (image . ((asset . ,thumb))) (color . #(1.0 1.0 1.0 1.0))
                   (bounds . ,(vector 0 0 cell-width cell-height)))
                 `((key . ,(string-append key "-name")) (kind . "text") (order . 1)
                   (text . ,(field item "name")) (font_size . 12) (color . ,(muted))
                   (overflow . "ellipsis")
                   (bounds . ,(vector 8 76 (- cell-width 16) 18)))))
       (if (string? thumb)
           (list (corner-mask (string-append key "-mask") cell-width cell-height 2))
           '())
       (if saved?
           (list (glyph-node (string-append key "-saved") "bookmark" "*"
                             #:color (theme-color 'primary)
                             #:bounds (vector (- cell-width 26) 6 20 20)))
           '())
       (if (equal? (hover model) id)
           (append
            (strip-button "copy-" "content_copy" "C" 8 'text)
            (strip-button "edit-" "draw" "E" 42 'text)
            (if saved? '() (strip-button "save-" "bookmark_add" "S" 76 'text))
            (strip-button "delete-" "delete_forever" "x" (if saved? 76 110) 'danger))
           '())
       (cond
        ((and (view model) (equal? (car (view model)) id)) (selection-ring key 1.0))
        ((equal? (hover model) id) (selection-ring key 0.5))
        (else '())))))))

(define (pairs items)
  (cond ((null? items) '())
        ((null? (cdr items)) (list items))
        (else (cons (list (car items) (cadr items)) (pairs (cddr items))))))

(define (history-card model live?)
  (let* ((all (shots model))
         (open? (shots-open? model))
         (polish (field (snapshot model) "polish"))
         (rows (pairs (if open? all (take all (min 2 (length all)))))))
    (card "history"
      (layout-row "history-header" '((align . "center") (gap . 8))
        (heading-glyph "history-icon" "screenshot_monitor")
        (layout-column "history-title-box" '((grow . 1))
          (layout-text "history-title" "Screenshots" #:size (size 'larger)))
        (layout-text "history-count"
                     (format #f "~a~a" (length all)
                             (if (eq? #t (field (snapshot model) "truncated")) "+" ""))
                     #:size (size 'smaller) #:color (muted))
        (and (boolean? polish)
             (icon-button "polish" "rounded_corner" "Polish" #f (and live? (not (pending model)))
                          #:style (if polish 'primary-soft 'surface)))
        (icon-button "shots-expand" (if open? "unfold_less" "unfold_more") (if open? "-" "+")
                     (if open? "Show fewer" "Show more") live?))
      (and (eq? (hover model) 'polish) (boolean? polish)
           (layout-text "polish-hint"
                        (if polish
                            "Copied annotations get rounded corners and a shadow"
                            "Copied annotations stay plain")
                        #:size (size 'smaller) #:color (muted)))
      (if (null? rows)
          (layout-text "capture-empty" "No screenshots yet" #:color (muted))
          (apply layout-scroll "capture-history"
                 `((gap . 8) (max_height . ,(* 3 (+ cell-height 8))))
                 (map (lambda (row index)
                        (apply layout-row (format #f "history-row-~a" index)
                               '((gap . 8) (shrink . 0))
                               (map (lambda (item) (shot-cell model item live?)) row)))
                      rows (iota (length rows))))))))

(define (modal key content)
  (with-order
   (layout-column key '((position . "absolute") (left . 0) (top . 0) (right . 0)
                        (bottom . 0) (align . "center") (justify . "center"))
     (layout-fill (string-append key "-scrim") (theme-color 'scrim) #:input? #t #:radius 0)
     content)
   10))

(define (confirm-dialog model)
  (with-order
   (modal "capture-confirm"
          (layout-column "capture-confirm-panel" '((gap . 16) (padding . 24) (width . 400))
            (layout-fill "capture-confirm-panel-bg" (theme-color 'surface-raised))
            (layout-text "capture-confirm-title"
                         (string-append "Delete " (assq-ref (confirm model) 'name) "?")
                         #:size (size 'large) #:overflow "wrap")
            (layout-row "capture-confirm-actions" '((gap . 12))
              (button model "confirm-delete" "Delete" #t 'danger)
              (layout-button "cancel-delete" "Cancel" #t 'surface))))
   20))

(define (viewer model)
  (let* ((id (car (view model)))
         (shown (cdr (view model)))
         (item (find-by-id (shots model) id))
         (live? (not (confirm model)))
         (enabled? (and live? (not (pending model))))
         (box (and shown (fit-size (field shown "width") (field shown "height") 600 338))))
    (modal "capture-view"
           (layout-column "capture-view-panel" '((gap . 10) (padding . 24) (align . "center")
                                                 (width . 648))
             (layout-fill "capture-view-panel-bg" (theme-color 'surface-raised))
             (layout-text "capture-view-title" (or (field item "name") "") #:size (size 'larger))
             (if shown
                 (group "capture-view-frame" `((width . ,(car box)) (height . ,(cdr box))
                                               (shrink . 0))
                        #f
                        `((key . "capture-view-image") (kind . "image") (order . 1)
                          (image . ((asset . ,(field shown "asset"))))
                          (color . #(1.0 1.0 1.0 1.0))
                          (bounds . ,(vector 0 0 (car box) (cdr box))))
                        (corner-mask "capture-view-mask" (car box) (cdr box) 2))
                 (layout-text "capture-view-loading" "Loading…" #:color (muted)))
             (layout-row "capture-view-actions" '((gap . 6) (justify . "center"))
               (icon-button "view-prev" "chevron_left" "<" "Previous" enabled?)
               (icon-button "view-next" "chevron_right" ">" "Next" enabled?)
               (icon-button "view-copy" "content_copy" "C" "Copy image" enabled?)
               (icon-button "view-edit" "draw" "E" "Annotate" enabled?)
               (and (not (eq? #t (field item "saved")))
                    (icon-button "view-save" "bookmark_add" "S" "Keep" enabled?))
               (icon-button "view-path" "link" "P" "Copy path" enabled?)
               (icon-button "view-reveal" "folder_open" "Dir" "Show in folder" enabled?)
               (icon-button "view-delete" "delete_forever" "x" "Delete" enabled? #:color 'danger)
               (icon-button "view-close" "close" "X" "Close" live?))))))

(define (capture-ui-nodes model)
  (let ((live? (not (or (confirm model) (view model)))))
    (list->vector
     (cons
      `((key . "capture-focus") (parent . "capture-panel") (kind . "rect")
        (bounds . #(0 0 1 1)) (color . ,(theme-color 'surface)) (input . #t)
        (autofocus . #t))
      (layout-column "capture-panel" '((width . 680) (padding . 24) (gap . 12)
                                       (align . "stretch"))
        (apply layout-scroll "capture-body" '((gap . 12) (align . "stretch") (max_height . 720))
               (list
                (layout-text "capture-status" (capture-ui-status model) #:size (size 'larger)
                             #:color (muted) #:overflow "wrap")
                (actions-row model live?)
                (recorder-card model live?)
                (history-card model live?)))
        (and (view model) (viewer model))
        (and (confirm model) (confirm-dialog model)))))))

;;; Panel hooks for (hearth panel-host)

(export make-panel panel-nodes panel-data panel-message! panel-activate! panel-worker-specs
        panel-input! panel-input-stale? panel-tick!)
(define (make-panel _name) (make-capture-ui))
(define (panel-nodes model) (capture-ui-nodes model))
(define (panel-data model) (capture-ui-data model))
(define (panel-worker-specs _model) (list (capture-worker-spec)))
(define (panel-message! model worker message _send!)
  (unless (equal? worker "capture") (error "Unknown capture worker" worker))
  (capture-ui-update! model (panel-service-envelope message "capture"))
  #t)
(define (panel-activate! model key send!)
  (capture-ui-activate! model key (panel-send-to send! "capture"))
  #t)
(define (panel-input! model message _channel _epoch _applied _sequence send!)
  (and (member (field message "event") '("hover_enter" "hover_leave" "keypress"))
       (capture-ui-input! model message (panel-send-to send! "capture"))))
(define (panel-input-stale? _model message)
  (and (member (field message "event") '("hover_enter" "hover_leave" "keypress")) #t))
(define (panel-tick! model _now) (capture-ui-tick! model))
