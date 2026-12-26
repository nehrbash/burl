(use-modules (burl tokens)) (install-tokens!)
(use-modules (burl panels auth) (json) (srfi srfi-1) (srfi srfi-13) (ice-9 rdelim))
(define (check value message) (unless value (error message)))

(define (state . overrides)
  (append overrides
          '(("type" . "view") ("width" . 1919) ("height" . 1080) ("title" . "Do a thing")
            ("body" . "Authenticating as someone") ("detail" . "org.example.action")
            ("prompt" . "Password") ("echo" . #f) ("busy" . #f) ("error" . "")
            ("error_is_error" . #f) ("filled" . #f))))
(define (nodes . overrides) (vector->list (auth-view-nodes (apply state overrides))))
(define (node list key) (find (lambda (n) (equal? (assq-ref n 'key) key)) list))
(define (get list key attribute) (assq-ref (node list key) attribute))

(let ((empty (nodes)))
  ;; What is being authorised must be on screen.
  (check (equal? (map (lambda (key) (get empty key 'text)) '("auth-title" "auth-detail" "auth-body"))
                 '("Do a thing" "org.example.action" "Authenticating as someone"))
         "polkit message, action id and identity")
  (check (eq? (get empty "auth-entry-field" 'autofocus) #t) "field takes the keyboard")
  (check (eq? (get empty "auth-entry-field" 'input) #t) "field takes input")
  (check (equal? (get empty "auth-scrim" 'input) "block") "scrim swallows clicks"))

(let ((busy (nodes '("busy" . #t) '("filled" . #t))))
  (check (eq? (get busy "auth-submit" 'input) #f) "submit disabled while busy")
  (check (eq? (get busy "auth-enter" 'input) #f) "arrow disabled while busy")
  (check (eq? (get busy "auth-cancel" 'input) #t) "cancel stays"))

(check (equal? (get (nodes '("error" . "Authentication failed. Try again.") '("error_is_error" . #t))
                    "auth-error" 'text)
               "Authentication failed. Try again.")
       "error text")

(let* ((line (scm->json-string (state)))
       (output (call-with-output-string
                 (lambda (port)
                   (call-with-input-string (string-append line "\n" line "\n")
                     (lambda (input) (run-auth-view input port))))))
       (replies (filter (lambda (s) (not (string-null? s))) (string-split output #\newline))))
  (check (= (length replies) 2) "one reply per state")
  (check (vector? (assoc-ref (json-string->scm (car replies)) "nodes")) "reply carries nodes"))

(display "Auth UI tests passed\n")
