(define-module (burl list-motion)
  #:use-module (burl panel-kit)
  #:use-module ((text-layout) #:select (layout-native-provider))
  #:use-module (hearth ui)
  #:use-module (srfi srfi-1)
  #:use-module (srfi srfi-9)
  #:use-module (srfi srfi-11)
  #:export (faded text-measurer text-lines
            make-lift-stack stack-lifts! stack-settle!
            make-motion motion-sync! motion-list motion-key motion-value motion-phase
            motion-lifts! motion-step!))

;; What the list animations of notifications and toasts share.  The renderer
;; animates colour and offset only, so a card fades by its nodes' alpha, and a
;; list closes up by offsetting the cards that moved back to where they were.

(define (with node key value)
  (acons key value (alist-delete key node)))

(define (clear color)
  (vector (vector-ref color 0) (vector-ref color 1) (vector-ref color 2) 0.0))

;; NODES faded out when AWAY?; their colours take MS to change either way.
(define (faded nodes away? ms)
  (map (lambda (node)
         (if (equal? (assq-ref node 'kind) "group")
             node
             (let* ((color (or (assq-ref node 'color) #(1.0 1.0 1.0 1.0)))
                    (node (with node 'transitions
                                (with (or (assq-ref node 'transitions) '()) 'color ms)))
                    (border (assq-ref node 'border)))
               (cond ((not away?) node)
                     ;; A border switches without a transition.
                     (border (with (with node 'color (clear color))
                                   'border (with border 'color (clear (assq-ref border 'color)))))
                     (else (with node 'color (clear color)))))))
       nodes))

;;; Closing up

;; Where each key of a vertical list was drawn, and how far it has to go.
(define-record-type <stack>
  (%make-stack tops lifts)
  stack?
  (tops tops set-tops!)
  (lifts lifts set-lifts!))

(define (make-lift-stack) (%make-stack '() '()))

;; The offset each of KEYS, HEIGHTS tall and GAP apart, is drawn with so that it
;; stays where it last was until `stack-settle!`.
(define (stack-lifts! stack keys heights gap)
  (let loop ((keys keys) (heights heights) (top 0) (new-tops '()) (new-lifts '()) (result '()))
    (if (null? keys)
        (begin
          (set-tops! stack new-tops)
          (set-lifts! stack new-lifts)
          (reverse result))
        (let* ((key (car keys))
               (old (assoc key (tops stack)))
               (lift (+ (or (assoc-ref (lifts stack) key) 0)
                        (if old (- (cdr old) top) 0))))
          (loop (cdr keys) (cdr heights) (+ top (car heights) gap)
                (acons key top new-tops)
                (acons key lift new-lifts)
                (cons lift result))))))

;; #t when something was lifted and the scene has to be drawn again.
(define (stack-settle! stack)
  (and (any (lambda (entry) (not (zero? (cdr entry)))) (lifts stack))
       (begin (set-lifts! stack '()) #t)))

;;; Entering and leaving

(define-record-type <item>
  (make-item key value phase since)
  item?
  (key motion-key)
  (value motion-value)
  ;; entering, shown or leaving
  (phase motion-phase)
  (since item-since))

(define-record-type <motion>
  (%make-motion ms items stack)
  motion?
  (ms motion-ms)
  (items motion-items set-items!) ; #f before the first list
  (stack motion-stack))

(define (make-motion ms) (%make-motion ms #f (make-lift-stack)))

(define (motion-list motion) (or (motion-items motion) '()))

;; ITEMS with GHOST after the item keyed PREVIOUS, else first.
(define (insert-after items previous ghost)
  (let-values (((before after)
                (break (lambda (item) (equal? previous (motion-key item))) items)))
    (if (pair? after)
        (append before (list (car after) ghost) (cdr after))
        (cons ghost items))))

;; ENTRIES, a list of (KEY . VALUE), is what the list now holds.  Departed items
;; keep their place while they leave.  Returns the keys that came in or back.
;; Call only when the result is about to be drawn.
(define (motion-sync! motion entries now)
  (let* ((old (motion-items motion))
         (came '())
         (current
          (map (lambda (entry)
                 (let* ((was (and old (find (lambda (item) (equal? (car entry) (motion-key item)))
                                            old)))
                        (back? (and was (eq? 'leaving (motion-phase was))))
                        (phase (cond ((or (not old) back?) 'shown)
                                     (was (motion-phase was))
                                     (else 'entering))))
                   (when (and old (or (not was) back?))
                     (set! came (cons (car entry) came)))
                   (make-item (car entry) (cdr entry) phase now)))
               entries)))
    (let loop ((rest (or old '())) (previous #f) (next current))
      (if (null? rest)
          (set-items! motion next)
          (let* ((item (car rest))
                 (key (motion-key item)))
            (loop (cdr rest) key
                  (if (assoc key entries)
                      next
                      (insert-after next previous
                                    (if (eq? 'leaving (motion-phase item))
                                        item
                                        (make-item key (motion-value item) 'leaving now))))))))
    came))

(define (motion-lifts! motion heights gap)
  (stack-lifts! (motion-stack motion) (map motion-key (motion-list motion)) heights gap))

;; Ends what the last drawing started; #t when the scene has to be drawn again.
(define (motion-step! motion now)
  (let* ((changed? #f)
         (next (filter-map
                (lambda (item)
                  (case (motion-phase item)
                    ((entering)
                     (set! changed? #t)
                     (make-item (motion-key item) (motion-value item) 'shown now))
                    ((leaving)
                     (if (>= (- now (item-since item)) (motion-ms motion))
                         (begin (set! changed? #t) #f)
                         item))
                    (else item)))
                (motion-list motion)))
         (settled? (stack-settle! (motion-stack motion))))
    (when (motion-items motion) (set-items! motion next))
    (or changed? settled?)))

;;; Heights

;; (TEXT WIDTH SIZE) items -> a line count for each.
(define (native-lines items)
  (map (lambda (result) (vector-length (ui-field result "lines")))
       ((layout-native-provider (string-append (panel-bin-directory) "/hearth")) items)))

(define (guessed-lines items)
  (map (lambda (item)
         (apply (lambda (text width size)
                  (fold (lambda (line total)
                          (+ total (max 1 (inexact->exact
                                           (ceiling (/ (* 0.55 size (string-length line)) width))))))
                        0 (string-split text #\newline)))
                item))
       items))

(define text-measurer (make-parameter native-lines))

(define counts (make-hash-table))

;; How many lines TEXT takes at SIZE when wrapped to WIDTH.
(define (text-lines text width size)
  (let ((item (list text width size)))
    (or (hash-ref counts item)
        (let ((count (car (or (false-if-exception ((text-measurer) (list item)))
                              (guessed-lines (list item))))))
          (when (>= (hash-count (const #t) counts) 512)
            (hash-clear! counts))
          (hash-set! counts item count)
          count))))
