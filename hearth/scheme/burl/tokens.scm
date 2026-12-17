(define-module (burl tokens)
  #:use-module (hearth theme)
  #:export (burl-root install-tokens!))

;; The config root is the directory above scheme/burl/, which holds this module.
(define (burl-root)
  (let ((file (search-path %load-path "burl/tokens.scm")))
    (and file (dirname (dirname (dirname (canonicalize-path file)))))))

(define* (install-tokens! #:optional (dir (burl-root)))
  (theme-load-json! (string-append dir "/tokens.json")))
