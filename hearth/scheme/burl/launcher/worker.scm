(define-module (burl launcher worker)
  #:use-module (burl hypr-ipc)
  #:use-module (burl schemes)
  #:use-module (burl launcher children)
  #:use-module (burl launcher commands)
  #:use-module (burl launcher images)
  #:use-module (burl launcher settings)
  #:use-module (burl launcher sources node)
  #:use-module (burl launcher sources clipboard)
  #:use-module (burl launcher sources desktop)
  #:use-module (burl launcher sources emacs)
  #:use-module (burl launcher sources emoji)
  #:use-module (burl launcher sources files)
  #:use-module (burl launcher sources mail)
  #:use-module (burl launcher sources calendar)
  #:use-module (burl launcher sources spotify)
  #:use-module (burl launcher sources wallpapers)
  #:use-module (burl launcher sources web)
  #:use-module ((burl settings store) #:select (clear-video-wallpaper!))
  #:use-module (json)
  #:use-module (rnrs bytevectors)
  #:use-module (ice-9 binary-ports)
  #:use-module (ice-9 iconv)
  #:use-module (ice-9 match)
  #:use-module (srfi srfi-1)
  #:use-module (srfi srfi-9)
  #:use-module (srfi srfi-13)
  #:export (make-worker worker-start! worker-handle! worker-images!
            activation-plan bounded-message bounded-nodes-message published-sources
            run-launcher-worker))

(define max-line-out 524288)
(define max-line-in 16384)
(define ready-timeout-ms 8000)
(define zen "class:app.zen_browser.zen")

(define local-sources
  '("apps" "windows" "roam" "recents" "bookmarks" "wallpapers" "mail" "cal" "webbm" "webhist"
    "tabs"))

