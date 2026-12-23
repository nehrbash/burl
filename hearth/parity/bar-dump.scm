;; Prints the bar's nodes for parity/workspaces.json and sample services as JSON.
;; Usage: guile parity/bar-dump.scm [WIDTH HEIGHT] > nodes.json
;;        hearth stage snapshot nodes.json bar.png --size WIDTHxHEIGHT --config .
(use-modules (burl bar) (json) (ice-9 match))
(define root (dirname (dirname (canonicalize-path (car (command-line))))))
(define now 1800000000000)
(define (service name state)
  (cons name `(("version" . 1) ("service" . ,name) ("status" . "available")
               ("observed_at_ms" . ,now) ("state" . ,state) ("error" . null))))
(define (audio-node kind)
  `(("kind" . ,kind) ("ready" . #t) ("name" . ,kind) ("mute" . #f) ("channel_volumes_linear" . #(0.5))))
(define services
  (list (service "hyprland" (call-with-input-file (string-append root "/parity/workspaces.json") json->scm))
        (service "audio" `(("defaults" . (("sink" . "sink") ("source" . "source")))
                           ("nodes" . ,(vector (audio-node "sink") (audio-node "source")))))
        (service "network" '(("wifi_enabled" . #t)
                             ("active_connections" . #((("state" . "activated") ("connection_type" . "802-3-ethernet"))))))
        (service "bluetooth" '(("adapters" . #((("powered" . #t)))) ("devices" . #())))
        (service "upower" '(("on_battery" . #f) ("display" . (("presence" . "absent")))))
        (service "burl-tasks" `(("generated_at" . ,(/ now 1000))
                                ("pomodoro" . (("enabled" . #t) ("on-break" . #f) ("clocked-in" . #t)
                                               ("total-seconds" . 1500) ("remaining-seconds" . 1000)))))))
(define-values (width height)
  (match (cdr (command-line))
    ((w h) (values (string->number w) (string->number h)))
    (_ (values 60 1440))))
(display (scm->json-string
          (bar-nodes #:monitor "DP-1" #:width width #:height height #:services services
                     #:clock '("Thu" "3" "12" "34" "pm") #:now-ms now)))
(newline)
