(define-module (burl battery-policy)
  #:use-module (srfi srfi-1)
  #:use-module (srfi srfi-9)
  #:export (make-battery-state battery-step battery-countdown-pending?
            warn-level-percent default-warn-levels
            lid-docked? lid-action lid-close-steps lid-open-steps sleep-action))

;; Pure power policy: low-battery warnings, critical hibernate and the lid.

(define default-warn-levels
  '((("level" . 20) ("title" . "Low battery")
     ("message" . "You might want to plug in a charger")
     ("icon" . "battery_android_frame_2"))
    (("level" . 10) ("title" . "Did you see the previous message?")
     ("message" . "You should probably plug in a charger <b>now</b>")
     ("icon" . "battery_android_frame_1"))
    (("level" . 5) ("title" . "Critical battery level")
     ("message" . "PLUG THE CHARGER RIGHT NOW!!")
     ("icon" . "battery_android_alert") ("critical" . #t))))

(define (warn-level-percent level)
  (let ((value (assoc-ref level "level"))) (if (real? value) value 0)))

(define-record-type <battery>
  (%make-battery on-battery percent warned deadline)
  battery?
  (on-battery battery-on-battery)
  (percent battery-percent)
  (warned battery-warned)
  (deadline battery-deadline))

(define (make-battery-state) (%make-battery 'unknown #f '() #f))

(define (battery-countdown-pending? state) (and (battery-deadline state) #t))

;; Returns (values STATE EFFECTS).  ON-BATTERY is a boolean, PERCENT 0..100 or
;; #f when unknown.  Effects: (charger PLUGGED?), (warn LEVEL), (countdown
;; SECONDS), (close-sticky), (hibernate).  Warnings are evaluated only when the
;; reading changes, so a resume below the critical level does not loop.
(define* (battery-step state #:key now-ms on-battery percent
                       (levels default-warn-levels) (critical 3) (grace-ms 60000))
  (let* ((previous (battery-on-battery state))
         (flipped? (and (not (eq? previous 'unknown)) (not (eq? previous on-battery))))
         (plugged? (and flipped? (not on-battery)))
         (changed? (or (not (eq? previous on-battery))
                       (not (equal? percent (battery-percent state)))))
         (warned (if plugged? '() (battery-warned state)))
         (deadline (if on-battery (battery-deadline state) #f))
         (charger (cond (plugged? '((close-sticky) (charger #t)))
                        (flipped? '((charger #f)))
                        (else '())))
         (fired (if (and changed? on-battery percent)
                    (filter (lambda (level)
                              (and (<= percent (warn-level-percent level))
                                   (not (member (warn-level-percent level) warned))))
                            (sort levels (lambda (a b)
                                           (> (warn-level-percent a) (warn-level-percent b)))))
                    '()))
         (start? (and changed? on-battery percent (not deadline) (<= percent critical)))
         (deadline (if start? (+ now-ms grace-ms) deadline))
         (expired? (and deadline (not start?) (>= now-ms deadline))))
    (values
     (%make-battery on-battery percent
                    (append (map warn-level-percent fired) warned)
                    (if expired? #f deadline))
     (append charger
             (map (lambda (level) (list 'warn level)) fired)
             (if start? (list (list 'countdown (quotient grace-ms 1000))) '())
             (if expired? '((close-sticky) (hibernate)) '())))))

;;; Lid

(define lid-actions '("sleep" "lock" "screenOff" "nothing"))
(define sleep-actions '("suspend" "suspendThenHibernate" "hibernate"))

(define (sleep-action name) (if (member name sleep-actions) name "suspend"))

(define (internal-panel? name)
  (any (lambda (prefix)
         (let ((n (string-length prefix)))
           (and (>= (string-length name) n) (string-ci=? prefix (substring name 0 n)))))
       '("eDP" "LVDS" "DSI")))

(define (lid-docked? monitor-names)
  (any (lambda (name) (not (internal-panel? name))) monitor-names))

(define (known name fallback) (if (member name lid-actions) name fallback))

;; Docked wins over power source, matching logind's HandleLidSwitchDocked.
(define* (lid-action #:key on-battery docked action action-on-power action-docked)
  (cond (docked (known action-docked "nothing"))
        (on-battery (known action "sleep"))
        (else (known action-on-power "sleep"))))

;; Steps are symbols for the power function; `sleep' follows SLEEP.
(define (lid-close-steps name lock-before-sleep sleep)
  (cond ((equal? name "sleep")
         (let ((final (cond ((equal? (sleep-action sleep) "hibernate") 'hibernate)
                            ((equal? (sleep-action sleep) "suspendThenHibernate")
                             'suspend-then-hibernate)
                            (else 'suspend))))
           (if lock-before-sleep (list 'lock final) (list final))))
        ((equal? name "lock") '(lock))
        ((equal? name "screenOff") '(dpms-off))
        (else '())))

(define (lid-open-steps performed)
  (if (equal? performed "screenOff") '(dpms-on) '()))
