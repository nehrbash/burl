(define-module (burl launcher sources spotify)
  #:use-module (burl launcher sources node)
  #:use-module (json)
  #:use-module (rnrs bytevectors)
  #:use-module (srfi srfi-1)
  #:use-module (srfi srfi-9)
  #:use-module (srfi srfi-13)
  #:export (base64-encode playlist-id playable-uri? allowed-playlist-url? curl-config
            curl-command parse-response parse-credentials parse-track parse-playlists
            parse-recents library-results playlist-results
            make-spotify spotify-collect! spotify-load-playlist! spotify-play!))

(define api "https://api.spotify.com/v1")
(define token-url "https://accounts.spotify.com/api/token")
(define max-pages 200)
(define max-seconds 120)
(define max-tracks 10000)
(define max-sent-tracks 500)
(define max-listed 50)
(define cache-seconds 600)
(define retry-delays '(2000 4000 8000))

;;; Pure parts

(define alphabet "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789+/")

(define (base64-encode bytes)
  (let* ((size (bytevector-length bytes))
         (byte (lambda (i) (if (< i size) (bytevector-u8-ref bytes i) 0))))
    (let loop ((i 0) (out '()))
      (if (>= i size)
          (string-concatenate-reverse out)
          (let ((word (logior (ash (byte i) 16) (ash (byte (+ i 1)) 8) (byte (+ i 2))))
                (given (min 3 (- size i))))
            (loop (+ i 3)
                  (cons (list->string
                         (map (lambda (position)
                                (if (<= position given)
                                    (string-ref alphabet
                                                (logand (ash word (- (* 6 (- 3 position)))) 63))
                                    #\=))
                              (iota 4)))
                        out)))))))

(define (ascii-alnum? char)
  (or (char<=? #\a char #\z) (char<=? #\A char #\Z) (char<=? #\0 char #\9)))

(define (uri-id uri kind)
  (let ((head (string-append "spotify:" kind ":")))
    (and (string? uri)
         (string-prefix? head uri)
         (let ((id (substring uri (string-length head))))
           (and (= (string-length id) 22) (string-every ascii-alnum? id) id)))))

(define (playlist-id uri) (uri-id uri "playlist"))

(define (playable-uri? uri)
  (and (any (lambda (kind) (uri-id uri kind)) '("track" "playlist" "album")) #t))

;; Only the pages of playlist ID itself, so a reply cannot send the token
;; elsewhere.
(define (allowed-playlist-url? url id legacy?)
  (let ((base (string-append api "/playlists/" id (if legacy? "/tracks" "/items"))))
    (and (string? url)
         (string-prefix? base url)
         (let ((rest (substring url (string-length base))))
           (or (string-null? rest)
               (and (string-prefix? "?" rest)
                    (string-every (lambda (char)
                                    (and (char<? #\space char #\delete)
                                         (not (memv char '(#\# #\" #\\)))))
                                  rest)))))))

;; A curl configuration; secrets travel on standard input, never in argv.
(define (curl-config url method headers body)
  (define (quoted value)
    (when (string-any (lambda (char) (char<? char #\space)) value)
      (error "Control character in a request"))
    (string-append
     "\""
     (string-concatenate
      (map (lambda (char)
             (case char
               ((#\\) "\\\\")
               ((#\") "\\\"")
               (else (string char))))
           (string->list value)))
     "\""))
  (string-append
   "url = " (quoted url) "\n"
   "request = " (quoted method) "\n"
   (string-concatenate
    (map (lambda (header) (string-append "header = " (quoted header) "\n")) headers))
   (if body (string-append "data = " (quoted body) "\n") "")))

(define curl-command
  '("curl" "-q" "--silent" "--proto" "=https" "--max-time" "15" "--max-filesize" "4194304"
    "--max-redirs" "0" "--write-out" "\n%{http_code}" "--config" "-"))

;; (CODE . BODY) from curl's output, or #f.
(define (parse-response status output)
  (and (eqv? status 0)
       (let ((newline (string-rindex output #\newline)))
         (and newline
              (let ((code (string->number (substring output (+ newline 1)))))
                (and code (cons code (substring output 0 newline))))))))

(define (parse-json text)
  (let ((value (false-if-exception (json-string->scm text))))
    (and (pair? value) value)))

;; (CLIENT-ID SECRET REFRESH-TOKEN), or #f.
(define (parse-credentials text)
  (let* ((document (parse-json text))
         (values (map (lambda (key) (text-field document key))
                      '("client_id" "client_secret" "refresh_token"))))
    (and (not (any string-null? values)) values)))

(define (first-image object)
  (let ((images (list-field object "images")))
    (if (pair? images) (text-field (car images) "url") "")))

(define (parse-track object)
  (let ((uri (text-field object "uri"))
        (name (text-field object "name"))
        (restrictions (field object "restrictions"))
        (type (text-field object "type")))
    (and (uri-id uri "track")
         (not (eq? #t (field object "is_local")))
         (not (equal? (assoc "is_playable" object) '("is_playable" . #f)))
         (not (pair? restrictions))
         (or (string-null? type) (string=? type "track"))
         (not (string-null? name))
         (let ((album (field object "album")))
           `(("uri" . ,uri)
             ("name" . ,name)
             ("artist" . ,(string-join (map (lambda (artist) (text-field artist "name"))
                                            (list-field object "artists"))
                                       ", "))
             ("album" . ,(text-field album "name"))
             ("image" . ,(first-image album)))))))

(define (track-count object)
  (let ((total (or (field (field object "items") "total") (field (field object "tracks") "total"))))
    (if (exact-integer? total) total 0)))

(define (parse-playlists document)
  (take-most
   (filter-map (lambda (playlist)
                 (let ((uri (text-field playlist "uri")))
                   (and (playlist-id uri)
                        `(("uri" . ,uri)
                          ("name" . ,(text-field playlist "name"))
                          ("owner" . ,(text-field (field playlist "owner") "display_name"))
                          ("image" . ,(first-image playlist))
                          ("count" . ,(track-count playlist))))))
               (list-field document "items"))
   max-listed))

(define (parse-recents document)
  (take-most
   (delete-duplicates
    (filter-map (lambda (entry) (parse-track (field entry "track")))
                (list-field document "items"))
    (lambda (a b) (equal? (field a "uri") (field b "uri"))))
   max-listed))

(define (image-spec url)
  (and (not (string-null? url)) (cons 'url url)))

(define (playlist-item playlist)
  (let ((uri (field playlist "uri"))
        (name (text-field playlist "name"))
        (count (field playlist "count")))
    (make-item
     (make-node (node-id (string-append "spotify:pl:" uri)) "spotifyPlaylist"
                (if (string-null? name) "(playlist)" name)
                #:data `(("details" . ,(vector (text-field playlist "owner")))
                         ("count" . ,(if (exact-integer? count) count 0))))
     `(("kind" . "spotifyPlaylist") ("uri" . ,uri))
     (image-spec (text-field playlist "image")))))

(define (track-item track)
  (let ((uri (field track "uri"))
        (name (text-field track "name"))
        (artist (text-field track "artist"))
        (album (text-field track "album")))
    (make-item
     (make-node (node-id (string-append "spotify:tr:" uri)) "spotifyTrack"
                (if (string-null? name) "(track)" name)
                #:score-text (list artist album)
                #:data `(("details" . ,(vector artist album))))
     `(("kind" . "spotifyTrack") ("uri" . ,uri) ("name" . ,name))
     (image-spec (text-field track "image")))))

(define (item-id item) (field (item-node item) "id"))

;; Tracks of one album hang off the first of them.
(define (album-edges tracks items)
  (let loop ((tracks tracks) (items items) (hubs '()) (edges '()))
    (if (null? tracks)
        (reverse edges)
        (let* ((album (text-field (car tracks) "album"))
               (id (item-id (car items)))
               (hub (and (not (string-null? album)) (assoc-ref hubs album))))
          (loop (cdr tracks) (cdr items)
                (if (or hub (string-null? album)) hubs (acons album id hubs))
                (if hub (cons (cons id hub) edges) edges))))))

(define (library-results playlists recents)
  (let ((tracks (map track-item recents)))
    (make-result (append (map playlist-item playlists) tracks)
                 (album-edges recents tracks))))

(define (playlist-results playlist tracks)
  (let ((parent (playlist-item playlist))
        (items (map track-item (take-most tracks max-sent-tracks))))
    (make-result (cons parent items)
                 (map (lambda (item) (cons (item-id item) (item-id parent))) items))))

;;; The client

(define-record-type <spotify>
  (%make-spotify host credentials token expiry waiting playlists loaded)
  spotify?
  (host spotify-host)
  (credentials credentials set-credentials!)
  (token access-token set-access-token!)
  (expiry token-expiry set-token-expiry!)
  ;; callbacks waiting for the token in flight, or #f when none is
  (waiting waiting set-waiting!)
  (playlists known-playlists set-known-playlists!)
  ;; uri -> tracks
  (loaded loaded))

(define (make-spotify host)
  (%make-spotify host #f #f 0 #f '() (make-hash-table)))

(define (store-entry host)
  (string-append (or (host-env host "PASSWORD_STORE_DIR")
                     (string-append (host-home host) "/.password-store"))
                 "/burl/spotify.gpg"))

;; The agent may not have its passphrase yet, and must never raise a prompt.
(define (load-credentials client done)
  (let ((host (spotify-host client)))
    (cond
     ((credentials client) (done #t))
     ((not (file-exists? (store-entry host)))
      (host-after host 0 (lambda () (done #f))))
     (else
      (let attempt ((delays retry-delays))
        (host-run
         host '("pass" "show" "burl/spotify")
         (lambda (status output)
           (let ((parsed (and (eqv? status 0) (parse-credentials output))))
             (cond (parsed (set-credentials! client parsed) (done #t))
                   ((pair? delays)
                    (host-after host (car delays) (lambda () (attempt (cdr delays)))))
                   (else (done #f)))))
         #:environment '(("PASSWORD_STORE_GPG_OPTS" . "--pinentry-mode=cancel"))
         #:timeout-ms 10000 #:max-output 16384))))))

(define (request client url method headers body done)
  (let ((config (false-if-exception (curl-config url method headers body))))
    (if config
        (host-run (spotify-host client) curl-command
                  (lambda (status output) (done (parse-response status output)))
                  #:input config #:timeout-ms 16000 #:max-output (+ (* 4 1048576) 16))
        (host-after (spotify-host client) 0 (lambda () (done #f))))))

(define (refresh-token client done)
  (load-credentials
   client
   (lambda (loaded?)
     (if (not loaded?)
         (done #f)
         (apply
          (lambda (id secret refresh)
            (request
             client token-url "POST"
             (list (string-append "Authorization: Basic "
                                  (base64-encode (string->utf8 (string-append id ":" secret))))
                   "Content-Type: application/x-www-form-urlencoded")
             (string-append "grant_type=refresh_token&refresh_token=" (percent-encode refresh))
             (lambda (response)
               (let* ((document (and response (= (car response) 200) (parse-json (cdr response))))
                      (token (text-field document "access_token"))
                      (rotated (text-field document "refresh_token"))
                      (lifetime (field document "expires_in")))
                 (if (string-null? token)
                     (done #f)
                     (begin
                       (set-access-token! client token)
                       (set-token-expiry! client
                                          (+ (current-time)
                                             (if (exact-integer? lifetime) lifetime 3600)))
                       (unless (string-null? rotated)
                         (set-credentials! client (list id secret rotated)))
                       (done #t)))))))
          (credentials client))))))

(define (with-token client done)
  (cond
   ((and (access-token client) (< (current-time) (- (token-expiry client) 30))) (done #t))
   ((waiting client) (set-waiting! client (cons done (waiting client))))
   (else
    (set-waiting! client (list done))
    (refresh-token client
                   (lambda (ok?)
                     (let ((callbacks (reverse (waiting client))))
                       (set-waiting! client #f)
                       (for-each (lambda (callback) (callback ok?)) callbacks)))))))

(define (authorized client url done)
  (request client url "GET"
           (list (string-append "Authorization: Bearer " (access-token client))
                 "Accept: application/json")
           #f done))

;;; Library, cached for a short while without any token

(define (cache-file host)
  (let ((runtime (host-env host "XDG_RUNTIME_DIR")))
    (and runtime (string-append runtime "/hearth/launcher/spotify.json"))))

(define (read-cache host)
  (let* ((path (cache-file host))
         (document (and path (parse-json (or (read-text-file path 1048576) ""))))
         (saved (field document "saved")))
    (and (exact-integer? saved)
         (<= 0 (- (current-time) saved) cache-seconds)
         (cons (list-field document "playlists") (list-field document "recents")))))

(define (write-cache host playlists recents)
  (let ((path (cache-file host)))
    (when path
      (false-if-exception
       (let ((temporary (string-append path ".tmp")))
         (for-each (lambda (directory)
                     (unless (file-exists? directory) (mkdir directory #o700)))
                   (list (dirname (dirname path)) (dirname path)))
         (call-with-output-file temporary (lambda (port) #t))
         (chmod temporary #o600)
         (call-with-output-file temporary
           (lambda (port)
             (scm->json `(("saved" . ,(current-time))
                          ("playlists" . ,(list->vector playlists))
                          ("recents" . ,(list->vector recents)))
                        port))
           #:encoding "UTF-8")
         (rename-file temporary path))))))

;; DONE receives ("spotify" RESULT).
(define (spotify-collect! client done)
  (let* ((host (spotify-host client))
         (cached (read-cache host))
         (publish (lambda (playlists recents)
                    (set-known-playlists! client playlists)
                    (done "spotify" (library-results playlists recents)))))
    (if cached
        (host-after host 0 (lambda () (publish (car cached) (cdr cached))))
        (with-token
         client
         (lambda (ok?)
           (if (not ok?)
               (done "spotify" (unavailable "Spotify is not signed in"))
               (authorized
                client (string-append api "/me/playlists?limit=50")
                (lambda (first)
                  (authorized
                   client (string-append api "/me/player/recently-played?limit=50")
                   (lambda (second)
                     (let ((playlists (and first (= (car first) 200) (parse-json (cdr first))))
                           (recents (and second (= (car second) 200) (parse-json (cdr second)))))
                       (if (not (or playlists recents))
                           (done "spotify" (unavailable "Spotify could not be reached"))
                           (let ((playlists (parse-playlists playlists))
                                 (recents (parse-recents recents)))
                             (write-cache host playlists recents)
                             (publish playlists recents))))))))))))))

;;; One playlist

(define (failure-message code)
  (case code
    ((403) "Spotify does not permit access to this playlist.")
    ((429) "Spotify rate limit reached. Try again later.")
    (else (string-append "Could not load playlist (HTTP " (number->string code) "). Try again."))))

(define (page-tracks page)
  (let ((items (field page "items")))
    (and (vector? items)
         (<= (vector-length items) 100)
         (filter-map (lambda (wrapper)
                       (and (not (eq? #t (field wrapper "is_local")))
                            (parse-track (or (field wrapper "item") (field wrapper "track")))))
                     (vector->list items)))))

(define (fetch-pages client id done)
  (let ((seen (make-hash-table))
        (uris (make-hash-table))
        (started (current-time)))
    (let page ((url (string-append api "/playlists/" id "/items?limit=50"))
               (legacy? #f) (count 0) (tracks '()) (total 0))
      (cond
       ((or (not (allowed-playlist-url? url id legacy?)) (hash-ref seen url))
        (done #f "Spotify returned an invalid pagination link."))
       ((or (>= count max-pages) (>= (- (current-time) started) max-seconds))
        (done #f "Playlist loading exceeded its limit. Try again."))
       (else
        (hash-set! seen url #t)
        (authorized
         client url
         (lambda (response)
           (let ((code (if response (car response) 0)))
             (cond
              ;; Older applications keep /tracks where newer ones use /items.
              ((and (not legacy?) (zero? count) (memv code '(403 404 405)))
               (hash-clear! seen)
               (page (string-append api "/playlists/" id "/tracks?limit=50") #t 0 '() 0))
              ((not (= code 200)) (done #f (failure-message code)))
              (else
               (let* ((document (parse-json (cdr response)))
                      (parsed (page-tracks document))
                      (next (field document "next")))
                 (if (not parsed)
                     (done #f "Spotify returned invalid playlist data.")
                     (let* ((fresh (filter (lambda (track)
                                             (let ((uri (field track "uri")))
                                               (and (not (hash-ref uris uri))
                                                    (hash-set! uris uri #t))))
                                           parsed))
                            (total (+ total (length fresh))))
                       (cond
                        ((> total max-tracks)
                         (done #f "Spotify returned invalid playlist data."))
                        ((and next (not (eq? next 'null)) (not (string? next)))
                         (done #f "Spotify returned an invalid pagination link."))
                        ((and (string? next) (not (string-null? next)))
                         (page next legacy? (+ count 1) (cons fresh tracks) total))
                        (else
                         (done (concatenate (reverse (cons fresh tracks))) #f))))))))))))))))

;; REPLY receives (STATUS MESSAGE RESULT-or-#f): "loading" at most once, then
;; "ready" or "unavailable".
(define (spotify-load-playlist! client uri reply)
  (let ((id (playlist-id uri))
        (host (spotify-host client)))
    (define (ready tracks)
      (let ((playlist (or (find (lambda (entry) (equal? (field entry "uri") uri))
                                (known-playlists client))
                          `(("uri" . ,uri)))))
        (reply "ready"
               (and (> (length tracks) max-sent-tracks)
                    (string-append "Showing " (number->string max-sent-tracks) " of "
                                   (number->string (length tracks)) " tracks"))
               (playlist-results playlist tracks))))
    (cond
     ((not id) (reply "unavailable" "Not a Spotify playlist" #f))
     ((hash-ref (loaded client) uri) => ready)
     (else
      (reply "loading" #f #f)
      (with-token
       client
       (lambda (ok?)
         (if (not ok?)
             (reply "unavailable" "Spotify authentication failed. Try reloading." #f)
             (fetch-pages client id
                          (lambda (tracks problem)
                            (if tracks
                                (begin (hash-set! (loaded client) uri tracks) (ready tracks))
                                (reply "unavailable" problem #f)))))))))))

;;; Playback

(define (pick-device document)
  (let* ((devices (list-field document "devices"))
         (device (or (find (lambda (device) (eq? #t (field device "is_active"))) devices)
                     (and (pair? devices) (car devices)))))
    (text-field device "id")))

;; DONE receives (STATUS ERROR-or-#f).
(define (spotify-play! client uri done)
  (if (not (playable-uri? uri))
      (done "rejected" "Not a Spotify item")
      (with-token
       client
       (lambda (ok?)
         (if (not ok?)
             (done "rejected" "Spotify is not signed in")
             (authorized
              client (string-append api "/me/player/devices")
              (lambda (response)
                (let ((device (pick-device
                               (and response (= (car response) 200) (parse-json (cdr response))))))
                  (if (string-null? device)
                      (begin
                        (host-detach (spotify-host client) '("xdg-open" "spotify://"))
                        (done "rejected" "No Spotify device yet; opening Spotify"))
                      (request
                       client (string-append api "/me/player/play?device_id="
                                             (percent-encode device))
                       "PUT"
                       (list (string-append "Authorization: Bearer " (access-token client))
                             "Content-Type: application/json")
                       (scm->json-string
                        (if (uri-id uri "track")
                            `(("uris" . ,(vector uri)))
                            `(("context_uri" . ,uri))))
                       (lambda (response)
                         (cond
                          ((not response) (done "unknown" "Spotify did not answer"))
                          ((<= 200 (car response) 299) (done "applied" #f))
                          (else
                           (done "rejected"
                                 (string-append "Spotify refused to play (HTTP "
                                                (number->string (car response)) ")")))))))))))))))
