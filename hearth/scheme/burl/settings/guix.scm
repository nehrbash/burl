(define-module (burl settings guix)
  #:declarative? #f
  #:use-module (burl panel-kit)
  #:use-module (burl settings kit)
  #:use-module (burl settings store)
  #:use-module ((burl panels guix)
                #:select (make-guix-ui guix-ui-update! guix-ui-activate! guix-ui-input!
                          guix-ui-start! guix-ui-tick! guix-ui-status guix-ui-confirming
                          guix-ui-actions guix-ui-busy? guix-ui-running guix-ui-log
                          guix-ui-channels guix-ui-checking? guix-ui-gc-summary
                          guix-ui-gc-running? guix-ui-editor guix-ui-query guix-ui-results
                          guix-ui-searching? guix-ui-installed guix-ui-last-exit channel-summary))
  #:use-module (srfi srfi-1)
  #:use-module (srfi srfi-9)
  #:export (page-id page-title page-icon make-page page-nodes page-activate! page-input!
            page-tick! page-message! page-worker-specs page-show!))

(define page-id "guix")
(define page-title "Guix")
(define page-icon "deployed_code")

(define max-rows 60)

(define-record-type <page>
  (%make-page ui log-open focused)
  page?
  (ui page-ui)
  (log-open log-open? set-log-open!)
  (focused focused? set-focused!))

