(use-modules (hearth theme) (hearth panel) (burl frame) (burl scheme-watch) (burl tokens))

;; Declared workers serve only panels whose module has no panel-worker-specs.
(define panels
  '((audio audio bluetooth) (bluetooth bluetooth) (calendar) (capture capture)
    (cheatsheet desktop) (clockin) (dashboard) (disks system) (display display) (guix guix)
    (kblayout) (media) (network network) (notifications notifications) (power system upower)
    (reminders) (session system) (settings) (share previews) (sidebar) (switcher previews)
    (syncthing syncthing) (tailscale tailscale) (tasks) (tray tray) (utilities session capture)
    (wallpaper wallpaper) (weather) (windowinfo previews) (workspace) (canopy previews)))

;; One module serves every launcher mode; make-panel reads the mode from the name.
(define launcher-panels '(apps windows clipboard emoji))
(define picker-panels
  '(areapicker areapicker-freeze areapicker-clip areapicker-freeze-clip))

(define (configure! root)
  (install-tokens! root)
  (let ((watch (make-scheme-watch)))
    (theme-watch-set! (lambda (now) (scheme-watch-poll! watch now))))
  (install-frame!)
  (for-each (lambda (entry)
              (define-panel (car entry)
                #:module (list 'burl 'panels (car entry))
                #:workers (cdr entry)))
            panels)
  (for-each (lambda (name)
              (define-panel name
                #:module '(burl panels launcher)
                #:workers '(launcher)))
            launcher-panels)
  (for-each (lambda (name)
              (define-panel name #:module '(burl region) #:workers '(capture)))
            picker-panels)
  (define-panel 'focustimer #:module '(burl panels reminders)))
