(define-module (burl system-worker)
  #:use-module (burl hyprland-plugins)
  #:use-module ((burl settings store) #:select (write-file-atomically))
  #:use-module (json)
  #:use-module (rnrs bytevectors)
  #:use-module (ice-9 binary-ports)
  #:use-module (ice-9 ftw)
  #:use-module (ice-9 match)
  #:use-module (ice-9 textual-ports)
  #:use-module (srfi srfi-1)
  #:use-module (srfi srfi-9)
  #:use-module (srfi srfi-13)
  #:export (parse-profile-list parse-lsblk system-state system-envelope
            parse-action-line action-command perform-action system-action-line
            load-burl-settings burl-setting session-command session-plan
            bluetooth-startup bluetooth-power-command
            system-worker-spec run-system-worker))

;; Hub worker for the `burl-system` service: power profiles, mounted removable
;; disks and session actions. Panels run their own copy, having no hub client.

(define heartbeat-ms 5000)
(define power-period-ms 30000)
;; `udisksctl monitor` announces changes; this only covers its absence.
(define disks-period-ms 60000)
(define monitor-settle-ms 400)
(define monitor-retry-ms 2000)
(define child-limit-ms 5000)
;; Unmounting flushes pending writes, which a slow drive takes long over.
(define disk-limit-ms 60000)
(define max-output 1048576)
(define max-line 65536)
(define max-settings 1048576)

