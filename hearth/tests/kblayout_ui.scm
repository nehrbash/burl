(use-modules (burl tokens)) (install-tokens!)
(use-modules (burl panels kblayout) (view-driver))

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
(define (nodes) (kblayout-nodes model))
(define (press! label) (kblayout-activate! model (key-of (nodes) label)))

(check (kblayout-refresh! model) "first read")
(check (not (kblayout-refresh! model)) "unchanged read reported a change")
(check (equal? (kblayout-active-label model) "US - English (US)") "main keyboard's layout")
(check (not (key-of (nodes) "US - English (US)")) "the active layout is offered")
(check (equal? (picture-of (nodes))
               '("Keyboard Layouts" "DE - German" "GB - English (UK)" "FR - fr" "ES - es (XKB allows four)"
                 "\ue312" "US - English (US)"))
       "duplicates are removed and a fifth layout is listed")
(check (not (key-of (nodes) "ES - es (XKB allows four)")) "a fifth layout is selectable")

(press! "DE - German")
(check (equal? switched '(1)) "switch index")
(check (shows? (nodes) "DE - German") "active label follows")
(check (key-of (nodes) "US - English (US)") "the layout left behind is offered again")

(define broken
  (make-kblayout-ui #:query (const #f) #:switch (const #f) #:rules (lambda () "")))
(check (not (kblayout-refresh! broken)) "no compositor, no change")
(check (not (kblayout-active-label broken)) "no compositor, no label")

(check (kblayout-input! model '((event . "keypress") (name . "Escape"))) "Escape")
(check (kblayout-closed? model) "Escape closes")
(display "Keyboard layout tests passed\n")
