(define-module (burl launcher sources emacs)
  #:use-module (burl launcher sources node)
  #:use-module (json)
  #:use-module (srfi srfi-1)
  #:use-module (srfi srfi-13)
  #:export (state-db roam-db unquote-elisp parse-rows sqlite-command
            roam-results recent-results bookmark-results
            collect-roam collect-recents collect-bookmarks))

(define max-output (* 4 1048576))

(define (state-db host)
  (or (host-env host "BURL_EMACS_STATE_DB")
      (string-append (host-home host) "/.config/emacs/var/emacs-state.db")))

(define (roam-db host)
  (or (host-env host "BURL_ORG_ROAM_DB")
      (string-append (host-home host) "/.config/emacs/org-roam.db")))

;; Org-roam stores text as printed Elisp strings.
(define (unquote-elisp value)
  (cond
   ((not (string? value)) "")
   ((and (>= (string-length value) 2) (string-prefix? "\"" value) (string-suffix? "\"" value))
    (let loop ((chars (string->list (substring value 1 (- (string-length value) 1))))
               (out '()))
      (cond ((null? chars) (list->string (reverse out)))
            ((and (char=? (car chars) #\\) (pair? (cdr chars))
                  (memv (cadr chars) '(#\" #\\)))
             (loop (cddr chars) (cons (cadr chars) out)))
            (else (loop (cdr chars) (cons (car chars) out))))))
   (else value)))

(define (sqlite-command database query)
  (list "sqlite3" "-batch" "-init" "/dev/null" "-readonly" "-json" database query))

;; The rows of `sqlite3 -json`, which prints nothing for none; #f when the
;; output is not that.
(define (parse-rows output)
  (if (string-null? (string-trim-both output))
      '()
      (let ((rows (false-if-exception (json-string->scm output))))
        (and (vector? rows) (vector->list rows)))))

(define (query host database sql on-rows)
  (if (file-exists? database)
      (host-run host (sqlite-command database sql)
                (lambda (status output)
                  (on-rows (and (eqv? status 0) (parse-rows output))))
                #:timeout-ms 5000 #:max-output max-output)
      (host-after host 0 (lambda () (on-rows #f)))))

(define (basename-of path)
  (let ((slash (string-rindex path #\/)))
    (if slash (substring path (+ slash 1)) path)))

;;; Org-roam

(define roam-nodes-sql
  "SELECT n.id AS id, n.title AS title, n.file AS file, GROUP_CONCAT(t.tag, ',') AS tags
FROM nodes n LEFT JOIN tags t ON n.id = t.node_id GROUP BY n.id ORDER BY n.title LIMIT 600")

(define roam-links-sql "SELECT source, dest FROM links LIMIT 16000")

(define (roam-item row)
  (let* ((id (unquote-elisp (field row "id")))
         (title (unquote-elisp (field row "title")))
         (tags (map unquote-elisp
                    (remove string-null? (string-split (text-field row "tags") #\,)))))
    (and (not (string-null? id))
         (make-item
          (make-node (node-id id) "roam" title
                     #:data (if (pair? tags)
                                `(("details" . ,(vector (string-join tags " · "))))
                                '()))
          `(("kind" . "roam") ("id" . ,id) ("title" . ,title))
          #f))))

(define (roam-results nodes links)
  (let ((items (filter-map roam-item nodes))
        (known (make-hash-table)))
    (for-each (lambda (item) (hash-set! known (field (item-node item) "id") #t)) items)
    (make-result
     items
     (filter-map (lambda (link)
                   (let ((source (node-id (unquote-elisp (field link "source"))))
                         (dest (node-id (unquote-elisp (field link "dest")))))
                     (and (hash-ref known source) (hash-ref known dest)
                          (not (equal? source dest))
                          (cons source dest))))
                 links))))

(define (collect-roam host done)
  (let ((database (roam-db host)))
    (query host database roam-nodes-sql
           (lambda (nodes)
             (if nodes
                 (query host database roam-links-sql
                        (lambda (links)
                          (done "roam" (roam-results nodes (or links '())))))
                 (done "roam" (unavailable "The Org-roam database is unavailable")))))))

;;; Recent files and projects

(define recents-sql "SELECT file, accessed FROM recentf ORDER BY accessed DESC LIMIT 60")
(define projects-sql "SELECT root, updated FROM projects ORDER BY updated DESC LIMIT 80")

(define (trim-slash path)
  (if (and (> (string-length path) 1) (string-suffix? "/" path))
      (string-drop-right path 1)
      path))

(define (recent-results recents projects home)
  (let* ((path-of (lambda (key row) (expand-home (text-field row key) home)))
         (paths (remove string-null? (map (lambda (row) (path-of "file" row)) recents)))
         (roots (remove string-null? (map (lambda (row) (path-of "root" row)) projects)))
         (recent-key (lambda (path) (node-id (string-append "recent:" path))))
         (project-key (lambda (root) (node-id (string-append "project:" root)))))
    (make-result
     (append
      (map (lambda (path)
             (make-item
              (make-node (recent-key path) "recent" (basename-of path)
                         #:data `(("details" . ,(vector path))))
              `(("kind" . "recent") ("path" . ,path))
              #f))
           (delete-duplicates paths))
      (map (lambda (root)
             (make-item
              (make-node (project-key root) "project" (basename-of (trim-slash root))
                         #:data `(("details" . ,(vector root))))
              `(("kind" . "project") ("root" . ,root))
              #f))
           (delete-duplicates roots)))
     ;; A file hangs off the longest project root holding it.
     (filter-map
      (lambda (path)
        (let ((best (fold (lambda (root best)
                            (if (and (string-prefix? (string-append (trim-slash root) "/") path)
                                     (or (not best) (> (string-length root) (string-length best))))
                                root
                                best))
                          #f roots)))
          (and best (cons (recent-key path) (project-key best)))))
      (delete-duplicates paths)))))

(define (collect-recents host done)
  (let ((database (state-db host)))
    (query host database recents-sql
           (lambda (recents)
             (if recents
                 ;; The projects table exists only with the owner's project code.
                 (query host database projects-sql
                        (lambda (projects)
                          (done "recents"
                                (recent-results recents (or projects '()) (host-home host)))))
                 (done "recents" (unavailable "The Emacs state database is unavailable")))))))

;;; Bookmarks

(define bookmarks-sql "SELECT name FROM bookmarks ORDER BY updated DESC LIMIT 500")

(define (bookmark-results rows)
  (make-result
   (map (lambda (name)
          (make-item (make-node (node-id (string-append "bookmark:" name)) "bookmark" name)
                     `(("kind" . "bookmark") ("name" . ,name))
                     #f))
        (delete-duplicates
         (remove string-null? (map (lambda (row) (text-field row "name")) rows))))))

(define (collect-bookmarks host done)
  (query host (state-db host) bookmarks-sql
         (lambda (rows)
           (done "bookmarks"
                 (if rows
                     (bookmark-results rows)
                     (unavailable "The Emacs state database is unavailable"))))))
