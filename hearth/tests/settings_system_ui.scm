(use-modules (burl tokens)) (install-tokens!)
(use-modules (burl settings kit) (burl settings store)
             (burl panels audio) (burl panels bluetooth)
             (hearth ui) (json)
             (ice-9 textual-ports) (srfi srfi-1) (srfi srfi-13))

(define (check value message) (unless value (error message)))

(define home (mkdtemp "/tmp/burl-settings-XXXXXX"))

(define (put! path text)
  (make-directories (dirname path))
  (call-with-output-file path (lambda (port) (put-string port text))))

(define (contents path) (call-with-input-file path get-string-all))

;;; Fake programs: ANSWER maps an argument list to (OK? OUTPUT).

(define ran '())
(define answer (lambda (argv) '(#t "")))
(define (start argv . _) (set! ran (cons argv ran)) argv)
(define (poll handle) (append (answer handle) '("")))
(define (ran? . argv) (and (member argv ran) #t))

(unsetenv "BURL_DEFAULTS_FILE")
(define settings (string-append home "/shell.json"))
(define environment '())
(define context
  (make-context (make-store settings) #:start start #:poll poll #:home home
                #:env (lambda (name) (assoc-ref environment name))))

(define (load-page name)
  (let ((module (resolve-interface (list 'burl 'settings name))))
    (lambda (symbol) (module-ref module symbol))))

(define (settle page model)
  (let loop ((left 64))
    (when (and (> left 0) ((page 'page-tick!) model 0)) (loop (- left 1)))))

(define (find-node nodes key)
  (find (lambda (node) (equal? (assq-ref node 'key) key)) nodes))

(define (text-of nodes key)
  (let ((node (find-node nodes key))) (and node (assq-ref node 'text))))

(define (check-tree id nodes)
  (let* ((keys (map (lambda (node) (assq-ref node 'key)) nodes))
         (parents (map cons keys (map (lambda (node) (assq-ref node 'parent)) nodes))))
    (check (= (length keys) (length (delete-duplicates keys)))
           (string-append id ": duplicate keys"))
    (check (= 1 (count (lambda (node) (not (assq-ref node 'parent))) nodes))
           (string-append id ": expected one root"))
    (check (not (assq-ref (car nodes) 'parent)) (string-append id ": root is not first"))
    (for-each
     (lambda (node)
       (check (string-prefix? id (assq-ref node 'key)) (string-append id ": key prefix"))
       (let ((parent (assq-ref node 'parent)) (children (assq-ref node 'children)))
         (when parent (check (member parent keys) (string-append id ": missing parent " parent)))
         (when children
           (for-each (lambda (child)
                       (check (equal? (assoc-ref parents child) (assq-ref node 'key))
                              (string-append id ": not a child: " child)))
                     (vector->list children)))))
     nodes)))

;;; Every page builds a well formed tree before any data arrives.

(for-each
 (lambda (name)
   (let* ((page (load-page name))
          (model ((page 'make-page) context)))
     (check-tree (page 'page-id) ((page 'page-nodes) model))))
 '(audio bluetooth guix hyprland monitors mouse network power syncthing))

;;; Panel additions

(check (equal? (parse-routes "7\t50\t1\n---\n50\tsink-a\tmodule\n") '((7 . "sink-a")))
       "stream serials map to sink names")
(set! ran '())
(define audio (make-audio-ui #:start start #:poll poll #:preset-directories '()))
(audio-route! audio '((id . 31)) '((name . "sink-a")))
(check (ran? "pw-metadata" "-n" "default" "31" "target.object" "sink-a" "Spa:String")
       "app output is routed by node id")

(define bluetooth (make-bluetooth-ui #:start start #:poll poll
                                     #:store (delay (make-store settings))))
(bluetooth-toggle-auto-enable! bluetooth)
(check (not (bluetooth-auto-enable? bluetooth)) "startup enable is saved")
(set! ran '())
(check (not (bluetooth-set-adapter! bluetooth "power" #t)) "only visibility settings")
(bluetooth-set-adapter! bluetooth "discoverable" #t)
(check (ran? "bluetoothctl" "discoverable" "on") "discoverable is set")

;;; Pages with data
(system* "rm" "-rf" "--" home)
(system* "rm" "-rf" "--" home)
(display "Settings system UI tests passed\n")
