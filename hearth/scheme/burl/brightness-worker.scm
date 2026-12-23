(define-module (burl brightness-worker)
  #:use-module (json)
  #:use-module (rnrs bytevectors)
  #:use-module (ice-9 binary-ports)
  #:use-module (ice-9 ftw)
  #:use-module (ice-9 match)
  #:use-module (ice-9 regex)
  #:use-module (ice-9 textual-ports)
  #:use-module (srfi srfi-1)
  #:use-module (srfi srfi-9)
  #:use-module (srfi srfi-13)
  #:export (parse-ddc-outputs parse-ddc-level make-core core-request! core-tick!
            core-state run-brightness-worker))

;; Hub worker for `burl-brightness`, the single owner of ddcutil: one program
;; runs at a time and requests made meanwhile merge, because a DDC write takes a
;; noticeable part of a second.

;; Monitor buttons change the level too, so an old reading is taken again.
(define level-lifetime-ms 5000)
(define redetect-ms 30000)
(define heartbeat-ms 5000)
(define max-outputs 16)
(define max-waiting 64)
(define max-line 4096)

(define (field object key)
  (and (pair? object) (let ((entry (assoc key object))) (and entry (cdr entry)))))

;; ((CONNECTOR . BUS) ...) from `ddcutil detect --brief`.
(define (parse-ddc-outputs text)
  (let loop ((lines (map string-trim-both (string-split text #\newline))) (bus #f) (found '()))
    (match lines
      (() (reverse found))
      ((line . rest)
       (cond ((string-prefix? "Display " line) (loop rest #f found))
             ;; ddcutil lists a monitor it cannot control under this heading.
             ((string-prefix? "Invalid display" line) (loop rest 'invalid found))
             ((and (not bus) (string-match "^I2C bus: */dev/i2c-([0-9]+)$" line))
              => (lambda (m) (loop rest (match:substring m 1) found)))
             ((and (string? bus) (string-match "^DRM[ _]connector: *card[0-9]+-(.+)$" line))
              => (lambda (m) (loop rest bus (acons (match:substring m 1) bus found))))
             (else (loop rest bus found)))))))

(define (percent current maximum)
  (and current maximum (positive? maximum)
       (max 0 (min 100 (inexact->exact (round (* 100 (/ current maximum))))))))

;; "VCP 10 C 50 100" from `ddcutil getvcp 10 --brief`.
(define (parse-ddc-level text)
  (match (string-tokenize text)
    (("VCP" "10" "C" current maximum . _) (percent (string->number current) (string->number maximum)))
    (_ #f)))

(define (sysfs-backlight)
  (define root "/sys/class/backlight")
  (define (number path)
    (false-if-exception
     (string->number (string-trim-both (call-with-input-file path get-string-all)))))
  (let ((devices (or (scandir root (lambda (n) (not (string-prefix? "." n)))) '())))
    (and (pair? devices)
         (let ((base (string-append root "/" (car devices))))
           (percent (number (string-append base "/brightness"))
                    (number (string-append base "/max_brightness")))))))

(define-record-type <core>
  (%make-core start poll backlight buses detected-at levels waiting job results)
  core?
  (start core-start) (poll core-poll) (backlight core-backlight)
  ;; 'unknown until the first detect.
  (buses buses set-buses!)
  (detected-at detected-at set-detected-at!)
  ;; CONNECTOR -> (LEVEL . READ-AT); LEVEL #f after a failed read
  (levels levels set-levels!)
  ;; ((CONNECTOR KIND VALUE IDS) ...), oldest first, KIND set or step
  (waiting waiting set-waiting!)
  ;; (KIND CONNECTOR IDS PROCESS) or #f
  (job job set-job!)
  (results results set-results!))

;; The worker must load without Hearth's modules, which the hub's environment
;; does not name, so it cannot share (burl job).
(define job-limit-ms 15000)

(define (monotonic-ms) (quotient (* 1000 (get-internal-real-time)) internal-time-units-per-second))
(define (epoch-ms) (let ((t (gettimeofday))) (+ (* 1000 (car t)) (quotient (cdr t) 1000))))

;; (PID PORT DEADLINE); the output is short enough to sit in the pipe until exit.
(define (run argv)
  (let* ((ends (pipe))
         (null (open-file "/dev/null" "r+"))
         (pid (catch #t
                (lambda () (spawn (car argv) argv #:input null #:output (cdr ends)))
                (lambda (key . args)
                  (close-port (car ends))
                  (close-port (cdr ends))
                  (close-port null)
                  (apply throw key args)))))
    (close-port (cdr ends))
    (close-port null)
    (list pid (car ends) (+ (monotonic-ms) job-limit-ms))))

;; #f while running, (OUTPUT) on success, () on failure or timeout.
(define (poll-process process)
  (match process
    ((pid port deadline)
     (define (finish status)
       (let ((text (and (eqv? 0 (status:exit-val status))
                        (false-if-exception (get-string-all port)))))
         (close-port port)
         (if text (list text) '())))
     (let ((result (waitpid pid WNOHANG)))
       (cond ((not (zero? (car result))) (finish (cdr result)))
             ((> (monotonic-ms) deadline)
              (kill pid SIGKILL)
              (finish (cdr (waitpid pid))))
             (else #f))))))

(define* (make-core #:key (start run) (poll poll-process) (backlight sysfs-backlight))
  (%make-core start poll backlight 'unknown 0 '() '() #f '()))

(define (reply! core ids status error)
  (set-results! core (append (results core) (map (lambda (id) (list id status error)) ids))))

(define (request-parts request)
  (let ((action (field request "action"))
        (connector (field request "connector"))
        (value (field request "percent")))
    (and (string? connector) (<= (string-length connector) 64)
         (exact-integer? value)
         (cond ((and (equal? action "set") (<= 0 value 100)) (list connector 'set value))
               ((and (equal? action "step") (<= -100 value 100)) (list connector 'step value))
               (else #f)))))

(define (clamp value) (max 0 (min 100 value)))

(define (core-request! core id request)
  (match (request-parts request)
    (#f (reply! core (list id) "rejected" "Invalid brightness request"))
    ((connector kind value)
     (match (assoc connector (waiting core))
       (#f (if (>= (length (waiting core)) max-outputs)
               (reply! core (list id) "rejected" "Too many outputs")
               (set-waiting! core (append (waiting core)
                                          (list (list connector kind value (list id)))))))
       ((_ old-kind old-value ids)
        (if (>= (length ids) max-waiting)
            (reply! core (list id) "rejected" "Too many requests")
            (let ((merged (if (eq? kind 'set)
                              (list connector 'set value (cons id ids))
                              (list connector old-kind
                                    (if (eq? old-kind 'set)
                                        (clamp (+ old-value value))
                                        (max -100 (min 100 (+ old-value value))))
                                    (cons id ids)))))
              (set-waiting! core (map (lambda (w) (if (equal? (car w) connector) merged w))
                                      (waiting core))))))))))

(define (level-of core connector)
  (let ((entry (assoc connector (levels core)))) (and entry (cadr entry))))

(define (set-level! core connector value now)
  (set-levels! core (assoc-set! (list-copy (levels core)) connector (list value now))))

(define (fresh? core connector now)
  (let ((entry (assoc connector (levels core))))
    (and entry (cadr entry) (<= (- now (caddr entry)) level-lifetime-ms))))

(define (begin-job! core kind connector ids argv)
  (catch 'system-error
    (lambda () (set-job! core (list kind connector ids ((core-start core) argv))))
    (lambda _ (finish! core kind connector ids #f (monotonic-ms)))))

(define (drop-waiting! core connector)
  (set-waiting! core (remove (lambda (w) (equal? (car w) connector)) (waiting core))))

(define (waiting-ids core connector)
  (match (assoc connector (waiting core)) ((_ _ _ ids) ids) (#f '())))

(define (finish! core kind connector ids text now)
  (case kind
    ((detect)
     (set-buses! core (if text (parse-ddc-outputs text) '()))
     (set-detected-at! core now)
     (set-levels! core '()))
    ((read)
     (let ((value (and text (parse-ddc-level text))))
       (set-level! core connector value now)
       (unless value
         (reply! core (waiting-ids core connector) "failed" "Cannot read the monitor")
         (drop-waiting! core connector))))
    ((write)
     (if text
         (reply! core ids "applied" #f)
         (begin (set-level! core connector #f now)
                (reply! core ids "failed" "Cannot set brightness"))))))

(define (write! core connector ids level target argv now)
  (drop-waiting! core connector)
  (if (eqv? level target)
      (reply! core ids "applied" #f)
      (begin
        (when (assoc connector (buses core)) (set-level! core connector target now))
        (begin-job! core 'write connector ids argv))))

(define (serve! core entry now)
  (match entry
    ((connector kind value ids)
     (define (target level) (clamp (if (eq? kind 'set) value (+ level value))))
     (let ((bus (assoc-ref (buses core) connector)))
       (cond
        ((and bus (not (fresh? core connector now)))
         (begin-job! core 'read connector '() (list "ddcutil" "-b" bus "getvcp" "10" "--brief")))
        (bus
         (let ((level (level-of core connector)))
           (write! core connector ids level (target level)
                   (list "ddcutil" "-b" bus "setvcp" "10" (number->string (target level))) now)))
        (((core-backlight core))
         => (lambda (level)
              (write! core connector ids level (target level)
                      (list "brightnessctl" "--class=backlight" "--quiet" "set"
                            (string-append (number->string (target level)) "%"))
                      now)))
        ;; A monitor plugged in since the last look.
        ((> (- now (detected-at core)) redetect-ms)
         (begin-job! core 'detect #f '() '("ddcutil" "detect" "--brief")))
        (else
         (drop-waiting! core connector)
         (reply! core ids "failed" "This output cannot be dimmed")))))))

(define (next! core now)
  (cond
   ((eq? (buses core) 'unknown)
    (begin-job! core 'detect #f '() '("ddcutil" "detect" "--brief")))
   ((pair? (waiting core)) (serve! core (car (waiting core)) now))
   ((find (lambda (bus) (not (assoc (car bus) (levels core)))) (buses core))
    => (match-lambda
         ((connector . bus)
          (begin-job! core 'read connector '()
                      (list "ddcutil" "-b" bus "getvcp" "10" "--brief")))))))

;; Advances the running program and returns the (ID STATUS ERROR) results.
(define (core-tick! core now)
  (match (job core)
    ((kind connector ids process)
     (let ((result ((core-poll core) process)))
       (when result
         (set-job! core #f)
         (finish! core kind connector ids (and (pair? result) (car result)) now))))
    (#f #f))
  (unless (job core) (next! core now))
  (let ((out (results core)))
    (set-results! core '())
    out))

;; The published state, or #f before the first detect finishes.
(define (core-state core)
  (and (not (eq? (buses core) 'unknown))
       (let ((ddc (filter-map (lambda (bus)
                                (let ((level (level-of core (car bus))))
                                  (and level `(("connector" . ,(car bus)) ("method" . "ddc")
                                               ("level" . ,level)))))
                              (buses core)))
             (backlight ((core-backlight core))))
         `(("outputs" . ,(list->vector
                          (if backlight
                              (append ddc `((("connector" . null) ("method" . "backlight")
                                             ("level" . ,backlight))))
                              ddc)))))))

(define (run-brightness-worker)
  (let ((core (make-core))
        (in (current-input-port))
        (out (current-output-port))
        (pending "")
        (last #f)
        (last-at 0))
    (define (emit! value)
      (display (scm->json-string value) out)
      (newline out)
      (force-output out))
    (define (handle! line)
      (let* ((message (false-if-exception (json-string->scm line)))
             (id (field message "request_id")))
        (when (and (equal? (field message "type") "action")
                   (string? id) (<= 1 (string-length id) 128))
          (core-request! core id (field message "request")))))
    ;; #f at end of input.
    (define (read-input!)
      (let ((chunk (get-bytevector-some in)))
        (and (not (eof-object? chunk))
             (let split ((text (string-append pending (or (false-if-exception (utf8->string chunk)) ""))))
               (let ((end (string-index text #\newline)))
                 (cond (end (handle! (substring text 0 end))
                            (split (substring text (+ end 1))))
                       (else (set! pending (if (> (string-length text) max-line) "" text))
                             #t)))))))
    (setvbuf in 'block 4096)
    (sigaction SIGPIPE SIG_DFL)
    (let loop ()
      (let ((now (monotonic-ms)))
        (for-each (match-lambda
                    ((id status error)
                     (emit! `(("type" . "result") ("request_id" . ,id) ("status" . ,status)
                              ("error" . ,(or error 'null))))))
                  (core-tick! core now))
        (let ((state (core-state core)))
          (when (and state (or (not (equal? state last)) (>= (- now last-at) heartbeat-ms)))
            (set! last state)
            (set! last-at now)
            (emit! `(("version" . 1) ("service" . "burl-brightness") ("status" . "available")
                     ("observed_at_ms" . ,(epoch-ms)) ("state" . ,state) ("error" . null))))))
      (when (or (null? (car (select (list in) '() '() 0 100000))) (read-input!))
        (loop)))))
