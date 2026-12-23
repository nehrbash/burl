(define-module (burl brightness)
  #:use-module (burl job)
  #:use-module (burl panel-kit)
  #:use-module (ice-9 match)
  #:use-module (ice-9 regex)
  #:use-module (srfi srfi-1)
  #:use-module (srfi srfi-9)
  #:use-module (srfi srfi-13)
  #:export (parse-ddc-bus parse-ddc-level parse-backlight-level
            make-brightness brightness-step! brightness-tick!))

;; Steps one output's brightness: over DDC when ddcutil finds the monitor, else
;; the laptop backlight. One program runs at a time and steps made meanwhile add
;; up, because a DDC write takes a noticeable part of a second.

;; Other programs change the level too, so an old reading is taken again.
(define level-lifetime-ms 5000)

;; The I2C bus of the monitor on CONNECTOR in `ddcutil detect --brief`, or #f.
(define (parse-ddc-bus text connector)
  (let loop ((lines (map string-trim-both (string-split text #\newline))) (bus #f))
    (match lines
      (() #f)
      ((line . rest)
       (cond ((string-prefix? "Display " line) (loop rest #f))
             ;; ddcutil lists a monitor it cannot control under this heading.
             ((string-prefix? "Invalid display" line) (loop rest 'invalid))
             ((and (not bus) (string-match "^I2C bus: */dev/i2c-([0-9]+)$" line))
              => (lambda (m) (loop rest (match:substring m 1))))
             ((string-match "^DRM[ _]connector: *card[0-9]+-(.+)$" line)
              => (lambda (m) (if (and (string? bus) (string=? connector (match:substring m 1)))
                                 bus
                                 (loop rest bus))))
             (else (loop rest bus)))))))

(define (percent current maximum)
  (and current maximum (positive? maximum)
       (max 0 (min 100 (inexact->exact (round (* 100 (/ current maximum))))))))

;; "VCP 10 C 50 100" from `ddcutil getvcp 10 --brief`.
(define (parse-ddc-level text)
  (match (string-tokenize text)
    (("VCP" "10" "C" current maximum . _) (percent (string->number current) (string->number maximum)))
    (_ #f)))

;; "intel_backlight,backlight,400,42%,960" from `brightnessctl --machine-readable`.
(define (parse-backlight-level text)
  (match (string-split (string-trim-both text) #\,)
    ((_ _ current _ maximum) (percent (string->number current) (string->number maximum)))
    (_ #f)))

;; BUS is 'unknown, #f without DDC, or a bus number; WANTED the steps not yet
;; applied, in percent; JOB (KIND . process).
(define-record-type <brightness>
  (%make-brightness connector start poll bus level read-at wanted job)
  brightness?
  (connector connector) (start start) (poll poll)
  (bus bus set-bus!)
  (level level set-level!)
  (read-at read-at set-read-at!)
  (wanted wanted set-wanted!)
  (job job set-job!))

(define (run program . args)
  (start-job program (cons program args) #:timeout-ms 15000 #:search-path? #t))

(define* (make-brightness connector #:key (start run) (poll poll-job))
  (%make-brightness connector start poll 'unknown #f 0 0 #f))

(define (brightness-step! state percent)
  (set-wanted! state (+ (wanted state) percent)))

(define (start! state kind . command)
  (set-job! state (cons kind (apply (start state) command))))

(define (finish! state kind text now)
  (case kind
    ((detect) (set-bus! state (and text (parse-ddc-bus text (connector state)))))
    ((read)
     (let ((value (and text ((if (bus state) parse-ddc-level parse-backlight-level) text))))
       (set-level! state value)
       (set-read-at! state now)
       ;; Nothing here can be dimmed; do not retry for steps already made.
       (unless value (set-wanted! state 0))))
    ((write) (unless text (set-level! state #f)))))

(define (next! state now)
  (let ((bus (bus state)))
    (cond
     ((zero? (wanted state)) #f)
     ((eq? bus 'unknown) (start! state 'detect "ddcutil" "detect" "--brief"))
     ((or (not (level state)) (> (- now (read-at state)) level-lifetime-ms))
      (if bus
          (start! state 'read "ddcutil" "-b" bus "getvcp" "10" "--brief")
          (start! state 'read "brightnessctl" "--class=backlight" "--machine-readable")))
     (else
      (let ((target (max 0 (min 100 (+ (level state) (wanted state))))))
        (set-wanted! state 0)
        (unless (= target (level state))
          (set-level! state target)
          (set-read-at! state now)
          (if bus
              (start! state 'write "ddcutil" "-b" bus "setvcp" "10" (number->string target))
              (start! state 'write "brightnessctl" "--class=backlight" "--quiet" "set"
                      (string-append (number->string target) "%")))))))))

;; Collects a finished program and starts the next one.
(define* (brightness-tick! state #:optional (now (panel-monotonic-ms)))
  (match (job state)
    ((kind . process)
     (let ((result ((poll state) process)))
       (when result
         (set-job! state #f)
         (finish! state kind (and (pair? result) (car result)) now))))
    (#f #f))
  (unless (job state)
    (catch 'system-error
      (lambda () (next! state now))
      (lambda _
        ;; The program is missing: without ddcutil the backlight may still work.
        (if (eq? (bus state) 'unknown) (set-bus! state #f) (set-wanted! state 0))))))
