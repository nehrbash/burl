(define-module (burl panels disks)
  #:declarative? #f
  #:use-module (burl panel-kit)
  #:use-module (burl system-worker)
  #:use-module (hearth ui)
  #:use-module (hearth controls)
  #:use-module (hearth theme)
  #:use-module (srfi srfi-1)
  #:use-module (srfi srfi-9)
  #:export (make-disks-ui disks-ui-update! disks-ui-activate! disks-ui-nodes))

(define (field value key) (and (list? value) (ui-field value key)))
(define (text-field value key)
  (let ((text (field value key))) (if (string? text) text "")))

(define max-disks 16)

;; PENDING and ERRORS are keyed by device; a pending value is its request id.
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

(define (disks-ui-update! model message)
  (let ((type (field message "type")))
    (cond
      ((equal? type "result")
       (let* ((id (field message "request_id"))
              (entry (find (lambda (entry) (equal? (cdr entry) id)) (pending model))))
         (and entry
              (begin
                (set-pending! model (delete entry (pending model)))
                (unless (equal? (field message "status") "applied")
                  (let ((text (field message "error")))
                    (set-errors! model (acons (car entry)
                                              (if (string? text) text "Unmount failed")
                                              (errors model)))))
                #t))))
      ((equal? type "unavailable")
       (set-disks! model '())
       (set-pending! model '())
       (set-status! model "Removable media service unavailable")
       #t)
      (else
       (let ((raw (field (field message "state") "disks")))
         (and (vector? raw)
              (let* ((all (vector->list raw))
                     (found (take all (min max-disks (length all))))
                     (present? (let ((devices (map device found)))
                                 (lambda (entry) (and (member (car entry) devices) #t))))
                     (text (summary (length found))))
                (and (not (and (equal? found (disks model)) (equal? text (status model))))
                     (begin
                       (set-disks! model found)
                       (set-status! model text)
                       (set-pending! model (filter present? (pending model)))
                       (set-errors! model (filter present? (errors model)))
                       #t)))))))))

(define (disks-ui-activate! model key send)
  (let ((disk (find (lambda (disk) (equal? key (string-append "disks-unmount-" (device disk))))
                    (disks model))))
    (and disk
         (not (assoc (device disk) (pending model)))
         (let ((id (string-append "disks-" (number->string (+ 1 (sequence model))))))
           (send (system-action-line id `((action . "unmount") (device . ,(device disk)))))
           (set-sequence! model (+ 1 (sequence model)))
           (set-pending! model (acons (device disk) id (pending model)))
           (set-errors! model (alist-delete (device disk) (errors model)))
           #t))))

;; Binary units, as lsblk prints them.
(define (size-text bytes)
  (let loop ((value (if (number? bytes) bytes 0)) (units '("B" "K" "M" "G" "T" "P")))
    (if (and (>= value 1024) (pair? (cdr units)))
        (loop (/ value 1024) (cdr units))
        (let ((tenths (inexact->exact (round (* value 10)))))
          (if (zero? (remainder tenths 10))
              (format #f "~a ~a" (quotient tenths 10) (car units))
              (format #f "~a.~a ~a" (quotient tenths 10) (remainder tenths 10) (car units)))))))

(define (disks-ui-nodes model)
  (let* ((muted (theme-color 'text-muted))
         (card
          (lambda (disk)
            (let* ((id (device disk))
                   (key (lambda (part) (string-append "disks-" part "-" id)))
                   (busy? (and (assoc id (pending model)) #t))
                   (failure (assoc-ref (errors model) id)))
              (layout-row (key "card") '((align . "center") (gap . 12) (padding . #(8 12 8 12)))
                (layout-fill (key "card-bg") (theme-color 'surface-raised))
                (layout-column (key "text") '((grow . 1) (gap . 2))
                  (layout-text (key "label") (text-field disk "label")
                               #:size (theme-font-size 'larger))
                  (layout-text (key "detail")
                               (string-append (size-text (field disk "size")) " · "
                                              (text-field disk "mount"))
                               #:color muted)
                  (and failure
                       (layout-text (key "error") failure #:overflow "wrap"
                                    #:color (theme-color 'danger))))
                (layout-button (key "unmount") (if busy? "Unmounting…" "Unmount")
                               (not busy?) 'surface))))))
    (list->vector
     (cons
      `((key . "disks-focus") (parent . "disks-panel") (kind . "rect")
        (bounds . #(0 0 1 1)) (color . ,(theme-color 'surface)) (input . #t) (autofocus . #t))
      (layout-column "disks-panel" '((width . 420) (padding . 20) (gap . 12))
        (layout-text "disks-title" "Removable media" #:size (theme-font-size 'extra-large))
        (layout-text "disks-status" (status model) #:color muted)
        (apply layout-column "disks-list" '((gap . 8)) (map card (disks model))))))))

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
