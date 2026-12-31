(define-module (burl list-motion)
  #:use-module (burl panel-kit)
  #:use-module ((text-layout) #:select (layout-native-provider))
  #:use-module (hearth ui)
  #:use-module (srfi srfi-1)
  #:export (faded text-lines))

;; For scenes built of nodes.  The renderer animates colour and offset only, so a card fades by
;; its nodes' alpha.

(define (with node key value)
  (acons key value (alist-delete key node)))

(define (clear color)
  (vector (vector-ref color 0) (vector-ref color 1) (vector-ref color 2) 0.0))

;; NODES faded out when AWAY?; their colours take MS to change either way.
(define (faded nodes away? ms)
  (map (lambda (node)
         (if (equal? (assq-ref node 'kind) "group")
             node
             (let* ((color (or (assq-ref node 'color) #(1.0 1.0 1.0 1.0)))
                    (node (with node 'transitions
                                (with (or (assq-ref node 'transitions) '()) 'color ms)))
                    (border (assq-ref node 'border)))
               (cond ((not away?) node)
                     ;; A border switches without a transition.
                     (border (with (with node 'color (clear color))
                                   'border (with border 'color (clear (assq-ref border 'color)))))
                     (else (with node 'color (clear color)))))))
       nodes))

;;; Heights

;; (TEXT WIDTH SIZE) items -> a line count for each.
(define (native-lines items)
  (map (lambda (result) (vector-length (ui-field result "lines")))
       ((layout-native-provider (string-append (panel-bin-directory) "/hearth")) items)))

(define (guessed-lines items)
  (map (lambda (item)
         (apply (lambda (text width size)
                  (fold (lambda (line total)
                          (+ total (max 1 (inexact->exact
                                           (ceiling (/ (* 0.55 size (string-length line)) width))))))
                        0 (string-split text #\newline)))
                item))
       items))

(define counts (make-hash-table))

;; How many lines TEXT takes at SIZE when wrapped to WIDTH.
(define (text-lines text width size)
  (let ((item (list text width size)))
    (or (hash-ref counts item)
        (let ((count (car (or (false-if-exception (native-lines (list item)))
                              (guessed-lines (list item))))))
          (when (>= (hash-count (const #t) counts) 512)
            (hash-clear! counts))
          (hash-set! counts item count)
          count))))
