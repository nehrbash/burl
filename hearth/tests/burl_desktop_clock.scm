(use-modules (burl tokens)) (install-tokens!)
(use-modules (burl desktop-clock) (burl visualiser) (json) (srfi srfi-1))
(define (check value message) (unless value (error message)))
(define (find-node nodes key)
  (find (lambda (n) (equal? (assq-ref n 'key) key)) (vector->list nodes)))

(define (settings clock . visualiser)
  (list `(("background" ("desktopClock" . ,clock)
                        ("visualiser" . ,(if (pair? visualiser) (car visualiser) '()))))
        '()))

(define options (clock-options (settings '(("enabled" . #t)))))
(check (not (assq-ref (clock-options (list '() '())) 'enabled)) "disabled by default")
(check (equal? (assq-ref (clock-options (settings '(("position" . "nowhere")))) 'position)
               "bottom-right")
       "bad position")

(define (at hour) (clock-parts (gmtime (* 3600 hour)) #t))
(check (equal? (take (at 0) 3) '("12" "00" "AM")) "midnight")
(check (equal? (take (clock-parts (gmtime (* 3600 13)) #f) 3) '("13" "00" #f)) "24 hour")

(check (equal? (clock-surface (clock-options (settings '(("position" . "middle-left")))) 2560)
               '("left" . 2560))
       "a middle clock needs the whole width")

(define parts '("09" "05" "PM" "MARCH" "07" "Saturday"))
(define nodes (desktop-clock-nodes options parts 1920 250))
(check (string? (scm->json-string nodes)) "serializable")
(check (not (any (lambda (n) (assq-ref n 'input)) (vector->list nodes)))
       "the clock must pass the pointer through")
(check (= 0 (vector-length
             (desktop-clock-nodes (clock-options (list '() '())) parts 1920 250)))
       "disabled clock draws nothing")

(check (equal? (layer-arguments '("--ui-socket" "/s" "--bin" "/b" "--config" "/c" "--" "DP-1"))
               '("/s" "/c" ("DP-1")))
       "controller arguments")

;;; Visualiser

(define visual (visualiser-options (settings '() '(("enabled" . #t)))))
(check (equal? (parse-cava-frame "0;500;1000;2000;\n" 4) '(0.0 0.5 1.0 1.0)) "frame")
(check (not (parse-cava-frame "1;2;" 4)) "short frame")

(let ((smoothed (monstercat '(0.0 0.9 0.0 0.0))))
  (check (< (abs (- (car smoothed) 0.6)) 1e-9) "spreads to the left")
  (check (< (abs (- (caddr smoothed) 0.6)) 1e-9) "spreads to the right")
  (check (< (abs (- (cadddr smoothed) 0.4)) 1e-9) "decays"))

(define (client workspace floating)
  `(("workspace" ("id" . ,workspace)) ("floating" . ,floating) ("mapped" . #t)))
(define monitors #((("name" . "DP-1") ("activeWorkspace" ("id" . 2)))))
(check (visualiser-visible? visual monitors (vector (client 1 #f) (client 2 #t)) "DP-1")
       "only floating windows")
(check (not (visualiser-visible? visual monitors (vector (client 2 #f)) "DP-1")) "tiled window")
(check (visualiser-visible? (visualiser-options
                             (settings '() '(("enabled" . #t) ("autoHide" . #f))))
                            monitors (vector (client 2 #f)) "DP-1")
       "auto hide off")
(check (not (visualiser-visible? (visualiser-options (list '() '())) monitors #() "DP-1"))
       "disabled")

(define two (visualiser-options (settings '() '(("enabled" . #t)))))
(define bars (visualiser-nodes two '(1.0 0.0 0.5) 1000 442 #t))
(define (offset key) (vector-ref (assq-ref (find-node bars key) 'offset) 1))
(check (= (offset "visualiser-left-2") 0) "left side is mirrored: first value innermost")
(check (= (offset "visualiser-right-2") 216) "half height")
(check (every (lambda (n)
                (zero? (vector-ref (assq-ref n 'color) 3)))
              (vector->list (visualiser-nodes two '(1.0 1.0 1.0) 1000 442 #f)))
       "hidden bars are invisible")
(check (= 0 (vector-length (visualiser-nodes two '(1.0) 20 442 #t))) "no room, no bars")
(check (string? (scm->json-string bars)) "serializable")

(check (not (cava-action #t #f 1000 (+ 1000 cava-retry-ms))) "a dead cava is not restarted at once")
(check (eq? 'start (cava-action #t #f (+ 1000 cava-retry-ms) (+ 1000 cava-retry-ms)))
       "and is restarted after the delay")
(check (eq? 'stop (cava-action #f #t 0 0)) "hidden bars stop cava")

(display "Desktop clock and visualiser tests passed\n")
