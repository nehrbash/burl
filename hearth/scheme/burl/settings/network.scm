(define-module (burl settings network)
  #:declarative? #f
  #:use-module (burl settings kit)
  #:use-module (burl panel-kit)
  #:use-module (burl icons)
  #:use-module ((burl panels network)
                #:select (make-network-ui network-ui-update! network-ui-nodes
                          network-ui-activate! network-ui-input! network-ui-tick!
                          network-ui-status network-ui-password-pending?
                          network-ui-scanning?))
  #:use-module ((burl panels tailscale)
                #:select (make-tailscale-ui tailscale-ui-update! tailscale-ui-nodes
                          tailscale-ui-activate! tailscale-ui-input! tailscale-ui-tick!))
  #:use-module (ice-9 match)
  #:use-module (ice-9 rdelim)
  #:use-module (text-editor)
  #:use-module (srfi srfi-1)
  #:use-module (srfi srfi-9)
  #:use-module (srfi srfi-13)
  #:export (page-id page-title page-icon make-page page-nodes page-activate! page-input!
            page-tick! page-message! page-worker-specs page-show! page-hide! page-subtitle
            page-back! ipv4-address? cidr-address? dns-list? parse-device-details
            parse-ipv4-config ipv4-commands format-bytes))

(define page-id "network")
(define page-title "Network")
(define page-icon "wifi")

(define tailscale-prefix "network-tailscale/")
(define default-rescan-ms 15000)
(define details-ms 5000)
(define max-rows 32)

;;; IPv4

