(define-module (burl hypr-ipc)
  #:use-module (json)
  #:use-module (rnrs bytevectors)
  #:use-module (ice-9 ftw)
  #:use-module (srfi srfi-1)
  #:use-module (srfi srfi-13)
  #:export (hypr-socket-path hypr-request hypr-json hypr-active-window hypr-indicators
            hypr-monitors hypr-dispatch! hypr-workspace-commands
            monitor-logical-size))

;; The bar needs the active window, output geometry and workspace dispatch,
;; none of which the hub's hyprland envelope carries yet.

(define max-reply 1048576)

(define (runtime-directory)
  (let ((dir (getenv "XDG_RUNTIME_DIR")))
    (and dir (positive? (string-length dir)) dir)))

;; The signature comes from the environment; without it a single running
;; instance is taken.
(define (hypr-socket-path)
  (let ((runtime (runtime-directory)) (signature (getenv "HYPRLAND_INSTANCE_SIGNATURE")))
    (and runtime
         (if (and signature (positive? (string-length signature)))
             (string-append runtime "/hypr/" signature "/.socket.sock")
             (let* ((base (string-append runtime "/hypr"))
                    (entries (if (file-exists? base)
                                 (filter (lambda (name)
                                           (file-exists? (string-append base "/" name "/.socket.sock")))
                                         (scandir base (lambda (n) (not (member n '("." ".."))))))
                                 '())))
               (and (= 1 (length entries))
                    (string-append base "/" (car entries) "/.socket.sock")))))))

(define (now-ms) (quotient (* 1000 (get-internal-real-time)) internal-time-units-per-second))

(define (wait-for port write? deadline)
  (let ((remaining (- deadline (now-ms))))
    (and (positive? remaining)
         (let ((ready (select (if write? '() (list port)) (if write? (list port) '()) '()
                              (quotient remaining 1000) (* 1000 (remainder remaining 1000)))))
           (pair? (append (car ready) (cadr ready)))))))

(define (would-block? key args)
  (and (eq? key 'system-error)
       (memv (system-error-errno (cons key args)) (list EAGAIN EWOULDBLOCK EINTR))))

;; Sends COMMAND and returns the reply text, or #f when the compositor is
;; absent, slow or answers more than 1 MiB. LINE? takes the reply to end at its
;; first newline, for a server that keeps the connection open.
(define* (hypr-request command #:key (timeout-ms 300) (path (hypr-socket-path)) line?)
  (and path
       (let ((sock (socket AF_UNIX SOCK_STREAM 0))
             (deadline (+ (now-ms) timeout-ms)))
         (dynamic-wind
           (lambda () #t)
           (lambda ()
             (catch #t
               (lambda ()
                 (connect sock AF_UNIX path)
                 (fcntl sock F_SETFL (logior O_NONBLOCK (fcntl sock F_GETFL)))
                 (let ((bytes (string->utf8 command)))
                   (let send-loop ((offset 0))
                     (when (< offset (bytevector-length bytes))
                       (let* ((chunk (make-bytevector (- (bytevector-length bytes) offset))))
                         (bytevector-copy! bytes offset chunk 0 (bytevector-length chunk))
                         (let ((sent (catch 'system-error
                                       (lambda () (send sock chunk))
                                       (lambda (key . args)
                                         (if (would-block? key args) 0 (apply throw key args))))))
                           (when (zero? sent)
                             (unless (wait-for sock #t deadline) (throw 'timeout)))
                           (send-loop (+ offset sent)))))))
                 (let loop ((acc '()) (total 0))
                   (if (not (wait-for sock #f deadline))
                       #f
                       (let* ((buffer (make-bytevector 65536))
                              (count (catch 'system-error
                                       (lambda () (recv! sock buffer))
                                       (lambda (key . args)
                                         (if (would-block? key args) -1 (apply throw key args))))))
                         (cond ((< count 0) (loop acc total))
                               ((zero? count) (utf8->string (apply bytevector-append (reverse acc))))
                               ((> (+ total count) max-reply) #f)
                               (else (let ((piece (make-bytevector count)))
                                       (bytevector-copy! buffer 0 piece 0 count)
                                       (if (and line? (= 10 (bytevector-u8-ref piece (- count 1))))
                                           (utf8->string (apply bytevector-append (reverse (cons piece acc))))
                                           (loop (cons piece acc) (+ total count))))))))))
               (lambda _ #f)))
           (lambda () (false-if-exception (close-port sock)))))))

(define (bytevector-append . parts)
  (let* ((total (fold + 0 (map bytevector-length parts))) (out (make-bytevector total)))
    (let loop ((rest parts) (offset 0))
      (unless (null? rest)
        (bytevector-copy! (car rest) 0 out offset (bytevector-length (car rest)))
        (loop (cdr rest) (+ offset (bytevector-length (car rest)))))
      out)))

;; Parsed JSON of a `j/…` query, or #f.
(define* (hypr-json query #:key (timeout-ms 300))
  (let ((reply (hypr-request (string-append "j/" query) #:timeout-ms timeout-ms)))
    (and reply (catch #t (lambda () (json-string->scm reply)) (lambda _ #f)))))

;; (TITLE . CLASS) of the focused window, "Desktop" when none, #f when the
;; compositor does not answer.
(define (hypr-active-window)
  (let ((window (hypr-json "activewindow")))
    (and (list? window)
         (let* ((class (let ((c (assoc-ref window "class")) (i (assoc-ref window "initialClass")))
                         (cond ((and (string? c) (positive? (string-length c))) c)
                               ((string? i) i)
                               (else ""))))
                (title (let ((t (assoc-ref window "title"))) (if (string? t) t class))))
           (if (and (string-null? title) (string-null? class) (null? window))
               (cons "Desktop" "")
               (cons (if (string-null? title) class title) class))))))

;; ((submap . NAME-or-#f) (caps . BOOLEAN) (num . BOOLEAN)), or #f when the
;; compositor does not answer.
(define (hypr-indicators)
  (let* ((submap (hypr-request "submap"))
         (devices (and submap (hypr-json "devices")))
         (keyboards (and (pair? devices) (assoc-ref devices "keyboards")))
         (main (and (vector? keyboards)
                    (find (lambda (k) (eq? #t (assoc-ref k "main"))) (vector->list keyboards))))
         (name (and submap (string-trim-both submap))))
    (and name
         `((submap . ,(and (not (member name '("" "default" "unknown request"))) name))
           (caps . ,(and main (eq? #t (assoc-ref main "capsLock"))))
           (num . ,(and main (eq? #t (assoc-ref main "numLock"))))))))

(define (hypr-monitors)
  (let ((monitors (hypr-json "monitors")))
    (and (vector? monitors) (vector->list monitors))))

;; (WIDTH . HEIGHT) in logical pixels of the monitor record, accounting for
;; scale and a quarter-turn transform.
(define (monitor-logical-size monitor)
  (let* ((w (assoc-ref monitor "width")) (h (assoc-ref monitor "height"))
         (scale (let ((s (assoc-ref monitor "scale"))) (if (and (real? s) (positive? s)) s 1)))
         (transform (let ((t (assoc-ref monitor "transform"))) (if (integer? t) t 0)))
         (turned? (odd? transform)))
    (and (real? w) (real? h)
         (let ((lw (/ (if turned? h w) scale)) (lh (/ (if turned? w h) scale)))
           (cons (inexact->exact (round lw)) (inexact->exact (round lh)))))))

(define (quoted value)
  (string-append "\"" (string-join (string-split (string-join (string-split value #\\) "\\\\") #\") "\\\"")
                 "\""))

(define (valid-name? name)
  (and (positive? (string-length name)) (<= (string-length name) 256)
       (string-every (lambda (c) (or (char-alphabetic? c) (char-numeric? c) (memv c '(#\_ #\- #\.))))
                     name)))

;; The dispatches that focus workspace ID from MONITOR: the Lua and the legacy
;; spellings, or #f for a name the compositor must never receive. BRING? takes the
;; workspace to MONITOR, swapping when another one shows it.
(define* (hypr-workspace-commands monitor id special-name #:key bring?)
  (and (valid-name? monitor)
       (or (not special-name) (valid-name? special-name))
       (list (list (string-append "hl.dsp.focus({ monitor = " (quoted monitor) " })")
                   (string-append "focusmonitor " monitor))
             (if special-name
                 (list (string-append "hl.dsp.workspace.toggle_special(" (quoted special-name) ")")
                       (string-append "togglespecialworkspace " special-name))
                 (list (string-append "hl.dsp.focus({ workspace = \"" (number->string id) "\""
                                      (if bring? ", on_current_monitor = true" "") " })")
                       (string-append (if bring? "focusworkspaceoncurrentmonitor " "workspace ")
                                      (number->string id)))))))

(define (batch commands form)
  (string-append "[[BATCH]]"
                 (string-join (map (lambda (pair) (string-append "dispatch " (list-ref pair form)))
                                   commands)
                              ";")))

(define (accepted? reply)
  (and (string? reply)
       (string-contains reply "ok")
       (every (lambda (line) (member (string-trim-both line) '("" "ok")))
              (string-split reply #\newline))))

;; Runs COMMANDS (from hypr-workspace-commands) in Lua form, then legacy form.
;; Returns #t when the compositor accepted one.
(define (hypr-dispatch! commands)
  (and commands
       (or (accepted? (hypr-request (batch commands 0)))
           (accepted? (hypr-request (batch commands 1))))))
