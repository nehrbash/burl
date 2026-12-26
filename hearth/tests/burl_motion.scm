(use-modules (burl motion)
             (ice-9 textual-ports)
             (srfi srfi-64))

(define root (mkdtemp (string-append (or (getenv "TMPDIR") "/tmp") "/burl-motion-XXXXXX")))
(define now 0)

(define (make-directories directory)
  (unless (file-exists? directory)
    (make-directories (dirname directory))
    (mkdir directory)))

(define (put! path text)
  (let ((file (string-append root path)))
    (make-directories (dirname file))
    (call-with-output-file file (lambda (port) (put-string port text)))))

;; Past the cache, so the files are read again.
(define (paused-now)
  (set! now (+ now 1000))
  (motion-paused?))

(setenv "XDG_STATE_HOME" (string-append root "/state"))
(setenv "XDG_CONFIG_HOME" (string-append root "/config"))
(unsetenv "BURL_DEFAULTS_FILE")
(unsetenv "BURL_NO_AMBIENT")

(define epp "/sys/devices/system/cpu/cpu0/cpufreq/energy_performance_preference")

;; Only some versions of the module write a log file.
(false-if-exception (module-set! (resolve-module '(srfi srfi-64)) 'test-log-to-file #f))
(test-begin "burl-motion")

(test-equal "power saver always pauses" #t (motion-pauses? #t #f #f))
(test-equal "game mode pauses by default" #t (motion-pauses? #f #t #t))
(test-equal "game mode with the setting off" #f (motion-pauses? #f #t #f))
(test-equal "neither" #f (motion-pauses? #f #f #t))

(parameterize ((motion-sysfs-root (string-append root "/sys"))
               (motion-clock (lambda () now)))
  (test-equal "nothing to read" #f (paused-now))
  (put! "/state/burl/session.json" "{\"game\":true}")
  (test-equal "cached within a second" #f (motion-paused?))
  (test-equal "game mode" #t (paused-now))
  (put! "/config/burl/shell.json" "{\"performance\":{\"pauseAnimations\":false}}")
  (test-equal "setting keeps game mode moving" #f (paused-now))
  (put! epp "power\n")
  (test-equal "power saver from the driver" #t (paused-now))
  (put! epp "balance_performance\n")
  (put! "/sys/firmware/acpi/platform_profile" "low-power\n")
  (test-equal "power saver from the platform" #t (paused-now)))

(test-equal "ambience on" #t (ambience? 'leaves))
(setenv "BURL_NO_AMBIENT" "1")
(test-equal "ambience off" #f (ambience? 'grow))

(system* "rm" "-rf" root)
(let ((failures (test-runner-fail-count (test-runner-current))))
  (test-end "burl-motion")
  (exit (zero? failures)))
