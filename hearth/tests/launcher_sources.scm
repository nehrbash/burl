(use-modules (burl launcher images) (burl launcher sources node) (burl launcher sources calendar)
             (burl launcher sources clipboard) (burl launcher sources desktop)
             (burl launcher sources emacs) (burl launcher sources emoji)
             (burl launcher sources files) (burl launcher sources mail)
             (burl launcher sources steam) (burl launcher sources wallpapers)
             (burl launcher sources web)
             (ice-9 binary-ports) (ice-9 popen) (ice-9 textual-ports) (rnrs bytevectors)
             (srfi srfi-1) (srfi srfi-13))
(setlocale LC_ALL "C.UTF-8")
(define (check value message) (unless value (error message)))

(define root (mkdtemp (string-copy "/tmp/launcher-sources-XXXXXX")))
(define (make-directories path)
  (unless (file-exists? path)
    (make-directories (dirname path))
    (mkdir path)))
(define (put-file path text)
  (make-directories (dirname path))
  (call-with-output-file path (lambda (port) (put-string port text)) #:encoding "UTF-8"))
(define (put-bytes path bytes)
  (make-directories (dirname path))
  (call-with-output-file path (lambda (port) (put-bytevector port bytes)) #:binary #t))

;; A fake host: callbacks wait in a queue; `sqlite3` really runs.
(define events '())
(define (later thunk) (set! events (append events (list thunk))))
(define (drain!)
  (let loop ()
    (when (pair? events)
      (let ((next (car events)))
        (set! events (cdr events))
        (next)
        (loop)))))
(define commands '())
(define (sqlite argv)
  (let* ((port (apply open-pipe* OPEN_READ argv))
         (output (get-string-all port))
         (status (close-pipe port)))
    (list (status:exit-val status) (if (eof-object? output) "" output))))
(define replies (make-hash-table))
(define answers (make-hash-table))
(define* (fake #:key (env '()) (settings '()) (run #f))
  (make-host
   #:env (lambda (name) (assoc-ref env name))
   #:settings settings
   #:run (lambda* (argv on-exit #:key input environment timeout-ms max-output essential?)
           (set! commands (cons argv commands))
           (later (lambda ()
                    (apply on-exit
                           (cond (run (run argv))
                                 ((equal? (car argv) "sqlite3") (sqlite argv))
                                 (else (list 'spawn-failed "")))))))
   #:request (lambda* (service message on-reply #:key timeout-ms essential?)
               (later (lambda () (on-reply (hash-ref answers (or (assoc-ref message "type")
                                                                 (assoc-ref message "action")))))))
   #:after (lambda (ms thunk) (later thunk) thunk)
   #:detach (lambda (argv) #t)))
(define (done source result) (hash-set! replies source result))
(define (items source) (result-items (hash-ref replies source)))
(define (labels result) (map (lambda (item) (field (item-node item) "label")) (result-items result)))
(define (ids result) (map (lambda (item) (field (item-node item) "id")) (result-items result)))

;;; Node helpers
(check (= 16 (string-length (stable-hash "a"))) "Hash width")
(let ((long (node-id (make-string 400 #\é))))
  (check (<= (bytevector-length (string->utf8 long)) 256) "Long id kept")
  (check (not (equal? long (node-id (string-append (make-string 400 #\é) "x")))) "Ids collide"))
(check (equal? "a%20%26%3F" (percent-encode "a &?")) "Percent encoding")
(check (equal? "host.test" (url-host "https://user@Host.test:8/a")) "URL host")
(check (equal? "\"a\\\"); (kill-emacs) \\\\\"" (elisp-string "a\"); (kill-emacs) \\")) "Elisp quoting")

;;; LZ4
(define (bytes . values) (u8-list->bytevector values))
(define (text value) (and value (utf8->string value)))
(check (equal? "abc" (text (lz4-decode (bytes #x30 97 98 99) 0 3))) "Literals only")
(check (equal? "abababab" (text (lz4-decode (bytes #x22 97 98 2 0) 0 8))) "Overlapping match")
(check (not (lz4-decode (bytes #x30 97) 0 3)) "Truncated literals")
(check (not (lz4-decode (bytes #x22 97 98 2) 0 8)) "Truncated offset")
(check (not (lz4-decode (bytes #x22 97 98 9 0) 0 8)) "Offset before the start")
(check (not (lz4-decode (bytes #x22 97 98 0 0) 0 8)) "Zero offset")
(check (not (lz4-decode (bytes #x22 97 98 2 0) 0 4)) "Output overrun")
(check (not (lz4-decode (bytes #x30 97 98 99) 0 9)) "Short output")
(define (mozlz4 text size)
  (let* ((body (string->utf8 text))
         (length (bytevector-length body))
         (head (if (< length 15)
                   (list (ash length 4))
                   (let loop ((rest (- length 15)) (out (list #xf0)))
                     (if (< rest 255)
                         (reverse (cons rest out))
                         (loop (- rest 255) (cons 255 out))))))
         (blob (make-bytevector (+ 12 (length* head) length))))
    (bytevector-copy! (string->utf8 "mozLz40\0") 0 blob 0 8)
    (bytevector-u32-set! blob 8 size (endianness little))
    (bytevector-copy! (u8-list->bytevector head) 0 blob 12 (length* head))
    (bytevector-copy! body 0 blob (+ 12 (length* head)) length)
    blob))
(define (length* list) (let loop ((l list) (n 0)) (if (null? l) n (loop (cdr l) (+ n 1)))))
(check (equal? "hi" (text (mozlz4-decode (mozlz4 "hi" 2)))) "Container")
(check (not (mozlz4-decode (mozlz4 "hi" (* 128 1048576)))) "Oversize accepted")
(check (not (mozlz4-decode (string->utf8 "nonsense-nonsense"))) "Bad magic")

;;; Web
(define bookmarks
  (places-results
   '((("id" . 1) ("type" . 2) ("parent" . 0) ("title" . "") ("url" . null))
     (("id" . 2) ("type" . 2) ("parent" . 1) ("title" . "toolbar") ("url" . null))
     (("id" . 7) ("type" . 2) ("parent" . 2) ("title" . "Work") ("url" . null))
     (("id" . 8) ("type" . 1) ("parent" . 7) ("title" . "") ("url" . "https://a.test/x")))))
(check (equal? '("web:7" "web:8") (ids bookmarks)) "Synthetic roots kept")
(check (equal? '(("web:8" . "web:7")) (result-edges bookmarks)) "Folder edge")
(let ((history (history-results '((("url" . "https://a.test/1") ("title" . "One"))
                                  (("url" . "https://a.test/2") ("title" . ""))
                                  (("url" . "https://a.test/1") ("title" . "Again"))))))
  (check (equal? '("One" "https://a.test/2") (labels history)) "History")
  (check (= 1 (length (result-edges history))) "Host edge"))
(define session
  '(("windows" . #((("tabs" . #((("index" . 1) ("entries" . #((("url" . "about:newtab")))))
                                (("index" . 2)
                                 ("entries" . #((("url" . "https://old.test") ("title" . "Old"))
                                                (("url" . "https://now.test") ("title" . "Now")))))
                                (("index" . 9) ("entries" . #())))))))))
(check (equal? '(("https://now.test" "Now" 2)) (session-tabs session)) "Current tab page")

;;; Steam
(check (equal? '(("a" ("b" . "c \"d\""))) (parse-vdf "\"A\" { // x\n \"B\" \"c \\\"d\\\"\" }")) "VDF")
(check (not (parse-vdf "\"a\" {")) "Unclosed VDF")
(check (not (parse-vdf "}")) "Stray brace")
(check (and (valid-app-id? "440") (not (valid-app-id? "0440")) (not (valid-app-id? "4;rm")))
       "App ids")
(define home (string-append root "/home"))
(define library (string-append home "/.local/share/Steam"))
(define (manifest id name directory)
  (put-file (format #f "~a/steamapps/appmanifest_~a.acf" library id)
            (format #f "\"AppState\" { \"appid\" \"~a\" \"name\" \"~a\" \"installdir\" \"~a\" }"
                    id name directory))
  (make-directories (string-append library "/steamapps/common/" directory)))
(manifest "440" "Game" "Game")
(manifest "228980" "Steamworks Common Redistributables" "Steamworks Shared")
(manifest "1493710" "Proton Experimental" "Proton - Experimental")
(let ((games (call-with-values (lambda () (steam-roots (lambda (_) #f) home))
               (lambda (roots sandbox) (scan-steam roots home sandbox)))))
  (check (equal? '("Game") (map (lambda (g) (field g "name")) games)) "Steam scan"))

;;; Applications and windows
(define (app id name . categories)
  `(("id" . ,id) ("name" . ,name) ("token" . "t") ("icon" . "")
    ("categories" . ,(list->vector categories))))
(define applications
  (app-results (list (app "a.desktop" "A" "Network") (app "hidden.desktop" "H")
                     (app "steam_app_440.desktop" "Game") (app "fav.desktop" "F"))
               '((("appid" . "440") ("name" . "Game") ("image" . #f)))
               '((hidden . ("hidden.desktop")) (favourites . ("^fav.*$")))))
(check (equal? '("app:fav.desktop" "app:a.desktop" "category:Network" "category:Game" "steam:440")
               (ids applications))
       (format #f "Applications: ~s" (ids applications)))
(check (member '("app:a.desktop" . "category:Network") (result-edges applications)) "App edge")
(check (member '("steam:440" . "category:Game") (result-edges applications)) "Game edge")
(let ((windows (window-results
                "i"
                '((("address" . "0x1") ("class" . "k") ("title" . "one") ("workspace" . "2"))
                  (("address" . "0x2") ("class" . "k") ("title" . "") ("workspace" . "2")))
                '((("name" . "2") ("monitor" . "M") ("id" . 2)))
                '((("name" . "M") ("width" . 1920) ("height" . 1080) ("refreshRate" . 59.95))))))
  (check (equal? '("M" "2" "one" "k") (labels windows)) "Window labels")
  (check (member '("client:0x2" . "client:0x1") (result-edges windows)) "Class hub")
  (check (member '("workspace:2" . "monitor:M") (result-edges windows)) "Monitor edge"))

;;; Emacs databases
(define (database name sql)
  (let ((path (string-append root "/" name)))
    (check (eqv? 0 (status:exit-val (system* "sqlite3" "-batch" "-init" "/dev/null" path sql)))
           "Cannot build a test database")
    path))
(define state
  (database "state.db"
            "CREATE TABLE recentf(file, accessed); CREATE TABLE projects(root, updated);
             CREATE TABLE bookmarks(name, updated);
             INSERT INTO recentf VALUES('~/p/x.el', 2), ('/tmp/y', 1);
             INSERT INTO projects VALUES('~/p/', 1); INSERT INTO bookmarks VALUES('here', 1);"))
(define roam
  (database "roam.db"
            "CREATE TABLE nodes(id, title, file); CREATE TABLE tags(node_id, tag);
             CREATE TABLE links(source, dest);
             INSERT INTO nodes VALUES('\"one\"', '\"A \\\"q\\\"\"', 'f'), ('\"two\"', '\"B\"', 'f');
             INSERT INTO tags VALUES('\"one\"', '\"tag\"');
             INSERT INTO links VALUES('\"one\"', '\"two\"'), ('\"one\"', '\"gone\"');"))
(define emacs-host
  (fake #:env `(("HOME" . ,home) ("BURL_EMACS_STATE_DB" . ,state) ("BURL_ORG_ROAM_DB" . ,roam))))
(collect-roam emacs-host done)
(collect-recents emacs-host done)
(collect-bookmarks emacs-host done)
(drain!)
(check (equal? '("A \"q\"" "B") (labels (hash-ref replies "roam"))) "Roam titles")
(check (equal? '(("one" . "two")) (result-edges (hash-ref replies "roam"))) "Roam links")
(check (equal? '("x.el" "y" "p") (labels (hash-ref replies "recents"))) "Recents")
(check (= 1 (length (result-edges (hash-ref replies "recents")))) "Project edge")
(check (equal? '("bookmark:here") (ids (hash-ref replies "bookmarks"))) "Bookmarks")
(check (every (lambda (argv) (member "-readonly" argv)) commands) "A writable database query")
(collect-roam (fake #:env `(("HOME" . ,home) ("BURL_ORG_ROAM_DB" . "/nonexistent"))) done)
(drain!)
(check (equal? "unavailable" (result-status (hash-ref replies "roam"))) "Missing database")

;;; Browser profile
(define profile (string-append home "/.zen/p1"))
(make-directories profile)
(database "home/.zen/p1/places.sqlite"
          "CREATE TABLE moz_places(id INTEGER PRIMARY KEY, url, title, hidden, visit_count,
                                   frecency, last_visit_date);
           CREATE TABLE moz_bookmarks(id INTEGER PRIMARY KEY, type, parent, position, title, fk);
           INSERT INTO moz_places VALUES(1, 'https://a.test', 'A', 0, 1, 1, 1);
           INSERT INTO moz_bookmarks VALUES(9, 1, 1, 0, 'Mine', 1);")
(define runtime (string-append root "/run"))
(make-directories runtime)
(collect-web (fake #:env `(("HOME" . ,home) ("XDG_RUNTIME_DIR" . ,runtime))) done)
(drain!)
(check (equal? '("Mine") (labels (hash-ref replies "webbm"))) "Places bookmarks")
(check (equal? '("A") (labels (hash-ref replies "webhist"))) "Places history")
(check (not (file-exists? (format #f "~a/hearth/launcher/places-~a.sqlite" runtime (getpid))))
       "The history copy was left behind")
(put-bytes (string-append profile "/sessionstore-backups/recovery.jsonlz4")
           (let ((json "{\"windows\":[{\"tabs\":[{\"index\":1,\"entries\":[{\"url\":\"https://t.test\",\"title\":\"T\"}]}]}]}"))
             (mozlz4 json (string-length json))))
(collect-tabs (fake #:env `(("HOME" . ,home))) done)
(drain!)
(check (equal? '("T") (labels (hash-ref replies "tabs"))) "Session tabs")

;;; Mail
(define mail
  (mail-results
   (parse-mail "[{\":message-id\":\"a\",\":subject\":\"S\",\":from\":[{\":email\":\"x@y.test\",\":name\":\"N\"}]},
                 {\":message-id\":\"b\",\":from\":[{\":email\":\"x@y.test\"}]},{\":subject\":\"no id\"}]")))
(check (equal? '("S" "(no subject)") (labels mail)) "Mail")
(check (equal? '(("mail:b" . "mail:a")) (result-edges mail)) "Sender edge")
(check (not (parse-mail "not json")) "Garbage mail output")

;;; Calendar
(define today (days-from-civil 2026 12 22))
(check (= 0 (days-from-civil 1970 1 1)) "Epoch")
(check (equal? '(("Meet" "2026-12-23" "Wed Dec 23" "10:00"))
               (parse-agenda "* Meet\n<2026-12-23 Wed 10:00-11:00>\n* Old\n<2020-01-01 Wed>\n* Bad\n<2026-02-30 Mon>\n"
                             today))
       "Agenda")
(check (equal? '(("event:2026-12-23:1" . "event:2026-12-23:0"))
               (result-edges (calendar-results '(("f" "a" "2026-12-23" "l" "") ("f" "b" "2026-12-23" "l" "")))))
       "Day edge")

;;; Wallpapers, clipboard, emoji
(define walls (string-append root "/walls"))
(put-file (string-append walls "/b/two.JPG") "x")
(put-file (string-append walls "/one.png") "x")
(put-file (string-append walls "/notes.txt") "x")
(check (equal? '("b/two.JPG" "one.png") (find-wallpapers walls)) "Wallpaper walk")
(check (= 1 (length (result-items (wallpaper-results walls (find-wallpapers walls) 1)))) "Limit")
(check (equal? '("clip:1")
               (ids (clipboard-results '((("id" . "1") ("preview" . "p") ("binary" . #f))
                                         (("id" . "2") ("preview" . "") ("binary" . #t))))))
       "Binary clips")
(hash-set! answers "emoji-search"
           '(("status" . "applied")
             ("entries" . #((("glyph" . "a") ("keywords" . "k")) (("glyph" . "a") ("keywords" . "k"))))))
(collect-emoji (fake) '("k") done)
(drain!)
(check (= 1 (length (items "emoji"))) "Duplicate emoji")

;;; File search: debounce, supersede, one final reply each
(check (and (eligible-query? "abc") (not (eligible-query? "ab")) (not (eligible-query? "re:/a/")))
       "Eligibility")
(define file-replies '())
(set! commands '())
(define searched
  (make-file-search
   (fake #:env `(("HOME" . ,home))
         #:run (lambda (argv)
                 (list 0 "{\"entries\":[{\"path\":\"/a/b\",\"label\":\"b\",\"queries\":[\"abc\"]},
                          {\"path\":\"relative\",\"label\":\"r\",\"queries\":[]}],\"error\":\"\",\"truncated\":false}")))
   (lambda (request status message items)
     (set! file-replies (cons (list request status (length items)) file-replies)))))
(file-search! searched "f1" '("abc"))
(file-search! searched "f2" '("--root=/" "abc"))
(drain!)
(check (equal? '(("f1" "loading" 0) ("f1" "unavailable" 0) ("f2" "loading" 0) ("f2" "ready" 1))
               (reverse file-replies))
       (format #f "File replies: ~s" (reverse file-replies)))
(check (= 1 (length commands)) "A superseded search ran")
(check (equal? '("--query" "--root=/" "--query" "abc") (drop (car commands) 3))
       "A query was not passed as a value")
(check (equal? "unavailable" (car (parse-file-reply 'timeout ""))) "Timeout")
(check (equal? "unavailable" (car (parse-file-reply 0 "nonsense"))) "Garbage")

;;; Images
(define (png) (bytevector-append* (bytes #x89 80 78 71) (make-bytevector 16 0)))
(define (bytevector-append* a b)
  (let ((out (make-bytevector (+ (bytevector-length a) (bytevector-length b)))))
    (bytevector-copy! a 0 out 0 (bytevector-length a))
    (bytevector-copy! b 0 out (bytevector-length a) (bytevector-length b))
    out))
(define picture (string-append root "/walls/real.png"))
(put-bytes picture (png))
(check (equal? "png" (image-format picture)) "PNG magic")
(check (not (image-format (string-append walls "/notes.txt"))) "Text taken for an image")
(check (cover-url-allowed? "https://i.scdn.co/image/ab") "Spotify cover refused")
(for-each (lambda (url) (check (not (cover-url-allowed? url)) url))
          '("http://i.scdn.co/image/a" "https://evil.test/a" "https://i.scdn.co.evil.test/a"
            "https://i.scdn.co@evil.test/a" "file:///etc/passwd"))
(put-file (string-append root "/data/icons/hicolor/48x48/apps/tool.png") "x")
(check (resolve-icon "tool" (icon-directories
                             (lambda (name) (and (equal? name "XDG_DATA_HOME")
                                                 (string-append root "/data")))
                             home))
       "Theme icon not found")
(check (not (resolve-icon "../x" (list walls))) "Path escape")
(define announced '())
(define image-host
  (fake #:env `(("HOME" . ,home) ("XDG_CACHE_HOME" . ,(string-append root "/cache")))
        #:run (lambda (argv)
                ;; The last argument of the conversion is PNG32:TARGET.
                (let ((target (last argv)))
                  (put-file (substring target 6) "png")
                  (list 0 "")))))
(define images (make-images image-host (lambda (batch) (set! announced (append announced batch)))))
(set! commands '())
(images-request! images "w" (cons 'cover picture) 2)
(drain!)
(check (and (pair? announced) (equal? "w" (car (car announced)))) "Image not announced")
(call-with-values (lambda () (images-lookup images "w"))
  (lambda (tile hires)
    (check (and tile hires (string-prefix? "launcher:" tile) (string-suffix? "-512.png" hires))
           "Tile and hires")))
(check (= 2 (length commands)) "Conversions")
(check (every (lambda (argv) (any (lambda (a) (string-prefix? "png:" a)) argv)) commands)
       "The input coder was left to ImageMagick")
(set! commands '())
(images-request! (make-images image-host (lambda (batch) #t)) "w" (cons 'cover picture) 2)
(drain!)
(check (null? commands) "A cached image was converted again")

(system* "rm" "-rf" "--" root)
