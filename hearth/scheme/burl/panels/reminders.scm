(define-module (burl panels reminders)
  #:declarative? #f
  #:use-module (burl panel-kit)
  #:use-module (burl task-nudge)
  #:use-module (burl tasks-worker)
  #:use-module (hearth controls)
  #:use-module (hearth theme)
  #:use-module (ice-9 match)
  #:use-module (srfi srfi-1)
  #:use-module (srfi srfi-9)
  #:export (make-timer-ui timer-message! timer-activate! timer-nodes
            make-panel panel-nodes panel-data panel-message! panel-activate! panel-worker-specs
            panel-tick! panel-closed?))

;; The bar's focus popout (Burl's TaskTimerPanel) and, under the name
;; `focustimer`, its standalone focus timer (FocusTimerPanel).

(define-record-type <timer-ui>
  (%make-timer-ui mode state error sequence pending closed shown focus-path request-path)
  timer-ui?
  (mode mode)
  (state state set-state!)
  (error action-error set-error!)
  (sequence sequence set-sequence!)
  (pending pending set-pending!)
  (closed closed? set-closed!)
  (shown shown set-shown!)
  (focus-path focus-path)
  (request-path request-path))

(define* (make-timer-ui #:optional (mode 'task)
                        #:key (focus-path (focus-file)) (request-path (request-file)))
  (%make-timer-ui mode #f #f 0 #f #f #f focus-path request-path))

;;; Standalone timer

(define (current-focus model now)
  (car (focus-step (focus-load (focus-path model)) now)))

;;; Messages and actions

(define (timer-message! model message)
  (match (task-field message "type")
    ("unavailable"
     (set-pending! model #f)
     (set-error! model "Emacs task integration is unavailable.")
     #t)
    ("result"
     (and (equal? (task-field message "request_id") (pending model))
          (begin
            (set-pending! model #f)
            (set-error! model
                        (and (not (equal? (task-field message "status") "applied"))
                             (or (task-field message "error") "Emacs rejected the request")))
            #t)))
    (_
     (let ((next (task-field message "state")))
       (and (equal? (task-field message "service") "burl-tasks")
            next
            (not (equal? next (state model)))
            (begin (set-state! model next) #t))))))

(define (request! model send! action)
  (and (not (pending model))
       (begin
         (set-sequence! model (+ 1 (sequence model)))
         (let ((id (format #f "timer-~a" (sequence model))))
           (catch #t
             (lambda ()
               (send! "tasks" (tasks-action-line id `((action . ,action))))
               (set-pending! model id)
               (set-error! model #f))
             (lambda _ (set-error! model "Emacs task integration is unavailable.")))
           #t))))

(define (timer-activate! model key send!)
  (let ((now (panel-wall-ms)))
    (cond
     ((equal? key "timer-break")
      (if (snapshot-on-break? (state model))
          (begin (request-write! (request-path model) "close")
                 (request! model send! "end-break"))
          (request! model send! "start-break")))
     ((equal? key "timer-tasks")
      (request-write! (request-path model) "open")
      (set-closed! model #t)
      #t)
     ((equal? key "focusTimerToggle")
      (focus-save! (focus-path model) (focus-toggle (current-focus model now) now))
      #t)
     ((equal? key "focusTimerReset")
      (and (focus-field (current-focus model now) "active")
           (begin (focus-save! (focus-path model) focus-idle) #t)))
     (else #f))))

;;; Scene

(define (linear v)
  (if (<= v 0.04045) (/ v 12.92) (expt (/ (+ v 0.055) 1.055) 2.4)))
(define (srgb r g b)
  (vector (linear (/ r 255.0)) (linear (/ g 255.0)) (linear (/ b 255.0)) 1.0))
(define (with-alpha color alpha)
  (vector (vector-ref color 0) (vector-ref color 1) (vector-ref color 2) alpha))
(define break-ink (srgb #x8a #xbd #xb5))
(define timer-track (srgb #x35 #x2d #x36))

(define* (label key text #:key (size 13) (color (theme-color 'text)) (style '())
                (overflow "ellipsis") (family #f) (spacing #f))
  (let ((node (car (layout-text key text #:size size #:color color #:style style
                                #:overflow overflow))))
    (list (append node
                  (if family `((font_family . ,family)) '())
                  (if spacing `((letter_spacing . ,spacing)) '())))))

(define (dial size margin ink opacity value foreground track time caption gap)
  (apply layout-column "timer-dial"
         `((width . ,size) (height . ,size) (self . "center") (justify . "center")
           (align . "center") (gap . ,gap) (shrink . 0))
         (append
          (map list (seal-nodes "timer-seal" 0 0 size ink opacity))
          (map list (progress-nodes "timer-progress" 0 0 size margin 3 value foreground track))
          (list (label "timer-time" time #:size 30 #:family "DejaVu Sans Mono")
                (label "timer-caption" caption #:size 10 #:spacing 2 #:color ink)))))

(define (heading text)
  (label "timer-heading" text #:size 12 #:spacing 2 #:color (theme-color 'primary)))

(define (task-nodes model now)
  (let* ((snapshot (state model))
         (pomodoro (task-field snapshot "pomodoro"))
         (enabled? (eq? #t (task-field pomodoro "enabled")))
         (break? (snapshot-on-break? snapshot))
         (brass (theme-color 'primary)))
    (layout-column "timer-panel" '((width . 400) (padding . 20) (gap . 12))
      (heading "FOCUS & REST")
      (dial 170 14 brass 0.5 (ring-value snapshot now)
            (if break? (theme-color 'accent) brass) (with-alpha brass 0.12)
            (if enabled? (countdown-text (live-remaining snapshot now)) "OFF")
            (cond (break? "REST") (enabled? "FOCUS") (else "REMINDERS")) 6)
      (label "timer-task" (or (task-field pomodoro "task") "No active task") #:overflow "wrap")
      (layout-row "timer-actions" '((gap . 8))
        (layout-button "timer-break" (if break? "End break" "Take a break")
                       (not (pending model)) 'primary)
        (layout-button "timer-tasks" "Open tasks" #t 'surface-raised))
      (and (action-error model)
           (label "timer-error" (action-error model) #:color (theme-color 'danger)
                  #:overflow "wrap")))))

(define (focus-nodes model now)
  (let* ((f (current-focus model now))
         (active? (focus-field f "active"))
         (running? (focus-field f "running"))
         (brass (theme-color 'primary))
         (muted (theme-color 'text-muted)))
    (layout-column "timer-panel" '((width . 380) (padding . 20) (gap . 14))
      (heading "FOCUS TIMER")
      (dial 150 12 brass 0.45 (if active? (- 1 (focus-progress f now)) 1)
            (if (focus-field f "on-break") break-ink brass) timer-track
            (focus-text (focus-remaining f now))
            (cond ((not active?) "READY") ((not running?) "PAUSED")
                  ((focus-field f "on-break") "BREAK") (else "FOCUS"))
            4)
      (layout-row "timer-actions" '((gap . 10) (justify . "center"))
        (layout-button "focusTimerToggle"
                       (cond (running? "Pause") (active? "Resume") (else "Start focus")) #t 'primary)
        (layout-button "focusTimerReset" "Reset" active? 'surface-raised))
      (label "timer-sessions" (format #f "~a focus sessions completed" (focus-field f "sessions"))
             #:size 12 #:color muted #:style '((self . "center")))
      (label "timer-about"
             "25 minutes of focus, then a 5-minute break. Repeats until paused or reset."
             #:size 12 #:color muted #:overflow "wrap")
      (label "timer-separate" "Task clocking and its break reminders are separate."
             #:size 11 #:color muted #:overflow "wrap"))))

(define (shown-value model now)
  (if (eq? (mode model) 'focus)
      (focus-status (current-focus model now) now)
      (live-remaining (state model) now)))

(define (timer-nodes model)
  (let ((now (panel-wall-ms)))
    (set-shown! model (shown-value model now))
    (list->vector (if (eq? (mode model) 'focus) (focus-nodes model now) (task-nodes model now)))))

;;; Panel hooks for (hearth panel-host)

(define (make-panel name) (make-timer-ui (if (equal? name "focustimer") 'focus 'task)))
(define (panel-nodes model) (timer-nodes model))
(define (panel-data model) '((surface . "reminders")))
(define (panel-worker-specs model)
  (if (eq? (mode model) 'focus) '() (list (tasks-worker-spec "tasks"))))
(define (panel-message! model worker message _send!)
  (unless (equal? worker "tasks") (error "Unknown focus panel worker" worker))
  (timer-message! model message))
(define (panel-activate! model key send!) (timer-activate! model key send!))
(define (panel-tick! model _now)
  (not (equal? (shown model) (shown-value model (panel-wall-ms)))))
(define (panel-closed? model) (closed? model))
