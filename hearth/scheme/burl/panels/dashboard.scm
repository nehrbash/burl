(define-module (burl panels dashboard)
  #:declarative? #f
  #:use-module (burl panel-kit)
  #:use-module ((burl popout-kit) #:select (pk-capabilities!))
  #:use-module ((burl media-worker) #:select (image-type base64-encode))
  #:use-module ((burl panels weather) #:select (weather-icon-name))
  #:use-module (burl launcher world)
  #:use-module ((burl list-motion) #:select ((faded . dim)))
  #:use-module (burl motion)
  #:use-module (burl ornament)
  #:use-module (burl tokens)
  #:use-module (burl tree)
  #:use-module (hearth controls)
  #:use-module ((hearth panel-host)
                #:select (start-worker worker-with-config make-backend-send read-worker!
                          close-worker! worker? worker-alive? worker-failure-reported?
                          set-worker-failure-reported!))
  #:use-module (hearth theme)
  #:use-module (ice-9 binary-ports)
  #:use-module (ice-9 ftw)
  #:use-module (ice-9 match)
  #:use-module (ice-9 textual-ports)
  #:use-module (rnrs bytevectors)
  #:use-module (srfi srfi-1)
  #:use-module (srfi srfi-9)
  #:use-module (srfi srfi-13)
  #:export (make-dashboard dashboard-nodes dashboard-activate! dashboard-input!
            dashboard-tick! dashboard-message! dashboard-viewport! dashboard-start!
            dashboard-worker-specs dashboard-closed? dashboard-open-section
            dashboard-focus dashboard-picker-directory session-actions uptime-text
            dashboard-input-stale? dashboard-arrive! dashboard-leave! dashboard-depart!
            dashboard-lift! dashboard-land! bare-tree)
  #:re-export (panel-nodes panel-data panel-message! panel-activate! panel-worker-specs
               panel-input! panel-input-stale? panel-tick! panel-closed? panel-start!
               panel-viewport! panel-capabilities! panel-leave!))

;; The living-tree dashboard: a full-output overlay whose orbs open book pages,
;; each composed from another panel module's hooks.

;;; Pages from other panel modules

(define page-names '(("dashboard" . "calendar") ("media" . "media")
                     ("performance" . "performance") ("weather" . "weather")
                     ("tasks" . "tasks") ("settings" . "settings")))

;; Its model and workers wait for the first open, so the tree stays cheap.
(define (deferred? name) (equal? name "settings"))

