(use-modules (burl launcher commands) (burl launcher describe) (burl launcher query)
             (burl launcher settings) (srfi srfi-1) (srfi srfi-11))
(setlocale LC_ALL "C.UTF-8")
(define (check value message) (unless value (error message)))

(define defaults (parse-launcher-settings #f #:home "/h"))
(define (named settings text)
  (map (lambda (command) (assq-ref command 'name))
       (rank-commands settings (parse-query text))))
(define (command name)
  (find (lambda (c) (equal? name (assq-ref c 'name))) (assq-ref defaults 'actions)))

;; Settings
(check (not (assq-ref defaults 'dangerous?)) "Dangerous on by default")
(let ((custom (parse-launcher-settings
               '(("launcher" . (("maxWallpapers" . 900) ("enableDangerousActions" . #t)
                                ("favouriteApps" . #("a" 3))
                                ("actions" . #((("name" . "Notes") ("command" . #("notes" "-v"))
                                                ("acceptArgs" . #t))
                                               (("name" . "Broken") ("command" . #())))))))
               #:home "/h")))
  (check (equal? '("a") (assq-ref custom 'favourites)) "Non-string favourite kept")
  (check (equal? '("Notes") (map (lambda (c) (assq-ref c 'name)) (assq-ref custom 'actions)))
         "An action without a command was kept")
  (check (allowed-command? custom '("notes" "-v" "x")) "Accepted arguments refused")
  (check (not (allowed-command? custom '("notes"))) "A shortened command was allowed"))

;; The list
(check (not (member "Shutdown" (named defaults ">"))) "Dangerous command listed")
(check (member "Games" (named defaults ">")) "A filter is missing from the list")
(check (not (member "Games" (named (parse-launcher-settings
                                    '(("launcher"
                                       ("actions" . #((("name" . "Play")
                                                       ("command" . #("autocomplete" "games"))))))))
                                   ">")))
       "A configured filter is listed twice")

;; Effects
(check (eq? 'error (car (command-effect (command "Lock") "lock now"))) "Extra argument accepted")

;; `burl shell' commands
(define (shell-effect . words)
  (command-effect `((keyword . "x") (command . ,(cons* "burl" "shell" words))) ""))
(check (eq? 'error (car (shell-effect "lock" "unlock"))) "Unknown command sent")
(check (equal? '(set-text "clip x") (shell-effect "launcher" "query" "clip x")) "Query")
(check (eq? 'request (car (shell-effect "ambience" "off"))) "Known command refused")

;; Arguments
(let-values (((arguments problem) (parse-arguments "a \"b c\" 'd\\' e\\ f")))
  (check (equal? '("a" "b c" "d\\" "e f") arguments) (format #f "~s" arguments)))
(let-values (((arguments problem) (parse-arguments "'open")))
  (check (and (not arguments) (string? problem)) "Unterminated quote accepted"))

;; What the worker may run
(check (allowed-command? defaults '("loginctl" "lock-session")) "Configured command refused")
(check (not (allowed-command? defaults '("poweroff"))) "Dangerous command allowed")
(check (not (allowed-command? defaults '("rm" "-rf" "/"))) "Arbitrary command allowed")
(check (allowed-command? defaults '("burl" "scheme" "set" "--name" "x" "--flavour" "y"))
       "Scheme change refused")
(check (not (allowed-command? defaults '("burl" "scheme" "set" "--name" "--exec")))
       "An option passed as a value")
(check (equal? "lock" (session-verb '("loginctl" "lock-session"))) "Lock verb")
(check (equal? "suspend-then-hibernate" (session-verb '("suspendThenHibernate"))) "Sleep verb")
(check (not (session-verb '("firefox"))) "A program read as a session verb")

;; Scheme lists
(define catalog
  '(("entries" . #((("name" . "gruvbox") ("flavour" . "hard")) (("name" . "nord") ("flavour" . "default"))))
    ("variants" . #("vibrant" "neutral"))
    ("current" . (("name" . "nord") ("flavour" . "default") ("variant" . "neutral")))))
(define (schemes text) (scheme-commands catalog (parse-query text)))
(check (equal? '("gruvbox hard" "nord") (map (lambda (c) (assq-ref c 'name)) (schemes ">scheme ")))
       "Scheme entries")

;; Descriptions
(define* (node kind #:optional (data '()))
  `(("id" . "x") ("kind" . ,kind) ("label" . "L") ("data" . ,data)))
(define (action-ids node) (map (lambda (a) (assq-ref a 'id)) (node-actions node)))
(define path-data '(("details" . #("/p"))))
(check (member "magit" (action-ids (node "project" (cons '("emacs" . #t) path-data))))
       "Emacs action missing")
(check (not (member "magit" (action-ids (node "project" path-data)))) "Emacs action without Emacs")
