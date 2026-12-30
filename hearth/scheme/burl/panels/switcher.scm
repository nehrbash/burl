;; The window switcher, plus the preview-card pieces the share picker and the
;; window info popout draw with.
(define-module (burl panels switcher)
  #:declarative? #f
  #:use-module (burl panel-kit)
  #:use-module (burl hypr-ipc)
  #:use-module (burl job)
  #:use-module (burl icons)
  #:use-module (burl frame)
  #:use-module (hearth controls)
  #:use-module (hearth panel)
  #:use-module (hearth theme)
  #:use-module (json)
  #:use-module (ice-9 match)
  #:use-module (ice-9 textual-ports)
  #:use-module (srfi srfi-1)
  #:use-module (srfi srfi-9)
  #:use-module (srfi srfi-13)
  #:export (window-list make-previews previews-pending? previews-request! previews-message!
            previews-image previews-settled? previews-worker-spec preview-budget
            previews-stream! preview-source
            make-app-icons app-icons-tick! app-icon
            with-alpha glyph-node plain-button preview-card card-preview-box
            grid-columns grid-rows fit-size reveal-offset tab-step window-commands
            modifier?
            make-switcher switcher-nodes switcher-activate! switcher-input! switcher-tick!
            switcher-message! switcher-start! switcher-viewport! switcher-closed?
            switcher-selected switcher-filter switcher-shown))

(define (field value key)
  (and (pair? value) (let ((entry (assoc key value))) (and entry (cdr entry)))))

(define (text-of object key)
  (let ((value (field object key))) (if (string? value) value "")))

;;; Windows

(define (address? value)
  (and (string? value) (< 2 (string-length value) 24) (string-prefix? "0x" value)
       (string-every char-set:hex-digit value 2)))

