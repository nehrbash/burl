;; Merges the worker's sources into one bounded graph and encodes the static
;; `graph_model' node. Also holds the colour conversions the view shares.
(define-module (burl launcher model)
  #:use-module (ice-9 match)
  #:use-module (rnrs bytevectors)
  #:use-module (srfi srfi-1)
  #:use-module (srfi srfi-9)
  #:use-module (srfi srfi-13)
  #:use-module (hearth theme)
  #:export (ref items hex-linear hex-srgb
            build-model model-count model-node model-id model-kind model-index
            model-edges model-neighbours model-degree model-rest model-glow model-shape
            model-wire kind-style node-categories node-visible? segment-matches?
            max-radius preview-radius))
(export source-order)

(define max-nodes 2048)
(define max-edges 8192)
(define max-apps 100)
;; The whole channel must encode under 1 MiB.
(define max-model-bytes (* 700 1024))
(define max-label-bytes 200)

(define max-radius 38)
(define preview-radius (* max-radius 2.6))
(define base-radius 5)

(define (ref object key)
  (and (pair? object) (assoc-ref object key)))

(define (items value)
  (cond ((vector? value) (vector->list value)) ((list? value) value) (else '())))

;; Text takes sRGB fractions, fills and graph colours linear ones.
(define* (hex-srgb hex #:optional (alpha 1.0))
  (let ((byte (lambda (at) (/ (string->number (substring hex at (+ at 2)) 16) 255.0))))
    (vector (byte 0) (byte 2) (byte 4) alpha)))

(define* (hex-linear hex #:optional (alpha 1.0))
  (theme-linear-color (hex-srgb hex alpha)))

;; kind fill glyph glyph-colour
(define kind-styles
  '(("app" "c7ae7b" #f "251e10")
    ("steam" "c7ae7b" "sports_esports" "251e10")
    ("file" "aebdcb" "description" "19232e")
    ("recent" "aebdcb" "description" "19232e")
    ("bookmark" "baa4d0" "bookmark" "2c203a")
    ("wallpaper" "303540" "image" "efe3ca")
    ("webBookmark" "c4ddff" "language" "f3dfb4")
    ("webFolder" "b7ccff" "folder" "000000")
    ("webHistory" "c8e2ff" "history" "abb5ce")
    ("webTab" "c3e4ff" "tab" "251e10")
    ("spotifyPlaylist" "c3e4ff" "queue_music" "f3dfb4")
    ("spotifyTrack" "c3e4ff" "music_note" "f3dfb4")
    ("client" "e0c2f9" "open_in_new" "f3dfb4")
    ("monitor" "b9baf1" "monitor" "000000")
    ("workspace" "d0f9f4" "grid_view" "f3dfb4")
    ("category" "abbeff" "category" "abb5ce")
    ("project" "e2dff5" "folder_special" "f3dfb4")
    ("mail" "9abdff" "mail" "abb5ce")
    ("event" "e0c2f9" "event" "000000")
    ("clip" "f4f0fa" "content_paste" "c8c3b9")
    ("emoji" "d0f9f4" #f "251e10")
    ("roam" "b7ccff" "hub" "111319")))

(define cover-kinds '("wallpaper" "steam" "spotifyPlaylist" "spotifyTrack"))

(define (kind-style kind)
  (or (assoc kind kind-styles) (assoc "roam" kind-styles)))

(define (kind-position kind)
  (or (list-index (lambda (entry) (equal? (car entry) kind)) kind-styles)
      (- (length kind-styles) 1)))

;;; Visibility

(define (node-categories node)
  (match (ref node "kind")
    ("steam" '("game"))
    ("app" (let ((value (ref (ref node "data") "categories")))
             (map string-downcase
                  (cond ((string? value)
                         (remove string-null?
                                 (string-split value (char-set #\space #\; #\,))))
                        (else (filter string? (items value)))))))
    ("category" (list (string-downcase (or (ref node "label") ""))))
    (_ '())))

;; SEGMENT is ((kinds . LIST) (category . STRING-or-#f) (term . STRING)).
(define (segment-matches? node segment)
  (and (member (ref node "kind") (assq-ref segment 'kinds))
       (let ((category (assq-ref segment 'category)))
         (or (not category)
             (and (member (string-downcase category) (node-categories node)) #t)))))

;; RULES are launcher.onlyShowWhenFiltered; RULE-SEGMENTS resolves a keyword.
(define (node-visible? node segments rules rule-segments pivot)
  (let* ((kind (ref node "kind"))
         (categories (node-categories node))
         (category-rule? (lambda (rule) (string-prefix? "category:" rule)))
         (category-gated
          (and (member kind '("app" "steam"))
               (any (lambda (rule)
                      (and (category-rule? rule)
                           (member (string-downcase (substring rule 9)) categories)))
                    rules))))
    (cond
      ((member kind '("clip" "emoji" "file"))
       (any (lambda (segment) (segment-matches? node segment)) segments))
      ((and category-gated
            (not (any (lambda (segment)
                        (and (assq-ref segment 'category) (segment-matches? node segment)))
                      segments)))
       #f)
      (else
       (or (not (any (lambda (rule)
                       (and (not (category-rule? rule))
                            (any (lambda (segment) (segment-matches? node segment))
                                 (rule-segments rule))))
                     rules))
           (equal? pivot kind)
           (any (lambda (segment) (segment-matches? node segment)) segments))))))

;;; Merge

(define-record-type <graph-model>
  (%make-model nodes index edges neighbours rest)
  graph-model?
  (nodes model-nodes)
  (index model-table)
  (edges model-edges)
  (neighbours model-neighbour-table)
  (rest model-rest-table))

(define (model-count model) (vector-length (model-nodes model)))
(define (model-node model i) (vector-ref (model-nodes model) i))
(define (model-id model i) (ref (model-node model i) "id"))
(define (model-kind model i) (ref (model-node model i) "kind"))
(define (model-index model id) (and (string? id) (hash-ref (model-table model) id)))
(define (model-neighbours model i) (vector-ref (model-neighbour-table model) i))
(define (model-degree model i) (length (model-neighbours model i)))
(define (model-rest model i) (vector-ref (model-rest-table model) i))

;; Equal shapes lay out identically, so no reheat is wanted between them.
(define (model-shape model)
  (cons (map (lambda (node) (ref node "id")) (vector->list (model-nodes model)))
        (model-edges model)))

;; The worker's source names. Order breaks score ties and sets each node's ring angle.
(define source-order
  '("apps" "wallpapers" "recents" "bookmarks" "roam" "mail" "cal" "windows" "webbm" "webhist"
    "tabs" "spotify" "files" "emoji" "clip" "playlist"))

(define (source-rank name)
  (or (list-index (lambda (known) (equal? known name)) source-order) (length source-order)))

(define (ordered-sources sources)
  (sort sources
        (lambda (a b)
          (let ((x (source-rank (car a))) (y (source-rank (car b))))
            (if (= x y) (string<? (car a) (car b)) (< x y))))))

(define (utf8-length text) (bytevector-length (string->utf8 text)))

(define (clip-bytes text limit)
  (let loop ((text (if (> (string-length text) limit) (substring text 0 limit) text)))
    (if (<= (utf8-length text) limit)
        text
        (loop (substring text 0 (quotient (* (string-length text) 3) 4))))))

(define (valid-node? node)
  (let ((id (ref node "id")))
    (and (string? id) (<= 1 (string-length id) 256) (<= (utf8-length id) 256)
         (string? (ref node "kind")) (string? (ref node "label")))))

(define (node-bytes node)
  (+ 100 (utf8-length (ref node "id"))
     (min max-label-bytes (utf8-length (ref node "label")))))

(define (select-nodes nodes all-apps?)
  (let ((seen (make-hash-table)))
    (let loop ((rest nodes) (out '()) (count 0) (bytes 0) (apps 0))
      (if (or (null? rest) (>= count max-nodes))
          (reverse out)
          (let* ((node (car rest))
                 (ok? (and (valid-node? node) (not (hash-ref seen (ref node "id")))))
                 (app? (and ok? (equal? (ref node "kind") "app")))
                 (size (if ok? (node-bytes node) 0)))
            (cond
              ((or (not ok?) (and app? (not all-apps?) (>= apps max-apps)))
               (loop (cdr rest) out count bytes apps))
              ((> (+ bytes size) max-model-bytes) (reverse out))
              (else
               (hash-set! seen (ref node "id") #t)
               (loop (cdr rest) (cons node out) (+ count 1) (+ bytes size)
                     (if app? (+ apps 1) apps)))))))))

(define (resolve-edges edges index)
  (let ((seen (make-hash-table)))
    (let loop ((rest edges) (out '()) (count 0))
      (if (or (null? rest) (>= count max-edges))
          (reverse out)
          (let* ((pair (items (car rest)))
                 (a (and (= (length pair) 2) (string? (car pair)) (hash-ref index (car pair))))
                 (b (and a (string? (cadr pair)) (hash-ref index (cadr pair))))
                 (edge (and a b (not (= a b)) (cons (min a b) (max a b)))))
            (if (and edge (not (hash-ref seen edge)))
                (begin (hash-set! seen edge #t)
                       (loop (cdr rest) (cons edge out) (+ count 1)))
                (loop (cdr rest) out count)))))))

(define (jitter i) (sin (* i 12.9898)))

(define (rest-radius kind degree i)
  (* base-radius
     (match kind ("app" 1.6) ("wallpaper" 2.0) (_ 1))
     (+ 1 (min 1.4 (* 0.28 (/ (log (+ 1 degree)) (log 2)))))
     (+ 1 (* 0.12 (jitter i)))))

(define (model-glow model i)
  (+ 0.10 (min 0.22 (* 0.05 (/ (log (+ 1 (model-degree model i))) (log 2))))))

;; SOURCES is an alist of name to (NODES . EDGES) as the worker sent them.
(define* (build-model sources #:key (segments '()) (rules '())
                      (rule-segments (lambda (_) '())) (pivot #f) (filter-visible? #t))
  (let* ((ordered (ordered-sources sources))
         (all (append-map (lambda (source) (items (cadr source))) ordered))
         (visible (if filter-visible?
                      (filter (lambda (node)
                                (node-visible? node segments rules rule-segments pivot))
                              all)
                      all))
         (nodes (list->vector
                 (select-nodes visible (any (lambda (segment) (assq-ref segment 'category))
                                            segments))))
         (index (make-hash-table))
         (count (vector-length nodes)))
    (do ((i 0 (+ i 1))) ((= i count))
      (hash-set! index (ref (vector-ref nodes i) "id") i))
    (let ((edges (resolve-edges (append-map (lambda (source) (items (cddr source))) ordered)
                                index))
          (neighbours (make-vector count '()))
          (rest (make-vector count 0)))
      (for-each (match-lambda
                  ((a . b)
                   (vector-set! neighbours a (cons b (vector-ref neighbours a)))
                   (vector-set! neighbours b (cons a (vector-ref neighbours b)))))
                edges)
      (do ((i 0 (+ i 1))) ((= i count))
        (vector-set! neighbours i (reverse (vector-ref neighbours i)))
        (vector-set! rest i (rest-radius (ref (vector-ref nodes i) "kind")
                                         (length (vector-ref neighbours i)) i)))
      (%make-model nodes index edges neighbours rest))))

(define (style-wire entry glyph)
  (match entry
    ((kind fill name glyph-colour)
     (let ((text (and name (glyph name))))
       `((fill . ,(hex-linear fill))
         ,@(if text `((glyph . ,text)) '())
         (font_family . ,(if (equal? kind "emoji") "Noto Color Emoji" "Burl Icons Filled"))
         (glyph_color . ,(hex-linear glyph-colour))
         (glyph_size . 0.6)
         (image . ,(if (member kind cover-kinds) "cover" "contain")))))))

(define (nullable value) (if (string? value) value 'null))

;; GLYPH maps an icon name to its text or #f. IMAGES maps a node id to
;; (IMAGE . HIRES), overriding what the node carried.
(define (model-wire model glyph images)
  (let* ((count (model-count model))
         (column (lambda (proc)
                   (list->vector (map proc (iota count)))))
         (image (lambda (i)
                  (let ((entry (hash-ref images (model-id model i))))
                    (if entry
                        entry
                        (cons (ref (model-node model i) "image")
                              (ref (model-node model i) "hires")))))))
    `((styles . ,(list->vector (map (lambda (entry) (style-wire entry glyph)) kind-styles)))
      (ids . ,(column (lambda (i) (model-id model i))))
      (style . ,(column (lambda (i) (kind-position (model-kind model i)))))
      (radius . ,(column (lambda (i) (inexact->exact (round (* 16 (model-rest model i)))))))
      (glow . ,(column (lambda (i) (inexact->exact (round (* 100 (model-glow model i)))))))
      (label . ,(column (lambda (i)
                          (clip-bytes (ref (model-node model i) "label") max-label-bytes))))
      (image . ,(column (lambda (i) (nullable (car (image i))))))
      (hires . ,(column (lambda (i) (nullable (cdr (image i))))))
      (glyph . ,(column (lambda (i) (nullable (ref (model-node model i) "glyph")))))
      (edges . ,(list->vector
                 (append-map (lambda (edge) (list (car edge) (cdr edge)))
                             (model-edges model)))))))
