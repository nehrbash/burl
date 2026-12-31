(define-module (burl panels syncthing)
  #:declarative? #f
  #:use-module (burl panel-kit)
  #:use-module (burl panel-view)
  #:use-module (burl tabs)
  #:use-module ((hearth components) #:select (panel-body title caption icon-button progress))
  #:use-module (hearth view)
  #:use-module (hearth ui)
  #:use-module (ice-9 match)
  #:use-module (burl settings store)
  #:use-module (srfi srfi-1)
  #:use-module (srfi srfi-9)
  #:use-module (srfi srfi-13)
  #:export (make-syncthing-ui syncthing-ui-update! syncthing-ui-activate! syncthing-ui-input!
            syncthing-ui-nodes syncthing-ui-data syncthing-ui-status syncthing-ui-tab
            syncthing-ui-tick! local-web-url))

(define default-url "http://127.0.0.1:8384")

;; URL, when it names this machine; the web interface is never opened elsewhere.
(define (local-web-url url)
  (and (string? url)
       (any (lambda (prefix)
              (and (string-prefix? prefix url)
                   (let ((rest (substring url (string-length prefix))))
                     (or (string-null? rest) (memv (string-ref rest 0) '(#\: #\/))))))
            '("http://127.0.0.1" "http://localhost" "http://[::1]"
              "https://127.0.0.1" "https://localhost" "https://[::1]"))
       url))

(define (configured-url)
  (let ((env (getenv "HEARTH_SYNCTHING_URL")))
    (if (and env (not (string-null? env)))
        env
        (let ((value (catch #t
                       (lambda () (store-ref (make-store) '("services" "syncthingUrl") default-url))
                       (lambda _ default-url))))
          (if (and (string? value) (not (string-null? value))) value default-url)))))

(define (run-detached argv)
  (let ((program (start-program (append '("setsid" "-f") argv))))
    (lambda () (poll-program program))))

(define max-folders 24)
(define max-devices 24)
(define folder-rows 6)
(define device-rows 7)

(define (field value key) (and (list? value) (ui-field value key)))
(define (num value) (if (and (number? value) (real? value)) value 0))
(define (whole value) (inexact->exact (round value)))
(define (text-field value key) (let ((text (field value key))) (and (string? text) text)))

(define-record-type <syncthing-ui>
  (%make-syncthing-ui folders devices available error action-error busy summary updated status
                      tab pending url launch jobs drawing)
  syncthing-ui?
  (folders folders set-folders!)
  (devices devices set-devices!)
  (available available? set-available!)
  (error error-text set-error-text!)
  (action-error action-error set-action-error!)
  (busy busy? set-busy!)
  (summary summary set-summary!)
  (updated updated set-updated!)
  (status syncthing-ui-status set-status!)
  (tab syncthing-ui-tab set-tab!)
  (pending pending? set-pending!)
  (url web-url)
  (launch launcher)
  (jobs jobs set-jobs!)
  (drawing drawing))

(define* (make-syncthing-ui #:key (url (configured-url)) (launch run-detached))
  (%make-syncthing-ui '() '() #f #f #f #f "" 0 "Loading Syncthing…" "folders" #f url launch '()
                      (make-panel-view)))

(define (open-web! model)
  (let ((url (and (available? model) (local-web-url (web-url model)))))
    (and url
         (catch #t
           (lambda () (set-jobs! model (cons ((launcher model) (list "xdg-open" url)) (jobs model))) #t)
           (lambda _ (set-status! model "Cannot open the web interface") #t)))))

(define (syncthing-ui-tick! model _now)
  (set-jobs! model (remove (lambda (job) (job)) (jobs model)))
  #f)

(define (items value key)
  (let ((result (field value key)))
    (cond ((vector? result) (vector->list result))
          ((list? result) result)
          (else '()))))

(define (take-valid entries key limit)
  (let ((valid (filter (lambda (entry) (and (list? entry) (text-field entry key))) entries)))
    (if (> (length valid) limit) (take valid limit) valid)))

(define (syncthing-ui-update! model message)
  (let ((type (field message "type")))
    (cond
      ((equal? type "status")
       (set-folders! model (take-valid (items message "folders") "id" max-folders))
       (set-devices! model (take-valid (items message "devices") "id" max-devices))
       (set-available! model (eq? (field message "available") #t))
       (set-error-text! model (text-field message "error"))
       (set-action-error! model (text-field message "action_error"))
       (set-busy! model (eq? (field message "busy") #t))
       (set-summary! model (or (text-field message "summary") ""))
       (set-updated! model (num (field message "updated_ms")))
       (set-status! model (summary model))
       (unless (busy? model) (set-pending! model #f))
       #t)
      ((equal? type "unavailable")
       (set-pending! model #f)
       (set-available! model #f)
       (set-status! model "Syncthing service unavailable")
       #t)
      (else #f))))

(define (blocked? model) (or (pending? model) (busy? model)))

(define (select-tab! model tab)
  (and (not (equal? (syncthing-ui-tab model) tab))
       (begin (set-tab! model tab) #t)))

;; The entry may have left the list since it was drawn.
(define (request! model send type entries id)
  (let ((entry (find (lambda (entry) (equal? id (field entry "id"))) entries)))
    (and entry
         (not (and (equal? type "scan_folder") (eq? (field entry "paused") #t)))
         (begin (send `((type . ,type) (id . ,id)))
                (set-pending! model #t)
                #t))))

(define (perform! model action send)
  (cond
   ((eq? action 'web) (open-web! model))
   ((blocked? model) #f)
   (else
    (match action
      ('refresh (send '((type . "refresh"))) (set-pending! model #t) #t)
      (('scan id) (request! model send "scan_folder" (folders model) id))
      (('pause-folder id) (request! model send "pause_folder" (folders model) id))
      (('pause-device id) (request! model send "pause_device" (devices model) id))
      (_ #f)))))

;; EVENT is the key of a pressed node, or an input event.
(define (syncthing-ui-activate! model event send)
  (match (if (string? event)
             event
             (and (equal? (field event "event") "activate") (field event "key")))
    ("syncthing-tab-folders" (select-tab! model "folders"))
    ("syncthing-tab-devices" (select-tab! model "devices"))
    (_ (panel-view-event! (drawing model) event
                          (lambda (action _) (perform! model action send))))))

(define (syncthing-ui-input! model message send)
  (match (list (field message "event") (field message "name"))
    (("keypress" "Left") (select-tab! model "folders"))
    (("keypress" "Right") (select-tab! model "devices"))
    (_ (syncthing-ui-activate! model message send))))

(define (syncthing-ui-data model) '((surface . "syncthing")))

(define (join-parts parts) (string-join (filter string? parts) " · "))

(define (plural count word) (format #f "~a ~a~a" count word (if (= count 1) "" "s")))

(define (ago ms now)
  (and (> ms 0)
       (let ((seconds (max 0 (quotient (whole (- now ms)) 1000))))
         (cond ((< seconds 60) "just now")
               ((< seconds 3600) (format #f "~am ago" (quotient seconds 60)))
               ((< seconds 86400) (format #f "~ah ago" (quotient seconds 3600)))
               (else (format #f "~ad ago" (quotient seconds 86400)))))))

(define (connected-count model)
  (count (lambda (device) (eq? (field device "connected") #t)) (devices model)))

(define (header-status model)
  (cond ((not (available? model)) (syncthing-ui-status model))
        (else (format #f "~a · ~a of ~a devices connected" (summary model)
                      (connected-count model) (length (devices model))))))

(define (folder-detail folder)
  (let* ((state (or (text-field folder "state") "Unknown"))
         (paused? (eq? (field folder "paused") #t))
         (needed (whole (num (field folder "needed")))))
    (join-parts
      (list state
            (and (not paused?) (not (equal? state "Error"))
                 (format #f "~a%" (whole (* 100 (num (field folder "progress"))))))
            (and (> needed 0) (format #f "~a needed" (plural needed "item")))))))

(define (device-detail device now)
  (let ((completion (num (field device "completion")))
        (address (text-field device "address")))
    (join-parts
      (list (and (eq? (field device "paused") #t) "Paused")
            (if (eq? (field device "connected") #t)
                (if (and address (not (string-null? address)))
                    (string-append "Connected · " address)
                    "Connected")
                (let ((seen (ago (num (field device "last_seen_ms")) now)))
                  (if seen (string-append "Last seen " seen) "Never seen")))
            (and (>= completion 0) (format #f "~a%" (whole completion)))))))

(define (take-up-to items count)
  (if (> (length items) count) (take items count) items))

(define* (entry name details buttons #:optional fraction)
  (row #:align "center" #:gap 4 #:pad #(4 0 4 0)
    (column #:grow 1 #:min-width 0 #:gap 2
      (text name)
      (map (lambda (detail) (caption detail)) details)
      (and fraction (progress fraction #:height 4)))
    (row #:gap 2 #:shrink 0 buttons)))

(define (name-of item) (or (text-field item "name") (field item "id")))

(define (pause-button model item verb)
  (let ((paused? (eq? (field item "paused") #t)))
    (icon-button (if paused? "play_arrow" "pause") (if paused? "Resume" "Pause")
                 (and (not (blocked? model)) (list verb (field item "id"))) #:size 30)))

(define (folder-entry model folder)
  (let ((paused? (eq? (field folder "paused") #t)))
    (entry (name-of folder)
           (list (folder-detail folder) (or (text-field folder "path") ""))
           (list (icon-button "refresh" "Rescan"
                              (and (not (blocked? model)) (not paused?)
                                   (list 'scan (field folder "id")))
                              #:size 30)
                 (pause-button model folder 'pause-folder))
           (and (not paused?) (member (text-field folder "state") '("Syncing" "Out of sync"))
                (num (field folder "progress"))))))

(define (device-entry model device)
  (entry (name-of device)
         (list (device-detail device (updated model)))
         (list (pause-button model device 'pause-device))))

;; HEADING is #f inside a page that has its own.
(define* (syncthing-ui-nodes model #:key (heading "Syncthing"))
  (let* ((folders? (equal? (syncthing-ui-tab model) "folders"))
         (listed (if folders? (folders model) (devices model)))
         (shown (take-up-to listed (if folders? folder-rows device-rows)))
         (problem (or (error-text model) (action-error model))))
    (panel-view-nodes!
     (drawing model) "syncthing-panel"
     (panel-body 380
       (row #:align "center" #:gap 4
         (and heading (title heading #:grow 1))
         (icon-button "sync" "Refresh" (and (not (blocked? model)) 'refresh))
         (icon-button "open_in_new" "Open web interface"
                      (and (available? model) (local-web-url (web-url model)) 'web)))
       (caption (header-status model) #:overflow "wrap")
       (embed (tab-strip "syncthing-tabs"
                         '(("syncthing-tab-folders" "Folders" "folder")
                           ("syncthing-tab-devices" "Devices" "devices"))
                         (string-append "syncthing-tab-" (syncthing-ui-tab model)) 332))
       (and problem (caption problem #:tone 'danger #:overflow "wrap"))
       (column #:gap 8
         (each (item shown #:key (field item "id"))
           ((if folders? folder-entry device-entry) model item)))
       (and (> (length listed) (length shown))
            (text (format #f "and ~a more" (- (length listed) (length shown)))
                  #:tone 'text-muted))))))

;;; Panel hooks for (hearth panel-host)

(export make-panel panel-nodes panel-data panel-message! panel-activate! panel-worker-specs panel-input!
        panel-tick!)
(define (make-panel _name) (make-syncthing-ui))
(define (panel-tick! model now) (syncthing-ui-tick! model now))
(define (panel-nodes model) (syncthing-ui-nodes model))
(define (panel-data model) (syncthing-ui-data model))
(define (panel-worker-specs _model) (list (panel-worker "syncthing" "hearth-syncthing" #())))
(define (panel-message! model worker message _send!)
  (unless (equal? worker "syncthing") (error "Unknown syncthing worker" worker))
  (syncthing-ui-update! model message))
(define (panel-activate! model key send!) (syncthing-ui-activate! model key (panel-send-to send! "syncthing")))
(define (panel-input! model message channel _epoch _applied _sequence send!)
  (and (equal? channel "desktop") (syncthing-ui-input! model message (panel-send-to send! "syncthing"))))
