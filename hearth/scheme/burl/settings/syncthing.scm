(define-module (burl settings syncthing)
  #:declarative? #f
  #:use-module (burl settings kit)
  #:use-module (burl panel-kit)
  #:use-module ((burl panels syncthing)
                #:select (make-syncthing-ui syncthing-ui-update! syncthing-ui-nodes
                          syncthing-ui-activate! syncthing-ui-input! syncthing-ui-tick!))
  #:use-module (text-editor)
  #:use-module (srfi srfi-1)
  #:use-module (srfi srfi-9)
  #:use-module (srfi srfi-13)
  #:export (page-id page-title page-icon make-page page-nodes page-activate! page-input!
            page-tick! page-message! page-worker-specs page-hide!))

(define page-id "syncthing")
(define page-title "Syncthing")
(define page-icon "sync")

(define prefix "syncthing/")
(define default-url "http://127.0.0.1:8384")

;; (NAME KEY SETTING PLACEHOLDER SUPPORTING)
(define fields
  '((url "syncthing-url" "syncthingUrl" "Local API address"
         "Local HTTP endpoint; default http://127.0.0.1:8384")
    (config "syncthing-config" "syncthingConfigPath" "~/.local/state/syncthing/config.xml"
            "Configuration file containing the API key; blank uses the default path")))

(define-record-type <page>
  (%make-page context ui editors focused changed?)
  page?
  (context context)
  (ui page-ui set-ui!)
  (editors editors)
  (focused focused set-focused!)
  (changed? changed? set-changed!))

(define (saved model setting)
  (let ((value (context-setting (context model) (list "services" setting)
                                (if (equal? setting "syncthingUrl") default-url ""))))
    (if (string? value) value "")))

(define (make-ui context)
  (let ((url (context-setting context '("services" "syncthingUrl") default-url)))
    (make-syncthing-ui #:url (if (and (string? url) (not (string-null? url))) url default-url))))

(define (make-page context)
  (let ((model (%make-page context (make-ui context)
                           (map (lambda (field) (cons (cadr field) (make-text-editor))) fields)
                           #f #f)))
    (for-each (lambda (field) (restore! model field)) fields)
    model))

(define (editor model field) (assoc-ref (editors model) (cadr field)))

(define (restore! model field)
  (editor-set-text! (editor model field) (saved model (caddr field))))

(define (field-of key) (find (lambda (field) (equal? (cadr field) key)) fields))

(define (save! model)
  (let ((field (and (focused model) (field-of (focused model)))))
    (when field
      (set-focused! model #f)
      (let ((text (string-trim-both (editor-text (editor model field)))))
        (unless (equal? text (saved model (caddr field)))
          (when (context-set! (context model) (list "services" (caddr field)) text)
            (set-changed! model #t)))))))

(define (focus! model key)
  (unless (equal? key (focused model))
    (save! model)
    (restore! model (field-of key))
    (set-focused! model key)))

(define (enabled? model)
  (eq? #t (context-setting (context model) '("services" "syncthingEnabled") #f)))

;; The worker takes its address and configuration from the environment only.
(define (page-worker-specs model)
  (let* ((env (context-env (context model)))
         (setting (lambda (name variable setting fallback)
                    (let ((value (saved model setting)))
                      (and (not (env variable))
                           (not (member value (list "" fallback)))
                           (string-append variable "=" value)))))
         (overrides
          (filter identity
                  (list (setting 'url "HEARTH_SYNCTHING_URL" "syncthingUrl" default-url)
                        (setting 'config "HEARTH_SYNCTHING_CONFIG" "syncthingConfigPath" "")))))
    (list (if (null? overrides)
              (panel-worker "syncthing" "hearth-syncthing" #())
              `((name . "syncthing") (program . "env")
                (arguments
                 . ,(list->vector
                     (append overrides
                             (list (string-append (panel-bin-directory)
                                                  "/hearth-syncthing"))))))))))

(define (page-nodes model)
  (apply
   kit-column "syncthing" `((width . ,(kit-width)) (gap . 4) (shrink . 0))
   (append
    (list (kit-toggle "syncthing-enabled" "Show Syncthing in the bar" (enabled? model)
                      #:subtext "Monitor the local service"))
    (map (lambda (field)
           (kit-field (cadr field) (editor model field) (equal? (focused model) (cadr field))
                      (cadddr field) #:supporting (car (cddddr field))))
         fields)
    (list (and (changed? model)
               (kit-note "syncthing-restart"
                         "The connection uses the new values when Settings is reopened."))
          (kit-embed (vector->list (syncthing-ui-nodes (page-ui model))) prefix
                     '("syncthing-focus" "syncthing-title"))))))

(define (page-activate! model key send!)
  (cond
   ((field-of key) (focus! model key) #t)
   (else
    (save! model)
    (cond
     ((equal? key "syncthing-enabled")
      (context-set! (context model) '("services" "syncthingEnabled") (not (enabled? model)))
      #t)
     ((kit-unprefixed key prefix)
      => (lambda (inner)
           (syncthing-ui-activate! (page-ui model) inner (panel-send-to send! "syncthing"))))
     (else #f)))))

(define (page-input! model message send!)
  (let* ((event (kit-field-of message "event"))
         (name (kit-field-of message "name"))
         (key (kit-field-of message "key"))
         (escape? (and (equal? event "keypress") (equal? name "Escape"))))
    ;; Tab moves the renderer's focus without activating the field.
    (when (and (field-of key) (member event '("text" "keypress")) (not escape?))
      (focus! model key))
    (cond
     ((focused model)
      (let ((field (field-of (focused model))))
        (cond (escape? (restore! model field) (set-focused! model #f) #t)
              ((and (equal? event "keypress") (equal? name "Return")) (save! model) #t)
              (else (kit-editor-message! (editor model field) message)))))
     ((kit-unprefixed key prefix)
      (syncthing-ui-input! (page-ui model) message (panel-send-to send! "syncthing")))
     (else #f))))

(define (page-hide! model _send!) (save! model))

(define (page-tick! model now) (syncthing-ui-tick! (page-ui model) now))

(define (page-message! model from message _send!)
  (and (equal? from "syncthing") (syncthing-ui-update! (page-ui model) message)))
