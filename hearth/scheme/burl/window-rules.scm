(define-module (burl window-rules)
  #:use-module (ice-9 regex)
  #:use-module (srfi srfi-1)
  #:use-module (srfi srfi-13)
  #:export (default-window-rules find-window-rule parse-hypr-event event-window
            window-dimension pip-geometry rule-commands pip-commands
            client-monitor rate-limit))

;; Automatic float, size and picture-in-picture rules for new and retitled
;; windows.  Commands are (LUA LEGACY) pairs for `hypr-dispatch!`.

(define default-window-rules
  '(((name . "(Bitwarden") (match . contains) (width . "20%") (height . "54%")
     (actions float center))
    ((name . "oauth") (match . contains) (width . "30%") (height . "60%")
     (actions float center))
    ((name . "^[Pp]icture(-| )in(-| )[Pp]icture$") (match . regex) (width . "") (height . "")
     (actions pip))))

(define (find-window-rule rules title initial-title)
  (find (lambda (rule)
          (let ((name (assq-ref rule 'name)))
            (case (assq-ref rule 'match)
              ((initial) (equal? initial-title name))
              ((contains) (and (string-contains title name) #t))
              ((exact) (equal? title name))
              ((regex) (and (false-if-exception (string-match name title)) #t))
              (else #f))))
        rules))

;; (NAME . DATA) of an event-socket line, or #f.
(define (parse-hypr-event line)
  (let ((at (string-contains line ">>")))
    (and at (cons (substring line 0 at) (substring line (+ at 2))))))

(define (address id)
  (and (positive? (string-length id)) (<= (string-length id) 32)
       (string-every char-set:hex-digit id)
       (string-append "0x" id)))

;; (ADDRESS . TITLE) for an event a rule may act on.  The compositor sends
;; `windowtitlev2` beside every `windowtitle`, so only the former is read.
(define (event-window event)
  (let* ((parts (string-split (cdr event) #\,))
         (skip (cond ((equal? (car event) "windowtitlev2") 1)
                     ((equal? (car event) "openwindow") 3)
                     (else #f))))
    (and skip (> (length parts) skip)
         (let ((at (address (car parts))))
           (and at (cons at (string-join (drop parts skip) ",")))))))

;; "20%" of EXTENT or a pixel count, else #f.
(define (window-dimension text extent)
  (let* ((percent? (string-suffix? "%" text))
         (number (string->number (if percent? (string-drop-right text 1) text))))
    (and number (real? number) (positive? number)
         (inexact->exact (floor (if percent? (/ (* extent number) 100) number))))))

(define (field object key) (and (pair? object) (assoc-ref object key)))

;; The monitor record holding CLIENT, matched by the client's monitor id.
(define (client-monitor client monitors)
  (find (lambda (m) (equal? (field m "id") (field client "monitor"))) monitors))

(define (logical monitor)
  (let ((w (field monitor "width")) (h (field monitor "height"))
        (scale (field monitor "scale")) (turn (or (field monitor "transform") 0)))
    (and (real? w) (real? h) (real? scale) (positive? scale)
         (let ((lw (/ w scale)) (lh (/ h scale)))
           (if (odd? turn) (cons lh lw) (cons lw lh))))))

;; (X Y W H) for a picture-in-picture window of SIZE in the bottom-right corner.
(define (pip-geometry monitor size)
  (let ((screen (logical monitor)))
    (and screen
         (= 2 (vector-length size))
         (positive? (vector-ref size 0)) (positive? (vector-ref size 1))
         (let* ((mw (car screen)) (mh (cdr screen))
                (w (vector-ref size 0)) (h (vector-ref size 1))
                (scale (/ (/ mh 4) h))
                (sw (max (inexact->exact (floor (* w scale))) 200))
                (sh (max (inexact->exact (floor (* h scale))) 150))
                (off (* (min mw mh) 3/100)))
           (list (inexact->exact (floor (- (+ (field monitor "x") mw) sw off)))
                 (inexact->exact (floor (- (+ (field monitor "y") mh) sh off)))
                 sw sh)))))

(define (selector at) (string-append "address:" at))

(define (resize-command at w h)
  (list (format #f "hl.dsp.window.resize({ x = ~a, y = ~a, window = \"~a\" })" w h (selector at))
        (format #f "resizewindowpixel exact ~a ~a,~a" w h (selector at))))

(define (move-command at x y)
  (list (format #f "hl.dsp.window.move({ x = ~a, y = ~a, window = \"~a\" })" x y (selector at))
        (format #f "movewindowpixel exact ~a ~a,~a" x y (selector at))))

(define (pip-commands client monitor)
  (let* ((at (field client "address"))
         (size (field client "size"))
         (geometry (and (eq? #t (field client "floating")) monitor (vector? size)
                        (pip-geometry monitor size))))
    (if geometry
        (list (resize-command at (caddr geometry) (cadddr geometry))
              (move-command at (car geometry) (cadr geometry)))
        '())))

(define (rule-commands rule client monitor)
  (let ((actions (assq-ref rule 'actions))
        (at (field client "address")))
    (if (memq 'pip actions)
        (pip-commands client monitor)
        (let* ((screen (and monitor (logical monitor)))
               (w (and screen (window-dimension (assq-ref rule 'width) (car screen))))
               (h (and screen (window-dimension (assq-ref rule 'height) (cdr screen)))))
          (append
           (if (and (memq 'float actions) (not (eq? #t (field client "floating"))))
               (list (list (format #f "hl.dsp.window.float({ action = \"toggle\", window = \"~a\" })"
                                   (selector at))
                           (string-append "togglefloating " (selector at))))
               '())
           (if (and w h) (list (resize-command at w h)) '())
           (if (memq 'center actions)
               (list (list (format #f "hl.dsp.window.center({ window = \"~a\" })" (selector at))
                           "centerwindow"))
               '()))))))

;; Returns (values ALLOWED? TABLE); a window is handled at most once a second.
(define (rate-limit table at now-ms)
  (let ((last (assoc-ref table at)))
    (if (and last (< (- now-ms last) 1000))
        (values #f table)
        (values #t (acons at now-ms
                          (filter (lambda (entry)
                                    (and (< (- now-ms (cdr entry)) 1000)
                                         (not (equal? at (car entry)))))
                                  table))))))
