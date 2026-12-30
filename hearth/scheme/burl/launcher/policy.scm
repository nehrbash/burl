;; What the graph shows for a query and a selection: scores, ring placement,
;; node classes, camera fit and navigation. Pure.
(define-module (burl launcher policy)
  #:use-module (ice-9 match)
  #:use-module (srfi srfi-1)
  #:use-module (srfi srfi-9)
  #:use-module (burl launcher model)
  #:use-module (burl launcher palette)
  #:export (score-nodes sort-matches match-depths placements ring-radius fit-zoom
            graph-state
            make-nav nav? nav-pick nav-selected nav-history nav-current
            nav-select nav-back
            quick-neighbours cycle-target))

(define ring-minimum (* preview-radius 2.8))
(define ring-per-node (* max-radius 3.8))
(define canopy-x 1.15)
(define canopy-y 0.72)
(define golden 2.3999632)
(define pick-attract 0.28)
(define match-attract 0.035)
(define rest-attract 0.03)
(define elevation-depth 3)
(define max-history 100)
(define label-limit 12)
;; Below what `veil' gives, because a glow is seen by its faint rim.
(define current-glow 0.2)
(define hover-glow 0.12)

(define (clamp value low high) (max low (min high value)))

;; SCORER is (NODE TERM) -> real, 0 for no match.
(define (score-nodes model segments text scorer)
  (let ((scores (make-vector (model-count model) 0)))
    (do ((i 0 (+ i 1))) ((= i (model-count model)) scores)
      (let ((node (model-node model i)))
        (vector-set!
         scores i
         (if (null? segments)
             (if (string-null? text) 0 (scorer node text))
             (fold (lambda (segment best)
                     (if (segment-matches? node segment)
                         (max best (segment-score node (assq-ref segment 'term) scorer))
                         best))
                   0 segments)))))))

(define (segment-score node term scorer)
  (cond ((equal? (ref node "kind") "file")
         ;; The search tool already matched these, so only rank what it returned.
         (cond ((not (member term (items (ref (ref node "data") "queries")))) 0)
               ((string-prefix? "re:" term) 1)
               (else (max 1 (scorer node term)))))
        ((string-null? term) 1)
        (else (scorer node term))))

(define (sort-matches scores)
  (stable-sort (filter (lambda (i) (> (vector-ref scores i) 0)) (iota (vector-length scores)))
               (lambda (a b) (> (vector-ref scores a) (vector-ref scores b)))))

(define (match-depths model matches)
  (let ((depths (make-vector (model-count model) #f)))
    (for-each (lambda (i) (vector-set! depths i 0)) matches)
    (let loop ((frontier matches) (depth 1))
      (if (or (null? frontier) (> depth elevation-depth))
          depths
          (loop (fold (lambda (i next)
                        (fold (lambda (j next)
                                (if (vector-ref depths j)
                                    next
                                    (begin (vector-set! depths j depth) (cons j next))))
                              next (model-neighbours model i)))
                      '() frontier)
                (+ depth 1))))))

(define (ring-radius others)
  (max ring-minimum (/ (* others ring-per-node) (* 2 (acos -1)))))

(define (radius16 r) (inexact->exact (round (* 16 r))))
(define (tenth value) (/ (round (* 10.0 value)) 10))

;; `place' rows [INDEX X Y RADIUS16 ATTRACT1000] for every match but PICK. The
;; angle follows node identity, so a match keeps its place while typing.
(define (placements model scores matches pick)
  (if (null? matches)
      '()
      (let* ((values (map (lambda (i) (vector-ref scores i)) matches))
             (low (apply min values))
             (range (- (apply max values) low))
             (inner (ring-radius (- (length matches) 1))))
        (filter-map
         (lambda (i)
           (and (not (eqv? i pick))
                (let* ((norm (if (> range 1e-6) (/ (- (vector-ref scores i) low) range) 0))
                       (angle (* i golden))
                       (r (* inner (- 1.1 (* 0.35 norm)) (+ 1 (* 0.06 (sin (* i 12.9898))))))
                       (rest (model-rest model i)))
                  (vector i
                          (tenth (* canopy-x r (cos angle)))
                          (tenth (* canopy-y r (sin angle)))
                          (radius16 (+ rest (* (- max-radius rest) (+ 0.45 (* 0.55 norm)))))
                          (thousandths match-attract)))))
         matches))))

