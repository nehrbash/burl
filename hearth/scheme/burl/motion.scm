(define-module (burl motion)
  #:use-module (burl system-worker)
  #:use-module (json)
  #:use-module (srfi srfi-1)
  #:export (motion-paused? ambience? ambience-set! motion-pauses? motion-sysfs-root
            motion-clock))

;; Whether decorative animation should stand still, for game mode and the
;; Ambience settings, read from files so nothing is spawned.

(define cache-ms 1000)

(define motion-sysfs-root (make-parameter "/sys"))
(define motion-clock
  (make-parameter
   (lambda ()
     (quotient (* 1000 (get-internal-real-time)) internal-time-units-per-second))))

(define (state-directory)
  (let ((value (getenv "XDG_STATE_HOME")))
    (if (and value (string-prefix? "/" value))
        value
        (string-append (or (getenv "HOME") "") "/.local/state"))))

(define (first-line file)
  (false-if-exception
   (call-with-input-file file
     (lambda (port)
       (let loop ((chars '()))
         (let ((char (read-char port)))
           (if (or (eof-object? char) (char=? char #\newline))
               (list->string (reverse chars))
               (loop (cons char chars)))))))))

;; power-profiles-daemon applies power-saver through whichever of these the
;; machine's driver has.
(define (power-saver?)
  (let ((read (lambda (path) (first-line (string-append (motion-sysfs-root) path)))))
    (or (equal? "low-power" (read "/firmware/acpi/platform_profile"))
        (equal? "power" (read "/devices/system/cpu/cpu0/cpufreq/energy_performance_preference")))))

;; The session worker records game mode (the performance profile) here.
(define (game-mode?)
  (let ((state (false-if-exception
                (call-with-input-file
                    (string-append (state-directory) "/burl/session.json")
                  json->scm))))
    (and (pair? state) (eq? #t (assoc-ref state "game")))))

;; SETTING is performance.pauseAnimations; only an explicit #f keeps game mode moving.
(define (motion-pauses? power-saver? game? setting)
  (or power-saver? (and game? (not (eq? setting #f)))))

(define (read-paused)
  (motion-pauses? (power-saver?)
                  (game-mode?)
                  (burl-setting (load-burl-settings) '("performance" "pauseAnimations") #t)))

(define cache #f)                       ; (TIME SOURCES . PAUSED?)

(define (motion-paused?)
  (let ((now ((motion-clock)))
        (sources (list (motion-sysfs-root) (getenv "XDG_STATE_HOME") (getenv "XDG_CONFIG_HOME"))))
    (unless (and cache
                 (< (- now (car cache)) cache-ms)
                 (equal? sources (cadr cache)))
      (set! cache (cons* now sources (read-paused))))
    (cddr cache)))

;; Present while `burl shell ambience off' holds, until the session ends.
(define (still-file)
  (let ((runtime (getenv "XDG_RUNTIME_DIR")))
    (and runtime (string-append runtime "/burl-still"))))

(define (ambience-set! on?)
  (let ((file (still-file)))
    (cond ((not file) #f)
          ((not on?) (call-with-output-file file (const #t)))
          ((file-exists? file) (delete-file file)))))

;; NAME is grow, sway or leaves; BURL_NO_AMBIENT=1 or the file above stills all of them.
(define (ambience? name)
  (not (or (equal? "1" (getenv "BURL_NO_AMBIENT"))
           (let ((file (still-file))) (and file (file-exists? file))))))
