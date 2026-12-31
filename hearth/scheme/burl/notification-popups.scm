(define-module (burl notification-popups)
  #:use-module (hearth links)
  #:use-module (burl osd)
  #:use-module (burl panel-kit)
  #:use-module (burl panel-view)
  #:use-module (burl panels notifications)
  #:use-module (burl panels notifications-view)
  #:use-module (burl scheme-watch)
  #:use-module (burl tokens)
  #:use-module (hearth ui)
  #:use-module (stage-control)
  #:use-module (ice-9 match)
  #:use-module (srfi srfi-1)
  #:use-module (srfi srfi-9)
  #:export (make-popups popups-observe! popups-input! popups-tick! popups-showing?
            popup-nodes popup-entries popup-entry-record popup-entry-expanded?
            popups-requests! popups-reply! run-notification-popups))

;; Toasts at the top right of an overlay that takes input only over them. The
;; server's popup flag opens one; it stays while the pointer is on it.

(define card-width 400)
(define margin 16)
(define shown-limit 5)
(define card-gap 12)
;; How long a closed toast's place still takes clicks, so that the second of a
;; double click does not reach the window beneath.
(define guard-ms 500)

(define (field value key) (and (list? value) (ui-field value key)))

(define-record-type <entry>
  (make-entry key record ids expanded? hovered? gone? until)
  entry?
  (key entry-key)
  (record popup-entry-record set-record!)
  (ids entry-ids set-ids!)
  (expanded? popup-entry-expanded? set-expanded!)
  (hovered? entry-hovered? set-hovered!)
  ;; the server no longer asks for the popup
  (gone? entry-gone? set-gone!)
  ;; until then a toast the pointer left stays
  (until entry-until set-until!))

(define-record-type <popups>
  (%make-popups settings commander art snapshot entries hidden gesture copied minute drawing
                slots guards)
  popups?
  (settings settings)
  (commander commander)
  (art art)
  (snapshot snapshot set-snapshot!)
  (entries popup-entries set-entries!)
  (hidden hidden set-hidden!)
  ;; (ENTRY . GESTURE) or #f
  (gesture gesture set-gesture!)
  ;; (ENTRY-KEY . UNTIL) or #f
  (copied copied set-copied!)
  (minute minute set-minute!)
  (drawing drawing)
  ;; ENTRY-KEY -> (TOP . HEIGHT), from the last scene
  (slots slots set-slots!)
  ;; ((ENTRY-KEY TOP . HEIGHT) . UNTIL) of closed toasts
  (guards guards set-guards!))

