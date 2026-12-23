(define-module (burl launcher sources web)
  #:use-module (burl launcher sources node)
  #:use-module ((burl launcher sources emacs) #:select (parse-rows))
  #:use-module (json)
  #:use-module (rnrs bytevectors)
  #:use-module (ice-9 binary-ports)
  #:use-module (ice-9 ftw)
  #:use-module (ice-9 iconv)
  #:use-module (srfi srfi-1)
  #:use-module (srfi srfi-13)
  #:export (lz4-decode mozlz4-decode find-places places-results history-results
            session-tabs tab-results remove-snapshots collect-web collect-tabs))

(define max-bookmarks 160)
(define max-history 100)
(define max-tabs 80)
(define max-places-bytes (* 256 1048576))
(define max-session-bytes (* 16 1048576))
(define max-session-output (* 64 1048576))

;; The LZ4 block in SOURCE from START, which must expand to exactly SIZE bytes;
;; #f for anything else.
(define (lz4-decode source start size)
  (let ((end (bytevector-length source))
        (out (make-bytevector size)))
    (define (extended base ip)
      (if (= base 15)
          (let loop ((length base) (ip ip))
            (if (< ip end)
                (let ((byte (bytevector-u8-ref source ip)))
                  (if (= byte 255)
                      (loop (+ length byte) (+ ip 1))
                      (values (+ length byte) (+ ip 1))))
                (values length ip)))
          (values base ip)))
    (let sequence ((ip start) (op 0))
      (if (>= ip end)
          (and (= op size) out)
          (let ((token (bytevector-u8-ref source ip)))
            (call-with-values (lambda () (extended (ash token -4) (+ ip 1)))
              (lambda (literals ip)
                (and
                 (<= literals (- end ip))
                 (<= literals (- size op))
                 (begin
                   (bytevector-copy! source ip out op literals)
                   (let ((ip (+ ip literals)) (op (+ op literals)))
                     (cond
                      ((>= ip end) (and (= op size) out))
                      ((> (+ ip 2) end) #f)
                      (else
                       (let ((offset (logior (bytevector-u8-ref source ip)
                                             (ash (bytevector-u8-ref source (+ ip 1)) 8))))
                         (and
                          (> offset 0)
                          (<= offset op)
                          (call-with-values
                              (lambda () (extended (logand token 15) (+ ip 2)))
                            (lambda (extra ip)
                              (let ((length (+ extra 4)))
                                (and
                                 (<= length (- size op))
                                 (begin
                                   (if (>= offset length)
                                       (bytevector-copy! out (- op offset) out op length)
                                       ;; An overlapping match repeats itself.
                                       (let copy ((k 0))
                                         (when (< k length)
                                           (bytevector-u8-set!
                                            out (+ op k)
                                            (bytevector-u8-ref out (- (+ op k) offset)))
                                           (copy (+ k 1)))))
                                   (sequence ip (+ op length)))))))))))))))))))))

(define magic (string->utf8 "mozLz40\0"))

;; Mozilla's LZ4 container: magic, little-endian size, one block.
(define (mozlz4-decode blob)
  (and (>= (bytevector-length blob) 12)
       (let check ((i 0))
         (or (= i 8)
             (and (= (bytevector-u8-ref blob i) (bytevector-u8-ref magic i))
                  (check (+ i 1)))))
       (let ((size (bytevector-u32-ref blob 8 (endianness little))))
         (and (> size 0) (<= size max-session-output)
              (lz4-decode blob 12 size)))))

(define (file-info path)
  (stat path #f))

(define (directory-entries path)
  (or (scandir path (lambda (name) (not (member name '("." ".."))))) '()))

;; The places database of the most recently used Zen or Firefox profile.
(define (find-places home)
  (any (lambda (root)
         (let* ((directory (string-append home root))
                (profiles
                 (sort (filter-map (lambda (name)
                                     (let ((info (file-info (string-append directory "/" name))))
                                       (and info (eq? (stat:type info) 'directory)
                                            (cons (stat:mtime info)
                                                  (string-append directory "/" name)))))
                                   (directory-entries directory))
                       (lambda (a b) (> (car a) (car b))))))
           (any (lambda (profile)
                  (let ((places (string-append (cdr profile) "/places.sqlite")))
                    (and (file-exists? places) places)))
                profiles)))
       '("/.var/app/app.zen_browser.zen/.zen" "/.zen" "/.mozilla/firefox")))

(define (session-file places)
  (let ((path (string-append (dirname places) "/sessionstore-backups/recovery.jsonlz4")))
    (and (file-exists? path) path)))

;;; Bookmarks and history

(define bookmarks-sql
  "SELECT b.id AS id, b.type AS type, b.parent AS parent, COALESCE(b.title, '') AS title,
p.url AS url FROM moz_bookmarks b LEFT JOIN moz_places p ON p.id = b.fk
WHERE b.type IN (1, 2) ORDER BY b.parent, b.position LIMIT 640")

(define history-sql
  "SELECT url, COALESCE(title, '') AS title FROM moz_places
WHERE hidden = 0 AND visit_count > 0
ORDER BY frecency DESC, last_visit_date DESC LIMIT 100")

(define synthetic-roots '("menu" "toolbar" "tags" "unfiled" "mobile"))

(define (places-results rows)
  (let* ((kept
          (take-most
           (remove (lambda (row)
                     (or (eqv? (field row "id") 1)
                         (and (eqv? (field row "parent") 1)
                              (member (text-field row "title") synthetic-roots))
                         (and (eqv? (field row "type") 1) (string-null? (text-field row "url")))))
                   (filter (lambda (row) (exact-integer? (field row "id"))) rows))
           max-bookmarks))
         (key (lambda (id) (string-append "web:" (number->string id))))
         (ids (make-hash-table)))
    (for-each (lambda (row) (hash-set! ids (field row "id") #t)) kept)
    (make-result
     (map (lambda (row)
            (let* ((folder? (eqv? (field row "type") 2))
                   (kind (if folder? "webFolder" "webBookmark"))
                   (url (text-field row "url"))
                   (title (text-field row "title")))
              (make-item
               (make-node (key (field row "id")) kind
                          (cond ((not (string-null? title)) title)
                                ((not (string-null? url)) url)
                                (else "(untitled)"))
                          #:data (if (string-null? url) '() `(("details" . ,(vector url)))))
               `(("kind" . ,kind) ("url" . ,url))
               #f)))
          kept)
     (filter-map (lambda (row)
                   (let ((parent (field row "parent")))
                     (and (hash-ref ids parent)
                          (cons (key (field row "id")) (key parent)))))
                 kept))))

;; Pages of one host hang off the first of them.
(define (host-hubs entries)
  (let loop ((rest entries) (hubs '()) (edges '()))
    (if (null? rest)
        (reverse edges)
        (let* ((key (car (car rest)))
               (host (url-host (cdr (car rest))))
               (hub (and (not (string-null? host)) (assoc-ref hubs host))))
          (loop (cdr rest)
                (if (or hub (string-null? host)) hubs (acons host key hubs))
                (if hub (cons (cons key hub) edges) edges))))))

(define (page-items kind head pages)
  (map (lambda (page)
         (let ((url (car page)) (title (cadr page)))
           (make-item
            (make-node (node-id (string-append head url)) kind
                       (if (string-null? title) url title)
                       #:data `(("details" . ,(vector url))))
            `(("kind" . ,kind) ("url" . ,url) ("tab" . ,(caddr page)))
            #f)))
       pages))

(define (page-result kind head pages)
  (let ((pages (delete-duplicates pages (lambda (a b) (string=? (car a) (car b))))))
    (make-result
     (page-items kind head pages)
     (host-hubs (map (lambda (page)
                       (cons (node-id (string-append head (car page))) (car page)))
                     pages)))))

(define (history-results rows)
  (page-result
   "webHistory" "webhist:"
   (take-most (filter-map (lambda (row)
                            (let ((url (text-field row "url")))
                              (and (not (string-null? url))
                                   (list url (text-field row "title") 0))))
                          rows)
              max-history)))

;; The browser holds an exclusive lock, so queries read a private copy.
(define (snapshot-directory host)
  (let ((runtime (host-env host "XDG_RUNTIME_DIR")))
    (and runtime
         (let ((base (string-append runtime "/hearth")))
           (for-each (lambda (directory)
                       (unless (file-exists? directory) (mkdir directory #o700)))
                     (list base (string-append base "/launcher")))
           (string-append base "/launcher")))))

;; Removes the snapshot copies a worker left in DIRECTORY.
(define (remove-snapshots directory)
  (for-each (lambda (name)
              (when (string-prefix? "places-" name)
                (false-if-exception (delete-file (string-append directory "/" name)))))
            (directory-entries directory)))

(define (copy-private source destination)
  (call-with-output-file destination (lambda (port) #t))
  (chmod destination #o600)
  (copy-file source destination)
  (chmod destination #o600))

(define (take-snapshot host places)
  (false-if-exception
   (let ((directory (snapshot-directory host))
         (info (file-info places)))
     (and directory info (<= (stat:size info) max-places-bytes)
          (let ((copy (format #f "~a/places-~a.sqlite" directory (getpid)))
                (log (string-append places "-wal")))
            (copy-private places copy)
            (when (file-exists? log)
              (copy-private log (string-append copy "-wal")))
            copy)))))

(define (remove-snapshot copy)
  (for-each (lambda (suffix)
              (false-if-exception (delete-file (string-append copy suffix))))
            '("" "-wal" "-shm")))

(define (collect-web host done)
  (define (fail message)
    (host-after host 0 (lambda ()
                         (done "webbm" (unavailable message))
                         (done "webhist" (unavailable message)))))
  (let* ((places (find-places (host-home host)))
         (copy (and places (take-snapshot host places)))
         (query (lambda (sql on-rows)
                  (host-run host (list "sqlite3" "-batch" "-init" "/dev/null" "-json" copy sql)
                            (lambda (status output)
                              (on-rows (and (eqv? status 0) (parse-rows output))))
                            #:timeout-ms 10000 #:max-output (* 4 1048576)))))
    (cond
     ((not places) (fail "No browser profile found"))
     ((not copy) (fail "The browser history could not be copied"))
     (else
      (query bookmarks-sql
             (lambda (bookmarks)
               (query history-sql
                      (lambda (history)
                        (remove-snapshot copy)
                        (done "webbm"
                              (if bookmarks
                                  (places-results bookmarks)
                                  (unavailable "The bookmarks could not be read")))
                        (done "webhist"
                              (if history
                                  (history-results history)
                                  (unavailable "The browser history could not be read")))))))))))

;;; Tabs

(define (ref object key)
  (and (pair? object) (assoc-ref object key)))

;; (URL TITLE POSITION) for the current page of every tab, the position counted
;; within its window.
(define (session-tabs session)
  (append-map
   (lambda (window)
     (let loop ((tabs (list-field window "tabs")) (position 1) (found '()))
       (if (null? tabs)
           (reverse found)
           (let* ((tab (car tabs))
                  (entries (list-field tab "entries"))
                  (index (ref tab "index"))
                  (current (and (pair? entries)
                                (list-ref entries
                                          (- (max 1 (min (length entries)
                                                         (if (exact-integer? index)
                                                             index
                                                             (length entries))))
                                             1))))
                  (url (text-field current "url")))
             (loop (cdr tabs) (+ position 1)
                   (if (or (string-null? url) (string-prefix? "about:" url))
                       found
                       (cons (list url (text-field current "title") position) found)))))))
   (list-field session "windows")))

(define (tab-results tabs)
  (page-result "webTab" "webtab:" (take-most tabs max-tabs)))

(define (read-session path)
  (false-if-exception
   (let ((info (stat path)))
     (and (<= (stat:size info) max-session-bytes)
          (let* ((blob (call-with-input-file path get-bytevector-all #:binary #t))
                 (json (and (bytevector? blob) (mozlz4-decode blob))))
            (and json (json-string->scm (bytevector->string json "UTF-8" 'substitute))))))))

(define (collect-tabs host done)
  (host-after
   host 0
   (lambda ()
     (let* ((places (find-places (host-home host)))
            (path (and places (session-file places)))
            (session (and path (read-session path))))
       (done "tabs"
             (cond (session (tab-results (session-tabs session)))
                   (path (unavailable "The browser session could not be read"))
                   (else (make-result '()))))))))
