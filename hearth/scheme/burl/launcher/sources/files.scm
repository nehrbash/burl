(define-module (burl launcher sources files)
  #:use-module (burl launcher sources node)
  #:use-module (json)
  #:use-module (srfi srfi-1)
  #:use-module (srfi srfi-9)
  #:use-module (srfi srfi-13)
  #:export (make-file-search file-search! file-search-cancel! eligible-query?
            parse-file-reply file-items))

(define debounce-ms 220)
(define watchdog-ms 5000)
(define max-results 60)
(define max-queries 16)

(define (eligible-query? query)
  (let* ((pattern (string-trim-both query))
         (pattern (if (string-prefix? "re:" pattern)
                      (let ((body (substring pattern 3)))
                        (if (string-prefix? "/" body)
                            (let ((rest (substring body 1)))
                              (if (string-suffix? "/" rest) (string-drop-right rest 1) rest))
                            body))
                      pattern)))
    (>= (string-length (string-delete char-whitespace? pattern)) 3)))

(define (file-items entries)
  (map (lambda (entry)
         (let ((path (text-field entry "path")))
           (make-item
            (make-node (node-id (string-append "file:" path)) "file" (text-field entry "label")
                       #:data `(("queries" . ,(list->vector
                                               (filter string? (list-field entry "queries"))))
                                ("details" . ,(vector path))))
            `(("kind" . "file") ("path" . ,path))
            #f)))
       entries))

;; (STATUS MESSAGE ITEMS) for the output of burl-file-search.
(define (parse-file-reply status output)
  (define (failed message) (list "unavailable" message '()))
  (cond
   ((eq? status 'timeout) (failed "File search timed out; narrow your query"))
   ((not (eqv? status 0)) (failed "File search failed"))
   (else
    (let* ((document (false-if-exception (json-string->scm output)))
           (entries (field document "entries"))
           (error (text-field document "error")))
      (cond
       ((not (vector? entries)) (failed "Cannot read file search results"))
       ((not (string-null? error)) (failed error))
       (else
        (let ((kept (take-most
                     (filter (lambda (entry)
                               (and (string-prefix? "/" (text-field entry "path"))
                                    (string? (field entry "label"))
                                    (vector? (field entry "queries"))))
                             (vector->list entries))
                     max-results)))
          (list "ready"
                (string-append (number->string (length kept)) " files"
                               (if (eq? #t (field document "truncated"))
                                   " · search limit reached"
                                   ""))
                (file-items kept)))))))))

;; REPLY receives (REQUEST-ID STATUS MESSAGE ITEMS); every request gets one
;; reply that is not "loading".
(define-record-type <file-search>
  (%make-file-search host reply request timer job)
  file-search?
  (host search-host) (reply search-reply)
  (request search-request set-search-request!)
  (timer search-timer set-search-timer!)
  (job search-job set-search-job!))

(define (make-file-search host reply)
  (%make-file-search host reply #f #f #f))

(define (file-search-cancel! search)
  (let ((request (search-request search))
        (job (search-job search)))
    (set-search-request! search #f)
    (set-search-timer! search #f)
    (set-search-job! search #f)
    (when job (host-cancel (search-host search) job))
    (when request ((search-reply search) request "unavailable" "" '()))))

(define (run! search request queries)
  (let* ((host (search-host search))
         (root (or (host-env host "BURL_FILE_SEARCH_ROOT") (host-home host))))
    (set-search-job!
     search
     (host-run host
               (cons* "burl-file-search" "--root" root
                      (append-map (lambda (query) (list "--query" query)) queries))
               (lambda (status output)
                 (when (equal? request (search-request search))
                   (set-search-request! search #f)
                   (set-search-job! search #f)
                   (apply (search-reply search) request (parse-file-reply status output))))
               #:timeout-ms watchdog-ms #:max-output 524288))))

(define (file-search! search request queries)
  (file-search-cancel! search)
  (let ((queries (take-most (filter (lambda (query)
                                      (and (string? query) (eligible-query? query)
                                           (not (string-index query #\nul))))
                                    queries)
                            max-queries))
        (reply (search-reply search)))
    (if (null? queries)
        (reply request "ready" "Type at least 3 characters to search files" '())
        (begin
          (set-search-request! search request)
          (reply request "loading" "Searching files…" '())
          ;; Only the newest timer of a burst of requests searches.
          (let ((token (list request)))
            (set-search-timer! search token)
            (host-after (search-host search) debounce-ms
                        (lambda ()
                          (when (eq? token (search-timer search))
                            (run! search request queries)))))))))
