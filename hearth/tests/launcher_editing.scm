(use-modules (burl launcher editing) (ice-9 match))

(define (check value message) (unless value (error message)))
(define (is command text cursor expected)
  (let ((result (edit command text cursor #f "KILL")))
    (check (equal? result expected) (format #f "~a on ~s: ~s" command text result))))

(is "M-b" "one two  " 9 '("one two  " 4 "KILL"))
(is "C-k" "one two" 3 '("one" 3 " two"))
(is "C-u" "one two" 4 '("two" 0 "one "))
(is "C-w" "one two" 7 '("one " 4 "two"))
(is "M-Backspace" "one_two x" 7 '(" x" 0 "one_two"))
(is "C-y" "ab" 1 '("aKILLb" 5 "KILL"))
;; Nothing to cut keeps the previous kill.
(is "C-k" "ab" 2 '("ab" 2 "KILL"))
(check (equal? (edit "C-w" "abcdef" 6 '(1 . 3) "") '("adef" 1 "bc")) "selection is what gets cut")
(check (equal? (edit "C-h" "abcdef" 6 '(1 . 3) "old") '("adef" 1 "old"))
       "deleting does not replace the kill")
(check (not (edit "C-z" "a" 0 #f "")) "unknown command handled")
(check (equal? (previous-word "café crème" 10) 5) "accented letters are word characters")
(check (equal? (next-word "a\u0301b c" 0) 3) "combining marks belong to the word")

(check (equal? (key->command "w" '("ctrl")) "C-w") "ctrl+w")
(check (not (key->command "w" '("ctrl" "shift"))) "extra modifiers are another key")

(let* ((row (caret-row #f "hello" 2 1000 10))
       (points (row-points row 100)))
  (check (= (nearest-caret points 100) 0) "left edge")
  (check (= (nearest-caret points 10000) 5) "right edge"))
(check (equal? (assq-ref (caret-row #f (make-string 100 #\a) 100 56 10) 'end) 100)
       "a long query scrolls to the caret")

(display "Launcher editing tests passed\n")
