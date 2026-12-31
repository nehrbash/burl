(define-module (burl panels guix-view)
  #:pure
  #:use-module (hearth pure)
  #:use-module (hearth view)
  #:use-module (hearth components)
  #:export (guix-view))

(define-component (label name) (heading name #:size 'large #:tone 'text-muted))

(define-component (info-row title detail state tone #:key (pad #(6 12 6 12)))
  (card #:pad pad
    (labelled title detail)
    (text state #:tone tone)))

(define-component (action-card id label confirms? asking? enabled?)
  (card #:tone (if asking? 'primary-soft 'surface-raised)
    (text label #:size 'large #:grow 1)
    (pill (if confirms? "Choose…" "Run") (and enabled? (list 'run id))
          #:tone 'primary-soft #:size 'larger)))

(define-component (output lines)
  (column #:gap 2 #:pad 12 #:min-height 40 #:fill 'surface-raised #:radius 14
    (map (lambda (line) (text line #:size 'small #:tone 'text-muted)) lines)))

;; CHANNELS are (NAME STATE DETAIL LABEL), ACTIONS (ID LABEL CONFIRMS?) and PACKAGES
;; (NAME LOCATION VERSION INSTALLED?). CONFIRMING is an action's id, gc or #f.
(define-component (guix-view #:key status channels checking? actions confirming running? busy?
                             store lines query packages note)
  (let ((idle? (not (or busy? confirming))))
    (column #:width 652 #:pad 26 #:gap 12
      (row #:align "center" #:gap 12
        (column #:grow 1 #:gap 4
          (text "Guix" #:size 'extra-large)
          (text status #:size 'larger #:tone 'text-muted))
        (and running? (pill "Cancel" (and (not confirming) 'cancel) #:size 'larger)))
      (scroll #:gap 8 #:max-height 640
        (label "Channels")
        (each (channel channels #:key (first channel))
          (match channel
            ((name state detail label)
             (info-row name detail label (if (eq? state 'behind) 'danger 'text-muted)))))
        (pill (if checking? "Checking…" "Check upstream") (and (not checking?) 'check))
        (label "Rebuild")
        (each (action actions #:key (first action))
          (match action
            ((id label confirms?) (action-card id label confirms? (equal? id confirming) idle?))))
        (label "Store")
        (card
          (text store #:overflow "wrap" #:grow 1)
          (pill "Collect garbage" (and idle? 'gc) #:tone 'primary-soft))
        (label "Output")
        (output lines)
        (label "Packages")
        (card #:input 'search #:shrink 0
          (if (string-null? query)
              (text "Search packages" #:size 'larger #:tone 'text-muted)
              (text query #:size 'larger)))
        (map (match-lambda
               ((name location version installed?)
                (info-row name location version (if installed? 'primary 'text-muted) #:pad #(4 12 4 12))))
             packages)
        (and note (text note #:tone 'text-muted)))
      (and confirming
           (confirmation (if (eq? confirming 'gc)
                             "Collect garbage now?"
                             (format #f "~a now?" (match (assoc confirming actions)
                                                    ((_ label _) label)
                                                    (_ confirming))))
                         "This runs in the background." 'confirm 'dismiss)))))
