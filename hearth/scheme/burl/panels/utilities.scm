(define-module (burl panels utilities)
  #:declarative? #f
  #:use-module (burl ornament)
  #:use-module (burl panel-kit)
  #:use-module (burl panel-view)
  #:use-module ((burl panels capture)
                #:select (make-capture-ui capture-ui-update! capture-ui-activate!
                          capture-ui-preview-action?
                          capture-ui-pending? capture-ui-status capture-ui-tick!
                          capture-ui-view capture-ui-polish capture-ui-shots-open?
                          elapsed-text recording-title shot-title))
  #:use-module (burl panels utilities-view)
  #:use-module ((burl panels switcher) #:select (fit-size))
  #:use-module ((burl region) #:select (capture-worker-spec))
  #:use-module (hearth components)
  #:use-module (hearth theme)
  #:use-module (hearth ui)
  #:use-module (ice-9 match)
  #:use-module (srfi srfi-1)
  #:use-module (srfi srfi-9)
  #:use-module (srfi srfi-11)
  #:use-module (srfi srfi-13)
  #:export (make-utilities-ui utilities-message! utilities-activate! utilities-tick! utilities-nodes))

;; The utilities drawer: keep awake, screen recorder, recent screenshots and the
;; quick toggles, fed by the burl-session service and the capture worker.

