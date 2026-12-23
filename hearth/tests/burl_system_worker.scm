(use-modules (burl system-worker) (json))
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
    {\"name\":\"nvme0n1\",\"path\":\"/dev/nvme0n1\",\"label\":null,\"size\":10,\"mountpoint\":null,\"rm\":false,\"hotplug\":false,
     \"children\":[{\"name\":\"nvme0n1p1\",\"path\":\"/dev/nvme0n1p1\",\"label\":\"root\",\"size\":10,\"mountpoint\":\"/\",\"rm\":false,\"hotplug\":false}]},
    {\"name\":\"sda\",\"path\":\"/dev/sda\",\"mountpoint\":null,
     \"children\":[{\"name\":\"md0\",\"path\":\"/dev/md0\",\"label\":\"array\",\"size\":10,\"mountpoint\":\"/run/media/u/array\"}]},
    {\"name\":\"sdc\",\"path\":\"/dev/sdc\",\"mountpoint\":null,
     \"children\":[{\"name\":\"md0\",\"path\":\"/dev/md0\",\"label\":\"array\",\"size\":10,\"mountpoint\":\"/run/media/u/array\"}]},
    {\"name\":\"sdb\",\"path\":\"/dev/sdb\",\"label\":null,\"size\":2000,\"mountpoint\":null,\"rm\":true,\"hotplug\":true,
     \"children\":[{\"name\":\"sdb1\",\"path\":\"/dev/sdb1\",\"label\":\"STICK\",\"size\":1024,\"mountpoint\":\"/run/media/u/STICK\",\"rm\":false,\"hotplug\":false},
                   {\"name\":\"sdb2\",\"path\":\"/dev/sdb2\",\"label\":null,\"size\":\"512\",\"mountpoint\":\"/run/media/u/x\",\"rm\":\"1\",\"hotplug\":\"0\"},
                   {\"name\":\"sdb3\",\"path\":\"/dev/sdb3\",\"label\":\"off\",\"size\":1,\"mountpoint\":null,\"rm\":true,\"hotplug\":true}]}]}")

(define disks (parse-lsblk lsblk))
(check (= 3 (vector-length disks)) "what udisks mounted, each device once")
(check (equal? '(("device" . "/dev/sdb1") ("label" . "STICK") ("mount" . "/run/media/u/STICK") ("size" . 1024))
               (vector-ref disks 1))
       "disk fields")
(check (equal? "sdb2" (field (vector-ref disks 2) "label")) "label falls back to the name")
(check (= 512 (field (vector-ref disks 2) "size")) "text size")
(check (equal? #() (parse-lsblk "")) "no program, no disks")
(check (equal? #() (parse-lsblk "{")) "bad JSON")

(define state (system-state (parse-profile-list (profiles "no")) disks))
(define (command . request) (action-command state request))
(check (equal? '("powerprofilesctl" "set" "performance")
               (command '("action" . "set_profile") '("profile" . "performance")))
       "set an advertised profile")
(check (string? (command '("action" . "set_profile") '("profile" . "turbo"))) "unknown profile")
(check (equal? '("udisksctl" "unmount" "--no-user-interaction" "-b" "/dev/sdb1")
               (command '("action" . "unmount") '("device" . "/dev/sdb1")))
       "unmount a listed device")
(check (string? (command '("action" . "unmount") '("device" . "/dev/nvme0n1p1"))) "unlisted device")
(check (string? (command '("action" . "format"))) "unknown action")
(check (string? (action-command '() '(("action" . "unmount") ("device" . "/dev/sdb1"))))
       "nothing is listed before the first observation")

(let ((line (scm->json-string
             (system-action-line "s7:a" '((action . "unmount") (device . "/dev/sdb1"))))))
  (check (equal? '("s7:a" ("action" . "unmount") ("device" . "/dev/sdb1"))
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

(display "System worker tests passed\n")
