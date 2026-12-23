(define-module (burl volume-osd)
  #:use-module (hearth ui)
  #:use-module (srfi srfi-1)
  #:export (default-sink-level audio-level audio-action))

;; The audio half of the OSD, read from `hearth-audio` envelopes. Run as a script
;; it starts the whole OSD, so existing launchers keep working.

(define (field value key) (and (list? value) (ui-field value key)))

(define (default-node envelope kind)
  (let* ((state (field envelope "state"))
         (name (field (field state "defaults") kind))
         (nodes (field state "nodes")))
    (and (string? name) (vector? nodes)
         (find (lambda (n) (and (equal? (field n "kind") kind) (equal? (field n "name") name)))
               (vector->list nodes)))))

;; (LEVEL . MUTED?) of the default KIND ("sink" or "source"), or #f when unknown.
(define (audio-level envelope kind)
  (let* ((node (default-node envelope kind))
         (volumes (field node "channel_volumes_linear")))
    (and (vector? volumes) (positive? (vector-length volumes))
         (cons (max 0 (min 1 (/ (fold (lambda (v sum) (+ sum (expt (max 0 v) 1/3)))
                                      0 (vector->list volumes))
                                (vector-length volumes))))
               (eq? #t (field node "mute"))))))

(define (default-sink-level envelope) (audio-level envelope "sink"))

;; The action setting the default KIND to VALUE and unmuting it, or #f.
(define (audio-action envelope kind value)
  (let* ((node (default-node envelope kind))
         (session (field (field envelope "state") "session"))
         (id (field node "id"))
         (serial (field node "serial"))
         (capabilities (field node "capabilities")))
    (and (string? session) (integer? id) (integer? serial)
         (eq? #t (field capabilities "volume"))
         `((session . ,session) (id . ,id) (serial . ,serial)
           (action . ((action . "volume")
                      (value . ,(exact->inexact (max 0 (min 1 value))))
                      (unmute . ,(eq? #t (field capabilities "mute")))))))))

(when (string-suffix? "scheme/burl/volume-osd.scm" (car (command-line)))
  ((@ (burl osd) osd-main) (cdr (command-line))))
