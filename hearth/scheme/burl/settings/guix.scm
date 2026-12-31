(define-module (burl settings guix)
  #:declarative? #f
  #:use-module (burl panel-kit)
  #:use-module (burl panel-view)
  #:use-module (burl settings kit)
  #:use-module ((burl panels guix)
                #:select (make-guix-ui guix-ui-update! guix-ui-activate! guix-ui-input!
                          guix-ui-start! guix-ui-tick! guix-ui-status guix-ui-confirming
                          guix-ui-actions guix-ui-busy? guix-ui-running guix-ui-log
                          guix-ui-channels guix-ui-checking? guix-ui-gc-summary
                          guix-ui-gc-running? guix-ui-editor guix-ui-query guix-ui-results
                          guix-ui-searching? guix-ui-installed guix-ui-last-exit channel-summary))
  #:use-module (hearth components)
  #:use-module (hearth view)
  #:use-module ((text-editor) #:select (editor-cursor))
  #:use-module (srfi srfi-1)
  #:use-module (srfi srfi-9)
  #:export (page-id page-title page-icon make-page page-nodes page-activate! page-input!
            page-tick! page-message! page-worker-specs page-show!))

(define page-id "guix")
(define page-title "Guix")
(define page-icon "deployed_code")

(define max-rows 60)

(define-record-type <page>
  (%make-page ui drawing log-open focused)
  page?
  (ui page-ui)
  (drawing drawing)
  (log-open log-open? set-log-open!)
  (focused focused? set-focused!))

(define (make-page context)
  (%make-page (make-guix-ui #:start (lambda* (argv #:key (timeout-ms 30000))
                                      (context-run context argv #:timeout-ms timeout-ms))
                            #:poll (lambda (handle) (context-poll context handle)))
              (make-panel-view) #f #f))

(define (page-show! model _send!) (guix-ui-start! (page-ui model)))

(define (channel-rows ui)
  (map (lambda (channel)
         (let ((summary (channel-summary channel)))
           (form-item (car channel) #f #:detail (cadr summary)
                      #:glyph (case (car summary)
                                ((current) "check_circle") ((behind) "arrow_circle_up") (else "help"))
             (text (caddr summary) #:tone 'text-muted))))
       (guix-ui-channels ui)))

(define (confirmation-rows ui)
  (let* ((id (guix-ui-confirming ui))
         (action (and (string? id) (assoc id (guix-ui-actions ui)))))
    (and id
         (list (note (if (eq? id 'gc)
                         "Collect garbage now?"
                         (format #f "Run “~a”? This may need root." (if action (cadr action) id))))
               (button-row (form-button "Run" 'confirm #:glyph "check_circle" #:tone 'primary)
                        (form-button "Cancel" 'dismiss))))))

(define (package-rows ui)
  (let ((results (guix-ui-results ui)))
    (list
     (map (lambda (package)
            (let ((owned (assoc (car package) (guix-ui-installed ui))))
              (form-item (car package) #f #:detail (caddr package)
                         #:glyph (if owned "check_circle" "radio_button_unchecked")
                (text (if owned (format #f "~a · ~a" (cddr owned) (cadr owned)) (cadr package))
                      #:tone (if owned 'primary 'text-muted)))))
          (take results (min max-rows (length results))))
     (cond ((guix-ui-searching? ui) (note "Searching…"))
           ((and (not (string-null? (guix-ui-query ui))) (null? results))
            (note (format #f "No package matches “~a”" (guix-ui-query ui))))
           (else #f)))))

(define (page-view model)
  (let* ((ui (page-ui model))
         (idle? (not (or (guix-ui-busy? ui) (guix-ui-confirming ui))))
         (lines (guix-ui-log ui))
         (exit (guix-ui-last-exit ui)))
    (form
     (section "CHANNELS" #:first? #t)
     (channel-rows ui)
     (button-row (form-button (if (guix-ui-checking? ui) "Checking…" "Check upstream")
                    (and (not (guix-ui-checking? ui)) 'check) #:glyph "cloud_sync"))
     (section "REBUILD")
     (button-row (map (lambda (action)
                     (form-button (cadr action) (and idle? (list 'run (car action))) #:glyph "play_arrow"))
                   (guix-ui-actions ui)))
     (confirmation-rows ui)
     (section "STORE")
     (form-row
      (form-text "Collect garbage" (guix-ui-gc-summary ui) #t)
      (form-button (if (guix-ui-gc-running? ui) "Running…" "Collect") (and idle? 'gc)
            #:glyph "cleaning_services"))
     (section "ACTIVITY")
     (note (guix-ui-status ui))
     (and (guix-ui-running ui) (button-row (form-button "Cancel" 'cancel #:glyph "stop")))
     (form-item "Output" 'log
                #:glyph (if (log-open? model) "expand_less" "expand_more")
                #:detail (if (null? lines) "Nothing run yet" (format #f "~a line(s)" (length lines)))
       (and exit (not (zero? exit)) (text (format #f "exit ~a" exit) #:tone 'danger)))
     (and (log-open? model) (map (lambda (line) (note line)) lines))
     (section "PACKAGES")
     (form-field "Search packages" (guix-ui-query ui)
                 (and (focused? model) (editor-cursor (guix-ui-editor ui))) 'search)
     (package-rows ui))))

(define (page-nodes model) (page-view-nodes! (drawing model) page-id (page-view model)))

(define (action-at model key) (panel-view-action (drawing model) key))

(define (page-activate! model key send!)
  (let ((action (action-at model key))
        (was-focused (focused? model)))
    (set-focused! model (eq? action 'search))
    (case action
      ((search) (not was-focused))
      ((log) (set-log-open! model (not (log-open? model))) #t)
      (else (guix-ui-activate! (page-ui model) action (panel-send-to send! "guix"))))))

(define (page-input! model message send!)
  (cond ((and (equal? (kit-field-of message "event") "keypress")
              (equal? (kit-field-of message "name") "Escape")
              (not (guix-ui-confirming (page-ui model))))
         (and (focused? model) (begin (set-focused! model #f) #t)))
        (else (guix-ui-input! (page-ui model) message
                              (action-at model (kit-field-of message "key"))
                              (panel-send-to send! "guix")))))

(define (page-tick! model _now) (guix-ui-tick! (page-ui model) (panel-monotonic-ms)))

(define (page-message! model worker message _send!)
  (and (equal? worker "guix") (guix-ui-update! (page-ui model) message)))

(define (page-worker-specs _model) (list (panel-worker "guix" "hearth-guix" #("serve"))))
