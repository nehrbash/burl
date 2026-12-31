(define-module (burl panels cheatsheet)
  #:declarative? #f
  #:use-module (burl panel-kit)
  #:use-module (burl panel-view)
  #:use-module (hearth view)
  #:use-module (hearth controls)
  #:use-module (hearth theme)
  #:use-module (text-editor)
  #:use-module (burl frame)
  #:use-module (ice-9 match)
  #:use-module (srfi srfi-1)
  #:use-module (srfi srfi-9)
  #:use-module (srfi srfi-13)
  #:export (make-cheatsheet-ui cheatsheet-inventory! cheatsheet-open! cheatsheet-closed?
            cheatsheet-input! cheatsheet-viewport! cheatsheet-query
            cheatsheet-selected cheatsheet-status cheatsheet-count cheatsheet-truncated?
            cheatsheet-scroll cheatsheet-nodes cheatsheet-data panel-viewport!))

(define max-bindings 1024)
(define max-key-length 128)
(define max-description-length 512)
(define max-group-length 128)
(define max-query-length 128)
(define max-total-text 262144)
(define group-height 26)
(define row-height 34)
(define group-gap 18)
(define column-gap 24)
(define panel-padding-top 18)
(define panel-padding-bottom 24)
(define panel-gap 10)
(define title-height 40)
(define search-height 40)
(define status-height 24)
(define footer-height 20)

(define (field value key)
  (and (list? value) (panel-field value key)))

(define (clean-text value)
  (string-join (string-tokenize value) " "))

(define-record-type <cheatsheet-ui>
  (%make-cheatsheet-ui bindings editor selected scroll scroll-seq width height truncated malformed?
                       status drawing closed?)
  cheatsheet-ui?
  (bindings bindings set-bindings!)
  (editor editor)
  (selected cheatsheet-selected set-selected!)
  (scroll cheatsheet-scroll %set-scroll!)
  (scroll-seq scroll-seq set-scroll-seq!)
  (width width set-width!)
  (height height set-height!)
  (truncated cheatsheet-truncated? set-truncated!)
  (malformed? malformed? set-malformed!)
  (status cheatsheet-status set-status!)
  (drawing drawing)
  (closed? cheatsheet-closed? set-closed!))

