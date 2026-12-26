(define-module (burl idle-policy)
  #:use-module (burl system-worker)
  #:use-module (ice-9 match)
  #:use-module (srfi srfi-1)
  #:use-module (srfi srfi-13)
  #:export (idle-arguments idle-main))

;; Runs `hearth-idle` with the arguments `general.idle` in shell.json asks for,
;; restarting it when they change.  Lid settings are burl-session's.

(define poll-seconds 2)
(define default-lock "hearth-lock --service xlock")

(define (dpms state)
  (format #f "hyprctl dispatch 'hl.dsp.dpms({ action = \"~a\" })'" state))
(define dpms-off (dpms "disable"))
(define dpms-on (dpms "enable"))

(define (quoted word)
  (if (and (not (string-null? word))
           (string-every (char-set-union char-set:letter+digit (string->char-set "-_./:=")) word))
      word
      (string-append "'" (string-join (string-split word #\') "'\\''") "'")))

(define (field object key)
  (and (pair? object) (let ((entry (assoc key object))) (and entry (cdr entry)))))

;; The shell command for an idle action of the QML schema: a shorthand, a
;; compositor dispatch or an argument list.  #f when there is nothing to run.
(define (action-command action lock)
  (cond ((equal? action "lock") lock)
        ((equal? action "unlock") #f)
        ((equal? action "dpms off") dpms-off)
        ((equal? action "dpms on") dpms-on)
        ((and (string? action) (not (string-null? action)))
         (string-append "hyprctl dispatch " (quoted action)))
        ((and (vector? action) (positive? (vector-length action))
              (every string? (vector->list action)))
         (match (vector->list action)
           (((and name (or "suspend" "suspend-then-hibernate" "hibernate")))
            (string-append "loginctl " name))
           (("suspendThenHibernate") "loginctl suspend-then-hibernate")
           (words (string-join (map quoted words) " "))))
        (else #f)))

(define (seconds value)
  (if (and (real? value) (> value 0)) (inexact->exact (round value)) 0))

;; (SECONDS ACTION RETURN) triples.  A non-empty `timeouts` list wins over the
;; named stages.
(define (stages settings)
  (define (idle key default) (burl-setting settings (list "general" "idle" key) default))
  (let ((custom (idle "timeouts" #())))
    (if (and (vector? custom) (positive? (vector-length custom)))
        (filter-map (lambda (entry)
                      (and (not (equal? '("enabled" . #f) (assoc "enabled" entry)))
                           (positive? (seconds (field entry "timeout")))
                           (list (seconds (field entry "timeout"))
                                 (field entry "idleAction")
                                 (field entry "returnAction"))))
                    (vector->list custom))
        (let ((lock (seconds (idle "lockAfter" 300)))
              (off (seconds (idle "screenOffAfter" 600)))
              (sleep (seconds (idle "sleepAfter" 0)))
              (mode (idle "sleepAction" "suspend")))
          (filter (lambda (stage) (positive? (car stage)))
                  (list (list lock "lock" #f)
                        (list off "dpms off" "dpms on")
                        (list sleep
                              (vector (if (member mode '("suspendThenHibernate" "hibernate"))
                                          mode
                                          "suspend"))
                              #f)))))))

;; The `hearth-idle` arguments for SETTINGS.  AWAKE is the program that runs a
;; command unless keep awake is on.
(define* (idle-arguments settings awake #:key (lock default-lock))
  (define (flag key default)
    (let ((value (burl-setting settings (list "general" "idle" key) default)))
      (if (boolean? value) value default)))
  (append
   (if (flag "inhibitWhenAudio" #t) '("--inhibit-when-audio") '())
   (if (flag "inhibitWhenCharging" #f) '("--inhibit-when-charging") '())
   (append-map
    (match-lambda
      ((after action back)
       (let ((idle (action-command action lock))
             (resume (action-command back lock)))
         (if idle
             (append (list "--timeout" (number->string after)
                           (string-append (quoted awake) " unless-awake " idle))
                     (if resume (list "--resume" resume) '()))
             '()))))
    (stages settings))
   (if (flag "lockBeforeSleep" #t) (list "--before-sleep" lock) '())
   (list "--lock" lock)))

(define (stop! pid)
  (false-if-exception (kill pid SIGTERM))
  (false-if-exception (waitpid pid)))

(define (running? pid)
  (let ((status (false-if-exception (waitpid pid WNOHANG))))
    (and status (zero? (car status)))))

(define (supervise hearth-idle awake lock)
  (let ((child #f) (current #f))
    (dynamic-wind
      (const #t)
      (lambda ()
        (let loop ()
          (let ((wanted (idle-arguments (load-burl-settings) awake #:lock lock)))
            (when (and child (not (running? child)))
              (set! child #f))
            (when (and child (not (equal? wanted current)))
              (stop! child)
              (set! child #f))
            (unless child
              (set! current wanted)
              (set! child (spawn hearth-idle (cons hearth-idle wanted)))))
          (sleep poll-seconds)
          (loop)))
      (lambda () (when child (stop! child))))))

(define (idle-main args)
  (match args
    ((hearth-idle awake)
     (sigaction SIGTERM (lambda (_) (throw 'quit 0)))
     (sigaction SIGINT (lambda (_) (throw 'quit 0)))
     (catch 'quit
       (lambda ()
         (supervise hearth-idle awake (or (getenv "BURL_LOCK_COMMAND") default-lock)))
       (const #f)))
    (_ (display "Usage: idle-policy [HEARTH-IDLE]\n" (current-error-port))
       (exit 2))))
