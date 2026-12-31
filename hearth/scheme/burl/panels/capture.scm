(define-module (burl panels capture)
  #:declarative? #f
  #:use-module (burl panel-kit)
  #:use-module (burl panel-view)
  #:use-module (burl panels capture-view)
  #:use-module ((burl panels switcher) #:select (fit-size))
  #:use-module ((burl region) #:select (capture-worker-spec))
  #:use-module (hearth ui)
  #:use-module (hearth theme)
  #:use-module (ice-9 match)
  #:use-module (srfi srfi-1)
  #:use-module (srfi srfi-9)
  #:use-module (srfi srfi-13)
  #:export (make-capture-ui capture-ui-update! capture-ui-disconnected!
            capture-ui-nodes capture-ui-data capture-ui-activate!
            capture-ui-preview-action?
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
  (%make-ui clock snapshot received pending serial status confirm mode shots-open? view
            shown-second drawing)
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
  (shots-open? shots-open? set-shots-open!)
  ;; (item-id . asset-or-#f) while the preview is open.
  (view view set-view!)
  (shown-second shown-second set-shown-second!)
  (drawing drawing))

(define (capture-ui-pending? model) (and (pending model) (car (pending model))))

(define* (make-capture-ui #:key (clock panel-monotonic-ms))
  (%make-ui clock #f 0 #f 0 "Waiting for screenshot service" #f 0 #f #f #f (make-panel-view)))

(define (capture-ui-data _model)
  '((sensitive . #t) (surface . "desktop-capture") (image_history . #t)))

(define (capture-ui-disconnected! model)
  (set-snapshot! model #f)
  (set-pending! model #f)
  (set-confirm! model #f)
  (set-view! model #f)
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

(define (start-recording! model index send)
  (unless (running? model)
    (set-mode! model index)
    (send-action! model (car (list-ref record-modes index)) send)))

(define (perform! model action send)
  (match action
    (('send name . item)
     (send-action! model name send #:item (and (pair? item) (car item))))
    (('record index) (start-recording! model index send))
    (('open id) (open-view! model id send))
    (('step delta) (step-view! model delta send))
    (('ask kind id)
     (ask-delete! model kind
                  (find-by-id (if (equal? kind "shot") (shots model) (recordings model)) id)))
    ('close (set-view! model #f))
    ('cancel (set-confirm! model #f))
    ('confirm (unless (pending model) (request-delete! model send)))
    ('expand (set-shots-open! model (not (shots-open? model))))))

(define (capture-ui-preview-action? model action)
  (and (view model)
       (match action
         ((or 'close ('step _)) #t)
         ((or ('send _ id) ('ask "shot" id)) (equal? id (car (view model))))
         (_ #f))))

;; For the utilities drawer. A confirmation takes only its answer, and an open
;; preview only its own actions.
(define (capture-ui-activate! model action send)
  (when (cond ((confirm model) (memq action '(cancel confirm)))
              ((view model) (capture-ui-preview-action? model action))
              (else (not (memq action '(cancel confirm)))))
    (perform! model action send)))

;;; Scene

(define (color-value value)
  (and (string? value) (= (string-length value) 7) (char=? (string-ref value 0) #\#)
       (false-if-exception
        (theme-linear-color
         (list->vector
          (append (map (lambda (at) (/ (string->number (substring value at (+ at 2)) 16) 255.0))
                       '(1 3 5))
                  '(1.0)))))))

(define (viewed model)
  (and (view model)
       (let* ((id (car (view model)))
              (shown (cdr (view model)))
              (item (find-by-id (shots model) id))
              (box (and shown (fit-size (field shown "width") (field shown "height") 600 338))))
         (list id (or (field item "name") "") (eq? #t (field item "saved"))
               (and box (list (field shown "asset") (car box) (cdr box)))))))

(define (capture-ui-nodes model)
  (let ((elapsed (elapsed-ms model))
        (hex (field (snapshot model) "last_color")))
    (panel-view-nodes! (drawing model) "capture-panel"
      (capture-view
       (capture-ui-status model)
       (list (and (string? hex) hex) (color-value hex))
       (list (recorder-state model) (mode model) (elapsed-text elapsed)
             (even? (quotient elapsed 500)) (recorder-status model))
       (map (lambda (item) (list (field item "id") (recording-title item))) (recordings model))
       (map (lambda (item)
              (let ((thumb (field item "thumb")))
                (list (field item "id") (field item "name") (and (string? thumb) thumb)
                      (eq? #t (field item "saved")))))
            (shots model))
       (eq? #t (field (snapshot model) "truncated"))
       (field (snapshot model) "polish")
       (shots-open? model)
       (viewed model)
       (and (confirm model) (assq-ref (confirm model) 'name))
       (and (pending model) #t)
       (and (snapshot model) #t)))))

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
  (panel-view-event! (drawing model) key
                     (lambda (action _) (perform! model action (panel-send-to send! "capture")) #t))
  #t)
;; The arrows step through the open screenshot wherever the keyboard is.
(define (panel-input! model message _channel _epoch _applied _sequence send!)
  (let ((send (panel-send-to send! "capture")))
    (or (panel-view-event! (drawing model) message
                           (lambda (action _) (perform! model action send) #t))
        (and (equal? (field message "event") "keypress") (view model) (not (confirm model))
             (let ((delta (assoc-ref '(("Left" . -1) ("Right" . 1)) (field message "name"))))
               (and delta (begin (step-view! model delta send) #t)))))))
(define (panel-input-stale? _model message)
  (and (member (field message "event") '("hover_enter" "hover_leave" "keypress")) #t))
(define (panel-tick! model _now) (capture-ui-tick! model))
