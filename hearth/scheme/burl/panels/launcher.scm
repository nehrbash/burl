;; The node graph launcher: one query over apps, notes, windows, the web and
;; commands, shown as a force graph under the night sky.
(define-module (burl panels launcher)
  #:declarative? #f
  #:use-module (burl panel-kit)
  #:use-module ((burl hypr-ipc) #:select (hypr-dispatch!))
  #:use-module ((hearth panel) #:select (panel-after-release!))
  #:use-module (burl icons)
  #:use-module (burl tokens)
  #:use-module (burl launcher model)
  #:use-module (burl launcher policy)
  #:use-module (burl launcher editing)
  #:use-module (burl launcher context)
  #:use-module (burl launcher preview-card)
  #:use-module (burl launcher quick-grid)
  #:use-module (burl launcher actions-sheet)
  #:use-module (burl launcher scene)
  #:use-module (burl launcher palette)
  #:use-module (burl launcher planets)
  #:use-module (burl launcher world)
  #:use-module (burl motion)
  #:autoload (burl launcher query) (parse-query query-mode query-text query-segments
                                    segment-kinds segment-category segment-term
                                    complete-query kind-keyword)
  #:autoload (burl launcher ranking) (prepare-target prepare-term score)
  #:autoload (burl launcher settings) (read-launcher-settings)
  #:autoload (burl launcher commands) (rank-commands command-effect scheme-commands)
  #:autoload (burl launcher describe) (node-preview node-actions)
  #:use-module ((text-layout) #:select (layout-async-set! layout-set! layout-native-provider
                                        layout-results! layout-carets))
  #:use-module (ice-9 match)
  #:use-module (srfi srfi-1)
  #:use-module (srfi srfi-13)
  #:use-module (text-editor)
  #:export (make-launcher-ui launcher-query launcher-selection launcher-history
            launcher-status launcher-nodes launcher-input! launcher-activate!
            launcher-message! launcher-start! launcher-tick! launcher-closing?
            launcher-closed? launcher-input-stale? default-dependencies)
  #:re-export (panel-nodes panel-data panel-message! panel-activate! panel-worker-specs
               panel-input! panel-start! panel-tick! panel-closed? panel-viewport!
               panel-input-stale? panel-capabilities!))

(define rescore-delay 80)
(define rebuild-delay 120)
(define ready-timeout 400)
(define context-delay 500)
(define close-ms 130)
(define activation-timeout 2000)
(define step-timeout 1000)
(define max-queued-steps 8)
;; How long the worker may take to finish an action after the panel closes.
(define worker-grace-ms 3000)
(define query-limit 1024)
(define select-margins #(120 90 220 220))

;; Kinds whose activation only launches or focuses, so the view need not wait.
(define immediate-kinds
  '("app" "steam" "file" "recent" "bookmark" "roam" "project" "mail" "event" "client"
    "workspace" "webBookmark" "webHistory" "webTab" "wallpaper" "clip" "emoji"))

(define (text-or value fallback) (if (string? value) value fallback))

;;; Dependencies on the source and command modules

(define (neutral-query text prefix)
  (let ((query (parse-query text #:prefix prefix)))
    `((mode . ,(query-mode query))
      (text . ,(query-text query))
      (segments . ,(map (lambda (segment)
                          `((kinds . ,(segment-kinds segment))
                            (category . ,(segment-category segment))
                            (term . ,(segment-term segment))))
                        (query-segments query)))
      ;; The command modules take their own query record.
      (source . ,query))))

(define (cached-scorer)
  (let* ((targets (make-hash-table))
         (terms (make-hash-table))
         (cached (lambda (table key make)
                   (or (hash-ref table key)
                       (let ((value (make)))
                         (hash-set! table key value)
                         value)))))
    (lambda (node term)
      (let* ((label (ref node "label"))
             (metadata (items (ref node "score_text"))))
        (score (cached targets (cons label metadata)
                       (lambda () (prepare-target label metadata)))
               (cached terms term (lambda () (prepare-term term))))))))