(define (thousandths k) (inexact->exact (round (* 1000 k))))

(define (fit-zoom match-count width height)
  (if (zero? match-count)
      1.0
      (let ((target (+ (* (ring-radius (- match-count 1)) canopy-x) (* max-radius 1.8) 180)))
        (exact->inexact (clamp (/ (* 0.425 (min width height)) target) 0.7 1.2)))))

;;; Navigation, by node id so it survives a rebuild

(define-record-type <nav>
  (%make-nav pick selected history)
  nav?
  (pick nav-pick)
  (selected nav-selected)
  (history nav-history))

(define* (make-nav #:key pick selected (history '()))
  (%make-nav pick selected history))

(define (nav-current nav) (or (nav-selected nav) (nav-pick nav)))

(define (nav-select nav id)
  (let ((here (nav-current nav)))
    (%make-nav #f id
               (if (and here (not (equal? here id)))
                   (take (cons here (nav-history nav))
                         (min max-history (+ 1 (length (nav-history nav)))))
                   (nav-history nav)))))

;; The most recent PICKABLE? node left, as a new nav, or #f.
(define (nav-back nav pickable?)
  (match (find-tail pickable? (nav-history nav))
    ((id . rest) (%make-nav #f id rest))
    (#f #f)))

;; Ids for the quick grid: links of the current node, then what lies each way.
(define (quick-neighbours model current near candidate?)
  (let* ((at (and current (model-index model current)))
         (linked (if at
                     (filter candidate?
                             (map (lambda (i) (model-id model i)) (model-neighbours model at)))
                     '()))
         (nearby (filter (lambda (id)
                           (and (string? id) (model-index model id) (candidate? id)
                                (not (member id linked))))
                         near)))
    (append linked (delete-duplicates nearby))))

;; Tab and Shift+Tab: (select . ID), (back) or #f.
(define (cycle-target model nav matches filtering? delta)
  (let ((current (nav-current nav))
        (ids (map (lambda (i) (model-id model i)) matches)))
    (cond
      (filtering?
       (and (pair? ids)
            (let* ((count (length ids))
                   (here (list-index (lambda (id) (equal? id current)) ids))
                   (next (cond (here (modulo (+ here delta) count))
                               ((< delta 0) (- count 1))
                               (else 0))))
              (cons 'select (list-ref ids next)))))
      ((< delta 0) '(back))
      ((not current) #f)
      (else
       (let* ((at (model-index model current))
              (linked (if at
                          (map (lambda (i) (model-id model i)) (model-neighbours model at))
                          '()))
              (fresh (find (lambda (id) (not (member id (nav-history nav)))) linked)))
         (cond (fresh (cons 'select fresh))
               ((pair? linked) (cons 'select (car linked)))
               (else #f)))))))

;;; The `graph' node

(define (edge-colour) (mix-hex (scheme-hex "outline" "96928b") "d9c391" 0.30))

(define (edge-stroke width alpha) (vector width (hex-linear (edge-colour) alpha)))

(define* (node-class #:key (radius (vector 1 0)) (opacity 1) (attract 0) (z 0) (glow 'null)
                     (border 'null) (image-opacity 1) (rank 4) (pickable? #t))
  `((radius . ,radius) (cap . null) (opacity . ,opacity) (attract . ,attract) (z . ,z)
    (glow . ,glow) (border . ,border) (image_opacity . ,image-opacity) (rank . ,rank)
    (pickable . ,pickable?)))

(define (filtering-classes scoped?)
  (let ((attract (if scoped? 0 rest-attract))
        (dim (lambda* (radius opacity z rank attract)
               (node-class #:radius radius #:opacity opacity #:z z #:rank rank #:attract attract
                           #:image-opacity 0.25 #:pickable? #f))))
    (vector (node-class #:z 50 #:rank 0 #:glow hover-glow #:border (vector 1.5 (ui 'text)))
            (dim (vector 0.45 20.9) 0.85 45 1 attract)
            (dim (vector 0.70 11.4) 0.70 40 2 attract)
            (dim (vector 0.90 3.8) 0.55 35 3 attract)
            (dim (vector 0.65 0) 0.34 0 4 attract)
            (dim (vector 1 0) 0.34 0 4 attract))))

(define (class-index model i scores depths scoped-kinds)
  (cond ((> (vector-ref scores i) 0) 0)
        ((vector-ref depths i) => (lambda (depth) depth))
        ((member (model-kind model i) scoped-kinds) 5)
        (else 4)))

(define (option value proc) (if value (proc value) 'null))

;; VIEW, HEAT and COMMAND are the one-shot requests or #f. CLOSING? reverses the
;; opening fade, which GROW? allows. STILL? stops every transition, SWAY? the
;; idle drift. SPIN is how fast the graph turns as it unfolds on opening.
(define* (graph-state model #:key (segments '()) filtering? scores matches depths
                      (places '()) nav view heat command closing?
                      still? (sway? #t) (grow? #t) (spin 0))
  (let* ((count (model-count model))
         (scoped? (pair? segments))
         (kinds (append-map (lambda (segment) (assq-ref segment 'kinds)) segments))
         (index (lambda (id) (and id (model-index model id))))
         (pick (index (nav-pick nav)))
         (selected (nav-selected nav))
         (current (index (nav-current nav))))
    `((model . "gm")
      (classes . ,(if filtering? (filtering-classes scoped?) (vector (node-class))))
      (class . ,(list->vector
                 (map (lambda (i)
                        (if filtering? (class-index model i scores depths kinds) 0))
                      (iota count))))
      (place . ,(list->vector places))
      (pick . ,(option (and pick (not selected) (nav-pick nav))
                       (lambda (id)
                         `((node . ,id) (radius . ,preview-radius) (attract . ,pick-attract)))))
      (selected . ,(option (and (index selected) selected)
                           (lambda (id)
                             `((node . ,id) (radius . ,preview-radius) (ms . 240)
                               (others_cap . ,max-radius)))))
      (mode . ,(if filtering? "rank" "focus"))
      (focus . ((dim . 0.7)
                (incident . ,(edge-stroke 1.5 0.65))
                (other . ,(edge-stroke 0.8 0.07))
                (idle . ,(edge-stroke 1 0.15))))
      (ranks . ,(vector (edge-stroke 1.6 0.75) (edge-stroke 1.2 0.30)
                        (edge-stroke 1.2 0.30) (edge-stroke 1.2 0.30)
                        (edge-stroke 0.8 0.065)))
      (links . ((width . 1.6) (color . ,(ui 'primary 0.9))))
      (borders . ((current . ,(vector 3 (ui 'primary))) (hover . ,(vector 1.5 (ui 'text)))))
      (glow . ((image . "woodland/launcher/node-glow.png") (scale . 3.4)
               (current . ,current-glow) (hover . ,hover-glow)))
      (labels . ((nodes . ,(list->vector
                            (if filtering?
                                (delete current (take matches (min label-limit (length matches))))
                                '())))
                 (width . 260) (size . 14) (hover_size . 16) (gap . 8)
                 (color . ,(ui 'text)) (outline . ,(scheme-ink "surface" "111319"))
                 (font_family . "Iosevka Aile")))
      (orbit . ,(and sway? (not still?)))
      (motion . ,(not still?))
      ,@(if grow? `((enter . ((scale . 0.4) (swirl . ,spin) (rate . 6)))) '())
      (fade . ,(if closing?
                   `((from . 1) (to . 0) (ms . ,(if grow? 300 0)) (easing . "in_cubic"))
                   ;; Edges draw outwards with it.
                   `((from . 0) (to . 1) (ms . ,(if grow? 650 0)) (easing . "out_cubic"))))
      ,@(if heat `((heat . ,heat)) '())
      ,@(if view `((view . ,view)) '())
      ,@(if command `((command . ,command)) '()))))
