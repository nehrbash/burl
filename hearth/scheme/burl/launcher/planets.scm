;; The planets of the launcher's sky and the flight between them.  A filter brings its
;; planet near; clearing it goes back to the whole sky.  Pure.
(define-module (burl launcher planets)
  #:use-module (srfi srfi-1)
  #:use-module (srfi srfi-9)
  #:export (segments->planet at-rest fly flight-landed? flight-land flight-hold
            flight-from flight-to flight-held flight-moving? flight-ms))

(define flight-ms 900)
;; The renderer starts a scene's tweens a little after the scene was made.
(define landing-slack-ms 60)

;; The renderer's "in_out_cubic" for shaders.
(define (flight-curve t)
  (cond ((<= t 0) 0)
        ((>= t 1) 1)
        ((< t 1/2) (* 4 t t t))
        (else (- 1 (/ (expt (- 2 (* 2 t)) 3) 2)))))

;; In the order of WORLDS in shaders/launcher-sky.wgsl.
(define planet-kinds
  '(("mail" "event")
    ("steam")
    ("webBookmark" "webFolder" "webHistory" "webTab")
    ("spotifyPlaylist" "spotifyTrack")
    ("roam")
    ("client" "workspace" "monitor")
    ("app" "category" "file" "recent" "bookmark" "project")))

(define (segment->planet segment)
  (let ((category (assq-ref segment 'category)))
    (if (and category (string-ci=? category "game"))
        1
        (any (lambda (kind) (list-index (lambda (kinds) (member kind kinds)) planet-kinds))
             (assq-ref segment 'kinds)))))

;; The planet of a query's scopes, -1 for the whole sky.
(define (segments->planet segments)
  (or (any segment->planet segments) -1))

;; HELD is how near FROM was when the flight began, below 1 after an interrupted one.
(define-record-type <flight>
  (make-flight from to held start)
  flight?
  (from flight-from)
  (to flight-to)
  (held flight-held)
  (start flight-start))

(define (at-rest planet) (make-flight planet planet 1.0 #f))
(define (flight-moving? flight) (and (flight-start flight) #t))

(define (fly flight planet now)
  (make-flight (flight-from flight) planet (flight-held flight) now))

(define (flight-landed? flight now)
  (and (flight-start flight)
       (>= (- now (flight-start flight)) (+ flight-ms landing-slack-ms))))

(define (flight-land flight) (at-rest (flight-to flight)))

;; FLIGHT stopped where it is: the planet in view, and how near.  The shader's `flight'
;; function draws the same path.
(define (flight-hold flight now)
  (if (not (flight-start flight))
      flight
      (let ((t (flight-curve (/ (- now (flight-start flight)) flight-ms)))
            (from (flight-from flight))
            (to (flight-to flight))
            (held (flight-held flight)))
        (define (stop planet near)
          (make-flight planet planet (exact->inexact near) #f))
        (cond ((= from to) (stop from (+ held (* t (- 1 held)))))
              ((< to 0) (stop from (* held (- 1 t))))
              ((< from 0) (stop to t))
              ((< t 1/2) (stop from (* held (- 1 (* 2 t)))))
              (else (stop to (- (* 2 t) 1)))))))
