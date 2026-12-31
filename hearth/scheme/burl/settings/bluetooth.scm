(define-module (burl settings bluetooth)
  #:declarative? #f
  #:use-module (burl panel-kit)
  #:use-module (burl panel-view)
  #:use-module (burl settings kit)
  #:use-module (burl settings store)
  #:use-module (burl icons)
  #:use-module (hearth components)
  #:use-module (hearth view)
  #:use-module (ice-9 match)
  #:use-module ((burl panels bluetooth)
                #:select (make-bluetooth-ui bluetooth-panel-view bluetooth-message! bluetooth-perform!
                          bluetooth-disconnected! bluetooth-expire! bluetooth-challenge
                          bluetooth-inventory bluetooth-action! bluetooth-pending bluetooth-status
                          bluetooth-discoverable bluetooth-refresh-adapter!
                          bluetooth-auto-enable? bluetooth-poll!))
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
  (%make-page context ui drawing view send refreshed visible? scanning? stop? wake jobs)
  page?
  (context context)
  (ui page-ui)
  (drawing drawing)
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
              (make-panel-view) 'main #f #f #f #f #f #f '()))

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

;; Actions of the panel's own shapes are carried out by it.
(define (request path verb . value)
  (list 'action path (cons (cons 'action verb)
                           (if (null? value) '() `((value . ,(car value)))))))

(define (toggle-connection device)
  (request (field device "path")
           (if (eq? (field device "connected") #t) "disconnect" "connect")))

(define (main-rows model)
  (let* ((adapter (adapter model))
         (on? (powered? model))
         (ui (page-ui model))
         (known (saved model))
         (discoverable? (eq? (bluetooth-discoverable ui) #t))
         (pairable? (and on? (eq? (field adapter "pairable") #t))))
    (list
     (form-toggle "Bluetooth" on? (and adapter (request (field adapter "path") "power" (not on?))))
     (form-toggle "Enable Bluetooth at startup" (bluetooth-auto-enable? ui) 'autoenable
                  #:detail "Turn on adapters when Burl starts or an adapter is connected. Manual off lasts until the next start.")
     (cond ((not on?) (form-placeholder "bluetooth_disabled" "Bluetooth disabled"))
           ((null? known) (form-placeholder "devices_other" "No saved devices"))
           (else
            (map (lambda (device)
                   (list
                    (form-item (name-of device) (toggle-connection device)
                               #:detail (device-status model device) #:glyph (device-icon-name device)
                               #:selected? (eq? (field device "connected") #t))
                    (pill "Device settings" (list 'info (field device "path")) #:glyph "settings")))
                 known)))
     (form-link "add" "Pair new device" (and on? 'pair-new))
     (form-toggle "Discoverable" discoverable? (and on? (list 'adapter "discoverable" (not discoverable?)))
                  #:detail "Allow nearby devices to find this one")
     (form-toggle "Pairable" pairable? (and on? (list 'adapter "pairable" (not pairable?)))
                  #:detail "Allow nearby devices to pair with this one"))))

(define (pairing-rows model)
  (let ((adapter (adapter model))
        (found (unpaired model)))
    (list
     (form-toggle "Scan for devices" (and adapter (eq? (field adapter "discovering") #t))
                  (and (powered? model) 'scan))
     (if (null? found)
         (form-placeholder "bluetooth_searching" "No new devices found yet")
         (map (lambda (device)
                (form-item (name-of device) (request (field device "path") "pair")
                           #:detail (field device "address") #:glyph (device-icon-name device)))
              found)))))

(define (device-rows model path)
  (let ((device (device-at model path)))
    (if (not device)
        (form-placeholder "bluetooth_disabled" "Device no longer observed")
        (let ((battery (field device "battery_percentage"))
              (connected? (eq? (field device "connected") #t))
              (trusted? (eq? (field device "trusted") #t))
              (blocked? (eq? (field device "blocked") #t))
              (progress (progress-of model path))
              (wake (wake-of model path)))
          (list
           (form-info "Address" (field device "address"))
           (and (integer? battery) (form-info "Battery" (format #f "~a%" battery)))
           (form-toggle "Connected" connected? (and (not progress) (toggle-connection device))
                        #:detail progress)
           (form-toggle "Trusted" trusted? (request path "trust" (not trusted?))
                        #:detail "Allow this device to connect automatically")
           (form-toggle "Blocked" blocked? (list 'block (not blocked?))
                        #:detail "Prevent this device from connecting")
           (form-toggle "Wake allowed" (eq? wake 'on) (and wake (list 'wake (eq? wake 'off)))
                        #:detail "Allow this device to wake the system")
           (button-row
             (and (not (eq? (field device "paired") #t))
                  (form-button "Pair" (request path "pair")))
             (form-button "Forget device" 'remove #:tone 'danger)))))))

(define (page-nodes model)
  (let ((ui (page-ui model)))
    (page-view-nodes!
     (drawing model) page-id
     ;; The pairing prompt is the panel's own, keypad and all.
     (if (bluetooth-challenge ui)
         (column (bluetooth-panel-view ui))
         (form
          (note (bluetooth-status ui))
          (case (view model)
            ((main) (main-rows model))
            ((pairing) (pairing-rows model))
            (else (device-rows model (view model)))))))))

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

(define (perform model action send!)
  (let ((ui (page-ui model))
        (path (view model)))
    (define (device) (and (string? path) (device-at model path)))
    (match action
      ('pair-new
       (and (powered? model)
            (begin (set-stop! model #f) (set-view! model 'pairing) (scan! model send! #t) #t)))
      ('scan
       (let ((adapter (adapter model)))
         (scan! model send! (not (and adapter (eq? (field adapter "discovering") #t))))))
      (('info path)
       (and=> (device-at model path)
              (lambda (device)
                (set-view! model path)
                (read-wake! model device)
                #t)))
      (('block blocked?) (and (device) (set-blocked! model (device) blocked?)))
      (('wake allowed?) (and (device) (set-wake-allowed! model (device) allowed?)))
      ('remove
       (and (device)
            (send-action! model send! path '((action . "remove")))
            (begin (set-view! model 'main) #t)))
      (_ (bluetooth-perform! ui action (panel-send-to send! "bluetooth"))))))

(define (page-activate! model key send!)
  (set-sender! model send!)
  (panel-view-event! (drawing model) key
                     (lambda (action _message) (perform model action send!))))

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
