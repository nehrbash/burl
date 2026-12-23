(use-modules (burl tokens)) (install-tokens!)
(use-modules (burl panels performance) (burl performance-worker) (json) (srfi srfi-1)
             (hearth ui))
(define (check value message) (unless value (error message)))
(define (contains? nodes text) (string-contains (scm->json-string nodes) text))
(define (wire value) (json-string->scm (scm->json-string value)))

(check (equal? (parse-cpu-name "model name\t: Intel(R) Core(TM) i7 CPU @ 3GHz\n")
               "Intel i7 @ 3GHz")
       "CPU name noise kept")
(check (equal? (parse-nvidia "Fixture GPU, 40, 61\n") '("Fixture GPU" 0.4 61)) "nvidia CSV")
(check (not (parse-nvidia "NVIDIA-SMI has failed\n")) "nvidia error accepted")

(define rows
  (parse-df "Filesystem Type 1K-blocks Avail Mounted on
/dev/sda2 ext4 1000 400 /
/dev/sda2 ext4 1000 400 /gnu/store
/dev/sda1 vfat 200 100 /boot efi
/dev/sdb1 ext4 500 500 /data
tmpfs tmpfs 100 100 /run
server:/x nfs 100 100 /mnt
"))
(check (= (length rows) 3) "bind mount or pseudo filesystem counted")
(define disks (disk-of rows (lambda (source) (substring source 5 8))))
(check (equal? disks '(("sda" 1200 700 #t) ("sdb" 500 0 #f))) "disks not summed, root first")

(define network (make-network))
(define (net rx tx)
  (parse-net-dev
   (format #f "h\nh\n lo: 9 0 0 0 0 0 0 0 9 0 0 0 0 0 0 0\n eth0: ~a 0 0 0 0 0 0 0 ~a 0 0 0 0 0 0 0\n"
           rx tx)))
(network-sample! network (net 1000 1000) 1000)
(network-sample! network (net 3000 1500) 2000)
(define state (network-state network))
(check (= (assq-ref state 'down) 2000) "download rate, loopback excluded")
(check (= (assq-ref state 'up) 500) "upload rate")
(for-each (lambda (i) (network-sample! network (net (+ 3000 i) 1500) (+ 2000 (* 1000 i))))
          (iota 40 1))
(check (= (vector-length (assq-ref (network-state network) 'history_down)) 31)
       "history unbounded")
(check (eq? (battery-state "/nonexistent") 'null) "battery invented")

(define sample
  `((version . 1) (service . "burl-performance") (status . "available") (observed_at_ms . 1)
    (error . null)
    (state . ((cpu . ((name . "Fixture CPU") (usage . 0.25) (temperature . 95)))
              (gpu . null)
              (memory . ((used . 4194304) (total . 16777216)))
              (disks . ,(vector '((name . "sda") (used . 1048576) (total . 2097152))
                                '((name . "sdb") (used . 0) (total . 2097152))))
              (network . ,(network-state network))
              (battery . null)))))

(define model (make-performance-ui '(("services" . (("useFahrenheitPerformance" . #t))))))
(check (contains? (performance-nodes model) "Measuring") "no waiting state")
(check (performance-message! model (wire sample)) "sample ignored")
(check (not (performance-message! model (wire sample))) "unchanged sample redrew")
(define drawn (performance-nodes model))
(for-each (lambda (text) (check (contains? drawn text) text))
          '("Fixture CPU" "25%" "203°F" "4.0 / 16.0 GiB" "sda" "perf-network-down-line"))
(check (not (contains? drawn "perf-gpu")) "GPU card without a GPU")
(check (not (contains? drawn "perf-battery")) "battery card without a battery")
(check (performance-activate! model "perf-disk") "disk selector ignored")
(check (contains? (performance-nodes model) "\"sdb\"") "disk did not change")

(define hidden (make-performance-ui
                '(("dashboard" . (("performance" . (("showCpu" . #f))))))))
(performance-message! hidden (wire sample))
(check (not (contains? (performance-nodes hidden) "perf-cpu")) "disabled card drawn")
(check (performance-message! model '((type . "unavailable"))) "worker loss ignored")
(check (contains? (performance-nodes model) "Performance worker stopped") "loss hidden")

;; The worker itself: silent until watched, then publishing.  It only reads.
(use-modules (ice-9 rdelim))
(define program (assq-ref (performance-worker-spec "performance") 'program))
(define to-worker (pipe))
(define from-worker (pipe))
(define pid
  (spawn program (list program) #:input (car to-worker) #:output (cdr from-worker)))
(define requests (cdr to-worker))
(define replies (car from-worker))
(check (null? (car (select (list replies) '() '() 1))) "worker sampled before being watched")
(display "{\"type\":\"watch\",\"active\":true}\n" requests)
(force-output requests)
(define ready (select (list replies) '() '() 8))
(check (pair? (car ready)) "watched worker stayed silent")
(define published (json-string->scm (read-line replies)))
(check (equal? (assoc-ref published "service") "burl-performance") "wrong envelope")
(check (assoc-ref (assoc-ref published "state") "memory") "no memory sample")
(close-port requests)
(close-port (car to-worker))
(close-port (cdr from-worker))
(waitpid pid)

;; One failed nvidia-smi call is retried, not the end of the GPU card.
(define scratch (mkdtemp (string-append (or (getenv "TMPDIR") "/tmp") "/perf-test-XXXXXX")))
(define fake (string-append scratch "/nvidia-smi"))
(call-with-output-file fake
  (lambda (port)
    (format port "#!/bin/sh
if [ -e ~a/called ]; then echo 'Fixture GPU, 40, 61'; else : > ~a/called; exit 1; fi
" scratch scratch)))
(chmod fake #o755)
(setenv "PATH" (string-append scratch ":" (getenv "PATH")))
(define to-gpu (pipe))
(define from-gpu (pipe))
(define gpu-pid
  (spawn program (list program) #:input (car to-gpu) #:output (cdr from-gpu)))
(display "{\"type\":\"watch\",\"active\":true}\n" (cdr to-gpu))
(force-output (cdr to-gpu))
(define (gpu-name)
  (let* ((state (assoc-ref (json-string->scm (read-line (car from-gpu))) "state"))
         (gpu (assoc-ref state "gpu")))
    (and (pair? gpu) (assoc-ref gpu "name"))))
(check (let loop ((tries 12))
         (and (positive? tries) (or (equal? (gpu-name) "Fixture GPU") (loop (- tries 1)))))
       "GPU never came back after one failure")
(close-port (cdr to-gpu))
(close-port (car to-gpu))
(close-port (cdr from-gpu))
(waitpid gpu-pid)
(delete-file fake)
(delete-file (string-append scratch "/called"))
(rmdir scratch)
(display "Performance page passed\n")
