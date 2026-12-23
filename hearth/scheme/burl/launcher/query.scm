(define-module (burl launcher query)
  #:use-module (srfi srfi-1)
  #:use-module (srfi srfi-9)
  #:use-module (srfi srfi-11)
  #:use-module (srfi srfi-13)
  #:export (parse-query query-mode query-text query-scoped? query-segments
            segment-kinds segment-category segment-term
            complete-query kind-keyword category-keyword))

;; The launcher's scope grammar. No regular expressions: the panel may run in
;; a locale where they cannot index non-ASCII text.

(define scopes
  '(("games" "app" "category" "steam") ("steam" "steam") ("apps" "app") ("files" "file")
    ("roam" "roam") ("recents" "recent") ("bookmarks" "bookmark") ("wallpaper" "wallpaper")
    ("web" "webBookmark" "webFolder" "webHistory" "webTab") ("webbm" "webBookmark")
    ("webfolder" "webFolder") ("webhist" "webHistory") ("tabs" "webTab")
    ("spotify" "spotifyPlaylist" "spotifyTrack") ("playlists" "spotifyPlaylist")
    ("tracks" "spotifyTrack") ("clients" "client") ("monitors" "monitor")
    ("workspaces" "workspace") ("category" "category") ("projects" "project") ("mail" "mail")
    ("cal" "event") ("clip" "clip") ("emoji" "emoji")))

(define aliases
  '(("game" . "games") ("app" . "apps") ("file" . "files") ("recent" . "recents")
    ("bookmark" . "bookmarks") ("wallpapers" . "wallpaper") ("tab" . "tabs")
    ("playlist" . "playlists") ("track" . "tracks") ("client" . "clients")
    ("monitor" . "monitors") ("workspace" . "workspaces") ("categories" . "category")
    ("project" . "projects") ("calendar" . "cal") ("event" . "cal") ("clipboard" . "clip")))

(define kind-keywords
  '(("app" . "apps") ("roam" . "roam") ("recent" . "recents") ("file" . "files")
    ("bookmark" . "bookmarks") ("wallpaper" . "wallpaper") ("webBookmark" . "webbm")
    ("webFolder" . "webfolder") ("webHistory" . "webhist") ("webTab" . "tabs")
    ("spotifyPlaylist" . "playlists") ("spotifyTrack" . "tracks") ("steam" . "steam")
    ("client" . "clients") ("monitor" . "monitors") ("workspace" . "workspaces")
    ("category" . "category") ("project" . "projects") ("mail" . "mail") ("event" . "cal")
    ("clip" . "clip") ("emoji" . "emoji")))

(define (kind-keyword kind) (assoc-ref kind-keywords kind))

(define (category-keyword category)
  (if (string-ci=? category "game") "games" (string-append "apps:" category)))

(define-record-type <query>
  (make-query mode text segments)
  query?
  (mode query-mode) (text query-text) (segments query-segments))

(define (query-scoped? query) (pair? (query-segments query)))

(define-record-type <segment>
  (make-segment kinds category term)
  segment?
  (kinds segment-kinds) (category segment-category) (term segment-term))

