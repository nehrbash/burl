(use-modules (burl tokens)) (install-tokens!)
(use-modules (burl panels kblayout) (json) (srfi srfi-1))
(define (check value message) (unless value (error message)))

(define rules "<xkbConfigRegistry><layoutList>
  <layout><configItem><name>us</name><shortDescription>en</shortDescription>
    <description>English (US)</description></configItem>
    <variantList><variant><configItem><name>dvorak</name>
      <description>English (Dvorak)</description></configItem></variant></variantList></layout>
  <layout><configItem><name>de</name><description>German</description></configItem></layout>
  <layout><configItem><name>gb</name><description>English (UK)</description></configItem></layout>
</layoutList></xkbConfigRegistry>")

(check (equal? (parse-xkb-layouts rules)
               '(("us" . "English (US)") ("de" . "German") ("gb" . "English (UK)")))
       "layout names, without variants")
(check (equal? (layout-label (parse-xkb-layouts rules) "de(nodeadkeys)") "DE - German")
       "variant suffix")
(check (equal? (layout-label '() "fr") "FR - fr") "unknown layout")

(define active 0)
(define layouts "us, de,us,gb,fr,es")
(define switched '())
(define (query request)
  (cond ((equal? request "devices")
         `(("keyboards" . #((("main" . #f) ("active_layout_index" . 3))
                            (("main" . #t) ("active_layout_index" . ,active))))))
        ((equal? request "getoption input:kb_layout") `(("str" . ,layouts)))
        (else (error "Unexpected query" request))))
(define model
  (make-kblayout-ui #:query query
                    #:switch (lambda (index) (set! switched (cons index switched))
                               (set! active index) #t)
                    #:rules (lambda () rules)))
(define (node key)
  (find (lambda (n) (equal? (assq-ref n 'key) key)) (vector->list (kblayout-nodes model))))

(check (kblayout-refresh! model) "first read")
(check (not (kblayout-refresh! model)) "unchanged read reported a change")
(check (equal? (kblayout-active-label model) "US - English (US)") "main keyboard's layout")
(check (not (node "kblayout-switch-0")) "the active layout is listed")
(check (node "kblayout-switch-1") "other layouts are listed")
(check (not (node "kblayout-switch-5")) "duplicates were not removed")
(check (not (assq-ref (node "kblayout-switch-4") 'input)) "a fifth layout is selectable")
(check (string? (scm->json-string (kblayout-nodes model))) "serializable")

(check (not (kblayout-activate! model "kblayout-switch-4")) "switched past XKB's limit")
(check (not (kblayout-activate! model "kblayout-switch-9")) "switched to an unlisted layout")
(check (null? switched) "a refused switch reached the compositor")
(check (kblayout-activate! model "kblayout-switch-1") "switch")
(check (equal? switched '(1)) "switch index")
(check (equal? (assq-ref (node "kblayout-active-label") 'text) "DE - German")
       "active label follows")
(check (node "kblayout-switch-0") "the previous layout returns to the list")

(kblayout-animate! model)
(check (not (kblayout-settle! model)) "the label already shown popped")
(kblayout-nodes model)
(check (kblayout-settle! model) "rows did not come in")
(kblayout-nodes model)
(check (kblayout-activate! model "kblayout-switch-0") "switch back")
(check (= 0 (vector-ref (assq-ref (node "kblayout-active-label") 'color) 3))
       "the new label does not pop in")
(check (kblayout-settle! model) "nothing to settle after a switch")
(check (not (kblayout-settle! model)) "a settled panel kept redrawing")

(define broken
  (make-kblayout-ui #:query (const #f) #:switch (const #f) #:rules (lambda () "")))
(check (not (kblayout-refresh! broken)) "no compositor, no change")
(check (not (kblayout-active-label broken)) "no compositor, no label")

(check (not (kblayout-closed? model)) "open")
(check (kblayout-input! model '((event . "keypress") (name . "Escape"))) "Escape")
(check (kblayout-closed? model) "Escape closes")
(display "Keyboard layout tests passed\n")
