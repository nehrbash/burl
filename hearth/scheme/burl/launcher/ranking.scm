(define-module (burl launcher ranking)
  #:use-module (srfi srfi-1)
  #:use-module (srfi srfi-9)
  #:use-module (srfi srfi-13)
  #:export (normalize prepare-target prepare-term score))

(define (combining? char)
  (<= #x300 (char->integer char) #x36f))

(define (split-on text separator?)
  (let loop ((i (- (string-length text) 1)) (end (string-length text)) (found '()))
    (define (add) (if (< (+ i 1) end) (cons (substring text (+ i 1) end) found) found))
    (cond ((< i 0) (add))
          ((separator? (string-ref text i)) (loop (- i 1) i (add)))
          (else (loop (- i 1) end found)))))

(define (normalize value)
  (let ((folded (string-downcase
                 (string-delete combining? (string-normalize-nfd (or value ""))))))
    (string-join (split-on folded char-whitespace?) " ")))

(define-record-type <target>
  (make-target name fields)
  target?
  (name target-name) (fields target-fields))

(define-record-type <term>
  (make-term text tokens)
  term?
  (text term-text) (tokens term-tokens))

(define (prepare-target label metadata)
  (make-target (normalize label)
               (remove string-null? (map normalize (filter string? metadata)))))

(define (prepare-term string)
  (let ((text (normalize string)))
    (make-term text (split-on text (lambda (char) (char=? char #\space))))))

(define (separator? char)
  (or (char-whitespace? char) (and (memv char '(#\- #\_ #\/ #\. #\: #\( #\))) #t)))

(define (boundary? text index)
  (or (zero? index) (separator? (string-ref text (- index 1)))))

(define (tail string start)
  (if (>= start (string-length string)) "" (substring string start)))

(define (char-or-false string index)
  (and (< index (string-length string)) (string-ref string index)))

(define (one-edit? a b)
  (let ((la (string-length a)) (lb (string-length b)))
    (and (<= (abs (- la lb)) 1)
         (let ((i (string-prefix-length a b)))
           (cond ((= la lb)
                  (or (string=? (tail a (+ i 1)) (tail b (+ i 1)))
                      (and (eqv? (char-or-false a i) (char-or-false b (+ i 1)))
                           (eqv? (char-or-false a (+ i 1)) (char-or-false b i))
                           (string=? (tail a (+ i 2)) (tail b (+ i 2))))))
                 ((> la lb) (string=? (tail a (+ i 1)) (tail b i)))
                 (else (string=? (tail a i) (tail b (+ i 1)))))))))

(define (substring-score text token share)
  (let loop ((at (string-contains text token)) (best 0))
    (if at
        (loop (string-contains text token (+ at 1))
              (max best (+ (if (boundary? text at) 75 60) (* 5 share))))
        best)))

(define (subsequence-score text token)
  (let* ((length (string-length token))
         (first (string-ref token 0))
         (next-start (lambda (from) (string-index text first from))))
    (let starts ((start (next-start 0)) (best 0))
      (if (not start)
          best
          (let match ((i 1) (cursor start) (boundaries (if (boundary? text start) 1 0)))
            (if (< i length)
                (let ((next (string-index text (string-ref token i) (+ cursor 1))))
                  (if next
                      (match (+ i 1) next (if (boundary? text next) (+ boundaries 1) boundaries))
                      (starts (next-start (+ start 1)) best)))
                (starts (next-start (+ start 1))
                        (max best (+ 20 (* 15 (/ length (+ 1 (- cursor start))))
                                     (* 5 (/ boundaries length)))))))))))

(define (token-score text token fuzzy?)
  (cond
   ((string=? text token) 100)
   ((string-null? token) 0)
   ((string-prefix? token text)
    (+ 85 (* 5 (/ (string-length token) (string-length text)))))
   ((string-contains text token)
    (substring-score text token (/ (string-length token) (string-length text))))
   ((not fuzzy?) 0)
   (else
    (let ((best (subsequence-score text token)))
      (cond ((> best 0) best)
            ;; Short tokens are too ambiguous for typo correction.
            ((and (>= (string-length token) 5)
                  (any (lambda (word) (one-edit? token word)) (split-on text separator?)))
             15)
            (else 0))))))

(define (score target term)
  (let ((text (target-name target))
        (tokens (term-tokens term)))
    (if (null? tokens)
        0
        (let loop ((rest tokens) (total 0) (all-name? #t))
          (if (pair? rest)
              (let* ((token (car rest))
                     (name (token-score text token #t))
                     ;; Metadata only admits literal matches, so descriptions
                     ;; cannot flood the results.
                     (value (fold (lambda (field best)
                                    (max best (/ (token-score field token #f) 10)))
                                  name (target-fields target))))
                (if (zero? value)
                    0
                    (loop (cdr rest) (+ total value) (and all-name? (> name 0)))))
              (exact->inexact
               (+ (/ total (length tokens))
                  (if all-name? (token-score text (term-text term) #f) 0))))))))
