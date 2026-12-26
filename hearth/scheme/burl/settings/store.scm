(define-module (burl settings store)
  #:use-module (json)
  #:use-module (ice-9 textual-ports)
  #:use-module (srfi srfi-1)
  #:use-module (srfi srfi-9)
  #:export (settings-path make-store store? store-path store-document store-error
            store-ref store-set! store-refresh! store-unreadable?
            json-ref json-set read-json-document write-file-atomically
            start-program poll-program make-directories clear-video-wallpaper!))

;; The user settings file the QML shell reads and writes.  Objects are alists
;; with string keys, arrays are vectors and JSON null is the symbol `null`.

(define max-document-bytes (* 4 1024 1024))

(define (settings-path)
  (let ((config (getenv "XDG_CONFIG_HOME")))
    (string-append (if (and config (not (string-null? config)))
                       config
                       (string-append (or (getenv "HOME") "") "/.config"))
                   "/burl/shell.json")))

;; Some guile-json versions build objects back to front; writing such an alist
;; would reverse the user's key order on every save.
(define reversed-objects?
  (equal? (map car (json-string->scm "{\"a\":1,\"b\":2}")) '("b" "a")))

(define (restore-order value)
  (cond ((vector? value) (list->vector (map restore-order (vector->list value))))
        ((pair? value)
         (let ((entries (map (lambda (entry) (cons (car entry) (restore-order (cdr entry))))
                             value)))
           (if reversed-objects? (reverse entries) entries)))
        (else value)))

(define (encodable value)
  (cond ((vector? value) (list->vector (map encodable (vector->list value))))
        ((pair? value)
         (map (lambda (entry) (cons (car entry) (encodable (cdr entry)))) value))
        ((and (number? value) (not (exact-integer? value))) (exact->inexact value))
        (else value)))

(define (object? value) (and (list? value) (every pair? value)))

;; The empty object for a missing file; raises on anything that is not one
;; object, so an unreadable document is never overwritten.
(define (read-json-document path)
  (if (file-exists? path)
      (begin
        (when (> (stat:size (stat path)) max-document-bytes)
          (error "Settings file is too large"))
        (let ((document
               (call-with-input-file path
                 (lambda (port)
                   (let ((value (json->scm port)))
                     (let trailing ()
                       (let ((char (read-char port)))
                         (cond ((eof-object? char) value)
                               ((char-whitespace? char) (trailing))
                               (else (error "Trailing data in settings file")))))))
                 #:encoding "UTF-8")))
          (unless (object? document) (error "Settings file is not a JSON object"))
          (restore-order document)))
      '()))

(define (make-directories directory)
  (unless (file-exists? directory)
    (make-directories (dirname directory))
    (catch 'system-error
      (lambda () (mkdir directory #o700))
      (lambda arguments
        (unless (= EEXIST (system-error-errno arguments)) (apply throw arguments))))))

(define temporary-serial 0)

;; A symlinked settings file is written through to its target.
(define (write-file-atomically path text)
  (let* ((target (if (file-exists? path) (canonicalize-path path) path))
         (directory (dirname target)))
    (when (string-prefix? "/gnu/store/" target)
      (error "Settings file is read-only"))
    (make-directories directory)
    (set! temporary-serial (+ temporary-serial 1))
    (let ((temporary (format #f "~a/.~a.~a.~a" directory (basename target)
                             (getpid) temporary-serial))
          (mode (if (file-exists? target) (stat:perms (stat target)) #o600))
          (renamed? #f))
      (dynamic-wind
        (lambda () #t)
        (lambda ()
          (let ((port (open temporary (logior O_WRONLY O_CREAT O_EXCL) #o600)))
            (set-port-encoding! port "UTF-8")
            (put-string port text)
            (force-output port)
            (fsync port)
            (close-port port))
          (chmod temporary mode)
          (rename-file temporary target)
          (set! renamed? #t))
        (lambda ()
          (unless renamed? (false-if-exception (delete-file temporary))))))))

;; PATH is a list of keys.  DEFAULT stands for a missing or null value.
(define (json-ref document path default)
  (cond ((null? path) (if (eq? document 'null) default document))
        ((and (pair? document) (assoc (car path) document))
         => (lambda (entry) (json-ref (cdr entry) (cdr path) default)))
        (else default)))

;; Existing keys keep their place and every other key is kept.
(define (json-set document path value)
  (if (null? path)
      value
      (begin
        (unless (object? document)
          (error "Settings key holds something other than an object" (car path)))
        (let* ((key (car path))
               (entry (assoc key document))
               (child (if (and entry (not (eq? (cdr entry) 'null))) (cdr entry) '()))
               (updated (cons key (json-set child (cdr path) value))))
          (if entry
              (map (lambda (other) (if (eq? other entry) updated other)) document)
              (append document (list updated)))))))

(define-record-type <store>
  (%make-store path defaults document stamp read-error write-error)
  store?
  (path store-path)
  (defaults store-defaults)
  (document store-document set-document!)
  (stamp stamp set-stamp!)
  (read-error read-error set-read-error!)
  (write-error write-error set-write-error!))

;; The file could not be read, so the document may not be what the user wrote.
(define (store-unreadable? store) (and (read-error store) #t))

(define (store-error store) (or (read-error store) (write-error store)))

(define (file-stamp path)
  (let ((info (false-if-exception (stat path))))
    (and info (list (stat:mtime info) (stat:mtimensec info) (stat:size info) (stat:ino info)))))

(define (error-text key arguments)
  (cond ((eq? key 'json-invalid) "Settings file is not valid JSON")
        ((eq? key 'system-error) "Settings file could not be accessed")
        ((and (pair? arguments) (pair? (cdr arguments)) (string? (cadr arguments)))
         (cadr arguments))
        (else "Settings file could not be processed")))

;; #t when the document or the error changed.
(define (store-refresh! store)
  (let ((now (file-stamp (store-path store))))
    (and (not (equal? now (stamp store)))
         (begin
           (set-stamp! store now)
           (catch #t
             (lambda ()
               (let ((document (read-json-document (store-path store))))
                 (set-document! store document)
                 (set-read-error! store #f)
                 (set-write-error! store #f)))
             (lambda (key . arguments)
               (set-read-error! store (error-text key arguments))))
           #t))))

;; The desktop defaults the QML shell loads underneath shell.json.
(define (defaults-path settings)
  (let ((named (getenv "BURL_DEFAULTS_FILE")))
    (if (and named (not (string-null? named)))
        named
        (string-append (dirname settings) "/defaults.json"))))

(define (read-defaults path)
  (catch #t
    (lambda () (read-json-document path))
    (lambda (key . arguments)
      (format (current-error-port) "desktop defaults ignored: ~a\n" (error-text key arguments))
      '())))

(define* (make-store #:optional (path (settings-path)) (defaults (defaults-path path)))
  (let ((store (%make-store path (read-defaults defaults) '() 'unread #f #f)))
    (store-refresh! store)
    store))

(define missing (list 'missing))

(define (store-ref store path default)
  (let ((value (json-ref (store-document store) path missing)))
    (if (eq? value missing)
        (json-ref (store-defaults store) path default)
        value)))

;; Reads the file again first, so a change the QML shell made since the last
;; refresh survives.
(define (store-set! store path value)
  (catch #t
    (lambda ()
      (let ((document (json-set (read-json-document (store-path store)) path value)))
        (write-file-atomically
         (store-path store)
         (string-append (scm->json-string (encodable document) #:pretty #t) "\n"))
        (set-document! store document)
        (set-stamp! store (file-stamp (store-path store)))
        (set-read-error! store #f)
        (set-write-error! store #f)
        #t))
    (lambda (key . arguments)
      (set-write-error! store (error-text key arguments))
      #f)))

;;; Background programs

;; A still picked while a video plays replaces it; the video would cover it.
(define* (clear-video-wallpaper! #:optional (store (make-store)))
  (let ((path (store-ref store '("background" "video" "path") "")))
    (when (and (string? path) (not (string-null? path)))
      (store-set! store '("background" "video" "path") "")
      (store-set! store '("background" "video" "previousStill") ""))))

(define output-limit (* 2 1024 1024))

(define-record-type <program>
  (make-program pid output errors deadline result)
  program?
  (pid program-pid)
  (output program-output)
  (errors program-errors)
  (deadline program-deadline)
  (result program-result set-result!))

(define (now-ms)
  (quotient (* 1000 (get-internal-real-time)) internal-time-units-per-second))

;; Output goes to temporary files, so a child never blocks on a full pipe.
(define* (start-program argv #:key (timeout-ms 10000))
  (let ((output (tmpfile))
        (errors (tmpfile))
        (input (open-input-file "/dev/null")))
    (dynamic-wind
      (lambda () #t)
      (lambda ()
        (catch #t
          (lambda ()
            (make-program (spawn (car argv) argv #:input input #:output output #:error errors)
                          output errors (+ (now-ms) timeout-ms) #f))
          (lambda (key . arguments)
            (close-port output)
            (close-port errors)
            (apply throw key arguments))))
      (lambda () (close-port input)))))

(define (slurp port)
  (seek port 0 SEEK_SET)
  (set-port-encoding! port "UTF-8")
  (set-port-conversion-strategy! port 'substitute)
  (let ((text (get-string-n port output-limit)))
    (close-port port)
    (if (eof-object? text) "" text)))

;; #f while PROGRAM runs, then (OK? OUTPUT ERRORS).
(define (poll-program program)
  (or (program-result program)
      (let* ((waited (waitpid (program-pid program) WNOHANG))
             (status
              (cond ((not (zero? (car waited))) (cdr waited))
                    ((> (now-ms) (program-deadline program))
                     (kill (program-pid program) SIGKILL)
                     (cdr (waitpid (program-pid program))))
                    (else #f))))
        (and status
             (let ((result (list (eqv? 0 (status:exit-val status))
                                 (slurp (program-output program))
                                 (slurp (program-errors program)))))
               (set-result! program result)
               result)))))
