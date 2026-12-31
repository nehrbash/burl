(define-module (burl panels tray-view)
  #:pure
  #:use-module (hearth pure)
  #:use-module (hearth view)
  #:use-module (hearth components)
  #:export (tray-list tray-menu short))

(define (field value key) (and (list? value) (assoc-ref value key)))

(define (short value count)
  (let ((text (if (string? value) (string-join (string-tokenize value) " ") "Unknown")))
    (if (> (string-length text) count) (string-append (substring text 0 (- count 1)) "…") text)))

(define (tray-status item)
  (if (equal? (field item "status") "NeedsAttention") "Needs attention" (field item "status")))

(define (tray-category item)
  (match (field item "category")
    ("ApplicationStatus" "Application")
    ("Communications" "Communications")
    ("SystemServices" "System service")
    ("Hardware" "Hardware")
    (value (short value 32))))

(define-component (item-card item busy?)
  (let* ((picture (if (and (equal? (field item "status") "NeedsAttention") (list? (field item "attention_icon")))
                      (field item "attention_icon")
                      (field item "icon")))
         (overlay (field item "overlay_icon"))
         (tooltip (field item "tooltip"))
         (menu? (list? (field item "menu")))
         (failed? (string? (field item "error")))
         (usable? (not (or busy? failed?)))
         (send (lambda (spec) (and usable? (list 'action item spec))))
         (click (lambda (name) (send `((action . ,name) (x . 0) (y . 0)))))
         (scroll-by (lambda (delta) (send `((action . "scroll") (delta . ,delta) (orientation . "vertical")))))
         (open (and usable? menu? (list 'open item)))
         (button (lambda (glyph label action) (icon-button glyph label action #:size 28 #:icon-size 16))))
    (column #:gap 2 #:shrink 0
      (row #:press (if (field item "item_is_menu") (if menu? open (click "context_menu")) (click "activate"))
           #:focus 'press-focus #:radius 12 #:align "center" #:gap 10 #:pad #(6 8 6 8)
        (and (list? picture)
             (column #:width 28 #:height 28 #:shrink 0
               (image picture #:width 28 #:height 28)
               (and (list? overlay) (image overlay #:at #(14 14) #:width 14 #:height 14))))
        (column #:grow 1 #:min-width 0
          (text (or (field item "title") "Unknown"))
          (caption (string-append (tray-status item) " · " (tray-category item)
                                  (if (list? picture) "" " · icon unavailable")))
          (caption (cond (failed? (field item "error"))
                         ((string? (field item "icon_error"))
                          (string-append (if (list? picture) "Icon note: " "Icon unavailable: ")
                                         (field item "icon_error")))
                         ((list? tooltip)
                          (string-append (field tooltip "title") ": " (field tooltip "description")))
                         ((string? (field item "menu_error"))
                          (string-append "Menu unavailable: " (field item "menu_error")))
                         (else (or (field item "id") "")))
                   #:tone (if failed? 'danger 'text-muted))))
      (and (not failed?)
           (row #:gap 2 #:justify "end"
             (button "open_in_new" "Middle click" (click "secondary_activate"))
             (button "more_vert" "Right click" (click "context_menu"))
             (button "expand_less" "Scroll up" (scroll-by 120))
             (button "expand_more" "Scroll down" (scroll-by -120))
             (and menu? (button "chevron_right" "Menu" open)))))))

(define-component (menu-entry item node icons? busy?)
  (let* ((menu (field item "menu"))
         (picture (field node "icon"))
         (enabled? (field node "enabled"))
         (submenu? (equal? (field node "children_display") "submenu"))
         (mark (and (member (field node "toggle_type") '("checkmark" "radio"))
                    (match (field node "toggle_state") (1 "check") (-1 "remove") (_ #f)))))
    (if (field node "separator")
        (rule)
        (row #:press (and enabled? (not busy?) (not (string? (field item "error")))
                          (if submenu?
                              (list 'submenu item (field node "id"))
                              (list 'action item `((action . "menu_event") (epoch . ,(field menu "epoch"))
                                                   (revision . ,(field menu "revision")) (id . ,(field node "id"))
                                                   (event . "clicked") (timestamp . 0)))))
             #:focus 'press-focus #:radius 10 #:align "center" #:gap 10 #:pad #(6 10 6 10)
             #:min-height 32 #:shrink 0
          (cond ((list? picture) (image picture #:width 18 #:height 18 #:shrink 0))
                (icons? (row #:width 18 #:height 18 #:shrink 0))
                (else #f))
          (text (or (field node "label") "") #:tone (if enabled? 'text 'text-muted) #:grow 1 #:min-width 0)
          (and mark (icon mark #:size 16 #:tone 'primary))
          (and submenu? (icon "chevron_right"))))))

(define (panel width status body)
  (panel-body width
    (and status (caption status #:overflow "wrap"))
    body))

(define-component (tray-list #:key status items busy?)
  (panel 340 status
    (column #:gap 8
      (title "System tray")
      (if (null? items)
          (caption "No tray items observed")
          (scroll #:gap 6 #:max-height 460
            (each (item items #:key (string-append (field item "service") " " (field item "owner") " "
                                                   (field item "path")))
              (item-card item busy?)))))))

;; The entries shown are CHILDREN, those of PARENT.
(define-component (tray-menu #:key status item parent children busy?)
  (panel 300 status
    (column #:gap 8
      (row #:align "center" #:gap 8
        (and parent (not (eq? (field parent "parent") 'null))
             (icon-button "chevron_left" "Back" (list 'submenu item (field parent "parent")) #:size 28))
        (heading (or (field item "title") "Unknown") #:grow 1 #:min-width 0)
        (icon-button "close" "Close menu" '(close) #:size 28 #:icon-size 16))
      (if (null? children)
          (caption "No visible menu entries")
          ;; A new menu or level is a new list: it starts at the top, and a press on the old one finds nothing.
          (each (level (list (format #f "~a.~a" (field (field item "menu") "epoch") (field parent "id")))
                       #:key level)
            (scroll #:gap 2 #:max-height 420 #:enter 180
              (let ((icons? (any (lambda (node) (list? (field node "icon"))) children)))
                (each (node children #:key (field node "id"))
                  (menu-entry item node icons? busy?)))))))))
