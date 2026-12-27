(define-module (burl session-worker)
  #:use-module (burl battery-policy)
  #:use-module (burl hypr-ipc)
  #:use-module ((burl icons) #:select (icon-text))
  #:use-module (burl job)
  #:use-module ((burl system-worker) #:select (parse-action-line))
  #:use-module ((burl settings store) #:select (make-store store-set!))
  #:use-module (burl toasts)
  #:use-module (burl window-rules)
  #:use-module (hearth hub-client)
  #:use-module (json)
  #:use-module (rnrs bytevectors)
  #:use-module (ice-9 binary-ports)
  #:use-module (ice-9 ftw)
  #:use-module (ice-9 match)
  #:use-module (ice-9 textual-ports)
  #:use-module (srfi srfi-1)
  #:use-module (srfi srfi-9)
  #:use-module (srfi srfi-13)
  #:export (make-effects session-settings make-session session-upower! session-audio!
            session-network! session-bluetooth! session-tasks! session-notifications!
            session-keyboard! session-lid! session-fullscreen! session-profiles! session-mouse!
            session-hypr-event! session-settings! session-settings-failed! session-action!
            session-tick! session-state session-close!
            effect-options effect-commands effect-plan power-command make-line-splitter
            vpn-state normal-fullscreen? fullscreen-event? run-session-worker session-main))

;; Hub worker for the `burl-session` service: keep awake, focus and game mode,
;; the quick toggles, system toasts, battery and lid policy and window rules.
;; Every effect on the machine goes through an <effects> record, and every lock,
;; suspend, hibernate and screen-power change through its `power` procedure.

(define max-toasts-kept 16)
(define max-toast-text 1000)
(define max-window-queue 32)
(define window-attempts 3)
(define lock-settle-ms 1000)
(define reload-limit-ms 3000)
(define vpn-poll-ms 5000)
;; Connecting may wait for a password dialog or a browser login.
(define vpn-change-limit-ms 120000)

(define (field object key)
  (and (pair? object) (let ((e (assoc key object))) (and e (cdr e)))))
