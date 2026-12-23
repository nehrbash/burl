;; Node icons: images from the worker, glyphs otherwise.
(use-modules (burl tokens)) (install-tokens!)
(use-modules (burl launcher model))

(define (check value message) (unless value (error message)))

(define model
  (build-model
   (list (cons "apps" (cons (map (lambda (id)
                                   `(("id" . ,id) ("kind" . "app") ("label" . ,id) ("data" . ())))
                                 '("a" "b" "c"))
                            '())))))

(define images (make-hash-table))
(hash-set! images "a" (cons "launcher:a.png" "launcher:a@2.png"))
(hash-set! images "b" (cons #f #f))

(define wire (model-wire model (lambda (name) "g") images))
(define (at key i) (vector-ref (assq-ref wire key) i))

(check (equal? (at 'image 0) "launcher:a.png") "image reference")
(check (equal? (at 'hires 0) "launcher:a@2.png") "large image reference")
(check (eq? (at 'image 1) 'null) "a failed image is sent as null")
(check (eq? (at 'image 2) 'null) "no image yet")
(define (style-of kind)
  (let* ((model (build-model
                 (list (cons "roam" (cons `((("id" . "n") ("kind" . ,kind) ("label" . "n"))) '())))))
         (wire (model-wire model (lambda (name) "g") images)))
    (vector-ref (assq-ref wire 'styles) (vector-ref (assq-ref wire 'style) 0))))
(check (assq 'glyph (style-of "roam")) "a note is drawn with a glyph")
(check (not (assq 'glyph (style-of "app"))) "an application only with its icon")

(display "Launcher icon tests passed\n")