(define (field object key) (and (list? object) (ui-field object key)))
(define (items value) (if (vector? value) (vector->list value) '()))

;; The capture service makes no thumbnails past this many.
(define shots-expanded 60)
(define recordings-expanded 8)

(define-record-type <utilities>
  (%make-utilities clock state capture shots recordings recorder received mode
                   action confirm failed? error serial used? drawing)
  utilities?
  (clock clock)
  (state state set-state!)
  (capture capture)
  (shots shots set-shots!)
  (recordings recordings set-recordings!)
  (recorder recorder set-recorder!)     ; (STATE . ELAPSED-MS)
  (received received set-received!)
  (mode mode set-mode!)
  (action last-action set-last-action!) ; the capture action last sent
  (confirm confirm set-confirm!)        ; (KIND . ID)
  (failed? failed? set-failed!)
  (error action-error set-action-error!)
  (serial serial set-serial!)
  ;; Set by the first click: until then the cards fill in as the panel opens.
  (used? used? set-used!)
  (drawing drawing))

(define* (make-utilities-ui #:key (clock panel-monotonic-ms))
  (%make-utilities clock #f (make-capture-ui #:clock clock) '() '() '("idle" . 0) 0
                   0 #f #f #f #f 0 #f (make-panel-view)))

(define (recorder-state model) (car (recorder model)))
(define (running? model) (not (equal? (recorder-state model) "idle")))
(define (busy? model) (and (capture-ui-pending? (capture model)) #t))

(define (elapsed-ms model)
  (+ (cdr (recorder model))
     (if (equal? (recorder-state model) "recording")
         (- ((clock model)) (received model))
         0)))

(define (recorder-of state)
  (let* ((shown (field state "recorder"))
         (name (field shown "state"))
         (elapsed (field shown "elapsed_ms")))
    (cons (cond ((string? name) name)
                ((eq? #t (field state "recording")) "recording")
                (else "idle"))
          (if (integer? elapsed) elapsed 0))))

(define (listed? list id) (find (lambda (item) (equal? (field item "id") id)) list))

(define (capture-message! model message)
  (let ((answer? (and (equal? (field message "type") "result")
                      (busy? model)
                      (equal? (field message "request_id") (capture-ui-pending? (capture model)))
                      (not (equal? (field message "status") "started")))))
    (capture-ui-update! (capture model) message)
    (when answer?
      (set-failed! model (equal? (field message "status") "failed"))
      (set-confirm! model #f))
    (when (equal? (field message "service") "capture")
      (let ((shown (and (equal? (field message "status") "available") (field message "state"))))
        (set-shots! model (items (field shown "items")))
        (set-recordings! model (items (field shown "recordings")))
        (set-recorder! model (recorder-of shown))
        (set-received! model ((clock model)))
        (set-failed! model (and (failed? model) shown #t))
        (when (confirm model)
          (unless (listed? (if (eq? (car (confirm model)) 'shot) (shots model) (recordings model))
                           (cdr (confirm model)))
            (set-confirm! model #f)))))
    #t))

(define (utilities-message! model worker message)
  (cond
   ((equal? worker "capture") (capture-message! model message))
   ((equal? (field message "type") "result")
    (set-action-error! model
                       (and (not (equal? (field message "status") "applied"))
                            (let ((text (field message "error")))
                              (if (string? text) text "Action failed"))))
    #t)
   ((or (equal? (field message "type") "unavailable")
        (equal? (field message "status") "unavailable"))
    (set-state! model #f)
    #t)
   (else
    (let ((next (field message "state")))
      (and next
           (not (equal? next (state model)))
           (begin (set-state! model next) #t))))))

;; #t when the elapsed time or the blinking badge changed.
(define (utilities-tick! model)
  (capture-ui-tick! (capture model)))

;;; Actions

(define (toggle-value model id)
  (let* ((toggles (field (state model) "toggles"))
         (entry (and (list? toggles)
                     (or (assoc id toggles) (assq (string->symbol id) toggles)))))
    (if (and entry (boolean? (cdr entry))) (cdr entry) 'null)))

;; ACTION is one of the capture model's, or #f for a control that only changes
;; what the drawer shows.
(define (capture-activate! model action send)
  (define (forward action)
    (capture-ui-activate!
     (capture model) action
     (lambda (request)
       (set-last-action! model (assq-ref request 'action))
       (set-failed! model #f)
       (send request))))
  (define answer? (memq action '(cancel confirm)))
  (and
   ;; The capture model ignores actions while one is pending, so a confirm row
   ;; opened now could never delete anything.
   (not (busy? model))
   (begin
     ;; It also ignores everything but the answer while it asks for one.
     (when (and (confirm model) (not answer?))
       (set-confirm! model #f)
       (forward 'cancel))
     (when (and (capture-ui-view (capture model)) (not answer?)
                (not (capture-ui-preview-action? (capture model) action)))
       (forward 'close))
     (match action
       (('ask kind id) (set-confirm! model (cons (string->symbol kind) id)))
       ((or 'cancel 'confirm) (set-confirm! model #f))
       (('record index) (set-mode! model index))
       (_ #f))
     (when action (forward action))
     #t)))

(define (perform! model action send-session send-capture)
  (match action
    (('toggle id)
     (and (boolean? (toggle-value model id))
          (begin
            (set-serial! model (+ 1 (serial model)))
            (set-action-error! model #f)
            (send-session `((type . "action")
                            (request_id . ,(format #f "utilities-~a" (serial model)))
                            (request . ((action . "toggle") (id . ,id)))))
            #t)))
    (('capture action) (capture-activate! model action send-capture))))

(define (utilities-event! model message send-session send-capture)
  (panel-view-event! (drawing model) message
                     (lambda (action _) (perform! model action send-session send-capture))))

(define (utilities-activate! model key send-session send-capture)
  (set-used! model #t)
  (utilities-event! model key send-session send-capture))

;;; Drawing

(define glide-ms 220)

;; `#:glide' only moves things; the cards also grow to their new size.
(define (growing nodes)
  (define (moves node)
    (assq-ref (or (assq-ref node 'transitions) '()) 'place))
  (let ((moving (filter-map (lambda (node) (and (moves node) (assq-ref node 'key))) nodes)))
    (map (lambda (node)
           (let* ((key (assq-ref node 'key))
                  (ms (or (moves node)
                          (and (string-suffix? "/fill" key) (member (assq-ref node 'parent) moving)
                               glide-ms))))
             (if (and ms (not (equal? (assq-ref node 'kind) "text")))
                 (acons 'transitions
                        `((place . ,ms) (size . ,ms) (easing . "out_cubic")
                          ,@(filter (lambda (entry) (not (memq (car entry) '(place size easing))))
                                    (or (assq-ref node 'transitions) '())))
                        (alist-delete 'transitions node))
                 node)))
         nodes)))

;; A picture set into the card's wood, and the same lit.
(define (framed-picture prefix asset width height)
  (define (key suffix) (string-append prefix suffix))
  (define radius 8)
  (define (ring suffix inset color thickness)
    `((key . ,(key suffix)) (kind . "rect")
      (bounds . ,(vector inset inset (- width (* 2 inset)) (- height (* 2 inset))))
      (radius . ,(- radius inset)) (color . #(0 0 0 0))
      (border . ((width . ,thickness) (color . ,color)))))
  (define (nodes lit?)
    (list `((key . ,(key "-picture")) (kind . "image") (image . ((asset . ,asset)))
            (color . #(1.0 1.0 1.0 1.0)) (bounds . ,(vector 0 0 width height)))
          ;; Image nodes have no corner radius, so a ring of the card's colour covers
          ;; their corners.
          `((key . ,(key "-mask")) (kind . "rect") (bounds . ,(vector -4 -4 (+ width 8) (+ height 8)))
            (radius . ,(+ radius 4)) (color . #(0 0 0 0))
            (border . ((width . 4) (color . ,(theme-color 'surface-raised)))))
          (ring "-rim" 0 (theme-color 'bark) 2)
          (ring "-brass" 1 (brass (if lit? 0.95 0.5)) (if lit? 2 1))))
  (values (nodes #f) (nodes #t)))

;; A card's filigree, filling its face.
(define (filigree name)
  (let ((frame (string-append name "-frame")))
    (cons `((key . ,frame) (kind . "group")
            (layout . ((position . "absolute") (left . 0) (top . 0) (right . 0) (bottom . 0))))
          (ornament-nodes frame frame name #:small? #t))))

(define (recorder-status model)
  (let ((action (and (busy? model) (last-action model))))
    (cond ((and action (string-prefix? "record_region" action)) "Select a region…")
          ((and action (string-prefix? "record_screen" action)) "Starting…")
          ((equal? action "record_stop") "Saving…")
          ((equal? (recorder-state model) "recording") "Recording…")
          ((equal? (recorder-state model) "paused") "Paused")
          (else "Ready"))))

(define (awake-fields model)
  (let ((awake (field (state model) "keep_awake"))
        (value (toggle-value model "keepAwake")))
    (list (and (state model) #t)
          (eq? #t (field awake "enabled"))
          (and (boolean? value) '(toggle "keepAwake"))
          (let ((since (field awake "since"))) (and (string? since) since)))))

(define (recorder-fields model)
  (let ((paused? (equal? (recorder-state model) "paused"))
        (elapsed (elapsed-ms model))
        (all (recordings model)))
    (list #:running? (running? model)
          #:paused? paused?
          #:busy? (busy? model)
          #:status (recorder-status model)
          #:lit? (or paused? (even? (quotient elapsed 500)))
          #:elapsed (elapsed-text elapsed)
          #:mode (mode model)
          #:recordings (map (lambda (item) (list (field item "id") (recording-title item)))
                            (take all (min recordings-expanded (length all))))
          #:total (length all)
          #:confirm (match (confirm model) (('recording . id) id) (_ #f)))))

(define (shot-fields shot)
  (let ((id (field shot "id"))
        (thumb (field shot "thumb")))
    (call-with-values
        (lambda ()
          (if (string? thumb)
              (framed-picture (string-append "shot-" id) thumb 180 101)
              (values #f #f)))
      (lambda (dim lit)
        (list id (or (field shot "name") "") (eq? #t (field shot "saved")) dim lit)))))

;; The opened screenshot: (ID SAVED? PICTURE CONFIRM?), or #f.
(define (view-fields model)
  (match (capture-ui-view (capture model))
    (#f #f)
    ((id . shown)
     (let ((box (and shown (fit-size (field shown "width") (field shown "height") 370 208))))
       (list id
             (eq? #t (field (listed? (shots model) id) "saved"))
             (and box
                  (let-values (((dim unlit) (framed-picture "view" (field shown "asset") (car box) (cdr box))))
                    ;; Centred in the preview's box.
                    (let ((left (quotient (- 370 (car box)) 2))
                          (top (quotient (- 208 (cdr box)) 2)))
                      (map (lambda (node)
                             (match (assq-ref node 'bounds)
                               (#(x y w h)
                                (acons 'bounds (vector (+ x left) (+ y top) w h)
                                       (alist-delete 'bounds node)))))
                           dim))))
             (equal? (confirm model) (cons 'shot id)))))))

;; The word under the title and its colour, and whether a failure must stay there.
(define (shots-status model)
  (let* ((status (capture-ui-status (capture model)))
         (view (capture-ui-view (capture model)))
         (count (length (shots model))))
    (cond ((or (failed? model)
               (member status '("Capture service unavailable"
                                "Screenshot history changed; choose again"
                                "Recording list changed; choose again")))
           (values status 'danger #t))
          ((not (equal? status "Screenshot history")) (values status 'text-muted #f))
          (view (values (shot-title (listed? (shots model) (car view))) 'text-muted #f))
          ((= count 0) (values "Ready" 'text-muted #f))
          (else (values (if (= count 1) "1 capture" (format #f "~a captures" count)) 'text-muted #f)))))

(define (screenshot-fields model)
  (let ((all (shots model))
        (open? (capture-ui-shots-open? (capture model))))
    (let-values (((status tone failed?) (shots-status model)))
      (list #:shots (map shot-fields (take all (min (length all) (if open? shots-expanded 2))))
            #:view (view-fields model)
            #:confirm (match (confirm model) (('shot . id) id) (_ #f))
            #:open? open?
            #:polish? (eq? #t (capture-ui-polish (capture model)))
            #:busy? (busy? model)
            #:status status
            #:tone tone
            #:failed? failed?))))

;; The configured ids with their values, split in two rows past six.
(define (toggle-rows model)
  (let* ((known '("wifi" "bluetooth" "mic" "mouseAcceleration" "gameMode" "breakReminders"
                  "clockInReminders" "dnd" "vpn" "keepAwake" "focusMode"))
         (all (filter-map (lambda (id) (and (member id known) (cons id (toggle-value model id))))
                          (items (field (state model) "toggle_order"))))
         (count (length all)))
    (cond ((null? all) '())
          ((> count 6) (let ((split (quotient (+ count 1) 2)))
                         (list (take all split) (drop all split))))
          (else (list all)))))

(define (utilities-nodes model)
  (let ((nodes (panel-view-nodes! (drawing model) "utilities-panel"
                 (utilities-view
                  ;; Opening the preview drops the thumbnail that had focus; a new key takes it back.
                  #:focus `(((key . ,(if (capture-ui-view (capture model)) "view-focus" "utilities-focus"))
                             (kind . "rect") (bounds . #(0 0 1 1)) (color . #(0 0 0 0))
                             (input . #t) (autofocus . #t)))
                  #:frames (map filigree '("awake" "record" "shots" "toggles"))
                  #:glide (if (used? model) glide-ms 0)
                  #:awake (awake-fields model)
                  #:recorder (recorder-fields model)
                  #:shots (screenshot-fields model)
                  #:toggles (toggle-rows model)
                  #:failure (action-error model))
                 #:focus? #f)))
    (if (used? model)
        (list->vector (growing (vector->list nodes)))
        nodes)))

;;; Panel hooks for (hearth panel-host)

(export make-panel panel-nodes panel-data panel-message! panel-activate! panel-input!
        panel-tick! panel-worker-specs)

(define (make-panel _name) (make-utilities-ui))
(define (panel-nodes model) (utilities-nodes model))
(define (panel-data _model)
  '((sensitive . #t) (surface . "utilities") (image_history . #t)))

(define (session-worker-spec)
  (let* ((source (or (%search-load-path "burl/panels/utilities.scm")
                     (error "burl/panels/utilities.scm is not on the load path")))
         (base (dirname (dirname (dirname (dirname source))))))
    `((name . "session") (program . ,(string-append base "/libexec/session-worker"))
      (arguments . #("bridge")))))

(define (panel-worker-specs _model)
  (list (session-worker-spec) (capture-worker-spec)))

(define (panel-message! model worker message _send!)
  (utilities-message! model worker
                      (if (equal? worker "capture")
                          (panel-service-envelope message "capture")
                          message)))

(define (panel-activate! model key send!)
  (utilities-activate! model key
                       (panel-send-to send! "session") (panel-send-to send! "capture")))

(define (panel-input! model message _channel _epoch _applied _seq send!)
  (let ((session (panel-send-to send! "session"))
        (grab (panel-send-to send! "capture"))
        (step (and (capture-ui-view (capture model))
                   (not (confirm model))
                   (assoc-ref '(("Left" . "view-prev") ("Right" . "view-next")) (plain-key message)))))
    (if step
        (begin
          (set-used! model #t)
          (perform! model (list 'capture step) session grab))
        (utilities-event! model message session grab))))

(define (panel-tick! model _now) (utilities-tick! model))
