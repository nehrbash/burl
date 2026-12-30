(define-module (burl panels session)
  #:declarative? #f
  #:use-module (burl panel-kit)
  #:use-module (burl popout-kit)
  #:use-module (burl system-worker)
  #:use-module (hearth ui)
  #:use-module (hearth controls)
  #:use-module (hearth theme)
  #:use-module (srfi srfi-1)
  #:use-module (srfi srfi-9)
  #:use-module (srfi srfi-13)
  #:export (make-session-ui session-actions session-activate! session-input!
            session-message! session-nodes session-data session-closed?
            session-confirming session-status session-pending?))

(define (field value key)
  (and (list? value) (ui-field value key)))

;; (id label needs-confirmation? description icon-setting default-icon); the
;; commands themselves stay in the system worker so the panel can only name an
;; action, never a command line.
(define session-entries
  '(("lock" "Lock" #f "Lock this session" "lock" "lock")
    ("logout" "Log out" #t "End this session and close every window" "logout" "logout")
    ("reboot" "Restart" #t "Restart the machine" "reboot" "cached")
    ("windows" "Windows" #t "Restart into Windows" "windows" "desktop_windows")
    ("hibernate" "Hibernate" #t "Suspend to disk and power down" "hibernate" "downloading")
    ("poweroff" "Shut down" #t "Shut the machine down" "shutdown" "power_settings_new")))

(define-record-type <session-ui>
  (%make-session-ui settings confirming pending unbootable? status counter view closed?)
  session-ui?
  (settings settings)
  (confirming session-confirming set-confirming!)
  (pending pending set-pending!)
  (unbootable? unbootable? set-unbootable!)
  (status session-status set-status!)
  (counter counter set-counter!)
  (view view set-view!)
  (closed? session-closed? set-closed!))

(define* (make-session-ui #:optional (settings (load-burl-settings)))
  (%make-session-ui settings #f #f #f "Choose a session action" 0 0 #f))

;; An action whose configured command is empty is not offered.
(define (session-actions model)
  (filter (lambda (entry) (pair? (session-command (settings model) (car entry))))
          session-entries))

(define (session-pending? model) (and (pending model) #t))

(define (session-data model)
  `((sensitive . #t) (surface . "session")
    (status . ,(session-status model))
    (confirming . ,(or (session-confirming model) 'null))))

(define (action-entry model id) (assoc id (session-actions model)))
(define (action-label id) (cadr (assoc id session-entries)))

;; Configured commands need not do what the label says.
(define (action-description model entry)
  (if (and (equal? (car entry) "hibernate")
           (equal? (last (session-command (settings model) "hibernate")) "suspend"))
      "Save the session to disk and power off"
      (cadddr entry)))

(define (touch! model status)
  (when status (set-status! model status))
  (set-view! model (+ 1 (view model)))
  #t)

(define (begin-confirmation! model id)
  (set-confirming! model id)
  (touch! model (format #f "Confirm: ~a" (action-label id))))

(define (cancel-confirmation! model)
  (set-confirming! model #f)
  (touch! model "Cancelled"))

(define (submit! model id send!)
  (set-confirming! model #f)
  (let ((request-id (format #f "session-~a" (+ 1 (counter model)))))
    (set-counter! model (+ 1 (counter model)))
    (catch #t
      (lambda ()
        (send! "system" (system-action-line request-id `((action . "session") (name . ,id))))
        (set-pending! model (cons request-id id))
        (touch! model (if (equal? id "windows")
                          "Restarting into Windows…"
                          (format #f "~a requested" (action-label id)))))
      (lambda _
        (set-pending! model #f)
        (touch! model (format #f "~a unavailable" (action-label id)))))))

(define (disabled? model id)
  (and (equal? id "windows") (unbootable? model)))

(define (request-action! model id send!)
  (let ((entry (action-entry model id)))
    (cond ((not entry) #f)
          ((pending model) #f)
          ((disabled? model id) #f)
          ((caddr entry) (begin-confirmation! model id))
          (else (submit! model id send!)))))

(define (confirm! model send!)
  (let ((id (session-confirming model)))
    (and id (action-entry model id) (not (pending model)) (submit! model id send!))))

(define (session-activate! model key send!)
  (cond
    ((equal? key "session-confirm") (confirm! model send!))
    ((equal? key "session-cancel") (and (session-confirming model) (cancel-confirmation! model)))
    ((session-confirming model) #f)
    ((and (string? key) (string-prefix? "session-action-" key))
     (request-action! model (substring key (string-length "session-action-")) send!))
    (else #f)))

(define (session-message! model worker-name message)
  (unless (equal? worker-name "system") (error "Unknown session worker" worker-name))
  (let ((request (pending model)))
    (cond
      ((equal? (field message "type") "unavailable")
       (set-pending! model #f)
       (touch! model "Session service unavailable"))
      ((not (and request (equal? (field message "type") "result")
                 (equal? (field message "request_id") (car request))))
       #f)
      (else
        (set-pending! model #f)
        (if (equal? (field message "status") "applied")
            ;; Otherwise the panel is still up after unlocking or waking.
            (begin (set-closed! model #t)
                   (touch! model "Request accepted"))
            (let ((text (field message "error")))
              (when (equal? (cdr request) "windows") (set-unbootable! model #t))
              (touch! model (format #f "Failed: ~a"
                                    (if (string? text) text "unknown error")))))))))

(define (session-input! model message send!)
  (let ((event (field message "event")) (name (field message "name")))
    (cond
      ((equal? event "activate") (session-activate! model (field message "key") send!))
      ((equal? event "keypress")
       (cond ((equal? name "Escape")
              (if (session-confirming model)
                  (cancel-confirmation! model)
                  (begin (set-closed! model #t) #t)))
             ((and (equal? name "Return") (session-confirming model))
              (confirm! model send!))
             (else #f)))
      (else #f))))

(define tile-width 68)

(define (confirm-row model id)
  (layout-column "session-confirm-card" '((gap . 8) (align . "center"))
    (pk-divider "session-confirm-divider")
    (pk-title "session-confirm-title" (format #f "~a now?" (action-label id)))
    (pk-caption "session-confirm-detail" (action-description model (assoc id session-entries))
                #:overflow "wrap")
    (layout-row "session-confirm-buttons" '((gap . 8) (justify . "center"))
      (pk-button "session-cancel" "Cancel" #:layout '((width . 130)))
      (pk-button "session-confirm" "Confirm"
                 #:style (if (equal? id "poweroff") 'danger 'primary)
                 #:layout '((width . 130))))))

(define (session-nodes model)
  (let* ((confirming (session-confirming model))
         (idle? (and (not confirming) (not (pending model))))
         (tile
           (lambda (entry)
             (let* ((id (car entry)) (suffix (string-append "-" id))
                    (chosen? (equal? id confirming)))
               (layout-column (string-append "session-tile" suffix)
                              `((width . ,tile-width) (align . "center") (gap . 6))
                 (pk-icon-button (string-append "session-action" suffix)
                                 (burl-setting (settings model) (list "session" "icons" (list-ref entry 4))
                                               (list-ref entry 5))
                                 #f
                                 #:enabled? (and idle? (not (disabled? model id)))
                                 #:checked? chosen? #:tonal? #t #:size 56 #:icon-size 26
                                 #:color (if (equal? id "poweroff") 'danger 'primary))
                 (pk-caption (string-append "session-name" suffix) (cadr entry)
                             #:color (theme-color (if chosen? 'primary 'text)))))))
         (entries (session-actions model)))
    (pk-popout "session" (+ 48 (* (length entries) (+ tile-width 8)))
      (list
       (pk-title "session-title" "Session" #:style '((self . "center")))
       (apply layout-row "session-tiles" '((gap . 8) (justify . "center") (align . "start"))
              (map tile entries))
       (and (not confirming)
            (pk-caption "session-status" (session-status model) #:overflow "wrap"
                        #:style '((self . "center"))))
       (and confirming (confirm-row model confirming)))
      #:gap 14)))

;;; Panel hooks for (hearth panel-host)

(export make-panel panel-nodes panel-data panel-message! panel-activate! panel-worker-specs panel-input! panel-closed?)
(define (make-panel _name) (make-session-ui))
(define (panel-nodes model) (session-nodes model))
(define (panel-data model) (session-data model))
(define (panel-worker-specs _model) (list (system-worker-spec "system")))
(define (panel-message! model worker message _send!) (session-message! model worker message))
(define (panel-activate! model key send!) (session-activate! model key send!))
(define (panel-input! model message channel _epoch _applied _sequence send!)
  (and (equal? channel "desktop") (session-input! model message send!)))
(define (panel-closed? model) (session-closed? model))
