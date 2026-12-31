(use-modules (burl tokens)) (install-tokens!)
(use-modules (burl panels settings) (burl settings kit) (burl settings store)
             ((view-driver) #:select (key-of shows?))
             (json) (ice-9 textual-ports) (rnrs bytevectors) (srfi srfi-1))
(define (check value message) (unless value (error message)))

(unsetenv "BURL_DEFAULTS_FILE")
(define home (mkdtemp (string-copy "/tmp/burl-settings-XXXXXX")))
(define file (string-append home "/shell.json"))
(call-with-output-file file (lambda (p) (put-string p "{}")))

(define (fake-start argv . _) argv)
(define (fake-poll argv) (list #t "" ""))
(define (env name)
  (and (equal? name "LANG") "en_US.UTF-8"))

(define context
  (make-context (make-store file) #:start fake-start #:poll fake-poll #:home home #:env env))
(define sent '())
(define (send! worker request) (set! sent (append sent (list (cons worker request)))))

(define ui (make-settings-ui #:context context))
(settings-worker-specs ui)
(settings-start! ui send!)

(define (nodes) (vector->list (settings-nodes ui)))
(define (node key) (find (lambda (n) (equal? (assq-ref n 'key) key)) (nodes)))
(define (text key) (let ((n (node key))) (and n (assq-ref n 'text))))
(define (press key) (settings-activate! ui key send!))
(define (type! value) (settings-input! ui `((event . "text") (text . ,value)) send!))
(define (key! name) (settings-input! ui `((event . "keypress") (name . ,name)) send!))
(define (on-page label) (key-of (nodes) label))
(define (shown label) (shows? (nodes) label))
(define (click label) (press (on-page label)))

;; The tree is well formed in every view: unique keys, parents that exist and
;; flow lists that match the laid out children.
(define (check-tree view)
  (let* ((all (nodes))
         (keys (map (lambda (n) (assq-ref n 'key)) all)))
    (check (= (length keys) (length (delete-duplicates keys)))
           (string-append view ": duplicate keys"))
    (for-each
     (lambda (n)
       (let ((parent (assq-ref n 'parent)))
         (check (or (not parent) (member parent keys))
                (string-append view ": orphan " (assq-ref n 'key))))
       (let ((layout (assq-ref n 'layout)))
         (when layout
           (check (= (length layout) (length (delete-duplicates (map car layout))))
                  (string-append view ": repeated layout field " (assq-ref n 'key)))))
       (let ((children (assq-ref n 'children)))
         (when children
           (check (equal? (vector->list children)
                          (filter-map
                           (lambda (c)
                             (and (equal? (assq-ref c 'parent) (assq-ref n 'key))
                                  (assq-ref c 'layout)
                                  (not (equal? (assq-ref (assq-ref c 'layout) 'position)
                                               "absolute"))
                                  (assq-ref c 'key)))
                           all))
                  (string-append view ": flow children of " (assq-ref n 'key))))))
     all)
    (check (< (bytevector-length (string->utf8 (scm->json-string (settings-nodes ui))))
              (- 1048576 1024))
           (string-append view ": scene too large"))))

(check (equal? (settings-current ui) "appearance") "opens on wallpaper and style")
(check-tree "appearance")

;; Search narrows the navigation; Return opens the first match.
(click "Search settings")
(type! "launch")
(check (equal? (settings-results ui) '("panels" "apps")) "search matches descriptions")
(check (not (shown "About")) "others hidden")
(key! "Escape")
(check (string-null? (settings-query ui)) "Escape clears search")
(check (not (settings-closed? ui)) "and keeps the window")
(click "Search settings")
(type! "about")
(key! "Escape")
(define box (on-page "Search settings"))
(settings-input! ui `((event . "scroll") (steps_y . 1) (key . ,box)) send!)
(type! "zz")
(check (string-null? (settings-query ui)) "the wheel over the box takes no typing")
(settings-input! ui `((event . "text") (text . "about") (key . ,box)) send!)
(check (equal? (settings-query ui) "about") "typing into the focused box loses nothing")
(key! "Return")
(check (equal? (settings-current ui) "about") "Return opens match")
(click "Clear search")
(check-tree "about")

;; Escape leaves a sub page before it closes anything.
(click "Panels")
(check-tree "panels")
(click "Taskbar")
(key! "Escape")
(check (not (on-page "Back")) "Escape goes back")

;; Services and language.
(click "Services")
(check-tree "services")

(click "Language")
(check-tree "language")

;; A change made elsewhere shows up without reopening.
(click "Panels")
(call-with-output-file file (lambda (p) (put-string p "{\"sidebar\": {\"enabled\": false}}")))
(check (settings-tick! ui 20000) "outside change redraws")

(call-with-output-file file (lambda (p) (put-string p "{}")))
(settings-tick! ui 40000)

;; A refused write is reported on the page it was made from.
(click "Services")
(call-with-output-file file (lambda (p) (put-string p "{broken")))
(check (press (on-page "Smart colour scheme")) "a failed save redraws")
(check (shown "Settings file is not valid JSON")
       "the store error is drawn")
(call-with-output-file file (lambda (p) (put-string p "{}")))
(settings-tick! ui 60000)
(check (not (shown "Settings file is not valid JSON")) "the error goes when the file is good")

;; Escape belongs to an open menu or confirmation first.
(define gpu (on-page "GPU"))
(press gpu)
(check (shown "NVIDIA") "the options open")
(panel-input! ui `((event . "keypress") (name . "Escape") (key . ,gpu)) "desktop" 0 0 0 send!)
(check (not (shown "NVIDIA")) "Escape closes the menu")
(check (not (settings-closed? ui)) "and keeps the window")
(click "Guix")
(press (on-page "Collect"))
(check (shown "Collect garbage now?") "confirmation open")
(key! "Escape")
(check (not (shown "Collect garbage now?")) "Escape cancels it")
(check (not (settings-closed? ui)) "and keeps the window")

(check (panel-input-stale? ui '((event . "release") (key . "a-page-slider")))
       "slider release survives a redraw")
(check (not (panel-input-stale? ui `((event . "release") (key . ,(on-page "Close")))))
       "other releases do not")

(click "Close")
(check (settings-closed? ui) "close button")
(system* "rm" "-rf" home)
(display "Settings shell tests passed\n")
