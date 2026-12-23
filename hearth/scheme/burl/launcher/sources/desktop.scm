(define-module (burl launcher sources desktop)
  #:use-module (burl launcher sources node)
  #:use-module (burl launcher sources steam)
  #:use-module (ice-9 regex)
  #:use-module (srfi srfi-1)
  #:use-module (srfi srfi-13)
  #:export (app-items app-results window-results collect-apps collect-windows
            primary-category listed?))

(define max-apps 250)

;; A list entry anchored as ^...$ is a regular expression, any other an exact id.
(define (listed? patterns id)
  (any (lambda (pattern)
         (if (and (string-prefix? "^" pattern) (string-suffix? "$" pattern))
             (false-if-exception
              (regexp-exec (make-regexp pattern regexp/extended) id))
             (string=? pattern id)))
       patterns))

(define (strings object key)
  (filter string? (list-field object key)))

(define (primary-category app)
  (let ((categories (strings app "categories")))
    (and (pair? categories) (not (string-null? (car categories))) (car categories))))

(define steam-shortcut (make-regexp "^steam_app_([0-9]+)(\\.desktop)?$" regexp/extended))

(define (shortcut-of app games)
  (let ((match (regexp-exec steam-shortcut (text-field app "id"))))
    (and match
         (any (lambda (game) (equal? (field game "appid") (match:substring match 1))) games))))

