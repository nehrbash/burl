(define-module (burl panels reminders)
  #:declarative? #f
  #:use-module (burl panel-kit)
  #:use-module (burl panel-view)
  #:use-module (burl task-nudge)
  #:use-module (burl tasks-worker)
  #:use-module (hearth components)
  #:use-module (hearth theme)
  #:use-module (hearth view)
  #:use-module (ice-9 match)
  #:use-module (srfi srfi-9)
  #:export (make-timer-ui timer-message! timer-activate! timer-nodes
            make-panel panel-nodes panel-data panel-message! panel-activate! panel-worker-specs
            panel-tick! panel-closed?))

;; The bar's focus popout (Burl's TaskTimerPanel) and, under the name
;; `focustimer`, its standalone focus timer (FocusTimerPanel).

(define-record-type <timer-ui>
  (%make-timer-ui mode state error sequence pending closed shown focus-path request-path drawing)
  timer-ui?
  (mode mode)
  (state state set-state!)
  (error action-error set-error!)
  (sequence sequence set-sequence!)
  (pending pending set-pending!)
  (closed closed? set-closed!)
  (shown shown set-shown!)
  (focus-path focus-path)
  (request-path request-path)
  (drawing drawing))

(define* (make-timer-ui #:optional (mode 'task)
                        #:key (focus-path (focus-file)) (request-path (request-file)))
  (%make-timer-ui mode #f #f 0 #f #f #f focus-path request-path (make-panel-view)))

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

(define (perform model send!)
  (lambda (action _message)
    (let ((now (panel-wall-ms)))
      (match action
        ('break
         (if (snapshot-on-break? (state model))
             (begin (request-write! (request-path model) "close")
                    (request! model send! "end-break"))
             (request! model send! "start-break")))
        ('tasks
         (request-write! (request-path model) "open")
         (set-closed! model #t)
         #t)
        ('toggle
         (focus-save! (focus-path model) (focus-toggle (current-focus model now) now))
         #t)
        ('reset
         (and (focus-field (current-focus model now) "active")
              (begin (focus-save! (focus-path model) focus-idle) #t)))))))

(define (timer-activate! model key send!)
  (panel-view-event! (drawing model) key (perform model send!)))

;;; Scene

(define (with-alpha color alpha)
  (vector (vector-ref color 0) (vector-ref color 1) (vector-ref color 2) alpha))

(define (dial size margin ink opacity value foreground track time caption gap)
  (column #:width size #:height size #:self "center" #:justify "center" #:align "center"
          #:gap gap #:shrink 0
    (embed (append (seal-nodes "timer-seal" 0 0 size (theme-color ink) opacity)
                   (progress-nodes "timer-progress" 0 0 size margin 3 value (theme-color foreground) track))
           #:at #(0 0) #:width size #:height size)
    (text time #:size 30 #:family "Iosevka")
    (text caption #:size 10 #:spacing 2 #:tone ink)))

(define (heading-line label)
  (text label #:size 'smaller #:spacing 2 #:tone 'primary))

(define (task-view model now)
  (let* ((snapshot (state model))
         (pomodoro (task-field snapshot "pomodoro"))
         (enabled? (eq? #t (task-field pomodoro "enabled")))
         (break? (snapshot-on-break? snapshot)))
    (column #:width 412 #:pad 26 #:gap 12
      (heading-line "FOCUS & REST")
      (dial 170 14 'primary 0.5 (ring-value snapshot now) (if break? 'accent 'primary)
            (with-alpha (theme-color 'primary) 0.12)
            (if enabled? (countdown-text (live-remaining snapshot now)) "OFF")
            (cond (break? "REST") (enabled? "FOCUS") (else "REMINDERS")) 6)
      (text (or (task-field pomodoro "task") "No active task") #:overflow "wrap")
      (row #:gap 8
        (pill (if break? "End break" "Take a break") (and (not (pending model)) 'break)
              #:tone 'primary)
        (pill "Open tasks" 'tasks))
      (and (action-error model)
           (text (action-error model) #:tone 'danger #:overflow "wrap")))))

(define (focus-view model now)
  (let* ((f (current-focus model now))
         (active? (focus-field f "active"))
         (running? (focus-field f "running")))
    (column #:width 392 #:pad 26 #:gap 14
      (heading-line "FOCUS TIMER")
      (dial 150 12 'primary 0.45 (if active? (- 1 (focus-progress f now)) 1)
            (if (focus-field f "on-break") 'accent 'primary)
            (theme-color 'surface-raised)
            (focus-text (focus-remaining f now))
            (cond ((not active?) "READY") ((not running?) "PAUSED")
                  ((focus-field f "on-break") "BREAK") (else "FOCUS"))
            4)
      (row #:gap 10 #:justify "center"
        (pill (cond (running? "Pause") (active? "Resume") (else "Start focus")) 'toggle #:tone 'primary)
        (pill "Reset" (and active? 'reset)))
      (text (format #f "~a focus sessions completed" (focus-field f "sessions"))
            #:size 'smaller #:tone 'text-muted #:self "center")
      (text "25 minutes of focus, then a 5-minute break. Repeats until paused or reset."
            #:size 'smaller #:tone 'text-muted #:overflow "wrap")
      (text "Task clocking and its break reminders are separate."
            #:size 'small #:tone 'text-muted #:overflow "wrap"))))

(define (shown-value model now)
  (if (eq? (mode model) 'focus)
      (focus-status (current-focus model now) now)
      (live-remaining (state model) now)))

(define (timer-nodes model)
  (let ((now (panel-wall-ms)))
    (set-shown! model (shown-value model now))
    (panel-view-nodes! (drawing model) "timer-panel"
      (if (eq? (mode model) 'focus) (focus-view model now) (task-view model now))
      #:focus? #f)))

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
