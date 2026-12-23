;; The config root loads through Hearth's own entry points and agrees with itself.
(use-modules (hearth config) (hearth panel) (hearth theme) (hearth ui) (json) (srfi srfi-1))
(define (check value message) (unless value (error message)))
(define root (dirname (dirname (canonicalize-path (car (command-line))))))

(check (not (theme-installed?)) "nothing installed a theme before the config loaded")
(panel-manifest-load! root)
(check (config-load! root) "config root not loaded")
(check (theme-installed?) "configure! did not install the tokens")
(check (null? (panel-manifest-unregistered)) "a manifest panel has no define-panel")
(check (equal? (panel-manifest-names) (registered-panels)) "registry and panels.json differ")

(for-each
  (lambda (name)
    (let ((panel (panel-ref name)))
      (check panel (string-append "launcher panel missing: " name))
      (check (equal? (panel-module panel) '(burl panels launcher)) (string-append name " module"))
      (check (equal? (panel-workers-declared panel) '("desktop" "utilities")) (string-append name " workers"))
      (check (equal? (panel-manifest-surface name) "overlay") (string-append name " surface"))))
  '("apps" "windows" "clipboard" "emoji"))

(for-each (lambda (token) (theme-color token)) core-color-tokens)
(check (vector? (theme-color 'bark)) "tokens.json lacks bark")
(check (assoc-ref (assoc-ref (call-with-input-file (string-append root "/workers.json") json->scm)
                             "workers")
                  "burl-tasks")
       "workers.json declares the tasks worker")
(check (file-exists? (string-append root "/scheme/bar.scm")) "the config has a bar controller")
(check (assoc-ref (call-with-input-file (string-append root "/settings.json") json->scm) "guix_defaults")
       "settings.json names the Guix defaults")

(for-each
  (lambda (name)
    (let* ((panel (panel-ref name))
           (module (resolve-module (panel-module panel) #:ensure #f)))
      (check module (string-append "panel module missing: " name))
      (for-each (lambda (hook) (check (panel-hook-ref panel hook) (string-append name " lacks " (symbol->string hook))))
                '(make-panel panel-nodes))
      (check (not (module-declarative? module)) (string-append name " is declarative"))))
  (registered-panels))

(check ((@ (hearth theme) theme-frame) "root" 100 100) "frame hook returns nodes")
(check (< 1 (length ((@ (hearth theme) theme-frame) "root" 100 100))) "burl frame not installed")
(display "Burl config tests passed\n")
