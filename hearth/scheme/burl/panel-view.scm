(define-module (burl panel-view)
  #:use-module (burl motion)
  #:use-module (burl tokens)
  #:use-module ((hearth panel-view) #:select (make-panel-view panel-view-event! panel-view-stale? panel-view-action
                                              panel-view-actions (panel-view-nodes! . draw!)))
  #:use-module ((hearth view-host) #:select (current-tones))
  #:re-export (make-panel-view panel-view-event! panel-view-stale? panel-view-action panel-view-actions)
  #:export (panel-view-nodes! page-view-nodes! capture-escape))

(define (capture-escape nodes)
  "NODES, whose controls get Escape before it closes the surface: a page may use it to go back."
  (map (lambda (node)
         (if (and (eq? #t (assq-ref node 'input)) (not (assq 'capture_keys node)))
             (acons 'capture_keys #("Escape") node)
             node))
       nodes))

(define* (panel-view-nodes! panel key view #:key (focus? #t) art?)
  "As in (hearth panel-view), standing still when the desktop's motion is paused. With ART? it lies
on painted art, which stays dark under a light scheme."
  (parameterize ((current-tones (if art? art-color (current-tones))))
    (draw! panel key view #:focus? focus? #:context art?
           #:still? (or (not (ambience? 'grow)) (motion-paused?)))))

(define* (page-view-nodes! panel key view #:key art?)
  "The nodes of a settings page, as `page-nodes' returns them; the window has the keyboard."
  (vector->list (panel-view-nodes! panel key view #:focus? #f #:art? art?)))
