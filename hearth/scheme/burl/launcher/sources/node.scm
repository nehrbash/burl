(define-module (burl launcher sources node)
  #:use-module (rnrs bytevectors)
  #:use-module (ice-9 textual-ports)
  #:use-module (srfi srfi-1)
  #:use-module (srfi srfi-9)
  #:use-module (srfi srfi-13)
  #:export (make-host host? host-env host-home host-settings host-config-root host-emacs?
            host-run host-request host-after host-cancel host-detach host-hypr
            make-item item? item-node item-target item-image
            make-result result? result-items result-edges result-status result-error
            unavailable
            field text-field list-field
            truncate-utf8 stable-hash node-id make-node percent-encode take-most
            url-host expand-home elisp-string read-text-file))

;; What a source may touch. Tests pass fakes.
(define-record-type <host>
  (%make-host env settings config-root run request after cancel detach hypr)
  host?
  (env host-env-procedure) (settings host-settings) (config-root host-config-root)
  (run host-run-procedure) (request host-request-procedure) (after host-after-procedure)
  (cancel host-cancel-procedure) (detach host-detach-procedure) (hypr host-hypr-procedure))

(define* (make-host #:key (env getenv) (settings '()) (config-root ".") run request after
                    (cancel (lambda (job) #f)) detach (hypr (lambda (query) #f)))
  (%make-host env settings config-root run request after cancel detach hypr))

(define (host-env host name)
  (let ((value ((host-env-procedure host) name)))
    (and value (not (string-null? value)) value)))

(define (host-home host) (or (host-env host "HOME") "/"))

(define (host-emacs? host) (equal? (host-env host "BURL_EMACS_INTEGRATION") "1"))

;; ON-EXIT receives (STATUS OUTPUT): an exit code, 'timeout, 'overflow or
;; 'spawn-failed, and the collected standard output. It is never called before
;; `host-run` returns.
(define* (host-run host argv on-exit #:key input (environment '()) (timeout-ms 5000)
                   (max-output 1048576) essential?)
  ((host-run-procedure host) argv on-exit #:input input #:environment environment
   #:timeout-ms timeout-ms #:max-output max-output #:essential? essential?))

;; ON-REPLY receives the reply alist, or #f when the service failed or timed out.
(define* (host-request host service message on-reply #:key (timeout-ms 5000) essential?)
  ((host-request-procedure host) service message on-reply #:timeout-ms timeout-ms
   #:essential? essential?))

(define (host-after host ms thunk) ((host-after-procedure host) ms thunk))
(define (host-cancel host job) ((host-cancel-procedure host) job))
(define (host-detach host argv) ((host-detach-procedure host) argv))
(define (host-hypr host query) ((host-hypr-procedure host) query))

(define-record-type <item>
  (make-item node target image)
  item?
  (node item-node) (target item-target) (image item-image))

(define-record-type <result>
  (%make-result items edges status error)
  result?
  (items result-items) (edges result-edges) (status result-status) (error result-error))

(define* (make-result items #:optional (edges '()) #:key (status "ready") error)
  (%make-result items edges status error))

(define (unavailable message)
  (%make-result '() '() "unavailable" message))

(define (field object key)
  (and (pair? object) (assoc-ref object key)))

(define (text-field object key)
  (let ((value (field object key)))
    (if (string? value) value "")))

(define (list-field object key)
  (let ((value (field object key)))
    (if (vector? value) (vector->list value) '())))

(define (take-most items count)
  (if (> (length items) count) (take items count) items))

(define (utf8-length string)
  (bytevector-length (string->utf8 string)))

(define (truncate-utf8 text limit)
  (if (<= (utf8-length text) limit)
      text
      (let loop ((end 0) (size 0))
        (let ((next (+ size (utf8-length (string (string-ref text end))))))
          (if (> next limit)
              (substring text 0 end)
              (loop (+ end 1) next))))))

;; FNV-1a, so a name stays the same across runs and Guile versions.
(define (stable-hash string)
  (let* ((bytes (string->utf8 string))
         (hash (let loop ((i 0) (hash #xcbf29ce484222325))
                 (if (= i (bytevector-length bytes))
                     hash
                     (loop (+ i 1)
                           (logand (* (logxor hash (bytevector-u8-ref bytes i)) #x100000001b3)
                                   #xffffffffffffffff))))))
    (string-pad (number->string hash 16) 16 #\0)))

(define (node-id raw)
  (if (<= (utf8-length raw) 256)
      raw
      (string-append (truncate-utf8 raw 200) "#" (stable-hash raw))))

(define* (make-node id kind label #:key (score-text '()) glyph (data '()))
  `(("id" . ,id)
    ("kind" . ,kind)
    ("label" . ,(truncate-utf8 label 512))
    ("score_text" . ,(list->vector
                      (map (lambda (value) (truncate-utf8 value 512))
                           (filter (lambda (value)
                                     (and (string? value) (not (string-null? value))))
                                   score-text))))
    ("image" . null)
    ("hires" . null)
    ("glyph" . ,(or glyph 'null))
    ("data" . ,data)))

(define (percent-encode value)
  (string-concatenate
   (map (lambda (byte)
          (let ((char (integer->char byte)))
            (if (or (char<=? #\a char #\z) (char<=? #\A char #\Z) (char<=? #\0 char #\9)
                    (memv char '(#\- #\_ #\. #\! #\~ #\* #\' #\( #\))))
                (string char)
                (string-append "%" (string-pad (string-upcase (number->string byte 16)) 2 #\0)))))
        (bytevector->u8-list (string->utf8 value)))))

(define (url-host url)
  (let ((scheme (string-contains url "://")))
    (if (not scheme)
        ""
        (let* ((rest (substring url (+ scheme 3)))
               (end (or (string-index rest (lambda (char) (and (memv char '(#\/ #\? #\#)) #t)))
                        (string-length rest)))
               (authority (substring rest 0 end))
               (at (string-rindex authority #\@))
               (host (if at (substring authority (+ at 1)) authority))
               (colon (string-rindex host #\:)))
          (string-downcase
           (if (and colon (not (string-index host #\] colon))) (substring host 0 colon) host))))))

(define (expand-home path home)
  (cond ((string=? path "~") home)
        ((string-prefix? "~/" path) (string-append home (substring path 1)))
        (else path)))

(define (elisp-string value)
  (string-append
   "\""
   (string-concatenate
    (map (lambda (char)
           (case char
             ((#\\) "\\\\")
             ((#\") "\\\"")
             ((#\nul) "")
             (else (string char))))
         (string->list value)))
   "\""))

;; The file as UTF-8 text, or #f when missing, not regular or over LIMIT bytes.
(define (read-text-file path limit)
  (false-if-exception
   (let ((info (stat path)))
     (and (eq? (stat:type info) 'regular)
          (<= (stat:size info) limit)
          (call-with-input-file path
            (lambda (port)
              (set-port-conversion-strategy! port 'substitute)
              (let ((text (get-string-all port)))
                (if (eof-object? text) "" text)))
            #:encoding "UTF-8")))))
