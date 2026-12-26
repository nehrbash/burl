(use-modules (burl system-worker) (burl hyprland-plugins) (json) (srfi srfi-1))
(define (check value message) (unless value (error message)))
(define (field object key) (assoc-ref object key))

(define (profiles degraded)
  (string-append
   "  performance:\n    CpuDriver:\tamd_pstate\n    Degraded:   " degraded "\n\n"
   "* balanced:\n    CpuDriver:\tamd_pstate\n    PlatformDriver:\tplaceholder\n\n"
   "  power-saver:\n    CpuDriver:\tamd_pstate\n"))

(let ((power (parse-profile-list (profiles "no"))))
  (check (equal? "balanced" (field power "profile")) "active profile")
  (check (equal? #("power-saver" "balanced" "performance") (field power "profiles")) "profiles")
  (check (eq? 'null (field power "degraded")) "not degraded"))
(check (equal? "lap-detected" (field (parse-profile-list (profiles "yes (lap-detected)")) "degraded"))
       "degraded reason")
(let ((none (parse-profile-list "")))
  (check (eq? 'null (field none "profile")) "no program, no profile")
  (check (equal? #() (field none "profiles")) "no program, no profiles"))

(define lsblk
  "{\"blockdevices\":[
    {\"name\":\"nvme0n1\",\"path\":\"/dev/nvme0n1\",\"label\":null,\"size\":10,\"mountpoint\":null,
     \"children\":[{\"name\":\"nvme0n1p1\",\"path\":\"/dev/nvme0n1p1\",\"label\":\"root\",\"size\":10,\"mountpoint\":\"/\"}]},
    {\"name\":\"sda\",\"path\":\"/dev/sda\",\"mountpoint\":null,
     \"children\":[{\"name\":\"md0\",\"path\":\"/dev/md0\",\"label\":\"array\",\"size\":10,\"mountpoint\":\"/run/media/u/array\"}]},
    {\"name\":\"sdc\",\"path\":\"/dev/sdc\",\"mountpoint\":null,
     \"children\":[{\"name\":\"md0\",\"path\":\"/dev/md0\",\"label\":\"array\",\"size\":10,\"mountpoint\":\"/run/media/u/array\"}]},
    {\"name\":\"sdb\",\"path\":\"/dev/sdb\",\"label\":null,\"size\":2000,\"mountpoint\":null,
     \"children\":[{\"name\":\"sdb1\",\"path\":\"/dev/sdb1\",\"label\":\"STICK\",\"fstype\":\"vfat\",\"size\":1024,\"mountpoint\":\"/run/media/u/STICK\"},
                   {\"name\":\"sdb2\",\"path\":\"/dev/sdb2\",\"label\":null,\"size\":\"512\",\"mountpoint\":null,
                    \"children\":[{\"name\":\"dm-0\",\"path\":\"/dev/dm-0\",\"label\":null,\"size\":\"512\",\"mountpoint\":\"/run/media/u/x\"}]}]}]}")

(define disks (parse-lsblk lsblk))
(check (= 3 (vector-length disks)) "what udisks mounted, each device once")
(check (equal? '(("device" . "/dev/sdb1") ("drive" . "/dev/sdb") ("label" . "STICK")
                 ("fstype" . "vfat") ("mount" . "/run/media/u/STICK") ("size" . 1024))
               (vector-ref disks 1))
       "disk fields")
(check (equal? "/dev/sdb" (field (vector-ref disks 2) "drive"))
       "a nested volume powers off the physical drive")
(check (equal? "dm-0" (field (vector-ref disks 2) "label")) "label falls back to the name")
(check (= 512 (field (vector-ref disks 2) "size")) "text size")
(check (equal? #() (parse-lsblk "")) "no program, no disks")
(check (equal? #() (parse-lsblk "{")) "bad JSON")

(define (settings . commands)
  (list `(("session" ("commands" . ,commands))) '()))
(define owner
  (list '(("session" ("commands" ("hibernate" . #("loginctl" "suspend"))
                                 ("logout" . #("hyprctl" "dispatch" "hl.dsp.exit()"))
                                 ("shutdown" . #("loginctl" "poweroff")))))
        '(("session" ("commands" ("windows" . #("sudo" "-n" "/x/boot-to-windows"))
                                 ("hibernate" . #("ignored")))))))

(check (equal? '("loginctl" "suspend") (session-command owner "hibernate"))
       "the user's command wins over the default file")
(check (equal? '("sudo" "-n" "/x/boot-to-windows") (session-command owner "windows"))
       "the defaults file supplies what the user leaves out")
(check (equal? '("loginctl" "poweroff") (session-command owner "poweroff")) "shutdown key")
(check (equal? '("loginctl" "reboot") (session-command owner "reboot")) "bare verb")
(check (equal? '("loginctl" "hibernate") (session-command (settings) "hibernate")) "default")
(check (equal? '("hyprctl" "dispatch" "hl.dsp.exit()") (session-command (settings) "logout"))
       "logout shorthand")
(check (null? (session-command (settings) "windows")) "no other system by default")
(check (null? (session-command (settings '("reboot" . #())) "reboot")) "emptied command")
(check (equal? '("loginctl" "reboot")
               (session-command (settings '("reboot" . "rm -rf")) "reboot"))
       "a non-list command is ignored")
(check (equal? '(("sudo" "-n" "/x/boot-to-windows") ("loginctl" "reboot"))
               (session-plan owner "windows"))
       "boot selection then reboot")
(check (string? (session-plan (settings) "windows")) "unconfigured action")
(check (string? (session-plan owner "format")) "unknown session action")

(define state (system-state (parse-profile-list (profiles "no")) disks))
(define (command . request) (action-command state request (lambda () owner)))
(check (equal? '(profile ("powerprofilesctl" "set" "performance"))
               (command '("action" . "set_profile") '("profile" . "performance")))
       "set an advertised profile")
(check (string? (command '("action" . "set_profile") '("profile" . "turbo"))) "unknown profile")
(check (equal? '(disk ("udisksctl" "unmount" "--no-user-interaction" "-b" "/dev/sdb1")
                      ("udisksctl" "power-off" "--no-user-interaction" "-b" "/dev/sdb"))
               (command '("action" . "eject") '("device" . "/dev/sdb1")))
       "eject unmounts then powers off")
(check (equal? '(open ("xdg-open" "/run/media/u/STICK"))
               (command '("action" . "open") '("device" . "/dev/sdb1")))
       "open the mount")
(check (string? (command '("action" . "eject") '("device" . "/dev/nvme0n1p1"))) "unlisted device")
(check (string? (command '("action" . "open") '("device" . "/etc"))) "unlisted path")
(check (string? (command '("action" . "format"))) "unknown action")
(check (string? (action-command '() '(("action" . "eject") ("device" . "/dev/sdb1"))
                                (lambda () owner)))
       "nothing is listed before the first observation")

;; Runs REQUEST with fakes: every program exits with the next of STATUSES.
(define (perform statuses . request)
  (let ((log '()) (result #f))
    (define (next!) (let ((status (car statuses))) (set! statuses (cdr statuses)) status))
    (perform-action
     state request (lambda () owner)
     (lambda (argv limit done) (set! log (cons (cons 'job argv) log)) (done (next!) ""))
     (lambda (argv done) (set! log (cons (cons 'power argv) log)) (done (next!) ""))
     (lambda (argv) (set! log (cons (cons 'launch argv) log)) #t)
     (lambda (kind status error-text) (set! result (list status error-text))))
    (values (reverse log) result)))

(for-each
 (lambda (name)
   (call-with-values (lambda () (perform '(0 0) '("action" . "session") (cons "name" name)))
     (lambda (log result)
       (check (and (pair? log) (every (lambda (entry) (eq? (car entry) 'power)) log))
              (string-append name " bypassed the power runner"))
       (check (equal? result '("applied" #f)) (string-append name " result")))))
 '("lock" "logout" "reboot" "windows" "hibernate" "poweroff"))

(call-with-values (lambda () (perform '(1) '("action" . "session") '("name" . "windows")))
  (lambda (log result)
    (check (= 1 (length log)) "boot selection and reboot are not one process")
    (check (equal? result '("failed" "sudo failed")) "helper failure not reported")))

;; The chain runs for real with harmless programs standing in for both steps.
(define (run-chain helper)
  (let* ((marker (string-append (or (getenv "TMPDIR") "/tmp") "/burl reboot'"
                                (number->string (getpid))))
         (fake (list `(("session" ("commands" ("windows" . #(,helper))
                                               ("reboot" . #("touch" ,marker)))))
                     '())))
    (perform-action
     state '(("action" . "session") ("name" . "windows")) (lambda () fake)
     (lambda (argv limit done) (error "not a job"))
     (lambda (argv done) (done (status:exit-val (apply system* argv)) ""))
     (lambda (argv) (error "not a launch"))
     (lambda _ #t))
    (let ((rebooted? (file-exists? marker)))
      (when rebooted? (delete-file marker))
      rebooted?)))

(check (run-chain "true") "no reboot after the boot selection")
(check (not (run-chain "false")) "rebooted although the boot selection failed")

(call-with-values (lambda () (perform '(1) '("action" . "eject") '("device" . "/dev/sdb1")))
  (lambda (log result)
    (check (= 1 (length log)) "powered off a drive that would not unmount")
    (check (equal? result '("failed" "udisksctl failed")) "unmount failure")))

(call-with-values (lambda () (perform '(0 0) '("action" . "eject") '("device" . "/dev/sdb1")))
  (lambda (log result)
    (check (equal? (map cadr log) '("udisksctl" "udisksctl")) "eject steps")
    (check (equal? (map caddr log) '("unmount" "power-off")) "eject order")))

(call-with-values (lambda () (perform '() '("action" . "open") '("device" . "/dev/sdb1")))
  (lambda (log result)
    (check (equal? log '((launch "xdg-open" "/run/media/u/STICK"))) "open launch")
    (check (equal? result '("applied" #f)) "open result")))

(let ((line (scm->json-string
             (system-action-line "s7:a" '((action . "eject") (device . "/dev/sdb1"))))))
  (check (equal? '("s7:a" ("action" . "eject") ("device" . "/dev/sdb1"))
                 (let ((parsed (parse-action-line line)))
                   (cons (car parsed)
                         (list (assoc "action" (cdr parsed)) (assoc "device" (cdr parsed))))))
         "action line round trip"))
(check (not (parse-action-line "nonsense")) "garbage is ignored")
(check (not (parse-action-line "{\"type\":\"action\",\"request_id\":\"\"}")) "empty id")

(let ((envelope (json-string->scm (scm->json-string (system-envelope 5 state)))))
  (check (equal? 1 (field envelope "version")) "version")
  (check (equal? "burl-system" (field envelope "service")) "service")
  (check (equal? "available" (field envelope "status")) "status")
  (check (equal? 5 (field envelope "observed_at_ms")) "timestamp")
  (check (equal? "balanced" (field (field (field envelope "state") "power") "profile")) "state"))

;; Bluetooth at startup
(define (startup adapters seen auto?)
  (call-with-values (lambda () (bluetooth-startup adapters seen auto?)) list))
(check (equal? '(("hci0") ()) (startup '("hci0") '() #t)) "a new adapter is powered")
(check (equal? '(() ("hci0")) (startup '("hci0") '("hci0") #t)) "only once")
(check (equal? '(("hci1") ()) (startup '("hci1") '("hci0") #t)) "a replaced adapter too")
(check (equal? '(() ()) (startup '("hci0") '("hci0") #f)) "nothing when off, and on again powers it")
(check (member "/org/bluez/hci1" (bluetooth-power-command "hci1")) "the adapter is addressed")

;; Plugins in performance mode
(let* ((installed (parse-manifest "a = \"/x/Alpha.so\", b = \"/x/beta.so\""))
       (choices '(("alpha" . (("enabled" . #t) ("disableInPerformance" . #t)))
                  ("beta" . (("enabled" . #t))))))
  (check (equal? '(("hyprctl" "plugin" "unload" "/x/Alpha.so"))
                 (performance-commands installed choices #t))
         "only marked plugins are dropped")
  (check (equal? '(("hyprctl" "plugin" "load" "/x/Alpha.so") ("hyprctl" "reload"))
                 (performance-commands installed choices #f))
         "and restored")
  (check (null? (performance-commands installed '() #t)) "no choices, no calls"))

(display "System worker tests passed\n")
