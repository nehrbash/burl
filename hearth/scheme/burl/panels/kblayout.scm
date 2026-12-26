(define-module (burl panels kblayout)
  #:declarative? #f
  #:use-module (burl hypr-ipc)
  #:use-module (burl icons)
  #:use-module ((burl list-motion) #:select (make-lift-stack stack-lifts! stack-settle!))
  #:use-module (burl panel-kit)
  #:use-module (burl popout-kit)
  #:use-module (hearth ui)
  #:use-module (hearth controls)
  #:use-module (hearth theme)
  #:use-module (ice-9 textual-ports)
  #:use-module (srfi srfi-1)
  #:use-module (srfi srfi-9)
  #:use-module (srfi srfi-13)
  #:export (make-kblayout-ui parse-xkb-layouts layout-label kblayout-refresh!
            kblayout-activate! kblayout-input! kblayout-nodes kblayout-closed?
            kblayout-active-label kblayout-animate! kblayout-settle!))

(define (field value key) (and (list? value) (ui-field value key)))

(define refresh-ms 500)
(define max-layouts 16)
;; XKB switches between at most four groups.
(define usable-layouts 4)
(define max-rules 2097152)

;; oliveLight: the accent Burl gives the active choice.
(define active-ink (vector (/ #x68 255.0) (/ #x8a 255.0) (/ #x41 255.0) 1.0))

;;; XKB names

;; The text of element TAG between START and END of XML, or #f.
(define (element xml tag start end)
  (let* ((open (string-append "<" tag ">"))
         (from (string-contains xml open start end))
         (to (and from (string-contains xml (string-append "</" tag ">") from end))))
    (and to (string-trim-both (substring xml (+ from (string-length open)) to)))))

(define (unescape text)
  (fold (lambda (entity result)
          (let loop ((result result))
            (let ((at (string-contains result (car entity))))
              (if at
                  (loop (string-replace result (cdr entity) at (+ at (string-length (car entity)))))
                  result))))
        text
        '(("&lt;" . "<") ("&gt;" . ">") ("&apos;" . "'") ("&quot;" . "\""))))

;; "English (US)" keeps a two letter region.
(define (short-name description)
  (let ((open (string-rindex description #\())
        (size (string-length description)))
    (if (and open (> size 0) (char=? (string-ref description (- size 1)) #\)))
        (let* ((language (string-trim-both (substring description 0 open)))
               (region (string-trim-both (substring description (+ open 1) (- size 1))))
               (tokens (string-tokenize region (char-set-complement (char-set #\, #\space #\-))))
               (word (if (pair? tokens) (car tokens) region)))
          (format #f "~a (~a)" language
                  (string-upcase (substring word 0 (min 2 (string-length word))))))
        description)))

;; (CODE . NAME) for each layout of an xkeyboard-config rules XML; variants are
;; not layouts.
(define (parse-xkb-layouts xml)
  (let loop ((at 0) (found '()))
    (let* ((layout (string-contains xml "<layout>" at))
           (end (and layout (string-contains xml "</configItem>" layout))))
      (if (not end)
          (reverse found)
          (let ((code (element xml "name" layout end))
                (description (element xml "description" layout end)))
            (loop end
                  (if (and code description (not (string-null? code))
                           (not (string-null? description)))
                      (acons code (short-name (unescape description)) found)
                      found)))))))

(define (layout-label names token)
  (let* ((paren (string-index token #\())
         (code (string-trim-both (if paren (substring token 0 paren) token))))
    (format #f "~a - ~a" (string-upcase code) (or (assoc-ref names code) code))))

(define (xkb-rules-file)
  (let ((home (or (getenv "HOME") "")))
    (find file-exists?
          (filter-map
           (lambda (root) (and root (string-append root "/rules/base.xml")))
           (list (getenv "XKB_CONFIG_ROOT")
                 (string-append home "/.guix-home/profile/share/X11/xkb")
                 "/run/current-system/profile/share/X11/xkb"
                 "/usr/share/X11/xkb")))))

(define (read-xkb-rules)
  (let ((file (xkb-rules-file)))
    (or (and file
             (false-if-exception
              (and (<= (stat:size (stat file)) max-rules)
                   (call-with-input-file file get-string-all #:encoding "UTF-8"))))
        "")))

;;; Model

;; LAYOUTS holds (index . label); ACTIVE is an index or #f.
(define-record-type <kblayout-ui>
  (%make-kblayout-ui query switch rules names layouts active status refreshed closed?
                     arrivals popped stack)
  kblayout-ui?
  (query query)
  (switch switch)
  (rules rules)
  (names names set-names!)
  (layouts layouts set-layouts!)
  (active active set-active!)
  (status status set-status!)
  (refreshed refreshed set-refreshed!)
  (closed? kblayout-closed? set-closed!)
  ;; Only for a host that ticks: rows coming in, the active label changing, rows moving.
  (arrivals arrivals set-arrivals!)
  (popped popped set-popped!)
  (stack stack set-stack!))

(define row-height 36)
(define row-gap 4)

(define (active-keys model)
  (let ((label (kblayout-active-label model)))
    (if label (list label) '())))

(define (kblayout-animate! model)
  (set-arrivals! model (make-arrivals))
  (set-popped! model (make-arrivals))
  (set-stack! model (make-lift-stack))
  ;; The label that is there when the popout opens does not pop.
  (pk-arrive! (popped model) (active-keys model))
  (pk-arrivals-settle! (popped model)))

;; #t when something was held back and the scene has to be drawn again.
(define (kblayout-settle! model)
  (and (arrivals model)
       (let ((came? (pk-arrivals-settle! (arrivals model)))
             (popped? (pk-arrivals-settle! (popped model)))
             (moved? (stack-settle! (stack model))))
         (or came? popped? moved?))))

(define (switch-layout index)
  (let ((reply (hypr-request (format #f "switchxkblayout all ~a" index))))
    (and reply (string-prefix? "ok" reply))))

;; QUERY takes a `j/` request and returns parsed JSON or #f; SWITCH takes a
;; layout index and returns whether it was accepted; RULES returns the XML.
(define* (make-kblayout-ui #:key (query hypr-json) (switch switch-layout) (rules read-xkb-rules))
  (%make-kblayout-ui query switch rules #f '() #f "" 0 #f #f #f #f))

(define (main-keyboard devices)
  (let ((keyboards (field devices "keyboards")))
    (and (vector? keyboards) (positive? (vector-length keyboards))
         (or (find (lambda (keyboard) (eq? #t (field keyboard "main"))) (vector->list keyboards))
             (vector-ref keyboards 0)))))

(define (layout-tokens text)
  (let ((tokens (delete-duplicates
                 (filter (lambda (token) (not (string-null? token)))
                         (map string-trim-both (string-split text #\,))))))
    (take tokens (min max-layouts (length tokens)))))

;; Reads the compositor again; #t when the panel changed.
(define (kblayout-refresh! model)
  (unless (names model) (set-names! model (parse-xkb-layouts ((rules model)))))
  (let* ((keyboard (main-keyboard ((query model) "devices")))
         (option (field ((query model) "getoption input:kb_layout") "str"))
         (text (cond ((and (string? option) (not (string-null? (string-trim-both option)))) option)
                     ((string? (field keyboard "layout")) (field keyboard "layout"))
                     (else "")))
         (tokens (layout-tokens text))
         (found (map (lambda (index token) (cons index (layout-label (names model) token)))
                     (iota (length tokens)) tokens))
         (index (field keyboard "active_layout_index"))
         (current (and (exact-integer? index) (< -1 index (length found)) index)))
    (and (not (and (equal? found (layouts model)) (equal? current (active model))))
         (begin
           (set-layouts! model found)
           (set-active! model current)
           #t))))

(define (kblayout-active-label model)
  (and (active model) (assv-ref (layouts model) (active model))))

(define (kblayout-activate! model key)
  (let* ((prefix "kblayout-switch-")
         (index (and (string? key) (string-prefix? prefix key)
                     (string->number (substring key (string-length prefix))))))
    (and (exact-integer? index) (< index usable-layouts) (assv index (layouts model))
         (begin
           (set-status! model (if ((switch model) index) "" "Cannot switch layout"))
           (kblayout-refresh! model)
           #t))))

(define (kblayout-input! model message)
  (let ((event (field message "event")))
    (cond ((equal? event "activate") (kblayout-activate! model (field message "key")))
          ((and (equal? event "keypress") (equal? (field message "name") "Escape"))
           (set-closed! model #t)
           #t)
          (else #f))))

(define (row entry)
  (let* ((index (car entry))
         (usable? (< index usable-layouts))
         (key (format #f "kblayout-switch-~a" index)))
    (layout-row (string-append key "-row") '((align . "center") (padding . #(8 12 8 12))
                                             (min_height . 36) (shrink . 0))
      (layout-text (string-append key "-text")
                   (if usable? (cdr entry) (string-append (cdr entry) " (XKB allows four)"))
                   #:color (theme-color (if usable? 'text 'text-muted)))
      (pk-layer key #:enabled? usable?))))

(define (kblayout-nodes model)
  (let* ((label (kblayout-active-label model))
         (others (remove (lambda (entry) (eqv? (car entry) (active model))) (layouts model)))
         (away (pk-arrive! (arrivals model) (map car others)))
         (popping? (pair? (pk-arrive! (popped model) (active-keys model))))
         (lifts (if (and (stack model) (pk-motion?))
                    (stack-lifts! (stack model) (map car others)
                                  (map (const row-height) others) row-gap)
                    (map (const 0) others))))
    (define (placed entry lift)
      (let ((nodes (row entry)))
        (cond ((memv (car entry) away) (pk-arriving nodes #t))
              ((zero? lift) nodes)
              (else (cons (append `((offset . ,(vector 0 lift)) (transitions . ((offset . 0))))
                                  (car nodes))
                          (cdr nodes))))))
    (pk-popout "kblayout" 280
      (list
       (pk-title "kblayout-title" "Keyboard Layouts")
       (and (pair? others)
            (apply layout-scroll "kblayout-list" `((max_height . 320) (gap . ,row-gap))
                   (map placed others lifts)))
       (and label (pk-divider "kblayout-groove"))
       (and label
            (pk-arriving
             (layout-row "kblayout-active" '((gap . 8) (align . "center") (padding . #(0 12 0 12)))
               (pk-icon "kblayout-active-icon" "keyboard" #:size 20 #:color active-ink)
               (layout-text "kblayout-active-label" label #:color active-ink
                            #:style '((grow . 1) (shrink . 1))))
             popping?))
       (and (not (string-null? (status model)))
            (pk-caption "kblayout-status" (status model) #:color (theme-color 'danger)))))))

;;; Panel hooks for (hearth panel-host)

(export make-panel panel-nodes panel-data panel-message! panel-activate! panel-worker-specs
        panel-input! panel-tick! panel-closed?)
(define (make-panel _name)
  (let ((model (make-kblayout-ui)))
    (kblayout-refresh! model)
    (kblayout-animate! model)
    model))
(define (panel-nodes model) (kblayout-nodes model))
(define (panel-data model) '((surface . "kblayout")))
(define (panel-worker-specs _model) '())
(define (panel-message! model worker message _send!) #f)
(define (panel-activate! model key _send!) (kblayout-activate! model key))
(define (panel-input! model message channel _epoch _applied _sequence _send!)
  (and (equal? channel "desktop") (kblayout-input! model message)))
;; The compositor sends this panel no events.
(define (panel-tick! model now)
  (let ((settled? (kblayout-settle! model))
        (changed? (and (>= (- now (refreshed model)) refresh-ms)
                       (begin (set-refreshed! model now)
                              (kblayout-refresh! model)))))
    (or settled? changed?)))
(define (panel-closed? model) (kblayout-closed? model))
