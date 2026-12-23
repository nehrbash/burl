(define-module (burl launcher sources wallpapers)
  #:use-module (burl launcher sources node)
  #:use-module (ice-9 ftw)
  #:use-module (srfi srfi-1)
  #:use-module (srfi srfi-13)
  #:export (wallpaper-directory find-wallpapers wallpaper-results collect-wallpapers))

(define extensions '(".png" ".jpg" ".jpeg" ".webp" ".gif" ".bmp" ".tif" ".tiff"))
(define max-depth 6)
(define max-visited 5000)

(define (wallpaper-directory host)
  (or (host-env host "BURL_WALLPAPERS_DIR")
      (assq-ref (host-settings host) 'wallpaper-dir)
      (string-append (or (host-env host "XDG_DATA_HOME")
                         (string-append (host-home host) "/.local/share"))
                     "/wallpaper")))

(define (image? name)
  (let ((lower (string-downcase name)))
    (any (lambda (extension) (string-suffix? extension lower)) extensions)))

;; Paths of the images under ROOT relative to it, sorted.
(define (find-wallpapers root)
  (let ((visited 0) (found '()))
    (let walk ((relative "") (depth 0))
      (for-each
       (lambda (name)
         (when (< visited max-visited)
           (set! visited (+ visited 1))
           (let* ((child (if (string-null? relative) name (string-append relative "/" name)))
                  (info (stat (string-append root "/" child) #f)))
             (when info
               (case (stat:type info)
                 ((directory) (when (< depth max-depth) (walk child (+ depth 1))))
                 ((regular) (when (image? name) (set! found (cons child found)))))))))
       (or (scandir (if (string-null? relative) root (string-append root "/" relative))
                    (lambda (name) (not (string-prefix? "." name))))
           '())))
    (sort found string<?)))

(define (wallpaper-results root relatives limit)
  (make-result
   (map (lambda (relative)
          (let ((path (string-append root "/" relative))
                (slash (string-rindex relative #\/)))
            (make-item
             (make-node (node-id (string-append "wallpaper:" path)) "wallpaper"
                        (if slash (substring relative (+ slash 1)) relative)
                        #:data `(("details" . ,(vector relative))))
             `(("kind" . "wallpaper") ("path" . ,path))
             (cons 'cover path))))
        (take-most relatives limit))))

(define (collect-wallpapers host done)
  (host-after
   host 0
   (lambda ()
     (let ((root (wallpaper-directory host)))
       (done "wallpapers"
             (if (file-exists? root)
                 (wallpaper-results root (find-wallpapers root)
                                    (or (assq-ref (host-settings host) 'max-wallpapers) 9))
                 (unavailable "The wallpaper directory is missing")))))))