(define (app-item app)
  (let* ((id (text-field app "id"))
         (name (text-field app "name"))
         (icon (text-field app "icon"))
         (node-key (node-id (string-append "app:" id))))
    (make-item
     (make-node node-key "app" name
                #:score-text (list (text-field app "generic_name")
                                   (string-join (strings app "keywords") " ")
                                   (text-field app "comment"))
                #:data `(("categories" . ,(list->vector (strings app "categories")))
                         ("details" . ,(vector (text-field app "comment")
                                               (text-field app "generic_name")))))
     `(("kind" . "app") ("id" . ,id) ("token" . ,(text-field app "token")))
     (and (not (string-null? icon)) (cons 'icon icon)))))

(define (category-item name)
  (make-item (make-node (node-id (string-append "category:" name)) "category" name)
             `(("kind" . "category") ("label" . ,name))
             #f))

(define (game-item game)
  (let ((id (field game "appid")))
    (make-item (make-node (string-append "steam:" id) "steam" (field game "name")
                          #:score-text (list id))
               `(("kind" . "steam") ("appid" . ,id))
               (and (field game "image") (cons 'cover (field game "image"))))))

(define (category-edge item category)
  (cons (field (item-node item) "id") (node-id (string-append "category:" category))))

;; APPS as hearth-desktop lists them and GAMES from the Steam library.
(define (app-results apps games settings)
  (let* ((hidden (or (assq-ref settings 'hidden) '()))
         (favourites (or (assq-ref settings 'favourites) '()))
         (kept (remove (lambda (app)
                         (or (string-null? (text-field app "id"))
                             (listed? hidden (text-field app "id"))
                             (shortcut-of app games)))
                       apps))
         (favourite? (lambda (app) (listed? favourites (text-field app "id"))))
         (ordered (take-most (append (filter favourite? kept) (remove favourite? kept)) max-apps))
         (items (map app-item ordered))
         (categories (delete-duplicates
                      (append (filter-map primary-category ordered)
                              (if (pair? games) '("Game") '())))))
    (make-result
     (append items (map category-item categories) (map game-item games))
     (append (filter-map (lambda (app item)
                           (let ((category (primary-category app)))
                             (and category (category-edge item category))))
                         ordered items)
             (map (lambda (game) (category-edge (game-item game) "Game")) games)))))

(define (app-items result)
  (filter (lambda (item) (equal? (field (item-node item) "kind") "app")) (result-items result)))

(define (installed-games host)
  (or (false-if-exception
       (call-with-values
           (lambda () (steam-roots (lambda (name) (host-env host name)) (host-home host)))
         (lambda (roots sandbox) (scan-steam roots (host-home host) sandbox))))
      '()))

(define (collect-apps host done)
  (let ((games (installed-games host)))
    (host-request
     host 'desktop '(("type" . "list_apps"))
     (lambda (reply)
       (let ((ok? (and reply (eq? #t (field reply "ok")))))
         (done "apps"
               (if ok?
                   (app-results (list-field (field reply "result") "apps") games
                                (host-settings host))
                   (let ((games-only (app-results '() games (host-settings host))))
                     (make-result (result-items games-only) (result-edges games-only)
                                  #:status "unavailable"
                                  #:error "The application list is unavailable"))))))
     #:timeout-ms 8000)))

;;; Windows, workspaces and monitors

(define (number->text value)
  (if (and (real? value) (integer? value))
      (number->string (inexact->exact value))
      "?"))

(define (monitor-item monitor)
  (let ((name (text-field monitor "name")))
    (and (not (string-null? name))
         (let ((rate (field monitor "refreshRate")))
           (make-item
            (make-node (node-id (string-append "monitor:" name)) "monitor" name
                       #:data `(("details" . ,(vector (format #f "~ax~a@~a"
                                                              (number->text (field monitor "width"))
                                                              (number->text (field monitor "height"))
                                                              (if (real? rate)
                                                                  (inexact->exact (round rate))
                                                                  0))))))
            '(("kind" . "monitor"))
            #f)))))

(define (workspace-name workspace)
  (let ((name (text-field workspace "name")))
    (if (string-null? name) (number->text (field workspace "id")) name)))

(define (workspace-item workspace)
  (let ((name (workspace-name workspace)))
    (make-item
     (make-node (node-id (string-append "workspace:" name)) "workspace" name
                #:data `(("details" . ,(vector (text-field workspace "monitor")))))
     `(("kind" . "workspace") ("name" . ,name))
     #f)))

(define (window-key window)
  (node-id (string-append "client:" (text-field window "address"))))

(define (window-item instance window)
  (let* ((title (text-field window "title"))
         (class (text-field window "class"))
         (workspace (text-field window "workspace")))
    (make-item
     (make-node (window-key window) "client"
                (cond ((not (string-null? title)) title)
                      ((not (string-null? class)) class)
                      (else "(window)"))
                #:data `(("details" . ,(vector class))
                         ("workspace" . ,workspace)))
     `(("kind" . "client") ("instance" . ,instance) ("address" . ,(text-field window "address"))
       ("pid" . ,(field window "pid")))
     #f)))

;; Windows of one class hang off the first of them, and every window off its
;; workspace.
(define (window-edges windows)
  (let loop ((rest windows) (hubs '()) (edges '()))
    (if (null? rest)
        (reverse edges)
        (let* ((window (car rest))
               (class (text-field window "class"))
               (workspace (text-field window "workspace"))
               (key (window-key window))
               (hub (and (not (string-null? class)) (assoc-ref hubs class)))
               (edges (if hub (cons (cons key hub) edges) edges))
               (edges (if (string-null? workspace)
                          edges
                          (cons (cons key (node-id (string-append "workspace:" workspace)))
                                edges))))
          (loop (cdr rest)
                (if (or hub (string-null? class)) hubs (acons class key hubs))
                edges)))))

(define (window-results instance windows workspaces monitors)
  (make-result
   (append (filter-map monitor-item monitors)
           (map workspace-item workspaces)
           (map (lambda (window) (window-item instance window)) windows))
   (append (filter-map (lambda (workspace)
                         (let ((monitor (text-field workspace "monitor")))
                           (and (not (string-null? monitor))
                                (cons (node-id (string-append "workspace:"
                                                              (workspace-name workspace)))
                                      (node-id (string-append "monitor:" monitor))))))
                       workspaces)
           (window-edges windows))))

(define (collect-windows host done)
  (let ((listed (lambda (query)
                  (let ((value (false-if-exception (host-hypr host query))))
                    (if (vector? value) (take-most (vector->list value) 64) '())))))
    (host-request
     host 'desktop '(("type" . "list_windows"))
     (lambda (reply)
       (done "windows"
             (if (and reply (eq? #t (field reply "ok")))
                 (let ((result (field reply "result")))
                   (window-results (text-field result "instance")
                                   (list-field result "windows")
                                   (listed "workspaces")
                                   (listed "monitors")))
                 (unavailable "The window list is unavailable")))))))