(define* (make-popups #:key (settings (read-shell-settings)))
  (%make-popups settings (make-commander) (make-art) #f '() '() #f #f 0 (make-panel-view) '() '()))

(define (notif settings default name)
  (setting settings default "notifs" name))

(define (popups-showing? p) (or (pair? (popup-entries p)) (pair? (guards p))))

(define (leave! p e now)
  (let ((slot (assoc (entry-key e) (slots p))))
    (when slot (set-guards! p (acons slot (+ now guard-ms) (guards p)))))
  (set-entries! p (delq e (popup-entries p))))

(define (records snapshot section)
  (let ((value (and snapshot (field snapshot section))))
    (if (vector? value) (vector->list value) '())))

(define (by-id records id)
  (find (lambda (r) (eqv? id (field r "id"))) records))

;; The server's pause always hides toasts; a fullscreen window does only when
;; `notifs.fullscreen` is "off".
(define (toasts-suppressed? p snapshot)
  (or (not snapshot)
      (eq? #t (field snapshot "dnd"))
      (eq? #t (field snapshot "fullscreen_manual"))
      (and (eq? #t (field snapshot "fullscreen"))
           (equal? "off" (notif (settings p) "on" "fullscreen")))))

;; SNAPSHOT is the server's latest, or #f while it is away.
(define (popups-observe! p snapshot now)
  (unless (and snapshot (popups-snapshot-epoch p)
               (equal? (field snapshot "epoch") (popups-snapshot-epoch p)))
    (set-hidden! p '())
    (commander-reset! (commander p))
    (for-each (lambda (e) (leave! p e now)) (popup-entries p)))
  (set-snapshot! p snapshot)
  (let* ((suppressed? (toasts-suppressed? p snapshot))
         (active (records snapshot "active"))
         (groups (if suppressed?
                     '()
                     (fold-duplicates
                      (filter (lambda (r) (and (eq? #t (field r "popup"))
                                               (not (memv (field r "id") (hidden p)))))
                              active))))
         (matched '())
         (fresh '()))
    (for-each
     (match-lambda
       ((record . ids)
        (let ((found (find (lambda (e)
                             (any (lambda (id) (memv id (entry-ids e))) ids))
                           (popup-entries p))))
          (if found
              (begin
                (set-record! found record)
                (set-ids! found ids)
                (set-gone! found #f)
                (set! matched (cons found matched)))
              (let ((e (make-entry (format #f "p~a" (last ids)) record ids #f #f #f 0)))
                (set! matched (cons e matched))
                (set! fresh (cons e fresh)))))))
     groups)
    (for-each
     (lambda (e)
       (unless (memq e matched)
         (let* ((id (field (popup-entry-record e) "id"))
                (current (by-id active id))
                (past (by-id (records snapshot "history") id)))
           (cond
            ((or suppressed? (not (or current past))
                 (and past (memv (field past "closed_reason") '(2 3))))
             (leave! p e now))
            (else
             (set-record! e (or current past))
             (set-gone! e #t))))))
     (popup-entries p))
    (set-entries! p (append (reverse fresh)
                            (remove (lambda (e) (any (lambda (f) (equal? (entry-key e) (entry-key f))) fresh))
                                    (popup-entries p))))))

(define (popups-snapshot-epoch p) (and (snapshot p) (field (snapshot p) "epoch")))

(define (dragging? p e) (and (gesture p) (eq? (car (gesture p)) e)))

;; Expires and removes toasts; #t when the scene changed.
(define (popups-tick! p now)
  (let ((changed? #f)
        (expire? (notif (settings p) #t "expire")))
    (for-each (lambda (e)
                (when (and (entry-gone? e) (not (entry-hovered? e)) (not (dragging? p e))
                           (>= now (entry-until e))
                           expire?)
                  (leave! p e now)
                  (set! changed? #t)))
              (popup-entries p))
    (let ((held (filter (lambda (guard) (< now (cdr guard))) (guards p))))
      (unless (= (length held) (length (guards p)))
        (set-guards! p held)
        (set! changed? #t)))
    (when (and (copied p) (>= now (cdr (copied p))))
      (set-copied! p #f)
      (set! changed? #t))
    (let ((minute-now (quotient (panel-wall-ms) 60000)))
      (unless (= minute-now (minute p))
        (set-minute! p minute-now)
        (set! changed? #t)))
    (reap-copies!)
    (reap-links!)
    (when (art-poll! (art p)) (set! changed? #t))
    changed?))

(define (guard-node guard x)
  (match guard
    (((key top . height) . _)
     `((key . ,(string-append key "-guard")) (kind . "rect") (order . -1) (input . "block")
       (bounds . ,(vector x (+ margin top) card-width height)) (color . #(0 0 0 0))))))

;; The scene for an output WIDTH wide.
(define (popup-nodes p width)
  (let* ((entries (popup-entries p))
         (shown (take entries (min shown-limit (length entries))))
         (x (max 0 (- width card-width margin)))
         (cards (map (lambda (e)
                       (list (entry-key e)
                             (record-note (art p) (popup-entry-record e)
                                          #:count (length (entry-ids e)))
                             (popup-entry-expanded? e)
                             (equal? (entry-key e) (and=> (copied p) car))))
                     shown))
         (nodes (drag-nodes
                 (panel-view-nodes! (drawing p) "popups"
                                    (popups-view cards (- (length entries) (length shown)))
                                    #:focus? #f)
                 (drawing p)
                 (lambda (action)
                   (match action
                     (('card key)
                      (match (gesture p)
                        ((e . g) (if (equal? key (entry-key e)) (gesture-dx g) 0))
                        (#f 0)))
                     (_ #f)))
                 (if (gesture p) 0 270))))
    (set-slots! p (let loop ((shown shown) (top 0))
                    (if (null? shown)
                        '()
                        (let ((height (note-height (popup-entry-record (car shown))
                                                   (popup-entry-expanded? (car shown)))))
                          (acons (entry-key (car shown)) (cons top height)
                                 (loop (cdr shown) (+ top height card-gap)))))))
    (vector-set! nodes 0 (acons 'bounds (vector x margin card-width 0) (vector-ref nodes 0)))
    (list->vector
     (append (vector->list nodes)
             (map (lambda (guard) (guard-node guard x)) (guards p))))))

(define (find-entry p key)
  (find (lambda (e) (equal? key (entry-key e))) (popup-entries p)))

(define (active-ids p e)
  (filter (lambda (id) (by-id (records (snapshot p) "active") id)) (entry-ids e)))

(define (close! p e now)
  (set-hidden! p (let ((all (append (entry-ids e) (hidden p))))
                   (take all (min 200 (length all)))))
  (leave! p e now))

(define (invoke! p e action)
  (commander-add! (commander p)
                  `((type . "invoke") (id . ,(field (popup-entry-record e) "id")) (key . ,action))))

(define (press-action! p e action now)
  (match action
    (('toggle _) (set-expanded! e (not (popup-entry-expanded? e))))
    (('close _)
     (for-each (lambda (id) (commander-add! (commander p) `((type . "dismiss") (id . ,id))))
               (active-ids p e))
     (close! p e now))
    (('invoke _ key) (invoke! p e key))
    (('copy _)
     (when (copy-text! (field (popup-entry-record e) "body"))
       (set-copied! p (cons (entry-key e) (+ now 3000)))))
    (('card _)
     (let ((actions (field (popup-entry-record e) "actions")))
       (when (and (notif (settings p) #f "actionOnClick")
                  (field (popup-entry-record e) "actionable")
                  (= 1 (vector-length actions)))
         (invoke! p e (field (vector-ref actions 0) "key")))))
    (_ #f)))

;; Handles one renderer input message; #t when the scene may have changed.
(define (popups-input! p message now)
  (let* ((key (field message "key"))
         (event (field message "event"))
         (action (and (string? key) (panel-view-action (drawing p) key)))
         (e (and action (find-entry p (cadr action))))
         (card? (and action (eq? 'card (car action))))
         (x (field message "x"))
         (y (field message "y")))
    (cond
     ((and (equal? event "activate") (field message "link"))
      => (lambda (link) (open-link! link) #t))
     ((member event '("drag" "release" "cancel"))
      (match (gesture p)
        ((held . g)
         (let ((g (if (equal? event "cancel") g (gesture-move g x y))))
           (if (equal? event "drag")
               (begin
                 (set-gesture! p (cons held g))
                 (when (> (abs (gesture-dy g)) (notif (settings p) 20 "expandThreshold"))
                   (set-expanded! held (positive? (gesture-dy g)))))
               (begin
                 (set-gesture! p #f)
                 (match (and (equal? event "release")
                             (gesture-end g card-width (notif (settings p) 0.3 "clearThreshold")))
                   ;; A swipe hides the toast but keeps the notification.
                   ((or 'left 'right) (close! p held now))
                   ('click (press-action! p held (list 'card (entry-key held)) now))
                   (_ #f)))))
         #t)
        (#f #f)))
     ((not e) #f)
     ((equal? event "hover_enter") (set-hovered! e #t) #t)
     ((equal? event "hover_leave")
      (set-hovered! e #f)
      (set-until! e (+ now (notif (settings p) 5000 "defaultExpireTimeout")))
      #t)
     ((equal? event "press")
      (and card? (begin (set-gesture! p (cons e (gesture-start x y))) #t)))
     ((equal? event "activate")
      ;; The card's click is decided on release, after any drag.
      (and (not card?) (begin (press-action! p e action now) #t)))
     (else #f))))

(define (popups-requests! p send)
  (let ((request (commander-next! (commander p) (snapshot p))))
    (when request (send request))))

;; Call after `popups-observe!`, so the next command names the new revision.
(define (popups-reply! p message)
  (commander-reply! (commander p) message))

(define (run-notification-popups renderer server overlay-control)
  (let ((p (make-popups)) (model (make-notifications-ui)) (server-port #f) (read-message #f)
        (connection #f) (width 1920) (shown? #f) (dirty? #f))
    (define watch (make-scheme-watch))
    (define (data) '((sensitive . #t) (input_region . "nodes") (keyboard . "none")))
    (define (send request) (ui-write-json! server-port request))
    (let loop ()
      (catch #t
        (lambda ()
          (unless server-port
            (set! server-port (notifications-open-control server))
            (set! read-message (notification-reader server-port)))
          (let drain ()
            (let ((message (read-message)))
              (when message
                (notifications-message! model message)
                (popups-observe! p (notifications-snapshot model) (panel-monotonic-ms))
                (popups-reply! p message)
                (set! dirty? #t)
                (drain))))
          (popups-requests! p send))
        (lambda (key . args)
          (when (memq key '(quit interrupt)) (apply throw key args))
          (when server-port (close-port server-port))
          (set! server-port #f)
          (notifications-disconnected! model)
          (popups-observe! p #f (panel-monotonic-ms))
          (set! dirty? #t)))
      (when (popups-tick! p (panel-monotonic-ms)) (set! dirty? #t))
      (when (scheme-watch-poll! watch (panel-monotonic-ms)) (set! dirty? #t))
      (catch #t
        (lambda ()
          (unless connection
            (set! connection (make-ui-client renderer "notification-popups" (popup-nodes p width) (data)))
            (ui-connect! connection)
            (set! dirty? #f))
          (let drain ()
            (let ((message (ui-receive connection #:timeout 0)))
              (when message
                (match (field message "type")
                  ("viewport"
                   (let ((w (field message "width")))
                     (when (and (integer? w) (> w 0)) (set! width w) (set! dirty? #t))))
                  ("input"
                   (when (and (equal? (field message "epoch") (ui-epoch connection))
                              (popups-input! p message (panel-monotonic-ms)))
                     (set! dirty? #t)))
                  (_ #f))
                (drain))))
          (when dirty?
            (ui-sync! connection (popup-nodes p width) #:data (data))
            (set! dirty? #f))
          (let ((want? (popups-showing? p)))
            (unless (eq? want? shown?)
              (when (stage-overlay-command! overlay-control (if want? "show" "hide"))
                (set! shown? want?)))))
        (lambda (key . args)
          (when (memq key '(quit interrupt)) (apply throw key args))
          (when connection (ui-close! connection))
          (set! connection #f)
          (set! dirty? #t)))
      (select (append (if server-port (list server-port) '())
                      (if (and connection (ui-port connection)) (list (ui-port connection)) '()))
              '() '()
              ;; Nothing wakes the loop for dirt, timers or an absent peer.
              0 (cond (dirty? 10000) ((popups-showing? p) 50000) ((and server-port connection) 500000) (else 900000)))
      (loop))))

(when (string-suffix? "scheme/burl/notification-popups.scm" (car (command-line)))
  (sigaction SIGPIPE SIG_IGN)
  (sigaction SIGTERM (lambda (_) (throw 'quit 0)))
  (sigaction SIGINT (lambda (_) (throw 'quit 0)))
  (match (cdr (command-line))
    ((renderer server overlay-control)
     (install-tokens!)
     (run-notification-popups renderer server overlay-control))
    (_ (display "Usage: guile -L scheme scheme/burl/notification-popups.scm RENDERER SERVER-CONTROL OVERLAY-CONTROL\n"
                (current-error-port))
       (exit 2))))
