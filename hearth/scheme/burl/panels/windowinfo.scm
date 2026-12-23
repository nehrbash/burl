(define-module (burl panels windowinfo)
  #:declarative? #f
  #:use-module (burl panel-kit)
  #:use-module (burl hypr-ipc)
  #:use-module (burl panels switcher)
  #:use-module (hearth controls)
  #:use-module (hearth theme)
  #:use-module (srfi srfi-1)
  #:use-module (srfi srfi-9)
  #:use-module (srfi srfi-13)
  #:export (make-windowinfo windowinfo-nodes windowinfo-activate! windowinfo-tick!
            windowinfo-message! windowinfo-start! windowinfo-viewport! details-lines))

(define (field value key)
  (and (pair? value) (let ((entry (assoc key value))) (and entry (cdr entry)))))

(define details-width 500)
(define height-multiplier 7/10)

(define-record-type <windowinfo>
  (%make-windowinfo address client monitor active-workspace expanded viewport previews
                    query dispatch send requested queried)
  windowinfo?
  (address address)
  (client client set-client!)
  (monitor monitor set-monitor!)
  (active-workspace active-workspace set-active-workspace!)
  (expanded expanded set-expanded!)
  (viewport viewport set-viewport!)
  (previews previews)
  (query query)
  (dispatch dispatch)
  (send send-proc set-send!)
  (requested requested set-requested!)
  (queried queried set-queried!))

