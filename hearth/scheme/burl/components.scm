(define-module (burl components)
  #:pure
  #:use-module (hearth pure)
  #:use-module (hearth view)
  #:use-module (burl icons)
  #:export (pill card labelled heading confirmation popout title caption icon icon-button))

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

;;; Popouts

;; The frame draws its corner stars 16 to 20 px in, so content starts past them.
(define-component (popout width #:key (gap 8) #:rest children)
  (column #:width width #:pad 24 #:gap gap children))

(define-component (title label) (text label #:size 'large))

(define-component (caption label #:key (tone 'text-muted) (overflow "ellipsis"))
  (text label #:size 'smaller #:tone tone #:overflow overflow))

(define-component (icon name #:key (size 18) (tone 'text))
  (text (icon-text name) #:family (icon-family #f) #:size size #:tone tone #:shrink 0))

;; LABEL says what the button does. FILL is what it stands on, if anything.
(define-component (icon-button name label action #:key checked? fill (size 32) (icon-size 18))
  (row #:press action #:tip label #:width size #:height size #:radius (/ size 2) #:shrink 0
       #:align "center" #:justify "center"
       #:fill fill #:border (and fill (tint 'primary 0.28)) #:focus (if fill 'primary-soft (tint 'primary 0.20))
    (icon name #:size icon-size
          #:tone (cond (checked? 'on-primary) (action 'text) (else 'text-muted)))))
