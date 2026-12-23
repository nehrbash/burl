(define-module (burl settings panels)
  #:declarative? #f
  #:use-module (burl settings kit)
  #:use-module ((burl settings apps) #:select (parse-arguments format-arguments toggle-member))
  #:use-module (burl panel-kit)
  #:use-module (text-editor)
  #:use-module (ice-9 match)
  #:use-module (srfi srfi-1)
  #:use-module (srfi srfi-9)
  #:use-module (srfi srfi-13)
  #:export (page-id page-title page-icon make-page page-nodes page-activate! page-input!
            page-tick! page-message! page-worker-specs page-show! page-subtitle page-back!
            keyword-for save-command source-keywords category-keyword))

(define page-id "panels")
(define page-title "Panels")
(define page-icon "dock_to_bottom")

;; The apps page's worker: the shell starts one per name and tells both pages.
(define worker "settings-desktop")

;;; Settings shown as rows.  Defaults are those of the QML configuration.

(define (switch key label path default . subtext)
  (list 'switch key label path default (and (pair? subtext) (car subtext))))
(define (stepper key label path default from to step . subtext)
  (list 'stepper key label path default from to step (and (pair? subtext) (car subtext))))
(define (section text) (list 'section text))
(define (link key icon label status target) (list 'link key icon label status target))

(define (sidebar-items)
  (list (section "General")
        (switch "enabled" "Enabled" '("sidebar" "enabled") #t)
        (stepper "drag" "Drag threshold" '("sidebar" "dragThreshold") 80 0 200 5
                 "Pixels dragged before the sidebar opens")))

(define (dashboard-items edge-gestures?)
  (append
   (list (section "General")
         (switch "enabled" "Enabled" '("dashboard" "enabled") #t))
   (if edge-gestures?
       (list (switch "hover" "Show on hover" '("dashboard" "showOnHover") #t
                     "Reveal when the cursor reaches the screen edge"))
       '())
   (list (section "Tabs")
         (switch "tab-dashboard" "Dashboard" '("dashboard" "showDashboard") #t)
         (switch "tab-media" "Media" '("dashboard" "showMedia") #t)
         (switch "tab-performance" "Performance" '("dashboard" "showPerformance") #t)
         (switch "tab-weather" "Weather" '("dashboard" "showWeather") #t)
         (section "Performance widgets")
         (switch "battery" "Battery" '("dashboard" "performance" "showBattery") #t)
         (switch "gpu" "GPU" '("dashboard" "performance" "showGpu") #t)
         (switch "cpu" "CPU" '("dashboard" "performance" "showCpu") #t)
         (switch "memory" "Memory" '("dashboard" "performance" "showMemory") #t)
         (switch "storage" "Storage" '("dashboard" "performance" "showStorage") #t)
         (switch "network" "Network" '("dashboard" "performance" "showNetwork") #t))
   (if edge-gestures?
       (list (section "Behaviour")
             (stepper "drag" "Drag threshold" '("dashboard" "dragThreshold") 50 0 200 5
                      "Pixels dragged before the dashboard opens"))
       '())))

(define (taskbar-items)
  (list (section "Behaviour")
        (switch "persistent" "Persistent" '("bar" "persistent") #t
                "Keep the bar visible at all times")
        (switch "hover" "Show on hover" '("bar" "showOnHover") #t
                "Reveal the bar when the cursor reaches the screen edge")
        (stepper "drag" "Drag threshold" '("bar" "dragThreshold") 20 0 200 5
                 "Pixels dragged before the bar reveals")
        (section "Components")
        (link "workspaces" "workspaces" "Workspaces" "Indicators, window icons" 'workspaces)
        (link "activewindow" "web_asset" "Active window" "Title display, popout" 'activewindow)
        (link "tray" "widgets" "Tray" "System tray icons" 'tray)
        (link "status" "signal_cellular_alt" "Status icons" "Visible indicators" 'status)
        (link "clock" "schedule" "Clock" "Date, icon, background" 'clock)
        (section "Scroll actions")
        (switch "scroll-workspaces" "Workspaces" '("bar" "scrollActions" "workspaces") #t
                "Scroll over the workspace indicator to switch workspaces")
        (switch "scroll-volume" "Volume" '("bar" "scrollActions" "volume") #t
                "Scroll on the top half of the bar to adjust volume")
        (switch "scroll-brightness" "Brightness" '("bar" "scrollActions" "brightness") #t
                "Scroll on the bottom half of the bar to adjust brightness")))

(define (bar-switch group key label field default . subtext)
  (apply switch key label (list "bar" group field) default subtext))

(define (component-items view)
  (case view
    ((workspaces)
     (list (bar-switch "workspaces" "indicator" "Active indicator" "activeIndicator" #t)
           (bar-switch "workspaces" "occupied" "Occupied background" "occupiedBg" #f)
           (bar-switch "workspaces" "windows" "Show windows" "showWindows" #t
                       "Show icons of open windows on each workspace")
           (bar-switch "workspaces" "special" "Windows on special workspaces"
                       "showWindowsOnSpecialWorkspaces" #t)
           (bar-switch "workspaces" "per-monitor" "Per-monitor workspaces"
                       "perMonitorWorkspaces" #t
                       "Show each monitor's workspaces independently")))
    ((activewindow)
     (list (bar-switch "activeWindow" "compact" "Compact" "compact" #f)
           (bar-switch "activeWindow" "inverted" "Inverted" "inverted" #f)
           (bar-switch "activeWindow" "hover" "Show on hover" "showOnHover" #t
                       "Only show the active window title while hovering")
           (bar-switch "popouts" "popout" "Popout on hover" "activeWindow" #t
                       "Show a window details popout when hovering")))
    ((tray)
     (list (bar-switch "tray" "background" "Background" "background" #f)
           (bar-switch "tray" "recolour" "Recolour icons" "recolour" #f)
           (bar-switch "tray" "compact" "Compact" "compact" #f)
           (bar-switch "popouts" "popout" "Popout on hover" "tray" #t
                       "Show the tray menu popout when hovering")))
    ((status)
     (list (section "Visible icons")
           (bar-switch "status" "audio" "Speakers" "showAudio" #f)
           (bar-switch "status" "microphone" "Microphone" "showMicrophone" #f)
           (bar-switch "status" "keyboard" "Keyboard layout" "showKbLayout" #f)
           (bar-switch "status" "network" "Network" "showNetwork" #t)
           (bar-switch "status" "bluetooth" "Bluetooth" "showBluetooth" #t)
           (bar-switch "status" "battery" "Battery" "showBattery" #t)
           (bar-switch "status" "lock" "Caps lock" "showLockStatus" #t)
           (section "Behaviour")
           (bar-switch "popouts" "popout" "Popout on hover" "statusIcons" #t
                       "Show a details popout when hovering the status icons")))
    ((clock)
     (list (bar-switch "clock" "background" "Background" "background" #f)
           (bar-switch "clock" "date" "Show date" "showDate" #f)
           (bar-switch "clock" "icon" "Show icon" "showIcon" #t)))
    (else '())))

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
  (let ((value (kit-field-of action key)))
    (if (boolean? value) value default)))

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
  (%make-panels context view form categories requested?)
  panels-page?
  (context context)
  (view view set-view!)
  (form form set-form!)
  (categories categories set-categories!)
  (requested? requested? set-requested!))

(define (make-page context) (%make-panels context 'main #f '() #f))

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

(define (edge-gestures? model)
  (not (equal? (get model '("dashboard" "navStyle") "living") "living")))

(define (items model)
  (case (view model)
    ((sidebar) (sidebar-items))
    ((dashboard) (dashboard-items (edge-gestures? model)))
    ((taskbar) (taskbar-items))
    (else (component-items (view model)))))

(define (hidden-sources model)
  (let ((value (get model '("launcher" "onlyShowWhenFiltered") #())))
    (if (vector? value) (filter string? (vector->list value)) '())))

;; Keep in sync with launcher.actions in the QML shell's launcherconfig.hpp.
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
          ("qs" "-c" "qs" "ipc" "--any-display" "call" "nexus" "open"))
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
  (let* ((form (form model))
         (fields (append (map (lambda (entry) (cons (car entry) (editor-text (cdr entry))))
                              (form-editors form))
                         (form-flags form)))
         (outcome (save-command (actions model) (form-index form) (form-original form) fields)))
    (cond ((cdr outcome) (set-form-error! form (cdr outcome)))
          ((store-actions! model (car outcome)) (page-back! model #f))
          (else (set-form-error! form "Could not write the settings file")))
    #t))

(define (delete-command! model)
  (let ((index (form-index (form model)))
        (current (actions model)))
    (if (and (>= index 0) (< index (length current))
             (equal? (list-ref current index) (form-original (form model))))
        (begin
          (store-actions! model (append (take current index) (drop current (+ index 1))))
          (page-back! model #f))
        (set-form-error! (form model)
                         "This command changed elsewhere. Cancel and reopen it before saving."))
    #t))

(define (form-activate! model key)
  (let ((form (form model)))
    (cond
     ((equal? key "panels-command-save") (save-form! model))
     ((equal? key "panels-command-cancel") (page-back! model #f) #t)
     ((equal? key "panels-command-delete") (delete-command! model))
     ((find (lambda (entry) (equal? key (string-append "panels-field-" (car entry))))
            form-fields)
      => (lambda (entry) (set-form-focus! form (car entry)) #t))
     ((find (lambda (entry) (equal? key (string-append "panels-flag-" (car entry))))
            (form-flags form))
      => (lambda (entry)
           (set-form-flags! form (map (lambda (other)
                                        (if (equal? (car other) (car entry))
                                            (cons (car other) (not (cdr other)))
                                            other))
                                      (form-flags form)))
           #t))
     (else #f))))

(define (toggle-source! model source)
  (context-set! (context model) '("launcher" "onlyShowWhenFiltered")
                (list->vector (toggle-member (hidden-sources model) source))))

(define (launcher-activate! model key)
  (cond
   ((equal? key "panels-launcher-enabled")
    (context-set! (context model) '("launcher" "enabled")
                  (not (get model '("launcher" "enabled") #t))))
   ((equal? key "panels-launcher-dangerous")
    (context-set! (context model) '("launcher" "enableDangerousActions")
                  (not (get model '("launcher" "enableDangerousActions") #f))))
   ((equal? key "panels-launcher-fuzzy")
    (context-set! (context model) '("launcher" "useFuzzy" "actions")
                  (not (get model '("launcher" "useFuzzy" "actions") #f))))
   ((kit-stepper-direction "panels-launcher-wallpapers" key)
    => (lambda (direction)
         (context-set! (context model) '("launcher" "maxWallpapers")
                       (kit-step (get model '("launcher" "maxWallpapers") 9) direction 1 30 1))))
   ((member key (map (lambda (s) (string-append "panels-source-" s)) source-keywords))
    (toggle-source! model (substring key (string-length "panels-source-"))))
   ((find (lambda (name) (equal? key (string-append "panels-category-" name)))
          (shown-categories model))
    => (lambda (name) (toggle-source! model (string-append "category:" name))))
   ((equal? key "panels-command-add") (open-command! model -1) #t)
   ((kit-suffix key "panels-action-")
    => (lambda (index)
         (and (< index (length (actions model)))
              (begin (open-command! model index) #t))))
   (else #f)))

(define (item-activate! model key)
  (any (lambda (item)
         (match item
           (('switch name _ path default _)
            (and (equal? key (string-append "panels-" name))
                 (context-set! (context model) path (not (get model path default)))))
           (('stepper name _ path default from to step _)
            (let ((direction (kit-stepper-direction (string-append "panels-" name) key)))
              (and direction
                   (context-set! (context model) path
                                 (kit-step (get model path default) direction from to step)))))
           (('link name _ _ _ target)
            (and (equal? key (string-append "panels-" name))
                 (begin (set-view! model target) #t)))
           (_ #f)))
       (items model)))

(define (page-activate! model key _send!)
  (case (view model)
    ((main)
     (let ((target (assoc key '(("panels-dashboard" . dashboard) ("panels-taskbar" . taskbar)
                                ("panels-launcher" . launcher) ("panels-sidebar" . sidebar)))))
       (and target (begin (set-view! model (cdr target)) #t))))
    ((launcher) (launcher-activate! model key))
    ((command) (form-activate! model key))
    (else (item-activate! model key))))

(define (page-input! model message _send!)
  (and (eq? (view model) 'command)
       (let* ((form (form model))
              (key (kit-field-of message "key"))
              (tabbed (find (lambda (entry)
                              (equal? key (string-append "panels-field-" (car entry))))
                            form-fields)))
         ;; Tab moves the renderer's focus without activating the field.
         (when (and tabbed (member (kit-field-of message "event") '("text" "keypress")))
           (set-form-focus! form (car tabbed)))
         (let ((editor (assoc-ref (form-editors form) (form-focus form)))
               (name (and (equal? (kit-field-of message "event") "keypress")
                          (kit-field-of message "name"))))
           (cond ((equal? name "Escape")
                  (and editor (begin (set-form-focus! form #f) #t)))
                 ((equal? name "Return") (save-form! model) #t)
                 (else (and editor (kit-editor-message! editor message))))))))

(define (page-tick! _model _now) #f)

;;; Nodes

(define (item-node model item index)
  (match item
    (('switch name label path default subtext)
     (kit-toggle (string-append "panels-" name) label (get model path default) #:subtext subtext))
    (('stepper name label path default from to step subtext)
     (kit-stepper (string-append "panels-" name) label (get model path default)
                  #:subtext subtext #:from from #:to to #:step step))
    (('link name icon label status _)
     (kit-nav (string-append "panels-" name) icon label #:status status))
    (('section text)
     (kit-section (format #f "panels-heading-~a" index) text #:first? (zero? index)))))

(define (enabled-text on?) (if on? "Enabled" "Disabled"))

(define (main-nodes model)
  (list
   (kit-nav "panels-dashboard" "dashboard" "Dashboard"
            #:status (enabled-text (get model '("dashboard" "enabled") #t)))
   (kit-nav "panels-taskbar" "dock_to_bottom" "Taskbar"
            #:status (cond ((get model '("bar" "persistent") #t) "Always visible")
                           ((get model '("bar" "showOnHover") #t) "Reveal on hover")
                           (else "Reveal on drag")))
   (kit-nav "panels-launcher" "apps" "Launcher"
            #:status (enabled-text (get model '("launcher" "enabled") #t)))
   (kit-nav "panels-sidebar" "dock_to_right" "Sidebar"
            #:status (enabled-text (get model '("sidebar" "enabled") #t)))))

(define (launcher-nodes model)
  (let ((hidden (hidden-sources model))
        (mark (prefix model)))
    (append
     (list
      (kit-section "panels-general" "General" #:first? #t)
      (kit-toggle "panels-launcher-enabled" "Enabled" (get model '("launcher" "enabled") #t))
      (kit-section "panels-display" "Display")
      (kit-stepper "panels-launcher-wallpapers" "Max wallpapers"
                   (get model '("launcher" "maxWallpapers") 9) #:from 1 #:to 30)
      (kit-section "panels-behaviour" "Behaviour")
      (kit-toggle "panels-launcher-dangerous" "Enable dangerous actions"
                  (get model '("launcher" "enableDangerousActions") #f)
                  #:subtext "Allow actions that shut down or log out")
      (kit-section "panels-fuzzy" "Fuzzy search")
      (kit-toggle "panels-launcher-fuzzy" "Actions"
                  (get model '("launcher" "useFuzzy" "actions") #f))
      (kit-section "panels-filtered" "Only show when filtered")
      (kit-note "panels-filtered-note"
                (string-append "Hide these sources from general search and the background "
                               "graph. Select their filter to show them.")))
     (map (lambda (source)
            (kit-toggle (string-append "panels-source-" source)
                        (or (assoc-ref source-labels source) source)
                        (and (member source hidden) #t)
                        #:subtext (string-append mark source)))
          source-keywords)
     (list
      (kit-section "panels-categories" "Application categories")
      (kit-note "panels-categories-note"
                (format #f "Hide applications in these categories until you select the category or type its filter, such as ~agames. Category nodes stay available to select." mark)))
     (map (lambda (name)
            (kit-toggle (string-append "panels-category-" name)
                        (if (equal? name "game") "Games" (string-titlecase name))
                        (and (member (string-append "category:" name) hidden) #t)
                        #:subtext (string-append mark (category-keyword name))))
          (shown-categories model))
     (list
      (kit-section "panels-commands" "Commands")
      (kit-note "panels-commands-note"
                (string-append "Run named commands from the launcher. "
                               "Changes are saved in your Burl settings."))
      (kit-button-row "panels-command-tools"
                      (kit-button "panels-command-add" "Add command" #:icon "add")))
     (map (lambda (action index)
            (let ((name (string-of action "name"))
                  (icon (string-of action "icon"))
                  (description (string-of action "description")))
              (kit-nav (format #f "panels-action-~a" index)
                       (if (string-null? icon) "terminal" icon)
                       (if (string-null? name) "Unnamed command" name)
                       #:status
                       (string-append mark (keyword-for action)
                                      (if (flag action "enabled" #t) "" " · disabled")
                                      (if (string-null? description)
                                          ""
                                          (string-append " · " description))))))
          (actions model) (iota (length (actions model)))))))

(define (command-nodes model)
  (let* ((form (form model))
         (program (editor-text (assoc-ref (form-editors form) "executable")))
         (internal? (and (member (string-trim-both program) internal-programs) #t))
         (flag-row (lambda (name label subtext enabled?)
                     (kit-toggle (string-append "panels-flag-" name) label
                                 (assoc-ref (form-flags form) name)
                                 #:subtext subtext #:enabled? enabled?))))
    (append
     (map (lambda (entry)
            (let ((name (car entry)))
              (kit-field (string-append "panels-field-" name)
                         (assoc-ref (form-editors form) name)
                         (equal? name (form-focus form))
                         (if (and internal? (equal? name "executable"))
                             "Built-in operation"
                             (cdr entry))
                         #:supporting
                         (cond ((equal? name "executable")
                                (if internal?
                                    "Burl handles this operation internally."
                                    "Program name or absolute path"))
                               ((equal? name "arguments")
                                (string-append "Quote arguments containing spaces. Variables, "
                                               "pipes and substitutions stay literal."))
                               (else #f)))))
          form-fields)
     (list
      (flag-row "acceptArgs" "Allow extra arguments"
                (if internal?
                    "This built-in operation does not accept extra arguments."
                    "Append text typed after the exact keyword")
                (not internal?))
      (flag-row "enabled" "Enabled" #f #t)
      (flag-row "dangerous" "Requires dangerous actions enabled"
                "For commands that shut down or log out" #t)
      (and (form-error form)
           (kit-note "panels-command-error" (form-error form) #:color (kit-color "error")))
      (kit-button-row "panels-command-actions"
                      (kit-button "panels-command-save" "Save" #:icon "save" #:style 'primary)
                      (kit-button "panels-command-cancel" "Cancel" #:icon "close")
                      (and (>= (form-index form) 0)
                           (kit-button "panels-command-delete" "Delete" #:icon "delete"
                                       #:style 'danger)))))))

(define (page-nodes model)
  (apply kit-column "panels-page-body" `((width . ,(kit-width)) (gap . 4) (shrink . 0))
         (case (view model)
           ((main) (main-nodes model))
           ((launcher) (launcher-nodes model))
           ((command) (command-nodes model))
           (else (let ((rows (items model)))
                   (map (lambda (item index) (item-node model item index))
                        rows (iota (length rows))))))))
