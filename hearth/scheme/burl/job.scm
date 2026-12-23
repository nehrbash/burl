(define-module (burl job)
  #:use-module (hearth ui)
  #:use-module (burl panel-kit)
  #:use-module (ice-9 textual-ports)
  #:use-module (srfi srfi-9)
  #:export (start-job poll-job))

;; A short program run in the background whose output fits a pipe's buffer, so
;; that once it has exited reading never blocks.

(define-record-type <job>
  (make-job pid input deadline)
  job?
  (pid job-pid) (input job-input) (deadline job-deadline))

(define* (start-job program args #:key (timeout-ms 3000) (search-path? #f))
  (let* ((ends (pipe)) (input (car ends)) (output (cdr ends)))
    (dynamic-wind
      (lambda () #t)
      (lambda ()
        (catch #t
          (lambda ()
            (make-job (spawn program args #:search-path? search-path?
                             #:input (open-input-file "/dev/null") #:output output)
                      input (+ (panel-monotonic-ms) timeout-ms)))
          (lambda (key . rest) (close-port input) (apply throw key rest))))
      (lambda () (close-port output)))))

;; #f while JOB runs, then (OUTPUT) if it succeeded, or () if it failed or was
;; killed for taking too long.
(define (poll-job job)
  (define (finish status)
    (let ((text (and (eqv? 0 (status:exit-val status))
                     (false-if-exception (get-string-all (job-input job))))))
      (close-port (job-input job))
      (if text (list text) '())))
  (let ((result (waitpid (job-pid job) WNOHANG)))
    (cond ((not (zero? (car result))) (finish (cdr result)))
          ((> (panel-monotonic-ms) (job-deadline job))
           (kill (job-pid job) SIGKILL)
           (finish (cdr (waitpid (job-pid job)))))
          (else #f))))
