(use-modules (burl scheme-watch) (burl tokens) (burl schemes) (burl desktop-clock)
             (hearth theme) (ice-9 textual-ports) (srfi srfi-1))
(define (check value message) (unless value (error message)))

(define home (mkdtemp (string-copy "/tmp/burl-scheme-watch-XXXXXX")))
(setenv "HOME" home)
(setenv "XDG_STATE_HOME" (string-append home "/state"))
(setenv "XDG_CONFIG_HOME" (string-append home "/config"))
(unsetenv "BURL_DEFAULTS_FILE")
(unsetenv "HEARTH_WALLPAPER_STATE")
(for-each (lambda (name) (mkdir (string-append home "/" name)))
          '("state" "state/burl" "config" "config/burl"))

(define (write-file file text)
  (call-with-output-file file (lambda (port) (put-string port text))))
(define state (string-append home "/state/burl/scheme.json"))
(define (published-tone)
  (call-with-input-file (string-append home "/state/burl/bark-tone.json") get-string-all))
(define (red-of name) (vector-ref (theme-color name) 0))

(define runs '())
(define (fake-run argv) (set! runs (append runs (list argv))) #f)
(define watch (make-scheme-watch #:run fake-run))
(define clock 0)
(define (poll! w) (set! clock (+ clock 500)) (scheme-watch-poll! w clock))

(install-tokens!)
(define token-colours
  (map theme-color '(background surface surface-raised primary primary-soft on-primary accent
                     text text-muted danger on-danger scrim bark)))
(check (not (poll! watch)) "no state file keeps tokens.json")

;; The shipped nocturne scheme and tokens.json are one palette.
(define root (burl-root))
(define nocturne
  (call-with-input-file (string-append (dirname root) "/cli/data/schemes/nocturne/default/dark.txt")
    (lambda (port)
      (let loop ((entries '()))
        (let ((line (get-line port)))
          (if (eof-object? line)
              entries
              (let ((parts (string-tokenize line)))
                (loop (if (= 2 (length parts))
                          (cons (format #f "~s: ~s" (car parts) (cadr parts)) entries)
                          entries)))))))))
(define (scheme-text name colours)
  (format #f "{\"name\": ~s, \"flavour\": \"default\", \"mode\": \"dark\", \"colours\": {~a}}"
          name (string-join colours ", ")))
(write-file state (scheme-text "nocturne" nocturne))
(poll! watch)
(check (equal? token-colours
               (map theme-color '(background surface surface-raised primary primary-soft on-primary
                                  accent text text-muted danger on-danger scrim bark)))
       "nocturne differs from tokens.json")
(check (equal? (published-tone) "null") "nocturne tones the wallpaper's roots")
(check (file-exists? (string-append home "/state/burl/border-ink.json")) "the border's colour was not published")

(write-file state (scheme-text "red" '("\"primary\": \"ff0000\"" "\"onSurface\": \"00ff00\"")))
(check (poll! watch) "switch not seen")
(check (= 1.0 (red-of 'primary)) "primary not installed")
(check (string-contains (published-tone) "\"strength\":0.4") "the roots' tone was not published")
(check (not (poll! watch)) "unchanged file reported")

(define options
  (clock-options (list '(("background" ("desktopClock" ("enabled" . #t)))) '())))
(define hour
  (find (lambda (n) (equal? (assq-ref n 'key) "clock-hour-text"))
        (vector->list (desktop-clock-nodes options '("12" "00" "PM" "MAY" "01" "Friday") 800 300))))
(check (= 0.0 (vector-ref (assq-ref hour 'color) 0)) "clock ink follows the scheme")

(write-file state "{\"name\": \"blue\", \"colours\": {")
(check (not (poll! watch)) "half written file")
(check (= 1.0 (red-of 'primary)) "half written file dropped the colours")
(install-tokens!)
(check (equal? (theme-color 'primary) (list-ref token-colours 3))
       "half written file at start falls back to tokens.json")

(write-file state (scheme-text "red" '("\"primary\": \"ff0000\"")))
(check (poll! watch) "recovers")
(delete-file state)
(check (poll! watch) "removal seen")
(check (equal? (theme-color 'primary) (list-ref token-colours 3)) "removal restores tokens.json")

(check (null? runs) "burl run without a wallpaper")
(mkdir (string-append home "/state/hearth"))
(mkdir (string-append home "/state/hearth/wallpaper"))
(define selection (wallpaper-selection-file getenv home))
(define other (make-scheme-watch #:run fake-run))
(poll! other)
(write-file selection "/walls/one.png\n")
(poll! watch)
(poll! other)
(poll! watch)
(check (equal? runs '(("burl" "wallpaper" "-f" "/walls/one.png")))
       "one run for two controllers")
(poll! (make-scheme-watch #:run fake-run))
(check (= 1 (length runs)) "a restart repeats the run")

(write-file (string-append home "/config/burl/shell.json") "{\"services\": {\"smartScheme\": false}}")
(write-file selection "/walls/two.png\n")
(poll! watch)
(check (equal? (last runs) '("burl" "wallpaper" "-f" "/walls/two.png" "--no-smart"))
       "smart scheme off")

(mark-wallpaper! getenv home "/walls/three.png")
(poll! watch)
(write-file selection "/walls/three.png\n")
(poll! watch)
(check (= 2 (length runs)) "a marked wallpaper ran again")

(system* "rm" "-rf" home)
(display "Scheme watch tests passed\n")
