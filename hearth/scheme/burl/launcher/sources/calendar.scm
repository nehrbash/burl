(define-module (burl launcher sources calendar)
  #:use-module (burl launcher sources node)
  #:use-module (ice-9 regex)
  #:use-module (srfi srfi-1)
  #:use-module (srfi srfi-13)
  #:export (calendar-files parse-agenda calendar-results days-from-civil collect-calendar))

(define horizon-days 30)
(define max-events 40)
(define max-file-bytes (* 4 1048576))

(define heading (make-regexp "^\\*+[ \t]+(.*)$" regexp/extended))
(define timestamp (make-regexp "<([0-9]{4})-([0-9]{2})-([0-9]{2})([^>]*)>" regexp/extended))
(define trailing-time
  (make-regexp "[ \t]([0-9]{2}:[0-9]{2})(-[0-9]{2}:[0-9]{2})?$" regexp/extended))

(define (calendar-files host)
  (let ((home (host-home host)))
    (remove string-null?
            (string-split (or (host-env host "BURL_CALENDAR_FILE")
                              (string-append home "/doc/gcal.org:" home "/doc/gcal-work.org"))
                          #\:))))

;; Days since 1970-01-01 in the proleptic Gregorian calendar.
(define (days-from-civil year month day)
  (let* ((year (if (<= month 2) (- year 1) year))
         (era (floor-quotient year 400))
         (year-of-era (- year (* era 400)))
         (day-of-year (+ (quotient (+ (* 153 (+ month (if (> month 2) -3 9))) 2) 5) day -1))
         (day-of-era (+ (* year-of-era 365) (quotient year-of-era 4)
                        (- (quotient year-of-era 100)) day-of-year)))
    (+ (* era 146097) day-of-era -719468)))

(define (valid-date? year month day)
  (and (<= 1 month 12)
       (<= 1 day
           (- (days-from-civil (if (= month 12) (+ year 1) year) (if (= month 12) 1 (+ month 1)) 1)
              (days-from-civil year month 1)))))

(define weekdays #("Sun" "Mon" "Tue" "Wed" "Thu" "Fri" "Sat"))
(define months #("Jan" "Feb" "Mar" "Apr" "May" "Jun" "Jul" "Aug" "Sep" "Oct" "Nov" "Dec"))

(define (day-label days month day)
  (format #f "~a ~a ~a"
          (vector-ref weekdays (modulo (+ days 4) 7)) (vector-ref months (- month 1)) day))

(define (iso year month day)
  (string-append (number->string year) "-"
                 (string-pad (number->string month) 2 #\0) "-"
                 (string-pad (number->string day) 2 #\0)))

;; (TITLE DATE DAY-LABEL TIME) for every heading of TEXT whose first timestamp
;; falls in the horizon from TODAY, in days since the epoch.
(define (parse-agenda text today)
  (let loop ((lines (string-split text #\newline)) (title #f) (found '()))
    (if (null? lines)
        (reverse found)
        (let* ((line (string-trim-right (car lines) #\return))
               (head (regexp-exec heading line))
               (stamp (and (not head) title (regexp-exec timestamp line))))
          (cond
           (head (loop (cdr lines) (string-trim-both (match:substring head 1)) found))
           ((not stamp) (loop (cdr lines) title found))
           (else
            (let* ((year (string->number (match:substring stamp 1)))
                   (month (string->number (match:substring stamp 2)))
                   (day (string->number (match:substring stamp 3)))
                   (days (and (valid-date? year month day) (days-from-civil year month day)))
                   (time (regexp-exec trailing-time (match:substring stamp 4))))
              (loop (cdr lines)
                    #f
                    (if (and days (<= today days (+ today horizon-days))
                             (not (string-null? title)))
                        (cons (list title (iso year month day) (day-label days month day)
                                    (if time (match:substring time 1) ""))
                              found)
                        found)))))))))

;; EVENTS are (FILE TITLE DATE DAY-LABEL TIME); the events of one day hang off
;; the first of them.
(define (calendar-results events)
  (let loop ((rest (take-most events max-events)) (index 0) (hubs '()) (items '()) (edges '()))
    (if (null? rest)
        (make-result (reverse items) (reverse edges))
        (apply
         (lambda (file title date label time)
           (let* ((id (string-append "event:" date ":" (number->string index)))
                  (when-text (if (string-null? time) "All day" time))
                  (hub (assoc-ref hubs date))
                  (item (make-item
                         (make-node id "event" title
                                    #:data `(("details" . ,(vector (string-append
                                                                    label " · " when-text)))))
                         `(("kind" . "event") ("file" . ,file) ("title" . ,title))
                         #f)))
             (loop (cdr rest) (+ index 1)
                   (if hub hubs (acons date id hubs))
                   (cons item items)
                   (if hub (cons (cons id hub) edges) edges))))
         (car rest)))))

(define (today-days)
  (let ((now (localtime (current-time))))
    (days-from-civil (+ 1900 (tm:year now)) (+ 1 (tm:mon now)) (tm:mday now))))

(define (collect-calendar host done)
  (host-after
   host 0
   (lambda ()
     (let* ((today (today-days))
            (read (filter-map (lambda (path)
                                (let ((text (read-text-file path max-file-bytes)))
                                  (and text (cons path text))))
                              (calendar-files host))))
       (done "cal"
             (if (null? read)
                 (unavailable "No agenda file could be read")
                 (calendar-results
                  (append-map (lambda (file)
                                (map (lambda (event) (cons (car file) event))
                                     (parse-agenda (cdr file) today)))
                              read))))))))
