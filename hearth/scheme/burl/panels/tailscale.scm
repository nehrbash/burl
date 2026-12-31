(define-module (burl panels tailscale)
  #:declarative? #f
  #:use-module (burl panel-kit)
  #:use-module (burl panel-view)
  #:use-module ((hearth components) #:select (panel-body card pill pager))
  #:use-module (hearth view)
  #:use-module (hearth ui)
  #:use-module (ice-9 match)
  #:use-module (burl settings store)
  #:use-module (srfi srfi-1)
  #:use-module (srfi srfi-9)
  #:use-module (srfi srfi-13)
  #:export (make-tailscale-ui tailscale-ui-update! tailscale-ui-activate! tailscale-ui-input!
            tailscale-ui-nodes tailscale-ui-data tailscale-ui-status tailscale-ui-page
            tailscale-ui-tick!))

(define page-size 8)
(define max-peers 48)
(define copied-ms 1500)
(define admin-url "https://login.tailscale.com/admin/machines")

(define (field value key) (and (list? value) (ui-field value key)))
(define (text-field value key)
  (let ((text (field value key))) (if (string? text) text "")))

;; Returns a thunk that answers #f while ARGV runs, then (OK? OUTPUT ERRORS).
(define (run-detached argv)
  (let ((program (start-program (append '("setsid" "-f") argv))))
    (lambda () (poll-program program))))

(define-record-type <tailscale-ui>
  (%make-tailscale-ui info peers status page pending launch jobs copied drawing)
  tailscale-ui?
  (info info set-info!)
  (peers peers set-peers!)
  (status tailscale-ui-status set-status!)
  (page tailscale-ui-page set-page!)
  (pending pending set-pending!)
  (launch launcher)
  (jobs jobs set-jobs!)
  (copied copied set-copied!)
  (drawing drawing))

(define* (make-tailscale-ui #:key (launch run-detached))
  (%make-tailscale-ui #f '() "Loading Tailscale…" 0 #f launch '() #f (make-panel-view)))

(define (launch! model argv)
  (catch #t
    (lambda () (set-jobs! model (cons ((launcher model) argv) (jobs model))) #t)
    (lambda _ (set-status! model (string-append "Cannot start " (car argv))) #f)))

(define (sign-in-url model)
  (let ((url (and (info model) (text-field (info model) "auth_url"))))
    (and url (string-prefix? "https://" url) url)))

(define (copy! model target ip now)
  (and (not (string-null? ip))
       (launch! model (list "wl-copy" "--" ip))
       (begin (set-copied! model (cons target (+ now copied-ms))) #t)))

(define (copied-target model) (and (copied model) (car (copied model))))

(define (tailscale-ui-tick! model now)
  (let ((done (filter (lambda (job) (job)) (jobs model))))
    (unless (null? done) (set-jobs! model (remove (lambda (job) (memq job done)) (jobs model))))
    (and (copied model) (>= now (cdr (copied model)))
         (begin (set-copied! model #f) #t))))

(define (pages model)
  (max 1 (quotient (+ (length (peers model)) (- page-size 1)) page-size)))

(define (strings value)
  (filter string? (cond ((vector? value) (vector->list value)) ((list? value) value) (else '()))))

(define (parse-peer peer)
  (and (list? peer)
       (list (text-field peer "name") (text-field peer "ip")
             (eq? #t (field peer "online")) (eq? #t (field peer "exit_node"))
             (eq? #t (field peer "exit_available")) (text-field peer "connection"))))

(define (peer-name peer) (list-ref peer 0))
(define (peer-ip peer) (list-ref peer 1))
(define (peer-online? peer) (list-ref peer 2))
(define (peer-exit? peer) (list-ref peer 3))
(define (peer-offered? peer) (list-ref peer 4))
(define (peer-connection peer) (list-ref peer 5))

(define (error-text model) (and (info model) (field (info model) "error")))
(define (error? model) (string? (error-text model)))
(define (state model) (if (info model) (text-field (info model) "state") "Unknown"))
(define (busy? model) (and (info model) (eq? #t (field (info model) "busy"))))
(define (action-error model)
  (and (info model) (let ((text (field (info model) "action_error"))) (and (string? text) text))))
(define (running? model) (and (info model) (not (error? model)) (equal? (state model) "Running")))
(define (actionable? model) (and (info model) (not (error? model)) (not (busy? model)) (not (pending model))))
(define (exit-active? model) (any peer-exit? (peers model)))

(define (status-line model)
  (let ((data (info model)))
    (cond
      ((not data) "Loading Tailscale…")
      ((error? model) (error-text model))
      ((running? model)
       (string-join (filter (lambda (part) (not (string-null? part)))
                            (list "Connected" (text-field data "name") (text-field data "ip")
                                  (text-field data "tailnet")))
                    " · "))
      (else (state model)))))

(define (message-line model)
  (let ((data (info model)))
    (cond
      ((action-error model) => (lambda (text) (cons text 'danger)))
      ((and data (pair? (strings (field data "health"))))
       (cons (string-join (strings (field data "health")) " · ") 'text-muted))
      ((and data (not (string-null? (text-field data "auth_url"))))
       (cons "Sign-in required" 'text-muted))
      (else #f))))

(define (tailscale-ui-update! model message)
  (let ((type (field message "type")))
    (cond
      ((equal? type "status")
       (let ((raw (field message "peers")))
         (set-info! model message)
         (set-peers! model (take-up-to (filter-map parse-peer
                                                    (cond ((vector? raw) (vector->list raw))
                                                          ((list? raw) raw)
                                                          (else '())))
                                       max-peers))
         (set-pending! model #f)
         (set-status! model (status-line model))
         (set-page! model (min (tailscale-ui-page model) (- (pages model) 1)))
         #t))
      ((equal? type "unavailable")
       (set-pending! model #f)
       (set-status! model "Tailscale service unavailable")
       #t)
      (else #f))))

(define (take-up-to items count)
  (if (> (length items) count) (take items count) items))

(define (request! model send request)
  (send request)
  (set-pending! model #t)
  #t)

(define (turn! model by)
  (let ((page (+ (tailscale-ui-page model) by)))
    (and (< -1 page (pages model))
         (begin (set-page! model page) #t))))

;; The peers may have changed since ACTION was drawn.
(define (perform! model action send now)
  (define (peer ip) (find (lambda (peer) (equal? ip (peer-ip peer))) (peers model)))
  (match action
    ('refresh (and (info model) (not (busy? model)) (not (pending model))
                   (request! model send '((type . "refresh")))))
    ('toggle (and (actionable? model) (request! model send '((type . "toggle")))))
    ('clear-exit (and (actionable? model) (exit-active? model)
                      (request! model send '((type . "exit_node") (ip . "")))))
    (('exit ip)
     (let ((found (peer ip)))
       (and found (peer-offered? found) (actionable? model)
            (request! model send `((type . "exit_node") (ip . ,(if (peer-exit? found) "" ip)))))))
    ('signin (and (sign-in-url model) (launch! model (list "xdg-open" (sign-in-url model)))))
    ('admin (launch! model (list "xdg-open" admin-url)))
    ('copy-self (and (running? model) (copy! model 'self (text-field (info model) "ip") now)))
    (('copy ip) (and (peer ip) (copy! model ip ip now)))
    ('previous (turn! model -1))
    ('next (turn! model 1))
    (_ #f)))

(define* (tailscale-ui-activate! model event send #:optional (now (panel-monotonic-ms)))
  (panel-view-event! (drawing model) event (lambda (action _) (perform! model action send now))))

(define (tailscale-ui-input! model message send)
  (match (list (field message "event") (field message "name"))
    (("activate" _) (tailscale-ui-activate! model (field message "key") send))
    (("keypress" (or "Left" "Page_Up")) (turn! model -1))
    (("keypress" (or "Right" "Page_Down")) (turn! model 1))
    (_ #f)))

(define (tailscale-ui-data model) '((surface . "tailscale")))

(define (peer-card model peer)
  (let ((ip (peer-ip peer)) (exit? (peer-exit? peer)) (actionable? (actionable? model)))
    (card #:tone (if exit? 'primary-soft 'surface-raised)
      (column #:grow 1 #:min-width 0 #:gap 2
        (text (peer-name peer) #:size 'larger)
        (text (string-join (filter (lambda (part) (not (string-null? part)))
                                   (list ip (peer-connection peer)))
                           " · ")
              #:tone 'text-muted))
      (text (if (peer-online? peer) "Online" "Offline") #:overflow "clip"
            #:tone (if (peer-online? peer) 'text 'text-muted))
      (and (not (string-null? ip))
           (pill (if (equal? (copied-target model) ip) "Copied" "Copy IP") (list 'copy ip)
                 #:tone 'surface))
      (and (peer-offered? peer)
           (pill "Exit node" (and actionable? (list 'exit ip))
                 #:tone (if exit? 'primary 'surface))))))

(define (tailscale-ui-nodes model)
  (let ((page (tailscale-ui-page model))
        (actionable? (actionable? model))
        (line (message-line model)))
    (panel-view-nodes!
     (drawing model) "tailscale-panel"
     (panel-body 572 #:gap 12
       (row #:align "center" #:gap 12
         (column #:grow 1 #:min-width 0 #:gap 4
           (text "Tailscale" #:size 'extra-large)
           (text (tailscale-ui-status model) #:size 'larger #:tone 'text-muted))
         (pill "Refresh" (and (info model) (not (busy? model)) (not (pending model)) 'refresh))
         (pill (if (running? model) "Disconnect" "Connect") (and actionable? 'toggle)
               #:tone 'primary #:size 'larger))
       (row #:gap 8 #:wrap #t
         (and (running? model) (not (string-null? (text-field (info model) "ip")))
              (pill (if (eq? (copied-target model) 'self) "Copied" "Copy my IP") 'copy-self))
         (and (sign-in-url model) (pill "Sign in" 'signin #:tone 'primary))
         (pill "Open Tailscale admin" 'admin))
       (and line (text (car line) #:tone (cdr line) #:overflow "wrap"))
       (and (exit-active? model)
            (pill "Stop exit node" (and actionable? 'clear-exit) #:self "end"))
       (column #:gap 8
         (map (lambda (peer) (peer-card model peer))
              (take-up-to (drop (peers model) (* page page-size)) page-size)))
       (pager page (pages model) 'previous 'next)))))

;;; Panel hooks for (hearth panel-host)

(export make-panel panel-nodes panel-data panel-message! panel-activate! panel-worker-specs panel-input!
        panel-tick!)
(define (make-panel _name) (make-tailscale-ui))
(define (panel-tick! model _now) (tailscale-ui-tick! model (panel-monotonic-ms)))
(define (panel-nodes model) (tailscale-ui-nodes model))
(define (panel-data model) (tailscale-ui-data model))
(define (panel-worker-specs _model) (list (panel-worker "tailscale" "hearth-tailscale" #())))
(define (panel-message! model worker message _send!)
  (unless (equal? worker "tailscale") (error "Unknown tailscale worker" worker))
  (tailscale-ui-update! model message))
(define (panel-activate! model key send!) (tailscale-ui-activate! model key (panel-send-to send! "tailscale")))
(define (panel-input! model message channel _epoch _applied _sequence send!)
  (and (equal? channel "desktop") (tailscale-ui-input! model message (panel-send-to send! "tailscale"))))