(define (octet? text)
  (and (<= 1 (string-length text) 3)
       (string-every (lambda (c) (char<=? #\0 c #\9)) text)
       (<= (string->number text) 255)))

(define (ipv4-address? text)
  (let ((parts (string-split text #\.)))
    (and (= (length parts) 4) (every octet? parts))))

(define (cidr-address? text)
  (match (string-split text #\/)
    ((address prefix)
     (and (ipv4-address? address)
          (<= 1 (string-length prefix) 2)
          (string-every (lambda (c) (char<=? #\0 c #\9)) prefix)
          (<= (string->number prefix) 32)))
    (_ #f)))

(define (dns-servers text)
  (filter (lambda (part) (not (string-null? part)))
          (map string-trim-both (string-split text #\,))))

(define (dns-list? text) (every ipv4-address? (dns-servers text)))

;; `KEY:VALUE` lines of nmcli's terse output, with its escapes removed.
(define (terse-lines output)
  (filter-map
   (lambda (line)
     (let ((colon (string-index line #\:)))
       (and colon
            (cons (substring line 0 colon)
                  (let loop ((chars (string->list (substring line (+ colon 1)))) (out '()))
                    (cond ((null? chars) (string-trim-both (list->string (reverse out))))
                          ((and (char=? (car chars) #\\) (pair? (cdr chars)))
                           (loop (cddr chars) (cons (cadr chars) out)))
                          (else (loop (cdr chars) (cons (car chars) out)))))))))
   (string-split output #\newline)))

(define (first-value lines prefix)
  (any (lambda (line)
         (and (string-prefix? prefix (car line))
              (not (member (cdr line) '("" "--")))
              (cdr line)))
       lines))

(define (parse-device-details output)
  (let ((lines (terse-lines output)))
    `((mac . ,(first-value lines "GENERAL.HWADDR"))
      (address . ,(first-value lines "IP4.ADDRESS"))
      (gateway . ,(first-value lines "IP4.GATEWAY"))
      (dns . ,(first-value lines "IP4.DNS")))))

;; (METHOD ADDRESS GATEWAY DNS), METHOD being "auto", "auto-dns" or "manual".
(define (parse-ipv4-config output)
  (let* ((lines (terse-lines output))
         (value (lambda (key) (or (first-value lines key) "")))
         (method (value "ipv4.method")))
    (and (not (string-null? method))
         (list (cond ((string=? method "manual") "manual")
                     ((string=? (value "ipv4.ignore-auto-dns") "yes") "auto-dns")
                     (else "auto"))
               (string-trim-both (car (string-split (value "ipv4.addresses") #\,)))
               (value "ipv4.gateway")
               (string-join (dns-servers (string-map (lambda (c) (if (char=? c #\;) #\, c))
                                                     (value "ipv4.dns")))
                            ", ")))))

;; The command that writes CONFIG to the profile UUID and the one that applies it.
(define (ipv4-commands uuid config)
  (match config
    ((method address gateway dns)
     (let ((servers (string-join (dns-servers dns) " "))
           (manual? (string=? method "manual")))
       (list (list "nmcli" "connection" "modify" "uuid" uuid
                   "ipv4.method" (if manual? "manual" "auto")
                   "ipv4.addresses" (if manual? address "")
                   "ipv4.gateway" (if manual? gateway "")
                   "ipv4.dns" (if (string=? method "auto") "" servers)
                   "ipv4.ignore-auto-dns" (if (string=? method "auto") "no" "yes"))
             (list "nmcli" "connection" "up" "uuid" uuid))))))

(define (valid-config? config)
  (match config
    ((method address gateway dns)
     (and (or (not (string=? method "manual"))
              (and (cidr-address? address)
                   (or (string-null? gateway) (ipv4-address? gateway))))
          (or (string=? method "auto") (dns-list? dns))))))

(define (format-bytes bytes)
  (let loop ((value bytes) (units '("B" "KB" "MB" "GB" "TB")))
    (if (and (>= value 1024) (pair? (cdr units)))
        (loop (/ value 1024) (cdr units))
        (if (and (< value 10) (not (equal? (car units) "B")))
            (format #f "~,1f ~a" (exact->inexact value) (car units))
            (format #f "~a ~a" (inexact->exact (round value)) (car units))))))

;;; Model

;; DETAIL is the interface of the open sub page or #f.  CONFIG is what the
;; profile holds, DRAFT the method being edited.  JOBS are (NAME HANDLE . NEXT).
(define-record-type <page>
  (%make-page context ui tailscale state visible? scanned connecting detail details read
              config method editors focused menu? saving? problem jobs sender monitored?)
  page?
  (monitored? monitored? set-monitored!)
  (sender sender set-sender!)
  (context context)
  (ui page-ui)
  (tailscale tailscale)
  (state state set-state!)
  (visible? visible? set-visible!)
  (scanned scanned set-scanned!)
  (connecting connecting set-connecting!)
  (detail detail set-detail!)
  (details details set-details!)
  (read last-read set-last-read!)
  (config config set-config!)
  (method method set-method!)
  (editors editors)
  (focused focused set-focused!)
  (menu? menu? set-menu!)
  (saving? saving? set-saving!)
  (problem problem set-problem!)
  (jobs jobs set-jobs!))

(define (make-page context)
  (%make-page context (make-network-ui) (make-tailscale-ui) #f #f #f #f #f '() #f #f "auto"
              (map (lambda (name) (cons name (make-text-editor))) '("address" "gateway" "dns"))
              #f #f #f #f '() #f #f))

(define (field value key) (kit-field-of value key))
(define (items value key)
  (let ((list (field value key))) (if (vector? list) (vector->list list) '())))

(define (tailscale-enabled? model)
  (eq? #t (context-setting (context model) '("services" "tailscaleEnabled") #f)))

(define (page-worker-specs model)
  (set-monitored! model (tailscale-enabled? model))
  (cons (panel-worker "network" "hearth-network" #())
        (if (monitored? model)
            (list (panel-worker "tailscale" "hearth-tailscale" #()))
            '())))

;; The panel's button keys carry a view number, so they are found by their end.
(define (panel-key model suffix)
  (find (lambda (key) (string-suffix? suffix key))
        (map (lambda (node) (assq-ref node 'key))
             (vector->list (network-ui-nodes (page-ui model))))))

(define (press! model suffix send!)
  (let ((key (panel-key model suffix)))
    (and key
         (begin (network-ui-activate! (page-ui model) key (panel-send-to send! "network"))
                #t))))

;; The panel offers no controls while a request is in flight.
(define (busy? model) (not (panel-key model "-wifi")))

;;; Programs

(define (launch! model name argv next)
  (and (not (assoc name (jobs model)))
       (let ((handle (false-if-exception
                      (context-run (context model) argv #:timeout-ms 30000))))
         (and handle
              (begin (set-jobs! model (cons (cons* name handle next) (jobs model))) #t)))))

(define (poll-jobs! model)
  (let ((done (filter-map (lambda (job)
                            (let ((result (context-poll (context model) (cadr job))))
                              (and result (cons job result))))
                          (jobs model))))
    (set-jobs! model (remove (lambda (job) (assq job done)) (jobs model)))
    (for-each (lambda (entry) ((cddr (car entry)) (cadr entry) (caddr entry))) done)
    (pair? done)))

;;; Ethernet

(define (interface-name? text)
  (and (string? text)
       (<= 1 (string-length text) 32)
       (not (memv (string-ref text 0) '(#\- #\.)))
       (string-every (lambda (c)
                       (or (char-alphabetic? c) (char-numeric? c) (memv c '(#\. #\_ #\-))))
                     text)))

(define (ethernet-devices model)
  (filter (lambda (device) (equal? (field device "device_type") "ethernet"))
          (items (state model) "devices")))

(define (shown-ethernet model)
  (filter (lambda (device) (not (equal? (field device "state") "unavailable")))
          (ethernet-devices model)))

(define (device-named model interface)
  (find (lambda (device) (equal? (field device "interface") interface))
        (ethernet-devices model)))

(define (connected? device) (equal? (field device "state") "activated"))

(define (connection-of model device)
  (find (lambda (connection)
          (equal? (field connection "path") (field device "active_connection")))
        (items (state model) "active_connections")))

;; The profile to edit: the active one, else the only wired profile.
(define (profile-uuid model device)
  (let ((active (connection-of model device))
        (wired (filter (lambda (profile)
                         (equal? (field profile "connection_type") "802-3-ethernet"))
                       (items (state model) "saved_connections"))))
    (cond (active (field active "uuid"))
          ((= (length wired) 1) (field (car wired) "uuid"))
          (else #f))))

(define (sys-value model interface file)
  (let ((root (or ((context-env (context model)) "BURL_SYS_NET") "/sys/class/net")))
    (false-if-exception
     (call-with-input-file (string-append root "/" interface "/" file)
       (lambda (port)
         (let ((line (read-line port)))
           (and (string? line) (string->number (string-trim-both line)))))))))

(define (data-usage model interface)
  (let ((received (sys-value model interface "statistics/rx_bytes"))
        (sent (sys-value model interface "statistics/tx_bytes")))
    (and received sent (format-bytes (+ received sent)))))

(define (link-speed model interface)
  (let ((speed (sys-value model interface "speed")))
    (and speed (> speed 0) (format #f "~a Mb/s" speed))))

(define (read-details! model interface)
  (and (interface-name? interface)
       (launch! model (string-append "details-" interface)
                (list "nmcli" "-t" "-f"
                      "GENERAL.HWADDR,IP4.ADDRESS,IP4.GATEWAY,IP4.DNS" "device" "show" interface)
                (lambda (ok? output)
                  (when ok?
                    (set-details! model (assoc-set! (details model) interface
                                                    (parse-device-details output))))))))

(define (refresh-details! model)
  (for-each (lambda (device)
              (when (connected? device) (read-details! model (field device "interface"))))
            (shown-ethernet model)))

(define (detail-of model interface key)
  (assq-ref (or (assoc-ref (details model) interface) '()) key))

(define (editor model name) (assoc-ref (editors model) name))

(define (load-config! model)
  (let* ((device (device-named model (detail model)))
         (uuid (and device (profile-uuid model device))))
    (when uuid
      (launch! model "config"
               (list "nmcli" "-t" "-f"
                     "ipv4.method,ipv4.addresses,ipv4.gateway,ipv4.dns,ipv4.ignore-auto-dns"
                     "connection" "show" "uuid" uuid)
               (lambda (ok? output)
                 (let ((found (and ok? (parse-ipv4-config output))))
                   (cond ((not found) (set-problem! model "Could not read the IPv4 settings."))
                         (else
                          (set-config! model found)
                          (set-method! model (car found))
                          (for-each (lambda (name value)
                                      (editor-set-text! (editor model name) value))
                                    '("address" "gateway" "dns") (cdr found))))))))))

(define (draft model)
  (cons (method model)
        (map (lambda (name) (string-trim-both (editor-text (editor model name))))
             '("address" "gateway" "dns"))))

(define (changed? model)
  (match (and (config model) (cons (draft model) (config model)))
    (#f #f)
    (((method address gateway dns) old-method old-address old-gateway old-dns)
     (or (not (string=? method old-method))
         (and (string=? method "manual")
              (not (and (string=? address old-address) (string=? gateway old-gateway))))
         (and (not (string=? method "auto")) (not (string=? dns old-dns)))))))

(define (apply-config! model)
  (let* ((device (device-named model (detail model)))
         (uuid (and device (profile-uuid model device)))
         (wanted (draft model)))
    (set-focused! model #f)
    (cond
     ((or (not uuid) (saving? model) (not (changed? model))) #f)
     ((not (valid-config? wanted))
      (set-problem! model "Enter an address as 192.168.1.50/24 and plain IPv4 servers."))
     (else
      (match (ipv4-commands uuid wanted)
        ((modify up)
         (let ((failed (lambda ()
                         (set-saving! model #f)
                         (set-problem! model "Could not apply the IPv4 settings."))))
           (set-problem! model #f)
           (set-saving! model #t)
           (unless (launch! model "modify" modify
                            (lambda (ok? _output)
                              (if ok?
                                  (unless (launch! model "up" up
                                                   (lambda (ok? _output)
                                                     (cond (ok? (set-saving! model #f)
                                                                (set-config! model wanted))
                                                           (else (failed)))))
                                    (failed))
                                  (failed))))
             (failed))))))))
  #t)

(define (open-detail! model interface)
  (set-detail! model interface)
  (set-config! model #f)
  (set-method! model "auto")
  (set-problem! model #f)
  (set-focused! model #f)
  (set-menu! model #f)
  (read-details! model interface)
  (load-config! model))

;;; Wi-Fi

(define (access-points model)
  (items (state model) "access_points"))

(define (saved? model ap)
  (any (lambda (profile) (equal? (field profile "ssid_bytes") (field ap "ssid_bytes")))
       (items (state model) "saved_connections")))

;; (INDEX . AP): the active one, the one connecting, saved ones, then by signal.
(define (ranked model)
  (let* ((rank (lambda (ap)
                 (cond ((field ap "active") 0)
                       ((equal? (field ap "path") (connecting model)) 1)
                       ((saved? model ap) 2)
                       (else 3))))
         (all (access-points model))
         (sorted (sort (map cons (iota (length all)) all)
                       (lambda (a b)
                         (let ((ra (rank (cdr a))) (rb (rank (cdr b))))
                           (if (= ra rb)
                               (> (field (cdr a) "strength") (field (cdr b) "strength"))
                               (< ra rb)))))))
    (take sorted (min max-rows (length sorted)))))

(define (ssid-text ap)
  (cond ((string-null? (field ap "ssid")) "Hidden network")
        ((field ap "ssid_valid_utf8") (field ap "ssid"))
        (else "SSID (invalid encoding)")))

(define (security-text ap)
  (assoc-ref '(("open" . "Open") ("wep" . "WEP") ("wpa_psk" . "WPA") ("enterprise" . "Enterprise")
               ("unsupported" . "Unsupported"))
             (field ap "security")))

(define (ap-row model entry)
  (match entry
    ((index . ap)
     (let ((key (format #f "network-ap-~a" index))
           (active? (field ap "active"))
           (connecting? (equal? (field ap "path") (connecting model))))
       (kit-item key (ssid-text ap)
                 #:icon (wifi-icon (field ap "strength"))
                 #:subtext (format #f "Security: ~a~a" (security-text ap)
                                   (cond (active? " • Connected")
                                         (connecting? " • Connecting…")
                                         ((saved? model ap) " • Saved")
                                         (else "")))
                 #:selected? active?
                 #:input? (not (or active? connecting?))
                 #:trailing
                 (list (kit-icon (string-append key "-state")
                                 (cond (connecting? "progress_activity")
                                       (active? "settings")
                                       (else "lock"))
                                 #:color (kit-color (if active? "primary" "onSurfaceVariant")))))))))

(define (password-nodes model)
  (let* ((nodes (vector->list (network-ui-nodes (page-ui model))))
         (text-of (lambda (key)
                    (let ((node (find (lambda (node) (equal? (assq-ref node 'key) key)) nodes)))
                      (if node (assq-ref node 'text) "")))))
    (list
     (kit-section "network-password-heading" (text-of "password-title"))
     (kit-row "network-password"
              (list (kit-column "network-password-body" '((grow . 1))
                                (kit-text "network-password-text"
                                          (string-append (text-of "password-input") "│"))))
              #:input? #t #:role #f #:selected? #t)
     (kit-button-row "network-password-tools"
                     (kit-button "network-password-connect" "Connect" #:style 'primary)
                     (kit-button "network-password-cancel" "Cancel")))))

;;; Nodes

(define (ethernet-nodes model)
  (let* ((devices (shown-ethernet model))
         (all (ethernet-devices model))
         (active (find connected? devices))
         (usage (and active (data-usage model (field active "interface")))))
    (if (null? devices)
        '()
        (cons
         (kit-info "network-ethernet" "Ethernet"
                   (string-append (if active "Connected" "Not connected")
                                  (if usage (format #f " · Data usage: ~a" usage) "")))
         (map (lambda (device)
                (let* ((index (list-index (lambda (other) (eq? other device)) all))
                       (key (format #f "network-eth-~a" index))
                       (interface (field device "interface"))
                       (connection (connection-of model device))
                       (on? (connected? device))
                       (address (and on? (detail-of model interface 'address)))
                       (dns (and on? (detail-of model interface 'dns))))
                  (kit-item key (if connection (field connection "id") interface)
                            #:icon (if on? "lan" "settings_ethernet")
                            #:subtext
                            (string-join
                             (filter identity
                                     (list (if on? interface
                                               (format #f "Not connected • ~a" interface))
                                           (and address (format #f "Local IP Address ~a" address))
                                           (and dns (format #f "Primary DNS ~a" dns))))
                             " · ")
                            #:selected? on?
                            #:trailing
                            (list (kit-button (format #f "network-link-~a" index)
                                              (if on? "Disconnect" "Connect")
                                              #:icon (if on? "link_off" "link"))
                                  (kit-icon (string-append key "-chevron") "chevron_right")))))
              devices)))))

(define (tailscale-nodes model)
  (append
   (list (kit-section "network-tailscale-heading" "Tailscale")
         (kit-toggle "network-tailscale" "Show Tailscale in Network" (tailscale-enabled? model)
                     #:subtext "Monitor the local tailnet connection"))
   (cond
    ((not (tailscale-enabled? model)) '())
    ;; Workers are chosen when the window opens.
    ((not (monitored? model))
     (list (kit-note "network-tailscale-restart"
                     "Tailscale status appears when Settings is reopened.")))
    (else
     (list (kit-embed (vector->list (tailscale-ui-nodes (tailscale model)))
                      tailscale-prefix '("tailscale-focus")))))))

(define (main-nodes model)
  (let* ((current (state model))
         (wifi? (and current (field current "wifi_enabled") #t))
         (aps (if current (access-points model) '())))
    (append
     (list (kit-note "network-status" (network-ui-status (page-ui model))))
     (if current (ethernet-nodes model) '())
     (list (kit-toggle "network-wifi" "Wi-Fi" wifi? #:enabled? (and current #t)))
     (cond
      ((network-ui-password-pending? (page-ui model)) (password-nodes model))
      ((not wifi?)
       (list (kit-placeholder "network-off" "signal_wifi_off" "Wi-Fi disabled")))
      (else
       (cons
        (and (network-ui-scanning? (page-ui model))
             (kit-note "network-scanning" "Scanning…" #:color (kit-color "primary")))
        (if (null? aps)
            (list (kit-placeholder "network-none" "wifi_find" "No networks found"))
            (map (lambda (entry) (ap-row model entry)) (ranked model))))))
     (tailscale-nodes model))))

(define method-values '("auto" "auto-dns" "manual"))
(define method-labels '("Automatic (DHCP)" "Automatic, DNS only" "Manual"))

(define (ipv4-field model name placeholder supporting)
  (kit-field (string-append "network-field-" name) (editor model name)
             (equal? (focused model) name) placeholder #:supporting supporting))

(define (detail-nodes model)
  (let* ((interface (detail model))
         (device (device-named model interface)))
    (if (not device)
        (list (kit-placeholder "network-gone" "settings_ethernet" "Device no longer observed"))
        (let ((on? (connected? device))
              (index (list-index (lambda (other) (eq? other device)) (ethernet-devices model)))
              (info (lambda (key label value)
                      (kit-info key label (or value "—"))))
              (speed (link-speed model interface)))
          (append
           (list
            (kit-button-row "network-detail-tools"
                            (kit-button (format #f "network-link-~a" index)
                                        (if on? "Disconnect" "Connect")
                                        #:icon (if on? "link_off" "link")
                                        #:style (if on? 'tonal 'primary)))
            (kit-section "network-connection" "Connection" #:first? #t)
            (info "network-info-status" "Status" (if on? "Connected" "Not connected"))
            (info "network-info-interface" "Interface" interface)
            (and speed (info "network-info-speed" "Speed" speed))
            (info "network-info-address" "IP address" (detail-of model interface 'address))
            (info "network-info-gateway" "Gateway" (detail-of model interface 'gateway))
            (info "network-info-mac" "MAC address" (detail-of model interface 'mac))
            (kit-section "network-ipv4" "IPv4"))
           (cond
            ((not (profile-uuid model device))
             (list (kit-note "network-no-profile" "Connect to edit the IPv4 settings.")))
            (else
             (list
              (kit-select "network-method" "IP assignment" method-labels
                          (list-index (lambda (value) (equal? value (method model))) method-values)
                          (menu? model) #:enabled? (and (config model) (not (saving? model))))
              (and (equal? (method model) "manual")
                   (ipv4-field model "address" "Address (CIDR)"
                               "IP and prefix, e.g. 192.168.1.50/24"))
              (and (equal? (method model) "manual")
                   (ipv4-field model "gateway" "Gateway" #f))
              (and (not (equal? (method model) "auto"))
                   (ipv4-field model "dns" "DNS servers" "Comma-separated"))
              (and (or (changed? model) (saving? model))
                   (kit-button-row
                    "network-apply-row"
                    (kit-button "network-apply" (if (saving? model) "Applying…" "Apply")
                                #:style 'primary #:enabled? (not (saving? model))))))))
           (list (and (problem model)
                      (kit-note "network-problem" (problem model)
                                #:color (kit-color "error")))))))))

(define (page-nodes model)
  (apply kit-column "network" `((width . ,(kit-width)) (gap . 2) (shrink . 0))
         (if (detail model) (detail-nodes model) (main-nodes model))))

(define (page-subtitle model)
  (and (detail model)
       (let* ((device (device-named model (detail model)))
              (connection (and device (connection-of model device))))
         (if connection (field connection "id") (detail model)))))

(define (page-back! model _send!)
  (set-detail! model #f)
  (set-focused! model #f)
  (set-menu! model #f))

;;; Events

(define (page-show! model send!)
  (set-sender! model send!)
  (set-visible! model #t)
  (set-scanned! model #f)
  (set-last-read! model #f))

(define (page-hide! model send!)
  (set-visible! model #f)
  (when (network-ui-password-pending? (page-ui model))
    (press! model "-password-cancel" send!))
  (page-back! model send!))

(define (toggle-link! model index send!)
  (press! model (format #f "-ethernet-control-~a" index) send!))

(define (connect! model index send!)
  (let ((all (access-points model)))
    (and (< index (length all))
         (not (field (list-ref all index) "active"))
         (press! model (format #f "-connect-~a" index) send!)
         (begin (set-connecting! model (field (list-ref all index) "path")) #t))))

(define (focus-field! model name)
  (set-focused! model name)
  (set-menu! model #f))

(define (field-name key)
  (let ((name (kit-unprefixed key "network-field-")))
    (and (member name '("address" "gateway" "dns")) name)))

(define (page-activate! model key send!)
  (cond
   ((equal? key "network-wifi") (press! model "-wifi" send!))
   ((equal? key "network-password-connect") (press! model "-password-submit" send!))
   ((equal? key "network-password-cancel")
    (set-connecting! model #f)
    (press! model "-password-cancel" send!))
   ((equal? key "network-tailscale")
    (context-set! (context model) '("services" "tailscaleEnabled")
                  (not (tailscale-enabled? model)))
    #t)
   ((kit-suffix key "network-ap-") => (lambda (index) (connect! model index send!)))
   ((kit-suffix key "network-link-") => (lambda (index) (toggle-link! model index send!)))
   ((kit-suffix key "network-eth-")
    => (lambda (index)
         (let ((all (ethernet-devices model)))
           (and (< index (length all))
                (interface-name? (field (list-ref all index) "interface"))
                (begin (open-detail! model (field (list-ref all index) "interface")) #t)))))
   ((equal? key "network-method") (set-menu! model (not (menu? model))) #t)
   ((kit-select-option "network-method" key)
    => (lambda (index)
         (and (< index (length method-values))
              (begin (set-method! model (list-ref method-values index))
                     (set-menu! model #f)
                     #t))))
   ((field-name key) => (lambda (name) (focus-field! model name) #t))
   ((equal? key "network-apply") (apply-config! model))
   ((kit-unprefixed key tailscale-prefix)
    => (lambda (inner)
         (tailscale-ui-activate! (tailscale model) inner (panel-send-to send! "tailscale"))))
   (else #f)))

;; The panel checks the frame an input names; the shell has already done so.
(define (password-input! model message send!)
  (network-ui-input! (page-ui model)
                     `(("type" . "input") ("channel" . "network") ("epoch" . 0) ("seq" . 0)
                       ("key" . "password-input") ("event" . ,(field message "event"))
                       ("text" . ,(field message "text")) ("name" . ,(field message "name")))
                     0 0 0 (panel-send-to send! "network"))
  #t)

(define (page-input! model message send!)
  (let* ((event (field message "event"))
         (name (field message "name"))
         (key (field message "key"))
         (typed? (and (member event '("text" "keypress")) #t))
         (escape? (and (equal? event "keypress") (equal? name "Escape"))))
    (when (and typed? (not escape?) (field-name key))
      (focus-field! model (field-name key)))
    (cond
     ((and typed? (network-ui-password-pending? (page-ui model)))
      (when escape? (set-connecting! model #f))
      (password-input! model message send!))
     (escape?
      (cond ((menu? model) (set-menu! model #f) #t)
            ((focused model) (set-focused! model #f) #t)
            (else #f)))
     ((and typed? (focused model))
      (if (equal? name "Return")
          (apply-config! model)
          (kit-editor-message! (editor model (focused model)) message #:limit 256)))
     ((kit-unprefixed key tailscale-prefix)
      (tailscale-ui-input! (tailscale model) message (panel-send-to send! "tailscale")))
     (else #f))))

(define (rescan-ms model)
  (let ((value (context-setting (context model) '("nexus" "networkRescanInterval")
                                default-rescan-ms)))
    (if (and (real? value) (>= value 1000)) value default-rescan-ms)))

(define (page-tick! model _now)
  (let* ((ui (page-ui model))
         (before (network-ui-status ui))
         (ran (poll-jobs! model))
         (tail (tailscale-ui-tick! (tailscale model) (panel-monotonic-ms)))
         (now (panel-monotonic-ms)))
    (network-ui-tick! ui (panel-wall-ms))
    (when (sender model)
      (rescan! model (sender model)))
    (let ((read? (and (visible? model) (state model)
                      (or (not (last-read model)) (>= (- now (last-read model)) details-ms)))))
      (when read?
        (set-last-read! model now)
        (refresh-details! model)))
    (or ran tail (not (equal? before (network-ui-status ui))))))

;; Scans while the page is open; the worker's own list goes stale otherwise.
(define (rescan! model send!)
  (let ((now (panel-monotonic-ms)))
    (when (and (visible? model) (state model) (field (state model) "wifi_enabled")
               (not (network-ui-password-pending? (page-ui model)))
               (or (not (scanned model)) (>= (- now (scanned model)) (rescan-ms model))))
      (when (press! model "-scan" send!)
        (set-scanned! model now)))))

(define (page-message! model worker message send!)
  (cond
   ((equal? worker "network")
    (let ((envelope (panel-service-envelope message "network")))
      (network-ui-update! (page-ui model) envelope)
      (when (equal? (field envelope "service") "network")
        (set-state! model (and (equal? (field envelope "status") "available")
                               (field envelope "state"))))
      ;; A finished request leaves controls again.
      (when (and (connecting model) (not (network-ui-password-pending? (page-ui model)))
                 (not (busy? model)))
        (set-connecting! model #f))
      (rescan! model send!)
      #t))
   ((equal? worker "tailscale") (tailscale-ui-update! (tailscale model) message))
   (else #f)))
