(define-module (burl settings monitors)
  #:declarative? #f
  #:use-module (burl panel-kit)
  #:use-module (burl popout-kit)
  #:use-module (burl settings kit)
  #:use-module ((burl panels display)
                #:select (make-display-ui display-ui-update! display-ui-nodes display-ui-activate!
                          display-ui-input! display-ui-tick! display-canvas-width))
  #:use-module (ice-9 match)
  #:use-module (srfi srfi-1)
  #:use-module (srfi srfi-9)
  #:use-module ((srfi srfi-43) #:select (vector-map))
  #:export (page-id page-title page-icon make-page page-nodes page-activate! page-input!
            page-tick! page-message! page-worker-specs))

(define page-id "display")
(define page-title "Monitors")
(define page-icon "monitor")

(define prefix "display/")

(define-record-type <page>
  (%make-page ui)
  page?
  (ui page-ui))

(define (make-page _context) (%make-page (make-display-ui)))

(define (canvas) (- (kit-width) 48))

(define (prefixed node)
  (filter-map (lambda (entry)
                (case (car entry)
                  ((key parent) (cons (car entry) (string-append prefix (cdr entry))))
                  ((children)
                   (cons 'children
                         (list->vector
                          (filter-map (lambda (key) (and (not (equal? key "title"))
                                                         (string-append prefix key)))
                                      (vector->list (cdr entry))))))
                  (else entry)))
              node))

(define (unprefixed key)
  (and (string? key) (string-prefix? prefix key) (substring key (string-length prefix))))

;; The display popout only reports the VRR policy; this page edits it, through
;; the popout's staged edits so Apply, Keep and Revert cover it.
(define (vrr-button ui caption)
  (let* ((config ((@@ (burl panels display) selected-config) ui))
         (nodes (pk-button "vrr-policy"
                           (format #f "VRR: ~a" ((@@ (burl panels display) vrr-label) config))
                           #:icon "cached")))
    (cons (acons 'parent (assq-ref caption 'parent) (car nodes))
          (cdr nodes))))

;; The button's outer box stands where the caption was, and columns list children by key.
(define (list-vrr-button node)
  (map (match-lambda
         (('children . keys)
          (cons 'children
                (vector-map (lambda (_ key) (if (equal? key "vrr-policy") "vrr-policy-box" key))
                            keys)))
         (entry entry))
       node))

(define (cycle-vrr! ui)
  (and ((@@ (burl panels display) idle?) ui)
       ((@@ (burl panels display) stage-selected!)
        ui
        (lambda (config)
          (let ((policy (assoc-ref config "vrr")))
            (acons "vrr" (if (integer? policy) (modulo (+ policy 1) 4) 0)
                   (alist-delete "vrr" config)))))))

;; The shell draws the title and takes the keyboard, so the panel's own go.
(define (page-nodes model)
  (parameterize ((display-canvas-width (canvas)))
    (map prefixed
         (append-map
          (lambda (node)
            (cond ((member (assq-ref node 'key) '("display-focus" "title")) '())
                  ((equal? (assq-ref node 'key) "vrr-policy") (vrr-button (page-ui model) node))
                  (else (list (list-vrr-button node)))))
          (vector->list (display-ui-nodes (page-ui model)))))))

(define (page-activate! model key send!)
  (let ((inner (unprefixed key)))
    (and inner
         (begin (parameterize ((display-canvas-width (canvas)))
                  (if (equal? inner "vrr-policy")
                      (cycle-vrr! (page-ui model))
                      (display-ui-activate! (page-ui model) inner (panel-send-to send! "display"))))
                #t))))

;; Escape reverts a preview or closes the mode list before it leaves the page.
(define (dismiss! model send!)
  (let* ((keys (map (lambda (node) (assq-ref node 'key))
                    (vector->list (display-ui-nodes (page-ui model)))))
         (action (cond ((member "display-revert" keys) "display-revert")
                       ((any (lambda (key) (string-prefix? "display-mode-" key)) keys)
                        "display-mode")
                       (else #f))))
    (and action
         (begin (display-ui-activate! (page-ui model) action (panel-send-to send! "display"))
                #t))))

(define (page-input! model message send!)
  (let ((inner (unprefixed (kit-field-of message "key"))))
    (parameterize ((display-canvas-width (canvas)))
      (cond ((and (equal? (kit-field-of message "event") "keypress")
                  (equal? (kit-field-of message "name") "Escape"))
             (dismiss! model send!))
            (inner
             (display-ui-input! (page-ui model)
                                (acons "key" inner
                                       (remove (lambda (entry) (member (car entry) '(key "key")))
                                               message))
                                (panel-send-to send! "display")))
            (else #f)))))

(define (page-tick! model _now) (display-ui-tick! (page-ui model) (panel-wall-ms)))

(define (page-message! model worker message _send!)
  (and (equal? worker "display")
       (begin (display-ui-update! (page-ui model) (panel-service-envelope message "display"))
              #t)))

(define (page-worker-specs _model)
  (list (acons 'shutdown_grace_ms 16000 (panel-worker "display" "hearth-display" #()))))
