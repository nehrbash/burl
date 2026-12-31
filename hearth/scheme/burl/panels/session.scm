(define-module (burl panels session)
  #:declarative? #f
  #:use-module (burl panel-kit)
  #:use-module (burl panel-view)
  #:use-module (burl system-worker)
  #:use-module (hearth components)
  #:use-module ((hearth ui) #:select (ui-field))
  #:use-module (hearth view)
  #:use-module (ice-9 match)
  #:use-module (srfi srfi-1)
  #:use-module (srfi srfi-9)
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
  (%make-session-ui settings confirming pending unbootable? status counter closed? drawing)
  session-ui?
  (settings settings)
  (confirming session-confirming set-confirming!)
  (pending pending set-pending!)
  (unbootable? unbootable? set-unbootable!)
  (status session-status set-status!)
  (counter counter set-counter!)
  (closed? session-closed? set-closed!)
  (drawing drawing))

(define* (make-session-ui #:optional (settings (load-burl-settings)))
  (%make-session-ui settings #f #f #f "Choose a session action" 0 #f (make-panel-view)))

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
  (set-status! model status)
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

(define (perform model send!)
  (lambda (action _message)
    (match action
      (('request id) (and (not (session-confirming model)) (request-action! model id send!)))
      ('confirm (confirm! model send!))
      ('cancel (and (session-confirming model) (cancel-confirmation! model))))))

(define (session-activate! model key send!)
  (panel-view-event! (drawing model) key (perform model send!)))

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
  (or (panel-view-event! (drawing model) message (perform model send!))
      (and (equal? (field message "event") "keypress")
           (match (field message "name")
             ("Escape"
              (if (session-confirming model)
                  (cancel-confirmation! model)
                  (begin (set-closed! model #t) #t)))
             ("Return" (and (session-confirming model) (confirm! model send!)))
             (_ #f)))))

(define tile-width 68)

(define (tile model entry)
  (let* ((id (car entry))
         (chosen? (equal? id (session-confirming model)))
         (idle? (not (or (session-confirming model) (pending model)))))
    (column #:width tile-width #:align "center" #:gap 6
      (icon-button (burl-setting (settings model) (list "session" "icons" (list-ref entry 4))
                                 (list-ref entry 5))
                   #f
                   (and idle? (not (disabled? model id)) (list 'request id))
                   #:checked? chosen? #:fill 'surface-raised #:size 56 #:icon-size 26
                   #:tone (if (equal? id "poweroff") 'danger 'primary))
      (caption (cadr entry) #:tone (if chosen? 'primary 'text)))))

(define (confirm-card model id)
  (column #:gap 8 #:align "center"
    (rule)
    (title (format #f "~a now?" (action-label id)))
    (caption (action-description model (assoc id session-entries)) #:overflow "wrap")
    (row #:gap 8 #:justify "center"
      (pill "Cancel" 'cancel #:width 130)
      (pill "Confirm" 'confirm #:tone (if (equal? id "poweroff") 'danger 'primary) #:width 130))))

(define (session-nodes model)
  (let ((confirming (session-confirming model))
        (entries (session-actions model)))
    (panel-view-nodes! (drawing model) "session-panel"
      (panel-body (+ 48 (* (length entries) (+ tile-width 8))) #:gap 14
        (title "Session" #:self "center")
        (row #:gap 8 #:justify "center" #:align "start"
          (map (lambda (entry) (tile model entry)) entries))
        (if confirming
            (confirm-card model confirming)
            (caption (session-status model) #:overflow "wrap" #:self "center"))))))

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