(define (default-dependencies)
  (let* ((settings (read-launcher-settings))
         (prefix (or (assq-ref settings 'action-prefix) ">")))
    `((prefix . ,prefix)
      (query . ,(lambda (text) (neutral-query text prefix)))
      (complete . ,(lambda (text) (complete-query text #:prefix prefix)))
      (keyword . ,(lambda (kind) (kind-keyword kind)))
      (score . ,(cached-scorer))
      (settings . ,settings)
      (rank . ,(lambda (settings query) (rank-commands settings query)))
      (effect . ,(lambda (row text) (command-effect row text #:prefix prefix)))
      (schemes . ,(lambda (catalog query) (scheme-commands catalog query)))
      (preview . ,(lambda (node) (node-preview node)))
      (actions . ,(lambda (node) (node-actions node))))))

;;; State

(define (get m key) (hashq-ref m key))
(define (put! m key value) (hashq-set! m key value))
(define (dependency m key) (assq-ref (get m 'deps) key))
(define (call m key . arguments) (apply (dependency m key) arguments))
(define (clock m) ((get m 'clock)))

(define (next! m)
  (put! m 'serial (+ 1 (get m 'serial)))
  (get m 'serial))

(define (request-id! m prefix)
  (string-append prefix (number->string (next! m))))

(define (launcher-query m) (editor-text (get m 'editor)))
(define (launcher-selection m) (nav-current (get m 'nav)))
(define (launcher-history m) (nav-history (get m 'nav)))
(define (launcher-status m) (get m 'status))
(define (launcher-closing? m) (and (get m 'closing-at) #t))

(define (parsed m) (call m 'query (launcher-query m)))
(define (query-kind m) (assq-ref (parsed m) 'mode))

;; Seconds in which the slowest planet goes once round.
(define orbit-seconds 5400)

(define* (make-launcher-ui name #:key deps (clock panel-monotonic-ms) path output
                           (phase (moon-phase (current-time)))
                           (orbit (exact->inexact
                                   (/ (modulo (current-time) orbit-seconds) orbit-seconds)))
                           (dice (random:uniform (random-state-from-platform))))
  (let ((m (make-hash-table)))
    (for-each (match-lambda ((key . value) (put! m key value)))
              `((deps . ,(or deps (default-dependencies)))
                (clock . ,clock) (path . ,path) (output . ,(or output "default"))
                (editor . ,(make-text-editor)) (kill . "") (serial . 0)
                (sources . ()) (images . ,(make-hash-table)) (model . #f) (wire . #f)
                (evaluated . #f) (scores . #()) (matches . ()) (places . ())
                (nav . ,(make-nav)) (view . #f) (heat . #f) (command . #f) (near . ())
                (step-at . #f) (steps . ()) (sheet-top . 0) (wheel . 0)
                (zoom . 1.0) (width . 1280) (height . 720) (shaders? . #f) (phase . ,phase)
                (ready? . #f) (held? . #f) (rebuild-at . #f) (rescore-at . #f) (save-at . #f)
                (closing-at . #f) (activation . #f) (status . #f)
                (files-terms . ()) (files-request . #f) (files-status . #f)
                (emoji-terms . ()) (clip-requested? . #f) (schemes-requested? . #f)
                (catalog . #f) (playlist . #f) (playlist-return . #f)
                (playlist-request . #f) (playlist-state . #f)
                (menu . #f) (row . 0) (page . 0) (confirmation . #f)
                (restore . #f) (provider . #f) (pointer . #f) (dragging? . #f)
                (flight . ,(at-rest -1)) (orbit . ,orbit) (dice . ,dice)
                (send . #f)))
    (let ((scope (assoc-ref '(("windows" . "clients ") ("clipboard" . "clip ")
                              ("emoji" . "emoji "))
                            name)))
      (if scope
          (editor-set-text! (get m 'editor) (string-append (prefix m) scope))
          (restore-context! m)))
    m))

(define (prefix m) (or (dependency m 'prefix) ">"))

(define (restore-context! m)
  (let* ((saved (context-read (get m 'path) (get m 'output)))
         (get* (lambda (key) (ref saved key))))
    (unless (null? saved)
      (editor-set-text! (get m 'editor) (get* "query"))
      (editor-place! (get m 'editor) (get* "cursor") #f)
      (put! m 'kill (text-or (get* "kill") ""))
      (put! m 'restore (get* "selection"))
      (when (get* "playlist")
        (put! m 'playlist (cons (get* "playlist") (text-or (get* "playlist_label") "")))
        (put! m 'playlist-return (cons (text-or (get* "return_query") "")
                                       (get* "return_selection")))))))

(define (save-context! m)
  (let ((playlist (get m 'playlist))
        (back (get m 'playlist-return)))
    (put! m 'save-at #f)
    (context-write!
     (get m 'path) (get m 'output)
     `(("query" . ,(launcher-query m))
       ("cursor" . ,(editor-cursor (get m 'editor)))
       ("selection" . ,(nav-current (get m 'nav)))
       ("playlist" . ,(and playlist (car playlist)))
       ("playlist_label" . ,(and playlist (cdr playlist)))
       ("return_query" . ,(and back (car back)))
       ("return_selection" . ,(and back (cdr back)))
       ("pivot" . #f)
       ("kill" . ,(get m 'kill))))))

(define (touch-context! m)
  (put! m 'save-at (+ (clock m) context-delay)))

;;; Requests

(define (send! m message)
  (let ((send (get m 'send)))
    (and send
         (catch #t
           (lambda () (send "launcher" message) #t)
           (lambda _ (backend-unavailable! m) #f)))))

(define (backend-unavailable! m)
  (put! m 'status "Launcher sources unavailable")
  (put! m 'ready? #t)
  (put! m 'activation #f)
  (put! m 'closing-at #f)
  (unless (get m 'model) (put! m 'rebuild-at (clock m))))

(define (segment-terms segments kind)
  (delete-duplicates
   (filter-map (lambda (segment)
                 (and (member kind (assq-ref segment 'kinds)) (assq-ref segment 'term)))
               segments)))

(define (scoped-kind? segments kind)
  (any (lambda (segment) (member kind (assq-ref segment 'kinds))) segments))

;; Asks for the sources that are only read on demand.
(define (sync-requests! m)
  (let* ((query (parsed m))
         (segments (assq-ref query 'segments)))
    (let ((terms (segment-terms segments "file")))
      (unless (equal? terms (get m 'files-terms))
        (put! m 'files-terms terms)
        (put! m 'files-status #f)
        (let ((id (request-id! m "f")))
          (put! m 'files-request id)
          (send! m `((type . "files") (request_id . ,id)
                     (queries . ,(list->vector terms)))))))
    (let ((terms (if (scoped-kind? segments "emoji") (segment-terms segments "emoji") '())))
      (unless (equal? terms (get m 'emoji-terms))
        (put! m 'emoji-terms terms)
        (when (pair? terms)
          (send! m `((type . "emoji") (request_id . ,(request-id! m "e"))
                     (queries . ,(list->vector terms)))))))
    (when (and (scoped-kind? segments "clip") (not (get m 'clip-requested?)))
      (put! m 'clip-requested? #t)
      (send! m '((type . "load") (source . "clip"))))
    (when (and (memq (assq-ref query 'mode) '(scheme variant))
               (not (get m 'schemes-requested?)))
      (put! m 'schemes-requested? #t)
      (send! m '((type . "schemes"))))))

;;; Graph evaluation

;; The part of the query the graph answers to.
(define (graph-term query)
  (if (memq (assq-ref query 'mode) '(graph web))
      (string-trim-both (assq-ref query 'text))
      ""))

(define (graph-segments query)
  (if (eq? (assq-ref query 'mode) 'graph) (assq-ref query 'segments) '()))

(define (filtering? m)
  (match (get m 'evaluated)
    ((term . segments) (or (pair? segments) (not (string-null? term))))
    (#f #f)))

(define (candidate? m id)
  (let* ((model (get m 'model))
         (i (and model (model-index model id))))
    (and i (or (not (filtering? m)) (> (vector-ref (get m 'scores) i) 0)))))

(define (first-match-id m)
  (match (get m 'matches)
    ((i . _) (model-id (get m 'model) i))
    (() #f)))

(define (score! m)
  (match (get m 'evaluated)
    ((term . segments)
     (let* ((model (get m 'model))
            (scores (score-nodes model segments term (dependency m 'score))))
       (put! m 'scores scores)
       (put! m 'matches (sort-matches scores))))))

(define (place! m)
  (let ((model (get m 'model)))
    (put! m 'places
          (if (filtering? m)
              (placements model (get m 'scores) (get m 'matches)
                          (model-index model (nav-pick (get m 'nav))))
              '()))))

(define (view! m . fields)
  (put! m 'view (append `((id . ,(next! m))) fields '((ms . 420) (easing . "out_cubic")))))

(define (fit! m)
  (view! m `(zoom . ,(fit-zoom (length (get m 'matches)) (get m 'width) (get m 'height)))
         '(x . 0) '(y . 0)))

(define (heat! m alpha)
  (put! m 'heat `((id . ,(next! m)) (alpha . ,alpha))))

(define (reset-nav! m)
  (drop-steps! m)
  (put! m 'nav (make-nav #:pick (and (filtering? m) (first-match-id m))))
  (put! m 'near '())
  (put! m 'page 0))

(define (scopes segments)
  (map (lambda (segment) (cons (assq-ref segment 'kinds) (assq-ref segment 'category)))
       segments))

;; Rescores if the query the graph answers to changed.
(define (rescore! m)
  (put! m 'rescore-at #f)
  (let* ((query (parsed m))
         (next (cons (graph-term query) (graph-segments query)))
         (previous (get m 'evaluated)))
    (unless (equal? next previous)
      (put! m 'evaluated next)
      (when (get m 'model)
        ;; Scopes change which nodes exist at all.
        (unless (and previous (equal? (scopes (cdr next)) (scopes (cdr previous))))
          (build! m))
        (score! m)
        (reset-nav! m)
        (place! m)
        (heat! m 0.65)
        (fit! m)))
    (sync-requests! m)))

(define (flush! m)
  (when (get m 'rescore-at) (rescore! m)))

(define (rule-segments m)
  (lambda (rule)
    (assq-ref (call m 'query (string-append (prefix m) rule " ")) 'segments)))

(define (build! m)
  (let ((segments (match (get m 'evaluated) ((_ . segments) segments) (#f '())))
        (playlist (get m 'playlist)))
    (put! m 'model
          (if playlist
              (build-model (filter (lambda (source) (equal? (car source) "playlist"))
                                   (get m 'sources))
                           #:filter-visible? #f)
              (build-model (remove (lambda (source) (equal? (car source) "playlist"))
                                   (get m 'sources))
                           #:segments segments
                           #:rules (items (assq-ref (dependency m 'settings)
                                                    'only-when-filtered))
                           #:rule-segments (rule-segments m))))
    (put! m 'wire #f)))

;; New source data. The selection survives; an unchanged shape keeps its places.
(define (rebuild! m)
  (put! m 'rebuild-at #f)
  (let* ((old (get m 'model))
         (nav (get m 'nav))
         (shape (and old (model-shape old))))
    (unless (get m 'evaluated)
      (let ((query (parsed m)))
        (put! m 'evaluated (cons (graph-term query) (graph-segments query)))))
    (build! m)
    (score! m)
    (let* ((selected (nav-selected nav))
           (kept? (and selected (candidate? m selected))))
      (if kept?
          (put! m 'nav (make-nav #:selected selected
                                 #:history (filter (lambda (id) (candidate? m id))
                                                   (nav-history nav))))
          (reset-nav! m))
      (unless (and kept? (equal? shape (model-shape (get m 'model))))
        (place! m)))
    (when (and (not old) (filtering? m)) (fit! m))
    (restore-selection! m)))

(define (restore-selection! m)
  (let ((id (get m 'restore)))
    (when (and id (candidate? m id))
      (put! m 'restore #f)
      (unless (equal? id (nav-current (get m 'nav)))
        (select! m id)))))

;;; Navigation

(define (pick-place model id)
  (let ((i (model-index model id)))
    (vector i 0 0 (* 16 max-radius) 280)))

(define (select! m id)
  (let* ((model (get m 'model))
         (nav (get m 'nav))
         (pick (nav-pick nav)))
    ;; The former pick keeps its place at the centre; only the preview moves.
    (when (and pick (filtering? m) (model-index model pick))
      (put! m 'places (append (get m 'places) (list (pick-place model pick)))))
    (unless (equal? id (nav-current nav))
      (put! m 'near '())
      (put! m 'page 0))
    (put! m 'nav (nav-select nav id))
    (view! m `(node . ,id) `(margins . ,select-margins))
    (touch-context! m)))

(define (back! m)
  (flush! m)
  (drop-steps! m)
  (let ((nav (and (get m 'model)
                  (nav-back (get m 'nav) (lambda (id) (candidate? m id))))))
    (when nav
      (put! m 'nav nav)
      (put! m 'near '())
      (put! m 'page 0)
      (view! m `(node . ,(nav-selected nav)) '(margins . null))
      (touch-context! m))))

;; The renderer steps from the selection it has, so one step waits for the previous reply.
(define (ask-step! m direction)
  (put! m 'step-at (clock m))
  (put! m 'command `((id . ,(next! m)) (op . "step") (direction . ,direction))))

(define (drop-steps! m)
  (put! m 'step-at #f)
  (put! m 'steps '()))

(define (step-answered! m)
  (let ((queued (get m 'steps)))
    (put! m 'step-at #f)
    (when (pair? queued)
      (put! m 'steps (cdr queued))
      (ask-step! m (car queued)))))

(define (step! m dx dy)
  (flush! m)
  (when (get m 'model)
    (let ((current (nav-current (get m 'nav))))
      (if (and (filtering? m) (not (candidate? m current)))
          (let ((id (first-match-id m)))
            (when id (select! m id)))
          (let ((at (get m 'step-at)))
            (cond ((or (not at) (>= (- (clock m) at) step-timeout))
                   (put! m 'steps '())
                   (ask-step! m (vector dx dy)))
                  ((< (length (get m 'steps)) max-queued-steps)
                   (put! m 'steps (append (get m 'steps) (list (vector dx dy)))))))))))

(define (cycle! m delta)
  (flush! m)
  (when (get m 'model)
    (match (cycle-target (get m 'model) (get m 'nav) (get m 'matches) (filtering? m) delta)
      (('select . id) (select! m id))
      (('back) (back! m))
      (#f #f))))

(define (current-node m)
  (let* ((model (get m 'model))
         (id (nav-current (get m 'nav)))
         (i (and model (model-index model id))))
    (and i (model-node model i))))

(define (top-node m)
  (or (current-node m)
      (and (get m 'model) (pair? (get m 'matches))
           (model-node (get m 'model) (car (get m 'matches))))))

;;; Text

(define (text-changed! m)
  (let ((entering? (and (memq (query-kind m) '(commands scheme variant))
                        (not (get m 'sheet?)))))
    (put! m 'sheet? (and (memq (query-kind m) '(commands scheme variant)) #t))
    (when entering?
      (heat! m 0.5)
      (view! m '(zoom . 1.0) `(x . ,(* -0.05 (min (get m 'width) (get m 'height))))
             '(y . 0))))
  (put! m 'rescore-at (+ (clock m) rescore-delay))
  (put! m 'menu #f)
  (top-row! m)
  (put! m 'status #f)
  (put! m 'restore #f)
  (touch-context! m))

(define (set-text! m text)
  (editor-set-text! (get m 'editor) text)
  (text-changed! m))

(define (type! m text)
  (when (editor-input! (get m 'editor) text query-limit)
    (text-changed! m)))

(define (edit-key! m message)
  (let* ((editor (get m 'editor))
         (before (launcher-query m)))
    (when (editor-key! editor message)
      (if (equal? before (launcher-query m))
          (touch-context! m)
          (text-changed! m)))))

;;; Closing and activation

(define (close! m)
  (unless (get m 'closing-at)
    (put! m 'closing-at (clock m))
    (save-context! m)))

(define (launcher-closed? m)
  (let ((at (get m 'closing-at))
        (pending (get m 'activation)))
    (and at
         (let ((elapsed (- (clock m) at)))
           (and (>= elapsed close-ms)
                (or (not pending) (>= elapsed activation-timeout)))))))

(define* (request! m message #:key (close? #f))
  (unless (get m 'activation)
    (let ((id (request-id! m "a")))
      (put! m 'activation id)
      (put! m 'status #f)
      (if (send! m (cons `(request_id . ,id) message))
          (when close? (close! m))
          (put! m 'activation #f)))))

(define (activate! m node action)
  (request! m `((type . "activate") (id . ,(ref node "id")) (action . ,action))
            #:close? (and (equal? action "primary")
                          (member (ref node "kind") immediate-kinds)
                          #t)))

(define (web-search! m)
  (let* ((text (string-trim-both (launcher-query m)))
         (text (string-trim-both
                (if (string-prefix? "?" text) (substring text 1) text))))
    (unless (string-null? text)
      (request! m `((type . "web_search") (text . ,text)) #:close? #t))))

(define (open-playlist! m node)
  (let ((id (ref node "id")))
    (unless (equal? id (and=> (get m 'playlist) car))
      (put! m 'playlist-return (cons (launcher-query m) (nav-current (get m 'nav))))
      (put! m 'playlist (cons id (ref node "label")))
      (put! m 'sources (assoc-remove! (get m 'sources) "playlist"))
      (put! m 'evaluated #f)
      (set-text! m "")
      (rebuild! m))
    (request-playlist! m)))

(define (request-playlist! m)
  (let ((id (request-id! m "p")))
    (put! m 'playlist-request id)
    (put! m 'playlist-state '("loading"))
    (send! m `((type . "playlist") (request_id . ,id) (id . ,(car (get m 'playlist)))))))

(define (leave-playlist! m)
  (match (or (get m 'playlist-return) '("" . #f))
    ((query . selection)
     (put! m 'playlist #f)
     (put! m 'playlist-return #f)
     (put! m 'playlist-request #f)
     (set-text! m query)
     (put! m 'evaluated #f)
     (put! m 'nav (make-nav))
     (rebuild! m)
     (put! m 'rescore-at #f)
     (fit! m)
     (when (and selection (candidate? m selection))
       (select! m selection)))))

;;; The actions sheet

(define (sheet-rows m)
  (or (get m 'menu)
      (let* ((query (parsed m))
             (source (assq-ref query 'source))
             (row (lambda (command)
                    `((name . ,(assq-ref command 'name))
                      (desc . ,(assq-ref command 'description))
                      (icon . ,(assq-ref command 'icon))
                      (command . ,command)))))
        (case (assq-ref query 'mode)
          ((commands) (map row (call m 'rank (dependency m 'settings) source)))
          ((scheme variant)
           (if (get m 'catalog)
               (map row (call m 'schemes (get m 'catalog) source))
               '()))
          (else '())))))

(define (sheet-open? m)
  (or (and (get m 'menu) #t)
      (and (memq (query-kind m) '(commands scheme variant)) #t)))

(define (top-row! m)
  (put! m 'row 0)
  (put! m 'sheet-top 0)
  (put! m 'wheel 0))

(define (highlight-row! m delta)
  (let* ((count (length (sheet-rows m)))
         (row (move-row (get m 'row) delta count)))
    (put! m 'row row)
    (put! m 'sheet-top (sheet-reveal (get m 'sheet-top) row count))))

;; ROWS may be fractional on high resolution wheels and touchpads.
(define (scroll-sheet! m rows)
  (let* ((total (+ (get m 'wheel) rows))
         (whole (truncate total)))
    (put! m 'wheel (- total whole))
    (put! m 'sheet-top (sheet-scroll (get m 'sheet-top) (inexact->exact whole)
                                     (length (sheet-rows m))))))

(define (open-menu! m)
  (flush! m)
  (let* ((node (top-node m))
         (actions (if node (call m 'actions node) '())))
    (when (pair? actions)
      (top-row! m)
      (put! m 'menu (map (lambda (action)
                           `((name . ,(assq-ref action 'label))
                             (desc . ,(or (assq-ref action 'desc) ""))
                             (icon . ,(assq-ref action 'icon))
                             (action . ,(assq-ref action 'id))
                             (node . ,node)))
                         actions))
      (heat! m 0.5))))

(define (run-row! m index)
  (let ((rows (sheet-rows m)))
    (when (< -1 index (length rows))
      (let ((row (list-ref rows index)))
        (cond
          ((assq-ref row 'action)
           => (lambda (action)
                (put! m 'menu #f)
                (activate! m (assq-ref row 'node) action)))
          (else
           (match (call m 'effect (assq-ref row 'command)
                        (if (eq? (query-kind m) 'commands) (assq-ref (parsed m) 'text) ""))
             (('set-text text) (set-text! m text))
             (('request request) (request! m request #:close? #t))
             (('error message) (put! m 'status message)))))))))

;;; Enter

(define (scope-pick! m node)
  (let ((keyword (call m 'keyword (ref node "kind"))))
    (when keyword
      (let ((text (launcher-query m))
            (marker (string-append (prefix m) keyword " ")))
        (unless (string-contains text marker)
          (set-text! m (string-append text
                                      (if (string-suffix? " " text) "" " ")
                                      marker)))))))

(define (enter! m)
  (cond
    ((eq? (query-kind m) 'web) (web-search! m))
    ((sheet-open? m)
     (let ((menu? (get m 'menu)))
       (run-row! m (get m 'row))
       (when menu? (put! m 'menu #f))))
    (else
     (flush! m)
     (let ((node (top-node m)))
       (when node
         (let ((i (model-index (get m 'model) (ref node "id"))))
           (cond
             ((and (pair? (graph-segments (parsed m))) (not (memv i (get m 'matches))))
              (scope-pick! m node))
             ((equal? (ref node "kind") "spotifyPlaylist") (open-playlist! m node))
             (else (activate! m node "primary")))))))))

(define (confirm! m yes?)
  (let ((confirmation (get m 'confirmation)))
    (put! m 'confirmation #f)
    (when (and yes? confirmation)
      (match confirmation
        ((action . id)
         (request! m `((type . "activate") (id . ,id) (action . ,action))))))))

(define (escape! m)
  (cond ((get m 'confirmation) (confirm! m #f))
        ((get m 'menu) (put! m 'menu #f))
        ((get m 'playlist) (leave-playlist! m))
        (else (close! m))))

;;; The quick grid

(define (quick-choices m)
  (if (get m 'model)
      (quick-neighbours (get m 'model) (nav-current (get m 'nav)) (get m 'near)
                        (lambda (id) (candidate? m id)))
      '()))

(define (turn! m delta)
  (put! m 'page (turn-page (get m 'page) delta (length (quick-choices m)))))

(define (choose! m slot)
  (flush! m)
  (let ((page (page-slice (quick-choices m) (get m 'page))))
    (when (< -1 slot (length page))
      (select! m (list-ref page slot)))))

;;; Keys

(define (modifiers message)
  (filter string? (items (ref message "modifiers"))))

(define (only-scope? m)
  (let ((segments (graph-segments (parsed m))))
    (and (pair? segments)
         (every (lambda (segment) (string-null? (assq-ref segment 'term))) segments))))

(define (key! m message)
  (let* ((name (ref message "name"))
         (held (modifiers message))
         (shift? (and (member "shift" held) #t))
         (control? (and (member "ctrl" held) #t))
         (alt? (and (member "alt" held) #t))
         (plain? (not (or shift? control? alt?)))
         (sheet? (sheet-open? m))
         (node (current-node m))
         (command (key->command name held)))
    (cond
      ((equal? name "Escape") (escape! m))
      ((get m 'confirmation) (when (equal? name "Return") (confirm! m #t)))
      ((and (equal? command "C-w") node (equal? (ref node "kind") "client") (only-scope? m))
       (activate! m node "close-window"))
      (command
       (let* ((before (launcher-query m))
              (kill (apply-edit! (get m 'editor) command (get m 'kill))))
         (when kill
           (put! m 'kill kill)
           (if (equal? before (launcher-query m))
               (touch-context! m)
               (text-changed! m)))))
      ((and alt? (equal? name "Left")) (back! m))
      ((and (member name '("[" "]")) alt? (not sheet?))
       (turn! m (if (equal? name "]") 1 -1)))
      ((and alt? (not sheet?) (string->number name))
       => (lambda (digit) (choose! m (- digit 1))))
      ((and plain? (member name '("Left" "Right" "Up" "Down")))
       (cond (sheet?
              (let ((delta (match name ("Up" -1) ("Down" 1) (_ 0))))
                (if (zero? delta)
                    (edit-key! m message)
                    (highlight-row! m delta))))
             (else
              (match name
                ("Left" (step! m -1 0))
                ("Right" (step! m 1 0))
                ("Up" (step! m 0 -1))
                ("Down" (step! m 0 1))))))
      ((member name '("Tab" "ISO_Left_Tab"))
       (let* ((back? (or shift? (equal? name "ISO_Left_Tab")))
              (completed (and (not back?) (not (get m 'menu))
                              (call m 'complete (launcher-query m)))))
         (cond (completed (set-text! m completed))
               (sheet? #f)
               (else
                (flush! m)
                (when (current-node m) (cycle! m (if back? -1 1)))))))
      ((equal? name "Return")
       (cond (control? (web-search! m))
             ((and shift? (not sheet?)) (open-menu! m))
             (else (enter! m))))
      ((and plain? (equal? name "Delete") node (equal? (ref node "kind") "clip"))
       (put! m 'confirmation (cons "delete" (ref node "id"))))
      (else (edit-key! m message)))))

;;; Pointer on the search text

(define (pointer! m message)
  (let ((event (ref message "event"))
        (x (ref message "x")) (y (ref message "y"))
        (layout (get m 'pointer)))
    (cond
      ((equal? event "cancel") (put! m 'dragging? #f))
      ((and layout (number? x) (number? y)
            (or (and (equal? event "press")
                     (<= (list-ref layout 0) x (+ (list-ref layout 0) (list-ref layout 2)))
                     (<= (list-ref layout 1) y (+ (list-ref layout 1) (list-ref layout 3))))
                (and (member event '("drag" "release")) (get m 'dragging?))))
       (editor-place! (get m 'editor) (nearest-caret (list-ref layout 4) x)
                      (or (and (not (equal? event "press")) (get m 'dragging?))
                          (and (member "shift" (modifiers message)) #t)))
       (put! m 'dragging? (not (equal? event "release")))))))

;;; Graph events

(define (graph-event! m message)
  (let* ((action (ref message "action"))
         (node (let ((node (ref message "node"))) (and (string? node) node)))
         (model (get m 'model))
         (zoom (ref message "zoom")))
    (when (and (real? zoom) (> zoom 0))
      (put! m 'zoom (/ (round (* 100.0 zoom)) 100)))
    ;; Events may describe a model that has since been replaced.
    (when (and (equal? action "step") (get m 'step-at)
               (eqv? (ref message "command_id") (assq-ref (get m 'command) 'id)))
      (when (and model node (model-index model node) (candidate? m node))
        (select! m node))
      (step-answered! m))
    (when (and model (or (not node) (model-index model node)))
      (match action
        ("select" (when (candidate? m node) (drop-steps! m) (select! m node)))
        ("activate"
         (when node
           (let ((target (model-node model (model-index model node))))
             (if (equal? (ref target "kind") "spotifyPlaylist")
                 (open-playlist! m target)
                 (activate! m target "primary")))))
        (_ #f))
      (when (and (member action '("select" "step" "near"))
                 (equal? node (nav-current (get m 'nav))))
        (put! m 'near (filter string? (items (ref message "near"))))))))

;;; Input

(define (launcher-input! m message)
  (unless (get m 'closing-at)
    (match (ref message "event")
      ("graph" (graph-event! m message))
      ("text"
       (let ((text (text-or (ref message "text") "")))
         (cond ((get m 'confirmation) #f)
               ((and (member text '("[" "]")) (string-null? (launcher-query m))
                     (not (sheet-open? m)))
                (turn! m (if (equal? text "]") 1 -1)))
               (else (type! m text)))))
      ("keypress" (key! m message))
      ((or "press" "drag" "release" "cancel")
       (when (equal? (ref message "key") "search-box") (pointer! m message)))
      ("scroll"
       (when (equal? (ref message "key") "grid-pager")
         (let ((steps (or (ref message "steps_y") 0))
               (pixels (or (ref message "delta_y") 0)))
           (let ((delta (if (zero? steps) pixels steps)))
             (unless (zero? delta) (turn! m (if (> delta 0) 1 -1))))))
       (when (string-prefix? "action-" (or (ref message "key") ""))
         (let ((steps (or (ref message "steps_y") 0)))
           (scroll-sheet! m (if (zero? steps)
                                (/ (or (ref message "delta_y") 0) 48)
                                steps)))))
      (_ #f))))

(define (key-index key prefix)
  (and (string-prefix? prefix key)
       (string->number (substring key (string-length prefix)))))

(define (launcher-activate! m key)
  (unless (get m 'closing-at)
    (cond
      ((equal? key "confirm-yes") (confirm! m #t))
      ((equal? key "confirm-no") (confirm! m #f))
      ((get m 'confirmation) #f)
      ((key-index key "twig-") => (lambda (slot) (choose! m slot)))
      ((key-index key "action-")
       => (lambda (index)
            (let ((menu? (get m 'menu)))
              (run-row! m index)
              (when menu? (put! m 'menu #f)))))
      ((equal? key "search-clear") (set-text! m ""))
      ((equal? key "caption")
       (if (get m 'playlist)
           (leave-playlist! m)
           (let ((node (top-node m)))
             (when (and node (equal? (ref node "kind") "clip"))
               (put! m 'confirmation (cons "wipe" (ref node "id"))))))))))

;;; Worker messages

(define (store-source! m name nodes edges)
  (put! m 'sources
        (assoc-set! (get m 'sources) name (cons (items nodes) (items edges)))))

(define (schedule-rebuild! m)
  (when (and (or (get m 'model) (get m 'ready?)) (not (get m 'rebuild-at)))
    (put! m 'rebuild-at (+ (clock m) rebuild-delay))))

(define (result! m message)
  (when (equal? (ref message "request_id") (get m 'activation))
    (put! m 'activation #f)
    (let ((text (ref message "set_text"))
          (focus (items (ref message "focus"))))
      (when (and (equal? (ref message "status") "applied") (= 2 (length focus))
                 (every string? focus))
        (panel-after-release! (lambda () (hypr-dispatch! (list focus)))))
      (cond ((not (equal? (ref message "status") "applied"))
             (put! m 'closing-at #f)
             (put! m 'status (text-or (ref message "error") "The action failed")))
            ((string? text)
             (put! m 'closing-at #f)
             (set-text! m text)
             (flush! m))
            ((eq? (ref message "close") #t) (close! m))
            (else
             (put! m 'closing-at #f)
             (when (get m 'clip-requested?)
               (send! m '((type . "load") (source . "clip")))))))))

(define (launcher-message! m message)
  (match (ref message "type")
    ("nodes"
     (let ((source (ref message "source")))
       (when (string? source)
         (store-source! m source (ref message "nodes") (ref message "edges"))
         (schedule-rebuild! m))))
    ("images"
     (for-each (lambda (item)
                 (match (items item)
                   ((id image hires)
                    (hash-set! (get m 'images) id
                               (cons (and (string? image) image) (and (string? hires) hires))))
                   (_ #f)))
               (items (ref message "items")))
     (put! m 'wire #f))
    ("ready"
     (put! m 'ready? #t)
     (unless (get m 'model) (put! m 'rebuild-at (clock m))))
    ("files"
     (when (equal? (ref message "request_id") (get m 'files-request))
       (put! m 'files-status (text-or (ref message "message") #f))
       (store-source! m "files" (ref message "nodes") '())
       (schedule-rebuild! m)))
    ("playlist"
     (when (and (get m 'playlist)
                (equal? (ref message "request_id") (get m 'playlist-request)))
       (put! m 'playlist-state (cons (ref message "status") (ref message "message")))
       (store-source! m "playlist" (ref message "nodes") (ref message "edges"))
       (schedule-rebuild! m)))
    ("schemes" (put! m 'catalog message))
    ("result" (result! m message))
    ("unavailable" (backend-unavailable! m))
    (_ #f))
  #t)

(define (launcher-start! m send)
  (put! m 'send send)
  (put! m 'rebuild-at (+ (clock m) ready-timeout))
  (when (get m 'playlist) (request-playlist! m))
  (sync-requests! m))

(define (launcher-tick! m)
  (let ((now (clock m)))
    (define (due? key) (let ((at (get m key))) (and at (>= now at))))
    (when (due? 'save-at) (save-context! m))
    ;; Laying out a first graph stalls the renderer, which would show in a moving camera.
    (let ((rebuild? (and (due? 'rebuild-at) (or (get m 'model) (not (get m 'held?)))))
          (rescore? (due? 'rescore-at)))
      (when rebuild? (rebuild! m))
      (when rescore? (rescore! m))
      (or rebuild? rescore?))))

;;; Flights between the planets

;; AROUND? is whether the camera rests in the sky.  #t when the scene changed.
(define (launcher-fly! m now around?)
  (let* ((flight (get m 'flight))
         (planet (segments->planet (graph-segments (parsed m))))
         (next (cond ((or (not around?) (launcher-closing? m)) (flight-hold flight now))
                     ((flight-landed? flight now) (flight-land flight))
                     ((or (flight-moving? flight)
                          (and (= planet (flight-to flight)) (= 1 (flight-held flight))))
                      flight)
                     ((and (ambience? 'grow) (not (motion-paused?))) (fly flight planet now))
                     (else (at-rest planet)))))
    (put! m 'flight next)
    (not (eq? next flight))))

;;; Scene

(define (glyph name)
  (false-if-exception (icon-text name)))

(define (wire m)
  (let ((stamp (palette-stamp)))
    (unless (and (get m 'wire) (equal? stamp (get m 'wire-stamp)))
      (put! m 'wire (model-wire (get m 'model) glyph (get m 'images)))
      (put! m 'wire-stamp stamp))
    (get m 'wire)))

(define (graph-wire m)
  (let ((model (get m 'model)))
    (graph-state model
                 #:segments (cdr (get m 'evaluated))
                 #:filtering? (filtering? m)
                 #:scores (get m 'scores)
                 #:matches (get m 'matches)
                 #:depths (match-depths model (get m 'matches))
                 #:places (get m 'places)
                 #:nav (get m 'nav)
                 #:view (get m 'view)
                 #:heat (get m 'heat)
                 #:command (get m 'command)
                 #:closing? (launcher-closing? m)
                 #:still? (motion-paused?)
                 #:sway? (ambience? 'sway)
                 #:grow? (ambience? 'grow)
                 #:spin (* 7 (- (* 2 (get m 'dice)) 1)))))

(define (preview-layer m)
  (let ((node (current-node m)))
    (if (not node)
        '()
        (let ((id (ref node "id")))
          (append (preview-nodes id (call m 'preview node)
                                 #:actions? (pair? (call m 'actions node))
                                 #:zoom (get m 'zoom))
                  (list (preview-ring id)))))))

(define (search-layer m)
  (let* ((width (get m 'width))
         (height (get m 'height))
         (editor (get m 'editor))
         (query (launcher-query m))
         (cursor (editor-cursor editor))
         (selection (editor-selection editor)))
    (match (search-geometry width height)
      ((_ _ _ _ tx ty tw th)
       (let* ((provider (get m 'provider))
              (geometry (and provider (false-if-exception (provider query tw))))
              (row (caret-row geometry query cursor tw 18))
              (points (row-points row tx)))
         (put! m 'pointer (list tx ty tw th points))
         (search-nodes width height query (ref-row row) points cursor selection glyph
                       (if selection
                           (substring query (car selection) (cdr selection))
                           "")))))))

(define (ref-row row)
  (or (assoc-ref row "text") (assq-ref row 'text) ""))

(define (caption m)
  (let ((playlist (get m 'playlist)))
    (cond
      (playlist
       (let ((state (or (get m 'playlist-state) '("loading")))
             (count (let ((source (assoc-ref (get m 'sources) "playlist")))
                      (if source
                          (count (lambda (node) (equal? (ref node "kind") "spotifyTrack"))
                                 (car source))
                          0)))
             (note (lambda (value fallback) (if (string? value) value fallback))))
         (string-append
          "← " (cdr playlist) "  ·  "
          (match state
            (("ready" . message)
             (note message (format #f "~a tracks · Shift+Enter for Play" count)))
            (("unavailable" . message)
             (string-append (note message "Unavailable") " — select playlist to retry"))
            (_ "Loading tracks…")))))
      ((let ((node (top-node m))) (and node (equal? (ref node "kind") "clip")))
       "Clear clipboard history")
      (else #f))))

(define (launcher-nodes m)
  (let* ((width (get m 'width))
         (height (get m 'height))
         (model (get m 'model))
         (sheet? (sheet-open? m))
         (top (cadr (search-geometry width height)))
         (choices (if sheet? '() (quick-choices m)))
         (page (min (get m 'page) (- (page-count (length choices)) 1)))
         (node (current-node m)))
    (list->vector
     (append
      (sky-nodes width height #:shaders? (get m 'shaders?) #:camera? (and model #t)
                 #:phase (get m 'phase) #:flight (get m 'flight)
                 #:orbit (get m 'orbit) #:dice (get m 'dice)
                 #:still? (or (motion-paused?) (not (ambience? 'sway))))
      (if model (graph-nodes width height (wire m) (graph-wire m)) '())
      (if model (preview-layer m) '())
      (if (null? choices)
          '()
          (quick-grid-nodes
           (map (lambda (id) (ref (model-node model (model-index model id)) "label"))
                (page-slice choices page))
           (length choices) page (if node (ref node "label") "") width (- top 12)))
      (if sheet?
          (sheet-nodes (sheet-rows m) (get m 'row) (get m 'sheet-top) width (- top 12) glyph)
          '())
      (caption-nodes width height (caption m))
      (status-nodes width height (or (get m 'status)
                                     (and (pair? (get m 'files-terms)) (get m 'files-status))))
      (search-layer m)
      (match (get m 'confirmation)
        (#f '())
        ((action . _)
         (confirm-nodes width height (if (equal? action "delete")
                                         "Delete this clipboard entry?"
                                         "Clear clipboard history?"))))))))

;;; The launcher's room of the world, and the panel that opens in it

(export make-panel sky-room)

(define (make-sky name)
  (let ((m (make-launcher-ui name #:path (context-path) #:output (getenv "HEARTH_OUTPUT"))))
    (layout-async-set! #t)
    (layout-set! (layout-native-provider (string-append (panel-bin-directory) "/hearth")))
    ;; Measured before the draw: a late answer makes the caret jump on every key.
    (put! m 'provider (lambda (text width)
                        (dynamic-wind
                          (lambda () (layout-async-set! #f))
                          (lambda () (layout-carets text width 18))
                          (lambda () (layout-async-set! #t)))))
    (let ((query (getenv "BURL_LAUNCHER_QUERY")))
      (when query (editor-set-text! (get m 'editor) query)))
    m))

(define (sky-specs _m)
  (list `((name . "launcher")
          (program . ,(string-append (burl-root) "/libexec/launcher-worker"))
          (arguments . #())
          (shutdown_grace_ms . ,worker-grace-ms))))

;; Typing, graph events and a launching Enter survive a scene in flight: Enter
;; first applies the typed query. Tab, clicks and an Enter that answers a sheet
;; or confirmation must not, because they act on what is on screen.
(define (launcher-input-stale? m message)
  (match (ref message "event")
    ((or "graph" "text") #t)
    ("keypress"
     (let ((name (ref message "name")))
       (not (or (member name '("Tab" "ISO_Left_Tab"))
                (and (equal? name "Return")
                     (or (get m 'confirmation) (sheet-open? m)))
                (and (equal? name "Delete")
                     (let ((node (current-node m)))
                       (and node (equal? (ref node "kind") "clip"))))))))
    (_ #f)))

(define (sky-tick! m _now)
  (let* ((laid-out (layout-results!))
         (changed (launcher-tick! m)))
    (or laid-out changed)))

(define (sky-viewport! m width height)
  (put! m 'width width)
  (put! m 'height height)
  (when (and (get m 'model) (filtering? m)) (fit! m)))

(define (sky-capabilities! m capabilities)
  (put! m 'shaders? (and (member "shader" capabilities) #t)))

(define sky-room
  `((make . ,(lambda () (make-sky "apps")))
    (data . ,(lambda (_m)
               '((sensitive . #t) (surface . "desktop-launcher") (keyboard . "shared"))))
    (specs . ,sky-specs)
    (start . ,launcher-start!)
    (nodes . ,launcher-nodes)
    (message . ,(lambda (m _worker message send!)
                  (put! m 'send send!)
                  (launcher-message! m message)))
    (activate . ,(lambda (m key send!)
                   (put! m 'send send!)
                   (launcher-activate! m key)
                   #t))
    (input . ,(lambda (m message _channel _epoch _applied _sequence send!)
                (put! m 'send send!)
                (launcher-input! m message)
                #t))
    (stale? . ,launcher-input-stale?)
    (hold . ,(lambda (m held?) (put! m 'held? held?)))
    (tick . ,sky-tick!)
    (fly . ,launcher-fly!)
    (closing? . ,launcher-closing?)
    (closed? . ,launcher-closed?)
    (depart . ,(lambda (m) (close! m) #t))
    (viewport . ,sky-viewport!)
    (capabilities . ,sky-capabilities!)))

(define (make-panel name) (make-world 'sky (make-sky name) #:hooks sky-room))
