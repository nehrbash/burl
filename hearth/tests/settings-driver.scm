;; A settings page without its window: a throwaway home, and programs that only answer.
(define-module (settings-driver)
  #:use-module (burl settings kit)
  #:use-module (burl settings store)
  #:use-module (burl tokens)
  #:use-module (ice-9 textual-ports)
  #:use-module (srfi srfi-1)
  #:use-module (view-driver)
  #:re-export (check shows? tip-of key-of picture-of)
  #:export (home settings put! contents stored ran forget-runs! ran? answer-with! environment-set! context
            load-page make-page settle nodes press! event! key! shown? send! sent))

(install-tokens!)
(unsetenv "BURL_DEFAULTS_FILE")
(define home (mkdtemp "/tmp/burl-settings-XXXXXX"))
(define settings (string-append home "/shell.json"))

(define (put! path text)
  (make-directories (dirname path))
  (call-with-output-file path (lambda (port) (put-string port text))))
(define (contents path) (call-with-input-file path get-string-all))
(define (stored . path) (store-ref (make-store settings) path 'unset))

;; ANSWER maps an argument list to (OK? OUTPUT).
(define ran '())
(define (forget-runs!) (set! ran '()))
(define (ran? . argv) (and (member argv ran) #t))
(define answer (lambda (argv) '(#t "")))
(define (answer-with! procedure) (set! answer procedure))
(define environment '())
(define (environment-set! name value) (set! environment (acons name value environment)))

(define context
  (make-context (make-store settings)
                #:start (lambda (argv . _) (set! ran (cons argv ran)) argv)
                #:poll (lambda (argv) (append (answer argv) '("")))
                #:home home #:env (lambda (name) (assoc-ref environment name))))

(define sent '())
(define (send! worker request) (set! sent (cons (cons worker request) sent)))

(define (load-page name)
  (let ((module (resolve-interface (list 'burl 'settings name))))
    (lambda (hook) (module-ref module hook))))
(define (make-page page) ((page 'make-page) context))
(define (settle page model)
  (let loop ((left 64))
    (when (and (> left 0) ((page 'page-tick!) model 0)) (loop (- left 1)))))

(define (nodes page model) ((page 'page-nodes) model))
(define (shown? page model text) (shows? (nodes page model) text))
(define* (press! page model label #:optional (nth 0))
  "Press the control showing LABEL; an error when nothing enabled does."
  (let ((key (key-of (nodes page model) label nth)))
    (unless key (error "Nothing to press" label))
    ((page 'page-activate!) model key send!)))
(define* (event! page model label fields #:optional (nth 0))
  "Send the control showing LABEL an input event of FIELDS."
  ((page 'page-input!) model (acons 'key (key-of (nodes page model) label nth) fields) send!))
(define (key! page model label name)
  (event! page model label `((event . "keypress") (name . ,name))))
