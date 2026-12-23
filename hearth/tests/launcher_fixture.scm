;; Writes synthetic launcher scenes to artifacts/ for a renderer to draw.
(setenv "XDG_CONFIG_HOME" "/nonexistent")
(use-modules (burl tokens)) (install-tokens!)
(use-modules (burl panels launcher) (json))

(define (fixture name mode source kind labels query)
  (let* ((now 0)
         (model (make-launcher-ui mode #:clock (lambda () now) #:phase 0.5)))
    (launcher-start! model (lambda _ #t))
    (launcher-message! model
      `(("type" . "nodes") ("source" . ,source)
        ("nodes" . ,(list->vector
                     (map (lambda (label)
                            `(("id" . ,label) ("kind" . ,kind) ("label" . ,label) ("data" . ())))
                          labels)))
        ("edges" . ,(list->vector
                     (map (lambda (a b) (vector a b))
                          (list-head labels (- (length labels) 1)) (cdr labels))))))
    (launcher-message! model '(("type" . "ready")))
    (launcher-tick! model)
    (launcher-input! model `(("event" . "text") ("text" . ,query)))
    (set! now 500)
    (launcher-tick! model)
    (unless (file-exists? "artifacts") (mkdir "artifacts"))
    (call-with-output-file (string-append "artifacts/launcher-" name ".nodes.json")
      (lambda (port) (display (scm->json-string (launcher-nodes model)) port)))))

(fixture "graph" "apps" "apps" "app" '("Terminal" "Editor" "Browser" "Files") "")
(fixture "search" "apps" "apps" "app" '("Terminal" "Editor" "Browser" "Files") "e")
(fixture "clipboard" "clipboard" "clip" "clip" '("First sample" "Second sample") "")
(fixture "emoji" "emoji" "emoji" "emoji" '("deciduous tree" "evergreen tree") "")
