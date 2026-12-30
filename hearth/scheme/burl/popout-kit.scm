(define-module (burl popout-kit)
  #:use-module (burl icons)
  #:use-module ((burl list-motion) #:select (faded))
  #:use-module (burl motion)
  #:use-module (burl ornament)
  #:use-module (hearth controls)
  #:use-module (hearth theme)
  #:use-module (hearth ui)
  #:use-module (srfi srfi-1)
  #:use-module (srfi srfi-9)
  #:export (tint off-track off-thumb with-tip
            pk-popout pk-icon pk-layer pk-box pk-icon-button pk-button pk-switch
            pk-toggle-row pk-radio pk-radio-row pk-title pk-heading pk-caption pk-divider
            pk-slider pk-slider-of pk-slider-input
            pk-motion? pk-capabilities! pk-shaders? pk-spinner
            make-arrivals pk-arrive! pk-arrivals-settle! pk-arriving))

;; The frame draws its corner stars 16 to 20 px in, so content starts past them.
(define popout-padding 24)

(define (tint name opacity)
  (let ((color (theme-color name)))
    (vector (vector-ref color 0) (vector-ref color 1) (vector-ref color 2) opacity)))

;; The primary colour at OPACITY over the surface, as one opaque colour.
(define (primary-wash opacity)
  (list->vector (map (lambda (under over) (+ (* under (- 1 opacity)) (* over opacity)))
                     (vector->list (theme-color 'surface))
                     (vector->list (theme-color 'primary)))))

;; A switched-off toggle keeps the scheme's hue: many schemes' surfaces are grey.
(define (off-track) (primary-wash 0.06))
(define* (off-thumb #:optional (enabled? #t)) (primary-wash (if enabled? 0.45 0.15)))

;;; Motion

(define (pk-motion?) (and (ambience? 'grow) (not (motion-paused?))))

;; A shader node is rejected by a renderer without a shader root, so it is opt-in.
(define shaders? #f)
(define (pk-shaders?) shaders?)
(define (pk-capabilities! capabilities)
  (set! shaders? (and (member "shader" capabilities) #t)))

;; A turning arc filling its container; a still ring without shaders.
(define* (pk-spinner key #:optional (color (theme-color 'primary)))
  (let ((place '(layout . ((position . "absolute") (left . 0) (top . 0) (right . 0) (bottom . 0)))))
    (list
     (if shaders?
         `((key . ,key) (kind . "shader") (order . 3) ,place
           (shader . ((name . "popout-spinner.wgsl") (params . ,color)
                      (fps . ,(if (pk-motion?) 30 0)))))
         `((key . ,key) (kind . "rect") (order . 3) (radius . 999) (color . ,(tint 'primary 0.0))
           (border . ((width . 2) (color . ,color))) ,place)))))

;; The keys of a list as last drawn, and whether some still have to come in.
(define-record-type <arrivals>
  (%make-arrivals known entering)
  arrivals?
  (known known set-known!)
  (entering entering set-entering!))

;; With SHOWN? the first list is there at once instead of coming in.
(define* (make-arrivals #:key shown?) (%make-arrivals (if shown? #f '()) '()))

;; KEYS is what is about to be drawn; returns those still to come in.  A host that
;; never settles passes no TRACKER, and everything is simply there.
(define (pk-arrive! tracker keys)
  (if (not tracker)
      '()
      (begin
        (set-entering! tracker
                       (if (and (known tracker) (pk-motion?))
                           (filter (lambda (key)
                                     (or (member key (entering tracker))
                                         (not (member key (known tracker)))))
                                   keys)
                           '()))
        (set-known! tracker keys)
        (entering tracker))))

;; #t when something was waiting and the scene has to be drawn again.
(define (pk-arrivals-settle! tracker)
  (and tracker
       (pair? (entering tracker))
       (begin (set-entering! tracker '()) #t)))

;; NODES, whose first is the group holding the rest, held faded and low while AWAY?.
;; The renderer's transitions bring them in once drawn without it.  With FROM they
;; grow from that scale instead.  A ROW?, whose key must be its item's own, also
;; glides to a new place and fades where it was once it is no longer drawn.
(define* (pk-arriving nodes away? #:key from row?)
  (let ((nodes (if away? (faded nodes #t 0) nodes))
        (row? (and row? (pk-motion?))))
    (cons (append (cond (away? (if from
                                   `((scale . ,from) (transitions . ((scale . 0))))
                                   '((offset . #(0 8)) (transitions . ((offset . 0))))))
                        (from '((transitions . ((scale . 220) (easing . "out_back")))))
                        (row? '((transitions . ((place . 180) (easing . "out_cubic")))))
                        (else '()))
                  (if row? '((leave . 150)) '())
                  (car nodes))
          (cdr nodes))))

;;; Controls

;; A popout card WIDTH wide and as tall as its CHILDREN. NAME prefixes its keys;
;; FOCUS? #f leaves keyboard focus to one of the children.
(define* (pk-popout name width children #:key (focus? #t) (gap 8))
  (let ((panel (string-append name "-panel")))
    (list->vector
     (append
      (if focus?
          `(((key . ,(string-append name "-focus")) (parent . ,panel) (kind . "rect")
             (bounds . #(0 0 1 1)) (color . ,(tint 'surface 0.0)) (input . #t)
             (autofocus . #t)))
          '())
      (apply layout-column panel `((width . ,width) (padding . ,popout-padding) (gap . ,gap))
             children)))))

(define* (pk-icon key name #:key (size 18) (color (theme-color 'text)))
  (let ((glyph (false-if-exception (icon-text name))))
    (list `((key . ,key) (kind . "text") (order . 1) (text . ,(or glyph ""))
            (font_family . ,(icon-family #f)) (font_size . ,size) (color . ,color)
            (layout . ((shrink . 0)))))))

;; NODES with TEXT as the hover label of the input node KEY.  TEXT is #f for a control
;; that something beside it already names; a disabled one takes no pointer.
(define (with-tip key text nodes)
  (map (lambda (node)
         (if (and text (equal? (assq-ref node 'key) key) (eq? #t (assq-ref node 'input)))
             (append node
                     `((tooltip . ((text . ,text) (color . ,(theme-color 'text))
                                   (background . ,(theme-color 'background))
                                   ,(brass-border 0.45) (radius . 8)
                                   (font_size . ,(theme-font-size 'smaller))))))
             node))
       nodes))

;; The input node of a control: hover styles reach only the node under the
;; pointer, so a translucent overlay carries them above the content.
(define* (pk-layer key #:key (enabled? #t) (radius 999))
  (list `((key . ,key) (kind . "rect") (order . 5) (radius . ,radius)
          (color . ,(tint 'text 0.0)) (input . ,(and enabled? #t)) (input_role . "button")
          (transitions . ((color . 120)))
          ,@(if enabled?
                `((states . ((hover . ((color . ,(tint 'text 0.05))))
                             (pressed . ((color . ,(tint 'text 0.10))))
                             (focus . ((color . ,(tint 'primary 0.20)))))))
                '())
          (layout . ((position . "absolute") (left . 0) (top . 0) (right . 0) (bottom . 0))))))

;; A laid-out group "KEY-box" holding CHILDREN, keyed so that KEY stays the input node's.
(define (pk-box key style . children)
  (apply layout-row (string-append key "-box") style children))

;; A brass hairline round a control.
(define (trim key radius)
  (list `((key . ,key) (kind . "rect") (order . -1) (radius . ,radius)
          (color . ,(tint 'primary 0.0)) ,(brass-border 0.28)
          (layout . ((position . "absolute") (left . 0) (top . 0) (right . 0) (bottom . 0))))))

;; LABEL says what the button does; see `with-tip'.
(define* (pk-icon-button key name label #:key (enabled? #t) (checked? #f) (tonal? #f)
                         (size 32) (icon-size 18) (color #f) (fill? #t) (busy? #f))
  (with-tip key label
   (pk-box key `((align . "center") (justify . "center") (width . ,size) (height . ,size)
                (shrink . 0))
    (and fill? (or checked? tonal?)
         (layout-fill (string-append key "-bg")
                      (theme-color (if checked? 'primary 'surface-raised)) #:radius (/ size 2)))
    (and fill? tonal? (not checked?) (trim (string-append key "-trim") (/ size 2)))
    ;; The glyph stays while busy, so a click in flight still names the same control.
    (pk-icon (string-append key "-icon") name #:size icon-size
             #:color (let ((ink (cond (checked? 'on-primary)
                                      ((not enabled?) 'text-muted)
                                      (color color)
                                      (else 'text))))
                       (if busy? (tint ink 0.0) (theme-color ink))))
    (and busy? (pk-spinner (string-append key "-spinner")
                           (theme-color (if checked? 'on-primary 'primary))))
    (pk-layer key #:enabled? enabled?))))

;; STYLE is 'tonal, 'primary, 'plain or 'danger.
(define* (pk-button key label #:key (icon #f) (style 'plain) (enabled? #t) (layout '())
                    (text-size (control-font 'normal)) (busy? #f))
  (let ((ink (theme-color (cond ((not enabled?) 'text-muted)
                                ((eq? style 'primary) 'on-primary)
                                ((eq? style 'danger) 'on-danger)
                                (else 'text)))))
    (apply pk-box key `((align . "center") (justify . "center") (gap . 8) (min_height . 32)
                        (padding . #(6 14 6 14)) (shrink . 0) ,@layout)
           (list
            (layout-fill (string-append key "-bg")
                         (theme-color (case style
                                        ((tonal) 'primary-soft)
                                        ((primary) 'primary)
                                        ((danger) 'danger)
                                        (else 'surface-raised)))
                         #:radius 999)
            (and (memq style '(plain tonal)) (trim (string-append key "-trim") 999))
            (and icon
                 (pk-box (string-append key "-glyph")
                         '((align . "center") (justify . "center") (width . 16) (height . 16)
                           (shrink . 0))
                   (pk-icon (string-append key "-icon") icon #:size 16
                            #:color (if busy? (tint 'text 0.0) ink))
                   (and busy? (pk-spinner (string-append key "-spinner")))))
            (layout-text (string-append key "-text") label #:size text-size #:color ink)
            (pk-layer key #:enabled? enabled?)))))

(define* (pk-switch key on? #:key (enabled? #t))
  (define ms (if (pk-motion?) 150 0))
  (pk-box key '((width . 44) (height . 24) (shrink . 0))
    (list `((key . ,(string-append key "-track")) (kind . "rect") (order . -1) (radius . 12)
            (color . ,(if on? (theme-color 'primary) (off-track)))
            (transitions . ((color . ,ms)))
            ,@(if on? '() (list (brass-border 0.4)))
            (layout . ((position . "absolute") (left . 0) (top . 0) (right . 0) (bottom . 0)))))
    (list `((key . ,(string-append key "-thumb")) (kind . "rect") (order . 1) (radius . 9)
            (color . ,(if on? (theme-color 'on-primary) (off-thumb enabled?)))
            (offset . ,(vector (if on? 20 0) 0))
            (transitions . ((offset . ,ms) (color . ,ms)))
            (layout . ((position . "absolute") (left . 3) (top . 3) (width . 18) (height . 18)))))
    (pk-layer key #:enabled? enabled?)))

(define* (pk-toggle-row key label on? #:key (enabled? #t))
  (layout-row (string-append key "-row") '((align . "center") (gap . 12) (min_height . 28))
    (layout-text (string-append key "-label") label #:style '((grow . 1) (shrink . 1)))
    (pk-switch key on? #:enabled? enabled?)))

(define (pk-radio key checked?)
  (layout-row (string-append key "-radio") '((align . "center") (justify . "center")
                                             (width . 18) (height . 18) (shrink . 0))
    (list `((key . ,(string-append key "-ring")) (kind . "rect") (order . -1) (radius . 9)
            (color . ,(tint 'primary 0.0))
            (border . ((width . 2) (color . ,(theme-color (if checked? 'primary 'text-muted)))))
            (layout . ((position . "absolute") (left . 0) (top . 0) (right . 0) (bottom . 0)))))
    (and checked?
         (list `((key . ,(string-append key "-dot")) (kind . "rect") (radius . 4)
                 (color . ,(theme-color 'primary)) (layout . ((width . 8) (height . 8))))))))

(define* (pk-radio-row key label checked? #:key (enabled? #t) (note #f))
  (pk-box key '((align . "center") (gap . 10) (padding . #(5 8 5 8)) (min_height . 30)
                (grow . 1) (shrink . 1))
    (pk-radio key checked?)
    (layout-column (string-append key "-labels") '((grow . 1) (shrink . 1))
      (layout-text (string-append key "-text") label)
      (and note (pk-caption (string-append key "-note") note)))
    (pk-layer key #:enabled? enabled? #:radius 10)))

(define* (pk-title key text #:key (style '()))
  (layout-text key text #:size (control-font 'large) #:style style))

(define* (pk-heading key text #:key (style '()))
  (layout-text key text #:size (control-font 'larger) #:style style))

(define* (pk-caption key text #:key (color (theme-color 'text-muted)) (overflow "ellipsis")
                     (style '()))
  (layout-text key text #:size (control-font 'smaller) #:color color #:overflow overflow
               #:style style))

(define (pk-divider key)
  (let ((line (lambda (suffix)
                (list `((key . ,(string-append key suffix)) (kind . "rect")
                        (color . ,(tint 'primary 0.24))
                        (layout . ((height . 1) (grow . 1) (shrink . 1) (basis . 0))))))))
    (layout-row key '((height . 7) (shrink . 0) (self . "stretch") (align . "center") (gap . 7))
      (line "-left")
      (list `((key . ,(string-append key "-gem")) (kind . "path") (color . ,(tint 'primary 0.6))
              (bounds . #(0 0 7 7))
              (path . ((commands . #(#("M" 3.5 0) #("L" 7 3.5) #("L" 3.5 7) #("L" 0 3.5) #("Z")))
                       (fill . #t)))
              (layout . ((width . 7) (height . 7) (shrink . 0)))))
      (line "-right"))))

;;; Sliders

(define slider-suffix "-slide")

(define* (pk-slider key width fraction #:key (enabled? #t))
  (define (bar suffix left top w h color order)
    (list `((key . ,(string-append key suffix)) (kind . "rect") (order . ,order)
            (radius . ,(/ (min w h) 2)) (color . ,color)
            (layout . ((position . "absolute") (left . ,left) (top . ,top)
                       (width . ,w) (height . ,h))))))
  (let ((filled (* width (max 0 (min 1 fraction)))))
    (apply pk-box key `((width . ,width) (height . 24) (shrink . 0))
           (bar "-track" 0 8 width 8 (theme-color 'surface-raised) 0)
           (bar "-fill" 0 8 (max 0.1 filled) 8
                (theme-color (if enabled? 'primary 'text-muted)) 1)
           (bar "-handle" (max 0 (min (- width 4) (- filled 2))) 2 4 20
                (theme-color (if enabled? 'primary 'text-muted)) 2)
           (if enabled?
               (list (list `((key . ,(string-append key slider-suffix)) (kind . "rect")
                             (order . 5) (radius . 6)
                             (color . ,(tint 'text 0.0)) (input . #t)
                             (states . ((focus . ((color . ,(tint 'primary 0.25))))))
                             (layout . ((position . "absolute") (left . 0) (top . 0)
                                        (width . ,width) (height . 24))))))
               '()))))

;; The slider an input key belongs to, else #f.
(define (pk-slider-of key)
  (and (string? key) (string-suffix? slider-suffix key)
       (string-drop-right key (string-length slider-suffix))))

;; DRAG is #f or (SLIDER-KEY . FRACTION). Returns the next drag and #f,
;; (set KEY FRACTION) or (step KEY TENTHS).
(define (pk-slider-input drag message)
  (define (field name) (ui-field message name))
  (let* ((key (pk-slider-of (field "key")))
         (event (field "event"))
         (within (field "within"))
         (fraction (and (vector? within) (max 0 (min 1 (vector-ref within 0))))))
    (cond
     ((not key) (values drag #f))
     ((and (equal? event "press") fraction)
      (values (cons key fraction) (list 'set key fraction)))
     ((and (member event '("drag" "release")) fraction drag (equal? (car drag) key))
      (values (and (equal? event "drag") (cons key fraction))
              (list 'set key fraction)))
     ((member event '("release" "cancel")) (values #f #f))
     ((equal? event "scroll")
      (let ((steps (or (field "steps_y") 0)))
        ;; Positive is downward.
        (values drag (list 'step key (- (if (zero? steps) (/ (or (field "delta_y") 0) 48) steps))))))
     ((equal? event "keypress")
      (let ((name (field "name")))
        (values drag (cond ((equal? name "Left") (list 'step key -0.5))
                           ((equal? name "Right") (list 'step key 0.5))
                           (else #f)))))
     (else (values drag #f)))))
