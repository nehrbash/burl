(define-module (burl popout-kit)
  #:use-module (burl icons)
  #:use-module (hearth controls)
  #:use-module (hearth theme)
  #:use-module (hearth ui)
  #:use-module (srfi srfi-1)
  #:export (tint pk-popout pk-icon pk-layer pk-box pk-icon-button pk-button pk-switch
            pk-toggle-row pk-radio pk-radio-row pk-title pk-heading pk-caption pk-divider
            pk-slider pk-slider-cell pk-slider-input))

;; The frame draws its corner stars 16 to 20 px in, so content starts past them.
(define popout-padding 24)

(define (tint name opacity)
  (let ((color (theme-color name)))
    (vector (vector-ref color 0) (vector-ref color 1) (vector-ref color 2) opacity)))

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

(define* (pk-icon-button key name #:key (enabled? #t) (checked? #f) (tonal? #f)
                         (size 32) (icon-size 18) (color #f))
  (pk-box key `((align . "center") (justify . "center") (width . ,size) (height . ,size)
                (shrink . 0))
    (and (or checked? tonal?)
         (layout-fill (string-append key "-bg")
                      (theme-color (if checked? 'primary 'surface-raised)) #:radius (/ size 2)))
    (pk-icon (string-append key "-icon") name #:size icon-size
             #:color (theme-color (cond (checked? 'on-primary)
                                        ((not enabled?) 'text-muted)
                                        (color color)
                                        (else 'text))))
    (pk-layer key #:enabled? enabled?)))

;; STYLE is 'tonal, 'primary, 'plain or 'danger.
(define* (pk-button key label #:key (icon #f) (style 'plain) (enabled? #t) (layout '())
                    (text-size (control-font 'normal)))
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
            (and icon (pk-icon (string-append key "-icon") icon #:size 16 #:color ink))
            (layout-text (string-append key "-text") label #:size text-size #:color ink)
            (pk-layer key #:enabled? enabled?)))))

(define* (pk-switch key on? #:key (enabled? #t))
  (pk-box key '((width . 44) (height . 24) (shrink . 0))
    (list `((key . ,(string-append key "-track")) (kind . "rect") (order . -1) (radius . 12)
            (color . ,(theme-color (if on? 'primary 'surface-raised)))
            ,@(if on? '() `((border . ((width . 1) (color . ,(tint 'text-muted 0.5))))))
            (layout . ((position . "absolute") (left . 0) (top . 0) (right . 0) (bottom . 0)))))
    (list `((key . ,(string-append key "-thumb")) (kind . "rect") (order . 1) (radius . 9)
            (color . ,(theme-color (cond (on? 'on-primary) (enabled? 'text-muted)
                                         (else 'bark))))
            (layout . ((position . "absolute") (left . ,(if on? 23 3)) (top . 3)
                       (width . 18) (height . 18)))))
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
  (list `((key . ,key) (kind . "rect") (color . ,(tint 'primary 0.18))
          (layout . ((height . 1) (shrink . 0) (self . "stretch"))))))

;;; Sliders
;; Input events carry surface coordinates only, so a slider is a strip of cells: the
;; pressed cell locates its left edge and later positions are measured from there.
(define slider-cells 20)

(define* (pk-slider key width fraction #:key (enabled? #t))
  (define (bar suffix left top w h color order)
    (list `((key . ,(string-append key suffix)) (kind . "rect") (order . ,order)
            (radius . ,(/ (min w h) 2)) (color . ,color)
            (layout . ((position . "absolute") (left . ,left) (top . ,top)
                       (width . ,w) (height . ,h))))))
  (let* ((filled (* width (max 0 (min 1 fraction))))
         (step (/ width slider-cells)))
    (apply pk-box key `((width . ,width) (height . 24) (shrink . 0))
           (bar "-track" 0 8 width 8 (theme-color 'surface-raised) 0)
           (bar "-fill" 0 8 (max 0.1 filled) 8
                (theme-color (if enabled? 'primary 'text-muted)) 1)
           (bar "-handle" (max 0 (min (- width 4) (- filled 2))) 2 4 20
                (theme-color (if enabled? 'primary 'text-muted)) 2)
           (if enabled?
               (map (lambda (i)
                      (list `((key . ,(format #f "~a-c~a" key i)) (kind . "rect") (order . 5)
                              (color . ,(tint 'text 0.0)) (input . #t)
                              (states . ((focus . ((color . ,(tint 'primary 0.25))))))
                              (layout . ((position . "absolute") (left . ,(* i step)) (top . 0)
                                         (width . ,step) (height . 24))))))
                    (iota slider-cells))
               '()))))

;; (SLIDER-KEY . CELL) for a slider's input key, else #f.
(define (pk-slider-cell key)
  (let ((at (and (string? key) (string-contains key "-c" (max 0 (- (string-length key) 4))))))
    (and at
         (let ((cell (string->number (substring key (+ at 2)))))
           (and cell (cons (substring key 0 at) cell))))))

;; DRAG is #f or (SLIDER-KEY ORIGIN FRACTION). Returns the next drag and #f,
;; (set KEY FRACTION) or (step KEY TENTHS).
(define (pk-slider-input drag message width)
  (define (field name) (ui-field message name))
  (let* ((cell (pk-slider-cell (field "key")))
         (key (and cell (car cell)))
         (event (field "event"))
         (x (field "x")))
    (define (at origin) (max 0 (min 1 (/ (- x origin) width))))
    (cond
     ((not key) (values drag #f))
     ((and (equal? event "press") (real? x))
      (let ((fraction (/ (+ (cdr cell) 0.5) slider-cells)))
        (values (list key (- x (* fraction width)) fraction) (list 'set key fraction))))
     ((and (member event '("drag" "release")) (real? x) drag (equal? (car drag) key))
      (let ((fraction (at (cadr drag))))
        (values (and (equal? event "drag") (list key (cadr drag) fraction))
                (list 'set key fraction))))
     ((member event '("release" "cancel")) (values #f #f))
     ((equal? event "scroll")
      (let ((steps (or (field "steps_y") 0)))
        ;; Positive is downward.
        (values drag (list 'step key (- (if (zero? steps) (/ (or (field "delta_y") 0) 48) steps))))))
     ((equal? event "keypress")
      (let ((name (field "name")))
        (values drag (cond ((equal? name "Left") (list 'step key -0.5))
                           ((equal? name "Right") (list 'step key 0.5))
                           ((member name '("Return" "space"))
                            (list 'set key (/ (+ (cdr cell) 1) slider-cells)))
                           (else #f)))))
     (else (values drag #f)))))
