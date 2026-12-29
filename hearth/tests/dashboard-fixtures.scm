(define-module (dashboard-fixtures)
  #:use-module (burl panels dashboard)
  #:use-module (burl panels performance)
  #:use-module (burl tree)
  #:use-module (hearth controls)
  #:use-module (json)
  #:export (make-fixture fixture-log fixture-exit! fixture-pause!
            wire mpris weather performance-sample))

;; A dashboard whose pages and effects are all fakes, recording into a log.

(define (wire value) (json-string->scm (scm->json-string value)))

(define player
  '((name . "org.mpris.MediaPlayer2.fixture") (owner . ":1.42") (identity . "Woodland Player")
    (playback_status . "playing") (position_us . 72000000) (volume . 0.4) (rate . 1.0)
    (shuffle . #f) (loop_status . "none")
    (metadata . ((track_id . "/org/mpris/MediaPlayer2/track/7") (title . "Moonlit branches")
                 (artist . #("The Canopy")) (album . "Night grove") (length_us . 270000000)
                 (art_url . null) (url . null)))
    (capabilities . ((control . #t) (play . #t) (pause . #t) (next . #t) (previous . #f)
                     (seek . #t)))))

(define mpris
  `((version . 1) (service . "mpris") (status . "available") (observed_at_ms . 1)
    (state . ((players . ,(vector player)))) (error . null)))

(define weather
  '((version . 1) (service . "weather") (status . "available") (observed_at_ms . 1)
    (state . ((unit . "F") (current . ((temperature . 54.6) (description . "Light rain")))))
    (error . null)))

(define performance-sample
  '((service . "burl-performance")
    (state . ((cpu . ((name . "Fixture CPU") (usage . 0.5) (temperature . 50)))
              (gpu . null) (memory . ((used . 1048576) (total . 4194304)))
              (disks . #()) (battery . null)
              (network . ((down . 0) (up . 0) (down_total . 0) (up_total . 0)
                          (history_down . #(1 2 3)) (history_up . #(3 2 1))))))))

(define exit-code #f)
(define (fixture-exit! code) (set! exit-code code))
(define log '())
(define (fixture-log) (reverse log))
(define (record! entry) (set! log (cons entry log)))

;; A minimal page: a laid-out root with a focus rect and one button.
(define (fake-page name)
  (lambda (hook)
    (case hook
      ((make-panel) (lambda (_) name))
      ((panel-nodes)
       (lambda (_)
         (list->vector
          (cons `((key . "focus") (parent . "root") (kind . "rect") (bounds . #(0 0 1 1))
                  (color . #(0 0 0 0)) (input . #t) (autofocus . #t))
                (layout-column "root" '((width . 680) (gap . 8))
                  (layout-text "title" (string-append "Fixture page " name))
                  (layout-button "go" "Go" #t 'surface))))))
      ((panel-worker-specs)
       (lambda (_) `(((name . "worker") (program . "/bin/false") (arguments . #())))))
      ((panel-activate!)
       (lambda (_ key send!)
         (record! (list 'activate name key))
         (send! "worker" '((type . "action")))))
      ((panel-message!)
       (lambda (_ worker message send!) (record! (list 'message name worker)) #t))
      (else #f))))

(define (real-page name)
  (lambda (hook)
    (and=> (module-variable (resolve-module (list 'burl 'panels name)) hook) variable-ref)))

(define (loader name)
  (cond ((member name '("performance" "media" "settings")) (real-page (string->symbol name)))
        ((equal? name "tasks") #f)
        (else (fake-page name))))

(define paused? #f)
(define (fixture-pause! value) (set! paused? value))

(define* (make-fixture #:key (config '()))
  (set! paused? #f)
  (set! log '())
  (set! exit-code #f)
  (make-dashboard
   #:config config
   #:loader loader
   #:environment
   `((run . ,(lambda (argv) (record! (cons 'run argv)) 100))
     (reap . ,(lambda (pid) exit-code))
     (thumbnail . ,(lambda (path round?)
                     (record! (list 'thumbnail path))
                     (lambda _ 'none)))
     (list-directory . ,(lambda (directory)
                          (if (equal? directory "/home/fixture")
                              (cons '(directory "Pictures" "/home/fixture/Pictures")
                                    (map (lambda (i)
                                           (list 'image (format #f "~2,'0d.png" i)
                                                 (format #f "/home/fixture/~2,'0d.png" i)))
                                         (iota 14)))
                              '())))
     (set-face . ,(lambda (source home) (record! (list 'set-face source home))))
     (spawn-worker . ,(lambda (spec) (record! (list 'spawn (assq-ref spec 'name))) #f))
     (wall . ,(lambda () 1800000000))
     (still . ,(lambda () paused?))
     ;; Halfway through every range.
     (random . ,(lambda () 0.5))
     (uptime . ,(lambda () 93784.0))
     (home . "/home/fixture")
     (desktop . "Hyprland"))))
