(define-module (burl panel-view)
  #:use-module ((burl ornament) #:select (brass-border))
  #:use-module (hearth view-host)
  #:use-module (srfi srfi-9)
  #:export (make-panel-view panel-view-nodes! panel-view-action panel-view-actions))

;; A panel whose content is one view: what the view keeps between renders, and the actions of
;; what is on screen.
(define-record-type <panel-view>
  (%make-panel-view store painter actions)
  panel-view?
  (store panel-view-store)
  (painter panel-view-painter)
  (actions panel-view-actions set-panel-view-actions!)) ; (NODE-KEY . ACTION)

(define (make-panel-view) (%make-panel-view (make-view-store) (make-painter) '()))

(define (finish node)
  (map (lambda (entry)
         (if (eq? 'tooltip (car entry)) (cons* 'tooltip (brass-border 0.45) (cdr entry)) entry))
       node))

(define (panel-view-nodes! panel key view)
  "The nodes of VIEW for the `panel-nodes' hook. KEY names the root."
  (let ((drawn (render-view view #:key key #:store (panel-view-store panel)
                            #:painter (panel-view-painter panel) #:finish finish)))
    (set-panel-view-actions! panel (rendering-actions drawn))
    (list->vector
      ;; Takes the keyboard when the panel opens, so that no control starts out focused.
      (cons `((key . ,(string-append key "-focus")) (parent . ,key) (kind . "rect")
              (bounds . #(0 0 1 1)) (color . #(0 0 0 0)) (input . #t) (autofocus . #t))
            (rendering-nodes drawn)))))

(define (panel-view-action panel node-key)
  "The action of the node with NODE-KEY, or #f."
  (assoc-ref (panel-view-actions panel) node-key))
