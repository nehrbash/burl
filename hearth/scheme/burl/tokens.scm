(define-module (burl tokens)
  #:use-module (burl schemes)
  #:use-module (hearth theme)
  #:export (burl-root install-tokens! refresh-tokens!))

;; The config root is the directory above scheme/burl/, which holds this module.
(define (burl-root)
  (let ((file (search-path %load-path "burl/tokens.scm")))
    (and file (dirname (dirname (dirname (canonicalize-path file)))))))

(define installed-root #f)
(define installed-colours #f)

;; The current scheme's overrides: none without a state file, #f when it cannot
;; be read.
(define (scheme-colours)
  (let ((file (scheme-state-file getenv (or (getenv "HOME") ""))))
    (if (file-exists? file)
        (let ((scheme (read-current-scheme file)))
          (and scheme (scheme-theme-overrides scheme)))
        '())))

(define (load-tokens! dir colours)
  (theme-load-json! (string-append dir "/tokens.json") #:colors colours)
  (set! installed-root dir)
  (set! installed-colours colours))

(define* (install-tokens! #:optional (dir (burl-root)))
  (load-tokens! dir (or (scheme-colours) '())))

;; #t when the scheme's colours changed and were installed.  An unreadable state
;; file keeps the colours already shown.
(define (refresh-tokens!)
  (let ((colours (scheme-colours)))
    (and colours
         (not (equal? colours installed-colours))
         (begin (load-tokens! (or installed-root (burl-root)) colours) #t))))