;; CLIENTS is the parsed `j/clients` vector; the result is most recently focused
;; first.  `id` is the identifier the preview worker knows a toplevel by.
(define (window-list clients)
  (let ((windows
         (filter-map
          (lambda (client)
            (let ((address (field client "address"))
                  (history (field client "focusHistoryID"))
                  (workspace (text-of (field client "workspace") "name")))
              (and (address? address)
                   (not (equal? (assoc "mapped" client) '("mapped" . #f)))
                   `((address . ,address)
                     (id . ,(text-of client "stableId"))
                     (title . ,(text-of client "title"))
                     (class . ,(let ((class (text-of client "class")))
                                 (if (string-null? class) (text-of client "initialClass") class)))
                     (workspace . ,(if (string-prefix? "special:" workspace)
                                       (substring workspace 8)
                                       workspace))
                     (size . ,(field client "size"))
                     (history . ,(if (and (integer? history) (>= history 0))
                                     history
                                     (expt 2 31)))))))
          (cond ((vector? clients) (vector->list clients))
                ((list? clients) clients)
                (else '())))))
    (sort windows (lambda (a b) (< (assq-ref a 'history) (assq-ref b 'history))))))

(define (window-commands kind address)
  (and (address? address)
       (let ((target (string-append "address:" address)))
         (list (case kind
                 ((focus) (list (string-append "hl.dsp.focus({ window = \"" target "\" })")
                                (string-append "focuswindow " target)))
                 ((kill) (list (string-append "hl.dsp.window.kill({ window = \"" target "\" })")
                               (string-append "killwindow " target))))))))

;;; Previews

(define-record-type <previews>
  (%make-previews worker images settled pending serial failed selected selected-at other-at
                  cursor retried-at)
  previews?
  (worker worker)                       ; the name of the one asked
  (images images set-images!)
  (settled settled set-settled!)
  (pending previews-pending set-pending!)
  (serial serial set-serial!)
  ;; Keys whose last capture failed; a hidden window stalls the worker.
  (failed failed set-failed!)
  (selected streamed set-streamed!)
  (selected-at selected-at set-selected-at!)
  (other-at other-at set-other-at!)
  (cursor cursor set-cursor!)
  (retried-at retried-at set-retried-at!))

(define* (make-previews #:optional (worker "previews"))
  (%make-previews worker '() '() #f 0 '() #f #f #f 0 #f))
(define (previews-pending? previews) (and (previews-pending previews) #t))

(define* (previews-worker-spec #:optional (name "previews"))
  (panel-worker name "hearth-capture" #("--previews")))

;; The PNG bytes each of COUNT previews may take so the scene stays within the
;; renderer's message limit, should the worker have to answer inline.
(define (preview-budget count)
  (min 50000 (max 4096 (quotient 300000 (max 1 count)))))

(define (bounded list limit) (if (> (length list) limit) (take list limit) list))

;; #f while a request is outstanding or there is nothing to ask for.
(define* (previews-request! previews send! #:key (windows '()) (outputs '())
                            (width 300) (height 170) max-bytes)
  (let ((windows (bounded (remove string-null? windows) 32))
        (outputs (bounded outputs 8)))
    (and (not (previews-pending previews))
         (pair? (append windows outputs))
         (let ((id (format #f "preview-~a" (+ 1 (serial previews)))))
           (set-serial! previews (+ 1 (serial previews)))
           (set-pending! previews id)
           (catch #t
             (lambda ()
               (send! (worker previews)
                      `((type . "capture") (request_id . ,id)
                        (windows . ,(list->vector windows))
                        (outputs . ,(list->vector outputs))
                        (width . ,width) (height . ,height)
                        (max_bytes . ,(or max-bytes
                                          (preview-budget (+ (length windows) (length outputs)))))
                        (assets . #t)))
               #t)
             (lambda _ (set-pending! previews #f) #f))))))

(define selected-ms 100)
(define other-ms 500)
(define failed-ms 1000)
(define retry-ms 3000)

(define (due? at now interval) (or (not at) (>= (- now at) interval)))

;; The live schedule: the SELECTED window at about ten frames a second, and one
;; of OTHERS at a time, in turn, at a much slower rate.
(define* (previews-stream! previews send! now #:key selected (others '()) width height max-bytes)
  (unless (previews-pending previews)
    (when (due? (retried-at previews) now retry-ms)
      (set-retried-at! previews now)
      (set-failed! previews '()))
    (let* ((failed? (lambda (id) (member (cons "window" id) (failed previews))))
           (first (and selected
                       (or (not (equal? selected (streamed previews)))
                           (due? (selected-at previews) now
                                 (if (failed? selected) failed-ms selected-ms)))
                       selected))
           (candidates (remove (lambda (id) (or (equal? id selected) (failed? id))) others))
           (second (and (pair? candidates)
                        (due? (other-at previews) now other-ms)
                        (list-ref candidates (modulo (cursor previews) (length candidates)))))
           (ids (filter identity (list first second))))
      (when (previews-request! previews send! #:windows ids #:width width #:height height
                               #:max-bytes max-bytes)
        (when first
          (set-streamed! previews first)
          (set-selected-at! previews now))
        (when second
          (set-cursor! previews (+ 1 (cursor previews)))
          (set-other-at! previews now))))))

;; The host's own notices carry symbol keys, worker replies string keys.
(define (message-type message)
  (or (field message "type") (and (pair? message) (assq-ref message 'type))))

;; #t when what is drawn changed.
(define (previews-message! previews message)
  (let ((type (message-type message)))
    (cond
     ((equal? type "unavailable")
      (set-pending! previews #f)
      ;; The worker's files go with it, and the renderer rejects a missing one.
      (let ((kept (remove (lambda (entry) (assq 'asset (cdr entry))) (images previews))))
        (and (not (= (length kept) (length (images previews))))
             (begin (set-images! previews kept) #t))))
     ((not (equal? (field message "request_id") (previews-pending previews))) #f)
     ((equal? type "done") (set-pending! previews #f) #t)
     ((equal? type "preview")
      (let ((key (cons (field message "kind") (field message "id")))
            (asset (field message "asset"))
            (png (field message "png"))
            (width (field message "width"))
            (height (field message "height")))
        (unless (member key (settled previews))
          (set-settled! previews (cons key (settled previews))))
        (set-failed! previews (if (field message "error")
                                  (lset-adjoin equal? (failed previews) key)
                                  (delete key (failed previews))))
        (and (or (string? asset) (string? png)) (exact-integer? width) (exact-integer? height)
             (let ((image `((width . ,width) (height . ,height)
                            ,(if (string? asset) (cons 'asset asset) (cons 'png png)))))
               (and (not (equal? image (assoc-ref (images previews) key)))
                    (begin
                      (set-images! previews
                                   (acons key image (alist-delete key (images previews))))
                      #t))))))
     (else #f))))

;; A preview as an image node names it: an asset takes its size from the file.
(define (preview-source image)
  (let ((asset (assq 'asset image)))
    (if asset (list asset) image)))

(define (previews-image previews kind id)
  (assoc-ref (images previews) (cons kind id)))

;; #t once every source in KEYS, (KIND . ID) pairs, has been answered.
(define (previews-settled? previews keys)
  (every (lambda (key) (member key (settled previews))) keys))

;;; Application icons

(define-record-type <app-icons>
  (%make-app-icons images jobs lookup)
  app-icons?
  (images icon-images set-icon-images!)
  (jobs icon-jobs set-icon-jobs!)
  (lookup icon-lookup))

(define (spawn-icon-lookup class)
  (let ((job (start-job (string-append (panel-bin-directory) "/hearth-desktop")
                        (list "hearth-desktop" "--class-icon" class))))
    (lambda ()
      (match (poll-job job)
        (#f #f)
        (() 'none)
        ((text)
         (let ((icon (field (false-if-exception (json-string->scm text)) "icon")))
           (if (pair? icon)
               (map (lambda (name) (cons (string->symbol name) (field icon name)))
                    '("width" "height" "rgba"))
               'none)))))))

;; LOOKUP takes a window class and returns a poll thunk answering #f while it
;; runs, then an image or 'none.
(define* (make-app-icons #:optional (lookup spawn-icon-lookup))
  (%make-app-icons '() '() lookup))

(define (app-icons-tick! icons classes)
  (for-each
   (lambda (class)
     (unless (or (string-null? class)
                 (assoc class (icon-images icons))
                 (assoc class (icon-jobs icons))
                 (>= (length (icon-jobs icons)) 4))
       (catch #t
         (lambda ()
           (set-icon-jobs! icons (acons class ((icon-lookup icons) class) (icon-jobs icons))))
         (lambda _ (set-icon-images! icons (acons class 'none (icon-images icons)))))))
   classes)
  (let ((finished (filter-map (match-lambda
                                ((class . poll)
                                 (let ((image (poll))) (and image (cons class image)))))
                              (icon-jobs icons))))
    (and (pair? finished)
         (begin
           (set-icon-images! icons (append finished (icon-images icons)))
           (set-icon-jobs! icons (remove (lambda (job) (assoc (car job) finished))
                                         (icon-jobs icons)))
           #t))))

(define (app-icon icons class)
  (let ((image (assoc-ref (icon-images icons) class)))
    (and (pair? image) image)))

;;; Drawing

(define (with-alpha color alpha)
  (vector (vector-ref color 0) (vector-ref color 1) (vector-ref color 2)
          (* alpha (vector-ref color 3))))

;; A Material Symbols glyph, or FALLBACK when the icon font lacks NAME.
(define* (glyph-node key name fallback #:key (size 18) (color (theme-color 'text)) bounds)
  (let ((glyph (false-if-exception (icon-text name))))
    `((key . ,key) (kind . "text") (order . 2)
      (text . ,(or glyph fallback))
      (font_size . ,(if glyph size (min size 13)))
      ,@(if glyph `((font_family . ,(icon-family #f))) '())
      (color . ,color) (overflow . "clip")
      ,@(if bounds `((bounds . ,bounds)) '((layout . ()))))))

;; A laid-out button that is not a renderer button, so Return stays with the
;; panel while Tab moves focus across it.
(define* (plain-button key label style #:key (color (theme-color 'text)) (size 13))
  (cons `((key . ,key) (kind . "group") (order . 3) (input . #t)
          (transitions . ((offset . 80)))
          (states . ((hover . ((offset . #(0 -1)))) (pressed . ((offset . #(0 1))))))
          (layout . ((direction . "row") (align . "center") (justify . "center")
                     (padding . #(8 16 8 16)) (shrink . 0))))
        (map (lambda (node) (acons 'parent key node))
             (append
              (layout-fill (string-append key "-bg") (theme-color style))
              (layout-text (string-append key "-text") label #:size size #:color color)))))

(define (fit-size width height max-width max-height)
  (let ((scale (min 1 (/ max-width (max 1 width)) (/ max-height (max 1 height)))))
    (cons (max 1 (round (* width scale))) (max 1 (round (* height scale))))))

;; The preview area of a card WIDTH by HEIGHT.
(define (card-preview-box width height) (cons (- width 16) (- height 46)))

;; A fixed-size card: frame when selected, preview (or the icon alone), and a
;; footer of icon, title and detail.  Unselected cards are drawn inset and dim.
(define* (preview-card key width height #:key selected? image icon glyph title detail)
  (let* ((inset (if selected? 0 6))
         (alpha (if selected? 1.0 0.75))
         (w (- width (* 2 inset)))
         (h (- height (* 2 inset)))
         (shot-w (- w 16))
         (shot-h (- h 46))
         (foreground (with-alpha (theme-color 'text) alpha))
         (child (lambda (node) (acons 'parent key node)))
         (part (lambda (suffix) (string-append key suffix)))
         (white (vector 1.0 1.0 1.0 alpha)))
    (cons
     `((key . ,key) (kind . "group") (input . #t)
       (layout . ((width . ,width) (height . ,height) (shrink . 0))))
     (map
      child
      (append
       (list `((key . ,(part "-bg")) (kind . "rect") (order . 0)
               (bounds . ,(vector inset inset w h))
               (color . ,(theme-color (if selected? 'primary-soft 'surface-raised))))
             `((key . ,(part "-shot")) (kind . "rect") (order . 1)
               (bounds . ,(vector (+ inset 8) (+ inset 8) shot-w shot-h))
               (color . ,(theme-color 'background))))
       (if selected?
           (map (lambda (node)
                  (let ((path-bounds (assq-ref node 'bounds)))
                    (acons 'bounds (vector inset inset (vector-ref path-bounds 2)
                                           (vector-ref path-bounds 3))
                           (alist-delete 'bounds node))))
                (woodland-frame-nodes (part "-frame") 0 0 w h))
           '())
       (cond
        (image
         (let ((size (fit-size (assq-ref image 'width) (assq-ref image 'height) shot-w shot-h)))
           (list `((key . ,(part "-preview")) (kind . "image") (order . 2)
                   (image . ,(preview-source image))
                   (color . ,white)
                   (bounds . ,(vector (+ inset 8 (quotient (- shot-w (car size)) 2))
                                      (+ inset 8 (quotient (- shot-h (cdr size)) 2))
                                      (car size) (cdr size)))))))
        (icon
         (let ((side (quotient (* 2 (min shot-w shot-h)) 5)))
           (list `((key . ,(part "-placeholder")) (kind . "image") (order . 2) (image . ,icon)
                   (color . ,white)
                   (bounds . ,(vector (+ inset 8 (quotient (- shot-w side) 2))
                                      (+ inset 8 (quotient (- shot-h side) 2))
                                      side side))))))
        (else '()))
       (if icon
           (list `((key . ,(part "-icon")) (kind . "image") (order . 3) (image . ,icon)
                   (color . ,white)
                   (bounds . ,(vector (+ inset 8) (+ inset (- h 30)) 22 22))))
           '())
       (if (and glyph (not icon))
           (list (glyph-node (part "-glyph") glyph "▭"
                             #:color foreground
                             #:bounds (vector (+ inset 26) (+ inset (- h 28)) 18 18)))
           '())
       ;; Clear of the frame's corner rivets.
       (let* ((left (+ inset (cond (icon 36) (glyph 48) (else 26))))
              (detail-width (if (and detail (not (string-null? detail))) (quotient w 4) 0))
              (title-width (max 1 (- (+ inset w -8) left detail-width 8))))
         (cons*
          `((key . ,(part "-title")) (kind . "text") (order . 3) (text . ,title)
            (font_size . 13) (color . ,foreground) (overflow . "ellipsis")
            (bounds . ,(vector left (+ inset (- h 27)) title-width 18)))
          (if (> detail-width 0)
              (list `((key . ,(part "-detail")) (kind . "text") (order . 3) (text . ,detail)
                      (font_size . 11) (color . ,(with-alpha (theme-color 'text-muted) alpha))
                      (overflow . "ellipsis")
                      (bounds . ,(vector (+ inset (- w 8 detail-width)) (+ inset (- h 25))
                                         detail-width 16))))
              '()))))))))

;;; Grid and keyboard

(define (grid-columns count) (max 1 (min 4 count)))

(define (grid-rows items columns)
  (if (<= (length items) columns)
      (if (null? items) '() (list items))
      (cons (take items columns) (grid-rows (drop items columns) columns))))

;; The scroll offset that keeps a row of HEIGHT at TOP inside VIEW pixels.
(define (reveal-offset offset top height view)
  (cond ((< top offset) top)
        ((> (+ top height) (+ offset view)) (max 0 (- (+ top height) view)))
        (else offset)))

;; The renderer consumes Tab and only reports where focus went; +1 or -1 when
;; KEY neighbours PREVIOUS in ORDER, the scene's input nodes in paint order.
(define (tab-step previous key order)
  (let ((from (list-index (lambda (k) (equal? k previous)) order))
        (to (list-index (lambda (k) (equal? k key)) order))
        (count (length order)))
    (cond ((not (and from to)) 0)
          ((= to (modulo (+ from 1) count)) 1)
          ((= to (modulo (- from 1) count)) -1)
          (else 0))))

;;; The switcher

(define card-gap 12)

(define-record-type <switcher>
  (%make-switcher windows selected filter focus viewport previews icons offset
                  scrolls dispatch send closed? mailbox)
  switcher?
  (windows windows set-windows!)
  (selected switcher-selected set-selected!)
  (filter switcher-filter set-filter!)
  (focus focus set-focus!)
  (viewport viewport set-viewport!)
  (previews previews)
  (icons icons)
  (offset offset set-offset!)
  (scrolls scrolls set-scrolls!)
  (dispatch dispatch)
  (send send-proc set-send!)
  (closed? switcher-closed? set-closed!)
  (mailbox mailbox))

;;; A second press of the keybind cannot reach the panel through its host, which
;;; would dismiss it, so the keybind leaves "next", "prev" or "activate" in
;;; MAILBOX/request while MAILBOX/open names a live process.

(define (runtime-mailbox)
  (let ((runtime (getenv "XDG_RUNTIME_DIR")))
    (and runtime (not (string-null? runtime))
         (string-append runtime "/hearth-switcher"))))

(define (delete-if-present path)
  (when (file-exists? path) (delete-file path)))

(define (mailbox-open! directory)
  (false-if-exception
   (begin
     (unless (file-exists? directory) (mkdir directory #o700))
     (delete-if-present (string-append directory "/request"))
     (call-with-output-file (string-append directory "/open")
       (lambda (port) (display (getpid) port))))))

(define (mailbox-take! directory)
  (let ((path (string-append directory "/request")))
    (or (false-if-exception
         (and (file-exists? path)
              (let ((text (call-with-input-file path
                            (lambda (port) (get-string-n port 256)))))
                ;; Empty while the writer is between creating and filling it.
                (and (string? text)
                     (begin (delete-file path)
                            (string-tokenize text))))))
        '())))

(define backdrop-key "switcher-backdrop")

(define* (make-switcher clients #:key (dispatch hypr-dispatch!) lookup mailbox)
  (let ((windows (window-list clients)))
    (%make-switcher windows
                    ;; The first entry is the window already focused.
                    (if (> (length windows) 1) 1 0)
                    "" backdrop-key '(1280 . 720) (make-previews)
                    (if lookup (make-app-icons lookup) (make-app-icons))
                    0 0 dispatch #f #f mailbox)))

(define (close! model)
  (when (mailbox model)
    (false-if-exception (delete-if-present (string-append (mailbox model) "/open"))))
  (set-closed! model #t))

(define (switcher-shown model)
  (let ((needle (string-downcase (switcher-filter model))))
    (if (string-null? needle)
        (windows model)
        (filter (lambda (window)
                  (string-contains (string-downcase (string-append (assq-ref window 'title) " "
                                                                   (assq-ref window 'class)))
                                   needle))
                (windows model)))))

(define (card-key index) (string-append "switcher-card-" (number->string index)))

(define (geometry model)
  (let* ((count (length (switcher-shown model)))
         (columns (grid-columns count))
         (width (car (viewport model)))
         (cell (max 120 (min 300 (quotient (- width 96 (* (- columns 1) card-gap)) columns))))
         (height (quotient (* cell 2) 3))
         (view (max height (- (cdr (viewport model)) 180))))
    (values columns cell height view)))

(define (reveal! model)
  (call-with-values (lambda () (geometry model))
    (lambda (columns _cell height view)
      (let* ((row (quotient (switcher-selected model) columns))
             (next (reveal-offset (offset model) (* row (+ height card-gap)) height view)))
        (unless (= next (offset model))
          (set-offset! model next)
          (set-scrolls! model (+ 1 (scrolls model))))))))

(define (select! model index)
  (set-selected! model index)
  (reveal! model)
  #t)

(define (step! model delta)
  (let ((count (length (switcher-shown model))))
    (and (> count 0)
         (select! model (modulo (+ (switcher-selected model) delta) count)))))

(define (current model)
  (let ((shown (switcher-shown model)))
    (and (< (switcher-selected model) (length shown))
         (list-ref shown (switcher-selected model)))))

(define (activate-current! model)
  (let ((window (current model)))
    (when window
      (panel-after-release!
       (lambda () ((dispatch model) (window-commands 'focus (assq-ref window 'address))))))
    (close! model)
    #t))

(define (close-current! model)
  (let ((window (current model)))
    (and window
         (begin
           ((dispatch model) (window-commands 'kill (assq-ref window 'address)))
           (set-windows! model (delete window (windows model) eq?))
           (let ((count (length (switcher-shown model))))
             (when (>= (switcher-selected model) count)
               (set-selected! model (max 0 (- count 1)))))
           (when (null? (windows model)) (close! model))
           #t))))

(define (refilter! model filter)
  (set-filter! model filter)
  (select! model 0))

(define (switcher-activate! model key)
  (cond
   ((equal? key backdrop-key) (close! model) #t)
   ((and (string? key) (string-prefix? "switcher-card-" key))
    (let ((index (string->number (substring key (string-length "switcher-card-")))))
      (and (exact-integer? index) (< -1 index (length (switcher-shown model)))
           (begin (set-selected! model index) (activate-current! model)))))
   (else #f)))

(define (modifier? message name)
  (let ((modifiers (field message "modifiers")))
    (and modifiers (member name (if (vector? modifiers) (vector->list modifiers) modifiers)) #t)))

(define (focus-order model)
  (cons backdrop-key (map card-key (iota (length (switcher-shown model))))))

(define (switcher-input! model message)
  (let ((event (field message "event")))
    (cond
     ((equal? event "text")
      (let ((text (field message "text")))
        (and (string? text) (not (string-null? text))
             (< (string-length (switcher-filter model)) 64)
             (refilter! model (string-append (switcher-filter model) text)))))
     ((equal? event "focus")
      (let* ((key (field message "key"))
             (delta (tab-step (focus model) key (focus-order model))))
        (set-focus! model key)
        (and (not (zero? delta)) (step! model delta))))
     ((equal? event "keypress")
      (let ((name (field message "name")))
        (call-with-values (lambda () (geometry model))
          (lambda (columns . _)
            (cond
             ((equal? name "Escape") (close! model) #t)
             ((equal? name "Return") (activate-current! model))
             ((equal? name "Left") (step! model -1))
             ((equal? name "Right") (step! model 1))
             ((equal? name "Up") (step! model (- columns)))
             ((equal? name "Down") (step! model columns))
             ((equal? name "BackSpace")
              (let ((filter (switcher-filter model)))
                (and (not (string-null? filter)) (refilter! model (string-drop-right filter 1)))))
             ((and (member name '("w" "W")) (modifier? message "ctrl")) (close-current! model))
             (else #f))))))
     (else #f))))

(define (switcher-start! model send!)
  (set-send! model send!)
  (when (mailbox model) (mailbox-open! (mailbox model)))
  (call-with-values (lambda () (geometry model))
    (lambda (_columns cell height _view)
      (let ((box (card-preview-box cell height)))
        (previews-request! (previews model) send!
                           #:windows (map (lambda (w) (assq-ref w 'id))
                                          (bounded (windows model) 24))
                           #:width (max 16 (car box)) #:height (max 16 (cdr box))
                           #:max-bytes (preview-budget (length (windows model))))))))

(define (switcher-message! model message)
  (previews-message! (previews model) message))

;; The ids of the cards in rows the grid currently shows.
(define (visible-ids model columns height view)
  (filter-map (lambda (window index)
                (let ((top (* (quotient index columns) (+ height card-gap))))
                  (and (> (+ top height) (offset model))
                       (< top (+ (offset model) view))
                       (assq-ref window 'id))))
              (switcher-shown model)
              (iota (length (switcher-shown model)))))

(define (stream! model now)
  (when (and (send-proc model) (not (switcher-closed? model)))
    (call-with-values (lambda () (geometry model))
      (lambda (columns cell height view)
        (let ((box (card-preview-box cell height))
              (window (current model)))
          (previews-stream! (previews model) (send-proc model) now
                            #:selected (and window (assq-ref window 'id))
                            #:others (visible-ids model columns height view)
                            #:width (max 16 (car box)) #:height (max 16 (cdr box))
                            #:max-bytes (preview-budget (length (windows model)))))))))

(define (obey! model command)
  (and (not (switcher-closed? model))
       (cond
        ((equal? command "next") (step! model 1))
        ((equal? command "prev") (step! model -1))
        ((equal? command "activate") (activate-current! model))
        (else #f))))

(define (switcher-tick! model now)
  (let ((obeyed (and (mailbox model)
                     (fold (lambda (command changed?) (or (obey! model command) changed?))
                           #f (mailbox-take! (mailbox model))))))
    (stream! model now)
    (or (app-icons-tick! (icons model) (delete-duplicates (map (lambda (w) (assq-ref w 'class))
                                                              (windows model))))
        obeyed)))

(define (switcher-viewport! model width height)
  (set-viewport! model (cons (inexact->exact (round width)) (inexact->exact (round height)))))

(define (switcher-nodes model)
  (let ((shown (switcher-shown model))
        (width (car (viewport model)))
        (height (cdr (viewport model))))
    (call-with-values (lambda () (geometry model))
      (lambda (columns cell cell-height view)
        (let* ((count (length shown))
               (grid-width (+ (* columns cell) (* (- columns 1) card-gap)))
               (header
                (if (string-null? (switcher-filter model))
                    (format #f "~a window~a — type to filter, Ctrl+W closes"
                            count (if (= count 1) "" "s"))
                    (format #f "~a — ~a of ~a" (switcher-filter model)
                            (if (zero? count) 0 (+ 1 (switcher-selected model))) count)))
               (cards
                (map (lambda (window index)
                       (preview-card
                        (card-key index) cell cell-height
                        #:selected? (= index (switcher-selected model))
                        #:image (previews-image (previews model) "window" (assq-ref window 'id))
                        #:icon (app-icon (icons model) (assq-ref window 'class))
                        #:title (assq-ref window 'title)
                        #:detail (assq-ref window 'workspace)))
                     shown (iota count)))
               (rows (map (lambda (row index)
                            (apply layout-row (format #f "switcher-row-~a" index)
                                   `((justify . "center") (gap . ,card-gap) (shrink . 0))
                                   row))
                          (grid-rows cards columns)
                          (iota (length (grid-rows cards columns)))))
               (panel
                (layout-column "switcher-panel"
                               `((width . ,(+ grid-width 32)) (padding . 16) (gap . 16)
                                 (anchor . ((point . ,(vector (quotient width 2)
                                                              (quotient height 2)))
                                            (align . #(0.5 0.5))
                                            (within . ,(vector 0 0 width height)))))
                  (layout-text "switcher-header" header #:color (theme-color 'text-muted))
                  (with-scroll
                   (apply layout-scroll "switcher-grid"
                          `((gap . ,card-gap) (max_height . ,view))
                          rows)
                   "offset" (scrolls model) #:pixels (offset model)))))
          (list->vector
           (append
            (list `((key . ,backdrop-key) (kind . "rect") (input . #t) (autofocus . #t)
                    (bounds . ,(vector 0 0 width height))
                    (color . ,(with-alpha (theme-color 'background) 0.62))))
            (list (acons 'order 1 (car panel)))
            (map (lambda (node) (acons 'parent "switcher-panel" node))
                 (burl-frame "switcher-panel" 0 0))
            (cdr panel))))))))

;;; Panel hooks for (hearth panel-host)

(export make-panel panel-nodes panel-data panel-message! panel-activate! panel-worker-specs
        panel-input! panel-input-stale? panel-start! panel-tick! panel-closed? panel-viewport!)
(define (make-panel _name)
  (make-switcher (hypr-json "clients") #:mailbox (runtime-mailbox)))
(define (panel-nodes model) (switcher-nodes model))
(define (panel-data _model) '((sensitive . #t) (surface . "switcher")))
(define (panel-worker-specs _model) (list (previews-worker-spec)))
(define (panel-start! model send!) (switcher-start! model send!))
(define (panel-message! model _worker message _send!) (switcher-message! model message))
(define (panel-activate! model key _send!) (switcher-activate! model key))
(define (panel-input! model message _channel _epoch _applied _sequence _send!)
  (switcher-input! model message))
(define (panel-input-stale? _model message)
  ;; A click must survive the preview patches still in flight.
  (and (member (field message "event") '("text" "keypress" "focus" "activate")) #t))
(define (panel-tick! model now) (switcher-tick! model now))
(define (panel-closed? model) (switcher-closed? model))
(define (panel-viewport! model width height) (switcher-viewport! model width height))
