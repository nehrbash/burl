(define-module (burl panels workspace)
  #:declarative? #f
  #:use-module (burl panel-kit)
  #:use-module (burl hypr-ipc)
  #:use-module (burl job)
  #:use-module (hearth controls)
  #:use-module (hearth theme)
  #:use-module (json)
  #:use-module (ice-9 match)
  #:use-module (srfi srfi-1)
  #:use-module (srfi srfi-9)
  #:use-module (srfi srfi-13)
  #:export (workspace-windows make-workspace-ui workspace-nodes workspace-data
            workspace-activate! workspace-input! workspace-tick! workspace-closed?))

(define max-windows 8)

(define (field value key)
  (and (pair? value) (let ((entry (assoc key value))) (and entry (cdr entry)))))

(define (history client)
  (let ((id (field client "focusHistoryID")))
    (if (integer? id) id (expt 2 31))))

;; CLIENTS is the parsed `j/clients` vector.  Outside special workspaces the most
;; recently focused window is left out: it is the one already on screen.
(define (workspace-windows clients name)
  (let* ((here (filter (lambda (client)
                         (and (equal? (field (field client "workspace") "name") name)
                              (string? (field client "address"))))
                       (cond ((vector? clients) (vector->list clients))
                             ((list? clients) clients)
                             (else '()))))
         (current (and (pair? here)
                       (not (string-prefix? "special:" name))
                       (reduce (lambda (client best)
                                 (if (< (history client) (history best)) client best))
                               #f here)))
         (others (if current (delete current here eq?) here)))
    (if (> (length others) max-windows) (take others max-windows) others)))

(define (text-of client key)
  (let ((value (field client key))) (if (string? value) value "")))

(define (window-class client)
  (let ((class (text-of client "class")))
    (if (string-null? class) (text-of client "initialClass") class)))

(define (window-label client)
  (let ((title (text-of client "title")) (class (window-class client)))
    (cond ((not (string-null? title)) title)
          ((not (string-null? class)) class)
          (else "Window"))))

;; Starts `hearth-desktop --class-icon` and returns a thunk that never blocks:
;; #f while it runs, then the image or 'none.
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

(define-record-type <workspace-ui>
  (%make-workspace-ui name windows icons jobs lookup dispatch closed?)
  workspace-ui?
  (name workspace-name)
  (windows windows)
  (icons icons set-icons!)
  (jobs jobs set-jobs!)
  (lookup lookup)
  (dispatch dispatch)
  (closed? workspace-closed? set-closed!))

;; LOOKUP takes a window class and returns a poll thunk, see spawn-icon-lookup.
(define* (make-workspace-ui name clients #:key (lookup spawn-icon-lookup)
                            (dispatch hypr-dispatch!))
  (%make-workspace-ui name (workspace-windows clients name) '() #f lookup dispatch #f))

(define (start-lookups! model)
  (set-jobs!
   model
   (filter-map
    (lambda (class)
      (catch #t
        (lambda () (cons class ((lookup model) class)))
        (lambda _
          (set-icons! model (acons class 'none (icons model)))
          #f)))
    (delete-duplicates (remove string-null? (map window-class (windows model)))))))

;; #t when an icon arrived.
(define (workspace-tick! model)
  (unless (jobs model) (start-lookups! model))
  (let ((finished (filter-map (match-lambda
                                ((class . poll)
                                 (let ((image (poll))) (and image (cons class image)))))
                              (jobs model))))
    (and (pair? finished)
         (begin
           (set-icons! model (append finished (icons model)))
           (set-jobs! model (remove (lambda (job) (assoc (car job) finished)) (jobs model)))
           #t))))

(define (valid-address? address)
  (and (string? address)
       (< 2 (string-length address) 24)
       (string-prefix? "0x" address)
       (string-every char-set:hex-digit address 2)))

(define (focus-commands address)
  (list (list (string-append "hl.dsp.focus({ window = \"address:" address "\" })")
              (string-append "focuswindow address:" address))))

(define (workspace-activate! model key)
  (let* ((prefix "workspace-window-")
         (index (and (string? key) (string-prefix? prefix key)
                     (string->number (substring key (string-length prefix))))))
    (and (exact-integer? index) (< -1 index (length (windows model)))
         (let ((address (field (list-ref (windows model) index) "address")))
           (and (valid-address? address)
                (begin
                  ((dispatch model) (focus-commands address))
                  (set-closed! model #t)
                  #t))))))

(define (workspace-input! model message)
  (let ((event (field message "event")))
    (cond
     ((equal? event "activate") (workspace-activate! model (field message "key")))
     ((and (equal? event "keypress") (equal? (field message "name") "Escape"))
      (set-closed! model #t)
      #t)
     (else #f))))

(define (workspace-data model)
  `((surface . "workspace") (workspace . ,(workspace-name model))))

(define medallion-size 56)
(define icon-size 34)

(define (absolute-fill)
  '((position . "absolute") (left . 0) (top . 0) (right . 0) (bottom . 0)))

(define (seal key file order opacity states)
  (list `((key . ,key) (kind . "image") (order . ,order)
          (image . ((asset . ,(string-append "woodland/" file))))
          (color . #(1.0 1.0 1.0 ,opacity))
          ,@states
          (layout . ,(absolute-fill)))))

(define (medallion model key client)
  (let* ((class (window-class client))
         (image (assoc-ref (icons model) class)))
    (layout-column (string-append key "-medallion")
                   `((width . ,medallion-size) (height . ,medallion-size)
                     (align . "center") (justify . "center"))
      (seal (string-append key "-seal") "special-seal-idle.png" 0 1.0 '())
      (seal (string-append key "-glow") "special-seal-active.png" 1 0.0
            '((states . ((focus . ((color . #(1.0 1.0 1.0 1.0))))))))
      (if (pair? image)
          (layout-image (string-append key "-icon") image
                        #:style `((width . ,icon-size) (height . ,icon-size) (self . "center")))
          (layout-text (string-append key "-letter")
                       (string-upcase (string-take (if (string-null? class)
                                                       (window-label client)
                                                       class)
                                                   1))
                       #:size (theme-font-size 'extra-large) #:order 2)))))

(define (window-slot model index client width)
  (let* ((key (string-append "workspace-window-" (number->string index)))
         (button
          (cons
           `((key . ,key) (kind . "group") (input . #t) (input_role . "button")
             (transitions . ((offset . 150)))
             (states . ((hover . ((offset . #(0 -3)))) (pressed . ((offset . #(0 1))))))
             (layout . ((direction . "column") (align . "center") (gap . 4) (width . ,width))))
           (map (lambda (node)
                  (if (assq 'parent node) node (acons 'parent key node)))
                (append
                 (medallion model key client)
                 (layout-column (string-append key "-plate")
                                `((width . ,(min 136 (- width 4))) (padding . #(4 8 4 8)))
                   (layout-fill (string-append key "-plate-bg") (theme-color 'surface-raised)
                                #:states `((focus . ((color . ,(theme-color 'primary-soft))))))
                   (layout-text (string-append key "-title") (window-label client)
                                #:size (theme-font-size 'small)))))))
         ;; Alternating heights stand in for limbs above and below the bough.
         (drop (if (even? index) 56 148)))
    (layout-column (string-append key "-limb") `((padding . #(,drop 0 0 0))) button)))

(define (panel-width count)
  (min 720 (max 340 (+ 140 (* count 86)))))

(define (workspace-nodes model)
  (let* ((count (length (windows model)))
         (width (panel-width count))
         (bough-height (quotient (* width 809) 1942))
         (height (max 260 (+ bough-height 20)))
         (slot (quotient (- width 40) (max 1 count))))
    (list->vector
     (cons
      `((key . "workspace-focus") (parent . "workspace-panel") (kind . "rect")
        (bounds . #(0 0 1 1)) (color . #(0 0 0 0)) (input . #t) (autofocus . #t))
      (layout-column "workspace-panel" `((width . ,width) (height . ,height) (padding . #(0 20 0 20)))
        (list `((key . "workspace-bough") (kind . "image") (order . 0)
                (image . ((asset . "woodland/bough.png")))
                (color . #(1.0 1.0 1.0 0.9))
                (layout . ((position . "absolute") (left . 0)
                           (top . ,(quotient (- height bough-height) 2))
                           (width . ,width) (height . ,bough-height)))))
        (apply layout-row "workspace-windows"
               '((justify . "around") (align . "start") (grow . 1))
               (map (lambda (index client) (window-slot model index client (min 140 slot)))
                    (iota count) (windows model))))))))

;;; Panel hooks for (hearth panel-host)

(export make-panel panel-nodes panel-data panel-activate! panel-input! panel-input-stale? panel-tick!
        panel-closed?)
(define (make-panel _name)
  (make-workspace-ui (or (getenv "HEARTH_WORKSPACE") "") (hypr-json "clients")))
(define (panel-nodes model) (workspace-nodes model))
(define (panel-data model) (workspace-data model))
(define (panel-activate! model key _send!) (workspace-activate! model key))
(define (panel-input! model message _channel _epoch _applied _sequence _send!)
  (workspace-input! model message))
(define (panel-tick! model _now) (workspace-tick! model))
;; The window list never changes while open, so a click made during a redraw
;; still names the right window.
(define (panel-input-stale? _model message)
  (equal? (field message "event") "activate"))
(define (panel-closed? model) (workspace-closed? model))
