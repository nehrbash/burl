(define-module (burl launcher commands)
  #:use-module (burl launcher query)
  #:use-module (burl launcher ranking)
  #:use-module (burl launcher settings)
  #:use-module ((burl shell) #:select (shell-plan))
  #:use-module (ice-9 match)
  #:use-module (srfi srfi-1)
  #:use-module (srfi srfi-13)
  #:export (rank-commands command-effect scheme-commands parse-arguments
            command-invocation session-verb shell-command? allowed-command?))

(define (get command key) (assq-ref command key))

(define (supports-arguments? command)
  (not (member (car (get command 'command)) '("autocomplete" "setText" "setMode"))))

(define (command-aliases command)
  (let ((keyword (string-downcase (get command 'keyword)))
        (executable (string-downcase (action-executable (get command 'command)))))
    (if (and (supports-arguments? command) (not (string-null? executable)))
        (list keyword executable)
        (list keyword))))

(define (words text)
  (let loop ((i (- (string-length text) 1)) (end (string-length text)) (found '()))
    (define (add) (if (< (+ i 1) end) (cons (substring text (+ i 1) end) found) found))
    (cond ((< i 0) (add))
          ((char-whitespace? (string-ref text i)) (loop (- i 1) i (add)))
          (else (loop (- i 1) end found)))))

(define (literal-score value term)
  (let ((text (normalize value)))
    (if (every (lambda (word) (string-contains text word)) (words (normalize term)))
        (score (prepare-target value '()) (prepare-term term))
        0)))

(define (command-score command search fuzzy?)
  (let ((match (if fuzzy?
                   (lambda (value)
                     (score (prepare-target value '()) (prepare-term search)))
                   (lambda (value) (literal-score value search)))))
    (max (* 4 (match (get command 'keyword)))
         (* 3 (match (get command 'name)))
         (* 2 (match (if (supports-arguments? command)
                         (action-executable (get command 'command))
                         "")))
         (match (get command 'description)))))

(define (available settings)
  (filter (lambda (command)
            (and (get command 'enabled)
                 (or (assq-ref settings 'dangerous?) (not (get command 'dangerous)))))
          (assq-ref settings 'actions)))

(define (rank commands text fuzzy?)
  (let ((search (string-trim-both text)))
    (if (string-null? search)
        commands
        (let* ((head (string-downcase (car (words search))))
               (named? (lambda (command)
                         (string=? head (string-downcase (get command 'keyword)))))
               (exact (filter (lambda (command) (member head (command-aliases command)))
                              commands)))
          (if (pair? exact)
              (append (filter named? exact) (remove named? exact))
              (map cdr
                   (stable-sort
                    (filter-map (lambda (command)
                                  (let ((value (command-score command search fuzzy?)))
                                    (and (> value 0) (cons value command))))
                                commands)
                    (lambda (a b) (> (car a) (car b))))))))))

;; What the list offers of the query grammar's scopes besides the configured actions.
(define filters
  '(("games" "Games" "sports_esports" "Filter to games")
    ("steam" "Steam" "videogame_asset" "Filter to Steam games")
    ("files" "Files" "folder" "Search files")
    ("projects" "Projects" "code" "Filter to projects")
    ("mail" "Mail" "mail" "Filter to mail")
    ("cal" "Calendar" "calendar_month" "Filter to events")
    ("clip" "Clipboard" "content_paste" "Filter to clipboard history")
    ("emoji" "Emoji" "mood" "Filter to emoji")))

(define (autocompletes? command)
  (equal? (car (get command 'command)) "autocomplete"))

;; COMMANDS with the filters that ACTIONS, the configured ones, leave out, after the last
;; filter there is.
(define (with-filters commands actions)
  (let* ((extra (filter-map
                 (match-lambda
                   ((keyword name icon description)
                    (let ((command (list "autocomplete" keyword)))
                      (and (not (any (lambda (action) (equal? (get action 'command) command))
                                     actions))
                           `((name . ,name) (description . ,description) (icon . ,icon)
                             (command . ,command) (keyword . ,keyword) (accept-args . #f)
                             (enabled . #t) (dangerous . #f))))))
                 filters))
         (after (or (find-tail autocompletes? (reverse commands)) '())))
    (append (reverse after) extra (drop commands (length after)))))

(define (rank-commands settings query)
  (rank (with-filters (available settings) (assq-ref settings 'actions))
        (query-text query) (assq-ref settings 'fuzzy-actions)))

;; (values ARGUMENTS #f) or (values #f MESSAGE).
(define (parse-arguments text)
  (let loop ((chars (string->list text)) (token '()) (started? #f) (quoting #f) (args '()))
    (define (finish) (if started? (cons (list->string (reverse token)) args) args))
    (if (null? chars)
        (cond ((eqv? quoting #\') (values #f "Close the single quote before running."))
              (quoting (values #f "Close the double quote before running."))
              (else (values (reverse (finish)) #f)))
        (let ((char (car chars)) (rest (cdr chars)))
          (cond
           ((and (char=? char #\\) (not (eqv? quoting #\')))
            (if (null? rest)
                (values #f "Finish the escape or remove the trailing backslash.")
                (let* ((next (car rest))
                       (token (if (and (eqv? quoting #\")
                                       (not (memv next '(#\" #\\ #\$ #\` #\newline))))
                                  (cons #\\ token)
                                  token)))
                  (loop (cdr rest) (if (char=? next #\newline) token (cons next token))
                        #t quoting args))))
           (quoting
            (if (char=? char quoting)
                (loop rest token started? #f args)
                (loop rest (cons char token) started? quoting args)))
           ((memv char '(#\' #\")) (loop rest token #t char args))
           ((char-whitespace? char) (loop rest '() #f #f (finish)))
           (else (loop rest (cons char token) #t quoting args)))))))

;; (values ARGV #f) or (values #f MESSAGE) for COMMAND run with TEXT, what was
;; typed after the action prefix.
(define (command-invocation command text)
  (let* ((argv (get command 'command))
         (line (string-trim-both text))
         (space (string-index line char-whitespace?))
         (head (if space (substring line 0 space) line))
         (tail (if space (string-trim (substring line space) char-whitespace?) "")))
    (cond
     ((or (string-null? line) (not (member (string-downcase head) (command-aliases command)))
          (string-null? tail))
      (values argv #f))
     ((not (and (get command 'accept-args) (supports-arguments? command)))
      (values #f "This command does not accept extra arguments. Remove them or enable arguments in Launcher settings."))
     (else
      (call-with-values (lambda () (parse-arguments tail))
        (lambda (args problem)
          (cond (problem (values #f problem))
                ((any (lambda (arg) (string-index arg #\nul)) args)
                 (values #f "Arguments cannot contain a null character."))
                (else (values (append argv args) #f)))))))))

(define session-verbs
  '("logout" "suspend" "suspendthenhibernate" "suspend-then-hibernate"
    "suspend_then_hibernate" "hibernate" "poweroff" "reboot" "lock" "lock-session"
    "lock_session" "locksession"))

(define (canonical-verb verb)
  (cond ((member verb '("lock" "lock-session" "lock_session" "locksession")) "lock")
        ((member verb '("suspendthenhibernate" "suspend-then-hibernate" "suspend_then_hibernate"))
         "suspend-then-hibernate")
        (else verb)))

;; The session action ARGV stands for, or #f.
(define (session-verb argv)
  (let ((known (lambda (word)
                 (let ((verb (string-downcase word)))
                   (and (member verb session-verbs) (canonical-verb verb))))))
    (cond ((= (length argv) 1) (known (car argv)))
          ((and (= (length argv) 2) (member (car argv) '("loginctl" "systemctl")))
           (known (cadr argv)))
          ((equal? argv '("loginctl" "terminate-user" "")) "logout")
          (else #f))))

(define (request argv)
  (list 'request `(("type" . "command") ("argv" . ,(list->vector argv)))))

(define (shell-command? argv)
  (and (pair? argv) (pair? (cdr argv))
       (equal? (action-executable argv) "burl")
       (equal? (cadr argv) "shell")))

(define* (command-effect command argument-text #:key (prefix ">"))
  (call-with-values (lambda () (command-invocation command argument-text))
    (lambda (argv problem)
      (cond
       (problem (list 'error problem))
       ((and (equal? (car argv) "autocomplete") (pair? (cdr argv)))
        (list 'set-text (string-append prefix (cadr argv) " ")))
       ((and (equal? (car argv) "setText") (pair? (cdr argv)))
        (list 'set-text (cadr argv)))
       ((and (equal? (car argv) "setMode") (pair? (cdr argv)))
        (if (member (cadr argv) '("light" "dark"))
            (request (list "burl" "scheme" "set" "--mode" (cadr argv)))
            (list 'error "Unknown scheme mode.")))
       ((shell-command? argv)
        (match (shell-plan (cddr argv))
          (#f (list 'error "Unknown shell command."))
          (('set-text text) (list 'set-text text))
          (_ (request argv))))
       (else (request argv))))))

(define (option-value? value)
  (and (not (string-null? value)) (not (string-prefix? "-" value))))

(define (scheme-set? argv)
  (and (>= (length argv) 5)
       (equal? (take argv 3) '("burl" "scheme" "set"))
       (let loop ((rest (drop argv 3)))
         (or (null? rest)
             (and (member (car rest) '("--name" "--flavour" "--mode" "--variant"))
                  (pair? (cdr rest)) (option-value? (cadr rest))
                  (loop (cddr rest)))))))

;; Whether the worker may run ARGV: a configured action, with extra arguments
;; only where it takes them, or a scheme change.
(define (allowed-command? settings argv)
  (and (pair? argv)
       (every (lambda (arg) (and (string? arg) (not (string-index arg #\nul)))) argv)
       (or (scheme-set? argv)
           (any (lambda (command)
                  (let ((configured (get command 'command)))
                    (or (equal? configured argv)
                        (and (get command 'accept-args)
                             (supports-arguments? command)
                             (> (length argv) (length configured))
                             (equal? configured (take argv (length configured)))))))
                (available settings)))))

(define (field object key) (and (pair? object) (assoc-ref object key)))

(define (scheme-command name description icon . argv)
  `((name . ,name) (description . ,description) (icon . ,icon) (command . ,argv)
    (keyword . ,name) (accept-args . #f) (enabled . #t) (dangerous . #f)))

;; The choices of the `scheme` or `variant` list, from the worker's schemes
;; message, filtered by the rest of the query.
(define (scheme-commands catalog query)
  (let* ((wanted (words (string-downcase (query-text query))))
         (wanted? (lambda (label)
                    (every (lambda (word) (string-contains (string-downcase label) word)) wanted)))
         (current (field catalog "current"))
         (items (lambda (key)
                  (let ((value (field catalog key)))
                    (if (vector? value) (vector->list value) '())))))
    (case (query-mode query)
      ((scheme)
       (filter-map
        (lambda (entry)
          (let ((name (field entry "name")) (flavour (field entry "flavour")))
            (and (string? name) (string? flavour)
                 (wanted? (string-append name " " flavour))
                 (scheme-command
                  (if (equal? flavour "default") name (string-append name " " flavour))
                  (if (and (equal? name (field current "name"))
                           (equal? flavour (field current "flavour")))
                      "Current scheme"
                      "Colour scheme")
                  "palette"
                  "burl" "scheme" "set" "--name" name "--flavour" flavour))))
        (items "entries")))
      ((variant)
       (filter-map
        (lambda (variant)
          (and (string? variant) (wanted? variant)
               (scheme-command variant
                               (if (equal? variant (field current "variant"))
                                   "Current variant"
                                   "Scheme variant")
                               "colors"
                               "burl" "scheme" "set" "--variant" variant)))
        (items "variants")))
      (else '()))))