(define (make-page context)
  (%make-page (make-guix-ui #:start (lambda* (argv #:key (timeout-ms 30000))
                                      (context-run context argv #:timeout-ms timeout-ms))
                            #:poll (lambda (handle) (context-poll context handle)))
              #f #f))

(define (page-show! model _send!) (guix-ui-start! (page-ui model)))

(define (channel-nodes model)
  (let ((channels (guix-ui-channels (page-ui model))))
    (map (lambda (channel index)
           (let ((summary (channel-summary channel)))
             (kit-item (format #f "guix-channel-~a" index) (car channel)
                       #:subtext (cadr summary) #:input? #f
                       #:icon (case (car summary)
                                ((current) "check_circle") ((behind) "arrow_circle_up") (else "help"))
                       #:trailing (list (kit-text (format #f "guix-channel-~a-state" index)
                                                  (caddr summary)
                                                  #:color (kit-color "onSurfaceVariant"))))))
         channels (iota (length channels)))))

(define (confirmation-nodes ui)
  (let* ((id (guix-ui-confirming ui))
         (action (and (string? id) (assoc id (guix-ui-actions ui)))))
    (and id
         (list (kit-note "guix-confirm-question"
                         (if (eq? id 'gc)
                             "Collect garbage now?"
                             (format #f "Run “~a”? This may need root." (if action (cadr action) id))))
               (kit-button-row "guix-confirm-row"
                               (kit-button "guix-confirm" "Run" #:icon "check_circle" #:style 'primary)
                               (kit-button "guix-cancel-confirm" "Cancel"))))))

(define (package-nodes ui)
  (let ((results (guix-ui-results ui)))
    (append
     (map (lambda (package index)
            (let ((owned (assoc (car package) (guix-ui-installed ui))))
              (kit-item (format #f "guix-package-~a" index) (car package)
                        #:subtext (caddr package) #:input? #f
                        #:icon (if owned "check_circle" "radio_button_unchecked")
                        #:trailing
                        (list (kit-text (format #f "guix-package-~a-version" index)
                                        (if owned
                                            (format #f "~a · ~a" (cddr owned) (cadr owned))
                                            (cadr package))
                                        #:color (kit-color (if owned "primary" "onSurfaceVariant")))))))
          (take results (min max-rows (length results)))
          (iota (min max-rows (length results))))
     (list (cond ((guix-ui-searching? ui) (kit-note "guix-search-state" "Searching…"))
                 ((and (not (string-null? (guix-ui-query ui))) (null? results))
                  (kit-note "guix-search-state"
                            (format #f "No package matches “~a”" (guix-ui-query ui))))
                 (else #f))))))

(define (page-nodes model)
  (let* ((ui (page-ui model))
         (busy? (guix-ui-busy? ui))
         (lines (guix-ui-log ui))
         (exit (guix-ui-last-exit ui))
         (confirmation (confirmation-nodes ui)))
    (apply
     kit-column "guix" `((width . ,(kit-width)) (gap . 2))
     (append
      (list (kit-section "guix-channels" "CHANNELS" #:first? #t))
      (channel-nodes model)
      (list (kit-button-row "guix-check-row"
                            (kit-button "guix-check"
                                        (if (guix-ui-checking? ui) "Checking…" "Check upstream")
                                        #:icon "cloud_sync" #:enabled? (not (guix-ui-checking? ui))))
            (kit-section "guix-rebuild" "REBUILD"))
      (list (apply kit-button-row "guix-actions"
                   (map (lambda (action)
                          (kit-button (string-append "guix-run-" (car action)) (cadr action)
                                      #:icon "play_arrow"
                                      #:enabled? (and (not busy?) (not (guix-ui-confirming ui)))))
                        (guix-ui-actions ui))))
      (or confirmation '())
      (list (kit-section "guix-store" "STORE")
            (kit-row "guix-gc-row-box"
                     (list (kit-column "guix-gc-labels"'((grow . 1) (shrink . 1))
                                       (kit-text "guix-gc-title" "Collect garbage")
                                       (kit-text "guix-gc-detail" (guix-ui-gc-summary ui)
                                                 #:size 'small #:wrap? #t
                                                 #:color (kit-color "onSurfaceVariant")))
                           (kit-button "guix-gc" (if (guix-ui-gc-running? ui) "Running…" "Collect")
                                       #:icon "cleaning_services"
                                       #:enabled? (and (not busy?) (not (guix-ui-confirming ui))))))
            (kit-section "guix-activity" "ACTIVITY")
            (kit-note "guix-status" (guix-ui-status ui))
            (and (guix-ui-running ui)
                 (kit-button-row "guix-cancel-row" (kit-button "guix-cancel" "Cancel" #:icon "stop")))
            (kit-item "guix-log-toggle" "Output"
                      #:icon (if (log-open? model) "expand_less" "expand_more")
                      #:subtext (if (null? lines) "Nothing run yet"
                                    (format #f "~a line(s)" (length lines)))
                      #:trailing (if (and exit (not (zero? exit)))
                                     (list (kit-text "guix-exit" (format #f "exit ~a" exit)
                                                     #:color (kit-color "error")))
                                     '())))
      (if (log-open? model)
          (map (lambda (line index)
                 (kit-note (format #f "guix-log-~a" index) line))
               lines (iota (length lines)))
          '())
      (list (kit-section "guix-packages" "PACKAGES")
            (kit-field "guix-search" (guix-ui-editor ui) (focused? model) "Search packages"))
      (package-nodes ui)))))

(define (action-of key)
  (cond ((not (string? key)) #f)
        ((assoc-ref '(("guix-confirm" . confirm) ("guix-cancel-confirm" . dismiss) ("guix-cancel" . cancel)
                      ("guix-check" . check) ("guix-gc" . gc) ("guix-search" . search))
                    key))
        ((string-prefix? "guix-run-" key) (list 'run (substring key (string-length "guix-run-"))))
        (else #f)))

(define (page-activate! model key send!)
  (let ((ui (page-ui model))
        (was-focused (focused? model)))
    (set-focused! model (equal? key "guix-search"))
    (cond
      ((equal? key "guix-search") (not was-focused))
      ((equal? key "guix-log-toggle") (set-log-open! model (not (log-open? model))) #t)
      (else (guix-ui-activate! ui (action-of key) (panel-send-to send! "guix"))))))

(define (page-input! model message send!)
  (cond ((and (equal? (kit-field-of message "event") "keypress")
              (equal? (kit-field-of message "name") "Escape")
              (not (guix-ui-confirming (page-ui model))))
         (and (focused? model) (begin (set-focused! model #f) #t)))
        (else (guix-ui-input! (page-ui model) message (action-of (kit-field-of message "key"))
                              (panel-send-to send! "guix")))))

(define (page-tick! model _now) (guix-ui-tick! (page-ui model) (panel-monotonic-ms)))

(define (page-message! model worker message _send!)
  (and (equal? worker "guix") (guix-ui-update! (page-ui model) message)))

(define (page-worker-specs _model) (list (panel-worker "guix" "hearth-guix" #("serve"))))
