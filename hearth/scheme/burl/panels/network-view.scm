(define-module (burl panels network-view)
  #:pure
  #:use-module (hearth pure)
  #:use-module (hearth view)
  #:use-module (hearth components)
  #:export (network-view))

;; Passwords past this many characters are drawn as one line of bullets.
(define max-dots 32)

(define-component (link-button linked? action busy?)
  (icon-button (if linked? "link_off" "link") (if linked? "Disconnect" "Connect") action
               #:checked? linked? #:size 30 #:icon-size (if busy? 30 18) #:busy? busy?))

(define-component (network-row glyph linked? #:rest children)
  (row #:align "center" #:gap 8 #:min-height 36 #:shrink 0 #:enter 200
    (icon glyph #:tone (if linked? 'primary 'text-muted))
    children))

(define-component (ap-row glyph ssid secured? linked? supported? action busy?)
  (network-row glyph linked?
    (and secured? (icon "lock" #:size 13 #:tone 'text-muted))
    (text ssid #:tone (if linked? 'primary 'text) #:grow 1 #:min-width 0)
    (if supported?
        (link-button linked? action busy?)
        (caption "Saved profile required"))))

(define-component (ethernet-row name detail linked? action busy?)
  (network-row "cable" linked?
    (column #:grow 1 #:min-width 0
      (text name #:tone (if linked? 'primary 'text))
      (caption detail))
    (link-button linked? action busy?)))

(define (count-caption count noun)
  (caption (format #f "~a ~a~a available" count noun (if (= count 1) "" "s"))))

(define-component (password-prompt ssid length)
  (column #:gap 10 #:enter 200
    (heading (string-append "Wi-Fi password · " ssid))
    (row #:input 'password #:autofocus #t #:fill 'surface-raised #:radius 12 #:pad #(8 12 8 12)
         #:min-height 38 #:align "center" #:gap 3
      (if (> length max-dots)
          (text (make-string length #\•) #:overflow "clip" #:min-width 0)
          (each (index (iota length) #:key index)
            (row #:width 8 #:height 8 #:radius 4 #:fill 'text #:shrink 0 #:enter 150))))
    (row #:gap 8
      (small-pill "Backspace" 'password-backspace #:grow 1)
      (small-pill "Clear" 'password-clear #:grow 1))
    (row #:gap 8
      (small-pill "Cancel" 'password-cancel #:grow 1)
      (small-pill "Connect" 'password-submit #:tone 'primary #:grow 1))))

;; PASSWORD is (SSID LENGTH): the password itself never reaches a view.
;; WIFI is (ENABLED? RADIO-ACTION NETWORKS SCAN), SCAN being #f or (ACTION SCANNING?); NETWORKS are
;; (PATH . ARGUMENTS) of `ap-row', as WIRED are of `ethernet-row'.
(define-component (network-view #:key status password wifi wired)
  (panel-body 340
    (title "Network")
    (and status (caption status #:overflow "wrap"))
    (cond
     (password (apply password-prompt password))
     (wifi
      (match wifi
        ((enabled? radio networks scan)
         (column #:gap 10
           (column #:gap 6
             (toggle-row "Enabled" enabled? radio)
             (rule)
             (count-caption (length networks) "network")
             (and (pair? networks)
                  (scroll #:gap 2 #:max-height 300
                    (each (network networks #:key (first network))
                      (apply ap-row (cdr network)))))
             (match scan
               ((action scanning?)
                (small-pill (if scanning? "Scanning…" "Rescan networks") action #:glyph "wifi_find"
                        #:tone 'primary-soft #:busy? scanning?))
               (#f #f)))
           (rule)
           (column #:gap 6
             (count-caption (length wired) "device")
             (and (pair? wired)
                  (scroll #:gap 2 #:max-height 300
                    (each (device wired #:key (first device))
                      (apply ethernet-row (cdr device)))))))))))))