;; QUERY answers `j/` requests the way hypr-json does.
(define (refresh! model)
  (let* ((clients ((query model) "clients"))
         (found (and (vector? clients)
                     (find (lambda (c) (equal? (field c "address") (address model)))
                           (vector->list clients))))
         (monitors ((query model) "monitors"))
         (record (and found (vector? monitors)
                      (find (lambda (m) (equal? (field m "id") (field found "monitor")))
                            (vector->list monitors))))
         (focused (and (vector? monitors)
                       (find (lambda (m) (eq? #t (field m "focused"))) (vector->list monitors))))
         (workspace (field (field focused "activeWorkspace") "id"))
         (changed? (not (and (equal? found (client model)) (equal? record (monitor model))
                             (or (not workspace) (equal? workspace (active-workspace model)))))))
    (set-client! model found)
    (set-monitor! model record)
    (when (integer? workspace) (set-active-workspace! model workspace))
    changed?))

;; ADDRESS is the window to describe, or #f for the focused one.
(define* (make-windowinfo address #:key (query hypr-json) (dispatch hypr-dispatch!))
  (let* ((address (or address (field (query "activewindow") "address")))
         (model (%make-windowinfo address #f #f 1 #f '(1920 . 1080) (make-previews)
                                  query dispatch #f 0 0)))
    (refresh! model)
    model))

(define (identifier model)
  (let ((id (field (client model) "stableId"))) (if (string? id) id "")))

(define (pair-of model key)
  (let ((value (field (client model) key)))
    (if (and (vector? value) (= (vector-length value) 2))
        (cons (vector-ref value 0) (vector-ref value 1))
        '(-1 . -1))))

(define (flag? model key) (eq? #t (field (client model) key)))

(define (text model key)
  (let ((value (field (client model) key)))
    (cond ((string? value) value)
          ((number? value) (number->string value))
          (else "unknown"))))

;; (ICON TINT TEXT) per detail row.
(define (details-lines model)
  (let ((at (pair-of model "at"))
        (size (pair-of model "size"))
        (workspace (field (client model) "workspace"))
        (mon (monitor model))
        (fullscreen (field (client model) "fullscreen"))
        (yes (lambda (key) (if (flag? model key) "yes" "no"))))
    (list
     (list "location_on" 'primary (format #f "Address: ~a" (address model)))
     (list "location_searching" 'text (format #f "Position: ~a, ~a" (car at) (cdr at)))
     (list "resize" 'accent (format #f "Size: ~a x ~a" (car size) (cdr size)))
     (list "workspaces" 'primary (format #f "Workspace: ~a (~a)" (field workspace "name")
                                         (field workspace "id")))
     (list "desktop_windows" 'text
           (if mon
               (format #f "Monitor: ~a (~a) at ~a, ~a" (field mon "name") (field mon "id")
                       (field mon "x") (field mon "y"))
               "Monitor: unknown"))
     (list "page_header" 'accent (string-append "Initial title: " (text model "initialTitle")))
     (list "category" 'text (string-append "Initial class: " (text model "initialClass")))
     (list "account_tree" 'primary (string-append "Process id: " (text model "pid")))
     (list "picture_in_picture_center" 'primary (string-append "Floating: " (yes "floating")))
     (list "gradient" 'text (string-append "Xwayland: " (yes "xwayland")))
     (list "keep" 'primary (string-append "Pinned: " (yes "pinned")))
     (list "fullscreen" 'accent
           (string-append "Fullscreen state: "
                          (case (if (integer? fullscreen) fullscreen -1)
                            ((0) "off")
                            ((1) "maximised")
                            ((-1) "unknown")
                            (else "on")))))))

(define (workspace-base model)
  (* 10 (quotient (- (max 1 (active-workspace model)) 1) 10)))

(define (commands model key)
  (let ((target (and (client model) (string-append "address:" (address model)))))
    (and
     target
     (window-commands 'focus (address model))
     (cond
      ((equal? key "winfo-float")
       (list (list (string-append "hl.dsp.window.float({ window = \"" target "\" })")
                   (string-append "togglefloating " target))))
      ((and (equal? key "winfo-pin") (flag? model "floating"))
       (list (list (string-append "hl.dsp.window.pin({ window = \"" target "\" })")
                   (string-append "pin " target))))
      ((equal? key "winfo-kill") (window-commands 'kill (address model)))
      ((string-prefix? "winfo-ws-" key)
       (let ((id (string->number (substring key (string-length "winfo-ws-")))))
         (and (exact-integer? id) (> id 0)
              (not (equal? id (field (field (client model) "workspace") "id")))
              (list (list (format #f "hl.dsp.window.move({ window = \"~a\", workspace = \"~a\", follow = true })"
                                  target id)
                          (format #f "movetoworkspace ~a,~a" id target))))))
      (else #f)))))

(define (windowinfo-activate! model key)
  (cond
   ((equal? key "winfo-move") (set-expanded! model (not (expanded model))) #t)
   (else
    (let ((commands (and (string? key) (commands model key))))
      (and commands
           (begin ((dispatch model) commands)
                  (set-queried! model 0)
                  #t))))))

;;; Preview

(define (geometry model)
  (let* ((width (car (viewport model)))
         (height (cdr (viewport model)))
         (panel-height (inexact->exact (round (* height height-multiplier))))
         (preview-height (max 100 (- panel-height 72)))
         (size (pair-of model "size"))
         (aspect (if (and (> (car size) 0) (> (cdr size) 0))
                     (min (/ width height) (/ (car size) (cdr size)))
                     16/9))
         (preview-width (inexact->exact
                         (round (min (* preview-height aspect)
                                     (max 100 (- width details-width 120)))))))
    (values panel-height preview-width preview-height)))

(define (request! model now)
  (call-with-values (lambda () (geometry model))
    (lambda (_panel width height)
      (when (and (send-proc model) (client model)
                 (previews-request! (previews model) (send-proc model)
                                    #:windows (list (identifier model))
                                    #:width (max 16 (min 1024 width))
                                    #:height (max 16 (min 1024 height))
                                    #:max-bytes 90000))
        (set-requested! model now)))))

(define (windowinfo-start! model send!)
  (set-send! model send!)
  (request! model 1))

(define (windowinfo-message! model message)
  (previews-message! (previews model) message))

(define preview-ms 200)
(define query-ms 500)

(define (windowinfo-tick! model now)
  (let ((changed? (and (>= (- now (queried model)) query-ms)
                       (begin (set-queried! model now) (refresh! model)))))
    (when (>= (- now (requested model)) preview-ms)
      (request! model now))
    changed?))

(define (windowinfo-viewport! model width height)
  (set-viewport! model (cons (inexact->exact (round width)) (inexact->exact (round height)))))

;;; Scene

(define (icon-line key icon tint label)
  (layout-row key '((gap . 12) (align . "center") (padding . #(0 16 0 16)))
    (list (glyph-node (string-append key "-icon") icon "•" #:color (theme-color tint)))
    (layout-text (string-append key "-text") label #:style '((grow . 1) (min_width . 0)))))

(define (preview-column model width height)
  (let ((image (and (client model)
                    (previews-image (previews model) "window" (identifier model)))))
    (layout-column "winfo-preview-column"
                   `((width . ,(+ width 32)) (gap . 12) (align . "center") (justify . "between"))
      (layout-column "winfo-preview"
                     `((width . ,width) (height . ,(- height 40)) (align . "center")
                       (justify . "center") (gap . 8))
        (layout-fill "winfo-preview-bg" (theme-color 'surface-raised))
        (cond
         (image
          (let ((size (fit-size (assq-ref image 'width) (assq-ref image 'height)
                                width (- height 40))))
            (list (car (layout-image "winfo-preview-image" image
                                     #:style `((width . ,(car size)) (height . ,(cdr size))
                                               (self . "center")))))))
         ((not (client model))
          (append
           (list (glyph-node "winfo-empty-icon" "web_asset_off" "No window" #:size 72
                             #:color (theme-color 'text-muted)))
           (layout-text "winfo-empty" "No active client" #:size (theme-font-size 'extra-large)
                        #:color (theme-color 'text-muted))
           (layout-text "winfo-empty-hint" "Try switching to a window"
                        #:size (theme-font-size 'large) #:color (theme-color 'text-muted))))
         (else '())))
      (layout-text "winfo-label"
                   (if (client model)
                       (format #f "~a on monitor ~a at ~a, ~a" (text model "title")
                               (or (field (monitor model) "name") "unknown")
                               (car (pair-of model "at")) (cdr (pair-of model "at")))
                       "No active client")
                   #:style `((max_width . ,width))))))

(define (details-column model)
  (layout-column "winfo-details" '((gap . 8) (padding . #(24 0 16 0)) (grow . 1))
    (layout-fill "winfo-details-bg" (theme-color 'surface-raised))
    (layout-text "winfo-title" (if (client model) (text model "title") "No active client")
                 #:size (theme-font-size 'large) #:overflow "wrap"
                 #:style '((self . "center") (max_width . 468)))
    (layout-text "winfo-class" (if (client model) (text model "class") "No active client")
                 #:color (theme-color 'accent) #:size (theme-font-size 'large)
                 #:style '((self . "center")))
    (layout-row "winfo-rule" '((padding . #(0 32 0 32)))
      (layout-row "winfo-rule-line" '((height . 1) (grow . 1))
        (layout-fill "winfo-rule-fill" (theme-color 'primary))))
    (if (client model)
        (apply append
               (map (lambda (line index)
                      (icon-line (format #f "winfo-detail-~a" index)
                                 (car line) (cadr line) (caddr line)))
                    (details-lines model) (iota (length (details-lines model)))))
        '())))

(define (button key label style enabled?)
  (layout-button key label enabled? style #:layout '((grow . 1))))

(define (buttons-column model)
  (let ((base (workspace-base model))
        (current (field (field (client model) "workspace") "id"))
        (floating? (flag? model "floating")))
    (layout-column "winfo-buttons" '((gap . 8) (padding . 16) (shrink . 0))
      (layout-fill "winfo-buttons-bg" (theme-color 'surface-raised))
      (layout-row "winfo-move-row" '((gap . 12) (align . "center"))
        (layout-text "winfo-move-label" "Move to workspace" #:style '((grow . 1)))
        (layout-button "winfo-move" (if (expanded model) "v" ">") #t 'primary))
      (and (expanded model)
           (apply layout-column "winfo-workspaces" '((gap . 8))
                  (map (lambda (row)
                         (apply layout-row (format #f "winfo-workspace-row-~a" row) '((gap . 8))
                                (map (lambda (column)
                                       (let ((id (+ base 1 (* 5 row) column)))
                                         (button (format #f "winfo-ws-~a" id) (number->string id)
                                                 (if (equal? id current) 'surface 'primary-soft)
                                                 (and (client model) (not (equal? id current))))))
                                     (iota 5))))
                       (iota 2))))
      (layout-row "winfo-actions" '((gap . 8))
        (button "winfo-float" (if floating? "Tile" "Float") 'primary-soft (and (client model) #t))
        (and floating?
             (button "winfo-pin" (if (flag? model "pinned") "Unpin" "Pin") 'primary-soft #t))
        (button "winfo-kill" "Kill" 'danger (and (client model) #t))))))

(define (windowinfo-nodes model)
  (call-with-values (lambda () (geometry model))
    (lambda (panel-height width height)
      (list->vector
       (cons
        `((key . "winfo-focus") (parent . "winfo-panel") (kind . "rect")
          (bounds . #(0 0 1 1)) (color . #(0 0 0 0)) (input . #t) (autofocus . #t))
        (layout-row "winfo-panel"
                    `((width . ,(+ width 32 details-width 44)) (height . ,panel-height)
                      (padding . 16) (gap . 12))
          (preview-column model width height)
          (layout-column "winfo-side" `((width . ,details-width) (gap . 12))
            (details-column model)
            (buttons-column model))))))))

;;; Panel hooks for (hearth panel-host)

(export make-panel panel-nodes panel-data panel-message! panel-activate! panel-worker-specs
        panel-start! panel-tick! panel-viewport!)
(define (make-panel _name) (make-windowinfo (getenv "HEARTH_WINDOWINFO")))
(define (panel-nodes model) (windowinfo-nodes model))
(define (panel-data _model) '((sensitive . #t) (surface . "windowinfo")))
(define (panel-worker-specs _model) (list (previews-worker-spec)))
(define (panel-start! model send!) (windowinfo-start! model send!))
(define (panel-message! model _worker message _send!) (windowinfo-message! model message))
(define (panel-activate! model key _send!) (windowinfo-activate! model key))
(define (panel-tick! model now) (windowinfo-tick! model now))
(define (panel-viewport! model width height) (windowinfo-viewport! model width height))
