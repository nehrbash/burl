(define-module (burl panels disks-view)
  #:pure
  #:use-module (hearth pure)
  #:use-module (hearth view)
  #:use-module (burl components)
  #:export (disks-view))

(define-component (disk-card id label detail failure ejecting?)
  (column #:gap 4
    (row #:align "center" #:gap 8
      (row #:press (list 'open id) #:focus (tint 'primary 0.20) #:radius 12
           #:align "center" #:gap 12 #:pad #(6 8 6 8) #:grow 1
        (icon "usb" #:size 20)
        (column #:grow 1
          (text label)
          (caption detail)))
      (icon-button "eject" "Eject" (and (not ejecting?) (list 'eject id)) #:fill 'surface-raised))
    (and failure (caption failure #:tone 'danger #:overflow "wrap"))))

;; DISKS are (DEVICE LABEL DETAIL FAILURE). LOST tells of a drive that is no longer among them.
(define-component (disks-view status lost disks ejecting?)
  (popout 300
    (title "Removable media")
    (caption (or lost status) #:tone (if lost 'danger 'text-muted) #:overflow "wrap")
    (column #:gap 6
      (each (disk disks #:key (first disk))
        (match disk
          ((id label detail failure) (disk-card id label detail failure ejecting?)))))))
