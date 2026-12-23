(define-module (burl settings audio)
  #:declarative? #f
  #:use-module (burl panel-kit)
  #:use-module (burl settings kit)
  #:use-module (burl settings store)
  #:use-module (burl icons)
  #:use-module ((burl panels audio)
                #:select (make-audio-ui audio-message! audio-bluetooth-message! audio-tick!
                          audio-inventory audio-defaults audio-status audio-busy? audio-title
                          audio-volume audio-request! audio-select-bluetooth! audio-routes
                          audio-route! audio-presets audio-preset audio-load-preset!
                          audio-open-easyeffects! audio-refresh-routes! audio-refresh-presets!
                          audio-poll!))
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
  (%make-page ui menu wanted refreshed send visible?)
  page?
  (ui page-ui)
  (visible? visible? set-visible!)
  (menu menu set-menu!)
  (wanted wanted set-wanted!)
  (refreshed refreshed set-refreshed!)
  (send sender set-sender!))

(define (field value key) (kit-field-of value key))

(define (make-page context)
  (%make-page (make-audio-ui #:start (lambda* (argv #:key (timeout-ms 5000))
                                       (context-run context argv #:timeout-ms timeout-ms))
                             #:poll (lambda (handle) (context-poll context handle)))
              #f '() #f #f #f))

(define (refresh! model)
  (audio-refresh-routes! (page-ui model))
  (audio-refresh-presets! (page-ui model)))

(define (page-show! model send!)
  (set-sender! model send!)
  (set-visible! model #t)
  (set-refreshed! model (panel-monotonic-ms))
  (refresh! model))

(define (page-hide! model _send!)
  (set-visible! model #f)
  (set-menu! model #f))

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

(define (shown-volume model node)
  (or (assv-ref (wanted model) (field node "id")) (audio-volume node) 0))

(define (percent volume) (format #f "~a%" (inexact->exact (round (* 100 volume)))))

(define (volume-slider model key label node icon)
  (let ((volume (shown-volume model node)))
    (kit-slider key icon label (percent volume) volume
                #:enabled? (not (eq? (field node "mute") #t)))))

(define (mute-toggle key node)
  (kit-toggle key "Muted" (eq? (field node "mute") #t) #:enabled? (boolean? (field node "mute"))))

(define (device-rows model section kind prefix icon)
  (let ((default (default-node model section kind))
        (nodes (of-kind model section kind)))
    (map (lambda (node)
           (let ((selected (equal? node default)))
             (kit-item (format #f "~a-~a" prefix (field node "id")) (audio-title node)
                       #:icon icon #:selected? selected
                       #:trailing (if selected
                                      (list (kit-icon (format #f "~a-~a-check" prefix (field node "id"))
                                                      "check_circle" #:color (kit-color "primary")))
                                      '()))))
         nodes)))

(define (stream-nodes model stream index)
  (let* ((ui (page-ui model))
         (id (field stream "id"))
         (volume (shown-volume model stream))
         (sinks (of-kind model "outputs" "sink"))
         (serial (field stream "serial"))
         (current (and serial (assv-ref (audio-routes ui) serial)))
         (position (list-index (lambda (sink) (equal? (field sink "name") current)) sinks))
         (key (format #f "audio-app-~a" id)))
    (list (kit-slider key "volume_up" (audio-title stream) (percent volume) volume)
          (kit-select (format #f "audio-route-~a" id) "Output" (map audio-title sinks) position
                      (equal? (menu model) id)))))

(define (page-nodes model)
  (let* ((ui (page-ui model))
         (sink (default-node model "outputs" "sink"))
         (source (default-node model "inputs" "source"))
         (streams (of-kind model "applications" "playback"))
         (presets (audio-presets ui))
         (offline-devices (offline model)))
    (apply
     kit-column "audio" `((width . ,(kit-width)) (gap . 2))
     (append
      (list (kit-note "audio-status" (audio-status ui))
            (kit-section "audio-output" "OUTPUT" #:first? #t)
            (and sink (volume-slider model "audio-sink" "Output" sink
                                     (volume-icon (shown-volume model sink) (eq? (field sink "mute") #t))))
            (and sink (mute-toggle "audio-sink-mute" sink)))
      (let ((rows (device-rows model "outputs" "sink" "audio-output" "speaker")))
        (if (and (null? rows) (null? offline-devices))
            (list (kit-placeholder "audio-no-output" "speaker" "No output devices"))
            rows))
      (map (lambda (device index)
             (kit-item (format #f "audio-bluetooth-~a" index) (or (field device "alias") "Unknown")
                       #:subtext "Bluetooth · paired · offline" #:icon "bluetooth"))
           offline-devices (iota (length offline-devices)))
      (list (kit-section "audio-input" "INPUT")
            (and source (volume-slider model "audio-source" "Input" source
                                       (microphone-icon (shown-volume model source)
                                                        (eq? (field source "mute") #t))))
            (and source (mute-toggle "audio-source-mute" source)))
      (let ((rows (device-rows model "inputs" "source" "audio-input" "mic")))
        (if (null? rows)
            (list (kit-placeholder "audio-no-input" "mic_off" "No input devices"))
            rows))
      (list (kit-select "audio-preset" "Mic preset" presets
                        (list-index (lambda (name) (equal? name (audio-preset ui))) presets)
                        (eq? (menu model) 'preset) #:enabled? (pair? presets)
                        #:subtext (and (null? presets) "No input preset"))
            (kit-button-row "audio-tools"
                            (kit-button "audio-easyeffects" "Open EasyEffects" #:icon "equalizer"))
            (kit-section "audio-apps" "APPS"))
      (if (null? streams)
          (list (kit-placeholder "audio-no-apps" "music_off" "No apps playing audio"))
          (append-map (lambda (stream index) (stream-nodes model stream index))
                      streams (iota (length streams))))))))

(define (request! model node action)
  (and node (sender model)
       (audio-request! (page-ui model) node action (panel-send-to (sender model) "audio"))))

(define (suffix-id key prefix)
  (kit-suffix key prefix))

(define (toggle-menu! model value)
  (set-menu! model (and (not (equal? (menu model) value)) value))
  #t)

(define (route-option model key)
  (any (lambda (stream)
         (let ((index (kit-select-option (format #f "audio-route-~a" (field stream "id")) key)))
           (and index (cons stream index))))
       (of-kind model "applications" "playback")))

(define (page-activate! model key send!)
  (set-sender! model send!)
  (let ((ui (page-ui model))
        (audio-send (panel-send-to send! "audio")))
    (cond
      ((equal? key "audio-sink-mute")
       (let ((node (default-node model "outputs" "sink")))
         (request! model node `((action . "mute") (value . ,(not (eq? (field node "mute") #t)))))))
      ((equal? key "audio-source-mute")
       (let ((node (default-node model "inputs" "source")))
         (request! model node `((action . "mute") (value . ,(not (eq? (field node "mute") #t)))))))
      ((or (suffix-id key "audio-output-") (suffix-id key "audio-input-"))
       => (lambda (id) (request! model (find-node model id) '((action . "default")))))
      ((kit-suffix key "audio-bluetooth-")
       => (lambda (index)
            (let ((devices (offline model)))
              (and (< index (length devices))
                   (audio-select-bluetooth! ui (list-ref devices index) audio-send
                                            (panel-send-to send! "bluetooth") (panel-monotonic-ms))))))
      ((equal? key "audio-preset") (toggle-menu! model 'preset))
      ((kit-select-option "audio-preset" key)
       => (lambda (index)
            (set-menu! model #f)
            (and (< index (length (audio-presets ui)))
                 (audio-load-preset! ui (list-ref (audio-presets ui) index)))
            #t))
      ((equal? key "audio-easyeffects") (audio-open-easyeffects! ui))
      ((suffix-id key "audio-route-") => (lambda (id) (toggle-menu! model id)))
      ((route-option model key)
       => (lambda (choice)
            (let ((sinks (of-kind model "outputs" "sink")))
              (set-menu! model #f)
              (and (< (cdr choice) (length sinks))
                   (audio-route! ui (car choice) (list-ref sinks (cdr choice))))
              #t)))
      (else #f))))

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

(define (slide! model message)
  (let ((sliders (append
                  (list (cons "audio-sink" (default-node model "outputs" "sink"))
                        (cons "audio-source" (default-node model "inputs" "source")))
                  (map (lambda (stream) (cons (format #f "audio-app-~a" (field stream "id")) stream))
                       (of-kind model "applications" "playback")))))
    (any (lambda (slider)
           (let ((key (car slider)) (node (cdr slider)))
             (and node
                  (not (and (member key '("audio-sink" "audio-source"))
                            (eq? (field node "mute") #t)))
                  (let ((value (kit-slider-value key message (shown-volume model node) 0.05)))
                    (and value
                         (begin (want! model node value)
                                (flush! model)
                                #t))))))
         sliders)))

(define (page-input! model message send!)
  (set-sender! model send!)
  (cond ((and (menu model)
              (equal? (kit-field-of message "event") "keypress")
              (equal? (kit-field-of message "name") "Escape"))
         (set-menu! model #f)
         #t)
        (else (slide! model message))))

(define (page-tick! model _now)
  (let* ((ui (page-ui model))
         (now (panel-monotonic-ms))
         (programs (audio-poll! ui))
         (flushed (flush! model)))
    (audio-tick! ui now)
    (when (and (visible? model)
               (or (not (refreshed model)) (>= (- now (refreshed model)) refresh-ms)))
      (set-refreshed! model now)
      (refresh! model))
    (or programs flushed)))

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
