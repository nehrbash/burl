(define-module (burl media-worker)
  #:use-module (json)
  #:use-module (rnrs bytevectors)
  #:use-module (ice-9 binary-ports)
  #:use-module (ice-9 ftw)
  #:use-module (ice-9 match)
  #:use-module (ice-9 textual-ports)
  #:use-module (srfi srfi-1)
  #:use-module (srfi srfi-9)
  #:use-module (srfi srfi-13)
  #:export (player-identity choose-player art-source file-url->path image-type
            base64-encode parse-lrc lyric-index local-lyrics-path
            lrclib-request netease-search-request netease-lyric-request
            netease-match lrclib-result track-key read-lyrics-map
            write-lyrics-pref! media-settings cava-config parse-cava-frame
            art-command control-request make-lyrics-session lyrics-load!
            media-worker-spec run-media-worker run-media-control))

;; Private worker of the media panel: album art, synced lyrics, the visualiser
;; and the chosen player. `control` drives the chosen player for keybinds.

(define max-lines 600)
(define max-line-chars 300)
(define max-lyrics-bytes 262144)
(define max-response-bytes 1048576)
(define max-art-bytes (* 8 1024 1024))
;; The renderer's limit on an inline PNG.
(define max-png-bytes 94208)
(define fetch-limit-ms 9000)
(define search-depth 6)
(define search-entries 5000)

(define (field object key)
  (and (pair? object) (let ((entry (assoc key object))) (and entry (cdr entry)))))

(define (text-field object key)
  (let ((value (field object key))) (if (string? value) value "")))

(define (number-field object key)
  (let ((value (field object key))) (if (real? value) value 0)))

(define (clip value limit)
  (if (> (string-length value) limit) (substring value 0 limit) value))

(define (use-utf8!)
  (catch #t
    (lambda () (setlocale LC_CTYPE "C.UTF-8"))
    (lambda _ (false-if-exception (setlocale LC_CTYPE "en_US.UTF-8")))))

;;; Player choice

(define (player-identity player aliases)
  (let ((identity (text-field player "identity")))
    (or (assoc-ref aliases identity) identity)))

;; MANUAL is (NAME . OWNER) of the player picked by hand, or #f.
(define (choose-player players default aliases manual)
  (or (and manual
           (find (lambda (player)
                   (and (equal? (field player "name") (car manual))
                        (equal? (field player "owner") (cdr manual))))
                 players))
      (find (lambda (player) (equal? (player-identity player aliases) default)) players)
      (and (pair? players) (car players))))

;;; Album art

