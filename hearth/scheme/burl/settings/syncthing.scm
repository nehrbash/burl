(define-module (burl settings syncthing)
  #:declarative? #f
  #:use-module (burl panel-view)
  #:use-module (burl settings kit)
  #:use-module (burl panel-kit)
  #:use-module ((burl panels syncthing)
                #:select (make-syncthing-ui syncthing-ui-update! syncthing-ui-nodes
                          syncthing-ui-activate! syncthing-ui-input! syncthing-ui-tick!))
  #:use-module (hearth components)
  #:use-module (hearth view)
  #:use-module (ice-9 match)
  #:use-module (text-editor)
  #:use-module (srfi srfi-1)
  #:use-module (srfi srfi-9)
  #:use-module (srfi srfi-13)
  #:export (page-id page-title page-icon make-page page-nodes page-activate! page-input!
            page-tick! page-message! page-worker-specs page-hide!))

(define page-id "syncthing")
(define page-title "Syncthing")
(define page-icon "sync")

;; Marks the embedded panel's keys; the page's own view keys start "syncthing/".
(define prefix "syncthing-embed/")
(define default-url "http://127.0.0.1:8384")

;; (NAME SETTING PLACEHOLDER SUPPORTING)
(define fields
  '((url "syncthingUrl" "Local API address"
         "Local HTTP endpoint; default http://127.0.0.1:8384")
    (config "syncthingConfigPath" "~/.local/state/syncthing/config.xml"
            "Configuration file containing the API key; blank uses the default path")))

(define-record-type <page>
  (%make-page context ui editors focused changed? drawing)
  page?
  (context context)
  (ui page-ui)
  (editors editors)
  (focused focused set-focused!)
  (changed? changed? set-changed!)
  (drawing drawing))

(define (saved model setting)
  (let ((value (context-setting (context model) (list "services" setting)
                                (if (equal? setting "syncthingUrl") default-url ""))))
    (if (string? value) value "")))

(define (make-ui context)
  (let ((url (context-setting context '("services" "syncthingUrl") default-url)))
    (make-syncthing-ui #:url (if (and (string? url) (not (string-null? url))) url default-url))))

(define (make-page context)
  (let ((model (%make-page context (make-ui context)
                           (map (lambda (field) (cons (car field) (make-text-editor))) fields)
                           #f #f (make-panel-view))))
    (for-each (lambda (field) (restore! model (car field))) fields)
    model))

(define (editor model name) (assq-ref (editors model) name))
(define (setting-of name) (car (assq-ref fields name)))

(define (restore! model name)
  (editor-set-text! (editor model name) (saved model (setting-of name))))

(define (save! model)
  (let ((name (focused model)))
    (when name
      (set-focused! model #f)
      (let ((text (string-trim-both (editor-text (editor model name)))))
        (unless (equal? text (saved model (setting-of name)))
          (when (context-set! (context model) (list "services" (setting-of name)) text)
            (set-changed! model #t)))))))

(define (focus! model name)
  (unless (eq? name (focused model))
    (save! model)
    (restore! model name)
    (set-focused! model name)))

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

(define (field-row model field)
  (match field
    ((name _ placeholder supporting)
     (let ((text (editor model name)))
       (form-field placeholder (editor-text text)
                   (and (eq? (focused model) name) (editor-cursor text))
                   (list 'field name) #:detail supporting)))))

(define (page-view model)
  (form
   #:gap 4
   (form-toggle "Show Syncthing in the bar" (enabled? model) 'toggle
                #:detail "Monitor the local service")
   (map (lambda (field) (field-row model field)) fields)
   (and (changed? model)
        (note "The connection uses the new values when Settings is reopened."))
   (embed (kit-embed (vector->list (syncthing-ui-nodes (page-ui model) #:heading #f)) prefix
                     '("syncthing-panel-focus")))))

(define (page-nodes model) (page-view-nodes! (drawing model) page-id (page-view model)))

(define (field-event! model name message)
  (let* ((event (kit-field-of message "event"))
         (key (and (equal? event "keypress") (kit-field-of message "name"))))
    ;; Tab moves the renderer's focus without pressing the field.
    (and (member event '("press" "text" "keypress"))
         (not (equal? key "Escape"))
         (begin
           (focus! model name)
           (cond ((equal? event "press") #t)
                 ((equal? key "Return") (save! model) #t)
                 (else (kit-editor-message! (editor model name) message)))))))

(define (perform model)
  (lambda (action message)
    (match action
      ('toggle
       (save! model)
       (context-set! (context model) '("services" "syncthingEnabled") (not (enabled? model)))
       #t)
      (('field name) (field-event! model name message)))))

(define (page-activate! model key send!)
  (cond
   ((kit-unprefixed key prefix)
    => (lambda (inner)
         (save! model)
         (syncthing-ui-activate! (page-ui model) inner (panel-send-to send! "syncthing"))))
   (else
    (match (panel-view-action (drawing model) key)
      (('field name) (focus! model name) #t)
      (_ (panel-view-event! (drawing model) key (perform model)))))))

(define (page-input! model message send!)
  (let ((name (focused model)))
    (cond
     ((and name
           (equal? (kit-field-of message "event") "keypress")
           (equal? (kit-field-of message "name") "Escape"))
      (restore! model name)
      (set-focused! model #f)
      #t)
     ((kit-unprefixed (kit-field-of message "key") prefix)
      (syncthing-ui-input! (page-ui model) message (panel-send-to send! "syncthing")))
     (else (panel-view-event! (drawing model) message (perform model))))))

(define (page-hide! model _send!) (save! model))

(define (page-tick! model now) (syncthing-ui-tick! (page-ui model) now))

(define (page-message! model from message _send!)
  (and (equal? from "syncthing") (syncthing-ui-update! (page-ui model) message)))
