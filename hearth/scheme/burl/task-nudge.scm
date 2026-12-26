(define-module (burl task-nudge)
  #:use-module (json)
  #:use-module (ice-9 format)
  #:use-module (ice-9 match)
  #:use-module (ice-9 textual-ports)
  #:use-module (srfi srfi-1)
  #:use-module (srfi srfi-9)
  #:use-module (srfi srfi-13)
  #:export (task-field snapshot-on-break? snapshot-clocked-in? snapshot-reminders?
            available-tasks matching-tasks live-remaining countdown-text ring-value
            parse-nudge-config make-nudge nudge-should-show? nudge-snapshot nudge-tick
            nudge-dismiss nudge-stop-reminders nudge-open nudge-clock-in-succeeded
            nudge-apply-signals nudge-manual? nudge-reconfigure reread-nudge-config
            exit-action escape-exit? view-plan
            focus-idle focus-field focus-start focus-pause focus-toggle focus-step focus-shift
            focus-remaining focus-progress focus-text focus-status focus-file focus-load
            focus-save!
            request-file request-write! request-take!
            seal-nodes progress-nodes
            run-task-nudge task-nudge-main))

;; The clock-in nudge and the focus timer: their timing rules as pure functions,
;; the dial both panels draw, and the resident process that raises the picker.