(define (items value) (if (vector? value) (vector->list value) '()))

;; The boolean at KEY, else `null`: an absent entry must not read as off.
(define (flag-at object key)
  (let ((entry (and (pair? object) (assoc key object))))
    (if (and entry (boolean? (cdr entry))) (cdr entry) 'null)))

;; A preference is on unless it is explicitly false.
(define (off? object key) (eq? #f (flag-at object key)))

;;; Settings

(define (at document . path)
  (fold (lambda (key object)
          (let ((entry (and (pair? object) (assoc key object))))
            (if entry (cdr entry) 'absent)))
        document path))

;; The pointer settings shell.json holds that Hyprland would accept.
(define (mouse-overrides document)
  (filter-map
   (match-lambda
     ((key . valid?)
      (let ((value (at document "mouse" key)))
        (and (valid? value) (cons key value)))))
   `(("accel_profile" . ,(lambda (v) (and (member v '("adaptive" "flat")) #t)))
     ("sensitivity" . ,(lambda (v) (and (real? v) (<= -1 v 1))))
     ("natural_scroll" . ,boolean?)
     ("left_handed" . ,boolean?))))

(define (session-settings document)
  (define (pick fallback ok? . path)
    (let ((value (apply at document path))) (if (ok? value) value fallback)))
  (define (flag fallback . path) (apply pick fallback boolean? path))
  (define (text fallback . path) (apply pick fallback string? path))
  (define (count fallback . path)
    (apply pick fallback (lambda (v) (and (real? v) (>= v 0))) path))
  (let ((toggles (at document "utilities" "quickToggles"))
        (vpn (vpn-config (at document "utilities" "vpn" "provider")))
        (levels (at document "general" "battery" "warnLevels")))
    `((max-toasts . ,(count 4 "utilities" "maxToasts"))
      (toast-fullscreen . ,(text "off" "utilities" "toasts" "fullscreen"))
      (toasts . ,(pick '() pair? "utilities" "toasts"))
      (warn-levels . ,(if (vector? levels) (items levels) default-warn-levels))
      (critical . ,(count 3 "general" "battery" "criticalLevel"))
      (lid-handle . ,(flag #t "general" "lid" "handle"))
      (lid-action . ,(text "sleep" "general" "lid" "action"))
      (lid-on-power . ,(text "sleep" "general" "lid" "actionOnPower"))
      (lid-docked . ,(text "nothing" "general" "lid" "actionDocked"))
      (lock-before-sleep . ,(flag #t "general" "idle" "lockBeforeSleep"))
      (sleep-action . ,(text "suspend" "general" "idle" "sleepAction"))
      (performance . ,(pick '() pair? "performance"))
      (mouse . ,(mouse-overrides document))
      (twelve-hour . ,(flag #t "services" "useTwelveHourClock"))
      (vpn . ,vpn)
      (toggles
       . ,(remove
           (lambda (id) (and (equal? id "vpn") (not vpn)))
           (delete-duplicates
            (if (vector? toggles)
                (filter-map (lambda (entry)
                              (and (not (off? entry "enabled"))
                                   (field entry "id")))
                            (items toggles))
                '("wifi" "bluetooth" "mic" "mouseAcceleration" "gameMode" "dnd"))))))))

;;; VPN

;; NAME -> (CONNECT DISCONNECT INTERFACE DISPLAY-NAME), as Burl's VPN service has it.
(define (vpn-builtin name interface)
  (match name
    ("wireguard" (list `("pkexec" "wg-quick" "up" ,interface)
                       `("pkexec" "wg-quick" "down" ,interface) interface interface))
    ("warp" (list '("warp-cli" "connect") '("warp-cli" "disconnect") "CloudflareWARP" "Warp"))
    ("netbird" (list '("netbird" "up" "--no-browser") '("netbird" "down") "wt0" "NetBird"))
    ("tailscale" (list '("tailscale" "up") '("tailscale" "down") "tailscale0" "Tailscale"))
    (_ (list (list name "up") (list name "down")
             (if (string-null? interface) name interface) name))))

;; The first enabled entry of `utilities.vpn.provider`, or #f.
(define (vpn-config providers)
  (let ((entry (and (vector? providers)
                    (find (lambda (p) (eq? #t (flag-at p "enabled"))) (items providers)))))
    (and entry
         (let* ((text (lambda (key fallback)
                        (let ((value (field entry key)))
                          (if (and (string? value) (not (string-null? value))) value fallback))))
                (name (text "name" "custom"))
                (defaults (vpn-builtin name (text "interface" "")))
                (argv (lambda (key fallback)
                        (let ((value (items (field entry key))))
                          (if (and (pair? value) (every string? value)) value fallback)))))
           `((name . ,name)
             (connect . ,(argv "connectCmd" (car defaults)))
             (disconnect . ,(argv "disconnectCmd" (cadr defaults)))
             (interface . ,(text "interface" (caddr defaults)))
             (title . ,(text "displayName" (cadddr defaults))))))))

(define (vpn-status-command name)
  (match name
    ("tailscale" '("tailscale" "status" "--json" "--peers=false"))
    ("netbird" '("netbird" "status" "--json"))
    ("warp" '("warp-cli" "status"))
    (_ '("ip" "link" "show"))))

;; "connected", "connecting", "needs-auth", "disconnected" or "error", from what
;; NAME's status command printed, or #f when it failed.
(define (vpn-state name interface output)
  (define (json) (false-if-exception (json-string->scm output)))
  (define (says word) (string-contains output word))
  (cond
   ((not output) "disconnected")
   ((equal? name "tailscale")
    (match (field (json) "BackendState")
      ("Running" "connected")
      ("Starting" "connecting")
      ((or "NeedsLogin" "NeedsMachineAuth") "needs-auth")
      (_ "disconnected")))
   ((equal? name "netbird")
    (let* ((data (json))
           (management (field data "management"))
           (problem (field management "error")))
      (cond ((not data) "error")
            ((and (eq? #t (field management "connected"))
                  (eq? #t (field (field data "signal") "connected")))
             "connected")
            ((and (string? problem)
                  (or (string-contains problem "auth") (string-contains problem "login")))
             "needs-auth")
            (else "disconnected"))))
   ((equal? name "warp")
    (cond ((says "Connected") "connected")
          ((says "Connecting") "connecting")
          ((or (says "Unable") (says "egistration") (says "register")) "needs-auth")
          ((says "Disconnected") "disconnected")
          (else "error")))
   ((and (not (string-null? interface)) (says (string-append " " interface ":"))) "connected")
   (else "disconnected")))

;;; Compositor effects

(define effect-groups
  '(("animations" ("animations:enabled" . 0))
    ("gaps" ("general:gaps_in" . 0) ("general:gaps_out" . 0))
    ("rounding" ("decoration:rounding" . 0))
    ("opacity" ("decoration:active_opacity" . 1) ("decoration:inactive_opacity" . 1)
     ("rule:performance-opaque" . 1))
    ("shadows" ("decoration:shadow:enabled" . 0))
    ("blur" ("decoration:blur:enabled" . 0))
    ("borders" ("general:border_size" . 1))
    ("tearing" ("general:allow_tearing" . 1))))

(define focus-options
  '(("animations:enabled" . 0) ("general:gaps_in" . 0) ("general:gaps_out" . 0)
    ("decoration:rounding" . 0) ("decoration:active_opacity" . 1)
    ("decoration:inactive_opacity" . 1)))

(define (group-options names)
  (append-map (lambda (name) (assoc-ref effect-groups name)) names))

(define (effect-options focus? performance? powersaver? preferences)
  (delete-duplicates
   (append (if focus? focus-options '())
           (if powersaver? (group-options '("animations" "blur" "shadows" "opacity")) '())
           (if performance?
               (group-options (filter (lambda (name) (not (off? preferences name)))
                                      (map car effect-groups)))
               '()))
   (lambda (a b) (equal? (car a) (car b)))))

(define (effect-command option)
  (match (string-split (car option) #\:)
    (("rule" name)
     (format #f "eval hl.window_rule({ name = \"~a\", match = { class = \".*\" }, opacity = \"1.0 override 1.0 override\" })"
             name))
    (parts
     (string-append "eval hl.config({ " (string-join parts " = { ") " = "
                    (number->string (cdr option))
                    (string-concatenate (make-list (- (length parts) 1) " }")) " })"))))

(define (effect-commands options) (map effect-command options))

;; A removed override can only be restored by reloading the configuration.
(define (effect-plan applied desired)
  (cond ((any (lambda (o) (not (assoc (car o) desired))) applied) 'reload)
        ((every (lambda (o) (equal? (assoc (car o) applied) o)) desired) 'none)
        (else 'apply)))

;;; Power

;; The argv for a power action, or #f for one the compositor or locker handles.
(define (power-command action)
  (case action
    ((suspend) '("loginctl" "suspend"))
    ((suspend-then-hibernate) '("loginctl" "suspend-then-hibernate"))
    ((hibernate) '("loginctl" "hibernate"))
    (else #f)))

;;; Session

(define-record-type <effects>
  (%make-effects run run-slow power query compositor dispatch hub-action notify hold save
                 persist now wall)
  effects?
  (run fx-run)               ; ARGV DONE; DONE gets the output or #f
  (run-slow fx-run-slow)     ; the same, for a program that waits on a person
  (power fx-power)           ; ACTION DONE; DONE gets success
  (query fx-query)           ; hyprctl query -> JSON or #f
  (compositor fx-compositor) ; raw request
  (dispatch fx-dispatch)     ; (LUA LEGACY) pairs
  (hub-action fx-hub-action) ; SERVICE BODY -> accepted?
  (notify fx-notify)         ; notification command -> sent?
  (hold fx-hold)             ; NAME WHAT ON?
  (save fx-save)
  (persist fx-persist)       ; PATH VALUE into shell.json -> saved?
  (now fx-now)
  (wall fx-wall))

(define* (make-effects #:key run (run-slow run) power query compositor dispatch hub-action
                       notify hold save persist now wall)
  (%make-effects run run-slow power query compositor dispatch hub-action notify hold save
                 persist now wall))

(define-record-type <session>
  (%make-session fx table)
  session?
  (fx session-fx)
  (table session-table))

(define (ref s key) (hashq-ref (session-table s) key))
(define (put! s key value) (hashq-set! (session-table s) key value))
(define (setting s key) (assq-ref (ref s 'settings) key))
(define (wanted? s name) (not (off? (setting s 'toasts) name)))
(define (now-of s) ((fx-now (session-fx s))))
(define (wall-of s) ((fx-wall (session-fx s))))

(define* (make-session fx settings #:key (saved '()) manage-llama manage-read-aloud)
  (let ((s (%make-session fx (make-hash-table))))
    (for-each
     (lambda (entry) (put! s (car entry) (cdr entry)))
     `((settings . ,settings) (manage-llama . ,manage-llama)
       (manage-read-aloud . ,manage-read-aloud)
       (boot . ,((fx-wall fx))) (serial . 0) (toasts . ()) (sticky . ())
       (battery . ,(make-battery-state)) (on-battery . #f) (percent . #f) (upower? . #f)
       (keep-awake . ,(eq? #t (field saved "keep_awake")))
       (since . ,(or (field saved "since_ms") 0))
       (focus . ,(eq? #t (field saved "focus")))
       (game-saved . ,(eq? #t (field saved "game")))
       (effects-dirty . ,(eq? #t (field saved "effects_applied")))
       (llama-stopped . ,(eq? #t (field saved "llama_stopped")))
       (read-aloud-stopped . ,(eq? #t (field saved "read_aloud_stopped")))
       (profile . #f) (profiles . ()) (applied . ()) (reload-deadline . #f)
       (lid . unknown) (lid-performed . #f) (deferred . ()) (mouse . null)
       (windows . ()) (handled . ()) (fullscreen . #f)
       (vpn . #f) (vpn-busy . #f) (vpn-checking . #f) (vpn-due . 0)))
    (when (ref s 'keep-awake) ((fx-hold fx) 'awake "idle" #t))
    (sync-effects! s)
    (apply-mouse! s)
    s))

(define (save! s)
  ((fx-save (session-fx s))
   `(("keep_awake" . ,(ref s 'keep-awake)) ("since_ms" . ,(ref s 'since))
     ("focus" . ,(ref s 'focus)) ("game" . ,(ref s 'game-saved))
     ("effects_applied" . ,(or (pair? (ref s 'applied)) (ref s 'effects-dirty)))
     ("llama_stopped" . ,(ref s 'llama-stopped))
     ("read_aloud_stopped" . ,(ref s 'read-aloud-stopped)))))

(define (toast! s toast)
  (let* ((serial (+ 1 (ref s 'serial)))
         (id (format #f "~a-~a" (ref s 'boot) serial))
         (record (append `(("id" . ,id) ("created_ms" . ,(wall-of s))) toast))
         (all (append (ref s 'toasts) (list record))))
    (put! s 'serial serial)
    (put! s 'toasts (take-right all (min max-toasts-kept (length all))))
    (when (negative? (field toast "timeout_ms"))
      (put! s 'sticky (cons id (ref s 'sticky))))))

(define (toast-if! s name toast)
  (when (and toast (wanted? s name)) (toast! s toast)))

;;; Power steps

(define (power! s action)
  ((fx-power (session-fx s)) action
   (lambda (ok?)
     (when (and (not ok?) (eq? action 'hibernate))
       (toast! s (make-toast "Hibernate failed" "Enable hibernation to use this feature."
                             "warning" #:type "warning"))))))

;; The locker needs a moment before the machine sleeps.
(define (run-steps! s steps)
  (match steps
    (() #t)
    (('lock next . rest)
     (power! s 'lock)
     (put! s 'deferred (cons (cons (+ (now-of s) lock-settle-ms) (cons next rest))
                             (ref s 'deferred))))
    ((step . rest) (power! s step) (run-steps! s rest))))

;;; Battery

(define (battery! s)
  (when (ref s 'upower?)
    (call-with-values
        (lambda ()
          (battery-step (ref s 'battery) #:now-ms (now-of s)
                        #:on-battery (ref s 'on-battery) #:percent (ref s 'percent)
                        #:levels (setting s 'warn-levels) #:critical (setting s 'critical)))
      (lambda (next effects)
        (put! s 'battery next)
        (for-each
         (match-lambda
           (('charger plugged?) (toast-if! s "chargingChanged" (charger-toast plugged?)))
           (('warn level) (toast! s (battery-toast level)))
           (('countdown seconds) (toast! s (countdown-toast seconds)))
           (('close-sticky) (put! s 'sticky '()))
           (('hibernate) (power! s 'hibernate)))
         effects)))))

;; STATE is the upower service state, or #f while it is unavailable.
(define (session-upower! s state)
  (put! s 'upower? (and state #t))
  (when state
    (let* ((display (field state "display")) (charge (field display "charge")))
      (put! s 'on-battery (eq? #t (field state "on_battery")))
      (put! s 'percent (and (equal? "present" (field display "presence"))
                            (equal? "percentage" (field charge "kind"))
                            (field charge "value"))))
    (battery! s)))

;;; Other observations

(define (default-node state kind)
  (let ((name (field (field state "defaults") kind)))
    (find (lambda (n) (and (equal? kind (field n "kind")) (equal? name (field n "name"))))
          (items (field state "nodes")))))

(define (session-audio! s state)
  (put! s 'audio state)
  (when state
    (for-each
     (lambda (kind key name-key)
       (let* ((node (default-node state kind)) (name (field node "name")))
         (when name
           (toast-if! s key
                      (device-toast kind (ref s name-key) name
                                    (or (field node "description") name)))
           (put! s name-key name))))
     '("sink" "source") '("audioOutputChanged" "audioInputChanged") '(sink-name source-name))))

(define (session-network! s state) (put! s 'network state))
(define (session-bluetooth! s state) (put! s 'bluetooth state))
(define (session-tasks! s state) (put! s 'tasks state))

;; SNAPSHOT is the notification server's, or #f once it is gone.
(define (session-notifications! s snapshot)
  (let ((before (flag-at (ref s 'notifications) "dnd"))
        (after (flag-at snapshot "dnd")))
    (put! s 'notifications snapshot)
    (when (and (boolean? before) (boolean? after) (not (eq? before after)))
      (toast-if! s "dndChanged" (dnd-toast after)))))

(define (session-keyboard! s keyboard)
  (when keyboard
    (for-each (lambda (toast) (toast! s toast))
              (keyboard-toasts (ref s 'keyboard) keyboard (lambda (name) (wanted? s name))))
    (put! s 'keyboard keyboard)))

(define (session-fullscreen! s on?) (put! s 'fullscreen on?))

(define (session-mouse! s on?)
  (when (boolean? on?) (put! s 'mouse on?)))

(define (mouse-command overrides)
  (format #f "eval hl.config({ input = { ~a } })"
          (string-join
           (map (match-lambda
                  ((key . value)
                   (format #f "~a = ~a" key
                           (cond ((boolean? value) (if value "true" "false"))
                                 ((string? value) (scm->json-string value))
                                 (else (number->string (exact->inexact value)))))))
                overrides)
           ", ")))

(define (apply-mouse! s)
  (let ((overrides (setting s 'mouse)))
    (when (pair? overrides)
      ((fx-compositor (session-fx s)) (mouse-command overrides))
      (let ((profile (assoc "accel_profile" overrides)))
        (when profile (put! s 'mouse (equal? (cdr profile) "adaptive")))))))

;; #t when the choice reached shell.json, which is where it is read back from.
(define (set-acceleration! s on?)
  (let ((profile (if on? "adaptive" "flat")))
    (let ((saved? ((fx-persist (session-fx s)) '("mouse" "accel_profile") profile)))
      (put! s 'settings
            (assq-set! (map (lambda (entry) (cons (car entry) (cdr entry))) (ref s 'settings))
                       'mouse
                       (cons (cons "accel_profile" profile)
                             (filter (lambda (entry) (not (equal? (car entry) "accel_profile")))
                                     (setting s 'mouse)))))
      (apply-mouse! s)
      saved?)))

;;; Lid

(define (lid-active? s)
  (and (setting s 'lid-handle) (boolean? (ref s 'lid))))

(define (hold-lid! s)
  ((fx-hold (session-fx s)) 'lid "handle-lid-switch" (lid-active? s)))

(define (monitor-names s)
  (filter-map (lambda (m) (field m "name")) (items ((fx-query (session-fx s)) "monitors"))))

(define (lid-changed! s closed?)
  (if closed?
      (let ((name (lid-action #:on-battery (ref s 'on-battery)
                              #:docked (lid-docked? (monitor-names s))
                              #:action (setting s 'lid-action)
                              #:action-on-power (setting s 'lid-on-power)
                              #:action-docked (setting s 'lid-docked))))
        (put! s 'lid-performed name)
        (run-steps! s (lid-close-steps name (setting s 'lock-before-sleep)
                                       (setting s 'sleep-action))))
      (let ((steps (lid-open-steps (ref s 'lid-performed))))
        (put! s 'lid-performed #f)
        ;; Opening cancels a sleep that was still waiting for the locker.
        (put! s 'deferred '())
        (run-steps! s steps))))

;; CLOSED is a boolean, or `none` on a machine without a lid.  The first reading
;; only records it, so a restart with the lid shut does nothing.
(define (session-lid! s closed)
  (let ((before (ref s 'lid)))
    (unless (eq? before closed)
      (put! s 'lid closed)
      (when (or (eq? before 'unknown) (eq? before 'none) (eq? closed 'none))
        (hold-lid! s))
      (when (and (boolean? before) (boolean? closed) (setting s 'lid-handle))
        (lid-changed! s closed)))))

;;; Compositor effects and game mode

(define (game? s) (equal? (ref s 'profile) "performance"))
(define (powersaver? s) (equal? (ref s 'profile) "power-saver"))

(define (desired-effects s)
  (effect-options (ref s 'focus) (game? s) (powersaver? s) (setting s 'performance)))

(define (apply-effects! s desired)
  (for-each (fx-compositor (session-fx s)) (effect-commands desired))
  (put! s 'applied desired))

(define (begin-reload! s)
  (put! s 'reload-deadline (+ (now-of s) reload-limit-ms))
  ((fx-compositor (session-fx s)) "reload"))

(define (sync-effects! s)
  (unless (ref s 'reload-deadline)
    (let ((desired (desired-effects s)))
      (cond
       ;; Overrides left by an earlier run are unknown here; before the first
       ;; profile reading the desired set is incomplete.
       ((and (ref s 'effects-dirty) (ref s 'profile))
        (put! s 'effects-dirty #f)
        (begin-reload! s))
       (else
        (case (effect-plan (ref s 'applied) desired)
          ((apply) (apply-effects! s desired))
          ((reload) (begin-reload! s))))))))

;; The compositor dropped every override, whoever asked for the reload.
(define (reloaded! s)
  (put! s 'reload-deadline #f)
  (put! s 'applied '())
  (apply-effects! s (desired-effects s))
  (apply-mouse! s))

(define stop-expression
  "(let ((svc (lookup-service '~a))) (and svc (service-running-value svc) (begin (stop-service svc) (not (service-running-value svc)))))")

;; Only a service this mode found running and stopped is started again.
(define (manage-service! s managed? wanted-stopped? service stopped-key busy-key)
  (when (and managed? (not (ref s busy-key)))
    (cond
     ((and (wanted-stopped?) (not (ref s stopped-key)))
      (put! s busy-key #t)
      ((fx-run (session-fx s))
       (list "herd" "eval" "root" (format #f stop-expression service))
       (lambda (output)
         (put! s busy-key #f)
         (when (and output
                    (equal? "#t" (last (string-split (string-trim-both output) #\newline))))
           (put! s stopped-key #t)
           (save! s)
           (manage-service! s managed? wanted-stopped? service stopped-key busy-key)))))
     ((and (not (wanted-stopped?)) (ref s stopped-key))
      (put! s stopped-key #f)
      (save! s)
      ((fx-run (session-fx s)) (list "herd" "start" service) (const #t))))))

(define (manage-services! s)
  (when (ref s 'profile)
    (manage-service! s (ref s 'manage-llama)
                     (lambda () (and (game? s)
                                     (not (off? (setting s 'performance) "stopLlama"))))
                     "llama-server" 'llama-stopped 'llama-busy)
    (manage-service! s (ref s 'manage-read-aloud) (lambda () (game? s))
                     "read-aloud" 'read-aloud-stopped 'read-aloud-busy)))

;; PROFILES is the `power` object of the burl-system service.
(define (session-profiles! s profiles)
  (let ((active (field profiles "profile")))
    (put! s 'profiles (items (field profiles "profiles")))
    (when (and (string? active) (not (equal? active (ref s 'profile))))
      (put! s 'profile active)
      (sync-effects! s)
      (manage-services! s)
      (unless (eq? (game? s) (ref s 'game-saved))
        (put! s 'game-saved (game? s))
        (toast-if! s "gameModeChanged" (game-mode-toast (game? s))))
      (save! s))))

;;; Window rules

(define (session-hypr-event! s line)
  (let ((event (parse-hypr-event line)))
    (cond
     ((not event) #f)
     ((equal? (car event) "configreloaded") (reloaded! s))
     (else
      (let ((window (event-window event)))
        (when (and window
                   (find-window-rule default-window-rules (cdr window) (cdr window))
                   (< (length (ref s 'windows)) max-window-queue))
          (put! s 'windows
                (append (ref s 'windows)
                        (list (list (car window) (cdr window) window-attempts))))))))))

(define (windows! s)
  (when (pair? (ref s 'windows))
    (let* ((fx (session-fx s))
           (clients (items ((fx-query fx) "clients")))
           (monitors (items ((fx-query fx) "monitors")))
           (queue (ref s 'windows)))
      (put! s 'windows '())
      (for-each
       (match-lambda
         ((at title attempts)
          (let ((client (find (lambda (c) (equal? at (field c "address"))) clients)))
            (cond
             (client
              (let ((rule (find-window-rule default-window-rules title
                                            (or (field client "initialTitle") title))))
                (when rule
                  (call-with-values (lambda () (rate-limit (ref s 'handled) at (now-of s)))
                    (lambda (allowed? table)
                      (put! s 'handled table)
                      (when allowed?
                        (let ((commands (rule-commands rule client
                                                       (client-monitor client monitors))))
                          (when (pair? commands) ((fx-dispatch fx) commands)))))))))
             ((> attempts 1)
              (put! s 'windows
                    (append (ref s 'windows) (list (list at title (- attempts 1))))))))))
       queue))))

;;; Actions

(define (vpn-toast state title)
  (match state
    ("connected" (make-toast "VPN connected" (string-append "Connected to " title) "key"))
    ("disconnected"
     (make-toast "VPN disconnected" (string-append "Disconnected from " title) "key"))
    ("needs-auth" (make-toast "VPN authentication required"
                              (string-append title ": Authentication required") "lock"))
    ("error" (make-toast "VPN error" (string-append title ": Unknown error") "error"))
    (_ #f)))

(define (check-vpn! s)
  (let ((vpn (setting s 'vpn)))
    (put! s 'vpn-checking #t)
    (put! s 'vpn-due (+ (now-of s) vpn-poll-ms))
    ((fx-run (session-fx s)) (vpn-status-command (assq-ref vpn 'name))
     (lambda (output)
       (put! s 'vpn-checking #f)
       ;; The provider may have changed while its command ran.
       (when (equal? vpn (setting s 'vpn))
         (let ((before (ref s 'vpn))
               (state (vpn-state (assq-ref vpn 'name) (assq-ref vpn 'interface) output)))
           (put! s 'vpn state)
           (when (and before (not (equal? before state)))
             (toast-if! s "vpnChanged" (vpn-toast state (assq-ref vpn 'title))))))))))

(define (set-vpn! s on? reply)
  (let ((argv (assq-ref (setting s 'vpn) (if on? 'connect 'disconnect))))
    (put! s 'vpn-busy #t)
    ((fx-run-slow (session-fx s)) argv
     (lambda (output)
       (put! s 'vpn-busy #f)
       (put! s 'vpn-due 0)
       (if output
           (reply "applied" #f)
           (reply "failed" (string-append (car argv) " failed")))))))

(define (vpn-value s)
  (let ((state (ref s 'vpn)))
    (if (and (setting s 'vpn) state (not (ref s 'vpn-busy)))
        (equal? state "connected")
        'null)))

(define (bluetooth-adapters s) (items (field (ref s 'bluetooth) "adapters")))
(define (bluetooth-powered s)
  (and (any (lambda (a) (eq? #t (field a "powered"))) (bluetooth-adapters s)) #t))

(define (mic-node s) (and (ref s 'audio) (default-node (ref s 'audio) "source")))

(define (tasks-flag s . path) (eq? #t (apply at (ref s 'tasks) path)))

(define (toggle-value s id)
  (cond
   ((equal? id "wifi") (flag-at (ref s 'network) "wifi_enabled"))
   ((equal? id "bluetooth") (if (pair? (bluetooth-adapters s)) (bluetooth-powered s) 'null))
   ((equal? id "mic") (let ((mute (flag-at (mic-node s) "mute")))
                        (if (boolean? mute) (not mute) mute)))
   ((equal? id "mouseAcceleration") (ref s 'mouse))
   ((equal? id "gameMode") (if (member "performance" (ref s 'profiles)) (game? s) 'null))
   ((equal? id "dnd") (flag-at (ref s 'notifications) "dnd"))
   ((equal? id "keepAwake") (ref s 'keep-awake))
   ((equal? id "focusMode") (ref s 'focus))
   ((equal? id "vpn") (vpn-value s))
   ((equal? id "breakReminders")
    (if (ref s 'tasks) (tasks-flag s "pomodoro" "enabled") 'null))
   ((equal? id "clockInReminders")
    (if (ref s 'tasks) (tasks-flag s "prefs" "clock-in-reminders") 'null))
   (else 'null)))

(define (set-keep-awake! s on? announce?)
  (unless (eq? on? (ref s 'keep-awake))
    (put! s 'keep-awake on?)
    (when on? (put! s 'since (wall-of s)))
    ;; Idle only: a sleep inhibitor would also refuse explicit suspend, the lid
    ;; and the critical-battery hibernate.
    ((fx-hold (session-fx s)) 'awake "idle" on?)
    (when announce? (toast! s (keep-awake-toast on?)))
    (save! s)))

(define (set-focus! s on?)
  (unless (eq? on? (ref s 'focus))
    (put! s 'focus on?)
    (sync-effects! s)
    (toast! s (focus-toast on?))
    (save! s)))

;; REPLY gets "applied", "rejected" or "failed" and an error string or #f.
(define (run-command! s argv reply)
  ((fx-run (session-fx s)) argv
   (lambda (output)
     (if output
         (reply "applied" #f)
         (reply "failed" (string-append (car argv) " failed"))))))

(define (accepted reply ok? otherwise)
  (if ok? (reply "applied" #f) (reply "failed" otherwise)))

(define (set-toggle! s id on? announce? reply)
  (define fx (session-fx s))
  (cond
   ((eq? 'null (toggle-value s id)) (reply "rejected" "Not available"))
   ((equal? id "wifi")
    (run-command! s (list "nmcli" "radio" "wifi" (if on? "on" "off")) reply))
   ((equal? id "bluetooth")
    (run-command! s (list "bluetoothctl" "power" (if on? "on" "off")) reply))
   ((equal? id "mic")
    (let ((node (mic-node s)))
      (accepted reply
                ((fx-hub-action fx) "audio"
                 `(("session" . ,(field (ref s 'audio) "session"))
                   ("id" . ,(field node "id"))
                   ("serial" . ,(field node "serial"))
                   ("action" . (("action" . "mute") ("value" . ,(not on?))))))
                "Audio service unavailable")))
   ((equal? id "mouseAcceleration")
    (accepted reply (set-acceleration! s on?) "Could not save mouse settings"))
   ((equal? id "gameMode")
    (accepted reply
              ((fx-hub-action fx) "burl-system"
               `(("action" . "set_profile") ("profile" . ,(if on? "performance" "balanced"))))
              "Power service unavailable"))
   ((equal? id "dnd")
    (notify! s `(("type" . "set_dnd") ("value" . ,on?)) reply))
   ((equal? id "keepAwake") (set-keep-awake! s on? announce?) (reply "applied" #f))
   ((equal? id "focusMode") (set-focus! s on?) (reply "applied" #f))
   ((equal? id "vpn") (set-vpn! s on? reply))
   ((member id '("breakReminders" "clockInReminders"))
    (if (eq? on? (toggle-value s id))
        (reply "applied" #f)
        (run-command! s (list "emacsclient" "-e"
                              (if (equal? id "breakReminders")
                                  "(sn-tasks/toggle-break-reminders)"
                                  "(sn-tasks/toggle-clock-in-reminders)"))
                      reply)))
   (else (reply "rejected" "Unknown toggle"))))

(define (pip! s reply)
  (let* ((fx (session-fx s))
         (window ((fx-query fx) "activewindow"))
         (commands (if (pair? window)
                       (pip-commands window
                                     (client-monitor window (items ((fx-query fx) "monitors"))))
                       '())))
    (if (null? commands)
        (reply "rejected" "No floating window")
        (begin ((fx-dispatch fx) commands) (reply "applied" #f)))))

;; COMMAND goes to the notification server, against the state last seen from it.
(define (notify! s command reply)
  (let ((snapshot (ref s 'notifications)))
    (put! s 'serial (+ 1 (ref s 'serial)))
    (accepted reply
              ((fx-notify (session-fx s))
               `(("request_id" . ,(ref s 'serial))
                 ("epoch" . ,(field snapshot "epoch"))
                 ("revision" . ,(field snapshot "revision"))
                 ("command" . ,command)))
              "Notification server unavailable")))

(define (requested-toast! s request reply)
  (let ((type (field request "type")) (title (field request "title"))
        (message (field request "message")) (icon (field request "icon")))
    (define (text? value) (and (string? value) (<= (string-length value) max-toast-text)))
    (if (and (member type '("info" "success" "warning" "error")) (text? title) (text? message))
        (begin
          (toast! s (make-toast title message
                                (if (and (string? icon) (false-if-exception (icon-text icon)))
                                    icon
                                    "info")
                                #:type type))
          (reply "applied" #f))
        (reply "rejected" "Not a toast"))))

;; REQUEST is {"action": "toggle"|"set"|"pip"|"clear_notifications"|"toast", ...}:
;; the toggles take "id", "value" and "announce", a toast "type", "title",
;; "message" and "icon".
(define (session-action! s request reply)
  (let ((id (field request "id")) (announce? (eq? #t (field request "announce"))))
    (match (field request "action")
      ((and action (or "toggle" "set"))
       (let ((current (and (string? id) (toggle-value s id)))
             (value (and (pair? request) (assoc "value" request))))
         (cond ((not (boolean? current)) (reply "rejected" "Not available"))
               ((equal? action "toggle") (set-toggle! s id (not current) announce? reply))
               ((and value (boolean? (cdr value))) (set-toggle! s id (cdr value) announce? reply))
               (else (reply "rejected" "Value must be a boolean")))))
      ("pip" (pip! s reply))
      ("clear_notifications" (notify! s '(("type" . "clear_all")) reply))
      ("toast" (requested-toast! s request reply))
      (_ (reply "rejected" "Unknown action")))))

;;; Settings, time and state

(define (session-settings! s settings)
  (let ((mouse (setting s 'mouse))
        (vpn (setting s 'vpn)))
    (put! s 'settings settings)
    (unless (equal? vpn (setting s 'vpn))
      (put! s 'vpn #f)
      (put! s 'vpn-due 0))
    (unless (equal? mouse (setting s 'mouse)) (apply-mouse! s)))
  (hold-lid! s)
  (sync-effects! s)
  (manage-services! s)
  (toast-if! s "configLoaded"
             (make-toast "Config loaded" "Config loaded successfully!" "rule_settings")))

(define (session-settings-failed! s message)
  (toast! s (make-toast "Failed to parse config" message "settings_alert" #:type "warning")))

(define (session-tick! s)
  (let* ((now (now-of s))
         (due (filter (lambda (entry) (<= (car entry) now)) (ref s 'deferred))))
    (when (pair? due)
      (put! s 'deferred (remove (lambda (entry) (<= (car entry) now)) (ref s 'deferred)))
      (for-each (lambda (entry) (run-steps! s (cdr entry))) due))
    (when (battery-countdown-pending? (ref s 'battery)) (battery! s))
    (let ((deadline (ref s 'reload-deadline)))
      (when (and deadline (>= now deadline)) (reloaded! s)))
    (when (and (setting s 'vpn) (not (ref s 'vpn-checking)) (>= now (ref s 'vpn-due)))
      (check-vpn! s))
    (windows! s)))

(define (time-text epoch-ms twelve-hour?)
  (strftime (if twelve-hour? "%I:%M %p" "%H:%M") (localtime (quotient epoch-ms 1000))))

(define (session-state s)
  (let ((toggles (setting s 'toggles)))
    `(("keep_awake" . (("enabled" . ,(ref s 'keep-awake))
                       ("since" . ,(if (ref s 'keep-awake)
                                       (time-text (ref s 'since) (setting s 'twelve-hour))
                                       'null))))
      ("focus" . ,(ref s 'focus))
      ("toggle_order" . ,(list->vector toggles))
      ("toggles" . ,(map (lambda (id) (cons id (toggle-value s id)))
                         (delete-duplicates
                          (append toggles '("keepAwake" "focusMode" "dnd" "gameMode")))))
      ("fullscreen" . ,(ref s 'fullscreen))
      ("toast_fullscreen" . ,(setting s 'toast-fullscreen))
      ("max_toasts" . ,(setting s 'max-toasts))
      ("toasts" . ,(list->vector (ref s 'toasts)))
      ("sticky" . ,(list->vector (ref s 'sticky))))))

(define (session-close! s)
  (let ((hold (fx-hold (session-fx s))))
    (hold 'awake "idle" #f)
    (hold 'lid "handle-lid-switch" #f)))

;;; Process plumbing

(define heartbeat-ms 5000)
(define max-line (* 4 1024 1024))

(define (monotonic-ms) (quotient (* 1000 (get-internal-real-time)) internal-time-units-per-second))
(define (epoch-ms) (let ((t (gettimeofday))) (+ (* 1000 (car t)) (quotient (cdr t) 1000))))

;; A procedure from a bytevector chunk to the complete lines it finishes.  A
;; line longer than LIMIT is dropped.
(define (make-line-splitter limit)
  (let ((pieces '()) (size 0) (dropping? #f))
    (lambda (chunk)
      (let ((total (bytevector-length chunk)) (lines '()))
        (define (keep! start end)
          (let ((length (- end start)))
            (cond (dropping? #f)
                  ((> (+ size length) limit) (set! dropping? #t) (set! pieces '()) (set! size 0))
                  (else (let ((piece (make-bytevector length)))
                          (bytevector-copy! chunk start piece 0 length)
                          (set! pieces (cons piece pieces))
                          (set! size (+ size length)))))))
        (define (finish!)
          (unless dropping?
            (let ((line (make-bytevector size)))
              (fold (lambda (piece at)
                      (bytevector-copy! piece 0 line at (bytevector-length piece))
                      (+ at (bytevector-length piece)))
                    0 (reverse pieces))
              (let ((text (false-if-exception (utf8->string line))))
                (when text (set! lines (cons text lines))))))
          (set! pieces '()) (set! size 0) (set! dropping? #f))
        (let loop ((start 0) (i 0))
          (cond ((= i total) (keep! start i))
                ((= 10 (bytevector-u8-ref chunk i))
                 (keep! start i) (finish!) (loop (+ i 1) (+ i 1)))
                (else (loop start (+ i 1)))))
        (reverse lines)))))

(define (normal-fullscreen? clients monitors)
  (let ((shown (append-map (lambda (m)
                             (filter-map (lambda (key) (field (field m key) "id"))
                                         '("activeWorkspace" "specialWorkspace")))
                           monitors)))
    (any (lambda (c)
           (and (eqv? 2 (field c "fullscreen"))
                (member (field (field c "workspace") "id") shown)
                #t))
         clients)))

;; Whether a Hyprland event can change which windows are fullscreen on screen.
(define (fullscreen-event? line)
  (let ((end (string-contains line ">>")))
    (and end
         (member (substring line 0 end)
                 '("fullscreen" "openwindow" "closewindow" "movewindow" "movewindowv2"
                   "workspace" "workspacev2" "focusedmon" "activespecial" "moveworkspace"
                   "monitoradded" "monitorremoved"))
         #t)))

(define (xdg variable fallback)
  (let ((value (getenv variable)))
    (if (and value (string-prefix? "/" value))
        value
        (string-append (or (getenv "HOME") "") fallback))))

(define (state-file)
  (string-append (xdg "XDG_STATE_HOME" "/.local/state") "/burl/session.json"))
(define (settings-file)
  (string-append (xdg "XDG_CONFIG_HOME" "/.config") "/burl/shell.json"))

(define (read-json file)
  (false-if-exception (call-with-input-file file (lambda (p) (json-string->scm (get-string-all p))))))

(define (make-directories dir)
  (unless (file-exists? dir)
    (make-directories (dirname dir))
    (false-if-exception (mkdir dir #o700))))

(define (write-state! file data)
  (catch 'system-error
    (lambda ()
      (make-directories (dirname file))
      (let ((temporary (string-append file ".tmp")))
        (call-with-output-file temporary (lambda (p) (display (scm->json-string data) p)))
        (rename-file temporary file)))
    (lambda args (format (current-error-port) "burl-session: cannot save state: ~s\n" args))))

(define (lid-state)
  (let* ((root "/proc/acpi/button/lid")
         (lids (and (file-exists? root)
                    (scandir root (lambda (n) (not (member n '("." ".."))))))))
    (if (pair? lids)
        (let ((text (false-if-exception
                     (call-with-input-file (string-append root "/" (car lids) "/state")
                       get-string-all))))
          (and text (and (string-contains text "closed") #t)))
        'none)))

(define (read-keyboard)
  (let* ((devices (hypr-json "devices"))
         (main (find (lambda (k) (eq? #t (field k "main"))) (items (field devices "keyboards")))))
    (and main
         `((caps . ,(eq? #t (field main "capsLock")))
           (num . ,(eq? #t (field main "numLock")))
           (layout . ,(field main "active_keymap"))))))

(define (readable? port) (pair? (car (select (list port) '() '() 0))))

(define (connect-unix path)
  (and path
       (let ((sock (socket AF_UNIX SOCK_STREAM 0)))
         (catch 'system-error
           (lambda () (connect sock AF_UNIX path) sock)
           (lambda _ (close-port sock) #f)))))

;; A reconnecting line source: (drain HANDLE) returns the socket or #f.
(define (make-line-socket path on-lost)
  (let ((sock #f) (split #f) (retry-at 0))
    (define (lose!)
      (false-if-exception (close-port sock))
      (set! sock #f)
      (set! retry-at (+ (monotonic-ms) 5000))
      (on-lost))
    (values
     (lambda (handle)
       (when (and (not sock) (>= (monotonic-ms) retry-at))
         (set! sock (connect-unix (path)))
         (set! split (make-line-splitter max-line))
         (unless sock (set! retry-at (+ (monotonic-ms) 5000))))
       (let loop ((budget 64))
         (when (and sock (positive? budget) (readable? sock))
           (let* ((buffer (make-bytevector 65536))
                  (count (catch 'system-error
                           (lambda () (recv! sock buffer))
                           (lambda _ 0))))
             (if (zero? count)
                 (lose!)
                 (let ((chunk (make-bytevector count)))
                   (bytevector-copy! buffer 0 chunk 0 count)
                   (for-each handle (split chunk))
                   (loop (- budget 1)))))))
       sock)
     (lambda (value)
       (and sock
            (catch 'system-error
              (lambda ()
                (let ((bytes (string->utf8 (string-append (scm->json-string value) "\n"))))
                  (send sock bytes)
                  #t))
              (lambda _ (lose!) #f)))))))

(define (spawn-quiet argv input)
  (let ((null (open-file "/dev/null" "r+")))
    (dynamic-wind
      (lambda () #t)
      (lambda ()
        (catch 'system-error
          (lambda ()
            (spawn (car argv) argv #:input (or input null) #:output null
                   #:error (current-error-port)))
          (lambda _ #f)))
      (lambda () (close-port null)))))

;; The guarded lock beside this worker.
(define (lock-program)
  (string-append (dirname (dirname (dirname (%search-load-path "burl/session-worker.scm"))))
                 "/libexec/lock"))

(define (run-session-worker)
  (let ((hub (make-hub-client #:label "burl-session"))
        (jobs '()) (holds '()) (orphans '()) (locker #f) (request 0)
        (in (current-input-port)) (out (current-output-port))
        (split-input (make-line-splitter 65536))
        (session #f) (last-state #f) (last-emit 0) (next '()) (stamp 'unread)
        (fullscreen-stale? #f) (mouse-stale? #f))
    (define (emit! value)
      (display (scm->json-string value) out)
      (newline out)
      (force-output out))
    (define (run! argv done)
      (run-for! 3000 argv done))
    (define (run-for! limit argv done)
      (catch #t
        (lambda ()
          (set! jobs (cons (cons (start-job (car argv) argv #:search-path? #t #:timeout-ms limit)
                                 done)
                           jobs)))
        (lambda _ (done #f))))
    (define (poll-jobs!)
      (let ((polling jobs))
        (set! jobs '())
        (let ((remaining
               (filter (lambda (entry)
                         (let ((result (poll-job (car entry))))
                           (cond ((not result) #t)
                                 (else ((cdr entry) (and (pair? result) (car result))) #f))))
                       polling)))
          (set! jobs (append remaining jobs)))))
    (define (lock! done)
      (if (and locker (zero? (car (waitpid locker WNOHANG))))
          (done #t)
          (begin
            (set! locker (spawn-quiet
                          (list "/bin/sh" "-c" (or (getenv "BURL_LOCK_COMMAND") "exec \"$0\"")
                                (lock-program))
                          #f))
            (done (and locker #t)))))
    (define (power! action done)
      (case action
        ((lock) (lock! done))
        ((dpms-off dpms-on)
         (let ((state (if (eq? action 'dpms-off) "disable" "enable")))
           (done (hypr-dispatch!
                  (list (list (format #f "hl.dsp.dpms({ action = \"~a\" })" state)
                              (if (eq? action 'dpms-off) "dpms off" "dpms on")))))))
        (else (run! (power-command action) (lambda (output) (done (and output #t)))))))
    ;; The inhibitor lives as long as `cat` has a writer, so it cannot outlast
    ;; this process.
    (define (hold! name what on?)
      (let ((held (assq name holds)))
        (cond
         ((and on? (not held))
          (let* ((ends (pipe))
                 (pid (spawn-quiet (list "/run/current-system/profile/bin/elogind-inhibit"
                                         (string-append "--what=" what) "--who=burl"
                                         "--why=Burl session policy" "--mode=block" "cat")
                                   (car ends))))
            (close-port (car ends))
            (if pid
                (set! holds (acons name (cons pid (cdr ends)) holds))
                (close-port (cdr ends)))))
         ((and (not on?) held)
          (close-port (cddr held))
          (set! orphans (cons (cadr held) orphans))
          (set! holds (alist-delete name holds eq?))))))
    (define (reap!)
      (set! orphans (filter (lambda (pid) (zero? (car (waitpid pid WNOHANG)))) orphans)))
    (define-values (notifications-drain notifications-send)
      (make-line-socket
       (lambda ()
         (let ((runtime (getenv "XDG_RUNTIME_DIR")))
           (and runtime (string-append runtime "/hearth/notifications.sock"))))
       (lambda () (when session (session-notifications! session #f)))))
    (define-values (events-drain _events-send)
      (make-line-socket
       (lambda ()
         (let ((path (hypr-socket-path)))
           (and path (string-append (dirname path) "/.socket2.sock"))))
       (const #t)))
    (define fx
      (make-effects
       #:run run!
       #:run-slow (lambda (argv done) (run-for! vpn-change-limit-ms argv done))
       #:power power!
       #:query hypr-json
       #:compositor (lambda (command) (hypr-request command #:timeout-ms 1000))
       #:dispatch hypr-dispatch!
       #:hub-action (lambda (service body)
                      (set! request (+ request 1))
                      (and (hub-client-connected? hub)
                           (hub-client-action! hub service body
                                               #:request-id (format #f "session-~a" request))
                           #t))
       #:notify notifications-send
       #:hold hold!
       #:save (lambda (data) (write-state! (state-file) data))
       #:persist (lambda (path value) (persist! path value))
       #:now monotonic-ms
       #:wall epoch-ms))
    (define (settings-stamp)
      (let ((info (false-if-exception (stat (settings-file)))))
        (and info (cons (stat:mtime info) (stat:mtimensec info)))))
    ;; Outside changes are taken in first, so that skipping the reload of this
    ;; write does not lose them.
    (define (persist! path value)
      (load-settings!)
      (and (store-set! (make-store (settings-file)) path value)
           (begin (set! stamp (settings-stamp)) #t)))
    (define (load-settings!)
      (let* ((file (settings-file))
             (mtime (settings-stamp)))
        (unless (equal? mtime stamp)
          (let ((first? (eq? stamp 'unread))
                (document (if mtime (read-json file) '())))
            (set! stamp mtime)
            (cond (first? (set! next (session-settings (or document '()))))
                  (document (session-settings! session (session-settings document)))
                  (else (session-settings-failed! session "shell.json is not valid JSON")))))))
    (define (handle-hub-event! event)
      (let* ((type (field event "type"))
             (handler (assoc-ref `(("upower" . ,session-upower!) ("audio" . ,session-audio!)
                                   ("network" . ,session-network!)
                                   ("bluetooth" . ,session-bluetooth!)
                                   ("burl-tasks" . ,session-tasks!)
                                   ("burl-system"
                                    . ,(lambda (session state)
                                         (let ((power (field state "power")))
                                           (when power (session-profiles! session power))))))
                                 (field event "service"))))
        (when (and handler (member type '("observation" "unavailable")))
          (let* ((body (field event "body"))
                 (state (and (equal? "available" (field body "status")) (field body "state"))))
            (handler session (and (pair? state) state))))))
    (define (handle-line! line)
      (let ((action (parse-action-line line)))
        (when action
          (session-action! session (cdr action)
                           (lambda (status error-text)
                             (emit! `(("type" . "result") ("request_id" . ,(car action))
                                      ("status" . ,status)
                                      ("error" . ,(or error-text 'null)))))))))
    (define (every-ms period procedure)
      (let ((due 0))
        (lambda* (#:optional now?)
          (when (or now? (>= (monotonic-ms) due))
            (set! due (+ (monotonic-ms) period))
            (procedure)))))
    ;; Events drive these two; the period only covers a lost event socket.
    (define read-fullscreen!
      (every-ms 10000
                (lambda ()
                  (let ((clients (hypr-json "clients")) (monitors (hypr-json "monitors")))
                    (when (and clients monitors)
                      (session-fullscreen!
                       session (normal-fullscreen? (items clients) (items monitors))))))))
    (define read-mouse!
      (every-ms 10000
                (lambda ()
                  (let ((option (hypr-json "getoption input:accel_profile")))
                    (when option
                      (session-mouse! session (equal? "adaptive" (field option "str"))))))))
    (define polls
      (list
       (every-ms 500 (lambda ()
                       (session-keyboard! session (read-keyboard))
                       (let ((lid (lid-state)))
                         (session-lid! session lid))))
       (every-ms 2000 load-settings!)))
    (setvbuf out 'line)
    (setvbuf in 'block 65536)
    (sigaction SIGPIPE SIG_IGN)
    (load-settings!)
    (set! session
          (make-session fx next
                        #:saved (or (read-json (state-file)) '())
                        #:manage-llama (equal? "1" (getenv "BURL_MANAGE_LLAMA"))
                        #:manage-read-aloud (equal? "1" (getenv "BURL_MANAGE_READ_ALOUD"))))
    (for-each (lambda (service) (hub-client-subscribe! hub service))
              '("upower" "audio" "network" "bluetooth" "burl-tasks" "burl-system"))
    (dynamic-wind
      (const #t)
      (lambda ()
        (let loop ()
          (for-each handle-hub-event! (hub-client-poll! hub))
          (let ((notifications
                 (notifications-drain
                  (lambda (line)
                    (let ((message (false-if-exception (json-string->scm line))))
                      (let ((snapshot (field message "snapshot")))
                        (when snapshot (session-notifications! session snapshot)))))))
                (events (events-drain
                         (lambda (line)
                           (when (fullscreen-event? line) (set! fullscreen-stale? #t))
                           (when (string-prefix? "configreloaded>>" line) (set! mouse-stale? #t))
                           (session-hypr-event! session line)))))
            (for-each (lambda (poll) (poll)) polls)
            (read-fullscreen! fullscreen-stale?)
            (read-mouse! mouse-stale?)
            (set! fullscreen-stale? #f)
            (set! mouse-stale? #f)
            (poll-jobs!)
            (reap!)
            (session-tick! session)
            (let ((state (session-state session)) (now (monotonic-ms)))
              (when (or (not (equal? state last-state)) (>= (- now last-emit) heartbeat-ms))
                (set! last-state state)
                (set! last-emit now)
                (emit! `(("version" . 1) ("service" . "burl-session") ("status" . "available")
                         ("observed_at_ms" . ,(epoch-ms)) ("state" . ,state)
                         ("error" . null)))))
            (let ((ready (car (select (cons in (filter identity
                                                       (list (hub-client-read-port hub)
                                                             notifications events)))
                                      '() '() 0 (if (null? jobs) 100000 20000)))))
              (if (memq in ready)
                  (let ((chunk (get-bytevector-some in)))
                    (unless (eof-object? chunk)
                      (for-each handle-line! (split-input chunk))
                      (loop)))
                  (loop))))))
      (lambda ()
        (session-close! session)
        (hub-client-close! hub)))))

;;; Clients of the hub service

(define (wait-on ports ms)
  (car (select ports '() '() (quotient ms 1000) (* 1000 (remainder ms 1000)))))

;; A panel's private worker: relays the hub service over standard streams.
(define (run-bridge)
  (let ((hub (make-hub-client #:label "burl-session-bridge"))
        (in (current-input-port))
        (split (make-line-splitter 65536)))
    (define (emit! value)
      (display (scm->json-string value))
      (newline)
      (force-output))
    (define (result id status error-text)
      (emit! `(("type" . "result") ("request_id" . ,id) ("status" . ,status)
               ("error" . ,error-text))))
    (define (handle-event! event)
      (match (field event "type")
        ("observation" (emit! (field event "body")))
        ("unavailable" (emit! '(("type" . "unavailable"))))
        ("result" (let ((body (field event "body")))
                    (result (field event "request_id") (field body "status")
                            (or (field body "error") 'null))))
        (_ #f)))
    (define (handle-line! line)
      (let ((action (parse-action-line line)))
        (when action
          (hub-client-action! hub "burl-session" (cdr action) #:request-id (car action)))))
    (setvbuf in 'block 65536)
    (hub-client-subscribe! hub "burl-session")
    (let loop ()
      (for-each handle-event! (hub-client-poll! hub))
      (let ((ready (wait-on (cons in (filter identity (list (hub-client-read-port hub)))) 100)))
        (if (memq in ready)
            (let ((chunk (get-bytevector-some in)))
              (unless (eof-object? chunk)
                (for-each handle-line! (split chunk))
                (loop)))
            (loop))))))

;; Sends one action, for keybinds.  Returns the exit status.
(define (run-control request)
  (let ((hub (make-hub-client #:label "burl-session-ctl"))
        (deadline (+ (monotonic-ms) 3000)))
    (hub-client-subscribe! hub "burl-session")
    (let loop ((sent? #f))
      (let ((events (hub-client-poll! hub)))
        (cond
         ((find (lambda (e) (equal? "result" (field e "type"))) events)
          => (lambda (e)
               (let ((body (field e "body")))
                 (if (equal? "applied" (field body "status"))
                     0
                     (begin (format (current-error-port) "~a\n" (field body "error")) 1)))))
         ((>= (monotonic-ms) deadline)
          (format (current-error-port) "burl-session did not answer\n")
          1)
         (else
          ;; An action sent before the first observation finds no toggle values.
          (let ((ready? (any (lambda (e) (equal? "observation" (field e "type"))) events)))
            (when (and ready? (not sent?))
              (hub-client-action! hub "burl-session" request #:request-id "ctl"))
            (wait-on (filter identity (list (hub-client-read-port hub))) 50)
            (loop (or sent? ready?)))))))))

(define (kept-awake?)
  (eq? #t (field (read-json (state-file)) "keep_awake")))

(define (session-main args)
  (match args
    (() (run-session-worker))
    (("bridge") (run-bridge))
    (("ctl" "toggle" id)
     (exit (run-control `(("action" . "toggle") ("id" . ,id) ("announce" . #t)))))
    (("ctl" "pip") (exit (run-control '(("action" . "pip")))))
    ;; Wraps an idle command so that keep awake suppresses it.
    (("unless-awake" program . rest)
     (unless (kept-awake?) (apply execlp program program rest)))
    (_ (display "Usage: session-worker [bridge | ctl toggle ID | ctl pip | unless-awake COMMAND...]\n"
                (current-error-port))
       (exit 2))))
