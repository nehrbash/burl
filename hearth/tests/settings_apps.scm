(use-modules (settings-driver) ((burl settings apps) #:select (parse-arguments format-arguments)) (srfi srfi-1))

(define page (load-page 'apps))
(define model (make-page page))
((page 'page-show!) model send!)

(define request
  (find (lambda (entry)
          (and (equal? (car entry) "settings-desktop")
               (equal? (assq-ref (cdr entry) 'type) "list_apps")
               (string-prefix? "settings-apps-" (assq-ref (cdr entry) 'request_id))))
        sent))
(check request "apps requested when the page opens")
((page 'page-message!)
 model "settings-desktop"
 `(("request_id" . ,(assq-ref (cdr request) 'request_id)) ("ok" . #t)
   ("result" . (("apps" . #((("id" . "term") ("name" . "Term") ("token" . "t")
                             ("exec_string" . "foot %u"))
                            (("id" . "web") ("name" . "Web") ("token" . "w")
                             ("exec_string" . "web"))))
                ("truncated" . #f))))
 send!)

(press! page model "Terminal")
(check (and (shown? page model "Term") (not (shown? page model "Web"))) "only terminals offered")
(key! page model "Terminal" "Escape")
(check (not (shown? page model "Term")) "Escape closes the choices")
(press! page model "Terminal")
(press! page model "Term")
(check (equal? (stored "general" "apps" "terminalDesktop") "term") "preference stored")
(check (equal? (stored "general" "apps" "terminal") #()) "legacy command cleared")

(press! page model "All apps")
(press! page model "Web")
(press! page model "Favourite")
(check (equal? (stored "launcher" "favouriteApps") #("web")) "favourite stored")
(press! page model "Favourite")
(check (equal? (stored "launcher" "favouriteApps") #()) "favourite removed")

(check (equal? (parse-arguments "a \"b c\" d\\ e ''") '(("a" "b c" "d e" "") . #f)) "quoting")
(check (cdr (parse-arguments "'open")) "unterminated quote")
(check (equal? (format-arguments '("a b" "it's")) "'a b' 'it'\\''s'") "formatting")

(display "Apps page tests passed\n")
