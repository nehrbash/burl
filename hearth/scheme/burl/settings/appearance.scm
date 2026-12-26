(define-module (burl settings appearance)
  #:declarative? #f
  #:use-module (burl settings kit)
  #:use-module (burl settings store)
  #:use-module (burl schemes)
  #:use-module (burl scheme-watch)
  #:use-module (burl panel-kit)
  #:use-module (ice-9 binary-ports)
  #:use-module (ice-9 ftw)
  #:use-module (rnrs bytevectors)
  #:use-module (srfi srfi-1)
  #:use-module (srfi srfi-9)
  #:use-module (srfi srfi-11)
  #:use-module (srfi srfi-13)
  #:export (page-id page-title page-icon make-page page-nodes page-activate! page-input!
            page-tick! page-message! page-worker-specs page-show! page-subtitle page-back!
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

;; What Hearth paints is its own selection; without one, the QML shell's.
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

;; Burl's own wallpaper, from a checkout or the installed QML shell.
(define (featured-wallpaper context)
  (let* ((module (search-path %load-path "burl/settings/appearance.scm"))
         (root (and module (dirname (dirname (dirname (dirname (canonicalize-path module)))))))
         (image "/assets/images/ui/wallpaper.webp"))
    (find file-exists?
          (append
           (let ((named (variable context "BURL_FEATURED_WALLPAPER")))
             (if named (list named) '()))
           (if root
               (list (string-append root image) (string-append (dirname root) image)
                     (string-append (dirname root) "/qs" image))
               '())
           (list (string-append (context-home context) "/.guix-home/profile/share/burl/qs"
                                image))))))

;;; Model

(define-record-type <appearance>
  (%make-appearance context view category offset browse-directory browse-video?
                    files videos current scheme catalog modes variants jobs error
                    variants-open? thumbs thumb-jobs checked)
  appearance?
  (context context)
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
  (variants-open? variants-open? set-variants-open!)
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
           (kit-palette! (assq-ref loaded 'colours) (equal? (assq-ref loaded 'mode) "light"))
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
  (let ((model (%make-appearance context 'main #f 0 #f #f '() '() #f #f '() '() '() '() #f #f
                                 (make-hash-table) '() 0)))
    (reload-scheme! model)
    (set-current! model (current-wallpaper context))
    model))

(define (page-worker-specs _model) '())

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
  (set-variants-open! model #f)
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

(define (pick! model tile)
  (case (car tile)
    ((category)
     (set-category! model (cadr tile))
     (go! model 'category))
    (else
     (set-still! model (caddr tile))
     (go! model 'main))))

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

(define (list-item items key prefix)
  (let ((index (kit-suffix key prefix)))
    (and index (< index (length items)) (list-ref items index))))

(define (turn! model items direction)
  (let ((next (+ (offset model) (* direction per-page))))
    (and (< -1 next (length items))
         (begin (set-offset! model next) #t))))

(define (toggle! model path default)
  (let ((context (context model)))
    (context-set! context path (not (eq? #t (context-setting context path default))))
    #t))

(define (dark-toggle! model)
  (and (not (busy? model))
       (> (length (modes model)) 1)
       (begin
         (set-failure! model #f)
         (run! model 'scheme (scheme-mode-command (if (kit-light?) "dark" "light")))
         #t)))

(define (page-activate! model key _send!)
  (cond
   ((equal? key "appearance-wallpapers")
    (and (context-setting (context model) '("background" "wallpaperEnabled") #t)
         (begin (go! model 'wallpapers) #t)))
   ((equal? key "appearance-colours") (go! model 'colours) #t)
   ((equal? key "appearance-enabled") (toggle! model '("background" "wallpaperEnabled") #t))
   ((equal? key "appearance-transparency")
    (toggle! model '("appearance" "transparency" "enabled") #f))
   ((member key '("appearance-dark" "appearance-scheme-dark")) (dark-toggle! model))
   ((equal? key "appearance-featured")
    (let ((featured (featured-wallpaper (context model))))
      (and featured
           (begin (set-still! model featured) (go! model 'main) #t))))
   ((equal? key "appearance-browse") (browse! model #f) #t)
   ((equal? key "appearance-browse-videos") (browse! model #t) #t)
   ((equal? key "appearance-random")
    (let ((paths (files model)))
      (and (pair? paths)
           (begin
             (set-still! model (list-ref paths (random (length paths)
                                                       (random-state-from-platform))))
             (go! model 'main)
             #t))))
   ((equal? key "appearance-stop")
    (and (not (string-null? (video-path model)))
         (let ((still (clear-video! model)))
           (when (and (string? still) (not (string-null? still))) (apply-still! model still))
           #t)))
   ((equal? key "appearance-previous") (turn! model (paged model) -1))
   ((equal? key "appearance-next") (turn! model (paged model) 1))
   ((list-item (grid model) key "appearance-tile-")
    => (lambda (tile) (pick! model tile) #t))
   ((list-item (videos model) key "appearance-video-")
    => (lambda (path) (set-video! model path) (go! model 'main) #t))
   ((and (eq? (view model) 'browse) (equal? key "appearance-up"))
    (set-browse-directory! model (dirname (browse-directory model)))
    (set-offset! model 0)
    #t)
   ((and (eq? (view model) 'browse) (list-item (browse-entries model) key "appearance-entry-"))
    => (lambda (entry)
         (let ((path (join (browse-directory model) (cdr entry))))
           (if (eq? (car entry) 'directory)
               (begin (set-browse-directory! model path) (set-offset! model 0))
               (begin
                 (if (browse-video? model) (set-video! model path) (set-still! model path))
                 (go! model 'main)))
           #t)))
   ((list-item (catalog model) key "appearance-scheme-")
    => (lambda (entry)
         (and (not (busy? model))
              (begin
                (set-failure! model #f)
                (run! model 'scheme (scheme-select-command (car entry) (cadr entry)))
                #t))))
   ((equal? key "appearance-variant") (set-variants-open! model (not (variants-open? model))) #t)
   ((kit-select-option "appearance-variant" key)
    => (lambda (index)
         (and (< index (length (variants model)))
              (not (busy? model))
              (begin
                (set-variants-open! model #f)
                (run! model 'scheme (scheme-variant-command (list-ref (variants model) index)))
                #t))))
   (else #f)))

(define (paged model)
  (if (eq? (view model) 'browse) (browse-entries model) (grid model)))

(define (speed context)
  (let ((value (context-setting context '("background" "video" "speed") 0.5)))
    (if (real? value) value 0.5)))

(define (page-input! model message _send!)
  (let* ((context (context model))
         (fraction (/ (- (speed context) 0.25) 1.75))
         (next (kit-slider-value "appearance-speed" message fraction 0.1)))
    (cond
     ((and (variants-open? model)
           (equal? (kit-field-of message "event") "keypress")
           (equal? (kit-field-of message "name") "Escape"))
      (set-variants-open! model #f)
      #t)
     (next
      (context-set! context '("background" "video" "speed")
                    (/ (round (* 100 (+ 0.25 (* next 1.75)))) 100.0)))
     (else #f))))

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
         ;; The QML shell and `burl` change these files behind this window.
         (external? (and (> (- now (checked model)) 1000)
                         (let* ((path (current-wallpaper (context model)))
                                (moved? (not (equal? path (current model)))))
                           (set-checked! model now)
                           (when moved? (set-current! model path))
                           (or (reload-scheme! model) moved?)))))
    (or finished? thumbed? started? external?)))

(define (page-message! _model _worker _message _send!) #f)

;;; Nodes

(define (thumb model path)
  (let ((image (and path (hash-ref (thumbs model) path))))
    (and (pair? image) image)))

(define (per-row model)
  (let ((value (context-setting (context model) '("nexus" "wallpapersPerRow") default-per-row)))
    (if (exact-integer? value) (min 8 (max 1 value)) default-per-row)))

(define* (tile-card model key name path current?
                    #:key (width (quotient (- (kit-width) (* 12 (- (per-row model) 1)))
                                           (per-row model)))
                    (height (quotient (* width 9) 16)))
  (let ((image (thumb model path)))
    (kit-column
     (string-append key "-card") `((width . ,width) (gap . 4) (shrink . 0))
     (kit-column
      (string-append key "-frame")
      `((width . ,width) (height . ,height) (align . "center") (justify . "center"))
      (list `((key . ,key) (kind . "rect") (order . 0)
              (color . ,(kit-color (if current? "primaryContainer" "surfaceContainer")))
              (input . #t) (input_role . "button") (transitions . ((offset . 150)))
              (states . ((hover . ((offset . #(0 -2))))
                         (focus . ((color . ,(kit-color "primary"))))))
              (layout . ((position . "absolute") (left . 0) (top . 0) (right . 0) (bottom . 0)))))
      (if image
          (kit-image (string-append key "-image") image
                     #:style `((width . ,(- width 6)) (height . ,(- height 6))))
          (kit-icon (string-append key "-none")
                    (if (eq? (hash-ref (thumbs model) path) 'failed) "hide_image" "wallpaper")
                    #:size 28)))
     (kit-text (string-append key "-name") name #:size 'smaller
               #:color (kit-color (if current? "primary" "onSurface"))))))

(define (flow key cards)
  (cons `((key . ,key) (kind . "group")
          (layout . ((direction . "row") (wrap . #t) (gap . 12) (width . ,(kit-width))
                     (shrink . 0)))
          (children . ,(list->vector (map (lambda (card) (assq-ref (car card) 'key)) cards))))
        (append-map (lambda (card)
                      (map (lambda (node)
                             (if (assq 'parent node) node (acons 'parent key node)))
                           card))
                    cards)))

(define (pager model total)
  (and (> total per-page)
       (kit-button-row
        "appearance-pager"
        (kit-button "appearance-previous" "Previous" #:enabled? (> (offset model) 0))
        (kit-text "appearance-page"
                  (format #f "Page ~a of ~a" (+ 1 (quotient (offset model) per-page))
                          (quotient (+ total per-page -1) per-page))
                  #:color (kit-color "onSurfaceVariant"))
        (kit-button "appearance-next" "Next"
                    #:enabled? (< (+ (offset model) per-page) total)))))

(define (tile-grid model items)
  (let ((shown (page-slice items (offset model))))
    (flow "appearance-grid"
          (map (lambda (tile index)
                 (tile-card model (format #f "appearance-tile-~a" (+ (offset model) index))
                            (if (eq? (car tile) 'category) (capitalised (cadr tile)) (cadr tile))
                            (caddr tile)
                            (equal? (caddr tile) (current model))))
               shown (iota (length shown))))))

(define (error-note model)
  (let ((text (failure model)))
    (and text (kit-note "appearance-error" text #:color (kit-color "error")))))

(define (dark-toggle model key)
  (kit-toggle key "Dark theme" (not (kit-light?))
              #:subtext (and (= (length (modes model)) 1) "This scheme has one appearance.")
              #:enabled? (and (not (busy? model)) (> (length (modes model)) 1))))

(define (number-of value default) (if (real? value) value default))

(define (main-nodes model)
  (let* ((context (context model))
         (shown? (eq? #t (context-setting context '("background" "wallpaperEnabled") #t)))
         (width (min (kit-width) (round (* 0.4 (kit-width) 16/9))))
         (height (quotient (* width 9) 16))
         (image (thumb model (current model))))
    (list
     (kit-column
      "appearance-preview"
      `((width . ,width) (height . ,height) (self . "center") (align . "center")
        (justify . "center") (shrink . 0))
      (list `((key . "appearance-preview-bg") (kind . "rect") (order . 0)
              (color . ,(kit-color "surfaceContainer"))
              (layout . ((position . "absolute") (left . 0) (top . 0) (right . 0) (bottom . 0)))))
      (cond ((not shown?)
             (kit-column "appearance-disabled" '((align . "center") (gap . 4))
                         (kit-icon "appearance-disabled-icon" "hide_image" #:size 40)
                         (kit-text "appearance-disabled-text" "Wallpaper disabled"
                                   #:size 'larger)))
            (image (kit-image "appearance-preview-image" image
                              #:style `((width . ,width) (height . ,height))))
            (else (kit-icon "appearance-preview-wait" "wallpaper" #:size 40))))
     (kit-button-row
      "appearance-actions"
      (kit-button "appearance-wallpapers" "Wallpapers" #:icon "wallpaper" #:enabled? shown?)
      (kit-button "appearance-colours" "Colours" #:icon "palette"))
     (kit-toggle "appearance-enabled" "Display wallpaper" shown?)
     (kit-toggle "appearance-transparency" "Transparency"
                 (eq? #t (context-setting context '("appearance" "transparency" "enabled") #f))
                 #:subtext
                 (format #f "Base ~a, layers ~a"
                         (number-of (context-setting
                                     context '("appearance" "transparency" "base") 0.85)
                                    0.85)
                         (number-of (context-setting
                                     context '("appearance" "transparency" "layers") 0.4)
                                    0.4)))
     (dark-toggle model "appearance-dark")
     (error-note model))))

(define (wallpaper-nodes model)
  (let* ((context (context model))
         (items (tiles model))
         (videos (videos model))
         (active? (not (string-null? (video-path model))))
         (shown (take videos (min per-page (length videos)))))
    (list
     (kit-button-row
      "appearance-sources"
      (kit-button "appearance-browse" "Browse" #:icon "photo_library" #:style 'primary)
      (kit-button "appearance-random" "Random" #:icon "shuffle"
                  #:enabled? (pair? (files model))))
     (let ((featured (featured-wallpaper context)))
       (and featured
            (tile-card model "appearance-featured" "Featured wallpaper"
                       (cons 'featured featured) (equal? featured (current model))
                       #:width (kit-width) #:height (round (* 3/10 (kit-width))))))
     (kit-section "appearance-local" "Local wallpapers" #:first? #t)
     (if (null? items)
         (kit-placeholder "appearance-empty" "hide_image" "No local wallpapers found")
         (tile-grid model items))
     (pager model (length items))
     (kit-section "appearance-live" "Live wallpapers")
     (if (null? videos)
         (kit-placeholder "appearance-no-videos" "movie_off"
                          (format #f "No videos in ~a" (video-directory context)))
         (flow "appearance-videos"
               (map (lambda (path index)
                      (tile-card model (format #f "appearance-video-~a" index) (stem path) path
                                 (equal? path (video-path model))))
                    shown (iota (length shown)))))
     (kit-button-row
      "appearance-video-actions"
      (kit-button "appearance-browse-videos" "Browse videos" #:icon "video_library"
                  #:style 'primary)
      (kit-button "appearance-stop" "Stop" #:icon "stop_circle" #:enabled? active?))
     (and active?
          (kit-slider "appearance-speed" "speed" "Playback speed"
                      (format #f "~ax" (/ (round (* 100 (speed context))) 100.0))
                      (/ (- (speed context) 0.25) 1.75)))
     (error-note model))))

(define (swatch key hex)
  (let ((channel (lambda (i) (/ (string->number (substring hex i (+ i 2)) 16) 255.0))))
    (kit-shape key (circle-commands 12 12 12) 24 24
               (vector (expt (channel 0) 2.2) (expt (channel 2) 2.2) (expt (channel 4) 2.2) 1.0))))

(define (scheme-row model entry index)
  (let* ((key (format #f "appearance-scheme-~a" index))
         (selected? (and (scheme model)
                         (equal? (car entry) (assq-ref (scheme model) 'name))
                         (equal? (cadr entry) (assq-ref (scheme model) 'flavour)))))
    (kit-item key (string-append (car entry) " · " (cadr entry))
              #:icon (if selected? "check_circle" "palette")
              #:selected? selected?
              #:input? (not (busy? model))
              #:trailing
              (filter-map (lambda (role)
                            (let ((hex (assoc-ref (caddr entry) role)))
                              (and hex (swatch (string-append key "-" role) hex))))
                          '("surface" "primary" "secondary" "tertiary")))))

(define (colour-nodes model)
  (let ((variants (variants model)))
    (cons*
     (kit-note "appearance-colour-note"
               (string-append "Colour schemes change panels, text and controls. "
                              "Painted trees, books and tarot cards keep their original colours."))
     (dark-toggle model "appearance-scheme-dark")
     (and (pair? variants)
          (kit-select "appearance-variant" "Variant" variants
                      (and (scheme model)
                           (list-index (lambda (name)
                                         (equal? name (assq-ref (scheme model) 'variant)))
                                       variants))
                      (variants-open? model)
                      #:enabled? (not (busy? model))))
     (error-note model)
     (and (busy? model) (kit-note "appearance-loading" "Loading colours…"))
     (map (lambda (entry index) (scheme-row model entry index))
          (catalog model) (iota (length (catalog model)))))))

(define (browse-nodes model)
  (let* ((entries (browse-entries model))
         (shown (page-slice entries (offset model))))
    (append
     (list
      (kit-note "appearance-browse-path" (browse-directory model))
      (and (not (equal? (browse-directory model) "/"))
           (kit-item "appearance-up" "Parent folder" #:icon "arrow_back")))
     (map (lambda (entry index)
            (kit-item (format #f "appearance-entry-~a" (+ (offset model) index)) (cdr entry)
                      #:icon (cond ((eq? (car entry) 'directory) "folder")
                                   ((browse-video? model) "video_library")
                                   (else "photo_library"))))
          shown (iota (length shown)))
     (list (and (null? entries) (kit-note "appearance-browse-empty" "Nothing to choose here"))
           (pager model (length entries))))))

(define (page-nodes model)
  (apply kit-column "appearance-page-body" `((width . ,(kit-width)) (gap . 6) (shrink . 0))
         (case (view model)
           ((wallpapers) (wallpaper-nodes model))
           ((category) (list (tile-grid model (grid model))
                             (pager model (length (grid model)))
                             (error-note model)))
           ((colours) (colour-nodes model))
           ((browse) (browse-nodes model))
           (else (main-nodes model)))))