(define (task-field object key)
  (and (list? object)
       (let ((entry (assoc key object)))
         (and entry (not (eq? (cdr entry) 'null)) (cdr entry)))))

;;; Task snapshot

(define (pomodoro state) (task-field state "pomodoro"))
(define (snapshot-on-break? state) (eq? #t (task-field (pomodoro state) "on-break")))
(define (snapshot-clocked-in? state) (eq? #t (task-field (pomodoro state) "clocked-in")))
;; Reminders default on, so an absent snapshot still nags.
(define (snapshot-reminders? state)
  (not (eq? #f (let ((prefs (task-field state "prefs")))
                 (if (assoc "clock-in-reminders" (or prefs '()))
                     (task-field prefs "clock-in-reminders")
                     #t)))))

(define closed-states '("DONE" "HOLD" "DELEGATED" "CANCELLED"))

(define (available-tasks state)
  (let ((tasks (task-field state "tasks")))
    (if (vector? tasks)
        (remove (lambda (task) (member (task-field task "state") closed-states))
                (vector->list tasks))
        '())))

(define (matching-tasks tasks query)
  (let ((words (string-tokenize (string-downcase query))))
    (filter (lambda (task)
              (let ((text (string-downcase
                           (string-join
                            (append (list (or (task-field task "title") "")
                                          (or (task-field task "project") ""))
                                    (let ((tags (task-field task "tags")))
                                      (if (vector? tags) (vector->list tags) '())))
                            " "))))
                (every (lambda (word) (string-contains text word)) words)))
            tasks)))

;; Emacs pushes only on transitions, so the countdown runs from the snapshot.
(define (live-remaining state now-ms)
  (let ((base (or (task-field (pomodoro state) "remaining-seconds") 0))
        (generated (task-field state "generated_at")))
    (if (and generated (> generated 0)
             (eq? #t (task-field (pomodoro state) "enabled"))
             (or (snapshot-clocked-in? state) (snapshot-on-break? state)))
        (max 0 (inexact->exact (floor (- base (max 0 (- (/ now-ms 1000.0) generated))))))
        base)))

(define (countdown-text seconds)
  (format #f "~2,'0d:~2,'0d" (quotient seconds 60) (remainder seconds 60)))

;; The fraction of the period still to run; a full ring when there is no timer.
(define (ring-value state now-ms)
  (let ((total (or (task-field (pomodoro state) "total-seconds") 0))
        (percent (or (task-field (pomodoro state) "percent") 0)))
    (cond ((not (eq? #t (task-field (pomodoro state) "enabled"))) 1)
          ((positive? total) (min 1 (/ (live-remaining state now-ms) total)))
          (else (- 1 (/ percent 100))))))

;;; Nudge timing

;; (ENABLED? . DEFER-MINUTES) from the text of shell.json.
(define (parse-nudge-config text)
  (let* ((document (and text (false-if-exception (json-string->scm text))))
         (section (task-field document "tasknudge"))
         (enabled (task-field section "enabled"))
         (minutes (task-field section "deferMinutes")))
    (cons (if (assoc "enabled" (or section '())) (eq? enabled #t) #t)
          (if (exact-integer? minutes) (max 0 minutes) 30))))

(define-record-type <nudge>
  (%make-nudge config snapshot deferred? defer-at manual? break-dismissed?)
  nudge?
  (config nudge-config)
  (snapshot nudge-state)
  (deferred? nudge-deferred?)
  (defer-at nudge-defer-at)
  (manual? nudge-manual?)
  (break-dismissed? nudge-break-dismissed?))

(define* (nudge-with n #:key (snapshot (nudge-state n)) (deferred? (nudge-deferred? n))
                     (defer-at (nudge-defer-at n)) (manual? (nudge-manual? n))
                     (break-dismissed? (nudge-break-dismissed? n)))
  (%make-nudge (nudge-config n) snapshot deferred? defer-at manual? break-dismissed?))

(define (defer-deadline config now)
  (and (positive? (cdr config)) (+ now (* (cdr config) 60000))))

;; TEXT is shell.json, or #f without one. A half-written file keeps CURRENT.
(define (reread-nudge-config current text)
  (if (and text (not (false-if-exception (json-string->scm text))))
      current
      (parse-nudge-config text)))

;; A new delay restarts a running deferral, as a changed timer interval does.
(define (nudge-reconfigure n config now)
  (if (equal? config (nudge-config n))
      n
      (%make-nudge config (nudge-state n) (nudge-deferred? n)
                   (if (and (nudge-deferred? n) (not (eqv? (cdr config) (cdr (nudge-config n)))))
                       (defer-deadline config now)
                       (nudge-defer-at n))
                   (nudge-manual? n) (nudge-break-dismissed? n))))

;; A session starts deferred, so the first nag waits too.
(define (make-nudge config now)
  (%make-nudge config #f #t (defer-deadline config now) #f #f))

(define (deferred n now)
  (if (nudge-deferred? n)
      n
      (nudge-with n #:deferred? #t #:defer-at (defer-deadline (nudge-config n) now))))

(define (undeferred n) (nudge-with n #:deferred? #f #:defer-at #f))

(define (nudge-should-show? n)
  (let* ((state (nudge-state n))
         (on-break? (snapshot-on-break? state)))
    (and (car (nudge-config n))
         (or (and on-break? (not (nudge-break-dismissed? n)))
             (nudge-manual? n)
             (and (not (snapshot-clocked-in? state)) (not on-break?) (snapshot-reminders? state)
                  (not (nudge-deferred? n))))
         #t)))

(define (nudge-snapshot n state)
  (let* ((next (nudge-with n #:snapshot state))
         (next (if (snapshot-on-break? state) next (nudge-with next #:break-dismissed? #f))))
    (if (or (snapshot-clocked-in? state) (snapshot-on-break? state)) (undeferred next) next)))

(define (nudge-tick n now)
  (if (and (nudge-deferred? n) (nudge-defer-at n) (>= now (nudge-defer-at n)))
      (undeferred n)
      n))

(define (nudge-dismiss n now)
  (deferred (nudge-with n #:break-dismissed? (snapshot-on-break? (nudge-state n)) #:manual? #f) now))

(define (nudge-stop-reminders n now)
  (deferred (nudge-with n #:manual? #f) now))

(define (nudge-open n) (undeferred (nudge-with n #:manual? #t)))

(define (nudge-clock-in-succeeded n) (undeferred (nudge-with n #:manual? #f)))

(define (nudge-apply-signals n signals now)
  (fold (lambda (signal n)
          (case signal
            ((dismiss break-dismissed) (nudge-dismiss n now))
            ((stop-reminders) (nudge-stop-reminders n now))
            ((clock-in-succeeded) (nudge-clock-in-succeeded n))
            (else n)))
        n signals))

;;; Standalone focus timer

(define work-seconds (* 25 60))
(define break-seconds (* 5 60))

(define (focus-record active running on-break sessions remaining deadline)
  `(("active" . ,active) ("running" . ,running) ("on-break" . ,on-break)
    ("sessions" . ,sessions) ("remaining" . ,remaining) ("deadline" . ,deadline)))

(define focus-idle (focus-record #f #f #f 0 work-seconds 0))

(define (focus-field f key) (assoc-ref f key))

(define (focus-remaining f now)
  (if (focus-field f "running")
      (max 0 (quotient (+ 999 (max 0 (- (focus-field f "deadline") now))) 1000))
      (focus-field f "remaining")))

(define (focus-start f now)
  (let* ((active? (focus-field f "active"))
         (remaining (if active? (focus-field f "remaining") work-seconds)))
    (if (focus-field f "running")
        f
        (focus-record #t #t (and active? (focus-field f "on-break")) (focus-field f "sessions")
                      remaining (+ now (* 1000 remaining))))))

(define (focus-pause f now)
  (if (focus-field f "running")
      (focus-record #t #f (focus-field f "on-break") (focus-field f "sessions")
                    (focus-remaining f now) 0)
      f))

(define (focus-toggle f now)
  (if (focus-field f "running") (focus-pause f now) (focus-start f now)))

;; Returns (NEXT . EVENTS), crossing every phase boundary before NOW.
(define (focus-step f now)
  (let loop ((f f) (events '()) (turns 0))
    (if (and (focus-field f "running") (>= now (focus-field f "deadline")) (< turns 64))
        (let* ((was-break? (focus-field f "on-break"))
               (length (if was-break? work-seconds break-seconds)))
          (loop (focus-record #t #t (not was-break?)
                              (+ (focus-field f "sessions") (if was-break? 0 1))
                              length (+ (focus-field f "deadline") (* 1000 length)))
                (cons (if was-break? 'break-over 'focus-complete) events)
                (+ turns 1)))
        (cons f (reverse events)))))

;; Time spent suspended does not count against the running phase.
(define (focus-shift f gap-ms)
  (if (focus-field f "running")
      (focus-record #t #t (focus-field f "on-break") (focus-field f "sessions")
                    (focus-field f "remaining") (+ (focus-field f "deadline") gap-ms))
      f))

(define (focus-progress f now)
  (if (focus-field f "active")
      (- 1 (/ (focus-remaining f now) (if (focus-field f "on-break") break-seconds work-seconds)))
      0))

(define (focus-text seconds)
  (format #f "~a:~2,'0d" (quotient seconds 60) (remainder seconds 60)))

(define (focus-status f now)
  (if (focus-field f "active")
      (format #f "~a ~a~a" (if (focus-field f "on-break") "break" "focus")
              (if (focus-field f "running") "" "paused ")
              (focus-text (focus-remaining f now)))
      "idle"))

;;; Files under the runtime directory

(define (runtime-path name)
  (let ((runtime (getenv "XDG_RUNTIME_DIR")))
    (and runtime (string-prefix? "/" runtime) (string-append runtime "/" name))))

(define (focus-file) (runtime-path "burl-focus-timer.json"))
(define (request-file) (runtime-path "burl-task-nudge.request"))

(define (read-small path)
  (and path
       (false-if-exception
        (and (eq? 'regular (stat:type (stat path)))
             (< (stat:size (stat path)) 4096)
             (call-with-input-file path get-string-all)))))

(define (write-atomically! path text)
  (let ((temporary (format #f "~a.~a" path (getpid))))
    (call-with-output-file temporary (lambda (port) (display text port)))
    (rename-file temporary path)))

(define (focus-load path)
  (let ((f (false-if-exception (json-string->scm (or (read-small path) "")))))
    (if (and (list? f)
             (every (lambda (key) (boolean? (assoc-ref f key))) '("active" "running" "on-break"))
             (every (lambda (key) (let ((v (assoc-ref f key))) (and (exact-integer? v) (>= v 0))))
                    '("sessions" "remaining" "deadline")))
        (focus-record (assoc-ref f "active") (assoc-ref f "running") (assoc-ref f "on-break")
                      (assoc-ref f "sessions") (assoc-ref f "remaining") (assoc-ref f "deadline"))
        focus-idle)))

(define (focus-save! path f)
  (when path (write-atomically! path (scm->json-string f))))

(define (request-write! path command)
  (when (and path (member command '("open" "close" "toggle")))
    (false-if-exception (write-atomically! path command))))

;; A request left while no resident ran must not raise the picker much later.
(define request-lifetime-s 10)

(define (request-take! path)
  (let ((text (read-small path)))
    (and text
         (let ((fresh? (false-if-exception
                        (<= (- (current-time) (stat:mtime (stat path))) request-lifetime-s))))
           (false-if-exception (delete-file path))
           (and fresh?
                (member (string-trim-both text) '("open" "close" "toggle"))
                (string->symbol (string-trim-both text)))))))

;;; Dial: the celestial seal and its progress ring

(define pi (acos -1))

(define (with-alpha color alpha)
  (vector (vector-ref color 0) (vector-ref color 1) (vector-ref color 2) alpha))

(define (arc-commands cx cy radius start sweep)
  (let* ((pieces (max 1 (inexact->exact (ceiling (/ sweep (/ pi 2) 1.0001)))))
         (step (/ sweep pieces))
         (k (* 4/3 (tan (/ step 4))))
         (x (lambda (a) (+ cx (* radius (cos a)))))
         (y (lambda (a) (+ cy (* radius (sin a))))))
    (cons (vector "M" (x start) (y start))
          (map (lambda (i)
                 (let* ((a (+ start (* i step))) (b (+ a step)))
                   (vector "C"
                           (- (x a) (* k radius (sin a))) (+ (y a) (* k radius (cos a)))
                           (+ (x b) (* k radius (sin b))) (- (y b) (* k radius (cos b)))
                           (x b) (y b))))
               (iota pieces)))))

(define (path-node key x y size color commands width)
  `((key . ,key) (kind . "path") (bounds . ,(vector x y size size)) (color . ,color)
    (path . ((commands . ,(list->vector commands)) (fill . #f) (stroke . ((width . ,width)))))))

;; Three rings, twelve hour ticks and a diamond, inked at OPACITY.
(define (seal-nodes key x y size color opacity)
  (let* ((mid (/ size 2.0))
         (ring (lambda (suffix scale)
                 (path-node (string-append key suffix) x y size (with-alpha color (* 0.55 opacity))
                            (arc-commands mid mid (* size scale 1/2) 0 (* 2 pi)) 1)))
         (ticks (append-map
                 (lambda (i)
                   (let* ((a (* i (/ pi 6))) (rotation (* i (/ pi 6)))
                          (half (if (zero? (remainder i 3)) 3.5 1.5))
                          (cx (+ mid (* size 0.465 (cos a)))) (cy (+ mid (* size 0.465 (sin a)))))
                     (list (vector "M" (- cx (* half (cos rotation))) (- cy (* half (sin rotation))))
                           (vector "L" (+ cx (* half (cos rotation))) (+ cy (* half (sin rotation)))))))
                 (iota 12)))
         (d (* size 0.48 0.7071)))
    (list (ring "-ring-a" 0.98) (ring "-ring-b" 0.88) (ring "-ring-c" 0.65)
          (path-node (string-append key "-ticks") x y size (with-alpha color opacity) ticks 1)
          (path-node (string-append key "-diamond") x y size (with-alpha color (* 0.5 opacity))
                     (list (vector "M" mid (- mid d)) (vector "L" (+ mid d) mid)
                           (vector "L" mid (+ mid d)) (vector "L" (- mid d) mid) #("Z"))
                     1))))

;; VALUE of the ring in the foreground, the rest as track, a small gap between.
(define (progress-nodes key x y size margin stroke value foreground background)
  (let* ((value (max (/ 1 360) (min 1 (exact->inexact value))))
         (inner (- size (* 2 margin)))
         (radius (/ (- inner stroke) 2.0))
         (mid (/ size 2.0))
         (top (- (/ pi 2)))
         (sweep (* 2 pi value))
         (gap (/ (+ 8 stroke) radius))
         (rest (- (* 2 pi) sweep (* 2 gap))))
    (append
     (if (> rest 0.01)
         (list (path-node (string-append key "-track") x y size background
                          (arc-commands mid mid radius (+ top sweep gap) rest) stroke))
         '())
     (list (path-node (string-append key "-value") x y size foreground
                      (arc-commands mid mid radius top sweep) stroke)))))

;;; Resident process

;; A record accessor is a macro, so its binding must be evaluated, not read.
(define (lazy module name) (eval name (resolve-interface module)))

(define (monotonic-ms) (quotient (* 1000 (get-internal-real-time)) internal-time-units-per-second))
(define (epoch-ms) (let ((t (gettimeofday))) (+ (* 1000 (car t)) (quotient (cdr t) 1000))))

(define suspend-gap-ms 5000)
(define relaunch-ms 5000)
;; How often shell.json and the monitor list are read again.
(define follow-ms 1000)

;; The renderer's --stage-escape-status. A closed output or a termination also
;; ends it cleanly, so only this status means Escape.
(define escape-status 10)

(define (exit-action status)
  (cond ((eqv? status escape-status) 'escape)
        ((eqv? status 0) 'closed)
        (else 'failed)))

;; EXITS is an alist of (MONITOR . STATUS) for the renderers that ended.
(define (escape-exit? stop? exits)
  (and (not stop?)
       (any (lambda (exit) (eq? 'escape (exit-action (cdr exit)))) exits)))

;; What one turn of the resident loop does to its renderers. VIEWS names the
;; monitor of each (#f leaves the choice to the compositor) and MONITORS those
;; the compositor reports, () when it cannot say.
(define (view-plan stop? show? views exits monitors now retry-at)
  (let* ((ended (map car exits))
         (live (remove (lambda (view) (member view ended)) views))
         (plan (lambda (close open retry-at)
                 `((close . ,close) (open . ,open) (retry-at . ,retry-at)))))
    (if (or stop? (escape-exit? stop? exits))
        (plan live '() retry-at)
        (let ((retry-at (if (null? exits) retry-at (+ now relaunch-ms))))
          (if (not show?)
              (plan live '() retry-at)
              (let ((wanted (cond ((pair? monitors) monitors)
                                  ((pair? live) live)
                                  (else '(#f)))))
                (plan (lset-difference equal? live wanted)
                      (if (>= now retry-at) (lset-difference equal? wanted live) '())
                      retry-at)))))))

(define-record-type <view>
  (make-view monitor pid socket connection size)
  view?
  (monitor view-monitor)
  (pid view-pid)
  (socket view-socket)
  (connection view-connection set-view-connection!)
  (size view-size set-view-size!))

(define (notify! title body icon)
  (false-if-exception
   (spawn "notify-send" (list "notify-send" "-a" "Burl" "-i" icon title body)
          #:search-path? #t)))

(define (spawn-view bin config directory monitor index)
  (let* ((socket (format #f "~a/ui-~a.sock" directory index))
         (control (format #f "~a/control-~a.sock" directory index)))
    (false-if-exception (delete-file socket))
    (false-if-exception (delete-file control))
    (make-view monitor
               (spawn (string-append bin "/hearth")
                      `("hearth" "--stage" "--stage-visible" "--stage-exit-on-hide"
                        ,@(if monitor (list "--monitor" monitor) '())
                        "--stage-escape-status"
                        "--channel" "task-nudge" "--ui-socket" ,socket
                        "--stage-control" ,control "--config" ,config))
               socket #f #f)))

;; For a renderer already reaped, whose pid may belong to someone else.
(define (forget-view! view)
  (when (view-connection view)
    (false-if-exception ((lazy '(hearth ui) 'ui-close!) (view-connection view))))
  (false-if-exception (delete-file (view-socket view))))

(define (kill-view! view)
  (forget-view! view)
  (false-if-exception (kill (view-pid view) SIGTERM))
  (let wait ((tries 50))
    (let ((done (false-if-exception (car (waitpid (view-pid view) WNOHANG)))))
      (cond ((eqv? done 0)
             (if (zero? tries)
                 (begin (false-if-exception (kill (view-pid view) SIGKILL))
                        (false-if-exception (waitpid (view-pid view))))
                 (begin (usleep 10000) (wait (- tries 1)))))))))

;; Exit status of an ended renderer, or #f while it runs.
(define (view-status view)
  (let ((result (false-if-exception (waitpid (view-pid view) WNOHANG))))
    (and result (positive? (car result)) (or (status:exit-val (cdr result)) 'killed))))

(define (private-directory!)
  (let ((path (or (runtime-path "burl-task-nudge") (error "XDG_RUNTIME_DIR is not set"))))
    (unless (file-exists? path) (mkdir path #o700))
    (chmod path #o700)
    path))

(define (run-task-nudge bin config)
  (let* ((directory (private-directory!))
         (lock (open-file (string-append directory "/lock") "a")))
    (catch 'system-error
      (lambda () (flock lock (logior LOCK_EX LOCK_NB)))
      (lambda _ (error "The task nudge is already running")))
    (setenv "HEARTH_BIN" bin)
    ((lazy '(hearth config) 'config-load!) config)
    (let* ((start-worker (lazy '(hearth panel-host) 'start-worker))
           (read-worker! (lazy '(hearth panel-host) 'read-worker!))
           (worker-send! (lazy '(hearth panel-host) 'worker-send!))
           (close-worker! (lazy '(hearth panel-host) 'close-worker!))
           (hypr-monitors (lazy '(burl hypr-ipc) 'hypr-monitors))
           (make-ui-client (lazy '(hearth ui) 'make-ui-client))
           (ui-connect! (lazy '(hearth ui) 'ui-connect!))
           (ui-receive (lazy '(hearth ui) 'ui-receive))
           (ui-sync! (lazy '(hearth ui) 'ui-sync!))
           (ui-epoch (lazy '(hearth ui) 'ui-epoch))
           (ui-seq (lazy '(hearth ui) 'ui-seq))
           (ui-applied-seq (lazy '(hearth ui) 'ui-applied-seq))
           (ui-field (lazy '(hearth ui) 'ui-field))
           (model ((lazy '(burl panels clockin) 'make-panel) "clockin"))
           (hook (lambda (name) (lazy '(burl panels clockin) name)))
           (nodes (hook 'panel-nodes))
           (worker-spec ((lazy '(burl tasks-worker) 'tasks-worker-spec) "tasks"))
           (settings (string-append (or (getenv "XDG_CONFIG_HOME")
                                        (string-append (getenv "HOME") "/.config"))
                                    "/burl/shell.json"))
           (read-settings (lambda ()
                            (false-if-exception (call-with-input-file settings get-string-all))))
           (nudge-settings (parse-nudge-config (read-settings)))
           (nudge (make-nudge nudge-settings (monotonic-ms)))
           (worker #f) (worker-retry 0) (views '()) (view-retry 0) (view-serial 0) (up? #f)
           (monitors '()) (followed 0) (dirty? #f)
           (seen-state #f) (focus-checked 0) (focus-wall (epoch-ms)) (stop? #f))
      (define (send! name request)
        (unless worker (error "Task worker is unavailable"))
        (worker-send! worker request))
      (define (guarded label thunk)
        (catch #t thunk
          (lambda (key . args)
            (when (memq key '(quit interrupt)) (apply throw key args))
            (format (current-error-port) "task-nudge ~a failed: ~a ~s\n" label key args)
            #f)))
      (define (close-views!)
        (for-each kill-view! views)
        (set! views '()))
      ;; The picker starts over only when the card was not already up, so a
      ;; renderer replaced under it keeps what was typed.
      (define (raise-card!)
        (unless up?
          (set! up? #t)
          ((hook 'clockin-reset!) model)
          ((hook 'clockin-set-defer!) model (cdr nudge-settings))
          (guarded "refresh" (lambda () ((hook 'panel-start!) model send!)))))
      (define (open-view! monitor)
        (guarded "open"
                 (lambda ()
                   (set! view-serial (+ view-serial 1))
                   (let ((view (spawn-view bin config directory monitor view-serial)))
                     (set! views (cons view views))
                     (set! dirty? #t)))))
      (define (follow! now)
        (set! followed now)
        (let ((next (reread-nudge-config nudge-settings (read-settings))))
          (unless (equal? next nudge-settings)
            (set! nudge-settings next)
            (set! nudge (nudge-reconfigure nudge next now))
            ((hook 'clockin-set-defer!) model (cdr next))
            (set! dirty? #t)))
        (when up?
          (set! monitors (current-monitors))))
      (define (current-monitors)
        (filter-map (lambda (m) (assoc-ref m "name")) (or (hypr-monitors) '())))
      (define (apply-plan! plan exits)
        (for-each (lambda (view)
                    (cond ((assoc (view-monitor view) exits) (forget-view! view))
                          ((member (view-monitor view) (assq-ref plan 'close)) (kill-view! view))))
                  views)
        (set! views (remove (lambda (view)
                              (or (assoc (view-monitor view) exits)
                                  (member (view-monitor view) (assq-ref plan 'close))))
                            views))
        (set! view-retry (assq-ref plan 'retry-at))
        (for-each open-view! (assq-ref plan 'open)))
      (define (pump-worker!)
        (when (and (not worker) (>= (monotonic-ms) worker-retry))
          (set! worker-retry (+ (monotonic-ms) relaunch-ms))
          (set! worker (guarded "worker start" (lambda () (start-worker worker-spec)))))
        (when worker
          (guarded "worker"
                   (lambda ()
                     (catch #t
                       (lambda ()
                         (for-each (lambda (message)
                                     (when ((hook 'panel-message!) model "tasks" message send!)
                                       (set! dirty? #t)))
                                   (read-worker! worker)))
                       (lambda _
                         (close-worker! worker)
                         (set! worker #f)
                         ((hook 'panel-message!) model "tasks" '(("type" . "unavailable")) send!)
                         (set! dirty? #t)))))))
      (define (handle-input! view message)
        (let ((connection (view-connection view)) (event (ui-field message "event")))
          (cond
           ((equal? (ui-field message "type") "viewport")
            (let ((w (ui-field message "width")) (h (ui-field message "height")))
              (when (and (number? w) (number? h) (> w 0) (> h 0))
                (set-view-size! view (cons w h))
                (set! dirty? #t))))
           ((and (equal? (ui-field message "type") "input")
                 (equal? (ui-field message "epoch") (ui-epoch connection))
                 (let ((seq (ui-field message "seq")))
                   (and (exact-integer? seq) (<= seq (ui-seq connection))
                        (or (member event '("text" "keypress"))
                            (= seq (ui-applied-seq connection))))))
            (when (guarded "input"
                           (lambda ()
                             (if (or (equal? event "activate")
                                     ((lazy '(hearth controls) 'control-key-activate?) message))
                                 ((hook 'clockin-activate!) model (ui-field message "key") send!)
                                 ((hook 'clockin-input!) model message send!))))
              (set! dirty? #t))))))
      (define (pump-view! view)
        (guarded "view"
                 (lambda ()
                   (catch #t
                     (lambda ()
                       (unless (view-connection view)
                         (let ((connection (make-ui-client (view-socket view) "task-nudge"
                                                           (nodes model)
                                                           '((sensitive . #t) (surface . "task-nudge")))))
                           (ui-connect! connection)
                           (set-view-connection! view connection)))
                       (let drain ()
                         (let ((message (ui-receive (view-connection view) #:timeout 0)))
                           (when message
                             (handle-input! view message)
                             (drain)))))
                     ;; The renderer's socket appears after it starts.
                     (lambda _ (set-view-connection! view #f))))))
      (define (push!)
        (when (and dirty?
                   (every (lambda (view)
                            (let ((c (view-connection view)))
                              (or (not c) (= (ui-applied-seq c) (ui-seq c)))))
                          views))
          (set! dirty? #f)
          (for-each (lambda (view)
                      (when (view-connection view)
                        (guarded "sync" (lambda ()
                                          (let ((size (view-size view)))
                                            (when size
                                              ((hook 'panel-viewport!) model (car size) (cdr size))))
                                          (ui-sync! (view-connection view) (nodes model)
                                                    #:data '((sensitive . #t)
                                                             (surface . "task-nudge")))))))
                    views)))
      (define (step-focus!)
        (let ((wall (epoch-ms)) (path (focus-file)))
          (when (>= (- wall focus-checked) 500)
            (set! focus-checked wall)
            (let* ((gap (- wall focus-wall))
                   (stored (focus-load path))
                   (shifted (if (> gap suspend-gap-ms) (focus-shift stored gap) stored))
                   (stepped (focus-step shifted wall)))
              (set! focus-wall wall)
              (unless (equal? (car stepped) stored) (focus-save! path (car stepped)))
              (when (pair? (cdr stepped))
                (if (eq? (last (cdr stepped)) 'focus-complete)
                    (notify! "Focus complete" "Take a 5 minute break" "local_cafe")
                    (notify! "Break over" "Back to focus — a new seed is planted" "potted_plant")))))))
      (sigaction SIGPIPE SIG_IGN)
      (sigaction SIGTERM (lambda _ (set! stop? #t)))
      (sigaction SIGINT (lambda _ (set! stop? #t)))
      (dynamic-wind
        (lambda () #t)
        (lambda ()
          (let loop ()
            (pump-worker!)
            (let ((now (monotonic-ms))
                  (state ((hook 'clockin-snapshot) model)))
              (unless (equal? state seen-state)
                (set! seen-state state)
                (set! nudge (nudge-snapshot nudge state)))
              (when (>= (- now followed) follow-ms)
                (follow! now))
              (case (request-take! (request-file))
                ((open) (set! nudge (nudge-open nudge)))
                ((close) (set! nudge (nudge-dismiss nudge now)))
                ((toggle) (set! nudge (if (nudge-manual? nudge)
                                          (nudge-dismiss nudge now)
                                          (nudge-open nudge)))))
              (set! nudge (nudge-tick nudge now))
              (for-each pump-view! views)
              (let ((exits (filter-map (lambda (view)
                                         (let ((status (view-status view)))
                                           (and status (cons (view-monitor view) status))))
                                       views)))
                (when (escape-exit? stop? exits)
                  (guarded "escape" (lambda () ((hook 'clockin-escape!) model send!))))
                (set! nudge (nudge-apply-signals nudge ((hook 'clockin-take-signals!) model) now))
                (let ((show? (nudge-should-show? nudge)))
                  (if (and show? (not stop?))
                      (begin (unless up? (set! monitors (current-monitors)))
                             (raise-card!))
                      (set! up? #f))
                  (apply-plan! (view-plan stop? show? (map view-monitor views) exits monitors
                                          now view-retry)
                               exits)
                  (when (escape-exit? stop? exits) (set! up? #f))))
              (when (and (pair? views) ((hook 'panel-tick!) model now)) (set! dirty? #t))
              (when ((lazy '(hearth theme) 'theme-poll!) now) (set! dirty? #t))
              (push!)
              (step-focus!))
            (unless stop?
              (select '() '() '() 0 (if (null? views) 200000 20000))
              (loop))))
        (lambda ()
          (close-views!)
          (when worker (close-worker! worker)))))))

(define (usage)
  (format (current-error-port)
          "Usage: task-nudge.scm --bin DIR --config DIR | open|close|toggle | focus start|stop|toggle|reset|status\n")
  (exit 2))

(define (task-nudge-main args)
  (match args
    (("--bin" bin "--config" config) (run-task-nudge bin (canonicalize-path config)))
    (((and command (or "open" "close" "toggle"))) (request-write! (request-file) command))
    (("focus" command)
     (let* ((path (focus-file)) (now (epoch-ms)) (f (car (focus-step (focus-load path) now))))
       (match command
         ("start" (focus-save! path (focus-start f now)))
         ("toggle" (focus-save! path (focus-toggle f now)))
         ((or "stop" "reset") (focus-save! path focus-idle))
         ("status" (display (focus-status f now)) (newline))
         (_ (usage)))))
    (_ (usage))))

(when (string-suffix? "burl/task-nudge.scm" (car (command-line)))
  (task-nudge-main (cdr (command-line))))
