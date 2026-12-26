(define-module (burl hyprland-plugins)
  #:use-module (ice-9 match)
  #:use-module (ice-9 regex)
  #:use-module (srfi srfi-1)
  #:export (parse-manifest loader-settings plugin-entries performance-commands))

;; Which compositor plugins to load, and which to drop in performance mode.

(define max-plugins 32)

;; ((ID . PATH) ...) for every quoted absolute .so path in the manifest.
(define (parse-manifest text)
  (let loop ((matches (list-matches "\"([^\"\n]+\\.so)\"" text)) (found '()))
    (if (or (null? matches) (= (length found) max-plugins))
        (reverse found)
        (let* ((path (match:substring (car matches) 1))
               (name (basename path))
               (id (string-downcase (substring name 0 (- (string-length name) 3)))))
          (loop (cdr matches)
                (if (and (string-prefix? "/" path) (not (string-index path #\\))
                         (not (assoc id found)))
                    (acons id path found)
                    found))))))

(define (flag choice key)
  (let ((entry (and (pair? choice) (assoc key choice))))
    (and entry (boolean? (cdr entry)) entry)))

(define (on? choice key)
  (let ((entry (flag choice key))) (and entry (cdr entry))))

(define (desired choice performance?)
  (and (on? choice "enabled")
       (not (and performance? (on? choice "disableInPerformance")))))

;; The Lua table Hyprland's startup configuration reads.
(define (loader-settings choices performance?)
  (string-append
   "return {\n"
   (string-join
    (filter-map (match-lambda
                  ((id . choice)
                   (and (string-match "^[a-z0-9_-]+$" id) (flag choice "enabled")
                        (format #f "  [\"~a\"] = ~a," id
                                (if (desired choice performance?) "true" "false")))))
                (if (list? choices) choices '()))
    "\n")
   "\n}\n"))

(define (plugin-entries installed loaded choices performance?)
  (map (match-lambda
         ((id . path)
          (let* ((name (find (lambda (name) (string-ci=? name id)) loaded))
                 (choice (or (and (list? choices) (assoc-ref choices id)) '()))
                 (chosen (flag choice "enabled")))
            `((id . ,id) (path . ,path) (name . ,(or name id)) (loaded . ,(and name #t))
              (enabled . ,(if chosen (cdr chosen) (and name #t)))
              (disable . ,(on? choice "disableInPerformance"))
              (paused . ,(and performance? (on? choice "enabled")
                              (on? choice "disableInPerformance")))
              (desired . ,(if chosen (desired choice performance?) (and name #t)))))))
       installed))

;; The `hyprctl` calls that enter or leave performance mode: only plugins the
;; user enabled and marked to be dropped are touched.
(define (performance-commands installed choices performance?)
  (let ((paths (filter-map (match-lambda
                             ((id . path)
                              (let ((choice (and (list? choices) (assoc-ref choices id))))
                                (and choice (on? choice "enabled")
                                     (on? choice "disableInPerformance")
                                     path))))
                           installed)))
    (cond ((null? paths) '())
          (performance? (map (lambda (path) (list "hyprctl" "plugin" "unload" path)) paths))
          ;; A reload applies the user's configuration to newly loaded plugins.
          (else (append (map (lambda (path) (list "hyprctl" "plugin" "load" path)) paths)
                        '(("hyprctl" "reload")))))))
