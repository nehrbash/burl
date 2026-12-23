(define-module (burl settings hyprland)
  #:declarative? #f
  #:use-module (burl settings kit)
  #:use-module (burl settings store)
  #:use-module (json)
  #:use-module (ice-9 match)
  #:use-module (ice-9 regex)
  #:use-module (ice-9 textual-ports)
  #:use-module (srfi srfi-1)
  #:use-module (srfi srfi-9)
  #:export (page-id page-title page-icon make-page page-nodes page-activate! page-input!
            page-tick! page-message! page-worker-specs page-show!
            parse-manifest loader-settings plugin-entries))

(define page-id "hyprland")
(define page-title "Hyprland")
(define page-icon "tune")

(define max-plugins 32)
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
    ("releaseScenes" "Release closed Burl scenes" "Reduces memory use; reopening may take longer")
    ("stopLlama" "Stop the local AI server"
     "Restarts it on exit only if performance mode stopped it")))

;;; Policy

;; ((ID . PATH) ...) for every quoted absolute .so path in the manifest.
(define (parse-manifest text)
  (let loop ((matches (list-matches "\"([^\"\n]+\\.so)\"" text)) (found '()))
    (if (or (null? matches) (= (length found) max-plugins))
        (reverse found)
        (let* ((path (match:substring (car matches) 1))
               (name (basename path))
               (id (string-downcase (substring name 0 (- (string-length name) 3)))))
          (loop (cdr matches)
                (if (and (string-prefix? "/" path) (not (string-index path #\\))
                         (not (assoc id found)))
                    (acons id path found)
                    found))))))

(define (flag choice key)
  (let ((entry (and (pair? choice) (assoc key choice))))
    (and entry (boolean? (cdr entry)) entry)))

(define (on? choice key)
  (let ((entry (flag choice key))) (and entry (cdr entry))))

(define (desired choice performance?)
  (and (on? choice "enabled")
       (not (and performance? (on? choice "disableInPerformance")))))

;; The Lua table Hyprland's startup configuration reads.
(define (loader-settings choices performance?)
  (string-append
   "return {\n"
   (string-join
    (filter-map (match-lambda
                  ((id . choice)
                   (and (string-match "^[a-z0-9_-]+$" id) (flag choice "enabled")
                        (format #f "  [\"~a\"] = ~a," id
                                (if (desired choice performance?) "true" "false")))))
                (if (list? choices) choices '()))
    "\n")
   "\n}\n"))

(define (plugin-entries installed loaded choices performance?)
  (map (match-lambda
         ((id . path)
          (let* ((name (find (lambda (name) (string-ci=? name id)) loaded))
                 (choice (or (and (list? choices) (assoc-ref choices id)) '()))
                 (chosen (flag choice "enabled")))
            `((id . ,id) (path . ,path) (name . ,(or name id)) (loaded . ,(->bool name))
              (enabled . ,(if chosen (cdr chosen) (->bool name)))
              (disable . ,(on? choice "disableInPerformance"))
              (paused . ,(and performance? (on? choice "enabled")
                              (on? choice "disableInPerformance")))
              (desired . ,(if chosen (desired choice performance?) (->bool name)))))))
       installed))

(define (->bool value) (if value #t #f))

;;; Model

(define-record-type <page>
  (%make-page context installed loaded ready? performance? error job attempted changed? again?)
  page?
  (context context)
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
  (%make-page context '() '() #f #f #f #f '() #f #f))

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

(define (set-choice! model index key)
  (let ((shown (entries model)))
    (when (and (< index (length shown)) (ready? model) (not (job model)))
      (let* ((entry (list-ref shown index))
             (id (assq-ref entry 'id))
             (old (or (assoc-ref (choices model) id) `(("enabled" . ,(assq-ref entry 'enabled)))))
             (new (not (assq-ref entry (if (equal? key "enabled") 'enabled 'disable)))))
        (if (context-set! (context model) (list "hyprlandPlugins" id)
                          (json-set (json-set old '("enabled") (assq-ref entry 'enabled))
                                    (list key) new))
            (refresh! model)
            (set-error! model "Could not save plugin settings."))))))

;;; Scene

(define (effect-on? model key)
  (not (eq? (context-setting (context model) (list "performance" key) #t) #f)))

(define (llama? model)
  (equal? ((context-env (context model)) "BURL_MANAGE_LLAMA") "1"))

(define (plugin-rows model entry index)
  (let ((enabled? (and (ready? model) (not (job model)))))
    (list
     (kit-toggle (format #f "hyprland-plugin-~a" index) (assq-ref entry 'name)
                 (assq-ref entry 'enabled)
                 #:subtext (cond ((assq-ref entry 'paused) "Paused by performance mode")
                                 ((assq-ref entry 'loaded) "Loaded")
                                 (else "Not loaded"))
                 #:enabled? enabled?)
     (kit-toggle (format #f "hyprland-perf-~a" index) "Disable in performance mode"
                 (assq-ref entry 'disable) #:enabled? enabled?))))

(define (page-nodes model)
  (let ((shown (entries model)))
    (apply
     kit-column "hyprland" `((width . ,(kit-width)) (gap . 2) (shrink . 0))
     (append
      (list (kit-section "hyprland-plugins" "Installed plugins" #:first? #t))
      (append-map (lambda (entry index) (plugin-rows model entry index))
                  shown (iota (length shown)))
      (list
       (and (page-error model)
            (kit-note "hyprland-error" (page-error model) #:color (kit-color "error")))
       (kit-nav "hyprland-refresh" "refresh" "Refresh plugins")
       (kit-section "hyprland-performance" "Performance mode")
       (kit-note "hyprland-performance-note"
                 "These choices apply while the system power profile is Performance."))
      (map (match-lambda
             ((key label . detail)
              (kit-toggle (string-append "hyprland-effect-" key) label (effect-on? model key)
                          #:subtext (and (pair? detail) (car detail))
                          #:enabled? (or (not (equal? key "stopLlama")) (llama? model)))))
           effects)))))

;;; Events

(define (page-show! model _send!) (refresh! model))

(define (page-activate! model key _send!)
  (cond
   ((kit-suffix key "hyprland-plugin-")
    => (lambda (index) (set-choice! model index "enabled") #t))
   ((kit-suffix key "hyprland-perf-")
    => (lambda (index) (set-choice! model index "disableInPerformance") #t))
   ((equal? key "hyprland-refresh") (refresh! model) #t)
   ((find (lambda (effect) (equal? key (string-append "hyprland-effect-" (car effect)))) effects)
    => (lambda (effect)
         (let ((name (car effect)))
           (when (or (not (equal? name "stopLlama")) (llama? model))
             (context-set! (context model) (list "performance" name)
                           (not (effect-on? model name)))))
         #t))
   (else #f)))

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

(define (page-input! _model _message _send!) #f)
(define (page-message! _model _worker _message _send!) #f)
(define (page-worker-specs _model) '())
