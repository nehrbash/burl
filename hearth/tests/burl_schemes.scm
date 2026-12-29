(use-modules (burl schemes) (ice-9 format) (ice-9 ftw) (ice-9 match) (ice-9 textual-ports)
             (srfi srfi-1))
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

(define directory (mkdtemp (string-copy "/tmp/burl-scheme-XXXXXX")))
(define file (string-append directory "/scheme.json"))
(define (write-text text) (call-with-output-file file (lambda (p) (put-string p text))))

(write-text (string-append "{\"name\": \"nord\", \"flavour\": \"medium\", \"mode\": \"light\","
                           " \"colours\": {\"primary\": \"ff0000\"}}"))
(let ((scheme (read-current-scheme file)))
  (check (equal? (assq-ref scheme 'mode) "light") "mode")
  (check (equal? (assq-ref scheme 'variant) "tonalspot") "default variant")
  (check (equal? (scheme-theme-overrides scheme) '((primary . #(1.0 0.0 0.0 1))))
         "only the colours the scheme has become theme tokens"))
(system* "rm" "-rf" directory)

;; Every bundled palette stays readable in the pairings the panels draw.
(define schemes (string-append (dirname (dirname (dirname (canonicalize-path (car (command-line))))))
                               "/cli/data/schemes"))
(define (palette file)
  (call-with-input-file file
    (lambda (port)
      (let loop ((entries '()))
        (let ((line (get-line port)))
          (if (eof-object? line)
              entries
              (loop (match (string-tokenize line)
                      ((name colour) (acons name colour entries))
                      (_ entries)))))))))
(define pairings
  '(("onSurface" "surfaceContainer" 4.5) ("onSurface" "surfaceContainerHigh" 4.5)
    ("onSurface" "primaryContainer" 4.5) ("onSurfaceVariant" "surfaceContainerHigh" 4.5)
    ("onSurfaceVariant" "primaryContainer" 3) ("onPrimary" "primary" 4.5)
    ("onError" "error" 4.5) ("primary" "surfaceContainerHigh" 3)
    ("tertiary" "surfaceContainerHigh" 3) ("error" "surfaceContainerHigh" 3)))
(define checked 0)
(ftw schemes
     (lambda (file info flag)
       (when (and (eq? flag 'regular) (string-suffix? ".txt" file))
         (let ((colours (legible-colours (palette file))))
           (set! checked (+ checked 1))
           (for-each (match-lambda
                       ((ink back ratio)
                        (let ((got (colour-contrast (assoc-ref colours ink) (assoc-ref colours back))))
                          (check (>= got ratio)
                                 (format #f "~a: ~a on ~a is ~,1f:1" file ink back got)))))
                     pairings)))
       #t))
(check (> checked 20) "bundled schemes found")
(display "Scheme tests passed\n")
