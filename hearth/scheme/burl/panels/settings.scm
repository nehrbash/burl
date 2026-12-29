(define-module (burl panels settings)
  #:declarative? #f
  #:use-module (burl settings kit)
  #:use-module (burl settings store)
  #:use-module (burl panel-kit)
  #:use-module (text-editor)
  #:use-module (srfi srfi-1)
  #:use-module (srfi srfi-9)
  #:use-module (srfi srfi-13)
  #:export (make-settings-ui settings-current settings-query settings-results settings-closed?
            settings-activate! settings-input! settings-tick! settings-message!
            settings-worker-specs settings-start! settings-viewport! settings-embed!
            settings-visible! settings-nodes))

;; (ID MODULE CATEGORY DESCRIPTION), in navigation order.  A page whose module
;; is not installed is left out.
(define registry
  '(("appearance" appearance "appearance" "Wallpaper, fonts, colours")
    ("display" monitors "connectivity" "Output configuration")
    ("hyprland" hyprland "system" "Plugins and performance mode")
    ("mouse" mouse "connectivity" "Acceleration, sensitivity, scrolling, buttons")
    ("network" network "connectivity" "Wi-Fi, ethernet, Tailscale")
    ("syncthing" syncthing "connectivity" "Folders, devices, sync status")
    ("bluetooth" bluetooth "connectivity" "Bluetooth, pairing")
    ("audio" audio "connectivity" "App volumes, sound devices")
    ("power" power "system" "Lock, screen off, sleep")
    ("guix" guix "system" "Channels, rebuild, store")
    ("panels" panels "shell" "Dashboard, taskbar, launcher, sidebar")
    ("apps" apps "shell" "Burl launch preferences, favourites, hidden apps")
    ("services" services "shell" "Poll intervals, lyrics backend")
    ("language" language "shell" "System locale, weather location, display units")
    ("about" about "about" "System information, credits")))

(define-record-type <page>
  (make-page-entry id title icon category description hooks model)
  page?
  (id page-ref-id)
  (title page-ref-title)
  (icon page-ref-icon)
  (category page-ref-category)
  (description page-ref-description)
  (hooks hooks)
  (model page-model))

(define-record-type <settings>
  (%make-settings store pages current search target width height origin closed?
                  entering entered? workers checked failure)
  settings?
  (store store)
  (pages pages)
  (current current-id set-current!)
  (search search)
  (target target set-target!)
  (width width set-width!)
  (height height set-height!)
  ;; (X . Y) of the box it is embedded in on another surface, #f on its own.
  (origin origin set-origin!)
  (closed? settings-closed? set-closed!)
  (entering entering? set-entering!)
  (entered? entered? set-entered!)
  (workers workers set-workers!)
  (checked checked set-checked!)
  (failure failure set-failure!))

;;; Pages

(define (log-failure id key arguments)
  (format (current-error-port) "settings page ~a failed: ~a ~s\n" id key arguments))

(define (guarded id fallback thunk)
  (catch #t thunk
    (lambda (key . arguments)
      (log-failure id key arguments)
      fallback)))

(define (hook-of module name)
  (let ((variable (module-variable module name)))
    (and variable (variable-bound? variable) (variable-ref variable))))

