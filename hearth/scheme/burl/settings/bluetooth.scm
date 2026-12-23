(define-module (burl settings bluetooth)
  #:declarative? #f
  #:use-module (burl panel-kit)
  #:use-module (burl settings kit)
  #:use-module (burl settings store)
  #:use-module (burl icons)
  #:use-module ((burl panels bluetooth)
                #:select (make-bluetooth-ui bluetooth-nodes bluetooth-message! bluetooth-activate!
                          bluetooth-disconnected! bluetooth-expire! bluetooth-challenge
                          bluetooth-inventory bluetooth-action! bluetooth-pending bluetooth-status
                          bluetooth-discoverable bluetooth-set-adapter! bluetooth-refresh-adapter!
                          bluetooth-auto-enable? bluetooth-toggle-auto-enable! bluetooth-poll!))
  #:use-module (srfi srfi-1)
  #:use-module (srfi srfi-9)
  #:export (page-id page-title page-icon make-page page-nodes page-activate! page-input!
            page-tick! page-message! page-worker-specs page-show! page-hide! page-subtitle
            page-back!))

(define page-id "bluetooth")
(define page-title "Connected devices")
(define page-icon "devices_other")

(define max-rows 32)
(define refresh-ms 5000)

;; VIEW is `main, `pairing or a device path.  SCANNING? records a scan this
;; page asked for, STOP? that it still has to be stopped.  WAKE is #f or
;; (PATH . on|off); JOBS are bluetoothctl runs as (NAME HANDLE . NEXT).
(define-record-type <page>
  (%make-page context ui view send refreshed visible? scanning? stop? wake jobs)
  page?
  (context context)
  (ui page-ui)
  (view view set-view!)
  (send sender set-sender!)
  (refreshed refreshed set-refreshed!)
  (visible? visible? set-visible!)
  (scanning? scanning? set-scanning!)
  (stop? stop? set-stop!)
  (wake wake set-wake!)
  (jobs jobs set-jobs!))

(define (field value key) (kit-field-of value key))

