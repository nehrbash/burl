(define-module (burl panels share)
  #:declarative? #f
  #:use-module (burl panel-kit)
  #:use-module (burl hypr-ipc)
  #:use-module (burl frame)
  #:use-module (burl panels switcher)
  #:use-module (hearth ui)
  #:use-module (hearth controls)
  #:use-module (hearth theme)
  #:use-module (srfi srfi-1)
  #:use-module (srfi srfi-9)
  #:use-module (srfi srfi-13)
  #:export (parse-window-list parse-screen-list make-share-ui share-ui-windows
            share-ui-screens share-reply share-selected share-remember? share-closed?
            share-activate! share-input! share-nodes share-data share-write-reply!
            share-start! share-tick! share-message! share-viewport!))

(define max-windows 32)
(define max-screens 8)

(define (field value key)
  (and (list? value) (ui-field value key)))

(define (split-on text separator)
  (let loop ((start 0) (parts '()))
    (let ((index (string-contains text separator start)))
      (if index
          (loop (+ index (string-length separator)) (cons (substring text start index) parts))
          (reverse (cons (substring text start) parts))))))

(define (digits? text)
  (and (> (string-length text) 0) (string-every char-numeric? text)))

(define (window-address text)
  (and (digits? text)
       (let ((number (string->number text)))
         (and (> number 0) (string-append "0x" (number->string number 16))))))

;; XDPH_WINDOW_SHARING_LIST: "<handle>[HC>]<class>[HT>]<title>[HE>]<address>[HA>]"
;; per window; the handle is what XDPH expects back.  The result is
;; (HANDLE CLASS TITLE ADDRESS-OR-#f) per window.
(define (parse-window-list text)
  (filter-map
    (lambda (entry)
      (let* ((class-at (string-contains entry "[HC>]"))
             (title-at (and class-at (string-contains entry "[HT>]" class-at)))
             (end-at (and title-at (or (string-contains entry "[HE>]" title-at)
                                       (string-length entry)))))
        (and end-at
             (let ((handle (substring entry 0 class-at)))
               (and (digits? handle)
                    (list handle
                          (substring entry (+ class-at 5) title-at)
                          (substring entry (+ title-at 5) end-at)
                          (window-address
                           (substring entry (min (string-length entry) (+ end-at 5))))))))))
    (if (string? text) (split-on text "[HA>]") '())))

(define (screen-name? name)
  (and (> (string-length name) 0)
       (string-every (lambda (c) (or (char-alphabetic? c) (char-numeric? c)
                                     (memv c '(#\- #\_ #\.)))) name)))

(define (parse-screen-list text)
  (if (string? text) (filter screen-name? (split-on text "\n")) '()))

;; WINDOWS from the portal, joined with the compositor's CLIENTS by address,
;; most recently focused first.
(define (share-windows windows clients)
  (let ((known (window-list clients)))
    (stable-sort
     (map (lambda (window)
            (let* ((address (cadddr window))
                   (client (and address
                                (find (lambda (k) (equal? (assq-ref k 'address) address)) known)))
                   (title (caddr window)))
              `((handle . ,(car window))
                (class . ,(cadr window))
                (title . ,(if (string-null? title) (cadr window) title))
                (id . ,(if client (assq-ref client 'id) ""))
                (workspace . ,(if client (assq-ref client 'workspace) ""))
                (history . ,(if client (assq-ref client 'history) (expt 2 32))))))
          (if (> (length windows) max-windows) (take windows max-windows) windows))
     (lambda (a b) (< (assq-ref a 'history) (assq-ref b 'history))))))

(define (monitor-named monitors name)
  (find (lambda (m) (equal? (assoc-ref m "name") name)) (or monitors '())))

(define (screen-detail monitors name)
  (let* ((monitor (monitor-named monitors name))
         (size (and monitor (monitor-logical-size monitor))))
    (if size (format #f "~a×~a" (car size) (cdr size)) "")))

(define-record-type <share-ui>
  (%make-share-ui windows screens selected remember focus reply previews icons viewport
                  offset scrolls send waiting)
  share-ui?
  (windows share-ui-windows)
  (screens share-ui-screens)
  (selected share-selected set-selected!)
  (remember share-remember? set-remember!)
  (focus focus set-focus!)
  (reply share-reply set-reply!)
  (previews previews)
  (icons icons)
  (viewport viewport set-viewport!)
  (offset offset set-offset!)
  (scrolls scrolls set-scrolls!)
  (send send-proc set-send!)
  ;; The time the scene may show without screen previews, or #f once shown.
  (waiting waiting set-waiting!))

(define backdrop-key "share-backdrop")

(define* (make-share-ui windows screens #:key (clients #()) (monitors '()) remember? lookup)
  (let* ((screens (if (> (length screens) max-screens) (take screens max-screens) screens))
         (focused (list-index (lambda (name)
                                (eq? #t (assoc-ref (or (monitor-named monitors name) '())
                                                   "focused")))
                              screens)))
    (%make-share-ui (share-windows windows clients)
                    (map (lambda (name) (cons name (screen-detail monitors name))) screens)
                    (or focused 0) (and remember? #t) backdrop-key #f (make-previews)
                    (if lookup (make-app-icons lookup) (make-app-icons))
                    '(1280 . 720) 0 0 #f #f)))

(define (share-closed? model) (and (share-reply model) #t))

(define (screen-count model) (length (share-ui-screens model)))
(define (entry-count model) (+ (screen-count model) (length (share-ui-windows model))))
(define (columns model) (grid-columns (length (share-ui-windows model))))

(define (entry-target model index)
  (let ((screens (screen-count model)))
    (cond ((< index 0) #f)
          ((< index screens)
           (string-append "screen:" (car (list-ref (share-ui-screens model) index))))
          ((< index (entry-count model))
           (string-append "window:" (assq-ref (list-ref (share-ui-windows model) (- index screens))
                                              'handle)))
          (else #f))))

(define (choose! model target)
  (and target (not (share-reply model)) (begin (set-reply! model target) #t)))

(define (indexed key prefix)
  (and (string? key) (string-prefix? prefix key)
       (let ((index (string->number (substring key (string-length prefix)))))
         (and (exact-integer? index) (>= index 0) index))))

(define (share-activate! model key)
  (let ((screen (indexed key "share-screen-"))
        (window (indexed key "share-window-")))
    (cond
      ((share-reply model) #f)
      ((equal? key "share-region") (choose! model "region"))
      ((member key (list "share-cancel" backdrop-key)) (choose! model ""))
      ((equal? key "share-token") (set-remember! model (not (share-remember? model))) #t)
      ((equal? key "share-confirm") (choose! model (entry-target model (share-selected model))))
      ((and screen (< screen (screen-count model))) (choose! model (entry-target model screen)))
      ((and window (< window (length (share-ui-windows model))))
       (choose! model (entry-target model (+ (screen-count model) window))))
      (else #f))))

(define (geometry model)
  (let* ((columns (columns model))
         (width (car (viewport model)))
         (cell (max 120 (min 300 (quotient (- width 96 (* (- columns 1) card-gap)) columns))))
         (height (quotient (* cell 2) 3))
         (view (max height (quotient (* 9 (cdr (viewport model))) 20))))
    (values columns cell height view)))

(define card-gap 12)

(define (reveal! model)
  (let ((index (- (share-selected model) (screen-count model))))
    (when (>= index 0)
      (call-with-values (lambda () (geometry model))
        (lambda (columns _cell height view)
          (let ((next (reveal-offset (offset model)
                                     (* (quotient index columns) (+ height card-gap))
                                     height view)))
            (unless (= next (offset model))
              (set-offset! model next)
              (set-scrolls! model (+ 1 (scrolls model))))))))))

(define (select! model index)
  (and (not (= index (share-selected model)))
       (begin (set-selected! model index)
              (reveal! model)
              #t)))

(define (step! model delta)
  (let ((count (entry-count model)))
    (and (> count 0) (select! model (modulo (+ (share-selected model) delta) count)))))

;; The screens are one row above the window grid.
(define (vertical! model down?)
  (let ((index (share-selected model))
        (screens (screen-count model))
        (count (entry-count model))
        (columns (columns model)))
    (cond
     (down?
      (cond ((and (< index screens) (> count screens))
             (select! model (+ screens (min index (- columns 1) (- count screens 1)))))
            ((and (>= index screens) (< (+ index columns) count))
             (select! model (+ index columns)))
            (else #f)))
     ((>= index screens)
      (let ((in-grid (- index screens)))
        (select! model (if (< in-grid columns)
                           (max 0 (min in-grid (- screens 1)))
                           (- index columns)))))
     (else #f))))

(define (card-key model index)
  (let ((screens (screen-count model)))
    (if (< index screens)
        (format #f "share-screen-~a" index)
        (format #f "share-window-~a" (- index screens)))))

(define footer-keys '("share-token" "share-region" "share-cancel" "share-confirm"))

(define (focus-order model)
  (append (list backdrop-key)
          (map (lambda (i) (card-key model i)) (iota (entry-count model)))
          footer-keys))

(define (key-index model key)
  (let ((screen (indexed key "share-screen-"))
        (window (indexed key "share-window-")))
    (cond ((and screen (< screen (screen-count model))) screen)
          ((and window (< window (length (share-ui-windows model))))
           (+ (screen-count model) window))
          (else #f))))

(define (share-input! model message)
  (let ((event (field message "event")))
    (cond
      ((share-reply model) #f)
      ((equal? event "activate") (share-activate! model (field message "key")))
      ((equal? event "hover_enter")
       (let ((index (key-index model (field message "key"))))
         (and index (select! model index))))
      ((equal? event "focus")
       (let* ((key (field message "key"))
              (delta (tab-step (focus model) key (focus-order model))))
         (set-focus! model key)
         (and (not (zero? delta)) (step! model delta))))
      ((equal? event "text")
       (let ((text (field message "text")))
         (cond ((member text '("r" "R")) (share-activate! model "share-region"))
               ((member text '("t" "T")) (share-activate! model "share-token"))
               (else #f))))
      ((equal? event "keypress")
       (let ((name (field message "name")))
         (cond ((equal? name "Escape") (share-activate! model "share-cancel"))
               ((equal? name "Return") (share-activate! model "share-confirm"))
               ((equal? name "Left") (step! model -1))
               ((equal? name "Right") (step! model 1))
               ((equal? name "Tab") (step! model (if (modifier? message "shift") -1 1)))
               ((equal? name "Up") (vertical! model #f))
               ((equal? name "Down") (vertical! model #t))
               (else #f))))
      (else #f))))

(define (share-write-reply! model path)
  (when (and (share-reply model) (string? path) (> (string-length path) 0))
    (call-with-output-file path
      (lambda (port)
        (display (share-reply model) port)
        (unless (string-null? (share-reply model))
          (format port "\n~a" (if (share-remember? model) "remember" "forget")))))))

(define (share-data _model)
  '((sensitive . #t) (surface . "share")))

;;; Previews

(define (screen-sources model)
  (map car (share-ui-screens model)))

(define wait-ms 600)

;; The first frames are taken before the picker covers the screens.
(define (share-start! model send! now)
  (set-send! model send!)
  (when (pair? (share-ui-screens model))
    (set-waiting! model (+ now wait-ms)))
  (call-with-values (lambda () (geometry model))
    (lambda (_columns cell height _view)
      (let ((box (card-preview-box cell height)))
        (previews-request! (previews model) send!
                           #:outputs (screen-sources model)
                           #:windows (map (lambda (w) (assq-ref w 'id)) (share-ui-windows model))
                           #:width (max 16 (car box)) #:height (max 16 (cdr box))
                           #:max-bytes (preview-budget (entry-count model)))))))

(define (share-message! model message)
  (previews-message! (previews model) message))

(define (selected-window model)
  (let ((index (- (share-selected model) (screen-count model))))
    (and (>= index 0) (< index (length (share-ui-windows model)))
         (list-ref (share-ui-windows model) index))))

;; A screen stream would show the picker inside itself, so only windows live.
(define (stream! model now)
  (when (and (send-proc model) (not (share-closed? model)))
    (call-with-values (lambda () (geometry model))
      (lambda (columns cell height view)
        (let ((box (card-preview-box cell height))
              (window (selected-window model)))
          (previews-stream!
           (previews model) (send-proc model) now
           #:selected (and window (assq-ref window 'id))
           #:others (filter-map
                     (lambda (window index)
                       (let ((top (* (quotient index columns) (+ height card-gap))))
                         (and (> (+ top height) (offset model))
                              (< top (+ (offset model) view))
                              (assq-ref window 'id))))
                     (share-ui-windows model)
                     (iota (length (share-ui-windows model))))
           #:width (max 16 (car box)) #:height (max 16 (cdr box))
           #:max-bytes (preview-budget (entry-count model))))))))

(define (share-tick! model now)
  (let ((shown (and (waiting model)
                    (or (>= now (waiting model))
                        (previews-settled? (previews model)
                                           (map (lambda (name) (cons "output" name))
                                                (screen-sources model))))
                    (begin (set-waiting! model #f) #t)))
        (icons? (app-icons-tick!
                 (icons model)
                 (delete-duplicates (map (lambda (w) (assq-ref w 'class))
                                         (share-ui-windows model))))))
    (unless (waiting model) (stream! model now))
    (or shown icons?)))

(define (share-viewport! model width height)
  (set-viewport! model (cons (inexact->exact (round width)) (inexact->exact (round height)))))

;;; Scene

(define (switch-nodes on?)
  (let ((key "share-token"))
    (cons `((key . ,key) (kind . "group") (input . #t)
            (layout . ((direction . "row") (align . "center") (gap . 10) (shrink . 0))))
          (map (lambda (node) (if (assq 'parent node) node (acons 'parent key node)))
               (append
                (list `((key . "share-token-track") (kind . "group")
                        (layout . ((width . 40) (height . 22))))
                      `((key . "share-token-rail") (parent . "share-token-track") (kind . "rect")
                        (bounds . #(0 0 40 22))
                        (color . ,(theme-color (if on? 'primary 'bark))))
                      `((key . "share-token-knob") (parent . "share-token-track") (kind . "rect")
                        (order . 1) (bounds . #(3 3 16 16)) (transitions . ((offset . 150)))
                        (offset . ,(vector (if on? 18 0) 0))
                        (color . ,(theme-color (if on? 'on-primary 'text)))))
                (layout-text "share-token-label" "Let this app share again without asking (T)"
                             #:color (theme-color 'text-muted) #:size 12))))))

(define (entry-card model index cell height)
  (let* ((screens (screen-count model))
         (key (card-key model index))
         (selected? (= index (share-selected model))))
    (if (< index screens)
        (let ((screen (list-ref (share-ui-screens model) index)))
          (preview-card key cell height #:selected? selected?
                        #:image (previews-image (previews model) "output" (car screen))
                        #:icon #f #:glyph "desktop_windows"
                        #:title (car screen) #:detail (cdr screen)))
        (let ((window (list-ref (share-ui-windows model) (- index screens))))
          (preview-card key cell height #:selected? selected?
                        #:image (previews-image (previews model) "window" (assq-ref window 'id))
                        #:icon (app-icon (icons model) (assq-ref window 'class))
                        #:title (assq-ref window 'title)
                        #:detail (assq-ref window 'workspace))))))

(define (heading key text)
  (layout-text key text #:color (theme-color 'text-muted) #:size (theme-font-size 'large)))

(define (share-nodes model)
  (let* ((width (car (viewport model)))
         (height (cdr (viewport model)))
         (backdrop `((key . ,backdrop-key) (kind . "rect") (input . #t) (autofocus . #t)
                     ;; Until the cards are drawn there is nothing for Tab to move to.
                     ,@(if (waiting model) '((capture_keys . #("Tab"))) '())
                     (bounds . ,(vector 0 0 width height))
                     (color . ,(with-alpha (theme-color 'background)
                                           (if (waiting model) 0.0 0.62))))))
    (if (waiting model)
        (vector backdrop)
        (call-with-values (lambda () (geometry model))
          (lambda (columns cell cell-height view)
            (let* ((screens (screen-count model))
                   (windows (length (share-ui-windows model)))
                   (grid-width (+ (* columns cell) (* (- columns 1) card-gap)))
                   (screens-width (max 0 (- (* screens (+ cell card-gap)) card-gap)))
                   (inner (min (- width 64) (max grid-width screens-width 720)))
                   (indices (map (lambda (i) (+ screens i)) (iota windows)))
                   (rows (grid-rows indices columns))
                   (panel
                    (layout-column "share-panel"
                                   `((width . ,(+ inner 32)) (padding . 16) (gap . 12)
                                     (anchor . ((point . ,(vector (quotient width 2)
                                                                  (quotient height 2)))
                                                (align . #(0.5 0.5))
                                                (within . ,(vector 0 0 width height)))))
                      (layout-text "share-title" "Share your screen"
                                   #:size (theme-font-size 'extra-large))
                      (heading "share-screens-heading" "Screens")
                      (apply layout-row "share-screens"
                             `((gap . ,card-gap) (justify . "center") (wrap . #t))
                             (map (lambda (i) (entry-card model i cell cell-height))
                                  (iota screens)))
                      (and (> windows 0) (heading "share-windows-heading" "Windows"))
                      (and (> windows 0)
                           (with-scroll
                            (apply layout-scroll "share-windows"
                                   `((gap . ,card-gap) (max_height . ,view))
                                   (map (lambda (row index)
                                          (apply layout-row (format #f "share-row-~a" index)
                                                 `((justify . "center") (gap . ,card-gap)
                                                   (shrink . 0))
                                                 (map (lambda (i)
                                                        (entry-card model i cell cell-height))
                                                      row)))
                                        rows (iota (length rows))))
                            "offset" (scrolls model) #:pixels (offset model)))
                      (layout-row "share-footer" '((gap . 12) (align . "center") (justify . "end")
                                                   (wrap . #t))
                        (switch-nodes (share-remember? model))
                        (plain-button "share-region" "Region… (R)" 'surface-raised)
                        (plain-button "share-cancel" "Cancel" 'surface)
                        (plain-button "share-confirm" "Share" 'primary
                                      #:color (theme-color 'on-primary))))))
              (list->vector
               (append
                (list backdrop (acons 'order 1 (car panel)))
                (map (lambda (node) (acons 'parent "share-panel" node))
                     (burl-frame "share-panel" 0 0))
                (cdr panel)))))))))

;;; Panel hooks for (hearth panel-host)

(export make-panel panel-nodes panel-data panel-message! panel-activate! panel-worker-specs
        panel-input! panel-input-stale? panel-start! panel-tick! panel-closed? panel-viewport!)
;; Pickers pass the reply file in HEARTH_SHARE_REPLY. It starts empty, which reads as a
;; cancel, and its presence tells the picker the panel opened.
(define share-reply-paths (make-weak-key-hash-table))
(define (make-panel _name)
  (let* ((monitors (hypr-monitors))
         (model (make-share-ui (parse-window-list (getenv "XDPH_WINDOW_SHARING_LIST"))
                               (parse-screen-list (getenv "HEARTH_SHARE_SCREENS"))
                               #:clients (or (hypr-json "clients") #())
                               #:monitors monitors
                               #:remember? (equal? (getenv "HEARTH_SHARE_TOKEN") "1")))
         (reply-path (getenv "HEARTH_SHARE_REPLY")))
    (when (and reply-path (> (string-length reply-path) 0))
      (hashq-set! share-reply-paths model reply-path)
      (call-with-output-file reply-path (lambda (_port) #t)))
    model))
(define (chosen! model changed?)
  (let ((reply-path (hashq-ref share-reply-paths model)))
    (when (and changed? reply-path) (share-write-reply! model reply-path))
    changed?))
(define (panel-nodes model) (share-nodes model))
(define (panel-data model) (share-data model))
(define (panel-worker-specs _model) (list (previews-worker-spec)))
(define (panel-start! model send!) (share-start! model send! (panel-monotonic-ms)))
(define (panel-message! model _worker message _send!) (share-message! model message))
(define (panel-activate! model key _send!) (chosen! model (share-activate! model key)))
(define (panel-input! model message channel _epoch _applied _sequence _send!)
  (and (equal? channel "desktop") (chosen! model (share-input! model message))))
(define (panel-input-stale? _model message)
  (and (member (field message "event") '("text" "keypress" "focus" "hover_enter" "activate")) #t))
(define (panel-tick! model now) (share-tick! model now))
(define (panel-closed? model) (share-closed? model))
(define (panel-viewport! model width height) (share-viewport! model width height))
