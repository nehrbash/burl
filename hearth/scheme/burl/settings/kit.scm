(define-module (burl settings kit)
  #:use-module (burl settings store)
  #:use-module (text-editor)
  #:use-module (srfi srfi-1)
  #:use-module (srfi srfi-9)
  #:use-module (srfi srfi-13)
  #:export (make-context context? context-store context-home context-env
            context-run context-poll context-setting context-set!
            kit-width kit-light! kit-light?
            kit-field-of circle-commands
            kit-editor-message! kit-embed kit-unprefixed))

;;; Page interface
;;
;; A page module (burl settings NAME), declared with #:declarative? #f, exports
;;   page-id page-title page-icon                  strings
;;   make-page CONTEXT -> MODEL
;;   page-nodes MODEL -> node list, subtree root first
;; and optionally
;;   page-activate! MODEL KEY SEND! -> redraw?
;;   page-input! MODEL MESSAGE SEND! -> consumed?     every input but activation
;;   page-tick! MODEL NOW-MS -> redraw?
;;   page-message! MODEL WORKER MESSAGE SEND! -> redraw?
;;   page-worker-specs MODEL -> worker specs
;;   page-show! MODEL SEND!                          the page was opened
;;   page-subtitle MODEL -> string or #f             a sub page is open
;;   page-back! MODEL SEND!                          leave the sub page
;; SEND! takes a worker name and a request.  The shell draws the page title and
;; back button and scrolls the content.  Node keys start with the page id.

;;; Context

(define-record-type <context>
  (%make-context store start poll home env)
  context?
  (store context-store)
  (start context-start)
  (poll context-poller)
  (home context-home)
  (env context-env))

;; START takes an argument list and returns a handle for POLL, which answers #f
;; or (OK? OUTPUT ERRORS).  ENV reads an environment variable.
(define* (make-context store #:key (start start-program) (poll poll-program)
                       (home (or (getenv "HOME") "")) (env getenv))
  (%make-context store start poll home env))

(define* (context-run context argv #:key (timeout-ms 30000))
  ((context-start context) argv #:timeout-ms timeout-ms))

(define (context-poll context handle) ((context-poller context) handle))

(define (context-setting context path default)
  (store-ref (context-store context) path default))

(define (context-set! context path value)
  (store-set! (context-store context) path value))

;;; Geometry: the content column of the open page, in surface pixels

(define kit-width (make-parameter 640))

(define light? #f)
(define (kit-light! light) (set! light? light))
(define (kit-light?) light?)

(define (kit-field-of message name)
  (and (list? message)
       (let ((entry (or (assoc name message) (assq (string->symbol name) message))))
         (and entry (cdr entry)))))

(define (circle-commands cx cy r)
  (let ((k (* r 0.5523)))
    (vector (vector "M" (+ cx r) cy)
            (vector "C" (+ cx r) (+ cy k) (+ cx k) (+ cy r) cx (+ cy r))
            (vector "C" (- cx k) (+ cy r) (- cx r) (+ cy k) (- cx r) cy)
            (vector "C" (- cx r) (- cy k) (- cx k) (- cy r) cx (- cy r))
            (vector "C" (+ cx k) (- cy r) (+ cx r) (- cy k) (+ cx r) cy)
            #("Z"))))

;; A panel's NODES as part of a page: keys gain PREFIX, the nodes in DROP (the
;; panel's own title and focus) go, and the root fills the content column.
(define (kit-embed nodes prefix drop)
  (define (kept? key) (not (member key drop)))
  (define (renamed key) (string-append prefix key))
  (filter-map
   (lambda (node)
     (and (kept? (assq-ref node 'key))
          (let ((root? (not (assq 'parent node))))
            (map (lambda (entry)
                   (case (car entry)
                     ((key parent) (cons (car entry) (renamed (cdr entry))))
                     ((children)
                      (cons 'children
                            (list->vector
                             (map renamed (filter kept? (vector->list (cdr entry)))))))
                     ((layout)
                      (if root?
                          (cons* 'layout `(width . ,(kit-width)) '(padding . 0)
                                 (remove (lambda (style) (memq (car style) '(width padding)))
                                         (cdr entry)))
                          entry))
                     (else entry)))
                 node))))
   nodes))

(define (kit-unprefixed key prefix)
  (and (string? key) (string-prefix? prefix key) (substring key (string-length prefix))))

;; #t when MESSAGE edited EDITOR or moved its cursor.
(define* (kit-editor-message! editor message #:key (limit 1024))
  (let ((event (kit-field-of message "event")))
    (cond ((equal? event "text")
           (let ((value (kit-field-of message "text")))
             (and (string? value)
                  (let ((clean (string-filter (lambda (c) (char>=? c #\space)) value)))
                    (and (not (string-null? clean))
                         (editor-input! editor clean limit)
                         #t)))))
          ((equal? event "keypress") (and (editor-key! editor message) #t))
          (else #f))))
