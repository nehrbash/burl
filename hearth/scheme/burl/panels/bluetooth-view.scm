(define-module (burl panels bluetooth-view)
  #:pure
  #:use-module (hearth pure)
  #:use-module (hearth view)
  #:use-module (hearth components)
  #:export (bluetooth-view))

(define (request path verb . value)
  (list 'action path (cons (cons 'action verb)
                           (if (null? value) '() `((value . ,(car value)))))))

(define-component (adapter-section adapters discoverable? auto? idle?)
  (with-state ((page 0))
    (if (null? adapters)
        (caption "No Bluetooth adapters")
        (let* ((count (length adapters))
               (index (min page (- count 1))))
          (match (list-ref adapters index)
            ((path name powered? scanning? pairable?)
             (column #:gap 6
               (row #:align "center" #:gap 8
                 (caption (if (> count 1) (format #f "~a (~a/~a)" name (+ index 1) count) name)
                          #:grow 1)
                 (and (> count 1)
                      (icon-button "chevron_right" "Next adapter"
                                   (lambda () (set! page (modulo (+ index 1) count)) #t)
                                   #:size 28)))
               (toggle-row "Enabled" powered? (and idle? (request path "power" (not powered?))))
               (toggle-row "Discovering" scanning?
                        (and idle? (request path "discovery" (not scanning?))))
               (toggle-row "Discoverable" discoverable?
                        (list 'adapter "discoverable" (not discoverable?)))
               (toggle-row "Pairable" pairable? (list 'adapter "pairable" (not pairable?)))
               (toggle-row "Enable at startup" auto? 'autoenable))))))))

;; BUSY is the kind of the pending action on this device, or #f.
(define-component (device-row path name detail glyph connected? trusted? paired? busy idle?)
  (let ((act (lambda (verb . value) (and idle? (apply request path verb value)))))
    (row #:align "center" #:gap 4 #:min-height 40 #:enter 200
      (icon glyph #:tone (if connected? 'primary 'text-muted))
      (column #:grow 1 #:min-width 0 #:pad #(0 6 0 6)
        (text name #:tone (if connected? 'primary 'text))
        (caption detail))
      (icon-button (if connected? "link_off" "link") (if connected? "Disconnect" "Connect")
                   (act (if connected? "disconnect" "connect"))
                   #:size 30 #:checked? connected?
                   #:icon-size (if (member busy '("connect" "disconnect")) 30 18)
                   #:busy? (and (member busy '("connect" "disconnect")) #t))
      (and (not paired?)
           (icon-button "add" "Pair" (act "pair") #:size 30 #:busy? (equal? busy "pair")
                        #:icon-size (if (equal? busy "pair") 30 18)))
      (icon-button (if trusted? "bookmark" "bookmark_add") (if trusted? "Stop trusting" "Trust")
                   (act "trust" (not trusted?)) #:size 30 #:tone (if trusted? 'primary 'text-muted))
      (icon-button "delete" "Remove" (act "remove") #:size 30))))

(define keypads
  '("abcdefghijklmnopqrstuvwxyz0123456789"
    "ABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789"
    " !\"#$%&'()*+,-./:;<=>?@[\\]^_`{|}~"))

;; ENTERED is the length of the code typed so far, or #f when none is asked for.
(define-component (pairing-prompt kind name address detail entered)
  (with-state ((page 0))
    (column #:gap 10
      (heading (string-append "Pairing: " kind))
      (column #:gap 2
        (text name)
        (and address (caption address)))
      (text detail #:overflow "wrap")
      (and entered
           (list
            (column #:pad #(8 12 8 12) #:fill 'surface-raised #:radius 12
              (text "Entered: " (make-string entered #\*)))
            (row #:gap 4 #:wrap #t #:justify "center"
              (each (char (string->list (if (equal? kind "passkey") "0123456789"
                                            (list-ref keypads page)))
                          #:key (string char))
                (small-pill (if (char=? char #\space) "Space" (string char)) (list 'char char)
                          #:min-width 34)))
            (row #:gap 6 #:wrap #t #:justify "center"
              (and (not (equal? kind "passkey"))
                   (small-pill "abc / ABC / #" (lambda () (set! page (modulo (+ page 1) 3)) #t)))
              (small-pill "Clear" 'clear)
              (small-pill "Backspace" 'backspace))))
      (row #:gap 8
        (small-pill "Reject" 'reject #:grow 1 #:basis 0)
        (small-pill (if entered "Submit code" "Accept") 'reply #:tone 'primary #:grow 1 #:basis 0))
      (caption "Pair only with a device you recognize. Prompts expire." #:overflow "wrap"))))

(define-component (bluetooth-view status prompt adapters discoverable? auto? devices pending?)
  (panel-body 360
    (title "Bluetooth")
    (and status (caption status #:overflow "wrap"))
    (if prompt
        (apply pairing-prompt prompt)
        (let ((total (length devices))
              (connected (count (lambda (device) (list-ref device 4)) devices)))
          (column #:gap 10
            (adapter-section adapters discoverable? auto? (not pending?))
            (rule)
            (column #:gap 4
              (caption (format #f "~a device~a available~a" total (if (= total 1) "" "s")
                               (if (> connected 0) (format #f " (~a connected)" connected) "")))
              (if (null? devices)
                  (caption "Turn on Discovering to find devices." #:overflow "wrap")
                  (scroll #:gap 2 #:max-height 300
                    (each (device devices #:key (car device))
                      (apply device-row (append device (list (not pending?))))))))
            (and pending? (small-pill "Cancel action" 'cancel #:glyph "close")))))))
