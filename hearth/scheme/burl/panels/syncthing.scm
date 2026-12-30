(define-module (burl panels syncthing)
  #:declarative? #f
  #:use-module (burl panel-kit)
  #:use-module (burl popout-kit)
  #:use-module (burl tabs)
  #:use-module (hearth ui)
  #:use-module (hearth controls)
  #:use-module (hearth theme)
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
                      tab pending url launch jobs)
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
  (jobs jobs set-jobs!))

(define* (make-syncthing-ui #:key (url (configured-url)) (launch run-detached))
  (%make-syncthing-ui '() '() #f #f #f #f "" 0 "Loading Syncthing…" "folders" #f url launch '()))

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

(define (indexed key prefix)
  (and (string? key) (string-prefix? prefix key)
       (let ((index (string->number (substring key (string-length prefix)))))
         (and (exact-integer? index) (>= index 0) index))))

(define (blocked? model) (or (pending? model) (busy? model)))

(define (select-tab! model tab)
  (and (not (equal? (syncthing-ui-tab model) tab))
       (begin (set-tab! model tab) #t)))

(define (request! model send type entry)
  (send `((type . ,type) (id . ,(field entry "id"))))
  (set-pending! model #t)
  #t)

(define (syncthing-ui-activate! model key send)
  (let ((scan (indexed key "syncthing-scan-"))
        (pause-folder (indexed key "syncthing-pause-folder-"))
        (pause-device (indexed key "syncthing-pause-device-")))
    (define (entry list index) (and index (< index (length list)) (list-ref list index)))
    (cond
      ((equal? key "syncthing-tab-folders") (select-tab! model "folders"))
      ((equal? key "syncthing-tab-devices") (select-tab! model "devices"))
      ((equal? key "syncthing-web") (open-web! model))
      ((blocked? model) #f)
      ((equal? key "syncthing-refresh")
       (send '((type . "refresh")))
       (set-pending! model #t)
       #t)
      ((and scan (entry (folders model) scan))
       => (lambda (folder)
            (and (not (eq? (field folder "paused") #t))
                 (request! model send "scan_folder" folder))))
      ((and pause-folder (entry (folders model) pause-folder))
       => (lambda (folder) (request! model send "pause_folder" folder)))
      ((and pause-device (entry (devices model) pause-device))
       => (lambda (device) (request! model send "pause_device" device)))
      (else #f))))

(define (syncthing-ui-input! model message send)
  (let ((event (field message "event")) (name (field message "name")))
    (cond
      ((equal? event "activate") (syncthing-ui-activate! model (field message "key") send))
      ((and (equal? event "keypress") (equal? name "Left")) (select-tab! model "folders"))
      ((and (equal? event "keypress") (equal? name "Right")) (select-tab! model "devices"))
      (else #f))))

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

(define (more-line key total shown muted)
  (and (> total shown)
       (layout-text key (format #f "and ~a more" (- total shown)) #:color muted)))

(define (progress-bar key fraction color)
  (layout-row key '((height . 4))
    (layout-fill (string-append key "-track") (theme-color 'surface-raised) #:radius 2)
    (list `((key . ,(string-append key "-fill")) (kind . "rect") (color . ,(theme-color color))
            (radius . 2)
            (layout . ((height . 4)
                       (width . ,(format #f "~a%" (whole (* 100 (max 0 (min 1 fraction))))))))))))

(define (entry-row key title details buttons . more)
  (layout-row key '((align . "center") (gap . 4) (padding . #(4 0 4 0)))
    (apply layout-column (string-append key "-body") '((grow . 1) (shrink . 1) (gap . 2))
           (layout-text (string-append key "-title") title)
           (append details more))
    (apply layout-row (string-append key "-buttons") '((gap . 2) (shrink . 0)) buttons)))

(define (folder-row model folder index)
  (let* ((suffix (number->string index)) (paused? (eq? (field folder "paused") #t))
         (blocked (blocked? model)))
    (entry-row
     (string-append "syncthing-folder-" suffix)
     (or (text-field folder "name") (field folder "id"))
     (list (pk-caption (string-append "syncthing-folder-state-" suffix) (folder-detail folder))
           (pk-caption (string-append "syncthing-folder-path-" suffix)
                       (or (text-field folder "path") "")))
     (list (pk-icon-button (string-append "syncthing-scan-" suffix) "refresh" "Rescan" #:size 30
                           #:enabled? (and (not blocked) (not paused?)))
           (pk-icon-button (string-append "syncthing-pause-folder-" suffix)
                           (if paused? "play_arrow" "pause") (if paused? "Resume" "Pause")
                           #:size 30 #:enabled? (not blocked)))
     (and (not paused?) (member (text-field folder "state") '("Syncing" "Out of sync"))
          (progress-bar (string-append "syncthing-progress-" suffix)
                        (num (field folder "progress")) 'primary)))))

(define (device-row model device index)
  (let ((suffix (number->string index)))
    (entry-row
     (string-append "syncthing-device-" suffix)
     (or (text-field device "name") (field device "id"))
     (list (pk-caption (string-append "syncthing-device-state-" suffix)
                       (device-detail device (updated model))))
     (list (pk-icon-button (string-append "syncthing-pause-device-" suffix)
                           (if (eq? (field device "paused") #t) "play_arrow" "pause")
                           (if (eq? (field device "paused") #t) "Resume" "Pause") #:size 30
                           #:enabled? (not (blocked? model)))))))

(define (syncthing-ui-nodes model)
  (let* ((muted (theme-color 'text-muted))
         (folders? (equal? (syncthing-ui-tab model) "folders"))
         (problem (or (error-text model) (action-error model)))
         (rows (if folders?
                   (map (lambda (folder index) (folder-row model folder index))
                        (take-up-to (folders model) folder-rows) (iota folder-rows))
                   (map (lambda (device index) (device-row model device index))
                        (take-up-to (devices model) device-rows) (iota device-rows)))))
    (pk-popout "syncthing" 380
      (list
       (layout-row "syncthing-header" '((align . "center") (gap . 4))
         (pk-title "syncthing-title" "Syncthing" #:style '((grow . 1)))
         (pk-icon-button "syncthing-refresh" "sync" "Refresh" #:enabled? (not (blocked? model)))
         (pk-icon-button "syncthing-web" "open_in_new" "Open web interface"
                         #:enabled? (and (available? model) (local-web-url (web-url model)) #t)))
       (pk-caption "syncthing-status" (header-status model) #:overflow "wrap")
       (tab-strip "syncthing-tabs"
                  '(("syncthing-tab-folders" "Folders" "folder")
                    ("syncthing-tab-devices" "Devices" "devices"))
                  (string-append "syncthing-tab-" (syncthing-ui-tab model)) 332)
       (and problem
            (pk-caption "syncthing-error" problem #:overflow "wrap" #:color (theme-color 'danger)))
       (apply layout-column "syncthing-items" '((gap . 8)) rows)
       (if folders?
           (more-line "syncthing-folders-more" (length (folders model)) folder-rows muted)
           (more-line "syncthing-devices-more" (length (devices model)) device-rows muted))))))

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
