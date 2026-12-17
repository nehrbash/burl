;; Bar controller that stops responding BAR_HANG_AFTER_MS after it starts, to
;; exercise the renderer's stall timeout: tests/bar-liveness.sh.
(use-modules (burl bar))
(define started (get-internal-real-time))
(define (elapsed-ms)
  (quotient (* 1000 (- (get-internal-real-time) started)) internal-time-units-per-second))
(let ((limit (string->number (or (getenv "BAR_HANG_AFTER_MS") ""))))
  (when limit
    (bar-add-tick-hook! (lambda () (when (> (elapsed-ms) limit) (let loop () (loop)))))))
(bar-main (cdr (command-line)))