(define published-sources (append local-sources '("spotify" "files" "emoji" "clip")))

;;; Messages

(define (encoded-size message)
  (bytevector-length (string->utf8 (scm->json-string message))))

(define (nodes-message source revision status error nodes edges extra)
  (append
   `(("type" . "nodes") ("source" . ,source) ("rev" . ,revision) ("status" . ,status)
     ("error" . ,(or error 'null))
     ("nodes" . ,(list->vector nodes))
     ("edges" . ,(list->vector (map (lambda (edge) (vector (car edge) (cdr edge))) edges))))
   extra))

;; (BUILD NODES EDGES) with trailing nodes, and their edges, dropped until the line fits.
(define (bounded-message build nodes edges)
  (let loop ((nodes nodes) (edges edges))
    (let ((message (build nodes edges)))
      (if (or (null? nodes) (< (encoded-size message) max-line-out))
          message
          (let* ((keep (quotient (* 3 (length nodes)) 4))
                 (dropped (make-hash-table)))
            (for-each (lambda (node) (hash-set! dropped (field node "id") #t))
                      (drop nodes keep))
            (loop (take nodes keep)
                  (take-most (remove (lambda (edge)
                                       (or (hash-ref dropped (car edge))
                                           (hash-ref dropped (cdr edge))))
                                     edges)
                             (quotient (* 3 (length edges)) 4))))))))

(define (bounded-nodes-message source revision status error nodes edges extra)
  (bounded-message (lambda (nodes edges)
                     (nodes-message source revision status error nodes edges extra))
                   nodes edges))

;;; The worker

(define-record-type <worker>
  (%make-worker host emit results revisions pending ready? images files spotify)
  worker?
  (host worker-host)
  (emit worker-emit)
  ;; key -> <result>, for every node the panel may activate
  (results worker-results)
  (revisions worker-revisions)
  (pending worker-pending set-worker-pending!)
  (ready? worker-ready? set-worker-ready!)
  (images worker-images set-worker-images!)
  (files worker-files set-worker-files!)
  (spotify worker-spotify))

(define (emit! worker message)
  ((worker-emit worker) message))

(define* (result-reply id status close? set-text error #:optional (focus '()))
  `(("type" . "result") ("request_id" . ,id) ("status" . ,status) ("close" . ,close?)
    ("focus" . ,(list->vector focus))
    ("set_text" . ,(or set-text 'null)) ("error" . ,(or error 'null))))

(define* (make-worker host emit #:key images?)
  (let ((worker (%make-worker host emit (make-hash-table) (make-hash-table) '() #f #f #f
                              (make-spotify host))))
    (set-worker-files!
     worker
     (make-file-search
      host
      (lambda (request status message items)
        (unless (equal? status "loading")
          (hash-set! (worker-results worker) "files" (make-result items)))
        (emit! worker
               (bounded-message
                (lambda (nodes _)
                  `(("type" . "files") ("request_id" . ,request) ("status" . ,status)
                    ("message" . ,message) ("nodes" . ,(list->vector nodes))))
                (map (lambda (item) (decorate worker (item-node item))) items)
                '())))))
    (when images?
      (set-worker-images!
       worker (make-images host (lambda (batch) (worker-images! worker batch)))))
    worker))

;; Announces finished images, lists of (ID IMAGE HIRES-or-#f).
(define (worker-images! worker batch)
  (emit! worker `(("type" . "images")
                  ("items" . ,(list->vector
                               (map (lambda (entry)
                                      (vector (car entry) (cadr entry) (or (caddr entry) 'null)))
                                    batch))))))

;; The panel offers Emacs actions only where `data.emacs` says so.
(define (flag-emacs worker node)
  (if (host-emacs? (worker-host worker))
      (map (lambda (entry)
             (if (equal? (car entry) "data")
                 (cons* "data" '("emacs" . #t) (cdr entry))
                 entry))
           node)
      node))

(define (decorate worker node)
  (let ((images (worker-images worker))
        (node (flag-emacs worker node)))
    (if images
        (call-with-values (lambda () (images-lookup images (field node "id")))
          (lambda (image hires)
            (if image
                (map (lambda (entry)
                       (cond ((equal? (car entry) "image") (cons "image" image))
                             ((and (equal? (car entry) "hires") hires) (cons "hires" hires))
                             (else entry)))
                     node)
                node)))
        node)))

(define (image-priority kind)
  (cond ((equal? kind "app") 0)
        ((member kind '("steam" "client")) 1)
        ((equal? kind "wallpaper") 2)
        (else 3)))

(define (request-images! worker items)
  (let ((images (worker-images worker)))
    (when images
      (for-each (lambda (item)
                  (when (item-image item)
                    (images-request! images (field (item-node item) "id") (item-image item)
                                     (image-priority (field (item-node item) "kind")))))
                items))))

(define (announce-ready! worker)
  (unless (worker-ready? worker)
    (set-worker-ready! worker #t)
    (emit! worker '(("type" . "ready")))))

(define (settle! worker source)
  (when (member source (worker-pending worker))
    (set-worker-pending! worker (delete source (worker-pending worker)))
    (when (null? (worker-pending worker))
      (announce-ready! worker))))

(define* (publish! worker source result #:key (extra '()))
  (let ((revision (+ 1 (or (hash-ref (worker-revisions worker) source) 0))))
    (hash-set! (worker-revisions worker) source revision)
    (hash-set! (worker-results worker) source result)
    (emit! worker (bounded-nodes-message
                   source revision (result-status result) (result-error result)
                   (map (lambda (item) (decorate worker (item-node item))) (result-items result))
                   (result-edges result)
                   extra))
    (request-images! worker (result-items result))
    (settle! worker source)))

(define (guarded worker sources collect)
  (catch #t
    (lambda ()
      (collect (worker-host worker)
               (lambda (source result) (publish! worker source result))))
    (lambda (key . args)
      (format (current-error-port) "launcher: source ~a failed: ~a\n" (car sources) key)
      (for-each (lambda (source)
                  (publish! worker source (unavailable "This source failed")))
                sources))))

(define (worker-start! worker)
  (let ((host (worker-host worker)))
    (set-worker-pending! worker local-sources)
    (for-each (lambda (entry) (guarded worker (car entry) (cdr entry)))
              (list (cons '("apps") collect-apps)
                    (cons '("windows") collect-windows)
                    (cons '("roam") collect-roam)
                    (cons '("recents") collect-recents)
                    (cons '("bookmarks") collect-bookmarks)
                    (cons '("mail") collect-mail)
                    (cons '("wallpapers") collect-wallpapers)
                    (cons '("cal") collect-calendar)
                    (cons '("webbm" "webhist") collect-web)))
    ;; Decoding the session is the slowest local read, so it goes last.
    (host-after host 100 (lambda () (guarded worker '("tabs") collect-tabs)))
    (host-after host ready-timeout-ms (lambda () (announce-ready! worker)))
    (spotify-collect! (worker-spotify worker)
                      (lambda (source result) (publish! worker source result)))))

(define (find-item worker id)
  (any (lambda (result)
         (find (lambda (item) (equal? (field (item-node item) "id") id)) (result-items result)))
       (hash-map->list (lambda (key result) result) (worker-results worker))))

;;; Activation

(define (emacs-eval expression frame?)
  (append '("emacsclient") (if frame? '("-c" "-n") '("-n")) (list "-e" expression)))

(define (form head value)
  (string-append "(" head " " (elisp-string value) ")"))

(define (roam-form function id)
  (string-append "(" function " (org-roam-node-from-id " (elisp-string id) "))"))

(define (agenda-form file title)
  (string-append "(progn (find-file " (elisp-string file) ") (goto-char (point-min)) "
                 "(when (search-forward " (elisp-string title)
                 " nil t) (org-back-to-heading t) (org-show-entry)))"))

(define (web-url? url)
  (or (string-prefix-ci? "http://" url) (string-prefix-ci? "https://" url)))

(define (parent-directory path)
  (let ((slash (string-rindex path #\/)))
    (if slash (substring path 0 (+ slash 1)) path)))

(define (workspace-dispatch name)
  (and (not (string-null? name))
       (string-every (lambda (char)
                       (or (char-alphabetic? char) (char-numeric? char)
                           (and (memv char '(#\_ #\- #\. #\: #\space)) #t)))
                     name)
       (string-append "hl.dsp.focus({ workspace = \"name:" name "\" })")))

(define (window-address? address)
  (and (< 2 (string-length address) 24)
       (string-prefix? "0x" address)
       (string-every char-set:hex-digit address 2)))

;; The panel focuses, since it holds the keyboard until it leaves: (focus LUA LEGACY).
(define (focus-window window)
  (list 'focus (string-append "hl.dsp.focus({ window = \"" window "\" })")
        (string-append "focuswindow " window)))

;; What ACTION on an item does: (EFFECT . CLOSE?), with EFFECT a list headed by
;; its verb.  Pure; EXISTS? tells whether a path is there.
(define* (activation-plan target label action #:key emacs? (exists? file-exists?))
  (define kind (field target "kind"))
  (define (of key) (let ((value (field target key))) (if (string? value) value "")))
  (define (plan effect . keep-open) (cons effect (null? keep-open)))
  (define (reject message) (cons (list 'reject message) #f))
  (define (emacs argv)
    (if emacs? (plan (list 'emacs argv)) (reject "Emacs integration is off")))
  (define (evaluate expression)
    (emacs (emacs-eval expression #t)))
  (define (open-url url)
    (if (web-url? url) (plan (list 'detach (list "xdg-open" url))) (reject "Not a web address")))
  (define (open-path path)
    (if (and (string-prefix? "/" path) (exists? path))
        (plan (list 'detach (list "xdg-open" path)))
        (reject "The file is gone")))
  (define (copy value)
    (if (string-null? value)
        (reject "Nothing to copy")
        (plan (list 'detach (list "wl-copy" "--" value)))))
  (define (launch)
    (plan (list 'desktop `(("type" . "launch_app") ("id" . ,(of "id")) ("token" . ,(of "token"))))))
  (define (window type)
    (plan (list 'desktop `(("type" . ,type) ("instance" . ,(of "instance"))
                           ("address" . ,(of "address")) ("pid" . ,(field target "pid"))))))
  (define primary? (equal? action "primary"))
  (define (unsupported) (reject "Unknown action"))
  (cond
   ((equal? kind "app")
    (if (or primary? (equal? action "new-window")) (launch) (unsupported)))
   ((equal? kind "category")
    (if primary?
        (cons (list 'set-text (if (string-ci=? (of "label") "game")
                                  ">games "
                                  (string-append ">apps:" (of "label") " ")))
              #f)
        (unsupported)))
   ((equal? kind "steam")
    (if (and primary? (not (string-null? (of "appid")))
             (string-every (lambda (char) (char<=? #\0 char #\9)) (of "appid")))
        (plan (list 'detach (list "steam" "-applaunch" (of "appid"))))
        (unsupported)))
   ((equal? kind "wallpaper")
    (if primary? (plan (list 'wallpaper (of "path"))) (unsupported)))
   ((equal? kind "file")
    (cond (primary? (open-path (of "path")))
          ((equal? action "open-folder") (open-path (parent-directory (of "path"))))
          ((equal? action "copy-path") (copy (of "path")))
          ((and (equal? action "open-emacs") (string-prefix? "/" (of "path")))
           (emacs (list "emacsclient" "-n" (of "path"))))
          (else (unsupported))))
   ((equal? kind "recent")
    (let ((path (of "path")))
      (cond ((equal? action "copy-path") (copy path))
            ((not (string-prefix? "/" path)) (reject "Not a file path"))
            (primary? (emacs (list "emacsclient" "-n" path)))
            ((equal? action "other-window")
             (emacs (emacs-eval (form "find-file-other-window" path) #f)))
            ((equal? action "dired") (evaluate (form "dired" (parent-directory path))))
            ((equal? action "git-log")
             (evaluate (string-append "(progn (find-file " (elisp-string path)
                                      ") (magit-log-buffer-file))")))
            (else (unsupported)))))
   ((equal? kind "bookmark")
    (if primary? (evaluate (form "bookmark-jump" (of "name"))) (unsupported)))
   ((equal? kind "roam")
    (cond (primary? (evaluate (roam-form "org-roam-node-visit" (of "id"))))
          ((equal? action "other-window")
           (evaluate (roam-form "org-roam-node-open" (of "id"))))
          (else (unsupported))))
   ((equal? kind "project")
    (let ((root (of "root")))
      (cond (primary? (evaluate (form "project-switch-project" root)))
            ((equal? action "magit") (evaluate (form "magit-status" root)))
            ((equal? action "dired") (evaluate (form "dired" root)))
            ((equal? action "compile")
             (evaluate (string-append "(let ((default-directory " (elisp-string root)
                                      ")) (project-compile))")))
            (else (unsupported)))))
   ((equal? kind "mail")
    (cond ((or primary? (equal? action "mu4e"))
           (evaluate (form "mu4e-view-message-with-message-id" (of "id"))))
          ((equal? action "copy-sender") (copy (of "email")))
          (else (unsupported))))
   ((equal? kind "event")
    (cond ((equal? action "agenda") (evaluate "(org-agenda nil \"a\")"))
          ((and (or primary? (equal? action "goto")) (not (string-null? (of "title"))))
           (evaluate (agenda-form (of "file") (of "title"))))
          (else (unsupported))))
   ((equal? kind "monitor") (if primary? (plan '(nothing)) (unsupported)))
   ((equal? kind "workspace")
    (let ((dispatch (workspace-dispatch (of "name"))))
      (if (and primary? dispatch)
          (plan (list 'focus dispatch (string-append "workspace name:" (of "name"))))
          (unsupported))))
   ((equal? kind "client")
    (cond (primary? (if (window-address? (of "address"))
                        (plan (focus-window (string-append "address:" (of "address"))))
                        (reject "This window is gone")))
          ((equal? action "close-window") (window "close_window"))
          (else (unsupported))))
   ((equal? kind "webBookmark") (if primary? (open-url (of "url")) (unsupported)))
   ((equal? kind "webHistory") (if primary? (open-url (of "url")) (unsupported)))
   ((equal? kind "webFolder") (cons '(nothing) #f))
   ((equal? kind "webTab")
    (if primary? (plan (list 'tab (field target "tab"))) (unsupported)))
   ((equal? kind "spotifyTrack")
    (if (or primary? (equal? action "play"))
        (cons (list 'spotify (of "uri")) #f)
        (unsupported)))
   ((equal? kind "spotifyPlaylist")
    (if (equal? action "play")
        (cons (list 'spotify (of "uri")) #f)
        (reject "Open the playlist to browse it")))
   ((equal? kind "emoji")
    (if primary?
        (plan (list 'utility `(("action" . "emoji-copy") ("glyph" . ,(of "glyph")))))
        (unsupported)))
   ((equal? kind "clip")
    (cond (primary? (plan (list 'utility `(("action" . "clipboard-copy") ("id" . ,(of "id"))))))
          ((equal? action "delete")
           (cons (list 'utility `(("action" . "clipboard-delete") ("id" . ,(of "id")))) #f))
          (else (unsupported))))
   (else (unsupported))))

;; DONE receives (STATUS ERROR-or-#f).
(define (run-argv worker argv done)
  (host-run (worker-host worker) argv
            (lambda (status output)
              (cond ((eqv? status 0) (done "applied" #f))
                    ((eq? status 'timeout) (done "unknown" "The command did not answer"))
                    (else (done "rejected" (string-append (car argv) " failed")))))
            #:timeout-ms 5000 #:essential? #t))

(define (detach worker argv done)
  (if (host-detach (worker-host worker) argv)
      (done "applied" #f)
      (done "rejected" (string-append "Cannot start " (car argv)))))

(define (desktop-request worker message done)
  (host-request
   (worker-host worker) 'desktop message
   (lambda (reply)
     (cond ((not reply) (done "unknown" "The desktop service did not answer"))
           ((eq? #t (field reply "ok")) (done "applied" #f))
           (else (done "rejected" (text-field reply "error")))))
   #:essential? #t))

(define (utility-request worker message done)
  (host-request
   (worker-host worker) 'utilities message
   (lambda (reply)
     (if reply
         (done (let ((status (text-field reply "status")))
                 (if (string-null? status) "unknown" status))
               (let ((error (field reply "error")))
                 (and (string? error) error)))
         (done "unknown" "The utility service did not answer")))
   #:essential? #t))

(define (set-wallpaper worker path done)
  (run-argv worker (list "hearth-wallpaper" "--config" (host-config-root (worker-host worker))
                         "set" path)
            (lambda (status error)
              ;; A selected video would stay on top of the still.
              (when (equal? status "applied") (clear-video-wallpaper!))
              (done status error))))

(define (show-tab worker position done)
  ;; Ctrl+1..9 are the browser's own tab keys.
  (if (and (exact-integer? position) (<= 1 position 9))
      (run-argv worker (list "hyprctl" "dispatch" "sendshortcut"
                             (string-append "CTRL," (number->string position) "," zen))
                done)
      (done "applied" #f)))

(define (perform worker effect done)
  (case (car effect)
    ((desktop) (desktop-request worker (cadr effect) done))
    ((utility) (utility-request worker (cadr effect) done))
    ((detach) (detach worker (cadr effect) done))
    ((emacs run) (run-argv worker (cadr effect) done))
    ((wallpaper) (set-wallpaper worker (cadr effect) done))
    ((tab) (show-tab worker (cadr effect) done))
    ((spotify) (spotify-play! (worker-spotify worker) (cadr effect) done))
    ((nothing set-text focus) (done "applied" #f))
    ((reject) (done "rejected" (cadr effect)))
    (else (done "rejected" "Unknown action"))))

(define (reload-clipboard! worker)
  (collect-clipboard (worker-host worker)
                     (lambda (source result) (publish! worker source result))))

(define (activate! worker request id action)
  (define* (finish close? set-text #:optional (focus '()))
    (lambda (status error)
      (emit! worker (result-reply request status (and close? (equal? status "applied"))
                                  set-text error focus))))
  (if (equal? action "wipe")
      (utility-request worker '(("action" . "clipboard-wipe"))
                       (lambda (status error)
                         ((finish #f #f) status error)
                         (reload-clipboard! worker)))
      (let ((item (find-item worker id)))
        (if (not item)
            ((finish #f #f) "rejected" "This entry is no longer available")
            (let* ((plan (activation-plan (item-target item) (field (item-node item) "label")
                                          action #:emacs? (host-emacs? (worker-host worker))))
                   (effect (car plan))
                   (done (finish (cdr plan) (and (eq? (car effect) 'set-text) (cadr effect))
                                 (case (car effect)
                                   ((focus) (cdr effect))
                                   ((tab) (cdr (focus-window zen)))
                                   (else '())))))
              (perform worker effect
                       (lambda (status error)
                         (done status error)
                         (when (equal? action "delete")
                           (reload-clipboard! worker)))))))))

;;; Commands

(define (random-wallpaper worker done)
  (let* ((host (worker-host worker))
         (root (wallpaper-directory host))
         (found (if (file-exists? root) (find-wallpapers root) '())))
    (if (null? found)
        (done "rejected" "No wallpapers found")
        (set-wallpaper worker
                       (string-append root "/" (list-ref found (random (length found))))
                       done))))

(define (shell-command worker argv done)
  (define root (host-config-root (worker-host worker)))
  (define (session . words)
    (run-argv worker (cons* (string-append root "/libexec/session-worker") "ctl" words) done))
  (match (shell-action argv)
    (('panel name) (detach worker (list "hearth" "panel" name "--config" root) done))
    (('toggle id) (session "toggle" id))
    (('pip) (session "pip"))
    (('lock)
     (desktop-request worker '(("type" . "session_action") ("action" . "lock")) done))
    (('media verb) (run-argv worker (list "playerctl" verb) done))
    (('wallpaper path) (set-wallpaper worker path done))
    (('clipboard-wipe)
     (utility-request worker '(("action" . "clipboard-wipe")) done))
    (('focus verb)
     ((@ (burl task-nudge) task-nudge-main) (list "focus" verb))
     (done "applied" #f))
    ;; `set-text' is the view's to do.
    (_ (done "rejected" "Hearth has no equivalent for this shell command"))))

(define (run-command worker argv done)
  (let ((verb (session-verb argv))
        (burl? (and (pair? (cdr argv)) (equal? (basename (car argv)) "burl"))))
    (cond
     ((member verb '("lock" "suspend" "reboot" "poweroff" "logout"))
      (desktop-request worker `(("type" . "session_action") ("action" . ,verb)) done))
     (verb (detach worker (list "loginctl" verb) done))
     ((shell-command? argv) (shell-command worker argv done))
     ((and burl? (equal? (cadr argv) "wallpaper") (member "-r" (cddr argv)))
      (random-wallpaper worker done))
     (else (detach worker argv done)))))

(define (command! worker request argv)
  (define (done status error)
    (emit! worker (result-reply request status (equal? status "applied") #f error)))
  (if (allowed-command? (host-settings (worker-host worker)) argv)
      (run-command worker argv done)
      (done "rejected" "Not a configured command")))

(define (web-search! worker request text)
  (define (done status error)
    (emit! worker (result-reply request status (equal? status "applied") #f error)))
  (if (string-null? (string-trim-both text))
      (done "rejected" "Nothing to search for")
      (detach worker (list "xdg-open" (string-append "https://duckduckgo.com/?q="
                                                     (percent-encode (string-trim-both text))))
              done)))

;;; Schemes

(define (schemes-message entries variants current)
  `(("type" . "schemes")
    ("entries" . ,(list->vector
                   (map (lambda (entry)
                          `(("name" . ,(car entry)) ("flavour" . ,(cadr entry))))
                        entries)))
    ("variants" . ,(list->vector variants))
    ("current" . ,(map (lambda (key)
                         (cons (symbol->string key) (or (assq-ref current key) "")))
                       '(name flavour mode variant)))))

(define (collect-schemes! worker)
  (let* ((host (worker-host worker))
         (read (lambda (command parse on-value)
                 (host-run host command
                           (lambda (status output)
                             (on-value (or (and (eqv? status 0) (parse output)) '())))
                           #:timeout-ms 8000))))
    (read scheme-list-command parse-scheme-catalog
          (lambda (entries)
            (read scheme-variants-command parse-scheme-variants
                  (lambda (variants)
                    (emit! worker
                           (schemes-message
                            entries variants
                            (or (read-current-scheme
                                 (scheme-state-file (lambda (name) (host-env host name))
                                                    (host-home host)))
                                '())))))))))

;;; Requests

(define (request-id message)
  (let ((id (field message "request_id")))
    (and (string? id) (not (string-null? id)) (<= (string-length id) 128) id)))

(define (worker-handle! worker message)
  (let ((type (text-field message "type"))
        (request (request-id message))
        (host (worker-host worker)))
    (cond
     ((equal? type "schemes") (collect-schemes! worker))
     ((equal? type "refresh") (worker-start! worker))
     ((equal? type "load")
      (cond ((equal? (field message "source") "clip") (reload-clipboard! worker))
            ((equal? (field message "source") "schemes") (collect-schemes! worker))))
     ((not request) #f)
     ((equal? type "activate")
      (activate! worker request (text-field message "id") (text-field message "action")))
     ((equal? type "files")
      (file-search! (worker-files worker) request (list-field message "queries")))
     ((equal? type "playlist")
      (let* ((id (text-field message "id"))
             (uri (if (string-prefix? "spotify:pl:" id) (substring id 11) "")))
        (spotify-load-playlist!
         (worker-spotify worker) uri
         (lambda (status text result)
           (when result
             (hash-set! (worker-results worker) (string-append "playlist:" uri) result))
           (let ((items (if result (result-items result) '())))
             (emit! worker
                    (bounded-message
                     (lambda (nodes edges)
                       `(("type" . "playlist") ("request_id" . ,request) ("id" . ,id)
                         ("status" . ,status) ("message" . ,(or text 'null))
                         ("nodes" . ,(list->vector nodes))
                         ("edges" . ,(list->vector
                                      (map (lambda (edge) (vector (car edge) (cdr edge)))
                                           edges)))))
                     (map (lambda (item) (decorate worker (item-node item))) items)
                     (if result (result-edges result) '())))
             (request-images! worker items))))))
     ((equal? type "emoji")
      (collect-emoji host (list-field message "queries")
                     (lambda (source result)
                       (publish! worker source result
                                 #:extra `(("request_id" . ,request))))))
     ((equal? type "web_search") (web-search! worker request (text-field message "text")))
     ((equal? type "command")
      (let ((argv (list-field message "argv")))
        (command! worker request (if (every string? argv) argv '()))))
     (else (emit! worker (result-reply request "rejected" #f #f "Unknown request"))))))

;;; The process

(define (write-line! port message)
  (false-if-exception
   (begin
     (put-bytevector port (string->utf8 (string-append (scm->json-string message) "\n")))
     (force-output port))))

;; Splits PENDING plus BYTES into whole lines, dropping any over the limit:
;; (values LINES PENDING).
(define (split-lines pending bytes)
  (let loop ((i 0) (start 0) (lines '()) (pending pending))
    (define (joined)
      (and pending
           (<= (+ (bytevector-length pending) (- i start)) max-line-in)
           (let ((line (make-bytevector (+ (bytevector-length pending) (- i start)))))
             (bytevector-copy! pending 0 line 0 (bytevector-length pending))
             (bytevector-copy! bytes start line (bytevector-length pending) (- i start))
             line)))
    (cond ((= i (bytevector-length bytes))
           ;; #f marks a line already too long.
           (values (reverse lines) (joined)))
          ((= (bytevector-u8-ref bytes i) 10)
           (let ((line (joined)))
             (loop (+ i 1) (+ i 1) (if line (cons line lines) lines) (make-bytevector 0))))
          (else (loop (+ i 1) start lines pending)))))

(define (real-host pool root settings)
  (make-host
   #:settings settings
   #:config-root root
   #:run (lambda* (argv on-exit #:key input environment timeout-ms max-output essential?)
           (pool-run! pool argv on-exit #:input input #:environment environment
                      #:timeout-ms timeout-ms #:max-output max-output #:essential? essential?))
   #:request (lambda* (service message on-reply #:key timeout-ms essential?)
               (pool-request! pool (symbol->string service) message on-reply
                              #:timeout-ms timeout-ms #:essential? essential?))
   #:after (lambda (ms thunk) (pool-after! pool ms thunk))
   #:cancel (lambda (job) (pool-cancel! pool job))
   #:detach (lambda (argv) (pool-detach! pool argv))
   #:hypr (lambda (query) (hypr-json query))))

(define (run-launcher-worker root)
  (false-if-exception (setlocale LC_ALL "C.UTF-8"))
  (fluid-set! %default-port-encoding "UTF-8")
  (umask #o077)
  (set! *random-state* (random-state-from-platform))
  (let* ((stop? #f)
         (pool (make-pool
                #:resolve (lambda (name)
                            (find-program name #:extra (list (string-append root "/../bin"))))
                #:services `(("desktop" "hearth-desktop" "--config" ,root)
                             ("utilities" "hearth-utilities" "--serve"))))
         (host (real-host pool root (read-launcher-settings)))
         (output (current-output-port))
         (input (current-input-port))
         (worker (make-worker host (lambda (message) (write-line! output message))
                              #:images? #t))
         (pending (make-bytevector 0))
         (eof? #f))
    (define (read-input!)
      (let ((bytes (get-bytevector-some input)))
        (if (eof-object? bytes)
            (set! eof? #t)
            (call-with-values (lambda () (split-lines pending bytes))
              (lambda (lines rest)
                (set! pending rest)
                (for-each
                 (lambda (line)
                   (catch #t
                     (lambda ()
                       (worker-handle!
                        worker (json-string->scm (bytevector->string line "UTF-8" 'substitute))))
                     (lambda (key . args)
                       (format (current-error-port) "launcher: request failed: ~a\n" key))))
                 lines))))))
    (for-each (lambda (signal) (sigaction signal (lambda (number) (set! stop? #t))))
              (list SIGTERM SIGINT SIGHUP))
    (setvbuf input 'block 65536)
    (let ((runtime (getenv "XDG_RUNTIME_DIR")))
      (when runtime
        (remove-snapshots (string-append runtime "/hearth/launcher"))))
    (false-if-exception (images-prune! (worker-images worker)))
    (worker-start! worker)
    (let loop ()
      (unless (or stop? eof?)
        (when (pair? (pool-step! pool #:extra (list input)))
          (read-input!))
        (loop)))
    ;; The panel closes right after asking for a launch: finish that first.
    (let drain ((rounds 0))
      (when (and (not eof?) (< rounds 64) (pair? (car (select (list input) '() '() 0))))
        (read-input!)
        (drain (+ rounds 1))))
    (let ((deadline (+ (monotonic-ms) 2500)))
      (let finish ()
        (when (and (pool-busy? pool #:essential #t) (< (monotonic-ms) deadline))
          (false-if-exception (pool-step! pool #:max-ms 50))
          (finish))))
    (pool-kill-all! pool)
    (let ((runtime (getenv "XDG_RUNTIME_DIR")))
      (when runtime
        (false-if-exception (remove-snapshots (string-append runtime "/hearth/launcher")))))))
