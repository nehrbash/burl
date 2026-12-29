(define-module (burl tokens)
  #:use-module (burl schemes)
  #:use-module (hearth theme)
  #:export (burl-root install-tokens! refresh-tokens! art-color wash))

;; The config root is the directory above scheme/burl/, which holds this module.
(define (burl-root)
  (let ((file (search-path %load-path "burl/tokens.scm")))
    (and file (dirname (dirname (dirname (canonicalize-path file)))))))

(define installed-root #f)
(define installed-colours #f)
(define woodland '())

;; Theme token NAME for ink over the painted wood, pages and night sky, which stay dark
;; under a light scheme: there it is the woodland colour.
(define (art-color name)
  (or (and (light-scheme?) (assq-ref woodland name))
      (theme-color name)))

(define (light-scheme?) (> (vector-ref (theme-color 'surface) 1) 0.2))

;; COLOR as a tint of strength ALPHA under text.  The renderer blends linearly, where
;; light over dark looks far stronger than ALPHA says.
(define (wash color alpha)
  (vector (vector-ref color 0) (vector-ref color 1) (vector-ref color 2)
          (if (light-scheme?) alpha (expt alpha 1.6))))

;; The current scheme's overrides: none without a state file, #f when it cannot
;; be read.
(define (scheme-colours)
  (let ((file (scheme-state-file getenv (or (getenv "HOME") ""))))
    (if (file-exists? file)
        (let ((scheme (read-current-scheme file)))
          (and scheme (scheme-theme-overrides scheme)))
        '())))

(define (load-tokens! dir colours)
  (let ((file (string-append dir "/tokens.json")))
    (theme-load-json! file)
    (set! woodland (map (lambda (name) (cons name (theme-color name))) core-color-tokens))
    (theme-load-json! file #:colors colours))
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