(define (make-page context)
  (%make-page context
              (make-bluetooth-ui
               #:start (lambda* (argv #:key (timeout-ms 5000))
                         (context-run context argv #:timeout-ms timeout-ms))
               #:poll (lambda (handle) (context-poll context handle))
               #:store (delay (context-store context)))
              'main #f #f #f #f #f #f '()))

;;; What the worker does not cover: blocking and wake-up

(define (address-of device)
  (let ((address (field device "address")))
    (and (string? address)
         (not (string-null? address))
         (string-every (lambda (c) (or (char-set-contains? char-set:hex-digit c) (char=? c #\:)))
                       address)
         address)))

(define (launch! model name argv next)
  (and (not (assoc name (jobs model)))
       (let ((handle (false-if-exception
                      (context-run (context model) argv #:timeout-ms 5000))))
         (and handle
              (begin (set-jobs! model (cons (cons* name handle next) (jobs model))) #t)))))

(define (poll-jobs! model)
  (let ((done (filter-map (lambda (job)
                            (let ((result (context-poll (context model) (cadr job))))
                              (and result (cons job result))))
                          (jobs model))))
    (set-jobs! model (remove (lambda (job) (assq job done)) (jobs model)))
    (for-each (lambda (entry) ((cddr (car entry)) (cadr entry) (caddr entry))) done)
    (pair? done)))

(define (parse-wake text)
  (cond ((string-contains text "WakeAllowed: yes") 'on)
        ((string-contains text "WakeAllowed: no") 'off)
        (else #f)))

(define (read-wake! model device)
  (let ((path (field device "path"))
        (address (address-of device)))
    (and address
         (launch! model "info" (list "bluetoothctl" "info" address)
                  (lambda (ok? output)
                    (let ((state (and ok? (parse-wake output))))
                      (set-wake! model (and state (cons path state)))))))))

(define (wake-of model path)
  (and (wake model) (equal? (car (wake model)) path) (cdr (wake model))))

(define (set-blocked! model device blocked?)
  (let ((address (address-of device)))
    (and address
         (launch! model "block"
                  (list "bluetoothctl" (if blocked? "block" "unblock") address)
                  (lambda (_ok? _output) #t)))))

(define (set-wake-allowed! model device allowed?)
  (let ((address (address-of device)))
    (and address
         (launch! model "wake"
                  (list "bluetoothctl" "wake" address (if allowed? "on" "off"))
                  (lambda (_ok? _output) (read-wake! model device))))))

(define (adapter model)
  (let ((adapters (bluetooth-inventory (page-ui model) "adapters")))
    (and (pair? adapters) (car adapters))))

(define (powered? model)
  (let ((adapter (adapter model))) (and adapter (eq? (field adapter "powered") #t))))

(define (devices model keep?)
  (let ((found (filter keep? (bluetooth-inventory (page-ui model) "devices"))))
    (take found (min max-rows (length found)))))

(define (name-of device)
  (let ((alias (field device "alias"))) (if (string? alias) alias "Unknown")))

(define (saved model)
  (sort (devices model (lambda (device) (eq? (field device "paired") #t)))
        (lambda (a b)
          (let ((ca (eq? (field a "connected") #t)) (cb (eq? (field b "connected") #t)))
            (if (eq? ca cb) (string<? (name-of a) (name-of b)) ca)))))

(define (unpaired model)
  (devices model (lambda (device) (not (eq? (field device "paired") #t)))))

(define (device-at model path)
  (find (lambda (device) (equal? (field device "path") path))
        (bluetooth-inventory (page-ui model) "devices")))

(define (device-icon-name device)
  (let ((icon (field device "icon")))
    (bluetooth-device-icon (if (string? icon) icon ""))))

;; What the pending action is doing to the device at PATH, or #f.
(define (progress-of model path)
  (let ((pending (bluetooth-pending (page-ui model))))
    (and pending
         (equal? (assq-ref pending 'path) path)
         (assoc-ref '(("connect" . "Connecting…") ("disconnect" . "Disconnecting…"))
                    (assq-ref pending 'kind)))))

(define (device-status model device)
  (let ((battery (field device "battery_percentage")))
    (cond ((progress-of model (field device "path")))
          ((not (eq? (field device "connected") #t)) "Saved")
          ((integer? battery) (format #f "Connected • ~a%" battery))
          (else "Connected"))))

(define (main-nodes model)
  (let ((on? (powered? model))
        (ui (page-ui model))
        (known (saved model)))
    (append
     (cons*
      (kit-toggle "bluetooth-power" "Bluetooth" on? #:enabled? (and (adapter model) #t))
      (kit-toggle "bluetooth-autoenable" "Enable Bluetooth at startup" (bluetooth-auto-enable? ui)
                  #:subtext "Turn on adapters when Burl starts or an adapter is connected. Manual off lasts until the next start.")
      (cond ((not on?) (list (kit-placeholder "bluetooth-off" "bluetooth_disabled" "Bluetooth disabled")))
            ((null? known) (list (kit-placeholder "bluetooth-empty" "devices_other" "No saved devices")))
            (else
             (append-map
              (lambda (device index)
                (list
                 (kit-item (format #f "bluetooth-device-~a" index) (name-of device)
                           #:subtext (device-status model device) #:icon (device-icon-name device)
                           #:selected? (eq? (field device "connected") #t))
                 (kit-button (format #f "bluetooth-info-~a" index) "Device settings" #:icon "settings")))
              known (iota (length known))))))
     (cons*
      (kit-nav "bluetooth-pair" "add" "Pair new device")
      (kit-toggle "bluetooth-discoverable" "Discoverable" (eq? (bluetooth-discoverable ui) #t)
                  #:subtext "Allow nearby devices to find this one" #:enabled? on?)
      (kit-toggle "bluetooth-pairable" "Pairable" (and on? (eq? (field (adapter model) "pairable") #t))
                  #:subtext "Allow nearby devices to pair with this one" #:enabled? on?)
      '()))))

(define (pairing-nodes model)
  (let ((adapter (adapter model))
        (found (unpaired model)))
    (cons*
     (kit-toggle "bluetooth-scan" "Scan for devices" (and adapter (eq? (field adapter "discovering") #t))
                 #:enabled? (powered? model))
     (if (null? found)
         (list (kit-placeholder "bluetooth-none" "bluetooth_searching" "No new devices found yet"))
         (map (lambda (device index)
                (kit-item (format #f "bluetooth-new-~a" index) (name-of device)
                          #:subtext (field device "address") #:icon (device-icon-name device)))
              found (iota (length found)))))))

(define (device-nodes model path)
  (let ((device (device-at model path)))
    (if (not device)
        (list (kit-placeholder "bluetooth-gone" "bluetooth_disabled" "Device no longer observed"))
        (let ((battery (field device "battery_percentage"))
              (connected? (eq? (field device "connected") #t))
              (progress (progress-of model path))
              (wake (wake-of model path)))
          (cons*
           (kit-info "bluetooth-address" "Address" (field device "address"))
           (and (integer? battery) (kit-info "bluetooth-battery" "Battery" (format #f "~a%" battery)))
           (kit-toggle "bluetooth-connected" "Connected" connected?
                       #:subtext progress #:enabled? (not progress))
           (kit-toggle "bluetooth-trusted" "Trusted" (eq? (field device "trusted") #t)
                       #:subtext "Allow this device to connect automatically")
           (kit-toggle "bluetooth-blocked" "Blocked" (eq? (field device "blocked") #t)
                       #:subtext "Prevent this device from connecting")
           (kit-toggle "bluetooth-wake" "Wake allowed" (eq? wake 'on)
                       #:subtext "Allow this device to wake the system" #:enabled? (and wake #t))
           (list (kit-button-row "bluetooth-device-actions"
                                 (and (not (eq? (field device "paired") #t))
                                      (kit-button "bluetooth-do-pair" "Pair"))
                                 (kit-button "bluetooth-remove" "Forget device" #:style 'danger))))))))

(define prompt-prefix "bluetooth-prompt/")

(define (prefixed node)
  (map (lambda (entry)
         (case (car entry)
           ((key parent) (cons (car entry) (string-append prompt-prefix (cdr entry))))
           ((children) (cons 'children
                             (list->vector (map (lambda (key) (string-append prompt-prefix key))
                                                (vector->list (cdr entry))))))
           (else entry)))
       node))

;; The pairing prompt is the panel's own, keypad and all.
(define (prompt-nodes model)
  (list (map prefixed
             (remove (lambda (node) (equal? (assq-ref node 'key) "bluetooth-focus"))
                     (vector->list (bluetooth-nodes (page-ui model)))))))

(define (page-nodes model)
  (let ((ui (page-ui model)))
    (if (bluetooth-challenge ui)
        (apply kit-column "bluetooth" `((width . ,(kit-width))) (prompt-nodes model))
        (apply kit-column "bluetooth" `((width . ,(kit-width)) (gap . 2))
               (cons (kit-note "bluetooth-status" (bluetooth-status ui))
                     (case (view model)
                       ((main) (main-nodes model))
                       ((pairing) (pairing-nodes model))
                       (else (device-nodes model (view model)))))))))

(define (page-subtitle model)
  (case (view model)
    ((main) #f)
    ((pairing) "Pair new device")
    (else (let ((device (device-at model (view model))))
            (if device (name-of device) "Device")))))

(define (send-action! model send! path payload)
  (bluetooth-action! (page-ui model) path payload (panel-send-to send! "bluetooth")))

(define (scan! model send! value)
  (let ((adapter (adapter model)))
    (and adapter
         (send-action! model send! (field adapter "path") `((action . "discovery") (value . ,value)))
         (begin (set-scanning! model value) #t))))

;; A request made while another is pending is dropped, so the stop is retried.
(define (flush-stop! model send!)
  (when (and (stop? model) (scan! model send! #f))
    (set-stop! model #f)))

(define (stop-scan! model send!)
  (when (or (scanning? model)
            (and (eq? (view model) 'pairing) (adapter model)
                 (eq? (field (adapter model) "discovering") #t)))
    (set-stop! model #t)
    (flush-stop! model send!)))

(define (page-back! model send!)
  (stop-scan! model send!)
  (set-view! model 'main))

(define (toggle-connection! model send! device)
  (send-action! model send! (field device "path")
                `((action . ,(if (eq? (field device "connected") #t) "disconnect" "connect")))))

(define (page-activate! model key send!)
  (set-sender! model send!)
  (let ((ui (page-ui model))
        (adapter (adapter model)))
    (cond
      ((bluetooth-challenge ui)
       (and (string-prefix? prompt-prefix key)
            (begin (bluetooth-activate! ui (substring key (string-length prompt-prefix))
                                        (panel-send-to send! "bluetooth"))
                   #t)))
      ((equal? key "bluetooth-power")
       (and adapter (send-action! model send! (field adapter "path")
                                  `((action . "power") (value . ,(not (powered? model)))))))
      ((equal? key "bluetooth-autoenable") (bluetooth-toggle-auto-enable! ui))
      ((equal? key "bluetooth-discoverable")
       (bluetooth-set-adapter! ui "discoverable" (not (eq? (bluetooth-discoverable ui) #t))))
      ((equal? key "bluetooth-pairable")
       (and adapter
            (bluetooth-set-adapter! ui "pairable" (not (eq? (field adapter "pairable") #t)))))
      ((equal? key "bluetooth-pair")
       (and (powered? model)
            (begin (set-stop! model #f) (set-view! model 'pairing) (scan! model send! #t) #t)))
      ((equal? key "bluetooth-scan")
       (scan! model send! (not (and adapter (eq? (field adapter "discovering") #t)))))
      ((kit-suffix key "bluetooth-device-")
       => (lambda (index)
            (and (< index (length (saved model)))
                 (toggle-connection! model send! (list-ref (saved model) index)))))
      ((kit-suffix key "bluetooth-info-")
       => (lambda (index)
            (and (< index (length (saved model)))
                 (let ((device (list-ref (saved model) index)))
                   (set-view! model (field device "path"))
                   (read-wake! model device)
                   #t))))
      ((kit-suffix key "bluetooth-new-")
       => (lambda (index)
            (and (< index (length (unpaired model)))
                 (send-action! model send! (field (list-ref (unpaired model) index) "path")
                               '((action . "pair"))))))
      ((string? (view model))
       (let ((device (device-at model (view model))))
         (and device
              (cond
                ((equal? key "bluetooth-connected") (toggle-connection! model send! device))
                ((equal? key "bluetooth-trusted")
                 (send-action! model send! (view model)
                               `((action . "trust") (value . ,(not (eq? (field device "trusted") #t))))))
                ((equal? key "bluetooth-blocked")
                 (set-blocked! model device (not (eq? (field device "blocked") #t))))
                ((equal? key "bluetooth-wake")
                 (let ((state (wake-of model (view model))))
                   (and state (set-wake-allowed! model device (eq? state 'off)))))
                ((equal? key "bluetooth-do-pair")
                 (send-action! model send! (view model) '((action . "pair"))))
                ((equal? key "bluetooth-remove")
                 (and (send-action! model send! (view model) '((action . "remove")))
                      (begin (set-view! model 'main) #t)))
                (else #f)))))
      (else #f))))

(define (page-input! model message send!)
  (set-sender! model send!)
  (and (bluetooth-challenge (page-ui model))
       (equal? (kit-field-of message "event") "keypress")
       (equal? (kit-field-of message "name") "Escape")
       (begin (bluetooth-disconnected! (page-ui model) (panel-send-to send! "bluetooth"))
              #t)))

(define (page-tick! model _now)
  (let* ((ui (page-ui model))
         (before (bluetooth-challenge ui))
         (polled (bluetooth-poll! ui))
         (ran (poll-jobs! model))
         (now (panel-monotonic-ms)))
    (when (sender model)
      (bluetooth-expire! ui (panel-send-to (sender model) "bluetooth") (panel-wall-ms))
      (flush-stop! model (sender model)))
    (when (and (visible? model)
               (or (not (refreshed model)) (>= (- now (refreshed model)) refresh-ms)))
      (set-refreshed! model now)
      (bluetooth-refresh-adapter! ui))
    (or polled ran (not (eq? before (bluetooth-challenge ui))))))

(define (page-message! model worker message send!)
  (set-sender! model send!)
  (and (equal? worker "bluetooth")
       (begin
         (bluetooth-message! (page-ui model) (panel-service-envelope message "bluetooth")
                             (panel-send-to send! "bluetooth"))
         #t)))

(define (page-show! model send!)
  (set-sender! model send!)
  (set-visible! model #t)
  (set-refreshed! model #f))

(define (page-hide! model send!)
  (set-sender! model send!)
  (set-visible! model #f)
  (stop-scan! model send!)
  (set-view! model 'main))

(define (page-worker-specs _model) (list (panel-worker "bluetooth" "hearth-bluetooth" #())))
