;; Prints the bar's nodes for parity/workspaces.json as JSON, every service but
;; the compositor unavailable, for `hearth stage snapshot`.
;; Usage: guile parity/bar-dump.scm [--inline] [WIDTH HEIGHT]
;; `hearth stage snapshot` has no asset root, so --inline replaces each asset
;; with PNG pieces cropped and resampled to its node's bounds (ImageMagick
;; `convert`), each small enough for the inline limits.
(use-modules (burl bar) (json) (ice-9 match) (ice-9 popen) (ice-9 textual-ports) (srfi srfi-1))
(define root (dirname (dirname (canonicalize-path (car (command-line))))))
(define state (call-with-input-file (string-append root "/parity/workspaces.json") json->scm))
(define now 1800000000000)
(define hypr `(("version" . 1) ("service" . "hyprland") ("status" . "available")
               ("observed_at_ms" . ,now) ("state" . ,state) ("error" . null)))
(define piece-height 300)

(define (shell-output command)
  (let* ((port (open-pipe* OPEN_READ "sh" "-c" command)) (text (get-string-all port)))
    (close-pipe port)
    (string-trim-right text)))

(define (rounded v) (max 1 (inexact->exact (round v))))

(define (inline-node node)
  (let ((image (assq-ref node 'image)))
    (if (and image (assq-ref image 'asset))
        (let* ((bounds (assq-ref node 'bounds)) (source (assq-ref node 'source))
               (x (vector-ref bounds 0)) (y (vector-ref bounds 1))
               (w (rounded (vector-ref bounds 2))) (h (rounded (vector-ref bounds 3)))
               (file (string-append root "/assets/" (assq-ref image 'asset)))
               (crop (if source
                         (format #f "-crop ~ax~a+~a+~a +repage" (vector-ref source 2) (vector-ref source 3)
                                 (vector-ref source 0) (vector-ref source 1))
                         "")))
          (map (lambda (top)
                 (let* ((ph (min piece-height (- h top)))
                        (command (format #f "convert ~s ~a -resize ~ax~a! -crop ~ax~a+0+~a +repage png:- | base64 -w0"
                                         file crop w h w ph top)))
                   (append (filter (lambda (e) (not (memq (car e) '(image source bounds key)))) node)
                           `((key . ,(format #f "~a#~a" (assq-ref node 'key) top))
                             (bounds . ,(vector x (+ y top) w ph))
                             (image . ((width . ,w) (height . ,ph) (png . ,(shell-output command))))))))
               (iota (ceiling-quotient h piece-height) 0 piece-height)))
        (list node))))

(define (ceiling-quotient a b) (quotient (+ a b -1) b))

(define-values (inline? width height)
  (match (cdr (command-line))
    (("--inline" w h) (values #t (string->number w) (string->number h)))
    (("--inline") (values #t 60 1440))
    ((w h) (values #f (string->number w) (string->number h)))
    (_ (values #f 60 1440))))

(let ((nodes (bar-nodes #:monitor "DP-1" #:width width #:height height
                        #:services `(("hyprland" . ,hypr)) #:active #f
                        #:clock (cons "Thu 3" "12:34") #:now-ms now)))
  (display (scm->json-string (if inline? (list->vector (append-map inline-node (vector->list nodes))) nodes)))
  (newline))
