(define-module (burl panels settings)
  #:declarative? #f
  #:use-module (burl panel-view)
  #:use-module (burl settings kit)
  #:use-module (burl settings store)
  #:use-module ((burl ornament) #:select (brass))
  #:use-module ((burl tokens) #:select (art-color))
  #:use-module (hearth components)
  #:use-module (hearth theme)
  #:use-module (hearth view)
  #:use-module ((hearth view-host) #:select (current-tones))
  #:use-module (ice-9 match)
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
  (%make-settings store drawing pages current search target width height embedded closed?
                  workers checked)
  settings?
  (store store)
  (drawing drawing)
  (pages pages)
  (current current-id set-current!)
  (search search)
  (target target set-target!)
  (width width set-width!)
  (height height set-height!)
  ;; Drawn inside another surface.
  (embedded embedded? set-embedded!)
  (closed? settings-closed? set-closed!)
  (workers workers set-workers!)
  (checked checked set-checked!))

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
    (%make-settings (context-store context) (make-panel-view) loaded first (make-text-editor)
                    'page 1344 756 #f #f '() 0)))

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
(define (settings-embed! ui _x _y w h)
  (set-embedded! ui #t)
  (settings-viewport! ui w h))

;;; Geometry

(define (root-width ui) (max 320 (- (width ui) (if (embedded? ui) 0 24))))
(define (root-height ui) (max 240 (- (height ui) (if (embedded? ui) 0 24))))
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
  (parameterize ((kit-width (content-width ui)))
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
           (show! ui send!))
         #t)))

(define (subtitle page) (and page (call-hook page 'page-subtitle #f)))

(define (back! ui send!)
  (let ((page (current-page ui)))
    (and (subtitle page)
         (begin (call-hook page 'page-back! #f send!)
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

(define (perform ui send!)
  (lambda (action message)
    (match action
      ;; Text and the wheel reach the box too and must not take over typing.
      ('search (and (or (string? message)
                        (member (kit-field-of message "event") '("press" "activate")))
                    (begin (set-target! ui 'search) #t)))
      ('clear (editor-set-text! (search ui) "") #t)
      ('close (close! ui send!))
      ('back (back! ui send!))
      (('open id) (set-target! ui 'page) (select! ui id send!)))))

(define (activate! ui key send!)
  ;; The search box takes input rather than presses, which would make Space press it.
  (match (panel-view-action (drawing ui) key)
    (#f
     (set-target! ui 'page)
     (let ((page (current-page ui)))
       (and page
            (within-page ui (lambda () (call-hook page 'page-activate! #f key send!))))))
    (action ((perform ui send!) action key))))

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
     ((and (member event '("text" "keypress"))
           ;; Tab gives the box the keyboard without pressing it.
           (or (eq? (target ui) 'search)
               (eq? 'search (panel-view-action (drawing ui) (kit-field-of message "key")))))
      (set-target! ui 'search)
      (if (equal? name "Return")
          (let ((results (settings-results ui)))
            (and (pair? results)
                 (begin (set-target! ui 'page) (select! ui (car results) send!))))
          (kit-editor-message! (search ui) message #:limit 128)))
     (else (or (panel-view-event! (drawing ui) message (perform ui send!))
               (page-input ui message send!))))))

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
  (let* ((reloaded? (and (> (- now (checked ui)) 1000)
                         (begin (set-checked! ui now)
                                (store-refresh! (store ui)))))
         (paged (fold (lambda (page changed?)
                        (let ((redraw? (call-hook page 'page-tick! #f now)))
                          (or (and redraw? (equal? (page-ref-id page) (current-id ui)))
                              changed?)))
                      #f
                      (pages ui))))
    (or reloaded? paged)))

;;; Window

(define (absolute x y w h)
  `((position . "absolute") (left . ,x) (top . ,y) (width . ,w) (height . ,h)))

(define (rect key x y w h color order)
  `((key . ,key) (kind . "rect") (order . ,order) (color . ,color)
    (layout . ,(absolute x y w h))))

(define (art-path key x y w h color order commands fill?)
  `((key . ,key) (kind . "path") (order . ,order) (color . ,color)
    (bounds . ,(vector 0 0 w h))
    (path . ((commands . ,(list->vector commands)) (fill . ,fill?)
             ,@(if fill? '() '((stroke . ((width . 1)))))))
    (layout . ,(absolute x y w h))))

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
       `((key . ,key) (kind . "image") (order . ,order)
         (image . ((asset . ,name))) (source . ,(cover source w h))
         (color . ,(vector 1.0 1.0 1.0 opacity))
         (layout . ,(absolute x y w h)))))

;; Wood and parchment are baked into the art, so schemes do not change them.
(define (painted hex)
  (theme-linear-color
   (vector (/ (ash hex -16) 255.0) (/ (logand (ash hex -8) 255) 255.0)
           (/ (logand hex 255) 255.0) 1.0)))

(define (inked token alpha)
  (let ((c (theme-color token)))
    (vector (vector-ref c 0) (vector-ref c 1) (vector-ref c 2) alpha)))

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
  (list
   (art-path "settings-frame-outer" x y w h (brass 0.45) -4 (inset-outline w h 0.5 2) #f)
   (art-path "settings-frame-inner" x y w h (brass 0.14) -4 (inset-outline w h 6 2) #f)
   (art-path "settings-frame-studs" x y w h (brass 0.75) -4
         (append (diamond 18 18 2) (diamond (- w 18) 18 2)
                 (diamond 18 (- h 18) 2) (diamond (- w 18) (- h 18) 2))
         #t)))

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
    (art-path "settings-seal" x y size size (brass 0.04) -6
          (append (ring 0.98) (ring 0.88) (ring 0.65) ticks (diamond half half (* size 0.34)))
          #f)))

(define (backdrop ui)
  (let* ((w (root-width ui)) (h (root-height ui))
         (px (page-x ui)) (pw (page-width ui)) (ph (page-height ui))
         (light? (> (vector-ref (theme-color 'surface) 1) 0.2))
         (seal (quotient (* 55 (min pw ph)) 100))
         (strip (lambda (suffix dx width alpha)
                  (rect (string-append "settings-spine-" suffix) (+ (- px 16) dx) 12 width ph
                        (inked 'background alpha) -5))))
    (append
     (filter
      identity
      (list (rect "settings-cover-edge" 0 0 w h (theme-color 'primary) -12)
            (rect "settings-cover" 1 1 (- w 2) (- h 2) (theme-color 'background) -11)
            (art "settings-foil" "woodland/settings-foil.png" '(0 0 1536 1024)
                 ;; Blended in linear light, this is what 0.15 over black is in sRGB.
                 8 8 (+ (nav-width ui) 40) (- h 16) (if light? 0.06 0.03) -10)
            (rect "settings-leaf" (- px 5) 16 (+ pw 10) (+ ph 1)
                  (painted (if light? #xd9c391 #x4a3425)) -9)
            (rect "settings-page" px 12 pw ph (painted (if light? #xead9b5 #x2f2117)) -8)
            (art "settings-paper" "woodland/settings-page.png" '(410 220 860 560)
                 px 12 pw ph (if light? 0.08 0.75) -7)
            (celestial-seal (+ px (- pw seal 24)) (+ 12 (- ph seal 24)) seal)
            (strip "a" 0 9 0.3)
            (strip "b" 9 10 0.85)
            (strip "c" 19 9 0.3)))
     (occult-frame px 12 pw ph))))

(define (engraving height)
  (let ((mid (/ height 2.0)))
    (append (line 8 2 8 (- mid 9)) (line 8 (+ mid 9) 8 (- height 2))
            (diamond 8 mid 5) (line 1 mid 15 mid)
            (list (vector "M" 8 (- mid 9)) (vector "Q" 1 (- mid 14) 5 (- mid 20))
                  (vector "M" 8 (+ mid 9)) (vector "Q" 1 (+ mid 14) 5 (+ mid 20))))))

(define nav-row-height 54)

(define (nav-item ui page first-of-category?)
  (define selected? (equal? (page-ref-id page) (current-id ui)))
  (define w (nav-width ui))
  (column
   #:pad (vector (if first-of-category? 12 0) 0 0 0) #:shrink 0
   (row
    #:press (list 'open (page-ref-id page)) #:height nav-row-height #:align "center" #:gap 12
    #:pad #(4 8 4 24) #:hover (tint 'text 0.06) #:focus (tint 'primary 0.18)
    (and selected?
         (path (list->vector (engraving (- nav-row-height 16))) 16 (- nav-row-height 16) 1
               #:at #(0 0) #:tone (tint 'primary 0.85)))
    (icon (page-ref-icon page) #:size 20 #:width 24
          #:filled (not (equal? (page-ref-id page) "bluetooth"))
          #:tone (if selected? 'primary 'text-muted))
    (column
     #:grow 1 #:basis 0 #:min-width 0
     (text (page-ref-title page) #:tone (if selected? 'primary 'text))
     (and (> w 250) (text (page-ref-description page) #:size 'small #:tone 'text-muted))))))

(define (navigation ui)
  (define w (nav-width ui))
  (define query (settings-query ui))
  (define typing? (eq? (target ui) 'search))
  (define shown (map (lambda (id) (find-page ui id)) (settings-results ui)))
  (define x (nav-x ui))
  (define search-top (if (embedded? ui) 0 68))
  (define list-top (+ search-top 52))
  ;; The embedded window lies on dark art, where the scheme's grounds look foreign.
  (define ground
    (cond ((embedded? ui) (painted (if typing? #x3a2c22 #x1b1412)))
          (typing? 'surface-raised)
          (else 'background)))
  (list
   (and (not (embedded? ui))
        (column #:at #(32 26) #:width w #:height 26
          (text "SETTINGS" #:size 'large #:spacing 3 #:tone 'primary)))
   (row
    #:at (vector x search-top) #:width w #:height 40 #:align "center" #:gap 8 #:pad #(0 12 0 12)
    #:fill ground #:hover ground #:input 'search
    (icon "search" #:tone 'text-muted)
    (column #:grow 1 #:basis 0 #:min-width 0
      (field-text query (and typing? (editor-cursor (search ui))) "Search settings"))
    (and (not (string-null? query))
         (icon-button "close" "Clear search" 'clear #:size 24 #:icon-size 16 #:tone 'text-muted)))
   (scroll
    #:at (vector x list-top) #:width w
    #:height (max 40 (- (root-height ui) list-top (if (embedded? ui) 0 24)))
    (if (null? shown)
        (text "No settings found" #:overflow "wrap")
        (map (lambda (page previous)
               (nav-item ui page (and previous (not (equal? (page-ref-category page)
                                                            (page-ref-category previous))))))
             shown (cons #f (drop-right shown 1)))))))

(define (round-button glyph label action x y)
  (row #:at (vector x y) #:press action #:tip label #:width 36 #:height 36
       #:align "center" #:justify "center" #:hover (tint 'primary 0.12) #:focus (tint 'primary 0.25)
    (icon glyph #:size 22 #:tone 'primary)))

;; The page's own nodes, its root as wide as the column.
(define (page-body ui width)
  (let* ((page (current-page ui))
         (nodes (and page (within-page ui (lambda () (call-hook page 'page-nodes #f))))))
    (cond ((not page) (note "No settings pages are available"))
          ((pair? nodes)
           (let ((root (car nodes)))
             (embed (cons (acons 'layout (acons 'width width (alist-delete 'width (assq-ref root 'layout)))
                                 (alist-delete 'layout root))
                          (cdr nodes))
                    #:shrink 0)))
          (else (note "This page could not be shown" #:tone 'danger)))))

(define (page-area ui)
  (define page (current-page ui))
  (define sub (subtitle page))
  (define inside? (embedded? ui))
  (define left (+ (page-x ui) (content-inset ui)))
  (define cw (content-width ui))
  (define top (if inside? 44 72))
  (define tall (max 40 (- (root-height ui) top (if inside? 0 24))))
  (define problem (store-error (store ui)))
  (list
   (and sub (round-button "arrow_back" "Back" 'back left (if inside? 0 28)))
   (column #:at (vector (if sub (+ left 48) left) (if inside? 2 30))
           #:width (max 80 (- cw (if inside? 48 96))) #:height 36
     (text (or sub (if page (page-ref-title page) "Settings")) #:size 'extra-large))
   (and (not inside?)
        (round-button "close" "Close" 'close (+ (page-x ui) (page-width ui) -52) 28))
   ;; Keyed by page, so a new one scrolls from the top and comes in.
   (each (name (list (format #f "~a ~a" (current-id ui) (or sub ""))) #:key name)
     (scroll #:at (vector left top) #:width cw #:height tall #:enter 300
       (and problem (note problem #:tone 'danger))
       (page-body ui cw)))))

(define (window-view ui)
  (define w (root-width ui))
  (define h (root-height ui))
  (column
   #:width w #:height h
   (if (embedded? ui)
       (row #:at (vector (+ (nav-width ui) 12) 0) #:width 1 #:height h #:fill (tint 'primary 0.35))
       (embed (backdrop ui) #:at #(0 0) #:width w #:height h))
   (navigation ui)
   (page-area ui)))

;; Embedded, the surface keeps its own initial focus.
(define (settings-nodes ui)
  (parameterize ((current-tones (if (embedded? ui) art-color (current-tones))))
    (panel-view-nodes! (drawing ui) "settings-panel" (window-view ui)
                       #:focus? (not (embedded? ui)))))

;;; Panel hooks for (hearth panel-host)

(export make-panel panel-nodes panel-data panel-message! panel-activate! panel-worker-specs
        panel-input! panel-tick! panel-closed? panel-start! panel-viewport! panel-input-stale?)

(define (make-panel _name)
  (make-settings-ui #:page (or (getenv "HEARTH_SETTINGS_PAGE") "appearance")))
(define (panel-nodes model) (list->vector (capture-escape (vector->list (settings-nodes model)))))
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
;; A drag or typing redraws the scene, so later events name an old one. The pages' controls are
;; unknown here; of the window's own only the search box takes these.
(define (panel-input-stale? model message)
  (and (member (kit-field-of message "event") '("text" "keypress" "drag" "release" "cancel"))
       (or (panel-view-stale? (drawing model) message)
           (not (assoc-ref (panel-view-actions (drawing model)) (kit-field-of message "key"))))))
(define (panel-tick! model now) (settings-tick! model now))
(define (panel-closed? model) (settings-closed? model))
