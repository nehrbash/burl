(define-module (burl settings apps)
  #:declarative? #f
  #:use-module (burl settings kit)
  #:use-module (burl panel-kit)
  #:use-module (ice-9 regex)
  #:use-module (srfi srfi-1)
  #:use-module (srfi srfi-9)
  #:use-module (srfi srfi-13)
  #:export (page-id page-title page-icon make-page page-nodes page-activate! page-input!
            page-tick! page-message! page-worker-specs page-show! page-subtitle page-back!
            parse-arguments format-arguments exec-command supports-terminal?
            app-label matches-list? regex-matched? toggle-member))

(define page-id "apps")
(define page-title "Apps")
(define page-icon "apps")

(define worker "settings-desktop")
(define per-page 12)
(define max-icon-requests 4)
(define icon-side 32)

;;; Command lines

;; (ARGUMENTS . #f) or (#f . ERROR); quoting as a shell would, nothing expanded.
(define (parse-arguments text)
  (let loop ((i 0) (token '()) (open #f) (started? #f) (arguments '()))
    (define (finish)
      (reverse (if started? (cons (list->string (reverse token)) arguments) arguments)))
    (if (>= i (string-length text))
        (cond ((eqv? open #\') (cons #f "Close the single quote before running."))
              (open (cons #f "Close the double quote before running."))
              (else (cons (finish) #f)))
        (let ((char (string-ref text i)))
          (cond
           ((and (char=? char #\\) (not (eqv? open #\')))
            (if (= (+ i 1) (string-length text))
                (cons #f "Finish the escape or remove the trailing backslash.")
                (let* ((next (string-ref text (+ i 1)))
                       (token (if (and (eqv? open #\")
                                       (not (memv next '(#\" #\\ #\$ #\` #\newline))))
                                  (cons #\\ token)
                                  token)))
                  (loop (+ i 2) (if (char=? next #\newline) token (cons next token))
                        open #t arguments))))
           (open
            (if (char=? char open)
                (loop (+ i 1) token #f started? arguments)
                (loop (+ i 1) (cons char token) open started? arguments)))
           ((memv char '(#\' #\")) (loop (+ i 1) token char #t arguments))
           ((char-whitespace? char)
            (loop (+ i 1) '() #f #f
                  (if started? (cons (list->string (reverse token)) arguments) arguments)))
           (else (loop (+ i 1) (cons char token) #f #t arguments)))))))

(define (plain-argument? text)
  (and (not (string-null? text))
       (string-every (lambda (c)
                       (or (and (char<? c #\delete) (or (char-alphabetic? c) (char-numeric? c)))
                           (memv c (string->list "_./:@%+=,-"))))
                     text)))

(define (format-arguments arguments)
  (string-join
   (map (lambda (argument)
          (if (plain-argument? argument)
              argument
              (string-append "'" (string-join (string-split argument #\') "'\\''") "'")))
        arguments)
   " "))

;; A desktop entry's Exec line without its field codes.
(define (exec-command exec)
  (let ((parsed (and (string? exec) (car (parse-arguments exec)))))
    (filter (lambda (argument)
              (not (and (= (string-length argument) 2) (string-prefix? "%" argument))))
            (or parsed '()))))

(define (executable command)
  (if (pair? command) (basename (car command)) ""))

(define (supports-terminal? command)
  (and (member (executable command)
               '("foot" "footclient" "alacritty" "kitty" "konsole" "xterm" "uxterm" "urxvt"
                 "rxvt" "st" "ghostty" "x-terminal-emulator" "gnome-terminal" "kgx" "ptyxis"
                 "xfce4-terminal"))
       #t))

;;; Entries

(define (text-of app key)
  (let ((value (kit-field-of app key))) (if (string? value) value "")))

(define (app-id app) (text-of app "id"))
(define (app-name app) (text-of app "name"))
(define (app-comment app)
  (let ((comment (text-of app "comment")))
    (if (string-null? comment) (text-of app "generic_name") comment)))
(define (app-command app) (exec-command (text-of app "exec_string")))

;; The one entry a command stored by an older configuration names, or #f.
(define (legacy-entry command apps)
  (and (pair? command)
       (let* ((program (car command))
              (by-name? (or (not (string-index program #\/))
                            (string-prefix? "/gnu/store/" program)))
              (matches
               (filter (lambda (app)
                         (let ((other (app-command app)))
                           (and (pair? other)
                                (or (equal? (car other) program)
                                    (and by-name? (equal? (executable other)
                                                          (executable command))))
                                (equal? (cdr other) (cdr command)))))
                       apps)))
         (and (= (length matches) 1) (car matches)))))

;; What the launch preference shows, from its desktop ID and legacy command.
(define (app-label id command apps)
  (cond ((and (string? id) (not (string-null? id)))
         (let ((app (find (lambda (app) (equal? (app-id app) id)) apps)))
           (if app (app-name app) (string-append "Unavailable: " id))))
        ((pair? command)
         (let ((app (legacy-entry command apps)))
           (if app (app-name app) (string-join command " "))))
        (else "Desktop default")))

(define (regex-entry? filter)
  (and (string-prefix? "^" filter) (string-suffix? "$" filter)))

(define (regex-matched? filters id)
  (any (lambda (filter)
         (and (regex-entry? filter)
              (false-if-exception (and (string-match filter id) #t))))
       filters))

(define (matches-list? filters id)
  (or (and (member id filters) #t) (regex-matched? filters id)))

(define (toggle-member items id)
  (if (member id items) (delete id items) (append items (list id))))

(define (string-list value)
  (cond ((vector? value) (filter string? (vector->list value)))
        (else '())))

;;; Model

(define preferences
  '(("terminal" "Terminal" "terminal" ("alacritty"))
    ("playback" "Media playback" "play_circle" ())
    ("explorer" "File manager" "folder" ())))

(define-record-type <apps-page>
  (%make-apps context view open selected apps offset status requested? serial pending icons)
  apps-page?
  (context context)
  (view view set-view!)
  (open open set-open!)
  (selected selected set-selected!)
  (apps apps set-apps!)
  (offset offset set-offset!)
  (status status set-status!)
  (requested? requested? set-requested!)
  (serial serial set-serial!)
  (pending pending set-pending!)
  (icons icons))

(define (make-page context)
  (%make-apps context 'main #f #f '() 0 "Loading applications…" #f 0 '() (make-hash-table)))

(define (page-worker-specs _model)
  (list (panel-worker worker "hearth-desktop" #())))

(define (setting model . path)
  (context-setting (context model) path #f))

(define (favourites model) (string-list (setting model "launcher" "favouriteApps")))
(define (hidden model) (string-list (setting model "launcher" "hiddenApps")))

(define (preference-command model kind default)
  (let ((value (setting model "general" "apps" kind)))
    (if (vector? value) (string-list value) default)))

(define (preference-id model kind)
  (let ((value (setting model "general" "apps" (string-append kind "Desktop"))))
    (if (string? value) value "")))

(define (by-name a b) (string-ci<? (app-name a) (app-name b)))

;; Entries a preference offers, favourites first; #f stands for the desktop default.
(define (choices model kind)
  (let* ((usable (if (equal? kind "terminal")
                     (filter (lambda (app) (supports-terminal? (app-command app))) (apps model))
                     (apps model)))
         (favourite? (lambda (app) (matches-list? (favourites model) (app-id app))))
         (sorted (append (sort (filter favourite? usable) by-name)
                         (sort (remove favourite? usable) by-name))))
    (if (equal? kind "terminal") sorted (cons #f sorted))))

(define (slice items start)
  (let ((start (min start (max 0 (- (length items) 1)))))
    (take (drop items start) (min per-page (- (length items) start)))))

;; Every entry the open view lists, before paging.
(define (listed model)
  (cond ((eq? (view model) 'all) (sort (apps model) by-name))
        ((open model) (choices model (open model)))
        (else '())))

(define (visible model)
  (cond ((eq? (view model) 'info) (if (selected model) (list (selected model)) '()))
        (else (filter identity (slice (listed model) (offset model))))))

;;; Worker

(define (next-id! model)
  (set-serial! model (+ 1 (serial model)))
  (format #f "settings-apps-~a" (serial model)))

(define (request-icons! model send!)
  (for-each
   (lambda (app)
     (let ((id (app-id app)))
       (when (and (< (length (pending model)) max-icon-requests)
                  (not (hash-ref (icons model) id)))
         (let ((request (next-id! model)))
           (hash-set! (icons model) id 'loading)
           (set-pending! model (acons request id (pending model)))
           (send! worker `((type . "get_app_icon") (request_id . ,request)
                           (id . ,id) (token . ,(text-of app "token"))))))))
   (visible model)))

(define (page-show! model send!)
  (unless (requested? model)
    (set-requested! model #t)
    (send! worker `((type . "list_apps") (request_id . ,(next-id! model))))))

;; The renderer's image budget holds far fewer 64px icons than a page shows.
(define (shrink icon)
  (let ((width (kit-field-of icon "width"))
        (height (kit-field-of icon "height"))
        (rgba (kit-field-of icon "rgba")))
    (and (exact-integer? width) (exact-integer? height) (vector? rgba)
         (<= 1 width 256) (<= 1 height 256)
         (= (vector-length rgba) (* 4 width height))
         (let* ((w (min width icon-side))
                (h (min height icon-side))
                (out (make-vector (* 4 w h) 0)))
           (do ((y 0 (+ y 1))) ((= y h))
             (do ((x 0 (+ x 1))) ((= x w))
               (vector-move-left!
                rgba (* 4 (+ (* (quotient (* y height) h) width) (quotient (* x width) w)))
                (+ 4 (* 4 (+ (* (quotient (* y height) h) width) (quotient (* x width) w))))
                out (* 4 (+ (* y w) x)))))
           `((width . ,w) (height . ,h) (rgba . ,out))))))

(define (page-message! model from message send!)
  (and
   (equal? from worker)
   (let* ((request (kit-field-of message "request_id"))
          (result (kit-field-of message "result"))
          (ok? (eq? #t (kit-field-of message "ok")))
          (icon-for (and request (assoc-ref (pending model) request))))
     (cond
      ((equal? (kit-field-of message "type") "unavailable")
       (set-status! model "Application service unavailable")
       (set-pending! model '())
       #t)
      (icon-for
       (set-pending! model (alist-delete request (pending model)))
       (hash-set! (icons model) icon-for
                  (or (and ok? (shrink (kit-field-of result "icon_data"))) 'none))
       (request-icons! model send!)
       #t)
      (else
       ;; The panels page shares this worker and asks for its own list.
       (let ((found (and ok? request (string-prefix? "settings-apps-" request)
                         (kit-field-of result "apps"))))
         (and (vector? found)
              (begin
                (set-apps! model (vector->list found))
                (set-status! model (and (eq? #t (kit-field-of result "truncated"))
                                        "Some applications are not listed"))
                (request-icons! model send!)
                #t))))))))

;;; Actions

(define (go! model next)
  (set-view! model next)
  (set-open! model #f)
  (set-offset! model 0))

(define (page-subtitle model)
  (case (view model) ((all) "All apps") ((info) "App info") (else #f)))

(define (page-back! model send!)
  (go! model (if (eq? (view model) 'info) 'all 'main))
  (request-icons! model send!))

(define (choose! model kind app)
  (let ((context (context model)))
    (context-set! context (list "general" "apps" (string-append kind "Desktop"))
                  (if app (app-id app) ""))
    (context-set! context (list "general" "apps" kind) #())
    (set-open! model #f)
    (set-offset! model 0)))

(define (toggle-list! model key filters)
  (let ((app (selected model)))
    (and app
         (not (regex-matched? filters (app-id app)))
         (context-set! (context model) (list "launcher" key)
                       (list->vector (toggle-member filters (app-id app))))
         #t)))

(define (indexed items key prefix)
  (let ((index (kit-suffix key prefix)))
    (and index (< index (length items)) (cons index (list-ref items index)))))

(define (turn! model direction)
  (let ((next (+ (offset model) (* direction per-page))))
    (and (< -1 next (length (listed model)))
         (begin (set-offset! model next) #t))))

(define (page-activate! model key send!)
  (let ((changed
         (cond
          ((assoc key (map (lambda (p) (cons (string-append "apps-pref-" (car p)) (car p)))
                           preferences))
           => (lambda (entry)
                (set-open! model (and (not (equal? (open model) (cdr entry))) (cdr entry)))
                (set-offset! model 0)
                #t))
          ((equal? key "apps-all") (go! model 'all) #t)
          ((equal? key "apps-previous") (turn! model -1))
          ((equal? key "apps-next") (turn! model 1))
          ((equal? key "apps-favourite") (toggle-list! model "favouriteApps" (favourites model)))
          ((equal? key "apps-hidden") (toggle-list! model "hiddenApps" (hidden model)))
          ((and (open model) (indexed (listed model) key "apps-choice-"))
           => (lambda (entry) (choose! model (open model) (cdr entry)) #t))
          ((and (eq? (view model) 'all) (indexed (listed model) key "apps-entry-"))
           => (lambda (entry)
                (set-selected! model (cdr entry))
                (set-view! model 'info)
                #t))
          (else #f))))
    (when changed (request-icons! model send!))
    changed))

(define (page-input! model message _send!)
  (and (open model)
       (equal? (kit-field-of message "event") "keypress")
       (equal? (kit-field-of message "name") "Escape")
       (begin (set-open! model #f) (set-offset! model 0) #t)))
(define (page-tick! _model _now) #f)

;;; Nodes

(define (icon-of model app)
  (let ((image (and app (hash-ref (icons model) (app-id app)))))
    (and (pair? image) image)))

(define (initial name)
  (if (string-null? name) "?" (string-upcase (substring name 0 1))))

(define (app-row model key app trailing)
  (kit-item key (if app (app-name app) "Desktop default")
            #:subtext (and app (app-comment app))
            #:image (icon-of model app)
            #:icon (and (not app) "folder")
            #:letter (and app (initial (app-name app)))
            #:trailing trailing))

(define (heart key model app)
  (and app (matches-list? (favourites model) (app-id app))
       (kit-icon (string-append key "-heart") "favorite" #:filled? #t
                 #:color (kit-color "primary"))))

(define (pager model total)
  (and (> total per-page)
       (kit-button-row
        "apps-pager"
        (kit-button "apps-previous" "Previous" #:enabled? (> (offset model) 0))
        (kit-text "apps-page"
                  (format #f "~a–~a of ~a" (+ 1 (offset model))
                          (min total (+ (offset model) per-page)) total)
                  #:color (kit-color "onSurfaceVariant"))
        (kit-button "apps-next" "Next" #:enabled? (< (+ (offset model) per-page) total)))))

(define (entry-rows model prefix items)
  (map (lambda (app index)
         (let ((key (format #f "~a~a" prefix index)))
           (app-row model key app
                    (filter identity
                            (list (heart key model app)
                                  (and (eq? (view model) 'all)
                                       (kit-icon (string-append key "-chevron")
                                                 "chevron_right")))))))
       (slice items (offset model))
       (iota (length (slice items (offset model))) (offset model))))

(define (preference-nodes model entry)
  (let* ((kind (car entry))
         (label (cadr entry))
         (key (string-append "apps-pref-" kind))
         (open? (equal? (open model) kind)))
    (cons
     (kit-item key label
               #:icon (caddr entry)
               #:subtext (app-label (preference-id model kind)
                                    (preference-command model kind (cadddr entry))
                                    (apps model))
               #:trailing (list (kit-icon (string-append key "-arrow") "expand_more"))
               #:selected? open?)
     (if open?
         (append (entry-rows model "apps-choice-" (listed model))
                 (list (pager model (length (listed model)))))
         '()))))

(define (main-nodes model)
  (append
   (list (kit-section "apps-preferences" "Burl launch preferences" #:first? #t))
   (append-map (lambda (entry) (preference-nodes model entry)) preferences)
   (list (kit-note "apps-explain"
                   (string-append "Used by Burl actions only. Desktop default follows your "
                                  "system’s file associations; keyboard shortcuts are "
                                  "configured separately."))
         (kit-section "apps-library" "Library")
         (kit-nav "apps-all" "apps" "All apps"
                  #:status "Browse installed apps, set favourites and hidden"))))

(define (all-nodes model)
  (append (entry-rows model "apps-entry-" (listed model))
          (list (pager model (length (listed model))))))

(define (info-nodes model)
  (let* ((app (selected model))
         (id (app-id app))
         (toggle (lambda (key label filters free taken)
                   (let ((fixed? (regex-matched? filters id)))
                     (kit-toggle key label (matches-list? filters id)
                                 #:subtext (if fixed? taken free)
                                 #:enabled? (not fixed?))))))
    (list
     (kit-item "apps-info-head" (app-name app)
               #:subtext (app-comment app)
               #:image (icon-of model app)
               #:letter (initial (app-name app))
               #:input? #f)
     (kit-section "apps-launcher" "Launcher")
     (toggle "apps-favourite" "Favourite" (favourites model) "Pin to the top of the launcher"
             "Matched by a regex in favouriteApps — edit the config file to change")
     (toggle "apps-hidden" "Hidden" (hidden model) "Hide from the launcher"
             "Matched by a regex in hiddenApps — edit the config file to change")
     (kit-section "apps-details" "Details")
     (kit-info "apps-info-id" "App ID" id)
     (kit-info "apps-info-command" "Command" (string-join (app-command app) " ")))))

(define (page-nodes model)
  (apply kit-column "apps-page-body" `((width . ,(kit-width)) (gap . 4) (shrink . 0))
         (and (status model) (kit-note "apps-status" (status model)))
         (case (view model)
           ((all) (all-nodes model))
           ((info) (info-nodes model))
           (else (main-nodes model)))))
