;; Where each output's bar draws its workspace cards, for panels that grow out of them.
(define-module (burl places)
  #:use-module (ice-9 match)
  #:use-module (srfi srfi-1)
  #:export (shown-workspaces card-places places-write! places-read))

(define shown-workspaces 6)

;; ((NAME . MIDDLE-Y) ...) from a bar's drawn NODES; NAME-OF maps a workspace id to its name.
(define (card-places nodes name-of)
  (let* ((nodes (vector->list nodes))
         (bounds (lambda (node) (assq-ref node 'bounds)))
         (view (find (lambda (node) (equal? "workspace-view" (assq-ref node 'key))) nodes))
         (top (if view (vector-ref (bounds view) 1) 0)))
    (filter-map
     (lambda (node)
       (let* ((key (assq-ref node 'key))
              (id (and (string? key) (string-prefix? "ws:" key)
                       (string->number (substring key 3))))
              (name (and id (name-of id))))
         (and name
              (cons name (+ top (vector-ref (bounds node) 1) (/ (vector-ref (bounds node) 3) 2))))))
     nodes)))

(define (file monitor)
  (let ((runtime (getenv "XDG_RUNTIME_DIR")))
    (and runtime (not (string-null? runtime)) (not (string-index monitor #\/))
         (string-append runtime "/burl-cards-" monitor))))

(define (places-write! monitor places)
  (let ((path (file monitor)))
    (when path
      (false-if-exception
       (let ((draft (string-append path ".new")))
         (call-with-output-file draft (lambda (port) (write places port)))
         (rename-file draft path))))))

(define (places-read monitor)
  (match (and (string? monitor) (file monitor)
              (false-if-exception (call-with-input-file (file monitor) read)))
    ((((? string? names) . (? real? middles)) ...) (map cons names middles))
    (_ '())))
