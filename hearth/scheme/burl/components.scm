(define-module (burl components)
  #:pure
  #:use-module (hearth pure)
  #:use-module (hearth view)
  #:export (pill card labelled heading confirmation))

;; What Burl's panels are built from, in the language of Hearth's docs/view.md.

;; A button; without an ACTION it is shown disabled.
(define-component (pill label action #:key (tone 'surface-raised) (size 'normal))
  (row #:press action #:fill tone #:hover tone #:focus 'accent #:lift (and action 1)
       #:radius 999 #:pad #(8 16 8 16) #:align "center" #:justify "center" #:shrink 0
    (text label #:size size #:focus 'background
          #:tone (case tone
                   ((primary) 'on-primary)
                   ((danger) 'on-danger)
                   (else (if action 'text 'text-muted))))))

(define-component (card #:key (tone 'surface-raised) (pad #(8 12 8 12)) edit #:rest children)
  (row #:align "center" #:gap 12 #:pad pad #:fill tone #:radius 14 #:edit edit
    children))

(define-component (labelled title detail)
  (column #:grow 1
    (text title #:size 'larger)
    (text detail #:size 'small #:tone 'text-muted)))

(define-component (heading title)
  (text title #:size 'large #:tone 'text-muted))

(define-component (confirmation question detail confirm cancel)
  (overlay #:fill 'scrim #:radius 14
    (column #:width 440 #:pad 24 #:gap 12 #:fill 'surface-raised #:radius 14
      (text question #:size 'extra-large #:overflow "wrap")
      (text detail #:size 'larger #:tone 'text-muted #:overflow "wrap")
      (row #:gap 12
        (pill "Confirm" confirm #:tone 'primary #:size 'larger #:grow 1)
        (pill "Cancel" cancel #:tone 'surface #:size 'larger #:grow 1)))))
