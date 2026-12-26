(define-module (burl settings about)
  #:declarative? #f
  #:use-module (burl panel-kit)
  #:use-module (burl settings kit)
  #:use-module (ice-9 rdelim)
  #:use-module (ice-9 regex)
  #:use-module (json)
  #:use-module (srfi srfi-1)
  #:use-module (srfi srfi-9)
  #:use-module (srfi srfi-13)
  #:export (page-id page-title page-icon make-page page-nodes page-activate! page-input!
            page-tick! page-message! page-worker-specs page-show!
            sanitise-dmi os-release-name cli-version hearth-version))

(define page-id "about")
(define page-title "About")
(define page-icon "info")

(define (file-text file)
  (or (false-if-exception
       (call-with-input-file file
         (lambda (port)
           (let loop ((lines '()) (count 0))
             (let ((line (read-line port)))
               (if (or (eof-object? line) (> count 200))
                   (string-join (reverse lines) "\n")
                   (loop (cons line lines) (+ count 1))))))
         #:encoding "UTF-8"))
      ""))

;; OEMs leave placeholders in DMI fields.
(define (sanitise-dmi text)
  (let ((value (string-trim-both text)))
    (if (member (string-downcase value)
                '("to be filled by o.e.m." "system product name" "system manufacturer"
                  "system version" "default string" "o.e.m." "not specified" "not applicable"
                  "unknown" "none"))
        ""
        value)))

(define (os-release-name text)
  (let ((value (lambda (key)
                 (any (lambda (line)
                        (and (string-prefix? (string-append key "=") line)
                             (string-trim-both (substring line (+ 1 (string-length key))) #\")))
                      (string-split text #\newline)))))
    (or (value "PRETTY_NAME") (value "NAME") "")))

(define (cli-version output)
  (let ((found (string-match "burl[^ \n]* +([0-9]+(\\.[0-9]+)*)" output)))
    (and found (match:substring found 1))))

;; Hearth has no `--version`, but its store directory carries one.
(define (hearth-version program)
  (let ((found (string-match "^/gnu/store/[^-/]+-hearth-([^/]+)/bin/" program)))
    (if found (match:substring found 1) "Development build")))

(define (installed-hearth)
  (or (false-if-exception
       (hearth-version
        (canonicalize-path (string-append (panel-bin-directory) "/hearth"))))
      ""))

(define (device vendor board)
  (cond ((string-null? board) vendor)
        ((or (string-null? vendor) (string-prefix-ci? vendor board)) board)
        (else (string-append vendor " " board))))

(define (system-facts)
  (let ((dmi (lambda (name)
               (sanitise-dmi (file-text (string-append "/sys/class/dmi/id/" name))))))
    `(("Hostname" . ,(string-trim-both (file-text "/proc/sys/kernel/hostname")))
      ("Device" . ,(device (dmi "sys_vendor") (dmi "product_name")))
      ("Distro" . ,(os-release-name (file-text "/etc/os-release")))
      ("Kernel" . ,(string-trim-both (file-text "/proc/sys/kernel/osrelease")))
      ("Firmware" . ,(dmi "bios_version")))))

(define-record-type <about-page>
  (%make-about context facts jobs cli hearth plugins asked?)
  about-page?
  (context context)
  (facts facts)
  (jobs jobs set-jobs!)
  (cli cli set-cli!)
  (hearth about-hearth)
  (plugins plugins set-plugins!)
  (asked? asked? set-asked!))

(define (make-page context)
  (%make-about context (system-facts) '() #f (installed-hearth) #f #f))

(define (page-worker-specs _model) '())

(define (page-show! model _send!)
  (unless (asked? model)
    (set-asked! model #t)
    (set-jobs!
     model
     (filter-map (lambda (name argv)
                   (false-if-exception
                    (cons name (context-run (context model) argv #:timeout-ms 5000))))
                 '(cli plugins)
                 '(("burl" "--version") ("hyprctl" "plugin" "list" "-j"))))))

(define (finish! model name ok? output)
  (when ok?
    (case name
      ((cli) (set-cli! model (cli-version output)))
      ((plugins)
       (let ((list (false-if-exception (json-string->scm output))))
         (when (vector? list) (set-plugins! model (vector-length list))))))))

(define (page-tick! model _now)
  (let ((done (filter-map (lambda (job)
                            (let ((result (context-poll (context model) (cdr job))))
                              (and result (cons job result))))
                          (jobs model))))
    (and (pair? done)
         (begin
           (set-jobs! model (remove (lambda (job) (assq job done)) (jobs model)))
           (for-each (lambda (entry)
                       (finish! model (car (car entry)) (cadr entry) (caddr entry)))
                     done)
           #t))))

(define (page-activate! _model _key _send!) #f)
(define (page-input! _model _message _send!) #f)
(define (page-message! _model _worker _message _send!) #f)

;; The config root holds the logo when its asset has been rendered there.
(define (logo)
  (let ((module (search-path %load-path "burl/settings/about.scm")))
    (and module
         (let ((root (dirname (dirname (dirname (dirname module))))))
           (and (file-exists? (string-append root "/assets/woodland/settings-logo.png"))
                (kit-image "about-logo" '((asset . "woodland/settings-logo.png"))
                           #:style '((width . 128) (height . 128))))))))

(define (info-rows prefix entries)
  (map (lambda (entry index)
         (kit-info (format #f "~a-~a" prefix index) (car entry)
                   (if (and (cdr entry) (not (string-null? (cdr entry)))) (cdr entry) "…")))
       entries (iota (length entries))))

(define (page-nodes model)
  (let* ((env (context-env (context model)))
         (shell (or (env "BURL_SHELL_VERSION") "Development checkout")))
    (apply
     kit-column "about-page-body" `((width . ,(kit-width)) (gap . 4) (shrink . 0))
     (kit-row "about-hero"
              (list (kit-column
                     "about-hero-body" '((grow . 1) (align . "center") (gap . 8) (padding . 28))
                     (logo)
                     (kit-text "about-name" "Burl" #:size 'extra-large)
                     (kit-text "about-version" shell #:color (kit-color "onSurfaceVariant")))))
     (kit-section "about-system" "System")
     (append
      (info-rows "about-fact" (facts model))
      (list (kit-section "about-software" "Software"))
      (info-rows "about-tool"
                 `(("Shell" . ,shell)
                   ("Plugin" . ,(env "BURL_PLUGIN_VERSION"))
                   ("CLI" . ,(cli model))
                   ("Hearth" . ,(about-hearth model))))
      (list (kit-section "about-plugins-heading" "Plugins"))
      (info-rows "about-plugins"
                 `(("Loaded plugins"
                    . ,(and (plugins model) (number->string (plugins model))))))))))