(define (ascii-letter? char)
  (or (char<=? #\a char #\z) (char<=? #\A char #\Z)))

(define (category-char? char)
  (or (ascii-letter? char) (char<=? #\0 char #\9) (and (memv char '(#\_ #\-)) #t)))

(define (skip text pos predicate)
  (let loop ((pos pos))
    (if (and (< pos (string-length text)) (predicate (string-ref text pos)))
        (loop (+ pos 1))
        pos)))

(define (char-at? text pos char)
  (and (< pos (string-length text)) (char=? (string-ref text pos) char)))

;; The end of `word(:category)?` at POS, or #f when it has fewer than MINIMUM
;; letters.
(define (word-end text pos minimum)
  (let ((end (skip text pos ascii-letter?)))
    (and (>= (- end pos) minimum)
         (if (char-at? text end #\:)
             (let ((tail (skip text (+ end 1) category-char?)))
               (if (> tail (+ end 1)) tail end))
             end))))

;; The end of a `word | word` list at POS, or #f.
(define (words-end text pos minimum)
  (let loop ((end (word-end text pos minimum)))
    (and end
         (let ((bar (skip text end char-whitespace?)))
           (if (char-at? text bar #\|)
               (let ((next (word-end text (skip text (+ bar 1) char-whitespace?) minimum)))
                 (if next (loop next) end))
               end)))))

;; ((KIND . CATEGORY-or-#f) ...) for one scope keyword, or #f.
(define (selectors-for keyword)
  (let* ((key (string-downcase (string-trim-both keyword)))
         (category
          (any (lambda (head)
                 (and (string-prefix? head key)
                      (let ((name (substring key (string-length head))))
                        (and (not (string-null? name)) (string-every category-char? name)
                             name))))
               '("app:" "apps:" "category:" "categories:"))))
    (cond ((equal? key "steam") (list (cons "steam" "game")))
          ((or category (member key '("games" "game")))
           (let ((name (or category "game")))
             (append (list (cons "app" name) (cons "category" name))
                     (if category '() (list (cons "steam" "game"))))))
          (else (let ((kinds (assoc-ref scopes (or (assoc-ref aliases key) key))))
                  (and kinds (map (lambda (kind) (cons kind #f)) kinds)))))))

(define (boundary-before? text pos)
  (or (zero? pos) (char-whitespace? (string-ref text (- pos 1)))))

(define (prefix-at? text pos prefix)
  (and (<= (+ pos (string-length prefix)) (string-length text))
       (string=? prefix (substring text pos (+ pos (string-length prefix))))))

;; (START END SELECTORS) for a scope marker at POS, or #f.
(define (marker-at text pos prefix)
  (and (not (string-null? prefix))
       (prefix-at? text pos prefix)
       (boundary-before? text pos)
       (let* ((from (+ pos (string-length prefix)))
              (end (words-end text from 1)))
         (and end
              (or (= end (string-length text)) (char-whitespace? (string-ref text end)))
              (let ((resolved (map selectors-for (string-split (substring text from end) #\|))))
                (and (every identity resolved)
                     (list pos end (delete-duplicates (concatenate resolved)))))))))

;; The end of a `re:/.../` literal at POS, or POS.
(define (regex-end-at text pos)
  (if (not (and (prefix-at? text pos "re:/") (boundary-before? text pos)))
      pos
      (let loop ((end (+ pos 4)) (escaped? #f) (class? #f))
        (if (>= end (string-length text))
            (string-length text)
            (let ((char (string-ref text end)))
              (cond (escaped? (loop (+ end 1) #f class?))
                    ((char=? char #\\) (loop (+ end 1) #t class?))
                    ((char=? char #\[) (loop (+ end 1) #f #t))
                    ((char=? char #\]) (loop (+ end 1) #f #f))
                    ((and (char=? char #\/) (not class?)) (+ end 1))
                    (else (loop (+ end 1) #f class?))))))))

(define (markers text prefix)
  (let loop ((pos 0) (found '()))
    (if (>= pos (string-length text))
        (reverse found)
        (let ((literal (regex-end-at text pos)))
          (if (> literal pos)
              (loop literal found)
              (let ((marker (marker-at text pos prefix)))
                (if marker
                    (loop (cadr marker) (cons marker found))
                    (loop (+ pos 1) found))))))))

;; Entries are (KIND CATEGORY TERM); one segment covers the kinds that share a
;; category and a term.
(define (group-segments entries)
  (let loop ((rest entries) (segments '()))
    (if (null? rest)
        (reverse segments)
        (let ((key (cdar rest)))
          (let-values (((same other) (partition (lambda (entry) (equal? (cdr entry) key)) rest)))
            (loop other (cons (make-segment (map car same) (car key) (cadr key)) segments)))))))

(define (scope-segments text prefix)
  (and (not (string-null? prefix))
       (not (string-prefix? "?" text))
       ;; An unknown leading command belongs to the actions list.
       (or (not (string-prefix? prefix text)) (marker-at text 0 prefix))
       (let ((found (markers text prefix)))
         (and (pair? found)
              (let ((shared (string-trim-both (substring text 0 (car (car found))))))
                (group-segments
                 (delete-duplicates
                  (append-map
                   (lambda (marker next)
                     (let* ((end (if next (car next) (string-length text)))
                            (local (string-trim-both (substring text (cadr marker) end)))
                            (term (string-join (remove string-null? (list shared local)) " ")))
                       (map (lambda (selector) (list (car selector) (cdr selector) term))
                            (caddr marker))))
                   found
                   (append (cdr found) (list #f))))))))))

(define* (parse-query text #:key (prefix ">"))
  (let ((segments (scope-segments text prefix))
        (after (lambda (head) (string-trim-both (substring text (string-length head))))))
    (cond ((string-prefix? "?" text) (make-query 'web (after "?") '()))
          (segments (make-query 'graph "" segments))
          ((and (not (string-null? prefix)) (string-prefix? prefix text))
           (let ((scheme (string-append prefix "scheme "))
                 (variant (string-append prefix "variant ")))
             (cond ((string-prefix? scheme text) (make-query 'scheme (after scheme) '()))
                   ((string-prefix? variant text) (make-query 'variant (after variant) '()))
                   (else (make-query 'commands (substring text (string-length prefix)) '())))))
          (else (make-query 'graph text '())))))

(define (common-prefix a b)
  (substring a 0 (string-prefix-length a b)))

(define (inside-regex? text pos)
  (let loop ((start 0))
    (and (<= start pos)
         (let ((end (regex-end-at text start)))
           (or (> end pos) (loop (if (> end start) end (+ start 1))))))))

(define* (complete-query text #:key (prefix ">"))
  (let ((pos (and (not (string-null? prefix))
                  (not (string-prefix? "?" text))
                  (let loop ((i (- (string-length text) (string-length prefix))))
                    (cond ((< i 0) #f)
                          ((prefix-at? text i prefix) i)
                          (else (loop (- i 1))))))))
    (and
     pos
     (boundary-before? text pos)
     (not (inside-regex? text pos))
     (let* ((tail (substring text (+ pos (string-length prefix))))
            (bar (string-rindex tail #\|))
            (partial (string-downcase
                      (string-trim (if bar (substring tail (+ bar 1)) tail) char-whitespace?))))
       (and
        (equal? (words-end tail 0 0) (string-length tail))
        (not (string-null? partial))
        (or (not bar) (every selectors-for (string-split (substring tail 0 bar) #\|)))
        (if (selectors-for partial)
            (string-append text " ")
            (let ((hits (filter (lambda (keyword) (string-prefix? partial keyword))
                                (map car scopes))))
              (and (pair? hits)
                   (let ((common (fold common-prefix (car hits) (cdr hits))))
                     (and (> (string-length common) (string-length partial))
                          (string-append
                           (substring text 0 (- (string-length text) (string-length partial)))
                           common
                           (if (null? (cdr hits)) " " ""))))))))))))
