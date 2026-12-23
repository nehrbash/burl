(define-module (burl launcher children)
  #:use-module (json)
  #:use-module (rnrs bytevectors)
  #:use-module (ice-9 binary-ports)
  #:use-module (ice-9 iconv)
  #:use-module (srfi srfi-1)
  #:use-module (srfi srfi-9)
  #:use-module (srfi srfi-13)
  #:export (make-pool pool-run! pool-cancel! pool-detach! pool-request! pool-after!
            pool-step! pool-busy? pool-kill-all! find-program monotonic-ms))

;; Every child of the launcher worker: argv only, bounded output, a deadline,
;; a bounded number at once, and no callback before the next `pool-step!`.

(define max-queued 4096)
(define max-pending 32)
(define max-reply 2097152)

(define (monotonic-ms)
  (quotient (* 1000 (get-internal-real-time)) internal-time-units-per-second))

(define (executable? path)
  (and (access? path X_OK)
       (let ((info (stat path #f))) (and info (eq? (stat:type info) 'regular)))))

;; NAME on PATH, in the Guix profiles or in EXTRA directories, or #f.
(define* (find-program name #:key (extra '()) (env getenv))
  (if (string-index name #\/)
      (and (executable? name) name)
      (let* ((home (or (env "HOME") ""))
             (hearth (and (string-prefix? "hearth-" name) (env "HEARTH_BIN")))
             (directories
              (append (if hearth (list hearth) '())
                      (string-split (or (env "PATH") "") #\:)
                      (list (string-append home "/.guix-home/profile/bin"))
                      extra
                      (list "/run/current-system/profile/bin"))))
        (any (lambda (directory)
               (and (not (string-null? directory))
                    (let ((path (string-append directory "/" name)))
                      (and (executable? path) path))))
             directories))))

(define-record-type <job>
  (make-job argv environment outgoing sent input output pid chunks size max-output
            timeout-ms deadline callback status eof? essential? service)
  job?
  (argv job-argv) (environment job-environment)
  (outgoing job-outgoing set-job-outgoing!) (sent job-sent set-job-sent!)
  (input job-input set-job-input!) (output job-output set-job-output!)
  (pid job-pid set-job-pid!)
  (chunks job-chunks set-job-chunks!) (size job-size set-job-size!)
  (max-output job-max-output) (timeout-ms job-timeout-ms)
  (deadline job-deadline set-job-deadline!)
  (callback job-callback set-job-callback!)
  (status job-status set-job-status!) (eof? job-eof? set-job-eof!)
  (essential? job-essential?) (service job-service))

(define-record-type <service>
  (make-service name argv job pending serial)
  service?
  (name service-name) (argv service-argv) (job service-job set-service-job!)
  ;; request id -> (callback deadline essential?)
  (pending service-pending) (serial service-serial set-service-serial!))

(define-record-type <timer>
  (make-timer deadline thunk)
  timer?
  (deadline timer-deadline) (thunk timer-thunk))

(define-record-type <pool>
  (%make-pool max resolve queue running timers deferred services)
  pool?
  (max pool-max) (resolve pool-resolve)
  (queue pool-queue set-pool-queue!)
  (running pool-running set-pool-running!)
  (timers pool-timers set-pool-timers!)
  (deferred pool-deferred set-pool-deferred!)
  (services pool-services))

;; SERVICES is an alist of name -> argv for long-lived request/reply programs.
(define* (make-pool #:key (max 8) (resolve find-program) (services '()))
  (sigaction SIGPIPE SIG_IGN)
  (%make-pool max resolve '() '() '() '()
              (map (lambda (entry)
                     (cons (car entry)
                           (make-service (car entry) (cdr entry) #f (make-hash-table) 0)))
                   services)))

(define (defer! pool thunk)
  (set-pool-deferred! pool (cons thunk (pool-deferred pool))))

(define (safely what thunk)
  (catch #t thunk
    (lambda (key . args)
      (format (current-error-port) "launcher: ~a failed: ~a\n" what key))))

(define (complete! pool job status)
  (let ((callback (job-callback job)))
    (when callback
      (set-job-callback! job #f)
      (let ((output (bytevector->string (concatenate-chunks (reverse (job-chunks job)))
                                        "UTF-8" 'substitute)))
        (defer! pool (lambda () (safely "child callback" (lambda () (callback status output)))))))))

(define (concatenate-chunks chunks)
  (let ((out (make-bytevector (fold (lambda (chunk sum) (+ sum (bytevector-length chunk)))
                                    0 chunks))))
    (fold (lambda (chunk offset)
            (bytevector-copy! chunk 0 out offset (bytevector-length chunk))
            (+ offset (bytevector-length chunk)))
          0 chunks)
    out))

(define* (pool-run! pool argv on-exit #:key input (environment '()) (timeout-ms 5000)
                    (max-output 1048576) essential?)
  (let ((job (make-job argv environment
                       (cond ((string? input) (list (string->utf8 input)))
                             (input (list input))
                             (else '()))
                       0 #f #f #f '() 0 max-output timeout-ms #f on-exit #f #f essential? #f)))
    ;; Actions do not wait behind image conversions.
    (cond (essential? (set-pool-queue! pool (cons job (pool-queue pool))))
          ((< (length (pool-queue pool)) max-queued)
           (set-pool-queue! pool (append (pool-queue pool) (list job))))
          (else (complete! pool job 'spawn-failed)))
    job))

(define (merged-environment overrides)
  (append (map (lambda (entry) (string-append (car entry) "=" (cdr entry))) overrides)
          (remove (lambda (line)
                    (any (lambda (entry) (string-prefix? (string-append (car entry) "=") line))
                         overrides))
                  (environ))))

(define (close-quietly port)
  (when port (false-if-exception (close-port port))))

(define (start! pool job)
  (let* ((argv (job-argv job))
         (service (job-service job))
         (piped? (or service (pair? (job-outgoing job))))
         (input (and piped? (pipe)))
         (output (pipe))
         (null-in (and (not piped?) (open-file "/dev/null" "r")))
         (null-error (open-file "/dev/null" "w")))
    (define (abandon)
      (when input (close-quietly (cdr input)))
      (close-quietly (car output)))
    (let ((pid (false-if-exception
                (let ((program ((pool-resolve pool) (car argv))))
                  (and program
                       (spawn program argv
                              #:environment (merged-environment (job-environment job))
                              #:input (if input (car input) null-in)
                              #:output (cdr output)
                              #:error null-error))))))
      (close-quietly null-in)
      (close-quietly null-error)
      (when input (close-quietly (car input)))
      (close-quietly (cdr output))
      (if pid
          (begin
            (set-job-pid! job pid)
            (when input
              (setvbuf (cdr input) 'none)
              (set-job-input! job (cdr input)))
            (setvbuf (car output) 'block 65536)
            (set-job-output! job (car output))
            (set-job-deadline! job (and (not service)
                                        (+ (monotonic-ms) (job-timeout-ms job))))
            (set-pool-running! pool (cons job (pool-running pool))))
          (begin
            (abandon)
            (complete! pool job 'spawn-failed)
            (when service (service-failed! pool service)))))))

(define (release! pool job)
  (close-quietly (job-input job))
  (close-quietly (job-output job))
  (set-job-input! job #f)
  (set-job-output! job #f)
  (set-job-pid! job #f)
  (set-pool-running! pool (delq job (pool-running pool))))

(define (kill-job! pool job)
  (when (job-pid job)
    (false-if-exception (kill (job-pid job) SIGKILL))
    (false-if-exception (waitpid (job-pid job))))
  (release! pool job))

(define (abort! pool job status)
  (kill-job! pool job)
  (let ((service (job-service job)))
    (if service
        (service-failed! pool service)
        (complete! pool job status))))

(define (pool-cancel! pool job)
  (set-job-callback! job #f)
  (set-pool-queue! pool (delq job (pool-queue pool)))
  (when (job-pid job) (kill-job! pool job)))

;; Starts ARGV in its own session so it outlives the worker; #t when started.
(define (pool-detach! pool argv)
  (let ((resolve (pool-resolve pool)))
    (and (false-if-exception
          (let ((program (resolve (car argv)))
                (setsid (resolve "setsid")))
            (and program
                 (let* ((input (open-file "/dev/null" "r"))
                        (output (open-file "/dev/null" "w"))
                        (pid (spawn (or setsid program)
                                    (if setsid (cons* "setsid" "-f" program (cdr argv)) argv)
                                    #:input input #:output output #:error output)))
                   (close-port input)
                   (close-port output)
                   (if setsid
                       (eqv? 0 (status:exit-val (cdr (waitpid pid))))
                       #t)))))
         #t)))

(define (pool-after! pool ms thunk)
  (let ((timer (make-timer (+ (monotonic-ms) ms) thunk)))
    (set-pool-timers! pool (cons timer (pool-timers pool)))
    timer))

;;; Services

(define (service-failed! pool service)
  (let ((waiting (hash-map->list (lambda (id entry) entry) (service-pending service))))
    (hash-clear! (service-pending service))
    (set-service-job! service #f)
    (for-each (lambda (entry) (reply! pool (car entry) #f)) waiting)))

(define (reply! pool callback reply)
  (defer! pool (lambda () (safely "service reply" (lambda () (callback reply))))))

(define* (pool-request! pool name message callback #:key (timeout-ms 5000) essential?)
  (let ((service (assoc-ref (pool-services pool) name)))
    (if (or (not service)
            (>= (hash-count (const #t) (service-pending service)) max-pending))
        (reply! pool callback #f)
        (begin
          (set-service-serial! service (+ 1 (service-serial service)))
          (unless (service-job service)
            (let ((job (make-job (service-argv service) '() '() 0 #f #f #f '() 0 max-reply
                                 0 #f #f #f #f #f service)))
              (set-service-job! service job)
              (set-pool-queue! pool (cons job (pool-queue pool)))))
          (let ((id (format #f "~a.~a" name (service-serial service)))
                (job (service-job service)))
            (hash-set! (service-pending service) id
                       (list callback (+ (monotonic-ms) timeout-ms) essential?))
            (set-job-outgoing!
             job (append (job-outgoing job)
                         (list (string->utf8
                                (string-append
                                 (scm->json-string (acons "request_id" id message))
                                 "\n"))))))))))

(define (service-line! pool service line)
  (let* ((reply (false-if-exception (json-string->scm line)))
         (id (and (pair? reply) (assoc-ref reply "request_id")))
         (entry (and (string? id) (hash-ref (service-pending service) id))))
    (when entry
      (hash-remove! (service-pending service) id)
      (reply! pool (car entry) reply))))

;; Keeps the unfinished tail of a service's output in the job.
(define (service-output! pool job bytes)
  (let loop ((bytes bytes))
    (let ((newline (let find ((i 0))
                     (and (< i (bytevector-length bytes))
                          (if (= 10 (bytevector-u8-ref bytes i)) i (find (+ i 1)))))))
      (if newline
          (let ((line (make-bytevector newline))
                (rest (make-bytevector (- (bytevector-length bytes) newline 1))))
            (bytevector-copy! bytes 0 line 0 newline)
            (bytevector-copy! bytes (+ newline 1) rest 0 (bytevector-length rest))
            (service-line! pool (job-service job)
                           (bytevector->string
                            (concatenate-chunks (reverse (cons line (job-chunks job))))
                            "UTF-8" 'substitute))
            (set-job-chunks! job '())
            (set-job-size! job 0)
            (loop rest))
          (begin
            (set-job-chunks! job (cons bytes (job-chunks job)))
            (set-job-size! job (+ (job-size job) (bytevector-length bytes)))
            (when (> (job-size job) max-reply) (abort! pool job 'overflow)))))))

;;; The loop

(define (read-ready! pool job)
  (let ((bytes (false-if-exception (get-bytevector-some (job-output job)))))
    (cond ((or (not bytes) (eof-object? bytes)) (set-job-eof! job #t))
          ((job-service job) (service-output! pool job bytes))
          (else
           (set-job-chunks! job (cons bytes (job-chunks job)))
           (set-job-size! job (+ (job-size job) (bytevector-length bytes)))
           (when (> (job-size job) (job-max-output job))
             (set-job-chunks! job '())
             (abort! pool job 'overflow))))))

;; A writable pipe takes PIPE_BUF bytes without blocking.
(define (write-ready! job)
  (let* ((bytes (car (job-outgoing job)))
         (count (min 4096 (- (bytevector-length bytes) (job-sent job)))))
    (if (false-if-exception
         (begin (put-bytevector (job-input job) bytes (job-sent job) count) #t))
        (set-job-sent! job (+ (job-sent job) count))
        (set-job-sent! job (bytevector-length bytes)))
    (when (>= (job-sent job) (bytevector-length bytes))
      (set-job-outgoing! job (cdr (job-outgoing job)))
      (set-job-sent! job 0)
      (when (and (not (job-service job)) (null? (job-outgoing job)))
        (close-quietly (job-input job))
        (set-job-input! job #f)))))

(define (readable? port)
  (pair? (car (select (list port) '() '() 0))))

(define (drain! pool job)
  (let loop ((rounds 0))
    (when (and (job-output job) (not (job-eof? job)) (< rounds 256) (readable? (job-output job)))
      (read-ready! pool job)
      (loop (+ rounds 1)))))

(define (reap! pool job)
  (when (job-pid job)
    (let ((result (false-if-exception (waitpid (job-pid job) WNOHANG))))
      (when (and result (not (zero? (car result))))
        (set-job-status! job (or (status:exit-val (cdr result)) 'killed))
        (drain! pool job)
        ;; `drain!` may already have aborted an oversized job.
        (when (job-pid job)
          (release! pool job)
          (if (job-service job)
              (service-failed! pool (job-service job))
              (complete! pool job (job-status job))))))))

(define (expire! pool now)
  (for-each (lambda (job)
              (when (and (job-pid job) (job-deadline job) (>= now (job-deadline job)))
                (abort! pool job 'timeout)))
            (pool-running pool))
  (for-each
   (lambda (named)
     (let* ((service (cdr named))
            (late (hash-fold (lambda (id entry found)
                               (if (>= now (cadr entry)) (cons (cons id entry) found) found))
                             '() (service-pending service))))
       (for-each (lambda (pair)
                   (hash-remove! (service-pending service) (car pair))
                   (reply! pool (cadr pair) #f))
                 late)))
   (pool-services pool)))

(define (fire-timers! pool now)
  (call-with-values
      (lambda ()
        (partition (lambda (timer) (>= now (timer-deadline timer))) (pool-timers pool)))
    (lambda (due later)
      (set-pool-timers! pool later)
      (for-each (lambda (timer) (safely "timer" (timer-thunk timer)))
                (sort due (lambda (a b) (< (timer-deadline a) (timer-deadline b))))))))

(define (run-deferred! pool)
  (let loop ((rounds 0))
    (when (and (pair? (pool-deferred pool)) (< rounds 32))
      (let ((batch (reverse (pool-deferred pool))))
        (set-pool-deferred! pool '())
        (for-each (lambda (thunk) (thunk)) batch)
        (loop (+ rounds 1))))))

(define (start-queued! pool)
  (let loop ()
    (when (and (pair? (pool-queue pool)) (< (length (pool-running pool)) (pool-max pool)))
      (let ((job (car (pool-queue pool))))
        (set-pool-queue! pool (cdr (pool-queue pool)))
        (start! pool job)
        (loop)))))

(define (next-wait pool now max-ms)
  (if (pair? (pool-deferred pool))
      0
      (let ((deadlines
             (append (map timer-deadline (pool-timers pool))
                     (filter-map job-deadline (pool-running pool)))))
        (max 0 (fold (lambda (deadline best) (min best (- deadline now)))
                     ;; A grandchild may hold a finished child's pipe open.
                     (if (null? (pool-running pool)) max-ms (min max-ms 50))
                     deadlines)))))

;; Runs callbacks, moves bytes and waits at most MAX-MS. Returns the members of
;; EXTRA ports that are readable.
(define* (pool-step! pool #:key (extra '()) (max-ms 1000))
  (run-deferred! pool)
  (start-queued! pool)
  (let* ((running (pool-running pool))
         (readers (filter (lambda (job) (not (job-eof? job))) running))
         (writers (filter (lambda (job) (and (job-input job) (pair? (job-outgoing job))))
                          running))
         (wait (next-wait pool (monotonic-ms) max-ms))
         (ready (catch 'system-error
                  (lambda ()
                    (select (append extra (map job-output readers))
                            (map job-input writers)
                            '()
                            (quotient wait 1000)
                            (* 1000 (remainder wait 1000))))
                  (lambda _ (list '() '() '())))))
    (for-each (lambda (job)
                (when (and (job-input job) (memq (job-input job) (cadr ready)))
                  (write-ready! job)))
              writers)
    (for-each (lambda (job)
                (when (and (job-output job) (memq (job-output job) (car ready)))
                  (read-ready! pool job)))
              readers)
    (for-each (lambda (job) (reap! pool job)) (pool-running pool))
    (expire! pool (monotonic-ms))
    (fire-timers! pool (monotonic-ms))
    (run-deferred! pool)
    (start-queued! pool)
    (filter (lambda (port) (memq port (car ready))) extra)))

;; With ESSENTIAL, only whether an action is still outstanding.
(define* (pool-busy? pool #:key essential)
  (let ((matters? (lambda (job) (or (not essential) (job-essential? job)))))
    (or (pair? (pool-deferred pool))
        (any matters? (pool-queue pool))
        (any (lambda (job) (and (not (job-service job)) (matters? job))) (pool-running pool))
        (any (lambda (named)
               (hash-fold (lambda (id entry busy?)
                            (or busy? (not essential) (caddr entry)))
                          #f (service-pending (cdr named))))
             (pool-services pool))
        (and (not essential) (pair? (pool-timers pool))))))

;; Ends every child; unfinished actions are left to finish by themselves.
(define (pool-kill-all! pool)
  (set-pool-queue! pool '())
  (set-pool-timers! pool '())
  (set-pool-deferred! pool '())
  (for-each (lambda (job)
              (set-job-callback! job #f)
              (if (job-essential? job)
                  (release! pool job)
                  (kill-job! pool job)))
            (pool-running pool)))
