(define-module (burl panels windowinfo)
  #:declarative? #f
  #:use-module (burl panel-kit)
  #:use-module (burl panel-view)
  #:use-module (burl hypr-ipc)
  #:use-module (burl panels switcher)
  #:use-module (burl panels windowinfo-view)
  #:use-module (hearth view)
  #:use-module (ice-9 match)
  #:use-module (srfi srfi-1)
  #:use-module (srfi srfi-9)
  #:export (make-windowinfo windowinfo-nodes windowinfo-activate! windowinfo-tick!
            windowinfo-message! windowinfo-start! windowinfo-viewport! details-lines))

(define (field value key)
  (and (pair? value) (let ((entry (assoc key value))) (and entry (cdr entry)))))

(define details-width 500)
(define height-multiplier 7/10)

(define-record-type <windowinfo>
  (%make-windowinfo address client monitor active-workspace viewport previews
                    query dispatch send queried drawing)
  windowinfo?
  (address address)
  (client client set-client!)
  (monitor monitor set-monitor!)
  (active-workspace active-workspace set-active-workspace!)
  (viewport viewport set-viewport!)
  (previews previews)
  (query query)
  (dispatch dispatch)
  (send send-proc set-send!)
  (queried queried set-queried!)
  (drawing drawing))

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
         (model (%make-windowinfo address #f #f 1 '(1920 . 1080) (make-previews)
                                  query dispatch #f 0 (make-panel-view))))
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

(define (text-of model key)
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
     (list "page_header" 'accent (string-append "Initial title: " (text-of model "initialTitle")))
     (list "category" 'text (string-append "Initial class: " (text-of model "initialClass")))
     (list "account_tree" 'primary (string-append "Process id: " (text-of model "pid")))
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

(define (commands model action)
  (let ((target (and (client model) (string-append "address:" (address model)))))
    (and
     target
     (window-commands 'focus (address model))
     (match action
       ('float
        (list (list (string-append "hl.dsp.window.float({ window = \"" target "\" })")
                    (string-append "togglefloating " target))))
       ('pin
        (and (flag? model "floating")
             (list (list (string-append "hl.dsp.window.pin({ window = \"" target "\" })")
                         (string-append "pin " target)))))
       ('kill (window-commands 'kill (address model)))
       (('move id)
        (and (not (equal? id (field (field (client model) "workspace") "id")))
             (list (list (format #f "hl.dsp.window.move({ window = \"~a\", workspace = \"~a\", follow = true })"
                                 target id)
                         (format #f "movetoworkspace ~a,~a" id target)))))
       (_ #f)))))

(define (windowinfo-activate! model key)
  (panel-view-event! (drawing model) key
    (lambda (action _)
      (let ((commands (commands model action)))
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

(define (stream! model now)
  (call-with-values (lambda () (geometry model))
    (lambda (_panel width height)
      (when (and (send-proc model) (client model))
        (previews-stream! (previews model) (send-proc model) now
                          #:selected (identifier model)
                          #:width (max 16 (min 1024 width))
                          #:height (max 16 (min 1024 height))
                          #:max-bytes 90000)))))

(define (windowinfo-start! model send!)
  (set-send! model send!)
  (stream! model 1))

(define (windowinfo-message! model message)
  (previews-message! (previews model) message))

(define query-ms 500)

(define (windowinfo-tick! model now)
  (let ((changed? (and (>= (- now (queried model)) query-ms)
                       (begin (set-queried! model now) (refresh! model)))))
    (stream! model now)
    changed?))

(define (windowinfo-viewport! model width height)
  (set-viewport! model (cons (inexact->exact (round width)) (inexact->exact (round height)))))

;;; Scene

(define (preview-column model width height)
  (let ((shot (and (client model)
                   (previews-image (previews model) "window" (identifier model)))))
    (column #:width (+ width 32) #:gap 12 #:align "center" #:justify "between"
      (column #:width width #:height (- height 40) #:align "center" #:justify "center" #:gap 8
              #:fill 'surface-raised #:radius 14
        (cond
         (shot
          (let ((size (fit-size (assq-ref shot 'width) (assq-ref shot 'height) width (- height 40))))
            (image (preview-source shot) #:width (car size) #:height (cdr size) #:self "center")))
         ((not (client model))
          (list (icon "web_asset_off" #:size 72 #:tone 'text-muted)
                (text "No active client" #:size 'extra-large #:tone 'text-muted)
                (text "Try switching to a window" #:size 'large #:tone 'text-muted)))
         (else #f)))
      (text (if (client model)
                (format #f "~a on monitor ~a at ~a, ~a" (text-of model "title")
                        (or (field (monitor model) "name") "unknown")
                        (car (pair-of model "at")) (cdr (pair-of model "at")))
                "No active client")
            #:max-width width))))

(define (details-column model)
  (column #:gap 8 #:pad #(24 0 16 0) #:grow 1 #:fill 'surface-raised #:radius 14
    (text (if (client model) (text-of model "title") "No active client")
          #:size 'large #:overflow "wrap" #:self "center" #:max-width 468)
    (text (if (client model) (text-of model "class") "No active client")
          #:tone 'accent #:size 'large #:self "center")
    (row #:pad #(0 32 0 32)
      (row #:height 1 #:grow 1 #:fill 'primary))
    (and (client model)
         (map (match-lambda
                ((glyph tone label)
                 (row #:gap 12 #:align "center" #:pad #(0 16 0 16)
                   (icon glyph #:tone tone)
                   (text label #:grow 1 #:min-width 0))))
              (details-lines model)))))

(define (windowinfo-nodes model)
  (call-with-values (lambda () (geometry model))
    (lambda (panel-height width height)
      (panel-view-nodes! (drawing model) "winfo-panel"
        (row #:width (+ width 32 details-width 44) #:height panel-height #:pad 16 #:gap 12
          (preview-column model width height)
          (column #:width details-width #:gap 12
            (details-column model)
            (window-controls (workspace-base model)
                             (field (field (client model) "workspace") "id")
                             (->bool (client model)) (flag? model "floating")
                             (flag? model "pinned"))))))))

;;; Panel hooks for (hearth panel-host)

(export make-panel panel-nodes panel-data panel-message! panel-activate! panel-worker-specs
        panel-start! panel-tick! panel-viewport! panel-input-stale?)
;; A click must survive the preview patches still in flight.
(define (panel-input-stale? _model message) (equal? (field message "event") "activate"))
(define (make-panel _name) (make-windowinfo (getenv "HEARTH_WINDOWINFO")))
(define (panel-nodes model) (windowinfo-nodes model))
(define (panel-data _model) '((sensitive . #t) (surface . "windowinfo")))
(define (panel-worker-specs _model) (list (previews-worker-spec)))
(define (panel-start! model send!) (windowinfo-start! model send!))
(define (panel-message! model _worker message _send!) (windowinfo-message! model message))
(define (panel-activate! model key _send!) (windowinfo-activate! model key))
(define (panel-tick! model now) (windowinfo-tick! model now))
(define (panel-viewport! model width height) (windowinfo-viewport! model width height))
