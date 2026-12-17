(define-module (adapter)
  #:use-module (srfi srfi-9)
  #:export (make-adapter adapter-channel adapter-state adapter-workers adapter-nodes adapter-data
            adapter-message! adapter-activate! adapter-input! adapter-tick!))

;; Wraps a panel module's hooks the way the panel host calls them, so a test can
;; drive one panel without a renderer.
(setenv "HEARTH_BIN" "/opt/hearth/bin")

(define-record-type <adapter>
  (%make-adapter model workers nodes data message! activate! input! tick!)
  adapter?
  (model adapter-state) (workers adapter-workers) (nodes adapter-nodes) (data adapter-data)
  (message! adapter-message!) (activate! adapter-activate!) (input! adapter-input!)
  (tick! adapter-tick!))

(define (adapter-channel _adapter) "desktop")

(define (hook module name default)
  (let ((variable (module-variable module name)))
    (if variable (variable-ref variable) default)))

(define (make-adapter name)
  (let* ((module (resolve-module (list 'burl 'panels (string->symbol name))))
         (model ((hook module 'make-panel #f) name)))
    (%make-adapter
      model ((hook module 'panel-worker-specs (lambda (_) '())) model)
      (hook module 'panel-nodes #f) (hook module 'panel-data #f)
      (hook module 'panel-message! #f) (hook module 'panel-activate! #f)
      (hook module 'panel-input! (lambda _ #f)) (hook module 'panel-tick! (lambda _ #f)))))
