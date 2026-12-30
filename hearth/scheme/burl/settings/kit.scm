(define-module (burl settings kit)
  #:use-module (burl settings store)
  #:use-module (burl icons)
  #:use-module (hearth theme)
  #:use-module (text-editor)
  #:use-module (srfi srfi-1)
  #:use-module (srfi srfi-9)
  #:use-module (srfi srfi-13)
  #:export (make-context context? context-store context-home context-env
            context-run context-poll context-setting context-set!
            kit-width kit-left
            kit-palette! kit-light? kit-dark kit-color kit-mix
            kit-field-of kit-suffix
            kit-text kit-icon kit-image kit-shape rounded-commands circle-commands
            kit-column kit-line kit-row kit-section kit-note kit-placeholder
            kit-toggle kit-nav kit-info kit-item
            kit-stepper kit-stepper-direction kit-step
            kit-select kit-select-option
            kit-slider kit-slider-value
            kit-button kit-button-row
            kit-field kit-editor-message! kit-embed kit-unprefixed))

;;; Page interface
;;
;; A page module (burl settings NAME), declared with #:declarative? #f, exports
;;   page-id page-title page-icon                  strings
;;   make-page CONTEXT -> MODEL
;;   page-nodes MODEL -> node list, subtree root first
;;   page-activate! MODEL KEY SEND! -> redraw?
;;   page-input! MODEL MESSAGE SEND! -> consumed?     every input but activation
;;   page-tick! MODEL NOW-MS -> redraw?
;;   page-message! MODEL WORKER MESSAGE SEND! -> redraw?
;;   page-worker-specs MODEL -> worker specs
;; and optionally
;;   page-show! MODEL SEND!                          the page was opened
;;   page-subtitle MODEL -> string or #f             a sub page is open
;;   page-back! MODEL SEND!                          leave the sub page
;; SEND! takes a worker name and a request.  The shell draws the page title and
;; back button and scrolls the content.  Node keys start with the page id.

;;; Context

(define-record-type <context>
  (%make-context store start poll home env)
  context?
  (store context-store)
  (start context-start)
  (poll context-poller)
  (home context-home)
  (env context-env))

;; START takes an argument list and returns a handle for POLL, which answers #f
;; or (OK? OUTPUT ERRORS).  ENV reads an environment variable.
(define* (make-context store #:key (start start-program) (poll poll-program)
                       (home (or (getenv "HOME") "")) (env getenv))
  (%make-context store start poll home env))

