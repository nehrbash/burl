(define-module (burl launcher sources emoji)
  #:use-module (burl launcher sources node)
  #:use-module (srfi srfi-1)
  #:export (emoji-results collect-emoji))

(define max-matches 40)
(define max-queries 16)

(define (emoji-results entries)
  (make-result
   (map (lambda (entry)
          (let ((glyph (text-field entry "glyph")))
            (make-item (make-node (node-id (string-append "emoji:" glyph)) "emoji"
                                  (text-field entry "keywords")
                                  #:glyph glyph)
                       `(("kind" . "emoji") ("glyph" . ,glyph))
                       #f)))
        (take-most (delete-duplicates
                    (filter (lambda (entry) (not (string=? "" (text-field entry "glyph"))))
                            entries)
                    (lambda (a b) (equal? (field a "glyph") (field b "glyph"))))
                   max-matches))))

(define (collect-emoji host queries done)
  (let ((queries (take-most (filter string? queries) max-queries)))
    (host-request
     host 'utilities `(("action" . "emoji-search")
                       ("queries" . ,(list->vector (if (null? queries) '("") queries))))
     (lambda (reply)
       (done "emoji"
             (if (and reply (equal? (field reply "status") "applied"))
                 (emoji-results (list-field reply "entries"))
                 (unavailable "Emoji search unavailable")))))))
