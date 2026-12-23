(use-modules (hearth theme) (hearth panel) (burl frame))

;; Declared workers mirror each panel's panel-worker-specs.
(define panels
  '((audio audio bluetooth) (bluetooth bluetooth) (capture capture) (cheatsheet desktop)
    (dashboard upower media hyprland tasks weather) (disks system) (display display) (guix guix)
    (media media media-action) (network network) (notifications notifications)
    (power system upower) (reminders tasks desktop) (session desktop) (share)
    (syncthing syncthing) (tailscale tailscale) (tray tray) (wallpaper wallpaper) (workspace)))

;; One module serves every launcher mode; make-panel reads the mode from the name.
(define launcher-panels '(apps windows clipboard emoji))

(define (configure! root)
  (theme-load-json! (string-append root "/tokens.json"))
  (install-frame!)
  (for-each (lambda (entry)
              (define-panel (car entry)
                #:module (list 'burl 'panels (car entry))
                #:workers (cdr entry)))
            panels)
  (for-each (lambda (name)
              (define-panel name
                #:module '(burl panels launcher)
                #:workers '(desktop utilities)))
            launcher-panels))
