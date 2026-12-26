(define-module (burl hover)
  #:use-module (srfi srfi-9)
  #:export (make-hover hover-enter! hover-leave! hover-key hover-open hover-pinned? hover-pin!
            hover-closing! hover-closed! hover-quiet! hover-step! hover-wait))

;; When a hover popout opens and closes. The owner reports what the pointer
;; does, calls `hover-step!` regularly and does what it answers.

(define dwell-ms 150)
(define linger-ms 300)
;; A popout that closed by itself was dismissed, often by a click that lands on
;; the bar; entering a control right after must not bring it back.
(define dismissed-ms 500)

(define-record-type <hover>
  (%make-hover key since open pinned? closing? away quiet-until)
  hover?
  (key hover-key set-key!)
  (since since set-since!)
  (open hover-open set-open!)
  (pinned? hover-pinned? set-pinned!)
  (closing? closing? set-closing!)
  (away away set-away!)
  (quiet-until quiet-until set-quiet-until!))

(define (make-hover) (%make-hover #f 0 #f #f #f #f 0))

(define (hover-enter! hover key now)
  (set-key! hover key)
  (set-since! hover now))

(define (hover-leave! hover key)
  (when (equal? key (hover-key hover)) (set-key! hover #f)))

;; Keeps the open popout until the owner closes it.
(define (hover-pin! hover) (set-pinned! hover #t))

;; Nothing opens for the control under the pointer, or one entered within MS,
;; until it is entered again.
(define* (hover-quiet! hover now #:optional (ms 1))
  (set-quiet-until! hover (+ now ms)))

;; The owner asked the open popout to go away.
(define (hover-closing! hover) (set-closing! hover #t))

;; The popout is gone, by request or by itself.
(define (hover-closed! hover now)
  (unless (closing? hover) (hover-quiet! hover now dismissed-ms))
  (set-open! hover #f)
  (set-pinned! hover #f)
  (set-closing! hover #f)
  (set-away! hover #f))

;; Milliseconds until the control under the pointer may open, or #f.
(define (hover-wait hover now)
  (and (hover-key hover) (not (hover-open hover))
       (let ((left (- (+ (since hover) dwell-ms) now)))
         (and (positive? left) (inexact->exact (ceiling left))))))

;; 'open to open the popout of `hover-key`, 'close to close the open one, or #f.
;; OPENABLE? tells whether a control has a popout; INSIDE? whether the pointer is
;; over the open one.
(define (hover-step! hover now openable? inside?)
  (define key (hover-key hover))
  (define (ready?)
    (and key
         (>= (since hover) (quiet-until hover))
         (>= (- now (since hover)) dwell-ms)
         (openable? key)))
  (define (stay) (set-away! hover #f) #f)
  (define (close) (hover-closing! hover) 'close)
  (cond
   ((not (hover-open hover))
    (and (ready?) (begin (set-open! hover key) 'open)))
   ((or (closing? hover) (hover-pinned? hover)) #f)
   ((equal? key (hover-open hover)) (stay))
   ((ready?) (close))
   ((inside?) (stay))
   ((not (away hover)) (set-away! hover now) #f)
   ((>= (- now (away hover)) linger-ms) (close))
   (else #f)))
