(use-modules (burl tokens)) (install-tokens!)
(use-modules (burl desktop-clock) (burl visualiser) (burl sound-trees) (json) (srfi srfi-1))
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

;;; Sound trees

(define (player workspace)
  `(("class" . "Spotify") ("workspace" ("id" . -1) ("name" . ,workspace)) ("fullscreen" . 0)
    ("at" . #(-775 140)) ("size" . #(1690 1150))))
(define (screen special)
  (vector `(("name" . "DP-1") ("x" . -1210) ("y" . 0)
            ("activeWorkspace" ("id" . 3) ("name" . "3"))
            ("specialWorkspace" ("id" . -1) ("name" . ,special)))))
(define (beside special)
  (window-beside '("spotify") (screen special) (vector (player "special:spot")) "DP-1"))
(check (equal? (beside "special:spot") #(435 140 1690 1150)) "the player's place on its output")
(check (not (beside "")) "a put-away player")
(check (not (beside "special:mini")) "another special workspace")

(check (equal? (channel-levels '(3 2 1 4 5 6)) '((1 2 3) . (4 5 6))) "bass first in both channels")

(define (trees window)
  (vector->list (sound-tree-nodes (channel-levels (make-list 26 0.5)) window 2560 #t)))
(check (= 2 (length (trees (beside "special:spot")))) "a tree on each side")
(check (every (lambda (tree)
                (= 16 (vector-length (assq-ref (assq-ref tree 'shader) 'params))))
              (trees (beside "special:spot")))
       "a level for every branch")
(check (= 1 (length (trees #(60 140 1690 1150)))) "no tree where there is no room")

(display "Desktop clock, visualiser and sound tree tests passed\n")