(define known-profiles '("power-saver" "balanced" "performance"))

(define (field object key)
  (and (list? object) (let ((entry (assoc key object))) (and entry (cdr entry)))))

;;; Burl settings

(define (config-directory)
  (let ((value (getenv "XDG_CONFIG_HOME")))
    (if (and value (not (string-null? value)))
        value
        (string-append (or (getenv "HOME") "") "/.config"))))

(define (read-settings file)
  (or (false-if-exception
       (and (<= (stat:size (stat file)) max-settings)
            (call-with-input-file file json->scm)))
      '()))

;; The user's shell.json, then the desktop defaults it is layered over.
(define* (load-burl-settings
          #:optional
          (user (string-append (config-directory) "/burl/shell.json"))
          (defaults (or (getenv "BURL_DEFAULTS_FILE")
                        (string-append (config-directory) "/burl/defaults.json"))))
  (list (read-settings user) (read-settings defaults)))

(define (setting-in document path)
  (cond ((null? path) (list document))
        ((and (pair? document) (list? document))
         (let ((entry (assoc (car path) document)))
           (and entry (setting-in (cdr entry) (cdr path)))))
        (else #f)))

(define (burl-setting settings path default)
  (let ((found (any (lambda (document) (setting-in document path)) settings)))
    (if found (car found) default)))

;;; Session actions

(define session-command-defaults
  '(("lock" "loginctl" "lock-session") ("logout" "logout") ("reboot" "reboot")
    ("windows") ("hibernate" "hibernate") ("poweroff" "poweroff")))

;; The shorthands Burl's session manager understood, spelled for elogind.
(define (resolve-command argv)
  (match argv
    (("logout") (list "hyprctl" "dispatch" "hl.dsp.exit()"))
    (((and verb (or "poweroff" "reboot" "suspend" "hibernate"))) (list "loginctl" verb))
    (("systemctl" . rest) (cons "loginctl" rest))
    (_ argv)))

(define (valid-command value)
  (and (vector? value) (<= (vector-length value) 32)
       (let ((argv (vector->list value)))
         (and (every string? argv)
              (or (null? argv) (not (string-null? (car argv))))
              argv))))

;; The argv configured for session action ID, or () when it has none.
(define (session-command settings id)
  (let ((default (assoc id session-command-defaults)))
    (if default
        (let ((configured
               (valid-command
                (burl-setting settings
                              (list "session" "commands"
                                    (if (equal? id "poweroff") "shutdown" id))
                              #f))))
          (resolve-command (or configured (cdr default))))
        '())))

;; The programs session action ID runs in order, or an error string. The
;; other-system helper only selects the next boot, so a reboot follows it.
(define (session-plan settings id)
  (if (not (and (string? id) (assoc id session-command-defaults)))
      "Unknown session action"
      (let ((argv (session-command settings id)))
        (cond ((null? argv) "Action is not configured")
              ((equal? id "windows")
               (let ((reboot (session-command settings "reboot")))
                 (if (null? reboot) "Reboot is not configured" (list argv reboot))))
              (else (list argv))))))

;;; Parsing

;; `powerprofilesctl list` also marks the active profile, which spares a `get`.
(define (parse-profile-list text)
  (let loop ((lines (string-split (or text "") #\newline))
             (active 'null) (found '()) (degraded 'null))
    (if (null? lines)
        `(("profile" . ,active)
          ("profiles" . ,(list->vector
                          (filter (lambda (name) (member name found)) known-profiles)))
          ("degraded" . ,degraded))
        (let* ((line (string-trim-right (car lines)))
               (size (string-length line))
               (name (and (> size 3) (string-suffix? ":" line)
                          (memv (string-ref line 0) '(#\* #\space))
                          (char=? (string-ref line 1) #\space)
                          (substring line 2 (- size 1))))
               (trimmed (string-trim line)))
          (cond
            ((member name known-profiles)
             (loop (cdr lines) (if (char=? (string-ref line 0) #\*) name active)
                   (cons name found) degraded))
            ((string-prefix? "Degraded:" trimmed)
             (loop (cdr lines) active found (degraded-reason (substring trimmed 9))))
            (else (loop (cdr lines) active found degraded)))))))

(define (degraded-reason text)
  (let ((value (string-trim-both text)))
    (cond ((member value '("" "no")) 'null)
          ((and (string-prefix? "yes (" value) (string-suffix? ")" value))
           (substring value 5 (- (string-length value) 1)))
          (else value))))

(define (parse-lsblk text)
  ;; DRIVE is the top-level device, the one that can be powered off.
  (define (walk node drive)
    (let* ((path (field node "path"))
           (drive (or drive path))
           (mount (field node "mountpoint"))
           (label (field node "label"))
           (name (field node "name"))
           (fstype (field node "fstype"))
           (size (field node "size"))
           (children (field node "children")))
      (append
       ;; udisks mounts removable media here, unlike anything in fstab.
       (if (and (string? path) (string? mount) (string-prefix? "/run/media/" mount))
           `((("device" . ,path)
              ("drive" . ,drive)
              ("label" . ,(cond ((and (string? label) (not (string-null? label))) label)
                                ((string? name) name)
                                (else path)))
              ("fstype" . ,(if (string? fstype) fstype ""))
              ("mount" . ,mount)
              ("size" . ,(cond ((exact-integer? size) size)
                               ((and (string? size) (string->number size)) => identity)
                               (else 0)))))
           '())
       (if (vector? children)
           (append-map (lambda (child) (walk child drive)) (vector->list children))
           '()))))
  (let* ((document (false-if-exception (json-string->scm (or text ""))))
         (devices (field document "blockdevices")))
    (list->vector
     (if (vector? devices)
         ;; A RAID or multipath device is listed under each of its parents.
         (delete-duplicates
          (append-map (lambda (device) (walk device #f)) (vector->list devices))
          (lambda (a b) (equal? (field a "device") (field b "device"))))
         '()))))

(define (system-state power disks)
  `(("power" . ,power) ("disks" . ,disks)))

(define (system-envelope observed-at-ms state)
  `(("version" . 1) ("service" . "burl-system") ("status" . "available")
    ("observed_at_ms" . ,observed-at-ms) ("state" . ,state) ("error" . null)))

;; (ID . REQUEST) for an action line, or #f when there is no id to answer.
(define (parse-action-line line)
  (let* ((message (false-if-exception (json-string->scm line)))
         (id (field message "request_id")))
    (and (equal? (field message "type") "action")
         (string? id)
         (<= 1 (bytevector-length (string->utf8 id)) 128)
         (not (string-index id (lambda (c) (char<? c #\space))))
         (cons id (field message "request")))))

;; (KIND . STEPS) for REQUEST against the last published STATE, or an error
;; string. SETTINGS is a thunk so only a session action reads the files.
(define (action-command state request settings)
  (define (listed)
    (let ((device (field request "device"))
          (disks (field state "disks")))
      (and (string? device) (vector? disks)
           (find (lambda (disk) (equal? device (field disk "device"))) (vector->list disks)))))
  (define unlisted "Device is not mounted removable media")
  (match (field request "action")
    ("set_profile"
     (let ((profile (field request "profile"))
           (advertised (field (field state "power") "profiles")))
       (if (and (string? profile) (vector? advertised) (member profile (vector->list advertised)))
           (list 'profile (list "powerprofilesctl" "set" profile))
           "Profile is not available")))
    ("eject"
     (let* ((disk (listed))
            (drive (and disk (field disk "drive"))))
       (cond ((not disk) unlisted)
             ((not (and (string? drive) (string-prefix? "/dev/" drive))) "Drive is unknown")
             (else (list 'disk
                         (list "udisksctl" "unmount" "--no-user-interaction" "-b"
                               (field disk "device"))
                         (list "udisksctl" "power-off" "--no-user-interaction" "-b" drive))))))
    ("open"
     (let ((disk (listed)))
       (if disk (list 'open (list "xdg-open" (field disk "mount"))) unlisted)))
    ("session"
     (let ((plan (session-plan (settings) (field request "name"))))
       (if (string? plan) plan (cons 'session plan))))
    (_ "Unknown action")))

;; The stdin line a panel sends to its own copy, shaped like the hub's.
(define (system-action-line id action)
  `((type . "action") (request_id . ,id) (request . ,action)))

(define (system-worker-spec name)
  (let* ((source (or (%search-load-path "burl/system-worker.scm")
                     (error "burl/system-worker.scm is not on the load path")))
         (root (dirname (dirname (dirname source)))))
    `((name . ,name) (program . ,(string-append root "/libexec/system-worker"))
      (arguments . #()))))

;;; Performing actions

(define (first-line text)
  (let ((line (string-trim-both (car (string-split (string-trim text) #\newline)))))
    (if (> (string-length line) 200) (substring line 0 200) line)))

(define (outcome argv status output)
  (cond ((eqv? status 0) (values "applied" #f))
        ((eq? status 'timeout) (values "unknown" "Timed out"))
        ((not status) (values "failed" (string-append (car argv) " is not installed")))
        (else (let ((line (first-line output)))
                (values "failed" (if (string-null? line)
                                     (string-append (car argv) " failed")
                                     line))))))

(define (shell-quote word)
  (string-append "'" (string-join (string-split word #\') "'\\''") "'"))

;; One detached shell runs every step, so the reboot still follows the boot
;; selection when the panel that asked, and its worker, are gone.
(define (chain-steps steps)
  (list "sh" "-c"
        (string-join (map (lambda (argv) (string-join (map shell-quote argv) " ")) steps)
                     " && ")))

;; Runs REQUEST and calls FINISHED with its kind, a result status and an error
;; or #f. RUN-JOB takes (argv limit-ms done), RUN-POWER (argv done) and LAUNCH
;; (argv), which returns whether the program started; DONE takes (status
;; output). Session actions, everything that locks or changes power state,
;; start programs only through RUN-POWER.
(define (perform-action state request settings run-job run-power launch finished)
  (let ((command (action-command state request settings)))
    (if (string? command)
        (finished #f "rejected" command)
        (let ((kind (car command)))
          (define (run steps)
            (let* ((argv (car steps))
                   (done (lambda (status output)
                           (if (and (eqv? status 0) (pair? (cdr steps)) (not (eq? kind 'session)))
                               (run (cdr steps))
                               (call-with-values (lambda () (outcome argv status output))
                                 (lambda (result error-text)
                                   (finished kind result error-text)))))))
              (case kind
                ((session) (run-power (if (pair? (cdr steps)) (chain-steps steps) argv) done))
                ((disk) (run-job argv disk-limit-ms done))
                (else (run-job argv child-limit-ms done)))))
          (if (eq? kind 'open)
              (if (launch (cadr command))
                  (finished kind "applied" #f)
                  (finished kind "failed" "xdg-open is not installed"))
              (run (cdr command)))))))

;;; Children

(define-record-type <job>
  (make-job pid port chunks size deadline done)
  job?
  (pid job-pid)
  (port job-port set-job-port!)
  (chunks job-chunks set-job-chunks!)
  (size job-size set-job-size!)
  (deadline job-deadline)
  (done job-done))

(define (monotonic-ms) (quotient (* 1000 (get-internal-real-time)) internal-time-units-per-second))
(define (epoch-ms) (let ((t (gettimeofday))) (+ (* 1000 (car t)) (quotient (cdr t) 1000))))

;; DONE receives the exit code, `timeout or #f for a program that did not start,
;; and the output. Returns the running job or #f.
(define* (start-job argv errors? done #:optional (limit child-limit-ms))
  (let* ((ends (pipe))
         (null (open-file "/dev/null" "r+"))
         (pid (catch 'system-error
                (lambda ()
                  (spawn (car argv) argv #:input null #:output (cdr ends)
                         #:error (if errors? (cdr ends) null)))
                (lambda _ #f))))
    (close-port (cdr ends))
    (close-port null)
    (cond (pid (setvbuf (car ends) 'block 65536)
               (make-job pid (car ends) '() 0 (+ (monotonic-ms) limit) done))
          (else (close-port (car ends)) (done #f "") #f))))

;; A program that outlives this worker and is never killed: locking, sleeping or
;; a file manager may legitimately block for a long time.
(define (spawn-detached argv)
  (let* ((null (open-file "/dev/null" "r+"))
         (pid (catch 'system-error
                (lambda () (spawn (car argv) argv #:input null #:output null #:error null))
                (lambda _ #f))))
    (close-port null)
    pid))

(define (job-output job)
  (let* ((chunks (reverse (job-chunks job)))
         (all (make-bytevector (job-size job))))
    (fold (lambda (chunk offset)
            (bytevector-copy! chunk 0 all offset (bytevector-length chunk))
            (+ offset (bytevector-length chunk)))
          0 chunks)
    (or (false-if-exception (utf8->string all)) "")))

(define (readable? port) (pair? (car (select (list port) '() '() 0))))

(define (kill-job! job)
  (when (job-port job)
    (close-port (job-port job))
    (set-job-port! job #f))
  (false-if-exception (kill (job-pid job) SIGKILL))
  (false-if-exception (waitpid (job-pid job))))

;; #t once the job has ended and DONE has run.
(define (poll-job! job)
  (let drain ()
    (when (and (job-port job) (readable? (job-port job)))
      (let ((chunk (get-bytevector-some (job-port job))))
        (cond ((or (eof-object? chunk) (> (+ (job-size job) (bytevector-length chunk)) max-output))
               (close-port (job-port job))
               (set-job-port! job #f))
              (else
               (set-job-chunks! job (cons chunk (job-chunks job)))
               (set-job-size! job (+ (job-size job) (bytevector-length chunk)))
               (drain))))))
  (let ((status (and (not (job-port job)) (waitpid (job-pid job) WNOHANG))))
    (cond ((and status (positive? (car status)))
           ((job-done job) (or (status:exit-val (cdr status)) 'killed) (job-output job))
           #t)
          ((>= (monotonic-ms) (job-deadline job))
           (kill-job! job)
           ((job-done job) 'timeout "")
           #t)
          (else #f))))

;;; Bluetooth at startup

(define bluetooth-poll-ms 2000)
(define bluetooth-attempts 5)

(define (bluetooth-adapters)
  (filter (lambda (name)
            (and (string-prefix? "hci" name) (string-every char-numeric? name 3)))
          (or (scandir "/sys/class/bluetooth") '())))

;; Adapters still to power: with AUTO?, those not yet in SEEN.  Also returns
;; SEEN less what is gone, so a replugged adapter is powered again.
(define (bluetooth-startup adapters seen auto?)
  (if auto?
      (values (remove (lambda (name) (member name seen)) adapters)
              (filter (lambda (name) (member name adapters)) seen))
      (values '() '())))

(define (bluetooth-power-command adapter)
  (list "dbus-send" "--system" "--print-reply" "--dest=org.bluez"
        (string-append "/org/bluez/" adapter) "org.freedesktop.DBus.Properties.Set"
        "string:org.bluez.Adapter1" "string:Powered" "variant:boolean:true"))

;;; Plugins dropped in performance mode

(define (read-text path)
  (false-if-exception (call-with-input-file path get-string-all)))

;; The calls a change to PERFORMANCE? asks for, after recording it for the next
;; compositor start.
(define (performance-plugin-commands settings performance?)
  (let* ((home (or (getenv "HOME") ""))
         (manifest (read-text (or (getenv "BURL_HYPRLAND_PLUGIN_MANIFEST")
                                  (string-append home "/.config/hypr-plugins.lua"))))
         (choices (burl-setting settings '("hyprlandPlugins") '()))
         (commands (if manifest
                       (performance-commands (parse-manifest manifest) choices performance?)
                       '())))
    (when (pair? commands)
      (let ((path (string-append home "/.config/hypr/plugins-generated.lua"))
            (text (loader-settings choices performance?)))
        (unless (equal? text (read-text path))
          (false-if-exception (write-file-atomically path text)))))
    commands))

;;; Run loop

(define-record-type <source>
  (make-source argv period parse value due running redo)
  source?
  (argv source-argv)
  (period source-period)
  (parse source-parse)
  (value source-value set-source-value!)
  (due source-due set-source-due!)
  (running source-running set-source-running!)
  (redo source-redo set-source-redo!))

(define (refresh! source)
  (if (source-running source)
      (set-source-redo! source #t)
      (set-source-due! source 0)))

;; The hub's copy answers any client, so it runs without SESSION-ACTIONS?: only
;; a panel, which confirms first, may lock, log out or change power state.
(define* (run-system-worker #:optional (session-actions? #t))
  (let ((out (current-output-port))
        (in (current-input-port))
        (power (make-source '("powerprofilesctl" "list") power-period-ms
                            parse-profile-list #f 0 #f #f))
        (disks (make-source '("lsblk" "--json" "--bytes" "--output"
                              "NAME,PATH,LABEL,FSTYPE,SIZE,MOUNTPOINT")
                            disks-period-ms parse-lsblk #f 0 #f #f))
        (jobs '())
        (detached '())
        (monitor #f)
        (monitor-due 0)
        (pending #vu8())
        (last-state #f)
        (last-emit 0)
        (bluetooth-due 0)
        (bluetooth-seen '())
        (bluetooth-tries '())
        (performance #f)
        (plugin-queue '())
        (plugin-busy? #f))
    (define (emit! value)
      (display (scm->json-string value) out)
      (newline out)
      (force-output out))
    (define (state)
      (and (source-value power) (source-value disks)
           (system-state (source-value power) (source-value disks))))
    (define* (start! argv errors? done #:optional (limit child-limit-ms))
      (let ((job (start-job argv errors? done limit)))
        (when job (set! jobs (cons job jobs)))))
    (define (watch! argv done)
      (let ((pid (spawn-detached argv)))
        (if pid
            (set! detached (acons pid done detached))
            (done #f ""))
        (and pid #t)))
    (define (reap-detached!)
      (let ((watched detached))
        (set! detached '())
        (let ((running
               (filter
                (lambda (entry)
                  (let ((result (false-if-exception (waitpid (car entry) WNOHANG))))
                    (or (and result (zero? (car result)))
                        (begin
                          ((cdr entry)
                           (or (and result (status:exit-val (cdr result))) 'killed) "")
                          #f))))
                watched)))
          (set! detached (append running detached)))))
    (define (watch-disks! now)
      (when (and (not monitor) (>= now monitor-due))
        (set! monitor (start-job '("udisksctl" "monitor") #f (const #f)))
        (unless monitor (set! monitor-due (+ now disks-period-ms)))))
    (define (read-monitor!)
      (let ((now (monotonic-ms)))
        (cond ((eof-object? (get-bytevector-some (job-port monitor)))
               (kill-job! monitor)
               (set! monitor #f)
               (set! monitor-due (+ now monitor-retry-ms)))
              (else (set-source-due! disks (min (source-due disks) (+ now monitor-settle-ms)))))))
    (define (observe! source now)
      (when (and (not (source-running source)) (>= now (source-due source)))
        (set-source-running! source #t)
        (set-source-due! source (+ now (source-period source)))
        (start! (source-argv source) #f
                (lambda (status output)
                  (set-source-running! source #f)
                  (set-source-value! source
                                     ((source-parse source) (if (eqv? status 0) output "")))
                  (when (source-redo source)
                    (set-source-redo! source #f)
                    (set-source-due! source 0))))))
    (define (power-adapter! adapter)
      (set! bluetooth-seen (cons adapter bluetooth-seen))
      (start! (bluetooth-power-command adapter) #f
              (lambda (status _output)
                (let ((tries (+ 1 (or (assoc-ref bluetooth-tries adapter) 0))))
                  (set! bluetooth-tries (assoc-set! bluetooth-tries adapter tries))
                  ;; bluez may not be up yet.
                  (unless (or (eqv? status 0) (>= tries bluetooth-attempts))
                    (set! bluetooth-seen (delete adapter bluetooth-seen)))))))
    (define (bluetooth! now)
      (when (>= now bluetooth-due)
        (set! bluetooth-due (+ now bluetooth-poll-ms))
        (call-with-values
            (lambda ()
              (bluetooth-startup
               (bluetooth-adapters) bluetooth-seen
               (not (eq? #f (burl-setting (load-burl-settings)
                                          '("services" "bluetoothAutoEnable") #t)))))
          (lambda (wanted seen)
            (set! bluetooth-seen seen)
            (for-each power-adapter! wanted)))))
    (define (plugins!)
      (let ((profile (field (source-value power) "profile")))
        (when (string? profile)
          (let ((next (if (equal? profile "performance") 'on 'off)))
            (unless (eq? next performance)
              ;; At startup the compositor already runs with the normal set.
              (when (or performance (eq? next 'on))
                (set! plugin-queue
                      (append plugin-queue
                              (performance-plugin-commands (load-burl-settings)
                                                           (eq? next 'on)))))
              (set! performance next)))))
      (when (and (pair? plugin-queue) (not plugin-busy?))
        (let ((command (car plugin-queue)))
          (set! plugin-queue (cdr plugin-queue))
          (set! plugin-busy? #t)
          (start! command #f (lambda _ (set! plugin-busy? #f))))))
    (define (act! id request)
      (perform-action
       (or (state) '())
       (if (and (not session-actions?) (equal? (field request "action") "session")) '() request)
       load-burl-settings
       (lambda (argv limit done) (start! argv #t done limit))
       watch!
       (lambda (argv) (watch! argv (const #f)))
       (lambda (kind status error-text)
         (case kind
           ((profile) (refresh! power))
           ((disk) (refresh! disks)))
         (emit! `(("type" . "result") ("request_id" . ,id) ("status" . ,status)
                  ("error" . ,(or error-text 'null)))))))
    (define (handle-line! bytes)
      (let* ((text (false-if-exception (utf8->string bytes)))
             (action (and text (parse-action-line text))))
        (when action (act! (car action) (cdr action)))))
    ;; #f at end of input.
    (define (read-input!)
      (let ((chunk (get-bytevector-some in)))
        (and (not (eof-object? chunk))
             (let* ((size (+ (bytevector-length pending) (bytevector-length chunk)))
                    (all (make-bytevector size)))
               (bytevector-copy! pending 0 all 0 (bytevector-length pending))
               (bytevector-copy! chunk 0 all (bytevector-length pending) (bytevector-length chunk))
               (let split ((start 0) (at 0))
                 (cond ((= at size)
                        (let* ((rest (- size start))
                               (keep (if (> rest max-line) 0 rest))
                               (tail (make-bytevector keep)))
                          (bytevector-copy! all start tail 0 keep)
                          (set! pending tail)))
                       ((= (bytevector-u8-ref all at) 10)
                        (let ((line (make-bytevector (- at start))))
                          (bytevector-copy! all start line 0 (- at start))
                          (handle-line! line)
                          (split (+ at 1) (+ at 1))))
                       (else (split start (+ at 1)))))
               #t))))
    (setvbuf out 'line)
    (setvbuf in 'block 65536)
    (sigaction SIGPIPE SIG_DFL)
    (let loop ()
      (let ((now (monotonic-ms)))
        (observe! power now)
        (observe! disks now)
        (watch-disks! now)
        ;; Panels run their own copies; only the hub's applies settings.
        (unless session-actions?
          (bluetooth! now)
          (plugins!))
        ;; A callback may start jobs, so the list is detached while polling.
        (let ((polling jobs))
          (set! jobs '())
          (let ((remaining (remove poll-job! polling)))
            (set! jobs (append remaining jobs))))
        (reap-detached!)
        (let ((current (state)))
          (when (and current
                     (or (not (equal? current last-state)) (>= (- now last-emit) heartbeat-ms)))
            (set! last-state current)
            (set! last-emit now)
            (emit! (system-envelope (epoch-ms) current))))
        (let ((ready (car (select (cons in (filter-map job-port (if monitor (cons monitor jobs) jobs)))
                                  '() '()
                                  0 (if (and (null? jobs) (null? detached)) 250000 50000)))))
          (when (and monitor (memq (job-port monitor) ready)) (read-monitor!))
          (if (or (not (memq in ready)) (read-input!))
              (loop)
              (for-each kill-job! (if monitor (cons monitor jobs) jobs))))))))
