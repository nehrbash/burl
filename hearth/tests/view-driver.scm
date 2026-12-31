;; Drives anything drawn as a view by what it shows, since its node keys are not names.
(define-module (view-driver)
  #:use-module (srfi srfi-1)
  #:export (check shows? tip-of key-of picture-of))

(define (check value message) (unless value (error message)))

(define (as-list nodes) (if (vector? nodes) (vector->list nodes) nodes))
(define (of node name) (assq-ref node name))

(define (shows? nodes text)
  (any (lambda (node) (equal? text (of node 'text))) (as-list nodes)))

(define (tip-of node) (and=> (of node 'tooltip) (lambda (tip) (assq-ref tip 'text))))

(define* (key-of nodes label #:optional (nth 0))
  "The key of the enabled control that shows LABEL, or has it as its tip; #f if there is none.
NTH picks one of several."
  (let* ((nodes (as-list nodes))
         (control (lambda (node)
                    (let loop ((node node))
                      (cond ((not node) #f)
                            ((eq? #t (of node 'input)) (of node 'key))
                            (else (loop (find (lambda (other) (equal? (of node 'parent) (of other 'key))) nodes)))))))
         (keys (delete-duplicates
                (filter-map (lambda (node)
                              (and (or (equal? label (of node 'text)) (equal? label (tip-of node))) (control node)))
                            nodes))))
    (and (< nth (length keys)) (list-ref keys nth))))

(define (picture-of nodes)
  "All the text NODES show, in order."
  (filter-map (lambda (node) (of node 'text)) (as-list nodes)))