;; A loader returns a procedure from hook name to hook, or #f.
(define (module-loader name)
  (catch #t
    (lambda ()
      (let ((module (resolve-module (list 'burl 'panels (string->symbol name)) #:ensure #f)))
        (and module
             (lambda (hook)
               (let ((variable (module-variable module hook)))
                 (and variable (variable-bound? variable) (variable-ref variable)))))))
    (lambda (key . arguments)
      (format (current-error-port) "dashboard page ~a failed to load: ~a ~s\n"
              name key arguments)
      #f)))

(define-record-type <page>
  (make-page name hooks model)
  page?
  (name page-name)
  (hooks page-hooks)
  (model page-model))

(define (load-page loader name)
  (catch #t
    (lambda ()
      (let* ((hooks (loader name))
             (make (and hooks (hooks 'make-panel))))
        (and make (hooks 'panel-nodes) (make-page name hooks (make name)))))
    (lambda (key . arguments)
      (format (current-error-port) "dashboard page ~a failed: ~a ~s\n" name key arguments)
      #f)))

;; One page's failure must not take the tree down.
(define (page-call page hook default . arguments)
  (let ((procedure (and page ((page-hooks page) hook))))
    (if procedure
        (catch #t
          (lambda () (apply procedure (page-model page) arguments))
          (lambda (key . rest)
            (format (current-error-port) "dashboard page ~a ~a failed: ~a ~s\n"
                    (page-name page) hook key rest)
            default))
        default)))

(define (page-prefix name) (string-append "pg." name "/"))

;; (PAGE-NAME . KEY) for a key inside a composed page, else #f.
(define (split-page-key key)
  (and (string? key) (string-prefix? "pg." key)
       (let ((slash (string-index key #\/)))
         (and slash (cons (substring key 3 slash) (substring key (+ slash 1)))))))

(define (field object key) (panel-field object (symbol->string key)))

;;; Pages are drawn for popouts, so a book enlarges them to fill its page

;; The width and height each page needs at its own size.
(define page-designs
  '(("dashboard" 940 . 600) ("media" 1000 . 650) ("performance" 954 . 392)
    ("weather" 900 . 540) ("tasks" 1040 . 640)))

(define layout-lengths
  '(gap padding basis width height min_width min_height max_width max_height
        left top right bottom))

(define (scale-node k node)
  (define (scaled value)
    (cond ((number? value) (* k value))
          ((vector? value) (list->vector (map scaled (vector->list value))))
          (else value)))
  (define (scaled-in keys object)
    (map (lambda (entry)
           (if (memq (car entry) keys) (cons (car entry) (scaled (cdr entry))) entry))
         object))
  (map (match-lambda
         (((and key (or 'bounds 'offset 'radius 'letter_spacing)) . value)
          (cons key (scaled value)))
         (('font_size . size) (cons 'font_size (round (* k size))))
         (('layout . style) (cons 'layout (scaled-in layout-lengths style)))
         (('border . (? pair? border)) (cons 'border (scaled-in '(width) border)))
         (('path . path)
          (cons 'path
                (map (match-lambda
                       (('commands . commands) (cons 'commands (scaled commands)))
                       (('stroke . (? pair? stroke)) (cons 'stroke (scaled-in '(width) stroke)))
                       (entry entry))
                     path)))
         (('states . states)
          (cons 'states (map (lambda (state) (cons (car state) (scale-node k (cdr state))))
                             states)))
         (entry entry))
       node))

;; NODES with their keys namespaced, the root stretched to its container, whose margins
;; replace its own, and no initial focus, which belongs to the tree.
(define (adopt-page name nodes)
  (let ((prefix (page-prefix name)))
    (define (scoped key) (string-append prefix key))
    (map (lambda (node)
           (let ((root? (and (assq 'layout node) (not (assq 'parent node)))))
             (filter-map
              (match-lambda
                (('color . (? card-color?)) (cons 'color (rgba '(33 27 24))))
                (('key . key) (cons 'key (scoped key)))
                (('parent . key) (cons 'parent (scoped key)))
                (('children . keys)
                 (cons 'children (list->vector (map scoped (vector->list keys)))))
                (('autofocus . _) #f)
                (('layout . style)
                 (cons 'layout
                       (if root?
                           (cons '(width . "100%")
                                 (remove (lambda (e)
                                           (memq (car e) '(width height max_height padding)))
                                         style))
                           style)))
                (entry entry))
              (if (and (equal? (assq-ref node 'kind) "rect") (not (assq 'border node))
                       (card-color? (assq-ref node 'color)))
                  (acons 'border `((width . 1) (color . ,(faded (color 'primary) 0.16))) node)
                  node))))
         (vector->list nodes))))

;; The popouts' cool grey cards, which a book draws in the brown of its page.
(define (card-color? value)
  (or (equal? value (color 'surface)) (equal? value (color 'surface-raised))))

;;; The dashboard

(define-record-type <dashboard>
  (%make-dashboard config routes pages size now born open shown flight-start closing?
                   focus hover hold ember minute motes weather avatar picker jobs
                   send serial closed? children pending-reboot environment leaving refocus
                   shaders? still? lit-from away? bumps pulses rune loader own drift
                   sized? waited departing veil grip owl)
  dashboard?
  (config config)
  (routes routes)
  (pages pages set-pages!)
  (size size set-size!)
  (now now set-now!)
  (born born set-born!)
  (open dashboard-open-section set-open!)
  (shown shown set-shown!)
  (flight-start flight-start set-flight-start!)
  (closing? closing? set-closing!)
  (focus dashboard-focus set-focus!)
  (hover hover set-hover!)
  (hold hold set-hold!)
  (ember ember set-ember!)
  (minute minute set-minute!)
  ;; Which way each star mote is heading, as last drawn.
  (motes motes set-motes!)
  (weather weather set-weather!)
  (avatar avatar set-avatar!)
  (picker picker set-picker!)
  (jobs jobs set-jobs!)
  (send sender set-sender!)
  (serial serial set-serial!)
  (closed? dashboard-closed? set-closed!)
  (children children set-children!)
  (pending-reboot pending-reboot set-pending-reboot!)
  (environment environment)
  ;; #(SECTION START FROM) of the book flying home as another opens, from flight FROM;
  ;; START is #f until the next tick.
  (leaving leaving set-leaving!)
  (refocus refocus set-refocus!)
  (shaders? shaders? set-shaders!)
  (still? still? set-still!)
  ;; Since when the medallions light one after another, #f while the camera is on its way.
  (lit-from lit-from set-lit-from!)
  (away? away? set-away!)
  ;; (TARGET FROM TO START) of each hover swell.
  (bumps bumps set-bumps!)
  ;; (TARGET . START)
  (pulses pulses set-pulses!)
  ;; #(NEXT SITE START), START #f between runes.
  (rune rune set-rune!)
  (loader page-loader)
  ;; (SEND . WORKERS) of the deferred page, whose workers the host does not run.
  (own own set-own!)
  ;; 0 while the orbs hang in the tree, 1 beside the open book.
  (drift drift set-drift!)
  ;; Whether the output's size is known, and since when the tree has waited for it.
  (sized? sized? set-sized!)
  (waited waited set-waited!)
  ;; #(START ENTRANCE MS) once the tree is on its way back into the bar.
  (departing departing set-departing!)
  ;; (SHOWS? . START) as what hangs in the tree goes out before a flight, or comes back.
  (veil veil set-veil!)
  ;; (SECTION . LEVEL), how far the limbs have grown round SECTION's book, or #f.
  (grip grip set-grip!)
  ;; (FROM . START) of the owl's way to its perch, FROM 'bar or 'sky.
  (owl owl set-owl!))

(define (env model key) (assq-ref (environment model) key))

;;; Effects, replaceable for tests

(define (spawn-program argv)
  (catch #t
    (lambda () (spawn (car argv) argv #:search-path? #t))
    (lambda (key . arguments)
      (format (current-error-port) "dashboard cannot run ~a\n" (car argv))
      #f)))

;; #f while PID runs, else its exit code.
(define (reap pid)
  (let ((result (false-if-exception (waitpid pid WNOHANG))))
    (cond ((not result) 1)
          ((zero? (car result)) #f)
          (else (or (status:exit-val (cdr result)) 1)))))

(define (replace-face source home)
  (let* ((face (string-append home "/.face"))
         (temporary (string-append face ".new")))
    ;; ~/.face may be a link into the store; renaming replaces the link.
    (copy-file source temporary)
    (chmod temporary #o644)
    (rename-file temporary face)))

(define (shape-for round?)
  (if round? "circle 48,48 48,1" "roundrectangle 0,0 95,95 10,10"))

;; ImageMagick picks a coder from the content, so only known formats reach it.
(define (picture-type path)
  (false-if-exception
   (and (eq? (stat:type (stat path)) 'regular)
        (let ((header (call-with-input-file path
                        (lambda (port) (get-bytevector-n port 12))
                        #:binary #t)))
          (and (bytevector? header)
               (or (image-type header)
                   (and (>= (bytevector-length header) 2)
                        (= (bytevector-u8-ref header 0) #x42)
                        (= (bytevector-u8-ref header 1) #x4d)
                        "bmp")))))))

;; The time limit covers a job left behind when the panel process ends.
(define (thumbnail-command path type output round?)
  (list "convert" "-limit" "memory" "256MiB" "-limit" "map" "512MiB" "-limit" "time" "5"
        (string-append type ":" path "[0]")
        "-auto-orient" "-thumbnail" "96x96^" "-gravity" "center" "-extent" "96x96"
        "(" "-size" "96x96" "xc:black" "-fill" "white" "-draw" (shape-for round?) ")"
        "-alpha" "off" "-compose" "CopyOpacity" "-composite" "-strip"
        (string-append "png32:" output)))

(define (spawn-quiet argv)
  (let* ((null (open-file "/dev/null" "r+"))
         (pid (false-if-exception
               (spawn (car argv) argv #:search-path? #t
                      #:input null #:output null #:error null))))
    (close-port null)
    pid))

(define (temporary-file)
  (let* ((port (mkstemp (string-append (or (getenv "XDG_RUNTIME_DIR") "/tmp")
                                       "/burl-thumbnail-XXXXXX")))
         (name (port-filename port)))
    (close-port port)
    name))

;; A thunk that is #f while the thumbnail renders, then the image or 'none.
;; Called with an argument, it abandons the render.
(define (spawn-thumbnail path round?)
  (let* ((type (picture-type path))
         (output (and type (false-if-exception (temporary-file))))
         (pid (and output (spawn-quiet (thumbnail-command path type output round?))))
         (deadline (+ (panel-monotonic-ms) 5000)))
    (define (finish ok?)
      (let ((bytes (and ok? (false-if-exception
                             (call-with-input-file output get-bytevector-all #:binary #t)))))
        (when output (false-if-exception (delete-file output)))
        (if (bytevector? bytes)
            `((width . 96) (height . 96) (png . ,(base64-encode bytes)))
            'none)))
    (define (abandon)
      (false-if-exception (kill pid SIGKILL))
      (false-if-exception (waitpid pid))
      (finish #f))
    (if (not pid)
        (let ((none (finish #f))) (lambda _ none))
        (lambda* (#:optional cancel?)
          (if cancel?
              (abandon)
              (let ((result (waitpid pid WNOHANG)))
                (cond ((positive? (car result))
                       (finish (eqv? 0 (status:exit-val (cdr result)))))
                      ((> (panel-monotonic-ms) deadline) (abandon))
                      (else #f))))))))

(define (list-directory directory)
  (let ((names (or (scandir directory (lambda (name) (not (string-prefix? "." name)))) '())))
    (filter-map
     (lambda (name)
       (let* ((path (string-append (if (string-suffix? "/" directory)
                                       directory
                                       (string-append directory "/"))
                                   name))
              (info (false-if-exception (stat path))))
         (cond ((not info) #f)
               ((eq? (stat:type info) 'directory) (list 'directory name path))
               ((any (lambda (suffix) (string-suffix-ci? suffix name))
                     '(".png" ".jpg" ".jpeg" ".webp" ".bmp" ".gif" ".svg"))
                (list 'image name path))
               (else #f))))
     names)))

(define (read-uptime)
  (let ((text (false-if-exception (call-with-input-file "/proc/uptime" get-string-all))))
    (and text (string->number (car (string-tokenize text))))))

(define (uptime-text seconds)
  (if (not seconds)
      "up"
      (let* ((s (inexact->exact (floor seconds)))
             (part (lambda (n unit)
                     (and (> n 0) (format #f "~a ~a~a" n unit (if (= n 1) "" "s")))))
             (parts (filter identity
                            (list (part (quotient s 604800) "week")
                                  (part (quotient (remainder s 604800) 86400) "day")
                                  (part (quotient (remainder s 86400) 3600) "hour")
                                  (part (quotient (remainder s 3600) 60) "minute")))))
        (if (null? parts)
            "up less than a minute"
            (string-append "up " (string-join (take parts (min 2 (length parts))) ", "))))))

(define (default-environment)
  `((run . ,spawn-program)
    (reap . ,reap)
    (thumbnail . ,spawn-thumbnail)
    (list-directory . ,list-directory)
    (set-face . ,replace-face)
    (spawn-worker . ,start-worker)
    (wall . ,current-time)
    (still . ,motion-paused?)
    (random . ,(lambda () (random:uniform)))
    (uptime . ,read-uptime)
    (home . ,(or (getenv "HOME") "/"))))

(define (default-routes)
  (load-routes (string-append (burl-root) "/assets/woodland/tree/routes.json")))

(define* (make-dashboard #:key (config (shell-config)) (routes (default-routes))
                         (loader module-loader) (environment '()))
  (let ((environment (append environment (default-environment))))
    (%make-dashboard
     config routes
     (filter-map (lambda (entry)
                   (and (not (deferred? (cdr entry))) (load-page loader (cdr entry))))
                 page-names)
     '(1920 . 1080) 0 #f #f #f #f #f "dashboard" #f #f #f #f #f #f #f #f '() #f 0 #f '() #f
     environment #f #f
     #f (and ((assq-ref environment 'still)) #t) #f #f '() '() #f
     loader #f 0 #f #f #f #f #f #f)))

(define (dashboard-capabilities! model capabilities)
  (pk-capabilities! capabilities)
  (set-shaders! model (and (member "shader" capabilities) #t)))

(define (page-for model section)
  (let ((name (assoc-ref page-names section)))
    (and name (find (lambda (page) (equal? (page-name page) name)) (pages model)))))

(define (page-named model name)
  (find (lambda (page) (equal? (page-name page) name)) (pages model)))

(define (page-send model page)
  (lambda (worker request)
    (let* ((mine? (deferred? (page-name page)))
           (send! (if mine? (and=> (own model) car) (sender model))))
      (if send!
          (catch #t
            (lambda ()
              (send! (if mine? worker (string-append (page-name page) ":" worker)) request))
            (lambda (key . arguments)
              (format (current-error-port) "dashboard page ~a send failed: ~a ~s\n"
                      (page-name page) key arguments)
              #f))
          #f))))

(define (dashboard-worker-specs model)
  (append-map
   (lambda (page)
     (map (lambda (spec)
            (map (lambda (entry)
                   (if (member (car entry) '(name "name"))
                       (cons (car entry) (string-append (page-name page) ":" (cdr entry)))
                       entry))
                 spec))
          (page-call page 'panel-worker-specs '())))
   (remove (lambda (page) (deferred? (page-name page))) (pages model))))

;;; The deferred page

(define (deliver-own! model page name message)
  (page-call page 'panel-message! #f name message (page-send model page)))

(define (unavailable text)
  `((type . "unavailable") (status . "unavailable") (error . ,text)))

(define (start-own-workers! model page)
  (let* ((specs (map (lambda (spec)
                       (worker-with-config spec (panel-bin-directory) (burl-root)))
                     (page-call page 'panel-worker-specs '())))
         (names (map (lambda (spec) (assq-ref spec 'name)) specs))
         (workers (filter-map
                   (lambda (name spec)
                     (catch #t
                       (lambda () (cons name ((env model 'spawn-worker) spec)))
                       (lambda (key . arguments)
                         (format (current-error-port) "dashboard worker ~a unavailable: ~a ~s\n"
                                 name key arguments)
                         #f)))
                   names specs)))
    (set-own! model (cons (make-backend-send (lambda () workers) (map cons names specs))
                          workers))
    (for-each (lambda (name)
                (unless (assoc name workers)
                  (deliver-own! model page name (unavailable "Service unavailable"))))
              names)))

;; #t when a message changed what the page draws.
(define (own-messages! model)
  (let ((page (page-named model "settings"))
        (changed? #f))
    (define (deliver! name message)
      (when (deliver-own! model page name message) (set! changed? #t)))
    (for-each
     (match-lambda
       ((name . (? worker? worker))
        (unless (worker-failure-reported? worker)
          (when (worker-alive? worker)
            (for-each (lambda (message) (deliver! name message))
                      (catch #t (lambda () (read-worker! worker)) (lambda _ '()))))
          (unless (worker-alive? worker)
            (set-worker-failure-reported! worker #t)
            (close-worker! worker)
            (deliver! name (unavailable (format #f "~a worker stopped" name))))))
       (_ #f))
     (if (own model) (cdr (own model)) '()))
    changed?))

(define (content-box width height)
  (book-ref (book-geometry width height) 'page))

(define (page-scale model section)
  (let ((design (assoc-ref page-designs section)))
    (if design
        (match (content-box (car (size model)) (cdr (size model)))
          ((_ _ width height)
           (clamp (min (/ width (car design)) (/ height (cdr design))) 1.0 1.6)))
        1.0)))

(define (place-own-page! model)
  (let ((page (page-named model "settings")))
    (when page
      (match (size model)
        ((width . height)
         (apply page-call page 'panel-embed! #f (content-box width height)))))))

(define (ensure-own-page! model)
  (unless (page-named model "settings")
    (let ((page (load-page (page-loader model) "settings")))
      (when page
        (set-pages! model (append (pages model) (list page)))
        (place-own-page! model)
        (start-own-workers! model page)))))

(define (dashboard-start! model send!)
  (set-sender! model send!)
  (for-each (lambda (page)
              ;; Every page starts hidden, so none captures or samples unseen.
              (page-call page 'panel-visible! #f #f (page-send model page))
              (page-call page 'panel-start! #f (page-send model page)))
            (pages model))
  (start-avatar! model)
  (let ((section (getenv "BURL_DASHBOARD_SECTION")))
    (when section (open-section! model section))))

(define (dashboard-viewport! model width height)
  (set-size! model (cons width height))
  (set-sized! model #t)
  (for-each (lambda (page)
              (unless (deferred? (page-name page))
                (when (member (page-name page) '("media" "tasks"))
                  (apply page-call page 'panel-embed! #f
                         (map (lambda (length) (/ length (page-scale model (page-name page))))
                              (content-box width height))))
                (page-call page 'panel-viewport! #f width height)))
            (pages model))
  (place-own-page! model))

(define (dashboard-message! model worker message)
  (let* ((colon (string-index worker #\:))
         (page (and colon (page-named model (substring worker 0 colon)))))
    (and page
         (let ((service (field message 'service))
               (before (current-player model))
               (tapped? #f))
           (when (equal? service "weather")
             (let ((state (field message 'state)))
               (set! tapped? (not (equal? state (weather model))))
               (set-weather! model state)))
           (let ((changed? (page-call page 'panel-message! #f (substring worker (+ colon 1))
                                      message (page-send model page))))
             (unless (equal? before (current-player model))
               (set! tapped? #t))
             (close-if-page-closed! model page)
             (or (and changed? (eq? page (page-for model (shown model))))
                 (and tapped? (equal? (shown model) "dashboard"))))))))

(define (close! model)
  (unless (dashboard-closed? model)
    (visibility! model (dashboard-open-section model) #f)
    (for-each (lambda (job) ((cdr job) 'cancel)) (jobs model))
    (set-jobs! model '())
    (set-picker! model #f)
    (set-closed! model #t)))

;; Sends the tree back into the bar, and closes once it is there.
(define (dashboard-depart! model)
  (cond
    ((departing model) #f)
    ((or (still? model) (not (shaders? model)) (not (born model))) (close! model) #t)
    (else
     (visibility! model (dashboard-open-section model) #f)
     (set-hold! model #f)
     (set-hover! model #f)
     (set-ember! model #f)
     (let ((from (entrance model)))
       (set-departing! model (vector (now model) from (max 1 (* depart-ms from)))))
     #t)))

(define (departed model)
  (match (departing model)
    (#f 0)
    (#(start _ ms) (clamp (/ (- (now model) start) ms) 0 1))))

(define (close-if-page-closed! model page)
  (when (page-call page 'panel-closed? #f)
    (dashboard-depart! model)))

;;; Sections

(define (dashboard-settings model) (or (config-ref (config model) "dashboard") '()))

(define (orbs model) (enabled-sections (dashboard-settings model)))

(define (visibility! model section visible?)
  (let ((page (and section (page-for model section))))
    (when page
      (page-call page 'panel-visible! #f visible? (page-send model page)))))

;; The renderer focuses a node only as it becomes the initial focus, so the flag
;; swaps nodes whenever the focused one may leave the scene.
(define (reclaim-focus! model) (set-refocus! model (not (refocus model))))

(define (open-section! model id)
  (cond
    ((assoc id (orbs model))
     (when (deferred? id) (ensure-own-page! model))
     (unless (equal? id (dashboard-open-section model))
       (visibility! model (dashboard-open-section model) #f)
       (set-picker! model #f)
       (let ((reached (flight-of model id)))
         ;; One already on its way home goes on when the book after it has yet to appear.
         (cond ((and (shown model) (not (equal? (shown model) id)) (> (flight model) 0.1))
                (set-leaving! model (vector (shown model) #f (flight model))))
               ((match (leaving model) (#(section _ _) (equal? section id)) (_ #f))
                (set-leaving! model #f)))
         (reclaim-focus! model)
         (set-open! model id)
         (set-shown! model id)
         (set-closing! model #f)
         ;; A book on its way home turns round where it is.
         (set-flight-start! model (and (> reached 0) (- (now model) (* reached flight-ms)))))
       (visibility! model id #t))
     (set-ember! model #f)
     (set-focus! model id))
    (else #f))
  #t)

(define (fold-section! model)
  (when (dashboard-open-section model)
    (visibility! model (dashboard-open-section model) #f)
    (set-picker! model #f)
    (set-leaving! model #f)
    (reclaim-focus! model)
    (let ((reached (flight model)))
      (set-open! model #f)
      (set-closing! model #t)
      ;; A book still on its way out turns round where it is.
      (set-flight-start! model (and (< reached 1) (- (now model) (* (- 1 reached) flight-ms))))))
  #t)

(define (toggle-section! model id)
  (if (equal? id (dashboard-open-section model))
      (fold-section! model)
      (open-section! model id)))

(define (flight model)
  (cond ((not (shown model)) 0)
        ((not (flight-start model)) (if (closing? model) 1 0))
        (else (let ((p (clamp (/ (- (now model) (flight-start model)) flight-ms) 0 1)))
                (exact->inexact (if (closing? model) (- 1 p) p))))))

(define (growth model)
  (cond ((not (born model)) 0.0)
        ((still? model) 1.0)
        (else (exact->inexact (growth-at (entrance model))))))

;; 0..1, how far the bar's trunk has come on its way to being the tree.
(define (entrance model)
  (cond ((not (born model)) 0.0)
        ((still? model) 1.0)
        (else (exact->inexact (clamp (/ (- (now model) (born model)) grow-ms) 0 1)))))

;; The same as the world's camera, which the renderer runs from -1 to 0; #f at rest.
(define (entrance-spec model)
  (define (spec from to ms) `((from . ,from) (to . ,to) (ms . ,ms) (easing . "linear")))
  (match (departing model)
    (#(_ from ms) (spec (- from 1.0) -1.0 ms))
    (#f (cond ((still? model) #f)
              ((not (born model)) (spec -1.0 -1.0 1))
              ;; The renderer's clock may be a little behind.
              ((< (- (now model) (born model)) (+ grow-ms 100)) (spec -1.0 0.0 grow-ms))
              (else #f)))))

;; 0..1, how far the medallion at the end of a limb reached at ARRIVAL has lit.
(define (kindled model arrival)
  (cond ((not (born model)) 0.0)
        ((still? model) 1.0)
        ((not (lit-from model)) 0.0)
        (else (exact->inexact
               (clamp (/ (- (now model) (lit-from model) (kindle-start arrival)) kindle-ms) 0 1)))))

;; 0..1, how much of KINDLED from FROM to TO has passed, eased.
(define (stage kindled from to)
  (let ((p (clamp (/ (- kindled from) (- to from)) 0 1)))
    (exact->inexact (* p p (- 3 (* 2 p))))))

;; Decoration moves only on a grown tree that is in sight and not paused.
(define (ambient? model)
  (and (not (still? model)) (not (away? model)) (>= (growth model) 0.99) (ambience? 'sway)))

;;; Session roots

(define session-defaults
  '(("lock" "Lock" "lock" ("loginctl" "lock-session"))
    ("logout" "Log out" "logout" ("logout"))
    ("reboot" "Restart" "cached" ("reboot"))
    ("windows" "Windows" "desktop_windows" ())
    ("hibernate" "Hibernate" "downloading" ("hibernate"))
    ("shutdown" "Shut down" "power_settings_new" ("poweroff"))))

;; (ID LABEL ICON ARGV) for each session command shell.json leaves non-empty.
(define (session-actions config)
  (filter-map
   (match-lambda
     ((id label icon command)
      (let* ((configured (config-ref config "session" "commands" id))
             (argv (if (vector? configured) (vector->list configured) command))
             (glyph (config-ref config "session" "icons" id)))
        (and (pair? argv) (every string? argv)
             (list id label (if (string? glyph) glyph icon) argv)))))
   session-defaults))

(define (action-named model id) (assoc id (session-actions (config model))))
(define (needs-hold? id) (not (equal? id "lock")))
(define (grown? model) (>= (growth model) 0.99))

(define (run-action! model id)
  (let ((action (action-named model id)))
    (and action (grown? model)
         (let ((pid ((env model 'run) (fourth action))))
           ;; The Windows helper only arms the next boot; restart once it has.
           (if (equal? id "windows")
               (set-pending-reboot! model pid)
               (close! model))
           #t))))

(define (start-hold! model id keyboard?)
  (and (needs-hold? id) (grown? model) (action-named model id)
       (begin (set-hold! model (vector id (now model) (now model) keyboard?)) #t)))

(define (cancel-hold! model)
  (and (hold model) (begin (set-hold! model #f) #t)))

(define (hold-progress model)
  (if (hold model)
      (clamp (/ (- (now model) (vector-ref (hold model) 1)) hold-ms) 0 1)
      0))

;; A held key shows only as repeats, so their absence means it was released.
(define repeat-gap-ms 700)

(define (hold-tick! model)
  (match (hold model)
    (#f #f)
    (#(id start seen keyboard?)
     (cond ((and keyboard? (> (- (now model) seen) repeat-gap-ms)) (cancel-hold! model))
           ((>= (- (now model) start) hold-ms)
            (set-hold! model #f)
            (run-action! model id)
            #t)
           (else #t)))))

;;; Avatar and face picker

(define (face-path model) (string-append (env model 'home) "/.face"))

(define (add-job! model key path round?)
  (set-jobs! model (cons (cons key ((env model 'thumbnail) path round?)) (jobs model))))

(define (start-avatar! model)
  (when (file-exists? (face-path model))
    (add-job! model 'avatar (face-path model) #t)))

(define picker-page-size 12)

;; #(DIRECTORY ENTRIES PAGE THUMBNAILS)
(define (dashboard-picker-directory model)
  (and (picker model) (vector-ref (picker model) 0)))

(define (picker-visible model)
  (match (picker model)
    (#(_ entries page _)
     (let ((from (drop entries (* page picker-page-size))))
       (take from (min picker-page-size (length from)))))))

(define (show-directory! model directory page)
  (let* ((entries (sort ((env model 'list-directory) directory)
                        (lambda (a b)
                          (if (eq? (first a) (first b))
                              (string-ci<? (second a) (second b))
                              (eq? (first a) 'directory)))))
         (entries (take entries (min 600 (length entries)))))
    (set-picker! model (vector directory entries page '()))
    #t))

(define (picker-jobs! model)
  (when (picker model)
    (let ((thumbnails (vector-ref (picker model) 3)))
      (for-each
       (lambda (entry)
         (let ((key (third entry)))
           (when (and (eq? (first entry) 'image)
                      (< (length (jobs model)) 3)
                      (not (assoc key thumbnails))
                      (not (assoc key (jobs model))))
             (add-job! model key key #f))))
       (picker-visible model)))))

(define (parent-directory directory)
  (let ((parent (dirname directory)))
    (if (equal? parent ".") "/" parent)))

(define (choose-face! model source)
  (let ((notify (lambda (urgency title body)
                  ((env model 'run)
                   (list "notify-send" "-a" "burl" "-u" urgency title body)))))
    (catch #t
      (lambda ()
        ((env model 'set-face) source (env model 'home))
        (notify "low" "Profile picture changed"
                (string-append "Profile picture changed to " source))
        (set-avatar! model #f)
        (for-each (lambda (job) (when (eq? (car job) 'avatar) ((cdr job) 'cancel)))
                  (jobs model))
        (set-jobs! model (remove (lambda (job) (eq? (car job) 'avatar)) (jobs model)))
        (add-job! model 'avatar source #t))
      (lambda _
        (notify "critical" "Unable to change profile picture"
                (string-append "Failed to change profile picture to " source))))
    (set-picker! model #f)
    #t))

(define (picker-activate! model key)
  (match (picker model)
    (#f #f)
    (#(directory entries page _)
     (let ((index (and (string-prefix? "face-item-" key)
                       (string->number (substring key 10)))))
       (cond
         (index
          (let ((visible (picker-visible model)))
            (and (< index (length visible))
                 (match (list-ref visible index)
                   (('directory _ path) (show-directory! model path 0))
                   (('image _ path) (choose-face! model path))))))
         ((equal? key "face-up") (show-directory! model (parent-directory directory) 0))
         ((equal? key "face-cancel") (set-picker! model #f) #t)
         ((and (equal? key "face-prev") (> page 0))
          (show-directory! model directory (- page 1)))
         ((and (equal? key "face-next") (< (* (+ page 1) picker-page-size) (length entries)))
          (show-directory! model directory (+ page 1)))
         (else #f))))))

;;; Media strip

;; The strip follows whichever player the Media page shows.
(define (current-player model)
  (page-call (page-named model "media") 'panel-active-player #f))

(define (transport! model action capability)
  (let ((player (current-player model))
        (page (page-named model "media")))
    (and player page
         (eq? #t (field (field player 'capabilities) capability))
         (begin
           (set-serial! model (+ 1 (serial model)))
           ((page-send model page)
            "media-action"
            `((request_id . ,(format #f "dash-~a" (serial model)))
              (name . ,(field player 'name)) (owner . ,(field player 'owner))
              (action . ((action . ,action)))))
           #t))))

;;; Drawing the tree

(define (color name) (art-color name))
(define (font name) (theme-font-size name))
(define (parchment alpha) (rgba '(243 231 201) alpha))

;; 0..1, how far the view has turned the tree aside for an open book.
(define (turn model) (ease-in-out-cubic (/ (drift model) 0.55)))

;; 0..1, how far the limbs have grown round SECTION's book.
(define (hold-of-book model section)
  (match (grip model)
    ((held . level) (if (equal? held section) level 0))
    (#f 0)))

(define (tree-rect model)
  (match (size model) ((width . height) (turned-rect width height (turn model)))))

;; The painting's width before any turn, which sizes what hangs in it.
(define (full-width model)
  (match (size model) ((width . height) (third (art-rect width height)))))

(define (targets model)
  (match (tree-rect model)
    ((ax ay aw ah)
     (append
      (map (lambda (section index)
             (match (orb-place model index)
               ((x . y) (list (section-id section) x y))))
           (orbs model) (iota (length (orbs model))))
      (map (lambda (action index)
             (let ((point (route-point (cdr (root-route (routes model) index)) 1)))
               (list (string-append "root:" (car action))
                     (+ ax (* (car point) aw)) (+ ay (* (cdr point) ah)))))
           (session-actions (config model))
           (iota (length (session-actions (config model)))))))))

(define (orb-tip model index)
  (route-point (cdr (orb-route (routes model) index)) 1))

;; (X . Y) of an orb on its branch.
(define (orb-place model index)
  (match (tree-rect model)
    ((ax ay aw ah)
     (let ((point (orb-tip model index)))
       (cons (+ ax (* (car point) aw)) (+ ay (* (cdr point) ah)))))))

;; The room behind the tree painted at AX AY AW AH.  FPS 0 holds it still.
;; CAMERA? is whether the scene's `progress' is the world's camera.
(define* (scene-nodes shaders? width height ax ay aw ah fps #:key camera?)
  (if shaders?
      (list (scene-shader "tree-room" 0 0 width height "woodland/tree/tree-fog.png" fps 0.0
                          (vector ax ay aw ah) #:camera? camera?
                          #:turn (- (/ width 2) ax (/ aw 2))))
      (image-node "tree-room" 0 0 width height "woodland/tree/room.png")))

(define* (scene-shader key x y width height fog fps veil art #:key camera? (turn 0))
  `((key . ,key) (kind . "shader") (bounds . ,(vector x y width height))
    (shader . ((name . "tree-scene.wgsl")
               (images . ,(vector fog "woodland/tree/scenery.png"))
               (params . ,(list->vector
                           (map exact->inexact
                                (append (list (if (zero? fps) 1 0) veil (if camera? 1 0) turn)
                                        (vector->list art) (list bar-centre)))))
               (fps . ,fps)))))

;; Fog lying over the roots.
(define (veil-nodes model width ay aw ah)
  (if (shaders? model)
      (list (scene-shader "tree-veil" 0 (+ ay (* 0.78 ah)) width (* 0.22 ah)
                          "woodland/tree/veil-fog.png" (scene-fps model) 1.0 #(0 0 0 0)
                          #:turn (growth model)))
      '()))

(define (scene-fps model) (if (or (still? model) (away? model)) 0 pulse-fps))

(define (backdrop-nodes model width height ax ay aw ah)
  (define (focus-node key focused?)
    (rect-node key 0 0 1 1 #(0 0 0 0)
               #:extra `((input . #t) ,@(if focused? '((autofocus . #t)) '()))))
  (append
   (scene-nodes (shaders? model) width height ax ay aw ah (scene-fps model))
   (rect-node "tree-ground" 0 (* 0.84 height) width (* 0.16 height) #(0 0 0 0)
              #:extra '((input . #t)))
   (focus-node "tree-focus" (not (refocus model)))
   (focus-node "tree-focus-other" (refocus model))))

(define (raise-by amount nodes)
  (map (lambda (node)
         (acons 'order (+ amount (or (assq-ref node 'order) 0)) (alist-delete 'order node)))
       nodes))

(define close-size 44)

(define (close-nodes width height middle)
  (let* ((gap (theme-spacing 'large))
         (compact? (or (< width 800) (< height 500)))
         (x (if compact? (- width close-size gap) (- middle (/ close-size 2))))
         (y (if compact? gap (- height close-size gap)))
         (bark (lambda (alpha) (rgba '(47 33 23) alpha)))
         (rim (lambda (alpha) `(border . ((width . 1) (color . ,(parchment alpha)))))))
    (append
     (rect-node "tree-close" x y close-size close-size (bark 0.4)
                #:extra `((input . #t) (input_role . "button") (radius . ,(/ close-size 2))
                          (order . 2) ,(rim 0.12) (transition_ms . 180)
                          (states . ((hover . ((color . ,(bark 0.85)) ,(rim 0.3)))))))
     (raise-by 2 (glyph-node "tree-close-mark" x y close-size close-size "close" 20
                             (parchment 1))))))

(define pulse-fps 12)
(define tree-fps 24)

;; The light sent up a limb, as shader parameters: its hue and strength, then its head,
;; middle and tail in painting fractions.
(define (sent-light model)
  (let* ((target (and (ember model) (car (ember model))))
         (route (and target (ember-route model target)))
         (travel (if route (ember-travel model) 0)))
    (if (or (<= travel 0) (>= travel 1.3))
        (make-list 10 0.0)
        (let ((hue (if (string-prefix? "root:" target)
                       (color 'primary)
                       (rgba (section-hue (list-index (lambda (s) (equal? (section-id s) target))
                                                      (orbs model))))))
              (at (lambda (back)
                    (let ((point (route-point (cdr route) (- travel back))))
                      (list (exact->inexact (car point)) (exact->inexact (cdr point)))))))
          (append (list (vector-ref hue 0) (vector-ref hue 1) (vector-ref hue 2)
                        (exact->inexact (clamp (min (* travel 6) (* (- 1.3 travel) 4)) 0 1)))
                  (at 0) (at 0.12) (at 0.28))))))

(define at-rest '((from . 0.0) (to . 0.0) (ms . 1) (easing . "linear")))

;; The painted tree at ART, drawn in PLACE of an output HEIGHT tall, both (X Y W H).
(define* (tree-shader key place height art light moving? fps progress)
  (let ((accent (color 'primary)))
    `((key . ,key) (kind . "shader")
      (bounds . ,(list->vector place))
      (shader
       . ((name . "tree.wgsl")
          (images . #("woodland/tree/tree.png" "woodland/tree/arrival.png"
                      "woodland/tree/veins.png" "woodland/roots.png"))
          (params . ,(list->vector
                      (map exact->inexact
                           (append (list (vector-ref accent 0) (vector-ref accent 1)
                                         (vector-ref accent 2) (if moving? 1 0))
                                   light (bark-hues) art
                                   (list bar-centre (first place) (second place) height)))))
          (fps . ,fps)
          (progress . ,progress))))))

;; The tree with nothing in it, which the launcher climbs past.
(define (bare-tree width height)
  (tree-shader "tree-tree" (list 0 0 width height) height (art-rect width height)
               (make-list 10 0.0) #f 0 at-rest))

(define (tree-nodes model ax ay aw ah)
  (if (not (shaders? model))
      (image-node "tree-art" ax ay aw ah "woodland/tree/tree.png"
                  #:alpha (growth model) #:extra '((transitions . ((color . 60)))))
      (let* ((height (cdr (size model)))
             (entering (entrance-spec model))
             ;; Only while the camera moves does it need the whole output.
             (place (if (or entering (out-of-sight? model))
                        (list 0 0 (car (size model)) height)
                        (list ax ay aw ah))))
        (list (tree-shader "tree-growth" place height (list ax ay aw ah) (sent-light model)
                           (not (still? model))
                           (if (or (still? model) (away? model)) 0 tree-fps)
                           (or entering at-rest))))))

;; The alpha and fade time of mote I.
(define (mote-target model i)
  (cond ((not (born model)) (values 0.0 0))
        ((still? model) (values (mote-base i) 0))
        ((< (growth model) 1) (values (* (growth model) (mote-base i)) 60))
        (else (mote-state i (- (now model) (born model))))))

(define mote-count 16)

(define (mote-states model)
  (map (lambda (i) (call-with-values (lambda () (mote-target model i)) cons))
       (iota mote-count)))

(define (mote-nodes model width height)
  (let ((top (* 0.7 height)))
    (append-map
     (lambda (i)
       (let* ((h1 (hash-mote i 11))
              (h2 (hash-mote i 23))
              (size (+ (if (= 0 (modulo h1 9)) 5 2) (modulo h1 4))))
         (call-with-values (lambda () (mote-target model i))
           (lambda (alpha ms)
             (image-node (format #f "mote-~a" i)
                         (* width (/ (modulo h1 1009) 1009.0))
                         (* top (expt (/ (modulo h2 1000) 1000.0) 1.45))
                         size size "woodland/tree/mote.png" #:alpha (exact->inexact alpha)
                         #:extra `((transitions . ((color . ,ms)))))))))
     (iota mote-count))))

;;; Runes in the bark

;; (ORB-ROUTE PROGRESS)
(define rune-sites #((0 0.28) (2 0.48) (4 0.62)))

(define (rune-level model)
  (let ((r (rune model)))
    (if (and r (vector-ref r 2))
        (/ (round (* 50 (rune-light (- (now model) (vector-ref r 2))))) 50.0)
        0.0)))

;; #t when the rune drawn has changed since BEFORE, a level.
(define (rune-tick! model before)
  (let ((time (now model))
        (chance (env model 'random)))
    (cond
      ((not (ambient? model)) (set-rune! model #f))
      ((not (rune model))
       (set-rune! model (vector (+ time (rune-delay #t (chance))) 0 #f)))
      ((>= time (vector-ref (rune model) 0))
       (set-rune! model
                  (vector (+ time (rune-delay #f (chance)))
                          (min (- (vector-length rune-sites) 1)
                               (inexact->exact (floor (* (chance) (vector-length rune-sites)))))
                          time))))
    (not (= before (rune-level model)))))

(define (rune-nodes model ax ay aw ah)
  (let ((light (rune-level model)))
    (if (<= light 0)
        '()
        (match (vector-ref rune-sites (vector-ref (rune model) 1))
          ((orb progress)
           (let ((point (route-point (cdr (orb-route (routes model) orb)) progress))
                 (size (max 9 (* aw 0.012))))
             (path-node "tree-rune" (- (+ ax (* (car point) aw)) (/ size 2))
                        (- (+ ay (* (cdr point) ah)) (* size 0.75)) size (* size 1.5)
                        (rune-path size (even? (vector-ref (rune model) 1)))
                        (faded (color 'primary) light) #:width (max 1 (* 0.085 size)))))))))

(define (lit? model id)
  (or (equal? (hover model) id) (equal? (dashboard-focus model) id)))

;;; Hover swell and arriving light

(define (swollen model)
  (delete-duplicates
   (filter identity (list (hover model) (dashboard-focus model) (dashboard-open-section model)))))

(define (bump-level model entry)
  (match entry
    ((_ from to start) (bump-value from to (- (now model) start)))))

;; 0..1, how far the node at TARGET has swelled.
(define (bump model target)
  (cond ((still? model) (if (member target (swollen model)) 1 0))
        ((assoc target (bumps model)) => (lambda (entry) (bump-level model entry)))
        (else 0)))

(define (bumps-tick! model before)
  (let* ((wanted (swollen model))
         (time (now model))
         (moving? (any (match-lambda ((_ _ _ start) (< (- before start) bump-ms)))
                       (bumps model)))
         (turned
          (map (lambda (entry)
                 (let ((want (if (member (car entry) wanted) 1 0)))
                   (if (= want (third entry))
                       entry
                       (list (car entry) (bump-level model entry) want time))))
               (bumps model)))
         (fresh (filter-map (lambda (target)
                              (and (not (assoc target turned)) (list target 0 1 time)))
                            wanted)))
    (set-bumps! model
                (remove (match-lambda
                          ((_ _ to start) (and (= to 0) (>= (- time start) bump-ms))))
                        (append fresh turned)))
    (and (not (still? model)) (or moving? (pair? fresh)))))

(define (ignite! model target)
  (when (ambient? model)
    (set-pulses! model (acons target (now model) (alist-delete target (pulses model))))))

(define (pulse model target)
  (let ((start (assoc-ref (pulses model) target)))
    (if start (pulse-level (- (now model) start)) 0)))

(define (pulses-tick! model before)
  (let ((moving? (any (lambda (entry) (< (- before (cdr entry)) pulse-ms)) (pulses model))))
    (set-pulses! model (filter (lambda (entry) (< (- (now model) (cdr entry)) pulse-ms))
                               (pulses model)))
    moving?))

;; The glow and the widening ring of a medallion D across.
(define (pulse-nodes key cx cy d accent level)
  (if (<= level 0.01)
      '()
      (let ((glow (* d 2.6))
            (ring (* d (+ 1 (* 0.5 level))))
            (stop (lambda (at alpha) (vector at (faded accent (* 0.5 level alpha))))))
        (append
         (rect-node (string-append key "-flare") (- cx (/ glow 2)) (- cy (/ glow 2)) glow glow
                    #(1.0 1.0 1.0 1.0)
                    #:extra `((gradient . ((kind . "radial")
                                           (stops . ,(vector (stop 0 0.36) (stop 0.3 0.15)
                                                             (stop 0.65 0.03) (stop 1 0)))))))
         (rect-node (string-append key "-ripple") (- cx (/ ring 2)) (- cy (/ ring 2)) ring ring
                    (faded accent 0)
                    #:extra `((radius . ,(/ ring 2))
                              (border . ((width . 1)
                                         (color . ,(faded accent (* 0.5 level)))))))))))

(define (fading nodes ms)
  (list (car nodes) (append (cadr nodes) `((transitions . ((color . ,ms)))))))

;; A medallion D across that breathes and turns, set apart from the others by PHASE.
;; ENERGY is its glow at rest, LIT how far it is lit and FLARE the arriving light.
(define (living-medallion model key cx cy d accent phase energy lit flare)
  (let ((glow (* d 2.6)))
    (list
     `((key . ,(string-append key "-medallion")) (kind . "shader")
       (bounds . ,(vector (- cx (/ glow 2)) (- cy (/ glow 2)) glow glow))
       (shader
        . ((name . "medallion.wgsl")
           (params . ,(vector (vector-ref accent 0) (vector-ref accent 1) (vector-ref accent 2)
                              energy phase (if (still? model) 0.0 1.0)
                              (exact->inexact lit) 1.0
                              (exact->inexact flare)))
           (fps . ,(if (or (still? model) (away? model)) 0 pulse-fps))
           (progress . ((from . ,(if (still? model) 1.0 0.0))
                        (to . 1.0) (ms . ,kindle-ms) (easing . "linear")))))))))

;; The key that opens a section, engraved at the foot of its orb in the numerals of the
;; bar's workspaces, over a shadow that hides the cradle's own jewel.
(define (number-nodes key number cx cy reveal hue lit?)
  (let* ((w 68) (h 52) (x (- cx (/ w 2))) (y (- cy (/ h 2)))
         (dark (lambda (at alpha) (vector at (rgba '(14 11 16) (* alpha reveal))))))
    (append
     (rect-node (string-append key "-shade") x y w h #(1.0 1.0 1.0 1.0)
                #:extra `((order . 1)
                          (gradient . ((kind . "radial")
                                       (stops . ,(vector (dark 0 0.97) (dark 0.5 0.93)
                                                         (dark 0.75 0.4) (dark 1 0)))))))
     (fading
      (raise-by 1 (centered-text (string-append key "-number") x y w h
                                 (vector-ref #("I" "II" "III" "IV" "V" "VI") (- number 1))
                                 (* 1.45 (font 'normal))
                                 (if lit? (faded hue reveal) (rgba '(222 186 118) reveal))
                                 #:family "Burl Numerals"))
      180))))

(define (orb-nodes model section index ax ay aw ah)
  (let* ((id (section-id section))
         (light (kindled model (car (orb-route (routes model) index))))
         (reveal (stage light 0.45 0.85)))
    (if (<= light 0)
        '()
        (let* ((place (orb-place model index))
               (cx (car place))
               (cy (cdr place))
               (open? (equal? id (dashboard-open-section model)))
               (lit (or (lit? model id) open?))
               (disc (* 2 (full-width model)
                        ;; Beside the book the smallest orb is as large as the rest.
                        (max (orb-radius index) (* 0.03 (turn model)))))
               (swell (bump model id))
               (d (* disc (+ 1 (* 0.18 swell))))
               (glow (* d 2.6))
               (label (section-label section))
               (plate (+ 16 (* 0.62 (font 'normal) (string-length label))))
               (foot (max (* d 0.59) (+ (/ d 2) 13)))
               (below (+ cy (max (* d 0.78) (+ foot 14))))
               (key (string-append "orb-" id))
               (medallion (lambda (suffix visible?)
                            (image-node (string-append key suffix) (- cx (/ glow 2))
                                        (- cy (/ glow 2)) glow glow
                                        (format #f "woodland/tree/orb-~a~a.png" index
                                                (if (string=? suffix "-on") "-on" ""))
                                        #:alpha (if visible? (exact->inexact reveal) 0.0)
                                        #:extra '((transitions . ((color . 180))))))))
          (append
           (image-node (string-append key "-cradle") (- cx (* d 0.675)) (- cy (* d 0.7))
                       (* d 1.35) (* d 1.4)
                       (if lit "woodland/tree/cradle-selected.png"
                           "woodland/tree/cradle-idle.png")
                       #:alpha (stage light 0.25 0.75))
           (if (shaders? model)
               (living-medallion model key cx cy d (rgba (section-hue index)) (+ index 1)
                                 0.65 swell (pulse model id))
               (append (medallion "-off" (not lit))
                       (medallion "-on" lit)
                       (pulse-nodes key cx cy d (rgba (section-hue index)) (pulse model id))))
           (glyph-node (string-append key "-glyph") (- cx (/ d 2)) (- cy (/ d 2)) d d
                       (section-icon section) (* d 0.285) (parchment reveal))
           ;; Keeps the label legible over the bark.
           (number-nodes key (+ index 1) cx (+ cy foot) (stage light 0.6 1)
                         (rgba (section-hue index)) lit)
           (rect-node (string-append key "-plate") (- cx (/ plate 2)) below plate 22
                      (rgba '(14 11 16) (* 0.62 (stage light 0.6 1)))
                      #:extra '((radius . 11) (order . 1)))
           (fading
            (centered-text (string-append key "-label")
                           (- cx 70) (+ below 1) 140 20 label (font 'normal)
                           (cond (open? (rgba (section-hue index)))
                                 ((equal? (hover model) id) (parchment 1))
                                 (else (parchment (* 0.82 (stage light 0.6 1))))))
            180)
           (box-node key (- cx (/ disc 2) 8) (- cy (/ disc 2) 8) (+ disc 16) (+ disc 16)
                     #:extra '((input . #t))))))))

(define (hold-caption action)
  (match action
    (("lock" label . _) label)
    (("windows" . _) "Hold to boot Windows")
    ((_ label . _) (string-append "Hold to " (string-downcase label)))))

(define (root-nodes model action index ax ay aw ah)
  (let* ((id (car action))
         (target (string-append "root:" id))
         (route (root-route (routes model) index))
         (light (kindled model (car route)))
         (reveal (stage light 0.45 0.85)))
    (if (<= light 0)
        '()
        (let* ((point (route-point (cdr route) 1))
               (cx (+ ax (* (car point) aw)))
               (cy (+ ay (* (cdr point) ah)))
               (lit (lit? model target))
               (disc (* 2 root-radius (full-width model)))
               (swell (bump model target))
               (scale (+ 1 (* 0.18 swell)))
               (d (* disc scale))
               (glow (* d 2.6))
               (accent (color (if (equal? id "shutdown") 'danger 'primary)))
               (held? (and (hold model) (equal? (vector-ref (hold model) 0) id)))
               (danger? (equal? id "shutdown"))
               (name (if danger? "root-danger" (format #f "root-~a" index)))
               (key (string-append "root-" id))
               (medallion (lambda (suffix file visible?)
                            (image-node (string-append key suffix) (- cx (/ glow 2))
                                        (- cy (/ glow 2)) glow glow
                                        (string-append "woodland/tree/" file)
                                        #:alpha (if visible? (exact->inexact reveal) 0.0)
                                        #:extra '((transitions . ((color . 180))))))))
          (append
           (if (shaders? model)
               (living-medallion model key cx cy d
                                 (rgba (if danger? '(255 180 171) '(199 174 123)))
                                 (+ index 40) 0.2 swell (pulse model target))
               (append (medallion "-off" (string-append name ".png") (not lit))
                       (medallion "-on" (string-append name "-on.png") lit)
                       (pulse-nodes key cx cy d accent (pulse model target))))
           (glyph-node (string-append key "-glyph") (- cx (/ d 2)) (- cy (/ d 2)) d d
                       (third action) (* d 0.26) (parchment reveal))
           (if (and held? (> (hold-progress model) 0.01))
               (let* ((radius (* (+ (/ disc 2) 7) scale))
                      (box (+ (* 2 radius) 4)))
                 (path-node (string-append key "-hold") (- cx (/ box 2)) (- cy (/ box 2)) box box
                            (arc-path (/ box 2) (/ box 2) radius -90
                                      (* 360 (hold-progress model)))
                            accent #:width (* 3 scale)))
               '())
           (fading
            (centered-text (string-append key "-label") (- cx 110) (- cy (/ d 2) 24) 220 20
                           (hold-caption action) (font 'normal)
                           (parchment (if (or lit held?) 1 0)))
            180)
           (box-node key (- cx (/ disc 2) 8) (- cy (/ disc 2) 8) (+ disc 16) (+ disc 16)
                     #:extra '((input . #t))))))))

(define ember-ms 2300)

(define (ember-route model target)
  (let* ((root? (string-prefix? "root:" target))
         (names (if root? (map car (session-actions (config model)))
                    (map section-id (orbs model))))
         (index (list-index (lambda (name)
                              (equal? name (if root? (substring target 5) target)))
                            names)))
    (and index ((if root? root-route orb-route) (routes model) index))))

(define (start-ember! model target)
  (when (and (not (shown model)) (not (still? model)))
    (set-ember! model (cons target (now model)))))

;; How far along its route the ember has come; past 1 only its tail is left.
(define (ember-travel model)
  (let ((p (clamp (/ (- (now model) (cdr (ember model))) ember-ms) 0 1)))
    (* 1.3 (- 0.5 (* 0.5 (cos (* p (acos -1))))))))

(define (ember-nodes model ax ay aw ah)
  (let ((route (and (ember model) (ember-route model (car (ember model))))))
    (if (not route)
        '()
        (let* ((travel (ember-travel model))
               (size (* 5 (max 5 (min 8 (* aw 0.006))))))
          (append-map
           (lambda (i)
             (let ((t (- travel (* i 0.025))))
               (if (or (<= t 0) (>= t 1))
                   '()
                   (let ((point (route-point (cdr route) t)))
                     (image-node
                      (format #f "ember-~a" i)
                      (+ ax (* (car point) aw) (/ size -2) (* 9 (sin (+ (* t 19) (* i 2.4)))))
                      (+ ay (* (cdr point) ah) (/ size -2) (* 4.5 (cos (+ (* t 13) (* i 1.7)))))
                      size size "woodland/tree/ember.png"
                      #:alpha (exact->inexact
                               (* (clamp (min (* t 10) (* (- 1 t) 10)) 0 1)
                                  (- 1 (* i 0.035)))))))))
           (iota 11))))))

;;; Book pages

(define (with-bounds nodes x y w h)
  (cons (append (car nodes) `((bounds . ,(vector x y w h)))) (cdr nodes)))

(define (small-button key label enabled?)
  (layout-button key label enabled? 'surface-raised))

(define (divider key)
  (list `((key . ,key) (kind . "rect") (color . ,(faded (color 'primary) 0.35))
          (layout . ((height . 1) (shrink . 0))))))

(define (user-card model)
  (let ((face (avatar model)))
    (layout-column "user-card" '((width . 104) (height . 104) (shrink . 0))
      (if (pair? face)
          (list `((key . "user-avatar") (kind . "image") (bounds . #(0 0 104 104))
                  (image . ,face)))
          (glyph-node "user-avatar" 0 0 104 104 "person_add" 48 (color 'text-muted)))
      (rect-node "user-face" 0 0 104 104 (faded (color 'primary) 0)
                 #:extra `((input . #t) (input_role . "button") (radius . 52) (order . 1)
                           (border . ((width . 1) (color . ,(faded (color 'primary) 0.5))))
                           (states . ((hover . ((color . ,(faded (color 'primary) 0.18)))))))))))

(define (weather-summary model)
  (let* ((current (field (weather model) 'current))
         (temperature (field current 'temperature))
         (description (field current 'description))
         (unit (field (weather model) 'unit)))
    (if (and (real? temperature) (string? description))
        (format #f "~a°~a · ~a" (inexact->exact (round temperature))
                (if (string? unit) unit "") description)
        "Weather unavailable")))

(define (weather-symbol model)
  (let ((code (field (field (weather model) 'current) 'code)))
    (and (integer? code)
         (layout-column "dash-weather-icon" '((width . 24) (height . 24) (shrink . 0))
           (glyph-node "dash-weather-glyph" 0 0 24 24 (weather-icon-name code) 20
                       (color 'accent))))))

(define (header model)
  (let* ((time (localtime ((env model 'wall))))
         (twelve? (eq? #t (config-ref (config model) "services" "useTwelveHourClock")))
         (clock (string-trim (strftime (if twelve? "%l:%M %p" "%H:%M") time))))
    (layout-row "dash-header" '((gap . 20) (align . "center") (shrink . 0))
      (user-card model)
      (layout-column "dash-date" '((gap . 4) (grow . 1))
        (layout-text "dash-weekday" (strftime "%A" time)
                     #:size (font 'extra-large) #:color (color 'primary))
        (layout-text "dash-day" (string-trim (strftime "%e %B %Y" time))
                     #:size (font 'larger) #:color (color 'text))
        (layout-text "dash-uptime" (uptime-text ((env model 'uptime)))
                     #:size (font 'normal) #:color (color 'text-muted)))
      (layout-column "dash-time" '((gap . 4) (align . "end"))
        (layout-text "dash-clock" clock #:size (font 'extra-large) #:color (color 'primary))
        (layout-row "dash-weather-row" '((gap . 8) (align . "center"))
          (weather-symbol model)
          (layout-text "dash-weather" (weather-summary model) #:size (font 'larger)
                       #:color (color 'text)))))))

(define (media-strip model)
  (let* ((player (current-player model))
         (metadata (field player 'metadata))
         (title (field metadata 'title))
         (artists (field metadata 'artist))
         (can (lambda (name) (and (eq? #t (field (field player 'capabilities) name)) #t)))
         (playing? (equal? (field player 'playback_status) "playing")))
    (layout-row "dash-media" '((gap . 16) (align . "center") (shrink . 0))
      (layout-column "dash-track" '((gap . 4) (grow . 1) (shrink . 1))
        (layout-text "dash-title"
                     (if (and (string? title) (not (string-null? title))) title "Nothing playing")
                     #:size (font 'large) #:color (color 'primary))
        (layout-text "dash-artist"
                     (if (and (vector? artists) (> (vector-length artists) 0))
                         (string-join (vector->list artists) ", ")
                         "Play something for it to show up here")
                     #:size (font 'small) #:color (color 'text)))
      (icon-button "dash-previous" "skip_previous" (can 'previous) 0.3)
      (icon-button "dash-play" (if playing? "pause" "play_arrow")
                   (can (if playing? 'pause 'play)) 0.6)
      (icon-button "dash-next" "skip_next" (can 'next) 0.3))))

;; RIM is the strength of the gold ring round it.
(define (icon-button key icon enabled? rim)
  (layout-column (string-append key "-box") '((width . 44) (height . 44) (shrink . 0))
    (rect-node key 0 0 44 44 (faded (color 'primary) 0)
               #:extra `((input . ,enabled?) (input_role . "button") (radius . 22)
                         (border . ((width . 1) (color . ,(faded (color 'primary) rim))))
                         (transitions . ((color . 120)))
                         (states . ((hover . ((color . ,(faded (color 'primary) 0.16))))))))
    (glyph-node (string-append key "-glyph") 0 0 44 44 icon 24
                (parchment (if enabled? 1 0.35)))))

(define (page-nodes model section)
  (let ((page (page-for model section)))
    (if page
        (let ((nodes (page-call page 'panel-nodes #f)))
          (if nodes
              (adopt-page (page-name page) nodes)
              (layout-text "page-error" "This page failed to draw" #:color (color 'danger))))
        (layout-text "page-missing" "This page is not available"
                     #:color (color 'text-muted)))))

(define (dashboard-page model)
  (layout-column "dash-page" '((min_height . "100%") (justify . "between") (gap . 12) (shrink . 0))
    (header model)
    (divider "dash-rule-top")
    (page-nodes model "dashboard")
    (divider "dash-rule-bottom")
    (media-strip model)))

(define (picker-tile model entry index)
  (let* ((key (format #f "face-item-~a" index))
         (image (and (eq? (first entry) 'image)
                     (assoc-ref (vector-ref (picker model) 3) (third entry)))))
    (layout-column key '((width . 150) (height . 134) (shrink . 0))
      (rect-node (string-append key "-bg") 0 0 150 134 (color 'surface-raised)
                 #:extra `((input . #t) (input_role . "button") (radius . 12)
                           (states . ((hover . ((color . ,(color 'primary-soft))))))))
      (if (pair? image)
          (list `((key . ,(string-append key "-image")) (kind . "image")
                  (bounds . #(27 6 96 96)) (image . ,image)))
          (glyph-node (string-append key "-glyph") 27 6 96 96
                      (if (eq? (first entry) 'directory) "folder" "image")
                      48 (color 'text-muted)))
      (centered-text (string-append key "-name") 4 108 142 20 (second entry)
                     (font 'small) (color 'text)))))

;; The tile background is the button, so its key is the one activated.
(define (tile-index key)
  (and (string-prefix? "face-item-" key)
       (string-suffix? "-bg" key)
       (substring key 0 (- (string-length key) 3))))

(define (picker-page model)
  (match (picker model)
    (#(directory entries page _)
     (let ((visible (picker-visible model)))
       (list
        (layout-text "face-title" "Select a profile picture" #:size (font 'large))
        (layout-text "face-directory" directory #:color (color 'text-muted))
        (layout-row "face-actions" '((gap . 8) (shrink . 0))
          (small-button "face-up" "Up" (not (equal? directory "/")))
          (small-button "face-prev" "Previous" (> page 0))
          (small-button "face-next" "Next"
                        (< (* (+ page 1) picker-page-size) (length entries)))
          (small-button "face-cancel" "Cancel" #t))
        (if (null? visible)
            (layout-text "face-empty" "No folders or images here" #:color (color 'text-muted))
            (apply layout-row "face-grid" '((wrap . #t) (gap . 10))
                   (map (lambda (entry index) (picker-tile model entry index))
                        visible (iota (length visible))))))))))

(define (section-accent model section)
  (let ((index (list-index (lambda (s) (equal? (section-id s) section)) (orbs model))))
    (rgba (section-hue (or index 0)))))

(define (orb-position model section width height)
  (or (and=> (assoc section (targets model)) (lambda (t) (cons (second t) (third t))))
      (cons (/ width 2) (/ height 2))))

;; A book makes way for the next: its writing goes, its limbs let go, and it shuts on the
;; way home, so that the next one lands on an empty place.
(define fade-ms 130)
(define leave-ms 750)
(define next-delay-ms 420)

(define (leaving-ms model)
  (match (leaving model)
    (#f leave-ms)
    (#(_ #f _) 0)
    (#(_ start _) (clamp (- (now model) start) 0 leave-ms))))

(define (leaving-flight model)
  (match (leaving model)
    (#(_ _ from)
     (let ((ms (leaving-ms model)))
       (if (< from 1)
           (* from (- 1 (/ ms leave-ms)))
           (- 1 (clamp (/ (- ms fade-ms) (- leave-ms fade-ms)) 0 1)))))))

;; 0..1, how far SECTION's book is out, whether it is coming or going.
(define (flight-of model section)
  (match (leaving model)
    (#((? (lambda (id) (equal? id section))) _ _) (leaving-flight model))
    (_ (if (equal? (shown model) section) (flight model) 0))))

;; SECTION's book at FLIGHT, 0 at its orb and 1 open.  One node draws it from the first
;; frame to rest, so landing swaps nothing.
(define* (grimoire model key section flight width height #:key (alpha 1) (shadow? #t))
  (match (book-flight-rect (book-ref (book-geometry width height) 'book)
                           (orb-position model section width height) flight)
    ((x y w h)
     (let ((alpha (* alpha (clamp (* 5 flight) 0 1))))
       (if (shaders? model)
           ;; Room for the shadow, the tilt and the cover rising toward the eye.
           (let ((side (* w 0.08))
                 (over (* h 0.24))
                 (accent (section-accent model section))
                 (letters (rune-places section)))
             (list
              `((key . ,key) (kind . "shader")
                (bounds . ,(vector (- x side) (- y over) (+ w (* 2 side)) (+ h (* 2 over))))
                (shader
                 . ((name . "book.wgsl")
                    (images . ,(vector (section-cover section)))
                    (params . ,(list->vector
                                (map exact->inexact
                                     (cons* side over w h
                                           (flight-tilt flight) (flight-unfurl flight)
                                           alpha (if shadow? 1 0)
                                           (vector-ref accent 0) (vector-ref accent 1)
                                           (vector-ref accent 2) (hold-of-book model section)
                                           (if (ambient? model) 1 0) (length letters) 0 0
                                           (append letters
                                                   (make-list (- 12 (length letters)) 0))))))
                    (fps . ,(if (ambient? model) pulse-fps 0)))))))
           (append
            (rect-node key x y w h (rgba '(28 23 21) alpha)
                       #:extra `((radius . 6)
                                 (border . ((width . 2)
                                            (color . ,(rgba '(150 122 76) alpha))))))
            (if (< flight 1)
                (image-node (string-append key "-cover") x y w h (section-cover section)
                            #:alpha (* alpha (- 1 (flight-unfurl flight))))
                '())))))))

(define (grimoire-key section) (string-append "grimoire-" section))

;; Limbs that can take hold of a book, each as its seed, side and thickness, where it leaves
;; the tree's painting, the corner it turns and its end, both in fractions of the book, and
;; the side of it the page is on.
(define (over-the-top seed end) `(,seed -1 0.25 (0.84 . 0.305) (-0.03 . 0.003) (,end . 0.003) 1))
(define (up-the-spine seed end) `(,seed 1 0.27 (0.80 . 0.905) (0.002 . 1.088) (0.002 . ,end) 1))
(define (underneath seed end) `(,seed 1 0.25 (0.86 . 0.53) (-0.03 . 0.997) (,end . 0.997) -1))

;; No two books are held alike, so the limbs move from one to the next.
(define (limbs-of section)
  (match section
    ("media" (list (over-the-top 2 0.92) (underneath 5 0.5)))
    ("performance" (list (up-the-spine 3 0.35) (over-the-top 6 0.42)))
    ("weather" (list (underneath 2 0.78) (over-the-top 7 0.34)))
    ("tasks" (list (underneath 3 0.62)))
    ("settings" (list (over-the-top 3 0.80) (up-the-spine 6 0.5)))
    (_ (list (up-the-spine 1 0.06) (over-the-top 4 0.66)))))

(define (bine-nodes model width height)
  (let* ((section (and=> (grip model) car))
         (grown (if section (hold-of-book model section) 0))
         (accent (color 'primary)))
    (define (bine key order seed side reach art page . points)
      (match points
        ((from-x from-y corner-x corner-y to-x to-y)
         (let* ((room (* 0.55 art))
                (left (- (min from-x corner-x to-x) room))
                (top (- (min from-y corner-y to-y) room)))
           `((key . ,key) (kind . "shader") (order . ,order)
             (bounds . ,(vector left top (- (+ (max from-x corner-x to-x) room) left)
                                (- (+ (max from-y corner-y to-y) room) top)))
             (shader
              . ((name . "bine.wgsl")
                 (images . #("woodland/bough.png" "woodland/bough-growth.png"))
                 (params . ,(list->vector
                             (map exact->inexact
                                  (list (- from-x left) (- from-y top)
                                        (- corner-x left) (- corner-y top)
                                        (- to-x left) (- to-y top) reach art
                                        seed side grown (if (ambient? model) 1 0)
                                        (vector-ref accent 0) (vector-ref accent 1)
                                        (vector-ref accent 2) page))))
                 (fps . ,(if (ambient? model) tree-fps 0)))))))))
    (if (or (<= grown 0) (not (shaders? model)))
        '()
        (match (append (turned-rect width height 1)
                       (book-ref (book-geometry width height) 'book))
          ((ax ay aw ah x y w h)
           (map (lambda (limb index)
                  (match limb
                    ((seed side art (from-x . from-y) (corner-x . corner-y) (to-x . to-y) page)
                     (bine (format #f "book-limb-~a" index) (+ index 1) seed side
                           (* 0.085 h) (* art h) page
                           (+ ax (* from-x aw)) (+ ay (* from-y ah))
                           (+ x (* corner-x w)) (+ y (* corner-y h))
                           (+ x (* to-x w)) (+ y (* to-y h))))))
                (limbs-of section) '(0 1)))))))

;; The book of the section left behind, going back into its orb under the new one.
(define (leaving-nodes model width height)
  (match (leaving model)
    (#(section _ from)
     (let* ((ms (leaving-ms model))
            (written? (and (>= from 1) (< ms fade-ms))))
       (raise-by
        9
        (append
         (grimoire model (grimoire-key section) section (leaving-flight model) width height)
         (if written?
             (append
              (map without-input (book-content model section (book-geometry width height)))
              (raise-by 40 (grimoire model "book-veil" section 1 width height
                                     #:alpha (/ ms fade-ms) #:shadow? #f)))
             '())))))
    (#f '())))

(define (without-input node)
  (remove (lambda (entry) (memq (car entry) '(input input_role autofocus capture_keys))) node))

;; How far the writing has come up on the open page.
(define (page-ink model)
  (let ((flight (flight model)))
    (cond ((shaders? model) (clamp (/ (- flight 0.78) 0.22) 0 1))
          ((and (>= flight 1) (not (closing? model))) 1)
          (else 0))))

(define (book-nodes model width height)
  (let ((section (shown model)))
    (if (not section)
        '()
        (let* ((progress (flight model))
               (geometry (book-geometry width height))
               (ink (page-ink model)))
          (map raise-over-tree
               (append
                ;; The book takes every click on its stage, in flight too.
                (apply (lambda (x y w h)
                         (rect-node "book-stage" x y w h #(0 0 0 0)
                                    #:extra '((input . #t) (order . -5))))
                       (book-ref geometry 'stage))
                (grimoire model (grimoire-key section) section progress width height)
                (bine-nodes model width height)
                (if (> ink 0) (book-content model section geometry) '())
                ;; The bare page over the writing, clearing.
                (if (< 0 ink 1)
                    (raise-by 40 (grimoire model "book-veil" section progress width height
                                           #:alpha (- 1 ink) #:shadow? #f))
                    '())))))))

;; The tree's glyphs and labels are ordered above its images, and must not show
;; through the book.
(define (raise-over-tree node)
  (let ((order (or (assq-ref node 'order) 0)))
    (cons (cons 'order (+ order 10))
          (remove (lambda (entry) (eq? (car entry) 'order)) node))))

(define (book-content model section geometry)
  (append
   (match (book-ref geometry 'book)
     ((x y w h)
      ;; Set in the star of the page's corner.
      (let* ((q (/ w 1500)) (d (* 40 q))
             (left (- (+ x w) (* 46 q) (/ d 2))) (top (- (+ y (* 46 q)) (/ d 2))))
        (append
         (rect-node "book-close" left top d d (rgba '(24 18 16))
                    #:extra `((input . #t) (input_role . "button") (radius . ,(/ d 2)) (order . 2)
                              (border . ((width . 1) (color . ,(rgba '(190 156 98) 0.7))))
                              (states . ((hover . ((color . ,(rgba '(74 56 38)))))))))
         (raise-by 2 (glyph-node "book-close-mark" left top d d "close" 18 (parchment 1)))))))
   (match (book-ref geometry 'page)
     ((left top width height)
      (with-bounds
       ;; The settings page scrolls itself.
       (if (deferred? section)
           (page-nodes model section)
           (apply layout-scroll "book-content" '((gap . 12))
                  (if (picker model)
                      (picker-page model)
                      (page-content model section))))
       left top width height)))))

(define (page-content model section)
  (let* ((k (page-scale model section))
         (enlarged (lambda (nodes) (map (lambda (node) (scale-node k node)) nodes))))
    (cond ((equal? section "dashboard") (list (enlarged (dashboard-page model))))
          ((equal? section "tasks") (list (enlarged (page-nodes model section))))
          ;; The others are shorter than the page.
          (else
           (list (layout-column "book-middle"
                                '((min_height . "100%") (justify . "center") (shrink . 0))
                   (enlarged (page-nodes model section))))))))

;; Uncaptured, Escape hides the surface before an open menu or field can take it.
(define (capturing-escape model nodes)
  (if (equal? (dashboard-open-section model) "settings")
      (map (lambda (node)
             (if (eq? (assq-ref node 'input) #t)
                 (acons 'capture_keys #("Escape") node)
                 node))
           nodes)
      nodes))

(define (dashboard-nodes model)
  (match (size model)
    ((width . height)
     (match (tree-rect model)
       ((ax ay aw ah)
        (list->vector
         (capturing-escape
          model
          (append
           (backdrop-nodes model width height ax ay aw ah)
           (tree-nodes model ax ay aw ah)
           (withdrawn model (hung-nodes model width height ax ay aw ah))
           (owl-nodes model width height ax ay aw ah)))))))))

;;; The owl

;; The bar's owl flies out with the tree and lands in the fork of its crown.
(define owl-out-ms 1900)
(define owl-in-ms 1100)
(define owl-perch '(0.512 . 0.345))
(define owl-size 116)
;; Its box on the bar, as `bar-owl' in (burl bar) draws it.
(define owl-bar-middle '(30 . 56.5))
(define owl-bar-size 53.04)

(define (owl-ms model) (match (owl model) (('sky . _) owl-in-ms) (_ owl-out-ms)))

(define (owl-flying? model time)
  (and (owl model) (not (still? model)) (not (away? model))
       (< (- time (cdr (owl model))) (+ (owl-ms model) 40))))

(define (bezier p a b c d)
  (let ((q (- 1 p)))
    (define (mix pick)
      (+ (* q q q (pick a)) (* 3 q q p (pick b)) (* 3 q p p (pick c)) (* p p p (pick d))))
    (cons (mix car) (mix cdr))))

(define (smooth from to value) (stage value from to))

;; #(X Y SIZE LEAN LIFT LAG OPEN SETTLED) of the owl at TIME, had it not been called home.
(define (owl-pose model time width height ax ay aw ah)
  (let* ((perch (cons (+ ax (* (car owl-perch) aw)) (+ ay (* (cdr owl-perch) ah))))
         (ms (if (owl model) (- time (cdr (owl model))) owl-out-ms))
         (p (clamp (/ ms (owl-ms model)) 0 1))
         (from-sky? (and (owl model) (eq? (car (owl model)) 'sky))))
    (if (or (>= p 1) (still? model))
        (vector (car perch) (cdr perch) owl-size 0 0 0 0 1)
        (let* ((route (if from-sky?
                          (list (cons (* 0.86 width) -140) (cons (* 0.80 width) (* 0.30 height))
                                (cons (* 0.60 width) (* 0.42 height)) perch)
                          (list owl-bar-middle (cons (* 0.30 width) (* 0.05 height))
                                (cons (* 1.12 width) (* 0.42 height)) perch)))
               (at (lambda (p) (apply bezier (smooth (if from-sky? -0.4 0.05) 0.96 p) route)))
               (here (at p)) (soon (at (min 1 (+ p 0.02))))
               (away (sin (* (acos -1) p)))
               (start (if from-sky? 150 owl-bar-size)))
          (vector (car here) (cdr here)
                  (+ start (* (- owl-size start) (smooth 0 0.9 p)) (* 70 away))
                  (* (clamp (/ (- (car soon) (car here)) 60) -0.5 0.5) (- 1 (smooth 0.75 0.95 p)))
                  (beat ms 'lift) (beat ms 'lag)
                  (* (if from-sky? 1 (smooth 0 0.08 p)) (- 1 (smooth 0.93 1 p)))
                  (max (if from-sky? 0 (- 1 (smooth 0 0.05 p))) (smooth 0.95 1 p)))))))

(define (beat ms part)
  (let ((turn (* 2 (acos -1) (/ ms 230))))
    (if (eq? part 'lift)
        (+ 0.25 (* 0.62 (sin turn)))
        (* 0.30 (cos turn)))))

;; The way back to the bar, from wherever POSE has the owl.
(define (owl-homing pose gone ms)
  (match pose
    (#(x y size lean lift lag open settled)
     (let* ((p (smooth 0 0.92 gone))
            (here (bezier p (cons x y) (cons (* 0.75 x) (- y 160)) (cons (+ 90 (* 0.2 x)) 10)
                          owl-bar-middle)))
       (vector (car here) (cdr here) (+ size (* p (- owl-bar-size size)))
               (* -0.4 (sin (* (acos -1) gone))) (beat ms 'lift) (beat ms 'lag)
               (* (max open (smooth 0 0.12 gone)) (- 1 (smooth 0.85 0.97 gone)))
               (max (* settled (- 1 (smooth 0 0.12 gone))) (smooth 0.88 0.98 gone)))))))

;; Dark over the bar's own owl, which the scene has yet to cover, while this one is away.
(define (empty-perch model)
  (if (>= (entrance model) 0.36)
      '()
      (match owl-bar-middle
        ((x . y)
         (let ((dark (lambda (at alpha)
                       (vector at (rgba '(28 22 25) (* alpha (- 1 (smooth 0.23 0.36 (entrance model)))))))))
           (rect-node "tree-owl-gone" (- x 30) (- y 42) 60 84 #(1.0 1.0 1.0 1.0)
                      #:extra `((order . -11)
                                (gradient . ((kind . "radial")
                                             (stops . ,(vector (dark 0 1) (dark 0.6 1)
                                                               (dark 1 0))))))))))))

(define (owl-nodes model width height ax ay aw ah)
  (let ((alpha (if (departing model) 1 (remaining model))))
    (if (or (not (shaders? model)) (not (born model)) (<= alpha 0))
        '()
        (match (match (departing model)
                 (#(start _ _)
                  (owl-homing (owl-pose model start width height ax ay aw ah)
                              (departed model) (- (now model) start)))
                 (#f (owl-pose model (now model) width height ax ay aw ah)))
          (#(x y size lean lift lag open settled)
           (let* ((side (* size (+ 1.1 (* 1.7 open)))) (half (/ side 2)))
             (append
              (if (departing model) '() (empty-perch model))
              (list
               `((key . "tree-owl-bird") (kind . "shader") (order . 4)
                 (bounds . ,(vector (- x half) (- y half) side side))
                 (shader
                  . ((name . "owl.wgsl")
                     (images . #("woodland/companions.png"))
                     (params . ,(list->vector
                                 (map exact->inexact
                                      (list half half size lean lift lag open settled
                                            alpha (if (ambient? model) 1 0) 0 0))))
                     (fps . ,(if (ambient? model) pulse-fps 0))))))
              ;; As on the bar, it leads to the sky.
              (if (and (>= settled 1) (not (departing model)))
                  (rect-node "tree-owl" (- x (* 0.33 size)) (- y half) (* 0.66 size) size
                             #(0 0 0 0) #:extra '((input . #t)))
                  '()))))))))

;; What hangs in the tree and over it.
(define (hung-nodes model width height ax ay aw ah)
  (let ((actions (session-actions (config model))))
    (append
     (veil-nodes model width ay aw ah)
     (rune-nodes model ax ay aw ah)
     (mote-nodes model width height)
     (rect-node "tree-trunk" (- (+ ax (/ aw 2)) (* height 0.04)) (* height 0.7)
                (* height 0.08) (* height 0.3) #(0 0 0 0) #:extra '((input . #t)))
     (append-map (lambda (section index)
                   (orb-nodes model section index ax ay aw ah))
                 (orbs model) (iota (length (orbs model))))
     (append-map (lambda (action index)
                   (root-nodes model action index ax ay aw ah))
                 actions (iota (length actions)))
     (ember-nodes model ax ay aw ah)
     (dim (close-nodes width height (+ ax (/ aw 2))) (not (grown? model)) 220)
     (leaving-nodes model width height)
     (book-nodes model width height))))

;; The opacity parameter of each shader that hangs in the tree.
(define dimmed-by '(("medallion.wgsl" . 7) ("book.wgsl" . 6) ("tree-scene.wgsl" . 3)
                    ("bine.wgsl" . 10)))

(define veil-out-ms 170)
(define veil-in-ms 320)

(define (veil-progress model)
  (match (veil model)
    (#f 1)
    ((shows? . start)
     (clamp (/ (- (now model) start) (if shows? veil-in-ms veil-out-ms)) 0 1))))

;; Whether what hangs in the tree is out, or going out, for a flight.
(define (out-of-sight? model)
  (match (veil model) (#f #f) ((shows? . _) (not shows?))))

;; 1..0, how much of what hangs in the tree is left.
(define (remaining model)
  (cond ((departing model) (- 1 (clamp (/ (departed model) 0.35) 0 1)))
        ((out-of-sight? model) (- 1 (veil-progress model)))
        (else (veil-progress model))))

;; NODES, put out before the camera leaves the tree and back again once it rests.
(define (withdrawn model nodes)
  (let ((left (remaining model))
        (out? (or (departing model) (out-of-sight? model))))
    (define (dimmed node shader slot)
      (let ((params (vector-copy (assq-ref shader 'params))))
        (vector-set! params slot (exact->inexact (* left (vector-ref params slot))))
        (acons 'shader (acons 'params params (alist-delete 'params shader))
               (alist-delete 'shader node))))
    (cond
      ((and (not (departing model)) (not (veil model))) nodes)
      ((and (<= left 0) (out-of-sight? model)) '())
      (else
        (filter-map
         (lambda (node)
           (match (assq-ref node 'shader)
             (#f node)
             ;; A page's own shaders have no such parameter and go at once.
             (shader (and=> (assoc-ref dimmed-by (assq-ref shader 'name))
                            (lambda (slot) (dimmed node shader slot))))))
         ;; A node that has only come back starts clear.
         (dim nodes (or out? (<= left 0)) (if out? 140 veil-in-ms)))))))

;;; Input

(define (activate-own! model key)
  (cond
    ((member key '("tree-ground" "tree-close")) (dashboard-depart! model))
    ((string-prefix? "orb-" key) (toggle-section! model (substring key 4)))
    ((string-prefix? "root-" key)
     (let ((id (substring key 5)))
       (and (not (needs-hold? id)) (run-action! model id))))
    ((equal? key "book-close") (fold-section! model))
    ((equal? key "user-face") (show-directory! model (env model 'home) 0))
    ((tile-index key) => (lambda (tile) (picker-activate! model tile)))
    ((string-prefix? "face-" key) (picker-activate! model key))
    ((equal? key "dash-previous") (transport! model "previous" 'previous))
    ((equal? key "dash-next") (transport! model "next" 'next))
    ((equal? key "dash-play")
     (let ((player (current-player model)))
       (transport! model "play_pause"
                   (if (equal? (field player 'playback_status) "playing") 'pause 'play))))
    (else #f)))

(define (open-tasks! model tab)
  (open-section! model "tasks")
  (let ((page (page-named model "tasks")))
    (page-call page 'panel-show-tab! #f tab (page-send model page))
    #t))

(define (dashboard-activate! model key)
  (match (split-page-key key)
    ((name . inner)
     (let ((page (page-named model name)))
       (cond
         ((not page) #f)
         ((and (equal? name "calendar") (equal? inner "calendar-open")
               (page-named model "tasks") (assoc "tasks" (orbs model)))
          (open-tasks! model "calendar"))
         (else
          (page-call page 'panel-activate! #f inner (page-send model page))
          (close-if-page-closed! model page)
          #t))))
    (#f (activate-own! model key))))

(define (move-focus! model dx dy)
  (cancel-hold! model)
  (let ((next (spatial-next (targets model) (dashboard-focus model) dx dy)))
    (set-focus! model next)
    (when next (start-ember! model next))
    #t))

(define (activate-focus! model repeat?)
  (let ((focus (dashboard-focus model)))
    (cond
      ((not focus) #f)
      ((string-prefix? "root:" focus)
       (let ((id (substring focus 5)))
         (cond ((not (needs-hold? id)) (and (not repeat?) (run-action! model id)))
               ((and repeat? (hold model))
                (vector-set! (hold model) 2 (now model))
                #f)
               ((not repeat?) (start-hold! model id #t))
               (else #f))))
      (repeat? #f)
      (else (open-section! model focus)))))

(define (edge-section! model last?)
  (let ((all (orbs model)))
    (open-section! model (section-id (if last? (car (last-pair all)) (car all))))))

;; The open settings book sees keys first, from wherever the focus is.
(define (settings-key! model message)
  (and (equal? (dashboard-open-section model) "settings")
       (let ((page (page-named model "settings")))
         (and page
              (let ((consumed? (page-call page 'panel-input! #f message #f 0 0 0
                                          (page-send model page))))
                (close-if-page-closed! model page)
                consumed?)))))

;; The open task list takes Up, Down and Return until the arrows leave its tab.
(define (task-list-key? model name)
  (and (member name '("Up" "Down" "Return"))
       (equal? (dashboard-open-section model) "tasks")
       (equal? (dashboard-focus model) "tasks")
       (page-named model "tasks")
       #t))

(define (task-list-input! model name)
  (let ((page (page-named model "tasks")))
    (page-call page 'panel-input! #f
               `(("key" . "tasks-focus") ("event" . "keypress") ("name" . ,name))
               #f 0 0 0 (page-send model page))))

(define (key-input! model name repeat?)
  (match name
    ((? (lambda (name) (task-list-key? model name)))
     (and (not (and repeat? (equal? name "Return")))
          (task-list-input! model name)))
    ("Left" (move-focus! model -1 0))
    ("Right" (move-focus! model 1 0))
    ("Up" (move-focus! model 0 -1))
    ("Down" (move-focus! model 0 1))
    ("Home" (edge-section! model #f))
    ("End" (edge-section! model #t))
    ((or "Return" "space") (activate-focus! model repeat?))
    (_ #f)))

(define (text-input! model text)
  (let ((digit (and (= (string-length text) 1) (string->number text))))
    (cond ((equal? text " ") (activate-focus! model #f))
          ((and digit (<= 1 digit (length (orbs model))))
           (open-section! model (section-id (list-ref (orbs model) (- digit 1)))))
          (else #f))))

(define (node-target key)
  (cond ((not (string? key)) #f)
        ((string-prefix? "orb-" key) (substring key 4))
        ((string-prefix? "root-" key) (string-append "root:" (substring key 5)))
        (else #f)))

(define (pointer-input! model event key)
  (let ((target (node-target key)))
    (and target
         (match event
           ("hover_enter"
            (set-hover! model target)
            (unless (string-prefix? "root:" target) (ignite! model target))
            (start-ember! model target)
            #t)
           ("hover_leave"
            (when (equal? (hover model) target) (set-hover! model #f))
            (cancel-hold! model)
            #t)
           ("press"
            (and (string-prefix? "root:" target)
                 (start-hold! model (substring target 5) #f)))
           ((or "release" "cancel") (cancel-hold! model))
           (_ #f)))))

;; MESSAGE is a renderer input; the rest are the host's panel-input! arguments.
(define (dashboard-input! model message channel epoch applied sequence)
  ;; Page NAME's own coordinates, before the book enlarged it.
  (define (unscaled name message)
    (let ((k (page-scale model (or (shown model) name))))
      (map (match-lambda
             (((and key (or "x" "y")) . (? number? value)) (cons key (/ value k)))
             (entry entry))
           message)))
  (let ((event (field message 'event))
        (key (field message 'key)))
    (match (split-page-key key)
      ((name . inner)
       (let ((page (page-named model name)))
         (and page
              (let ((changed?
                     (page-call page 'panel-input! #f
                                (acons "key" inner
                                       (alist-delete "key" (unscaled name message)))
                                channel epoch applied sequence (page-send model page))))
                (close-if-page-closed! model page)
                changed?))))
      (#f
       (match event
         ("keypress"
          (or (settings-key! model message)
              (let ((modifiers (field message 'modifiers)))
                (and (member modifiers '(#f () #()))
                     (key-input! model (field message 'name)
                                 (eq? #t (field message 'repeat)))))))
         ("text" (or (settings-key! model message)
                     (text-input! model (or (field message 'text) ""))))
         (_ (pointer-input! model event key)))))))

;;; Time

(define (collect-jobs! model)
  (let ((finished (filter-map (match-lambda
                                ((key . poll)
                                 (let ((image (poll))) (and image (cons key image)))))
                              (jobs model))))
    (set-jobs! model (remove (lambda (job) (assoc (car job) finished)) (jobs model)))
    (for-each
     (match-lambda
       (('avatar . image) (set-avatar! model image))
       ((path . image)
        (when (picker model)
          (vector-set! (picker model) 3 (acons path image (vector-ref (picker model) 3))))))
     finished)
    (pair? finished)))

(define (reboot-tick! model)
  (and (pending-reboot model)
       (let ((status ((env model 'reap) (pending-reboot model))))
         (and status
              (begin
                (set-pending-reboot! model #f)
                (when (eqv? status 0)
                  (let ((reboot (action-named model "reboot")))
                    (when reboot ((env model 'run) (fourth reboot)))))
                (close! model)
                #t)))))

(define (dashboard-tick! model time)
  (let* ((was-still (still? model))
         (growing? (or (not (born model))
                       (and (lit-from model)
                            (< (- (now model) (lit-from model)) (+ (kindle-start 1) kindle-ms 60)))))
         (before (now model))
         (lit-before (rune-level model))
         (changed? #f))
    (define (mark! value) (when value (set! changed? #t)))
    (set-still! model (and ((env model 'still)) #t))
    (mark! (not (eq? was-still (still? model))))
    (when (still? model)
      (set-ember! model #f)
      (set-pulses! model '()))
    (set-now! model time)
    (unless (waited model) (set-waited! model time))
    ;; The entrance waits for the output's real size, but not for ever.
    (when (and (not (born model))
               (or (sized? model) (still? model) (>= (- time (waited model)) 250)))
      (set-born! model time)
      (set-owl! model (cons 'bar time))
      (set-lit-from! model time))
    (mark! (and growing? (not (still? model))))
    (mark! (owl-flying? model before))
    (when (veil model)
      (mark! (< (- before (cdr (veil model))) (+ veil-in-ms 40)))
      (when (and (car (veil model)) (>= (veil-progress model) 1))
        (set-veil! model #f)))
    (when (departing model)
      (mark! #t)
      (when (>= (departed model) 1) (close! model)))
    (when (shown model)
      (match (leaving model)
        (#(section #f from) (set-leaving! model (vector section time from)))
        (_ #f))
      (unless (flight-start model)
        (set-flight-start! model (+ time (if (leaving model)
                                             (max 0 (- next-delay-ms (leaving-ms model)))
                                             0)))
        (mark! #t))
      (let ((elapsed (- time (flight-start model))))
        (when (< elapsed (+ flight-ms 60)) (mark! #t))
        (when (and (closing? model) (>= elapsed flight-ms))
          (set-shown! model #f)
          (set-closing! model #f)
          (mark! #t))))
    (mark! (hold-tick! model))
    (mark! (drift-tick! model (- time before)))
    (mark! (grip-tick! model (- time before)))
    (when (and (leaving model) (>= (leaving-ms model) leave-ms))
      (set-leaving! model #f)
      (mark! #t))
    (when (ember model)
      (match (ember model)
        ((target . start)
         ;; Only while sparks move, and once more to clear them.
         (mark! (<= (- before start) ember-ms))
         (when (and (< (- before start) ember-ms) (>= (- time start) ember-ms))
           (ignite! model target))
         (when (> (- time start) ember-ms)
           (cond ((not (equal? target (dashboard-focus model))) (set-ember! model #f))
                 ((> (- time start) (+ ember-ms 2100)) (start-ember! model target)))))))
    (mark! (bumps-tick! model before))
    (mark! (pulses-tick! model before))
    (mark! (rune-tick! model lit-before))
    (let ((minute (quotient ((env model 'wall)) 60))
          (heading (and (not (away? model)) (mote-states model))))
      (mark! (not (eqv? minute (minute-of model))))
      (mark! (and heading (not (equal? heading (motes model)))))
      (set-minute! model minute)
      (when heading (set-motes! model heading)))
    (picker-jobs! model)
    (mark! (collect-jobs! model))
    (mark! (reboot-tick! model))
    (for-each (lambda (page)
                (when (page-call page 'panel-tick! #f time)
                  (mark! (eq? page (page-for model (shown model)))))
                (close-if-page-closed! model page))
              (pages model))
    (when (own-messages! model)
      (mark! (equal? (shown model) "settings")))
    (set-children! model (remove (lambda (pid) ((env model 'reap) pid)) (children model)))
    changed?))

(define (minute-of model) (minute model))

;; The tree turns aside for the open book and takes hold of it; letting go is quicker, to
;; be done before the book leaves.
(define hold-in-ms 1400)
(define let-go-ms 640)
(define (drift-tick! model elapsed)
  (let* ((goal (cond ((departing model) (drift model))
                     ((dashboard-open-section model) 1)
                     (else 0)))
         (at (drift model))
         ;; An idle tree ticks rarely; a long gap must not jump the whole way.
         (step (if (still? model) 1 (/ (min elapsed 34) (if (= goal 1) hold-in-ms let-go-ms)))))
    (and (not (= at goal))
         (begin
           (set-drift! model (if (> goal at) (min goal (+ at step)) (max goal (- at step))))
           #t))))

;; The limbs take hold of a book once it has landed beside the turned tree, and let go
;; before another comes.
(define grip-in-ms 840)
(define grip-out-ms 340)
(define (grip-tick! model elapsed)
  (let ((open (dashboard-open-section model)) (elapsed (min elapsed 34)))
    (match (grip model)
      ((? (lambda (_) (departing model))) #f)
      (#f (and open (>= (drift model) 0.4) (>= (flight model) 0.5)
               (begin (set-grip! model (cons open (if (still? model) 1 0))) #t)))
      ((section . level)
       (let ((held? (equal? section open)))
         (cond ((and held? (>= level 1)) #f)
               (held? (set-grip! model (cons section (if (still? model) 1
                                                         (min 1 (+ level (/ elapsed grip-in-ms))))))
                      #t)
               ((or (still? model) (<= level (/ elapsed grip-out-ms))) (set-grip! model #f) #t)
               (else (set-grip! model (cons section (- level (/ elapsed grip-out-ms)))) #t)))))))

;;; The dashboard's room of the world, and the panel that opens in it

(export make-panel tree-room scene-nodes)

;; The camera sets out for a tree that has already grown.
(define (dashboard-arrive! model time)
  (set-now! model time)
  (set-born! model (- time grow-ms 1000))
  (set-lit-from! model (and (not (shaders? model)) (- time grow-ms kindle-ms 1000)))
  (set-veil! model (and (shaders? model) (cons #f (- time 1000))))
  (set-away! model #f))

;; The camera sets out for the sky: what hangs in the tree goes out first.
(define (dashboard-lift! model time)
  (when (and (shaders? model) (not (out-of-sight? model)))
    (set-now! model time)
    (set-hover! model #f)
    (set-ember! model #f)
    (set-veil! model (cons #f time))))

;; The camera has come to rest at the tree, whose medallions light again.
(define (dashboard-land! model time)
  (when (and (shaders? model) (out-of-sight? model))
    (set-now! model time)
    (set-lit-from! model (- time (kindle-start 0)))
    (set-owl! model (cons 'sky time))
    (set-veil! model (cons #t time))))

;; Out of sight the book folds at once and its page stops sampling.
(define (dashboard-leave! model)
  (visibility! model (dashboard-open-section model) #f)
  (set-picker! model #f)
  (set-hold! model #f)
  (set-hover! model #f)
  (set-away! model #t)
  (set-ember! model #f)
  (set-bumps! model '())
  (set-pulses! model '())
  (set-rune! model #f)
  (set-leaving! model #f)
  (set-open! model #f)
  (set-drift! model 0)
  (set-grip! model #f)
  (set-shown! model #f)
  (set-closing! model #f)
  (set-flight-start! model #f))

;; Keys are stable across the animation frames that make pointer input stale.
(define (dashboard-input-stale? model message)
  (match (split-page-key (field message 'key))
    ((name . inner)
     (and (page-call (page-named model name) 'panel-input-stale? #f
                     (acons "key" inner (alist-delete "key" message)))
          #t))
    (#f #t)))

(define tree-room
  `((make . ,(lambda () (make-dashboard)))
    (data . ,(lambda (_model)
               ;; It draws its own way in and out.
               '((sensitive . #t) (service . "dashboard") (keyboard . "shared")
                 (reveal . #f) (leave . #t))))
    (specs . ,dashboard-worker-specs)
    (capabilities . ,dashboard-capabilities!)
    (start . ,dashboard-start!)
    (nodes . ,dashboard-nodes)
    (message . ,(lambda (model worker message _send!)
                  (dashboard-message! model worker message)))
    (activate . ,(lambda (model key _send!) (dashboard-activate! model key)))
    (input . ,(lambda (model message channel epoch applied sequence _send!)
                (dashboard-input! model message channel epoch applied sequence)))
    (stale? . ,dashboard-input-stale?)
    (rect . ,tree-rect)
    (entrance . ,entrance-spec)
    (depart . ,dashboard-depart!)
    (idle? . ,(lambda (model) (not (dashboard-open-section model))))
    (tick . ,dashboard-tick!)
    (closed? . ,dashboard-closed?)
    (arrive . ,dashboard-arrive!)
    (lift . ,dashboard-lift!)
    (land . ,dashboard-land!)
    (leave . ,dashboard-leave!)
    (viewport . ,dashboard-viewport!)))

(define (make-panel _name) (make-world 'tree (make-dashboard) #:hooks tree-room))
