(use-modules (burl tokens)) (install-tokens!)
(use-modules (burl panels workspace) (burl motion) (json) (srfi srfi-1) (hearth ui))

(define (check value message)
  (unless value (error message)))

;; The machine's power and game state must not still the bough under test.
(define scratch (mkdtemp (string-append (or (getenv "TMPDIR") "/tmp") "/burl-workspace-XXXXXX")))
(setenv "XDG_STATE_HOME" scratch)
(setenv "XDG_CONFIG_HOME" scratch)
(unsetenv "BURL_NO_AMBIENT")
(motion-sysfs-root scratch)

(define (client address workspace history class title)
  `(("address" . ,address) ("focusHistoryID" . ,history) ("class" . ,class)
    ("title" . ,title) ("workspace" . (("name" . ,workspace)))))

(define clients
  (vector (client "0xa1" "2" 3 "editor" "Notes")
          (client "0xa2" "2" 0 "term" "Shell")
          (client "0xa3" "2" 5 "" "")
          (client "0xb1" "3" 1 "web" "Web")
          (client "0xc1" "special:music" 2 "player" "Song")))

(define (addresses windows)
  (map (lambda (window) (assoc-ref window "address")) windows))

(check (equal? (addresses (workspace-windows clients "2")) '("0xa1" "0xa3"))
       "Most recently focused window was not left out")
(check (equal? (addresses (workspace-windows clients "special:music")) '("0xc1"))
       "Special workspace must show every window")
(check (null? (workspace-windows clients "9")) "Unknown workspace had windows")
(check (null? (workspace-windows #f "2")) "Absent compositor had windows")

(define (node model key)
  (find (lambda (item) (equal? (ui-field item "key") key))
        (vector->list (workspace-nodes model))))

(define answer #f)
(define asked '())
(define (lookup class)
  (set! asked (cons class asked))
  (lambda () answer))
(define sent '())
(define (dispatch commands) (set! sent commands) #t)

(define model (make-workspace-ui "2" clients #:lookup lookup #:dispatch dispatch))
(workspace-capabilities! model '())
(check (node model "workspace-window-0") "First window is missing")
(check (node model "workspace-window-1") "Second window is missing")
(check (not (node model "workspace-window-2")) "Focused window was drawn")
(check (node model "workspace-window-0-letter") "No letter seal before the icon")
(check (node model "workspace-bough") "Bough is missing")
(check (string? (scm->json-string (workspace-nodes model))) "Scene was not serializable")

(define (alpha model key)
  (let ((color (assq-ref (node model key) 'color)))
    (vector-ref color 3)))
(define (words model key)
  (filter-map (lambda (item)
                (and (assq-ref item 'text) (cons (assq-ref item 'key) (assq-ref item 'text))))
              (vector->list (workspace-nodes model))))
(check (not (workspace-tick! model 1000)) "Pending lookup reported a change")
(check (equal? asked '("editor")) "Classless window was looked up, or a class was missed")
(workspace-tick! model 9000)
;; The icon arrives between a press and its release: the button must say the same.
(define before (words model "workspace-window-0"))
(set! answer '((width . 1) (height . 1) (rgba . #(1 2 3 255))))
(check (workspace-tick! model 9100) "Finished lookup was ignored")
(check (node model "workspace-window-0-icon") "Icon was not drawn")
(check (= 0 (alpha model "workspace-window-0-letter")) "Letter seal showed through the icon")
(check (equal? before (words model "workspace-window-0")) "The icon changed the button's words")
(check (not (workspace-tick! model 9200)) "Finished lookup was reported twice")

(check (not (workspace-activate! model "workspace-window-7")) "Out of range window accepted")
(check (not (workspace-closed? model)) "Panel closed early")
(check (workspace-activate! model "workspace-window-1") "Click was ignored")
(check (equal? sent '(("hl.dsp.focus({ window = \"address:0xa3\" })"
                       "focuswindow address:0xa3")))
       "Wrong focus dispatch")
(check (workspace-closed? model) "Click did not close the panel")

(set! sent '())
(define hostile
  (make-workspace-ui "special:x" (vector (client "0x1;exec y" "special:x" 0 "a" "t"))
                     #:lookup lookup #:dispatch dispatch))
(check (not (workspace-activate! hostile "workspace-window-0")) "Invalid address accepted")
(check (null? sent) "Invalid address reached the compositor")

(define empty (make-workspace-ui "9" clients #:lookup lookup #:dispatch dispatch))
(workspace-capabilities! empty '())
(check (node empty "workspace-bough") "Empty workspace lost its bough")
(check (workspace-input! empty '(("event" . "keypress") ("name" . "Escape")))
       "Escape was ignored")
(check (workspace-closed? empty) "Escape did not close the panel")

;; The bough leaves the trunk level with the hovered card, also once the panel is
;; pushed down from the output's top edge, and reaches back over the bar.
(define (root-at y)
  (let ((model (make-workspace-ui "2" clients #:lookup lookup #:dispatch dispatch
                                  #:anchor `(("left" . 60) . ,y))))
    (workspace-capabilities! model '("shader"))
    (panel-viewport! model 1000 760)
    (let ((bough (node model "workspace-growth")))
      (check (= -60 (assq-ref (assq-ref bough 'layout) 'left)) "Bough does not start in the bar")
      (vector-ref (assq-ref (assq-ref bough 'shader) 'params) 9))))
(check (equal? '(150.0 92.0 178.0) (map root-at '(400 100 630))) "Bough is not level with its card")

(format #t "workspace ui tests passed\n")
