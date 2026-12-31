(use-modules (settings-driver))

(define page (load-page 'syncthing))
(define model (make-page page))
(define (program) (assq-ref (car ((page 'page-worker-specs) model)) 'program))
(define (arguments) (assq-ref (car ((page 'page-worker-specs) model)) 'arguments))
(define (url) (stored "services" "syncthingUrl"))
(define (input! . fields) (event! page model "Local API address" fields))

(check (not (equal? (program) "env")) "defaults need no environment")
(input! '(event . "press"))
(input! '(event . "text") '(text . "1"))
(check (equal? 'unset (url)) "typing alone saves nothing")
((page 'page-hide!) model send!)
(check (equal? (url) "http://127.0.0.1:83841") "leaving the page saves the field")
(check (equal? (program) "env") "the worker is given the address")
(check (equal? (vector-ref (arguments) 0) "HEARTH_SYNCTHING_URL=http://127.0.0.1:83841")
       "through its environment")

(input! '(event . "text") '(text . "2"))
(input! '(event . "keypress") '(name . "Escape"))
(check (shown? page model "http://127.0.0.1:83841") "Escape drops what was typed")

(press! page model "Show Syncthing in the bar")
(check (eq? #t (stored "services" "syncthingEnabled")) "the bar entry is switched on")

;; The panel's controls are embedded, so their keys carry the page's prefix.
((page 'page-message!) model "syncthing"
 '((type . "status") (available . #t) (busy . #f) (folders . #())
   (devices . #(((id . "D1") (name . "laptop") (paused . #f) (connected . #t)))))
 send!)
((page 'page-activate!) model "syncthing-embed/syncthing-tab-devices" send!)
(check (shown? page model "laptop") "the panel's controls work in the page")

(display "Syncthing page tests passed\n")
