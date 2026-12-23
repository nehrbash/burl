(define-module (burl launcher images)
  #:use-module (burl launcher sources node)
  #:use-module (ice-9 binary-ports)
  #:use-module (ice-9 ftw)
  #:use-module (ice-9 q)
  #:use-module (rnrs bytevectors)
  #:use-module (srfi srfi-1)
  #:use-module (srfi srfi-9)
  #:use-module (srfi srfi-13)
  #:export (make-images images-request! images-lookup images-prune! images-cache-directory
            icon-directories resolve-icon image-format cover-url-allowed? conversion-commands))

;; Square PNGs for the graph, made a few at a time and announced only once
;; finished. A 256 px tile first; the 512 px one after every tile.

(define tile-size 256)
(define hires-size 512)
(define max-active 3)
(define max-queued 2200)
(define batch-size 64)
(define flush-ms 40)
(define max-age (* 30 24 3600))

(define (images-cache-directory host)
  (string-append (or (host-env host "XDG_CACHE_HOME")
                     (string-append (host-home host) "/.cache"))
                 "/burl/launcher"))

;;; Icon themes

(define (file-type path)
  (let ((info (stat path #f))) (and info (stat:type info))))

(define (subdirectories path)
  (filter-map (lambda (name)
                (let ((child (string-append path "/" name)))
                  (and (eq? (file-type child) 'directory) child)))
              (or (scandir path (lambda (name) (not (member name '("." ".."))))) '())))

(define (data-directories env home)
  (delete-duplicates
   (remove string-null?
           (append
            (list (or (env "XDG_DATA_HOME") (string-append home "/.local/share")))
            (string-split (or (env "XDG_DATA_DIRS") "") #\:)
            (list (string-append home "/.guix-home/profile/share")
                  "/run/current-system/profile/share")))))

(define (theme-parents bases theme)
  (or (any (lambda (base)
             (let ((text (read-text-file (string-append base "/" theme "/index.theme") 1048576)))
               (and text
                    (or (any (lambda (line)
                               (and (string-prefix? "Inherits=" line)
                                    (remove string-null?
                                            (map string-trim-both
                                                 (string-split (substring line 9) #\,)))))
                             (string-split text #\newline))
                        '()))))
           bases)
      '()))

(define (theme-chain bases theme)
  (let loop ((pending (list theme)) (chain '()))
    (cond ((or (null? pending) (>= (length chain) 8))
           (let ((chain (reverse chain)))
             (if (member "hicolor" chain) chain (append chain '("hicolor")))))
          ((member (car pending) chain) (loop (cdr pending) chain))
          (else (loop (append (cdr pending) (theme-parents bases (car pending)))
                      (cons (car pending) chain))))))

;; Scalable art first, then the largest; application icons before others.
(define (directory-score path)
  (if (string-contains path "symbolic")
      -1
      (let* ((size (cond ((string-contains path "scalable") 10000)
                         (else (let ((digits (string-tokenize path char-set:digit)))
                                 (if (pair? digits)
                                     (min 4096 (string->number (last (take digits
                                                                           (min 2 (length digits))))))
                                     0))))))
        (+ size (if (string-contains path "apps") 1/2 0)))))

(define (theme-directories base theme)
  (let ((root (string-append base "/" theme)))
    (if (eq? (file-type root) 'directory)
        (let ((first (subdirectories root)))
          (append first (append-map subdirectories first)))
        '())))

;; The directories to search for theme icons, best first.
(define (icon-directories env home)
  (let* ((data (data-directories env home))
         (bases (cons (string-append home "/.icons")
                      (map (lambda (directory) (string-append directory "/icons")) data)))
         (theme (or (env "HEARTH_ICON_THEME") "hicolor")))
    (append
     (append-map
      (lambda (name)
        (let ((scored (filter-map (lambda (directory)
                                    (let ((score (directory-score
                                                  (substring directory
                                                             (string-contains directory name)))))
                                      (and (>= score 0) (cons score directory))))
                                  (append-map (lambda (base) (theme-directories base name))
                                              bases))))
          (map cdr (stable-sort scored (lambda (a b) (> (car a) (car b)))))))
      (theme-chain bases theme))
     (map (lambda (directory) (string-append directory "/pixmaps")) data))))

(define (resolve-icon name directories)
  (cond
   ((string-prefix? "/" name) (and (eq? (file-type name) 'regular) name))
   ((or (string-index name #\/) (member name '("" "." ".."))) #f)
   (else
    (let ((stem (if (or (string-suffix? ".png" name) (string-suffix? ".svg" name))
                    (string-drop-right name 4)
                    name)))
      (any (lambda (directory)
             (any (lambda (suffix)
                    (let ((path (string-append directory "/" stem suffix)))
                      (and (eq? (file-type path) 'regular) path)))
                  '(".svg" ".png")))
           directories)))))

;;; Conversions

;; The format by content, so ImageMagick never chooses a coder by itself.
(define (image-format path)
  (let ((head (false-if-exception
               (call-with-input-file path
                 (lambda (port) (get-bytevector-n port 256))
                 #:binary #t))))
    (and (bytevector? head)
         (let* ((bytes (bytevector->u8-list head))
                (text (list->string (map integer->char bytes)))
                (starts? (lambda (prefix) (string-prefix? prefix text))))
           (cond ((starts? (string (integer->char #x89) #\P #\N #\G)) "png")
                 ((starts? (string (integer->char #xff) (integer->char #xd8) (integer->char #xff)))
                  "jpg")
                 ((starts? "GIF8") "gif")
                 ((and (starts? "RIFF") (>= (string-length text) 12)
                       (string=? (substring text 8 12) "WEBP"))
                  "webp")
                 ((starts? "BM") "bmp")
                 ((or (starts? (string #\I #\I #\* #\nul)) (starts? (string #\M #\M #\nul #\*)))
                  "tiff")
                 ((or (string-contains text "<svg") (starts? "<?xml")
                      (string-suffix-ci? ".svg" path))
                  "svg")
                 (else #f))))))

(define (cover-url-allowed? url)
  (let* ((head "https://")
         (rest (and (string-prefix? head url) (substring url (string-length head))))
         (slash (and rest (string-index rest #\/))))
    (and slash
         (let ((host (substring rest 0 slash)))
           (and (or (member host '("i.scdn.co" "mosaic.scdn.co"))
                    (and (string-prefix? "image-cdn-" host)
                         (string-suffix? ".spotifycdn.com" host)
                         (string-every (lambda (char)
                                         (or (char<=? #\a char #\z) (char<=? #\0 char #\9)
                                             (and (memv char '(#\- #\.)) #t)))
                                       host)))
                (string-every (lambda (char)
                                (or (char<=? #\a char #\z) (char<=? #\A char #\Z)
                                    (char<=? #\0 char #\9) (and (memv char '(#\/ #\_ #\. #\-)) #t)))
                              (substring rest slash)))))))

;; The commands that turn SOURCE of FORMAT into a SIZE square at TARGET.
(define (conversion-commands kind format source target size)
  (let ((square (string-append (number->string size) "x" (number->string size)))
        (png (string-append "PNG32:" target))
        (limits '("convert" "-limit" "memory" "256MiB" "-limit" "map" "512MiB")))
    (cond
     ((equal? format "svg")
      (let ((raster (string-append target ".svg.png")))
        (list (list "rsvg-convert" "-w" (number->string size) "-h" (number->string size)
                    "--keep-aspect-ratio" "-f" "png" "-o" raster source)
              (append limits (list (string-append "png:" raster "[0]") "-background" "none"
                                   "-gravity" "center" "-extent" square png)))))
     (else
      (list (append limits
                    (list (string-append format ":" source "[0]"))
                    (if (eq? kind 'icon)
                        (list "-resize" square "-background" "none")
                        (list "-thumbnail" (string-append square "^")))
                    (list "-gravity" "center" "-extent" square "-strip" png)))))))

;;; The queue

(define-record-type <images>
  (%make-images host directory announce records queues queued active directories batch
                flush-pending?)
  images?
  (host images-host) (directory images-directory) (announce images-announce)
  ;; id -> #(spec tile hires)
  (records images-records)
  (queues images-queues)
  (queued images-queued set-images-queued!)
  (active images-active set-images-active!)
  (directories images-icon-directories set-images-icon-directories!)
  (batch images-batch set-images-batch!)
  (flush-pending? images-flush-pending? set-images-flush-pending!))

;; ANNOUNCE receives a list of (ID IMAGE HIRES-or-#f).
(define (make-images host announce)
  (let ((directory (images-cache-directory host)))
    (let make ((path directory))
      (unless (or (string-null? path) (file-exists? path))
        (make (dirname path))
        (false-if-exception (mkdir path #o700))))
    (%make-images host directory announce (make-hash-table)
                  ;; Tile levels before the hires ones.
                  (list->vector (map (lambda (level) (make-q)) (iota 8)))
                  0 0 #f '() #f)))

(define (images-prune! images)
  (let ((directory (images-directory images))
        (oldest (- (current-time) max-age)))
    (for-each (lambda (name)
                (let* ((path (string-append directory "/" name))
                       (info (stat path #f)))
                  (when (and info (eq? (stat:type info) 'regular)
                             (or (< (stat:mtime info) oldest) (string-contains name ".tmp")))
                    (false-if-exception (delete-file path)))))
              (or (scandir directory) '()))))

(define (images-lookup images id)
  (let ((record (hash-ref (images-records images) id)))
    (if record
        (values (vector-ref record 1) (vector-ref record 2))
        (values #f #f))))

(define (flush! images)
  (set-images-flush-pending! images #f)
  (let ((batch (reverse (images-batch images))))
    (set-images-batch! images '())
    (let loop ((rest batch))
      (when (pair? rest)
        (let ((count (min batch-size (length rest))))
          ((images-announce images)
           (filter-map (lambda (id)
                         (let ((record (hash-ref (images-records images) id)))
                           (and record (vector-ref record 1)
                                (list id (vector-ref record 1) (vector-ref record 2)))))
                       (take rest count)))
          (loop (drop rest count)))))))

(define (finished! images id spec size name)
  (let ((record (hash-ref (images-records images) id)))
    (when (and record (equal? (vector-ref record 0) spec))
      (vector-set! record (if (= size tile-size) 1 2) (string-append "launcher:" name))
      (unless (member id (images-batch images))
        (set-images-batch! images (cons id (images-batch images))))
      (unless (images-flush-pending? images)
        (set-images-flush-pending! images #t)
        (host-after (images-host images) flush-ms (lambda () (flush! images)))))))

(define (enqueue! images level task)
  (when (< (images-queued images) max-queued)
    (enq! (vector-ref (images-queues images) level) task)
    (set-images-queued! images (+ 1 (images-queued images)))))

(define (dequeue! images)
  (let loop ((level 0))
    (and (< level (vector-length (images-queues images)))
         (let ((queue (vector-ref (images-queues images) level)))
           (if (q-empty? queue)
               (loop (+ level 1))
               (begin (set-images-queued! images (- (images-queued images) 1))
                      (deq! queue)))))))

(define (run-commands images commands done)
  (if (null? commands)
      (done #t)
      (host-run (images-host images) (car commands)
                (lambda (status output)
                  (if (eqv? status 0)
                      (run-commands images (cdr commands) done)
                      (done #f)))
                #:timeout-ms 20000 #:max-output 4096)))

(define (convert! images id spec kind source key size release)
  (let* ((name (string-append key "-" (number->string size) ".png"))
         (final (string-append (images-directory images) "/" name)))
    (define (succeed)
      (finished! images id spec size name)
      (release))
    (if (file-exists? final)
        (begin (false-if-exception (utime final))
               (succeed))
        (let ((format (image-format source))
              (temporary (string-append final ".tmp")))
          (if (not format)
              (release)
              (run-commands
               images (conversion-commands kind format source temporary size)
               (lambda (ok?)
                 (false-if-exception (delete-file (string-append temporary ".svg.png")))
                 (if (and ok? (file-exists? temporary))
                     (begin (rename-file temporary final) (succeed))
                     (begin (false-if-exception (delete-file temporary))
                            (release))))))))))

(define (icon-source images name)
  (unless (images-icon-directories images)
    (let ((host (images-host images)))
      (set-images-icon-directories!
       images (icon-directories (lambda (variable) (host-env host variable)) (host-home host)))))
  (resolve-icon name (images-icon-directories images)))

(define (start-task! images task release)
  (apply
   (lambda (id spec size)
     (define (from-file kind path)
       (let ((info (and path (stat path #f))))
         (if info
             (let ((real (or (false-if-exception (canonicalize-path path)) path)))
               (convert! images id spec kind real
                         (stable-hash (format #f "~a|~a|~a" real (stat:mtime info) (stat:size info)))
                         size release))
             (release))))
     (case (car spec)
       ((icon) (from-file 'icon (icon-source images (cdr spec))))
       ((cover) (from-file 'cover (cdr spec)))
       ((url)
        (let* ((url (cdr spec))
               (key (stable-hash url))
               (download (string-append (images-directory images) "/" key ".src")))
          (cond
           ((not (cover-url-allowed? url)) (release))
           ((file-exists? download) (convert! images id spec 'cover download key size release))
           (else
            (let ((temporary (string-append download ".tmp" (number->string size))))
              (run-commands
               images
               (list (list "curl" "-q" "--silent" "--fail" "--proto" "=https" "--max-time" "15"
                           "--max-filesize" "4194304" "--max-redirs" "0" "--output" temporary
                           "--" url))
               (lambda (ok?)
                 (if (and ok? (file-exists? temporary))
                     (begin (rename-file temporary download)
                            (convert! images id spec 'cover download key size release))
                     (begin (false-if-exception (delete-file temporary))
                            (release))))))))))
       (else (release))))
   task))

(define (pump! images)
  (when (< (images-active images) max-active)
    (let ((task (dequeue! images)))
      (when task
        (set-images-active! images (+ 1 (images-active images)))
        ;; Released through a timer so cached files do not recurse.
        (let ((release (lambda ()
                         (host-after (images-host images) 0
                                     (lambda ()
                                       (set-images-active! images (- (images-active images) 1))
                                       (pump! images))))))
          (unless (false-if-exception (begin (start-task! images task release) #t))
            (release)))
        (pump! images)))))

;; SPEC is (icon . NAME), (cover . PATH) or (url . URL); PRIORITY 0 to 3, lowest
;; first.
(define (images-request! images id spec priority)
  (let ((record (hash-ref (images-records images) id))
        (level (max 0 (min 3 priority))))
    (unless (and record (equal? (vector-ref record 0) spec))
      (hash-set! (images-records images) id (vector spec #f #f))
      (enqueue! images level (list id spec tile-size))
      (enqueue! images (+ level 4) (list id spec hires-size))
      (host-after (images-host images) 0 (lambda () (pump! images))))))
