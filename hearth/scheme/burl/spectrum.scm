(define-module (burl spectrum)
  #:use-module (ice-9 binary-ports)
  #:use-module (ice-9 match)
  #:use-module (rnrs bytevectors)
  #:use-module (srfi srfi-1)
  #:use-module (srfi srfi-9)
  #:export (parse-levels monstercat feed-action retry-ms
            make-spectrum-feed spectrum-feed-poll! spectrum-feed-ports spectrum-feed-stop!))

;; What the default output plays, as levels from the bass up, read from hearth-spectrum.

(define level-range 1000)
(define max-buffer 65536)
(define retry-ms 5000)

;; COUNT levels in 0..1 from one line of hearth-spectrum's output, or #f.
(define (parse-levels line count)
  (let ((levels (filter-map (lambda (text)
                              (let ((n (string->number text)))
                                (and n (real? n)
                                     (exact->inexact (max 0 (min 1 (/ n level-range)))))))
                            (string-split (string-trim-both line) #\;))))
    (and (= count (length levels)) levels)))

;; Each bar keeps at least two thirds of its neighbour, from both sides.
(define (monstercat levels)
  (define (sweep levels)
    (reverse
     (cdr (fold (lambda (value state)
                  (let ((carry (max value (/ (car state) 1.5))))
                    (cons carry (cons carry (cdr state)))))
                (list 0.0)
                levels))))
  (map max (sweep levels) (reverse (sweep (reverse levels)))))

;; One that died, with PipeWire restarting say, is started again after RETRY-AT.
(define (feed-action wanted? running? now retry-at)
  (cond ((not wanted?) (and running? 'stop))
        ((and (not running?) (>= now retry-at)) 'start)
        (else #f)))

(define (program)
  (let ((bin (getenv "HEARTH_BIN")))
    (if bin (string-append bin "/hearth-spectrum") "hearth-spectrum")))

;; (PID . PORT), or #f.
(define (start arguments)
  (let* ((ends (pipe))
         (null (open-file "/dev/null" "r+"))
         (pid (false-if-exception
               (spawn (program) (cons "hearth-spectrum" arguments)
                      #:input null #:output (cdr ends) #:error null))))
    (close-port (cdr ends))
    (close-port null)
    (if pid
        (begin (setvbuf (car ends) 'block 65536) (cons pid (car ends)))
        (begin (close-port (car ends))
               (display "spectrum: cannot run hearth-spectrum\n" (current-error-port))
               #f))))

;; (LINE . REST): the newest complete line of TEXT, or #f, and what follows it.
(define (newest-line text)
  (let ((end (string-rindex text #\newline)))
    (if (not end)
        (cons #f text)
        (let ((start (string-rindex text #\newline 0 end)))
          (cons (substring text (if start (+ start 1) 0) end)
                (substring text (+ end 1)))))))

(define-record-type <feed>
  (make-feed bands channels arguments process buffer retry-at)
  feed?
  (bands feed-bands)
  (channels feed-channels)
  (arguments feed-arguments)
  (process feed-process set-feed-process!)
  (buffer feed-buffer set-feed-buffer!)
  (retry-at feed-retry-at set-feed-retry-at!))

;; Listens only while its levels are wanted: BANDS for each of CHANNELS, 1 being both mixed.
(define* (make-spectrum-feed bands #:key (channels 1) (fps 30))
  (make-feed bands channels
             (list "--bands" (number->string bands) "--channels" (number->string channels)
                   "--fps" (number->string fps))
             #f "" 0))

(define (spectrum-feed-ports feed)
  (match (feed-process feed)
    ((_ . port) (list port))
    (#f '())))

(define (spectrum-feed-stop! feed)
  (match (feed-process feed)
    ((pid . port)
     (close-port port)
     (false-if-exception (kill pid SIGTERM))
     (false-if-exception (waitpid pid))
     (set-feed-process! feed #f)
     (set-feed-buffer! feed ""))
    (#f #f)))

;; The newest levels since the last call, one channel after the other, `ended' once listening
;; has stopped, or #f.
(define (spectrum-feed-poll! feed wanted? now)
  (define (retry-later!) (set-feed-retry-at! feed (+ now retry-ms)))
  (define (read! port)
    (let ((chunk (get-bytevector-some port)))
      (if (eof-object? chunk)
          (begin (spectrum-feed-stop! feed) (retry-later!) 'ended)
          (match (newest-line (string-append (feed-buffer feed) (utf8->string chunk)))
            ((line . rest)
             (set-feed-buffer! feed (if (> (string-length rest) max-buffer) "" rest))
             (and line (parse-levels line (* (feed-bands feed) (feed-channels feed)))))))))
  (case (feed-action wanted? (and (feed-process feed) #t) now (feed-retry-at feed))
    ((stop) (spectrum-feed-stop! feed) 'ended)
    ((start)
     (set-feed-process! feed (start (feed-arguments feed)))
     (unless (feed-process feed) (retry-later!))
     #f)
    (else
     (match (spectrum-feed-ports feed)
       ((port) (and (pair? (car (select (list port) '() '() 0 0))) (read! port)))
       (() #f)))))
