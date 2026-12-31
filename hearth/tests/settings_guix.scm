(use-modules (settings-driver))

(answer-with!
 (lambda (argv)
   (if (equal? (car argv) "guix-channel-status")
       '(#t "{\"channels\":[{\"name\":\"guix\",\"branch\":\"master\",\"local\":\"abc\",\"upstream\":\"def\",\"behind\":2,\"current\":false}]}")
       '(#t ""))))
(define page (load-page 'guix))
(define model (make-page page))
((page 'page-show!) model send!)
(settle page model)
(check (shown? page model "2 commits behind") "channel state is shown")

(press! page model "Collect")
(check (shown? page model "Collect garbage now?") "collection is confirmed first")
(check (not (key-of (nodes page model) "Collect")) "and cannot be asked twice")
((page 'page-input!) model '((event . "keypress") (name . "Escape")) send!)
(check (not (shown? page model "Collect garbage now?")) "Escape cancels it")

(press! page model "Search packages")
(event! page model "Search packages" '((event . "text") (text . "emacs")))
(check (shown? page model "emacs│") "typing in the search box shows with a caret")

(display "Guix page tests passed\n")