(define* (context-run context argv #:key (timeout-ms 30000))
  ((context-start context) argv #:timeout-ms timeout-ms))

(define (context-poll context handle) ((context-poller context) handle))

(define (context-setting context path default)
  (store-ref (context-store context) path default))

(define (context-set! context path value)
  (store-set! (context-store context) path value))

;;; Geometry: the content column of the open page, in surface pixels

(define kit-width (make-parameter 640))
(define kit-left (make-parameter 0))

;;; Colours: the current Burl scheme over the woodland defaults

(define default-palette
  '(("surfaceContainerLowest" . "0c0e13") ("surfaceContainer" . "1b1e26")
    ("surfaceContainerHighest" . "303540") ("primary" . "c7ae7b") ("onPrimary" . "251e10")
    ("primaryContainer" . "514329") ("secondaryContainer" . "3d475b")
    ("onSurface" . "efe3ca") ("onSurfaceVariant" . "c8c3b9") ("outline" . "96928b")
    ("outlineVariant" . "484a51") ("error" . "ffb4ab") ("onError" . "690005")
    ("scrim" . "000000") ("tertiary" . "baa4d0")))

;; Wood and parchment are baked into the art, so schemes do not change them.
(define fixed-palette
  '(("barkLit" . "6b5040") ("barkShaded" . "4a3425") ("barkEdge" . "2f2117")
    ("parchment" . "f3e7c9") ("parchmentMid" . "ead9b5") ("parchmentEdge" . "d9c391")))

(define palette '())
(define light? #f)

(define (kit-palette! colours light)
  (set! palette (if (list? colours) colours '()))
  (set! light? light))

(define (kit-light?) light?)

;; Set while drawing over dark art, which a light scheme's colours vanish into.
(define kit-dark (make-parameter #f))
;; The brown of a book's page.
(define page-palette
  '(("surfaceContainerLowest" . "1b1412") ("surfaceContainer" . "211916")
    ("surfaceContainerHigh" . "2b211b") ("surfaceContainerHighest" . "3a2c22")))
(define (light-surface?) (and light? (not (kit-dark))))

(define (hex->srgb text)
  (and (string? text) (= (string-length text) 6) (string-every char-set:hex-digit text)
       (map (lambda (index)
              (/ (string->number (substring text index (+ index 2)) 16) 255.0))
            '(0 2 4))))

(define (srgb name)
  (or (hex->srgb (assoc-ref fixed-palette name))
      (and (kit-dark) (hex->srgb (assoc-ref page-palette name)))
      (hex->srgb (assoc-ref (if (and light? (kit-dark)) '() palette) name))
      (hex->srgb (assoc-ref default-palette name))
      (error "Unknown settings colour" name)))

(define (linear channels alpha)
  (theme-linear-color (list->vector (append channels (list alpha)))))

(define* (kit-color name #:optional (alpha 1.0)) (linear (srgb name) alpha))

;; TOP at OPACITY painted over BOTTOM, as one opaque colour.
(define (kit-mix bottom top opacity)
  (linear (map (lambda (b t) (+ (* b (- 1 opacity)) (* t opacity))) (srgb bottom) (srgb top))
          1.0))

;;; Primitives

(define (kit-field-of message name)
  (and (list? message)
       (let ((entry (or (assoc name message) (assq (string->symbol name) message))))
         (and entry (cdr entry)))))

;; The number N of a key PREFIX N, or #f.
(define (kit-suffix key prefix)
  (and (string? key) (string-prefix? prefix key)
       (let ((n (string->number (substring key (string-length prefix)))))
         (and (exact-integer? n) (>= n 0) n))))

(define (size-of size)
  (if (number? size) size (theme-font-size size)))

(define (clip text)
  (if (> (string-length text) 600) (string-append (substring text 0 599) "…") text))

(define* (kit-text key text #:key (size 'normal) (color (kit-color "onSurface")) wrap?
                   (style '()) (spacing 0))
  (list `((key . ,key) (kind . "text") (order . 2) (text . ,(clip text))
          (font_size . ,(size-of size)) (color . ,color)
          (overflow . ,(if wrap? "wrap" "ellipsis"))
          ,@(if (zero? spacing) '() `((letter_spacing . ,spacing)))
          (layout . ,style))))

;; A name missing from the icon font draws nothing.
(define* (kit-icon key name #:key (size 18) (color (kit-color "onSurfaceVariant")) filled?)
  (let ((glyph (false-if-exception (icon-text name))))
    (list `((key . ,key) (kind . "text") (order . 2) (text . ,(or glyph ""))
            (font_family . ,(icon-family filled?)) (font_size . ,size) (color . ,color)
            (layout . ((width . ,(round (* size 1.2))) (shrink . 0)))))))

(define* (kit-image key image #:key (style '()) (opacity 1.0))
  (list `((key . ,key) (kind . "image") (order . 1) (image . ,image)
          (color . ,(vector 1.0 1.0 1.0 opacity)) (layout . ,style))))

(define (rounded-commands width height radius)
  (let ((r (min radius (/ width 2) (/ height 2))))
    (vector (vector "M" r 0) (vector "L" (- width r) 0)
            (vector "Q" width 0 width r) (vector "L" width (- height r))
            (vector "Q" width height (- width r) height) (vector "L" r height)
            (vector "Q" 0 height 0 (- height r)) (vector "L" 0 r)
            (vector "Q" 0 0 r 0) #("Z"))))

(define (circle-commands cx cy r)
  (let ((k (* r 0.5523)))
    (vector (vector "M" (+ cx r) cy)
            (vector "C" (+ cx r) (+ cy k) (+ cx k) (+ cy r) cx (+ cy r))
            (vector "C" (- cx k) (+ cy r) (- cx r) (+ cy k) (- cx r) cy)
            (vector "C" (- cx r) (- cy k) (- cx k) (- cy r) cx (- cy r))
            (vector "C" (+ cx k) (- cy r) (+ cx r) (- cy k) (+ cx r) cy)
            #("Z"))))

(define* (kit-shape key commands width height color #:key (fill? #t) (stroke 1) (order 1)
                    (style `((width . ,width) (height . ,height) (shrink . 0))))
  (list `((key . ,key) (kind . "path") (order . ,order) (color . ,color)
          (bounds . ,(vector 0 0 width height))
          (path . ((commands . ,commands) (fill . ,fill?)
                   ,@(if fill? '() `((stroke . ((width . ,stroke)))))))
          (layout . ,style))))

(define (adopt key children)
  (append-map (lambda (nodes)
                (map (lambda (node) (if (assq 'parent node) node (acons 'parent key node)))
                     nodes))
              (filter pair? children)))

(define (flow? node)
  (and (not (assq 'parent node))
       (let ((layout (assq-ref node 'layout)))
         (and layout (not (equal? (assq-ref layout 'position) "absolute"))))))

(define (container key direction style children)
  (let ((flowing (filter flow? (append-map identity (filter pair? children)))))
    (cons `((key . ,key) (kind . "group") (layout . ((direction . ,direction) ,@style))
            (children . ,(list->vector (map (lambda (node) (assq-ref node 'key)) flowing))))
          (adopt key children))))

(define (kit-column key style . children) (container key "column" style children))
(define (kit-line key style . children) (container key "row" style children))

;; A panel's NODES as part of a page: keys gain PREFIX, the nodes in DROP (the
;; panel's own title and focus) go, and the root fills the content column.
(define (kit-embed nodes prefix drop)
  (define (kept? key) (not (member key drop)))
  (define (renamed key) (string-append prefix key))
  (filter-map
   (lambda (node)
     (and (kept? (assq-ref node 'key))
          (let ((root? (not (assq 'parent node))))
            (map (lambda (entry)
                   (case (car entry)
                     ((key parent) (cons (car entry) (renamed (cdr entry))))
                     ((children)
                      (cons 'children
                            (list->vector
                             (map renamed (filter kept? (vector->list (cdr entry)))))))
                     ((layout)
                      (if root?
                          (cons* 'layout `(width . ,(kit-width)) '(padding . 0)
                                 (remove (lambda (style) (memq (car style) '(width padding)))
                                         (cdr entry)))
                          entry))
                     (else entry)))
                 node))))
   nodes))

(define (kit-unprefixed key prefix)
  (and (string? key) (string-prefix? prefix key) (substring key (string-length prefix))))

(define absolute
  '((position . "absolute") (left . 0) (top . 0) (right . 0) (bottom . 0)))

(define (row-surface) (if (light-surface?) "parchmentMid" "barkEdge"))

(define (row-fill) (kit-mix (row-surface) "scrim" (if (light-surface?) 0.035 0.16)))

;; A framed line of the page.  With INPUT? the frame is the control: it takes
;; the pointer and keyboard under KEY, and the content paints above it.
(define* (kit-row key children #:key input? (enabled? #t) (height 52) selected? (role "button"))
  (container
   (string-append key "-row") "row"
   `((width . ,(kit-width)) (min_height . ,height) (align . "center") (gap . 12)
     (padding . #(8 20 8 20)) (shrink . 0))
   (cons*
    (list `((key . ,(string-append key "-edge")) (kind . "rect") (order . -3)
            (color . ,(kit-mix (row-surface) "primary" (if selected? 0.7 0.18)))
            (layout . ,absolute)))
    (let ((active? (and input? enabled?)))
      (list `((key . ,key) (kind . "rect") (order . -2)
              (color . ,(if selected? (kit-mix (row-surface) "primary" 0.14) (row-fill)))
              ,@(if active?
                    `((input . #t)
                      ,@(if role `((input_role . ,role)) '())
                      (states . ((hover . ((color . ,(kit-mix (row-surface) "primary" 0.10))))
                                 (focus . ((color . ,(kit-mix (row-surface) "primary" 0.22)))))))
                    '())
              (layout . ((position . "absolute") (left . 1) (top . 1) (right . 1)
                         (bottom . 1))))))
    children)))

(define (labels key label subtext enabled?)
  (container
   (string-append key "-labels") "column" '((grow . 1) (shrink . 1) (basis . 0))
   (list (kit-text (string-append key "-label") label
                   #:color (kit-color "onSurface" (if enabled? 1.0 0.45)))
         (and subtext (not (string-null? subtext))
              (kit-text (string-append key "-sub") subtext #:size 'small #:wrap? #t
                        #:color (kit-color "onSurfaceVariant" (if enabled? 1.0 0.45)))))))

(define* (kit-section key text #:key first?)
  (container
   (string-append key "-section") "column"
   `((width . ,(kit-width)) (padding . #(,(if first? 0 18) 8 4 8)) (shrink . 0))
   (list (kit-text key text #:size 'smaller #:color (kit-color "primary") #:spacing 1.2))))

(define* (kit-note key text #:key (color (kit-color "onSurfaceVariant")))
  (container
   (string-append key "-note") "column"
   `((width . ,(kit-width)) (padding . #(4 8 4 8)) (shrink . 0))
   (list (kit-text key text #:wrap? #t #:color color))))

(define (kit-placeholder key icon text)
  (kit-row key (list (kit-column (string-append key "-center")
                                 '((grow . 1) (align . "center") (gap . 4) (padding . 20))
                                 (kit-icon (string-append key "-icon") icon #:size 32)
                                 (kit-text (string-append key "-text") text #:size 'larger)))))

(define (switch key on? enabled?)
  (let ((alpha (if enabled? 1.0 0.45)))
    (container
     (string-append key "-switch") "row" '((width . 46) (height . 26) (shrink . 0))
     (list
      (kit-shape (string-append key "-track") (rounded-commands 46 26 13) 46 26
                 (if on?
                     (kit-color "primary" alpha)
                     (kit-mix "surfaceContainer" "primary" 0.3))
                 #:style `((position . "absolute") (left . 0) (top . 0) (width . 46) (height . 26)))
      (list `((key . ,(string-append key "-knob")) (kind . "path") (order . 3)
              (color . ,(if on?
                            (kit-color "onPrimary" alpha)
                            (kit-mix "surfaceContainer" "primary" (if enabled? 0.7 0.4))))
              (bounds . #(0 0 20 20)) (offset . ,(vector (if on? 20 0) 0))
              (transitions . ((offset . 350)))
              (path . ((commands . ,(circle-commands 10 10 10)) (fill . #t)))
              (layout . ((position . "absolute") (left . 3) (top . 3)
                         (width . 20) (height . 20)))))))))

(define* (kit-toggle key label on? #:key subtext (enabled? #t))
  (kit-row key (list (labels key label subtext enabled?) (switch key on? enabled?))
           #:input? #t #:enabled? enabled?))

(define* (kit-nav key icon label #:key status)
  (kit-row key (list (kit-icon (string-append key "-icon") icon)
                     (labels key label status #t)
                     (kit-icon (string-append key "-chevron") "chevron_right"))
           #:input? #t))

(define (kit-info key label value)
  (kit-row key (list (kit-text (string-append key "-label") label #:style '((shrink . 0)))
                     (kit-column (string-append key "-space") '((grow . 1)))
                     (kit-text (string-append key "-value") value #:wrap? #t
                               #:color (kit-color "onSurfaceVariant")
                               #:style `((shrink . 1) (max_width . ,(quotient (kit-width) 2)))))))

(define* (kit-item key label #:key subtext image letter (icon #f) trailing
                   (input? #t) selected?)
  (kit-row key
           (append
            (list (cond (image (kit-image (string-append key "-image") image
                                          #:style '((width . 32) (height . 32) (shrink . 0))))
                        (icon (kit-icon (string-append key "-icon") icon #:size 22))
                        (letter (kit-text (string-append key "-letter") letter #:size 'large
                                          #:style '((width . 32) (shrink . 0))))
                        (else #f))
                  (labels key label subtext #t))
            (or trailing '()))
           #:input? input? #:selected? selected?))

(define* (kit-button key label #:key icon (style 'tonal) (enabled? #t))
  (let ((ink (kit-color (case style
                          ((primary) "onPrimary")
                          ((danger) "onError")
                          (else "onSurface"))
                        (if enabled? 1.0 0.45)))
        (ground (case style
                  ((primary) "primary")
                  ((danger) "error")
                  (else "surfaceContainerHighest"))))
    (container
     (string-append key "-button") "row"
     '((align . "center") (justify . "center") (gap . 8) (padding . #(10 20 10 20))
       (shrink . 0))
     (list
      (list `((key . ,key) (kind . "rect") (order . -1)
              (color . ,(kit-color ground (if enabled? 1.0 0.45)))
              ,@(if enabled?
                    `((input . #t) (input_role . "button") (transitions . ((offset . 80)))
                      (states . ((hover . ((offset . #(0 -1)))) (pressed . ((offset . #(0 1))))
                                 (focus . ((color . ,(kit-color "tertiary")))))))
                    '())
              (layout . ,absolute)))
      (and icon (kit-icon (string-append key "-glyph") icon #:color ink))
      (kit-text (string-append key "-text") label #:color ink)))))

(define (kit-button-row key . buttons)
  (container key "row" `((width . ,(kit-width)) (justify . "center") (align . "center")
                         (wrap . #t) (gap . 8) (padding . #(6 0 6 0)) (shrink . 0))
             buttons))

(define (small-button key icon enabled?)
  (container
   (string-append key "-button") "row"
   '((width . 32) (height . 32) (align . "center") (justify . "center") (shrink . 0))
   (list
    (list `((key . ,key) (kind . "rect") (order . -1)
            (color . ,(kit-color "surfaceContainerHighest" (if enabled? 1.0 0.4)))
            ,@(if enabled?
                  `((input . #t) (input_role . "button")
                    (states . ((focus . ((color . ,(kit-color "tertiary")))))))
                  '())
            (layout . ,absolute)))
    (kit-icon (string-append key "-glyph") icon
              #:color (kit-color "onSurface" (if enabled? 1.0 0.4))))))

(define (number-text value)
  (if (integer? value)
      (number->string (inexact->exact (round value)))
      (number->string (exact->inexact value))))

(define* (kit-stepper key label value #:key subtext (from 0) (to 99) (step 1))
  (kit-row key
           (list (labels key label subtext #t)
                 (small-button (string-append key "-dec") "remove" (> value from))
                 (kit-text (string-append key "-value") (number-text value)
                           #:style '((min_width . 48) (shrink . 0)))
                 (small-button (string-append key "-inc") "add" (< value to)))))

;; -1 or 1 when ACTIVATED is one of the stepper KEY's buttons.
(define (kit-stepper-direction key activated)
  (cond ((equal? activated (string-append key "-dec")) -1)
        ((equal? activated (string-append key "-inc")) 1)
        (else #f)))

(define (kit-step value direction from to step)
  (let* ((moved (min to (max from (+ value (* direction step)))))
         (rounded (/ (round (* 1000 moved)) 1000)))
    (if (integer? rounded) (inexact->exact rounded) (exact->inexact rounded))))

;; The options open under the row.  Activating KEY toggles them.
(define* (kit-select key label options current open? #:key subtext (enabled? #t))
  (apply
   kit-column (string-append key "-select")
   `((width . ,(kit-width)) (gap . 2) (shrink . 0))
   (kit-row key
            (list (labels key label subtext enabled?)
                  (kit-text (string-append key "-current")
                            (if (and current (< -1 current (length options)))
                                (list-ref options current)
                                "—")
                            #:color (kit-color "primary"))
                  (kit-icon (string-append key "-arrow") "expand_more"))
            #:input? #t #:enabled? enabled?)
   (if open?
       (map (lambda (option index)
              (let ((option-key (format #f "~a-opt-~a" key index)))
                (kit-row option-key
                         (list (kit-icon (string-append option-key "-mark")
                                         (if (eqv? index current) "check_circle" "")
                                         #:color (kit-color "primary"))
                               (kit-text (string-append option-key "-label") option))
                         #:input? #t #:height 40 #:selected? (eqv? index current))))
            options (iota (length options)))
       '())))

(define (kit-select-option key activated)
  (kit-suffix activated (string-append key "-opt-")))

(define slider-inset 56)
(define (slider-width) (max 40 (- (kit-width) slider-inset 20)))

(define* (kit-slider key icon label value-text fraction #:key (enabled? #t))
  (let* ((width (slider-width))
         (filled (* width (min 1 (max 0 fraction))))
         (bar (lambda (suffix length color order)
                (kit-shape (string-append key suffix) (rounded-commands (max 1 length) 8 4)
                           (max 1 length) 8 color #:order order
                           #:style `((position . "absolute") (left . 0) (top . 8)
                                     (width . ,(max 1 length)) (height . 8))))))
    (kit-row
     key
     (list
      (kit-column (string-append key "-glyph-box") '((width . 24) (shrink . 0))
                  (kit-icon (string-append key "-glyph") icon))
      (kit-column
       (string-append key "-body") `((width . ,width) (gap . 6) (shrink . 0))
       (container (string-append key "-head") "row" '((gap . 8))
                  (list (kit-text (string-append key "-label") label #:style '((grow . 1)))
                        (kit-text (string-append key "-amount") value-text
                                  #:color (kit-color "onSurfaceVariant"))))
       (container
        (string-append key "-slider") "row" `((width . ,width) (height . 24))
        (list (bar "-rail" width (kit-color "surfaceContainerHighest") 0)
              (bar "-fill" filled (kit-color "primary" (if enabled? 1.0 0.35)) 1)
              (and enabled?
                   (list `((key . ,(string-append key "-track")) (kind . "rect") (order . 3)
                           (color . #(0 0 0 0)) (input . #t)
                           (layout . ,absolute))))))))
     #:height 72)))

;; The fraction MESSAGE asks of the slider KEY drawn at FRACTION, or #f.
(define (kit-slider-value key message fraction step)
  (and (equal? (kit-field-of message "key") (string-append key "-track"))
       (let ((event (kit-field-of message "event"))
             (x (kit-field-of message "x"))
             (wheel (kit-field-of message "steps_y")))
         (cond ((and (member event '("press" "drag" "release")) (real? x))
                (min 1.0 (max 0.0 (/ (- x (kit-left) slider-inset) (* 1.0 (slider-width))))))
               ;; Positive wheel steps point down.
               ((and (equal? event "scroll") (real? wheel) (not (zero? wheel)))
                (min 1.0 (max 0.0 (+ fraction (if (> wheel 0) (- step) step)))))
               (else #f)))))

(define* (kit-field key editor focused? placeholder #:key supporting)
  (let* ((text (editor-text editor))
         (cursor (min (editor-cursor editor) (string-length text)))
         (shown (cond (focused? (string-append (substring text 0 cursor) "│"
                                               (substring text cursor)))
                      ((string-null? text) placeholder)
                      (else text))))
    (kit-row key
             (list (kit-column
                    (string-append key "-body") '((grow . 1) (gap . 2))
                    (kit-text (string-append key "-caption") placeholder #:size 'small
                              #:color (kit-color "primary"))
                    (kit-text (string-append key "-text") shown
                              #:color (kit-color "onSurface" (if (and (string-null? text)
                                                                      (not focused?))
                                                                 0.5 1.0)))
                    (and supporting
                         (kit-text (string-append key "-supporting") supporting #:size 'small
                                   #:wrap? #t #:color (kit-color "onSurfaceVariant")))))
             ;; A button role would turn Space into a keypress instead of text.
             #:input? #t #:role #f #:selected? focused?)))

;; #t when MESSAGE edited EDITOR or moved its cursor.
(define* (kit-editor-message! editor message #:key (limit 1024))
  (let ((event (kit-field-of message "event")))
    (cond ((equal? event "text")
           (let ((value (kit-field-of message "text")))
             (and (string? value)
                  (let ((clean (string-filter (lambda (c) (char>=? c #\space)) value)))
                    (and (not (string-null? clean))
                         (editor-input! editor clean limit)
                         #t)))))
          ((equal? event "keypress") (and (editor-key! editor message) #t))
          (else #f))))
