(define-module (burl settings apps)
  #:declarative? #f
  #:use-module (burl panel-kit)
  #:use-module (burl panel-view)
  #:use-module (burl settings kit)
  #:use-module (burl settings rows)
  #:use-module (hearth components)
  #:use-module (hearth view)
  #:use-module (ice-9 match)
  #:use-module (ice-9 regex)
  #:use-module (srfi srfi-1)
  #:use-module (srfi srfi-9)
  #:use-module (srfi srfi-13)
  #:export (page-id page-title page-icon make-page page-nodes page-activate! page-input!
            page-message! page-worker-specs page-show! page-subtitle page-back!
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
  (%make-apps context drawing view open selected apps offset status requested? serial pending icons)
  apps-page?
  (context context)
  (drawing drawing)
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
  (%make-apps context (make-panel-view) 'main #f #f '() 0 "Loading applications…" #f 0 '()
              (make-hash-table)))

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

(define (find-app model id)
  (find (lambda (app) (equal? (app-id app) id)) (apps model)))

(define (choose! model kind id)
  (let ((context (context model)))
    (context-set! context (list "general" "apps" (string-append kind "Desktop")) id)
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

(define (turn! model direction)
  (let ((next (+ (offset model) (* direction per-page))))
    (and (< -1 next (length (listed model)))
         (begin (set-offset! model next) #t))))

(define (perform model send!)
  (lambda (action _message)
    (let ((changed
           (match action
             (('menu kind)
              (set-open! model (and (not (equal? (open model) kind)) kind))
              (set-offset! model 0)
              #t)
             ('all (go! model 'all) #t)
             ('previous (turn! model -1))
             ('next (turn! model 1))
             ('favourite (toggle-list! model "favouriteApps" (favourites model)))
             ('hidden (toggle-list! model "hiddenApps" (hidden model)))
             (('choose kind id) (choose! model kind id) #t)
             (('show id)
              (let ((app (find-app model id)))
                (and app
                     (begin (set-selected! model app)
                            (set-view! model 'info)
                            #t)))))))
      (when changed (request-icons! model send!))
      changed)))

(define (page-activate! model key send!)
  (panel-view-event! (drawing model) key (perform model send!)))

(define (page-input! model message _send!)
  (and (open model)
       (equal? (kit-field-of message "event") "keypress")
       (equal? (kit-field-of message "name") "Escape")
       (begin (set-open! model #f) (set-offset! model 0) #t)))

;;; View

(define (initial name)
  (if (string-null? name) "?" (string-upcase (substring name 0 1))))

;; The entry's icon, its initial until there is one, or a folder for the desktop default.
(define (app-picture model app)
  (let ((icon (and app (hash-ref (icons model) (app-id app)))))
    (cond ((pair? icon) (image icon #:width 32 #:height 32 #:shrink 0))
          (app (text (initial (app-name app)) #:size 'large #:width 32 #:shrink 0))
          (else #f))))

(define (app-item model app action . trailing)
  (apply form-item (if app (app-name app) "Desktop default") action
         #:detail (and app (app-comment app))
         #:picture (app-picture model app)
         #:glyph (and (not app) "folder")
         trailing))

(define (heart model app)
  (and app (matches-list? (favourites model) (app-id app))
       (icon "favorite" #:filled #t #:tone 'primary)))

(define (entry-rows model action . trailing)
  (let ((items (listed model)))
    (list
     (map (lambda (app)
            (apply app-item model app (action (if app (app-id app) ""))
                   (heart model app) trailing))
          (slice items (offset model)))
     (pager (quotient (offset model) per-page) (ceiling-quotient (length items) per-page)
            'previous 'next))))

(define (preference-rows model entry)
  (match entry
    ((kind label glyph default)
     (let ((open? (equal? (open model) kind)))
       (list
        (form-item label (list 'menu kind)
                   #:glyph glyph
                   #:detail (app-label (preference-id model kind)
                                       (preference-command model kind default)
                                       (apps model))
                   #:selected? open?
                   (icon "expand_more" #:tone 'text-muted))
        (and open? (entry-rows model (lambda (id) (list 'choose kind id)))))))))

(define (main-view model)
  (list
   (section "Burl launch preferences" #:first? #t)
   (map (lambda (entry) (preference-rows model entry)) preferences)
   (note (string-append "Used by Burl actions only. Desktop default follows your "
                        "system’s file associations; keyboard shortcuts are "
                        "configured separately."))
   (section "Library")
   (form-link "apps" "All apps" 'all #:detail "Browse installed apps, set favourites and hidden")))

(define (info-view model)
  (define app (selected model))
  (define id (app-id app))
  (define (toggle action label filters free taken)
    (let ((fixed? (regex-matched? filters id)))
      (form-toggle label (matches-list? filters id) (and (not fixed?) action)
                   #:detail (if fixed? taken free))))
  (list
   (form-item (app-name app) #f #:detail (app-comment app) #:picture (app-picture model app))
   (section "Launcher")
   (toggle 'favourite "Favourite" (favourites model) "Pin to the top of the launcher"
           "Matched by a regex in favouriteApps — edit the config file to change")
   (toggle 'hidden "Hidden" (hidden model) "Hide from the launcher"
           "Matched by a regex in hiddenApps — edit the config file to change")
   (section "Details")
   (form-info "App ID" id)
   (form-info "Command" (string-join (app-command app) " "))))

(define (page-nodes model)
  (page-view-nodes!
   (drawing model) page-id
   (form
    #:gap 4
    (and (status model) (note (status model)))
    (case (view model)
      ((all) (entry-rows model (lambda (id) (list 'show id))
                         (icon "chevron_right" #:tone 'text-muted)))
      ((info) (info-view model))
      (else (main-view model))))))
