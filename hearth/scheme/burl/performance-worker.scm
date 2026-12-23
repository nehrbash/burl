(define-module (burl performance-worker)
  #:use-module (json)
  #:use-module (ice-9 ftw)
  #:use-module (ice-9 rdelim)
  #:use-module (ice-9 textual-ports)
  #:use-module (srfi srfi-1)
  #:use-module (srfi srfi-9)
  #:use-module (srfi srfi-13)
  #:export (parse-cpu-name parse-df parse-net-dev parse-nvidia disk-of
            make-network network-sample! network-state battery-state
            performance-worker-spec run-performance-worker))

;; Worker for the dashboard's performance page.  It samples only while told to.

(define period-ms 1000)
(define gpu-retry-limit-ms 60000)
(define df-period-ms 10000)
(define history-length 31)
(define max-disks 8)

(define (orn value) (or value 'null))

(define (parse-cpu-name text)
  (let ((line (find (lambda (l) (string-prefix? "model name" l))
                    (string-split (or text "") #\newline))))
    (if (not line)
        "CPU"
        (let* ((name (substring line (+ 1 (or (string-index line #\:) -1))))
               (words (remove (lambda (word)
                                (member (string-downcase word) '("cpu" "core" "processor")))
                              (string-tokenize
                               (strip-all name '("(R)" "(TM)" "(r)" "(tm)"))))))
          (string-join words " ")))))

(define (strip-all text parts)
  (fold (lambda (part text)
          (let loop ((text text))
            (let ((at (string-contains text part)))
              (if at
                  (loop (string-append (substring text 0 at)
                                       (substring text (+ at (string-length part)))))
                  text))))
        text parts))

;; (NAME USAGE TEMPERATURE) from nvidia-smi's first CSV line, or #f.
(define (parse-nvidia text)
  (let ((fields (map string-trim-both
                     (string-split (car (string-split (or text "") #\newline)) #\,))))
    (and (= (length fields) 3)
         (let ((usage (string->number (second fields)))
               (temperature (string->number (third fields))))
           (and (not (string-null? (first fields)))
                (list (first fields) (and usage (/ usage 100.0)) temperature))))))

(define pseudo-filesystems
  '("tmpfs" "devtmpfs" "overlay" "squashfs" "ramfs" "efivarfs" "proc" "sysfs"))

;; (SOURCE TOTAL-KIB USED-KIB MOUNT) rows of `df -k --output=...`, one per device.
(define (parse-df text)
  (delete-duplicates
   (filter-map
    (lambda (line)
      (let ((words (string-tokenize line)))
        (and (>= (length words) 5)
             (let ((source (first words))
                   (type (second words))
                   (size (string->number (third words)))
                   (available (string->number (fourth words))))
               (and (string-prefix? "/" source) size available (> size 0)
                    (not (member type pseudo-filesystems))
                    (not (string-prefix? "fuse." type))
                    (list source size (max 0 (- size available))
                          (string-join (drop words 4) " ")))))))
    (cdr (string-split (or text "x") #\newline)))
   (lambda (a b) (equal? (car a) (car b)))))

;; Sums ROWS by the physical disk RESOLVE names, root's disk first.
(define (disk-of rows resolve)
  (let loop ((rows rows) (disks '()))
    (if (null? rows)
        (let ((sorted (sort disks (lambda (a b)
                                    (if (eq? (fourth a) (fourth b))
                                        (string<? (first a) (first b))
                                        (fourth a))))))
          (if (> (length sorted) max-disks) (take sorted max-disks) sorted))
        (let* ((row (car rows))
               (name (resolve (first row)))
               (old (assoc name disks))
               (root? (equal? (fourth row) "/")))
          (loop (cdr rows)
                (if (and name (not (string-prefix? "zram" name)))
                    (cons (list name
                                (+ (second row) (if old (second old) 0))
                                (+ (third row) (if old (third old) 0))
                                (or root? (and old (fourth old))))
                          (if old (delete old disks) disks))
                    disks))))))

(define (parse-net-dev text)
  (filter-map
   (lambda (line)
     (let ((colon (string-index line #\:)))
       (and colon
            (let ((name (string-trim-both (substring line 0 colon)))
                  (fields (string-tokenize (substring line (+ colon 1)))))
              (and (not (equal? name "lo"))
                   (>= (length fields) 16)
                   (list name (string->number (first fields))
                         (string->number (list-ref fields 8))))))))
   (string-split (or text "") #\newline)))

(define-record-type <network>
  (%make-network previous at down up down-total up-total history-down history-up)
  network?
  (previous previous set-previous!)
  (at sampled-at set-sampled-at!)
  (down down set-down!)
  (up up set-up!)
  (down-total down-total set-down-total!)
  (up-total up-total set-up-total!)
  (history-down history-down set-history-down!)
  (history-up history-up set-history-up!))

(define (make-network) (%make-network #f 0 0 0 0 0 '() '()))

(define (push history value)
  (let ((next (append history (list value))))
    (if (> (length next) history-length) (cdr next) next)))

(define (network-sample! network counters now-ms)
  (let ((before (previous network))
        (seconds (/ (- now-ms (sampled-at network)) 1000.0)))
    (when (and before (> seconds 0))
      (let ((delta (lambda (field)
                     (fold (lambda (entry sum)
                             (let ((old (assoc (car entry) before)))
                               (+ sum (if old (max 0 (- (field entry) (field old))) 0))))
                           0 counters))))
        (let ((received (delta second)) (sent (delta third)))
          (set-down! network (/ received seconds))
          (set-up! network (/ sent seconds))
          (set-down-total! network (+ (down-total network) received))
          (set-up-total! network (+ (up-total network) sent))
          (set-history-down! network (push (history-down network) (down network)))
          (set-history-up! network (push (history-up network) (up network))))))
    (set-previous! network counters)
    (set-sampled-at! network now-ms)))

;; A pause must not count the traffic in between as one second's worth.
(define (network-pause! network)
  (set-previous! network #f)
  (set-down! network 0)
  (set-up! network 0))

(define (network-state network)
  `((down . ,(down network)) (up . ,(up network))
    (down_total . ,(down-total network)) (up_total . ,(up-total network))
    (history_down . ,(list->vector (history-down network)))
    (history_up . ,(list->vector (history-up network)))))

;;; System files

(define (slurp path)
  (catch #t
    (lambda () (call-with-input-file path get-string-all))
    (lambda _ #f)))

(define (first-line path)
  (let ((text (slurp path)))
    (and text (string-trim-both (car (string-split text #\newline))))))

(define (number-at path)
  (let ((text (first-line path))) (and text (string->number text))))

(define (entries directory)
  (or (scandir directory (lambda (name) (not (member name '("." ".."))))) '()))

(define (cpu-temperature-file)
  (any (lambda (name)
         (let* ((directory (string-append "/sys/class/hwmon/" name))
                (chip (first-line (string-append directory "/name"))))
           (and (member chip '("coretemp" "k10temp" "zenpower"))
                (let ((labelled
                       (find (lambda (file)
                               (and (string-suffix? "_label" file)
                                    (let ((label (first-line (string-append directory "/" file))))
                                      (and label (or (string-prefix? "Package" label)
                                                     (equal? label "Tctl"))))))
                             (entries directory))))
                  (string-append directory "/"
                                 (if labelled
                                     (string-append (string-drop-right labelled 6) "_input")
                                     "temp1_input"))))))
       (entries "/sys/class/hwmon")))

(define (generic-gpu)
  (any (lambda (name)
         (let ((busy (string-append "/sys/class/drm/" name "/device/gpu_busy_percent")))
           (and (file-exists? busy) (string-append "/sys/class/drm/" name "/device"))))
       (entries "/sys/class/drm")))

(define (generic-gpu-state device)
  (let ((busy (number-at (string-append device "/gpu_busy_percent")))
        (temperature
         (any (lambda (hwmon)
                (number-at (string-append device "/hwmon/" hwmon "/temp1_input")))
              (entries (string-append device "/hwmon")))))
    `((name . "GPU") (usage . ,(orn (and busy (/ busy 100.0))))
      (temperature . ,(orn (and temperature (/ temperature 1000.0)))))))

(define (physical-disk source)
  (catch 'system-error
    (lambda ()
      (let walk ((name (basename (canonicalize-path source))) (depth 0))
        (let* ((node (canonicalize-path (string-append "/sys/class/block/" name)))
               (slaves (entries (string-append node "/slaves"))))
          (cond ((> depth 8) name)
                ((file-exists? (string-append node "/partition")) (basename (dirname node)))
                ((pair? slaves) (walk (car slaves) (+ depth 1)))
                (else name)))))
    (lambda _ #f)))

(define (cpu-times text)
  (let* ((line (find (lambda (l) (string-prefix? "cpu " l))
                     (string-split (or text "") #\newline)))
         (fields (and line (filter-map string->number (cdr (string-tokenize line))))))
    (and fields (>= (length fields) 7)
         (let ((total (apply + (take fields 7))))
           (cons (- total (list-ref fields 3) (list-ref fields 4)) total)))))

(define (memory-state text)
  (define (kib key)
    (let ((line (find (lambda (l) (string-prefix? key l))
                      (string-split (or text "") #\newline))))
      (and line (string->number (second (string-tokenize line))))))
  (let ((total (kib "MemTotal:")) (available (kib "MemAvailable:")))
    (and total available
         `((used . ,(max 0 (- total available))) (total . ,total)))))

;; DIRECTORY is /sys/class/power_supply.  'null without a battery.
(define (battery-state directory)
  (let ((name (find (lambda (name)
                      (equal? "Battery" (first-line (string-append directory "/" name "/type")))
)
                    (filter (lambda (name) (string-prefix? "BAT" name)) (entries directory)))))
    (if (not name)
        'null
        (let* ((at (lambda (file) (string-append directory "/" name "/" file)))
               (now (or (number-at (at "energy_now")) (number-at (at "charge_now"))))
               (power (or (number-at (at "power_now")) (number-at (at "current_now"))))
               (capacity (number-at (at "capacity"))))
          `((percent . ,(orn capacity))
            (status . ,(orn (first-line (at "status"))))
            (seconds_to_empty
             . ,(if (and now power (> power 0))
                    (quotient (* now 3600) power)
                    'null)))))))

;;; Run loop

(define (performance-worker-spec name)
  (let* ((source (or (%search-load-path "burl/performance-worker.scm")
                     (error "burl/performance-worker.scm is not on the load path")))
         (root (dirname (dirname (dirname source)))))
    `((name . ,name) (program . ,(string-append root "/libexec/performance-worker"))
      (arguments . #()))))

(define (monotonic-ms)
  (quotient (* 1000 (get-internal-real-time)) internal-time-units-per-second))

;; Both programs print less than a pipe buffers, so output is read once they
;; have exited.  A job is #(PID PORT DEADLINE).
(define (try-job program args)
  (catch #t
    (lambda ()
      (let* ((ends (pipe))
             (pid (spawn program args #:search-path? #t #:output (cdr ends))))
        (close-port (cdr ends))
        (vector pid (car ends) (+ (monotonic-ms) 3000))))
    (lambda _ #f)))

;; #f while JOB runs, then (OUTPUT), or () if it failed or took too long.
(define (poll-job job)
  (define (finish status)
    (let ((text (and (eqv? 0 (status:exit-val status))
                     (false-if-exception (get-string-all (vector-ref job 1))))))
      (close-port (vector-ref job 1))
      (if (string? text) (list text) '())))
  (let ((result (waitpid (vector-ref job 0) WNOHANG)))
    (cond ((positive? (car result)) (finish (cdr result)))
          ((> (monotonic-ms) (vector-ref job 2))
           (kill (vector-ref job 0) SIGKILL)
           (finish (cdr (waitpid (vector-ref job 0)))))
          (else #f))))

(define (run-performance-worker)
  (let ((active? #f)
        (due 0)
        (network (make-network))
        (cpu-name (parse-cpu-name (slurp "/proc/cpuinfo")))
        (temperature-file (cpu-temperature-file))
        (generic (generic-gpu))
        (nvidia? #t)
        (gpu 'null)
        (gpu-job #f)
        (gpu-due 0)
        (gpu-delay 0)
        (disks '())
        (df-job #f)
        (df-due 0)
        (last-cpu #f))
    (define (emit!)
      (let* ((sample (cpu-times (slurp "/proc/stat")))
             (usage (and sample last-cpu (> (cdr sample) (cdr last-cpu))
                         (/ (- (car sample) (car last-cpu))
                            (exact->inexact (- (cdr sample) (cdr last-cpu))))))
             (temperature (and temperature-file (number-at temperature-file)))
             (time (gettimeofday)))
        (set! last-cpu sample)
        (network-sample! network (parse-net-dev (slurp "/proc/net/dev")) (monotonic-ms))
        (display
         (scm->json-string
          `((version . 1) (service . "burl-performance") (status . "available")
            (observed_at_ms . ,(+ (* 1000 (car time)) (quotient (cdr time) 1000)))
            (error . null)
            (state . ((cpu . ((name . ,cpu-name) (usage . ,(orn usage))
                              (temperature
                               . ,(orn (and temperature (/ temperature 1000.0))))))
                      (gpu . ,(if (and generic (eq? gpu 'null)) (generic-gpu-state generic) gpu))
                      (memory . ,(orn (memory-state (slurp "/proc/meminfo"))))
                      (disks . ,(list->vector
                                 (map (lambda (disk)
                                        `((name . ,(first disk)) (total . ,(second disk))
                                          (used . ,(third disk))))
                                      disks)))
                      (network . ,(network-state network))
                      (battery . ,(battery-state "/sys/class/power_supply")))))))
        (newline)
        (force-output)))
    (define (poll-children!)
      (when gpu-job
        (let ((result (poll-job gpu-job)))
          (when result
            (set! gpu-job #f)
            (let ((parsed (and (pair? result) (parse-nvidia (car result)))))
              (if parsed
                  (begin
                    (set! gpu-delay 0)
                    (set! gpu `((name . ,(first parsed)) (usage . ,(orn (second parsed)))
                                (temperature . ,(orn (third parsed))))))
                  ;; A GPU waking from power saving can be slow or fail once.
                  (begin
                    (set! gpu-delay (min gpu-retry-limit-ms (max 2000 (* 2 gpu-delay))))
                    (set! gpu-due (+ (monotonic-ms) gpu-delay))))))))
      (when df-job
        (let ((result (poll-job df-job)))
          (when result
            (set! df-job #f)
            (when (pair? result)
              (set! disks (disk-of (parse-df (car result)) physical-disk)))))))
    ;; #f at end of input.
    (define (read-input!)
      (let ((line (read-line)))
        (and (not (eof-object? line))
             (let* ((message (false-if-exception (json-string->scm line)))
                    (watch? (and (pair? message) (equal? (assoc-ref message "type") "watch")))
                    (next (and watch? (eq? #t (assoc-ref message "active")))))
               (when watch?
                 (when (and next (not active?))
                   (network-pause! network)
                   (set! last-cpu #f)
                   (set! due 0)
                   (set! gpu-due 0)
                   (set! df-due 0))
                 (set! active? next))
               #t))))
    (sigaction SIGPIPE SIG_DFL)
    ;; Unbuffered so that select sees every pending request.
    (setvbuf (current-input-port) 'none)
    (let loop ()
      (when active?
        (let ((now (monotonic-ms)))
          (when (and (not df-job) (>= now df-due))
            (set! df-due (+ now df-period-ms))
            (set! df-job (try-job "df" '("df" "-k" "--output=source,fstype,size,avail,target"))))
          (when (>= now due)
            (set! due (+ now period-ms))
            (when (and nvidia? (not gpu-job) (>= now gpu-due))
              (set! gpu-job (try-job "nvidia-smi"
                                     '("nvidia-smi"
                                       "--query-gpu=name,utilization.gpu,temperature.gpu"
                                       "--format=csv,noheader,nounits")))
              (unless gpu-job (set! nvidia? #f)))
            (emit!))))
      (poll-children!)
      (let ((ready (car (select (list (current-input-port)) '() '() 0
                                (if active? 100000 1000000)))))
        (when (or (null? ready) (read-input!))
          (loop))))))
