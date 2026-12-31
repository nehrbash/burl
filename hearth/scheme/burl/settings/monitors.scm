(define-module (burl settings monitors)
  #:declarative? #f
  #:use-module (burl panel-kit)
  #:use-module (burl panel-view)
  #:use-module (burl settings kit)
  #:use-module ((burl panels display)
                #:select (make-display-ui display-ui-update! display-ui-view display-ui-drawing
                          display-ui-activate! display-ui-input! display-ui-dismiss! display-ui-tick!))
  #:use-module (srfi srfi-9)
  #:export (page-id page-title page-icon make-page page-nodes page-activate! page-input!
            page-tick! page-message! page-worker-specs))

(define page-id "display")
(define page-title "Monitors")
(define page-icon "monitor")

(define-record-type <page>
  (%make-page ui)
  page?
  (ui page-ui))

(define (make-page _context) (%make-page (make-display-ui)))

(define (page-nodes model)
  (let ((ui (page-ui model)))
    (page-view-nodes! (display-ui-drawing ui) page-id
                      (display-ui-view ui (- (kit-width) 48) #t))))

(define (page-activate! model key send!)
  (display-ui-activate! (page-ui model) key (panel-send-to send! "display")))

;; Escape reverts a preview or closes the mode list before it leaves the page.
(define (page-input! model message send!)
  (let ((send (panel-send-to send! "display")))
    (if (and (equal? (kit-field-of message "event") "keypress")
             (equal? (kit-field-of message "name") "Escape"))
        (display-ui-dismiss! (page-ui model) send)
        (display-ui-input! (page-ui model) message send))))

(define (page-tick! model _now) (display-ui-tick! (page-ui model) (panel-wall-ms)))

(define (page-message! model worker message _send!)
  (and (equal? worker "display")
       (begin (display-ui-update! (page-ui model) (panel-service-envelope message "display"))
              #t)))

(define (page-worker-specs _model)
  (list (acons 'shutdown_grace_ms 16000 (panel-worker "display" "hearth-display" #()))))
