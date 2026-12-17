(define-module (burl panel-kit)
  #:use-module (hearth ui)
  #:use-module (srfi srfi-1)
  #:use-module (srfi srfi-13)
  #:export (panel-field panel-wall-ms panel-monotonic-ms panel-send-to panel-replace-channel
            panel-service-envelope panel-desktop-input? panel-worker panel-bin-directory))

(define (panel-field object key) (and (list? object) (ui-field object key)))

(define (panel-monotonic-ms)
  (quotient (* 1000 (get-internal-real-time)) internal-time-units-per-second))

(define (panel-wall-ms)
  (let ((now (gettimeofday))) (+ (* 1000 (car now)) (quotient (cdr now) 1000))))

(define (panel-send-to send! name)
  (lambda (request) (send! name request)))

(define (panel-replace-channel message channel)
  (acons "channel" channel (alist-delete 'channel (alist-delete "channel" message))))

;; A stopped worker reaches the model as an unavailable service envelope.
(define (panel-service-envelope message service)
  (if (equal? (panel-field message "type") "unavailable")
      `((version . 1) (service . ,service) (status . "unavailable")
        (observed_at_ms . ,(panel-wall-ms)) (state . null)
        (error . ,(or (panel-field message "error") "Worker stopped")))
      message))

(define (panel-desktop-input? message channel)
  (and (equal? channel "desktop") (equal? (panel-field message "channel") channel)))

;; The parent fallback covers keybind launches under `env -i`, which have no
;; PATH: `hearth panel` is the process that spawned this Guile. Under Guix its
;; image is the wrapped `.hearth-real` beside the `hearth` wrapper.
(define (parent-hearth-directory)
  (catch 'system-error
    (lambda ()
      (let ((directory (dirname (readlink (format #f "/proc/~a/exe" (getppid))))))
        (and (file-exists? (string-append directory "/hearth")) directory)))
    (lambda _ #f)))

;; HEARTH_BIN names the directory of the Hearth worker binaries; otherwise it is
;; the directory of the first `hearth` on PATH, then that of the parent `hearth`.
(define (panel-bin-directory)
  (or (getenv "HEARTH_BIN")
      (find (lambda (directory) (file-exists? (string-append directory "/hearth")))
            (string-split (or (getenv "PATH") "") #\:))
      (parent-hearth-directory)
      (error "Cannot locate the Hearth binaries; set HEARTH_BIN")))

(define (panel-worker name program arguments)
  `((name . ,name) (program . ,(string-append (panel-bin-directory) "/" program))
    (arguments . ,arguments)))
