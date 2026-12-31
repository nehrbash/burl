(define-module (burl settings hyprland)
  #:declarative? #f
  #:use-module (burl panel-view)
  #:use-module (burl settings kit)
  #:use-module (burl settings store)
  #:use-module (burl hyprland-plugins)
  #:use-module (hearth components)
  #:use-module (json)
  #:use-module (ice-9 match)
  #:use-module (ice-9 textual-ports)
  #:use-module (srfi srfi-1)
  #:use-module (srfi srfi-9)
  #:export (page-id page-title page-icon make-page page-nodes page-activate! page-tick! page-show!)
  #:re-export (parse-manifest loader-settings plugin-entries))

(define page-id "hyprland")
(define page-title "Hyprland")
(define page-icon "tune")

(define timeout-ms 5000)

(define effects
  '(("animations" "Disable window animations")
    ("gaps" "Remove window gaps")
    ("rounding" "Use square window corners")
    ("opacity" "Make windows fully opaque")
    ("shadows" "Disable window shadows")
    ("blur" "Disable blur")
    ("borders" "Use one-pixel window borders")
    ("tearing" "Allow tearing" "For eligible fullscreen windows")
    ("pauseAnimations" "Pause Burl animations")
    ("stopLlama" "Stop the local AI server"
     "Restarts it on exit only if performance mode stopped it")))

;;; Model

(define-record-type <page>
  (%make-page context drawing installed loaded ready? performance? error job attempted changed?
              again?)
  page?
  (context context)
  (drawing drawing)
  (installed installed set-installed!)
  (loaded loaded set-loaded!)
  (ready? ready? set-ready!)
  (performance? performance? set-performance!)
  (error page-error set-error!)
  (job job set-job!)
  (attempted attempted set-attempted!)
  (changed? changed? set-changed!)
  (again? again? set-again!))

