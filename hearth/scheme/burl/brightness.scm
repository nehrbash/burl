(define-module (burl brightness)
  #:use-module (burl hypr-ipc)
  #:use-module (burl panel-kit)
  #:use-module (hearth hub-client)
  #:use-module (ice-9 match)
  #:use-module (srfi srfi-1)
  #:use-module (srfi srfi-9)
  #:export (make-brightness brightness-step! brightness-tick! make-brightness-link
            brightness-level brightness-cli))

;; Client of the `burl-brightness` hub worker, the only process that runs ddcutil.

(define service "burl-brightness")
;; Steps older than this never reached the hub and would surprise if applied late.
(define stale-ms 5000)
(define result-limit-ms 30000)
(define answer-ms 15000)

(define (field object key)
  (and (pair? object) (let ((entry (assoc key object))) (and entry (cdr entry)))))

;; The percentage for CONNECTOR in the worker's state, else the laptop backlight's.
(define (brightness-level state connector)
  (let* ((outputs (field state "outputs"))
         (outputs (if (vector? outputs) (vector->list outputs) '()))
         (named (find (lambda (o) (equal? connector (field o "connector"))) outputs))
         (entry (or named (find (lambda (o) (equal? "backlight" (field o "method"))) outputs))))
    (field entry "level")))

;; POLL returns hub events, CONNECTED? whether an action can be sent, and SEND
;; an action body's request id.
(define-record-type <link>
  (make-brightness-link poll connected? send)
  link?
  (poll link-poll) (connected? link-connected?) (send link-send))

(define (hub-link)
  (let ((hub (make-hub-client #:label "brightness")))
    (hub-client-subscribe! hub service)
    (make-brightness-link (lambda () (hub-client-poll! hub))
                          (lambda () (hub-client-connected? hub))
                          (lambda (body) (hub-client-action! hub service body)))))

(define-record-type <brightness>
  (%make-brightness connector open link wanted since pending outcome)
  brightness?
  (connector connector) (open opener)
  (link link set-link!)
  (wanted wanted set-wanted!)
  (since since set-since!)
  ;; (REQUEST-ID . SENT-AT) or #f
  (pending pending set-pending!)
  ;; (STATUS . REASON) of the last answered request, or #f
  (outcome outcome set-outcome!))

(define* (make-brightness connector #:key (open hub-link))
  (%make-brightness connector open #f 0 #f #f #f))

;; Steps made while a request is out add up.
(define (brightness-step! state percent)
  (set-wanted! state (max -100 (min 100 (+ (wanted state) percent)))))

(define* (brightness-tick! state #:optional (now (panel-monotonic-ms)))
  (when (and (not (link state)) (not (zero? (wanted state))))
    ;; No hub socket, for example without XDG_RUNTIME_DIR, drops the steps.
    (catch #t
      (lambda () (set-link! state ((opener state))))
      (lambda _ (set-wanted! state 0))))
  (when (link state)
    (for-each (lambda (event)
                (when (and (equal? (field event "type") "result")
                           (pending state)
                           (equal? (field event "request_id") (car (pending state))))
                  (let ((body (or (field event "body") event)))
                    (set-outcome! state (cons (field body "status") (field body "error"))))
                  (set-pending! state #f)))
              ((link-poll (link state))))
    (when (and (pending state) (> (- now (cdr (pending state))) result-limit-ms))
      (set-pending! state #f))
    (cond
     ((zero? (wanted state)) (set-since! state #f))
     ((pending state) #f)
     (((link-connected? (link state)))
      (let ((id ((link-send (link state))
                 `((action . "step") (connector . ,(connector state))
                   (percent . ,(wanted state))))))
        (set-wanted! state 0)
        (set-since! state #f)
        (set-pending! state (cons id now))))
     ((not (since state)) (set-since! state now))
     ((> (- now (since state)) stale-ms)
      (set-wanted! state 0)
      (set-since! state #f)))))

(define (focused-connector)
  (let ((monitor (find (lambda (m) (eq? #t (field m "focused"))) (or (hypr-monitors) '()))))
    (field monitor "name")))

;; `step CONNECTOR|focused DELTA`, for the compositor's brightness keys. Returns
;; an exit status: 0 only when the worker applied the step.
(define* (brightness-cli args #:optional (open hub-link))
  (define (fail reason)
    (format (current-error-port) "brightness: ~a\n" reason)
    1)
  (match args
    (("step" target (= string->number (? exact-integer? delta)))
     (let ((connector (if (equal? target "focused") (focused-connector) target)))
       (cond
        ((not connector) (fail "no focused output"))
        ((zero? delta) 0)
        (else
         (let ((state (make-brightness connector #:open open))
               (deadline (+ (panel-monotonic-ms) answer-ms)))
           (brightness-step! state delta)
           (let loop ((sent? #f))
             (brightness-tick! state)
             (cond
              ((outcome state)
               => (match-lambda
                    (("applied" . _) 0)
                    ((status . reason)
                     (fail (if (string? reason) reason (format #f "request ~a" status))))))
              ((> (panel-monotonic-ms) deadline)
               (fail (if sent? "the worker did not answer" "the hub is unreachable")))
              (else
               (usleep 20000)
               (loop (or sent? (and (pending state) #t)))))))))))
    (_ (display "Usage: brightness-worker [step CONNECTOR|focused PERCENT]\n" (current-error-port))
       2)))
