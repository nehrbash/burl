(define-module (burl launcher sources clipboard)
  #:use-module (burl launcher sources node)
  #:use-module (srfi srfi-1)
  #:export (clipboard-results collect-clipboard))

(define max-entries 200)

;; Binary entries have no text to show as a label.
(define (clipboard-results entries)
  (make-result
   (map (lambda (entry)
          (let ((id (text-field entry "id")))
            (make-item (make-node (node-id (string-append "clip:" id)) "clip"
                                  (text-field entry "preview"))
                       `(("kind" . "clip") ("id" . ,id))
                       #f)))
        (take-most (filter (lambda (entry)
                             (and (not (string=? "" (text-field entry "id")))
                                  (not (eq? #t (field entry "binary")))))
                           entries)
                   max-entries))))

(define (collect-clipboard host done)
  (host-request
   host 'utilities '(("action" . "clipboard-list"))
   (lambda (reply)
     (done "clip"
           (if (and reply (equal? (field reply "status") "applied"))
               (clipboard-results (list-field reply "entries"))
               (unavailable "Clipboard history unavailable"))))
   #:timeout-ms 8000))
