(define-module (burl settings audio)
  #:declarative? #f
  #:use-module (burl panel-kit)
  #:use-module (burl panel-view)
  #:use-module (burl settings kit)
  #:use-module (burl icons)
  #:use-module ((burl panels audio)
                #:select (make-audio-ui audio-message! audio-bluetooth-message! audio-tick!
                          audio-inventory audio-defaults audio-status audio-busy? audio-title
                          audio-volume audio-request! audio-select-bluetooth! audio-routes
                          audio-route! audio-presets audio-preset audio-load-preset!
                          audio-open-easyeffects! audio-refresh-routes! audio-refresh-presets!
                          audio-poll!))
  #:use-module (hearth view)
  #:use-module (hearth components)
  #:use-module (ice-9 match)
  #:use-module (srfi srfi-1)
  #:use-module (srfi srfi-9)
  #:export (page-id page-title page-icon make-page page-nodes page-activate! page-input!
            page-tick! page-message! page-worker-specs page-show! page-hide!))

(define page-id "audio")
(define page-title "Audio")
(define page-icon "volume_up")

(define refresh-ms 3000)
(define max-rows 24)

;; WANTED maps a node id to the volume last asked for while a change was in flight.
(define-record-type <page>
  (%make-page ui drawing wanted refreshed send visible?)
  page?
  (ui page-ui)
  (drawing drawing)
  (visible? visible? set-visible!)
  (wanted wanted set-wanted!)
  (refreshed refreshed set-refreshed!)
  (send sender set-sender!))

(define (field value key) (kit-field-of value key))

