;; Writes renderable scenes: guile ... dashboard_fixture.scm OUTPUT-DIR
(use-modules (burl tokens)) (install-tokens!)
(use-modules (burl panels dashboard) (dashboard-fixtures) (json))

(define output
  (if (pair? (cdr (command-line))) (cadr (command-line)) "artifacts"))
(unless (file-exists? output) (mkdir output))

(define (write-scene model name)
  (call-with-output-file (string-append output "/dashboard-" name ".nodes.json")
    (lambda (port) (display (scm->json-string (dashboard-nodes model)) port))))

(define model (make-fixture))
(dashboard-start! model (lambda _ #t))
(dashboard-viewport! model 1920 1080)
(dashboard-tick! model 1000)
(dashboard-tick! model 2000)
(dashboard-message! model "media:media" (wire mpris))
(dashboard-message! model "weather:worker" (wire weather))
(write-scene model "tree")
(for-each (lambda (section time)
            (dashboard-activate! model (string-append "tab-" section))
            (when (equal? section "performance")
              (dashboard-message! model "performance:performance" (wire performance-sample)))
            (dashboard-tick! model time)
            (dashboard-tick! model (+ time 1000))
            (write-scene model section))
          '("dashboard" "performance")
          '(3000 5000))
