(define-module (burl settings panels)
  #:declarative? #f
  #:use-module (burl panel-view)
  #:use-module (burl settings kit)
  #:use-module (burl settings rows)
  #:use-module ((burl settings apps) #:select (parse-arguments format-arguments toggle-member))
  #:use-module (burl panel-kit)
  #:use-module (hearth components)
  #:use-module (hearth view)
  #:use-module (text-editor)
  #:use-module (ice-9 match)
  #:use-module (srfi srfi-1)
  #:use-module (srfi srfi-9)
  #:use-module (srfi srfi-13)
  #:export (page-id page-title page-icon make-page page-nodes page-activate! page-input!
            page-message! page-worker-specs page-show! page-subtitle page-back!
            keyword-for save-command source-keywords category-keyword))

(define page-id "panels")
(define page-title "Panels")
(define page-icon "dock_to_bottom")

;; The apps page's worker: the shell starts one per name and tells both pages.
(define worker "settings-desktop")

(define view-titles
  '((dashboard . "Dashboard") (taskbar . "Taskbar") (launcher . "Launcher")
    (sidebar . "Sidebar") (workspaces . "Workspaces") (activewindow . "Active window")
    (tray . "Tray") (status . "Status icons") (clock . "Clock") (command . "Command")))

;;; Launcher sources

(define source-keywords
  '("steam" "apps" "files" "roam" "recents" "bookmarks" "wallpaper" "web" "webbm" "webfolder"
    "webhist" "tabs" "spotify" "playlists" "tracks" "clients" "monitors" "workspaces" "category"
    "projects" "mail" "cal" "clip" "emoji"))

(define source-labels
  '(("apps" . "Applications") ("steam" . "Steam games") ("files" . "Files") ("roam" . "Notes")
    ("recents" . "Recent files") ("bookmarks" . "Bookmarks") ("wallpaper" . "Wallpapers")
    ("web" . "All browser sources") ("webbm" . "Browser bookmarks")
    ("webfolder" . "Browser folders") ("webhist" . "Browser history") ("tabs" . "Browser tabs")
    ("spotify" . "All Spotify sources") ("playlists" . "Spotify playlists")
    ("tracks" . "Spotify tracks") ("clients" . "Windows") ("monitors" . "Monitors")
    ("workspaces" . "Workspaces") ("category" . "Application categories")
    ("projects" . "Projects") ("mail" . "Mail") ("cal" . "Calendar") ("clip" . "Clipboard")
    ("emoji" . "Emoji")))

(define reserved-keywords
  (append source-keywords
          '("games" "game" "app" "file" "recent" "wallpapers" "tab" "playlist" "track" "client"
            "monitor" "workspace" "categories" "project" "calendar")))

(define (category-keyword category)
  (if (string-ci=? category "game") "games" (string-append "apps:" category)))

;;; Launcher commands

(define (string-of object key)
  (let ((value (kit-field-of object key))) (if (string? value) value "")))