(define (make-page context)
  (%make-page (make-audio-ui #:start (lambda* (argv #:key (timeout-ms 5000))
                                       (context-run context argv #:timeout-ms timeout-ms))
                             #:poll (lambda (handle) (context-poll context handle)))
              (make-panel-view) '() #f #f #f))

(define (refresh! model)
  (audio-refresh-routes! (page-ui model))
  (audio-refresh-presets! (page-ui model)))

(define (page-show! model send!)
  (set-sender! model send!)
  (set-visible! model #t)
  (set-refreshed! model (panel-monotonic-ms))
  (refresh! model))

(define (page-hide! model _send!)
  (set-visible! model #f))

(define (of-kind model section kind)
  (let ((found (filter (lambda (node) (equal? (field node "kind") kind))
                       (audio-inventory (page-ui model) section))))
    (take found (min max-rows (length found)))))

(define (offline model)
  (filter-map (lambda (item) (field item "bluetooth_device"))
              (audio-inventory (page-ui model) "outputs")))

(define (find-node model id)
  (find (lambda (node) (eqv? (field node "id") id))
        (append (audio-inventory (page-ui model) "outputs")
                (audio-inventory (page-ui model) "inputs")
                (audio-inventory (page-ui model) "applications"))))

(define (default-node model section kind)
  (let ((name (field (audio-defaults (page-ui model)) kind)))
    (find (lambda (node) (equal? (field node "name") name)) (of-kind model section kind))))

(define (node-key node) (format #f "~a-~a" (field node "id") (field node "serial")))

(define (action-on verb node) (list verb (field node "id") (field node "serial")))

(define (volume-slider model label node glyph enabled?)
  (let ((volume (or (assv-ref (wanted model) (field node "id")) (audio-volume node) 0)))
    (form-slider glyph label (format #f "~a%" (inexact->exact (round (* 100 volume)))) volume
                 (and enabled? (action-on 'volume node)))))

(define (default-section model section kind label glyph level-glyph)
  (let* ((node (default-node model section kind))
         (muted? (and node (eq? (field node "mute") #t))))
    (each (node (if node (list node) '()) #:key (node-key node))
      (column #:gap 2
        (volume-slider model label node
                       (level-glyph (or (assv-ref (wanted model) (field node "id")) (audio-volume node) 0)
                                    muted?)
                       (not muted?))
        (form-toggle "Muted" muted? (and (boolean? (field node "mute")) (action-on 'mute node)))))))

(define (device-rows model section kind glyph)
  (let ((default (default-node model section kind)))
    (each (node (of-kind model section kind) #:key (node-key node))
      (let ((selected? (equal? node default)))
        (form-item (audio-title node) (action-on 'default node)
                   #:glyph glyph #:selected? selected?
          (and selected? (icon "check_circle" #:tone 'primary)))))))

(define (stream-rows model stream)
  (let* ((sinks (of-kind model "outputs" "sink"))
         (serial (field stream "serial"))
         (current (and serial (assv-ref (audio-routes (page-ui model)) serial))))
    (column #:gap 2
      (volume-slider model (audio-title stream) stream "volume_up" #t)
      (form-select "Output" (map audio-title sinks)
                   (list-index (lambda (sink) (equal? (field sink "name") current)) sinks)
                   (action-on 'route stream)))))

(define (page-view model)
  (let* ((ui (page-ui model))
         (sinks (of-kind model "outputs" "sink"))
         (sources (of-kind model "inputs" "source"))
         (streams (of-kind model "applications" "playback"))
         (presets (audio-presets ui))
         (devices (offline model)))
    (form
      (note (audio-status ui))
      (section "OUTPUT" #:first? #t)
      (default-section model "outputs" "sink" "Output" "speaker" volume-icon)
      (and (null? sinks) (null? devices) (form-placeholder "speaker" "No output devices"))
      (device-rows model "outputs" "sink" "speaker")
      (map (lambda (device)
             (form-item (or (field device "alias") "Unknown") (list 'bluetooth device)
                        #:detail "Bluetooth · paired · offline" #:glyph "bluetooth"))
           devices)
      (section "INPUT")
      (default-section model "inputs" "source" "Input" "mic" microphone-icon)
      (and (null? sources) (form-placeholder "mic_off" "No input devices"))
      (device-rows model "inputs" "source" "mic")
      (form-select "Mic preset" presets
                   (list-index (lambda (name) (equal? name (audio-preset ui))) presets)
                   (and (pair? presets) 'preset)
                   #:detail (and (null? presets) "No input preset"))
      (button-row (form-button "Open EasyEffects" 'easyeffects #:glyph "equalizer"))
      (section "APPS")
      (and (null? streams) (form-placeholder "music_off" "No apps playing audio"))
      (each (stream streams #:key (node-key stream)) (stream-rows model stream)))))

(define (page-nodes model) (page-view-nodes! (drawing model) page-id (page-view model)))

(define (request! model node action)
  (and node (sender model)
       (audio-request! (page-ui model) node action (panel-send-to (sender model) "audio"))))

(define (want! model node volume)
  (set-wanted! model (acons (field node "id") volume (alist-delete (field node "id") (wanted model) eqv?))))

;; Sends the waiting volumes once the previous change has been confirmed.
(define (flush! model)
  (and (pair? (wanted model)) (not (audio-busy? (page-ui model)))
       (let* ((entry (car (wanted model)))
              (node (find-node model (car entry))))
         (set-wanted! model (cdr (wanted model)))
         (when node
           (request! model node `((action . "volume") (value . ,(cdr entry)) (unmute . #t))))
         #t)))

(define (perform model)
  (lambda (action _message)
    (define ui (page-ui model))
    ;; The node an action names, unless it was replaced since the page was drawn.
    (define (named id serial)
      (let ((node (find-node model id)))
        (and node (equal? (field node "serial") serial) node)))
    (match action
      (('default id serial) (request! model (named id serial) '((action . "default"))))
      (('mute id serial)
       (let ((node (named id serial)))
         (request! model node `((action . "mute") (value . ,(not (eq? (field node "mute") #t)))))))
      (('volume id serial volume)
       (let ((node (named id serial)))
         (and node (begin (want! model node volume) (flush! model) #t))))
      (('bluetooth device)
       (and (sender model)
            (audio-select-bluetooth! ui device (panel-send-to (sender model) "audio")
                                     (panel-send-to (sender model) "bluetooth") (panel-monotonic-ms))))
      (('preset index)
       (and (< index (length (audio-presets ui)))
            (audio-load-preset! ui (list-ref (audio-presets ui) index))))
      (('route id serial index)
       (let ((node (named id serial))
             (sinks (of-kind model "outputs" "sink")))
         (and node (< index (length sinks)) (audio-route! ui node (list-ref sinks index)))))
      ('easyeffects (audio-open-easyeffects! ui)))))

(define (page-activate! model key send!)
  (set-sender! model send!)
  (panel-view-event! (drawing model) key (perform model)))

(define (page-input! model message send!)
  (set-sender! model send!)
  (panel-view-event! (drawing model) message (perform model)))

(define (page-tick! model _now)
  (let* ((ui (page-ui model))
         (now (panel-monotonic-ms))
         (programs (audio-poll! ui))
         (flushed (flush! model))
         (ticked (audio-tick! ui now)))
    (when (and (visible? model)
               (or (not (refreshed model)) (>= (- now (refreshed model)) refresh-ms)))
      (set-refreshed! model now)
      (refresh! model))
    (or programs flushed ticked)))

(define (page-message! model worker message send!)
  (set-sender! model send!)
  (cond ((equal? worker "audio")
         (audio-message! (page-ui model) (panel-service-envelope message "pipewire")
                         (panel-send-to send! "audio") (panel-send-to send! "bluetooth"))
         #t)
        ((equal? worker "bluetooth")
         (audio-bluetooth-message! (page-ui model) (panel-service-envelope message "bluetooth")
                                   (panel-send-to send! "bluetooth") (panel-send-to send! "audio"))
         #t)
        (else #f)))

(define (page-worker-specs _model)
  (list (panel-worker "audio" "hearth-audio" #())
        (panel-worker "bluetooth" "hearth-bluetooth" #())))
