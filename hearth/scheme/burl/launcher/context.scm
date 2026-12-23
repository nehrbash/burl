;; The query context a launcher leaves for the next open, per output, in the
;; private runtime directory.
(define-module (burl launcher context)
  #:use-module (json)
  #:use-module (ice-9 textual-ports)
  #:use-module (srfi srfi-1)
  #:export (context-path context-read context-write!))

(define max-bytes (* 16 1024))
(define max-outputs 8)
(define max-field 1024)

(define (context-path)
  (let ((runtime (getenv "XDG_RUNTIME_DIR")))
    (and runtime (string-append runtime "/hearth/launcher-context.json"))))

(define (read-document path)
  (or (false-if-exception
       (and (<= (stat:size (stat path)) max-bytes)
            (let ((document (call-with-input-file path json->scm #:encoding "UTF-8")))
              (and (list? document) (every pair? document) document))))
      '()))

(define (short? value) (and (string? value) (<= (string-length value) max-field)))

(define (valid? entry)
  (let ((get (lambda (key) (assoc-ref entry key)))
        (optional? (lambda (value) (or (not value) (eq? value 'null) (short? value)))))
    (and (list? entry) (every pair? entry)
         (short? (get "query"))
         (exact-integer? (get "cursor"))
         (<= 0 (get "cursor") (string-length (get "query")))
         (every (lambda (key) (optional? (get key)))
                '("selection" "playlist" "playlist_label" "return_query" "return_selection"
                  "pivot" "kill")))))

;; The saved entry for OUTPUT as an alist of string keys without nulls, or '().
(define (context-read path output)
  (let ((entry (and path (assoc-ref (read-document path) output))))
    (if (and entry (valid? entry))
        (remove (lambda (field) (eq? (cdr field) 'null)) entry)
        '())))

(define (clip value)
  (cond ((and (string? value) (> (string-length value) max-field))
         (substring value 0 max-field))
        (value value)
        (else 'null)))

(define (ensure-directory directory)
  (unless (file-exists? directory) (mkdir directory #o700)))

(define (context-write! path output entry)
  (and path
       (false-if-exception
        (let* ((entry (map (lambda (field) (cons (car field) (clip (cdr field)))) entry))
               (query (assoc-ref entry "query"))
               (cursor (assoc-ref entry "cursor"))
               (entry (if (and (string? query) (exact-integer? cursor))
                          (assoc-set! entry "cursor" (min cursor (string-length query)))
                          entry))
               (others (filter (lambda (other) (not (equal? (car other) output)))
                               (read-document path)))
               (document (cons (cons output entry)
                               (take others (min (- max-outputs 1) (length others)))))
               (encoded (scm->json-string document #:unicode #t))
               (text (if (<= (* 4 (string-length encoded)) max-bytes)
                         encoded
                         (scm->json-string (list (cons output entry)) #:unicode #t)))
               (temporary (format #f "~a.~a" path (getpid))))
          (ensure-directory (dirname path))
          (call-with-port (open temporary (logior O_WRONLY O_CREAT O_TRUNC) #o600)
            (lambda (port)
              (set-port-encoding! port "UTF-8")
              (put-string port text)))
          (rename-file temporary path)
          #t))))