(define (make-page context)
  (%make-page context (make-panel-view) '() '() #f #f #f #f '() #f #f))

(define (choices model) (context-setting (context model) '("hyprlandPlugins") '()))

(define (entries model)
  (plugin-entries (installed model) (loaded model) (choices model) (performance? model)))

(define (manifest-path model)
  (or ((context-env (context model)) "BURL_HYPRLAND_PLUGIN_MANIFEST")
      (string-append (context-home (context model)) "/.config/hypr-plugins.lua")))

(define (loader-path model)
  (string-append (context-home (context model)) "/.config/hypr/plugins-generated.lua"))

(define (read-text path)
  (false-if-exception
   (call-with-input-file path
     (lambda (port)
       (let ((text (get-string-n port 65536)))
         (if (eof-object? text) "" text))))))

(define (run! model argv next)
  (let ((handle (false-if-exception
                 (context-run (context model) argv #:timeout-ms timeout-ms))))
    (if handle
        (set-job! model (cons handle next))
        (next #f ""))))

(define (finish! model)
  (when (again? model)
    (set-again! model #f)
    (refresh! model)))

(define (fail! model text)
  (set-error! model text)
  (finish! model))

(define (refresh! model)
  (if (job model)
      (set-again! model #t)
      (let ((manifest (read-text (manifest-path model)))
            (store (context-store (context model))))
        (store-refresh! store)
        (set-error! model #f)
        (set-attempted! model '())
        (set-changed! model #f)
        (cond ((store-unreadable? store)
               ;; Saving now would replace the user's choices with none.
               (set-ready! model #f)
               (set-error! model (store-error store)))
              (manifest
               (set-installed! model (parse-manifest manifest))
               (run! model '("powerprofilesctl" "get")
                     (lambda (ok? output)
                       (set-performance! model
                                         (and ok? (string=? (string-trim-both output) "performance")))
                       (save-loader! model))))
              (else
               (set-ready! model #f)
               (set-error! model "No installed Hyprland plugin manifest was found."))))))

(define (save-loader! model)
  (let ((path (loader-path model))
        (text (loader-settings (choices model) (performance? model))))
    (if (or (equal? text (read-text path))
            (false-if-exception (begin (write-file-atomically path text) #t)))
        (read-loaded! model)
        (fail! model "Could not save plugin startup settings."))))

(define (plugin-names output)
  (let ((parsed (false-if-exception (json-string->scm output))))
    (and (vector? parsed)
         (every (lambda (item) (and (pair? item) (string? (assoc-ref item "name"))))
                (vector->list parsed))
         (map (lambda (item) (assoc-ref item "name")) (vector->list parsed)))))

(define (read-loaded! model)
  (run! model '("hyprctl" "-j" "plugin" "list")
        (lambda (ok? output)
          (let ((names (and ok? (plugin-names output))))
            (cond (names
                   (set-loaded! model names)
                   (set-ready! model #t)
                   (reconcile! model))
                  (else
                   (set-ready! model #f)
                   (fail! model "Could not read loaded plugins.")))))))

(define (mismatched? entry)
  (not (eq? (assq-ref entry 'loaded) (assq-ref entry 'desired))))

(define (reconcile! model)
  (let* ((wrong (filter mismatched? (entries model)))
         (next (find (lambda (entry) (not (member (assq-ref entry 'id) (attempted model))))
                     wrong)))
    (cond
     (next
      (set-attempted! model (cons (assq-ref next 'id) (attempted model)))
      (set-changed! model #t)
      (run! model (list "hyprctl" "plugin" (if (assq-ref next 'desired) "load" "unload")
                        (assq-ref next 'path))
            (lambda (ok? _output)
              (unless ok? (set-error! model "Could not change a Hyprland plugin."))
              (read-loaded! model))))
     ((pair? wrong)
      (fail! model (or (page-error model) "Hyprland did not accept the plugin settings.")))
     ((changed? model)
      (set-changed! model #f)
      ;; A reload applies the user's configuration to newly loaded plugins.
      (run! model '("hyprctl" "reload")
            (lambda (ok? _output)
              (unless ok?
                (set-error! model "Plugins changed, but Hyprland configuration could not be reloaded."))
              (finish! model))))
     (else (finish! model)))))

(define (set-choice! model id key)
  (let ((entry (find (lambda (entry) (equal? (assq-ref entry 'id) id)) (entries model))))
    (when (and entry (ready? model) (not (job model)))
      (let ((old (or (assoc-ref (choices model) id) `(("enabled" . ,(assq-ref entry 'enabled)))))
            (new (not (assq-ref entry (if (equal? key "enabled") 'enabled 'disable)))))
        (if (context-set! (context model) (list "hyprlandPlugins" id)
                          (json-set (json-set old '("enabled") (assq-ref entry 'enabled))
                                    (list key) new))
            (refresh! model)
            (set-error! model "Could not save plugin settings."))))))

;;; View

(define (effect-on? model key)
  (not (eq? (context-setting (context model) (list "performance" key) #t) #f)))

(define (llama? model)
  (equal? ((context-env (context model)) "BURL_MANAGE_LLAMA") "1"))

(define (plugin-rows model entry)
  (define enabled? (and (ready? model) (not (job model))))
  (define (choose key) (and enabled? `(plugin ,(assq-ref entry 'id) ,key)))
  (list (form-toggle (assq-ref entry 'name) (assq-ref entry 'enabled) (choose "enabled")
                     #:detail (cond ((assq-ref entry 'paused) "Paused by performance mode")
                                    ((assq-ref entry 'loaded) "Loaded")
                                    (else "Not loaded")))
        (form-toggle "Disable in performance mode" (assq-ref entry 'disable)
                     (choose "disableInPerformance"))))

(define (page-view model)
  (form
   (section "Installed plugins" #:first? #t)
   (map (lambda (entry) (plugin-rows model entry)) (entries model))
   (and (page-error model) (note (page-error model) #:tone 'danger))
   (form-link "refresh" "Refresh plugins" 'refresh)
   (section "Performance mode")
   (note "These choices apply while the system power profile is Performance.")
   (map (match-lambda
          ((key label . detail)
           (form-toggle label (effect-on? model key)
                        (and (or (not (equal? key "stopLlama")) (llama? model)) `(effect ,key))
                        #:detail (and (pair? detail) (car detail)))))
        effects)))

(define (page-nodes model) (page-view-nodes! (drawing model) page-id (page-view model)))

;;; Events

(define (page-show! model _send!) (refresh! model))

(define (page-activate! model key _send!)
  (panel-view-event!
   (drawing model) key
   (lambda (action _message)
     (match action
       ('refresh (refresh! model))
       (('plugin id choice) (set-choice! model id choice))
       (('effect name)
        (context-set! (context model) (list "performance" name) (not (effect-on? model name)))))
     #t)))

(define (page-tick! model _now)
  (match (job model)
    ((handle . next)
     (let ((result (context-poll (context model) handle)))
       (and result
            (begin
              (set-job! model #f)
              (next (car result) (cadr result))
              #t))))
    (_ #f)))
