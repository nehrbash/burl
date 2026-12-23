(define-module (burl launcher sources mail)
  #:use-module (burl launcher sources node)
  #:use-module (json)
  #:use-module (srfi srfi-1)
  #:use-module (srfi srfi-13)
  #:export (mail-command mail-results parse-mail collect-mail))

(define mail-command
  '("mu" "find" "flag:unread OR flag:flagged" "--format=json" "--sortfield=date"
    "--reverse" "--maxnum" "60"))

(define (first-contact value)
  (let* ((contacts (if (vector? value) (vector->list value) '()))
         (contact (if (pair? contacts) (car contacts) '()))
         (email (text-field contact ":email"))
         (name (text-field contact ":name")))
    ;; mu stores a missing name as the bracketed address.
    (cons (if (or (string-null? name) (string=? name (string-append "<" email ">")))
              email
              name)
          email)))

;; The messages of `mu find --format=json`, hanging off the first of their
;; sender.
(define (mail-results messages)
  (let loop ((rest messages) (hubs '()) (items '()) (edges '()))
    (if (null? rest)
        (make-result (reverse items) (reverse edges))
        (let* ((message (car rest))
               (id (text-field message ":message-id")))
          (if (string-null? id)
              (loop (cdr rest) hubs items edges)
              (let* ((from (first-contact (field message ":from")))
                     (subject (text-field message ":subject"))
                     (key (node-id (string-append "mail:" id)))
                     (hub (and (not (string-null? (cdr from))) (assoc-ref hubs (cdr from))))
                     (item (make-item
                            (make-node key "mail"
                                       (if (string-null? subject) "(no subject)" subject)
                                       #:data `(("details" . ,(vector (car from) (cdr from)))))
                            `(("kind" . "mail") ("id" . ,id) ("email" . ,(cdr from)))
                            #f)))
                (loop (cdr rest)
                      (if (or hub (string-null? (cdr from))) hubs (acons (cdr from) key hubs))
                      (cons item items)
                      (if (and hub (not (equal? hub key))) (cons (cons key hub) edges) edges))))))))

(define (parse-mail output)
  (if (string-null? (string-trim-both output))
      '()
      (let ((messages (false-if-exception (json-string->scm output))))
        (and (vector? messages) (vector->list messages)))))

;; mu exits 2 when nothing matches.
(define (collect-mail host done)
  (host-run host mail-command
            (lambda (status output)
              (let ((messages (and (memv status '(0 2)) (parse-mail output))))
                (done "mail"
                      (if messages
                          (mail-results (take-most messages 60))
                          (unavailable "The mail index is unavailable")))))
            #:timeout-ms 8000 #:max-output (* 2 1048576)))
