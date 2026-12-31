(use-modules (settings-driver))

(define page (load-page 'power))
(environment-set! "BURL_LID" (string-append home "/no-lid"))
(define model (make-page page))
(check (not (shown? page model "Lid")) "no lid section without a lid")

(press! page model "Lock screen")
(check (shown? page model "30 minutes") "options open")
(press! page model "1 minute")
(check (= 60 (stored "general" "idle" "lockAfter")) "delay is saved in seconds")
(check (not (shown? page model "30 minutes")) "options close")

(put! (string-append home "/lid") "")
(environment-set! "BURL_LID" (string-append home "/lid"))
(press! page model "With external monitor")
(press! page model "Lock" 0)
(check (equal? "lock" (stored "general" "lid" "actionDocked")) "docked lid action is saved")
(press! page model "Handle lid in Burl")
(check (not (key-of (nodes page model) "With external monitor")) "the system's own lid setting is left alone")

(display "Power page tests passed\n")
