(use-modules (burl launcher query) (srfi srfi-1))
(setlocale LC_ALL "C.UTF-8")
(define (check value message) (unless value (error message)))

(define* (flat text #:key (prefix ">"))
  (append-map (lambda (segment)
                (map (lambda (kind) (cons kind (segment-term segment))) (segment-kinds segment)))
              (query-segments (parse-query text #:prefix prefix))))

(define* (same text expected #:key (prefix ">"))
  (let ((got (flat text #:prefix prefix)))
    (check (equal? got expected) (format #f "~s parsed as ~s, not ~s" text got expected))))

;; Filters before and after the query, singular and plural
(for-each (lambda (text) (same text '(("app" . "steam"))))
          '(">app steam" "steam >apps" "steam\t>APP"))

;; Unions
(same ">apps | roam steam" '(("app" . "steam") ("roam" . "steam")))
(same ">app|apps|roam" '(("app" . "") ("roam" . "")))
(same ">web|tabs docs" (map (lambda (kind) (cons kind "docs"))
                            '("webBookmark" "webFolder" "webHistory" "webTab")))

;; Separate segments
(same "notes >app editor >roam project" '(("app" . "notes editor") ("roam" . "notes project")))

;; Unknown and embedded markers are not filters
(for-each (lambda (text) (same text '()))
          '(">shutdown >app" "https://host/>app" "steam >apple" ">app|unknown" "?steam >app"))
(same ">app steam >unknown" '(("app" . "steam >unknown")))
(same "steam ::app|roam" '(("app" . "steam") ("roam" . "steam")) #:prefix "::")

;; Files and regex literals
(same ">file re:.*\\.(org|md)$ >app editor" '(("file" . "re:.*\\.(org|md)$") ("app" . "editor")))
(for-each (lambda (pattern)
            (let ((literal (string-append "re:/" pattern "/")))
              (same (string-append ">file " literal " >roam notes")
                    (list (cons "file" literal) '("roam" . "notes")))))
          '("foo >app bar" "foo\\/ >app bar" "[/] >app bar"))
(same ">file re:/foo >app" '(("file" . "re:/foo >app")))

;; Modes
(define (mode text) (query-mode (parse-query text)))
(check (eq? 'web (mode "?cats")) "Web prefix")
(check (equal? "cats" (query-text (parse-query "? cats"))) "Web text")
(check (eq? 'commands (mode ">shut")) "Commands")

;; Completion
(for-each (lambda (pair)
            (let ((got (complete-query (car pair))))
              (check (equal? got (cdr pair))
                     (format #f "~s completed as ~s, not ~s" (car pair) got (cdr pair)))))
          '(("steam >ap" . "steam >apps ") (">app|ro" . ">app|roam ") (">w" . #f)
            (">app steam" . #f) (">file re:/foo >ap" . #f)
            (">file re:/foo >app/ >ro" . ">file re:/foo >app/ >roam ")))