(define (video-id url)
  (let loop ((start 0))
    (let ((at (string-contains url "v=" start)))
      (and at
           (let ((from (+ at 2)))
             (if (and (> at 0) (memv (string-ref url (- at 1)) '(#\? #\&))
                      (<= (+ from 11) (string-length url))
                      (string-every (lambda (c)
                                      (or (and (char<? c #\x80)
                                               (or (char-alphabetic? c) (char-numeric? c)))
                                          (memv c '(#\- #\_))))
                                    url from (+ from 11)))
                 (substring url from (+ from 11))
                 (loop from)))))))

(define (art-source art-url url)
  (cond ((and (string? art-url) (not (string-null? art-url))) art-url)
        ((and (string? url) (string-prefix? "https://www.youtube.com/watch" url) (video-id url))
         => (lambda (id) (string-append "https://img.youtube.com/vi/" id "/hqdefault.jpg")))
        (else #f)))

(define (percent-decode text)
  (let ((bytes (string->utf8 text)))
    (call-with-values open-bytevector-output-port
      (lambda (port finish)
        (let loop ((i 0))
          (when (< i (bytevector-length bytes))
            (let* ((byte (bytevector-u8-ref bytes i))
                   (hex (and (= byte 37) (< (+ i 2) (bytevector-length bytes))
                             (string->number
                              (string (integer->char (bytevector-u8-ref bytes (+ i 1)))
                                      (integer->char (bytevector-u8-ref bytes (+ i 2))))
                              16))))
              (put-u8 port (or hex byte))
              (loop (+ i (if hex 3 1))))))
        (false-if-exception (utf8->string (finish)))))))

(define (file-url->path url)
  (cond ((string-prefix? "file:///" url) (percent-decode (substring url 7)))
        ((string-prefix? "/" url) url)
        (else #f)))

;; ImageMagick picks a coder from the content, so only known formats reach it.
(define (image-type header)
  (define (starts? offset . bytes)
    (and (>= (bytevector-length header) (+ offset (length bytes)))
         (every (lambda (byte i) (= byte (bytevector-u8-ref header (+ offset i))))
                bytes (iota (length bytes)))))
  (cond ((starts? 0 #x89 #x50 #x4e #x47) "png")
        ((starts? 0 #xff #xd8 #xff) "jpeg")
        ((starts? 0 #x47 #x49 #x46 #x38) "gif")
        ((and (starts? 0 #x52 #x49 #x46 #x46) (starts? 8 #x57 #x45 #x42 #x50)) "webp")
        (else #f)))

;; A SIZE pixel square cropped from the centre and masked to a circle.
(define (art-command input type output size palette?)
  (let ((square (format #f "~ax~a" size size))
        (half (quotient size 2)))
    (append
     (list "convert" "-limit" "memory" "256MiB" "-limit" "map" "512MiB"
           (string-append type ":" input "[0]")
           "-resize" (string-append square "^") "-gravity" "center" "-extent" square
           "-alpha" "set"
           "(" "-size" square "xc:none" "-fill" "white" "-draw"
           (format #f "circle ~a,~a ~a,0" half half half) ")"
           "-compose" "DstIn" "-composite" "-strip")
     (if palette?
         (list "-colors" "255" (string-append "png8:" output))
         (list (string-append "png32:" output))))))

(define base64-digits
  "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789+/")

(define (base64-encode bytes)
  (let* ((length (bytevector-length bytes))
         (out (make-string (* 4 (quotient (+ length 2) 3)) #\=)))
    (let loop ((i 0) (o 0))
      (when (< i length)
        (let* ((left (- length i))
               (a (bytevector-u8-ref bytes i))
               (b (if (> left 1) (bytevector-u8-ref bytes (+ i 1)) 0))
               (c (if (> left 2) (bytevector-u8-ref bytes (+ i 2)) 0))
               (word (logior (ash a 16) (ash b 8) c)))
          (define (put! n shift)
            (string-set! out (+ o n) (string-ref base64-digits (logand (ash word shift) 63))))
          (put! 0 -18)
          (put! 1 -12)
          (when (> left 1) (put! 2 -6))
          (when (> left 2) (put! 3 0))
          (loop (+ i 3) (+ o 4)))))
    out))

;;; LRC

(define credit-words
  '("作词" "作曲" "编曲" "制作" "收录" "演奏" "词：" "曲："
    "Lyricist" "Composer" "Arranger" "Producer" "Mixing" "Mastering"))

(define (digits? text)
  (and (not (string-null? text))
       (string-every (lambda (c) (char<=? #\0 c #\9)) text)))

(define (stamp-seconds body)
  (let ((colon (string-index body #\:)))
    (and colon
         (let* ((minutes (substring body 0 colon))
                (rest (substring body (+ colon 1)))
                (dot (string-index rest #\.))
                (whole (if dot (substring rest 0 dot) rest))
                (fraction (and dot (substring rest (+ dot 1)))))
           (and (digits? minutes) (digits? whole) (or (not fraction) (digits? fraction))
                (exact->inexact
                 (+ (* 60 (string->number minutes))
                    (string->number whole)
                    (if fraction
                        (/ (string->number fraction) (expt 10 (string-length fraction)))
                        0))))))))

;; (values TIMES TEXT) of one line: every [mm:ss.xx] stamp and what remains.
(define (split-stamps line)
  (let loop ((start 0) (times '()) (parts '()))
    (let* ((open (string-index line #\[ start))
           (close (and open (string-index line #\] open)))
           (time (and close (stamp-seconds (substring line (+ open 1) close)))))
      (cond (time (loop (+ close 1) (cons time times) (cons (substring line start open) parts)))
            (open (loop (+ open 1) times (cons (substring line start (+ open 1)) parts)))
            (else (values (reverse times)
                          (string-trim-both
                           (string-concatenate
                            (reverse (cons (substring line start) parts))))))))))

(define (credit? time text)
  (and (< time 20)
       (any (lambda (word) (string-contains-ci text word)) credit-words)
       (or (string-index text #\:) (string-index text #\xff1a) (< (string-length text) 25))
       #t))

;; A list of (SECONDS . TEXT) in time order.
(define (parse-lrc text)
  (let ((lines
         (append-map
          (lambda (line)
            (call-with-values (lambda () (split-stamps line))
              (lambda (times words)
                (if (or (null? times) (credit? (car times) words))
                    '()
                    (map (lambda (time) (cons time (clip words max-line-chars))) times)))))
          (string-split (or text "") #\newline))))
    (let ((sorted (stable-sort lines (lambda (a b) (< (car a) (car b))))))
      (if (> (length sorted) max-lines) (take sorted max-lines) sorted))))

;; TIMES is an ascending list; -1 before the first line.
(define (lyric-index times position offset)
  (let ((target (+ (- position offset) 0.1)))
    (- (count (lambda (time) (<= time target)) times) 1)))

;;; Local files

(define (file-name-part text)
  (string-map (lambda (c) (if (memv c '(#\/ #\nul)) #\_ c)) text))

(define (local-lyrics-path dir artist title)
  (and (not (and (string-null? artist) (string-null? title)))
       (let ((flat (format #f "~a/~a - ~a.lrc" dir (file-name-part artist) (file-name-part title))))
         (if (file-exists? flat)
             flat
             (let ((budget search-entries))
               (let walk ((directory dir) (depth 0))
                 (and (< depth search-depth)
                      (any (lambda (name)
                             (set! budget (- budget 1))
                             (and (positive? budget)
                                  (let* ((path (string-append directory "/" name))
                                         (info (false-if-exception (stat path))))
                                    (cond ((not info) #f)
                                          ((eq? (stat:type info) 'directory) (walk path (+ depth 1)))
                                          (else (and (string-suffix-ci? ".lrc" name)
                                                     (string-contains-ci name artist)
                                                     (string-contains-ci name title)
                                                     path))))))
                           (or (scandir directory (lambda (name) (not (member name '("." "..")))))
                               '())))))))))

(define (read-bounded path limit)
  (false-if-exception
   (let ((info (stat path)))
     (and (eq? (stat:type info) 'regular) (<= (stat:size info) limit)
          (call-with-input-file path
            (lambda (port)
              (set-port-conversion-strategy! port 'substitute)
              (get-string-all port))
            #:encoding "UTF-8")))))

(define (make-directories! path)
  (unless (or (string-null? path) (file-exists? path))
    (make-directories! (dirname path))
    (false-if-exception (mkdir path #o700))))

(define (write-atomically! path text)
  (make-directories! (dirname path))
  (let ((temporary (format #f "~a.~a.tmp" path (getpid))))
    (call-with-output-file temporary
      (lambda (port) (put-string port text))
      #:encoding "UTF-8")
    (rename-file temporary path)))

(define (track-key artist title)
  (and (not (and (string-null? artist) (string-null? title)))
       (string-append artist " - " title)))

(define (read-lyrics-map path)
  (let ((value (false-if-exception (json-string->scm (read-bounded path max-response-bytes)))))
    (if (list? value) value '())))

;; Re-read before writing: every media panel's worker shares this file.
(define (write-lyrics-pref! path key offset backend id)
  (let* ((map (read-lyrics-map path))
         (entry `(("offset" . ,offset) ("backend" . ,backend) ("id" . ,id))))
    (write-atomically! path (scm->json-string
                             (append (remove (lambda (e) (equal? (car e) key)) map)
                                     (list (cons key entry)))))))

;;; Online sources.  A request is (URL PARAMETERS HEADERS).

(define lrclib-headers '("User-Agent: burl" "Accept: application/json"))
(define netease-headers
  '("User-Agent: Mozilla/5.0 (X11; Linux x86_64; rv:120.0) Gecko/20100101 Firefox/120.0"
    "Referer: https://music.163.com/"
    "Accept: application/json"))

(define (lrclib-request artist title album duration)
  (list "https://lrclib.net/api/get"
        (append `(("track_name" . ,title) ("artist_name" . ,artist))
                (if (string-null? album) '() `(("album_name" . ,album)))
                (if (> duration 0)
                    `(("duration" . ,(number->string (inexact->exact (round duration)))))
                    '()))
        lrclib-headers))

(define (lrclib-id-request id)
  (list (string-append "https://lrclib.net/api/get/" id) '() lrclib-headers))

(define (netease-search-request artist title)
  (list "https://music.163.com/api/search/get"
        `(("s" . ,(string-append title " " artist)) ("type" . "1") ("limit" . "5"))
        netease-headers))

(define (netease-lyric-request id)
  (list "https://music.163.com/api/song/lyric"
        `(("id" . ,id) ("lv" . "1") ("kv" . "1") ("tv" . "-1"))
        netease-headers))

(define (identifier value)
  (and (real? value) (number->string (inexact->exact (truncate value)))))

;; The first song whose lead artist and ARTIST contain one another.
(define (netease-match response artist)
  (let ((songs (field (field response "result") "songs")))
    (and (vector? songs)
         (any (lambda (song)
                (let* ((artists (field song "artists"))
                       (lead (and (vector? artists) (positive? (vector-length artists))
                                  (text-field (vector-ref artists 0) "name"))))
                  (and lead
                       (or (string-contains-ci artist lead) (string-contains-ci lead artist))
                       (identifier (field song "id"))
                       `(("id" . ,(identifier (field song "id")))
                         ("title" . ,(text-field song "name"))
                         ("artist" . ,lead)
                         ("album" . "")))))
              (vector->list songs)))))

;; (SYNCED . CANDIDATE) from an LRCLIB /get response, or #f.
(define (lrclib-result response)
  (let ((synced (text-field response "syncedLyrics"))
        (id (identifier (field response "id"))))
    (and (not (string-null? synced)) id
         (cons synced `(("id" . ,id)
                        ("title" . ,(text-field response "trackName"))
                        ("artist" . ,(text-field response "artistName"))
                        ("album" . ,(text-field response "albumName")))))))

;;; Lyrics session: the fallback chain, with every effect injected

(define-record-type <lyrics-session>
  (%make-lyrics-session generation preferred dir map-path cache-dir fetch emit)
  lyrics-session?
  (generation session-generation set-session-generation!)
  (preferred session-preferred)
  (dir session-dir)
  (map-path session-map-path)
  (cache-dir session-cache-dir)
  (fetch session-fetch)
  (emit session-emit))

;; FETCH takes a request and a procedure receiving the body or #f.  EMIT
;; receives each message for the panel.
(define (make-lyrics-session preferred dir map-path cache-dir fetch emit)
  (%make-lyrics-session 0 preferred (string-trim-right dir #\/) map-path cache-dir fetch emit))

(define (cache-path session backend id)
  (format #f "~a/~a/~a.lrc" (session-cache-dir session) backend (file-name-part id)))

(define (parse-response body)
  (and body (false-if-exception (json-string->scm body))))

(define (lyrics-load! session artist title album duration)
  (set-session-generation! session (+ 1 (session-generation session)))
  (let* ((generation (session-generation session))
         (key (track-key artist title))
         (saved (and key (field (read-lyrics-map (session-map-path session)) key)))
         (offset (number-field saved "offset"))
         (preferred (session-preferred session)))
    (define (current?) (= generation (session-generation session)))
    (define (emit! status backend candidate lines)
      ((session-emit session)
       `(("type" . "lyrics") ("artist" . ,artist) ("title" . ,title) ("status" . ,status)
         ("backend" . ,backend) ("offset" . ,offset) ("candidate" . ,(or candidate 'null))
         ("lines" . ,(list->vector
                      (map (lambda (line) (vector (car line) (cdr line))) lines))))))
    (define (own id) `(("id" . ,id) ("title" . ,title) ("artist" . ,artist) ("album" . ,album)))
    (define (persist! backend id)
      (false-if-exception
       (write-lyrics-pref! (session-map-path session) key offset backend id)))
    (define (ready! backend candidate text)
      (let ((lines (parse-lrc text)))
        (and (pair? lines)
             (begin (emit! "ready" backend candidate lines) #t))))
    (define (fail! backend) (emit! "none" backend #f '()))
    (define (request! request receive)
      ((session-fetch session) request
       (lambda (body) (when (current?) (receive (parse-response body))))))
    (define (cache! backend id text)
      (false-if-exception (write-atomically! (cache-path session backend id) text)))
    (define (next failed)
      (cond ((not (equal? preferred "Auto")) (fail! failed))
            ((equal? failed "Local") (try-lrclib))
            ((equal? failed "LRCLIB") (try-netease))
            (else (fail! failed))))
    (define (try-local)
      (let* ((path (local-lyrics-path (session-dir session) artist title))
             (text (and path (read-bounded path max-lyrics-bytes))))
        (if (and text (ready! "Local" (own path) text))
            (persist! "Local" path)
            (next "Local"))))
    (define (try-lrclib)
      (request! (lrclib-request artist title album duration)
                (lambda (response)
                  (let* ((result (lrclib-result response))
                         (id (and result (field (cdr result) "id"))))
                    (cond ((and result (pair? (parse-lrc (car result))))
                           (cache! "LRCLIB" id (car result))
                           (ready! "LRCLIB" (cdr result) (car result))
                           (persist! "LRCLIB" id))
                          (else (next "LRCLIB")))))))
    (define (netease-lyrics id candidate)
      (request! (netease-lyric-request id)
                (lambda (response)
                  (let ((text (text-field (field response "lrc") "lyric")))
                    (if (string-null? text)
                        (fail! "NetEase")
                        (begin
                          (cache! "NetEase" id text)
                          (unless (ready! "NetEase" candidate text) (fail! "NetEase"))))))))
    (define (try-netease)
      (request! (netease-search-request artist title)
                (lambda (response)
                  (let ((match (netease-match response artist)))
                    (if match
                        (netease-lyrics (field match "id") match)
                        (next "NetEase"))))))
    (define (restore backend id)
      (cond
       ((equal? backend "Local")
        (let ((text (read-bounded id max-lyrics-bytes)))
          (unless (and text (ready! "Local" (own id) text)) (fail! "Local"))))
       ((and (member backend '("LRCLIB" "NetEase")) (digits? id))
        (let ((cached (read-bounded (cache-path session backend id) max-lyrics-bytes)))
          (cond ((and cached (ready! backend (own id) cached)) #t)
                ((equal? backend "NetEase") (netease-lyrics id (own id)))
                (else
                 (request! (lrclib-id-request id)
                           (lambda (response)
                             (let ((text (text-field response "syncedLyrics")))
                               (cache! "LRCLIB" id text)
                               (unless (ready! "LRCLIB" (own id) text) (fail! "LRCLIB")))))))))
       (else (fail! backend))))
    (cond
     ((not key) (fail! "Auto"))
     (else
      (emit! "loading" preferred #f '())
      (let ((backend (text-field saved "backend"))
            (id (text-field saved "id")))
        (cond ((not (or (string-null? backend) (string-null? id))) (restore backend id))
              ((equal? preferred "LRCLIB") (try-lrclib))
              ((equal? preferred "NetEase") (try-netease))
              (else (try-local))))))))

;;; Settings

(define (expand-home path home)
  (cond ((equal? path "~") home)
        ((string-prefix? "~/" path) (string-append home (substring path 1)))
        (else path)))

;; DOCUMENT is the parsed shell.json, or #f; absent keys take the shell's defaults.
(define (media-settings document home)
  (let* ((services (field document "services"))
         (default (field services "defaultPlayer"))
         (aliases (field services "playerAliases"))
         (bars (field services "visualiserBars"))
         (backend (field services "lyricsBackend"))
         (dir (field (field document "paths") "lyricsDir")))
    `(("default_player" . ,(if (string? default) default "Spotify"))
      ("aliases" . ,(if (vector? aliases)
                        (list->vector
                         (filter-map (lambda (alias)
                                       (let ((from (field alias "from")) (to (field alias "to")))
                                         (and (string? from) (string? to) (vector from to))))
                                     (vector->list aliases)))
                        (vector (vector "com.github.th_ch.youtube_music" "YT Music"))))
      ("bars" . ,(if (and (exact-integer? bars) (<= 0 bars 128)) bars 45))
      ("lyrics_backend" . ,(if (member backend '("Local" "LRCLIB" "NetEase")) backend "Auto"))
      ("lyrics_dir" . ,(if (and (string? dir) (not (string-null? dir)))
                           (expand-home dir home)
                           (string-append home "/Music/Lyrics"))))))

;;; Visualiser

(define (cava-config bars)
  (format #f "[general]
bars = ~a
framerate = 30
autosens = 1
lower_cutoff_freq = 50
higher_cutoff_freq = 10000

[input]
method = pipewire
source = auto

[output]
method = raw
raw_target = /dev/stdout
data_format = ascii
ascii_max_range = 1000
channels = mono
mono_option = average

[smoothing]
noise_reduction = 85
monstercat = 1
" bars))

;; "a;b;c;" in 0..1000 to a vector of BARS values in 0..1, or #f.
(define (parse-cava-frame line bars)
  (let ((values (filter-map string->number
                            (string-split line #\;))))
    (and (= (length values) bars)
         (list->vector
          (map (lambda (value) (/ (max 0 (min 1000 value)) 1000.0)) values)))))

;;; Keybind control

(define (player-list envelope)
  (let ((players (field (field envelope "state") "players")))
    (if (vector? players) (vector->list players) '())))

;; The action request for COMMAND against PLAYER, or #f when it cannot do it.
(define (control-request player command)
  (define (can? name) (eq? #t (field (field player "capabilities") name)))
  (define (request action)
    `(("name" . ,(field player "name")) ("owner" . ,(field player "owner"))
      ("action" . (("action" . ,action)))))
  (and player
       (match command
         ("play-pause" (and (can? "control") (or (can? "pause") (can? "play"))
                            (request "play_pause")))
         ("play" (and (can? "play") (request "play")))
         ("pause" (and (can? "pause") (request "pause")))
         ("next" (and (can? "next") (request "next")))
         ("previous" (and (can? "previous") (request "previous")))
         ("stop" (and (can? "control") (request "stop")))
         (_ #f))))

;;; Paths and processes

(define (home-directory) (or (getenv "HOME") (passwd:dir (getpwuid (getuid)))))

(define (xdg variable fallback)
  (let ((value (getenv variable)))
    (if (and value (string-prefix? "/" value))
        value
        (string-append (home-directory) "/" fallback))))

(define (runtime-directory)
  (string-append (or (getenv "XDG_RUNTIME_DIR") (format #f "/run/user/~a" (getuid))) "/burl"))

(define (choice-path) (string-append (runtime-directory) "/media-player"))

(define (read-choice)
  (let ((value (false-if-exception (json-string->scm (read-bounded (choice-path) 4096)))))
    (and (vector? value) (= 2 (vector-length value))
         (string? (vector-ref value 0)) (string? (vector-ref value 1))
         (cons (vector-ref value 0) (vector-ref value 1)))))

(define (load-settings)
  (let* ((path (string-append (xdg "XDG_CONFIG_HOME" ".config") "/burl/shell.json"))
         (document (false-if-exception
                    (json-string->scm (read-bounded path max-response-bytes)))))
    (media-settings document (home-directory))))

(define (media-worker-spec name)
  (let* ((source (or (%search-load-path "burl/media-worker.scm")
                     (error "burl/media-worker.scm is not on the load path")))
         (root (dirname (dirname (dirname source)))))
    `((name . ,name) (program . ,(string-append root "/libexec/media-worker"))
      (arguments . #()))))

(define (monotonic-ms) (quotient (* 1000 (get-internal-real-time)) internal-time-units-per-second))

(define-record-type <job>
  (make-job pid deadline done)
  job?
  (pid job-pid)
  (deadline job-deadline)
  (done job-done))

;; A job's program writes to a file, so nothing has to be drained.
(define (start-job argv done)
  (let* ((null (open-file "/dev/null" "r+"))
         (pid (catch 'system-error
                (lambda ()
                  (spawn (car argv) argv #:input null #:output null #:error null))
                (lambda _ #f))))
    (close-port null)
    (cond (pid (make-job pid (+ (monotonic-ms) fetch-limit-ms) done))
          (else (done #f) #f))))

(define (kill-job! job)
  (false-if-exception (kill (job-pid job) SIGKILL))
  (false-if-exception (waitpid (job-pid job))))

(define (poll-job! job)
  (let ((status (waitpid (job-pid job) WNOHANG)))
    (cond ((positive? (car status))
           ((job-done job) (eqv? 0 (status:exit-val (cdr status))))
           #t)
          ((>= (monotonic-ms) (job-deadline job))
           (kill-job! job)
           ((job-done job) #f)
           #t)
          (else #f))))

(define (curl-command request output limit)
  (match request
    ((url parameters headers)
     (append (list "curl" "-q" "--silent" "--fail" "--location" "--get"
                   "--proto" "=http,https" "--proto-redir" "=http,https"
                   "--max-time" "8" "--max-filesize" (number->string limit)
                   "--output" output)
             (append-map (lambda (header) (list "--header" header)) headers)
             (append-map (match-lambda
                           ((name . value)
                            (list "--data-urlencode" (string-append name "=" value))))
                         parameters)
             (list "--" url)))))

(define (file-header path)
  (false-if-exception
   (call-with-input-file path
     (lambda (port)
       (let ((bytes (get-bytevector-n port 12)))
         (if (eof-object? bytes) #vu8() bytes)))
     #:binary #t)))

;;; Run loop

(define (run-media-worker)
  (use-utf8!)
  (let* ((out (current-output-port))
         (in (current-input-port))
         (settings (load-settings))
         (bars (field settings "bars"))
         (scratch (format #f "~a/media-~a" (runtime-directory) (getpid)))
         (jobs '())
         (serial 0)
         (art-wanted 'unset)
         (track #f)
         (watched? #f)
         (wanted #f)
         (loaded #f)
         (outdated? #f)
         (cava-pid #f)
         (cava-port #f)
         (cava-text "")
         (frame #f)
         (pending #vu8())
         (stopping? #f))
    (define (emit! value)
      (display (scm->json-string value) out)
      (newline out)
      (force-output out))
    (define (temporary suffix)
      (set! serial (+ serial 1))
      (format #f "~a/~a.~a" scratch serial suffix))
    (define (start! argv done)
      (let ((job (start-job argv done)))
        (when job (set! jobs (cons job jobs)))))
    (define (discard! path) (false-if-exception (delete-file path)))
    (define (fetch! request receive)
      (let ((output (temporary "json")))
        (start! (curl-command request output max-response-bytes)
                (lambda (ok?)
                  (let ((body (and ok? (read-bounded output max-response-bytes))))
                    (discard! output)
                    (receive body))))))
    (define session
      (make-lyrics-session (field settings "lyrics_backend") (field settings "lyrics_dir")
                           (string-append (xdg "XDG_STATE_HOME" ".local/state")
                                          "/burl/lyrics/lyrics_map.json")
                           (string-append (xdg "XDG_CACHE_HOME" ".cache") "/burl/lyrics")
                           fetch! emit!))
    (define (art! source status image)
      (when (equal? source art-wanted)
        (emit! `(("type" . "art") ("source" . ,(or source 'null)) ("status" . ,status)
                 ("image" . ,(or image 'null))))))
    (define (convert! source input cleanup?)
      (let ((type (and=> (file-header input) image-type))
            (finish (lambda () (when cleanup? (discard! input)))))
        (if (not type)
            (begin (finish) (art! source "error" #f))
            (let attempt ((choices '((200 . #f) (200 . #t) (140 . #t))))
              (match choices
                (() (finish) (art! source "error" #f))
                (((size . palette?) . rest)
                 (let ((output (temporary "png")))
                   (start! (art-command input type output size palette?)
                           (lambda (ok?)
                             (let ((info (and ok? (false-if-exception (stat output)))))
                               (cond
                                ((not info) (discard! output) (finish) (art! source "error" #f))
                                ((> (stat:size info) max-png-bytes) (discard! output) (attempt rest))
                                (else
                                 (let ((bytes (call-with-input-file output get-bytevector-all
                                                #:binary #t)))
                                   (discard! output)
                                   (finish)
                                   (art! source "ready"
                                         `(("width" . ,size) ("height" . ,size)
                                           ("png" . ,(base64-encode bytes)))))))))))))))))
    (define (load-art! source)
      (cond
       ((equal? source art-wanted) #t)
       (else
        (set! art-wanted source)
        (cond
         ((not source) (art! source "none" #f))
         ((file-url->path source)
          => (lambda (path)
               (let ((info (false-if-exception (stat path))))
                 (if (and info (eq? (stat:type info) 'regular) (<= (stat:size info) max-art-bytes))
                     (convert! source path #f)
                     (art! source "error" #f)))))
         ((or (string-prefix? "https://" source) (string-prefix? "http://" source))
          (let ((output (temporary "art")))
            (start! (curl-command (list source '() '()) output max-art-bytes)
                    (lambda (ok?)
                      (if (and ok? (equal? source art-wanted))
                          (convert! source output #t)
                          (begin (discard! output) (art! source "error" #f)))))))
         (else (art! source "error" #f))))))
    (define (load-track! message)
      (load-art! (art-source (field message "art_url") (field message "url")))
      (let ((next (list (string-trim-both (text-field message "artist"))
                        (string-trim-both (text-field message "title"))
                        (text-field message "album")
                        (number-field message "duration"))))
        (unless (equal? next track)
          (set! track next)
          (apply lyrics-load! session next))))
    (define (choose! message)
      (let ((name (field message "name")) (owner (field message "owner")))
        (when (and (string? name) (string? owner))
          (false-if-exception
           (write-atomically! (choice-path) (scm->json-string (vector name owner)))))))
    (define (handle-line! bytes)
      (let ((message (false-if-exception (json-string->scm (utf8->string bytes)))))
        (match (field message "type")
          ("track"
           (set! wanted message)
           (cond (watched? (show!))
                 ;; The panel drops what it had, so the same track must be sent again.
                 ((not (equal? message loaded)) (set! outdated? #t))))
          ("watch"
           (let ((next (eq? #t (field message "active"))))
             (unless (eq? next watched?)
               (set! watched? next)
               (cond (next (start-cava!) (show!))
                     (else
                      (stop-cava!)
                      (set! cava-text "")
                      (set! frame #f))))))
          ("player" (choose! message))
          (_ #f))))
    (define (show!)
      (when wanted
        (when outdated?
          (set! outdated? #f)
          (set! track #f)
          (set! art-wanted 'unset))
        (set! loaded wanted)
        (load-track! wanted)))
    ;; #f at end of input.
    (define (read-input!)
      (let ((chunk (get-bytevector-some in)))
        (and (not (eof-object? chunk))
             (let* ((size (+ (bytevector-length pending) (bytevector-length chunk)))
                    (all (make-bytevector size)))
               (bytevector-copy! pending 0 all 0 (bytevector-length pending))
               (bytevector-copy! chunk 0 all (bytevector-length pending) (bytevector-length chunk))
               (let split ((start 0) (at 0))
                 (cond ((= at size)
                        (let* ((rest (- size start))
                               (keep (if (> rest 65536) 0 rest))
                               (tail (make-bytevector keep)))
                          (bytevector-copy! all start tail 0 keep)
                          (set! pending tail)))
                       ((= (bytevector-u8-ref all at) 10)
                        (let ((line (make-bytevector (- at start))))
                          (bytevector-copy! all start line 0 (- at start))
                          (catch #t
                            (lambda () (handle-line! line))
                            (lambda (key . _)
                              (format (current-error-port) "media-worker: request failed: ~a\n" key)))
                          (split (+ at 1) (+ at 1))))
                       (else (split start (+ at 1)))))
               #t))))
    (define (stop-cava!)
      (when cava-pid
        (false-if-exception (close-port cava-port))
        (false-if-exception (kill cava-pid SIGKILL))
        (false-if-exception (waitpid cava-pid))
        (set! cava-pid #f)
        (set! cava-port #f)))
    (define (start-cava!)
      (when (positive? bars)
        (let ((config (string-append scratch "/cava")))
          (write-atomically! config (cava-config bars))
          (let ((ends (pipe))
                (null (open-file "/dev/null" "r+")))
            (set! cava-pid
                  (catch 'system-error
                    (lambda ()
                      (spawn "cava" (list "cava" "-p" config)
                             #:input null #:output (cdr ends) #:error null))
                    (lambda _ #f)))
            (close-port (cdr ends))
            (close-port null)
            (if cava-pid
                (begin (setvbuf (car ends) 'block 65536) (set! cava-port (car ends)))
                (close-port (car ends)))))))
    ;; Only the newest complete frame is published.
    (define (read-cava!)
      (let ((chunk (get-bytevector-some cava-port)))
        (if (eof-object? chunk)
            (stop-cava!)
            (let* ((text (string-append cava-text
                                        (list->string (map integer->char
                                                           (bytevector->u8-list chunk)))))
                   (parts (string-split text #\newline))
                   (complete (drop-right parts 1))
                   (next (and (pair? complete) (parse-cava-frame (last complete) bars))))
              (set! cava-text (let ((rest (last parts)))
                                (if (> (string-length rest) 4096) "" rest)))
              (when (and next (not (equal? next frame)))
                (set! frame next)
                (emit! `(("type" . "bars") ("values" . ,next))))))))
    (set-port-encoding! out "UTF-8")
    (setvbuf in 'block 65536)
    (sigaction SIGPIPE SIG_IGN)
    (for-each (lambda (signal) (sigaction signal (lambda _ (set! stopping? #t))))
              (list SIGTERM SIGINT))
    (make-directories! scratch)
    (dynamic-wind
      (lambda () #t)
      (lambda ()
        (emit! `(("type" . "settings")
                 ,@settings
                 ("player" . ,(let ((choice (read-choice)))
                                (if choice (vector (car choice) (cdr choice)) 'null)))))
        (let loop ()
          ;; A callback may start jobs, so the list is detached while polling.
          (let ((polling jobs))
            (set! jobs '())
            (let ((remaining (remove poll-job! polling)))
              (set! jobs (append remaining jobs))))
          (let ((ready (catch 'system-error
                         (lambda ()
                           (car (select (cons in (if cava-port (list cava-port) '()))
                                        '() '() 0 (if (null? jobs) 250000 30000))))
                         (lambda _ '()))))
            (when (and cava-port (memq cava-port ready)) (read-cava!))
            (when (and (not stopping?) (or (not (memq in ready)) (read-input!)))
              (loop)))))
      (lambda ()
        (stop-cava!)
        (for-each kill-job! jobs)
        (for-each (lambda (name) (discard! (string-append scratch "/" name)))
                  (or (scandir scratch (lambda (name) (not (member name '("." "..")))))
                      '()))
        (false-if-exception (rmdir scratch))))))

;;; `media-worker control COMMAND`, for keybinds

(define (hearth-service)
  (let ((bin (getenv "HEARTH_BIN")))
    (if bin (string-append bin "/hearth-service") "hearth-service")))

(define (run-media-control command)
  (use-utf8!)
  (let* ((ends (pipe))
         (pid (spawn (hearth-service) (list "hearth-service" "mpris" "--once")
                     #:output (cdr ends))))
    (close-port (cdr ends))
    (set-port-encoding! (car ends) "UTF-8")
    (let* ((text (get-string-all (car ends)))
           (envelope (false-if-exception (json-string->scm text)))
           (settings (load-settings))
           (aliases (map (lambda (pair) (cons (vector-ref pair 0) (vector-ref pair 1)))
                         (vector->list (field settings "aliases"))))
           (players (player-list envelope))
           (player (choose-player players (field settings "default_player") aliases (read-choice))))
      (close-port (car ends))
      (waitpid pid)
      (cond
       ((equal? command "list")
        (for-each (lambda (p) (display (player-identity p aliases)) (newline)) players)
        (exit 0))
       ((control-request player command)
        => (lambda (request)
             (let* ((input (pipe))
                    (null (open-file "/dev/null" "w"))
                    (action (spawn (hearth-service)
                                   (list "hearth-service" "mpris" "--action")
                                   #:input (car input) #:output null)))
               (close-port (car input))
               (set-port-encoding! (cdr input) "UTF-8")
               (put-string (cdr input) (scm->json-string request))
               (close-port (cdr input))
               (exit (or (status:exit-val (cdr (waitpid action))) 1)))))
       (else (exit 1))))))