(define (resolve-page name)
  (guarded name #f
           (lambda ()
             (let ((module (resolve-module (list 'burl 'settings name) #:ensure #f)))
               (and module (module-public-interface module))))))

(define (load-page entry context resolve)
  (apply
   (lambda (id name category description)
     (let ((module (resolve name)))
       (unless module
         (format (current-error-port) "settings page ~a is not installed\n" id))
       (and module
            (guarded
             id #f
             (lambda ()
               (let ((model ((hook-of module 'make-page) context)))
                 (make-page-entry id (hook-of module 'page-title) (hook-of module 'page-icon)
                                  category description
                                  (lambda (hook) (hook-of module hook))
                                  model)))))))
   entry))

(define (find-page ui id)
  (find (lambda (page) (equal? (page-ref-id page) id)) (pages ui)))

(define (current-page ui) (find-page ui (current-id ui)))

(define (settings-current ui) (current-id ui))
(define (settings-query ui) (editor-text (search ui)))

(define (call-hook page name fallback . arguments)
  (let ((procedure ((hooks page) name)))
    (if procedure
        (guarded (page-ref-id page) fallback
                 (lambda () (apply procedure (page-model page) arguments)))
        fallback)))

(define* (make-settings-ui #:key (context (make-context (make-store)))
                           (resolve resolve-page) (page "appearance"))
  (let* ((loaded (filter-map (lambda (entry) (load-page entry context resolve)) registry))
         (first (cond ((find (lambda (p) (equal? (page-ref-id p) page)) loaded) page)
                      ((pair? loaded) (page-ref-id (car loaded)))
                      (else #f))))
    (%make-settings (context-store context) loaded first (make-text-editor) 'page
                    1344 756 #f #f #f #f '() 0 #f)))

;; Worker specs of every page, one per name, remembering who asked for each.
(define (settings-worker-specs ui)
  (let ((specs '())
        (owners '()))
    (for-each
     (lambda (page)
       (for-each
        (lambda (spec)
          (let* ((name (or (assq-ref spec 'name) (assoc-ref spec "name")))
                 (known (or (assoc-ref owners name) '())))
            (when (null? known) (set! specs (cons spec specs)))
            (set! owners (assoc-set! owners name (append known (list page))))))
        (call-hook page 'page-worker-specs '())))
     (pages ui))
    (set-workers! ui owners)
    (reverse specs)))

(define (show! ui send!)
  (let ((page (current-page ui)))
    (when page (call-hook page 'page-show! #f send!))))

(define (settings-start! ui send!) (show! ui send!))

;; A closed UI has hidden its page already.
(define (settings-visible! ui visible? send!)
  (unless (settings-closed? ui)
    (let ((page (current-page ui)))
      (when page
        (call-hook page (if visible? 'page-show! 'page-hide!) #f send!)))))

(define (settings-viewport! ui w h)
  (set-width! ui (inexact->exact (round w)))
  (set-height! ui (inexact->exact (round h))))

;; Draws without a cover in the W by H box at X Y of the surface.
(define (settings-embed! ui x y w h)
  (set-origin! ui (cons x y))
  (settings-viewport! ui w h))

;;; Geometry

(define (embedded? ui) (and (origin ui) #t))
(define (root-width ui) (max 320 (- (width ui) (if (embedded? ui) 0 24))))
(define (root-height ui) (max 240 (- (height ui) (if (embedded? ui) 0 24))))
(define (root-left ui)
  (if (embedded? ui) (car (origin ui)) (quotient (- (width ui) (root-width ui)) 2)))
(define (nav-x ui) (if (embedded? ui) 0 24))
(define (nav-width ui)
  (min 600 (max (if (embedded? ui) 200 220) (quotient (root-width ui) 4))))
(define (page-x ui) (+ (nav-x ui) (nav-width ui) 24))
(define (page-width ui)
  (max 200 (- (root-width ui) (page-x ui) (if (embedded? ui) 0 16))))
(define (page-height ui) (- (root-height ui) 28))
(define (content-width ui)
  (min 800 (max 160 (- (page-width ui) (if (embedded? ui) 16 56)))))
(define (content-inset ui) (quotient (- (page-width ui) (content-width ui)) 2))

(define (within-page ui thunk)
  (parameterize ((kit-width (content-width ui))
                 (kit-left (+ (root-left ui) (page-x ui) (content-inset ui))))
    (thunk)))

;;; Search

(define (matches? page query)
  (string-contains-ci (string-append (page-ref-title page) " " (page-ref-description page))
                      query))

(define (settings-results ui)
  (let ((query (string-trim-both (settings-query ui))))
    (map page-ref-id (filter (lambda (page) (matches? page query)) (pages ui)))))

;;; Actions

(define (select! ui id send!)
  (and (find-page ui id)
       (begin
         (unless (equal? id (current-id ui))
           (let ((old (current-page ui)))
             (when old (call-hook old 'page-hide! #f send!)))
           (set-current! ui id)
           (set-entering! ui #t)
           (set-entered! ui #f)
           (show! ui send!))
         #t)))

(define (subtitle page) (and page (call-hook page 'page-subtitle #f)))

(define (back! ui send!)
  (let ((page (current-page ui)))
    (and (subtitle page)
         (begin (call-hook page 'page-back! #f send!)
                (set-entering! ui #t)
                (set-entered! ui #f)
                #t))))

;; The open page saves or stops what it started before the window goes.
(define (close! ui send!)
  (let ((page (current-page ui)))
    (when page (call-hook page 'page-hide! #f send!)))
  (set-closed! ui #t)
  #t)

;; #t also when THUNK changed the store's error, which is drawn above the page.
(define (watching-store ui thunk)
  (let* ((before (store-error (store ui)))
         (result (thunk)))
    (or result (not (equal? before (store-error (store ui)))))))

(define (settings-activate! ui key send!)
  (watching-store ui (lambda () (activate! ui key send!))))

(define (activate! ui key send!)
  (cond
   ((equal? key "settings-close") (close! ui send!))
   ((equal? key "settings-back") (back! ui send!))
   ((equal? key "settings-search") (set-target! ui 'search) #t)
   ((equal? key "settings-search-clear") (editor-set-text! (search ui) "") #t)
   ((and (string? key) (string-prefix? "settings-nav-" key))
    (set-target! ui 'page)
    (select! ui (substring key (string-length "settings-nav-")) send!))
   (else
    (set-target! ui 'page)
    (let ((page (current-page ui)))
      (and page
           (within-page ui (lambda () (call-hook page 'page-activate! #f key send!))))))))

(define (page-input ui message send!)
  (let ((page (current-page ui)))
    (and page
         (within-page ui (lambda () (call-hook page 'page-input! #f message send!))))))

(define (escape! ui send!)
  (cond ((or (eq? (target ui) 'search) (not (string-null? (settings-query ui))))
         (editor-set-text! (search ui) "")
         (set-target! ui 'page)
         #t)
        ((back! ui send!) #t)
        (else (close! ui send!))))

(define (settings-input! ui message send!)
  (watching-store ui (lambda () (input! ui message send!))))

(define (input! ui message send!)
  (let ((event (kit-field-of message "event"))
        (name (kit-field-of message "name")))
    (cond
     ((and (equal? event "keypress") (equal? name "Escape"))
      ;; An open menu, field or prompt of the page takes Escape first.
      (or (and (eq? (target ui) 'page) (string-null? (settings-query ui))
               (page-input ui message send!))
          (escape! ui send!)))
     ((and (eq? (target ui) 'search) (member event '("text" "keypress")))
      (if (equal? name "Return")
          (let ((results (settings-results ui)))
            (and (pair? results)
                 (begin (set-target! ui 'page) (select! ui (car results) send!))))
          (kit-editor-message! (search ui) message #:limit 128)))
     (else (page-input ui message send!)))))

(define (settings-message! ui worker message send!)
  (watching-store
   ui
   (lambda ()
     (fold (lambda (page changed?)
             (let ((redraw? (within-page
                             ui (lambda ()
                                  (call-hook page 'page-message! #f worker message send!)))))
               (or redraw? changed?)))
           #f
           (or (assoc-ref (workers ui) worker) '())))))

(define (settings-tick! ui now)
  (let* ((settled? (and (entering? ui) (entered? ui)
                        (begin (set-entering! ui #f) #t)))
         (reloaded? (and (> (- now (checked ui)) 1000)
                         (begin (set-checked! ui now)
                                (store-refresh! (store ui)))))
         (paged (fold (lambda (page changed?)
                        (let ((redraw? (call-hook page 'page-tick! #f now)))
                          (or (and redraw? (equal? (page-ref-id page) (current-id ui)))
                              changed?)))
                      #f
                      (pages ui))))
    (or settled? reloaded? paged)))

;;; Chrome

(define (absolute x y w h . style)
  (append `((position . "absolute") (left . ,x) (top . ,y) (width . ,w) (height . ,h))
          style))

(define (rect key x y w h color order)
  (list `((key . ,key) (kind . "rect") (order . ,order) (color . ,color)
          (layout . ,(absolute x y w h)))))

(define (path key x y w h color order commands fill?)
  (kit-shape key commands w h color #:fill? fill? #:order order
             #:style (absolute x y w h)))

(define (asset-present? name)
  (let ((module (search-path %load-path "burl/panels/settings.scm")))
    (and module
         (file-exists? (string-append (dirname (dirname (dirname (dirname module))))
                                      "/assets/" name)))))

;; The centred part of SOURCE with the proportions of a W by H target.
(define (cover source w h)
  (apply (lambda (x y sw sh)
           (if (> (* sw h) (* sh w))
               (let ((cut (max 1 (quotient (* sh w) h))))
                 (vector (+ x (quotient (- sw cut) 2)) y cut sh))
               (let ((cut (max 1 (quotient (* sw h) w))))
                 (vector x (+ y (quotient (- sh cut) 2)) sw cut))))
         source))

;; Art is optional: a patch naming a missing asset would be rejected whole.
(define (art key name source x y w h opacity order)
  (and (asset-present? name)
       (list `((key . ,key) (kind . "image") (order . ,order)
               (image . ((asset . ,name))) (source . ,(cover source w h))
               (color . ,(vector 1.0 1.0 1.0 opacity))
               (layout . ,(absolute x y w h))))))

(define (line x1 y1 x2 y2) (list (vector "M" x1 y1) (vector "L" x2 y2)))

(define (inset-outline width height inset radius)
  (let ((lo inset) (right (- width inset)) (bottom (- height inset)))
    (list (vector "M" (+ lo radius) lo) (vector "L" (- right radius) lo)
          (vector "Q" right lo right (+ lo radius)) (vector "L" right (- bottom radius))
          (vector "Q" right bottom (- right radius) bottom) (vector "L" (+ lo radius) bottom)
          (vector "Q" lo bottom lo (- bottom radius)) (vector "L" lo (+ lo radius))
          (vector "Q" lo lo (+ lo radius) lo) #("Z"))))

(define (diamond cx cy r)
  (list (vector "M" cx (- cy r)) (vector "L" (+ cx r) cy) (vector "L" cx (+ cy r))
        (vector "L" (- cx r) cy) #("Z")))

(define (occult-frame x y w h)
  (let ((brass (lambda (alpha) (kit-color "primary" alpha))))
    (list
     (path "settings-frame-outer" x y w h (brass 0.45) -4
           (list->vector (inset-outline w h 0.5 2)) #f)
     (path "settings-frame-inner" x y w h (brass 0.14) -4
           (list->vector (inset-outline w h 6 2)) #f)
     (path "settings-frame-studs" x y w h (brass 0.75) -4
           (list->vector
            (append (diamond 18 18 2) (diamond (- w 18) 18 2)
                    (diamond 18 (- h 18) 2) (diamond (- w 18) (- h 18) 2)))
           #t))))

(define (celestial-seal x y size)
  (let* ((half (/ size 2.0))
         (ring (lambda (scale) (vector->list (circle-commands half half (* half scale)))))
         (ticks
          (append-map
           (lambda (index)
             (let* ((angle (* index (/ (acos -1) 6)))
                    (reach (* size 0.465))
                    (length (if (zero? (modulo index 3)) 3.5 1.5))
                    (cx (+ half (* (cos angle) reach)))
                    (cy (+ half (* (sin angle) reach))))
               (line (- cx (* length (cos angle))) (- cy (* length (sin angle)))
                     (+ cx (* length (cos angle))) (+ cy (* length (sin angle))))))
           (iota 12))))
    (path "settings-seal" x y size size (kit-color "primary" 0.04) -6
          (list->vector (append (ring 0.98) (ring 0.88) (ring 0.65) ticks
                                (diamond half half (* size 0.34))))
          #f)))

(define (backdrop ui)
  (let* ((w (root-width ui)) (h (root-height ui))
         (px (page-x ui)) (pw (page-width ui)) (ph (page-height ui))
         (light? (kit-light?))
         (seal (quotient (* 55 (min pw ph)) 100))
         (strip (lambda (suffix dx width alpha)
                  (rect (string-append "settings-spine-" suffix) (+ (- px 16) dx) 12 width ph
                        (kit-color "surfaceContainerLowest" alpha) -5))))
    (append
     (list (rect "settings-cover-edge" 0 0 w h (kit-color "primary") -12)
           (rect "settings-cover" 1 1 (- w 2) (- h 2) (kit-color "surfaceContainerLowest") -11)
           (art "settings-foil" "woodland/settings-foil.png" '(0 0 1536 1024)
                ;; Blended in linear light, this is what 0.15 over black is in sRGB.
                8 8 (+ (nav-width ui) 40) (- h 16) (if light? 0.06 0.03) -10)
           (rect "settings-leaf" (- px 5) 16 (+ pw 10) (+ ph 1)
                 (kit-color (if light? "parchmentEdge" "barkShaded")) -9)
           (rect "settings-page" px 12 pw ph
                 (kit-color (if light? "parchmentMid" "barkEdge")) -8)
           (art "settings-paper" "woodland/settings-page.png" '(410 220 860 560)
                px 12 pw ph (if light? 0.08 0.75) -7)
           (celestial-seal (+ px (- pw seal 24)) (+ 12 (- ph seal 24)) seal)
           (strip "a" 0 9 0.3)
           (strip "b" 9 10 0.85)
           (strip "c" 19 9 0.3))
     (occult-frame px 12 pw ph))))

(define (engraving key height)
  (let ((mid (/ height 2.0)))
    (path key 0 0 16 height (kit-color "primary" 0.85) 3
          (list->vector
           (append (line 8 2 8 (- mid 9)) (line 8 (+ mid 9) 8 (- height 2))
                   (diamond 8 mid 5) (line 1 mid 15 mid)
                   (list (vector "M" 8 (- mid 9)) (vector "Q" 1 (- mid 14) 5 (- mid 20))
                         (vector "M" 8 (+ mid 9)) (vector "Q" 1 (+ mid 14) 5 (+ mid 20)))))
          #f)))

(define nav-row-height 54)

(define (nav-item ui page first-of-category?)
  (let* ((id (page-ref-id page))
         (key (string-append "settings-nav-" id))
         (selected? (equal? id (current-id ui)))
         (w (nav-width ui)))
    (kit-column
     (string-append key "-item")
     `((width . ,w) (padding . #(,(if first-of-category? 12 0) 0 0 0)) (shrink . 0))
     (kit-line
      (string-append key "-row")
      `((width . ,w) (height . ,nav-row-height) (align . "center")
        (gap . 12) (padding . #(4 8 4 24)))
      (list `((key . ,key) (kind . "rect") (order . -1) (color . #(0 0 0 0))
              (input . #t) (input_role . "button")
              (states . ((hover . ((color . ,(kit-color "onSurface" 0.06))))
                         (focus . ((color . ,(kit-color "primary" 0.18))))))
              (layout . ,(absolute 0 0 w nav-row-height))))
      (and selected? (engraving (string-append key "-mark") (- nav-row-height 16)))
      (kit-icon (string-append key "-icon") (page-ref-icon page) #:size 20
                #:filled? (not (equal? id "bluetooth"))
                #:color (kit-color (if selected? "primary" "onSurfaceVariant")))
      (kit-column
       (string-append key "-text") '((grow . 1) (shrink . 1) (basis . 0))
       (kit-text (string-append key "-title") (page-ref-title page)
                 #:color (kit-color (if selected? "primary" "onSurface")))
       (and (> w 250)
            (kit-text (string-append key "-about") (page-ref-description page) #:size 'small
                      #:color (kit-color "onSurfaceVariant"))))))))

(define (navigation ui)
  (let* ((w (nav-width ui))
         (query (settings-query ui))
         (typing? (eq? (target ui) 'search))
         (results (settings-results ui))
         (shown (filter-map (lambda (id) (find-page ui id)) results))
         (x (nav-x ui))
         (search-top (if (embedded? ui) 0 68))
         (list-top (+ search-top 52)))
    (list
     (and (not (embedded? ui))
          (kit-column
           "settings-title-box" (absolute 32 26 w 26)
           (kit-text "settings-title" "SETTINGS" #:size 'large #:spacing 3
                     #:color (kit-color "primary"))))
     (kit-line
      "settings-search-box"
      (absolute x search-top w 40 '(align . "center") '(gap . 8) '(padding . #(0 12 0 12)))
      (list `((key . "settings-search") (kind . "rect") (order . -1)
              (color . ,(kit-color (if typing? "surfaceContainerHighest"
                                       "surfaceContainerLowest")))
              (input . #t)
              (layout . ,(absolute 0 0 w 40))))
      (kit-icon "settings-search-icon" "search")
      (kit-column
       "settings-search-text-box" '((grow . 1) (shrink . 1) (basis . 0))
       (kit-text "settings-search-text"
                 (cond (typing? (string-append query "│"))
                       ((string-null? query) "Search settings")
                       (else query))
                 #:color (kit-color "onSurface" (if (and (string-null? query) (not typing?))
                                                    0.5 1.0))))
      (and (not (string-null? query))
           (kit-column
            "settings-search-clear-box"
            '((width . 24) (height . 24) (align . "center") (justify . "center"))
            (list `((key . "settings-search-clear") (kind . "rect") (order . -1)
                    (color . #(0 0 0 0)) (input . #t) (input_role . "button")
                    (layout . ,(absolute 0 0 24 24))))
            (kit-icon "settings-search-clear-icon" "close" #:size 16))))
     (apply
      kit-column "settings-nav"
      (absolute x list-top w
                (max 40 (- (root-height ui) list-top (if (embedded? ui) 0 24)))
                '(overflow . "scroll"))
      (if (null? shown)
          (list (kit-text "settings-nav-none" "No settings found" #:wrap? #t))
          (map (lambda (page previous)
                 (nav-item ui page (and previous
                                        (not (equal? (page-ref-category page)
                                                     (page-ref-category previous))))))
               shown (cons #f (drop-right shown 1))))))))

(define (round-button key icon x y)
  (kit-column
   (string-append key "-box")
   (absolute x y 36 36 '(align . "center") '(justify . "center"))
   (list `((key . ,key) (kind . "rect") (order . -1) (color . #(0 0 0 0))
           (input . #t) (input_role . "button")
           (states . ((hover . ((color . ,(kit-color "primary" 0.12))))
                      (focus . ((color . ,(kit-color "primary" 0.25))))))
           (layout . ,(absolute 0 0 36 36))))
   (kit-icon (string-append key "-icon") icon #:size 22 #:color (kit-color "primary"))))

;; The node lists of the content column.
(define (page-content ui)
  (let ((page (current-page ui))
        (problem (store-error (store ui))))
    (within-page
     ui
     (lambda ()
       (list
        (and problem
             (kit-note "settings-store-error" problem #:color (kit-color "error")))
        (cond
         ((not page) (kit-note "settings-none" "No settings pages are available"))
         ((call-hook page 'page-nodes #f))
         (else (kit-note "settings-broken" "This page could not be shown"
                         #:color (kit-color "error")))))))))

(define (page-area ui)
  (let* ((page (current-page ui))
         (sub (subtitle page))
         (px (page-x ui))
         (inset (content-inset ui))
         (cw (content-width ui))
         (left (+ px inset))
         (title-left (if sub (+ left 48) left))
         (inside? (embedded? ui))
         (top (if inside? 44 72))
         (tall (max 40 (- (root-height ui) top (if inside? 0 24)))))
    (when (entering? ui) (set-entered! ui #t))
    (list
     (and sub (round-button "settings-back" "arrow_back" left (if inside? 0 28)))
     (kit-column
      "settings-heading-box"
      (absolute title-left (if inside? 2 30) (max 80 (- cw (if inside? 48 96))) 36)
      (kit-text "settings-heading" (or sub (if page (page-ref-title page) "Settings"))
                #:size 'extra-large))
     (and (not inside?)
          (round-button "settings-close" "close" (+ px (page-width ui) -52) 28))
     (cons
      `((key . "settings-slide") (kind . "group")
        (offset . ,(if (entering? ui) #(0 24) #(0 0)))
        (transitions . ((offset . ,(if (entering? ui) 0 300))))
        (layout . ,(absolute left top cw tall))
        (children . #()))
      (map (lambda (node)
             (if (assq 'parent node) node (acons 'parent "settings-slide" node)))
           (apply kit-column
                 (format #f "settings-scroll-~a-~a" (current-id ui) (or sub ""))
                 (absolute 0 0 cw tall '(overflow . "scroll"))
                 (page-content ui)))))))

(define (divider ui)
  (rect "settings-divider" (+ (nav-width ui) 12) 0 1 (root-height ui)
        (kit-color "primary" 0.35) 1))

;; Embedded, the root comes first and the surface keeps its own initial focus.
(define (settings-nodes ui)
  (parameterize ((kit-dark (embedded? ui)))
    (let* ((children (append (if (embedded? ui) (list (divider ui)) (backdrop ui))
                             (navigation ui) (page-area ui)))
           (adopted
            (append-map
             (lambda (nodes)
               (map (lambda (node)
                      (if (assq 'parent node) node (acons 'parent "settings-panel" node)))
                    nodes))
             (filter pair? children)))
           (root
            `((key . "settings-panel") (kind . "group") (children . #())
              (layout . ((direction . "column") (width . ,(root-width ui))
                         (height . ,(root-height ui)))))))
      (list->vector
       (if (embedded? ui)
           (cons root adopted)
           (cons* `((key . "settings-focus") (parent . "settings-panel") (kind . "rect")
                    (bounds . #(0 0 1 1)) (color . #(0 0 0 0)) (input . #t)
                    (autofocus . #t))
                  root
                  adopted))))))

;;; Panel hooks for (hearth panel-host)

(export make-panel panel-nodes panel-data panel-message! panel-activate! panel-worker-specs
        panel-input! panel-tick! panel-closed? panel-start! panel-viewport! panel-input-stale?)

(define (make-panel _name)
  (make-settings-ui #:page (or (getenv "HEARTH_SETTINGS_PAGE") "appearance")))
(define (panel-nodes model) (settings-nodes model))
;; Pages take Wi-Fi passwords and pairing codes.
(define (panel-data model)
  `((sensitive . #t) (surface . "settings") (page . ,(or (current-id model) ""))))
(define (panel-worker-specs model) (settings-worker-specs model))
(define (panel-start! model send!) (settings-start! model send!))
(define (panel-viewport! model w h) (settings-viewport! model w h))
;; Hooks of a surface that draws this panel inside its own.
(define (panel-embed! model x y w h) (settings-embed! model x y w h))
(define (panel-visible! model visible? send!) (settings-visible! model visible? send!))
(define (panel-message! model worker message send!)
  (settings-message! model worker message send!))
(define (panel-activate! model key send!) (settings-activate! model key send!))
(define (panel-input! model message _channel _epoch _applied _sequence send!)
  (settings-input! model message send!))
;; A drag redraws the scene at every step, so its later events name an old one.
(define (panel-input-stale? _model message)
  (let ((event (kit-field-of message "event"))
        (key (kit-field-of message "key")))
    (or (and (member event '("text" "keypress")) #t)
        (and (member event '("drag" "release" "cancel"))
             (string? key)
             (or (string-suffix? "-track" key)
                 (string-prefix? "display/display-tile-" key))
             #t))))
(define (panel-tick! model now) (settings-tick! model now))
(define (panel-closed? model) (settings-closed? model))
