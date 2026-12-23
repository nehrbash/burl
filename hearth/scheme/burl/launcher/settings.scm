(define-module (burl launcher settings)
  #:use-module (json)
  #:use-module (srfi srfi-1)
  #:use-module (srfi srfi-13)
  #:use-module (ice-9 textual-ports)
  #:export (read-launcher-settings default-settings-path parse-launcher-settings
            action-keyword action-executable))

(define max-characters 1048576)
(define max-entries 128)

(define (default-settings-path)
  (let ((config (getenv "XDG_CONFIG_HOME")))
    (string-append (if (and config (not (string-null? config)))
                       config
                       (string-append (or (getenv "HOME") "") "/.config"))
                   "/burl/shell.json")))

(define (ref object key)
  (and (pair? object) (assoc-ref object key)))

(define (bounded items)
  (if (> (length items) max-entries) (take items max-entries) items))

(define (strings value)
  (if (vector? value)
      (bounded (filter string? (vector->list value)))
      '()))

(define (action-executable command)
  (if (pair? command)
      (let* ((program (car command)) (slash (string-rindex program #\/)))
        (if slash (substring program (+ slash 1)) program))
      ""))

(define (keyword-char? char)
  (or (char<=? #\a char #\z) (char<=? #\0 char #\9) (and (memv char '(#\_ #\-)) #t)))

(define (slug name)
  (let* ((text (string-downcase (string-trim-both name)))
         (parts (let loop ((chars (string->list text)) (out '()) (gap? #f))
                  (cond ((null? chars) (reverse out))
                        ((keyword-char? (car chars)) (loop (cdr chars) (cons (car chars) out) #f))
                        (gap? (loop (cdr chars) out #t))
                        (else (loop (cdr chars) (cons #\- out) #t))))))
    (string-trim-both (list->string parts) #\-)))

(define (action-keyword name keyword command)
  (if (and (string? keyword) (not (string-null? keyword)))
      keyword
      (let ((made (slug (or name (action-executable command)))))
        (if (string-null? made) (action-executable command) made))))

(define (parse-action entry)
  (let* ((raw (ref entry "command"))
         (command (and (vector? raw) (vector->list raw))))
    (and command (pair? command)
         (every (lambda (arg) (and (string? arg) (not (string-index arg #\nul)))) command)
         (not (string-null? (string-trim-both (car command))))
         (let ((name (and (string? (ref entry "name")) (ref entry "name")))
               (text (lambda (key default)
                       (if (string? (ref entry key)) (ref entry key) default))))
           `((name . ,(or name "Unnamed"))
             (description . ,(text "description" "No description"))
             (icon . ,(text "icon" "help_outline"))
             (command . ,command)
             (keyword . ,(action-keyword name (ref entry "keyword") command))
             (accept-args . ,(eq? #t (ref entry "acceptArgs")))
             (enabled . ,(not (equal? (assoc "enabled" entry) '("enabled" . #f))))
             (dangerous . ,(eq? #t (ref entry "dangerous"))))))))

(define (expand path home)
  (cond ((not (and (string? path) (not (string-null? path)))) #f)
        ((string=? path "~") home)
        ((string-prefix? "~/" path) (string-append home (substring path 1)))
        ((string-prefix? "/" path) path)
        (else #f)))

(define (action name icon description . command)
  `(("name" . ,name) ("icon" . ,icon) ("description" . ,description)
    ("command" . ,(list->vector command))))

(define (dangerous entry) (cons (cons "dangerous" #t) entry))

;; The defaults of Burl's launcher configuration.
(define default-actions
  (list (action "Scheme" "palette" "Change the current colour scheme" "autocomplete" "scheme")
        (action "Wallpaper" "image" "Change the current wallpaper" "autocomplete" "wallpaper")
        (action "Web" "language" "Bookmarks + history (folders + leaves)" "autocomplete" "web")
        (action "Variant" "colors" "Change the current scheme variant" "autocomplete" "variant")
        (action "Random" "casino" "Switch to a random wallpaper" "burl" "wallpaper" "-r")
        (action "Light" "light_mode" "Change the scheme to light mode" "setMode" "light")
        (action "Dark" "dark_mode" "Change the scheme to dark mode" "setMode" "dark")
        (dangerous (action "Shutdown" "power_settings_new" "Shutdown the system" "poweroff"))
        (dangerous (action "Reboot" "cached" "Reboot the system" "reboot"))
        (dangerous (action "Logout" "exit_to_app" "Log out of the current session" "logout"))
        (action "Lock" "lock" "Lock the current session" "loginctl" "lock-session")
        (action "Sleep" "bedtime" "Suspend then hibernate" "suspendThenHibernate")
        (action "Web search" "travel_explore"
                "Search the web (or type ? prefix / press Ctrl+Enter)" "setText" "? ")))

;; DOCUMENT is the parsed shell.json, or anything else for the defaults.
(define* (parse-launcher-settings document #:key (home (or (getenv "HOME") "")))
  (let* ((launcher (ref document "launcher"))
         (actions (ref launcher "actions"))
         (wallpapers (ref launcher "maxWallpapers"))
         (prefix (ref launcher "actionPrefix")))
    `((actions . ,(bounded (filter-map parse-action
                                       (if (vector? actions)
                                           (vector->list actions)
                                           default-actions))))
      (favourites . ,(strings (ref launcher "favouriteApps")))
      (hidden . ,(strings (ref launcher "hiddenApps")))
      (only-when-filtered . ,(strings (ref launcher "onlyShowWhenFiltered")))
      (dangerous? . ,(eq? #t (ref launcher "enableDangerousActions")))
      (max-wallpapers . ,(if (exact-integer? wallpapers) (max 1 (min 30 wallpapers)) 9))
      (wallpaper-dir . ,(expand (ref (ref document "paths") "wallpaperDir") home))
      (action-prefix . ,(if (and (string? prefix) (not (string-null? prefix))) prefix ">"))
      (fuzzy-actions . ,(eq? #t (ref (ref launcher "useFuzzy") "actions"))))))

(define* (read-launcher-settings #:optional (path (default-settings-path)))
  (parse-launcher-settings
   (false-if-exception
    (call-with-input-file path
      (lambda (port)
        (let ((text (get-string-n port max-characters)))
          (and (string? text) (eof-object? (peek-char port)) (json-string->scm text))))
      #:encoding "UTF-8"))))
