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
          '("steam >app" ">app steam" ">apps steam" "steam >apps" "steam\t>APP"))
(same "steam >app deck" '(("app" . "steam deck")))

;; Unions
(for-each (lambda (text) (same text '(("app" . "steam") ("roam" . "steam"))))
          '("steam >app|roam" ">app|roam steam" ">apps | roam steam"))
(same ">app|apps|roam" '(("app" . "") ("roam" . "")))
(same ">web|tabs docs" (map (lambda (kind) (cons kind "docs"))
                            '("webBookmark" "webFolder" "webHistory" "webTab")))

;; Separate segments
(same ">apps steam >recent notes" '(("app" . "steam") ("recent" . "notes")))
(same "notes >app editor >roam project" '(("app" . "notes editor") ("roam" . "notes project")))
(same ">app steam >app firefox" '(("app" . "steam") ("app" . "firefox")))
(same ">wallpaper >apps" '(("wallpaper" . "") ("app" . "")))

;; Unknown and embedded markers are not filters
(for-each (lambda (text) (same text '()))
          '("steam" ">" ">shutdown" ">shutdown >app" "steam>app" "https://host/>app"
            "steam >apple" ">app|unknown" "?steam >app" "steam >constructor"))
(same ">app steam >unknown" '(("app" . "steam >unknown")))
(same "steam ::app|roam" '(("app" . "steam") ("roam" . "steam")) #:prefix "::")
(same "steam" '() #:prefix "")

;; Files and regex literals
(for-each (lambda (text) (same text '(("file" . "report"))))
          '(">file report" ">files report" "report >file"))
(same ">file|roam report" '(("file" . "report") ("roam" . "report")))
(same ">file re:.*\\.(org|md)$ >app editor" '(("file" . "re:.*\\.(org|md)$") ("app" . "editor")))
(same ">file re:foo|roam" '(("file" . "re:foo|roam")))
(for-each (lambda (pattern)
            (let ((literal (string-append "re:/" pattern "/")))
              (same (string-append ">file " literal " >roam notes")
                    (list (cons "file" literal) '("roam" . "notes")))))
          '("foo >app bar" "foo|roam" "foo\\/ >app bar" "[/] >app bar"))
(same "re:/foo >app bar/ >file" '(("file" . "re:/foo >app bar/")))
(same ">file re:/foo >app" '(("file" . "re:/foo >app")))

;; Modes
(define (mode text) (query-mode (parse-query text)))
(check (eq? 'web (mode "?cats")) "Web prefix")
(check (equal? "cats" (query-text (parse-query "? cats"))) "Web text")
(check (eq? 'commands (mode ">shut")) "Commands")
(check (eq? 'scheme (mode ">scheme dark")) "Scheme list")
(check (eq? 'variant (mode ">variant ")) "Variant list")
(check (eq? 'graph (mode "firefox")) "Graph")
(check (query-scoped? (parse-query "a >tabs")) "Scoped")

;; Completion
(for-each (lambda (pair)
            (let ((got (complete-query (car pair))))
              (check (equal? got (cdr pair))
                     (format #f "~s completed as ~s, not ~s" (car pair) got (cdr pair)))))
          '(("steam >ap" . "steam >apps ") (">app" . ">app ") (">app|ro" . ">app|roam ")
            ("steam >app | ro" . "steam >app | roam ") (">web" . ">web ") (">w" . #f)
            (">webf" . ">webfolder ") (">app|webh" . ">app|webhist ") ("report >fi" . "report >files ")
            ("steam>ap" . #f) (">app steam" . #f) (">app " . #f) (">unknown|ro" . #f)
            ("?steam >ap" . #f) (">file re:/foo >ap" . #f)
            (">file re:/foo >app/ >ro" . ">file re:/foo >app/ >roam ")))
(check (equal? "steam ::roam " (complete-query "steam ::ro" #:prefix "::")) "Custom prefix")
