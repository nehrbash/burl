(use-modules (burl tokens)) (install-tokens!)
(use-modules (burl launcher model) (burl launcher policy) (json) (srfi srfi-1) (srfi srfi-13))

(define (check value message) (unless value (error message)))

(define* (node id kind label #:key (data '()))
  `(("id" . ,id) ("kind" . ,kind) ("label" . ,label) ("data" . ,data)))
(define (source nodes . edges)
  (cons (list->vector nodes) (list->vector (map (lambda (e) (vector (car e) (cdr e))) edges))))

(define apps (cons "apps" (source (list (node "a" "app" "Alpha") (node "b" "app" "Beta")
                                        (node "g" "app" "Game"
                                              #:data '(("categories" . #("Game"))))
                                        (node "a" "app" "Duplicate"))
                                  '("a" . "b") '("b" . "a") '("a" . "a") '("a" . "missing"))))
(define notes (cons "roam" (source (list (node "n" "roam" "Notes") (node "m" "roam" "More"))
                                   '("b" . "n") '("n" . "m"))))
(define clips (cons "clip" (source (list (node "clip:1" "clip" "text")))))

(define (rules-for rule)
  (if (equal? rule "roam") '(((kinds "roam") (category . #f) (term . ""))) '()))

(define model (build-model (list apps notes clips) #:rules '("category:game")))
(check (= (model-count model) 4) "duplicates, clips and gated games are left out")
(check (equal? (model-edges model) '((0 . 1) (1 . 2) (2 . 3)))
       "edges are resolved across sources, merged and without loops")
(check (equal? (model-shape model)
               (model-shape (build-model (list clips notes apps) #:rules '("category:game"))))
       "sources in any order give the same model")
(check (model-index (build-model (list apps) #:rules '("category:game")
                                 #:segments '(((kinds "app") (category . "game") (term . ""))))
                    "g")
       "an explicit category reveals its members")
(check (model-index (build-model (list clips)
                                 #:segments '(((kinds "clip") (category . #f) (term . ""))))
                    "clip:1")
       "clips appear under their scope")
(check (not (model-index (build-model (list notes) #:rules '("roam") #:rule-segments rules-for)
                         "n"))
       "a source rule hides until filtered")

(let ((many (build-model
             (list (cons "apps" (source (map (lambda (i)
                                               (node (format #f "~a" i) "app" "x"))
                                             (iota 150))))))))
  (check (= (model-count many) 100) "apps are capped"))

(define wire (model-wire model (lambda (name) #f) (make-hash-table)))
(check (every (lambda (key) (= (vector-length (assq-ref wire key)) 4))
              '(ids style radius glow label image hires glyph))
       "every per-node array has one entry per node")

;; 1200 nodes with 256-byte ids still fit in one channel.
(let* ((long (lambda (i) (string-pad (number->string i) 256 #\x)))
       (big (build-model (list (cons "roam" (source (map (lambda (i)
                                                           (node (long i) "roam"
                                                                 (make-string 512 #\y)))
                                                         (iota 1200)))))))
       (encoded (scm->json-string (model-wire big (lambda (_) "g") (make-hash-table)))))
  (check (> (model-count big) 0) "nodes kept")
  (check (< (string-length encoded) (* 900 1024)) "encoded model is bounded"))

(define (scorer node term)
  (if (string-contains-ci (assoc-ref node "label") term) (string-length term) 0))

(let ((scores (score-nodes model '() "o" scorer)))
  (check (equal? (sort-matches scores) '(2 3)) "matches keep index order on equal scores")
  (check (equal? (match-depths model '(3)) #(3 2 1 0)) "depth from the matches"))
(check (equal? (score-nodes model '() "" scorer) #(0 0 0 0)) "an empty query matches nothing")
(let ((files (build-model (list (cons "files" (source (list (node "f" "file" "zzz"
                                                                  #:data '(("queries" . #("re:x" "q"))))))))
                          #:segments '(((kinds "file") (category . #f) (term . "q"))))))
  (check (equal? (score-nodes files '(((kinds "file") (category . #f) (term . "q"))) "" scorer) #(1))
         "a file the search returned always matches")
  (check (equal? (score-nodes files '(((kinds "file") (category . #f) (term . "z"))) "" scorer) #(0))
         "a file from another search does not"))

(check (= (fit-zoom 3 400 300) 0.7) "zoom is clamped")

(check (= (length (placements model #(0 0 5 2) '(2 3) 2)) 1) "the pick has no place")

(define (class-of state i) (vector-ref (assq-ref state 'class) i))
(define (classes state) (assq-ref state 'classes))
(let* ((scores #(0 0 0 1))
       (state (graph-state model #:filtering? #t #:scores scores #:matches '(3)
                           #:depths (match-depths model '(3)) #:nav (make-nav #:pick "m"))))
  (check (equal? (map (lambda (i) (class-of state i)) (iota 4)) '(3 2 1 0)) "classes by depth")
  (check (not (assq-ref (vector-ref (classes state) 1) 'pickable)) "non matches cannot be picked")
  (check (equal? (assq-ref (assq-ref state 'pick) 'node) "m") "the pick"))

(let* ((nav (make-nav #:pick "a"))
       (nav (nav-select nav "b"))
       (nav (nav-select nav "n")))
  (check (equal? (nav-history nav) '("b" "a")) "history")
  (let ((back (nav-back nav (lambda (id) (equal? id "a")))))
    (check (equal? (nav-current back) "a") "back skips what cannot be picked")
    (check (null? (nav-history back)) "history consumed"))
  (check (not (nav-back (make-nav) (lambda (_) #t))) "nothing to go back to"))

(check (equal? (quick-neighbours model "b" '("m" #f "a" "gone") (lambda (_) #t)) '("a" "n" "m"))
       "links first, then what lies each way")
(check (equal? (cycle-target model (make-nav #:pick "n") '(2 3) #t -1) '(select . "m"))
       "Shift+Tab wraps")
(check (equal? (cycle-target model (make-nav #:selected "b" #:history '("a")) '() #f 1)
               '(select . "n"))
       "Tab follows an unvisited link")

(display "Launcher policy tests passed\n")