(define (make-cheatsheet-ui)
  (%make-cheatsheet-ui '() (make-text-editor) #f 0 0 1200 800 #f #f
                       "Waiting for keybind inventory" (make-panel-view) #t))

;; Rust owns the wheel offset; the model's scroll is only the offset it last asked for,
;; and a new sequence number makes Rust apply it again.
(define (set-scroll! model value)
  (unless (= value (cheatsheet-scroll model))
    (%set-scroll! model value)
    (set-scroll-seq! model (+ 1 (scroll-seq model)))))

(define (reset-scroll! model)
  (%set-scroll! model 0)
  (set-scroll-seq! model (+ 1 (scroll-seq model))))

(define (cheatsheet-query model)
  (editor-text (editor model)))

(define (cheatsheet-count model)
  (length (bindings model)))

(define (cheatsheet-data model)
  `((sensitive . #t) (surface . "cheatsheet")
    (status . ,(cheatsheet-status model))
    (count . ,(cheatsheet-count model))
    (truncated . ,(cheatsheet-truncated? model))))

(define (field-string value key limit)
  (let ((raw (field value key)))
    (and (string? raw) (<= (string-length raw) limit)
         (let ((text (clean-text raw)))
           (and (not (string-null? text)) text)))))

(define (normalize-inventory value)
  (let ((rows '()) (text-size 0) (malformed? #f) (truncated? #f))
    (define (append-row! item index)
      (let* ((key (field-string item "key" max-key-length))
             (description (field-string item "desc" max-description-length))
             (raw-group (field item "group"))
             (group (cond ((not raw-group) "Other")
                          ((and (string? raw-group) (<= (string-length raw-group) max-group-length))
                           (let ((text (clean-text raw-group))) (if (string-null? text) "Other" text)))
                          (else #f))))
        (if (and key description group)
            (let ((size (+ (string-length key) (string-length description) (string-length group))))
              (if (> (+ text-size size) max-total-text)
                  (begin (set! truncated? #t) #f)
                  (begin
                    (set! text-size (+ text-size size))
                    (set! rows
                      (cons `((id . ,(format #f "bind-~a" index))
                              (key . ,key) (desc . ,description) (group . ,group))
                            rows))
                    #t)))
            (begin (set! malformed? #t) #t))))
    (define (finish valid?)
      (values (reverse rows) truncated? malformed? valid?))
    (cond
      ((vector? value)
       (let loop ((index 0))
         (cond
           ((or (= index (vector-length value)) truncated?) (finish #t))
           ((= index max-bindings)
            (set! truncated? #t)
            (finish #t))
           ((append-row! (vector-ref value index) index) (loop (+ index 1)))
           (else (finish #t)))))
      ((list? value)
       (let loop ((rest value) (index 0))
         (cond
           ((or (null? rest) truncated?) (finish #t))
           ((= index max-bindings)
            (set! truncated? #t)
            (finish #t))
           ((append-row! (car rest) index) (loop (cdr rest) (+ index 1)))
           (else (finish #t)))))
      (else (finish #f)))))

(define (status-for rows truncated? malformed? valid?)
  (if (not valid?)
      "Keybind inventory unavailable"
      (string-append
        (if (null? rows) "No valid keybinds" (format #f "~a keybinds" (length rows)))
        (if truncated? " · inventory capped" "")
        (if malformed? " · malformed rows skipped" ""))))

(define (visible-bindings model)
  (let ((query (string-downcase (string-trim-both (cheatsheet-query model)))))
    (if (string-null? query)
        (bindings model)
        (filter (lambda (binding)
                  (string-contains
                    (string-downcase
                      (string-append (field binding "key") " " (field binding "desc")))
                    query))
                (bindings model)))))

(define (groups-for items)
  (let loop ((rest items) (groups '()))
    (if (null? rest)
        groups
        (let* ((item (car rest))
               (name (field item "group"))
               (known (assoc name groups)))
          (if known
              (begin
                (set-cdr! known (append (cdr known) (list item)))
                (loop (cdr rest) groups))
              (loop (cdr rest) (append groups (list (cons name (list item))))))))))

(define (minimum-column heights)
  (let loop ((index 1) (best 0))
    (if (= index (vector-length heights))
        best
        (loop (+ index 1) (if (< (vector-ref heights index) (vector-ref heights best)) index best)))))

(define (find-map proc items)
  (let loop ((rest items))
    (and (pair? rest) (or (proc (car rest)) (loop (cdr rest))))))

(define (group-layout model)
  (let ((heights (vector 0 0 0)) (layouts '())
        (groups (groups-for (visible-bindings model))))
    (for-each
      (lambda (group)
        (let* ((items (cdr group))
               (column (minimum-column heights))
               (top (vector-ref heights column))
               (height (+ group-height (* row-height (length items)) group-gap)))
          (set! layouts (cons `((name . ,(car group)) (items . ,items)
                                (column . ,column) (top . ,top))
                              layouts))
          (vector-set! heights column (+ top height))))
      groups)
    (values (reverse layouts) (apply max (vector->list heights)))))

(define (panel-width model) (max 320 (min 1180 (- (width model) 32))))
(define (panel-height model) (max 280 (min 900 (- (height model) 32))))

;; Height left for the list once the fixed-height header and footer rows and the gaps
;; between all five rows are taken from the panel.
(define (body-height model)
  (max 64 (- (panel-height model) panel-padding-top panel-padding-bottom
             title-height search-height status-height footer-height (* 4 panel-gap))))

(define (maximum-scroll model)
  (call-with-values (lambda () (group-layout model))
    (lambda (_layouts content-height)
      (max 0 (- content-height (body-height model))))))

(define (clamp-scroll! model)
  (set-scroll! model (max 0 (min (cheatsheet-scroll model) (maximum-scroll model)))))

(define (selected-position model)
  (let ((selected (cheatsheet-selected model)))
    (and selected
         (call-with-values (lambda () (group-layout model))
           (lambda (layouts _content-height)
             (find-map
               (lambda (layout)
                 (let* ((items (field layout "items"))
                        (index (list-index (lambda (item) (equal? selected (field item "id"))) items)))
                   (and index (+ (field layout "top") group-height (* index row-height)))))
               layouts))))))

(define (ensure-selection-visible! model)
  (let ((top (selected-position model)))
    (when top
      (let ((visible (body-height model)))
        (cond ((< top (cheatsheet-scroll model)) (set-scroll! model top))
              ((> (+ top row-height) (+ (cheatsheet-scroll model) visible))
               (set-scroll! model (- (+ top row-height) visible)))))))
  (clamp-scroll! model))

(define* (select! model binding #:key reveal?)
  (set-selected! model (and binding (field binding "id")))
  (when reveal? (ensure-selection-visible! model)))

(define* (cheatsheet-inventory! model value #:optional (source-truncated? #f))
  (call-with-values (lambda () (normalize-inventory value))
    (lambda (rows capped? malformed-rows? valid?)
      (let* ((truncated? (or capped? (eq? source-truncated? #t)))
             (status (status-for rows truncated? malformed-rows? valid?)))
        (unless (and (equal? rows (bindings model))
                     (eq? truncated? (cheatsheet-truncated? model))
                     (eq? malformed-rows? (malformed? model))
                     (equal? status (cheatsheet-status model)))
          (set-bindings! model rows)
          (set-truncated! model truncated?)
          (set-malformed! model malformed-rows?)
          (set-status! model status)
          (let ((selected (find (lambda (item) (equal? (field item "id") (cheatsheet-selected model)))
                                (visible-bindings model))))
            (unless selected
              (set-selected! model (and (pair? (visible-bindings model))
                                        (field (car (visible-bindings model)) "id")))))
          (clamp-scroll! model))
        valid?))))

(define (cheatsheet-viewport! model viewport-width viewport-height)
  (panel-viewport! model viewport-width viewport-height))
(define (panel-viewport! model viewport-width viewport-height)
  (unless (and (number? viewport-width) (number? viewport-height)
               (> viewport-width 0) (> viewport-height 0))
    (error "Invalid cheatsheet viewport" viewport-width viewport-height))
  (unless (and (= viewport-width (width model)) (= viewport-height (height model)))
    (set-width! model viewport-width)
    (set-height! model viewport-height)
    (clamp-scroll! model)
    (ensure-selection-visible! model)))

(define (cheatsheet-open! model)
  (editor-set-text! (editor model) "")
  (reset-scroll! model)
  (set-selected! model (and (pair? (bindings model)) (field (car (bindings model)) "id")))
  (set-closed! model #f))

(define (move-selection! model delta)
  (let* ((items (visible-bindings model))
         (index (list-index (lambda (item) (equal? (field item "id") (cheatsheet-selected model))) items)))
    (when (pair? items)
      (select! model (list-ref items (modulo (+ (or index 0) delta) (length items)))
               #:reveal? #t))))

(define (update-query! model)
  (let* ((items (visible-bindings model))
         (current (find (lambda (item) (equal? (field item "id") (cheatsheet-selected model))) items)))
    (unless current (set-selected! model (and (pair? items) (field (car items) "id"))))
    (reset-scroll! model)
    (ensure-selection-visible! model)))

(define (cheatsheet-input! model message)
  (let ((event (field message "event")) (name (field message "name")))
    (cond
      ((equal? event "text")
       (let ((text (field message "text")))
         (and (string? text)
              (editor-input! (editor model) text max-query-length)
              (begin (update-query! model) #t))))
      ;; Rust scrolls the list itself and forwards a wheel only when the list is already at
      ;; an end; moving the estimate then would send an offset that jumps the list back.
      ((equal? event "press") (press! model (field message "key")))
      ((equal? event "keypress")
       (cond ((equal? name "Escape") (set-closed! model #t) #t)
             ((equal? name "Down") (move-selection! model 1) #t)
             ((equal? name "Up") (move-selection! model -1) #t)
             ((equal? name "PageDown") (scroll-by! model 500) #t)
             ((equal? name "PageUp") (scroll-by! model -500) #t)
             ((editor-key! (editor model) message) (update-query! model) #t)
             ((and (equal? name "Return") (cheatsheet-selected model)) #t)
             (else #f)))
      (else #f))))

(define (press! model key)
  (and (string? key)
       (panel-view-event!
        (drawing model) key
        (lambda (action _)
          (match action
            (('select id)
             (let ((binding (find (lambda (item) (equal? id (field item "id")))
                                  (visible-bindings model))))
               (and binding (begin (select! model binding) #t)))))))))

(define (scroll-by! model delta)
  (let ((old (cheatsheet-scroll model)))
    (set-scroll! model (+ old delta))
    (clamp-scroll! model)
    (not (= old (cheatsheet-scroll model)))))

(define (display-key key)
  (string-join
    (map (lambda (part)
           (cond ((equal? part "SUPER") "Super")
                 ((equal? part "SHIFT") "Shift")
                 ((equal? part "CTRL") "Ctrl")
                 ((equal? part "ALT") "Alt")
                 (else part)))
         (string-tokenize key))
    " "))

(define (binding-row binding selected)
  (let* ((id (field binding "id"))
         (tone (if (equal? selected id) 'primary-soft 'surface-raised)))
    (row #:press (list 'select id) #:height row-height #:shrink 0 #:align "center" #:gap 8
         #:pad #(0 6 0 6) #:fill tone #:hover tone #:focus 'accent #:radius 14 #:lift 1
      (row #:min-width 56 #:max-width 126 #:shrink 0 #:justify "center" #:pad #(4 8 4 8)
           #:fill 'surface #:radius 14
        (text (display-key (field binding "key")) #:size 'small #:overflow "clip" #:focus 'background))
      (text (field binding "desc") #:grow 1 #:min-width 0 #:focus 'background))))

(define (group-view layout selected)
  (column #:shrink 0 #:pad (vector 0 0 group-gap 0)
    (text (field layout "name") #:size 'larger #:tone 'primary #:height group-height #:shrink 0)
    (each (binding (field layout "items") #:key (field binding "id"))
      (binding-row binding selected))))

(define (sheet-view model pw ph)
  (call-with-values (lambda () (group-layout model))
    (lambda (layouts _content-height)
      (let ((query (cheatsheet-query model)) (selected (cheatsheet-selected model)))
        (column #:width pw #:height ph #:gap panel-gap #:fill 'surface #:radius 14
                #:pad (vector panel-padding-top 24 panel-padding-bottom 24)
          (embed (woodland-frame-nodes "cheatsheet-frame" 0 0 pw ph) #:at #(0 0) #:width pw #:height ph)
          (row #:at #(0 0) #:width pw #:height 5 #:fill 'primary)
          (text "Keybinds" #:size 'extra-large #:height title-height #:shrink 0)
          (row #:input 'query #:autofocus #t #:height search-height #:shrink 0 #:align "center"
               #:pad #(0 12 0 12) #:fill 'surface-raised #:radius 14
            (text (if (string-null? query) "Type to filter key or description…" query)
                  #:size 'larger #:tone (if (string-null? query) 'text-muted 'text)))
          (text (if (string-null? query)
                    (cheatsheet-status model)
                    (format #f "~a matches · ~a" (length (visible-bindings model))
                            (cheatsheet-status model)))
                #:tone 'text-muted #:height status-height #:shrink 0)
          (scroll #:grow 1 #:shrink 1 #:min-height 0
            (if (null? layouts)
                (text (if (null? (bindings model))
                          "No described keybinds"
                          "No keybinds match this filter")
                      #:size 'large #:tone 'text-muted)
                (row #:gap column-gap
                  (map (lambda (index)
                         (column #:grow 1 #:basis 0 #:min-width 0
                           (map (lambda (layout) (group-view layout selected))
                                (filter (lambda (layout) (= index (field layout "column"))) layouts))))
                       (iota 3)))))
          (text "↑ ↓ select · type to filter · wheel scroll · Esc close"
                #:size 'small #:tone 'text-muted #:height footer-height #:shrink 0))))))

;; What a view cannot say: the list's scroll offset and what Ctrl+C takes from the search box.
(define (finish-node model node)
  (cond ((equal? "scroll" (assq-ref (assq-ref node 'layout) 'overflow))
         (car (with-scroll (list node) "offset" (scroll-seq model) #:pixels (cheatsheet-scroll model))))
        ((assq-ref node 'autofocus)
         (let ((selection (editor-selection (editor model))))
           (acons 'clipboard_text
                  (if selection
                      (substring (cheatsheet-query model) (car selection) (cdr selection))
                      "")
                  node)))
        (else node)))

(define (cheatsheet-nodes model)
  (let* ((vw (width model)) (vh (height model))
         (nodes (map (lambda (node) (finish-node model node))
                     (vector->list
                      (panel-view-nodes! (drawing model) "cheatsheet-panel"
                                         (sheet-view model (panel-width model) (panel-height model))
                                         #:focus? #f))))
         (root (car nodes)))
    (list->vector
     (cons* `((key . "cheatsheet-scrim") (kind . "rect") (bounds . ,(vector 0 0 vw vh))
              (color . ,(theme-color 'scrim)))
            (acons 'layout (acons 'anchor `((point . ,(vector (/ vw 2) (/ vh 2))) (align . #(0.5 0.5))
                                            (within . ,(vector 0 0 vw vh)))
                                  (assq-ref root 'layout))
                   root)
            (cdr nodes)))))

;;; Panel hooks for (hearth panel-host)

(export make-panel panel-nodes panel-data panel-message! panel-activate! panel-worker-specs panel-input!
        panel-input-stale? panel-closed? panel-start!)
(define (panel-start! _model send!)
  (send! "desktop" '((request_id . "cheatsheet-inventory") (type . "list_keybinds"))))
(define (make-panel _name)
  (let ((model (make-cheatsheet-ui)))
    (cheatsheet-open! model)
    model))
(define (panel-nodes model) (cheatsheet-nodes model))
(define (panel-data model) (cheatsheet-data model))
(define (panel-worker-specs _model) (list (panel-worker "desktop" "hearth-desktop" #())))
(define (panel-message! model worker message _send!)
  (unless (equal? worker "desktop") (error "Unknown cheatsheet worker" worker))
  (if (eq? (panel-field message "ok") #t)
      (let ((result (panel-field message "result")))
        (cheatsheet-inventory! model (panel-field result "keybinds") (panel-field result "truncated")))
      (cheatsheet-inventory! model 'null))
  #t)
(define (panel-activate! model key _send!)
  (press! model key))
(define (panel-input! model message channel _epoch _applied _sequence _send!)
  (and (equal? channel "desktop") (cheatsheet-input! model message)))
(define (panel-closed? model) (cheatsheet-closed? model))
(define (panel-input-stale? model message) (panel-view-stale? (drawing model) message))
