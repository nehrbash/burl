(define-module (burl panels wallpaper)
  #:declarative? #f
  #:use-module (burl panel-kit)
  #:use-module (burl panel-view)
  #:use-module ((burl settings store) #:select (clear-video-wallpaper!))
  #:use-module (hearth components)
  #:use-module ((hearth ui) #:select (ui-field))
  #:use-module (hearth view)
  #:use-module (ice-9 match)
  #:use-module (srfi srfi-1)
  #:use-module (srfi srfi-9)
  #:export (make-wallpaper-ui wallpaper-ui-update! wallpaper-ui-activate! wallpaper-ui-input!
            wallpaper-ui-nodes wallpaper-ui-status wallpaper-ui-current))

(define page-size 9)
(define max-entries 48)

(define (field value key) (and (list? value) (ui-field value key)))

(define-record-type <wallpaper-ui>
  (%make-wallpaper-ui entries count current status page pending drawing)
  wallpaper-ui?
  (entries entries set-entries!)
  (count entry-count set-count!)
  (current wallpaper-ui-current set-current!)
  (status wallpaper-ui-status set-status!)
  (page current-page set-page!)
  (pending pending set-pending!)
  (drawing drawing))

(define (make-wallpaper-ui)
  (%make-wallpaper-ui (make-vector max-entries #f) #f #f "Loading wallpapers…" 0 #f (make-panel-view)))

(define (pages model)
  (max 1 (quotient (+ (or (entry-count model) 0) (- page-size 1)) page-size)))

(define (valid-thumb? thumb)
  (and (list? thumb) (number? (field thumb "width")) (number? (field thumb "height"))
       (string? (field thumb "png"))))

(define (wallpaper-ui-update! model message)
  (let ((type (field message "type")))
    (cond
      ((equal? type "entry")
       (let ((index (field message "index")) (path (field message "path")))
         (and (exact-integer? index) (<= 0 index) (< index max-entries) (string? path)
              (begin
                (vector-set! (entries model) index
                             (list path
                                   (let ((name (field message "name"))) (if (string? name) name path))
                                   (let ((thumb (field message "thumb"))) (and (valid-thumb? thumb) thumb))))
                #t))))
      ((equal? type "listing")
       (let ((count (field message "count")) (current (field message "current"))
             (status (field message "status")))
         (set-count! model (if (exact-integer? count) (min count max-entries) 0))
         (set-current! model (and (string? current) current))
         (set-pending! model #f)
         (set-status! model
                      (cond ((equal? status "ready")
                             (if (field message "truncated")
                                 (format #f "First ~a wallpapers" max-entries)
                                 "Choose a wallpaper"))
                            ((equal? status "applied") "Wallpaper changed")
                            ((string? status) status)
                            (else "")))
         (set-page! model (min (current-page model) (- (pages model) 1)))
         #t))
      ((equal? type "unavailable")
       (set-pending! model #f)
       (set-status! model "Wallpaper service unavailable")
       #t)
      (else #f))))

(define (turn! model by)
  (let ((page (+ (current-page model) by)))
    (and (< -1 page (pages model))
         (begin (set-page! model page) #t))))

(define (perform model send)
  (lambda (action _message)
    (match action
      ('previous (turn! model -1))
      ('next (turn! model 1))
      (('pick index)
       (and (not (pending model)) (entry-count model) (< index (entry-count model))
            (vector-ref (entries model) index)
            (begin
              (send `((type . "set") (index . ,index)))
              (set-pending! model #t)
              (set-status! model (format #f "Applying ~a…" (cadr (vector-ref (entries model) index))))
              #t))))))

(define (wallpaper-ui-activate! model key send)
  (panel-view-event! (drawing model) key (perform model send)))

(define (wallpaper-ui-input! model message send)
  (or (panel-view-event! (drawing model) message (perform model send))
      (and (equal? (field message "event") "keypress")
           (let ((name (field message "name")))
             (cond ((member name '("Left" "Page_Up")) (turn! model -1))
                   ((member name '("Right" "Page_Down")) (turn! model 1))
                   (else #f))))))

(define (card model index)
  (match (vector-ref (entries model) index)
    ((path name thumb)
     (let ((current? (equal? path (wallpaper-ui-current model))))
       (column #:width 216 #:gap 12 #:pad 12 #:radius 14
               #:fill (if current? 'primary-soft 'surface-raised)
         (if thumb
             (image thumb #:width 192 #:height 108)
             (column #:height 108 #:justify "center" #:align "center"
               (text "No preview" #:tone 'text-muted)))
         ;; The current one keeps its look while another applies; `perform' refuses it.
         (pill name (and (or current? (not (pending model))) (list 'pick index))
               #:tone (if current? 'primary 'surface)))))))

(define (wallpaper-ui-nodes model)
  (let* ((page (current-page model))
         (shown (filter (lambda (index) (and (entry-count model) (< index (entry-count model))
                                             (vector-ref (entries model) index)))
                        (iota page-size (* page page-size)))))
    (panel-view-nodes! (drawing model) "wallpaper-panel"
      (panel-body 728 #:gap 12
        (text "Wallpaper" #:size 'extra-large)
        (text (wallpaper-ui-status model) #:size 'larger #:tone 'text-muted)
        (row #:wrap #t #:gap 16
          (each (index shown #:key index) (card model index)))
        (pager page (pages model) 'previous 'next)))))

;;; Panel hooks for (hearth panel-host)

(export make-panel panel-nodes panel-data panel-message! panel-activate! panel-worker-specs panel-input!)
(define (make-panel _name) (make-wallpaper-ui))
(define (panel-nodes model) (wallpaper-ui-nodes model))
(define (panel-data model) '((surface . "wallpaper")))
(define (panel-worker-specs _model) (list (panel-worker "wallpaper" "hearth-wallpaper" #("serve"))))
(define (panel-message! model worker message _send!)
  (unless (equal? worker "wallpaper") (error "Unknown wallpaper worker" worker))
  (when (equal? "applied" (field message "status")) (clear-video-wallpaper!))
  (wallpaper-ui-update! model message))
(define (panel-activate! model key send!) (wallpaper-ui-activate! model key (panel-send-to send! "wallpaper")))
(define (panel-input! model message channel _epoch _applied _sequence send!)
  (and (equal? channel "desktop") (wallpaper-ui-input! model message (panel-send-to send! "wallpaper"))))
