(define-module (burl panels disks)
  #:declarative? #f
  #:use-module (burl icons)
  #:use-module (burl panel-kit)
  #:use-module (burl system-worker)
  #:use-module (hearth ui)
  #:use-module (hearth controls)
  #:use-module (hearth theme)
  #:use-module (ice-9 match)
  #:use-module (srfi srfi-1)
  #:use-module (srfi srfi-9)
  #:export (make-disks-ui disks-ui-update! disks-ui-activate! disks-ui-nodes))

(define (field value key) (and (list? value) (ui-field value key)))
(define (text-field value key)
  (let ((text (field value key))) (if (string? text) text "")))

(define max-disks 16)

;; PENDING holds (id action device label); ERRORS holds (device label . text).
;; Both outlive their drive's listing: a failed power-off reports after the
;; unmounted drive has already left the list.
(define-record-type <disks-ui>
  (%make-disks-ui disks status pending errors sequence)
  disks-ui?
  (disks disks set-disks!)
  (status status set-status!)
  (pending pending set-pending!)
  (errors errors set-errors!)
  (sequence sequence set-sequence!))

(define (make-disks-ui) (%make-disks-ui '() "Loading removable media…" '() '() 0))

(define (device disk) (text-field disk "device"))

(define (summary count)
  (format #f "~a drive~a mounted" count (if (= count 1) "" "s")))

(define (ejecting? model)
  (any (lambda (entry) (equal? (cadr entry) "eject")) (pending model)))

(define (disks-ui-update! model message)
  (let ((type (field message "type")))
    (cond
      ((equal? type "result")
       (let ((entry (assoc (field message "request_id") (pending model))))
         (and entry
              (begin
                (set-pending! model (delete entry (pending model)))
                (unless (equal? (field message "status") "applied")
                  (match entry
                    ((_ _ id label)
                     (let ((text (field message "error"))
                           (others (alist-delete id (errors model))))
                       (set-errors! model (cons (cons* id label
                                                       (if (string? text) text "Request failed"))
                                                (take others (min (- max-disks 1)
                                                                  (length others)))))))))
                #t))))
      ((equal? type "unavailable")
       (set-disks! model '())
       (set-pending! model '())
       (set-errors! model '())
       (set-status! model "Removable media service unavailable")
       #t)
      (else
       (let ((raw (field (field message "state") "disks")))
         (and (vector? raw)
              (let* ((all (vector->list raw))
                     (found (take all (min max-disks (length all))))
                     (text (summary (length found))))
                (and (not (and (equal? found (disks model)) (equal? text (status model))))
                     (begin
                       (set-disks! model found)
                       (set-status! model text)
                       #t)))))))))

(define (submit! model action disk send)
  (let ((id (string-append "disks-" (number->string (+ 1 (sequence model))))))
    (send (system-action-line id `((action . ,action) (device . ,(device disk)))))
    (set-sequence! model (+ 1 (sequence model)))
    (set-pending! model (cons (list id action (device disk) (text-field disk "label"))
                              (pending model)))
    ;; Failures of drives that are gone have been seen by now.
    (set-errors! model (filter (lambda (entry)
                                 (and (not (equal? (car entry) (device disk)))
                                      (listed? model (car entry))))
                               (errors model)))
    #t))

(define (listed? model id)
  (any (lambda (disk) (equal? id (device disk))) (disks model)))

;; "LABEL: error" for a failure whose drive has left the list, or #f.
(define (unlisted-failure model)
  (match (find (lambda (entry) (not (listed? model (car entry)))) (errors model))
    ((_ label . text) (format #f "~a: ~a" label text))
    (#f #f)))

(define (disks-ui-activate! model key send)
  (define (disk-for prefix)
    (find (lambda (disk) (equal? key (string-append prefix (device disk)))) (disks model)))
  (cond ((disk-for "disks-eject-")
         => (lambda (disk) (and (not (ejecting? model)) (submit! model "eject" disk send))))
        ((disk-for "disks-open-") => (lambda (disk) (submit! model "open" disk send)))
        (else #f)))

;; Binary units, as lsblk prints them.
(define (size-text bytes)
  (let loop ((value (if (number? bytes) bytes 0)) (units '("B" "K" "M" "G" "T" "P")))
    (if (and (>= value 1024) (pair? (cdr units)))
        (loop (/ value 1024) (cdr units))
        (let ((tenths (inexact->exact (round (* value 10)))))
          (if (zero? (remainder tenths 10))
              (format #f "~a~a" (quotient tenths 10) (car units))
              (format #f "~a.~a~a" (quotient tenths 10) (remainder tenths 10) (car units)))))))

;; FALLBACK is shown in the text font when the icon font lacks the glyph.
(define (glyph-text key name fallback color)
  (let ((glyph (false-if-exception (icon-text name))))
    (list `((key . ,key) (kind . "text") (order . 1) (text . ,(or glyph fallback))
            ,@(if glyph `((font_family . ,(icon-family #f))) '())
            (font_size . ,(if glyph 20 (theme-font-size 'normal))) (color . ,color)
            (layout . ((shrink . 0)))))))

(define (card model disk)
  (let* ((id (device disk))
         (key (lambda (part) (string-append "disks-" part "-" id)))
         (busy? (ejecting? model))
         (this? (any (lambda (entry) (equal? (take (cdr entry) 2) (list "eject" id)))
                     (pending model)))
         (muted (theme-color 'text-muted))
         (failed (assoc id (errors model)))
         (failure (and failed (cddr failed)))
         (fstype (text-field disk "fstype")))
    (layout-column (key "card") '((gap . 4))
      (layout-row (key "row") '((align . "center") (gap . 8))
        (cons
         `((key . ,(key "open")) (kind . "group") (input . #t) (input_role . "button")
           (layout . ((direction . "row") (align . "center") (gap . 12)
                      (padding . #(8 8 8 8)) (grow . 1))))
         (map (lambda (node)
                (if (assq 'parent node) node (acons 'parent (key "open") node)))
              (append
               (layout-fill (key "open-bg") (theme-color 'surface)
                            #:states `((focus . ((color . ,(theme-color 'primary-soft))))))
               (glyph-text (key "icon") "usb" "USB" (theme-color 'text))
               (layout-column (key "text") '((grow . 1) (gap . 0))
                 (layout-text (key "label") (text-field disk "label")
                              #:size (theme-font-size 'larger))
                 (layout-text (key "detail")
                              (string-append (if (string-null? fstype) "unknown" fstype) " · "
                                             (size-text (field disk "size")))
                              #:size (theme-font-size 'small) #:color muted)))))
        (cons
         `((key . ,(key "eject")) (kind . "group") (order . 3) (input . ,(not busy?))
           (input_role . "button") (transitions . ((offset . 80)))
           (states . ((hover . ((offset . #(0 -1)))) (pressed . ((offset . #(0 1))))))
           (layout . ((direction . "row") (align . "center") (justify . "center")
                      (padding . #(8 10 8 10)) (shrink . 0))))
         (map (lambda (node) (acons 'parent (key "eject") node))
              (append
               (layout-fill (key "eject-bg") (theme-color 'primary-soft)
                            #:states `((focus . ((color . ,(theme-color 'accent))))))
               (glyph-text (key "eject-icon") "eject" (if this? "Ejecting…" "Eject")
                           (theme-color (if busy? 'text-muted 'text)))))))
      (and failure
           (layout-text (key "error") failure #:overflow "wrap" #:color (theme-color 'danger))))))

(define (disks-ui-nodes model)
  (list->vector
   (cons
    `((key . "disks-focus") (parent . "disks-panel") (kind . "rect")
      (bounds . #(0 0 1 1)) (color . ,(theme-color 'surface)) (input . #t) (autofocus . #t))
    (layout-column "disks-panel" '((width . 300) (padding . 16) (gap . 8))
      (layout-text "disks-title" "Removable media" #:size (theme-font-size 'larger))
      (let ((failure (unlisted-failure model)))
        (layout-text "disks-status" (or failure (status model)) #:overflow "wrap"
                     #:size (theme-font-size 'small)
                     #:color (theme-color (if failure 'danger 'text-muted))))
      (apply layout-column "disks-list" '((gap . 8))
             (map (lambda (disk) (card model disk)) (disks model)))))))

;;; Panel hooks for (hearth panel-host)

(export make-panel panel-nodes panel-data panel-message! panel-activate! panel-worker-specs)
(define (make-panel _name) (make-disks-ui))
(define (panel-nodes model) (disks-ui-nodes model))
(define (panel-data model) '((surface . "disks")))
(define (panel-worker-specs _model) (list (system-worker-spec "system")))
(define (panel-message! model worker message _send!)
  (unless (equal? worker "system") (error "Unknown disks worker" worker))
  (disks-ui-update! model message))
(define (panel-activate! model key send!)
  (disks-ui-activate! model key (panel-send-to send! "system")))
