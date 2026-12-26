(use-modules (burl launcher ranking) (srfi srfi-1))
(setlocale LC_ALL "C.UTF-8")
(define (check value message) (unless value (error message)))

(define* (rate label query #:optional (metadata '()))
  (score (prepare-target label metadata) (prepare-term query)))

;; Exact, prefix, word, substring and subsequence order
(let ((scores (map (lambda (name) (rate name "steam"))
                   '("Steam" "Steam Runtime" "Launch Steam" "MySteam" "System Team"))))
  (check (apply > scores) (format #f "Priority order: ~s" scores))
  (check (> (last scores) 0) "Subsequence lost"))

(check (> (rate "GNU Emacs Editor" "editor emacs") 0) "Word order matters")
(check (zero? (rate "GNU Emacs Editor" "editor steam")) "A missing word matched")

;; One-edit typos
(for-each (lambda (query)
            (check (> (rate "Steam" query) 0) query)
            (check (> (rate query query) (rate "Steam" query)) query))
          '("staem" "steamm" "stean" "setam"))
(for-each (lambda (query) (check (zero? (rate "Steam" query)) query))
          '("stxxam" "sxe" "xyz"))

;; Metadata stays below titles
(check (> (rate "Firefox" "browser" '("Web Browser")) 0) "Metadata ignored")
(check (> (rate "Browser" "browser") (rate "Firefox" "browser" '("Web Browser")))
       "Metadata outranked a title")
(check (zero? (rate "Other" "staem" '("Steam"))) "Metadata matched a typo")

;; Normalization
(check (= (rate "Café Editor" "  CAFE   editor ") (rate "Cafe Editor" "cafe editor")) "Accents")
(check (zero? (score (prepare-target #f '()) (prepare-term "steam"))) "Missing label scored")
(check (> (rate "s unusual t unusual m stm" "stm") (rate "s unusual t unusual m" "stm"))
       "A compact later subsequence lost")
