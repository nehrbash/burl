(define-module (burl settings appearance)
  #:declarative? #f
  #:use-module (burl panel-view)
  #:use-module (burl settings kit)
  #:use-module (burl settings rows)
  #:use-module (burl settings store)
  #:use-module (burl schemes)
  #:use-module (burl scheme-watch)
  #:use-module (burl panel-kit)
  #:use-module (hearth components)
  #:use-module (hearth view)
  #:use-module (ice-9 binary-ports)
  #:use-module (ice-9 ftw)
  #:use-module (ice-9 match)
  #:use-module (rnrs bytevectors)
  #:use-module (srfi srfi-1)
  #:use-module (srfi srfi-9)
  #:use-module (srfi srfi-11)
  #:use-module (srfi srfi-13)
  #:export (page-id page-title page-icon make-page page-nodes page-activate! page-input!
            page-tick! page-show! page-subtitle page-back!
            wallpaper-tiles wallpaper-directory base64-encode))

(define page-id "appearance")
(define page-title "Wallpaper & style")
(define page-icon "palette")

(define default-per-row 4)
(define per-page 12)
(define max-files 1000)
(define max-depth 4)
;; Twelve thumbnails must fit one 1 MiB protocol message.
(define max-thumb-bytes 40000)
(define max-thumb-jobs 2)
(define image-extensions '("png" "jpg" "jpeg" "webp" "svg" "bmp" "gif" "avif" "tif" "tiff"))
(define video-extensions '("mp4" "webm" "mkv" "mov" "avi"))

;;; Files

(define (extension? name extensions)
  (let ((dot (string-rindex name #\.)))
    (and dot (member (string-downcase (substring name (+ dot 1))) extensions) #t)))

(define (hidden? name) (string-prefix? "." name))

;; (DIRECTORIES . FILES) of DIRECTORY, both sorted names.
(define (list-directory directory)
  (let ((names (or (false-if-exception
                    (scandir directory (lambda (name) (not (hidden? name)))))
                   '())))
    (let-values (((directories files)
                  (partition
                   (lambda (name)
                     (let ((info (false-if-exception (stat (string-append directory "/" name)))))
                       (and info (eq? (stat:type info) 'directory))))
                   names)))
      (cons directories files))))

;; Image paths under DIRECTORY, at most `max-files`.
(define (scan-images directory)
  (let loop ((queue (list (cons directory 0))) (found '()) (count 0))
    (if (or (null? queue) (>= count max-files))
        (reverse found)
        (let* ((here (caar queue))
               (depth (cdar queue))
               (contents (list-directory here))
               (files (filter (lambda (name) (extension? name image-extensions))
                              (cdr contents)))
               (files (take files (min (length files) (- max-files count)))))
          (loop (append (cdr queue)
                        (if (< depth max-depth)
                            (map (lambda (name) (cons (string-append here "/" name) (+ depth 1)))
                                 (car contents))
                            '()))
                (fold (lambda (name found) (cons (string-append here "/" name) found))
                      found files)
                (+ count (length files)))))))

(define (category-of directory path)
  (let* ((rest (substring path (+ (string-length directory) 1)))
         (slash (string-index rest #\/)))
    (and slash (substring rest 0 slash))))

(define (stem path)
  (let* ((name (basename path)) (dot (string-rindex name #\.)))
    (if (and dot (> dot 0)) (substring name 0 dot) name)))

(define (capitalised text)
  (if (string-null? text)
      text
      (string-append (string-upcase (substring text 0 1)) (substring text 1))))

;; The wallpaper grid of PATHS under DIRECTORY: one (category NAME PATH) per
;; subfolder, then the loose (file NAME PATH) entries, each sorted by name.
(define (wallpaper-tiles directory paths)
  (let ((by-name (lambda (a b) (string<? (cadr a) (cadr b)))))
    (let-values (((nested loose)
                  (partition (lambda (path) (category-of directory path)) paths)))
      (append
       (sort (map (lambda (category)
                    (list 'category category
                          (car (sort (filter (lambda (path)
                                               (equal? (category-of directory path) category))
                                             nested)
                                     (lambda (a b) (string<? (stem a) (stem b)))))))
                  (delete-duplicates (map (lambda (path) (category-of directory path)) nested)))
             by-name)
       (sort (map (lambda (path) (list 'file (stem path) path)) loose) by-name)))))

(define (expand-home path home)
  (cond ((string-prefix? "~" path) (string-append home (substring path 1)))
        ((string-prefix? "$HOME" path) (string-append home (substring path 5)))
        ((string-prefix? "${HOME}" path) (string-append home (substring path 7)))
        (else path)))

(define (variable context name)
  (let ((value ((context-env context) name)))
    (and value (not (string-null? value)) value)))

(define (xdg context name fallback)
  (or (variable context name)
      (string-append (context-home context) "/" fallback)))

(define (wallpaper-directory context)
  (string-trim-right
   (or (variable context "BURL_WALLPAPERS_DIR")
       (let ((configured (context-setting context '("paths" "wallpaperDir") "")))
         (and (string? configured) (not (string-null? configured))
              (expand-home configured (context-home context))))
       (string-append (xdg context "XDG_PICTURES_DIR" "Pictures") "/Wallpapers"))
   #\/))

(define (video-directory context)
  (or (variable context "BURL_VIDEO_WALLPAPERS_DIR")
      (string-append (xdg context "XDG_VIDEOS_DIR" "Videos") "/wallpapers")))

(define (selection-of file)
  (and (file-exists? file)
       (false-if-exception
        (let ((line (car (string-split (call-with-input-file file
                                         (lambda (port)
                                           (let loop ((chars '()) (n 0))
                                             (let ((c (read-char port)))
                                               (if (or (eof-object? c) (> n 4096))
                                                   (list->string (reverse chars))
                                                   (loop (cons c chars) (+ n 1))))))
                                         #:encoding "UTF-8")
                                       #\newline))))
          (and (string-prefix? "/" line) line)))))

;; What Hearth paints is its own selection; without one, the one `burl` made.
(define (current-wallpaper context)
  (let ((state (xdg context "XDG_STATE_HOME" ".local/state")))
    (or (selection-of (string-append state "/hearth/wallpaper/path.txt"))
        (selection-of (string-append state "/burl/wallpaper/path.txt")))))

;;; Thumbnails

(define alphabet "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789+/")

(define (base64-encode bytes)
  (let* ((size (bytevector-length bytes))
         (out (make-string (* 4 (quotient (+ size 2) 3)) #\=))
         (byte (lambda (i) (if (< i size) (bytevector-u8-ref bytes i) 0))))
    (let loop ((i 0) (o 0))
      (if (>= i size)
          out
          (let ((word (+ (ash (byte i) 16) (ash (byte (+ i 1)) 8) (byte (+ i 2))))
                (left (- size i)))
            (do ((n 0 (+ n 1)))
                ((> n (min 3 left)))
              (string-set! out (+ o n)
                           (string-ref alphabet (logand #x3f (ash word (* -6 (- 3 n)))))))
            (loop (+ i 3) (+ o 4)))))))

;; A thumbnail key is a path, or (featured . PATH) for the wide tile.
(define (key-path key) (if (pair? key) (cdr key) key))

(define (thumb-size key)
  (if (pair? key) '(400 . 120) '(192 . 108)))

(define (thumb-file context key)
  (let* ((path (key-path key))
         (info (false-if-exception (stat path))))
    (and info
         (format #f "~a/hearth/settings-thumbs/~a-~a-~a.png"
                 (xdg context "XDG_CACHE_HOME" ".cache")
                 (number->string (string-hash path) 16) (stat:mtime info)
                 (car (thumb-size key))))))

(define (thumb-command context key out)
  (let* ((path (key-path key))
         (size (thumb-size key))
         (box (format #f "~ax~a" (car size) (cdr size))))
    (if (extension? path video-extensions)
        (list "ffmpeg" "-v" "error" "-ss" "1" "-i" path "-frames:v" "1" "-vf"
              (format #f "scale=~a:~a:force_original_aspect_ratio=increase,crop=~a:~a"
                      (car size) (cdr size) (car size) (cdr size))
              "-pix_fmt" "rgb8" "-y" out)
        (list (or (variable context "HEARTH_CONVERT") "convert")
              (string-append path "[0]") "-auto-orient" "-thumbnail" (string-append box "^")
              "-gravity" "center" "-extent" box "-strip" "-colors" "128"
              (string-append "png8:" out)))))

;; The {width,height,png} image of a thumbnail file, or `failed`.
(define (load-thumb key file)
  (or (false-if-exception
       (and (<= 1 (stat:size (stat file)) max-thumb-bytes)
            (let ((bytes (call-with-input-file file get-bytevector-all #:binary #t))
                  (size (thumb-size key)))
              `((width . ,(car size)) (height . ,(cdr size))
                (png . ,(base64-encode bytes))))))
      'failed))

;;; Featured wallpaper

;; Burl's own wallpaper.
(define (featured-wallpaper context)
  (let* ((module (search-path %load-path "burl/settings/appearance.scm"))
         (root (and module (dirname (dirname (dirname (dirname (canonicalize-path module))))))))
    (find (lambda (path) (and path (file-exists? path)))
          (list (variable context "BURL_FEATURED_WALLPAPER")
                (and root (string-append root "/assets/wallpaper.webp"))))))

;;; Model

(define-record-type <appearance>
  (%make-appearance context drawing view category offset browse-directory browse-video?
                    files videos current scheme catalog modes variants jobs error
                    thumbs thumb-jobs checked)
  appearance?
  (context context)
  (drawing drawing)
  (view view set-view!)
  (category category set-category!)
  (offset offset set-offset!)
  (browse-directory browse-directory set-browse-directory!)
  (browse-video? browse-video? set-browse-video!)
  (files files set-files!)
  (videos videos set-videos!)
  (current current set-current!)
  (scheme scheme set-scheme!)
  (catalog catalog set-catalog!)
  (modes modes set-modes!)
  (variants variants set-variants!)
  (jobs jobs set-jobs!)
  (error failure set-failure!)
  (thumbs thumbs)
  (thumb-jobs thumb-jobs set-thumb-jobs!)
  (checked checked set-checked!))

(define (reload-scheme! model)
  (let* ((context (context model))
         (loaded (read-current-scheme
                  (scheme-state-file (context-env context) (context-home context)))))
    (and loaded
         (not (equal? loaded (scheme model)))
         (begin
           (set-scheme! model loaded)
           (kit-light! (equal? (assq-ref loaded 'mode) "light"))
           #t))))

(define (busy? model) (pair? (jobs model)))

;; NAME tells the completion what to do; a failed start is reported at once.
(define (run! model name argv)
  (catch #t
    (lambda ()
      (set-jobs! model (append (jobs model)
                               (list (cons name (context-run (context model) argv))))))
    (lambda _
      (set-failure! model (format #f "Could not run ~a" (car argv))))))

(define (load-catalog! model)
  (unless (assq 'catalog (jobs model))
    (run! model 'catalog scheme-list-command)
    (run! model 'modes scheme-modes-command)
    (run! model 'variants scheme-variants-command)))

(define (make-page context)
  (let ((model (%make-appearance context (make-panel-view) 'main #f 0 #f #f '() '() #f #f
                                 '() '() '() '() #f (make-hash-table) '() 0)))
    (reload-scheme! model)
    (set-current! model (current-wallpaper context))
    model))

(define (first-line text)
  (let ((line (string-trim-both (car (string-split (string-trim text) #\newline)))))
    (if (> (string-length line) 200) (substring line 0 200) line)))

(define (finish-job! model name result)
  (let ((ok? (car result)) (output (cadr result)) (errors (caddr result)))
    (case name
      ((catalog)
       (let ((entries (and ok? (parse-scheme-catalog output))))
         (if entries
             (set-catalog! model entries)
             (set-failure! model "Could not load colour schemes."))))
      ((modes) (when ok? (set-modes! model (parse-scheme-modes output))))
      ((variants) (when ok? (set-variants! model (parse-scheme-variants output))))
      ((frame)
       (let ((frame (string-trim-both output)))
         (if (and ok? (string-prefix? "/" frame))
             (apply-still! model frame)
             (set-failure! model "Could not read a frame from the video"))))
      (else
       (unless ok?
         (set-failure! model
                       (let ((detail (first-line errors)))
                         (if (string-null? detail)
                             "The command failed"
                             detail))))
       (reload-scheme! model)
       (set-current! model (current-wallpaper (context model)))
       (when (eq? name 'scheme) (run! model 'modes scheme-modes-command))))))

(define (poll-jobs! model)
  (let ((done (filter-map (lambda (job)
                            (let ((result (context-poll (context model) (cdr job))))
                              (and result (cons job result))))
                          (jobs model))))
    (and (pair? done)
         (begin
           (set-jobs! model (remove (lambda (job) (assq job done)) (jobs model)))
           (for-each (lambda (entry) (finish-job! model (car (car entry)) (cdr entry))) done)
           #t))))

;;; Wallpaper actions

(define (hearth-wallpaper)
  (or (false-if-exception (string-append (panel-bin-directory) "/hearth-wallpaper"))
      "hearth-wallpaper"))

(define (apply-still! model path)
  (set-current! model path)
  (mark-wallpaper! (context-env (context model)) (context-home (context model)) path)
  (run! model 'wallpaper
        (append (list "burl" "wallpaper" "-f" path)
                (if (context-setting (context model) '("services" "smartScheme") #t)
                    '()
                    '("--no-smart"))))
  (run! model 'paint (list (hearth-wallpaper) "set" path)))

(define (video-path model)
  (let ((path (context-setting (context model) '("background" "video" "path") "")))
    (if (string? path) path "")))

(define (clear-video! model)
  (let ((still (context-setting (context model) '("background" "video" "previousStill") ""))
        (context (context model)))
    (context-set! context '("background" "video" "path") "")
    (context-set! context '("background" "video" "previousStill") "")
    still))

(define (set-still! model path)
  (set-failure! model #f)
  (unless (string-null? (video-path model)) (clear-video! model))
  (apply-still! model path))

(define (set-video! model path)
  (set-failure! model #f)
  (when (string-null? (video-path model))
    (context-set! (context model) '("background" "video" "previousStill")
                  (or (current model) "")))
  (when (context-set! (context model) '("background" "video" "path") path)
    (run! model 'frame (list "burl-video-wallpaper" "-T" path))))

;;; Views

(define (go! model next)
  (set-view! model next)
  (set-offset! model 0)
  (when (memq next '(wallpapers category))
    (set-files! model (scan-images (wallpaper-directory (context model))))
    (set-videos! model
                 (let* ((directory (video-directory (context model)))
                        (names (filter (lambda (name) (extension? name video-extensions))
                                       (cdr (list-directory directory)))))
                   (map (lambda (name) (string-append directory "/" name))
                        (take names (min (length names) max-files))))))
  (when (eq? next 'colours) (load-catalog! model)))

(define (category-files model)
  (let ((directory (wallpaper-directory (context model))))
    (sort (filter (lambda (path)
                    (and (> (string-length path) (string-length directory))
                         (equal? (category-of directory path) (category model))))
                  (files model))
          (lambda (a b) (string<? (stem a) (stem b))))))

(define (tiles model)
  (wallpaper-tiles (wallpaper-directory (context model)) (files model)))

;; The grid entries of the open view, as (KIND NAME PATH).
(define (grid model)
  (case (view model)
    ((category) (map (lambda (path) (list 'file (stem path) path)) (category-files model)))
    ((wallpapers) (tiles model))
    (else '())))

(define (page-slice items start)
  (let ((start (min start (max 0 (- (length items) 1)))))
    (take (drop items start) (min per-page (- (length items) start)))))

(define (browse-entries model)
  (let* ((directory (browse-directory model))
         (contents (list-directory directory))
         (wanted (if (browse-video? model) video-extensions image-extensions))
         (entries (append
                   (map (lambda (name) (cons 'directory name)) (car contents))
                   (map (lambda (name) (cons 'file name))
                        (filter (lambda (name) (extension? name wanted)) (cdr contents))))))
    (take entries (min (length entries) max-files))))

(define (join directory name)
  (string-append (string-trim-right directory #\/) "/" name))

(define (browse! model video?)
  (set-browse-directory! model (context-home (context model)))
  (set-browse-video! model video?)
  (go! model 'browse))

(define (page-subtitle model)
  (case (view model)
    ((wallpapers) "Wallpapers")
    ((category) (capitalised (category model)))
    ((colours) "Colours")
    ((browse) (if (browse-video? model) "Select a video" "Select an image"))
    (else #f)))

(define (page-back! model _send!)
  (go! model (case (view model)
               ((category browse) 'wallpapers)
               (else 'main))))

(define (page-show! model _send!)
  (reload-scheme! model)
  (set-current! model (current-wallpaper (context model))))

(define (dark-toggle! model)
  (set-failure! model #f)
  (run! model 'scheme (scheme-mode-command (if (kit-light?) "dark" "light"))))

(define (speed context)
  (let ((value (context-setting context '("background" "video" "speed") 0.5)))
    (if (real? value) value 0.5)))

(define (perform model)
  (lambda (action _message)
    (let ((context (context model)))
      (match action
        (((and next (or 'wallpapers 'colours))) (go! model next))
        (('category name)
         (set-category! model name)
         (go! model 'category))
        (('still path)
         (set-still! model path)
         (go! model 'main))
        (('video path)
         (set-video! model path)
         (go! model 'main))
        (('random)
         (let ((paths (files model)))
           (set-still! model (list-ref paths (random (length paths) (random-state-from-platform))))
           (go! model 'main)))
        (('stop)
         (let ((still (clear-video! model)))
           (when (and (string? still) (not (string-null? still))) (apply-still! model still))))
        (('browse video?) (browse! model video?))
        (('open directory)
         (set-browse-directory! model directory)
         (set-offset! model 0))
        (('turn by) (set-offset! model (+ (offset model) by)))
        (('dark) (dark-toggle! model))
        (('scheme name flavour)
         (set-failure! model #f)
         (run! model 'scheme (scheme-select-command name flavour)))
        (('variant index)
         (when (< index (length (variants model)))
           (run! model 'scheme (scheme-variant-command (list-ref (variants model) index)))))
        (('speed fraction)
         (context-set! context '("background" "video" "speed")
                       (/ (round (* 100 (+ 0.25 (* fraction 1.75)))) 100.0)))
        (_ (setting-perform! context action))))
    #t))

(define (page-activate! model key _send!)
  (panel-view-event! (drawing model) key (perform model)))

(define (page-input! model message _send!)
  (panel-view-event! (drawing model) message (perform model)))

;;; Ticking: programs and thumbnails

;; The images the open view shows.
(define (wanted model)
  (case (view model)
    ((main) (if (current model) (list (current model)) '()))
    ((wallpapers) (append (let ((featured (featured-wallpaper (context model))))
                            (if featured (list (cons 'featured featured)) '()))
                          (map caddr (page-slice (grid model) (offset model)))
                          (take (videos model) (min per-page (length (videos model))))))
    ((category) (map caddr (page-slice (grid model) (offset model))))
    (else '())))

(define (start-thumb! model path)
  (let* ((context (context model))
         (file (thumb-file context path)))
    (cond
     ((not file) (hash-set! (thumbs model) path 'failed) #t)
     ((file-exists? file) (hash-set! (thumbs model) path (load-thumb path file)) #t)
     (else
      (catch #t
        (lambda ()
          (make-directories (dirname file))
          (set-thumb-jobs!
           model
           (cons (list path file (context-run context (thumb-command context path file)))
                 (thumb-jobs model)))
          #f)
        (lambda _ (hash-set! (thumbs model) path 'failed) #t))))))

(define (poll-thumbs! model)
  (let ((done (filter (lambda (job) (context-poll (context model) (caddr job)))
                      (thumb-jobs model))))
    (for-each (lambda (job)
                (hash-set! (thumbs model) (car job) (load-thumb (car job) (cadr job))))
              done)
    (set-thumb-jobs! model (remove (lambda (job) (memq job done)) (thumb-jobs model)))
    (pair? done)))

(define (request-thumbs! model)
  (let loop ((paths (remove (lambda (path)
                              (or (hash-ref (thumbs model) path)
                                  (assoc path (thumb-jobs model))))
                            (wanted model)))
             (changed? #f))
    (if (or (null? paths) (>= (length (thumb-jobs model)) max-thumb-jobs))
        changed?
        (let ((loaded? (start-thumb! model (car paths))))
          (loop (cdr paths) (or loaded? changed?))))))

(define (page-tick! model now)
  (let* ((finished? (poll-jobs! model))
         (thumbed? (poll-thumbs! model))
         (started? (request-thumbs! model))
         ;; The wallpaper panel and `burl` change these files behind this window.
         (external? (and (> (- now (checked model)) 1000)
                         (let* ((path (current-wallpaper (context model)))
                                (moved? (not (equal? path (current model)))))
                           (set-checked! model now)
                           (when moved? (set-current! model path))
                           (or (reload-scheme! model) moved?)))))
    (or finished? thumbed? started? external?)))

;;; Nodes

(define (thumb model path)
  (let ((image (and path (hash-ref (thumbs model) path))))
    (and (pair? image) image)))

(define (per-row model)
  (let ((value (context-setting (context model) '("nexus" "wallpapersPerRow") default-per-row)))
    (if (exact-integer? value) (min 8 (max 1 value)) default-per-row)))

(define* (tile-card model key name action current?
                    #:key (width (quotient (- (kit-width) (* 12 (- (per-row model) 1)))
                                           (per-row model)))
                    (height (quotient (* width 9) 16)))
  (let ((picture (thumb model key)))
    (column #:press action #:hover #f #:focus #f #:lift 2 #:width width #:gap 4 #:shrink 0
      (row #:width width #:height height #:align "center" #:justify "center" #:shrink 0
           #:fill (if current? 'primary-soft 'surface) #:focus 'primary
        (if picture
            (image picture #:width (- width 6) #:height (- height 6) #:shrink 0)
            (icon (if (eq? (hash-ref (thumbs model) key) 'failed) "hide_image" "wallpaper")
                  #:size 28)))
      (text name #:size 'smaller #:tone (if current? 'primary 'text)))))

(define (flow cards) (row #:wrap #t #:gap 12 #:shrink 0 cards))

(define (page-turner model total)
  (pager (quotient (offset model) per-page) (ceiling-quotient total per-page)
         (list 'turn (- per-page)) (list 'turn per-page)))

(define (tile-grid model items)
  (flow (map (match-lambda
               ((kind name path)
                (tile-card model path (if (eq? kind 'category) (capitalised name) name)
                           (if (eq? kind 'category) (list 'category name) (list 'still path))
                           (equal? path (current model)))))
             (page-slice items (offset model)))))

(define (error-note model)
  (and (failure model) (note (failure model) #:tone 'danger)))

(define (dark-toggle model)
  (let ((both? (> (length (modes model)) 1)))
    (form-toggle "Dark theme" (not (kit-light?)) (and both? (not (busy? model)) '(dark))
                 #:detail (and (= (length (modes model)) 1) "This scheme has one appearance."))))

(define (main-view model)
  (let* ((context (context model))
         (shown? (setting-value context '("background" "wallpaperEnabled") #t))
         (width (min (kit-width) (round (* 0.4 (kit-width) 16/9))))
         (height (quotient (* width 9) 16))
         (picture (thumb model (current model)))
         (number (lambda (name default)
                   (setting-value context (list "appearance" "transparency" name) default))))
    (form
     #:gap 6
     (row #:width width #:height height #:self "center" #:align "center" #:justify "center"
          #:shrink 0 #:fill 'surface
       (cond ((not shown?)
              (column #:align "center" #:gap 4
                (icon "hide_image" #:size 40)
                (text "Wallpaper disabled" #:size 'larger)))
             (picture (image picture #:width width #:height height #:shrink 0))
             (else (icon "wallpaper" #:size 40))))
     (button-row
      (form-button "Wallpapers" (and shown? '(wallpapers)) #:glyph "wallpaper")
      (form-button "Colours" '(colours) #:glyph "palette"))
     (setting-toggle context '("background" "wallpaperEnabled") #t "Display wallpaper")
     (setting-toggle context '("appearance" "transparency" "enabled") #f "Transparency"
                     #:detail (format #f "Base ~a, layers ~a"
                                      (number "base" 0.85) (number "layers" 0.4)))
     (dark-toggle model)
     (error-note model))))

(define (wallpaper-view model)
  (let* ((context (context model))
         (items (tiles model))
         (videos (videos model))
         (active? (not (string-null? (video-path model))))
         (featured (featured-wallpaper context)))
    (form
     #:gap 6
     (button-row
      (form-button "Browse" '(browse #f) #:glyph "photo_library" #:tone 'primary)
      (form-button "Random" (and (pair? (files model)) '(random)) #:glyph "shuffle"))
     (and featured
          (tile-card model (cons 'featured featured) "Featured wallpaper" (list 'still featured)
                     (equal? featured (current model))
                     #:width (kit-width) #:height (round (* 3/10 (kit-width)))))
     (section "Local wallpapers" #:first? #t)
     (if (null? items)
         (form-row (placeholder "hide_image" "No local wallpapers found" #:grow 1))
         (tile-grid model items))
     (page-turner model (length items))
     (section "Live wallpapers")
     (if (null? videos)
         (form-row (placeholder "movie_off" (format #f "No videos in ~a" (video-directory context))
                                #:grow 1))
         (flow (map (lambda (path)
                      (tile-card model path (stem path) (list 'video path)
                                 (equal? path (video-path model))))
                    (take videos (min per-page (length videos))))))
     (button-row
      (form-button "Browse videos" '(browse #t) #:glyph "video_library" #:tone 'primary)
      (form-button "Stop" (and active? '(stop)) #:glyph "stop_circle"))
     (and active?
          (form-slider "speed" "Playback speed"
                       (format #f "~ax" (/ (round (* 100 (speed context))) 100.0))
                       (/ (- (speed context) 0.25) 1.75) '(speed) #:step 0.1))
     (error-note model))))

(define (swatch hex)
  (let ((channel (lambda (i) (expt (/ (string->number (substring hex i (+ i 2)) 16) 255.0) 2.2))))
    (path (circle-commands 12 12 12) 24 24
          #:tone (vector (channel 0) (channel 2) (channel 4) 1.0))))

(define (scheme-row model entry)
  (match entry
    ((name flavour colours)
     (let ((selected? (and (scheme model)
                           (equal? name (assq-ref (scheme model) 'name))
                           (equal? flavour (assq-ref (scheme model) 'flavour)))))
       (form-item (string-append name " · " flavour)
                  (and (not (busy? model)) (list 'scheme name flavour))
                  #:glyph (if selected? "check_circle" "palette") #:selected? selected?
                  (filter-map (lambda (role) (and=> (assoc-ref colours role) swatch))
                              '("surface" "primary" "secondary" "tertiary")))))))

(define (colour-view model)
  (let ((variants (variants model)))
    (form
     #:gap 6
     (note (string-append "Colour schemes change panels, text and controls. "
                          "Painted trees, books and tarot cards keep their original colours."))
     (dark-toggle model)
     (and (pair? variants)
          (form-select "Variant" variants
                       (and (scheme model)
                            (list-index (lambda (name)
                                          (equal? name (assq-ref (scheme model) 'variant)))
                                        variants))
                       (and (not (busy? model)) '(variant))))
     (error-note model)
     (and (busy? model) (note "Loading colours…"))
     (map (lambda (entry) (scheme-row model entry)) (catalog model)))))

(define (browse-view model)
  (let ((directory (browse-directory model))
        (entries (browse-entries model)))
    (form
     #:gap 6
     (note directory)
     (and (not (equal? directory "/"))
          (form-item "Parent folder" (list 'open (dirname directory)) #:glyph "arrow_back"))
     (map (match-lambda
            ((kind . name)
             (let ((folder? (eq? kind 'directory))
                   (video? (browse-video? model)))
               (form-item name
                          (list (cond (folder? 'open) (video? 'video) (else 'still))
                                (join directory name))
                          #:glyph (cond (folder? "folder")
                                        (video? "video_library")
                                        (else "photo_library"))))))
          (page-slice entries (offset model)))
     (and (null? entries) (note "Nothing to choose here"))
     (page-turner model (length entries)))))

;; Keyed by view so that a menu or switch of one does not carry into the next.
(define (page-nodes model)
  (page-view-nodes!
   (drawing model) page-id
   (column
     (each (shown (list (view model)) #:key shown)
       (case shown
         ((wallpapers) (wallpaper-view model))
         ((category) (let ((items (grid model)))
                       (form #:gap 6
                             (tile-grid model items)
                             (page-turner model (length items))
                             (error-note model))))
         ((colours) (colour-view model))
         ((browse) (browse-view model))
         (else (main-view model)))))))
