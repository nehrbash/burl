(define-module (burl panels power-view)
  #:pure
  #:use-module (hearth pure)
  #:use-module (hearth view)
  #:use-module (hearth components)
  #:export (power-view))

(define profiles
  '(("power-saver" "Power saver" "energy_savings_leaf")
    ("balanced" "Balanced" "balance")
    ("performance" "Performance" "rocket_launch")))

(define size 40)
(define gap 24)

(define-component (profile-switch current available)
  (let ((index (list-index (lambda (profile) (equal? current (first profile))) profiles)))
    (row #:gap gap #:pad 4 #:align "center" #:self "center" #:fill 'surface-raised #:radius 999
      ;; Slides behind the profile that becomes current.
      (and index
           (row #:at (vector (+ 4 (* index (+ size gap))) 4) #:glide 250
                #:width size #:height size #:fill 'primary #:radius 999))
      (map (match-lambda
             ((name label glyph)
              (icon-button glyph label (and (member name available) (list 'profile name))
                           #:checked? (equal? name current) #:size size #:icon-size 22)))
           profiles))))

(define-component (power-view #:key battery degraded current available status failure)
  (panel-body 260 #:gap 12
    (column #:gap 4 (map (lambda (line) (text line)) battery))
    (and degraded (notice "Performance degraded" (string-append "Reason: " degraded)))
    (profile-switch current available)
    (caption (or status
                 (format #f "Power profile: ~a"
                         (match (assoc current profiles) ((_ label _) label) (_ "Unknown"))))
             #:self "center")
    (and failure (caption failure #:tone 'danger #:overflow "wrap"))))
