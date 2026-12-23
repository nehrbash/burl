(use-modules (burl tokens)) (install-tokens!)
(use-modules (burl panels notifications) (burl notification-popups) (json) (srfi srfi-1))
(notification-icon-lookup (cons (const #f) (const #f)))
(define (change object key value) (acons key value (alist-delete key object)))
(define picture
  `((width . 48) (height . 48)
    (rgba . ,(list->vector (append-map (lambda (i)
      (let ((x (modulo i 48)) (y (quotient i 48)))
        (cond ((< y 18) '(182 151 98 255))
              ((< (abs (- x 24)) (- y 12)) '(57 100 53 255))
              (else '(92 126 75 255))))) (iota 2304))))))
(define record
  `((id . 1) (revision . 1) (app_name . "Mail") (summary . "An evening in the woods")
    (body . "The trail map is ready. Meet at the old oak before sunset.")
    (actions . #(((key . "open") (label . "Open")) ((key . "reply") (label . "Reply"))))
    (urgency . 1) (resident . #f) (transient . #f) (app_icon . "") (image_path . null) (image . ,picture)
    (desktop_entry . null) (category . null) (popup . #t) (actionable . #t) (closed_reason . null)
    (created_at_ms . 1234)))
(define records
  (vector record
          (change (change (change record 'id 2) 'summary "Build finished") 'image 'null)
          (change (change (change (change record 'id 3) 'app_name "Calendar") 'urgency 2) 'image 'null)))
(define snapshot `((epoch . "fixture") (revision . 5) (dnd . #f) (fullscreen . #f)
                   (fullscreen_manual . #f) (fullscreen_automatic . #f) (fullscreen_source . "available")
                   (fullscreen_error . null) (active . ,records) (history . #())))
(define (wire value) (json-string->scm (scm->json-string value)))
(define (print nodes data) (scm->json `((nodes . ,nodes) (data . ,data))) (newline))

;; NAME is notifications, notifications-open, notifications-empty or popups.
(let ((name (cadr (command-line)))
      (model (make-notifications-ui #:settings '())))
  (notifications-message!
   model (wire `((type . "state")
                 (snapshot . ,(if (equal? name "notifications-empty") (change snapshot 'active #()) snapshot)))))
  (cond
   ((equal? name "popups")
    (let ((p (make-popups #:settings '())))
      (popups-observe! p (notifications-snapshot model) 0)
      (popups-shown! p)
      (popup-nodes p 800)
      (popups-input! p '(("key" . "p1-chevron") ("event" . "activate")) 0)
      (print (popup-nodes p 800) '((sensitive . #t)))))
   (else
    (notifications-nodes model)
    (when (equal? name "notifications-open")
      (notifications-activate! model "g0-toggle" (const #t)))
    (print (notifications-nodes model) (notifications-data model)))))
