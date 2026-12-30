(define-module (burl scheme-watch)
  #:use-module (burl schemes)
  #:use-module (burl system-worker)
  #:use-module (burl tokens)
  #:use-module ((hearth theme) #:select (theme-color))
  #:use-module (ice-9 textual-ports)
  #:use-module (json)
  #:use-module (srfi srfi-9)
  #:export (make-scheme-watch scheme-watch-poll! wallpaper-selection-file mark-wallpaper!))

;; Follows the colour scheme `burl` records, and hands each new Hearth wallpaper
;; to `burl` so a dynamic scheme is derived from it.

(define interval-ms 500)

(define-record-type <scheme-watch>
  (%make-scheme-watch run checked scheme-seen selection-seen children)
  scheme-watch?
  (run watch-run)
  (checked checked set-checked!)
  (scheme-seen scheme-seen set-scheme-seen!)
  (selection-seen selection-seen set-selection-seen!)
  (children children set-children!))

(define (spawn-quietly argv)
  (let* ((null (open-file "/dev/null" "r+"))
         (pid (false-if-exception
               (spawn (car argv) argv #:input null #:output null #:error null))))
    (close-port null)
    pid))

;; RUN starts an argument list and returns its pid or #f.
(define* (make-scheme-watch #:key (run spawn-quietly))
  (%make-scheme-watch run #f 'unread 'unread '()))

;; Where `hearth-wallpaper set` records the selection.
(define (wallpaper-selection-file env home)
  (define (variable name)
    (let ((value (env name))) (and value (not (string-null? value)) value)))
  (or (variable "HEARTH_WALLPAPER_STATE")
      (string-append (or (variable "XDG_STATE_HOME") (string-append home "/.local/state"))
                     "/hearth/wallpaper/path.txt")))

(define (make-directories path)
  (unless (file-exists? path)
    (make-directories (dirname path))
    (mkdir path)))

;; Records PATH as handed to `burl`; #t when it was not already.  The lock makes
;; one of several controllers win.
(define (claim! selection path)
  (false-if-exception
   (begin
     (make-directories (dirname selection))
     (let ((port (open-file (string-append selection ".schemed") "a+" #:encoding "UTF-8")))
       (dynamic-wind
         (lambda () (flock port LOCK_EX))
         (lambda ()
           (seek port 0 SEEK_SET)
           (let ((old (get-string-all port)))
             (and (not (equal? old path))
                  (begin (truncate-file port 0)
                         (display path port)
                         (force-output port)
                         #t))))
         (lambda () (close-port port)))))))

;; For a caller that runs `burl wallpaper` itself, so no watch repeats it.
(define (mark-wallpaper! env home path)
  (claim! (wallpaper-selection-file env home)
          (or (false-if-exception (canonicalize-path path)) path)))

(define (signature file)
  (false-if-exception
   (let ((info (stat file)))
     (list (stat:mtime info) (stat:mtimensec info) (stat:ino info) (stat:size info)))))

(define (selected file)
  (false-if-exception
   (let ((line (call-with-input-file file get-line #:encoding "UTF-8")))
     (and (string? line) (string-prefix? "/" line) line))))

(define (follow-wallpaper! watch)
  (let* ((file (wallpaper-selection-file getenv (or (getenv "HOME") "")))
         (seen (signature file)))
    (unless (equal? seen (selection-seen watch))
      (set-selection-seen! watch seen)
      (let ((path (selected file)))
        (when (and path (claim! file path))
          (let ((pid ((watch-run watch)
                      (append (list "burl" "wallpaper" "-f" path)
                              (if (burl-setting (load-burl-settings)
                                                '("services" "smartScheme") #t)
                                  '()
                                  '("--no-smart"))))))
            (when pid (set-children! watch (cons pid (children watch))))))))))

(define (reap! watch)
  (set-children! watch
                 (filter (lambda (pid)
                           (let ((status (false-if-exception (waitpid pid WNOHANG))))
                             (and status (zero? (car status)))))
                         (children watch))))

(define (scheme-file) (scheme-state-file getenv (or (getenv "HOME") "")))

;; For Hearth's wallpaper painter, which draws the roots that run past the bar and fades
;; their foot into the screen border.
(define (publish-inks! state)
  (publish! state "/bark-tone.json" (or (bark-tone) 'null))
  (let ((border (theme-color 'background)))
    (publish! state "/border-ink.json"
              `((flat . ,(vector (vector-ref border 0) (vector-ref border 1) (vector-ref border 2)))))))
(define (publish! state name ink)
  (let* ((file (string-append (dirname state) name))
         (text (scm->json-string ink))
         (partial (format #f "~a.~a" file (getpid))))
    (unless (equal? text (false-if-exception (call-with-input-file file get-string-all)))
      (make-directories (dirname file))
      (call-with-output-file partial (lambda (port) (put-string port text)))
      (rename-file partial file))))

;; #t when new colours were installed and the scene should be drawn again.
(define (scheme-watch-poll! watch now-ms)
  (and (or (not (checked watch)) (>= (- now-ms (checked watch)) interval-ms))
       (begin
         (set-checked! watch now-ms)
         (reap! watch)
         (follow-wallpaper! watch)
         (let ((seen (signature (scheme-file))))
           (and (not (equal? seen (scheme-seen watch)))
                (begin (set-scheme-seen! watch seen)
                       (let ((changed? (false-if-exception (refresh-tokens!))))
                         (false-if-exception (publish-inks! (scheme-file)))
                         changed?)))))))
