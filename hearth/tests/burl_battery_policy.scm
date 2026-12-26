(use-modules (burl battery-policy) (ice-9 match))
(define (check value message) (unless value (error message)))

(define state (make-battery-state))
(define (step! now on-battery percent)
  (call-with-values
      (lambda () (battery-step state #:now-ms now #:on-battery on-battery #:percent percent))
    (lambda (next effects)
      (set! state next)
      (map (lambda (effect)
             (match effect
               (('warn level) (list 'warn (warn-level-percent level)))
               (_ effect)))
           effects))))

(check (null? (step! 0 #f 80)) "the first reading announces no charger")
(check (equal? '((charger #f)) (step! 1 #t 80)) "unplugged")
(check (equal? '((warn 20)) (step! 2 #t 19)) "first warning")
(check (null? (step! 3 #t 18)) "warned once")
(check (equal? '((warn 10) (warn 5)) (step! 4 #t 4)) "skipped levels fire highest first")
(check (equal? '((countdown 60)) (step! 5 #t 3)) "critical starts the countdown")
(check (null? (step! 60004 #t 3)) "not before the grace period")
(check (equal? '((close-sticky) (hibernate)) (step! 60005 #t 3)) "hibernate")
(check (null? (step! 70000 #t 3)) "a resume with the same reading does not loop")

(check (equal? '((countdown 60)) (step! 70001 #t 2)) "a further drop counts down again")
(check (equal? '((close-sticky) (charger #t)) (step! 70002 #f 2)) "plugging in")
(check (not (battery-countdown-pending? state)) "cancels the countdown")
(step! 200000 #f 2)
(check (equal? '((charger #f) (warn 20) (warn 10) (warn 5) (countdown 60))
               (step! 200001 #t 2))
       "warnings are armed again")

(set! state (make-battery-state))
(check (null? (step! 0 #t #f)) "an unknown charge does nothing")

(check (not (lid-docked? '("eDP-1" "lvds-1" "DSI-1"))) "internal panels only")
(define (action on-battery docked)
  (lid-action #:on-battery on-battery #:docked docked
              #:action "screenOff" #:action-on-power "lock" #:action-docked "bogus"))
(check (equal? "lock" (action #f #f)) "on power")
(check (equal? "nothing" (action #t #t)) "docked wins, bad values fall back")
(check (equal? '(lock suspend) (lid-close-steps "sleep" #t "nonsense")) "lock before sleep")
(check (equal? '(dpms-on) (lid-open-steps "screenOff")) "screen back")

(display "Battery and lid policy tests passed\n")