(define (command-of action)
  (let ((command (kit-field-of action "command")))
    (if (vector? command) (filter string? (vector->list command)) '())))

(define (keyword-char? c)
  (or (char<=? #\a c #\z) (char<=? #\0 c #\9) (memv c '(#\_ #\-))))

(define (keyword-for action)
  (let ((keyword (string-of action "keyword")))
    (if (not (string-null? keyword))
        keyword
        (let* ((command (command-of action))
               (program (if (pair? command) (basename (car command)) ""))
               (name (string-of action "name"))
               (source (string-downcase (if (string-null? name) program name)))
               (words (string-tokenize
                       (string-map (lambda (c) (if (keyword-char? c) c #\space)) source)
                       (char-set-complement (char-set #\space))))
               (slug (string-trim-both (string-join words "-") #\-)))
          (if (string-null? slug) program slug)))))

(define (flag action key default)
  (let ((entry (and (list? action) (assoc key action))))
    (if (and entry (boolean? (cdr entry))) (cdr entry) default)))

(define (assoc-replace object key value)
  (if (assoc key object)
      (map (lambda (entry) (if (equal? (car entry) key) (cons key value) entry)) object)
      (append object (list (cons key value)))))

(define internal-programs '("autocomplete" "setText" "setMode"))

;; (ACTIONS . #f) with the form saved at INDEX (-1 appends), or (#f . ERROR).
;; FIELDS holds the form; unknown keys of the edited command are kept.
(define (save-command actions index original fields)
  (let* ((text (lambda (name) (string-trim-both (or (assoc-ref fields name) ""))))
         (name (text "name"))
         (key (string-downcase (text "keyword")))
         (program (text "executable"))
         (parsed (parse-arguments (or (assoc-ref fields "arguments") "")))
         (internal? (and (member program internal-programs) #t))
         (existing (if (>= index 0) (string-downcase (keyword-for original)) "")))
    (cond
     ((or (string-null? name) (string-null? program)) (cons #f "Enter a name and executable."))
     ((or (string-null? key)
          (not (string-every keyword-char? key))
          (memv (string-ref key 0) '(#\_ #\-)))
      (cons #f "Use letters, numbers, hyphens or underscores for the keyword."))
     ((and (member key reserved-keywords) (not (and internal? (equal? key existing))))
      (cons #f "This keyword is reserved for a search filter."))
     ((any (lambda (action position)
             (and (not (= position index))
                  (equal? (string-downcase (keyword-for action)) key)))
           actions (iota (length actions)))
      (cons #f "Another command already uses this keyword."))
     ((cdr parsed) (cons #f (cdr parsed)))
     ((and (>= index 0)
           (not (and (< index (length actions)) (equal? (list-ref actions index) original))))
      (cons #f "This command changed elsewhere. Cancel and reopen it before saving."))
     (else
      (let ((action
             (fold (lambda (entry action) (assoc-replace action (car entry) (cdr entry)))
                   original
                   `(("name" . ,name) ("keyword" . ,key) ("description" . ,(text "description"))
                     ("command" . ,(list->vector (cons program (car parsed))))
                     ("acceptArgs" . ,(and (not internal?) (assoc-ref fields "acceptArgs")))
                     ("enabled" . ,(assoc-ref fields "enabled"))
                     ("dangerous" . ,(assoc-ref fields "dangerous"))
                     ("icon" . ,(let ((icon (string-of original "icon")))
                                  (if (string-null? icon) "terminal" icon)))))))
        (cons (if (< index 0)
                  (append actions (list action))
                  (append (take actions index) (list action) (drop actions (+ index 1))))
              #f))))))

;;; Model

(define form-fields
  '(("name" . "Name") ("keyword" . "Keyword") ("description" . "Description (optional)")
    ("executable" . "Executable") ("arguments" . "Default arguments (optional)")))

(define-record-type <form>
  (make-form index original editors flags error focus)
  form?
  (index form-index)
  (original form-original)
  (editors form-editors)
  (flags form-flags set-form-flags!)
  (error form-error set-form-error!)
  (focus form-focus set-form-focus!))

(define-record-type <panels-page>
  (%make-panels context drawing view form categories requested?)
  panels-page?
  (context context)
  (drawing drawing)
  (view view set-view!)
  (form editing set-form!)
  (categories categories set-categories!)
  (requested? requested? set-requested!))

(define (make-page context) (%make-panels context (make-panel-view) 'main #f '() #f))

(define (page-worker-specs _model)
  (list (panel-worker worker "hearth-desktop" #())))

(define (page-show! model send!)
  (unless (requested? model)
    (set-requested! model #t)
    (send! worker '((type . "list_apps") (request_id . "settings-categories")))))

(define (page-message! model from message _send!)
  (and (equal? from worker)
       (let ((apps (kit-field-of (kit-field-of message "result") "apps")))
         (and (vector? apps)
              (begin
                (set-categories!
                 model
                 (delete-duplicates
                  (append-map (lambda (app)
                                (let ((found (kit-field-of app "categories")))
                                  (if (vector? found)
                                      (map string-downcase
                                           (filter string? (vector->list found)))
                                      '())))
                              (vector->list apps))))
                #t)))))

(define (get model path default)
  (let ((value (context-setting (context model) path default)))
    (cond ((boolean? default) (if (boolean? value) value default))
          ((real? default) (if (real? value) value default))
          ((string? default) (if (string? value) value default))
          (else value))))

(define (hidden-sources model)
  (let ((value (get model '("launcher" "onlyShowWhenFiltered") #())))
    (if (vector? value) (filter string? (vector->list value)) '())))

(define default-actions
  (map (match-lambda
         ((name icon description command . rest)
          `(("name" . ,name) ("icon" . ,icon) ("description" . ,description)
            ("command" . ,(list->vector command))
            ,@(if (memq 'dangerous rest) '(("dangerous" . #t)) '()))))
       '(("Scheme" "palette" "Change the current colour scheme" ("autocomplete" "scheme"))
         ("Wallpaper" "image" "Change the current wallpaper" ("autocomplete" "wallpaper"))
         ("Web" "language" "Bookmarks + history (folders + leaves)" ("autocomplete" "web"))
         ("Variant" "colors" "Change the current scheme variant" ("autocomplete" "variant"))
         ("Random" "casino" "Switch to a random wallpaper" ("burl" "wallpaper" "-r"))
         ("Light" "light_mode" "Change the scheme to light mode" ("setMode" "light"))
         ("Dark" "dark_mode" "Change the scheme to dark mode" ("setMode" "dark"))
         ("Shutdown" "power_settings_new" "Shutdown the system" ("poweroff") dangerous)
         ("Reboot" "cached" "Reboot the system" ("reboot") dangerous)
         ("Logout" "exit_to_app" "Log out of the current session" ("logout") dangerous)
         ("Lock" "lock" "Lock the current session" ("loginctl" "lock-session"))
         ("Sleep" "bedtime" "Suspend then hibernate" ("suspendThenHibernate"))
         ("Settings" "settings" "Configure the shell"
          ("burl" "shell" "nexus" "open"))
         ("Web search" "travel_explore" "Search the web (or type ? prefix / press Ctrl+Enter)"
          ("setText" "? ")))))

(define (actions model)
  (let* ((default (list->vector default-actions))
         (value (get model '("launcher" "actions") default)))
    (vector->list (if (vector? value) value default))))

(define (prefix model) (get model '("launcher" "actionPrefix") ">"))

(define (shown-categories model)
  (sort (delete-duplicates
         (append (categories model)
                 (filter-map (lambda (source)
                               (and (string-prefix? "category:" source) (substring source 9)))
                             (hidden-sources model))))
        string<?))

;;; Views

(define (page-subtitle model) (assq-ref view-titles (view model)))

(define (parent-view view)
  (case view
    ((workspaces activewindow tray status clock) 'taskbar)
    ((command) 'launcher)
    (else 'main)))

(define (page-back! model _send!)
  (set-form! model #f)
  (set-view! model (parent-view (view model))))

(define (open-command! model index)
  (let* ((original (if (>= index 0) (list-ref (actions model) index) '()))
         (command (command-of original))
         (values
          `(("name" . ,(string-of original "name"))
            ("keyword" . ,(if (>= index 0) (keyword-for original) ""))
            ("description" . ,(string-of original "description"))
            ("executable" . ,(if (pair? command) (car command) ""))
            ("arguments" . ,(format-arguments (if (pair? command) (cdr command) '()))))))
    (set-form! model
               (make-form index original
                          (map (lambda (entry)
                                 (cons (car entry) (make-text-editor (cdr entry))))
                               values)
                          `(("acceptArgs" . ,(flag original "acceptArgs" #f))
                            ("enabled" . ,(flag original "enabled" #t))
                            ("dangerous" . ,(flag original "dangerous" #f)))
                          #f "name"))
    (set-view! model 'command)))

(define (store-actions! model actions)
  (context-set! (context model) '("launcher" "actions") (list->vector actions)))

(define (save-form! model)
  (let* ((form (editing model))
         (fields (append (map (lambda (entry) (cons (car entry) (editor-text (cdr entry))))
                              (form-editors form))
                         (form-flags form)))
         (outcome (save-command (actions model) (form-index form) (form-original form) fields)))
    (cond ((cdr outcome) (set-form-error! form (cdr outcome)))
          ((store-actions! model (car outcome)) (page-back! model #f))
          (else (set-form-error! form "Could not write the settings file")))
    #t))

(define (delete-command! model)
  (let ((index (form-index (editing model)))
        (current (actions model)))
    (if (and (>= index 0) (< index (length current))
             (equal? (list-ref current index) (form-original (editing model))))
        (begin
          (store-actions! model (append (take current index) (drop current (+ index 1))))
          (page-back! model #f))
        (set-form-error! (editing model)
                         "This command changed elsewhere. Cancel and reopen it before saving."))))

(define (toggle-flag! model name)
  (set-form-flags! (editing model)
                   (map (match-lambda
                          ((other . on?) (cons other (if (equal? other name) (not on?) on?))))
                        (form-flags (editing model)))))

(define (toggle-source! model source)
  (context-set! (context model) '("launcher" "onlyShowWhenFiltered")
                (list->vector (toggle-member (hidden-sources model) source))))

(define (perform model)
  (lambda (action _message)
    (match action
      (('open target) (set-view! model target))
      (('source name) (toggle-source! model name))
      (('add) (open-command! model -1))
      (('edit index) (when (< index (length (actions model))) (open-command! model index)))
      (('flag name) (toggle-flag! model name))
      (('save) (save-form! model))
      (('cancel) (page-back! model #f))
      (('delete) (delete-command! model))
      (_ (setting-perform! (context model) action)))
    #t))

(define (page-activate! model key _send!)
  (panel-view-event! (drawing model) key (perform model)))

;; Only the command editor takes more than presses.
(define (page-input! model message _send!)
  (and
   (eq? (view model) 'command)
   (let* ((form (editing model))
          (event (kit-field-of message "event"))
          (name (and (equal? event "keypress") (kit-field-of message "name")))
          (field (match (panel-view-action (drawing model) (kit-field-of message "key"))
                   (('field field) field)
                   (_ #f))))
     ;; Tab moves the renderer's focus without pressing the field.
     (when (and field (member event '("press" "text" "keypress")))
       (set-form-focus! form field))
     (let ((editor (assoc-ref (form-editors form) (form-focus form))))
       (cond ((equal? event "press") (->bool field))
             ((equal? name "Escape") (and editor (begin (set-form-focus! form #f) #t)))
             ((equal? name "Return") (save-form! model))
             (else (and editor (kit-editor-message! editor message))))))))

;;; Nodes

(define* (toggle model path default label #:optional detail)
  (setting-toggle (context model) path default label #:detail detail))

(define (drag model path default detail)
  (setting-stepper (context model) path default "Drag threshold" #:detail detail
                   #:from 0 #:to 200 #:step 5))

(define* (bar model group field default label #:optional detail)
  (toggle model (list "bar" group field) default label detail))

(define (enabled-text on?) (if on? "Enabled" "Disabled"))

(define (main-view model)
  (define (entry target glyph label status)
    (form-link glyph label (list 'open target) #:detail status))
  (form
   #:gap 4
   (entry 'dashboard "dashboard" "Dashboard"
          (enabled-text (get model '("dashboard" "enabled") #t)))
   (entry 'taskbar "dock_to_bottom" "Taskbar"
          (cond ((get model '("bar" "persistent") #t) "Always visible")
                ((get model '("bar" "showOnHover") #t) "Reveal on hover")
                (else "Reveal on drag")))
   (entry 'launcher "apps" "Launcher" (enabled-text (get model '("launcher" "enabled") #t)))
   (entry 'sidebar "dock_to_right" "Sidebar" (enabled-text (get model '("sidebar" "enabled") #t)))))

(define (sidebar-view model)
  (form
   #:gap 4
   (section "General" #:first? #t)
   (toggle model '("sidebar" "enabled") #t "Enabled")
   (drag model '("sidebar" "dragThreshold") 80 "Pixels dragged before the sidebar opens")))

(define (dashboard-view model)
  (let ((edge-gestures? (not (equal? (get model '("dashboard" "navStyle") "living") "living"))))
    (define (tab key label) (toggle model (list "dashboard" key) #t label))
    (define (widget key label) (toggle model (list "dashboard" "performance" key) #t label))
    (form
     #:gap 4
     (section "General" #:first? #t)
     (tab "enabled" "Enabled")
     (and edge-gestures?
          (toggle model '("dashboard" "showOnHover") #t "Show on hover"
                  "Reveal when the cursor reaches the screen edge"))
     (section "Tabs")
     (tab "showDashboard" "Dashboard")
     (tab "showMedia" "Media")
     (tab "showPerformance" "Performance")
     (tab "showWeather" "Weather")
     (section "Performance widgets")
     (widget "showBattery" "Battery")
     (widget "showGpu" "GPU")
     (widget "showCpu" "CPU")
     (widget "showMemory" "Memory")
     (widget "showStorage" "Storage")
     (widget "showNetwork" "Network")
     (and edge-gestures?
          (list (section "Behaviour")
                (drag model '("dashboard" "dragThreshold") 50
                      "Pixels dragged before the dashboard opens"))))))

(define (taskbar-view model)
  (define (component target glyph label status)
    (form-link glyph label (list 'open target) #:detail status))
  (define (scroll-action key label detail)
    (bar model "scrollActions" key #t label detail))
  (form
   #:gap 4
   (section "Behaviour" #:first? #t)
   (toggle model '("bar" "persistent") #t "Persistent" "Keep the bar visible at all times")
   (toggle model '("bar" "showOnHover") #t "Show on hover"
           "Reveal the bar when the cursor reaches the screen edge")
   (drag model '("bar" "dragThreshold") 20 "Pixels dragged before the bar reveals")
   (section "Components")
   (component 'workspaces "workspaces" "Workspaces" "Indicators, window icons")
   (component 'activewindow "web_asset" "Active window" "Title display, popout")
   (component 'tray "widgets" "Tray" "System tray icons")
   (component 'status "signal_cellular_alt" "Status icons" "Visible indicators")
   (component 'clock "schedule" "Clock" "Date, icon, background")
   (section "Scroll actions")
   (scroll-action "workspaces" "Workspaces"
                  "Scroll over the workspace indicator to switch workspaces")
   (scroll-action "volume" "Volume" "Scroll on the top half of the bar to adjust volume")
   (scroll-action "brightness" "Brightness"
                  "Scroll on the bottom half of the bar to adjust brightness")))

(define (component-view model shown)
  (form
   #:gap 4
   (case shown
     ((workspaces)
      (list
       (bar model "workspaces" "activeIndicator" #t "Active indicator")
       (bar model "workspaces" "occupiedBg" #f "Occupied background")
       (bar model "workspaces" "showWindows" #t "Show windows"
            "Show icons of open windows on each workspace")
       (bar model "workspaces" "showWindowsOnSpecialWorkspaces" #t "Windows on special workspaces")
       (bar model "workspaces" "perMonitorWorkspaces" #t "Per-monitor workspaces"
            "Show each monitor's workspaces independently")))
     ((activewindow)
      (list
       (bar model "activeWindow" "compact" #f "Compact")
       (bar model "activeWindow" "inverted" #f "Inverted")
       (bar model "activeWindow" "showOnHover" #t "Show on hover"
            "Only show the active window title while hovering")
       (bar model "popouts" "activeWindow" #t "Popout on hover"
            "Show a window details popout when hovering")))
     ((tray)
      (list
       (bar model "tray" "background" #f "Background")
       (bar model "tray" "recolour" #f "Recolour icons")
       (bar model "tray" "compact" #f "Compact")
       (bar model "popouts" "tray" #t "Popout on hover" "Show the tray menu popout when hovering")))
     ((status)
      (list
       (section "Visible icons" #:first? #t)
       (bar model "status" "showAudio" #f "Speakers")
       (bar model "status" "showMicrophone" #f "Microphone")
       (bar model "status" "showKbLayout" #f "Keyboard layout")
       (bar model "status" "showNetwork" #t "Network")
       (bar model "status" "showBluetooth" #t "Bluetooth")
       (bar model "status" "showBattery" #t "Battery")
       (bar model "status" "showLockStatus" #t "Caps lock")
       (section "Behaviour")
       (bar model "popouts" "statusIcons" #t "Popout on hover"
            "Show a details popout when hovering the status icons")))
     ((clock)
      (list
       (bar model "clock" "background" #f "Background")
       (bar model "clock" "showDate" #f "Show date")
       (bar model "clock" "showIcon" #t "Show icon"))))))

(define (launcher-view model)
  (let ((hidden (hidden-sources model))
        (mark (prefix model)))
    (define (source-toggle label source keyword)
      (form-toggle label (->bool (member source hidden)) (list 'source source)
                   #:detail (string-append mark keyword)))
    (form
     #:gap 4
     (section "General" #:first? #t)
     (toggle model '("launcher" "enabled") #t "Enabled")
     (section "Display")
     (setting-stepper (context model) '("launcher" "maxWallpapers") 9 "Max wallpapers"
                      #:from 1 #:to 30)
     (section "Behaviour")
     (toggle model '("launcher" "enableDangerousActions") #f "Enable dangerous actions"
             "Allow actions that shut down or log out")
     (section "Fuzzy search")
     (toggle model '("launcher" "useFuzzy" "actions") #f "Actions")
     (section "Only show when filtered")
     (note (string-append "Hide these sources from general search and the background "
                          "graph. Select their filter to show them."))
     (map (lambda (source)
            (source-toggle (or (assoc-ref source-labels source) source) source source))
          source-keywords)
     (section "Application categories")
     (note (format #f "Hide applications in these categories until you select the category or type its filter, such as ~agames. Category nodes stay available to select." mark))
     (map (lambda (name)
            (source-toggle (if (equal? name "game") "Games" (string-titlecase name))
                           (string-append "category:" name) (category-keyword name)))
          (shown-categories model))
     (section "Commands")
     (note (string-append "Run named commands from the launcher. "
                          "Changes are saved in your Burl settings."))
     (button-row (form-button "Add command" '(add) #:glyph "add"))
     (map (lambda (action index)
            (let ((name (string-of action "name"))
                  (glyph (string-of action "icon"))
                  (description (string-of action "description")))
              (form-link (if (string-null? glyph) "terminal" glyph)
                         (if (string-null? name) "Unnamed command" name)
                         (list 'edit index)
                         #:detail
                         (string-append mark (keyword-for action)
                                        (if (flag action "enabled" #t) "" " · disabled")
                                        (if (string-null? description)
                                            ""
                                            (string-append " · " description))))))
          (actions model) (iota (length (actions model)))))))

(define (command-view model)
  (let* ((draft (editing model))
         (program (editor-text (assoc-ref (form-editors draft) "executable")))
         (internal? (and (member (string-trim-both program) internal-programs) #t)))
    (define (field-row entry)
      (match entry
        ((name . label)
         (let ((editor (assoc-ref (form-editors draft) name)))
           (form-field
            (if (and internal? (equal? name "executable")) "Built-in operation" label)
            (editor-text editor)
            (and (equal? name (form-focus draft)) (editor-cursor editor))
            (list 'field name)
            #:detail
            (cond ((equal? name "executable")
                   (if internal?
                       "Burl handles this operation internally."
                       "Program name or absolute path"))
                  ((equal? name "arguments")
                   (string-append "Quote arguments containing spaces. Variables, "
                                  "pipes and substitutions stay literal."))
                  (else #f)))))))
    (define (flag-row name label detail enabled?)
      (form-toggle label (assoc-ref (form-flags draft) name) (and enabled? (list 'flag name))
                   #:detail detail))
    (form
     #:gap 4
     (map field-row form-fields)
     (flag-row "acceptArgs" "Allow extra arguments"
               (if internal?
                   "This built-in operation does not accept extra arguments."
                   "Append text typed after the exact keyword")
               (not internal?))
     (flag-row "enabled" "Enabled" #f #t)
     (flag-row "dangerous" "Requires dangerous actions enabled"
               "For commands that shut down or log out" #t)
     (and (form-error draft) (note (form-error draft) #:tone 'danger))
     (button-row
      (form-button "Save" '(save) #:glyph "save" #:tone 'primary)
      (form-button "Cancel" '(cancel) #:glyph "close")
      (and (>= (form-index draft) 0)
           (form-button "Delete" '(delete) #:glyph "delete" #:tone 'danger))))))

;; Keyed by view so that the switches of one do not slide into those of the next.
(define (page-nodes model)
  (page-view-nodes!
   (drawing model) page-id
   (column
     (each (shown (list (view model)) #:key shown)
       (case shown
         ((main) (main-view model))
         ((sidebar) (sidebar-view model))
         ((dashboard) (dashboard-view model))
         ((taskbar) (taskbar-view model))
         ((launcher) (launcher-view model))
         ((command) (command-view model))
         (else (component-view model shown)))))))
