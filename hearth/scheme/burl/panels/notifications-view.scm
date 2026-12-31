(define-module (burl panels notifications-view)
  #:pure
  #:use-module (hearth pure)
  #:use-module (hearth view)
  #:export (chip full-body popups-view group-card))

;; A NOTE is (APP SUMMARY TIME PREVIEW BODY ACTIONS URGENCY ART): PREVIEW is BODY without markup,
;; ACTIONS a list of (KEY . LABEL).  ART is (PICTURE ICON GLYPH FAMILY), the first two or #f.

(define-component (chip action #:key glyph label tip (tone 'primary-soft) (size 'normal)
                        (pad #(4 10 4 10)))
  (let ((ink (cond ((eq? tone 'primary) 'on-primary)
                   ((eq? tone 'danger) 'on-danger)
                   (action 'text)
                   (else 'text-muted))))
    (row #:press action #:tip tip #:fill tone #:hover tone #:focus 'accent #:lift (and action 1)
         #:radius 999 #:pad pad #:align "center" #:justify "center" #:shrink 0
      (and glyph (icon glyph #:size 14 #:tone ink #:focus 'background))
      (and label (text label #:size size #:tone ink #:focus 'background)))))

(define-component (art-slot art urgency)
  (match art
    ((picture badge glyph family)
     (let ((back (case urgency ((2) 'danger) ((0) 'surface-raised) (else 'primary-soft))))
       (row #:width 42 #:height 42 #:shrink 0 #:self "start" #:radius 21
            #:fill (and (not picture) back) #:align "center" #:justify "center"
         (cond (picture
                (list (image picture #:at #(0 0) #:width 42 #:height 42)
                      ;; A native disc, so that it stacks above the picture.
                      (and badge (native '((kind . "rect") (radius . 10)) #:tone back
                                         #:at #(22 22) #:width 20 #:height 20))
                      (and badge (image badge #:at #(26 26) #:width 12 #:height 12))))
               (badge (image badge #:width 25 #:height 25))
               (else (text glyph #:size 20 #:family family
                           #:tone (if (eqv? urgency 2) 'on-danger 'text)))))))))

(define-component (full-body body #:key (size 12) (tone 'text-muted))
  (native `((kind . "document") (format . "notification")
            (markup . ,(substring body 0 (min 4096 (string-length body))))
            (font_size . ,size) (input . #t))
          #:tone tone))

(define-component (action-row id actions copied? urgent?)
  (let ((tone (if urgent? 'surface 'primary-soft)))
    (row #:gap 4 #:wrap #t
      (chip (list 'close id) #:glyph "close" #:tip "Dismiss" #:tone tone)
      (each (action actions #:key (car action))
        (chip (list 'invoke id (car action)) #:label (cdr action) #:tone tone #:grow 1))
      (chip (list 'copy id) #:glyph (if copied? "inventory" "content_copy")
            #:tip (if copied? "Copied" "Copy text") #:tone tone))))

(define-component (toast id note expanded? copied?)
  (match note
    ((app summary time preview body actions urgency art)
     (let ((urgent? (eqv? urgency 2)))
       (row #:input (list 'card id) #:fill (if urgent? 'primary-soft 'surface)
            #:border (tint 'primary 0.45) #:radius 17 #:pad 12 #:gap 6 #:shrink 0
            #:enter 270 #:leave 270 #:glide 270
         (column #:width 2 #:shrink 0 #:radius 1 #:fill (if urgent? 'danger 'primary))
         (row #:gap 12 #:grow 1 #:min-width 0
           (art-slot art urgency)
           (column #:grow 1 #:min-width 0 #:gap 4
             (and expanded? (text app #:size 'smaller #:tone 'text-muted))
             (row #:gap 8 #:align "center"
               (text summary #:size 14 #:min-width 0 #:overflow (if expanded? "wrap" "ellipsis"))
               (text (string-append "• " time) #:size 'smaller #:tone 'text-muted #:shrink 0)
               (spacer)
               (chip (list 'toggle id) #:glyph (if expanded? "expand_less" "expand_more")
                     #:tip (if expanded? "Show less" "Show more")
                     #:tone (if urgent? 'surface 'primary-soft)))
             (cond ((string-null? preview) #f)
                   (expanded? (full-body body))
                   (else (text preview #:size 'smaller #:tone 'text-muted)))
             (and expanded? (action-row id actions copied? urgent?)))))))))

;; CARDS are (ID NOTE EXPANDED? COPIED?); EXTRA counts those left out.
(define-component (popups-view cards extra)
  (column #:width 400 #:gap 12
    (each (card cards #:key (first card))
      (match card
        ((id note expanded? copied?) (toast id note expanded? copied?))))
    (and (positive? extra) (text "+" extra " more" #:tone 'text-muted))))

;; An ITEM is (KEY ID NOTE COPIED?).
(define-component (item id note open? copied?)
  (match note
    ((_ summary time preview body actions urgency _)
     (let ((urgent? (eqv? urgency 2)))
       (if open?
           (column #:input (list 'item id) #:pad 12 #:gap 6 #:radius 12
                   #:fill (if urgent? 'primary-soft 'surface)
             (row #:gap 8 #:align "start"
               (text summary #:overflow "wrap" #:grow 1 #:min-width 0)
               (text time #:size 'smaller #:tone 'text-muted #:shrink 0))
             (full-body (if (string-null? preview) "No body here! :/" body))
             (action-row id actions copied? urgent?))
           (row #:input (list 'item id) #:gap 8
             (text summary #:tone (if urgent? 'danger 'text) #:shrink 0 #:max-width "60%")
             (text preview #:tone 'text-muted #:grow 1 #:min-width 0)))))))

;; ART is (SPEC URGENCY) of the picture the group shows; LATEST, its newest item's time.
(define-component (group-card app count urgent? latest art open? items)
  (row #:input (list 'group app) #:pad 12 #:gap 12 #:fill 'surface-raised #:radius 16 #:shrink 0
       #:enter 220 #:leave 220 #:glide 220
    (art-slot (first art) (second art))
    (column #:grow 1 #:min-width 0 #:gap (if open? 6 2)
      (row #:gap 8 #:align "center"
        (text app #:size 'smaller #:tone 'text-muted #:grow 1 #:min-width 0)
        (text latest #:size 'smaller #:tone 'text-muted)
        (chip (list 'toggle app) #:label (string-append (number->string count) (if open? " ▴" " ▾"))
              #:tone (if urgent? 'danger 'primary-soft) #:size 'smaller #:pad #(2 10 2 10)))
      (each (entry items #:key (first entry))
        (match entry
          ((_ id note copied?) (item id note open? copied?)))))))
