(use-modules (settings-driver) (json))

;; The page wraps the display panel.
(define page (load-page 'monitors))
(define model (make-page page))
(define mode '((width . 1920) (height . 1080) (refresh_hz . 60)))
(define config
  `((identity . "desc:Example") (enabled . #t) (mode . ,mode) (x . 0) (y . 0)
    (scale . 1.0) (transform . 0) (vrr . 2) (bit_depth . 8)))
(define envelope
  `((version . 1) (service . "display") (status . "available") (observed_at_ms . 1)
    (error . null)
    (state . ((owner . "test") (generation . 1) (config_fingerprint . 1) (config_error . null)
              (preview_deadline_ms . null)
              (monitors . ,(vector `((identity . "desc:Example") (name . "DP-1")
                                     (description . "Example") (config . ,config)
                                     (available_modes . ,(vector mode))
                                     (brightness . ((adapter . ((kind . "ddc") (bus . 4)))
                                                    (percent . 40) (error . null))))))))))
((page 'page-message!) model "display" (json-string->scm (scm->json-string envelope)) send!)

(check (key-of (nodes page model) "DP-1") "arrangement canvas is embedded")
(press! page model "VRR: fullscreen")
(check (key-of (nodes page model) "Apply") "the VRR policy is applied like other edits")

(define (escape!)
  ((page 'page-input!) model '((key . "shell") (event . "keypress") (name . "Escape")) send!))
(press! page model "Choose")
(check (escape!) "Escape is taken while the mode list is open")
(check (key-of (nodes page model) "Choose") "Escape closes the mode list")
(check (not (escape!)) "and is left to the shell otherwise")

(display "Monitors page tests passed\n")
