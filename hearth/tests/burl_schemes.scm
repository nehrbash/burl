(use-modules (burl schemes) (ice-9 textual-ports) (srfi srfi-1))
(define (check value message) (unless value (error message)))

(define catalog
  (parse-scheme-catalog
   (string-append "{\"zed\": {\"b\": {\"surface\": \"000000\"}, \"a\": {\"surface\": \"ffffff\","
                  " \"bad\": \"xyz\"}}, \"nocturne\": {\"default\": {\"primary\": \"c7ae7b\"}},"
                  " \"abc\": {\"default\": {}}}")))
(check (equal? (map (lambda (e) (list (car e) (cadr e))) catalog)
               '(("nocturne" "default") ("abc" "default") ("zed" "a") ("zed" "b")))
       "nocturne first, then names and flavours sorted")
(check (equal? (caddr (third catalog)) '(("surface" . "ffffff"))) "invalid colours dropped")
(check (not (parse-scheme-catalog "Traceback")) "garbage is no catalog")
(check (equal? (parse-scheme-modes "dark\nsepia\nlight\n") '("dark" "light")) "modes")
(check (equal? (parse-scheme-variants "vibrant\n--x\n\ntonalspot\n") '("vibrant" "tonalspot"))
       "variants")
(check (not (scheme-mode-command "sepia")) "unknown mode builds no command")
(check (equal? (scheme-select-command "nord" "medium")
               '("burl" "scheme" "set" "--name" "nord" "--flavour" "medium"))
       "select command")

(define directory (mkdtemp (string-copy "/tmp/burl-scheme-XXXXXX")))
(define file (string-append directory "/scheme.json"))
(define (write-text text) (call-with-output-file file (lambda (p) (put-string p text))))

(check (not (read-current-scheme file)) "missing")
(write-text "{\"name\": \"nord\", \"colours\": {")
(check (not (read-current-scheme file)) "half written")
(write-text (string-append "{\"name\": \"nord\", \"flavour\": \"medium\", \"mode\": \"light\","
                           " \"colours\": {\"primary\": \"ff0000\"}}"))
(let ((scheme (read-current-scheme file)))
  (check (equal? (assq-ref scheme 'mode) "light") "mode")
  (check (equal? (assq-ref scheme 'variant) "tonalspot") "default variant")
  (check (equal? (scheme-theme-overrides scheme) '((primary . #(1.0 0.0 0.0 1))))
         "only the colours the scheme has become theme tokens"))
(check (equal? (scheme-state-file (lambda (_) #f) "/h") "/h/.local/state/burl/scheme.json")
       "state path")
(system* "rm" "-rf" directory)
(display "Scheme tests passed\n")
