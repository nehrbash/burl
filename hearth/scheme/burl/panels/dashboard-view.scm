(define-module (burl panels dashboard-view)
  #:pure
  #:use-module (hearth pure)
  #:use-module (hearth view)
  #:use-module (hearth components)
  #:export (dashboard-page-view face-picker))

(define-component (face-button picture)
  (column #:width 104 #:height 104 #:shrink 0 #:align "center" #:justify "center"
    ;; Ordered below the ring, which a later sibling must paint over.
    (if picture
        (native `((kind . "image") (image . ,picture) (order . 0)) #:width 104 #:height 104)
        (icon "person_add" #:size 48 #:tone 'text-muted))
    (row #:at #(0 0) #:press 'face #:width 104 #:height 104 #:radius 52
         #:border (tint 'primary 0.5) #:hover (tint 'primary 0.18))))

;; RIM is the strength of the gold ring round it.
(define-component (transport glyph action rim)
  (row #:press action #:width 44 #:height 44 #:radius 22 #:shrink 0 #:ease 120
       #:border (tint 'primary rim) #:hover (tint 'primary 0.16)
       #:align "center" #:justify "center"
    (icon glyph #:size 24 #:tone (if action 'text (tint 'text 0.35)))))

;; DATE is (WEEKDAY DAY UPTIME), WEATHER (GLYPH SUMMARY) and TRACK
;; (TITLE ARTIST PLAYING? PREVIOUS? TOGGLE? NEXT?). BODY is the calendar's nodes.
(define-component (dashboard-page-view face date clock weather body track)
  (column #:min-height "100%" #:justify "between" #:gap 12 #:shrink 0
    (row #:gap 20 #:align "center" #:shrink 0
      (face-button face)
      (match date
        ((weekday day uptime)
         (column #:gap 4 #:grow 1
           (text weekday #:size 'extra-large #:tone 'primary)
           (text day #:size 'larger)
           (text uptime #:tone 'text-muted))))
      (match weather
        ((glyph summary)
         (column #:gap 4 #:align "end"
           (text clock #:size 'extra-large #:tone 'primary)
           (row #:gap 8 #:align "center"
             (and glyph
                  (row #:width 24 #:height 24 #:shrink 0 #:align "center" #:justify "center"
                    (icon glyph #:size 20 #:tone 'accent)))
             (text summary #:size 'larger))))))
    (divider (tint 'primary 0.35))
    (embed body)
    (divider (tint 'primary 0.35))
    (match track
      ((title artist playing? previous? toggle? next?)
       (row #:gap 16 #:align "center" #:shrink 0
         (column #:gap 4 #:grow 1
           (text title #:size 'large #:tone 'primary)
           (text artist #:size 'small))
         (transport "skip_previous" (and previous? '(transport "previous" previous)) 0.3)
         (transport (if playing? "pause" "play_arrow")
                    (and toggle? (list 'transport "play_pause" (if playing? 'pause 'play)))
                    0.6)
         (transport "skip_next" (and next? '(transport "next" next)) 0.3))))))

(define-component (face-tile kind name path picture)
  (column #:press (if (eq? kind 'directory) (list 'show path 0) (list 'choose path))
          #:width 150 #:height 134 #:shrink 0 #:radius 12 #:fill 'surface-raised
          #:hover 'primary-soft #:align "center" #:pad #(6 4 0 4) #:gap 6
    (if picture
        (image picture #:width 96 #:height 96)
        (row #:width 96 #:height 96 #:align "center" #:justify "center"
          (icon (if (eq? kind 'directory) "folder" "image") #:size 48 #:tone 'text-muted)))
    (text name #:size 'small #:max-width 142)))

;; TILES are (KIND NAME PATH PICTURE). UP, PREVIOUS and NEXT are actions or #f.
(define-component (face-picker directory up previous next tiles)
  (column #:gap 12 #:shrink 0
    (text "Select a profile picture" #:size 'large)
    (text directory #:tone 'text-muted)
    (row #:gap 8 #:shrink 0
      (pill "Up" up)
      (pill "Previous" previous)
      (pill "Next" next)
      (pill "Cancel" 'cancel))
    (if (null? tiles)
        (text "No folders or images here" #:tone 'text-muted)
        (row #:wrap #t #:gap 10
          (each (tile tiles #:key (third tile))
            (match tile
              ((kind name path picture) (face-tile kind name path picture))))))))
